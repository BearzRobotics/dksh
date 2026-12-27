// SPDX-License-Identifier: GPL-2.0-or-later
//! The canvas of the `ui` toolkit: named layers of cells (a character, colors
//! and attributes, and at the graphics level a picture), composed into one
//! grid, of which `ui.flush` writes only the cells that changed, in a single
//! write. A script draws the same way at every level: a picture ("sprite") has
//! a character fallback, and the text level keeps the grid in memory only.

const std = @import("std");
const kitty = @import("kitty_zig");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const value = @import("value.zig");
const term = @import("term.zig");
const terminfo = @import("terminfo.zig");
const width = @import("width.zig");
const screen = @import("screen.zig");
const graphics = @import("graphics.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;
const Options = screen.Options;
const Out = std.ArrayList(u8);

const Level = enum { text, screen, graphics };

/// The second half of a character two columns wide.
const cont: u21 = 0x110000;

const bold_bit: u8 = 1;
const dim_bit: u8 = 2;
const underline_bit: u8 = 4;
const reverse_bit: u8 = 8;

const Style = struct {
    fg: i16 = -1,
    bg: i16 = -1,
    attrs: u8 = 0,
};

/// Marks a cell under a picture, in the composed grid at the graphics level.
const covered: u16 = 0xFFFF;

/// One place on the grid. `cp` 0 in a layer is "nothing here: show what is
/// below"; in the composed grid it is a blank.
const Cell = struct {
    cp: u21 = 0,
    style: u16 = 0,
    /// At the graphics level the head cell of a picture: its number, from 1.
    sprite: u16 = 0,
    /// Where in the cell the picture starts, in pixels.
    ox: u8 = 0,
    oy: u8 = 0,

    fn eql(a: Cell, b: Cell) bool {
        return a.cp == b.cp and a.style == b.style and a.sprite == b.sprite and a.ox == b.ox and a.oy == b.oy;
    }
};

const Layer = struct {
    name: []const u8,
    x: i32,
    y: i32,
    w: usize,
    h: usize,
    z: i32,
    seq: usize,
    cells: []Cell,
};

const Sprite = struct {
    name: []const u8,
    id: u32 = 0,
    columns: usize,
    rows: usize,
    /// The characters shown without pictures: `rows` lines of `columns` cells.
    glyph: []const u8,
    style: u16,
    pixels: Value = .null_,
    options: ?*value.Map = null,
    /// Whether the terminal has the picture: it is sent when first needed on
    /// a screen, and again after a redraw.
    sent: bool = false,
};

const Canvas = struct {
    id: usize,
    handle: *value.Map,
    level: Level,
    colors: bool,
    w: usize,
    h: usize,
    layers: std.ArrayList(*Layer) = .empty,
    next_seq: usize = 0,
    styles: std.ArrayList(Style) = .empty,
    sgrs: std.ArrayList(?[]const u8) = .empty,
    /// The shortest sequence that takes the terminal from one style to another, by (from << 16 | to).
    steps: std.AutoHashMapUnmanaged(u32, []const u8) = .empty,
    sprites: std.ArrayList(Sprite) = .empty,
    want: []Cell = &.{},
    shown: []Cell = &.{},
    out: Out = .empty,
    first: bool = true,
    flushes: usize = 0,
    bytes: usize = 0,
    last_bytes: usize = 0,
    last_cells: usize = 0,
};

var canvases: std.ArrayList(*Canvas) = .empty;

// =================================================================== styles

const color_names = [_][]const u8{ "black", "red", "green", "yellow", "blue", "magenta", "cyan", "white" };

fn colorOf(ip: *Interp, name: []const u8, v: ?Value, span: Span) Error!i16 {
    const given = v orelse return -1;
    switch (given) {
        .null_ => return -1,
        .int => |n| {
            if (n < 0 or n > 255) return ip.raise(span, "{s}: a color number is 0 to 255", .{name});
            return @intCast(n);
        },
        .str => |s| {
            var rest = s;
            var base: i16 = 0;
            if (std.mem.startsWith(u8, rest, "bright-")) {
                rest = rest[7..];
                base = 8;
            }
            for (color_names, 0..) |c, i| if (std.mem.eql(u8, c, rest)) return base + @as(i16, @intCast(i));
            return ip.raise(span, "{s}: unknown color `{s}`", .{ name, s });
        },
        else => return ip.raise(span, "{s}: a color is a name or a number", .{name}),
    }
}

const style_keys = [_][]const u8{ "fg", "bg", "bold", "dim", "underline", "reverse" };

fn styleOf(ip: *Interp, c: *Canvas, name: []const u8, v: ?Value, span: Span) Error!u16 {
    const given = v orelse return 0;
    if (given == .null_) return 0;
    return styleFrom(ip, c, name, try Options.of(ip, name, given, &style_keys, span), span);
}

/// The style among the settings in `o`.
fn styleFrom(ip: *Interp, c: *Canvas, name: []const u8, o: Options, span: Span) Error!u16 {
    var s: Style = .{};
    s.fg = try colorOf(ip, name, o.get("fg"), span);
    s.bg = try colorOf(ip, name, o.get("bg"), span);
    if (try o.flag("bold", false)) s.attrs |= bold_bit;
    if (try o.flag("dim", false)) s.attrs |= dim_bit;
    if (try o.flag("underline", false)) s.attrs |= underline_bit;
    if (try o.flag("reverse", false)) s.attrs |= reverse_bit;
    if (!c.colors) {
        s.fg = -1;
        s.bg = -1;
        s.attrs = 0;
    }
    return styleId(c, s);
}

fn styleId(c: *Canvas, s: Style) u16 {
    for (c.styles.items, 0..) |t, i| {
        if (t.fg == s.fg and t.bg == s.bg and t.attrs == s.attrs) return @intCast(i);
    }
    if (c.styles.items.len >= std.math.maxInt(u16)) return 0;
    c.styles.append(mem.gpa, s) catch @panic("out of memory");
    c.sgrs.append(mem.gpa, null) catch @panic("out of memory");
    return @intCast(c.styles.items.len - 1);
}

fn colorParams(out: *Out, n: i16, background: bool) void {
    const base: i16 = if (background) 40 else 30;
    if (n < 8) {
        out.appendSlice(mem.gpa, mem.print(";{d}", .{base + n})) catch @panic("out of memory");
    } else if (n < 16) {
        out.appendSlice(mem.gpa, mem.print(";{d}", .{base + 60 + n - 8})) catch @panic("out of memory");
    } else {
        out.appendSlice(mem.gpa, mem.print(";{d};5;{d}", .{ base + 8, n })) catch @panic("out of memory");
    }
}

/// The sequence that sets the style from nothing, adapted to the terminal.
fn sgrFor(c: *Canvas, id: u16) []const u8 {
    if (c.sgrs.items[id]) |s| return s;
    const s = c.styles.items[id];
    var params: Out = .empty;
    params.appendSlice(mem.gpa, "0") catch @panic("out of memory");
    if (s.attrs & bold_bit != 0) params.appendSlice(mem.gpa, ";1") catch @panic("out of memory");
    if (s.attrs & dim_bit != 0) params.appendSlice(mem.gpa, ";2") catch @panic("out of memory");
    if (s.attrs & underline_bit != 0) params.appendSlice(mem.gpa, ";4") catch @panic("out of memory");
    if (s.attrs & reverse_bit != 0) params.appendSlice(mem.gpa, ";7") catch @panic("out of memory");
    if (s.fg >= 0) colorParams(&params, s.fg, false);
    if (s.bg >= 0) colorParams(&params, s.bg, true);
    const adapted = terminfo.adapt(params.items);
    const text = mem.print("\x1b[{s}m", .{if (adapted.len == 0) "0" else adapted});
    c.sgrs.items[id] = text;
    return text;
}

// ================================================================== handles

fn canvasOf(ip: *Interp, name: []const u8, v: Value, span: Span) Error!*Canvas {
    if (v == .map) {
        if (v.map.get("id")) |id| {
            if (id == .int and id.int >= 0 and @as(usize, @intCast(id.int)) < canvases.items.len) return canvases.items[@intCast(id.int)];
        }
    }
    return ip.raise(span, "{s}: the first argument is a canvas from ui.canvas()", .{name});
}

fn layerOf(ip: *Interp, c: *Canvas, name: []const u8, v: Value, span: Span) Error!*Layer {
    if (v != .str) return ip.raise(span, "{s}: a layer is named by text", .{name});
    for (c.layers.items) |l| if (std.mem.eql(u8, l.name, v.str)) return l;
    return ip.raise(span, "{s}: no layer called `{s}`; make it with ui.layer", .{ name, v.str });
}

fn int(n: anytype) Value {
    return .{ .int = @intCast(n) };
}

fn number(ip: *Interp, name: []const u8, v: Value, span: Span) Error!i64 {
    return switch (v) {
        .int => |n| n,
        .float => |f| @intFromFloat(@floor(std.math.clamp(f, -1e9, 1e9))),
        else => ip.raise(span, "{s}: a position is a number, got {s}", .{ name, v.typeName() }),
    };
}

fn setHandle(c: *Canvas) void {
    c.handle.put("width", int(c.w));
    c.handle.put("height", int(c.h));
}

fn allocate(c: *Canvas) void {
    c.want = mem.gpa.alloc(Cell, c.w * c.h) catch @panic("out of memory");
    c.shown = mem.gpa.alloc(Cell, c.w * c.h) catch @panic("out of memory");
    @memset(c.want, .{});
    forget(c);
}

/// Make the next flush write every cell.
fn forget(c: *Canvas) void {
    @memset(c.shown, .{ .cp = cont + 1 });
    c.first = true;
}

fn levelOf(ip: *Interp, want: []const u8, span: Span) Error!Level {
    const have = (try graphics.termLevel(ip, &.{}, span)).str;
    var h: Level = .text;
    if (std.mem.eql(u8, have, "screen")) h = .screen;
    if (std.mem.eql(u8, have, "graphics")) h = .graphics;
    if (want.len == 0) return h;
    const w = std.meta.stringToEnum(Level, want) orelse return ip.raise(span, "ui.canvas: level is graphics, screen or text", .{});
    return if (@intFromEnum(w) < @intFromEnum(h)) w else h;
}

/// ui.canvas({width, height, level}): a grid, by default as big as the screen.
pub fn canvas(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const o = try Options.of(ip, "ui.canvas", if (args.len > 0) args[0] else null, &.{ "width", "height", "level" }, span);
    const size = screenSize(ip);
    const c = mem.gpa.create(Canvas) catch @panic("out of memory");
    const level = try levelOf(ip, try o.text("level", ""), span);
    c.* = .{
        .id = canvases.items.len,
        .handle = Value.newMap(),
        .level = level,
        .colors = screen.envText(ip, "NO_COLOR").len == 0 and !std.mem.eql(u8, screen.envText(ip, "TERM"), "dumb"),
        .w = @max(try o.count("width", size.columns), 1),
        .h = @max(try o.count("height", size.rows), 1),
    };
    c.w = @min(c.w, 1000);
    c.h = @min(c.h, 1000);
    _ = styleId(c, .{});
    allocate(c);
    canvases.append(mem.gpa, c) catch @panic("out of memory");
    c.handle.put("id", int(c.id));
    c.handle.put("level", .{ .str = @tagName(level) });
    setHandle(c);
    return .{ .map = c.handle };
}

fn screenSize(ip: *Interp) term.Size {
    var s = term.size();
    if (!sys.isatty(0) and !sys.isatty(1) and !sys.isatty(2)) {
        s.columns = std.fmt.parseInt(u32, screen.envText(ip, "COLUMNS"), 10) catch 80;
        s.rows = std.fmt.parseInt(u32, screen.envText(ip, "LINES"), 10) catch 24;
    }
    return s;
}

/// ui.fit(canvas): follow the size of the terminal. True when it changed.
pub fn fit(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const c = try canvasOf(ip, "ui.fit", args[0], span);
    const s = screenSize(ip);
    const w = std.math.clamp(@as(usize, s.columns), 1, 1000);
    const h = std.math.clamp(@as(usize, s.rows), 1, 1000);
    if (w == c.w and h == c.h) return .{ .bool_ = false };
    c.w = w;
    c.h = h;
    allocate(c);
    setHandle(c);
    return .{ .bool_ = true };
}

// ================================================================== layers

const layer_keys = [_][]const u8{ "x", "y", "width", "height", "z" };

fn signedOpt(o: Options, key: []const u8, default: i64) Error!i64 {
    return o.number(key, default);
}

/// ui.layer(canvas, name, {x, y, width, height, z}): make a layer, or move or
/// resize the one called that. Higher z is drawn over lower; the default is the
/// order of making.
pub fn layer(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const c = try canvasOf(ip, "ui.layer", args[0], span);
    if (args[1] != .str) return ip.raise(span, "ui.layer: a layer is named by text", .{});
    const o = try Options.of(ip, "ui.layer", if (args.len > 2) args[2] else null, &layer_keys, span);
    var l: *Layer = undefined;
    var existing = false;
    for (c.layers.items) |x| if (std.mem.eql(u8, x.name, args[1].str)) {
        l = x;
        existing = true;
    };
    if (!existing) {
        l = mem.gpa.create(Layer) catch @panic("out of memory");
        l.* = .{ .name = mem.dupe(args[1].str), .x = 0, .y = 0, .w = c.w, .h = c.h, .z = @intCast(c.next_seq), .seq = c.next_seq, .cells = &.{} };
        c.next_seq += 1;
        c.layers.append(mem.gpa, l) catch @panic("out of memory");
    }
    l.x = @intCast(std.math.clamp(try signedOpt(o, "x", l.x), -100_000, 100_000));
    l.y = @intCast(std.math.clamp(try signedOpt(o, "y", l.y), -100_000, 100_000));
    l.z = @intCast(std.math.clamp(try signedOpt(o, "z", l.z), -1_000_000, 1_000_000));
    const w: usize = @min(try o.count("width", l.w), 1000);
    const h: usize = @min(try o.count("height", l.h), 1000);
    if (!existing or w != l.w or h != l.h or l.cells.len != w * h) {
        l.w = w;
        l.h = h;
        l.cells = mem.gpa.alloc(Cell, w * h) catch @panic("out of memory");
        @memset(l.cells, .{});
    }
    return .null_;
}

/// ui.dropLayer(canvas, name)
pub fn dropLayer(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const c = try canvasOf(ip, "ui.dropLayer", args[0], span);
    const l = try layerOf(ip, c, "ui.dropLayer", args[1], span);
    for (c.layers.items, 0..) |x, i| if (x == l) {
        _ = c.layers.orderedRemove(i);
        break;
    };
    return .null_;
}

/// ui.clearLayer(canvas, name): nothing in it shows any more.
pub fn clearLayer(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const c = try canvasOf(ip, "ui.clearLayer", args[0], span);
    const l = try layerOf(ip, c, "ui.clearLayer", args[1], span);
    @memset(l.cells, .{});
    return .null_;
}

fn setCell(l: *Layer, x: i64, y: i64, cell: Cell) void {
    if (x < 0 or y < 0 or x >= l.w or y >= l.h) return;
    l.cells[@as(usize, @intCast(y)) * l.w + @as(usize, @intCast(x))] = cell;
}

/// Put `text` in the layer from (x, y); returns the column after it.
fn putText(l: *Layer, x0: i64, y: i64, text: []const u8, style: u16) i64 {
    var x = x0;
    var i: usize = 0;
    while (i < text.len) {
        const n = std.unicode.utf8ByteSequenceLength(text[i]) catch 1;
        const cp: u21 = if (i + n <= text.len) (std.unicode.utf8Decode(text[i .. i + n]) catch 0xFFFD) else 0xFFFD;
        i += n;
        const wd = width.ofCodepoint(cp);
        if (wd == 0) continue;
        // A character a terminal could take for a command is not drawn.
        const safe: u21 = if (cp < 0x20 or cp == 0x7f or (cp >= 0x80 and cp < 0xa0)) 0xFFFD else cp;
        setCell(l, x, y, .{ .cp = safe, .style = style });
        if (wd == 2) {
            // Half a character at the edge is not drawn at all.
            if (x + 1 >= l.w) setCell(l, x, y, .{ .cp = ' ', .style = style }) else setCell(l, x + 1, y, .{ .cp = cont, .style = style });
        }
        x += wd;
    }
    return x;
}

/// ui.put(canvas, layer, x, y, text, style = {}): text from a cell on; each
/// line of it a row.
pub fn put(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const c = try canvasOf(ip, "ui.put", args[0], span);
    const l = try layerOf(ip, c, "ui.put", args[1], span);
    const x = try number(ip, "ui.put", args[2], span);
    var y = try number(ip, "ui.put", args[3], span);
    const style = try styleOf(ip, c, "ui.put", if (args.len > 5) args[5] else null, span);
    const text = value.toDisplayString(args[4]);
    var rows = std.mem.splitScalar(u8, text, '\n');
    while (rows.next()) |line| : (y += 1) _ = putText(l, x, y, line, style);
    return .null_;
}

/// ui.fill(canvas, layer, text, style = {}, rect = {x, y, width, height}): the
/// text repeated over the rect (the whole layer by default); "" makes it
/// transparent again.
pub fn fill(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const c = try canvasOf(ip, "ui.fill", args[0], span);
    const l = try layerOf(ip, c, "ui.fill", args[1], span);
    const text = value.toDisplayString(args[2]);
    const style = try styleOf(ip, c, "ui.fill", if (args.len > 3) args[3] else null, span);
    const o = try Options.of(ip, "ui.fill", if (args.len > 4) args[4] else null, &.{ "x", "y", "width", "height" }, span);
    const x0 = try o.count("x", 0);
    const y0 = try o.count("y", 0);
    const w = try o.count("width", l.w -| x0);
    const h = try o.count("height", l.h -| y0);
    // One cell of the pattern; a wide one takes two columns.
    var pat: Layer = .{ .name = "", .x = 0, .y = 0, .w = 8, .h = 1, .z = 0, .seq = 0, .cells = mem.gpa.alloc(Cell, 8) catch @panic("out of memory") };
    @memset(pat.cells, .{});
    const used = if (text.len == 0) 0 else @as(usize, @intCast(putText(&pat, 0, 0, text, style)));
    for (y0..@min(y0 + h, l.h)) |y| {
        var x = x0;
        while (x < @min(x0 + w, l.w)) {
            if (used == 0) {
                l.cells[y * l.w + x] = .{};
                x += 1;
                continue;
            }
            var k: usize = 0;
            while (k < used and x < @min(x0 + w, l.w)) : (k += 1) {
                l.cells[y * l.w + x] = pat.cells[k];
                x += 1;
            }
        }
    }
    return .null_;
}

// ================================================================== sprites

fn spriteIndex(c: *Canvas, name: []const u8) ?usize {
    for (c.sprites.items, 0..) |s, i| if (std.mem.eql(u8, s.name, name)) return i;
    return null;
}

fn transmit(ip: *Interp, s: *Sprite, span: Span) Error!void {
    if (s.pixels == .null_) return;
    const m = Value.newMap();
    if (s.options) |opts| for (opts.m.keys(), opts.m.values()) |k, v| m.put(k, v);
    m.put("id", int(s.id));
    m.put("show", .{ .bool_ = false });
    m.put("check", .{ .bool_ = false });
    _ = try graphics.image(ip, &.{ s.pixels, .{ .map = m } }, span);
    s.sent = true;
}

/// ui.sprite(canvas, name, {glyph, columns, rows, pixels, width, height, format, fg, bg, ...}):
/// a picture of `columns` by `rows` cells, drawn from `pixels` (RGBA, or what
/// `format` says) at the graphics level, and as the characters of `glyph`
/// everywhere else.
pub fn sprite(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const c = try canvasOf(ip, "ui.sprite", args[0], span);
    if (args[1] != .str) return ip.raise(span, "ui.sprite: a sprite is named by text", .{});
    const o = try Options.of(ip, "ui.sprite", args[2], &(style_keys ++ [_][]const u8{ "glyph", "columns", "rows", "pixels", "width", "height", "format" }), span);
    const columns = @max(try o.count("columns", 1), 1);
    const rows = @max(try o.count("rows", 1), 1);
    const style = try styleFrom(ip, c, "ui.sprite", o, span);
    var s: Sprite = .{
        .name = mem.dupe(args[1].str),
        .columns = columns,
        .rows = rows,
        .glyph = mem.dupe(try o.text("glyph", " ")),
        .style = style,
    };
    if (o.get("pixels")) |p| {
        if (p != .str) return ip.raise(span, "ui.sprite: pixels are bytes (text)", .{});
        s.pixels = p;
        const opts = Value.newMap();
        opts.put("format", .{ .str = try o.text("format", "rgba") });
        if (o.get("width")) |w| opts.put("width", w);
        if (o.get("height")) |h| opts.put("height", h);
        s.options = opts;
    }
    const at = spriteIndex(c, args[1].str);
    if (at) |i| s.id = c.sprites.items[i].id;
    if (c.level == .graphics and s.pixels != .null_ and s.id == 0) s.id = term.newImageId();
    if (at) |i| c.sprites.items[i] = s else c.sprites.append(mem.gpa, s) catch @panic("out of memory");
    return .null_;
}

/// ui.putSprite(canvas, layer, x, y, name, settings): where x and y may be
/// fractions of a cell. With pictures the sprite sits that far into the cell
/// (when the terminal says how big cells are); otherwise it is drawn in the
/// nearest cell.
pub fn putSprite(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const c = try canvasOf(ip, "ui.putSprite", args[0], span);
    const l = try layerOf(ip, c, "ui.putSprite", args[1], span);
    if (args[4] != .str) return ip.raise(span, "ui.putSprite: a sprite is named by text", .{});
    const idx = spriteIndex(c, args[4].str) orelse return ip.raise(span, "ui.putSprite: no sprite called `{s}`; make it with ui.sprite", .{args[4].str});
    const sp = c.sprites.items[idx];
    const fx: f64 = switch (args[2]) {
        .int => |n| @floatFromInt(n),
        .float => |f| f,
        else => return ip.raise(span, "ui.putSprite: a position is a number", .{}),
    };
    const fy: f64 = switch (args[3]) {
        .int => |n| @floatFromInt(n),
        .float => |f| f,
        else => return ip.raise(span, "ui.putSprite: a position is a number", .{}),
    };
    if (c.level != .graphics or sp.id == 0) {
        const x: i64 = @intFromFloat(@round(std.math.clamp(fx, -1e6, 1e6)));
        var y: i64 = @intFromFloat(@round(std.math.clamp(fy, -1e6, 1e6)));
        var parts = std.mem.splitScalar(u8, sp.glyph, '\n');
        var r: usize = 0;
        while (r < sp.rows) : (r += 1) {
            const line = parts.next() orelse "";
            _ = putText(l, x, y, line, sp.style);
            y += 1;
        }
        return .null_;
    }
    const gx = @floor(std.math.clamp(fx, -1e6, 1e6));
    const gy = @floor(std.math.clamp(fy, -1e6, 1e6));
    const size = term.size();
    var ox: u8 = 0;
    var oy: u8 = 0;
    if (size.width > 0 and size.height > 0 and size.columns > 0 and size.rows > 0) {
        const cw: f64 = @as(f64, @floatFromInt(size.width)) / @as(f64, @floatFromInt(size.columns));
        const ch: f64 = @as(f64, @floatFromInt(size.height)) / @as(f64, @floatFromInt(size.rows));
        ox = @intFromFloat(std.math.clamp((fx - gx) * cw, 0, @max(cw - 1, 0)));
        oy = @intFromFloat(std.math.clamp((fy - gy) * ch, 0, @max(ch - 1, 0)));
    }
    const x: i64 = @intFromFloat(gx);
    const y: i64 = @intFromFloat(gy);
    var r: usize = 0;
    while (r < sp.rows) : (r += 1) {
        var k: usize = 0;
        while (k < sp.columns) : (k += 1) {
            setCell(l, x + @as(i64, @intCast(k)), y + @as(i64, @intCast(r)), .{ .cp = ' ', .style = sp.style });
        }
    }
    setCell(l, x, y, .{ .cp = ' ', .style = sp.style, .sprite = @intCast(idx + 1), .ox = ox, .oy = oy });
    return .null_;
}

// ================================================================== compose

fn compose(c: *Canvas) void {
    @memset(c.want, .{ .cp = ' ' });
    // Lowest z first; the order of making breaks ties.
    var order: std.ArrayList(*Layer) = .empty;
    for (c.layers.items) |l| order.append(mem.gpa, l) catch @panic("out of memory");
    std.mem.sort(*Layer, order.items, {}, struct {
        fn less(_: void, a: *Layer, b: *Layer) bool {
            return if (a.z != b.z) a.z < b.z else a.seq < b.seq;
        }
    }.less);
    for (order.items) |l| {
        for (0..l.h) |ly| {
            const y = l.y + @as(i32, @intCast(ly));
            if (y < 0 or y >= c.h) continue;
            for (0..l.w) |lx| {
                const x = l.x + @as(i32, @intCast(lx));
                if (x < 0 or x >= c.w) continue;
                const cell = l.cells[ly * l.w + lx];
                if (cell.cp == 0) continue;
                c.want[@as(usize, @intCast(y)) * c.w + @as(usize, @intCast(x))] = cell;
            }
        }
    }
    // A picture whose cells another layer has drawn over is not shown.
    for (c.want, 0..) |*cell, i| {
        if (cell.sprite == 0) continue;
        const sp = c.sprites.items[cell.sprite - 1];
        const x0 = i % c.w;
        const y0 = i / c.w;
        var whole = x0 + sp.columns <= c.w and y0 + sp.rows <= c.h;
        if (whole) {
            for (0..sp.rows) |r| {
                for (0..sp.columns) |k| {
                    if (r == 0 and k == 0) continue;
                    const o = c.want[(y0 + r) * c.w + x0 + k];
                    if (o.cp != ' ' or o.style != sp.style or o.sprite != 0) whole = false;
                }
            }
        }
        if (!whole) {
            cell.sprite = 0;
            cell.ox = 0;
            cell.oy = 0;
        }
    }
    // With pictures the cells a picture covers need no text of their own:
    // mark them, so a picture that moves costs one placement and no blanks.
    if (c.level == .graphics) {
        for (0..c.want.len) |i| {
            const head = c.want[i];
            if (head.sprite == 0 or head.sprite == covered) continue;
            const sp = c.sprites.items[head.sprite - 1];
            const x0 = i % c.w;
            const y0 = i / c.w;
            for (0..sp.rows) |r| {
                for (0..sp.columns) |k| {
                    if (r == 0 and k == 0) continue;
                    c.want[(y0 + r) * c.w + x0 + k] = .{ .cp = ' ', .sprite = covered };
                }
            }
        }
    }
    // A half of a wide character that lost the other half becomes a blank.
    for (0..c.h) |y| {
        const row = c.want[y * c.w ..][0..c.w];
        for (row, 0..) |*cell, x| {
            if (cell.cp == cont and (x == 0 or width.ofCodepoint(row[x - 1].cp) != 2)) cell.* = .{ .cp = ' ', .style = cell.style };
            if (cell.cp != cont and cell.cp != 0 and width.ofCodepoint(cell.cp) == 2 and (x + 1 >= c.w or row[x + 1].cp != cont)) cell.* = .{ .cp = ' ', .style = cell.style };
        }
    }
}

// ==================================================================== flush

fn put_(o: *Out, text: []const u8) void {
    o.appendSlice(mem.gpa, text) catch @panic("out of memory");
}

fn placement(c: *Canvas, cell_index: usize, cell: Cell, out: *Out) void {
    const sp = c.sprites.items[cell.sprite - 1];
    var w: std.Io.Writer.Allocating = .init(mem.gpa);
    kitty.graphics.writePlaceImage(&w.writer, .{ .id = sp.id }, .{
        .columns = @as(u32, @intCast(sp.columns)),
        .rows = @as(u32, @intCast(sp.rows)),
        .placement_id = @as(u32, @intCast(cell_index + 1)),
        .keep_cursor = true,
        .z = -1,
        .cell_x = cell.ox,
        .cell_y = cell.oy,
        .quiet = true,
    }, term.passthrough()) catch @panic("out of memory");
    put_(out, w.written());
}

fn unplace(c: *Canvas, cell_index: usize, cell: Cell, out: *Out) void {
    const sp = c.sprites.items[cell.sprite - 1];
    var w: std.Io.Writer.Allocating = .init(mem.gpa);
    kitty.graphics.writeDelete(&w.writer, .{ .image = .{ .id = sp.id, .placement = @as(u32, @intCast(cell_index + 1)) } }, false, true, term.passthrough()) catch @panic("out of memory");
    put_(out, w.written());
}

fn drawable(c: *Canvas) bool {
    return c.level != .text and sys.isatty(1) and terminfo.drawable();
}

/// ui.flush(canvas): write what changed since the last flush, in one write.
/// Returns the number of bytes written.
pub fn flush(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const c = try canvasOf(ip, "ui.flush", args[0], span);
    if (c.level == .graphics and drawable(c)) {
        for (c.sprites.items) |*sp| {
            if (sp.id != 0 and !sp.sent) try transmit(ip, sp, span);
        }
    }
    encode(c);
    if (c.level != .text and drawable(c) and c.out.items.len > 0) sys.write(1, c.out.items);
    return int(c.last_bytes);
}

/// Compose the layers and encode what changed since the last time into
/// `c.out`, without writing it.
fn encode(c: *Canvas) void {
    compose(c);
    c.flushes += 1;
    // Without a screen there is nothing to write.
    if (c.level == .text) {
        @memcpy(c.shown, c.want);
        c.last_bytes = 0;
        c.last_cells = 0;
        return;
    }
    c.out.clearRetainingCapacity();
    const out = &c.out;
    var changed: usize = 0;
    var cx: usize = std.math.maxInt(usize);
    var cy: usize = std.math.maxInt(usize);
    // Every flush starts and ends with the terminal in the default style.
    var current: u16 = 0;
    for (0..c.h) |y| {
        for (0..c.w) |x| {
            const i = y * c.w + x;
            const want = c.want[i];
            const had = c.shown[i];
            // The second half of a wide character goes with the first.
            if (want.cp == cont) continue;
            const wide = width.ofCodepoint(want.cp) == 2 and x + 1 < c.w;
            if (want.eql(had) and !(wide and !c.want[i + 1].eql(c.shown[i + 1]))) continue;
            changed += 1;
            // A picture that goes, or is replaced by another, is taken off.
            if (had.sprite != 0 and had.sprite != covered and had.sprite != want.sprite) {
                if (c.level == .graphics) unplace(c, i, had, out);
            }
            // Under a picture there is nothing to write unless a blank must
            // clear what was there: text, or a background.
            const pictured = want.sprite != 0;
            const clean = had.sprite != 0 or had.cp == ' ' or had.cp == 0;
            if (!pictured or !clean) {
                moveTo(c, out, &cx, &cy, current, x, y);
                styleTo(c, out, &current, want.style);
                emit(out, want.cp);
                cx += width.ofCodepoint(want.cp);
                if (cx >= c.w) {
                    // After the last column the cursor waits where it is.
                    cx = std.math.maxInt(usize);
                    cy = std.math.maxInt(usize);
                }
            }
            if (want.sprite != 0 and want.sprite != covered and c.level == .graphics) {
                moveTo(c, out, &cx, &cy, current, x, y);
                placement(c, i, want, out);
            }
            c.shown[i] = want;
            if (wide) c.shown[i + 1] = c.want[i + 1];
        }
    }
    if (current != 0) put_(out, sgrFor(c, 0));
    c.last_cells = changed;
    c.last_bytes = out.items.len;
    c.bytes += out.items.len;
}

fn emit(out: *Out, cp: u21) void {
    var buf: [4]u8 = undefined;
    const ch: u21 = if (cp == 0 or cp >= cont) ' ' else cp;
    const n = std.unicode.utf8Encode(ch, &buf) catch {
        put_(out, " ");
        return;
    };
    put_(out, buf[0..n]);
}

/// The cursor to a column and row, in as few bytes as the usual sequence
/// allows: a default parameter (1) is left out.
fn shortMove(x: usize, y: usize) []const u8 {
    const full = terminfo.moveTo(@intCast(x), @intCast(y));
    if (!std.mem.eql(u8, full, mem.print("\x1b[{d};{d}H", .{ y + 1, x + 1 }))) return full;
    if (x == 0 and y == 0) return "\x1b[H";
    if (x == 0) return mem.print("\x1b[{d}H", .{y + 1});
    if (y == 0) return mem.print("\x1b[;{d}H", .{x + 1});
    return full;
}

/// Whether the cells from `from` up to `to` in row `y` can simply be written
/// again (they are on the screen already) instead of moving over them: plain
/// one-column characters in the style the terminal is in.
fn bridgeable(c: *Canvas, y: usize, from: usize, to: usize, current: u16) bool {
    for (from..to) |k| {
        const cell = c.want[y * c.w + k];
        if (cell.cp == cont or width.ofCodepoint(cell.cp) != 1) return false;
        // Under a picture the cell shows nothing of its own: a plain blank in
        // the default style is as good as what is there.
        if (cell.sprite != 0) {
            if (current != 0 or cell.cp != ' ') return false;
        } else if (cell.style != current) return false;
        if (!cell.eql(c.shown[y * c.w + k])) return false;
    }
    return true;
}

/// Put the cursor at (x, y): with nothing when it is there, by writing the
/// cells between again or by moving right when that is shorter, else by an
/// absolute move.
fn moveTo(c: *Canvas, out: *Out, cx: *usize, cy: *usize, current: u16, x: usize, y: usize) void {
    if (cx.* == x and cy.* == y) return;
    const far = shortMove(x, y);
    if (cy.* == y and cx.* < x) {
        const n = x - cx.*;
        const near = terminfo.right(n);
        if (n < @min(near.len, far.len) and bridgeable(c, y, cx.*, x, current)) {
            for (cx.*..x) |k| emit(out, c.want[y * c.w + k].cp);
            cx.* = x;
            return;
        }
        if (near.len < far.len) {
            put_(out, near);
            cx.* = x;
            return;
        }
    }
    put_(out, far);
    cx.* = x;
    cy.* = y;
}

fn addParam(params: *Out, text: []const u8) void {
    if (params.items.len > 0) params.append(mem.gpa, ';') catch @panic("out of memory");
    params.appendSlice(mem.gpa, text) catch @panic("out of memory");
}

fn addColor(params: *Out, n: i16, background: bool) void {
    if (n < 0) return addParam(params, if (background) "49" else "39");
    const base: i16 = if (background) 40 else 30;
    if (n < 8) {
        addParam(params, mem.print("{d}", .{base + n}));
    } else if (n < 16) {
        addParam(params, mem.print("{d}", .{base + 60 + n - 8}));
    } else {
        addParam(params, mem.print("{d};5;{d}", .{ base + 8, n }));
    }
}

/// What takes a terminal in style `from` to style `to`: only what differs,
/// or a reset and everything of `to`, whichever is shorter. Empty when the
/// terminal (its colors) shows no difference.
fn buildStep(c: *Canvas, from: u16, to: u16) []const u8 {
    const a = c.styles.items[from];
    const b = c.styles.items[to];
    const whole = sgrFor(c, to);
    var delta: Out = .empty;
    var have = a.attrs;
    const gone = a.attrs & ~b.attrs;
    if (gone & (bold_bit | dim_bit) != 0) {
        addParam(&delta, "22");
        have &= ~(bold_bit | dim_bit);
    }
    if (gone & underline_bit != 0) {
        addParam(&delta, "24");
        have &= ~underline_bit;
    }
    if (gone & reverse_bit != 0) {
        addParam(&delta, "27");
        have &= ~reverse_bit;
    }
    const added = b.attrs & ~have;
    if (added & bold_bit != 0) addParam(&delta, "1");
    if (added & dim_bit != 0) addParam(&delta, "2");
    if (added & underline_bit != 0) addParam(&delta, "4");
    if (added & reverse_bit != 0) addParam(&delta, "7");
    if (a.fg != b.fg) addColor(&delta, b.fg, false);
    if (a.bg != b.bg) addColor(&delta, b.bg, true);
    if (delta.items.len == 0) return "";
    const adapted = terminfo.adapt(delta.items);
    if (adapted.len == 0) return "";
    const text = mem.print("\x1b[{s}m", .{adapted});
    return if (text.len <= whole.len) text else whole;
}

fn styleTo(c: *Canvas, out: *Out, current: *u16, id: u16) void {
    if (current.* == id) return;
    const key = @as(u32, current.*) << 16 | id;
    const step = c.steps.get(key) orelse blk: {
        const made = buildStep(c, current.*, id);
        c.steps.put(mem.gpa, key, made) catch @panic("out of memory");
        break :blk made;
    };
    put_(out, step);
    current.* = id;
}

/// ui.redraw(canvas): clear the screen and write every cell again; use it
/// after something else drew on the screen. Pictures are sent again too.
pub fn redraw(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const c = try canvasOf(ip, "ui.redraw", args[0], span);
    if (drawable(c)) {
        sys.write(1, terminfo.clear());
        if (c.level == .graphics) {
            for (c.sprites.items) |*s| {
                if (s.id != 0) try transmit(ip, s, span);
            }
        }
        // The screen is blank now: a blank cell needs no writing.
        forget(c);
        @memset(c.shown, .{ .cp = ' ' });
        return .null_;
    }
    forget(c);
    return .null_;
}

/// ui.lines(canvas): the grid as lines of plain text, without the blanks at
/// the end. This is how a program shows its picture at the text level.
pub fn lines(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const c = try canvasOf(ip, "ui.lines", args[0], span);
    compose(c);
    const a = Value.newArray();
    for (0..c.h) |y| {
        var line: Out = .empty;
        for (0..c.w) |x| {
            const cell = c.want[y * c.w + x];
            if (cell.cp == cont) continue;
            emit(&line, cell.cp);
        }
        a.items.append(mem.gpa, .{ .str = std.mem.trimEnd(u8, line.items, " ") }) catch @panic("out of memory");
    }
    return .{ .array = a };
}

/// ui.stats(canvas): {flushes, bytes, lastBytes, lastCells}
pub fn stats(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const c = try canvasOf(ip, "ui.stats", args[0], span);
    const m = Value.newMap();
    m.put("flushes", int(c.flushes));
    m.put("bytes", int(c.bytes));
    m.put("lastBytes", int(c.last_bytes));
    m.put("lastCells", int(c.last_cells));
    return .{ .map = m };
}

// ================================================================== tests

const testing = std.testing;

/// What a style looks like on a terminal that reads `params` (the part
/// between `ESC [` and `m`) with the pen it had.
fn applySgr(pen: *Style, params: []const u8) !void {
    var nums: [16]u32 = undefined;
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, params, ';');
    while (it.next()) |text| {
        if (n == nums.len) return error.Unexpected;
        nums[n] = if (text.len == 0) 0 else try std.fmt.parseInt(u32, text, 10);
        n += 1;
    }
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const v = nums[i];
        switch (v) {
            0 => pen.* = .{},
            1 => pen.attrs |= bold_bit,
            2 => pen.attrs |= dim_bit,
            4 => pen.attrs |= underline_bit,
            7 => pen.attrs |= reverse_bit,
            22 => pen.attrs &= ~(bold_bit | dim_bit),
            24 => pen.attrs &= ~underline_bit,
            27 => pen.attrs &= ~reverse_bit,
            30...37 => pen.fg = @intCast(v - 30),
            90...97 => pen.fg = @intCast(v - 90 + 8),
            39 => pen.fg = -1,
            40...47 => pen.bg = @intCast(v - 40),
            100...107 => pen.bg = @intCast(v - 100 + 8),
            49 => pen.bg = -1,
            38, 48 => {
                if (i + 2 >= n or nums[i + 1] != 5) return error.Unexpected;
                const color: i16 = @intCast(nums[i + 2]);
                if (v == 38) pen.fg = color else pen.bg = color;
                i += 2;
            },
            else => return error.Unexpected,
        }
    }
}

/// A terminal that understands what the canvas writes at the screen level:
/// text, cursor addressing (`H`), cursor forward (`C`) and the colors and
/// attributes (`m`). Anything else, or a character written past the last
/// column (the cursor waits there), is an error.
const Sim = struct {
    w: usize,
    h: usize,
    cps: []u21,
    pens: []Style,
    x: usize = 0,
    y: usize = 0,
    pen: Style = .{},

    fn init(w: usize, h: usize) Sim {
        const s: Sim = .{
            .w = w,
            .h = h,
            .cps = testing.allocator.alloc(u21, w * h) catch @panic("out of memory"),
            .pens = testing.allocator.alloc(Style, w * h) catch @panic("out of memory"),
        };
        @memset(s.cps, ' ');
        @memset(s.pens, .{});
        return s;
    }

    fn deinit(s: *Sim) void {
        testing.allocator.free(s.cps);
        testing.allocator.free(s.pens);
    }

    /// The screen cleared: blank, in the default style.
    fn clear(s: *Sim) void {
        @memset(s.cps, ' ');
        @memset(s.pens, .{});
        s.x = 0;
        s.y = 0;
        s.pen = .{};
    }

    fn feed(s: *Sim, bytes: []const u8) !void {
        var i: usize = 0;
        while (i < bytes.len) {
            if (bytes[i] == 0x1b) {
                if (i + 1 >= bytes.len or bytes[i + 1] != '[') return error.Unexpected;
                var j = i + 2;
                while (j < bytes.len and (std.ascii.isDigit(bytes[j]) or bytes[j] == ';')) j += 1;
                if (j >= bytes.len) return error.Unexpected;
                const params = bytes[i + 2 .. j];
                switch (bytes[j]) {
                    'H' => {
                        var it = std.mem.splitScalar(u8, params, ';');
                        const row = it.next() orelse "";
                        const col = it.next() orelse "";
                        const r: usize = if (row.len == 0) 1 else try std.fmt.parseInt(usize, row, 10);
                        const k: usize = if (col.len == 0) 1 else try std.fmt.parseInt(usize, col, 10);
                        s.y = @min(@max(r, 1) - 1, s.h - 1);
                        s.x = @min(@max(k, 1) - 1, s.w - 1);
                    },
                    'C' => {
                        if (s.x >= s.w) return error.Unexpected;
                        const n: usize = if (params.len == 0) 1 else try std.fmt.parseInt(usize, params, 10);
                        s.x = @min(s.x + @max(n, 1), s.w - 1);
                    },
                    'm' => try applySgr(&s.pen, params),
                    else => return error.Unexpected,
                }
                i = j + 1;
                continue;
            }
            const len = try std.unicode.utf8ByteSequenceLength(bytes[i]);
            const cp = try std.unicode.utf8Decode(bytes[i .. i + len]);
            i += len;
            const wd: usize = width.ofCodepoint(cp);
            if (wd == 0) return error.Unexpected;
            if (s.x + wd > s.w) return error.Wrapped;
            const at = s.y * s.w + s.x;
            s.cps[at] = cp;
            s.pens[at] = s.pen;
            if (wd == 2) {
                s.cps[at + 1] = cont;
                s.pens[at + 1] = s.pen;
            }
            s.x += wd;
        }
    }
};

fn testCanvas(w: usize, h: usize) *Canvas {
    const c = mem.gpa.create(Canvas) catch @panic("out of memory");
    c.* = .{ .id = 0, .handle = Value.newMap(), .level = .screen, .colors = true, .w = w, .h = h };
    _ = styleId(c, .{});
    allocate(c);
    return c;
}

fn testLayer(c: *Canvas, x: i32, y: i32, w: usize, h: usize, z: i32) *Layer {
    const l = mem.gpa.create(Layer) catch @panic("out of memory");
    l.* = .{ .name = "t", .x = x, .y = y, .w = w, .h = h, .z = z, .seq = c.next_seq, .cells = mem.gpa.alloc(Cell, w * h) catch @panic("out of memory") };
    @memset(l.cells, .{});
    c.next_seq += 1;
    c.layers.append(mem.gpa, l) catch @panic("out of memory");
    return l;
}

/// The pen a terminal has after the whole sequence that sets style `id`.
fn penOf(c: *Canvas, id: u16) !Style {
    const text = sgrFor(c, id);
    var pen: Style = .{};
    try applySgr(&pen, text[2 .. text.len - 1]);
    return pen;
}

fn checkScreen(c: *Canvas, s: *const Sim) !void {
    for (0..c.h) |y| {
        for (0..c.w) |x| {
            const i = y * c.w + x;
            const want = c.want[i];
            const cp: u21 = if (want.cp == 0) ' ' else want.cp;
            try testing.expectEqual(cp, s.cps[i]);
            try testing.expectEqual(try penOf(c, want.style), s.pens[i]);
        }
    }
}

test "what the canvas writes shows the cells on a terminal, whatever the sequence of changes" {
    const texts = [_][]const u8{ "hello", "a", "世界", "─│┌┐", "x世y", " ", "  topic 12", "é", "[]", "wide世", "████", "ab cd" };
    const styles = [_]Style{
        .{},
        .{ .attrs = bold_bit },
        .{ .attrs = dim_bit },
        .{ .attrs = underline_bit },
        .{ .attrs = reverse_bit },
        .{ .fg = 1 },
        .{ .fg = 9 },
        .{ .fg = 196 },
        .{ .bg = 234 },
        .{ .fg = 238, .bg = 234 },
        .{ .attrs = bold_bit | underline_bit, .fg = 46, .bg = 21 },
        .{ .attrs = reverse_bit | dim_bit, .fg = 15 },
        .{ .attrs = bold_bit | dim_bit, .bg = 3 },
        .{ .bg = 200 },
    };
    var prng = std.Random.DefaultPrng.init(0x5eed_cafe);
    const rnd = prng.random();
    for (0..60) |round| {
        const w = 1 + rnd.uintLessThan(usize, 45);
        const h = 1 + rnd.uintLessThan(usize, 10);
        const c = testCanvas(w, h);
        var sim = Sim.init(w, h);
        defer sim.deinit();
        const base = testLayer(c, 0, 0, w, h, 0);
        const over = testLayer(c, rnd.intRangeAtMost(i32, -3, 5), rnd.intRangeAtMost(i32, -2, 3), 1 + rnd.uintLessThan(usize, w), 1 + rnd.uintLessThan(usize, h), 1);
        var sid: [styles.len]u16 = undefined;
        for (styles, 0..) |st, k| sid[k] = styleId(c, st);
        for (0..25) |step| {
            for (0..1 + rnd.uintLessThan(usize, 6)) |_| {
                const l = if (rnd.boolean()) base else over;
                switch (rnd.uintLessThan(usize, 6)) {
                    0, 1, 2 => _ = putText(l, rnd.intRangeAtMost(i64, -2, @intCast(w + 1)), rnd.intRangeAtMost(i64, -1, @intCast(h)), texts[rnd.uintLessThan(usize, texts.len)], sid[rnd.uintLessThan(usize, sid.len)]),
                    3 => {
                        const st = sid[rnd.uintLessThan(usize, sid.len)];
                        const x0 = rnd.intRangeAtMost(i64, 0, @intCast(w));
                        const y0 = rnd.intRangeAtMost(i64, 0, @intCast(h));
                        for (0..1 + rnd.uintLessThan(usize, 12)) |dx| {
                            for (0..1 + rnd.uintLessThan(usize, 3)) |dy| setCell(l, x0 + @as(i64, @intCast(dx)), y0 + @as(i64, @intCast(dy)), .{ .cp = ' ', .style = st });
                        }
                    },
                    4 => @memset(l.cells, .{}),
                    else => setCell(l, rnd.intRangeAtMost(i64, 0, @intCast(w)), rnd.intRangeAtMost(i64, 0, @intCast(h)), .{ .cp = 'x', .style = sid[rnd.uintLessThan(usize, sid.len)] }),
                }
            }
            if (step % 7 == 6) {
                // ui.redraw: the screen is cleared, and the canvas knows it.
                sim.clear();
                forget(c);
                @memset(c.shown, .{ .cp = ' ' });
            }
            encode(c);
            sim.feed(c.out.items) catch |err| {
                std.debug.print("round {d} step {d}: {s} in {any}\n", .{ round, step, @errorName(err), c.out.items });
                return err;
            };
            checkScreen(c, &sim) catch |err| {
                std.debug.print("round {d} step {d} ({d}x{d}): the screen differs from the canvas; bytes {any}\n", .{ round, step, w, h, c.out.items });
                return err;
            };
            // Nothing changed: nothing is written.
            encode(c);
            try testing.expectEqual(@as(usize, 0), c.out.items.len);
        }
    }
}

test "a full redraw writes no blank cells and a style change writes only what differs" {
    const c = testCanvas(20, 3);
    var sim = Sim.init(20, 3);
    defer sim.deinit();
    const l = testLayer(c, 0, 0, 20, 3, 0);
    const bold = styleId(c, .{ .attrs = bold_bit });
    const boldred = styleId(c, .{ .attrs = bold_bit, .fg = 1 });
    _ = putText(l, 2, 1, "ab", bold);
    _ = putText(l, 4, 1, "cd", boldred);
    forget(c);
    @memset(c.shown, .{ .cp = ' ' });
    encode(c);
    try sim.feed(c.out.items);
    try checkScreen(c, &sim);
    // A move (7 bytes at most), the bold, "ab", the red alone, "cd", the reset.
    try testing.expect(c.out.items.len <= "\x1b[2;3H\x1b[1mab\x1b[31mcd\x1b[0m".len);
}
