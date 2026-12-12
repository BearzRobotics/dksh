// SPDX-License-Identifier: GPL-2.0-or-later
//! More stages for lists and records: `drop`, `takeWhile`, `skipWhile`,
//! `chunks`, `window`, `upsert`, `transpose`, `join`, `items`, `find`, `union`,
//! `intersect` and `except`. They work on the whole list (a sequence is read to
//! its end first), which is what they need: most look at more than one item.

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const value = @import("value.zig");
const stages = @import("stages.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;

pub const names = [_][]const u8{ "drop", "takeWhile", "skipWhile", "chunks", "window", "upsert", "transpose", "join", "items", "find", "union", "intersect", "except" };

pub fn has(name: []const u8) bool {
    for (names) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

fn oom() noreturn {
    @panic("out of memory");
}

fn push(a: *value.Array, v: Value) void {
    a.items.append(mem.gpa, v) catch oom();
}

/// A record as a new map: a record may be a map or an object.
fn copyRecord(ip: *Interp, who: []const u8, item: Value, span: Span) Error!*value.Map {
    const m = Value.newMap();
    switch (item) {
        .map => |src| {
            var it = src.m.iterator();
            while (it.next()) |e| m.put(e.key_ptr.*, e.value_ptr.*);
        },
        .object => |o| {
            var it = o.fields.iterator();
            while (it.next()) |e| m.put(e.key_ptr.*, e.value_ptr.*);
        },
        else => return ip.raise(span, "{s} needs records, got {s}", .{ who, item.typeName() }),
    }
    return m;
}

fn condition(ip: *Interp, f: Value, item: Value, span: Span) Error!bool {
    const r = try ip.callValue(f, &.{item}, span);
    if (r != .bool_) {
        const e = ip.raise(span, "the condition must be true or false, got {s}", .{r.typeName()});
        if (f == .func) stages.explain(ip, f.func.decl, item);
        return e;
    }
    return r.bool_;
}

fn contains(list: []const Value, v: Value) bool {
    for (list) |x| if (value.equal(x, v)) return true;
    return false;
}

fn otherList(ip: *Interp, who: []const u8, v: Value, span: Span) Error!*value.Array {
    if (v != .array and v != .seq) return ip.raise(span, "{s} takes a list, got {s}", .{ who, v.typeName() });
    return stages.itemsOf(ip, v, span, who);
}

pub fn run(ip: *Interp, name: []const u8, input: Value, args: []const Value, span: Span) Error!Value {
    const Name = enum { drop, takeWhile, skipWhile, chunks, window, upsert, transpose, join, items, find, union_, intersect, except };
    const which: Name = if (std.mem.eql(u8, name, "union")) .union_ else std.meta.stringToEnum(Name, name).?;
    switch (which) {
        .items => {
            try stages.arity(ip, name, args, 0, 0, "()", span);
            if (!stages.isRecord(input)) return ip.raise(span, "items takes one record, got {s}", .{input.typeName()});
            const out = Value.newArray();
            const rec = try copyRecord(ip, name, input, span);
            var it = rec.m.iterator();
            while (it.next()) |e| {
                const m = Value.newMap();
                m.put("key", .{ .str = e.key_ptr.* });
                m.put("value", e.value_ptr.*);
                push(out, .{ .map = m });
            }
            return .{ .array = out };
        },
        .upsert => {
            try stages.arity(ip, name, args, 2, 2, "(\"field\", value or fn)", span);
            const field = try stages.fieldName(ip, name, args[0], span);
            if (stages.isRecord(input)) return try upsertOne(ip, field, args[1], input, span);
            const in = try stages.itemsOf(ip, input, span, name);
            const out = stages.listLike(in);
            for (in.items.items) |item| push(out, try upsertOne(ip, field, args[1], item, span));
            return .{ .array = out };
        },
        .transpose => {
            try stages.arity(ip, name, args, 0, 0, "()", span);
            if (stages.isRecord(input)) return columnsToRows(ip, input, span);
            return rowsToColumns(ip, try stages.itemsOf(ip, input, span, name), span);
        },
        else => {},
    }
    const in = try stages.itemsOf(ip, input, span, name);
    const all = in.items.items;
    switch (which) {
        .drop => {
            const n = try stages.countArg(ip, name, args, span);
            const out = stages.listLike(in);
            for (all[0 .. all.len - @min(n, all.len)]) |x| push(out, x);
            return .{ .array = out };
        },
        .takeWhile, .skipWhile => {
            try stages.arity(ip, name, args, 1, 1, "(.field == value)", span);
            try stages.needCall(ip, args[0], span);
            const out = stages.listLike(in);
            const take = which == .takeWhile;
            var at: usize = 0;
            while (at < all.len and try condition(ip, args[0], all[at], span)) : (at += 1) {
                if (take) push(out, all[at]);
            }
            if (!take) for (all[at..]) |x| push(out, x);
            return .{ .array = out };
        },
        .chunks, .window => {
            try stages.arity(ip, name, args, 1, 1, "(n)", span);
            if (args[0] != .int or args[0].int < 1) return ip.raise(span, "{s} takes a size of 1 or more", .{name});
            const n: usize = @intCast(args[0].int);
            const out = Value.newArray();
            if (which == .chunks) {
                var i: usize = 0;
                while (i < all.len) : (i += n) {
                    const c = Value.newArray();
                    c.items.appendSlice(mem.gpa, all[i..@min(i + n, all.len)]) catch oom();
                    push(out, .{ .array = c });
                }
            } else if (all.len >= n) {
                for (0..all.len - n + 1) |i| {
                    const c = Value.newArray();
                    c.items.appendSlice(mem.gpa, all[i .. i + n]) catch oom();
                    push(out, .{ .array = c });
                }
            }
            return .{ .array = out };
        },
        .find => {
            try stages.arity(ip, name, args, 1, 1, "(\"text\")", span);
            if (args[0] != .str or args[0].str.len == 0) return ip.raise(span, "find takes the text to look for", .{});
            const out = stages.listLike(in);
            for (all) |item| {
                if (hits(ip, item, args[0].str)) push(out, item);
            }
            return .{ .array = out };
        },
        .union_, .intersect, .except => {
            try stages.arity(ip, name, args, 1, 1, "(list)", span);
            const other = (try otherList(ip, name, args[0], span)).items.items;
            const out = stages.listLike(in);
            for (all) |x| {
                const keep = switch (which) {
                    .intersect => contains(other, x),
                    .except => !contains(other, x),
                    else => true,
                };
                if (keep and !contains(out.items.items, x)) push(out, x);
            }
            if (which == .union_) for (other) |x| {
                if (!contains(out.items.items, x)) push(out, x);
            };
            return .{ .array = out };
        },
        .join => return join(ip, in, args, span),
        else => unreachable,
    }
}

/// Does a record, or a plain item, show the text anywhere (ignoring case)?
fn hits(ip: *Interp, item: Value, text: []const u8) bool {
    _ = ip;
    switch (item) {
        .map => |m| {
            var it = m.m.iterator();
            while (it.next()) |e| if (textHas(value.toDisplayString(e.value_ptr.*), text)) return true;
            return false;
        },
        .object => |o| {
            var it = o.fields.iterator();
            while (it.next()) |e| if (textHas(value.toDisplayString(e.value_ptr.*), text)) return true;
            return false;
        },
        else => return textHas(value.toDisplayString(item), text),
    }
}

fn textHas(hay: []const u8, needle: []const u8) bool {
    if (needle.len > hay.len) return false;
    var i: usize = 0;
    while (i + needle.len <= hay.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(hay[i .. i + needle.len], needle)) return true;
    }
    return false;
}

fn upsertOne(ip: *Interp, field: []const u8, v: Value, item: Value, span: Span) Error!Value {
    const m = try copyRecord(ip, "upsert", item, span);
    m.put(field, if (stages.isCall(v)) try ip.callValue(v, &.{item}, span) else v);
    return .{ .map = m };
}

/// A list of records as a record of lists: `[{a: 1}, {a: 2}]` is `{a: [1, 2]}`.
fn rowsToColumns(ip: *Interp, in: *value.Array, span: Span) Error!Value {
    const out = Value.newMap();
    var keys: std.ArrayList([]const u8) = .empty;
    for (in.items.items) |item| {
        if (!stages.isRecord(item)) return ip.raise(span, "transpose takes records, got {s}", .{item.typeName()});
        const m = try copyRecord(ip, "transpose", item, span);
        for (m.m.keys()) |k| {
            var seen = false;
            for (keys.items) |x| if (std.mem.eql(u8, x, k)) {
                seen = true;
            };
            if (!seen) keys.append(mem.gpa, k) catch oom();
        }
    }
    for (keys.items) |k| {
        const col = Value.newArray();
        for (in.items.items) |item| {
            const m = try copyRecord(ip, "transpose", item, span);
            push(col, m.get(k) orelse .null_);
        }
        out.put(k, .{ .array = col });
    }
    return .{ .map = out };
}

/// A record of lists as a list of records, the other way round.
fn columnsToRows(ip: *Interp, input: Value, span: Span) Error!Value {
    const rec = try copyRecord(ip, "transpose", input, span);
    var n: ?usize = null;
    for (rec.m.values()) |col| {
        if (col != .array) return ip.raise(span, "transpose on a record needs a list in every field, got {s}", .{col.typeName()});
        if (n != null and n.? != col.array.items.items.len) return ip.raise(span, "transpose: the lists are not all as long", .{});
        n = col.array.items.items.len;
    }
    const out = Value.newArray();
    for (0..n orelse 0) |i| {
        const m = Value.newMap();
        for (rec.m.keys(), rec.m.values()) |k, col| m.put(k, col.array.items.items[i]);
        push(out, .{ .map = m });
    }
    return .{ .array = out };
}

/// `join(other, .key)` or `join(other, .left, .right)`, with `{left: true}` last
/// to keep the rows that have no partner. A field in both records keeps the left
/// value; the right one is named `field_right`. Every row of the left list is
/// compared with every row of the right: for lists of thousands, not millions.
fn join(ip: *Interp, left: *value.Array, args: []const Value, span: Span) Error!Value {
    var rest = args;
    var keep_left = false;
    if (rest.len > 0 and rest[rest.len - 1] == .map) {
        const o = rest[rest.len - 1].map;
        var it = o.m.iterator();
        while (it.next()) |e| {
            if (!std.mem.eql(u8, e.key_ptr.*, "left")) return ip.raise(span, "join: unknown option {s}; the option is left", .{e.key_ptr.*});
            if (e.value_ptr.* != .bool_) return ip.raise(span, "join: left is true or false", .{});
            keep_left = e.value_ptr.bool_;
        }
        rest = rest[0 .. rest.len - 1];
    }
    if (rest.len < 2 or rest.len > 3) return ip.raise(span, "usage: join(other, .key) or join(other, .leftKey, .rightKey), and {{left: true}} to keep unmatched rows", .{});
    const right = (try otherList(ip, "join", rest[0], span)).items.items;
    const lk = try stages.fieldName(ip, "join", rest[1], span);
    const rk = if (rest.len == 3) try stages.fieldName(ip, "join", rest[2], span) else lk;
    const out = Value.newArray();
    for (left.items.items) |l| {
        const lv = try stages.keyOf(ip, "join", .{ .str = lk }, l, span);
        var matched = false;
        for (right) |r| {
            const rv = try stages.keyOf(ip, "join", .{ .str = rk }, r, span);
            if (lv == .null_ or !value.equal(lv, rv)) continue;
            matched = true;
            const m = try copyRecord(ip, "join", l, span);
            const rm = try copyRecord(ip, "join", r, span);
            for (rm.m.keys(), rm.m.values()) |k, v| {
                if (m.get(k) == null) {
                    m.put(k, v);
                } else if (!(std.mem.eql(u8, k, rk) and std.mem.eql(u8, k, lk))) {
                    m.put(mem.print("{s}_right", .{k}), v);
                }
            }
            push(out, .{ .map = m });
        }
        if (!matched and keep_left) push(out, l);
    }
    return .{ .array = out };
}
