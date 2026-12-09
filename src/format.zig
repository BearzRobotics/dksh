// SPDX-License-Identifier: GPL-2.0-or-later
//! The format of `${value:spec}`, with printf's codes (SPEC 7.3). A type that
//! does not match the value is an error.

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const value = @import("value.zig");
const chars = @import("text.zig");
const columns = @import("width.zig");

const Value = value.Value;

const Spec = ast.Format;

/// Wider than this is a mistake, such as bash's `${PORT:-8080}`.
const max_width = 1000;

fn pad(out: *std.ArrayList(u8), spec: Spec, prefix: []const u8, body: []const u8, numeric: bool) void {
    const total = columns.of(prefix) + columns.of(body); // terminal columns, as width()
    const fill = if (spec.width > total) spec.width - total else 0;
    if (spec.minus) {
        out.appendSlice(mem.gpa, prefix) catch {};
        out.appendSlice(mem.gpa, body) catch {};
        out.appendNTimes(mem.gpa, ' ', fill) catch {};
    } else if (spec.zero and numeric) {
        out.appendSlice(mem.gpa, prefix) catch {};
        out.appendNTimes(mem.gpa, '0', fill) catch {};
        out.appendSlice(mem.gpa, body) catch {};
    } else {
        out.appendNTimes(mem.gpa, ' ', fill) catch {};
        out.appendSlice(mem.gpa, prefix) catch {};
        out.appendSlice(mem.gpa, body) catch {};
    }
}

fn signPrefix(spec: Spec, negative: bool) []const u8 {
    if (negative) return "-";
    if (spec.plus) return "+";
    if (spec.space) return " ";
    return "";
}

fn fmtInt(out: *std.ArrayList(u8), spec: Spec, v: i64, conv: u8) void {
    var digits_buf: [80]u8 = undefined;
    var prefix: []const u8 = "";
    var digits: []const u8 = undefined;
    switch (conv) {
        'd', 'i' => {
            const neg = v < 0;
            const mag: u64 = if (neg) @as(u64, @intCast(-(v + 1))) + 1 else @intCast(v);
            digits = std.fmt.bufPrint(&digits_buf, "{d}", .{mag}) catch "";
            prefix = signPrefix(spec, neg);
        },
        else => {
            const u: u64 = @bitCast(v);
            digits = switch (conv) {
                'u' => std.fmt.bufPrint(&digits_buf, "{d}", .{u}) catch "",
                'o' => std.fmt.bufPrint(&digits_buf, "{o}", .{u}) catch "",
                'b' => std.fmt.bufPrint(&digits_buf, "{b}", .{u}) catch "",
                'x' => std.fmt.bufPrint(&digits_buf, "{x}", .{u}) catch "",
                else => std.fmt.bufPrint(&digits_buf, "{X}", .{u}) catch "",
            };
            if (spec.alt and u != 0) {
                if (conv == 'x') prefix = "0x";
                if (conv == 'X') prefix = "0X";
                if (conv == 'b') prefix = "0b";
            }
        },
    }
    var body: []const u8 = digits;
    if (spec.prec) |p| {
        if (p == 0 and v == 0) body = "";
        if (body.len < p) {
            const z = mem.gpa.alloc(u8, p) catch return;
            @memset(z[0 .. p - body.len], '0');
            @memcpy(z[p - body.len ..], body);
            body = z;
        }
    }
    if (conv == 'o' and spec.alt and (body.len == 0 or body[0] != '0')) body = mem.print("0{s}", .{body});
    var s = spec;
    if (spec.prec != null) s.zero = false;
    pad(out, s, prefix, body, true);
}

/// Rewrite Zig's `1.5e2` exponent into C's `1.5e+02`.
fn fixExponent(text: []const u8, upper: bool) []const u8 {
    const epos = std.mem.indexOfScalar(u8, text, 'e') orelse return text;
    var exp = text[epos + 1 ..];
    var sign: u8 = '+';
    if (exp.len > 0 and (exp[0] == '-' or exp[0] == '+')) {
        sign = exp[0];
        exp = exp[1..];
    }
    const e_char: u8 = if (upper) 'E' else 'e';
    if (exp.len < 2) return mem.print("{s}{c}{c}0{s}", .{ text[0..epos], e_char, sign, exp });
    return mem.print("{s}{c}{c}{s}", .{ text[0..epos], e_char, sign, exp });
}

fn fixedText(f: f64, prec: usize) []const u8 {
    return std.fmt.allocPrint(mem.gpa, "{d:.[1]}", .{ f, prec }) catch "";
}

fn expText(f: f64, prec: usize, upper: bool) []const u8 {
    const raw = std.fmt.allocPrint(mem.gpa, "{e:.[1]}", .{ f, prec }) catch "";
    return fixExponent(raw, upper);
}

fn stripZeros(text: []const u8) []const u8 {
    // Remove trailing zeros of the fraction (before any exponent).
    const epos = std.mem.indexOfAny(u8, text, "eE") orelse text.len;
    var mant = text[0..epos];
    if (std.mem.indexOfScalar(u8, mant, '.') != null) {
        while (mant.len > 0 and mant[mant.len - 1] == '0') mant = mant[0 .. mant.len - 1];
        if (mant.len > 0 and mant[mant.len - 1] == '.') mant = mant[0 .. mant.len - 1];
    }
    return mem.print("{s}{s}", .{ mant, text[epos..] });
}

fn hexFloat(f: f64, upper: bool) []const u8 {
    if (f == 0) return if (upper) "0X0P+0" else "0x0p+0";
    const bits: u64 = @bitCast(f);
    const exp_bits: i32 = @intCast((bits >> 52) & 0x7ff);
    var mant = bits & ((1 << 52) - 1);
    var lead: u8 = '1';
    var e: i32 = exp_bits - 1023;
    if (exp_bits == 0) {
        lead = '0';
        e = -1022;
    }
    var hex_buf: [13]u8 = undefined;
    _ = std.fmt.bufPrint(&hex_buf, "{x:0>13}", .{mant}) catch {};
    mant = 0;
    var hex: []const u8 = &hex_buf;
    while (hex.len > 0 and hex[hex.len - 1] == '0') hex = hex[0 .. hex.len - 1];
    const s = if (hex.len > 0)
        mem.print("0x{c}.{s}p{s}{d}", .{ lead, hex, if (e < 0) "-" else "+", @abs(e) })
    else
        mem.print("0x{c}p{s}{d}", .{ lead, if (e < 0) "-" else "+", @abs(e) });
    return if (upper) std.ascii.allocUpperString(mem.gpa, s) catch s else s;
}

fn fmtFloat(out: *std.ArrayList(u8), spec: Spec, f: f64, conv: u8) void {
    const upper = std.ascii.isUpper(conv);
    const neg = std.math.signbit(f) and !std.math.isNan(f);
    const a = @abs(f);
    var body: []const u8 = undefined;
    var numeric = true;
    if (std.math.isNan(f) or std.math.isInf(f)) {
        body = if (std.math.isNan(f)) (if (upper) "NAN" else "nan") else (if (upper) "INF" else "inf");
        numeric = false;
    } else switch (std.ascii.toLower(conv)) {
        'f' => {
            body = fixedText(a, spec.prec orelse 6);
            if (spec.alt and spec.prec == 0) body = mem.print("{s}.", .{body});
        },
        'e' => body = expText(a, spec.prec orelse 6, upper),
        'g' => {
            var p = spec.prec orelse 6;
            if (p == 0) p = 1;
            const probe = expText(a, p - 1, false);
            const epos = std.mem.indexOfScalar(u8, probe, 'e').?;
            const x = std.fmt.parseInt(i32, probe[epos + 1 ..], 10) catch 0;
            if (a != 0 and (x < -4 or x >= @as(i32, @intCast(p)))) {
                body = expText(a, p - 1, upper);
            } else {
                const fp: i32 = @as(i32, @intCast(p)) - 1 - (if (a == 0) 0 else x);
                body = fixedText(a, @intCast(@max(fp, 0)));
            }
            if (!spec.alt) body = stripZeros(body);
        },
        else => body = hexFloat(a, upper), // 'a'
    }
    var s = spec;
    if (!numeric) s.zero = false;
    pad(out, s, signPrefix(spec, neg), body, numeric);
}

/// Read a spec such as `-8`, `05`, `+.2f` or `#x`.
pub fn parse(text: []const u8) union(enum) { ok: ast.Format, bad: []const u8 } {
    var f: ast.Format = .{ .text = text };
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        switch (text[i]) {
            '-' => f.minus = true,
            '+' => f.plus = true,
            ' ' => f.space = true,
            '#' => f.alt = true,
            '0' => f.zero = true,
            else => break,
        }
    }
    const width_at = i;
    while (i < text.len and std.ascii.isDigit(text[i])) : (i += 1) f.width = @min(f.width * 10 + (text[i] - '0'), max_width + 1);
    if (f.minus and i == width_at) return .{ .bad = "`-` aligns left, so it needs a width, as in -8" };
    if (i < text.len and text[i] == '.') {
        i += 1;
        const at = i;
        var p: usize = 0;
        while (i < text.len and std.ascii.isDigit(text[i])) : (i += 1) p = @min(p * 10 + (text[i] - '0'), max_width + 1);
        if (i == at) return .{ .bad = "a number of digits comes after the `.`" };
        f.prec = p;
    }
    if (f.width > max_width or (f.prec orelse 0) > max_width) return .{ .bad = "a width or precision is at most 1000" };
    if (i < text.len) {
        if (std.mem.indexOfScalar(u8, "diuxXobfFeEgGaAcs", text[i]) == null) return .{ .bad = "the types are d i u x X o b f F e E g G a A c s" };
        f.conv = text[i];
        i += 1;
    }
    if (i < text.len or text.len == 0) return .{ .bad = "write flags, width, .precision and a type, in that order, such as 8.2f" };
    return .{ .ok = f };
}

pub const Kind = enum { int, float, string, other };

pub fn kindOf(v: Value) Kind {
    return switch (v) {
        .int => .int,
        .float => .float,
        .str => .string,
        else => .other,
    };
}

/// Why `f` cannot format a value of this kind, or null.
pub fn misfit(f: ast.Format, kind: Kind) ?[]const u8 {
    switch (f.conv) {
        'd', 'i', 'u', 'x', 'X', 'o', 'b' => if (kind != .int) return "needs an int",
        'f', 'F', 'e', 'E', 'g', 'G', 'a', 'A' => if (kind != .int and kind != .float) return "needs a number",
        'c' => if (kind != .int and kind != .string) return "needs an int or a character",
        's' => {},
        else => if (kind == .int and f.prec != null) return "has a precision for an int; say which type, as in .2f",
    }
    const text = f.conv == 's' or f.conv == 'c' or (f.conv == 0 and (kind == .string or kind == .other));
    if (text and (f.plus or f.space or f.alt or f.zero)) return "uses a number's flag on text";
    if (f.conv == 0 and kind == .float and f.prec == null and f.alt) return "needs a type for `#`";
    return null;
}

/// Append `v` as `f` says. `misfit` has said that it can.
/// Returns why not for a character code that is none.
pub fn write(out: *std.ArrayList(u8), f: ast.Format, v: Value) ?[]const u8 {
    var conv = f.conv;
    if (conv == 0) conv = switch (v) {
        .int => 'd',
        .float => if (f.prec != null) @as(u8, 'f') else 0,
        else => 's',
    };
    switch (conv) {
        'd', 'i', 'u', 'o', 'x', 'X', 'b' => fmtInt(out, f, v.int, conv),
        'f', 'F', 'e', 'E', 'g', 'G', 'a', 'A' => fmtFloat(out, f, if (v == .int) @floatFromInt(v.int) else v.float, conv),
        'c' => {
            var buf: [4]u8 = undefined;
            const text: []const u8 = switch (v) {
                .int => |cp| blk: {
                    if (cp < 0 or cp > 0x10ffff) return "is not a character code";
                    const n = std.unicode.utf8Encode(@intCast(cp), &buf) catch return "is not a character code";
                    break :blk buf[0..n];
                },
                else => blk: {
                    const s = v.str;
                    if (s.len == 0 or chars.charLen(s, 0) != s.len) return "needs a single character";
                    break :blk s;
                },
            };
            pad(out, f, "", text, false);
        },
        // A float with no type or precision: as it would print, but aligned.
        0 => {
            const text = value.toDisplayString(v);
            const negative = std.mem.startsWith(u8, text, "-");
            pad(out, f, signPrefix(f, negative), if (negative) text[1..] else text, true);
        },
        else => {
            var text: []const u8 = value.toDisplayString(v);
            if (f.prec) |p| text = text[0..chars.prefix(text, p)];
            pad(out, f, "", text, false);
        },
    }
    return null;
}
