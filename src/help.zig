// SPDX-License-Identifier: GPL-2.0-or-later
//! The `help` builtin (docs/PLAN-terminal.md section 5): a full screen on a
//! terminal with Kitty graphics, text otherwise or with `--text`.

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const value = @import("value.zig");
const builtins = @import("builtins.zig");
const structured = @import("structured.zig");
const parser = @import("parser.zig");
const interp = @import("interp.zig");
const data = @import("helpdata.zig");
const term = @import("term.zig");
const resolver = @import("resolver.zig");
const source = @import("source.zig");
const colors = @import("colors.zig");
const editor = @import("editor.zig");
const repl = @import("repl.zig");
const Interp = interp.Interp;

const Entry = data.Entry;
pub const entries = &data.entries;

const Out = std.ArrayList(u8);

/// Colors for the text of a help page: the syntax colors of the prompt for
/// code, and bold and dim for the structure. `on` is false for no color.
const Paint = struct {
    on: bool = false,
    ip: ?*Interp = null,

    fn sgr(p: Paint, o: *Out, params: []const u8) void {
        if (p.on and params.len > 0) put(o, "\x1b[{s}m", .{params});
    }

    fn end(p: Paint, o: *Out) void {
        if (p.on) o.appendSlice(mem.gpa, "\x1b[0m") catch @panic("out of memory");
    }

    fn word(p: Paint, o: *Out, params: []const u8, text: []const u8) void {
        if (!p.on or params.len == 0) return o.appendSlice(mem.gpa, text) catch @panic("out of memory");
        p.sgr(o, params);
        o.appendSlice(mem.gpa, text) catch @panic("out of memory");
        p.end(o);
    }

    fn colorOf(class: u8) []const u8 {
        const C = editor.Class;
        const item: colors.Item = switch (class) {
            C.command_ok => .command,
            C.command_bad => .missing,
            C.string => .string,
            C.comment => .comment,
            C.variable => .variable,
            C.keyword => .keyword,
            C.stage => .stage,
            else => return "",
        };
        return source.colorOf(item);
    }

    /// `text` as dksh code, each line after the first indented by `indent`.
    fn code(p: Paint, o: *Out, text: []const u8, indent: []const u8) void {
        p.codeIn(o, text, indent, false);
    }

    /// With `quoted`, a bit of code inside prose: its strings, keywords,
    /// variables and comments are colored, but not its words as commands.
    fn codeIn(p: Paint, o: *Out, text: []const u8, indent: []const u8, quoted: bool) void {
        if (!p.on or p.ip == null) {
            var lines = std.mem.splitScalar(u8, text, '\n');
            var first = true;
            while (lines.next()) |l| {
                if (!first) put(o, "\n{s}", .{indent});
                first = false;
                put(o, "{s}", .{l});
            }
            return;
        }
        const classes = mem.gpa.alloc(u8, text.len) catch @panic("out of memory");
        @memset(classes, 0);
        repl.classify(p.ip.?, text, classes);
        var i: usize = 0;
        while (i < text.len) {
            if (text[i] == '\n') {
                put(o, "\n{s}", .{indent});
                i += 1;
                continue;
            }
            var class = classes[i];
            if (quoted and (class == editor.Class.command_ok or class == editor.Class.stage)) class = editor.Class.plain;
            var j = i + 1;
            while (j < text.len and text[j] != '\n' and (classes[j] == class or (quoted and classes[j] == editor.Class.command_ok and class == editor.Class.plain) or (quoted and classes[j] == editor.Class.stage and class == editor.Class.plain))) j += 1;
            p.word(o, colorOf(class), text[i..j]);
            i = j;
        }
    }

    /// Prose, with the `code` in backticks colored as code.
    fn prose(p: Paint, o: *Out, text: []const u8) void {
        if (!p.on) return put(o, "{s}", .{text});
        var rest = text;
        while (std.mem.indexOfScalar(u8, rest, '`')) |open| {
            const close = std.mem.indexOfScalarPos(u8, rest, open + 1, '`') orelse break;
            if (std.mem.indexOfScalar(u8, rest[open + 1 .. close], '\n') != null) break;
            put(o, "{s}", .{rest[0..open]});
            p.word(o, "2", "`");
            p.codeIn(o, rest[open + 1 .. close], "", true);
            p.word(o, "2", "`");
            rest = rest[close + 1 ..];
        }
        put(o, "{s}", .{rest});
    }

    /// Indented example text: code, or output that stays as it is.
    fn block(p: Paint, o: *Out, text: []const u8, is_code: bool) void {
        const trimmed = std.mem.trimEnd(u8, text, "\n");
        put(o, "    ", .{});
        if (is_code) p.code(o, trimmed, "    ") else {
            var lines = std.mem.splitScalar(u8, trimmed, '\n');
            var first = true;
            while (lines.next()) |l| {
                if (!first) put(o, "\n    ", .{});
                first = false;
                put(o, "{s}", .{l});
            }
        }
        put(o, "\n", .{});
    }
};

fn put(o: *Out, comptime fmt: []const u8, args: anytype) void {
    o.appendSlice(mem.gpa, mem.print(fmt, args)) catch @panic("out of memory");
}

fn matches(e: Entry, name: []const u8) bool {
    if (std.mem.eql(u8, e.name, name)) return true;
    for (e.aliases) |a| if (std.mem.eql(u8, a, name)) return true;
    return false;
}

fn kindName(k: data.Kind) []const u8 {
    return switch (k) {
        .command => "command",
        .function => "function",
        .form => "special form",
        .group => "group",
        .method => "method",
        .stage => "stage",
        .field => "field",
        .topic => "topic",
    };
}

fn show(o: *Out, e: Entry, p: Paint) void {
    if (o.items.len > 0) put(o, "\n", .{});
    p.word(o, "1", e.name);
    put(o, " ", .{});
    p.word(o, "2", mem.print("({s})", .{kindName(e.kind)}));
    put(o, "\n", .{});
    if (e.kind == .group) {
        put(o, "\n{s}\n\n", .{e.summary});
        for (entries) |m| {
            if (m.kind == .group or m.name.len <= e.name.len + 1) continue;
            if (!std.mem.startsWith(u8, m.name, e.name) or m.name[e.name.len] != '.') continue;
            put(o, "  ", .{});
            p.code(o, m.usage, "");
            put(o, "\n      ", .{});
            p.prose(o, m.summary);
            put(o, "\n", .{});
        }
        return;
    }
    if (e.usage.len > 0) {
        put(o, "\n    ", .{});
        p.code(o, e.usage, "    ");
        put(o, "\n", .{});
    }
    put(o, "\n", .{});
    p.prose(o, e.summary);
    put(o, "\n", .{});
    if (e.details.len > 0) {
        p.prose(o, e.details);
        put(o, "\n", .{});
    }
    if (e.example.len > 0) {
        put(o, "\n", .{});
        p.word(o, "1", "Example:");
        put(o, "\n", .{});
        p.block(o, e.example, true);
    }
    if (e.output) |out| {
        p.word(o, "1", "Output:");
        put(o, "\n", .{});
        p.block(o, out, false);
    }
}

fn section(o: *Out, title: []const u8, kind: data.Kind, grouped: bool) void {
    put(o, "\n{s}\n", .{title});
    for (entries) |e| {
        if (e.kind != kind) continue;
        if (!grouped and std.mem.indexOfScalar(u8, e.name, '.') != null) continue;
        put(o, "  {s: <12} {s}\n", .{ e.name, e.summary });
    }
}

fn overview(o: *Out) void {
    put(o, "help NAME shows one entry. Programs have their own manuals: man NAME.\n", .{});
    section(o, "Commands", .command, false);
    section(o, "Functions", .function, false);
    section(o, "Special forms", .form, false);
    section(o, "Stages, after |>", .stage, false);
    section(o, "Groups (help NAME lists the members)", .group, false);
    section(o, "Language", .topic, false);
}

fn jsonString(o: *Out, s: []const u8) void {
    o.append(mem.gpa, '"') catch return;
    for (s) |c| switch (c) {
        '"' => put(o, "\\\"", .{}),
        '\\' => put(o, "\\\\", .{}),
        '\n' => put(o, "\\n", .{}),
        '\t' => put(o, "\\t", .{}),
        else => if (c < 0x20) put(o, "\\u{x:0>4}", .{c}) else o.append(mem.gpa, c) catch return,
    };
    o.append(mem.gpa, '"') catch return;
}

/// Every entry as one JSON object per line, for tools.
fn asJson(o: *Out) void {
    for (entries) |e| {
        put(o, "{{\"name\":", .{});
        jsonString(o, e.name);
        put(o, ",\"kind\":\"{s}\",\"usage\":", .{@tagName(e.kind)});
        jsonString(o, e.usage);
        put(o, ",\"summary\":", .{});
        jsonString(o, e.summary);
        put(o, ",\"details\":", .{});
        jsonString(o, e.details);
        put(o, ",\"example\":", .{});
        jsonString(o, e.example);
        put(o, ",\"output\":", .{});
        if (e.output) |out| jsonString(o, out) else put(o, "null", .{});
        put(o, "}}\n", .{});
    }
    for (data.codes) |c| {
        put(o, "{{\"name\":\"{s}\",\"kind\":\"code\",\"warning\":{},\"summary\":", .{ c.code, c.warning });
        jsonString(o, c.title);
        put(o, ",\"details\":", .{});
        jsonString(o, c.cause);
        put(o, ",\"example\":", .{});
        jsonString(o, c.bad);
        put(o, ",\"fix\":", .{});
        jsonString(o, c.good);
        put(o, "}}\n", .{});
    }
}

fn codeEntry(name: []const u8) ?data.Explain {
    for (data.codes) |c| if (std.ascii.eqlIgnoreCase(c.code, name)) return c;
    return null;
}

fn showCode(o: *Out, c: data.Explain, p: Paint) void {
    if (o.items.len > 0) put(o, "\n", .{});
    p.word(o, "1", c.code);
    put(o, ": ", .{});
    p.word(o, "1", c.title);
    put(o, "\n\n", .{});
    p.prose(o, c.cause);
    put(o, "\n\n", .{});
    p.word(o, "1", if (c.warning) "This warns:" else "This fails:");
    put(o, "\n", .{});
    p.block(o, c.bad, true);
    put(o, "\n", .{});
    p.word(o, "1", "This works:");
    put(o, "\n", .{});
    p.block(o, c.good, true);
}

/// `dksh --explain CODE`.
pub fn explain(name: []const u8) u8 {
    const c = codeEntry(name) orelse {
        sys.write(2, if (name.len == 0) "dksh: --explain needs a code, such as E0001\n" else mem.print("dksh: no error code {s}\n", .{name}));
        return 1;
    };
    var o: Out = .empty;
    showCode(&o, c, .{});
    sys.write(1, o.items);
    return 0;
}

const browser = @embedFile("help.dksh");

/// A topic of the browser: its text without colors (for searching), and with.
fn topic(list: *value.Array, name: []const u8, text: []const u8, styled: []const u8) void {
    const m = value.Value.newMap();
    m.put("name", .{ .str = name });
    m.put("text", .{ .str = text });
    m.put("styled", .{ .str = styled });
    list.items.append(mem.gpa, .{ .map = m }) catch @panic("out of memory");
}

/// Run the embedded browser, opened at `start`.
fn browse(ip: *Interp, start: []const u8, span: ast.Span, paint: Paint) value.Error!u8 {
    const topics = value.Value.newArray();
    for (entries) |e| {
        var o: Out = .empty;
        show(&o, e, .{});
        if (!paint.on) {
            topic(topics, e.name, o.items, o.items);
            continue;
        }
        var colored: Out = .empty;
        show(&colored, e, paint);
        topic(topics, e.name, o.items, colored.items);
    }
    for (data.codes) |c| {
        var o: Out = .empty;
        showCode(&o, c, .{});
        if (!paint.on) {
            topic(topics, c.code, o.items, o.items);
            continue;
        }
        var colored: Out = .empty;
        showCode(&colored, c, paint);
        topic(topics, c.code, o.items, colored.items);
    }
    // Our own script: not stepped through, traced, or affected by the
    // names a user has defined.
    const debugger = ip.debug;
    const trace = ip.trace;
    ip.debug = null;
    ip.trace = false;
    defer {
        ip.debug = debugger;
        ip.trace = trace;
    }
    const program = parser.parseSource("help.dksh", browser) catch return ip.raise(span, "help: the built-in browser does not parse", .{});
    _ = resolver.resolve(program.stmts);
    const env = value.Env.create(ip.base);
    try ip.execStmts(program.stmts, env);
    const entry = env.lookup("browse").?.value;
    _ = ip.callValue(entry, &.{ .{ .array = topics }, .{ .str = start } }, span) catch |e| {
        // Ctrl-C at the prompt closes it without fuss.
        if (e == error.Raise and std.mem.eql(u8, ip.err.message, "interrupted")) return 130;
        return e;
    };
    return 0;
}

fn envText(ip: *Interp, name: []const u8) []const u8 {
    const v = ip.env_map.get(name) orelse return "";
    return if (v == .str) v.str else "";
}

/// Colors on a help page, when the page goes where a person reads it: not
/// with `--no-color`, a non-empty `NO_COLOR` or `TERM=dumb`, and, in text,
/// only to a terminal.
fn paintFor(ip: *Interp, argv: []const []const u8, screen: bool) Paint {
    for (argv[1..]) |a| if (std.mem.eql(u8, a, "--no-color")) return .{};
    if (envText(ip, "NO_COLOR").len > 0 or std.mem.eql(u8, envText(ip, "TERM"), "dumb")) return .{};
    if (!screen and !sys.isatty(1)) return .{};
    return .{ .on = true, .ip = ip };
}

/// Full screen when one plain name or none was asked for, and the terminal
/// can show it and speaks Kitty graphics.
fn wantsScreen(ip: *Interp, argv: []const []const u8) ?[]const u8 {
    var start: []const u8 = "";
    var names: usize = 0;
    for (argv[1..]) |a| {
        if (std.mem.eql(u8, a, "--no-color")) continue;
        if (std.mem.startsWith(u8, a, "-")) return null;
        names += 1;
        start = a;
    }
    if (names > 1) return null;
    if (names == 1) {
        if (codeEntry(start)) |c| {
            start = c.code;
        } else {
            for (entries) |e| {
                if (!matches(e, start)) continue;
                start = e.name;
                break;
            } else return null;
        }
    }
    const name = ip.env_map.get("TERM") orelse return null;
    if (name != .str or !term.hasGraphics(name.str, ip.env_map.get("TMUX") != null, ip.interactive)) return null;
    return start;
}

pub fn run(ip: *Interp, argv: []const []const u8, span: ast.Span) value.Error!u8 {
    if (wantsScreen(ip, argv)) |start| return browse(ip, start, span, paintFor(ip, argv, true));
    const paint = paintFor(ip, argv, false);
    var o: Out = .empty;
    var status: u8 = 0;
    var asked = false;
    for (argv[1..]) |name| {
        if (std.mem.eql(u8, name, "--text") or std.mem.eql(u8, name, "--no-color")) continue;
        asked = true;
        if (std.mem.eql(u8, name, "--json")) {
            asJson(&o);
            continue;
        }
        if (codeEntry(name)) |c| {
            showCode(&o, c, paint);
            continue;
        }
        var found = false;
        for (entries) |e| {
            if (!matches(e, name)) continue;
            found = true;
            show(&o, e, paint);
            if (e.kind == .stage) {
                if (builtins.findExecutable(ip, e.name)) |p| put(&o, "\nThere is also a program of this name, {s}. After |> write `command {s}` to run it.\n", .{ p, e.name });
            }
        }
        if (found) continue;
        const own = if (ip.globals.lookup(name)) |v| v.value == .func else false;
        if (own) {
            put(&o, "{s} is a function defined in this shell; dksh has no help for it.\n", .{name});
        } else if (builtins.renamed(name)) |new| {
            put(&o, "{s} is now {s}; see: help {s}\n", .{ name, new, new });
        } else if (builtins.findExecutable(ip, name)) |p| {
            put(&o, "{s} is not part of dksh; it is the program {s}.\nSee its manual: man {s}\n", .{ name, p, name });
        } else {
            var shown: std.ArrayList(u8) = .empty;
            @import("source.zig").printable(&shown, name, false);
            sys.write(2, mem.print("help: nothing about {s}\n", .{shown.items}));
            status = 1;
        }
    }
    if (!asked) overview(&o);
    sys.write(1, o.items);
    return status;
}

// ------------------------------------------------------------------- tests

fn has(name: []const u8, kind: data.Kind) bool {
    for (entries) |e| if (e.kind == kind and std.mem.eql(u8, e.name, name)) return true;
    return false;
}

fn expectEntry(name: []const u8, kind: data.Kind) !void {
    if (has(name, kind)) return;
    std.debug.print("no help entry for {s} {s}\n", .{ @tagName(kind), name });
    return error.MissingHelp;
}

test "everything callable has an entry" {
    for (builtins.commandNames()) |c| try expectEntry(c.name, .command);
    for (builtins.nativeNames()) |n| try expectEntry(n.name, .function);
    for (builtins.groupNames()) |g| {
        try expectEntry(g.name, .group);
        for (g.members) |m| try expectEntry(m.name, .function);
    }
    for (builtins.regexMethodNames()) |m| try expectEntry(mem.print("regex.{s}", .{m.name}), .method);
    inline for (@typeInfo(interp.DateField).@"enum".field_names) |f| try expectEntry("datetime." ++ f, .field);
    for ([_][]const u8{ "Error", "CommandError", "FileError" }) |n| try expectEntry(n, .function);
    for ([_][]const u8{ "status", "capture" }) |n| try expectEntry(n, .form);
    for (structured.stage_names) |n| try expectEntry(n, .stage);
    for (parser.keywords) |k| {
        var found = false;
        for (entries) |e| found = found or matches(e, k);
        if (!found) {
            std.debug.print("no help entry for the keyword {s}\n", .{k});
            return error.MissingHelp;
        }
    }
}

test "every entry names something real and has an example" {
    for (entries, 0..) |e, i| {
        for (entries[0..i]) |other| {
            try std.testing.expect(!(other.kind == e.kind and std.mem.eql(u8, other.name, e.name)));
        }
        if (e.kind != .group and e.example.len == 0) {
            std.debug.print("no example for {s}\n", .{e.name});
            return error.NoExample;
        }
        const real = switch (e.kind) {
            .command => builtins.isCommandName(e.name),
            .function => builtins.find(e.name) != null or std.mem.endsWith(u8, e.name, "Error") or blk: {
                for (builtins.groupNames()) |g| for (g.members) |m| if (std.mem.eql(u8, m.name, e.name)) break :blk true;
                break :blk false;
            },
            .group => builtins.isGroup(e.name),
            .stage => structured.isStage(e.name),
            else => true,
        };
        if (!real) {
            std.debug.print("help entry for {s} {s}, which does not exist\n", .{ @tagName(e.kind), e.name });
            return error.StaleHelp;
        }
    }
}
