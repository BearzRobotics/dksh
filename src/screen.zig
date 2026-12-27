// SPDX-License-Identifier: GPL-2.0-or-later
//! The `term` and `ui` groups. Widgets draw with plain text, so they work on
//! any terminal; every string they draw is made unable to control it.

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const editor = @import("editor.zig");
const sys = @import("sys.zig");
const value = @import("value.zig");
const term = @import("term.zig");
const signals = @import("signals.zig");
const terminfo = @import("terminfo.zig");
const width = @import("width.zig");
const regex = @import("regex.zig");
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

pub fn envText(ip: *Interp, name: []const u8) []const u8 {
    const v = ip.env_map.get(name) orelse return "";
    return if (v == .str) v.str else "";
}

// ================================================================ options

/// The map of settings a function was given. A key it does not know is an
/// error, so a misspelt one does not pass unnoticed.
pub const Options = struct {
    ip: *Interp,
    span: Span,
    name: []const u8,
    map: ?*value.Map,

    pub fn of(ip: *Interp, name: []const u8, v: ?Value, known: []const []const u8, span: Span) Error!Options {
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

    pub fn get(o: Options, key: []const u8) ?Value {
        const m = o.map orelse return null;
        const v = m.get(key) orelse return null;
        return if (v == .null_) null else v;
    }

    pub fn number(o: Options, key: []const u8, default: i64) Error!i64 {
        const v = o.get(key) orelse return default;
        if (v != .int) return o.ip.raise(o.span, "{s}: `{s}` must be an int, got {s}", .{ o.name, key, v.typeName() });
        return v.int;
    }

    /// A count of cells or pixels: not negative, and not absurd.
    pub fn count(o: Options, key: []const u8, default: usize) Error!usize {
        const n = try o.number(key, @intCast(default));
        return @intCast(std.math.clamp(n, 0, 100_000));
    }

    pub fn maybe(o: Options, key: []const u8) Error!?u32 {
        if (o.get(key) == null) return null;
        const n = try o.number(key, 0);
        if (n < 0 or n > std.math.maxInt(u32)) return o.ip.raise(o.span, "{s}: `{s}` is out of range", .{ o.name, key });
        return @intCast(n);
    }

    pub fn flag(o: Options, key: []const u8, default: bool) Error!bool {
        const v = o.get(key) orelse return default;
        if (v != .bool_) return o.ip.raise(o.span, "{s}: `{s}` must be a bool, got {s}", .{ o.name, key, v.typeName() });
        return v.bool_;
    }

    pub fn text(o: Options, key: []const u8, default: []const u8) Error![]const u8 {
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
/// A non-empty NO_COLOR sends no sequence at all: colors, bold, dim, underline and reverse are all dropped.
fn sgr(o: Options) Error![]const u8 {
    var codes: Out = .empty;
    if (try o.flag("bold", false)) put(&codes, ";1");
    if (try o.flag("dim", false)) put(&codes, ";2");
    if (try o.flag("underline", false)) put(&codes, ";4");
    if (try o.flag("reverse", false)) put(&codes, ";7");
    var color: Out = .empty;
    try colorCode(o, "fg", 30, &color);
    try colorCode(o, "bg", 40, &color);
    if (envText(o.ip, "NO_COLOR").len > 0) return "";
    put(&codes, color.items);
    if (codes.items.len == 0 or !sys.isatty(1)) return "";
    if (std.mem.eql(u8, envText(o.ip, "TERM"), "dumb")) return "";
    const params = terminfo.adapt(codes.items[1..]);
    if (params.len == 0) return "";
    return mem.print("\x1b[{s}m", .{params});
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

/// term.writeRaw(bytes): the bytes to standard output exactly as given, nothing removed or added. Like `print`
/// and the other `term` calls it is one `write` on descriptor 1 with no buffer of dksh's, so what it wrote is
/// with the terminal when it returns and comes in the order of the calls.
pub fn writeRaw(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .str) return ip.raise(span, "term.writeRaw needs a string of bytes, got {s}", .{args[0].typeName()});
    const bytes = args[0].str;
    if (bytes.len > 0) sys.partial_line = bytes[bytes.len - 1] != '\n';
    sys.writeAll(1, bytes) catch return ip.raise(span, "term.writeRaw: cannot write to standard output: {s}", .{sys.errnoText()});
    return .null_;
}

pub fn style(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const o = try Options.of(ip, "term.style", args[1], &style_keys, span);
    return str(try styled(o, term.cleanStyled(value.toDisplayString(args[0]), true, .keep)));
}

fn escapeOut(text: []const u8) void {
    if (sys.isatty(1) and terminfo.drawable()) sys.write(1, text);
}

pub fn moveTo(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .int or args[1] != .int) return ip.raise(span, "term.moveTo needs a column and a row", .{});
    const x = std.math.clamp(args[0].int, 0, 99_999);
    const y = std.math.clamp(args[1].int, 0, 99_999);
    escapeOut(terminfo.moveTo(@intCast(x), @intCast(y)));
    return .null_;
}

pub fn clear(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = ip;
    _ = args;
    _ = span;
    escapeOut(terminfo.clear());
    return .null_;
}

pub fn cursor(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .bool_) return ip.raise(span, "term.cursor needs true or false", .{});
    // Outside a screen nothing would show it again.
    if (args[0].bool_) escapeOut(terminfo.showCursor()) else if (term.inScreen()) escapeOut(terminfo.hideCursor());
    return .null_;
}

/// Run `body` with a session open, closing it however the body ends.
fn within(ip: *Interp, screen: bool, name: []const u8, span: Span) Error!void {
    if (term.begin(screen, ip.interactive)) return;
    if (term.hasScreen() and !terminfo.drawable()) return ip.raise(span, "{s}: this terminal cannot draw a screen (term.level() is \"text\")", .{name});
    return ip.raise(span, "{s} needs a terminal", .{name});
}

fn finish(ip: *Interp, screen: bool) Error!void {
    term.end(screen);
    // A Ctrl-C that no statement saw still stops the script.
    if (term.takeInterrupt()) return ip.interrupted();
}

pub fn screenOf(ip: *Interp, args: []const Value, span: Span) Error!Value {
    try within(ip, true, "term.screen", span);
    const result = ip.callValue(args[0], &.{}, span) catch |e| {
        term.end(true);
        return e;
    };
    try finish(ip, true);
    return result;
}

/// `term.mouse(mode)`: ask the terminal to report the mouse, inside a screen.
/// true or "drag": presses, releases and drags; "motion": every movement too;
/// false: stop. The reports come from `term.readKey` as maps.
pub fn mouse(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const mode: u8 = switch (args[0]) {
        .bool_ => |b| if (b) 1 else 0,
        .str => |name| if (std.mem.eql(u8, name, "drag")) 1 else if (std.mem.eql(u8, name, "motion")) 2 else return ip.raise(span, "term.mouse: the mode is true, false, \"drag\" or \"motion\", not \"{s}\"", .{name}),
        else => return ip.raise(span, "term.mouse needs true, false, \"drag\" or \"motion\", got {s}", .{args[0].typeName()}),
    };
    return switch (term.setMouse(mode)) {
        .no_screen => ip.raise(span, "term.mouse needs a screen: call it inside term.screen or ui.run", .{}),
        .refused => .{ .bool_ = false },
        .asked => .{ .bool_ = true },
    };
}

fn mouseEvent(m: term.Mouse) Value {
    const e = Value.newMap();
    e.put("type", str("mouse"));
    e.put("action", str(switch (m.action) {
        .press => "press",
        .release => "release",
        .drag => "drag",
        .move => "move",
        .wheel_up => "wheel-up",
        .wheel_down => "wheel-down",
        .wheel_left => "wheel-left",
        .wheel_right => "wheel-right",
    }));
    e.put("button", str(@tagName(m.button)));
    e.put("x", .{ .int = m.x });
    e.put("y", .{ .int = m.y });
    const mods = Value.newArray();
    if (m.shift) mods.items.append(mem.gpa, str("shift")) catch @panic("out of memory");
    if (m.alt) mods.items.append(mem.gpa, str("alt")) catch @panic("out of memory");
    if (m.ctrl) mods.items.append(mem.gpa, str("ctrl")) catch @panic("out of memory");
    e.put("mods", .{ .array = mods });
    return .{ .map = e };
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
    const o = try Options.of(ip, "term.readKey", if (args.len > 1) args[1] else null, &.{"ctrlC"}, span);
    const ctrl_c_is_a_key = try o.flag("ctrlC", false);
    // Without a terminal there are no keys to name.
    if (!term.begin(false, ip.interactive)) return .null_;
    defer term.end(false);
    term.ctrl_c_is_key = ctrl_c_is_a_key;
    const deadline = term.milliseconds() + @max(timeout, 0);
    var left = timeout;
    while (true) {
        switch (term.readKey(left, !ip.in_trap)) {
            .key => |k| return str(k),
            .mouse => |m| return mouseEvent(m),
            .timeout => return .null_,
            .eof => return str("eof"),
            .interrupt => {
                _ = term.takeInterrupt();
                if (ctrl_c_is_a_key) {
                    signals.clearInterrupt();
                    return str("ctrl-c");
                }
                return ip.interrupted();
            },
            // Run the script's trap, then carry on waiting.
            .signal => {
                // A Ctrl-C that came between the two looks in `term.readKey` is still a Ctrl-C.
                if (ctrl_c_is_a_key and takeKeyInterrupt(ip)) return str("ctrl-c");
                try ip.runTraps();
                if (timeout >= 0) left = @max(deadline - term.milliseconds(), 0);
            },
        }
    }
}

/// A Ctrl-C taken as a key: true once, when one arrived and the script has no trap for it (which would run instead).
fn takeKeyInterrupt(ip: *Interp) bool {
    if (!signals.interruptPending() or ip.traps.contains(@backingInt(@import("os.zig").linux.SIG.INT))) return false;
    signals.clearInterrupt();
    _ = term.takeInterrupt();
    return true;
}

/// term.readBytes(seconds = null, settings = {}): the bytes of the keys typed, undecoded.
pub fn readBytes(ip: *Interp, args: []const Value, span: Span) Error!Value {
    var timeout: i64 = -1;
    if (args.len > 0 and args[0] != .null_) {
        const secs: f64 = switch (args[0]) {
            .int => |i| @floatFromInt(i),
            .float => |f| f,
            else => return ip.raise(span, "term.readBytes needs a number of seconds, got {s}", .{args[0].typeName()}),
        };
        if (!(secs >= 0)) return ip.raise(span, "term.readBytes needs a time of 0 or more", .{});
        timeout = @intFromFloat(@min(secs * 1000, 1e12));
    }
    const o = try Options.of(ip, "term.readBytes", if (args.len > 1) args[1] else null, &.{"ctrlC"}, span);
    const ctrl_c_is_a_byte = try o.flag("ctrlC", false);
    // Without a terminal there is no typing to give.
    if (!term.begin(false, ip.interactive)) return .null_;
    defer term.end(false);
    term.ctrl_c_is_key = ctrl_c_is_a_byte;
    const deadline = term.milliseconds() + @max(timeout, 0);
    var left = timeout;
    while (true) {
        switch (term.readBytes(left, !ip.in_trap)) {
            .bytes => |b| return Value.newStr(b),
            .timeout => return .null_,
            .eof => return .null_,
            .interrupt => {
                _ = term.takeInterrupt();
                if (ctrl_c_is_a_byte) {
                    signals.clearInterrupt();
                    return Value.newStr("\x03");
                }
                return ip.interrupted();
            },
            .signal => {
                if (ctrl_c_is_a_byte and takeKeyInterrupt(ip)) return Value.newStr("\x03");
                try ip.runTraps();
                if (timeout >= 0) left = @max(deadline - term.milliseconds(), 0);
            },
        }
    }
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
    put(o, terminfo.moveTo(@intCast(@min(x, 100_000)), @intCast(@min(y, 100_000))));
}

fn emit(o: *Out) void {
    if (sys.isatty(1) and terminfo.drawable()) sys.write(1, o.items);
}

/// No cursor to place: the level is "text". Unlike asking for the level, this
/// never asks the terminal whether it shows pictures.
pub fn textLevel() bool {
    return !term.hasScreen() or !terminfo.drawable();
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
    put(o, "┘");
    if (on.len > 0) put(o, "\x1b[0m");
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

/// One line of laid-out text: a range of the plain text, and the line of the
/// text it came from.
const Piece = struct {
    start: usize,
    end: usize,
    line: usize,
    /// Cells of blank space before the text: a line that wrapped goes on under
    /// the text of an indented line or of a list item.
    indent: usize = 0,
};

/// How far a wrapped line of text goes on from the left: the indentation of a
/// line that starts with spaces, and for a list item (`  -L   text`, `  - text`)
/// the column its text starts at, so the text stays under itself.
pub fn hangOf(line: []const u8) usize {
    var lead: usize = 0;
    while (lead < line.len and line[lead] == ' ') lead += 1;
    if (lead == 0 or lead >= line.len) return 0;
    var word_end = lead;
    while (word_end < line.len and line[word_end] != ' ') word_end += 1;
    var text = word_end;
    while (text < line.len and line[text] == ' ') text += 1;
    if (text >= line.len) return lead;
    const gap = text - word_end;
    if (gap >= 2) return width.of(line[0..text]);
    if (gap == 1 and word_end - lead == 1 and (line[lead] == '-' or line[lead] == '*')) return width.of(line[0..text]);
    return lead;
}

/// `plain` (already clean) as pieces of at most `w` cells, broken at spaces
/// where it can be.
fn layout(plain: []const u8, w: usize, wrap: bool) []const Piece {
    var pieces: std.ArrayList(Piece) = .empty;
    const add = struct {
        fn add(l: *std.ArrayList(Piece), start: usize, end: usize, line: usize, indent: usize) void {
            l.append(mem.gpa, .{ .start = start, .end = end, .line = line, .indent = indent }) catch @panic("out of memory");
        }
    }.add;
    var line_start: usize = 0;
    var line_no: usize = 0;
    while (true) : (line_no += 1) {
        const line_end = std.mem.indexOfScalarPos(u8, plain, line_start, '\n') orelse plain.len;
        var from = line_start;
        // The lines after the first go on under the text, if there is room for it.
        var hang = if (wrap) hangOf(plain[line_start..line_end]) else 0;
        if (hang * 2 > w) hang = 0;
        var indent: usize = 0;
        while (wrap and w > 0 and width.of(plain[from..line_end]) + indent > w) {
            const rest = plain[from..line_end];
            var cut = term.prefix(rest, w - indent);
            if (cut == 0) break; // one character wider than the space
            if (cut < rest.len and rest[cut] != ' ') {
                if (std.mem.lastIndexOfScalar(u8, rest[0..cut], ' ')) |space| {
                    if (std.mem.trim(u8, rest[0..space], " ").len > 0) cut = space;
                }
            }
            add(&pieces, from, from + cut, line_no, indent);
            from += cut;
            while (from < line_end and plain[from] == ' ') from += 1;
            indent = hang;
        }
        add(&pieces, from, line_end, line_no, indent);
        if (line_end >= plain.len) break;
        line_start = line_end + 1;
    }
    // A final newline is not a line of its own.
    if (pieces.items.len > 1 and pieces.items[pieces.items.len - 1].start == pieces.items[pieces.items.len - 1].end) _ = pieces.pop();
    return pieces.items;
}

/// The text as lines of at most `w` cells, broken at spaces where it can be.
fn wrapped(text: []const u8, w: usize, wrap: bool) []const []const u8 {
    const plain = term.clean(text, true);
    const pieces = layout(plain, w, wrap);
    const lines = mem.gpa.alloc([]const u8, pieces.len) catch @panic("out of memory");
    for (pieces, lines) |p, *l| l.* = withIndent(plain[p.start..p.end], p.indent);
    return lines;
}

/// `text` with `indent` spaces before it.
fn withIndent(text: []const u8, indent: usize) []const u8 {
    if (indent == 0) return text;
    const out = mem.gpa.alloc(u8, indent + text.len) catch @panic("out of memory");
    @memset(out[0..indent], ' ');
    @memcpy(out[indent..], text);
    return out;
}

/// `wrapped` as an array, for scripts.
pub fn wrapLines(text: []const u8, w: usize) Value {
    const a = Value.newArray();
    for (wrapped(text, w, true)) |l| a.items.append(mem.gpa, .{ .str = l }) catch @panic("out of memory");
    return .{ .array = a };
}

fn drawText(o: *Out, r: Rect, lines: []const []const u8, scroll: usize, on: []const u8) void {
    for (0..r.h) |row| {
        const line = if (scroll + row < lines.len) lines[scroll + row] else "";
        drawLine(o, r.x, r.y + row, r.w, line, on);
    }
}

/// A change of style in text: from `at` (a byte of the plain text) on, the
/// parameters of an SGR sequence.
const Mark = struct { at: usize, params: []const u8 };

/// Text that carries colors: what shows, and where the styles change. Only
/// sequences that set colors and the like are kept; anything else becomes the
/// replacement character, as in every other widget.
const Styled = struct {
    plain: []const u8,
    marks: []const Mark,
};

fn splitStyled(text: []const u8) Styled {
    var plain: std.ArrayList(u8) = .empty;
    var marks: std.ArrayList(Mark) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        if (term.styleLength(text[i..])) |n| {
            marks.append(mem.gpa, .{ .at = plain.items.len, .params = text[i + 2 .. i + n - 1] }) catch @panic("out of memory");
            i += n;
            continue;
        }
        // Up to the next escape; one that is not a style goes through `clean`.
        const end = if (std.mem.indexOfScalarPos(u8, text, i + 1, 0x1b)) |e| e else text.len;
        plain.appendSlice(mem.gpa, term.clean(text[i..end], true)) catch @panic("out of memory");
        i = end;
    }
    return .{ .plain = plain.items, .marks = marks.items };
}

/// Where the search text is found: byte ranges of the plain text, in order.
const Found = struct { starts: []const usize, ends: []const usize };

/// An ASCII capital: letters outside ASCII do not make a search exact.
fn hasCapital(s: []const u8) bool {
    for (s) |c| if (std.ascii.isUpper(c)) return true;
    return false;
}

const most_matches = 20_000;

/// `pattern` in `line` at or after `from`, ASCII letters in either case.
fn indexOfFold(line: []const u8, from: usize, pattern: []const u8) ?usize {
    if (pattern.len == 0 or line.len < pattern.len) return null;
    var i = from;
    while (i + pattern.len <= line.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(line[i..][0..pattern.len], pattern)) return i;
    }
    return null;
}

/// Every match of `pattern` in `plain`, line by line. The pattern is a regular
/// expression (the linear-time kind of `regex`); one that does not compile is
/// searched for as plain text. Capital letters in it make the search
/// case-sensitive; without any it is not.
fn findAll(plain: []const u8, pattern: []const u8) Found {
    var starts: std.ArrayList(usize) = .empty;
    var ends: std.ArrayList(usize) = .empty;
    if (pattern.len == 0) return .{ .starts = &.{}, .ends = &.{} };
    const exact = hasCapital(pattern);
    const re: ?*regex.Regex = regex.compile(pattern, if (exact) "u" else "iu") catch null;
    var line_start: usize = 0;
    while (line_start <= plain.len and starts.items.len < most_matches) {
        const line_end = std.mem.indexOfScalarPos(u8, plain, line_start, '\n') orelse plain.len;
        const line = plain[line_start..line_end];
        var from: usize = 0;
        if (re) |r| {
            const subj = regex.subject(line);
            while (from <= line.len and starts.items.len < most_matches) {
                const caps = r.search(subj, from) orelse break;
                const m = caps[0] orelse break;
                if (m[1] == m[0]) {
                    from = m[1] + 1;
                    continue;
                }
                starts.append(mem.gpa, line_start + m[0]) catch break;
                ends.append(mem.gpa, line_start + m[1]) catch break;
                from = m[1];
            }
        } else {
            while (from + pattern.len <= line.len and starts.items.len < most_matches) {
                const hit = if (exact) std.mem.indexOfPos(u8, line, from, pattern) else indexOfFold(line, from, pattern);
                const at_ = hit orelse break;
                starts.append(mem.gpa, line_start + at_) catch break;
                ends.append(mem.gpa, line_start + at_ + pattern.len) catch break;
                from = at_ + pattern.len;
            }
        }
        if (line_end >= plain.len) break;
        line_start = line_end + 1;
    }
    return .{ .starts = starts.items, .ends = ends.items };
}

/// The sequence that restores the widget's style, then each style active.
fn restyle(out: *Out, on: []const u8, active: []const []const u8, in_match: bool) void {
    put(out, "\x1b[0m");
    put(out, on);
    for (active) |params| put(out, mem.print("\x1b[{s}m", .{params}));
    if (in_match) put(out, "\x1b[7m");
}

/// One row of styled text, `w` cells wide, from `plain[from..to]`.
fn drawStyledRow(out: *Out, x: usize, y: usize, w: usize, st: Styled, found: Found, piece: ?Piece, on: []const u8) void {
    if (w == 0) return;
    at(out, x, y);
    var used: usize = 0;
    if (piece) |p| {
        const to = p.start + term.prefix(st.plain[p.start..p.end], w -| p.indent);
        // The styles in force where this row starts.
        var active: std.ArrayList([]const u8) = .empty;
        var m: usize = 0;
        while (m < st.marks.len and st.marks[m].at <= p.start) : (m += 1) {
            const params = st.marks[m].params;
            if (params.len == 0 or std.mem.eql(u8, params, "0")) active.clearRetainingCapacity() else active.append(mem.gpa, params) catch break;
        }
        var mi: usize = 0;
        while (mi < found.ends.len and found.ends[mi] <= p.start) mi += 1;
        var in_match = mi < found.starts.len and found.starts[mi] <= p.start;
        restyle(out, on, active.items, in_match);
        // A line that wrapped goes on under its text: the spaces are not text.
        if (p.indent > 0) {
            put(out, "\x1b[0m");
            put(out, on);
            for (0..@min(p.indent, w)) |_| put(out, " ");
            used += @min(p.indent, w);
            restyle(out, on, active.items, in_match);
        }
        var pos = p.start;
        while (pos < to) {
            var next = to;
            if (m < st.marks.len) next = @min(next, st.marks[m].at);
            if (mi < found.starts.len) next = @min(next, if (in_match) found.ends[mi] else found.starts[mi]);
            if (next > pos) {
                put(out, st.plain[pos..next]);
                used += width.of(st.plain[pos..next]);
                pos = next;
            }
            var changed = false;
            while (m < st.marks.len and st.marks[m].at <= pos) : (m += 1) {
                const params = st.marks[m].params;
                if (params.len == 0 or std.mem.eql(u8, params, "0")) active.clearRetainingCapacity() else active.append(mem.gpa, params) catch break;
                changed = true;
            }
            while (mi < found.starts.len) {
                if (in_match and found.ends[mi] <= pos) {
                    in_match = false;
                    mi += 1;
                    changed = true;
                } else if (!in_match and found.starts[mi] <= pos) {
                    in_match = true;
                    changed = true;
                } else break;
            }
            if (changed) restyle(out, on, active.items, in_match);
            if (next == pos and pos >= to) break;
        }
    } else put(out, on);
    put(out, "\x1b[0m");
    if (used < w) for (0..w - used) |_| put(out, " ");
}

/// The byte of `s` whose character covers cell `cells` (counted from 0), or
/// `s.len` when the text is shorter than that.
fn cellsToByte(s: []const u8, cells: usize) usize {
    var i: usize = 0;
    var used: usize = 0;
    while (i < s.len) {
        const n = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        const end = @min(s.len, i + n);
        const cp = std.unicode.utf8Decode(s[i..end]) catch 0xFFFD;
        const w: usize = width.ofCodepoint(cp);
        if (cells < used + w) break;
        used += w;
        i = end;
    }
    return i;
}

/// The byte after the character at `i`.
fn charEnd(s: []const u8, i: usize) usize {
    if (i >= s.len) return s.len;
    return @min(s.len, i + (std.unicode.utf8ByteSequenceLength(s[i]) catch 1));
}

/// A selection made with the mouse on the cells of a text area, as `ui.text`
/// is given it: the two corners are screen cells, in either order.
const Selection = struct { x1: usize, y1: usize, x2: usize, y2: usize };

fn selectionOf(o: Options) Error!?Selection {
    const v = o.get("select") orelse return null;
    if (v != .map) return o.ip.raise(o.span, "ui.text: `select` must be a map {{x1, y1, x2, y2}}", .{});
    var c: [4]usize = undefined;
    const keys = [_][]const u8{ "x1", "y1", "x2", "y2" };
    for (keys, 0..) |k, i| {
        const n = v.map.get(k) orelse return o.ip.raise(o.span, "ui.text: `select` needs x1, y1, x2 and y2", .{});
        if (n != .int) return o.ip.raise(o.span, "ui.text: `select` needs whole numbers", .{});
        c[i] = @intCast(std.math.clamp(n.int, 0, 100_000));
    }
    return .{ .x1 = c[0], .y1 = c[1], .x2 = c[2], .y2 = c[3] };
}

pub fn textView(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const o = try Options.of(ip, "ui.text", args[0], &(rect_keys ++ style_keys ++ .{ "text", "scroll", "wrap", "styled", "find", "line", "select" }), span);
    const r = try rectOf(o, null);
    const text = try o.text("text", "");
    const is_styled = try o.flag("styled", false);
    const find = try o.text("find", "");
    const st: Styled = if (is_styled) splitStyled(text) else .{ .plain = term.clean(text, true), .marks = &.{} };
    const pieces = layout(st.plain, r.w, try o.flag("wrap", true));
    var scroll = try o.count("scroll", 0);
    // A line of the text to show at the top wins: it stays put when the width
    // changes and the lines wrap differently.
    if (o.get("line") != null) {
        const want = try o.count("line", 0);
        scroll = for (pieces, 0..) |p, i| {
            if (p.line >= want) break i;
        } else pieces.len;
    }
    scroll = @min(scroll, pieces.len -| r.h);
    const found = findAll(st.plain, find);
    var out: Out = .empty;
    const on = try sgr(o);
    if (!is_styled and find.len == 0) {
        const lines = mem.gpa.alloc([]const u8, pieces.len) catch @panic("out of memory");
        for (pieces, lines) |p, *l| l.* = withIndent(st.plain[p.start..p.end], p.indent);
        drawText(&out, r, lines, scroll, on);
    } else {
        for (0..r.h) |row| {
            const i = scroll + row;
            drawStyledRow(&out, r.x, r.y + row, r.w, st, found, if (i < pieces.len) pieces[i] else null, on);
        }
    }
    // A selection: shown in reverse video, and its text (as written, with the
    // line breaks of the original, not those of the wrapping) handed back.
    var selected: []const u8 = "";
    if (try selectionOf(o)) |sel| selection: {
        if (r.w == 0 or r.h == 0 or pieces.len == 0) break :selection;
        // The corners in reading order, as cells of the area.
        const Corner = struct { row: usize, col: usize };
        var a = Corner{ .row = sel.y1 -| r.y, .col = @min(sel.x1 -| r.x, r.w - 1) };
        var b = Corner{ .row = sel.y2 -| r.y, .col = @min(sel.x2 -| r.x, r.w - 1) };
        if (sel.y1 < r.y) a.col = 0;
        if (sel.y2 < r.y) b.col = 0;
        if (a.row > b.row or (a.row == b.row and a.col > b.col)) std.mem.swap(Corner, &a, &b);
        const last_row = @min(b.row, r.h - 1);
        const base = scroll;
        var first_byte: ?usize = null;
        var last_byte: usize = 0;
        var row = a.row;
        while (row <= last_row and base + row < pieces.len) : (row += 1) {
            const p = pieces[base + row];
            const piece = st.plain[p.start..p.end];
            const from = if (row == a.row) a.col else 0;
            const to = if (row == b.row) b.col + 1 else r.w;
            // What is highlighted: the cells from `from` to `to` of the shown line.
            const shown = withIndent(piece, p.indent);
            const h0 = cellsToByte(shown, from);
            const h1 = if (to >= r.w) shown.len else @max(h0, charEnd(shown, cellsToByte(shown, to -| 1)));
            if (h1 > h0) {
                at(&out, r.x + from, r.y + row);
                put(&out, terminfo.reverse());
                put(&out, shown[h0..h1]);
                put(&out, "\x1b[0m");
            }
            // What is copied: the same cells, as bytes of the original text.
            const b0 = p.start + cellsToByte(piece, from -| p.indent);
            const b1 = if (to >= r.w) p.end else p.start + @max(cellsToByte(piece, from -| p.indent), charEnd(piece, cellsToByte(piece, (to -| 1) -| p.indent)));
            if (first_byte == null) first_byte = if (from < p.indent and row != a.row) p.start else b0;
            last_byte = @max(b1, first_byte.?);
        }
        if (first_byte) |f| selected = st.plain[f..@min(last_byte, st.plain.len)];
    }
    emit(&out);
    // The lines where a match starts.
    const hits = Value.newArray();
    var pi: usize = 0;
    for (found.starts) |start| {
        while (pi + 1 < pieces.len and pieces[pi].end <= start) pi += 1;
        const seen = hits.items.items;
        if (seen.len == 0 or seen[seen.len - 1].int != @as(i64, @intCast(pi))) hits.items.append(mem.gpa, int(pi)) catch @panic("out of memory");
    }
    const m = Value.newMap();
    m.put("scroll", int(scroll));
    m.put("lines", int(pieces.len));
    m.put("rows", int(r.h));
    m.put("line", int(if (scroll < pieces.len) pieces[scroll].line else 0));
    m.put("hits", .{ .array = hits });
    m.put("matches", int(found.starts.len));
    if (o.get("select") != null) m.put("selection", str(selected));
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
        const mark: []const u8 = if (i == selected and i < items.len) (if (focused) terminfo.reverse() else terminfo.bold()) else on;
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
    if (on.len == 0) on = terminfo.reverse();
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
    // On a terminal but outside a screen it is one line that updates in place.
    const alone = !term.inScreen() and o.get("x") == null and o.get("y") == null;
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
    if (alone) {
        const on = try sgr(o);
        put(&out, "\r");
        put(&out, on);
        put(&out, term.fit(line.items, r.w -| 1));
        put(&out, if (on.len > 0) "\x1b[0m\x1b[K" else "\x1b[K");
        if (part >= 1) put(&out, "\n");
    } else drawLine(&out, r.x, r.y, r.w, line.items, try sgr(o));
    emit(&out);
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

test "a wrapped line goes on under its text" {
    const lines = wrapped("  -L   one two three four five six\nplain words wrap flush left here\n", 20, true);
    try std.testing.expectEqualStrings("  -L   one two three", lines[0]);
    try std.testing.expectEqualStrings("       four five six", lines[1]);
    try std.testing.expectEqualStrings("plain words wrap", lines[2]);
    try std.testing.expectEqualStrings("flush left here", lines[3]);
}

test "a bullet goes on under its words" {
    try std.testing.expectEqual(@as(usize, 4), hangOf("  - a bullet of words"));
    try std.testing.expectEqual(@as(usize, 7), hangOf("  -L   an option"));
    try std.testing.expectEqual(@as(usize, 4), hangOf("    indented code here"));
    try std.testing.expectEqual(@as(usize, 0), hangOf("flush text"));
}

// ---------------------------------------------------------------- editing keys

fn needKey(ip: *Interp, v: Value, span: Span, who: []const u8, what: []const u8) Error!editor.Key {
    if (v != .str) return ip.raise(span, "{s}: {s} is a key written as text, such as \"ctrl-o\", got {s}", .{ who, what, v.typeName() });
    return editor.parseKey(v.str) orelse ip.raise(span, "{s}: \"{s}\" is not a key; write ctrl-LETTER, alt-KEY (alt-enter), up, down, left, right, home, end, delete, backspace, enter, tab, shift-tab, ctrl-left or ctrl-right ({s})", .{ who, v.str, what });
}

/// `term.bind(key, as)`: the line editor makes `key` do what the key `as` does (or nothing, with "none").
pub fn bind(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const from = try needKey(ip, args[0], span, "term.bind", "the key");
    const to = try needKey(ip, args[1], span, "term.bind", "what it becomes");
    if (editor.isReserved(from)) return ip.raise(span, "term.bind: \"{s}\" cannot be rebound; the terminal or the editor itself uses it", .{args[0].str});
    editor.bindKey(from, to);
    return .null_;
}

/// `term.unbind(key)`: the key does what it does by itself again; true if it had been bound.
pub fn unbind(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const from = try needKey(ip, args[0], span, "term.unbind", "the key");
    return .{ .bool_ = editor.unbindKey(from) };
}

/// `term.bindings()`: a map of the keys bound, each to the key it does the work of.
pub fn bindings(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = ip;
    _ = args;
    _ = span;
    const m = Value.newMap();
    for (editor.bindings(mem.gpa)) |b| m.put(b[0], str(b[1]));
    return .{ .map = m };
}
