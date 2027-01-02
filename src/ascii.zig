// SPDX-License-Identifier: GPL-2.0-or-later
//! Text to ASCII and back: `toAscii`, `fromAscii`, `isAscii`, `isUtf8` and
//! `nonAscii`. Strings are bytes (text.zig); a character is one valid UTF-8
//! sequence, and every other byte is a character of its own.
//!
//! `toAscii` has four modes. "translit" writes readable ASCII from a table
//! (asciitable.zig, made by tools/gen_asciitable.py), "escape" is lossless
//! (`\u{e9}`, with `\\` for a backslash and `\xHH` for a byte that is not UTF-8),
//! "drop" removes what is not ASCII and "strict" is an error. `fromAscii` reads
//! the escapes (and, if asked, HTML entities) back, so
//! `fromAscii(toAscii(s, {mode: "escape"})) == s` for every string.

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const value = @import("value.zig");
const chars = @import("text.zig");
const screen = @import("screen.zig");
const table = @import("asciitable.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;

fn needStr(ip: *Interp, v: Value, span: Span, name: []const u8) Error![]const u8 {
    if (v != .str) return ip.raise(span, "{s}: the text must be a string, got {s}", .{ name, v.typeName() });
    return v.str;
}

/// True when no byte has the high bit set. Eight bytes at a time.
pub fn allAscii(s: []const u8) bool {
    var i: usize = 0;
    while (i + 8 <= s.len) : (i += 8) {
        if (std.mem.readInt(u64, s[i..][0..8], .little) & 0x8080808080808080 != 0) return false;
    }
    while (i < s.len) : (i += 1) {
        if (s[i] >= 0x80) return false;
    }
    return true;
}

const Where = struct { line: usize, column: usize };

/// Line and column (from 1, counted in characters) of the byte at `index`.
fn whereIs(s: []const u8, index: usize) Where {
    var line: usize = 1;
    var column: usize = 1;
    var i: usize = 0;
    while (i < index and i < s.len) {
        if (s[i] == '\n') {
            line += 1;
            column = 1;
            i += 1;
        } else {
            i += chars.charLen(s, i);
            column += 1;
        }
    }
    return .{ .line = line, .column = column };
}

fn lookup(cp: u21) ?[]const u8 {
    var lo: usize = 0;
    var hi: usize = table.table.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const e = table.table[mid];
        if (e.cp == cp) return e.to;
        if (e.cp < cp) lo = mid + 1 else hi = mid;
    }
    return null;
}

/// Combining marks that follow a letter: the letter alone is what is wanted.
fn isMark(cp: u21) bool {
    return (cp >= 0x300 and cp <= 0x36f) or (cp >= 0x1ab0 and cp <= 0x1aff) or
        (cp >= 0x1dc0 and cp <= 0x1dff) or (cp >= 0x20d0 and cp <= 0x20ff) or
        (cp >= 0xfe00 and cp <= 0xfe0f) or (cp >= 0xfe20 and cp <= 0xfe2f);
}

fn appendByte(out: *std.ArrayList(u8), b: u8) void {
    out.append(mem.gpa, b) catch @panic("out of memory");
}

fn appendAll(out: *std.ArrayList(u8), s: []const u8) void {
    out.appendSlice(mem.gpa, s) catch @panic("out of memory");
}

fn appendPrint(out: *std.ArrayList(u8), comptime fmt: []const u8, args: anytype) void {
    const text = std.fmt.allocPrint(mem.gpa, fmt, args) catch @panic("out of memory");
    out.appendSlice(mem.gpa, text) catch @panic("out of memory");
}

// ------------------------------------------------------------------ toAscii

const Mode = enum { translit, escape, drop, strict };

const to_keys = [_][]const u8{ "mode", "replacement" };

/// `toAscii(s, {mode: "translit", replacement: "?"})`.
pub fn toAscii(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "text.toAscii");
    const o = try screen.Options.of(ip, "text.toAscii", if (args.len > 1) args[1] else null, &to_keys, span);
    const mode_name = try o.text("mode", "translit");
    const mode = std.meta.stringToEnum(Mode, mode_name) orelse
        return ip.raise(span, "text.toAscii: mode is \"translit\", \"escape\", \"drop\" or \"strict\", not \"{s}\"", .{mode_name});
    const replacement = try o.text("replacement", "?");
    if (!allAscii(replacement)) return ip.raise(span, "text.toAscii: the replacement must be ASCII, got \"{s}\"", .{replacement});
    const escaping = mode == .escape;
    // Plain ASCII is returned as it is (an escape mode still doubles a backslash).
    if (allAscii(s) and (!escaping or std.mem.indexOfScalar(u8, s, '\\') == null)) return args[0];

    var out: std.ArrayList(u8) = .empty;
    out.ensureTotalCapacity(mem.gpa, s.len + s.len / 4 + 16) catch @panic("out of memory");
    var i: usize = 0;
    while (i < s.len) {
        const b = s[i];
        if (b < 0x80) {
            // a run of ASCII goes in as one piece; only a backslash is touched
            var j = i;
            while (j < s.len and s[j] < 0x80) : (j += 1) {
                if (escaping and s[j] == '\\') {
                    appendAll(&out, s[i..j]);
                    appendAll(&out, "\\\\");
                    i = j + 1;
                }
            }
            appendAll(&out, s[i..j]);
            i = j;
            continue;
        }
        const n = chars.charLen(s, i);
        const valid = n > 1;
        const cp: u21 = if (valid) (std.unicode.utf8Decode(s[i..][0..n]) catch unreachable) else 0;
        switch (mode) {
            .strict => {
                const at = whereIs(s, i);
                if (valid) {
                    return ip.raise(span, "text.toAscii: non-ASCII character U+{X:0>4} (\"{s}\") at line {d}, column {d} (byte {d})", .{ cp, s[i..][0..n], at.line, at.column, i });
                }
                return ip.raise(span, "text.toAscii: invalid UTF-8 byte 0x{X:0>2} at line {d}, column {d} (byte {d})", .{ b, at.line, at.column, i });
            },
            .drop => {},
            .escape => if (valid) appendPrint(&out, "\\u{{{x}}}", .{cp}) else appendPrint(&out, "\\x{x:0>2}", .{b}),
            .translit => {
                if (!valid) {
                    appendAll(&out, replacement);
                } else if (lookup(cp)) |text| {
                    appendAll(&out, text);
                } else if (!isMark(cp)) {
                    appendAll(&out, replacement);
                }
            },
        }
        i += n;
    }
    return .{ .str = out.items };
}

// ---------------------------------------------------------------- fromAscii

const Form = enum { escape, html, both };
const Unknown = enum { @"error", keep };

const from_keys = [_][]const u8{ "form", "unknown" };

fn hexValue(c: u8) ?u32 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => null,
    };
}

fn isScalar(cp: u32) bool {
    return cp <= 0x10ffff and !(cp >= 0xd800 and cp <= 0xdfff);
}

fn appendCodePoint(out: *std.ArrayList(u8), cp: u21) void {
    var buf: [4]u8 = undefined;
    const n = std.unicode.utf8Encode(cp, &buf) catch unreachable;
    appendAll(out, buf[0..n]);
}

/// `digits` hex digits at `s[at..]`, exactly, as a number.
fn fixedHex(s: []const u8, at: usize, digits: usize) ?u32 {
    if (at + digits > s.len) return null;
    var v: u32 = 0;
    for (s[at..][0..digits]) |c| v = v * 16 + (hexValue(c) orelse return null);
    return v;
}

const Escape = struct { len: usize, cp: u32, byte: bool = false };

/// What the backslash at `s[i]` means, or null if it is not one of the escapes.
fn readEscape(s: []const u8, i: usize) ?Escape {
    if (i + 1 >= s.len) return null;
    switch (s[i + 1]) {
        '\\' => return .{ .len = 2, .cp = '\\' },
        'x' => {
            const v = fixedHex(s, i + 2, 2) orelse return null;
            return .{ .len = 4, .cp = v, .byte = true };
        },
        'u' => {
            if (i + 2 < s.len and s[i + 2] == '{') {
                var j = i + 3;
                var v: u32 = 0;
                while (j < s.len and s[j] != '}') : (j += 1) {
                    if (j - (i + 3) >= 6) return null;
                    v = v * 16 + (hexValue(s[j]) orelse return null);
                }
                if (j >= s.len or j == i + 3 or !isScalar(v)) return null;
                return .{ .len = j + 1 - i, .cp = v };
            }
            const v = fixedHex(s, i + 2, 4) orelse return null;
            // a high surrogate and the low one after it make one character
            if (v >= 0xd800 and v <= 0xdbff and i + 7 < s.len and s[i + 6] == '\\' and s[i + 7] == 'u') {
                if (fixedHex(s, i + 8, 4)) |low| {
                    if (low >= 0xdc00 and low <= 0xdfff) {
                        return .{ .len = 12, .cp = 0x10000 + ((v - 0xd800) << 10) + (low - 0xdc00) };
                    }
                }
            }
            if (!isScalar(v)) return null;
            return .{ .len = 6, .cp = v };
        },
        'U' => {
            const v = fixedHex(s, i + 2, 8) orelse return null;
            if (!isScalar(v)) return null;
            return .{ .len = 10, .cp = v };
        },
        else => return null,
    }
}

/// `&#233;`, `&#xE9;` or `&name;` at `s[i]`. `looks` is true when it has the
/// shape of an entity even if it means nothing, so that "AT&T" is not one.
fn readEntity(s: []const u8, i: usize, looks: *bool) ?Escape {
    looks.* = false;
    var j = i + 1;
    const limit = @min(s.len, i + 12);
    while (j < limit and s[j] != ';') : (j += 1) {}
    if (j >= limit or j == i + 1) return null;
    const body = s[i + 1 .. j];
    if (body[0] == '#') {
        if (body.len < 2) return null;
        var v: u32 = 0;
        const hex = body[1] == 'x' or body[1] == 'X';
        const digits = if (hex) body[2..] else body[1..];
        if (digits.len == 0) return null;
        for (digits) |c| {
            const d = (if (hex) hexValue(c) else if (c >= '0' and c <= '9') @as(?u32, c - '0') else null) orelse return null;
            v = v *| (if (hex) @as(u32, 16) else 10) +| d;
        }
        looks.* = true;
        if (!isScalar(v)) return null;
        return .{ .len = j + 1 - i, .cp = v };
    }
    for (body) |c| {
        if (!std.ascii.isAlphanumeric(c)) return null;
    }
    looks.* = true;
    for (table.entities) |e| {
        if (std.mem.eql(u8, e.name, body)) return .{ .len = j + 1 - i, .cp = e.cp };
    }
    return null;
}

/// `fromAscii(s, {form: "escape", unknown: "error"})`.
pub fn fromAscii(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "text.fromAscii");
    const o = try screen.Options.of(ip, "text.fromAscii", if (args.len > 1) args[1] else null, &from_keys, span);
    const form_name = try o.text("form", "escape");
    const form = std.meta.stringToEnum(Form, form_name) orelse
        return ip.raise(span, "text.fromAscii: form is \"escape\", \"html\" or \"both\", not \"{s}\"", .{form_name});
    const unknown_name = try o.text("unknown", "error");
    const unknown = std.meta.stringToEnum(Unknown, unknown_name) orelse
        return ip.raise(span, "text.fromAscii: unknown is \"error\" or \"keep\", not \"{s}\"", .{unknown_name});
    const want_escape = form != .html;
    const want_html = form != .escape;
    if ((!want_escape or std.mem.indexOfScalar(u8, s, '\\') == null) and
        (!want_html or std.mem.indexOfScalar(u8, s, '&') == null)) return args[0];

    var out: std.ArrayList(u8) = .empty;
    out.ensureTotalCapacity(mem.gpa, s.len) catch @panic("out of memory");
    var i: usize = 0;
    var run: usize = 0; // start of the text not yet copied
    while (i < s.len) {
        const c = s[i];
        if ((c == '\\' and want_escape) or (c == '&' and want_html)) {
            var hit: ?Escape = null;
            var looks = true;
            if (c == '\\') hit = readEscape(s, i) else hit = readEntity(s, i, &looks);
            if (hit) |e| {
                appendAll(&out, s[run..i]);
                if (e.byte) appendByte(&out, @intCast(e.cp)) else appendCodePoint(&out, @intCast(e.cp));
                i += e.len;
                run = i;
                continue;
            }
            if (looks and unknown == .@"error") {
                const at = whereIs(s, i);
                // the text that was not understood: up to a space or 12 bytes
                var end = i + 1;
                while (end < s.len and end < i + 12 and !std.ascii.isWhitespace(s[end]) and (c == '&' or s[end] != '\\') and (c == '\\' or s[end - 1] != ';')) end += 1;
                const shown = s[i..end];
                return ip.raise(span, "text.fromAscii: `{s}` is not a {s} at line {d}, column {d} (byte {d}); use {{unknown: \"keep\"}} to leave such text as it is", .{ shown, if (c == '\\') "known escape" else "known entity", at.line, at.column, i });
            }
        }
        i += 1;
    }
    appendAll(&out, s[run..]);
    return .{ .str = out.items };
}

// ------------------------------------------------------- checks on a string

pub fn isAscii(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return .{ .bool_ = allAscii(try needStr(ip, args[0], span, "text.isAscii")) };
}

pub fn isUtf8(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return .{ .bool_ = std.unicode.utf8ValidateSlice(try needStr(ip, args[0], span, "text.isUtf8")) };
}

/// The first character that is not ASCII, or null: `{index, line, column,
/// codepoint, char}`. `index` is the byte offset from 0; `line` and `column`
/// count from 1. For a byte that is not UTF-8, `codepoint` and `char` are null.
pub fn nonAscii(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "text.nonAscii");
    var i: usize = 0;
    while (i < s.len and s[i] < 0x80) i += 1;
    if (i == s.len) return .null_;
    const n = chars.charLen(s, i);
    const at = whereIs(s, i);
    const m = Value.newMap();
    m.put("index", .{ .int = @intCast(i) });
    m.put("line", .{ .int = @intCast(at.line) });
    m.put("column", .{ .int = @intCast(at.column) });
    if (n > 1) {
        const cp = std.unicode.utf8Decode(s[i..][0..n]) catch unreachable;
        m.put("codepoint", .{ .int = cp });
        m.put("char", .{ .str = mem.dupe(s[i..][0..n]) });
    } else {
        m.put("codepoint", .null_);
        m.put("char", .null_);
    }
    return .{ .map = m };
}

// -------------------------------------------------------------------- tests

test "the table is sorted and has no repeats" {
    var last: u21 = 0;
    for (table.table) |e| {
        try std.testing.expect(e.cp > last);
        try std.testing.expect(e.cp >= 0x80);
        try std.testing.expect(allAscii(e.to));
        last = e.cp;
    }
}

test "lookup" {
    try std.testing.expectEqualStrings("e", lookup(0xe9).?);
    try std.testing.expectEqualStrings("ss", lookup(0xdf).?);
    try std.testing.expect(lookup(0x1f600) == null);
}

test "allAscii" {
    try std.testing.expect(allAscii(""));
    try std.testing.expect(allAscii("a plain string of more than eight bytes"));
    try std.testing.expect(!allAscii("a plain string of more than eight bytes é"));
    try std.testing.expect(!allAscii("\xff"));
}

test "escapes" {
    const e = readEscape("\\u{e9}", 0).?;
    try std.testing.expectEqual(@as(u32, 0xe9), e.cp);
    try std.testing.expectEqual(@as(usize, 6), e.len);
    try std.testing.expectEqual(@as(u32, 0x1f600), readEscape("\\uD83D\\uDE00", 0).?.cp);
    try std.testing.expect(readEscape("\\uD83D", 0) == null);
    try std.testing.expect(readEscape("\\u{110000}", 0) == null);
    try std.testing.expect(readEscape("\\q", 0) == null);
}
