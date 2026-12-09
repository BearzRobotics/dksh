// SPDX-License-Identifier: GPL-2.0-or-later
//! Process-wide allocator. It is garbage collected (see gc.zig, which also
//! explains how this differs from the reference counting sketched in SPEC 5.3),
//! so nothing is ever freed by hand.

const std = @import("std");
const gc = @import("gc.zig");

pub const gpa: std.mem.Allocator = gc.allocator;

pub fn dupe(s: []const u8) []const u8 {
    return gpa.dupe(u8, s) catch @panic("out of memory");
}

pub fn print(comptime fmt: []const u8, args: anytype) []u8 {
    return std.fmt.allocPrint(gpa, fmt, args) catch @panic("out of memory");
}

/// Long strings that `join` made with room to spare. Being globals, they are
/// roots, so a buffer is not freed and reused while it is listed here.
var growing: [8]struct { buf: []u8 = &.{}, used: usize = 0 } = @splat(.{});
var growing_next: usize = 0;

/// `a` followed by `b`, as `+` on strings gives it. Strings never change, but
/// when `a` is the whole of what a buffer holds, `b` can go into the room after
/// it: `s += x` in a loop then does not copy `s` every time.
pub fn join(a: []const u8, b: []const u8) []const u8 {
    const len = a.len + b.len;
    if (b.len == 0) return a;
    for (&growing) |*g| {
        if (g.used == a.len and g.buf.ptr == a.ptr and len <= g.buf.len) {
            @memcpy(g.buf[a.len..len], b);
            g.used = len;
            return g.buf[0..len];
        }
    }
    const long = len >= 1024;
    const buf = gpa.alloc(u8, if (long) len +| len / 2 else len) catch @panic("out of memory");
    @memcpy(buf[0..a.len], a);
    @memcpy(buf[a.len..len], b);
    if (long) {
        // Take over the entry of the string being extended, if it has one.
        const slot = for (&growing, 0..) |g, i| {
            if (g.used == a.len and g.buf.ptr == a.ptr) break i;
        } else blk: {
            growing_next = (growing_next + 1) % growing.len;
            break :blk growing_next;
        };
        growing[slot] = .{ .buf = buf, .used = len };
    }
    return buf[0..len];
}

test "join extends in place without changing earlier strings" {
    const base = join(&@as([2000]u8, @splat('x')), "a");
    const one = join(base, "b");
    const two = join(one, "c");
    try std.testing.expect(two.ptr == one.ptr);
    const other = join(one, "d"); // `one` is no longer the end of its buffer
    try std.testing.expectEqual(@as(u8, 'c'), two[two.len - 1]);
    try std.testing.expectEqual(@as(u8, 'd'), other[other.len - 1]);
    try std.testing.expectEqual(one.len + 1, other.len);
}
