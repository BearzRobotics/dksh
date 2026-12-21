// SPDX-License-Identifier: GPL-2.0-or-later
//! The terminal: modes and the alternate screen that are put back however the
//! code using them ends, keys, safe text, styles and Kitty graphics
//! (docs/PLAN-terminal.md). The script functions are in screen.zig.

const std = @import("std");
const linux = @import("os.zig").linux;
const kitty = @import("kitty_zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const signals = @import("signals.zig");
const width = @import("width.zig");
const terminfo = @import("terminfo.zig");

// ============================================================ the session

// A session is a stretch of code that needs the terminal set up for single
// keys; some also use the alternate screen. They nest. Everything the signal
// handlers touch is plain data and they make only system calls.

/// How many sessions are open, and how many of them use the alternate screen.
var depth: u32 = 0;
var screens: u32 = 0;
/// The process that opened them. A fork has the memory but not the terminal.
var owner: linux.pid_t = 0;
var original: linux.termios = undefined;
/// Our own copies of the terminal, so a redirection cannot take them away.
var tty_in: i32 = 0;
var tty_out: i32 = 1;
/// The debugger or a line of input has the terminal for a while.
var paused: bool = false;
/// Ctrl-C arrived during a session and has not been acted on.
var interrupted: bool = false;
/// The script reads Ctrl-C as a key (`term.readKey(null, {ctrlC: true})`): one that arrives while the script is not
/// waiting for a key (it is drawing) is held for the next read and does not stop the statement it lands in.
/// Set by each such read, cleared by a read without it and when the session ends.
pub var ctrl_c_is_key: bool = false;
var redraw: bool = false;
var seen_size: Size = .{};
/// Mouse reporting asked for: 0 off, 1 presses, releases and drags, 2 every
/// movement too. Only a screen can have it; it is put back with the screen.
var mouse_mode: u8 = 0;
/// What it was when each screen opened, so a screen that asked for the mouse
/// gives it back as it found it (a menu inside a program that has it).
var mouse_saved: [16]u8 = @splat(0);

const handled = [_]linux.SIG{ .INT, .QUIT, .TERM, .HUP, .PIPE, .ALRM, .USR1, .USR2, .TSTP, .CONT };
var previous: [handled.len]linux.Sigaction = undefined;
var installed: [handled.len]bool = @splat(false);

// Looked up when a session opens, so that a signal only has to write them.
var enter_screen: []const u8 = "";
var leave_screen: []const u8 = "";

fn sessionModes() linux.termios {
    var t = original;
    t.lflag.ICANON = false;
    t.lflag.ECHO = false;
    t.lflag.IEXTEN = false;
    t.iflag.IXON = false;
    // ICRNL stays: input is translated as it arrives, so an Enter typed ahead
    // of `input` must already be a newline then.
    t.cc[@backingInt(linux.V.MIN)] = 1;
    t.cc[@backingInt(linux.V.TIME)] = 0;
    return t;
}

fn setModes(t: linux.termios) void {
    var copy = t;
    _ = linux.tcsetattr(tty_in, .NOW, &copy);
}

const mouse_off = "\x1b[?1006l\x1b[?1003l\x1b[?1002l\x1b[?1000l";

fn mouseOn(mode: u8) []const u8 {
    return switch (mode) {
        1 => "\x1b[?1000h\x1b[?1002h\x1b[?1006h",
        2 => "\x1b[?1000h\x1b[?1003h\x1b[?1006h",
        else => "",
    };
}

/// Put the terminal as it was, keeping the session open.
fn putBack() void {
    if (screens > 0) {
        // The mouse first: a terminal must not go on sending reports that the
        // shell would read as typing.
        if (mouse_mode != 0) sys.write(tty_out, mouse_off);
        sys.write(tty_out, leave_screen);
    }
    setModes(original);
}

fn setUpAgain() void {
    setModes(sessionModes());
    if (screens > 0) {
        sys.write(tty_out, enter_screen);
        if (mouse_mode != 0) sys.write(tty_out, mouseOn(mouse_mode));
    }
}

/// Ask for the mouse mode now (writing only what changes).
fn applyMouse(mode: u8) void {
    if (mode == mouse_mode) return;
    if (!paused) {
        if (mouse_mode != 0) sys.write(tty_out, mouse_off);
        if (mode != 0) sys.write(tty_out, mouseOn(mode));
    }
    mouse_mode = mode;
}

pub const MouseAsk = enum { no_screen, refused, asked };

/// term.mouse. Without a screen nothing is changed; a terminal that cannot
/// report the mouse is not asked.
pub fn setMouse(mode: u8) MouseAsk {
    if (!inScreen()) return .no_screen;
    if (mode != 0 and !terminfo.mouseAllowed()) return .refused;
    applyMouse(mode);
    return .asked;
}

pub fn mouseWanted() u8 {
    return mouse_mode;
}

/// Whether stopping would leave nobody to continue us: this is the leader of its
/// process group and its parent is in another session (a script run from a
/// service, a container, a test harness). Such a group is orphaned.
fn nothingToResume() bool {
    const me: isize = @intCast(linux.getpid());
    const group: isize = @bitCast(linux.syscall1(.getpgid, 0));
    if (group != me) return false;
    const mine: isize = @bitCast(linux.syscall1(.getsid, 0));
    const parents: isize = @bitCast(linux.syscall1(.getsid, @intCast(linux.getppid())));
    return mine > 0 and parents > 0 and mine != parents;
}

fn onSignal(sig: linux.SIG) callconv(.c) void {
    // A child forked from a session is not the one holding the terminal.
    if (linux.getpid() != owner) {
        signals.set(sig, .default);
        _ = linux.kill(linux.getpid(), sig);
        return;
    }
    switch (sig) {
        .INT => {
            @atomicStore(bool, &interrupted, true, .monotonic);
            _ = @atomicRmw(u32, &signals.pending, .Or, @as(u32, 1) << @intCast(@backingInt(sig)), .monotonic);
        },
        .TSTP => {
            // The default action stops here until continued. Linux skips it
            // when nothing could continue us; FreeBSD stops anyway, for good.
            if (nothingToResume()) return;
            if (!paused) putBack();
            signals.set(sig, .default);
            _ = linux.kill(linux.getpid(), sig);
            var again = action();
            _ = linux.sigaction(sig, &again, null);
            if (!paused) setUpAgain();
            @atomicStore(bool, &redraw, true, .monotonic);
        },
        .CONT => {
            if (!paused) setUpAgain();
            @atomicStore(bool, &redraw, true, .monotonic);
        },
        else => {
            if (!paused) putBack();
            signals.set(sig, .default);
            _ = linux.kill(linux.getpid(), sig);
        },
    }
}

fn action() linux.Sigaction {
    // Not blocked while handled, so a stop can be raised again from inside.
    return .{ .handler = .{ .handler = onSignal }, .mask = linux.sigemptyset(), .flags = linux.SA.NODEFER };
}

fn isOurs(a: linux.Sigaction) bool {
    return a.handler.handler == @as(@TypeOf(a.handler.handler), onSignal);
}

/// Take the signals that would otherwise end or stop the process with the
/// terminal still changed. A script's `trap` is left alone.
fn installHandlers(interactive: bool) void {
    const ours = action();
    for (handled, 0..) |sig, i| {
        installed[i] = false;
        var old: linux.Sigaction = undefined;
        if (linux.errno(linux.sigaction(sig, null, &old)) != .SUCCESS) continue;
        // An interactive shell ignores the keyboard signals; inside a session
        // Ctrl-C must still stop what is running.
        const ignored_key = interactive and (sig == .INT or sig == .QUIT) and old.handler.handler == linux.SIG.IGN;
        if (old.handler.handler != linux.SIG.DFL and !ignored_key) continue;
        previous[i] = old;
        installed[i] = true;
        _ = linux.sigaction(sig, &ours, null);
    }
}

fn removeHandlers() void {
    for (handled, 0..) |sig, i| {
        if (!installed[i]) continue;
        installed[i] = false;
        var now: linux.Sigaction = undefined;
        if (linux.errno(linux.sigaction(sig, null, &now)) != .SUCCESS) continue;
        // A `trap` set during the session stays.
        if (isOurs(now)) _ = linux.sigaction(sig, &previous[i], null);
    }
}

fn foreground(fd: i32) bool {
    var pg: linux.pid_t = 0;
    if (linux.errno(linux.tcgetpgrp(fd, &pg)) != .SUCCESS) return true; // not our controlling terminal
    return pg == @as(linux.pid_t, @intCast(linux.syscall1(.getpgid, 0)));
}

/// Keys can be read: standard input is a terminal and we are in its foreground.
pub fn hasInput() bool {
    return sys.isatty(0) and foreground(0);
}

/// A screen can be drawn and answered.
pub fn hasScreen() bool {
    return sys.isatty(1) and hasInput();
}

fn highCopy(fd: i32) i32 {
    const rc = linux.fcntl(fd, linux.F.DUPFD_CLOEXEC, 100);
    return if (linux.errno(rc) == .SUCCESS) @intCast(rc) else fd;
}

/// Open a session. False, with nothing changed or written, when there is no
/// terminal to use.
pub fn begin(screen: bool, interactive: bool) bool {
    if (depth > 0 and owner != linux.getpid()) {
        depth = 0;
        screens = 0;
        paused = false;
        mouse_mode = 0;
    }
    if (screen and (!sys.isatty(1) or !terminfo.drawable())) return false;
    if (depth == 0) {
        if (!hasInput()) return false;
        if (linux.errno(linux.tcgetattr(0, &original)) != .SUCCESS) return false;
        tty_in = highCopy(0);
        tty_out = if (sys.isatty(1)) highCopy(1) else tty_in;
        owner = linux.getpid();
        interrupted = false;
        redraw = false;
        seen_size = size();
        installHandlers(interactive);
        setModes(sessionModes());
    }
    depth += 1;
    if (screen) {
        if (screens < mouse_saved.len) mouse_saved[screens] = mouse_mode;
        screens += 1;
        if (screens == 1) {
            enter_screen = terminfo.enterScreen();
            leave_screen = terminfo.leaveScreen();
            image_mark = images.items.len;
            sys.write(tty_out, enter_screen);
        }
    }
    return true;
}

pub fn end(screen: bool) void {
    if (depth == 0 or owner != linux.getpid()) return;
    if (screen and screens > 0) {
        // The mouse as the screen found it, before the screen is left.
        applyMouse(if (screens == 1) 0 else if (screens <= mouse_saved.len) mouse_saved[screens - 1] else mouse_mode);
        if (screens == 1) {
            deleteImagesFrom(image_mark);
            sys.write(tty_out, leave_screen);
        }
        screens -= 1;
    }
    depth -= 1;
    if (depth == 0) {
        ctrl_c_is_key = false;
        keepPendingTyping();
        setModes(original);
        removeHandlers();
        if (tty_out >= 100) sys.close(tty_out);
        if (tty_in >= 100 and tty_in != tty_out) sys.close(tty_in);
        tty_in = 0;
        tty_out = 1;
    }
}

fn open() bool {
    return depth > 0 and owner == linux.getpid();
}

/// For a panic or `exec`: leave every session at once.
/// The line editor turned bracketed paste on (docs/bugs: a paste is not typing); `restoreNow` turns it off again.
pub var bracketed_paste = false;

pub fn restoreNow() void {
    if (bracketed_paste) {
        bracketed_paste = false;
        sys.write(1, "\x1b[?2004l");
    }
    if (!open()) return;
    putBack();
    removeHandlers();
    depth = 0;
    screens = 0;
    paused = false;
    mouse_mode = 0;
}

/// Give the terminal back for a while (the debugger).
pub fn pause() void {
    if (!open() or paused) return;
    paused = true;
    putBack();
}

pub fn unpause() void {
    if (!open() or !paused) return;
    paused = false;
    setUpAgain();
    redraw = true;
}

/// Ordinary line input inside a session, without leaving the screen.
pub fn lineModes() void {
    if (!open() or paused) return;
    keepPendingTyping();
    setModes(original);
    if (screens > 0) {
        sys.write(tty_out, terminfo.showCursor());
        // Reports would be typed into the line.
        if (mouse_mode != 0) sys.write(tty_out, mouse_off);
    }
}

pub fn keyModes() void {
    if (!open() or paused) return;
    setModes(sessionModes());
    if (screens > 0) {
        sys.write(tty_out, terminfo.hideCursor());
        if (mouse_mode != 0) sys.write(tty_out, mouseOn(mouse_mode));
    }
}

pub fn inScreen() bool {
    return open() and screens > 0;
}

/// True once for each Ctrl-C taken during a session.
pub fn takeInterrupt() bool {
    return @atomicRmw(bool, &interrupted, .Xchg, false, .monotonic);
}

pub fn wasInterrupted() bool {
    return @atomicLoad(bool, &interrupted, .monotonic);
}

// ================================================================== size

pub const Size = struct { columns: u32 = 80, rows: u32 = 24, width: u32 = 0, height: u32 = 0 };

pub fn size() Size {
    var ws: std.posix.winsize = undefined;
    for ([_]i32{ tty_out, 0, 2 }) |fd| {
        if (linux.errno(linux.ioctl(fd, linux.T.IOCGWINSZ, @intFromPtr(&ws))) == .SUCCESS and ws.col > 0 and ws.row > 0) {
            return .{ .columns = ws.col, .rows = ws.row, .width = ws.xpixel, .height = ws.ypixel };
        }
    }
    return .{};
}

// ================================================================== keys

/// Bytes read from the terminal that were not ours to use: typed while the
/// terminal was being asked a question.
var typed: std.ArrayList(u8) = .empty;
var typed_at: usize = 0;

pub fn takeTyped() ?u8 {
    if (typed_at >= typed.items.len) return null;
    const b = typed.items[typed_at];
    typed_at += 1;
    if (typed_at == typed.items.len) {
        typed.clearRetainingCapacity();
        typed_at = 0;
    }
    return b;
}

/// OpenBSD throws away what was typed and not yet read when the terminal goes from key mode back to line mode (the
/// other systems keep it). Read it first and keep it with the rest of what was typed ahead, which `input` and the line
/// editor take before they read. Not called from a signal handler: it allocates.
fn keepPendingTyping() void {
    if (comptime @import("builtin").os.tag != .openbsd) return;
    drainInput(0, 0, 65536);
}

/// Move what is waiting on the terminal into `typed`, up to `limit` bytes: wait `first_ms` for the first of it, then
/// keep going until the terminal has been silent for `quiet_ms` (the rest of a paste is still arriving).
fn drainInput(first_ms: i32, quiet_ms: i32, limit: usize) void {
    var total: usize = 0;
    var wait: i32 = first_ms;
    while (total < limit) {
        var fds = [_]linux.pollfd{.{ .fd = 0, .events = linux.POLL.IN, .revents = 0 }};
        if (linux.errno(linux.poll(&fds, 1, wait)) != .SUCCESS or fds[0].revents & linux.POLL.IN == 0) return;
        var b: [4096]u8 = undefined;
        const n = linux.read(0, &b, b.len);
        if (linux.errno(n) != .SUCCESS or n == 0) return;
        typed.appendSlice(mem.gpa, b[0..n]) catch return;
        total += n;
        wait = quiet_ms;
    }
}

/// A line was accepted and its command is about to run: what was pasted or typed after it is not for the command.
/// A program that asks for a password (sudo, ssh) would take the next pasted line as the answer, or throw it away
/// when it changes the terminal's mode. Keep it here instead: the line editor reads it before the terminal, so the
/// lines run one after another, in order, when the command is done. A terminal that wraps a paste in the
/// bracketed-paste marks never needs this (the paste is one unit); one that does not, or text fed as typing, does.
pub fn keepTypeAhead() void {
    // 10 ms for the first look (a paste over a slow link arrives in pieces; no one notices 10 ms after Enter),
    // then until the terminal has been silent for 100 ms (a paste over ssh arrives in packets).
    drainInput(10, 100, 1 << 20);
}

const Byte = union(enum) { byte: u8, none, signal, eof };

fn readRaw(timeout_ms: i32) Byte {
    var fds = [_]linux.pollfd{.{ .fd = 0, .events = linux.POLL.IN, .revents = 0 }};
    const rc = linux.poll(&fds, 1, timeout_ms);
    if (linux.errno(rc) == .INTR) return .signal;
    if (rc == 0) return .none;
    var b: [1]u8 = undefined;
    const n = linux.read(0, &b, 1);
    return switch (linux.errno(n)) {
        .SUCCESS => if (n == 0) .eof else .{ .byte = b[0] },
        .INTR => .signal,
        .AGAIN => .none,
        else => .eof,
    };
}

fn nextByte(timeout_ms: i32) Byte {
    if (takeTyped()) |b| return .{ .byte = b };
    return readRaw(timeout_ms);
}

/// The bytes of the escape sequence being read, to look up in terminfo.
var sequence: [32]u8 = undefined;
var sequence_len: usize = 0;

fn follow() ?u8 {
    const b = switch (nextByte(50)) {
        .byte => |b| b,
        else => return null,
    };
    if (sequence_len < sequence.len) {
        sequence[sequence_len] = b;
        sequence_len += 1;
    }
    return b;
}

pub fn milliseconds() i64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1000 + @divTrunc(@as(i64, ts.nsec), 1_000_000);
}

// ============================================================ the mouse

pub const Action = enum { press, release, drag, move, wheel_up, wheel_down, wheel_left, wheel_right };
pub const Button = enum { left, middle, right, none };

/// One report of the mouse (SGR mode 1006).
pub const Mouse = struct {
    action: Action,
    button: Button,
    /// The cell, counted from 0 like every rectangle of the toolkit.
    x: u32,
    y: u32,
    shift: bool = false,
    alt: bool = false,
    ctrl: bool = false,
};

fn digits(text: []const u8) ?u32 {
    if (text.len == 0 or text.len > 6) return null;
    var n: u32 = 0;
    for (text) |c| {
        if (c < '0' or c > '9') return null;
        n = n * 10 + (c - '0');
    }
    return n;
}

/// The report `ESC [ < PARAMS FINAL` says, with PARAMS as `button;column;row`
/// and FINAL `M` (press, motion, wheel) or `m` (release). Null for anything
/// else, so a garbled report is dropped and never taken for typing.
pub fn parseMouse(params: []const u8, final: u8) ?Mouse {
    if (final != 'M' and final != 'm') return null;
    var it = std.mem.splitScalar(u8, params, ';');
    const code = digits(it.next() orelse return null) orelse return null;
    const column = digits(it.next() orelse return null) orelse return null;
    const row = digits(it.next() orelse return null) orelse return null;
    if (it.next() != null) return null;
    if (column == 0 or row == 0 or column > 65535 or row > 65535 or code > 127) return null;
    var m: Mouse = .{
        .action = .press,
        .button = .none,
        .x = column - 1,
        .y = row - 1,
        .shift = code & 4 != 0,
        .alt = code & 8 != 0,
        .ctrl = code & 16 != 0,
    };
    const low = code & 3;
    if (code & 64 != 0) {
        m.action = switch (low) {
            0 => .wheel_up,
            1 => .wheel_down,
            2 => .wheel_left,
            else => .wheel_right,
        };
        return m;
    }
    m.button = switch (low) {
        0 => .left,
        1 => .middle,
        2 => .right,
        else => .none,
    };
    if (code & 32 != 0) {
        m.action = if (m.button == .none) .move else .drag;
    } else if (final == 'm') {
        m.action = .release;
    }
    return m;
}

/// Set when a report was read; the name of the "key" that stands for it.
var last_mouse: Mouse = undefined;
const mouse_key: []const u8 = "\x00mouse";

/// Put bytes back in front of what is to be read next.
fn unread(bytes: []const u8) void {
    typed.insertSlice(mem.gpa, typed_at, bytes) catch {};
}

/// A report that a letter cut short, such as `ESC [ < 0 ; x ; 5 M`, ended at
/// the letter as far as the escape sequence goes: the rest of it, `;5M`, is
/// dropped when it is already waiting, and not typed. What follows that stays.
fn dropRestOfReport() void {
    var seen: [16]u8 = undefined;
    var n: usize = 0;
    while (n < seen.len) {
        const b = switch (nextByte(0)) {
            .byte => |b| b,
            else => break,
        };
        seen[n] = b;
        n += 1;
        if (b == 'M' or b == 'm') return;
        if (!(b == ';' or (b >= '0' and b <= '9'))) break;
    }
    // It was not the rest of a report: it is typing, and stays.
    unread(seen[0..n]);
}

fn mouseKey(params: []const u8, final: u8) ?[]const u8 {
    // Not asked for: a late or stray report is no key.
    if (mouse_mode == 0) return null;
    last_mouse = parseMouse(params, final) orelse {
        if (final != 'M' and final != 'm' and final >= 'A') dropRestOfReport();
        return null;
    };
    return mouse_key;
}

pub const Read = union(enum) {
    /// A key by name: a character, or "up", "enter", "ctrl-a"...
    key: []const u8,
    /// The mouse, only after it was asked for with `setMouse`.
    mouse: Mouse,
    timeout,
    /// Ctrl-C.
    interrupt,
    /// Another signal that the script traps arrived.
    signal,
    eof,
};

/// Read one key inside a session. `timeout_ms` < 0 waits for ever. With
/// `traps`, a signal the script traps ends the wait.
pub fn readKey(timeout_ms: i64, traps: bool) Read {
    // A command or a returning job may have changed the modes.
    if (open() and !paused) setModes(sessionModes());
    const deadline = if (timeout_ms >= 0) milliseconds() + timeout_ms else 0;
    while (true) {
        if (wasInterrupted()) return .interrupt;
        // Looked for on every turn: it may have arrived just before the wait,
        // which it then did not cut short.
        if (traps and signals.anyPending()) return .signal;
        const now_size = size();
        if (@atomicRmw(bool, &redraw, .Xchg, false, .monotonic) or now_size.columns != seen_size.columns or now_size.rows != seen_size.rows) {
            seen_size = now_size;
            return .{ .key = "resize" };
        }
        var wait: i32 = 200; // look for a new size now and then
        if (timeout_ms >= 0) wait = @intCast(std.math.clamp(deadline - milliseconds(), 0, 200));
        const b = switch (nextByte(wait)) {
            .byte => |b| b,
            .none => {
                if (timeout_ms >= 0 and milliseconds() >= deadline) return .timeout;
                continue;
            },
            .signal => continue,
            .eof => return .eof,
        };
        if (decode(b)) |name| {
            if (name.ptr == mouse_key.ptr) return .{ .mouse = last_mouse };
            return .{ .key = name };
        }
    }
}

/// What `readBytes` gives.
pub const Bytes = union(enum) {
    /// The bytes of the keys typed, as the terminal sent them.
    bytes: []const u8,
    timeout,
    /// Ctrl-C.
    interrupt,
    /// Another signal that the script traps arrived.
    signal,
    eof,
};

/// Some bytes were typed ahead and are waiting to be read.
pub fn typedPending() bool {
    return typed_at < typed.items.len;
}

/// Wait for typing and give the bytes as they came, undecoded: for a program that wants what the terminal sent
/// (an embedded terminal forwards it to the program it runs). Waits for one byte, then takes what has arrived
/// with it, up to 4096. `timeout_ms` < 0 waits for ever.
pub fn readBytes(timeout_ms: i64, traps: bool) Bytes {
    if (open() and !paused) setModes(sessionModes());
    const deadline = if (timeout_ms >= 0) milliseconds() + timeout_ms else 0;
    while (true) {
        if (wasInterrupted()) return .interrupt;
        if (traps and signals.anyPending()) return .signal;
        var wait: i32 = 200;
        if (timeout_ms >= 0) wait = @intCast(std.math.clamp(deadline - milliseconds(), 0, 200));
        const first = switch (nextByte(wait)) {
            .byte => |b| b,
            .none => {
                if (timeout_ms >= 0 and milliseconds() >= deadline) return .timeout;
                continue;
            },
            .signal => continue,
            .eof => return .eof,
        };
        var buf: std.ArrayList(u8) = .empty;
        buf.append(mem.gpa, first) catch @panic("out of memory");
        while (buf.items.len < 4096) {
            switch (nextByte(0)) {
                .byte => |b| buf.append(mem.gpa, b) catch @panic("out of memory"),
                else => break,
            }
        }
        return .{ .bytes = buf.items };
    }
}

/// The name of the key starting with `b`; null for something that is no key,
/// such as a late reply from the terminal.
fn decode(b: u8) ?[]const u8 {
    switch (b) {
        '\r', '\n' => return "enter",
        '\t' => return "tab",
        127, 8 => return "backspace",
        27 => return escape(),
        0 => return "ctrl-space",
        1...7, 11, 12, 14...26 => return mem.print("ctrl-{c}", .{b + 'a' - 1}),
        28...31 => return null,
        else => {
            if (b < 0x80) return mem.dupe(&.{b});
            const n = std.unicode.utf8ByteSequenceLength(b) catch return null;
            var buf: [4]u8 = .{ b, 0, 0, 0 };
            for (1..n) |i| buf[i] = follow() orelse return null;
            _ = std.unicode.utf8Decode(buf[0..n]) catch return null;
            return mem.dupe(buf[0..n]);
        },
    }
}

/// Read to the end of a control string (APC, DCS, OSC).
fn skipString() void {
    var esc_seen = false;
    while (follow()) |c| {
        if (c == 7 or (esc_seen and c == '\\')) return;
        esc_seen = c == 27;
    }
}

/// What the database says the sequence is, else what it usually is.
fn escape() ?[]const u8 {
    sequence[0] = 27;
    sequence_len = 1;
    const usual = usualEscape();
    return terminfo.keyName(sequence[0..sequence_len]) orelse usual;
}

fn usualEscape() ?[]const u8 {
    const b = follow() orelse return "escape";
    if (b == 27) return "escape";
    if (b == '_' or b == 'P' or b == ']') {
        // Alt with that character, unless more follows at once.
        const c = follow() orelse return mem.print("alt-{c}", .{b});
        if (c != 27) skipString() else _ = follow();
        return null;
    }
    if (b == 'O') {
        const c = follow() orelse return "alt-O";
        return switch (c) {
            'P' => "f1",
            'Q' => "f2",
            'R' => "f3",
            'S' => "f4",
            'A' => "up",
            'B' => "down",
            'C' => "right",
            'D' => "left",
            'H' => "home",
            'F' => "end",
            else => null,
        };
    }
    if (b != '[') {
        if (b == 127 or b == 8) return "alt-backspace";
        if (b >= 0x20 and b < 0x7f) return mem.print("alt-{c}", .{b});
        return null;
    }
    var params: [32]u8 = undefined;
    var n: usize = 0;
    const final = while (true) {
        const c = follow() orelse return if (n == 0) "alt-[" else null;
        // The Linux console's F1 to F5 are ESC [ [ A to E.
        if (c == '[' and n == 0) {
            const f = follow() orelse return null;
            return if (f >= 'A' and f <= 'E') mem.print("f{d}", .{f - 'A' + 1}) else null;
        }
        if (c >= 0x40 and c <= 0x7e) break c;
        if (n < params.len) {
            params[n] = c;
            n += 1;
        }
    };
    const p = params[0..n];
    // The mouse, when it was asked for (`ESC [ < b ; x ; y M`).
    if (p.len > 0 and p[0] == '<') return mouseKey(p[1..], final);
    // Private replies from the terminal are not keys.
    if (p.len > 0 and (p[0] == '?' or p[0] == '>')) return null;
    var it = std.mem.splitScalar(u8, p, ';');
    const first = std.fmt.parseInt(u32, it.first(), 10) catch 1;
    const modifier = std.fmt.parseInt(u32, it.next() orelse "1", 10) catch 1;
    const base: []const u8 = switch (final) {
        'A' => "up",
        'B' => "down",
        'C' => "right",
        'D' => "left",
        'H' => "home",
        'F' => "end",
        'Z' => "shift-tab",
        'P' => "f1",
        'Q' => "f2",
        'S' => "f4",
        '~' => switch (first) {
            1, 7 => "home",
            2 => "insert",
            3 => "delete",
            4, 8 => "end",
            5 => "pageup",
            6 => "pagedown",
            11 => "f1",
            12 => "f2",
            13 => "f3",
            14 => "f4",
            15 => "f5",
            17 => "f6",
            18 => "f7",
            19 => "f8",
            20 => "f9",
            21 => "f10",
            23 => "f11",
            24 => "f12",
            else => return null,
        },
        else => return null,
    };
    return switch (modifier) {
        2 => mem.print("shift-{s}", .{base}),
        3 => mem.print("alt-{s}", .{base}),
        5 => mem.print("ctrl-{s}", .{base}),
        else => base,
    };
}

// ============================================================== graphics

var graphics_known: ?bool = null;
/// How long a terminal that answers nothing is waited for.
const answer_ms = 1000;

/// Under tmux every graphics command is wrapped, so that it reaches the
/// terminal outside (which needs tmux's `allow-passthrough`).
var mux: kitty.passthrough.Mode = .none;

pub fn passthrough() kitty.passthrough.Mode {
    return mux;
}

/// Does the terminal speak the Kitty graphics protocol? Asked once.
pub fn hasGraphics(term_name: []const u8, tmux: bool, interactive: bool) bool {
    if (!hasScreen() or !terminfo.drawable() or terminfo.forced() != .graphics) return false;
    // These cannot, and some show the question on the screen.
    if (term_name.len == 0 or std.mem.eql(u8, term_name, "dumb") or std.mem.eql(u8, term_name, "linux")) return false;
    mux = if (tmux) .tmux else .none;
    if (graphics_known) |known| return known;
    if (!begin(false, interactive)) return false;
    defer end(false);
    // tmux keeps the outer terminal's attributes answer to itself, and would
    // give its own before the terminal's: under it, only the graphics answer
    // is waited for.
    var out: std.Io.Writer.Allocating = .init(mem.gpa);
    kitty.passthrough.write(&out.writer, mux, kitty.graphics.query_request) catch return false;
    if (mux == .none) out.writer.writeAll("\x1b[c") catch return false;
    sys.write(tty_out, out.written());
    var got: std.ArrayList(u8) = .empty;
    const deadline = milliseconds() + answer_ms;
    var result: kitty.detect.Result = .incomplete;
    while (result == .incomplete and got.items.len < 4096) {
        const left = deadline - milliseconds();
        if (left <= 0 or wasInterrupted()) break;
        switch (readRaw(@intCast(left))) {
            .byte => |b| {
                got.append(mem.gpa, b) catch break;
                if (mux == .none) {
                    result = kitty.detect.check(got.items);
                } else if (b == '\\' and replied(got.items, 31)) {
                    result = .supported;
                }
            },
            .signal => {},
            .none, .eof => break,
        }
    }
    keepTyped(got.items);
    graphics_known = result == .supported;
    return graphics_known.?;
}

/// What the terminal said about one command.
pub const Answer = struct {
    ok: bool = true,
    /// False when it said nothing about the command.
    said: bool = false,
    /// The id it chose, for a command that named an image number.
    id: ?u32 = null,
    message: []const u8 = "",
};

/// How long a terminal may take over a command, such as reading a large file.
const command_ms = 5000;

/// Has the terminal answered about this image id?
fn replied(got: []const u8, id: u32) bool {
    var scanner = kitty.reply.Scanner.init(got);
    while (scanner.next()) |item| switch (item) {
        .apc => |body| if (kitty.graphics.parseReply(body)) |r| {
            if (r.id == id) return true;
        },
        else => {},
    };
    return false;
}

/// Send `commands` and wait for the terminal's word on the image `about`.
///
/// Not every command is answered when it succeeds, so a query follows: the
/// terminal answers in order, and the query's answer ends the wait.
pub fn exchange(commands: []const u8, about: kitty.graphics.Image, interactive: bool) ?Answer {
    if (!begin(false, interactive)) return null;
    defer end(false);
    const sentinel = newImageId();
    var ask: std.Io.Writer.Allocating = .init(mem.gpa);
    kitty.graphics.writeImage(&ask.writer, "\x00\x00\x00", .{
        .format = .rgb,
        .action = .query,
        .width = 1,
        .height = 1,
        .id = sentinel,
        .quiet = false,
        .passthrough = mux,
    }) catch return null;
    sys.write(tty_out, commands);
    sys.write(tty_out, ask.written());
    var got: std.ArrayList(u8) = .empty;
    const deadline = milliseconds() + command_ms;
    while (got.items.len < 4096) {
        const left = deadline - milliseconds();
        if (left <= 0 or wasInterrupted()) break;
        switch (readRaw(@intCast(left))) {
            .byte => |b| {
                got.append(mem.gpa, b) catch break;
                if (b == '\\' and replied(got.items, sentinel)) break;
            },
            .signal => {},
            .none, .eof => break,
        }
    }
    keepTyped(got.items);
    var answer: Answer = .{};
    var scanner = kitty.reply.Scanner.init(got.items);
    while (scanner.next()) |item| switch (item) {
        .apc => |body| if (kitty.graphics.parseReply(body)) |r| {
            const ours = switch (about) {
                .id => |v| r.id == v,
                .number => |v| r.number == v,
            };
            if (!ours) continue;
            answer.said = true;
            answer.id = r.id;
            if (!r.ok) {
                answer.ok = false;
                answer.message = mem.dupe(r.message);
            }
        },
        else => {},
    };
    return answer;
}

/// Of the bytes read while asking, keep those that are not the answers.
fn keepTyped(got: []const u8) void {
    var i: usize = 0;
    while (i < got.len) {
        const rest = got[i..];
        if (std.mem.startsWith(u8, rest, "\x1b_G")) {
            i += if (std.mem.indexOf(u8, rest, "\x1b\\")) |e| e + 2 else rest.len;
        } else if (std.mem.startsWith(u8, rest, "\x1b[?")) {
            var j: usize = 3;
            while (j < rest.len and !(rest[j] >= 0x40 and rest[j] <= 0x7e)) j += 1;
            i += @min(j + 1, rest.len);
        } else {
            typed.append(mem.gpa, got[i]) catch return;
            i += 1;
        }
    }
}

// Pictures keep ids of their own, so only ours are ever deleted.
var images: std.ArrayList(u32) = .empty;
var image_mark: usize = 0;
var next_image: u32 = 0;

/// Ids stay within 24 bits, which a placeholder cell holds in its color.
pub fn newImageId() u32 {
    if (next_image == 0) next_image = (@as(u32, @intCast(linux.getpid())) & 0xffff) << 8 | 1;
    defer next_image = (next_image +% 1) & 0xffffff;
    return next_image;
}

/// A picture of ours, to be deleted with the rest.
pub fn remember(id: u32) void {
    if (std.mem.indexOfScalar(u32, images.items, id) == null) images.append(mem.gpa, id) catch {};
}

pub fn forget(id: u32) void {
    if (std.mem.indexOfScalar(u32, images.items, id)) |i| _ = images.orderedRemove(i);
}

fn deleteSequence(fd: i32, id: u32) void {
    var buf: [128]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    kitty.graphics.writeDeleteImage(&w, id, true, mux) catch return;
    sys.write(fd, w.buffered());
}

pub fn deleteImages() void {
    for (images.items) |id| deleteSequence(1, id);
    images.clearRetainingCapacity();
}

fn deleteImagesFrom(mark: usize) void {
    if (mark >= images.items.len) return;
    for (images.items[mark..]) |id| deleteSequence(tty_out, id);
    images.shrinkRetainingCapacity(mark);
}

// ================================================================== text

/// The character at `s[i]`, with its length. What is not UTF-8 comes back as
/// the replacement character.
fn charAt(s: []const u8, i: usize) struct { cp: u21, len: usize, valid: bool } {
    const n = std.unicode.utf8ByteSequenceLength(s[i]) catch return .{ .cp = 0xFFFD, .len = 1, .valid = false };
    if (i + n > s.len) return .{ .cp = 0xFFFD, .len = 1, .valid = false };
    const cp = std.unicode.utf8Decode(s[i..][0..n]) catch return .{ .cp = 0xFFFD, .len = 1, .valid = false };
    return .{ .cp = cp, .len = n, .valid = true };
}

fn isControl(cp: u21) bool {
    return cp < 0x20 or (cp >= 0x7f and cp < 0xa0);
}

/// What to do with the sequences that only set colors and the like, which
/// `term.style` returns.
pub const Styles = enum { refuse, keep, drop };

/// The length of such a sequence at the start of `s`, or null.
pub fn styleLength(s: []const u8) ?usize {
    if (!std.mem.startsWith(u8, s, "\x1b[")) return null;
    var i: usize = 2;
    while (i < s.len and (std.ascii.isDigit(s[i]) or s[i] == ';')) i += 1;
    return if (i < s.len and s[i] == 'm') i + 1 else null;
}

/// `s` as text that cannot control the terminal. Tabs become spaces; newlines
/// stay only when `newlines` is true.
pub fn clean(s: []const u8, newlines: bool) []const u8 {
    return cleanStyled(s, newlines, .refuse);
}

/// `clean`, but styles may be kept (ended properly) or taken out.
pub fn cleanStyled(s: []const u8, newlines: bool, styles: Styles) []const u8 {
    var open_style = false;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    var column: usize = 0;
    while (i < s.len) {
        if (styles != .refuse) {
            if (styleLength(s[i..])) |n| {
                if (styles == .keep) {
                    out.appendSlice(mem.gpa, s[i..][0..n]) catch break;
                    const body = s[i + 2 .. i + n - 1];
                    open_style = body.len > 0 and !std.mem.eql(u8, body, "0");
                }
                i += n;
                continue;
            }
        }
        const c = charAt(s, i);
        if (c.cp == '\n' and newlines) {
            out.append(mem.gpa, '\n') catch break;
            column = 0;
        } else if (c.cp == '\t') {
            const n = 8 - column % 8;
            out.appendNTimes(mem.gpa, ' ', n) catch break;
            column += n;
        } else if (!c.valid or isControl(c.cp)) {
            out.appendSlice(mem.gpa, "\u{FFFD}") catch break;
            column += 1;
        } else {
            out.appendSlice(mem.gpa, s[i..][0..c.len]) catch break;
            column += width.ofCodepoint(c.cp);
        }
        i += c.len;
    }
    if (open_style) out.appendSlice(mem.gpa, "\x1b[0m") catch {};
    return out.items;
}

/// The longest start of clean text that fits in `columns`: its length in bytes.
pub fn prefix(s: []const u8, columns: usize) usize {
    var i: usize = 0;
    var used: usize = 0;
    while (i < s.len) {
        const c = charAt(s, i);
        const w = width.ofCodepoint(c.cp);
        if (used + w > columns) break;
        used += w;
        i += c.len;
    }
    return i;
}

/// Clean text cut or padded to exactly `columns`.
pub fn fit(s: []const u8, columns: usize) []const u8 {
    if (columns == 0) return "";
    var text = clean(s, false);
    var used = width.of(text);
    // `of` joins emoji sequences; `prefix` counts each part, so it never
    // lets more through than the terminal can show.
    if (used > columns) {
        text = mem.print("{s}…", .{text[0..prefix(text, columns - 1)]});
        used = width.of(text);
    }
    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(mem.gpa, text) catch return text;
    if (used < columns) out.appendNTimes(mem.gpa, ' ', columns - used) catch {};
    return out.items;
}

test "clean text cannot control the terminal" {
    const t = std.testing;
    try t.expectEqualStrings("a\u{FFFD}[2J b", clean("a\x1b[2J b", false));
    try t.expectEqualStrings("\u{FFFD}x\u{FFFD}", clean("\u{9b}x\xff", false));
    try t.expectEqualStrings("a\u{FFFD}b", clean("a\nb", false));
    try t.expectEqualStrings("a\nb", clean("a\nb", true));
    try t.expectEqualStrings("a       b", clean("a\tb", false));
    try t.expectEqualStrings("\x1b[1mx\x1b[0m", cleanStyled("\x1b[1mx", false, .keep));
    try t.expectEqualStrings("x\u{FFFD}[2J", cleanStyled("\x1b[1mx\x1b[0m\x1b[2J", false, .drop));
    try t.expectEqualStrings("ab  ", fit("ab", 4));
    try t.expectEqualStrings("abc…", fit("abcdef", 4));
    try t.expectEqualStrings("日… ", fit("日本語", 4));
}

test "typed keys survive the answers" {
    const t = std.testing;
    typed.clearRetainingCapacity();
    keepTyped("ab\x1b_Gi=31;OK\x1b\\c\x1b[?62;4c\x1b[Ad");
    var got: std.ArrayList(u8) = .empty;
    while (takeTyped()) |b| try got.append(mem.gpa, b);
    try t.expectEqualStrings("abc\x1b[Ad", got.items);
}

test "an SGR mouse report is read, and a garbled one is not" {
    const t = std.testing;
    const press = parseMouse("0;12;5", 'M').?;
    try t.expectEqual(Action.press, press.action);
    try t.expectEqual(Button.left, press.button);
    try t.expectEqual(@as(u32, 11), press.x);
    try t.expectEqual(@as(u32, 4), press.y);
    try t.expect(!press.shift and !press.alt and !press.ctrl);
    try t.expectEqual(Action.release, parseMouse("0;12;5", 'm').?.action);
    try t.expectEqual(Button.right, parseMouse("2;1;1", 'M').?.button);
    // 32 is motion with a button held, 35 is motion with none.
    try t.expectEqual(Action.drag, parseMouse("32;3;3", 'M').?.action);
    try t.expectEqual(Action.move, parseMouse("35;3;3", 'M').?.action);
    try t.expectEqual(Button.none, parseMouse("35;3;3", 'M').?.button);
    try t.expectEqual(Action.wheel_up, parseMouse("64;3;3", 'M').?.action);
    try t.expectEqual(Action.wheel_down, parseMouse("65;3;3", 'M').?.action);
    // 4 shift, 8 alt, 16 ctrl.
    const mods = parseMouse("28;2;2", 'M').?;
    try t.expect(mods.shift and mods.alt and mods.ctrl);
    // Garbled: not three numbers, a sign, a zero column, a huge one, a wrong final.
    for ([_][]const u8{ "", "0", "0;1", "0;1;1;1", "0;x;1", "+0;1;1", "-1;1;1", "0;0;1", "0;1;0", "0;99999;1", "0;1;99999999", "300;1;1", ";;", "0;;1" }) |bad| {
        try t.expect(parseMouse(bad, 'M') == null);
    }
    try t.expect(parseMouse("0;1;1", 'Q') == null);
    try t.expect(parseMouse("0;1;1", 'H') == null);
}
