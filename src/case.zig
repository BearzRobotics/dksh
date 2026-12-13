// SPDX-License-Identifier: GPL-2.0-or-later
//! Upper and lower case of UTF-8 text, character by character: the simple one-to-one mappings of the
//! Unicode Character Database, which is what the C library's `towupper` and `towlower` give in a UTF-8
//! locale, on every system (dksh does not ask the locale). No context rules (the final sigma stays as
//! the table has it), no `ß` to `SS`, no Turkish dotted and dotless `i`. Bytes that are not UTF-8 are
//! kept as they are.

const std = @import("std");
const data = @import("case_table.zig");

fn lookup(table: []const data.Run, cp: u21) u21 {
    var lo: usize = 0;
    var hi: usize = table.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const r = table[mid];
        if (cp < r.first) {
            hi = mid;
        } else if (cp > r.last) {
            lo = mid + 1;
        } else {
            if ((cp - r.first) % r.step != 0) return cp;
            return @intCast(@as(i32, cp) + r.delta);
        }
    }
    return cp;
}

pub fn upperChar(cp: u21) u21 {
    return lookup(&data.upper, cp);
}

pub fn lowerChar(cp: u21) u21 {
    return lookup(&data.lower, cp);
}

/// The language whose own rules apply. `default` is the table alone.
pub const Lang = enum {
    default,
    /// Turkish and Azeri: `i` is upper case `İ`, `I` is lower case `ı`.
    turkic,

    /// A language tag such as `tr`, `az`, `en` or `pt-BR`. Null for a tag that is not well formed, or that
    /// has rules dksh does not know yet (Lithuanian); `unsupported` says which.
    pub fn parse(tag: []const u8) ?Lang {
        var buf: [3]u8 = undefined;
        const end = std.mem.indexOfAny(u8, tag, "-_") orelse tag.len;
        if (end < 2 or end > 3) return null;
        for (tag[0..end], 0..) |c, i| {
            if (!std.ascii.isAlphabetic(c)) return null;
            buf[i] = std.ascii.toLower(c);
        }
        const code = buf[0..end];
        if (std.mem.eql(u8, code, "tr") or std.mem.eql(u8, code, "az")) return .turkic;
        if (unsupported(tag)) return null;
        return .default;
    }

    /// Languages with case rules that this does not have.
    pub fn unsupported(tag: []const u8) bool {
        return tag.len >= 2 and std.ascii.eqlIgnoreCase(tag[0..2], "lt") and (tag.len == 2 or tag[2] == '-' or tag[2] == '_');
    }
};

fn upperTurkic(cp: u21) u21 {
    return if (cp == 'i') 0x130 else upperChar(cp);
}

fn lowerTurkic(cp: u21) u21 {
    return switch (cp) {
        'I' => 0x131,
        0x130 => 'i',
        else => lowerChar(cp),
    };
}

fn convert(gpa: std.mem.Allocator, s: []const u8, comptime map: fn (u21) u21) std.mem.Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.ensureTotalCapacity(gpa, s.len);
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        if (c < 0x80) {
            const m = map(c);
            if (m < 0x80) {
                try out.append(gpa, @intCast(m));
            } else { // Turkish i is upper case İ: two bytes
                var buf: [4]u8 = undefined;
                const len = std.unicode.utf8Encode(m, &buf) catch unreachable;
                try out.appendSlice(gpa, buf[0..len]);
            }
            i += 1;
            continue;
        }
        const n = std.unicode.utf8ByteSequenceLength(c) catch 0;
        const cp = if (n > 0 and i + n <= s.len) std.unicode.utf8Decode(s[i .. i + n]) catch null else null;
        if (cp) |code| {
            var buf: [4]u8 = undefined;
            const len = std.unicode.utf8Encode(map(code), &buf) catch unreachable;
            try out.appendSlice(gpa, buf[0..len]);
            i += n;
        } else {
            try out.append(gpa, c); // not UTF-8: left as it is
            i += 1;
        }
    }
    return out.toOwnedSlice(gpa);
}

pub fn upper(gpa: std.mem.Allocator, s: []const u8, lang: Lang) std.mem.Allocator.Error![]u8 {
    return switch (lang) {
        .default => convert(gpa, s, upperChar),
        .turkic => convert(gpa, s, upperTurkic),
    };
}

pub fn lower(gpa: std.mem.Allocator, s: []const u8, lang: Lang) std.mem.Allocator.Error![]u8 {
    return switch (lang) {
        .default => convert(gpa, s, lowerChar),
        .turkic => convert(gpa, s, lowerTurkic),
    };
}

test "simple case mappings" {
    const t = std.testing;
    const a = t.allocator;
    const cases = [_][3][]const u8{
        .{ "abc ÄÖÜ é ñ", "ABC ÄÖÜ É Ñ", "abc äöü é ñ" },
        .{ "Ωmega σίγμα", "ΩMEGA ΣΊΓΜΑ", "ωmega σίγμα" },
        .{ "привет Мир", "ПРИВЕТ МИР", "привет мир" },
        .{ "straße", "STRAßE", "straße" },
        .{ "ǆ ǅ Ǆ", "Ǆ Ǆ Ǆ", "ǆ ǆ ǆ" },
        .{ "日本語 😀", "日本語 😀", "日本語 😀" },
    };
    for (cases) |c| {
        const u = try upper(a, c[0], .default);
        defer a.free(u);
        try t.expectEqualStrings(c[1], u);
        const l = try lower(a, c[0], .default);
        defer a.free(l);
        try t.expectEqualStrings(c[2], l);
    }
    const bad = try upper(a, "a\xffb", .default);
    defer a.free(bad);
    try t.expectEqualStrings("A\xffB", bad);
}

test "Turkish and Azeri" {
    const t = std.testing;
    const a = t.allocator;
    const u = try upper(a, "istanbul ıI", .turkic);
    defer a.free(u);
    try t.expectEqualStrings("İSTANBUL II", u);
    const l = try lower(a, "ISPARTA İ", .turkic);
    defer a.free(l);
    try t.expectEqualStrings("ısparta i", l);
    try t.expect(Lang.parse("tr") == .turkic and Lang.parse("AZ-Latn") == .turkic and Lang.parse("en_US") == .default);
    try t.expect(Lang.parse("lt") == null and Lang.parse("x") == null and Lang.parse("german") == null);
}
