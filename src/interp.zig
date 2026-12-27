// SPDX-License-Identifier: GPL-2.0-or-later
//! Tree-walking interpreter for statements and expressions (SPEC 4).

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const libdirs = @import("libdirs.zig");
const sys = @import("sys.zig");
const source = @import("source.zig");
const parser = @import("parser.zig");
const hints = @import("hints.zig");
const helpdata = @import("helpdata.zig");
const resolver = @import("resolver.zig");
const value = @import("value.zig");
const exec = @import("exec.zig");
const builtins = @import("builtins.zig");
const ffix = @import("ffix.zig");
const regex = @import("regex.zig");
const jobs = @import("jobs.zig");
const prompts = @import("prompt.zig");
const signals = @import("signals.zig");
const deadline = @import("deadline.zig");
const term = @import("term.zig");
const chars = @import("text.zig");
const seq = @import("seq.zig");
const structured = @import("structured.zig");
const stages = @import("stages.zig");
const coro = @import("coro.zig");
const datetime = @import("datetime.zig");
const transfer = @import("transfer.zig");
const format = @import("format.zig");
const lib = @import("lib.zig");
const debug = @import("debug.zig");
const analysis = @import("analysis.zig");
const testing = @import("testing.zig");
const gc = @import("gc.zig");

const Value = value.Value;
const Env = value.Env;
const Span = ast.Span;
const Expr = ast.Expr;
const Stmt = ast.Stmt;
pub const Error = value.Error;

/// An output redirection, kept to be made again when an error is printed.
pub const Errput = struct {
    kind: ast.RedirKind,
    path: []const u8,

    fn apply(e: Errput) void {
        switch (e.kind) {
            .err_to_out => sys.dup2(1, 2) catch {},
            .out, .append, .err, .err_append, .both, .both_append => {
                const fd = sys.open(mem.gpa, e.path, .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true, .CLOEXEC = true }, 0o666) catch return;
                defer sys.close(fd);
                if (e.kind == .out or e.kind == .append or e.kind == .both or e.kind == .both_append) sys.dup2(fd, 1) catch {};
                if (e.kind == .err or e.kind == .err_append or e.kind == .both or e.kind == .both_append) sys.dup2(fd, 2) catch {};
            },
            .in, .here_string => {},
        }
    }
};

pub const ErrInfo = struct {
    message: []const u8,
    status: ?i64 = null,
    span: Span,
    /// Calls active when it was raised, outermost first.
    stack: []const source.Frame = &.{},
    /// Which built-in class a `catch` gets.
    kind: enum { plain, command, file, lock } = .plain,
    argv: []const []const u8 = &.{},
    path: []const u8 = "",
    /// The error object, when there already is one.
    object: ?*value.Object = null,
    /// The error code and `help:` line, when it is a known mistake.
    code: ?hints.Code = null,
    hint: []const u8 = "",
    /// A command error that `||` does not handle: the script raised it itself
    /// with `error()`.
    stops: bool = false,
    /// A command that could not be found or run. It says so even where its
    /// failure is handled, to where that command's `errput` sent it.
    not_found: bool = false,
    errput: []const Errput = &.{},
    /// A command's redirection could not be opened: the command failed.
    redirect: bool = false,
};

const prelude =
    \\class Error {
    \\    var message = ""
    \\    var file = ""
    \\    var line = 0
    \\    var column = 0
    \\    var stack = []
    \\    var errorCode = null
    \\    fn init(message = "") { self.message = message }
    \\}
    \\class CommandError extends Error {
    \\    var status = 1
    \\    var argv = []
    \\    fn init(message = "", status = 1, argv = []) {
    \\        super.init(message)
    \\        self.status = status
    \\        self.argv = argv
    \\    }
    \\}
    \\class FileError extends Error {
    \\    var path = ""
    \\    fn init(message = "", path = "") {
    \\        super.init(message)
    \\        self.path = path
    \\    }
    \\}
    \\class LockError extends FileError {}
;

/// The handle `pty.spawn` gives. Not an error class: declared apart.
const pty_prelude =
    \\class Pty {
    \\    var id = 0
    \\    var pid = 0
    \\}
;

pub const max_depth = 600;

/// The fields of a datetime.
pub const DateField = enum { year, month, day, hour, minute, second, nanosecond, offset, weekday, unix };

pub const NamedArg = struct { name: []const u8, value: Value };

pub const Interp = struct {
    /// Holds `env` and `args`; parent of every script and module scope.
    base: *Env,
    globals: *Env,
    env_map: *value.Map,
    err: ErrInfo = .{ .message = "", .span = .{} },
    error_class: *value.Class = undefined,
    command_error_class: *value.Class = undefined,
    file_error_class: *value.Class = undefined,
    lock_error_class: *value.Class = undefined,
    pty_class: *value.Class = undefined,
    exit_code: u8 = 0,
    /// `exit` ran; the interactive loop should stop.
    exit_requested: bool = false,
    /// Ctrl-C at the prompt is ending the command: everything unwinds as for
    /// `exit`, past any `catch`, but the shell stays.
    interrupting: bool = false,
    ret: Value = .null_,
    /// The named arguments of the call being made, taken by `callBody`.
    named: []const NamedArg = &.{},
    /// How many enums have been declared, which numbers them.
    enum_count: u64 = 0,
    /// The status of each step of the last `|` pipeline.
    pipe_status: []const u8 = &.{},
    /// The label of a `break` or `continue` on its way to its loop.
    label: ?[]const u8 = null,
    last_status: u8 = 0,
    /// How many times a statement has recorded a status (`setStatus`). An `if` branch compares it before and after
    /// to know whether a command ran in it.
    status_gen: u32 = 0,
    /// The status of the last `if` condition that was a command (0 when it was an expression).
    cond_status: u8 = 0,
    /// Failed commands raise errors (scripts) or just set the status (prompt).
    errexit: bool = true,
    interactive: bool = false,
    /// While `source` runs at an interactive shell: the globals it has declared.
    /// One that was there before is declared again, so a file can be reloaded.
    reloading: ?*std.StringHashMapUnmanaged(void) = null,
    /// `-x`: print each command, expanded, before running it.
    trace: bool = false,
    /// Set by `--debug`, or by a script that calls `breakpoint()`.
    debug: ?*debug.Debugger = null,
    /// True in a forked child (never owns the terminal or the job table).
    in_child: bool = false,
    depth: u32 = 0,
    /// Calls stop when the native stack reaches down to this address.
    stack_floor: usize = 0,
    /// `dksh -c 'cmd'` where the whole program is one plain command: the span of that command list. When it runs as
    /// an external program and nothing needs the shell afterwards, the shell becomes the program (see exec.zig).
    exec_final: ?Span = null,
    /// Set by `main` for `dksh -c`: `runSource` may then fill in `exec_final`.
    exec_wanted: bool = false,
    /// The producer now running, if any.
    gen: ?*seq.Gen = null,
    /// Active calls and imports, outermost first.
    frames: std.ArrayList(source.Frame) = .empty,
    /// Set in a `$( )` child: remember the failed command's text for the parent.
    want_failed: bool = false,
    failed_argv: []const []const u8 = &.{},
    failed_text: []const u8 = "",
    /// Where each `trap()` was installed, for errors inside the handler.
    trap_spans: [32]Span = @splat(.{}),
    exit_trap_span: Span = .{},
    /// Handlers installed with `trap()`, by signal number.
    traps: std.AutoHashMapUnmanaged(u5, Value) = .empty,
    exit_trap: ?Value = null,
    in_trap: bool = false,
    /// Nesting of `status(...)`: inside it a missing command is status 127, not an error.
    status_depth: u32 = 0,
    /// `status` just read the last status: the statement that ran it must not replace it.
    status_read: bool = false,
    source_depth: u32 = 0,
    /// Commands entered at the prompt so far (`\\#` in a prompt).
    cmd_number: usize = 0,
    modules: std.StringHashMapUnmanaged(Value) = .empty,

    pub fn init(args: []const []const u8, environ: []const [*:0]const u8) *Interp {
        const ip = mem.gpa.create(Interp) catch @panic("out of memory");
        const base = Env.create(null);
        const env_map = Value.newMap();
        for (environ) |entry| {
            const s = std.mem.span(entry);
            if (std.mem.indexOfScalar(u8, s, '=')) |eq| {
                env_map.put(mem.dupe(s[0..eq]), .{ .str = mem.dupe(s[eq + 1 ..]) });
            }
        }
        const arr = Value.newArray();
        for (args) |a| arr.items.append(mem.gpa, .{ .str = mem.dupe(a) }) catch @panic("out of memory");
        base.declare("env", .{ .map = env_map }, true);
        base.declare("args", .{ .array = arr }, true);
        ip.* = .{ .base = base, .globals = Env.create(base), .env_map = env_map };
        source.env_map = env_map;
        // The main stack may grow to its limit below where it is now.
        var limit: usize = 8 << 20;
        var r: @import("os.zig").linux.rlimit = undefined;
        if (@import("os.zig").linux.errno(@import("os.zig").linux.getrlimit(.STACK, &r)) == .SUCCESS) limit = @intCast(@min(r.cur, 256 << 20));
        ip.stack_floor = @frameAddress() -| (limit -| @min(coro.stack_margin, limit / 4));
        ip.declareErrorClasses();
        ip.declareFfiClasses();
        return ip;
    }

    // ------------------------------------------------------------- errors

    fn declareErrorClasses(ip: *Interp) void {
        for (parser.parseBuiltin(prelude)) |s| {
            const decl = s.kind.class_decl;
            ip.declareClass(decl, ip.base) catch unreachable;
            const class = ip.base.lookup(decl.name).?.value.class;
            class.is_error = true;
        }
        ip.error_class = ip.base.lookup("Error").?.value.class;
        ip.command_error_class = ip.base.lookup("CommandError").?.value.class;
        ip.file_error_class = ip.base.lookup("FileError").?.value.class;
        ip.lock_error_class = ip.base.lookup("LockError").?.value.class;
        for (parser.parseBuiltin(pty_prelude)) |s| {
            ip.declareClass(s.kind.class_decl, ip.base) catch unreachable;
        }
        ip.pty_class = ip.base.lookup("Pty").?.value.class;
    }

    /// `ffi.Pointer` and `ffi.Library`: structs written in dksh (ffix.prelude), kept out of the scripts'
    /// names: a script may have its own `Pointer`.
    fn declareFfiClasses(ip: *Interp) void {
        const env = Env.create(ip.base);
        for (parser.parseBuiltin(ffix.prelude)) |s| {
            const decl = s.kind.class_decl;
            ip.declareClass(decl, env) catch unreachable;
            const class = env.lookup(decl.name).?.value.class;
            if (std.mem.eql(u8, decl.name, "Pointer")) ffix.pointer_class = class else ffix.library_class = class;
        }
    }

    /// An error message is text: a byte of an argument that is not UTF-8 is shown as `\xNN`.
    pub fn printable(s: []const u8) []const u8 {
        if (std.unicode.utf8ValidateSlice(s)) return s;
        var out: std.ArrayList(u8) = .empty;
        var i: usize = 0;
        while (i < s.len) {
            const n = std.unicode.utf8ByteSequenceLength(s[i]) catch 0;
            if (n > 0 and i + n <= s.len and std.unicode.utf8ValidateSlice(s[i .. i + n])) {
                out.appendSlice(mem.gpa, s[i .. i + n]) catch return s;
                i += n;
            } else {
                out.print(mem.gpa, "\\x{X:0>2}", .{s[i]}) catch return s;
                i += 1;
            }
        }
        return out.items;
    }

    /// `message` led by the builtin that raised it ("text.upper: ..."), unless it names it already, or is
    /// the script's own text (`error`, `assert`, `exit`) a message for the person who runs it (`sys.requires`) or a time that ran out (`flow.timeout`).
    fn namedBy(who: []const u8, message: []const u8) []const u8 {
        const own = [_][]const u8{ "error", "assert", "exit", "sys.requires", "flow.timeout" };
        for (own) |o| if (std.mem.eql(u8, who, o)) return message;
        const short = if (std.mem.lastIndexOfScalar(u8, who, '.')) |d| who[d + 1 ..] else who;
        // already led by a name: "file.read: ...", "int(): ...", "from(\"csv\"): ..."
        var i: usize = 0;
        while (i < message.len and (std.ascii.isAlphanumeric(message[i]) or message[i] == '.' or message[i] == '_')) i += 1;
        if (i > 0 and i < message.len and (message[i] == ':' or (message[i] == '(' and i + 1 < message.len))) return message;
        if (std.mem.indexOf(u8, message, short) != null) return message;
        return mem.print("{s}: {s}", .{ who, message });
    }

    pub fn raise(ip: *Interp, span: Span, comptime fmt: []const u8, args: anytype) Error {
        var message = printable(mem.print(fmt, args));
        if (coro.native_name) |who| message = namedBy(who, message);
        ip.err = .{ .message = message, .span = span, .stack = ip.stackNow() };
        // "X needs Y, got Z" in any of its forms gets its code and conversion hint.
        if (hints.typeMismatch(ip.err.message)) |h| {
            ip.err.code = h.code;
            ip.err.hint = h.text;
        }
        return error.Raise;
    }

    /// An error with a `help:` line but no code of its own.
    pub fn raiseTip(ip: *Interp, tip: []const u8, span: Span, comptime fmt: []const u8, args: anytype) Error {
        ip.raise(span, fmt, args) catch {};
        ip.err.hint = tip;
        return error.Raise;
    }

    /// `raise` for a known mistake.
    pub fn raiseHint(ip: *Interp, code: hints.Code, hint: []const u8, span: Span, comptime fmt: []const u8, args: anytype) Error {
        ip.raise(span, fmt, args) catch {};
        ip.err.code = code;
        ip.err.hint = hint;
        return error.Raise;
    }

    /// Give the pending error its code and `help:` line.
    pub fn mark(ip: *Interp, h: hints.Hint) Error {
        ip.err.code = h.code;
        ip.err.hint = h.text;
        return error.Raise;
    }

    /// A name that is not there: moved, misspelt or never declared.
    pub fn raiseUndefined(ip: *Interp, name: []const u8, env: *Env, span: Span) Error {
        if (builtins.removed(name)) |hint| return ip.raiseHint(.renamed_function, hint, span, "`{s}` was removed", .{name});
        if (builtins.renamed(name)) |new| return ip.raiseHint(.renamed_function, mem.print("write `{s}`", .{new}), span, "`{s}` is now `{s}`", .{ name, new });
        if (std.mem.eql(u8, name, "status")) return ip.raiseHint(.positional_parameter, "the last command's status is the command `status`, or `status()` in an expression; `status(cmd)` runs a command and gives its status", span, "`status` is not a variable", .{});
        if (hints.foreignName(name)) |text| return ip.raiseHint(.undefined_name, text, span, "undefined variable `{s}`", .{name});
        var near: hints.Nearest = .{ .name = name };
        var at: ?*Env = env;
        while (at) |e| : (at = e.parent) {
            for (e.entries()) |v| near.add(v.name);
        }
        for (builtins.nativeNames()) |n| near.add(n.name);
        const hint = if (near.get()) |n| mem.print("there is a similar name: `{s}`", .{n}) else hints.undeclared(name);
        return ip.raiseHint(.undefined_name, hint, span, "undefined variable `{s}`", .{name});
    }

    pub fn divideByZero(ip: *Interp, span: Span) Error {
        return ip.raiseHint(.division_by_zero, "check the divisor first: `d != 0 ? a / d : 0`, or `if (d != 0) { ... }`", span, "division by zero", .{});
    }

    pub fn notCallable(ip: *Interp, span: Span, v: Value) Error {
        const hint = if (v == .null_)
            "the name holds null: it was never set, or a key is missing; check the spelling"
        else
            "only functions, methods and classes can be called; to use the value leave out the `( )`";
        return ip.raiseHint(.not_callable, hint, span, "{s} is not callable", .{v.typeName()});
    }

    fn notBool(ip: *Interp, span: Span, v: Value) Error {
        const hint = switch (v) {
            .int, .float => "compare it, such as `!= 0`",
            .str => "compare it, such as `!= \"\"`",
            else => "",
        };
        return ip.raiseHint(.condition_not_bool, hint, span, "condition must be a bool, got {s}", .{v.typeName()});
    }

    /// A command failed, with this exit status.
    pub fn raiseCommand(ip: *Interp, span: Span, status: i64, argv: []const []const u8, comptime fmt: []const u8, args: anytype) Error {
        // `argv` is often a temporary of the caller (`&.{name}`), gone when the caller returns; the error outlives it.
        const kept = mem.gpa.dupe([]const u8, argv) catch @panic("out of memory");
        ip.err = .{ .message = printable(mem.print(fmt, args)), .status = status, .span = span, .stack = ip.stackNow(), .kind = .command, .argv = kept, .hint = hints.noAnswerHint(kept, status) };
        return error.Raise;
    }

    /// A file could not be read, written or opened.
    pub fn raiseFile(ip: *Interp, span: Span, path: []const u8, comptime fmt: []const u8, args: anytype) Error {
        ip.err = .{ .message = printable(mem.print(fmt, args)), .span = span, .stack = ip.stackNow(), .kind = .file, .path = path };
        // The system's reason is in the message when there was one; then say what to do.
        if (std.mem.indexOf(u8, ip.err.message, sys.errnoText()) != null and sys.last_errno != .SUCCESS) {
            const m = ip.err.message;
            const writing = std.mem.indexOf(u8, m, "writing") != null or std.mem.indexOf(u8, m, "cannot write") != null;
            ip.err.code = .file_access;
            ip.err.hint = hints.fileHint(path, sys.last_errno, writing);
        }
        return error.Raise;
    }

    /// What every function that waits does between its short waits, as `execStmt` does between statements: a
    /// time limit that ran out, Ctrl-C, a trapped signal. Raises, or returns when all is well.
    pub fn attend(ip: *Interp, span: Span) Error!void {
        if (deadline.fired()) {
            deadline.service();
            if (deadline.takeExpired()) |secs| return ip.raise(span, "timed out after {d} seconds", .{secs});
        }
        if (signals.anyPending()) {
            try ip.checkInterrupt();
            try ip.runTraps();
        }
    }

    /// A lock that could not be taken (`file.lock`): a `LockError`, which is a `FileError`.
    pub fn raiseLock(ip: *Interp, span: Span, path: []const u8, comptime fmt: []const u8, args: anytype) Error {
        ip.err = .{ .message = printable(mem.print(fmt, args)), .span = span, .stack = ip.stackNow(), .kind = .lock, .path = path };
        return error.Raise;
    }

    /// `error(value)`: a message, or an object of an error class.
    pub fn raiseValue(ip: *Interp, span: Span, v: Value) Error {
        if (v != .object) {
            // The script's own message: no code and no hint of ours.
            ip.err = .{ .message = value.toDisplayString(v), .span = span, .stack = ip.stackNow() };
            return error.Raise;
        }
        const obj = v.object;
        if (!obj.class.is_error) return ip.raise(span, "error() takes a message or an object of a class that extends Error, got {s}", .{obj.class.name});
        const caught: ?*const ErrInfo = if (obj.origin) |o| @ptrCast(@alignCast(o)) else null;
        ip.err = if (caught) |c| c.* else .{ .message = "", .span = span, .stack = ip.stackNow() };
        const message = value.toDisplayString(obj.fields.get("message") orelse Value.null_);
        ip.err.message = if (message.len > 0 and !std.mem.eql(u8, message, "null")) message else obj.class.name;
        ip.err.object = obj;
        ip.err.stops = true;
        ip.err.status = null;
        if (obj.class.isSubclassOf(ip.command_error_class)) {
            const st = obj.fields.get("status") orelse Value.null_;
            if (st == .int) ip.err.status = st.int;
        }
        if (caught == null) ip.locateError(obj);
        return error.Raise;
    }

    fn stackNow(ip: *Interp) []const source.Frame {
        const stack = mem.gpa.dupe(source.Frame, ip.frames.items) catch &.{};
        if (ip.debug) |d| d.failing(stack);
        return stack;
    }

    /// Print the pending error in the SPEC 5.8 format to standard error.
    pub fn report(ip: *Interp) void {
        const code: ?[]const u8 = if (ip.err.code) |c| hints.codeText(c) else null;
        // The redirections of a command that was not found still apply.
        var saved: [2]sys.fd_t = .{ -1, -1 };
        if (ip.err.errput.len > 0) {
            for (&saved, 1..) |*s, fd| s.* = sys.dup(@intCast(fd)) catch -1;
            for (ip.err.errput) |to| to.apply();
        }
        defer for (saved, 1..) |s, fd| if (s >= 0) {
            sys.dup2(s, @intCast(fd)) catch {};
            sys.close(s);
        };
        if (ip.shortFailure()) |line| {
            sys.write(2, source.renderShort(line, ip.err.hint));
            return;
        }
        sys.write(2, source.renderHint("error", ip.err.message, ip.err.span, code, ip.err.hint));
        if (ip.err.stack.len > 0) sys.write(2, source.renderStack(ip.err.stack));
    }

    /// The one-line form of "command failed with status N: ..." for a command that
    /// was typed at the prompt (or runs in a function typed there). Scripts and
    /// sourced files keep the full report; `DKSH_ERROR_STYLE=full` keeps it at the prompt too.
    fn shortFailure(ip: *Interp) ?[]const u8 {
        const prefix = "command failed with status ";
        if (!ip.interactive or ip.err.kind != .command) return null;
        if (!std.mem.startsWith(u8, ip.err.message, prefix)) return null;
        if (!std.mem.eql(u8, source.get(ip.err.span.file).name, "<stdin>")) return null;
        if (ip.env_map.get("DKSH_ERROR_STYLE")) |v| {
            if (v == .str and std.mem.eql(u8, v.str, "full")) return null;
        }
        const rest = ip.err.message[prefix.len - "status ".len ..];
        if (ip.err.stack.len > 0) return mem.print("{s} (in {s})", .{ rest, ip.err.stack[ip.err.stack.len - 1].label() });
        return rest;
    }

    /// Exit status for an uncaught error: the failed command's, else 1.
    pub fn errorStatus(ip: *const Interp) u8 {
        const st = ip.err.status orelse return 1;
        return if (st > 0 and st < 256) @intCast(st) else 1;
    }

    // ------------------------------------------------------------ running

    /// Parse, resolve and run a program in `env`. Returns the exit status.
    pub fn runSource(ip: *Interp, name: []const u8, text: []const u8, env: *Env) u8 {
        const prog = parser.parseSource(name, text) catch |e| {
            reportParse(e);
            return 2;
        };
        const diags = resolver.resolve(prog.stmts);
        if (diags.len > 0) {
            for (diags) |d| if (!d.warning) resolver.report(d);
            for (diags) |d| if (d.warning) resolver.report(d);
            for (diags) |d| if (!d.warning) return 2;
        }
        if (ip.exec_wanted) {
            // Only the single plain command is eligible: a pipeline, `&&`, `&`, or anything else is not.
            ip.exec_wanted = false;
            if (prog.stmts.len == 1 and prog.stmts[0].kind == .command) {
                const cl = prog.stmts[0].kind.command;
                if (cl.rest.len == 0 and !cl.background and cl.first.cmds.len == 1 and !cl.first.negate) ip.exec_final = cl.span;
            }
        }
        debug.loaded(ip, prog.stmts, prog.file);
        if (ip.interactive and std.mem.eql(u8, name, "<stdin>")) {
            for (prog.stmts) |s| {
                if (s.kind == .command) s.kind.command.at_prompt = true;
            }
        }
        return ip.runProgram(prog.stmts, env);
    }

    /// `dksh --test`: make the file's declarations, then run its `test` blocks.
    /// Other top-level statements are skipped, so testing a script does not
    /// run the script. Returns 0 when no test failed.
    pub fn runTests(ip: *Interp, name: []const u8, text: []const u8, opts: testing.RunOptions) u8 {
        const prog = parser.parseSource(name, text) catch |e| {
            reportParse(e);
            return 2;
        };
        var bad = false;
        for (resolver.resolve(prog.stmts)) |d| {
            resolver.report(d);
            if (!d.warning) bad = true;
        }
        if (bad) return 2;
        debug.loaded(ip, prog.stmts, prog.file);

        const env = ip.globals;
        ip.hoist(prog.stmts, env);
        for (prog.stmts) |*s| {
            switch (s.kind) {
                .var_decl, .unpack, .class_decl, .enum_decl, .import => {},
                else => continue,
            }
            ip.execStmt(s, env) catch |e| switch (e) {
                error.Raise => {
                    ip.report();
                    return ip.errorStatus();
                },
                error.Exit => return ip.exit_code,
                error.Break, error.Continue, error.Return => {},
            };
        }

        var passed: usize = 0;
        var failed: usize = 0;
        var skipped: usize = 0;
        var results: std.ArrayList(testing.Result) = .empty;
        const saved_stress = gc.stress;
        if (opts.gc_stress > 0) gc.stress = opts.gc_stress;
        defer gc.stress = saved_stress;
        // With --json the tests' own output goes to standard error, so that
        // standard output holds the document and nothing else.
        const saved_out: sys.fd_t = if (opts.json) (sys.dup(1) catch -1) else -1;
        if (opts.json) sys.dup2(2, 1) catch {};
        for (prog.stmts) |s| {
            if (s.kind != .test_) continue;
            const t = s.kind.test_;
            if (opts.filter) |f| if (std.mem.indexOf(u8, t.name, f) == null) continue;
            if (analysis.active != null) analysis.statement(s.span);
            var r: testing.Result = .{ .name = t.name };
            var live_before: i64 = 0;
            if (opts.memory) {
                gc.collect();
                live_before = @intCast(gc.liveBytes());
            }
            testing.beginTest();
            const started = testing.now();
            ip.execStmts(t.body, Env.create(env)) catch |e| switch (e) {
                error.Raise => {
                    r.status = .fail;
                    r.err = ip.err.message;
                    ip.report();
                },
                error.Exit => if (testing.skip_reason) |why| {
                    r.status = .skip;
                    r.reason = why;
                } else {
                    r.status = .fail;
                    r.err = mem.print("the test called exit({d})", .{ip.exit_code});
                    sys.write(2, source.render("error", r.err, s.span));
                },
                error.Break, error.Continue, error.Return => {},
            };
            r.seconds = testing.now() - started;
            testing.endTest();
            if (opts.memory) {
                gc.collect();
                r.memory = @as(i64, @intCast(gc.liveBytes())) - live_before;
            }
            switch (r.status) {
                .ok => passed += 1,
                .fail => failed += 1,
                .skip => skipped += 1,
            }
            if (opts.json) {
                results.append(mem.gpa, r) catch @panic("out of memory");
            } else sys.write(1, testing.resultLine(opts, r));
        }
        if (opts.json) {
            if (saved_out >= 0) {
                sys.dup2(saved_out, 1) catch {};
                sys.close(saved_out);
            }
            sys.write(1, testing.jsonReport(results.items, passed, failed, skipped));
        } else sys.write(1, testing.summary(passed, failed, skipped));
        return if (failed == 0) 0 else 1;
    }

    pub fn runProgram(ip: *Interp, stmts: []const Stmt, env: *Env) u8 {
        const status = ip.runToEnd(stmts, env);
        // Ctrl-C during the last statement, with nothing left to notice it.
        if (ip.promptInterrupt()) {
            signals.clearInterrupt();
            ip.interrupting = true;
        }
        return if (ip.interrupting) 130 else status;
    }

    fn runToEnd(ip: *Interp, stmts: []const Stmt, env: *Env) u8 {
        ip.execStmts(stmts, env) catch |e| switch (e) {
            error.Raise => {
                // A command that Ctrl-C ended is not an error to report.
                if (ip.promptInterrupt()) return 130;
                ip.report();
                const status = ip.errorStatus();
                if (ip.debug) |d| d.postMortem(ip);
                return status;
            },
            error.Exit => {
                if (ip.interrupting) return 130;
                // `q` in the debugger leaves the shell at its prompt.
                if (ip.debug) |d| if (d.aborting) {
                    d.aborting = false;
                    return 1;
                };
                ip.exit_requested = true;
                return ip.exit_code;
            },
            error.Break, error.Continue, error.Return => return ip.last_status,
        };
        return ip.last_status;
    }

    // --------------------------------------------------------- statements

    /// Declare in `env`, remembering global names for later parses.
    fn reloads(ip: *Interp, env: *Env, name: []const u8) bool {
        const seen = ip.reloading orelse return false;
        return env == ip.globals and !seen.contains(name);
    }

    fn declare(ip: *Interp, env: *Env, name: []const u8, v: Value, is_const: bool) void {
        if (env == ip.globals) {
            if (ip.reloading) |seen| seen.put(mem.gpa, name, {}) catch @panic("out of memory");
        }
        env.declare(name, v, is_const);
        if (name.len == 3 or name.len == 6) prompts.touch(name);
        if (env == ip.globals) parser.global_names.put(mem.gpa, name, {}) catch @panic("out of memory");
    }

    fn hoist(ip: *Interp, stmts: []const Stmt, env: *Env) void {
        for (stmts) |s| {
            if (s.kind == .fn_decl) {
                const f = mem.gpa.create(value.Func) catch @panic("out of memory");
                f.* = .{ .decl = s.kind.fn_decl, .env = env };
                env.capture();
                ip.declare(env, s.kind.fn_decl.name, .{ .func = f }, true);
            }
        }
    }

    /// Run statements in the given scope (no new scope is created).
    pub fn execStmts(ip: *Interp, stmts: []const Stmt, env: *Env) Error!void {
        ip.hoist(stmts, env);
        var deferred: std.ArrayList([]const Stmt) = .empty;
        var outcome: Error!void = {};
        for (stmts) |*s| {
            if (s.kind == .defer_) {
                if (analysis.active != null) analysis.statement(s.span);
                deferred.append(mem.gpa, s.kind.defer_) catch @panic("out of memory");
                continue;
            }
            ip.execStmt(s, env) catch |e| {
                outcome = e;
                break;
            };
        }
        if (deferred.items.len > 0) {
            // Taken now, so that it does not cut the cleanup short.
            if (ip.promptInterrupt()) outcome = ip.interrupted();
            try ip.runDeferred(deferred.items, env);
        }
        return outcome;
    }

    /// Run `defer` bodies, last first. What was on its way out (an error, a
    /// return value, a status) is kept unless one of them fails.
    noinline fn runDeferred(ip: *Interp, deferred: []const []const Stmt, env: *Env) Error!void {
        const saved = ip.saveFlow();
        var failed: ?Error = null;
        var i = deferred.len;
        while (i > 0) {
            i -= 1;
            ip.execBlock(deferred[i], env) catch |e| {
                failed = e;
            };
        }
        if (failed) |e| return e;
        ip.restoreFlow(saved);
    }

    pub const Flow = struct { err: ErrInfo, ret: Value, exit_code: u8, label: ?[]const u8, last_status: u8, pipe_status: []const u8 };

    /// Cleanup code must not disturb what it runs in the middle of.
    pub fn saveFlow(ip: *const Interp) Flow {
        return .{ .err = ip.err, .ret = ip.ret, .exit_code = ip.exit_code, .label = ip.label, .last_status = ip.last_status, .pipe_status = ip.pipe_status };
    }

    pub fn restoreFlow(ip: *Interp, f: Flow) void {
        ip.err = f.err;
        ip.ret = f.ret;
        ip.exit_code = f.exit_code;
        ip.label = f.label;
        ip.last_status = f.last_status;
        ip.pipe_status = f.pipe_status;
    }

    const Jump = enum { stop, next, pass };

    /// What a loop labelled `label` does with an error leaving its body.
    fn jump(ip: *Interp, e: Error, label: ?[]const u8) Jump {
        if (e != error.Break and e != error.Continue) return .pass;
        if (ip.label) |wanted| {
            const mine = label orelse return .pass;
            if (!std.mem.eql(u8, wanted, mine)) return .pass;
            ip.label = null;
        }
        return if (e == error.Break) .stop else .next;
    }

    pub fn execBlock(ip: *Interp, stmts: []const Stmt, parent: *Env) Error!void {
        // A block that declares nothing cannot be told from its parent.
        return ip.execStmts(stmts, if (declares(stmts)) Env.create(parent) else parent);
    }

    /// Whether running `stmts` can add a name to their scope.
    fn declares(stmts: []const Stmt) bool {
        for (stmts) |*s| switch (s.kind) {
            .var_decl, .unpack, .fn_decl, .class_decl, .enum_decl, .import => return true,
            .assign, .if_, .while_, .for_in, .for_c, .return_, .yield_, .break_, .continue_, .defer_, .try_, .subshell, .test_, .expr, .show, .command, .block => {},
        };
        return false;
    }

    fn condTrue(ip: *Interp, c: ast.Cond, env: *Env) Error!bool {
        switch (c) {
            .expr => |e| {
                ip.cond_status = 0;
                const v = try ip.eval(e, env);
                if (v != .bool_) return ip.notBool(e.span, v);
                return v.bool_;
            },
            .cmd => |cl| {
                const st = try exec.runHandled(ip, cl, env);
                ip.cond_status = st;
                return st == 0;
            },
        }
    }

    /// Record the status of a statement that ran a command.
    pub fn setStatus(ip: *Interp, st: u8) void {
        ip.last_status = st;
        ip.status_gen +%= 1;
    }

    /// Run the branch of an `if` that a command condition chose. In the branch `status()` is the condition's own
    /// status (1 in the `else` after `grep` found nothing), as `$?` is in bash; when no command ran in the branch,
    /// that status is not left behind, so a script that ends in such an `if` keeps the status it had.
    fn runBranch(ip: *Interp, body: []const Stmt, env: *Env, cond_status: u8, command: bool) Error!void {
        if (!command) return ip.execBlock(body, env);
        const before = ip.last_status;
        const gen = ip.status_gen;
        ip.last_status = cond_status;
        try ip.execBlock(body, env);
        if (ip.status_gen == gen) ip.last_status = before;
    }

    /// `${value:spec}`.
    fn formatted(ip: *Interp, e: *const Expr, env: *Env) Error!Value {
        const f = e.kind.formatted.format;
        const span = e.span;
        var v = try ip.eval(e.kind.formatted.value, env);
        // An object with toString() is formatted as its text.
        if (v == .object and v.object.class.findMethod("toString") != null) {
            const text = try ip.textOf(v, span);
            v = .{ .str = text };
        }
        var why = format.misfit(f, format.kindOf(v));
        var out: std.ArrayList(u8) = .empty;
        if (why == null) why = format.write(&out, f, v);
        if (why) |w| return ip.raise(span, "format `:{s}` {s}, got {s}", .{ f.text, w, v.typeName() });
        return .{ .str = out.items };
    }

    fn subshellValue(ip: *Interp, e: *const Expr, env: *Env) Error!Value {
        var out: Value = .null_;
        try ip.runSubshell(e.span, e.kind.subshell, env, &out);
        return out;
    }

    /// `subshell { ... }`: run the block in a forked child, so `cd`, variable
    /// changes and `exit` stay inside it.
    fn runSubshell(ip: *Interp, span: Span, body: []const Stmt, env: *Env, result: ?*Value) Error!void {
        // The value comes back in a file in memory, read after waiting: no
        // size can make the two processes wait for each other.
        const fd: ?sys.fd_t = if (result == null) null else sys.memoryFile() catch
            return ip.raise(span, "subshell: cannot make a file for its value: {s}", .{sys.errnoText()});
        defer if (fd) |f| sys.close(f);
        const first_new_enum = ip.enum_count;
        const pid = sys.fork() catch return ip.raise(span, "cannot fork: {s}", .{sys.errnoText()});
        if (pid == 0) {
            ip.in_child = true;
            ip.interactive = false;
            jobs.resetSignals();
            ip.traps = .empty;
            ip.exit_trap = null;
            const st: u8 = blk: {
                var returned: Value = .null_;
                ip.execBlock(body, env) catch |e| switch (e) {
                    error.Raise => {
                        ip.report();
                        break :blk ip.errorStatus();
                    },
                    error.Exit => break :blk ip.exit_code,
                    error.Return => returned = ip.ret,
                    else => {},
                };
                if (fd) |f| {
                    var encoder: transfer.Encoder = .{ .first_new_enum = first_new_enum };
                    if (encoder.put(returned, 0)) {
                        sys.write(f, "=");
                        sys.write(f, encoder.out.items);
                    } else {
                        sys.write(f, "!");
                        sys.write(f, encoder.problem);
                    }
                }
                break :blk 0;
            };
            sys.exit(ip.runExitTrap() orelse st);
        }
        const r = sys.waitpid(pid, 0) catch return ip.raise(span, "wait failed", .{});
        const st = sys.exitStatus(r.status);
        // A raised failure carries its status; one that is caught leaves none.
        if (st != 0 and ip.errexit) return ip.raiseCommand(span, st, &.{}, "subshell exited with status {d}", .{st});
        ip.setStatus(st);
        const out = result orelse return;
        out.* = .null_;
        sys.rewind(fd.?);
        const data = sys.readAll(mem.gpa, fd.?) catch return ip.raise(span, "subshell: cannot read its value: {s}", .{sys.errnoText()});
        // Nothing written: it left by `exit`.
        if (data.len == 0) return;
        if (data[0] == '!') return ip.raise(span, "{s}", .{data[1..]});
        var decoder: transfer.Decoder = .{ .data = data[1..] };
        out.* = decoder.get() orelse return ip.raise(span, "subshell: its value was cut short", .{});
    }

    /// Ctrl-C taken while the terminal was set up for keys: a script ends as
    /// it would have, after its `defer`, `finally` and EXIT trap; at the
    /// prompt only the command is abandoned.
    pub fn interrupted(ip: *Interp) Error {
        if (ip.interactive) {
            signals.clearInterrupt();
            ip.interrupting = true;
            ip.last_status = 130;
        }
        ip.exit_code = 130;
        return error.Exit;
    }

    /// Ctrl-C while the interactive shell was running something, and no trap
    /// of the user's wants it.
    pub fn promptInterrupt(ip: *Interp) bool {
        return ip.interactive and !ip.in_child and signals.interruptPending() and !term.ctrl_c_is_key and
            !ip.traps.contains(@backingInt(@import("os.zig").linux.SIG.INT));
    }

    /// For loops that run no statement which would notice Ctrl-C.
    pub fn checkInterrupt(ip: *Interp) Error!void {
        if (term.ctrl_c_is_key) return;
        if (term.takeInterrupt() or ip.promptInterrupt()) return ip.interrupted();
    }

    /// Run script functions registered with `trap()` for signals that arrived.
    pub fn runTraps(ip: *Interp) Error!void {
        if (ip.in_trap) return;
        // Not a trap's to drop.
        if (ip.promptInterrupt()) return ip.interrupted();
        ip.in_trap = true;
        defer ip.in_trap = false;
        const bits = signals.takePending();
        var n: u5 = 1;
        while (true) : (n += 1) {
            if (bits & (@as(u32, 1) << n) != 0) {
                if (ip.debug) |d| {
                    if (n == @backingInt(@import("os.zig").linux.SIG.INT) and !ip.traps.contains(n)) d.interrupt(ip);
                }
                if (ip.traps.get(n)) |handler| {
                    const sig: @import("os.zig").linux.SIG = @fromBackingInt(@intCast(n));
                    _ = try ip.callValue(handler, &.{.{ .str = signals.nameOf(sig) }}, ip.trap_spans[n]);
                }
            }
            if (n == 31) break;
        }
    }

    /// Run what is left as the shell ends: the traps of signals not yet seen,
    /// then the `trap("EXIT", fn)` handler, once. The status is returned when a
    /// handler decides it (`exit(n)`, or an error in a signal's handler).
    pub fn runExitTrap(ip: *Interp) ?u8 {
        defer testing.cleanup();
        defer @import("pty.zig").closeAll();
        // Traps run between statements, and after the last command there is no
        // next one. Left pending, the signal would be taken inside the EXIT
        // handler, where its `exit` would cut that handler off.
        var status: ?u8 = null;
        if (signals.anyPending()) ip.runTraps() catch |e| {
            if (e == error.Raise) {
                ip.report();
                status = ip.errorStatus();
            }
            if (e == error.Exit) status = ip.exit_code;
        };
        const handler = ip.exit_trap orelse return status;
        ip.exit_trap = null;
        _ = ip.callValue(handler, &.{.{ .str = "EXIT" }}, ip.exit_trap_span) catch |e| {
            if (e == error.Raise) ip.report();
            if (e == error.Exit) return ip.exit_code;
        };
        return status;
    }

    pub fn execStmt(ip: *Interp, s: *const Stmt, env: *Env) Error!void {
        if (deadline.fired()) {
            deadline.service();
            if (deadline.takeExpired()) |secs| return ip.raise(s.span, "timed out after {d} seconds", .{secs});
        }
        if (signals.anyPending()) {
            try ip.checkInterrupt();
            try ip.runTraps();
        }
        if (ip.debug) |d| try d.before(ip, s, env);
        if (analysis.active != null) analysis.statement(s.span);
        switch (s.kind) {
            .var_decl => |d| {
                const v = try ip.eval(d.init, env);
                if (env.local(d.name) != null and !ip.reloads(env, d.name)) {
                    return ip.raiseHint(.already_declared, mem.print("to change it, drop `var`: `{s} = ...`", .{d.name}), s.span, "`{s}` is already declared in this scope", .{d.name});
                }
                ip.declare(env, d.name, copyStruct(v), d.is_const);
            },
            .assign => |a| try ip.execAssign(s, a, env),
            .if_ => |i| {
                const taken = try ip.condTrue(i.cond, env);
                const st = ip.cond_status;
                const command = i.cond == .cmd;
                if (taken) {
                    try ip.runBranch(i.then, env, st, command);
                } else if (i.else_) |els| {
                    try ip.runBranch(els, env, st, command);
                }
            },
            .while_ => |w| try ip.execWhile(w, env),
            .for_in => |f| try ip.execForIn(f, env),
            .for_c => |f| try ip.execForC(f, env),
            .fn_decl => |d| if (d.name.len == 6) prompts.touch(d.name), // hoisted
            .class_decl => |c| try ip.declareClass(c, env),
            .enum_decl => |d| ip.declareEnum(d, env),
            .return_ => |r| {
                ip.ret = if (r) |e| try ip.eval(e, env) else .null_;
                return error.Return;
            },
            .yield_ => |e| try seq.yield(ip, try ip.eval(e, env), s.span),
            .break_ => |label| {
                ip.label = label;
                return error.Break;
            },
            .continue_ => |label| {
                ip.label = label;
                return error.Continue;
            },
            .defer_ => {}, // collected by execStmts
            .unpack => |u| try ip.execUnpack(s, u, env),
            .try_ => |t| try ip.execTry(t, env),
            .subshell => |b| try ip.runSubshell(s.span, b, env, null),
            .test_ => {}, // only `dksh --test` runs these
            .import => |im| try ip.execImport(s, im.path, im.alias, env),
            .expr => |e| if (e.kind == .switch_) {
                switch (try ip.selectArm(e.kind.switch_, env)) {
                    .expr => |x| _ = try ip.eval(x, env),
                    .block => |b| try ip.execBlock(b, env),
                }
            } else {
                _ = try ip.eval(e, env);
            },
            .show => |sh| try ip.execShow(sh.e, sh.redirs, env),
            .command => |cl| {
                const st = try exec.runCommandList(ip, cl, env, true);
                if (!ip.status_read) ip.setStatus(st);
            },
            .block => |b| try ip.execBlock(b, env),
        }
    }

    /// A chain as a statement: write its result, to a file with `>`.
    fn execShow(ip: *Interp, e: *Expr, redirs: []const ast.Redirect, env: *Env) Error!void {
        // A command that fails inside the chain sets it again.
        ip.setStatus(0);
        var command: ?*Expr = null;
        if (e.kind == .source and e.kind.source.input != null) command = e;
        if (e.kind == .pipe_name) {
            // `x |> f` calls a function for what it does, as `f(x)` would.
            const src = e.kind.pipe_name.source;
            const callable = if (env.lookup(e.kind.pipe_name.name)) |v| switch (v.value) {
                .func, .native, .bound, .class => true,
                else => false,
            } else false;
            if (!callable) {
                command = src;
            } else {
                const cmds = src.kind.source.list.first.cmds;
                const own = cmds[cmds.len - 1].redirs;
                if (own.len == 0) {
                    _ = try ip.eval(e, env);
                    return;
                }
                const saved = try exec.redirect(ip, own, env);
                defer exec.unredirect(saved);
                _ = try ip.eval(e, env);
                return;
            }
        }
        if (command) |c| {
            const input = try ip.eval(c.kind.source.input.?, env);
            return structured.runDirect(ip, c.kind.source.list, env, input, c.span);
        }
        if (redirs.len == 0) {
            return structured.show(ip, try ip.eval(e, env), e.span);
        }
        const saved = try exec.redirect(ip, redirs, env);
        defer exec.unredirect(saved);
        return structured.show(ip, try ip.eval(e, env), e.span);
    }

    /// `for` over a lazy sequence: every way out of the loop stops it.
    fn forSequence(ip: *Interp, name: []const u8, label: ?[]const u8, q: *seq.Seq, span: Span, body: []const Stmt, env: *Env) Error!void {
        try seq.begin(ip, q, span);
        while (true) {
            const item = seq.next(ip, q, span) catch |e| {
                try seq.close(ip, q, span);
                return e;
            };
            const scope = Env.create(env);
            scope.declare(name, item orelse break, false);
            ip.execStmts(body, scope) catch |e| switch (ip.jump(e, label)) {
                .stop => break,
                .next => continue,
                .pass => {
                    try seq.close(ip, q, span);
                    return e;
                },
            };
        }
        try seq.close(ip, q, span);
    }

    /// The object a `catch` gets for the pending error.
    fn errorObject(ip: *Interp) *value.Object {
        if (ip.err.object) |o| return o;
        const obj = mem.gpa.create(value.Object) catch @panic("out of memory");
        obj.* = .{ .class = switch (ip.err.kind) {
            .plain => ip.error_class,
            .command => ip.command_error_class,
            .file => ip.file_error_class,
            .lock => ip.lock_error_class,
        } };
        setField(obj, "message", Value.newStr(ip.err.message));
        ip.locateError(obj);
        switch (ip.err.kind) {
            .plain => {},
            .command => {
                setField(obj, "status", .{ .int = ip.err.status orelse 1 });
                const argv = Value.newArray();
                for (ip.err.argv) |a| argv.items.append(mem.gpa, Value.newStr(a)) catch @panic("out of memory");
                setField(obj, "argv", .{ .array = argv });
            },
            .file, .lock => setField(obj, "path", Value.newStr(ip.err.path)),
        }
        ip.err.object = obj;
        return obj;
    }

    fn setField(obj: *value.Object, name: []const u8, v: Value) void {
        obj.fields.put(mem.gpa, name, v) catch @panic("out of memory");
    }

    /// Fill in where the pending error was raised.
    fn locateError(ip: *Interp, obj: *value.Object) void {
        const loc = source.locate(ip.err.span);
        setField(obj, "file", Value.newStr(source.get(ip.err.span.file).name));
        setField(obj, "line", .{ .int = loc.line });
        setField(obj, "column", .{ .int = loc.col });
        setField(obj, "errorCode", if (ip.err.code) |c| Value.newStr(hints.codeText(c)) else .null_);
        const stack = Value.newArray();
        var i = ip.err.stack.len;
        while (i > 0) {
            i -= 1;
            const f = ip.err.stack[i];
            const entry = Value.newMap();
            const name: Value = if (f.module) .null_ else Value.newStr(if (f.owner.len > 0) mem.print("{s}.{s}", .{ f.owner, f.name }) else if (f.name.len > 0) f.name else "fn");
            entry.put("function", name);
            if (f.call.end != 0) {
                const at = source.locate(f.call);
                entry.put("file", Value.newStr(source.get(f.call.file).name));
                entry.put("line", .{ .int = at.line });
                entry.put("column", .{ .int = at.col });
            }
            stack.items.append(mem.gpa, .{ .map = entry }) catch @panic("out of memory");
        }
        setField(obj, "stack", .{ .array = stack });
    }

    fn execAssign(ip: *Interp, s: *const Stmt, a: anytype, env: *Env) Error!void {
        if (a.op == .set) return ip.store(a.target, try ip.eval(a.value.?, env), env);
        // `f()[g()] += 1` calls each function once.
        switch (a.target.kind) {
            .index => |ix| {
                const obj = try ip.eval(ix.obj, env);
                const idx = try ip.eval(ix.idx, env);
                switch (obj) {
                    .array => |arr| {
                        const old = arr.items.items[try ip.arrayIndex(arr.items.items.len, idx, ix.idx.span)];
                        const new = try ip.assignValue(s, a, old, env);
                        // The right side may have changed the list.
                        arr.items.items[try ip.arrayIndex(arr.items.items.len, idx, ix.idx.span)] = new;
                    },
                    .map => |mp| {
                        const key = try ip.mapKey(idx, ix.idx.span);
                        const new = try ip.assignValue(s, a, mp.get(key) orelse .null_, env);
                        try ip.storeKey(mp, key, new, a.target.span);
                    },
                    else => return ip.raise(a.target.span, "cannot index-assign into {s}", .{obj.typeName()}),
                }
            },
            .member => |m| {
                const obj = try ip.eval(m.obj, env);
                const old = try ip.getMember(obj, m.name, a.target.span);
                try ip.storeMember(obj, m.name, try ip.assignValue(s, a, old, env), a.target.span);
            },
            else => try ip.store(a.target, try ip.assignValue(s, a, try ip.eval(a.target, env), env), env),
        }
    }

    /// What `old op= value`, `old++` or `old--` gives.
    fn assignValue(ip: *Interp, s: *const Stmt, a: anytype, old: Value, env: *Env) Error!Value {
        const rhs: Value = switch (a.op) {
            .inc, .dec => .{ .int = 1 },
            else => try ip.eval(a.value.?, env),
        };
        const op: ast.BinOp = switch (a.op) {
            .add, .inc => .add,
            .sub, .dec => .sub,
            .mul => .mul,
            .div => .div,
            .mod => .mod,
            .bit_and => .bit_and,
            .bit_or => .bit_or,
            .bit_xor => .bit_xor,
            .shl => .shl,
            .shr => .shr,
            .set => unreachable,
        };
        return ip.binaryOp(op, old, rhs, s.span);
    }

    fn storeMember(ip: *Interp, obj: Value, name: []const u8, v: Value, span: Span) Error!void {
        switch (obj) {
            .object => |o| {
                if (o.view) |vw| if (try ffix.viewStore(ip, o, vw, name, v, span)) return;
                const slot = o.fields.getPtr(name) orelse return ip.raise(span, "{s} has no field `{s}`", .{ o.class.name, name });
                if (o.class.is_struct) {
                    for (o.class.fields) |f| {
                        if (std.mem.eql(u8, f.name, name)) {
                            slot.* = copyStruct(try ip.checkField(o.class, f, v, span));
                            return;
                        }
                    }
                }
                slot.* = copyStruct(v);
            },
            .map => |mp| try ip.storeKey(mp, name, v, span),
            else => return ip.raise(span, "cannot assign to a field of {s}", .{obj.typeName()}),
        }
    }

    /// Set `map[key]`. In `env`, values are strings and null removes.
    pub fn storeKey(ip: *Interp, map: *value.Map, key: []const u8, v: Value, span: Span) Error!void {
        if (map == ip.env_map) {
            // A program would be given something else than was set.
            if (key.len == 0 or std.mem.indexOfAny(u8, key, "=\x00") != null) return ip.raise(span, "an environment name cannot be empty or contain `=`", .{});
            if (v == .str and std.mem.indexOfScalar(u8, v.str, 0) != null) return ip.raise(span, "an environment value cannot contain a zero byte", .{});
            if (v == .null_) {
                _ = map.m.orderedRemove(key);
                return;
            }
            if (v != .str) return ip.raiseTip("convert it first: `env.NAME = str(x)`", span, "environment values must be strings, got {s}", .{v.typeName()});
            // `DKSH_COLORS = "+command=33"` changes entries on top of the ones
            // there; a plain value replaces them all.
            if (std.mem.eql(u8, key, "DKSH_COLORS") and v.str.len > 0 and v.str[0] == '+') {
                const before: []const u8 = if (map.get(key)) |old| (if (old == .str) old.str else "") else "";
                const rest = v.str[1..];
                const joined = if (before.len == 0) mem.dupe(rest) else if (rest.len == 0) mem.dupe(before) else mem.print("{s}:{s}", .{ before, rest });
                map.put(mem.dupe(key), .{ .str = joined });
                return;
            }
        }
        map.put(mem.dupe(key), v);
        if (map == ip.env_map and key.len == 3) prompts.touchEnv(key);
    }

    fn store(ip: *Interp, target: *Expr, v: Value, env: *Env) Error!void {
        switch (target.kind) {
            .ident => |name| {
                const slot = env.lookup(name) orelse return ip.raiseHint(.assign_undeclared, "", target.span, "`{s}` is not declared; use `var {s} = ...`", .{ name, name });
                if (slot.is_const) return ip.raiseHint(.assign_constant, "declare it with `var` if it has to change", target.span, "cannot assign to constant `{s}`", .{name});
                slot.value = copyStruct(v);
                if (name.len == 3 or name.len == 6) prompts.touch(name);
            },
            .member => |m| try ip.storeMember(try ip.eval(m.obj, env), m.name, v, target.span),
            .index => |ix| {
                const obj = try ip.eval(ix.obj, env);
                const idx = try ip.eval(ix.idx, env);
                switch (obj) {
                    .array => |arr| {
                        const i = try ip.arrayIndex(arr.items.items.len, idx, ix.idx.span);
                        arr.items.items[i] = copyStruct(v);
                    },
                    .map => |mp| try ip.storeKey(mp, try ip.mapKey(idx, ix.idx.span), copyStruct(v), target.span),
                    else => return ip.raise(target.span, "cannot index-assign into {s}", .{obj.typeName()}),
                }
            },
            else => return ip.raise(target.span, "invalid assignment target", .{}),
        }
    }

    /// Map keys are strings; an int index is its decimal text (match groups: `m[1]`).
    fn mapKey(ip: *Interp, idx: Value, span: Span) Error![]const u8 {
        return switch (idx) {
            .str => |s| s,
            .int => value.toDisplayString(idx),
            else => ip.raise(span, "map keys must be strings, got {s}", .{idx.typeName()}),
        };
    }

    pub fn arrayIndex(ip: *Interp, len: usize, idx: Value, span: Span) Error!usize {
        if (idx != .int) return ip.raise(span, "index must be an int, got {s}", .{idx.typeName()});
        var i = idx.int;
        if (i < 0) i += @intCast(len);
        if (i < 0 or i >= len) return ip.raiseHint(.index_range, "", span, "index {d} out of range (length {d})", .{ idx.int, len });
        return @intCast(i);
    }

    /// A slice bound: 0 to `len` inclusive; negative counts from the end.
    pub fn sliceBound(ip: *Interp, len: usize, v: Value, span: Span) Error!usize {
        if (v != .int) return ip.raise(span, "slice bounds must be ints, got {s}", .{v.typeName()});
        var i = v.int;
        if (i < 0) i +|= @intCast(len);
        if (i < 0 or i > len) return ip.raise(span, "slice bound {d} out of range (length {d})", .{ v.int, len });
        return @intCast(i);
    }

    noinline fn execUnpack(ip: *Interp, s: *const Stmt, u: anytype, env: *Env) Error!void {
        const v = try ip.eval(u.init, env);
        if (v != .array) return ip.raise(s.span, "only an array can be unpacked, got {s}", .{v.typeName()});
        const items = v.array.items.items;
        if (items.len != u.names.len) return ip.raise(s.span, "cannot unpack {d} item(s) into {d} name(s)", .{ items.len, u.names.len });
        for (u.names, items) |name, item| {
            if (std.mem.eql(u8, name, "_")) continue;
            if (env.local(name) != null and !ip.reloads(env, name)) return ip.raiseHint(.already_declared, "", s.span, "`{s}` is already declared in this scope", .{name});
            ip.declare(env, name, item, u.is_const);
        }
    }

    // -------------------------------------------------------------- enums

    fn declareEnum(ip: *Interp, d: *const ast.EnumDecl, env: *Env) void {
        const en = mem.gpa.create(value.Enum) catch @panic("out of memory");
        const members = mem.gpa.alloc(value.EnumValue, d.members.len) catch @panic("out of memory");
        for (d.members, members) |name, *m| m.* = .{ .owner = en, .name = name };
        en.* = .{ .name = d.name, .members = members, .serial = ip.enum_count };
        ip.enum_count += 1;
        ip.declare(env, d.name, .{ .enum_type = en }, true);
    }

    /// Does `pat` match the subject of a switch?
    fn matches(ip: *Interp, pat: ast.Pattern, subject: Value, env: *Env) Error!bool {
        switch (pat.kind) {
            .dot => |name| {
                if (subject != .enum_value) return ip.raise(pat.span, "`.{s}` matches an enum value, but this switch is on {s}", .{ name, subject.typeName() });
                const owner = subject.enum_value.owner;
                const m = owner.find(name) orelse return ip.raise(pat.span, "{s} has no member `{s}`", .{ owner.name, name });
                return subject.enum_value == m;
            },
            .value => |x| return value.equal(subject, try ip.eval(x, env)),
            .range => |r| {
                const lo = try ip.eval(r.lo, env);
                const hi = try ip.eval(r.hi, env);
                if (subject != .int and subject != .float) return ip.raise(pat.span, "a range matches a number, but this switch is on {s}", .{subject.typeName()});
                if ((try ip.binaryOp(.ge, subject, lo, pat.span)).bool_ == false) return false;
                return (try ip.binaryOp(.lt, subject, hi, pat.span)).bool_;
            },
        }
    }

    /// Without `else`, an enum switch must name every member.
    fn checkCovered(ip: *Interp, sw: *const ast.Switch, owner: *const value.Enum, env: *Env) Error!void {
        next: for (owner.members) |*m| {
            for (sw.arms) |arm| for (arm.patterns) |pat| switch (pat.kind) {
                .dot => |name| if (std.mem.eql(u8, name, m.name)) continue :next,
                .value => |x| {
                    const v = try ip.eval(x, env);
                    if (v == .enum_value and v.enum_value == m) continue :next;
                },
                .range => {},
            };
            return ip.raise(sw.span, "this switch on {s} does not handle `.{s}`", .{ owner.name, m.name });
        }
    }

    /// The arm of `sw` for the subject, or null for none.
    fn selectArm(ip: *Interp, sw: *const ast.Switch, env: *Env) Error!ast.ArmBody {
        const subject = try ip.eval(sw.subject, env);
        if (sw.else_ == null and subject == .enum_value) try ip.checkCovered(sw, subject.enum_value.owner, env);
        for (sw.arms) |arm| {
            for (arm.patterns) |pat| {
                if (try ip.matches(pat, subject, env)) return arm.body;
            }
        }
        return sw.else_ orelse ip.raiseTip("add a last arm `else => ...` for every other value", sw.span, "no switch arm matches {s}", .{value.toDisplayString(subject)});
    }

    // ------------------------------------------------------------ classes

    fn declareClass(ip: *Interp, c: *ast.ClassDecl, env: *Env) Error!void {
        var parent: ?*value.Class = null;
        if (c.parent) |pname| {
            const slot = env.lookup(pname) orelse return ip.raise(c.span, "unknown parent class `{s}`", .{pname});
            if (slot.value != .class) return ip.raise(c.span, "`{s}` is not a class", .{pname});
            parent = slot.value.class;
        }
        // A child must not redeclare a parent's field.
        if (parent) |p| {
            for (c.fields) |f| {
                var q: ?*value.Class = p;
                while (q) |cur| : (q = cur.parent) {
                    for (cur.fields) |pf| {
                        if (std.mem.eql(u8, pf.name, f.name)) {
                            return ip.raise(f.span, "field `{s}` is already declared in parent class {s}", .{ f.name, cur.name });
                        }
                    }
                }
            }
        }
        const cls = mem.gpa.create(value.Class) catch @panic("out of memory");
        env.capture();
        cls.* = .{ .name = c.name, .parent = parent, .fields = c.fields, .env = env, .is_error = if (parent) |p| p.is_error else false, .is_struct = c.is_struct };
        {
            const inherited: []const []const u8 = if (parent) |p| p.layout else &.{};
            const names = mem.gpa.alloc([]const u8, inherited.len + c.fields.len) catch @panic("out of memory");
            @memcpy(names[0..inherited.len], inherited);
            for (c.fields, inherited.len..) |f, i| names[i] = f.name;
            cls.layout = names;
        }
        for (c.methods) |m| {
            const f = mem.gpa.create(value.Func) catch @panic("out of memory");
            f.* = .{ .decl = m, .env = env, .owner = cls };
            cls.methods.put(mem.gpa, m.name, f) catch @panic("out of memory");
        }
        ip.declare(env, c.name, .{ .class = cls }, true);
    }

    /// A struct is copied where it is stored: in a variable, a field, a list, a
    /// map, a parameter. A class object, or anything else, is the same value.
    pub fn copyStruct(v: Value) Value {
        if (v != .object or !v.object.class.is_struct) return v;
        const copy = mem.gpa.create(value.Object) catch @panic("out of memory");
        copy.* = .{ .class = v.object.class, .view = v.object.view, .fields = value.Fields.init(v.object.fields.names) };
        for (v.object.fields.values(), copy.fields.vals) |fv, *slot| slot.* = copyStruct(fv);
        return .{ .object = copy };
    }

    /// Does `v` fit the declared type of field `f` of a struct? Gives it as
    /// the field holds it (an int is a float where a float is declared).
    pub fn checkField(ip: *Interp, cls: *value.Class, f: ast.FieldDecl, v: Value, at: Span) Error!Value {
        if (f.ty) |t| {
            const ok = switch (t) {
                .string => v == .str,
                .int => v == .int,
                .float => v == .float or v == .int,
                .bool => v == .bool_,
            };
            if (!ok) return ip.raise(at, "{s}.{s} must be {s}, got {s}", .{ cls.name, f.name, t.word(), v.typeName() });
            if (t == .float and v == .int) return .{ .float = @floatFromInt(v.int) };
            return v;
        }
        if (f.ty_name.len > 0) {
            const ok = switch (v) {
                .object => |o| std.mem.eql(u8, o.class.name, f.ty_name),
                .enum_value => |e| std.mem.eql(u8, e.owner.name, f.ty_name),
                else => false,
            };
            if (!ok) return ip.raise(at, "{s}.{s} must be a {s}, got {s}", .{ cls.name, f.name, f.ty_name, v.typeName() });
        }
        return v;
    }

    /// `Name(1, 2)` or `Name(count: 3)`: the fields in order, or by name; the
    /// ones with a default may be left out.
    pub fn instantiateStruct(ip: *Interp, cls: *value.Class, args: []const Value, named: []const NamedArg, span: Span) Error!Value {
        const fields = cls.fields;
        if (args.len > fields.len) return ip.raise(span, "{s} has {d} field(s), but was given {d} value(s)", .{ cls.name, fields.len, args.len });
        for (named) |n| {
            var known = false;
            for (fields) |f| {
                if (std.mem.eql(u8, f.name, n.name)) known = true;
            }
            if (!known) return ip.raise(span, "{s} has no field `{s}`", .{ cls.name, n.name });
        }
        const obj = mem.gpa.create(value.Object) catch @panic("out of memory");
        obj.* = .{ .class = cls, .fields = value.Fields.init(cls.layout) };
        for (fields, 0..) |f, i| {
            const given = findNamed(named, f.name);
            var v: Value = undefined;
            if (i < args.len) {
                if (given != null) return ip.raise(span, "`{s}` is given twice: by position and by name", .{f.name});
                v = args[i];
            } else if (given) |g| {
                v = g;
            } else if (f.has_init) {
                v = try ip.eval(f.init, cls.env);
            } else return ip.raise(span, "{s} needs a value for `{s}`: {s}({s}: ...)", .{ cls.name, f.name, cls.name, f.name });
            v = try ip.checkField(cls, f, v, span);
            obj.fields.vals[i] = copyStruct(v);
        }
        return .{ .object = obj };
    }

    fn instantiate(ip: *Interp, cls: *value.Class, args: []const Value, span: Span) Error!Value {
        const named = ip.named;
        ip.named = &.{};
        if (cls.is_struct) return ip.instantiateStruct(cls, args, named, span);
        if (named.len > 0) return ip.raise(span, "named arguments are for functions declared with fn, and for struct", .{});
        const obj = mem.gpa.create(value.Object) catch @panic("out of memory");
        obj.* = .{ .class = cls, .fields = value.Fields.init(cls.layout) };
        // Root-most class first so field order follows inheritance.
        var chain: std.ArrayList(*value.Class) = .empty;
        var c: ?*value.Class = cls;
        while (c) |cur| : (c = cur.parent) chain.append(mem.gpa, cur) catch @panic("out of memory");
        var i = chain.items.len;
        var slot: usize = 0;
        while (i > 0) {
            i -= 1;
            const k = chain.items[i];
            for (k.fields) |f| {
                obj.fields.vals[slot] = try ip.eval(f.init, k.env);
                slot += 1;
            }
        }
        const result: Value = .{ .object = obj };
        if (cls.findMethod("init")) |ctor| {
            _ = try ip.callFunc(ctor, obj, args, span);
        } else if (args.len > 0) {
            return ip.raise(span, "{s} has no init method but was given {d} argument(s)", .{ cls.name, args.len });
        }
        return result;
    }

    // ------------------------------------------------------------- modules

    /// The places `import` looks, for the message that it found nothing.
    fn moduleSearchHint(ip: *Interp, path: []const u8, span: Span) []const u8 {
        const data_home: []const u8 = if (ip.env_map.get("XDG_DATA_HOME")) |d| (if (d == .str and d.str.len > 0) d.str else "") else "";
        const home: []const u8 = if (ip.env_map.get("HOME")) |h| (if (h == .str) h.str else "") else "";
        const data_dirs: []const u8 = if (ip.env_map.get("XDG_DATA_DIRS")) |d| (if (d == .str) d.str else "") else "";
        const here = std.fs.path.dirname(source.get(span.file).name) orelse ".";
        const base = if (std.mem.startsWith(u8, path, "./")) path[2..] else path;
        const next_to = if (std.mem.indexOfScalar(u8, path, '/') != null and !std.fs.path.isAbsolute(path)) mem.print("`{s}`, ", .{here}) else "";
        const names = if (std.mem.endsWith(u8, base, ".dksh")) mem.print("`{s}`", .{base}) else mem.print("`{s}.dksh` and `{s}/main.dksh`", .{ base, base });
        var where: std.ArrayList(u8) = .empty;
        const dirs = libdirs.list(data_home, home, data_dirs);
        for (dirs, 0..) |d, i| {
            if (i > 0) where.appendSlice(mem.gpa, if (i + 1 == dirs.len) " and " else ", ") catch @panic("out of memory");
            where.print(mem.gpa, "`{s}`", .{d}) catch @panic("out of memory");
        }
        return mem.print("looked for {s} in {s}{s}", .{ names, next_to, where.items });
    }

    fn iterHint(v: Value) []const u8 {
        return switch (v) {
            .int => "a number is not a range; to count up write `0..n`, as in `for (i in 0..5) { }`",
            .str => "text is not a list; cut it first, such as `text.split(s, \",\")`, or read lines with `file.lines(path)`",
            .null_ => "the value is null: a name that was never set or a missing key; check it, or give a fallback with `orelse`",
            else => "`for` goes over a list, a map, a range such as `0..n`, or a sequence",
        };
    }

    fn execImport(ip: *Interp, s: *const Stmt, path: []const u8, alias: []const u8, env: *Env) Error!void {
        const resolved = ip.findModule(path, s.span) orelse
            return ip.raiseHint(.module_not_found, moduleSearchHint(ip, path, s.span), s.span, "cannot find module \"{s}\"", .{path});
        if (ip.modules.get(resolved)) |m| {
            ip.declare(env, alias, m, true);
            return;
        }
        const text = sys.readFile(mem.gpa, resolved) catch
            return ip.raise(s.span, "cannot read module \"{s}\": {s}", .{ resolved, sys.errnoText() });
        const prog = parser.parseSource(resolved, text) catch |e| {
            reportParse(e);
            return ip.raise(s.span, "module \"{s}\" has syntax errors", .{path});
        };
        const diags = resolver.resolve(prog.stmts);
        var bad = false;
        for (diags) |d| if (!d.warning) {
            resolver.report(d);
            bad = true;
        };
        if (bad) return ip.raise(s.span, "module \"{s}\" has errors", .{path});
        debug.loaded(ip, prog.stmts, prog.file);
        const menv = Env.create(ip.base);
        // Mark as loading to stop import cycles from recursing forever.
        const ns = mem.gpa.create(value.Group) catch @panic("out of memory");
        ns.* = .{ .name = alias, .module = true };
        ip.modules.put(mem.gpa, resolved, .{ .group = ns }) catch @panic("out of memory");
        {
            ip.frames.append(mem.gpa, .{ .name = resolved, .call = s.span, .module = true }) catch @panic("out of memory");
            defer _ = ip.frames.pop();
            try ip.execStmts(prog.stmts, menv);
        }
        // Only `pub` declarations can be seen from outside.
        for (prog.stmts) |st| switch (st.kind) {
            .var_decl => |d| export_(ns, menv, d.name, st.is_pub),
            .unpack => |u| for (u.names) |n| export_(ns, menv, n, st.is_pub),
            .fn_decl => |d| export_(ns, menv, d.name, st.is_pub),
            .class_decl => |d| export_(ns, menv, d.name, st.is_pub),
            .enum_decl => |d| export_(ns, menv, d.name, st.is_pub),
            else => {},
        };
        ip.declare(env, alias, .{ .group = ns }, true);
    }

    fn export_(ns: *value.Group, menv: *Env, name: []const u8, is_pub: bool) void {
        const slot = menv.local(name) orelse return;
        if (is_pub) {
            ns.members.put(mem.gpa, name, slot.value) catch @panic("out of memory");
        } else ns.private.put(mem.gpa, name, {}) catch @panic("out of memory");
    }

    /// `path` itself, then `path.dksh`, then `path/main.dksh`.
    fn moduleAt(path: []const u8) ?[]const u8 {
        if (sys.kindOf(mem.gpa, path) == .file) return path;
        const with_suffix = mem.print("{s}.dksh", .{path});
        if (sys.kindOf(mem.gpa, with_suffix) == .file) return with_suffix;
        const entry = mem.print("{s}/main.dksh", .{path});
        if (sys.kindOf(mem.gpa, entry) == .file) return entry;
        return null;
    }

    fn findModule(ip: *Interp, path: []const u8, span: Span) ?[]const u8 {
        if (path.len == 0) return null;
        if (std.fs.path.isAbsolute(path)) return moduleAt(path);
        if (std.mem.indexOfScalar(u8, path, '/') != null) {
            // Drop leading "./" so file names in errors stay readable.
            var rest = path;
            while (std.mem.startsWith(u8, rest, "./")) rest = std.mem.trimStart(u8, rest[2..], "/");
            // The importing file's own directory, even after a `cd`.
            const from = source.get(span.file);
            const dir = std.fs.path.dirname(from.name) orelse ".";
            const near = if (std.mem.eql(u8, dir, ".")) rest else std.fs.path.join(mem.gpa, &.{ dir, rest }) catch return null;
            if (moduleAt(near)) |found| return found;
        }
        // Then the library directories: the user's, then the system's.
        const data_home: []const u8 = if (ip.env_map.get("XDG_DATA_HOME")) |d| (if (d == .str and d.str.len > 0) d.str else "") else "";
        const home: []const u8 = if (ip.env_map.get("HOME")) |d| (if (d == .str) d.str else "") else "";
        const data_dirs: []const u8 = if (ip.env_map.get("XDG_DATA_DIRS")) |d| (if (d == .str) d.str else "") else "";
        for (libdirs.list(data_home, home, data_dirs)) |dir| {
            const cand = std.fs.path.join(mem.gpa, &.{ dir, path }) catch continue;
            if (moduleAt(cand)) |found| return found;
        }
        return null;
    }

    // ------------------------------------------------------------ expressions

    pub fn lookupName(ip: *Interp, name: []const u8, env: *Env, span: Span) Error!Value {
        if (env.lookup(name)) |v| return v.value;
        if (builtins.find(name)) |n| return .{ .native = n };
        if (builtins.findGroup(name)) |g| return .{ .group = g };
        return ip.raiseUndefined(name, env, span);
    }

    /// The text of a value for `print`, `str` and `"${...}"`: an object whose
    /// class has `toString()` gives what that returns.
    pub fn textOf(ip: *Interp, v: Value, span: Span) Error![]const u8 {
        if (v == .object) {
            const o = v.object;
            if (o.class.findMethod("toString")) |m| {
                const r = try ip.callFunc(m, o, &.{}, span);
                if (r != .str) return ip.raise(span, "toString must return a string, got {s}", .{r.typeName()});
                return r.str;
            }
        }
        return value.toDisplayString(v);
    }

    /// A string with `${...}` in it. Kept out of `eval` so that its frame, which
    /// every nested evaluation pays for, stays small.
    noinline fn interpolate(ip: *Interp, parts: []const ast.StrPart, env: *Env) Error!Value {
        var buf: std.ArrayList(u8) = .empty;
        for (parts) |p| switch (p) {
            .lit => |s| buf.appendSlice(mem.gpa, s) catch @panic("out of memory"),
            .expr => |x| {
                const v = try ip.eval(x, env);
                if (v == .object) buf.appendSlice(mem.gpa, try ip.textOf(v, x.span)) catch @panic("out of memory") else value.display(&buf, v, false);
            },
        };
        return .{ .str = buf.items };
    }

    pub fn eval(ip: *Interp, e: *const Expr, env: *Env) Error!Value {
        switch (e.kind) {
            .null_ => return .null_,
            .subshell => return ip.subshellValue(e, env),
            .formatted => return ip.formatted(e, env),
            .bool_ => |b| return .{ .bool_ = b },
            .int => |i| return .{ .int = i },
            .float => |f| return .{ .float = f },
            .str => |parts| {
                if (parts.len == 0) return .{ .str = "" };
                if (parts.len == 1 and parts[0] == .lit) return .{ .str = parts[0].lit };
                return ip.interpolate(parts, env);
            },
            .ident => |name| return ip.lookupName(name, env, e.span),
            .array => |items| {
                const arr = Value.newArray();
                for (items) |it| arr.items.append(mem.gpa, copyStruct(try ip.eval(it, env))) catch @panic("out of memory");
                return .{ .array = arr };
            },
            .map => |entries| return ip.evalMap(entries, env),
            .unary => |u| return ip.evalUnary(e, u, env),
            .binary => |b| return ip.evalBinary(e, b, env),
            .ternary => |t| {
                const c = try ip.eval(t.c, env);
                if (c != .bool_) return ip.notBool(t.c.span, c);
                return ip.eval(if (c.bool_) t.a else t.b, env);
            },
            .named => return ip.raise(e.span, "`name: value` belongs in the arguments of a call to a function declared with fn", .{}),
            .call => |c| return ip.evalCall(e, c.callee, c.args, env),
            .index => |ix| return ip.evalIndex(e, ix, env),
            .slice => |sl| return ip.evalSlice(e, sl, env),
            .member => |m| return ip.evalMember(e, m.obj, m.name, env),
            .fn_ => |d| {
                const f = mem.gpa.create(value.Func) catch @panic("out of memory");
                f.* = .{ .decl = d, .env = env };
                env.capture();
                return .{ .func = f };
            },
            .cmd_sub => |c| {
                const out = try exec.capture(ip, c.list, env);
                if (!c.lines) return .{ .str = out };
                return linesOf(out);
            },
            .capture => |cl| return exec.captureAll(ip, cl, env),
            .shell_var => |v| return ip.shellVar(v.name, v.fields, e.span, env),
            .source => |src| {
                const input: ?Value = if (src.input) |in| try ip.eval(in, env) else null;
                return structured.source_(src.list, env, input, e.span);
            },
            .pipe_name => |pn| {
                if (env.lookup(pn.name)) |v| {
                    switch (v.value) {
                        .func, .native, .bound, .class => {
                            const input = try ip.eval(pn.source.kind.source.input.?, env);
                            const args = mem.gpa.alloc(Value, 1) catch @panic("out of memory");
                            args[0] = input;
                            return ip.callValue(v.value, args, e.span);
                        },
                        else => {},
                    }
                }
                return ip.eval(pn.source, env);
            },
            .stage => |st| {
                const input = try ip.eval(st.input, env);
                const args = mem.gpa.alloc(Value, st.args.len + 1) catch @panic("out of memory");
                args[0] = input;
                for (st.args, args[1..]) |a, *out| out.* = try ip.eval(a, env);
                // A function of the script's own with this name wins.
                if (env.lookup(st.name)) |v| {
                    if (v.value == .func) return ip.callValue(v.value, args, e.span);
                }
                return stages.run(ip, st.name, input, args[1..], e.span);
            },
            .collected => |inner| {
                const v = try ip.eval(inner, env);
                return if (v == .seq) seq.collect(ip, v.seq, e.span) else v;
            },
            .last_status => return .{ .int = ip.last_status },
            .status => |cl| {
                ip.status_depth += 1;
                defer ip.status_depth -= 1;
                return .{ .int = try exec.runHandled(ip, cl, env) };
            },
            .switch_ => |sw| switch (try ip.selectArm(sw, env)) {
                .expr => |x| return ip.eval(x, env),
                .block => |b| {
                    // It may `return`, `break` or fail, but has no value.
                    try ip.execBlock(b, env);
                    return ip.raise(sw.span, "this switch arm gives no value", .{});
                },
            },
        }
    }

    noinline fn execWhile(ip: *Interp, w: anytype, env: *Env) Error!void {
        while (try ip.condTrue(w.cond, env)) {
            // A loop with an empty body has no statement to notice it.
            if (w.body.len == 0) try ip.checkInterrupt();
            ip.execBlock(w.body, env) catch |e| switch (ip.jump(e, w.label)) {
                .stop => break,
                .next => continue,
                .pass => return e,
            };
        }
    }

    noinline fn execForIn(ip: *Interp, f: anytype, env: *Env) Error!void {
        const it = try ip.eval(f.iter, env);
        if (f.to) |to_expr| {
            const end = try ip.eval(to_expr, env);
            if (it != .int) return ip.raise(f.iter.span, "a range needs ints, got {s}", .{it.typeName()});
            if (end != .int) return ip.raise(to_expr.span, "a range needs ints, got {s}", .{end.typeName()});
            var n = it.int;
            var scope = Env.create(env);
            while (n < end.int) : (n += 1) {
                if (f.body.len == 0) try ip.checkInterrupt();
                scope = scope.nextPass(env);
                scope.declare(f.name, .{ .int = n }, false);
                ip.execStmts(f.body, scope) catch |e| switch (ip.jump(e, f.label)) {
                    .stop => break,
                    .next => continue,
                    .pass => return e,
                };
            }
            return;
        }
        switch (it) {
            .seq => |q| try ip.forSequence(f.name, f.label, q, f.iter.span, f.body, env),
            .enum_type => |en| for (en.members) |*m| {
                const scope = Env.create(env);
                scope.declare(f.name, .{ .enum_value = m }, false);
                ip.execStmts(f.body, scope) catch |e| switch (ip.jump(e, f.label)) {
                    .stop => break,
                    .next => continue,
                    .pass => return e,
                };
            },
            .array => |arr| {
                var i: usize = 0;
                var scope = Env.create(env);
                while (i < arr.items.items.len) : (i += 1) {
                    scope = scope.nextPass(env);
                    scope.declare(f.name, arr.items.items[i], false);
                    ip.execStmts(f.body, scope) catch |e| switch (ip.jump(e, f.label)) {
                        .stop => break,
                        .next => continue,
                        .pass => return e,
                    };
                }
            },
            .map => |m| {
                const keys = mem.gpa.dupe([]const u8, m.m.keys()) catch @panic("out of memory");
                for (keys) |k| {
                    const scope = Env.create(env);
                    scope.declare(f.name, .{ .str = k }, false);
                    ip.execStmts(f.body, scope) catch |e| switch (ip.jump(e, f.label)) {
                        .stop => break,
                        .next => continue,
                        .pass => return e,
                    };
                }
            },
            else => return ip.raiseHint(.not_iterable, iterHint(it), f.iter.span, "cannot iterate over {s}", .{it.typeName()}),
        }
    }

    noinline fn execForC(ip: *Interp, f: anytype, env: *Env) Error!void {
        const scope = Env.create(env);
        if (f.init) |init_stmt| try ip.execStmt(init_stmt, scope);
        while (true) {
            if (f.body.len == 0) try ip.checkInterrupt();
            if (f.cond) |c| {
                const v = try ip.eval(c, scope);
                if (v != .bool_) return ip.notBool(c.span, v);
                if (!v.bool_) break;
            }
            var brk = false;
            ip.execBlock(f.body, scope) catch |e| switch (ip.jump(e, f.label)) {
                .stop => brk = true,
                .next => {},
                .pass => return e,
            };
            if (brk) break;
            if (f.step) |st| try ip.execStmt(st, scope);
        }
    }

    /// Run the first `catch` that takes the pending error; with none, it
    /// stays raised.
    fn handle(ip: *Interp, catches: []const ast.Catch, env: *Env) Error!void {
        const obj = ip.errorObject();
        const raised = ip.err;
        for (catches) |c| {
            if (c.type) |type_expr| {
                const class = try ip.eval(type_expr, env);
                if (class != .class or !class.class.is_error) return ip.raise(type_expr.span, "`catch` takes a class that extends Error", .{});
                ip.err = raised;
                if (!obj.class.isSubclassOf(class.class)) continue;
            }
            const scope = Env.create(env);
            scope.declare(c.name, .{ .object = obj }, false);
            const origin = mem.gpa.create(ErrInfo) catch @panic("out of memory");
            origin.* = raised;
            const outer = obj.origin;
            obj.origin = origin;
            defer obj.origin = outer;
            return ip.execStmts(c.body, scope);
        }
        ip.err = raised;
        return error.Raise;
    }

    noinline fn execTry(ip: *Interp, t: anytype, env: *Env) Error!void {
        // Whatever escapes the body or the handler is re-raised once
        // `finally` has run; an error inside `finally` replaces it.
        var pending: ?Error = null;
        ip.execBlock(t.body, env) catch |e| {
            if (e == error.Raise and t.catches.len > 0) {
                ip.handle(t.catches, env) catch |e2| {
                    pending = e2;
                };
            } else pending = e;
        };
        if (t.finally_) |f| {
            if (ip.promptInterrupt()) pending = ip.interrupted();
            const saved = ip.saveFlow();
            try ip.execBlock(f, env);
            ip.restoreFlow(saved);
        }
        if (pending) |e| return e;
    }

    noinline fn evalMap(ip: *Interp, entries: []const ast.MapEntry, env: *Env) Error!Value {
        const m = Value.newMap();
        for (entries) |en| {
            const k = try ip.eval(en.key, env);
            if (k != .str) return ip.raise(en.key.span, "map keys must be strings, got {s}", .{k.typeName()});
            m.put(k.str, try ip.eval(en.value, env));
        }
        return .{ .map = m };
    }

    noinline fn evalUnary(ip: *Interp, e: *const Expr, u: anytype, env: *Env) Error!Value {
        const v = try ip.eval(u.e, env);
        switch (u.op) {
            .bit_not => {
                if (v != .int) return ip.raise(e.span, "`~` needs an int, got {s}", .{v.typeName()});
                return .{ .int = ~v.int };
            },
            .not => {
                if (v != .bool_) return ip.raise(e.span, "`!` needs a bool, got {s}", .{v.typeName()});
                return .{ .bool_ = !v.bool_ };
            },
            .neg => return switch (v) {
                .int => |i| .{ .int = std.math.negate(i) catch return ip.raise(e.span, "integer overflow", .{}) },
                .float => |f| .{ .float = -f },
                else => ip.raise(e.span, "cannot negate {s}", .{v.typeName()}),
            },
        }
    }

    noinline fn evalBinary(ip: *Interp, e: *const Expr, b: anytype, env: *Env) Error!Value {
        if (b.op == .and_ or b.op == .or_) {
            const l = try ip.eval(b.l, env);
            if (l != .bool_) return ip.raise(b.l.span, "`{s}` needs bools, got {s}", .{ if (b.op == .and_) "&&" else "||", l.typeName() });
            if (b.op == .and_ and !l.bool_) return .{ .bool_ = false };
            if (b.op == .or_ and l.bool_) return .{ .bool_ = true };
            const r = try ip.eval(b.r, env);
            if (r != .bool_) return ip.raise(b.r.span, "`{s}` needs bools, got {s}", .{ if (b.op == .and_) "&&" else "||", r.typeName() });
            return r;
        }
        const l = try ip.eval(b.l, env);
        // The fallback is only evaluated when it is needed.
        if (b.op == .orelse_) return if (l == .null_) ip.eval(b.r, env) else l;
        const r = try ip.eval(b.r, env);
        return ip.binaryOp(b.op, l, r, e.span) catch |err| {
            ip.missingKey(b.l, l, env);
            ip.missingKey(b.r, r, env);
            return err;
        };
    }

    noinline fn evalIndex(ip: *Interp, e: *const Expr, ix: anytype, env: *Env) Error!Value {
        const obj = try ip.eval(ix.obj, env);
        const idx = try ip.eval(ix.idx, env);
        switch (obj) {
            .array => |arr| return arr.items.items[try ip.arrayIndex(arr.items.items.len, idx, ix.idx.span)],
            .str => |s| {
                const i = chars.offset(s, try ip.arrayIndex(chars.count(s), idx, ix.idx.span));
                return .{ .str = s[i..][0..chars.charLen(s, i)] };
            },
            .map => |m| return m.get(try ip.mapKey(idx, ix.idx.span)) orelse .null_,
            else => return ip.raiseTip(if (obj == .null_) "the value is null: a name that was never set or a missing key; check it, or give a fallback with `orelse`" else "only a list, text or a map can be indexed with `[ ]`", e.span, "cannot index {s}", .{obj.typeName()}),
        }
    }

    noinline fn evalSlice(ip: *Interp, e: *const Expr, sl: anytype, env: *Env) Error!Value {
        const obj = try ip.eval(sl.obj, env);
        const len = switch (obj) {
            .array => |arr| arr.items.items.len,
            .str => |s| chars.count(s),
            else => return ip.raiseTip(if (obj == .null_) "the value is null: a name that was never set or a missing key; check it, or give a fallback with `orelse`" else "only a list or text can be sliced, as in `x[1..3]`", e.span, "cannot slice {s}", .{obj.typeName()}),
        };
        const lo = if (sl.lo) |x| try ip.sliceBound(len, try ip.eval(x, env), x.span) else 0;
        const hi = if (sl.hi) |x| try ip.sliceBound(len, try ip.eval(x, env), x.span) else len;
        if (lo > hi) return ip.raise(e.span, "slice start {d} is after its end {d}", .{ lo, hi });
        if (obj == .str) return .{ .str = obj.str[chars.offset(obj.str, lo)..chars.offset(obj.str, hi)] };
        // The list may have shrunk while the bounds were evaluated.
        const items = obj.array.items.items;
        if (hi > items.len) return ip.raise(e.span, "slice end {d} out of range (length {d})", .{ hi, items.len });
        const out = Value.newArray();
        out.items.appendSlice(mem.gpa, items[lo..hi]) catch @panic("out of memory");
        return .{ .array = out };
    }

    pub fn linesOf(out: []const u8) Value {
        const arr = Value.newArray();
        if (out.len == 0) return .{ .array = arr };
        var it = std.mem.splitScalar(u8, out, '\n');
        while (it.next()) |line| arr.items.append(mem.gpa, .{ .str = line }) catch @panic("out of memory");
        return .{ .array = arr };
    }

    fn evalMember(ip: *Interp, e: *const Expr, obj_expr: *Expr, name: []const u8, env: *Env) Error!Value {
        // super.method: the parent's method bound to the current instance.
        if (obj_expr.kind == .ident and std.mem.eql(u8, obj_expr.kind.ident, "super")) {
            const owner_v = env.lookup("__owner") orelse return ip.raise(e.span, "`super` is only valid inside a method", .{});
            const self_v = env.lookup("self").?;
            const parent = owner_v.value.class.parent orelse return ip.raise(e.span, "class {s} has no parent", .{owner_v.value.class.name});
            const m = parent.findMethod(name) orelse return ip.raise(e.span, "parent class has no method `{s}`", .{name});
            const bound = mem.gpa.create(value.Func) catch @panic("out of memory");
            bound.* = m.*;
            bound.self_obj = self_v.value.object;
            return .{ .func = bound };
        }
        return ip.memberOf(e, obj_expr, try ip.eval(obj_expr, env), name);
    }

    /// `obj.name`, where `obj_expr` has already given `obj`.
    fn memberOf(ip: *Interp, e: *const Expr, obj_expr: *const Expr, obj: Value, name: []const u8) Error!Value {
        // A variable called `path` hides the group; say so rather than
        // "string has no members".
        switch (obj) {
            .group, .map, .object, .enum_type, .regex, .datetime => {},
            else => if (obj_expr.kind == .ident and builtins.isGroup(obj_expr.kind.ident)) {
                return ip.raise(e.span, "a variable named `{s}` hides the built-in group of that name", .{obj_expr.kind.ident});
            },
        }
        return ip.getMember(obj, name, e.span) catch |err| {
            if (err == error.Raise and ip.err.code == .no_members and obj_expr.kind == .ident) {
                const object = obj_expr.kind.ident;
                // `.size` after `|>` reads the item, which has no name to quote.
                ip.err.hint = if (std.mem.eql(u8, object, structured.item_name))
                    hints.itemMethod(name)
                else
                    hints.method(object, name);
            }
            return err;
        };
    }

    /// An operator failed over a null that came from a key a map lacks.
    fn missingKey(ip: *Interp, e: *const Expr, v: Value, env: *Env) void {
        if (v != .null_ or e.kind != .member or e.kind.member.obj.kind != .ident) return;
        const object = e.kind.member.obj.kind.ident;
        // The item of a stage has its own explanation (stages.zig).
        if (std.mem.eql(u8, object, structured.item_name)) return;
        const slot = env.lookup(object) orelse return;
        if (slot.value != .map or slot.value.map.get(e.kind.member.name) != null) return;
        const name = e.kind.member.name;
        var near: hints.Nearest = .{ .name = name };
        for (slot.value.map.m.keys()) |k| near.add(k);
        ip.err.code = .missing_field;
        ip.err.hint = if (near.get()) |n| mem.print("`{s}` has no field `{s}`; there is `{s}`", .{ object, name, n }) else mem.print("`{s}` has no field `{s}`", .{ object, name });
    }

    /// `Name.unpack(layout, bytes)` and `value.pack(layout)` of a struct: the
    /// fields in the order declared, read or written as `bytes.unpack` and
    /// `bytes.pack` do.
    fn structNative(ip: *Interp, cls: *value.Class, obj: ?*value.Object, unpack: bool) Value {
        _ = ip;
        const n = mem.gpa.create(value.Native) catch @panic("out of memory");
        n.* = .{ .name = if (unpack) "struct.unpack" else "struct.pack", .min_args = if (unpack) 3 else 2, .max_args = if (unpack) 3 else 2, .call = if (unpack) structUnpack else structPack };
        const b = mem.gpa.create(value.Bound) catch @panic("out of memory");
        b.* = .{ .recv = if (obj) |o| .{ .object = o } else .{ .class = cls }, .native = n };
        return .{ .bound = b };
    }

    /// `Struct.at(pointer, layout)`: see ffix.structAt.
    fn structAtNative(ip: *Interp, cls: *value.Class) Value {
        _ = ip;
        const n = mem.gpa.create(value.Native) catch @panic("out of memory");
        n.* = .{ .name = "struct.at", .min_args = 3, .max_args = 3, .call = ffix.structAt };
        const b = mem.gpa.create(value.Bound) catch @panic("out of memory");
        b.* = .{ .recv = .{ .class = cls }, .native = n };
        return .{ .bound = b };
    }

    fn structUnpack(ip: *Interp, args: []const Value, span: Span) Error!Value {
        const cls = args[0].class;
        const group = builtins.findGroup("bytes").?;
        const list = try ip.callValue(group.members.get("unpack").?, &.{ args[1], args[2] }, span);
        if (list != .array or list.array.items.items.len != cls.fields.len) {
            return ip.raise(span, "{s}.unpack: the layout gives {d} value(s), the struct has {d} field(s)", .{ cls.name, if (list == .array) list.array.items.items.len else 0, cls.fields.len });
        }
        return ip.instantiateStruct(cls, list.array.items.items, &.{}, span);
    }

    fn structPack(ip: *Interp, args: []const Value, span: Span) Error!Value {
        const o = args[0].object;
        const group = builtins.findGroup("bytes").?;
        const values = Value.newArray();
        for (o.fields.values()) |fv| values.items.append(mem.gpa, fv) catch @panic("out of memory");
        return ip.callValue(group.members.get("pack").?, &.{ args[1], .{ .array = values } }, span);
    }

    pub fn getMember(ip: *Interp, obj: Value, name: []const u8, span: Span) Error!Value {
        switch (obj) {
            .enum_type => |en| {
                const m = en.find(name) orelse return ip.raise(span, "{s} has no member `{s}`", .{ en.name, name });
                return .{ .enum_value = m };
            },
            .enum_value => |m| {
                if (std.mem.eql(u8, name, "name")) return .{ .str = m.name };
                return ip.raise(span, "an enum value has only `name`, not `{s}`", .{name});
            },
            .map => |m| return m.get(name) orelse .null_,
            .group => |g| {
                if (g.members.get(name)) |v| return v;
                if (g.private.contains(name)) return ip.raise(span, "`{s}` is not `pub` in module {s}", .{ name, g.name });
                if (!g.module) {
                    const dotted = mem.print("{s}.{s}", .{ g.name, name });
                    if (builtins.renamed(dotted)) |now| return ip.raiseHint(.renamed_function, mem.print("write `{s}`", .{now}), span, "`{s}` is now `{s}`", .{ dotted, now });
                }
                return ip.raise(span, "{s} {s} has no `{s}`", .{ if (g.module) "module" else "group", g.name, name });
            },
            .datetime => |d| return ip.dateField(d.*, name, span),
            .class => |c| {
                if (c.is_struct and std.mem.eql(u8, name, "unpack")) return ip.structNative(c, null, true);
                if (c.is_struct and std.mem.eql(u8, name, "at")) return ip.structAtNative(c);
                return ip.raiseHint(.no_members, "", span, "a class has no members to read; make one first, as in `{s}(...)`", .{c.name});
            },
            .object => |o| {
                if (o.view) |vw| if (try ffix.viewMember(ip, o, vw, name, span)) |found| return found;
                if (o.class.is_struct and !o.fields.contains(name) and std.mem.eql(u8, name, "pack")) return ip.structNative(o.class, o, false);
                if (o.fields.get(name)) |v| return v;
                if (o.class.findMethod(name)) |m| {
                    const bound = mem.gpa.create(value.Func) catch @panic("out of memory");
                    bound.* = m.*;
                    bound.self_obj = o;
                    return .{ .func = bound };
                }
                var near: hints.Nearest = .{ .name = name };
                for (o.fields.keys()) |k| near.add(k);
                const hint = if (near.get()) |n| mem.print("there is a field with a similar name: `{s}`", .{n}) else "";
                return ip.raiseHint(.missing_field, hint, span, "{s} has no field or method `{s}`", .{ o.class.name, name });
            },
            .regex => {
                if (builtins.findRegexMethod(name)) |n| {
                    const b = mem.gpa.create(value.Bound) catch @panic("out of memory");
                    b.* = .{ .recv = obj, .native = n };
                    return .{ .bound = b };
                }
                return ip.raise(span, "regex has no method `{s}`", .{name});
            },
            else => return ip.raiseHint(.no_members, "", span, "{s} has no members", .{obj.typeName()}),
        }
    }

    fn dateField(ip: *Interp, d: datetime.DateTime, name: []const u8, span: Span) Error!Value {
        const field = std.meta.stringToEnum(DateField, name) orelse return ip.raise(span, "a datetime has no `{s}`", .{name});
        // A part the value does not have is null.
        return switch (field) {
            .year => if (d.hasDate()) .{ .int = d.year } else .null_,
            .month => if (d.hasDate()) .{ .int = d.month } else .null_,
            .day => if (d.hasDate()) .{ .int = d.day } else .null_,
            .weekday => if (d.hasDate()) .{ .str = d.weekday() } else .null_,
            .hour => if (d.hasTime()) .{ .int = d.hour } else .null_,
            .minute => if (d.hasTime()) .{ .int = d.minute } else .null_,
            .second => if (d.hasTime()) .{ .int = d.second } else .null_,
            .nanosecond => if (d.hasTime()) .{ .int = d.nanosecond } else .null_,
            .offset => if (d.kind == .zoned) .{ .int = d.offset } else .null_,
            .unix => if (d.unix(lib.tzOf(ip))) |u| .{ .int = u } else .null_,
        };
    }

    /// `+` and `-` with a datetime.
    fn dateArithmetic(ip: *Interp, op: ast.BinOp, l: Value, r: Value, span: Span) Error!Value {
        if (op == .sub and l == .datetime and r == .datetime) {
            return .{ .float = datetime.difference(l.datetime.*, r.datetime.*, lib.tzOf(ip)) orelse
                return ip.raise(span, "cannot compare a time of day with a date", .{}) };
        }
        const date, const other = if (l == .datetime) .{ l.datetime, r } else .{ r.datetime, l };
        var seconds: f64 = switch (other) {
            .int => |i| @floatFromInt(i),
            .float => |f| f,
            else => return ip.raise(span, "a datetime moves by a number of seconds, got {s}", .{other.typeName()}),
        };
        if (op == .sub) {
            if (l != .datetime) return ip.raise(span, "cannot subtract a datetime from a number", .{});
            seconds = -seconds;
        }
        const moved = datetime.move(date.*, seconds) catch |e| return ip.raise(span, "{s}", .{switch (e) {
            error.NoDate => "a time of day has no date to move",
            error.NotWholeDays => "a date moves by whole days (multiples of 86400 seconds)",
            error.OutOfRange => "the time is outside the years 0 to 9999",
        }});
        return .{ .datetime = datetime.create(moved) };
    }

    /// `$name` as a command word reads it: a variable, else the environment.
    fn shellVar(ip: *Interp, name: []const u8, fields: []const []const u8, span: Span, env: *Env) Error!Value {
        var v: Value = if (env.lookup(name)) |slot| slot.value else ip.env_map.get(name) orelse
            return ip.raiseTip(mem.print("give it a fallback with `${{env.{s} orelse \"default\"}}`, or set it first with `env.{s} = \"value\"`", .{ name, name }), span, "`${s}` is not set", .{name});
        for (fields) |f| v = try ip.getMember(v, f, span);
        return v;
    }

    fn evalCall(ip: *Interp, e: *const Expr, callee_e: *Expr, arg_es: []const *Expr, env: *Env) Error!Value {
        var callee: Value = undefined;
        // `obj.method(...)` is called on `obj` directly, without first making
        // a bound copy of the method.
        var method: ?*value.Func = null;
        var receiver: *value.Object = undefined;
        if (callee_e.kind == .member and !isSuper(callee_e.kind.member.obj)) {
            const m = callee_e.kind.member;
            const obj = try ip.eval(m.obj, env);
            if (obj == .object and !obj.object.fields.contains(m.name)) {
                method = obj.object.class.findMethod(m.name);
                receiver = obj.object;
            }
            if (method == null) callee = try ip.memberOf(callee_e, m.obj, obj, m.name);
        } else callee = try ip.eval(callee_e, env);

        // A script function copies its arguments into its scope, so a few can
        // stay on the stack. Anything else may keep the slice.
        var few: [4]Value = undefined;
        const direct = method != null or callee == .func or (callee == .class and callee.class.is_struct);
        var n_named: usize = 0;
        for (arg_es) |a| {
            if (a.kind == .named) n_named += 1;
        }
        const n_pos = arg_es.len - n_named;
        const args = if (direct and n_pos <= few.len)
            few[0..n_pos]
        else
            mem.gpa.alloc(Value, n_pos) catch @panic("out of memory");
        var named: []NamedArg = &.{};
        if (n_named > 0) {
            if (!direct) return ip.raise(e.span, "named arguments (`name: value`) are for functions declared with fn", .{});
            named = mem.gpa.alloc(NamedArg, n_named) catch @panic("out of memory");
        }
        var pi: usize = 0;
        var ni: usize = 0;
        for (arg_es) |a| {
            if (a.kind == .named) {
                named[ni] = .{ .name = a.kind.named.name, .value = try ip.eval(a.kind.named.value, env) };
                ni += 1;
            } else {
                if (ni > 0) return ip.raise(a.span, "a value after a named argument: put the named ones last", .{});
                args[pi] = try ip.eval(a, env);
                pi += 1;
            }
        }
        if (n_named > 0) ip.named = named;
        if (method) |f| return ip.callScript(f, receiver, args, e.span);
        return ip.callValue(callee, args, e.span);
    }

    fn isSuper(e: *const Expr) bool {
        return e.kind == .ident and std.mem.eql(u8, e.kind.ident, "super");
    }

    fn callScript(ip: *Interp, f: *value.Func, self_obj: ?*value.Object, args: []const Value, span: Span) Error!Value {
        return ip.callFunc(f, self_obj, args, span) catch |e| {
            if (e == error.Raise and f.decl.item_paths.len > 0 and args.len == 1) stages.explain(ip, f.decl, args[0]);
            return e;
        };
    }

    pub fn callValue(ip: *Interp, f: Value, args: []const Value, span: Span) Error!Value {
        switch (f) {
            .func => |fun| return ip.callScript(fun, fun.self_obj, args, span),
            .native => |n| {
                if (args.len < n.min_args or args.len > n.max_args) {
                    return ip.raiseHint(.argument_count, usageHint(n.name), span, "{s}() takes {s} argument(s), got {d}", .{ n.name, arityText(n.min_args, n.max_args), args.len });
                }
                const outer = coro.native_name;
                coro.native_name = n.name;
                defer coro.native_name = outer;
                return n.call(ip, args, span);
            },
            .bound => |b| {
                const full = mem.gpa.alloc(Value, args.len + 1) catch @panic("out of memory");
                full[0] = b.recv;
                @memcpy(full[1..], args);
                if (args.len < b.native.min_args - 1 or args.len > b.native.max_args - 1) {
                    return ip.raiseHint(.argument_count, "", span, "{s}() takes {s} argument(s), got {d}", .{ b.native.name, arityText(b.native.min_args - 1, b.native.max_args - 1), args.len });
                }
                const outer = coro.native_name;
                coro.native_name = if (b.recv == .regex) mem.print("re.{s}", .{b.native.name}) else b.native.name;
                defer coro.native_name = outer;
                return b.native.call(ip, full, span);
            },
            .class => |c| return ip.instantiate(c, args, span),
            .group => |g| {
                if (std.mem.eql(u8, g.name, "time")) return ip.raise(span, "`time(fn)` is now `time.measure(fn)`", .{});
                return ip.raise(span, "{s} is a {s}, not a function", .{ g.name, f.typeName() });
            },
            else => return ip.notCallable(span, f),
        }
    }

    fn arityText(min: u8, max: u8) []const u8 {
        if (min == max) return mem.print("{d}", .{min});
        if (max == 255) return mem.print("at least {d}", .{min});
        return mem.print("{d} to {d}", .{ min, max });
    }

    fn hasNamed(named: []const NamedArg, name: []const u8) bool {
        return findNamed(named, name) != null;
    }

    fn findNamed(named: []const NamedArg, name: []const u8) ?Value {
        for (named) |n| if (std.mem.eql(u8, n.name, name)) return n.value;
        return null;
    }

    /// `dryRun` as `dry-run`, the way a flag is typed after a command.
    pub fn kebabOf(name: []const u8) []const u8 {
        var o: std.ArrayList(u8) = .empty;
        for (name) |c| {
            if (std.ascii.isUpper(c)) {
                o.append(mem.gpa, '-') catch @panic("out of memory");
                o.append(mem.gpa, std.ascii.toLower(c)) catch @panic("out of memory");
            } else o.append(mem.gpa, c) catch @panic("out of memory");
        }
        return o.items;
    }

    /// A parameter as it is declared: `host`, `port = ...`, `--dry-run`, `--port: int = ...`.
    pub fn paramText(p: ast.Param) []const u8 {
        const dots: []const u8 = if (p.rest) "..." else "";
        const dash: []const u8 = if (!p.flag) "" else if (p.name.len == 1) "-" else "--";
        const shown = if (p.flag and p.name.len > 1) kebabOf(p.name) else p.name;
        const typed: []const u8 = if (p.ty != null and !(p.flag and p.default == null)) mem.print(": {s}", .{@tagName(p.ty.?)}) else "";
        return mem.print("{s}{s}{s}{s}{s}", .{ dots, dash, shown, typed, if (p.default != null) " = ..." else "" });
    }

    /// How a function was declared, for the argument count error.
    fn signature(name: []const u8, params: []const ast.Param) []const u8 {
        var o: std.ArrayList(u8) = .empty;
        o.print(mem.gpa, "it is declared as `{s}(", .{name}) catch {};
        for (params, 0..) |p, i| {
            o.print(mem.gpa, "{s}{s}", .{ if (i > 0) ", " else "", paramText(p) }) catch {};
        }
        o.appendSlice(mem.gpa, ")`") catch {};
        return o.items;
    }

    /// A value given to a typed parameter: the right type, or an error. An int
    /// may be given where a float is declared.
    fn checkParam(ip: *Interp, f: *value.Func, p: ast.Param, t: ast.ParamType, v: Value, at: Span) Error!Value {
        const ok = switch (t) {
            .string => v == .str,
            .int => v == .int,
            .float => v == .float or v == .int,
            .bool => v == .bool_,
        };
        if (!ok) {
            const name = if (f.decl.name.len > 0) f.decl.name else "function";
            return ip.raise(at, "{s}: `{s}` must be {s}, got {s}", .{ name, p.name, t.word()[0..], v.typeName() });
        }
        if (t == .float and v == .int) return .{ .float = @floatFromInt(v.int) };
        return v;
    }

    fn usageHint(name: []const u8) []const u8 {
        for (helpdata.entries) |e| {
            if (e.kind == .function and std.mem.eql(u8, e.name, name) and e.usage.len > 0) return mem.print("usage: `{s}`", .{e.usage});
        }
        return "";
    }

    pub fn callFunc(ip: *Interp, f: *value.Func, self_obj: ?*value.Object, args: []const Value, span: Span) Error!Value {
        if (analysis.active != null) return ip.callMeasured(f, self_obj, args, span);
        return ip.callBody(f, self_obj, args, span);
    }

    /// `callFunc` with `--trace`, `--coverage` or `--profile` on (kept apart so that the
    /// usual call has no more stack to spare).
    noinline fn callMeasured(ip: *Interp, f: *value.Func, self_obj: ?*value.Object, args: []const Value, span: Span) Error!Value {
        analysis.statement(f.decl.span);
        const name = analysis.funcName(f.decl.name, if (f.owner) |o| o.name else "", f.decl.span);
        const t0 = analysis.enter(name, args, if (span.end == 0) f.decl.span else span);
        const r = ip.callBody(f, self_obj, args, span) catch |e| {
            analysis.leave(name, t0, null);
            return e;
        };
        analysis.leave(name, t0, r);
        return r;
    }

    fn callBody(ip: *Interp, f: *value.Func, self_obj: ?*value.Object, args: []const Value, span: Span) Error!Value {
        // The shell itself calls hooks with no span: point at the function.
        const at = if (span.end == 0) f.decl.span else span;
        const outer_native = coro.native_name;
        coro.native_name = null;
        defer coro.native_name = outer_native;
        const named = ip.named;
        ip.named = &.{};
        const all = f.decl.params;
        const has_rest = all.len > 0 and all[all.len - 1].rest;
        // The positional parameters are the ones given by position; flags are
        // given by name only.
        var npos: usize = 0;
        var required: usize = 0;
        for (all) |p| {
            if (p.flag or p.rest) continue;
            npos += 1;
            if (p.default == null and !hasNamed(named, p.name)) required += 1;
        }
        if (args.len < required or (!has_rest and args.len > npos)) {
            const name = if (f.decl.name.len > 0) f.decl.name else "function";
            var all_required: usize = 0;
            for (all) |p| {
                if (!p.flag and !p.rest and p.default == null) all_required += 1;
            }
            const wanted = if (has_rest) mem.print("at least {d}", .{required}) else if (all_required == npos) mem.print("{d}", .{npos}) else mem.print("{d} to {d}", .{ all_required, npos });
            return ip.raiseHint(.argument_count, signature(name, all), at, "{s} expects {s} argument(s), got {d}", .{ name, wanted, args.len });
        }
        for (named) |n| {
            var known = false;
            for (all) |p| {
                if (!p.rest and std.mem.eql(u8, p.name, n.name)) known = true;
            }
            if (!known) {
                const name = if (f.decl.name.len > 0) f.decl.name else "function";
                return ip.raiseHint(.argument_count, signature(name, all), at, "{s} has no parameter `{s}`", .{ name, n.name });
            }
        }
        if (ip.depth >= max_depth) return ip.raiseTip("a function keeps calling itself or a cycle of functions never stops; check the condition that ends the recursion", at, "stack overflow: calls nested more than {d} deep", .{max_depth});
        if (@frameAddress() < ip.stack_floor) return ip.raise(at, "stack overflow: out of stack space after {d} nested calls", .{ip.depth});
        ip.depth += 1;
        defer ip.depth -= 1;
        ip.frames.append(mem.gpa, .{ .name = f.decl.name, .owner = if (f.owner) |o| o.name else "", .call = span }) catch @panic("out of memory");
        defer _ = ip.frames.pop();
        const scope = Env.create(f.env);
        if (self_obj) |o| {
            scope.declare("self", .{ .object = o }, true);
            if (f.owner) |ow| scope.declare("__owner", .{ .class = ow }, true);
        }
        var pos: usize = 0;
        for (all) |p| {
            if (p.rest) continue;
            var v: Value = undefined;
            const given = findNamed(named, p.name);
            if (p.flag) {
                v = if (given) |g| g else if (p.default) |d| try ip.eval(d, scope) else .{ .bool_ = false };
            } else {
                if (pos < args.len) {
                    if (given != null) return ip.raise(at, "`{s}` is given twice: by position and by name", .{p.name});
                    v = args[pos];
                } else if (given) |g| {
                    v = g;
                } else v = try ip.eval(p.default.?, scope);
                pos += 1;
            }
            if (p.ty) |t| v = try ip.checkParam(f, p, t, v, at);
            scope.declare(p.name, copyStruct(v), false);
        }
        if (has_rest) {
            const rest = Value.newArray();
            if (args.len > npos) rest.items.appendSlice(mem.gpa, args[npos..]) catch @panic("out of memory");
            scope.declare(all[all.len - 1].name, .{ .array = rest }, false);
        }
        // A producer runs later, as its items are asked for.
        if (f.decl.is_producer) return seq.producer(ip, f, scope, span);
        ip.ret = .null_;
        ip.execStmts(f.decl.body, scope) catch |e| switch (e) {
            error.Return => {
                const r = ip.ret;
                ip.ret = .null_;
                return r;
            },
            else => return e,
        };
        return .null_;
    }

    // ------------------------------------------------------------ operators

    fn numPair(l: Value, r: Value) ?struct { a: f64, b: f64 } {
        const a: f64 = switch (l) {
            .int => |i| @floatFromInt(i),
            .float => |f| f,
            else => return null,
        };
        const b: f64 = switch (r) {
            .int => |i| @floatFromInt(i),
            .float => |f| f,
            else => return null,
        };
        return .{ .a = a, .b = b };
    }

    pub fn binaryOp(ip: *Interp, op: ast.BinOp, l: Value, r: Value, span: Span) Error!Value {
        switch (op) {
            .eq => return .{ .bool_ = value.equal(l, r) },
            .ne => return .{ .bool_ = !value.equal(l, r) },
            .match, .nomatch => {
                if (l != .str) return ip.raise(span, "`=~` needs a string on the left, got {s}", .{l.typeName()});
                const re: *regex.Regex = switch (r) {
                    .regex => |x| x,
                    .str => |pat| ip.cachedRegex(pat, span) catch |e| return e,
                    else => return ip.raise(span, "`=~` needs a regex or string on the right, got {s}", .{r.typeName()}),
                };
                const hit = builtins.regexTest(re, l.str);
                return .{ .bool_ = if (op == .match) hit else !hit };
            },
            .in => {
                switch (r) {
                    .array => |a| {
                        for (a.items.items) |x| if (value.equal(l, x)) return .{ .bool_ = true };
                        return .{ .bool_ = false };
                    },
                    .map => |m| {
                        if (l != .str) return .{ .bool_ = false };
                        return .{ .bool_ = m.m.contains(l.str) };
                    },
                    .str => |s| {
                        if (l != .str) return ip.raise(span, "`in` on a string needs a string on the left", .{});
                        return .{ .bool_ = std.mem.indexOf(u8, s, l.str) != null };
                    },
                    else => return ip.raise(span, "`in` needs an array, map or string on the right, got {s}", .{r.typeName()}),
                }
            },
            .lt, .le, .gt, .ge => {
                if (l == .datetime and r == .datetime) {
                    const ord = datetime.order(l.datetime.*, r.datetime.*, lib.tzOf(ip)) orelse
                        return ip.raise(span, "cannot compare a time of day with a date", .{});
                    return .{ .bool_ = switch (op) {
                        .lt => ord == .lt,
                        .le => ord != .gt,
                        .gt => ord == .gt,
                        else => ord != .lt,
                    } };
                }
                if (l == .str and r == .str) {
                    const ord = std.mem.order(u8, l.str, r.str);
                    return .{ .bool_ = switch (op) {
                        .lt => ord == .lt,
                        .le => ord != .gt,
                        .gt => ord == .gt,
                        else => ord != .lt,
                    } };
                }
                if (l == .int and r == .int) {
                    return .{ .bool_ = switch (op) {
                        .lt => l.int < r.int,
                        .le => l.int <= r.int,
                        .gt => l.int > r.int,
                        else => l.int >= r.int,
                    } };
                }
                const p = numPair(l, r) orelse return ip.raise(span, "cannot compare {s} and {s}", .{ l.typeName(), r.typeName() });
                return .{ .bool_ = switch (op) {
                    .lt => p.a < p.b,
                    .le => p.a <= p.b,
                    .gt => p.a > p.b,
                    else => p.a >= p.b,
                } };
            },
            .add => {
                if (l == .str and r == .str) {
                    return .{ .str = mem.join(l.str, r.str) };
                }
                if (l == .array and r == .array) {
                    const a = Value.newArray();
                    a.items.appendSlice(mem.gpa, l.array.items.items) catch @panic("out of memory");
                    a.items.appendSlice(mem.gpa, r.array.items.items) catch @panic("out of memory");
                    return .{ .array = a };
                }
            },
            .bit_and, .bit_or, .bit_xor, .shl, .shr => {
                const sym = switch (op) {
                    .bit_and => "&",
                    .bit_or => "|",
                    .bit_xor => "^",
                    .shl => "<<",
                    else => ">>",
                };
                if (l != .int or r != .int) return ip.raise(span, "`{s}` needs ints, got {s} and {s}", .{ sym, l.typeName(), r.typeName() });
                const a = l.int;
                const b = r.int;
                if ((op == .shl or op == .shr) and (b < 0 or b > 63)) return ip.raise(span, "shift count {d} is not between 0 and 63", .{b});
                // As in Zig, `<<` drops the bits shifted out and `>>` keeps the sign.
                return .{ .int = switch (op) {
                    .bit_and => a & b,
                    .bit_or => a | b,
                    .bit_xor => a ^ b,
                    .shl => a << @intCast(b),
                    else => a >> @intCast(b),
                } };
            },
            else => {},
        }
        // Arithmetic.
        if ((op == .add or op == .sub) and (l == .datetime or r == .datetime)) return ip.dateArithmetic(op, l, r, span);
        if (l == .int and r == .int) {
            const a = l.int;
            const b = r.int;
            switch (op) {
                .add => return .{ .int = std.math.add(i64, a, b) catch return ip.raise(span, "integer overflow", .{}) },
                .sub => return .{ .int = std.math.sub(i64, a, b) catch return ip.raise(span, "integer overflow", .{}) },
                .mul => return .{ .int = std.math.mul(i64, a, b) catch return ip.raise(span, "integer overflow", .{}) },
                .div => {
                    if (b == 0) return ip.divideByZero(span);
                    if (a == std.math.minInt(i64) and b == -1) return ip.raise(span, "integer overflow", .{});
                    return .{ .int = @divTrunc(a, b) };
                },
                .mod => {
                    if (b == 0) return ip.divideByZero(span);
                    if (b == -1) return .{ .int = 0 };
                    return .{ .int = @rem(a, b) };
                },
                else => unreachable,
            }
        }
        if (numPair(l, r)) |p| {
            return .{ .float = switch (op) {
                .add => p.a + p.b,
                .sub => p.a - p.b,
                .mul => p.a * p.b,
                .div => p.a / p.b,
                .mod => @rem(p.a, p.b),
                else => unreachable,
            } };
        }
        const sym = switch (op) {
            .add => "+",
            .sub => "-",
            .mul => "*",
            .div => "/",
            .mod => "%",
            else => "?",
        };
        const text = l == .str or r == .str;
        const other: Value = if (l == .str) r else l;
        const hint = if (!text or other == .null_) "" else if (op == .add) "join text with `\"${...}\"` or `str(x)`; to add numbers, convert with `int(x)`" else "convert text with `int(x)` or `float(x)`";
        return ip.raiseHint(.operand_types, hint, span, "cannot apply `{s}` to {s} and {s}", .{ sym, l.typeName(), r.typeName() });
    }

    var regex_cache: std.StringHashMapUnmanaged(*regex.Regex) = .empty;

    fn cachedRegex(ip: *Interp, pat: []const u8, span: Span) Error!*regex.Regex {
        if (regex_cache.get(pat)) |r| return r;
        const re = regex.compile(pat, "") catch return ip.raise(span, "invalid regex: {s}", .{regex.last_error});
        regex_cache.put(mem.gpa, pat, re) catch @panic("out of memory");
        return re;
    }
};

pub fn reportParse(_: parser.ParseError) void {
    const d = parser.diag;
    var code: ?[]const u8 = null;
    var hint: []const u8 = "";
    if (d.code) |c| {
        code = hints.codeText(c);
    } else if (hints.parse(source.get(d.span.file).text, d.span.start, d.message)) |h| {
        code = hints.codeText(h.code);
        hint = h.text;
    }
    sys.write(2, source.renderHint("error", d.message, d.span, code, hint));
}
