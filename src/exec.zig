// SPDX-License-Identifier: GPL-2.0-or-later
//! Running commands: word expansion, pipelines, redirections and capture
//! (SPEC 5.5, 5.6). Job control layers on top in `jobs.zig`.

const std = @import("std");
const linux = @import("os.zig").linux;
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const glob = @import("glob.zig");
const source = @import("source.zig");
const analysis = @import("analysis.zig");
const signals = @import("signals.zig");
const value = @import("value.zig");
const builtins = @import("builtins.zig");
const cmdhash = @import("cmdhash.zig");
const hints = @import("hints.zig");
const jobs = @import("jobs.zig");
const term = @import("term.zig");
const pty = @import("pty.zig");
const structured = @import("structured.zig");
const feed = @import("feed.zig");
const interp = @import("interp.zig");
const Interp = interp.Interp;

const Value = value.Value;
const Env = value.Env;
const Span = ast.Span;
const Error = value.Error;

// ------------------------------------------------------------------ expansion

fn argString(ip: *Interp, v: Value, span: Span) Error![]const u8 {
    return switch (v) {
        .str => |s| s,
        .int, .float, .bool_, .datetime => value.toDisplayString(v),
        .array => ip.raiseHint(.array_argument, spliceHint(span), span, "an array cannot be used as one argument; use @name to splice it", .{}),
        .null_ => ip.raiseTip("the value is null: a name that was never set or a missing key; check it, or give a fallback with `orelse`", span, "null cannot be used as an argument", .{}),
        else => ip.raiseTip("an argument is text or a number; pass a list with `@name` to give one argument per item", span, "{s} cannot be used as an argument", .{v.typeName()}),
    };
}

/// `$files` was a list: show `@files`.
fn spliceHint(span: Span) []const u8 {
    const src = source.get(span.file).text;
    if (span.end > src.len or span.start >= span.end) return "";
    const text = src[span.start..span.end];
    if (text.len < 2 or text[0] != '$') return "";
    for (text[1..]) |c| if (!(std.ascii.isAlphanumeric(c) or c == '_')) return "";
    return mem.print("write `@{s}`", .{text[1..]});
}

fn lookupCmdVar(ip: *Interp, name: []const u8, env: *Env, span: Span) Error!Value {
    if (env.lookup(name)) |v| return v.value;
    if (ip.env_map.get(name)) |v| return v;
    return ip.raiseUndefined(name, env, span);
}

fn appendEscaped(pat: *std.ArrayList(u8), s: []const u8) void {
    for (s) |c| {
        if (c == '*' or c == '?' or c == '[' or c == '\\') pat.append(mem.gpa, '\\') catch @panic("out of memory");
        pat.append(mem.gpa, c) catch @panic("out of memory");
    }
}

/// Expand one word into zero or more arguments.
pub fn expandWord(ip: *Interp, w: ast.Word, env: *Env, out: *std.ArrayList([]const u8)) Error!void {
    var buf: std.ArrayList(u8) = .empty; // the literal result
    var pat: std.ArrayList(u8) = .empty; // the same text as a glob pattern
    var has_glob = false;

    for (w.parts) |part| switch (part) {
        .text => |t| {
            buf.appendSlice(mem.gpa, t.s) catch @panic("out of memory");
            if (t.quoted) {
                appendEscaped(&pat, t.s);
            } else {
                pat.appendSlice(mem.gpa, t.s) catch @panic("out of memory");
                if (glob.isMagic(t.s)) has_glob = true;
            }
        },
        .var_ => |vr| {
            var v = try lookupCmdVar(ip, vr.name, env, w.span);
            var rest_start: usize = 0;
            // `$obj.field` only applies when the value has fields.
            for (vr.fields, 0..) |f, i| {
                if (v == .map or v == .object) {
                    v = try ip.getMember(v, f, w.span);
                    rest_start = i + 1;
                } else break;
            }
            const s = try argString(ip, v, w.span);
            buf.appendSlice(mem.gpa, s) catch @panic("out of memory");
            appendEscaped(&pat, s);
            for (vr.fields[rest_start..]) |f| {
                buf.append(mem.gpa, '.') catch @panic("out of memory");
                buf.appendSlice(mem.gpa, f) catch @panic("out of memory");
                pat.append(mem.gpa, '.') catch @panic("out of memory");
                pat.appendSlice(mem.gpa, f) catch @panic("out of memory");
            }
        },
        .expr => |e| {
            const s = try argString(ip, try ip.eval(e, env), e.span);
            buf.appendSlice(mem.gpa, s) catch @panic("out of memory");
            appendEscaped(&pat, s);
        },
        .cmd_sub => |c| {
            const text = try capture(ip, c.list, env);
            if (c.lines) {
                if (w.parts.len != 1) return ip.raise(w.span, "@(...) must be a whole word", .{});
                const arr = Interp.linesOf(text).array;
                for (arr.items.items) |l| out.append(mem.gpa, l.str) catch @panic("out of memory");
                return;
            }
            buf.appendSlice(mem.gpa, text) catch @panic("out of memory");
            appendEscaped(&pat, text);
        },
        .splice => |e| {
            if (w.parts.len != 1) return ip.raise(w.span, "@name must be a whole word", .{});
            const v = try ip.eval(e, env);
            if (v != .array) return ip.raise(e.span, "@ splices an array, got {s}", .{v.typeName()});
            for (v.array.items.items) |item| out.append(mem.gpa, try argString(ip, item, e.span)) catch @panic("out of memory");
            return;
        },
        .tilde => |user| {
            const home: ?[]const u8 = if (user.len == 0)
                (if (ip.env_map.get("HOME")) |h| (if (h == .str) h.str else null) else null)
            else
                sys.homeOf(user);
            const h = home orelse {
                // Unknown user: leave the text alone, like a literal.
                buf.append(mem.gpa, '~') catch @panic("out of memory");
                buf.appendSlice(mem.gpa, user) catch @panic("out of memory");
                pat.append(mem.gpa, '~') catch @panic("out of memory");
                pat.appendSlice(mem.gpa, user) catch @panic("out of memory");
                continue;
            };
            buf.appendSlice(mem.gpa, h) catch @panic("out of memory");
            appendEscaped(&pat, h);
        },
    };

    if (has_glob) {
        const matches = glob.expand(pat.items) catch return ip.raise(w.span, "glob failed: {s}", .{sys.errnoText()});
        if (matches.len == 0) return ip.raiseTip("nothing matches; `glob(\"pattern\")` gives an empty list instead of an error, and a quoted pattern is passed on as text", w.span, "no matches for glob pattern: {s}", .{buf.items});
        for (matches) |m| out.append(mem.gpa, m) catch @panic("out of memory");
        return;
    }
    out.append(mem.gpa, buf.items) catch @panic("out of memory");
}

// ------------------------------------------------------------------- staging

const Redir = struct { kind: ast.RedirKind, arg: []const u8, span: Span, fd: sys.fd_t = -1 };

const Target = union(enum) {
    func: *value.Func,
    builtin: builtins.CommandFn,
    external: [:0]const u8,
    /// The command could not be resolved; the stage's `missing` says why.
    missing,
};

const Missing = struct {
    span: Span,
    /// 127 when there is no such command, 126 when it cannot be run.
    status: u8,
    message: []const u8,
    hint: ?hints.Hint = null,
    /// The error to raise when it is a redirection that failed.
    redirect: ?interp.ErrInfo = null,
};

const Set = analysis.Pair;

const Stage = struct {
    span: Span,
    argv: []const []const u8,
    target: Target,
    redirs: []const Redir,
    /// Variables for this command only.
    sets: []const Set,
    /// A pointer, to keep stages small: scripts recurse through them.
    missing: ?*const Missing = null,
};

fn missingText(m: *const Missing) []const u8 {
    const code: ?[]const u8 = if (m.hint) |h| hints.codeText(h.code) else null;
    return source.renderHint("error", m.message, m.span, code, if (m.hint) |h| h.text else "");
}

fn boxed(m: Missing) *const Missing {
    const out = mem.gpa.create(Missing) catch @panic("out of memory");
    out.* = m;
    return out;
}

/// A missing command whose failure nothing handles: raise it as the error.
fn raiseMissing(ip: *Interp, st: Stage) Error {
    const m = st.missing.?;
    if (m.redirect) |err| {
        ip.err = err;
        return error.Raise;
    }
    ip.raiseCommand(m.span, m.status, st.argv, "{s}", .{m.message}) catch {};
    ip.err.not_found = true;
    var errput: std.ArrayList(interp.Errput) = .empty;
    for (st.redirs) |r| errput.append(mem.gpa, .{ .kind = r.kind, .path = r.arg }) catch @panic("out of memory");
    ip.err.errput = errput.items;
    return if (m.hint) |h| ip.mark(h) else error.Raise;
}

/// A missing command whose failure is looked at: say so and go on.
fn sayMissing(ip: *Interp, st: Stage) void {
    var saved: [3]sys.fd_t = .{ -1, -1, -1 };
    // Standard input too: `nosuch < file` and `nosuch <<< text` redirect it, and the shell reads its commands from it.
    for (0..3) |i| saved[i] = sys.dup(@intCast(i)) catch -1;
    defer unredirect(saved);
    if (applyRedirs(st.redirs)) saySo(ip, st.missing.?);
}

/// The message of a command that could not run, to standard error as it is now.
fn saySo(ip: *Interp, m: *const Missing) void {
    if (m.redirect) |err| {
        ip.err = err;
        ip.report();
    } else sys.write(2, missingText(m));
}

/// Put the command's variables into `env`; returns what to give `restoreEnv`.
fn applySets(ip: *Interp, sets: []const Set) []const ?Value {
    const old = mem.gpa.alloc(?Value, sets.len) catch @panic("out of memory");
    for (sets, old) |s, *was| {
        was.* = ip.env_map.get(s.name);
        ip.env_map.put(s.name, .{ .str = s.value });
    }
    return old;
}

fn restoreEnv(ip: *Interp, sets: []const Set, old: []const ?Value) void {
    var i = sets.len;
    while (i > 0) {
        i -= 1;
        if (old[i]) |v| {
            ip.env_map.put(sets[i].name, v);
        } else _ = ip.env_map.m.orderedRemove(sets[i].name);
    }
}

fn searchPath(ip: *Interp, name: []const u8) ?[:0]const u8 {
    return cmdhash.find(ip, name, true);
}

/// `-x`: `+ file:line function: command`, the command as it will run.
fn traceCommand(ip: *Interp, span: Span, sets: []const Set, argv: []const []const u8) void {
    var line: std.ArrayList(u8) = .empty;
    line.appendSlice(mem.gpa, "+ ") catch {};
    source.printable(&line, source.get(span.file).name, false);
    line.print(mem.gpa, ":{d}", .{source.locate(span).line}) catch {};
    if (ip.frames.getLastOrNull()) |f| {
        if (!f.module) {
            const label = f.label();
            line.append(mem.gpa, ' ') catch {};
            source.printable(&line, label[0 .. label.len - 2], false); // without "()"
        }
    }
    line.append(mem.gpa, ':') catch {};
    for (sets) |s| {
        line.print(mem.gpa, " {s}=", .{s.name}) catch {};
        source.quoteArg(&line, s.value);
    }
    for (argv) |a| {
        line.append(mem.gpa, ' ') catch {};
        source.quoteArg(&line, a);
    }
    line.append(mem.gpa, '\n') catch {};
    analysis.traceWrite(line.items);
}

/// Longest argument and longest command line quoted in an error message.
const arg_max = 100;
const line_max = 300;

fn cut(a: []const u8) []const u8 {
    if (a.len <= arg_max) return a;
    var n: usize = arg_max;
    while (n > 0 and a[n] & 0xc0 == 0x80) n -= 1;
    return a[0..n];
}

/// A failed command as it ran, quoted like `-x`, shortened when very long.
fn commandLine(st: Stage) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (st.sets) |s| {
        out.print(mem.gpa, "{s}=", .{s.name}) catch {};
        source.quoteArg(&out, cut(s.value));
        out.append(mem.gpa, ' ') catch {};
    }
    for (st.argv, 0..) |a, i| {
        if (out.items.len > line_max) {
            out.print(mem.gpa, " ... ({d} more arguments)", .{st.argv.len - i}) catch {};
            break;
        }
        if (i > 0) out.append(mem.gpa, ' ') catch {};
        source.quoteArg(&out, cut(a));
        if (a.len > arg_max) out.appendSlice(mem.gpa, "...") catch {};
    }
    for (st.redirs) |r| {
        const op = switch (r.kind) {
            .out => ">",
            .append => ">>",
            .in => "<",
            .err => "2>",
            .err_append => "2>>",
            .both => "&>",
            .both_append => "&>>",
            .err_to_out => "2>&1",
            .here_string => "<<<",
        };
        out.print(mem.gpa, " {s}", .{op}) catch {};
        if (r.kind != .err_to_out) {
            out.append(mem.gpa, ' ') catch {};
            source.quoteArg(&out, cut(r.arg));
            if (r.arg.len > arg_max) out.appendSlice(mem.gpa, "...") catch {};
        }
    }
    return out.items;
}

fn isFunction(env: *Env, name: []const u8) bool {
    const v = env.lookup(name) orelse return false;
    return v.value == .func;
}

/// Expand and open the files of a command's redirections, into `redirs`. A file
/// that cannot be opened marks the error `redirect`; what was opened before it
/// stays in `redirs` for the caller to close.
fn openRedirs(ip: *Interp, cmd: ast.Command, env: *Env, redirs: *std.ArrayList(Redir)) Error!void {
    for (cmd.redirs) |r| {
        var arg: []const u8 = "";
        if (r.target) |t| {
            var tmp: std.ArrayList([]const u8) = .empty;
            try expandWord(ip, t, env, &tmp);
            if (tmp.items.len != 1) return ip.raise(t.span, "a redirection needs exactly one target, got {d}", .{tmp.items.len});
            arg = tmp.items[0];
        }
        var fd: sys.fd_t = -1;
        switch (r.kind) {
            .out, .append, .err, .err_append, .both, .both_append => {
                const append = r.kind == .append or r.kind == .err_append or r.kind == .both_append;
                fd = sys.open(mem.gpa, arg, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = !append, .APPEND = append, .CLOEXEC = true }, 0o666) catch {
                    ip.raiseFile(r.span, arg, "cannot open {s} for writing: {s}", .{ arg, sys.errnoText() }) catch {};
                    ip.err.redirect = true;
                    return error.Raise;
                };
            },
            .in => {
                fd = sys.open(mem.gpa, arg, .{ .CLOEXEC = true }, 0) catch {
                    ip.raiseFile(r.span, arg, "cannot open {s} for reading: {s}", .{ arg, sys.errnoText() }) catch {};
                    ip.err.redirect = true;
                    return error.Raise;
                };
            },
            else => {},
        }
        redirs.append(mem.gpa, .{ .kind = r.kind, .arg = arg, .span = r.span, .fd = fd }) catch @panic("out of memory");
    }
}

/// Only output redirections: what may stand with no command (`> file`).
fn onlyOutput(redirs: []const ast.Redirect) bool {
    for (redirs) |r| if (r.kind == .in or r.kind == .here_string) return false;
    return redirs.len > 0;
}

/// The target of a command that is only redirections; `runLocal` never calls it.
fn noCommand(_: *Interp, _: []const []const u8, _: Span) Error!u8 {
    return 0;
}

fn prepare(ip: *Interp, cmd: ast.Command, env: *Env, strict: bool, force_skip: bool) Error!Stage {
    _ = strict; // kept for callers; a missing command no longer depends on it
    var argv: std.ArrayList([]const u8) = .empty;
    for (cmd.words) |w| try expandWord(ip, w, env, &argv);

    const sets = mem.gpa.alloc(Set, cmd.assigns.len) catch @panic("out of memory");
    for (cmd.assigns, sets) |a, *s| {
        var one: std.ArrayList([]const u8) = .empty;
        try expandWord(ip, a.value, env, &one);
        if (one.items.len != 1) return ip.raise(a.value.span, "{s}= needs exactly one value, got {d}", .{ a.name, one.items.len });
        s.* = .{ .name = a.name, .value = one.items[0] };
    }

    var opened: std.ArrayList(Redir) = .empty;
    openRedirs(ip, cmd, env, &opened) catch |e| {
        if (e != error.Raise or !ip.err.redirect) {
            closeRedirs(opened.items);
            return e;
        }
        // The command does not run; whether that ends the script is decided
        // where it would have run, as for a command that is not found.
        const failed: Missing = .{ .span = ip.err.span, .status = 1, .message = ip.err.message, .redirect = ip.err };
        return .{ .span = cmd.span, .argv = argv.items, .target = .missing, .redirs = opened.items, .sets = sets, .missing = boxed(failed) };
    };
    const redirs: []const Redir = opened.items;

    if (argv.items.len == 0) {
        // A bare `> file` empties or makes the file, as in sh. Words that expand
        // to nothing are still a mistake.
        if (cmd.words.len == 0 and onlyOutput(cmd.redirs)) return .{ .span = cmd.span, .argv = &.{}, .target = .{ .builtin = noCommand }, .redirs = redirs, .sets = sets };
        closeRedirs(redirs);
        return ip.raise(cmd.span, "empty command", .{});
    }
    // `command NAME ...` runs the builtin or program, skipping functions. A
    // user function called `command` still wins, as any function does.
    var args: []const []const u8 = argv.items;
    var skip_funcs = force_skip;
    while (args.len > 1 and std.mem.eql(u8, args[0], "command") and !isFunction(env, "command")) {
        if (std.mem.eql(u8, args[1], "--")) {
            if (args.len == 2) break;
            args = args[2..];
        } else if (args[1].len > 0 and args[1][0] == '-') {
            break; // `command -v` and friends: the builtin handles them
        } else args = args[1..];
        skip_funcs = true;
    }
    var name = args[0];
    if (name.len == 0) return ip.raise(cmd.words[0].span, "empty command name", .{});

    var target: Target = .missing;
    // A function with a name of several words (`fn "str shout"`): the longest wins.
    if (!skip_funcs) {
        var n: usize = @min(args.len, 3);
        while (n >= 2 and target == .missing) : (n -= 1) {
            const joined = std.mem.join(mem.gpa, " ", args[0..n]) catch @panic("out of memory");
            if (env.lookup(joined)) |v| if (v.value == .func) {
                target = .{ .func = v.value.func };
                name = joined;
                const rest = mem.gpa.alloc([]const u8, args.len - n + 1) catch @panic("out of memory");
                rest[0] = joined;
                @memcpy(rest[1..], args[n..]);
                args = rest;
            };
        }
    }
    if (!skip_funcs and target == .missing) {
        if (env.lookup(name)) |v| {
            if (v.value == .func) target = .{ .func = v.value.func };
        }
    }
    if (target == .missing) {
        if (builtins.findCommand(name)) |b| target = .{ .builtin = b };
    }
    if (target == .missing) {
        // `PATH=dir command` looks the command up in that PATH.
        const old = applySets(ip, sets);
        defer restoreEnv(ip, sets, old);
        if (searchPath(ip, name)) |p| target = .{ .external = p };
    }
    // A program gets C strings: refuse what would arrive cut short.
    if (target == .external) {
        for (args) |a| if (std.mem.indexOfScalar(u8, a, 0) != null) {
            closeRedirs(redirs);
            return ip.raise(cmd.span, "an argument to a program cannot contain a zero byte", .{});
        };
        for (sets) |s| if (std.mem.indexOfScalar(u8, s.value, 0) != null) {
            closeRedirs(redirs);
            return ip.raise(cmd.span, "an environment value cannot contain a zero byte", .{});
        };
    }
    if (target == .func and target.func.decl.is_producer) {
        closeRedirs(redirs);
        return ip.raise(cmd.words[0].span, "`{s}` gives values, not output; use `for` or list.collect()", .{name});
    }
    // Nothing to run is a failed command: the stage says why when it runs.
    var missing: ?Missing = null;
    if (target == .missing) {
        const at = cmd.words[0].span;
        const kind = if (std.mem.indexOfScalar(u8, name, '/') != null) sys.kindOf(mem.gpa, name) else .none;
        missing = if (kind == .dir)
            .{ .span = at, .status = 126, .message = mem.print("{s} is a directory", .{name}), .hint = .{ .code = .not_executable, .text = mem.print("a directory cannot run; to look inside it use `ls {s}`, to go there `cd {s}`", .{ name, name }) } }
        else if (kind != .none)
            .{ .span = at, .status = 126, .message = mem.print("{s} is not executable", .{name}), .hint = .{ .code = .not_executable, .text = mem.print("make it executable with `chmod +x {s}`, or run it as `dksh {s}`", .{ name, name }) } }
        else
            .{ .span = at, .status = 127, .message = mem.print("command not found: {s}", .{name}), .hint = missingHint(ip, cmd, argv.items, env) };
    }
    if (ip.trace) traceCommand(ip, cmd.span, sets, argv.items);
    return .{ .span = cmd.span, .argv = args, .target = target, .redirs = redirs, .sets = sets, .missing = if (missing) |m| boxed(m) else null };
}

// --------------------------------------------------------------- redirection

/// Redirect the shell's own output while a chain writes its result.
pub fn redirect(ip: *Interp, redirs: []const ast.Redirect, env: *Env) Error![3]sys.fd_t {
    const cmd: ast.Command = .{ .span = redirs[0].span, .words = &.{}, .redirs = redirs };
    var list: std.ArrayList(Redir) = .empty;
    defer closeRedirs(list.items);
    openRedirs(ip, cmd, env, &list) catch |e| {
        // Not a command of its own: it stays an error that ends the statement.
        ip.err.redirect = false;
        return e;
    };
    const opened = list.items;
    var saved: [3]sys.fd_t = .{ -1, -1, -1 };
    for (0..3) |i| {
        const rc = linux.fcntl(@intCast(i), linux.F.DUPFD_CLOEXEC, 10);
        if (linux.errno(rc) == .SUCCESS) saved[i] = @intCast(rc);
    }
    if (!applyRedirs(opened)) {
        unredirect(saved);
        return ip.raise(redirs[0].span, "cannot redirect", .{});
    }
    return saved;
}

pub fn unredirect(saved: [3]sys.fd_t) void {
    for (saved, 0..) |s, i| {
        if (s >= 0) {
            sys.dup2(s, @intCast(i)) catch {};
            sys.close(s);
        }
    }
}

fn closeRedirs(redirs: []const Redir) void {
    for (redirs) |r| if (r.fd >= 0) sys.close(r.fd);
}

/// Apply redirections (already opened by `prepare`) to this process.
/// Returns false after printing why on failure.
fn applyRedirs(redirs: []const Redir) bool {
    for (redirs) |r| switch (r.kind) {
        .out, .append => sys.dup2(r.fd, 1) catch return false,
        .err, .err_append => sys.dup2(r.fd, 2) catch return false,
        .both, .both_append => {
            sys.dup2(r.fd, 1) catch return false;
            sys.dup2(r.fd, 2) catch return false;
        },
        .in => sys.dup2(r.fd, 0) catch return false,
        .err_to_out => sys.dup2(1, 2) catch return false,
        .here_string => {
            const text = mem.print("{s}\n", .{r.arg});
            if (text.len > 60000) {
                sys.write(2, source.render("error", "here-string is too long (limit 60000 bytes)", r.span));
                return false;
            }
            const p = sys.pipe() catch return false;
            sys.write(p[1], text);
            sys.close(p[1]);
            sys.dup2(p[0], 0) catch return false;
            sys.close(p[0]);
        },
    };
    return true;
}

// ------------------------------------------------------------------ execution

const cmdargs = @import("cmdargs.zig");

fn strArgs(argv: []const []const u8) []const Value {
    const vals = mem.gpa.alloc(Value, argv.len) catch @panic("out of memory");
    for (argv, 0..) |a, i| vals[i] = .{ .str = a };
    return vals;
}

/// A builtin's status once it is done: 1, with a message, when what it printed
/// could not be written. `before` is what an outer builtin had already noted.
fn checkOutput(name: []const u8, status: u8, before: ?linux.E) u8 {
    const failed = sys.stdout_failed;
    sys.stdout_failed = before;
    const e = failed orelse return status;
    sys.last_errno = e;
    sys.write(2, mem.print("dksh: {s}: write error: {s}\n", .{ name, sys.errnoText() }));
    return if (status == 0) 1 else status;
}

fn runLocal(ip: *Interp, st: Stage) Error!u8 {
    // `> file` with no command: the redirections were all there is to do.
    if (st.argv.len == 0) return 0;
    // `status()` forgives a missing command only where it is written, not in
    // a function or file it runs.
    const depth = ip.status_depth;
    ip.status_depth = 0;
    defer ip.status_depth = depth;
    switch (st.target) {
        .func => |f| {
            // A function that declares flags or types sorts its words by them.
            if (cmdargs.wantsHelp(f, st.argv[1..])) {
                const before = sys.stdout_failed;
                sys.stdout_failed = null;
                sys.write(1, cmdargs.helpText(f));
                return checkOutput(st.argv[0], 0, before);
            }
            const bound = try cmdargs.bind(ip, f, st.argv[1..], st.span);
            ip.named = bound.named;
            _ = try ip.callFunc(f, f.self_obj, bound.args, st.span);
            return 0;
        },
        .builtin => |b| {
            // `source` runs a whole file, whose commands each answer for themselves.
            if (std.mem.eql(u8, st.argv[0], "source") and !builtins.helpRequested(st.argv[0], st.argv)) return b(ip, st.argv, st.span);
            const before = sys.stdout_failed;
            sys.stdout_failed = null;
            const status = if (builtins.helpRequested(st.argv[0], st.argv))
                try builtins.helpPage(ip, st.argv[0], st.span)
            else
                try b(ip, st.argv, st.span);
            return checkOutput(st.argv[0], status, before);
        },
        else => unreachable,
    }
}

pub fn buildEnvp(ip: *Interp) [*:null]const ?[*:0]const u8 {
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

fn execExternal(ip: *Interp, st: Stage) noreturn {
    const argv = mem.gpa.alloc(?[*:0]const u8, st.argv.len + 1) catch sys.exit(127);
    for (st.argv, 0..) |a, i| {
        const z = sys.dupeZ(mem.gpa, a) catch sys.exit(127);
        argv[i] = z.ptr;
    }
    argv[st.argv.len] = null;
    const e = sys.execve(st.target.external, @ptrCast(argv.ptr), buildEnvp(ip));
    var shown: std.ArrayList(u8) = .empty;
    source.printable(&shown, st.argv[0], false);
    // A script whose `#!` line names an interpreter that is missing or cannot
    // run fails the same way as the script itself: say which one.
    if (shebangInterpreter(st.target.external)) |interp_path| {
        if (e == .NOENT or e == .ACCES) {
            var named: std.ArrayList(u8) = .empty;
            source.printable(&named, interp_path, false);
            const why = if (e == .NOENT) "was not found" else "is not executable";
            sys.write(2, mem.print("dksh: {s}: the interpreter {s} named on its #! line {s}\n", .{ shown.items, named.items, why }));
            sys.exit(126);
        }
    }
    // A text file that the kernel will not run (no `#!` on its first line, or a
    // blank line before it) is run by dksh itself, as a shell script, like sh and bash do.
    if (e == .NOEXEC and isTextFile(st.target.external)) {
        const self_argv = mem.gpa.alloc(?[*:0]const u8, st.argv.len + 1) catch sys.exit(127);
        self_argv[0] = "dksh";
        for (st.argv[1..], 1..) |a, i| {
            const z = sys.dupeZ(mem.gpa, a) catch sys.exit(127);
            self_argv[i] = z.ptr;
        }
        const target_z = sys.dupeZ(mem.gpa, st.target.external) catch sys.exit(127);
        // argv for dksh: the script's path, then its arguments.
        const run_argv = mem.gpa.alloc(?[*:0]const u8, st.argv.len + 2) catch sys.exit(127);
        run_argv[0] = "dksh";
        run_argv[1] = target_z.ptr;
        for (self_argv[1..st.argv.len], 0..) |a, i| run_argv[2 + i] = a;
        run_argv[st.argv.len + 1] = null;
        const me = sys.selfPath(mem.gpa);
        const me_z = sys.dupeZ(mem.gpa, if (me.len > 0) me else "/proc/self/exe") catch sys.exit(127);
        _ = sys.execve(me_z, @ptrCast(run_argv.ptr), buildEnvp(ip));
    }
    const msg = switch (e) {
        .NOENT => "No such file or directory",
        .ACCES => "Permission denied",
        .@"2BIG" => "the arguments and environment are too long",
        .NOEXEC => "Exec format error (no #! line on the first line; run it as `dksh FILE`, or start the file with `#!/usr/bin/env dksh`)",
        else => "cannot execute",
    };
    sys.write(2, mem.print("dksh: {s}: {s}\n", .{ shown.items, msg }));
    sys.exit(if (e == .NOENT) 127 else 126);
}

/// A file whose first bytes hold no NUL: text, which a shell may run as a script.
fn isTextFile(path: []const u8) bool {
    const fd = sys.open(mem.gpa, path, .{ .CLOEXEC = true }, 0) catch return false;
    defer sys.close(fd);
    var buf: [512]u8 = undefined;
    const n = sys.read(fd, &buf) catch return false;
    return n > 0 and std.mem.indexOfScalar(u8, buf[0..n], 0) == null;
}

/// The program named on the `#!` line of the file, if it has one.
fn shebangInterpreter(path: []const u8) ?[]const u8 {
    const fd = sys.open(mem.gpa, path, .{ .CLOEXEC = true }, 0) catch return null;
    defer sys.close(fd);
    var buf: [256]u8 = undefined;
    const n = sys.read(fd, &buf) catch return null;
    if (n < 3 or buf[0] != '#' or buf[1] != '!') return null;
    var rest = std.mem.trimStart(u8, buf[2..n], " \t");
    const end = std.mem.indexOfAny(u8, rest, " \t\r\n") orelse rest.len;
    rest = rest[0..end];
    return if (rest.len == 0) null else mem.dupe(rest);
}

/// Body of a forked child: never returns.
/// Whether the pending error is a command that failed, which `||`, `&&` and
/// conditions take as the status of whatever was running it.
fn commandFailure(ip: *const Interp) bool {
    return (ip.err.kind == .command or ip.err.redirect) and !ip.err.stops;
}

fn childMain(ip: *Interp, st: Stage, handled: bool) noreturn {
    ip.in_child = true;
    ip.interactive = false;
    if (!applyRedirs(st.redirs)) sys.exit(1);
    _ = applySets(ip, st.sets);
    switch (st.target) {
        .external => execExternal(ip, st),
        .missing => {
            saySo(ip, st.missing.?);
            sys.exit(st.missing.?.status);
        },
        else => {
            const status = runLocal(ip, st) catch |e| switch (e) {
                error.Raise => blk: {
                    if (!handled or !commandFailure(ip) or ip.err.not_found or ip.err.redirect) ip.report();
                    break :blk ip.errorStatus();
                },
                error.Exit => ip.exit_code,
                else => 0,
            };
            sys.exit(status);
        },
    }
}

/// `exec` with no program: its redirections are the shell's from here on.
fn keepsRedirs(st: Stage) bool {
    if (st.target != .builtin or st.redirs.len == 0 or st.argv.len == 0 or !std.mem.eql(u8, st.argv[0], "exec")) return false;
    return st.argv.len == 1 or (st.argv.len == 2 and std.mem.eql(u8, st.argv[1], "--"));
}

fn runInProcess(ip: *Interp, st: Stage, handled: bool) Error!u8 {
    defer closeRedirs(st.redirs);
    if (keepsRedirs(st)) return if (applyRedirs(st.redirs)) 0 else 1;
    var saved: [3]sys.fd_t = .{ -1, -1, -1 };
    if (st.redirs.len > 0) {
        for (0..3) |i| {
            const rc = linux.fcntl(@intCast(i), linux.F.DUPFD_CLOEXEC, 10);
            if (linux.errno(rc) == .SUCCESS) saved[i] = @intCast(rc);
        }
    }
    defer for (saved, 0..) |s, i| {
        if (s >= 0) {
            sys.dup2(s, @intCast(i)) catch {};
            sys.close(s);
        }
    };
    if (!applyRedirs(st.redirs)) return 1;
    const old = applySets(ip, st.sets);
    defer restoreEnv(ip, st.sets, old);
    return runLocal(ip, st) catch |e| {
        // A command that failed inside ends the function there.
        if (e != error.Raise or !handled or !commandFailure(ip)) return e;
        if (ip.promptInterrupt()) return ip.interrupted();
        if (ip.err.not_found or ip.err.redirect) ip.report();
        return ip.errorStatus();
    };
}

const PipeResult = struct {
    status: u8,
    span: Span,
    exempt: bool = false,
    /// The command that gave `status`, for the error message.
    stage: ?Stage = null,
};

fn runPipeline(ip: *Interp, pl: ast.Pipeline, env: *Env, strict: bool, at_prompt: bool, handled: bool) Error!PipeResult {
    var res = try runPipelineRaw(ip, pl, env, strict, at_prompt and !pl.negate, handled or pl.negate);
    if (pl.negate) {
        res.status = if (res.status == 0) 1 else 0;
        res.exempt = true; // `! cmd` is a test, not a failure
    }
    return res;
}

/// Whether `cmd`, typed at the prompt and writing to the terminal, is a plain
/// bare name. `command ls` and `/bin/ls` ask for the program's own text.
fn plainName(cmd: ast.Command, st: Stage) bool {
    if (cmd.words.len == 0 or cmd.words[0].parts.len != 1 or st.redirs.len != 0) return false;
    const part = cmd.words[0].parts[0];
    return part == .text and !part.text.quoted and std.mem.eql(u8, part.text.s, st.argv[0]);
}

/// The function a command runs in, for the structured trace.
fn currentFunction(ip: *Interp) ?[]const u8 {
    const f = ip.frames.getLastOrNull() orelse return null;
    if (f.module) return null;
    const label = f.label();
    return label[0 .. label.len - 2];
}

fn runPipelineRaw(ip: *Interp, pl: ast.Pipeline, env: *Env, strict: bool, at_prompt: bool, handled: bool) Error!PipeResult {
    const stages = mem.gpa.alloc(Stage, pl.cmds.len) catch @panic("out of memory");
    for (pl.cmds, 0..) |c, i| stages[i] = try prepare(ip, c, env, strict, false);
    if (!analysis.timing()) return runStages(ip, pl, stages, strict, at_prompt, handled);
    const began = analysis.began();
    const res = runStages(ip, pl, stages, strict, at_prompt, handled) catch |e| {
        reportStages(ip, stages, if (e == error.Exit) ip.exit_code else 1, began);
        return e;
    };
    reportStages(ip, stages, res.status, began);
    return res;
}

/// Tell the structured trace and the profile that these commands finished.
fn reportStages(ip: *Interp, stages: []const Stage, status: u8, began: analysis.Started) void {
    const function = currentFunction(ip);
    for (stages, 0..) |st, i| {
        const code = if (stages.len > 1 and ip.pipe_status.len == stages.len) ip.pipe_status[i] else status;
        const kind: []const u8 = switch (st.target) {
            .func => "function",
            .builtin => "builtin",
            .external => "external",
            .missing => "missing",
        };
        analysis.command(st.span, function, st.argv, st.sets, kind, code, began);
    }
}

fn runStages(ip: *Interp, pl: ast.Pipeline, stages: []Stage, strict: bool, at_prompt: bool, handled: bool) Error!PipeResult {
    // A redirection that failed, with nothing to handle it, ends the script
    // before any command of the pipeline starts.
    if (ip.errexit and !handled) for (stages) |st| {
        if (st.missing) |m| if (m.redirect != null and (strict or stages.len > 1)) {
            for (stages) |other| closeRedirs(other.redirs);
            return raiseMissing(ip, st);
        };
    };
    if (stages.len == 1) {
        const st = stages[0];
        switch (st.target) {
            .missing => {
                defer closeRedirs(st.redirs);
                if (strict and ip.errexit and !handled) return raiseMissing(ip, st);
                sayMissing(ip, st);
                return .{ .status = st.missing.?.status, .span = st.span, .stage = st };
            },
            .func, .builtin => return .{ .status = try runInProcess(ip, st, handled), .span = st.span, .stage = st },
            .external => |path| if (becomesProgram(ip, pl)) {
                _ = applyRedirs(st.redirs) or sys.exit(1);
                _ = applySets(ip, st.sets);
                ip.in_child = true;
                term.restoreNow();
                jobs.resetSignals();
                execExternal(ip, st);
            } else if (at_prompt and ip.interactive and !ip.in_child and ip.status_depth == 0 and
                sys.isatty(0) and sys.isatty(1) and plainName(pl.cmds[0], st))
            {
                if (structured.promptDescription(ip, st.argv, path)) |d| return runShown(ip, stages, d, pl.span);
            },
        }
    }
    return runForked(ip, stages, pl.span, handled);
}

/// `dksh -c 'prog args'`, and nothing else: the shell has nothing left to do once the program ends, so it becomes
/// the program, as bash does. The program is then the process the caller started: signals reach it alone, `kill` of
/// the pid hits it, and there is no wrapper left over (`script -c`, `ssh host cmd`, `su -c` run `$SHELL -c`).
/// Not when something needs the shell afterwards: a trap or `EXIT` handler, a background job or an open pty, a
/// debugger or a profile run, a terminal at the prompt.
fn becomesProgram(ip: *Interp, pl: ast.Pipeline) bool {
    const only = ip.exec_final orelse return false;
    if (pl.span.file != only.file or pl.span.start < only.start or pl.span.end > only.end) return false;
    if (ip.interactive or ip.in_child or ip.depth != 0 or ip.status_depth != 0 or ip.debug != null) return false;
    if (ip.traps.count() != 0 or ip.exit_trap != null or jobs.count() != 0 or pty.anyOpen()) return false;
    if (analysis.active != null or analysis.trace_path != null) return false;
    return true;
}

fn runForked(ip: *Interp, stages: []const Stage, span: Span, handled: bool) Error!PipeResult {
    const pids = mem.gpa.alloc(sys.pid_t, stages.len) catch @panic("out of memory");
    var prev_read: sys.fd_t = -1;
    var pgid: sys.pid_t = 0;
    for (stages, 0..) |st, i| {
        var fds: [2]sys.fd_t = .{ -1, -1 };
        if (i + 1 < stages.len) {
            fds = sys.pipe() catch return ip.raise(span, "cannot create pipe: {s}", .{sys.errnoText()});
        }
        const pid = sys.fork() catch return ip.raise(span, "cannot fork: {s}", .{sys.errnoText()});
        if (pid == 0) {
            jobs.childSetup(pgid, ip.interactive, true);
            if (prev_read >= 0) sys.dup2(prev_read, 0) catch sys.exit(1);
            if (fds[1] >= 0) sys.dup2(fds[1], 1) catch sys.exit(1);
            if (prev_read >= 0) sys.close(prev_read);
            if (fds[0] >= 0) sys.close(fds[0]);
            if (fds[1] >= 0) sys.close(fds[1]);
            childMain(ip, st, handled);
        }
        if (pgid == 0) pgid = pid;
        jobs.parentSetup(ip, pid, pgid, ip.interactive);
        pids[i] = pid;
        if (prev_read >= 0) sys.close(prev_read);
        if (fds[1] >= 0) sys.close(fds[1]);
        prev_read = fds[0];
    }
    if (prev_read >= 0) sys.close(prev_read);
    for (stages) |st| closeRedirs(st.redirs);

    var status: u8 = 0;
    var fail_span = stages[stages.len - 1].span;
    // What each step gave, for pipeStatus().
    const codes = mem.gpa.alloc(u8, stages.len) catch @panic("out of memory");
    @memset(codes, 0);
    defer if (stages.len > 1) {
        ip.pipe_status = codes;
    };
    if (ip.interactive) {
        // Foreground job owns the terminal while it runs.
        const r = jobs.waitForeground(ip, pids, pgid, stages[0].span.join(stages[stages.len - 1].span), codes);
        // The report names the stage that failed (the last one that did), as the branch below does.
        var failed = stages.len - 1;
        var k = stages.len;
        while (k > 0) {
            k -= 1;
            if (codes[k] != 0 and !(codes[k] == 141 and k + 1 < stages.len)) {
                failed = k;
                break;
            }
        }
        return .{ .status = r, .span = stages[failed].span, .stage = stages[failed] };
    }
    var fail_stage = stages[stages.len - 1];
    for (pids, 0..) |pid, i| {
        const r = sys.waitpid(pid, 0) catch continue;
        const s = sys.exitStatus(r.status);
        codes[i] = s;
        // An upstream stage killed by SIGPIPE only means the reader finished
        // early (`yes | head`); that is not a failure.
        if (s == 141 and i + 1 < pids.len) continue;
        if (s != 0) {
            status = s;
            fail_span = stages[i].span;
            fail_stage = stages[i];
        }
    }
    return .{ .status = status, .span = fail_span, .stage = fail_stage };
}

/// The write end of the pipe that feeds the first command of a source: the
/// commands forked by `launch` that do not exec close it.
pub var feed_close: sys.fd_t = -1;

/// A command running as the source of a `|>` chain.
pub const Spawned = struct {
    /// Its standard output; -1 once it has been waited for.
    fd: sys.fd_t,
    pids: []sys.pid_t,
    stages: []const Stage,
    /// Set when the last command was asked for JSON.
    desc: ?structured.Description,
    name: []const u8,
    /// The last command's output comes to the shell; else it goes where the
    /// shell's does.
    capture: bool = true,
    /// Already waited for.
    done: bool = false,
    /// Which command gave the status.
    failed: usize = 0,
    /// Records were given to the first command.
    fed_files: bool = false,
    /// Runs still to come, when records are more than one run takes.
    runs: []const []const []const u8 = &.{},
    /// Its own process group while the shell has job control, so that Ctrl-C
    /// and Ctrl-Z reach it and not the shell; 0 when it shares the shell's.
    pgid: sys.pid_t = 0,
    /// The terminal was given to that group and not yet taken back.
    held: bool = false,
    /// What each process's wait gave, once it was reaped early (-1: not yet).
    reaped: []i32 = &.{},
};

fn missingHint(ip: *Interp, cmd: ast.Command, argv: []const []const u8, env: *Env) hints.Hint {
    if (cmd.words.len > 0) {
        for (cmd.words[0].parts) |part| {
            if (part != .cmd_sub) continue;
            return .{ .code = .substitution_as_command, .text = "the output of `$( )` was run as a command; write `echo` before it to see it, or `var x = ` to keep it" };
        }
    }
    if (argv.len > 0 and std.mem.indexOfScalar(u8, argv[0], '/') == null) {
        if (env.lookup(argv[0])) |v| switch (v.value) {
            .func, .native, .bound, .class => {},
            else => return hints.variableCommand(argv),
        };
    }
    var functions: std.ArrayList([]const u8) = .empty;
    var at: ?*Env = env;
    while (at) |e| : (at = e.parent) {
        for (e.entries()) |v| if (v.slot.value == .func) functions.append(mem.gpa, v.name) catch break;
    }
    const path = if (ip.env_map.get("PATH")) |p| (if (p == .str) p.str else "") else "";
    // Whether `while` stands before it, as in `while read line`.
    const before = source.get(cmd.span.file).text;
    var head = std.mem.trimEnd(u8, before[0..@min(cmd.span.start, before.len)], " \t!");
    head = std.mem.trimEnd(u8, head, " \t");
    return hints.missingCommand(argv, functions.items, path, std.mem.endsWith(u8, head, "while"));
}

/// A bare word before `|>` is a program, whatever else has that name.
fn hintSource(ip: *Interp, cmd: ast.Command, env: *Env) Error!void {
    if (cmd.words.len == 0 or cmd.words[0].parts.len != 1) return;
    const part = cmd.words[0].parts[0];
    if (part != .text or part.text.quoted) return;
    const name = part.text.s;
    const v = env.lookup(name) orelse return;
    if (builtins.findCommand(name) != null or cmdhash.find(ip, name, false) != null) return;
    if (v.value == .func) return ip.raiseCommand(cmd.words[0].span, 127, &.{name}, "command not found: {s}; for your function's result write {s}()", .{ name, name });
    if (v.value != .native) return ip.raiseCommand(cmd.words[0].span, 127, &.{name}, "command not found: {s}; for the variable write ${s}", .{ name, name });
}

/// Start `cl` with its output readable by the shell. The last command skips
/// functions and, when a description file applies, is asked for JSON. `input`
/// is the first command's standard input, or -1 to leave it alone; `files`
/// are given to the first command (see feed.zig).
pub fn spawnSource(ip: *Interp, cl: *const ast.CommandList, env: *Env, input: sys.fd_t, files: ?[]const []const u8, span: Span, wanted: bool) Error!Spawned {
    const cmds = cl.first.cmds;
    const fed = input >= 0 or files != null;
    try hintSource(ip, cmds[cmds.len - 1], env);
    const stages = mem.gpa.alloc(Stage, cmds.len) catch @panic("out of memory");
    for (cmds, 0..) |c, i| {
        stages[i] = try prepare(ip, c, env, true, i + 1 == cmds.len or (fed and i == 0));
        if (stages[i].target == .missing) {
            for (stages[0 .. i + 1]) |st| closeRedirs(st.redirs);
            return raiseMissing(ip, stages[i]);
        }
    }

    const last = &stages[stages.len - 1];
    var desc: ?structured.Description = null;
    if (last.target == .external and wanted) {
        desc = structured.describe(ip, last.argv, last.target.external);
        if (desc) |d| if (d.json_args == null) {
            desc = null;
        };
        if (desc) |d| {
            const bare = structured.withoutFormatting(last.argv[0], d, last.argv[1..]);
            last.argv = structured.withJson(d, std.mem.concat(mem.gpa, []const u8, &.{ last.argv[0..1], bare }) catch @panic("out of memory"));
        }
    }

    var in = input;
    var rest: []const []const []const u8 = &.{};
    var records: sys.fd_t = -1;
    defer if (records >= 0) sys.close(records);
    if (files) |list| {
        const plan = feed.plan(ip, stages[0].argv, if (stages[0].target == .external) stages[0].target.external else null, list, span) catch |e| {
            for (stages) |st| closeRedirs(st.redirs);
            return e;
        };
        stages[0].argv = plan.runs[0];
        rest = plan.runs[1..];
        records = plan.input;
        in = plan.input;
    }
    var spawned: Spawned = .{ .fd = -1, .pids = &.{}, .stages = stages, .desc = desc, .name = last.argv[0], .runs = rest, .fed_files = files != null, .capture = wanted };
    try launch(ip, &spawned, in, cl.span);
    return spawned;
}

/// A command typed at the prompt whose output is to be shown as a table. It
/// is already prepared, so nothing in its words is expanded twice.
fn runShown(ip: *Interp, stages: []Stage, shown: structured.Shown, span: Span) Error!PipeResult {
    const st = &stages[0];
    const written = st.*;
    st.argv = shown.argv;
    var spawned: Spawned = .{ .fd = -1, .pids = &.{}, .stages = stages, .desc = shown.desc, .name = st.argv[0] };
    try launch(ip, &spawned, -1, span);
    const status = try structured.showPrompt(ip, spawned, written.span);
    return .{ .status = status, .span = written.span, .stage = written };
}

/// Fork the commands of a source.
fn launch(ip: *Interp, spawned: *Spawned, input: sys.fd_t, span: Span) Error!void {
    const stages = spawned.stages;
    // `-x` again, when dksh added to what was written.
    if (ip.trace and spawned.fed_files) traceCommand(ip, stages[0].span, stages[0].sets, stages[0].argv);
    if (ip.trace and spawned.desc != null and !(spawned.fed_files and stages.len == 1)) traceCommand(ip, stages[stages.len - 1].span, stages[stages.len - 1].sets, stages[stages.len - 1].argv);
    const pids = mem.gpa.alloc(sys.pid_t, stages.len) catch @panic("out of memory");
    var prev_read: sys.fd_t = -1;
    // The line can stop and go on again (jobs.zig) only where it is on its own stack.
    const grouped = ip.interactive and jobs.suspendable(ip) != null;
    var pgid: sys.pid_t = 0;
    for (stages, 0..) |st, i| {
        const piped = spawned.capture or i + 1 < stages.len;
        const fds: [2]sys.fd_t = if (piped) sys.pipe() catch return ip.raise(span, "cannot create pipe: {s}", .{sys.errnoText()}) else .{ -1, -1 };
        const pid = sys.fork() catch return ip.raise(span, "cannot fork: {s}", .{sys.errnoText()});
        if (pid == 0) {
            if (grouped) {
                jobs.childSetup(pgid, true, true);
            } else if (ip.interactive) {
                // These stay in the shell's process group, so Ctrl-C reaches
                // them while the shell reads. Ctrl-Z stays ignored: the line
                // could not be stopped and go on again.
                jobs.resetSignals();
                signals.set(.TSTP, .ignore);
            }
            if (feed_close >= 0) sys.close(feed_close);
            if (i == 0 and input >= 0) sys.dup2(input, 0) catch sys.exit(1);
            if (prev_read >= 0) sys.dup2(prev_read, 0) catch sys.exit(1);
            if (piped) sys.dup2(fds[1], 1) catch sys.exit(1);
            if (prev_read >= 0) sys.close(prev_read);
            if (piped) {
                sys.close(fds[0]);
                sys.close(fds[1]);
            }
            childMain(ip, st, false);
        }
        if (grouped) {
            if (pgid == 0) pgid = pid;
            jobs.parentSetup(ip, pid, pgid, true);
        }
        pids[i] = pid;
        if (prev_read >= 0) sys.close(prev_read);
        if (piped) sys.close(fds[1]);
        prev_read = fds[0];
    }
    // Later runs use the same redirections.
    if (spawned.runs.len == 0) {
        for (stages) |st| closeRedirs(st.redirs);
    }
    spawned.fd = prev_read;
    spawned.pids = pids;
    spawned.done = false;
    spawned.pgid = pgid;
    spawned.reaped = mem.gpa.alloc(i32, pids.len) catch @panic("out of memory");
    @memset(spawned.reaped, -1);
    if (pgid != 0) {
        jobs.takeTerminal(pgid);
        spawned.held = true;
    }
}

/// Start the next run, if there is one.
pub fn nextRun(ip: *Interp, spawned: *Spawned) Error!bool {
    if (spawned.runs.len == 0) return false;
    const stages = @constCast(spawned.stages);
    stages[0].argv = spawned.runs[0];
    spawned.runs = spawned.runs[1..];
    try launch(ip, spawned, -1, stages[0].span);
    return true;
}

/// No further runs: let go of the redirections kept for them.
pub fn dropRuns(spawned: *Spawned) void {
    if (spawned.runs.len == 0) return;
    spawned.runs = &.{};
    for (spawned.stages) |st| closeRedirs(st.redirs);
}

/// The error for a source whose command `failed` ended with `status`.
pub fn raiseSource(ip: *Interp, spawned: Spawned, failed: usize, status: u8) Error {
    const st = spawned.stages[failed];
    return ip.raiseCommand(st.span, status, st.argv, "command failed with status {d}{s}: {s}", .{ status, hints.statusMeaning(status), commandLine(st) });
}

/// Run a command list. `strict` marks a normal statement: a failing last
/// command raises (when `ip.errexit`), and an unknown command is an error.
pub fn runCommandList(ip: *Interp, cl: *const ast.CommandList, env: *Env, strict: bool) Error!u8 {
    return runList(ip, cl, env, strict, false);
}

/// Run a command list whose failure the script looks at: a condition,
/// `status()` or `capture()`.
pub fn runHandled(ip: *Interp, cl: *const ast.CommandList, env: *Env) Error!u8 {
    return runList(ip, cl, env, false, true);
}

fn runList(ip: *Interp, cl: *const ast.CommandList, env: *Env, strict: bool, handled: bool) Error!u8 {
    if (strict) ip.status_read = false;
    if (cl.background) return runBackground(ip, cl, env);
    // What `||` or `&&` follows is handled too.
    var res = try runPipeline(ip, cl.first, env, strict and cl.rest.len == 0, cl.at_prompt and cl.rest.len == 0, handled or cl.rest.len > 0);
    var status = res.status;
    var last_ran: usize = 0;
    for (cl.rest, 0..) |ch, i| {
        const run = if (ch.and_) status == 0 else status != 0;
        if (!run) continue;
        // `false || status` sees the status of `false`.
        if (strict) ip.last_status = status;
        if (ch.stmt) |tail| {
            // A call, `break`, `continue` or `return`: it ran, so the list succeeded.
            try ip.execStmt(tail, env);
            res = .{ .status = 0, .span = tail.span };
            status = 0;
            last_ran = i + 1;
            continue;
        }
        res = try runPipeline(ip, ch.p, env, strict and i + 1 == cl.rest.len, false, handled or i + 1 < cl.rest.len);
        status = res.status;
        last_ran = i + 1;
    }
    if (strict and ip.errexit and status != 0 and last_ran == cl.rest.len and !res.exempt) {
        const text = if (res.stage) |st| commandLine(st) else commandText(res.span);
        const argv: []const []const u8 = if (res.stage) |st| st.argv else &.{};
        return ip.raiseCommand(res.span, status, argv, "command failed with status {d}{s}: {s}", .{ status, hints.statusMeaning(status), text });
    }
    if (ip.want_failed and status != 0) {
        if (res.stage) |st| {
            ip.failed_text = commandLine(st);
            ip.failed_argv = st.argv;
        }
    }
    // Only statements update `$?`-style state; conditions and status() do not.
    // A bare `status` only reads it.
    if (strict and !ip.status_read) ip.last_status = status;
    return status;
}

fn commandText(span: Span) []const u8 {
    const text = source.get(span.file).text;
    const s = @min(span.start, text.len);
    const e = @min(span.end, text.len);
    return std.mem.trim(u8, text[s..e], " \t\n");
}

fn runBackground(ip: *Interp, cl: *const ast.CommandList, env: *Env) Error!u8 {
    const pid = sys.fork() catch return ip.raise(cl.span, "cannot fork: {s}", .{sys.errnoText()});
    if (pid == 0) {
        sys.keepAfterParent();
        ip.in_child = true;
        jobs.childSetup(0, ip.interactive, false);
        if (!ip.interactive) jobs.ignoreInterrupts();
        ip.interactive = false; // not the terminal owner; stages stay in this job's group
        // Background jobs must not read the terminal.
        if (sys.open(mem.gpa, "/dev/null", .{ .CLOEXEC = true }, 0)) |fd| {
            sys.dup2(fd, 0) catch {};
            sys.close(fd);
        } else |_| {}
        var copy = cl.*;
        copy.background = false;
        const st = runInBackground(ip, &copy, env) catch |e| switch (e) {
            error.Raise => blk: {
                ip.report();
                break :blk ip.errorStatus();
            },
            error.Exit => ip.exit_code,
            else => 0,
        };
        sys.exit(st);
    }
    jobs.parentSetup(ip, pid, pid, ip.interactive);
    jobs.addBackground(pid, commandText(cl.span), ip.interactive);
    return 0;
}

/// In the process made for a background job: a lone program takes the process
/// over, so that signalling the job reaches the program itself.
fn runInBackground(ip: *Interp, cl: *const ast.CommandList, env: *Env) Error!u8 {
    if (cl.rest.len == 0 and cl.first.cmds.len == 1 and !cl.first.negate) {
        const st = try prepare(ip, cl.first.cmds[0], env, false, false);
        childMain(ip, st, false);
    }
    return runCommandList(ip, cl, env, false);
}

/// Run `cl` with standard output captured; one trailing newline is removed.
pub fn capture(ip: *Interp, cl: *const ast.CommandList, env: *Env) Error![]const u8 {
    const p = sys.pipe() catch return ip.raise(cl.span, "cannot create pipe: {s}", .{sys.errnoText()});
    // The child reports which command failed, as it ran, through `why`.
    var why: [2]sys.fd_t = undefined;
    if (linux.errno(linux.pipe2(&why, .{ .CLOEXEC = true, .NONBLOCK = true })) != .SUCCESS) why = .{ -1, -1 };
    defer if (why[0] >= 0) sys.close(why[0]);
    const pid = sys.fork() catch return ip.raise(cl.span, "cannot fork: {s}", .{sys.errnoText()});
    if (pid == 0) {
        ip.in_child = true;
        ip.interactive = false;
        ip.want_failed = true;
        ip.failed_text = "";
        ip.failed_argv = &.{};
        sys.dup2(p[1], 1) catch sys.exit(1);
        sys.close(p[0]);
        sys.close(p[1]);
        const st = runCommandList(ip, cl, env, false) catch |e| switch (e) {
            error.Raise => blk: {
                ip.report();
                if (ip.err.kind == .command) ip.failed_argv = ip.err.argv;
                break :blk ip.errorStatus();
            },
            error.Exit => ip.exit_code,
            else => 0,
        };
        // The command as text, then each argument, separated by NUL.
        if (st != 0 and why[1] >= 0) {
            var report: std.ArrayList(u8) = .empty;
            report.appendSlice(mem.gpa, ip.failed_text) catch @panic("out of memory");
            report.append(mem.gpa, 0) catch @panic("out of memory");
            for (ip.failed_argv) |a| {
                report.appendSlice(mem.gpa, a) catch @panic("out of memory");
                report.append(mem.gpa, 0) catch @panic("out of memory");
            }
            sys.write(why[1], report.items);
        }
        sys.exit(st);
    }
    sys.close(p[1]);
    if (why[1] >= 0) sys.close(why[1]);
    var unread: ?[]const u8 = null;
    const out: []const u8 = sys.readAll(mem.gpa, p[0]) catch |e| blk: {
        // Output that is lost must not pass for no output.
        unread = if (e == error.OutOfMemory) "out of memory" else sys.errnoText();
        break :blk "";
    };
    sys.close(p[0]);
    const r = sys.waitpid(pid, 0) catch return ip.raise(cl.span, "wait failed", .{});
    if (unread) |why_not| return ip.raise(cl.span, "cannot read the command's output: {s}", .{why_not});
    const status = sys.exitStatus(r.status);
    if (status != 0 and ip.errexit) {
        const buf = mem.gpa.alloc(u8, 65536) catch @panic("out of memory");
        var n: usize = 0;
        if (why[0] >= 0) {
            const rc = linux.read(why[0], buf.ptr, buf.len);
            if (linux.errno(rc) == .SUCCESS) n = rc;
        }
        var parts = std.mem.splitScalar(u8, buf[0..n], 0);
        const line = parts.first();
        var argv: std.ArrayList([]const u8) = .empty;
        // Every argument ends with a NUL, so the last piece is empty.
        while (parts.next()) |a| {
            if (parts.peek() != null) argv.append(mem.gpa, a) catch @panic("out of memory");
        }
        const failed = if (line.len > 0) line else commandText(cl.span);
        return ip.raiseCommand(cl.span, status, argv.items, "command failed with status {d}{s}: {s}", .{ status, hints.statusMeaning(status), failed });
    }
    var text: []const u8 = out;
    if (text.len > 0 and text[text.len - 1] == '\n') text = text[0 .. text.len - 1];
    return text;
}

/// `capture(cmd)`: run `cl` and give its standard output, standard error and
/// exit status. Like `status()`, a failure is a result and not an error.
pub fn captureAll(ip: *Interp, cl: *const ast.CommandList, env: *Env) Error!Value {
    // Files in memory rather than pipes: with two pipes, a command filling one
    // while we read the other would never finish.
    var fds: [2]sys.fd_t = .{ -1, -1 };
    defer for (fds) |fd| if (fd >= 0) sys.close(fd);
    for (&fds) |*fd| {
        const rc = linux.memfd_create("dksh-capture", linux.MFD.CLOEXEC);
        if (linux.errno(rc) != .SUCCESS) return ip.raise(cl.span, "cannot capture: {s}", .{@tagName(linux.errno(rc))});
        fd.* = @intCast(rc);
    }
    const pid = sys.fork() catch return ip.raise(cl.span, "cannot fork: {s}", .{sys.errnoText()});
    if (pid == 0) {
        ip.in_child = true;
        ip.interactive = false;
        ip.status_depth += 1;
        sys.dup2(fds[0], 1) catch sys.exit(1);
        sys.dup2(fds[1], 2) catch sys.exit(1);
        const st = runHandled(ip, cl, env) catch |e| switch (e) {
            error.Raise => blk: {
                ip.report();
                break :blk ip.errorStatus();
            },
            error.Exit => ip.exit_code,
            else => 0,
        };
        sys.exit(st);
    }
    const r = sys.waitpid(pid, 0) catch return ip.raise(cl.span, "wait failed", .{});
    const out = Value.newMap();
    for (fds, [_][]const u8{ "out", "err" }) |fd, name| {
        _ = linux.lseek(fd, 0, linux.SEEK.SET);
        var text: []const u8 = sys.readAll(mem.gpa, fd) catch return ip.raise(cl.span, "cannot read what was captured: {s}", .{sys.errnoText()});
        if (text.len > 0 and text[text.len - 1] == '\n') text = text[0 .. text.len - 1];
        out.put(name, .{ .str = text });
    }
    out.put("status", .{ .int = sys.exitStatus(r.status) });
    return .{ .map = out };
}
