// SPDX-License-Identifier: GPL-2.0-or-later
//! More of the `bytes` group: conversions between byte strings and numbers.
//! `bytes.get`, `bytes.toInts`, `bytes.fromInts`, `bytes.hex`, `bytes.fromHex`,
//! and `bytes.pack` / `bytes.unpack`, which read and write the fixed layouts
//! that binary files and C structures use.
//!
//! A layout is a string of codes. A leading `<` (the default) or `>` chooses
//! little or big endian. A number before a code repeats it.
//!   b B   signed, unsigned 8 bits       h H   16 bits
//!   i I   32 bits                       q Q   64 bits
//!   f d   32, 64 bit float              x     one zero byte (skipped when reading)
//!   Ns    a string of exactly N bytes   Nz    the same, read up to its first zero byte

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const value = @import("value.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;

fn native(comptime name: []const u8, comptime min: u8, comptime max: u8, comptime f: value.NativeFn) value.Native {
    return .{ .name = "bytes." ++ name, .call = f, .min_args = min, .max_args = max };
}

pub const natives = [_]value.Native{
    native("get", 2, 2, get),
    native("toInts", 1, 3, toInts),
    native("fromInts", 1, 1, fromInts),
    native("hex", 1, 1, hex),
    native("fromHex", 1, 1, fromHex),
    native("pack", 2, 2, pack),
    native("unpack", 2, 3, unpack),
    native("u8", 2, 3, readU8),
    native("u16", 2, 3, readU16),
    native("u32", 2, 3, readU32),
    native("u64", 2, 3, readU64),
};

fn needStr(ip: *Interp, v: Value, span: Span, who: []const u8, what: []const u8) Error![]const u8 {
    if (v != .str) return ip.raise(span, "{s}: {s} must be a string, got {s}", .{ who, what, v.typeName() });
    return v.str;
}

fn needInt(ip: *Interp, v: Value, span: Span, who: []const u8, what: []const u8) Error!i64 {
    if (v != .int) return ip.raise(span, "{s}: {s} must be an int, got {s}", .{ who, what, v.typeName() });
    return v.int;
}

/// `bytes.get(s, i)`: the byte at i, 0 to 255; negative i counts from the end.
fn get(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "bytes.get", "the string");
    var i = try needInt(ip, args[1], span, "bytes.get", "the index");
    if (i < 0) i += @intCast(s.len);
    if (i < 0 or i >= s.len) return ip.raise(span, "bytes.get: index {d} is outside {d} bytes", .{ args[1].int, s.len });
    return .{ .int = s[@intCast(i)] };
}

/// `bytes.toInts(s, start = 0, length = rest)`: the bytes as a list of numbers.
fn toInts(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "bytes.toInts", "the string");
    const start = if (args.len > 1) try needInt(ip, args[1], span, "bytes.toInts", "start") else 0;
    if (start < 0 or start > s.len) return ip.raise(span, "bytes.toInts: start {d} is outside {d} bytes", .{ start, s.len });
    const rest: i64 = @as(i64, @intCast(s.len)) - start;
    const n = if (args.len > 2) try needInt(ip, args[2], span, "bytes.toInts", "length") else rest;
    if (n < 0 or n > rest) return ip.raise(span, "bytes.toInts: length {d} is more than the {d} bytes left", .{ n, rest });
    const a = Value.newArray();
    const from: usize = @intCast(start);
    for (s[from .. from + @as(usize, @intCast(n))]) |c| a.items.append(mem.gpa, .{ .int = c }) catch @panic("out of memory");
    return .{ .array = a };
}

/// `bytes.fromInts(list)`: a string of those bytes.
fn fromInts(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .array) return ip.raise(span, "bytes.fromInts: needs a list of numbers, got {s}", .{args[0].typeName()});
    const items = args[0].array.items.items;
    const out = mem.gpa.alloc(u8, items.len) catch @panic("out of memory");
    for (items, 0..) |v, k| {
        if (v != .int or v.int < 0 or v.int > 255) return ip.raise(span, "bytes.fromInts: item {d} is not a number from 0 to 255", .{k});
        out[k] = @intCast(v.int);
    }
    return .{ .str = out };
}

/// `bytes.hex(s)`: two lowercase hex digits per byte.
fn hex(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "bytes.hex", "the string");
    const out = mem.gpa.alloc(u8, s.len * 2) catch @panic("out of memory");
    const digits = "0123456789abcdef";
    for (s, 0..) |c, k| {
        out[2 * k] = digits[c >> 4];
        out[2 * k + 1] = digits[c & 15];
    }
    return .{ .str = out };
}

/// `bytes.fromHex(text)`: the other way; blanks between bytes are allowed.
fn fromHex(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "bytes.fromHex", "the text");
    var out: std.ArrayList(u8) = .empty;
    var high: ?u8 = null;
    for (s) |c| {
        if (c == ' ' or c == '\n' or c == '\t') {
            if (high != null) return ip.raise(span, "bytes.fromHex: a blank inside a byte", .{});
            continue;
        }
        const d = std.fmt.charToDigit(c, 16) catch return ip.raise(span, "bytes.fromHex: '{c}' is not a hex digit", .{c});
        if (high) |h| {
            out.append(mem.gpa, h << 4 | d) catch @panic("out of memory");
            high = null;
        } else high = d;
    }
    if (high != null) return ip.raise(span, "bytes.fromHex: an odd number of digits", .{});
    return .{ .str = out.toOwnedSlice(mem.gpa) catch @panic("out of memory") };
}

// ------------------------------------------------------------------ layouts

pub const Item = struct { code: u8, count: usize };

pub const Layout = struct {
    big: bool = false,
    items: std.ArrayList(Item) = .empty,
};

pub fn parseLayout(ip: *Interp, who: []const u8, text: []const u8, span: Span) Error!Layout {
    var l: Layout = .{};
    var i: usize = 0;
    if (i < text.len and (text[i] == '<' or text[i] == '>')) {
        l.big = text[i] == '>';
        i += 1;
    }
    while (i < text.len) {
        if (text[i] == ' ') {
            i += 1;
            continue;
        }
        var count: usize = 1;
        var given = false;
        var n: usize = 0;
        while (i < text.len and std.ascii.isDigit(text[i])) : (i += 1) {
            n = n *| 10 +| (text[i] - '0');
            given = true;
        }
        if (given) count = n;
        if (count > 1 << 24) return ip.raise(span, "{s}: the count {d} in the layout is too large", .{ who, count });
        if (i >= text.len) return ip.raise(span, "{s}: the layout ends after a number", .{who});
        const code = text[i];
        i += 1;
        if (std.mem.indexOfScalar(u8, "bBhHiIqQfdxsz", code) == null)
            return ip.raise(span, "{s}: no layout code '{c}'; the codes are b B h H i I q Q f d x s z", .{ who, code });
        l.items.append(mem.gpa, .{ .code = code, .count = count }) catch @panic("out of memory");
    }
    return l;
}

pub fn width(code: u8) usize {
    return switch (code) {
        'b', 'B', 'x' => 1,
        'h', 'H' => 2,
        'i', 'I', 'f' => 4,
        'q', 'Q', 'd' => 8,
        else => 1,
    };
}

fn sizeOf(l: Layout) usize {
    var total: usize = 0;
    for (l.items.items) |it| total += width(it.code) * it.count;
    return total;
}

fn readUnsigned(b: []const u8, w: usize, big: bool) u64 {
    var v: u64 = 0;
    for (0..w) |k| {
        const byte = if (big) b[k] else b[w - 1 - k];
        v = v << 8 | byte;
    }
    return v;
}

fn writeUnsigned(out: []u8, w: usize, big: bool, v: u64) void {
    for (0..w) |k| {
        const byte: u8 = @truncate(v >> @intCast(8 * k));
        if (big) out[w - 1 - k] = byte else out[k] = byte;
    }
}

fn signExtend(v: u64, w: usize) i64 {
    const bits: u6 = @intCast(w * 8 - 1);
    if (w == 8) return @bitCast(v);
    const sign = @as(u64, 1) << bits;
    return if (v & sign != 0) @bitCast(v | ~((sign << 1) - 1)) else @intCast(v);
}

/// `bytes.unpack(layout, s, offset = 0)`: the values, as a list.
fn unpack(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const who = "bytes.unpack";
    const l = try parseLayout(ip, who, try needStr(ip, args[0], span, who, "the layout"), span);
    const s = try needStr(ip, args[1], span, who, "the string");
    const off = if (args.len > 2) try needInt(ip, args[2], span, who, "the offset") else 0;
    const need = sizeOf(l);
    if (off < 0 or off > s.len or s.len - @as(usize, @intCast(off)) < need)
        return ip.raise(span, "{s}: the layout is {d} bytes; {d} are there from offset {d}", .{ who, need, s.len -| @as(usize, @intCast(@max(off, 0))), off });
    var at: usize = @intCast(off);
    const out = Value.newArray();
    for (l.items.items) |it| {
        switch (it.code) {
            'x' => at += it.count,
            's', 'z' => {
                var text = s[at .. at + it.count];
                if (it.code == 'z') text = text[0 .. std.mem.indexOfScalar(u8, text, 0) orelse text.len];
                out.items.append(mem.gpa, .{ .str = mem.dupe(text) }) catch @panic("out of memory");
                at += it.count;
            },
            else => for (0..it.count) |_| {
                const w = width(it.code);
                const raw = readUnsigned(s[at .. at + w], w, l.big);
                at += w;
                const v: Value = switch (it.code) {
                    'b', 'h', 'i', 'q' => .{ .int = signExtend(raw, w) },
                    'B', 'H', 'I' => .{ .int = @intCast(raw) },
                    // A 64-bit unsigned above 2^63 shows as the signed number of the same bits.
                    'Q' => .{ .int = @bitCast(raw) },
                    'f' => .{ .float = @as(f32, @bitCast(@as(u32, @intCast(raw)))) },
                    else => .{ .float = @bitCast(raw) },
                };
                out.items.append(mem.gpa, v) catch @panic("out of memory");
            },
        }
    }
    return .{ .array = out };
}

/// `bytes.u8/u16/u32/u64(s, at, {big: false})`: the unsigned number of 1, 2, 4 or 8 bytes at offset `at`.
/// Little endian unless `big: true`. A u64 above 2^63 shows as the signed number of the same bits, as `unpack` gives `Q`.
fn readUnit(ip: *Interp, args: []const Value, span: Span, comptime who: []const u8, w: usize) Error!Value {
    const s = try needStr(ip, args[0], span, who, "the string");
    const at = try needInt(ip, args[1], span, who, "the offset");
    var big = false;
    if (args.len > 2) {
        if (args[2] != .map) return ip.raise(span, "{s}: the options are {{big}}, got {s}", .{ who, args[2].typeName() });
        var it = args[2].map.m.iterator();
        while (it.next()) |e| {
            if (!std.mem.eql(u8, e.key_ptr.*, "big")) return ip.raise(span, "{s}: no option \"{s}\"; there is big", .{ who, e.key_ptr.* });
            if (e.value_ptr.* == .null_) continue;
            if (e.value_ptr.* != .bool_) return ip.raise(span, "{s}: big must be true or false, got {s}", .{ who, e.value_ptr.typeName() });
            big = e.value_ptr.bool_;
        }
    }
    if (at < 0 or at > s.len or s.len - @as(usize, @intCast(at)) < w)
        return ip.raise(span, "{s}: needs {d} {s} at offset {d}; {d} are there", .{ who, w, if (w == 1) "byte" else "bytes", at, if (at < 0 or at > s.len) 0 else s.len - @as(usize, @intCast(at)) });
    const o: usize = @intCast(at);
    return .{ .int = @bitCast(readUnsigned(s[o .. o + w], w, big)) };
}

fn readU8(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return readUnit(ip, args, span, "bytes.u8", 1);
}
fn readU16(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return readUnit(ip, args, span, "bytes.u16", 2);
}
fn readU32(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return readUnit(ip, args, span, "bytes.u32", 4);
}
fn readU64(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return readUnit(ip, args, span, "bytes.u64", 8);
}

/// `bytes.pack(layout, values)`: a string of the values, laid out as said.
fn pack(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const who = "bytes.pack";
    const l = try parseLayout(ip, who, try needStr(ip, args[0], span, who, "the layout"), span);
    if (args[1] != .array) return ip.raise(span, "{s}: the values are a list, got {s}", .{ who, args[1].typeName() });
    const vals = args[1].array.items.items;
    var wanted: usize = 0;
    for (l.items.items) |it| wanted += switch (it.code) {
        'x' => 0,
        's', 'z' => 1,
        else => it.count,
    };
    if (vals.len != wanted) return ip.raise(span, "{s}: the layout takes {d} values, got {d}", .{ who, wanted, vals.len });
    const out = mem.gpa.alloc(u8, sizeOf(l)) catch @panic("out of memory");
    @memset(out, 0);
    var at: usize = 0;
    var k: usize = 0;
    for (l.items.items) |it| {
        switch (it.code) {
            'x' => at += it.count,
            's', 'z' => {
                const v = vals[k];
                k += 1;
                if (v != .str or v.str.len > it.count) return ip.raise(span, "{s}: a string for {d}{c} is at most {d} bytes", .{ who, it.count, it.code, it.count });
                @memcpy(out[at .. at + v.str.len], v.str);
                at += it.count;
            },
            else => for (0..it.count) |_| {
                const v = vals[k];
                k += 1;
                const w = width(it.code);
                if (it.code == 'f' or it.code == 'd') {
                    const f: f64 = switch (v) {
                        .int => |n| @floatFromInt(n),
                        .float => |x| x,
                        else => return ip.raise(span, "{s}: value {d} must be a number, got {s}", .{ who, k - 1, v.typeName() }),
                    };
                    if (it.code == 'f' and std.math.isFinite(f) and !std.math.isFinite(@as(f32, @floatCast(f))))
                        return ip.raise(span, "{s}: {d} does not fit in f (a 32 bit decimal); use d", .{ who, f });
                    const bits: u64 = if (it.code == 'f') @as(u32, @bitCast(@as(f32, @floatCast(f)))) else @bitCast(f);
                    writeUnsigned(out[at .. at + w], w, l.big, bits);
                } else {
                    if (v != .int) return ip.raise(span, "{s}: value {d} must be an int, got {s}", .{ who, k - 1, v.typeName() });
                    const signed = it.code == 'b' or it.code == 'h' or it.code == 'i' or it.code == 'q';
                    const bits: u6 = @intCast(w * 8 - 1);
                    if (w < 8) {
                        const lo: i64 = if (signed) -(@as(i64, 1) << bits) else 0;
                        const hi: i64 = if (signed) (@as(i64, 1) << bits) - 1 else (@as(i64, 1) << (bits + 1)) - 1;
                        if (v.int < lo or v.int > hi) return ip.raise(span, "{s}: {d} does not fit in {c} ({d} to {d})", .{ who, v.int, it.code, lo, hi });
                    } else if (it.code == 'Q' and v.int < 0) {
                        // the same bits as the unsigned number, as unpack gives them
                    }
                    writeUnsigned(out[at .. at + w], w, l.big, @bitCast(v.int));
                }
                at += w;
            },
        }
    }
    return .{ .str = out };
}

// --------------------------------------------------------------------- tests

test "signed extension" {
    try std.testing.expectEqual(@as(i64, -2), signExtend(0xfe, 1));
    try std.testing.expectEqual(@as(i64, -2), signExtend(0xfffe, 2));
    try std.testing.expectEqual(@as(i64, 5), signExtend(5, 4));
    try std.testing.expectEqual(@as(i64, -1), signExtend(0xffffffffffffffff, 8));
}

test "reading and writing the same bytes" {
    var b: [4]u8 = undefined;
    writeUnsigned(&b, 4, false, 0x01020304);
    try std.testing.expectEqualSlices(u8, &.{ 4, 3, 2, 1 }, &b);
    try std.testing.expectEqual(@as(u64, 0x01020304), readUnsigned(&b, 4, false));
    writeUnsigned(&b, 4, true, 0x01020304);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3, 4 }, &b);
}
