// SPDX-License-Identifier: GPL-2.0-or-later
//! Tab completion (SPEC 6.2): commands, files, variables and members.

const std = @import("std");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const builtins = @import("builtins.zig");
const structured = @import("structured.zig");
const help = @import("help.zig");
const argcomplete = @import("argcomplete.zig");
const editor = @import("editor.zig");
const value = @import("value.zig");
const Interp = @import("interp.zig").Interp;

const Item = editor.Item;

const keywords = [_][]const u8{ "var", "const", "if", "else", "while", "for", "fn", "class", "struct", "return", "break", "continue", "try", "catch", "import", "yield", "enum", "switch", "defer" };

fn lessItem(_: void, a: Item, b: Item) bool {
    return std.mem.lessThan(u8, a.shown, b.shown);
}

const Collector = struct {
    items: std.ArrayList(Item) = .empty,
    seen: std.StringHashMapUnmanaged(void) = .empty,

    fn add(c: *Collector, it: Item) void {
        if (c.seen.contains(it.text)) return;
        c.seen.put(mem.gpa, it.text, {}) catch return;
        c.items.append(mem.gpa, it) catch return;
    }

    fn addName(c: *Collector, prefix: []const u8, name: []const u8, append: []const u8) void {
        if (std.mem.startsWith(u8, name, prefix)) c.add(.{ .text = name, .shown = name, .append = append });
    }
};

/// Characters that need a backslash in an unquoted word.
fn needsEscape(c: u8, first: bool) bool {
    return switch (c) {
        ' ', '\t', '"', '\'', '$', '*', '?', '[', ']', '(', ')', '<', '>', '|', '&', ';', '\\', '{', '}' => true,
        '#', '~' => first,
        else => false,
    };
}

fn escapeWord(s: []const u8, quote: u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    // A line break or another control character cannot follow a backslash:
    // write the word in quotes, with escapes.
    const control = for (s) |c| {
        if (c < 0x20 or c == 0x7f) break true;
    } else false;
    if (quote == 0 and control) {
        out.append(mem.gpa, '"') catch {};
        for (s) |c| switch (c) {
            '\n' => out.appendSlice(mem.gpa, "\\n") catch {},
            '\r' => out.appendSlice(mem.gpa, "\\r") catch {},
            '\t' => out.appendSlice(mem.gpa, "\\t") catch {},
            '"', '$', '\\' => out.appendSlice(mem.gpa, &.{ '\\', c }) catch {},
            0...8, 11, 12, 14...0x1f, 0x7f => out.print(mem.gpa, "\\u{{{x}}}", .{c}) catch {},
            else => out.append(mem.gpa, c) catch {},
        };
        out.append(mem.gpa, '"') catch {};
        return out.items;
    }
    for (s, 0..) |c, i| {
        if (quote == 0) {
            if (needsEscape(c, i == 0)) out.append(mem.gpa, '\\') catch {};
        } else if (c == quote or (quote == '"' and (c == '$' or c == '\\'))) {
            out.append(mem.gpa, '\\') catch {};
        }
        out.append(mem.gpa, c) catch {};
    }
    return out.items;
}

fn unescapeWord(s: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] == '\\' and i + 1 < s.len) i += 1;
        out.append(mem.gpa, s[i]) catch {};
    }
    return out.items;
}

const WordInfo = struct {
    start: usize,
    quote: u8,
    /// First word of its command?
    command_position: bool,
    /// Where the current command starts in the text.
    cmd_start: usize,
};

pub fn isAssignment(word: []const u8) bool {
    const eq = std.mem.indexOfScalar(u8, word, '=') orelse return false;
    if (eq == 0 or std.ascii.isDigit(word[0])) return false;
    for (word[0..eq]) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_') return false;
    }
    return true;
}

fn findWord(text: []const u8, cursor: usize) WordInfo {
    var quote: u8 = 0;
    var start: usize = 0;
    var words: usize = 0; // words seen so far in the current command, including this one
    var in_word = false;
    var i: usize = 0;
    var cmd_start: usize = 0;
    while (i < cursor) : (i += 1) {
        const c = text[i];
        if (quote != 0) {
            if (c == '\\' and quote == '"' and i + 1 < cursor) {
                i += 1;
            } else if (c == quote) quote = 0;
            continue;
        }
        if (c == '\\' and i + 1 < cursor) {
            if (!in_word) {
                in_word = true;
                start = i;
                words += 1;
            }
            i += 1;
            continue;
        }
        const sep = c == ' ' or c == '\t' or c == '\n';
        const op = c == '|' or c == ';' or c == '&' or c == '(' or c == '{' or c == '\n';
        if (sep or op or c == ')' or c == '<' or c == '>') {
            // `NAME=value` before a command does not make it an argument.
            if (in_word and words == 1 and isAssignment(text[start..i])) {
                words = 0;
                cmd_start = i + 1;
            }
            in_word = false;
            if (op) {
                words = 0;
                cmd_start = i + 1;
            }
            start = i + 1;
            continue;
        }
        if (!in_word) {
            in_word = true;
            start = i;
            words += 1;
        }
        if (c == '"' or c == '\'') quote = c;
    }
    if (!in_word) {
        start = cursor;
        words += 1;
    }
    return .{ .start = start, .quote = 0, .command_position = words == 1, .cmd_start = cmd_start };
}

fn addVariables(ip: *Interp, c: *Collector, prefix: []const u8, append: []const u8) void {
    for (ip.globals.entries()) |e| {
        if (e.slot.value != .func) c.addName(prefix, e.name, append);
    }
    for (ip.env_map.m.keys()) |k| c.addName(prefix, k, append);
    c.addName(prefix, "args", append);
}

fn addMembers(ip: *Interp, c: *Collector, name: []const u8, prefix: []const u8) bool {
    const found: value.Value = if (ip.globals.lookup(name)) |slot| slot.value else .{ .group = builtins.findGroup(name) orelse return false };
    switch (found) {
        .group => |g| {
            var it = g.members.iterator();
            while (it.next()) |e| c.addName(prefix, e.key_ptr.*, switch (e.value_ptr.*) {
                .native, .func, .class => "(",
                else => "",
            });
            return true;
        },
        .map => |m| {
            for (m.m.keys()) |k| c.addName(prefix, k, "");
            return true;
        },
        .object => |o| {
            for (o.fields.keys()) |k| c.addName(prefix, k, "");
            var cls: ?*value.Class = o.class;
            while (cls) |cl| : (cls = cl.parent) {
                var mi = cl.methods.iterator();
                while (mi.next()) |e| c.addName(prefix, e.key_ptr.*, "(");
            }
            return true;
        },
        .regex => {
            for ([_][]const u8{ "test", "match", "matchAll", "replace", "split" }) |m| c.addName(prefix, m, "(");
            return true;
        },
        else => return false,
    }
}

fn addCommands(ip: *Interp, c: *Collector, prefix: []const u8) void {
    // Names are also valid here when the cursor is inside an expression like print(na|.
    addVariables(ip, c, prefix, "");
    for (keywords) |k| c.addName(prefix, k, " ");
    for (builtins.commandNames()) |cmd| c.addName(prefix, cmd.name, " ");
    for (builtins.nativeNames()) |n| c.addName(prefix, n.name, "(");
    for (builtins.groupNames()) |g| c.addName(prefix, g.name, ".");
    for (ip.globals.entries()) |e| {
        if (e.slot.value == .func) c.addName(prefix, e.name, " ");
    }
    const pv = ip.env_map.get("PATH");
    const path = if (pv) |p| (if (p == .str) p.str else "") else "/usr/bin:/bin";
    var dirs = std.mem.splitScalar(u8, path, ':');
    while (dirs.next()) |dir| {
        const names = sys.listDir(mem.gpa, if (dir.len == 0) "." else dir) catch continue;
        for (names) |n| {
            if (!std.mem.startsWith(u8, n, prefix)) continue;
            if (n[0] == '.' and prefix.len == 0) continue;
            const full = std.fs.path.join(mem.gpa, &.{ dir, n }) catch continue;
            if (sys.isExecutable(mem.gpa, full)) c.add(.{ .text = escapeWord(n, 0), .shown = n, .append = " " });
        }
    }
}

fn addFiles(ip: *Interp, c: *Collector, word: []const u8, quote: u8, dirs_only: bool) void {
    const slash = std.mem.lastIndexOfScalar(u8, word, '/');
    const dir_part = if (slash) |s| word[0 .. s + 1] else "";
    const base = if (slash) |s| word[s + 1 ..] else word;
    var list_dir: []const u8 = if (dir_part.len == 0) "." else dir_part;
    if (std.mem.startsWith(u8, dir_part, "~")) {
        const home = if (ip.env_map.get("HOME")) |h| (if (h == .str) h.str else "") else "";
        list_dir = mem.print("{s}{s}", .{ home, dir_part[1..] });
    }
    const names = sys.listDir(mem.gpa, list_dir) catch return;
    for (names) |n| {
        if (!std.mem.startsWith(u8, n, base)) continue;
        if (n[0] == '.' and !std.mem.startsWith(u8, base, ".")) continue;
        const full = std.fs.path.join(mem.gpa, &.{ list_dir, n }) catch continue;
        const is_dir = sys.kindOf(mem.gpa, full) == .dir;
        if (dirs_only and !is_dir) continue;
        // The directory part is kept as typed (escaped), tilde included.
        const text = mem.print("{s}{s}", .{ escapeWordKeepTilde(dir_part, quote), escapeWord(n, quote) });
        const shown = if (is_dir) mem.print("{s}/", .{n}) else n;
        const append: []const u8 = if (is_dir) "/" else switch (quote) {
            '"' => "\" ",
            '\'' => "' ",
            else => " ",
        };
        c.add(.{ .text = text, .shown = shown, .append = append });
    }
}

fn escapeWordKeepTilde(s: []const u8, quote: u8) []const u8 {
    if (s.len > 0 and s[0] == '~') return mem.print("~{s}", .{escapeWord(s[1..], quote)});
    return escapeWord(s, quote);
}

/// Per-command completion: a user function `complete_<command>(words, word)`
/// returns the candidates (an array of strings). Returns false when no such
/// function exists or it returns null, so file completion takes over.
fn userCompletion(ip: *Interp, c: *Collector, text: []const u8, info: WordInfo, word: []const u8) bool {
    var words_it = std.mem.tokenizeAny(u8, text[info.cmd_start..info.start], " \t\n");
    const words = value.Value.newArray();
    var first: ?[]const u8 = null;
    while (words_it.next()) |w| {
        if (first == null) first = w;
        words.items.append(mem.gpa, .{ .str = w }) catch return false;
    }
    const cmd = first orelse return false;
    var name: std.ArrayList(u8) = .empty;
    name.appendSlice(mem.gpa, "complete_") catch return false;
    for (cmd) |ch| name.append(mem.gpa, if (std.ascii.isAlphanumeric(ch) or ch == '_') ch else '_') catch return false;
    // `complete_git`, then `complete_git_10_x`, `complete_git_50_y`, ... in name order
    // (a digit follows the underscore, so `complete_git_lfs` stays another command's).
    // The first that returns an array answers.
    var chained: std.ArrayList([]const u8) = .empty;
    for (ip.globals.entries()) |e| {
        if (e.slot.value != .func) continue;
        const n = e.name;
        if (n.len > name.items.len + 1 and std.mem.startsWith(u8, n, name.items) and n[name.items.len] == '_' and std.ascii.isDigit(n[name.items.len + 1])) chained.append(mem.gpa, n) catch return false;
    }
    std.mem.sort([]const u8, chained.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    chained.insert(mem.gpa, 0, name.items) catch return false;
    for (chained.items) |fname| {
        const slot = ip.globals.lookup(fname) orelse continue;
        if (slot.value != .func) continue;
        const r = ip.callFunc(slot.value.func, null, &.{ .{ .array = words }, .{ .str = word } }, .{}) catch continue;
        if (r != .array) continue;
        for (r.array.items.items) |item| {
            if (item != .str) continue;
            if (!std.mem.startsWith(u8, item.str, word)) continue;
            c.add(.{ .text = escapeWord(item.str, info.quote), .shown = item.str, .append = " " });
        }
        return true;
    }
    return false;
}

/// What dksh knows about this command's arguments. False when file names
/// should be offered.
fn argumentCompletion(ip: *Interp, c: *Collector, text: []const u8, info: WordInfo, word: []const u8) bool {
    var words: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeAny(u8, text[info.cmd_start..info.start], " \t\n");
    while (it.next()) |w| words.append(mem.gpa, w) catch return false;
    if (words.items.len == 0) return false;
    // A redirection names a file.
    const last = words.items[words.items.len - 1];
    if (std.mem.endsWith(u8, last, ">") or std.mem.endsWith(u8, last, "<")) return false;
    const answer = argcomplete.arguments(ip, words.items, word) orelse return false;
    for (answer.list) |a| c.add(.{ .text = escapeWord(a.text, info.quote), .shown = a.shown orelse a.text, .append = a.append });
    return c.items.items.len > 0 or !answer.files;
}

pub fn complete(ip: *Interp, text: []const u8, cursor: usize) ?editor.Completion {
    var info = findWord(text, cursor);
    var raw = text[info.start..cursor];
    if (raw.len > 0 and (raw[0] == '"' or raw[0] == '\'')) {
        info.quote = raw[0];
        raw = raw[1..];
        info.start += 1;
    }
    var c: Collector = .{};

    // $name and ${name
    if (std.mem.lastIndexOfScalar(u8, raw, '$')) |d| {
        var name_start = d + 1;
        var close: []const u8 = "";
        if (name_start < raw.len and raw[name_start] == '{') {
            name_start += 1;
            close = "}";
        }
        const frag = raw[name_start..];
        var ok = true;
        for (frag) |ch| {
            if (!(std.ascii.isAlphanumeric(ch) or ch == '_')) ok = false;
        }
        if (ok) {
            addVariables(ip, &c, frag, close);
            std.mem.sort(Item, c.items.items, {}, lessItem);
            return .{ .start = info.start + name_start, .end = cursor, .items = c.items.items };
        }
    }

    // `help NAME`: the names that have an entry, `path.join` as one word.
    if (!info.command_position) {
        var words = std.mem.tokenizeAny(u8, text[info.cmd_start..info.start], " \t\n");
        const own = if (ip.globals.lookup("help")) |v| v.value == .func else false;
        if (!own and std.mem.eql(u8, words.next() orelse "", "help")) {
            var slug_buf: [48]u8 = undefined;
            for (help.entries) |e| c.addName(raw, e.name, " ");
            c.addName(raw, "categories", " ");
            for (help.categories) |cat| c.addName(raw, mem.dupe(help.slug(&slug_buf, cat.name)), " ");
            std.mem.sort(Item, c.items.items, {}, lessItem);
            return .{ .start = info.start, .end = cursor, .items = c.items.items };
        }
    }

    // name.member
    if (std.mem.lastIndexOfScalar(u8, raw, '.')) |dot| {
        const frag = raw[dot + 1 ..];
        var ok = frag.len == 0 or true;
        for (frag) |ch| {
            if (!(std.ascii.isAlphanumeric(ch) or ch == '_')) ok = false;
        }
        var s = dot;
        while (s > 0 and (std.ascii.isAlphanumeric(raw[s - 1]) or raw[s - 1] == '_')) s -= 1;
        const obj = raw[s..dot];
        if (ok and obj.len > 0 and addMembers(ip, &c, obj, frag)) {
            std.mem.sort(Item, c.items.items, {}, lessItem);
            return .{ .start = info.start + dot + 1, .end = cursor, .items = c.items.items };
        }
    }

    const word = if (info.quote == 0) unescapeWord(raw) else raw;
    // After `|>` come stages and functions, or `command` for a program.
    if (info.command_position and std.mem.endsWith(u8, std.mem.trimEnd(u8, text[0..info.start], " \t\n"), "|>")) {
        for (structured.stage_names) |n| c.addName(word, n, "(");
        c.addName(word, "command", " ");
        for (builtins.nativeNames()) |n| {
            if (!structured.isStage(n.name)) c.addName(word, n.name, "(");
        }
        for (ip.globals.entries()) |e| {
            if (e.slot.value == .func) c.addName(word, e.name, "(");
        }
        std.mem.sort(Item, c.items.items, {}, lessItem);
        return .{ .start = info.start, .end = cursor, .items = c.items.items };
    }
    // `command NAME`: the second word is a command name too.
    if (!info.command_position) {
        const before = std.mem.trim(u8, text[info.cmd_start..info.start], " \t\n\"'");
        if (std.mem.eql(u8, before, "command")) info.command_position = true;
    }
    if (!info.command_position) {
        if (userCompletion(ip, &c, text, info, word) or argumentCompletion(ip, &c, text, info, word)) {
            std.mem.sort(Item, c.items.items, {}, lessItem);
            return .{ .start = info.start, .end = cursor, .items = c.items.items };
        }
    }
    if (info.command_position and std.mem.indexOfScalar(u8, word, '/') == null and !std.mem.startsWith(u8, word, "~")) {
        addCommands(ip, &c, word);
    } else {
        // `cd` and `rmdir` take a directory: a file is not offered.
        var head = std.mem.tokenizeAny(u8, text[info.cmd_start..@max(info.cmd_start, info.start)], " \t\n");
        const first = head.next() orelse "";
        const dirs_only = !info.command_position and (std.mem.eql(u8, first, "cd") or std.mem.eql(u8, first, "rmdir"));
        addFiles(ip, &c, word, info.quote, dirs_only);
    }
    std.mem.sort(Item, c.items.items, {}, lessItem);
    return .{ .start = info.start, .end = cursor, .items = c.items.items };
}
