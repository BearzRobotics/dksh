// SPDX-License-Identifier: GPL-2.0-or-later
//! Ziggy (https://ziggy-lang.io) for `ziggy.parse` / `ziggy.stringify`.
//!
//! Structs and dictionaries become maps (key order kept), bytes become strings,
//! an enum literal `.name` becomes the string "name", and a union literal
//! `.name(v)` becomes the map `{name: v}`. See docs/decisions/0006-ziggy.md.

const std = @import("std");
const mem = @import("mem.zig");
const value = @import("value.zig");
const Value = value.Value;

pub const Failure = struct { message: []const u8, offset: usize };

/// Containers inside one another, when reading and when writing.
pub const max_depth = 200;

const Parser = struct {
    s: []const u8,
    i: usize = 0,
    fail: ?Failure = null,
    depth: u32 = 0,

    fn bad(p: *Parser, msg: []const u8) ?Value {
        return p.badAt(p.i, msg);
    }

    fn badAt(p: *Parser, at: usize, msg: []const u8) ?Value {
        if (p.fail == null) p.fail = .{ .message = msg, .offset = at };
        return null;
    }

    fn badStr(p: *Parser, msg: []const u8) ?[]const u8 {
        _ = p.bad(msg);
        return null;
    }

    fn badStrAt(p: *Parser, at: usize, msg: []const u8) ?[]const u8 {
        _ = p.badAt(at, msg);
        return null;
    }

    fn peek(p: *Parser) u8 {
        return if (p.i < p.s.len) p.s[p.i] else 0;
    }

    /// Spaces, line ends and `//` comments.
    fn ws(p: *Parser) void {
        while (p.i < p.s.len) {
            const c = p.s[p.i];
            if (c == ' ' or c == '\t' or c == '\n' or c == '\r') {
                p.i += 1;
            } else if (c == '/' and p.i + 1 < p.s.len and p.s[p.i + 1] == '/') {
                while (p.i < p.s.len and p.s[p.i] != '\n') p.i += 1;
            } else break;
        }
    }

    fn isIdentStart(c: u8) bool {
        return std.ascii.isAlphabetic(c) or c == '_';
    }

    fn isIdent(c: u8) bool {
        return std.ascii.isAlphanumeric(c) or c == '_';
    }

    fn ident(p: *Parser) []const u8 {
        const start = p.i;
        while (p.i < p.s.len and isIdent(p.s[p.i])) p.i += 1;
        return p.s[start..p.i];
    }

    fn word(p: *Parser, w: []const u8) bool {
        if (!std.mem.startsWith(u8, p.s[p.i..], w)) return false;
        if (p.i + w.len < p.s.len and isIdent(p.s[p.i + w.len])) return false;
        p.i += w.len;
        return true;
    }

    /// What follows a value: `,` or the closing character, with comments and space between.
    fn separator(p: *Parser, close: u8, what: []const u8) ?bool {
        p.ws();
        if (p.i >= p.s.len) {
            _ = p.bad(mem.print("the text ends inside {s}: a closing `{c}` is missing", .{ what, close }));
            return null;
        }
        const c = p.s[p.i];
        if (c == ',') {
            p.i += 1;
            p.ws();
            return p.peek() == close;
        }
        if (c == close) return true;
        _ = p.bad(mem.print("expected `,` or `{c}` after a value in {s}", .{ close, what }));
        return null;
    }

    fn hex(p: *Parser, n: usize) ?u21 {
        if (p.i + n > p.s.len) {
            _ = p.bad(mem.print("expected {d} hexadecimal digits", .{n}));
            return null;
        }
        const v = std.fmt.parseInt(u21, p.s[p.i .. p.i + n], 16) catch {
            _ = p.bad(mem.print("expected {d} hexadecimal digits", .{n}));
            return null;
        };
        if (std.mem.indexOfAny(u8, p.s[p.i .. p.i + n], "+-_") != null) {
            _ = p.bad(mem.print("expected {d} hexadecimal digits", .{n}));
            return null;
        }
        p.i += n;
        return v;
    }

    fn quoted(p: *Parser) ?[]const u8 {
        p.i += 1; // opening quote
        var out: std.ArrayList(u8) = .empty;
        while (true) {
            if (p.i >= p.s.len) {
                _ = p.bad("the text ends inside a string: the closing `\"` is missing");
                return null;
            }
            const c = p.s[p.i];
            if (c == '"') {
                p.i += 1;
                return out.items;
            }
            if (c == '\n') {
                _ = p.bad("a quoted string ends at the line end; write \\n inside it, or use a multiline string (lines starting with \\\\)");
                return null;
            }
            if (c < 0x20 and c != '\t') {
                _ = p.bad("a control character in a string; write it as \\xNN");
                return null;
            }
            p.i += 1;
            if (c != '\\') {
                out.append(mem.gpa, c) catch @panic("out of memory");
                continue;
            }
            if (p.i >= p.s.len) {
                _ = p.bad("the text ends inside a string");
                return null;
            }
            const e = p.s[p.i];
            p.i += 1;
            switch (e) {
                'n' => out.append(mem.gpa, '\n') catch @panic("out of memory"),
                'r' => out.append(mem.gpa, '\r') catch @panic("out of memory"),
                't' => out.append(mem.gpa, '\t') catch @panic("out of memory"),
                'b' => out.append(mem.gpa, 8) catch @panic("out of memory"),
                'f' => out.append(mem.gpa, 12) catch @panic("out of memory"),
                '\\', '\'', '"', '/' => out.append(mem.gpa, e) catch @panic("out of memory"),
                'x' => {
                    const v = p.hex(2) orelse return null;
                    out.append(mem.gpa, @intCast(v)) catch @panic("out of memory");
                },
                'u' => {
                    const at = p.i - 2;
                    var cp = p.hex(4) orelse return null;
                    if (cp >= 0xD800 and cp <= 0xDBFF) {
                        // A high surrogate must be followed by a low one: 😀.
                        if (p.i + 2 <= p.s.len and p.s[p.i] == '\\' and p.s[p.i + 1] == 'u') {
                            p.i += 2;
                            const low = p.hex(4) orelse return null;
                            if (low < 0xDC00 or low > 0xDFFF) return p.badStrAt(at, "a \\u high surrogate is followed by something that is not a low surrogate");
                            cp = 0x10000 + ((cp - 0xD800) << 10) + (low - 0xDC00);
                        } else return p.badStrAt(at, "a \\u high surrogate (D800 to DBFF) needs the low one right after it, as in \\uD83D\\uDE00");
                    } else if (cp >= 0xDC00 and cp <= 0xDFFF) {
                        return p.badStrAt(at, "a lone low surrogate in \\u; it is the second half of a pair");
                    }
                    var buf: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(cp, &buf) catch return p.badStrAt(at, "not a Unicode code point");
                    out.appendSlice(mem.gpa, buf[0..n]) catch @panic("out of memory");
                },
                else => {
                    p.i -= 2;
                    _ = p.bad("unknown escape; Ziggy knows \\n \\r \\t \\b \\f \\\\ \\' \\\" \\/ \\xNN and \\uNNNN");
                    return null;
                },
            }
        }
    }

    /// Lines that start with `\\`; the text after it, joined by line ends, the last one without.
    fn multiline(p: *Parser) []const u8 {
        var out: std.ArrayList(u8) = .empty;
        var first = true;
        while (true) {
            // p.i is at the `\\` of a line
            p.i += 2;
            const start = p.i;
            while (p.i < p.s.len and p.s[p.i] != '\n') p.i += 1;
            var line = p.s[start..p.i];
            if (line.len > 0 and line[line.len - 1] == '\r') line = line[0 .. line.len - 1];
            if (!first) out.append(mem.gpa, '\n') catch @panic("out of memory");
            first = false;
            out.appendSlice(mem.gpa, line) catch @panic("out of memory");
            // Another line follows when the next thing after the space is `\\`.
            var q = p.i;
            while (q < p.s.len and (p.s[q] == ' ' or p.s[q] == '\t' or p.s[q] == '\n' or p.s[q] == '\r')) q += 1;
            if (q + 1 < p.s.len and p.s[q] == '\\' and p.s[q + 1] == '\\') {
                p.i = q;
                continue;
            }
            return out.items;
        }
    }

    fn digits(p: *Parser, set: enum { dec, hex, oct, bin }) ?[]const u8 {
        const start = p.i;
        var last_us = true; // a digit must come first
        while (p.i < p.s.len) {
            const c = p.s[p.i];
            const ok = switch (set) {
                .dec => std.ascii.isDigit(c),
                .hex => std.ascii.isHex(c),
                .oct => c >= '0' and c <= '7',
                .bin => c == '0' or c == '1',
            };
            if (c == '_') {
                if (last_us) return p.badStr("a `_` in a number goes between two digits");
                last_us = true;
            } else if (ok) {
                last_us = false;
            } else break;
            p.i += 1;
        }
        if (p.i == start) return p.badStr(switch (set) {
            .dec => "expected digits",
            .hex => "expected hexadecimal digits after 0x",
            .oct => "expected octal digits (0 to 7) after 0o",
            .bin => "expected binary digits (0 and 1) after 0b",
        });
        if (last_us) return p.badStr("a `_` in a number goes between two digits");
        return p.s[start..p.i];
    }

    fn clean(text: []const u8) []const u8 {
        if (std.mem.indexOfScalar(u8, text, '_') == null) return text;
        var out: std.ArrayList(u8) = .empty;
        for (text) |c| if (c != '_') out.append(mem.gpa, c) catch @panic("out of memory");
        return out.items;
    }

    fn number(p: *Parser) ?Value {
        const begin = p.i;
        var negative = false;
        if (p.peek() == '-') {
            negative = true;
            p.i += 1;
        }
        if (p.word("inf")) return .{ .float = if (negative) -std.math.inf(f64) else std.math.inf(f64) };
        if (p.word("nan")) return .{ .float = std.math.nan(f64) };
        if (!std.ascii.isDigit(p.peek())) return p.bad("expected a number after `-`: digits, inf or nan");
        // 0x, 0o, 0b
        if (p.peek() == '0' and p.i + 1 < p.s.len) {
            const base: ?u8 = switch (p.s[p.i + 1]) {
                'x' => 16,
                'o' => 8,
                'b' => 2,
                else => null,
            };
            if (base) |b| {
                p.i += 2;
                const body = p.digits(switch (b) {
                    16 => .hex,
                    8 => .oct,
                    else => .bin,
                }) orelse return null;
                const n = std.fmt.parseInt(i64, clean(body), b) catch |e| {
                    return p.badAt(begin, if (e == error.Overflow) "an integer too large for dksh (at most 9223372036854775807)" else "not a number");
                };
                return .{ .int = if (negative) -n else n };
            }
            if (std.ascii.isUpper(p.s[p.i + 1]) and std.mem.indexOfScalar(u8, "XOB", p.s[p.i + 1]) != null) {
                return p.bad("the prefix letter of a number is lowercase: 0x, 0o, 0b");
            }
        }
        const body_start = p.i;
        const int_part = p.digits(.dec) orelse return null;
        if (int_part.len > 1 and int_part[0] == '0') return p.badAt(body_start, "a decimal number does not start with 0; write 0o... for octal");
        var is_float = false;
        if (p.peek() == '.' and p.i + 1 < p.s.len and std.ascii.isDigit(p.s[p.i + 1])) {
            is_float = true;
            p.i += 1;
            _ = p.digits(.dec) orelse return null;
        }
        if (p.peek() == 'e' or p.peek() == 'E') {
            is_float = true;
            p.i += 1;
            if (p.peek() == '+' or p.peek() == '-') p.i += 1;
            if (!std.ascii.isDigit(p.peek())) return p.bad("expected the digits of the exponent");
            _ = p.digits(.dec) orelse return null;
        }
        if (p.i < p.s.len and (isIdent(p.s[p.i]) or p.s[p.i] == '.')) return p.bad("a number is followed by something that is not part of it");
        const text = clean(p.s[body_start..p.i]);
        if (is_float) {
            const f = std.fmt.parseFloat(f64, text) catch return p.badAt(begin, "not a number");
            return .{ .float = if (negative) -f else f };
        }
        const n = std.fmt.parseInt(i64, text, 10) catch |e| {
            if (e == error.Overflow) {
                // -9223372036854775808
                if (negative) {
                    const m = std.fmt.parseInt(i128, text, 10) catch return p.badAt(begin, "an integer too large for dksh");
                    if (-m == std.math.minInt(i64)) return .{ .int = std.math.minInt(i64) };
                }
                return p.badAt(begin, "an integer too large for dksh (it holds -9223372036854775808 to 9223372036854775807)");
            }
            return p.badAt(begin, "not a number");
        };
        return .{ .int = if (negative) -n else n };
    }

    fn put(p: *Parser, m: *value.Map, key: []const u8, v: Value, at: usize) bool {
        if (m.get(key) != null) {
            _ = p.badAt(at, mem.print("the key \"{s}\" is written twice", .{key}));
            return false;
        }
        m.put(mem.dupe(key), v);
        return true;
    }

    /// `.name = value` fields up to `close` (or the end of the text when `close` is 0).
    fn fields(p: *Parser, m: *value.Map, close: u8) bool {
        p.ws();
        if (close != 0 and p.peek() == close) return true;
        while (true) {
            if (p.i >= p.s.len) {
                if (close == 0) return true;
                _ = p.bad("the text ends inside a struct: a closing `}` is missing");
                return false;
            }
            const at = p.i;
            if (p.peek() != '.') {
                _ = p.bad(if (p.peek() == '"') "a struct field is written `.name = value`; a key in quotes belongs in a dictionary `{ \"key\": value }`" else "expected a struct field `.name = value`");
                return false;
            }
            p.i += 1;
            if (!isIdentStart(p.peek())) {
                _ = p.bad("expected a field name after `.`");
                return false;
            }
            const name = p.ident();
            p.ws();
            if (p.peek() != '=') {
                _ = p.bad(mem.print("expected `=` after the field name `.{s}`", .{name}));
                return false;
            }
            p.i += 1;
            p.ws();
            const v = p.val() orelse return false;
            if (!p.put(m, name, v, at)) return false;
            p.ws();
            if (close == 0) {
                if (p.i >= p.s.len) return true;
                if (p.peek() != ',') {
                    _ = p.bad("expected `,` after a value in the document");
                    return false;
                }
                p.i += 1;
                p.ws();
                if (p.i >= p.s.len) return true;
            } else {
                const done = p.separator(close, "a struct") orelse return false;
                if (done) return true;
            }
        }
    }

    fn val(p: *Parser) ?Value {
        p.ws();
        if (p.i >= p.s.len) return p.bad("a value is missing: the text ends here");
        const c = p.s[p.i];
        switch (c) {
            '"' => {
                const s = p.quoted() orelse return null;
                return Value.newStr(s);
            },
            '\\' => {
                if (p.i + 1 < p.s.len and p.s[p.i + 1] == '\\') return Value.newStr(p.multiline());
                return p.bad("a multiline string starts with two backslashes, `\\\\`");
            },
            '[' => {
                if (p.depth >= max_depth) return p.bad("nested too deeply");
                p.depth += 1;
                defer p.depth -= 1;
                p.i += 1;
                const a = Value.newArray();
                p.ws();
                if (p.peek() == ']') {
                    p.i += 1;
                    return .{ .array = a };
                }
                while (true) {
                    const v = p.val() orelse return null;
                    a.items.append(mem.gpa, v) catch @panic("out of memory");
                    const done = p.separator(']', "an array") orelse return null;
                    if (done) {
                        p.i += 1;
                        return .{ .array = a };
                    }
                }
            },
            '{' => {
                if (p.depth >= max_depth) return p.bad("nested too deeply");
                p.depth += 1;
                defer p.depth -= 1;
                p.i += 1;
                const m = Value.newMap();
                p.ws();
                if (p.peek() == '}') {
                    p.i += 1;
                    return .{ .map = m };
                }
                while (true) {
                    p.ws();
                    const at = p.i;
                    if (p.peek() != '"') return p.bad(if (p.peek() == '.') "a dictionary key is a string in quotes: `{ \"key\": value }`; `.key = value` belongs in a struct `.{ ... }`" else "expected a key in quotes");
                    const key = p.quoted() orelse return null;
                    p.ws();
                    if (p.peek() != ':') return p.bad("expected `:` after the key");
                    p.i += 1;
                    const v = p.val() orelse return null;
                    if (!p.put(m, key, v, at)) return null;
                    const done = p.separator('}', "a dictionary") orelse return null;
                    if (done) {
                        p.i += 1;
                        return .{ .map = m };
                    }
                }
            },
            '.' => {
                p.i += 1;
                if (p.peek() == '{') {
                    if (p.depth >= max_depth) return p.bad("nested too deeply");
                    p.depth += 1;
                    defer p.depth -= 1;
                    p.i += 1;
                    const m = Value.newMap();
                    if (!p.fields(m, '}')) return null;
                    p.ws();
                    p.i += 1;
                    return .{ .map = m };
                }
                if (!isIdentStart(p.peek())) return p.bad("expected a name after `.`: `.name` is an enum, `.name(value)` a union, `.{ ... }` a struct");
                const name = p.ident();
                if (p.peek() == '(') {
                    if (p.depth >= max_depth) return p.bad("nested too deeply");
                    p.depth += 1;
                    defer p.depth -= 1;
                    p.i += 1;
                    const v = p.val() orelse return null;
                    p.ws();
                    if (p.peek() != ')') return p.bad("expected `)` after the value of a union; a union holds exactly one value");
                    p.i += 1;
                    const m = Value.newMap();
                    m.put(mem.dupe(name), v);
                    return .{ .map = m };
                }
                return Value.newStr(name);
            },
            '-', '0'...'9' => return p.number(),
            else => {
                if (p.word("true")) return .{ .bool_ = true };
                if (p.word("false")) return .{ .bool_ = false };
                if (p.word("null")) return .null_;
                if (p.word("inf")) return .{ .float = std.math.inf(f64) };
                if (p.word("nan")) return .{ .float = std.math.nan(f64) };
                if (isIdentStart(c)) return p.bad("a bare word is not a value; text is written in double quotes, an enum starts with a dot (`.name`)");
                if (c == '\'') return p.bad("text is written in double quotes, never single quotes");
                if (c == '=' or c == ',' or c == ']' or c == '}' or c == ')' or c == ':') return p.bad("a value is missing before this");
                return p.bad("unexpected character");
            },
        }
    }
};

/// Parse `text`; on failure returns null and fills `failure`.
pub fn parse(text: []const u8, failure: *Failure) ?Value {
    var p: Parser = .{ .s = text };
    // A byte order mark is not part of the text.
    if (std.mem.startsWith(u8, text, "\xEF\xBB\xBF")) p.i = 3;
    p.ws();
    if (p.i >= text.len) {
        failure.* = .{ .message = "the document is empty; write a value, or fields such as `.name = \"x\",`", .offset = p.i };
        return null;
    }
    // `.name =` at the top starts a struct without its braces.
    var braceless = false;
    if (text[p.i] == '.') {
        var q = p.i + 1;
        if (q < text.len and Parser.isIdentStart(text[q])) {
            while (q < text.len and Parser.isIdent(text[q])) q += 1;
            while (q < text.len and (text[q] == ' ' or text[q] == '\t' or text[q] == '\n' or text[q] == '\r')) q += 1;
            braceless = q < text.len and text[q] == '=';
        }
    }
    var result: ?Value = null;
    if (braceless) {
        const m = Value.newMap();
        if (p.fields(m, 0)) result = .{ .map = m };
    } else {
        result = p.val();
        if (result != null) {
            p.ws();
            if (p.i < text.len) {
                failure.* = .{ .message = "unexpected data after the value; a document is one value, or fields `.name = value,`", .offset = p.i };
                return null;
            }
        }
    }
    if (result != null) return result;
    failure.* = p.fail orelse .{ .message = "invalid Ziggy", .offset = p.i };
    return null;
}

// ------------------------------------------------------------------ writing

pub const Options = struct { structs: bool = false };

fn isIdentifier(s: []const u8) bool {
    if (s.len == 0 or !Parser.isIdentStart(s[0])) return false;
    for (s) |c| if (!Parser.isIdent(c)) return false;
    return true;
}

fn quote(out: *std.ArrayList(u8), s: []const u8) void {
    out.append(mem.gpa, '"') catch {};
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        switch (c) {
            '"' => out.appendSlice(mem.gpa, "\\\"") catch {},
            '\\' => out.appendSlice(mem.gpa, "\\\\") catch {},
            '\n' => out.appendSlice(mem.gpa, "\\n") catch {},
            '\r' => out.appendSlice(mem.gpa, "\\r") catch {},
            '\t' => out.appendSlice(mem.gpa, "\\t") catch {},
            0...8, 11, 12, 14...31, 127 => out.print(mem.gpa, "\\x{x:0>2}", .{c}) catch {},
            0x80...0xff => {
                // Text that is valid UTF-8 stays as it is; any other byte is written \xNN.
                const n = std.unicode.utf8ByteSequenceLength(c) catch 0;
                if (n > 1 and i + n <= s.len and std.unicode.utf8ValidateSlice(s[i .. i + n])) {
                    out.appendSlice(mem.gpa, s[i .. i + n]) catch {};
                    i += n;
                    continue;
                }
                out.print(mem.gpa, "\\x{x:0>2}", .{c}) catch {};
            },
            else => out.append(mem.gpa, c) catch {},
        }
        i += 1;
    }
    out.append(mem.gpa, '"') catch {};
}

fn indent(out: *std.ArrayList(u8), level: usize) void {
    out.append(mem.gpa, '\n') catch {};
    out.appendNTimes(mem.gpa, ' ', level * 2) catch {};
}

fn isScalar(v: Value) bool {
    return switch (v) {
        .array => |a| a.items.items.len == 0,
        .map => |m| m.m.count() == 0,
        else => true,
    };
}

fn structKeys(m: *const value.Map) bool {
    if (m.m.count() == 0) return false;
    for (m.m.keys()) |k| if (!isIdentifier(k)) return false;
    return true;
}

/// Append `v` as Ziggy. Returns the reason when a value has no Ziggy form, else null.
pub fn stringify(out: *std.ArrayList(u8), v: Value, o: Options, level: usize, top: bool) ?[]const u8 {
    if (level > max_depth) return "a value nested too deeply (or one that contains itself)";
    switch (v) {
        .null_ => out.appendSlice(mem.gpa, "null") catch {},
        .bool_ => |b| out.appendSlice(mem.gpa, if (b) "true" else "false") catch {},
        .int => |i| out.print(mem.gpa, "{d}", .{i}) catch {},
        .float => |f| value.formatFloat(out, f),
        .str => |s| quote(out, s),
        .enum_value => |e| out.print(mem.gpa, ".{s}", .{e.name}) catch {},
        .datetime => |d| quote(out, d.text()),
        .array => |a| {
            if (a.items.items.len == 0) {
                out.appendSlice(mem.gpa, "[]") catch {};
                return null;
            }
            // Short lists of plain values stay on a line.
            var flat = true;
            for (a.items.items) |item| if (!isScalar(item)) {
                flat = false;
                break;
            };
            if (flat) {
                var line: std.ArrayList(u8) = .empty;
                line.append(mem.gpa, '[') catch {};
                for (a.items.items, 0..) |item, i| {
                    if (i > 0) line.appendSlice(mem.gpa, ", ") catch {};
                    if (stringify(&line, item, o, level + 1, false)) |bad| return bad;
                }
                line.append(mem.gpa, ']') catch {};
                if (line.items.len <= 72 and std.mem.indexOfScalar(u8, line.items, '\n') == null) {
                    out.appendSlice(mem.gpa, line.items) catch {};
                    return null;
                }
            }
            out.append(mem.gpa, '[') catch {};
            for (a.items.items) |item| {
                indent(out, level + 1);
                if (stringify(out, item, o, level + 1, false)) |bad| return bad;
                out.append(mem.gpa, ',') catch {};
            }
            indent(out, level);
            out.append(mem.gpa, ']') catch {};
        },
        .map => |m| {
            const as_struct = o.structs and (structKeys(m) or (m.m.count() == 0));
            if (m.m.count() == 0) {
                out.appendSlice(mem.gpa, if (as_struct) ".{}" else "{}") catch {};
                return null;
            }
            // The document itself is a struct without its braces.
            const bare = top and as_struct;
            if (!bare) out.appendSlice(mem.gpa, if (as_struct) ".{" else "{") catch {};
            const inner = if (bare) level else level + 1;
            var first = true;
            var it = m.m.iterator();
            while (it.next()) |e| {
                if (!(bare and first)) indent(out, inner);
                first = false;
                if (as_struct) {
                    out.print(mem.gpa, ".{s} = ", .{e.key_ptr.*}) catch {};
                } else {
                    quote(out, e.key_ptr.*);
                    out.appendSlice(mem.gpa, ": ") catch {};
                }
                if (stringify(out, e.value_ptr.*, o, inner, false)) |bad| return bad;
                out.append(mem.gpa, ',') catch {};
            }
            if (!bare) {
                indent(out, level);
                out.append(mem.gpa, '}') catch {};
            }
        },
        else => return v.typeName(),
    }
    return null;
}

test "parse reads the documented forms" {
    var f: Failure = undefined;
    const v = parse(".a = 1,\n.b = [\"x\", .y, .z(2)], // c\n.c = { \"k\": 0x1_f },\n", &f) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(usize, 3), v.map.m.count());
    try std.testing.expectEqual(@as(i64, 31), v.map.get("c").?.map.get("k").?.int);
    try std.testing.expectEqualStrings("z", v.map.get("b").?.array.items.items[2].map.m.keys()[0]);
}

test "parse says where and why" {
    var f: Failure = undefined;
    try std.testing.expect(parse("[1, 2", &f) == null);
    try std.testing.expect(std.mem.indexOf(u8, f.message, "closing `]`") != null);
    try std.testing.expect(parse("bar", &f) == null);
    try std.testing.expectEqual(@as(usize, 0), f.offset);
    try std.testing.expect(parse(".a = 1, .a = 2", &f) == null);
    try std.testing.expect(std.mem.indexOf(u8, f.message, "twice") != null);
}

test "stringify writes what parse reads" {
    var f: Failure = undefined;
    const v = parse("{ \"a\": [1, 2.5, nan], \"b\": \"h\\xffi\\n\", \"c\": {} }", &f) orelse return error.TestUnexpectedResult;
    var out: std.ArrayList(u8) = .empty;
    try std.testing.expect(stringify(&out, v, .{}, 0, true) == null);
    const back = parse(out.items, &f) orelse return error.TestUnexpectedResult;
    var out2: std.ArrayList(u8) = .empty;
    try std.testing.expect(stringify(&out2, back, .{}, 0, true) == null);
    try std.testing.expectEqualStrings(out.items, out2.items);
}
