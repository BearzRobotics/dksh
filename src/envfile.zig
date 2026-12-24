// SPDX-License-Identifier: GPL-2.0-or-later
//! `KEY=value` files: /etc/os-release, /etc/default/*, /etc/environment, `.env`.
//! Pure text in, entries out; nothing here touches the system.
//!
//! A line is `KEY=value`, with an optional `export ` before the key. `#` starts
//! a comment, at the start of a line or after a space following an unquoted
//! value. Single quotes keep everything literally. Double quotes read the
//! escapes `\"`, `\\`, `\n`, `\$` and `` \` ``; any other backslash stays. An
//! unquoted value runs to the end of the line, and a backslash in it stays.
//! Nothing is expanded: `$HOME` is the five characters `$HOME`.

const std = @import("std");

pub const Entry = struct {
    key: []const u8,
    value: []const u8,
    /// Where it is, for `rewrite`: the line (from 0) and the value's own bytes
    /// in it, quotes included.
    line: usize = 0,
    at: usize = 0,
    end: usize = 0,
};

pub const Failure = struct {
    line: usize = 0,
    column: usize = 1,
    message: []const u8 = "",
};

fn isKeyStart(c: u8) bool {
    return std.ascii.isAlphabetic(c) or c == '_';
}

fn isKeyChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '.' or c == '-';
}

pub fn validKey(key: []const u8) bool {
    if (key.len == 0 or !isKeyStart(key[0])) return false;
    for (key[1..]) |c| if (!isKeyChar(c)) return false;
    return true;
}

fn fail(f: *Failure, line: usize, column: usize, message: []const u8) bool {
    f.* = .{ .line = line, .column = column, .message = message };
    return false;
}

fn blank(c: u8) bool {
    return c == ' ' or c == '\t';
}

/// Read `text` into `entries`, in file order (a repeated key gives a second
/// entry; the caller decides that the last one wins). False, with `failure`
/// set, for a line that is not an assignment.
pub fn parse(gpa: std.mem.Allocator, text: []const u8, entries: *std.ArrayList(Entry), failure: *Failure) bool {
    var line_no: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        line_no += 1;
        const line = std.mem.trimEnd(u8, raw, "\r");
        var i: usize = 0;
        while (i < line.len and blank(line[i])) i += 1;
        if (i == line.len or line[i] == '#') continue;
        if (std.mem.startsWith(u8, line[i..], "export") and i + 6 < line.len and blank(line[i + 6])) {
            i += 6;
            while (i < line.len and blank(line[i])) i += 1;
        }
        const key_start = i;
        if (i >= line.len or !isKeyStart(line[i])) return fail(failure, line_no, i + 1, "expected a name such as KEY=value");
        while (i < line.len and isKeyChar(line[i])) i += 1;
        const key = line[key_start..i];
        while (i < line.len and blank(line[i])) i += 1;
        if (i >= line.len or line[i] != '=') return fail(failure, line_no, i + 1, "expected `=` after the name");
        i += 1;
        while (i < line.len and blank(line[i])) i += 1;
        const value = readValue(gpa, line, i, line_no, failure) orelse return false;
        const end = switch (if (i < line.len) line[i] else 0) {
            '\'' => std.mem.indexOfScalarPos(u8, line, i + 1, '\'').? + 1,
            '"' => closingQuote(line, i) + 1,
            else => i + value.len,
        };
        entries.append(gpa, .{ .key = key, .value = value, .line = line_no - 1, .at = i, .end = end }) catch @panic("out of memory");
    }
    return true;
}

/// The value that starts at `line[from]`.
fn readValue(gpa: std.mem.Allocator, line: []const u8, from: usize, line_no: usize, failure: *Failure) ?[]const u8 {
    if (from >= line.len) return "";
    const q = line[from];
    if (q == '\'') {
        const start = from + 1;
        const end = std.mem.indexOfScalarPos(u8, line, start, '\'') orelse {
            _ = fail(failure, line_no, from + 1, "this single quote is never closed");
            return null;
        };
        if (!restIsBlank(line, end + 1)) {
            _ = fail(failure, line_no, end + 2, "text after the closing quote");
            return null;
        }
        return line[start..end];
    }
    if (q == '"') {
        var out: std.ArrayList(u8) = .empty;
        var j = from + 1;
        while (j < line.len) : (j += 1) {
            const c = line[j];
            if (c == '"') {
                if (!restIsBlank(line, j + 1)) {
                    _ = fail(failure, line_no, j + 2, "text after the closing quote");
                    return null;
                }
                return out.items;
            }
            if (c == '\\' and j + 1 < line.len) {
                const n = line[j + 1];
                const plain: ?u8 = switch (n) {
                    '"', '\\', '$', '`' => n,
                    'n' => '\n',
                    else => null,
                };
                if (plain) |p| {
                    out.append(gpa, p) catch @panic("out of memory");
                    j += 1;
                    continue;
                }
            }
            out.append(gpa, c) catch @panic("out of memory");
        }
        _ = fail(failure, line_no, from + 1, "this double quote is never closed");
        return null;
    }
    // Unquoted: to the end of the line, less a comment that follows a space.
    var end = line.len;
    var j = from;
    while (j < line.len) : (j += 1) {
        if (line[j] == '#' and j > from and blank(line[j - 1])) {
            end = j;
            break;
        }
    }
    return std.mem.trimEnd(u8, line[from..end], " \t");
}

/// The `"` that closes the one at `line[from]` (the line has one).
fn closingQuote(line: []const u8, from: usize) usize {
    var j = from + 1;
    while (j < line.len) : (j += 1) {
        if (line[j] == '"') return j;
        if (line[j] == '\\') j += 1;
    }
    unreachable;
}

/// `old` changed to hold `want` (names and values, no name twice): comment
/// lines, blank lines, the order, `export` and comments after a value stay; a
/// name not wanted loses its lines; a new name goes at the end. A name given
/// more than once stays as it is while its last value is the wanted one, and
/// is otherwise written once. Null, with `failure` set, when `old` does not
/// parse.
pub fn rewrite(gpa: std.mem.Allocator, old: []const u8, want: []const Entry, failure: *Failure) ?[]const u8 {
    var entries: std.ArrayList(Entry) = .empty;
    if (!parse(gpa, old, &entries, failure)) return null;
    var wanted: std.StringHashMapUnmanaged([]const u8) = .empty;
    for (want) |w| wanted.put(gpa, w.key, w.value) catch @panic("out of memory");
    var last: std.StringHashMapUnmanaged(Entry) = .empty;
    for (entries.items) |e| last.put(gpa, e.key, e) catch @panic("out of memory");

    const crlf = if (std.mem.indexOfScalar(u8, old, '\n')) |n| n > 0 and old[n - 1] == '\r' else false;
    var out: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, old, '\n');
    var n: usize = 0;
    var next: usize = 0;
    while (lines.next()) |raw| : (n += 1) {
        if (lines.index == null and raw.len == 0) break;
        const ended = lines.index != null;
        const entry: ?Entry = if (next < entries.items.len and entries.items[next].line == n) entries.items[next] else null;
        if (entry) |e| {
            next += 1;
            const value = wanted.get(e.key) orelse continue;
            const final = last.get(e.key).?;
            if (!std.mem.eql(u8, final.value, value)) {
                if (final.line != n) continue;
                const line = std.mem.trimEnd(u8, raw, "\r");
                out.appendSlice(gpa, line[0..e.at]) catch @panic("out of memory");
                appendValue(gpa, &out, value, if (e.at < line.len) line[e.at] else 0);
                out.appendSlice(gpa, line[e.end..]) catch @panic("out of memory");
                if (line.len != raw.len) out.append(gpa, '\r') catch @panic("out of memory");
                if (ended) out.append(gpa, '\n') catch @panic("out of memory");
                continue;
            }
        }
        out.appendSlice(gpa, raw) catch @panic("out of memory");
        if (ended) out.append(gpa, '\n') catch @panic("out of memory");
    }
    for (want) |w| {
        if (last.contains(w.key)) continue;
        if (out.items.len > 0 and out.items[out.items.len - 1] != '\n') out.appendSlice(gpa, if (crlf) "\r\n" else "\n") catch @panic("out of memory");
        appendEntry(gpa, &out, w.key, w.value);
        if (crlf) out.insert(gpa, out.items.len - 1, '\r') catch @panic("out of memory");
    }
    return out.items;
}

/// A changed value, in the quotes the old one had when those can hold it.
fn appendValue(gpa: std.mem.Allocator, out: *std.ArrayList(u8), v: []const u8, old_quote: u8) void {
    if (old_quote == '\'' and std.mem.indexOfAny(u8, v, "'\r\n") == null) {
        out.print(gpa, "'{s}'", .{v}) catch @panic("out of memory");
    } else if (old_quote == '"' or needsQuotes(v) and v.len > 0) {
        appendQuoted(gpa, out, v);
    } else if (v.len > 0) {
        out.appendSlice(gpa, v) catch @panic("out of memory");
    } else if (old_quote != 0) {
        out.appendSlice(gpa, "\"\"") catch @panic("out of memory");
    }
}

/// After a closing quote only blanks or a comment may follow.
fn restIsBlank(line: []const u8, from: usize) bool {
    var j = from;
    while (j < line.len and blank(line[j])) j += 1;
    if (j == line.len) return true;
    return line[j] == '#' and j > from;
}

/// Whether a value needs quotes to read back the same.
pub fn needsQuotes(v: []const u8) bool {
    if (v.len == 0) return true;
    if (blank(v[0]) or blank(v[v.len - 1])) return true;
    for (v) |c| switch (c) {
        ' ', '\t', '"', '\'', '#', '$', '`', '\\', '\n', '\r' => return true,
        else => {},
    };
    return false;
}

/// Append `KEY=value` and a newline; the value is quoted only when it has to be.
pub fn appendEntry(gpa: std.mem.Allocator, out: *std.ArrayList(u8), key: []const u8, v: []const u8) void {
    out.appendSlice(gpa, key) catch @panic("out of memory");
    out.append(gpa, '=') catch @panic("out of memory");
    if (needsQuotes(v)) {
        appendQuoted(gpa, out, v);
    } else {
        out.appendSlice(gpa, v) catch @panic("out of memory");
    }
    out.append(gpa, '\n') catch @panic("out of memory");
}

fn appendQuoted(gpa: std.mem.Allocator, out: *std.ArrayList(u8), v: []const u8) void {
    out.append(gpa, '"') catch @panic("out of memory");
    for (v) |c| {
        switch (c) {
            '"', '\\', '$', '`' => {
                out.append(gpa, '\\') catch @panic("out of memory");
                out.append(gpa, c) catch @panic("out of memory");
            },
            '\n' => out.appendSlice(gpa, "\\n") catch @panic("out of memory"),
            else => out.append(gpa, c) catch @panic("out of memory"),
        }
    }
    out.append(gpa, '"') catch @panic("out of memory");
}

// ------------------------------------------------------------------- tests

fn parsed(gpa: std.mem.Allocator, text: []const u8, list: *std.ArrayList(Entry)) !void {
    var f: Failure = .{};
    try std.testing.expect(parse(gpa, text, list, &f));
}

test "an os-release file" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    var list: std.ArrayList(Entry) = .empty;
    try parsed(gpa,
        \\PRETTY_NAME="Ubuntu 26.04.1 LTS"
        \\NAME="Ubuntu"
        \\VERSION_ID="26.04"
        \\ID=ubuntu
        \\ID_LIKE=debian
        \\HOME_URL="https://www.ubuntu.com/"
        \\
    , &list);
    try std.testing.expectEqual(@as(usize, 6), list.items.len);
    try std.testing.expectEqualStrings("Ubuntu 26.04.1 LTS", list.items[0].value);
    try std.testing.expectEqualStrings("ubuntu", list.items[3].value);
    try std.testing.expectEqualStrings("debian", list.items[4].value);
}

test "quotes, comments, export and escapes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    var list: std.ArrayList(Entry) = .empty;
    try parsed(gpa,
        \\# a comment
        \\export A=1
        \\B='no $expansion \n here'
        \\C="say \"hi\" \$HOME \\ \n done"
        \\D=plain value # trailing comment
        \\E=a#b
        \\F=
        \\G = spaced
        \\H="kept \x"   # after a quote
        \\
    , &list);
    const want = [_][2][]const u8{
        .{ "A", "1" },
        .{ "B", "no $expansion \\n here" },
        .{ "C", "say \"hi\" $HOME \\ \n done" },
        .{ "D", "plain value" },
        .{ "E", "a#b" },
        .{ "F", "" },
        .{ "G", "spaced" },
        .{ "H", "kept \\x" },
    };
    try std.testing.expectEqual(want.len, list.items.len);
    for (want, list.items) |w, e| {
        try std.testing.expectEqualStrings(w[0], e.key);
        try std.testing.expectEqualStrings(w[1], e.value);
    }
}

test "CRLF lines and a repeated key" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    var list: std.ArrayList(Entry) = .empty;
    try parsed(gpa, "A=1\r\nA=2\r\n", &list);
    try std.testing.expectEqual(@as(usize, 2), list.items.len);
    try std.testing.expectEqualStrings("1", list.items[0].value);
}

test "bad lines say where" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    const cases = [_]struct { text: []const u8, line: usize }{
        .{ .text = "A=1\nnot an assignment\n", .line = 2 },
        .{ .text = "A='open\n", .line = 1 },
        .{ .text = "\n\nB=\"open\n", .line = 3 },
        .{ .text = "A=\"x\" y\n", .line = 1 },
        .{ .text = "1A=x\n", .line = 1 },
    };
    for (cases) |c| {
        var list: std.ArrayList(Entry) = .empty;
        var f: Failure = .{};
        try std.testing.expect(!parse(gpa, c.text, &list, &f));
        try std.testing.expectEqual(c.line, f.line);
    }
}

test "stringify quotes only when needed and reads back" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    var out: std.ArrayList(u8) = .empty;
    const pairs = [_][2][]const u8{
        .{ "A", "plain" },
        .{ "B", "two words" },
        .{ "C", "" },
        .{ "D", "a\"b$c\\d\ne" },
        .{ "E", "it's" },
        .{ "F", "x#y" },
    };
    for (pairs) |p| appendEntry(gpa, &out, p[0], p[1]);
    try std.testing.expect(std.mem.startsWith(u8, out.items, "A=plain\nB=\"two words\"\nC=\"\"\n"));
    var list: std.ArrayList(Entry) = .empty;
    try parsed(gpa, out.items, &list);
    for (pairs, list.items) |p, e| {
        try std.testing.expectEqualStrings(p[0], e.key);
        try std.testing.expectEqualStrings(p[1], e.value);
    }
}
