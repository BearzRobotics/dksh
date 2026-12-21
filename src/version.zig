// SPDX-License-Identifier: GPL-2.0-or-later
//! dksh's own version for a script: `sys.version()` says what runs, `sys.requires(v)` ends the script with a
//! clear error when what runs is older than `v`. Versions are written `MAJOR.MINOR.PATCH` with an optional
//! pre-release after a dash (`0.16.0-alpha.5`, `0.16.0-rc.1`) and ordered as semantic versioning orders them:
//! a pre-release comes before its release, and its dot-separated parts are compared one by one, numbers as
//! numbers (and before words), words by their letters.
//! See docs/decisions/0009-version.md.

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const value = @import("value.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;

pub const Version = struct {
    major: u32,
    minor: u32,
    patch: u32,
    /// The text after the dash, or "".
    pre: []const u8,
};

/// Parse `1.2.3` or `1.2.3-pre.1`; null for anything else (no `v` prefix, no missing parts, no build suffix).
pub fn parse(text: []const u8) ?Version {
    const dash = std.mem.indexOfScalar(u8, text, '-');
    const core = if (dash) |d| text[0..d] else text;
    const pre = if (dash) |d| text[d + 1 ..] else "";
    if (dash != null and pre.len == 0) return null;
    var nums: [3]u32 = undefined;
    var it = std.mem.splitScalar(u8, core, '.');
    var n: usize = 0;
    while (it.next()) |part| : (n += 1) {
        if (n == 3 or part.len == 0 or part.len > 9) return null;
        for (part) |c| if (c < '0' or c > '9') return null;
        if (part.len > 1 and part[0] == '0') return null;
        nums[n] = std.fmt.parseInt(u32, part, 10) catch return null;
    }
    if (n != 3) return null;
    var pit = std.mem.splitScalar(u8, pre, '.');
    while (pre.len > 0) {
        const part = pit.next() orelse break;
        if (part.len == 0) return null;
        for (part) |c| if (!std.ascii.isAlphanumeric(c) and c != '-') return null;
    }
    return .{ .major = nums[0], .minor = nums[1], .patch = nums[2], .pre = pre };
}

fn isNumber(s: []const u8) bool {
    for (s) |c| if (c < '0' or c > '9') return false;
    return s.len > 0;
}

/// Order of two pre-release texts ("" is no pre-release, which is the later one).
fn comparePre(a: []const u8, b: []const u8) std.math.Order {
    if (a.len == 0 and b.len == 0) return .eq;
    if (a.len == 0) return .gt;
    if (b.len == 0) return .lt;
    var ai = std.mem.splitScalar(u8, a, '.');
    var bi = std.mem.splitScalar(u8, b, '.');
    while (true) {
        const x = ai.next();
        const y = bi.next();
        if (x == null and y == null) return .eq;
        if (x == null) return .lt;
        if (y == null) return .gt;
        const xn = isNumber(x.?);
        const yn = isNumber(y.?);
        const o: std.math.Order = if (xn and yn) blk: {
            // Equal length numbers compare as text, a longer one is the larger (no overflow for long ones).
            if (x.?.len != y.?.len) break :blk std.math.order(x.?.len, y.?.len);
            break :blk std.mem.order(u8, x.?, y.?);
        } else if (xn) .lt else if (yn) .gt else std.mem.order(u8, x.?, y.?);
        if (o != .eq) return o;
    }
}

pub fn compare(a: Version, b: Version) std.math.Order {
    if (a.major != b.major) return std.math.order(a.major, b.major);
    if (a.minor != b.minor) return std.math.order(a.minor, b.minor);
    if (a.patch != b.patch) return std.math.order(a.patch, b.patch);
    return comparePre(a.pre, b.pre);
}

fn running() Version {
    return parse(@import("build_options").version).?;
}

/// sys.version(): {major, minor, patch, pre, text}; `pre` is null for a release.
pub fn get(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = ip;
    _ = args;
    _ = span;
    const v = running();
    const m = Value.newMap();
    m.put("major", .{ .int = v.major });
    m.put("minor", .{ .int = v.minor });
    m.put("patch", .{ .int = v.patch });
    m.put("pre", if (v.pre.len > 0) Value{ .str = v.pre } else .null_);
    m.put("text", .{ .str = @import("build_options").version });
    return .{ .map = m };
}

/// sys.requires(version): nothing when dksh is that version or newer, else an error that says both.
pub fn requires(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .str) return ip.raise(span, "sys.requires needs a version as a string, such as \"0.16.0\", got {s}", .{args[0].typeName()});
    const want = parse(args[0].str) orelse
        return ip.raise(span, "sys.requires: \"{s}\" is not a version; write MAJOR.MINOR.PATCH, with -pre.release after it if needed, such as \"1.2.3-rc.1\"", .{args[0].str});
    if (compare(running(), want) == .lt) {
        return ip.raise(span, "this script needs dksh {s} or newer, this is dksh {s}", .{ args[0].str, @import("build_options").version });
    }
    return .null_;
}

test "versions parse and order as semantic versions do" {
    const t = std.testing;
    try t.expect(parse("0.16.0-alpha.5") != null);
    try t.expect(parse("1.0.0") != null);
    for ([_][]const u8{ "", "1", "1.2", "1.2.3.4", "v1.2.3", "1.2.3-", "01.2.3", "1.2.x", "1.2.3+b", "1.2.3-a..b", "-1.2.3", "1.2.3 " }) |bad| {
        try t.expect(parse(bad) == null);
    }
    // The order of the semver specification, one after the other.
    const ordered = [_][]const u8{ "1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta", "1.0.0-beta", "1.0.0-beta.2", "1.0.0-beta.11", "1.0.0-rc.1", "1.0.0", "1.0.1", "1.1.0", "2.0.0", "10.0.0" };
    for (ordered[0 .. ordered.len - 1], ordered[1..]) |lo, hi| {
        try t.expectEqual(std.math.Order.lt, compare(parse(lo).?, parse(hi).?));
        try t.expectEqual(std.math.Order.gt, compare(parse(hi).?, parse(lo).?));
    }
    try t.expectEqual(std.math.Order.eq, compare(parse("0.16.0-alpha.5").?, parse("0.16.0-alpha.5").?));
    try t.expectEqual(std.math.Order.lt, compare(parse("0.16.0-alpha.5").?, parse("0.16.0-alpha.10").?));
    try t.expectEqual(std.math.Order.lt, compare(parse("0.16.0-alpha.5").?, parse("0.16.0-rc.1").?));
}

test "the running version parses" {
    try std.testing.expect(parse(@import("build_options").version) != null);
}
