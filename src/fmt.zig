// SPDX-License-Identifier: GPL-2.0-or-later
//! `dksh fmt`: the source formatter.
//!
//! It changes layout and nothing else. Commands (the lines the shell reads as
//! words, pipes and redirections) are the user's text and stay exactly as
//! written; so do strings and comments. What the formatter sets is the
//! indentation (a tab per level, or N spaces with `--indent=N`), the space between the tokens of an
//! expression, where a `{` goes (on the line of what opens it), blank lines
//! and trailing space. It never joins or splits lines otherwise: a trailing
//! comma and a line break the author chose stay.
//!
//! How: the parser reads the text and says which ranges it took as commands
//! and where blocks open (`parser.Record`). A scanner then cuts everything
//! else into tokens (a command is one opaque token), and a layout pass writes
//! them out. Before the result is returned it is parsed again and the tree
//! must be the same as the original's (spans aside); if it is not, nothing is
//! changed and the caller is told.

const std = @import("std");
const ast = @import("ast.zig");
const interp = @import("interp.zig");
const mem = @import("mem.zig");
const parser = @import("parser.zig");
const resolver = @import("resolver.zig");
const source = @import("source.zig");
const sys = @import("sys.zig");

pub const usage =
    \\usage: dksh fmt [--indent=N] [--migrate] [--check | --diff] FILE...
    \\       dksh fmt -            read standard input, write the result to standard output
    \\
    \\Layout only: indentation, spacing, blank lines. Commands, strings and
    \\comments are left as written. Indentation is one tab per level unless the
    \\file's `.editorconfig` says otherwise (indent_style, indent_size, tab_width);
    \\--indent beats it. Standard input is not looked up.
    \\  --indent=N use N spaces (1 to 8) per level instead of a tab
    \\  --migrate  instead of the layout, write the new names of functions that moved
    \\             into groups (`split` is now `text.split`); nothing else changes
    \\  FILE...    rewrite each file in place (nothing is printed)
    \\  --check    change nothing; name the files that would change; exit 1 if any
    \\  --diff     change nothing; print what would change as a unified diff
    \\  -h, --help print this help and exit
    \\Exit status: 0 done, 1 --check found a file to change, 2 a syntax error or an
    \\unreadable file, 3 the result would not mean the same (the file is not changed).
    \\
;

pub const Error = error{
    /// The source does not parse; `parser.diag` says why.
    Syntax,
    /// The formatted text would not parse to the same tree.
    Unsafe,
};

// ----------------------------------------------------------------- the tokens

const Kind = enum { word, string, command, comment, punct, cont };

const Tok = struct {
    kind: Kind,
    s: u32,
    e: u32,
    /// Newlines between the previous token and this one; 0 is the same line.
    nl: u32 = 0,
    /// Spaces and tabs just before it, on its own line.
    sp: u32 = 0,
    /// A `{` the parser read as the start of a block.
    block: bool = false,
    /// The first token after a `\` at the end of a line.
    cont_line: bool = false,
    /// A word right after a `.`: a member name, even when it is a keyword (`x.test`).
    member: bool = false,
};

fn isIdentStart(c: u8) bool {
    return std.ascii.isAlphabetic(c) or c == '_';
}

fn isIdentChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

/// Where the string that starts at `start` ends (after its closing quote).
fn stringEnd(src: []const u8, start: usize) usize {
    if (src[start] == '\'') {
        var i = start + 1;
        while (i < src.len and src[i] != '\'') i += 1;
        return @min(i + 1, src.len);
    }
    const triple = std.mem.startsWith(u8, src[start..], "\"\"\"");
    var i = start + (if (triple) @as(usize, 3) else 1);
    while (i < src.len) {
        const c = src[i];
        if (c == '\\') {
            i += 2;
            continue;
        }
        if (c == '$' and i + 1 < src.len and (src[i + 1] == '{' or src[i + 1] == '(')) {
            i = balancedEnd(src, i + 1);
            continue;
        }
        if (triple) {
            if (std.mem.startsWith(u8, src[i..], "\"\"\"")) return i + 3;
        } else if (c == '"') return i + 1;
        i += 1;
    }
    return src.len;
}

/// After the `}` or `)` that matches the `{` or `(` at `open`.
fn balancedEnd(src: []const u8, open: usize) usize {
    const o = src[open];
    const close: u8 = if (o == '{') '}' else ')';
    var depth: usize = 0;
    var i = open;
    while (i < src.len) {
        const c = src[i];
        if (c == '"' or c == '\'') {
            i = stringEnd(src, i);
            continue;
        }
        if (c == '\\') {
            i += 2;
            continue;
        }
        if (c == o) {
            depth += 1;
        } else if (c == close) {
            depth -= 1;
            if (depth == 0) return i + 1;
        }
        i += 1;
    }
    return src.len;
}

const operators = [_][]const u8{
    "<<=", ">>=", "...", "..", "|>", "||", "&&", "==", "!=", "=~", "!~", "<=", ">=", "<<", ">>",
    "+=",  "-=",  "*=",  "/=", "%=", "&=", "|=", "^=", "++", "--", "=>",
};

fn lessSpan(_: void, a: ast.Span, b: ast.Span) bool {
    if (a.start != b.start) return a.start < b.start;
    return a.end > b.end;
}

/// Cut `src` into tokens. `commands` are the ranges read as commands, in any
/// order; each becomes one token.
fn scan(src: []const u8, commands: []ast.Span, blocks: *const std.AutoHashMapUnmanaged(u32, void)) []Tok {
    std.mem.sort(ast.Span, commands, {}, lessSpan);
    var toks: std.ArrayList(Tok) = .empty;
    var pos: usize = 0;
    var ci: usize = 0;
    var nl: u32 = 0;
    var sp: u32 = 0;
    var after_cont = false;
    while (pos < src.len) {
        const c = src[pos];
        if (c == ' ' or c == '\t' or c == '\r') {
            sp += 1;
            pos += 1;
            continue;
        }
        if (c == '\n') {
            nl += 1;
            sp = 0;
            pos += 1;
            continue;
        }
        var tok: Tok = .{ .kind = .punct, .s = @intCast(pos), .e = @intCast(pos + 1), .nl = nl, .sp = sp };
        if (after_cont) {
            tok.cont_line = true;
            tok.nl = 1;
            after_cont = false;
        }
        while (ci < commands.len and commands[ci].start < pos) ci += 1;
        if (c == '\\' and pos + 1 < src.len and src[pos + 1] == '\n') {
            tok.kind = .cont;
            tok.e = @intCast(pos + 2);
            toks.append(mem.gpa, tok) catch @panic("out of memory");
            pos += 2;
            nl = 0;
            sp = 0;
            after_cont = true;
            continue;
        }
        var end = pos + 1;
        if (ci < commands.len and commands[ci].start == pos and commands[ci].end > pos) {
            end = commands[ci].end;
            while (end > pos + 1 and (src[end - 1] == ' ' or src[end - 1] == '\t' or src[end - 1] == '\r' or src[end - 1] == '\n')) end -= 1;
            tok.kind = .command;
        } else if (c == '#') {
            while (end < src.len and src[end] != '\n') end += 1;
            while (end > pos + 1 and (src[end - 1] == ' ' or src[end - 1] == '\t' or src[end - 1] == '\r')) end -= 1;
            tok.kind = .comment;
        } else if (c == '"' or c == '\'') {
            end = stringEnd(src, pos);
            tok.kind = .string;
        } else if (isIdentStart(c)) {
            while (end < src.len and isIdentChar(src[end])) end += 1;
            tok.kind = .word;
            if (toks.items.len > 0) {
                const before = toks.items[toks.items.len - 1];
                if (before.kind == .punct and before.e == pos and src[before.s] == '.' and before.e - before.s == 1) tok.member = true;
            }
        } else if (std.ascii.isDigit(c)) {
            const hex = c == '0' and end < src.len and (src[end] == 'x' or src[end] == 'X');
            while (end < src.len) {
                const d = src[end];
                if (isIdentChar(d)) {
                    end += 1;
                } else if (d == '.' and end + 1 < src.len and std.ascii.isDigit(src[end + 1])) {
                    end += 1;
                } else if ((d == '+' or d == '-') and !hex and (src[end - 1] == 'e' or src[end - 1] == 'E') and end + 1 < src.len and std.ascii.isDigit(src[end + 1])) {
                    end += 1;
                } else break;
            }
            tok.kind = .word;
        } else {
            for (operators) |op| {
                if (std.mem.startsWith(u8, src[pos..], op)) {
                    end = pos + op.len;
                    break;
                }
            }
            if (c == '{' and blocks.contains(@intCast(pos))) tok.block = true;
        }
        tok.e = @intCast(end);
        toks.append(mem.gpa, tok) catch @panic("out of memory");
        pos = end;
        nl = 0;
        sp = 0;
    }
    return toks.items;
}

// ------------------------------------------------------------------- spacing

const Layout = struct {
    src: []const u8,
    toks: []const Tok,

    fn text(l: *const Layout, t: Tok) []const u8 {
        return l.src[t.s..t.e];
    }

    fn is(l: *const Layout, t: Tok, what: []const u8) bool {
        return t.kind == .punct and std.mem.eql(u8, l.text(t), what);
    }

    fn isWord(l: *const Layout, t: Tok, what: []const u8) bool {
        return t.kind == .word and std.mem.eql(u8, l.text(t), what);
    }

    fn wordIn(l: *const Layout, t: Tok, set: []const []const u8) bool {
        if (t.kind != .word) return false;
        for (set) |w| if (std.mem.eql(u8, l.text(t), w)) return true;
        return false;
    }

    /// The token ends a value, so a `-` after it is a subtraction and a `(` a call.
    fn operandEnd(l: *const Layout, t: Tok) bool {
        switch (t.kind) {
            .string, .command => return true,
            .word => return t.member or !l.wordIn(t, &.{ "return", "yield", "in", "orelse", "else", "try", "defer", "if", "while", "for", "switch", "catch", "var", "const", "fn", "class", "struct", "enum", "test", "import", "subshell", "finally", "pub" }),
            .punct => return l.is(t, ")") or l.is(t, "]") or l.is(t, "}"),
            else => return false,
        }
    }

    fn binary(l: *const Layout, t: Tok) bool {
        if (t.kind == .word) return l.isWord(t, "orelse");
        if (t.kind != .punct) return false;
        const set = [_][]const u8{
            "+", "-", "*", "/", "%", "<", ">", "<=", ">=", "==", "!=", "=~", "!~", "&&", "||", "&", "|", "^", "<<", ">>",
            "=", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>=", "|>", "=>", "?",
        };
        for (set) |o| if (std.mem.eql(u8, l.text(t), o)) return true;
        return false;
    }
};

/// What the layout pass knows when it sets the space between two tokens.
const Gap = struct {
    l: *const Layout,
    prev: Tok,
    cur: Tok,
    /// `prev` was a prefix operator (`-x`, `!x`).
    prev_unary: bool,
    /// The innermost open frame is a block, or a brace holding spaces.
    spaced: bool,
    /// Open `?`s in the innermost frame.
    ternary: u32,
    /// `prev` is the `:` of `break :name` or `continue :name`.
    after_label: bool,
    /// Inside a flag in a parameter list: `--dry-run` is one word, not a subtraction.
    in_flag: bool,

    fn spaces(g: Gap) u32 {
        const l = g.l;
        const p = g.prev;
        const c = g.cur;
        if (c.kind == .comment) return if (c.sp > 0) c.sp else 1;
        if (c.kind == .cont) return 1;
        const keep: u32 = if (c.sp > 0) 1 else 0;
        if (g.in_flag and c.sp == 0 and (c.kind == .word or l.is(c, "-"))) return 0;
        if (p.kind == .punct) {
            if (l.is(p, "(") or l.is(p, "[")) return 0;
            // `{ }` and `{}` of a block stay as written: after a command, `{}` is a word
            if (l.is(p, "{")) return if (!g.spaced) 0 else if (l.is(c, "}")) keep else 1;
            if (l.is(p, ".") or l.is(p, "$") or l.is(p, "@") or l.is(p, "...")) return 0;
            if (l.is(p, "..")) return keep;
            if (g.prev_unary) return if (l.is(c, "-") or l.is(c, "+")) 1 else 0;
            if (l.is(p, ",") or l.is(p, ";")) return 1;
            if (l.is(p, ":")) return if (g.after_label) 0 else 1;
            if (l.is(p, "}") and c.kind == .word) return 1;
            if (l.binary(p)) return 1;
        }
        if (c.kind == .punct) {
            if (l.is(c, ")") or l.is(c, "]")) return 0;
            if (l.is(c, "}")) return if (g.spaced and !l.is(p, "{")) 1 else 0;
            if (l.is(c, ",") or l.is(c, ";")) return 0;
            if (l.is(c, ":")) return if (g.ternary > 0 or l.wordIn(p, &.{ "break", "continue" })) 1 else 0;
            if (l.is(c, ".")) return if (l.operandEnd(p)) 0 else 1;
            if (l.is(c, "(")) {
                if (l.isWord(p, "fn")) return 0;
                if (l.wordIn(p, &.{ "if", "while", "for", "switch", "catch", "return", "yield", "in", "orelse" })) return 1;
                return if (l.operandEnd(p)) 0 else 1;
            }
            if (l.is(c, "[")) return if (l.operandEnd(p)) 0 else 1;
            if (l.is(c, "{")) return 1;
            if (l.is(c, "++") or l.is(c, "--")) return if (l.operandEnd(p)) 0 else 1;
            if (l.is(c, "..") or l.is(c, "...")) return keep;
            if (l.binary(c)) return 1;
        }
        if (c.kind == .word and l.isWord(c, "orelse")) return 1;
        return keep;
    }
};

// -------------------------------------------------------------------- layout

const Frame = struct {
    /// The output line it was opened on.
    line: u32,
    /// A block, or a brace that holds spaces inside: `{ return x }`.
    spaced: bool,
    /// A block or a statement-level brace: a `|>` line continues its statement.
    statement: bool,
    ternary: u32 = 0,
};

const Out = struct {
    buf: std.ArrayList(u8) = .empty,
    line: u32 = 0,

    fn put(o: *Out, s: []const u8) void {
        o.buf.appendSlice(mem.gpa, s) catch @panic("out of memory");
    }

    fn newline(o: *Out) void {
        o.put("\n");
        o.line += 1;
    }

    /// One tab per level, or `width` spaces when it is not 0.
    fn indent(o: *Out, level: usize, width: u8) void {
        for (0..level) |_| {
            if (width == 0) o.put("\t") else for (0..width) |_| o.put(" ");
        }
    }
};

/// How many different lines the open frames were opened on, leaving out the
/// top `skip` frames and every frame opened on the same line as one of them.
fn levelOf(frames: []const Frame, skip: usize) usize {
    var keep = frames.len - skip;
    if (skip > 0) {
        const line = frames[frames.len - skip].line;
        // the frames of one line sit together
        while (keep > 0 and frames[keep - 1].line == line) keep -= 1;
    }
    var n: usize = 0;
    var last: ?u32 = null;
    for (frames[0..keep]) |f| {
        if (last == null or last.? != f.line) n += 1;
        last = f.line;
    }
    return n;
}

fn closer(l: *const Layout, t: Tok) bool {
    return l.is(t, ")") or l.is(t, "]") or l.is(t, "}");
}

fn layout(src: []const u8, toks: []Tok, width: u8) []const u8 {
    const l: Layout = .{ .src = src, .toks = toks };
    var out: Out = .{};
    var frames: std.ArrayList(Frame) = .empty;
    var prev_unary = false;
    var in_flag = false;
    // open `?`s outside every bracket
    var root_ternary: u32 = 0;
    var i: usize = 0;
    while (i < toks.len) : (i += 1) {
        var t = toks[i];
        const first = i == 0;
        if (!first and t.nl > 0 and !t.cont_line) {
            const p = toks[i - 1];
            const joined = (t.kind == .punct and t.block and std.mem.eql(u8, l.text(t), "{") and p.kind != .comment and p.kind != .cont) or
                (l.wordIn(t, &.{ "else", "catch", "finally" }) and l.is(p, "}") and !(i + 1 < toks.len and l.is(toks[i + 1], "=>")));
            if (joined) {
                t.nl = 0;
                t.sp = 1;
            }
        }
        const starts_line = first or t.nl > 0;
        if (starts_line) {
            if (!first) {
                // no blank line right after a `{` or right before a `}`
                const after_open = l.is(toks[i - 1], "{");
                var blank = t.nl > 1 and !after_open and !l.is(t, "}");
                if (t.cont_line) blank = false;
                out.newline();
                if (blank) out.newline();
            }
            var skip: usize = 0;
            if (t.kind == .punct) {
                var k = i;
                while (k < toks.len and (k == i or toks[k].nl == 0) and toks[k].kind == .punct and closer(&l, toks[k])) : (k += 1) skip += 1;
                skip = @min(skip, frames.items.len);
            }
            if (frames.items.len == 0) root_ternary = 0;
            var level = levelOf(frames.items, skip);
            if (t.cont_line) {
                level += 1;
            } else if (l.is(t, "|>") and (frames.items.len == 0 or frames.items[frames.items.len - 1].statement)) {
                level += 1;
            }
            out.indent(level, width);
        } else {
            const top = if (frames.items.len > 0) frames.items[frames.items.len - 1] else null;
            const g: Gap = .{
                .l = &l,
                .prev = toks[i - 1],
                .cur = t,
                .prev_unary = prev_unary,
                .spaced = if (top) |f| f.spaced else false,
                .ternary = if (top) |f| f.ternary else root_ternary,
                .after_label = i >= 2 and l.is(toks[i - 1], ":") and l.wordIn(toks[i - 2], &.{ "break", "continue" }),
                .in_flag = in_flag,
            };
            const n = g.spaces();
            for (0..n) |_| out.put(" ");
        }
        // the token itself (a `\` that ends a line leaves the newline to the next token)
        if (t.kind == .cont) out.put("\\") else out.put(l.text(t));
        // a flag of a parameter list: `--dry-run` or `-v` after `(` or `,`
        if (in_flag and t.sp == 0 and t.nl == 0 and (t.kind == .word or l.is(t, "-"))) {
            // still in the flag
        } else if (t.kind == .punct and (l.is(t, "--") or l.is(t, "-")) and i + 1 < toks.len and toks[i + 1].kind == .word and toks[i + 1].sp == 0 and toks[i + 1].nl == 0) {
            var k = i;
            while (k > 0 and toks[k - 1].kind == .comment) k -= 1;
            in_flag = k > 0 and (l.is(toks[k - 1], "(") or l.is(toks[k - 1], ","));
        } else in_flag = false;
        // brackets and ternaries
        prev_unary = false;
        if (t.kind == .punct) {
            const txt = l.text(t);
            if (std.mem.eql(u8, txt, "(") or std.mem.eql(u8, txt, "[") or std.mem.eql(u8, txt, "{")) {
                const open_brace = std.mem.eql(u8, txt, "{");
                var spaced = false;
                var statement = false;
                if (open_brace and i > 0) {
                    const p = toks[i - 1];
                    spaced = t.block or l.is(p, ")") or p.kind == .string or
                        (p.kind == .word and !l.wordIn(p, &.{ "return", "yield", "in", "orelse" }));
                    statement = t.block;
                }
                frames.append(mem.gpa, .{ .line = out.line, .spaced = spaced, .statement = statement }) catch @panic("out of memory");
            } else if (std.mem.eql(u8, txt, ")") or std.mem.eql(u8, txt, "]") or std.mem.eql(u8, txt, "}")) {
                if (frames.items.len > 0) _ = frames.pop();
            } else if (std.mem.eql(u8, txt, "?")) {
                if (frames.items.len > 0) frames.items[frames.items.len - 1].ternary += 1 else root_ternary += 1;
            } else if (std.mem.eql(u8, txt, ":")) {
                if (frames.items.len > 0) {
                    const f = &frames.items[frames.items.len - 1];
                    if (f.ternary > 0) f.ternary -= 1;
                } else if (root_ternary > 0) root_ternary -= 1;
            } else if (std.mem.eql(u8, txt, "-") or std.mem.eql(u8, txt, "+") or std.mem.eql(u8, txt, "!") or std.mem.eql(u8, txt, "~") or std.mem.eql(u8, txt, "@")) {
                const before: ?Tok = if (i == 0) null else if (toks[i - 1].kind == .cont and i >= 2) toks[i - 2] else toks[i - 1];
                prev_unary = !std.mem.eql(u8, txt, "@") and (before == null or !l.operandEnd(before.?));
            }
        }
    }
    // trailing blanks go; the file ends in one newline
    var text = std.mem.trimEnd(u8, out.buf.items, " \t\r\n");
    if (text.len == 0) return "";
    const done = mem.gpa.alloc(u8, text.len + 1) catch @panic("out of memory");
    @memcpy(done[0..text.len], text);
    done[text.len] = '\n';
    text = done;
    return text;
}

// --------------------------------------------------------------- the checking

/// Two trees are the same when everything but the spans agrees.
fn same(a: anytype, b: @TypeOf(a)) bool {
    const T = @TypeOf(a);
    switch (@typeInfo(T)) {
        .@"struct" => |info| {
            if (T == ast.Span) return true;
            inline for (info.field_names) |name| {
                if (!same(@field(a, name), @field(b, name))) return false;
            }
            return true;
        },
        .@"union" => |info| {
            if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
            inline for (info.field_names) |name| {
                if (std.mem.eql(u8, name, @tagName(std.meta.activeTag(a)))) {
                    return same(@field(a, name), @field(b, name));
                }
            }
            return true;
        },
        .pointer => |p| switch (p.size) {
            .one => return same(a.*, b.*),
            .slice => {
                if (a.len != b.len) return false;
                if (p.child == u8) return std.mem.eql(u8, a, b);
                for (a, b) |x, y| if (!same(x, y)) return false;
                return true;
            },
            else => return true,
        },
        .optional => {
            if (a == null or b == null) return (a == null) == (b == null);
            return same(a.?, b.?);
        },
        .float => return a == b or (std.math.isNan(a) and std.math.isNan(b)),
        .@"enum", .bool, .int => return a == b,
        else => return true,
    }
}

/// Set by DKSH_FMT_UNCHECKED: skip the check, to see what the layout pass wrote
/// when it fails it. For debugging the formatter.
pub var unchecked = false;

var scratch: [2]?u16 = .{ null, null };

fn load(slot: usize, name: []const u8, text: []const u8) u16 {
    if (scratch[slot]) |id| {
        source.replace(id, name, text);
        return id;
    }
    const id = source.add(name, text);
    scratch[slot] = id;
    return id;
}

/// The formatted text of `text`, indented with tabs. `name` is what errors call the file.
pub fn format(name: []const u8, text: []const u8) Error![]const u8 {
    return formatWith(name, text, 0);
}

/// Like `format`, with `width` spaces per level instead of a tab when it is not 0.
pub fn formatWith(name: []const u8, text_in: []const u8, width: u8) Error![]const u8 {
    // A byte-order mark is not part of the script; it stays where it was.
    const text = source.withoutMark(text_in);
    if (text.len != text_in.len) return mem.print("{s}{s}", .{ text_in[0..3], try formatWith(name, text, width) });
    var rec: parser.Record = .{};
    parser.record = &rec;
    const original = parser.parseFile(load(0, name, text));
    parser.record = null;
    const before = original catch return error.Syntax;

    var blocks: std.AutoHashMapUnmanaged(u32, void) = .empty;
    for (rec.blocks.items) |b| blocks.put(mem.gpa, b, {}) catch @panic("out of memory");
    const toks = scan(text, rec.commands.items, &blocks);
    const result = layout(text, toks, width);

    const after = parser.parseFile(load(1, name, result)) catch {
        if (unchecked) return result;
        return error.Unsafe;
    };
    if (!unchecked and !same(before, after)) return error.Unsafe;
    return result;
}

// ------------------------------------------------------------------ the diff

/// A unified diff of two texts, three lines of context. Empty when equal.
fn unifiedDiff(name: []const u8, old: []const u8, new: []const u8) []const u8 {
    var a: std.ArrayList([]const u8) = .empty;
    var b: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, std.mem.trimEnd(u8, old, "\n"), '\n');
    while (it.next()) |x| a.append(mem.gpa, x) catch @panic("out of memory");
    it = std.mem.splitScalar(u8, std.mem.trimEnd(u8, new, "\n"), '\n');
    while (it.next()) |x| b.append(mem.gpa, x) catch @panic("out of memory");
    var pre: usize = 0;
    while (pre < a.items.len and pre < b.items.len and std.mem.eql(u8, a.items[pre], b.items[pre])) pre += 1;
    var suf: usize = 0;
    while (suf < a.items.len - pre and suf < b.items.len - pre and std.mem.eql(u8, a.items[a.items.len - 1 - suf], b.items[b.items.len - 1 - suf])) suf += 1;
    const am = a.items[pre .. a.items.len - suf];
    const bm = b.items[pre .. b.items.len - suf];
    if (am.len == 0 and bm.len == 0) return "";

    // Edit script over the differing middle. Beyond a size, the whole middle is one change.
    const Op = enum { keep, del, add };
    var ops: std.ArrayList(Op) = .empty;
    if (am.len * bm.len > 4_000_000) {
        for (am) |_| ops.append(mem.gpa, .del) catch @panic("out of memory");
        for (bm) |_| ops.append(mem.gpa, .add) catch @panic("out of memory");
    } else {
        const w = bm.len + 1;
        const table = mem.gpa.alloc(u32, (am.len + 1) * w) catch @panic("out of memory");
        @memset(table, 0);
        var i: usize = am.len;
        while (i > 0) {
            i -= 1;
            var j: usize = bm.len;
            while (j > 0) {
                j -= 1;
                table[i * w + j] = if (std.mem.eql(u8, am[i], bm[j])) table[(i + 1) * w + j + 1] + 1 else @max(table[(i + 1) * w + j], table[i * w + j + 1]);
            }
        }
        var x: usize = 0;
        var y: usize = 0;
        while (x < am.len or y < bm.len) {
            if (x < am.len and y < bm.len and std.mem.eql(u8, am[x], bm[y])) {
                ops.append(mem.gpa, .keep) catch @panic("out of memory");
                x += 1;
                y += 1;
            } else if (y >= bm.len or (x < am.len and table[(x + 1) * w + y] >= table[x * w + y + 1])) {
                ops.append(mem.gpa, .del) catch @panic("out of memory");
                x += 1;
            } else {
                ops.append(mem.gpa, .add) catch @panic("out of memory");
                y += 1;
            }
        }
    }

    // Lines of the whole files, each marked.
    const Line = struct { op: Op, text: []const u8 };
    var all: std.ArrayList(Line) = .empty;
    for (a.items[0..pre]) |t| all.append(mem.gpa, .{ .op = .keep, .text = t }) catch @panic("out of memory");
    var x: usize = 0;
    var y: usize = 0;
    for (ops.items) |op| switch (op) {
        .keep => {
            all.append(mem.gpa, .{ .op = .keep, .text = am[x] }) catch @panic("out of memory");
            x += 1;
            y += 1;
        },
        .del => {
            all.append(mem.gpa, .{ .op = .del, .text = am[x] }) catch @panic("out of memory");
            x += 1;
        },
        .add => {
            all.append(mem.gpa, .{ .op = .add, .text = bm[y] }) catch @panic("out of memory");
            y += 1;
        },
    };
    for (a.items[a.items.len - suf ..]) |t| all.append(mem.gpa, .{ .op = .keep, .text = t }) catch @panic("out of memory");

    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(mem.gpa, mem.print("--- {s}\n+++ {s} (formatted)\n", .{ name, name })) catch @panic("out of memory");
    const context = 3;
    var at: usize = 0;
    while (at < all.items.len) {
        // the next change
        while (at < all.items.len and all.items[at].op == .keep) at += 1;
        if (at >= all.items.len) break;
        const from = at -| context;
        // the end of this hunk: changes closer together than 2*context join
        var end = at;
        var last_change = at;
        while (end < all.items.len and end - last_change <= 2 * context) : (end += 1) {
            if (all.items[end].op != .keep) last_change = end;
        }
        const to = @min(last_change + 1 + context, all.items.len);
        var old_start: usize = 1;
        var new_start: usize = 1;
        for (all.items[0..from]) |ln| {
            if (ln.op != .add) old_start += 1;
            if (ln.op != .del) new_start += 1;
        }
        var old_n: usize = 0;
        var new_n: usize = 0;
        for (all.items[from..to]) |ln| {
            if (ln.op != .add) old_n += 1;
            if (ln.op != .del) new_n += 1;
        }
        out.appendSlice(mem.gpa, mem.print("@@ -{d},{d} +{d},{d} @@\n", .{ old_start, old_n, new_start, new_n })) catch @panic("out of memory");
        for (all.items[from..to]) |ln| {
            out.append(mem.gpa, switch (ln.op) {
                .keep => ' ',
                .del => '-',
                .add => '+',
            }) catch @panic("out of memory");
            out.appendSlice(mem.gpa, ln.text) catch @panic("out of memory");
            out.append(mem.gpa, '\n') catch @panic("out of memory");
        }
        at = to;
    }
    return out.items;
}

// ---------------------------------------------------------------- migration

/// `text` with every call of a function that moved written by its new name. The
/// resolver already knows a function from a variable of the same name (and says
/// "`split` is now `text.split`" only for the function), so it is what finds them.
/// Nothing but those names changes.
pub fn migrate(name: []const u8, text_in: []const u8) Error![]const u8 {
    const text = source.withoutMark(text_in);
    if (text.len != text_in.len) return mem.print("{s}{s}", .{ text_in[0..3], try migrate(name, text) });
    // The resolver stops listing a name where one error already is (calls inside
    // calls), so go again until nothing changes.
    var now = text;
    var round: usize = 0;
    while (round < 20) : (round += 1) {
        const next = try migrateOnce(name, now);
        if (next.ptr == now.ptr) break;
        now = next;
    }
    return now;
}

/// Whether the file declares a variable called `group`.
fn hidden(diags: []const resolver.Diag, group: []const u8) bool {
    for (diags) |d| {
        if (!d.warning or !std.mem.startsWith(u8, d.message, "`")) continue;
        const rest = d.message[1..];
        if (std.mem.startsWith(u8, rest, group) and std.mem.startsWith(u8, rest[group.len..], "` hides the built-in group")) return true;
    }
    return false;
}

fn migrateOnce(name: []const u8, text: []const u8) Error![]const u8 {
    const prog = parser.parseSource(name, text) catch return error.Syntax;
    const Edit = struct { at: u32, end: u32, new: []const u8 };
    var edits: std.ArrayList(Edit) = .empty;
    // A variable named like the group hides it (`var text = ...`), and then
    // `text.split` would be a field of the variable: those calls get `std.text.split`.
    const saved = resolver.warn_shadow;
    resolver.warn_shadow = true;
    defer resolver.warn_shadow = saved;
    const diags = resolver.resolve(prog.stmts);
    for (diags) |d| {
        if (d.warning or d.code == null or d.code.? != .renamed_function) continue;
        const key = "` is now `";
        const i = std.mem.indexOf(u8, d.message, key) orelse continue;
        var new = std.mem.trimEnd(u8, d.message[i + key.len ..], "`");
        if (std.mem.indexOfScalar(u8, new, '.')) |dot| {
            if (hidden(diags, new[0..dot])) new = mem.print("std.{s}", .{new});
        }
        edits.append(mem.gpa, .{ .at = d.span.start, .end = d.span.end, .new = new }) catch @panic("out of memory");
    }
    if (edits.items.len == 0) return text;
    std.mem.sort(Edit, edits.items, {}, struct {
        fn less(_: void, a: Edit, b: Edit) bool {
            return a.at > b.at;
        }
    }.less);
    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(mem.gpa, text) catch @panic("out of memory");
    var last: u32 = std.math.maxInt(u32);
    for (edits.items) |e| {
        if (e.end > last) continue; // the same place twice
        out.replaceRange(mem.gpa, e.at, e.end - e.at, e.new) catch @panic("out of memory");
        last = e.at;
    }
    return out.items;
}

// ------------------------------------------------------------- .editorconfig

/// `*` in `pat` matches any run of characters (not a `/`).
fn globMatch(pat: []const u8, name: []const u8) bool {
    var p: usize = 0;
    var n: usize = 0;
    var star: ?usize = null;
    var mark: usize = 0;
    while (n < name.len) {
        if (p < pat.len and pat[p] == '*') {
            star = p;
            mark = n;
            p += 1;
        } else if (p < pat.len and pat[p] == name[n]) {
            p += 1;
            n += 1;
        } else if (star) |sp| {
            p = sp + 1;
            mark += 1;
            n = mark;
        } else return false;
    }
    while (p < pat.len and pat[p] == '*') p += 1;
    return p == pat.len;
}

/// Does the section name `sec` of an `.editorconfig` cover a file called `base`?
/// Supports `*`, `*.ext`, `*.{a,b}`, a plain name and a leading `**/`.
fn sectionMatches(sec: []const u8, base: []const u8) bool {
    var pat = sec;
    if (std.mem.startsWith(u8, pat, "**/")) pat = pat[3..];
    if (std.mem.indexOfScalar(u8, pat, '/') != null) return false;
    if (std.mem.indexOfScalar(u8, pat, '{')) |open| {
        const close = std.mem.indexOfScalarPos(u8, pat, open, '}') orelse return false;
        var alts = std.mem.splitScalar(u8, pat[open + 1 .. close], ',');
        while (alts.next()) |alt| {
            if (globMatch(mem.print("{s}{s}{s}", .{ pat[0..open], std.mem.trim(u8, alt, " "), pat[close + 1 ..] }), base)) return true;
        }
        return false;
    }
    return globMatch(pat, base);
}

const EditorConfig = struct {
    style: ?[]const u8 = null,
    size: ?[]const u8 = null,
    tab_width: ?[]const u8 = null,
    root: bool = false,
};

/// What one `.editorconfig` says about `base`: the last matching section wins per key.
fn readEditorConfig(text: []const u8, base: []const u8, into: *EditorConfig) void {
    var matching = false;
    var in_sections = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#' or line[0] == ';') continue;
        if (line[0] == '[' and line[line.len - 1] == ']') {
            in_sections = true;
            matching = sectionMatches(line[1 .. line.len - 1], base);
            continue;
        }
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.ascii.allocLowerString(mem.gpa, std.mem.trim(u8, line[0..eq], " \t")) catch continue;
        const val = std.ascii.allocLowerString(mem.gpa, std.mem.trim(u8, line[eq + 1 ..], " \t")) catch continue;
        if (!in_sections) {
            if (std.mem.eql(u8, key, "root") and std.mem.eql(u8, val, "true")) into.root = true;
            continue;
        }
        if (!matching) continue;
        if (std.mem.eql(u8, key, "indent_style")) into.style = val;
        if (std.mem.eql(u8, key, "indent_size")) into.size = val;
        if (std.mem.eql(u8, key, "tab_width")) into.tab_width = val;
    }
}

/// The indentation `.editorconfig` asks for, for the file `path`: 0 for a tab, N for
/// N spaces, null when no file says (the formatter then writes tabs). The nearest
/// file decides each key; `root = true` stops the search.
fn editorConfigWidth(path: []const u8) ?u8 {
    const abs = if (path.len > 0 and path[0] == '/') path else mem.print("{s}/{s}", .{ sys.getcwd(mem.gpa) catch return null, path });
    const base = abs[(std.mem.lastIndexOfScalar(u8, abs, '/') orelse 0) + 1 ..];
    var dir = abs[0 .. std.mem.lastIndexOfScalar(u8, abs, '/') orelse 0];
    var got: EditorConfig = .{};
    while (true) {
        if (sys.readFile(mem.gpa, mem.print("{s}/.editorconfig", .{dir}))) |text| {
            var here: EditorConfig = .{};
            readEditorConfig(text, base, &here);
            if (got.style == null) got.style = here.style;
            if (got.size == null) got.size = here.size;
            if (got.tab_width == null) got.tab_width = here.tab_width;
            if (here.root) break;
        } else |_| {}
        if (dir.len == 0) break;
        dir = dir[0..(std.mem.lastIndexOfScalar(u8, dir, '/') orelse 0)];
    }
    const style = got.style orelse (if (got.size != null and !std.mem.eql(u8, got.size.?, "tab")) "space" else return null);
    if (std.mem.eql(u8, style, "tab")) return 0;
    if (!std.mem.eql(u8, style, "space")) return null;
    const text = if (got.size) |z| (if (std.mem.eql(u8, z, "tab")) (got.tab_width orelse "4") else z) else (got.tab_width orelse "4");
    const n = std.fmt.parseInt(u8, text, 10) catch return null;
    return if (n >= 1 and n <= 8) n else null;
}

// ------------------------------------------------------------------- the CLI

/// `dksh fmt ...`; `args` are what follows `fmt`.
pub fn run(args: []const []const u8) u8 {
    var check = false;
    var diff = false;
    var migrating = false;
    var width: u8 = 0;
    var width_given = false;
    var stdin = false;
    var files: std.ArrayList([]const u8) = .empty;
    var done = false;
    for (args) |a| {
        if (!done and std.mem.eql(u8, a, "--")) {
            done = true;
        } else if (!done and (std.mem.eql(u8, a, "-h") or std.mem.eql(u8, a, "--help"))) {
            sys.write(1, usage);
            return 0;
        } else if (!done and std.mem.eql(u8, a, "--check")) {
            check = true;
        } else if (!done and std.mem.eql(u8, a, "--migrate")) {
            migrating = true;
        } else if (!done and std.mem.eql(u8, a, "--diff")) {
            diff = true;
        } else if (!done and (std.mem.eql(u8, a, "--indent") or std.mem.startsWith(u8, a, "--indent="))) {
            const text = if (a.len > "--indent=".len) a["--indent=".len..] else "";
            width = std.fmt.parseInt(u8, text, 10) catch 0;
            width_given = true;
            if (width < 1 or width > 8) {
                sys.write(2, mem.print("dksh fmt: --indent takes a number of spaces from 1 to 8, such as --indent=4, not '{s}'\n  help: without it the formatter indents with one tab per level\n", .{text}));
                return 2;
            }
        } else if (!done and std.mem.eql(u8, a, "-")) {
            stdin = true;
        } else if (!done and a.len > 1 and a[0] == '-') {
            sys.write(2, mem.print("dksh fmt: unknown option {s}\n{s}", .{ a, usage }));
            return 2;
        } else files.append(mem.gpa, a) catch return 2;
    }
    if (check and diff) {
        sys.write(2, "dksh fmt: --check and --diff do not go together\n");
        return 2;
    }
    if (stdin and (check or diff)) {
        sys.write(2, "dksh fmt: - writes the result; it does not go with --check or --diff\n");
        return 2;
    }
    if (!stdin and files.items.len == 0) {
        sys.write(2, usage);
        return 2;
    }

    if (stdin) {
        const text = sys.readAll(mem.gpa, 0) catch {
            sys.write(2, "dksh fmt: cannot read standard input\n");
            return 2;
        };
        const result = (if (migrating) migrate("<stdin>", text) else formatWith("<stdin>", text, width)) catch |e| return report(e, "<stdin>");
        sys.write(1, result);
        return 0;
    }

    var status: u8 = 0;
    for (files.items) |path| {
        const text = sys.readFile(mem.gpa, path) catch {
            sys.write(2, mem.print("dksh fmt: {s}: {s}\n", .{ path, sys.errnoText() }));
            status = 2;
            continue;
        };
        const result = (if (migrating) migrate(path, text) else formatWith(path, text, if (width_given) width else editorConfigWidth(path) orelse 0)) catch |e| {
            const rc = report(e, path);
            if (status == 0 or rc == 2) status = rc;
            continue;
        };
        if (std.mem.eql(u8, text, result)) continue;
        if (check) {
            sys.write(1, mem.print("{s}\n", .{path}));
            if (status == 0) status = 1;
        } else if (diff) {
            sys.write(1, unifiedDiff(path, text, result));
        } else {
            sys.writeFile(mem.gpa, path, result, false) catch {
                sys.write(2, mem.print("dksh fmt: {s}: cannot write: {s}\n", .{ path, sys.errnoText() }));
                status = 2;
            };
        }
    }
    return status;
}

fn report(e: Error, path: []const u8) u8 {
    switch (e) {
        error.Syntax => {
            interp.reportParse(error.Parse);
            return 2;
        },
        error.Unsafe => {
            sys.write(2, mem.print("dksh fmt: {s}: formatting would change what the program means, so it is left as it is (this is a bug in dksh fmt; please report it)\n", .{path}));
            return 3;
        },
    }
}

// ------------------------------------------------------------------- tests

fn expectFormat(input: []const u8, want: []const u8) !void {
    // the expectations below are written with four spaces per level
    const got = try formatWith("<test>", input, 4);
    try std.testing.expectEqualStrings(want, got);
    // formatting twice changes nothing more
    const again = try formatWith("<test>", got, 4);
    try std.testing.expectEqualStrings(got, again);
    // and the tab form is the same text with each four spaces at a line start a tab
    const tabs = try format("<test>", input);
    try std.testing.expectEqualStrings(tabs, try format("<test>", tabs));
    try std.testing.expectEqualStrings(try retab(want), tabs);
}

/// `text` with the four spaces that start a line, repeated, each written as a tab.
fn retab(text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    var first = true;
    while (it.next()) |line| {
        if (!first) try out.append(mem.gpa, '\n');
        first = false;
        var n: usize = 0;
        while (std.mem.startsWith(u8, line[n..], "    ")) n += 4;
        for (0..n / 4) |_| try out.append(mem.gpa, '\t');
        try out.appendSlice(mem.gpa, line[n..]);
    }
    return out.items;
}

test "fmt: indentation and braces" {
    try expectFormat("if (x) {\nprint(1)\n   print(2)\n}\n", "if (x) {\n    print(1)\n    print(2)\n}\n");
    try expectFormat("fn f(a, b)\n{\nreturn a+b\n}\n", "fn f(a, b) {\n    return a + b\n}\n");
    try expectFormat("if (x) {\n    a()\n}\nelse {\n    b()\n}\n", "if (x) {\n    a()\n} else {\n    b()\n}\n");
}

test "fmt: spacing of expressions" {
    try expectFormat("var x=1+2*3\n", "var x = 1 + 2 * 3\n");
    try expectFormat("var m = { a:1,b : 2 }\n", "var m = {a: 1, b: 2}\n");
    try expectFormat("var y = -x+ !z\n", "var y = -x + !z\n");
    try expectFormat("print( f( 1,2 ) , [ 1,2 ] )\n", "print(f(1, 2), [1, 2])\n");
    try expectFormat("var t = c?a:b\n", "var t = c ? a : b\n");
    try expectFormat("for (i in 0..5) { print(i) }\n", "for (i in 0..5) { print(i) }\n");
}

test "fmt: commands, strings and comments stay as written" {
    try expectFormat("  ls   -la  |  grep  x   > out\n", "ls   -la  |  grep  x   > out\n");
    try expectFormat("var s = \"a   ${ x+1 }   b\"\n", "var s = \"a   ${ x+1 }   b\"\n");
    try expectFormat("var x = 1    # keep   this\n", "var x = 1    # keep   this\n");
    try expectFormat("#!/usr/bin/env dksh\n\n\n\nprint(1)\n", "#!/usr/bin/env dksh\n\nprint(1)\n");
}

test "fmt: a trailing comma keeps the lines" {
    try expectFormat("var a = [\n1,\n2,\n]\n", "var a = [\n    1,\n    2,\n]\n");
    try expectFormat("var n = [1, 2]\n|> map(f)\n|> len()\n", "var n = [1, 2]\n    |> map(f)\n    |> len()\n");
}

test "fmt: a syntax error is reported, not formatted" {
    try std.testing.expectError(error.Syntax, format("<test>", "if (x {\n"));
}

test "fmt: a tab per level by default, spaces with a width" {
    const text = "fn f(x) {\nif (x) {\nreturn [\n1,\n2,\n]\n}\n}\n";
    try std.testing.expectEqualStrings("fn f(x) {\n\tif (x) {\n\t\treturn [\n\t\t\t1,\n\t\t\t2,\n\t\t]\n\t}\n}\n", try format("<test>", text));
    try std.testing.expectEqualStrings("fn f(x) {\n  if (x) {\n    return [\n      1,\n      2,\n    ]\n  }\n}\n", try formatWith("<test>", text, 2));
    // spaces become tabs, and a tab inside a string or a command stays
    try std.testing.expectEqualStrings("if (x) {\n\tvar s = \"a\tb\"\n\techo a\tb\n}\n", try format("<test>", "if (x) {\n        var s = \"a\tb\"\n  echo a\tb\n}\n"));
}
