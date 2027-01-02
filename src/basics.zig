// SPDX-License-Identifier: GPL-2.0-or-later
//! Small functions every script ends up writing: `slice`, `repeat`, `ord`,
//! `chr`, `math.sum`, and the two that make numbers readable,
//! `time.formatDuration` and `bytes.formatSize`.

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const value = @import("value.zig");
const chars = @import("text.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;

fn needInt(ip: *Interp, v: Value, span: Span, who: []const u8, what: []const u8) Error!i64 {
    if (v != .int) return ip.raise(span, "{s}: {s} must be an int, got {s}", .{ who, what, v.typeName() });
    return v.int;
}

/// `slice(v, start, length = the rest)`: part of a string (counted in
/// characters) or of a list. A negative start counts from the end. What lies
/// outside is left out, not an error.
pub fn slice(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const start_arg = try needInt(ip, args[1], span, "text.slice", "start");
    const length: ?i64 = if (args.len > 2) try needInt(ip, args[2], span, "text.slice", "length") else null;
    if (length != null and length.? < 0) return ip.raise(span, "text.slice: the length must not be negative", .{});
    switch (args[0]) {
        .str => |s| {
            // Offsets of every character start, so negative and long
            // positions cost one walk.
            var starts: std.ArrayList(usize) = .empty;
            defer starts.deinit(mem.gpa);
            var i: usize = 0;
            while (i < s.len) : (i += chars.charLen(s, i)) starts.append(mem.gpa, i) catch @panic("out of memory");
            const n: i64 = @intCast(starts.items.len);
            const lo = std.math.clamp(if (start_arg < 0) n + start_arg else start_arg, 0, n);
            const hi = if (length) |l| @min(n, lo +| l) else n;
            if (lo >= hi) return .{ .str = "" };
            const from = starts.items[@intCast(lo)];
            const to = if (hi == n) s.len else starts.items[@intCast(hi)];
            return .{ .str = mem.dupe(s[from..to]) };
        },
        .array => |a| {
            const n: i64 = @intCast(a.items.items.len);
            const lo = std.math.clamp(if (start_arg < 0) n + start_arg else start_arg, 0, n);
            const hi = if (length) |l| @min(n, lo +| l) else n;
            const out = Value.newArray();
            if (lo < hi) out.items.appendSlice(mem.gpa, a.items.items[@intCast(lo)..@intCast(hi)]) catch @panic("out of memory");
            return .{ .array = out };
        },
        else => return ip.raise(span, "text.slice: needs a string or a list, got {s}", .{args[0].typeName()}),
    }
}

/// `dos2unix(s)`: every CR LF becomes LF, as dos2unix(1) does. A CR that is not followed by LF stays.
pub fn dos2unix(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .str) return ip.raise(span, "text.dos2unix: needs a string, got {s}", .{args[0].typeName()});
    const s = args[0].str;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] == '\r' and i + 1 < s.len and s[i + 1] == '\n') continue;
        out.append(mem.gpa, s[i]) catch @panic("out of memory");
    }
    return .{ .str = out.items };
}

/// `unix2dos(s)`: every LF that is not already part of a CR LF becomes CR LF, as unix2dos(1) does.
pub fn unix2dos(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .str) return ip.raise(span, "text.unix2dos: needs a string, got {s}", .{args[0].typeName()});
    const s = args[0].str;
    var out: std.ArrayList(u8) = .empty;
    for (s, 0..) |c, i| {
        if (c == '\n' and (i == 0 or s[i - 1] != '\r')) out.append(mem.gpa, '\r') catch @panic("out of memory");
        out.append(mem.gpa, c) catch @panic("out of memory");
    }
    return .{ .str = out.items };
}

/// `repeat(s, n)`: the string n times.
pub fn repeat(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .str) return ip.raise(span, "text.repeat: needs a string, got {s}", .{args[0].typeName()});
    const n = try needInt(ip, args[1], span, "text.repeat", "the count");
    if (n < 0) return ip.raise(span, "text.repeat: the count must not be negative", .{});
    const total = std.math.mul(usize, args[0].str.len, @intCast(n)) catch return ip.raise(span, "text.repeat: the result is too large", .{});
    if (total > 1 << 30) return ip.raise(span, "text.repeat: the result is too large", .{});
    const out = mem.gpa.alloc(u8, total) catch @panic("out of memory");
    var at: usize = 0;
    while (at < total) : (at += args[0].str.len) @memcpy(out[at .. at + args[0].str.len], args[0].str);
    return .{ .str = out };
}

/// `ord(s)`: the code point of a one-character string.
pub fn ord(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .str) return ip.raise(span, "text.ord: needs a string, got {s}", .{args[0].typeName()});
    const s = args[0].str;
    if (s.len == 0) return ip.raise(span, "text.ord: the string is empty", .{});
    const n = chars.charLen(s, 0);
    if (n != s.len) return ip.raise(span, "text.ord: needs exactly one character", .{});
    if (n == 1) return .{ .int = s[0] };
    return .{ .int = std.unicode.utf8Decode(s) catch return ip.raise(span, "text.ord: not valid UTF-8", .{}) };
}

/// `chr(n)`: the character with that code point.
pub fn chr(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const n = try needInt(ip, args[0], span, "text.chr", "the code point");
    if (n < 0 or n > 0x10ffff or (n >= 0xd800 and n <= 0xdfff)) return ip.raise(span, "text.chr: {d} is not a character", .{n});
    var buf: [4]u8 = undefined;
    const len = std.unicode.utf8Encode(@intCast(n), &buf) catch return ip.raise(span, "text.chr: {d} is not a character", .{n});
    return .{ .str = mem.dupe(buf[0..len]) };
}

/// `math.sum(list)`: the total; an int while everything is an int.
pub fn sum(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return sumAs("math.sum", ip, args, span);
}

/// `list.sum(list)` is the same, and its errors say so.
pub fn listSum(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return sumAs("list.sum", ip, args, span);
}

fn sumAs(comptime who: []const u8, ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .array) return ip.raise(span, who ++ ": needs a list of numbers, got {s}", .{args[0].typeName()});
    var whole: i64 = 0;
    var real: f64 = 0;
    var is_real = false;
    for (args[0].array.items.items) |v| switch (v) {
        .int => |i| {
            if (is_real) {
                real += @floatFromInt(i);
            } else whole = std.math.add(i64, whole, i) catch return ip.raise(span, who ++ ": integer overflow", .{});
        },
        .float => |f| {
            if (!is_real) real = @floatFromInt(whole);
            is_real = true;
            real += f;
        },
        else => return ip.raise(span, who ++ ": needs numbers, got {s}", .{v.typeName()}),
    };
    return if (is_real) .{ .float = real } else .{ .int = whole };
}

/// `time.formatDuration(seconds)`: "1h 30m 5s". Under a second it is "250ms".
pub fn formatDuration(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const secs: f64 = switch (args[0]) {
        .int => |i| @floatFromInt(i),
        .float => |f| f,
        else => return ip.raise(span, "time.formatDuration: needs a number of seconds, got {s}", .{args[0].typeName()}),
    };
    if (!std.math.isFinite(secs) or secs < 0 or secs > 1e12) return ip.raise(span, "time.formatDuration: the seconds must be 0 or more, and finite", .{});
    if (secs == 0) return .{ .str = "0s" };
    if (secs < 1) {
        const ms: u64 = @intFromFloat(@round(secs * 1000));
        return .{ .str = mem.print("{d}ms", .{ms}) };
    }
    var rest: u64 = @intFromFloat(@round(secs));
    const units = [_]struct { name: u8, size: u64 }{ .{ .name = 'd', .size = 86400 }, .{ .name = 'h', .size = 3600 }, .{ .name = 'm', .size = 60 }, .{ .name = 's', .size = 1 } };
    var out: std.ArrayList(u8) = .empty;
    for (units) |u| {
        const n = rest / u.size;
        rest %= u.size;
        if (n == 0) continue;
        if (out.items.len > 0) out.append(mem.gpa, ' ') catch @panic("out of memory");
        out.appendSlice(mem.gpa, mem.print("{d}{c}", .{ n, u.name })) catch @panic("out of memory");
    }
    if (out.items.len == 0) return .{ .str = "0s" };
    return .{ .str = out.toOwnedSlice(mem.gpa) catch @panic("out of memory") };
}

/// `bytes.formatSize(n, {si: false})`: "1.5 KiB", or "1.5 kB" with `si: true`.
pub fn formatSize(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const n = try needInt(ip, args[0], span, "bytes.formatSize", "the size");
    var si = false;
    if (args.len > 1) {
        if (args[1] != .map) return ip.raise(span, "bytes.formatSize: the options are {{si: true}}", .{});
        var it = args[1].map.m.iterator();
        while (it.next()) |e| if (!std.mem.eql(u8, e.key_ptr.*, "si")) return ip.raise(span, "bytes.formatSize: unknown option {s}; the option is si", .{e.key_ptr.*});
        if (args[1].map.get("si")) |v| if (v != .null_) {
            if (v != .bool_) return ip.raise(span, "bytes.formatSize: si is true or false", .{});
            si = v.bool_;
        };
    }
    const base: f64 = if (si) 1000 else 1024;
    const names = if (si) [_][]const u8{ "B", "kB", "MB", "GB", "TB", "PB", "EB" } else [_][]const u8{ "B", "KiB", "MiB", "GiB", "TiB", "PiB", "EiB" };
    const neg = n < 0;
    var x: f64 = @floatFromInt(if (neg) -%n else n);
    var k: usize = 0;
    while (x >= base and k + 1 < names.len) : (k += 1) x /= base;
    // 1023.96 KiB would print as "1024 KiB": that is the next unit.
    if (k > 0 and k + 1 < names.len and @round(x * 10) / 10 >= base) {
        x /= base;
        k += 1;
    }
    const sign: []const u8 = if (neg) "-" else "";
    if (k == 0) return .{ .str = mem.print("{s}{d} B", .{ sign, @as(i64, @intFromFloat(x)) }) };
    // One decimal, and none when it would be ".0".
    const tenth = @round(x * 10) / 10;
    if (tenth == @floor(tenth)) return .{ .str = mem.print("{s}{d} {s}", .{ sign, @as(i64, @intFromFloat(tenth)), names[k] }) };
    return .{ .str = mem.print("{s}{d:.1} {s}", .{ sign, tenth, names[k] }) };
}

fn numbers(ip: *Interp, who: []const u8, v: Value, span: Span) Error![]f64 {
    if (v != .array) return ip.raise(span, "{s}: needs a list of numbers, got {s}", .{ who, v.typeName() });
    if (v.array.items.items.len == 0) return ip.raise(span, "{s} of nothing", .{who});
    const out = mem.gpa.alloc(f64, v.array.items.items.len) catch @panic("out of memory");
    for (v.array.items.items, out) |x, *o| o.* = switch (x) {
        .int => |i| @floatFromInt(i),
        .float => |f| f,
        else => return ip.raise(span, "{s}: needs numbers, got {s}", .{ who, x.typeName() }),
    };
    return out;
}

/// `math.avg(list)`: the mean, as a float.
pub fn avg(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const xs = try numbers(ip, "math.avg", args[0], span);
    var total: f64 = 0;
    for (xs) |x| total += x;
    return .{ .float = total / @as(f64, @floatFromInt(xs.len)) };
}

/// `math.median(list)`: the middle value; the mean of the two middle ones for an even count.
pub fn median(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const xs = try numbers(ip, "math.median", args[0], span);
    std.mem.sort(f64, xs, {}, std.sort.asc(f64));
    const n = xs.len;
    return .{ .float = if (n % 2 == 1) xs[n / 2] else (xs[n / 2 - 1] + xs[n / 2]) / 2 };
}

/// `math.stddev(list)`: the standard deviation of the whole list (divided by n, not n - 1).
pub fn stddev(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const xs = try numbers(ip, "math.stddev", args[0], span);
    var total: f64 = 0;
    for (xs) |x| total += x;
    const mean = total / @as(f64, @floatFromInt(xs.len));
    var sq: f64 = 0;
    for (xs) |x| sq += (x - mean) * (x - mean);
    return .{ .float = @sqrt(sq / @as(f64, @floatFromInt(xs.len))) };
}
