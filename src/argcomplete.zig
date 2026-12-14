// SPDX-License-Identifier: GPL-2.0-or-later
//! Completing a command's arguments: what dksh knows about a few common
//! commands, and the options and subcommands in a system program's `--help`.

const ast = @import("ast.zig");
const std = @import("std");
const linux = @import("os.zig").linux;
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const jobs = @import("jobs.zig");
const signals = @import("signals.zig");
const exec = @import("exec.zig");
const builtins = @import("builtins.zig");
const editor = @import("editor.zig");
const Interp = @import("interp.zig").Interp;

const Item = editor.Item;

/// One thing to offer. `shown` is what the list says when it is more than the
/// text typed in.
pub const Candidate = struct {
    text: []const u8,
    shown: ?[]const u8 = null,
    append: []const u8 = " ",
};

pub const Answer = struct {
    list: []const Candidate,
    /// File names when nothing here matches what is typed.
    files: bool = true,
};

const List = struct {
    items: std.ArrayList(Candidate) = .empty,
    word: []const u8,

    fn add(l: *List, c: Candidate) void {
        if (!std.mem.startsWith(u8, c.text, l.word)) return;
        l.items.append(mem.gpa, c) catch {};
    }
    fn name(l: *List, text: []const u8) void {
        l.add(.{ .text = text });
    }
};

fn envText(ip: *Interp, name: []const u8) []const u8 {
    const v = ip.env_map.get(name) orelse return "";
    return if (v == .str) v.str else "";
}

fn readText(path: []const u8) []const u8 {
    // /proc files have no size, so read until the end.
    const fd = sys.open(mem.gpa, path, .{ .CLOEXEC = true, .NONBLOCK = true }, 0) catch return "";
    defer sys.close(fd);
    var out: std.ArrayList(u8) = .empty;
    var buf: [4096]u8 = undefined;
    while (out.items.len < 1 << 20) {
        const n = sys.read(fd, &buf) catch break;
        if (n == 0) break;
        out.appendSlice(mem.gpa, buf[0..n]) catch break;
    }
    return out.items;
}

fn is(a: []const u8, list: []const []const u8) bool {
    for (list) |b| if (std.mem.eql(u8, a, b)) return true;
    return false;
}

// ----------------------------------------------------------- known commands

/// The words after the command that are not options.
fn operands(words: []const []const u8, with_value: []const []const u8) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var i: usize = 1;
    while (i < words.len) : (i += 1) {
        const w = words[i];
        if (w.len > 1 and w[0] == '-') {
            if (is(w, with_value)) i += 1;
            continue;
        }
        out.append(mem.gpa, w) catch {};
    }
    return out.items;
}

/// A path as `/proc/mounts` and fstab write it: a space is `\040`.
fn unmangle(s: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] == '\\' and i + 3 < s.len) {
            if (std.fmt.parseInt(u8, s[i + 1 .. i + 4], 8) catch null) |c| {
                out.append(mem.gpa, c) catch {};
                i += 3;
                continue;
            }
        }
        out.append(mem.gpa, s[i]) catch {};
    }
    return out.items;
}

fn mountTable(path: []const u8, l: *List, sources: bool, points: bool) void {
    var lines = std.mem.splitScalar(u8, readText(path), '\n');
    while (lines.next()) |line| {
        var f = std.mem.tokenizeAny(u8, line, " \t");
        const source = f.next() orelse continue;
        if (source[0] == '#') continue;
        const point = f.next() orelse continue;
        if (sources and (std.mem.startsWith(u8, source, "/") or std.mem.indexOfScalar(u8, source, '=') != null)) l.name(unmangle(source));
        if (points and point.len > 1 and point[0] == '/') l.name(unmangle(point));
    }
}

fn partitions(l: *List) void {
    var lines = std.mem.splitScalar(u8, readText("/proc/partitions"), '\n');
    _ = lines.next();
    while (lines.next()) |line| {
        var f = std.mem.tokenizeAny(u8, line, " \t");
        _ = f.next() orelse continue;
        _ = f.next() orelse continue;
        _ = f.next() orelse continue;
        const name = f.next() orelse continue;
        if (std.mem.startsWith(u8, name, "loop") or std.mem.startsWith(u8, name, "ram")) continue;
        l.name(mem.print("/dev/{s}", .{name}));
    }
}

fn mountArgs(words: []const []const u8, l: *List) ?Answer {
    const last = words[words.len - 1];
    if (is(last, &.{ "-t", "--types" })) {
        var lines = std.mem.splitScalar(u8, readText("/proc/filesystems"), '\n');
        while (lines.next()) |line| {
            var f = std.mem.tokenizeAny(u8, line, " \t");
            var name = f.next() orelse continue;
            if (std.mem.eql(u8, name, "nodev")) name = f.next() orelse continue;
            l.name(name);
        }
        return .{ .list = l.items.items, .files = false };
    }
    if (l.word.len > 0 and l.word[0] == '-') return null;
    if (operands(words, &.{ "-t", "--types", "-o", "--options", "-L", "-U" }).len > 0) return null; // the mount point: a directory
    partitions(l);
    mountTable("/etc/fstab", l, true, true);
    return .{ .list = l.items.items };
}

fn umountArgs(l: *List) ?Answer {
    if (l.word.len > 0 and l.word[0] == '-') return null;
    mountTable("/proc/self/mounts", l, true, true);
    return .{ .list = l.items.items };
}

fn processes(l: *List) void {
    const names = sys.listDir(mem.gpa, "/proc") catch return;
    const me = sys.getuid();
    for (names) |n| {
        if (n.len == 0 or !std.ascii.isDigit(n[0])) continue;
        var sx: linux.Statx = undefined;
        const z = sys.dupeZ(mem.gpa, mem.print("/proc/{s}", .{n})) catch continue;
        if (linux.errno(linux.statx(linux.AT.FDCWD, z.ptr, 0, .{ .UID = true }, &sx)) != .SUCCESS) continue;
        if (me != 0 and sx.uid != me) continue;
        const comm = std.mem.trimEnd(u8, readText(mem.print("/proc/{s}/comm", .{n})), "\n");
        // Typing digits finds a number; typing a name finds it too.
        if (std.mem.startsWith(u8, n, l.word) or (l.word.len > 0 and std.mem.startsWith(u8, comm, l.word))) {
            l.items.append(mem.gpa, .{ .text = mem.dupe(n), .shown = mem.print("{s} {s}", .{ n, comm }) }) catch {};
        }
    }
}

fn killArgs(l: *List) ?Answer {
    if (l.word.len > 0 and l.word[0] == '-') {
        for (signals.names) |s| l.name(mem.print("-{s}", .{s.name}));
        return .{ .list = l.items.items, .files = false };
    }
    if (l.word.len == 0 or l.word[0] == '%') {
        for (jobs.list()) |j| {
            const text = mem.print("%{d}", .{j.id});
            l.add(.{ .text = text, .shown = mem.print("{s} {s}", .{ text, j.command }) });
        }
    }
    if (l.word.len == 0 or l.word[0] != '%') processes(l);
    return .{ .list = l.items.items, .files = false };
}

/// The host names of ~/.ssh/config and ~/.ssh/known_hosts.
fn sshHosts(ip: *Interp) ?[]const []const u8 {
    const home = envText(ip, "HOME");
    if (home.len == 0) return null;
    var hosts: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, readText(mem.print("{s}/.ssh/config", .{home})), '\n');
    while (lines.next()) |line| {
        var f = std.mem.tokenizeAny(u8, line, " \t=");
        const key = f.next() orelse continue;
        if (!std.ascii.eqlIgnoreCase(key, "host")) continue;
        while (f.next()) |h| {
            if (std.mem.indexOfAny(u8, h, "*?!") == null) hosts.append(mem.gpa, h) catch {};
        }
    }
    lines = std.mem.splitScalar(u8, readText(mem.print("{s}/.ssh/known_hosts", .{home})), '\n');
    while (lines.next()) |line| {
        var f = std.mem.tokenizeAny(u8, line, " \t");
        const first = f.next() orelse continue;
        // Comments, markers and hashed names.
        if (first[0] == '#' or first[0] == '@' or first[0] == '|') continue;
        var names = std.mem.splitScalar(u8, first, ',');
        while (names.next()) |name| {
            var h = name;
            if (h.len > 0 and h[0] == '[') h = h[1 .. std.mem.indexOfScalar(u8, h, ']') orelse continue];
            if (h.len > 0 and std.mem.indexOfAny(u8, h, "*?!") == null) hosts.append(mem.gpa, h) catch {};
        }
    }
    return hosts.items;
}

fn sshArgs(ip: *Interp, words: []const []const u8, l: *List) ?Answer {
    if (l.word.len > 0 and l.word[0] == '-') return null;
    // After the host comes a command for the other machine.
    if (operands(words, &.{ "-i", "-p", "-o", "-l", "-F", "-J", "-L", "-R", "-D" }).len > 0) return null;
    const at = if (std.mem.indexOfScalar(u8, l.word, '@')) |i| i + 1 else 0;
    const user = l.word[0..at];
    const hosts = sshHosts(ip) orelse return null;
    for (hosts) |h| l.name(mem.print("{s}{s}", .{ user, h }));
    return .{ .list = l.items.items, .files = false };
}

/// The repository's directory, and the one its branches are in.
fn gitDir() ?[]const u8 {
    var dir: []const u8 = sys.getcwd(mem.gpa) catch return null;
    while (true) {
        const dot = mem.print("{s}/.git", .{if (dir.len == 1) "" else dir});
        switch (sys.kindOf(mem.gpa, dot)) {
            .dir => return dot,
            .file => {
                // A worktree or submodule: the file names the directory.
                const text = std.mem.trim(u8, readText(dot), " \r\n");
                if (!std.mem.startsWith(u8, text, "gitdir: ")) return null;
                var at = text["gitdir: ".len..];
                if (at.len == 0) return null;
                if (at[0] != '/') at = mem.print("{s}/{s}", .{ dir, at });
                const common = std.mem.trim(u8, readText(mem.print("{s}/commondir", .{at})), " \r\n");
                if (common.len == 0) return at;
                return if (common[0] == '/') common else mem.print("{s}/{s}", .{ at, common });
            },
            else => {},
        }
        dir = std.fs.path.dirname(dir) orelse return null;
    }
}

fn refsUnder(path: []const u8, prefix: []const u8, l: *List, depth: u8) void {
    const names = sys.listDir(mem.gpa, path) catch return;
    for (names) |n| {
        const full = mem.print("{s}/{s}", .{ path, n });
        const name = mem.print("{s}{s}", .{ prefix, n });
        if (sys.kindOf(mem.gpa, full) == .dir) {
            if (depth < 8) refsUnder(full, mem.print("{s}/", .{name}), l, depth + 1);
        } else if (!std.mem.eql(u8, n, "HEAD")) l.name(name);
    }
}

fn gitRefs(l: *List) void {
    const dir = gitDir() orelse return;
    for ([_][]const u8{ "heads", "tags", "remotes" }) |kind| refsUnder(mem.print("{s}/refs/{s}", .{ dir, kind }), "", l, 0);
    var lines = std.mem.splitScalar(u8, readText(mem.print("{s}/packed-refs", .{dir})), '\n');
    while (lines.next()) |line| {
        const at = std.mem.indexOf(u8, line, " refs/") orelse continue;
        var rest = line[at + " refs/".len ..];
        const slash = std.mem.indexOfScalar(u8, rest, '/') orelse continue;
        rest = rest[slash + 1 ..];
        if (!std.mem.endsWith(u8, rest, "/HEAD")) l.name(rest);
    }
}

const git_commands = [_][]const u8{
    "add",    "am",        "apply",    "archive", "bisect",   "blame", "branch",  "checkout", "cherry-pick", "clean", "clone",
    "commit", "config",    "describe", "diff",    "fetch",    "gc",    "grep",    "init",     "log",         "merge", "mv",
    "pull",   "push",      "rebase",   "reflog",  "remote",   "reset", "restore", "revert",   "rm",          "show",  "stash",
    "status", "submodule", "switch",   "tag",     "worktree",
};

fn gitArgs(words: []const []const u8, l: *List) ?Answer {
    if (l.word.len > 0 and l.word[0] == '-') return null;
    const ops = operands(words, &.{ "-C", "-c", "--git-dir", "--work-tree" });
    if (ops.len == 0) {
        for (git_commands) |c| l.name(c);
        return .{ .list = l.items.items };
    }
    if (is(ops[0], &.{ "checkout", "switch", "merge", "rebase", "branch", "diff", "log", "show", "reset", "cherry-pick", "push", "pull" })) {
        gitRefs(l);
        return .{ .list = l.items.items };
    }
    return null;
}

/// The units systemd knows, for `systemctl START<Tab>`.
fn unitNames(ip: *Interp, path: []const u8, user_mode: bool, l: *List) void {
    const user: []const u8 = if (user_mode) "--user" else "--system";
    for ([_][]const u8{ "list-units", "list-unit-files" }) |verb| {
        const out = capture(ip, &.{ path, user, verb, "--all", "--plain", "--no-legend", "--no-pager" }) orelse continue;
        var lines = std.mem.splitScalar(u8, out, '\n');
        while (lines.next()) |line| {
            var f = std.mem.tokenizeAny(u8, line, " \t");
            const unit = f.next() orelse continue;
            if (std.mem.indexOfScalar(u8, unit, '.') != null) l.name(unit);
        }
    }
}

fn systemctlArgs(ip: *Interp, words: []const []const u8, l: *List) ?Answer {
    if (l.word.len > 0 and l.word[0] == '-') return null;
    const ops = operands(words, &.{ "-H", "-M", "-t", "--type", "--state", "-p", "--property", "-n", "--lines", "-o", "--output", "-s", "--signal" });
    if (ops.len == 0) return null; // the commands, from --help
    if (!is(ops[0], &.{ "start", "stop", "restart", "reload", "try-restart", "reload-or-restart", "status", "show", "cat", "edit", "enable", "disable", "reenable", "mask", "unmask", "is-active", "is-enabled", "is-failed", "kill", "reset-failed", "list-dependencies" })) return null;
    const path = findProgram(ip, "systemctl") orelse return null;
    if (!trusted(path)) return null;
    unitNames(ip, path, is("--user", words), l);
    return .{ .list = l.items.items, .files = false };
}

// ------------------------------------------------------------ completion files
// A completion file describes one command: its options, subcommands and what each takes. dksh ships a few
// (src/completions/NAME.json); share/dksh/completions/NAME.json in XDG_DATA_HOME and XDG_DATA_DIRS comes first.
//
//   {"options": [{"names": ["-C"], "value": "dir", "help": "run as if started in DIR"}],
//    "subcommands": {"checkout": {"help": "switch branches", "args": "branch", "options": [...]}},
//    "args": "file"}
//
// "value" and "args" are a kind (file dir user group host signal job pid env device mountpoint filesystem unit branch
// iface none), a list of fixed words, or {"run": ["program", "arg"...], "field": N} (the Nth column of what a program
// in a system directory prints, under the same rule as --help). "positional" is a list of kinds, one per position, the
// last one repeating, for a command whose arguments differ.
// A file that is not valid is ignored; nothing is printed while a line is being edited.
const shipped_specs = [_][2][]const u8{
    .{ "apk", @embedFile("completions/apk.json") },
    .{ "chgrp", @embedFile("completions/chgrp.json") },
    .{ "chown", @embedFile("completions/chown.json") },
    .{ "ffmpeg", @embedFile("completions/ffmpeg.json") },
    .{ "git", @embedFile("completions/git.json") },
    .{ "ip", @embedFile("completions/ip.json") },
    .{ "journalctl", @embedFile("completions/journalctl.json") },
    .{ "ssh", @embedFile("completions/ssh.json") },
    .{ "su", @embedFile("completions/su.json") },
    .{ "systemctl", @embedFile("completions/systemctl.json") },
};

const Map = value.Map;
const value = @import("value.zig");
const json = @import("json.zig");
const structured = @import("structured.zig");

fn specFor(ip: *Interp, name: []const u8) ?*const Map {
    if (name.len == 0 or std.mem.indexOfScalar(u8, name, '/') != null) return null;
    for (structured.dataDirs(ip)) |dir| {
        const text = readText(mem.print("{s}/dksh/completions/{s}.json", .{ dir, name }));
        if (text.len == 0) continue;
        if (parseSpec(text)) |m| return m;
    }
    for (shipped_specs) |s| if (std.mem.eql(u8, s[0], name)) return parseSpec(s[1]);
    return null;
}

fn parseSpec(text: []const u8) ?*const Map {
    var failure: json.Failure = undefined;
    const doc = json.parse(text, &failure) orelse return null;
    return if (doc == .map) doc.map else null;
}

fn strOf(m: *const Map, key: []const u8) []const u8 {
    const v = m.get(key) orelse return "";
    return if (v == .str) v.str else "";
}

fn itemsOf(v: ?value.Value) []const value.Value {
    const a = v orelse return &.{};
    return if (a == .array) a.array.items.items else &.{};
}

const Opt = struct { kind: ?value.Value };

/// The option of one of the nodes (deepest first) that has this name.
fn findOption(chain: []const *const Map, name: []const u8) ?Opt {
    var d = chain.len;
    while (d > 0) {
        d -= 1;
        for (itemsOf(chain[d].get("options"))) |o| {
            if (o != .map) continue;
            for (itemsOf(o.map.get("names"))) |n| {
                if (n == .str and std.mem.eql(u8, n.str, name)) return .{ .kind = o.map.get("value") };
            }
        }
    }
    return null;
}

fn withHelp(text: []const u8, help: []const u8) ?[]const u8 {
    return if (help.len > 0) mem.print("{s}  {s}", .{ text, help }) else null;
}

/// Adds what a kind of argument stands for. Returns whether file names fit too.
fn addKind(ip: *Interp, kind: value.Value, l: *List) bool {
    switch (kind) {
        .array => {
            for (kind.array.items.items) |w| if (w == .str) l.name(w.str);
            return false;
        },
        .map => {
            const argv_v = kind.map.get("run") orelse return false;
            const items = itemsOf(argv_v);
            if (items.len == 0 or items[0] != .str) return false;
            const prog = findProgram(ip, items[0].str) orelse return false;
            if (!trusted(prog) or acts(std.fs.path.basename(prog))) return false;
            var argv: std.ArrayList([]const u8) = .empty;
            argv.append(mem.gpa, prog) catch return false;
            for (items[1..]) |a| if (a == .str) argv.append(mem.gpa, a.str) catch return false;
            const out = capture(ip, argv.items) orelse return false;
            const field: usize = if (kind.map.get("field")) |f| (if (f == .int and f.int >= 0) @intCast(f.int) else 0) else 0;
            var lines = std.mem.splitScalar(u8, out, '\n');
            while (lines.next()) |line| {
                var f = std.mem.tokenizeAny(u8, line, " \t");
                var k: usize = 0;
                while (k < field) : (k += 1) _ = f.next() orelse break;
                if (f.next()) |w| l.name(w);
            }
            return false;
        },
        .str => |s| {
            if (is(s, &.{ "file", "dir" })) return true;
            if (std.mem.eql(u8, s, "user") or std.mem.eql(u8, s, "group")) {
                var lines = std.mem.splitScalar(u8, readText(if (s[0] == 'u') "/etc/passwd" else "/etc/group"), '\n');
                while (lines.next()) |line| {
                    const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
                    if (colon > 0 and line[0] != '#') l.name(line[0..colon]);
                }
            } else if (std.mem.eql(u8, s, "host")) {
                // user@host: the part up to the @ stays as typed.
                const prefix = if (std.mem.indexOfScalar(u8, l.word, '@')) |i| l.word[0 .. i + 1] else "";
                for (sshHosts(ip) orelse &.{}) |h| l.name(mem.print("{s}{s}", .{ prefix, h }));
            } else if (std.mem.eql(u8, s, "signal")) {
                for (signals.names) |n| l.name(n.name);
            } else if (std.mem.eql(u8, s, "job")) {
                for (jobs.list()) |j| l.add(.{ .text = mem.print("%{d}", .{j.id}), .shown = mem.print("%{d} {s}", .{ j.id, j.command }) });
            } else if (std.mem.eql(u8, s, "pid")) {
                processes(l);
            } else if (std.mem.eql(u8, s, "env")) {
                for (ip.env_map.m.keys()) |k| l.name(k);
            } else if (std.mem.eql(u8, s, "device")) {
                partitions(l);
            } else if (std.mem.eql(u8, s, "mountpoint")) {
                mountTable("/proc/self/mounts", l, false, true);
            } else if (std.mem.eql(u8, s, "filesystem")) {
                var lines = std.mem.splitScalar(u8, readText("/proc/filesystems"), '\n');
                while (lines.next()) |line| {
                    var f = std.mem.tokenizeAny(u8, line, " \t");
                    var name = f.next() orelse continue;
                    if (std.mem.eql(u8, name, "nodev")) name = f.next() orelse continue;
                    l.name(name);
                }
            } else if (std.mem.eql(u8, s, "iface")) {
                for (sys.listDir(mem.gpa, "/sys/class/net") catch &.{}) |n| l.name(n);
            } else if (std.mem.eql(u8, s, "unit")) {
                const path = findProgram(ip, "systemctl") orelse return false;
                if (trusted(path)) unitNames(ip, path, false, l);
            } else if (std.mem.eql(u8, s, "branch")) {
                gitRefs(l);
            }
            return false;
        },
        else => return false,
    }
}

/// The kind the positional argument number `at` takes: "positional" is one kind per position (the last repeats),
/// "args" one kind (a name, a list of fixed words or a run) for all of them.
fn argKind(node: *const Map, at: usize) ?value.Value {
    if (node.get("positional")) |p| {
        const items = itemsOf(p);
        if (items.len == 0) return null;
        return items[@min(at, items.len - 1)];
    }
    return node.get("args");
}

fn fromSpec(ip: *Interp, words: []const []const u8, l: *List) ?Answer {
    const spec = specFor(ip, std.fs.path.basename(words[0])) orelse return null;
    var chain: [8]*const Map = undefined;
    chain[0] = spec;
    var depth: usize = 1;
    var positional: usize = 0;
    var pending: ?value.Value = null;
    var after_dashes = false;
    for (words[1..]) |w| {
        if (pending != null) {
            pending = null;
            continue;
        }
        if (!after_dashes and std.mem.eql(u8, w, "--")) {
            after_dashes = true;
            continue;
        }
        if (!after_dashes and w.len > 1 and w[0] == '-') {
            if (findOption(chain[0..depth], w)) |o| {
                if (o.kind) |k| if (std.mem.indexOfScalar(u8, w, '=') == null) {
                    pending = k;
                };
            }
            continue;
        }
        if (positional == 0 and depth < chain.len) {
            if (chain[depth - 1].get("subcommands")) |subs| if (subs == .map) if (subs.map.get(w)) |s| if (s == .map) {
                chain[depth] = s.map;
                depth += 1;
                continue;
            };
        }
        positional += 1;
    }
    const word = l.word;
    const node = chain[depth - 1];
    if (pending) |kind| {
        const files = addKind(ip, kind, l);
        return .{ .list = l.items.items, .files = files };
    }
    if (word.len > 0 and word[0] == '-' and !after_dashes) {
        // --name=VALUE: the value of that option, with the text before it kept.
        if (std.mem.indexOfScalar(u8, word, '=')) |eq| {
            const o = findOption(chain[0..depth], word[0..eq]) orelse return .{ .list = &.{}, .files = false };
            const kind = o.kind orelse return .{ .list = &.{}, .files = false };
            var inner: List = .{ .word = word[eq + 1 ..] };
            const files = addKind(ip, kind, &inner);
            for (inner.items.items) |c| l.add(.{ .text = mem.print("{s}{s}", .{ word[0 .. eq + 1], c.text }), .shown = c.shown, .append = c.append });
            return .{ .list = l.items.items, .files = files };
        }
        var d = depth;
        while (d > 0) {
            d -= 1;
            for (itemsOf(chain[d].get("options"))) |o| {
                if (o != .map) continue;
                const help = strOf(o.map, "help");
                const takes = o.map.get("value") != null;
                for (itemsOf(o.map.get("names"))) |n| {
                    if (n != .str) continue;
                    const long = std.mem.startsWith(u8, n.str, "--");
                    l.add(.{ .text = n.str, .shown = withHelp(n.str, help), .append = if (takes and long) "=" else " " });
                }
            }
        }
        // Nothing listed for this command: --help may know.
        if (l.items.items.len == 0) return null;
        return .{ .list = l.items.items, .files = false };
    }
    var files = false;
    var offered = false;
    if (positional == 0) {
        if (node.get("subcommands")) |subs| if (subs == .map) {
            for (subs.map.m.keys(), subs.map.m.values()) |k, v| {
                offered = true;
                l.add(.{ .text = k, .shown = withHelp(k, if (v == .map) strOf(v.map, "help") else "") });
            }
        };
    }
    if (argKind(node, positional)) |kind| {
        offered = true;
        if (addKind(ip, kind, l)) files = true;
    }
    // A file that says nothing about this place leaves it to the other ways (the hand-written ones, --help, file names).
    if (!offered) return null;
    return .{ .list = l.items.items, .files = files };
}

/// complete.kind(kind, word = ""): the things a kind of argument stands for that start with `word`, the same kinds a
/// completion file uses, for a script's own `complete_NAME` function.
pub fn completeKind(ip: *Interp, args: []const value.Value, span: ast.Span) value.Error!value.Value {
    if (args[0] != .str) return ip.raise(span, "complete.kind() takes the name of a kind: {s}", .{kind_names});
    const kind = args[0].str;
    const word: []const u8 = if (args.len > 1) (if (args[1] == .str) args[1].str else return ip.raise(span, "complete.kind() takes the word typed so far as a string", .{})) else "";
    const out = value.Value.newArray();
    var l: List = .{ .word = word };
    if (is(kind, &.{ "file", "dir" })) {
        // Entries of the directory the word names, a directory with a trailing slash.
        const slash = std.mem.lastIndexOfScalar(u8, word, '/');
        const dir_part: []const u8 = if (slash) |i| word[0 .. i + 1] else "";
        const base = word[dir_part.len..];
        const listed = sys.listDir(mem.gpa, if (dir_part.len == 0) "." else dir_part) catch &.{};
        const names = mem.gpa.dupe([]u8, listed) catch @panic("out of memory");
        std.mem.sort([]u8, names, {}, struct {
            fn less(_: void, a: []u8, b: []u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.less);
        for (names) |n| {
            if (!std.mem.startsWith(u8, n, base)) continue;
            if (n.len > 0 and n[0] == '.' and base.len == 0) continue;
            const full = mem.print("{s}{s}", .{ dir_part, n });
            const is_dir = sys.kindOf(mem.gpa, if (full.len == 0) "." else full) == .dir;
            if (kind[0] == 'd' and !is_dir) continue;
            out.items.append(mem.gpa, .{ .str = if (is_dir) mem.print("{s}/", .{full}) else full }) catch @panic("out of memory");
        }
        return .{ .array = out };
    }
    var known = false;
    for (kinds) |k| if (std.mem.eql(u8, k, kind)) {
        known = true;
    };
    if (!known) return ip.raise(span, "complete.kind() does not know the kind `{s}`; the kinds are {s}", .{ kind, kind_names });
    _ = addKind(ip, .{ .str = kind }, &l);
    for (l.items.items) |c| out.items.append(mem.gpa, .{ .str = c.text }) catch @panic("out of memory");
    return .{ .array = out };
}

const kinds = [_][]const u8{ "file", "dir", "user", "group", "host", "signal", "job", "pid", "env", "device", "mountpoint", "filesystem", "unit", "branch", "iface", "none" };
const kind_names = "file, dir, user, group, host, signal, job, pid, env, device, mountpoint, filesystem, unit, branch, iface, none";

// ------------------------------------------------------------ running a program

fn findProgram(ip: *Interp, name: []const u8) ?[]const u8 {
    if (std.mem.indexOfScalar(u8, name, '/') != null) return if (name[0] == '/' and sys.isExecutable(mem.gpa, name)) name else null;
    var dirs = std.mem.splitScalar(u8, envText(ip, "PATH"), ':');
    while (dirs.next()) |dir| {
        if (dir.len == 0 or dir[0] != '/') continue;
        const full = mem.print("{s}/{s}", .{ dir, name });
        if (sys.kindOf(mem.gpa, full) == .file and sys.isExecutable(mem.gpa, full)) return full;
    }
    return null;
}

const system_dirs = [_][]const u8{ "/usr/bin", "/bin", "/usr/sbin", "/sbin", "/usr/local/bin", "/usr/local/sbin" };

/// Owned by root and writable by nobody else.
fn rootOnly(path: []const u8) bool {
    const z = sys.dupeZ(mem.gpa, path) catch return false;
    var sx: linux.Statx = undefined;
    if (linux.errno(linux.statx(linux.AT.FDCWD, z.ptr, 0, .{ .UID = true, .MODE = true, .GID = true }, &sx)) != .SUCCESS) return false;
    if (sx.uid != 0 or sx.mode & 0o002 != 0) return false;
    return sx.mode & 0o020 == 0 or sx.gid == 0;
}

/// Whether dksh may run this program without being asked to.
fn trusted(path: []const u8) bool {
    const dir = std.fs.path.dirname(path) orelse return false;
    return is(dir, &system_dirs) and rootOnly(dir) and rootOnly(path);
}

/// Programs that may act whatever they are given.
fn acts(name: []const u8) bool {
    if (std.mem.startsWith(u8, name, "mkfs") or std.mem.startsWith(u8, name, "fsck")) return true;
    return is(name, &.{ "shutdown", "reboot", "halt", "poweroff", "init", "telinit", "killall5", "sulogin", "runlevel", "switch_root", "pivot_root", "ctrlaltdel", "fastboot", "fasthalt", "mke2fs", "mkswap", "swapon", "swapoff", "wall" });
}

/// A compiled program, or a script known to answer `--help` and no more. Any
/// other script might ignore the option and do its work.
fn answersHelp(path: []const u8) bool {
    const name = std.fs.path.basename(path);
    if (acts(name)) return false;
    if (is(name, &.{ "pip", "pip3", "npm" })) return true;
    const fd = sys.open(mem.gpa, path, .{ .CLOEXEC = true }, 0) catch return false;
    defer sys.close(fd);
    var magic: [4]u8 = undefined;
    const n = sys.read(fd, &magic) catch return false;
    return n == 4 and std.mem.eql(u8, &magic, "\x7fELF");
}

/// What a program writes, run apart from the terminal: no input, no display,
/// a second at most and a megabyte at most.
fn capture(ip: *Interp, argv: []const []const u8) ?[]const u8 {
    const out = sys.memoryFile() catch return null;
    defer sys.close(out);
    const args = mem.gpa.allocSentinel(?[*:0]const u8, argv.len, null) catch return null;
    for (argv, 0..) |a, i| args[i] = (sys.dupeZ(mem.gpa, a) catch return null).ptr;
    const path = sys.dupeZ(mem.gpa, argv[0]) catch return null;
    var env: std.ArrayList(?[*:0]const u8) = .empty;
    const all = exec.buildEnvp(ip);
    var i: usize = 0;
    while (all[i]) |entry| : (i += 1) {
        const text = std.mem.span(entry);
        if (std.mem.startsWith(u8, text, "DISPLAY=") or std.mem.startsWith(u8, text, "WAYLAND_DISPLAY=")) continue;
        env.append(mem.gpa, entry) catch return null;
    }
    env.append(mem.gpa, null) catch return null;
    const pid = sys.fork() catch return null;
    if (pid == 0) {
        jobs.resetSignals();
        // No terminal to ask anything on.
        _ = linux.setsid();
        const nul = sys.open(mem.gpa, "/dev/null", .{ .ACCMODE = .RDWR }, 0) catch sys.exit(127);
        sys.dup2(nul, 0) catch sys.exit(127);
        sys.dup2(out, 1) catch sys.exit(127);
        sys.dup2(out, 2) catch sys.exit(127);
        _ = linux.chdir("/");
        const limit: linux.rlimit = .{ .cur = 1 << 20, .max = 1 << 20 };
        _ = linux.setrlimit(.FSIZE, &limit);
        _ = sys.execve(path, args.ptr, @ptrCast(env.items.ptr));
        sys.exit(127);
    }
    var waited: u32 = 0;
    while (true) : (waited += 5) {
        const r = sys.waitpid(pid, linux.W.NOHANG) catch break;
        if (r.pid == pid) break;
        if (waited >= 1000) {
            _ = linux.kill(-pid, .KILL);
            _ = linux.kill(pid, .KILL);
            _ = sys.waitpid(pid, 0) catch {};
            return null;
        }
        const ts: linux.timespec = .{ .sec = 0, .nsec = 5 * std.time.ns_per_ms };
        _ = linux.nanosleep(&ts, null);
    }
    sys.rewind(out);
    return sys.readAll(mem.gpa, out) catch null;
}

// ------------------------------------------------------------------ --help

const Help = struct {
    options: []const Candidate,
    commands: []const Candidate,
};

const Cached = struct { key: []const u8, help: Help };
var cache: std.ArrayList(Cached) = .empty;

fn isNameByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '-' or c == '_';
}

fn addOnce(list: *std.ArrayList(Candidate), c: Candidate) void {
    for (list.items) |have| if (std.mem.eql(u8, have.text, c.text)) return;
    if (list.items.len < 2000) list.append(mem.gpa, c) catch {};
}

/// The options at the start of a line such as `  -a, --all=WHEN   text`.
fn optionsIn(line: []const u8, out: *std.ArrayList(Candidate)) void {
    var rest = std.mem.trimStart(u8, line, " \t");
    while (rest.len > 1 and rest[0] == '-') {
        var n: usize = 1;
        while (n < rest.len and isNameByte(rest[n])) n += 1;
        if (n == 1 or (n == 2 and rest[1] == '-')) return;
        const takes = n < rest.len and rest[n] == '=';
        addOnce(out, .{ .text = rest[0..n], .append = if (takes) "=" else " " });
        // Skip its value, up to the next option of the same line.
        var i = n;
        while (i < rest.len and rest[i] != ',' and rest[i] != '|') {
            if (rest[i] == ' ' and i + 1 < rest.len and (rest[i + 1] == ' ' or rest[i + 1] == '-')) break;
            if (rest[i] == '\t') break;
            i += 1;
        }
        if (i >= rest.len) return;
        if (rest[i] == ',' or rest[i] == '|') {
            rest = std.mem.trimStart(u8, rest[i + 1 ..], " ");
        } else if (rest[i] == ' ' and i + 1 < rest.len and rest[i + 1] == '-') {
            rest = rest[i + 1 ..];
        } else return;
    }
}

/// Options from any line that starts with one; commands from the lines under
/// a heading that says "command".
fn parseHelp(text: []const u8) Help {
    var options: std.ArrayList(Candidate) = .empty;
    var commands: std.ArrayList(Candidate) = .empty;
    var in_commands = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, " \r\t");
        if (line.len == 0) continue;
        const indented = line[0] == ' ' or line[0] == '\t';
        const t = std.mem.trimStart(u8, line, " \t");
        if (t[0] == '-') {
            optionsIn(t, &options);
            continue;
        }
        const heading = std.ascii.findIgnoreCase(t, "command") != null and (std.mem.endsWith(u8, t, ":") or (!indented and t.len < 40));
        if (heading) {
            in_commands = std.mem.indexOfScalar(u8, t, '[') == null;
            continue;
        }
        if (!indented) {
            // Another heading ends the list.
            in_commands = false;
            continue;
        }
        if (!in_commands or !std.ascii.isLower(t[0])) continue;
        // A continuation of a description is indented far more.
        if (line.len - t.len > 8) continue;
        var n: usize = 0;
        while (n < t.len and isNameByte(t[n])) n += 1;
        var after = n;
        if (after < t.len and (t[after] == '*' or t[after] == ',' or t[after] == ':')) after += 1;
        if (n > 1 and (after == t.len or t[after] == ' ' or t[after] == '\t')) addOnce(&commands, .{ .text = t[0..n] });
    }
    return .{ .options = options.items, .commands = commands.items };
}

/// Null when the program is not one to run, or it is turned off.
fn helpOf(ip: *Interp, name: []const u8) ?Help {
    const setting = envText(ip, "DKSH_COMPLETE_HELP");
    if (is(setting, &.{ "off", "0", "no", "false" })) return null;
    const path = findProgram(ip, name) orelse return null;
    if (!trusted(path)) return null;
    const z = sys.dupeZ(mem.gpa, path) catch return null;
    var sx: linux.Statx = undefined;
    if (linux.errno(linux.statx(linux.AT.FDCWD, z.ptr, 0, .{ .MTIME = true, .SIZE = true }, &sx)) != .SUCCESS) return null;
    const key = mem.print("{s} {d}.{d} {d}", .{ path, sx.mtime.sec, sx.mtime.nsec, sx.size });
    for (cache.items) |c| if (std.mem.eql(u8, c.key, key)) return c.help;
    const empty: Help = .{ .options = &.{}, .commands = &.{} };
    const help = if (!answersHelp(path)) empty else if (capture(ip, &.{ path, "--help" })) |text| parseHelp(text) else empty;
    cache.append(mem.gpa, .{ .key = key, .help = help }) catch {};
    return help;
}

// ---------------------------------------------------------------- builtins

/// The options of a builtin, read from its usage line in the help data: `cd -<Tab>`
/// offers `-L -P -e --help`.
fn builtinOptions(name: []const u8, l: *List) bool {
    const usage = builtins.usageOf(name);
    if (!builtins.isCommandName(name) or usage.len == name.len) return false;
    var i: usize = 0;
    while (i < usage.len) : (i += 1) {
        if (usage[i] != '-' and usage[i] != '+') continue;
        if (i > 0 and (std.ascii.isAlphanumeric(usage[i - 1]) or usage[i - 1] == '-')) continue;
        const sign = usage[i];
        var j = i + 1;
        const long = j < usage.len and usage[j] == '-';
        if (long) j += 1;
        const start = j;
        while (j < usage.len and (std.ascii.isAlphabetic(usage[j]) or (long and usage[j] == '-'))) j += 1;
        const run = usage[start..j];
        i = j;
        if (run.len == 0 or sign == '+') continue;
        if (long) {
            l.add(.{ .text = mem.print("--{s}", .{run}) });
        } else if (run.len > 2 and std.ascii.isUpper(run[1])) {
            continue; // a placeholder such as -SIGNAL
        } else for (run) |c| l.add(.{ .text = mem.print("-{c}", .{c}) });
    }
    l.add(.{ .text = "--help" });
    return true;
}

// ---------------------------------------------------------------- the answer

/// `dksh config`: its verbs, the names of the settings, and what one may be.
fn configArgs(words: []const []const u8, l: *List) ?Answer {
    const config = @import("config.zig");
    if (words.len == 2) {
        for ([_][]const u8{ "list", "get", "set", "reset", "tui" }) |v| l.name(v);
    } else if (words.len == 3 and is(words[2], &.{ "get", "set", "reset" })) {
        for (config.settings) |s| l.add(.{ .text = s.name });
    } else if (words.len == 4 and std.mem.eql(u8, words[2], "set")) {
        for (config.settings) |s| if (std.mem.eql(u8, s.name, words[3])) for (s.choices) |c| l.name(c);
    }
    return .{ .list = l.items.items, .files = false };
}

/// What to offer for `word`, after `words` (the command and what was typed
/// since). Null when only file names make sense.
pub fn arguments(ip: *Interp, all_words: []const []const u8, word: []const u8) ?Answer {
    var words = all_words;
    // The command that sudo and friends will run.
    while (words.len > 1 and is(std.fs.path.basename(words[0]), &.{ "sudo", "doas", "nohup", "command", "exec" })) {
        words = words[1..];
        while (words.len > 1 and words[0].len > 0 and words[0][0] == '-') words = words[1..];
    }
    if (words.len == 0) return null;
    // A script's own function of this name takes other arguments.
    if (ip.globals.lookup(words[0])) |slot| if (slot.value == .func) {
        // A bool parameter takes true or false: the next positional one, or the
        // value of a flag just typed. Otherwise file names.
        if (word.len == 0 or word[0] != '-') {
            const params = slot.value.func.decl.params;
            var want: ?ast.Param = null;
            const prev = if (all_words.len > 1) all_words[all_words.len - 1] else "";
            if (prev.len > 1 and prev[0] == '-') {
                const bare = std.mem.trimStart(u8, prev, "-");
                for (params) |p| if (p.flag and (std.mem.eql(u8, bare, p.name) or std.mem.eql(u8, bare, Interp.kebabOf(p.name)))) {
                    want = p;
                };
            } else {
                var at: usize = 0;
                for (all_words[1..]) |w| {
                    if (w.len > 0 and w[0] == '-') continue;
                    at += 1;
                }
                var seen: usize = 0;
                for (params) |p| {
                    if (p.flag or p.rest) continue;
                    if (seen == at) want = p;
                    seen += 1;
                }
            }
            if (want) |w| if (w.ty == .bool and !(w.flag and w.default == null)) {
                var bl: List = .{ .word = word };
                bl.name("true");
                bl.name("false");
                return .{ .list = bl.items.items, .files = false };
            };
            return null;
        }
        var fl: List = .{ .word = word };
        for (slot.value.func.decl.params) |p| {
            if (!p.flag) continue;
            const text = if (p.name.len == 1) mem.print("-{s}", .{p.name}) else mem.print("--{s}", .{Interp.kebabOf(p.name)});
            fl.add(.{ .text = text, .shown = if (p.doc.len > 0) mem.print("{s}  {s}", .{ text, p.doc }) else null, .append = if (p.default == null) " " else " " });
        }
        if (fl.items.items.len == 0) return null;
        return .{ .list = fl.items.items, .files = false };
    };
    const name = std.fs.path.basename(words[0]);
    var l: List = .{ .word = word };
    // A completion file, if there is one, speaks for the command.
    if (fromSpec(ip, words, &l)) |answer| return answer;
    if (word.len > 0 and word[0] == '-' and words.len == 1 and !std.mem.eql(u8, name, "kill") and builtinOptions(name, &l)) {
        if (l.items.items.len > 0) return .{ .list = l.items.items, .files = false };
    }
    const known: ?Answer = if (std.mem.eql(u8, name, "mount"))
        mountArgs(words, &l)
    else if (std.mem.eql(u8, name, "umount"))
        umountArgs(&l)
    else if (std.mem.eql(u8, name, "kill"))
        killArgs(&l)
    else if (std.mem.eql(u8, name, "ssh"))
        sshArgs(ip, words, &l)
    else if (std.mem.eql(u8, name, "git"))
        gitArgs(words, &l)
    else if (std.mem.eql(u8, name, "systemctl"))
        systemctlArgs(ip, words, &l)
    else if (std.mem.eql(u8, name, "dksh") and words.len > 1 and std.mem.eql(u8, words[1], "config"))
        configArgs(words, &l)
    else
        null;
    if (known) |k| return k;

    // A path is a path.
    if (std.mem.indexOfScalar(u8, word, '/') != null) return null;
    const option = word.len > 0 and word[0] == '-';
    if (!option and words.len != 1) return null;
    const help = helpOf(ip, words[0]) orelse return null;
    for (if (option) help.options else help.commands) |c| l.add(c);
    if (l.items.items.len == 0) return null;
    return .{ .list = l.items.items, .files = !option };
}

test "options and commands in --help text" {
    const h = parseHelp(
        \\Usage: tool [OPTIONS] COMMAND
        \\
        \\Options:
        \\  -a, --all            everything
        \\  -t, --type=TYPE      a type
        \\      --color[=WHEN]   colors
        \\
        \\Commands:
        \\  ps          List
        \\  list-units [PATTERN...]  List units
        \\
        \\Environment:
        \\  home        not a command
    );
    var got: std.ArrayList(u8) = .empty;
    for (h.options) |o| got.print(mem.gpa, "{s}{s}|", .{ o.text, o.append }) catch {};
    for (h.commands) |o| got.print(mem.gpa, "{s}|", .{o.text}) catch {};
    try std.testing.expectEqualStrings("-a |--all |-t |--type=|--color |ps|list-units|", got.items);
}

test "builtin options come from the usage line" {
    var l: List = .{ .word = "-" };
    try std.testing.expect(builtinOptions("cd", &l));
    var got: std.ArrayList(u8) = .empty;
    for (l.items.items) |c| got.print(mem.gpa, "{s} ", .{c.text}) catch {};
    try std.testing.expectEqualStrings("-L -P -e --help ", got.items);
    var none: List = .{ .word = "-" };
    try std.testing.expect(!builtinOptions("ls", &none));
}
