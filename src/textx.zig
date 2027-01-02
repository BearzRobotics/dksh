// SPDX-License-Identifier: GPL-2.0-or-later
//! More text and list functions: `text.split` without a separator, `text.cut`, the `trim` family,
//! `text.fit`, `text.encode` and `text.decode`, `text.regexEscape`, `list.repeat`, `list.range` and
//! `hash.hmac`. (The audit that asked for them is in the changelog of 0.16.0.)

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const value = @import("value.zig");
const chars = @import("text.zig");
const width = @import("width.zig");
const stages = @import("stages.zig");
const case = @import("case.zig");
const lib = @import("lib.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;

fn needStr(ip: *Interp, v: Value, span: Span, who: []const u8, what: []const u8) Error![]const u8 {
    if (v != .str) return ip.raise(span, "{s}: {s} must be a string, got {s}", .{ who, what, v.typeName() });
    return v.str;
}

fn needInt(ip: *Interp, v: Value, span: Span, who: []const u8, what: []const u8) Error!i64 {
    if (v != .int) return ip.raise(span, "{s}: {s} must be a whole number, got {s}", .{ who, what, v.typeName() });
    return v.int;
}

fn strOf(s: []const u8) Value {
    return .{ .str = mem.dupe(s) };
}

// ------------------------------------------------------------ code points

const Cp = struct { cp: u32, len: usize };
/// What an invalid byte counts as: a value no code point has, so it never equals one.
const invalid_base: u32 = 0x110000;

fn cpAt(s: []const u8, i: usize) Cp {
    const n = std.unicode.utf8ByteSequenceLength(s[i]) catch return .{ .cp = invalid_base + s[i], .len = 1 };
    if (i + n > s.len) return .{ .cp = invalid_base + s[i], .len = 1 };
    const cp = std.unicode.utf8Decode(s[i .. i + n]) catch return .{ .cp = invalid_base + s[i], .len = 1 };
    return .{ .cp = cp, .len = n };
}

fn appendCp(out: *std.ArrayList(u8), cp: u21) void {
    var buf: [4]u8 = undefined;
    const n = std.unicode.utf8Encode(cp, &buf) catch {
        out.appendSlice(mem.gpa, "\u{FFFD}") catch @panic("out of memory");
        return;
    };
    out.appendSlice(mem.gpa, buf[0..n]) catch @panic("out of memory");
}

fn inSet(set: []const u8, cp: u32) bool {
    var i: usize = 0;
    while (i < set.len) {
        const c = cpAt(set, i);
        if (c.cp == cp) return true;
        i += c.len;
    }
    return false;
}

// ------------------------------------------------------------------ trim

const default_trim = " \t\r\n";

fn trimmed(s: []const u8, set: []const u8, front: bool, back: bool) []const u8 {
    var lo: usize = 0;
    var hi = s.len;
    if (front) while (lo < hi) {
        const c = cpAt(s, lo);
        if (!inSet(set, c.cp)) break;
        lo += c.len;
    };
    if (back) while (hi > lo) {
        var st = hi - 1;
        while (st > lo and (s[st] & 0xC0) == 0x80 and hi - st < 4) st -= 1;
        var c = cpAt(s, st);
        if (st + c.len != hi) {
            st = hi - 1;
            c = .{ .cp = invalid_base + s[st], .len = 1 };
        }
        if (!inSet(set, c.cp)) break;
        hi = st;
    };
    return s[lo..hi];
}

fn trimWith(ip: *Interp, args: []const Value, span: Span, who: []const u8, front: bool, back: bool) Error!Value {
    const s = try needStr(ip, args[0], span, who, "the text");
    const set = if (args.len > 1) try needStr(ip, args[1], span, who, "the characters") else default_trim;
    return .{ .str = trimmed(s, set, front, back) };
}

pub fn trim(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return trimWith(ip, args, span, "text.trim", true, true);
}

pub fn trimStart(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return trimWith(ip, args, span, "text.trimStart", true, false);
}

pub fn trimEnd(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return trimWith(ip, args, span, "text.trimEnd", false, true);
}

pub fn trimPrefix(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "text.trimPrefix", "the text");
    const p = try needStr(ip, args[1], span, "text.trimPrefix", "the prefix");
    return .{ .str = if (std.mem.startsWith(u8, s, p)) s[p.len..] else s };
}

pub fn trimSuffix(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "text.trimSuffix", "the text");
    const p = try needStr(ip, args[1], span, "text.trimSuffix", "the suffix");
    return .{ .str = if (std.mem.endsWith(u8, s, p)) s[0 .. s.len - p.len] else s };
}

// ----------------------------------------------------------- split, cut

fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == 0x0b or c == 0x0c;
}

/// `text.split(s)` on runs of white space, `text.split(s, sep)`, `text.split(s, sep, limit)`.
pub fn split(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "text.split", "the text");
    const out = Value.newArray();
    if (args.len == 1) {
        var it = std.mem.tokenizeAny(u8, s, " \t\n\r\x0b\x0c");
        while (it.next()) |piece| out.items.append(mem.gpa, .{ .str = piece }) catch @panic("out of memory");
        return .{ .array = out };
    }
    var limit: usize = std.math.maxInt(usize);
    if (args.len > 2) {
        const n = try needInt(ip, args[2], span, "text.split", "the limit");
        if (n < 1) return ip.raise(span, "text.split: the limit is the most pieces to make, 1 or more, got {d}", .{n});
        limit = @intCast(n);
    }
    // null for the separator is the default: split at white space (to give a limit as well).
    if (args[1] == .null_) {
        const space = " \t\n\r\x0b\x0c";
        var i: usize = 0;
        while (true) {
            while (i < s.len and std.mem.indexOfScalar(u8, space, s[i]) != null) i += 1;
            if (i >= s.len) break;
            if (out.items.items.len + 1 == limit) {
                out.items.append(mem.gpa, .{ .str = s[i..] }) catch @panic("out of memory");
                break;
            }
            var j = i;
            while (j < s.len and std.mem.indexOfScalar(u8, space, s[j]) == null) j += 1;
            out.items.append(mem.gpa, .{ .str = s[i..j] }) catch @panic("out of memory");
            i = j;
        }
        return .{ .array = out };
    }
    const sep = try needStr(ip, args[1], span, "text.split", "the separator");
    if (sep.len == 0) {
        var i: usize = 0;
        while (i < s.len) {
            if (out.items.items.len + 1 == limit) {
                out.items.append(mem.gpa, .{ .str = s[i..] }) catch @panic("out of memory");
                break;
            }
            const e = i + chars.charLen(s, i);
            out.items.append(mem.gpa, .{ .str = s[i..e] }) catch @panic("out of memory");
            i = e;
        }
        return .{ .array = out };
    }
    var rest = s;
    while (out.items.items.len + 1 < limit) {
        const at = std.mem.indexOf(u8, rest, sep) orelse break;
        out.items.append(mem.gpa, .{ .str = rest[0..at] }) catch @panic("out of memory");
        rest = rest[at + sep.len ..];
    }
    out.items.append(mem.gpa, .{ .str = rest }) catch @panic("out of memory");
    return .{ .array = out };
}

/// `text.cut(s, sep)`: [before, after] at the first `sep`, or null when it is not there.
pub fn cut(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "text.cut", "the text");
    const sep = try needStr(ip, args[1], span, "text.cut", "the separator");
    if (sep.len == 0) return ip.raise(span, "text.cut: the separator must not be empty", .{});
    const at = std.mem.indexOf(u8, s, sep) orelse return .null_;
    return value.arrayOf(&.{ .{ .str = s[0..at] }, .{ .str = s[at + sep.len ..] } });
}

// ------------------------------------------------------------------- fit

const Align = enum { left, right, center };

/// `text.fit(s, columns, {align, ellipsis, fill})`: exactly `columns` terminal columns wide.
pub fn fit(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "text.fit", "the text");
    const cols_n = try needInt(ip, args[1], span, "text.fit", "the columns");
    if (cols_n < 0 or cols_n > 100_000) return ip.raise(span, "text.fit: the columns are 0 to 100000, got {d}", .{cols_n});
    const cols: usize = @intCast(cols_n);
    var how: Align = .left;
    var ellipsis: []const u8 = "";
    var fill: []const u8 = " ";
    if (args.len > 2) {
        if (args[2] != .map) return ip.raise(span, "text.fit: the options are {{align, ellipsis, fill}}, got {s}", .{args[2].typeName()});
        var it = args[2].map.m.iterator();
        while (it.next()) |e| {
            const key = e.key_ptr.*;
            // A setting given as null is left at its default.
            if (e.value_ptr.* == .null_ and (std.mem.eql(u8, key, "align") or std.mem.eql(u8, key, "ellipsis") or std.mem.eql(u8, key, "fill"))) continue;
            if (std.mem.eql(u8, key, "align")) {
                const a = try needStr(ip, e.value_ptr.*, span, "text.fit", "align");
                how = std.meta.stringToEnum(Align, a) orelse return ip.raise(span, "text.fit: align is \"left\", \"right\" or \"center\", not \"{s}\"", .{a});
            } else if (std.mem.eql(u8, key, "ellipsis")) {
                ellipsis = try needStr(ip, e.value_ptr.*, span, "text.fit", "ellipsis");
            } else if (std.mem.eql(u8, key, "fill")) {
                fill = try needStr(ip, e.value_ptr.*, span, "text.fit", "fill");
                if (fill.len == 0 or width.of(fill) != 1 or chars.count(fill) != 1) return ip.raise(span, "text.fit: fill is one character that takes one column, got \"{s}\"", .{fill});
            } else return ip.raise(span, "text.fit: no option \"{s}\"; there are align, ellipsis and fill", .{key});
        }
    }
    var out: std.ArrayList(u8) = .empty;
    var used = width.of(s);
    if (used > cols) {
        // Cut: leave room for the ellipsis, when it fits at all.
        const ell_w = width.of(ellipsis);
        const room = if (ell_w <= cols) cols - ell_w else cols;
        const mark = if (ell_w <= cols) ellipsis else "";
        var w: usize = 0;
        var i: usize = 0;
        while (i < s.len) {
            const c = cpAt(s, i);
            const cw: usize = if (c.cp < invalid_base) width.ofCodepoint(@intCast(c.cp)) else 1;
            if (w + cw > room) break;
            w += cw;
            i += c.len;
        }
        out.appendSlice(mem.gpa, s[0..i]) catch @panic("out of memory");
        out.appendSlice(mem.gpa, mark) catch @panic("out of memory");
        used = w + width.of(mark);
    } else out.appendSlice(mem.gpa, s) catch @panic("out of memory");
    const pad = cols - used;
    if (pad == 0) return .{ .str = out.items };
    const before: usize = switch (how) {
        .left => 0,
        .right => pad,
        .center => pad / 2,
    };
    var result: std.ArrayList(u8) = .empty;
    result.ensureTotalCapacity(mem.gpa, out.items.len + pad * fill.len) catch @panic("out of memory");
    for (0..before) |_| result.appendSliceAssumeCapacity(fill);
    result.appendSliceAssumeCapacity(out.items);
    for (0..pad - before) |_| result.appendSliceAssumeCapacity(fill);
    return .{ .str = result.items };
}

// -------------------------------------------------------------- encodings

const Encoding = enum { @"utf-8", @"utf-16le", @"utf-16be", latin1 };

fn encodingOf(ip: *Interp, v: Value, span: Span, who: []const u8) Error!Encoding {
    const name = try needStr(ip, v, span, who, "the encoding");
    return std.meta.stringToEnum(Encoding, name) orelse
        ip.raise(span, "{s}: the encodings are \"utf-8\", \"utf-16le\", \"utf-16be\" and \"latin1\", not \"{s}\"", .{ who, name });
}

fn unit(s: []const u8, i: usize, big: bool) u16 {
    return if (big) (@as(u16, s[i]) << 8) | s[i + 1] else (@as(u16, s[i + 1]) << 8) | s[i];
}

/// `text.decode(bytes, encoding)`: text from bytes in another encoding; what cannot be read becomes U+FFFD.
pub fn decode(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "text.decode", "the bytes");
    const enc = try encodingOf(ip, args[1], span, "text.decode");
    var out: std.ArrayList(u8) = .empty;
    switch (enc) {
        .latin1 => for (s) |b| appendCp(&out, b),
        .@"utf-8" => {
            var i: usize = 0;
            while (i < s.len) {
                const c = cpAt(s, i);
                if (c.cp >= invalid_base) appendCp(&out, 0xFFFD) else out.appendSlice(mem.gpa, s[i .. i + c.len]) catch @panic("out of memory");
                i += c.len;
            }
        },
        .@"utf-16le", .@"utf-16be" => {
            const big = enc == .@"utf-16be";
            var i: usize = 0;
            while (i + 1 < s.len) {
                const u = unit(s, i, big);
                i += 2;
                if (u >= 0xD800 and u <= 0xDBFF) {
                    if (i + 1 < s.len) {
                        const low = unit(s, i, big);
                        if (low >= 0xDC00 and low <= 0xDFFF) {
                            i += 2;
                            appendCp(&out, @intCast(0x10000 + ((@as(u32, u) - 0xD800) << 10) + (@as(u32, low) - 0xDC00)));
                            continue;
                        }
                    }
                    appendCp(&out, 0xFFFD);
                } else if (u >= 0xDC00 and u <= 0xDFFF) {
                    appendCp(&out, 0xFFFD);
                } else appendCp(&out, u);
            }
            if (i < s.len) appendCp(&out, 0xFFFD);
        },
    }
    return .{ .str = out.items };
}

/// `text.encode(s, encoding)`: the bytes of text in another encoding.
pub fn encode(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "text.encode", "the text");
    const enc = try encodingOf(ip, args[1], span, "text.encode");
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        const c = cpAt(s, i);
        if (c.cp >= invalid_base) return ip.raise(span, "text.encode: the text is not valid UTF-8 at byte {d}", .{i});
        switch (enc) {
            .@"utf-8" => out.appendSlice(mem.gpa, s[i .. i + c.len]) catch @panic("out of memory"),
            .latin1 => {
                if (c.cp > 0xFF) return ip.raise(span, "text.encode: U+{X:0>4} cannot be written in latin1", .{c.cp});
                out.append(mem.gpa, @intCast(c.cp)) catch @panic("out of memory");
            },
            .@"utf-16le", .@"utf-16be" => {
                var units: [2]u16 = undefined;
                var n: usize = 1;
                if (c.cp >= 0x10000) {
                    const v = c.cp - 0x10000;
                    units[0] = @intCast(0xD800 + (v >> 10));
                    units[1] = @intCast(0xDC00 + (v & 0x3FF));
                    n = 2;
                } else units[0] = @intCast(c.cp);
                for (units[0..n]) |u| {
                    const hi: u8 = @intCast(u >> 8);
                    const lo: u8 = @intCast(u & 0xFF);
                    if (enc == .@"utf-16be") out.appendSlice(mem.gpa, &.{ hi, lo }) catch @panic("out of memory") else out.appendSlice(mem.gpa, &.{ lo, hi }) catch @panic("out of memory");
                }
            },
        }
        i += c.len;
    }
    return .{ .str = out.items };
}

// ------------------------------------------------------------ regexEscape

/// `text.regexEscape(s)`: `s` with the characters a regular expression gives a meaning put behind a backslash.
pub fn regexEscape(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "text.regexEscape", "the text");
    var out: std.ArrayList(u8) = .empty;
    for (s) |c| {
        // A space and # too: the x flag would otherwise skip them. A tab or a
        // line break is written by name for the same reason.
        const named: ?[]const u8 = switch (c) {
            '\t' => "\\t",
            '\n' => "\\n",
            '\r' => "\\r",
            0x0b => "\\v",
            0x0c => "\\f",
            else => null,
        };
        if (named) |n| {
            out.appendSlice(mem.gpa, n) catch @panic("out of memory");
            continue;
        }
        if (std.mem.indexOfScalar(u8, "\\.+*?()|[]{}^$ #", c) != null) out.append(mem.gpa, '\\') catch @panic("out of memory");
        out.append(mem.gpa, c) catch @panic("out of memory");
    }
    return .{ .str = out.items };
}

// ------------------------------------------------------------------ lists

fn copyOf(v: Value) Value {
    switch (v) {
        .array => |a| {
            const out = Value.newArray();
            out.items.ensureTotalCapacity(mem.gpa, a.items.items.len) catch @panic("out of memory");
            for (a.items.items) |item| out.items.appendAssumeCapacity(copyOf(item));
            return .{ .array = out };
        },
        .map => |m| {
            const out = Value.newMap();
            var it = m.m.iterator();
            while (it.next()) |e| out.put(e.key_ptr.*, copyOf(e.value_ptr.*));
            return .{ .map = out };
        },
        else => return v,
    }
}

const max_items: i64 = 10_000_000;

/// `list.repeat(v, n)`: a list of `n` items; arrays and maps are copied for each, so they are not shared.
pub fn listRepeat(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const n = try needInt(ip, args[1], span, "list.repeat", "the count");
    if (n < 0 or n > max_items) return ip.raise(span, "list.repeat: the count is 0 to {d}, got {d}", .{ max_items, n });
    const out = Value.newArray();
    out.items.ensureTotalCapacity(mem.gpa, @intCast(n)) catch @panic("out of memory");
    for (0..@intCast(n)) |_| out.items.appendAssumeCapacity(copyOf(args[0]));
    return .{ .array = out };
}

/// `list.range(start, end, step = 1)`: the ints from `start` up to, not including, `end`.
pub fn listRange(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const start = try needInt(ip, args[0], span, "list.range", "the start");
    const end = try needInt(ip, args[1], span, "list.range", "the end");
    const step = if (args.len > 2) try needInt(ip, args[2], span, "list.range", "the step") else 1;
    if (step == 0) return ip.raise(span, "list.range: the step must not be 0", .{});
    // How many items, worked out before anything is made.
    const a: i128 = start;
    const b: i128 = end;
    const st: i128 = step;
    const count: i128 = if (st > 0)
        (if (b > a) @divTrunc(b - a + st - 1, st) else 0)
    else
        (if (a > b) @divTrunc(a - b + (-st) - 1, -st) else 0);
    if (count > max_items) return ip.raise(span, "list.range: more than {d} items", .{max_items});
    const out = Value.newArray();
    out.items.ensureTotalCapacity(mem.gpa, @intCast(count)) catch @panic("out of memory");
    var v: i128 = a;
    for (0..@intCast(count)) |_| {
        out.items.appendAssumeCapacity(.{ .int = @intCast(v) });
        v += st;
    }
    return .{ .array = out };
}

// -------------------------------------------------------------------- hmac

/// `hash.hmac(algorithm, key, message)`: the HMAC as lowercase hex. The algorithms are "sha256" and "sha512".
pub fn hmac(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const algo = try needStr(ip, args[0], span, "hash.hmac", "the algorithm");
    const key = try needStr(ip, args[1], span, "hash.hmac", "the key");
    const msg = try needStr(ip, args[2], span, "hash.hmac", "the message");
    if (std.mem.eql(u8, algo, "sha256")) {
        const H = std.crypto.auth.hmac.sha2.HmacSha256;
        var d: [H.mac_length]u8 = undefined;
        H.create(&d, msg, key);
        const h = std.fmt.bytesToHex(d, .lower);
        return strOf(&h);
    }
    if (std.mem.eql(u8, algo, "sha512")) {
        const H = std.crypto.auth.hmac.sha2.HmacSha512;
        var d: [H.mac_length]u8 = undefined;
        H.create(&d, msg, key);
        const h = std.fmt.bytesToHex(d, .lower);
        return strOf(&h);
    }
    return ip.raise(span, "hash.hmac: the algorithms are \"sha256\" and \"sha512\", not \"{s}\"", .{algo});
}

// ------------------------------------------------- names for stages and operators
//
// The functions below add no behaviour of their own: each runs the stage or operator the help text
// names, so a script gets the same result whichever it writes.

/// Puts the function's name on an error raised at this call.
fn nameIn(ip: *Interp, e: anyerror, span: Span, who: []const u8, stage: []const u8) void {
    if (e == error.Raise and ip.err.span.file == span.file and ip.err.span.start == span.start and ip.err.span.end == span.end and
        !std.mem.startsWith(u8, ip.err.message, who))
    {
        var said = ip.err.message;
        // "chunks takes ...": the name of the stage gives way to the one called.
        if (stage.len > 0 and std.mem.startsWith(u8, said, stage) and said.len > stage.len and (said[stage.len] == ' ' or said[stage.len] == ':')) {
            ip.err.message = mem.print("{s}{s}", .{ who, said[stage.len..] });
        } else ip.err.message = mem.print("{s}: {s}", .{ who, said });
    }
}

/// Runs the stage; an error of the stage's own (raised at this call, not inside a function the
/// script gave it) says which function was called, since the stage's messages name the stage.
fn stageFn(comptime who: []const u8, comptime stage: []const u8) value.NativeFn {
    return struct {
        fn call(ip: *Interp, args: []const Value, span: Span) Error!Value {
            return stages.run(ip, stage, args[0], args[1..], span) catch |e| {
                nameIn(ip, e, span, who, stage);
                return e;
            };
        }
    }.call;
}

/// `list.sort(items, by...)` is `items |> sortBy(by...)`.
pub const listSort = stageFn("list.sort", "sortBy");
/// `list.reverse(items)` is `items |> reverse`.
pub const listReverse = stageFn("list.reverse", "reverse");
/// `list.unique(items, by...)` is `items |> uniq(by...)`.
pub const listUnique = stageFn("list.unique", "uniq");
/// `list.flatten(items, by...)` is `items |> flatten(by...)`.
pub const listFlatten = stageFn("list.flatten", "flatten");
/// `list.zip(items, other)` is `items |> zip(other)`.
pub const listZip = stageFn("list.zip", "zip");
/// `list.chunk(items, n)` is `items |> chunks(n)`.
pub const listChunk = stageFn("list.chunk", "chunks");
/// `list.any(items, condition)` is `items |> any(condition)`.
pub const listAny = stageFn("list.any", "any");
/// `text.lines(s)` is `s |> lines`.
pub fn textLines(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .str and args[0] != .array and args[0] != .seq) return ip.raise(span, "text.lines: needs text, got {s}", .{args[0].typeName()});
    return linesStage(ip, args, span);
}
const linesStage = stageFn("text.lines", "lines");

/// `list.find(items, condition)`: the first item the condition is true for, or null.
pub fn listFind(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return findItem(ip, args, span) catch |e| {
        nameIn(ip, e, span, "list.find", "");
        return e;
    };
}

fn findItem(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .array) return ip.raise(span, "the first argument must be a list, got {s}", .{args[0].typeName()});
    try stages.needCall(ip, args[1], span);
    var i: usize = 0;
    while (i < args[0].array.items.items.len) : (i += 1) {
        const item = args[0].array.items.items[i];
        const r = try ip.callValue(args[1], &.{item}, span);
        if (r != .bool_) return ip.raise(span, "the condition must be true or false, got {s}", .{r.typeName()});
        if (r.bool_) return item;
    }
    return .null_;
}

/// `list.merge(map, more...)`: a new map with the keys of them all; a later one wins.
pub fn listMerge(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const out = Value.newMap();
    for (args) |a| {
        if (a != .map) return ip.raise(span, "list.merge: needs maps, got {s}", .{a.typeName()});
        for (a.map.m.keys(), a.map.m.values()) |k, v| out.put(k, v);
    }
    return .{ .map = out };
}

/// `list.contains(items_or_map, x)` is `x in items_or_map`.
pub fn listContains(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .array and args[0] != .map) return ip.raise(span, "list.contains: the first argument must be a list or a map, got {s}", .{args[0].typeName()});
    return ip.binaryOp(.in, args[1], args[0], span);
}

/// `text.contains(s, part)` is `part in s`.
pub fn textContains(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "text.contains", "the text");
    const part = try needStr(ip, args[1], span, "text.contains", "the part to find");
    return .{ .bool_ = std.mem.indexOf(u8, s, part) != null };
}

/// `text.indexOf(s, part)` is `list.indexOf(s, part)`: the character position of the first `part`, or null.
pub fn textIndexOf(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = try needStr(ip, args[0], span, "text.indexOf", "the text");
    _ = try needStr(ip, args[1], span, "text.indexOf", "the part to find");
    return lib.indexOf(ip, args, span);
}

/// `text.count(s, part)`: how many times `part` is in `s`, not overlapping.
pub fn textCount(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "text.count", "the text");
    const part = try needStr(ip, args[1], span, "text.count", "the part to count");
    if (part.len == 0) return ip.raise(span, "text.count: the part to count must not be empty", .{});
    var n: i64 = 0;
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, s, at, part)) |hit| {
        n += 1;
        at = hit + part.len;
    }
    return .{ .int = n };
}

/// `text.reverse(s)`: the characters (code points) of `s` last first.
pub fn textReverse(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "text.reverse", "the text");
    const out = mem.gpa.alloc(u8, s.len) catch @panic("out of memory");
    var i: usize = 0;
    var end = s.len;
    while (i < s.len) {
        const n = chars.charLen(s, i);
        @memcpy(out[end - n .. end], s[i .. i + n]);
        end -= n;
        i += n;
    }
    return .{ .str = out };
}

/// `text.title(s)`: the first letter of each word in upper case, the rest lower.
/// A word starts at the start of the text or after white space.
pub fn textTitle(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "text.title", "the text");
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    var start = true;
    while (i < s.len) {
        const n = chars.charLen(s, i);
        const piece = s[i .. i + n];
        i += n;
        const c = cpAt(piece, 0);
        if (c.cp < invalid_base and (c.cp == ' ' or c.cp == '\t' or c.cp == '\n' or c.cp == '\r' or c.cp == 0xA0 or c.cp == 0x3000)) {
            start = true;
            out.appendSlice(mem.gpa, piece) catch @panic("out of memory");
            continue;
        }
        const changed = (if (start) case.upper(mem.gpa, piece, .default) else case.lower(mem.gpa, piece, .default)) catch @panic("out of memory");
        out.appendSlice(mem.gpa, changed) catch @panic("out of memory");
        start = false;
    }
    return .{ .str = out.items };
}

/// `text.padLeft(s, width, fill = " ")`: `s` with `fill` in front up to `width` terminal columns.
/// Text that is as wide already is returned as it is; it is never cut (`text.fit` cuts).
pub fn textPadLeft(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "text.padLeft", "the text");
    const want = try needInt(ip, args[1], span, "text.padLeft", "the width");
    if (want < 0 or want > 100_000) return ip.raise(span, "text.padLeft: the width is 0 to 100000, got {d}", .{want});
    var fill: []const u8 = " ";
    if (args.len > 2) {
        fill = try needStr(ip, args[2], span, "text.padLeft", "the fill");
        if (fill.len == 0 or width.of(fill) != 1 or chars.count(fill) != 1) return ip.raise(span, "text.padLeft: the fill is one character that takes one column, got \"{s}\"", .{fill});
    }
    const have = width.of(s);
    const w: usize = @intCast(want);
    if (have >= w) return .{ .str = s };
    var out: std.ArrayList(u8) = .empty;
    for (0..w - have) |_| out.appendSlice(mem.gpa, fill) catch @panic("out of memory");
    out.appendSlice(mem.gpa, s) catch @panic("out of memory");
    return .{ .str = out.items };
}

/// The fill of `text.padRight` and `text.center`: one character that takes one column, a space when not given.
fn fillOf(ip: *Interp, args: []const Value, span: Span, who: []const u8) Error![]const u8 {
    if (args.len <= 2) return " ";
    const fill = try needStr(ip, args[2], span, who, "the fill");
    if (fill.len == 0 or width.of(fill) != 1 or chars.count(fill) != 1) return ip.raise(span, "{s}: the fill is one character that takes one column, got \"{s}\"", .{ who, fill });
    return fill;
}

/// `text.padRight(s, width, fill = " ")`: `s` with `fill` after it up to `width` terminal columns.
/// Text that is as wide already is returned as it is; it is never cut (`text.fit` cuts).
pub fn textPadRight(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "text.padRight", "the text");
    const want = try needInt(ip, args[1], span, "text.padRight", "the width");
    if (want < 0 or want > 100_000) return ip.raise(span, "text.padRight: the width is 0 to 100000, got {d}", .{want});
    const fill = try fillOf(ip, args, span, "text.padRight");
    const have = width.of(s);
    const w: usize = @intCast(want);
    if (have >= w) return .{ .str = s };
    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(mem.gpa, s) catch @panic("out of memory");
    for (0..w - have) |_| out.appendSlice(mem.gpa, fill) catch @panic("out of memory");
    return .{ .str = out.items };
}

/// `text.center(s, width, fill = " ")`: `s` with `fill` on both sides up to `width` terminal columns;
/// when the padding is odd the extra one goes after the text. Never cuts.
pub fn textCenter(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "text.center", "the text");
    const want = try needInt(ip, args[1], span, "text.center", "the width");
    if (want < 0 or want > 100_000) return ip.raise(span, "text.center: the width is 0 to 100000, got {d}", .{want});
    const fill = try fillOf(ip, args, span, "text.center");
    const have = width.of(s);
    const w: usize = @intCast(want);
    if (have >= w) return .{ .str = s };
    const left = (w - have) / 2;
    var out: std.ArrayList(u8) = .empty;
    for (0..left) |_| out.appendSlice(mem.gpa, fill) catch @panic("out of memory");
    out.appendSlice(mem.gpa, s) catch @panic("out of memory");
    for (0..w - have - left) |_| out.appendSlice(mem.gpa, fill) catch @panic("out of memory");
    return .{ .str = out.items };
}
