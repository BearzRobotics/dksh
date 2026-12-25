// SPDX-License-Identifier: GPL-2.0-or-later
//! Job control (SPEC 6.5): process groups, terminal ownership, stopped jobs.
//!
//! Job control is only active in an interactive shell. In scripts every
//! function here degrades to plain fork/wait bookkeeping.

const std = @import("std");
const linux = @import("os.zig").linux;
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const signals = @import("signals.zig");
const coro = @import("coro.zig");
const deadline = @import("deadline.zig");
const source = @import("source.zig");
const Interp = @import("interp.zig").Interp;
const Error = @import("value.zig").Error;

const State = enum { running, stopped, done };

const Job = struct {
    id: u32,
    pgid: sys.pid_t,
    pids: []sys.pid_t,
    done: []bool,
    cmd: []const u8,
    state: State,
    status: u8 = 0,
    /// The wait status of a process that did not end well, for the job list.
    raw: u32 = 0,
    /// A finished/stopped state change the user has not been told about yet.
    notify: bool = false,
    /// When Ctrl-Z stopped a program inside a loop, a function or a list of commands, the whole command line
    /// stopped with it: this is where it waits for `fg`.
    line: ?*Line = null,
};

/// An interactive command line, run on a stack of its own so that Ctrl-Z can stop all of it and not only the
/// program it was running (`for`, a function, `a; b`). The interpreter's state is the same one the producers use
/// (docs/decisions/0001-producers.md): the line leaves its stack at the wait, and `fg` enters it again.
pub const Line = struct {
    stack: coro.Coro = .{},
    ip: *Interp,
    name: []const u8,
    text: []const u8,
    status: u8 = 0,
    suspended: bool = false,
    /// `kill` or `disown` ended the job: unwind as for Ctrl-C when resumed.
    abort: bool = false,
    /// The job number it keeps from one stop to the next.
    id: u32 = 0,
    /// What the interpreter was at when this entry began; the line's own depth is counted from there.
    base: Base = .{},
    rel_depth: u32 = 0,
    rel_status_depth: u32 = 0,
    rel_source_depth: u32 = 0,
    frames: []const source.Frame = &.{},
    outer: ?*Line = null,
};

const Base = struct {
    depth: u32 = 0,
    status_depth: u32 = 0,
    source_depth: u32 = 0,
    frames_len: usize = 0,
    floor: usize = 0,
    gen: ?*@import("seq.zig").Gen = null,
};

var current_line: ?*Line = null;

var table: std.ArrayList(*Job) = .empty;
var shell_pgid: sys.pid_t = 0;
var tty_fd: sys.fd_t = 0;
var shell_modes: ?linux.termios = null;

const Disp = enum { ign, dfl };

fn setSignal(sig: linux.SIG, d: Disp) void {
    const act: linux.Sigaction = .{
        .handler = .{ .handler = if (d == .ign) linux.SIG.IGN else linux.SIG.DFL },
        .mask = linux.sigemptyset(),
        .flags = 0,
    };
    _ = linux.sigaction(sig, &act, null);
}

/// Signals that children start with ignored, as in sh: what dksh itself was
/// started with, and INT and QUIT in a background job of a script.
var keep_int = false;
var keep_quit = false;

fn isIgnored(sig: linux.SIG) bool {
    var old: linux.Sigaction = undefined;
    if (linux.errno(linux.sigaction(sig, null, &old)) != .SUCCESS) return false;
    return old.handler.handler == linux.SIG.IGN;
}

/// First thing in `main`: what the parent ignores.
pub fn noteInherited() void {
    keep_int = isIgnored(.INT);
    keep_quit = isIgnored(.QUIT);
}

/// SIGPIPE is at its default in what dksh runs, whatever the parent had, so
/// that `yes | head` ends quietly. (Service managers often ignore it, and a
/// pipeline fails when any of its programs does.)
pub fn restoreSigpipe() void {
    setSignal(.PIPE, .dfl);
}

/// Whether `sig` is one that stays ignored (`trap(sig, null)` puts it back so).
pub fn staysIgnored(sig: linux.SIG) bool {
    return (sig == .INT and keep_int) or (sig == .QUIT and keep_quit);
}

/// In the process of a background job of a shell without job control: Ctrl-C
/// and Ctrl-\ at the terminal are not for it.
pub fn ignoreInterrupts() void {
    keep_int = true;
    keep_quit = true;
    setSignal(.INT, .ign);
    setSignal(.QUIT, .ign);
}

/// In a forked child that keeps running shell code: undo the interactive
/// shell's signal handling so Ctrl-C and friends work again.
pub fn resetSignals() void {
    setSignal(.INT, if (keep_int) .ign else .dfl);
    setSignal(.QUIT, if (keep_quit) .ign else .dfl);
    for ([_]linux.SIG{ .TSTP, .TTIN, .TTOU }) |s| setSignal(s, .dfl);
}

/// For a program on a terminal of its own (`pty.spawn`): Ctrl-C typed there
/// must reach it, whatever this shell ignores.
pub fn resetTerminalSignals() void {
    for ([_]linux.SIG{ .INT, .QUIT, .TSTP, .TTIN, .TTOU }) |s| setSignal(s, .dfl);
}

/// The terminal went away: hang up every job, then leave. Only async-signal-safe
/// calls (kill, exit_group) are used.
fn onHangup(_: linux.SIG) callconv(.c) void {
    @import("term.zig").restoreNow();
    for (table.items) |j| {
        _ = linux.kill(-j.pgid, .HUP);
        _ = linux.kill(-j.pgid, .CONT); // a stopped job must wake up to see the HUP
        // Where the system refused a process group for the job (see parentSetup),
        // -pgid names nothing: reach the processes themselves.
        for (j.pids) |pid| {
            _ = linux.kill(pid, .HUP);
            _ = linux.kill(pid, .CONT);
        }
    }
    linux.exit_group(129);
}

/// Called once by an interactive shell: take ownership of the terminal.
pub fn initInteractive() void {
    const m = linux.mmap(null, 4096, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED, .ANONYMOUS = true }, -1, 0);
    if (linux.errno(m) == .SUCCESS) refused = @ptrFromInt(m);
    const hup: linux.Sigaction = .{ .handler = .{ .handler = onHangup }, .mask = linux.sigemptyset(), .flags = 0 };
    _ = linux.sigaction(.HUP, &hup, null);
    // Loop until we are in the foreground (a shell started from another shell's job).
    shell_pgid = sys.getpid();
    sys.setpgid(0, shell_pgid);
    // At a terminal Ctrl-C and Ctrl-\ are the user's, for every command.
    keep_int = false;
    keep_quit = false;
    for ([_]linux.SIG{ .QUIT, .TSTP, .TTIN, .TTOU }) |s| setSignal(s, .ign);
    // Caught, not ignored: Ctrl-C ends what the shell itself is running.
    signals.set(.INT, .catch_);
    sys.interrupt_reads = true;
    var pg = shell_pgid;
    _ = linux.tcsetpgrp(tty_fd, &pg);
    var t: linux.termios = undefined;
    if (linux.errno(linux.tcgetattr(tty_fd, &t)) == .SUCCESS) shell_modes = t;
}

/// In a freshly forked child, before exec: join the process group, take the
/// terminal if the job is in the foreground, reset signals.
pub fn childSetup(pgid: sys.pid_t, interactive: bool, front: bool) void {
    if (!interactive) return;
    // A child that has not run a program yet is never refused with EACCES
    // except by a policy: tell the shell, which prints the warning.
    if (linux.errno(linux.setpgid(0, pgid)) == .ACCES) {
        if (refused) |f| f.* = 1;
    }
    // The shell does this too, but may not have by the time the program runs.
    // SIGTTOU is still ignored here, as it must be.
    if (front) giveTerminal(if (pgid == 0) sys.getpid() else pgid);
    for ([_]linux.SIG{ .INT, .QUIT, .TSTP, .TTIN, .TTOU }) |s| setSignal(s, .dfl);
    // The terminal may have sent Ctrl-C to this group (it is the foreground one) while the child still had the
    // shell's handler, which only notes it: the program would then run on, and the shell, which is not in the
    // group, never hears of it (a loop of programs went on for seconds). The Ctrl-C is the program's: take it now.
    if (front and signals.interruptPending()) _ = linux.kill(sys.getpid(), .INT);
}

/// In the parent right after fork (the child does the same, so whoever runs first wins).
pub fn parentSetup(ip: *Interp, pid: sys.pid_t, pgid: sys.pid_t, interactive: bool) void {
    if (!interactive) return;
    sys.setpgid(pid, pgid);
    checkRefused(ip);
}

/// Memory shared with the children: set to 1 by a child whose `setpgid` a
/// security policy (SELinux on some systems) refused.
var refused: ?*volatile u8 = null;

/// If a child could not get its process group, say so once: Ctrl-C, Ctrl-Z and
/// hangup then reach the job through the shell's group instead.
fn checkRefused(ip: *Interp) void {
    const f = refused orelse return;
    if (f.* != 0 and !warned) warnNoGroups(ip);
}

var warned = false;

fn warnNoGroups(ip: *Interp) void {
    warned = true;
    if (ip.env_map.get("DKSH_JOB_WARNING")) |v| {
        if (v == .str and (std.mem.eql(u8, v.str, "off") or std.mem.eql(u8, v.str, "0") or std.mem.eql(u8, v.str, "no"))) return;
    }
    sys.write(2, "dksh: warning: the system does not allow process groups here (setpgid was refused, perhaps by SELinux),\n" ++
        "      so job control is limited: jobs share the shell's group, and hangup and Ctrl-Z may not reach them.\n" ++
        "      Set DKSH_JOB_WARNING=off to stop this message.\n");
}

fn giveTerminal(pgid: sys.pid_t) void {
    var pg = pgid;
    _ = linux.tcsetpgrp(tty_fd, &pg);
}

fn restoreShellModes() void {
    if (shell_modes) |m| _ = linux.tcsetattr(tty_fd, .DRAIN, &m);
}

fn newJob(pids: []const sys.pid_t, pgid: sys.pid_t, cmd: []const u8, state: State) *Job {
    const j = mem.gpa.create(Job) catch @panic("out of memory");
    // One more than the highest in use, so that foreground commands, which
    // are forgotten when they end, do not use up the numbers.
    var id: u32 = 1;
    for (table.items) |other| id = @max(id, other.id + 1);
    j.* = .{
        .id = id,
        .pgid = pgid,
        .pids = mem.gpa.dupe(sys.pid_t, pids) catch @panic("out of memory"),
        .done = mem.gpa.alloc(bool, pids.len) catch @panic("out of memory"),
        .cmd = cmd,
        .state = state,
    };
    @memset(j.done, false);
    if (shell_pgid == 0) collect(); // no prompt to do it: a loop of `cmd &` would leave a zombie for each
    table.append(mem.gpa, j) catch @panic("out of memory");
    return j;
}

fn remove(j: *Job) void {
    for (table.items, 0..) |x, i| {
        if (x == j) {
            _ = table.orderedRemove(i);
            break;
        }
    }
}

fn spanText(span: ast.Span) []const u8 {
    const text = source.get(span.file).text;
    const s = @min(span.start, text.len);
    const e = @min(span.end, text.len);
    return std.mem.trim(u8, text[s..e], " \t\n");
}

/// Wait for a job's processes. Returns its status, or 128+sig if it stopped.
/// `codes`, when long enough, gets the status of each process.
fn waitJob(ip: *Interp, j: *Job, codes: []u8) u8 {
    return waitProcesses(ip, j, codes, false);
}

/// `breakable`: the processes are not in the foreground, so Ctrl-C reaches
/// only the shell, which stops waiting and leaves the job as it is.
fn waitProcesses(ip: *Interp, j: *Job, codes: []u8, breakable: bool) u8 {
    defer checkRefused(ip);
    var status: u8 = 0;
    var stopped_at: ?usize = null;
    for (j.pids, 0..) |pid, i| {
        if (j.done[i]) continue;
        const r: sys.WaitResult = if (breakable)
            (sys.waitpidOrInterrupt(pid, linux.W.UNTRACED) catch {
                j.done[i] = true;
                continue;
            }) orelse return 130
        else
            sys.waitpid(pid, linux.W.UNTRACED) catch {
                j.done[i] = true;
                continue;
            };
        if (linux.W.IFSTOPPED(r.status)) {
            stopped_at = i;
            j.status = sys.exitStatus(r.status);
            break;
        }
        j.done[i] = true;
        const s = sys.exitStatus(r.status);
        // Killed by Ctrl-C: the loop or function that ran it ends too.
        if (shell_pgid != 0 and r.status & 0x7f == @backingInt(linux.SIG.INT)) signals.noteInterrupt();
        if (i < codes.len) codes[i] = s;
        if (s != 0 and !(s == 141 and i + 1 < j.pids.len)) {
            status = s;
            j.raw = r.status;
        }
    }
    if (stopped_at) |k| {
        // Let the rest of the group finish stopping so a later `fg` sees a clean state.
        for (j.pids, 0..) |pid, i| {
            if (j.done[i] or i <= k) continue;
            const r = sys.waitpid(pid, linux.W.UNTRACED) catch {
                j.done[i] = true;
                continue;
            };
            if (!linux.W.IFSTOPPED(r.status)) j.done[i] = true;
        }
        j.state = .stopped;
        return j.status;
    }
    j.state = .done;
    j.status = status;
    return status;
}

/// The command line to stop as a whole when the pipeline at `span` is stopped: null when the pipeline is all
/// that the line holds (then only the job stops, and `bg` works), or when the line cannot wait on its own stack.
fn wholeLine(ip: *Interp, span: ast.Span) ?*Line {
    const l = current_line orelse return null;
    if (coro.current != &l.stack or ip.gen != null or ip.in_child or ip.in_trap or deadline.active()) return null;
    const line = std.mem.trim(u8, l.text, " \t\r\n;");
    if (std.mem.eql(u8, line, spanText(span))) return null;
    return l;
}

/// The text of a line as one line, for the job list.
fn oneLine(text: []const u8) []const u8 {
    const t = std.mem.trim(u8, text, " \t\r\n");
    const out = mem.gpa.dupe(u8, t) catch @panic("out of memory");
    for (out) |*c| {
        if (c.* == '\n' or c.* == '\r') c.* = ' ';
    }
    return out;
}

/// Run a freshly forked foreground pipeline to completion (or until stopped).
pub fn waitForeground(ip: *Interp, pids: []const sys.pid_t, pgid: sys.pid_t, span: ast.Span, codes: []u8) u8 {
    const line = wholeLine(ip, span);
    const j = newJob(pids, pgid, if (line) |l| oneLine(l.text) else spanText(span), .running);
    if (line) |l| {
        if (l.id != 0) {
            var taken = false;
            for (table.items) |o| {
                if (o != j and o.id == l.id) taken = true;
            }
            if (!taken) j.id = l.id;
        }
    }
    giveTerminal(pgid);
    while (true) {
        const st = waitJob(ip, j, codes);
        giveTerminal(shell_pgid);
        if (j.state != .stopped) {
            restoreShellModes();
            remove(j);
            return st;
        }
        saveModes(j);
        const l = line orelse {
            printJob(j, true);
            j.notify = false;
            return st;
        };
        // The whole line stops here, and goes on from here when `fg` says so.
        l.id = j.id;
        j.line = l;
        printJob(j, true);
        j.notify = false;
        suspendLine(ip, l);
        if (l.abort) {
            j.line = null;
            remove(j);
            signals.noteInterrupt();
            return 130;
        }
        j.state = .running;
        giveTerminal(pgid);
        _ = linux.kill(-j.pgid, .CONT);
    }
}


// ----------------------------------------------- a command that feeds a `|>` chain

/// The groups of the commands that give or take the items of a `|>` chain, the
/// latest last. The terminal is the latest one's while the shell reads from them.
var source_groups: std.ArrayList(sys.pid_t) = .empty;

/// Whether a command that Ctrl-Z stops can be waited for here: the whole line
/// then stops with it and goes on from the same place (`fg`). Not inside a
/// producer, a trap, a `timeout` or a forked child.
pub fn suspendable(ip: *Interp) ?*Line {
    const l = current_line orelse return null;
    if (coro.current != &l.stack or ip.gen != null or ip.in_child or ip.in_trap or deadline.active()) return null;
    return l;
}

/// A command of a `|>` chain has the terminal, in its own process group.
pub fn takeTerminal(pgid: sys.pid_t) void {
    source_groups.append(mem.gpa, pgid) catch @panic("out of memory");
    giveTerminal(pgid);
}

/// It has ended: the terminal is the previous one's, or the shell's.
pub fn releaseTerminal(pgid: sys.pid_t) void {
    var i = source_groups.items.len;
    while (i > 0) {
        i -= 1;
        if (source_groups.items[i] == pgid) {
            _ = source_groups.orderedRemove(i);
            break;
        }
    }
    if (source_groups.items.len > 0) {
        giveTerminal(source_groups.items[source_groups.items.len - 1]);
    } else if (shell_pgid != 0) {
        giveTerminal(shell_pgid);
        restoreShellModes();
    }
}

pub const SourceStop = enum { went_on, ended };

/// Ctrl-Z stopped the processes of a `|>` chain's command: the whole line stops
/// with them, listed as a job, and goes on from here when `fg` says so.
/// `finished` says which of `pids` have ended already.
pub fn sourceStopped(ip: *Interp, pids: []const sys.pid_t, finished: []const bool, pgid: sys.pid_t) SourceStop {
    const l = suspendable(ip) orelse {
        // Nothing could wait for it: it goes on.
        _ = linux.kill(-pgid, .CONT);
        return .went_on;
    };
    const j = newJob(pids, pgid, oneLine(l.text), .stopped);
    @memcpy(j.done, finished);
    if (l.id != 0) {
        var taken = false;
        for (table.items) |o| {
            if (o != j and o.id == l.id) taken = true;
        }
        if (!taken) j.id = l.id;
    }
    // Everything else that holds the terminal stays where it is; the shell has it for the prompt.
    giveTerminal(shell_pgid);
    restoreShellModes();
    l.id = j.id;
    j.line = l;
    printJob(j, true);
    j.notify = false;
    suspendLine(ip, l);
    if (l.abort) {
        j.line = null;
        remove(j);
        return .ended;
    }
    // `fg`: the same group again, in front.
    remove(j);
    giveTerminal(pgid);
    _ = linux.kill(-pgid, .CONT);
    return .went_on;
}

/// Run one interactive command line. It runs on its own stack so that a stopped program can stop all of it.
pub fn runLine(ip: *Interp, name: []const u8, text: []const u8) u8 {
    if (shell_pgid == 0 or ip.in_child or current_line != null) return ip.runSource(name, text, ip.globals);
    const l = mem.gpa.create(Line) catch @panic("out of memory");
    l.* = .{ .ip = ip, .name = name, .text = text };
    coro.create(&l.stack, lineBody, l) catch {
        mem.gpa.destroy(l);
        return ip.runSource(name, text, ip.globals);
    };
    return enterLine(ip, l);
}

fn lineBody(arg: *anyopaque) void {
    const l: *Line = @ptrCast(@alignCast(arg));
    l.status = l.ip.runSource(l.name, l.text, l.ip.globals);
}

/// Go into the line until it ends or stops again. The status is its own when it ended, 148 (stopped) when not.
fn enterLine(ip: *Interp, l: *Line) u8 {
    const base: Base = .{ .depth = ip.depth, .status_depth = ip.status_depth, .source_depth = ip.source_depth, .frames_len = ip.frames.items.len, .floor = ip.stack_floor, .gen = ip.gen };
    l.base = base;
    ip.depth = base.depth + l.rel_depth;
    ip.status_depth = base.status_depth + l.rel_status_depth;
    ip.source_depth = base.source_depth + l.rel_source_depth;
    ip.frames.appendSlice(mem.gpa, l.frames) catch @panic("out of memory");
    l.frames = &.{};
    ip.gen = null;
    ip.stack_floor = l.stack.floor();
    l.suspended = false;
    l.outer = current_line;
    current_line = l;
    coro.enter(&l.stack);
    current_line = l.outer;
    ip.depth = base.depth;
    ip.status_depth = base.status_depth;
    ip.source_depth = base.source_depth;
    ip.frames.shrinkRetainingCapacity(base.frames_len);
    ip.stack_floor = base.floor;
    ip.gen = base.gen;
    if (l.stack.finished) {
        coro.destroy(&l.stack);
        const st = l.status;
        mem.gpa.destroy(l);
        return st;
    }
    return 148;
}

/// Called on the line's stack: leave it, keeping what the interpreter holds for it.
fn suspendLine(ip: *Interp, l: *Line) void {
    l.rel_depth = ip.depth - l.base.depth;
    l.rel_status_depth = ip.status_depth - l.base.status_depth;
    l.rel_source_depth = ip.source_depth - l.base.source_depth;
    l.frames = mem.gpa.dupe(source.Frame, ip.frames.items[l.base.frames_len..]) catch @panic("out of memory");
    l.suspended = true;
    coro.leave();
}

/// A job whose line is waiting has ended (or was let go): let the line unwind as if Ctrl-C had ended it.
fn discardLine(l: *Line) void {
    if (!l.suspended) return;
    l.abort = true;
    const ip = l.ip;
    _ = enterLine(ip, l);
    // As after Ctrl-C at the prompt: the unwinding is over and the shell stays.
    signals.clearInterrupt();
    ip.interrupting = false;
    ip.exit_code = 0;
}

fn saveModes(j: *Job) void {
    _ = j;
}

pub fn addBackground(pid: sys.pid_t, cmd: []const u8, interactive: bool) void {
    const j = newJob(&.{pid}, pid, cmd, .running);
    if (interactive) sys.write(2, mem.print("[{d}] {d}\n", .{ j.id, pid }));
}

/// The state as the job list shows it: a job that failed says how, as in bash.
fn stateName(j: *const Job) []const u8 {
    return switch (j.state) {
        .running => "Running",
        .stopped => "Stopped",
        .done => endName(j.raw),
    };
}

fn endName(raw: u32) []const u8 {
    const sig = raw & 0x7f;
    if (sig == 0) {
        const code = (raw >> 8) & 0xff;
        return if (code == 0) "Done" else mem.print("Exit {d}", .{code});
    }
    const what = switch (@as(linux.SIG, @fromBackingInt(@intCast(sig)))) {
        .HUP => "Hangup",
        .INT => "Interrupt",
        .QUIT => "Quit",
        .ILL => "Illegal instruction",
        .ABRT => "Aborted",
        .BUS => "Bus error",
        .FPE => "Floating point exception",
        .KILL => "Killed",
        .SEGV => "Segmentation fault",
        .PIPE => "Broken pipe",
        .ALRM => "Alarm clock",
        .TERM => "Terminated",
        else => mem.print("Signal {d}", .{sig}),
    };
    return if (raw & 0x80 != 0) mem.print("{s} (core dumped)", .{what}) else what;
}

fn printJob(j: *Job, newline_first: bool) void {
    const cur: u8 = if (table.items.len > 0 and table.items[table.items.len - 1] == j) '+' else '-';
    sys.write(2, mem.print("{s}[{d}]{c}  {s: <10} {s}\n", .{ if (newline_first) "\n" else "", j.id, cur, stateName(j), j.cmd }));
}

/// Number of jobs the shell is tracking (`\\j` in a prompt).
pub fn count() usize {
    return table.items.len;
}

pub const Listed = struct { id: u32, pid: sys.pid_t, state: []const u8, status: ?u8, command: []const u8 };

/// The job table, for `jobs |>`.
pub fn list() []const Listed {
    const out = mem.gpa.alloc(Listed, table.items.len) catch @panic("out of memory");
    for (table.items, out) |j, *o| o.* = .{
        .id = j.id,
        .pid = j.pids[0],
        .state = switch (j.state) {
            .running => "running",
            .stopped => "stopped",
            .done => "done",
        },
        .status = if (j.state == .done) j.status else null,
        .command = j.cmd,
    };
    return out;
}

pub const JobsMode = enum { short, long, pids };

pub fn printJobs(mode: JobsMode) void {
    for (table.items) |j| {
        const cur: u8 = if (table.items[table.items.len - 1] == j) '+' else '-';
        switch (mode) {
            .short => sys.write(1, mem.print("[{d}]{c}  {s: <10} {s}\n", .{ j.id, cur, stateName(j), j.cmd })),
            .long => sys.write(1, mem.print("[{d}]{c}  {d} {s: <10} {s}\n", .{ j.id, cur, j.pgid, stateName(j), j.cmd })),
            .pids => sys.write(1, mem.print("{d}\n", .{j.pgid})),
        }
    }
}

/// `wait -n`: wait until one job ends and give its status; 127 when there is none.
pub fn waitAny(ip: *Interp) u8 {
    _ = ip;
    if (table.items.len == 0) return 127;
    while (true) {
        const r = (sys.waitpidOrInterrupt(-1, linux.W.UNTRACED) catch return 127) orelse return 130;
        if (linux.W.IFSTOPPED(r.status)) continue;
        for (table.items) |j| {
            for (j.pids, 0..) |pid, i| {
                if (pid != r.pid) continue;
                j.done[i] = true;
                const st = sys.exitStatus(r.status);
                j.status = st;
                j.raw = r.status;
                var all = true;
                for (j.done) |d| {
                    if (!d) all = false;
                }
                if (all) {
                    remove(j);
                    return st;
                }
            }
        }
    }
}

/// Take the state of every child that has changed (without waiting): a finished background job is not left as a
/// zombie. A script has no prompt to do it before, so it is done as each new background job starts.
fn collect() void {
    while (true) {
        const r = sys.waitpid(-1, linux.W.NOHANG | linux.W.UNTRACED | linux.W.CONTINUED) catch break;
        if (r.pid == 0) break;
        for (table.items) |j| {
            for (j.pids, 0..) |pid, i| {
                if (pid != r.pid) continue;
                if (sys.wasContinued(r.status)) { // must precede the stopped test
                    j.state = .running;
                } else if (linux.W.IFSTOPPED(r.status)) {
                    j.state = .stopped;
                    j.notify = true;
                } else {
                    j.done[i] = true;
                    j.status = sys.exitStatus(r.status);
                    j.raw = r.status;
                    var all = true;
                    for (j.done) |d| {
                        if (!d) all = false;
                    }
                    if (all) {
                        j.state = .done;
                        j.notify = true;
                    }
                }
            }
        }
    }
}

/// The command number at which the shell last said that jobs are stopped and it did not exit (-10: never).
var exit_warned: i64 = -10;

/// bash's rule: leaving with a job stopped by Ctrl-Z would end it, so the first `exit` or Ctrl-D says so and the
/// next one, with no command between, leaves. `command` is the number of the line that asked (Ctrl-D has none,
/// and is the same number as the last line). Gives true when the shell should stay.
pub fn exitWarning(command: i64, by_line: bool) bool {
    collect(); // a job that was just killed may have died since the prompt
    var n: usize = 0;
    for (table.items) |j| {
        if (j.state == .stopped) n += 1;
    }
    if (n == 0) return false;
    const again = if (by_line) exit_warned == command - 1 else exit_warned == command;
    if (again) return false;
    exit_warned = command;
    sys.write(2, mem.print("dksh: {d} stopped job{s}; `jobs` lists them. `exit` again to leave and end them\n", .{ n, if (n == 1) "" else "s" }));
    return true;
}

/// Collect state changes of background jobs; call before showing each prompt.
pub fn reapAndReport() void {
    // Whatever left the terminal with a command of a `|>` chain, the prompt is the shell's.
    if (shell_pgid != 0) {
        source_groups.clearRetainingCapacity();
        giveTerminal(shell_pgid);
    }
    collect();
    var i: usize = 0;
    while (i < table.items.len) {
        const j = table.items[i];
        if (j.notify) {
            printJob(j, false);
            j.notify = false;
        }
        if (j.state == .done) {
            _ = table.orderedRemove(i);
            if (j.line) |l| discardLine(l);
        } else i += 1;
    }
}

fn parseSpec(ip: *Interp, spec: ?[]const u8, span: ast.Span) Error!?*Job {
    if (spec == null) return if (table.items.len == 0) null else table.items[table.items.len - 1];
    const s = spec.?;
    if (std.mem.eql(u8, s, "%+") or std.mem.eql(u8, s, "%%") or std.mem.eql(u8, s, "%")) {
        return if (table.items.len == 0) ip.raise(span, "no such job: {s}", .{s}) else table.items[table.items.len - 1];
    }
    const num_text = if (s.len > 0 and s[0] == '%') s[1..] else s;
    const n = std.fmt.parseInt(u32, num_text, 10) catch return ip.raise(span, "invalid job spec: {s}", .{s});
    for (table.items) |j| if (j.id == n) return j;
    return ip.raise(span, "no such job: {s}", .{s});
}

pub fn foregroundCmd(ip: *Interp, spec: ?[]const u8, span: ast.Span) Error!u8 {
    const j = (try parseSpec(ip, spec, span)) orelse return ip.raise(span, "fg: no current job", .{});
    sys.write(2, mem.print("{s}\n", .{j.cmd}));
    if (j.line) |l| return enterLine(ip, l);
    j.state = .running;
    giveTerminal(j.pgid);
    _ = linux.kill(-j.pgid, .CONT);
    const st = waitJob(ip, j, &.{});
    giveTerminal(shell_pgid);
    if (j.state == .stopped) {
        printJob(j, true);
        return st;
    }
    restoreShellModes();
    remove(j);
    return st;
}

pub fn backgroundCmd(ip: *Interp, spec: ?[]const u8, span: ast.Span) Error!u8 {
    const j = (try parseSpec(ip, spec, span)) orelse return ip.raise(span, "bg: no current job", .{});
    if (j.line != null) return ip.raiseTip("`fg` goes on with it, `kill %N` ends it", span, "bg: job {d} is a whole command line that Ctrl-Z stopped (the rest of it waits for the program), so it cannot run in the background", .{j.id});
    j.state = .running;
    _ = linux.kill(-j.pgid, .CONT);
    printJob(j, false);
    return 0;
}

/// `kill %N` (`%%` and `%+` are the current job): signal every process of a
/// job. Null when there is no such job.
pub fn signalJob(spec: []const u8, sig: linux.SIG) ?linux.E {
    const rest = spec[1..];
    var found: ?*Job = null;
    if (rest.len == 0 or std.mem.eql(u8, rest, "%") or std.mem.eql(u8, rest, "+")) {
        if (table.items.len > 0) found = table.items[table.items.len - 1];
    } else if (std.fmt.parseInt(u32, rest, 10)) |n| {
        for (table.items) |j| if (j.id == n) {
            found = j;
        };
    } else |_| {}
    const j = found orelse return null;
    // With job control the job is a process group. In a script it is not, so
    // the processes it started are found and signalled one by one.
    var result: linux.E = linux.errno(linux.kill(-j.pgid, sig));
    if (result == .SRCH) {
        for (j.pids, 0..) |pid, i| {
            if (!j.done[i]) result = signalTree(pid, sig);
        }
    }
    // A stopped process only acts on the signal once it runs again.
    if (j.state == .stopped and (sig == .TERM or sig == .HUP)) _ = linux.kill(-j.pgid, .CONT);
    // A line that waits for it ends at the next prompt: have the news by then, not one prompt later.
    if (j.line != null and result == .SUCCESS and (sig == .TERM or sig == .HUP or sig == .KILL or sig == .INT)) settle(j);
    return result;
}

/// Wait a moment for the processes of a job that was just sent a terminating signal.
fn settle(j: *Job) void {
    var waited: u32 = 0;
    while (waited < 500) {
        var all = true;
        for (j.pids, 0..) |pid, i| {
            if (j.done[i]) continue;
            const r = sys.waitpid(pid, linux.W.NOHANG) catch {
                j.done[i] = true;
                continue;
            };
            if (r.pid == 0) {
                all = false;
                continue;
            }
            j.done[i] = true;
            j.status = sys.exitStatus(r.status);
            j.raw = r.status;
        }
        if (all) {
            j.state = .done;
            j.notify = true;
            return;
        }
        const t: linux.timespec = .{ .sec = 0, .nsec = 5_000_000 };
        _ = linux.nanosleep(&t, null);
        waited += 5;
    }
}

/// Signal `root` and everything it started. They are held still while being
/// found, or one could start another that would be missed.
fn signalTree(root: sys.pid_t, sig: linux.SIG) linux.E {
    if (@backingInt(sig) == 0) return linux.errno(linux.kill(root, sig));
    const held = linux.errno(linux.kill(root, .STOP));
    if (held != .SUCCESS) return held;
    var tree: []const sys.pid_t = &.{};
    while (true) {
        const now = descendants(root);
        for (now) |pid| _ = linux.kill(pid, .STOP);
        const grew = now.len > tree.len;
        tree = now;
        if (!grew) break;
    }
    const result = linux.errno(linux.kill(root, sig));
    for (tree) |pid| _ = linux.kill(pid, sig);
    if (sig != .STOP and sig != .TSTP) {
        _ = linux.kill(root, .CONT);
        for (tree) |pid| _ = linux.kill(pid, .CONT);
    }
    return result;
}

/// The processes started by `root`, and by those.
fn descendants(root: sys.pid_t) []const sys.pid_t {
    var found: std.ArrayList(sys.pid_t) = .empty;
    const names = sys.listDir(mem.gpa, "/proc") catch return &.{};
    const Pair = struct { pid: sys.pid_t, parent: sys.pid_t };
    var all: std.ArrayList(Pair) = .empty;
    for (names) |name| {
        const pid = std.fmt.parseInt(sys.pid_t, name, 10) catch continue;
        const stat = sys.readFile(mem.gpa, mem.print("/proc/{d}/stat", .{pid})) catch continue;
        // "pid (name) state ppid ...", where the name may hold anything.
        const end = std.mem.lastIndexOfScalar(u8, stat, ')') orelse continue;
        var fields = std.mem.tokenizeScalar(u8, stat[end + 1 ..], ' ');
        _ = fields.next();
        const parent = std.fmt.parseInt(sys.pid_t, fields.next() orelse continue, 10) catch continue;
        all.append(mem.gpa, .{ .pid = pid, .parent = parent }) catch @panic("out of memory");
    }
    var i: usize = 0;
    var of = root;
    while (true) {
        for (all.items) |p| if (p.parent == of) found.append(mem.gpa, p.pid) catch @panic("out of memory");
        if (i == found.items.len) break;
        of = found.items[i];
        i += 1;
    }
    return found.items;
}

pub fn disownCmd(ip: *Interp, spec: ?[]const u8, span: ast.Span) Error!u8 {
    const j = (try parseSpec(ip, spec, span)) orelse return ip.raise(span, "disown: no current job", .{});
    remove(j);
    if (j.line) |l| discardLine(l);
    return 0;
}

/// The job of `wait ARG`: a plain number is a process ID, as `jobs -p` prints,
/// or else a job number.
fn waitTarget(ip: *Interp, spec: []const u8, span: ast.Span) Error!?*Job {
    if (std.fmt.parseInt(sys.pid_t, spec, 10)) |n| {
        for (table.items) |j| for (j.pids) |pid| if (pid == n) return j;
        for (table.items) |j| if (n > 0 and j.id == n) return j;
        return null;
    } else |_| {}
    return parseSpec(ip, spec, span);
}

pub fn waitCmd(ip: *Interp, spec: ?[]const u8, span: ast.Span) Error!u8 {
    if (spec) |text| {
        const j = (try waitTarget(ip, text, span)) orelse {
            sys.write(2, mem.print("wait: {s}: not a background job of this shell\n", .{text}));
            return 127;
        };
        if (j.line != null) return ip.raiseTip("`fg` goes on with it, `kill %N` ends it", span, "wait: job {d} is a whole command line that Ctrl-Z stopped; it only goes on with `fg`", .{j.id});
        const st = waitProcesses(ip, j, &.{}, true);
        if (j.state == .done) remove(j);
        return st;
    }
    // Every job, as in bash: the answer is 0 however they ended, unless Ctrl-C
    // cut the wait short. `wait %N` gives that job's own status.
    while (table.items.len > 0) {
        const j = table.items[0];
        if (j.state == .stopped) {
            _ = table.orderedRemove(0);
            continue;
        }
        const st = waitProcesses(ip, j, &.{}, true);
        if (j.state == .running) return st; // Ctrl-C
        remove(j);
    }
    return 0;
}
