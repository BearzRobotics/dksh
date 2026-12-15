// SPDX-License-Identifier: GPL-2.0-or-later
//! Time limits for `time.timeout(seconds, fn)`.
//!
//! dksh runs one thing at a time, so a limit is a timer that sends SIGALRM. The
//! handler only sets a flag. The interpreter looks at the flag between
//! statements, and the loops that wait for a child or for input look at it
//! when a signal cuts the wait short; they then call `service`, which marks
//! the limits that ran out and stops the children started since each limit
//! began: SIGTERM first, SIGKILL two seconds later. The statement that comes
//! next raises "timed out after N seconds" once, for the outermost limit that
//! ran out, and the `time.timeout` call that set it turns whatever error
//! comes out of its function into that message.
//!
//! This file knows nothing of the interpreter, so that `sys.zig` can use it.

const std = @import("std");
const builtin = @import("builtin");
const linux = @import("os.zig").linux;

/// Set by the SIGALRM handler; cleared by `service`.
var alarm: bool = false;

fn handler(sig: linux.SIG) callconv(.c) void {
    _ = sig;
    @atomicStore(bool, &alarm, true, .release);
}

/// Set by whoever wants attention at the next place a wait is cut short (the debug adapter, when the editor
/// sends a request while the script waits for a program), and what to do then.
pub var poked: bool = false;
pub var on_poke: ?*const fn () void = null;

/// A `time.timeout` limit is running.
pub fn active() bool {
    return depth > 0;
}

/// A signal arrived that `service` has not looked at yet.
pub fn fired() bool {
    return @atomicLoad(bool, &alarm, .acquire);
}

const max_depth = 8;
const max_children = 256;
/// Seconds between SIGTERM and SIGKILL.
const grace = 2.0;

const Entry = struct {
    id: u32 = 0,
    seconds: f64 = 0,
    /// The limit, on the monotonic clock.
    at: f64 = 0,
    expired: bool = false,
    raised: bool = false,
    /// When SIGTERM went to the children (0: not yet), and whether SIGKILL did.
    termed_at: f64 = 0,
    killed: bool = false,
    /// Children that were there before the limit began: not ours to stop.
    known: [max_children]i32 = undefined,
    known_len: usize = 0,
};

var stack: [max_depth]Entry = undefined;
var depth: usize = 0;
var next_id: u32 = 1;
var saved_action: linux.Sigaction = undefined;

pub fn now() f64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(f64, @floatFromInt(ts.sec)) + @as(f64, @floatFromInt(ts.nsec)) / 1e9;
}

const Timeval = extern struct { sec: i64, usec: i64 };
const Itimerval = extern struct { interval: Timeval, value: Timeval };

/// Set the timer for the next thing that has to happen, or stop it.
fn arm() void {
    var wake: f64 = std.math.inf(f64);
    for (stack[0..depth]) |e| {
        if (!e.expired) wake = @min(wake, e.at);
        if (e.termed_at > 0 and !e.killed) wake = @min(wake, e.termed_at + grace);
    }
    var it: Itimerval = .{ .interval = .{ .sec = 0, .usec = 0 }, .value = .{ .sec = 0, .usec = 0 } };
    if (std.math.isFinite(wake)) {
        const left = @max(wake - now(), 0.001);
        it.value.sec = @intFromFloat(@floor(left));
        it.value.usec = @intFromFloat((left - @floor(left)) * 1e6);
        if (it.value.sec == 0 and it.value.usec == 0) it.value.usec = 1000;
    }
    _ = linux.setitimer(0, @ptrCast(&it), null);
}

/// The children `sys.fork` started and `sys.waitpid` has not collected. Where there is no /proc (the BSDs and
/// macOS) this is what `children` answers: our own children, but not what they started in turn.
var started: [max_children]i32 = @splat(0);

pub fn track(pid: i32) void {
    for (&started) |*slot| {
        if (slot.* == 0) {
            slot.* = pid;
            return;
        }
    }
}

pub fn untrack(pid: i32) void {
    if (pid <= 0) return;
    for (&started) |*slot| {
        if (slot.* == pid) slot.* = 0;
    }
}

/// The children of `of`, where there is no /proc: the process list from `ps`, which every one of these systems
/// has at /bin/ps, with each process and its parent on a line. False when `ps` could not be run.
fn psChildren(of: i32, out: *[max_children]i32, len: *usize) bool {
    var fds: [2]linux.fd_t = undefined;
    if (linux.errno(linux.pipe2(&fds, .{ .CLOEXEC = true })) != .SUCCESS) return false;
    const rc = linux.fork();
    if (linux.errno(rc) != .SUCCESS) {
        _ = linux.close(fds[0]);
        _ = linux.close(fds[1]);
        return false;
    }
    if (rc == 0) {
        _ = linux.dup2(fds[1], 1);
        const argv = [_:null]?[*:0]const u8{ "ps", "-ax", "-o", "pid=", "-o", "ppid=" };
        const env = [_:null]?[*:0]const u8{ "PATH=/bin:/usr/bin", "LC_ALL=C" };
        _ = linux.execve("/bin/ps", &argv, &env);
        linux.exit_group(127);
    }
    _ = linux.close(fds[1]);
    var buf: [1 << 17]u8 = undefined;
    var n: usize = 0;
    while (n < buf.len) {
        const r = linux.read(fds[0], buf[n..].ptr, buf.len - n);
        if (linux.errno(r) == .INTR) continue;
        if (linux.errno(r) != .SUCCESS or r == 0) break;
        n += r;
    }
    _ = linux.close(fds[0]);
    var status: i32 = 0;
    while (linux.errno(linux.waitpid(@intCast(rc), &status, 0)) == .INTR) {}
    if (n == 0) return false;
    var lines = std.mem.tokenizeScalar(u8, buf[0..n], '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeAny(u8, line, " \t");
        const pid = std.fmt.parseInt(i32, words.next() orelse continue, 10) catch continue;
        const parent = std.fmt.parseInt(i32, words.next() orelse continue, 10) catch continue;
        if (parent == of and pid != @as(i32, @intCast(rc)) and len.* < max_children) {
            out[len.*] = pid;
            len.* += 1;
        }
    }
    return true;
}

/// Our children right now, from /proc; false when the system does not say.
fn children(of: i32, out: *[max_children]i32, len: *usize) bool {
    len.* = 0;
    if (comptime builtin.os.tag != .linux) {
        if (of != linux.getpid()) return psChildren(of, out, len);
        for (started) |pid| {
            if (pid != 0) {
                out[len.*] = pid;
                len.* += 1;
            }
        }
        return true;
    }
    var path: [64]u8 = undefined;
    const p = std.fmt.bufPrint(path[0 .. path.len - 1], "/proc/{d}/task/{d}/children", .{ of, of }) catch return false;
    path[p.len] = 0;
    const rc = linux.open(@ptrCast(&path), .{ .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return false;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var buf: [4096]u8 = undefined;
    var n: usize = 0;
    while (n < buf.len) {
        const r = linux.read(fd, buf[n..].ptr, buf.len - n);
        if (linux.errno(r) != .SUCCESS or r == 0) break;
        n += r;
    }
    var it = std.mem.tokenizeAny(u8, buf[0..n], " \n");
    while (it.next()) |word| {
        const pid = std.fmt.parseInt(i32, word, 10) catch continue;
        if (len.* < max_children) {
            out[len.*] = pid;
            len.* += 1;
        }
    }
    return true;
}

fn isKnown(e: *const Entry, pid: i32) bool {
    return std.mem.indexOfScalar(i32, e.known[0..e.known_len], pid) != null;
}

/// Send `sig` to `pid` and everything it started (a shell that runs a program
/// leaves that program behind otherwise).
fn stopTree(pid: i32, sig: linux.SIG, depth_left: u8) void {
    var kids: [max_children]i32 = undefined;
    var n: usize = 0;
    if (depth_left > 0 and children(pid, &kids, &n)) {
        for (kids[0..n]) |k| stopTree(k, sig, depth_left - 1);
    }
    _ = linux.kill(pid, sig);
}

/// Stop every child the limit `e` did not find at its start, with what they started.
fn stopChildren(e: *const Entry, sig: linux.SIG) void {
    var now_children: [max_children]i32 = undefined;
    var n: usize = 0;
    if (!children(linux.getpid(), &now_children, &n)) return;
    for (now_children[0..n]) |pid| {
        if (isKnown(e, pid)) continue;
        stopTree(pid, sig, 8);
    }
}

/// Begin a limit of `seconds`. Null when limits are nested too deeply.
pub fn push(seconds: f64) ?u32 {
    if (depth == max_depth) return null;
    if (depth == 0) {
        const act: linux.Sigaction = .{ .handler = .{ .handler = handler }, .mask = linux.sigemptyset(), .flags = 0 };
        _ = linux.sigaction(.ALRM, &act, &saved_action);
        @atomicStore(bool, &alarm, false, .release);
    }
    const e = &stack[depth];
    e.* = .{ .id = next_id, .seconds = seconds, .at = now() + seconds };
    next_id +%= 1;
    _ = children(linux.getpid(), &e.known, &e.known_len);
    depth += 1;
    arm();
    return e.id;
}

/// End the limit `id`, however its function ended. True when it had run out.
pub fn pop(id: u32) bool {
    var expired = false;
    // The innermost entry is the one asking, unless an inner call was left by
    // an error that skipped its own pop: drop those too.
    while (depth > 0) {
        depth -= 1;
        if (stack[depth].id == id) {
            expired = stack[depth].expired;
            break;
        }
    }
    if (depth == 0) {
        const off: Itimerval = .{ .interval = .{ .sec = 0, .usec = 0 }, .value = .{ .sec = 0, .usec = 0 } };
        _ = linux.setitimer(0, @ptrCast(&off), null);
        _ = linux.sigaction(.ALRM, &saved_action, null);
        @atomicStore(bool, &alarm, false, .release);
    } else {
        arm();
    }
    return expired;
}

/// Do what `on_poke` was set to, once, if `poked` was set.
pub fn answerPoke() void {
    if (@atomicLoad(bool, &poked, .acquire)) {
        @atomicStore(bool, &poked, false, .release);
        if (on_poke) |f| f();
    }
}

/// Act on a timer signal: mark the limits that ran out and stop their
/// children; send SIGKILL to the ones that ignored SIGTERM.
pub fn service() void {
    answerPoke();
    if (!fired()) return;
    @atomicStore(bool, &alarm, false, .release);
    const t = now();
    for (stack[0..depth]) |*e| {
        if (!e.expired and t >= e.at - 0.0005) {
            e.expired = true;
            e.termed_at = t;
            stopChildren(e, .TERM);
        } else if (e.expired and e.termed_at > 0 and !e.killed and t >= e.termed_at + grace - 0.0005) {
            e.killed = true;
            stopChildren(e, .KILL);
        }
    }
    arm();
}

/// The seconds of the outermost limit that ran out and has not been reported
/// yet, once; null when there is none. The statement that sees it raises.
pub fn takeExpired() ?f64 {
    for (stack[0..depth]) |*e| {
        if (e.expired and !e.raised) {
            e.raised = true;
            return e.seconds;
        }
    }
    return null;
}

/// Has any limit that is running out its time? Loops that retry stop then.
pub fn anyExpired() bool {
    for (stack[0..depth]) |e| if (e.expired) return true;
    return false;
}

/// The seconds of limit `id`.
pub fn secondsOf(id: u32) f64 {
    for (stack[0..depth]) |e| if (e.id == id) return e.seconds;
    return 0;
}

test "a limit marks itself and its children are left alone when there are none" {
    const id = push(0.01).?;
    defer _ = pop(id);
    try std.testing.expect(!anyExpired());
    // Wait for the signal rather than for a fixed time: a loaded machine delivers it late.
    var waited: usize = 0;
    while (!fired() and waited < 400) : (waited += 1) {
        var ts: linux.timespec = .{ .sec = 0, .nsec = 5_000_000 };
        _ = linux.nanosleep(&ts, null);
    }
    try std.testing.expect(fired());
    service();
    try std.testing.expect(anyExpired());
    try std.testing.expectEqual(@as(?f64, 0.01), takeExpired());
    try std.testing.expectEqual(@as(?f64, null), takeExpired());
}
