// SPDX-License-Identifier: GPL-2.0-or-later
//! Loaded source files and source-located diagnostics (SPEC 5.8).

const std = @import("std");
const colors = @import("colors.zig");
const terminfo = @import("terminfo.zig");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const value = @import("value.zig");
const chars = @import("text.zig");

pub const File = struct {
    name: []const u8,
    text: []const u8,
    /// The absolute directory of a real file, fixed when it was loaded.
    dir: ?[]const u8 = null,
};

var files: std.ArrayList(File) = .empty;

/// The id of the dksh code built into the shell, kept apart from the files
/// of the script.
pub const builtin_file: u16 = std.math.maxInt(u16);
pub var builtin_text: []const u8 = "";

/// Register a file and return its id for use in `Span.file`.
/// The text without a byte-order mark (EF BB BF, which some Windows editors
/// put at the start of a UTF-8 file): it is not part of the script.
pub fn withoutMark(text: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, text, "\xEF\xBB\xBF")) text[3..] else text;
}

pub fn add(name: []const u8, text_in: []const u8) u16 {
    const text = withoutMark(text_in);
    files.append(mem.gpa, .{ .name = name, .text = text, .dir = directoryOf(name) }) catch @panic("out of memory");
    return @intCast(files.items.len - 1);
}

var transient: std.StringHashMapUnmanaged(u16) = .empty;

/// A file for text the shell makes itself and parses again and again (the prompt, the history picker): one
/// slot per name, its text replaced each time, so that parsing a prompt for the hundred-thousandth time
/// does not use up the 65,535 file numbers. What was parsed from the earlier text must no longer be used.
pub fn addTransient(name: []const u8, text: []const u8) u16 {
    if (transient.get(name)) |id| {
        files.items[id].text = text;
        return id;
    }
    const id = add(name, text);
    transient.put(mem.gpa, mem.dupe(name), id) catch @panic("out of memory");
    return id;
}

var shared: std.StringHashMapUnmanaged(u16) = .empty;

/// A file for text that was read from a file (`source`, a script run again): if the same name was registered
/// with the same text, its number is reused, so running `source lib.dksh` a hundred thousand times does not
/// use up the 65,535 file numbers. Different text (the file changed) is a new file, because what was parsed
/// from the old text still points into it.
pub fn addShared(name: []const u8, text: []const u8) u16 {
    if (shared.get(name)) |id| {
        if (std.mem.eql(u8, files.items[id].text, withoutMark(text))) return id;
    }
    const id = add(name, text);
    if (shared.getPtr(name)) |p| p.* = id else shared.put(mem.gpa, mem.dupe(name), id) catch @panic("out of memory");
    return id;
}

/// Replace the text of a file already registered (the language server keeps
/// one per open document).
pub fn set(id: u16, text: []const u8) void {
    files.items[id].text = withoutMark(text);
}

/// Give a file already registered another name and text (the formatter reuses two).
pub fn replace(id: u16, name: []const u8, text: []const u8) void {
    files.items[id] = .{ .name = name, .text = withoutMark(text), .dir = directoryOf(name) };
}

fn directoryOf(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "-c") or std.mem.startsWith(u8, name, "<")) return null;
    if (sys.kindOf(mem.gpa, name) != .file) return null;
    const dir = std.fs.path.dirname(name) orelse "";
    if (std.fs.path.isAbsolute(name)) return mem.dupe(dir);
    const cwd = sys.getcwd(mem.gpa) catch return null;
    return std.fs.path.resolvePosix(mem.gpa, &.{ cwd, dir }) catch null;
}

/// Is there a file with this number? For a number that came from outside.
pub fn has(id: u64) bool {
    return id == builtin_file or id < files.items.len;
}

pub fn get(id: u16) File {
    if (id == builtin_file) return .{ .name = "<builtin>", .text = builtin_text };
    return files.items[id];
}

/// `col` counts characters from 1; the others are byte offsets.
pub const Loc = struct { line: u32, col: u32, byte: u32, line_start: u32, line_end: u32 };

pub fn locate(span: ast.Span) Loc {
    const text = get(span.file).text;
    const pos = @min(span.start, text.len);
    var line: u32 = 1;
    var ls: u32 = 0;
    for (text[0..pos], 0..) |c, i| {
        if (c == '\n') {
            line += 1;
            ls = @intCast(i + 1);
        }
    }
    var le: u32 = ls;
    while (le < text.len and text[le] != '\n') le += 1;
    const col: u32 = @intCast(chars.scan(text[ls..pos]) + 1);
    return .{ .line = line, .col = col, .byte = pos - ls, .line_start = ls, .line_end = le };
}

/// The script's `env` map, so `NO_COLOR` and `TERM` set by a script count.
pub var env_map: ?*const value.Map = null;

pub fn envText(name: []const u8) []const u8 {
    const m = env_map orelse return "";
    const v = m.get(name) orelse return "";
    return if (v == .str) v.str else "";
}

/// Diagnostics are colored only on a terminal, and never when `NO_COLOR` is
/// non-empty or `TERM` is `dumb`. Asked each time: standard error can be
/// redirected for one function call.
fn useColor() bool {
    return colorOn(2);
}

/// Color on file descriptor `fd`: a terminal, `NO_COLOR` empty, `TERM` not `dumb`.
pub fn colorOn(fd: i32) bool {
    return sys.isatty(fd) and envText("NO_COLOR").len == 0 and !std.mem.eql(u8, envText("TERM"), "dumb");
}

/// `text` in the SGR style `code`, when `fd` takes colors; else as it is.
pub fn styled(fd: i32, code: []const u8, text: []const u8) []const u8 {
    if (!colorOn(fd)) return text;
    return mem.print("\x1b[{s}m{s}\x1b[0m", .{ code, text });
}

const Paint = struct {
    on: bool,

    fn put(p: Paint, out: *std.ArrayList(u8), code: []const u8) void {
        if (p.on and code.len > 0) out.print(mem.gpa, "\x1b[{s}m", .{code}) catch {};
    }
    fn end(p: Paint, out: *std.ArrayList(u8)) void {
        p.put(out, "0");
    }
};

/// The SGR parameters for one of dksh's colors, as `DKSH_COLORS` has it.
pub fn colorOf(item: colors.Item) []const u8 {
    return terminfo.adapt(colors.of(envText("DKSH_COLORS"), item));
}

const bold = "1";
const dim = "2";

/// Append `text` so that no control character can reach the terminal: control
/// codes (also the C1 range) and bytes that are not UTF-8 are written as
/// escapes. Tabs stay; newlines stay when `keep_newlines`.
pub fn printable(out: *std.ArrayList(u8), text: []const u8, keep_newlines: bool) void {
    var i: usize = 0;
    while (i < text.len) {
        const c = text[i];
        const n = std.unicode.utf8ByteSequenceLength(c) catch 0;
        const cp: ?u21 = if (n > 0 and i + n <= text.len) (std.unicode.utf8Decode(text[i..][0..n]) catch null) else null;
        if (cp) |u| {
            if (u == '\n' and keep_newlines) {
                out.append(mem.gpa, '\n') catch {};
            } else if (u == '\n') {
                out.appendSlice(mem.gpa, "\\n") catch {};
            } else if (u == '\r') {
                out.appendSlice(mem.gpa, "\\r") catch {};
            } else if (u != '\t' and (u < 0x20 or (u >= 0x7f and u < 0xa0))) {
                out.print(mem.gpa, "\\x{x:0>2}", .{u}) catch {};
            } else out.appendSlice(mem.gpa, text[i..][0..n]) catch {};
            i += n;
        } else {
            out.print(mem.gpa, "\\x{x:0>2}", .{c}) catch {};
            i += 1;
        }
    }
}

/// Append one command argument, quoted so word boundaries are visible.
pub fn quoteArg(out: *std.ArrayList(u8), a: []const u8) void {
    var plain = a.len > 0;
    for (a) |c| {
        if (!(std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "_@%+=:,./-", c) != null)) plain = false;
    }
    if (plain) {
        out.appendSlice(mem.gpa, a) catch {};
        return;
    }
    out.append(mem.gpa, '\'') catch {};
    var it = std.mem.splitScalar(u8, a, '\'');
    var first = true;
    while (it.next()) |piece| {
        if (!first) out.appendSlice(mem.gpa, "'\\''") catch {};
        first = false;
        printable(out, piece, false);
    }
    out.append(mem.gpa, '\'') catch {};
}

fn digits(n: u32) usize {
    var d: usize = 1;
    var v = n;
    while (v >= 10) : (v /= 10) d += 1;
    return d;
}

fn spaces(w: *std.ArrayList(u8), n: usize) void {
    w.appendNTimes(mem.gpa, ' ', n) catch {};
}

/// Columns `text` takes once made printable, counting one per character.
fn columns(text: []const u8) usize {
    var tmp: std.ArrayList(u8) = .empty;
    printable(&tmp, text, false);
    var n: usize = 0;
    for (tmp.items) |c| {
        if (c & 0xc0 != 0x80) n += 1;
    }
    return n;
}

/// How wide a tab is when a source line is shown in an error: indentation written with
/// tabs (`dksh fmt` writes them) would otherwise take the terminal's width, 8.
pub const tab_width = 4;

/// Columns `text` takes as shown by `printTabbed`: a tab is `tab_width` columns.
fn tabbedColumns(text: []const u8) usize {
    var n: usize = 0;
    var chunks = std.mem.splitScalar(u8, text, '\t');
    var first = true;
    while (chunks.next()) |chunk| {
        if (!first) n += tab_width;
        first = false;
        n += columns(chunk);
    }
    return n;
}

/// `printable`, with every tab shown as `tab_width` spaces.
fn printTabbed(out: *std.ArrayList(u8), text: []const u8) void {
    var chunks = std.mem.splitScalar(u8, text, '\t');
    var first = true;
    while (chunks.next()) |chunk| {
        if (!first) spaces(out, tab_width);
        first = false;
        printable(out, chunk, false);
    }
}

/// Render a diagnostic in the format shown in SPEC 5.8.
pub fn render(severity: []const u8, message: []const u8, span: ast.Span) []u8 {
    return renderHint(severity, message, span, null, "");
}

/// `render` with an error code and a `help:` line.
pub fn renderHint(severity: []const u8, message: []const u8, span: ast.Span, code: ?[]const u8, hint: []const u8) []u8 {
    const f = get(span.file);
    const loc = locate(span);
    const paint: Paint = .{ .on = useColor() };
    const mark = colorOf(if (std.mem.eql(u8, severity, "warning")) .warning else .@"error");
    var out: std.ArrayList(u8) = .empty;
    const pad = digits(loc.line);
    paint.put(&out, mark);
    out.appendSlice(mem.gpa, severity) catch {};
    if (code) |c| out.print(mem.gpa, "[{s}]", .{c}) catch {};
    paint.end(&out);
    paint.put(&out, bold);
    out.appendSlice(mem.gpa, ": ") catch {};
    printable(&out, message, true);
    paint.end(&out);
    out.append(mem.gpa, '\n') catch {};
    spaces(&out, pad);
    paint.put(&out, colorOf(.location));
    out.appendSlice(mem.gpa, "--> ") catch {};
    paint.end(&out);
    printable(&out, f.name, false);
    out.print(mem.gpa, ":{d}:{d}\n", .{ loc.line, loc.col }) catch {};
    spaces(&out, pad + 1);
    paint.put(&out, colorOf(.location));
    out.appendSlice(mem.gpa, "|") catch {};
    paint.end(&out);
    out.append(mem.gpa, '\n') catch {};
    const line_text = f.text[loc.line_start..loc.line_end];
    paint.put(&out, colorOf(.location));
    out.print(mem.gpa, "{d} |", .{loc.line}) catch {};
    paint.end(&out);
    out.append(mem.gpa, ' ') catch {};
    printTabbed(&out, line_text);
    out.append(mem.gpa, '\n') catch {};
    spaces(&out, pad + 1);
    paint.put(&out, colorOf(.location));
    out.appendSlice(mem.gpa, "|") catch {};
    paint.end(&out);
    out.append(mem.gpa, ' ') catch {};
    const col0 = @min(loc.byte, line_text.len);
    // Pad under the line as printed: a tab is shown as `tab_width` spaces in both lines, so the
    // caret stays under the column whatever width the terminal gives a tab.
    spaces(&out, tabbedColumns(line_text[0..col0]));
    const end = @min(span.end, loc.line_end);
    const len = if (end > span.start) tabbedColumns(line_text[col0..@min(end - loc.line_start, line_text.len)]) else 1;
    paint.put(&out, mark);
    out.appendNTimes(mem.gpa, '^', @max(len, 1)) catch {};
    paint.end(&out);
    out.append(mem.gpa, '\n') catch {};
    if (hint.len > 0) {
        paint.put(&out, bold);
        out.appendSlice(mem.gpa, "help: ") catch {};
        paint.end(&out);
        printable(&out, hint, false);
        out.append(mem.gpa, '\n') catch {};
    }
    if (code) |c| {
        paint.put(&out, dim);
        out.print(mem.gpa, "more: dksh --explain {s}", .{c}) catch {};
        paint.end(&out);
        out.append(mem.gpa, '\n') catch {};
    }
    return out.items;
}

/// A failed command typed at the prompt: one line in the error color, then the
/// hint if there is one. No source box: the program has just said what it said.
pub fn renderShort(message: []const u8, hint: []const u8) []u8 {
    const paint: Paint = .{ .on = useColor() };
    var out: std.ArrayList(u8) = .empty;
    paint.put(&out, colorOf(.@"error"));
    printable(&out, message, true);
    paint.end(&out);
    out.append(mem.gpa, '\n') catch {};
    if (hint.len > 0) {
        paint.put(&out, bold);
        out.appendSlice(mem.gpa, "help: ") catch {};
        paint.end(&out);
        printable(&out, hint, false);
        out.append(mem.gpa, '\n') catch {};
    }
    return out.items;
}

// ---------------------------------------------------------------- call stack

/// One active call. Names are borrowed, so pushing a frame allocates nothing.
pub const Frame = struct {
    /// Function name ("" for an anonymous one), or the module's file name.
    name: []const u8,
    /// Class name for a method, else "".
    owner: []const u8 = "",
    /// Where it was called or imported from. `end == 0` means the shell did.
    call: ast.Span,
    module: bool = false,

    pub fn label(f: Frame) []const u8 {
        if (f.module) return mem.print("module {s}", .{std.fs.path.basename(f.name)});
        const name = if (f.name.len > 0) f.name else "fn";
        if (f.owner.len > 0) return mem.print("{s}.{s}()", .{ f.owner, name });
        return mem.print("{s}()", .{name});
    }
};

/// Frames shown at each end of a very deep stack.
const stack_head = 8;
const stack_tail = 4;
const stack_line_max = 60;

/// The calls under an error, innermost first. `frames` is outermost first.
pub fn renderStack(frames: []const Frame) []u8 {
    const paint: Paint = .{ .on = useColor() };
    var out: std.ArrayList(u8) = .empty;
    const cut = frames.len > stack_head + stack_tail + 1;
    var width: usize = 0;
    for (0..frames.len) |i| {
        if (cut and i >= stack_head and i < frames.len - stack_tail) continue;
        width = @max(width, @min(columns(frames[frames.len - 1 - i].label()), 32));
    }
    for (0..frames.len) |i| {
        if (cut and i >= stack_head and i < frames.len - stack_tail) {
            if (i == stack_head) {
                paint.put(&out, dim);
                out.print(mem.gpa, "  ... {d} more calls ...", .{frames.len - stack_head - stack_tail}) catch {};
                paint.end(&out);
                out.append(mem.gpa, '\n') catch {};
            }
            continue;
        }
        const f = frames[frames.len - 1 - i];
        const name = f.label();
        out.appendSlice(mem.gpa, "  in ") catch {};
        paint.put(&out, bold);
        printable(&out, name, false);
        paint.end(&out);
        if (f.call.end != 0) {
            const file = files.items[f.call.file];
            const loc = locate(f.call);
            spaces(&out, width -| columns(name));
            out.appendSlice(mem.gpa, if (f.module) "   imported at " else "   called at ") catch {};
            printable(&out, file.name, false);
            out.print(mem.gpa, ":{d}   ", .{loc.line}) catch {};
            var text = std.mem.trim(u8, file.text[loc.line_start..loc.line_end], " \t\r");
            var more = false;
            if (text.len > stack_line_max) {
                var n: usize = stack_line_max;
                while (n > 0 and text[n] & 0xc0 == 0x80) n -= 1;
                text = text[0..n];
                more = true;
            }
            paint.put(&out, dim);
            printable(&out, text, false);
            if (more) out.appendSlice(mem.gpa, "...") catch {};
            paint.end(&out);
        }
        out.append(mem.gpa, '\n') catch {};
    }
    return out.items;
}

test "a transient file is reused, so the file numbers do not run out" {
    const first = addTransient("<test-prompt>", "a");
    var i: usize = 0;
    while (i < 70000) : (i += 1) try std.testing.expectEqual(first, addTransient("<test-prompt>", "b"));
}
