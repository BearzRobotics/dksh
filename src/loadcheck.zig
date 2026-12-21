// SPDX-License-Identifier: GPL-2.0-or-later
//! `dksh config check`: look at every file dksh loads when it starts and say what is wrong with it, without
//! running any of it. The files are the ones `repl.zig` reads, in its order: the system and the user's
//! `profile.dksh`, `config.toml`, the system and the user's `dkshrc.dksh`; and the files of the folders
//! `profile.d` and `dkshrc.d` beside them, which dksh itself does not read but a startup file may `source`.
//! Each file is parsed and resolved as `dksh -n` does. A file that another user can change is a warning: it runs
//! with the rights of whoever starts dksh.
//! See docs/decisions/0010-config-check.md.

const std = @import("std");
const linux = @import("os.zig").linux;
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const parser = @import("parser.zig");
const resolver = @import("resolver.zig");
const interp = @import("interp.zig");
const config = @import("config.zig");

const Counts = struct { files: usize = 0, errors: usize = 0, warnings: usize = 0, fixed: usize = 0, fixable: usize = 0 };

/// Set by `--fix`.
var fixing = false;

fn say(c: *Counts, level: enum { ok, warning, @"error", note }, path: []const u8, comptime fmt: []const u8, args: anytype) void {
    switch (level) {
        .warning => c.warnings += 1,
        .@"error" => c.errors += 1,
        else => {},
    }
    const label = switch (level) {
        .ok => "ok     ",
        .warning => "warning",
        .@"error" => "error  ",
        .note => "note   ",
    };
    sys.write(1, mem.print("{s} {s}: " ++ fmt ++ "\n", .{ label, path } ++ args));
}

/// Who may change what is at `path` besides its owner and root: a file that others can write, or that is not the
/// user's or root's own. Returns text for the problem, or null.
fn trouble(path: []const u8, self_uid: u32) ?[]const u8 {
    const z = sys.dupeZ(mem.gpa, path) catch return null;
    defer mem.gpa.free(z);
    var sx: linux.Statx = undefined;
    const rc = linux.statx(linux.AT.FDCWD, z.ptr, 0, .{ .TYPE = true, .MODE = true, .UID = true }, &sx);
    if (linux.errno(rc) != .SUCCESS) return null;
    if (sx.uid != self_uid and sx.uid != 0) return mem.print("it belongs to user {d}, who can change what dksh runs for you", .{sx.uid});
    if (sx.mode & 0o002 != 0) return mem.print("everybody can write to it (mode {o:0>4}); chmod o-w", .{sx.mode & 0o7777});
    if (sx.mode & 0o020 != 0) return mem.print("its group can write to it (mode {o:0>4}); chmod g-w if that is not wanted", .{sx.mode & 0o7777});
    return null;
}

/// Write `text` to `path` after keeping the old content in `path.bak` (never over a `.bak` that is there).
fn replaceFile(path: []const u8, old: []const u8, text: []const u8) ?[]const u8 {
    const bak = mem.print("{s}.bak", .{path});
    const bfd = sys.open(mem.gpa, bak, .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .CLOEXEC = true }, 0o600) catch {
        return mem.print("{s} is there already, so the file is left as it is", .{bak});
    };
    sys.writeAll(bfd, old) catch {
        sys.close(bfd);
        return mem.print("cannot write {s}: {s}", .{ bak, sys.errnoText() });
    };
    sys.close(bfd);
    const fd = sys.open(mem.gpa, path, .{ .ACCMODE = .WRONLY, .TRUNC = true, .CLOEXEC = true }, 0) catch {
        return mem.print("cannot write it: {s} (the old content is in {s})", .{ sys.errnoText(), bak });
    };
    defer sys.close(fd);
    sys.writeAll(fd, text) catch return mem.print("cannot write it: {s} (the old content is in {s})", .{ sys.errnoText(), bak });
    return null;
}

/// What can be mended without a guess: functions that moved into groups get their new name (what `dksh fmt
/// --migrate` does), and a file everybody can write loses that. Without `--fix` only say that it could be done.
fn tryFix(c: *Counts, path: []const u8, text: *[]const u8) void {
    if (@import("fmt.zig").migrate(path, text.*)) |new| {
        if (!std.mem.eql(u8, new, text.*)) {
            if (!fixing) {
                c.fixable += 1;
                say(c, .note, path, "it uses names that moved (`split` is now `text.split`); `dksh config check --fix` renames them", .{});
            } else if (replaceFile(path, text.*, new)) |why| {
                say(c, .@"error", path, "not fixed: {s}", .{why});
            } else {
                c.fixed += 1;
                say(c, .ok, path, "fixed: renamed the names that moved; the old file is {s}.bak", .{path});
                text.* = new;
            }
        }
    } else |_| {}
    const z = sys.dupeZ(mem.gpa, path) catch return;
    defer mem.gpa.free(z);
    var sx: linux.Statx = undefined;
    if (linux.errno(linux.statx(linux.AT.FDCWD, z.ptr, 0, .{ .MODE = true, .UID = true }, &sx)) != .SUCCESS) return;
    if (sx.mode & 0o002 == 0 or (sx.uid != sys.getuid() and sys.getuid() != 0)) return;
    if (!fixing) {
        c.fixable += 1;
        return;
    }
    if (linux.errno(linux.chmod(z.ptr, @intCast(sx.mode & 0o7775))) == .SUCCESS) {
        c.fixed += 1;
        say(c, .ok, path, "fixed: everybody could write to it; that is taken away (mode {o:0>4})", .{sx.mode & 0o7775});
    }
}

fn checkScript(c: *Counts, path: []const u8) void {
    c.files += 1;
    const text0 = sys.readFile(mem.gpa, path) catch {
        say(c, .@"error", path, "cannot read it: {s}", .{sys.errnoText()});
        return;
    };
    var text: []const u8 = text0;
    tryFix(c, path, &text);
    resolver.warn_shadow = true;
    const prog = parser.parseSource(path, text) catch |e| {
        say(c, .@"error", path, "it does not parse; dksh would stop reading it there", .{});
        interp.reportParse(e);
        return;
    };
    var bad = false;
    var warned = false;
    for (resolver.resolve(prog.stmts)) |d| {
        resolver.report(d);
        if (d.warning) warned = true else bad = true;
    }
    if (bad) {
        say(c, .@"error", path, "it has errors (above); dksh would report them when it runs the file", .{});
    } else if (warned) {
        say(c, .warning, path, "it has warnings (above)", .{});
    } else if (trouble(path, sys.getuid())) |why| {
        say(c, .warning, path, "{s}", .{why});
    } else {
        say(c, .ok, path, "parses, no warnings", .{});
    }
    if ((bad or warned) and trouble(path, sys.getuid()) != null) say(c, .warning, path, "{s}", .{trouble(path, sys.getuid()).?});
}

fn checkFolder(c: *Counts, dir: []const u8) void {
    var names: std.ArrayList([]const u8) = .empty;
    const entries = sys.listDir(mem.gpa, dir) catch {
        say(c, .@"error", dir, "cannot read the folder: {s}", .{sys.errnoText()});
        return;
    };
    for (entries) |n| if (std.mem.endsWith(u8, n, ".dksh")) names.append(mem.gpa, n) catch return;
    std.mem.sort([]const u8, names.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    say(c, .note, dir, "dksh does not read this folder by itself; the files below matter only when a startup file sources them", .{});
    for (names.items) |n| checkScript(c, mem.print("{s}/{s}", .{ dir, n }));
    if (trouble(dir, sys.getuid())) |why| say(c, .warning, dir, "the folder: {s}", .{why});
}

fn checkOne(c: *Counts, path: []const u8, name: []const u8) void {
    switch (sys.kindOf(mem.gpa, path)) {
        .file => {},
        .none => {
            say(c, .note, path, "{s}: not there (that is fine)", .{name});
            return;
        },
        // Something is there that dksh cannot read as a script: it would be skipped without a word.
        else => {
            c.files += 1;
            say(c, .@"error", path, "{s}: it is not a file, so dksh does not read it", .{name});
            return;
        },
    }
    checkScript(c, path);
}

/// `dksh config check`. Returns 1 when something is wrong, 0 otherwise (warnings do not count).
pub fn run(environ: []const [*:0]const u8, fix: bool) u8 {
    fixing = fix;
    const get = struct {
        fn f(env: []const [*:0]const u8, name: []const u8) []const u8 {
            for (env) |e| {
                const entry: []const u8 = std.mem.span(e);
                if (entry.len > name.len and entry[name.len] == '=' and std.mem.startsWith(u8, entry, name)) return entry[name.len + 1 ..];
            }
            return "";
        }
    }.f;
    const sysdir_env = get(environ, "DKSH_SYSCONFDIR");
    const system = if (sysdir_env.len > 0) sysdir_env else @import("build_options").sysconfdir;
    const xdg = get(environ, "XDG_CONFIG_HOME");
    const user = if (xdg.len > 0) mem.print("{s}/dksh", .{xdg}) else mem.print("{s}/.config/dksh", .{get(environ, "HOME")});

    var c: Counts = .{};
    // The order dksh reads them in.
    checkOne(&c, mem.print("{s}/profile.dksh", .{system}), "system profile");
    checkOne(&c, mem.print("{s}/profile.dksh", .{user}), "your profile");
    const settings = mem.print("{s}/config.toml", .{user});
    if (sys.kindOf(mem.gpa, settings) == .file) {
        c.files += 1;
        if (config.problem(settings)) |why| {
            say(&c, .@"error", settings, "{s}; dksh does not use the file until that is corrected", .{why});
        } else say(&c, .ok, settings, "the settings are valid", .{});
    } else say(&c, .note, settings, "settings: not there (that is fine)", .{});
    checkOne(&c, mem.print("{s}/dkshrc.dksh", .{system}), "system startup file");
    checkOne(&c, mem.print("{s}/dkshrc.dksh", .{user}), "your startup file");
    for ([_][]const u8{ system, user }) |base| {
        for ([_][]const u8{ "profile.d", "dkshrc.d" }) |d| {
            const folder = mem.print("{s}/{s}", .{ base, d });
            if (sys.kindOf(mem.gpa, folder) == .dir) checkFolder(&c, folder);
        }
    }
    sys.write(1, mem.print("{d} files checked: {d} errors, {d} warnings\n", .{ c.files, c.errors, c.warnings }));
    if (c.fixed > 0) sys.write(1, mem.print("{d} fixed; each file changed has a .bak beside it\n", .{c.fixed}));
    if (c.fixable > 0) sys.write(1, mem.print("{d} can be fixed by `dksh config check --fix`\n", .{c.fixable}));
    return if (c.errors > 0) 1 else 0;
}
