// SPDX-License-Identifier: GPL-2.0-or-later
//! Interactive line editor on raw termios (SPEC 6.1): Emacs keys, multi-line
//! editing, shared history, Ctrl-R search, prefix history search, and a hook
//! for tab completion.

const std = @import("std");
const colors = @import("colors.zig");
const source = @import("source.zig");
const terminfo = @import("terminfo.zig");
const linux = @import("os.zig").linux;
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const signals = @import("signals.zig");
const term = @import("term.zig");
const widths = @import("width.zig");
const case = @import("case.zig");

// ============================================================ completions

/// One way to finish the word being completed.
pub const Item = struct {
    /// Replacement for the whole word (`start`..`end` of the result).
    text: []const u8,
    /// Text shown in the candidate list (defaults to `text`).
    shown: []const u8,
    /// Appended after `text` when this is the only candidate.
    append: []const u8 = "",
};

pub const Completion = struct {
    start: usize,
    end: usize,
    items: []const Item,
};

pub const Hooks = struct {
    ctx: *anyopaque,
    /// False when the text is an unfinished construct (more lines needed).
    isComplete: *const fn (ctx: *anyopaque, text: []const u8) bool,
    complete: *const fn (ctx: *anyopaque, text: []const u8, cursor: usize) ?Completion,
    /// Fill `classes[i]` (a `Class`) for every byte of `text`; null = no colors.
    highlight: ?*const fn (ctx: *anyopaque, text: []const u8, classes: []u8) void = null,
    /// Show history suggestions and syntax colors (off for dumb terminals).
    colors: bool = false,
};

/// Meaning of a byte in the edited line, for syntax highlighting.
pub const Class = struct {
    pub const plain: u8 = 0;
    pub const command_ok: u8 = 1;
    pub const command_bad: u8 = 2;
    pub const string: u8 = 3;
    pub const comment: u8 = 4;
    pub const variable: u8 = 5;
    pub const keyword: u8 = 6;
    pub const stage: u8 = 7;
};

const class_colors = [_]?colors.Item{ null, .command, .missing, .string, .comment, .variable, .keyword, .stage };

/// The sequence turning one of dksh's colors on; empty for none.
fn on(item: colors.Item) []const u8 {
    const code = source.colorOf(item);
    return if (code.len == 0) "" else mem.print("\x1b[{s}m", .{code});
}

// ================================================================= history

var history: std.ArrayList([]const u8) = .empty;
/// The first entry added by this shell.
var session_start: usize = 0;
/// What is known about each line of `history`.
var meta: std.ArrayList(Meta) = .empty;
var history_path: ?[]const u8 = null;
/// The entry whose command is running, waiting for its status.
var current: ?usize = null;

const Meta = struct { key: []const u8 = "", time: ?i64 = null, dir: ?[]const u8 = null, status: ?u8 = null };

pub const Entry = struct { command: []const u8, time: ?i64, dir: ?[]const u8, status: ?u8 };

pub fn entries() []const Entry {
    const out = mem.gpa.alloc(Entry, history.items.len) catch @panic("out of memory");
    for (history.items, meta.items, out) |line, m, *o| o.* = .{ .command = line, .time = m.time, .dir = m.dir, .status = m.status };
    return out;
}

// The history file holds one line per event. A line starting with this byte
// carries more than the command; any other line is a command from an older
// dksh. `+` adds a command (key, time, folder, command, between tabs) and `=`
// gives the status it ended with (key, status). Each is appended with one
// write, so shells sharing the file do not mix their lines.
const mark = '\x1f';

fn escapeLine(line: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (line) |c| switch (c) {
        '\\' => out.appendSlice(mem.gpa, "\\\\") catch {},
        '\n' => out.appendSlice(mem.gpa, "\\n") catch {},
        '\t' => out.appendSlice(mem.gpa, "\\t") catch {},
        else => out.append(mem.gpa, c) catch {},
    };
    return out.items;
}

fn unescapeLine(line: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < line.len) : (i += 1) {
        if (line[i] == '\\' and i + 1 < line.len) {
            i += 1;
            out.append(mem.gpa, if (line[i] == 'n') '\n' else if (line[i] == 't') '\t' else line[i]) catch {};
        } else out.append(mem.gpa, line[i]) catch {};
    }
    return out.items;
}

fn keep(command: []const u8, m: Meta) void {
    history.append(mem.gpa, command) catch return;
    meta.append(mem.gpa, m) catch {
        _ = history.pop();
    };
}

/// The size at which the history file is cut back, to half of it.
const history_cap: usize = 16 << 20;

/// Load the history file; later `addHistory` calls append to it.
pub fn loadHistory(path: []const u8) void {
    history_path = path;
    defer session_start = history.items.len;
    var data = sys.readFile(mem.gpa, path) catch return;
    // The file only grows; past 16 MiB it keeps its last 8 MiB (from the start of a line), so that a start does
    // not read years of commands. The cut is written back by way of a temporary file.
    if (data.len > history_cap) {
        var from = data.len - history_cap / 2;
        while (from < data.len and data[from - 1] != '\n') from += 1;
        data = data[from..];
        sys.writeAtomic(mem.gpa, path, data) catch {};
    }
    var keys: std.StringHashMapUnmanaged(usize) = .empty;
    var it = std.mem.splitScalar(u8, data, '\n');
    while (it.next()) |l| {
        if (l.len == 0) continue;
        if (l[0] != mark) {
            keep(unescapeLine(l), .{});
            continue;
        }
        // A damaged line is left out.
        if (l.len < 3) continue;
        var f = std.mem.splitScalar(u8, l[2..], '\t');
        const key = f.first();
        if (l[1] == '+') {
            const time = std.fmt.parseInt(i64, f.next() orelse continue, 10) catch continue;
            const dir = unescapeLine(f.next() orelse continue);
            const command = unescapeLine(f.next() orelse continue);
            keys.put(mem.gpa, key, history.items.len) catch {};
            keep(command, .{ .key = key, .time = time, .dir = if (dir.len > 0) dir else null });
        } else if (l[1] == '=') {
            const at = keys.get(key) orelse continue;
            meta.items[at].status = std.fmt.parseInt(u8, f.next() orelse continue, 10) catch continue;
        }
    }
}

/// Why the history file could not be written, until the shell has said so.
var write_failure: ?[]const u8 = null;

/// The reason for a failed write since the last call, once; null if none.
pub fn takeHistoryFailure() ?[]const u8 {
    defer write_failure = null;
    return write_failure;
}

pub fn historyFile() []const u8 {
    return history_path orelse "";
}

fn append(line: []const u8) void {
    const p = history_path orelse return;
    if (std.fs.path.dirname(p)) |d| makePath(d);
    // What was typed, and where, is the user's alone.
    const fd = sys.open(mem.gpa, p, .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true, .CLOEXEC = true }, 0o600) catch {
        write_failure = sys.errnoText();
        return;
    };
    defer sys.close(fd);
    sys.writeAll(fd, line) catch {
        write_failure = sys.errnoText();
    };
}

/// Record a command line, appending to the history file straight away so
/// other sessions see it. `finishHistory` adds how it ended.
pub fn addHistory(line: []const u8) void {
    current = null;
    const trimmed = std.mem.trim(u8, line, " \t\n");
    if (trimmed.len == 0) return;
    // The same command again: only its status is new.
    if (history.items.len > 0 and std.mem.eql(u8, history.items[history.items.len - 1], trimmed)) {
        current = history.items.len - 1;
        return;
    }
    const copy = mem.dupe(trimmed);
    var now: linux.timespec = undefined;
    _ = linux.clock_gettime(.REALTIME, &now);
    const key = mem.print("{d}.{d}.{d}", .{ now.sec, now.nsec, linux.getpid() });
    const dir: []const u8 = sys.getcwd(mem.gpa) catch "";
    keep(copy, .{ .key = key, .time = now.sec, .dir = if (dir.len > 0) dir else null });
    current = history.items.len - 1;
    append(mem.print("{c}+{s}\t{d}\t{s}\t{s}\n", .{ mark, key, now.sec, escapeLine(dir), escapeLine(copy) }));
}

/// The command last added has ended with `status`.
pub fn finishHistory(status: u8) void {
    const at = current orelse return;
    current = null;
    meta.items[at].status = status;
    // A command from an older dksh has no key to attach it to.
    if (meta.items[at].key.len > 0) append(mem.print("{c}={s}\t{d}\n", .{ mark, meta.items[at].key, status }));
}

fn makePath(path: []const u8) void {
    var i: usize = 1;
    while (i <= path.len) : (i += 1) {
        if (i == path.len or path[i] == '/') {
            const z = sys.dupeZ(mem.gpa, path[0..i]) catch return;
            _ = linux.mkdir(z.ptr, 0o755);
        }
    }
}

/// Number of commands in the history (`\\!` in a prompt).
pub fn historyCount() usize {
    return history.items.len;
}

/// A command chosen in the history picker, to start the next prompt with.
var pending_text: ?[]const u8 = null;
/// Set when Alt-R asks for the picker; holds what was typed so far.
var pick_wanted: ?[]const u8 = null;

pub fn setPending(text: []const u8) void {
    pending_text = mem.dupe(text);
}

/// The text typed when Alt-R was pressed, once.
pub fn takePick() ?[]const u8 {
    const q = pick_wanted;
    pick_wanted = null;
    return q;
}

/// What `history` was asked for: `history [-n] [RANGE] [WORD...]`.
pub const Request = struct {
    /// First and last number (counting from 1) to show, inclusive.
    from: usize = 1,
    to: usize = std.math.maxInt(usize),
    numbers: bool = true,
    pick: bool = false,
    query: []const u8 = "",
    /// What was wrong with the arguments, if anything.
    problem: ?[]const u8 = null,
    /// An option that does not exist.
    bad_option: ?[]const u8 = null,
    /// `-c`: forget the history this shell holds.
    clear: bool = false,
};

/// `history -c`: forget what this shell holds. The file is left alone, so a new shell reads it again.
pub fn clearHistory() void {
    history.clearRetainingCapacity();
    meta.clearRetainingCapacity();
    session_start = 0;
    current = null;
}

fn digits(s: []const u8) ?usize {
    if (s.len == 0 or s.len > 15) return null;
    for (s) |c| if (c < '0' or c > '9') return null;
    return std.fmt.parseInt(usize, s, 10) catch null;
}

/// Read the arguments of `history`: `-n` or `--no-numbers`, `--pick`, then
/// one range (`30` the last 30, `20..30`, `20..`, `..30`; numbers as printed)
/// and words that every shown command must hold. `--` ends the options, and
/// what follows is words only, so `history -- 404` searches for 404.
pub fn parseRequest(args: []const []const u8) Request {
    var r: Request = .{};
    var words: std.ArrayList([]const u8) = .empty;
    var options = true;
    var ranged = false;
    const total = history.items.len;
    for (args) |a| {
        if (options and std.mem.eql(u8, a, "--")) {
            options = false;
            continue;
        }
        if (options and (std.mem.eql(u8, a, "-n") or std.mem.eql(u8, a, "--no-numbers"))) {
            r.numbers = false;
            continue;
        }
        if (options and std.mem.eql(u8, a, "-c")) {
            r.clear = true;
            continue;
        }
        if (options and std.mem.eql(u8, a, "--pick")) {
            r.pick = true;
            continue;
        }
        if (options and a.len > 1 and a[0] == '-' and digits(a[1..]) == null) {
            r.bad_option = a;
            return r;
        }
        if (options and !ranged and words.items.len == 0) {
            if (std.mem.indexOf(u8, a, "..")) |dots| {
                const lo = a[0..dots];
                const hi = a[dots + 2 ..];
                const from: ?usize = if (lo.len == 0) 1 else digits(lo);
                const to: ?usize = if (hi.len == 0) std.math.maxInt(usize) else digits(hi);
                if (from != null and to != null) {
                    if (from.? > to.? or from.? == 0) {
                        r.problem = mem.print("{s} is not a range of numbers (they start at 1, and the first comes first)", .{a});
                        return r;
                    }
                    r.from = from.?;
                    r.to = to.?;
                    ranged = true;
                    continue;
                }
            } else if (digits(a)) |n| {
                // The last n commands.
                r.from = if (n >= total) 1 else total - n + 1;
                ranged = true;
                continue;
            }
        }
        words.append(mem.gpa, a) catch {};
    }
    r.query = std.mem.join(mem.gpa, " ", words.items) catch "";
    return r;
}

/// The numbers (from 1) of the commands `r` asks for.
pub fn selectedNumbers(r: Request) []const usize {
    var out: std.ArrayList(usize) = .empty;
    for (history.items, 0..) |l, i| {
        const number = i + 1;
        if (number < r.from or number > r.to) continue;
        if (match(l, r.query) != .exact) continue;
        out.append(mem.gpa, number) catch break;
    }
    return out.items;
}

/// `history`: the numbered lines, or only the commands with `-n`.
pub fn printHistory(r: Request) void {
    var out: std.ArrayList(u8) = .empty;
    for (selectedNumbers(r)) |number| {
        const l = history.items[number - 1];
        if (r.numbers) {
            out.appendSlice(mem.gpa, mem.print("{d: >5}  {s}\n", .{ number, l })) catch {};
        } else {
            out.appendSlice(mem.gpa, l) catch {};
            out.append(mem.gpa, '\n') catch {};
        }
        if (out.items.len > 32768) {
            sys.write(1, out.items);
            out.clearRetainingCapacity();
        }
    }
    if (out.items.len > 0) sys.write(1, out.items);
}

// ================================================================= terminal

var saved_termios: ?linux.termios = null;

fn enterRaw() bool {
    var t: linux.termios = undefined;
    if (linux.errno(linux.tcgetattr(0, &t)) != .SUCCESS) return false;
    saved_termios = t;
    t.lflag.ICANON = false;
    t.lflag.ECHO = false;
    t.lflag.ISIG = false;
    t.lflag.IEXTEN = false;
    t.iflag.IXON = false;
    t.iflag.ICRNL = false;
    t.iflag.INLCR = false;
    t.iflag.ISTRIP = false;
    t.iflag.BRKINT = false;
    t.cc[@backingInt(linux.V.MIN)] = 1;
    t.cc[@backingInt(linux.V.TIME)] = 0;
    _ = linux.tcsetattr(0, .DRAIN, &t);
    // The terminal wraps a paste in ESC [ 200 ~ ... ESC [ 201 ~, so that it is not taken for typing: a newline in
    // it must not run the line, nor a Tab complete one.
    if (sys.isatty(1) and terminfo.editable()) {
        sys.write(1, "\x1b[?2004h");
        term.bracketed_paste = true;
    }
    return true;
}

fn leaveRaw() void {
    if (term.bracketed_paste) {
        term.bracketed_paste = false;
        sys.write(1, "\x1b[?2004l");
    }
    if (saved_termios) |t| _ = linux.tcsetattr(0, .DRAIN, &t);
    saved_termios = null;
}

fn termWidth() usize {
    var ws: std.posix.winsize = undefined;
    if (linux.errno(linux.ioctl(1, linux.T.IOCGWINSZ, @intFromPtr(&ws))) == .SUCCESS and ws.col > 0) return ws.col;
    return 80;
}

/// Output that did not end in a new line (`curl https://api.ipify.org`, `printf x`) leaves the cursor
/// in the middle of a row, and the prompt starts with a return and a clear to the end of the screen:
/// it would wipe that output. As zsh does, mark it: a reverse `%` goes after the output, the spaces wrap the
/// cursor to the next row, and the prompt is drawn there. When the cursor was in the first column the same
/// bytes fill the row exactly, wait at the edge, and the return and the space blank it again: nothing shows.
fn markUnfinishedLine() void {
    if (!sys.isatty(1)) return;
    const width = termWidth();
    if (width < 2) return;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(mem.gpa);
    out.appendSlice(mem.gpa, terminfo.reverse()) catch return;
    out.append(mem.gpa, '%') catch return;
    out.appendSlice(mem.gpa, terminfo.reset()) catch return;
    out.appendNTimes(mem.gpa, ' ', width - 1) catch return;
    out.appendSlice(mem.gpa, "\r \r") catch return;
    sys.write(1, out.items);
}

pub const Key = union(enum) {
    char: u21,
    ctrl: u8, // letter, lower case
    alt: u21,
    up,
    down,
    left,
    right,
    home,
    end,
    delete,
    backspace,
    enter,
    tab,
    back_tab,
    ctrl_left,
    ctrl_right,
    /// A paste: its text is in `pasted`.
    paste,
    eof,
};

// ---------------------------------------------------------------- rebinding

/// One key made to do what another does. There is no table of actions to name: a key is bound to the key that
/// has the action now (`term.bind("ctrl-o", "ctrl-k")` makes Ctrl-O kill to the end of the line).
const Remap = struct { from: Key, to: Key };
var remaps: std.ArrayList(Remap) = .empty;

const named_keys = [_]struct { name: []const u8, key: Key }{
    .{ .name = "up", .key = .up },           .{ .name = "down", .key = .down },
    .{ .name = "left", .key = .left },       .{ .name = "right", .key = .right },
    .{ .name = "home", .key = .home },       .{ .name = "end", .key = .end },
    .{ .name = "delete", .key = .delete },   .{ .name = "backspace", .key = .backspace },
    .{ .name = "enter", .key = .enter },     .{ .name = "tab", .key = .tab },
    .{ .name = "shift-tab", .key = .back_tab }, .{ .name = "ctrl-left", .key = .ctrl_left },
    .{ .name = "ctrl-right", .key = .ctrl_right },
};

/// Keys that are not for a script to take: Enter (a line could not be ended), and Ctrl-C, Ctrl-Z and Ctrl-D, which the
/// terminal or the end of the input are about.
pub fn isReserved(k: Key) bool {
    return switch (k) {
        .enter => true,
        .ctrl => |c| c == 'c' or c == 'z' or c == 'd' or c == 'j' or c == 'm',
        else => false,
    };
}

/// A key as a script writes it: `ctrl-o`, `alt-f`, `alt-enter`, `up`, `ctrl-left`, `shift-tab`; "none" is a key that
/// does nothing. Null when it is not one dksh knows.
pub fn parseKey(text: []const u8) ?Key {
    var buf: [32]u8 = undefined;
    if (text.len == 0 or text.len > buf.len) return null;
    const low = std.ascii.lowerString(&buf, text);
    if (std.mem.eql(u8, low, "none")) return .{ .char = 0 };
    for (named_keys) |n| if (std.mem.eql(u8, n.name, low)) return n.key;
    if (std.mem.startsWith(u8, low, "ctrl-") and low.len == 6) {
        const c = low[5];
        if (std.ascii.isAlphabetic(c) or c == '_') return .{ .ctrl = c };
        return null;
    }
    if (std.mem.eql(u8, low, "alt-enter")) return .{ .alt = '\r' };
    if (std.mem.startsWith(u8, low, "alt-") and low.len > 4) {
        const rest = text[4..]; // the case of the letter counts for alt-
        const len = std.unicode.utf8ByteSequenceLength(rest[0]) catch return null;
        if (len != rest.len) return null;
        const cp = std.unicode.utf8Decode(rest) catch return null;
        return .{ .alt = cp };
    }
    return null;
}

fn sameKey(a: Key, b: Key) bool {
    return std.meta.eql(a, b);
}

/// Make `from` do the work of `to` (nothing, for a `to` of "none").
pub fn bindKey(from: Key, to: Key) void {
    for (remaps.items) |*r| if (sameKey(r.from, from)) {
        r.to = to;
        return;
    };
    remaps.append(mem.gpa, .{ .from = from, .to = to }) catch @panic("out of memory");
}

/// Back to what the key does by itself.
pub fn unbindKey(from: Key) bool {
    for (remaps.items, 0..) |r, i| if (sameKey(r.from, from)) {
        _ = remaps.orderedRemove(i);
        return true;
    };
    return false;
}

/// The key as `parseKey` reads it.
pub fn keyName(k: Key, out: *std.ArrayList(u8)) void {
    switch (k) {
        .char => |c| if (c == 0) out.appendSlice(mem.gpa, "none") catch {} else {
            var b: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(c, &b) catch 0;
            out.appendSlice(mem.gpa, b[0..n]) catch {};
        },
        .ctrl => |c| out.print(mem.gpa, "ctrl-{c}", .{c}) catch {},
        .alt => |c| {
            if (c == '\r') {
                out.appendSlice(mem.gpa, "alt-enter") catch {};
                return;
            }
            var b: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(c, &b) catch 0;
            out.print(mem.gpa, "alt-{s}", .{b[0..n]}) catch {};
        },
        else => for (named_keys) |n| if (sameKey(n.key, k)) {
            out.appendSlice(mem.gpa, n.name) catch {};
            return;
        },
    }
}

/// Each remapping as {from, to} names.
pub fn bindings(gpa: std.mem.Allocator) [][2][]const u8 {
    const out = gpa.alloc([2][]const u8, remaps.items.len) catch @panic("out of memory");
    for (remaps.items, out) |r, *o| {
        var a: std.ArrayList(u8) = .empty;
        var b: std.ArrayList(u8) = .empty;
        keyName(r.from, &a);
        keyName(r.to, &b);
        o.* = .{ a.items, b.items };
    }
    return out;
}

fn remapped(k: Key) Key {
    for (remaps.items) |r| if (sameKey(r.from, k)) return r.to;
    return k;
}

/// The text of the last `.paste`, as the terminal sent it.
var pasted: []const u8 = "";

fn inputWaiting() bool {
    var fds = [_]linux.pollfd{.{ .fd = 0, .events = linux.POLL.IN, .revents = 0 }};
    const rc = linux.poll(&fds, 1, 0);
    return linux.errno(rc) == .SUCCESS and rc == 1;
}

/// Wait up to `ms` for input; whether there is some.
fn inputWithin(ms: i64) bool {
    if (ms <= 0) return inputWaiting();
    var fds = [_]linux.pollfd{.{ .fd = 0, .events = linux.POLL.IN, .revents = 0 }};
    const rc = linux.poll(&fds, 1, @intCast(ms));
    return linux.errno(rc) == .SUCCESS and rc == 1;
}

fn monoMs() i64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, @intCast(ts.sec)) * 1000 + @divTrunc(@as(i64, @intCast(ts.nsec)), 1_000_000);
}

/// A line this long is drawn at most this often while text keeps arriving (a big paste comes in pieces; drawing
/// the whole line after each piece makes the output grow with the square of the length).
const long_line = 2000;
const draw_every_ms = 100;

/// How long to leave between two drawings of a long line: the longer it is, the dearer each is.
fn drawGap(len: usize) i64 {
    return draw_every_ms + @as(i64, @intCast(len / 200));
}

/// The last `readByte` found the end of input. No byte value can say so: all
/// 256 of them can be typed or pasted.
var input_ended = false;

fn readByte(timeout_ms: i32) ?u8 {
    input_ended = false;
    // Typed while the terminal was being asked something.
    if (term.takeTyped()) |b| return b;
    if (timeout_ms >= 0) {
        var fds = [_]linux.pollfd{.{ .fd = 0, .events = linux.POLL.IN, .revents = 0 }};
        const rc = linux.poll(&fds, 1, timeout_ms);
        if (linux.errno(rc) == .INTR) return null;
        if (rc == 0) return null;
    }
    var b: [1]u8 = undefined;
    const n = sys.read(0, &b) catch return null;
    if (n == 0) {
        input_ended = true;
        return null;
    }
    return b[0];
}

fn readKey() Key {
    while (true) {
        const b = readByte(-1) orelse {
            if (input_ended) return .eof;
            continue;
        };
        switch (b) {
            '\r', '\n' => return .enter,
            '\t' => return .tab,
            127, 8 => return .backspace,
            27 => return readEscape(),
            1...7, 11...12, 14...26 => return .{ .ctrl = b + 'a' - 1 },
            31 => return .{ .ctrl = '_' },
            else => {
                if (b < 0x80) return .{ .char = b };
                const n = std.unicode.utf8ByteSequenceLength(b) catch continue;
                var buf: [4]u8 = undefined;
                buf[0] = b;
                var i: usize = 1;
                while (i < n) : (i += 1) buf[i] = readByte(-1) orelse break;
                const cp = std.unicode.utf8Decode(buf[0..n]) catch continue;
                return .{ .char = cp };
            },
        }
    }
}

/// What the database says the sequence is, else what it usually is.
fn readEscape() Key {
    sequence[0] = 27;
    sequence_len = 1;
    const usual = usualEscape();
    if (usual == .back_tab) return usual;
    const name = terminfo.keyName(sequence[0..sequence_len]) orelse return usual;
    const named = [_]struct { []const u8, Key }{
        .{ "up", .up },     .{ "down", .down }, .{ "left", .left },     .{ "right", .right },
        .{ "home", .home }, .{ "end", .end },   .{ "delete", .delete },
    };
    for (named) |k| {
        if (std.mem.eql(u8, name, k[0])) return k[1];
    }
    return .{ .alt = 0 };
}

/// The most a paste may be: more is cut off, and the rest of it is read and dropped.
const paste_limit = 16 * 1024 * 1024;

/// How long a paste may be silent before it is taken as over (a terminal or a connection that lost its end mark).
const paste_idle_ms = 1000;

/// Read what follows `ESC [ 200 ~` up to `ESC [ 201 ~`. Ctrl-C inside it throws the paste away, and so does a pause
/// of a second without its end: a paste that never ends must not leave the shell deaf.
fn readPaste() Key {
    var text: std.ArrayList(u8) = .empty;
    const end = "\x1b[201~";
    while (true) {
        const b = readByte(paste_idle_ms) orelse break;
        if (b == 3) {
            text.clearRetainingCapacity();
            break;
        }
        if (text.items.len < paste_limit) text.append(mem.gpa, b) catch break;
        if (std.mem.endsWith(u8, text.items, end)) {
            text.items.len -= end.len;
            break;
        }
    }
    pasted = cleanPaste(text.items);
    return .paste;
}

/// Index of the last byte of the escape sequence that starts at `raw[at]` (an ESC): `ESC [ ... final` (CSI), `ESC ] ... BEL`
/// or `ESC \\` (a string command: the title, a hyperlink, the clipboard), or ESC and one more byte.
fn endOfEscape(raw: []const u8, at: usize) usize {
    if (at + 1 >= raw.len) return at;
    var i = at + 1;
    switch (raw[i]) {
        '[' => {
            i += 1;
            while (i < raw.len and !(raw[i] >= 0x40 and raw[i] <= 0x7e)) i += 1;
            return @min(i, raw.len - 1);
        },
        ']', 'P', '_', '^', 'X' => {
            i += 1;
            while (i < raw.len) : (i += 1) {
                if (raw[i] == 0x07) return i;
                if (raw[i] == 0x1b and i + 1 < raw.len and raw[i + 1] == '\\') return i + 1;
            }
            return raw.len - 1;
        },
        // SS3 (F1 to F4, and the arrows of an application keypad): ESC O and one more byte.
        'O' => return @min(i + 1, raw.len - 1),
        else => return i,
    }
}

test "a paste loses its escape sequences whole" {
    const t = std.testing;
    try t.expectEqualStrings("echo red x", cleanPaste("echo \x1b[31mred\x1b[0m x"));
    try t.expectEqualStrings("a b", cleanPaste("a \x1b]0;a title\x07b"));
    try t.expectEqualStrings("a b", cleanPaste("a \x1b]8;;http://x\x1b\\b"));
    try t.expectEqualStrings("ab", cleanPaste("a\x1bOPb"));
    try t.expectEqualStrings("ab", cleanPaste("a\x1b[Ab"));
    try t.expectEqualStrings("a", cleanPaste("a\x1b"));
    try t.expectEqualStrings("a", cleanPaste("a\x1b[31"));
    try t.expectEqualStrings("one\ntwo\tx", cleanPaste("one\r\ntwo\tx"));
}

/// What a paste puts into the line: its text with every line end as a newline, a tab as a tab, and no other control
/// character (an escape sequence in a paste must not reach the screen or the program), and only valid UTF-8.
fn cleanPaste(raw: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < raw.len) : (i += 1) {
        const c = raw[i];
        if (c == '\r') {
            if (i + 1 < raw.len and raw[i + 1] == '\n') i += 1;
            out.append(mem.gpa, '\n') catch break;
        } else if (c == '\n' or c == '\t') {
            out.append(mem.gpa, c) catch break;
        } else if (c == 0x1b) {
            i = endOfEscape(raw, i);
        } else if (c < 0x20 or c == 0x7f) {
            continue;
        } else if (c < 0x80) {
            out.append(mem.gpa, c) catch break;
        } else {
            const n = std.unicode.utf8ByteSequenceLength(c) catch continue;
            if (i + n > raw.len or !std.unicode.utf8ValidateSlice(raw[i .. i + n])) continue;
            out.appendSlice(mem.gpa, raw[i .. i + n]) catch break;
            i += n - 1;
        }
    }
    return out.items;
}

var sequence: [16]u8 = undefined;
var sequence_len: usize = 0;

fn escapeByte() ?u8 {
    const b = readByte(60) orelse return null;
    if (sequence_len < sequence.len) {
        sequence[sequence_len] = b;
        sequence_len += 1;
    }
    return b;
}

fn usualEscape() Key {
    const b = escapeByte() orelse return .{ .alt = 27 };
    if (b == '[') {
        var params: [8]u8 = undefined;
        var n: usize = 0;
        while (true) {
            const c = escapeByte() orelse return .{ .alt = '[' };
            // The Linux console's F1 to F5 are ESC [ [ A to E.
            if (c == '[' and n == 0) {
                _ = escapeByte();
                return .{ .alt = 0 };
            }
            if ((c >= '0' and c <= '9') or c == ';' or c == '?') {
                if (n < params.len) {
                    params[n] = c;
                    n += 1;
                }
                continue;
            }
            const p = params[0..n];
            // A late answer from the terminal is not a key.
            if (p.len > 0 and p[0] == '?') return .{ .char = 0 };
            switch (c) {
                'A' => return .up,
                'B' => return .down,
                // Ctrl (;5) and Alt (;3, as macOS Terminal and some xterms send it) with an arrow: a word.
                'C' => return if (std.mem.eql(u8, p, "1;5") or std.mem.eql(u8, p, "1;3")) .ctrl_right else .right,
                'D' => return if (std.mem.eql(u8, p, "1;5") or std.mem.eql(u8, p, "1;3")) .ctrl_left else .left,
                'H' => return .home,
                'F' => return .end,
                'Z' => return .back_tab,
                '~' => {
                    if (std.mem.eql(u8, p, "200")) return readPaste();
                    if (std.mem.eql(u8, p, "3")) return .delete;
                    if (std.mem.eql(u8, p, "1") or std.mem.eql(u8, p, "7")) return .home;
                    if (std.mem.eql(u8, p, "4") or std.mem.eql(u8, p, "8")) return .end;
                    return .{ .alt = 0 };
                },
                else => return .{ .alt = 0 },
            }
        }
    }
    if (b == 'O') {
        const c = escapeByte() orelse return .{ .alt = 'O' };
        return switch (c) {
            'H' => .home,
            'F' => .end,
            'A' => .up,
            'B' => .down,
            'C' => .right,
            'D' => .left,
            else => .{ .alt = 0 },
        };
    }
    if (b == '_') {
        // A late graphics answer: ESC _ G ... ESC \.
        const first = escapeByte() orelse return .{ .alt = '_' };
        var last = first;
        while (escapeByte()) |c| {
            if (last == 27 and c == '\\') break;
            last = c;
        }
        return .{ .char = 0 };
    }
    if (b == 127 or b == 8) return .{ .alt = 127 };
    return .{ .alt = b };
}

// ================================================================== editing

const State = struct {
    prompt: []const u8,
    cont: []const u8,
    hooks: Hooks,
    buf: std.ArrayList(u8) = .empty,
    cursor: usize = 0,
    rows_above_cursor: usize = 0,
    hist_idx: usize = 0,
    hist_saved: []const u8 = "",
    hist_repeats: []const bool = &.{},
    hist_prefix: ?[]const u8 = null,
    last_was_tab: bool = false,
    /// Grey completion from history, drawn after the cursor; Right/End accepts it.
    ghost: []const u8 = "",
    show_ghost: bool = true,
    /// Earlier states of the line, for Ctrl-_ (undo); a run of typing is one step.
    undo: std.ArrayList(Snap) = .empty,
    typing: bool = false,
    /// What the last Ctrl-Y or Alt-. put in, so that Alt-Y and a second Alt-. can swap it.
    yank: ?Put = null,
    lastarg: ?Put = null,
};

const Snap = struct { text: []const u8, cursor: usize };
/// A piece of text put into the line: where, how long, and which kill or history line it came from.
const Put = struct { start: usize, len: usize, idx: usize };

/// Longest line whose earlier states are kept (a bigger one, a paste of a file, is not copied per key).
const undo_limit = 64 * 1024;
const undo_depth = 200;

fn recordUndo(st: *State, before: ?[]const u8, cursor: usize, key: Key) void {
    if (key != .char) st.typing = false;
    const text = before orelse {
        st.undo.clearRetainingCapacity();
        return;
    };
    if (std.mem.eql(u8, text, st.buf.items)) return;
    if (key == .char and st.typing) return; // goes on with a run of typing: its first state is kept
    st.typing = key == .char;
    if (st.undo.items.len >= undo_depth) _ = st.undo.orderedRemove(0);
    st.undo.append(mem.gpa, .{ .text = text, .cursor = cursor }) catch {};
}

fn undoLast(st: *State) void {
    const snap = st.undo.pop() orelse return;
    setBuffer(st, snap.text);
    st.cursor = @min(snap.cursor, st.buf.items.len);
    st.typing = false;
    st.hist_idx = history.items.len;
}

/// Replace `put`'s text with `text`, leaving the cursor after it.
fn swapPut(st: *State, put: Put, text: []const u8) Put {
    const end = @min(put.start + put.len, st.buf.items.len);
    st.buf.replaceRange(mem.gpa, put.start, end - put.start, text) catch return put;
    st.cursor = put.start + text.len;
    return .{ .start = put.start, .len = text.len, .idx = put.idx };
}

/// The last word of the history line `back` lines from the end (0 is the latest).
fn lastWordOf(back: usize) ?[]const u8 {
    if (back >= history.items.len) return null;
    const line = std.mem.trimEnd(u8, history.items[history.items.len - 1 - back], " \t\r\n");
    const at = std.mem.lastIndexOfAny(u8, line, " \t\n");
    const word = if (at) |a| line[a + 1 ..] else line;
    return if (word.len == 0) null else word;
}

fn isLetter(b: u8) bool {
    return b >= 0x80 or std.ascii.isAlphanumeric(b);
}

/// Alt-U, Alt-L, Alt-C: the word at the cursor (or the next one) in upper case, lower case, or capitalized.
fn changeCase(st: *State, mode: u8) void {
    const s = st.buf.items;
    const end = wordRight(s, st.cursor);
    if (end <= st.cursor) return;
    var from = st.cursor;
    while (from < end and !isLetter(s[from])) from += 1;
    if (from >= end) return;
    const part = s[from..end];
    const lang: case.Lang = .default;
    const out: []const u8 = switch (mode) {
        'u' => case.upper(mem.gpa, part, lang) catch return,
        'l' => case.lower(mem.gpa, part, lang) catch return,
        else => blk: {
            const first = nextBoundary(part, 0);
            const head = case.upper(mem.gpa, part[0..first], lang) catch return;
            const tail = case.lower(mem.gpa, part[first..], lang) catch return;
            break :blk mem.print("{s}{s}", .{ head, tail });
        },
    };
    st.buf.replaceRange(mem.gpa, from, part.len, out) catch return;
    st.cursor = from + out.len;
}

/// Set by Ctrl-X Ctrl-E: the line is to be edited in $VISUAL or $EDITOR.
var edit_wanted: ?[]const u8 = null;

/// The line Ctrl-X Ctrl-E was pressed on, once.
pub fn takeEdit() ?[]const u8 {
    const q = edit_wanted;
    edit_wanted = null;
    return q;
}

/// `s` without escape sequences and readline-style invisible markers.
fn visibleText(s: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        if (c == 27 and i + 1 < s.len and s[i + 1] == '[') {
            i += 2;
            while (i < s.len and !(s[i] >= 0x40 and s[i] <= 0x7E)) i += 1;
            i += 1;
        } else if (c == 1 or c == 2) {
            i += 1;
        } else {
            out.append(mem.gpa, c) catch {};
            i += 1;
        }
    }
    return out.items;
}

/// Terminal columns `s` takes, wide characters counting two.
fn visibleWidth(s: []const u8) usize {
    return widths.of(visibleText(s));
}

/// The end of the character at `i` and of what shares its columns: combining
/// marks, joined emoji, the second half of a flag.
fn clusterEnd(s: []const u8, i: usize) usize {
    var end = nextBoundary(s, i);
    while (end < s.len and s[end] != '\n') {
        const next = nextBoundary(s, end);
        const selector = std.mem.eql(u8, s[end..next], "\u{FE0F}");
        if (!selector and widths.of(s[i..next]) != widths.of(s[i..end])) break;
        end = next;
    }
    return end;
}

fn stripMarkers(s: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (s) |c| if (c != 1 and c != 2) out.append(mem.gpa, c) catch {};
    return out.items;
}

fn prevBoundary(s: []const u8, pos: usize) usize {
    if (pos == 0) return 0;
    var p = pos - 1;
    while (p > 0 and (s[p] & 0xC0) == 0x80) p -= 1;
    return p;
}

fn nextBoundary(s: []const u8, pos: usize) usize {
    if (pos >= s.len) return s.len;
    var p = pos + 1;
    while (p < s.len and (s[p] & 0xC0) == 0x80) p += 1;
    return p;
}

fn isWordByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80;
}

fn wordLeft(s: []const u8, pos: usize) usize {
    var p = pos;
    while (p > 0 and !isWordByte(s[p - 1])) p -= 1;
    while (p > 0 and isWordByte(s[p - 1])) p -= 1;
    return p;
}

fn wordRight(s: []const u8, pos: usize) usize {
    var p = pos;
    while (p < s.len and !isWordByte(s[p])) p += 1;
    while (p < s.len and isWordByte(s[p])) p += 1;
    return p;
}

const Layout = struct { end_row: usize, end_col: usize, cur_row: usize, cur_col: usize };

/// Where the next character goes.
const Cursor = struct {
    row: usize = 0,
    col: usize = 0,

    /// Make room for `w` columns: a wide character that does not fit at the
    /// end of a row goes to the next one.
    fn fit(c: *Cursor, w: usize, width: usize) void {
        if (c.col > 0 and c.col + w > width) c.newRow(0);
    }

    fn advance(c: *Cursor, w: usize, width: usize) bool {
        c.col += w;
        if (c.col < width) return false;
        c.newRow(0);
        return true;
    }

    fn newRow(c: *Cursor, col: usize) void {
        c.row += 1;
        c.col = col;
    }
};

/// Where the text starts: a prompt may have several lines, or wrap.
fn afterPrompt(prompt: []const u8, width: usize) Cursor {
    var c: Cursor = .{};
    var lines = std.mem.splitScalar(u8, visibleText(prompt), '\n');
    var first = true;
    while (lines.next()) |line| {
        if (!first) c.newRow(0);
        first = false;
        const w = widths.of(line);
        c.row += w / width;
        c.col = w % width;
    }
    return c;
}

fn layout(st: *State, width: usize) Layout {
    var at = afterPrompt(st.prompt, width);
    const cont = visibleWidth(st.cont);
    var cur = at;
    const text = st.buf.items;
    var i: usize = 0;
    while (i < text.len) {
        if (text[i] == '\n') {
            if (i == st.cursor) cur = at;
            at.newRow(cont);
            i += 1;
            continue;
        }
        const end = clusterEnd(text, i);
        const w = widths.of(text[i..end]);
        at.fit(w, width);
        if (st.cursor >= i and st.cursor < end) {
            cur = at;
            // Between a character and what combines with it.
            if (st.cursor > i) cur.col += widths.of(text[i..st.cursor]);
        }
        _ = at.advance(w, width);
        i = end;
    }
    if (st.cursor >= text.len) cur = at;
    return .{ .end_row = at.row, .end_col = at.col, .cur_row = cur.row, .cur_col = cur.col };
}

/// The rest of the newest history entry that starts with the buffer.
fn suggestion(st: *State) []const u8 {
    const text = st.buf.items;
    if (!st.hooks.colors or !st.show_ghost or text.len == 0 or st.cursor != text.len) return "";
    // Without colors it would look like something typed.
    if (terminfo.colorCount() == 0) return "";
    if (std.mem.indexOfScalar(u8, text, '\n') != null) return "";
    var i = history.items.len;
    while (i > 0) {
        i -= 1;
        const h = history.items[i];
        if (h.len > text.len and std.mem.startsWith(u8, h, text) and std.mem.indexOfScalar(u8, h, '\n') == null) return h[text.len..];
    }
    return "";
}

fn refresh(st: *State) void {
    const width = termWidth();
    var out: std.ArrayList(u8) = .empty;
    if (st.rows_above_cursor > 0) out.appendSlice(mem.gpa, terminfo.up(st.rows_above_cursor)) catch {};
    out.print(mem.gpa, "\r{s}", .{terminfo.clearToEnd()}) catch {};
    for (stripMarkers(st.prompt)) |c| {
        // The terminal is in raw mode: a new line needs the return too.
        if (c == '\n') out.append(mem.gpa, '\r') catch {};
        out.append(mem.gpa, c) catch {};
    }
    const text = st.buf.items;
    var at = afterPrompt(st.prompt, width);
    const cont_w = visibleWidth(st.cont);
    var classes: []u8 = &.{};
    if (st.hooks.colors) {
        if (st.hooks.highlight) |hl| {
            classes = mem.gpa.alloc(u8, text.len) catch &.{};
            if (classes.len == text.len) {
                @memset(classes, 0);
                hl(st.hooks.ctx, text, classes);
            } else classes = &.{};
        }
    }
    var cur_class: u8 = 0;
    var i: usize = 0;
    while (i < text.len) {
        const c = text[i];
        if (classes.len > 0 and classes[i] != cur_class and c != '\n') {
            cur_class = classes[i];
            out.appendSlice(mem.gpa, "\x1b[0m") catch {};
            if (cur_class < class_colors.len) {
                if (class_colors[cur_class]) |item| out.appendSlice(mem.gpa, on(item)) catch {};
            }
        }
        if (c == '\n') {
            out.appendSlice(mem.gpa, "\r\n") catch {};
            out.appendSlice(mem.gpa, stripMarkers(st.cont)) catch {};
            at.newRow(cont_w);
            i += 1;
            continue;
        }
        const end = clusterEnd(text, i);
        const w = widths.of(text[i..end]);
        const before = at.row;
        at.fit(w, width);
        if (at.row != before) out.appendSlice(mem.gpa, "\r\n") catch {};
        out.appendSlice(mem.gpa, text[i..end]) catch {};
        if (at.advance(w, width)) out.appendSlice(mem.gpa, "\r\n") catch {};
        i = end;
    }
    if (cur_class != 0) out.appendSlice(mem.gpa, "\x1b[0m") catch {};
    const lay = layout(st, width);
    // Draw the suggestion only when it fits on the current row.
    st.ghost = suggestion(st);
    if (st.ghost.len > 0) {
        if (lay.end_col + visibleWidth(st.ghost) + 1 < width) {
            out.print(mem.gpa, "{s}{s}\x1b[0m", .{ on(.suggestion), st.ghost }) catch {};
        } else st.ghost = "";
    }
    if (lay.end_row > lay.cur_row) out.appendSlice(mem.gpa, terminfo.up(lay.end_row - lay.cur_row)) catch {};
    out.appendSlice(mem.gpa, "\r") catch {};
    if (lay.cur_col > 0) out.appendSlice(mem.gpa, terminfo.right(lay.cur_col)) catch {};
    st.rows_above_cursor = lay.cur_row;
    sys.write(1, out.items);
}

fn insertText(st: *State, s: []const u8) void {
    st.buf.insertSlice(mem.gpa, st.cursor, s) catch return;
    st.cursor += s.len;
}

fn deleteRange(st: *State, from: usize, to: usize) void {
    if (from >= to) return;
    st.buf.replaceRange(mem.gpa, from, to - from, &.{}) catch return;
    if (st.cursor > from) st.cursor = if (st.cursor >= to) st.cursor - (to - from) else from;
}

/// The text last killed or copied: kept for the whole session, so Ctrl-Y brings back what an earlier line killed.
var kill_ring: []const u8 = "";
/// The last kills, oldest first: Alt-Y after Ctrl-Y goes back through them.
var kills: std.ArrayList([]const u8) = .empty;

fn keepKill(text: []const u8) void {
    if (kills.items.len >= 60) _ = kills.orderedRemove(0);
    kills.append(mem.gpa, text) catch {};
}

/// Offer `text` to the terminal's clipboard (OSC 52): most terminals take it, and tmux does with `set-clipboard on`;
/// one that does not just ignores it. Only to a terminal, and at most 100 KB (some refuse more).
fn copyToClipboard(text: []const u8) void {
    if (text.len == 0 or text.len > 100_000 or !sys.isatty(1) or !terminfo.editable()) return;
    const enc = std.base64.standard.Encoder;
    const out = mem.gpa.alloc(u8, "\x1b]52;c;".len + enc.calcSize(text.len) + 1) catch return;
    defer mem.gpa.free(out);
    @memcpy(out[0.."\x1b]52;c;".len], "\x1b]52;c;");
    const n = enc.encode(out["\x1b]52;c;".len..][0..enc.calcSize(text.len)], text).len;
    out[out.len - 1] = 7; // BEL ends it
    sys.write(1, out[0 .. "\x1b]52;c;".len + n + 1]);
}

fn killRange(st: *State, from: usize, to: usize) void {
    if (from >= to) return;
    kill_ring = mem.dupe(st.buf.items[from..to]);
    keepKill(kill_ring);
    deleteRange(st, from, to);
}

fn setBuffer(st: *State, text: []const u8) void {
    st.buf.clearRetainingCapacity();
    st.buf.appendSlice(mem.gpa, text) catch {};
    st.cursor = st.buf.items.len;
}

fn lineStart(st: *State) usize {
    var p = st.cursor;
    while (p > 0 and st.buf.items[p - 1] != '\n') p -= 1;
    return p;
}

fn lineEnd(st: *State) usize {
    var p = st.cursor;
    while (p < st.buf.items.len and st.buf.items[p] != '\n') p += 1;
    return p;
}

// ----------------------------------------------------------------- history

/// For each history line, whether the same command was run again later.
fn repeats() []const bool {
    const out = mem.gpa.alloc(bool, history.items.len) catch return &.{};
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var i = history.items.len;
    while (i > 0) {
        i -= 1;
        const entry = seen.getOrPut(mem.gpa, history.items[i]) catch return &.{};
        out[i] = entry.found_existing;
    }
    return out;
}

/// A line Up and Down stop at: each command once, where it was run last.
fn offered(st: *State, i: usize) bool {
    if (i < st.hist_repeats.len and st.hist_repeats[i]) return false;
    return st.hist_prefix == null or std.mem.startsWith(u8, history.items[i], st.hist_prefix.?);
}

/// Characters between `from` and `to` (a column, counted in characters, not bytes).
fn columnOf(s: []const u8, from: usize, to: usize) usize {
    var n: usize = 0;
    var p = from;
    while (p < to) : (p = nextBoundary(s, p)) n += 1;
    return n;
}

/// Where column `col` is on the line that starts at `start` (its end if the line is shorter).
fn atColumn(s: []const u8, start: usize, col: usize) usize {
    var p = start;
    var n: usize = 0;
    while (p < s.len and s[p] != '\n' and n < col) : (n += 1) p = nextBoundary(s, p);
    return p;
}

/// Up: a line higher in a command of several lines, the history only from its first line.
fn lineUp(st: *State) void {
    const start = lineStart(st);
    if (start == 0) return historyUp(st);
    const col = columnOf(st.buf.items, start, st.cursor);
    var above = start - 1;
    while (above > 0 and st.buf.items[above - 1] != '\n') above -= 1;
    st.cursor = atColumn(st.buf.items, above, col);
}

/// Down: a line lower, the history only from the last line.
fn lineDown(st: *State) void {
    const end = lineEnd(st);
    if (end >= st.buf.items.len) return historyDown(st);
    const col = columnOf(st.buf.items, lineStart(st), st.cursor);
    st.cursor = atColumn(st.buf.items, end + 1, col);
}

fn historyUp(st: *State) void {
    if (st.hist_idx == history.items.len) {
        st.hist_saved = mem.dupe(st.buf.items);
        // A partly typed line searches by prefix.
        st.hist_prefix = if (st.cursor > 0) mem.dupe(st.buf.items[0..st.cursor]) else null;
        st.hist_repeats = repeats();
    }
    var i = st.hist_idx;
    while (i > 0) {
        i -= 1;
        if (offered(st, i)) {
            st.hist_idx = i;
            setBuffer(st, history.items[i]);
            return;
        }
    }
}

fn historyDown(st: *State) void {
    if (st.hist_idx >= history.items.len) return;
    var i = st.hist_idx + 1;
    while (i < history.items.len) : (i += 1) {
        if (offered(st, i)) {
            st.hist_idx = i;
            setBuffer(st, history.items[i]);
            return;
        }
    }
    st.hist_idx = history.items.len;
    setBuffer(st, st.hist_saved);
    if (st.hist_prefix) |p| st.cursor = p.len;
}

fn resetHistoryNav(st: *State) void {
    st.hist_idx = history.items.len;
    st.hist_prefix = null;
}

// ------------------------------------------------------------------ Ctrl-R

pub const Match = enum { no, loose, exact };

/// How well `line` matches every word of `query`, in any order. A word typed
/// in lower case matches either case. `exact` is each word as it stands;
/// `loose` also lets a word's characters be spread out, in order.
pub fn match(line: []const u8, query: []const u8) Match {
    var result: Match = .exact;
    var words = std.mem.tokenizeAny(u8, query, " \t\n");
    while (words.next()) |word| {
        var fold = true;
        for (word) |c| if (std.ascii.isUpper(c)) {
            fold = false;
        };
        const found = if (fold) std.ascii.findIgnoreCase(line, word) != null else std.mem.indexOf(u8, line, word) != null;
        if (found) continue;
        var i: usize = 0;
        for (line) |c| {
            if (i < word.len and (if (fold) std.ascii.toLower(c) else c) == word[i]) i += 1;
        }
        if (i < word.len) return .no;
        result = .loose;
    }
    return result;
}

const Filter = struct { folder: ?[]const u8 = null, session: bool = false, succeeded: bool = false };

/// History entries to offer: exact matches before loose ones, newest first in
/// each, and each command once.
fn search(query: []const u8, filter: Filter) []const usize {
    var exact: std.ArrayList(usize) = .empty;
    var loose: std.ArrayList(usize) = .empty;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var i = history.items.len;
    while (i > 0) {
        i -= 1;
        const m = meta.items[i];
        if (filter.session and i < session_start) continue;
        if (filter.folder) |f| if (m.dir == null or !std.mem.eql(u8, m.dir.?, f)) continue;
        if (filter.succeeded and (m.status == null or m.status.? != 0)) continue;
        const kind = match(history.items[i], query);
        if (kind == .no) continue;
        const entry = seen.getOrPut(mem.gpa, history.items[i]) catch break;
        if (entry.found_existing) continue;
        (if (kind == .exact) &exact else &loose).append(mem.gpa, i) catch break;
    }
    exact.appendSlice(mem.gpa, loose.items) catch {};
    return exact.items;
}

fn termHeight() usize {
    var ws: std.posix.winsize = undefined;
    if (linux.errno(linux.ioctl(1, linux.T.IOCGWINSZ, @intFromPtr(&ws))) == .SUCCESS and ws.row > 0) return ws.row;
    return 24;
}

/// Draw the search below the cursor and leave the cursor after the query.
fn drawSearch(query: []const u8, found: []const usize, selected: usize, filter: Filter, colored: bool) void {
    const cols = termWidth();
    const rows = @min(10, termHeight() -| 3);
    var out: std.ArrayList(u8) = .empty;
    const put = struct {
        fn put(o: *std.ArrayList(u8), s: []const u8) void {
            o.appendSlice(mem.gpa, s) catch {};
        }
    }.put;
    var head: std.ArrayList(u8) = .empty;
    put(&head, "history> ");
    put(&head, term.clean(query, false));
    const cursor_col = @min(widths.of(head.items), cols -| 1);
    if (filter.folder != null) put(&head, "  [this folder]");
    if (filter.session) put(&head, "  [this session]");
    if (filter.succeeded) put(&head, "  [succeeded]");
    put(&out, "\r");
    put(&out, terminfo.clearToEnd());
    put(&out, head.items[0..term.prefix(head.items, cols -| 1)]);
    const top = if (selected >= rows) selected + 1 - rows else 0;
    var lines: usize = 0;
    for (found[@min(top, found.len)..], top..) |at, i| {
        if (lines == rows) break;
        const line = mem.print("{s}{s}", .{ if (i == selected) "> " else "  ", term.clean(history.items[at], false) });
        put(&out, "\r\n");
        if (i == selected and colored) put(&out, terminfo.reverse());
        put(&out, line[0..term.prefix(line, cols -| 1)]);
        if (i == selected and colored) put(&out, "\x1b[0m");
        lines += 1;
    }
    if (found.len == 0) {
        put(&out, "\r\n  (nothing matches)");
        lines += 1;
    }
    const hint = "Enter run  Tab edit  ^D folder  ^S session  ^O succeeded  Esc cancel";
    put(&out, "\r\n");
    if (colored) put(&out, on(.suggestion));
    put(&out, hint[0..term.prefix(hint, cols -| 1)]);
    if (colored) put(&out, "\x1b[0m");
    lines += 1;
    put(&out, terminfo.up(lines));
    put(&out, "\r");
    if (cursor_col > 0) put(&out, terminfo.right(cursor_col));
    sys.write(1, out.items);
}

/// From the start of this line to the end of the screen.
fn clearBelow() void {
    sys.write(1, "\r");
    sys.write(1, terminfo.clearToEnd());
}

/// Search the history in a list under the prompt. Returns the key that ended
/// it, to be handled as usual, or null to run the chosen line.
fn reverseSearch(st: *State) ?Key {
    var query: std.ArrayList(u8) = .empty;
    const saved = mem.dupe(st.buf.items);
    if (std.mem.indexOfScalar(u8, saved, '\n') == null) query.appendSlice(mem.gpa, saved) catch {};
    var filter: Filter = .{};
    var selected: usize = 0;
    // Start from the top of what is drawn, so the list has one place.
    if (st.rows_above_cursor > 0) sys.write(1, terminfo.up(st.rows_above_cursor));
    st.rows_above_cursor = 0;
    while (true) {
        const found = search(query.items, filter);
        selected = @min(selected, found.len -| 1);
        drawSearch(query.items, found, selected, filter, st.hooks.colors);
        const chosen: ?[]const u8 = if (found.len > 0) history.items[found[selected]] else null;
        const key = readKey();
        switch (key) {
            .char => |c| {
                if (c == 0) continue;
                var b: [4]u8 = undefined;
                const n = std.unicode.utf8Encode(c, &b) catch continue;
                query.appendSlice(mem.gpa, b[0..n]) catch {};
                selected = 0;
            },
            .backspace => {
                if (query.items.len > 0) query.items.len = prevBoundary(query.items, query.items.len);
                selected = 0;
            },
            .up => selected -|= 1,
            .down => selected += 1,
            .ctrl => |c| switch (c) {
                'r', 'n' => selected += 1,
                'p' => selected -|= 1,
                'u' => query.items.len = 0,
                'd' => filter.folder = if (filter.folder == null) (sys.getcwd(mem.gpa) catch null) else null,
                's' => filter.session = !filter.session,
                'o' => filter.succeeded = !filter.succeeded,
                'g', 'c' => break,
                else => {
                    setBuffer(st, chosen orelse saved);
                    clearBelow();
                    return key;
                },
            },
            .tab => {
                setBuffer(st, chosen orelse saved);
                clearBelow();
                return .{ .char = 0 };
            },
            .enter => {
                if (chosen == null) continue;
                setBuffer(st, chosen.?);
                clearBelow();
                return null;
            },
            // A lone Escape.
            .alt => |c| {
                if (c == 27) break;
                setBuffer(st, chosen orelse saved);
                clearBelow();
                return key;
            },
            .eof => break,
            else => {
                setBuffer(st, chosen orelse saved);
                clearBelow();
                return key;
            },
        }
    }
    setBuffer(st, saved);
    clearBelow();
    return .{ .char = 0 };
}

// -------------------------------------------------------------- completion

fn commonPrefix(items: []const Item) []const u8 {
    var p: []const u8 = items[0].text;
    for (items[1..]) |it| {
        var n: usize = 0;
        while (n < p.len and n < it.text.len and p[n] == it.text[n]) n += 1;
        p = p[0..n];
    }
    // Do not split a UTF-8 sequence.
    while (p.len > 0 and p.len < items[0].text.len and (items[0].text[p.len] & 0xC0) == 0x80) p = p[0 .. p.len - 1];
    return p;
}

fn showCandidates(st: *State, items: []const Item) void {
    // Move below the edited text, list, then redraw from a fresh line.
    const width = termWidth();
    const lay = layout(st, width);
    var out: std.ArrayList(u8) = .empty;
    if (lay.end_row > lay.cur_row) out.appendSlice(mem.gpa, terminfo.down(lay.end_row - lay.cur_row)) catch {};
    out.appendSlice(mem.gpa, "\r\n") catch {};
    var maxw: usize = 0;
    for (items) |it| maxw = @max(maxw, visibleWidth(it.shown));
    const colw = maxw + 2;
    const cols = @max(1, width / colw);
    for (items, 0..) |it, i| {
        out.appendSlice(mem.gpa, it.shown) catch {};
        if ((i + 1) % cols == 0 or i + 1 == items.len) {
            out.appendSlice(mem.gpa, "\r\n") catch {};
        } else out.appendNTimes(mem.gpa, ' ', colw - visibleWidth(it.shown)) catch {};
    }
    sys.write(1, out.items);
    st.rows_above_cursor = 0;
}

/// Put a candidate in place of the word.
fn accept(st: *State, comp: Completion, it: Item) void {
    const rep = mem.print("{s}{s}", .{ it.text, it.append });
    st.buf.replaceRange(mem.gpa, comp.start, comp.end - comp.start, rep) catch return;
    st.cursor = comp.start + rep.len;
}

const Grid = struct { cell: usize, columns: usize, rows: usize, page: usize };

fn grid(items: []const Item) Grid {
    const width = termWidth();
    var maxw: usize = 1;
    for (items) |it| maxw = @max(maxw, widths.of(term.clean(it.shown, false)));
    // A mark before each and a space after.
    const cell = @min(maxw + 2, @max(width -| 1, 4));
    const columns = @max(1, width / cell);
    return .{ .cell = cell, .columns = columns, .rows = (items.len + columns - 1) / columns, .page = @max(1, @min(12, termHeight() -| 3)) };
}

/// Draw the list under the edited line and put the cursor back.
fn drawMenu(st: *State, items: []const Item, g: Grid, selected: ?usize, top: usize) void {
    const lay = layout(st, termWidth());
    var out: std.ArrayList(u8) = .empty;
    const put = struct {
        fn put(o: *std.ArrayList(u8), s: []const u8) void {
            o.appendSlice(mem.gpa, s) catch {};
        }
    }.put;
    if (lay.end_row > lay.cur_row) put(&out, terminfo.down(lay.end_row - lay.cur_row));
    var lines: usize = 0;
    var row = top;
    while (row < g.rows and row < top + g.page) : (row += 1) {
        put(&out, "\r\n");
        if (lines == 0) put(&out, terminfo.clearToEnd());
        lines += 1;
        var col: usize = 0;
        while (col < g.columns and row * g.columns + col < items.len) : (col += 1) {
            const i = row * g.columns + col;
            const chosen = selected != null and selected.? == i;
            const shown = term.clean(items[i].shown, false);
            const text = shown[0..term.prefix(shown, g.cell -| 2)];
            if (chosen and st.hooks.colors) put(&out, terminfo.reverse());
            put(&out, if (chosen) ">" else " ");
            put(&out, text);
            if (chosen and st.hooks.colors) put(&out, "\x1b[0m");
            out.appendNTimes(mem.gpa, ' ', g.cell -| 1 -| widths.of(text)) catch {};
        }
    }
    if (g.rows > g.page) {
        const note = mem.print("rows {d}-{d} of {d}, {d} choices", .{ top + 1, row, g.rows, items.len });
        put(&out, "\r\n");
        lines += 1;
        if (st.hooks.colors) put(&out, on(.suggestion));
        put(&out, note[0..term.prefix(note, termWidth() -| 1)]);
        if (st.hooks.colors) put(&out, "\x1b[0m");
    }
    put(&out, terminfo.up(lines + lay.end_row - lay.cur_row));
    put(&out, "\r");
    if (lay.cur_col > 0) put(&out, terminfo.right(lay.cur_col));
    sys.write(1, out.items);
}

/// Choose from a list under the prompt: Tab and the arrows move, Enter takes
/// the choice, Escape leaves the line as it was. Any other key takes the
/// choice, if one is marked, and is then handled as usual (returned).
fn menu(st: *State, comp: Completion) ?Key {
    var selected: ?usize = null;
    var top: usize = 0;
    st.show_ghost = false;
    refresh(st);
    const after: ?Key = while (true) {
        const g = grid(comp.items);
        if (selected) |s| {
            const row = s / g.columns;
            if (row < top) top = row;
            if (row >= top + g.page) top = row + 1 - g.page;
        }
        drawMenu(st, comp.items, g, selected, top);
        const key = readKey();
        const n = comp.items.len;
        const at = selected orelse 0;
        switch (key) {
            .tab, .right => selected = if (selected == null) 0 else (at + 1) % n,
            .back_tab, .left => selected = if (selected == null) n - 1 else (at + n - 1) % n,
            .down => selected = if (selected == null) 0 else if (at + g.columns < n) at + g.columns else at % g.columns,
            .up => selected = if (selected == null) 0 else if (at >= g.columns) at - g.columns else at,
            .enter => {
                if (selected) |s| accept(st, comp, comp.items[s]);
                break null;
            },
            .eof => break key,
            .ctrl => |c| switch (c) {
                'g', 'c' => break null,
                'n' => selected = if (selected == null) 0 else (at + 1) % n,
                'p' => selected = if (selected == null) n - 1 else (at + n - 1) % n,
                else => {
                    if (selected) |s| accept(st, comp, comp.items[s]);
                    break key;
                },
            },
            // A lone Escape leaves the line alone.
            .alt => |c| {
                if (c == 27) break null;
                break key;
            },
            else => {
                if (selected) |s| accept(st, comp, comp.items[s]);
                break key;
            },
        }
    };
    // Take the list away.
    const lay = layout(st, termWidth());
    var out: std.ArrayList(u8) = .empty;
    if (lay.end_row > lay.cur_row) out.appendSlice(mem.gpa, terminfo.down(lay.end_row - lay.cur_row)) catch {};
    out.print(mem.gpa, "\r\n{s}{s}\r", .{ terminfo.clearToEnd(), terminfo.up(1 + lay.end_row - lay.cur_row) }) catch {};
    if (lay.cur_col > 0) out.appendSlice(mem.gpa, terminfo.right(lay.cur_col)) catch {};
    sys.write(1, out.items);
    return after;
}

/// Returns a key that ended the list and is still to be handled.
fn doComplete(st: *State) ?Key {
    const comp = st.hooks.complete(st.hooks.ctx, st.buf.items, st.cursor) orelse return null;
    if (comp.items.len == 0) return null;
    if (comp.items.len == 1) {
        accept(st, comp, comp.items[0]);
        st.last_was_tab = false;
        return null;
    }
    const lcp = commonPrefix(comp.items);
    const typed = st.buf.items[comp.start..comp.end];
    // Only ever add to what was typed: `kill fire` must not lose "fire".
    if (lcp.len > typed.len and std.mem.startsWith(u8, lcp, typed)) {
        st.buf.replaceRange(mem.gpa, comp.start, comp.end - comp.start, lcp) catch return null;
        st.cursor = comp.start + lcp.len;
        // Still ambiguous: the next Tab lists the candidates.
        st.last_was_tab = true;
        return null;
    }
    if (st.last_was_tab) {
        st.last_was_tab = false;
        // A list to move in needs room below the line.
        if (termHeight() >= 5 and termWidth() >= 20) return menu(st, comp);
        showCandidates(st, comp.items);
    } else st.last_was_tab = true;
    return null;
}

// -------------------------------------------------------------------- main

fn transpose(st: *State) void {
    const s = st.buf.items;
    if (s.len < 2) return;
    var at = st.cursor;
    if (at == s.len) at = prevBoundary(s, at);
    if (at == 0) return;
    const a = prevBoundary(s, at);
    const b = nextBoundary(s, at);
    const first = mem.dupe(s[a..at]);
    const second = mem.dupe(s[at..b]);
    st.buf.replaceRange(mem.gpa, a, b - a, mem.print("{s}{s}", .{ second, first })) catch return;
    st.cursor = b;
}

/// Read one (possibly multi-line) command. Null means end of input.
/// Where the line cannot be edited in place, the terminal's own line editing.
var cancelled = false;

fn readCooked(prompt: []const u8, cont_prompt: []const u8, hooks: Hooks) ?[]const u8 {
    sys.write(1, stripMarkers(prompt));
    var text = readPlain() orelse return null;
    while (!hooks.isComplete(hooks.ctx, text)) {
        sys.write(1, stripMarkers(cont_prompt));
        const more = readPlain() orelse break;
        if (cancelled) return "";
        text = mem.print("{s}\n{s}", .{ text, more });
    }
    return text;
}

pub fn readLine(prompt: []const u8, cont_prompt: []const u8, hooks: Hooks) ?[]const u8 {
    if (sys.isatty(0) and !terminfo.editable()) return readCooked(prompt, cont_prompt, hooks);
    if (!enterRaw()) {
        // Not a terminal: plain buffered read.
        sys.write(1, stripMarkers(prompt));
        return readPlain();
    }
    defer leaveRaw();
    var st: State = .{ .prompt = prompt, .cont = cont_prompt, .hooks = hooks };
    st.hist_idx = history.items.len;
    if (pending_text) |t| {
        pending_text = null;
        setBuffer(&st, t);
    }
    markUnfinishedLine();
    refresh(&st);

    var pending: ?Key = null;
    var owed = false; // a drawing was skipped (see long_line)
    var last_draw = monoMs();
    while (true) {
        if (owed and pending == null and !inputWithin(drawGap(st.buf.items.len) - (monoMs() - last_draw))) {
            refresh(&st);
            last_draw = monoMs();
            owed = false;
        }
        const key = remapped(pending orelse readKey());
        pending = null;
        st.show_ghost = true;
        var tab = false;
        const before: ?[]const u8 = if (st.buf.items.len <= undo_limit) mem.dupe(st.buf.items) else null;
        const before_cursor = st.cursor;
        var undone = false;
        var kept_yank = false;
        var kept_arg = false;
        defer {
            if (!undone) recordUndo(&st, before, before_cursor, key);
            if (!kept_yank) st.yank = null;
            if (!kept_arg) st.lastarg = null;
        }
        switch (key) {
            .eof => return null,
            .enter => {
                if (!hooks.isComplete(hooks.ctx, st.buf.items)) {
                    st.cursor = st.buf.items.len;
                    insertText(&st, "\n");
                    refresh(&st);
                    continue;
                }
                st.cursor = st.buf.items.len;
                st.show_ghost = false;
                refresh(&st);
                sys.write(1, "\r\n");
                term.keepTypeAhead();
                return st.buf.items;
            },
            .char => |c| {
                if (c == 0) {} else {
                    var b: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(c, &b) catch continue;
                    insertText(&st, b[0..n]);
                    resetHistoryNav(&st);
                }
            },
            .paste => {
                insertText(&st, pasted);
                resetHistoryNav(&st);
            },
            .backspace => {
                deleteRange(&st, prevBoundary(st.buf.items, st.cursor), st.cursor);
                resetHistoryNav(&st);
            },
            .delete => deleteRange(&st, st.cursor, nextBoundary(st.buf.items, st.cursor)),
            .left => st.cursor = prevBoundary(st.buf.items, st.cursor),
            .right => {
                if (st.cursor == st.buf.items.len and st.ghost.len > 0) {
                    insertText(&st, st.ghost);
                } else st.cursor = nextBoundary(st.buf.items, st.cursor);
            },
            .home => st.cursor = lineStart(&st),
            .end => {
                if (st.cursor == st.buf.items.len and st.ghost.len > 0) {
                    insertText(&st, st.ghost);
                } else st.cursor = lineEnd(&st);
            },
            .ctrl_left => st.cursor = wordLeft(st.buf.items, st.cursor),
            .ctrl_right => st.cursor = wordRight(st.buf.items, st.cursor),
            .back_tab => {},
            .up => lineUp(&st),
            .down => lineDown(&st),
            .tab => {
                tab = true;
                pending = doComplete(&st);
            },
            .alt => |c| switch (c) {
                // Alt-Enter: a new line at the cursor, though what is there is a whole command.
                '\r', '\n' => {
                    insertText(&st, "\n");
                    resetHistoryNav(&st);
                },
                'u', 'l', 'c' => changeCase(&st, @intCast(c)),
                // Alt-Y after Ctrl-Y: the kill before the one just put back.
                'y' => if (st.yank) |y| {
                    if (kills.items.len > 1) {
                        const idx = if (y.idx == 0) kills.items.len - 1 else y.idx - 1;
                        var next = swapPut(&st, y, kills.items[idx]);
                        next.idx = idx;
                        st.yank = next;
                        kept_yank = true;
                    }
                },
                // Alt-.: the last word of the previous command; again, of the one before.
                '.' => {
                    const prior: ?Put = st.lastarg;
                    const idx = if (prior) |p| p.idx + 1 else 0;
                    if (lastWordOf(idx)) |word| {
                        if (prior) |p| {
                            var next = swapPut(&st, p, word);
                            next.idx = idx;
                            st.lastarg = next;
                        } else {
                            const at = st.cursor;
                            insertText(&st, word);
                            st.lastarg = .{ .start = at, .len = word.len, .idx = idx };
                        }
                        kept_arg = true;
                    } else if (prior != null) kept_arg = true;
                },
                'b' => st.cursor = wordLeft(st.buf.items, st.cursor),
                'f' => st.cursor = wordRight(st.buf.items, st.cursor),
                'd' => killRange(&st, st.cursor, wordRight(st.buf.items, st.cursor)),
                127 => killRange(&st, wordLeft(st.buf.items, st.cursor), st.cursor),
                // Copy the whole line, as it is, to Ctrl-Y and to the terminal's clipboard.
                'w' => {
                    kill_ring = mem.dupe(st.buf.items);
                    keepKill(kill_ring);
                    copyToClipboard(st.buf.items);
                },
                // The history picker: the shell opens it, and the next
                // prompt holds what is chosen.
                'r' => {
                    pick_wanted = mem.dupe(st.buf.items);
                    st.cursor = st.buf.items.len;
                    st.show_ghost = false;
                    refresh(&st);
                    sys.write(1, "\r\n");
                    return "";
                },
                else => {},
            },
            .ctrl => |c| switch (c) {
                'a' => st.cursor = lineStart(&st),
                'e' => {
                    if (st.cursor == st.buf.items.len and st.ghost.len > 0) {
                        insertText(&st, st.ghost);
                    } else st.cursor = lineEnd(&st);
                },
                'b' => st.cursor = prevBoundary(st.buf.items, st.cursor),
                'f' => {
                    if (st.cursor == st.buf.items.len and st.ghost.len > 0) {
                        insertText(&st, st.ghost);
                    } else st.cursor = nextBoundary(st.buf.items, st.cursor);
                },
                'd' => {
                    if (st.buf.items.len == 0) return null;
                    deleteRange(&st, st.cursor, nextBoundary(st.buf.items, st.cursor));
                },
                'h' => deleteRange(&st, prevBoundary(st.buf.items, st.cursor), st.cursor),
                'k' => killRange(&st, st.cursor, if (st.cursor < st.buf.items.len and st.buf.items[st.cursor] == '\n') st.cursor + 1 else lineEnd(&st)),
                'u' => killRange(&st, lineStart(&st), st.cursor),
                'w' => killRange(&st, wordLeft(st.buf.items, st.cursor), st.cursor),
                'y' => {
                    const at = st.cursor;
                    insertText(&st, kill_ring);
                    if (kills.items.len > 0) st.yank = .{ .start = at, .len = kill_ring.len, .idx = kills.items.len - 1 };
                    kept_yank = true;
                },
                '_' => {
                    undoLast(&st);
                    undone = true;
                },
                'v', 'q' => switch (readKey()) {
                    .tab => insertText(&st, "\t"),
                    .char => |cp| if (cp != 0) {
                        var b: [4]u8 = undefined;
                        const n = std.unicode.utf8Encode(cp, &b) catch 0;
                        insertText(&st, b[0..n]);
                    },
                    else => {},
                },
                'x' => switch (readKey()) {
                    .ctrl => |c2| switch (c2) {
                        'u', '_' => {
                            undoLast(&st);
                            undone = true;
                        },
                        'e' => {
                            edit_wanted = mem.dupe(st.buf.items);
                            st.cursor = st.buf.items.len;
                            st.show_ghost = false;
                            refresh(&st);
                            sys.write(1, "\r\n");
                            return "";
                        },
                        else => {},
                    },
                    else => {},
                },
                't' => transpose(&st),
                'l' => {
                    sys.write(1, terminfo.clear());
                    st.rows_above_cursor = 0;
                },
                'p' => lineUp(&st),
                'n' => lineDown(&st),
                'r' => {
                    pending = reverseSearch(&st);
                    if (pending == null) {
                        // Enter during search: accept and run the found line.
                        refresh(&st);
                        sys.write(1, "\r\n");
                        return st.buf.items;
                    }
                    if (pending.? == .char and pending.?.char == 0) pending = null;
                },
                'c' => {
                    sys.write(1, "^C\r\n");
                    return "";
                },
                'j' => {
                    if (hooks.isComplete(hooks.ctx, st.buf.items)) {
                        st.cursor = st.buf.items.len;
                        refresh(&st);
                        sys.write(1, "\r\n");
                        return st.buf.items;
                    }
                },
                else => {},
            },
        }
        if (!tab) st.last_was_tab = false;
        // Pasted text: draw once it is all in, not after every character.
        if (key == .char and inputWaiting()) {
            st.ghost = ""; // not drawn, so it cannot be accepted
            continue;
        }
        if (key == .char and st.buf.items.len >= long_line and monoMs() - last_draw < drawGap(st.buf.items.len)) {
            st.ghost = "";
            owed = true;
            continue;
        }
        refresh(&st);
        last_draw = monoMs();
        owed = false;
    }
}

/// Null at end of input. After Ctrl-C (the terminal in line mode sends the
/// signal and drops what was typed) it is an empty line, and `cancelled` is set.
fn readPlain() ?[]const u8 {
    var line: std.ArrayList(u8) = .empty;
    var b: [1]u8 = undefined;
    var any = false;
    cancelled = false;
    while (true) {
        const n = sys.read(0, &b) catch {
            if (!signals.interruptPending()) return null;
            signals.clearInterrupt();
            cancelled = true;
            sys.write(1, "\n");
            return "";
        };
        if (n == 0) break;
        any = true;
        if (b[0] == '\n') return line.items;
        line.append(mem.gpa, b[0]) catch return null;
    }
    return if (any) line.items else null;
}

/// Restore the terminal (used on exit paths).
pub fn restoreTerminal() void {
    leaveRaw();
}
