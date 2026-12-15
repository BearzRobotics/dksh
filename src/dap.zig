// SPDX-License-Identifier: GPL-2.0-or-later
//! `dksh --dap`: the Debug Adapter Protocol, for editors.
//!
//! The debugger (debug.zig) runs in this process. Where it would read a command it reads a
//! request, and where it would print it sends an event, so the text debugger, `--json` and
//! this one all describe a stop the same way (`Debugger.stopEvent`, `frameValue`,
//! `collectLocals`). The editor owns standard input and output, so they are moved out of the
//! script's way at launch: the script reads /dev/null, and what it writes to standard output and
//! standard error goes through pipes to a small reader process, which sends it on as `output`
//! events. Every message is written under a lock, so the two processes never interleave.
//!
//! The script's own thread is the only thread. Requests that arrive while it runs are looked at
//! every 256 statements (`tick`): breakpoints can be changed and `pause` and `disconnect` work.
//! While the script waits for a program, a command substitution or `sleep`, no statement runs, so
//! the reader process (which has the editor's input in view too) sends SIGIO to the adapter when a
//! request is waiting; that cuts the wait short and `whileBlocked` answers the request.
//!
//! Ending: the adapter is the leader of a process group of its own, and the script's programs are
//! in it. Every way out (`disconnect`, `terminate`, the editor closing standard input, SIGTERM,
//! SIGINT, SIGHUP, the end of the script) goes through `stopWorld`: SIGTERM to the group, SIGKILL
//! a second later to what is left, so no program of the script outlives the debugging session.
//! On Linux each process the script starts also asks the kernel for SIGKILL when the adapter dies
//! in a way that runs no code (SIGKILL, a crash).

const std = @import("std");
const builtin = @import("builtin");
const deadline = @import("deadline.zig");
const linux = @import("os.zig").linux;
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const json = @import("json.zig");
const value = @import("value.zig");
const source = @import("source.zig");
const debug = @import("debug.zig");
const interp = @import("interp.zig");

const Value = value.Value;
const Map = value.Map;
const Debugger = debug.Debugger;
const View = debug.View;
const Interp = interp.Interp;

/// True from the start of `--dap` to its end.
pub var active = false;
/// Stop at an error nothing catches (the "uncaught" filter, on unless the editor turns it off).
pub var stop_on_error = true;

var in_fd: sys.fd_t = -1;
var out_fd: sys.fd_t = -1;
var inbuf: std.ArrayList(u8) = .empty;
var seq: i64 = 0;
var reader_pid: i32 = 0;
var cwd: []const u8 = "/";
var stop_on_entry = false;
var no_debug = false;
var first_stop = true;
var running = true;
var ticks: u32 = 0;
var exiting = false;
/// The adapter's own process, and the process group it leads (0: none could be made).
var adapter_pid: i32 = 0;
var world: i32 = 0;
var world_stopped = false;
var in_hook = false;
/// The script is waiting for a program or a sleep while a request is looked at.
var blocked = false;

// ------------------------------------------------------------------ values

/// Valid UTF-8 for output: JSON allows nothing else.
fn clean(s: []const u8) []const u8 {
    if (std.unicode.utf8ValidateSlice(s)) return s;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        const n = std.unicode.utf8ByteSequenceLength(s[i]) catch 0;
        if (n > 0 and i + n <= s.len and std.unicode.utf8ValidateSlice(s[i .. i + n])) {
            out.appendSlice(mem.gpa, s[i .. i + n]) catch {};
            i += n;
        } else {
            out.appendSlice(mem.gpa, "\u{fffd}") catch {};
            i += 1;
        }
    }
    return out.items;
}

fn str(s: []const u8) Value {
    return .{ .str = clean(s) };
}

fn int(n: anytype) Value {
    return .{ .int = @intCast(n) };
}

fn flag(b: bool) Value {
    return .{ .bool_ = b };
}

fn push(a: *value.Array, v: Value) void {
    a.items.append(mem.gpa, v) catch @panic("out of memory");
}

fn field(v: Value, name: []const u8) ?Value {
    if (v != .map) return null;
    return v.map.get(name);
}

fn textField(v: Value, name: []const u8) ?[]const u8 {
    const f = field(v, name) orelse return null;
    return if (f == .str) f.str else null;
}

fn intField(v: Value, name: []const u8) ?i64 {
    const f = field(v, name) orelse return null;
    return if (f == .int) f.int else null;
}

fn boolField(v: Value, name: []const u8) ?bool {
    const f = field(v, name) orelse return null;
    return if (f == .bool_) f.bool_ else null;
}

fn listField(v: Value, name: []const u8) []const Value {
    const f = field(v, name) orelse return &.{};
    return if (f == .array) f.array.items.items else &.{};
}

// ------------------------------------------------------------------ the wire

/// One message, with its header, under the lock that keeps the reader process's output apart.
fn send(m: *Map) void {
    seq += 1;
    m.put("seq", int(seq));
    var body: std.ArrayList(u8) = .empty;
    if (json.stringify(&body, .{ .map = m }, 0, 0) != null) return;
    var frame: std.ArrayList(u8) = .empty;
    frame.print(mem.gpa, "Content-Length: {d}\r\n\r\n", .{body.items.len}) catch return;
    frame.appendSlice(mem.gpa, body.items) catch return;
    _ = linux.flock(out_fd, 2);
    defer _ = linux.flock(out_fd, 8);
    sys.write(out_fd, frame.items);
}

fn event(name: []const u8, body: ?*Map) void {
    const m = Value.newMap();
    m.put("type", str("event"));
    m.put("event", str(name));
    if (body) |b| m.put("body", .{ .map = b });
    send(m);
}

fn respond(req: Value, body: ?*Map) void {
    const m = Value.newMap();
    m.put("type", str("response"));
    m.put("request_seq", int(intField(req, "seq") orelse 0));
    m.put("success", flag(true));
    m.put("command", str(textField(req, "command") orelse ""));
    if (body) |b| m.put("body", .{ .map = b });
    send(m);
}

fn fail(req: Value, message: []const u8) void {
    const m = Value.newMap();
    m.put("type", str("response"));
    m.put("request_seq", int(intField(req, "seq") orelse 0));
    m.put("success", flag(false));
    m.put("command", str(textField(req, "command") orelse ""));
    m.put("message", str(message));
    // The same text where editors that show an error dialog look for it.
    const body = Value.newMap();
    const err = Value.newMap();
    err.put("id", int(1));
    err.put("format", str(message));
    err.put("showUser", flag(true));
    body.put("error", .{ .map = err });
    m.put("body", .{ .map = body });
    send(m);
}

fn outputEvent(category: []const u8, text: []const u8) void {
    const b = Value.newMap();
    b.put("category", str(category));
    b.put("output", str(text));
    event("output", b);
}

/// What the debugger says outside a reply (a child that does not stop, a failed condition).
pub fn console(text: []const u8) void {
    outputEvent("console", text);
}

/// A log point: the message and where it was.
pub fn logpoint(file: []const u8, line: u32, text: []const u8) void {
    const b = Value.newMap();
    b.put("category", str("console"));
    b.put("output", str(mem.print("{s}\n", .{text})));
    const src = Value.newMap();
    src.put("path", str(absolute(file)));
    src.put("name", str(std.fs.path.basename(file)));
    b.put("source", .{ .map = src });
    b.put("line", int(line));
    event("output", b);
}

const Incoming = union(enum) { request: Value, bad: []const u8, idle, closed };

/// Wait up to `timeout` milliseconds (-1: for ever) for bytes.
fn fill(timeout: i32) bool {
    var fds = [_]linux.pollfd{.{ .fd = in_fd, .events = linux.POLL.IN, .revents = 0 }};
    const rc = linux.poll(&fds, 1, timeout);
    const e = linux.errno(rc);
    if (e == .INTR) return true;
    if (e != .SUCCESS) return false;
    if (rc == 0) return true;
    var tmp: [4096]u8 = undefined;
    const n = linux.read(in_fd, &tmp, tmp.len);
    switch (linux.errno(n)) {
        .SUCCESS => {},
        .INTR, .AGAIN => return true,
        else => return false,
    }
    if (n == 0) return false;
    inbuf.appendSlice(mem.gpa, tmp[0..n]) catch return false;
    return true;
}

const max_message = 16 * 1024 * 1024;

/// A whole message from the buffer, or null when more bytes are needed.
fn take() ?Incoming {
    const items = inbuf.items;
    const end = std.mem.indexOf(u8, items, "\r\n\r\n") orelse {
        // Nothing here is a header: drop it rather than grow for ever.
        if (items.len > 8192) {
            inbuf.clearRetainingCapacity();
            return .{ .bad = "no Content-Length header: a DAP message starts with `Content-Length: N` and an empty line" };
        }
        return null;
    };
    const head = items[0..end];
    var length: ?usize = null;
    var lines = std.mem.splitSequence(u8, head, "\r\n");
    while (lines.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        if (std.ascii.eqlIgnoreCase(std.mem.trim(u8, line[0..colon], " \t"), "content-length")) {
            length = std.fmt.parseInt(usize, std.mem.trim(u8, line[colon + 1 ..], " \t"), 10) catch null;
        }
    }
    const body_at = end + 4;
    const n = length orelse {
        dropFront(body_at);
        return .{ .bad = "a message header without a valid Content-Length" };
    };
    if (n > max_message) {
        dropFront(body_at);
        return .{ .bad = "a message over 16 MiB is refused" };
    }
    if (items.len < body_at + n) return null;
    const body = mem.dupe(items[body_at .. body_at + n]);
    dropFront(body_at + n);
    var failure: json.Failure = undefined;
    const v = json.parse(body, &failure) orelse return .{ .bad = mem.print("a message that is not JSON ({s} at byte {d})", .{ failure.message, failure.offset }) };
    if (v != .map) return .{ .bad = "a message that is not a JSON object" };
    return .{ .request = v };
}

fn dropFront(n: usize) void {
    const rest = inbuf.items.len - n;
    std.mem.copyForwards(u8, inbuf.items[0..rest], inbuf.items[n..]);
    inbuf.items.len = rest;
}

/// The next message: from the buffer, else after at most `timeout` ms.
fn next(timeout: i32) Incoming {
    while (true) {
        if (take()) |got| return got;
        const before = inbuf.items.len;
        if (!fill(timeout)) return .closed;
        // Nothing came in the time given (a message cut short stays in the buffer for later).
        if (inbuf.items.len == before and timeout >= 0) return .idle;
    }
}

/// A request, skipping what is not one. Null when the editor has gone away.
fn nextRequest(timeout: i32) ?Value {
    while (true) {
        switch (next(timeout)) {
            .request => |r| {
                const kind = textField(r, "type") orelse "";
                if (std.mem.eql(u8, kind, "request")) return r;
                // A response to a request of ours (there are none) or an event: not for us.
                continue;
            },
            .bad => |why| {
                outputEvent("stderr", mem.print("dksh --dap: ignored {s}\n", .{why}));
                continue;
            },
            .idle => return Value.null_,
            .closed => return null,
        }
    }
}

// ------------------------------------------------------------------ ending, and waiting for programs

fn nap(ms: u32) void {
    const ts: linux.timespec = .{ .sec = 0, .nsec = @as(isize, ms) * std.time.ns_per_ms };
    _ = linux.nanosleep(&ts, null);
}

/// Take in the children that have ended; true when the group has no process left.
/// Only system calls: this runs in a signal handler too.
fn groupGone(left: bool) bool {
    while (true) {
        var status: i32 = 0;
        const rc = linux.waitpid(-1, &status, linux.W.NOHANG);
        if (linux.errno(rc) != .SUCCESS or rc == 0) break;
    }
    if (!left) return false;
    return linux.errno(linux.kill(-world, @enumFromInt(0))) == .SRCH;
}

/// End every program of the script: SIGTERM to the group, SIGKILL after a second to what is left.
/// The adapter first moves itself into the reader's group, so that the signals do not reach it.
/// Only system calls, no allocation: a signal handler calls this.
fn stopWorld() void {
    if (world == 0 or world_stopped or linux.getpid() != adapter_pid) return;
    world_stopped = true;
    const left = reader_pid > 0 and linux.errno(linux.setpgid(0, reader_pid)) == .SUCCESS;
    _ = linux.kill(-world, .TERM);
    var waited: u32 = 0;
    while (waited < 100) : (waited += 1) {
        if (groupGone(left)) return;
        nap(10);
    }
    if (!left) return;
    _ = linux.kill(-world, .KILL);
    waited = 0;
    while (waited < 50) : (waited += 1) {
        if (groupGone(left)) return;
        nap(10);
    }
}

/// SIGTERM, SIGINT or SIGHUP of the adapter: end the programs, the reader, and go.
fn onTerminate(sig: linux.SIG) callconv(.c) void {
    if (linux.getpid() != adapter_pid) {
        // A process the script forked (`$( )`): it dies of the signal like any other.
        const dfl: linux.Sigaction = .{ .handler = .{ .handler = linux.SIG.DFL }, .mask = linux.sigemptyset(), .flags = 0 };
        _ = linux.sigaction(sig, &dfl, null);
        _ = linux.kill(linux.getpid(), sig);
        return;
    }
    if (world_stopped) return;
    stopWorld();
    if (reader_pid > 0) _ = linux.kill(reader_pid, .KILL);
    linux.exit_group(128 + @as(u8, @intCast(@intFromEnum(sig) & 0x7f)));
}

/// SIGIO from the reader: the editor has sent something. The waits look at this flag when they
/// are cut short.
fn onInput(_: linux.SIG) callconv(.c) void {
    @atomicStore(bool, &deadline.poked, true, .release);
}

fn setupEnding() void {
    adapter_pid = sys.getpid();
    const rc = linux.setpgid(0, 0);
    const e = linux.errno(rc);
    // Already a group leader (a session leader is one) is as good as having made the group.
    if (e == .SUCCESS or e == .PERM) world = adapter_pid;
    sys.die_with_parent = true;
    const term: linux.Sigaction = .{ .handler = .{ .handler = onTerminate }, .mask = linux.sigemptyset(), .flags = 0 };
    for ([_]linux.SIG{ .TERM, .INT, .HUP }) |sig| _ = linux.sigaction(sig, &term, null);
    // No SA.RESTART: the wait for a program has to end when the signal comes.
    const io: linux.Sigaction = .{ .handler = .{ .handler = onInput }, .mask = linux.sigemptyset(), .flags = 0 };
    _ = linux.sigaction(.IO, &io, null);
    deadline.on_poke = whileBlocked;
}

/// The script waits for a program or a sleep and the editor has sent a request.
fn whileBlocked() void {
    const d = debugger orelse return;
    if (!active or exiting or !running or in_hook or linux.getpid() != adapter_pid) return;
    in_hook = true;
    blocked = true;
    defer {
        in_hook = false;
        blocked = false;
    }
    while (true) {
        const req = nextRequest(0) orelse leave(1, false);
        if (req == .null_) break;
        handleRunning(d, req);
    }
}

// ------------------------------------------------------------------ child sessions

// `$( )`, a `|` step, a subshell and `&` run in processes of their own. When the editor can start debug sessions
// (`supportsStartDebuggingRequest`), such a process that reaches a breakpoint or a step asks for a session of its
// own: it makes two named pipes in a private directory, sends the editor a `startDebugging` request for an `attach`
// session that names them, and waits. The editor starts another `dksh --dap`; that one sees `childPipe` in the
// attach request, answers `initialize` itself, and from then on only copies bytes between the editor and the
// pipes (`relay`). The child answers the editor on the pipes as the first process does on its standard streams.
// A process that never stops never asks, so a script with no breakpoint in a `$( )` opens nothing.

var client_children = false;
var follow_children = true;
/// The process that owns the pipes of a child session: a process forked later (a `$( )` inside the child) does not.
var conn_pid: i32 = 0;
var child_failed = false;
var child_count: u32 = 0;
var thread_name: []const u8 = "dksh script";
var detached = false;
const child_wait_ms: i64 = 30000;

/// Can a process of the script that is not the first ask the editor for a session of its own?
pub fn childSessions() bool {
    return active and !no_debug and client_children and follow_children and !child_failed;
}

/// The private directory the pipes live in: /tmp/dksh-dap-UID, ours and closed to others.
fn pipeDir() ?[]const u8 {
    const dir = mem.print("/tmp/dksh-dap-{d}", .{sys.getuid()});
    if (sys.dirOwner(mem.gpa, dir)) |o| {
        if (o.uid != sys.getuid() or o.mode & 0o077 != 0) return null;
        return dir;
    }
    sys.mkdir(mem.gpa, dir, 0o700) catch return null;
    return dir;
}

fn pipeName(name: []const u8) bool {
    if (name.len == 0 or name.len > 64 or name[0] == '.') return false;
    for (name) |c| {
        if (!(std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.')) return false;
    }
    return true;
}

fn sleepMs(ms: i32) void {
    var none = [_]linux.pollfd{.{ .fd = -1, .events = 0, .revents = 0 }};
    _ = linux.poll(&none, 1, ms);
}

/// The first message from the editor's side of the pipes, within the time the child will wait.
fn waitForEditor() bool {
    var waited: i64 = 0;
    var tmp: [4096]u8 = undefined;
    while (waited < child_wait_ms) {
        const n = linux.read(in_fd, &tmp, tmp.len);
        switch (linux.errno(n)) {
            .SUCCESS => if (n > 0) {
                inbuf.appendSlice(mem.gpa, tmp[0..n]) catch return false;
                return true;
            },
            .AGAIN, .INTR => {},
            else => return false,
        }
        sleepMs(20);
        waited += 20;
    }
    return false;
}

fn childGoodbye(status: u8) void {
    if (conn_pid != sys.getpid()) return;
    const body = Value.newMap();
    body.put("exitCode", int(status));
    event("exited", body);
    event("terminated", null);
}

/// Answer the editor's attach and configuration requests; true when it has finished configuring.
fn childHandshake(token: []const u8) bool {
    var attach_req: ?Value = null;
    while (true) {
        const req = nextRequest(-1) orelse return false;
        const command = textField(req, "command") orelse "";
        const args = field(req, "arguments") orelse Value.null_;
        if (std.mem.eql(u8, command, "attach")) {
            if (!std.mem.eql(u8, textField(args, "token") orelse "", token)) {
                fail(req, "this session is not the one the process asked for (the token differs)");
                return false;
            }
            attach_req = req;
            event("initialized", null);
        } else if (std.mem.eql(u8, command, "setBreakpoints")) {
            setBreakpoints(req);
        } else if (std.mem.eql(u8, command, "setFunctionBreakpoints")) {
            setFunctionBreakpoints(req);
        } else if (std.mem.eql(u8, command, "setExceptionBreakpoints")) {
            setExceptionBreakpoints(req);
        } else if (std.mem.eql(u8, command, "threads")) {
            respond(req, threadsBody());
        } else if (std.mem.eql(u8, command, "configurationDone")) {
            respond(req, null);
            if (attach_req) |a| respond(a, null);
            return attach_req != null;
        } else if (std.mem.eql(u8, command, "disconnect") or std.mem.eql(u8, command, "terminate")) {
            respond(req, null);
            return false;
        } else {
            fail(req, mem.print("The {s} request does not work before the session is configured", .{command}));
        }
    }
}

/// This process is not the first and has reached a stop: get a session for it. False when there is none (the
/// editor did not come, or the process could not make its pipes): it then goes on without stopping.
fn connectChild() bool {
    const me = sys.getpid();
    if (conn_pid == me) return !detached;
    if (child_failed) return false;
    const reason = openChildSession(me) orelse return true;
    child_failed = true;
    outputEvent("console", mem.print("dksh: process {d} did not stop: {s}\n", .{ me, reason }));
    return false;
}

/// Null when the session is up; else why not.
fn openChildSession(me: i32) ?[]const u8 {
    const dir = pipeDir() orelse return "no private directory for the pipes (/tmp/dksh-dap-UID must be yours and closed to others)";
    child_count += 1;
    const name = mem.print("c{d}-{d}", .{ me, child_count });
    const in_path = mem.print("{s}/{s}.in", .{ dir, name });
    const out_path = mem.print("{s}/{s}.out", .{ dir, name });
    sys.mkfifo(mem.gpa, in_path, 0o600) catch return "cannot make a named pipe";
    sys.mkfifo(mem.gpa, out_path, 0o600) catch {
        sys.unlinkFile(mem.gpa, in_path);
        return "cannot make a named pipe";
    };
    const rd = sys.open(mem.gpa, in_path, .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .CLOEXEC = true }, 0) catch {
        sys.unlinkFile(mem.gpa, in_path);
        sys.unlinkFile(mem.gpa, out_path);
        return "cannot open a named pipe";
    };
    const wr = sys.open(mem.gpa, out_path, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0) catch {
        sys.close(rd);
        sys.unlinkFile(mem.gpa, in_path);
        sys.unlinkFile(mem.gpa, out_path);
        return "cannot open a named pipe";
    };
    var raw: [16]u8 = undefined;
    _ = linux.getrandom(&raw, raw.len, 0);
    const token = std.fmt.bytesToHex(raw, .lower);
    const cfg = Value.newMap();
    cfg.put("type", str("dksh"));
    cfg.put("request", str("attach"));
    cfg.put("name", str(mem.print("dksh child {d}", .{me})));
    cfg.put("childPipe", str(name));
    cfg.put("token", str(&token));
    const args = Value.newMap();
    args.put("request", str("attach"));
    args.put("configuration", .{ .map = cfg });
    const m = Value.newMap();
    m.put("type", str("request"));
    m.put("command", str("startDebugging"));
    m.put("arguments", .{ .map = args });
    send(m);
    // From here on the pipes are this process's own channel to the editor.
    const old_in = in_fd;
    const old_out = out_fd;
    in_fd = rd;
    out_fd = wr;
    inbuf.clearRetainingCapacity();
    const came = waitForEditor();
    sys.unlinkFile(mem.gpa, in_path);
    sys.unlinkFile(mem.gpa, out_path);
    if (!came or !childHandshake(&token)) {
        sys.close(rd);
        sys.close(wr);
        in_fd = old_in;
        out_fd = old_out;
        inbuf.clearRetainingCapacity();
        return if (came) "the session was refused or closed" else "the editor did not start a session in 30 seconds";
    }
    conn_pid = me;
    detached = false;
    first_stop = false;
    running = true;
    reader_pid = 0;
    exiting = false;
    thread_name = mem.print("dksh child {d}", .{me});
    sys.exit_hook = childGoodbye;
    return null;
}

/// The editor of a child session said disconnect: let the process go on without a session.
fn detachChild() void {
    detached = true;
    child_failed = true;
    sys.close(in_fd);
    sys.close(out_fd);
}

/// This is the second `dksh --dap` of a child session: answer nothing more, copy bytes to and from the child.
fn relay(first: Value, name: []const u8) void {
    const dir = pipeDir() orelse {
        fail(first, "no private directory for the child session pipes");
        return;
    };
    const fi = sys.open(mem.gpa, mem.print("{s}/{s}.in", .{ dir, name }), .{ .ACCMODE = .WRONLY, .NONBLOCK = true, .CLOEXEC = true }, 0) catch {
        fail(first, "the process that asked for this session has gone, or is not waiting");
        return;
    };
    const fo = sys.open(mem.gpa, mem.print("{s}/{s}.out", .{ dir, name }), .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .CLOEXEC = true }, 0) catch {
        fail(first, "the process that asked for this session has gone, or is not waiting");
        return;
    };
    // Writes to the child are whole and blocking.
    _ = linux.fcntl(fi, linux.F.SETFL, 0);
    var body: std.ArrayList(u8) = .empty;
    if (json.stringify(&body, first, 0, 0) != null) return;
    var frame: std.ArrayList(u8) = .empty;
    frame.print(mem.gpa, "Content-Length: {d}\r\n\r\n", .{body.items.len}) catch return;
    frame.appendSlice(mem.gpa, body.items) catch return;
    sys.write(fi, frame.items);
    // Bytes the editor sent after the attach request are in the buffer already.
    if (inbuf.items.len > 0) {
        sys.write(fi, inbuf.items);
        inbuf.clearRetainingCapacity();
    }
    var tmp: [8192]u8 = undefined;
    while (true) {
        var fds = [_]linux.pollfd{
            .{ .fd = in_fd, .events = linux.POLL.IN, .revents = 0 },
            .{ .fd = fo, .events = linux.POLL.IN, .revents = 0 },
        };
        const rc = linux.poll(&fds, 2, -1);
        if (linux.errno(rc) == .INTR) continue;
        if (linux.errno(rc) != .SUCCESS) return;
        if (fds[1].revents != 0) {
            const n = linux.read(fo, &tmp, tmp.len);
            switch (linux.errno(n)) {
                .SUCCESS => {
                    if (n == 0) return;
                    sys.write(out_fd, tmp[0..n]);
                },
                .AGAIN, .INTR => {},
                else => return,
            }
        }
        if (fds[0].revents != 0) {
            const n = linux.read(in_fd, &tmp, tmp.len);
            switch (linux.errno(n)) {
                .SUCCESS => {
                    if (n == 0) return;
                    sys.write(fi, tmp[0..n]);
                },
                .AGAIN, .INTR => {},
                else => return,
            }
        }
    }
}

// ------------------------------------------------------------------ the script's output

fn jsonEscapeAppend(buf: []u8, at: *usize, bytes: []const u8) void {
    for (bytes) |c| {
        if (c == '"' or c == '\\') {
            buf[at.*] = '\\';
            buf[at.* + 1] = c;
            at.* += 2;
        } else if (c < 0x20) {
            const hex = "0123456789abcdef";
            @memcpy(buf[at.* .. at.* + 4], "\\u00");
            buf[at.* + 4] = hex[c >> 4];
            buf[at.* + 5] = hex[c & 15];
            at.* += 6;
        } else {
            buf[at.*] = c;
            at.* += 1;
        }
    }
}

/// The reader process: what the script writes becomes `output` events. It allocates nothing.
fn readerLoop(fd_out: sys.fd_t, fd_err: sys.fd_t) noreturn {
    // Not the adapter's handlers, and no part of its process group.
    const dfl: linux.Sigaction = .{ .handler = .{ .handler = linux.SIG.DFL }, .mask = linux.sigemptyset(), .flags = 0 };
    for ([_]linux.SIG{ .TERM, .INT, .HUP, .IO }) |sig| _ = linux.sigaction(sig, &dfl, null);
    _ = linux.setpgid(0, 0);
    if (builtin.os.tag == .linux) _ = linux.prctl(@intFromEnum(linux.PR.SET_PDEATHSIG), 9, 0, 0, 0);
    var fds = [_]linux.pollfd{
        .{ .fd = fd_out, .events = linux.POLL.IN, .revents = 0 },
        .{ .fd = fd_err, .events = linux.POLL.IN, .revents = 0 },
        // The editor's input is only looked at, never read here.
        .{ .fd = in_fd, .events = linux.POLL.IN, .revents = 0 },
    };
    const categories = [_][]const u8{ "stdout", "stderr" };
    var carry: [2][4]u8 = undefined;
    var carried: [2]usize = .{ 0, 0 };
    var number: i64 = 1_000_000_000;
    var live: usize = 2;
    while (live > 0) {
        const rc = linux.poll(&fds, 3, 1000);
        if (linux.errno(rc) == .INTR) continue;
        if (linux.errno(rc) != .SUCCESS) break;
        // Ends with the adapter where the system has no way to tell it (the others have PDEATHSIG).
        if (linux.getppid() != adapter_pid) linux.exit_group(0);
        if (fds[2].revents != 0) {
            // A request is waiting: cut short whatever wait the script is in, and look again soon.
            _ = linux.kill(adapter_pid, .IO);
            nap(30);
        }
        for (fds[0..2], 0..) |*p, k| {
            if (p.fd < 0 or p.revents == 0) continue;
            var raw: [512]u8 = undefined;
            const room = raw.len - carried[k];
            @memcpy(raw[0..carried[k]], carry[k][0..carried[k]]);
            const n = linux.read(p.fd, raw[carried[k]..].ptr, room);
            if (linux.errno(n) == .INTR) continue;
            if (linux.errno(n) != .SUCCESS or n == 0) {
                _ = linux.close(p.fd);
                p.fd = -1;
                live -= 1;
                continue;
            }
            var len = carried[k] + n;
            // A character cut by the end of the chunk waits for the next.
            carried[k] = 0;
            var back: usize = 0;
            while (back < 4 and back < len) : (back += 1) {
                const c = raw[len - 1 - back];
                if (c & 0xC0 == 0x80) continue;
                const need: usize = if (c >= 0xF0) 4 else if (c >= 0xE0) 3 else if (c >= 0xC0) 2 else 1;
                if (need > back + 1) {
                    carried[k] = back + 1;
                    @memcpy(carry[k][0 .. back + 1], raw[len - 1 - back .. len]);
                    len -= back + 1;
                }
                break;
            }
            if (len == 0) continue;
            var body: [512 * 6 + 256]u8 = undefined;
            var at: usize = 0;
            const head = std.fmt.bufPrint(&body, "{{\"seq\":{d},\"type\":\"event\",\"event\":\"output\",\"body\":{{\"category\":\"{s}\",\"output\":\"", .{ number, categories[k] }) catch break;
            at = head.len;
            number += 1;
            // Valid UTF-8 only: a stray byte becomes U+FFFD.
            var i: usize = 0;
            while (i < len) {
                const want = std.unicode.utf8ByteSequenceLength(raw[i]) catch 0;
                if (want > 0 and i + want <= len and std.unicode.utf8ValidateSlice(raw[i .. i + want])) {
                    jsonEscapeAppend(&body, &at, raw[i .. i + want]);
                    i += want;
                } else {
                    @memcpy(body[at .. at + 3], "\u{fffd}");
                    at += 3;
                    i += 1;
                }
            }
            const tail = "\"}}";
            @memcpy(body[at .. at + tail.len], tail);
            at += tail.len;
            var frame: [512 * 6 + 256 + 64]u8 = undefined;
            const h = std.fmt.bufPrint(&frame, "Content-Length: {d}\r\n\r\n", .{at}) catch break;
            @memcpy(frame[h.len .. h.len + at], body[0..at]);
            _ = linux.flock(out_fd, 2);
            sys.write(out_fd, frame[0 .. h.len + at]);
            _ = linux.flock(out_fd, 8);
        }
    }
    linux.exit_group(0);
}

/// Put the editor's streams out of the script's way and start the reader.
fn separateStreams() bool {
    const po = sys.pipe() catch return false;
    const pe = sys.pipe() catch return false;
    const null_fd = sys.open(mem.gpa, "/dev/null", .{ .ACCMODE = .RDONLY }, 0) catch return false;
    const pid = sys.fork() catch return false;
    if (pid == 0) {
        sys.die_with_parent = false;
        sys.close(po[1]);
        sys.close(pe[1]);
        sys.close(null_fd);
        readerLoop(po[0], pe[0]);
    }
    reader_pid = pid;
    _ = linux.setpgid(pid, pid);
    sys.close(po[0]);
    sys.close(pe[0]);
    sys.dup2(null_fd, 0) catch return false;
    sys.dup2(po[1], 1) catch return false;
    sys.dup2(pe[1], 2) catch return false;
    sys.close(null_fd);
    sys.close(po[1]);
    sys.close(pe[1]);
    return true;
}

/// The script has ended or is being ended: let the reader finish what it has.
fn flushOutput() void {
    sys.close(1);
    sys.close(2);
    if (reader_pid == 0) return;
    var waited: usize = 0;
    while (waited < 100) : (waited += 1) {
        var status: i32 = 0;
        const rc = linux.waitpid(reader_pid, &status, linux.W.NOHANG);
        const e = linux.errno(rc);
        if (e == .CHILD or (e == .SUCCESS and rc != 0)) {
            reader_pid = 0;
            return;
        }
        const ts: linux.timespec = .{ .sec = 0, .nsec = 5 * std.time.ns_per_ms };
        _ = linux.nanosleep(&ts, null);
    }
    // A background program still holds the pipe: whatever it writes later is lost.
    _ = linux.kill(reader_pid, .KILL);
    var status: i32 = 0;
    _ = linux.waitpid(reader_pid, &status, 0);
    reader_pid = 0;
}

// ------------------------------------------------------------------ breakpoints

/// One breakpoint as the editor knows it.
const Bp = struct {
    id: i64,
    /// A file path, or a function name.
    where: []const u8,
    function: bool,
    line: u32,
    condition: ?[]const u8,
    log: ?[]const u8,
    made: ?*debug.Breakpoint = null,
    problem: ?[]const u8 = null,
    shown_verified: bool = true,
    shown_line: u32 = 0,
};

var table: std.ArrayList(*Bp) = .empty;
var next_id: i64 = 1;
var debugger: ?*Debugger = null;

/// `{i}` in a log message becomes `${i}` in a dksh string.
fn logExpression(message: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    out.append(mem.gpa, '"') catch {};
    var i: usize = 0;
    while (i < message.len) : (i += 1) {
        const c = message[i];
        if (c == '{') {
            if (std.mem.indexOfScalarPos(u8, message, i, '}')) |close| {
                out.appendSlice(mem.gpa, "${") catch {};
                out.appendSlice(mem.gpa, message[i + 1 .. close]) catch {};
                out.append(mem.gpa, '}') catch {};
                i = close;
                continue;
            }
        }
        if (c == '"' or c == '\\' or c == '$') out.append(mem.gpa, '\\') catch {};
        if (c == '\n') {
            out.appendSlice(mem.gpa, "\\n") catch {};
        } else out.append(mem.gpa, c) catch {};
    }
    out.append(mem.gpa, '"') catch {};
    return out.items;
}

fn makeOne(d: *Debugger, b: *Bp) void {
    b.made = null;
    b.problem = null;
    const action: ?[]const u8 = if (b.log) |l| logExpression(l) else null;
    const made = if (b.function)
        d.plainBreakpoint(null, 0, b.where, b.condition, action)
    else
        d.plainBreakpoint(b.where, b.line, null, b.condition, action);
    switch (made) {
        .ok => |bp| b.made = bp,
        .bad => |why| b.problem = why,
    }
}

fn dropMade(b: *Bp) void {
    if (b.made) |m| if (debugger) |d| d.remove(m);
    b.made = null;
}

/// Where a breakpoint is now: verified, and on which line.
fn shape(d: ?*Debugger, b: *Bp) struct { verified: bool, line: u32, message: ?[]const u8 } {
    if (b.problem) |why| return .{ .verified = false, .line = b.line, .message = why };
    const made = b.made orelse return .{ .verified = true, .line = b.line, .message = null };
    if (made.places.items.len > 0) return .{ .verified = true, .line = if (b.function) made.places.items[0].line else made.places.items[0].line, .message = null };
    // Not in any loaded file yet: believed until the file is read, then not.
    if (d) |dd| if (dd.knowsFile(made)) return .{ .verified = false, .line = b.line, .message = "There is no code at or after this line." };
    return .{ .verified = true, .line = b.line, .message = null };
}

fn breakpointBody(d: ?*Debugger, b: *Bp) *Map {
    const s = shape(d, b);
    const m = Value.newMap();
    m.put("id", int(b.id));
    m.put("verified", flag(s.verified));
    if (!b.function) {
        m.put("line", int(s.line));
        const src = Value.newMap();
        src.put("path", str(b.where));
        src.put("name", str(std.fs.path.basename(b.where)));
        m.put("source", .{ .map = src });
    }
    if (s.message) |text| m.put("message", str(text));
    b.shown_verified = s.verified;
    b.shown_line = s.line;
    return m;
}

/// Tell the editor about breakpoints that have been placed, moved or found to have no code.
fn syncBreakpoints(d: *Debugger) void {
    for (table.items) |b| {
        const s = shape(d, b);
        if (s.verified == b.shown_verified and s.line == b.shown_line) continue;
        const body = Value.newMap();
        body.put("reason", str("changed"));
        body.put("breakpoint", .{ .map = breakpointBody(d, b) });
        event("breakpoint", body);
    }
}

fn setBreakpoints(req: Value) void {
    const args = field(req, "arguments") orelse Value.null_;
    const src = field(args, "source") orelse Value.null_;
    const path = textField(src, "path") orelse {
        return fail(req, "setBreakpoints needs source.path: dksh debugs files, and an editor names them by path");
    };
    // The editor sends every breakpoint of the file each time: the old ones go.
    var k: usize = 0;
    while (k < table.items.len) {
        const b = table.items[k];
        if (!b.function and std.mem.eql(u8, b.where, path)) {
            dropMade(b);
            _ = table.orderedRemove(k);
        } else k += 1;
    }
    const answers = Value.newArray();
    for (listField(args, "breakpoints")) |spec| {
        const line = intField(spec, "line") orelse continue;
        const b = mem.gpa.create(Bp) catch @panic("out of memory");
        b.* = .{
            .id = next_id,
            .where = mem.dupe(path),
            .function = false,
            .line = @intCast(std.math.clamp(line, 1, std.math.maxInt(u32))),
            .condition = emptyToNull(textField(spec, "condition")),
            .log = emptyToNull(textField(spec, "logMessage")),
        };
        next_id += 1;
        b.shown_line = b.line;
        if (!no_debug) {
            if (debugger) |d| makeOne(d, b);
        }
        table.append(mem.gpa, b) catch {};
        push(answers, .{ .map = breakpointBody(debugger, b) });
    }
    const body = Value.newMap();
    body.put("breakpoints", .{ .array = answers });
    respond(req, body);
}

fn setFunctionBreakpoints(req: Value) void {
    const args = field(req, "arguments") orelse Value.null_;
    var k: usize = 0;
    while (k < table.items.len) {
        const b = table.items[k];
        if (b.function) {
            dropMade(b);
            _ = table.orderedRemove(k);
        } else k += 1;
    }
    const answers = Value.newArray();
    for (listField(args, "breakpoints")) |spec| {
        const name = textField(spec, "name") orelse continue;
        const b = mem.gpa.create(Bp) catch @panic("out of memory");
        b.* = .{ .id = next_id, .where = mem.dupe(name), .function = true, .line = 0, .condition = emptyToNull(textField(spec, "condition")), .log = null };
        next_id += 1;
        if (!no_debug) {
            if (debugger) |d| makeOne(d, b);
        }
        table.append(mem.gpa, b) catch {};
        push(answers, .{ .map = breakpointBody(debugger, b) });
    }
    const body = Value.newMap();
    body.put("breakpoints", .{ .array = answers });
    respond(req, body);
}

fn emptyToNull(s: ?[]const u8) ?[]const u8 {
    const t = s orelse return null;
    const trimmed = std.mem.trim(u8, t, " \t");
    return if (trimmed.len == 0) null else mem.dupe(trimmed);
}

fn setExceptionBreakpoints(req: Value) void {
    const args = field(req, "arguments") orelse Value.null_;
    stop_on_error = false;
    for (listField(args, "filters")) |f| {
        if (f == .str and std.mem.eql(u8, f.str, "uncaught") and !no_debug) stop_on_error = true;
    }
    const body = Value.newMap();
    body.put("breakpoints", .{ .array = Value.newArray() });
    respond(req, body);
}

/// The debugger exists: make what the editor set before it did.
pub fn stop_on_entry_asked() bool {
    return stop_on_entry;
}

pub fn no_debug_asked() bool {
    return no_debug;
}

pub fn attach(d: *Debugger, quiet: bool) void {
    debugger = d;
    no_debug = quiet;
    if (quiet) return;
    for (table.items) |b| makeOne(d, b);
}

// ------------------------------------------------------------------ paths

fn absolute(name: []const u8) []const u8 {
    if (name.len > 0 and name[0] == '/') return name;
    if (name.len == 0 or name[0] == '<') return name;
    const clean_name = if (std.mem.startsWith(u8, name, "./")) name[2..] else name;
    return mem.print("{s}/{s}", .{ std.mem.trimEnd(u8, cwd, "/"), clean_name });
}

fn sourceOf(file: u16) *Map {
    const f = source.get(file);
    const m = Value.newMap();
    m.put("name", str(std.fs.path.basename(f.name)));
    if (f.name.len > 0 and f.name[0] != '<') {
        m.put("path", str(absolute(f.name)));
    } else {
        // Text that is not a file (a -c script, an eval): the editor asks for it by reference.
        m.put("sourceReference", int(@as(usize, file) + 1));
        m.put("presentationHint", str("deemphasize"));
    }
    return m;
}

// ------------------------------------------------------------------ the launch

pub const Launch = struct {
    program: []const u8,
    args: []const []const u8,
    /// The variables to add or replace in the script's environment.
    env: []const [2][]const u8,
};

fn capabilities() *Map {
    const m = Value.newMap();
    m.put("supportsConfigurationDoneRequest", flag(true));
    m.put("supportsFunctionBreakpoints", flag(true));
    m.put("supportsConditionalBreakpoints", flag(true));
    m.put("supportsLogPoints", flag(true));
    m.put("supportsEvaluateForHovers", flag(true));
    m.put("supportsSetVariable", flag(true));
    m.put("supportsTerminateRequest", flag(true));
    m.put("supportsExceptionInfoRequest", flag(true));
    m.put("supportsRestartRequest", flag(false));
    m.put("supportsDataBreakpoints", flag(true));
    m.put("supportsStepBack", flag(false));
    m.put("supportsHitConditionalBreakpoints", flag(false));
    const filters = Value.newArray();
    const f = Value.newMap();
    f.put("filter", str("uncaught"));
    f.put("label", str("Uncaught errors"));
    f.put("description", str("Stop when an error that nothing catches ends the script, with its calls and variables as they were."));
    f.put("default", flag(true));
    push(filters, .{ .map = f });
    m.put("exceptionBreakpointFilters", .{ .array = filters });
    return m;
}

fn threadsBody() *Map {
    const t = Value.newMap();
    t.put("id", int(1));
    t.put("name", str(thread_name));
    const list = Value.newArray();
    push(list, .{ .map = t });
    const m = Value.newMap();
    m.put("threads", .{ .array = list });
    return m;
}

/// Read requests until the editor has launched a script and finished configuring. Null when it
/// leaves first.
pub fn start(environ: []const [*:0]const u8) ?Launch {
    _ = environ;
    in_fd = @intCast(linux.fcntl(0, linux.F.DUPFD_CLOEXEC, 100));
    out_fd = @intCast(linux.fcntl(1, linux.F.DUPFD_CLOEXEC, 100));
    if (in_fd < 0 or out_fd < 0) {
        sys.write(2, "dksh --dap: cannot keep standard input and output for the protocol\n");
        return null;
    }
    active = true;
    setupEnding();
    var launch_req: ?Value = null;
    var launch: ?Launch = null;
    while (true) {
        const req = nextRequest(-1) orelse return null;
        const command = textField(req, "command") orelse "";
        const is = struct {
            fn f(a: []const u8, b: []const u8) bool {
                return std.mem.eql(u8, a, b);
            }
        }.f;
        if (is(command, "initialize")) {
            client_children = boolField(field(req, "arguments") orelse Value.null_, "supportsStartDebuggingRequest") orelse false;
            respond(req, capabilities());
        } else if (is(command, "launch")) {
            if (launch_req != null) {
                fail(req, "dksh debugs one script, and it has been launched");
                continue;
            }
            const args = field(req, "arguments") orelse Value.null_;
            const got = readLaunch(req, args) orelse continue;
            launch = got;
            launch_req = req;
            // The editor may now set its breakpoints.
            event("initialized", null);
        } else if (is(command, "attach")) {
            if (textField(field(req, "arguments") orelse Value.null_, "childPipe")) |name| {
                if (!pipeName(name)) {
                    fail(req, "childPipe is a name from a startDebugging request of dksh, not a path");
                    return null;
                }
                relay(req, name);
                return null;
            }
            fail(req, "dksh cannot attach to a script that is already running: it debugs a script it starts. Use a launch configuration: {\"type\": \"dksh\", \"request\": \"launch\", \"program\": \"${file}\"}");
        } else if (is(command, "setBreakpoints")) {
            setBreakpoints(req);
        } else if (is(command, "setFunctionBreakpoints")) {
            setFunctionBreakpoints(req);
        } else if (is(command, "setExceptionBreakpoints")) {
            setExceptionBreakpoints(req);
        } else if (is(command, "configurationDone")) {
            respond(req, null);
            if (launch_req) |lr| {
                respond(lr, null);
                if (!separateStreams()) {
                    outputEvent("stderr", "dksh --dap: cannot separate the script's output from the protocol\n");
                    return null;
                }
                return launch;
            }
        } else if (is(command, "threads")) {
            respond(req, threadsBody());
        } else if (is(command, "disconnect") or is(command, "terminate")) {
            respond(req, null);
            if (is(command, "terminate")) event("terminated", null);
            return null;
        } else {
            fail(req, mem.print("The {s} request does not work before the script has been launched: send launch, then setBreakpoints, then configurationDone", .{command}));
        }
    }
}

fn readLaunch(req: Value, args: Value) ?Launch {
    const program = textField(args, "program") orelse {
        fail(req, "launch needs \"program\": the dksh script to run, such as {\"type\": \"dksh\", \"request\": \"launch\", \"program\": \"${file}\"}");
        return null;
    };
    if (std.mem.trim(u8, program, " ").len == 0) {
        fail(req, "launch \"program\" is empty");
        return null;
    }
    // A relative program is looked for in "cwd" when it is given, else in the directory the adapter
    // was started in (the editor's workspace). Without "cwd" the script then runs in its own folder.
    var given_cwd = false;
    if (field(args, "cwd")) |c| if (c != .null_) {
        const dir = textField(args, "cwd") orelse {
            fail(req, "launch \"cwd\" is a folder name (a string)");
            return null;
        };
        given_cwd = true;
        sys.chdir(mem.gpa, dir) catch {
            fail(req, mem.print("launch \"cwd\" {s} cannot be entered: {s}", .{ dir, sys.errnoText() }));
            return null;
        };
    };
    const here = sys.getcwd(mem.gpa) catch "/";
    const full = if (program[0] == '/') program else mem.print("{s}/{s}", .{ std.mem.trimEnd(u8, here, "/"), if (std.mem.startsWith(u8, program, "./")) program[2..] else program });
    if (sys.kindOf(mem.gpa, full) != .file) {
        fail(req, mem.print("launch \"program\" {s} is not a file that can be read", .{full}));
        return null;
    }
    if (!given_cwd) {
        const folder = std.fs.path.dirname(full) orelse "/";
        sys.chdir(mem.gpa, folder) catch {
            fail(req, mem.print("the script's folder {s} cannot be entered: {s}; give \"cwd\" in the launch request", .{ folder, sys.errnoText() }));
            return null;
        };
    }
    cwd = sys.getcwd(mem.gpa) catch "/";
    var list: std.ArrayList([]const u8) = .empty;
    if (field(args, "args")) |given| if (given != .null_) {
        if (given != .array) {
            fail(req, mem.print("launch \"args\" is a list of strings, such as [\"one\", \"two\"], not {s}", .{given.typeName()}));
            return null;
        }
        for (given.array.items.items) |a| {
            if (a != .str) {
                fail(req, "launch \"args\" is a list of strings");
                return null;
            }
            list.append(mem.gpa, mem.dupe(a.str)) catch {};
        }
    };
    var env: std.ArrayList([2][]const u8) = .empty;
    if (field(args, "env")) |e| if (e == .map) {
        var it = e.map.m.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.* != .str) {
                fail(req, mem.print("launch \"env\": {s} must be a string", .{entry.key_ptr.*}));
                return null;
            }
            env.append(mem.gpa, .{ mem.dupe(entry.key_ptr.*), mem.dupe(entry.value_ptr.str) }) catch {};
        }
    };
    for ([_][]const u8{ "followChildren", "stopOnEntry", "noDebug" }) |name| {
        if (field(args, name)) |given| if (given != .null_ and given != .bool_) {
            fail(req, mem.print("launch \"{s}\" is true or false, not {s}", .{ name, given.typeName() }));
            return null;
        };
    }
    follow_children = boolField(args, "followChildren") orelse true;
    stop_on_entry = boolField(args, "stopOnEntry") orelse false;
    no_debug = boolField(args, "noDebug") orelse false;
    if (no_debug) {
        stop_on_entry = false;
        stop_on_error = false;
    }
    return .{ .program = full, .args = list.items, .env = env.items };
}

// ------------------------------------------------------------------ variables

const Ref = struct {
    kind: enum { locals, globals, children },
    frame: usize = 0,
    v: Value = .null_,
    path: []const u8 = "",
};

var refs: std.ArrayList(Ref) = .empty;

fn newRef(r: Ref) i64 {
    refs.append(mem.gpa, r) catch return 0;
    return @intCast(refs.items.len);
}

fn expandable(v: Value) bool {
    return switch (v) {
        .array => |a| a.items.items.len > 0,
        .map => |m| m.m.count() > 0,
        .object => |o| o.fields.count() > 0,
        else => false,
    };
}

fn shown(v: Value) []const u8 {
    var buf: std.ArrayList(u8) = .empty;
    debug.describe(&buf, v, 0);
    if (buf.items.len > 200) {
        var end: usize = 200;
        while (end > 0 and buf.items[end] & 0xC0 == 0x80) end -= 1;
        return mem.print("{s}...", .{buf.items[0..end]});
    }
    return buf.items;
}

fn quoteKey(key: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    out.append(mem.gpa, '"') catch {};
    for (key) |c| {
        if (c == '"' or c == '\\' or c == '$') out.append(mem.gpa, '\\') catch {};
        out.append(mem.gpa, c) catch {};
    }
    out.append(mem.gpa, '"') catch {};
    return out.items;
}

fn variable(name: []const u8, v: Value, path: []const u8) Value {
    const m = Value.newMap();
    m.put("name", str(name));
    m.put("value", str(shown(v)));
    m.put("type", str(v.typeName()));
    var reference: i64 = 0;
    if (expandable(v)) reference = newRef(.{ .kind = .children, .v = v, .path = path });
    m.put("variablesReference", int(reference));
    if (path.len > 0) m.put("evaluateName", str(path));
    switch (v) {
        .array => |a| m.put("indexedVariables", int(a.items.items.len)),
        .map => |x| m.put("namedVariables", int(x.m.count())),
        .object => |o| m.put("namedVariables", int(o.fields.count())),
        else => {},
    }
    return .{ .map = m };
}

fn pathIndex(parent: []const u8, i: usize) []const u8 {
    return if (parent.len == 0) "" else mem.print("{s}[{d}]", .{ parent, i });
}

fn variablesBody(d: *Debugger, ip: *Interp, view: *View, req: Value) ?*Map {
    const args = field(req, "arguments") orelse Value.null_;
    const id = intField(args, "variablesReference") orelse 0;
    if (id < 1 or id > refs.items.len) return null;
    const r = refs.items[@intCast(id - 1)];
    const from: usize = @intCast(@max(intField(args, "start") orelse 0, 0));
    const count: usize = @intCast(@max(intField(args, "count") orelse 0, 0));
    const only = textField(args, "filter") orelse "";
    const list = Value.newArray();
    _ = d;
    switch (r.kind) {
        .locals, .globals => {
            const env = if (r.kind == .globals) ip.globals else debug.Debugger.levelOf(view, r.frame).env orelse ip.globals;
            for (Debugger.collectLocals(ip, env)) |l| push(list, variable(l.name, l.value, l.name));
        },
        .children => switch (r.v) {
            .array => |a| {
                if (!std.mem.eql(u8, only, "named")) {
                    const items = a.items.items;
                    const stop = if (count == 0) items.len else @min(items.len, from + count);
                    var i = @min(from, items.len);
                    while (i < stop) : (i += 1) push(list, variable(mem.print("[{d}]", .{i}), items[i], pathIndex(r.path, i)));
                }
            },
            .map => |m| {
                if (!std.mem.eql(u8, only, "indexed")) {
                    var it = m.m.iterator();
                    var i: usize = 0;
                    while (it.next()) |e| : (i += 1) {
                        if (i < from) continue;
                        if (count != 0 and i >= from + count) break;
                        push(list, variable(e.key_ptr.*, e.value_ptr.*, if (r.path.len == 0) "" else mem.print("{s}[{s}]", .{ r.path, quoteKey(e.key_ptr.*) })));
                    }
                }
            },
            .object => |o| {
                if (!std.mem.eql(u8, only, "indexed")) {
                    var it = o.fields.iterator();
                    var i: usize = 0;
                    while (it.next()) |e| : (i += 1) {
                        if (i < from) continue;
                        if (count != 0 and i >= from + count) break;
                        push(list, variable(e.key_ptr.*, e.value_ptr.*, if (r.path.len == 0) "" else mem.print("{s}.{s}", .{ r.path, e.key_ptr.* })));
                    }
                }
            },
            else => {},
        },
    }
    const body = Value.newMap();
    body.put("variables", .{ .array = list });
    return body;
}

// ------------------------------------------------------------ data breakpoints

/// What the editor asked to watch: the id it was given, and the watch that makes it so.
const DataWatch = struct { id: []const u8, b: *debug.Breakpoint };
var data_watches: std.ArrayList(DataWatch) = .empty;

/// `dataBreakpointInfo`: can this variable be watched? Only a variable of a call or of the file can,
/// not a field of a map or an item of a list (a watch looks at one name).
fn dataInfoBody(d: *Debugger, ip: *Interp, view: *View, req: Value) *Map {
    _ = d;
    const args = field(req, "arguments") orelse Value.null_;
    const name = textField(args, "name") orelse "";
    const id = intField(args, "variablesReference") orelse 0;
    const body = Value.newMap();
    body.put("accessTypes", blk: {
        const a = Value.newArray();
        push(a, str("write"));
        break :blk .{ .array = a };
    });
    body.put("canPersist", flag(false));
    body.put("dataId", .null_);
    if (id < 1 or id > refs.items.len) {
        body.put("description", str("Only a variable can be watched."));
        return body;
    }
    const r = refs.items[@intCast(id - 1)];
    if (r.kind == .children) {
        body.put("description", str("Only a variable can be watched, not a field or an item of one."));
        return body;
    }
    const k: usize = if (r.kind == .globals) 0 else r.frame;
    var scope: ?*value.Env = debug.Debugger.levelOf(view, k).env orelse ip.globals;
    while (scope) |sc| : (scope = sc.parent) {
        if (sc.local(name) != null) break;
    }
    if (scope == null) {
        body.put("description", str("There is no such variable here."));
        return body;
    }
    body.put("dataId", str(mem.print("{d}:{s}", .{ k, name })));
    body.put("description", str(mem.print("{s} changes", .{name})));
    return body;
}

/// `setDataBreakpoints`: the whole list, as for lines. A watch that is already there stays.
fn setDataBody(d: *Debugger, ip: *Interp, view: *View, req: Value) *Map {
    const args = field(req, "arguments") orelse Value.null_;
    const answers = Value.newArray();
    var keep: std.ArrayList(DataWatch) = .empty;
    for (listField(args, "breakpoints")) |spec| {
        const id = textField(spec, "dataId") orelse continue;
        const m = Value.newMap();
        var found: ?DataWatch = null;
        for (data_watches.items) |w| {
            if (!std.mem.eql(u8, w.id, id)) continue;
            for (d.breakpoints.items) |x| if (x == w.b) {
                found = w;
                break;
            };
        }
        if (found == null) {
            const colon = std.mem.indexOfScalar(u8, id, ':');
            const k = if (colon) |c| std.fmt.parseInt(usize, id[0..c], 10) catch null else null;
            if (k != null and k.? <= view.frames.len) {
                switch (d.watchIn(ip, view, k.?, id[colon.? + 1 ..])) {
                    .ok => |b| found = .{ .id = mem.dupe(id), .b = b },
                    else => {},
                }
            }
        }
        if (found) |w| {
            keep.append(mem.gpa, w) catch @panic("out of memory");
            m.put("verified", flag(true));
        } else {
            m.put("verified", flag(false));
            m.put("message", str("That variable is not there any more."));
        }
        push(answers, .{ .map = m });
    }
    for (data_watches.items) |w| {
        var listed = false;
        for (keep.items) |k| if (k.b == w.b) {
            listed = true;
        };
        if (!listed) d.remove(w.b);
    }
    data_watches = keep;
    const body = Value.newMap();
    body.put("breakpoints", .{ .array = answers });
    return body;
}

// ------------------------------------------------------------------ requests while stopped

const Flow = enum { stay, go };

fn frameIndex(view: *const View, args: Value) ?usize {
    const id = intField(args, "frameId") orelse return view.selected;
    if (id < 1 or id > view.frames.len + 1) return null;
    return @intCast(id - 1);
}

/// The name of a frame for the editor. A function with no name is `fn` (the interpreter labels it `fn()`,
/// which would read as a call to a function called fn).
fn frameName(label: []const u8) []const u8 {
    if (std.mem.eql(u8, label, "fn()") or std.mem.endsWith(u8, label, ".fn()")) return label[0 .. label.len - 2];
    return label;
}

fn stackBody(d: *Debugger, view: *View, req: Value) ?*Map {
    const args = field(req, "arguments") orelse Value.null_;
    const thread = intField(args, "threadId") orelse {
        fail(req, "stackTrace needs a threadId; dksh has one thread, with id 1 (see the threads request)");
        return null;
    };
    if (thread != 1) {
        fail(req, mem.print("stackTrace: there is no thread {d}; dksh has one thread, with id 1", .{thread}));
        return null;
    }
    const first: usize = @intCast(@max(intField(args, "startFrame") orelse 0, 0));
    const levels: usize = @intCast(@max(intField(args, "levels") orelse 0, 0));
    const total = view.frames.len + 1;
    const list = Value.newArray();
    var k = @min(first, total);
    while (k < total) : (k += 1) {
        if (levels != 0 and list.items.items.len >= levels) break;
        const f = d.frameValue(view, k);
        const level = Debugger.levelOf(view, k);
        const m = Value.newMap();
        m.put("id", int(k + 1));
        m.put("name", str(frameName(textField(.{ .map = f }, "label") orelse "?")));
        m.put("source", .{ .map = sourceOf(level.span.file) });
        m.put("line", int(intField(.{ .map = f }, "line") orelse 1));
        m.put("column", int(1));
        push(list, .{ .map = m });
    }
    const body = Value.newMap();
    body.put("stackFrames", .{ .array = list });
    body.put("totalFrames", int(total));
    return body;
}

fn scopesBody(view: *View, req: Value) ?*Map {
    const args = field(req, "arguments") orelse Value.null_;
    const k = frameIndex(view, args) orelse return null;
    const list = Value.newArray();
    const top = k == view.frames.len;
    const locals = Value.newMap();
    locals.put("name", str(if (top) "Variables" else "Locals"));
    locals.put("variablesReference", int(newRef(.{ .kind = .locals, .frame = k })));
    locals.put("expensive", flag(false));
    push(list, .{ .map = locals });
    if (!top) {
        const g = Value.newMap();
        g.put("name", str("Globals"));
        g.put("variablesReference", int(newRef(.{ .kind = .globals })));
        g.put("expensive", flag(false));
        push(list, .{ .map = g });
    }
    const body = Value.newMap();
    body.put("scopes", .{ .array = list });
    return body;
}

/// A hover may only look: names, numbers, strings without `${ }`, fields (`a.b`), indexing (`a[0]`, `a["k"]`)
/// and operators (`sum + n * 10`, `a == b`, `not done`). Nothing that calls, assigns, substitutes or runs a
/// program gets through, because moving the mouse must not change anything. Null when the text is
/// acceptable, else what is wrong.
fn hoverProblem(text: []const u8) ?[]const u8 {
    const refused = "hover shows names, fields, indexing and operators only (such as a.b[0] + 1); it never runs calls or commands, or assigns. Use the debug console to evaluate more";
    var depth: usize = 0;
    var quote: u8 = 0;
    for (text, 0..) |c, i| {
        if (quote != 0) {
            if (c == quote) quote = 0 else if (c == '$' or c == '\\' or c == '\n') return refused;
            continue;
        }
        switch (c) {
            'a'...'z', 'A'...'Z', '0'...'9', '_', '.', ' ', '+', '-', '*', '/', '%', '<', '>', '!' => {},
            '[' => depth += 1,
            ']' => {
                if (depth == 0) return refused;
                depth -= 1;
            },
            '"', '\'' => quote = c,
            // Only as part of ==, <=, >= and !=: a lone = assigns.
            '=' => {
                const after = i + 1 < text.len and text[i + 1] == '=';
                const before = i > 0 and std.mem.indexOfScalar(u8, "=<>!", text[i - 1]) != null;
                if (!after and !before) return refused;
            },
            else => return refused,
        }
    }
    if (depth != 0 or quote != 0) return refused;
    return null;
}

fn evaluateBody(d: *Debugger, ip: *Interp, view: *View, req: Value, args: Value) ?*Map {
    const text = std.mem.trim(u8, textField(args, "expression") orelse "", " \t\n");
    const k = frameIndex(view, args) orelse {
        fail(req, "evaluate: that frame no longer exists; the script has moved on");
        return null;
    };
    if (text.len == 0) {
        fail(req, "evaluate needs an expression");
        return null;
    }
    const context = textField(args, "context") orelse "repl";
    const env = Debugger.levelOf(view, k).env orelse ip.globals;
    if (std.mem.eql(u8, context, "hover")) if (hoverProblem(text)) |why| {
        fail(req, why);
        return null;
    };
    const body = Value.newMap();
    if (std.mem.eql(u8, context, "repl")) {
        // The debug console: what `p` does, an expression or an assignment, shown as it would be.
        var buf: std.ArrayList(u8) = .empty;
        const saved = view.selected;
        view.selected = k;
        const before = debug.captured;
        debug.captured = &buf;
        d.print(ip, view, text);
        debug.captured = before;
        view.selected = saved;
        const result = std.mem.trimEnd(u8, buf.items, "\n");
        body.put("result", str(result));
        body.put("variablesReference", int(0));
        return body;
    }
    switch (d.evaluate(ip, env, text)) {
        .failed => |why| {
            fail(req, why);
            return null;
        },
        .ok => |v| {
            body.put("result", str(shown(v)));
            body.put("type", str(v.typeName()));
            body.put("variablesReference", int(if (expandable(v)) newRef(.{ .kind = .children, .v = v, .path = text }) else 0));
            return body;
        },
    }
}

fn setVariableBody(d: *Debugger, ip: *Interp, view: *View, req: Value) ?*Map {
    const args = field(req, "arguments") orelse Value.null_;
    const id = intField(args, "variablesReference") orelse 0;
    const name = textField(args, "name") orelse "";
    const rhs = textField(args, "value") orelse "";
    if (id < 1 or id > refs.items.len) {
        fail(req, "setVariable: that scope or variable is gone; the script has moved on");
        return null;
    }
    const r = refs.items[@intCast(id - 1)];
    var target: []const u8 = undefined;
    var env: *value.Env = ip.globals;
    switch (r.kind) {
        .locals => {
            target = name;
            env = Debugger.levelOf(view, r.frame).env orelse ip.globals;
        },
        .globals => target = name,
        .children => {
            if (r.path.len == 0) {
                fail(req, "setVariable: this value is not reached by a name, so it cannot be assigned to");
                return null;
            }
            target = switch (r.v) {
                .array => mem.print("{s}{s}", .{ r.path, name }),
                .map => mem.print("{s}[{s}]", .{ r.path, quoteKey(name) }),
                else => mem.print("{s}.{s}", .{ r.path, name }),
            };
            env = Debugger.levelOf(view, view.selected).env orelse ip.globals;
        },
    }
    switch (d.assignTo(ip, env, target, rhs)) {
        .failed => |why| {
            fail(req, why);
            return null;
        },
        .ok => |v| {
            const body = Value.newMap();
            body.put("value", str(shown(v)));
            body.put("type", str(v.typeName()));
            body.put("variablesReference", int(if (expandable(v)) newRef(.{ .kind = .children, .v = v, .path = target }) else 0));
            return body;
        },
    }
}

fn exceptionBody(d: *Debugger) *Map {
    const m = Value.newMap();
    m.put("exceptionId", str(if (d.dump_code.len > 0) d.dump_code else "error"));
    m.put("description", str(d.dump_error));
    m.put("breakMode", str("unhandled"));
    return m;
}

fn sourceBody(req: Value) ?*Map {
    const args = field(req, "arguments") orelse Value.null_;
    var id: i64 = intField(args, "sourceReference") orelse 0;
    if (id == 0) if (field(args, "source")) |s| {
        id = intField(s, "sourceReference") orelse 0;
    };
    if (id < 1 or !source.has(@intCast(id - 1))) {
        fail(req, "source: only text that is not a file has a sourceReference; open a file by its path");
        return null;
    }
    const m = Value.newMap();
    m.put("content", str(source.get(@intCast(id - 1)).text));
    return m;
}

fn resumeWith(d: *Debugger, view: *View, how: enum { run, over, into, out }, req: Value) bool {
    switch (how) {
        .run => d.mode = .run,
        .over => {
            if (view.post_mortem) {
                fail(req, "The script has ended on an error; there is nothing to step. Continue to leave.");
                return false;
            }
            d.mode = .next;
            d.count = 1;
            d.origin = d.originIn(view, 0);
        },
        .into => {
            if (view.post_mortem) {
                fail(req, "The script has ended on an error; there is nothing to step. Continue to leave.");
                return false;
            }
            d.mode = .step;
            d.count = 1;
            d.origin = d.originIn(view, 0);
        },
        .out => {
            if (view.post_mortem) {
                fail(req, "The script has ended on an error; there is nothing to step. Continue to leave.");
                return false;
            }
            if (view.frames.len - view.selected == 0) {
                fail(req, "There is no caller to return to from the top level.");
                return false;
            }
            d.mode = .finish;
            d.origin = d.originIn(view, view.selected);
        },
    }
    return true;
}

/// Leave at the editor's wish: nothing more of the script runs.
fn leave(status: u8, tell_end: bool) noreturn {
    exiting = true;
    stopWorld();
    flushOutput();
    if (tell_end) {
        const body = Value.newMap();
        body.put("exitCode", int(status));
        event("exited", body);
        event("terminated", null);
    }
    sys.exit(status);
}

/// One request while the script is stopped.
fn handleStopped(d: *Debugger, ip: *Interp, view: *View, req: Value) Flow {
    const command = textField(req, "command") orelse "";
    const args = field(req, "arguments") orelse Value.null_;
    const is = struct {
        fn f(a: []const u8, b: []const u8) bool {
            return std.mem.eql(u8, a, b);
        }
    }.f;
    if (is(command, "threads")) {
        respond(req, threadsBody());
    } else if (is(command, "stackTrace")) {
        if (stackBody(d, view, req)) |b| respond(req, b);
    } else if (is(command, "scopes")) {
        if (scopesBody(view, req)) |b| respond(req, b) else fail(req, "scopes: that frame no longer exists; the script has moved on");
    } else if (is(command, "variables")) {
        if (variablesBody(d, ip, view, req)) |b| respond(req, b) else fail(req, "variables: that reference is gone; the script has moved on");
    } else if (is(command, "evaluate")) {
        if (evaluateBody(d, ip, view, req, args)) |b| respond(req, b);
    } else if (is(command, "setVariable")) {
        if (setVariableBody(d, ip, view, req)) |b| respond(req, b);
    } else if (is(command, "exceptionInfo")) {
        if (view.post_mortem) respond(req, exceptionBody(d)) else fail(req, "The script did not stop on an error");
    } else if (is(command, "source")) {
        if (sourceBody(req)) |b| respond(req, b);
    } else if (is(command, "setBreakpoints")) {
        setBreakpoints(req);
    } else if (is(command, "setFunctionBreakpoints")) {
        setFunctionBreakpoints(req);
    } else if (is(command, "dataBreakpointInfo")) {
        respond(req, dataInfoBody(d, ip, view, req));
    } else if (is(command, "setDataBreakpoints")) {
        respond(req, setDataBody(d, ip, view, req));
    } else if (is(command, "setExceptionBreakpoints")) {
        setExceptionBreakpoints(req);
    } else if (is(command, "configurationDone")) {
        respond(req, null);
    } else if (is(command, "continue")) {
        const body = Value.newMap();
        body.put("allThreadsContinued", flag(true));
        if (resumeWith(d, view, .run, req)) {
            respond(req, body);
            return .go;
        }
    } else if (is(command, "next")) {
        if (resumeWith(d, view, .over, req)) {
            respond(req, null);
            return .go;
        }
    } else if (is(command, "stepIn")) {
        if (resumeWith(d, view, .into, req)) {
            respond(req, null);
            return .go;
        }
    } else if (is(command, "stepOut")) {
        if (resumeWith(d, view, .out, req)) {
            respond(req, null);
            return .go;
        }
    } else if (is(command, "pause")) {
        // Already stopped.
        respond(req, null);
    } else if (is(command, "disconnect")) {
        respond(req, null);
        if (conn_pid == sys.getpid()) {
            // This process only: it goes on without a session; the first process is not touched.
            d.mode = .run;
            detachChild();
            return .go;
        }
        leave(1, false);
    } else if (is(command, "terminate")) {
        respond(req, null);
        leave(1, true);
    } else if (is(command, "attach") or is(command, "launch") or is(command, "initialize")) {
        fail(req, mem.print("The {s} request has been done already: dksh debugs one script per run", .{command}));
    } else {
        fail(req, mem.print("dksh's debug adapter does not do the {s} request", .{command}));
    }
    return .stay;
}

fn stopReason(d: *Debugger, why: ?debug.Why) struct { reason: []const u8, text: []const u8 } {
    if (first_stop and stop_on_entry) return .{ .reason = "entry", .text = "" };
    const w = why orelse return .{ .reason = "step", .text = "" };
    return switch (w) {
        .step => .{ .reason = "step", .text = d.stop_note },
        .breakpoint => .{ .reason = "breakpoint", .text = d.stop_note },
        .call => .{ .reason = "breakpoint", .text = "debug.breakpoint() in the script" },
        .interrupt => .{ .reason = "pause", .text = "" },
        .failed => .{ .reason = "exception", .text = d.dump_error },
        .watch => .{ .reason = "data breakpoint", .text = d.stop_note },
    };
}

fn idOf(b: *debug.Breakpoint) ?i64 {
    for (table.items) |t| if (t.made == b) return t.id;
    return null;
}

/// The debugger has stopped the script. Answer the editor until it says to go on.
pub fn session(d: *Debugger, ip: *Interp, view: *View, why: ?debug.Why, hit: ?*debug.Breakpoint) value.Error!void {
    if (ip.in_child and !connectChild()) return;
    refs.clearRetainingCapacity();
    syncBreakpoints(d);
    running = false;
    const r = stopReason(d, why);
    first_stop = false;
    const body = Value.newMap();
    body.put("reason", str(r.reason));
    body.put("threadId", int(1));
    body.put("allThreadsStopped", flag(true));
    body.put("preserveFocusHint", flag(false));
    if (std.mem.eql(u8, r.reason, "exception")) {
        body.put("description", str("Stopped on an error that nothing caught"));
    } else if (std.mem.eql(u8, r.reason, "pause")) {
        body.put("description", str("Paused"));
    } else if (std.mem.eql(u8, r.reason, "breakpoint")) {
        body.put("description", str("Stopped at a breakpoint"));
    }
    if (std.mem.trim(u8, r.text, " \n").len > 0) body.put("text", str(std.mem.trim(u8, r.text, " \n")));
    if (hit) |h| if (idOf(h)) |id| {
        const ids = Value.newArray();
        push(ids, int(id));
        body.put("hitBreakpointIds", .{ .array = ids });
    };
    event("stopped", body);
    while (true) {
        const req = nextRequest(-1) orelse leave(1, false);
        if (req == .null_) continue;
        if (handleStopped(d, ip, view, req) == .go) break;
    }
    refs.clearRetainingCapacity();
    running = true;
    d.stop_note = "";
}

// ------------------------------------------------------------------ requests while it runs

fn handleRunning(d: *Debugger, req: Value) void {
    const command = textField(req, "command") orelse "";
    const is = struct {
        fn f(a: []const u8, b: []const u8) bool {
            return std.mem.eql(u8, a, b);
        }
    }.f;
    if (is(command, "threads")) {
        respond(req, threadsBody());
    } else if (is(command, "setBreakpoints")) {
        setBreakpoints(req);
    } else if (is(command, "setFunctionBreakpoints")) {
        setFunctionBreakpoints(req);
    } else if (is(command, "setExceptionBreakpoints")) {
        setExceptionBreakpoints(req);
    } else if (is(command, "configurationDone")) {
        respond(req, null);
    } else if (is(command, "pause")) {
        d.interrupted = true;
        respond(req, null);
        if (blocked) console("dksh: the script is waiting for a program or a sleep, which cannot be stopped from here. It stops at its next statement, when the program is done. To end the program, use Stop or Disconnect.\n");
    } else if (is(command, "continue")) {
        const body = Value.newMap();
        body.put("allThreadsContinued", flag(true));
        respond(req, body);
    } else if (is(command, "disconnect")) {
        respond(req, null);
        leave(1, false);
    } else if (is(command, "terminate")) {
        respond(req, null);
        leave(1, true);
    } else if (is(command, "stackTrace") or is(command, "scopes") or is(command, "variables") or is(command, "evaluate") or is(command, "setVariable") or is(command, "dataBreakpointInfo") or is(command, "setDataBreakpoints") or is(command, "next") or is(command, "stepIn") or is(command, "stepOut")) {
        fail(req, mem.print("The script is running, so {s} has nothing to look at. Wait for it to stop, or pause it first", .{command}));
    } else {
        fail(req, mem.print("dksh's debug adapter does not do the {s} request", .{command}));
    }
}

/// Called before each statement: now and then, look at what the editor has sent.
pub fn tick(d: *Debugger, ip: *Interp) void {
    _ = ip;
    ticks +%= 1;
    if (ticks % 256 != 1 or exiting) return;
    syncBreakpoints(d);
    while (true) {
        const req = nextRequest(0) orelse leave(1, false);
        if (req == .null_) break;
        handleRunning(d, req);
    }
}

// ------------------------------------------------------------------ the end

/// The script is over: say how, let the output through, and wait briefly for the editor's goodbye.
pub fn finish(status: u8) void {
    finishSession(status);
    // What the script left running (`&`) goes with the session.
    stopWorld();
}

fn finishSession(status: u8) void {
    exiting = true;
    flushOutput();
    const body = Value.newMap();
    body.put("exitCode", int(status));
    event("exited", body);
    event("terminated", null);
    var waited: usize = 0;
    while (waited < 20) : (waited += 1) {
        const req = nextRequest(100) orelse return;
        if (req == .null_) continue;
        const command = textField(req, "command") orelse "";
        if (std.mem.eql(u8, command, "disconnect") or std.mem.eql(u8, command, "terminate")) {
            respond(req, null);
            return;
        }
        fail(req, mem.print("The script has ended; the {s} request has nothing to act on", .{command}));
    }
}
