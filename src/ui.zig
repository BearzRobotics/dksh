// SPDX-License-Identifier: GPL-2.0-or-later
//! The `ui` toolkit beyond single widgets: what the terminal can do (`ui.caps`,
//! `ui.level`), layout helpers, and the canvas with its event loop. A script
//! written against it works at all three terminal levels.

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const value = @import("value.zig");
const term = @import("term.zig");
const terminfo = @import("terminfo.zig");
const screen = @import("screen.zig");
const graphics = @import("graphics.zig");
const canvas = @import("canvas.zig");
const parser = @import("parser.zig");
const resolver = @import("resolver.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;
const Options = screen.Options;

fn str(s: []const u8) Value {
    return .{ .str = s };
}

fn int(n: anytype) Value {
    return .{ .int = @intCast(n) };
}

fn levelName(ip: *Interp, span: Span) Error![]const u8 {
    return (try graphics.termLevel(ip, &.{}, span)).str;
}

fn contains(hay: []const u8, needle: []const u8) bool {
    if (needle.len > hay.len) return false;
    var i: usize = 0;
    while (i + needle.len <= hay.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(hay[i..][0..needle.len], needle)) return true;
    }
    return false;
}

/// What the terminal can do: {level, colors, unicode, pictures, mouse, size}.
pub fn caps(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = args;
    const level = try levelName(ip, span);
    const m = Value.newMap();
    m.put("level", str(level));
    const bare = std.mem.eql(u8, level, "text") or screen.envText(ip, "NO_COLOR").len > 0 or std.mem.eql(u8, screen.envText(ip, "TERM"), "dumb");
    const colorterm = screen.envText(ip, "COLORTERM");
    const colors: []const u8 = if (bare) "none" else if (contains(colorterm, "truecolor") or contains(colorterm, "24bit")) "truecolor" else switch (terminfo.colorCount()) {
        256 => "256",
        16 => "16",
        8 => "8",
        else => "none",
    };
    m.put("colors", str(colors));
    var utf8 = false;
    for ([_][]const u8{ "LC_ALL", "LC_CTYPE", "LANG" }) |name| {
        const v = screen.envText(ip, name);
        if (v.len > 0) {
            utf8 = contains(v, "utf-8") or contains(v, "utf8");
            break;
        }
    }
    m.put("unicode", str(if (utf8) "unicode" else "ascii"));
    m.put("pictures", .{ .bool_ = std.mem.eql(u8, level, "graphics") });
    m.put("mouse", .{ .bool_ = !std.mem.eql(u8, level, "text") and terminfo.canMouse() });
    m.put("size", try screen.size(ip, &.{}, span));
    return .{ .map = m };
}

/// ui.plain(text, newlines = true): the text without control characters and
/// without colors: what a plain terminal may be sent.
pub fn plain(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = span;
    _ = ip;
    const keep = args.len < 2 or (args[1] == .bool_ and args[1].bool_);
    return str(term.cleanStyled(value.toDisplayString(args[0]), keep, .drop));
}

/// ui.wrap(text, width): the text as lines of at most `width` columns,
/// broken at spaces where it can be.
pub fn wrap(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[1] != .int) return ip.raise(span, "ui.wrap needs a width", .{});
    return screen.wrapLines(value.toDisplayString(args[0]), @intCast(std.math.clamp(args[1].int, 1, 10_000)));
}

/// ui.textLevel(): is this the text level? It does not ask the terminal about
/// pictures, as term.level() may.
pub fn textLevel(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = ip;
    _ = args;
    _ = span;
    return .{ .bool_ = screen.textLevel() };
}

/// ui.active(): is a full screen open (inside `term.screen` or `ui.run`)?
pub fn active(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = ip;
    _ = args;
    _ = span;
    return .{ .bool_ = term.inScreen() };
}

// ================================================ the part written in dksh

const sources = [_]struct { name: []const u8, text: []const u8 }{
    .{ .name = "ui/widgets.dksh", .text = @embedFile("ui/widgets.dksh") },
    .{ .name = "ui/layout.dksh", .text = @embedFile("ui/layout.dksh") },
    .{ .name = "ui/canvas.dksh", .text = @embedFile("ui/canvas.dksh") },
    .{ .name = "ui/app.dksh", .text = @embedFile("ui/app.dksh") },
    .{ .name = "ui/mouse.dksh", .text = @embedFile("ui/mouse.dksh") },
    .{ .name = "ui/anim.dksh", .text = @embedFile("ui/anim.dksh") },
};

var library: ?*value.Env = null;

/// The standard library of `ui` that is written in dksh, loaded when first
/// used so that starting the shell does not pay for it.
fn load(ip: *Interp, span: Span) Error!*value.Env {
    if (library) |env| return env;
    const debugger = ip.debug;
    const trace = ip.trace;
    ip.debug = null;
    ip.trace = false;
    defer {
        ip.debug = debugger;
        ip.trace = trace;
    }
    const env = value.Env.create(ip.base);
    for (sources) |src| {
        const program = parser.parseSource(src.name, src.text) catch return ip.raise(span, "ui: the built-in library {s} does not parse", .{src.name});
        _ = resolver.resolve(program.stmts);
        try ip.execStmts(program.stmts, env);
    }
    library = env;
    return env;
}

/// ui.menu is the function uiMenu in the library, which keeps its own names
/// from hiding the built-in `input`, `split` and the like.
fn scriptName(comptime name: []const u8) []const u8 {
    // A constant of its own: concatenating arrays inside the function would
    // build the text on its stack, and the slice would dangle after return.
    const holder = struct {
        const text = "ui" ++ [1]u8{std.ascii.toUpper(name[0])} ++ name[1..];
    };
    return holder.text;
}

fn trampoline(comptime name: []const u8) value.NativeFn {
    return struct {
        fn call(ip: *Interp, args: []const Value, span: Span) Error!Value {
            const env = try load(ip, span);
            const f = (env.lookup(scriptName(name)) orelse return ip.raise(span, "ui.{s} is missing from the built-in library", .{name})).value;
            return ip.callValue(f, args, span);
        }
    }.call;
}

fn native(comptime name: []const u8, comptime min: u8, comptime max: u8, comptime f: value.NativeFn) value.Native {
    return .{ .name = "ui." ++ name, .call = f, .min_args = min, .max_args = max };
}

fn scripted(comptime name: []const u8) value.Native {
    return native(name, 0, 255, trampoline(name));
}

/// The members of the `ui` group.
pub const natives = [_]value.Native{
    // in Zig: drawing, text width, capabilities, the canvas
    native("drawBox", 1, 1, screen.box),
    native("drawLabel", 1, 1, screen.label),
    native("drawText", 1, 1, screen.textView),
    native("drawList", 1, 1, screen.list),
    native("drawStatus", 1, 2, screen.status),
    native("drawProgress", 1, 1, screen.progress),
    native("plain", 1, 2, plain),
    native("wrap", 2, 2, wrap),
    native("active", 0, 0, active),
    native("textLevel", 0, 0, textLevel),
    native("caps", 0, 0, caps),
    native("canvas", 0, 1, canvas.canvas),
    native("fit", 1, 1, canvas.fit),
    native("layer", 2, 3, canvas.layer),
    native("dropLayer", 2, 2, canvas.dropLayer),
    native("clearLayer", 2, 2, canvas.clearLayer),
    native("put", 5, 6, canvas.put),
    native("fill", 3, 5, canvas.fill),
    native("sprite", 3, 3, canvas.sprite),
    native("putSprite", 5, 5, canvas.putSprite),
    native("flush", 1, 1, canvas.flush),
    native("redraw", 1, 1, canvas.redraw),
    native("lines", 1, 1, canvas.lines),
    native("stats", 1, 1, canvas.stats),
    // in dksh: src/ui/*.dksh
    scripted("box"),
    scripted("label"),
    scripted("text"),
    scripted("list"),
    scripted("status"),
    scripted("progress"),
    scripted("menu"),
    scripted("confirm"),
    scripted("input"),
    scripted("view"),
    scripted("frame"),
    scripted("split"),
    scripted("center"),
    scripted("margin"),
    scripted("level"),
    scripted("run"),
    scripted("hit"),
    scripted("rowAt"),
    scripted("clicks"),
    scripted("drag"),
    scripted("animation"),
    scripted("advance"),
    scripted("frameOf"),
    scripted("spinner"),
};
