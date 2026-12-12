// SPDX-License-Identifier: GPL-2.0-or-later
//! INI files: `.ini` and `.conf` files, systemd units, `.gitconfig`, `.desktop`.
//! Pure text in, items out; nothing here touches the system.
//!
//! `[section]` lines start a section; keys before the first one belong to no
//! section. `key=value` and `key: value` (whichever comes first) set a key; the
//! name and the value are trimmed, and a value inside double quotes loses them.
//! A line that starts with `;` or `#` is a comment. There are no comments after
//! a value, no continuation lines and no types: every value is text.

const std = @import("std");

pub const Item = union(enum) {
    section: []const u8,
    pair: struct { key: []const u8, value: []const u8 },
};

pub const Failure = struct {
    line: usize = 0,
    column: usize = 1,
    message: []const u8 = "",
};

fn fail(f: *Failure, line: usize, column: usize, message: []const u8) bool {
    f.* = .{ .line = line, .column = column, .message = message };
    return false;
}

fn blank(c: u8) bool {
    return c == ' ' or c == '\t';
}

pub fn parse(gpa: std.mem.Allocator, text: []const u8, items: *std.ArrayList(Item), failure: *Failure) bool {
    var line_no: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        line_no += 1;
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == ';' or line[0] == '#') continue;
        if (line[0] == '[') {
            const close = std.mem.indexOfScalar(u8, line, ']') orelse return fail(failure, line_no, line.len + 1, "this section header is missing its `]`");
            if (std.mem.trim(u8, line[close + 1 ..], " \t").len != 0) return fail(failure, line_no, close + 2, "text after the `]`");
            const name = std.mem.trim(u8, line[1..close], " \t");
            if (name.len == 0) return fail(failure, line_no, 2, "a section needs a name");
            items.append(gpa, .{ .section = name }) catch @panic("out of memory");
            continue;
        }
        const eq = std.mem.indexOfAny(u8, line, "=:") orelse return fail(failure, line_no, 1, "expected `key = value` or a `[section]`");
        const key = std.mem.trimEnd(u8, line[0..eq], " \t");
        if (key.len == 0) return fail(failure, line_no, 1, "a line needs a key before the `=`");
        var value = std.mem.trim(u8, line[eq + 1 ..], " \t");
        if (value.len >= 2 and value[0] == '"' and value[value.len - 1] == '"') value = value[1 .. value.len - 1];
        items.append(gpa, .{ .pair = .{ .key = key, .value = value } }) catch @panic("out of memory");
    }
    return true;
}

/// Whether a value must be written inside double quotes to read back the same.
pub fn needsQuotes(v: []const u8) bool {
    if (v.len == 0) return false;
    return blank(v[0]) or blank(v[v.len - 1]) or v[0] == '"';
}

/// Whether the text can be written as a key or a value (no line break).
pub fn plainText(s: []const u8) bool {
    return std.mem.indexOfAny(u8, s, "\r\n") == null;
}

/// Whether `key` can be written as a key: not empty, no line break, none of
/// `=` and `:`, no edge blanks, and it does not start like a comment or section.
pub fn validKey(key: []const u8) bool {
    if (key.len == 0 or !plainText(key)) return false;
    if (blank(key[0]) or blank(key[key.len - 1])) return false;
    if (key[0] == ';' or key[0] == '#' or key[0] == '[') return false;
    return std.mem.indexOfAny(u8, key, "=:") == null;
}

pub fn appendPair(gpa: std.mem.Allocator, out: *std.ArrayList(u8), key: []const u8, v: []const u8) void {
    out.appendSlice(gpa, key) catch @panic("out of memory");
    out.appendSlice(gpa, " = ") catch @panic("out of memory");
    if (needsQuotes(v)) {
        out.append(gpa, '"') catch @panic("out of memory");
        out.appendSlice(gpa, v) catch @panic("out of memory");
        out.append(gpa, '"') catch @panic("out of memory");
    } else {
        out.appendSlice(gpa, v) catch @panic("out of memory");
    }
    out.append(gpa, '\n') catch @panic("out of memory");
}

// ------------------------------------------------------------------- tests

test "a systemd unit and a conf file" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    var items: std.ArrayList(Item) = .empty;
    var f: Failure = .{};
    const text =
        \\# top comment
        \\name = global
        \\
        \\[Unit]
        \\Description=A thing
        \\After=network.target
        \\
        \\[Service]
        \\ExecStart=/bin/true
        \\ExecStart=/bin/false
        \\; another comment
        \\Environment: "A=1 B=2"
        \\Path = http://x/y?a=b
        \\Empty =
        \\
    ;
    try std.testing.expect(parse(gpa, text, &items, &f));
    try std.testing.expectEqual(@as(usize, 10), items.items.len);
    try std.testing.expectEqualStrings("name", items.items[0].pair.key);
    try std.testing.expectEqualStrings("Unit", items.items[1].section);
    try std.testing.expectEqualStrings("A thing", items.items[2].pair.value);
    try std.testing.expectEqualStrings("A=1 B=2", items.items[7].pair.value);
    try std.testing.expectEqualStrings("http://x/y?a=b", items.items[8].pair.value);
    try std.testing.expectEqualStrings("", items.items[9].pair.value);
}

test "bad lines say where" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    const cases = [_]struct { text: []const u8, line: usize }{
        .{ .text = "[a]\nnothing here\n", .line = 2 },
        .{ .text = "[open\n", .line = 1 },
        .{ .text = "\n[a] x\n", .line = 2 },
        .{ .text = "= v\n", .line = 1 },
        .{ .text = "[ ]\n", .line = 1 },
    };
    for (cases) |c| {
        var items: std.ArrayList(Item) = .empty;
        var f: Failure = .{};
        try std.testing.expect(!parse(gpa, c.text, &items, &f));
        try std.testing.expectEqual(c.line, f.line);
    }
}

test "quotes keep edge blanks" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    var out: std.ArrayList(u8) = .empty;
    appendPair(gpa, &out, "a", " padded ");
    appendPair(gpa, &out, "b", "\"quoted\"");
    appendPair(gpa, &out, "c", "plain");
    var items: std.ArrayList(Item) = .empty;
    var f: Failure = .{};
    try std.testing.expect(parse(gpa, out.items, &items, &f));
    try std.testing.expectEqualStrings(" padded ", items.items[0].pair.value);
    try std.testing.expectEqualStrings("\"quoted\"", items.items[1].pair.value);
    try std.testing.expectEqualStrings("plain", items.items[2].pair.value);
}
