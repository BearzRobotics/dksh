// SPDX-License-Identifier: GPL-2.0-or-later
//! More of the `math` group: roots, powers, logarithms, trigonometry, and the
//! constants `math.pi`, `math.e` and `math.tau`. Angles are in radians. A
//! result that is not a number (the square root of -1) is an error, not NaN:
//! a script that wants it checks first.

const std = @import("std");
const ast = @import("ast.zig");
const value = @import("value.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;

fn native(comptime name: []const u8, comptime min: u8, comptime max: u8, comptime f: value.NativeFn) value.Native {
    return .{ .name = "math." ++ name, .call = f, .min_args = min, .max_args = max };
}

fn unary(comptime name: []const u8, comptime f: anytype) value.Native {
    const impl = struct {
        fn call(ip: *Interp, args: []const Value, span: Span) Error!Value {
            const x = try num(ip, args[0], span, "math." ++ name);
            return finite(ip, span, "math." ++ name, f(x), x);
        }
    };
    return native(name, 1, 1, impl.call);
}

pub const natives = [_]value.Native{
    unary("sqrt", std.math.sqrt),
    unary("sin", std.math.sin),
    unary("cos", std.math.cos),
    unary("tan", std.math.tan),
    unary("asin", std.math.asin),
    unary("acos", std.math.acos),
    unary("atan", std.math.atan),
    unary("exp", std.math.exp),
    unary("log2", std.math.log2),
    unary("log10", std.math.log10),
    native("atan2", 2, 2, atan2),
    native("pow", 2, 2, pow),
    native("log", 1, 2, log),
    native("hypot", 2, 2, hypot),
    native("sign", 1, 1, sign),
    native("clamp", 3, 3, clamp),
    native("gcd", 2, 2, gcd),
    native("divmod", 2, 2, divmod),
    native("trunc", 1, 1, trunc),
    native("isNaN", 1, 1, isNaN),
};

pub const constants = [_]struct { name: []const u8, v: f64 }{
    .{ .name = "pi", .v = std.math.pi },
    .{ .name = "e", .v = std.math.e },
    .{ .name = "tau", .v = std.math.tau },
};

fn num(ip: *Interp, v: Value, span: Span, who: []const u8) Error!f64 {
    return switch (v) {
        .int => |i| @floatFromInt(i),
        .float => |f| f,
        else => ip.raise(span, "{s}() needs a number, got {s}", .{ who, v.typeName() }),
    };
}

fn finite(ip: *Interp, span: Span, who: []const u8, r: f64, x: f64) Error!Value {
    if (std.math.isNan(r)) return ip.raise(span, "{s}({d}) is not a number", .{ who, x });
    if (std.math.isInf(r)) return ip.raise(span, "{s}({d}) is out of range", .{ who, x });
    return .{ .float = r };
}

fn atan2(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const y = try num(ip, args[0], span, "math.atan2");
    const x = try num(ip, args[1], span, "math.atan2");
    return .{ .float = std.math.atan2(y, x) };
}

fn hypot(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const a = try num(ip, args[0], span, "math.hypot");
    const b = try num(ip, args[1], span, "math.hypot");
    return finite(ip, span, "math.hypot", std.math.hypot(a, b), a);
}

/// `math.log(x)` is natural; `math.log(x, base)` is in that base.
fn log(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const x = try num(ip, args[0], span, "math.log");
    if (!(x > 0)) return ip.raise(span, "math.log({d}): the number must be above 0", .{x});
    if (args.len == 1) return .{ .float = @log(x) };
    const b = try num(ip, args[1], span, "math.log");
    if (!(b > 0) or b == 1) return ip.raise(span, "math.log: the base must be above 0 and not 1", .{});
    return .{ .float = @log(x) / @log(b) };
}

/// `math.pow(a, b)`: an int when both are ints and b is not negative (an
/// overflow is an error); otherwise a float.
fn pow(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] == .int and args[1] == .int and args[1].int >= 0) {
        var result: i64 = 1;
        var k: i64 = 0;
        while (k < args[1].int) : (k += 1) {
            result = std.math.mul(i64, result, args[0].int) catch return ip.raise(span, "math.pow: integer overflow", .{});
            if (result == 0 or result == 1 and args[0].int == 1) break;
            if (result == -1 and args[0].int == -1) {
                result = if (@mod(args[1].int, 2) == 0) 1 else -1;
                break;
            }
        }
        return .{ .int = result };
    }
    const a = try num(ip, args[0], span, "math.pow");
    const b = try num(ip, args[1], span, "math.pow");
    return finite(ip, span, "math.pow", std.math.pow(f64, a, b), a);
}

/// -1, 0 or 1, as an int; nan for nan.
fn sign(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const x = try num(ip, args[0], span, "math.sign");
    if (std.math.isNan(x)) return .{ .float = x };
    return .{ .int = if (x > 0) 1 else if (x < 0) -1 else 0 };
}

/// `math.clamp(x, low, high)`: x held between the two; ints stay ints.
fn clamp(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const x = try num(ip, args[0], span, "math.clamp");
    const lo = try num(ip, args[1], span, "math.clamp");
    const hi = try num(ip, args[2], span, "math.clamp");
    if (std.math.isNan(x) or std.math.isNan(lo) or std.math.isNan(hi)) return .{ .float = std.math.nan(f64) };
    if (lo > hi) return ip.raise(span, "math.clamp: low is above high", .{});
    const all_int = args[0] == .int and args[1] == .int and args[2] == .int;
    if (all_int) return .{ .int = std.math.clamp(args[0].int, args[1].int, args[2].int) };
    return .{ .float = std.math.clamp(x, lo, hi) };
}

/// `math.gcd(a, b)`: the greatest common divisor, 0 or more; `gcd(0, 0)` is 0.
fn gcd(ip: *Interp, args: []const Value, span: Span) Error!Value {
    for (args) |a| if (a != .int) return ip.raise(span, "math.gcd: needs whole numbers, got {s}", .{a.typeName()});
    var a: u64 = @abs(args[0].int);
    var b: u64 = @abs(args[1].int);
    while (b != 0) {
        const t = a % b;
        a = b;
        b = t;
    }
    if (a > std.math.maxInt(i64)) return ip.raise(span, "math.gcd: the result does not fit a whole number", .{});
    return .{ .int = @intCast(a) };
}

/// `math.divmod(a, b)`: `[a / b, a % b]` as the language's `/` and `%` give them on whole numbers
/// (the quotient rounds toward zero, the remainder takes the sign of `a`).
fn divmod(ip: *Interp, args: []const Value, span: Span) Error!Value {
    for (args) |a| if (a != .int) return ip.raise(span, "math.divmod: needs whole numbers, got {s}", .{a.typeName()});
    const a = args[0].int;
    const b = args[1].int;
    if (b == 0) return ip.divideByZero(span);
    if (a == std.math.minInt(i64) and b == -1) return ip.raise(span, "math.divmod: integer overflow", .{});
    const out = Value.newArray();
    out.items.append(@import("mem.zig").gpa, .{ .int = @divTrunc(a, b) }) catch @panic("out of memory");
    out.items.append(@import("mem.zig").gpa, .{ .int = @rem(a, b) }) catch @panic("out of memory");
    return .{ .array = out };
}

/// `math.trunc(x)`: the whole part of x, as an int; toward zero.
fn trunc(ip: *Interp, args: []const Value, span: Span) Error!Value {
    switch (args[0]) {
        .int => return args[0],
        .float => |f| {
            const r = @trunc(f);
            if (!std.math.isFinite(r) or r >= 9.2233720368547758e18 or r < -9.2233720368547758e18) return ip.raise(span, "math.trunc: cannot make an int of {d}", .{f});
            return .{ .int = @intFromFloat(r) };
        },
        else => return ip.raise(span, "math.trunc() needs a number, got {s}", .{args[0].typeName()}),
    }
}

/// `math.isNaN(x)`: is x the float that is not a number (what 0.0 / 0.0 gives)?
fn isNaN(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return switch (args[0]) {
        .int => .{ .bool_ = false },
        .float => |f| .{ .bool_ = std.math.isNan(f) },
        else => ip.raise(span, "math.isNaN() needs a number, got {s}", .{args[0].typeName()}),
    };
}

test "pow stays whole" {
    try std.testing.expectEqual(@as(f64, 8), std.math.pow(f64, 2, 3));
}
