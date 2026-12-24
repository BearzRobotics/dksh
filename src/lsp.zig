// SPDX-License-Identifier: GPL-2.0-or-later
//! `dksh --lsp`: a language server on standard input and output.
//!
//! It only parses and resolves documents; nothing in one is ever run, and
//! nothing it names (imports, programs) is opened. Positions are in UTF-16
//! code units, as the protocol requires. The documentation shown comes from
//! the same data as `help`.

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const json = @import("json.zig");
const value = @import("value.zig");
const source = @import("source.zig");
const parser = @import("parser.zig");
const resolver = @import("resolver.zig");
const hints = @import("hints.zig");
const libdirs = @import("libdirs.zig");
const complete = @import("lspcomplete.zig");
const help = @import("helpdata.zig");
const build_options = @import("build_options");

const Value = value.Value;
const Span = ast.Span;

/// Larger messages are skipped unread.
const max_message = 16 * 1024 * 1024;
/// Larger documents are not checked (4 MiB: a parse takes some tens of milliseconds per 100 KB, see docs/shell.md).
const max_document = 4 * 1024 * 1024;
const max_headers = 8 * 1024;
/// More open documents than this are not tracked.
const max_documents = 1024;
const max_diagnostics = 200;
/// Syntax errors reported for one document.
const max_errors = 20;
const max_symbols = 5000;
/// How often a broken document is patched up to get a tree for the other features, and how many bytes
/// the failed parses of one analysis may read before they stop at their errors (a large file with many errors
/// is repaired fewer times, so a change stays quick).
const max_repairs = 40;
const repair_budget = 16 * 1024 * 1024;

fn oom() noreturn {
    @panic("out of memory");
}

// ------------------------------------------------------------------ positions

/// Bytes taken by the character at `i`, and its length in UTF-16 units. A byte
/// that is not part of valid UTF-8 counts as one unit.
fn charAt(text: []const u8, i: usize) struct { bytes: usize, units: usize } {
    const n = std.unicode.utf8ByteSequenceLength(text[i]) catch return .{ .bytes = 1, .units = 1 };
    if (i + n > text.len) return .{ .bytes = 1, .units = 1 };
    const cp = std.unicode.utf8Decode(text[i..][0..n]) catch return .{ .bytes = 1, .units = 1 };
    return .{ .bytes = n, .units = if (cp >= 0x10000) 2 else 1 };
}

/// A known position every so often, so that converting one never means reading
/// a long line, or file, from its start.
const Mark = struct { offset: u32, line: u32, units: u32 };
const mark_every = 256;

fn index(text: []const u8) []const Mark {
    var list: std.ArrayList(Mark) = .empty;
    var mark: Mark = .{ .offset = 0, .line = 0, .units = 0 };
    list.append(mem.gpa, mark) catch oom();
    var i: usize = 0;
    while (i < text.len) {
        const newline = text[i] == '\n';
        const c = charAt(text, i);
        i += c.bytes;
        if (newline) {
            mark = .{ .offset = @intCast(i), .line = mark.line + 1, .units = 0 };
        } else mark.units += @intCast(c.units);
        const last = list.items[list.items.len - 1];
        mark.offset = @intCast(i);
        if (newline or i - last.offset >= mark_every) list.append(mem.gpa, mark) catch oom();
    }
    return list.items;
}

const Position = struct { line: usize, character: usize };

fn position(text: []const u8, marks: []const Mark, offset: usize) Position {
    const at = @min(offset, text.len);
    var lo: usize = 0;
    var hi: usize = marks.len;
    while (hi - lo > 1) {
        const mid = (lo + hi) / 2;
        if (marks[mid].offset <= at) lo = mid else hi = mid;
    }
    var i: usize = marks[lo].offset;
    var units: usize = marks[lo].units;
    while (i < at) {
        const c = charAt(text, i);
        i += c.bytes;
        units += c.units;
    }
    return .{ .line = marks[lo].line, .character = units };
}

fn offsetOf(text: []const u8, marks: []const Mark, line: usize, character: usize) usize {
    // The last mark at or before the position wanted.
    var lo: usize = 0;
    var hi: usize = marks.len;
    while (hi - lo > 1) {
        const mid = (lo + hi) / 2;
        const m = marks[mid];
        if (m.line < line or (m.line == line and m.units <= character)) lo = mid else hi = mid;
    }
    if (marks[lo].line < line) return text.len;
    var i: usize = marks[lo].offset;
    var units: usize = marks[lo].units;
    while (i < text.len and text[i] != '\n' and units < character) {
        const c = charAt(text, i);
        i += c.bytes;
        units += c.units;
    }
    return i;
}

// ------------------------------------------------------------------ JSON

/// Valid UTF-8 for output: JSON allows nothing else.
fn clean(s: []const u8) []const u8 {
    if (std.unicode.utf8ValidateSlice(s)) return s;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        const c = charAt(s, i);
        if (c.bytes == 1 and s[i] >= 0x80) {
            out.appendSlice(mem.gpa, "\u{fffd}") catch oom();
        } else out.appendSlice(mem.gpa, s[i..][0..c.bytes]) catch oom();
        i += c.bytes;
    }
    return out.items;
}

fn str(s: []const u8) Value {
    return .{ .str = clean(s) };
}

fn int(n: usize) Value {
    return .{ .int = @intCast(n) };
}

fn object(fields: anytype) Value {
    const m = Value.newMap();
    inline for (@typeInfo(@TypeOf(fields)).@"struct".field_names) |name| m.put(name, @field(fields, name));
    return .{ .map = m };
}

const List = struct {
    array: *value.Array,

    fn init() List {
        return .{ .array = Value.newArray() };
    }
    fn add(l: List, v: Value) void {
        l.array.items.append(mem.gpa, v) catch oom();
    }
    fn val(l: List) Value {
        return .{ .array = l.array };
    }
    fn len(l: List) usize {
        return l.array.items.items.len;
    }
};

fn field(v: ?Value, name: []const u8) ?Value {
    const m = v orelse return null;
    if (m != .map) return null;
    return m.map.get(name);
}

fn text_(v: ?Value) ?[]const u8 {
    const s = v orelse return null;
    return if (s == .str) s.str else null;
}

fn number(v: ?Value) usize {
    const n = v orelse return 0;
    return if (n == .int and n.int > 0) @intCast(n.int) else 0;
}

fn send(message: Value) void {
    var body: std.ArrayList(u8) = .empty;
    if (json.stringify(&body, message, 0, 0) != null) return;
    sys.write(1, mem.print("Content-Length: {d}\r\n\r\n", .{body.items.len}));
    sys.write(1, body.items);
}

fn reply(id: Value, result: Value) void {
    send(object(.{ .jsonrpc = str("2.0"), .id = id, .result = result }));
}

fn replyError(id: Value, code: i64, message: []const u8) void {
    send(object(.{ .jsonrpc = str("2.0"), .id = id, .@"error" = object(.{ .code = Value{ .int = code }, .message = str(message) }) }));
}

// ------------------------------------------------------------------ documents

const DeclKind = enum { function, method, class, enum_, member, variable, constant, module, parameter, test_ };

const Decl = struct {
    name: []const u8,
    kind: DeclKind,
    /// The name itself, and the whole declaration.
    at: Span,
    whole: Span,
    /// Where the name can be used.
    scope: Span,
    /// The class or enum it belongs to, as an index into the list.
    parent: ?usize = null,
    /// The parameters of a function or method.
    fn_decl: ?*const ast.FnDecl = null,
};

const Document = struct {
    text: []const u8,
    marks: []const Mark,
    file: u16,
    decls: []const Decl = &.{},
    /// The `pub` names of the files it imports.
    modules: []const complete.Module = &.{},
    /// The same files, with where each name is declared (for definition and hover).
    imported: []const Imported = &.{},
};

/// A name declared at the top level of an imported file, and where. Names that are not `pub` are kept to say so.
const ImportedName = struct { name: []const u8, start: usize, end: usize, is_pub: bool = true, fn_decl: ?*const ast.FnDecl = null };

/// An imported file as `definition` and `hover` need it.
const Imported = struct {
    alias: []const u8,
    path: []const u8,
    text: []const u8,
    marks: []const Mark,
    names: []const ImportedName,
};

var documents: std.StringHashMapUnmanaged(*Document) = .empty;
/// Source slots of closed documents, to be used again: ids are limited.
var free_files: std.ArrayList(u16) = .empty;

const Collector = struct {
    text: []const u8,
    list: std.ArrayList(Decl) = .empty,
    scope: Span,
    parent: ?usize = null,
    /// Every call and every `a.b` met on the way, for the static checks.
    calls: std.ArrayList(ast.Expr) = .empty,
    members: std.ArrayList(ast.Expr) = .empty,

    /// The first whole word `name` in `span`, or the span's start.
    fn nameIn(c: *Collector, span: Span, name: []const u8) Span {
        if (c.list.items.len >= max_symbols) return .{ .file = span.file, .start = span.start, .end = span.start };
        var from: usize = @min(span.start, c.text.len);
        const end = @min(span.end, c.text.len);
        while (name.len > 0 and from < end) {
            const i = std.mem.indexOfPos(u8, c.text[0..end], from, name) orelse break;
            const before = i == 0 or !isWord(c.text[i - 1]);
            const after = i + name.len >= c.text.len or !isWord(c.text[i + name.len]);
            if (before and after) return .{ .file = span.file, .start = @intCast(i), .end = @intCast(i + name.len) };
            from = i + 1;
        }
        return .{ .file = span.file, .start = span.start, .end = span.start };
    }

    fn add(c: *Collector, name: []const u8, kind: DeclKind, at: Span, whole: Span) ?usize {
        if (c.list.items.len >= max_symbols or name.len == 0) return null;
        c.list.append(mem.gpa, .{ .name = name, .kind = kind, .at = at, .whole = whole, .scope = c.scope, .parent = c.parent }) catch oom();
        return c.list.items.len - 1;
    }

    /// For names that follow one another: search on from the last one found.
    fn nextIn(c: *Collector, rest: *Span, name: []const u8) Span {
        const found = c.nameIn(rest.*, name);
        rest.start = found.end;
        return found;
    }

    fn stmt(c: *Collector, s: ast.Stmt) void {
        const scope = c.scope;
        const parent = c.parent;
        defer {
            c.scope = scope;
            c.parent = parent;
        }
        switch (s.kind) {
            .var_decl => |d| _ = c.add(d.name, if (d.is_const) .constant else .variable, c.nameIn(s.span, d.name), s.span),
            .unpack => |u| {
                var rest = s.span;
                for (u.names) |n| {
                    if (!std.mem.eql(u8, n, "_")) _ = c.add(n, if (u.is_const) .constant else .variable, c.nextIn(&rest, n), s.span);
                }
            },
            .fn_decl => |f| if (c.add(f.name, .function, c.nameIn(s.span, f.name), s.span)) |i| {
                c.list.items[i].fn_decl = f;
            },
            .class_decl => |k| {
                const at = c.add(k.name, .class, c.nameIn(s.span, k.name), s.span);
                c.scope = s.span;
                c.parent = at;
                for (k.fields) |f| _ = c.add(f.name, .variable, c.nameIn(f.span, f.name), f.span);
                for (k.methods) |m| if (c.add(m.name, .method, c.nameIn(m.span, m.name), m.span)) |i| {
                    c.list.items[i].fn_decl = m;
                };
            },
            .enum_decl => |e| {
                const at = c.add(e.name, .enum_, c.nameIn(s.span, e.name), s.span);
                c.scope = s.span;
                c.parent = at;
                const named = c.nameIn(s.span, e.name);
                var rest: Span = .{ .file = s.span.file, .start = named.end, .end = s.span.end };
                for (e.members) |m| {
                    const found = c.nextIn(&rest, m);
                    _ = c.add(m, .member, found, found);
                }
            },
            .import => |im| _ = c.add(im.alias, .module, c.nameIn(s.span, im.alias), s.span),
            .for_in => |f| {
                c.scope = s.span;
                _ = c.add(f.name, .variable, c.nameIn(s.span, f.name), s.span);
            },
            .try_ => |t| for (t.catches) |k| {
                c.scope = k.span;
                _ = c.add(k.name, .variable, c.nameIn(k.span, k.name), k.span);
            },
            .test_ => |t| {
                _ = c.add(t.name, .test_, c.nameIn(s.span, "test"), s.span);
                c.scope = s.span;
            },
            .if_, .while_, .for_c, .block, .subshell, .defer_ => c.scope = s.span,
            else => {},
        }
        c.visit(s.kind);
    }

    /// Every part of the tree, to reach the statements and functions inside.
    fn visit(c: *Collector, node: anytype) void {
        const T = @TypeOf(node);
        if (T == ast.Stmt) return c.stmt(node);
        if (T == ast.Expr) switch (node.kind) {
            .call => c.calls.append(mem.gpa, node) catch oom(),
            .member => c.members.append(mem.gpa, node) catch oom(),
            else => {},
        };
        const scope = c.scope;
        defer c.scope = scope;
        if (T == ast.FnDecl) {
            c.scope = node.span;
            const parent = c.parent;
            c.parent = null;
            defer c.parent = parent;
            var rest = node.span;
            if (node.name.len > 0) _ = c.nextIn(&rest, node.name);
            for (node.params) |p| _ = c.add(p.name, .parameter, c.nextIn(&rest, p.name), node.span);
            for (node.body) |s| c.stmt(s);
            return;
        }
        switch (@typeInfo(T)) {
            .pointer => |p| if (p.size == .one) {
                c.visit(node.*);
            } else if (p.child != u8) {
                for (node) |item| c.visit(item);
            },
            .optional => if (node) |item| c.visit(item),
            .@"struct" => if (T != Span) {
                inline for (@typeInfo(T).@"struct".field_names) |name| c.visit(@field(node, name));
            },
            .@"union" => switch (node) {
                inline else => |payload| c.visit(payload),
            },
            else => {},
        }
    }
};

fn isWord(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80;
}

fn spanRange(d: *const Document, start: usize, end: usize) Value {
    const a = position(d.text, d.marks, start);
    const b = position(d.text, d.marks, end);
    return object(.{
        .start = object(.{ .line = int(a.line), .character = int(a.character) }),
        .end = object(.{ .line = int(b.line), .character = int(b.character) }),
    });
}

fn addDiagnostic(d: *const Document, list: List, span: Span, severity: usize, code: ?hints.Code, message: []const u8, hint: []const u8) ?Value {
    if (list.len() >= max_diagnostics) return null;
    const start: usize = @min(span.start, d.text.len);
    var end: usize = @min(@max(span.end, span.start), d.text.len);
    if (end <= start) end = if (start < d.text.len) start + charAt(d.text, start).bytes else start;
    const full = if (hint.len > 0) mem.print("{s}\nhelp: {s}", .{ message, hint }) else message;
    const m = object(.{ .range = spanRange(d, start, end), .severity = int(severity), .source = str("dksh"), .message = str(full) });
    if (code) |c| m.map.put("code", str(hints.codeText(c)));
    list.add(m);
    return m;
}

// ------------------------------------------------------------------ damaged files
//
// A file being typed is rarely valid, and one broken statement must not take the features for the rest of
// the file with it. The parser stops at its first error, so the server repairs the text and parses again,
// the same way for documents and for the files they import. THE RULE: on a syntax error, blank the culprit
// with spaces (so every position stays where it was) and parse again; keep going until the text parses
// (at most `max_repairs` times). The tree of the repaired text feeds symbols, hover, definition, references,
// signature help and the static checks; completion works on the text itself.
//
// The culprit is the line where the parser stopped, except that
//   - a line that starts at the error and follows a line ending in an operator, comma or opening bracket
//     (`xs |>`, `var q =`) is a continuation, and the line above it is the culprit;
//   - a line that opens more `{` than it closes is blanked down to its matching `}`, so a broken function
//     head takes its body with it and the body's lines are not mistaken for statements;
//   - an unclosed `{` is closed by appending `}` to the text; an unclosed `(`, `[` or string is blanked
//     from its line.
// Every error found on the way is reported (at most `max_errors`); one that comes right after the previous
// one is dropped, as it may be the repair's own doing.

const Repaired = struct {
    stmts: ?[]const ast.Stmt,
    /// The text that parsed (or the last attempt).
    text: []const u8,
    repairs: usize,
};

fn endsWithContinuation(line: []const u8) bool {
    const t = std.mem.trimEnd(u8, line, " \t\r");
    if (t.len == 0) return false;
    return std.mem.indexOfScalar(u8, "=,+-*/&|([.?:<>!%", t[t.len - 1]) != null;
}

fn lineBounds(text: []const u8, at: usize) struct { start: usize, end: usize } {
    var start = @min(at, text.len);
    while (start > 0 and text[start - 1] != '\n') start -= 1;
    var end = @min(at, text.len);
    while (end < text.len and text[end] != '\n') end += 1;
    return .{ .start = start, .end = end };
}

fn lineBlank(text: []const u8, start: usize, end: usize) bool {
    return std.mem.trim(u8, text[start..end], " \t\r").len == 0;
}

/// Blank the statement around `at` as the rule above says. False when nothing is left to blank.
fn repairAt(text: []u8, at: usize) bool {
    var l = lineBounds(text, at);
    // At the end of the text, or on an empty line: the nearest line above that has something.
    while (lineBlank(text, l.start, l.end)) {
        if (l.start == 0) return false;
        l = lineBounds(text, l.start - 1);
    }
    // The error is on the first token of the line: the line above may be what is unfinished.
    var first = l.start;
    while (first < l.end and (text[first] == ' ' or text[first] == '\t')) first += 1;
    if (at <= first and l.start > 0) {
        var up = lineBounds(text, l.start - 1);
        while (lineBlank(text, up.start, up.end) and up.start > 0) up = lineBounds(text, up.start - 1);
        if (!lineBlank(text, up.start, up.end) and endsWithContinuation(text[up.start..up.end])) l = up;
    }
    var end = l.start;
    var depth: isize = 0;
    var keep_closers = false;
    var i = l.start;
    while (i < text.len) : (i += 1) {
        if (text[i] == '{') depth += 1;
        if (text[i] == '}') depth -= 1;
        if (text[i] == '\n') {
            if (i <= l.end) keep_closers = depth < 0;
            if (depth <= 0) break;
            continue;
        }
        end = i + 1;
    }
    for (text[l.start..end]) |*ch| {
        if (ch.* == '\n' or (keep_closers and ch.* == '}')) continue;
        ch.* = ' ';
    }
    return true;
}

/// The opening bracket (or quote) of what is open at the end of `attempt`, as a diagnostic message.
fn unclosedMessage(attempt: []const u8, o: complete.Unclosed) []const u8 {
    const c = attempt[o.pos];
    if (c == '"' or c == '\'') return mem.print("this string is never closed (the closing `{c}` is missing)", .{c});
    return mem.print("`{c}` is never closed (the closing `{c}` is missing)", .{ c, o.close });
}

/// Parse `d.text`, repairing it as the rule above says. Syntax errors go to `list` when it is given.
fn parseRepaired(d: *const Document, list: ?List, uri: []const u8) Repaired {
    var attempt: []const u8 = d.text;
    var stmts: ?[]const ast.Stmt = null;
    var repairs: usize = 0;
    var errors: usize = 0;
    var last_line: ?usize = null;
    var spent: usize = 0;
    var buf: ?[]u8 = null;
    while (true) {
        source.set(d.file, attempt);
        if (parser.parseFile(d.file)) |ok| {
            stmts = ok;
            break;
        } else |e| {
            const p = parser.diag;
            var span = p.span;
            var message = p.message;
            var open: ?complete.Unclosed = null;
            // Where the parser gave up, for the related information of an unclosed bracket.
            var gave_up: usize = @min(span.start, attempt.len);
            if (e == error.Incomplete) {
                open = complete.unclosed(attempt);
                gave_up = d.text.len;
                // The parser meets the end of the file; the culprit is where the bracket or string opened.
                if (open) |o| if (span.start >= attempt.len or attempt[o.pos] == '"' or attempt[o.pos] == '\'') {
                    span = .{ .file = span.file, .start = @intCast(o.pos), .end = @intCast(o.pos + 1) };
                    message = unclosedMessage(attempt, o);
                };
            } else if (std.mem.startsWith(u8, p.message, "expected ')'") or std.mem.startsWith(u8, p.message, "expected ']'") or std.mem.startsWith(u8, p.message, "expected '}'")) {
                // A closing bracket was expected where something else came: what is open there is the culprit.
                if (complete.unclosed(attempt[0..@min(span.start, attempt.len)])) |o| if (o.close == p.message[10]) {
                    open = o;
                    span = .{ .file = span.file, .start = @intCast(o.pos), .end = @intCast(o.pos + 1) };
                    message = unclosedMessage(attempt, o);
                };
            }
            if (std.mem.eql(u8, p.message, "unterminated string") and open == null) {
                // The parser stops inside the string; the culprit is its opening quote.
                const l = lineBounds(attempt, span.start);
                if (std.mem.lastIndexOfAny(u8, attempt[l.start..@min(span.start, attempt.len)], "\"'")) |q| {
                    span = .{ .file = span.file, .start = @intCast(l.start + q), .end = @intCast(l.start + q + 1) };
                }
            }
            if (list) |out| if (errors < max_errors) {
                const line = position(d.text, d.marks, @min(span.start, d.text.len)).line;
                if (last_line == null or line > last_line.? + 1) {
                    var code = p.code;
                    var hint: []const u8 = "";
                    if (code == null) if (hints.parse(attempt, p.span.start, p.message)) |h| {
                        code = h.code;
                        hint = h.text;
                    };
                    if (addDiagnostic(d, out, span, 1, code, message, hint)) |m| {
                        if (open != null) {
                            const stop = position(d.text, d.marks, gave_up);
                            const here = object(.{ .line = int(stop.line), .character = int(stop.character) });
                            const info = List.init();
                            info.add(object(.{
                                .location = object(.{ .uri = str(uri), .range = object(.{ .start = here, .end = here }) }),
                                .message = str(if (e == error.Incomplete) "the end of the file is here: the parser reached it before this was closed" else "the parser gave up here, still looking for the closing bracket"),
                            }));
                            m.map.put("relatedInformation", info.val());
                        }
                    }
                    errors += 1;
                }
                last_line = line;
            };
            spent += @min(p.span.start, attempt.len);
            if (repairs >= max_repairs or spent > repair_budget or std.mem.indexOfScalar(u8, attempt, 0) != null) break;
            repairs += 1;
            if (open != null and open.?.close == '}') {
                const longer = mem.print("{s}\n}}", .{attempt});
                buf = longer;
                attempt = longer;
                continue;
            }
            // One private copy is blanked more and more.
            const mine: []u8 = buf orelse (mem.gpa.dupe(u8, attempt) catch oom());
            buf = mine;
            attempt = mine;
            if (!repairAt(mine, if (open) |o| o.pos else span.start)) break;
        }
    }
    source.set(d.file, d.text);
    return .{ .stmts = stmts, .text = attempt, .repairs = repairs };
}

/// Parse and resolve, publish what is wrong, and keep the declarations.
fn analyze(uri: []const u8, d: *Document) void {
    const list = List.init();
    d.imported = &.{};
    d.modules = &.{};
    if (d.text.len > max_document) {
        _ = addDiagnostic(d, list, .{ .file = d.file }, 2, null, "this file is larger than 4 MiB, the most the language server checks; it is not checked and offers no names", "");
        d.decls = &.{};
        tellOnce(&told_size, "dksh language server: a file larger than 4 MiB is not checked");
        return publish(uri, list);
    }

    const r = parseRepaired(d, list, uri);
    // A document that could not be patched up has no names to offer.
    if (r.stmts) |s| {
        var c: Collector = .{ .text = d.text, .scope = .{ .file = d.file, .start = 0, .end = std.math.maxInt(u32) } };
        for (s) |st| c.stmt(st);
        d.decls = c.list.items;
        d.modules = readModules(uri, s, &d.imported, d, list);
        if (r.repairs == 0) for (resolver.resolve(s)) |x| {
            _ = addDiagnostic(d, list, x.span, if (x.warning) 2 else 1, x.code, x.message, x.hint);
        };
        checkUses(d, list, &c);
    } else d.decls = &.{};
    publish(uri, list);
}

// ------------------------------------------------------------------ static checks

/// What the runtime would refuse, found without running anything: a name the imported file does not
/// have or keeps private, and the wrong number of arguments to a function this file declares or imports.
fn checkUses(d: *const Document, list: List, c: *const Collector) void {
    for (c.members.items) |e| {
        const m = e.kind.member;
        if (m.obj.kind != .ident or e.span.end < m.name.len) continue;
        const alias = m.obj.kind.ident;
        const owner = findDecl(d, alias, m.obj.span.start, false) orelse continue;
        if (owner.kind != .module) continue;
        const hit = importedName(d, alias, m.name) orelse continue;
        const at: Span = .{ .file = e.span.file, .start = e.span.end - @as(u32, @intCast(m.name.len)), .end = e.span.end };
        if (hit.at) |n| {
            if (!n.is_pub) _ = addDiagnostic(d, list, at, 1, null, mem.print("`{s}` is not `pub` in module {s}", .{ m.name, alias }), mem.print("add `pub` to its declaration in {s}", .{std.fs.path.basename(hit.m.path)}));
        } else _ = addDiagnostic(d, list, at, 1, .missing_field, mem.print("module {s} has no `{s}`", .{ alias, m.name }), "");
    }
    for (c.calls.items) |e| {
        const call = e.kind.call;
        var decl: ?*const ast.FnDecl = null;
        var name: []const u8 = "";
        switch (call.callee.kind) {
            .ident => |id| {
                const x = findDecl(d, id, call.callee.span.start, false) orelse continue;
                if (x.kind != .function or x.fn_decl == null or declaredOnce(d, id) == false) continue;
                decl = x.fn_decl;
                name = id;
            },
            .member => |m| {
                if (m.obj.kind != .ident) continue;
                const owner = findDecl(d, m.obj.kind.ident, m.obj.span.start, false) orelse continue;
                if (owner.kind != .module) continue;
                const hit = importedName(d, m.obj.kind.ident, m.name) orelse continue;
                const n = hit.at orelse continue;
                if (!n.is_pub) continue;
                decl = n.fn_decl;
                name = m.name;
            },
            else => continue,
        }
        const fd = decl orelse continue;
        if (checkArguments(d, fd, call.args)) |wrong| {
            _ = addDiagnostic(d, list, call.callee.span, 1, .argument_count, mem.print("{s} {s}", .{ name, wrong }), mem.print("`{s}`", .{signatureText(name, fd)}));
        }
    }
}

/// Only one declaration of the name is in the file, so the call cannot mean another.
fn declaredOnce(d: *const Document, name: []const u8) bool {
    var n: usize = 0;
    for (d.decls) |x| if (x.parent == null and x.kind != .member and std.mem.eql(u8, x.name, name)) {
        n += 1;
    };
    return n == 1;
}

fn signatureText(name: []const u8, fd: *const ast.FnDecl) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    out.print(mem.gpa, "{s}(", .{name}) catch oom();
    for (fd.params, 0..) |p, i| {
        if (i > 0) out.appendSlice(mem.gpa, ", ") catch oom();
        out.print(mem.gpa, "{s}{s}{s}", .{ if (p.rest) "..." else if (p.flag) "--" else "", p.name, if (p.default != null) " = ..." else "" }) catch oom();
    }
    out.append(mem.gpa, ')') catch oom();
    return out.items;
}

/// Null when `args` fit `fd` as `callBody` in the interpreter counts them; else what is wrong.
fn checkArguments(d: *const Document, fd: *const ast.FnDecl, args: []const *ast.Expr) ?[]const u8 {
    var given: usize = 0;
    for (args) |a| {
        if (a.kind == .named) continue;
        // `@list` spreads into any number of arguments.
        if (a.span.start < d.text.len and d.text[a.span.start] == '@') return null;
        given += 1;
    }
    const has_rest = fd.params.len > 0 and fd.params[fd.params.len - 1].rest;
    var npos: usize = 0;
    var required: usize = 0;
    var all_required: usize = 0;
    for (fd.params) |p| {
        if (p.flag or p.rest) continue;
        npos += 1;
        if (p.default == null) all_required += 1;
        var named = false;
        for (args) |a| if (a.kind == .named and std.mem.eql(u8, a.kind.named.name, p.name)) {
            named = true;
        };
        if (p.default == null and !named) required += 1;
    }
    for (args) |a| if (a.kind == .named) {
        var known = false;
        for (fd.params) |p| if (std.mem.eql(u8, p.name, a.kind.named.name)) {
            known = true;
        };
        if (!known) return mem.print("has no parameter `{s}`", .{a.kind.named.name});
    };
    if (given >= required and (has_rest or given <= npos)) return null;
    const wanted = if (has_rest) mem.print("at least {d}", .{required}) else if (all_required == npos) mem.print("{d}", .{npos}) else mem.print("{d} to {d}", .{ all_required, npos });
    return mem.print("expects {s} argument(s), got {d}", .{ wanted, given });
}

var told_size = false;
var told_documents = false;

/// A message for the user's screen, once per session.
fn tellOnce(flag: *bool, message: []const u8) void {
    if (flag.*) return;
    flag.* = true;
    send(object(.{ .jsonrpc = str("2.0"), .method = str("window/showMessage"), .params = object(.{ .type = int(2), .message = str(message) }) }));
}

// ------------------------------------------------------------------ imports

/// An imported file already read: its source slot is kept, as ids are limited.
const Cached = struct { file: u16 };
var module_cache: std.StringHashMapUnmanaged(Cached) = .empty;
const max_modules = 32;

fn environValue(name: []const u8) []const u8 {
    for (environ) |e| {
        const s = std.mem.span(e);
        if (s.len > name.len and s[name.len] == '=' and std.mem.eql(u8, s[0..name.len], name)) return s[name.len + 1 ..];
    }
    return "";
}

fn moduleAt(path: []const u8) ?[]const u8 {
    if (sys.kindOf(mem.gpa, path) == .file) return path;
    const with_suffix = mem.print("{s}.dksh", .{path});
    if (sys.kindOf(mem.gpa, with_suffix) == .file) return with_suffix;
    const entry = mem.print("{s}/main.dksh", .{path});
    if (sys.kindOf(mem.gpa, entry) == .file) return entry;
    return null;
}

/// Where `import "path"` finds its file, by the rules of the interpreter (`findModule` in interp.zig): a path
/// with a `/` is tried next to the importing file, then the library directories (see libdirs.zig).
fn findModule(dir: []const u8, path: []const u8) ?[]const u8 {
    if (path.len == 0) return null;
    if (std.fs.path.isAbsolute(path)) return moduleAt(path);
    if (std.mem.indexOfScalar(u8, path, '/') != null and dir.len > 0) {
        var rest = path;
        while (std.mem.startsWith(u8, rest, "./")) rest = std.mem.trimStart(u8, rest[2..], "/");
        const near = std.fs.path.join(mem.gpa, &.{ dir, rest }) catch return null;
        if (moduleAt(near)) |found| return found;
    }
    for (libdirs.list(environValue("XDG_DATA_HOME"), environValue("HOME"), environValue("XDG_DATA_DIRS"))) |lib| {
        const cand = std.fs.path.join(mem.gpa, &.{ lib, path }) catch continue;
        if (moduleAt(cand)) |found| return found;
    }
    return null;
}

fn publicKind(s: ast.Stmt) ?struct { name: []const u8, kind: DeclKind } {
    return switch (s.kind) {
        .var_decl => |d| .{ .name = d.name, .kind = if (d.is_const) .constant else .variable },
        .fn_decl => |f| .{ .name = f.name, .kind = .function },
        .class_decl => |k| .{ .name = k.name, .kind = .class },
        .enum_decl => |e| .{ .name = e.name, .kind = .enum_ },
        else => null,
    };
}

fn lineAt(text: []const u8, at: usize) []const u8 {
    var s = @min(at, text.len);
    while (s > 0 and text[s - 1] != '\n') s -= 1;
    var e = s;
    while (e < text.len and text[e] != '\n' and e - s < 160) e += 1;
    return std.mem.trim(u8, text[s..e], " \t\r{");
}

/// A line `pub fn name` (or var, const, class, struct, enum) at the start of a line of `text`, for names that
/// a damaged file lost in repair: `pub` names found by reading the text. Returns the name's place.
fn pubNameInLine(text: []const u8, line_start: usize) ?struct { name: []const u8, start: usize, kind: DeclKind } {
    var i = line_start;
    const heads = [_]struct { w: []const u8, k: DeclKind }{ .{ .w = "pub fn ", .k = .function }, .{ .w = "pub const ", .k = .constant }, .{ .w = "pub var ", .k = .variable }, .{ .w = "pub class ", .k = .class }, .{ .w = "pub struct ", .k = .class }, .{ .w = "pub enum ", .k = .enum_ } };
    for (heads) |h| if (std.mem.startsWith(u8, text[i..], h.w)) {
        i += h.w.len;
        const from = i;
        while (i < text.len and isWord(text[i])) i += 1;
        if (i == from) return null;
        return .{ .name = text[from..i], .start = from, .kind = h.k };
    };
    return null;
}

/// The names of every file the document imports (one level: a module's own imports are its business). A
/// module that does not parse is read after the same repair as a document, and the `pub` lines that the repair
/// blanked are still found by their text, so hover and definition work in a file being edited. An import that
/// resolves to nothing is reported.
fn readModules(uri: []const u8, stmts: []const ast.Stmt, imported: *[]const Imported, d: *const Document, list: List) []const complete.Module {
    var out: std.ArrayList(complete.Module) = .empty;
    var seen: std.ArrayList(Imported) = .empty;
    defer imported.* = seen.items;
    const dir = documentDir(uri);
    for (stmts) |st| {
        if (st.kind != .import or out.items.len >= max_modules) continue;
        const im = st.kind.import;
        const found = findModule(dir, im.path) orelse {
            // Without the document's own place, `./name` cannot be looked for.
            const relative = !std.fs.path.isAbsolute(im.path) and std.mem.indexOfScalar(u8, im.path, '/') != null;
            if (relative and dir.len == 0) continue;
            const beside = if (std.mem.indexOfScalar(u8, im.path, '/') == null and dir.len > 0)
                moduleAt(std.fs.path.join(mem.gpa, &.{ dir, im.path }) catch "")
            else
                null;
            const hint = if (beside != null) mem.print("to import a file beside yours, write `./{s}`", .{im.path}) else "the library directories are `$XDG_DATA_HOME/dksh/lib` and `dksh/lib` under each directory of `$XDG_DATA_DIRS`";
            _ = addDiagnostic(d, list, st.span, 1, .module_not_found, mem.print("cannot find module \"{s}\"", .{im.path}), hint);
            continue;
        };
        const text = sys.readFile(mem.gpa, found) catch continue;
        if (text.len > max_document) continue;
        const key = mem.dupe(found);
        const slot = module_cache.get(key) orelse blk: {
            if (module_cache.count() >= max_modules * 4) break :blk null;
            const f = source.add("<import>", "");
            module_cache.put(mem.gpa, key, .{ .file = f }) catch oom();
            break :blk Cached{ .file = f };
        } orelse continue;
        source.set(slot.file, text);
        const doc: Document = .{ .text = text, .marks = index(text), .file = slot.file };
        const fixed = parseRepaired(&doc, null, "");
        const parsed = fixed.stmts orelse continue;
        var members: std.ArrayList(complete.Member) = .empty;
        var names: std.ArrayList(ImportedName) = .empty;
        var finder: Collector = .{ .text = text, .scope = .{ .file = slot.file, .start = 0, .end = std.math.maxInt(u32) } };
        for (parsed) |ps| {
            const k = publicKind(ps) orelse continue;
            const at = finder.nameIn(ps.span, k.name);
            names.append(mem.gpa, .{ .name = k.name, .start = at.start, .end = at.end, .is_pub = ps.is_pub, .fn_decl = if (ps.kind == .fn_decl) ps.kind.fn_decl else null }) catch oom();
            if (!ps.is_pub) continue;
            members.append(mem.gpa, .{ .name = k.name, .kind = @enumFromInt(@intFromEnum(k.kind)), .detail = lineAt(text, ps.span.start) }) catch oom();
        }
        if (fixed.repairs > 0) {
            // What repair blanked: its `pub` lines, by their text.
            var ls: usize = 0;
            while (ls <= text.len) {
                const l = lineBounds(text, ls);
                if (pubNameInLine(text, l.start)) |pn| {
                    var have = false;
                    for (names.items) |n| if (std.mem.eql(u8, n.name, pn.name)) {
                        have = true;
                    };
                    if (!have) {
                        names.append(mem.gpa, .{ .name = pn.name, .start = pn.start, .end = pn.start + pn.name.len }) catch oom();
                        members.append(mem.gpa, .{ .name = pn.name, .kind = @enumFromInt(@intFromEnum(pn.kind)), .detail = lineAt(text, pn.start) }) catch oom();
                    }
                }
                ls = l.end + 1;
            }
        }
        out.append(mem.gpa, .{ .alias = im.alias, .members = members.items }) catch oom();
        seen.append(mem.gpa, .{ .alias = im.alias, .path = found, .text = text, .marks = index(text), .names = names.items }) catch oom();
    }
    return out.items;
}

fn publish(uri: []const u8, list: List) void {
    send(object(.{ .jsonrpc = str("2.0"), .method = str("textDocument/publishDiagnostics"), .params = object(.{ .uri = str(uri), .diagnostics = list.val() }) }));
}

fn openDocument(uri: []const u8, content: []const u8) void {
    const d = documents.get(uri) orelse blk: {
        if (documents.count() >= max_documents) {
            // Not tracked, and the user is told: once on screen, and on the document itself.
            tellOnce(&told_documents, mem.print("dksh language server: more than {d} documents are open; the others get no diagnostics, hover or completion", .{max_documents}));
            const list = List.init();
            const at: Span = .{ .file = 0, .start = 0, .end = 0 };
            const stub: Document = .{ .text = "", .marks = index(""), .file = 0 };
            _ = addDiagnostic(&stub, list, at, 2, null, mem.print("the language server follows at most {d} open documents; this one is not checked (close some)", .{max_documents}), "");
            return publish(uri, list);
        }
        const fresh = mem.gpa.create(Document) catch oom();
        // A name in angle brackets keeps the source layer off the disk.
        const file = free_files.pop() orelse source.add("<document>", "");
        fresh.* = .{ .text = "", .marks = &.{}, .file = file };
        documents.put(mem.gpa, mem.dupe(uri), fresh) catch oom();
        break :blk fresh;
    };
    d.text = mem.dupe(content);
    d.marks = index(d.text);
    // Positions in the old names do not fit the new text.
    d.decls = &.{};
    analyze(uri, d);
}

fn closeDocument(uri: []const u8) void {
    const d = documents.get(uri) orelse return;
    _ = documents.remove(uri);
    source.set(d.file, "");
    free_files.append(mem.gpa, d.file) catch oom();
    publish(uri, List.init());
}

// ------------------------------------------------------------------ lookup

const Word = struct {
    start: usize,
    end: usize,
    name: []const u8,
    /// `path` in `path.base`.
    owner: []const u8 = "",
};

fn wordAt(content: []const u8, offset: usize) ?Word {
    var start = @min(offset, content.len);
    var end = start;
    while (start > 0 and isWord(content[start - 1])) start -= 1;
    while (end < content.len and isWord(content[end])) end += 1;
    if (end == start) return null;
    var w: Word = .{ .start = start, .end = end, .name = content[start..end] };
    if (start > 1 and content[start - 1] == '.') {
        var o = start - 1;
        while (o > 0 and isWord(content[o - 1])) o -= 1;
        w.owner = content[o .. start - 1];
    }
    return w;
}

fn isGroup(name: []const u8) bool {
    for (help.entries) |e| if (e.kind == .group and std.mem.eql(u8, e.name, name)) return true;
    return false;
}

/// The declaration `name` means at `offset`: the innermost scope, and in it
/// the last one before the use.
fn findDecl(d: *const Document, name: []const u8, offset: usize, member: bool) ?*const Decl {
    var best: ?*const Decl = null;
    for (d.decls) |*x| {
        if (x.kind == .test_ or !std.mem.eql(u8, x.name, name)) continue;
        const inside = x.parent != null;
        if (member) {
            if (!inside) continue;
        } else {
            if (x.kind == .member) continue;
            if (offset < x.scope.start or offset > x.scope.end) continue;
        }
        const b = best orelse {
            best = x;
            continue;
        };
        const size = x.scope.end - x.scope.start;
        const best_size = b.scope.end - b.scope.start;
        if (size < best_size or (size == best_size and x.at.start <= offset)) best = x;
    }
    return best;
}

fn helpEntry(name: []const u8) ?help.Entry {
    var found: ?help.Entry = null;
    for (help.entries) |e| {
        if (!std.mem.eql(u8, e.name, name)) continue;
        // A function is meant before a command or topic of the same name.
        if (e.kind == .function or e.kind == .stage) return e;
        if (found == null) found = e;
    }
    return found;
}

fn firstLine(d: *const Document, span: Span) []const u8 {
    var start: usize = @min(span.start, d.text.len);
    while (start > 0 and d.text[start - 1] != '\n') start -= 1;
    var end: usize = start;
    while (end < d.text.len and d.text[end] != '\n' and end - start < 200) end += 1;
    return std.mem.trim(u8, d.text[start..end], " \t\r{");
}

fn markdown(content: []const u8) Value {
    return object(.{ .kind = str("markdown"), .value = str(content) });
}

fn entryText(e: help.Entry) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    const usage = if (e.usage.len > 0) e.usage else e.name;
    out.print(mem.gpa, "```dksh\n{s}\n```\n{s}", .{ usage, e.summary }) catch oom();
    if (e.details.len > 0) out.print(mem.gpa, "\n\n{s}", .{e.details}) catch oom();
    if (e.example.len > 0) out.print(mem.gpa, "\n\n```dksh\n{s}\n```", .{e.example}) catch oom();
    for (e.more) |m| out.print(mem.gpa, "\n\n{s}\n\n```dksh\n{s}\n```", .{ m.title, m.example }) catch oom();
    return out.items;
}

/// The text after the `=` of a declaration, or "".
fn initializerOf(d: *const Document, x: *const Decl) []const u8 {
    if (x.kind != .variable and x.kind != .constant) return "";
    const whole = d.text[@min(x.whole.start, d.text.len)..@min(x.whole.end, d.text.len)];
    const eq = std.mem.indexOfScalar(u8, whole, '=') orelse return "";
    return std.mem.trimStart(u8, whole[eq + 1 ..], " \t\r\n");
}

fn declIndex(d: *const Document, x: *const Decl) usize {
    return (@intFromPtr(x) - @intFromPtr(d.decls.ptr)) / @sizeOf(Decl);
}

fn classNamed(d: *const Document, name: []const u8) ?usize {
    for (d.decls, 0..) |x, i| if (x.parent == null and x.kind == .class and std.mem.eql(u8, x.name, name)) return i;
    return null;
}

/// The class that `owner` is an instance of, as far as the file says: `self` inside a class, or a variable
/// declared as `var owner = Class(...)`.
fn classOfOwner(d: *const Document, owner: []const u8, offset: usize) ?usize {
    if (std.mem.eql(u8, owner, "self")) {
        var best: ?usize = null;
        for (d.decls, 0..) |x, i| {
            if (x.kind != .class or x.parent != null or offset < x.whole.start or offset > x.whole.end) continue;
            if (best == null or x.whole.end - x.whole.start < d.decls[best.?].whole.end - d.decls[best.?].whole.start) best = i;
        }
        return best;
    }
    const x = findDecl(d, owner, offset, false) orelse return null;
    if (x.kind == .class) return declIndex(d, x);
    const init = initializerOf(d, x);
    var n: usize = 0;
    while (n < init.len and isWord(init[n])) n += 1;
    if (n == 0 or n >= init.len or init[n] != '(') return null;
    return classNamed(d, init[0..n]);
}

/// The method or field `name` of the class `owner` is an instance of, looking in its parents too.
fn memberOfOwner(d: *const Document, owner: []const u8, name: []const u8, offset: usize) ?*const Decl {
    var ci = classOfOwner(d, owner, offset);
    var depth: usize = 0;
    while (ci) |c| : (depth += 1) {
        if (depth > 8) return null;
        for (d.decls) |*x| if (x.parent != null and x.parent.? == c and std.mem.eql(u8, x.name, name)) return x;
        const line = firstLine(d, d.decls[c].at);
        const at = std.mem.indexOf(u8, line, "extends") orelse return null;
        const rest = std.mem.trimStart(u8, line[at + 7 ..], " \t");
        var n: usize = 0;
        while (n < rest.len and isWord(rest[n])) n += 1;
        ci = classNamed(d, rest[0..n]);
    }
    return null;
}

fn hover(d: *const Document, offset: usize) Value {
    const w = wordAt(d.text, offset) orelse return .null_;
    var shown: ?[]const u8 = null;
    if (w.owner.len > 0) if (importedName(d, w.owner, w.name)) |hit| if (hit.at) |n| if (n.is_pub) {
        const comment = commentAbove(hit.m.text, n.start);
        const decl = lineAt(hit.m.text, n.start);
        const text = if (comment.len > 0) mem.print("```dksh\n{s}\n```\n{s}", .{ decl, comment }) else mem.print("```dksh\n{s}\n```", .{decl});
        return object(.{ .contents = markdown(text), .range = spanRange(d, w.start, w.end) });
    };
    if (w.owner.len > 0 and isGroup(w.owner)) {
        if (helpEntry(mem.print("{s}.{s}", .{ w.owner, w.name }))) |e| shown = entryText(e);
    } else if ((if (w.owner.len > 0) memberOfOwner(d, w.owner, w.name, offset) else null) orelse findDecl(d, w.name, offset, w.owner.len > 0)) |x| {
        shown = mem.print("```dksh\n{s}\n```", .{firstLine(d, x.at)});
    } else if (w.owner.len == 0) {
        if (helpEntry(w.name)) |e| shown = entryText(e);
    }
    const content = shown orelse return .null_;
    return object(.{ .contents = markdown(content), .range = spanRange(d, w.start, w.end) });
}

/// A file name as a `file://` address.
fn uriOfPath(path: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(mem.gpa, "file://") catch oom();
    for (path) |c| {
        if (std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "/-._~", c) != null) {
            out.append(mem.gpa, c) catch oom();
        } else out.print(mem.gpa, "%{X:0>2}", .{c}) catch oom();
    }
    return out.items;
}

fn importedRange(m: *const Imported, start: usize, end: usize) Value {
    const a = position(m.text, m.marks, start);
    const b = position(m.text, m.marks, end);
    return object(.{
        .start = object(.{ .line = int(a.line), .character = int(a.character) }),
        .end = object(.{ .line = int(b.line), .character = int(b.character) }),
    });
}

/// The imported file that `alias` names, and what it declares as `name` (null for the alias itself).
fn importedName(d: *const Document, alias: []const u8, name: []const u8) ?struct { m: *const Imported, at: ?ImportedName } {
    for (d.imported) |*m| {
        if (!std.mem.eql(u8, m.alias, alias)) continue;
        for (m.names) |n| if (std.mem.eql(u8, n.name, name)) return .{ .m = m, .at = n };
        return .{ .m = m, .at = null };
    }
    return null;
}

/// The comment lines just above a declaration, without their `#`.
fn commentAbove(text: []const u8, at: usize) []const u8 {
    var line_start = @min(at, text.len);
    while (line_start > 0 and text[line_start - 1] != '\n') line_start -= 1;
    var lines: std.ArrayList([]const u8) = .empty;
    var end = line_start;
    while (end > 0) {
        var s = end - 1;
        while (s > 0 and text[s - 1] != '\n') s -= 1;
        const l = std.mem.trim(u8, text[s .. end - 1], " \t\r");
        if (l.len == 0 or l[0] != '#') break;
        lines.append(mem.gpa, std.mem.trim(u8, l[1..], " ")) catch oom();
        end = s;
        if (lines.items.len >= 12) break;
    }
    var out: std.ArrayList(u8) = .empty;
    var i = lines.items.len;
    while (i > 0) {
        i -= 1;
        if (out.items.len > 0) out.append(mem.gpa, '\n') catch oom();
        out.appendSlice(mem.gpa, lines.items[i]) catch oom();
    }
    return out.items;
}

fn definition(uri: []const u8, d: *const Document, offset: usize) Value {
    const w = wordAt(d.text, offset) orelse return .null_;
    if (w.owner.len > 0) if (importedName(d, w.owner, w.name)) |hit| if (hit.at) |n| if (n.is_pub) {
        return object(.{ .uri = str(uriOfPath(hit.m.path)), .range = importedRange(hit.m, n.start, n.end) });
    };
    // The alias itself: the top of the file it names.
    if (w.owner.len == 0) if (importedName(d, w.name, "")) |hit| {
        return object(.{ .uri = str(uriOfPath(hit.m.path)), .range = importedRange(hit.m, 0, 0) });
    };
    if (w.owner.len > 0 and isGroup(w.owner)) return .null_;
    const x = (if (w.owner.len > 0) memberOfOwner(d, w.owner, w.name, offset) else null) orelse findDecl(d, w.name, offset, w.owner.len > 0) orelse return .null_;
    return object(.{ .uri = str(uri), .range = spanRange(d, x.at.start, x.at.end) });
}

// ------------------------------------------------------------------ references

/// Which bytes of `text` are code: not a comment, not a raw '…' string, not the plain text of a "…" string (an
/// interpolation `${ }` and `$name` inside it are code).
fn codeMask(text: []const u8) []bool {
    const out = mem.gpa.alloc(bool, text.len) catch oom();
    @memset(out, false);
    var i: usize = 0;
    maskCode(text, &i, out, false);
    return out;
}

fn maskCode(text: []const u8, i: *usize, out: []bool, interp: bool) void {
    var depth: usize = 0;
    while (i.* < text.len) {
        const c = text[i.*];
        if (c == '#' and (i.* == 0 or std.ascii.isWhitespace(text[i.* - 1]))) {
            while (i.* < text.len and text[i.*] != '\n') i.* += 1;
            continue;
        }
        if (c == '"') {
            maskString(text, i, out);
            continue;
        }
        if (c == '\'') {
            i.* += 1;
            while (i.* < text.len and text[i.*] != '\'') i.* += 1;
            i.* = @min(i.* + 1, text.len);
            continue;
        }
        if (interp) {
            if (c == '{') depth += 1;
            if (c == '}') {
                if (depth == 0) {
                    i.* += 1;
                    return;
                }
                depth -= 1;
            }
        }
        out[i.*] = true;
        i.* += 1;
    }
}

fn maskString(text: []const u8, i: *usize, out: []bool) void {
    const triple = std.mem.startsWith(u8, text[i.*..], "\"\"\"");
    i.* += if (triple) 3 else 1;
    while (i.* < text.len) {
        const c = text[i.*];
        if (c == '\\') {
            i.* = @min(i.* + 2, text.len);
            continue;
        }
        if (triple and std.mem.startsWith(u8, text[i.*..], "\"\"\"")) {
            i.* += 3;
            return;
        }
        if (!triple and c == '"') {
            i.* += 1;
            return;
        }
        if (c == '$' and i.* + 1 < text.len and text[i.* + 1] == '{') {
            i.* += 2;
            maskCode(text, i, out, true);
            continue;
        }
        if (c == '$' and i.* + 1 < text.len and (std.ascii.isAlphabetic(text[i.* + 1]) or text[i.* + 1] == '_')) {
            i.* += 1;
            while (i.* < text.len and isWord(text[i.*])) : (i.* += 1) out[i.*] = true;
            continue;
        }
        i.* += 1;
    }
}

/// Every place `name` is used where it means the declaration `x`: whole words in code, not after a dot, that
/// resolve to it. A word in a command's arguments that spells the same is counted too.
fn usesOf(d: *const Document, x: *const Decl) []const Span {
    var out: std.ArrayList(Span) = .empty;
    const mask = codeMask(d.text);
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, d.text, from, x.name)) |i| {
        from = i + 1;
        const e = i + x.name.len;
        if (i > 0 and isWord(d.text[i - 1])) continue;
        if (e < d.text.len and isWord(d.text[e])) continue;
        if (i > 0 and d.text[i - 1] == '.') continue;
        if (!mask[i] and x.at.start != i) continue;
        const found = findDecl(d, x.name, i, false) orelse continue;
        if (found != x) continue;
        if (out.items.len >= 10000) break;
        out.append(mem.gpa, .{ .file = d.file, .start = @intCast(i), .end = @intCast(e) }) catch oom();
    }
    return out.items;
}

/// The declaration under the cursor, for a use or for the declaration's own name; null for members and anything else.
fn declUnder(d: *const Document, offset: usize) ?*const Decl {
    const w = wordAt(d.text, offset) orelse return null;
    if (w.owner.len > 0) return null;
    const x = findDecl(d, w.name, offset, false) orelse return null;
    if (x.parent != null or x.kind == .test_) return null;
    return x;
}

fn references(uri: []const u8, d: *const Document, offset: usize, include_declaration: bool) Value {
    const x = declUnder(d, offset) orelse return .null_;
    const list = List.init();
    for (usesOf(d, x)) |s| {
        if (!include_declaration and s.start == x.at.start) continue;
        list.add(object(.{ .uri = str(uri), .range = spanRange(d, s.start, s.end) }));
    }
    return list.val();
}

fn highlights(d: *const Document, offset: usize) Value {
    const x = declUnder(d, offset) orelse return .null_;
    const list = List.init();
    for (usesOf(d, x)) |s| list.add(object(.{ .range = spanRange(d, s.start, s.end), .kind = int(if (s.start == x.at.start) 3 else 2) }));
    return list.val();
}

// ------------------------------------------------------------------ completion

/// The client can insert snippets (`textDocument.completion.completionItem.snippetSupport`).
var client_snippets = false;

/// The environment the server was started with (for `env.` names, PATH and `~`).
pub var environ: []const [*:0]const u8 = &.{};

/// The directory of a `file://` document, for relative paths.
fn documentDir(uri: []const u8) []const u8 {
    const prefix = "file://";
    if (!std.mem.startsWith(u8, uri, prefix)) return "";
    const path = uri[prefix.len..];
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < path.len) : (i += 1) {
        if (path[i] == '%' and i + 2 < path.len) {
            const v = std.fmt.parseInt(u8, path[i + 1 .. i + 3], 16) catch {
                out.append(mem.gpa, path[i]) catch oom();
                continue;
            };
            out.append(mem.gpa, v) catch oom();
            i += 2;
        } else out.append(mem.gpa, path[i]) catch oom();
    }
    const full = out.items;
    const slash = std.mem.lastIndexOfScalar(u8, full, '/') orelse return "";
    return if (slash == 0) "/" else full[0..slash];
}

fn completion(uri: []const u8, d: *const Document, offset: usize) Value {
    const decls = mem.gpa.alloc(complete.Decl, d.decls.len) catch oom();
    for (d.decls, 0..) |x, i| {
        decls[i] = .{
            .name = x.name,
            .kind = @enumFromInt(@intFromEnum(x.kind)),
            .at_start = x.at.start,
            .whole_start = x.whole.start,
            .whole_end = x.whole.end,
            .scope_start = x.scope.start,
            .scope_end = x.scope.end,
            .parent = x.parent,
        };
    }
    const result = complete.complete(.{
        .text = d.text,
        .decls = decls,
        .modules = d.modules,
        .offset = offset,
        .snippets = client_snippets,
        .environ = environ,
        .dir = documentDir(uri),
    });
    const list = List.init();
    const at = position(d.text, d.marks, @min(offset, d.text.len));
    for (result.items) |it| {
        const m = object(.{ .label = str(it.label), .kind = int(it.kind), .sortText = str(it.sort) });
        if (it.detail.len > 0) m.map.put("detail", str(it.detail));
        if (it.description.len > 0) m.map.put("labelDetails", object(.{ .description = str(it.description) }));
        const text = if (it.insert.len > 0) it.insert else it.label;
        if (it.range_start) |from| {
            const a = position(d.text, d.marks, @min(from, d.text.len));
            const range = object(.{
                .start = object(.{ .line = int(a.line), .character = int(a.character) }),
                .end = object(.{ .line = int(at.line), .character = int(at.character) }),
            });
            m.map.put("textEdit", object(.{ .range = range, .newText = str(text) }));
            m.map.put("filterText", str(it.label));
        } else if (it.insert.len > 0) {
            m.map.put("insertText", str(it.insert));
        }
        if (it.snippet) m.map.put("insertTextFormat", int(2));
        if (it.entry.len > 0) m.map.put("data", object(.{ .entry = str(it.entry) }));
        if (it.commit_dot) {
            const chars = List.init();
            chars.add(str("."));
            m.map.put("commitCharacters", chars.val());
        }
        list.add(m);
    }
    return object(.{ .isIncomplete = Value{ .bool_ = result.incomplete }, .items = list.val() });
}

/// `completionItem/resolve`: the documentation, which is not sent with every item.
fn resolveItem(item: ?Value) Value {
    const it = item orelse return .null_;
    if (it != .map) return it;
    if (text_(field(field(it, "data"), "entry"))) |name| {
        if (helpEntry(name)) |e| it.map.put("documentation", markdown(entryText(e)));
    }
    return it;
}

// ------------------------------------------------------------------ signatures

/// The call around `offset`: the name before its `(` and the argument number.
fn callAt(content: []const u8, offset: usize) ?struct { name: []const u8, argument: usize } {
    var depth: usize = 0;
    var commas: usize = 0;
    var i = @min(offset, content.len);
    const stop = i -| 4096;
    while (i > stop) {
        i -= 1;
        switch (content[i]) {
            ')', ']', '}' => depth += 1,
            '[', '{' => {
                if (depth == 0) return null;
                depth -= 1;
            },
            '(' => {
                if (depth > 0) {
                    depth -= 1;
                    continue;
                }
                var s = i;
                while (s > 0 and (isWord(content[s - 1]) or content[s - 1] == '.')) s -= 1;
                if (s == i) return null;
                return .{ .name = content[s..i], .argument = commas };
            },
            ',' => {
                if (depth == 0) commas += 1;
            },
            '"', '\'' => {
                const q = content[i];
                while (i > stop and content[i - 1] != q and content[i - 1] != '\n') i -= 1;
                i -|= 1;
            },
            else => {},
        }
    }
    return null;
}

/// `fn name(params)` of the declaration whose name starts at `at`: from `pub` or `fn` before the name to the
/// bracket that closes the parameters, so several declarations on a line do not run together. Without a
/// `(` after the name (a class), the line.
fn declHead(text: []const u8, at: usize) []const u8 {
    const line = lineBounds(text, @min(at, text.len));
    var start = @min(at, text.len);
    for ([_][]const u8{ "fn", "pub" }) |w| {
        var q = start;
        while (q > line.start and text[q - 1] == ' ') q -= 1;
        if (q >= line.start + w.len and std.mem.eql(u8, text[q - w.len .. q], w) and (q - w.len == line.start or !isWord(text[q - w.len - 1]))) start = q - w.len;
    }
    var i = @min(at, text.len);
    while (i < line.end and isWord(text[i])) i += 1;
    if (i >= line.end or text[i] != '(') return std.mem.trim(u8, text[line.start..line.end], " \t\r{");
    var depth: usize = 0;
    while (i < line.end) : (i += 1) {
        if (text[i] == '(') depth += 1;
        if (text[i] == ')') {
            depth -= 1;
            if (depth == 0) return text[start .. i + 1];
        }
    }
    return std.mem.trim(u8, text[start..line.end], " \t\r{");
}

fn signature(d: *const Document, offset: usize) Value {
    const call = callAt(d.text, offset) orelse return .null_;
    var label: []const u8 = "";
    var doc: []const u8 = "";
    const dot = std.mem.lastIndexOfScalar(u8, call.name, '.');
    if (dot) |at| {
        // `alias.name(`: a function of an imported file; `object.name(`: a method; `group.name(`: the library.
        const owner = call.name[0..at];
        const name = call.name[at + 1 ..];
        if (importedName(d, owner, name)) |hit| {
            const n = hit.at orelse return .null_;
            if (!n.is_pub) return .null_;
            label = declHead(hit.m.text, n.start);
            doc = commentAbove(hit.m.text, n.start);
        } else if (memberOfOwner(d, owner, name, offset)) |x| {
            if (x.kind != .method) return .null_;
            label = declHead(d.text, x.at.start);
        } else if (helpEntry(call.name)) |e| {
            if (e.usage.len == 0) return .null_;
            label = e.usage;
            doc = e.summary;
        } else return .null_;
    } else if (findDecl(d, call.name, offset, false)) |x| {
        if (x.kind != .function and x.kind != .class) return .null_;
        label = if (x.kind == .function) declHead(d.text, x.at.start) else firstLine(d, x.at);
    } else if (helpEntry(call.name)) |e| {
        if (e.usage.len == 0) return .null_;
        label = e.usage;
        doc = e.summary;
    } else return .null_;

    const parameters = List.init();
    if (std.mem.indexOfScalar(u8, label, '(')) |open| {
        // The parameters are split at the commas of the head itself, not those of a default like `[1, 2]`.
        var depth: usize = 0;
        var from = open + 1;
        var i = open;
        while (i < label.len) : (i += 1) {
            switch (label[i]) {
                '(', '[', '{' => depth += 1,
                ')', ']', '}' => {
                    depth -= 1;
                    if (depth == 0) break;
                },
                ',' => if (depth == 1) {
                    const name = std.mem.trim(u8, label[from..i], " ");
                    if (name.len > 0) parameters.add(object(.{ .label = str(name) }));
                    from = i + 1;
                },
                else => {},
            }
        }
        const name = std.mem.trim(u8, label[from..@min(i, label.len)], " ");
        if (name.len > 0) parameters.add(object(.{ .label = str(name) }));
    }
    const one = object(.{ .label = str(label), .parameters = parameters.val() });
    if (doc.len > 0) one.map.put("documentation", str(doc));
    const signatures = List.init();
    signatures.add(one);
    return object(.{ .signatures = signatures.val(), .activeSignature = int(0), .activeParameter = int(call.argument) });
}

// ------------------------------------------------------------------ symbols

fn symbolKind(kind: DeclKind) usize {
    return switch (kind) {
        .function, .test_ => 12,
        .method => 6,
        .class => 5,
        .enum_ => 10,
        .member => 22,
        .variable, .parameter => 13,
        .constant => 14,
        .module => 2,
    };
}

fn symbolValue(d: *const Document, x: Decl) Value {
    const whole_start = @min(x.whole.start, x.at.start);
    const whole_end = @max(x.whole.end, x.at.end);
    const name = if (x.kind == .test_) mem.print("test \"{s}\"", .{x.name}) else x.name;
    return object(.{
        .name = str(name),
        .kind = int(symbolKind(x.kind)),
        .range = spanRange(d, whole_start, whole_end),
        .selectionRange = spanRange(d, x.at.start, x.at.end),
        .children = Value{ .array = Value.newArray() },
    });
}

/// Declarations of the top level, with the members of classes and enums.
fn symbols(d: *const Document) Value {
    const list = List.init();
    var at: std.AutoHashMapUnmanaged(usize, Value) = .empty;
    for (d.decls, 0..) |x, i| {
        if (x.parent) |p| {
            const owner = at.get(p) orelse continue;
            owner.map.get("children").?.array.items.append(mem.gpa, symbolValue(d, x)) catch oom();
        } else {
            if (x.scope.end != std.math.maxInt(u32) or x.kind == .parameter) continue;
            const v = symbolValue(d, x);
            at.put(mem.gpa, i, v) catch oom();
            list.add(v);
        }
    }
    return list.val();
}

/// `textDocument/formatting`: one edit that replaces the whole document with
/// what `dksh fmt` writes (with `width` spaces per level, or tabs when it is 0), or none when it is formatted already or does not parse.
fn formatting(d: *const Document, width: u8) Value {
    const list = List.init();
    const name = source.get(d.file).name;
    const result = @import("fmt.zig").formatWith(name, d.text, width) catch return list.val();
    if (std.mem.eql(u8, result, d.text)) return list.val();
    // The end of the document, in UTF-16 units as announced: the last line and its length.
    var line: usize = 0;
    var from: usize = 0;
    for (d.text, 0..) |c, i| {
        if (c == '\n') {
            line += 1;
            from = i + 1;
        }
    }
    var units: usize = 0;
    var view = std.unicode.Utf8View.initUnchecked(d.text[from..]);
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| units += if (cp >= 0x10000) 2 else 1;
    list.add(object(.{
        .range = object(.{
            .start = object(.{ .line = int(0), .character = int(0) }),
            .end = object(.{ .line = int(line), .character = int(units) }),
        }),
        .newText = str(result),
    }));
    return list.val();
}

// ------------------------------------------------------------------ code actions

/// The text of the call `name(...)` starting at `at` (the name's first byte): the
/// arguments split at top-level commas and the offset after the closing `)`.
/// Null when the parentheses do not close on the same line.
fn callArgs(text: []const u8, at: usize, name_len: usize, out: *[3][]const u8) ?struct { count: usize, end: usize } {
    var i = at + name_len;
    if (i >= text.len or text[i] != '(') return null;
    i += 1;
    var depth: usize = 0;
    var count: usize = 0;
    var from = i;
    var quote: u8 = 0;
    while (i < text.len and text[i] != '\n') : (i += 1) {
        const c = text[i];
        if (quote != 0) {
            if (c == '\\') i += 1 else if (c == quote) quote = 0;
            continue;
        }
        switch (c) {
            '"', '\'' => quote = c,
            '(', '[', '{' => depth += 1,
            ')', ']', '}' => {
                if (depth == 0) {
                    if (c != ')') return null;
                    if (count >= 3) return null;
                    out[count] = std.mem.trim(u8, text[from..i], " \t");
                    return .{ .count = count + 1, .end = i + 1 };
                }
                depth -= 1;
            },
            ',' => if (depth == 0) {
                if (count >= 3) return null;
                out[count] = std.mem.trim(u8, text[from..i], " \t");
                count += 1;
                from = i + 1;
            },
            else => {},
        }
    }
    return null;
}

fn simpleOperand(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| if (!(isWord(c) or c == '.' or c == '$' or c == '"' or c == '\'' or c == '-' or c == ' ')) return false;
    return true;
}

fn allDigits(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}

fn addFix(d: *const Document, list: List, uri: []const u8, title: []const u8, start: usize, end: usize, new_text: []const u8) void {
    const edit = object(.{ .range = spanRange(d, start, end), .newText = str(new_text) });
    const edits = List.init();
    edits.add(edit);
    const change = object(.{ .textDocument = object(.{ .uri = str(uri), .version = .null_ }), .edits = edits.val() });
    const changes = List.init();
    changes.add(change);
    list.add(object(.{ .title = str(title), .kind = str("quickfix"), .edit = object(.{ .documentChanges = changes.val() }) }));
}

/// Quick fixes for the names the language dropped, on the lines of the range:
/// `$?` is `status`, `filter(` is `where(`, `contains(a, b)` is `b in a` and
/// `substr(s, 2, 3)` is `s[2..5]`. Only where the rewrite is certain.
fn codeActions(uri: []const u8, d: *const Document, first_line: usize, last_line: usize) Value {
    const list = List.init();
    const text = d.text;
    var from = offsetOf(text, d.marks, first_line, 0);
    const to = offsetOf(text, d.marks, last_line + 1, 0);
    while (from < to and from < text.len) : (from += 1) {
        const c = text[from];
        if (c == '#' and (from == 0 or text[from - 1] != '$')) {
            // the rest of a comment line is not code
            while (from < text.len and text[from] != '\n') from += 1;
            continue;
        }
        if (c == '$' and from + 1 < text.len and text[from + 1] == '?') {
            addFix(d, list, uri, "Replace `$?` with `status`", from, from + 2, "status");
            continue;
        }
        if (from > 0 and (isWord(text[from - 1]) or text[from - 1] == '.')) continue;
        var args: [3][]const u8 = undefined;
        if (std.mem.startsWith(u8, text[from..], "filter(")) {
            addFix(d, list, uri, "Replace `filter` with `where`", from, from + 6, "where");
        } else if (std.mem.startsWith(u8, text[from..], "contains(")) {
            const call = callArgs(text, from, 8, &args) orelse continue;
            if (call.count != 2 or !simpleOperand(args[0]) or !simpleOperand(args[1])) continue;
            addFix(d, list, uri, "Replace `contains(a, b)` with `b in a`", from, call.end, mem.print("{s} in {s}", .{ args[1], args[0] }));
        } else if (std.mem.startsWith(u8, text[from..], "substr(")) {
            const call = callArgs(text, from, 6, &args) orelse continue;
            if (call.count != 3 or !simpleOperand(args[0]) or !allDigits(args[1]) or !allDigits(args[2])) continue;
            const a = std.fmt.parseInt(u64, args[1], 10) catch continue;
            const n = std.fmt.parseInt(u64, args[2], 10) catch continue;
            addFix(d, list, uri, "Replace `substr(s, a, n)` with a slice", from, call.end, mem.print("{s}[{d}..{d}]", .{ args[0], a, a + n }));
        }
    }
    return list.val();
}

// ------------------------------------------------------------------ protocol

var shut_down = false;
var initialized = false;

fn initializeResult() Value {
    const dots = List.init();
    for ([_][]const u8{ ".", "$", ">", "/", "-", "\"" }) |c| dots.add(str(c));
    const parens = List.init();
    for ([_][]const u8{ "(", "," }) |c| parens.add(str(c));
    const quickfix = List.init();
    quickfix.add(str("quickfix"));
    return object(.{
        .capabilities = object(.{
            .positionEncoding = str("utf-16"),
            .textDocumentSync = int(1),
            .hoverProvider = Value{ .bool_ = true },
            .definitionProvider = Value{ .bool_ = true },
            .referencesProvider = Value{ .bool_ = true },
            .documentHighlightProvider = Value{ .bool_ = true },
            .documentSymbolProvider = Value{ .bool_ = true },
            .documentFormattingProvider = Value{ .bool_ = true },
            .codeActionProvider = object(.{ .codeActionKinds = quickfix.val() }),
            .completionProvider = object(.{ .triggerCharacters = dots.val(), .resolveProvider = Value{ .bool_ = true } }),
            .signatureHelpProvider = object(.{ .triggerCharacters = parens.val() }),
        }),
        .serverInfo = object(.{ .name = str("dksh"), .version = str(build_options.version) }),
    });
}

/// Handle one message. Returns the exit status once the client says `exit`.
fn handle(body: []const u8) ?u8 {
    var failure: json.Failure = undefined;
    const message = json.parse(body, &failure) orelse {
        replyError(.null_, -32700, "invalid JSON");
        return null;
    };
    const id = field(message, "id");
    const method = text_(field(message, "method")) orelse {
        // A response to us, or nonsense. We send no requests.
        if (id == null) replyError(.null_, -32600, "not a request");
        return null;
    };
    const params = field(message, "params");
    const doc = field(params, "textDocument");
    const uri = text_(field(doc, "uri")) orelse "";

    if (std.mem.eql(u8, method, "exit")) return if (shut_down) 0 else 1;
    // After `shutdown` nothing but `exit` is served.
    if (shut_down and id == null) return null;
    if (std.mem.eql(u8, method, "textDocument/didOpen")) {
        if (text_(field(doc, "text"))) |t| openDocument(uri, t);
        return null;
    }
    if (std.mem.eql(u8, method, "textDocument/didChange")) {
        // Whole documents only, as announced; the last change wins.
        const changes = field(params, "contentChanges") orelse return null;
        if (changes != .array or changes.array.items.items.len == 0) return null;
        const last = changes.array.items.items[changes.array.items.items.len - 1];
        // A document that was never opened (or is not tracked) is not made up out of a change.
        if (!documents.contains(uri)) return null;
        if (field(last, "range") == null) {
            if (text_(field(last, "text"))) |t| openDocument(uri, t);
        }
        return null;
    }
    if (std.mem.eql(u8, method, "textDocument/didClose")) {
        closeDocument(uri);
        return null;
    }

    // Everything else that matters is a request, which has an id.
    const request = id orelse return null;
    if (request != .int and request != .str) {
        replyError(.null_, -32600, "the id must be a number or a string");
        return null;
    }
    if (shut_down) {
        replyError(request, -32600, "the server is shut down; send `exit`");
        return null;
    }
    if (std.mem.eql(u8, method, "initialize")) {
        if (initialized) {
            replyError(request, -32600, "initialize was already sent");
            return null;
        }
        initialized = true;
        const snippet = field(field(field(field(field(params, "capabilities"), "textDocument"), "completion"), "completionItem"), "snippetSupport");
        client_snippets = snippet != null and snippet.? == .bool_ and snippet.?.bool_;
        reply(request, initializeResult());
        return null;
    }
    if (!initialized and !std.mem.eql(u8, method, "shutdown")) {
        replyError(request, -32002, "the server is not initialized: send `initialize` first");
        return null;
    }
    if (std.mem.eql(u8, method, "shutdown")) {
        shut_down = true;
        reply(request, .null_);
        return null;
    }

    if (std.mem.eql(u8, method, "completionItem/resolve")) {
        reply(request, resolveItem(params));
        return null;
    }

    if (std.mem.eql(u8, method, "textDocument/formatting")) {
        const d = documents.get(uri) orelse {
            reply(request, .null_);
            return null;
        };
        // The editor's own setting decides: spaces when it asks for spaces (its tab size, 1 to 8), else a tab.
        var width: u8 = 0;
        const options = field(params, "options");
        if (field(options, "insertSpaces")) |sp| {
            if (sp == .bool_ and sp.bool_) {
                const ts = field(options, "tabSize");
                width = if (ts != null and ts.? == .int) @intCast(std.math.clamp(ts.?.int, 1, 8)) else 4;
            }
        }
        reply(request, formatting(d, width));
        return null;
    }

    if (std.mem.eql(u8, method, "textDocument/codeAction")) {
        const d = documents.get(uri) orelse {
            reply(request, .null_);
            return null;
        };
        const r = field(params, "range");
        const a = number(field(field(r, "start"), "line"));
        const b = number(field(field(r, "end"), "line"));
        reply(request, codeActions(uri, d, @min(a, b), @max(a, b)));
        return null;
    }

    const known = [_][]const u8{ "textDocument/hover", "textDocument/definition", "textDocument/completion", "textDocument/signatureHelp", "textDocument/documentSymbol", "textDocument/references", "textDocument/documentHighlight" };
    for (known, 0..) |name, which| {
        if (!std.mem.eql(u8, method, name)) continue;
        const d = documents.get(uri) orelse {
            reply(request, .null_);
            return null;
        };
        const p = field(params, "position");
        const offset = offsetOf(d.text, d.marks, number(field(p, "line")), number(field(p, "character")));
        reply(request, switch (which) {
            0 => hover(d, offset),
            1 => definition(uri, d, offset),
            2 => completion(uri, d, offset),
            3 => signature(d, offset),
            5 => references(uri, d, offset, if (field(field(params, "context"), "includeDeclaration")) |v| (v == .bool_ and v.bool_) else false),
            6 => highlights(d, offset),
            else => symbols(d),
        });
        return null;
    }
    replyError(request, -32601, "method not supported");
    return null;
}

const Input = struct {
    buf: std.ArrayList(u8) = .empty,
    start: usize = 0,

    fn pending(in: *Input) []const u8 {
        return in.buf.items[in.start..];
    }

    fn fill(in: *Input) bool {
        if (in.start > 0) {
            const rest = in.buf.items.len - in.start;
            std.mem.copyForwards(u8, in.buf.items[0..rest], in.buf.items[in.start..]);
            in.buf.items.len = rest;
            in.start = 0;
        }
        var chunk: [16 * 1024]u8 = undefined;
        const n = sys.read(0, &chunk) catch return false;
        if (n == 0) return false;
        in.buf.appendSlice(mem.gpa, chunk[0..n]) catch oom();
        return true;
    }

    /// The next message body, or null at the end of input. Bytes that are not
    /// a well-formed header are passed over.
    fn next(in: *Input) ?[]const u8 {
        while (true) {
            const end = std.mem.indexOf(u8, in.pending(), "\r\n\r\n") orelse {
                if (in.pending().len > max_headers) in.start = in.buf.items.len - 3;
                if (!in.fill()) return null;
                continue;
            };
            const headers = in.pending()[0..end];
            const length = contentLength(headers);
            in.start += end + 4;
            const n = length orelse continue;
            if (n > max_message) {
                var left = n;
                while (left > 0) {
                    const take = @min(left, in.pending().len);
                    in.start += take;
                    left -= take;
                    if (left > 0 and !in.fill()) return null;
                }
                replyError(.null_, -32600, "message too large");
                continue;
            }
            while (in.pending().len < n) if (!in.fill()) return null;
            const body = mem.dupe(in.pending()[0..n]);
            in.start += n;
            return body;
        }
    }
};

fn contentLength(headers: []const u8) ?usize {
    const key = "content-length:";
    var lines = std.mem.splitSequence(u8, headers, "\r\n");
    var found: ?usize = null;
    while (lines.next()) |line| {
        // Junk before a header may share its line.
        const i = std.ascii.findIgnoreCase(line, key) orelse continue;
        found = std.fmt.parseInt(usize, std.mem.trim(u8, line[i + key.len ..], " \t"), 10) catch null;
    }
    return found;
}

/// Serve until the client says `exit` or closes the input.
pub fn run(env: []const [*:0]const u8) u8 {
    environ = env;
    resolver.warn_shadow = true;
    var in: Input = .{};
    while (in.next()) |body| {
        if (handle(body)) |status| return status;
    }
    return if (shut_down) 0 else 1;
}

test "lsp: positions are UTF-16" {
    const content = "a = \"é𝄞x\"\nb";
    const marks = index(content);
    const x = std.mem.indexOfScalar(u8, content, 'x').?;
    const p = position(content, marks, x);
    try std.testing.expectEqual(@as(usize, 0), p.line);
    try std.testing.expectEqual(@as(usize, 8), p.character);
    try std.testing.expectEqual(x, offsetOf(content, marks, 0, 8));
    try std.testing.expectEqual(content.len, offsetOf(content, marks, 9, 0));
    try std.testing.expectEqual(@as(usize, 1), position(content, marks, content.len).line);
}

test "lsp: marks agree with counting from the start" {
    var content: std.ArrayList(u8) = .empty;
    for (0..400) |i| content.appendSlice(mem.gpa, if (i % 90 == 89) "\n" else if (i % 3 == 0) "é𝄞" else "ab\xff") catch oom();
    const t = content.items;
    const marks = index(t);
    var i: usize = 0;
    var line: usize = 0;
    var units: usize = 0;
    while (i < t.len) {
        const p = position(t, marks, i);
        try std.testing.expectEqual(line, p.line);
        try std.testing.expectEqual(units, p.character);
        try std.testing.expectEqual(i, offsetOf(t, marks, line, units));
        const c = charAt(t, i);
        if (t[i] == '\n') {
            line += 1;
            units = 0;
        } else units += c.units;
        i += c.bytes;
    }
}

test "lsp: content length" {
    try std.testing.expectEqual(@as(?usize, 12), contentLength("Content-Type: x\r\nContent-Length: 12"));
    try std.testing.expectEqual(@as(?usize, 3), contentLength("junkcontent-length: 3"));
    try std.testing.expectEqual(@as(?usize, null), contentLength("Content-Length: -1"));
}
