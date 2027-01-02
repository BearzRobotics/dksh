// SPDX-License-Identifier: GPL-2.0-or-later
//! Built-in commands (SPEC 7.1) and the standard library (SPEC 7.2).

const std = @import("std");
const argcomplete = @import("argcomplete.zig");
const chars = @import("text.zig");
const case = @import("case.zig");
const linux = @import("os.zig").linux;
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const source = @import("source.zig");
const testing = @import("testing.zig");
const log = @import("log.zig");
const pty = @import("pty.zig");
const version = @import("version.zig");
const glue = @import("glue.zig");
const gfx = @import("gfx.zig");
const bytesx = @import("bytesx.zig");
const ffix = @import("ffix.zig");
const mathx = @import("mathx.zig");
const basics = @import("basics.zig");
const encode = @import("encode.zig");
const deadline = @import("deadline.zig");
const glob = @import("glob.zig");
const value = @import("value.zig");
const seq = @import("seq.zig");
const regex = @import("regex.zig");
const textx = @import("textx.zig");
const filex = @import("filex.zig");
const timex = @import("timex.zig");
const jobs = @import("jobs.zig");
const lib = @import("lib.zig");
const ascii = @import("ascii.zig");
const formats = @import("formats.zig");
const sysinfo = @import("sysinfo.zig");
const services = @import("services.zig");
const pathx = @import("pathx.zig");
const textfiles = @import("textfiles.zig");
const help = @import("help.zig");
const cdpath = @import("cdpath.zig");
const datetime = @import("datetime.zig");
const signals = @import("signals.zig");
const term = @import("term.zig");
const graphics = @import("graphics.zig");
const screen = @import("screen.zig");
const ui = @import("ui.zig");
const prompts = @import("prompt.zig");
const editor = @import("editor.zig");
const historypick = @import("historypick.zig");
const cmdhash = @import("cmdhash.zig");
const hints = @import("hints.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;

// ============================================================ commands (7.1)

pub const CommandFn = *const fn (ip: *Interp, argv: []const []const u8, span: Span) Error!u8;

const Command = struct { name: []const u8, run: CommandFn };

const commands = [_]Command{
    .{ .name = "cd", .run = cmdCd },
    .{ .name = "pwd", .run = cmdPwd },
    .{ .name = "echo", .run = cmdEcho },
    .{ .name = "exit", .run = cmdExit },
    .{ .name = "source", .run = cmdSource },
    .{ .name = "set", .run = cmdSet },
    .{ .name = "jobs", .run = cmdJobs },
    .{ .name = "fg", .run = cmdFg },
    .{ .name = "bg", .run = cmdBg },
    .{ .name = "wait", .run = cmdWait },
    .{ .name = "disown", .run = cmdDisown },
    .{ .name = "kill", .run = cmdKill },
    .{ .name = "exec", .run = cmdExec },
    .{ .name = "history", .run = cmdHistory },
    .{ .name = "hash", .run = cmdHash },
    .{ .name = "which", .run = cmdWhich },
    .{ .name = "command", .run = cmdCommand },
    .{ .name = "umask", .run = cmdUmask },
    .{ .name = "status", .run = cmdStatus },
    .{ .name = "ulimit", .run = cmdUlimit },
    .{ .name = "help", .run = help.run },
};

pub fn findCommand(name: []const u8) ?CommandFn {
    for (commands) |c| if (std.mem.eql(u8, c.name, name)) return c.run;
    return null;
}

pub fn isCommandName(name: []const u8) bool {
    return findCommand(name) != null;
}

pub fn commandNames() []const Command {
    return &commands;
}

/// A builtin's message. It quotes what it was given, which may hold terminal
/// control sequences (a file name can).
fn errOut(comptime fmt: []const u8, args: anytype) void {
    var text: std.ArrayList(u8) = .empty;
    source.printable(&text, mem.print(fmt, args), true);
    sys.write(2, text.items);
}

fn setEnv(ip: *Interp, key: []const u8, v: []const u8) void {
    ip.env_map.put(mem.dupe(key), .{ .str = mem.dupe(v) });
}

const cd_usage = "cd [-L|-P [-e]] [DIR]";

/// `NAME --help`: the same page as `help NAME`. Other builtins can call this too.
fn builtinHelp(ip: *Interp, name: []const u8, span: Span) Error!u8 {
    return help.run(ip, &.{ "help", name }, span);
}

/// `NAME --help` (and a lone `-h`, where the builtin has no option of that name) shows
/// the page `help NAME` shows, before the builtin runs, so it works in a pipeline too.
pub fn helpRequested(name: []const u8, argv: []const []const u8) bool {
    if (argv.len < 2) return false;
    if (std.mem.eql(u8, argv[1], "--help")) return true;
    if (argv.len == 2 and std.mem.eql(u8, argv[1], "-h")) {
        for ([_][]const u8{ "set", "echo" }) |w| if (std.mem.eql(u8, name, w)) return false;
        return true;
    }
    return false;
}

pub fn helpPage(ip: *Interp, name: []const u8, span: Span) Error!u8 {
    return builtinHelp(ip, name, span);
}

/// The usage line of a builtin, from the help data.
pub fn usageOf(name: []const u8) []const u8 {
    for (help.entries) |e| if (e.kind == .command and std.mem.eql(u8, e.name, name)) return e.usage;
    return name;
}

/// The one error for an option a builtin does not have: status 2, as in bash.
pub fn badOption(name: []const u8, opt: []const u8) u8 {
    errOut("{s}: {s}: invalid option\n{s}: usage: {s}\n{s}: `help {s}` lists the options\n", .{ name, opt, name, usageOf(name), name, name });
    return 2;
}

/// The one error for the wrong number of operands: `what` is "too many arguments" or "missing argument".
fn badCount(name: []const u8, what: []const u8) u8 {
    errOut("{s}: {s}\n{s}: usage: {s}\n{s}: `help {s}` lists the options\n", .{ name, what, name, usageOf(name), name, name });
    return 2;
}

/// Leading options of a builtin: letters from `allowed`, each argument one or more
/// (`-lp`); `--` ends them. `first` is where the operands start.
const Opts = struct {
    seen: [128]bool = @splat(false),
    first: usize = 1,
    bad: ?[]const u8 = null,

    fn has(o: Opts, c: u8) bool {
        return o.seen[c];
    }
};

fn scanOpts(argv: []const []const u8, allowed: []const u8) Opts {
    var o: Opts = .{};
    while (o.first < argv.len) : (o.first += 1) {
        const a = argv[o.first];
        if (std.mem.eql(u8, a, "--")) {
            o.first += 1;
            break;
        }
        if (a.len < 2 or a[0] != '-') break;
        for (a[1..]) |c| {
            if (c >= 128 or std.mem.indexOfScalar(u8, allowed, c) == null) {
                o.bad = a;
                return o;
            }
            o.seen[c] = true;
        }
    }
    return o;
}

/// For a builtin whose only operand is an optional job spec or one word.
fn oneOperand(name: []const u8, argv: []const []const u8, o: Opts) ?u8 {
    if (o.bad) |b| return badOption(name, b);
    if (argv.len - o.first > 1) return badCount(name, "too many arguments");
    return null;
}

/// The working directory as the user knows it: PWD while it still names ".", else the physical path.
fn logicalCwd(ip: *Interp) []const u8 {
    const pwd: ?[]const u8 = if (ip.env_map.get("PWD")) |v| (if (v == .str) v.str else null) else null;
    return cdpath.logical(mem.gpa, pwd) catch "/";
}

fn isDirPath(path: []const u8) bool {
    return sys.kindOf(mem.gpa, path) == .dir;
}

/// Is `a` an option list of `echo`: `-` and then only n, e and E?
fn echoOptions(a: []const u8) bool {
    if (a.len < 2 or a[0] != '-') return false;
    for (a[1..]) |c| if (c != 'n' and c != 'e' and c != 'E') return false;
    return true;
}

/// Append the escapes of `echo -e` in `word`. Returns false at `\c`, which
/// ends all output. Unknown escapes keep their backslash, as in bash.
fn echoEscapes(out: *std.ArrayList(u8), word: []const u8) bool {
    var i: usize = 0;
    while (i < word.len) : (i += 1) {
        const c = word[i];
        if (c != '\\' or i + 1 >= word.len) {
            out.append(mem.gpa, c) catch @panic("out of memory");
            continue;
        }
        i += 1;
        const e = word[i];
        switch (e) {
            'a' => out.append(mem.gpa, 7) catch @panic("out of memory"),
            'b' => out.append(mem.gpa, 8) catch @panic("out of memory"),
            'c' => return false,
            'e', 'E' => out.append(mem.gpa, 27) catch @panic("out of memory"),
            'f' => out.append(mem.gpa, 12) catch @panic("out of memory"),
            'n' => out.append(mem.gpa, 10) catch @panic("out of memory"),
            'r' => out.append(mem.gpa, 13) catch @panic("out of memory"),
            't' => out.append(mem.gpa, 9) catch @panic("out of memory"),
            'v' => out.append(mem.gpa, 11) catch @panic("out of memory"),
            '\\' => out.append(mem.gpa, '\\') catch @panic("out of memory"),
            '0' => {
                // \0 and up to three more octal digits
                var n: u32 = 0;
                var k: usize = 0;
                while (k < 3 and i + 1 < word.len and word[i + 1] >= '0' and word[i + 1] <= '7') : (k += 1) {
                    i += 1;
                    n = n * 8 + (word[i] - '0');
                }
                out.append(mem.gpa, @truncate(n)) catch @panic("out of memory");
            },
            'x', 'u', 'U' => {
                const max: usize = if (e == 'x') 2 else if (e == 'u') 4 else 8;
                var n: u32 = 0;
                var k: usize = 0;
                while (k < max and i + 1 < word.len) : (k += 1) {
                    const d = std.fmt.charToDigit(word[i + 1], 16) catch break;
                    i += 1;
                    n = n *% 16 +% d;
                }
                if (k == 0) {
                    out.append(mem.gpa, '\\') catch @panic("out of memory");
                    out.append(mem.gpa, e) catch @panic("out of memory");
                } else if (e == 'x') {
                    out.append(mem.gpa, @truncate(n)) catch @panic("out of memory");
                } else {
                    var buf: [4]u8 = undefined;
                    if (n <= 0x10FFFF and !(n >= 0xD800 and n <= 0xDFFF)) {
                        const len = std.unicode.utf8Encode(@intCast(n), &buf) catch 0;
                        out.appendSlice(mem.gpa, buf[0..len]) catch @panic("out of memory");
                    }
                }
            },
            else => {
                out.append(mem.gpa, '\\') catch @panic("out of memory");
                out.append(mem.gpa, e) catch @panic("out of memory");
            },
        }
    }
    return true;
}

/// `echo [-neE] [WORD...]`: the words, with one space between and a newline
/// after, as bash does. `--` is printed like any word.
fn cmdEcho(ip: *Interp, argv: []const []const u8, span: Span) Error!u8 {
    _ = ip;
    _ = span;
    sys.partial_line = false;
    var newline = true;
    var escapes = false;
    var first: usize = 1;
    while (first < argv.len and echoOptions(argv[first])) : (first += 1) {
        for (argv[first][1..]) |c| switch (c) {
            'n' => newline = false,
            'e' => escapes = true,
            else => escapes = false,
        };
    }
    var out: std.ArrayList(u8) = .empty;
    var more = true;
    for (argv[first..], 0..) |w, i| {
        if (i > 0) out.append(mem.gpa, ' ') catch @panic("out of memory");
        if (escapes) {
            if (!echoEscapes(&out, w)) {
                more = false;
                break;
            }
        } else out.appendSlice(mem.gpa, w) catch @panic("out of memory");
    }
    if (more and newline) out.append(mem.gpa, '\n') catch @panic("out of memory");
    sys.write(1, out.items);
    return 0;
}

fn cmdCd(ip: *Interp, argv: []const []const u8, span: Span) Error!u8 {
    var physical = false;
    var strict = false; // -e
    var operand: ?[]const u8 = null;
    var operands: usize = 0;
    var options_done = false;
    for (argv[1..]) |arg| {
        if (!options_done and std.mem.eql(u8, arg, "--help")) return builtinHelp(ip, "cd", span);
        if (!options_done and std.mem.eql(u8, arg, "--")) {
            options_done = true;
            continue;
        }
        if (!options_done and arg.len > 1 and arg[0] == '-') {
            for (arg[1..]) |f| switch (f) {
                'L' => physical = false,
                'P' => physical = true,
                'e' => strict = true,
                else => {
                    errOut("cd: {s}: invalid option\ncd: usage: {s}\ncd: `help cd` lists the options; a directory whose name starts with - is written `cd -- -name` or `cd ./-name`\n", .{ arg, cd_usage });
                    return 2;
                },
            };
            continue;
        }
        operands += 1;
        operand = arg;
    }
    if (operands > 1) return ip.raiseHint(.bash_builtin, "`cd` takes one directory; quote a name with spaces: `cd \"my dir\"`", span, "cd: too many arguments (usage: {s})", .{cd_usage});
    const home: []const u8 = if (ip.env_map.get("HOME")) |h| (if (h == .str) h.str else "/") else "/";
    var target: []const u8 = operand orelse home;
    var print_it = false;
    if (operand != null and std.mem.eql(u8, target, "-")) {
        const old = ip.env_map.get("OLDPWD") orelse return ip.raise(span, "cd: OLDPWD is not set", .{});
        target = value.toDisplayString(old);
        print_it = true;
    }
    // CDPATH: a relative name that does not start with ./ or ../ is looked up in each entry.
    if (!print_it and target.len > 0 and target[0] != '/' and !std.mem.startsWith(u8, target, "./") and !std.mem.startsWith(u8, target, "../") and !std.mem.eql(u8, target, ".") and !std.mem.eql(u8, target, "..")) {
        if (ip.env_map.get("CDPATH")) |cp| {
            if (cp == .str and cp.str.len > 0) {
                var it = std.mem.splitScalar(u8, cp.str, ':');
                while (it.next()) |entry| {
                    const cand = if (entry.len == 0) target else mem.print("{s}/{s}", .{ std.mem.trimEnd(u8, entry, "/"), target });
                    if (isDirPath(cand)) {
                        target = cand;
                        print_it = entry.len != 0 and !std.mem.eql(u8, entry, ".");
                        break;
                    }
                }
            }
        }
    }
    const before = logicalCwd(ip);
    var now: []const u8 = undefined;
    if (physical) {
        sys.chdir(mem.gpa, target) catch {
            return cdFail(target);
        };
        // -e: fail when the physical directory cannot be read afterwards
        const phys: ?[]const u8 = sys.getcwd(mem.gpa) catch null;
        if (phys == null and strict) {
            errOut("cd: cannot determine the current directory: {s}\n", .{sys.errnoText()});
            return 1;
        }
        now = phys orelse target;
    } else {
        // Logical: the name is worked out from the text, so `..` after a link goes back
        // to where the link is. If that path cannot be entered, go by the real one.
        const joined = if (target.len > 0 and target[0] == '/') target else mem.print("{s}/{s}", .{ before, target });
        const lexical = cdpath.canonical(mem.gpa, joined);
        if (target.len == 0) {
            return cdFail(target);
        }
        if (sys.chdir(mem.gpa, lexical)) |_| {
            now = lexical;
        } else |_| {
            sys.chdir(mem.gpa, target) catch return cdFail(target);
            now = sys.getcwd(mem.gpa) catch target;
        }
    }
    setEnv(ip, "OLDPWD", before);
    setEnv(ip, "PWD", now);
    if (print_it) sys.write(1, mem.print("{s}\n", .{now}));
    return 0;
}

/// What to try after a failed `cd`: a folder of nearly the same name, or that it is a file.
fn cdHint(target: []const u8) []const u8 {
    if (sys.kindOf(mem.gpa, target) == .file) return mem.print(" (a file; `cd` takes a folder, and its own folder is `{s}`)", .{std.fs.path.dirname(target) orelse "."});
    const dir = std.fs.path.dirname(target) orelse ".";
    const names = sys.listDir(mem.gpa, dir) catch return "";
    var near: hints.Nearest = .{ .name = std.fs.path.basename(target) };
    for (names) |n| near.add(n);
    if (near.get()) |n| return mem.print("; did you mean `{s}`?", .{n});
    return "";
}

/// A failed `cd`: names a missing `~user`, otherwise the reason and what to try.
fn cdFail(target: []const u8) u8 {
    if (target.len == 0) {
        errOut("cd: the directory name is empty (an empty variable?); `cd .` stays where you are\n", .{});
        return 1;
    }
    // `~name` is left as typed when there is no such user.
    if (target.len > 1 and target[0] == '~' and sys.homeOf(if (std.mem.indexOfScalar(u8, target, '/')) |i| target[1..i] else target[1..]) == null) {
        const user = if (std.mem.indexOfScalar(u8, target, '/')) |i| target[1..i] else target[1..];
        errOut("cd: {s}: there is no user named `{s}`; `~` alone is your home folder\n", .{ target, user });
        return 1;
    }
    errOut("cd: {s}: {s}{s}\n", .{ target, sys.errnoText(), cdHint(target) });
    return 1;
}


/// `pwd`: the working directory, links kept (-L, the default) or resolved (-P).
fn cmdPwd(ip: *Interp, argv: []const []const u8, span: Span) Error!u8 {
    var physical = false;
    for (argv[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--help")) return builtinHelp(ip, "pwd", span);
        if (std.mem.eql(u8, arg, "--")) continue;
        if (arg.len > 1 and arg[0] == '-') {
            for (arg[1..]) |f| switch (f) {
                'L' => physical = false,
                'P' => physical = true,
                else => {
                    return badOption("pwd", arg);
                },
            };
            continue;
        }
        return badCount("pwd", "too many arguments");
    }
    const pwd: ?[]const u8 = if (ip.env_map.get("PWD")) |v| (if (v == .str) v.str else null) else null;
    const dir = (if (physical) sys.getcwd(mem.gpa) else cdpath.logical(mem.gpa, pwd)) catch {
        errOut("pwd: cannot read the current directory: {s}\n", .{sys.errnoText()});
        return 1;
    };
    sys.write(1, mem.print("{s}\n", .{dir}));
    return 0;
}

/// `status`: the exit status of the last command, as `$?` is in bash. Reading
/// it does not change it, so `status` twice gives the same number.
fn cmdStatus(ip: *Interp, argv: []const []const u8, span: Span) Error!u8 {
    const o = scanOpts(argv, "");
    if (o.bad) |b| return badOption("status", b);
    if (argv.len > o.first) {
        return ip.raise(span, "status takes no arguments; to run a command and get its status write `status({s})`", .{argv[o.first]});
    }
    sys.write(1, mem.print("{d}\n", .{ip.last_status}));
    ip.status_read = true;
    return 0;
}

fn cmdExit(ip: *Interp, argv: []const []const u8, span: Span) Error!u8 {
    var code: u8 = ip.last_status;
    var first: usize = 1;
    if (first < argv.len and std.mem.eql(u8, argv[first], "--")) first += 1;
    if (argv.len - first > 1) return badCount("exit", "too many arguments");
    if (first < argv.len) {
        const a = argv[first];
        if (a.len > 1 and a[0] == '-' and !std.ascii.isDigit(a[1])) return badOption("exit", a);
        const n = std.fmt.parseInt(i64, a, 10) catch return ip.raiseHint(.bad_number, "the status is a whole number from 0 to 255, such as `exit 3`; 0 means success", span, "exit: numeric argument required, got `{s}`", .{argv[1]});
        code = @truncate(@as(u64, @bitCast(n)));
    }
    if (ip.interactive and jobs.exitWarning(@intCast(ip.cmd_number), true)) return 1;
    ip.exit_code = code;
    return error.Exit;
}

/// `set -e`, `set +e`, `set -x`, `set +x`: the options a script may change.
fn cmdSet(ip: *Interp, argv: []const []const u8, span: Span) Error!u8 {
    const takes = "`set` takes -e and +e (stop at a failed command, or go on), -x and +x (trace) and -h and +h (remember where programs were found, or not)";
    if (argv.len < 2) return ip.raiseHint(.bash_builtin, takes, span, "set: nothing to set", .{});
    // All are checked before any is applied.
    for (argv[1..]) |a| {
        const flags = if (a.len > 1 and (a[0] == '-' or a[0] == '+')) a[1..] else "?";
        for (flags) |f| {
            if (f != 'e' and f != 'x' and f != 'h') return ip.raiseHint(.bash_builtin, takes, span, "set: unknown option {s}", .{a});
        }
    }
    for (argv[1..]) |a| {
        for (a[1..]) |f| {
            if (f == 'e') ip.errexit = a[0] == '-' else if (f == 'h') cmdhash.enabled = a[0] == '-' else ip.trace = a[0] == '-';
        }
    }
    return 0;
}

fn cmdSource(ip: *Interp, argv: []const []const u8, span: Span) Error!u8 {
    const o = scanOpts(argv, "");
    if (o.bad) |b| return badOption("source", b);
    if (argv.len == o.first) return badCount("source", "missing argument");
    if (argv.len - o.first > 1) return badCount("source", "too many arguments");
    const file = argv[o.first];
    const base = std.fs.path.basename(file);
    for ([_][]const u8{ ".bashrc", ".bash_profile", ".bash_aliases", ".bash_login", ".profile", "bash.bashrc" }) |n| {
        if (!std.mem.eql(u8, base, n)) continue;
        errOut("source: {s} is a bash file, which dksh cannot read; your own settings go in ~/.config/dksh/dkshrc.dksh, as `env.NAME = \"value\"` and `fn name() {{ }}`\n", .{file});
        return 1;
    }
    const text = sys.readFile(mem.gpa, file) catch {
        errOut("source: {s}: {s}\n", .{ file, sys.errnoText() });
        return 1;
    };
    // A file that sources itself would otherwise run out of stack.
    if (ip.source_depth >= 64) return ip.raise(span, "source: files nested more than 64 deep", .{});
    ip.source_depth += 1;
    defer ip.source_depth -= 1;
    var declared: std.StringHashMapUnmanaged(void) = .empty;
    const outer = ip.reloading;
    if (ip.interactive) ip.reloading = &declared;
    defer ip.reloading = outer;
    const status = ip.runSource(file, text, ip.globals);
    // `exit` in the file leaves the shell, not only the file.
    if (ip.interrupting or ip.exit_requested) return error.Exit;
    return status;
}

fn cmdJobs(ip: *Interp, argv: []const []const u8, span: Span) Error!u8 {
    _ = ip;
    _ = span;
    const o = scanOpts(argv, "lp");
    if (o.bad) |b| return badOption("jobs", b);
    if (argv.len > o.first) return badCount("jobs", "too many arguments");
    jobs.printJobs(if (o.has('p')) .pids else if (o.has('l')) .long else .short);
    return 0;
}

fn jobSpec(argv: []const []const u8, o: Opts) ?[]const u8 {
    return if (argv.len > o.first) argv[o.first] else null;
}

fn cmdFg(ip: *Interp, argv: []const []const u8, span: Span) Error!u8 {
    const o = scanOpts(argv, "");
    if (oneOperand("fg", argv, o)) |st| return st;
    return jobs.foregroundCmd(ip, jobSpec(argv, o), span);
}

fn cmdBg(ip: *Interp, argv: []const []const u8, span: Span) Error!u8 {
    const o = scanOpts(argv, "");
    if (oneOperand("bg", argv, o)) |st| return st;
    return jobs.backgroundCmd(ip, jobSpec(argv, o), span);
}

fn cmdWait(ip: *Interp, argv: []const []const u8, span: Span) Error!u8 {
    const o = scanOpts(argv, "n");
    if (oneOperand("wait", argv, o)) |st| return st;
    if (o.has('n')) {
        if (argv.len > o.first) return badCount("wait", "too many arguments");
        return jobs.waitAny(ip);
    }
    return jobs.waitCmd(ip, jobSpec(argv, o), span);
}

fn cmdDisown(ip: *Interp, argv: []const []const u8, span: Span) Error!u8 {
    const o = scanOpts(argv, "");
    if (oneOperand("disown", argv, o)) |st| return st;
    return jobs.disownCmd(ip, jobSpec(argv, o), span);
}

/// A signal as `kill` takes it: 9, TERM, SIGTERM or term; 0 only asks.
fn killSignal(text: []const u8) ?@import("os.zig").linux.SIG {
    if (std.fmt.parseInt(u8, text, 10)) |n| {
        return if (n <= 64) @fromBackingInt(@intCast(n)) else null;
    } else |_| {}
    var buf: [16]u8 = undefined;
    if (text.len > buf.len) return null;
    return signals.parse(std.ascii.upperString(&buf, text));
}

/// `kill -l [NUMBER|NAME...]`
fn killList(args: []const []const u8) u8 {
    if (args.len == 0) {
        var n: u8 = 1;
        while (n < 32) : (n += 1) {
            const name = signals.nameOf(@fromBackingInt(@intCast(n)));
            if (name[0] != '?') sys.write(1, mem.print("{d: >2} {s}\n", .{ n, name }));
        }
        return 0;
    }
    var status: u8 = 0;
    for (args) |a| {
        if (std.fmt.parseInt(u8, a, 10)) |n| {
            // Also an exit status: 143 is TERM.
            const which = if (n > 128) n - 128 else n;
            const name = if (which > 0 and which < 32) signals.nameOf(@fromBackingInt(@intCast(which))) else "?";
            if (name[0] != '?') {
                sys.write(1, mem.print("{s}\n", .{name}));
                continue;
            }
        } else |_| if (killSignal(a)) |sig| {
            sys.write(1, mem.print("{d}\n", .{@backingInt(sig)}));
            continue;
        }
        errOut("kill: unknown signal: {s}\n", .{a});
        status = 1;
    }
    return status;
}

fn cmdKill(ip: *Interp, argv: []const []const u8, span: Span) Error!u8 {
    _ = ip;
    _ = span;
    var sig: @import("os.zig").linux.SIG = .TERM;
    var i: usize = 1;
    if (i < argv.len and argv[i].len > 1 and argv[i][0] == '-' and !std.mem.eql(u8, argv[i], "--")) {
        const opt = argv[i][1..];
        if (std.mem.eql(u8, opt, "l") or std.mem.eql(u8, opt, "L")) return killList(argv[i + 1 ..]);
        const name = if (std.mem.eql(u8, opt, "s") or std.mem.eql(u8, opt, "n")) blk: {
            i += 1;
            if (i >= argv.len) return badCount("kill", "missing argument");
            break :blk argv[i];
        } else opt;
        sig = killSignal(name) orelse {
            errOut("kill: unknown signal: {s}\n", .{name});
            return 2;
        };
        i += 1;
    }
    if (i < argv.len and std.mem.eql(u8, argv[i], "--")) i += 1;
    if (i >= argv.len) return badCount("kill", "missing argument");
    var status: u8 = 0;
    for (argv[i..]) |target| {
        const result: @import("os.zig").linux.E = if (target.len > 0 and target[0] == '%')
            jobs.signalJob(target, sig) orelse {
                errOut("kill: no such job: {s}\n", .{target});
                status = 1;
                continue;
            }
        else if (std.fmt.parseInt(@import("os.zig").linux.pid_t, target, 10)) |pid|
            @import("os.zig").linux.errno(@import("os.zig").linux.kill(pid, sig))
        else |_| {
            errOut("kill: not a process or job: {s}\n", .{target});
            status = 1;
            continue;
        };
        if (result != .SUCCESS) {
            errOut("kill: {s}: {s}\n", .{ target, if (result == .SRCH) "no such process" else if (result == .PERM) "permission denied" else "failed" });
            status = 1;
        }
    }
    return status;
}

fn cmdHistory(ip: *Interp, argv: []const []const u8, span: Span) Error!u8 {
    const req = editor.parseRequest(argv[1..]);
    if (req.bad_option) |b| return badOption("history", b);
    if (req.clear) {
        editor.clearHistory();
        return 0;
    }
    if (req.problem) |why| return ip.raise(span, "history: {s}", .{why});
    if (req.pick) return historypick.run(ip, req, span);
    editor.printHistory(req);
    return 0;
}

/// `hash`: the programs found so far and how often each ran. `hash -r`
/// forgets them all, `hash NAME...` looks names up now, `hash -d NAME...`
/// forgets some.
fn cmdHash(ip: *Interp, argv: []const []const u8, span: Span) Error!u8 {
    _ = span;
    const o = scanOpts(argv, "rd");
    if (o.bad) |b| return badOption("hash", b);
    if (o.has('r') and o.has('d')) return badCount("hash", "too many arguments");
    if (o.has('r')) {
        if (argv.len > o.first) return badCount("hash", "-r takes no names");
        cmdhash.clear();
        return 0;
    }
    var status: u8 = 0;
    if (o.has('d')) {
        if (argv.len == o.first) return badCount("hash", "missing argument");
        for (argv[o.first..]) |n| if (!cmdhash.remove(n)) {
            errOut("hash: {s}: not remembered\n", .{n});
            status = 1;
        };
        return status;
    }
    if (argv.len > o.first) {
        for (argv[o.first..]) |n| if (!cmdhash.add(ip, n)) {
            errOut("hash: {s}: not found\n", .{n});
            status = 1;
        };
        return status;
    }
    if (!cmdhash.enabled) sys.write(1, "hash: off (set -h turns it on)\n");
    if (cmdhash.count() == 0) {
        sys.write(1, "hash: nothing is remembered yet\n");
        return 0;
    }
    sys.write(1, " hits  program\n");
    sys.write(1, cmdhash.list());
    return 0;
}

fn cmdExec(ip: *Interp, full: []const []const u8, span: Span) Error!u8 {
    const o = scanOpts(full, "");
    if (o.bad) |b| return badOption("exec", b);
    if (full.len == o.first) return 0;
    const argv = full[o.first - 1 ..];
    const path = findExecutable(ip, argv[1]) orelse {
        ip.raiseCommand(span, 127, argv[1..], "exec: command not found: {s}", .{argv[1]}) catch {};
        ip.err.not_found = true;
        return error.Raise;
    };
    const args = mem.gpa.alloc(?[*:0]const u8, argv.len) catch @panic("out of memory");
    for (argv[1..], 0..) |a, i| args[i] = (sys.dupeZ(mem.gpa, a) catch {
        errOut("exec: an argument to a program cannot contain a zero byte\n", .{});
        return 1;
    }).ptr;
    args[argv.len - 1] = null;
    const envp = envBlock(ip);
    term.restoreNow();
    const e = sys.execve(path, @ptrCast(args.ptr), envp);
    errOut("exec: {s}: {s}\n", .{ argv[1], @tagName(e) });
    return 126;
}

pub fn envBlock(ip: *Interp) [*:null]const ?[*:0]const u8 {
    const m = ip.env_map.m;
    const arr = mem.gpa.alloc(?[*:0]const u8, m.count() + 1) catch @panic("out of memory");
    var i: usize = 0;
    var it = m.iterator();
    while (it.next()) |e| {
        const s = sys.dupeZ(mem.gpa, mem.print("{s}={s}", .{ e.key_ptr.*, value.toDisplayString(e.value_ptr.*) })) catch continue;
        arr[i] = s.ptr;
        i += 1;
    }
    arr[i] = null;
    return @ptrCast(arr.ptr);
}

pub fn findExecutable(ip: *Interp, name: []const u8) ?[:0]const u8 {
    return cmdhash.find(ip, name, false);
}

const Limit = struct { flag: u8, res: @import("os.zig").linux.rlimit_resource, unit: u64, what: []const u8 };

/// Units follow bash: -f and -c count 512-byte blocks, -s -d -v -m -l kilobytes.
const limits = [_]Limit{
    .{ .flag = 'c', .res = .CORE, .unit = 512, .what = "core file size (blocks)" },
    .{ .flag = 'd', .res = .DATA, .unit = 1024, .what = "data seg size (kbytes)" },
    .{ .flag = 'f', .res = .FSIZE, .unit = 512, .what = "file size (blocks)" },
    .{ .flag = 'l', .res = .MEMLOCK, .unit = 1024, .what = "max locked memory (kbytes)" },
    .{ .flag = 'm', .res = .RSS, .unit = 1024, .what = "max memory size (kbytes)" },
    .{ .flag = 'n', .res = .NOFILE, .unit = 1, .what = "open files" },
    .{ .flag = 's', .res = .STACK, .unit = 1024, .what = "stack size (kbytes)" },
    .{ .flag = 't', .res = .CPU, .unit = 1, .what = "cpu time (seconds)" },
    .{ .flag = 'u', .res = .NPROC, .unit = 1, .what = "max user processes" },
    .{ .flag = 'v', .res = .AS, .unit = 1024, .what = "virtual memory (kbytes)" },
};

fn showLimit(l: Limit, hard: bool) void {
    var r: @import("os.zig").linux.rlimit = undefined;
    if (@import("os.zig").linux.errno(@import("os.zig").linux.getrlimit(l.res, &r)) != .SUCCESS) return;
    const v = if (hard) r.max else r.cur;
    if (v == std.math.maxInt(u64)) {
        sys.write(1, "unlimited\n");
    } else sys.write(1, mem.print("{d}\n", .{v / l.unit}));
}

/// ulimit [-H|-S] [-a] [-c|-d|-f|-l|-m|-n|-s|-t|-u|-v] [limit|unlimited]
fn cmdUlimit(ip: *Interp, argv: []const []const u8, span: Span) Error!u8 {
    var which: Limit = limits[2]; // -f, like bash
    var hard = false;
    var soft = false;
    var all = false;
    var value_arg: ?[]const u8 = null;
    var done = false;
    for (argv[1..]) |a| {
        if (!done and std.mem.eql(u8, a, "--")) {
            done = true;
            continue;
        }
        if (!done and a.len > 1 and a[0] == '-') {
            for (a[1..]) |f| {
                switch (f) {
                    'H' => hard = true,
                    'S' => soft = true,
                    'a' => all = true,
                    else => {
                        var found = false;
                        for (limits) |l| {
                            if (l.flag == f) {
                                which = l;
                                found = true;
                            }
                        }
                        if (!found) return badOption("ulimit", a);
                    },
                }
            }
        } else {
            if (value_arg != null) return badCount("ulimit", "too many arguments");
            value_arg = a;
        }
    }
    if (all) {
        for (limits) |l| {
            var r: @import("os.zig").linux.rlimit = undefined;
            if (@import("os.zig").linux.errno(@import("os.zig").linux.getrlimit(l.res, &r)) != .SUCCESS) continue;
            const v = if (hard) r.max else r.cur;
            const text = if (v == std.math.maxInt(u64)) "unlimited" else mem.print("{d}", .{v / l.unit});
            sys.write(1, mem.print("-{c}: {s: <28} {s}\n", .{ l.flag, l.what, text }));
        }
        return 0;
    }
    const text = value_arg orelse {
        showLimit(which, hard and !soft);
        return 0;
    };
    var r: @import("os.zig").linux.rlimit = undefined;
    _ = @import("os.zig").linux.getrlimit(which.res, &r);
    const new: u64 = if (std.mem.eql(u8, text, "unlimited")) std.math.maxInt(u64) else blk: {
        const n = std.fmt.parseInt(u64, text, 10) catch return ip.raise(span, "ulimit: invalid limit: {s}", .{text});
        break :blk std.math.mul(u64, n, which.unit) catch return ip.raise(span, "ulimit: limit too large: {s}", .{text});
    };
    // Neither flag sets both, as in bash.
    if (hard or !soft) r.max = new;
    if (soft or !hard) r.cur = new;
    if (!hard and !soft and r.cur > r.max) r.cur = r.max;
    if (@import("os.zig").linux.errno(@import("os.zig").linux.setrlimit(which.res, &r)) != .SUCCESS) {
        errOut("ulimit: cannot set limit: operation not permitted\n", .{});
        return 1;
    }
    return 0;
}

fn cmdUmask(ip: *Interp, argv: []const []const u8, span: Span) Error!u8 {
    const o = scanOpts(argv, "S");
    if (o.bad) |b| return badOption("umask", b);
    if (argv.len - o.first > 1) return badCount("umask", "too many arguments");
    if (argv.len == o.first) {
        const old = linux.syscall1(.umask, 0o022);
        _ = linux.syscall1(.umask, old);
        if (o.has('S')) {
            // The permissions the mask leaves: u=rwx,g=rx,o=rx.
            var buf: [24]u8 = undefined;
            var n: usize = 0;
            for ([_]u8{ 'u', 'g', 'o' }, 0..) |who, k| {
                const left: u3 = @truncate(~(old >> @intCast(6 - 3 * k)));
                if (k > 0) {
                    buf[n] = ',';
                    n += 1;
                }
                buf[n] = who;
                buf[n + 1] = '=';
                n += 2;
                if (left & 4 != 0) {
                    buf[n] = 'r';
                    n += 1;
                }
                if (left & 2 != 0) {
                    buf[n] = 'w';
                    n += 1;
                }
                if (left & 1 != 0) {
                    buf[n] = 'x';
                    n += 1;
                }
            }
            sys.write(1, mem.print("{s}\n", .{buf[0..n]}));
        } else sys.write(1, mem.print("{o:0>4}\n", .{old}));
        return 0;
    }
    const arg = argv[o.first];
    const m = std.fmt.parseInt(u32, arg, 8) catch return ip.raise(span, "umask: expected an octal mode, got {s}", .{arg});
    if (m > 0o777) return ip.raise(span, "umask: mode out of range: {s}", .{arg});
    _ = linux.syscall1(.umask, m);
    return 0;
}

/// `which [-a] NAME...`: where each name comes from, a function, a builtin or a program.
/// Without -a the first match is shown; -a lists every one (function, builtin, then each
/// PATH hit), like bash's `type -a`. Status 0 only when every name was found.
fn cmdWhich(ip: *Interp, argv: []const []const u8, span: Span) Error!u8 {
    var all = false;
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const a = argv[i];
        if (std.mem.eql(u8, a, "--help")) return builtinHelp(ip, "which", span);
        if (std.mem.eql(u8, a, "--")) {
            i += 1;
            break;
        }
        if (a.len > 1 and a[0] == '-') {
            for (a[1..]) |f| {
                if (f != 'a') return badOption("which", a);
                all = true;
            }
            continue;
        }
        break;
    }
    if (i >= argv.len) return badCount("which", "missing argument");
    var status: u8 = 0;
    for (argv[i..]) |name| {
        var found = false;
        if (ip.globals.lookup(name)) |v| {
            if (v.value == .func) {
                sys.write(1, mem.print("{s} is a function\n", .{name}));
                found = true;
            }
        }
        if ((all or !found) and findCommand(name) != null) {
            sys.write(1, mem.print("{s} is a builtin\n", .{name}));
            found = true;
        }
        if (all or !found) {
            if (std.mem.indexOfScalar(u8, name, '/') != null) {
                if (sys.isExecutable(mem.gpa, name)) {
                    sys.write(1, mem.print("{s} is {s}\n", .{ name, name }));
                    found = true;
                }
            } else if (all) {
                const path: []const u8 = if (ip.env_map.get("PATH")) |v| (if (v == .str) v.str else "") else "";
                var dirs = std.mem.splitScalar(u8, path, ':');
                while (dirs.next()) |dir| {
                    const cand = mem.print("{s}/{s}", .{ if (dir.len == 0) "." else std.mem.trimEnd(u8, dir, "/"), name });
                    if (sys.isExecutable(mem.gpa, cand)) {
                        sys.write(1, mem.print("{s} is {s}\n", .{ name, cand }));
                        found = true;
                    }
                }
            } else if (findExecutable(ip, name)) |p| {
                sys.write(1, mem.print("{s} is {s}\n", .{ name, p }));
                found = true;
            }
        }
        if (!found) {
            errOut("which: {s}: not found\n", .{name});
            status = 1;
        }
    }
    return status;
}

/// `command -v NAME` and `-V NAME`. Running a command (`command NAME ...`) is
/// handled when the command is resolved (exec.zig), so it never gets here.
fn cmdCommand(ip: *Interp, argv: []const []const u8, span: Span) Error!u8 {
    _ = span;
    if (argv.len < 2) return 0;
    const verbose = std.mem.eql(u8, argv[1], "-V");
    if (!verbose and !std.mem.eql(u8, argv[1], "-v")) return badOption("command", argv[1]);
    if (argv.len == 2) return badCount("command", "missing argument");
    var status: u8 = 0;
    for (argv[2..]) |name| {
        const is_func = if (ip.globals.lookup(name)) |v| v.value == .func else false;
        if (is_func) {
            sys.write(1, if (verbose) mem.print("{s} is a function\n", .{name}) else mem.print("{s}\n", .{name}));
        } else if (findCommand(name) != null) {
            sys.write(1, if (verbose) mem.print("{s} is a builtin\n", .{name}) else mem.print("{s}\n", .{name}));
        } else if (findExecutable(ip, name)) |path| {
            sys.write(1, if (verbose) mem.print("{s} is {s}\n", .{ name, path }) else mem.print("{s}\n", .{path}));
        } else {
            if (verbose) errOut("command: {s}: not found\n", .{name});
            status = 1;
        }
    }
    return status;
}

// ========================================================= standard library

fn native(comptime name: []const u8, comptime min: u8, comptime max: u8, comptime f: value.NativeFn) value.Native {
    return .{ .name = name, .call = f, .min_args = min, .max_args = max };
}

const many: u8 = 255;

const natives = [_]value.Native{
    native("assert", 1, 2, nAssert),
    native("print", 0, many, nPrint),
    native("printErr", 0, many, nPrintErr),
    native("regex", 1, 2, nRegex),
    native("input", 0, 1, nInput),
    native("type", 1, 1, nType),
    native("int", 1, 2, nInt),
    native("float", 1, 1, nFloat),
    native("str", 1, 1, nStr),
    native("bool", 1, 1, nBool),
    native("isInstance", 2, 2, nIsInstance),
    native("len", 1, 1, nLen),
    native("map", 2, 2, nMap),
    native("exists", 1, 1, nExists),
    native("isFile", 1, 1, nIsFile),
    native("isDir", 1, 1, nIsDir),
    native("isLink", 1, 1, nIsLink),
    native("glob", 1, 1, nGlob),
    native("cwd", 0, 0, nCwd),
    native("exit", 0, 1, nExit),
    native("error", 1, 1, nError),
    native("trap", 1, 2, nTrap),
    native("kill", 1, 2, nKill),
    native("sleep", 1, 1, nSleep),
    native("readStdin", 0, 0, nReadStdin),
};

// ------------------------------------------------------------------ groups

const GroupDef = struct { name: []const u8, members: []const value.Native };

const hash_members = [_]value.Native{
    native("hash.sha256", 1, 1, glue.sha256),
    native("hash.sha256File", 1, 1, glue.sha256File),
    native("hash.hmac", 3, 3, textx.hmac),
} ++ encode.hash_natives;

const group_defs = [_]GroupDef{
    .{ .name = "std", .members = &.{} },
    .{ .name = "flow", .members = &.{
    native("flow.retry", 2, 3, glue.retry),
    native("flow.waitFor", 2, 3, glue.waitFor),
    native("flow.timeout", 2, 2, glue.timeout),
    } },
    .{ .name = "debug", .members = &.{
    native("debug.gc", 0, 0, testing.collect),
    native("debug.noLeak", 1, 2, testing.noLeak),
    native("debug.gcStress", 2, 2, testing.gcStress),
    native("debug.breakpoint", 0, 0, nBreakpoint),
    native("debug.pipeStatus", 0, 0, nPipeStatus),
    } },
    .{ .name = "file", .members = &.{
    native("file.tempDir", 0, 0, testing.tempDir),
    native("file.tempFile", 0, 1, testing.tempFile),
    native("file.read", 1, 1, nReadFile),
    native("file.readAt", 3, 3, nReadAt),
    native("file.write", 2, 2, nWriteFile),
    native("file.append", 2, 2, nAppendFile),
    native("file.lines", 0, 1, nReadLines),
    native("file.mkdir", 1, 1, filex.mkdir),
    native("file.lock", 2, 3, filex.lock),
    native("file.copy", 2, 2, filex.copy),
    native("file.move", 2, 2, filex.move),
    native("file.remove", 1, 1, filex.remove),
    native("file.list", 1, 1, filex.list),
    native("file.walk", 1, 2, filex.walk),
    native("file.chmod", 2, 2, filex.chmod),
    native("file.chown", 3, 3, filex.chown),
    native("file.symlink", 2, 2, filex.symlink),
    native("file.readLink", 1, 1, filex.readLink),
    native("file.touch", 1, 2, filex.touch),
    } },
    .{ .name = "list", .members = &.{
    native("list.push", 2, 2, nPush),
    native("list.pop", 1, 1, nPop),
    native("list.insert", 3, 3, lib.insert),
    native("list.remove", 2, 2, lib.remove),
    native("list.indexOf", 2, 2, lib.indexOf),
    native("list.collect", 1, 1, nCollect),
    native("list.repeat", 2, 2, textx.listRepeat),
    native("list.range", 2, 3, textx.listRange),
    native("list.sum", 1, 1, basics.listSum),
    native("list.any", 2, 2, textx.listAny),
    native("list.find", 2, 2, textx.listFind),
    native("list.merge", 1, many, textx.listMerge),
    native("list.contains", 2, 2, textx.listContains),
    native("list.sort", 1, many, textx.listSort),
    native("list.reverse", 1, 1, textx.listReverse),
    native("list.unique", 1, many, textx.listUnique),
    native("list.shuffle", 1, 1, lib.listShuffle),
    native("list.sample", 2, 2, lib.listSample),
    native("list.flatten", 1, many, textx.listFlatten),
    native("list.zip", 2, 2, textx.listZip),
    native("list.chunk", 2, 2, textx.listChunk),
    native("list.keys", 1, 1, nKeys),
    native("list.values", 1, 1, nValues),
    } },
    .{ .name = "text", .members = &.{
    native("text.split", 1, 3, textx.split),
    native("text.cut", 2, 2, textx.cut),
    native("text.contains", 2, 2, textx.textContains),
    native("text.indexOf", 2, 2, textx.textIndexOf),
    native("text.count", 2, 2, textx.textCount),
    native("text.padLeft", 2, 3, textx.textPadLeft),
    native("text.padRight", 2, 3, textx.textPadRight),
    native("text.center", 2, 3, textx.textCenter),
    native("text.title", 1, 1, textx.textTitle),
    native("text.reverse", 1, 1, textx.textReverse),
    native("text.lines", 1, 1, textx.textLines),
    native("text.fit", 2, 3, textx.fit),
    native("text.encode", 2, 2, textx.encode),
    native("text.decode", 2, 2, textx.decode),
    native("text.regexEscape", 1, 1, textx.regexEscape),
    native("text.trimStart", 1, 2, textx.trimStart),
    native("text.trimEnd", 1, 2, textx.trimEnd),
    native("text.trimPrefix", 2, 2, textx.trimPrefix),
    native("text.trimSuffix", 2, 2, textx.trimSuffix),
    native("text.join", 2, 2, nJoin),
    native("text.trim", 1, 2, textx.trim),
    native("text.slice", 2, 3, basics.slice),
    native("text.repeat", 2, 2, basics.repeat),
    native("text.dos2unix", 1, 1, basics.dos2unix),
    native("text.unix2dos", 1, 1, basics.unix2dos),
    native("text.ord", 1, 1, basics.ord),
    native("text.chr", 1, 1, basics.chr),
    native("text.startsWith", 2, 2, nStartsWith),
    native("text.endsWith", 2, 2, nEndsWith),
    native("text.replace", 3, 4, nReplace),
    native("text.upper", 1, 2, nUpper),
    native("text.lower", 1, 2, nLower),
    native("text.shellQuote", 1, 1, nShellQuote),
    native("text.chars", 1, 1, lib.charsOf),
    native("text.width", 1, 1, lib.widthOf),
    native("text.toAscii", 1, 2, ascii.toAscii),
    native("text.fromAscii", 1, 2, ascii.fromAscii),
    native("text.isAscii", 1, 1, ascii.isAscii),
    native("text.isUtf8", 1, 1, ascii.isUtf8),
    native("text.nonAscii", 1, 1, ascii.nonAscii),
    } },
    .{ .name = "ffi", .members = &ffix.natives },
    .{ .name = "path", .members = &.{
        native("path.base", 1, 1, nBaseName),
        native("path.dir", 1, 1, nDirName),
        native("path.short", 1, 1, nShortPath),
        native("path.join", 1, many, lib.pathJoin),
        native("path.type", 1, 1, nPathType),
        native("path.ext", 1, 1, pathx.pathExt),
        native("path.stem", 1, 1, pathx.pathStem),
        native("path.match", 2, 2, pathx.pathMatch),
        native("path.abs", 1, 1, sysinfo.pathAbs),
        native("path.clean", 1, 1, sysinfo.pathClean),
        native("path.relative", 2, 2, sysinfo.pathRelative),
        native("path.expand", 1, 1, sysinfo.pathExpand),
        native("path.stat", 1, 2, sysinfo.pathStat),
    } },
    .{ .name = "json", .members = &.{
        native("json.parse", 1, 1, formats.jsonParse),
        native("json.stringify", 1, 2, formats.jsonStringify),
        native("json.load", 1, 1, formats.jsonLoad),
        native("json.save", 2, 3, formats.jsonSave),
    } },
    .{ .name = "toml", .members = &.{
        native("toml.parse", 1, 1, formats.tomlParse),
        native("toml.stringify", 1, 1, formats.tomlStringify),
        native("toml.load", 1, 1, formats.tomlLoad),
        native("toml.save", 2, 2, formats.tomlSave),
    } },
    .{ .name = "ziggy", .members = &.{
        native("ziggy.parse", 1, 1, formats.ziggyParse),
        native("ziggy.stringify", 1, 2, formats.ziggyStringify),
        native("ziggy.load", 1, 1, formats.ziggyLoad),
        native("ziggy.save", 2, 3, formats.ziggySave),
    } },
    .{ .name = "yaml", .members = &.{
        native("yaml.parse", 1, 1, formats.yamlParse),
        native("yaml.stringify", 1, 1, formats.yamlStringify),
        native("yaml.load", 1, 1, formats.yamlLoad),
        native("yaml.save", 2, 2, formats.yamlSave),
    } },
    .{ .name = "xml", .members = &.{
        native("xml.parse", 1, 1, formats.xmlParse),
        native("xml.stringify", 1, 2, formats.xmlStringify),
        native("xml.load", 1, 1, formats.xmlLoad),
        native("xml.save", 2, 3, formats.xmlSave),
    } },
    .{ .name = "module", .members = &.{
        native("module.help", 1, 1, help.registerEntry),
    } },
    .{ .name = "plist", .members = &.{
        native("plist.parse", 1, 1, formats.plistParse),
        native("plist.load", 1, 1, formats.plistLoad),
    } },
    .{ .name = "csv", .members = &.{
        native("csv.parse", 1, 2, formats.csvParse),
        native("csv.stringify", 1, 1, formats.csvStringify),
        native("csv.load", 1, 2, formats.csvLoad),
        native("csv.save", 2, 2, formats.csvSave),
    } },
    .{ .name = "tsv", .members = &.{
        native("tsv.parse", 1, 2, formats.tsvParse),
        native("tsv.stringify", 1, 1, formats.tsvStringify),
        native("tsv.load", 1, 2, formats.tsvLoad),
        native("tsv.save", 2, 2, formats.tsvSave),
    } },
    .{ .name = "zsv", .members = &.{
        native("zsv.parse", 1, 2, formats.zsvParse),
        native("zsv.stringify", 1, 2, formats.zsvStringify),
        native("zsv.load", 1, 2, formats.zsvLoad),
        native("zsv.save", 2, 3, formats.zsvSave),
        native("zsv.schema", 1, 1, formats.zsvSchema),
    } },
    .{ .name = "time", .members = &.{
        native("time.now", 0, 0, lib.timeNow),
        native("time.at", 1, 2, timex.at),
        native("time.parse", 1, 2, timex.parse),
        native("time.format", 0, 3, timex.format),
        native("time.measure", 1, 1, nTime),
        native("time.duration", 1, 1, glue.duration),
        native("time.since", 1, 1, glue.since),
        native("time.when", 1, 1, glue.when),
        native("time.monotonic", 0, 0, timex.monotonic),
        native("time.add", 2, 3, timex.add),
        native("time.truncate", 2, 3, timex.truncate),
        native("time.fromFiletime", 1, 1, glue.fromFiletime),
        native("time.toFiletime", 1, 1, glue.toFiletime),
        native("time.fromDos", 1, 1, glue.fromDos),
        native("time.toDos", 1, 1, glue.toDos),
        native("time.formatDuration", 1, 1, basics.formatDuration),
    } },
    .{ .name = "complete", .members = &.{
        native("complete.kind", 1, 2, argcomplete.completeKind),
    } },
    .{ .name = "sys", .members = &.{
        native("sys.hostName", 0, 0, nHostName),
        native("sys.pid", 0, 0, nPid),
        native("sys.uuid", 0, 0, lib.uuid),
        native("sys.user", 0, 0, lib.user),
        native("sys.uid", 0, 0, lib.sysUid),
        native("sys.isRoot", 0, 0, lib.isRoot),
        native("sys.scriptDir", 0, 0, lib.scriptDir),
        native("sys.exe", 0, 0, lib.exePath),
        native("sys.ppid", 0, 0, sysinfo.ppid),
        native("sys.os", 0, 0, sysinfo.os),
        native("sys.platform", 0, 0, sysinfo.platform),
        native("sys.which", 1, 1, sysinfo.which),
        native("sys.arch", 0, 0, sysinfo.arch),
        native("sys.version", 0, 0, version.get),
        native("sys.requires", 1, 1, version.requires),
        native("sys.kernel", 0, 0, sysinfo.kernel),
        native("sys.cpuCount", 0, 0, sysinfo.cpuCount),
        native("sys.memory", 0, 0, sysinfo.memory),
        native("sys.uptime", 0, 0, sysinfo.uptime),
        native("sys.loadavg", 0, 0, sysinfo.loadavg),
        native("sys.mounts", 0, 0, sysinfo.mounts),
        native("sys.users", 0, 0, sysinfo.users),
        native("sys.groups", 0, 0, sysinfo.groups),
        native("sys.services", 0, 0, services.list),
    } },
    .{ .name = "envfile", .members = &.{
        native("envfile.parse", 1, 1, textfiles.envfileParse),
        native("envfile.stringify", 1, 1, textfiles.envfileStringify),
        native("envfile.load", 1, 1, textfiles.envfileLoad),
        native("envfile.save", 2, 2, textfiles.envfileSave),
    } },
    .{ .name = "ini", .members = &.{
        native("ini.parse", 1, 2, textfiles.iniParseFn),
        native("ini.stringify", 1, 1, textfiles.iniStringify),
        native("ini.load", 1, 2, textfiles.iniLoad),
        native("ini.save", 2, 2, textfiles.iniSave),
    } },
    .{ .name = "table", .members = &.{
        native("table.parse", 1, 2, textfiles.tableParse),
    } },
    .{ .name = "bytes", .members = &.{
        native("bytes.len", 1, 1, nByteLen),
        native("bytes.random", 1, 1, lib.bytesRandom),
        native("bytes.slice", 2, 3, nByteSlice),
        native("bytes.formatSize", 1, 2, basics.formatSize),
        bytesx.natives[0],
        bytesx.natives[1],
        bytesx.natives[2],
        bytesx.natives[3],
        bytesx.natives[4],
        bytesx.natives[5],
        bytesx.natives[6],
        bytesx.natives[7],
        bytesx.natives[8],
        bytesx.natives[9],
        bytesx.natives[10],
    } },
    .{ .name = "term", .members = &.{
        native("term.readPassword", 0, 1, nReadPassword),
        native("term.expandPrompt", 1, 1, nExpandPrompt),
        native("term.isTerminal", 0, 0, screen.isTerminal),
        native("term.size", 0, 0, screen.size),
        native("term.write", 1, 2, screen.write),
        native("term.writeRaw", 1, 1, screen.writeRaw),
        native("term.style", 2, 2, screen.style),
        native("term.moveTo", 2, 2, screen.moveTo),
        native("term.bind", 2, 2, screen.bind),
        native("term.unbind", 1, 1, screen.unbind),
        native("term.bindings", 0, 0, screen.bindings),
        native("term.clear", 0, 0, screen.clear),
        native("term.cursor", 1, 1, screen.cursor),
        native("term.screen", 1, 1, screen.screenOf),
        native("term.readKey", 0, 2, screen.readKey),
        native("term.readBytes", 0, 2, screen.readBytes),
        native("term.mouse", 1, 1, screen.mouse),
        native("term.hasGraphics", 0, 0, graphics.hasGraphics),
        native("term.level", 0, 0, graphics.termLevel),
        native("term.info", 0, 0, graphics.termInfo),
        native("term.image", 1, 2, graphics.image),
        native("term.placeImage", 1, 2, graphics.placeImage),
        native("term.deleteImage", 1, 1, graphics.deleteImage),
        native("term.deleteImages", 0, 1, graphics.deleteImages),
        native("term.placeholder", 2, 2, graphics.placeholder),
        native("term.addFrame", 2, 3, graphics.addFrame),
        native("term.animate", 2, 2, graphics.animate),
        native("term.composeFrames", 3, 4, graphics.composeFrames),
    } },
    .{ .name = "ui", .members = &ui.natives },
    .{ .name = "math", .members = &.{
        native("math.min", 1, many, lib.min),
        native("math.max", 1, many, lib.max),
        native("math.abs", 1, 1, lib.abs),
        native("math.floor", 1, 1, lib.floor),
        native("math.ceil", 1, 1, lib.ceil),
        native("math.round", 1, 2, lib.round),
        native("math.random", 0, 2, lib.random),
        native("math.hex", 1, 2, lib.hex),
        native("math.oct", 1, 2, lib.oct),
        native("math.bin", 1, 2, lib.bin),
        native("math.seed", 0, 1, lib.seed),
        native("math.sum", 1, 1, basics.sum),
        native("math.avg", 1, 1, basics.avg),
        native("math.median", 1, 1, basics.median),
        native("math.stddev", 1, 1, basics.stddev),
        mathx.natives[0],
        mathx.natives[1],
        mathx.natives[2],
        mathx.natives[3],
        mathx.natives[4],
        mathx.natives[5],
        mathx.natives[6],
        mathx.natives[7],
        mathx.natives[8],
        mathx.natives[9],
        mathx.natives[10],
        mathx.natives[11],
        mathx.natives[12],
        mathx.natives[13],
        mathx.natives[14],
        mathx.natives[15],
        mathx.natives[16],
        mathx.natives[17],
        mathx.natives[18],
        mathx.natives[19],
    } },
    .{ .name = "cli", .members = &.{
        native("cli.parse", 1, 2, lib.cliParse),
    } },
    .{ .name = "testing", .members = &testing.natives },
    .{ .name = "log", .members = &log.natives },
    .{ .name = "pty", .members = &pty.natives },
    .{ .name = "gfx", .members = &gfx.natives },
    .{ .name = "hash", .members = &hash_members },
    .{ .name = "base64", .members = &encode.base64_natives },
    .{ .name = "url", .members = &encode.url_natives },
};

var groups: [group_defs.len]?*value.Group = @splat(null);

/// Where each group is in `group_defs`: a name is looked up on every `gfx.rect(...)`, `math.min(...)` and the like.
const group_index = blk: {
    @setEvalBranchQuota(100_000);
    var pairs: [group_defs.len]struct { []const u8, u8 } = undefined;
    for (group_defs, 0..) |g, i| pairs[i] = .{ g.name, @intCast(i) };
    break :blk std.StaticStringMap(u8).initComptime(pairs);
};

pub fn isGroup(name: []const u8) bool {
    return group_index.has(name);
}

pub fn groupNames() []const GroupDef {
    return &group_defs;
}

/// The built-in group called `name`, made on first use.
pub fn findGroup(name: []const u8) ?*value.Group {
    const at = group_index.get(name) orelse return null;
    {
        const def = &group_defs[at];
        const slot = &groups[at];
        if (slot.*) |g| return g;
        const g = mem.gpa.create(value.Group) catch @panic("out of memory");
        g.* = .{ .name = def.name };
        for (def.members) |*n| {
            g.members.put(mem.gpa, n.name[def.name.len + 1 ..], .{ .native = n }) catch @panic("out of memory");
        }
        if (std.mem.eql(u8, def.name, "std")) {
            // Every other group, under its name: the way back to one a script hid.
            for (&group_defs) |*other| {
                if (std.mem.eql(u8, other.name, "std")) continue;
                if (findGroup(other.name)) |og| g.members.put(mem.gpa, other.name, .{ .group = og }) catch @panic("out of memory");
            }
        }
        if (std.mem.eql(u8, def.name, "ffi")) {
            if (ffix.pointer_class) |c| g.members.put(mem.gpa, "Pointer", .{ .class = c }) catch @panic("out of memory");
            if (ffix.library_class) |c| g.members.put(mem.gpa, "Library", .{ .class = c }) catch @panic("out of memory");
        }
        if (std.mem.eql(u8, def.name, "math")) {
            for (mathx.constants) |c| g.members.put(mem.gpa, c.name, .{ .float = c.v }) catch @panic("out of memory");
        }
        slot.* = g;
        return g;
    }
}

/// Where a function that used to be global went.
/// A function that is gone, and what to write instead.
pub fn removed(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "printf")) return "format inside the string: `print(\"${price:.2f}\")`, or `write(...)` for no newline";
    if (std.mem.eql(u8, name, "sprintf")) return "a string formats its own values: `\"${price:.2f}\"`";
    return null;
}

pub fn renamed(name: []const u8) ?[]const u8 {
    const moves = [_][2][]const u8{
        .{ "baseName", "path.base" },             .{ "dirName", "path.dir" },
        .{ "shortPath", "path.short" },           .{ "jsonParse", "json.parse" },
        .{ "jsonStringify", "json.stringify" },   .{ "now", "time.now" },
        .{ "date", "time.format" },               .{ "hostName", "sys.hostName" },
        .{ "pid", "sys.pid" },                    .{ "byteLen", "bytes.len" },
        .{ "byteSlice", "bytes.slice" },          .{ "readPassword", "term.readPassword" },
        .{ "expandPrompt", "term.expandPrompt" }, .{ "readLine", "input" },
        .{ "testing.tempDir", "file.tempDir" }, .{ "testing.tempFile", "file.tempFile" }, .{ "testing.gc", "debug.gc" }, .{ "testing.noLeak", "debug.noLeak" }, .{ "testing.gcStress", "debug.gcStress" },
        .{ "breakpoint", "debug.breakpoint" }, .{ "pipeStatus", "debug.pipeStatus" }, .{ "retry", "flow.retry" }, .{ "waitFor", "flow.waitFor" }, .{ "timeout", "flow.timeout" },
        .{ "readFile", "file.read" }, .{ "writeFile", "file.write" }, .{ "appendFile", "file.append" }, .{ "readLines", "file.lines" },
        .{ "push", "list.push" }, .{ "pop", "list.pop" }, .{ "insert", "list.insert" }, .{ "remove", "list.remove" }, .{ "indexOf", "list.indexOf" }, .{ "collect", "list.collect" }, .{ "keys", "list.keys" }, .{ "values", "list.values" },
        .{ "split", "text.split" }, .{ "join", "text.join" }, .{ "trim", "text.trim" }, .{ "slice", "text.slice" }, .{ "repeat", "text.repeat" }, .{ "ord", "text.ord" }, .{ "chr", "text.chr" }, .{ "startsWith", "text.startsWith" }, .{ "endsWith", "text.endsWith" }, .{ "replace", "text.replace" }, .{ "upper", "text.upper" }, .{ "lower", "text.lower" }, .{ "shellQuote", "text.shellQuote" }, .{ "chars", "text.chars" }, .{ "width", "text.width" }, .{ "toAscii", "text.toAscii" }, .{ "fromAscii", "text.fromAscii" }, .{ "isAscii", "text.isAscii" }, .{ "isUtf8", "text.isUtf8" }, .{ "nonAscii", "text.nonAscii" },
    };
    for (moves) |m| if (std.mem.eql(u8, m[0], name)) return m[1];
    return null;
}

const native_index = blk: {
    @setEvalBranchQuota(100_000);
    var pairs: [natives.len]struct { []const u8, u16 } = undefined;
    for (natives, 0..) |n, i| pairs[i] = .{ n.name, @intCast(i) };
    break :blk std.StaticStringMap(u16).initComptime(pairs);
};

/// The global function called `name`.
pub fn find(name: []const u8) ?*const value.Native {
    return &natives[native_index.get(name) orelse return null];
}

pub fn nativeNames() []const value.Native {
    return &natives;
}

// ----------------------------------------------------------------- helpers

fn nBreakpoint(ip: *Interp, _: []const Value, span: Span) Error!Value {
    try @import("debug.zig").breakpointCall(ip, span);
    return .null_;
}

fn nAssert(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .bool_) return ip.raise(span, "assert() needs a bool, got {s}", .{args[0].typeName()});
    if (args[0].bool_) return .null_;
    if (args.len < 2 or args[1] == .null_) return ip.raise(span, "assertion failed", .{});
    return ip.raise(span, "assertion failed: {s}", .{value.toDisplayString(args[1])});
}

fn needStr(ip: *Interp, v: Value, span: Span, what: []const u8) Error![]const u8 {
    if (v != .str) return ip.raise(span, "{s} must be a string, got {s}", .{ what, v.typeName() });
    return v.str;
}

fn needInt(ip: *Interp, v: Value, span: Span, what: []const u8) Error!i64 {
    if (v != .int) return ip.raise(span, "{s} must be an int, got {s}", .{ what, v.typeName() });
    return v.int;
}

fn needArray(ip: *Interp, v: Value, span: Span, what: []const u8) Error!*value.Array {
    if (v == .seq) return ip.raise(span, "{s} must be an array, got a sequence; use list.collect() first", .{what});
    if (v != .array) return ip.raise(span, "{s} must be an array, got {s}", .{ what, v.typeName() });
    return v.array;
}

pub fn joinArgs(ip: *Interp, args: []const Value, span: Span) Error![]const u8 {
    var buf: std.ArrayList(u8) = .empty;
    for (args, 0..) |a, i| {
        if (i > 0) buf.append(mem.gpa, ' ') catch {};
        if (a == .object) buf.appendSlice(mem.gpa, try ip.textOf(a, span)) catch {} else value.display(&buf, a, false);
    }
    return buf.items;
}

// ------------------------------------------------------------------ output

fn nPrint(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return output(ip, try joinArgs(ip, args, span), span);
}

pub fn output(ip: *Interp, text: []const u8, span: Span) Error!Value {
    if (text.len > 0) sys.partial_line = text[text.len - 1] != '\n';
    sys.writeAll(1, text) catch return ip.raise(span, "cannot write to standard output: {s}", .{sys.errnoText()});
    return .null_;
}

fn nPrintErr(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const text = try joinArgs(ip, args, span);
    if (text.len > 0) sys.partial_line = text[text.len - 1] != '\n';
    sys.write(2, text);
    return .null_;
}

// ------------------------------------------------------------------- input

fn nInput(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args.len > 0) sys.write(1, try needStr(ip, args[0], span, "input: the prompt"));
    term.lineModes();
    defer term.keyModes();
    return withoutCr(try readInput());
}

/// CR LF ends a line as LF does.
fn withoutCr(line: Value) Value {
    if (line == .str and std.mem.endsWith(u8, line.str, "\r")) return .{ .str = line.str[0 .. line.str.len - 1] };
    return line;
}

fn readInput() Error!Value {
    var line: std.ArrayList(u8) = .empty;
    var b: [1]u8 = undefined;
    var got_any = false;
    while (true) {
        if (term.takeTyped()) |t| {
            b[0] = t;
            if (t == '\r') b[0] = '\n';
        } else if ((sys.read(0, &b) catch break) == 0) break;
        got_any = true;
        if (b[0] == '\n') return .{ .str = line.items };
        line.append(mem.gpa, b[0]) catch @panic("out of memory");
    }
    if (!got_any) return .null_;
    return .{ .str = line.items };
}

fn nReadPassword(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const prompt = if (args.len > 0) try needStr(ip, args[0], span, "term.readPassword: the prompt") else "";
    term.lineModes();
    defer term.keyModes();
    var saved: linux.termios = undefined;
    const have_tty = linux.errno(linux.tcgetattr(0, &saved)) == .SUCCESS;
    if (have_tty) {
        var raw = saved;
        raw.lflag.ECHO = false;
        // Discards what was typed before; the prompt comes after, so an
        // answer to it is never discarded.
        _ = linux.tcsetattr(0, .FLUSH, &raw);
    }
    sys.write(2, prompt);
    const v = withoutCr(try readInput());
    if (have_tty) {
        _ = linux.tcsetattr(0, .FLUSH, &saved);
        sys.write(2, "\n");
    }
    return v;
}

// ------------------------------------------------------------------- types

fn nType(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = ip;
    _ = span;
    return .{ .str = args[0].typeName() };
}

/// `1_000` is a number, `_1`, `1_` and `1__0` are not: an underscore stands between two digits.
fn underscoresOk(t: []const u8) bool {
    for (t, 0..) |c, i| {
        if (c != '_') continue;
        const before = i > 0 and std.ascii.isAlphanumeric(t[i - 1]);
        const after = i + 1 < t.len and std.ascii.isAlphanumeric(t[i + 1]);
        if (!before or !after) return false;
    }
    return true;
}

fn nInt(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args.len == 2) {
        // int(s, base): digits only, with no `0x`-style prefix.
        const s = try needStr(ip, args[0], span, "int: the text");
        const base = try needInt(ip, args[1], span, "int: the base");
        if (base < 2 or base > 36) return ip.raise(span, "int(): base {d} is not between 2 and 36", .{base});
        const t = std.mem.trim(u8, s, " \t\n");
        const clean = std.mem.replaceOwned(u8, mem.gpa, t, "_", "") catch @panic("out of memory");
        const v = (if (underscoresOk(t)) std.fmt.parseInt(i64, clean, @intCast(base)) else error.InvalidCharacter) catch return ip.raiseHint(.conversion, "", span, "cannot convert \"{s}\" to int in base {d}", .{ s, base });
        return .{ .int = v };
    }
    switch (args[0]) {
        .int => return args[0],
        .float => |f| {
            // An int is -2^63 up to, not including, 2^63; NaN and the infinities fail the same test.
            if (!(f >= -0x1p63 and f < 0x1p63)) return ip.raiseHint(.conversion, "", span, "cannot convert {d} to int", .{f});
            return .{ .int = @intFromFloat(f) };
        },
        .bool_ => |b| return .{ .int = @intFromBool(b) },
        .str => |s| {
            const t = std.mem.trim(u8, s, " \t\n");
            const clean = std.mem.replaceOwned(u8, mem.gpa, t, "_", "") catch @panic("out of memory");
            const v = (if (underscoresOk(t)) std.fmt.parseInt(i64, clean, 0) else error.InvalidCharacter) catch return ip.raiseHint(.conversion, "", span, "cannot convert \"{s}\" to int", .{s});
            return .{ .int = v };
        },
        else => return ip.raiseHint(.conversion, "", span, "cannot convert {s} to int", .{args[0].typeName()}),
    }
}

fn nFloat(ip: *Interp, args: []const Value, span: Span) Error!Value {
    switch (args[0]) {
        .float => return args[0],
        .int => |i| return .{ .float = @floatFromInt(i) },
        .str => |s| {
            const v = std.fmt.parseFloat(f64, std.mem.trim(u8, s, " \t\n")) catch return ip.raiseHint(.conversion, "", span, "cannot convert \"{s}\" to float", .{s});
            return .{ .float = v };
        },
        else => return ip.raiseHint(.conversion, "", span, "cannot convert {s} to float", .{args[0].typeName()}),
    }
}

fn nStr(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return .{ .str = try ip.textOf(args[0], span) };
}

fn nBool(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = ip;
    _ = span;
    return .{ .bool_ = switch (args[0]) {
        .null_ => false,
        .bool_ => |b| b,
        .int => |i| i != 0,
        .float => |f| f != 0,
        .str => |s| s.len > 0,
        .array => |a| a.items.items.len > 0,
        .map => |m| m.m.count() > 0,
        else => true,
    } };
}

fn nIsInstance(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[1] != .class) return ip.raise(span, "isInstance needs a class as its second argument, got {s}", .{args[1].typeName()});
    if (args[0] != .object) return .{ .bool_ = false };
    return .{ .bool_ = args[0].object.class.isSubclassOf(args[1].class) };
}

// ------------------------------------------------------------- collections

fn nLen(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return .{ .int = @intCast(switch (args[0]) {
        .str => |s| chars.count(s),
        .array => |a| a.items.items.len,
        .map => |m| m.m.count(),
        else => return ip.raiseHint(.argument_type, if (args[0] == .null_)
            "it is null: a name that was never set or a key that is missing; check it, or give a fallback such as `x orelse \"\"`"
        else
            "len() takes text, a list or a map; for the digits of a number use `len(str(n))`", span, "len() does not apply to {s}", .{args[0].typeName()}),
    }) };
}

fn nPush(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const a = try needArray(ip, args[0], span, "list.push: the first argument");
    a.items.append(mem.gpa, args[1]) catch @panic("out of memory");
    return .null_;
}

fn nPop(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const a = try needArray(ip, args[0], span, "list.pop: the first argument");
    if (a.items.items.len == 0) return ip.raise(span, "list.pop() on an empty array", .{});
    return a.items.pop().?;
}

fn nKeys(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .map) return ip.raise(span, "list.keys() needs a map, got {s}", .{args[0].typeName()});
    const out = Value.newArray();
    for (args[0].map.m.keys()) |k| out.items.append(mem.gpa, .{ .str = k }) catch @panic("out of memory");
    return .{ .array = out };
}

fn nValues(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .map) return ip.raise(span, "list.values() needs a map, got {s}", .{args[0].typeName()});
    const out = Value.newArray();
    for (args[0].map.m.values()) |v| out.items.append(mem.gpa, v) catch @panic("out of memory");
    return .{ .array = out };
}

pub fn compare(ip: *Interp, a: Value, b: Value, cmp: ?Value, span: Span) Error!i64 {
    if (cmp) |f| {
        const r = try ip.callValue(f, &.{ a, b }, span);
        return switch (r) {
            .int => |i| i,
            .float => |x| if (x < 0) -1 else if (x > 0) @as(i64, 1) else 0,
            else => ip.raise(span, "sort comparison must return an int, got {s}", .{r.typeName()}),
        };
    }
    if (a == .datetime and b == .datetime) {
        const o = datetime.order(a.datetime.*, b.datetime.*, lib.tzOf(ip)) orelse
            return ip.raise(span, "cannot compare a time of day with a date", .{});
        return switch (o) {
            .lt => -1,
            .eq => 0,
            .gt => 1,
        };
    }
    if (a == .str and b == .str) {
        return switch (std.mem.order(u8, a.str, b.str)) {
            .lt => -1,
            .eq => 0,
            .gt => 1,
        };
    }
    const fa: ?f64 = switch (a) {
        .int => |i| @floatFromInt(i),
        .float => |f| f,
        else => null,
    };
    const fb: ?f64 = switch (b) {
        .int => |i| @floatFromInt(i),
        .float => |f| f,
        else => null,
    };
    if (a == .int and b == .int) return if (a.int < b.int) -1 else if (a.int > b.int) @as(i64, 1) else 0;
    if (fa != null and fb != null) return if (fa.? < fb.?) -1 else if (fa.? > fb.?) @as(i64, 1) else 0;
    return ip.raise(span, "cannot sort {s} and {s} together without a comparison function", .{ a.typeName(), b.typeName() });
}

pub fn mergeSort(ip: *Interp, items: []Value, tmp: []Value, cmp: ?Value, span: Span) Error!void {
    if (items.len < 2) return;
    const mid = items.len / 2;
    try mergeSort(ip, items[0..mid], tmp[0..mid], cmp, span);
    try mergeSort(ip, items[mid..], tmp[mid..], cmp, span);
    var i: usize = 0;
    var j: usize = mid;
    var k: usize = 0;
    while (i < mid and j < items.len) : (k += 1) {
        if ((try compare(ip, items[j], items[i], cmp, span)) < 0) {
            tmp[k] = items[j];
            j += 1;
        } else {
            tmp[k] = items[i];
            i += 1;
        }
    }
    while (i < mid) : ({
        i += 1;
        k += 1;
    }) tmp[k] = items[i];
    while (j < items.len) : ({
        j += 1;
        k += 1;
    }) tmp[k] = items[j];
    @memcpy(items, tmp[0..items.len]);
}

fn needCallable(ip: *Interp, f: Value, span: Span) Error!void {
    switch (f) {
        .func, .native, .bound, .class => {},
        else => return ip.notCallable(span, f),
    }
}

fn nCollect(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return switch (args[0]) {
        .seq => |q| seq.collect(ip, q, span),
        .array => |a| value.arrayOf(a.items.items),
        else => ip.raise(span, "list.collect() needs a sequence or an array, got {s}", .{args[0].typeName()}),
    };
}

fn nMap(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] == .seq) {
        try needCallable(ip, args[1], span);
        return seq.layer(ip, .map, args[0].seq, args[1], span);
    }
    const a = try needArray(ip, args[0], span, "map: the first argument");
    const out = Value.newArray();
    for (a.items.items) |item| out.items.append(mem.gpa, try ip.callValue(args[1], &.{item}, span)) catch @panic("out of memory");
    return .{ .array = out };
}

// ----------------------------------------------------------------- strings

/// `substr(s, start, length)`: the same as `s[start..][0..length]`.
/// The `start` and `length` arguments of `bytes.slice`, checked
/// against a string `len` units long.
fn startLength(ip: *Interp, args: []const Value, len: usize, span: Span, name: []const u8) Error![2]usize {
    const start = try ip.sliceBound(len, args[1], span);
    if (args.len < 3) return .{ start, len - start };
    if (args[2] != .int) return ip.raise(span, "{s}() length must be an int, got {s}", .{ name, args[2].typeName() });
    const n = args[2].int;
    if (n < 0 or n > len - start) return ip.raise(span, "{s}() length {d} out of range ({d} left after the start)", .{ name, n, len - start });
    return .{ start, @intCast(n) };
}

fn nByteSlice(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "bytes.slice: the first argument");
    const r = try startLength(ip, args, s.len, span, "bytes.slice");
    return .{ .str = s[r[0]..][0..r[1]] };
}

fn nByteLen(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "bytes.len: the argument");
    return .{ .int = @intCast(s.len) };
}

fn nJoin(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const a = try needArray(ip, args[0], span, "text.join: the first argument");
    const sep = try needStr(ip, args[1], span, "text.join: the separator");
    var buf: std.ArrayList(u8) = .empty;
    for (a.items.items, 0..) |item, i| {
        if (i > 0) buf.appendSlice(mem.gpa, sep) catch @panic("out of memory");
        value.display(&buf, item, false);
    }
    return .{ .str = buf.items };
}

fn nStartsWith(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return .{ .bool_ = std.mem.startsWith(u8, try needStr(ip, args[0], span, "text.startsWith: the first argument"), try needStr(ip, args[1], span, "text.startsWith: the prefix")) };
}

fn nEndsWith(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return .{ .bool_ = std.mem.endsWith(u8, try needStr(ip, args[0], span, "text.endsWith: the first argument"), try needStr(ip, args[1], span, "text.endsWith: the suffix")) };
}

fn nReplace(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "text.replace: the first argument");
    const old = try needStr(ip, args[1], span, "text.replace: the old text");
    const new = try needStr(ip, args[2], span, "text.replace: the new text");
    if (old.len == 0) return ip.raise(span, "text.replace(): the text to replace must not be empty", .{});
    if (args.len < 4) {
        // The size first, as text.repeat does: many matches and a long replacement make a result that cannot be held.
        if (new.len > old.len) {
            const extra = new.len - old.len;
            var at: usize = 0;
            var total: usize = s.len;
            while (std.mem.indexOfPos(u8, s, at, old)) |i| : (at = i + old.len) {
                total +|= extra;
                if (total > 1 << 30) return ip.raise(span, "text.replace: the result is too large", .{});
            }
        }
        return .{ .str = std.mem.replaceOwned(u8, mem.gpa, s, old, new) catch @panic("out of memory") };
    }
    // text.replace(s, old, new, count): the first `count` only
    if (args[3] != .int or args[3].int < 0) return ip.raise(span, "text.replace(): the count is the most replacements, 0 or more, got {s}", .{value.toDisplayString(args[3])});
    var out: std.ArrayList(u8) = .empty;
    var rest = s;
    var left: usize = @intCast(args[3].int);
    while (left > 0) : (left -= 1) {
        const at = std.mem.indexOf(u8, rest, old) orelse break;
        out.appendSlice(mem.gpa, rest[0..at]) catch @panic("out of memory");
        out.appendSlice(mem.gpa, new) catch @panic("out of memory");
        rest = rest[at + old.len ..];
    }
    out.appendSlice(mem.gpa, rest) catch @panic("out of memory");
    return .{ .str = out.items };
}

/// The `{lang: "tr"}` option of `text.upper` and `text.lower`.
fn caseLang(ip: *Interp, args: []const Value, span: Span, name: []const u8) Error!case.Lang {
    if (args.len < 2) return .default;
    if (args[1] != .map) return ip.raise(span, "{s}: the options are {{lang: \"tr\"}}, got {s}", .{ name, args[1].typeName() });
    var it = args[1].map.m.iterator();
    while (it.next()) |e| if (!std.mem.eql(u8, e.key_ptr.*, "lang")) return ip.raise(span, "{s}: unknown option {s}; the option is lang", .{ name, e.key_ptr.* });
    const v = args[1].map.get("lang") orelse return .default;
    if (v == .null_) return .default;
    if (v != .str) return ip.raise(span, "{s}: lang is a language tag such as \"tr\", got {s}", .{ name, v.typeName() });
    return case.Lang.parse(v.str) orelse {
        if (case.Lang.unsupported(v.str)) return ip.raise(span, "{s}: dksh has no special case rules for \"{s}\" yet; the languages with their own rules are tr and az (any other well formed tag uses the general rules)", .{ name, v.str });
        return ip.raise(span, "{s}: \"{s}\" is not a language tag; write one such as \"tr\", \"az\" or \"en-US\"", .{ name, v.str });
    };
}

fn nUpper(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const lang = try caseLang(ip, args, span, "text.upper");
    return .{ .str = case.upper(mem.gpa, try needStr(ip, args[0], span, "text.upper: the argument"), lang) catch @panic("out of memory") };
}

fn nLower(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const lang = try caseLang(ip, args, span, "text.lower");
    return .{ .str = case.lower(mem.gpa, try needStr(ip, args[0], span, "text.lower: the argument"), lang) catch @panic("out of memory") };
}

// ------------------------------------------------------------------- files

fn nExists(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return .{ .bool_ = sys.kindOf(mem.gpa, try needStr(ip, args[0], span, "exists: the path")) != .none };
}

fn nIsFile(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return .{ .bool_ = sys.kindOf(mem.gpa, try needStr(ip, args[0], span, "isFile: the path")) == .file };
}

fn nIsDir(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return .{ .bool_ = sys.kindOf(mem.gpa, try needStr(ip, args[0], span, "isDir: the path")) == .dir };
}

fn nPathType(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const p = try needStr(ip, args[0], span, "path.type: the path");
    // A zero byte would cut the name short.
    if (std.mem.indexOfScalar(u8, p, 0) != null) return .null_;
    const kind = sys.typeOf(mem.gpa, p) catch return ip.raiseFile(span, p, "path.type: cannot look at {s}: {s}", .{ p, sys.errnoText() });
    return if (kind) |k| .{ .str = k } else .null_;
}

fn nIsLink(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const p = try needStr(ip, args[0], span, "isLink: the path");
    const kind = sys.typeOf(mem.gpa, p) catch return .{ .bool_ = false };
    return .{ .bool_ = if (kind) |k| std.mem.eql(u8, k, "link") else false };
}

fn nReadFile(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const p = try needStr(ip, args[0], span, "file.read: the path");
    const data = sys.readFile(mem.gpa, p) catch return ip.raiseFile(span, p, "file.read: cannot read {s}: {s}", .{ p, sys.errnoText() });
    return .{ .str = data };
}

/// file.readAt(path, offset, length): a piece of a file or of a device, without reading the rest.
fn nReadAt(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const p = try needStr(ip, args[0], span, "file.readAt: the path");
    if (args[1] != .int or args[1].int < 0) return ip.raise(span, "file.readAt: offset must be an int of 0 or more, got {s}", .{if (args[1] == .int) "a negative number" else args[1].typeName()});
    if (args[2] != .int or args[2].int < 0) return ip.raise(span, "file.readAt: length must be an int of 0 or more, got {s}", .{if (args[2] == .int) "a negative number" else args[2].typeName()});
    const max_length: i64 = 1 << 30;
    if (args[2].int > max_length) return ip.raise(span, "file.readAt: length is at most 1 GiB ({d}); read in pieces", .{max_length});
    const data = sys.readAt(mem.gpa, p, @intCast(args[1].int), @intCast(args[2].int)) catch return ip.raiseFile(span, p, "file.readAt: cannot read {s}: {s}", .{ p, sys.errnoText() });
    return .{ .str = data };
}

fn nWriteFile(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const p = try needStr(ip, args[0], span, "file.write: the path");
    const d = try needStr(ip, args[1], span, "file.write: the contents");
    sys.writeFile(mem.gpa, p, d, false) catch return ip.raiseFile(span, p, "file.write: cannot write {s}: {s}", .{ p, sys.errnoText() });
    return .null_;
}

fn nAppendFile(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const p = try needStr(ip, args[0], span, "file.append: the path");
    const d = try needStr(ip, args[1], span, "file.append: the contents");
    sys.writeFile(mem.gpa, p, d, true) catch return ip.raiseFile(span, p, "file.append: cannot append to {s}: {s}", .{ p, sys.errnoText() });
    return .null_;
}

fn nBaseName(ip: *Interp, args: []const Value, span: Span) Error!Value {
    var p = try needStr(ip, args[0], span, "path.base: the path");
    while (p.len > 1 and p[p.len - 1] == '/') p = p[0 .. p.len - 1];
    if (std.mem.eql(u8, p, "/")) return .{ .str = "/" };
    const i = std.mem.lastIndexOfScalar(u8, p, '/');
    return .{ .str = if (i) |k| p[k + 1 ..] else p };
}

fn nDirName(ip: *Interp, args: []const Value, span: Span) Error!Value {
    var p = try needStr(ip, args[0], span, "path.dir: the path");
    while (p.len > 1 and p[p.len - 1] == '/') p = p[0 .. p.len - 1];
    const i = std.mem.lastIndexOfScalar(u8, p, '/') orelse return .{ .str = "." };
    // The slashes before the last part are one separator, however many.
    const parent = std.mem.trimEnd(u8, p[0..i], "/");
    return .{ .str = if (parent.len == 0) "/" else parent };
}

fn nGlob(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const pat = try needStr(ip, args[0], span, "glob: the pattern");
    const matches = glob.expand(pat) catch return ip.raise(span, "glob failed: {s}", .{sys.errnoText()});
    const out = Value.newArray();
    for (matches) |m| out.items.append(mem.gpa, .{ .str = m }) catch @panic("out of memory");
    return .{ .array = out };
}

// ------------------------------------------------------------------ system

fn nCwd(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = args;
    // the logical name (links kept) while PWD still names this directory
    const pwd: ?[]const u8 = if (ip.env_map.get("PWD")) |v| (if (v == .str) v.str else null) else null;
    return .{ .str = cdpath.logical(mem.gpa, pwd) catch return ip.raise(span, "cwd: cannot read the current directory: {s}", .{sys.errnoText()}) };
}

fn nHostName(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = args;
    return .{ .str = sys.hostName(mem.gpa) catch return ip.raise(span, "sys.hostName: cannot read the host name", .{}) };
}

fn nPid(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = ip;
    _ = args;
    _ = span;
    return .{ .int = sys.getpid() };
}

fn nShortPath(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const p = try needStr(ip, args[0], span, "path.short: the path");
    if (ip.env_map.get("HOME")) |h| {
        if (h == .str and h.str.len > 1 and std.mem.startsWith(u8, p, h.str) and (p.len == h.str.len or p[h.str.len] == '/')) {
            return .{ .str = mem.print("~{s}", .{p[h.str.len..]}) };
        }
    }
    return .{ .str = p };
}

fn nExit(ip: *Interp, args: []const Value, span: Span) Error!Value {
    var code: u8 = 0;
    if (args.len > 0) code = @truncate(@as(u64, @bitCast(try needInt(ip, args[0], span, "exit: the status"))));
    ip.exit_code = code;
    return error.Exit;
}

/// The status of each step of the last `|` pipeline.
fn nPipeStatus(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = args;
    _ = span;
    const out = Value.newArray();
    for (ip.pipe_status) |s| out.items.append(mem.gpa, .{ .int = s }) catch @panic("out of memory");
    return .{ .array = out };
}

fn nError(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return ip.raiseValue(span, args[0]);
}

// ------------------------------------------------- processes, time, signals

pub fn sigArg(ip: *Interp, v: Value, span: Span) Error!@import("os.zig").linux.SIG {
    return switch (v) {
        .int => |i| blk: {
            if (i <= 0 or i >= 32) return ip.raise(span, "signal number out of range: {d}", .{i});
            break :blk @fromBackingInt(@intCast(@as(u32, @intCast(i))));
        },
        .str => |s| signals.parse(s) orelse ip.raise(span, "unknown signal: {s}", .{s}),
        else => ip.raise(span, "a signal is a name or a number, got {s}", .{v.typeName()}),
    };
}

/// trap("INT", fn) runs fn between statements when the signal arrives;
/// trap("EXIT", fn) runs when the shell exits; trap(name) or trap(name, null) resets.
fn nTrap(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const handler: Value = if (args.len > 1) args[1] else .null_;
    if (handler != .null_ and handler != .func and handler != .native and handler != .bound) {
        return ip.raise(span, "a trap handler must be a function or null, got {s}", .{handler.typeName()});
    }
    // Checked here, so the mistake is reported where it was made.
    if (handler == .func and handler.func.decl.is_producer) {
        return ip.raise(span, "a trap handler cannot use `yield`", .{});
    }
    if (handler == .func) {
        const params = handler.func.decl.params;
        var required: usize = 0;
        for (params) |p| {
            if (p.default == null and !p.rest) required += 1;
        }
        if (params.len == 0 or required > 1) {
            return ip.raise(span, "a trap handler is called with one argument, the signal name: fn(sig) {{ ... }}", .{});
        }
    }
    if (args[0] == .str and std.mem.eql(u8, args[0].str, "EXIT")) {
        ip.exit_trap = if (handler == .null_) null else handler;
        ip.exit_trap_span = span;
        return .null_;
    }
    // A name or a number, as in kill().
    const sig = try sigArg(ip, args[0], span);
    if (sig == .KILL or sig == .STOP) return ip.raise(span, "{s} cannot be trapped", .{@tagName(sig)});
    const n: u5 = @intCast(@backingInt(sig));
    if (handler == .null_) {
        _ = ip.traps.remove(n);
        signals.set(sig, if (ip.interactive and sig == .INT) .catch_ else if ((ip.interactive and (sig == .QUIT or sig == .TSTP)) or jobs.staysIgnored(sig)) .ignore else .default);
    } else {
        ip.traps.put(mem.gpa, n, handler) catch @panic("out of memory");
        ip.trap_spans[n] = span;
        signals.set(sig, .catch_);
    }
    return .null_;
}

/// expandPrompt(template): what PS1/PS2 would show for a template.
fn nExpandPrompt(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return .{ .str = prompts.render(ip, try needStr(ip, args[0], span, "term.expandPrompt: the template")) };
}

fn nKill(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const pid = try needInt(ip, args[0], span, "kill: the pid");
    // Signal 0 sends nothing; it asks whether the process exists (a process we may not signal still exists).
    if (args.len > 1 and args[1] == .int and args[1].int == 0) {
        const e = @import("os.zig").linux.errno(@import("os.zig").linux.kill(@intCast(pid), @enumFromInt(0)));
        return .{ .bool_ = e == .SUCCESS or e == .PERM };
    }
    const sig: @import("os.zig").linux.SIG = if (args.len > 1) try sigArg(ip, args[1], span) else .TERM;
    const rc = @import("os.zig").linux.kill(@intCast(pid), sig);
    const e = @import("os.zig").linux.errno(rc);
    if (e != .SUCCESS) {
        return ip.raise(span, "kill {d}: {s}", .{ pid, if (e == .SRCH) "no such process" else if (e == .PERM) "permission denied" else "failed" });
    }
    return .null_;
}

fn nSleep(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const secs: f64 = switch (args[0]) {
        .int => |i| @floatFromInt(i),
        .float => |f| f,
        else => return ip.raise(span, "sleep() needs a number of seconds, got {s}", .{args[0].typeName()}),
    };
    if (secs < 0 or std.math.isNan(secs)) return ip.raise(span, "sleep() needs a non-negative number", .{});
    // A trapped signal or Ctrl-C ends the sleep early so it is acted on
    // promptly; being stopped and continued does not. Slept in short pieces,
    // because a signal that arrives just before a piece does not cut it short.
    sleepFor(secs);
    return .null_;
}

/// Sleep `secs`, or until a signal or a time limit asks for attention.
pub fn sleepFor(secs: f64) void {
    const end = nowSeconds(.MONOTONIC) + secs;
    while (true) {
        deadline.answerPoke();
        if (signals.anyPending() or term.wasInterrupted() or deadline.fired()) break;
        const left = @min(end - nowSeconds(.MONOTONIC), 0.1);
        if (left <= 0) break;
        var piece: @import("os.zig").linux.timespec = .{ .sec = 0, .nsec = @intFromFloat(left * 1e9) };
        _ = @import("os.zig").linux.nanosleep(&piece, null);
    }
}

fn nowSeconds(clock: @import("os.zig").linux.clockid_t) f64 {
    var ts: @import("os.zig").linux.timespec = undefined;
    _ = @import("os.zig").linux.clock_gettime(clock, &ts);
    return @as(f64, @floatFromInt(ts.sec)) + @as(f64, @floatFromInt(ts.nsec)) / 1e9;
}

/// time.measure(fn): run fn() and return how many seconds it took.
fn nTime(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const start = nowSeconds(.MONOTONIC);
    _ = try ip.callValue(args[0], &.{}, span);
    return .{ .float = nowSeconds(.MONOTONIC) - start };
}

// ------------------------------------------------------------ line reading

fn splitLines(text: []const u8) Value {
    const out = Value.newArray();
    var rest = text;
    if (rest.len == 0) return .{ .array = out };
    if (rest[rest.len - 1] == '\n') rest = rest[0 .. rest.len - 1];
    var it = std.mem.splitScalar(u8, rest, '\n');
    while (it.next()) |l| {
        const line = if (l.len > 0 and l[l.len - 1] == '\r') l[0 .. l.len - 1] else l;
        out.items.append(mem.gpa, .{ .str = line }) catch @panic("out of memory");
    }
    return .{ .array = out };
}

/// readLines(path): the lines of a file ("-" or no argument: standard input).
fn nReadLines(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args.len == 0 or (args[0] == .str and std.mem.eql(u8, args[0].str, "-"))) {
        const data = sys.readAll(mem.gpa, 0) catch return ip.raise(span, "file.lines: cannot read standard input: {s}", .{sys.errnoText()});
        return splitLines(data);
    }
    const p = try needStr(ip, args[0], span, "file.lines: the path");
    const data = sys.readFile(mem.gpa, p) catch return ip.raiseFile(span, p, "file.lines: cannot read {s}: {s}", .{ p, sys.errnoText() });
    return splitLines(data);
}

fn nReadStdin(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = args;
    return .{ .str = sys.readAll(mem.gpa, 0) catch return ip.raise(span, "readStdin: cannot read standard input: {s}", .{sys.errnoText()}) };
}

// ----------------------------------------------------------------- quoting

/// shellQuote(s): s as one word that sh and dksh both read back unchanged.
pub fn shellQuoteText(s: []const u8) []const u8 {
    var plain = s.len > 0;
    for (s) |c| {
        if (!(std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "_@%+=:,./-", c) != null)) plain = false;
    }
    if (plain) return s;
    var out: std.ArrayList(u8) = .empty;
    out.append(mem.gpa, '\'') catch {};
    for (s) |c| {
        if (c == '\'') out.appendSlice(mem.gpa, "'\\''") catch {} else out.append(mem.gpa, c) catch {};
    }
    out.append(mem.gpa, '\'') catch {};
    return out.items;
}

fn nShellQuote(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return .{ .str = shellQuoteText(try needStr(ip, args[0], span, "text.shellQuote: the argument")) };
}

// ------------------------------------------------------------------- regex

pub fn regexTest(re: *regex.Regex, s: []const u8) bool {
    return re.search(regex.subject(s), 0) != null;
}

fn nRegex(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const pat = try needStr(ip, args[0], span, "regex: the pattern");
    const flags = if (args.len > 1) try needStr(ip, args[1], span, "regex: the flags") else "";
    const re = regex.compile(pat, flags) catch return ip.raise(span, "invalid regex: {s}", .{regex.last_error});
    return .{ .regex = re };
}

fn matchMap(re: *regex.Regex, s: []const u8, caps: []const ?[2]usize) Value {
    const m = Value.newMap();
    for (caps, 0..) |c, i| {
        const key = mem.print("{d}", .{i});
        m.put(key, if (c) |r| .{ .str = s[r[0]..r[1]] } else .null_);
    }
    for (re.names) |g| {
        const c = caps[g.index];
        m.put(g.name, if (c) |r| .{ .str = s[r[0]..r[1]] } else .null_);
    }
    m.put("start", .{ .int = @intCast(chars.indexAt(s, caps[0].?[0])) });
    m.put("end", .{ .int = @intCast(chars.indexAt(s, caps[0].?[1])) });
    return .{ .map = m };
}

fn nextPos(s: []const u8, p: usize) usize {
    if (p >= s.len) return p + 1;
    // An invalid byte is a character of its own (see regex.subject).
    const n = std.unicode.utf8ByteSequenceLength(s[p]) catch return p + 1;
    if (p + n > s.len or !std.unicode.utf8ValidateSlice(s[p..][0..n])) return p + 1;
    return p + n;
}

fn rxTest(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[1], span, "re.test: the argument");
    return .{ .bool_ = regexTest(args[0].regex, s) };
}

fn rxMatch(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[1], span, "re.match: the argument");
    const re = args[0].regex;
    const caps = re.search(regex.subject(s), 0) orelse return .null_;
    return matchMap(re, s, caps);
}

fn rxMatchAll(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[1], span, "re.matchAll: the argument");
    const re = args[0].regex;
    const subj = regex.subject(s);
    const out = Value.newArray();
    var pos: usize = 0;
    while (pos <= s.len) {
        const caps = re.search(subj, pos) orelse break;
        out.items.append(mem.gpa, matchMap(re, s, caps)) catch @panic("out of memory");
        const e = caps[0].?;
        pos = if (e[1] == e[0]) nextPos(s, e[1]) else e[1];
    }
    return .{ .array = out };
}

fn expandReplacement(re: *regex.Regex, s: []const u8, caps: []const ?[2]usize, repl: []const u8, out: *std.ArrayList(u8)) void {
    var i: usize = 0;
    while (i < repl.len) {
        const c = repl[i];
        if (c != '$' or i + 1 >= repl.len) {
            out.append(mem.gpa, c) catch {};
            i += 1;
            continue;
        }
        const n = repl[i + 1];
        if (n == '$') {
            out.append(mem.gpa, '$') catch {};
            i += 2;
        } else if (std.ascii.isDigit(n)) {
            var j = i + 1;
            var idx: usize = 0;
            while (j < repl.len and std.ascii.isDigit(repl[j])) : (j += 1) idx = idx * 10 + (repl[j] - '0');
            if (idx < caps.len) {
                if (caps[idx]) |r| out.appendSlice(mem.gpa, s[r[0]..r[1]]) catch {};
            }
            i = j;
        } else if (n == '{') {
            const close = std.mem.indexOfScalarPos(u8, repl, i + 2, '}') orelse {
                out.append(mem.gpa, '$') catch {};
                i += 1;
                continue;
            };
            const name = repl[i + 2 .. close];
            var idx: ?usize = std.fmt.parseInt(usize, name, 10) catch null;
            if (idx == null) for (re.names) |g| {
                if (std.mem.eql(u8, g.name, name)) idx = g.index;
            };
            if (idx) |k| if (k < caps.len) {
                if (caps[k]) |r| out.appendSlice(mem.gpa, s[r[0]..r[1]]) catch {};
            };
            i = close + 1;
        } else {
            out.append(mem.gpa, '$') catch {};
            i += 1;
        }
    }
}

fn rxReplace(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[1], span, "re.replace: the argument");
    const re = args[0].regex;
    // No count: every match. A count of 0: none, as text.replace.
    const limit: i64 = if (args.len > 3) try needInt(ip, args[3], span, "re.replace: the count") else std.math.maxInt(i64);
    if (limit < 0) return ip.raise(span, "regex.replace: the count is the most replacements, 0 or more, got {d}", .{limit});
    var out: std.ArrayList(u8) = .empty;
    const subj = regex.subject(s);
    var pos: usize = 0;
    var last: usize = 0;
    var count: i64 = 0;
    while (pos <= s.len and count < limit) {
        const caps = re.search(subj, pos) orelse break;
        const e = caps[0].?;
        out.appendSlice(mem.gpa, s[last..e[0]]) catch @panic("out of memory");
        switch (args[2]) {
            .str => |r| expandReplacement(re, s, caps, r, &out),
            else => {
                const r = try ip.callValue(args[2], &.{matchMap(re, s, caps)}, span);
                if (r != .str) return ip.raise(span, "regex.replace: the replacement function must return a string, got {s}", .{r.typeName()});
                out.appendSlice(mem.gpa, r.str) catch @panic("out of memory");
            },
        }
        last = e[1];
        count += 1;
        if (e[1] == e[0]) {
            const np = nextPos(s, e[1]);
            if (e[1] < s.len) out.appendSlice(mem.gpa, s[e[1..][0]..@min(np, s.len)]) catch @panic("out of memory");
            last = @min(np, s.len);
            pos = np;
        } else pos = e[1];
    }
    if (last < s.len) out.appendSlice(mem.gpa, s[last..]) catch @panic("out of memory");
    return .{ .str = out.items };
}

fn rxSplit(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[1], span, "re.split: the argument");
    const re = args[0].regex;
    const limit: i64 = if (args.len > 2) try needInt(ip, args[2], span, "re.split: the limit") else std.math.maxInt(i64);
    // As text.split: a limit is a number of pieces.
    if (limit < 1) return ip.raise(span, "regex.split: the limit is the most pieces to make, 1 or more, got {d}", .{limit});
    const subj = regex.subject(s);
    const out = Value.newArray();
    var pos: usize = 0;
    var last: usize = 0;
    while (pos <= s.len) {
        if (out.items.items.len + 1 >= limit) break;
        const caps = re.search(subj, pos) orelse break;
        const e = caps[0].?;
        if (e[1] == e[0]) {
            // An empty match splits between characters, never at the ends.
            if (e[0] == 0 or e[0] >= s.len) {
                pos = nextPos(s, e[0]);
                continue;
            }
        }
        out.items.append(mem.gpa, .{ .str = s[last..e[0]] }) catch @panic("out of memory");
        last = e[1];
        pos = if (e[1] == e[0]) nextPos(s, e[1]) else e[1];
    }
    out.items.append(mem.gpa, .{ .str = s[last..] }) catch @panic("out of memory");
    return .{ .array = out };
}

const regex_methods = [_]value.Native{
    native("test", 2, 2, rxTest),
    native("match", 2, 2, rxMatch),
    native("matchAll", 2, 2, rxMatchAll),
    native("replace", 3, 4, rxReplace),
    native("split", 2, 3, rxSplit),
};

pub fn regexMethodNames() []const value.Native {
    return &regex_methods;
}

pub fn findRegexMethod(name: []const u8) ?*const value.Native {
    for (&regex_methods) |*n| if (std.mem.eql(u8, n.name, name)) return n;
    return null;
}
