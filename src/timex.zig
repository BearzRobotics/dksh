// SPDX-License-Identifier: GPL-2.0-or-later
//! More of `time`: `time.monotonic`, `time.add`, `time.truncate`, `time.parse(text, format)` and the optional
//! zone of `time.at` and `time.format`.

const std = @import("std");
const linux = @import("os.zig").linux;
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const value = @import("value.zig");
const datetime = @import("datetime.zig");
const lib = @import("lib.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;
const DateTime = datetime.DateTime;
const time = @import("time.zig");

fn needStr(ip: *Interp, v: Value, span: Span, who: []const u8, what: []const u8) Error![]const u8 {
    if (v != .str) return ip.raise(span, "{s}: {s} must be a string, got {s}", .{ who, what, v.typeName() });
    return v.str;
}

fn daysIn(year: u16, month: u8) u8 {
    const leap = (year % 4 == 0 and year % 100 != 0) or year % 400 == 0;
    return switch (month) {
        2 => if (leap) 29 else 28,
        4, 6, 9, 11 => 30,
        else => 31,
    };
}

fn outside(ip: *Interp, span: Span, who: []const u8) Error {
    return ip.raise(span, "{s}: the result is outside the years 0 to 9999", .{who});
}

/// `time.monotonic()`: seconds from a clock that never steps back, from an unspecified start.
pub fn monotonic(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = ip;
    _ = args;
    _ = span;
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return .{ .float = @as(f64, @floatFromInt(ts.sec)) + @as(f64, @floatFromInt(ts.nsec)) / 1e9 };
}

fn give(d: DateTime) Value {
    return .{ .datetime = datetime.create(d) };
}

// --------------------------------------------------------------- zones

/// The moment `v` seen in the zone named like a `TZ` value ("UTC", "America/Chicago", "EST5EDT").
fn inZone(ip: *Interp, v: Value, zone: []const u8, span: Span, who: []const u8) Error!DateTime {
    const here = lib.tzOf(ip);
    var buf: [64]u8 = undefined;
    const prefix = std.fmt.bufPrint(&buf, "{s}: ", .{who}) catch who;
    const m = try lib.momentOfNamed(ip, v, span, prefix);
    const ts = m.unix(here) orelse return ip.raise(span, "{s}: {s} has no date, so it is not a moment", .{ who, m.text() });
    if (!time.zoneKnown(zone)) return ip.raise(span, "{s}: no time zone \"{s}\"; write a name from the zone database (America/Chicago), UTC or a POSIX rule (EST5EDT)", .{ who, zone });
    const saved = time.useZone(zone);
    defer time.restoreZone(saved);
    return datetime.fromUnix(ts, m.nanosecond, zone) orelse outside(ip, span, who);
}

/// The zone argument of `time.add` and `time.truncate`; null when none was given.
fn zoneArg(ip: *Interp, args: []const Value, span: Span, comptime who: []const u8) Error!?[]const u8 {
    if (args.len < 3 or args[2] == .null_) return null;
    return try needStr(ip, args[2], span, who, "the zone");
}

/// The moment a clock in `zone` shows `wall`. A time that comes twice (clocks set back) keeps the offset
/// `preferred` when that is one of the two, else it is the first; a time that is skipped (clocks set forward)
/// lands as far after the jump.
fn atWall(wall: i64, nanosecond: u32, preferred: ?i64, zone: []const u8) ?DateTime {
    const saved = time.useZone(zone);
    defer time.restoreZone(saved);
    const before: i64 = time.localCivil(wall - 86400, zone).offset;
    const after: i64 = time.localCivil(wall + 86400, zone).offset;
    var ts = wall - before;
    for ([_]?i64{ preferred, before, after }) |candidate| {
        const offset = candidate orelse continue;
        if (time.localCivil(wall - offset, zone).offset == offset) {
            ts = wall - offset;
            break;
        }
    }
    return datetime.fromUnix(ts, nanosecond, zone);
}

/// `time.at(seconds, zone = local)`
pub fn at(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args.len < 2) return lib.timeAt(ip, args, span);
    const zone = try needStr(ip, args[1], span, "time.at", "the zone");
    return give(try inZone(ip, args[0], zone, span, "time.at"));
}

/// `time.format(format, when = now, zone = local)`
pub fn format(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args.len < 3) return lib.timeFormat(ip, args, span);
    const fmt = try needStr(ip, args[0], span, "time.format", "the format");
    if (time.unknownCode(fmt)) |code| return ip.raise(span, "time.format: unknown code {s}; the codes are Y y C m d e H I k l M S p P A a B b h j u w U W V G Z z s F T R D c x X n t and %", .{code});
    const zone = try needStr(ip, args[2], span, "time.format", "the zone");
    const d = try inZone(ip, args[1], zone, span, "time.format");
    const saved = time.useZone(zone);
    defer time.restoreZone(saved);
    return .{ .str = datetime.strftime(fmt, d, zone) };
}

// ----------------------------------------------------------- add, truncate

/// `time.add(t, {years, months, days, hours, minutes, seconds}, zone = none)`: calendar arithmetic; with a zone,
/// years, months and days keep the time on that zone's clock. A month that is
/// shorter than the day keeps the last day (Jan 31 plus a month is Feb 28 or 29). The offset stays.
pub fn add(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const who = "time.add";
    var d = try lib.momentOfNamed(ip, args[0], span, "time.add: ");
    if (args[1] != .map) return ip.raise(span, "time.add: the second argument is {{years, months, days, hours, minutes, seconds}}, got {s}", .{args[1].typeName()});
    var months: i64 = 0;
    var seconds: f64 = 0;
    var days: f64 = 0;
    var it = args[1].map.m.iterator();
    while (it.next()) |e| {
        const key = e.key_ptr.*;
        const n: f64 = switch (e.value_ptr.*) {
            .int => |i| @floatFromInt(i),
            .float => |f| f,
            else => return ip.raise(span, "time.add: {s} must be a number, got {s}", .{ key, e.value_ptr.typeName() }),
        };
        const whole = std.math.isFinite(n) and @abs(n) < 1e9;
        if (!whole) return ip.raise(span, "time.add: {s} is out of range", .{key});
        if (std.mem.eql(u8, key, "years") or std.mem.eql(u8, key, "months")) {
            if (n != @floor(n)) return ip.raise(span, "time.add: {s} must be a whole number", .{key});
            months += @as(i64, @intFromFloat(n)) * (if (key[0] == 'y') @as(i64, 12) else 1);
        } else if (std.mem.eql(u8, key, "days")) {
            days += n;
        } else if (std.mem.eql(u8, key, "hours")) {
            seconds += n * 3600;
        } else if (std.mem.eql(u8, key, "minutes")) {
            seconds += n * 60;
        } else if (std.mem.eql(u8, key, "seconds")) {
            seconds += n;
        } else return ip.raise(span, "time.add: no unit \"{s}\"; there are years, months, days, hours, minutes and seconds", .{key});
    }
    if (d.kind == .clock) return ip.raise(span, "{s}: {s} has no date; add to a time of day with time.when first", .{ who, d.text() });
    // A date has no offset, so a zone changes nothing for it.
    const zone = if (d.kind == .date) null else try zoneArg(ip, args, span, "time.add");
    if (zone) |z| d = try inZone(ip, args[0], z, span, who);
    // Without a zone a day is 24 hours. With one, whole days are days of the calendar.
    const calendar_days: i64 = if (zone != null) @intFromFloat(@trunc(days)) else 0;
    seconds += (days - @as(f64, @floatFromInt(calendar_days))) * 86400;
    if (months != 0) {
        const total = @as(i64, d.year) * 12 + (@as(i64, d.month) - 1) + months;
        if (total < 0 or @divFloor(total, 12) > 9999) return outside(ip, span, who);
        d.year = @intCast(@divFloor(total, 12));
        d.month = @intCast(@mod(total, 12) + 1);
        d.day = @min(d.day, daysIn(d.year, d.month));
    }
    if (zone) |z| if (months != 0 or calendar_days != 0) {
        d = atWall(d.wallSeconds() + calendar_days * 86400, d.nanosecond, @as(i64, d.offset) * 60, z) orelse return outside(ip, span, who);
    };
    if (seconds != 0) d = datetime.move(d, seconds) catch |err| switch (err) {
        error.NotWholeDays => return ip.raise(span, "time.add: a date has no time of day; add whole days, or years and months", .{}),
        else => return outside(ip, span, who),
    };
    // Hours and less are time that passes: the offset may have changed on the way.
    if (zone) |z| d = try inZone(ip, .{ .datetime = datetime.create(d) }, z, span, who);
    return give(d);
}

const Unit = enum { second, minute, hour, day, week, month, year };

/// `time.truncate(t, unit)`: the start of the second, minute, hour, day, week (Monday), month or year.
pub fn truncate(ip: *Interp, args: []const Value, span: Span) Error!Value {
    var d = try lib.momentOfNamed(ip, args[0], span, "time.truncate: ");
    const name = try needStr(ip, args[1], span, "time.truncate", "the unit");
    const unit = std.meta.stringToEnum(Unit, name) orelse
        return ip.raise(span, "time.truncate: the units are second, minute, hour, day, week, month and year, not \"{s}\"", .{name});
    if (d.kind == .clock and @intFromEnum(unit) > @intFromEnum(Unit.hour)) return ip.raise(span, "time.truncate: a time of day has no {s}", .{name});
    if (d.kind == .date and @intFromEnum(unit) < @intFromEnum(Unit.day)) return give(d);
    const zone = if (d.kind == .date or d.kind == .clock) null else try zoneArg(ip, args, span, "time.truncate");
    if (zone) |z| d = try inZone(ip, args[0], z, span, "time.truncate");
    d.nanosecond = 0;
    if (@intFromEnum(unit) >= @intFromEnum(Unit.minute)) d.second = 0;
    if (@intFromEnum(unit) >= @intFromEnum(Unit.hour)) d.minute = 0;
    if (@intFromEnum(unit) >= @intFromEnum(Unit.day)) d.hour = 0;
    if (unit == .week) {
        const names = [_][]const u8{ "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday" };
        const back: usize = for (names, 0..) |n, i| {
            if (std.mem.eql(u8, n, d.weekday())) break i;
        } else 0;
        if (back > 0) d = datetime.move(d, -@as(f64, @floatFromInt(back)) * 86400) catch return outside(ip, span, "time.truncate");
    }
    if (unit == .month or unit == .year) d.day = 1;
    if (unit == .year) d.month = 1;
    // The offset that the zone has at the start of the unit. Within an hour that comes twice, keep ours.
    if (zone) |z| {
        const ours: ?i64 = if (@intFromEnum(unit) < @intFromEnum(Unit.day)) @as(i64, d.offset) * 60 else null;
        d = atWall(d.wallSeconds(), d.nanosecond, ours, z) orelse return outside(ip, span, "time.truncate");
    }
    return give(d);
}

// ------------------------------------------------------------------- parse

const month_names = [_][]const u8{ "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december" };
const day_names = [_][]const u8{ "sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday" };

const Fields = struct {
    year: ?i64 = null,
    month: ?i64 = null,
    day: ?i64 = null,
    yday: ?i64 = null,
    hour: ?i64 = null,
    hour12: ?i64 = null,
    pm: ?bool = null,
    minute: ?i64 = null,
    second: ?i64 = null,
    nano: u32 = 0,
    offset: ?i64 = null,
    epoch: ?i64 = null,
};

const Cursor = struct {
    s: []const u8,
    i: usize = 0,

    fn number(c: *Cursor, max_digits: usize, allow_space: bool) ?i64 {
        if (allow_space and c.i < c.s.len and c.s[c.i] == ' ') c.i += 1;
        const start = c.i;
        while (c.i < c.s.len and c.i - start < max_digits and std.ascii.isDigit(c.s[c.i])) c.i += 1;
        if (c.i == start) return null;
        return std.fmt.parseInt(i64, c.s[start..c.i], 10) catch null;
    }

    /// The index of the name (full or the first three letters) the text starts with, ignoring case.
    fn name(c: *Cursor, names: []const []const u8) ?usize {
        for (names, 0..) |full, idx| {
            if (c.i + full.len <= c.s.len and std.ascii.eqlIgnoreCase(c.s[c.i .. c.i + full.len], full)) {
                c.i += full.len;
                return idx;
            }
        }
        for (names, 0..) |full, idx| {
            if (c.i + 3 <= c.s.len and std.ascii.eqlIgnoreCase(c.s[c.i .. c.i + 3], full[0..3])) {
                c.i += 3;
                return idx;
            }
        }
        return null;
    }
};

fn expand(fmt: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < fmt.len) : (i += 1) {
        if (fmt[i] == '%' and i + 1 < fmt.len) {
            const rep: ?[]const u8 = switch (fmt[i + 1]) {
                'T' => "%H:%M:%S",
                'F' => "%Y-%m-%d",
                'R' => "%H:%M",
                'D' => "%m/%d/%y",
                else => null,
            };
            if (rep) |r| {
                out.appendSlice(mem.gpa, r) catch @panic("out of memory");
                i += 1;
                continue;
            }
            out.appendSlice(mem.gpa, fmt[i .. i + 2]) catch @panic("out of memory");
            i += 1;
            continue;
        }
        out.append(mem.gpa, fmt[i]) catch @panic("out of memory");
    }
    return out.items;
}

/// `time.parse(text, format)`: strptime. Conversions: %Y %y %m %d %e %j %H %I %M %S %f %p %b %B %h %a %A %z %s
/// %T %F %R %D %n %t and %%; white space in the format matches any white space (or none).
pub fn parse(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args.len < 2) return lib.timeParse(ip, args, span);
    const text = try needStr(ip, args[0], span, "time.parse", "the text");
    const original = try needStr(ip, args[1], span, "time.parse", "the format");
    const fmt = expand(original);
    var f: Fields = .{};
    var c: Cursor = .{ .s = text };
    var fi: usize = 0;
    const bad = struct {
        fn at(ip2: *Interp, sp: Span, t: []const u8, o: []const u8, pos: usize) Error {
            return ip2.raise(sp, "time.parse: \"{s}\" does not match the format \"{s}\" (at character {d})", .{ t, o, pos + 1 });
        }
    }.at;
    while (fi < fmt.len) {
        const ch = fmt[fi];
        if (std.ascii.isWhitespace(ch)) {
            while (fi < fmt.len and std.ascii.isWhitespace(fmt[fi])) fi += 1;
            while (c.i < text.len and std.ascii.isWhitespace(text[c.i])) c.i += 1;
            continue;
        }
        if (ch != '%') {
            if (c.i >= text.len or text[c.i] != ch) return bad(ip, span, text, original, c.i);
            c.i += 1;
            fi += 1;
            continue;
        }
        fi += 1;
        if (fi >= fmt.len) return ip.raise(span, "time.parse: the format \"{s}\" ends with a lone %", .{original});
        const spec = fmt[fi];
        fi += 1;
        switch (spec) {
            'Y' => f.year = c.number(4, false) orelse return bad(ip, span, text, original, c.i),
            'y' => {
                const y = c.number(2, false) orelse return bad(ip, span, text, original, c.i);
                f.year = if (y < 69) 2000 + y else 1900 + y;
            },
            'm' => f.month = c.number(2, false) orelse return bad(ip, span, text, original, c.i),
            'd', 'e' => f.day = c.number(2, true) orelse return bad(ip, span, text, original, c.i),
            'j' => f.yday = c.number(3, false) orelse return bad(ip, span, text, original, c.i),
            'H' => f.hour = c.number(2, false) orelse return bad(ip, span, text, original, c.i),
            'I' => f.hour12 = c.number(2, false) orelse return bad(ip, span, text, original, c.i),
            'M' => f.minute = c.number(2, false) orelse return bad(ip, span, text, original, c.i),
            'S' => f.second = c.number(2, false) orelse return bad(ip, span, text, original, c.i),
            'f' => {
                const start = c.i;
                var scale: u32 = 100_000_000;
                f.nano = 0;
                while (c.i < text.len and std.ascii.isDigit(text[c.i])) : (c.i += 1) {
                    if (scale > 0) f.nano += (text[c.i] - '0') * scale;
                    scale /= 10;
                }
                if (c.i == start) return bad(ip, span, text, original, c.i);
            },
            'p' => {
                if (c.i + 2 > text.len) return bad(ip, span, text, original, c.i);
                const w = text[c.i .. c.i + 2];
                if (std.ascii.eqlIgnoreCase(w, "am")) f.pm = false else if (std.ascii.eqlIgnoreCase(w, "pm")) f.pm = true else return bad(ip, span, text, original, c.i);
                c.i += 2;
            },
            'b', 'B', 'h' => f.month = @as(i64, @intCast(c.name(&month_names) orelse return bad(ip, span, text, original, c.i))) + 1,
            'a', 'A' => _ = c.name(&day_names) orelse return bad(ip, span, text, original, c.i),
            'z' => {
                if (c.i < text.len and (text[c.i] == 'Z' or text[c.i] == 'z')) {
                    f.offset = 0;
                    c.i += 1;
                } else {
                    if (c.i >= text.len or (text[c.i] != '+' and text[c.i] != '-')) return bad(ip, span, text, original, c.i);
                    const neg = text[c.i] == '-';
                    c.i += 1;
                    const hh = c.number(2, false) orelse return bad(ip, span, text, original, c.i);
                    if (c.i < text.len and text[c.i] == ':') c.i += 1;
                    const mm = c.number(2, false) orelse 0;
                    f.offset = (hh * 60 + mm) * (if (neg) @as(i64, -1) else 1);
                }
            },
            's' => {
                const neg = c.i < text.len and text[c.i] == '-';
                if (neg) c.i += 1;
                const n = c.number(12, false) orelse return bad(ip, span, text, original, c.i);
                f.epoch = if (neg) -n else n;
            },
            'n', 't' => while (c.i < text.len and std.ascii.isWhitespace(text[c.i])) {
                c.i += 1;
            },
            '%' => {
                if (c.i >= text.len or text[c.i] != '%') return bad(ip, span, text, original, c.i);
                c.i += 1;
            },
            else => return ip.raise(span, "time.parse: the format has %{c}, which is not one of Y y m d e j H I M S f p b B h a A z s T F R D n t %", .{spec}),
        }
    }
    if (c.i != text.len) return ip.raise(span, "time.parse: \"{s}\" does not match the format \"{s}\": \"{s}\" is left over", .{ text, original, text[c.i..] });

    if (f.epoch) |e| return give(datetime.fromUnix(e, f.nano, lib.tzOf(ip)) orelse return outside(ip, span, "time.parse"));
    var hour = f.hour;
    if (f.hour12) |h| {
        if (h < 1 or h > 12) return ip.raise(span, "time.parse: the hour {d} is not 1 to 12", .{h});
        const pm = f.pm orelse return ip.raise(span, "time.parse: %I needs %p (AM or PM) in the format", .{});
        hour = @mod(h, 12) + (if (pm) @as(i64, 12) else 0);
    } else if (f.pm != null and f.hour == null) return ip.raise(span, "time.parse: %p needs %I in the format", .{});
    const have_time = hour != null or f.minute != null or f.second != null;
    const year = f.year;
    var month = f.month;
    var day = f.day;
    if (f.yday) |yd| {
        const y = year orelse return ip.raise(span, "time.parse: %j needs a year (%Y) in the format", .{});
        var left = yd;
        var m: i64 = 1;
        while (m <= 12 and left > daysIn(@intCast(y), @intCast(m))) : (m += 1) left -= daysIn(@intCast(y), @intCast(m));
        if (m > 12 or left < 1) return ip.raise(span, "time.parse: day {d} of the year does not exist in {d}", .{ yd, y });
        month = m;
        day = left;
    }
    const have_date = year != null or month != null or day != null;
    if (!have_date and !have_time) return ip.raise(span, "time.parse: the format has no date or time in it", .{});
    var d: DateTime = .{ .kind = .clock };
    if (have_date) {
        if (year == null or month == null or day == null) return ip.raise(span, "time.parse: a date needs the year, the month and the day in the format", .{});
        if (year.? < 0 or year.? > 9999 or month.? < 1 or month.? > 12 or day.? < 1 or day.? > daysIn(@intCast(year.?), @intCast(month.?)))
            return ip.raise(span, "time.parse: {d}-{d}-{d} is not a date", .{ year.?, month.?, day.? });
        d.year = @intCast(year.?);
        d.month = @intCast(month.?);
        d.day = @intCast(day.?);
        d.kind = .date;
    }
    if (have_time) {
        const h = hour orelse 0;
        const mi = f.minute orelse 0;
        const se = f.second orelse 0;
        if (h < 0 or h > 23 or mi < 0 or mi > 59 or se < 0 or se > 59) return ip.raise(span, "time.parse: {d}:{d}:{d} is not a time of day", .{ h, mi, se });
        d.hour = @intCast(h);
        d.minute = @intCast(mi);
        d.second = @intCast(se);
        d.nanosecond = f.nano;
        if (have_date) d.kind = .local else d.kind = .clock;
    }
    if (f.offset) |o| {
        if (!(have_date and have_time)) return ip.raise(span, "time.parse: %z needs a date and a time in the format", .{});
        if (o < -1439 or o > 1439) return ip.raise(span, "time.parse: the offset {d} minutes is out of range", .{o});
        d.kind = .zoned;
        d.offset = @intCast(o);
    }
    return give(d);
}
