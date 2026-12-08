// SPDX-License-Identifier: GPL-2.0-or-later
//! dksh's regular expressions (SPEC 5.12), on regex-zig.
//!
//! Matching is guaranteed linear time per search: the Rust dialect has no
//! backreferences or lookaround, and a pattern too large for the linear-time
//! engines is refused. Text is matched as UTF-8; classes and case folding are
//! ASCII unless the `u` flag is given.
//!
//! A byte that is not part of a valid UTF-8 sequence (a file name can hold
//! one) matches as U+FFFD, so `.` and negated classes still cover it. regex-zig
//! never matches such bytes, so `subject` rewrites them first and `search`
//! translates positions back.

const std = @import("std");
const chars = @import("text.zig");
const mem = @import("mem.zig");
const rz = @import("regex_zig");

/// Human-readable reason for the last failed `compile`, with a caret line.
pub var last_error: []const u8 = "";

pub const Group = struct { name: []const u8, index: usize };

fn oom() noreturn {
    @panic("out of memory");
}

/// A string prepared for matching. Prepare it once and search it many times.
pub const Subject = struct {
    /// What the engine reads: always valid UTF-8.
    text: []const u8,
    /// For each position in `text` (and its end), the position in the original
    /// string. Null when the string was valid UTF-8 and `text` is the original.
    origin: ?[]const usize = null,
};

pub fn subject(s: []const u8) Subject {
    if (std.unicode.utf8ValidateSlice(s)) return .{ .text = s };
    var text: std.ArrayList(u8) = .empty;
    var origin: std.ArrayList(usize) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        var n: usize = std.unicode.utf8ByteSequenceLength(s[i]) catch 0;
        if (n != 0 and (i + n > s.len or !std.unicode.utf8ValidateSlice(s[i..][0..n]))) n = 0;
        const piece = if (n == 0) "\u{FFFD}" else s[i..][0..n];
        text.appendSlice(mem.gpa, piece) catch oom();
        for (0..piece.len) |k| origin.append(mem.gpa, if (n == 0) i else i + k) catch oom();
        i += @max(n, 1);
    }
    origin.append(mem.gpa, s.len) catch oom();
    return .{ .text = text.items, .origin = origin.items };
}

fn before(want: usize, have: usize) std.math.Order {
    return std.math.order(want, have);
}

pub const Regex = struct {
    pattern: []const u8,
    names: []const Group,
    compiled: rz.Regex,
    // Reused by every search (the shell is single-threaded).
    searcher: rz.Searcher,
    result: []?[2]usize,

    /// Leftmost match at or after `from`; capture 0 is the whole match.
    /// Positions are in the original string. The returned slice is reused by
    /// the next `search` on this regex.
    pub fn search(self: *Regex, subj: Subject, from: usize) ?[]const ?[2]usize {
        const start = if (subj.origin) |o| std.sort.lowerBound(usize, o, from, before) else from;
        if (start > subj.text.len) return null;
        // Only the backtracker can exceed a step limit, and `compile` refuses
        // patterns that need it.
        const m = (self.searcher.find(subj.text, start) catch oom()) orelse return null;
        for (self.result, 0..) |*r, g| {
            r.* = m.group(@intCast(g));
            if (subj.origin) |o| if (r.*) |span| {
                r.* = .{ o[span[0]], o[span[1]] };
            };
        }
        return self.result;
    }
};

/// Sets `last_error` to `msg` with a caret under byte offset `at` of `pattern`.
fn fail(pattern: []const u8, at: usize, msg: []const u8) error{Invalid} {
    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(mem.gpa, msg) catch oom();
    out.appendSlice(mem.gpa, "\n  pattern: ") catch oom();
    out.appendSlice(mem.gpa, pattern) catch oom();
    out.appendSlice(mem.gpa, "\n           ") catch oom();
    out.appendNTimes(mem.gpa, ' ', chars.scan(pattern[0..@min(at, pattern.len)])) catch oom();
    const escape = at + 1 < pattern.len and pattern[at] == '\\';
    out.appendSlice(mem.gpa, if (escape) "^^" else "^") catch oom();
    last_error = out.items;
    return error.Invalid;
}

/// regex-zig's message, without the name of the dialect dksh happens to use.
fn describe(msg: []const u8) []const u8 {
    if (std.mem.startsWith(u8, msg, "back-references"))
        return "backreferences are not supported (patterns must run in linear time)";
    if (std.mem.startsWith(u8, msg, "look-behind"))
        return "lookbehind is not supported (patterns must run in linear time)";
    if (std.mem.startsWith(u8, msg, "group construct"))
        return "this (?...) group is not supported (patterns must run in linear time)";
    for ([_][]const u8{ " by the Rust dialect", " in the Rust dialect" }) |tail| {
        if (std.mem.endsWith(u8, msg, tail)) return msg[0 .. msg.len - tail.len];
    }
    return msg;
}

/// Compile `pattern`. `flags` is any of `i m s x u`; failures set `last_error`.
pub fn compile(pattern: []const u8, flags: []const u8) error{Invalid}!*Regex {
    var ignore_case = false;
    var unicode = false;
    var inline_flags: std.ArrayList(u8) = .empty;
    for (flags) |c| switch (c) {
        'i' => ignore_case = true,
        'u' => unicode = true,
        'm', 's', 'x' => inline_flags.append(mem.gpa, c) catch oom(),
        else => {
            last_error = mem.print("unknown regex flag '{c}' (valid flags: i m s x u)", .{c});
            return error.Invalid;
        },
    };
    const prefix = if (inline_flags.items.len > 0) mem.print("(?{s})", .{inline_flags.items}) else "";
    const full = mem.print("{s}{s}", .{ prefix, pattern });

    const re = mem.gpa.create(Regex) catch oom();
    var diag: rz.Diagnostic = .{};
    re.compiled = rz.Regex.compile(mem.gpa, full, .{
        .dialect = .rust,
        .utf8 = true,
        .unicode = unicode,
        .ignore_case = ignore_case,
    }, &diag) catch |e| switch (e) {
        error.OutOfMemory => oom(),
        else => return fail(pattern, diag.pos -| prefix.len, describe(diag.message)),
    };
    if (!re.compiled.isLinearTime()) return fail(pattern, 0, "pattern is too large to run in linear time");

    // regex-zig has no public accessor for the group names.
    const names = mem.gpa.alloc(Group, re.compiled.prog.names.len) catch oom();
    for (re.compiled.prog.names, names) |n, *out| out.* = .{ .name = n.name, .index = n.index };
    re.names = names;
    re.pattern = mem.dupe(pattern);
    re.searcher = re.compiled.searcher(mem.gpa) catch oom();
    re.result = mem.gpa.alloc(?[2]usize, re.compiled.groupCount() + 1) catch oom();
    return re;
}

// ================================================================== tests

fn expectMatch(pat: []const u8, flags: []const u8, input: []const u8, want: ?[]const u8) !void {
    const re = try compile(pat, flags);
    const caps = re.search(subject(input), 0);
    if (want) |w| {
        const c = caps orelse {
            std.debug.print("pattern {s} should match {s}\n", .{ pat, input });
            return error.TestExpectedMatch;
        };
        const got = input[c[0].?[0]..c[0].?[1]];
        try std.testing.expectEqualStrings(w, got);
    } else if (caps != null) {
        std.debug.print("pattern {s} should not match {s}\n", .{ pat, input });
        return error.TestUnexpectedMatch;
    }
}

// Cases adapted from RE2's search tests: literals, classes, anchors,
// quantifiers, alternation, and leftmost-first semantics.
test "re2 search: literals and anchors" {
    try expectMatch("a", "", "a", "a");
    try expectMatch("a", "", "zyzzyva", "a");
    try expectMatch("a+", "", "baaab", "aaa");
    try expectMatch("(?:(?:^).)", "", "\n", null);
    try expectMatch("^abc$", "", "abc", "abc");
    try expectMatch("^abc$", "", "xabc", null);
    try expectMatch("a$", "", "a\n", null);
    try expectMatch("^b", "m", "a\nb", "b");
    try expectMatch("a$", "m", "a\nb", "a");
    try expectMatch("\\Aab\\z", "m", "ab", "ab");
    try expectMatch("\\bfoo\\b", "", "a foo b", "foo");
    try expectMatch("\\bfoo\\b", "", "afoob", null);
    try expectMatch("\\Boo\\B", "", "foob", "oo");
}

test "re2 search: quantifiers" {
    try expectMatch("a*", "", "baaab", "");
    try expectMatch("a*", "", "aaab", "aaa");
    try expectMatch("a+?", "", "aaa", "a");
    try expectMatch("a*?", "", "aaa", "");
    try expectMatch("a??", "", "a", "");
    try expectMatch("a{2}", "", "aaa", "aa");
    try expectMatch("a{2,}", "", "aaaa", "aaaa");
    try expectMatch("a{2,3}", "", "aaaa", "aaa");
    try expectMatch("a{2,3}?", "", "aaaa", "aa");
    try expectMatch("(abc){2}", "", "abcabcabc", "abcabc");
    try std.testing.expectError(error.Invalid, compile("a{,2}", "")); // write \\{
    try std.testing.expectError(error.Invalid, compile("x{1}{2}", "")); // nested
    try expectMatch("(a*)*", "", "b", "");
    try expectMatch("(a*)+", "", "b", "");
    try expectMatch("(a|b)*", "", "abba", "abba");
}

test "re2 search: alternation is leftmost-first" {
    try expectMatch("a|ab", "", "ab", "a");
    try expectMatch("ab|a", "", "ab", "ab");
    try expectMatch("(a|ab)(c|bcd)", "", "abcd", "abcd");
    try expectMatch("a+b|a+", "", "aaa", "aaa");
    try expectMatch("x*|y", "", "y", "");
    try expectMatch("(?:a|b)c", "", "bc", "bc");
}

test "re2 search: classes" {
    try expectMatch("[a-c]+", "", "xabcabcx", "abcabc");
    try expectMatch("[^a-c]+", "", "abcxyzabc", "xyz");
    try expectMatch("[[:alpha:]]+", "", "123abc456", "abc");
    try expectMatch("[[:^alpha:]]+", "", "abc123def", "123");
    try expectMatch("[\\d]+", "", "ab12cd", "12");
    try expectMatch("[\\D]+", "", "12ab34", "ab");
    try expectMatch("[]a]+", "", "x]a]x", "]a]");
    try expectMatch("[a-]+", "", "x-a-x", "-a-");
    try expectMatch("\\w+", "", "  foo_1 ", "foo_1");
    try expectMatch("\\s+", "", "a \t\nb", " \t\n");
    try expectMatch("\\S+", "", "  ab ", "ab");
    try expectMatch(".", "", "\n", null);
    try expectMatch(".", "s", "\n", "\n");
    try expectMatch(".+", "", "ab\ncd", "ab");
}

test "re2 search: escapes and flags" {
    try expectMatch("\\x41", "", "A", "A");
    try expectMatch("\\x{41}", "", "A", "A");
    try expectMatch("\\u{263A}", "", "\u{263A}", "\u{263A}");
    try expectMatch("a\\.b", "", "a.b", "a.b");
    try expectMatch("a\\.b", "", "axb", null);
    try expectMatch("\\t\\n", "", "\t\n", "\t\n");
    try expectMatch("ABC", "i", "xabcx", "abc");
    try expectMatch("[a-z]+", "i", "ABC", "ABC");
    try expectMatch("[^a]", "i", "A", null);
    try expectMatch("a b # comment\n c", "x", "abc", "abc");
    try expectMatch("a b", "x", "a b", null);
}

test "re2 search: groups" {
    const re = try compile("(?<key>\\w+)\\s*=\\s*(?<value>.*)", "");
    const caps = re.search(subject("name = dakota"), 0).?;
    try std.testing.expectEqual(@as(usize, 3), caps.len);
    try std.testing.expectEqualStrings("name", "name = dakota"[caps[1].?[0]..caps[1].?[1]]);
    try std.testing.expectEqualStrings("dakota", "name = dakota"[caps[2].?[0]..caps[2].?[1]]);
    try std.testing.expectEqualStrings("key", re.names[0].name);
    const opt = try compile("(a)|(b)", "");
    const oc = opt.search(subject("b"), 0).?;
    try std.testing.expect(oc[1] == null);
    try std.testing.expect(oc[2] != null);
}

test "re2 search: searching from an offset keeps context" {
    const re = try compile("\\bab", "");
    try std.testing.expect(re.search(subject("xab ab"), 1) != null);
    try std.testing.expectEqual(@as(usize, 4), re.search(subject("xab ab"), 1).?[0].?[0]);
    const anchored = try compile("^a", "");
    try std.testing.expect(anchored.search(subject("aa"), 1) == null);
}

test "unicode: u flag" {
    try expectMatch("^\\p{Lu}", "u", "\u{C4}", "\u{C4}"); // Ä
    try expectMatch("^\\p{Lu}", "u", "\u{E4}", null); // ä
    try expectMatch("\\p{Greek}+", "u", "abc\u{3B1}\u{3B2}def", "\u{3B1}\u{3B2}");
    try expectMatch("\\P{L}+", "u", "ab12cd", "12");
    try expectMatch("\\w+", "u", "na\u{EF}ve!", "na\u{EF}ve");
    try expectMatch("\\w+", "", "na\u{EF}ve!", "na");
    try expectMatch("\u{DF}", "iu", "SS", null); // simple folding only
    try expectMatch("\u{E4}", "iu", "\u{C4}", "\u{C4}");
    try expectMatch("\u{3C3}", "iu", "\u{3A3}", "\u{3A3}");
    try expectMatch(".", "", "\u{1F600}", "\u{1F600}");
    try expectMatch("\\d", "u", "\u{663}", "\u{663}"); // Arabic-Indic digit
    try expectMatch("\\d", "", "\u{663}", null);
}

test "rejects what would break linear time" {
    for ([_][]const u8{ "(a)\\1", "(?=a)", "(?!a)", "(?<=a)", "(?<!a)", "a*+", "\\k<x>" }) |pat| {
        try std.testing.expectError(error.Invalid, compile(pat, ""));
        try std.testing.expect(last_error.len > 0);
    }
    try std.testing.expectError(error.Invalid, compile("(", ""));
    try std.testing.expectError(error.Invalid, compile(")", ""));
    try std.testing.expectError(error.Invalid, compile("[a", ""));
    try std.testing.expectError(error.Invalid, compile("a{3,2}", ""));
    try std.testing.expectError(error.Invalid, compile("*a", ""));
    try std.testing.expectError(error.Invalid, compile("\\p{L}{40}", "u")); // too large
    try std.testing.expectError(error.Invalid, compile("a", "q"));
}

test "pathological pattern runs in linear time" {
    const re = try compile("(a*)*b", "");
    const input = try std.testing.allocator.alloc(u8, 100_000);
    defer std.testing.allocator.free(input);
    @memset(input, 'a');
    try std.testing.expect(re.search(subject(input), 0) == null);
    const re2 = try compile("(a|aa)+$", "");
    try std.testing.expect(re2.search(subject(input), 0) != null);
}

test "invalid UTF-8 bytes match as U+FFFD, at their own positions" {
    try expectMatch("a.b", "", "a\xffb", "a\xffb");
    try expectMatch("a[^x]b", "", "a\x80b", "a\x80b");
    try expectMatch("^..$", "", "\xc3a", "\xc3a"); // truncated sequence
    try expectMatch("\\w+", "", "\xffab\xff", "ab");
    try expectMatch("b$", "", "\xff\xffb", "b");
    const s = subject("\xff\xffab\xffab");
    const re = try compile("ab", "");
    try std.testing.expectEqual([2]usize{ 2, 4 }, re.search(s, 0).?[0].?);
    try std.testing.expectEqual([2]usize{ 5, 7 }, re.search(s, 3).?[0].?);
    try std.testing.expect(re.search(s, 7) == null);
}
