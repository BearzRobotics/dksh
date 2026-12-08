// SPDX-License-Identifier: GPL-2.0-or-later
//! How many terminal columns a string takes. Terminals differ over emoji made
//! of several characters; this follows the common reading.

const std = @import("std");
const data = @import("width_table.zig");

fn within(table: []const [2]u21, cp: u21) bool {
    var lo: usize = 0;
    var hi: usize = table.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        if (cp < table[mid][0]) {
            hi = mid;
        } else if (cp > table[mid][1]) {
            lo = mid + 1;
        } else return true;
    }
    return false;
}

/// One character taken alone. Control characters take no column.
pub fn ofCodepoint(cp: u21) u2 {
    if (cp < 0x20 or (cp >= 0x7f and cp < 0xa0)) return 0;
    if (cp < 0x300) return 1;
    if (within(&data.zero, cp)) return 0;
    if (within(&data.wide, cp)) return 2;
    return 1;
}

/// The columns `s` takes. A byte that is not UTF-8 counts as one.
pub fn of(s: []const u8) usize {
    var total: usize = 0;
    var i: usize = 0;
    // What came before: an emoji, a joiner after one, half a flag.
    var picture = false;
    var joined = false;
    var flag = false;
    var last: u2 = 0;
    while (i < s.len) {
        const n = std.unicode.utf8ByteSequenceLength(s[i]) catch 0;
        const cp: u21 = blk: {
            if (n > 0 and i + n <= s.len) {
                if (std.unicode.utf8Decode(s[i..][0..n])) |u| {
                    i += n;
                    break :blk u;
                } else |_| {}
            }
            i += 1;
            break :blk 0xFFFD;
        };
        if (cp == 0x200D) {
            joined = picture;
            continue;
        }
        // "Show the character before as an emoji": two columns.
        if (cp == 0xFE0F) {
            if (picture and last == 1) {
                total += 1;
                last = 2;
            }
            continue;
        }
        // A skin tone colors the emoji before it.
        if (cp >= 0x1F3FB and cp <= 0x1F3FF and picture) continue;
        if (cp >= 0x1F1E6 and cp <= 0x1F1FF) {
            if (!flag) total += 2;
            flag = !flag;
            picture = false;
            joined = false;
            continue;
        }
        const w = ofCodepoint(cp);
        const is_picture = cp >= 0xA9 and within(&data.pictographic, cp);
        if (joined and is_picture) {
            joined = false;
            continue;
        }
        joined = false;
        flag = false;
        total += w;
        if (w > 0) {
            picture = is_picture;
            last = w;
        }
    }
    return total;
}

test "widths" {
    const t = std.testing;
    try t.expectEqual(@as(usize, 5), of("hello"));
    try t.expectEqual(@as(usize, 6), of("日本語"));
    try t.expectEqual(@as(usize, 1), of("e\u{301}"));
    try t.expectEqual(@as(usize, 2), of("😀"));
    try t.expectEqual(@as(usize, 2), of("👍🏽"));
    try t.expectEqual(@as(usize, 2), of("👨\u{200D}👩\u{200D}👧"));
    try t.expectEqual(@as(usize, 2), of("\u{2764}\u{FE0F}"));
    try t.expectEqual(@as(usize, 4), of("🇺🇸🇫🇷"));
    try t.expectEqual(@as(usize, 2), of("a\xffb") - 1);
    try t.expectEqual(@as(usize, 2), of("한"));
    try t.expectEqual(@as(usize, 1), of("\u{AD}"));
}
