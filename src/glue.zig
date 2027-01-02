// SPDX-License-Identifier: GPL-2.0-or-later
//! Small functions for scripts that run programs unattended: waiting and
//! trying again (`retry`, `waitFor`, `timeout`), times
//! (`time.duration`, `time.since`) and checksums (`hash.sha256`).

const std = @import("std");
const linux = @import("os.zig").linux;
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const value = @import("value.zig");
const datetime = @import("datetime.zig");
const builtins = @import("builtins.zig");
const deadline = @import("deadline.zig");
const lib = @import("lib.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;

fn needFn(ip: *Interp, v: Value, span: Span, who: []const u8, what: []const u8) Error!Value {
    switch (v) {
        .func, .native, .bound => return v,
        else => return ip.raise(span, "{s}: {s} must be a function, got {s}", .{ who, what, v.typeName() }),
    }
}

fn needNumber(ip: *Interp, v: Value, span: Span, who: []const u8, what: []const u8) Error!f64 {
    return switch (v) {
        .int => |i| @floatFromInt(i),
        .float => |f| f,
        else => ip.raise(span, "{s}: {s} must be a number, got {s}", .{ who, what, v.typeName() }),
    };
}

fn needStr(ip: *Interp, v: Value, span: Span, who: []const u8, what: []const u8) Error![]const u8 {
    if (v != .str) return ip.raise(span, "{s}: {s} must be a string, got {s}", .{ who, what, v.typeName() });
    return v.str;
}

// ---------------------------------------------------------------- durations

fn unitSeconds(unit: []const u8) ?f64 {
    const table = [_]struct { name: []const u8, seconds: f64 }{
        .{ .name = "ns", .seconds = 1e-9 },
        .{ .name = "us", .seconds = 1e-6 },
        .{ .name = "ms", .seconds = 1e-3 },
        .{ .name = "s", .seconds = 1 },
        .{ .name = "m", .seconds = 60 },
        .{ .name = "h", .seconds = 3600 },
        .{ .name = "d", .seconds = 86400 },
        .{ .name = "w", .seconds = 604800 },
    };
    for (table) |t| if (std.mem.eql(u8, t.name, unit)) return t.seconds;
    return null;
}

/// "1h30m", "90s", "1.5h", "250ms" and the like, in seconds; null when the
/// text is not a duration.
pub fn parseDuration(text: []const u8) ?f64 {
    var i: usize = 0;
    var total: f64 = 0;
    var any = false;
    while (true) {
        while (i < text.len and (text[i] == ' ' or text[i] == '\t')) i += 1;
        if (i == text.len) break;
        const start = i;
        while (i < text.len and (std.ascii.isDigit(text[i]) or text[i] == '.')) i += 1;
        if (i == start) return null;
        const number = std.fmt.parseFloat(f64, text[start..i]) catch return null;
        const unit_start = i;
        while (i < text.len and std.ascii.isAlphabetic(text[i])) i += 1;
        const seconds = unitSeconds(text[unit_start..i]) orelse return null;
        total += number * seconds;
        any = true;
    }
    return if (any) total else null;
}

/// `time.duration(text)`: seconds, as a float.
pub fn duration(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const text = try needStr(ip, args[0], span, "time.duration", "the text");
    const seconds = parseDuration(text) orelse
        return ip.raise(span, "time.duration: `{s}` is not a duration; write numbers with units (ns, us, ms, s, m, h, d, w), as in 1h30m, 90s or 1.5h", .{text});
    return .{ .float = seconds };
}

fn unixNow() f64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.REALTIME, &ts);
    return @as(f64, @floatFromInt(ts.sec)) + @as(f64, @floatFromInt(ts.nsec)) / 1e9;
}

/// `time.since(t)`: seconds from a datetime or from seconds since 1970 to now.
pub fn since(ip: *Interp, args: []const Value, span: Span) Error!Value {
    switch (args[0]) {
        .int => |i| return .{ .float = unixNow() - @as(f64, @floatFromInt(i)) },
        .float => |f| return .{ .float = unixNow() - f },
        .datetime => |d| {
            const tz = lib.tzOf(ip);
            const diff = datetime.difference(datetime.now(tz), d.*, tz) orelse
                return ip.raise(span, "time.since: {s} has no date, so it cannot be compared with now", .{d.text()});
            return .{ .float = diff };
        },
        else => return ip.raise(span, "time.since: expected a datetime or seconds since 1970, got {s}", .{args[0].typeName()}),
    }
}

// ------------------------------------------------- moments from text, Windows times

/// Seconds from 1601-01-01 (where a Windows FILETIME starts) to 1970-01-01.
const filetime_epoch: i64 = 11644473600;
const filetime_ticks: i64 = 10_000_000;

fn needWhole(ip: *Interp, v: Value, span: Span, who: []const u8, what: []const u8) Error!i64 {
    if (v != .int) return ip.raise(span, "{s}: {s} must be a whole number, got {s}", .{ who, what, v.typeName() });
    return v.int;
}

fn outsideYears(ip: *Interp, span: Span, who: []const u8) Error {
    return ip.raise(span, "{s}: the time is outside the years 0 to 9999", .{who});
}

/// Midnight (local time) of the day `d` falls on.
fn midnightOf(d: datetime.DateTime) datetime.DateTime {
    return .{ .kind = .local, .year = d.year, .month = d.month, .day = d.day };
}

/// `time.when(text)`: a moment from the way people write one.
pub fn when(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const raw = try needStr(ip, args[0], span, "time.when", "the text");
    const s = std.mem.trim(u8, raw, " \t");
    const tz = lib.tzOf(ip);
    const now_d = datetime.now(tz);
    const give = struct {
        fn it(d: datetime.DateTime) Value {
            return .{ .datetime = datetime.create(d) };
        }
    }.it;
    if (std.mem.eql(u8, s, "now")) return give(now_d);
    if (std.mem.eql(u8, s, "today")) return give(midnightOf(now_d));
    if (std.mem.eql(u8, s, "yesterday") or std.mem.eql(u8, s, "tomorrow")) {
        var day = midnightOf(now_d);
        day.kind = .date;
        const moved = datetime.move(day, if (s[0] == 'y') -86400 else 86400) catch return outsideYears(ip, span, "time.when");
        return give(midnightOf(moved));
    }
    if (s.len > 1 and s[0] == '@') {
        const secs = std.fmt.parseInt(i64, s[1..], 10) catch
            return ip.raise(span, "time.when: `{s}` is not seconds since 1970; write @ and a whole number", .{s});
        return give(datetime.fromUnix(secs, 0, tz) orelse return outsideYears(ip, span, "time.when"));
    }
    var offset_text: ?[]const u8 = null;
    var sign: f64 = 1;
    if (s.len > 1 and (s[0] == '-' or s[0] == '+')) {
        offset_text = s[1..];
        if (s[0] == '-') sign = -1;
    } else if (std.mem.endsWith(u8, s, " ago")) {
        offset_text = s[0 .. s.len - 4];
        sign = -1;
    }
    if (offset_text) |t| {
        const secs = parseDuration(t) orelse
            return ip.raise(span, "time.when: `{s}` is not an offset; write a number and a unit (ns, us, ms, s, m, h, d, w), as in -2h, +1d or 90m ago", .{s});
        return give(datetime.move(now_d, sign * secs) catch return outsideYears(ip, span, "time.when"));
    }
    const parsed = datetime.parse(s) orelse
        return ip.raise(span, "time.when: not a time: \"{s}\"; write a date and time (2026-12-14 10:30), a date, a time of today (10:30), now, today, yesterday, tomorrow, an offset (-2h, 90m ago) or @SECONDS", .{s});
    return switch (parsed.kind) {
        .clock => give(.{ .kind = .local, .year = now_d.year, .month = now_d.month, .day = now_d.day, .hour = parsed.hour, .minute = parsed.minute, .second = parsed.second, .nanosecond = parsed.nanosecond }),
        .date => give(midnightOf(parsed)),
        else => give(parsed),
    };
}

/// `time.fromFiletime(ticks)`: the moment of a Windows FILETIME (100-nanosecond ticks since 1601-01-01 UTC).
pub fn fromFiletime(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const ticks = try needWhole(ip, args[0], span, "time.fromFiletime", "the ticks");
    const secs = @divFloor(ticks, filetime_ticks) - filetime_epoch;
    const nanos: u32 = @intCast(@mod(ticks, filetime_ticks) * 100);
    const d = datetime.fromUnix(secs, nanos, lib.tzOf(ip)) orelse return outsideYears(ip, span, "time.fromFiletime");
    return .{ .datetime = datetime.create(d) };
}

/// `time.toFiletime(t)`: Windows FILETIME ticks for a datetime or seconds since 1970.
pub fn toFiletime(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const d = try lib.momentOfNamed(ip, args[0], span, "time.toFiletime: ");
    const secs = d.unix(lib.tzOf(ip)) orelse return ip.raise(span, "time.toFiletime: {s} has no date, so it is not a moment", .{d.text()});
    const whole = std.math.mul(i64, secs + filetime_epoch, filetime_ticks) catch return outsideYears(ip, span, "time.toFiletime");
    return .{ .int = std.math.add(i64, whole, @divTrunc(@as(i64, d.nanosecond), 100)) catch return outsideYears(ip, span, "time.toFiletime") };
}

fn daysIn(year: u16, month: u8) u8 {
    const leap = (year % 4 == 0 and year % 100 != 0) or year % 400 == 0;
    return switch (month) {
        2 => if (leap) 29 else 28,
        4, 6, 9, 11 => 30,
        else => 31,
    };
}

/// `time.fromDos(n)`: the date and time of a packed MS-DOS (FAT, zip) timestamp: the date in the high 16 bits,
/// the time in the low 16. No zone: the value is local time.
pub fn fromDos(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const n = try needWhole(ip, args[0], span, "time.fromDos", "the timestamp");
    if (n < 0 or n > 0xFFFFFFFF) return ip.raise(span, "time.fromDos: the timestamp is 32 bits (the date in the high 16, the time in the low 16), got {d}", .{n});
    const date: u32 = @intCast(n >> 16);
    const clock: u32 = @intCast(n & 0xFFFF);
    const year: u16 = @intCast(1980 + (date >> 9));
    const month: u8 = @intCast((date >> 5) & 15);
    const day: u8 = @intCast(date & 31);
    const hour: u8 = @intCast(clock >> 11);
    const minute: u8 = @intCast((clock >> 5) & 63);
    const second: u8 = @intCast((clock & 31) * 2);
    if (month < 1 or month > 12 or day < 1 or day > daysIn(year, month) or hour > 23 or minute > 59 or second > 59)
        return ip.raise(span, "time.fromDos: {d} is not a valid DOS date and time", .{n});
    return .{ .datetime = datetime.create(.{ .kind = .local, .year = year, .month = month, .day = day, .hour = hour, .minute = minute, .second = second }) };
}

/// `time.toDos(t)`: the packed MS-DOS timestamp of a datetime: its date and time as written, seconds rounded down to even.
pub fn toDos(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const d = try lib.momentOfNamed(ip, args[0], span, "time.toDos: ");
    if (!d.hasDate()) return ip.raise(span, "time.toDos: {s} has no date", .{d.text()});
    if (d.year < 1980 or d.year > 2107) return ip.raise(span, "time.toDos: DOS times cover the years 1980 to 2107, not {d}", .{d.year});
    const date: i64 = (@as(i64, d.year) - 1980) << 9 | @as(i64, d.month) << 5 | d.day;
    const clock: i64 = @as(i64, d.hour) << 11 | @as(i64, d.minute) << 5 | d.second / 2;
    return .{ .int = date << 16 | clock };
}

// ------------------------------------------------------------------ waiting

/// `retry(times, fn, {delay: 0, backoff: 1})`: call `fn` until it
/// returns without an error, at most `times` times; the last error is raised.
pub fn retry(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .int or args[0].int < 1) return ip.raise(span, "flow.retry: the number of tries must be a whole number of at least 1, got {s}", .{value.toDisplayString(args[0])});
    const f = try needFn(ip, args[1], span, "retry", "the second argument");
    var wait: f64 = 0;
    var backoff: f64 = 1;
    if (args.len > 2) {
        if (args[2] != .map) return ip.raise(span, "flow.retry: the options must be a map, got {s}", .{args[2].typeName()});
        var it = args[2].map.m.iterator();
        while (it.next()) |e| {
            const key = e.key_ptr.*;
            if (std.mem.eql(u8, key, "delay")) {
                wait = try needNumber(ip, e.value_ptr.*, span, "retry", "`delay`");
                if (wait < 0) return ip.raise(span, "flow.retry: `delay` cannot be negative", .{});
            } else if (std.mem.eql(u8, key, "backoff")) {
                backoff = try needNumber(ip, e.value_ptr.*, span, "retry", "`backoff`");
                if (backoff <= 0) return ip.raise(span, "flow.retry: `backoff` must be more than 0", .{});
            } else {
                return ip.raise(span, "flow.retry: unknown option `{s}`; the options are delay and backoff", .{key});
            }
        }
    }
    var left = args[0].int;
    while (left > 1) : (left -= 1) {
        return ip.callValue(f, &.{}, span) catch |e| {
            // `exit`, Ctrl-C and a time limit that ran out are not tried again.
            if (e != error.Raise or deadline.anyExpired()) return e;
            builtins.sleepFor(wait);
            wait *= backoff;
            continue;
        };
    }
    return ip.callValue(f, &.{}, span);
}

/// `waitFor(fn, seconds, interval = 0.5)`: true as soon as `fn` returns
/// true, false when the time is up.
pub fn waitFor(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const f = try needFn(ip, args[0], span, "waitFor", "the first argument");
    const seconds = try needNumber(ip, args[1], span, "waitFor", "the seconds");
    const interval = if (args.len > 2) try needNumber(ip, args[2], span, "waitFor", "the interval") else 0.5;
    if (seconds < 0 or std.math.isNan(seconds)) return ip.raise(span, "flow.waitFor: the seconds cannot be negative", .{});
    if (interval <= 0 or std.math.isNan(interval)) return ip.raise(span, "flow.waitFor: the interval must be more than 0", .{});
    const end = deadline.now() + seconds;
    while (true) {
        const got = try ip.callValue(f, &.{}, span);
        if (got != .bool_) return ip.raise(span, "flow.waitFor: the function must return true or false, got {s}", .{got.typeName()});
        if (got.bool_) return .{ .bool_ = true };
        const left = end - deadline.now();
        if (left <= 0) return .{ .bool_ = false };
        builtins.sleepFor(@min(interval, left));
    }
}

/// `timeout(seconds, fn)`: run `fn`; raise an error when it takes longer.
pub fn timeout(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const seconds = try needNumber(ip, args[0], span, "timeout", "the seconds");
    if (!(seconds > 0) or std.math.isInf(seconds) or seconds > 31_536_000) return ip.raise(span, "flow.timeout: the seconds must be more than 0 and at most a year", .{});
    const f = try needFn(ip, args[1], span, "timeout", "the second argument");
    const id = deadline.push(seconds) orelse return ip.raise(span, "flow.timeout: limits are nested more than 8 deep", .{});
    const result = ip.callValue(f, &.{}, span) catch |e| {
        deadline.service();
        const ran_out = deadline.pop(id);
        // Whatever the function died of, the limit is the reason.
        if (e == error.Raise and ran_out) return ip.raise(span, "timed out after {d} seconds", .{seconds});
        return e;
    };
    // A function that swallowed the error of its own statement still timed out.
    deadline.service();
    if (deadline.pop(id)) return ip.raise(span, "timed out after {d} seconds", .{seconds});
    return result;
}

// ------------------------------------------------------------------- hashes

const Sha256 = std.crypto.hash.sha2.Sha256;

fn hex(digest: [32]u8) Value {
    const text = std.fmt.bytesToHex(digest, .lower);
    return .{ .str = mem.dupe(&text) };
}

/// `hash.sha256(text)`: the SHA-256 of a string, as 64 lowercase hex digits.
pub fn sha256(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const text = try needStr(ip, args[0], span, "hash.sha256", "the text");
    var digest: [32]u8 = undefined;
    Sha256.hash(text, &digest, .{});
    return hex(digest);
}

/// `hash.sha256File(path)`: the same for the contents of a file.
pub fn sha256File(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], span, "hash.sha256File", "the path");
    const fd = sys.open(mem.gpa, path, .{ .CLOEXEC = true }, 0) catch
        return ip.raiseFile(span, path, "hash.sha256File: cannot read {s}: {s}", .{ path, sys.errnoText() });
    defer sys.close(fd);
    var h = Sha256.init(.{});
    const buf = mem.gpa.alloc(u8, 65536) catch @panic("out of memory");
    defer mem.gpa.free(buf);
    while (true) {
        const n = sys.read(fd, buf) catch return ip.raiseFile(span, path, "hash.sha256File: cannot read {s}: {s}", .{ path, sys.errnoText() });
        if (n == 0) break;
        h.update(buf[0..n]);
    }
    var digest: [32]u8 = undefined;
    h.final(&digest);
    return hex(digest);
}

test "durations" {
    try std.testing.expectEqual(@as(?f64, 5400), parseDuration("1h30m"));
    try std.testing.expectEqual(@as(?f64, 90), parseDuration("90s"));
    try std.testing.expectEqual(@as(?f64, 5400), parseDuration("1.5h"));
    try std.testing.expectEqual(@as(?f64, 0.25), parseDuration("250ms"));
    try std.testing.expectEqual(@as(?f64, 93600), parseDuration("1d 2h"));
    try std.testing.expectEqual(@as(?f64, null), parseDuration("90"));
    try std.testing.expectEqual(@as(?f64, null), parseDuration("soon"));
    try std.testing.expectEqual(@as(?f64, null), parseDuration(""));
}

test "sha256 of abc" {
    var digest: [32]u8 = undefined;
    Sha256.hash("abc", &digest, .{});
    const text = std.fmt.bytesToHex(digest, .lower);
    try std.testing.expectEqualStrings("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", &text);
}
