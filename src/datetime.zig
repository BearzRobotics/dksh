// SPDX-License-Identifier: GPL-2.0-or-later
//! The `datetime` value (docs/decisions/0002-date-time.md): the four TOML forms.

const std = @import("std");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const time = @import("time.zig");

pub const Kind = enum {
    /// Date, time and an offset from UTC.
    zoned,
    /// Date and time in the local zone.
    local,
    date,
    clock,
};

pub const DateTime = struct {
    kind: Kind,
    year: u16 = 1970,
    month: u8 = 1,
    day: u8 = 1,
    hour: u8 = 0,
    minute: u8 = 0,
    second: u8 = 0,
    nanosecond: u32 = 0,
    /// Minutes east of UTC; only for `zoned`.
    offset: i16 = 0,

    pub fn hasDate(d: DateTime) bool {
        return d.kind != .clock;
    }

    pub fn hasTime(d: DateTime) bool {
        return d.kind != .date;
    }

    /// Seconds since 1970 of the fields read as UTC.
    pub fn wallSeconds(d: DateTime) i64 {
        const days = daysFromCivil(d.year, d.month, d.day);
        return days * 86400 + @as(i64, d.hour) * 3600 + @as(i64, d.minute) * 60 + d.second;
    }

    /// Seconds since 1970 of the moment; null for a time of day without a date.
    pub fn unix(d: DateTime, tz: ?[]const u8) ?i64 {
        return switch (d.kind) {
            .zoned => d.wallSeconds() - @as(i64, d.offset) * 60,
            .local, .date => blk: {
                const wall = d.wallSeconds();
                const first = wall - time.localCivil(wall, tz).offset;
                break :blk wall - time.localCivil(first, tz).offset;
            },
            .clock => null,
        };
    }

    pub fn weekday(d: DateTime) []const u8 {
        const names = [_][]const u8{ "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" };
        const days = daysFromCivil(d.year, d.month, d.day);
        return names[@intCast(@mod(days + 4, 7))]; // 1970-01-01 was a Thursday
    }

    /// RFC 3339 text, as TOML writes it.
    pub fn format(d: DateTime, out: *std.ArrayList(u8)) void {
        if (d.hasDate()) out.print(mem.gpa, "{d:0>4}-{d:0>2}-{d:0>2}", .{ d.year, d.month, d.day }) catch {};
        if (d.hasDate() and d.hasTime()) out.append(mem.gpa, 'T') catch {};
        if (d.hasTime()) {
            out.print(mem.gpa, "{d:0>2}:{d:0>2}:{d:0>2}", .{ d.hour, d.minute, d.second }) catch {};
            if (d.nanosecond != 0) {
                var digits: [9]u8 = undefined;
                var n = d.nanosecond;
                var i: usize = 9;
                while (i > 0) {
                    i -= 1;
                    digits[i] = '0' + @as(u8, @intCast(n % 10));
                    n /= 10;
                }
                var len: usize = 9;
                while (digits[len - 1] == '0') len -= 1;
                out.print(mem.gpa, ".{s}", .{digits[0..len]}) catch {};
            }
        }
        if (d.kind == .zoned) {
            if (d.offset == 0) {
                out.append(mem.gpa, 'Z') catch {};
            } else {
                const a: u16 = @abs(d.offset);
                out.print(mem.gpa, "{c}{d:0>2}:{d:0>2}", .{ @as(u8, if (d.offset < 0) '-' else '+'), a / 60, a % 60 }) catch {};
            }
        }
    }

    pub fn text(d: DateTime) []const u8 {
        var out: std.ArrayList(u8) = .empty;
        d.format(&out);
        return out.items;
    }
};

pub fn create(d: DateTime) *const DateTime {
    const p = mem.gpa.create(DateTime) catch @panic("out of memory");
    p.* = d;
    return p;
}

fn daysFromCivil(year: u16, month: u8, day: u8) i64 {
    const m: i64 = month;
    const y: i64 = if (m <= 2) @as(i64, year) - 1 else year;
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const doy = @divFloor(153 * (m + (if (m > 2) @as(i64, -3) else 9)) + 2, 5) + day - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}

/// The fields of `wall` seconds (read as UTC), in the given form. Null when
/// the year would not fit.
fn fromWall(wall: i64, kind: Kind, offset: i16, nanosecond: u32) ?DateTime {
    // 0000-01-01 to 9999-12-31, checked first so the arithmetic cannot overflow.
    if (wall < -62167219200 or wall > 253402300799) return null;
    const c = time.civilFromTimestamp(wall, 0, "");
    return .{
        .kind = kind,
        .year = @intCast(c.year),
        .month = c.month,
        .day = c.day,
        .hour = c.hour,
        .minute = c.min,
        .second = c.sec,
        .nanosecond = nanosecond,
        .offset = offset,
    };
}

/// The moment `ts` (Unix seconds) as a zoned value in UTC.
pub fn fromUtc(ts: i64, nanosecond: u32) ?DateTime {
    return fromWall(ts, .zoned, 0, nanosecond);
}

/// The moment `ts` in the local zone.
pub fn fromUnix(ts: i64, nanosecond: u32, tz: ?[]const u8) ?DateTime {
    if (ts < -62167219200 or ts > 253402300799) return null;
    const offset: i16 = @intCast(@divTrunc(time.localCivil(ts, tz).offset, 60));
    return fromWall(ts + @as(i64, offset) * 60, .zoned, offset, nanosecond);
}

pub fn now(tz: ?[]const u8) DateTime {
    var ts: @import("os.zig").linux.timespec = undefined;
    _ = @import("os.zig").linux.clock_gettime(.REALTIME, &ts);
    return fromUnix(ts.sec, @intCast(ts.nsec), tz) orelse .{ .kind = .zoned };
}

fn daysInMonth(year: u16, month: u8) u8 {
    return switch (month) {
        1, 3, 5, 7, 8, 10, 12 => 31,
        4, 6, 9, 11 => 30,
        else => if ((year % 4 == 0 and year % 100 != 0) or year % 400 == 0) 29 else 28,
    };
}

fn digitsAt(s: []const u8, at: usize, n: usize) ?u32 {
    if (at + n > s.len) return null;
    var v: u32 = 0;
    for (s[at..][0..n]) |c| {
        if (!std.ascii.isDigit(c)) return null;
        v = v * 10 + (c - '0');
    }
    return v;
}

/// Parse any of the four forms; `T` or a space separates date and time.
pub fn parse(s: []const u8) ?DateTime {
    var d: DateTime = .{ .kind = .clock };
    var i: usize = 0;
    const has_date = s.len >= 10 and s[4] == '-' and s[7] == '-';
    if (has_date) {
        d.year = @intCast(digitsAt(s, 0, 4) orelse return null);
        d.month = @intCast(digitsAt(s, 5, 2) orelse return null);
        d.day = @intCast(digitsAt(s, 8, 2) orelse return null);
        if (d.month < 1 or d.month > 12 or d.day < 1 or d.day > daysInMonth(d.year, d.month)) return null;
        d.kind = .date;
        i = 10;
        if (i == s.len) return d;
        if (s[i] != 'T' and s[i] != 't' and s[i] != ' ') return null;
        i += 1;
        d.kind = .local;
    }
    d.hour = @intCast(digitsAt(s, i, 2) orelse return null);
    if (i + 2 >= s.len or s[i + 2] != ':') return null;
    d.minute = @intCast(digitsAt(s, i + 3, 2) orelse return null);
    i += 5;
    if (i < s.len and s[i] == ':') {
        d.second = @intCast(digitsAt(s, i + 1, 2) orelse return null);
        i += 3;
        if (i < s.len and s[i] == '.') {
            i += 1;
            var scale: u32 = 100_000_000;
            const first = i;
            while (i < s.len and std.ascii.isDigit(s[i])) : (i += 1) {
                d.nanosecond += (s[i] - '0') * scale;
                scale /= 10;
            }
            if (i == first) return null;
        }
    }
    if (d.hour > 23 or d.minute > 59 or d.second > 60) return null;
    if (i == s.len) return d;
    if (!has_date) return null;
    d.kind = .zoned;
    if ((s[i] == 'Z' or s[i] == 'z') and i + 1 == s.len) return d;
    if ((s[i] != '+' and s[i] != '-') or i + 6 != s.len or s[i + 3] != ':') return null;
    const h = digitsAt(s, i + 1, 2) orelse return null;
    const m = digitsAt(s, i + 4, 2) orelse return null;
    if (h > 23 or m > 59) return null;
    const total: i16 = @intCast(h * 60 + m);
    d.offset = if (s[i] == '-') -total else total;
    return d;
}

/// Which of two values comes first; null when they cannot be compared.
pub fn order(a: DateTime, b: DateTime, tz: ?[]const u8) ?std.math.Order {
    if ((a.kind == .clock) != (b.kind == .clock)) return null;
    const x = if (a.kind == .clock) a.wallSeconds() else a.unix(tz).?;
    const y = if (b.kind == .clock) b.wallSeconds() else b.unix(tz).?;
    if (x != y) return std.math.order(x, y);
    return std.math.order(a.nanosecond, b.nanosecond);
}

pub fn equal(a: DateTime, b: DateTime) bool {
    if (a.kind != b.kind) return false;
    if (a.nanosecond != b.nanosecond) return false;
    if (a.kind == .zoned) return a.unix(null).? == b.unix(null).?;
    return a.wallSeconds() == b.wallSeconds();
}

/// Seconds from `b` to `a`; null when they cannot be compared.
pub fn difference(a: DateTime, b: DateTime, tz: ?[]const u8) ?f64 {
    if ((a.kind == .clock) != (b.kind == .clock)) return null;
    // Two values without offsets are compared on the calendar, with no zone.
    const calendar = a.kind != .zoned and b.kind != .zoned;
    const x = if (calendar) a.wallSeconds() else a.unix(tz).?;
    const y = if (calendar) b.wallSeconds() else b.unix(tz).?;
    return @as(f64, @floatFromInt(x - y)) +
        (@as(f64, @floatFromInt(a.nanosecond)) - @as(f64, @floatFromInt(b.nanosecond))) / 1e9;
}

pub const MoveError = error{ NoDate, NotWholeDays, OutOfRange };

/// `d` moved by `seconds`, keeping its form and offset.
pub fn move(d: DateTime, seconds: f64) MoveError!DateTime {
    if (d.kind == .clock) return error.NoDate;
    if (!std.math.isFinite(seconds) or @abs(seconds) > 1e12) return error.OutOfRange;
    if (d.kind == .date and @mod(seconds, 86400) != 0) return error.NotWholeDays;
    var whole: i64 = @intFromFloat(@floor(seconds));
    var nanos: i64 = @as(i64, d.nanosecond) + @as(i64, @intFromFloat(@round((seconds - @floor(seconds)) * 1e9)));
    if (nanos >= 1_000_000_000) {
        nanos -= 1_000_000_000;
        whole += 1;
    }
    return fromWall(d.wallSeconds() + whole, d.kind, d.offset, @intCast(nanos)) orelse error.OutOfRange;
}

/// strftime of a value; a missing date or time reads as 1970-01-01 or 00:00.
pub fn strftime(fmt: []const u8, d: DateTime, tz: ?[]const u8) []const u8 {
    const wall = d.wallSeconds();
    const ts = d.unix(tz) orelse wall;
    var c = time.civilFromTimestamp(wall, 0, "");
    if (d.kind == .zoned) {
        c.offset = @as(i32, d.offset) * 60;
        const here = time.localCivil(ts, tz);
        if (here.offset == c.offset) {
            c.abbr = here.abbr;
        } else {
            const a: u16 = @abs(d.offset);
            c.abbr = mem.print("{c}{d:0>2}:{d:0>2}", .{ @as(u8, if (d.offset < 0) '-' else '+'), a / 60, a % 60 });
        }
    } else {
        const here = time.localCivil(ts, tz);
        c.offset = here.offset;
        c.abbr = here.abbr;
    }
    return time.strftime(fmt, c, ts);
}

test "parse and format the four forms" {
    for ([_][]const u8{ "2026-12-07T09:30:00-07:00", "2026-12-07T09:30:00", "2026-12-07", "09:30:00", "2026-01-02T03:04:05.25Z" }) |s| {
        const d = parse(s) orelse return error.TestUnexpectedResult;
        try std.testing.expectEqualStrings(s, d.text());
    }
    for ([_][]const u8{ "", "2026-13-01", "2026-02-30", "25:00", "2026-12-07T", "09:30:00Z", "2026-12-07x" }) |s| {
        try std.testing.expect(parse(s) == null);
    }
}

test "moments, equality and arithmetic" {
    const a = parse("2026-12-07T09:00:00-07:00").?;
    const b = parse("2026-12-07T16:00:00Z").?;
    try std.testing.expect(equal(a, b));
    try std.testing.expectEqualStrings("2026-12-08T09:00:00-07:00", (try move(a, 86400)).text());
    try std.testing.expectError(error.NotWholeDays, move(parse("2026-12-07").?, 3600));
    try std.testing.expectError(error.NoDate, move(parse("10:00").?, 1));
    try std.testing.expectEqual(@as(?f64, 86400), difference(parse("2026-03-01").?, parse("2026-02-28").?, null));
    try std.testing.expectEqualStrings("Monday", a.weekday());
}
