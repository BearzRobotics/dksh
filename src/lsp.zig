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
const help = @import("helpdata.zig");
const build_options = @import("build_options");

const Value = value.Value;
const Span = ast.Span;

/// Larger messages are skipped unread.
const max_message = 16 * 1024 * 1024;
/// Larger documents are not checked.
const max_document = 512 * 1024;
const max_headers = 8 * 1024;
const max_documents = 256;
const max_diagnostics = 200;
const max_symbols = 5000;
/// How often a broken document is patched up to get a tree for the other
/// features.
const max_repairs = 12;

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
};

const Document = struct {
    text: []const u8,
    marks: []const Mark,
    file: u16,
    decls: []const Decl = &.{},
};

var documents: std.StringHashMapUnmanaged(*Document) = .empty;
/// Source slots of closed documents, to be used again: ids are limited.
var free_files: std.ArrayList(u16) = .empty;

const Collector = struct {
    text: []const u8,
    list: std.ArrayList(Decl) = .empty,
    scope: Span,
    parent: ?usize = null,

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
            .fn_decl => |f| _ = c.add(f.name, .function, c.nameIn(s.span, f.name), s.span),
            .class_decl => |k| {
                const at = c.add(k.name, .class, c.nameIn(s.span, k.name), s.span);
                c.scope = s.span;
                c.parent = at;
                for (k.fields) |f| _ = c.add(f.name, .variable, c.nameIn(f.span, f.name), f.span);
                for (k.methods) |m| _ = c.add(m.name, .method, c.nameIn(m.span, m.name), m.span);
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

fn addDiagnostic(d: *const Document, list: List, span: Span, severity: usize, code: ?hints.Code, message: []const u8, hint: []const u8) void {
    if (list.len() >= max_diagnostics) return;
    const start: usize = @min(span.start, d.text.len);
    var end: usize = @min(@max(span.end, span.start), d.text.len);
    if (end <= start) end = if (start < d.text.len) start + charAt(d.text, start).bytes else start;
    const full = if (hint.len > 0) mem.print("{s}\nhelp: {s}", .{ message, hint }) else message;
    const m = object(.{ .range = spanRange(d, start, end), .severity = int(severity), .source = str("dksh"), .message = str(full) });
    if (code) |c| m.map.put("code", str(hints.codeText(c)));
    list.add(m);
}

/// Replace the line holding `at` with spaces, or the nearest line before it
/// that has anything. False when there is nothing left to blank.
fn blankLine(text: []u8, at: usize) bool {
    var pos = @min(at, text.len);
    while (true) {
        var start = pos;
        while (start > 0 and text[start - 1] != '\n') start -= 1;
        var end = pos;
        while (end < text.len and text[end] != '\n') end += 1;
        if (std.mem.trim(u8, text[start..end], " \t\r").len > 0) {
            @memset(text[start..end], ' ');
            return true;
        }
        if (start == 0) return false;
        pos = start - 1;
    }
}

/// Parse and resolve, publish what is wrong, and keep the declarations.
fn analyze(uri: []const u8, d: *Document) void {
    const list = List.init();
    if (d.text.len > max_document) {
        addDiagnostic(d, list, .{ .file = d.file }, 2, null, "this file is too large to check", "");
        d.decls = &.{};
        return publish(uri, list);
    }

    var attempt: []const u8 = d.text;
    var stmts: ?[]const ast.Stmt = null;
    var repairs: usize = 0;
    while (true) {
        source.set(d.file, attempt);
        if (parser.parseFile(d.file)) |s| {
            stmts = s;
            break;
        } else |e| {
            const p = parser.diag;
            // Only the first error is reported: what follows a repair may be
            // the repair's own doing.
            if (repairs == 0) {
                var code = p.code;
                var hint: []const u8 = "";
                if (code == null) if (hints.parse(attempt, p.span.start, p.message)) |h| {
                    code = h.code;
                    hint = h.text;
                };
                addDiagnostic(d, list, p.span, 1, code, p.message, hint);
            }
            if (repairs == max_repairs or std.mem.indexOfScalar(u8, attempt, 0) != null) break;
            repairs += 1;
            if (e == error.Incomplete and repairs <= max_repairs / 2) {
                attempt = mem.print("{s}\n}}", .{attempt});
            } else {
                const copy = mem.gpa.dupe(u8, attempt) catch oom();
                if (!blankLine(copy, p.span.start)) break;
                attempt = copy;
            }
        }
    }
    source.set(d.file, d.text);

    // A document that could not be patched up has no names to offer.
    if (stmts) |s| {
        var c: Collector = .{ .text = d.text, .scope = .{ .file = d.file, .start = 0, .end = std.math.maxInt(u32) } };
        for (s) |st| c.stmt(st);
        d.decls = c.list.items;
        if (repairs == 0) for (resolver.resolve(s)) |r| {
            addDiagnostic(d, list, r.span, if (r.warning) 2 else 1, r.code, r.message, r.hint);
        };
    }
    publish(uri, list);
}

fn publish(uri: []const u8, list: List) void {
    send(object(.{ .jsonrpc = str("2.0"), .method = str("textDocument/publishDiagnostics"), .params = object(.{ .uri = str(uri), .diagnostics = list.val() }) }));
}

fn openDocument(uri: []const u8, content: []const u8) void {
    const d = documents.get(uri) orelse blk: {
        if (documents.count() >= max_documents) return;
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
    return out.items;
}

fn hover(d: *const Document, offset: usize) Value {
    const w = wordAt(d.text, offset) orelse return .null_;
    var shown: ?[]const u8 = null;
    if (w.owner.len > 0 and isGroup(w.owner)) {
        if (helpEntry(mem.print("{s}.{s}", .{ w.owner, w.name }))) |e| shown = entryText(e);
    } else if (findDecl(d, w.name, offset, w.owner.len > 0)) |x| {
        shown = mem.print("```dksh\n{s}\n```", .{firstLine(d, x.at)});
    } else if (w.owner.len == 0) {
        if (helpEntry(w.name)) |e| shown = entryText(e);
    }
    const content = shown orelse return .null_;
    return object(.{ .contents = markdown(content), .range = spanRange(d, w.start, w.end) });
}

fn definition(uri: []const u8, d: *const Document, offset: usize) Value {
    const w = wordAt(d.text, offset) orelse return .null_;
    if (w.owner.len > 0 and isGroup(w.owner)) return .null_;
    const x = findDecl(d, w.name, offset, w.owner.len > 0) orelse return .null_;
    return object(.{ .uri = str(uri), .range = spanRange(d, x.at.start, x.at.end) });
}

// ------------------------------------------------------------------ completion

/// CompletionItemKind numbers of the protocol.
fn completionKind(kind: DeclKind) usize {
    return switch (kind) {
        .function, .test_ => 3,
        .method => 2,
        .class => 7,
        .enum_ => 13,
        .member => 20,
        .variable, .parameter => 6,
        .constant => 21,
        .module => 9,
    };
}

fn completionItem(list: List, label: []const u8, kind: usize, detail: []const u8, doc: []const u8) void {
    const m = object(.{ .label = str(label), .kind = int(kind) });
    if (detail.len > 0) m.map.put("detail", str(detail));
    if (doc.len > 0) m.map.put("documentation", str(doc));
    list.add(m);
}

/// The environment the server was started with (for `env.` names, PATH and `~`).
pub var environ: []const [*:0]const u8 = &.{};

fn envValue(name: []const u8) ?[]const u8 {
    for (environ) |e| {
        const entry: []const u8 = std.mem.span(e);
        if (entry.len > name.len and entry[name.len] == '=' and std.mem.startsWith(u8, entry, name)) return entry[name.len + 1 ..];
    }
    return null;
}

/// True when `at` is inside a comment, or inside a quoted text outside any `${ }` or `$( )`.
fn inQuietText(text: []const u8, at: usize) bool {
    var i = at;
    while (i > 0 and text[i - 1] != '\n') i -= 1;
    var quote: u8 = 0;
    var depth: usize = 0; // nesting of ${ and $( inside the quote
    var k = i;
    while (k < at) : (k += 1) {
        const c = text[k];
        if (quote != 0 and depth == 0) {
            if (c == '\\' and quote == '"') {
                k += 1;
            } else if (c == quote) {
                quote = 0;
            } else if (quote == '"' and c == '$' and k + 1 < at and (text[k + 1] == '{' or text[k + 1] == '(')) {
                depth = 1;
                k += 1;
            }
        } else if (quote != 0) {
            if (c == '{' or c == '(') depth += 1;
            if (c == '}' or c == ')') depth -= 1;
        } else if (c == '"' or c == '\'') {
            quote = c;
        } else if (c == '#' and (k == i or text[k - 1] == ' ' or text[k - 1] == '\t')) {
            return true;
        }
    }
    return quote != 0 and depth == 0;
}

fn isPathChar(c: u8) bool {
    return isWord(c) or c == '.' or c == '/' or c == '~' or c == '-' or c == '+';
}

fn addFiles(list: List, word: []const u8) void {
    const slash = std.mem.lastIndexOfScalar(u8, word, '/') orelse return;
    const dir_part = word[0 .. slash + 1];
    const base = word[slash + 1 ..];
    var dir: []const u8 = dir_part;
    if (dir_part[0] == '~') dir = mem.print("{s}{s}", .{ envValue("HOME") orelse "", dir_part[1..] });
    const names = sys.listDir(mem.gpa, dir) catch return;
    var n: usize = 0;
    for (names) |name| {
        if (!std.mem.startsWith(u8, name, base)) continue;
        if (name[0] == '.' and !std.mem.startsWith(u8, base, ".")) continue;
        if (n >= 500) break;
        n += 1;
        const full = std.fs.path.join(mem.gpa, &.{ dir, name }) catch continue;
        const is_dir = sys.kindOf(mem.gpa, full) == .dir;
        completionItem(list, name, if (is_dir) 19 else 17, "", "");
        if (is_dir) list.array.items.getLast().map.put("insertText", str(mem.print("{s}/", .{name})));
    }
}

fn addPathCommands(list: List, prefix: []const u8) void {
    if (prefix.len == 0) return;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var dirs = std.mem.splitScalar(u8, envValue("PATH") orelse "/usr/bin:/bin", ':');
    var n: usize = 0;
    while (dirs.next()) |dir| {
        const names = sys.listDir(mem.gpa, if (dir.len == 0) "." else dir) catch continue;
        for (names) |name| {
            if (!std.mem.startsWith(u8, name, prefix) or seen.contains(name)) continue;
            if (n >= 300) return;
            const full = std.fs.path.join(mem.gpa, &.{ dir, name }) catch continue;
            if (!sys.isExecutable(mem.gpa, full)) continue;
            seen.put(mem.gpa, name, {}) catch oom();
            n += 1;
            completionItem(list, name, 17, "program", dir);
        }
    }
}

/// True when a command can start at `start`: the start of a line, or after `;`, `|`, `&&`, `||`, `{`, `$(`.
fn commandStart(text: []const u8, start: usize) bool {
    const before = std.mem.trimEnd(u8, text[0..start], " \t");
    if (before.len == 0) return true;
    const c = before[before.len - 1];
    if (c == '\n' or c == ';' or c == '{') return true;
    if (std.mem.endsWith(u8, before, "|>")) return false;
    if (c == '|' or std.mem.endsWith(u8, before, "&&") or std.mem.endsWith(u8, before, "$(")) return true;
    return false;
}

fn completion(d: *const Document, offset: usize) Value {
    const list = List.init();
    const at = @min(offset, d.text.len);
    if (inQuietText(d.text, at)) return list.val();
    var start = at;
    while (start > 0 and isWord(d.text[start - 1])) start -= 1;
    const before = std.mem.trimEnd(u8, d.text[0..start], " \t");
    const dot = start > 0 and d.text[start - 1] == '.';

    var pstart = at;
    while (pstart > 0 and isPathChar(d.text[pstart - 1])) pstart -= 1;
    const pathword = d.text[pstart..at];
    if (std.mem.indexOfScalar(u8, pathword, '/') != null) {
        addFiles(list, pathword);
        return list.val();
    }

    if (dot) {
        var o = start - 1;
        while (o > 0 and isWord(d.text[o - 1])) o -= 1;
        const owner = d.text[o .. start - 1];
        if (std.mem.eql(u8, owner, "env")) {
            for (environ) |e| {
                const entry: []const u8 = std.mem.span(e);
                const eq = std.mem.indexOfScalar(u8, entry, '=') orelse continue;
                if (eq > 0) completionItem(list, entry[0..eq], 6, "environment variable", "");
            }
        }
        for (help.entries) |e| {
            if (e.name.len > owner.len + 1 and std.mem.startsWith(u8, e.name, owner) and e.name[owner.len] == '.' and isGroup(owner)) {
                completionItem(list, e.name[owner.len + 1 ..], 3, e.usage, e.summary);
            }
        }
        for (d.decls) |x| {
            const p = x.parent orelse continue;
            if (std.mem.eql(u8, d.decls[p].name, owner)) completionItem(list, x.name, completionKind(x.kind), "", "");
        }
        if (list.len() == 0 and !isGroup(owner)) {
            for ([_][]const u8{ "year", "month", "day", "hour", "minute", "second", "nanosecond", "offset", "weekday", "unix" }) |f| completionItem(list, f, 5, "field of a date", "");
            for ([_][]const u8{ "test", "match", "matchAll", "replace", "split" }) |m| completionItem(list, m, 2, "method of a regex", "");
        }
    } else if (std.mem.endsWith(u8, before, "|>")) {
        for (help.entries) |e| if (e.kind == .stage) completionItem(list, e.name, 3, e.usage, e.summary);
        addDecls(list, d, at, true);
    } else if (start > 0 and d.text[start - 1] == '$') {
        addDecls(list, d, at, false);
        completionItem(list, "env", 6, "the environment", "");
        completionItem(list, "args", 6, "the script's arguments", "");
    } else {
        addDecls(list, d, at, false);
        for (parser.keywords) |k| completionItem(list, k, 14, "", "");
        // read only where the grammar expects them, but worth offering
        for ([_][]const u8{ "else", "catch", "finally", "extends", "in", "orelse", "as", "pub", "true", "false", "null" }) |k| completionItem(list, k, 14, "", "");
        for (help.entries) |e| {
            if (std.mem.indexOfScalar(u8, e.name, '.') != null) continue;
            const kind: usize = switch (e.kind) {
                .function => 3,
                .command => 1,
                .group => 9,
                else => continue,
            };
            completionItem(list, e.name, kind, e.usage, e.summary);
        }
        if (commandStart(d.text, start)) addPathCommands(list, d.text[start..at]);
    }
    return list.val();
}

fn addDecls(list: List, d: *const Document, offset: usize, functions_only: bool) void {
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (d.decls) |x| {
        if (x.parent != null or x.kind == .test_) continue;
        if (offset < x.scope.start or offset > x.scope.end) continue;
        if (functions_only and x.kind != .function) continue;
        if (seen.contains(x.name)) continue;
        seen.put(mem.gpa, x.name, {}) catch oom();
        completionItem(list, x.name, completionKind(x.kind), "", "");
    }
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

fn signature(d: *const Document, offset: usize) Value {
    const call = callAt(d.text, offset) orelse return .null_;
    var label: []const u8 = "";
    var doc: []const u8 = "";
    if (findDecl(d, call.name, offset, false)) |x| {
        if (x.kind != .function and x.kind != .class) return .null_;
        label = firstLine(d, x.at);
    } else if (helpEntry(call.name)) |e| {
        if (e.usage.len == 0) return .null_;
        label = e.usage;
        doc = e.summary;
    } else return .null_;

    const parameters = List.init();
    if (std.mem.indexOfScalar(u8, label, '(')) |open| {
        const close = std.mem.lastIndexOfScalar(u8, label, ')') orelse label.len;
        if (close > open) {
            var it = std.mem.splitScalar(u8, label[open + 1 .. close], ',');
            while (it.next()) |p| {
                const name = std.mem.trim(u8, p, " ");
                if (name.len > 0) parameters.add(object(.{ .label = str(name) }));
            }
        }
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

fn initializeResult() Value {
    const dots = List.init();
    for ([_][]const u8{ ".", "$", ">", "/" }) |c| dots.add(str(c));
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
            .documentSymbolProvider = Value{ .bool_ = true },
            .documentFormattingProvider = Value{ .bool_ = true },
            .codeActionProvider = object(.{ .codeActionKinds = quickfix.val() }),
            .completionProvider = object(.{ .triggerCharacters = dots.val() }),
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
    if (std.mem.eql(u8, method, "textDocument/didOpen")) {
        if (text_(field(doc, "text"))) |t| openDocument(uri, t);
        return null;
    }
    if (std.mem.eql(u8, method, "textDocument/didChange")) {
        // Whole documents only, as announced; the last change wins.
        const changes = field(params, "contentChanges") orelse return null;
        if (changes != .array or changes.array.items.items.len == 0) return null;
        const last = changes.array.items.items[changes.array.items.items.len - 1];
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
    if (std.mem.eql(u8, method, "initialize")) {
        reply(request, initializeResult());
        return null;
    }
    if (std.mem.eql(u8, method, "shutdown")) {
        shut_down = true;
        reply(request, .null_);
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

    const known = [_][]const u8{ "textDocument/hover", "textDocument/definition", "textDocument/completion", "textDocument/signatureHelp", "textDocument/documentSymbol" };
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
            2 => completion(d, offset),
            3 => signature(d, offset),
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
