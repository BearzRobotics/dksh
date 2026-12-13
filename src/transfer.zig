// SPDX-License-Identifier: GPL-2.0-or-later
//! Carrying a value from a `subshell` back to the shell that forked it. The
//! child writes bytes the parent reads after waiting. Both are one process
//! image, so an enum declared before the fork can be named by its address.

const std = @import("std");
const mem = @import("mem.zig");
const value = @import("value.zig");
const datetime = @import("datetime.zig");

const Value = value.Value;

const max_depth = 1000;

pub const Encoder = struct {
    out: std.ArrayList(u8) = .empty,
    /// Enums with this serial or a later one were declared in the child.
    first_new_enum: u64,
    /// Why the value cannot be sent.
    problem: []const u8 = "",

    fn byte(e: *Encoder, b: u8) void {
        e.out.append(mem.gpa, b) catch @panic("out of memory");
    }
    fn raw(e: *Encoder, bytes: []const u8) void {
        e.out.appendSlice(mem.gpa, bytes) catch @panic("out of memory");
    }
    fn num(e: *Encoder, n: u64) void {
        e.raw(std.mem.asBytes(&n));
    }
    fn text(e: *Encoder, s: []const u8) void {
        e.num(s.len);
        e.raw(s);
    }

    fn refuse(e: *Encoder, why: []const u8) bool {
        e.problem = why;
        return false;
    }

    /// False when `v` holds something that cannot cross; `problem` says what.
    pub fn put(e: *Encoder, v: Value, depth: u32) bool {
        if (depth > max_depth) return e.refuse("a value that holds itself, or is nested too deeply, cannot leave a subshell");
        switch (v) {
            .null_ => e.byte('n'),
            .bool_ => |b| e.byte(if (b) 't' else 'f'),
            .int => |n| {
                e.byte('i');
                e.num(@bitCast(n));
            },
            .float => |n| {
                e.byte('d');
                e.num(@bitCast(n));
            },
            .str => |s| {
                e.byte('s');
                e.text(s);
            },
            .array => |a| {
                e.byte('a');
                // What a table of these records would show.
                if (a.columns) |names| {
                    e.num(names.len + 1);
                    for (names) |n| e.text(n);
                } else e.num(0);
                if (a.path_key) |k| {
                    e.byte(1);
                    e.text(k);
                } else e.byte(0);
                const units = a.units orelse &.{};
                e.num(units.len);
                for (units) |u| {
                    e.text(u.name);
                    e.byte(@backingInt(u.unit));
                }
                e.num(a.items.items.len);
                for (a.items.items) |item| if (!e.put(item, depth + 1)) return false;
            },
            .map => |m| {
                e.byte('m');
                e.num(m.m.count());
                for (m.m.keys(), m.m.values()) |k, item| {
                    e.text(k);
                    if (!e.put(item, depth + 1)) return false;
                }
            },
            .datetime => |d| {
                e.byte('T');
                e.raw(std.mem.asBytes(d));
            },
            .enum_value => |m| {
                if (m.owner.serial >= e.first_new_enum) return e.refuse("an enum declared inside a subshell cannot leave it");
                e.byte('e');
                e.num(@intFromPtr(m));
            },
            .seq => return e.refuse("a sequence cannot leave a subshell; return `list.collect(...)` of it"),
            .func, .native, .bound => return e.refuse("a function cannot leave a subshell; only data can"),
            else => return e.refuse(mem.print("a {s} cannot leave a subshell; only data can", .{v.typeName()})),
        }
        return true;
    }
};

/// Reads what `Encoder` wrote. The bytes come from our own child, but a child
/// that was killed while writing leaves them cut short.
pub const Decoder = struct {
    data: []const u8,
    pos: usize = 0,

    fn take(d: *Decoder, n: usize) ?[]const u8 {
        if (n > d.data.len - d.pos) return null;
        defer d.pos += n;
        return d.data[d.pos..][0..n];
    }
    fn byte(d: *Decoder) ?u8 {
        return (d.take(1) orelse return null)[0];
    }
    fn num(d: *Decoder) ?u64 {
        return std.mem.bytesToValue(u64, (d.take(8) orelse return null)[0..8]);
    }
    fn text(d: *Decoder) ?[]const u8 {
        const n = d.num() orelse return null;
        return mem.dupe(d.take(n) orelse return null);
    }

    pub fn get(d: *Decoder) ?Value {
        switch (d.byte() orelse return null) {
            'n' => return .null_,
            't' => return .{ .bool_ = true },
            'f' => return .{ .bool_ = false },
            'i' => return .{ .int = @bitCast(d.num() orelse return null) },
            'd' => return .{ .float = @bitCast(d.num() orelse return null) },
            's' => return .{ .str = d.text() orelse return null },
            'a' => {
                const a = Value.newArray();
                const columns = d.num() orelse return null;
                if (columns > 0) {
                    const names = mem.gpa.alloc([]const u8, columns - 1) catch @panic("out of memory");
                    for (names) |*n| n.* = d.text() orelse return null;
                    a.columns = names;
                }
                if ((d.byte() orelse return null) == 1) a.path_key = d.text() orelse return null;
                const count = d.num() orelse return null;
                if (count > 0) {
                    const units = mem.gpa.alloc(value.FieldUnit, count) catch @panic("out of memory");
                    for (units) |*u| {
                        const name = d.text() orelse return null;
                        u.* = .{ .name = name, .unit = @fromBackingInt(@intCast(d.byte() orelse return null)) };
                    }
                    a.units = units;
                }
                var left = d.num() orelse return null;
                while (left > 0) : (left -= 1) {
                    a.items.append(mem.gpa, d.get() orelse return null) catch @panic("out of memory");
                }
                return .{ .array = a };
            },
            'm' => {
                const m = Value.newMap();
                var left = d.num() orelse return null;
                while (left > 0) : (left -= 1) {
                    const key = d.text() orelse return null;
                    m.put(key, d.get() orelse return null);
                }
                return .{ .map = m };
            },
            'T' => {
                const bytes = d.take(@sizeOf(datetime.DateTime)) orelse return null;
                const out = mem.gpa.create(datetime.DateTime) catch @panic("out of memory");
                @memcpy(std.mem.asBytes(out), bytes);
                return .{ .datetime = out };
            },
            'e' => {
                const at = d.num() orelse return null;
                return .{ .enum_value = @ptrFromInt(at) };
            },
            else => return null,
        }
    }
};
