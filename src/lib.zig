// SPDX-License-Identifier: GPL-2.0-or-later
//! Standard library functions of phase 3: `math`, `path.join`, `sys`, `time`,
//! the list functions and `cli`. The groups are put together in builtins.zig.

const std = @import("std");
const linux = @import("os.zig").linux;
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const source = @import("source.zig");
const chars = @import("text.zig");
const columns_of = @import("width.zig");
const value = @import("value.zig");
const datetime = @import("datetime.zig");
const time_mod = @import("time.zig");
const builtins = @import("builtins.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;
const DateTime = datetime.DateTime;

fn needStr(ip: *Interp, v: Value, span: Span, what: []const u8) Error![]const u8 {
    if (v != .str) return ip.raise(span, "{s} must be a string, got {s}", .{ what, v.typeName() });
    return v.str;
}

fn needInt(ip: *Interp, v: Value, span: Span, what: []const u8) Error!i64 {
    if (v != .int) return ip.raise(span, "{s} must be an int, got {s}", .{ what, v.typeName() });
    return v.int;
}

fn append(a: *value.Array, v: Value) void {
    a.items.append(mem.gpa, v) catch @panic("out of memory");
}

fn str(s: []const u8) Value {
    return .{ .str = s };
}

pub fn tzOf(ip: *Interp) ?[]const u8 {
    const t = ip.env_map.get("TZ") orelse return null;
    return if (t == .str) t.str else null;
}

// ----------------------------------------------------------- lists, strings

pub fn insert(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .array) return ip.raise(span, "list.insert() needs an array, got {s}", .{args[0].typeName()});
    const a = args[0].array;
    // The end is a valid place to insert; a negative position counts from the end.
    const at = ip.sliceBound(a.items.items.len, args[1], span) catch |e| {
        if (e == error.Raise and args[1] == .int) return ip.raise(span, "list.insert(): position {d} is out of range (the array has {d} items)", .{ args[1].int, a.items.items.len });
        return e;
    };
    a.items.insert(mem.gpa, at, args[2]) catch @panic("out of memory");
    return .null_;
}

pub fn remove(ip: *Interp, args: []const Value, span: Span) Error!Value {
    switch (args[0]) {
        .array => |a| {
            const at = try ip.arrayIndex(a.items.items.len, args[1], span);
            return a.items.orderedRemove(at);
        },
        .map => |m| {
            const key = try needStr(ip, args[1], span, "key");
            const old = m.get(key) orelse return .null_;
            _ = m.m.orderedRemove(key);
            return old;
        },
        else => return ip.raise(span, "list.remove() needs an array or a map, got {s}", .{args[0].typeName()}),
    }
}

/// The position of the first match, in characters for a string; null if none.
pub fn indexOf(ip: *Interp, args: []const Value, span: Span) Error!Value {
    switch (args[0]) {
        .str => |s| {
            const needle = try needStr(ip, args[1], span, "list.indexOf: the text to find");
            // A match must start on a character boundary.
            var at: usize = 0;
            var n: i64 = 0;
            while (at <= s.len) : (n += 1) {
                if (std.mem.startsWith(u8, s[at..], needle)) return .{ .int = n };
                if (at == s.len) break;
                at += chars.charLen(s, at);
            }
            return .null_;
        },
        .array => |a| {
            for (a.items.items, 0..) |item, i| {
                if (value.equal(item, args[1])) return .{ .int = @intCast(i) };
            }
            return .null_;
        },
        else => return ip.raise(span, "list.indexOf() needs a string or an array, got {s}", .{args[0].typeName()}),
    }
}

pub fn charsOf(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "text.chars: the argument");
    const out = Value.newArray();
    var at: usize = 0;
    while (at < s.len) {
        const end = at + chars.charLen(s, at);
        append(out, str(s[at..end]));
        at = end;
    }
    return .{ .array = out };
}

/// width(s): the terminal columns the text takes.
pub fn widthOf(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "text.width: the argument");
    return .{ .int = @intCast(columns_of.of(s)) };
}

// -------------------------------------------------------------------- path

pub fn pathJoin(ip: *Interp, args: []const Value, span: Span) Error!Value {
    var out: std.ArrayList(u8) = .empty;
    for (args) |a| {
        var part = try needStr(ip, a, span, "path part");
        if (part.len == 0) continue;
        if (out.items.len > 0) {
            while (part.len > 0 and part[0] == '/') part = part[1..];
            // One slash between the parts. Slashes after a colon stay: "http://".
            var end = out.items.len;
            while (end > 1 and out.items[end - 1] == '/') end -= 1;
            if (end < out.items.len and out.items[end - 1] != ':') out.shrinkRetainingCapacity(end);
            if (out.items[out.items.len - 1] != '/') out.append(mem.gpa, '/') catch @panic("out of memory");
        }
        out.appendSlice(mem.gpa, part) catch @panic("out of memory");
    }
    return str(out.items);
}

// -------------------------------------------------------------------- math

fn bestOf(ip: *Interp, args: []const Value, span: Span, name: []const u8, want: i64) Error!Value {
    var items = args;
    if (args.len == 1 and args[0] == .array) items = args[0].array.items.items;
    if (items.len == 0) return ip.raise(span, "math.{s}() of nothing", .{name});
    if (args.len > 1) for (args) |a| {
        if (a == .array) return ip.raise(span, "math.{s}() takes numbers, or one list of them: not a list beside other values", .{name});
    };
    var best = items[0];
    // NaN compares with nothing: wherever it stands, it is the answer.
    var nan: ?Value = null;
    // A single item is still checked to be something that has an order.
    _ = try builtins.compare(ip, best, best, null, span);
    for (items) |x| {
        if (x == .float and std.math.isNan(x.float)) nan = x;
    }
    for (items[1..]) |x| {
        const c = try builtins.compare(ip, x, best, null, span);
        if (c != 0 and (c < 0) == (want < 0)) best = x;
    }
    return nan orelse best;
}

pub fn min(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return bestOf(ip, args, span, "min", -1);
}

pub fn max(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return bestOf(ip, args, span, "max", 1);
}

pub fn abs(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return switch (args[0]) {
        .int => |i| if (i == std.math.minInt(i64)) ip.raise(span, "math.abs: integer overflow", .{}) else .{ .int = if (i < 0) -i else i },
        .float => |f| .{ .float = @abs(f) },
        else => ip.raise(span, "math.abs() needs a number, got {s}", .{args[0].typeName()}),
    };
}

fn toWhole(ip: *Interp, v: Value, span: Span, comptime how: enum { floor, ceil, round }) Error!Value {
    switch (v) {
        .int => return v,
        .float => |f| {
            const r = switch (how) {
                .floor => @floor(f),
                .ceil => @ceil(f),
                .round => @round(f),
            };
            if (!std.math.isFinite(r) or r >= 9.2233720368547758e18 or r < -9.2233720368547758e18) return ip.raise(span, "cannot make an int of {d}", .{f});
            return .{ .int = @intFromFloat(r) };
        },
        else => return ip.raise(span, "math.{s}() needs a number, got {s}", .{ @tagName(how), v.typeName() }),
    }
}

pub fn floor(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return toWhole(ip, args[0], span, .floor);
}

pub fn ceil(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return toWhole(ip, args[0], span, .ceil);
}

pub fn round(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args.len < 2) return toWhole(ip, args[0], span, .round);
    // math.round(x, digits): digits above 0 give a float with that many decimals; 0 and below an int
    // rounded to that power of ten (math.round(1234, -2) is 1200).
    if (args[1] != .int) return ip.raise(span, "math.round: the digits must be a whole number, got {s}", .{args[1].typeName()});
    const digits = args[1].int;
    if (digits < -15 or digits > 15) return ip.raise(span, "math.round: the digits are -15 to 15, got {d}", .{digits});
    if (args[0] != .int and args[0] != .float) return ip.raise(span, "math.round() needs a number, got {s}", .{args[0].typeName()});
    if (args[0] == .int) {
        const n = args[0].int;
        if (digits >= 0) return args[0];
        // 10 to the 15 at most, so the step fits; half goes away from zero.
        const step = std.math.powi(i64, 10, -digits) catch unreachable;
        const rest = @rem(n, step);
        const away: i64 = if (@abs(rest) * 2 >= step) (if (n < 0) -step else step) else 0;
        const r = std.math.add(i64, n - rest, away) catch return ip.raise(span, "math.round: {d} rounded does not fit in an int", .{n});
        return .{ .int = r };
    }
    const x: f64 = args[0].float;
    const scale = std.math.pow(f64, 10, @floatFromInt(@abs(digits)));
    if (digits > 0) {
        const r = @round(x * scale) / scale;
        return .{ .float = if (std.math.isFinite(r)) r else x };
    }
    const r = @round(x / scale) * scale;
    if (!std.math.isFinite(r) or @abs(r) >= 9.2233720368547758e18) return ip.raise(span, "math.round: cannot make an int of {d}", .{x});
    return .{ .int = @intFromFloat(r) };
}

/// After `math.seed(n)` the numbers come from a generator that n starts, so a
/// test or a game can repeat a run; `math.seed()` goes back to the system's.
var seeded: ?std.Random.Xoshiro256 = null;

pub fn seed(ip: *Interp, args: []const Value, span: Span) Error!Value {
    seeded = if (args.len == 0 or args[0] == .null_) null else std.Random.Xoshiro256.init(@bitCast(try needInt(ip, args[0], span, "math.seed: the argument")));
    return .null_;
}

fn randomBits(ip: *Interp, span: Span) Error!u64 {
    if (seeded) |*g| return g.next();
    var buf: [8]u8 = undefined;
    while (true) {
        const rc = linux.getrandom(&buf, buf.len, 0);
        if (linux.errno(rc) == .INTR) continue;
        if (linux.errno(rc) != .SUCCESS or rc != buf.len) return ip.raise(span, "cannot get random numbers", .{});
        return std.mem.readInt(u64, &buf, .little);
    }
}

/// random() is a float in [0, 1); random(n) an int in [0, n); random(a, b) in [a, b).
pub fn random(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args.len == 0) {
        const bits = try randomBits(ip, span) >> 11;
        return .{ .float = @as(f64, @floatFromInt(bits)) / 9007199254740992.0 };
    }
    const low = if (args.len == 2) try needInt(ip, args[0], span, "math.random: the low") else 0;
    const high = try needInt(ip, args[args.len - 1], span, "math.random: the high");
    if (high <= low) return ip.raise(span, "math.random(): nothing to choose from {d} up to {d}", .{ low, high });
    const n: u64 = @bitCast(high -% low);
    // Reject the top of the range, which would favor small results.
    const limit = std.math.maxInt(u64) - (std.math.maxInt(u64) % n);
    var r = try randomBits(ip, span);
    while (r >= limit) r = try randomBits(ip, span);
    return .{ .int = low +% @as(i64, @bitCast(r % n)) };
}

/// A number from 0 up to but not including `n`, from the same source as `math.random`
/// (so `math.seed` repeats it), without favoring the small ones.
fn below(ip: *Interp, span: Span, n: u64) Error!u64 {
    const limit = std.math.maxInt(u64) - (std.math.maxInt(u64) % n);
    var r = try randomBits(ip, span);
    while (r >= limit) r = try randomBits(ip, span);
    return r % n;
}

/// `list.shuffle(items)`: a new list with the same items in a random order. The list given is not changed.
pub fn listShuffle(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .array) return ip.raise(span, "list.shuffle needs a list, got {s}", .{args[0].typeName()});
    const copy = mem.gpa.dupe(Value, args[0].array.items.items) catch @panic("out of memory");
    var i = copy.len;
    while (i > 1) : (i -= 1) std.mem.swap(Value, &copy[i - 1], &copy[try below(ip, span, i)]);
    return value.arrayOf(copy);
}

/// `list.sample(items, n)`: `n` different items of the list, in random order; the list is not changed.
pub fn listSample(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .array) return ip.raise(span, "list.sample needs a list, got {s}", .{args[0].typeName()});
    const n = try needInt(ip, args[1], span, "list.sample: how many");
    const have = args[0].array.items.items.len;
    if (n < 0 or n > have) return ip.raise(span, "list.sample: cannot take {d} items out of {d}", .{ n, have });
    const copy = mem.gpa.dupe(Value, args[0].array.items.items) catch @panic("out of memory");
    const take: usize = @intCast(n);
    // The first `take` places of a Fisher-Yates shuffle are a sample.
    for (0..take) |k| std.mem.swap(Value, &copy[k], &copy[k + try below(ip, span, copy.len - k)]);
    return value.arrayOf(copy[0..take]);
}

/// `bytes.random(n)`: `n` bytes from the system's random source (never from `math.seed`), as a binary string.
pub fn bytesRandom(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const n = try needInt(ip, args[0], span, "bytes.random: how many bytes");
    if (n < 0 or n > 1_048_576) return ip.raise(span, "bytes.random: 0 to 1048576 bytes, got {d}", .{n});
    const out = mem.gpa.alloc(u8, @intCast(n)) catch @panic("out of memory");
    var at: usize = 0;
    while (at < out.len) {
        const rc = linux.getrandom(out[at..].ptr, out.len - at, 0);
        if (linux.errno(rc) == .INTR) continue;
        if (linux.errno(rc) != .SUCCESS or rc == 0) return ip.raise(span, "cannot get random bytes", .{});
        at += rc;
    }
    return .{ .str = out };
}

/// `sys.uuid()`: a random (version 4) UUID such as `3f2b8c1e-9d4a-4f6b-8a1c-5e7d2b9f0a34`, from the system's random source.
pub fn uuid(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = args;
    var b: [16]u8 = undefined;
    var at: usize = 0;
    while (at < b.len) {
        const rc = linux.getrandom(b[at..].ptr, b.len - at, 0);
        if (linux.errno(rc) == .INTR) continue;
        if (linux.errno(rc) != .SUCCESS or rc == 0) return ip.raise(span, "sys.uuid: cannot get random bytes", .{});
        at += rc;
    }
    b[6] = (b[6] & 0x0f) | 0x40; // version 4
    b[8] = (b[8] & 0x3f) | 0x80; // variant 10
    const digits = "0123456789abcdef";
    var out: [36]u8 = undefined;
    var o: usize = 0;
    for (b, 0..) |byte, i| {
        if (i == 4 or i == 6 or i == 8 or i == 10) {
            out[o] = '-';
            o += 1;
        }
        out[o] = digits[byte >> 4];
        out[o + 1] = digits[byte & 15];
        o += 2;
    }
    return .{ .str = mem.gpa.dupe(u8, &out) catch @panic("out of memory") };
}

/// `0x..`, `0o..`, `0b..`. With a width in bits the digits are padded and a
/// negative number is shown in two's complement.
fn inBase(ip: *Interp, args: []const Value, span: Span, comptime base: u8) Error!Value {
    const n = try needInt(ip, args[0], span, "number");
    const per_digit: u64 = switch (base) {
        16 => 4,
        8 => 3,
        else => 1,
    };
    var magnitude: u64 = @abs(n);
    var minus = n < 0;
    var width: u64 = 0;
    if (args.len > 1) {
        const bits = try needInt(ip, args[1], span, "width");
        if (bits < 1 or bits > 64) return ip.raise(span, "a width is 1 to 64 bits, got {d}", .{bits});
        const b: u7 = @intCast(bits);
        const limit: i128 = @as(i128, 1) << b;
        if (n >= limit or n < -(limit >> 1)) return ip.raise(span, "{d} does not fit in {d} bits", .{ n, bits });
        magnitude = @intCast(@mod(@as(i128, n), limit));
        minus = false;
        width = (@as(u64, b) + per_digit - 1) / per_digit;
    }
    var digits: [64]u8 = undefined;
    var i: usize = digits.len;
    while (true) {
        i -= 1;
        digits[i] = "0123456789abcdef"[@intCast(magnitude % base)];
        magnitude /= base;
        if (magnitude == 0) break;
    }
    var out: std.ArrayList(u8) = .empty;
    if (minus) out.append(mem.gpa, '-') catch @panic("out of memory");
    out.appendSlice(mem.gpa, switch (base) {
        16 => "0x",
        8 => "0o",
        else => "0b",
    }) catch @panic("out of memory");
    if (width > digits.len - i) out.appendNTimes(mem.gpa, '0', @intCast(width - (digits.len - i))) catch @panic("out of memory");
    out.appendSlice(mem.gpa, digits[i..]) catch @panic("out of memory");
    return str(out.items);
}

pub fn hex(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return inBase(ip, args, span, 16);
}

pub fn oct(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return inBase(ip, args, span, 8);
}

pub fn bin(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return inBase(ip, args, span, 2);
}

// --------------------------------------------------------------------- sys

pub fn user(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = args;
    const uid = sys.getuid();
    const gid = linux.getgid();
    const name = sys.userNameOf(uid);
    const m = Value.newMap();
    m.put("name", if (name) |n| str(n) else .null_);
    m.put("uid", .{ .int = uid });
    m.put("gid", .{ .int = gid });
    const home: ?[]const u8 = if (name) |n| sys.homeOf(n) else null;
    m.put("home", if (home) |h| str(h) else .null_);

    var ids: [1024]linux.gid_t = undefined;
    const rc = linux.getgroups(ids.len, &ids);
    if (linux.errno(rc) != .SUCCESS) return ip.raise(span, "sys.user: cannot read the group list", .{});
    const groups = Value.newArray();
    var seen_own = false;
    for (ids[0..rc], 0..) |g, at| {
        // FreeBSD lists the primary group again among the others.
        if (std.mem.indexOfScalar(linux.gid_t, ids[0..at], g) != null) continue;
        if (g == gid) seen_own = true;
        append(groups, str(sys.groupNameOf(g) orelse mem.print("{d}", .{g})));
    }
    if (!seen_own) append(groups, str(sys.groupNameOf(gid) orelse mem.print("{d}", .{gid})));
    m.put("groups", .{ .array = groups });
    return .{ .map = m };
}

/// The directory of the file this call is written in; null at the prompt and
/// in `-c`.
/// sys.uid(): the user id of the process.
pub fn sysUid(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = ip;
    _ = args;
    _ = span;
    return .{ .int = sys.getuid() };
}

/// sys.isRoot(): is the process running as root (user id 0).
pub fn isRoot(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = ip;
    _ = args;
    _ = span;
    return .{ .bool_ = sys.getuid() == 0 };
}

/// sys.exe(): the absolute path of the running dksh, so a script can run the shell that runs it.
pub fn exePath(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = args;
    const p = sys.selfPath(mem.gpa);
    if (p.len == 0) return ip.raise(span, "sys.exe: this system cannot say where the running program is", .{});
    return str(p);
}

pub fn scriptDir(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = ip;
    _ = args;
    return if (source.get(span.file).dir) |d| str(d) else .null_;
}

// -------------------------------------------------------------------- time

fn dated(ip: *Interp, d: ?DateTime, span: Span) Error!Value {
    const ok = d orelse return ip.raise(span, "the time is outside the years 0 to 9999", .{});
    return .{ .datetime = datetime.create(ok) };
}

/// A moment given as a datetime or as seconds since 1970.
pub fn momentOf(ip: *Interp, v: Value, span: Span) Error!DateTime {
    return momentOfNamed(ip, v, span, "");
}

/// The same, with errors that begin with `who` (the name of the function asking, with its colon and space).
pub fn momentOfNamed(ip: *Interp, v: Value, span: Span, who: []const u8) Error!DateTime {
    switch (v) {
        .datetime => |d| return d.*,
        .int => |i| return datetime.fromUnix(i, 0, tzOf(ip)) orelse ip.raise(span, "{s}the time is outside the years 0 to 9999", .{who}),
        .float => |f| {
            if (!std.math.isFinite(f) or @abs(f) > 1e12) return ip.raise(span, "{s}the time is outside the years 0 to 9999", .{who});
            const whole = @floor(f);
            const nanos: u32 = @intFromFloat(@min(999_999_999, (f - whole) * 1e9));
            return datetime.fromUnix(@intFromFloat(whole), nanos, tzOf(ip)) orelse ip.raise(span, "{s}the time is outside the years 0 to 9999", .{who});
        },
        else => return ip.raise(span, "{s}expected a datetime or seconds since 1970, got {s}", .{ who, v.typeName() }),
    }
}

pub fn timeNow(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = args;
    _ = span;
    return .{ .datetime = datetime.create(datetime.now(tzOf(ip))) };
}

pub fn timeAt(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return dated(ip, try momentOf(ip, args[0], span), span);
}

pub fn timeParse(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "text");
    const d = datetime.parse(s) orelse return ip.raise(span, "not a date or time: \"{s}\"", .{s});
    return .{ .datetime = datetime.create(d) };
}

pub fn timeFormat(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const fmt = if (args.len > 0) try needStr(ip, args[0], span, "format") else "%Y-%m-%d %H:%M:%S";
    if (time_mod.unknownCode(fmt)) |code| return ip.raise(span, "time.format: unknown code {s}; the codes are Y y C m d e H I k l M S p P A a B b h j u w U W V G Z z s F T R D c x X n t and %", .{code});
    const d = if (args.len > 1) try momentOf(ip, args[1], span) else datetime.now(tzOf(ip));
    return str(datetime.strftime(fmt, d, tzOf(ip)));
}

// --------------------------------------------------------------------- cli

/// `count` is a switch that adds one each time it is typed (`-vvv`).
const OptionKind = enum { flag, int, float, string, list, date, count };

const Option = struct {
    key: []const u8,
    long: []const u8,
    /// One or two characters, typed after one dash: `-t`, or `-if`.
    short: ?[]const u8 = null,
    kind: OptionKind,
    default: Value,
    help: []const u8 = "",
    required: bool = false,
    given: bool = false,
    /// Taken from a plain word, by its place, not written with dashes.
    positional: bool = false,
    /// Typed as a plain word `name=value` (like `dd if=a of=b`), in any order.
    named: bool = false,
    /// The only values allowed; empty when any will do.
    choices: []const Value = &.{},
    /// The name of an environment variable that gives its value when it was not typed.
    env: []const u8 = "",
    /// How messages name it: `--dry-run`, `DIR` for a positional, `if=` for a named word.
    label: []const u8 = "",
};

/// `dryRun` is written `--dry-run`.
fn longName(key: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (key, 0..) |c, i| {
        if (std.ascii.isUpper(c)) {
            if (i > 0) out.append(mem.gpa, '-') catch @panic("out of memory");
            out.append(mem.gpa, std.ascii.toLower(c)) catch @panic("out of memory");
        } else out.append(mem.gpa, if (c == '_') '-' else c) catch @panic("out of memory");
    }
    return out.items;
}

/// Turn the script's description of its options into `Option`s.
/// A subcommand: `tool add FILE`. Its options are read once it is named.
const Command = struct {
    name: []const u8,
    help: []const u8 = "",
    about: []const u8 = "",
    opts: []Option,
};

fn commandsOf(ip: *Interp, v: Value, globals: []const Option, span: Span) Error![]const Command {
    if (v != .map or v.map.m.count() == 0) return ip.raise(span, "cli.parse: `commands` must be a map of command names, such as {{add: {{help: \"add a file\"}}}}", .{});
    var list: std.ArrayList(Command) = .empty;
    var it = v.map.m.iterator();
    while (it.next()) |e| {
        const cname = e.key_ptr.*;
        if (cname.len == 0 or cname[0] == '-' or std.mem.indexOfAny(u8, cname, " \t\n=") != null) return ip.raise(span, "cli.parse: `{s}` cannot be a command name (no dash at the start, no space or =)", .{cname});
        if (e.value_ptr.* != .map) return ip.raise(span, "cli.parse: command `{s}` must be a map such as {{help: \"text\", options: {{}}}}", .{cname});
        var c: Command = .{ .name = cname, .opts = &.{} };
        var f = e.value_ptr.map.m.iterator();
        while (f.next()) |field| {
            const k = field.key_ptr.*;
            if (std.mem.eql(u8, k, "help")) {
                c.help = try needStr(ip, field.value_ptr.*, span, "help");
            } else if (std.mem.eql(u8, k, "about")) {
                c.about = try needStr(ip, field.value_ptr.*, span, "about");
            } else if (std.mem.eql(u8, k, "options")) {
                if (field.value_ptr.* != .map) return ip.raise(span, "cli.parse: `options` of command `{s}` must be a map of options", .{cname});
                c.opts = try options(ip, field.value_ptr.map, span);
            } else return ip.raise(span, "cli.parse: unknown setting `{s}` for command `{s}` (help, about or options)", .{ k, cname });
        }
        for (c.opts) |o| {
            if (std.mem.eql(u8, o.key, "command")) return ip.raise(span, "cli.parse: `command` is already provided", .{});
            for (globals) |g| {
                if (std.mem.eql(u8, g.key, o.key) or std.mem.eql(u8, g.long, o.long)) return ip.raise(span, "cli.parse: option `{s}` of command `{s}` is already an option of the script", .{ o.key, cname });
                if (g.short != null and o.short != null and std.mem.eql(u8, g.short.?, o.short.?)) return ip.raise(span, "cli.parse: -{s} of command `{s}` is already used by the script", .{ o.short.?, cname });
            }
        }
        list.append(mem.gpa, c) catch @panic("out of memory");
    }
    return list.items;
}

fn commandNames(cmds: []const Command) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (cmds, 0..) |c, i| out.print(mem.gpa, "{s}{s}", .{ if (i > 0) ", " else "", c.name }) catch {};
    return out.items;
}

fn options(ip: *Interp, spec: *value.Map, span: Span) Error![]Option {
    var list: std.ArrayList(Option) = .empty;
    var it = spec.m.iterator();
    while (it.next()) |e| {
        const key = e.key_ptr.*;
        for ([_][]const u8{ "help", "debug", "args" }) |taken| {
            if (std.mem.eql(u8, key, taken)) return ip.raise(span, "cli.parse: `{s}` is already provided", .{taken});
        }
        if (e.value_ptr.* != .map) return ip.raise(span, "cli.parse: option `{s}` must be a map such as {{default: 1}}", .{key});
        const m = e.value_ptr.map;
        var o: Option = .{ .key = key, .long = longName(key), .kind = .string, .default = .null_ };
        var kind: ?OptionKind = null;
        var fields = m.m.iterator();
        while (fields.next()) |f| {
            const name = f.key_ptr.*;
            const v = f.value_ptr.*;
            if (std.mem.eql(u8, name, "short")) {
                const s = try needStr(ip, v, span, "short");
                if (s.len < 1 or s.len > 2) return ip.raise(span, "cli.parse: a short option is one or two characters, got \"{s}\"", .{s});
                for (s) |ch| if (ch == '-' or ch == '=' or ch <= ' ' or ch >= 127) return ip.raise(span, "cli.parse: a short option is one or two plain characters (no dash, space or =), got \"{s}\"", .{s});
                if (s.len == 1 and (s[0] == 'h' or s[0] == 'd')) return ip.raise(span, "cli.parse: -{s} is already used for {s}", .{ s, if (s[0] == 'h') "--help" else "--debug" });
                o.short = s;
            } else if (std.mem.eql(u8, name, "default")) {
                o.default = v;
            } else if (std.mem.eql(u8, name, "help")) {
                o.help = try needStr(ip, v, span, "help");
            } else if (std.mem.eql(u8, name, "required")) {
                if (v != .bool_) return ip.raise(span, "cli.parse: `required` must be a bool", .{});
                o.required = v.bool_;
            } else if (std.mem.eql(u8, name, "positional")) {
                if (v != .bool_) return ip.raise(span, "cli.parse: `positional` must be a bool", .{});
                o.positional = v.bool_;
            } else if (std.mem.eql(u8, name, "named")) {
                if (v != .bool_) return ip.raise(span, "cli.parse: `named` must be a bool", .{});
                o.named = v.bool_;
            } else if (std.mem.eql(u8, name, "env")) {
                o.env = try needStr(ip, v, span, "env");
                if (o.env.len == 0 or std.mem.indexOfAny(u8, o.env, "= \t\n\x00") != null) return ip.raise(span, "cli.parse: `env` of `{s}` must be a variable name such as \"APP_DIR\"", .{key});
            } else if (std.mem.eql(u8, name, "choices")) {
                if (v != .array or v.array.items.items.len == 0) return ip.raise(span, "cli.parse: `choices` of `{s}` must be an array with at least one value", .{key});
                o.choices = v.array.items.items;
            } else if (std.mem.eql(u8, name, "type")) {
                const t = try needStr(ip, v, span, "type");
                const names = [_][]const u8{ "bool", "int", "float", "string", "list", "datetime", "count" };
                for (names, 0..) |n, i| {
                    if (std.mem.eql(u8, t, n)) kind = @fromBackingInt(@intCast(i));
                }
                if (kind == null) return ip.raise(span, "cli.parse: unknown type \"{s}\" (bool, int, float, string, list, datetime or count)", .{t});
            } else return ip.raise(span, "cli.parse: unknown setting `{s}` for option `{s}`", .{ name, key });
        }
        o.kind = kind orelse switch (o.default) {
            .bool_ => .flag,
            .int => .int,
            .float => .float,
            .array => .list,
            .datetime => .date,
            .null_, .str => .string,
            else => return ip.raise(span, "cli.parse: option `{s}` cannot have a {s} default", .{ key, o.default.typeName() }),
        };
        if (o.kind == .flag and o.default == .null_) o.default = .{ .bool_ = false };
        if (o.kind == .count) {
            if (o.default == .null_) o.default = .{ .int = 0 };
            if (o.default != .int) return ip.raise(span, "cli.parse: `{s}` counts, so its default must be a whole number", .{key});
        }
        if (o.positional and o.env.len > 0) return ip.raise(span, "cli.parse: `{s}` is positional, so it cannot read an environment variable", .{key});
        if (o.named and (o.positional or o.short != null)) return ip.raise(span, "cli.parse: `{s}` is named (written name=value), so it cannot also be positional or have a short name", .{key});
        if (switchy(o) and o.named) return ip.raise(span, "cli.parse: `{s}` is a switch, so it cannot be named", .{key});
        if (switchy(o) and o.positional) return ip.raise(span, "cli.parse: `{s}` is a switch, so it cannot be positional", .{key});
        if (switchy(o) and o.choices.len > 0) return ip.raise(span, "cli.parse: `{s}` is a switch, so it cannot have choices", .{key});
        if (o.positional and o.short != null) return ip.raise(span, "cli.parse: `{s}` is positional, so it has no short name", .{key});
        o.label = if (o.positional) std.ascii.allocUpperString(mem.gpa, o.long) catch @panic("out of memory") else if (o.named) mem.print("{s}=", .{o.long}) else mem.print("--{s}", .{o.long});
        if (o.choices.len > 0 and o.default != .null_) {
            const defaults: []const Value = if (o.default == .array) o.default.array.items.items else &.{o.default};
            for (defaults) |d| {
                if (!allowed(o.choices, d)) return ip.raise(span, "cli.parse: the default of `{s}` is not one of its choices", .{key});
            }
        }
        if (o.positional) for (list.items) |other| {
            if (!other.positional) continue;
            if (other.kind == .list) return ip.raise(span, "cli.parse: `{s}` takes all the remaining words, so no positional can follow it", .{other.key});
            if (o.required and !other.required) return ip.raise(span, "cli.parse: required `{s}` cannot follow optional `{s}`", .{ key, other.key });
        };
        for (list.items) |other| {
            if (o.short != null and other.short != null and std.mem.eql(u8, other.short.?, o.short.?)) return ip.raise(span, "cli.parse: -{s} is used twice", .{o.short.?});
            if (std.mem.eql(u8, other.long, o.long)) return ip.raise(span, "cli.parse: --{s} is used twice", .{o.long});
        }
        if (std.mem.eql(u8, o.long, "help") or std.mem.eql(u8, o.long, "debug")) return ip.raise(span, "cli.parse: --{s} is already provided", .{o.long});
        list.append(mem.gpa, o) catch @panic("out of memory");
    }
    return list.items;
}

/// Letters, digits, `-` and `_`: what a name written `name=` can be made of.
fn isWordName(text: []const u8) bool {
    for (text) |c| if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') return false;
    return true;
}

/// A switch is typed with no value after it: it never takes the next word.
fn switchy(o: Option) bool {
    return o.kind == .flag or o.kind == .count;
}

/// Turn a switch on (a flag becomes true; a count goes up by one) or off.
fn setSwitch(out: *value.Map, o: *Option, on: bool) void {
    o.given = true;
    if (o.kind == .count) {
        const now: i64 = if (out.get(o.key)) |v| (if (v == .int) v.int else 0) else 0;
        out.put(o.key, .{ .int = if (on) now + 1 else 0 });
        return;
    }
    out.put(o.key, .{ .bool_ = on });
}

fn allowed(choices: []const Value, v: Value) bool {
    const text = value.toDisplayString(v);
    for (choices) |c| {
        if (std.mem.eql(u8, value.toDisplayString(c), text)) return true;
    }
    return false;
}

/// What --help says after an option's own line of help.
fn notes(o: Option) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(mem.gpa, o.help) catch {};
    if (o.choices.len > 0) {
        out.appendSlice(mem.gpa, " (one of: ") catch {};
        for (o.choices, 0..) |c, i| out.print(mem.gpa, "{s}{s}", .{ if (i > 0) ", " else "", value.toDisplayString(c) }) catch {};
        out.append(mem.gpa, ')') catch {};
    }
    if (o.required) {
        out.appendSlice(mem.gpa, " (required)") catch {};
    } else if (!switchy(o) and o.default != .null_ and !(o.default == .array and o.default.array.items.items.len == 0) and
        !(o.default == .str and o.default.str.len == 0))
    {
        // A default is worth showing only when it says something: none, an empty list and an empty text do not (issue #2).
        out.print(mem.gpa, " (default: {s})", .{value.toDisplayString(o.default)}) catch {};
    }
    if (o.kind == .list and !o.positional) out.appendSlice(mem.gpa, " (may be repeated)") catch {};
    if (o.kind == .count) out.appendSlice(mem.gpa, " (repeat for more)") catch {};
    if (o.env.len > 0) out.print(mem.gpa, " (env: {s})", .{o.env}) catch {};
    return std.mem.trimStart(u8, out.items, " ");
}

fn usageText(opts: []const Option, cmds: []const Command, name: []const u8, about: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var has_positional = false;
    var wide = false; // some short option has two characters: keep the columns aligned
    for (opts) |o| {
        has_positional = has_positional or o.positional;
        if (o.short) |sh| wide = wide or sh.len == 2;
    }
    out.print(mem.gpa, "Usage: {s} [options]{s}", .{ name, if (cmds.len > 0) " COMMAND" else "" }) catch {};
    for (opts) |o| {
        if (o.named) {
            if (o.required) out.print(mem.gpa, " {s}VALUE", .{o.label}) catch {} else out.print(mem.gpa, " [{s}VALUE]", .{o.label}) catch {};
            continue;
        }
        if (!o.positional) continue;
        const many: []const u8 = if (o.kind == .list) "..." else "";
        if (o.required) {
            out.print(mem.gpa, " {s}{s}", .{ o.label, many }) catch {};
        } else {
            out.print(mem.gpa, " [{s}{s}]", .{ o.label, many }) catch {};
        }
    }
    if (!has_positional) out.appendSlice(mem.gpa, " [args...]") catch {};
    out.append(mem.gpa, '\n') catch {};
    if (about.len > 0) out.print(mem.gpa, "\n{s}\n", .{about}) catch {};
    const Row = struct { left: []const u8, right: []const u8 };
    var words: std.ArrayList(Row) = .empty;
    var rows: std.ArrayList(Row) = .empty;
    for (opts) |o| {
        if (o.positional) {
            words.append(mem.gpa, .{ .left = o.label, .right = notes(o) }) catch {};
            continue;
        }
        if (o.named) {
            words.append(mem.gpa, .{ .left = mem.print("{s}VALUE", .{o.label}), .right = notes(o) }) catch {};
            continue;
        }
        const short = if (o.short) |s| mem.print("-{s},{s}", .{ s, if (s.len == 1 and wide) "  " else " " }) else if (wide) "     " else "    ";
        const arg: []const u8 = switch (o.kind) {
            .flag, .count => "",
            .int, .float => " NUMBER",
            .date => " DATE",
            .string, .list => " VALUE",
        };
        rows.append(mem.gpa, .{ .left = mem.print("{s}--{s}{s}", .{ short, o.long, arg }), .right = notes(o) }) catch {};
    }
    var cmd_rows: std.ArrayList(Row) = .empty;
    for (cmds) |c| cmd_rows.append(mem.gpa, .{ .left = c.name, .right = c.help }) catch {};
    rows.append(mem.gpa, .{ .left = if (wide) "-h,  --help" else "-h, --help", .right = "show this help and exit" }) catch {};
    rows.append(mem.gpa, .{ .left = if (wide) "-d,  --debug" else "-d, --debug", .right = "show debug output, if the script has any" }) catch {};
    var width: usize = 0;
    for (words.items) |r| width = @max(width, r.left.len);
    for (rows.items) |r| width = @max(width, r.left.len);
    for (cmd_rows.items) |r| width = @max(width, r.left.len);
    for ([_]struct { title: []const u8, rows: []const Row }{
        .{ .title = "Commands", .rows = cmd_rows.items },
        .{ .title = "Arguments", .rows = words.items },
        .{ .title = "Options", .rows = rows.items },
    }) |section| {
        if (section.rows.len == 0) continue;
        out.print(mem.gpa, "\n{s}:\n", .{section.title}) catch {};
        for (section.rows) |r| {
            out.print(mem.gpa, "  {s}", .{r.left}) catch {};
            if (r.right.len > 0) {
                out.appendNTimes(mem.gpa, ' ', width - r.left.len + 2) catch {};
                out.appendSlice(mem.gpa, r.right) catch {};
            }
            out.append(mem.gpa, '\n') catch {};
        }
    }
    return out.items;
}

/// A mistake by whoever ran the script: say so and exit with status 2.
fn usageError(ip: *Interp, name: []const u8, message: []const u8) Error {
    var shown: std.ArrayList(u8) = .empty;
    source.printable(&shown, message, false);
    sys.write(2, mem.print("{s}: {s}\nTry '{s} --help' for more information.\n", .{ name, shown.items, name }));
    ip.exit_code = 2;
    return error.Exit;
}

fn store(ip: *Interp, out: *value.Map, o: *Option, text: []const u8, name: []const u8) Error!void {
    const v: Value = switch (o.kind) {
        .flag, .count => unreachable,
        .string => str(text),
        .int => .{ .int = std.fmt.parseInt(i64, text, 0) catch return usageError(ip, name, mem.print("{s} needs a whole number, got '{s}'", .{ o.label, text })) },
        .float => .{ .float = std.fmt.parseFloat(f64, text) catch return usageError(ip, name, mem.print("{s} needs a number, got '{s}'", .{ o.label, text })) },
        .date => .{ .datetime = datetime.create(datetime.parse(text) orelse return usageError(ip, name, mem.print("{s} needs a date or time, got '{s}'", .{ o.label, text }))) },
        .list => {
            if (o.choices.len > 0 and !allowed(o.choices, str(text))) return notAllowed(ip, o.*, text, name);
            // The first value given replaces the default list.
            if (!o.given) out.put(o.key, .{ .array = Value.newArray() });
            append(out.get(o.key).?.array, str(text));
            o.given = true;
            return;
        },
    };
    if (o.choices.len > 0 and !allowed(o.choices, v)) return notAllowed(ip, o.*, text, name);
    o.given = true;
    out.put(o.key, v);
}

fn notAllowed(ip: *Interp, o: Option, text: []const u8, name: []const u8) Error {
    var list: std.ArrayList(u8) = .empty;
    for (o.choices, 0..) |c, i| list.print(mem.gpa, "{s}{s}", .{ if (i > 0) ", " else "", value.toDisplayString(c) }) catch {};
    return usageError(ip, name, mem.print("{s} must be one of {s}, got '{s}'", .{ o.label, list.items, text }));
}

/// cli.parse(options, settings = {}): read the script's arguments.
pub fn cliParse(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .map) return ip.raise(span, "cli.parse needs a map of options, got {s}", .{args[0].typeName()});
    var name: []const u8 = std.fs.path.basename(source.get(span.file).name);
    var about: []const u8 = "";
    var argv: []const Value = if (ip.base.lookup("args")) |a| a.value.array.items.items else &.{};
    var commands_setting: ?Value = null;
    if (args.len > 1) {
        if (args[1] != .map) return ip.raise(span, "cli.parse settings must be a map", .{});
        var it = args[1].map.m.iterator();
        while (it.next()) |e| {
            if (std.mem.eql(u8, e.key_ptr.*, "name")) {
                name = try needStr(ip, e.value_ptr.*, span, "cli.parse: the name");
            } else if (std.mem.eql(u8, e.key_ptr.*, "about")) {
                about = try needStr(ip, e.value_ptr.*, span, "cli.parse: the about");
            } else if (std.mem.eql(u8, e.key_ptr.*, "commands")) {
                commands_setting = e.value_ptr.*;
            } else if (std.mem.eql(u8, e.key_ptr.*, "args")) {
                if (e.value_ptr.* != .array) return ip.raise(span, "cli.parse: `args` must be an array", .{});
                argv = e.value_ptr.array.items.items;
            } else return ip.raise(span, "cli.parse: unknown setting `{s}`", .{e.key_ptr.*});
        }
    }
    var opts = try options(ip, args[0].map, span);
    const cmds: []const Command = if (commands_setting) |v| try commandsOf(ip, v, opts, span) else &.{};
    if (cmds.len > 0) for (opts) |o| {
        if (std.mem.eql(u8, o.key, "command")) return ip.raise(span, "cli.parse: `command` is already provided", .{});
    };
    var shown_cmds = cmds;

    const out = Value.newMap();
    if (cmds.len > 0) out.put("command", .null_);
    for (opts) |o| {
        // A list is copied, so appending to it never changes the description.
        out.put(o.key, if (o.kind == .list) value.arrayOf(if (o.default == .array) o.default.array.items.items else &.{}) else o.default);
    }
    out.put("debug", .{ .bool_ = false });
    const rest = Value.newArray();

    var any_named = false;
    var any_positional = false;
    for (opts) |o| {
        any_named = any_named or o.named;
        any_positional = any_positional or o.positional;
    }
    var i: usize = 0;
    var only_args = false;
    while (i < argv.len) : (i += 1) {
        const a = try needStr(ip, argv[i], span, "cli.parse: an argument");
        if (only_args or a.len < 2 or a[0] != '-') {
            if (!only_args and shown_cmds.len > 0) {
                // The first plain word names the command; its options are read from here on.
                const c = for (cmds) |c| {
                    if (std.mem.eql(u8, c.name, a)) break c;
                } else return usageError(ip, name, mem.print("unknown command '{s}' (one of: {s})", .{ a, commandNames(cmds) }));
                const combined = mem.gpa.alloc(Option, opts.len + c.opts.len) catch @panic("out of memory");
                @memcpy(combined[0..opts.len], opts);
                @memcpy(combined[opts.len..], c.opts);
                opts = combined;
                for (c.opts) |o| out.put(o.key, if (o.kind == .list) value.arrayOf(if (o.default == .array) o.default.array.items.items else &.{}) else o.default);
                out.put("command", str(c.name));
                name = mem.print("{s} {s}", .{ name, c.name });
                about = if (c.about.len > 0) c.about else c.help;
                shown_cmds = &.{};
                any_named = false;
                any_positional = false;
                for (opts) |o| {
                    any_named = any_named or o.named;
                    any_positional = any_positional or o.positional;
                }
                continue;
            }
            if (!only_args) if (std.mem.indexOfScalar(u8, a, '=')) |eq| {
                const o = for (opts) |*o| {
                    if (o.named and std.mem.eql(u8, o.long, a[0..eq])) break o;
                } else null;
                if (o) |named| {
                    try store(ip, out, named, a[eq + 1 ..], name);
                    continue;
                }
                // A word that looks like name=value, when names were declared and
                // plain words were not, is a mistyped name rather than an argument.
                if (any_named and !any_positional and eq > 0 and isWordName(a[0..eq])) return usageError(ip, name, mem.print("unknown argument {s}", .{a[0 .. eq + 1]}));
            };
            append(rest, str(a));
            continue;
        }
        if (std.mem.eql(u8, a, "--")) {
            only_args = true;
            continue;
        }
        if (a[1] == '-') {
            const eq = std.mem.indexOfScalar(u8, a, '=');
            const long = a[2 .. eq orelse a.len];
            const given: ?[]const u8 = if (eq) |k| a[k + 1 ..] else null;
            if (std.mem.eql(u8, long, "help") and given == null) {
                sys.write(1, usageText(opts, shown_cmds, name, about));
                ip.exit_code = 0;
                return error.Exit;
            }
            if (std.mem.eql(u8, long, "debug") and given == null) {
                out.put("debug", .{ .bool_ = true });
                continue;
            }
            const o = for (opts) |*o| {
                if (!o.positional and !o.named and std.mem.eql(u8, o.long, long)) break o;
            } else {
                // `--no-color` turns the switch `color` off, unless an option has that very name.
                if (std.mem.startsWith(u8, long, "no-")) {
                    const off = for (opts) |*o| {
                        if (!o.positional and !o.named and switchy(o.*) and std.mem.eql(u8, o.long, long[3..])) break o;
                    } else null;
                    if (off) |o| {
                        if (given != null) return usageError(ip, name, mem.print("--{s} takes no value", .{long}));
                        setSwitch(out, o, false);
                        continue;
                    }
                }
                return usageError(ip, name, mem.print("unknown option --{s}", .{long}));
            };
            if (switchy(o.*)) {
                const on = if (given) |g| blk: {
                    if (std.mem.eql(u8, g, "true")) break :blk true;
                    if (std.mem.eql(u8, g, "false")) break :blk false;
                    return usageError(ip, name, mem.print("--{s} takes no value", .{long}));
                } else true;
                setSwitch(out, o, on);
                continue;
            }
            if (given) |g| {
                try store(ip, out, o, g, name);
            } else {
                if (i + 1 >= argv.len) return usageError(ip, name, mem.print("--{s} needs a value", .{long}));
                i += 1;
                try store(ip, out, o, try needStr(ip, argv[i], span, "cli.parse: an argument"), name);
            }
            continue;
        }
        // `-5` is a number to the script unless -5 is one of its options.
        if (std.ascii.isDigit(a[1])) {
            const known = for (opts) |o| {
                if (o.short) |sh| if (sh[0] == a[1]) break true;
            } else false;
            if (!known) {
                append(rest, str(a));
                continue;
            }
        }
        // A two-character short (`-if`) is the whole word, alone or as `-if=VALUE`;
        // it wins over reading the same letters as two grouped switches.
        if (a.len >= 3) {
            const eq = std.mem.indexOfScalarPos(u8, a, 1, '=');
            const word = a[1 .. eq orelse a.len];
            const two = for (opts) |*o| {
                if (o.short) |sh| if (sh.len == 2 and std.mem.eql(u8, sh, word)) break o;
            } else null;
            if (two) |o| {
                const given: ?[]const u8 = if (eq) |k| a[k + 1 ..] else null;
                if (switchy(o.*)) {
                    const on = if (given) |g| blk: {
                        if (std.mem.eql(u8, g, "true")) break :blk true;
                        if (std.mem.eql(u8, g, "false")) break :blk false;
                        return usageError(ip, name, mem.print("-{s} takes no value", .{word}));
                    } else true;
                    setSwitch(out, o, on);
                } else if (given) |g| {
                    try store(ip, out, o, g, name);
                } else {
                    if (i + 1 >= argv.len) return usageError(ip, name, mem.print("-{s} needs a value", .{word}));
                    i += 1;
                    try store(ip, out, o, try needStr(ip, argv[i], span, "cli.parse: an argument"), name);
                }
                continue;
            }
        }
        var k: usize = 1;
        while (k < a.len) : (k += 1) {
            const c = a[k];
            if (c == 'h') {
                sys.write(1, usageText(opts, shown_cmds, name, about));
                ip.exit_code = 0;
                return error.Exit;
            }
            if (c == 'd') {
                out.put("debug", .{ .bool_ = true });
                continue;
            }
            const o = for (opts) |*o| {
                if (o.short) |sh| if (sh.len == 1 and sh[0] == c) break o;
            } else return usageError(ip, name, mem.print("unknown option -{s}", .{a[k..][0..chars.charLen(a, k)]}));
            if (switchy(o.*)) {
                setSwitch(out, o, true);
                continue;
            }
            if (k + 1 < a.len) {
                try store(ip, out, o, a[k + 1 ..], name);
            } else {
                if (i + 1 >= argv.len) return usageError(ip, name, mem.print("-{c} needs a value", .{c}));
                i += 1;
                try store(ip, out, o, try needStr(ip, argv[i], span, "cli.parse: an argument"), name);
            }
            break;
        }
    }
    if (shown_cmds.len > 0) return usageError(ip, name, mem.print("a command is needed (one of: {s})", .{commandNames(cmds)}));
    // What was not typed may come from the environment: typed beats the
    // environment, which beats the default.
    for (opts) |*o| {
        if (o.given or o.env.len == 0) continue;
        const v = ip.env_map.get(o.env) orelse continue;
        if (v != .str or v.str.len == 0) continue;
        if (switchy(o.*)) {
            if (std.mem.eql(u8, v.str, "true") or std.mem.eql(u8, v.str, "1")) {
                setSwitch(out, o, true);
            } else if (std.mem.eql(u8, v.str, "false") or std.mem.eql(u8, v.str, "0")) {
                setSwitch(out, o, false);
            } else if (o.kind == .count) {
                const n = std.fmt.parseInt(i64, v.str, 10) catch return usageError(ip, name, mem.print("{s} (from {s}) needs a whole number, got '{s}'", .{ o.label, o.env, v.str }));
                o.given = true;
                out.put(o.key, .{ .int = @max(n, 0) });
            } else return usageError(ip, name, mem.print("{s} (from {s}) is true or false, got '{s}'", .{ o.label, o.env, v.str }));
            continue;
        }
        // Messages name the variable too, since nobody typed this value.
        const label = o.label;
        o.label = mem.print("{s} (from {s})", .{ label, o.env });
        try store(ip, out, o, v.str, name);
        o.label = label;
    }
    // Hand the plain words to the positionals, in the order they were declared.
    var has_positional = false;
    var taken: usize = 0;
    for (opts) |*o| {
        if (!o.positional) continue;
        has_positional = true;
        while (taken < rest.items.items.len) {
            try store(ip, out, o, try needStr(ip, rest.items.items[taken], span, "cli.parse: an argument"), name);
            taken += 1;
            if (o.kind != .list) break;
        }
    }
    if (has_positional and taken < rest.items.items.len) {
        return usageError(ip, name, mem.print("unexpected argument '{s}'", .{try needStr(ip, rest.items.items[taken], span, "cli.parse: an argument")}));
    }
    for (opts) |o| {
        if (o.required and !o.given) return usageError(ip, name, mem.print("{s} is required", .{o.label}));
    }
    out.put("args", .{ .array = if (has_positional) Value.newArray() else rest });
    return .{ .map = out };
}
