// SPDX-License-Identifier: GPL-2.0-or-later
//! The `help` builtin (docs/PLAN-terminal.md section 5): a full screen on a
//! terminal that can address the cursor (the graphics and screen levels), text
//! otherwise or with `--text`.

const std = @import("std");
const cmdargs = @import("cmdargs.zig");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const value = @import("value.zig");
const builtins = @import("builtins.zig");
const structured = @import("structured.zig");
const parser = @import("parser.zig");
const interp = @import("interp.zig");
const data = @import("helpdata.zig");
const tasks = @import("tasks.zig").tasks;
const term = @import("term.zig");
const terminfo = @import("terminfo.zig");
const resolver = @import("resolver.zig");
const source = @import("source.zig");
const colors = @import("colors.zig");
const editor = @import("editor.zig");
const repl = @import("repl.zig");
const width = @import("width.zig");
const widgets = @import("screen.zig");
const Interp = interp.Interp;

const Entry = data.Entry;
/// What `help` knows: the built-in entries and categories, and after them
/// what modules registered with `module.help` (see `registerEntry`).
pub var entries: []const Entry = &data.entries;
pub var categories: []const data.Category = &data.categories;

/// The heading of what a module or a startup file added without a group, and
/// the ending of the heading of each group a module added.
pub const custom_heading = "Custom builtin";
const custom_suffix = " (cust. builtin)";
var custom: std.ArrayList(Entry) = .empty;
var custom_headings: std.ArrayList(data.Category) = .empty;

fn isCustom(category: []const u8) bool {
    return std.mem.eql(u8, category, custom_heading) or std.mem.endsWith(u8, category, custom_suffix);
}

/// The category name as `help` takes it: lower case, a dash for each space.
pub fn slug(buf: []u8, name: []const u8) []const u8 {
    for (name, 0..) |ch, i| buf[i] = if (ch == ' ') '-' else std.ascii.toLower(ch);
    return buf[0..name.len];
}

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
        // The examples are written with tabs; on the page a tab is four spaces, whatever
        // the terminal does with a tab after the indent.
        if (is_code) p.code(o, std.mem.replaceOwned(u8, mem.gpa, trimmed, "\t", "    ") catch trimmed, "    ") else {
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
        put(o, "\n", .{});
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
    for (e.more) |m| {
        put(o, "\n", .{});
        p.word(o, "1", "Another example:");
        put(o, " ", .{});
        p.prose(o, m.title);
        put(o, "\n", .{});
        p.block(o, m.example, true);
        if (m.output) |out| {
            p.word(o, "1", "Output:");
            put(o, "\n", .{});
            p.block(o, out, false);
        }
    }
}

/// Does the overview list this entry? Members of a group (`json.parse`),
/// methods and fields are found through their group's own page.
fn listed(e: Entry) bool {
    if (isCustom(e.category)) return true;
    return e.kind != .method and e.kind != .field and std.mem.indexOfScalar(u8, e.name, '.') == null;
}

fn inCategory(e: Entry, c: data.Category) bool {
    return std.mem.eql(u8, e.category, c.name);
}

fn count(c: data.Category) usize {
    var n: usize = 0;
    for (entries) |e| {
        if (inCategory(e, c)) n += 1;
    }
    return n;
}

fn overview(o: *Out) void {
    put(o, "help NAME shows one entry; help CATEGORY lists a category (help categories lists them); help search WORD finds entries and how-tos.\n", .{});
    put(o, "A name that is a group (json, path, term...) lists its members. Programs have their own manuals: man NAME.\n", .{});
    var wide: usize = 0;
    for (entries) |e| {
        if (listed(e)) wide = @max(wide, e.name.len);
    }
    for (categories) |c| {
        put(o, "\n{s}\n", .{c.name});
        for (entries) |e| {
            if (!listed(e) or !inCategory(e, c)) continue;
            put(o, "  {s}", .{e.name});
            for (e.name.len..wide + 2) |_| put(o, " ", .{});
            put(o, "{s}\n", .{e.summary});
        }
    }
}

fn showCategory(o: *Out, c: data.Category, p: Paint) void {
    if (o.items.len > 0) put(o, "\n", .{});
    p.word(o, "1", c.name);
    put(o, " ", .{});
    p.word(o, "2", "(category)");
    put(o, "\n\n", .{});
    p.prose(o, c.summary);
    put(o, "\n\n", .{});
    p.word(o, "1", mem.print("Entries ({d})", .{count(c)}));
    put(o, "\n", .{});
    var wide: usize = 0;
    for (entries) |e| {
        if (inCategory(e, c)) wide = @max(wide, e.name.len);
    }
    for (entries) |e| {
        if (!inCategory(e, c)) continue;
        put(o, "  {s}", .{e.name});
        for (e.name.len..wide + 2) |_| put(o, " ", .{});
        put(o, "{s}\n", .{e.summary});
    }
    if (c.see.len > 0) {
        put(o, "\n", .{});
        p.word(o, "1", "See also");
        put(o, "\n", .{});
        for (c.see) |other| {
            var buf: [48]u8 = undefined;
            put(o, "  help {s}\n", .{slug(&buf, other)});
        }
    }
}

fn listCategories(o: *Out) void {
    put(o, "help CATEGORY lists one; a unique start of the name is enough, and a dash stands for a space: help files-and-paths.\n\n", .{});
    var wide: usize = 0;
    for (categories) |c| wide = @max(wide, c.name.len);
    for (categories) |c| {
        put(o, "  {s}", .{c.name});
        for (c.name.len..wide + 2) |_| put(o, " ", .{});
        put(o, "{d: >3}  {s}\n", .{ count(c), c.summary });
    }
}

const Lookup = struct { index: ?usize = null, ambiguous: bool = false };

/// A category by its name, ignoring case, with a dash for a space; or, from
/// three letters on, by the start of its name when only one fits.
fn lookupCategory(query: []const u8) Lookup {
    var buf: [64]u8 = undefined;
    if (query.len == 0 or query.len > buf.len) return .{};
    for (query, 0..) |ch, i| buf[i] = if (ch == '-') ' ' else ch;
    const q = buf[0..query.len];
    for (categories, 0..) |c, i| {
        if (std.ascii.eqlIgnoreCase(c.name, q)) return .{ .index = i };
    }
    if (q.len < 3) return .{};
    var found: Lookup = .{};
    for (categories, 0..) |c, i| {
        if (!std.ascii.startsWithIgnoreCase(c.name, q)) continue;
        if (found.index != null) found.ambiguous = true;
        found.index = i;
    }
    if (found.ambiguous) found.index = null;
    return found;
}

fn distance(a: []const u8, b: []const u8) usize {
    var row: [40]usize = undefined;
    if (b.len >= row.len) return 99;
    for (0..b.len + 1) |j| row[j] = j;
    for (a, 1..) |ca, i| {
        var diag = row[0];
        row[0] = i;
        for (b, 1..) |cb, j| {
            const up = row[j];
            row[j] = @min(@min(row[j] + 1, row[j - 1] + 1), diag + @intFromBool(std.ascii.toLower(ca) != std.ascii.toLower(cb)));
            diag = up;
        }
    }
    return row[b.len];
}

/// The category a mistyped word was probably meant for.
fn nearCategory(query: []const u8) ?usize {
    if (query.len < 3) return null;
    for (categories, 0..) |c, i| {
        var words = std.mem.tokenizeScalar(u8, c.name, ' ');
        while (words.next()) |w| {
            if (w.len >= 4 and distance(query, w) <= (if (w.len >= 6) @as(usize, 2) else 1)) return i;
        }
    }
    return null;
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
        put(o, ",\"kind\":\"{s}\",\"category\":\"{s}\",\"usage\":", .{ @tagName(e.kind), e.category });
        jsonString(o, e.usage);
        put(o, ",\"summary\":", .{});
        jsonString(o, e.summary);
        put(o, ",\"details\":", .{});
        jsonString(o, e.details);
        put(o, ",\"example\":", .{});
        jsonString(o, e.example);
        put(o, ",\"output\":", .{});
        if (e.output) |out| jsonString(o, out) else put(o, "null", .{});
        put(o, ",\"more\":[", .{});
        for (e.more, 0..) |m, i| {
            put(o, "{s}{{\"title\":", .{if (i > 0) "," else ""});
            jsonString(o, m.title);
            put(o, ",\"example\":", .{});
            jsonString(o, m.example);
            put(o, ",\"output\":", .{});
            if (m.output) |out| jsonString(o, out) else put(o, "null", .{});
            put(o, "}}", .{});
        }
        put(o, "]}}\n", .{});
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

/// `dksh --explain CODE [--no-color]`: colored like the prompt when it goes to
/// a terminal, and plain with `--no-color`, a non-empty `NO_COLOR`, TERM=dumb
/// or a pipe.
pub fn explain(name: []const u8, no_color: bool, environ: []const [*:0]const u8) u8 {
    const c = codeEntry(name) orelse {
        sys.write(2, if (name.len == 0) "dksh: --explain needs a code, such as E0001\n" else mem.print("dksh: no error code {s}\n", .{name}));
        return 1;
    };
    var paint: Paint = .{};
    if (!no_color and sys.isatty(1)) {
        const ip = Interp.init(&.{}, environ);
        paint = paintFor(ip, &.{"explain"}, false);
    }
    var o: Out = .empty;
    showCode(&o, c, paint);
    sys.write(1, o.items);
    return 0;
}

const browser = @embedFile("help.dksh");

/// The browser files the error codes under a heading of their own.
const codes_heading = "Error codes";

/// A topic of the browser: its text without colors (for searching), and with.
fn topic(list: *value.Array, name: []const u8, text: []const u8, styled: []const u8, category: []const u8, heading: bool) void {
    const m = value.Value.newMap();
    m.put("category", .{ .str = category });
    m.put("heading", .{ .bool_ = heading });
    m.put("name", .{ .str = name });
    m.put("text", .{ .str = text });
    m.put("styled", .{ .str = styled });
    list.items.append(mem.gpa, .{ .map = m }) catch @panic("out of memory");
}

/// Run the embedded browser, opened at `start`.
fn browse(ip: *Interp, start: []const u8, span: ast.Span, paint: Paint) value.Error!u8 {
    const topics = value.Value.newArray();
    // The headings come first, in the order of the list; each one's page is
    // the category's.
    for (data.categories) |c| {
        var o: Out = .empty;
        showCategory(&o, c, .{});
        var colored: Out = .empty;
        if (paint.on) showCategory(&colored, c, paint);
        topic(topics, c.name, o.items, if (paint.on) colored.items else o.items, c.name, true);
    }
    const codes_page = "Every error the shell reports has a code, E followed by four digits. help E0115 shows what one means, how it comes about and how to fix it.\n";
    topic(topics, codes_heading, codes_page, codes_page, codes_heading, true);
    // What modules added comes last, under headings of its own.
    for (custom_headings.items) |c| {
        var o: Out = .empty;
        showCategory(&o, c, .{});
        var colored: Out = .empty;
        if (paint.on) showCategory(&colored, c, paint);
        topic(topics, c.name, o.items, if (paint.on) colored.items else o.items, c.name, true);
    }
    for (entries) |e| {
        var o: Out = .empty;
        show(&o, e, .{});
        if (!paint.on) {
            topic(topics, e.name, o.items, o.items, e.category, false);
            continue;
        }
        var colored: Out = .empty;
        show(&colored, e, paint);
        topic(topics, e.name, o.items, colored.items, e.category, false);
    }
    for (data.codes) |c| {
        var o: Out = .empty;
        showCode(&o, c, .{});
        if (!paint.on) {
            topic(topics, c.code, o.items, o.items, codes_heading, false);
            continue;
        }
        var colored: Out = .empty;
        showCode(&colored, c, paint);
        topic(topics, c.code, o.items, colored.items, codes_heading, false);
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
    const program = parser.parseTransient("help.dksh", browser) catch return ip.raise(span, "help: the built-in browser does not parse", .{});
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
/// can draw one: the graphics and screen levels (cursor addressing, the
/// alternate screen, colors), not text. The browser draws no pictures, so
/// Kitty graphics are not needed and the terminal is not asked about them.
/// The words after `help` as one name: `help files and paths`.
fn joinNames(argv: []const []const u8) ?[]const u8 {
    var o: Out = .empty;
    for (argv[1..]) |a| {
        if (std.mem.startsWith(u8, a, "-")) return null;
        if (o.items.len > 0) o.append(mem.gpa, ' ') catch @panic("out of memory");
        o.appendSlice(mem.gpa, a) catch @panic("out of memory");
    }
    return o.items;
}

fn wantsScreen(ip: *Interp, argv: []const []const u8) ?[]const u8 {
    var start: []const u8 = "";
    var names: usize = 0;
    for (argv[1..]) |a| {
        if (std.mem.eql(u8, a, "--no-color")) continue;
        if (std.mem.startsWith(u8, a, "-")) return null;
        names += 1;
        start = a;
    }
    if (names > 1) {
        const joined = joinNames(argv) orelse return null;
        const found = lookupCategory(joined);
        start = categories[found.index orelse return null].name;
    } else if (names == 1) {
        if (codeEntry(start)) |c| {
            start = c.code;
        } else {
            for (entries) |e| {
                if (!matches(e, start)) continue;
                start = e.name;
                break;
            } else if (lookupCategory(start).index) |i| {
                start = categories[i].name;
            } else return null;
        }
    }
    const name = ip.env_map.get("TERM") orelse return null;
    if (name != .str or name.str.len == 0 or std.mem.eql(u8, name.str, "dumb")) return null;
    if (!term.hasScreen() or !terminfo.drawable()) return null;
    return start;
}

// ------------------------------------------------------------------ search

/// Does `hay` hold `needle`, ignoring case?
fn holds(hay: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (hay.len < needle.len) return false;
    var i: usize = 0;
    while (i + needle.len <= hay.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(hay[i .. i + needle.len], needle)) return true;
    }
    return false;
}

/// How well one word fits an entry: 0 when it does not.
fn wordScore(e: Entry, w: []const u8) u32 {
    if (std.ascii.eqlIgnoreCase(e.name, w)) return 100;
    for (e.aliases) |a| if (std.ascii.eqlIgnoreCase(a, w)) return 90;
    if (e.name.len >= w.len and std.ascii.eqlIgnoreCase(e.name[0..w.len], w)) return 60;
    if (holds(e.name, w)) return 40;
    for (e.aliases) |a| if (holds(a, w)) return 20;
    if (holds(e.summary, w)) return 12;
    if (holds(e.usage, w)) return 8;
    if (holds(e.details, w)) return 4;
    return 0;
}

const Hit = struct { score: u32, index: usize };

fn hitOrder(_: void, a: Hit, b: Hit) bool {
    if (a.score != b.score) return a.score > b.score;
    return a.index < b.index;
}

/// `help search WORD...`: the entries, error codes and chapters of the guide
/// that hold every word, best first.
fn search(o: *Out, words: []const []const u8, p: Paint) u8 {
    var hits: std.ArrayList(Hit) = .empty;
    for (entries, 0..) |e, i| {
        var total: u32 = 0;
        for (words) |w| {
            const sc = wordScore(e, w);
            if (sc == 0) {
                total = 0;
                break;
            }
            total += sc;
        }
        if (total > 0) hits.append(mem.gpa, .{ .score = total, .index = i }) catch @panic("out of memory");
    }
    std.mem.sort(Hit, hits.items, {}, hitOrder);
    var codes_found: std.ArrayList(Hit) = .empty;
    for (data.codes, 0..) |c, i| {
        var total: u32 = 0;
        for (words) |w| {
            const sc: u32 = if (std.ascii.eqlIgnoreCase(c.code, w)) 100 else if (holds(c.title, w)) 12 else if (holds(c.cause, w)) 4 else 0;
            if (sc == 0) {
                total = 0;
                break;
            }
            total += sc;
        }
        if (total > 0) codes_found.append(mem.gpa, .{ .score = total, .index = i }) catch @panic("out of memory");
    }
    std.mem.sort(Hit, codes_found.items, {}, hitOrder);
    var matched: std.ArrayList(Hit) = .empty;
    for (tasks, 0..) |t, i| {
        var total: u32 = 0;
        for (words) |w| {
            const sc: u32 = if (holds(t.title, w)) 12 else if (holds(t.words, w)) 8 else 0;
            if (sc == 0) {
                total = 0;
                break;
            }
            total += sc;
        }
        if (total > 0) matched.append(mem.gpa, .{ .score = total, .index = i }) catch @panic("out of memory");
    }
    std.mem.sort(Hit, matched.items, {}, hitOrder);

    if (hits.items.len + codes_found.items.len + matched.items.len == 0) return 1;
    const limit = 15;
    if (hits.items.len > 0) {
        p.word(o, "1", "Entries");
        put(o, "   (help NAME shows one)\n", .{});
        for (hits.items[0..@min(limit, hits.items.len)]) |h| {
            const e = entries[h.index];
            put(o, "  ", .{});
            p.word(o, "1", e.name);
            put(o, "  ", .{});
            p.word(o, "2", mem.print("({s})", .{kindName(e.kind)}));
            put(o, "  {s}\n", .{e.summary});
        }
        if (hits.items.len > limit) put(o, "  ... and {d} more: use more words to narrow it\n", .{hits.items.len - limit});
    }
    if (codes_found.items.len > 0) {
        if (o.items.len > 0) put(o, "\n", .{});
        p.word(o, "1", "Error codes");
        put(o, "   (help CODE explains one)\n", .{});
        for (codes_found.items[0..@min(5, codes_found.items.len)]) |h| {
            const c = data.codes[h.index];
            put(o, "  ", .{});
            p.word(o, "1", c.code);
            put(o, "  {s}\n", .{c.title});
        }
    }
    if (matched.items.len > 0) {
        if (o.items.len > 0) put(o, "\n", .{});
        p.word(o, "1", "In the guide");
        put(o, "   (man dksh-scripting, chapter \"Common tasks\"; docs/advanced-scripting.md in the source)\n", .{});
        for (matched.items) |h| put(o, "  {s}\n", .{tasks[h.index].title});
    }
    return 0;
}

/// Write a page to standard output. A page taller than the window goes through
/// `less -R` when output is a terminal and `less` is in PATH; otherwise it is
/// written as it is.
/// How wide a page of text is on this terminal: its width, but not more than
/// 100 cells, which is as much as is easy to read.
fn pageWidth() usize {
    const columns: usize = term.size().columns;
    if (columns == 0) return 80;
    return @min(columns, 100);
}

/// The cells `text` takes on a screen: color codes take none.
fn visibleWidth(text: []const u8) usize {
    var plain: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        if (text[i] == 0x1b and i + 1 < text.len and text[i + 1] == '[') {
            i += 2;
            while (i < text.len and (text[i] < 0x40 or text[i] > 0x7e)) i += 1;
            i += 1;
            continue;
        }
        plain.append(mem.gpa, text[i]) catch @panic("out of memory");
        i += 1;
    }
    return width.of(plain.items);
}

/// The text of `line` without its color codes.
fn plainOf(line: []const u8) []const u8 {
    var plain: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < line.len) {
        if (line[i] == 0x1b and i + 1 < line.len and line[i + 1] == '[') {
            i += 2;
            while (i < line.len and (line[i] < 0x40 or line[i] > 0x7e)) i += 1;
            i += 1;
            continue;
        }
        plain.append(mem.gpa, line[i]) catch @panic("out of memory");
        i += 1;
    }
    return plain.items;
}

/// The byte of `line` at which `cols` cells have gone by, color codes counting
/// for none. Only for the blank-and-marker start of a list line.
fn offsetAt(line: []const u8, cols: usize) usize {
    var i: usize = 0;
    var seen: usize = 0;
    while (i < line.len and seen < cols) {
        if (line[i] == 0x1b and i + 1 < line.len and line[i + 1] == '[') {
            i += 2;
            while (i < line.len and (line[i] < 0x40 or line[i] > 0x7e)) i += 1;
            i += 1;
            continue;
        }
        seen += 1;
        i += 1;
    }
    return i;
}

/// `text` with each line of prose broken at spaces so none is wider than
/// `limit` cells. A list line (two spaces, a marker, a gap, then text) is
/// broken the same way and goes on under its text, as in the full screen;
/// usage lines, examples and output (four spaces) are left alone. Color codes
/// stay where they are and count for nothing.
pub fn fill(text: []const u8, limit: usize) []const u8 {
    var out: Out = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var first = true;
    while (lines.next()) |line| {
        if (!first) out.append(mem.gpa, '\n') catch @panic("out of memory");
        first = false;
        const plain = plainOf(line);
        const lead = plain.len - std.mem.trimStart(u8, plain, " ").len;
        if (limit == 0 or (lead > 0 and lead != 2) or width.of(plain) <= limit) {
            out.appendSlice(mem.gpa, line) catch @panic("out of memory");
            continue;
        }
        var hang: usize = 0;
        var rest = line;
        var col: usize = 0;
        if (lead == 2) {
            hang = widgets.hangOf(plain);
            if (hang * 2 > limit) hang = 0;
            const off = offsetAt(line, widgets.hangOf(plain));
            out.appendSlice(mem.gpa, line[0..off]) catch @panic("out of memory");
            rest = line[off..];
            col = widgets.hangOf(plain);
        }
        var words = std.mem.tokenizeScalar(u8, rest, ' ');
        var start = true;
        while (words.next()) |w| {
            const cells = visibleWidth(w);
            if (!start and col + 1 + cells > limit) {
                out.append(mem.gpa, '\n') catch @panic("out of memory");
                for (0..hang) |_| out.append(mem.gpa, ' ') catch @panic("out of memory");
                col = hang;
                start = true;
            }
            if (!start) {
                out.append(mem.gpa, ' ') catch @panic("out of memory");
                col += 1;
            }
            out.appendSlice(mem.gpa, w) catch @panic("out of memory");
            col += cells;
            start = false;
        }
    }
    return out.items;
}

fn emit(ip: *Interp, raw: []const u8, prose: bool) void {
    if (!sys.isatty(1) or raw.len == 0) return sys.write(1, raw);
    const text = if (prose) fill(raw, pageWidth()) else raw;
    const lines = std.mem.count(u8, text, "\n");
    if (lines < term.size().rows) return sys.write(1, text);
    const less = builtins.findExecutable(ip, "less") orelse return sys.write(1, text);
    const fds = sys.pipe() catch return sys.write(1, text);
    const pid = sys.fork() catch {
        sys.close(fds[0]);
        sys.close(fds[1]);
        return sys.write(1, text);
    };
    if (pid == 0) {
        sys.dup2(fds[0], 0) catch sys.exit(127);
        const argv = [_:null]?[*:0]const u8{ "less", "-R" };
        _ = sys.execve(less, &argv, builtins.envBlock(ip));
        sys.exit(127);
    }
    sys.close(fds[0]);
    // Quitting the pager early closes the pipe: the rest is not wanted.
    sys.writeAll(fds[1], text) catch {};
    sys.close(fds[1]);
    _ = sys.waitpid(pid, 0) catch {};
}

/// `help --example NAME...`: only the example code of each entry, with no
/// heading, colors or pager, so it can be copied or piped into a file.
fn exampleOnly(argv: []const []const u8) u8 {
    var status: u8 = 0;
    var asked = false;
    for (argv[1..]) |name| {
        if (std.mem.eql(u8, name, "--example") or std.mem.eql(u8, name, "--text") or std.mem.eql(u8, name, "--no-color")) continue;
        if (name.len > 1 and name[0] == '-') return builtins.badOption("help", name);
        asked = true;
        const e = for (entries) |e| {
            if (matches(e, name)) break e;
        } else {
            var shown: std.ArrayList(u8) = .empty;
            @import("source.zig").printable(&shown, name, false);
            sys.write(2, mem.print("help: nothing about {s}\n", .{shown.items}));
            status = 1;
            continue;
        };
        if (e.example.len == 0) {
            sys.write(2, mem.print("help: {s} has no example\n", .{e.name}));
            status = 1;
            continue;
        }
        sys.write(1, e.example);
        if (e.example[e.example.len - 1] != '\n') sys.write(1, "\n");
    }
    if (!asked) {
        sys.write(2, "usage: help --example NAME...  (prints the example code of each entry)\n");
        return 2;
    }
    return status;
}

pub fn run(ip: *Interp, argv: []const []const u8, span: ast.Span) value.Error!u8 {
    for (argv[1..]) |a| if (std.mem.eql(u8, a, "--example")) return exampleOnly(argv);
    if (argv.len >= 2 and std.mem.eql(u8, argv[1], "search")) {
        var words: std.ArrayList([]const u8) = .empty;
        for (argv[2..]) |w| {
            if (std.mem.eql(u8, w, "--text") or std.mem.eql(u8, w, "--no-color")) continue;
            words.append(mem.gpa, w) catch @panic("out of memory");
        }
        if (words.items.len == 0) {
            sys.write(2, "usage: help search WORD...  (every word must match; case is ignored)\n");
            return 2;
        }
        var found: Out = .empty;
        const status = search(&found, words.items, paintFor(ip, argv, false));
        if (status != 0) {
            sys.write(2, "help: nothing found; try fewer or different words, or `help` for the list\n");
            return status;
        }
        emit(ip, found.items, true);
        return 0;
    }
    // How to show the page does not change which page is asked for.
    var words: std.ArrayList([]const u8) = .empty;
    for (argv) |a| {
        if (std.mem.eql(u8, a, "--text") or std.mem.eql(u8, a, "--no-color")) continue;
        words.append(mem.gpa, a) catch @panic("out of memory");
    }
    if (words.items.len == 2 and std.mem.eql(u8, words.items[1], "categories")) {
        var o: Out = .empty;
        listCategories(&o);
        emit(ip, o.items, true);
        return 0;
    }
    if (words.items.len > 2) joined: {
        const name = joinNames(words.items) orelse break :joined;
        const found = lookupCategory(name);
        const index = found.index orelse break :joined;
        var o: Out = .empty;
        showCategory(&o, categories[index], paintFor(ip, argv, false));
        emit(ip, o.items, true);
        return 0;
    }
    if (wantsScreen(ip, argv)) |start| return browse(ip, start, span, paintFor(ip, argv, true));
    const paint = paintFor(ip, argv, false);
    var o: Out = .empty;
    var status: u8 = 0;
    var asked = false;
    var json = false;
    for (argv[1..]) |name| {
        if (std.mem.eql(u8, name, "--text") or std.mem.eql(u8, name, "--no-color")) continue;
        asked = true;
        if (name.len > 1 and name[0] == '-' and !std.mem.eql(u8, name, "--json") and !std.mem.eql(u8, name, "--help") and !std.mem.eql(u8, name, "-h")) return builtins.badOption("help", name);
        if (std.mem.eql(u8, name, "--json")) {
            asJson(&o);
            json = true;
            continue;
        }
        if (codeEntry(name)) |c| {
            showCode(&o, c, paint);
            continue;
        }
        // A function of the script or the startup files, with the comment above it.
        if (!hasCustom(name)) {
            if (ip.globals.lookup(name)) |v| {
                if (v.value == .func and v.value.func.decl.name.len > 0) {
                    put(&o, "{s}", .{cmdargs.helpText(v.value.func)});
                    continue;
                }
            }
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
        const category = lookupCategory(name);
        if (category.index) |i| {
            showCategory(&o, categories[i], paint);
            continue;
        }
        if (category.ambiguous) {
            var shown: std.ArrayList(u8) = .empty;
            @import("source.zig").printable(&shown, name, false);
            sys.write(2, mem.print("help: {s} starts the name of several categories:", .{shown.items}));
            var buf: [48]u8 = undefined;
            var typed: [64]u8 = undefined;
            for (name, 0..) |ch, i| typed[i] = if (ch == '-') ' ' else ch;
            for (categories) |c| {
                if (std.ascii.startsWithIgnoreCase(c.name, typed[0..name.len])) sys.write(2, mem.print(" {s}", .{slug(&buf, c.name)}));
            }
            sys.write(2, "\n");
            status = 1;
            continue;
        }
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
            if (nearCategory(name)) |i| {
                var buf: [48]u8 = undefined;
                sys.write(2, mem.print("did you mean the category {s}? help {s}\n", .{ categories[i].name, slug(&buf, categories[i].name) }));
            }
            status = 1;
        }
    }
    if (!asked) overview(&o);
    emit(ip, o.items, !json);
    return status;
}

// ------------------------------------------------------ what modules add

fn hasCustom(name: []const u8) bool {
    for (custom.items) |e| if (std.mem.eql(u8, e.name, name)) return true;
    return false;
}

/// Is `name` one that dksh has for itself? A module cannot take it over.
fn builtinName(name: []const u8) bool {
    const dot = std.mem.indexOfScalar(u8, name, '.');
    const head = if (dot) |d| name[0..d] else name;
    for (data.entries) |e| {
        if (std.mem.eql(u8, e.name, name) or std.mem.eql(u8, e.name, head)) return true;
        for (e.aliases) |a| if (std.mem.eql(u8, a, name)) return true;
    }
    return false;
}

fn validName(name: []const u8) bool {
    if (name.len == 0 or name.len > 64 or name[0] == '.' or name[name.len - 1] == '.') return false;
    var dots: usize = 0;
    for (name) |c| {
        if (c == '.') {
            dots += 1;
        } else if (!(std.ascii.isAlphanumeric(c) or c == '_' or c == '-')) return false;
    }
    return dots <= 1;
}

fn groupOf(name: []const u8) ?[]const u8 {
    const dot = std.mem.indexOfScalar(u8, name, '.') orelse return null;
    return name[0..dot];
}

fn customIndex(name: []const u8) ?usize {
    for (custom.items, 0..) |e, i| if (std.mem.eql(u8, e.name, name)) return i;
    return null;
}

/// The lists `help` shows are the built-in ones and then what modules added.
fn rebuild() void {
    var all: std.ArrayList(Entry) = .empty;
    all.appendSlice(mem.gpa, &data.entries) catch @panic("out of memory");
    all.appendSlice(mem.gpa, custom.items) catch @panic("out of memory");
    entries = all.items;
    custom_headings = .empty;
    // "Custom builtin" first, then the groups in the order they were added.
    var names: std.ArrayList([]const u8) = .empty;
    for (custom.items) |e| if (std.mem.eql(u8, e.category, custom_heading)) {
        names.append(mem.gpa, custom_heading) catch @panic("out of memory");
        break;
    };
    for (custom.items) |e| {
        if (std.mem.eql(u8, e.category, custom_heading)) continue;
        var seen = false;
        for (names.items) |n| seen = seen or std.mem.eql(u8, n, e.category);
        if (!seen) names.append(mem.gpa, e.category) catch @panic("out of memory");
    }
    for (names.items) |n| {
        var summary: []const u8 = "Functions and commands that modules and your startup files added to the shell.";
        if (!std.mem.eql(u8, n, custom_heading)) {
            summary = "Added by a module.";
            for (custom.items) |e| {
                if (e.kind == .group and std.mem.eql(u8, e.category, n)) summary = e.summary;
            }
        }
        custom_headings.append(mem.gpa, .{ .name = n, .summary = summary }) catch @panic("out of memory");
    }
    var cats: std.ArrayList(data.Category) = .empty;
    cats.appendSlice(mem.gpa, &data.categories) catch @panic("out of memory");
    cats.appendSlice(mem.gpa, custom_headings.items) catch @panic("out of memory");
    categories = cats.items;
}

fn stringKey(ip: *Interp, m: *value.Map, key: []const u8, span: ast.Span) value.Error!?[]const u8 {
    const v = m.get(key) orelse return null;
    if (v != .str) return ip.raise(span, "module.help: `{s}` must be a string, got {s}", .{ key, v.typeName() });
    return mem.dupe(v.str);
}

/// `module.help({name, summary, usage, details, example, kind})`: what `help` says
/// about a function or command a module or a startup file added. A name with a dot
/// (`journal.read`) belongs to the group before it; `kind: "group"` describes the group.
pub fn registerEntry(ip: *Interp, args: []const value.Value, span: ast.Span) value.Error!value.Value {
    if (args[0] != .map) return ip.raise(span, "module.help: the argument must be a record such as {{name: \"x\", summary: \"...\"}}, got {s}", .{args[0].typeName()});
    const m = args[0].map;
    var it = m.m.iterator();
    while (it.next()) |e| {
        const k = e.key_ptr.*;
        const known = [_][]const u8{ "name", "summary", "usage", "details", "example", "kind" };
        var ok = false;
        for (known) |n| ok = ok or std.mem.eql(u8, n, k);
        if (!ok) return ip.raise(span, "module.help: unknown key `{s}`; the keys are name, summary, usage, details, example and kind", .{k});
    }
    const name = (try stringKey(ip, m, "name", span)) orelse return ip.raise(span, "module.help: `name` is needed", .{});
    const summary = (try stringKey(ip, m, "summary", span)) orelse return ip.raise(span, "module.help: `summary` is needed (one line)", .{});
    if (!validName(name)) return ip.raise(span, "module.help: `{s}` is not a name: letters, digits, _ and -, and at most one dot (journal.read)", .{name});
    if (builtinName(name)) return ip.raise(span, "module.help: `{s}` is a built-in name; a module cannot describe it", .{name});
    if (summary.len == 0 or std.mem.indexOfScalar(u8, summary, '\n') != null) return ip.raise(span, "module.help: `summary` is one line", .{});
    var kind: data.Kind = .function;
    if (try stringKey(ip, m, "kind", span)) |k| {
        if (std.mem.eql(u8, k, "function")) {
            kind = .function;
        } else if (std.mem.eql(u8, k, "command")) {
            kind = .command;
        } else if (std.mem.eql(u8, k, "group")) {
            kind = .group;
        } else return ip.raise(span, "module.help: `kind` is \"function\", \"command\" or \"group\", not \"{s}\"", .{k});
    }
    const group = groupOf(name);
    if (kind == .group and group != null) return ip.raise(span, "module.help: a group's name has no dot, not `{s}`", .{name});
    if (kind == .command and group != null) return ip.raise(span, "module.help: a command is not in a group: `{s}`", .{name});
    const home = if (kind == .group) name else group;
    const entry: Entry = .{
        .name = name,
        .kind = kind,
        .category = if (home) |g| mem.print("{s}{s}", .{ g, custom_suffix }) else custom_heading,
        .usage = (try stringKey(ip, m, "usage", span)) orelse name,
        .summary = summary,
        .details = (try stringKey(ip, m, "details", span)) orelse "",
        .example = (try stringKey(ip, m, "example", span)) orelse "",
    };
    // A group's page exists once something is in it, and comes before its members.
    if (group) |g| if (customIndex(g) == null) {
        custom.append(mem.gpa, .{ .name = mem.dupe(g), .kind = .group, .category = entry.category, .usage = mem.dupe(g), .summary = "Added by a module." }) catch @panic("out of memory");
    };
    if (customIndex(name)) |i| custom.items[i] = entry else custom.append(mem.gpa, entry) catch @panic("out of memory");
    rebuild();
    return .null_;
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
    for ([_][]const u8{ "Error", "CommandError", "FileError", "LockError", "Pty" }) |n| try expectEntry(n, .function);
    for ([_][]const u8{"capture"}) |n| try expectEntry(n, .form);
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
            .function => builtins.find(e.name) != null or std.mem.endsWith(u8, e.name, "Error") or std.mem.eql(u8, e.name, "Pty") or blk: {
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

test "help search finds a function by its name, and the guide by a word" {
    var o: Out = .empty;
    try std.testing.expectEqual(@as(u8, 0), search(&o, &.{"input"}, .{}));
    const first = std.mem.indexOf(u8, o.items, "  input  (function)") orelse return error.NotFound;
    const entries_at = std.mem.indexOf(u8, o.items, "Entries") orelse return error.NotFound;
    try std.testing.expect(entries_at < first);
    try std.testing.expect(std.mem.indexOf(u8, o.items, "Read a line of input") != null);
}

test "help search wants every word, ignores case, and says when nothing fits" {
    var o: Out = .empty;
    try std.testing.expectEqual(@as(u8, 1), search(&o, &.{ "input", "zzzqqq" }, .{}));
    try std.testing.expectEqual(@as(usize, 0), o.items.len);
    var p: Out = .empty;
    try std.testing.expectEqual(@as(u8, 0), search(&p, &.{ "SYMLINK" }, .{}));
    try std.testing.expect(std.mem.indexOf(u8, p.items, "Test whether a path exists") != null);
}

test "help search lists an error code by its number or its words" {
    var o: Out = .empty;
    try std.testing.expectEqual(@as(u8, 0), search(&o, &.{"E0115"}, .{}));
    try std.testing.expect(std.mem.indexOf(u8, o.items, "Error codes") != null);
}

test "every common task names a chapter heading" {
    for (tasks, 0..) |t, i| {
        try std.testing.expect(t.title.len > 0 and t.words.len > 0);
        for (tasks[0..i]) |other| try std.testing.expect(!std.mem.eql(u8, other.title, t.title));
    }
}

test "every entry is in a category, every category has entries, and no category is named like an entry" {
    for (entries) |e| {
        if (data.categoryIndex(e.category) == null) {
            std.debug.print("{s} is in the category \"{s}\", which does not exist\n", .{ e.name, e.category });
            return error.NoCategory;
        }
    }
    for (categories, 0..) |c, i| {
        if (count(c) < 3) {
            std.debug.print("the category {s} has fewer than three entries\n", .{c.name});
            return error.SmallCategory;
        }
        for (categories[0..i]) |other| try std.testing.expect(!std.ascii.eqlIgnoreCase(other.name, c.name));
        for (entries) |e| {
            if (std.ascii.eqlIgnoreCase(e.name, c.name)) {
                std.debug.print("the category {s} has the name of an entry\n", .{c.name});
                return error.CategoryClash;
            }
        }
        for (c.see) |name| try std.testing.expect(data.categoryIndex(name) != null);
    }
    try std.testing.expect(categories.len >= 10 and categories.len <= 14);
}

test "a category is found by name, dashes, case or a unique start" {
    try std.testing.expectEqual(@as(?usize, data.categoryIndex("Files and paths")), lookupCategory("files-and-paths").index);
    try std.testing.expectEqual(@as(?usize, data.categoryIndex("Time and dates")), lookupCategory("TIME AND DATES").index);
    try std.testing.expectEqual(@as(?usize, data.categoryIndex("Data formats")), lookupCategory("dat").index);
    try std.testing.expect(lookupCategory("s").index == null);
    try std.testing.expect(lookupCategory("sy").index == null);
    const several = lookupCategory("sh");
    try std.testing.expect(several.index == null and !several.ambiguous);
    try std.testing.expect(nearCategory("pipline") != null);
}

test "the overview groups the entries under the categories" {
    var o: Out = .empty;
    overview(&o);
    var last: usize = 0;
    for (categories) |c| {
        const at = std.mem.indexOf(u8, o.items, mem.print("\n{s}\n  ", .{c.name})) orelse return error.NoHeading;
        try std.testing.expect(at >= last);
        last = at;
    }
}

test "fill breaks prose at spaces and leaves indented lines alone" {
    const text = "one two three four five\n    indented one two three four five\nshort\n";
    const out = fill(text, 10);
    try std.testing.expectEqualStrings("one two\nthree four\nfive\n    indented one two three four five\nshort\n", out);
}

test "fill does not count color codes" {
    const text = "\x1b[1mone\x1b[0m two three";
    try std.testing.expectEqualStrings("\x1b[1mone\x1b[0m two\nthree", fill(text, 7));
}

test "fill breaks a list line and goes on under its text" {
    const text = "  -L   one two three four five six\n    code stays as it is, however long it goes\n";
    const out = fill(text, 20);
    try std.testing.expectEqualStrings("  -L   one two three\n       four five six\n    code stays as it is, however long it goes\n", out);
}
