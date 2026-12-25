// SPDX-License-Identifier: GPL-2.0-or-later
//! zsv: CSV whose header row also carries column types, an index, a partition
//! map and facts about the file. Written from version 0 of the format's
//! specification (https://codeberg.org/jangorecki/zsv, SPEC.md).

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const csv = @import("csv.zig");
const value = @import("value.zig");
const interp = @import("interp.zig");

const Value = value.Value;
const Interp = interp.Interp;
const Error = interp.Error;
const Span = ast.Span;
const Out = std.ArrayList(u8);
const Md5 = std.crypto.hash.Md5;

const magic = "~zsv";
/// `dense` refuses to make more rows than this.
const max_dense = 10_000_000;

fn oom() noreturn {
    @panic("out of memory");
}

pub const Type = enum {
    none,
    u8,
    u16,
    u32,
    u64,
    u128,
    i8,
    i16,
    i32,
    i64,
    i128,
    f32,
    f64,
    bool,
    str,

    fn name(t: Type) []const u8 {
        return if (t == .none) "" else @tagName(t);
    }

    fn isInt(t: Type) bool {
        return switch (t) {
            .u8, .u16, .u32, .u64, .u128, .i8, .i16, .i32, .i64, .i128 => true,
            else => false,
        };
    }
};

const Block = struct { value: []const u8, offset: u64 };

pub const Column = struct {
    name: []const u8,
    type: Type = .none,
    index: bool = false,
    partition: ?[]const Block = null,
};

pub const Header = struct {
    columns: []const Column,
    sep: u8 = ',',
    /// False for a plain CSV header: no types, and empty fields are strings.
    zsv: bool = true,
    rpl: bool = false,
    time: ?i64 = null,
    md5: ?[]const u8 = null,
    /// Bytes of the header row, with its line end.
    len: usize,

    fn find(h: Header, wanted: []const u8) ?usize {
        for (h.columns, 0..) |c, i| if (std.mem.eql(u8, c.name, wanted)) return i;
        return null;
    }

    fn indexColumn(h: Header) ?usize {
        for (h.columns, 0..) |c, i| if (c.index) return i;
        return null;
    }

    fn partitionColumn(h: Header) ?usize {
        for (h.columns, 0..) |c, i| if (c.partition != null) return i;
        return null;
    }
};

// ------------------------------------------------------------------ reading

/// The separator is the byte after the first cell. Null for plain CSV.
fn separator(text: []const u8) ?u8 {
    var end: usize = 0;
    if (text.len > 0 and text[0] == '"') {
        var i: usize = 1;
        while (i < text.len) : (i += 1) {
            if (text[i] != '"') continue;
            if (i + 1 < text.len and text[i + 1] == '"') {
                i += 1;
                continue;
            }
            break;
        }
        if (i >= text.len or !std.mem.endsWith(u8, text[0..i], magic)) return null;
        end = i + 1;
    } else {
        const line = text[0 .. std.mem.indexOfScalar(u8, text, '\n') orelse text.len];
        end = (std.mem.indexOf(u8, line, magic) orelse return null) + magic.len;
    }
    if (end >= text.len or text[end] == '\n' or text[end] == '\r' or text[end] == '"') return ',';
    return text[end];
}

fn fail(ip: *Interp, span: Span, comptime fmt: []const u8, args: anytype) Error {
    return ip.raise(span, "zsv: " ++ fmt, args);
}

fn unescape(ip: *Interp, s: []const u8, span: Span) Error![]const u8 {
    var out: Out = .empty;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] != '%') {
            out.append(mem.gpa, s[i]) catch oom();
            continue;
        }
        if (i + 2 >= s.len) return fail(ip, span, "bad %XX in the partition map", .{});
        const byte = std.fmt.parseInt(u8, s[i + 1 ..][0..2], 16) catch return fail(ip, span, "bad %XX in the partition map", .{});
        out.append(mem.gpa, byte) catch oom();
        i += 2;
    }
    return out.items;
}

/// `[TYPE][-index][-partition{MAP}]`.
fn columnMeta(ip: *Interp, column: *Column, text: []const u8, span: Span) Error!void {
    var rest = text;
    if (std.mem.indexOf(u8, rest, "-partition{")) |at| {
        if (rest[rest.len - 1] != '}') return fail(ip, span, "the partition map of `{s}` is not closed", .{column.name});
        const map = rest[at + "-partition{".len .. rest.len - 1];
        var blocks: std.ArrayList(Block) = .empty;
        if (map.len > 0) {
            var it = std.mem.splitScalar(u8, map, '|');
            while (it.next()) |entry| {
                const sign = std.mem.lastIndexOfScalar(u8, entry, '@') orelse return fail(ip, span, "a partition has no offset", .{});
                const offset = std.fmt.parseInt(u64, entry[sign + 1 ..], 10) catch return fail(ip, span, "a partition offset is not a number", .{});
                const last = if (blocks.items.len > 0) blocks.items[blocks.items.len - 1].offset else 0;
                if ((blocks.items.len == 0 and offset != 0) or (blocks.items.len > 0 and offset <= last))
                    return fail(ip, span, "partition offsets must start at 0 and grow", .{});
                blocks.append(mem.gpa, .{ .value = try unescape(ip, entry[0..sign], span), .offset = offset }) catch oom();
            }
        }
        column.partition = blocks.items;
        rest = rest[0..at];
    }
    if (std.mem.endsWith(u8, rest, "-index")) {
        column.index = true;
        rest = rest[0 .. rest.len - "-index".len];
    }
    if (rest.len > 0) {
        const t = std.meta.stringToEnum(Type, rest);
        if (t == null or t.? == .none) return fail(ip, span, "column `{s}` has an unknown type \"{s}\"", .{ column.name, rest });
        column.type = t.?;
    }
}

/// `[rpl][-ts{TIME}][-md5{HASH}]`.
fn fileMeta(ip: *Interp, h: *Header, text: []const u8, span: Span) Error!void {
    var it = std.mem.splitScalar(u8, text, '-');
    while (it.next()) |part| {
        if (std.mem.eql(u8, part, "rpl")) {
            h.rpl = true;
        } else if (std.mem.startsWith(u8, part, "ts{") and std.mem.endsWith(u8, part, "}")) {
            h.time = std.fmt.parseInt(i64, part[3 .. part.len - 1], 10) catch return fail(ip, span, "bad time stamp in the header", .{});
        } else if (std.mem.startsWith(u8, part, "md5{") and std.mem.endsWith(u8, part, "}") and part.len == 4 + 32 + 1) {
            h.md5 = part[4 .. part.len - 1];
        } else return fail(ip, span, "unknown file fact \"{s}\" in the header", .{part});
    }
}

/// Read the header row at the start of `text` (after any byte order mark).
pub fn header(ip: *Interp, text: []const u8, span: Span) Error!Header {
    const found = separator(text);
    const sep = found orelse ',';
    var pos: usize = 0;
    var line: usize = 1;
    var failure: csv.Failure = undefined;
    const cells = (csv.row(sep, true, text, &pos, &line, null, &failure) catch return fail(ip, span, "header: {s}", .{failure.message})) orelse
        return .{ .columns = &.{}, .zsv = false, .len = 0 };
    const columns = mem.gpa.alloc(Column, cells.len) catch oom();
    var h: Header = .{ .columns = columns, .sep = sep, .zsv = found != null, .len = pos };
    for (cells, columns, 0..) |cell, *column, i| {
        column.* = .{ .name = cell };
        if (found == null) continue;
        var rest = cell;
        if (i == 0) {
            if (!std.mem.endsWith(u8, rest, magic)) return fail(ip, span, "the first header cell does not end in {s}", .{magic});
            rest = rest[0 .. rest.len - magic.len];
            const at = std.mem.lastIndexOfScalar(u8, rest, '~') orelse return fail(ip, span, "the header has no version", .{});
            if (!std.mem.eql(u8, rest[at + 1 ..], "0")) return fail(ip, span, "version \"{s}\" of the format is not supported; this reads version 0", .{rest[at + 1 ..]});
            rest = rest[0..at];
            if (std.mem.lastIndexOfScalar(u8, rest, '~')) |f| {
                const last = rest[f + 1 ..];
                if (std.mem.startsWith(u8, last, "rpl") or std.mem.startsWith(u8, last, "ts{") or std.mem.startsWith(u8, last, "md5{")) {
                    try fileMeta(ip, &h, last, span);
                    rest = rest[0..f];
                }
            }
        }
        const at = std.mem.lastIndexOfScalar(u8, rest, '~') orelse return fail(ip, span, "header cell \"{s}\" has no `~`", .{cell});
        column.name = rest[0..at];
        try columnMeta(ip, column, rest[at + 1 ..], span);
    }
    for (columns, 0..) |c, i| {
        for (columns[0..i]) |other| {
            if (std.mem.eql(u8, c.name, other.name)) return fail(ip, span, "two columns are named \"{s}\"", .{c.name});
            if (c.index and other.index) return fail(ip, span, "two columns are the index", .{});
            if (c.partition != null and other.partition != null) return fail(ip, span, "two columns are partitions", .{});
        }
        if (c.index and !c.type.isInt()) return fail(ip, span, "the index `{s}` must have an integer type", .{c.name});
    }
    return h;
}

fn isDigits(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}

/// `-?(0|[1-9][0-9]*)`.
fn isInteger(s: []const u8) bool {
    const digits = if (std.mem.startsWith(u8, s, "-")) s[1..] else s;
    return isDigits(digits) and (digits.len == 1 or digits[0] != '0');
}

/// An integer, with an optional fraction and exponent.
fn isNumber(s: []const u8) bool {
    var rest = s;
    if (std.mem.indexOfAny(u8, rest, "eE")) |at| {
        var exponent = rest[at + 1 ..];
        if (exponent.len > 0 and (exponent[0] == '+' or exponent[0] == '-')) exponent = exponent[1..];
        if (!isDigits(exponent)) return false;
        rest = rest[0..at];
    }
    if (std.mem.indexOfScalar(u8, rest, '.')) |at| {
        if (!isDigits(rest[at + 1 ..])) return false;
        rest = rest[0..at];
    }
    return isInteger(rest);
}

fn inRange(comptime T: type, s: []const u8) bool {
    _ = std.fmt.parseInt(T, s, 10) catch return false;
    return true;
}

fn fits(t: Type, s: []const u8) bool {
    // `-0` is allowed by the grammar, also for unsigned types.
    return switch (t) {
        .u8 => inRange(u8, s),
        .u16 => inRange(u16, s),
        .u32 => inRange(u32, s),
        .u64 => inRange(u64, s),
        .u128 => inRange(u128, s),
        .i8 => inRange(i8, s),
        .i16 => inRange(i16, s),
        .i32 => inRange(i32, s),
        .i64 => inRange(i64, s),
        .i128 => inRange(i128, s),
        else => false,
    };
}

fn isBool(s: []const u8) bool {
    return std.ascii.eqlIgnoreCase(s, "true") or std.ascii.eqlIgnoreCase(s, "false");
}

/// A field as a value of the column's type; null when it is not one.
fn typed(t: Type, s: []const u8) ?Value {
    switch (t) {
        .none, .str => return .{ .str = s },
        .bool => return if (isBool(s)) .{ .bool_ = std.ascii.eqlIgnoreCase(s, "true") } else null,
        .f32, .f64 => {
            if (!isNumber(s)) return null;
            return .{ .float = std.fmt.parseFloat(f64, s) catch return null };
        },
        else => {
            if (!isInteger(s) or !fits(t, s)) return null;
            // Beyond what a dksh int holds, the digits are kept as text.
            return if (std.fmt.parseInt(i64, s, 10)) |n| .{ .int = n } else |_| .{ .str = s };
        },
    }
}

pub const ReadOptions = struct {
    /// Only the blocks of these values of the partition column.
    partition: ?[]const []const u8 = null,
    /// Put back rows the index shows are absent, all null.
    dense: bool = false,
    /// Verify the index, the partition map, `rpl` and the checksum.
    check: bool = false,
};

/// One row as a record. The caller has checked the number of fields.
pub fn record(ip: *Interp, h: Header, fields: []const []const u8, quoted: []const bool, at: usize, check: bool, span: Span) Error!*value.Map {
    const m = Value.newMap();
    for (h.columns, fields, quoted) |c, f, q| {
        if (h.zsv and f.len == 0 and !q) {
            m.put(c.name, .null_);
            continue;
        }
        m.put(c.name, typed(c.type, f) orelse return fail(ip, span, "line {d}: \"{s}\" in column `{s}` is not {s}", .{ at, f, c.name, c.type.name() }));
        if (check and h.rpl and q and std.mem.indexOfAny(u8, f, "\r\n") != null)
            return fail(ip, span, "line {d}: the header says rows are lines, but a field holds a line break", .{at});
    }
    return m;
}

/// Records from the rows in `body`.
fn rows(ip: *Interp, h: Header, body: []const u8, opts: ReadOptions, span: Span) Error!*value.Array {
    const out = Value.newArray();
    const names = mem.gpa.alloc([]const u8, h.columns.len) catch oom();
    for (h.columns, names) |c, *n| n.* = c.name;
    if (h.columns.len == 0) return out;
    out.columns = names;
    const index = h.indexColumn();
    const partition = h.partitionColumn();
    var last_index: ?i64 = null;
    var seen_blocks: std.StringHashMapUnmanaged(void) = .empty;
    var block: usize = 0;
    var current: ?[]const u8 = null;
    var pos: usize = 0;
    var line: usize = 2;
    var failure: csv.Failure = undefined;
    var quoted: std.ArrayList(bool) = .empty;
    while (true) {
        const at = line;
        const start = pos;
        quoted.clearRetainingCapacity();
        const fields = (csv.row(h.sep, true, body, &pos, &line, &quoted, &failure) catch
            return fail(ip, span, "line {d}: {s}", .{ failure.line, failure.message })) orelse break;
        if (fields.len == 1 and fields[0].len == 0 and !quoted.items[0] and h.columns.len > 1) continue;
        if (fields.len != h.columns.len) return fail(ip, span, "line {d}: {d} fields where the header has {d}", .{ at, fields.len, h.columns.len });
        const m = try record(ip, h, fields, quoted.items, at, opts.check, span);
        if (index) |i| {
            const v = m.get(h.columns[i].name).?;
            if (opts.check or opts.dense) {
                if (v != .int) return fail(ip, span, "line {d}: the index is missing or too large", .{at});
                if (last_index) |l| {
                    if (v.int <= l) return fail(ip, span, "line {d}: the index does not grow", .{at});
                    if (opts.dense) {
                        const gap = @as(i128, v.int) - l - 1;
                        if (gap + out.items.items.len > max_dense) return fail(ip, span, "dense would make more than {d} rows", .{max_dense});
                        var missing: usize = @intCast(gap);
                        while (missing > 0) : (missing -= 1) {
                            const empty = Value.newMap();
                            for (h.columns) |c| empty.put(c.name, .null_);
                            out.items.append(mem.gpa, .{ .map = empty }) catch oom();
                        }
                    }
                }
                last_index = v.int;
            }
        }
        if (opts.check and opts.partition == null) if (partition) |i| {
            if (m.get(h.columns[i].name).? == .null_) return fail(ip, span, "line {d}: the partition column has no value", .{at});
            const text = fields[i];
            if (current == null or !std.mem.eql(u8, current.?, text)) {
                if (seen_blocks.contains(text)) return fail(ip, span, "line {d}: partition \"{s}\" is in two places", .{ at, text });
                seen_blocks.put(mem.gpa, text, {}) catch oom();
                const map = h.columns[i].partition.?;
                // Blank lines before the first row belong to its block.
                if (block >= map.len or !std.mem.eql(u8, map[block].value, text) or (block > 0 and map[block].offset != start))
                    return fail(ip, span, "line {d}: the partition map does not match the rows", .{at});
                block += 1;
                current = text;
            }
        };
        out.items.append(mem.gpa, .{ .map = m }) catch oom();
    }
    if (opts.check and opts.partition == null) if (partition) |i| {
        if (block != h.columns[i].partition.?.len) return fail(ip, span, "the partition map names more blocks than there are", .{});
    };
    return out;
}

/// Where the wanted blocks lie, from the start of the rows.
const Range = struct { from: u64, to: ?u64 };

fn ranges(ip: *Interp, h: Header, wanted: []const []const u8, span: Span) Error![]const Range {
    const column = h.partitionColumn() orelse return fail(ip, span, "this file has no partitions", .{});
    const map = h.columns[column].partition.?;
    var out: std.ArrayList(Range) = .empty;
    for (wanted) |w| {
        for (map, 0..) |b, i| {
            if (!std.mem.eql(u8, b.value, w)) continue;
            out.append(mem.gpa, .{ .from = b.offset, .to = if (i + 1 < map.len) map[i + 1].offset else null }) catch oom();
            break;
        } else return fail(ip, span, "there is no partition \"{s}\" of `{s}`", .{ w, h.columns[column].name });
    }
    return out.items;
}

fn verifyChecksum(ip: *Interp, h: Header, body: []const u8, span: Span) Error!void {
    const want = h.md5 orelse return;
    var digest: [16]u8 = undefined;
    Md5.hash(body, &digest, .{});
    const got = std.fmt.bytesToHex(digest, .lower);
    if (!std.mem.eql(u8, &got, want)) return fail(ip, span, "the checksum does not match: the rows were changed after the header was written", .{});
}

const bom = "\xef\xbb\xbf";

pub fn parse(ip: *Interp, text: []const u8, opts: ReadOptions, span: Span) Error!*value.Array {
    const data = if (std.mem.startsWith(u8, text, bom)) text[bom.len..] else text;
    const h = try header(ip, data, span);
    const body = data[h.len..];
    if (opts.check) try verifyChecksum(ip, h, body, span);
    const wanted = opts.partition orelse return rows(ip, h, body, opts, span);
    var chosen: Out = .empty;
    for (try ranges(ip, h, wanted, span)) |r| {
        const to = r.to orelse body.len;
        if (r.from > to or to > body.len) return fail(ip, span, "the partition map points outside the rows", .{});
        chosen.appendSlice(mem.gpa, body[r.from..to]) catch oom();
        if (chosen.items.len > 0 and chosen.items[chosen.items.len - 1] != '\n') chosen.append(mem.gpa, '\n') catch oom();
    }
    return rows(ip, h, chosen.items, opts, span);
}

/// Read bytes `[from, to)` of an open file; to the end when `to` is null.
fn readRange(ip: *Interp, fd: sys.fd_t, path: []const u8, from: u64, to: ?u64, out: *Out, span: Span) Error!void {
    sys.seek(fd, from) catch return ip.raiseFile(span, path, "zsv.load: cannot seek in {s}: {s}", .{ path, sys.errnoText() });
    var left: u64 = if (to) |t| t - from else std.math.maxInt(u64);
    var buf: [65536]u8 = undefined;
    while (left > 0) {
        const n = sys.read(fd, buf[0..@intCast(@min(left, buf.len))]) catch return ip.raiseFile(span, path, "zsv.load: cannot read {s}: {s}", .{ path, sys.errnoText() });
        if (n == 0) break;
        out.appendSlice(mem.gpa, buf[0..n]) catch oom();
        left -= n;
    }
}

/// The bytes of the header row, reading no more of the file than needed.
fn readHeader(ip: *Interp, fd: sys.fd_t, who: []const u8, path: []const u8, span: Span) Error![]const u8 {
    var seen: Out = .empty;
    var quoted = false;
    var checked: usize = 0;
    var buf: [65536]u8 = undefined;
    while (true) {
        const n = sys.read(fd, &buf) catch return ip.raiseFile(span, path, "{s}: cannot read {s}: {s}", .{ who, path, sys.errnoText() });
        if (n == 0) return seen.items;
        seen.appendSlice(mem.gpa, buf[0..n]) catch oom();
        while (checked < seen.items.len) : (checked += 1) {
            const c = seen.items[checked];
            // A quote opens a quoted cell only at its start.
            if (c == '"') {
                if (quoted) {
                    quoted = false;
                } else {
                    const before: u8 = if (checked == 0 or (checked == bom.len and std.mem.startsWith(u8, seen.items, bom))) 0 else seen.items[checked - 1];
                    // After the separator, or the second of a doubled quote.
                    if (before == 0 or before == '"' or before == (separator(skipBom(seen.items)) orelse ',')) quoted = true;
                }
            } else if (c == '\n' and !quoted) return seen.items[0 .. checked + 1];
        }
    }
}

fn skipBom(s: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, s, bom)) s[bom.len..] else s;
}

/// Load a file. With `partition`, only its header and those blocks are read.
pub fn load(ip: *Interp, path: []const u8, opts: ReadOptions, span: Span) Error!*value.Array {
    const fd = sys.open(mem.gpa, path, .{ .CLOEXEC = true }, 0) catch return ip.raiseFile(span, path, "zsv.load: cannot read {s}: {s}", .{ path, sys.errnoText() });
    defer sys.close(fd);
    const wanted = opts.partition;
    if (wanted == null or opts.check) {
        const text = sys.readAll(mem.gpa, fd) catch return ip.raiseFile(span, path, "zsv.load: cannot read {s}: {s}", .{ path, sys.errnoText() });
        return parse(ip, text, opts, span);
    }
    const head = try readHeader(ip, fd, "zsv.load", path, span);
    const h = try header(ip, skipBom(head), span);
    var chosen: Out = .empty;
    for (try ranges(ip, h, wanted.?, span)) |r| {
        try readRange(ip, fd, path, head.len + r.from, if (r.to) |t| head.len + t else null, &chosen, span);
        if (chosen.items.len > 0 and chosen.items[chosen.items.len - 1] != '\n') chosen.append(mem.gpa, '\n') catch oom();
    }
    return rows(ip, h, chosen.items, opts, span);
}

/// What the header of a file says, as a record.
pub fn schema(ip: *Interp, path: []const u8, span: Span) Error!Value {
    const fd = sys.open(mem.gpa, path, .{ .CLOEXEC = true }, 0) catch return ip.raiseFile(span, path, "zsv.schema: cannot read {s}: {s}", .{ path, sys.errnoText() });
    defer sys.close(fd);
    const h = try header(ip, skipBom(try readHeader(ip, fd, "zsv.schema", path, span)), span);
    const columns = Value.newArray();
    for (h.columns) |c| {
        const m = Value.newMap();
        m.put("name", .{ .str = c.name });
        m.put("type", if (c.type == .none) .null_ else .{ .str = c.type.name() });
        m.put("index", .{ .bool_ = c.index });
        if (c.partition) |blocks| {
            const values = Value.newArray();
            for (blocks) |b| values.items.append(mem.gpa, .{ .str = b.value }) catch oom();
            m.put("partitions", .{ .array = values });
        } else m.put("partitions", .null_);
        columns.items.append(mem.gpa, .{ .map = m }) catch oom();
    }
    const out = Value.newMap();
    out.put("zsv", .{ .bool_ = h.zsv });
    out.put("columns", .{ .array = columns });
    out.put("separator", .{ .str = mem.dupe(&.{h.sep}) });
    out.put("rowPerLine", .{ .bool_ = h.rpl });
    out.put("time", if (h.time) |t| .{ .int = t } else .null_);
    out.put("md5", if (h.md5) |m| .{ .str = m } else .null_);
    return .{ .map = out };
}

// ------------------------------------------------------------------ writing

pub const WriteOptions = struct {
    /// Types given by the caller, by column name.
    types: ?*const value.Map = null,
    index: ?[]const u8 = null,
    partition: ?[]const u8 = null,
    /// Read numbers and booleans out of strings, as when converting CSV.
    detect: bool = false,
    rpl: bool = false,
    ts: bool = false,
    md5: bool = false,
    sep: u8 = ',',
};

/// The text a value is written as; null for `null`.
fn textOfValue(ip: *Interp, v: Value, span: Span) Error!?[]const u8 {
    if (v == .null_) return null;
    if (v == .str) return v.str;
    var cell: Out = .empty;
    // CSV's rules for what a value looks like; the quoting is redone here.
    if (csv.field(.csv, &cell, v)) |why| return fail(ip, span, "{s}", .{why});
    const s = cell.items;
    if (s.len < 2 or s[0] != '"') return s;
    var plain: Out = .empty;
    var i: usize = 1;
    while (i + 1 < s.len) : (i += 1) {
        plain.append(mem.gpa, s[i]) catch oom();
        if (s[i] == '"') i += 1;
    }
    return plain.items;
}

fn writeCell(out: *Out, text: ?[]const u8, sep: u8) void {
    const s = text orelse return;
    const quote = s.len == 0 or std.mem.indexOfAny(u8, s, "\"\r\n") != null or
        std.mem.indexOfScalar(u8, s, sep) != null or s[0] == ' ' or s[s.len - 1] == ' ';
    if (!quote) {
        out.appendSlice(mem.gpa, s) catch oom();
        return;
    }
    out.append(mem.gpa, '"') catch oom();
    for (s) |c| {
        if (c == '"') out.append(mem.gpa, '"') catch oom();
        out.append(mem.gpa, c) catch oom();
    }
    out.append(mem.gpa, '"') catch oom();
}

/// The narrowest integer type that holds the range.
fn intType(low: i64, high: i64) Type {
    if (low >= 0) {
        if (high <= std.math.maxInt(u8)) return .u8;
        if (high <= std.math.maxInt(u16)) return .u16;
        if (high <= std.math.maxInt(u32)) return .u32;
        return .u64;
    }
    if (low >= std.math.minInt(i8) and high <= std.math.maxInt(i8)) return .i8;
    if (low >= std.math.minInt(i16) and high <= std.math.maxInt(i16)) return .i16;
    if (low >= std.math.minInt(i32) and high <= std.math.maxInt(i32)) return .i32;
    return .i64;
}

fn chooseType(values: []const Value, detect: bool) Type {
    var any = false;
    var ints = true;
    var numbers = true;
    var bools = true;
    var low: i64 = 0;
    var high: i64 = 0;
    for (values) |v| {
        var n: ?i64 = null;
        var number = false;
        var boolean = false;
        switch (v) {
            .null_ => continue,
            .int => |i| {
                n = i;
                number = true;
            },
            .float => |f| number = std.math.isFinite(f),
            .bool_ => boolean = true,
            .str => |s| if (detect) {
                if (isInteger(s)) n = std.fmt.parseInt(i64, s, 10) catch null;
                number = if (isInteger(s)) n != null else isNumber(s);
                boolean = isBool(s);
            },
            else => {},
        }
        any = true;
        if (n) |i| {
            low = @min(low, i);
            high = @max(high, i);
        } else ints = false;
        if (!number) numbers = false;
        if (!boolean) bools = false;
    }
    if (!any) return .none;
    if (ints) return intType(low, high);
    if (numbers) return .f64;
    if (bools) return .bool;
    return .str;
}

fn recordField(item: Value, name: []const u8) Value {
    return switch (item) {
        .map => |m| m.get(name) orelse .null_,
        .object => |o| o.fields.get(name) orelse .null_,
        else => .null_,
    };
}

fn escapeValue(out: *Out, s: []const u8, sep: u8) void {
    for (s) |c| {
        if (std.mem.indexOfScalar(u8, "%{}|@~\"\r\n", c) != null or c == sep) {
            out.appendSlice(mem.gpa, mem.print("%{X:0>2}", .{c})) catch oom();
        } else out.append(mem.gpa, c) catch oom();
    }
}

/// A whole zsv file, ending with a line end. `names` are the columns in order.
pub fn write(ip: *Interp, items: []const Value, names: []const []const u8, opts: WriteOptions, span: Span) Error![]const u8 {
    if (names.len == 0) return "";
    for (names) |n| if (std.mem.indexOf(u8, n, magic) != null) return fail(ip, span, "a column name cannot contain {s}", .{magic});
    for ([_]?[]const u8{ opts.index, opts.partition }) |wanted| {
        const w = wanted orelse continue;
        for (names) |n| {
            if (std.mem.eql(u8, n, w)) break;
        } else return fail(ip, span, "there is no column `{s}`", .{w});
    }
    if (opts.types) |types| for (types.m.keys()) |k| {
        for (names) |n| {
            if (std.mem.eql(u8, n, k)) break;
        } else return fail(ip, span, "there is no column `{s}`", .{k});
    };

    // Rows of one partition value are brought together, in the order the
    // values first appear.
    var order: std.ArrayList(Value) = .empty;
    var blocks: std.StringArrayHashMapUnmanaged(std.ArrayList(Value)) = .empty;
    if (opts.partition) |p| {
        for (items) |item| {
            const key = (try textOfValue(ip, recordField(item, p), span)) orelse return fail(ip, span, "the partition column `{s}` has a missing value", .{p});
            const found = blocks.getOrPut(mem.gpa, key) catch oom();
            if (!found.found_existing) found.value_ptr.* = .empty;
            found.value_ptr.append(mem.gpa, item) catch oom();
        }
        for (blocks.values()) |list| order.appendSlice(mem.gpa, list.items) catch oom();
    } else order.appendSlice(mem.gpa, items) catch oom();

    const types = mem.gpa.alloc(Type, names.len) catch oom();
    const column = mem.gpa.alloc(Value, order.items.len) catch oom();
    for (names, types) |name, *t| {
        for (order.items, column) |item, *v| v.* = recordField(item, name);
        t.* = chooseType(column, opts.detect);
        if (opts.types) |given| if (given.get(name)) |g| {
            const declared: ?Type = if (g != .str) null else if (g.str.len == 0) .none else std.meta.stringToEnum(Type, g.str);
            if (declared == null) return fail(ip, span, "the type of `{s}` must be one of u8 to u128, i8 to i128, f32, f64, bool, str, or \"\" for none", .{name});
            t.* = declared.?;
        };
        if (opts.index) |i| if (std.mem.eql(u8, i, name)) {
            if (!t.isInt()) return fail(ip, span, "the index `{s}` must hold whole numbers", .{name});
        };
    }

    var body: Out = .empty;
    var offsets: std.ArrayList(u64) = .empty;
    var previous: ?[]const u8 = null;
    var last_index: ?i64 = null;
    var broken = false;
    for (order.items, 0..) |item, number| {
        if (opts.partition) |p| {
            const key = (try textOfValue(ip, recordField(item, p), span)).?;
            if (previous == null or !std.mem.eql(u8, previous.?, key)) offsets.append(mem.gpa, body.items.len) catch oom();
            previous = key;
        }
        for (names, types, 0..) |name, t, i| {
            if (i > 0) body.append(mem.gpa, opts.sep) catch oom();
            const v = recordField(item, name);
            const text = try textOfValue(ip, v, span);
            if (text) |s| {
                if (typed(t, s) == null) return fail(ip, span, "record {d}: \"{s}\" in column `{s}` is not {s}", .{ number, s, name, t.name() });
                if (std.mem.indexOfAny(u8, s, "\r\n") != null) broken = true;
            }
            if (opts.index) |ix| if (std.mem.eql(u8, ix, name)) {
                const n = if (text) |s| std.fmt.parseInt(i64, s, 10) catch null else null;
                if (n == null) return fail(ip, span, "the index `{s}` has a missing value", .{name});
                if (last_index) |l| if (n.? <= l) return fail(ip, span, "the index `{s}` must grow from row to row", .{name});
                last_index = n;
            };
            // With one column, an empty line is the missing value.
            writeCell(&body, text, opts.sep);
        }
        body.append(mem.gpa, '\n') catch oom();
    }

    var facts: std.ArrayList(u8) = .empty;
    if (opts.rpl and !broken) facts.appendSlice(mem.gpa, "rpl") catch oom();
    if (opts.ts) {
        if (facts.items.len > 0) facts.append(mem.gpa, '-') catch oom();
        facts.appendSlice(mem.gpa, mem.print("ts{{{d}}}", .{sys.unixTime()})) catch oom();
    }
    if (opts.md5) {
        var digest: [16]u8 = undefined;
        Md5.hash(body.items, &digest, .{});
        if (facts.items.len > 0) facts.append(mem.gpa, '-') catch oom();
        facts.appendSlice(mem.gpa, mem.print("md5{{{s}}}", .{&std.fmt.bytesToHex(digest, .lower)})) catch oom();
    }

    var out: Out = .empty;
    for (names, types, 0..) |name, t, i| {
        var cell: Out = .empty;
        cell.appendSlice(mem.gpa, name) catch oom();
        cell.append(mem.gpa, '~') catch oom();
        cell.appendSlice(mem.gpa, t.name()) catch oom();
        if (opts.index) |ix| if (std.mem.eql(u8, ix, name)) cell.appendSlice(mem.gpa, "-index") catch oom();
        if (opts.partition) |p| if (std.mem.eql(u8, p, name)) {
            cell.appendSlice(mem.gpa, "-partition{") catch oom();
            for (blocks.keys(), offsets.items, 0..) |key, offset, k| {
                if (k > 0) cell.append(mem.gpa, '|') catch oom();
                escapeValue(&cell, key, opts.sep);
                cell.appendSlice(mem.gpa, mem.print("@{d}", .{offset})) catch oom();
            }
            cell.append(mem.gpa, '}') catch oom();
        };
        if (i == 0) {
            if (facts.items.len > 0) {
                cell.append(mem.gpa, '~') catch oom();
                cell.appendSlice(mem.gpa, facts.items) catch oom();
            }
            cell.appendSlice(mem.gpa, "~0" ++ magic) catch oom();
        } else out.append(mem.gpa, opts.sep) catch oom();
        writeCell(&out, cell.items, opts.sep);
    }
    out.append(mem.gpa, '\n') catch oom();
    out.appendSlice(mem.gpa, body.items) catch oom();
    return out.items;
}
