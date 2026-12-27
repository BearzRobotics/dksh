// SPDX-License-Identifier: GPL-2.0-or-later
//! CSV (RFC 4180) and TSV, as records with the first line naming the fields.
//!
//! CSV fields are quoted as needed. TSV has no quoting, as its definition has
//! none: a value with a tab or a line break cannot be written.

const std = @import("std");
const mem = @import("mem.zig");
const value = @import("value.zig");
const json = @import("json.zig");

const Value = value.Value;
const Out = std.ArrayList(u8);

pub const Kind = enum { csv, tsv };

fn oom() noreturn {
    @panic("out of memory");
}

pub const Failure = struct { line: usize, message: []const u8 };

/// One row from `text` at `pos.*`; null at the end. With `quoting`, a field
/// may be quoted, and `quoted` is told for each field whether it was.
pub fn row(sep: u8, quoting: bool, text: []const u8, pos: *usize, line: *usize, quoted: ?*std.ArrayList(bool), failure: *Failure) error{Bad}!?[]const []const u8 {
    var i = pos.*;
    if (i >= text.len) return null;
    var fields: std.ArrayList([]const u8) = .empty;
    while (true) {
        var cell: Out = .empty;
        if (quoted) |q| q.append(mem.gpa, quoting and i < text.len and text[i] == '"') catch oom();
        if (quoting and i < text.len and text[i] == '"') {
            const opened = line.*;
            i += 1;
            while (true) {
                if (i >= text.len) {
                    failure.* = .{ .line = opened, .message = "a quoted field is not closed" };
                    return error.Bad;
                }
                if (text[i] == '"') {
                    if (i + 1 < text.len and text[i + 1] == '"') {
                        cell.append(mem.gpa, '"') catch oom();
                        i += 2;
                        continue;
                    }
                    i += 1;
                    break;
                }
                if (text[i] == '\n') line.* += 1;
                cell.append(mem.gpa, text[i]) catch oom();
                i += 1;
            }
            if (i < text.len and text[i] == '\r' and (i + 1 == text.len or text[i + 1] == '\n')) i += 1;
            if (i < text.len and text[i] != sep and text[i] != '\n') {
                failure.* = .{ .line = line.*, .message = "text after a closing quote" };
                return error.Bad;
            }
        } else {
            const start = i;
            while (i < text.len and text[i] != sep and text[i] != '\n') i += 1;
            var end = i;
            if (end > start and text[end - 1] == '\r' and (i == text.len or text[i] == '\n')) end -= 1;
            cell.appendSlice(mem.gpa, text[start..end]) catch oom();
        }
        fields.append(mem.gpa, cell.items) catch oom();
        if (i < text.len and text[i] == sep) {
            i += 1;
            continue;
        }
        break;
    }
    if (i < text.len) i += 1; // the newline
    line.* += 1;
    pos.* = i;
    return fields.items;
}

/// A field as the value it looks like: an integer (`-?(0|[1-9][0-9]*)` that
/// fits), a float (a fraction and/or exponent, finite), or `true`/`false` in
/// any case. Anything else, including "", "007", "+5" and "1e999", is text.
pub fn convert(s: []const u8) Value {
    if (s.len == 0) return .{ .str = s };
    if (std.ascii.eqlIgnoreCase(s, "true")) return .{ .bool_ = true };
    if (std.ascii.eqlIgnoreCase(s, "false")) return .{ .bool_ = false };
    const first = if (s[0] == '-') s[1..] else s;
    if (first.len == 0 or !std.ascii.isDigit(first[0])) return .{ .str = s };
    var i: usize = 0;
    while (i < first.len and std.ascii.isDigit(first[i])) i += 1;
    const whole = first[0..i];
    if (whole.len > 1 and whole[0] == '0') return .{ .str = s };
    if (i == first.len) {
        const n = std.fmt.parseInt(i64, s, 10) catch return .{ .str = s };
        return .{ .int = n };
    }
    if (first[i] == '.') {
        i += 1;
        const at = i;
        while (i < first.len and std.ascii.isDigit(first[i])) i += 1;
        if (i == at) return .{ .str = s };
    }
    if (i < first.len and (first[i] == 'e' or first[i] == 'E')) {
        i += 1;
        if (i < first.len and (first[i] == '+' or first[i] == '-')) i += 1;
        const at = i;
        while (i < first.len and std.ascii.isDigit(first[i])) i += 1;
        if (i == at) return .{ .str = s };
    }
    if (i != first.len) return .{ .str = s };
    const f = std.fmt.parseFloat(f64, s) catch return .{ .str = s };
    if (!std.math.isFinite(f)) return .{ .str = s };
    return .{ .float = f };
}

/// Records, one per line after the first. Every row has the header's length.
/// With `types`, numbers and booleans come back as such (see `convert`);
/// quoted fields stay text.
pub fn parse(kind: Kind, text: []const u8, types: bool, failure: *Failure) ?*value.Array {
    var data = text;
    if (std.mem.startsWith(u8, data, "\xef\xbb\xbf")) data = data[3..];
    var pos: usize = 0;
    var line: usize = 1;
    const out = Value.newArray();
    const sep: u8 = if (kind == .csv) ',' else '\t';
    const quoting = kind == .csv;
    const header = (row(sep, quoting, data, &pos, &line, null, failure) catch return null) orelse return out;
    var quoted: std.ArrayList(bool) = .empty;
    for (header, 0..) |name, i| {
        for (header[0..i]) |other| if (std.mem.eql(u8, name, other)) {
            failure.* = .{ .line = 1, .message = mem.print("two fields are named \"{s}\"", .{name}) };
            return null;
        };
    }
    out.columns = header;
    while (true) {
        const at = line;
        quoted.clearRetainingCapacity();
        const fields = (row(sep, quoting, data, &pos, &line, if (types) &quoted else null, failure) catch return null) orelse break;
        // A blank line is no record (unless there is only one column).
        if (fields.len == 1 and fields[0].len == 0 and header.len > 1) continue;
        if (fields.len != header.len) {
            failure.* = .{ .line = at, .message = mem.print("{d} fields where the first line has {d}", .{ fields.len, header.len }) };
            return null;
        }
        const m = Value.newMap();
        for (header, fields, 0..) |name, f, i| m.put(name, if (types and !quoted.items[i]) convert(f) else .{ .str = f });
        out.items.append(mem.gpa, .{ .map = m }) catch oom();
    }
    return out;
}

/// Append one value; the message says why it cannot be written.
pub fn field(kind: Kind, out: *Out, v: Value) ?[]const u8 {
    var text: []const u8 = "";
    switch (v) {
        .null_ => {},
        .str => |s| text = s,
        .map, .array => {
            var j: Out = .empty;
            if (json.stringify(&j, v, 0, 0)) |bad| return mem.print("cannot write {s}", .{bad});
            text = j.items;
        },
        .int, .float, .bool_, .datetime, .enum_value => text = value.toDisplayString(v),
        else => return mem.print("cannot write {s}", .{v.typeName()}),
    }
    if (kind == .tsv) {
        if (std.mem.indexOfAny(u8, text, "\t\r\n") != null) return "TSV cannot hold a tab or a line break; write CSV instead";
        out.appendSlice(mem.gpa, text) catch oom();
        return null;
    }
    const quote = std.mem.indexOfAny(u8, text, ",\"\r\n") != null or
        (text.len > 0 and (text[0] == ' ' or text[text.len - 1] == ' '));
    if (!quote) {
        out.appendSlice(mem.gpa, text) catch oom();
        return null;
    }
    out.append(mem.gpa, '"') catch oom();
    for (text) |c| {
        if (c == '"') out.append(mem.gpa, '"') catch oom();
        out.append(mem.gpa, c) catch oom();
    }
    out.append(mem.gpa, '"') catch oom();
    return null;
}

test "quoting" {
    var failure: Failure = undefined;
    const a = parse(.csv, "a,b\r\n\"x,\"\"y\"\"\nz\",\r\n", false, &failure).?;
    try std.testing.expectEqual(@as(usize, 1), a.items.items.len);
    try std.testing.expectEqualStrings("x,\"y\"\nz", a.items.items[0].map.get("a").?.str);
    try std.testing.expectEqualStrings("", a.items.items[0].map.get("b").?.str);
    try std.testing.expect(parse(.csv, "a\n\"open", false, &failure) == null);
    try std.testing.expect(parse(.csv, "a,b\n1\n", false, &failure) == null);
}

test "convert" {
    try std.testing.expectEqual(@as(i64, 42), convert("42").int);
    try std.testing.expectEqual(@as(i64, -7), convert("-7").int);
    try std.testing.expectEqual(@as(f64, 2.5), convert("2.5").float);
    try std.testing.expectEqual(@as(f64, 1e3), convert("1e3").float);
    try std.testing.expect(convert("TRUE").bool_);
    try std.testing.expect(!convert("false").bool_);
    for ([_][]const u8{ "", "007", "+5", "1e999", ".5", "5.", "1,5", "0x10", "-", "nan", "inf", "99999999999999999999", " 1", "1 " }) |t|
        try std.testing.expect(convert(t) == .str);
}

test "types" {
    var failure: Failure = undefined;
    const a = parse(.csv, "n,f,b,t,q\n3,1.5,true,x,\"4\"\n", true, &failure).?;
    const m = a.items.items[0].map;
    try std.testing.expectEqual(@as(i64, 3), m.get("n").?.int);
    try std.testing.expectEqual(@as(f64, 1.5), m.get("f").?.float);
    try std.testing.expect(m.get("b").?.bool_);
    try std.testing.expectEqualStrings("x", m.get("t").?.str);
    try std.testing.expectEqualStrings("4", m.get("q").?.str);
}
