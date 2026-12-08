// SPDX-License-Identifier: GPL-2.0-or-later
//! Strings are bytes; scripts count them in characters (SPEC 5.2). A character
//! is one UTF-8 encoded code point, and every byte that is not part of a valid
//! sequence is a character of its own. Nothing is ever rewritten.

const std = @import("std");

/// Bytes in the character that starts at `s[i]`.
pub fn charLen(s: []const u8, i: usize) usize {
    if (s[i] < 0x80) return 1;
    const n = std.unicode.utf8ByteSequenceLength(s[i]) catch return 1;
    if (n > s.len - i or !std.unicode.utf8ValidateSlice(s[i..][0..n])) return 1;
    return n;
}

/// Start of the character that ends where the one at `p` begins.
fn prevStart(s: []const u8, p: usize) usize {
    var k: usize = 2;
    while (k <= 4 and k <= p) : (k += 1) {
        // A lead byte is never inside another character, so it is a start.
        if (s[p - k] >= 0xc0 and charLen(s, p - k) == k) return p - k;
    }
    return p - 1;
}

/// Characters in `s`, by reading all of it.
pub fn scan(s: []const u8) usize {
    var i: usize = 0;
    var n: usize = 0;
    while (i < s.len) : (n += 1) i += if (s[i] < 0x80) 1 else charLen(s, i);
    return n;
}

/// Bytes taken by the first `n` characters, or all of `s` if it has fewer.
pub fn prefix(s: []const u8, n: usize) usize {
    var i: usize = 0;
    var left = n;
    while (i < s.len and left > 0) : (left -= 1) i += charLen(s, i);
    return i;
}

// A loop over `s[i]` must not read the string again at every step. The last few
// long strings keep their length and the last position looked up: an all-ASCII
// string is then indexed directly, and any other is walked from the nearest
// known position. Strings are immutable, and these pointers are roots for the
// collector, so a cached address cannot come to hold a different string.

const Info = struct { s: []const u8 = "", chars: usize = 0, ci: usize = 0, bi: usize = 0 };

/// Strings up to this long are simply read each time.
const short = 64;
var slots: [8]Info = @splat(.{});
var next_slot: usize = 0;

fn info(s: []const u8) *Info {
    for (&slots) |*e| {
        if (e.s.ptr == s.ptr and e.s.len == s.len) return e;
    }
    const e = &slots[next_slot];
    next_slot = (next_slot + 1) % slots.len;
    e.* = .{ .s = s, .chars = scan(s) };
    return e;
}

/// Length of `s` in characters.
pub fn count(s: []const u8) usize {
    return if (s.len <= short) scan(s) else info(s).chars;
}

/// Byte offset of character `index`, which is at most `count(s)`.
pub fn offset(s: []const u8, index: usize) usize {
    if (s.len <= short) return prefix(s, index);
    const e = info(s);
    if (e.chars == s.len) return index;
    const from_cursor = @max(index, e.ci) - @min(index, e.ci);
    if (index < from_cursor) {
        e.ci = 0;
        e.bi = 0;
    } else if (e.chars - index < from_cursor) {
        e.ci = e.chars;
        e.bi = s.len;
    }
    while (e.ci < index) : (e.ci += 1) e.bi += charLen(s, e.bi);
    while (e.ci > index) : (e.ci -= 1) e.bi = prevStart(s, e.bi);
    return e.bi;
}

/// Characters before byte offset `at`, which is on a character boundary.
pub fn indexAt(s: []const u8, at: usize) usize {
    if (s.len <= short) return scan(s[0..at]);
    const e = info(s);
    if (e.chars == s.len) return at;
    if (at < @max(at, e.bi) - @min(at, e.bi)) {
        e.ci = 0;
        e.bi = 0;
    }
    while (e.bi < at) : (e.ci += 1) e.bi += charLen(s, e.bi);
    while (e.bi > at) : (e.ci -= 1) e.bi = prevStart(s, e.bi);
    return e.ci;
}

test "characters, with invalid bytes counted one each" {
    const t = std.testing;
    try t.expectEqual(@as(usize, 5), scan("h\u{e9}llo"));
    try t.expectEqual(@as(usize, 1), scan("\u{1f600}"));
    try t.expectEqual(@as(usize, 4), scan("a\xff\xe2\x82")); // bad byte, cut-off sequence
    try t.expectEqual(@as(usize, 3), scan("\xed\xa0\x80")); // a surrogate is not a character
}

test "offsets agree in both directions and from any starting point" {
    const t = std.testing;
    const unit = "ab\u{e9}\xff\u{20ac}x\x80\x80\u{1f600}z\xe2\x82";
    var buf: [unit.len * 12]u8 = undefined;
    for (0..12) |r| @memcpy(buf[r * unit.len ..][0..unit.len], unit);
    const s: []const u8 = &buf;
    var starts: [200]usize = undefined;
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (i += charLen(s, i)) {
        starts[n] = i;
        n += 1;
    }
    starts[n] = s.len;
    try t.expectEqual(n, count(s));
    var seed: usize = 1;
    for (0..2000) |_| {
        seed = (seed *% 75 + 74) % 65537;
        const k = seed % (n + 1);
        try t.expectEqual(starts[k], offset(s, k));
        const j = (seed / 7) % (n + 1);
        try t.expectEqual(j, indexAt(s, starts[j]));
    }
}
