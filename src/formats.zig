// SPDX-License-Identifier: GPL-2.0-or-later
//! The data format groups, `json`, `toml`, `yaml`, `xml` and `ziggy`: parse, stringify,
//! load, save.

const std = @import("std");
const zsv = @import("zsv.zig");
const seq = @import("seq.zig");
const stages = @import("stages.zig");
const toml = @import("toml_zig");
const yaml = @import("yaml_zig");
const xml = @import("xml_zig");
const plist = @import("plist.zig");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const chars = @import("text.zig");
const value = @import("value.zig");
const json = @import("json.zig");
const ziggy = @import("ziggy.zig");
const hints = @import("hints.zig");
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

fn readText(ip: *Interp, who: []const u8, path: []const u8, span: Span) Error![]const u8 {
    return sys.readFile(mem.gpa, path) catch ip.raiseFile(span, path, "{s}: cannot read {s}: {s}", .{ who, path, sys.errnoText() });
}

fn writeText(ip: *Interp, who: []const u8, path: []const u8, data: []const u8, span: Span) Error!void {
    sys.writeAtomic(mem.gpa, path, data) catch return ip.raiseFile(span, path, "{s}: cannot write {s}: {s}", .{ who, path, sys.errnoText() });
}

// -------------------------------------------------------------------- JSON

/// The error for text that is not JSON: where it stopped, and what JSON wants there.
pub fn badJson(ip: *Interp, text: []const u8, failure: json.Failure, span: Span, what: []const u8) Error {
    const at = hints.lineColumn(text, failure.offset);
    return ip.raiseHint(.bad_data, hints.dataHint("JSON", text, at.line, at.col, failure.message), span, "invalid JSON{s} at line {d}, column {d}: {s}", .{ what, at.line, at.col, failure.message });
}

fn fromJson(ip: *Interp, raw: []const u8, span: Span, what: []const u8) Error!Value {
    // A UTF-8 byte order mark is no part of the data.
    const text = if (std.mem.startsWith(u8, raw, "\xef\xbb\xbf")) raw[3..] else raw;
    var failure: json.Failure = undefined;
    return json.parse(text, &failure) orelse badJson(ip, text, failure, span, what);
}

pub fn jsonParse(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return fromJson(ip, try needStr(ip, args[0], span, "json.parse: the argument"), span, "");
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
    const path = try needStr(ip, args[0], span, "json.load: the path");
    return fromJson(ip, try readText(ip, "json.load", path, span), span, mem.print(" in {s}", .{path}));
}

/// json.save(path, v, indent = 2): the file is replaced as a whole.
pub fn jsonSave(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], span, "json.save: the path");
    const text = try toJson(ip, args[1], try indentArg(ip, args, 2, 2, span), span);
    try writeText(ip, "json.save", path, mem.print("{s}\n", .{text}), span);
    return .null_;
}

// ------------------------------------------------------------------- Ziggy

pub fn badZiggy(ip: *Interp, text: []const u8, failure: ziggy.Failure, span: Span, what: []const u8) Error {
    const at = hints.lineColumn(text, failure.offset);
    return ip.raiseHint(.bad_data, hints.dataHint("Ziggy", text, at.line, at.col, failure.message), span, "invalid Ziggy{s} at line {d}, column {d}: {s}", .{ what, at.line, at.col, failure.message });
}

fn fromZiggy(ip: *Interp, text: []const u8, span: Span, what: []const u8) Error!Value {
    var failure: ziggy.Failure = undefined;
    return ziggy.parse(text, &failure) orelse badZiggy(ip, text, failure, span, what);
}

/// The options of `ziggy.stringify` and `ziggy.save`: `{structs: true}`.
pub fn ziggyOptions(ip: *Interp, args: []const Value, at: usize, name: []const u8, span: Span) Error!ziggy.Options {
    var o: ziggy.Options = .{};
    if (args.len <= at) return o;
    if (args[at] != .map) return ip.raise(span, "{s} options are a map such as {{structs: true}}, got {s}", .{ name, args[at].typeName() });
    var it = args[at].map.m.iterator();
    while (it.next()) |e| {
        if (!std.mem.eql(u8, e.key_ptr.*, "structs")) return ip.raise(span, "{s} has one option, structs; \"{s}\" is not one", .{ name, e.key_ptr.* });
        if (e.value_ptr.* != .bool_) return ip.raise(span, "the option structs is true or false, got {s}", .{e.value_ptr.typeName()});
        o.structs = e.value_ptr.bool_;
    }
    return o;
}

pub fn toZiggy(ip: *Interp, v: Value, o: ziggy.Options, span: Span) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    if (ziggy.stringify(&out, v, o, 0, true)) |bad| return ip.raise(span, "cannot convert {s} to Ziggy", .{bad});
    return out.items;
}

pub fn ziggyParse(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return fromZiggy(ip, try needStr(ip, args[0], span, "ziggy.parse: the argument"), span, "");
}

/// ziggy.stringify(v, {structs: false}): maps as dictionaries `{ "k": v }`, or, with
/// structs, as structs `.{ .k = v }` when every key is a name, the document without braces.
pub fn ziggyStringify(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return .{ .str = try toZiggy(ip, args[0], try ziggyOptions(ip, args, 1, "ziggy.stringify", span), span) };
}

pub fn ziggyLoad(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], span, "ziggy.load: the path");
    return fromZiggy(ip, try readText(ip, "ziggy.load", path, span), span, mem.print(" in {s}", .{path}));
}

/// ziggy.save(path, v, {structs: false}): the file is replaced as a whole.
pub fn ziggySave(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], span, "ziggy.save: the path");
    const text = try toZiggy(ip, args[1], try ziggyOptions(ip, args, 2, "ziggy.save", span), span);
    try writeText(ip, "ziggy.save", path, mem.print("{s}\n", .{text}), span);
    return .null_;
}

// -------------------------------------------------------------------- TOML

fn parseDocument(ip: *Interp, text: []const u8, span: Span, what: []const u8) Error!toml.Document {
    var diag: toml.Diagnostic = .{};
    return toml.Document.parse(mem.gpa, text, .{}, &diag) catch
        ip.raiseHint(.bad_data, hints.dataHint("TOML", text, diag.line, diag.column, diag.message), span, "invalid TOML{s} at line {d}, column {d}: {s}", .{ what, diag.line, diag.column, diag.message });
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
    var doc = try parseDocument(ip, try needStr(ip, args[0], span, "toml.parse: the argument"), span, "");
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
    const path = try needStr(ip, args[0], span, "toml.load: the path");
    var doc = try parseDocument(ip, try readText(ip, "toml.load", path, span), span, mem.print(" in {s}", .{path}));
    defer doc.deinit();
    return fromTable(doc.root);
}

/// The comment lines at the top of a TOML file that a blank line separates from
/// the first item are about the file, not about that item: they stay when it is
/// removed. toml-zig keeps them with the item, so they are moved here.
const TopComments = struct {
    key: []const u8 = "",
    lines: []const []const u8 = &.{},

    fn keep(c: TopComments, w: Writer, root: *toml.Table) Error!void {
        if (c.lines.len == 0 or root.entries.contains(c.key)) return;
        const a = w.doc.allocator();
        if (root.count() == 0) {
            root.footer = std.mem.concat(a, []const u8, &.{ c.lines, root.footer }) catch oom();
            return;
        }
        const first = firstItem(root);
        var before = first.comments.before;
        while (before.len > 0 and before[0].len == 0) before = before[1..];
        var comments = first.comments;
        comments.before = std.mem.concat(a, []const u8, &.{ c.lines, before }) catch oom();
        if (first.header) |h| h.* = comments else first.table.setComments(a, first.key, comments) catch
            return w.ip.raise(w.span, "cannot keep the comments at the top of the file", .{});
    }
};

/// Where the comments above the first item of `table` are kept: on a section's
/// header, or with a key.
const FirstItem = struct { table: *toml.Table, key: []const u8, comments: toml.Comments, header: ?*toml.Comments = null };

fn firstItem(table: *toml.Table) FirstItem {
    const key = table.entries.keys()[0];
    const own = table.commentsOf(key) orelse toml.Comments{};
    const sub: ?*toml.Table = switch (table.entries.values()[0]) {
        .table => |t| t,
        .array => |a| if (a.is_table_array and a.items.items.len > 0) a.items.items[0].table else null,
        else => null,
    };
    if (sub) |t| {
        // `a.b = 1` keeps its comments with `b`.
        if (t.kind == .dotted and t.count() > 0) return firstItem(t);
        if (t.kind != .inline_table and (!t.header.isEmpty() or own.isEmpty())) {
            if (t.kind != .implicit) return .{ .table = table, .key = key, .comments = t.header, .header = &t.header };
            if (t.count() > 0) return firstItem(t);
        }
    }
    return .{ .table = table, .key = key, .comments = own };
}

fn topComments(root: *toml.Table) TopComments {
    if (root.count() == 0) return .{};
    const before = firstItem(root).comments.before;
    var n = before.len;
    while (n > 0 and before[n - 1].len != 0) n -= 1;
    if (n == 0) return .{};
    return .{ .key = root.entries.keys()[0], .lines = before[0..n] };
}

/// toml.save(path, map). An existing file is changed rather than rewritten
/// from nothing: its comments stay, and with no differences it is left alone.
/// A file that is not valid TOML is not overwritten.
pub fn tomlSave(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], span, "toml.save: the path");
    const m = try needTable(ip, args[1], span);
    const existing: ?[]const u8 = if (sys.kindOf(mem.gpa, path) == .none) null else try readText(ip, "toml.save", path, span);
    var doc = if (existing) |text|
        try parseDocument(ip, text, span, mem.print(" in {s} (the file is left as it is)", .{path}))
    else
        toml.Document.init(mem.gpa) catch oom();
    defer doc.deinit();
    const w: Writer = .{ .ip = ip, .span = span, .doc = &doc };
    const top = topComments(doc.root);
    const changed = try w.apply(doc.root, m, 0);
    try top.keep(w, doc.root);
    if (changed or existing == null) try writeText(ip, "toml.save", path, try render(ip, &doc, span), span);
    return .null_;
}

// -------------------------------------------------------------------- YAML

/// Values one document may grow to once its aliases are followed.
const yaml_budget = 1_000_000;

fn parseYaml(ip: *Interp, text: []const u8, span: Span, what: []const u8) Error!yaml.Document {
    var diag: yaml.Diagnostic = .{};
    return yaml.Document.parse(mem.gpa, text, .{}, &diag) catch |e| switch (e) {
        error.Unsupported => ip.raise(span, "invalid YAML{s}: more than one document (`---` twice); dksh reads one", .{what}),
        else => ip.raiseHint(.bad_data, hints.dataHint("YAML", text, diag.line, diag.column, diag.message), span, "invalid YAML{s} at line {d}, column {d}: {s}", .{ what, diag.line, diag.column, diag.message }),
    };
}

/// An alias becomes a copy of what it names, within a budget: a few lines of
/// aliases can otherwise stand for billions of values, or for themselves.
const FromYaml = struct {
    ip: *Interp,
    span: Span,
    left: usize = yaml_budget,

    fn value_(r: *FromYaml, v: yaml.Value, depth: usize) Error!Value {
        if (depth > max_depth or r.left == 0) return r.ip.raise(r.span, "YAML nests or repeats too much once its aliases are followed", .{});
        r.left -= 1;
        switch (v.deref()) {
            .scalar => |s| return switch (s.kind) {
                .null => .null_,
                .boolean => if (s.asBool()) |b| .{ .bool_ = b } else .{ .str = mem.dupe(s.text) },
                // A number too large for dksh stays as it was written.
                .integer => if (s.asInt()) |i| .{ .int = i } else .{ .str = mem.dupe(s.text) },
                .float => if (s.asFloat()) |f| .{ .float = f } else .{ .str = mem.dupe(s.text) },
                .string => .{ .str = mem.dupe(s.text) },
            },
            .seq => |q| {
                const out = Value.newArray();
                for (q.items.items) |item| out.items.append(mem.gpa, try r.value_(item, depth + 1)) catch oom();
                return .{ .array = out };
            },
            .map => |m| {
                const out = Value.newMap();
                for (m.entries.keys(), m.entries.values()) |k, e| {
                    const key = k.deref();
                    if (key != .scalar) return r.ip.raise(r.span, "a YAML key that is a list or mapping has no place in a map", .{});
                    out.put(mem.dupe(key.scalar.text), try r.value_(e.value, depth + 1));
                }
                return .{ .map = out };
            },
            .alias => return r.ip.raise(r.span, "a YAML alias that names nothing", .{}),
        }
    }
};

fn fromYaml(ip: *Interp, v: yaml.Value, span: Span) Error!Value {
    var r: FromYaml = .{ .ip = ip, .span = span };
    return r.value_(v, 0);
}

const ToYaml = struct {
    ip: *Interp,
    span: Span,
    doc: *yaml.Document,
    left: usize = yaml_budget,

    fn string(w: *ToYaml, s: []const u8) Error!yaml.Value {
        const v = w.doc.string(s) catch |e| switch (e) {
            error.InvalidUtf8 => return w.ip.raise(w.span, "YAML text must be UTF-8", .{}),
            error.OutOfMemory => oom(),
        };
        // yaml-zig quotes a string that a YAML 1.1 reader (PyYAML, Ruby, Go's yaml.v2) would misread, keys too.
        return v;
    }

    fn value_(w: *ToYaml, v: Value, depth: usize) Error!yaml.Value {
        if (depth >= max_depth or w.left == 0) return w.ip.raise(w.span, "too deeply nested or too large for YAML (or a value that contains itself)", .{});
        w.left -= 1;
        const a = w.doc.allocator();
        switch (v) {
            .null_ => return .{ .scalar = .{ .text = "null", .kind = .null } },
            .bool_ => |b| return w.doc.boolean(b),
            .int => |i| return w.doc.integer(i) catch oom(),
            .float => |f| {
                const text: []const u8 = if (std.math.isNan(f)) ".nan" else if (std.math.isInf(f)) (if (f > 0) ".inf" else "-.inf") else value.toDisplayString(v);
                return .{ .scalar = .{ .text = w.doc.dupe(text) catch oom(), .kind = .float } };
            },
            .str => |s| return w.string(s),
            .datetime => |d| return w.string(d.text()),
            .enum_value => |e| return w.string(e.name),
            .array => |arr| {
                const out = w.doc.newSeq() catch oom();
                for (arr.items.items) |item| out.seq.append(a, try w.value_(item, depth + 1)) catch oom();
                return out;
            },
            .map => |m| {
                const out = w.doc.newMap() catch oom();
                var it = m.m.iterator();
                while (it.next()) |e| {
                    const key = (try w.string(e.key_ptr.*)).scalar.text;
                    out.map.put(a, key, try w.value_(e.value_ptr.*, depth + 1)) catch oom();
                }
                return out;
            },
            else => return w.ip.raise(w.span, "cannot convert {s} to YAML", .{v.typeName()}),
        }
    }

    /// Make the node at `slot` say what `new` says, replacing only what
    /// differs, so that comments and the style of the rest survive.
    fn apply(w: *ToYaml, slot: *yaml.Value, new: Value, depth: usize) Error!bool {
        if (try sameYaml(w.ip, slot.*, new, w.span)) return false;
        const a = w.doc.allocator();
        if (depth < max_depth and slot.* == .map and new == .map) {
            const m = slot.map;
            var i: usize = 0;
            while (i < m.entries.count()) {
                const key = m.entries.keys()[i].deref();
                if (key == .scalar and new.map.get(key.scalar.text) == null) {
                    m.entries.orderedRemoveAt(i);
                } else i += 1;
            }
            var it = new.map.m.iterator();
            while (it.next()) |e| {
                if (m.getPtr(e.key_ptr.*)) |old| {
                    _ = try w.apply(old, e.value_ptr.*, depth + 1);
                } else {
                    const key = (try w.string(e.key_ptr.*)).scalar.text;
                    m.put(a, key, try w.value_(e.value_ptr.*, depth + 1)) catch oom();
                }
            }
            return true;
        }
        if (depth < max_depth and slot.* == .seq and new == .array and slot.seq.items.items.len == new.array.items.items.len) {
            for (slot.seq.items.items, new.array.items.items) |*old, n| _ = try w.apply(old, n, depth + 1);
            return true;
        }
        slot.* = try w.value_(new, depth);
        return true;
    }

    /// After `apply`: an alias that would now say something else, because
    /// what it names was changed or is gone, is written out in full. `seen`
    /// holds the anchors that come before, in document order.
    fn spellOut(w: *ToYaml, slot: *yaml.Value, new: Value, seen: *std.ArrayList(*const anyopaque), depth: usize) Error!void {
        if (depth >= max_depth) return;
        if (slot.* == .alias) {
            const there = std.mem.indexOfScalar(*const anyopaque, seen.items, @ptrCast(slot.alias)) != null;
            if (!there or !try sameYaml(w.ip, slot.*, new, w.span)) slot.* = try w.value_(new, depth);
            return;
        }
        if (slot.anchorOf()) |a| seen.append(mem.gpa, @ptrCast(a)) catch oom();
        if (slot.* == .map and new == .map) {
            const m = slot.map;
            for (m.entries.keys(), m.entries.values()) |k, *e| {
                const key = k.deref();
                if (key != .scalar) continue;
                if (new.map.get(key.scalar.text)) |n| try w.spellOut(&e.value, n, seen, depth + 1);
            }
        } else if (slot.* == .seq and new == .array and slot.seq.items.items.len == new.array.items.items.len) {
            for (slot.seq.items.items, new.array.items.items) |*old, n| try w.spellOut(old, n, seen, depth + 1);
        }
    }
};

fn sameYaml(ip: *Interp, old: yaml.Value, new: Value, span: Span) Error!bool {
    const was = try fromYaml(ip, old, span);
    return identical(was, new, 0);
}

/// The same data, kind for kind.
fn identical(a: Value, b: Value, depth: usize) bool {
    if (depth > max_depth) return false;
    return switch (a) {
        .null_ => b == .null_,
        .bool_ => |x| b == .bool_ and b.bool_ == x,
        .int => |x| b == .int and b.int == x,
        .float => |x| b == .float and (b.float == x or (std.math.isNan(x) and std.math.isNan(b.float))),
        .str => |x| (b == .str and std.mem.eql(u8, x, b.str)) or
            (b == .enum_value and std.mem.eql(u8, x, b.enum_value.name)) or
            (b == .datetime and std.mem.eql(u8, x, b.datetime.text())),
        .array => |x| blk: {
            if (b != .array or b.array.items.items.len != x.items.items.len) break :blk false;
            for (x.items.items, b.array.items.items) |p, q| {
                if (!identical(p, q, depth + 1)) break :blk false;
            }
            break :blk true;
        },
        .map => |x| blk: {
            if (b != .map or b.map.m.count() != x.m.count()) break :blk false;
            var it = x.m.iterator();
            while (it.next()) |e| {
                const other = b.map.get(e.key_ptr.*) orelse break :blk false;
                if (!identical(e.value_ptr.*, other, depth + 1)) break :blk false;
            }
            break :blk true;
        },
        else => false,
    };
}

fn renderYaml(ip: *Interp, doc: *yaml.Document, span: Span) Error![]const u8 {
    return doc.toOwnedString(mem.gpa) catch |e| ip.raise(span, "cannot write YAML: {s}", .{@errorName(e)});
}

pub fn yamlParse(ip: *Interp, args: []const Value, span: Span) Error!Value {
    var doc = try parseYaml(ip, try needStr(ip, args[0], span, "yaml.parse: the argument"), span, "");
    defer doc.deinit();
    return fromYaml(ip, doc.root, span);
}

pub fn yamlStringify(ip: *Interp, args: []const Value, span: Span) Error!Value {
    var doc = yaml.Document.init(mem.gpa) catch oom();
    defer doc.deinit();
    var w: ToYaml = .{ .ip = ip, .span = span, .doc = &doc };
    doc.root = try w.value_(args[0], 0);
    return .{ .str = try renderYaml(ip, &doc, span) };
}

/// `yaml.stringify` without its last line breaks, unless they are part of the
/// last value (a `|` block holds the line breaks the string ends with).
pub fn yamlTrimmed(ip: *Interp, v: Value, span: Span) Error!Value {
    const text = (try yamlStringify(ip, &.{v}, span)).str;
    const short = std.mem.trimEnd(u8, text, "\n");
    if (std.mem.indexOfAny(u8, text, "|>") == null) return .{ .str = short };
    var doc = try parseYaml(ip, short, span, "");
    defer doc.deinit();
    return .{ .str = if (try sameYaml(ip, doc.root, v, span)) short else text };
}

pub fn yamlLoad(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], span, "yaml.load: the path");
    var doc = try parseYaml(ip, try readText(ip, "yaml.load", path, span), span, mem.print(" in {s}", .{path}));
    defer doc.deinit();
    return fromYaml(ip, doc.root, span);
}

/// yaml.save(path, value). An existing file is changed in place of what
/// differs, keeping its comments; aliases of what changed are written out in
/// full. The result is read back before it replaces
/// the file, and refused if it would not say what was asked.
pub fn yamlSave(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], span, "yaml.save: the path");
    const existing: ?[]const u8 = if (sys.kindOf(mem.gpa, path) == .none) null else try readText(ip, "yaml.save", path, span);
    var doc = if (existing) |text|
        try parseYaml(ip, text, span, mem.print(" in {s} (the file is left as it is)", .{path}))
    else
        yaml.Document.init(mem.gpa) catch oom();
    defer doc.deinit();
    var w: ToYaml = .{ .ip = ip, .span = span, .doc = &doc };
    var changed = true;
    if (existing == null) {
        doc.root = try w.value_(args[1], 0);
    } else changed = try w.apply(&doc.root, args[1], 0);
    if (!changed) return .null_;
    if (existing != null) {
        var seen: std.ArrayList(*const anyopaque) = .empty;
        try w.spellOut(&doc.root, args[1], &seen, 0);
    }
    const text = try renderYaml(ip, &doc, span);
    var back = try parseYaml(ip, text, span, " as it would be written");
    defer back.deinit();
    if (!try sameYaml(ip, back.root, args[1], span)) {
        return ip.raiseFile(span, path, "yaml.save: cannot change {s} without losing something; write it anew with writeFile and yaml.stringify", .{path});
    }
    try writeText(ip, "yaml.save", path, text, span);
    return .null_;
}

// --------------------------------------------------------------------- XML
//
// An element is {tag: "name", attrs: {...}, content: [...]}, where content
// holds elements and strings. docs/decisions/0004-xml.md says why.

/// External entities and DTDs are never read; these bound the rest.
const xml_options: xml.dom.Options = .{
    .reader = .{ .namespaces = false, .max_depth = 128, .max_input_bytes = 16 * 1024 * 1024 },
    .keep_comments = false,
    .trim_blank_text = true,
};

fn element(el: *const xml.Element) Value {
    const out = Value.newMap();
    out.put("tag", .{ .str = mem.dupe(el.name.qualified) });
    const attrs = Value.newMap();
    for (el.attributes) |a| attrs.put(mem.dupe(a.name.qualified), .{ .str = mem.dupe(a.value) });
    out.put("attrs", .{ .map = attrs });
    const content = Value.newArray();
    var run: std.ArrayList(u8) = .empty;
    for (el.children) |node| switch (node) {
        .text, .cdata => |t| run.appendSlice(mem.gpa, t) catch oom(),
        .element => |child| {
            if (run.items.len > 0) content.items.append(mem.gpa, .{ .str = run.items }) catch oom();
            run = .empty;
            content.items.append(mem.gpa, element(child)) catch oom();
        },
        else => {},
    };
    if (run.items.len > 0) content.items.append(mem.gpa, .{ .str = run.items }) catch oom();
    out.put("content", .{ .array = content });
    return .{ .map = out };
}

fn fromXml(ip: *Interp, text: []const u8, span: Span, what: []const u8) Error!Value {
    var diag: xml.Diagnostic = .{};
    var doc = xml.Document.parse(mem.gpa, text, xml_options, &diag) catch
        return ip.raiseHint(.bad_data, hints.dataHint("XML", text, diag.line, diag.column, diag.message), span, "invalid XML{s} at line {d}, column {d}: {s}", .{ what, diag.line, diag.column, diag.message });
    defer doc.deinit();
    return element(doc.root);
}

fn scalarText(ip: *Interp, v: Value, span: Span) Error![]const u8 {
    return switch (v) {
        .str => |s| s,
        .int, .float, .bool_, .datetime, .enum_value => value.toDisplayString(v),
        else => ip.raise(span, "XML text and attributes are strings or numbers, not {s}", .{v.typeName()}),
    };
}

fn xmlFailed(ip: *Interp, e: anyerror, span: Span) Error {
    return ip.raise(span, "cannot write XML: {s}", .{@errorName(e)});
}

fn writeElement(ip: *Interp, w: *xml.Writer, v: Value, depth: usize, span: Span) Error!void {
    if (depth >= 128) return ip.raise(span, "too deeply nested for XML (or a value that contains itself)", .{});
    if (v != .map) return ip.raise(span, "an XML element is a map with a tag, got {s}", .{v.typeName()});
    var it = v.map.m.iterator();
    while (it.next()) |e| {
        const k = e.key_ptr.*;
        if (!std.mem.eql(u8, k, "tag") and !std.mem.eql(u8, k, "attrs") and !std.mem.eql(u8, k, "content")) {
            return ip.raise(span, "an XML element has tag, attrs and content, not `{s}`", .{k});
        }
    }
    const tag = v.map.get("tag") orelse Value.null_;
    if (tag != .str) return ip.raise(span, "an XML element needs a tag", .{});
    w.start(tag.str) catch |e| return xmlFailed(ip, e, span);
    if (v.map.get("attrs")) |attrs| if (attrs != .null_) {
        if (attrs != .map) return ip.raise(span, "attrs must be a map", .{});
        var a = attrs.map.m.iterator();
        while (a.next()) |e| {
            w.attribute(e.key_ptr.*, try scalarText(ip, e.value_ptr.*, span)) catch |err| return xmlFailed(ip, err, span);
        }
    };
    const content = v.map.get("content") orelse Value.null_;
    const one = [_]Value{content};
    const items: []const Value = switch (content) {
        .null_ => &.{},
        .array => |a| a.items.items,
        else => &one,
    };
    // Text beside elements must not gain indentation.
    var texts: usize = 0;
    for (items) |item| {
        if (item != .map) texts += 1;
    }
    if (texts > 0 and items.len > texts) w.mixedContent() catch |e| return xmlFailed(ip, e, span);
    for (items) |item| {
        if (item == .map) {
            try writeElement(ip, w, item, depth + 1, span);
        } else w.text(try scalarText(ip, item, span)) catch |e| return xmlFailed(ip, e, span);
    }
    w.end() catch |e| return xmlFailed(ip, e, span);
}

fn toXml(ip: *Interp, v: Value, indent: usize, span: Span) Error![]const u8 {
    var out: std.Io.Writer.Allocating = .init(mem.gpa);
    var w = xml.Writer.init(mem.gpa, &out.writer, .{ .indent = @intCast(indent), .namespaces = false });
    defer w.deinit();
    try writeElement(ip, &w, v, 0, span);
    w.finish() catch |e| return xmlFailed(ip, e, span);
    return std.mem.trimEnd(u8, out.written(), "\n");
}

pub fn xmlParse(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return fromXml(ip, try needStr(ip, args[0], span, "xml.parse: the argument"), span, "");
}

pub fn xmlStringify(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return .{ .str = try toXml(ip, args[0], try indentArg(ip, args, 1, 0, span), span) };
}

pub fn xmlLoad(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], span, "xml.load: the path");
    return fromXml(ip, try readText(ip, "xml.load", path, span), span, mem.print(" in {s}", .{path}));
}

/// xml.save(path, element, indent = 2): the file is replaced as a whole.
/// Comments and a DOCTYPE in the old file are not kept.
pub fn xmlSave(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], span, "xml.save: the path");
    const text = try toXml(ip, args[1], try indentArg(ip, args, 2, 2, span), span);
    try writeText(ip, "xml.save", path, mem.print("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n{s}\n", .{text}), span);
    return .null_;
}

// ------------------------------------------------------------------- plist

fn fromPlist(ip: *Interp, text: []const u8, span: Span, name: []const u8, what: []const u8) Error!Value {
    var fail: plist.Failure = .{};
    return plist.parse(text, &fail) orelse ip.raiseHint(.bad_data, "", span, "{s}: invalid property list{s}: {s}", .{ name, what, fail.message });
}

pub fn plistParse(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return fromPlist(ip, try needStr(ip, args[0], span, "plist.parse: the argument"), span, "plist.parse", "");
}

pub fn plistLoad(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], span, "plist.load: the path");
    const text = sys.readFile(mem.gpa, path) catch return ip.raiseFile(span, path, "plist.load: cannot read {s}: {s}", .{ path, sys.errnoText() });
    return fromPlist(ip, text, span, "plist.load", mem.print(" in {s}", .{path}));
}

// --------------------------------------------------------------------- zsv

/// The options map of a `zsv` function, with only the keys it knows.
fn optionsArg(ip: *Interp, args: []const Value, at: usize, known: []const []const u8, span: Span) Error!?*value.Map {
    if (args.len <= at or args[at] == .null_) return null;
    if (args[at] != .map) return ip.raise(span, "options must be a map, got {s}", .{args[at].typeName()});
    outer: for (args[at].map.m.keys()) |k| {
        for (known) |n| if (std.mem.eql(u8, n, k)) continue :outer;
        return ip.raise(span, "zsv: unknown option \"{s}\" here; there are {s}", .{ k, std.mem.join(mem.gpa, ", ", known) catch oom() });
    }
    return args[at].map;
}

fn flag(ip: *Interp, m: *const value.Map, name: []const u8, span: Span) Error!bool {
    const v = m.get(name) orelse return false;
    if (v != .bool_) return ip.raise(span, "zsv: {s} must be true or false", .{name});
    return v.bool_;
}

fn readOptions(ip: *Interp, args: []const Value, at: usize, span: Span) Error!zsv.ReadOptions {
    var out: zsv.ReadOptions = .{};
    const m = try optionsArg(ip, args, at, &.{ "partition", "dense", "check" }, span) orelse return out;
    out.dense = try flag(ip, m, "dense", span);
    out.check = try flag(ip, m, "check", span);
    if (m.get("partition")) |p| {
        const one = [_]Value{p};
        const list: []const Value = if (p == .array) p.array.items.items else &one;
        const wanted = mem.gpa.alloc([]const u8, list.len) catch oom();
        for (list, wanted) |item, *w| w.* = switch (item) {
            .str => |s| s,
            .int, .float, .bool_, .datetime, .enum_value => value.toDisplayString(item),
            else => return ip.raise(span, "zsv: a partition is named by a value, got {s}", .{item.typeName()}),
        };
        out.partition = wanted;
    }
    return out;
}

fn zsvText(ip: *Interp, records: Value, args: []const Value, at: usize, span: Span) Error![]const u8 {
    var opts: zsv.WriteOptions = .{};
    if (try optionsArg(ip, args, at, &.{ "types", "index", "partition", "detect", "rpl", "ts", "md5", "sep" }, span)) |m| {
        opts.detect = try flag(ip, m, "detect", span);
        opts.rpl = try flag(ip, m, "rpl", span);
        opts.ts = try flag(ip, m, "ts", span);
        opts.md5 = try flag(ip, m, "md5", span);
        if (m.get("types")) |t| {
            if (t != .map) return ip.raise(span, "zsv: types is a map of column name to type", .{});
            opts.types = t.map;
        }
        if (m.get("index")) |v| opts.index = try needStr(ip, v, span, "index");
        if (m.get("partition")) |v| opts.partition = try needStr(ip, v, span, "partition");
        if (m.get("sep")) |v| {
            const s = try needStr(ip, v, span, "sep");
            if (s.len != 1 or std.mem.indexOfScalar(u8, "\"\r\n~", s[0]) != null) return ip.raise(span, "zsv: sep is one byte, not a quote, a line end or ~", .{});
            opts.sep = s[0];
        }
    }
    const v = if (records == .seq) try seq.collect(ip, records.seq, span) else records;
    const one = [_]Value{v};
    const list: []const Value = if (v == .array) v.array.items.items else &one;
    for (list) |item| if (!stages.isRecord(item)) return ip.raise(span, "zsv needs records, got {s}", .{item.typeName()});
    return zsv.write(ip, list, stages.header(v, list), opts, span);
}

pub fn zsvParse(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const text = try needStr(ip, args[0], span, "zsv.parse: the argument");
    return .{ .array = try zsv.parse(ip, text, try readOptions(ip, args, 1, span), span) };
}

pub fn zsvStringify(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return .{ .str = try zsvText(ip, args[0], args, 1, span) };
}

pub fn zsvLoad(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], span, "zsv.load: the path");
    return .{ .array = try zsv.load(ip, path, try readOptions(ip, args, 1, span), span) };
}

/// zsv.save(path, records, options): the file is replaced as a whole.
pub fn zsvSave(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], span, "zsv.save: the path");
    try writeText(ip, "zsv.save", path, try zsvText(ip, args[1], args, 2, span), span);
    return .null_;
}

pub fn zsvSchema(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return zsv.schema(ip, try needStr(ip, args[0], span, "zsv.schema: the path"), span);
}

// ---------------------------------------------------------------- csv and tsv

/// csv.parse(text, options), tsv.parse(text, options): the rows as records, as `from("csv")` reads them.
fn tableParse(ip: *Interp, who: []const u8, kind: []const u8, text: []const u8, args: []const Value, span: Span) Error!Value {
    stages.caller = who;
    defer stages.caller = null;
    const stage_args: []const Value = if (args.len > 1) &.{ .{ .str = kind }, args[1] } else &.{.{ .str = kind }};
    return stages.from(ip, .{ .str = text }, stage_args, span);
}

/// Records as text, as `to("csv")` writes them, with the line break a file ends with.
fn tableText(ip: *Interp, who: []const u8, kind: []const u8, records: Value, span: Span) Error![]const u8 {
    stages.caller = who;
    defer stages.caller = null;
    const text = (try stages.to(ip, records, &.{.{ .str = kind }}, span)).str;
    return if (text.len == 0) text else mem.print("{s}\n", .{text});
}

pub fn csvParse(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return tableParse(ip, "csv.parse", "csv", try needStr(ip, args[0], span, "csv.parse: the text"), args, span);
}
pub fn tsvParse(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return tableParse(ip, "tsv.parse", "tsv", try needStr(ip, args[0], span, "tsv.parse: the text"), args, span);
}
pub fn csvStringify(ip: *Interp, args: []const Value, span: Span) Error!Value {
    stages.caller = "csv.stringify";
    defer stages.caller = null;
    return stages.to(ip, args[0], &.{.{ .str = "csv" }}, span);
}
pub fn tsvStringify(ip: *Interp, args: []const Value, span: Span) Error!Value {
    stages.caller = "tsv.stringify";
    defer stages.caller = null;
    return stages.to(ip, args[0], &.{.{ .str = "tsv" }}, span);
}
pub fn csvLoad(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], span, "csv.load: the path");
    return tableParse(ip, "csv.load", "csv", try readText(ip, "csv.load", path, span), args, span);
}
pub fn tsvLoad(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], span, "tsv.load: the path");
    return tableParse(ip, "tsv.load", "tsv", try readText(ip, "tsv.load", path, span), args, span);
}
pub fn csvSave(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], span, "csv.save: the path");
    try writeText(ip, "csv.save", path, try tableText(ip, "csv.save", "csv", args[1], span), span);
    return .null_;
}
pub fn tsvSave(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], span, "tsv.save: the path");
    try writeText(ip, "tsv.save", path, try tableText(ip, "tsv.save", "tsv", args[1], span), span);
    return .null_;
}
