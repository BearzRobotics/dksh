// SPDX-License-Identifier: GPL-2.0-or-later
//! `dksh config`: the few settings of the interactive shell, kept in
//! `~/.config/dksh/config.toml`. The command only edits that file; the shell
//! applies it when it starts, before the user's own dkshrc.dksh, so what is
//! written by hand there wins. A value already in effect writes nothing.

const std = @import("std");
const toml = @import("toml_zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const Interp = @import("interp.zig").Interp;
const editor = @import("editor.zig");

pub const Setting = struct {
    name: []const u8,
    default: []const u8,
    /// What it may be; none means any one line of text.
    choices: []const []const u8 = &.{},
    /// The variable that does it, if one does.
    env: []const u8 = "",
    about: []const u8,
};

const on_off = [_][]const u8{ "on", "off" };

pub const settings = [_]Setting{
    .{ .name = "prompt", .default = "full", .choices = &.{ "full", "dir" }, .about = "full: user@host and folder; dir: the folder only" },
    .{ .name = "color", .default = "on", .choices = &on_off, .env = "NO_COLOR", .about = "colors in the shell and the programs it starts" },
    .{ .name = "tables", .default = "on", .choices = &on_off, .env = "DKSH_TABLES", .about = "show ls, df and the like as tables" },
    .{ .name = "editor", .default = "", .env = "EDITOR", .about = "the editor programs open (EDITOR)" },
    .{ .name = "error-style", .default = "short", .choices = &.{ "short", "full" }, .env = "DKSH_ERROR_STYLE", .about = "how a failed command is reported at the prompt" },
    .{ .name = "complete-help", .default = "on", .choices = &on_off, .env = "DKSH_COMPLETE_HELP", .about = "Tab may run --help to learn a program's options" },
};

pub const usage =
    \\usage: dksh config list [--json]    every setting, its value and where it is from
    \\       dksh config get NAME
    \\       dksh config set NAME VALUE
    \\       dksh config reset NAME       back to the default
    \\       dksh config check [--fix]    look at every file dksh loads at start, run none of them;
    \\                                    --fix renames what moved (a .bak is kept) and takes away world-write
    \\       dksh config tui              a menu over all of these (needs a terminal)
    \\The file is $XDG_CONFIG_HOME/dksh/config.toml (~/.config/dksh/config.toml).
    \\What dkshrc.dksh sets wins over it. A new shell reads it.
    \\
;

fn find(name: []const u8) ?Setting {
    for (settings) |s| if (std.mem.eql(u8, s.name, name)) return s;
    return null;
}

fn off(v: []const u8) bool {
    for ([_][]const u8{ "off", "0", "no", "false" }) |w| if (std.mem.eql(u8, v, w)) return true;
    return false;
}

fn allowed(s: Setting, v: []const u8) bool {
    if (s.choices.len == 0) {
        for (v) |c| if (c < 0x20 or c == 0x7f) return false;
        return v.len > 0 and std.unicode.utf8ValidateSlice(v);
    }
    for (s.choices) |c| if (std.mem.eql(u8, c, v)) return true;
    return false;
}

const File = struct {
    text: []const u8 = "",
    /// The settings given, by index into `settings`.
    values: [settings.len]?[]const u8 = @splat(null),
};

/// A missing file has no settings. One that cannot be read or is not TOML is an
/// error, said in `why`: writing over it would lose it.
fn load(path: []const u8, why: *[]const u8) error{Unusable}!File {
    var file: File = .{};
    if (sys.kindOf(mem.gpa, path) == .none) return file;
    file.text = sys.readFile(mem.gpa, path) catch {
        why.* = mem.print("cannot read it: {s}", .{sys.errnoText()});
        return error.Unusable;
    };
    var diag: toml.Diagnostic = .{};
    const doc = toml.Document.parse(mem.gpa, file.text, .{}, &diag) catch {
        why.* = mem.print("line {d}, column {d}: {s}", .{ diag.line, diag.column, diag.message });
        return error.Unusable;
    };
    for (settings, 0..) |s, i| {
        const v = doc.root.entries.get(s.name) orelse continue;
        const text: []const u8 = switch (v) {
            .string => |t| mem.dupe(t),
            .boolean => |b| if (b) "on" else "off",
            else => "",
        };
        if (allowed(s, text)) file.values[i] = text else {
            why.* = mem.print("{s} has a value that is not allowed", .{s.name});
            return error.Unusable;
        }
    }
    return file;
}

/// What is wrong with the settings file at `path`, or null (also when it is not there). For `dksh config check`.
pub fn problem(path: []const u8) ?[]const u8 {
    var why: []const u8 = "";
    _ = load(path, &why) catch return why;
    return null;
}

fn quoted(v: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    out.append(mem.gpa, '"') catch {};
    for (v) |c| {
        if (c == '"' or c == '\\') out.append(mem.gpa, '\\') catch {};
        out.append(mem.gpa, c) catch {};
    }
    out.append(mem.gpa, '"') catch {};
    return out.items;
}

/// `text` with the line for `name` replaced by `line`, or removed when null.
/// Everything else stays, comments included. A new key goes before the first
/// `[section]`, so that it stays a key of the file itself.
fn edit(text: []const u8, name: []const u8, line: ?[]const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var done = false;
    var in_section = false;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| {
        if (it.index == null and l.len == 0) break;
        const t = std.mem.trimStart(u8, l, " \t");
        if (!in_section and t.len > 0 and t[0] == '[') {
            in_section = true;
            if (!done) if (line) |new| {
                out.print(mem.gpa, "{s}\n", .{new}) catch {};
                done = true;
            };
        }
        if (!in_section and std.mem.startsWith(u8, t, name)) {
            const rest = std.mem.trimStart(u8, t[name.len..], " \t");
            if (rest.len > 0 and rest[0] == '=') {
                if (line) |new| out.print(mem.gpa, "{s}\n", .{new}) catch {};
                done = true;
                continue;
            }
        }
        out.print(mem.gpa, "{s}\n", .{l}) catch {};
    }
    if (!done) if (line) |new| out.print(mem.gpa, "{s}\n", .{new}) catch {};
    return out.items;
}

fn directory(config_home: []const u8, home: []const u8) []const u8 {
    if (config_home.len > 0) return mem.print("{s}/dksh", .{config_home});
    return mem.print("{s}/.config/dksh", .{home});
}

fn getenv(environ: []const [*:0]const u8, name: []const u8) []const u8 {
    for (environ) |e| {
        const entry: []const u8 = std.mem.span(e);
        if (entry.len > name.len and entry[name.len] == '=' and std.mem.startsWith(u8, entry, name)) return entry[name.len + 1 ..];
    }
    return "";
}

const Effective = struct { value: []const u8, source: []const u8 };

fn effective(s: Setting, set: ?[]const u8, environ: []const [*:0]const u8) Effective {
    if (set) |v| return .{ .value = v, .source = "config.toml" };
    const e = if (s.env.len > 0) getenv(environ, s.env) else "";
    if (e.len > 0) {
        if (std.mem.eql(u8, s.name, "color")) return .{ .value = "off", .source = "environment" };
        if (s.choices.len == 0) return .{ .value = e, .source = "environment" };
        if (std.mem.eql(u8, s.name, "error-style")) {
            if (std.mem.eql(u8, e, "full")) return .{ .value = "full", .source = "environment" };
        } else if (off(e)) return .{ .value = "off", .source = "environment" };
    }
    return .{ .value = s.default, .source = "default" };
}

fn say(comptime fmt: []const u8, args: anytype) void {
    sys.write(2, mem.print("dksh config: " ++ fmt ++ "\n", args));
}

fn unknown(name: []const u8) u8 {
    var names: std.ArrayList(u8) = .empty;
    for (settings) |s| names.print(mem.gpa, " {s}", .{s.name}) catch {};
    say("there is no setting '{s}'; the settings are:{s}", .{ name, names.items });
    return 2;
}

fn save(dir: []const u8, path: []const u8, text: []const u8) u8 {
    var i: usize = 1;
    while (i <= dir.len) : (i += 1) {
        if (i == dir.len or dir[i] == '/') {
            const z = sys.dupeZ(mem.gpa, dir[0..i]) catch return 1;
            _ = @import("os.zig").linux.mkdir(z, 0o755);
        }
    }
    const fd = sys.open(mem.gpa, path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644) catch {
        say("cannot write {s}: {s}", .{ path, sys.errnoText() });
        return 1;
    };
    defer sys.close(fd);
    sys.writeAll(fd, text) catch {
        say("cannot write {s}: {s}", .{ path, sys.errnoText() });
        return 1;
    };
    return 0;
}

/// `dksh config ...`, all of it but `tui`, which is a script.
pub fn run(args: []const []const u8, environ: []const [*:0]const u8) u8 {
    const verb = if (args.len > 0) args[0] else "";
    if (std.mem.eql(u8, verb, "-h") or std.mem.eql(u8, verb, "--help")) {
        sys.write(1, usage);
        return 0;
    }
    const want: usize = if (std.mem.eql(u8, verb, "list"))
        (if (args.len == 2 and std.mem.eql(u8, args[1], "--json")) 2 else 1)
    else if (std.mem.eql(u8, verb, "get") or std.mem.eql(u8, verb, "reset"))
        2
    else if (std.mem.eql(u8, verb, "set"))
        3
    else
        0;
    if (want == 0 or args.len != want) {
        sys.write(2, usage);
        return 2;
    }
    const dir = directory(getenv(environ, "XDG_CONFIG_HOME"), getenv(environ, "HOME"));
    const path = mem.print("{s}/config.toml", .{dir});
    var why: []const u8 = "";
    const file = load(path, &why) catch {
        say("{s}: {s}\n  help: the file is left as it is; correct it by hand", .{ path, why });
        return 1;
    };
    if (std.mem.eql(u8, verb, "list")) {
        var out: std.ArrayList(u8) = .empty;
        const json = args.len == 2;
        if (json) out.append(mem.gpa, '[') catch {};
        for (settings, file.values, 0..) |s, set, i| {
            const e = effective(s, set, environ);
            if (json) {
                if (i > 0) out.append(mem.gpa, ',') catch {};
                out.print(mem.gpa, "{{\"name\":{s},\"value\":{s},\"source\":{s},\"about\":{s},\"choices\":[", .{ quoted(s.name), quoted(e.value), quoted(e.source), quoted(s.about) }) catch {};
                for (s.choices, 0..) |c, n| out.print(mem.gpa, "{s}{s}", .{ if (n > 0) "," else "", quoted(c) }) catch {};
                out.appendSlice(mem.gpa, "]}") catch {};
            } else out.print(mem.gpa, "{s: <14} {s: <10} {s}\n", .{ s.name, if (e.value.len > 0) e.value else "-", e.source }) catch {};
        }
        if (json) out.appendSlice(mem.gpa, "]\n") catch {};
        sys.write(1, out.items);
        return 0;
    }
    const name = args[1];
    const s = find(name) orelse return unknown(name);
    var index: usize = 0;
    while (!std.mem.eql(u8, settings[index].name, name)) index += 1;
    const now = file.values[index];
    if (std.mem.eql(u8, verb, "get")) {
        sys.write(1, mem.print("{s}\n", .{effective(s, now, environ).value}));
        return 0;
    }
    if (std.mem.eql(u8, verb, "reset")) {
        if (now == null) return 0;
        return save(dir, path, edit(file.text, name, null));
    }
    const v = args[2];
    if (!allowed(s, v)) {
        if (s.choices.len == 0) say("{s} takes one line of text", .{name}) else say("{s} is {s} or {s}, not '{s}'", .{ name, s.choices[0], s.choices[1], v });
        return 2;
    }
    if (std.mem.eql(u8, now orelse s.default, v)) return 0;
    return save(dir, path, edit(file.text, name, mem.print("{s} = {s}", .{ name, quoted(v) })));
}

// ------------------------------------------------------------- at startup

/// The `[keys]` table of the file: each key bound to the key whose work it does (`"ctrl-o" = "ctrl-k"`), as
/// `term.bind` does. One that is wrong is said and left out; the others stand.
fn applyKeys(path: []const u8, text: []const u8) void {
    if (text.len == 0) return;
    var diag: toml.Diagnostic = .{};
    const doc = toml.Document.parse(mem.gpa, text, .{}, &diag) catch return;
    const section = doc.root.entries.get("keys") orelse return;
    if (section != .table) {
        sys.write(2, mem.print("dksh: {s}: keys must be a table of \"key\" = \"key\" lines\n", .{path}));
        return;
    }
    for (section.table.entries.keys(), section.table.entries.values()) |k, v| {
        const from = editor.parseKey(k);
        const to = if (v == .string) editor.parseKey(v.string) else null;
        if (from == null or to == null or editor.isReserved(from.?)) {
            sys.write(2, mem.print("dksh: {s}: [keys] \"{s}\" is not used: both sides are keys such as \"ctrl-o\" or \"alt-f\", and Enter, Ctrl-C, Ctrl-D and Ctrl-Z stay as they are\n", .{ path, k }));
            continue;
        }
        editor.bindKey(from.?, to.?);
    }
}

/// The settings that are variables, applied before the startup files so that
/// those can follow them. Returns whether the folder-only prompt was asked for.
pub fn apply(ip: *Interp, config_dir: []const u8) bool {
    const path = mem.print("{s}/config.toml", .{config_dir});
    var why: []const u8 = "";
    const file = load(path, &why) catch {
        sys.write(2, mem.print("dksh: {s} is not used: {s}\n", .{ path, why }));
        return false;
    };
    applyKeys(path, file.text);
    var dir_prompt = false;
    for (settings, file.values) |s, set| {
        const v = set orelse continue;
        if (std.mem.eql(u8, s.name, "prompt")) {
            dir_prompt = std.mem.eql(u8, v, "dir");
        } else if (std.mem.eql(u8, s.name, "color")) {
            if (off(v)) ip.env_map.put("NO_COLOR", .{ .str = "1" });
        } else if (std.mem.eql(u8, s.name, "editor") or std.mem.eql(u8, s.name, "error-style") or off(v)) {
            ip.env_map.put(s.env, .{ .str = v });
        }
    }
    return dir_prompt;
}

test "editing keeps the rest of the file" {
    try std.testing.expectEqualStrings("# a\ncolor = \"off\"\n[x]\ny = 1\n", edit("# a\ncolor = \"on\"\n[x]\ny = 1\n", "color", "color = \"off\""));
    try std.testing.expectEqualStrings("tables = \"off\"\n[x]\n", edit("[x]\n", "tables", "tables = \"off\""));
    try std.testing.expectEqualStrings("# a\n", edit("# a\ncolor=\"off\"\n", "color", null));
}
