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

fn sshArgs(ip: *Interp, words: []const []const u8, l: *List) ?Answer {
    if (l.word.len > 0 and l.word[0] == '-') return null;
    // After the host comes a command for the other machine.
    if (operands(words, &.{ "-i", "-p", "-o", "-l", "-F", "-J", "-L", "-R", "-D" }).len > 0) return null;
    const at = if (std.mem.indexOfScalar(u8, l.word, '@')) |i| i + 1 else 0;
    const user = l.word[0..at];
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
    for (hosts.items) |h| l.name(mem.print("{s}{s}", .{ user, h }));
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

fn systemctlArgs(ip: *Interp, words: []const []const u8, l: *List) ?Answer {
    if (l.word.len > 0 and l.word[0] == '-') return null;
    const ops = operands(words, &.{ "-H", "-M", "-t", "--type", "--state", "-p", "--property", "-n", "--lines", "-o", "--output", "-s", "--signal" });
    if (ops.len == 0) return null; // the commands, from --help
    if (!is(ops[0], &.{ "start", "stop", "restart", "reload", "try-restart", "reload-or-restart", "status", "show", "cat", "edit", "enable", "disable", "reenable", "mask", "unmask", "is-active", "is-enabled", "is-failed", "kill", "reset-failed", "list-dependencies" })) return null;
    const path = findProgram(ip, "systemctl") orelse return null;
    if (!trusted(path)) return null;
    const user: []const u8 = if (is("--user", words)) "--user" else "--system";
    for ([_][]const u8{ "list-units", "list-unit-files" }) |verb| {
        const out = capture(ip, &.{ path, user, verb, "--all", "--plain", "--no-legend", "--no-pager" }) orelse continue;
        var lines = std.mem.splitScalar(u8, out, '\n');
        while (lines.next()) |line| {
            var f = std.mem.tokenizeAny(u8, line, " \t");
            const unit = f.next() orelse continue;
            if (std.mem.indexOfScalar(u8, unit, '.') != null) l.name(unit);
        }
    }
    return .{ .list = l.items.items, .files = false };
}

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
