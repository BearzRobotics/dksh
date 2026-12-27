// SPDX-License-Identifier: GPL-2.0-or-later
//! `pty`: a program on a pseudo-terminal (docs/decisions/0008-pty.md).
//!
//! Bytes between dksh and the program, nothing more: the program's screen is not drawn here. `pty.spawn` starts
//! the program on a new pty; `read`, `write`, `resize`, `wait`, `kill` and `close` act on the handle it gives, a
//! `Pty` object; `ready` waits on several ptys and the keyboard at once.
//!
//! Every wait is made of short waits (at most 100 ms), after each of which `Interp.attend` looks for a time limit,
//! Ctrl-C and trapped signals, as `sleep` does. The master side never blocks.

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const value = @import("value.zig");
const jobs = @import("jobs.zig");
const cmdhash = @import("cmdhash.zig");
const deadline = @import("deadline.zig");
const term = @import("term.zig");
const builtins = @import("builtins.zig");
const Interp = @import("interp.zig").Interp;
const Options = @import("screen.zig").Options;
const linux = @import("os.zig").linux;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;

/// At most this many ptys open at once in one script (a stated bound: each holds a descriptor and a process).
const max_open = 16;
/// `pty.close` lets the program leave on its own this long after the hangup, then kills its group.
const grace_ms = 500;
/// The longest single wait, so that Ctrl-C, traps and time limits are looked at.
const slice_ms = 100;

const Entry = struct {
    id: u32,
    /// -1 once closed.
    master: sys.fd_t,
    pid: sys.pid_t,
    /// The program's exit status, once collected (by `wait`, by the prompt's reaping, or by `close`).
    status: ?u8 = null,
    /// The end of the program's output was seen: `read` gives null from now on.
    hung_up: bool = false,
};

var entries: std.ArrayList(*Entry) = .empty;
var next_id: u32 = 1;

fn openCount() usize {
    var n: usize = 0;
    for (entries.items) |e| {
        if (e.master >= 0) n += 1;
    }
    return n;
}

/// Told by `sys.waitpid` of every child collected: the status of ours is kept, whoever collected it.
fn reaped(pid: sys.pid_t, status: u32) void {
    for (entries.items) |e| {
        if (e.pid == pid and e.status == null) e.status = sys.exitStatus(status);
    }
}

fn entryOf(ip: *Interp, v: Value, span: Span, who: []const u8) Error!*Entry {
    if (v != .object or v.object.class != ip.pty_class) {
        return ip.raise(span, "{s}: the first argument is the handle pty.spawn gives, got {s}", .{ who, v.typeName() });
    }
    const id = v.object.fields.get("id") orelse Value.null_;
    if (id == .int) {
        for (entries.items) |e| {
            if (e.id == id.int) return e;
        }
    }
    return ip.raise(span, "{s}: that is not a pty of this script", .{who});
}

fn seconds(ip: *Interp, o: Options, who: []const u8, span: Span) Error!?f64 {
    const v = o.get("timeout") orelse return null;
    const secs: f64 = switch (v) {
        .int => |i| @floatFromInt(i),
        .float => |f| f,
        else => return ip.raise(span, "{s}: the setting timeout is a number of seconds, got {s}", .{ who, v.typeName() }),
    };
    if (!(secs >= 0)) return ip.raise(span, "{s}: the setting timeout is not negative", .{who});
    return secs;
}

/// How long to wait in this turn, in milliseconds: the rest of the timeout, but at most one slice.
fn sliceFor(timeout: ?f64, start: f64) i32 {
    const t = timeout orelse return slice_ms;
    const left = t - (deadline.now() - start);
    if (left <= 0) return 0;
    return @intFromFloat(@min(left * 1000 + 1, slice_ms));
}

fn expired(timeout: ?f64, start: f64) bool {
    const t = timeout orelse return false;
    return deadline.now() - start >= t;
}

// ----------------------------------------------------------------------------------------------- spawn

fn strings(ip: *Interp, v: Value, span: Span) Error![]const []const u8 {
    if (v != .array or v.array.items.items.len == 0) {
        return ip.raise(span, "pty.spawn: the first argument is the command as a list of strings, such as [\"bash\", \"-i\"]", .{});
    }
    const out = mem.gpa.alloc([]const u8, v.array.items.items.len) catch @panic("out of memory");
    for (v.array.items.items, out) |item, *o| {
        if (item != .str or std.mem.indexOfScalar(u8, item.str, 0) != null) {
            return ip.raise(span, "pty.spawn: every word of the command is a string without a zero byte, got {s}", .{item.typeName()});
        }
        o.* = item.str;
    }
    if (out[0].len == 0) return ip.raise(span, "pty.spawn: the command's first word is empty", .{});
    return out;
}

/// The environment of the program: dksh's own (unless `clearEnv`), with the additions of `env`; a null removes.
fn environment(ip: *Interp, o: Options, clear: bool, span: Span) Error![*:null]const ?[*:0]const u8 {
    var vars: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
    if (!clear) {
        var it = ip.env_map.m.iterator();
        while (it.next()) |e| vars.put(mem.gpa, e.key_ptr.*, value.toDisplayString(e.value_ptr.*)) catch @panic("out of memory");
    }
    if (o.get("env")) |given| {
        if (given != .map) return ip.raise(span, "pty.spawn: the setting env is a map of names to values, got {s}", .{given.typeName()});
        var it = given.map.m.iterator();
        while (it.next()) |e| {
            const key = e.key_ptr.*;
            if (key.len == 0 or std.mem.indexOfAny(u8, key, "=\x00") != null) {
                return ip.raise(span, "pty.spawn: \"{s}\" cannot be the name of an environment variable", .{key});
            }
            switch (e.value_ptr.*) {
                .null_ => _ = vars.orderedRemove(key),
                .str, .int, .float, .bool_ => {
                    const text = value.toDisplayString(e.value_ptr.*);
                    if (std.mem.indexOfScalar(u8, text, 0) != null) return ip.raise(span, "pty.spawn: the value of {s} has a zero byte", .{key});
                    vars.put(mem.gpa, key, text) catch @panic("out of memory");
                },
                else => return ip.raise(span, "pty.spawn: the value of {s} is text, a number, true, false or null, got {s}", .{ key, e.value_ptr.typeName() }),
            }
        }
    }
    const arr = mem.gpa.alloc(?[*:0]const u8, vars.count() + 1) catch @panic("out of memory");
    var n: usize = 0;
    var it = vars.iterator();
    while (it.next()) |e| {
        const z = sys.dupeZ(mem.gpa, mem.print("{s}={s}", .{ e.key_ptr.*, e.value_ptr.* })) catch continue;
        arr[n] = z.ptr;
        n += 1;
    }
    arr[n] = null;
    return @ptrCast(arr.ptr);
}

/// `pty.spawn(argv, {cwd, env, clearEnv, rows, cols, controlling})`: the command on a new pty.
pub fn spawn(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const argv = try strings(ip, args[0], span);
    const o = try Options.of(ip, "pty.spawn", if (args.len > 1) args[1] else null, &.{ "cwd", "env", "clearEnv", "rows", "cols", "controlling" }, span);
    const rows = try o.count("rows", 24);
    const cols = try o.count("cols", 80);
    if (rows < 1 or rows > 65535 or cols < 1 or cols > 65535) return ip.raise(span, "pty.spawn: rows and cols are from 1 to 65535", .{});
    const controlling = try o.flag("controlling", true);
    const clear = try o.flag("clearEnv", false);
    var cwd: ?[]const u8 = null;
    if (o.get("cwd")) |c| {
        if (c != .str or c.str.len == 0) return ip.raise(span, "pty.spawn: the setting cwd is a folder name, got {s}", .{c.typeName()});
        cwd = c.str;
    }
    if (openCount() >= max_open) {
        return ip.raise(span, "pty.spawn: {d} ptys are open already, the most a script may have; pty.close one first", .{max_open});
    }
    const envp = try environment(ip, o, clear, span);

    // The program is found on dksh's own PATH, never on the one given in `env`.
    const found = cmdhash.find(ip, argv[0], false) orelse
        return ip.raise(span, "pty.spawn: {s}: command not found (or not executable)", .{argv[0]});
    const arg = mem.gpa.allocSentinel(?[*:0]const u8, argv.len, null) catch @panic("out of memory");
    for (argv, 0..) |a, i| arg[i] = (sys.dupeZ(mem.gpa, a) catch unreachable).ptr;
    const cwd_z: ?[:0]u8 = if (cwd) |d| (sys.dupeZ(mem.gpa, d) catch return ip.raise(span, "pty.spawn: the folder name has a zero byte", .{})) else null;

    const pair = sys.openPty(mem.gpa, @intCast(rows), @intCast(cols)) catch
        return ip.raiseFile(span, "/dev/ptmx", "pty.spawn: cannot open a pseudo-terminal: {s}", .{sys.errnoText()});
    // The child says why it could not start through this pipe, which closes on `exec` when all is well.
    const report = sys.pipe() catch {
        sys.close(pair.master);
        sys.close(pair.slave);
        return ip.raise(span, "pty.spawn: cannot make a pipe: {s}", .{sys.errnoText()});
    };
    const pid = sys.fork() catch {
        sys.close(pair.master);
        sys.close(pair.slave);
        sys.close(report[0]);
        sys.close(report[1]);
        return ip.raise(span, "pty.spawn: cannot start a process: {s}", .{sys.errnoText()});
    };
    if (pid == 0) child(pair, report[1], controlling, cwd_z, found, arg.ptr, envp);
    sys.close(pair.slave);
    sys.close(report[1]);
    var failure: [5]u8 = undefined;
    var got: usize = 0;
    while (got < failure.len) {
        const n = sys.read(report[0], failure[got..]) catch break;
        if (n == 0) break;
        got += n;
    }
    sys.close(report[0]);
    if (got == failure.len) {
        _ = sys.waitpid(pid, 0) catch {};
        sys.close(pair.master);
        sys.last_errno = @enumFromInt(std.mem.readInt(u32, failure[1..5], .little));
        const what = if (failure[0] == 'd') "cannot go to the folder" else "cannot run";
        return ip.raiseFile(span, if (failure[0] == 'd') cwd.? else argv[0], "pty.spawn: {s} {s}: {s}", .{ what, if (failure[0] == 'd') cwd.? else argv[0], sys.errnoText() });
    }

    sys.on_reaped = reaped;
    const e = mem.gpa.create(Entry) catch @panic("out of memory");
    e.* = .{ .id = next_id, .master = pair.master, .pid = pid };
    next_id += 1;
    entries.append(mem.gpa, e) catch @panic("out of memory");

    const obj = mem.gpa.create(value.Object) catch @panic("out of memory");
    obj.* = .{ .class = ip.pty_class };
    obj.fields.put(mem.gpa, "id", .{ .int = e.id }) catch @panic("out of memory");
    obj.fields.put(mem.gpa, "pid", .{ .int = pid }) catch @panic("out of memory");
    return .{ .object = obj };
}

/// In the new process: a session of its own, the pty on 0, 1 and 2 (and as the controlling terminal when asked),
/// then the program. Never returns.
fn child(pair: sys.PtyPair, report: sys.fd_t, controlling: bool, cwd: ?[:0]u8, program: [:0]const u8, argv: [*:null]const ?[*:0]const u8, envp: [*:null]const ?[*:0]const u8) noreturn {
    jobs.resetTerminalSignals();
    _ = linux.setsid();
    // Taken only when asked: a launcher such as bwrap that makes a session of its own would otherwise leave the
    // shell it starts unable to take the terminal (docs/decisions/0008-pty.md).
    if (controlling) _ = linux.ioctl(pair.slave, sys.set_ctty, 0);
    sys.dup2(pair.slave, 0) catch fail(report, 'x');
    sys.dup2(pair.slave, 1) catch fail(report, 'x');
    sys.dup2(pair.slave, 2) catch fail(report, 'x');
    if (cwd) |d| {
        const rc = linux.errno(linux.chdir(d.ptr));
        if (rc != .SUCCESS) {
            sys.last_errno = rc;
            fail(report, 'd');
        }
    }
    const e = sys.execve(program, argv, envp);
    sys.last_errno = e;
    fail(report, 'x');
}

fn fail(report: sys.fd_t, stage: u8) noreturn {
    var msg: [5]u8 = undefined;
    msg[0] = stage;
    std.mem.writeInt(u32, msg[1..5], @intFromEnum(sys.last_errno), .little);
    _ = linux.write(report, &msg, msg.len);
    sys.exit(127);
}

// -------------------------------------------------------------------------------------------- read, write

/// `pty.read(p, {timeout, max})`: what the program has written. `""` when the time ran out with nothing;
/// null once the program has hung up and everything was read.
pub fn read(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const e = try entryOf(ip, args[0], span, "pty.read");
    const o = try Options.of(ip, "pty.read", if (args.len > 1) args[1] else null, &.{ "timeout", "max" }, span);
    const timeout = try seconds(ip, o, "pty.read", span);
    const max = try o.count("max", 65536);
    if (max == 0) return ip.raise(span, "pty.read: the setting max is at least 1", .{});
    if (e.master < 0) return ip.raise(span, "pty.read: the pty is closed", .{});
    if (e.hung_up) return .null_;
    const buf = mem.gpa.alloc(u8, @min(max, 1 << 20)) catch @panic("out of memory");
    defer mem.gpa.free(buf);
    const start = deadline.now();
    while (true) {
        var fds = [_]linux.pollfd{.{ .fd = e.master, .events = linux.POLL.IN, .revents = 0 }};
        _ = linux.poll(&fds, 1, sliceFor(timeout, start));
        if (fds[0].revents != 0) {
            const n = linux.read(e.master, buf.ptr, buf.len);
            switch (linux.errno(n)) {
                .SUCCESS => {
                    if (n == 0) {
                        e.hung_up = true;
                        return .null_;
                    }
                    return Value.newStr(buf[0..n]);
                },
                .AGAIN, .INTR => {},
                // Linux says this when the program has gone; the other systems say end of file.
                .IO => {
                    e.hung_up = true;
                    return .null_;
                },
                else => |err| {
                    sys.last_errno = err;
                    return ip.raise(span, "pty.read: {s}", .{sys.errnoText()});
                },
            }
        }
        if (expired(timeout, start)) return Value.newStr("");
        try ip.attend(span);
    }
}

/// `pty.write(p, bytes)`: all of `bytes` to the program, waiting while it does not take them.
pub fn write(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const e = try entryOf(ip, args[0], span, "pty.write");
    if (args[1] != .str) return ip.raise(span, "pty.write: the bytes to write are a string, got {s}", .{args[1].typeName()});
    if (e.master < 0) return ip.raise(span, "pty.write: the pty is closed", .{});
    // Writing to a master whose program has gone succeeds into a buffer nobody reads; the master says so with HUP.
    var gone = [_]linux.pollfd{.{ .fd = e.master, .events = 0, .revents = 0 }};
    if (linux.poll(&gone, 1, 0) > 0 and gone[0].revents & linux.POLL.HUP != 0) return ip.raise(span, "pty.write: the program has hung up", .{});
    var rest = args[1].str;
    while (rest.len > 0) {
        const n = linux.write(e.master, rest.ptr, rest.len);
        switch (linux.errno(n)) {
            .SUCCESS => {
                rest = rest[n..];
                continue;
            },
            .AGAIN, .INTR => {},
            .IO, .PIPE => return ip.raise(span, "pty.write: the program has hung up", .{}),
            else => |err| {
                sys.last_errno = err;
                return ip.raise(span, "pty.write: {s}", .{sys.errnoText()});
            },
        }
        var fds = [_]linux.pollfd{.{ .fd = e.master, .events = linux.POLL.OUT, .revents = 0 }};
        _ = linux.poll(&fds, 1, slice_ms);
        try ip.attend(span);
    }
    return .null_;
}

/// `pty.resize(p, rows, cols)`: the size the program sees; the system tells its foreground group (SIGWINCH).
pub fn resize(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const e = try entryOf(ip, args[0], span, "pty.resize");
    for (args[1..3]) |a| {
        if (a != .int or a.int < 1 or a.int > 65535) return ip.raise(span, "pty.resize: rows and cols are whole numbers from 1 to 65535", .{});
    }
    if (e.master < 0) return ip.raise(span, "pty.resize: the pty is closed", .{});
    const ws: std.posix.winsize = .{ .row = @intCast(args[1].int), .col = @intCast(args[2].int), .xpixel = 0, .ypixel = 0 };
    const rc = linux.ioctl(e.master, sys.set_winsize, @intFromPtr(&ws));
    if (linux.errno(rc) != .SUCCESS) {
        sys.last_errno = linux.errno(rc);
        return ip.raise(span, "pty.resize: {s}", .{sys.errnoText()});
    }
    return .null_;
}

// ----------------------------------------------------------------------------------- wait, kill, close

/// Look once for the program's end: its status when it is over.
fn poke(e: *Entry) ?u8 {
    if (e.status) |s| return s;
    const r = sys.waitpid(e.pid, linux.W.NOHANG) catch {
        // Collected by someone who did not tell us: all that is known is that it is over.
        e.status = 1;
        return 1;
    };
    if (r.pid == e.pid) e.status = sys.exitStatus(r.status);
    return e.status;
}

/// `pty.wait(p, {timeout})`: the program's exit status (128 and the signal's number when a signal ended it);
/// null when the time ran out first.
pub fn wait(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const e = try entryOf(ip, args[0], span, "pty.wait");
    const o = try Options.of(ip, "pty.wait", if (args.len > 1) args[1] else null, &.{"timeout"}, span);
    const timeout = try seconds(ip, o, "pty.wait", span);
    const start = deadline.now();
    while (true) {
        if (poke(e)) |s| return .{ .int = s };
        if (expired(timeout, start)) return .null_;
        try ip.attend(span);
        const ts: linux.timespec = .{ .sec = 0, .nsec = 10 * std.time.ns_per_ms };
        _ = linux.nanosleep(&ts, null);
    }
}

/// Signal the program's process group, while the program has not been collected: after that its number may
/// belong to something else.
fn signalGroup(e: *Entry, sig: linux.SIG) void {
    if (e.status != null) return;
    _ = linux.kill(-e.pid, sig);
}

/// `pty.kill(p, signal = "HUP")`: a signal to the program's process group.
pub fn kill(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const e = try entryOf(ip, args[0], span, "pty.kill");
    const sig: linux.SIG = if (args.len > 1) try builtins.sigArg(ip, args[1], span) else .HUP;
    _ = poke(e);
    if (e.status != null) return ip.raise(span, "pty.kill: the program has ended already", .{});
    signalGroup(e, sig);
    return .null_;
}

/// End several at once: hang up, close the masters, give them `grace_ms` together, then kill what is left.
fn finish(list: []const *Entry) void {
    var live: usize = 0;
    for (list) |e| {
        if (e.master < 0) continue;
        _ = poke(e);
        signalGroup(e, .HUP);
        sys.close(e.master);
        e.master = -1;
        live += 1;
    }
    if (live == 0) return;
    var waited: u32 = 0;
    while (waited < grace_ms) : (waited += 10) {
        var all = true;
        for (list) |e| {
            if (e.status == null and poke(e) == null) all = false;
        }
        if (all) break;
        const ts: linux.timespec = .{ .sec = 0, .nsec = 10 * std.time.ns_per_ms };
        _ = linux.nanosleep(&ts, null);
    }
    for (list) |e| {
        // The leader may be gone while others of its group still run: `signalGroup` does not look then, so the
        // group is only killed while the leader is alive. What a program put in groups of its own is not ours.
        if (e.status == null) {
            _ = linux.kill(-e.pid, .KILL);
            _ = linux.kill(e.pid, .KILL);
            if (sys.waitpid(e.pid, 0)) |r| {
                e.status = sys.exitStatus(r.status);
            } else |_| e.status = 1;
        }
    }
}

/// `pty.close(p)`: hang up on the program, wait for it half a second, kill its process group if it stays, and
/// release the pty. Closing twice is fine.
pub fn close(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const e = try entryOf(ip, args[0], span, "pty.close");
    finish(&.{e});
    return .null_;
}

/// Some pty is still open.
pub fn anyOpen() bool {
    return entries.items.len != 0;
}

/// At the end of the script: every pty still open is closed the same way.
pub fn closeAll() void {
    finish(entries.items);
}

// ---------------------------------------------------------------------------------------------- ready

/// `pty.ready(list, {keyboard, timeout})`: wait until one of the ptys in `list` has something to read (or has
/// hung up) or, with `keyboard: true`, until a key was typed. Gives the ones that are ready, in the order given,
/// then the string "keyboard". An empty list when the time ran out.
pub fn ready(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .array) return ip.raise(span, "pty.ready: the first argument is a list of ptys, got {s}", .{args[0].typeName()});
    const o = try Options.of(ip, "pty.ready", if (args.len > 1) args[1] else null, &.{ "keyboard", "timeout" }, span);
    const timeout = try seconds(ip, o, "pty.ready", span);
    const keyboard = try o.flag("keyboard", false);
    const items = args[0].array.items.items;
    const list = mem.gpa.alloc(*Entry, items.len) catch @panic("out of memory");
    defer mem.gpa.free(list);
    for (items, list) |item, *slot| slot.* = try entryOf(ip, item, span, "pty.ready");

    const fds = mem.gpa.alloc(linux.pollfd, items.len + 1) catch @panic("out of memory");
    defer mem.gpa.free(fds);
    const start = deadline.now();
    while (true) {
        // What is known without asking the system: a program that has hung up, a pty that is closed, keys that
        // were typed ahead.
        var any = keyboard and term.typedPending();
        var n: usize = 0;
        for (list) |e| {
            if (e.master < 0 or e.hung_up) {
                any = true;
                fds[n] = .{ .fd = -1, .events = 0, .revents = 0 };
            } else fds[n] = .{ .fd = e.master, .events = linux.POLL.IN, .revents = 0 };
            n += 1;
        }
        const key_at = n;
        if (keyboard) {
            fds[n] = .{ .fd = 0, .events = linux.POLL.IN, .revents = 0 };
            n += 1;
        }
        _ = linux.poll(fds.ptr, n, if (any) 0 else sliceFor(timeout, start));
        var key_ready = keyboard and term.typedPending();
        if (keyboard and fds[key_at].revents != 0) key_ready = true;
        const out = Value.newArray();
        for (list, items, 0..) |e, item, i| {
            if (e.master < 0 or e.hung_up or fds[i].revents != 0) out.items.append(mem.gpa, item) catch @panic("out of memory");
        }
        if (key_ready) out.items.append(mem.gpa, Value.newStr("keyboard")) catch @panic("out of memory");
        if (out.items.items.len > 0 or expired(timeout, start)) return .{ .array = out };
        try ip.attend(span);
    }
}

fn native(comptime name: []const u8, comptime min: u8, comptime max: u8, comptime f: value.NativeFn) value.Native {
    return .{ .name = name, .call = f, .min_args = min, .max_args = max };
}

pub const natives = [_]value.Native{
    native("pty.spawn", 1, 2, spawn),
    native("pty.read", 1, 2, read),
    native("pty.write", 2, 2, write),
    native("pty.resize", 3, 3, resize),
    native("pty.wait", 1, 2, wait),
    native("pty.kill", 1, 2, kill),
    native("pty.close", 1, 1, close),
    native("pty.ready", 1, 2, ready),
};
