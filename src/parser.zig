// SPDX-License-Identifier: GPL-2.0-or-later
//! Recursive-descent parser for both command mode and expression mode
//! (SPEC 5.1). The lexer is folded into the parser because the two modes
//! tokenize the same bytes differently and only the parser knows which applies.

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const coro = @import("coro.zig");
const source = @import("source.zig");
const analysis = @import("analysis.zig");
const structured = @import("structured.zig");
const builtins = @import("builtins.zig");
const hints = @import("hints.zig");
const format = @import("format.zig");
const Span = ast.Span;
const Expr = ast.Expr;
const Stmt = ast.Stmt;

pub const ParseError = error{
    /// The source is wrong; `diag` explains where.
    Parse,
    /// The source ended inside an open construct (used by the line editor to
    /// keep reading on the next line).
    Incomplete,
};

pub const Diag = struct { message: []const u8, span: Span, code: ?hints.Code = null };

/// Set whenever a ParseError is returned.
pub var diag: Diag = .{ .message = "", .span = .{} };

pub const keywords = [_][]const u8{
    "var", "const", "if", "while", "for", "fn", "class", "return", "break", "continue", "try", "import", "subshell", "yield", "enum", "switch", "defer", "struct",
};

fn oom() noreturn {
    @panic("out of memory");
}

/// What `dksh fmt` needs to know that the text alone does not say: which source
/// ranges the parser read as commands (their words, spacing and quoting are the
/// user's), and where the `{` of a block is (as opposed to a map's). Set only
/// while the formatter parses.
pub const Record = struct {
    commands: std.ArrayList(Span) = .empty,
    blocks: std.ArrayList(u32) = .empty,
};
pub var record: ?*Record = null;

/// Names already declared in the global scope by earlier input (interactive
/// lines and `source`), so a later line can assign to them.
pub var global_names: std.StringHashMapUnmanaged(void) = .empty;

pub const Parser = struct {
    src: []const u8,
    file: u16,
    pos: usize = 0,
    /// Open `(` `[` `{` in expression mode: newlines are insignificant there.
    nest: u32 = 0,
    /// How deeply the parser has recursed, and how many operators, members,
    /// calls and `else if`s this statement has chained. Both bound the depth of
    /// the tree, which every later pass walks by recursion.
    deep: u32 = 0,
    links: u32 = 0,
    scopes: std.ArrayList(std.StringHashMapUnmanaged(void)) = .empty,
    /// The function body being parsed.
    func: struct { active: bool = false, yields: bool = false, value_return: ?usize = null } = .{},
    subshells: u32 = 0,
    /// A `source` command has been passed, so names this file never declares
    /// may exist when it runs.
    sourced: bool = false,
    /// Loops around this point, up to the function or `defer` boundary.
    loops: u32 = 0,
    labels: std.ArrayList([]const u8) = .empty,
    in_defer: bool = false,
    /// Inside the `{ }` body of an arrow function.
    in_arrow_block: bool = false,
    /// A label just read, for the loop that follows it.
    next_label: ?[]const u8 = null,
    /// Inside a switch pattern, where `name =>` is not an arrow function.
    in_pattern: bool = false,
    /// The call being parsed follows `|>`: its arguments may use `.field`.
    stage_call: bool = false,
    /// Inside such an argument, and whether it has used a field.
    field_arg: bool = false,
    saw_field: bool = false,
    /// The fields that argument reads.
    item_fields: std.ArrayList([]const u8) = .empty,
    item_paths: std.ArrayList([]const u8) = .empty,

    const max_deep = 500;
    const max_links = 2000;

    fn enter(p: *Parser) ParseError!void {
        // The count alone is not enough: how much stack a level takes depends on the build and the system, and a
        // small stack limit (4 MB on NetBSD and OpenBSD, `ulimit -s`, a thread) is reached before 500 levels.
        if (p.deep >= max_deep or @frameAddress() < coro.currentFloor()) return p.fail(p.pos, "nested too deeply", .{});
        p.deep += 1;
    }

    fn link(p: *Parser) ParseError!void {
        if (p.links >= max_links) return p.fail(p.pos, "this statement chains too much; split it up", .{});
        p.links += 1;
    }

    pub fn init(file: u16) Parser {
        var p: Parser = .{ .src = source.get(file).text, .file = file };
        p.pushScope();
        p.declare("env");
        p.declare("args");
        for (error_classes) |name| p.declare(name);
        var it = global_names.keyIterator();
        while (it.next()) |k| p.declare(k.*);
        return p;
    }

    // ------------------------------------------------------------ scopes

    pub fn pushScope(p: *Parser) void {
        p.scopes.append(mem.gpa, .empty) catch oom();
    }
    fn popScope(p: *Parser) void {
        _ = p.scopes.pop();
    }
    pub fn declare(p: *Parser, name: []const u8) void {
        p.scopes.items[p.scopes.items.len - 1].put(mem.gpa, name, {}) catch oom();
    }
    fn isDeclared(p: *Parser, name: []const u8) bool {
        var i = p.scopes.items.len;
        while (i > 0) {
            i -= 1;
            if (p.scopes.items[i].contains(name)) return true;
        }
        return false;
    }

    // ------------------------------------------------------------ errors

    fn span(p: *Parser, start: usize) Span {
        return .{ .file = p.file, .start = @intCast(start), .end = @intCast(@max(p.pos, start)) };
    }

    /// More input could complete this (the prompt asks for another line), but
    /// the error points at `where` the open construct starts.
    fn unfinished(p: *Parser, where: usize, comptime message: []const u8) ParseError {
        return switch (p.fail(where, message, .{})) {
            error.Parse => error.Incomplete,
            else => |e| e,
        };
    }

    fn fail(p: *Parser, where: usize, comptime fmt: []const u8, args: anytype) ParseError {
        const end = @min(p.src.len, where + 1);
        diag = .{ .message = mem.print(fmt, args), .span = .{ .file = p.file, .start = @intCast(where), .end = @intCast(@max(end, where)) } };
        if (where >= p.src.len) return error.Incomplete;
        return error.Parse;
    }

    /// An error inside a string escape: `--explain E0127`.
    fn failEscape(p: *Parser, where: usize, comptime fmt: []const u8, args: anytype) ParseError {
        const err = p.fail(where, fmt, args);
        diag.code = .bad_escape;
        return err;
    }

    // ----------------------------------------------------------- scanning

    /// Leave one level of expression nesting (saturating: errors may unwind early).
    fn dec(p: *Parser) void {
        if (p.nest > 0) p.nest -= 1;
    }

    fn eof(p: *Parser) bool {
        return p.pos >= p.src.len;
    }
    fn peekc(p: *Parser) u8 {
        return if (p.pos < p.src.len) p.src[p.pos] else 0;
    }
    fn at(p: *Parser, off: usize) u8 {
        return if (p.pos + off < p.src.len) p.src[p.pos + off] else 0;
    }
    fn startsWith(p: *Parser, s: []const u8) bool {
        return std.mem.startsWith(u8, p.src[p.pos..], s);
    }

    fn isIdentStart(c: u8) bool {
        return std.ascii.isAlphabetic(c) or c == '_';
    }
    fn isIdentChar(c: u8) bool {
        return std.ascii.isAlphanumeric(c) or c == '_';
    }

    /// Spaces, tabs, line continuations and comments; newlines only when
    /// `nest > 0`.
    fn skipWs(p: *Parser) void {
        while (p.pos < p.src.len) {
            const c = p.src[p.pos];
            if (c == ' ' or c == '\t' or c == '\r') {
                p.pos += 1;
            } else if (c == '\\' and p.at(1) == '\n') {
                p.pos += 2;
            } else if (c == '#') {
                while (p.pos < p.src.len and p.src[p.pos] != '\n') p.pos += 1;
            } else if (c == '\n' and p.nest > 0) {
                p.pos += 1;
            } else break;
        }
    }

    /// Whitespace, newlines and `;` (statement separators).
    fn skipTerms(p: *Parser) void {
        while (true) {
            p.skipWs();
            if (p.pos < p.src.len and (p.src[p.pos] == '\n' or p.src[p.pos] == ';')) p.pos += 1 else break;
        }
    }

    fn skipNewlines(p: *Parser) void {
        while (true) {
            p.skipWs();
            if (p.pos < p.src.len and p.src[p.pos] == '\n') p.pos += 1 else break;
        }
    }

    fn expect(p: *Parser, c: u8) ParseError!void {
        p.skipWs();
        if (p.peekc() != c or p.eof()) {
            if (p.eof()) return p.fail(p.pos, "unexpected end of input, expected '{c}'", .{c});
            return p.fail(p.pos, "expected '{c}'", .{c});
        }
        p.pos += 1;
    }

    fn readIdent(p: *Parser) ?[]const u8 {
        if (!isIdentStart(p.peekc())) return null;
        const s = p.pos;
        while (p.pos < p.src.len and isIdentChar(p.src[p.pos])) p.pos += 1;
        return p.src[s..p.pos];
    }

    /// Peek an identifier without consuming it.
    fn peekIdent(p: *Parser) ?[]const u8 {
        const save = p.pos;
        defer p.pos = save;
        return p.readIdent();
    }

    fn isKeyword(name: []const u8) bool {
        for (keywords) |k| if (std.mem.eql(u8, k, name)) return true;
        return false;
    }

    /// Words that name no variable, function, class or parameter: the keywords
    /// and the three literals.
    fn isReserved(name: []const u8) bool {
        if (isKeyword(name)) return true;
        for ([_][]const u8{ "true", "false", "null" }) |k| if (std.mem.eql(u8, k, name)) return true;
        return false;
    }

    /// A name being given to something: it must not be a keyword or a literal.
    fn checkName(p: *Parser, where: usize, name: []const u8) ParseError!void {
        if (!isReserved(name)) return;
        const err = if (isKeyword(name))
            p.fail(where, "`{s}` is a keyword and cannot be used as a name; write `{s}_` or another name", .{ name, name })
        else
            p.fail(where, "`{s}` is a value and cannot be used as a name; write `{s}_` or another name", .{ name, name });
        diag.code = .reserved_name;
        return err;
    }

    /// Read the name of a declaration.
    fn declName(p: *Parser, what: []const u8) ParseError![]const u8 {
        const where = p.pos;
        const name = p.readIdent() orelse return p.fail(where, "expected {s}", .{what});
        try p.checkName(where, name);
        return name;
    }

    fn newExpr(p: *Parser, start: usize, kind: Expr.Kind) *Expr {
        const e = mem.gpa.create(Expr) catch oom();
        e.* = .{ .span = p.span(start), .kind = kind };
        return e;
    }

    // --------------------------------------------------------- statements

    /// Parse a whole file.
    pub fn parseProgram(p: *Parser) ParseError![]const Stmt {
        var list: std.ArrayList(Stmt) = .empty;
        while (true) {
            p.skipTerms();
            if (p.eof()) break;
            if (p.peekc() == '}') return p.fail(p.pos, "unmatched '}}'", .{});
            const st = try p.parseStmt();
            try p.noSecondFn(list.items, st);
            list.append(mem.gpa, st) catch oom();
            try p.afterStmt(st);
        }
        return list.items;
    }

    /// A function declared twice in one list of statements: the second would silently replace the first (a `var`
    /// declared twice is an error, E0005).
    fn noSecondFn(p: *Parser, before: []const Stmt, st: Stmt) ParseError!void {
        if (st.kind != .fn_decl) return;
        for (before) |b| {
            if (b.kind == .fn_decl and std.mem.eql(u8, b.kind.fn_decl.name, st.kind.fn_decl.name)) {
                return p.fail(st.span.start, "`{s}` is already declared in this scope (the function above would be replaced)", .{st.kind.fn_decl.name});
            }
        }
    }

    /// Statements that end in `}` need no separator before the next one.
    fn endsWithBlock(s: Stmt) bool {
        return switch (s.kind) {
            .if_, .while_, .for_in, .for_c, .fn_decl, .class_decl, .enum_decl, .try_, .block, .subshell, .test_ => true,
            .defer_ => |body| body.len == 1 and body[0].kind == .block,
            .expr => |e| e.kind == .switch_,
            else => false,
        };
    }

    /// What may come between a statement and the next.
    fn afterStmt(p: *Parser, st: Stmt) ParseError!void {
        // `&` ends a command as `;` does.
        if (st.kind == .command and st.kind.command.background) return;
        if (!endsWithBlock(st)) {
            if (st.kind == .expr and st.kind.expr.kind == .call) {
                p.skipWs();
                if (p.peekc() == '>') return p.fail(p.pos, "a call cannot be redirected; use file.write() or file.append()", .{});
            }
            if (st.kind == .command) try p.noSpaceBeforeParen(st.span.start);
            return p.endStmt();
        }
        // On the same line these would look like they belong to the block.
        p.skipWs();
        for ([_][]const u8{ "&&", "||", ">", "<", "2>", "&", "|" }) |op| {
            if (!p.startsWith(op) or p.startsWith("|>")) continue;
            return p.fail(p.pos, "`{s}` cannot follow a block", .{op});
        }
    }

    /// `print (x)`: with a space, `print` is a command and `(x)` its argument.
    /// Called after a command, when a `)` is where the statement should end.
    fn noSpaceBeforeParen(p: *Parser, start: usize) ParseError!void {
        p.skipWs();
        if (p.peekc() != ')') return;
        const text = p.src[start..p.pos];
        var i: usize = 0;
        while (i < text.len and (isIdentChar(text[i]) or text[i] == '.')) i += 1;
        if (i == 0 or i >= text.len or (text[i] != ' ' and text[i] != '\t')) return;
        const word = text[0..i];
        while (i < text.len and (text[i] == ' ' or text[i] == '\t')) i += 1;
        if (i >= text.len or text[i] != '(') return;
        // The call as written, up to the parenthesis that closes this one.
        var end = start + i;
        var depth: usize = 0;
        var quote: u8 = 0;
        while (end < p.src.len and p.src[end] != '\n') : (end += 1) {
            const c = p.src[end];
            if (quote != 0) {
                if (c == '\\' and quote == '"') end += 1 else if (c == quote) quote = 0;
                continue;
            }
            if (c == '"' or c == '\'') quote = c;
            if (c == '(') depth += 1;
            if (c == ')') {
                depth -= 1;
                if (depth == 0) {
                    end += 1;
                    break;
                }
            }
        }
        const call = p.src[start + i .. @min(end, p.src.len)];
        const err = p.fail(start + i, "a space before `(` makes `{s}` a command and `(` the start of a word; to call it write `{s}{s}`, to pass the text quote it", .{ word, word, call });
        diag.code = .space_before_paren;
        return err;
    }

    fn endStmt(p: *Parser) ParseError!void {
        p.skipWs();
        if (p.eof()) return;
        switch (p.peekc()) {
            '\n', ';', '}' => return,
            else => {
                try p.noSlashComment(p.pos);
                return p.fail(p.pos, "unexpected '{c}', expected end of statement", .{p.peekc()});
            },
        }
    }

    fn parseBlock(p: *Parser) ParseError![]const Stmt {
        p.skipNewlines();
        const open = p.pos;
        if (p.peekc() != '{' and p.gluedOpenBrace()) {
            const err = p.fail(p.pos, "expected '{{'; the `{{` that opens a block needs a space after it: `{{ echo x }}`", .{});
            diag.code = .brace_block;
            return err;
        }
        try p.expect('{');
        if (record) |r| r.blocks.append(mem.gpa, @intCast(open)) catch oom();
        p.pushScope();
        defer p.popScope();
        return p.parseBlockBody(open);
    }

    /// Whether the line before here has a word beginning `{`, which a command
    /// takes as part of its text.
    fn gluedOpenBrace(p: *Parser) bool {
        var i = @min(p.pos, p.src.len);
        while (i > 0 and std.mem.indexOfScalar(u8, " \t\r\n", p.src[i - 1]) != null) i -= 1;
        while (i > 0 and p.src[i - 1] != '\n') {
            i -= 1;
            if (p.src[i] != '{' or (i > 0 and p.src[i - 1] != ' ' and p.src[i - 1] != '\t')) continue;
            if (i + 1 < p.src.len and std.mem.indexOfScalar(u8, " \t\r\n}", p.src[i + 1]) == null) return true;
        }
        return false;
    }

    /// Whether the source ends in a word such as `x}`, whose `}` a command
    /// took as part of its text.
    fn gluedCloseBrace(p: *Parser) bool {
        const text = std.mem.trimEnd(u8, p.src, " \t\r\n;");
        if (text.len < 2 or text[text.len - 1] != '}') return false;
        const from = if (std.mem.lastIndexOfAny(u8, text, " \t\r\n;")) |i| i + 1 else 0;
        const word = text[from..];
        return word.len > 1 and std.mem.indexOfScalar(u8, word[0 .. word.len - 1], '{') == null;
    }

    /// `{` where a command or statement begins: there are no lone blocks.
    fn noLoneBlock(p: *Parser) ParseError!void {
        if (p.peekc() != '{') return;
        const err = p.fail(p.pos, "a `{{ }}` block cannot stand on its own; leave the braces out, or write `subshell {{ ... }}`", .{});
        diag.code = .brace_block;
        return err;
    }

    /// Report an unfinished construct at its opening token; the line editor
    /// still sees `Incomplete` and asks for another line.
    fn unclosed(p: *Parser, open: usize, what: []const u8) ParseError {
        diag = .{ .message = mem.print("unclosed {s}", .{what}), .span = .{ .file = p.file, .start = @intCast(open), .end = @intCast(open + 1) } };
        return error.Incomplete;
    }

    /// Statements up to and including the closing `}`.
    fn parseBlockBody(p: *Parser, open: usize) ParseError![]const Stmt {
        var list: std.ArrayList(Stmt) = .empty;
        while (true) {
            p.skipTerms();
            if (p.eof()) {
                const err = p.unclosed(open, "'{'");
                if (p.gluedCloseBrace()) {
                    diag.message = "unclosed '{'; the `}` that closes a block needs a space before it: `{ echo x }`";
                    diag.code = .brace_block;
                }
                return err;
            }
            if (p.peekc() == '}') {
                p.pos += 1;
                return list.items;
            }
            const st = try p.parseStmt();
            try p.noSecondFn(list.items, st);
            list.append(mem.gpa, st) catch oom();
            try p.afterStmt(st);
        }
    }

    fn kwFollowedBy(p: *Parser, len: usize) u8 {
        return p.at(len);
    }

    fn isBitAssign(s: []const u8) bool {
        for ([_][]const u8{ "&=", "|=", "^=", "<<=", ">>=" }) |op| {
            if (std.mem.startsWith(u8, s, op)) return true;
        }
        return false;
    }

    /// The word after `pub`, if it declares something. Otherwise `pub` is the
    /// name of a command.
    fn pubWord(p: *Parser) ?[]const u8 {
        const save = p.pos;
        defer p.pos = save;
        p.pos += 3;
        p.skipWs();
        const word = p.peekIdent() orelse return null;
        const next = p.at(word.len);
        if (next != ' ' and next != '\t') return null;
        for ([_][]const u8{ "fn", "const", "var", "class", "enum" }) |k| {
            if (std.mem.eql(u8, word, k)) return k;
        }
        return null;
    }

    /// `group.name(` for a built-in group such as `json`: a call, not a
    /// command. `group.name = ` is read as an assignment, to be refused.
    fn groupCall(p: *Parser, id: []const u8) bool {
        if (!builtins.isGroup(id) or p.at(id.len) != '.') return false;
        var q = p.pos + id.len + 1;
        // `std.text.split(...)`: the group a variable hid, reached by `std.`.
        if (std.mem.eql(u8, id, "std")) {
            var e = q;
            while (e < p.src.len and isIdentChar(p.src[e])) e += 1;
            if (e < p.src.len and p.src[e] == '.' and builtins.isGroup(p.src[q..e])) q = e + 1;
        }
        const first = q;
        while (q < p.src.len and isIdentChar(p.src[q])) q += 1;
        if (q == first or q >= p.src.len) return false;
        if (p.src[q] == '(') return true;
        while (q < p.src.len and (p.src[q] == ' ' or p.src[q] == '\t')) q += 1;
        return q + 1 < p.src.len and p.src[q] == '=' and p.src[q + 1] != '=';
    }

    fn parseStmt(p: *Parser) ParseError!Stmt {
        try p.enter();
        const links = p.links;
        p.links = 0;
        defer {
            p.deep -= 1;
            p.links = links;
        }
        try p.noLoneBlock();
        try p.noSlashComment(p.pos);
        const st = try p.statement();
        analysis.declare(st.span);
        return st;
    }

    /// `// text`, as C and Zig write a comment.
    fn noSlashComment(p: *Parser, from: usize) ParseError!void {
        if (!std.mem.startsWith(u8, p.src[from..], "//")) return;
        var end = from;
        while (end < p.src.len and p.src[end] == '/') end += 1;
        // `//usr/bin/env` is a path.
        if (end < p.src.len and std.mem.indexOfScalar(u8, " \t\r\n", p.src[end]) == null) return;
        const err = p.fail(from, "a comment starts with `#`, not `//`", .{});
        diag.code = .slash_comment;
        return err;
    }

    fn statement(p: *Parser) ParseError!Stmt {
        const start = p.pos;
        if (p.peekIdent()) |id| {
            const after = p.kwFollowedBy(id.len);
            const spaced = after == ' ' or after == '\t';
            if (std.mem.eql(u8, id, "pub") and spaced) {
                if (p.pubWord()) |word| {
                    if (p.scopes.items.len != 1) return p.fail(start, "`pub` is only for declarations at the top level of a file", .{});
                    if (std.mem.eql(u8, word, "var")) return p.fail(start, "a `pub` value must be `const`", .{});
                    p.pos += 3;
                    p.skipWs();
                    var st = try p.parseStmt();
                    st.is_pub = true;
                    return st;
                }
            }
            if (std.mem.eql(u8, id, "var") and spaced) return p.parseVarDecl(false);
            if (std.mem.eql(u8, id, "const") and spaced) return p.parseVarDecl(true);
            if (std.mem.eql(u8, id, "if") and (spaced or after == '(')) return p.parseIf();
            if (std.mem.eql(u8, id, "while") and (spaced or after == '(')) return p.parseWhile();
            if (std.mem.eql(u8, id, "for") and (spaced or after == '(')) return p.parseFor();
            if (std.mem.eql(u8, id, "fn") and spaced) return p.parseFnStmt();
            if (std.mem.eql(u8, id, "class") and spaced) return p.parseClass(false);
            if (std.mem.eql(u8, id, "struct") and spaced) return p.parseClass(true);
            if (std.mem.eql(u8, id, "enum") and spaced) return p.parseEnum();
            if (std.mem.eql(u8, id, "switch") and (spaced or after == '(')) {
                const e = try p.parseSwitch();
                return .{ .span = e.span, .kind = .{ .expr = e } };
            }
            if (std.mem.eql(u8, id, "return") and (spaced or after == 0 or after == '\n' or after == ';' or after == '}')) return p.parseReturn();
            if (std.mem.eql(u8, id, "yield") and (spaced or after == 0 or after == '\n' or after == ';' or after == '}' or after == '(')) return p.parseYield();
            if (std.mem.eql(u8, id, "break") and !isIdentChar(after) and after != '-') return p.parseJump(false);
            if (std.mem.eql(u8, id, "continue") and !isIdentChar(after) and after != '-') return p.parseJump(true);
            if (std.mem.eql(u8, id, "defer") and (spaced or after == '{')) return p.parseDefer();
            if (after == ':' and !isKeyword(id) and p.labelsLoop(id.len)) return p.parseLabelled();
            if (std.mem.eql(u8, id, "try") and (spaced or after == '{' or after == '\n')) return p.parseTry();
            if (std.mem.eql(u8, id, "import") and spaced) return p.parseImport();
            if (std.mem.eql(u8, id, "test") and spaced) {
                if (p.testName()) |found| return p.parseTest(found);
            }
            if (std.mem.eql(u8, id, "subshell") and (spaced or after == '{' or after == '\n')) {
                p.pos += id.len;
                const body = try p.parseSubshellBody();
                return .{ .span = p.span(start), .kind = .{ .subshell = body } };
            }

            // A name immediately followed by '(' is a function call.
            if (after == '(') return p.parseExprStmt();
            if (!p.isDeclared(id) and p.groupCall(id)) return p.parseAssignOrCall();

            const declared = p.isDeclared(id) or std.mem.eql(u8, id, "self") or std.mem.eql(u8, id, "super");
            if (declared) {
                // Assignment, member/index assignment or method call.
                const save = p.pos;
                p.pos += id.len;
                var q = p.pos;
                while (q < p.src.len and (p.src[q] == ' ' or p.src[q] == '\t')) q += 1;
                const c = if (q < p.src.len) p.src[q] else 0;
                p.pos = save;
                const c1 = if (q + 1 < p.src.len) p.src[q + 1] else 0;
                // `x--` ends its statement. In `ls --color` and `ls -- f` the
                // dashes are words of a command, though `ls` is also a name here.
                const step = c1 == c and (c == '+' or c == '-') and p.statementEndsAt(q + 2);
                const is_assign = (c == '=' and c1 != '=' and c1 != '~') or
                    ((c == '+' or c == '-' or c == '*' or c == '/' or c == '%') and c1 == '=') or
                    step or
                    isBitAssign(p.src[q..]);
                if (is_assign or ((c == '.' or c == '[') and q == p.pos + id.len)) return p.parseAssignOrCall();
                // Not a command named like the variable.
                for ([_][]const u8{ "||=", "&&=", "**=", ":=" }) |op| {
                    if (std.mem.startsWith(u8, p.src[q..], op)) return p.fail(q, "dksh has no `{s}` operator", .{op});
                }
            } else if (p.sourced and !isKeyword(id) and p.assignsInto(id)) {
                return p.parseAssignOrCall();
            } else if (!isKeyword(id)) {
                // `x = 5` with x undeclared must not silently become a command.
                var q = p.pos + id.len;
                while (q < p.src.len and (p.src[q] == ' ' or p.src[q] == '\t')) q += 1;
                const c = if (q < p.src.len) p.src[q] else 0;
                const c1 = if (q + 1 < p.src.len) p.src[q + 1] else 0;
                const is_assign = (c == '=' and c1 != '=' and c1 != '~') or
                    ((c == '+' or c == '-' or c == '*' or c == '/' or c == '%') and c1 == '=') or
                    isBitAssign(p.src[q..]);
                // `LANG=C sort file`, written without spaces.
                const prefix = c == '=' and q == p.pos + id.len and q + 1 < p.src.len and
                    std.mem.indexOfScalar(u8, " \t\r\n;", p.src[q + 1]) == null and try p.commandFollowsAssigns();
                if (is_assign and !prefix) {
                    if (c == '=') {
                        var e = q + 1;
                        while (e < p.src.len and p.src[e] != '\n' and p.src[e] != ';') e += 1;
                        const rhs = std.mem.trim(u8, p.src[q + 1 .. e], " \t");
                        const err = p.fail(start, "`{s}` is not declared; use `var {s} = {s}`", .{ id, id, hints.expression(rhs) });
                        diag.code = .assign_undeclared;
                        return err;
                    }
                    const err = p.fail(start, "`{s}` is not declared", .{id});
                    diag.code = .assign_undeclared;
                    return err;
                }
            }
        }
        if (p.chainVariable()) |first| return p.parseShow(start, first);
        const cl = try p.parseCommandList(false);
        if (p.atValuePipe()) return p.parseShow(start, try p.commandSource(cl, null));
        if (p.in_arrow_block) try p.forgottenReturn(start, cl);
        return .{ .span = cl.span, .kind = .{ .command = cl } };
    }

    /// In the `{ }` body of an arrow function, `x + 1` on its own is a command
    /// named `x`; the writer meant `return x + 1`.
    fn forgottenReturn(p: *Parser, start: usize, cl: *const ast.CommandList) ParseError!void {
        if (cl.rest.len != 0 or cl.first.cmds.len != 1) return;
        const words = cl.first.cmds[0].words;
        if (words.len < 2) return;
        for (words) |w| {
            if (w.parts.len != 1 or w.parts[0] != .text or w.parts[0].text.quoted) return;
        }
        if (!p.isDeclared(words[0].parts[0].text.s)) return;
        const op = words[1].parts[0].text.s;
        for ([_][]const u8{ "+", "-", "*", "/", "%", "**", "==", "!=" }) |o| {
            if (!std.mem.eql(u8, op, o)) continue;
            const text = std.mem.trim(u8, p.src[start..cl.span.end], " \t\r\n");
            return p.fail(start, "a `{{ }}` body gives a value with `return`: `return {s}`, or drop the braces", .{text});
        }
    }

    /// Does `name`, here, start an assignment, or a call on a member of it?
    /// Used after `source`, when `name` need not be declared in this file.
    fn assignsInto(p: *Parser, name: []const u8) bool {
        var q = p.pos + name.len;
        var chained = false;
        while (q < p.src.len) {
            if (p.src[q] == '.' and q + 1 < p.src.len and isIdentStart(p.src[q + 1])) {
                q += 2;
                while (q < p.src.len and (std.ascii.isAlphanumeric(p.src[q]) or p.src[q] == '_')) q += 1;
            } else if (p.src[q] == '[') {
                const end = std.mem.indexOfAnyPos(u8, p.src, q, "]\n") orelse return false;
                if (p.src[end] != ']') return false;
                q = end + 1;
            } else break;
            chained = true;
        }
        if (chained and q < p.src.len and p.src[q] == '(') return true;
        while (q < p.src.len and (p.src[q] == ' ' or p.src[q] == '\t')) q += 1;
        if (q + 1 >= p.src.len) return false;
        const c = p.src[q];
        const c1 = p.src[q + 1];
        // `NAME=value command` stays a command.
        if (!chained and c == '=' and q == p.pos + name.len and std.mem.indexOfScalar(u8, " \t\r\n;", c1) == null) return false;
        return (c == '=' and c1 != '=' and c1 != '~') or
            ((c == '+' or c == '-' or c == '*' or c == '/' or c == '%') and c1 == '=') or
            isBitAssign(p.src[q..]);
    }

    /// Is `|>` next, here or at the start of a following line?
    fn atValuePipe(p: *Parser) bool {
        const save = p.pos;
        defer p.pos = save;
        p.skipNewlines();
        return p.startsWith("|>");
    }

    /// `$name` or `$name.field` directly followed by `|>`.
    fn chainVariable(p: *Parser) ?*Expr {
        const start = p.pos;
        if (p.peekc() != '$' or !isIdentStart(p.at(1))) return null;
        p.pos += 1;
        const name = p.readIdent().?;
        var fields: std.ArrayList([]const u8) = .empty;
        while (p.peekc() == '.' and isIdentStart(p.at(1))) {
            p.pos += 1;
            fields.append(mem.gpa, p.readIdent().?) catch oom();
        }
        if (!p.atValuePipe()) {
            p.pos = start;
            return null;
        }
        return p.newExpr(start, .{ .shell_var = .{ .name = name, .fields = fields.items } });
    }

    const redirected_message = "this output goes to `|>`; it cannot also be redirected";

    fn outputRedirect(cmd: anytype) ?usize {
        for (cmd.redirs) |r| switch (r.kind) {
            .out, .append, .both, .both_append => return r.span.start,
            else => {},
        };
        return null;
    }

    /// Reject `> file` on a command whose output is wanted as items.
    fn needsOutput(p: *Parser, e: *const Expr) ParseError!void {
        const src = if (e.kind == .pipe_name) e.kind.pipe_name.source else e;
        if (src.kind != .source) return;
        const cmds = src.kind.source.list.first.cmds;
        if (outputRedirect(cmds[cmds.len - 1])) |at_redirect| return p.fail(at_redirect, redirected_message, .{});
    }

    fn commandSource(p: *Parser, cl: *ast.CommandList, input: ?*Expr) ParseError!*Expr {
        const at_ = cl.span.start;
        if (cl.rest.len > 0 or cl.background or cl.first.negate) {
            return p.fail(at_, "`|>` takes one command or `|` pipeline, without `&&`, `||`, `!` or `&`", .{});
        }
        const last = cl.first.cmds[cl.first.cmds.len - 1];
        // A command that ends a chain may send its output to a file.
        if (input == null) {
            if (outputRedirect(last)) |at_redirect| return p.fail(at_redirect, redirected_message, .{});
        }
        const e = p.newExpr(at_, .{ .source = .{ .list = cl, .input = input } });
        e.span = cl.span;
        return e;
    }

    /// The rest of a chain that is a statement, with `> file` after it.
    fn parseShow(p: *Parser, start: usize, first: *Expr) ParseError!Stmt {
        const e = try p.parseChain(start, first);
        return p.finishShow(start, e);
    }

    fn finishShow(p: *Parser, start: usize, e: *Expr) ParseError!Stmt {
        var redirs: std.ArrayList(ast.Redirect) = .empty;
        while (true) {
            p.skipWs();
            if (p.peekc() != '>') break;
            const redirect_at = p.pos;
            _ = try p.tryRedirect(&redirs);
            if (record) |r| r.commands.append(mem.gpa, p.span(redirect_at)) catch oom();
        }
        if (p.peekc() == '|' and p.at(1) != '|') return p.fail(p.pos, "a `|>` chain cannot continue with `|`; start the next program with `|>`", .{});
        if (p.startsWith("&&") or p.startsWith("||") or p.peekc() == '&') return p.fail(p.pos, "`&&`, `||` and `&` cannot follow a `|>` chain", .{});
        return .{ .span = p.span(start), .kind = .{ .show = .{ .e = e, .redirs = redirs.items } } };
    }

    /// What follows `$(`: a command list, or a chain.
    fn parseSubstitution(p: *Parser) ParseError!union(enum) { list: *ast.CommandList, chain: *Expr } {
        try p.enter();
        defer p.deep -= 1;
        p.skipNewlines();
        const start = p.pos;
        var first: ?*Expr = p.chainVariable();
        if (first == null) {
            const list = try p.parseCommandList(false);
            if (!p.atValuePipe()) {
                // Never parse it twice: nested `$($(...))` would double each level.
                try p.endSubCommand();
                return .{ .list = list };
            }
            first = try p.commandSource(list, null);
        }
        const chain = try p.parseChain(start, first.?);
        try p.needsOutput(chain);
        try p.endSubCommand();
        return .{ .chain = p.newExpr(start, .{ .collected = chain }) };
    }

    const TestName = struct { name: []const u8, brace: usize };

    /// `test "name" {` on one line, with a quoted name free of `$`. Anything
    /// else starting with `test` is the program of that name.
    fn testName(p: *Parser) ?TestName {
        var q = p.pos + 4;
        while (q < p.src.len and (p.src[q] == ' ' or p.src[q] == '\t')) q += 1;
        if (q >= p.src.len) return null;
        const quote = p.src[q];
        if (quote != '"' and quote != '\'') return null;
        q += 1;
        const first = q;
        while (q < p.src.len and p.src[q] != quote) : (q += 1) {
            if (p.src[q] == '\n' or p.src[q] == '\\') return null;
            if (quote == '"' and p.src[q] == '$') return null;
        }
        if (q >= p.src.len) return null;
        const name = p.src[first..q];
        q += 1;
        const after = q;
        while (q < p.src.len and (p.src[q] == ' ' or p.src[q] == '\t')) q += 1;
        if (q == after or q >= p.src.len or p.src[q] != '{') return null;
        // `test "x" {}` and `test "x" {a}` are words for the program.
        if (q + 1 < p.src.len and std.mem.indexOfScalar(u8, " \t\r\n#", p.src[q + 1]) == null) return null;
        return .{ .name = name, .brace = q };
    }

    fn parseTest(p: *Parser, found: TestName) ParseError!Stmt {
        const start = p.pos;
        if (p.scopes.items.len != 1) return p.fail(start, "a `test` block is only allowed at the top level of a file", .{});
        p.pos = found.brace;
        const body = try p.parseBlock();
        return .{ .span = p.span(start), .kind = .{ .test_ = .{ .name = found.name, .body = body } } };
    }

    /// Is the text after `name:` a loop?
    fn labelsLoop(p: *Parser, len: usize) bool {
        const save = p.pos;
        defer p.pos = save;
        p.pos += len + 1;
        p.skipNewlines();
        const id = p.peekIdent() orelse return false;
        const after = p.kwFollowedBy(id.len);
        return (std.mem.eql(u8, id, "for") or std.mem.eql(u8, id, "while")) and (after == ' ' or after == '\t' or after == '(');
    }

    fn parseLabelled(p: *Parser) ParseError!Stmt {
        const start = p.pos;
        const name = p.readIdent().?;
        p.pos += 1; // ':'
        p.skipNewlines();
        for (p.labels.items) |other| {
            if (std.mem.eql(u8, other, name)) return p.fail(start, "label `{s}` is already in use around this loop", .{name});
        }
        p.labels.append(mem.gpa, name) catch oom();
        defer _ = p.labels.pop();
        p.next_label = name;
        var st = if (std.mem.eql(u8, p.peekIdent().?, "for")) try p.parseFor() else try p.parseWhile();
        st.span = p.span(start);
        return st;
    }

    /// `break`, `continue`, each with an optional `:label`.
    fn parseJump(p: *Parser, is_continue: bool) ParseError!Stmt {
        const start = p.pos;
        const word: []const u8 = if (is_continue) "continue" else "break";
        p.pos += word.len;
        var label: ?[]const u8 = null;
        const end = p.pos;
        p.skipWs();
        if (p.peekc() == ':' and isIdentStart(p.at(1))) {
            p.pos += 1;
            label = p.readIdent().?;
        } else p.pos = end;
        if (label) |name| {
            var found = false;
            for (p.labels.items) |l| {
                if (std.mem.eql(u8, l, name)) found = true;
            }
            if (!found) return p.fail(start, "no loop is labelled `{s}` here", .{name});
        }
        if (p.in_defer and (label != null or p.loops == 0)) return p.fail(start, "`{s}` cannot leave a `defer`", .{word});
        if (p.loops == 0) {
            const err = if (p.func.active)
                p.fail(start, "`{s}` is not inside a loop; `return` leaves a function", .{word})
            else
                p.fail(start, "`{s}` is not inside a loop", .{word});
            diag.code = .jump_outside_loop;
            return err;
        }
        const sp = p.span(start);
        return .{ .span = sp, .kind = if (is_continue) .{ .continue_ = label } else .{ .break_ = label } };
    }

    fn parseDefer(p: *Parser) ParseError!Stmt {
        const start = p.pos;
        p.pos += 5;
        p.skipWs();
        if (p.in_defer) return p.fail(start, "`defer` cannot be nested in `defer`", .{});
        const loops = p.loops;
        const labels = p.labels;
        p.loops = 0;
        p.labels = .empty;
        p.in_defer = true;
        defer {
            p.loops = loops;
            p.labels = labels;
            p.in_defer = false;
        }
        const body = mem.gpa.alloc(Stmt, 1) catch oom();
        if (p.peekc() == '{') {
            const at_block = p.pos;
            const inner = try p.parseBlock();
            body[0] = .{ .span = p.span(at_block), .kind = .{ .block = inner } };
        } else {
            if (p.eof() or p.peekc() == '\n' or p.peekc() == ';' or p.peekc() == '}') return p.fail(p.pos, "`defer` needs a statement or a block", .{});
            body[0] = try p.parseStmt();
            switch (body[0].kind) {
                .command, .expr, .assign => {},
                else => return p.fail(start, "put this `defer` body in braces", .{}),
            }
        }
        return .{ .span = p.span(start), .kind = .{ .defer_ = body } };
    }

    /// A loop body: `break` and `continue` apply inside it.
    fn parseLoopBody(p: *Parser) ParseError![]const Stmt {
        p.loops += 1;
        defer p.loops -= 1;
        return p.parseBlock();
    }

    /// `var [a, b] = list`, at the `[`.
    fn parseUnpack(p: *Parser, start: usize, is_const: bool) ParseError!Stmt {
        p.pos += 1;
        p.nest += 1;
        var names: std.ArrayList([]const u8) = .empty;
        p.skipWs();
        while (p.peekc() != ']') {
            const at_name = p.pos;
            const name = try p.declName("a variable name");
            for (names.items) |other| {
                if (!std.mem.eql(u8, name, "_") and std.mem.eql(u8, other, name)) return p.fail(at_name, "`{s}` is listed twice", .{name});
            }
            names.append(mem.gpa, name) catch oom();
            p.skipWs();
            if (p.peekc() != ',') break;
            p.pos += 1;
            p.skipWs();
        }
        p.dec();
        try p.expect(']');
        if (names.items.len == 0) return p.fail(start, "expected a variable name", .{});
        try p.expectEquals();
        const init_expr = try p.parseExpr();
        for (names.items) |name| {
            if (!std.mem.eql(u8, name, "_")) p.declare(name);
        }
        return .{ .span = p.span(start), .kind = .{ .unpack = .{ .names = names.items, .is_const = is_const, .init = init_expr } } };
    }

    fn parseVarDecl(p: *Parser, is_const: bool) ParseError!Stmt {
        const start = p.pos;
        p.pos += if (is_const) 5 else 3;
        p.skipWs();
        if (p.peekc() == '[') return p.parseUnpack(start, is_const);
        const name = try p.declName("a variable name");
        try p.expectEquals();
        const init_expr = try p.parseExpr();
        p.declare(name);
        return .{ .span = p.span(start), .kind = .{ .var_decl = .{ .name = name, .is_const = is_const, .init = init_expr } } };
    }

    fn expectEquals(p: *Parser) ParseError!void {
        p.skipWs();
        if (p.peekc() != '=' or p.at(1) == '=') return p.fail(p.pos, "a declaration needs an initial value: expected '='", .{});
        p.pos += 1;
        p.skipWs();
        if (p.eof() or p.peekc() == '\n') return p.fail(p.pos, "expected an expression after '='", .{});
    }

    /// Is a command written in the `( )` of a condition: `(test -d x)`,
    /// `([ -f x ])`? Two values side by side are never an expression.
    fn commandInParens(p: *Parser) bool {
        const save = p.pos;
        defer p.pos = save;
        p.pos += 1;
        while (p.peekc() == ' ' or p.peekc() == '\t') p.pos += 1;
        if (p.peekc() == '[') {
            // `[ -f x ]` is the program; `[-n, 1]` is a list.
            return (p.at(1) == ' ') and p.at(2) == '-' and std.ascii.isAlphabetic(p.at(3)) and p.at(4) == ' ';
        }
        const id = p.readIdent() orelse return false;
        if (isKeyword(id) or p.isDeclared(id) or p.peekc() != ' ') return false;
        for ([_][]const u8{ "true", "false", "null" }) |k| if (std.mem.eql(u8, id, k)) return false;
        if (builtins.isGroup(id)) return false;
        while (p.peekc() == ' ' or p.peekc() == '\t') p.pos += 1;
        const c = p.peekc();
        if (c == '-') return std.ascii.isAlphabetic(p.at(1)) or p.at(1) == '-';
        if (c == '"' or c == '\'' or c == '$' or c == '~') return c != '~';
        if (c == '.' or c == '/') return p.at(1) != ' ' and p.at(1) != '=';
        if (!isIdentStart(c)) return false;
        const next = p.peekIdent().?;
        return !std.mem.eql(u8, next, "in") and !std.mem.eql(u8, next, "orelse");
    }

    fn parseCond(p: *Parser, keyword: []const u8) ParseError!ast.Cond {
        p.skipWs();
        if (p.peekc() == '(') {
            if (p.commandInParens()) {
                var end = p.pos + 1;
                var depth: usize = 1;
                while (end < p.src.len and p.src[end] != '\n') : (end += 1) {
                    if (p.src[end] == '(') depth += 1;
                    if (p.src[end] == ')') depth -= 1;
                    if (depth == 0) break;
                }
                const command = std.mem.trim(u8, p.src[p.pos + 1 .. end], " \t\r");
                const err = p.fail(p.pos, "`{s} ( )` takes an expression; for a command write `{s} {s} {{`", .{ keyword, keyword, command });
                diag.code = .command_in_condition;
                return err;
            }
            p.pos += 1;
            p.nest += 1;
            const e = try p.parseExpr();
            p.skipWs();
            p.dec();
            try p.expect(')');
            return .{ .expr = e };
        }
        return .{ .cmd = try p.parseCommandList(true) };
    }

    fn parseIf(p: *Parser) ParseError!Stmt {
        const start = p.pos;
        p.pos += 2;
        const cond = try p.parseCond("if");
        const then = try p.parseBlock();
        var else_: ?[]const Stmt = null;
        const save = p.pos;
        p.skipNewlines();
        if (p.peekIdent()) |id| {
            if (std.mem.eql(u8, id, "else")) {
                p.pos += 4;
                p.skipWs();
                if (p.peekIdent()) |nx| {
                    if (std.mem.eql(u8, nx, "if")) {
                        try p.link();
                        const inner = try p.parseIf();
                        const one = mem.gpa.alloc(Stmt, 1) catch oom();
                        one[0] = inner;
                        else_ = one;
                    }
                }
                if (else_ == null) else_ = try p.parseBlock();
            } else p.pos = save;
        } else p.pos = save;
        return .{ .span = p.span(start), .kind = .{ .if_ = .{ .cond = cond, .then = then, .else_ = else_ } } };
    }

    fn parseWhile(p: *Parser) ParseError!Stmt {
        const start = p.pos;
        const label = p.next_label;
        p.next_label = null;
        p.pos += 5;
        const cond = try p.parseCond("while");
        const body = try p.parseLoopBody();
        return .{ .span = p.span(start), .kind = .{ .while_ = .{ .cond = cond, .body = body, .label = label } } };
    }

    fn parseFor(p: *Parser) ParseError!Stmt {
        const start = p.pos;
        const label = p.next_label;
        p.next_label = null;
        p.pos += 3;
        p.skipWs();
        try p.expect('(');
        p.pushScope();
        defer p.popScope();
        p.nest += 1;
        defer p.dec();
        p.skipWs();
        // for (name in expr)
        if (p.peekIdent()) |id| {
            const save = p.pos;
            p.pos += id.len;
            p.skipWs();
            if (p.peekc() == ',') {
                // `for (k, v in m)`, from other languages: there is one name, and a map gives its keys.
                const comma = p.pos;
                p.pos += 1;
                p.skipWs();
                if (p.peekIdent()) |second| {
                    p.pos += second.len;
                    p.skipWs();
                    if (p.peekIdent()) |kw2| {
                        if (std.mem.eql(u8, kw2, "in")) return p.fail(save, "a `for` loop has one name, not `{s}, {s}`: `for ({s} in m)` goes over the keys of a map; read the value with `m[{s}]`", .{ id, second, id, id });
                    }
                }
                p.pos = comma;
            }
            if (p.peekIdent()) |kw| {
                if (std.mem.eql(u8, kw, "in") and !isKeyword(id)) {
                    try p.checkName(save, id);
                    p.pos += 2;
                    const iter = try p.parseExpr();
                    p.skipWs();
                    var to: ?*Expr = null;
                    if (p.startsWith("..")) {
                        p.pos += 2;
                        to = try p.parseExpr();
                        p.skipWs();
                    }
                    p.dec();
                    try p.expect(')');
                    p.nest += 1;
                    p.declare(id);
                    p.dec();
                    const body = try p.parseLoopBody();
                    p.nest += 1;
                    return .{ .span = p.span(start), .kind = .{ .for_in = .{ .name = id, .iter = iter, .to = to, .body = body, .label = label } } };
                }
            }
            p.pos = save;
        }
        var init_stmt: ?*const Stmt = null;
        p.skipWs();
        if (p.peekc() != ';') {
            const s = mem.gpa.create(Stmt) catch oom();
            s.* = try p.parseSimple();
            init_stmt = s;
        }
        try p.expect(';');
        p.skipWs();
        var cond: ?*Expr = null;
        if (p.peekc() != ';') cond = try p.parseExpr();
        try p.expect(';');
        p.skipWs();
        var step: ?*const Stmt = null;
        if (p.peekc() != ')') {
            const s = mem.gpa.create(Stmt) catch oom();
            s.* = try p.parseSimple();
            step = s;
        }
        p.skipWs();
        p.dec();
        try p.expect(')');
        p.nest += 1;
        p.dec();
        const body = try p.parseLoopBody();
        p.nest += 1;
        return .{ .span = p.span(start), .kind = .{ .for_c = .{ .init = init_stmt, .cond = cond, .step = step, .body = body, .label = label } } };
    }

    /// A declaration or assignment inside a `for (...)` header.
    fn parseSimple(p: *Parser) ParseError!Stmt {
        if (p.peekIdent()) |id| {
            if (std.mem.eql(u8, id, "var")) return p.parseVarDecl(false);
            if (std.mem.eql(u8, id, "const")) return p.parseVarDecl(true);
        }
        return p.parseAssignOrCall();
    }

    /// The text of a `# comment` that follows on this line, without the `#`.
    fn trailingComment(p: *Parser) []const u8 {
        var i = p.pos;
        while (i < p.src.len and (p.src[i] == ' ' or p.src[i] == '\t')) i += 1;
        if (i >= p.src.len or p.src[i] != '#') return "";
        var j = i;
        while (j < p.src.len and p.src[j] != '\n') j += 1;
        return std.mem.trim(u8, p.src[i + 1 .. j], " \t\r");
    }

    /// The comment lines directly above the line `at` is on, joined.
    fn docAbove(p: *Parser, pos: usize) []const u8 {
        var line_start = pos;
        while (line_start > 0 and p.src[line_start - 1] != '\n') line_start -= 1;
        var lines: std.ArrayList([]const u8) = .empty;
        var end = line_start;
        while (end > 0) {
            // the line before: src[prev .. end - 1] (end - 1 is its newline)
            var prev = end - 1;
            while (prev > 0 and p.src[prev - 1] != '\n') prev -= 1;
            const text = std.mem.trim(u8, p.src[prev .. end - 1], " \t\r");
            if (text.len == 0 or text[0] != '#') break;
            if (std.mem.startsWith(u8, text, "#!")) break;
            lines.append(mem.gpa, std.mem.trim(u8, text[1..], " \t")) catch oom();
            end = prev;
        }
        std.mem.reverse([]const u8, lines.items);
        return std.mem.join(mem.gpa, "\n", lines.items) catch oom();
    }

    /// `--dry-run` as `dryRun`.
    fn camelOf(kebab: []const u8) []const u8 {
        var out: std.ArrayList(u8) = .empty;
        var up = false;
        for (kebab) |c| {
            if (c == '-') {
                up = true;
            } else {
                out.append(mem.gpa, if (up) std.ascii.toUpper(c) else c) catch oom();
                up = false;
            }
        }
        return out.items;
    }

    fn parseParams(p: *Parser) ParseError![]const ast.Param {
        try p.expect('(');
        p.nest += 1;
        defer p.dec();
        var list: std.ArrayList(ast.Param) = .empty;
        p.skipWs();
        while (p.peekc() != ')') {
            p.skipWs();
            const rest = p.startsWith("...");
            if (rest) p.pos += 3;
            const at_name = p.pos;
            var is_flag = false;
            var name: []const u8 = undefined;
            if (!rest and p.startsWith("--")) {
                // --dry-run: lower case words joined by hyphens
                is_flag = true;
                p.pos += 2;
                const from = p.pos;
                while (p.pos < p.src.len and (std.ascii.isLower(p.src[p.pos]) or std.ascii.isDigit(p.src[p.pos]) or p.src[p.pos] == '-')) p.pos += 1;
                const word = p.src[from..p.pos];
                var ok = word.len > 0;
                var it = std.mem.splitScalar(u8, word, '-');
                while (it.next()) |part| {
                    if (part.len == 0 or !std.ascii.isLower(part[0])) ok = false;
                }
                if (!ok) return p.fail(at_name, "a flag is written in lower case words joined by hyphens: `--dry-run`", .{});
                name = camelOf(word);
                p.checkName(at_name, name) catch return error.Parse;
            } else if (!rest and p.peekc() == '-' and p.pos + 1 < p.src.len and std.ascii.isAlphabetic(p.src[p.pos + 1])) {
                // -v: a single letter
                is_flag = true;
                name = p.src[p.pos + 1 .. p.pos + 2];
                p.pos += 2;
                if (p.pos < p.src.len and (std.ascii.isAlphanumeric(p.src[p.pos]) or p.src[p.pos] == '_' or p.src[p.pos] == '-'))
                    return p.fail(at_name, "a short flag is one letter: `-v`; a longer one is written `--verbose`", .{});
            } else {
                name = try p.declName("a parameter name");
            }
            for (list.items) |other| {
                if (!std.mem.eql(u8, name, "_") and std.mem.eql(u8, other.name, name)) return p.fail(at_name, "`{s}` is listed twice", .{name});
            }
            // skipWs steps over comments, so the one that documents this parameter is read first
            var doc = p.trailingComment();
            p.skipWs();
            var ty: ?ast.ParamType = null;
            if (p.peekc() == ':' and p.at(1) != ':') {
                if (rest) return p.fail(p.pos, "`...{s}` cannot have a type", .{name});
                p.pos += 1;
                p.skipWs();
                const tw = p.pos;
                const word = p.readIdent() orelse return p.fail(tw, "expected a type: string, int, float or bool", .{});
                ty = std.meta.stringToEnum(ast.ParamType, word) orelse return p.fail(tw, "`{s}` is not a type; the types are string, int, float and bool", .{word});
                p.skipWs();
            }
            var def: ?*Expr = null;
            if (p.peekc() == '=') {
                if (rest) return p.fail(p.pos, "`...{s}` cannot have a default", .{name});
                p.pos += 1;
                def = try p.parseExpr();
            }
            if (is_flag and def == null) {
                // a flag with no default is a switch
                if (ty != null and ty.? != .bool) return p.fail(at_name, "the flag `{s}` holds {s} and needs a default: `{s}: int = 0`; a flag with no default is a switch", .{ name, ty.?.word(), name });
                ty = .bool;
            }
            if (doc.len == 0) doc = p.trailingComment();
            list.append(mem.gpa, .{ .name = name, .default = def, .rest = rest, .flag = is_flag, .ty = ty, .doc = doc }) catch oom();
            if (rest) {
                p.skipWs();
                if (p.peekc() == ',') return p.fail(p.pos, "`...{s}` must be the last parameter", .{name});
                break;
            }
            p.skipWs();
            if (p.peekc() == ',') {
                p.pos += 1;
                if (list.items[list.items.len - 1].doc.len == 0) list.items[list.items.len - 1].doc = p.trailingComment();
                p.skipWs();
            } else break;
        }
        p.dec();
        try p.expect(')');
        p.nest += 1;
        return list.items;
    }

    fn parseFnRest(p: *Parser, start: usize, name: []const u8, is_method: bool) ParseError!*ast.FnDecl {
        p.pushScope();
        defer p.popScope();
        if (is_method) {
            p.declare("self");
            p.declare("super");
        }
        const params = try p.parseParams();
        for (params) |prm| p.declare(prm.name);
        const saved_nest = p.nest;
        p.nest = 0;
        defer p.nest = saved_nest;
        const outer = p.func;
        const outer_subshells = p.subshells;
        p.func = .{ .active = true };
        p.subshells = 0;
        const loops = p.loops;
        const labels = p.labels;
        const in_defer = p.in_defer;
        p.loops = 0;
        p.labels = .empty;
        p.in_defer = false;
        defer {
            p.func = outer;
            p.subshells = outer_subshells;
            p.loops = loops;
            p.labels = labels;
            p.in_defer = in_defer;
        }
        const body = try p.parseBlock();
        const is_producer = p.func.yields;
        if (is_producer) {
            if (p.func.value_return) |where| return p.fail(where, "a producer cannot return a value; use `yield`, or `return` alone to end it", .{});
            if (is_method and std.mem.eql(u8, name, "init")) return p.fail(start, "`init` cannot use `yield`", .{});
        }
        const d = mem.gpa.create(ast.FnDecl) catch oom();
        d.* = .{ .span = p.span(start), .name = name, .params = params, .doc = p.docAbove(start), .body = body, .is_producer = is_producer };
        return d;
    }

    fn parseFnStmt(p: *Parser) ParseError!Stmt {
        const start = p.pos;
        p.pos += 2;
        p.skipWs();
        // `fn "str shout"(s)`: a command of several words, called as `str shout x`.
        if (p.pos < p.src.len and p.src[p.pos] == '"') {
            const q = p.pos;
            const end = std.mem.indexOfScalarPos(u8, p.src, q + 1, '"') orelse return p.fail(q, "the name is not closed", .{});
            const text = p.src[q + 1 .. end];
            var words: usize = 0;
            var it = std.mem.splitScalar(u8, text, ' ');
            while (it.next()) |w| {
                words += 1;
                if (w.len == 0) return p.fail(q, "a command name has single spaces between words", .{});
                for (w) |c| if (!(std.ascii.isAlphanumeric(c) or c == '_' or c == '-')) return p.fail(q, "a command name has letters, digits, `_` and `-` in its words", .{});
            }
            if (words < 2 or words > 3) return p.fail(q, "a quoted name is two or three words; for one word write it without quotes", .{});
            p.pos = end + 1;
            const d = try p.parseFnRest(start, text, false);
            return .{ .span = p.span(start), .kind = .{ .fn_decl = d } };
        }
        const name = try p.declName("a function name");
        p.declare(name);
        const d = try p.parseFnRest(start, name, false);
        return .{ .span = p.span(start), .kind = .{ .fn_decl = d } };
    }

    fn parseClass(p: *Parser, is_struct: bool) ParseError!Stmt {
        const start = p.pos;
        p.pos += if (is_struct) @as(usize, 6) else 5;
        p.skipWs();
        const name = try p.declName(if (is_struct) "a struct name" else "a class name");
        p.declare(name);
        p.skipWs();
        var parent: ?[]const u8 = null;
        if (p.peekIdent()) |kw| {
            if (std.mem.eql(u8, kw, "extends")) {
                if (is_struct) return p.fail(p.pos, "a struct has no parent; to reuse another, hold it in a field", .{});
                p.pos += 7;
                p.skipWs();
                parent = p.readIdent() orelse return p.fail(p.pos, "expected a parent class name", .{});
            }
        }
        p.skipNewlines();
        const open = p.pos;
        p.skipWs();
        if (record) |r| r.blocks.append(mem.gpa, @intCast(p.pos)) catch oom();
        try p.expect('{');
        p.pushScope();
        defer p.popScope();
        var fields: std.ArrayList(ast.FieldDecl) = .empty;
        var methods: std.ArrayList(*ast.FnDecl) = .empty;
        while (true) {
            p.skipTerms();
            if (p.eof()) return p.unclosed(open, "'{'");
            if (p.peekc() == '}') {
                p.pos += 1;
                break;
            }
            const mstart = p.pos;
            if (p.peekc() == ',') return p.fail(p.pos, "no comma after a field: write each {s} on its own line, or separate them with `;`", .{if (is_struct) "field" else "`var`"});
            const kw = p.readIdent() orelse {
                if (is_struct) return p.fail(p.pos, "expected a field `name: type` or `fn` in struct body", .{});
                return p.fail(p.pos, "expected `var` or `fn` in class body", .{});
            };
            p.skipWs();
            if (is_struct and !std.mem.eql(u8, kw, "fn")) {
                // `name: type`, or `name: type = default`
                if (p.peekc() != ':') return p.fail(p.pos, "a struct field is written `{s}: type`, as in `{s}: int = 0`", .{ kw, kw });
                p.pos += 1;
                p.skipWs();
                const tw = p.pos;
                const tname = p.readIdent() orelse return p.fail(p.pos, "expected the type of the field: string, int, float, bool, or a struct or enum", .{});
                var field: ast.FieldDecl = .{ .name = kw, .init = undefined, .span = p.span(mstart) };
                if (std.meta.stringToEnum(ast.ParamType, tname)) |t| field.ty = t else field.ty_name = tname;
                _ = tw;
                p.skipWs();
                if (p.peekc() == '=') {
                    p.pos += 1;
                    p.skipWs();
                    field.init = try p.parseExpr();
                } else {
                    field.has_init = false;
                    field.init = p.newExpr(mstart, .{ .null_ = {} });
                }
                field.span = p.span(mstart);
                fields.append(mem.gpa, field) catch oom();
            } else if (std.mem.eql(u8, kw, "var")) {
                const fname = p.readIdent() orelse return p.fail(p.pos, "expected a field name", .{});
                try p.expectEquals();
                const init_expr = try p.parseExpr();
                fields.append(mem.gpa, .{ .name = fname, .init = init_expr, .span = p.span(mstart) }) catch oom();
            } else if (std.mem.eql(u8, kw, "fn")) {
                const mname = p.readIdent() orelse return p.fail(p.pos, "expected a method name", .{});
                methods.append(mem.gpa, try p.parseFnRest(mstart, mname, true)) catch oom();
            } else {
                p.pos = mstart;
                return p.fail(mstart, "expected `var` or `fn` in class body", .{});
            }
        }
        const d = mem.gpa.create(ast.ClassDecl) catch oom();
        d.* = .{ .span = p.span(start), .name = name, .parent = parent, .fields = fields.items, .methods = methods.items, .is_struct = is_struct };
        return .{ .span = p.span(start), .kind = .{ .class_decl = d } };
    }

    fn parseEnum(p: *Parser) ParseError!Stmt {
        const start = p.pos;
        p.pos += 4;
        p.skipWs();
        const name = try p.declName("an enum name");
        p.declare(name);
        p.skipNewlines();
        const open = p.pos;
        p.skipWs();
        if (record) |r| r.blocks.append(mem.gpa, @intCast(p.pos)) catch oom();
        try p.expect('{');
        var members: std.ArrayList([]const u8) = .empty;
        var listed: std.StringHashMapUnmanaged(void) = .empty;
        while (true) {
            p.skipTerms();
            if (p.eof()) return p.unclosed(open, "'{'");
            if (p.peekc() == '}') {
                p.pos += 1;
                break;
            }
            const at_member = p.pos;
            const m = p.readIdent() orelse return p.fail(p.pos, "expected a member name", .{});
            if ((listed.getOrPut(mem.gpa, m) catch oom()).found_existing) return p.fail(at_member, "`{s}` is listed twice", .{m});
            members.append(mem.gpa, m) catch oom();
            p.skipWs();
            switch (p.peekc()) {
                ',' => p.pos += 1,
                '\n', ';', '}' => {},
                else => if (!p.eof()) return p.fail(p.pos, "expected ',' or '}}' after an enum member", .{}),
            }
        }
        if (members.items.len == 0) return p.fail(start, "an enum needs at least one member", .{});
        const d = mem.gpa.create(ast.EnumDecl) catch oom();
        d.* = .{ .span = p.span(start), .name = name, .members = members.items };
        return .{ .span = p.span(start), .kind = .{ .enum_decl = d } };
    }

    /// `switch (x) { pattern, pattern => body, else => body }`, at `switch`.
    /// `1 => {a: 1}`: after `=>` a `{` opens a block, so this is not a map.
    /// An empty `{ }` is a block that does nothing.
    fn noMapInArm(p: *Parser) ParseError!void {
        const open = p.pos;
        {
            const save = p.pos;
            defer p.pos = save;
            p.pos += 1;
            p.skipNewlines();
            if (p.peekc() == '}') return;
        }
        if (!p.looksLikeMap()) return;
        // The map as written, up to the brace that closes it.
        var end = open;
        var depth: usize = 0;
        var quote: u8 = 0;
        while (end < p.src.len and p.src[end] != '\n') : (end += 1) {
            const c = p.src[end];
            if (quote != 0) {
                if (c == '\\' and quote == '"') end += 1 else if (c == quote) quote = 0;
                continue;
            }
            if (c == '"' or c == '\'') quote = c;
            if (c == '{') depth += 1;
            if (c == '}') {
                depth -= 1;
                if (depth == 0) {
                    end += 1;
                    break;
                }
            }
        }
        const text = p.src[open..@min(end, p.src.len)];
        const err = p.fail(open, "after `=>` a `{{` opens a block, so `{s}` is not a map; write a map in parentheses: `({s})`", .{ text, text });
        diag.code = .map_in_arm;
        return err;
    }

    fn parseSwitch(p: *Parser) ParseError!*Expr {
        const start = p.pos;
        p.pos += 6;
        p.skipWs();
        try p.expect('(');
        p.nest += 1;
        const subject = try p.parseExpr();
        p.skipWs();
        p.dec();
        try p.expect(')');
        p.skipNewlines();
        const open = p.pos;
        p.skipWs();
        if (record) |r| r.blocks.append(mem.gpa, @intCast(p.pos)) catch oom();
        try p.expect('{');
        // Newlines separate arms, even when the switch is inside parentheses.
        const saved_nest = p.nest;
        p.nest = 0;
        defer p.nest = saved_nest;

        var arms: std.ArrayList(ast.Arm) = .empty;
        var else_: ?ast.ArmBody = null;
        while (true) {
            p.skipTerms();
            if (p.eof()) return p.unclosed(open, "'{'");
            if (p.peekc() == '}') {
                p.pos += 1;
                break;
            }
            const arm_start = p.pos;
            if (else_ != null) return p.fail(arm_start, "`else` must be the last arm", .{});
            var is_else = false;
            if (p.peekIdent()) |id| {
                if (std.mem.eql(u8, id, "else")) {
                    p.pos += 4;
                    is_else = true;
                }
            }
            var patterns: std.ArrayList(ast.Pattern) = .empty;
            if (!is_else) {
                while (true) {
                    patterns.append(mem.gpa, try p.parsePattern()) catch oom();
                    p.skipWs();
                    if (p.peekc() != ',') break;
                    p.pos += 1;
                    p.skipNewlines();
                    if (p.startsWith("=>")) break;
                }
            }
            p.skipWs();
            if (!p.startsWith("=>")) {
                if (p.eof()) return p.unclosed(open, "'{'");
                return p.fail(p.pos, "expected `=>` after the switch pattern", .{});
            }
            p.pos += 2;
            p.skipNewlines();
            if (p.eof()) return p.fail(p.pos, "unexpected end of input after `=>`", .{});
            if (p.peekc() == '{') try p.noMapInArm();
            const body: ast.ArmBody = if (p.peekc() == '{')
                .{ .block = try p.parseBlock() }
            else
                .{ .expr = try p.parseExpr() };
            if (is_else) {
                else_ = body;
            } else arms.append(mem.gpa, .{ .span = p.span(arm_start), .patterns = patterns.items, .body = body }) catch oom();
            p.skipWs();
            switch (p.peekc()) {
                ',' => p.pos += 1,
                '\n', ';', '}' => {},
                // A block arm ends itself.
                else => if (!p.eof() and body != .block) return p.fail(p.pos, "expected ',' or a new line after a switch arm", .{}),
            }
        }
        if (arms.items.len == 0 and else_ == null) return p.fail(start, "a switch needs at least one arm", .{});
        if (else_ == null) {
            // Only an enum's members can be listed completely.
            for (arms.items) |arm| for (arm.patterns) |pat| {
                const literal = switch (pat.kind) {
                    .dot => false,
                    .value => |v| v.kind != .member,
                    .range => true,
                };
                if (literal) return p.fail(start, "this switch needs an `else` arm", .{});
            };
        }
        const sw = mem.gpa.create(ast.Switch) catch oom();
        sw.* = .{ .span = p.span(start), .subject = subject, .arms = arms.items, .else_ = else_ };
        return p.newExpr(start, .{ .switch_ = sw });
    }

    fn parsePattern(p: *Parser) ParseError!ast.Pattern {
        p.skipWs();
        const start = p.pos;
        if (p.peekc() == '.' and isIdentStart(p.at(1))) {
            p.pos += 1;
            const name = p.readIdent().?;
            return .{ .span = p.span(start), .kind = .{ .dot = name } };
        }
        const was = p.in_pattern;
        p.in_pattern = true;
        defer p.in_pattern = was;
        const lo = try p.parseBinary(0);
        p.skipWs();
        if (p.startsWith("..")) {
            p.pos += 2;
            const hi = try p.parseBinary(0);
            return .{ .span = p.span(start), .kind = .{ .range = .{ .lo = lo, .hi = hi } } };
        }
        return .{ .span = p.span(start), .kind = .{ .value = lo } };
    }

    fn parseSubshellBody(p: *Parser) ParseError![]const Stmt {
        p.subshells += 1;
        defer p.subshells -= 1;
        // A child process cannot jump out to its parent's loops.
        const labels = p.labels;
        const loops = p.loops;
        p.labels = .empty;
        p.loops = 0;
        defer {
            p.labels = labels;
            p.loops = loops;
        }
        return p.parseBlock();
    }

    /// `var r = subshell { ... }`: its `return` gives the value, so it says
    /// nothing about the function around it.
    fn parseSubshellValue(p: *Parser) ParseError!*Expr {
        const start = p.pos;
        p.pos += "subshell".len;
        const nest = p.nest;
        const value_return = p.func.value_return;
        const in_defer = p.in_defer;
        p.nest = 0;
        p.in_defer = false;
        defer {
            p.nest = nest;
            p.func.value_return = value_return;
            p.in_defer = in_defer;
        }
        const body = try p.parseSubshellBody();
        return p.newExpr(start, .{ .subshell = body });
    }

    fn parseReturn(p: *Parser) ParseError!Stmt {
        const start = p.pos;
        if (p.in_defer) return p.fail(start, "`return` cannot leave a `defer`", .{});
        p.pos += 6;
        p.skipWs();
        var e: ?*Expr = null;
        const c = p.peekc();
        if (!(p.eof() or c == '\n' or c == ';' or c == '}')) {
            e = try p.parseExpr();
            if (p.func.value_return == null) p.func.value_return = start;
        }
        return .{ .span = p.span(start), .kind = .{ .return_ = e } };
    }

    fn parseYield(p: *Parser) ParseError!Stmt {
        const start = p.pos;
        if (!p.func.active) return p.fail(start, "`yield` is only allowed inside a function", .{});
        if (p.subshells > 0) return p.fail(start, "`yield` is not allowed inside `subshell`", .{});
        if (p.in_defer) return p.fail(start, "`yield` is not allowed inside `defer`", .{});
        p.pos += 5;
        p.skipWs();
        const c = p.peekc();
        if (p.eof() or c == '\n' or c == ';' or c == '}') return p.fail(p.pos, "`yield` needs a value", .{});
        const e = try p.parseExpr();
        p.func.yields = true;
        return .{ .span = p.span(start), .kind = .{ .yield_ = e } };
    }

    fn parseTry(p: *Parser) ParseError!Stmt {
        const start = p.pos;
        p.pos += 3;
        const body = try p.parseBlock();
        var catches: std.ArrayList(ast.Catch) = .empty;
        var finally_: ?[]const Stmt = null;

        var save = p.pos;
        p.skipNewlines();
        while (p.peekIdent()) |kw| {
            if (!std.mem.eql(u8, kw, "catch")) break;
            const at_catch = p.pos;
            if (catches.items.len > 0 and catches.items[catches.items.len - 1].type == null) {
                return p.fail(at_catch, "nothing can follow a `catch` that takes every error", .{});
            }
            p.pos += 5;
            p.skipWs();
            try p.expect('(');
            p.nest += 1;
            p.skipWs();
            const name = try p.declName("a name for the error");
            p.skipWs();
            var class: ?*Expr = null;
            if (p.peekc() == ':') {
                p.pos += 1;
                p.skipWs();
                class = try p.parsePostfix();
                p.skipWs();
            }
            p.dec();
            try p.expect(')');
            p.pushScope();
            p.declare(name);
            defer p.popScope();
            const handler = try p.parseBlock();
            catches.append(mem.gpa, .{ .span = p.span(at_catch), .name = name, .type = class, .body = handler }) catch oom();
            save = p.pos;
            p.skipNewlines();
        }
        if (p.peekIdent()) |kw| {
            if (std.mem.eql(u8, kw, "finally")) {
                p.pos += 7;
                finally_ = try p.parseBlock();
                save = p.pos;
            }
        }
        p.pos = save;
        if (catches.items.len == 0 and finally_ == null) return p.fail(save, "expected `catch` or `finally` after try block", .{});
        return .{ .span = p.span(start), .kind = .{ .try_ = .{ .body = body, .catches = catches.items, .finally_ = finally_ } } };
    }

    fn parseImport(p: *Parser) ParseError!Stmt {
        const start = p.pos;
        p.pos += 6;
        p.skipWs();
        const q = p.peekc();
        if (q != '"' and q != '\'') return p.fail(p.pos, "expected a quoted path after `import`", .{});
        const e = try p.parseExpr();
        const path: []const u8 = switch (e.kind) {
            .str => |parts| blk: {
                if (parts.len == 1 and parts[0] == .lit) break :blk parts[0].lit;
                if (parts.len == 0) break :blk "";
                return p.fail(start, "import path must be a plain string", .{});
            },
            else => return p.fail(start, "import path must be a plain string", .{}),
        };
        p.skipWs();
        const kw = p.readIdent() orelse return p.fail(p.pos, "expected `as` after import path", .{});
        if (!std.mem.eql(u8, kw, "as")) return p.fail(p.pos - kw.len, "expected `as` after import path", .{});
        p.skipWs();
        const alias = try p.declName("a name after `as`");
        p.declare(alias);
        return .{ .span = p.span(start), .kind = .{ .import = .{ .path = path, .alias = alias } } };
    }

    fn parseExprStmt(p: *Parser) ParseError!Stmt {
        return p.parseAssignOrCall();
    }

    /// Parse `lvalue op expr`, `lvalue++` or a call expression statement.
    fn parseAssignOrCall(p: *Parser) ParseError!Stmt {
        const start = p.pos;
        var target = try p.parsePostfix();
        target = try p.parseChain(start, target);
        p.skipWs();
        const c = p.peekc();
        const c1 = p.at(1);
        var op: ?ast.AssignOp = null;
        var oplen: usize = 0;
        if (c == '=' and c1 != '=') {
            op = .set;
            oplen = 1;
        } else if (c == '+' and c1 == '=') {
            op = .add;
            oplen = 2;
        } else if (c == '-' and c1 == '=') {
            op = .sub;
            oplen = 2;
        } else if (c == '*' and c1 == '=') {
            op = .mul;
            oplen = 2;
        } else if (c == '/' and c1 == '=') {
            op = .div;
            oplen = 2;
        } else if (c == '%' and c1 == '=') {
            op = .mod;
            oplen = 2;
        } else if (c == '&' and c1 == '=') {
            op = .bit_and;
            oplen = 2;
        } else if (c == '|' and c1 == '=') {
            op = .bit_or;
            oplen = 2;
        } else if (c == '^' and c1 == '=') {
            op = .bit_xor;
            oplen = 2;
        } else if (c == '<' and c1 == '<' and p.at(2) == '=') {
            op = .shl;
            oplen = 3;
        } else if (c == '>' and c1 == '>' and p.at(2) == '=') {
            op = .shr;
            oplen = 3;
        } else if (c == '+' and c1 == '+') {
            op = .inc;
            oplen = 2;
        } else if (c == '-' and c1 == '-') {
            op = .dec;
            oplen = 2;
        }
        if (op) |o| {
            if (insideSlice(target)) return p.fail(start, "cannot assign into a slice: it is a copy", .{});
            switch (target.kind) {
                .ident, .member, .index => {},
                else => return p.fail(start, "invalid assignment target", .{}),
            }
            p.pos += oplen;
            var value: ?*Expr = null;
            if (o != .inc and o != .dec) {
                p.skipWs();
                value = try p.parseExpr();
            }
            return .{ .span = p.span(start), .kind = .{ .assign = .{ .target = target, .op = o, .value = value } } };
        }
        switch (target.kind) {
            .call => {},
            .stage, .source, .pipe_name => return p.finishShow(start, target),
            else => {
                const text = std.mem.trim(u8, p.src[start..p.pos], " \t\r\n");
                if (p.in_arrow_block and text.len > 0 and text.len < 60 and std.mem.indexOfScalar(u8, text, '\n') == null)
                    return p.fail(start, "expression statement has no effect; a `{{ }}` body gives a value with `return`: `return {s}`, or drop the braces", .{text});
                if (text.len > 0 and text.len < 60 and std.mem.indexOfScalar(u8, text, '\n') == null)
                    return p.fail(start, "expression statement has no effect; to show the value write `print({s})`", .{text});
                return p.fail(start, "expression statement has no effect", .{});
            },
        }
        return .{ .span = p.span(start), .kind = .{ .expr = target } };
    }

    fn insideSlice(e: *const Expr) bool {
        return switch (e.kind) {
            .slice => true,
            .index => |i| insideSlice(i.obj),
            .member => |m| insideSlice(m.obj),
            else => false,
        };
    }

    // ------------------------------------------------------------ commands

    fn atTerminator(p: *Parser) bool {
        if (p.eof()) return true;
        return switch (p.peekc()) {
            '\n', ';', '|', ')' => true,
            '&' => p.at(1) != '>', // `&>` is a redirection
            else => false,
        };
    }

    fn standaloneBrace(p: *Parser, c: u8) bool {
        if (p.peekc() != c) return false;
        const n = p.at(1);
        if (n == 0 or n == ' ' or n == '\t' or n == '\n' or n == ';' or n == '\r') return true;
        // A closing brace may be followed by what ends the enclosing expression,
        // as in `fn(s) { rm -f $f }` passed as an argument.
        return c == '}' and (n == ')' or n == ',' or n == ']' or n == '}');
    }

    /// Is there nothing more of a statement at `at`, but blanks and a comment?
    fn statementEndsAt(p: *const Parser, pos: usize) bool {
        var q = pos;
        while (q < p.src.len and (p.src[q] == ' ' or p.src[q] == '\t' or p.src[q] == '\r')) q += 1;
        if (q >= p.src.len) return true;
        // `{` closes the head of a `for (;; i++) {`, `)` the clause itself.
        return switch (p.src[q]) {
            '\n', ';', '}', ')', '#' => true,
            else => std.mem.startsWith(u8, p.src[q..], "//"),
        };
    }

    /// Does a call start here: `name(` or `group.name(` with nothing between?
    fn callAhead(p: *Parser) bool {
        var q = p.pos;
        if (q >= p.src.len or !isIdentStart(p.src[q])) return false;
        while (true) {
            while (q < p.src.len and isIdentChar(p.src[q])) q += 1;
            if (q + 1 < p.src.len and p.src[q] == '.' and isIdentStart(p.src[q + 1])) {
                q += 1;
                continue;
            }
            break;
        }
        return q < p.src.len and p.src[q] == '(';
    }

    fn boxStmt(st: Stmt) *const Stmt {
        const b = mem.gpa.create(Stmt) catch oom();
        b.* = st;
        return b;
    }

    /// What follows `&&` or `||` when it is not a command: a call (`print("x")`,
    /// `error("x")`, `log.warn("x")`), or `break`, `continue`, `return`.
    /// Declarations, loops and assignments cannot stand there.
    fn chainTail(p: *Parser, start: usize, is_and: bool) ParseError!?*const Stmt {
        const word = p.peekIdent() orelse return null;
        const after = p.at(word.len);
        const word_end = after == 0 or std.mem.indexOfScalar(u8, " \t\r\n;}):", after) != null;
        if (std.mem.eql(u8, word, "break") and word_end) return boxStmt(try p.parseJump(false));
        if (std.mem.eql(u8, word, "continue") and word_end) return boxStmt(try p.parseJump(true));
        if (std.mem.eql(u8, word, "return") and (word_end or after == '(')) return boxStmt(try p.parseReturn());
        // `cmd || test -d x` and `cmd || import f` name programs.
        const spaced = after == ' ' or after == '\t';
        const statement_word = for ([_][]const u8{ "var", "const", "if", "while", "for", "fn", "class", "enum", "switch", "try", "defer", "yield", "subshell" }) |k| {
            if (std.mem.eql(u8, word, k)) break true;
        } else false;
        var assigns = false;
        if (!statement_word and p.isDeclared(word) and !p.callAhead()) {
            var q = p.pos + word.len;
            while (q < p.src.len and (p.src[q] == ' ' or p.src[q] == '\t')) q += 1;
            const c = if (q < p.src.len) p.src[q] else 0;
            const c1 = if (q + 1 < p.src.len) p.src[q + 1] else 0;
            assigns = (c == '=' and c1 != '=' and c1 != '~') or
                ((c == '+' or c == '-' or c == '*' or c == '/' or c == '%') and c1 == '=') or
                (c1 == c and (c == '+' or c == '-') and p.statementEndsAt(q + 2)) or
                isBitAssign(p.src[q..]);
        }
        if ((statement_word and (spaced or after == '(' or after == '{')) or assigns) {
            const before = std.mem.trim(u8, p.src[start..p.pos], " \t\r\n");
            const left = std.mem.trim(u8, before[0 .. before.len - 2], " \t\r\n");
            const several = std.mem.indexOf(u8, left, "&&") != null or std.mem.indexOf(u8, left, "||") != null;
            const err = if (several)
                p.fail(p.pos, "`{s}` cannot follow `&&` or `||`, which join commands and calls; use an `if` around it", .{word})
            else
                p.fail(p.pos, "`{s}` cannot follow `&&` or `||`, which join commands and calls; write `if {s}{s} {{ ... }}`", .{ word, if (is_and) "" else "! ", left });
            diag.code = .jump_as_command;
            return err;
        }
        if (isKeyword(word) or !p.callAhead()) return null;
        const call_start = p.pos;
        const call = try p.parsePostfix();
        if (call.kind != .call) return p.fail(call_start, "after `&&` or `||` write a call such as `print(\"...\")`, or a command", .{});
        return boxStmt(.{ .span = p.span(call_start), .kind = .{ .expr = call } });
    }

    /// `stop_brace`: a standalone `{` ends the command (it opens a block).
    fn parseCommandList(p: *Parser, stop_brace: bool) ParseError!*ast.CommandList {
        const start = p.pos;
        const first = try p.parsePipeline(stop_brace);
        var rest: std.ArrayList(ast.Chain) = .empty;
        var background = false;
        while (true) {
            p.skipWs();
            if (p.startsWith("&&") or p.startsWith("||")) {
                const is_and = p.peekc() == '&';
                p.pos += 2;
                p.skipNewlines();
                if (try p.chainTail(start, is_and)) |tail| {
                    rest.append(mem.gpa, .{ .and_ = is_and, .p = .{ .span = tail.span, .cmds = &.{} }, .stmt = tail }) catch oom();
                    // A jump ends the list; a call may be followed by more.
                    if (tail.kind != .expr) break;
                    continue;
                }
                try p.noLoneBlock();
                const pl = try p.parsePipeline(stop_brace);
                rest.append(mem.gpa, .{ .and_ = is_and, .p = pl }) catch oom();
            } else if (p.peekc() == '&' and p.at(1) != '>' and p.at(1) != '&') {
                p.pos += 1;
                background = true;
                break;
            } else break;
        }
        const cl = mem.gpa.create(ast.CommandList) catch oom();
        cl.* = .{ .span = p.span(start), .first = first, .rest = rest.items, .background = background };
        if (record) |r| r.commands.append(mem.gpa, cl.span) catch oom();
        return cl;
    }

    fn parsePipeline(p: *Parser, stop_brace: bool) ParseError!ast.Pipeline {
        p.skipWs();
        const start = p.pos;
        var negate = false;
        if (p.peekc() == '!' and (p.at(1) == ' ' or p.at(1) == '\t')) {
            negate = true;
            p.pos += 1;
            p.skipWs();
        }
        var cmds: std.ArrayList(ast.Command) = .empty;
        while (true) {
            cmds.append(mem.gpa, try p.parseCommand(stop_brace)) catch oom();
            p.skipWs();
            if (p.peekc() == '|' and p.at(1) != '|' and p.at(1) != '>') {
                p.pos += 1;
                p.skipNewlines();
                // `cmd | while read x` from bash.
                if (p.peekIdent()) |word| {
                    const blocks = std.mem.eql(u8, word, "while") or std.mem.eql(u8, word, "for") or std.mem.eql(u8, word, "if");
                    if (blocks and (p.at(word.len) == ' ' or p.at(word.len) == '(')) {
                        return p.fail(p.pos, "`{s}` cannot be part of a pipeline; to loop over lines write `for (line in @(cmd)) {{ }}`", .{word});
                    }
                }
            } else break;
        }
        if (record) |r| r.commands.append(mem.gpa, p.span(start)) catch oom();
        return .{ .span = p.span(start), .cmds = cmds.items, .negate = negate };
    }

    /// The name when the text here starts `NAME=`.
    fn assignmentName(p: *Parser) ?[]const u8 {
        if (!isIdentStart(p.peekc())) return null;
        var e = p.pos;
        while (e < p.src.len and isIdentChar(p.src[e])) e += 1;
        return if (e < p.src.len and p.src[e] == '=') p.src[p.pos..e] else null;
    }

    fn parseAssignPrefix(p: *Parser, name: []const u8) ParseError!ast.Assign {
        const start = p.pos;
        p.pos += name.len + 1;
        if (isWordEnd(p.peekc())) return .{ .name = name, .value = .{ .span = p.span(start), .parts = &.{} } };
        const word = try p.parseWord();
        // The value is one string: never a glob.
        const parts = mem.gpa.dupe(ast.WordPart, word.parts) catch oom();
        for (parts) |*part| {
            if (part.* == .text) part.text.quoted = true;
        }
        return .{ .name = name, .value = .{ .span = word.span, .parts = parts } };
    }

    /// Is this `NAME=value ... command`, not a mistyped assignment?
    fn commandFollowsAssigns(p: *Parser) ParseError!bool {
        const save = p.pos;
        defer p.pos = save;
        while (p.assignmentName()) |name| {
            _ = try p.parseAssignPrefix(name);
            p.skipWs();
        }
        const c = p.peekc();
        return isIdentChar(c) or switch (c) {
            '/', '.', '~', '$', '"', '\'' => true,
            else => false,
        };
    }

    fn parseCommand(p: *Parser, stop_brace: bool) ParseError!ast.Command {
        p.skipWs();
        const start = p.pos;
        var assigns: std.ArrayList(ast.Assign) = .empty;
        while (p.assignmentName()) |name| {
            assigns.append(mem.gpa, try p.parseAssignPrefix(name)) catch oom();
            p.skipWs();
        }
        // With no command after them they are ordinary words.
        if (assigns.items.len > 0 and (p.atTerminator() or p.standaloneBrace('}') or p.peekc() == '<' or p.peekc() == '>')) {
            p.pos = start;
            assigns = .empty;
        }
        var words: std.ArrayList(ast.Word) = .empty;
        var redirs: std.ArrayList(ast.Redirect) = .empty;
        while (true) {
            p.skipWs();
            if (p.atTerminator()) break;
            if (p.standaloneBrace('}')) break;
            if (stop_brace and p.standaloneBrace('{')) break;
            if (try p.tryRedirect(&redirs)) continue;
            words.append(mem.gpa, try p.parseWord()) catch oom();
        }
        if (words.items.len == 0 and redirs.items.len == 0) {
            if (p.eof()) return p.fail(p.pos, "unexpected end of input, expected a command", .{});
            return p.fail(p.pos, "expected a command", .{});
        }
        if (words.items.len > 0 and isSourceWord(words.items[0])) p.sourced = true;
        return .{ .span = p.span(start), .words = words.items, .redirs = redirs.items, .assigns = assigns.items };
    }

    fn tryRedirect(p: *Parser, out: *std.ArrayList(ast.Redirect)) ParseError!bool {
        const start = p.pos;
        var kind: ast.RedirKind = undefined;
        var len: usize = 0;
        var needs_target = true;
        // A number written against `<` or `>` is a file descriptor, as in sh. dksh
        // redirects only 0, 1 and 2; anything else would silently become a word.
        var digits = p.pos;
        while (digits < p.src.len and std.ascii.isDigit(p.src[digits])) digits += 1;
        if (digits > p.pos and digits < p.src.len and (p.src[digits] == '<' or p.src[digits] == '>')) {
            const fd = p.src[p.pos..digits];
            const output = p.src[digits] == '>';
            const known = if (output) std.mem.eql(u8, fd, "1") or std.mem.eql(u8, fd, "2") else std.mem.eql(u8, fd, "0");
            if (!known) return p.fail(p.pos, "dksh cannot redirect file descriptor {s} with `{c}`: only `<`, `>`, `2>` and `2>&1` exist; to pass {s} as a word, put a space before `{c}`", .{ fd, p.src[digits], fd, p.src[digits] });
            // `0<` is `<`.
            if (!output) p.pos = digits;
        }
        if (p.startsWith("2>&1")) {
            kind = .err_to_out;
            len = 4;
            needs_target = false;
        } else if (p.startsWith("2>>")) {
            kind = .err_append;
            len = 3;
        } else if (p.startsWith("2>")) {
            kind = .err;
            len = 2;
        } else if (p.startsWith("&>>")) {
            kind = .both_append;
            len = 3;
        } else if (p.startsWith("&>")) {
            kind = .both;
            len = 2;
        } else if (p.startsWith("1>>")) {
            kind = .append;
            len = 3;
        } else if (p.startsWith("1>")) {
            kind = .out;
            len = 2;
        } else if (p.startsWith(">>")) {
            kind = .append;
            len = 2;
        } else if (p.startsWith(">")) {
            kind = .out;
            len = 1;
        } else if (p.startsWith("<<<")) {
            kind = .here_string;
            len = 3;
        } else if (p.startsWith("<<")) {
            return p.fail(p.pos, "dksh has no here-documents", .{});
        } else if (p.startsWith("<")) {
            kind = .in;
            len = 1;
        } else return false;
        // What sh writes right after the operator, and dksh does not have.
        const next = p.at(len);
        if (!needs_target) {
            if (std.ascii.isDigit(next) or next == '-') return p.fail(p.pos, "dksh copies one file descriptor onto another only as `2>&1`", .{});
        } else if (next == '&' and kind != .here_string) {
            return p.fail(p.pos, "dksh copies one file descriptor onto another only as `2>&1`; `>&2`, `>&3`, `<&0` and `3>&-` do not exist (to write to standard error use `printErr(\"message\")`)", .{});
        } else if (next == '|' and (kind == .out or kind == .err)) {
            return p.fail(p.pos, "dksh has no `>|`: `>` already replaces what is in the file", .{});
        } else if (next == '>' and kind == .in) {
            return p.fail(p.pos, "dksh has no `<>` (open for reading and writing): read with `<`, write with `>` or `>>`", .{});
        }
        p.pos += len;
        var target: ?ast.Word = null;
        if (needs_target) {
            p.skipWs();
            if (p.atTerminator() or p.peekc() == '<' or p.peekc() == '>') return p.fail(p.pos, "expected a file name after the redirection", .{});
            target = try p.parseWord();
        }
        out.append(mem.gpa, .{ .kind = kind, .target = target, .span = p.span(start) }) catch oom();
        return true;
    }

    pub fn isSourceWord(w: ast.Word) bool {
        if (w.parts.len != 1 or w.parts[0] != .text) return false;
        const t = w.parts[0].text.s;
        return std.mem.eql(u8, t, "source") or std.mem.eql(u8, t, ".");
    }

    fn isWordEnd(c: u8) bool {
        return switch (c) {
            0, ' ', '\t', '\n', '\r', '|', '&', ';', '<', '>', ')' => true,
            else => false,
        };
    }

    fn parseWord(p: *Parser) ParseError!ast.Word {
        const start = p.pos;
        var parts: std.ArrayList(ast.WordPart) = .empty;
        var lit: std.ArrayList(u8) = .empty;

        // Flush accumulated unquoted text.
        const Flush = struct {
            fn run(l: *std.ArrayList(u8), ps: *std.ArrayList(ast.WordPart)) void {
                if (l.items.len > 0) {
                    ps.append(mem.gpa, .{ .text = .{ .s = l.items, .quoted = false } }) catch oom();
                    l.* = .empty;
                }
            }
        };

        while (p.pos < p.src.len) {
            const c = p.src[p.pos];
            if (isWordEnd(c)) break;
            switch (c) {
                '\\' => {
                    if (p.at(1) == '\n') {
                        p.pos += 2;
                        continue;
                    }
                    if (p.pos + 1 >= p.src.len) return p.fail(p.pos, "unexpected end of input after '\\'", .{});
                    Flush.run(&lit, &parts);
                    parts.append(mem.gpa, .{ .text = .{ .s = mem.dupe(p.src[p.pos + 1 .. p.pos + 2]), .quoted = true } }) catch oom();
                    p.pos += 2;
                },
                '\'' => {
                    Flush.run(&lit, &parts);
                    const s = p.pos + 1;
                    var e = s;
                    while (e < p.src.len and p.src[e] != '\'') e += 1;
                    if (e >= p.src.len) return p.fail(p.src.len, "unterminated single-quoted string", .{});
                    parts.append(mem.gpa, .{ .text = .{ .s = p.src[s..e], .quoted = true } }) catch oom();
                    p.pos = e + 1;
                },
                '"' => {
                    Flush.run(&lit, &parts);
                    p.pos += 1;
                    const sp = try p.parseDqParts('"', 0);
                    for (sp) |part| switch (part) {
                        .lit => |s| parts.append(mem.gpa, .{ .text = .{ .s = s, .quoted = true } }) catch oom(),
                        .expr => |e| parts.append(mem.gpa, .{ .expr = e }) catch oom(),
                    };
                    // `""` must still produce an (empty) argument.
                    if (sp.len == 0) parts.append(mem.gpa, .{ .text = .{ .s = "", .quoted = true } }) catch oom();
                },
                '$' => {
                    const n = p.at(1);
                    if (n == '(') {
                        Flush.run(&lit, &parts);
                        p.pos += 2;
                        switch (try p.parseSubstitution()) {
                            .chain => |e| parts.append(mem.gpa, .{ .expr = e }) catch oom(),
                            .list => |list| parts.append(mem.gpa, .{ .cmd_sub = .{ .list = list, .lines = false } }) catch oom(),
                        }
                    } else if (n == '{') {
                        Flush.run(&lit, &parts);
                        p.pos += 2;
                        const e = try p.parseInterp();
                        parts.append(mem.gpa, .{ .expr = e }) catch oom();
                    } else if (isIdentStart(n)) {
                        Flush.run(&lit, &parts);
                        p.pos += 1;
                        const name = p.readIdent().?;
                        var fields: std.ArrayList([]const u8) = .empty;
                        // `$obj.field`: only a field when the value turns out to be a map or object.
                        while (p.peekc() == '.' and isIdentStart(p.at(1))) {
                            p.pos += 1;
                            fields.append(mem.gpa, p.readIdent().?) catch oom();
                        }
                        parts.append(mem.gpa, .{ .var_ = .{ .name = name, .fields = fields.items } }) catch oom();
                    } else {
                        lit.append(mem.gpa, '$') catch oom();
                        p.pos += 1;
                    }
                },
                '@' => {
                    const n = p.at(1);
                    if (n == '(' and p.pos == start) {
                        p.pos += 2;
                        const list = try p.parseSubCommand();
                        parts.append(mem.gpa, .{ .cmd_sub = .{ .list = list, .lines = true } }) catch oom();
                    } else if (isIdentStart(n) and p.pos == start) {
                        p.pos += 1;
                        const e_start = p.pos;
                        const name = p.readIdent().?;
                        var e = p.newExpr(e_start, .{ .ident = name });
                        while (p.peekc() == '.' and isIdentStart(p.at(1))) {
                            p.pos += 1;
                            const f = p.readIdent().?;
                            e = p.newExpr(e_start, .{ .member = .{ .obj = e, .name = f } });
                        }
                        parts.append(mem.gpa, .{ .splice = e }) catch oom();
                    } else {
                        lit.append(mem.gpa, '@') catch oom();
                        p.pos += 1;
                    }
                },
                '~' => {
                    if (p.pos == start) {
                        p.pos += 1;
                        const s = p.pos;
                        // bash's ~+ and ~- (this and the previous directory) are not dksh: say so, rather than
                        // reading `~` as the home directory with a stray `+` or `-` after it.
                        const edge = p.pos + 1 >= p.src.len or p.src[p.pos + 1] == '/' or p.src[p.pos + 1] == ' ' or p.src[p.pos + 1] == '\n' or p.src[p.pos + 1] == '\t';
                        if (p.pos < p.src.len and (p.src[p.pos] == '+' or p.src[p.pos] == '-') and edge)
                            return p.fail(start, "`~+` and `~-` are bash; the current directory is `cwd()` (or the command `pwd`) and the previous one is `env.OLDPWD` (`cd -` goes back)", .{});
                        while (p.pos < p.src.len and (isIdentChar(p.src[p.pos]) or p.src[p.pos] == '-' or p.src[p.pos] == '.')) p.pos += 1;
                        parts.append(mem.gpa, .{ .tilde = p.src[s..p.pos] }) catch oom();
                    } else {
                        lit.append(mem.gpa, '~') catch oom();
                        p.pos += 1;
                    }
                },
                else => {
                    lit.append(mem.gpa, c) catch oom();
                    p.pos += 1;
                },
            }
        }
        Flush.run(&lit, &parts);
        return .{ .span = p.span(start), .parts = parts.items };
    }

    /// After `$(` or `@(`: a command list, then `)`.
    fn parseSubCommand(p: *Parser) ParseError!*ast.CommandList {
        try p.enter();
        defer p.deep -= 1;
        p.skipNewlines();
        const list = try p.parseCommandList(false);
        try p.endSubCommand();
        return list;
    }

    fn endSubCommand(p: *Parser) ParseError!void {
        const before = p.pos;
        p.skipNewlines();
        if (p.peekc() != ')') {
            if (p.eof()) return p.fail(p.pos, "unterminated `$(`: expected ')'", .{});
            // `$(a; b)` or two lines: it holds one command, or a list joined by |, && or ||.
            if (p.peekc() == ';' or p.pos > before) {
                const err = p.fail(p.pos, "`$( )` holds one command, or commands joined by `|`, `&&` or `||`, not several statements; put them in a function and write `$(name)`", .{});
                diag.code = .substitution_statements;
                return err;
            }
            return p.fail(p.pos, "expected ')' to end the command substitution", .{});
        }
        p.pos += 1;
    }

    /// After `${`: an expression, then `}`.
    fn parseInterp(p: *Parser) ParseError!*Expr {
        // `${#x}` is bash for a length; here `#` would start a comment.
        if (p.peekc() == '#') return p.fail(p.pos, "`#` starts a comment, so nothing is left inside `${{ }}`", .{});
        p.nest += 1;
        defer p.dec();
        var e = try p.parseExpr();
        p.skipWs();
        // The expression has taken every `:` of its own.
        if (p.peekc() == ':') e = try p.parseFormat(e);
        if (p.peekc() != '}') {
            if (p.eof()) return p.fail(p.pos, "unterminated `${{`: expected '}}'", .{});
            return p.fail(p.pos, "expected '}}' to end the interpolation", .{});
        }
        p.pos += 1;
        return e;
    }

    /// `:spec` after the expression of `${ }`.
    fn parseFormat(p: *Parser, e: *Expr) ParseError!*Expr {
        const colon = p.pos;
        p.pos += 1;
        const start = p.pos;
        while (p.pos < p.src.len and std.mem.indexOfScalar(u8, "}\n\"", p.src[p.pos]) == null) p.pos += 1;
        const text = p.src[start..p.pos];
        const spec = switch (format.parse(text)) {
            .ok => |f| f,
            .bad => |why| return p.fail(colon, "bad format `:{s}`: {s}", .{ text, why }),
        };
        // A literal's type is known now.
        const kind: ?format.Kind = switch (e.kind) {
            .int => .int,
            .float => .float,
            .str => .string,
            .bool_, .null_, .array, .map => .other,
            else => null,
        };
        if (kind) |k| {
            if (format.misfit(spec, k)) |why| return p.fail(colon, "format `:{s}` {s}", .{ text, why });
        }
        const node = mem.gpa.create(ast.Formatted) catch oom();
        node.* = .{ .value = e, .format = spec };
        return p.newExpr(start, .{ .formatted = node });
    }

    /// Parse the inside of a double-quoted string up to the closing quote.
    /// `triple` is 3 for `"""` strings, in which case `indent` is stripped from
    /// every line start.
    fn parseDqParts(p: *Parser, quote: u8, indent: usize) ParseError![]const ast.StrPart {
        const triple = indent != std.math.maxInt(usize) and quote == '"' and false;
        _ = triple;
        return p.parseDqPartsEx(false, indent);
    }

    fn parseDqPartsEx(p: *Parser, triple: bool, indent: usize) ParseError![]const ast.StrPart {
        var parts: std.ArrayList(ast.StrPart) = .empty;
        var lit: std.ArrayList(u8) = .empty;
        const open = p.pos;
        var line_start = triple;
        while (true) {
            if (p.pos >= p.src.len) return p.unfinished(open, "unterminated string");
            if (line_start) {
                var k: usize = 0;
                while (k < indent and p.pos < p.src.len and (p.src[p.pos] == ' ' or p.src[p.pos] == '\t')) : (k += 1) p.pos += 1;
                line_start = false;
                continue;
            }
            const c = p.src[p.pos];
            if (triple) {
                if (c == '"' and p.at(1) == '"' and p.at(2) == '"') {
                    p.pos += 3;
                    break;
                }
            } else if (c == '"') {
                p.pos += 1;
                break;
            }
            switch (c) {
                '\\' => {
                    const n = p.at(1);
                    p.pos += 2;
                    switch (n) {
                        'n' => lit.append(mem.gpa, '\n') catch oom(),
                        't' => lit.append(mem.gpa, '\t') catch oom(),
                        'r' => lit.append(mem.gpa, '\r') catch oom(),
                        '0' => {
                            // \0 and up to three more octal digits, as `echo -e` reads it: `\033` is ESC.
                            var v: u16 = 0;
                            var k: usize = 0;
                            while (k < 3 and p.peekc() >= '0' and p.peekc() <= '7') : (k += 1) {
                                v = v * 8 + (p.peekc() - '0');
                                p.pos += 1;
                            }
                            if (v > 0x7F) return p.failEscape(p.pos - 2 - k, "`\\0{o}` is above 0177, which is not valid UTF-8 by itself; write the character as `\\u{{{x}}}`", .{ v, v });
                            lit.append(mem.gpa, @intCast(v)) catch oom();
                        },
                        '\\' => lit.append(mem.gpa, '\\') catch oom(),
                        '"' => lit.append(mem.gpa, '"') catch oom(),
                        '$' => lit.append(mem.gpa, '$') catch oom(),
                        'e' => lit.append(mem.gpa, 27) catch oom(),
                        'u' => {
                            if (p.peekc() != '{') return p.failEscape(p.pos - 2, "expected `{{` after `\\u`, as in `\\u{{e9}}`", .{});
                            p.pos += 1;
                            const s = p.pos;
                            while (p.pos < p.src.len and p.src[p.pos] != '}') p.pos += 1;
                            const cp = std.fmt.parseInt(u21, p.src[s..p.pos], 16) catch return p.failEscape(s, "invalid unicode escape; write hex digits, as in `\\u{{e9}}`", .{});
                            p.pos += 1;
                            var buf: [4]u8 = undefined;
                            const n8 = std.unicode.utf8Encode(cp, &buf) catch return p.failEscape(s, "invalid unicode code point; it must be at most 10FFFF and not a surrogate (D800 to DFFF)", .{});
                            lit.appendSlice(mem.gpa, buf[0..n8]) catch oom();
                        },
                        'x' => {
                            // \xHH: two hex digits, an ASCII byte only (a lone byte above 0x7F is not UTF-8)
                            const h1 = std.fmt.charToDigit(p.peekc(), 16) catch return p.failEscape(p.pos - 2, "`\\x` needs two hex digits, as in `\\x41`", .{});
                            const h2 = std.fmt.charToDigit(p.at(1), 16) catch return p.failEscape(p.pos - 2, "`\\x{c}` needs a second hex digit, as in `\\x41`", .{p.peekc()});
                            const v: u8 = h1 * 16 + h2;
                            if (v > 0x7F) return p.failEscape(p.pos - 2, "`\\x{c}{c}` is a byte above 0x7F, which is not valid UTF-8 by itself; write the character as `\\u{{{x}}}`", .{ p.peekc(), p.at(1), v });
                            p.pos += 2;
                            lit.append(mem.gpa, v) catch oom();
                        },
                        '\n' => {},
                        else => return p.failEscape(p.pos - 2, "unknown escape `\\{c}`; the escapes are \\n \\t \\r \\0 \\e \\\\ \\\" \\$ \\xHH and \\u{{...}}", .{n}),
                    }
                },
                '$' => {
                    const n = p.at(1);
                    if (n == '{') {
                        if (lit.items.len > 0) parts.append(mem.gpa, .{ .lit = lit.items }) catch oom();
                        lit = .empty;
                        p.pos += 2;
                        parts.append(mem.gpa, .{ .expr = try p.parseInterp() }) catch oom();
                    } else if (n == '(') {
                        if (lit.items.len > 0) parts.append(mem.gpa, .{ .lit = lit.items }) catch oom();
                        lit = .empty;
                        const s = p.pos;
                        p.pos += 2;
                        const list = try p.parseSubCommand();
                        parts.append(mem.gpa, .{ .expr = p.newExpr(s, .{ .cmd_sub = .{ .list = list, .lines = false } }) }) catch oom();
                    } else if (isIdentStart(n)) {
                        if (lit.items.len > 0) parts.append(mem.gpa, .{ .lit = lit.items }) catch oom();
                        lit = .empty;
                        const s = p.pos;
                        p.pos += 1;
                        const name = p.readIdent().?;
                        parts.append(mem.gpa, .{ .expr = p.newExpr(s, .{ .ident = name }) }) catch oom();
                    } else {
                        lit.append(mem.gpa, '$') catch oom();
                        p.pos += 1;
                    }
                },
                '\n' => {
                    lit.append(mem.gpa, '\n') catch oom();
                    p.pos += 1;
                    line_start = triple;
                },
                else => {
                    lit.append(mem.gpa, c) catch oom();
                    p.pos += 1;
                },
            }
        }
        if (lit.items.len > 0) parts.append(mem.gpa, .{ .lit = lit.items }) catch oom();
        return parts.items;
    }

    // --------------------------------------------------------- expressions

    pub fn parseExpr(p: *Parser) ParseError!*Expr {
        return p.parseTernary();
    }

    /// Value pipe: `x |> f(a)` is `f(x, a)` and `x |> f` is `f(x)`. It runs
    /// in-process (no fork) and leaves the byte-stream `|` alone. A chain may
    /// continue on the next line when that line starts with `|>`.
    fn parsePipeTail(p: *Parser, start: usize, first: *Expr) ParseError!*Expr {
        const e = try p.pipeTail(start, first, false);
        try p.needsOutput(e);
        return e;
    }

    /// The `|>` parts of a chain that is a statement or inside `$( )`, where a
    /// program may follow `|>` as it would be typed.
    fn parseChain(p: *Parser, start: usize, first: *Expr) ParseError!*Expr {
        return p.pipeTail(start, first, true);
    }

    const Ahead = enum { no, words, name };

    /// Is a program written here: `rm`, `rm -f`, `apt-get`, `./tool`?
    /// Blanks, then what can only be the argument of a command: a word, a
    /// string or an option. Nothing an expression could go on with.
    fn argumentFollows(p: *Parser, from: usize) bool {
        var q = from;
        while (q < p.src.len and (p.src[q] == ' ' or p.src[q] == '\t')) q += 1;
        if (q == from or q >= p.src.len) return false;
        const c = p.src[q];
        if (c == '"' or c == '\'' or c == '$') return true;
        // `-x` and `--long`; `-1` is left as a subtraction.
        if (c == '-') return q + 2 < p.src.len and (std.ascii.isAlphabetic(p.src[q + 1]) or (p.src[q + 1] == '-' and std.ascii.isAlphabetic(p.src[q + 2])));
        if (!isIdentStart(c)) return false;
        var end = q;
        while (end < p.src.len and isIdentChar(p.src[end])) end += 1;
        return !isKeyword(p.src[q..end]) and !std.mem.eql(u8, p.src[q..end], "in") and !std.mem.eql(u8, p.src[q..end], "orelse");
    }

    fn programAhead(p: *Parser) Ahead {
        if (p.startsWith("./") or p.startsWith("../") or p.peekc() == '/') return .words;
        const id = p.peekIdent() orelse return .no;
        if (structured.isStage(id) or isKeyword(id)) return .no;
        // `|> grep x` runs grep even when `grep` is also a function's name.
        if (p.isDeclared(id) and !p.argumentFollows(p.pos + id.len)) return .no;
        var i = p.pos + id.len;
        // A built-in function of that name is meant, not a program.
        const lone: Ahead = if (builtins.find(id) != null or builtins.findGroup(id) != null or builtins.renamed(id) != null or builtins.removed(id) != null) .no else .name;
        if (i >= p.src.len) return lone;
        const next = p.src[i];
        if (next == '(' or next == '[') return .no;
        if (next == '.' and i + 1 < p.src.len and isIdentStart(p.src[i + 1])) return .no;
        const spaced = next == ' ' or next == '\t';
        while (i < p.src.len and (p.src[i] == ' ' or p.src[i] == '\t' or p.src[i] == '\r')) i += 1;
        if (i >= p.src.len or std.mem.indexOfScalar(u8, "\n;)}],|>#?:&", p.src[i]) != null) return lone;
        return if (spaced or next == '-' or next == '+') .words else .no;
    }

    fn pipeTail(p: *Parser, start: usize, first: *Expr, programs: bool) ParseError!*Expr {
        var lhs = first;
        while (true) {
            const save = p.pos;
            p.skipNewlines();
            if (!p.startsWith("|>")) {
                p.pos = save;
                break;
            }
            try p.link();
            // What came before now gives items, so it cannot go to a file.
            try p.needsOutput(lhs);
            p.pos += 2;
            p.skipNewlines();
            if (p.eof()) return p.fail(p.pos, "unexpected end of input after `|>`", .{});
            // `|> command prog args` runs a program, fed with the items.
            if (p.peekIdent()) |id| {
                const after = p.kwFollowedBy(id.len);
                // The prefix needs a program after it, so that a blank at the
                // end of `|> command ` does not change what it says.
                if (std.mem.eql(u8, id, "command") and (after == ' ' or after == '\t') and !p.statementEndsAt(p.pos + id.len)) {
                    const cmd_start = p.pos;
                    const first_pipeline = try p.parsePipeline(false);
                    const cl = mem.gpa.create(ast.CommandList) catch oom();
                    cl.* = .{ .span = p.span(cmd_start), .first = first_pipeline, .rest = &.{}, .background = false };
                    lhs = try p.commandSource(cl, lhs);
                    continue;
                }
            }
            if (programs) {
                const kind = p.programAhead();
                if (kind != .no) {
                    const name = p.peekIdent();
                    const cmd_start = p.pos;
                    const first_pipeline = try p.parsePipeline(false);
                    const cl = mem.gpa.create(ast.CommandList) catch oom();
                    cl.* = .{ .span = p.span(cmd_start), .first = first_pipeline, .rest = &.{}, .background = false };
                    const src = try p.commandSource(cl, lhs);
                    // A lone name may be a function declared further down.
                    if (kind == .name) {
                        const e = p.newExpr(start, .{ .pipe_name = .{ .name = name.?, .source = src } });
                        lhs = e;
                    } else lhs = src;
                    continue;
                }
            }
            const saved = p.stage_call;
            p.stage_call = true;
            const rhs = try p.parsePostfix();
            p.stage_call = saved;
            var callee = rhs;
            var rest: []const *Expr = &.{};
            if (rhs.kind == .call) {
                callee = rhs.kind.call.callee;
                rest = rhs.kind.call.args;
            }
            if (callee.kind == .ident and structured.isStage(callee.kind.ident)) {
                lhs = p.newExpr(start, .{ .stage = .{ .input = lhs, .name = callee.kind.ident, .args = rest } });
                continue;
            }
            var args: std.ArrayList(*Expr) = .empty;
            args.append(mem.gpa, lhs) catch oom();
            args.appendSlice(mem.gpa, rest) catch oom();
            lhs = p.newExpr(start, .{ .call = .{ .callee = callee, .args = args.items } });
        }
        return lhs;
    }

    /// An argument of a call after `|>`. One that uses `.field` becomes a
    /// function of the item.
    /// At `name:` in an argument list: the name and where the value starts.
    fn namedArgAhead(p: *Parser) ?struct { name: []const u8, value_at: usize } {
        var i = p.pos;
        if (i >= p.src.len or !(std.ascii.isAlphabetic(p.src[i]) or p.src[i] == '_')) return null;
        while (i < p.src.len and (std.ascii.isAlphanumeric(p.src[i]) or p.src[i] == '_')) i += 1;
        var j = i;
        while (j < p.src.len and (p.src[j] == ' ' or p.src[j] == '\t')) j += 1;
        if (j < p.src.len and p.src[j] == ':' and (j + 1 >= p.src.len or p.src[j + 1] != ':'))
            return .{ .name = p.src[p.pos..i], .value_at = j + 1 };
        return null;
    }

    /// One argument of a call: `name: value`, or a value.
    fn parseCallArg(p: *Parser, field_arg: bool) ParseError!*Expr {
        if (p.namedArgAhead()) |n| {
            const from = p.pos;
            p.pos = n.value_at;
            p.skipWs();
            const v = try p.parseExpr();
            return p.newExpr(from, .{ .named = .{ .name = n.name, .value = v } });
        }
        return if (field_arg) try p.parseStageArg() else try p.parseExpr();
    }

    fn parseStageArg(p: *Parser) ParseError!*Expr {
        const start = p.pos;
        const saved_arg = p.field_arg;
        const saved_saw = p.saw_field;
        p.field_arg = true;
        p.saw_field = false;
        const saved_fields = p.item_fields;
        p.item_fields = .empty;
        const saved_paths = p.item_paths;
        p.item_paths = .empty;
        p.pushScope();
        p.declare(structured.item_name);
        const value = try p.parseExpr();
        p.popScope();
        const used = p.saw_field;
        const fields = p.item_fields.items;
        p.item_fields = saved_fields;
        const paths = p.item_paths.items;
        p.item_paths = saved_paths;
        p.field_arg = saved_arg;
        p.saw_field = saved_saw;
        if (!used) return value;
        const params = mem.gpa.alloc(ast.Param, 1) catch oom();
        params[0] = .{ .name = structured.item_name, .default = null };
        const body = mem.gpa.alloc(Stmt, 1) catch oom();
        body[0] = .{ .span = value.span, .kind = .{ .return_ = value } };
        const d = mem.gpa.create(ast.FnDecl) catch oom();
        d.* = .{ .span = p.span(start), .name = "", .params = params, .body = body, .item_fields = fields, .item_paths = paths };
        return p.newExpr(start, .{ .fn_ = d });
    }

    fn parseTernary(p: *Parser) ParseError!*Expr {
        try p.enter();
        defer p.deep -= 1;
        const start = p.pos;
        const c = try p.parsePipeTail(start, try p.parseBinary(0));
        p.skipWs();
        if (p.peekc() == '?') {
            p.pos += 1;
            const a = try p.parseTernary();
            p.skipWs();
            if (p.peekc() != ':') return p.fail(p.pos, "expected ':' in conditional expression", .{});
            p.pos += 1;
            const b = try p.parseTernary();
            return p.newExpr(start, .{ .ternary = .{ .c = c, .a = a, .b = b } });
        }
        return c;
    }

    const OpInfo = struct { op: ast.BinOp, len: usize, prec: u8 };

    fn peekBinOp(p: *Parser) ?OpInfo {
        p.skipWs();
        const c = p.peekc();
        const c1 = p.at(1);
        // Precedence follows Zig: `&` `^` `|` and `orelse` share one level,
        // left to right, tighter than comparisons.
        return switch (c) {
            '|' => if (c1 == '|') .{ .op = .or_, .len = 2, .prec = 1 } else if (c1 == '>' or c1 == '=') null else .{ .op = .bit_or, .len = 1, .prec = 5 },
            '&' => if (c1 == '&') .{ .op = .and_, .len = 2, .prec = 2 } else if (c1 == '=' or c1 == '>') null else .{ .op = .bit_and, .len = 1, .prec = 5 },
            '^' => if (c1 == '=') null else .{ .op = .bit_xor, .len = 1, .prec = 5 },
            '=' => if (c1 == '=') .{ .op = .eq, .len = 2, .prec = 3 } else if (c1 == '~') .{ .op = .match, .len = 2, .prec = 3 } else null,
            '!' => if (c1 == '=') .{ .op = .ne, .len = 2, .prec = 3 } else if (c1 == '~') .{ .op = .nomatch, .len = 2, .prec = 3 } else null,
            '<' => if (c1 == '<') (if (p.at(2) == '=') null else .{ .op = .shl, .len = 2, .prec = 7 }) else if (c1 == '=') .{ .op = .le, .len = 2, .prec = 4 } else .{ .op = .lt, .len = 1, .prec = 4 },
            '>' => if (c1 == '>') (if (p.at(2) == '=') null else .{ .op = .shr, .len = 2, .prec = 7 }) else if (c1 == '=') .{ .op = .ge, .len = 2, .prec = 4 } else .{ .op = .gt, .len = 1, .prec = 4 },
            '+' => if (c1 == '=' or c1 == '+') null else .{ .op = .add, .len = 1, .prec = 8 },
            '-' => if (c1 == '=' or c1 == '-') null else .{ .op = .sub, .len = 1, .prec = 8 },
            '*' => if (c1 == '=') null else .{ .op = .mul, .len = 1, .prec = 9 },
            '/' => if (c1 == '=') null else .{ .op = .div, .len = 1, .prec = 9 },
            '%' => if (c1 == '=') null else .{ .op = .mod, .len = 1, .prec = 9 },
            'i' => if (c1 == 'n' and !isIdentChar(p.at(2))) .{ .op = .in, .len = 2, .prec = 4 } else null,
            'o' => if (p.startsWith("orelse") and !isIdentChar(p.at(6))) .{ .op = .orelse_, .len = 6, .prec = 5 } else null,
            else => null,
        };
    }

    fn parseBinary(p: *Parser, min_prec: u8) ParseError!*Expr {
        const start = p.pos;
        var lhs = try p.parseUnary();
        while (true) {
            const info = p.peekBinOp() orelse break;
            if (info.prec < min_prec or info.prec == 0) break;
            try p.link();
            p.pos += info.len;
            p.skipWs();
            if (p.eof()) return p.fail(p.pos, "unexpected end of input after operator", .{});
            const rhs = try p.parseBinary(info.prec + 1);
            lhs = p.newExpr(start, .{ .binary = .{ .op = info.op, .l = lhs, .r = rhs } });
        }
        return lhs;
    }

    fn parseUnary(p: *Parser) ParseError!*Expr {
        try p.enter();
        defer p.deep -= 1;
        p.skipWs();
        const start = p.pos;
        if (p.peekc() == '~') {
            p.pos += 1;
            const e = try p.parseUnary();
            return p.newExpr(start, .{ .unary = .{ .op = .bit_not, .e = e } });
        }
        if (p.peekc() == '!' and p.at(1) != '=') {
            p.pos += 1;
            const e = try p.parseUnary();
            return p.newExpr(start, .{ .unary = .{ .op = .not, .e = e } });
        }
        if (p.peekc() == '-') {
            p.pos += 1;
            // The smallest int has no positive twin to negate: `-9223372036854775808` is one literal.
            const min_text = "9223372036854775808";
            if (std.mem.startsWith(u8, p.src[p.pos..], min_text)) {
                const after = p.at(min_text.len);
                if (!(std.ascii.isAlphanumeric(after) or after == '_' or after == '.')) {
                    p.pos += min_text.len;
                    return p.newExpr(start, .{ .int = std.math.minInt(i64) });
                }
            }
            const e = try p.parseUnary();
            switch (e.kind) {
                .int => |v| return p.newExpr(start, .{ .int = -%v }),
                .float => |v| return p.newExpr(start, .{ .float = -v }),
                else => {},
            }
            return p.newExpr(start, .{ .unary = .{ .op = .neg, .e = e } });
        }
        return p.parsePostfix();
    }

    fn parsePostfix(p: *Parser) ParseError!*Expr {
        p.skipWs();
        const start = p.pos;
        // Only the first call of this expression is the one after `|>`.
        var stage_call = p.stage_call;
        p.stage_call = false;
        var e = try p.parsePrimary();
        while (true) {
            const c = p.peekc();
            if (c == '(' or c == '[' or c == '.') try p.link();
            if (c == '(') {
                p.pos += 1;
                p.nest += 1;
                // `where(items, .age > 30)` is `items |> where(.age > 30)`: a stage
                // called by name with the list first, unless the name is the program's own.
                const as_stage = !stage_call and e.kind == .ident and structured.isItemStage(e.kind.ident) and !p.isDeclared(e.kind.ident);
                var args: std.ArrayList(*Expr) = .empty;
                p.skipWs();
                while (p.peekc() != ')') {
                    if (p.eof()) return p.fail(p.pos, "unexpected end of input in argument list", .{});
                    const field_arg = stage_call or (as_stage and args.items.len > 0);
                    args.append(mem.gpa, try p.parseCallArg(field_arg)) catch oom();
                    p.skipWs();
                    if (p.peekc() == ',') {
                        p.pos += 1;
                        p.skipWs();
                    } else break;
                }
                p.dec();
                try p.expect(')');
                stage_call = false;
                if (as_stage and args.items.len > 0) {
                    e = p.newExpr(start, .{ .stage = .{ .input = args.items[0], .name = e.kind.ident, .args = args.items[1..] } });
                } else {
                    e = p.newExpr(start, .{ .call = .{ .callee = e, .args = args.items } });
                }
            } else if (c == '[') {
                p.pos += 1;
                p.nest += 1;
                p.skipWs();
                var lo: ?*Expr = null;
                if (!p.startsWith("..")) lo = try p.parseExpr();
                p.skipWs();
                if (p.startsWith("..")) {
                    p.pos += 2;
                    p.skipWs();
                    var hi: ?*Expr = null;
                    if (p.peekc() != ']') hi = try p.parseExpr();
                    if (lo == null and hi == null) return p.fail(p.pos, "a slice needs a start or an end", .{});
                    p.dec();
                    try p.expect(']');
                    e = p.newExpr(start, .{ .slice = .{ .obj = e, .lo = lo, .hi = hi } });
                } else {
                    p.dec();
                    try p.expect(']');
                    e = p.newExpr(start, .{ .index = .{ .obj = e, .idx = lo.? } });
                }
            } else if (c == '.' and isIdentStart(p.at(1))) {
                p.pos += 1;
                const name = p.readIdent().?;
                e = p.newExpr(start, .{ .member = .{ .obj = e, .name = name } });
            } else break;
        }
        return e;
    }

    fn parsePrimary(p: *Parser) ParseError!*Expr {
        p.skipWs();
        const start = p.pos;
        if (p.eof()) return p.fail(p.pos, "unexpected end of input, expected an expression", .{});
        const c = p.peekc();
        if (std.ascii.isDigit(c)) return p.parseNumber();
        switch (c) {
            '"' => {
                if (p.startsWith("\"\"\"")) return p.parseTripleString();
                p.pos += 1;
                const parts = try p.parseDqPartsEx(false, 0);
                return p.newExpr(start, .{ .str = parts });
            },
            '\'' => {
                p.pos += 1;
                const s = p.pos;
                while (p.pos < p.src.len and p.src[p.pos] != '\'') p.pos += 1;
                if (p.pos >= p.src.len) return p.unfinished(start, "unterminated single-quoted string");
                const text = p.src[s..p.pos];
                p.pos += 1;
                const parts = mem.gpa.alloc(ast.StrPart, 1) catch oom();
                parts[0] = .{ .lit = text };
                return p.newExpr(start, .{ .str = parts });
            },
            '(' => {
                if (!p.in_pattern and p.atArrowParams()) {
                    p.pushScope();
                    defer p.popScope();
                    const params = try p.parseParams();
                    for (params) |prm| p.declare(prm.name);
                    p.skipWs();
                    p.pos += 2; // `=>`
                    return p.parseArrowBody(start, params);
                }
                p.pos += 1;
                p.nest += 1;
                const e = try p.parseExpr();
                p.skipWs();
                p.dec();
                try p.expect(')');
                return e;
            },
            '[' => {
                p.pos += 1;
                p.nest += 1;
                var items: std.ArrayList(*Expr) = .empty;
                p.skipWs();
                while (p.peekc() != ']') {
                    if (p.eof()) return p.fail(p.pos, "unexpected end of input in array literal", .{});
                    items.append(mem.gpa, try p.parseExpr()) catch oom();
                    p.skipWs();
                    if (p.peekc() == ',') {
                        p.pos += 1;
                        p.skipWs();
                    } else break;
                }
                p.dec();
                try p.expect(']');
                return p.newExpr(start, .{ .array = items.items });
            },
            '{' => return p.parseMapLiteral(),
            '.' => if (isIdentStart(p.at(1))) {
                if (!p.field_arg) return p.fail(p.pos, "a leading '.' names a field only in the arguments of a stage after `|>`", .{});
                p.saw_field = true;
                var end = p.pos + 2;
                while (end < p.src.len and isIdentChar(p.src[end])) end += 1;
                p.item_fields.append(mem.gpa, p.src[p.pos + 1 .. end]) catch oom();
                // `.a.b` too, up to a method call.
                var deep = end;
                while (deep + 1 < p.src.len and p.src[deep] == '.' and isIdentStart(p.src[deep + 1])) {
                    var after = deep + 2;
                    while (after < p.src.len and isIdentChar(p.src[after])) after += 1;
                    if (after < p.src.len and p.src[after] == '(') break;
                    deep = after;
                }
                p.item_paths.append(mem.gpa, p.src[p.pos + 1 .. deep]) catch oom();
                // The postfix loop reads the `.name` itself.
                return p.newExpr(start, .{ .ident = structured.item_name });
            },
            '$' => {
                if (p.at(1) == '(') {
                    p.pos += 2;
                    switch (try p.parseSubstitution()) {
                        .chain => |e| return e,
                        .list => |list| return p.newExpr(start, .{ .cmd_sub = .{ .list = list, .lines = false } }),
                    }
                }
                return p.fail(p.pos, "unexpected '$' in expression", .{});
            },
            '@' => {
                if (p.at(1) == '(') {
                    p.pos += 2;
                    const list = try p.parseSubCommand();
                    return p.newExpr(start, .{ .cmd_sub = .{ .list = list, .lines = true } });
                }
                return p.fail(p.pos, "unexpected '@' in expression", .{});
            },
            else => {},
        }
        if (isIdentStart(c)) {
            const id = p.readIdent().?;
            if (std.mem.eql(u8, id, "true")) return p.newExpr(start, .{ .bool_ = true });
            if (std.mem.eql(u8, id, "false")) return p.newExpr(start, .{ .bool_ = false });
            if (std.mem.eql(u8, id, "null")) return p.newExpr(start, .{ .null_ = {} });
            if (std.mem.eql(u8, id, "fn") and p.peekc() == '(') {
                const d = try p.parseFnRest(start, "", false);
                return p.newExpr(start, .{ .fn_ = d });
            }
            if (std.mem.eql(u8, id, "capture") and p.peekc() == '(') {
                p.pos += 1;
                const list = try p.parseSubCommand();
                return p.newExpr(start, .{ .capture = list });
            }
            if (std.mem.eql(u8, id, "status") and p.peekc() == '(') {
                p.pos += 1;
                // `status()`: no command, the status of the last one.
                const save = p.pos;
                p.skipWs();
                if (p.peekc() == ')') {
                    p.pos += 1;
                    return p.newExpr(start, .{ .last_status = {} });
                }
                p.pos = save;
                const list = try p.parseSubCommand();
                return p.newExpr(start, .{ .status = list });
            }
            if (std.mem.eql(u8, id, "switch") and (p.peekc() == '(' or p.peekc() == ' ')) {
                p.pos = start;
                return p.parseSwitch();
            }
            if (std.mem.eql(u8, id, "subshell") and std.mem.indexOfScalar(u8, " \t\r\n{", p.peekc()) != null) {
                p.pos = start;
                return p.parseSubshellValue();
            }
            if (isKeyword(id)) {
                p.pos = start;
                return p.fail(start, "unexpected keyword `{s}` in expression", .{id});
            }
            const after_id = p.pos;
            p.skipWs();
            if (!p.in_pattern and p.startsWith("=>")) {
                p.pos += 2;
                p.pushScope();
                defer p.popScope();
                p.declare(id);
                const params = mem.gpa.alloc(ast.Param, 1) catch oom();
                params[0] = .{ .name = id, .default = null };
                return p.parseArrowBody(start, params);
            }
            p.pos = after_id;
            return p.newExpr(start, .{ .ident = id });
        }
        // `1 // text`: the first `/` was taken for a division.
        if (c == '/' and p.pos > 0 and p.src[p.pos - 1] == '/') try p.noSlashComment(p.pos - 1);
        return p.fail(p.pos, "unexpected '{c}', expected an expression", .{c});
    }

    /// At a `(`: does it open the parameter list of an arrow function? True
    /// when the matching `)` is followed by `=>`. The first tokens are checked
    /// before scanning, so ordinary parentheses cost nothing.
    fn atArrowParams(p: *Parser) bool {
        const save = p.pos;
        defer p.pos = save;
        p.pos += 1;
        p.skipNewlines();
        if (!p.startsWith("...") and p.peekc() != ')') {
            if (p.readIdent() == null) return false;
            p.skipNewlines();
            switch (p.peekc()) {
                ',', ')', '=' => {},
                else => return false,
            }
        }
        var depth: u32 = 1;
        while (p.pos < p.src.len) : (p.pos += 1) {
            switch (p.src[p.pos]) {
                '(', '[', '{' => depth += 1,
                ')', ']', '}' => {
                    depth -= 1;
                    if (depth == 0) break;
                },
                '"', '\'' => |q| {
                    p.pos += 1;
                    while (p.pos < p.src.len and p.src[p.pos] != q) : (p.pos += 1) {
                        if (q == '"' and p.src[p.pos] == '\\') p.pos += 1;
                    }
                    if (p.pos >= p.src.len) return false;
                },
                '#' => while (p.pos + 1 < p.src.len and p.src[p.pos + 1] != '\n') {
                    p.pos += 1;
                },
                else => {},
            }
        }
        if (p.pos >= p.src.len) return false;
        p.pos += 1;
        p.skipWs();
        return p.startsWith("=>");
    }

    /// At a `{` after `=>`: does it open a map? It does when it is empty or
    /// starts with a key and a colon (`{a: 1}`, `{"a": 1}`, `{1: 2}`); anything
    /// else is a block of statements. A block may start with a loop label
    /// (`{ outer: for ... }`), which is also a name and a colon.
    fn looksLikeMap(p: *Parser) bool {
        const save = p.pos;
        defer p.pos = save;
        p.pos += 1;
        p.skipNewlines();
        const c = p.peekc();
        if (c == '}') return true;
        if (isIdentStart(c)) {
            _ = p.readIdent();
            p.skipWs();
            if (p.peekc() != ':' or p.at(1) == ':') return false;
            p.pos += 1;
            p.skipWs();
            const next = p.peekIdent() orelse return true;
            return !(std.mem.eql(u8, next, "for") or std.mem.eql(u8, next, "while"));
        }
        if (c == '"' or c == '\'') {
            p.pos += 1;
            while (p.pos < p.src.len and p.src[p.pos] != c and p.src[p.pos] != '\n') : (p.pos += 1) {
                if (c == '"' and p.src[p.pos] == '\\') p.pos += 1;
            }
            if (p.pos >= p.src.len or p.src[p.pos] != c) return false;
            p.pos += 1;
            p.skipWs();
            return p.peekc() == ':';
        }
        if (std.ascii.isDigit(c) or c == '-') {
            p.pos += 1;
            while (p.pos < p.src.len and (std.ascii.isAlphanumeric(p.src[p.pos]) or p.src[p.pos] == '.' or p.src[p.pos] == '_')) p.pos += 1;
            p.skipWs();
            return p.peekc() == ':';
        }
        return false;
    }

    /// The body after `=>`: an expression, whose value the function returns, or
    /// a `{ }` block of statements (see `looksLikeMap`), which gives a value with
    /// `return` as any function does.
    fn parseArrowBody(p: *Parser, start: usize, params: []const ast.Param) ParseError!*Expr {
        p.skipNewlines();
        if (p.eof()) return p.fail(p.pos, "unexpected end of input after `=>`", .{});
        const body_start = p.pos;
        // A switch arm in the body cannot jump out to a loop around the arrow.
        const loops = p.loops;
        const labels = p.labels;
        p.loops = 0;
        p.labels = .empty;
        defer {
            p.loops = loops;
            p.labels = labels;
        }
        if (p.peekc() == '{' and !p.looksLikeMap()) {
            const saved_nest = p.nest;
            p.nest = 0;
            const outer = p.func;
            const outer_subshells = p.subshells;
            const in_defer = p.in_defer;
            const in_arrow = p.in_arrow_block;
            p.func = .{ .active = true };
            p.subshells = 0;
            p.in_defer = false;
            p.in_arrow_block = true;
            defer {
                p.nest = saved_nest;
                p.func = outer;
                p.subshells = outer_subshells;
                p.in_defer = in_defer;
                p.in_arrow_block = in_arrow;
            }
            const block = try p.parseBlock();
            if (p.func.yields) if (p.func.value_return) |where| return p.fail(where, "a producer cannot return a value; use `yield`, or `return` alone to end it", .{});
            const d = mem.gpa.create(ast.FnDecl) catch oom();
            d.* = .{ .span = p.span(start), .name = "", .params = params, .body = block, .is_producer = p.func.yields };
            return p.newExpr(start, .{ .fn_ = d });
        }
        const value = try p.parseExpr();
        const body = mem.gpa.alloc(Stmt, 1) catch oom();
        body[0] = .{ .span = p.span(body_start), .kind = .{ .return_ = value } };
        const d = mem.gpa.create(ast.FnDecl) catch oom();
        d.* = .{ .span = p.span(start), .name = "", .params = params, .body = body };
        return p.newExpr(start, .{ .fn_ = d });
    }

    fn parseMapLiteral(p: *Parser) ParseError!*Expr {
        const start = p.pos;
        p.pos += 1;
        p.nest += 1;
        var entries: std.ArrayList(ast.MapEntry) = .empty;
        p.skipWs();
        while (p.peekc() != '}') {
            if (p.eof()) return p.fail(p.pos, "unexpected end of input in map literal", .{});
            p.skipWs();
            const kstart = p.pos;
            var key: *Expr = undefined;
            if (isIdentStart(p.peekc())) {
                const id = p.readIdent().?;
                const parts = mem.gpa.alloc(ast.StrPart, 1) catch oom();
                parts[0] = .{ .lit = id };
                key = p.newExpr(kstart, .{ .str = parts });
            } else key = try p.parseExpr();
            p.skipWs();
            if (p.peekc() != ':') return p.fail(p.pos, "expected ':' after map key", .{});
            p.pos += 1;
            const value = try p.parseExpr();
            entries.append(mem.gpa, .{ .key = key, .value = value }) catch oom();
            p.skipWs();
            if (p.peekc() == ',') {
                p.pos += 1;
                p.skipWs();
            } else break;
        }
        p.dec();
        try p.expect('}');
        return p.newExpr(start, .{ .map = entries.items });
    }

    fn parseTripleString(p: *Parser) ParseError!*Expr {
        const start = p.pos;
        p.pos += 3;
        // A newline right after the opening quotes is not part of the string.
        if (p.peekc() == '\n') p.pos += 1 else if (p.peekc() == '\r' and p.at(1) == '\n') p.pos += 2;
        // Common leading whitespace of the non-blank lines.
        var indent: usize = std.math.maxInt(usize);
        var i = p.pos;
        while (i < p.src.len) {
            var j = i;
            while (j < p.src.len and (p.src[j] == ' ' or p.src[j] == '\t')) j += 1;
            const blank_end = j >= p.src.len or p.src[j] == '\n';
            const closes = j + 2 < p.src.len + 0 and std.mem.startsWith(u8, p.src[j..], "\"\"\"");
            if (closes) {
                // The closing line, if only whitespace precedes it, counts too.
                if (j - i < indent) indent = j - i;
                break;
            }
            if (!blank_end and j - i < indent) indent = j - i;
            while (j < p.src.len and p.src[j] != '\n') {
                if (std.mem.startsWith(u8, p.src[j..], "\"\"\"")) break;
                j += 1;
            }
            if (j < p.src.len and p.src[j] != '\n') break; // closing quotes mid-line
            i = j + 1;
        }
        if (indent == std.math.maxInt(usize)) indent = 0;
        var parts_list = try p.parseDqPartsEx(true, indent);
        // Drop the whitespace-only last line (the indentation before `"""`).
        if (parts_list.len > 0) {
            const last = &parts_list[parts_list.len - 1];
            _ = last;
        }
        const parts_mut = mem.gpa.dupe(ast.StrPart, parts_list) catch oom();
        if (parts_mut.len > 0 and parts_mut[parts_mut.len - 1] == .lit) {
            const s = parts_mut[parts_mut.len - 1].lit;
            const nl = std.mem.lastIndexOfScalar(u8, s, '\n');
            const tail = if (nl) |k| s[k + 1 ..] else s;
            if (nl != null and std.mem.trim(u8, tail, " \t").len == 0) {
                parts_mut[parts_mut.len - 1] = .{ .lit = s[0..nl.?] };
            }
        }
        parts_list = parts_mut;
        return p.newExpr(start, .{ .str = parts_list });
    }

    fn parseNumber(p: *Parser) ParseError!*Expr {
        const start = p.pos;
        if (p.peekc() == '0' and (p.at(1) == 'x' or p.at(1) == 'o' or p.at(1) == 'b')) {
            const base: u8 = switch (p.at(1)) {
                'x' => 16,
                'o' => 8,
                else => 2,
            };
            p.pos += 2;
            const s = p.pos;
            while (p.pos < p.src.len and (std.ascii.isAlphanumeric(p.src[p.pos]) or p.src[p.pos] == '_')) p.pos += 1;
            const txt = std.mem.replaceOwned(u8, mem.gpa, p.src[s..p.pos], "_", "") catch oom();
            const v = std.fmt.parseInt(i64, txt, base) catch return p.fail(start, "invalid or out-of-range integer literal", .{});
            return p.newExpr(start, .{ .int = v });
        }
        var is_float = false;
        while (p.pos < p.src.len and (std.ascii.isDigit(p.src[p.pos]) or p.src[p.pos] == '_')) p.pos += 1;
        if (p.peekc() == '.' and std.ascii.isDigit(p.at(1))) {
            is_float = true;
            p.pos += 1;
            while (p.pos < p.src.len and (std.ascii.isDigit(p.src[p.pos]) or p.src[p.pos] == '_')) p.pos += 1;
        }
        if ((p.peekc() == 'e' or p.peekc() == 'E') and (std.ascii.isDigit(p.at(1)) or ((p.at(1) == '-' or p.at(1) == '+') and std.ascii.isDigit(p.at(2))))) {
            is_float = true;
            p.pos += 2;
            while (p.pos < p.src.len and std.ascii.isDigit(p.src[p.pos])) p.pos += 1;
        }
        const txt = std.mem.replaceOwned(u8, mem.gpa, p.src[start..p.pos], "_", "") catch oom();
        if (is_float) {
            const v = std.fmt.parseFloat(f64, txt) catch return p.fail(start, "invalid float literal", .{});
            return p.newExpr(start, .{ .float = v });
        }
        const v = std.fmt.parseInt(i64, txt, 10) catch return p.fail(start, "integer literal out of range", .{});
        return p.newExpr(start, .{ .int = v });
    }
};

/// Parse `text` as a whole program registered under `name`.
/// The classes every script starts with.
pub const error_classes = [_][]const u8{ "Error", "CommandError", "FileError", "LockError", "Pty" };

/// Parse the code built into the shell. It cannot fail.
pub fn parseBuiltin(text: []const u8) []const Stmt {
    source.builtin_text = text;
    var p = Parser.init(source.builtin_file);
    return p.parseProgram() catch unreachable;
}

pub fn parseSource(name: []const u8, text: []const u8) ParseError!struct { stmts: []const Stmt, file: u16 } {
    const file = source.addShared(name, text);
    return .{ .stmts = try parseFile(file), .file = file };
}

/// `parseSource` for text the shell generates and parses repeatedly (see `source.addTransient`).
pub fn parseTransient(name: []const u8, text: []const u8) ParseError!struct { stmts: []const Stmt, file: u16 } {
    const file = source.addTransient(name, text);
    return .{ .stmts = try parseFile(file), .file = file };
}

/// Parse a file already registered.
pub fn parseFile(file: u16) ParseError![]const Stmt {
    const text = source.get(file).text;
    // A NUL is indistinguishable from end of input inside the scanner.
    if (std.mem.indexOfScalar(u8, text, 0)) |at| {
        diag = .{ .message = "source contains a NUL byte", .span = .{ .file = file, .start = @intCast(at), .end = @intCast(at + 1) } };
        return error.Parse;
    }
    var p = Parser.init(file);
    return p.parseProgram();
}

// ------------------------------------------------------------------- tests

fn parseOk(text: []const u8) ![]const Stmt {
    const r = try parseSource("<test>", text);
    return r.stmts;
}

test "parser: depth is limited, so no later pass overflows the stack" {
    try std.testing.expectError(error.Parse, parseOk("var x = " ++ comptime repeated("(", 5000)));
    try std.testing.expectError(error.Parse, parseOk("echo " ++ comptime repeated("$(echo ", 5000)));
    try std.testing.expectError(error.Parse, parseOk("var x = 1" ++ comptime repeated(" + 1", 5000)));
    _ = try parseOk("var x = 1" ++ comptime repeated(" + 1", 500));
}

fn repeated(comptime s: []const u8, comptime n: usize) []const u8 {
    comptime {
        @setEvalBranchQuota(1_000_000);
        var out: [s.len * n]u8 = undefined;
        for (0..n) |i| @memcpy(out[i * s.len ..][0..s.len], s);
        const done = out;
        return &done;
    }
}

test "parser: classifies statements by how they start (SPEC 5.1)" {
    const stmts = try parseOk("var x = 1\nx = 2\nx += 3\nx++\nprint(x)\nls -la > out.txt\nif (x > 1) { }\n");
    try std.testing.expectEqual(@as(usize, 7), stmts.len);
    try std.testing.expect(stmts[0].kind == .var_decl);
    try std.testing.expect(stmts[1].kind == .assign);
    try std.testing.expect(stmts[2].kind.assign.op == .add);
    try std.testing.expect(stmts[3].kind.assign.op == .inc);
    try std.testing.expect(stmts[4].kind == .expr);
    try std.testing.expect(stmts[5].kind == .command);
    try std.testing.expect(stmts[6].kind == .if_);
}

test "parser: undeclared assignment is an error, not a command" {
    try std.testing.expectError(error.Parse, parseOk("x = 5"));
    try std.testing.expect(std.mem.indexOf(u8, diag.message, "var x = 5") != null);
}

test "parser: arrows, slices, ranges and rest parameters" {
    const stmts = try parseOk("var f = (a, ...b) => b[1..]\nfor (i in 0..3) { }\nvar g = (1 + 2)");
    const f = stmts[0].kind.var_decl.init.kind.fn_;
    try std.testing.expect(f.params.len == 2 and f.params[1].rest);
    try std.testing.expect(f.body[0].kind.return_.?.kind == .slice);
    try std.testing.expect(stmts[1].kind.for_in.to != null);
    try std.testing.expect(stmts[2].kind.var_decl.init.kind == .binary);
    try std.testing.expectError(error.Parse, parseOk("var a = [1]\nvar b = a[..]"));
}

test "parser: operator precedence" {
    const stmts = try parseOk("var r = 1 + 2 * 3 == 7 && true");
    const e = stmts[0].kind.var_decl.init;
    try std.testing.expect(e.kind.binary.op == .and_);
    const eq = e.kind.binary.l;
    try std.testing.expect(eq.kind.binary.op == .eq);
    try std.testing.expect(eq.kind.binary.l.kind.binary.op == .add);
}

test "parser: command words keep quoting, splices and globs apart" {
    const stmts = try parseOk("var l = []\necho \"a $l\" '$x' @l *.txt\n");
    const cmd = stmts[1].kind.command.first.cmds[0];
    try std.testing.expectEqual(@as(usize, 5), cmd.words.len);
    try std.testing.expect(cmd.words[3].parts[0] == .splice);
    try std.testing.expect(cmd.words[4].parts[0].text.quoted == false);
}

test "parser: incomplete input is distinguished from bad input" {
    try std.testing.expectError(error.Incomplete, parseOk("if (true) {\n"));
    try std.testing.expectError(error.Incomplete, parseOk("var s = \"abc"));
    try std.testing.expectError(error.Parse, parseOk("var x = )"));
    try std.testing.expectError(error.Parse, parseOk("echo \"a\x00b\""));
}

test "parser: blocks need no terminator before the next statement" {
    const stmts = try parseOk("if (true) { } print(1)");
    try std.testing.expectEqual(@as(usize, 2), stmts.len);
}

test "parser: triple-quoted strings drop common indentation" {
    const stmts = try parseOk("var s = \"\"\"\n    a\n      b\n    \"\"\"");
    const parts = stmts[0].kind.var_decl.init.kind.str;
    try std.testing.expectEqualStrings("a\n  b", parts[0].lit);
}

test "parser: spans point at the construct" {
    const stmts = try parseOk("var a = 1\nprint(a + 2)\n");
    const sp = stmts[1].span;
    try std.testing.expectEqual(@as(u32, 10), sp.start);
}

fn fuzzOne(_: void, smith: *std.testing.Smith) anyerror!void {
    var buf: [512]u8 = undefined;
    const n = smith.slice(&buf);
    // The parser must return a result for any input; it must not crash or hang.
    _ = parseTransient("<fuzz>", mem.dupe(buf[0..n])) catch {};
}

test "parser: enum, switch, labels, defer, unpacking, typed catch" {
    const stmts = try parseOk(
        \\enum E { a, b }
        \\var [x, _] = [E.a, 0]
        \\switch (x) { .a => 1, .b => { print() } }
        \\outer: while (true) { defer { x = E.b }; break :outer }
        \\try { } catch (e: CommandError) { } catch (e) { }
        \\LANG=C sort file
    );
    try std.testing.expectEqual(@as(usize, 6), stmts.len);
    try std.testing.expect(stmts[2].kind.expr.kind == .switch_);
    try std.testing.expectEqualStrings("outer", stmts[3].kind.while_.label.?);
    try std.testing.expectEqual(@as(usize, 2), stmts[4].kind.try_.catches.len);
    try std.testing.expectEqualStrings("LANG", stmts[5].kind.command.first.cmds[0].assigns[0].name);
}

test "parser: what the new syntax rejects" {
    for ([_][]const u8{
        "enum E { }",
        "switch (1) { 1 => 2 }",
        "switch (1) { else => 1, 2 => 3 }",
        "for (;;) { break :nowhere }",
        "fn f() { defer { return } }",
        "var [a, a] = x",
        "try { } catch (e) { } catch (f) { }",
        "x=5",
        "break",
        "if (true) { continue }",
        "for (;;) { fn f() { break } }",
        "while (true) { subshell { break } }",
        "while (true) { var f = x => switch (x) { else => { break } } }",
        "false || break",
        "if (test -d x) { }",
    }) |text| try std.testing.expectError(error.Parse, parseSource("<test>", text));
}

test "parser: bit operators and orelse share one level" {
    // `4 | 1 & 3` is `(4 | 1) & 3`.
    const stmts = try parseOk("var a = 4 | 1 & 3\nvar b = a orelse 1 ^ 2 | 3");
    const a = stmts[0].kind.var_decl.init.kind.binary;
    try std.testing.expect(a.op == .bit_and and a.l.kind.binary.op == .bit_or);
    const b = stmts[1].kind.var_decl.init.kind.binary;
    try std.testing.expect(b.op == .bit_or and b.l.kind.binary.op == .bit_xor and b.l.kind.binary.l.kind.binary.op == .orelse_);
}

test "parser: a test block, and the program `test`" {
    const stmts = try parseOk("test \"n\" { assert(true) }\ntest -d /tmp\ntest \"a\" = \"a\"\ntest \"$x\" {\ntest 'a' {}\n");
    try std.testing.expect(stmts[0].kind == .test_);
    for (stmts[1..]) |s| try std.testing.expect(s.kind == .command);
}

test "parser: fuzz (never crashes or hangs)" {
    try std.testing.fuzz({}, fuzzOne, .{ .corpus = &.{
        "if (x) {",                          "echo $(",       "\"\"\"abc",   "fn f(a, b = ",    "class A extends {", "x => ",       "(a, b = \"(\") => a",  "(a, ...b) =>",           "a[1..",                 "a[..]",   "for (i in 0..", "fn f(...",          "a | | b",   "echo > ",         "for (;;) {}",
        "var x = {a: [1, {b: $(echo hi)}]}", "echo \"${",     "@(",          "try { } catch (", "import \"a\" as",   "enum E { a,", "switch (x) { .a, 1..", "switch (x) { else => {", "a: for (;;) { break :", "defer {", "var [a, _",     "try {} catch (e: ", "X=\"y Z= ", "x <<= ~1 orelse", "pub fn f(",
        "pub const [a",                      "capture(a | b", "json.parse(", "math.x = ",       "test \"n\" {",      "test \"n",    "test '",
    } });
}
