// SPDX-License-Identifier: GPL-2.0-or-later
//! The `term` and `ui` groups. Widgets draw with plain text, so they work on
//! any terminal; every string they draw is made unable to control it.

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const value = @import("value.zig");
const term = @import("term.zig");
const width = @import("width.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;
const Out = std.ArrayList(u8);

fn put(o: *Out, text: []const u8) void {
    o.appendSlice(mem.gpa, text) catch @panic("out of memory");
}

fn str(s: []const u8) Value {
    return .{ .str = s };
}

fn int(n: anytype) Value {
    return .{ .int = @intCast(n) };
}

fn envText(ip: *Interp, name: []const u8) []const u8 {
    const v = ip.env_map.get(name) orelse return "";
    return if (v == .str) v.str else "";
}

// ================================================================ options

/// The map of settings a function was given. A key it does not know is an
/// error, so a misspelt one does not pass unnoticed.
const Options = struct {
    ip: *Interp,
    span: Span,
    name: []const u8,
    map: ?*value.Map,

    fn of(ip: *Interp, name: []const u8, v: ?Value, known: []const []const u8, span: Span) Error!Options {
        const given = v orelse Value.null_;
        if (given == .null_) return .{ .ip = ip, .span = span, .name = name, .map = null };
        if (given != .map) return ip.raise(span, "{s}: the settings must be a map, got {s}", .{ name, given.typeName() });
        for (given.map.m.keys()) |key| {
            for (known) |k| {
                if (std.mem.eql(u8, k, key)) break;
            } else return ip.raise(span, "{s}: unknown setting `{s}`", .{ name, key });
        }
        return .{ .ip = ip, .span = span, .name = name, .map = given.map };
    }

    fn get(o: Options, key: []const u8) ?Value {
        const m = o.map orelse return null;
        const v = m.get(key) orelse return null;
        return if (v == .null_) null else v;
    }

    fn number(o: Options, key: []const u8, default: i64) Error!i64 {
        const v = o.get(key) orelse return default;
        if (v != .int) return o.ip.raise(o.span, "{s}: `{s}` must be an int, got {s}", .{ o.name, key, v.typeName() });
        return v.int;
    }

    /// A count of cells or pixels: not negative, and not absurd.
    fn count(o: Options, key: []const u8, default: usize) Error!usize {
        const n = try o.number(key, @intCast(default));
        return @intCast(std.math.clamp(n, 0, 100_000));
    }

    fn maybe(o: Options, key: []const u8) Error!?u32 {
        if (o.get(key) == null) return null;
        const n = try o.number(key, 0);
        if (n < 0 or n > std.math.maxInt(u32)) return o.ip.raise(o.span, "{s}: `{s}` is out of range", .{ o.name, key });
        return @intCast(n);
    }

    fn flag(o: Options, key: []const u8, default: bool) Error!bool {
        const v = o.get(key) orelse return default;
        if (v != .bool_) return o.ip.raise(o.span, "{s}: `{s}` must be a bool, got {s}", .{ o.name, key, v.typeName() });
        return v.bool_;
    }

    fn text(o: Options, key: []const u8, default: []const u8) Error![]const u8 {
        const v = o.get(key) orelse return default;
        return value.toDisplayString(v);
    }
};

// ================================================================= styles

const style_keys = [_][]const u8{ "fg", "bg", "bold", "dim", "underline", "reverse" };
const colors = [_][]const u8{ "black", "red", "green", "yellow", "blue", "magenta", "cyan", "white" };

fn colorCode(o: Options, key: []const u8, base: u32, out: *Out) Error!void {
    const v = o.get(key) orelse return;
    if (v == .int) {
        if (v.int < 0 or v.int > 255) return o.ip.raise(o.span, "{s}: a color number is 0 to 255", .{o.name});
        return put(out, mem.print(";{d};5;{d}", .{ base + 8, v.int }));
    }
    var name = if (v == .str) v.str else return o.ip.raise(o.span, "{s}: `{s}` must be a color name or number", .{ o.name, key });
    var bright: u32 = 0;
    if (std.mem.startsWith(u8, name, "bright-")) {
        name = name[7..];
        bright = 60;
    }
    for (colors, 0..) |c, i| {
        if (std.mem.eql(u8, c, name)) return put(out, mem.print(";{d}", .{base + bright + i}));
    }
    return o.ip.raise(o.span, "{s}: unknown color `{s}`", .{ o.name, name });
}

/// The escape sequence that turns the style on; "" where none should be sent.
/// NO_COLOR drops the colors and keeps bold and the like.
fn sgr(o: Options) Error![]const u8 {
    var codes: Out = .empty;
    if (try o.flag("bold", false)) put(&codes, ";1");
    if (try o.flag("dim", false)) put(&codes, ";2");
    if (try o.flag("underline", false)) put(&codes, ";4");
    if (try o.flag("reverse", false)) put(&codes, ";7");
    var color: Out = .empty;
    try colorCode(o, "fg", 30, &color);
    try colorCode(o, "bg", 40, &color);
    if (envText(o.ip, "NO_COLOR").len == 0) put(&codes, color.items);
    if (codes.items.len == 0 or !sys.isatty(1)) return "";
    if (std.mem.eql(u8, envText(o.ip, "TERM"), "dumb")) return "";
    return mem.print("\x1b[{s}m", .{codes.items[1..]});
}

fn styled(o: Options, text: []const u8) Error![]const u8 {
    const on = try sgr(o);
    if (on.len == 0) return text;
    return mem.print("{s}{s}\x1b[0m", .{ on, text });
}

// =================================================================== term

pub fn isTerminal(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = ip;
    _ = args;
    _ = span;
    return .{ .bool_ = term.hasScreen() };
}

pub fn size(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = args;
    _ = span;
    var s = term.size();
    if (!sys.isatty(0) and !sys.isatty(1) and !sys.isatty(2)) {
        s.columns = std.fmt.parseInt(u32, envText(ip, "COLUMNS"), 10) catch 80;
        s.rows = std.fmt.parseInt(u32, envText(ip, "LINES"), 10) catch 24;
    }
    const m = Value.newMap();
    m.put("columns", int(s.columns));
    m.put("rows", int(s.rows));
    m.put("width", int(s.width));
    m.put("height", int(s.height));
    return .{ .map = m };
}

pub fn write(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const o = try Options.of(ip, "term.write", if (args.len > 1) args[1] else null, &style_keys, span);
    const text = term.cleanStyled(value.toDisplayString(args[0]), true, if (sys.isatty(1)) .keep else .drop);
    sys.write(1, try styled(o, text));
    return .null_;
}

pub fn style(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const o = try Options.of(ip, "term.style", args[1], &style_keys, span);
    return str(try styled(o, term.cleanStyled(value.toDisplayString(args[0]), true, .keep)));
}

fn escapeOut(text: []const u8) void {
    if (sys.isatty(1)) sys.write(1, text);
}

pub fn moveTo(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .int or args[1] != .int) return ip.raise(span, "term.moveTo needs a column and a row", .{});
    const x = std.math.clamp(args[0].int, 0, 99_999);
    const y = std.math.clamp(args[1].int, 0, 99_999);
    escapeOut(mem.print("\x1b[{d};{d}H", .{ y + 1, x + 1 }));
    return .null_;
}

pub fn clear(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = ip;
    _ = args;
    _ = span;
    escapeOut("\x1b[H\x1b[2J");
    return .null_;
}

pub fn cursor(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .bool_) return ip.raise(span, "term.cursor needs true or false", .{});
    // Outside a screen nothing would show it again.
    if (args[0].bool_) escapeOut("\x1b[?25h") else if (term.inScreen()) escapeOut("\x1b[?25l");
    return .null_;
}

/// Run `body` with a session open, closing it however the body ends.
fn within(ip: *Interp, screen: bool, name: []const u8, span: Span) Error!void {
    if (!term.begin(screen, ip.interactive)) return ip.raise(span, "{s} needs a terminal", .{name});
}

fn finish(ip: *Interp, screen: bool, span: Span) Error!void {
    term.end(screen);
    // A Ctrl-C that no statement saw still stops the script.
    if (term.takeInterrupt()) return ip.interrupted(span);
}

pub fn screenOf(ip: *Interp, args: []const Value, span: Span) Error!Value {
    try within(ip, true, "term.screen", span);
    const result = ip.callValue(args[0], &.{}, span) catch |e| {
        term.end(true);
        return e;
    };
    try finish(ip, true, span);
    return result;
}

pub fn readKey(ip: *Interp, args: []const Value, span: Span) Error!Value {
    var timeout: i64 = -1;
    if (args.len > 0 and args[0] != .null_) {
        const seconds: f64 = switch (args[0]) {
            .int => |i| @floatFromInt(i),
            .float => |f| f,
            else => return ip.raise(span, "term.readKey needs a number of seconds, got {s}", .{args[0].typeName()}),
        };
        if (!(seconds >= 0)) return ip.raise(span, "term.readKey needs a time of 0 or more", .{});
        timeout = @intFromFloat(@min(seconds * 1000, 1e12));
    }
    // Without a terminal there are no keys to name.
    if (!term.begin(false, ip.interactive)) return .null_;
    defer term.end(false);
    const deadline = term.milliseconds() + @max(timeout, 0);
    var left = timeout;
    while (true) {
        switch (term.readKey(left, !ip.in_trap)) {
            .key => |k| return str(k),
            .timeout => return .null_,
            .eof => return str("eof"),
            .interrupt => {
                _ = term.takeInterrupt();
                return ip.interrupted(span);
            },
            // Run the script's trap, then carry on waiting.
            .signal => {
                try ip.runTraps();
                if (timeout >= 0) left = @max(deadline - term.milliseconds(), 0);
            },
        }
    }
}

pub fn hasGraphics(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = args;
    _ = span;
    return .{ .bool_ = term.hasGraphics(envText(ip, "TERM"), ip.interactive) };
}

// =============================================================== graphics

fn needGraphics(ip: *Interp, name: []const u8, span: Span) Error!void {
    if (!term.hasGraphics(envText(ip, "TERM"), ip.interactive)) {
        return ip.raise(span, "{s}: this terminal has no Kitty graphics; test term.hasGraphics() first", .{name});
    }
}

fn imageId(ip: *Interp, v: Value, span: Span) Error!u32 {
    if (v != .int or v.int <= 0 or v.int > std.math.maxInt(u32)) return ip.raise(span, "an image id is the number term.image gave", .{});
    return @intCast(v.int);
}

pub fn image(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const name = "term.image";
    const o = try Options.of(ip, name, if (args.len > 1) args[1] else null, &.{ "format", "width", "height", "columns", "rows", "id", "keepCursor", "zlib", "show" }, span);
    if (args[0] != .str) return ip.raise(span, "{s} needs the picture's data (readFile), got {s}", .{ name, args[0].typeName() });
    const data = args[0].str;
    const format_name = try o.text("format", "png");
    const format: @FieldType(@import("kitty_zig").graphics.Transmit, "format") = if (std.mem.eql(u8, format_name, "png"))
        .png
    else if (std.mem.eql(u8, format_name, "rgb"))
        .rgb
    else if (std.mem.eql(u8, format_name, "rgba"))
        .rgba
    else
        return ip.raise(span, "{s}: format is \"png\", \"rgb\" or \"rgba\"", .{name});
    const zlib = try o.flag("zlib", false);
    const w = (try o.maybe("width")) orelse 0;
    const h = (try o.maybe("height")) orelse 0;
    if (format == .png) {
        if (!std.mem.startsWith(u8, data, "\x89PNG\r\n\x1a\n")) return ip.raise(span, "{s}: this is not PNG data; for pixels give format, width and height", .{name});
        if (zlib) return ip.raise(span, "{s}: PNG data is already compressed", .{name});
    } else {
        if (w == 0 or h == 0) return ip.raise(span, "{s}: pixel data needs width and height", .{name});
        const per: u64 = if (format == .rgb) 3 else 4;
        if (!zlib and @as(u64, w) * h * per != data.len) return ip.raise(span, "{s}: {d} by {d} {s} is {d} bytes, got {d}", .{ name, w, h, format_name, @as(u64, w) * h * per, data.len });
    }
    const columns = try o.maybe("columns");
    const rows = try o.maybe("rows");
    if ((columns orelse 1) == 0 or (rows orelse 1) == 0) return ip.raise(span, "{s}: columns and rows start at 1", .{name});
    const id = if (o.get("id")) |v| try imageId(ip, v, span) else null;
    try needGraphics(ip, name, span);
    const sent = term.sendImage(data, .{
        .format = format,
        .width = w,
        .height = h,
        .columns = columns,
        .rows = rows,
        .id = id,
        .zlib = zlib,
        .keep_cursor = try o.flag("keepCursor", false),
        .action = if (try o.flag("show", true)) .transmit_display else .transmit,
    }) catch return ip.raise(span, "{s}: cannot send this picture", .{name});
    return int(sent);
}

pub fn placeImage(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const name = "term.placeImage";
    const o = try Options.of(ip, name, if (args.len > 1) args[1] else null, &.{ "columns", "rows", "z", "keepCursor", "placement", "crop" }, span);
    const id = try imageId(ip, args[0], span);
    var p: @import("kitty_zig").graphics.Placement = .{
        .columns = try o.maybe("columns"),
        .rows = try o.maybe("rows"),
        .placement_id = try o.maybe("placement"),
        .keep_cursor = try o.flag("keepCursor", false),
    };
    if (o.get("z") != null) p.z = @intCast(std.math.clamp(try o.number("z", 0), std.math.minInt(i32), std.math.maxInt(i32)));
    if (o.get("crop")) |c| {
        const crop = try Options.of(ip, name, c, &.{ "x", "y", "width", "height" }, span);
        p.crop = .{
            .x = (try crop.maybe("x")) orelse 0,
            .y = (try crop.maybe("y")) orelse 0,
            .width = (try crop.maybe("width")) orelse 0,
            .height = (try crop.maybe("height")) orelse 0,
        };
    }
    try needGraphics(ip, name, span);
    term.placeImage(id, p) catch return ip.raise(span, "{s}: cannot write to the terminal", .{name});
    return .null_;
}

pub fn deleteImage(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const id = try imageId(ip, args[0], span);
    try needGraphics(ip, "term.deleteImage", span);
    term.deleteImage(id);
    return .null_;
}

/// Every picture this shell has put up; those of other programs stay.
pub fn deleteImages(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = args;
    _ = span;
    _ = ip;
    if (sys.isatty(1)) term.deleteImages();
    return .null_;
}

// ===================================================================== ui

/// A part of the screen, in cells, counted from 0.
const Rect = struct { x: usize, y: usize, w: usize, h: usize };

const rect_keys = [_][]const u8{ "x", "y", "width", "height" };

fn screenSize() term.Size {
    return term.size();
}

fn rectOf(o: Options, default_height: ?usize) Error!Rect {
    const s = screenSize();
    const x = try o.count("x", 0);
    const y = try o.count("y", 0);
    return .{
        .x = x,
        .y = y,
        .w = @min(try o.count("width", s.columns -| x), 2000),
        .h = @min(try o.count("height", default_height orelse s.rows -| y), 2000),
    };
}

fn at(o: *Out, x: usize, y: usize) void {
    put(o, mem.print("\x1b[{d};{d}H", .{ y + 1, x + 1 }));
}

fn emit(o: *Out) void {
    if (sys.isatty(1)) sys.write(1, o.items);
}

fn repeat(o: *Out, text: []const u8, n: usize) void {
    for (0..n) |_| put(o, text);
}

fn drawBox(o: *Out, r: Rect, title: []const u8, on: []const u8) void {
    if (r.w < 2 or r.h < 2) return;
    const inner = r.w - 2;
    at(o, r.x, r.y);
    put(o, on);
    put(o, "┌");
    var used: usize = 0;
    if (title.len > 0 and inner >= 4) {
        const shown = term.clean(title, false);
        const cut = term.fit(shown, @min(width.of(shown), inner - 3));
        put(o, "─ ");
        put(o, cut);
        put(o, " ");
        used = 3 + width.of(cut);
    }
    repeat(o, "─", inner -| used);
    put(o, "┐");
    for (1..r.h - 1) |i| {
        at(o, r.x, r.y + i);
        put(o, "│");
        repeat(o, " ", inner);
        put(o, "│");
    }
    at(o, r.x, r.y + r.h - 1);
    put(o, "└");
    repeat(o, "─", inner);
    put(o, "┘\x1b[0m");
}

pub fn box(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const o = try Options.of(ip, "ui.box", args[0], &(rect_keys ++ style_keys ++ .{"title"}), span);
    const r = try rectOf(o, null);
    var out: Out = .empty;
    drawBox(&out, r, try o.text("title", ""), try sgr(o));
    emit(&out);
    return .null_;
}

/// One line of text in a row of `r.w` cells.
fn drawLine(o: *Out, x: usize, y: usize, w: usize, text: []const u8, on: []const u8) void {
    if (w == 0) return;
    at(o, x, y);
    put(o, on);
    put(o, term.fit(text, w));
    if (on.len > 0) put(o, "\x1b[0m");
}

pub fn label(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const o = try Options.of(ip, "ui.label", args[0], &(rect_keys ++ style_keys ++ .{ "text", "align" }), span);
    const r = try rectOf(o, 1);
    const text = term.clean(try o.text("text", ""), false);
    const side = try o.text("align", "left");
    var pad: usize = 0;
    const w = width.of(text);
    if (std.mem.eql(u8, side, "right")) pad = r.w -| w else if (std.mem.eql(u8, side, "center")) pad = (r.w -| w) / 2 else if (!std.mem.eql(u8, side, "left")) return ip.raise(span, "ui.label: align is \"left\", \"center\" or \"right\"", .{});
    var line: Out = .empty;
    repeat(&line, " ", pad);
    put(&line, text);
    var out: Out = .empty;
    drawLine(&out, r.x, r.y, r.w, line.items, try sgr(o));
    emit(&out);
    return .null_;
}

/// The text as lines of at most `w` cells, broken at spaces where it can be.
fn wrapped(text: []const u8, w: usize, wrap: bool) []const []const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    const add = struct {
        fn add(l: *std.ArrayList([]const u8), s: []const u8) void {
            l.append(mem.gpa, s) catch @panic("out of memory");
        }
    }.add;
    var it = std.mem.splitScalar(u8, term.clean(text, true), '\n');
    while (it.next()) |line| {
        var rest = line;
        while (wrap and w > 0 and width.of(rest) > w) {
            var cut = term.prefix(rest, w);
            if (cut == 0) break; // one character wider than the space
            if (cut < rest.len and rest[cut] != ' ') {
                if (std.mem.lastIndexOfScalar(u8, rest[0..cut], ' ')) |space| {
                    if (std.mem.trim(u8, rest[0..space], " ").len > 0) cut = space;
                }
            }
            add(&lines, rest[0..cut]);
            rest = std.mem.trimStart(u8, rest[cut..], " ");
        }
        add(&lines, rest);
    }
    // A final newline is not a line of its own.
    if (lines.items.len > 1 and lines.items[lines.items.len - 1].len == 0) _ = lines.pop();
    return lines.items;
}

fn drawText(o: *Out, r: Rect, lines: []const []const u8, scroll: usize, on: []const u8) void {
    for (0..r.h) |row| {
        const line = if (scroll + row < lines.len) lines[scroll + row] else "";
        drawLine(o, r.x, r.y + row, r.w, line, on);
    }
}

pub fn textView(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const o = try Options.of(ip, "ui.text", args[0], &(rect_keys ++ style_keys ++ .{ "text", "scroll", "wrap" }), span);
    const r = try rectOf(o, null);
    const lines = wrapped(try o.text("text", ""), r.w, try o.flag("wrap", true));
    const scroll = @min(try o.count("scroll", 0), lines.len -| r.h);
    var out: Out = .empty;
    drawText(&out, r, lines, scroll, try sgr(o));
    emit(&out);
    const m = Value.newMap();
    m.put("scroll", int(scroll));
    m.put("lines", int(lines.len));
    m.put("rows", int(r.h));
    return .{ .map = m };
}

/// Where a list of `n` shown in `h` rows should start so `selected` is seen.
fn scrollFor(n: usize, h: usize, selected: usize, scroll: usize) usize {
    var top = @min(scroll, n -| h);
    if (selected < top) top = selected;
    if (h > 0 and selected >= top + h) top = selected + 1 - h;
    return top;
}

fn drawList(o: *Out, r: Rect, items: []const Value, selected: usize, scroll: usize, on: []const u8, focused: bool) void {
    for (0..r.h) |row| {
        const i = scroll + row;
        const text = if (i < items.len) mem.print(" {s}", .{term.clean(value.toDisplayString(items[i]), false)}) else "";
        const mark: []const u8 = if (i == selected and i < items.len) (if (focused) "\x1b[7m" else "\x1b[1m") else on;
        drawLine(o, r.x, r.y + row, r.w, text, mark);
    }
}

fn itemsOf(o: Options, v: ?Value) Error![]const Value {
    const items = v orelse return &.{};
    if (items != .array) return o.ip.raise(o.span, "{s}: the items must be an array, got {s}", .{ o.name, items.typeName() });
    return items.array.items.items;
}

pub fn list(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const o = try Options.of(ip, "ui.list", args[0], &(rect_keys ++ style_keys ++ .{ "items", "selected", "scroll", "focused" }), span);
    const r = try rectOf(o, null);
    const items = try itemsOf(o, o.get("items"));
    const selected = @min(try o.count("selected", 0), items.len -| 1);
    const scroll = scrollFor(items.len, r.h, selected, try o.count("scroll", 0));
    var out: Out = .empty;
    drawList(&out, r, items, selected, scroll, try sgr(o), try o.flag("focused", true));
    emit(&out);
    const m = Value.newMap();
    m.put("selected", int(selected));
    m.put("scroll", int(scroll));
    return .{ .map = m };
}

pub fn status(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const o = try Options.of(ip, "ui.status", if (args.len > 1) args[1] else null, &(style_keys ++ .{"y"}), span);
    const s = screenSize();
    const y = try o.count("y", s.rows -| 1);
    var on = try sgr(o);
    if (on.len == 0) on = "\x1b[7m";
    var out: Out = .empty;
    // One cell short on the last row, so the screen cannot scroll.
    drawLine(&out, 0, y, s.columns -| 1, mem.print(" {s}", .{term.clean(value.toDisplayString(args[0]), false)}), on);
    emit(&out);
    return .null_;
}

pub fn progress(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const o = try Options.of(ip, "ui.progress", args[0], &(rect_keys ++ style_keys ++ .{ "value", "label" }), span);
    const r = try rectOf(o, 1);
    const v: f64 = switch (o.get("value") orelse Value{ .int = 0 }) {
        .int => |i| @floatFromInt(i),
        .float => |f| f,
        else => return ip.raise(span, "ui.progress: value is a number from 0 to 1", .{}),
    };
    const part = if (std.math.isNan(v)) 0 else std.math.clamp(v, 0, 1);
    const name = term.clean(try o.text("label", ""), false);
    const tail = mem.print(" {d}%", .{@as(u32, @intFromFloat(@round(part * 100)))});
    const head: []const u8 = if (name.len > 0) mem.print("{s} ", .{name}) else "";
    const bar = r.w -| (width.of(head) + 5);
    const full: usize = @intFromFloat(@round(part * @as(f64, @floatFromInt(bar))));
    var line: Out = .empty;
    put(&line, head);
    repeat(&line, "█", full);
    repeat(&line, "░", bar - full);
    put(&line, tail);
    var out: Out = .empty;
    drawLine(&out, r.x, r.y, r.w, line.items, try sgr(o));
    emit(&out);
    return .null_;
}

// ----------------------------------------------- widgets that wait for keys

fn waitKey(ip: *Interp, span: Span) Error![]const u8 {
    while (true) {
        switch (term.readKey(-1, !ip.in_trap)) {
            .key => |k| return k,
            .eof => return "escape",
            .interrupt => {
                _ = term.takeInterrupt();
                return ip.interrupted(span);
            },
            .timeout => {},
            // Run the trap, then carry on.
            .signal => try ip.runTraps(),
        }
    }
}

/// The key moves a position in `n` items shown `page` at a time.
fn move(k: []const u8, now: usize, n: usize, page: usize) ?usize {
    const last = n -| 1;
    if (std.mem.eql(u8, k, "up") or std.mem.eql(u8, k, "k")) return now -| 1;
    if (std.mem.eql(u8, k, "down") or std.mem.eql(u8, k, "j")) return @min(now + 1, last);
    if (std.mem.eql(u8, k, "pageup")) return now -| page;
    if (std.mem.eql(u8, k, "pagedown") or std.mem.eql(u8, k, " ")) return @min(now + page, last);
    if (std.mem.eql(u8, k, "home")) return 0;
    if (std.mem.eql(u8, k, "end")) return last;
    return null;
}

fn is(k: []const u8, name: []const u8) bool {
    return std.mem.eql(u8, k, name);
}

/// A box in the middle of the screen with room for `w` by `h` inside.
fn centered(w: usize, h: usize) Rect {
    const s = screenSize();
    const bw = @min(w + 4, s.columns);
    const bh = @min(h + 2, s.rows -| 1);
    return .{ .x = (s.columns - bw) / 2, .y = (s.rows -| 1 -| bh) / 2, .w = bw, .h = bh };
}

fn inside(r: Rect) Rect {
    return .{ .x = r.x + 2, .y = r.y + 1, .w = r.w -| 4, .h = r.h -| 2 };
}

pub fn menu(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const o = try Options.of(ip, "ui.menu", if (args.len > 1) args[1] else null, &.{ "title", "selected" }, span);
    const items = try itemsOf(o, args[0]);
    if (items.len == 0) return .null_;
    const title = try o.text("title", "");
    var selected = @min(try o.count("selected", 0), items.len - 1);
    var scroll: usize = 0;
    var widest = width.of(term.clean(title, false)) + 2;
    for (items) |item| widest = @max(widest, width.of(term.clean(value.toDisplayString(item), false)) + 2);
    try within(ip, true, "ui.menu", span);
    var showing = true;
    errdefer if (showing) term.end(true);
    const chosen: ?usize = while (true) {
        const r = centered(widest, items.len);
        const in = inside(r);
        scroll = scrollFor(items.len, in.h, selected, scroll);
        var out: Out = .empty;
        put(&out, "\x1b[H\x1b[2J");
        drawBox(&out, r, title, "");
        drawList(&out, in, items, selected, scroll, "", true);
        emit(&out);
        const k = try waitKey(ip, span);
        if (is(k, "enter")) break selected;
        if (is(k, "escape") or is(k, "q")) break null;
        if (move(k, selected, items.len, @max(in.h, 1))) |n| selected = n;
    };
    showing = false;
    try finish(ip, true, span);
    return if (chosen) |i| int(i) else .null_;
}

pub fn confirm(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const question = value.toDisplayString(args[0]);
    try within(ip, true, "ui.confirm", span);
    var showing = true;
    errdefer if (showing) term.end(true);
    var yes = false;
    while (true) {
        const s = screenSize();
        const w = @max(@min(width.of(term.clean(question, false)), s.columns -| 6), 16);
        const lines = wrapped(question, w, true);
        const r = centered(w, lines.len + 2);
        const in = inside(r);
        var out: Out = .empty;
        put(&out, "\x1b[H\x1b[2J");
        drawBox(&out, r, "", "");
        drawText(&out, .{ .x = in.x, .y = in.y, .w = in.w, .h = in.h -| 2 }, lines, 0, "");
        const row = in.y + in.h -| 1;
        drawLine(&out, in.x, row, 7, "  Yes  ", if (yes) "\x1b[7m" else "");
        drawLine(&out, in.x + 8, row, 6, "  No  ", if (yes) "" else "\x1b[7m");
        emit(&out);
        const k = try waitKey(ip, span);
        if (is(k, "y") or is(k, "Y")) {
            yes = true;
            break;
        }
        if (is(k, "n") or is(k, "N") or is(k, "escape")) {
            yes = false;
            break;
        }
        if (is(k, "enter")) break;
        if (is(k, "left") or is(k, "right") or is(k, "tab")) yes = !yes;
    }
    showing = false;
    try finish(ip, true, span);
    return .{ .bool_ = yes };
}

pub fn input(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const o = try Options.of(ip, "ui.input", if (args.len > 1) args[1] else null, &.{ "value", "secret" }, span);
    const prompt = value.toDisplayString(args[0]);
    const secret = try o.flag("secret", false);
    var text: Out = .empty;
    put(&text, term.clean(try o.text("value", ""), false));
    try within(ip, true, "ui.input", span);
    var showing = true;
    errdefer if (showing) term.end(true);
    const done = while (true) {
        const s = screenSize();
        const w = @max(@min(s.columns -| 6, 60), 4);
        const r = centered(w, 1);
        const in = inside(r);
        // Show the end of what is typed, where the next character goes.
        var shown: Out = .empty;
        if (secret) {
            var n: usize = 0;
            for (text.items) |c| if (c & 0xC0 != 0x80) {
                n += 1;
            };
            repeat(&shown, "•", n);
        } else put(&shown, text.items);
        var from: usize = 0;
        while (width.of(shown.items[from..]) > in.w -| 1 and from < shown.items.len) {
            from += std.unicode.utf8ByteSequenceLength(shown.items[from]) catch 1;
        }
        var out: Out = .empty;
        put(&out, "\x1b[H\x1b[2J");
        drawBox(&out, r, prompt, "");
        drawLine(&out, in.x, in.y, in.w, shown.items[from..], "");
        drawLine(&out, in.x + width.of(shown.items[from..]), in.y, 1, " ", "\x1b[7m");
        emit(&out);
        const k = try waitKey(ip, span);
        if (is(k, "enter")) break true;
        if (is(k, "escape")) break false;
        if (is(k, "backspace")) {
            var n = text.items.len;
            while (n > 0) {
                n -= 1;
                if (text.items[n] & 0xC0 != 0x80) break;
            }
            text.items.len = n;
        } else if (is(k, "ctrl-u")) {
            text.items.len = 0;
        } else if (isCharacter(k)) put(&text, term.clean(k, false));
    };
    showing = false;
    try finish(ip, true, span);
    return if (done) str(text.items) else .null_;
}

/// A key that stands for itself rather than a name such as "up".
fn isCharacter(k: []const u8) bool {
    if (k.len == 0) return false;
    const n = std.unicode.utf8ByteSequenceLength(k[0]) catch return false;
    return n == k.len;
}

pub fn view(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const o = try Options.of(ip, "ui.view", if (args.len > 1) args[1] else null, &.{"title"}, span);
    const text = value.toDisplayString(args[0]);
    const title = try o.text("title", "");
    try within(ip, true, "ui.view", span);
    var showing = true;
    errdefer if (showing) term.end(true);
    var scroll: usize = 0;
    while (true) {
        const s = screenSize();
        const r: Rect = .{ .x = 0, .y = 0, .w = s.columns, .h = s.rows -| 1 };
        const in = inside(r);
        const lines = wrapped(text, in.w, true);
        const most = lines.len -| in.h;
        scroll = @min(scroll, most);
        var out: Out = .empty;
        put(&out, "\x1b[H\x1b[2J");
        drawBox(&out, r, title, "");
        drawText(&out, in, lines, scroll, "");
        drawLine(&out, 0, s.rows -| 1, s.columns -| 1, " ↑↓ PgUp PgDn scroll   q close", "\x1b[7m");
        emit(&out);
        const k = try waitKey(ip, span);
        if (is(k, "q") or is(k, "escape")) break;
        if (move(k, scroll, most + 1, @max(in.h -| 1, 1))) |n| scroll = n;
    }
    showing = false;
    try finish(ip, true, span);
    return .null_;
}

test "wrapping" {
    const t = std.testing;
    const lines = wrapped("one two three\n\nabcdefghij\n", 7, true);
    try t.expectEqual(@as(usize, 5), lines.len);
    try t.expectEqualStrings("one two", lines[0]);
    try t.expectEqualStrings("three", lines[1]);
    try t.expectEqualStrings("", lines[2]);
    try t.expectEqualStrings("abcdefg", lines[3]);
    try t.expectEqualStrings("hij", lines[4]);
    try t.expectEqual(@as(usize, 3), scrollFor(10, 4, 6, 0));
    try t.expectEqual(@as(usize, 2), scrollFor(10, 4, 2, 5));
}
