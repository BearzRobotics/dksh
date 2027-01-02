// SPDX-License-Identifier: GPL-2.0-or-later
//! The stages that may follow `|>`. Those that work row by row are lazy on a
//! sequence; given a list they give a list. See docs/PLAN-stages.md.

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const value = @import("value.zig");
const builtins = @import("builtins.zig");
const json = @import("json.zig");
const hints = @import("hints.zig");
const csv = @import("csv.zig");
const zsv = @import("zsv.zig");
const formats = @import("formats.zig");
const seq = @import("seq.zig");
const structured = @import("structured.zig");
const table = @import("table.zig");
const sys = @import("sys.zig");
const extra = @import("stages2.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;

pub const names = [_][]const u8{
    "where",   "first",  "last",   "skip",    "uniq",    "any",     "all",       "compact",
    "select",  "reject", "get",    "columns", "sortBy",  "groupBy", "reverse",   "map",
    "each",    "insert", "update", "rename",  "default", "flatten", "enumerate", "append",
    "prepend", "merge",  "zip",    "count",   "measure", "reduce",  "schema",    "tap",
    "from",    "to",     "lines",  "table",   "list",    "drop",    "takeWhile", "skipWhile",
    "chunks",  "window", "find",   "upsert",
} ++ extra.names;

pub fn isStage(name: []const u8) bool {
    for (names) |s| if (std.mem.eql(u8, s, name)) return true;
    return false;
}

/// The stages that also work as a function with the list first, `where(items, .a > 1)`
/// being `items |> where(.a > 1)`: the ones that take a field or a function of the item.
pub const item_stages = [_][]const u8{ "where", "reject", "select", "sortBy", "groupBy", "uniq", "any", "all", "each", "map" };

pub fn isItemStage(name: []const u8) bool {
    for (item_stages) |s| if (std.mem.eql(u8, s, name)) return true;
    return false;
}

fn oom() noreturn {
    @panic("out of memory");
}

fn push(a: *value.Array, v: Value) void {
    a.items.append(mem.gpa, v) catch oom();
}

/// A new list that shows and names files as `like` did.
pub fn listLike(like: ?*const value.Array) *value.Array {
    const a = Value.newArray();
    if (like) |l| {
        a.columns = l.columns;
        a.path_key = l.path_key;
        a.units = l.units;
    }
    return a;
}

pub fn isTotal(v: Value) bool {
    if (v != .map) return false;
    const t = v.map.get("total") orelse return false;
    return t == .bool_ and t.bool_;
}

pub fn isRecord(v: Value) bool {
    return v == .map or v == .object;
}

fn has(v: Value, name: []const u8) ?Value {
    return switch (v) {
        .map => |m| m.get(name),
        .object => |o| o.fields.get(name),
        else => null,
    };
}

/// `a.b` reaches inside, unless a field has that very name.
fn lookupPath(v: Value, path: []const u8) ?Value {
    if (has(v, path)) |found| return found;
    const dot = std.mem.indexOfScalar(u8, path, '.') orelse return null;
    const head = has(v, path[0..dot]) orelse return null;
    return lookupPath(head, path[dot + 1 ..]);
}

fn fieldsText(v: Value) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    const keys = switch (v) {
        .map => |m| m.m.keys(),
        .object => |o| o.fields.keys(),
        else => return "",
    };
    for (keys, 0..) |k, i| {
        if (i == 12) {
            out.appendSlice(mem.gpa, ", ...") catch oom();
            break;
        }
        if (i > 0) out.appendSlice(mem.gpa, ", ") catch oom();
        out.appendSlice(mem.gpa, k) catch oom();
    }
    return out.items;
}

// ------------------------------------------------------------ misspelt fields

/// Letters to add, remove or change to get from `a` to `b`.
fn distance(a: []const u8, b: []const u8) usize {
    var row: [65]usize = undefined;
    if (a.len > 64 or b.len > 64) return 64;
    for (0..b.len + 1) |j| row[j] = j;
    for (a, 1..) |x, i| {
        var diagonal = row[0];
        row[0] = i;
        for (b, 1..) |y, j| {
            const above = row[j];
            const change = diagonal + @intFromBool(std.ascii.toLower(x) != std.ascii.toLower(y));
            row[j] = @min(change, @min(above, row[j - 1]) + 1);
            diagonal = above;
        }
    }
    return row[b.len];
}

/// ", did you mean `size`?" when a field's name is close to `name`.
fn suggestion(name: []const u8, record: Value) []const u8 {
    const keys = switch (record) {
        .map => |m| m.m.keys(),
        .object => |o| o.fields.keys(),
        else => return "",
    };
    var best: ?[]const u8 = null;
    var best_distance: usize = if (name.len < 4) 2 else 3;
    for (keys) |k| {
        const d = distance(name, k);
        if (d < best_distance and d < name.len) {
            best = k;
            best_distance = d;
        }
    }
    return if (best) |b| mem.print(" (did you mean `{s}`?)", .{b}) else "";
}

/// A `.field` expression failed over a null: if this record lacks one of the
/// fields it reads, say so. Records may well differ, so this only adds to an
/// error that was happening anyway.
pub fn explain(ip: *Interp, decl: *const ast.FnDecl, item: Value) void {
    if (ip.err.object != null or ip.err.kind != .plain) return;
    if (std.mem.indexOf(u8, ip.err.message, "null") == null) return;
    if (std.mem.startsWith(u8, ip.err.message, "no field `")) return;
    for (decl.item_paths) |path| {
        var at = item;
        var parts = std.mem.splitScalar(u8, path, '.');
        while (parts.next()) |part| {
            if (at != .map) break;
            at = at.map.get(part) orelse {
                const where = at;
                const hint = suggestion(part, where);
                const name = path[0 .. (parts.index orelse path.len + 1) - 1];
                const about = if (hint.len > 0) hint else mem.print(" (it has: {s})", .{fieldsText(where)});
                ip.err.message = mem.print("no field `{s}` in this record{s}: {s}", .{ name, about, ip.err.message });
                ip.err.code = .missing_field;
                ip.err.hint = "";
                return;
            };
        }
    }
}

/// A field that no record at all has is a mistake, not an empty result.
pub const Check = struct {
    names: []const []const u8,
    found: []bool,
    records: bool = false,
    sample: ?Value = null,
    span: Span,

    pub fn create(wanted: []const []const u8, span: Span) ?*Check {
        if (wanted.len == 0) return null;
        const c = mem.gpa.create(Check) catch oom();
        const found = mem.gpa.alloc(bool, wanted.len) catch oom();
        @memset(found, false);
        c.* = .{ .names = wanted, .found = found, .span = span };
        return c;
    }

    pub fn see(c: *Check, item: Value) void {
        if (!isRecord(item) or isTotal(item)) return;
        c.records = true;
        for (c.names, c.found) |n, *f| {
            if (!f.* and lookupPath(item, n) != null) f.* = true;
        }
        if (c.sample == null) c.sample = item;
    }

    /// At the end of the items.
    pub fn done(c: *Check, ip: *Interp) Error!void {
        if (!c.records) return;
        for (c.names, c.found) |n, f| {
            if (!f) return ip.raise(c.span, "no record has a field `{s}`{s}; they have: {s}", .{ n, suggestion(n, c.sample.?), fieldsText(c.sample.?) });
        }
    }
};

fn see(c: ?*Check, item: Value) void {
    if (c) |check| check.see(item);
}

fn done(ip: *Interp, c: ?*Check) Error!void {
    if (c) |check| try check.done(ip);
}

/// The fields a `.field` argument reads.
pub fn fieldsUsed(f: Value) []const []const u8 {
    return if (f == .func) f.func.decl.item_fields else &.{};
}

/// The name in a `.name` argument (`.a.b` too), or in a string.
pub fn fieldName(ip: *Interp, name: []const u8, v: Value, span: Span) Error![]const u8 {
    if (v == .str) return v.str;
    if (v == .func) {
        const d = v.func.decl;
        if (d.params.len == 1 and std.mem.eql(u8, d.params[0].name, structured.item_name)) {
            if (d.body[0].kind.return_) |e| {
                var parts: std.ArrayList([]const u8) = .empty;
                var at = e;
                while (at.kind == .member) : (at = at.kind.member.obj) {
                    parts.insert(mem.gpa, 0, at.kind.member.name) catch oom();
                }
                if (parts.items.len > 0 and at.kind == .ident and std.mem.eql(u8, at.kind.ident, structured.item_name)) {
                    return std.mem.join(mem.gpa, ".", parts.items) catch oom();
                }
            }
        }
    }
    return ip.raise(span, "{s} takes field names: `.name` or \"name\"", .{name});
}

fn fieldNames(ip: *Interp, name: []const u8, args: []const Value, span: Span) Error![]const []const u8 {
    if (args.len == 0) return ip.raise(span, "{s} needs field names, as in {s}(.name)", .{ name, name });
    const out = mem.gpa.alloc([]const u8, args.len) catch oom();
    for (args, out) |a, *n| n.* = try fieldName(ip, name, a, span);
    return out;
}

pub fn needCall(ip: *Interp, f: Value, span: Span) Error!void {
    switch (f) {
        .func, .native, .bound, .class => {},
        else => return ip.raise(span, "expected a function or `.field`, got {s}", .{f.typeName()}),
    }
}

pub fn isCall(f: Value) bool {
    return f == .func or f == .native or f == .bound or f == .class;
}

pub fn pick(ip: *Interp, wanted: []const []const u8, item: Value, span: Span) Error!Value {
    if (!isRecord(item)) return ip.raise(span, "select needs records, got {s}", .{item.typeName()});
    const out = Value.newMap();
    for (wanted) |n| out.put(n, lookupPath(item, n) orelse Value.null_);
    return .{ .map = out };
}

/// Does `where` keep this item?
pub fn keep(ip: *Interp, f: Value, item: Value, span: Span) Error!bool {
    const r = try ip.callValue(f, &.{item}, span);
    if (r != .bool_) {
        const e = ip.raise(span, "where needs true or false, got {s}", .{r.typeName()});
        if (f == .func) explain(ip, f.func.decl, item);
        return e;
    }
    return r.bool_;
}

// ------------------------------------------------------------- row by row

/// Does a record, or a plain item, show the text anywhere (ignoring case)?
fn hits(item: Value, text: []const u8) bool {
    switch (item) {
        .map => |m| {
            var it = m.m.iterator();
            while (it.next()) |e| if (textHas(value.toDisplayString(e.value_ptr.*), text)) return true;
            return false;
        },
        .object => |o| {
            var it = o.fields.iterator();
            while (it.next()) |e| if (textHas(value.toDisplayString(e.value_ptr.*), text)) return true;
            return false;
        },
        else => return textHas(value.toDisplayString(item), text),
    }
}

fn textHas(hay: []const u8, needle: []const u8) bool {
    if (needle.len > hay.len) return false;
    var i: usize = 0;
    while (i + needle.len <= hay.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(hay[i .. i + needle.len], needle)) return true;
    }
    return false;
}

/// The condition of `takeWhile` and `skipWhile` for one item.
fn condition(ip: *Interp, f: Value, item: Value, span: Span) Error!bool {
    const r = try ip.callValue(f, &.{item}, span);
    if (r != .bool_) {
        const e = ip.raise(span, "the condition must be true or false, got {s}", .{r.typeName()});
        if (f == .func) explain(ip, f.func.decl, item);
        return e;
    }
    return r.bool_;
}

pub const OpKind = enum { skip, uniq, compact, reject, get, insert, update, rename, default, flatten, enumerate, append, prepend, merge, zip, tap, jsonl, csv, lines, takeWhile, skipWhile, chunks, window, find, upsert, drop };

/// What `from("csv")`, `("tsv")` and `("zsv")` keep between lines of a stream.
pub const Reader = struct {
    kind: enum { csv, tsv, zsv },
    types: bool,
    names: ?[]const []const u8 = null,
    zh: ?zsv.Header = null,
    /// The line of the stream the next row starts on.
    line: usize = 1,
    quoted: std.ArrayList(bool) = .empty,
};

pub const Op = struct {
    kind: OpKind,
    rd: ?*Reader = null,
    source: *seq.Seq,
    args: []const Value = &.{},
    names: []const []const u8 = &.{},
    span: Span,
    check: ?*Check = null,
    /// Items counted so far, or still to skip.
    n: usize = 0,
    /// Items waiting to be given out.
    queue: std.ArrayList(Value) = .empty,
    at: usize = 0,
    /// Items held back by `chunks`, `window` and `drop`: `buf[head..]`.
    buf: std.ArrayList(Value) = .empty,
    head: usize = 0,
    started: bool = false,
    drained: bool = false,
    seen: std.StringHashMapUnmanaged(void) = .empty,

    /// Which columns to show, from those of the source.
    pub fn columns(o: *const Op, source_columns: ?[]const []const u8) ?[]const []const u8 {
        if (o.kind == .csv) return if (o.rd) |r| r.names else null;
        const c = source_columns orelse return null;
        var out: std.ArrayList([]const u8) = .empty;
        switch (o.kind) {
            .skip, .uniq, .compact, .tap, .default, .update, .takeWhile, .skipWhile, .find, .drop => return c,
            .reject => {
                outer: for (c) |name| {
                    for (o.names) |n| if (std.mem.eql(u8, n, name)) continue :outer;
                    out.append(mem.gpa, name) catch oom();
                }
            },
            .insert => {
                out.appendSlice(mem.gpa, c) catch oom();
                out.append(mem.gpa, o.names[0]) catch oom();
            },
            .rename => for (c) |name| {
                out.append(mem.gpa, if (std.mem.eql(u8, name, o.names[0])) o.names[1] else name) catch oom();
            },
            else => return null,
        }
        return out.items;
    }
};

fn copyMap(ip: *Interp, o: *const Op, item: Value, what: []const u8) Error!*value.Map {
    const out = Value.newMap();
    switch (item) {
        .map => |m| {
            var it = m.m.iterator();
            while (it.next()) |e| out.put(e.key_ptr.*, e.value_ptr.*);
        },
        .object => |obj| {
            var it = obj.fields.iterator();
            while (it.next()) |e| out.put(e.key_ptr.*, e.value_ptr.*);
        },
        else => return ip.raise(o.span, "{s} needs records, got {s}", .{ what, item.typeName() }),
    }
    return out;
}

/// A text that is equal exactly when two values are.
/// A float with no fraction as the int it equals, so that `uniq` agrees with `==`.
fn sameNumber(v: Value) Value {
    if (v != .float or v.float != @floor(v.float) or !(@abs(v.float) < 0x1p63)) return v;
    return .{ .int = @intFromFloat(v.float) };
}

fn identity(out: *std.ArrayList(u8), v: Value, depth: usize) void {
    out.appendSlice(mem.gpa, v.typeName()) catch oom();
    out.append(mem.gpa, ':') catch oom();
    switch (v) {
        .str => |s| out.print(mem.gpa, "{d}:{s}", .{ s.len, s }) catch oom(),
        .array => |a| {
            if (depth > 64) return;
            for (a.items.items) |x| identity(out, x, depth + 1);
            out.append(mem.gpa, ']') catch oom();
        },
        .map => |m| {
            if (depth > 64) return;
            const keys = mem.gpa.dupe([]const u8, m.m.keys()) catch oom();
            std.mem.sort([]const u8, keys, {}, struct {
                fn less(_: void, a: []const u8, b: []const u8) bool {
                    return std.mem.lessThan(u8, a, b);
                }
            }.less);
            for (keys) |k| {
                out.print(mem.gpa, "{d}:{s}=", .{ k.len, k }) catch oom();
                identity(out, m.get(k).?, depth + 1);
            }
            out.append(mem.gpa, '}') catch oom();
        },
        .object => |p| out.print(mem.gpa, "{x}", .{@intFromPtr(p)}) catch oom(),
        .func => |p| out.print(mem.gpa, "{x}", .{@intFromPtr(p)}) catch oom(),
        else => out.appendSlice(mem.gpa, value.toDisplayString(v)) catch oom(),
    }
    out.append(mem.gpa, ';') catch oom();
}

/// The lists in `args` spliced, other values as they are.
fn spliced(out: *std.ArrayList(Value), args: []const Value) void {
    for (args) |a| {
        if (a == .array) out.appendSlice(mem.gpa, a.array.items.items) catch oom() else out.append(mem.gpa, a) catch oom();
    }
}

fn pull(ip: *Interp, o: *Op) Error!?Value {
    if (o.drained) return null;
    const v = try seq.next(ip, o.source, o.span);
    if (v == null) o.drained = true;
    return v;
}

/// One row of CSV text: the next line, and more of them while a quoted field is
/// open. Null at the end of the stream.
fn readerLine(ip: *Interp, o: *Op, r: *Reader, quoting: bool) Error!?[]const u8 {
    const name = @tagName(r.kind);
    const first = (try pull(ip, o)) orelse return null;
    if (first != .str) return ip.raise(o.span, "{s} needs lines of text, got {s}", .{ fromLabel(name), first.typeName() });
    const start = r.line;
    r.line += 1;
    var text = first.str;
    if (!quoting) return text;
    var open = std.mem.count(u8, text, "\"") % 2 == 1;
    if (!open) return text;
    var joined: std.ArrayList(u8) = .empty;
    joined.appendSlice(mem.gpa, text) catch oom();
    while (open) {
        const more = (try pull(ip, o)) orelse return ip.raise(o.span, "{s}: line {d}: a quoted field is not closed", .{ fromLabel(name), start });
        if (more != .str) return ip.raise(o.span, "{s} needs lines of text, got {s}", .{ fromLabel(name), more.typeName() });
        r.line += 1;
        joined.append(mem.gpa, '\n') catch oom();
        joined.appendSlice(mem.gpa, more.str) catch oom();
        if (std.mem.count(u8, more.str, "\"") % 2 == 1) open = !open;
    }
    text = joined.items;
    return text;
}

/// The next record of `from("csv")` and its kin over a stream of lines.
fn badJsonRecord(ip: *Interp, o: *Op, text: []const u8, failure: json.Failure) Error {
    const at = hints.lineColumn(text, failure.offset);
    return ip.raiseHint(.bad_data, hints.dataHint("JSON", text, 1, at.col, failure.message), o.span, "from(\"jsonl\"): record {d} is not valid JSON, at column {d}: {s}", .{ o.n, at.col, failure.message });
}

fn readerStep(ip: *Interp, o: *Op) Error!?Value {
    const r = o.rd.?;
    const name = @tagName(r.kind);
    const quoting = r.kind != .tsv;
    const sep: u8 = if (r.kind == .tsv) '\t' else ',';
    while (true) {
        const at = r.line;
        var text = (try readerLine(ip, o, r, quoting)) orelse return null;
        var failure: csv.Failure = undefined;
        if (r.names == null) {
            if (std.mem.startsWith(u8, text, "\xef\xbb\xbf")) text = text[3..];
            if (r.kind == .zsv) {
                const h = try zsv.header(ip, text, o.span);
                r.zh = h;
                const cols = mem.gpa.alloc([]const u8, h.columns.len) catch oom();
                for (h.columns, cols) |c, *n| n.* = c.name;
                r.names = cols;
                if (cols.len == 0) {
                    o.drained = true;
                    return null;
                }
                continue;
            }
            var pos: usize = 0;
            var line = at;
            const cells = (csv.row(sep, quoting, text, &pos, &line, null, &failure) catch
                return ip.raiseHint(.bad_data, hints.dataHint("CSV", "", failure.line, 1, failure.message), o.span, "{s}: line {d}: {s}", .{ fromLabel(name), failure.line, failure.message })) orelse &[_][]const u8{""};
            for (cells, 0..) |c, i| {
                for (cells[0..i]) |other| if (std.mem.eql(u8, c, other))
                    return ip.raise(o.span, "{s}: line 1: two fields are named \"{s}\"", .{ fromLabel(name), c });
            }
            r.names = cells;
            continue;
        }
        const cols = r.names.?;
        const blank = [_][]const u8{""};
        r.quoted.clearRetainingCapacity();
        var fields: []const []const u8 = &blank;
        if (text.len == 0) {
            r.quoted.append(mem.gpa, false) catch oom();
        } else {
            var pos: usize = 0;
            var line = at;
            fields = (csv.row(sep, quoting, text, &pos, &line, &r.quoted, &failure) catch
                return ip.raiseHint(.bad_data, hints.dataHint("CSV", "", failure.line, 1, failure.message), o.span, "{s}: line {d}: {s}", .{ fromLabel(name), failure.line, failure.message })) orelse &blank;
        }
        const quoted = r.quoted.items;
        // A blank line is no record (unless there is only one column).
        if (fields.len == 1 and fields[0].len == 0 and cols.len > 1 and (r.kind != .zsv or !quoted[0])) continue;
        if (fields.len != cols.len) return ip.raiseHint(.bad_data, hints.dataHint("CSV", "", at, 1, "fields"), o.span, "{s}: line {d}: {d} fields where the first line has {d}", .{ fromLabel(name), at, fields.len, cols.len });
        if (r.zh) |h| return .{ .map = try zsv.record(ip, h, fields, quoted, at, false, o.span) };
        const m = Value.newMap();
        for (cols, fields, quoted) |n, f, q| m.put(n, if (r.types and !q) csv.convert(f) else .{ .str = f });
        return .{ .map = m };
    }
}

/// The next item out of a row-by-row stage.
pub fn step(ip: *Interp, o: *Op) Error!?Value {
    if (!o.started) {
        o.started = true;
        switch (o.kind) {
            .prepend => spliced(&o.queue, o.args),
            .skip => o.n = @intCast(o.args[0].int),
            else => {},
        }
    }
    if (o.kind == .csv) return readerStep(ip, o);
    while (true) {
        if (o.at < o.queue.items.len) {
            o.at += 1;
            return o.queue.items[o.at - 1];
        }
        if (o.queue.items.len > 0) {
            o.queue = .empty;
            o.at = 0;
        }
        const item = (try pull(ip, o)) orelse {
            if (o.kind == .append and o.n == 0) {
                o.n = 1;
                spliced(&o.queue, o.args);
                if (o.queue.items.len > 0) continue;
            }
            if (o.kind == .chunks and o.buf.items.len > 0) {
                const last = Value.newArray();
                last.items.appendSlice(mem.gpa, o.buf.items) catch oom();
                o.buf = .empty;
                return .{ .array = last };
            }
            try done(ip, o.check);
            return null;
        };
        see(o.check, item);
        switch (o.kind) {
            .lines => {
                if (item != .str) return ip.raise(o.span, "lines needs text, got {s}", .{item.typeName()});
                for (linesOf(item.str).items.items) |l| o.queue.append(mem.gpa, l) catch oom();
                if (item.str.len == 0) o.queue.append(mem.gpa, item) catch oom();
            },
            .takeWhile => {
                if (try condition(ip, o.args[0], item, o.span)) return item;
                o.drained = true;
                return null;
            },
            .skipWhile => {
                if (o.n == 1) return item;
                if (!try condition(ip, o.args[0], item, o.span)) {
                    o.n = 1;
                    return item;
                }
            },
            .chunks => {
                o.buf.append(mem.gpa, item) catch oom();
                if (o.buf.items.len == @as(usize, @intCast(o.args[0].int))) {
                    const c = Value.newArray();
                    c.items.appendSlice(mem.gpa, o.buf.items) catch oom();
                    o.buf.clearRetainingCapacity();
                    return .{ .array = c };
                }
            },
            .window => {
                const size: usize = @intCast(o.args[0].int);
                o.buf.append(mem.gpa, item) catch oom();
                if (o.buf.items.len - o.head > size) o.head += 1;
                // Move the run down now and then, so the list stays as long as the window.
                if (o.head >= size) {
                    const left = o.buf.items.len - o.head;
                    std.mem.copyForwards(Value, o.buf.items[0..left], o.buf.items[o.head..]);
                    o.buf.shrinkRetainingCapacity(left);
                    o.head = 0;
                }
                if (o.buf.items.len - o.head == size) {
                    const c = Value.newArray();
                    c.items.appendSlice(mem.gpa, o.buf.items[o.head..]) catch oom();
                    return .{ .array = c };
                }
            },
            .drop => {
                const size: usize = @intCast(o.args[0].int);
                o.buf.append(mem.gpa, item) catch oom();
                if (o.buf.items.len - o.head > size) {
                    const out = o.buf.items[o.head];
                    o.head += 1;
                    if (o.head >= @max(size, 64)) {
                        const left = o.buf.items.len - o.head;
                        std.mem.copyForwards(Value, o.buf.items[0..left], o.buf.items[o.head..]);
                        o.buf.shrinkRetainingCapacity(left);
                        o.head = 0;
                    }
                    return out;
                }
            },
            .find => if (hits(item, o.args[0].str)) return item,
            .upsert => {
                const m = try copyMap(ip, o, item, "upsert");
                const new = o.args[0];
                m.put(o.names[0], if (isCall(new)) try ip.callValue(new, &.{item}, o.span) else new);
                return .{ .map = m };
            },
            .append, .prepend => return item,
            .skip => {
                if (o.n == 0) return item;
                o.n -= 1;
            },
            .uniq => {
                var key: std.ArrayList(u8) = .empty;
                if (o.args.len == 0) {
                    identity(&key, sameNumber(item), 0);
                } else for (o.args) |f| {
                    identity(&key, sameNumber(if (f == .str) lookupPath(item, f.str) orelse Value.null_ else try ip.callValue(f, &.{item}, o.span)), 0);
                }
                const got = o.seen.getOrPut(mem.gpa, key.items) catch oom();
                if (!got.found_existing) return item;
            },
            .compact => {
                if (item == .null_) continue;
                var empty = false;
                for (o.names) |n| {
                    if ((lookupPath(item, n) orelse Value.null_) == .null_) empty = true;
                }
                if (!empty) return item;
            },
            .reject => {
                const m = try copyMap(ip, o, item, "reject");
                for (o.names) |n| _ = m.m.orderedRemove(n);
                return .{ .map = m };
            },
            .get => {
                if (!isRecord(item)) return ip.raise(o.span, "get needs records, got {s}", .{item.typeName()});
                return lookupPath(item, o.names[0]) orelse .null_;
            },
            .insert, .update => {
                const what = @tagName(o.kind);
                const m = try copyMap(ip, o, item, what);
                if (o.kind == .insert and m.get(o.names[0]) != null) return ip.raise(o.span, "insert: the record already has `{s}`; use update", .{o.names[0]});
                // A record without the field is left alone by update.
                if (o.kind == .update and m.get(o.names[0]) == null) return item;
                const new = o.args[0];
                m.put(o.names[0], if (isCall(new)) try ip.callValue(new, &.{item}, o.span) else new);
                return .{ .map = m };
            },
            .rename => {
                const m = try copyMap(ip, o, item, "rename");
                if (m.get(o.names[0]) == null) return item;
                if (m.get(o.names[1]) != null and !std.mem.eql(u8, o.names[0], o.names[1])) return ip.raise(o.span, "rename: the record already has `{s}`", .{o.names[1]});
                const out = Value.newMap();
                var it = m.m.iterator();
                while (it.next()) |e| {
                    out.put(if (std.mem.eql(u8, e.key_ptr.*, o.names[0])) o.names[1] else e.key_ptr.*, e.value_ptr.*);
                }
                return .{ .map = out };
            },
            .default => {
                if (o.names.len == 0) return if (item == .null_) o.args[0] else item;
                const m = try copyMap(ip, o, item, "default");
                if ((m.get(o.names[0]) orelse Value.null_) == .null_) m.put(o.names[0], o.args[0]);
                return .{ .map = m };
            },
            .flatten => {
                if (o.names.len == 0) {
                    if (item != .array) return item;
                    o.queue.appendSlice(mem.gpa, item.array.items.items) catch oom();
                } else {
                    const inner = lookupPath(item, o.names[0]) orelse Value.null_;
                    if (inner != .array) return item;
                    for (inner.array.items.items) |x| {
                        const m = try copyMap(ip, o, item, "flatten");
                        m.put(o.names[0], x);
                        o.queue.append(mem.gpa, .{ .map = m }) catch oom();
                    }
                }
            },
            .enumerate => {
                const m = Value.newMap();
                m.put("index", .{ .int = @intCast(o.n) });
                m.put("item", item);
                o.n += 1;
                return .{ .map = m };
            },
            .merge => {
                var other = o.args[0];
                if (other == .array) {
                    if (o.n >= other.array.items.items.len) return item;
                    other = other.array.items.items[o.n];
                    o.n += 1;
                }
                if (other != .map) return ip.raise(o.span, "merge takes a record, or a list of records", .{});
                const m = try copyMap(ip, o, item, "merge");
                var it = other.map.m.iterator();
                while (it.next()) |e| m.put(e.key_ptr.*, e.value_ptr.*);
                return .{ .map = m };
            },
            .zip => {
                const other = o.args[0].array.items.items;
                if (o.n >= other.len) return null;
                const pair = Value.newArray();
                push(pair, item);
                push(pair, other[o.n]);
                o.n += 1;
                return .{ .array = pair };
            },
            .tap => {
                _ = try ip.callValue(o.args[0], &.{item}, o.span);
                return item;
            },
            .csv => unreachable,
            .jsonl => {
                if (item != .str) return ip.raise(o.span, "from(\"jsonl\") needs lines of text, got {s}", .{item.typeName()});
                const text = if (o.n == 0) withoutBom(item.str) else item.str;
                if (std.mem.trim(u8, text, " \t\r").len == 0) continue;
                o.n += 1;
                var failure: json.Failure = undefined;
                return json.parse(text, &failure) orelse badJsonRecord(ip, o, text, failure);
            },
        }
    }
}

// ------------------------------------------------------------------ dispatch

/// All items of an array or sequence.
pub fn itemsOf(ip: *Interp, v: Value, span: Span, what: []const u8) Error!*value.Array {
    return switch (v) {
        .array => |a| a,
        .seq => |q| (try seq.collect(ip, q, span)).array,
        else => ip.raise(span, "{s} takes a list or a sequence, got {s}", .{ what, v.typeName() }),
    };
}

fn asSeq(ip: *Interp, name: []const u8, input: Value, span: Span) Error!*seq.Seq {
    return switch (input) {
        .seq => |q| q,
        .array => |a| seq.fromList(a).seq,
        else => ip.raise(span, "{s} takes a list or a sequence, got {s}", .{ name, input.typeName() }),
    };
}

/// A row-by-row stage over a sequence, a list or one record.
fn rows(ip: *Interp, kind: OpKind, name: []const u8, input: Value, args: []const Value, wanted: []const []const u8, check: []const []const u8, span: Span) Error!Value {
    const single = isRecord(input) and switch (kind) {
        .reject, .get, .insert, .update, .rename, .default, .merge, .upsert => true,
        else => false,
    };
    const source = if (single) blk: {
        const one = Value.newArray();
        push(one, input);
        break :blk seq.fromList(one).seq;
    } else try asSeq(ip, name, input, span);
    const o = mem.gpa.create(Op) catch oom();
    o.* = .{ .kind = kind, .source = source, .args = args, .names = wanted, .span = span, .check = Check.create(check, span) };
    const out = try seq.op(ip, o, span);
    if (input == .seq) return out;
    const list = (try seq.collect(ip, out.seq, span)).array;
    if (single) return if (list.items.items.len > 0) list.items.items[0] else .null_;
    if (kind != .get and list.path_key == null and input == .array) list.path_key = input.array.path_key;
    return .{ .array = list };
}

/// Run through the items until `visit` says to stop.
fn each(ip: *Interp, name: []const u8, input: Value, span: Span, ctx: anytype, comptime visit: fn (@TypeOf(ctx), Value) Error!bool) Error!bool {
    const q = try asSeq(ip, name, input, span);
    try seq.begin(ip, q, span);
    var ended = true;
    while (true) {
        const item = seq.next(ip, q, span) catch |e| {
            try seq.close(ip, q, span);
            return e;
        };
        const more = visit(ctx, item orelse break) catch |e| {
            try seq.close(ip, q, span);
            return e;
        };
        if (!more) {
            ended = false;
            break;
        }
    }
    try seq.close(ip, q, span);
    return ended;
}

pub fn arity(ip: *Interp, name: []const u8, args: []const Value, min: usize, max: usize, how: []const u8, span: Span) Error!void {
    if (args.len < min or args.len > max) return ip.raise(span, "usage: {s}{s}", .{ name, how });
}

pub fn countArg(ip: *Interp, name: []const u8, args: []const Value, span: Span) Error!usize {
    if (args.len != 1 or args[0] != .int) return ip.raise(span, "{s} takes one whole number, how many items", .{name});
    if (args[0].int < 0) return ip.raise(span, "{s}: the number of items must not be negative, got {d}", .{ name, args[0].int });
    return @intCast(args[0].int);
}

const Quantifier = struct {
    ip: *Interp,
    f: Value,
    span: Span,
    check: ?*Check,
    want: bool,
    hit: bool = false,

    fn visit(c: *Quantifier, item: Value) Error!bool {
        see(c.check, item);
        const r = try c.ip.callValue(c.f, &.{item}, c.span);
        if (r != .bool_) {
            const e = c.ip.raise(c.span, "the condition must be true or false, got {s}", .{r.typeName()});
            if (c.f == .func) explain(c.ip, c.f.func.decl, item);
            return e;
        }
        if (r.bool_ == c.want) {
            c.hit = true;
            return false;
        }
        return true;
    }
};

const Effect = struct {
    ip: *Interp,
    f: Value,
    span: Span,

    fn visit(c: *Effect, item: Value) Error!bool {
        _ = try c.ip.callValue(c.f, &.{item}, c.span);
        return true;
    }
};

const Key = struct { item: Value, keys: []const Value };

fn order(ip: *Interp, a: Key, b: Key, span: Span) Error!i64 {
    for (a.keys, b.keys) |x, y| {
        // Missing values go last.
        if (x == .null_ or y == .null_) {
            if (x == .null_ and y == .null_) continue;
            return if (x == .null_) 1 else -1;
        }
        const c = try builtins.compare(ip, x, y, null, span);
        if (c != 0) return c;
    }
    return 0;
}

/// A stable merge sort: the comparison can fail.
fn sortKeys(ip: *Interp, items: []Key, tmp: []Key, span: Span) Error!void {
    if (items.len < 2) return;
    const mid = items.len / 2;
    try sortKeys(ip, items[0..mid], tmp[0..mid], span);
    try sortKeys(ip, items[mid..], tmp[mid..], span);
    var i: usize = 0;
    var j: usize = mid;
    var k: usize = 0;
    while (i < mid and j < items.len) : (k += 1) {
        if ((try order(ip, items[j], items[i], span)) < 0) {
            tmp[k] = items[j];
            j += 1;
        } else {
            tmp[k] = items[i];
            i += 1;
        }
    }
    while (i < mid) : (i += 1) {
        tmp[k] = items[i];
        k += 1;
    }
    while (j < items.len) : (j += 1) {
        tmp[k] = items[j];
        k += 1;
    }
    @memcpy(items, tmp[0..items.len]);
}

/// The value `by` names in `item`: a field or a function of it.
pub fn keyOf(ip: *Interp, what: []const u8, by: Value, item: Value, span: Span) Error!Value {
    if (by == .str) {
        if (!isRecord(item)) return ip.raise(span, "{s}(\"{s}\") needs records, got {s}", .{ what, by.str, item.typeName() });
        return lookupPath(item, by.str) orelse .null_;
    }
    return ip.callValue(by, &.{item}, span);
}

fn checkedBy(by: []const Value) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (by) |f| {
        if (f == .str) out.append(mem.gpa, f.str) catch oom() else out.appendSlice(mem.gpa, fieldsUsed(f)) catch oom();
    }
    return out.items;
}

/// An empty list that shows and names files as the sequence `q` does.
fn listLikeSeq(q: *const seq.Seq) *value.Array {
    const a = Value.newArray();
    a.columns = seq.columnsOf(q);
    a.path_key = seq.pathKeyOf(q);
    a.units = seq.unitsOf(q);
    return a;
}

const Sorter = struct {
    ip: *Interp,
    span: Span,
    by: []const Value,
    check: ?*Check,
    list: std.ArrayList(Key) = .empty,
    totals: std.ArrayList(Value) = .empty,

    fn visit(c: *Sorter, item: Value) Error!bool {
        if (isTotal(item)) {
            c.totals.append(mem.gpa, item) catch oom();
            return true;
        }
        see(c.check, item);
        const keys = mem.gpa.alloc(Value, c.by.len) catch oom();
        for (c.by, keys) |f, *key| key.* = try keyOf(c.ip, "sortBy", f, item, c.span);
        c.list.append(mem.gpa, .{ .item = item, .keys = keys }) catch oom();
        return true;
    }
};

/// sortBy holds all its items: it cannot give the first before it has seen the
/// last. It reads a sequence straight into the list to sort, with no copy of
/// the sequence first.
fn sortBy(ip: *Interp, input: Value, by: []const Value, span: Span) Error!Value {
    if (input != .array and input != .seq) return ip.raise(span, "sortBy takes a list or a sequence, got {s}", .{input.typeName()});
    // No argument: the items themselves in their natural order. A function of
    // two items (`(a, b) => a - b`) is a comparator that returns a number.
    const comparator = by.len == 1 and by[0] == .func and by[0].func.decl.params.len == 2;
    if (by.len == 0 or comparator) {
        const out = if (input == .seq) listLikeSeq(input.seq) else listLike(input.array);
        const src: []const Value = if (input == .array) input.array.items.items else (try seq.collect(ip, input.seq, span)).array.items.items;
        var totals: std.ArrayList(Value) = .empty;
        defer totals.deinit(mem.gpa);
        for (src) |item| {
            if (isTotal(item)) totals.append(mem.gpa, item) catch oom() else push(out, item);
        }
        const tmp = mem.gpa.alloc(Value, out.items.items.len) catch oom();
        defer mem.gpa.free(tmp);
        try builtins.mergeSort(ip, out.items.items, tmp, if (comparator) by[0] else null, span);
        for (totals.items) |t| push(out, t);
        return .{ .array = out };
    }
    for (by) |f| if (f != .str) try needCall(ip, f, span);
    var c: Sorter = .{ .ip = ip, .span = span, .by = by, .check = Check.create(checkedBy(by), span) };
    if (!try each(ip, "sortBy", input, span, &c, Sorter.visit)) unreachable;
    try done(ip, c.check);
    const tmp = mem.gpa.alloc(Key, c.list.items.len) catch oom();
    try sortKeys(ip, c.list.items, tmp, span);
    mem.gpa.free(tmp);
    const out = if (input == .seq) listLikeSeq(input.seq) else listLike(input.array);
    out.items.ensureTotalCapacity(mem.gpa, c.list.items.len + c.totals.items.len) catch oom();
    for (c.list.items) |r| push(out, r.item);
    for (c.totals.items) |t| push(out, t);
    return .{ .array = out };
}

const Grouper = struct {
    ip: *Interp,
    span: Span,
    by: Value,
    check: ?*Check,
    like: ?*value.Array = null,
    index: std.StringHashMapUnmanaged(usize) = .empty,
    out: *value.Array,
    groups: std.ArrayList(*value.Array) = .empty,
    input: Value,

    fn visit(c: *Grouper, item: Value) Error!bool {
        if (isTotal(item)) return true;
        see(c.check, item);
        const key = try keyOf(c.ip, "groupBy", c.by, item, c.span);
        var text: std.ArrayList(u8) = .empty;
        identity(&text, key, 0);
        const got = c.index.getOrPut(mem.gpa, text.items) catch oom();
        if (!got.found_existing) {
            got.value_ptr.* = c.groups.items.len;
            // A sequence knows its columns once its first item is there.
            if (c.like == null) c.like = if (c.input == .seq) listLikeSeq(c.input.seq) else listLike(c.input.array);
            const members = listLike(c.like);
            c.groups.append(mem.gpa, members) catch oom();
            const m = Value.newMap();
            m.put("key", key);
            m.put("count", .{ .int = 0 });
            m.put("items", .{ .array = members });
            push(c.out, .{ .map = m });
        }
        push(c.groups.items[got.value_ptr.*], item);
        return true;
    }
};

/// groupBy holds every item, in its group; the count of a group is set once.
fn groupBy(ip: *Interp, input: Value, args: []const Value, span: Span) Error!Value {
    try arity(ip, "groupBy", args, 1, 1, "(.field)", span);
    const by = args[0];
    if (by != .str) try needCall(ip, by, span);
    if (input != .array and input != .seq) return ip.raise(span, "groupBy takes a list or a sequence, got {s}", .{input.typeName()});
    var c: Grouper = .{ .ip = ip, .span = span, .by = by, .check = Check.create(checkedBy(args), span), .out = Value.newArray(), .input = input };
    if (!try each(ip, "groupBy", input, span, &c, Grouper.visit)) unreachable;
    try done(ip, c.check);
    for (c.groups.items, c.out.items.items) |members, g| g.map.put("count", .{ .int = @intCast(members.items.items.len) });
    return .{ .array = c.out };
}

const Measurer = struct {
    ip: *Interp,
    span: Span,
    field: ?Value,
    check: ?*Check,
    n: i64 = 0,
    int_sum: i64 = 0,
    float_sum: f64 = 0,
    floats: bool = false,
    min: Value = .null_,
    max: Value = .null_,

    fn visit(c: *Measurer, item: Value) Error!bool {
        if (isTotal(item)) return true;
        see(c.check, item);
        const v = if (c.field) |f| try keyOf(c.ip, "measure", f, item, c.span) else item;
        switch (v) {
            .null_ => return true,
            .int => |i| {
                const r = @addWithOverflow(c.int_sum, i);
                if (r[1] != 0) c.floats = true;
                c.int_sum = r[0];
                c.float_sum += @floatFromInt(i);
            },
            .float => |f| {
                c.floats = true;
                c.float_sum += f;
            },
            else => return c.ip.raise(c.span, "measure needs numbers, got {s}", .{v.typeName()}),
        }
        c.n += 1;
        if (c.min == .null_ or try builtins.compare(c.ip, v, c.min, null, c.span) < 0) c.min = v;
        if (c.max == .null_ or try builtins.compare(c.ip, v, c.max, null, c.span) > 0) c.max = v;
        return true;
    }
};

/// One item at a time: a long stream is never held in memory.
fn measure(ip: *Interp, input: Value, args: []const Value, span: Span) Error!Value {
    try arity(ip, "measure", args, 0, 1, "() or measure(.field)", span);
    if (args.len == 1 and args[0] != .str) try needCall(ip, args[0], span);
    if (input != .array and input != .seq) return ip.raise(span, "measure takes a list or a sequence, got {s}", .{input.typeName()});
    var c: Measurer = .{ .ip = ip, .span = span, .field = if (args.len == 1) args[0] else null, .check = Check.create(checkedBy(args), span) };
    if (!try each(ip, "measure", input, span, &c, Measurer.visit)) unreachable;
    try done(ip, c.check);
    const m = Value.newMap();
    m.put("count", .{ .int = c.n });
    m.put("sum", if (c.floats) .{ .float = c.float_sum } else .{ .int = c.int_sum });
    m.put("min", c.min);
    m.put("max", c.max);
    m.put("avg", if (c.n == 0) .null_ else .{ .float = c.float_sum / @as(f64, @floatFromInt(c.n)) });
    return .{ .map = m };
}

/// Every field name, in the order first met.
pub fn columnNames(items: []const Value) []const []const u8 {
    var set: std.StringArrayHashMapUnmanaged(void) = .empty;
    for (items) |item| {
        const keys = switch (item) {
            .map => |m| m.m.keys(),
            .object => |o| o.fields.keys(),
            else => continue,
        };
        for (keys) |k| set.put(mem.gpa, k, {}) catch oom();
    }
    return set.keys();
}

fn schema(items: []const Value) Value {
    const out = Value.newArray();
    for (columnNames(items)) |name| {
        var types: std.ArrayList(u8) = .empty;
        var seen: std.StringArrayHashMapUnmanaged(void) = .empty;
        for (items) |item| {
            if (!isRecord(item)) continue;
            const v = has(item, name) orelse Value.null_;
            seen.put(mem.gpa, v.typeName(), {}) catch oom();
        }
        for (seen.keys(), 0..) |t, i| {
            if (i > 0) types.append(mem.gpa, '|') catch oom();
            types.appendSlice(mem.gpa, t) catch oom();
        }
        const m = Value.newMap();
        m.put("field", .{ .str = name });
        m.put("type", .{ .str = types.items });
        push(out, .{ .map = m });
    }
    return .{ .array = out };
}

// ------------------------------------------------------------------- formats

const Format = enum { json, jsonl, csv, tsv, toml, yaml, xml, zsv, ziggy };

fn formatArg(ip: *Interp, name: []const u8, args: []const Value, span: Span) Error!Format {
    // `from("csv", {types: false})` and `to("ziggy", {structs: true})` take options.
    const most: usize = if (std.mem.eql(u8, name, "from") or (args.len > 0 and args[0] == .str and std.mem.eql(u8, args[0].str, "ziggy"))) 2 else 1;
    if (args.len < 1 or args.len > most or args[0] != .str) return ip.raise(span, "{s} takes a format, as in {s}(\"json\")", .{ name, name });
    return std.meta.stringToEnum(Format, args[0].str) orelse ip.raise(span, "{s} knows json, jsonl, csv, tsv, zsv, toml, yaml, xml and ziggy, not \"{s}\"", .{ name, args[0].str });
}

/// A string, or lines put back together.
fn textOf(ip: *Interp, input: Value, what: []const u8, span: Span) Error![]const u8 {
    if (input == .str) return withoutBom(input.str);
    const lines = try itemsOf(ip, input, span, what);
    var all: std.ArrayList(u8) = .empty;
    for (lines.items.items, 0..) |line, i| {
        if (line != .str) return ip.raise(span, "{s} needs text, got {s}", .{ what, line.typeName() });
        if (i > 0) all.append(mem.gpa, '\n') catch oom();
        all.appendSlice(mem.gpa, line.str) catch oom();
    }
    return withoutBom(all.items);
}

/// Text from a file may start with a UTF-8 byte order mark: it is no part of the data.
fn withoutBom(text: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, text, "\xef\xbb\xbf")) text[3..] else text;
}

fn linesOf(text: []const u8) *value.Array {
    const out = Value.newArray();
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |line| {
        if (it.index == null and line.len == 0) break;
        // CR LF ends a line as LF does.
        push(out, .{ .str = if (std.mem.endsWith(u8, line, "\r")) line[0 .. line.len - 1] else line });
    }
    return out;
}

/// `from("csv", {types: false})`: whether numbers and booleans are read as such.
fn typesOption(ip: *Interp, format: []const u8, args: []const Value, span: Span) Error!bool {
    if (args.len < 2) return true;
    if (args[1] != .map) return ip.raise(span, "{s}: options is a record such as {{types: false}}, got {s}", .{ fromLabel(format), args[1].typeName() });
    for (args[1].map.m.keys()) |k| {
        if (!std.mem.eql(u8, k, "types")) return ip.raise(span, "{s}: unknown option \"{s}\"; there is `types`", .{ fromLabel(format), k });
    }
    const t = args[1].map.get("types") orelse return true;
    if (t != .bool_) return ip.raise(span, "{s}: types must be true or false", .{fromLabel(format)});
    return t.bool_;
}

fn readerRows(ip: *Interp, init: Reader, source: *seq.Seq, span: Span) Error!Value {
    const r = mem.gpa.create(Reader) catch oom();
    r.* = init;
    const o = mem.gpa.create(Op) catch oom();
    o.* = .{ .kind = .csv, .source = source, .span = span, .rd = r };
    return seq.op(ip, o, span);
}

/// Who is asking: `csv.parse`, `tsv.load` and their kin name themselves in an error; the stages say `from("csv")`.
pub var caller: ?[]const u8 = null;

fn fromLabel(kind: []const u8) []const u8 {
    return caller orelse mem.print("from(\"{s}\")", .{kind});
}

fn toLabel(kind: []const u8) []const u8 {
    return caller orelse mem.print("to(\"{s}\")", .{kind});
}

pub fn from(ip: *Interp, input: Value, args: []const Value, span: Span) Error!Value {
    const format = try formatArg(ip, "from", args, span);
    switch (format) {
        .json, .jsonl, .toml, .yaml, .xml, .ziggy => if (args.len > 1) return ip.raise(span, "from(\"{s}\") takes no options", .{@tagName(format)}),
        else => {},
    }
    switch (format) {
        .json => {
            const text = try textOf(ip, input, "from(\"json\")", span);
            var failure: json.Failure = undefined;
            return json.parse(text, &failure) orelse formats.badJson(ip, text, failure, span, "");
        },
        .jsonl => {
            const source: Value = if (input == .str) .{ .array = linesOf(withoutBom(input.str)) } else input;
            return rows(ip, .jsonl, "from(\"jsonl\")", source, &.{}, &.{}, &.{}, span);
        },
        .csv, .tsv => |f| {
            const types = try typesOption(ip, @tagName(f), args, span);
            // A stream of lines is read as it arrives.
            if (input == .seq) return readerRows(ip, .{ .kind = if (f == .csv) .csv else .tsv, .types = types }, input.seq, span);
            const text = try textOf(ip, input, "from", span);
            var failure: csv.Failure = undefined;
            const out = csv.parse(if (f == .csv) .csv else .tsv, text, types, &failure) orelse
                return ip.raiseHint(.bad_data, hints.dataHint("CSV", "", failure.line, 1, failure.message), span, "{s}: line {d}: {s}", .{ fromLabel(@tagName(f)), failure.line, failure.message });
            return .{ .array = out };
        },
        .zsv => {
            // Without options a stream of lines is read as it arrives; the
            // checks and partitions need the whole text.
            if (input == .seq and args.len == 1) return readerRows(ip, .{ .kind = .zsv, .types = true }, input.seq, span);
            const text = try textOf(ip, input, "from(\"zsv\")", span);
            return formats.zsvParse(ip, if (args.len > 1) &.{ .{ .str = text }, args[1] } else &.{.{ .str = text }}, span);
        },
        .toml => {
            const text = try textOf(ip, input, "from(\"toml\")", span);
            return formats.tomlParse(ip, &.{.{ .str = text }}, span);
        },
        .yaml => {
            const text = try textOf(ip, input, "from(\"yaml\")", span);
            return formats.yamlParse(ip, &.{.{ .str = text }}, span);
        },
        .ziggy => {
            const text = try textOf(ip, input, "from(\"ziggy\")", span);
            return formats.ziggyParse(ip, &.{.{ .str = text }}, span);
        },
        .xml => {
            const text = try textOf(ip, input, "from(\"xml\")", span);
            return formats.xmlParse(ip, &.{.{ .str = text }}, span);
        },
    }
}

/// Where in `v` the first thing is that JSON cannot hold, as a path (`$[0].a`),
/// and what it is. Null when there is none.
fn noJsonForm(v: Value, path: *std.ArrayList(u8), depth: usize) ?[]const u8 {
    if (depth > 200) return "a value nested too deeply (or one that contains itself)";
    switch (v) {
        .array => |a| for (a.items.items, 0..) |x, i| {
            const mark = path.items.len;
            path.print(mem.gpa, "[{d}]", .{i}) catch oom();
            if (noJsonForm(x, path, depth + 1)) |bad| return bad;
            path.shrinkRetainingCapacity(mark);
        },
        .map => |m| for (m.m.keys(), m.m.values()) |k, x| {
            const mark = path.items.len;
            path.print(mem.gpa, ".{s}", .{k}) catch oom();
            if (noJsonForm(x, path, depth + 1)) |bad| return bad;
            path.shrinkRetainingCapacity(mark);
        },
        .float => |f| {
            if (std.math.isNan(f)) return "nan";
            if (std.math.isInf(f)) return if (f < 0) "-inf" else "inf";
        },
        else => {
            var tmp: std.ArrayList(u8) = .empty;
            if (json.stringify(&tmp, v, 0, 0)) |bad| return bad;
        },
    }
    return null;
}

/// The error for a value that has no JSON form, naming the stage and where it is.
fn noJson(ip: *Interp, format: []const u8, v: Value, span: Span) Error {
    var path: std.ArrayList(u8) = .empty;
    path.append(mem.gpa, '$') catch oom();
    const bad = noJsonForm(v, &path, 0) orelse "a value";
    const nonfinite = std.mem.eql(u8, bad, "nan") or std.mem.eql(u8, bad, "inf") or std.mem.eql(u8, bad, "-inf");
    return ip.raise(span, "to(\"{s}\"): the value at {s} is {s}, which JSON cannot hold{s}", .{ format, path.items, bad, if (nonfinite) "; to(\"yaml\"), to(\"toml\") and to(\"csv\") write it" else "" });
}

pub fn to(ip: *Interp, input: Value, args: []const Value, span: Span) Error!Value {
    const format = try formatArg(ip, "to", args, span);
    const v = if (input == .seq) try seq.collect(ip, input.seq, span) else input;
    var out: std.ArrayList(u8) = .empty;
    switch (format) {
        .json => if (json.stringify(&out, v, 0, 0) != null) return noJson(ip, "json", v, span),
        .jsonl => {
            const list: []const Value = if (v == .array) v.array.items.items else &.{v};
            for (list, 0..) |item, i| {
                if (i > 0) out.append(mem.gpa, '\n') catch oom();
                if (json.stringify(&out, item, 0, 0) != null) return noJson(ip, "jsonl", item, span);
            }
        },
        .csv, .tsv => {
            const kind: csv.Kind = if (format == .csv) .csv else .tsv;
            const one = [_]Value{v};
            const list: []const Value = if (v == .array) v.array.items.items else &one;
            for (list) |item| {
                if (!isRecord(item)) return ip.raise(span, "{s} needs records, got {s}", .{ toLabel(@tagName(format)), item.typeName() });
            }
            const head = header(v, list);
            const sep: u8 = if (kind == .csv) ',' else '\t';
            for (head, 0..) |name, i| {
                if (i > 0) out.append(mem.gpa, sep) catch oom();
                if (csv.field(kind, &out, .{ .str = name })) |why| return ip.raise(span, "{s}", .{why});
            }
            for (list) |item| {
                out.append(mem.gpa, '\n') catch oom();
                for (head, 0..) |name, i| {
                    if (i > 0) out.append(mem.gpa, sep) catch oom();
                    if (csv.field(kind, &out, has(item, name) orelse Value.null_)) |why| return ip.raise(span, "{s}", .{why});
                }
            }
        },
        .zsv => {
            const text = (try formats.zsvStringify(ip, &.{v}, span)).str;
            // An empty last row (one column, null) needs its line break.
            const as_is = std.mem.endsWith(u8, text, "\n\n") or !std.mem.endsWith(u8, text, "\n");
            return .{ .str = if (as_is) text else text[0 .. text.len - 1] };
        },
        .toml => {
            const text = try formats.tomlStringify(ip, &.{v}, span);
            return .{ .str = std.mem.trimEnd(u8, text.str, "\n") };
        },
        .yaml => return formats.yamlTrimmed(ip, v, span),
        .xml => return formats.xmlStringify(ip, &.{v}, span),
        .ziggy => {
            const text = try formats.toZiggy(ip, v, try formats.ziggyOptions(ip, args, 1, "to(\"ziggy\")", span), span);
            return .{ .str = text };
        },
    }
    // An empty last row (one column, null) needs its line break.
    if ((format == .csv or format == .tsv) and std.mem.endsWith(u8, out.items, "\n")) out.append(mem.gpa, '\n') catch oom();
    return .{ .str = out.items };
}

/// The fields to write, in the order the list shows them when that is all.
pub fn header(v: Value, list: []const Value) []const []const u8 {
    if (v == .array and v.array.columns != null and coversAll(v.array.columns.?, list)) return v.array.columns.?;
    return columnNames(list);
}

/// Are these all the fields there are? Then keep their order.
fn coversAll(columns: []const []const u8, list: []const Value) bool {
    outer: for (columnNames(list)) |name| {
        for (columns) |c| if (std.mem.eql(u8, c, name)) continue :outer;
        return false;
    }
    return true;
}

// ------------------------------------------------------------------- display

/// `table` and `list`: the records drawn as text, without color. The width is
/// the terminal's when there is one.
/// All items, each checked to be a record as it arrives: a stream of text is
/// refused at its first line, not after the whole of it has been read.
fn recordsOf(ip: *Interp, input: Value, name: []const u8, span: Span) Error!*value.Array {
    if (input == .seq) {
        const q = input.seq;
        try seq.begin(ip, q, span);
        const out = listLikeSeq(q);
        while (true) {
            const item = seq.next(ip, q, span) catch |e| {
                try seq.close(ip, q, span);
                return e;
            } orelse break;
            if (!isRecord(item)) {
                try seq.close(ip, q, span);
                return ip.raise(span, "{s} needs records, got {s}", .{ name, item.typeName() });
            }
            push(out, item);
        }
        try seq.close(ip, q, span);
        return out;
    }
    const all = try itemsOf(ip, input, span, name);
    for (all.items.items) |item| {
        if (!isRecord(item)) return ip.raise(span, "{s} needs records, got {s}", .{ name, item.typeName() });
    }
    return all;
}

fn draw(ip: *Interp, input: Value, args: []const Value, listing: bool, span: Span) Error!Value {
    const name: []const u8 = if (listing) "list" else "table";
    var wanted: ?[]const []const u8 = null;
    if (args.len > 0) wanted = try fieldNames(ip, name, args, span);
    const one = [_]Value{input};
    var items: []const Value = &one;
    var columns: ?[]const []const u8 = null;
    var units: ?[]const value.FieldUnit = null;
    if (!isRecord(input)) {
        const all = try recordsOf(ip, input, name, span);
        items = all.items.items;
        columns = all.columns;
        units = all.units;
    }
    const check = if (wanted) |w| Check.create(w, span) else null;
    for (items) |item| see(check, item);
    try done(ip, check);

    var out: std.ArrayList(u8) = .empty;
    var t: table.Table = .{ .opts = structured.terminalStyle(ip, wanted orelse columns, units) };
    if (!sys.isatty(1)) t.opts.width = null;
    t.opts.color = false;
    t.opts.listing = listing;
    t.opts.all_fields = listing and wanted == null;
    t.opts.to = &out;
    for (items) |item| t.add(item);
    t.finish();
    return .{ .str = std.mem.trimEnd(u8, out.items, "\n") };
}

// --------------------------------------------------------------------- stage

/// `input |> name(args)`.
pub fn run(ip: *Interp, name: []const u8, input: Value, args: []const Value, span: Span) Error!Value {
    if (extra.has(name)) return extra.run(ip, name, input, args, span);
    const Name = enum { where, first, last, skip, uniq, any, all, compact, select, reject, get, columns, sortBy, groupBy, reverse, map, each, insert, update, rename, default, flatten, enumerate, append, prepend, merge, zip, count, measure, reduce, schema, tap, from, to, lines, table, list, drop, takeWhile, skipWhile, chunks, window, find, upsert };
    switch (std.meta.stringToEnum(Name, name).?) {
        .from => return from(ip, input, args, span),
        .table => return draw(ip, input, args, false, span),
        .list => return draw(ip, input, args, true, span),
        .to => return to(ip, input, args, span),
        .sortBy => return sortBy(ip, input, args, span),
        .groupBy => return groupBy(ip, input, args, span),
        .measure => return measure(ip, input, args, span),
        .select => {
            const wanted = try fieldNames(ip, "select", args, span);
            if (isRecord(input)) {
                const check = Check.create(wanted, span);
                see(check, input);
                try done(ip, check);
                return pick(ip, wanted, input, span);
            }
            const q = try asSeq(ip, name, input, span);
            const out = try seq.select(ip, q, wanted, Check.create(wanted, span), span);
            if (input == .seq) return out;
            const list = try seq.collect(ip, out.seq, span);
            list.array.path_key = input.array.path_key;
            return list;
        },
        .where, .map => {
            const where = std.mem.eql(u8, name, "where");
            try arity(ip, name, args, 1, 1, if (where) "(.field == value)" else "(.field)", span);
            try needCall(ip, args[0], span);
            const q = try asSeq(ip, name, input, span);
            const out = try seq.layer(ip, if (where) .where else .map, q, args[0], span);
            out.seq.setCheck(Check.create(fieldsUsed(args[0]), span));
            if (input == .seq) return out;
            const list = try seq.collect(ip, out.seq, span);
            if (where) list.array.path_key = input.array.path_key;
            return list;
        },
        .first => {
            try arity(ip, name, args, 0, 1, "() or first(n)", span);
            if (args.len == 0) {
                const q = try asSeq(ip, name, input, span);
                try seq.begin(ip, q, span);
                const item = seq.next(ip, q, span) catch |e| {
                    try seq.close(ip, q, span);
                    return e;
                };
                try seq.close(ip, q, span);
                return item orelse .null_;
            }
            const n = try countArg(ip, name, args, span);
            const q = try asSeq(ip, name, input, span);
            const out = try seq.first(ip, q, n, span);
            if (input == .seq) return out;
            const list = try seq.collect(ip, out.seq, span);
            list.array.path_key = input.array.path_key;
            return list;
        },
        .last => {
            try arity(ip, name, args, 0, 1, "() or last(n)", span);
            const n: usize = if (args.len == 0) 1 else try countArg(ip, name, args, span);
            if (input == .seq) {
                // One item at a time, keeping only the last n.
                var ring: std.ArrayList(Value) = .empty;
                var head: usize = 0;
                const q = input.seq;
                try seq.begin(ip, q, span);
                while (n > 0) {
                    const item = seq.next(ip, q, span) catch |e| {
                        try seq.close(ip, q, span);
                        return e;
                    } orelse break;
                    if (ring.items.len < n) {
                        ring.append(mem.gpa, item) catch oom();
                    } else {
                        ring.items[head] = item;
                        head = (head + 1) % n;
                    }
                }
                const out = listLikeSeq(q);
                try seq.close(ip, q, span);
                if (args.len == 0) return if (ring.items.len > 0) ring.items[0] else .null_;
                for (0..ring.items.len) |i| push(out, ring.items[(head + i) % ring.items.len]);
                return .{ .array = out };
            }
            const in = try itemsOf(ip, input, span, "last");
            const all = in.items.items;
            if (args.len == 0) return if (all.len > 0) all[all.len - 1] else .null_;
            const out = listLike(in);
            for (all[all.len - @min(n, all.len) ..]) |item| push(out, item);
            return .{ .array = out };
        },
        .skip => {
            _ = try countArg(ip, name, args, span);
            return rows(ip, .skip, name, input, args, &.{}, &.{}, span);
        },
        .uniq => {
            try arity(ip, name, args, 0, 8, "() or uniq(.field)", span);
            for (args) |f| if (f != .str) try needCall(ip, f, span);
            return rows(ip, .uniq, name, input, args, &.{}, checkedBy(args), span);
        },
        .compact => {
            const wanted: []const []const u8 = if (args.len == 0) &.{} else try fieldNames(ip, name, args, span);
            return rows(ip, .compact, name, input, &.{}, wanted, wanted, span);
        },
        .any, .all => {
            const all = std.mem.eql(u8, name, "all");
            try arity(ip, name, args, 1, 1, "(.field == value)", span);
            try needCall(ip, args[0], span);
            var q: Quantifier = .{ .ip = ip, .f = args[0], .span = span, .check = Check.create(fieldsUsed(args[0]), span), .want = !all };
            if (try each(ip, name, input, span, &q, Quantifier.visit)) try done(ip, q.check);
            return .{ .bool_ = if (all) !q.hit else q.hit };
        },
        .reject => {
            const wanted = try fieldNames(ip, name, args, span);
            return rows(ip, .reject, name, input, &.{}, wanted, wanted, span);
        },
        .get => {
            try arity(ip, name, args, 1, 1, "(.field)", span);
            const wanted = try fieldNames(ip, name, args, span);
            // A command whose whole output is one record (`"shape": "map"`).
            if (input == .seq and seq.isOneRecord(input.seq)) {
                const q = input.seq;
                try seq.begin(ip, q, span);
                const item = seq.next(ip, q, span) catch |e| {
                    try seq.close(ip, q, span);
                    return e;
                };
                try seq.close(ip, q, span);
                return run(ip, name, item orelse return .null_, args, span);
            }
            return rows(ip, .get, name, input, &.{}, wanted, wanted, span);
        },
        .columns => {
            try arity(ip, name, args, 0, 0, "()", span);
            const one = [_]Value{input};
            const list: []const Value = if (isRecord(input)) &one else (try recordsOf(ip, input, name, span)).items.items;
            const out = Value.newArray();
            for (columnNames(list)) |c| push(out, .{ .str = c });
            return .{ .array = out };
        },
        .schema => {
            try arity(ip, name, args, 0, 0, "()", span);
            const one = [_]Value{input};
            const list: []const Value = if (isRecord(input)) &one else (try recordsOf(ip, input, name, span)).items.items;
            return schema(list);
        },
        .reverse => {
            try arity(ip, name, args, 0, 0, "()", span);
            const in = try itemsOf(ip, input, span, name);
            const out = listLike(in);
            var i = in.items.items.len;
            while (i > 0) {
                i -= 1;
                push(out, in.items.items[i]);
            }
            return .{ .array = out };
        },
        .each => {
            try arity(ip, name, args, 1, 1, "(fn)", span);
            try needCall(ip, args[0], span);
            var effect: Effect = .{ .ip = ip, .f = args[0], .span = span };
            _ = try each(ip, name, input, span, &effect, Effect.visit);
            return .null_;
        },
        .tap => {
            try arity(ip, name, args, 1, 1, "(fn)", span);
            try needCall(ip, args[0], span);
            return rows(ip, .tap, name, input, args, &.{}, &.{}, span);
        },
        .insert, .update => {
            const update = std.mem.eql(u8, name, "update");
            try arity(ip, name, args, 2, 2, "(\"field\", value or fn)", span);
            const wanted = try fieldNames(ip, name, args[0..1], span);
            return rows(ip, if (update) .update else .insert, name, input, args[1..], wanted, if (update) wanted else &.{}, span);
        },
        .rename => {
            try arity(ip, name, args, 2, 2, "(\"old\", \"new\")", span);
            const wanted = try fieldNames(ip, name, args, span);
            return rows(ip, .rename, name, input, &.{}, wanted, wanted[0..1], span);
        },
        .default => {
            try arity(ip, name, args, 1, 2, "(value) or default(\"field\", value)", span);
            if (args.len == 1) return rows(ip, .default, name, input, args, &.{}, &.{}, span);
            const wanted = try fieldNames(ip, name, args[0..1], span);
            return rows(ip, .default, name, input, args[1..], wanted, &.{}, span);
        },
        .flatten => {
            try arity(ip, name, args, 0, 1, "() or flatten(.field)", span);
            const wanted: []const []const u8 = if (args.len == 0) &.{} else try fieldNames(ip, name, args, span);
            return rows(ip, .flatten, name, input, &.{}, wanted, wanted, span);
        },
        .enumerate => {
            try arity(ip, name, args, 0, 0, "()", span);
            return rows(ip, .enumerate, name, input, &.{}, &.{}, &.{}, span);
        },
        .append, .prepend => {
            const append = std.mem.eql(u8, name, "append");
            if (args.len == 0) return ip.raise(span, "{s} needs something to add", .{name});
            const fixed = mem.gpa.alloc(Value, args.len) catch oom();
            for (args, fixed) |a, *f| f.* = if (a == .seq) try seq.collect(ip, a.seq, span) else a;
            return rows(ip, if (append) .append else .prepend, name, input, fixed, &.{}, &.{}, span);
        },
        .merge, .zip => {
            const zip = std.mem.eql(u8, name, "zip");
            try arity(ip, name, args, 1, 1, if (zip) "(list)" else "(record or list)", span);
            const other = if (args[0] == .seq) try seq.collect(ip, args[0].seq, span) else args[0];
            if (other != .array and (zip or other != .map)) return ip.raise(span, "{s} takes {s}, got {s}", .{ name, if (zip) "a list" else "a record or a list of records", other.typeName() });
            const fixed = mem.gpa.alloc(Value, 1) catch oom();
            fixed[0] = other;
            return rows(ip, if (zip) .zip else .merge, name, input, fixed, &.{}, &.{}, span);
        },
        .count => {
            try arity(ip, name, args, 0, 0, "()", span);
            var n: i64 = 0;
            if (input == .seq) {
                // One item at a time: a long stream is never held in memory.
                const q = input.seq;
                try seq.begin(ip, q, span);
                while (true) {
                    const item = seq.next(ip, q, span) catch |e| {
                        try seq.close(ip, q, span);
                        return e;
                    } orelse break;
                    if (!isTotal(item)) n += 1;
                }
                try seq.close(ip, q, span);
                return .{ .int = n };
            }
            const in = try itemsOf(ip, input, span, name);
            for (in.items.items) |item| {
                if (!isTotal(item)) n += 1;
            }
            return .{ .int = n };
        },
        .reduce => {
            try arity(ip, name, args, 1, 2, "((sum, item) => ..., start = first item)", span);
            try needCall(ip, args[0], span);
            if (input == .seq) {
                const q = input.seq;
                try seq.begin(ip, q, span);
                var have = args.len == 2;
                var acc: Value = if (have) args[1] else .null_;
                while (true) {
                    const item = seq.next(ip, q, span) catch |e| {
                        try seq.close(ip, q, span);
                        return e;
                    } orelse break;
                    if (!have) {
                        acc = item;
                        have = true;
                        continue;
                    }
                    acc = ip.callValue(args[0], &.{ acc, item }, span) catch |e| {
                        try seq.close(ip, q, span);
                        return e;
                    };
                }
                try seq.close(ip, q, span);
                return acc;
            }
            const in = try itemsOf(ip, input, span, name);
            var i: usize = 0;
            var acc: Value = if (args.len == 2) args[1] else blk: {
                if (in.items.items.len == 0) return .null_;
                i = 1;
                break :blk in.items.items[0];
            };
            while (i < in.items.items.len) : (i += 1) acc = try ip.callValue(args[0], &.{ acc, in.items.items[i] }, span);
            return acc;
        },
        .lines => {
            try arity(ip, name, args, 0, 0, "()", span);
            if (input == .str) return .{ .array = linesOf(input.str) };
            return rows(ip, .lines, name, input, &.{}, &.{}, &.{}, span);
        },
        .drop => {
            _ = try countArg(ip, name, args, span);
            return rows(ip, .drop, name, input, args, &.{}, &.{}, span);
        },
        .takeWhile, .skipWhile => {
            try arity(ip, name, args, 1, 1, "(.field == value)", span);
            try needCall(ip, args[0], span);
            return rows(ip, if (std.mem.eql(u8, name, "takeWhile")) .takeWhile else .skipWhile, name, input, args, &.{}, &.{}, span);
        },
        .chunks, .window => {
            try arity(ip, name, args, 1, 1, "(n)", span);
            if (args[0] != .int or args[0].int < 1) return ip.raise(span, "{s} takes a size of 1 or more", .{name});
            return rows(ip, if (std.mem.eql(u8, name, "chunks")) .chunks else .window, name, input, args, &.{}, &.{}, span);
        },
        .find => {
            try arity(ip, name, args, 1, 1, "(\"text\")", span);
            if (args[0] != .str or args[0].str.len == 0) return ip.raise(span, "find takes the text to look for", .{});
            return rows(ip, .find, name, input, args, &.{}, &.{}, span);
        },
        .upsert => {
            try arity(ip, name, args, 2, 2, "(\"field\", value or fn)", span);
            const field = try fieldName(ip, name, args[0], span);
            const wanted = mem.gpa.alloc([]const u8, 1) catch oom();
            wanted[0] = field;
            return rows(ip, .upsert, name, input, args[1..], wanted, &.{}, span);
        },
    }
}
