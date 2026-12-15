// SPDX-License-Identifier: GPL-2.0-or-later
//! Completion for the language server (`dksh --lsp`).
//!
//! The question is always "what can the user type here?", so the first step
//! reads the text before the cursor and decides what kind of place it is: the
//! start of a statement, an expression, the word after `|>`, an argument of a
//! command, the name after a dot, and so on. Only then are names collected, and
//! they are ranked: the names in scope first, then keywords, built-in
//! functions, library groups, builtin commands and programs on PATH.
//!
//! Nothing in a document is run. The server reads the names in the directories
//! of PATH and of the document, and never opens a file.

const std = @import("std");
const mem = @import("mem.zig");
const libdirs = @import("libdirs.zig");
const sys = @import("sys.zig");
const help = @import("helpdata.zig");
const parser = @import("parser.zig");

pub const DeclKind = enum { function, method, class, enum_, member, variable, constant, module, parameter, test_ };

pub const Decl = struct {
    name: []const u8,
    kind: DeclKind,
    at_start: usize,
    whole_start: usize,
    whole_end: usize,
    scope_start: usize,
    scope_end: usize,
    parent: ?usize = null,
};

/// A `pub` name of an imported file, offered after `alias.`.
pub const Member = struct {
    name: []const u8,
    kind: DeclKind,
    detail: []const u8,
};

pub const Module = struct {
    alias: []const u8,
    members: []const Member,
};

pub const Input = struct {
    text: []const u8,
    /// The files the document imports, read for their `pub` names.
    modules: []const Module = &.{},
    decls: []const Decl,
    offset: usize,
    /// The client can insert snippets.
    snippets: bool,
    environ: []const [*:0]const u8,
    /// The directory of the document, for relative paths.
    dir: []const u8,
};

pub const Item = struct {
    label: []const u8,
    /// CompletionItemKind of the protocol.
    kind: u8,
    detail: []const u8 = "",
    description: []const u8 = "",
    sort: []const u8 = "",
    /// The text to insert when it is not the label.
    insert: []const u8 = "",
    snippet: bool = false,
    /// A help entry, whose text is sent when the client asks for it.
    entry: []const u8 = "",
    /// Replace from here to the cursor instead of the word at the cursor.
    range_start: ?usize = null,
    commit_dot: bool = false,
};

pub const Result = struct {
    items: []const Item,
    incomplete: bool,
};

/// The most items one answer carries; the client asks again as more is typed.
pub const max_items = 200;

// CompletionItemKind numbers.
const k_method = 2;
const k_function = 3;
const k_field = 5;
const k_variable = 6;
const k_class = 7;
const k_module = 9;
const k_property = 10;
const k_enum = 13;
const k_keyword = 14;
const k_file = 17;
const k_enum_member = 20;
const k_folder = 19;
const k_constant = 21;

// Groups, in the order they are shown.
const g_local = 0;
const g_file = 1;
const g_fits = 2;
const g_keyword = 3;
const g_function = 4;
const g_group = 5;
const g_command = 6;
const g_program = 7;

// ------------------------------------------------------------------ small helpers

fn isWord(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80;
}

fn isPathChar(c: u8) bool {
    return isWord(c) or c == '.' or c == '/' or c == '~' or c == '-' or c == '+';
}

fn lineStart(text: []const u8, at: usize) usize {
    var i = @min(at, text.len);
    while (i > 0 and text[i - 1] != '\n') i -= 1;
    return i;
}

fn startsWithIgnoreCase(h: []const u8, n: []const u8) bool {
    if (n.len > h.len) return false;
    for (n, 0..) |c, i| if (std.ascii.toLower(h[i]) != std.ascii.toLower(c)) return false;
    return true;
}

fn containsIgnoreCase(h: []const u8, n: []const u8) bool {
    if (n.len == 0) return true;
    if (n.len > h.len) return false;
    var i: usize = 0;
    while (i + n.len <= h.len) : (i += 1) if (startsWithIgnoreCase(h[i..], n)) return true;
    return false;
}

fn lower(s: []const u8) []const u8 {
    const out = mem.gpa.alloc(u8, s.len) catch @panic("out of memory");
    for (s, 0..) |c, i| out[i] = std.ascii.toLower(c);
    return out;
}

fn envValue(environ: []const [*:0]const u8, name: []const u8) ?[]const u8 {
    for (environ) |e| {
        const entry: []const u8 = std.mem.span(e);
        if (entry.len > name.len and entry[name.len] == '=' and std.mem.startsWith(u8, entry, name)) return entry[name.len + 1 ..];
    }
    return null;
}

fn firstWord(s: []const u8) []const u8 {
    const t = std.mem.trimStart(u8, s, " \t");
    var e: usize = 0;
    while (e < t.len and isWord(t[e])) e += 1;
    return t[0..e];
}

fn lastWord(s: []const u8) []const u8 {
    const t = std.mem.trimEnd(u8, s, " \t");
    var b = t.len;
    while (b > 0 and isWord(t[b - 1])) b -= 1;
    return t[b..];
}

fn isOneOf(w: []const u8, list: []const []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, w, x)) return true;
    return false;
}

// ------------------------------------------------------------------ where the cursor is

const FrameKind = enum { paren, bracket, block, class_body, enum_body, map, interp, cmdsub };

const Frame = struct {
    kind: FrameKind,
    pos: usize,
    /// The string that was suspended by `${` or `$(`; 0 when there was none.
    quote: u8 = 0,
    triple: bool = false,
};

const Scan = struct {
    frames: []const Frame,
    comment: bool,
    /// Inside a string (not inside a `${ }` in it): the quote, else 0.
    quote: u8,
    quote_at: usize,
};

/// What kind of brace opens at `pos`: a block, the body of a class or enum, or a map.
fn braceKind(text: []const u8, pos: usize) FrameKind {
    const ls = lineStart(text, pos);
    var q = pos;
    while (q > ls and (text[q - 1] == ' ' or text[q - 1] == '\t')) q -= 1;
    if (q == ls) return .block;
    const c = text[q - 1];
    if (c == ')' or c == '"' or c == '\'') return .block;
    if (c == '>' and q >= 2 and text[q - 2] == '=') return .block;
    var head = std.mem.trimStart(u8, text[ls..q], " \t");
    if (std.mem.startsWith(u8, head, "pub ")) head = std.mem.trimStart(u8, head[4..], " \t");
    const w = firstWord(head);
    if (std.mem.eql(u8, w, "class") or std.mem.eql(u8, w, "struct")) return .class_body;
    if (std.mem.eql(u8, w, "enum")) return .enum_body;
    const last = lastWord(text[ls..q]);
    if (isOneOf(last, &.{ "else", "try", "finally", "subshell", "defer", "do" })) return .block;
    return .map;
}

fn indentOf(text: []const u8, at: usize) usize {
    var i = lineStart(text, at);
    const from = i;
    while (i < text.len and (text[i] == ' ' or text[i] == '\t')) i += 1;
    return i - from;
}

const statement_words = [_][]const u8{ "var", "const", "fn", "if", "while", "for", "return", "class", "enum", "struct", "import", "pub", "test", "try", "throw", "defer" };

fn dropStaleBrackets(text: []const u8, newline: usize, frames: *std.ArrayList(Frame)) void {
    if (frames.items.len == 0) return;
    var j = newline + 1;
    while (j < text.len and (text[j] == ' ' or text[j] == '\t')) j += 1;
    const indent = j - (newline + 1);
    var e = j;
    while (e < text.len and isWord(text[e])) e += 1;
    if (!isOneOf(text[j..e], &statement_words)) return;
    while (frames.items.len > 0) {
        const top = frames.items[frames.items.len - 1];
        if (top.kind != .paren and top.kind != .bracket) break;
        if (indentOf(text, top.pos) < indent) break;
        _ = frames.pop();
    }
}

pub const Unclosed = struct { pos: usize, close: u8 };

/// What is still open at the end of `text`: the innermost bracket or string, and what would close it.
pub fn unclosed(text: []const u8) ?Unclosed {
    const s = scan(text, text.len);
    if (s.comment) return null;
    if (s.quote != 0) return .{ .pos = s.quote_at, .close = s.quote };
    if (s.frames.len == 0) return null;
    const top = s.frames[s.frames.len - 1];
    return .{ .pos = top.pos, .close = switch (top.kind) {
        .paren, .cmdsub => ')',
        .bracket => ']',
        else => '}',
    } };
}

fn scan(text: []const u8, at: usize) Scan {
    var frames: std.ArrayList(Frame) = .empty;
    var quote: u8 = 0;
    var quote_at: usize = 0;
    var triple = false;
    const end = @min(at, text.len);
    var i: usize = 0;
    while (i < end) {
        const c = text[i];
        if (quote != 0) {
            if (c == '\n' and !triple) {
                quote = 0;
            } else if (c == '\\' and quote == '"') {
                i += 2;
                continue;
            } else if (quote == '"' and c == '$' and i + 1 < end and (text[i + 1] == '{' or text[i + 1] == '(')) {
                if (frames.items.len < 200) frames.append(mem.gpa, .{ .kind = if (text[i + 1] == '{') .interp else .cmdsub, .pos = i, .quote = quote, .triple = triple }) catch @panic("out of memory");
                quote = 0;
                i += 2;
                continue;
            } else if (triple) {
                if (c == '"' and i + 2 < text.len and text[i + 1] == '"' and text[i + 2] == '"') {
                    quote = 0;
                    triple = false;
                    i += 3;
                    continue;
                }
            } else if (c == quote) {
                quote = 0;
            }
            i += 1;
            continue;
        }
        switch (c) {
            // Damaged text: a `(` or `[` left open ends where a later line, no more indented than the line that
            // opened it, begins like a statement. Without this one unclosed bracket would hide the
            // rest of the file from completion.
            '\n' => dropStaleBrackets(text, i, &frames),
            '#' => if (i == 0 or text[i - 1] == ' ' or text[i - 1] == '\t' or text[i - 1] == '\n' or text[i - 1] == ';') {
                var e = i;
                while (e < text.len and text[e] != '\n') e += 1;
                if (e >= end) return .{ .frames = frames.items, .comment = true, .quote = 0, .quote_at = 0 };
                i = e;
                continue;
            },
            '"', '\'' => {
                quote_at = i;
                if (c == '"' and i + 2 < text.len and text[i + 1] == '"' and text[i + 2] == '"') {
                    quote = '"';
                    triple = true;
                    i += 3;
                    continue;
                }
                quote = c;
                triple = false;
            },
            '(' => if (frames.items.len < 200) {
                const dollar = i > 0 and (text[i - 1] == '$' or text[i - 1] == '@');
                frames.append(mem.gpa, .{ .kind = if (dollar) .cmdsub else .paren, .pos = i }) catch @panic("out of memory");
            },
            '[' => if (frames.items.len < 200) frames.append(mem.gpa, .{ .kind = .bracket, .pos = i }) catch @panic("out of memory"),
            '{' => if (frames.items.len < 200) {
                const kind: FrameKind = if (i > 0 and text[i - 1] == '$') .interp else braceKind(text, i);
                frames.append(mem.gpa, .{ .kind = kind, .pos = i }) catch @panic("out of memory");
            },
            ')', ']', '}' => if (frames.items.len > 0) {
                const top = frames.items[frames.items.len - 1];
                const matches = switch (c) {
                    ')' => top.kind == .paren or top.kind == .cmdsub,
                    ']' => top.kind == .bracket,
                    else => top.kind == .block or top.kind == .class_body or top.kind == .enum_body or top.kind == .map or top.kind == .interp,
                };
                if (matches) {
                    _ = frames.pop();
                    if (top.quote != 0) {
                        quote = top.quote;
                        triple = top.triple;
                    }
                }
            },
            else => {},
        }
        i += 1;
    }
    return .{ .frames = frames.items, .comment = false, .quote = quote, .quote_at = quote_at };
}

const Where = enum {
    none,
    /// The start of a statement or a command.
    statement,
    /// Inside the body of a class.
    class_body,
    /// Where a value is written.
    expression,
    /// The word after `|>`.
    stage,
    /// The first word of a command after `|` or inside `$(`: a function, a builtin command or a program.
    command,
    /// An argument of a command.
    args,
    /// The name after a dot.
    member,
    /// The name after `$`.
    variable,
    /// Inside `import "..."`.
    import_path,
    /// A path with a `/` in it.
    files,
    /// The class after `extends`.
    extends,
    /// After `pub`.
    after_pub,
    /// After `else`.
    after_else,
};

const Context = struct {
    where: Where = .none,
    /// The word being typed starts here (for options and files, where the text to replace starts).
    start: usize = 0,
    /// The text typed so far, for filtering.
    prefix: []const u8 = "",
    owner: []const u8 = "",
    cmd: []const u8 = "",
    /// The text of an unfinished path or import.
    path: []const u8 = "",
};

const Cuts = struct { seg_start: usize, stage_at: ?usize };

/// Where the part of the line that is the current command or expression starts:
/// after the last `;`, `|`, `&&` or `||` outside quotes, and the end of the last `|>`.
fn cuts(text: []const u8, from: usize, to: usize) Cuts {
    var seg = from;
    var stage: ?usize = null;
    var quote: u8 = 0;
    var i = from;
    while (i < to) : (i += 1) {
        const c = text[i];
        if (quote != 0) {
            if (c == '\\' and quote == '"') i += 1 else if (c == quote) quote = 0;
            continue;
        }
        switch (c) {
            '"', '\'' => quote = c,
            ';' => seg = i + 1,
            '&' => if (i + 1 < to and text[i + 1] == '&') {
                seg = i + 2;
                i += 1;
            },
            '|' => {
                if (i + 1 < to and text[i + 1] == '>') {
                    stage = i + 2;
                    i += 1;
                } else if (i + 1 < to and text[i + 1] == '|') {
                    seg = i + 2;
                    i += 1;
                } else seg = i + 1;
            },
            else => {},
        }
    }
    return .{ .seg_start = seg, .stage_at = stage };
}

fn hasAssignment(seg: []const u8) bool {
    var quote: u8 = 0;
    var i: usize = 0;
    while (i < seg.len) : (i += 1) {
        const c = seg[i];
        if (quote != 0) {
            if (c == '\\' and quote == '"') i += 1 else if (c == quote) quote = 0;
            continue;
        }
        if (c == '"' or c == '\'') {
            quote = c;
            continue;
        }
        if (c != '=') continue;
        const prev: u8 = if (i > 0) seg[i - 1] else ' ';
        const next: u8 = if (i + 1 < seg.len) seg[i + 1] else ' ';
        if (next == '=' or next == '~' or next == '>') {
            i += 1;
            continue;
        }
        if (prev == '=' or prev == '!' or prev == '<' or prev == '>' or prev == '~') continue;
        return true;
    }
    return false;
}

fn isFnHead(head: []const u8) bool {
    var h = std.mem.trim(u8, head, " \t");
    if (std.mem.startsWith(u8, h, "pub ")) h = std.mem.trimStart(u8, h[4..], " \t");
    if (!std.mem.startsWith(u8, h, "fn")) return false;
    const rest = h[2..];
    if (rest.len == 0) return true;
    if (rest[0] != ' ' and rest[0] != '\t') return false;
    const name = std.mem.trim(u8, rest, " \t");
    for (name) |c| if (!isWord(c)) return false;
    return true;
}

fn prevLineEndsWith(text: []const u8, ls: usize, suffix: []const u8) bool {
    var e = ls;
    while (e > 0) {
        // the previous line, skipping blank ones
        var s = e - 1;
        const stop = s;
        while (s > 0 and text[s - 1] != '\n') s -= 1;
        const line = std.mem.trim(u8, text[s..stop], " \t\r");
        if (line.len > 0) return std.mem.endsWith(u8, line, suffix);
        if (s == 0) return false;
        e = s;
    }
    return false;
}

fn classify(in: Input) Context {
    const text = in.text;
    const at = @min(in.offset, text.len);
    var ctx: Context = .{};
    const s = scan(text, at);
    if (s.comment) return ctx;

    var start = at;
    while (start > 0 and isWord(text[start - 1])) start -= 1;
    ctx.start = start;
    ctx.prefix = text[start..at];
    const ls = lineStart(text, at);

    // `$name`, in a string or not.
    if (start > 0 and text[start - 1] == '$' and !(start > 1 and text[start - 2] == '\\')) {
        ctx.where = .variable;
        return ctx;
    }

    // import "...
    {
        const head = std.mem.trimStart(u8, text[ls..at], " \t");
        if (std.mem.startsWith(u8, head, "import") and head.len > 6 and (head[6] == ' ' or head[6] == '\t')) {
            const rest = std.mem.trimStart(u8, head[6..], " \t");
            if (rest.len > 0 and (rest[0] == '"' or rest[0] == '\'') and std.mem.indexOfScalar(u8, rest[1..], rest[0]) == null) {
                ctx.where = .import_path;
                ctx.path = rest[1..];
                return ctx;
            }
        }
    }

    var pstart = at;
    while (pstart > 0 and isPathChar(text[pstart - 1])) pstart -= 1;
    const pathword = text[pstart..at];

    if (s.quote != 0) {
        if (std.mem.indexOfScalar(u8, pathword, '/') != null or (pathword.len > 0 and pathword[0] == '~')) {
            ctx.where = .files;
            ctx.path = pathword;
        }
        return ctx;
    }

    // `owner.name`
    if (start > 0 and text[start - 1] == '.' and !(start > 1 and text[start - 2] == '.')) {
        var o = start - 1;
        while (o > 0 and isWord(text[o - 1])) o -= 1;
        const owner = text[o .. start - 1];
        if (owner.len > 0 and std.ascii.isDigit(owner[0])) return ctx;
        // `./x` and `../x` are paths, not members.
        if (owner.len == 0 and (o == 0 or text[o - 1] == ' ' or text[o - 1] == '\t' or text[o - 1] == '.') and std.mem.indexOfScalar(u8, pathword, '/') != null) {
            ctx.where = .files;
            ctx.path = pathword;
            return ctx;
        }
        ctx.where = .member;
        ctx.owner = owner;
        return ctx;
    }

    const top: ?Frame = if (s.frames.len > 0) s.frames[s.frames.len - 1] else null;

    if (top) |t| switch (t.kind) {
        .paren => {
            const ols = lineStart(text, t.pos);
            if (isFnHead(text[ols..t.pos])) return ctx;
            const before = lastWord(text[ols..t.pos]);
            if (std.mem.eql(u8, before, "catch")) return ctx;
            if (std.mem.eql(u8, before, "for")) {
                var seg2 = text[t.pos + 1 .. start];
                if (std.mem.lastIndexOfScalar(u8, seg2, ';')) |semi| seg2 = seg2[semi + 1 ..];
                seg2 = std.mem.trim(u8, seg2, " \t\r\n");
                if (seg2.len == 0 or std.mem.eql(u8, seg2, "var") or std.mem.eql(u8, seg2, "const")) return ctx;
            }
            ctx.where = .expression;
            return ctx;
        },
        .bracket, .interp => {
            ctx.where = .expression;
            return ctx;
        },
        .map => {
            var b = start;
            while (b > 0 and (text[b - 1] == ' ' or text[b - 1] == '\t' or text[b - 1] == '\n' or text[b - 1] == '\r')) b -= 1;
            if (b > 0 and text[b - 1] == ':') ctx.where = .expression;
            return ctx;
        },
        .enum_body => return ctx,
        else => {},
    };

    // A statement level: where in the line are we?
    var from = ls;
    if (top) |t| {
        // A command substitution is pushed at its `(`, an interpolation at its `$`.
        const after = t.pos + (if (t.kind == .cmdsub and text[t.pos] == '$') @as(usize, 2) else 1);
        if (after > from and after <= at) from = after;
    }
    const cut = cuts(text, @min(from, start), start);
    const seg = std.mem.trim(u8, text[@min(cut.seg_start, start)..start], " \t\r");

    if (cut.stage_at) |sa| {
        if (sa >= cut.seg_start) {
            const after = std.mem.trim(u8, text[sa..start], " \t\r");
            ctx.where = if (after.len == 0) .stage else .expression;
            return ctx;
        }
    }
    if (seg.len == 0 and prevLineEndsWith(text, ls, "|>") and cut.seg_start == ls) {
        ctx.where = .stage;
        return ctx;
    }

    const in_class = top != null and top.?.kind == .class_body;
    if (seg.len == 0 and top != null and top.?.kind == .cmdsub) {
        ctx.where = .command;
        return ctx;
    }
    if (seg.len == 0) {
        // After a plain `|` (not `|>`) a command comes, not a statement.
        const before = std.mem.trimEnd(u8, text[@min(from, start)..start], " \t\r");
        if (before.len > 0 and before[before.len - 1] == '|' and !std.mem.endsWith(u8, before, "||")) {
            ctx.where = .command;
            return ctx;
        }
        ctx.where = if (in_class) .class_body else .statement;
        return ctx;
    }

    const head = firstWord(seg);
    const last = lastWord(seg);
    if (isOneOf(last, &.{ "var", "const", "fn", "class", "enum", "test", "as", "import" }) and std.mem.eql(u8, last, seg[seg.len - last.len ..])) return ctx;
    if (std.mem.eql(u8, last, "extends")) {
        ctx.where = .extends;
        return ctx;
    }
    if (std.mem.eql(u8, seg, "pub")) {
        ctx.where = .after_pub;
        return ctx;
    }
    if (std.mem.eql(u8, seg, "else")) {
        ctx.where = .after_else;
        return ctx;
    }
    if (isOneOf(head, &.{ "var", "const", "return", "yield", "if", "while", "for", "switch", "defer", "else", "try", "assert", "throw" }) or hasAssignment(seg)) {
        ctx.where = .expression;
        return ctx;
    }

    // An argument of a command; a `/` in it makes it a path.
    ctx.cmd = head;
    if (std.mem.indexOfScalar(u8, pathword, '/') != null) {
        ctx.where = .files;
        ctx.path = pathword;
        return ctx;
    }
    ctx.where = .args;
    return ctx;
}

// ------------------------------------------------------------------ collecting

const Builder = struct {
    in: Input,
    prefix: []const u8,
    items: std.ArrayList(Item) = .empty,
    seen: std.StringHashMapUnmanaged(void) = .empty,

    fn wants(b: *Builder, label: []const u8) bool {
        if (label.len == 0) return false;
        if (b.prefix.len > 0 and !containsIgnoreCase(label, b.prefix)) return false;
        return !b.seen.contains(label);
    }

    fn push(b: *Builder, item: Item, group: u8, rank: usize) void {
        if (!b.wants(item.label)) return;
        b.seen.put(mem.gpa, item.label, {}) catch @panic("out of memory");
        var it = item;
        const flag: u8 = if (b.prefix.len == 0 or startsWithIgnoreCase(item.label, b.prefix)) '0' else '1';
        it.sort = mem.print("{c}{d}{d:0>4}{s}", .{ flag, group, @min(rank, 9999), lower(item.label) });
        b.items.append(mem.gpa, it) catch @panic("out of memory");
    }
};

fn lessItem(_: void, a: Item, b: Item) bool {
    return std.mem.lessThan(u8, a.sort, b.sort);
}

fn declKindName(k: DeclKind) []const u8 {
    return switch (k) {
        .function => "function",
        .method => "method",
        .class => "class",
        .enum_ => "enum",
        .member => "member",
        .variable => "variable",
        .constant => "constant",
        .module => "import",
        .parameter => "parameter",
        .test_ => "test",
    };
}

fn itemKind(k: DeclKind) u8 {
    return switch (k) {
        .function => k_function,
        .method => k_method,
        .class => k_class,
        .enum_ => k_enum,
        .member => k_enum_member,
        .variable, .parameter => k_variable,
        .constant => k_constant,
        .module => k_module,
        .test_ => k_function,
    };
}

fn firstLineOf(text: []const u8, at: usize) []const u8 {
    const s = lineStart(text, at);
    var e = s;
    while (e < text.len and text[e] != '\n' and e - s < 160) e += 1;
    return std.mem.trim(u8, text[s..e], " \t\r{");
}

/// The snippet that calls `lookup` (a name in a usage line), with a placeholder for each
/// required argument. `insert_name` is what the call is named where it is inserted.
fn callSnippet(insert_name: []const u8, usage: []const u8, lookup: []const u8) []const u8 {
    const key = mem.print("{s}(", .{lookup});
    var from: usize = 0;
    const open = blk: {
        while (std.mem.indexOfPos(u8, usage, from, key)) |i| {
            if (i == 0 or !(isWord(usage[i - 1]) or usage[i - 1] == '.')) break :blk i + key.len;
            from = i + 1;
        }
        return mem.print("{s}($0)", .{insert_name});
    };
    var depth: usize = 1;
    var close = open;
    while (close < usage.len and depth > 0) : (close += 1) {
        if (usage[close] == '(') depth += 1;
        if (usage[close] == ')') depth -= 1;
    }
    if (depth != 0) return mem.print("{s}($0)", .{insert_name});
    const inner = std.mem.trim(u8, usage[open .. close - 1], " \t");
    if (inner.len == 0) return mem.print("{s}()$0", .{insert_name});
    var out: std.ArrayList(u8) = .empty;
    out.print(mem.gpa, "{s}(", .{insert_name}) catch @panic("out of memory");
    var n: usize = 0;
    var d: usize = 0;
    var p_start: usize = 0;
    var k: usize = 0;
    var stop = false;
    while (k <= inner.len and !stop) : (k += 1) {
        const at_end = k == inner.len;
        if (!at_end) {
            if (inner[k] == '(' or inner[k] == '[' or inner[k] == '{') d += 1;
            if ((inner[k] == ')' or inner[k] == ']' or inner[k] == '}') and d > 0) d -= 1;
        }
        if (at_end or (inner[k] == ',' and d == 0)) {
            const param = std.mem.trim(u8, inner[p_start..k], " \t");
            p_start = k + 1;
            if (param.len == 0) continue;
            if (std.mem.indexOf(u8, param, "...") != null or std.mem.indexOfScalar(u8, param, '=') != null or param[0] == '[') {
                stop = true;
                break;
            }
            var clean = true;
            for (param) |c| if (!(isWord(c) or c == ' ' or c == '.')) {
                clean = false;
            };
            n += 1;
            if (n > 1) out.appendSlice(mem.gpa, ", ") catch @panic("out of memory");
            out.print(mem.gpa, "${{{d}:{s}}}", .{ n, if (clean) param else "arg" }) catch @panic("out of memory");
        }
    }
    out.appendSlice(mem.gpa, ")$0") catch @panic("out of memory");
    return out.items;
}

/// `(a, b)` of a usage line, for the small text after the name in the menu.
fn signatureOf(usage: []const u8, lookup: []const u8) []const u8 {
    const key = mem.print("{s}(", .{lookup});
    const i = std.mem.indexOf(u8, usage, key) orelse return "";
    var depth: usize = 0;
    var e = i + lookup.len;
    while (e < usage.len) : (e += 1) {
        if (usage[e] == '(') depth += 1;
        if (usage[e] == ')') {
            depth -= 1;
            if (depth == 0) return usage[i + lookup.len .. e + 1];
        }
    }
    return "";
}

/// The parameters of a user function from its declaration line: `fn name(a, b = 1)`.
fn userCall(text: []const u8, d: Decl) []const u8 {
    const line = firstLineOf(text, d.at_start);
    const open = std.mem.indexOfScalar(u8, line, '(') orelse return mem.print("{s}($0)", .{d.name});
    const close = std.mem.lastIndexOfScalar(u8, line, ')') orelse return mem.print("{s}($0)", .{d.name});
    if (close < open) return mem.print("{s}($0)", .{d.name});
    return callSnippet(d.name, mem.print("{s}{s}", .{ d.name, line[open .. close + 1] }), d.name);
}

const keyword_snippets = [_]struct { word: []const u8, body: []const u8 }{
    .{ .word = "var", .body = "var ${1:name} = $0" },
    .{ .word = "const", .body = "const ${1:name} = $0" },
    .{ .word = "fn", .body = "fn ${1:name}(${2:args}) {\n\t$0\n}" },
    .{ .word = "class", .body = "class ${1:Name} {\n\t$0\n}" },
    .{ .word = "struct", .body = "struct ${1:Name} {\n\t${2:field}: ${3:int} = ${4:0}\n\t$0\n}" },
    .{ .word = "enum", .body = "enum ${1:Name} { ${2:first}, ${3:second} }" },
    .{ .word = "import", .body = "import \"${1:path}\" as ${2:name}" },
    .{ .word = "if", .body = "if (${1:condition}) {\n\t$0\n}" },
    .{ .word = "while", .body = "while (${1:condition}) {\n\t$0\n}" },
    .{ .word = "for", .body = "for (${1:item} in ${2:items}) {\n\t$0\n}" },
    .{ .word = "switch", .body = "switch (${1:value}) {\n\t$0\n}" },
    .{ .word = "try", .body = "try {\n\t${1}\n} catch (${2:e}) {\n\t$0\n}" },
    .{ .word = "return", .body = "return $0" },
    .{ .word = "yield", .body = "yield $0" },
    .{ .word = "defer", .body = "defer $0" },
    .{ .word = "test", .body = "test \"${1:name}\" {\n\t$0\n}" },
    .{ .word = "subshell", .body = "subshell {\n\t$0\n}" },
};

fn snippetFor(word: []const u8) ?[]const u8 {
    for (keyword_snippets) |k| if (std.mem.eql(u8, k.word, word)) return k.body;
    return null;
}

fn addKeyword(b: *Builder, word: []const u8, rank: usize) void {
    var item: Item = .{ .label = word, .kind = k_keyword, .description = "keyword" };
    if (b.in.snippets) if (snippetFor(word)) |body| {
        item.insert = body;
        item.snippet = true;
    };
    b.push(item, g_keyword, rank);
}

fn addHelpEntry(b: *Builder, e: help.Entry, group: u8, kind: u8, member_of: []const u8) void {
    var label = e.name;
    if (member_of.len > 0) label = e.name[member_of.len + 1 ..];
    var item: Item = .{ .label = label, .kind = kind, .detail = e.usage, .description = e.category, .entry = e.name };
    if (kind == k_function or kind == k_method) {
        item.description = e.category;
        if (b.in.snippets) {
            item.insert = callSnippet(label, e.usage, e.name);
            item.snippet = true;
        }
    }
    b.push(item, group, 0);
}

/// The names that are in scope at the cursor, nearest scope first.
fn addNames(b: *Builder, functions_only: bool, include_members: bool) void {
    _ = include_members;
    const text = b.in.text;
    const at = b.in.offset;
    for (b.in.decls) |x| {
        if (x.parent != null or x.kind == .test_ or x.kind == .member) continue;
        if (at < x.scope_start or at > x.scope_end) continue;
        if (functions_only and x.kind != .function) continue;
        const local = x.scope_end != std.math.maxInt(u32);
        const size = @min(x.scope_end, text.len) -| x.scope_start;
        // the nearest scope first, and in it the declarations nearest above the cursor
        const above = if (x.at_start <= at) at - x.at_start else 5000;
        const rank = if (local) @min(size, 4000) + @min(above, 1000) / 4 else @min(above, 4000);
        var item: Item = .{ .label = x.name, .kind = itemKind(x.kind), .detail = firstLineOf(text, x.at_start), .description = declKindName(x.kind) };
        if (x.kind == .function) {
            if (b.in.snippets) {
                item.insert = userCall(text, x);
                item.snippet = true;
            }
        } else if (x.kind == .class) {
            item.commit_dot = true;
        } else if (x.kind == .variable or x.kind == .constant or x.kind == .parameter) {
            item.commit_dot = true;
        }
        b.push(item, if (local) g_local else g_file, rank);
    }
}

fn insideClass(in: Input) ?usize {
    var best: ?usize = null;
    for (in.decls, 0..) |x, i| {
        if (x.kind != .class) continue;
        if (in.offset < x.whole_start or in.offset > x.whole_end) continue;
        if (best == null or x.whole_end - x.whole_start < in.decls[best.?].whole_end - in.decls[best.?].whole_start) best = i;
    }
    return best;
}

fn addBuiltinFunctions(b: *Builder) void {
    for (help.entries) |e| {
        if (std.mem.indexOfScalar(u8, e.name, '.') != null) continue;
        if (e.kind == .function or e.kind == .form) addHelpEntry(b, e, g_function, k_function, "");
    }
}

fn addGroups(b: *Builder) void {
    for (help.entries) |e| {
        if (e.kind != .group) continue;
        var item: Item = .{ .label = e.name, .kind = k_module, .detail = e.usage, .description = "library", .entry = e.name, .commit_dot = true };
        item.detail = e.summary;
        b.push(item, g_group, 0);
    }
}

fn addCommands(b: *Builder) void {
    for (help.entries) |e| {
        if (e.kind != .command) continue;
        b.push(.{ .label = e.name, .kind = k_function, .detail = e.usage, .description = "builtin command", .entry = e.name }, g_command, 0);
    }
}

// Programs on PATH: the names are read once; whether each is executable is asked only for the few that match.
const ProgramName = struct { name: []const u8, dir: []const u8 };
var programs: ?[]const ProgramName = null;
var programs_path: []const u8 = "";

fn loadPrograms(path: []const u8) []const ProgramName {
    if (programs) |p| if (std.mem.eql(u8, programs_path, path)) return p;
    var list: std.ArrayList(ProgramName) = .empty;
    var dirs = std.mem.splitScalar(u8, path, ':');
    while (dirs.next()) |dir| {
        if (dir.len == 0) continue;
        const names = sys.listDir(mem.gpa, dir) catch continue;
        for (names) |n| {
            if (list.items.len >= 40000) break;
            list.append(mem.gpa, .{ .name = n, .dir = dir }) catch @panic("out of memory");
        }
    }
    programs = list.items;
    programs_path = mem.dupe(path);
    return list.items;
}

fn addPrograms(b: *Builder) void {
    if (b.prefix.len == 0) return;
    const all = loadPrograms(envValue(b.in.environ, "PATH") orelse "/usr/bin:/bin");
    var n: usize = 0;
    for (all) |p| {
        if (n >= 400) return;
        if (p.name[0] == '.' or !containsIgnoreCase(p.name, b.prefix) or b.seen.contains(p.name)) continue;
        const full = std.fs.path.join(mem.gpa, &.{ p.dir, p.name }) catch continue;
        if (!sys.isExecutable(mem.gpa, full)) continue;
        n += 1;
        b.push(.{ .label = p.name, .kind = k_function, .detail = p.dir, .description = "program" }, g_program, 0);
    }
}

fn addEnvNames(b: *Builder, group: u8) void {
    for (b.in.environ) |e| {
        const entry: []const u8 = std.mem.span(e);
        const eq = std.mem.indexOfScalar(u8, entry, '=') orelse continue;
        if (eq == 0) continue;
        b.push(.{ .label = entry[0..eq], .kind = k_variable, .description = "environment variable" }, group, 0);
    }
}

fn addLiterals(b: *Builder) void {
    for ([_][]const u8{ "true", "false", "null" }) |w| b.push(.{ .label = w, .kind = k_constant, .description = "value" }, g_fits, 0);
    if (insideClass(b.in) != null) b.push(.{ .label = "self", .kind = k_variable, .description = "this object" }, g_fits, 1);
    b.push(.{ .label = "args", .kind = k_variable, .detail = "the script's arguments", .description = "variable" }, g_fits, 2);
    b.push(.{ .label = "env", .kind = k_variable, .detail = "the environment", .description = "variable", .commit_dot = true }, g_fits, 3);
}

// ------------------------------------------------------------------ files

fn resolveDir(in: Input, dir_part: []const u8) []const u8 {
    if (dir_part.len > 0 and dir_part[0] == '~') return mem.print("{s}{s}", .{ envValue(in.environ, "HOME") orelse "", dir_part[1..] });
    if (dir_part.len > 0 and dir_part[0] == '/') return dir_part;
    if (in.dir.len == 0) return if (dir_part.len == 0) "." else dir_part;
    return mem.print("{s}/{s}", .{ in.dir, dir_part });
}

const FileMode = enum { any, dirs, dksh };

fn addFiles(b: *Builder, word: []const u8, mode: FileMode) void {
    const slash = std.mem.lastIndexOfScalar(u8, word, '/');
    const dir_part = if (slash) |s| word[0 .. s + 1] else "";
    const base = if (slash) |s| word[s + 1 ..] else word;
    const names = sys.listDir(mem.gpa, resolveDir(b.in, dir_part)) catch return;
    const range = b.in.offset - base.len;
    var n: usize = 0;
    for (names) |name| {
        if (!startsWithIgnoreCase(name, base)) continue;
        if (name[0] == '.' and !std.mem.startsWith(u8, base, ".")) continue;
        if (n >= 300) break;
        const full = std.fs.path.join(mem.gpa, &.{ resolveDir(b.in, dir_part), name }) catch continue;
        const is_dir = sys.kindOf(mem.gpa, full) == .dir;
        if (mode == .dirs and !is_dir) continue;
        var label = name;
        if (mode == .dksh and !is_dir) {
            if (!std.mem.endsWith(u8, name, ".dksh")) continue;
            label = name[0 .. name.len - 5];
        }
        n += 1;
        const shown = if (is_dir) mem.print("{s}/", .{label}) else label;
        // The label is what the client matches; the text is the part after the last `/`.
        var item: Item = .{ .label = shown, .kind = if (is_dir) k_folder else k_file, .range_start = range };
        item.insert = shown;
        b.seen.put(mem.gpa, shown, {}) catch @panic("out of memory");
        item.sort = mem.print("{c}{d}{d:0>4}{s}", .{ '0', if (is_dir) @as(u8, 0) else @as(u8, 1), @min(n, 9999), lower(shown) });
        b.items.append(mem.gpa, item) catch @panic("out of memory");
    }
}

fn addLibraries(b: *Builder, base: []const u8) void {
    const home = envValue(b.in.environ, "HOME") orelse "";
    const dirs = libdirs.list(envValue(b.in.environ, "XDG_DATA_HOME") orelse "", home, envValue(b.in.environ, "XDG_DATA_DIRS") orelse "");
    const range = b.in.offset - base.len;
    for (dirs) |dir| {
        const names = sys.listDir(mem.gpa, dir) catch continue;
        for (names) |name| {
            if (!startsWithIgnoreCase(name, base) or name[0] == '.') continue;
            const label = if (std.mem.endsWith(u8, name, ".dksh")) name[0 .. name.len - 5] else name;
            if (b.seen.contains(label)) continue;
            b.seen.put(mem.gpa, label, {}) catch @panic("out of memory");
            b.items.append(mem.gpa, .{ .label = label, .kind = k_module, .description = "library", .range_start = range, .sort = mem.print("01{s}", .{lower(label)}) }) catch @panic("out of memory");
        }
    }
}

// ------------------------------------------------------------------ members

fn findDeclNamed(in: Input, name: []const u8, kinds_class: bool) ?usize {
    var best: ?usize = null;
    for (in.decls, 0..) |x, i| {
        if (x.parent != null or !std.mem.eql(u8, x.name, name)) continue;
        if (kinds_class and x.kind != .class and x.kind != .enum_) continue;
        if (!kinds_class and (x.kind == .member or x.kind == .test_)) continue;
        if (in.offset < x.scope_start or in.offset > x.scope_end) continue;
        if (best == null or x.scope_end - x.scope_start < in.decls[best.?].scope_end - in.decls[best.?].scope_start) best = i;
    }
    return best;
}

fn classOfName(in: Input, name: []const u8) ?usize {
    for (in.decls, 0..) |x, i| if (x.parent == null and x.kind == .class and std.mem.eql(u8, x.name, name)) return i;
    return null;
}

/// The name after `extends` on the first line of a class.
fn parentClass(in: Input, class_index: usize) ?usize {
    const x = in.decls[class_index];
    const line = firstLineOf(in.text, x.at_start);
    const i = std.mem.indexOf(u8, line, "extends") orelse return null;
    const w = firstWord(line[i + 7 ..]);
    return classOfName(in, w);
}

fn addClassMembers(b: *Builder, class_index: usize, group: u8) void {
    var ci: ?usize = class_index;
    var depth: usize = 0;
    while (ci) |c| : (depth += 1) {
        if (depth > 8) break;
        for (b.in.decls) |x| {
            if (x.parent == null or x.parent.? != c) continue;
            var item: Item = .{ .label = x.name, .kind = if (x.kind == .method) k_method else k_field, .detail = firstLineOf(b.in.text, x.at_start), .description = if (x.kind == .method) "method" else "field" };
            if (x.kind == .method and b.in.snippets) {
                item.insert = userCall(b.in.text, x);
                item.snippet = true;
            }
            b.push(item, group, depth);
        }
        ci = parentClass(b.in, c);
    }
}

/// The text after `=` of a variable's declaration, or "".
fn initializer(in: Input, x: Decl) []const u8 {
    if (x.kind != .variable and x.kind != .constant) return "";
    var i = x.at_start + x.name.len;
    const end = @min(x.whole_end, in.text.len);
    while (i < end and (in.text[i] == ' ' or in.text[i] == '\t')) i += 1;
    if (i >= end or in.text[i] != '=' or (i + 1 < end and in.text[i + 1] == '=')) return "";
    return std.mem.trimStart(u8, in.text[i + 1 .. end], " \t\r\n");
}

/// The keys of a map literal that starts at `text[0]` (a `{`).
fn mapKeys(text: []const u8, out: *std.ArrayList([]const u8)) void {
    if (text.len == 0 or text[0] != '{') return;
    var depth: usize = 0;
    var i: usize = 0;
    var expect = false;
    while (i < text.len and out.items.len < 64) {
        const c = text[i];
        if (c == '"' or c == '\'') {
            const q = c;
            var j = i + 1;
            while (j < text.len and text[j] != q and text[j] != '\n') : (j += 1) if (text[j] == '\\') {
                j += 1;
            };
            if (depth == 1 and expect) {
                var k = j + 1;
                while (k < text.len and (text[k] == ' ' or text[k] == '\t')) k += 1;
                if (k < text.len and text[k] == ':') out.append(mem.gpa, text[i + 1 .. @min(j, text.len)]) catch @panic("out of memory");
                expect = false;
            }
            i = j + 1;
            continue;
        }
        if (c == '#' and (i == 0 or text[i - 1] == ' ' or text[i - 1] == '\t' or text[i - 1] == '\n')) {
            while (i < text.len and text[i] != '\n') i += 1;
            continue;
        }
        if (c == '{' or c == '[' or c == '(') {
            depth += 1;
            if (depth == 1) expect = true;
            i += 1;
            continue;
        }
        if (c == '}' or c == ']' or c == ')') {
            if (depth == 0) return;
            depth -= 1;
            if (depth == 0) return;
            i += 1;
            continue;
        }
        if (c == ',' and depth == 1) {
            expect = true;
            i += 1;
            continue;
        }
        if (depth == 1 and expect and (std.ascii.isAlphabetic(c) or c == '_')) {
            var j = i;
            while (j < text.len and isWord(text[j])) j += 1;
            var k = j;
            while (k < text.len and (text[k] == ' ' or text[k] == '\t')) k += 1;
            if (k < text.len and text[k] == ':') out.append(mem.gpa, text[i..j]) catch @panic("out of memory");
            expect = false;
            i = j;
            continue;
        }
        i += 1;
    }
}

/// Words written as `owner.word` anywhere in the document.
fn seenMembers(in: Input, owner: []const u8, out: *std.ArrayList([]const u8)) void {
    if (owner.len == 0) return;
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, in.text, from, owner)) |i| {
        from = i + owner.len;
        if (i > 0 and (isWord(in.text[i - 1]) or in.text[i - 1] == '.')) continue;
        if (from >= in.text.len or in.text[from] != '.') continue;
        var e = from + 1;
        while (e < in.text.len and isWord(in.text[e])) e += 1;
        if (e == from + 1 or e == in.offset) continue;
        const w = in.text[from + 1 .. e];
        var dup = false;
        for (out.items) |o| if (std.mem.eql(u8, o, w)) {
            dup = true;
        };
        if (!dup and out.items.len < 60) out.append(mem.gpa, w) catch @panic("out of memory");
    }
}

fn addMembers(b: *Builder, owner: []const u8) void {
    const in = b.in;
    // library groups
    for (help.entries) |e| {
        if (e.name.len > owner.len + 1 and std.mem.startsWith(u8, e.name, owner) and e.name[owner.len] == '.') {
            var isg = false;
            for (help.entries) |g| if (g.kind == .group and std.mem.eql(u8, g.name, owner)) {
                isg = true;
            };
            if (isg) {
                const label = e.name[owner.len + 1 ..];
                var item: Item = .{ .label = label, .kind = k_function, .detail = e.usage, .description = e.category, .entry = e.name };
                const sig = signatureOf(e.usage, e.name);
                if (sig.len > 0 and e.kind == .function) item.detail = e.usage;
                if (b.in.snippets and e.kind == .function) {
                    item.insert = callSnippet(label, e.usage, e.name);
                    item.snippet = true;
                }
                b.push(item, g_fits, 0);
            }
        }
    }
    if (b.items.items.len > 0) return;

    if (std.mem.eql(u8, owner, "env")) {
        addEnvNames(b, g_fits);
        return;
    }
    if (std.mem.eql(u8, owner, "self")) {
        if (insideClass(in)) |c| addClassMembers(b, c, g_fits);
        return;
    }

    for (in.modules) |m| if (std.mem.eql(u8, m.alias, owner)) {
        for (m.members) |x| {
            var item: Item = .{ .label = x.name, .kind = itemKind(x.kind), .detail = x.detail, .description = declKindName(x.kind) };
            if (x.kind == .class) item.commit_dot = true;
            b.push(item, g_fits, 0);
        }
        return;
    };

    var keys: std.ArrayList([]const u8) = .empty;
    if (findDeclNamed(in, owner, true)) |ci| {
        if (in.decls[ci].kind == .class) {
            addClassMembers(b, ci, g_fits);
        } else for (in.decls) |x| {
            if (x.parent != null and x.parent.? == ci) b.push(.{ .label = x.name, .kind = k_enum_member, .description = in.decls[ci].name }, g_fits, 0);
        }
        return;
    }
    var from_init: []const u8 = "";
    if (findDeclNamed(in, owner, false)) |vi| {
        const x = in.decls[vi];
        from_init = initializer(in, x);
        if (from_init.len > 0 and from_init[0] == '{') {
            mapKeys(from_init, &keys);
        } else if (std.mem.startsWith(u8, from_init, "cli.parse(")) {
            var arg = std.mem.trimStart(u8, from_init["cli.parse(".len..], " \t\r\n");
            if (arg.len > 0 and arg[0] != '{') {
                // an options map named in the call
                const w = firstWord(arg);
                if (findDeclNamed(in, w, false)) |oi| arg = initializer(in, in.decls[oi]);
            }
            mapKeys(arg, &keys);
            for ([_][]const u8{ "args", "debug", "help" }) |w| keys.append(mem.gpa, w) catch @panic("out of memory");
        } else {
            const w = firstWord(from_init);
            if (w.len > 0 and from_init.len > w.len and from_init[w.len] == '(') {
                if (classOfName(in, w)) |ci| {
                    addClassMembers(b, ci, g_fits);
                    return;
                }
            }
        }
        if (x.kind == .variable and x.whole_start < in.text.len and std.mem.startsWith(u8, std.mem.trimStart(u8, in.text[x.whole_start..@min(x.whole_end, in.text.len)], " \t"), "catch")) {
            keys.append(mem.gpa, "message") catch @panic("out of memory");
        }
    }
    for (keys.items) |k| b.push(.{ .label = k, .kind = k_field, .description = "field" }, g_fits, 0);

    var seen_words: std.ArrayList([]const u8) = .empty;
    seenMembers(in, owner, &seen_words);
    for (seen_words.items) |w| b.push(.{ .label = w, .kind = k_field, .description = "used in this file" }, g_file, 0);

    if (std.mem.indexOf(u8, from_init, "time.") != null) {
        for ([_][]const u8{ "year", "month", "day", "hour", "minute", "second", "nanosecond", "offset", "weekday", "unix" }) |f| b.push(.{ .label = f, .kind = k_field, .description = "field of a date" }, g_fits, 0);
    }
    if (std.mem.indexOf(u8, from_init, "regex(") != null) {
        for ([_][]const u8{ "test", "match", "matchAll", "replace", "split" }) |m| b.push(.{ .label = m, .kind = k_method, .description = "method of a regex" }, g_fits, 0);
    }
    if (b.items.items.len == 0 and findDeclNamed(in, owner, false) == null) {
        // Nothing is known about it: dates and regexes are the values that have members.
        for ([_][]const u8{ "year", "month", "day", "hour", "minute", "second", "nanosecond", "offset", "weekday", "unix" }) |f| b.push(.{ .label = f, .kind = k_field, .description = "field of a date" }, g_keyword, 0);
        for ([_][]const u8{ "test", "match", "matchAll", "replace", "split" }) |m| b.push(.{ .label = m, .kind = k_method, .description = "method of a regex" }, g_keyword, 1);
    }
}

// ------------------------------------------------------------------ options of commands

/// The options a builtin command takes, read from its help entry.
/// The flags a function of the document declares: `--dry-run`, `-v`.
fn addFunctionFlags(b: *Builder, cmd: []const u8, range: usize) bool {
    for (b.in.decls) |x| {
        if (x.kind != .function or x.parent != null or !std.mem.eql(u8, x.name, cmd)) continue;
        const text = b.in.text;
        var i = x.at_start;
        while (i < text.len and text[i] != '(') i += 1;
        var depth: usize = 0;
        while (i < text.len) : (i += 1) {
            const c = text[i];
            if (c == '(') depth += 1;
            if (c == ')') {
                depth -= 1;
                if (depth == 0) break;
            }
            if (c != '-' or depth != 1) continue;
            // only at the start of a parameter
            var k = i;
            while (k > 0 and (text[k - 1] == ' ' or text[k - 1] == '\t')) k -= 1;
            if (k == 0 or (text[k - 1] != '(' and text[k - 1] != ',' and text[k - 1] != '\n')) continue;
            var j = i + 1;
            if (j < text.len and text[j] == '-') j += 1;
            const s = j;
            while (j < text.len and (std.ascii.isAlphanumeric(text[j]) or text[j] == '-')) j += 1;
            if (j == s) continue;
            pushOption(b, text[i..j], "", range);
            i = j - 1;
        }
        return true;
    }
    return false;
}

fn addOptions(b: *Builder, cmd: []const u8, range: usize) void {
    if (addFunctionFlags(b, cmd, range)) return;
    var entry: ?help.Entry = null;
    for (help.entries) |e| if (e.kind == .command and std.mem.eql(u8, e.name, cmd)) {
        entry = e;
    };
    const e = entry orelse return;
    var seen_here: std.StringHashMapUnmanaged(void) = .empty;
    // Lines of the details that start with an option: `  -L   keep links`.
    var lines = std.mem.splitScalar(u8, e.details, '\n');
    while (lines.next()) |line| {
        const t = std.mem.trimStart(u8, line, " ");
        if (t.len < 2 or t[0] != '-' or line.len == t.len) continue;
        var end: usize = 0;
        while (end < t.len and t[end] != ' ' and t[end] != ',' and t[end] != '=' and t[end] != '|') end += 1;
        const opt = t[0..end];
        if (opt.len < 2 or seen_here.contains(opt)) continue;
        seen_here.put(mem.gpa, opt, {}) catch @panic("out of memory");
        const rest = std.mem.trim(u8, t[end..], " ,|");
        pushOption(b, opt, rest, range);
    }
    // And the ones in the usage line.
    var i: usize = 0;
    while (i < e.usage.len) : (i += 1) {
        if (e.usage[i] != '-' or (i > 0 and isWord(e.usage[i - 1]))) continue;
        var j = i + 1;
        if (j < e.usage.len and e.usage[j] == '-') j += 1;
        const s = j;
        while (j < e.usage.len and (std.ascii.isAlphanumeric(e.usage[j]) or e.usage[j] == '-')) j += 1;
        if (j == s) continue;
        const opt = e.usage[i..j];
        if (!seen_here.contains(opt)) {
            seen_here.put(mem.gpa, opt, {}) catch @panic("out of memory");
            pushOption(b, opt, "", range);
        }
        i = j - 1;
    }
}

/// `-lp` is two options, `-l` and `-p`.
fn pushOption(b: *Builder, opt: []const u8, text: []const u8, range: usize) void {
    if (opt.len > 2 and opt[0] == '-' and opt[1] != '-') {
        var all_letters = true;
        for (opt[1..]) |c| if (!std.ascii.isAlphabetic(c)) {
            all_letters = false;
        };
        if (all_letters) {
            for (opt[1..]) |c| pushOne(b, mem.print("-{c}", .{c}), text, range);
            return;
        }
    }
    pushOne(b, opt, text, range);
}

fn pushOne(b: *Builder, opt: []const u8, text: []const u8, range: usize) void {
    if (!startsWithIgnoreCase(opt, b.prefix)) return;
    if (b.seen.contains(opt)) return;
    b.seen.put(mem.gpa, opt, {}) catch @panic("out of memory");
    b.items.append(mem.gpa, .{ .label = opt, .kind = k_property, .detail = text, .description = "option", .range_start = range, .sort = mem.print("0{s}", .{lower(opt)}) }) catch @panic("out of memory");
}

// ------------------------------------------------------------------ the answer

pub fn complete(in: Input) Result {
    var ctx = classify(in);
    var b: Builder = .{ .in = in, .prefix = ctx.prefix };
    b.in.offset = @min(in.offset, in.text.len);

    switch (ctx.where) {
        .none => {},
        .statement => {
            addNames(&b, false, false);
            for (parser.keywords, 0..) |k, i| {
                if (std.mem.eql(u8, k, "else") or std.mem.eql(u8, k, "catch") or std.mem.eql(u8, k, "finally") or std.mem.eql(u8, k, "in") or std.mem.eql(u8, k, "extends") or std.mem.eql(u8, k, "as") or std.mem.eql(u8, k, "orelse")) continue;
                addKeyword(&b, k, i);
            }
            addKeyword(&b, "pub", 100);
            addBuiltinFunctions(&b);
            addGroups(&b);
            b.push(.{ .label = "env", .kind = k_variable, .detail = "the environment", .description = "variable", .commit_dot = true }, g_group, 1);
            b.push(.{ .label = "args", .kind = k_variable, .detail = "the script's arguments", .description = "variable" }, g_group, 2);
            addCommands(&b);
            addPrograms(&b);
        },
        .class_body => {
            for ([_][]const u8{ "fn", "var", "const", "pub" }) |k| addKeyword(&b, k, 0);
        },
        .after_pub => {
            for ([_][]const u8{ "fn", "var", "const", "class", "struct", "enum" }) |k| addKeyword(&b, k, 0);
        },
        .after_else => addKeyword(&b, "if", 0),
        .expression => {
            addNames(&b, false, false);
            addLiterals(&b);
            addBuiltinFunctions(&b);
            addGroups(&b);
        },
        .stage => {
            for (help.entries) |e| if (e.kind == .stage) {
                var item: Item = .{ .label = e.name, .kind = k_function, .detail = e.usage, .description = "stage", .entry = e.name };
                if (in.snippets) {
                    item.insert = callSnippet(e.name, e.usage, e.name);
                    item.snippet = true;
                }
                b.push(item, g_fits, 0);
            };
            addNames(&b, true, false);
            addBuiltinFunctions(&b);
            addPrograms(&b);
        },
        .command => {
            addNames(&b, true, false);
            addCommands(&b);
            addPrograms(&b);
        },
        // `$name` is a variable or function of the file. Environment names come only when the word starts with a
        // capital letter, as they do by convention (`$HOME`); `env.` lists all of them.
        .variable => {
            addNames(&b, false, false);
            if (ctx.prefix.len > 0 and std.ascii.isUpper(ctx.prefix[0])) addEnvNames(&b, g_keyword);
        },
        .member => addMembers(&b, ctx.owner),
        .extends => {
            for (in.decls) |x| if (x.parent == null and x.kind == .class) b.push(.{ .label = x.name, .kind = k_class, .description = "class" }, g_file, 0);
            b.push(.{ .label = "Error", .kind = k_class, .description = "class" }, g_function, 0);
        },
        .files => {
            addFiles(&b, ctx.path, .any);
        },
        .import_path => {
            // Next to a document that has no place on disk there is no directory to list.
            if (in.dir.len > 0 or std.fs.path.isAbsolute(ctx.path)) addFiles(&b, ctx.path, .dksh);
            if (std.mem.indexOfScalar(u8, ctx.path, '/') == null) addLibraries(&b, ctx.path);
        },
        .args => {
            // Options, and then what the command takes.
            var s = ctx.start;
            while (s > 0 and (in.text[s - 1] == '-' or in.text[s - 1] == '+') and ctx.start - s < 2) s -= 1;
            if (s < ctx.start) {
                const typed = in.text[s..b.in.offset];
                b.prefix = typed;
                ctx.start = s;
                addOptions(&b, ctx.cmd, s);
            } else if (std.mem.eql(u8, ctx.cmd, "help")) {
                for (help.entries) |e| b.push(.{ .label = e.name, .kind = k_function, .detail = e.summary, .description = e.category, .entry = e.name }, g_fits, 0);
                for (help.categories) |c| b.push(.{ .label = c.name, .kind = k_enum, .detail = c.summary, .description = "category" }, g_keyword, 0);
            } else if (isOneOf(ctx.cmd, &.{ "which", "command", "hash" })) {
                addCommands(&b);
                addNames(&b, true, false);
                addPrograms(&b);
            } else if (isOneOf(ctx.cmd, &.{ "fg", "bg", "kill", "wait", "disown", "jobs", "exit", "umask", "ulimit", "set", "history", "unset" })) {
                // nothing to offer: job numbers, numbers and signals are not names
            } else {
                addFiles(&b, ctx.prefix, if (std.mem.eql(u8, ctx.cmd, "cd")) .dirs else .any);
            }
        },
    }

    const total = b.items.items.len;
    std.mem.sort(Item, b.items.items, {}, lessItem);
    const keep = @min(total, max_items);
    return .{ .items = b.items.items[0..keep], .incomplete = total > max_items };
}
