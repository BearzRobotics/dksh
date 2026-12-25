// SPDX-License-Identifier: GPL-2.0-or-later
//! The groups for the plain text files a system administrator reads: `envfile`
//! (KEY=value files), `ini` (INI files and systemd units) and `table` (the
//! columns of `ps`, `df` and `ss`). The parsing is in envfile.zig, ini.zig and
//! tablefmt.zig; this file moves values between them and the interpreter.

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const value = @import("value.zig");
const hints = @import("hints.zig");
const envfile = @import("envfile.zig");
const ini = @import("ini.zig");
const tablefmt = @import("tablefmt.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;

fn oom() noreturn {
    @panic("out of memory");
}

fn needStr(ip: *Interp, v: Value, span: Span, what: []const u8) Error![]const u8 {
    if (v != .str) return ip.raise(span, "{s} must be a string, got {s}", .{ what, v.typeName() });
    return v.str;
}

fn readText(ip: *Interp, who: []const u8, path: []const u8, span: Span) Error![]const u8 {
    return sys.readFile(mem.gpa, path) catch ip.raiseFile(span, path, "{s}: cannot read {s}: {s}", .{ who, path, sys.errnoText() });
}

fn writeText(ip: *Interp, who: []const u8, path: []const u8, data: []const u8, span: Span) Error!void {
    sys.writeAtomic(mem.gpa, path, data) catch return ip.raiseFile(span, path, "{s}: cannot write {s}: {s}", .{ who, path, sys.errnoText() });
}

fn badText(ip: *Interp, format: []const u8, text: []const u8, line: usize, col: usize, why: []const u8, where: []const u8, span: Span) Error {
    return ip.raiseHint(.bad_data, hints.dataHint(format, text, line, col, why), span, "invalid {s}{s} at line {d}, column {d}: {s}", .{ format, where, line, col, why });
}

const bom = "\xef\xbb\xbf";

/// A UTF-8 byte order mark at the start of a file is no part of the data.
fn withoutBom(text: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, text, bom)) text[bom.len..] else text;
}

/// The file a save changes, or null when there is nothing there yet.
fn onDisk(ip: *Interp, who: []const u8, path: []const u8, span: Span) Error!?[]const u8 {
    if (sys.kindOf(mem.gpa, path) == .none) return null;
    return sys.readFile(mem.gpa, path) catch ip.raiseFile(span, path, "{s}: cannot read {s}: {s}", .{ who, path, sys.errnoText() });
}

/// Put the name of the save in front of the error just raised.
fn inSave(ip: *Interp, who: []const u8, e: Error) Error {
    if (!std.mem.startsWith(u8, ip.err.message, who)) ip.err.message = mem.print("{s}: {s}", .{ who, ip.err.message });
    return e;
}

/// Write `new` over `old` (what `onDisk` read, its mark kept), unless nothing differs.
fn writeChanged(ip: *Interp, who: []const u8, path: []const u8, old: []const u8, new: []const u8, span: Span) Error!void {
    if (std.mem.eql(u8, withoutBom(old), new)) return;
    const data = if (std.mem.startsWith(u8, old, bom)) mem.print("{s}{s}", .{ bom, new }) else new;
    try writeText(ip, who, path, data, span);
}

fn whereIn(path: ?[]const u8) []const u8 {
    return if (path) |p| mem.print(" in {s}", .{p}) else "";
}

// ----------------------------------------------------------------- envfile

fn envParse(ip: *Interp, raw: []const u8, path: ?[]const u8, span: Span) Error!Value {
    var entries: std.ArrayList(envfile.Entry) = .empty;
    var failure: envfile.Failure = .{};
    const text = withoutBom(raw);
    if (!envfile.parse(mem.gpa, text, &entries, &failure)) {
        return badText(ip, "env file", text, failure.line, failure.column, failure.message, whereIn(path), span);
    }
    const m = Value.newMap();
    for (entries.items) |e| m.put(e.key, .{ .str = e.value });
    return .{ .map = m };
}

pub fn envfileParse(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return envParse(ip, try needStr(ip, args[0], span, "envfile.parse: the text"), null, span);
}

pub fn envfileLoad(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], span, "envfile.load: the path");
    return envParse(ip, try readText(ip, "envfile.load", path, span), path, span);
}

fn envText(ip: *Interp, v: Value, span: Span) Error![]const u8 {
    if (v != .map) return ip.raise(span, "an env file is written from a map, got {s}", .{v.typeName()});
    var out: std.ArrayList(u8) = .empty;
    for (v.map.m.keys(), v.map.m.values()) |k, val| {
        if (!envfile.validKey(k)) return ip.raise(span, "\"{s}\" cannot be a name in an env file: use letters, digits, `_`, `.` and `-`, and start with a letter or `_`", .{k});
        if (val != .str) return ip.raise(span, "the value of {s} must be a string, got {s}; convert it with str() first", .{ k, val.typeName() });
        envfile.appendEntry(mem.gpa, &out, k, val.str);
    }
    return out.items;
}

pub fn envfileStringify(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return .{ .str = try envText(ip, args[0], span) };
}

/// envfile.save(path, map). An existing file is changed rather than written
/// anew: its comments, order and `export` stay. A file that does not parse is
/// not overwritten.
pub fn envfileSave(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], span, "envfile.save: the path");
    // Checks every name and value first.
    const fresh = try envText(ip, args[1], span);
    const old = try onDisk(ip, "envfile.save", path, span) orelse {
        try writeText(ip, "envfile.save", path, fresh, span);
        return .null_;
    };
    var want: std.ArrayList(envfile.Entry) = .empty;
    for (args[1].map.m.keys(), args[1].map.m.values()) |k, v| want.append(mem.gpa, .{ .key = k, .value = v.str }) catch oom();
    var failure: envfile.Failure = .{};
    const text = withoutBom(old);
    const new = envfile.rewrite(mem.gpa, text, want.items, &failure) orelse
        return inSave(ip, "envfile.save", badText(ip, "env file", text, failure.line, failure.column, failure.message, mem.print(" in {s} (the file is left as it is)", .{path}), span));
    try writeChanged(ip, "envfile.save", path, old, new, span);
    return .null_;
}

// --------------------------------------------------------------------- ini

const Duplicates = enum { last, list };

fn iniOptions(ip: *Interp, args: []const Value, at: usize, span: Span) Error!Duplicates {
    if (args.len <= at) return .last;
    const o = args[at];
    if (o != .map) return ip.raise(span, "ini options are a map such as {{duplicates: \"list\"}}, got {s}", .{o.typeName()});
    var d: Duplicates = .last;
    for (o.map.m.keys(), o.map.m.values()) |k, v| {
        if (!std.mem.eql(u8, k, "duplicates")) return ip.raise(span, "ini has one option, duplicates; \"{s}\" is not one", .{k});
        const s = try needStr(ip, v, span, "the option duplicates");
        if (std.mem.eql(u8, s, "last")) d = .last else if (std.mem.eql(u8, s, "list")) d = .list else return ip.raise(span, "duplicates is \"last\" or \"list\", got \"{s}\"", .{s});
    }
    return d;
}

/// Set `key` in `m`. With "list" every value is an array and a repeat adds to
/// it; with "last" a repeat replaces the earlier value.
fn iniSet(m: *value.Map, key: []const u8, v: []const u8, d: Duplicates) void {
    switch (d) {
        .last => m.put(key, .{ .str = v }),
        .list => {
            if (m.get(key)) |old| {
                old.array.items.append(mem.gpa, .{ .str = v }) catch oom();
            } else {
                const arr = Value.newArray();
                arr.items.append(mem.gpa, .{ .str = v }) catch oom();
                m.put(key, .{ .array = arr });
            }
        },
    }
}

fn iniParse(ip: *Interp, raw: []const u8, d: Duplicates, path: ?[]const u8, span: Span) Error!Value {
    var items: std.ArrayList(ini.Item) = .empty;
    var failure: ini.Failure = .{};
    const text = withoutBom(raw);
    if (!ini.parse(mem.gpa, text, &items, &failure)) {
        return badText(ip, "INI", text, failure.line, failure.column, failure.message, whereIn(path), span);
    }
    const root = Value.newMap();
    var current = root;
    for (items.items) |it| switch (it) {
        .section => |name| {
            if (root.get(name)) |existing| {
                if (existing != .map) return ip.raise(span, "the section [{s}] has the name of a key that is set before it{s}", .{ name, whereIn(path) });
                current = existing.map;
            } else {
                const sec = Value.newMap();
                root.put(name, .{ .map = sec });
                current = sec;
            }
        },
        .pair => |p| {
            if (current == root) if (root.get(p.key)) |existing| if (existing == .map) {
                return ip.raise(span, "the key {s} has the name of a section{s}", .{ p.key, whereIn(path) });
            };
            iniSet(current, p.key, p.value, d);
        },
    };
    return .{ .map = root };
}

pub fn iniParseFn(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const d = try iniOptions(ip, args, 1, span);
    return iniParse(ip, try needStr(ip, args[0], span, "ini.parse: the text"), d, null, span);
}

pub fn iniLoad(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], span, "ini.load: the path");
    const d = try iniOptions(ip, args, 1, span);
    return iniParse(ip, try readText(ip, "ini.load", path, span), d, path, span);
}

fn iniScalar(ip: *Interp, key: []const u8, v: Value, span: Span) Error![]const u8 {
    if (v != .str) return ip.raise(span, "the value of {s} must be a string or an array of strings, got {s}; convert it with str() first", .{ key, v.typeName() });
    if (!ini.plainText(v.str)) return ip.raise(span, "the value of {s} has a line break, which an INI file cannot hold", .{key});
    return v.str;
}

fn iniPairs(ip: *Interp, out: *std.ArrayList(u8), m: *value.Map, in_section: bool, span: Span) Error!void {
    for (m.m.keys(), m.m.values()) |k, v| {
        if (v == .map) continue;
        if (!ini.validKey(k)) return ip.raise(span, "\"{s}\" cannot be a key in an INI file: no line breaks, `=` or `:`, and it cannot start with `;`, `#` or `[`", .{k});
        if (v == .array) {
            for (v.array.items.items) |el| ini.appendPair(mem.gpa, out, k, try iniScalar(ip, k, el, span));
        } else {
            ini.appendPair(mem.gpa, out, k, try iniScalar(ip, k, v, span));
        }
    }
    _ = in_section;
}

fn iniText(ip: *Interp, v: Value, span: Span) Error![]const u8 {
    if (v != .map) return ip.raise(span, "an INI file is written from a map, got {s}", .{v.typeName()});
    var out: std.ArrayList(u8) = .empty;
    try iniPairs(ip, &out, v.map, false, span);
    for (v.map.m.keys(), v.map.m.values()) |k, sec| {
        if (sec != .map) continue;
        if (k.len == 0 or !ini.plainText(k) or std.mem.indexOfScalar(u8, k, ']') != null) return ip.raise(span, "\"{s}\" cannot be a section name in an INI file", .{k});
        for (sec.map.m.keys(), sec.map.m.values()) |ik, iv| {
            if (iv == .map) return ip.raise(span, "[{s}] holds a map under {s}; an INI file has sections but nothing deeper", .{ k, ik });
        }
        if (out.items.len > 0) out.append(mem.gpa, '\n') catch oom();
        out.print(mem.gpa, "[{s}]\n", .{k}) catch oom();
        try iniPairs(ip, &out, sec.map, true, span);
    }
    return out.items;
}

pub fn iniStringify(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return .{ .str = try iniText(ip, args[0], span) };
}

/// The names of one map of an INI document (`iniText` has checked them).
fn iniWanted(out: *std.ArrayList(ini.Wanted), section: ?[]const u8, m: *value.Map) void {
    for (m.m.keys(), m.m.values()) |k, v| {
        if (v == .map) continue;
        var values: std.ArrayList([]const u8) = .empty;
        if (v == .array) {
            for (v.array.items.items) |el| values.append(mem.gpa, el.str) catch oom();
        } else values.append(mem.gpa, v.str) catch oom();
        out.append(mem.gpa, .{ .section = section, .key = k, .values = values.items, .list = v == .array }) catch oom();
    }
}

/// ini.save(path, map). An existing file is changed rather than written anew:
/// its comments and order stay. A file that does not parse is not overwritten.
pub fn iniSave(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], span, "ini.save: the path");
    // Checks every name and value first.
    const fresh = try iniText(ip, args[1], span);
    const old = try onDisk(ip, "ini.save", path, span) orelse {
        try writeText(ip, "ini.save", path, fresh, span);
        return .null_;
    };
    var sections: std.ArrayList([]const u8) = .empty;
    var want: std.ArrayList(ini.Wanted) = .empty;
    iniWanted(&want, null, args[1].map);
    for (args[1].map.m.keys(), args[1].map.m.values()) |k, v| {
        if (v != .map) continue;
        sections.append(mem.gpa, k) catch oom();
        iniWanted(&want, k, v.map);
    }
    var failure: ini.Failure = .{};
    const text = withoutBom(old);
    const new = ini.rewrite(mem.gpa, text, sections.items, want.items, &failure) orelse
        return inSave(ip, "ini.save", badText(ip, "INI", text, failure.line, failure.column, failure.message, mem.print(" in {s} (the file is left as it is)", .{path}), span));
    try writeChanged(ip, "ini.save", path, old, new, span);
    return .null_;
}

// ------------------------------------------------------------------- table

const TableOptions = struct {
    base: tablefmt.Options = .{},
    types: bool = false,
};

fn tableOptions(ip: *Interp, args: []const Value, span: Span) Error!TableOptions {
    var o: TableOptions = .{};
    if (args.len < 2) return o;
    if (args[1] != .map) return ip.raise(span, "table options are a map such as {{columns: [\"a\", \"b\"]}}, got {s}", .{args[1].typeName()});
    for (args[1].map.m.keys(), args[1].map.m.values()) |k, v| {
        if (std.mem.eql(u8, k, "columns")) {
            if (v != .array) return ip.raise(span, "the option columns is an array of names, got {s}", .{v.typeName()});
            var names: std.ArrayList([]const u8) = .empty;
            for (v.array.items.items) |n| names.append(mem.gpa, try needStr(ip, n, span, "a column name")) catch oom();
            if (names.items.len == 0) return ip.raise(span, "the option columns needs at least one name", .{});
            o.base.columns = names.items;
        } else if (std.mem.eql(u8, k, "skip")) {
            if (v != .int or v.int < 0) return ip.raise(span, "the option skip is a number of lines (0 or more)", .{});
            o.base.skip = @intCast(v.int);
        } else if (std.mem.eql(u8, k, "separator")) {
            const s = try needStr(ip, v, span, "the option separator");
            if (s.len != 1) return ip.raise(span, "the option separator is one character, got \"{s}\"", .{s});
            o.base.separator = s[0];
        } else if (std.mem.eql(u8, k, "fixed")) {
            if (v != .bool_) return ip.raise(span, "the option fixed is true or false, got {s}", .{v.typeName()});
            o.base.fixed = v.bool_;
        } else if (std.mem.eql(u8, k, "header")) {
            if (v != .bool_) return ip.raise(span, "the option header is true or false, got {s}", .{v.typeName()});
            o.base.header = v.bool_;
        } else if (std.mem.eql(u8, k, "types")) {
            if (v != .bool_) return ip.raise(span, "the option types is true or false, got {s}", .{v.typeName()});
            o.types = v.bool_;
        } else if (std.mem.eql(u8, k, "comment")) {
            const c = try needStr(ip, v, span, "the option comment");
            if (c.len == 0) return ip.raise(span, "the option comment is the text that starts a comment, such as \"#\"", .{});
            o.base.comment = c;
        } else if (std.mem.eql(u8, k, "quotes")) {
            if (v != .bool_) return ip.raise(span, "the option quotes is true or false, got {s}", .{v.typeName()});
            o.base.quotes = v.bool_;
        } else {
            return ip.raise(span, "table has no option \"{s}\"; the options are columns, skip, separator, fixed, header, types, comment and quotes", .{k});
        }
    }
    return o;
}

/// An int or a float when the whole text is one, else the text.
fn typed(s: []const u8) Value {
    if (s.len == 0) return .{ .str = s };
    for (s) |c| switch (c) {
        '0'...'9', '.', '-', '+', 'e', 'E' => {},
        else => return .{ .str = s },
    };
    if (!std.ascii.isDigit(s[s.len - 1]) and s[s.len - 1] != '.') return .{ .str = s };
    if (std.fmt.parseInt(i64, s, 10)) |n| {
        // "007" and "+5" stay text: they are names or codes more than numbers.
        const digits = std.mem.trimStart(u8, s, "-");
        if (s[0] == '+' or (digits.len > 1 and digits[0] == '0' and digits[1] != '.')) return .{ .str = s };
        return .{ .int = n };
    } else |_| {}
    if (std.mem.indexOfScalar(u8, s, '.') != null or std.mem.indexOfAny(u8, s, "eE") != null) {
        const f = std.fmt.parseFloat(f64, s) catch return .{ .str = s };
        if (std.math.isFinite(f) and !(s[0] == '+') and !(s[0] == '0' and s.len > 1 and s[1] != '.')) return .{ .float = f };
    }
    return .{ .str = s };
}

pub fn tableParse(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const text = try needStr(ip, args[0], span, "table.parse: the text");
    const o = try tableOptions(ip, args, span);
    var failure: tablefmt.Failure = .{};
    const t = tablefmt.parse(mem.gpa, text, o.base, &failure) orelse return ip.raise(span, "table.parse: {s}", .{failure.message});
    const out = Value.newArray();
    for (t.rows) |row| {
        const m = Value.newMap();
        for (t.names, 0..) |name, i| {
            const cell: []const u8 = if (i < row.len) row[i] else "";
            m.put(name, if (o.types) typed(cell) else .{ .str = cell });
        }
        out.items.append(mem.gpa, .{ .map = m }) catch oom();
    }
    return .{ .array = out };
}

test "typed cells" {
    try std.testing.expectEqual(@as(i64, 42), typed("42").int);
    try std.testing.expectEqual(@as(i64, -7), typed("-7").int);
    try std.testing.expectEqual(@as(f64, 12.5), typed("12.5").float);
    try std.testing.expectEqualStrings("007", typed("007").str);
    try std.testing.expectEqualStrings("49%", typed("49%").str);
    try std.testing.expectEqualStrings("inf", typed("inf").str);
    try std.testing.expectEqualStrings("1e", typed("1e").str);
    try std.testing.expectEqualStrings("", typed("").str);
    try std.testing.expectEqualStrings("-", typed("-").str);
    try std.testing.expectEqual(@as(f64, 0.5), typed("0.5").float);
}
