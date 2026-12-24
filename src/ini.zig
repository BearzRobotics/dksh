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

/// One name the rewritten file is to hold: its values in order. `list` is
/// false for a name given as one value, not as an array.
pub const Wanted = struct { section: ?[]const u8, key: []const u8, values: []const []const u8, list: bool };

const Kind = enum { other, header, pair };

const Line = struct {
    /// Without the line break.
    text: []const u8,
    cr: bool,
    kind: Kind = .other,
    section: ?[]const u8 = null,
    key: []const u8 = "",
    value: []const u8 = "",
    drop: bool = false,
    /// What stands in the line's place; null keeps it.
    new: ?[]const u8 = null,
    /// Lines to add after this one.
    add: std.ArrayList(u8) = .empty,
};

fn sameSection(a: ?[]const u8, b: ?[]const u8) bool {
    if (a == null or b == null) return a == null and b == null;
    return std.mem.eql(u8, a.?, b.?);
}

/// The line `l` holding `v` instead: the name, the delimiter, the spacing and
/// quotes stay.
fn changed(gpa: std.mem.Allocator, l: Line, v: []const u8) []const u8 {
    const eq = std.mem.indexOfAny(u8, l.text, "=:").?;
    var at = eq + 1;
    while (at < l.text.len and blank(l.text[at])) at += 1;
    const end = std.mem.trimEnd(u8, l.text, " \t").len;
    const quoted = end >= at + 2 and l.text[at] == '"' and l.text[end - 1] == '"';
    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(gpa, l.text[0..at]) catch @panic("out of memory");
    // `key =` with nothing after it: space the value as the name is spaced.
    if (at == eq + 1 and at == l.text.len and eq > 0 and blank(l.text[eq - 1])) out.append(gpa, ' ') catch @panic("out of memory");
    if (quoted or needsQuotes(v)) {
        out.print(gpa, "\"{s}\"", .{v}) catch @panic("out of memory");
    } else {
        out.appendSlice(gpa, v) catch @panic("out of memory");
    }
    return out.items;
}

/// `old` changed to hold what is wanted: comment lines, blank lines and the
/// order stay. A name or section not wanted loses its lines; a new name goes
/// after the last one of its section, a new section at the end. A name given
/// once or more stays as it is while its value (the last one, or all of them
/// for a list) is the wanted one. Null, with `failure` set, when `old` does
/// not parse.
pub fn rewrite(gpa: std.mem.Allocator, old: []const u8, sections: []const []const u8, want: []const Wanted, failure: *Failure) ?[]const u8 {
    var items: std.ArrayList(Item) = .empty;
    if (!parse(gpa, old, &items, failure)) return null;

    var lines: std.ArrayList(Line) = .empty;
    var split = std.mem.splitScalar(u8, old, '\n');
    var next: usize = 0;
    var section: ?[]const u8 = null;
    while (split.next()) |raw| {
        if (split.index == null and raw.len == 0) break;
        const cr = raw.len > 0 and raw[raw.len - 1] == '\r';
        var l: Line = .{ .text = if (cr) raw[0 .. raw.len - 1] else raw, .cr = cr };
        const bare = std.mem.trim(u8, raw, " \t\r");
        // Every line that is not blank or a comment is one item, in order.
        if (bare.len > 0 and bare[0] != ';' and bare[0] != '#') {
            switch (items.items[next]) {
                .section => |name| {
                    section = name;
                    l.kind = .header;
                },
                .pair => |p| {
                    l.kind = .pair;
                    l.key = p.key;
                    l.value = p.value;
                },
            }
            next += 1;
        }
        l.section = section;
        lines.append(gpa, l) catch @panic("out of memory");
    }
    const ls = lines.items;

    // Sections and names that are to go.
    for (ls) |*l| switch (l.kind) {
        .header => l.drop = for (sections) |s| {
            if (std.mem.eql(u8, s, l.section.?)) break false;
        } else true,
        .pair => l.drop = for (want) |w| {
            if (sameSection(w.section, l.section) and std.mem.eql(u8, w.key, l.key)) break false;
        } else true,
        .other => {},
    };

    var front: std.ArrayList(u8) = .empty;
    var tail: std.ArrayList(u8) = .empty;
    const eol: []const u8 = if (ls.len > 0 and ls[0].cr) "\r\n" else "\n";
    var at: std.ArrayList(usize) = .empty;
    for (want) |w| {
        at.clearRetainingCapacity();
        for (ls, 0..) |l, i| {
            if (l.kind == .pair and sameSection(w.section, l.section) and std.mem.eql(u8, w.key, l.key)) at.append(gpa, i) catch @panic("out of memory");
        }
        var more: []const []const u8 = w.values;
        if (at.items.len > 0) {
            if (!w.list) {
                const final = at.items[at.items.len - 1];
                if (std.mem.eql(u8, ls[final].value, w.values[0])) continue;
                for (at.items[0 .. at.items.len - 1]) |i| ls[i].drop = true;
                ls[final].new = changed(gpa, ls[final], w.values[0]);
                continue;
            }
            for (at.items, 0..) |i, k| {
                if (k >= w.values.len) {
                    ls[i].drop = true;
                } else if (!std.mem.eql(u8, ls[i].value, w.values[k])) {
                    ls[i].new = changed(gpa, ls[i], w.values[k]);
                }
            }
            more = w.values[@min(at.items.len, w.values.len)..];
        }
        if (more.len == 0) continue;
        var text: std.ArrayList(u8) = .empty;
        for (more) |v| {
            appendPair(gpa, &text, w.key, v);
            if (eol.len == 2) text.insert(gpa, text.items.len - 1, '\r') catch @panic("out of memory");
        }
        // After the last line of its name, else of its section.
        var after: ?usize = if (at.items.len > 0) at.items[at.items.len - 1] else null;
        if (after == null) for (ls, 0..) |l, i| {
            if (l.kind != .other and sameSection(w.section, l.section)) after = i;
        };
        if (after) |i| {
            ls[i].add.appendSlice(gpa, text.items) catch @panic("out of memory");
        } else if (w.section == null) {
            front.appendSlice(gpa, text.items) catch @panic("out of memory");
        }
    }
    for (sections) |s| {
        const there = for (ls) |l| {
            if (l.kind == .header and std.mem.eql(u8, l.section.?, s)) break true;
        } else false;
        if (there) continue;
        tail.print(gpa, "{s}[{s}]{s}", .{ eol, s, eol }) catch @panic("out of memory");
        for (want) |w| {
            if (!sameSection(w.section, s)) continue;
            for (w.values) |v| {
                appendPair(gpa, &tail, w.key, v);
                if (eol.len == 2) tail.insert(gpa, tail.items.len - 1, '\r') catch @panic("out of memory");
            }
        }
    }

    // The first names of a file that had none before its sections go above
    // the first header and the comment lines that sit right on it.
    var front_at: usize = ls.len;
    for (ls, 0..) |l, i| {
        if (l.kind != .header) continue;
        front_at = i;
        while (front_at > 0 and ls[front_at - 1].kind == .other and std.mem.trim(u8, ls[front_at - 1].text, " \t").len > 0) front_at -= 1;
        break;
    }

    var out: std.ArrayList(u8) = .empty;
    const unended = old.len > 0 and old[old.len - 1] != '\n';
    // Removing lines must not leave two blank lines where there was one.
    var removed = false;
    var blanked = false;
    for (ls, 0..) |l, i| {
        if (i == front_at) out.appendSlice(gpa, front.items) catch @panic("out of memory");
        const last = i + 1 == ls.len;
        const empty = std.mem.trim(u8, l.text, " \t").len == 0;
        if (l.drop) removed = true;
        const twice = empty and blanked and removed;
        if (!l.drop and !empty) removed = false;
        if (!l.drop) blanked = empty;
        if (!l.drop and !twice) {
            out.appendSlice(gpa, l.new orelse l.text) catch @panic("out of memory");
            if (!(last and unended and l.add.items.len == 0)) {
                out.appendSlice(gpa, if (l.cr or last and unended) eol else "\n") catch @panic("out of memory");
            }
        }
        out.appendSlice(gpa, l.add.items) catch @panic("out of memory");
    }
    if (front_at == ls.len) {
        if (front.items.len > 0 and out.items.len > 0 and out.items[out.items.len - 1] != '\n') out.appendSlice(gpa, eol) catch @panic("out of memory");
        out.appendSlice(gpa, front.items) catch @panic("out of memory");
    }
    if (tail.items.len > 0) {
        var t: []const u8 = tail.items;
        if (out.items.len > 0 and out.items[out.items.len - 1] != '\n') out.appendSlice(gpa, eol) catch @panic("out of memory");
        // One blank line before a new section, none at the top of a file.
        if (out.items.len == 0 or std.mem.endsWith(u8, out.items, "\n\n") or std.mem.endsWith(u8, out.items, "\n\r\n")) t = t[eol.len..];
        out.appendSlice(gpa, t) catch @panic("out of memory");
    }
    return out.items;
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
