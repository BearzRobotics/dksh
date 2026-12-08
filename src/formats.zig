// SPDX-License-Identifier: GPL-2.0-or-later
//! The data format groups, `json` and `toml`: parse, stringify, load, save.

const std = @import("std");
const toml = @import("toml_zig");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const chars = @import("text.zig");
const value = @import("value.zig");
const json = @import("json.zig");
const datetime = @import("datetime.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;

/// Tables and arrays inside one another, when turning dksh values into TOML.
/// It also stops a value that contains itself.
const max_depth = 64;

fn needStr(ip: *Interp, v: Value, span: Span, what: []const u8) Error![]const u8 {
    if (v != .str) return ip.raise(span, "{s} must be a string, got {s}", .{ what, v.typeName() });
    return v.str;
}

fn oom() noreturn {
    @panic("out of memory");
}

fn readText(ip: *Interp, path: []const u8, span: Span) Error![]const u8 {
    return sys.readFile(mem.gpa, path) catch ip.raiseFile(span, path, "cannot read {s}: {s}", .{ path, sys.errnoText() });
}

fn writeText(ip: *Interp, path: []const u8, data: []const u8, span: Span) Error!void {
    sys.writeAtomic(mem.gpa, path, data) catch return ip.raiseFile(span, path, "cannot write {s}: {s}", .{ path, sys.errnoText() });
}

// -------------------------------------------------------------------- JSON

fn fromJson(ip: *Interp, text: []const u8, span: Span, what: []const u8) Error!Value {
    var failure: json.Failure = undefined;
    return json.parse(text, &failure) orelse ip.raise(span, "invalid JSON{s} at character {d}: {s}", .{ what, chars.scan(text[0..@min(failure.offset, text.len)]), failure.message });
}

pub fn jsonParse(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return fromJson(ip, try needStr(ip, args[0], span, "argument"), span, "");
}

fn indentArg(ip: *Interp, args: []const Value, at: usize, default: usize, span: Span) Error!usize {
    if (args.len <= at) return default;
    if (args[at] != .int) return ip.raise(span, "indent must be an int, got {s}", .{args[at].typeName()});
    const n = args[at].int;
    if (n < 0 or n > 16) return ip.raise(span, "indent must be between 0 and 16", .{});
    return @intCast(n);
}

fn toJson(ip: *Interp, v: Value, indent: usize, span: Span) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    if (json.stringify(&out, v, indent, 0)) |bad| return ip.raise(span, "cannot convert {s} to JSON", .{bad});
    return out.items;
}

/// json.stringify(v, indent = 0): compact when indent is 0, else pretty-printed.
pub fn jsonStringify(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return .{ .str = try toJson(ip, args[0], try indentArg(ip, args, 1, 0, span), span) };
}

pub fn jsonLoad(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], span, "path");
    return fromJson(ip, try readText(ip, path, span), span, mem.print(" in {s}", .{path}));
}

/// json.save(path, v, indent = 2): the file is replaced as a whole.
pub fn jsonSave(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], span, "path");
    const text = try toJson(ip, args[1], try indentArg(ip, args, 2, 2, span), span);
    try writeText(ip, path, mem.print("{s}\n", .{text}), span);
    return .null_;
}

// -------------------------------------------------------------------- TOML

fn parseDocument(ip: *Interp, text: []const u8, span: Span, what: []const u8) Error!toml.Document {
    var diag: toml.Diagnostic = .{};
    return toml.Document.parse(mem.gpa, text, .{}, &diag) catch
        ip.raise(span, "invalid TOML{s} at line {d}, column {d}: {s}", .{ what, diag.line, diag.column, diag.message });
}

fn fromToml(v: toml.Value) Value {
    return switch (v) {
        .string => |s| .{ .str = mem.dupe(s) },
        .integer => |i| .{ .int = i },
        .float => |f| .{ .float = f },
        .boolean => |b| .{ .bool_ = b },
        .datetime => |d| .{ .datetime = datetime.create(fromTomlTime(d)) },
        .array => |a| blk: {
            const out = Value.newArray();
            for (a.items.items) |item| out.items.append(mem.gpa, fromToml(item)) catch oom();
            break :blk .{ .array = out };
        },
        .table => |t| fromTable(t),
    };
}

fn fromTable(t: *const toml.Table) Value {
    const out = Value.newMap();
    for (t.entries.keys(), t.entries.values()) |k, v| out.put(mem.dupe(k), fromToml(v));
    return .{ .map = out };
}

fn fromTomlTime(t: toml.Datetime) datetime.DateTime {
    var d: datetime.DateTime = .{ .kind = if (t.offset_minutes != null) .zoned else if (t.date == null) .clock else if (t.time == null) .date else .local };
    if (t.date) |x| {
        d.year = x.year;
        d.month = x.month;
        d.day = x.day;
    }
    if (t.time) |x| {
        d.hour = x.hour;
        d.minute = x.minute;
        d.second = x.second;
        d.nanosecond = x.nanosecond;
    }
    d.offset = t.offset_minutes orelse 0;
    return d;
}

fn toTomlTime(d: datetime.DateTime) toml.Datetime {
    return .{
        .date = if (d.hasDate()) .{ .year = d.year, .month = d.month, .day = d.day } else null,
        .time = if (d.hasTime()) .{ .hour = d.hour, .minute = d.minute, .second = d.second, .nanosecond = d.nanosecond } else null,
        .offset_minutes = if (d.kind == .zoned) d.offset else null,
    };
}

const Writer = struct {
    ip: *Interp,
    span: Span,
    doc: *toml.Document,

    fn text(w: Writer, s: []const u8) Error![]const u8 {
        if (!std.unicode.utf8ValidateSlice(s)) return w.ip.raise(w.span, "TOML text must be UTF-8", .{});
        return w.doc.dupe(s) catch oom();
    }

    /// A new TOML value. `in_array` tables are written on one line.
    fn value_(w: Writer, v: Value, depth: usize, in_array: bool) Error!toml.Value {
        if (depth > max_depth) return w.ip.raise(w.span, "too deeply nested for TOML (or a value that contains itself)", .{});
        const a = w.doc.allocator();
        switch (v) {
            .str => |s| return .{ .string = try w.text(s) },
            .int => |i| return .{ .integer = i },
            .float => |f| return .{ .float = f },
            .bool_ => |b| return .{ .boolean = b },
            .datetime => |d| return .{ .datetime = toTomlTime(d.*) },
            .enum_value => |e| return .{ .string = try w.text(e.name) },
            .array => |arr| {
                const out = a.create(toml.Array) catch oom();
                out.* = .{};
                // A list of maps becomes `[[name]]` sections.
                var all_maps = arr.items.items.len > 0 and !in_array;
                for (arr.items.items) |item| {
                    if (item != .map) all_maps = false;
                }
                out.is_table_array = all_maps;
                for (arr.items.items) |item| {
                    out.items.append(a, try w.value_(item, depth + 1, !all_maps)) catch oom();
                }
                return .{ .array = out };
            },
            .map => |m| {
                const t = a.create(toml.Table) catch oom();
                t.* = .{ .kind = if (in_array) .inline_table else .explicit };
                var it = m.m.iterator();
                while (it.next()) |e| {
                    // TOML has no null: a key without a value is left out.
                    if (e.value_ptr.* == .null_) continue;
                    t.put(a, try w.text(e.key_ptr.*), try w.value_(e.value_ptr.*, depth + 1, in_array)) catch oom();
                }
                return .{ .table = t };
            },
            .null_ => return w.ip.raise(w.span, "TOML has no null inside a list", .{}),
            else => return w.ip.raise(w.span, "cannot convert {s} to TOML", .{v.typeName()}),
        }
    }

    /// Make `table` hold what `m` holds, touching only what differs, so that
    /// comments and the kind of each value survive. True if anything changed.
    fn apply(w: Writer, table: *toml.Table, m: *value.Map, depth: usize) Error!bool {
        if (depth > max_depth) return w.ip.raise(w.span, "too deeply nested for TOML (or a value that contains itself)", .{});
        const a = w.doc.allocator();
        var changed = false;
        var i: usize = 0;
        while (i < table.entries.count()) {
            const key = table.entries.keys()[i];
            const now = m.get(key);
            if (now == null or now.? == .null_) {
                _ = table.remove(key);
                changed = true;
            } else i += 1;
        }
        var it = m.m.iterator();
        while (it.next()) |e| {
            const new = e.value_ptr.*;
            if (new == .null_) continue;
            if (table.getPtr(e.key_ptr.*)) |old| {
                if (same(old.*, new, 0)) continue;
                if (old.* == .table and new == .map) {
                    if (try w.apply(old.table, new.map, depth + 1)) changed = true;
                    continue;
                }
                if (old.* == .array and old.array.is_table_array and new == .array and allMaps(new.array)) {
                    const items = new.array.items.items;
                    const kept = @min(items.len, old.array.items.items.len);
                    for (items[0..kept], old.array.items.items[0..kept]) |n, o| {
                        _ = try w.apply(o.table, n.map, depth + 1);
                    }
                    old.array.items.shrinkRetainingCapacity(kept);
                    for (items[kept..]) |n| old.array.items.append(a, try w.value_(n, depth + 1, false)) catch oom();
                    changed = true;
                    continue;
                }
            }
            const key = table.entries.getKey(e.key_ptr.*) orelse try w.text(e.key_ptr.*);
            table.put(a, key, try w.value_(new, depth + 1, table.kind == .inline_table)) catch oom();
            changed = true;
        }
        return changed;
    }
};

fn allMaps(a: *value.Array) bool {
    if (a.items.items.len == 0) return false;
    for (a.items.items) |item| {
        if (item != .map) return false;
    }
    return true;
}

/// Whether a TOML value already says what the dksh value says.
fn same(old: toml.Value, new: Value, depth: usize) bool {
    if (depth > max_depth) return false;
    switch (old) {
        .string => |s| return (new == .str and std.mem.eql(u8, s, new.str)) or (new == .enum_value and std.mem.eql(u8, s, new.enum_value.name)),
        .integer => |i| return new == .int and new.int == i,
        .float => |f| return new == .float and (new.float == f or (std.math.isNan(f) and std.math.isNan(new.float))),
        .boolean => |b| return new == .bool_ and new.bool_ == b,
        .datetime => |d| {
            if (new != .datetime) return false;
            const o = fromTomlTime(d);
            // The same text, not only the same moment: a new offset is a change.
            return o.kind == new.datetime.kind and std.mem.eql(u8, o.text(), new.datetime.text());
        },
        .array => |a| {
            if (new != .array or new.array.items.items.len != a.items.items.len) return false;
            for (a.items.items, new.array.items.items) |o, n| {
                if (!same(o, n, depth + 1)) return false;
            }
            return true;
        },
        .table => |t| {
            if (new != .map) return false;
            var present: usize = 0;
            var it = new.map.m.iterator();
            while (it.next()) |e| {
                if (e.value_ptr.* == .null_) continue;
                const o = t.get(e.key_ptr.*) orelse return false;
                if (!same(o, e.value_ptr.*, depth + 1)) return false;
                present += 1;
            }
            return present == t.count();
        },
    }
}

fn render(ip: *Interp, doc: *toml.Document, span: Span) Error![]const u8 {
    return doc.toOwnedString(mem.gpa) catch |e| ip.raise(span, "cannot write TOML: {s}", .{@errorName(e)});
}

fn needTable(ip: *Interp, v: Value, span: Span) Error!*value.Map {
    if (v != .map) return ip.raise(span, "a TOML document is a map, got {s}", .{v.typeName()});
    return v.map;
}

pub fn tomlParse(ip: *Interp, args: []const Value, span: Span) Error!Value {
    var doc = try parseDocument(ip, try needStr(ip, args[0], span, "argument"), span, "");
    defer doc.deinit();
    return fromTable(doc.root);
}

pub fn tomlStringify(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const m = try needTable(ip, args[0], span);
    var doc = toml.Document.init(mem.gpa) catch oom();
    defer doc.deinit();
    const w: Writer = .{ .ip = ip, .span = span, .doc = &doc };
    _ = try w.apply(doc.root, m, 0);
    return .{ .str = try render(ip, &doc, span) };
}

pub fn tomlLoad(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], span, "path");
    var doc = try parseDocument(ip, try readText(ip, path, span), span, mem.print(" in {s}", .{path}));
    defer doc.deinit();
    return fromTable(doc.root);
}

/// toml.save(path, map). An existing file is changed rather than rewritten
/// from nothing: its comments stay, and with no differences it is left alone.
/// A file that is not valid TOML is not overwritten.
pub fn tomlSave(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], span, "path");
    const m = try needTable(ip, args[1], span);
    const existing: ?[]const u8 = if (sys.kindOf(mem.gpa, path) == .none) null else try readText(ip, path, span);
    var doc = if (existing) |text|
        try parseDocument(ip, text, span, mem.print(" in {s} (the file is left as it is)", .{path}))
    else
        toml.Document.init(mem.gpa) catch oom();
    defer doc.deinit();
    const w: Writer = .{ .ip = ip, .span = span, .doc = &doc };
    const changed = try w.apply(doc.root, m, 0);
    if (changed or existing == null) try writeText(ip, path, try render(ip, &doc, span), span);
    return .null_;
}
