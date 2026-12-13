// SPDX-License-Identifier: GPL-2.0-or-later
//! Text tables in the style of classic tools (`ps`, `df`, `ss`, `free`, `mount`,
//! `/etc/passwd`): a row per line, columns that line up or are separated by one
//! character. Pure text in, strings out; nothing here touches the system.
//!
//! By default the first line names the columns, the columns are separated by
//! white space, and the last column takes the rest of the line. `columns` gives
//! the names instead (and then the first line is data, unless `header` says it
//! is a header to drop, however many words it has). `separator` splits on one character and has no header
//! unless `header` asks for one. `fixed` cuts every row where the header's
//! words start, for a column whose values hold spaces.

const std = @import("std");

pub const Options = struct {
    /// null: the first line is a header, unless names or a separator are given.
    header: ?bool = null,
    columns: ?[]const []const u8 = null,
    skip: usize = 0,
    separator: ?u8 = null,
    fixed: bool = false,
    /// Text that starts a comment: at the start of a line, or after white space. null: none.
    comment: ?[]const u8 = null,
    /// A word in double quotes is one column, the quotes removed.
    quotes: bool = false,
};

pub const Table = struct {
    names: []const []const u8,
    rows: []const []const []const u8,
};

pub const Failure = struct { message: []const u8 = "" };

fn blank(c: u8) bool {
    return c == ' ' or c == '\t';
}

/// Up to `max` white-space separated fields of `line`; the last one takes the
/// rest of the line. `max == 0` means no limit.
fn words(gpa: std.mem.Allocator, line: []const u8, max: usize, quotes: bool) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (true) {
        while (i < line.len and blank(line[i])) i += 1;
        if (i >= line.len) break;
        if (max != 0 and out.items.len + 1 == max) {
            out.append(gpa, std.mem.trimEnd(u8, line[i..], " \t")) catch @panic("out of memory");
            break;
        }
        if (quotes and line[i] == '"') {
            // up to the closing quote (a backslash keeps the next character); unclosed: to the end
            const start = i + 1;
            i = start;
            while (i < line.len and line[i] != '"') i += if (line[i] == '\\' and i + 1 < line.len) 2 else 1;
            out.append(gpa, line[start..@min(i, line.len)]) catch @panic("out of memory");
            if (i < line.len) i += 1;
            continue;
        }
        const start = i;
        while (i < line.len and !blank(line[i])) i += 1;
        out.append(gpa, line[start..i]) catch @panic("out of memory");
    }
    return out.items;
}

/// The columns of `line` split at `sep`, the last one holding any further `sep`.
fn splitAt(gpa: std.mem.Allocator, line: []const u8, sep: u8, max: usize) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var rest = line;
    while (true) {
        if (max != 0 and out.items.len + 1 == max) {
            out.append(gpa, rest) catch @panic("out of memory");
            break;
        }
        const at = std.mem.indexOfScalar(u8, rest, sep) orelse {
            out.append(gpa, rest) catch @panic("out of memory");
            break;
        };
        out.append(gpa, rest[0..at]) catch @panic("out of memory");
        rest = rest[at + 1 ..];
    }
    return out.items;
}

/// Where each white-space separated word of `header` starts.
fn starts(gpa: std.mem.Allocator, header: []const u8) []const usize {
    var out: std.ArrayList(usize) = .empty;
    var i: usize = 0;
    while (i < header.len) {
        while (i < header.len and blank(header[i])) i += 1;
        if (i >= header.len) break;
        out.append(gpa, i) catch @panic("out of memory");
        while (i < header.len and !blank(header[i])) i += 1;
    }
    return out.items;
}

fn cut(line: []const u8, from: usize, to: usize) []const u8 {
    if (from >= line.len) return "";
    return std.mem.trim(u8, line[from..@min(to, line.len)], " \t");
}

pub fn parse(gpa: std.mem.Allocator, text: []const u8, o: Options, failure: *Failure) ?Table {
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    var seen: usize = 0;
    while (it.next()) |raw| {
        seen += 1;
        if (seen <= o.skip) continue;
        var line = std.mem.trimEnd(u8, raw, "\r");
        if (o.comment) |c| if (c.len > 0) {
            var at: usize = 0;
            while (std.mem.indexOfPos(u8, line, at, c)) |hit| {
                if (hit == 0 or blank(line[hit - 1])) {
                    line = std.mem.trimEnd(u8, line[0..hit], " \t");
                    break;
                }
                at = hit + 1;
            }
        };
        if (std.mem.trim(u8, line, " \t").len == 0) continue;
        lines.append(gpa, line) catch @panic("out of memory");
    }

    if (o.fixed and o.separator != null) {
        failure.message = "`fixed` and `separator` cannot be used together";
        return null;
    }
    const has_header = o.header orelse (o.separator == null and o.columns == null);
    if (o.fixed and !has_header) {
        failure.message = "`fixed` takes its columns from a header line, so the text needs one";
        return null;
    }
    var body: []const []const u8 = lines.items;
    var header: ?[]const u8 = null;
    if (has_header) {
        if (body.len == 0) return .{ .names = o.columns orelse &.{}, .rows = &.{} };
        header = body[0];
        body = body[1..];
    }

    var names: []const []const u8 = undefined;
    var offsets: []const usize = &.{};
    if (header) |h| {
        const found: []const []const u8 = if (o.separator) |s| splitAt(gpa, h, s, 0) else words(gpa, h, 0, o.quotes);
        if (o.fixed) offsets = starts(gpa, h);
        if (o.columns) |c| {
            if (o.fixed and c.len != offsets.len) {
                failure.message = std.fmt.allocPrint(gpa, "`columns` has {d} names but the header has {d} columns", .{ c.len, offsets.len }) catch @panic("out of memory");
                return null;
            }
            names = c;
        } else {
            names = found;
        }
    } else if (o.columns) |c| {
        names = c;
    } else {
        names = &.{};
    }

    var rows: std.ArrayList([]const []const u8) = .empty;
    const known = names.len;
    var widest: usize = 0;
    for (body) |line| {
        var fields: []const []const u8 = undefined;
        if (o.fixed) {
            var f: std.ArrayList([]const u8) = .empty;
            for (offsets, 0..) |from, n| {
                const to = if (n + 1 < offsets.len) offsets[n + 1] else line.len;
                f.append(gpa, cut(line, from, to)) catch @panic("out of memory");
            }
            fields = f.items;
        } else if (o.separator) |s| {
            fields = splitAt(gpa, line, s, known);
        } else {
            fields = words(gpa, line, known, o.quotes);
        }
        widest = @max(widest, fields.len);
        rows.append(gpa, fields) catch @panic("out of memory");
    }

    if (known == 0) {
        var made: std.ArrayList([]const u8) = .empty;
        var n: usize = 0;
        while (n < widest) : (n += 1) made.append(gpa, std.fmt.allocPrint(gpa, "column{d}", .{n + 1}) catch @panic("out of memory")) catch @panic("out of memory");
        names = made.items;
    }
    return .{ .names = names, .rows = rows.items };
}

// ------------------------------------------------------------------- tests

fn run(text: []const u8, o: Options, arena: *std.heap.ArenaAllocator) !Table {
    var f: Failure = .{};
    return parse(arena.allocator(), text, o, &f) orelse {
        std.debug.print("failure: {s}\n", .{f.message});
        return error.TestUnexpectedResult;
    };
}

fn expectRow(t: Table, row: usize, want: []const []const u8) !void {
    try std.testing.expectEqual(want.len, t.rows[row].len);
    for (want, t.rows[row]) |w, g| try std.testing.expectEqualStrings(w, g);
}

test "ps: the last column takes the rest of the line" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const t = try run(
        \\USER         PID %CPU %MEM COMMAND
        \\root           1  0.0  0.1 /sbin/init splash quiet
        \\dakota      2345 12.5  3.0 firefox -P default
        \\
    , .{}, &arena);
    try std.testing.expectEqual(@as(usize, 5), t.names.len);
    try std.testing.expectEqualStrings("%CPU", t.names[2]);
    try std.testing.expectEqual(@as(usize, 2), t.rows.len);
    try expectRow(t, 0, &.{ "root", "1", "0.0", "0.1", "/sbin/init splash quiet" });
    try expectRow(t, 1, &.{ "dakota", "2345", "12.5", "3.0", "firefox -P default" });
}

test "df: names given for a header with spaces, and the old header dropped" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const t = try run(
        \\Filesystem     1K-blocks     Used Available Use% Mounted on
        \\/dev/sda1       98298500 45678900  47602000  49% /
        \\tmpfs            8192000        0   8192000   0% /dev/shm
        \\
    , .{ .columns = &.{ "filesystem", "blocks", "used", "available", "usePercent", "mount" }, .header = true }, &arena);
    try std.testing.expectEqualStrings("mount", t.names[5]);
    try std.testing.expectEqual(@as(usize, 2), t.rows.len);
    try expectRow(t, 1, &.{ "tmpfs", "8192000", "0", "8192000", "0%", "/dev/shm" });
}

test "names given and no header: the first line is data" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const t = try run("a 1\nb 2\n", .{ .columns = &.{ "k", "v" } }, &arena);
    try std.testing.expectEqual(@as(usize, 2), t.rows.len);
    try expectRow(t, 0, &.{ "a", "1" });
}

test "a separator, as in /etc/passwd" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const t = try run(
        \\root:x:0:0:root:/root:/bin/bash
        \\nobody:x:65534:65534::/nonexistent:/usr/sbin/nologin
        \\
    , .{ .separator = ':', .columns = &.{ "name", "pw", "uid", "gid", "gecos", "home", "shell" } }, &arena);
    try std.testing.expectEqual(@as(usize, 2), t.rows.len);
    try expectRow(t, 1, &.{ "nobody", "x", "65534", "65534", "", "/nonexistent", "/usr/sbin/nologin" });
}

test "a separator with no names gets column1, column2, ..." {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const t = try run("a:b\nc:d:e\n", .{ .separator = ':' }, &arena);
    try std.testing.expectEqual(@as(usize, 3), t.names.len);
    try std.testing.expectEqualStrings("column3", t.names[2]);
    try std.testing.expectEqual(@as(usize, 2), t.rows[0].len);
}

test "fixed: boundaries from the header, values with spaces" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const t = try run(
        \\NAME      STATE     DESCRIPTION
        \\ssh       running   OpenBSD Secure Shell server
        \\cron      stopped   Regular background program processing
        \\
    , .{ .fixed = true }, &arena);
    try std.testing.expectEqual(@as(usize, 3), t.names.len);
    try expectRow(t, 0, &.{ "ssh", "running", "OpenBSD Secure Shell server" });
    try expectRow(t, 1, &.{ "cron", "stopped", "Regular background program processing" });
}

test "ss: states and addresses, skip and blank lines" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const t = try run(
        \\# captured output
        \\State   Recv-Q  Send-Q  Local Address:Port  Peer Address:Port Process
        \\
        \\LISTEN  0       4096    127.0.0.53%lo:53    0.0.0.0:*
        \\ESTAB   0       0       10.0.0.2:22         10.0.0.9:51000    users:(("sshd",pid=7,fd=4))
        \\
    , .{ .skip = 1, .columns = &.{ "state", "recvq", "sendq", "local", "peer", "process" }, .header = true }, &arena);
    try std.testing.expectEqual(@as(usize, 2), t.rows.len);
    try expectRow(t, 0, &.{ "LISTEN", "0", "4096", "127.0.0.53%lo:53", "0.0.0.0:*" });
    try expectRow(t, 1, &.{ "ESTAB", "0", "0", "10.0.0.2:22", "10.0.0.9:51000", "users:((\"sshd\",pid=7,fd=4))" });
}

test "free: a header with fewer names than the rows" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const t = try run(
        \\               total        used        free
        \\Mem:        16000000     8000000     2000000
        \\
    , .{ .columns = &.{ "kind", "total", "used", "free" }, .header = true }, &arena);
    try expectRow(t, 0, &.{ "Mem:", "16000000", "8000000", "2000000" });
}

test "refusals" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var f: Failure = .{};
    try std.testing.expect(parse(arena.allocator(), "a b\n1 2\n", .{ .fixed = true, .separator = ':' }, &f) == null);
    try std.testing.expect(parse(arena.allocator(), "1 2\n", .{ .fixed = true, .columns = &.{ "a", "b" } }, &f) == null);
    try std.testing.expect(parse(arena.allocator(), "a b\n1 2\n", .{ .columns = &.{"x"}, .header = true, .fixed = true }, &f) == null);
    const empty = try run("", .{}, &arena);
    try std.testing.expectEqual(@as(usize, 0), empty.rows.len);
}

test "comment: whole lines and after white space are dropped" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const t = try run(
        \\# a comment
        \\127.0.0.1 localhost # the loop
        \\   # indented
        \\::1 localhost6 a#b
        \\
    , .{ .columns = &.{ "address", "names" }, .header = false, .comment = "#" }, &arena);
    try std.testing.expectEqual(@as(usize, 2), t.rows.len);
    try expectRow(t, 0, &.{ "127.0.0.1", "localhost" });
    try expectRow(t, 1, &.{ "::1", "localhost6 a#b" });
}

test "quotes: a quoted word is one column" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const t = try run(
        \\ttyv0 "/usr/libexec/getty Pc" xterm onifexists secure
        \\ttyv1 "two words" vt100 off
        \\
    , .{ .columns = &.{ "tty", "getty", "type", "status" }, .header = false, .quotes = true }, &arena);
    try expectRow(t, 0, &.{ "ttyv0", "/usr/libexec/getty Pc", "xterm", "onifexists secure" });
    try expectRow(t, 1, &.{ "ttyv1", "two words", "vt100", "off" });
}
