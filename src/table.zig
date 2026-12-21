// SPDX-License-Identifier: GPL-2.0-or-later
//! Records as a table, or one field a line. Text from records is made safe
//! for a terminal before it is measured or written.

const std = @import("std");
const colors = @import("colors.zig");
const linux = @import("os.zig").linux;
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const source = @import("source.zig");
const terminfo = @import("terminfo.zig");
const json = @import("json.zig");
const value = @import("value.zig");
const width = @import("width.zig");
const datetime = @import("datetime.zig");

const Value = value.Value;

/// Rows looked at before the column widths are fixed. Later rows are written
/// as they come, so an endless source takes no more memory.
const sample = 200;
/// Widest a nested value is shown inside a table.
const nested_max = 40;

pub const Options = struct {
    /// Which fields, in order; all of them when null.
    columns: ?[]const []const u8 = null,
    units: ?[]const value.FieldUnit = null,
    /// Terminal columns to fit; null for no limit.
    width: ?usize = null,
    color: bool = false,
    tz: ?[]const u8 = null,
    /// One field a line, not a table.
    listing: bool = false,
    /// A listing shows the fields not among `columns` too.
    all_fields: bool = false,
    /// The lines drawn around the cells; `none` is plain aligned columns.
    border: Border = .none,
    /// Write here instead of standard output.
    to: ?*std.ArrayList(u8) = null,
};

/// Box drawing for a terminal: rounded corners, square ones where the font is
/// the Linux console's, and `+-|` without UTF-8.
pub const Border = enum { none, rounded, square, ascii };

const Rule = enum { top, middle, bottom };

const Lines = struct { across: []const u8, down: []const u8, top: [3][]const u8, middle: [3][]const u8, bottom: [3][]const u8 };

fn lines(b: Border) Lines {
    return switch (b) {
        .rounded => .{ .across = "─", .down = "│", .top = .{ "╭", "┬", "╮" }, .middle = .{ "├", "┼", "┤" }, .bottom = .{ "╰", "┴", "╯" } },
        .square => .{ .across = "─", .down = "│", .top = .{ "┌", "┬", "┐" }, .middle = .{ "├", "┼", "┤" }, .bottom = .{ "└", "┴", "┘" } },
        .ascii, .none => .{ .across = "-", .down = "|", .top = .{ "+", "+", "+" }, .middle = .{ "+", "+", "+" }, .bottom = .{ "+", "+", "+" } },
    };
}

pub fn terminalWidth(columns_env: []const u8) usize {
    var ws: std.posix.winsize = undefined;
    if (linux.errno(linux.ioctl(1, linux.T.IOCGWINSZ, @intFromPtr(&ws))) == .SUCCESS and ws.col > 0) return ws.col;
    const n = std.fmt.parseInt(usize, columns_env, 10) catch return 80;
    return if (n > 0) n else 80;
}

fn oom() noreturn {
    @panic("out of memory");
}

fn append(out: *std.ArrayList(u8), text: []const u8) void {
    out.appendSlice(mem.gpa, text) catch oom();
}

fn keysOf(v: Value) []const []const u8 {
    return switch (v) {
        .map => |m| m.m.keys(),
        .object => |o| o.fields.keys(),
        else => &.{},
    };
}

fn field(v: Value, name: []const u8) ?Value {
    return switch (v) {
        .map => |m| m.m.get(name),
        .object => |o| o.fields.get(name),
        else => null,
    };
}

/// Names that are bytes behind another field, kept but not shown.
fn hidden(name: []const u8) bool {
    return std.mem.endsWith(u8, name, "_bytes");
}

fn isTotal(v: Value) bool {
    const t = field(v, "total") orelse return false;
    return t == .bool_ and t.bool_;
}

fn contains(list: []const []const u8, name: []const u8) bool {
    for (list) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

pub fn size(out: *std.ArrayList(u8), n: i64) void {
    if (n < 1024) return out.print(mem.gpa, "{d} B", .{n}) catch oom();
    var x: f64 = @floatFromInt(n);
    var unit: usize = 0;
    const units = "KMGTPE";
    x /= 1024;
    while (x >= 1023.95 and unit + 1 < units.len) : (unit += 1) x /= 1024;
    out.print(mem.gpa, "{d:.1} {c}B", .{ x, units[unit] }) catch oom();
}

/// The first `max` columns of `text`, with "…" when it was longer.
fn clip(text: []const u8, max: usize) []const u8 {
    if (width.of(text) <= max) return text;
    var end: usize = 0;
    while (end < text.len) {
        var next = end + (std.unicode.utf8ByteSequenceLength(text[end]) catch 1);
        next = @min(next, text.len);
        if (width.of(text[0..next]) > max -| 1) break;
        end = next;
    }
    return mem.print("{s}…", .{text[0..end]});
}

/// `plain_from`: the bytes from there on are not painted (the ` -> target` of a link).
const Cell = struct { text: []const u8, right: bool, paint: ?colors.Item = null, plain_from: usize = std.math.maxInt(usize) };

pub const Table = struct {
    opts: Options,
    rows: std.ArrayList(Value) = .empty,
    totals: std.ArrayList(Value) = .empty,
    names: []const []const u8 = &.{},
    widths: []usize = &.{},
    /// Columns that did not fit.
    left_out: []const []const u8 = &.{},
    started: bool = false,
    listing: bool = false,
    written: usize = 0,
    /// Width of the row numbers in a boxed table, and the next one.
    number: usize = 0,
    index: usize = 0,
    closed: bool = false,
    summing: bool = false,

    pub fn add(t: *Table, record: Value) void {
        if (isTotal(record) and !t.opts.listing) {
            t.totals.append(mem.gpa, record) catch oom();
            return;
        }
        if (!t.started) {
            t.rows.append(mem.gpa, record) catch oom();
            if (t.opts.listing or t.rows.items.len >= sample) t.flush();
            return;
        }
        t.row(record);
    }

    /// Write what is held back; later rows are written as they are added.
    pub fn flush(t: *Table) void {
        if (t.started or t.rows.items.len == 0) return;
        t.layout();
        t.started = true;
        if (!t.listing) t.header();
        for (t.rows.items) |r| t.row(r);
        t.rows = .empty;
    }

    pub fn finish(t: *Table) void {
        // Totals alone still need columns.
        if (!t.started and t.rows.items.len == 0 and t.totals.items.len > 0) {
            t.rows = t.totals;
            t.totals = .empty;
        }
        t.flush();
        if (t.totals.items.len > 0) {
            if (t.boxed()) {
                t.rule(.middle);
            } else if (!t.listing) {
                var total: usize = 0;
                for (t.widths) |w| total += w + 2;
                total -|= 2;
                var line: std.ArrayList(u8) = .empty;
                for (0..total) |_| append(&line, "-");
                t.emit(&line);
            }
            t.summing = true;
            for (t.totals.items) |r| t.row(r);
            t.totals = .empty;
        }
        if (t.boxed() and t.started and !t.closed) {
            t.closed = true;
            t.rule(.bottom);
        }
        if (t.left_out.len > 0) {
            var line: std.ArrayList(u8) = .empty;
            append(&line, "(not shown: ");
            for (t.left_out, 0..) |n, i| {
                if (i > 0) append(&line, ", ");
                source.printable(&line, n, false);
            }
            append(&line, "; `|> list` shows every field)");
            t.emit(&line);
            t.left_out = &.{};
        }
    }

    fn boxed(t: *const Table) bool {
        return t.opts.border != .none and !t.listing;
    }

    fn rule(t: *Table, which: Rule) void {
        const l = lines(t.opts.border);
        const ends = switch (which) {
            .top => l.top,
            .middle => l.middle,
            .bottom => l.bottom,
        };
        var out: std.ArrayList(u8) = .empty;
        const paint = if (t.opts.color) on(.border) else "";
        append(&out, paint);
        append(&out, ends[0]);
        for (0..t.number + 2) |_| append(&out, l.across);
        for (t.widths) |w| {
            append(&out, ends[1]);
            for (0..w + 2) |_| append(&out, l.across);
        }
        append(&out, ends[2]);
        if (paint.len > 0) append(&out, "\x1b[0m");
        t.emit(&out);
    }

    fn emit(t: *Table, out: *std.ArrayList(u8)) void {
        out.append(mem.gpa, '\n') catch oom();
        if (t.opts.to) |buffer| append(buffer, out.items) else sys.write(1, out.items);
    }

    /// The fields the rows have, in the order wanted.
    fn fields(t: *const Table, rows: []const Value, everything: bool) []const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        if (t.opts.columns) |wanted| {
            for (wanted) |name| {
                for (rows) |r| {
                    if (field(r, name) == null) continue;
                    out.append(mem.gpa, name) catch oom();
                    break;
                }
            }
            if (out.items.len > 0 and !everything) return out.items;
        }
        for (rows) |r| {
            for (keysOf(r)) |name| {
                if (hidden(name) or contains(out.items, name)) continue;
                // `total` marks the sum rows; it is not a column of its own.
                if (std.mem.eql(u8, name, "total") and field(r, name).? == .bool_) continue;
                out.append(mem.gpa, name) catch oom();
            }
        }
        return out.items;
    }

    fn unitOf(t: *const Table, name: []const u8) ?value.Unit {
        for (t.opts.units orelse return null) |u| {
            if (std.mem.eql(u8, u.name, name)) return u.unit;
        }
        return null;
    }

    fn cell(t: *const Table, record: Value, name: []const u8, short: bool) Cell {
        const v = field(record, name) orelse Value.null_;
        var out: std.ArrayList(u8) = .empty;
        var right = false;
        if (t.unitOf(name)) |unit| switch (unit) {
            .bytes => if (v == .int and v.int >= 0) {
                size(&out, v.int);
                return .{ .text = out.items, .right = true, .paint = .size };
            },
            .percent => if (v == .int or v == .float) {
                source.printable(&out, value.toDisplayString(v), false);
                append(&out, "%");
                return .{ .text = out.items, .right = true };
            },
            .epoch_seconds => {
                const seconds: ?i64 = switch (v) {
                    .int => |i| i,
                    .float => |f| if (std.math.isFinite(f) and @abs(f) < 1e15) @intFromFloat(@floor(f)) else null,
                    else => null,
                };
                if (seconds) |s| if (datetime.fromUnix(s, 0, t.opts.tz)) |d| {
                    out.print(mem.gpa, "{d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}", .{ d.year, d.month, d.day, d.hour, d.minute }) catch oom();
                    return .{ .text = out.items, .right = false, .paint = .date };
                };
            },
        };
        switch (v) {
            .null_ => {
                append(&out, "-");
                return .{ .text = out.items, .right = false, .paint = .comment };
            },
            .str => |s| {
                source.printable(&out, s, false);
                // A link shows where it points, as `ls -l` does: `name -> target`. The first column only.
                if (t.names.len > 0 and std.mem.eql(u8, name, t.names[0])) {
                    if (field(record, "link_target")) |target| if (target == .str and target.str.len > 0) {
                        const plain = out.items.len;
                        append(&out, " -> ");
                        source.printable(&out, target.str, false);
                        return .{ .text = out.items, .right = false, .plain_from = plain };
                    };
                }
            },
            .map, .array, .object => {
                var text: std.ArrayList(u8) = .empty;
                if (json.stringify(&text, v, 0, 0) != null) {
                    text.clearRetainingCapacity();
                    value.display(&text, v, false);
                }
                source.printable(&out, text.items, false);
                if (short) return .{ .text = clip(out.items, nested_max), .right = false };
            },
            else => {
                right = v == .int or v == .float;
                source.printable(&out, value.toDisplayString(v), false);
            },
        }
        return .{ .text = out.items, .right = right };
    }

    fn heading(name: []const u8) []const u8 {
        var out: std.ArrayList(u8) = .empty;
        source.printable(&out, name, false);
        return out.items;
    }

    /// Choose the columns and their widths. When the terminal is too narrow,
    /// columns go from the right (a description lists them by importance);
    /// when three still do not fit, one field a line loses nothing.
    fn layout(t: *Table) void {
        const names = t.fields(t.rows.items, t.opts.listing and t.opts.all_fields);
        t.names = names;
        t.listing = t.opts.listing or names.len == 0;
        if (t.listing) return;
        t.widths = mem.gpa.alloc(usize, names.len) catch oom();
        for (names, t.widths) |name, *w| {
            w.* = width.of(heading(name));
            for (t.rows.items) |r| w.* = @max(w.*, width.of(t.cell(r, name, true).text));
            // Sum rows already here are measured with the rest.
            for (t.totals.items) |r| w.* = @max(w.*, width.of(t.cell(r, name, true).text));
        }
        // A table still being fed may reach numbers wider than those seen.
        const seen = t.rows.items.len;
        t.number = if (seen >= sample) 5 else mem.print("{d}", .{seen -| 1}).len;
        const limit = t.opts.width orelse return;
        // A very long first column (a name) is cut rather than losing the rest.
        t.widths[0] = @min(t.widths[0], @max(30, limit / 2));
        var count = names.len;
        // Between two columns: two blanks, or ` │ ` and the frame around all.
        const gap: usize = if (t.opts.border == .none) 2 else 3;
        var total: usize = if (t.opts.border == .none) 0 else t.number + 3 + 1 + 2;
        for (t.widths) |w| total += w + gap;
        total -|= 2;
        while (total > limit and count > 3) {
            count -= 1;
            total -= t.widths[count] + gap;
        }
        if (total > limit) {
            t.listing = true;
            return;
        }
        t.left_out = names[count..];
        t.names = names[0..count];
        t.widths = t.widths[0..count];
    }

    fn pad(out: *std.ArrayList(u8), n: usize) void {
        for (0..n) |_| out.append(mem.gpa, ' ') catch oom();
    }

    /// The upright line of a boxed row.
    fn down(t: *const Table, out: *std.ArrayList(u8)) void {
        const paint = if (t.opts.color) on(.border) else "";
        append(out, paint);
        append(out, lines(t.opts.border).down);
        if (paint.len > 0) append(out, "\x1b[0m");
    }

    /// One cell of a boxed row, with the line after it.
    fn boxCell(t: *const Table, out: *std.ArrayList(u8), text: []const u8, w: usize, before: usize, paint: []const u8, plain_from: usize) void {
        const spare = w -| width.of(text);
        const left = @min(before, spare);
        pad(out, left + 1);
        painted(out, text, paint, plain_from);
        pad(out, spare - left + 1);
        t.down(out);
    }

    /// `text` in `paint`, except the bytes from `plain_from` on.
    fn painted(out: *std.ArrayList(u8), text: []const u8, paint: []const u8, plain_from: usize) void {
        const k = @min(plain_from, text.len);
        append(out, paint);
        append(out, text[0..k]);
        if (paint.len > 0) append(out, "\x1b[0m");
        append(out, text[k..]);
    }

    fn header(t: *Table) void {
        if (t.boxed()) {
            t.rule(.top);
            var line: std.ArrayList(u8) = .empty;
            t.down(&line);
            const paint = if (t.opts.color) on(.heading) else "";
            t.boxCell(&line, "#", t.number, t.number -| 1, paint, std.math.maxInt(usize));
            for (t.names, t.widths) |name, w| {
                const text = clip(heading(name), @max(w, 1));
                t.boxCell(&line, text, w, (w -| width.of(text)) / 2, paint, std.math.maxInt(usize));
            }
            t.emit(&line);
            t.rule(.middle);
            return;
        }
        var out: std.ArrayList(u8) = .empty;
        if (t.opts.color) append(&out, on(.heading));
        for (t.names, t.widths, 0..) |name, w, i| {
            if (i > 0) pad(&out, 2);
            const text = clip(heading(name), @max(w, 1));
            const right = t.rows.items.len > 0 and t.cell(t.rows.items[0], name, true).right;
            if (right) pad(&out, w -| width.of(text));
            append(&out, text);
            if (!right and i + 1 < t.names.len) pad(&out, w -| width.of(text));
        }
        if (t.opts.color) append(&out, "\x1b[0m");
        t.emit(&out);
    }

    /// The sequence turning one of dksh's colors on; empty for none.
    fn on(item: colors.Item) []const u8 {
        const code = source.colorOf(item);
        return if (code.len == 0) "" else mem.print("\x1b[{s}m", .{code});
    }

    fn color(record: Value) []const u8 {
        const kind = field(record, "type") orelse return "";
        if (kind != .str) return "";
        // The user's LS_COLORS first: an executable is green, a folder as ls shows it. Unset, ls's
        // built-in colors apply, as they do to ls itself (a shell that never ran dircolors has none set).
        const set = source.envText("LS_COLORS");
        const ls_colors = if (set.len > 0) set else colors.ls_defaults;
        if (ls_colors.len > 0) {
            const mode = if (field(record, "mode_string")) |m| (if (m == .str) m.str else "") else "";
            const name = if (field(record, "name")) |n| (if (n == .str) n.str else "") else "";
            if (colors.ofListing(ls_colors, kind.str, mode, name)) |code| {
                if (code.len == 0 or std.mem.eql(u8, code, "0") or std.mem.eql(u8, code, "00")) return "";
                return mem.print("\x1b[{s}m", .{terminfo.adapt(code)});
            }
        }
        if (std.mem.eql(u8, kind.str, "directory") or std.mem.eql(u8, kind.str, "dir")) return on(.directory);
        if (std.mem.eql(u8, kind.str, "symlink") or std.mem.eql(u8, kind.str, "link")) return on(.link);
        return "";
    }

    fn row(t: *Table, record: Value) void {
        var out: std.ArrayList(u8) = .empty;
        if (t.listing) {
            if (t.written > 0) t.emit(&out);
            t.written += 1;
            const names = t.fields(&.{record}, t.opts.all_fields or t.opts.columns == null);
            var longest: usize = 0;
            for (names) |n| longest = @max(longest, width.of(heading(n)));
            for (names) |name| {
                out = .empty;
                const label = heading(name);
                if (t.opts.color) append(&out, on(.heading));
                append(&out, label);
                if (t.opts.color) append(&out, "\x1b[0m");
                append(&out, ":");
                pad(&out, longest -| width.of(label) + 1);
                append(&out, t.cell(record, name, false).text);
                t.emit(&out);
            }
            return;
        }
        t.written += 1;
        if (t.boxed()) {
            t.down(&out);
            var digits: []const u8 = "";
            if (!t.summing) {
                digits = mem.print("{d}", .{t.index});
                t.index += 1;
            }
            t.boxCell(&out, digits, t.number, t.number -| digits.len, if (t.opts.color) on(.heading) else "", std.math.maxInt(usize));
            for (t.names, t.widths, 0..) |name, w, i| {
                var c = t.cell(record, name, true);
                if (i == 0 and t.opts.width != null) c.text = clip(c.text, @max(w, 30));
                var paint: []const u8 = "";
                if (t.opts.color) {
                    if (i == 0) paint = color(record);
                    if (paint.len == 0) {
                        if (c.paint) |item| paint = on(item);
                    }
                }
                t.boxCell(&out, c.text, w, if (c.right) w -| width.of(c.text) else 0, paint, c.plain_from);
            }
            t.emit(&out);
            return;
        }
        for (t.names, t.widths, 0..) |name, w, i| {
            if (i > 0) pad(&out, 2);
            var c = t.cell(record, name, true);
            if (i == 0 and t.opts.width != null) c.text = clip(c.text, @max(w, 30));
            if (c.right) pad(&out, w -| width.of(c.text));
            const paint = if (i == 0 and t.opts.color) color(record) else "";
            painted(&out, c.text, paint, c.plain_from);
            if (!c.right and i + 1 < t.names.len) pad(&out, w -| width.of(c.text));
        }
        t.emit(&out);
    }
};

test "sizes and clipping" {
    var out: std.ArrayList(u8) = .empty;
    size(&out, 1023);
    try std.testing.expectEqualStrings("1023 B", out.items);
    out.clearRetainingCapacity();
    size(&out, 1536);
    try std.testing.expectEqualStrings("1.5 KB", out.items);
    out.clearRetainingCapacity();
    size(&out, std.math.maxInt(i64));
    try std.testing.expectEqualStrings("8.0 EB", out.items);
}
