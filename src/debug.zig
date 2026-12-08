// SPDX-License-Identifier: GPL-2.0-or-later
//! The debugger (`dksh --debug` and `breakpoint()`), with the commands gdb and
//! lldb share. See docs/PLAN-debugging.md, section 4.
//!
//! The interpreter calls `before` ahead of each statement while there is a
//! debugger; otherwise `Interp.debug` is null and nothing here runs. A stop
//! happens inside that call, on whatever stack is running (a producer's too).
//! All of its input and output uses the terminal, never the script's own
//! standard streams, and a forked child never stops.

const std = @import("std");
const linux = std.os.linux;
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const source = @import("source.zig");
const parser = @import("parser.zig");
const signals = @import("signals.zig");
const tui = @import("term.zig");
const value = @import("value.zig");
const interp = @import("interp.zig");

const Interp = interp.Interp;
const Value = value.Value;
const Env = value.Env;
const Error = value.Error;
const Stmt = ast.Stmt;
const Span = ast.Span;

/// What is running at one depth of calls: 0 is the top level.
const Level = struct { env: ?*Env = null, span: Span = .{} };

const Place = struct { file: u16, line: u32 };

const Breakpoint = struct {
    number: u32,
    /// As typed.
    spec: []const u8,
    /// `FILE:LINE`, or null when `name` is a function.
    file: ?[]const u8 = null,
    line: u32 = 0,
    name: ?[]const u8 = null,
    /// Where it is in the code loaded so far; empty while pending.
    places: std.ArrayList(Place) = .empty,
    hits: u32 = 0,
};

const Function = struct { name: []const u8, class: []const u8, line: u32 };

/// What is known of one loaded file.
const Loaded = struct {
    id: u16,
    /// Lines where a statement starts, in order.
    lines: []const u32,
    functions: []const Function,
};

const Mode = enum { run, step, next, finish };

/// Where a `step`, `next` or `finish` started.
const Origin = struct {
    place: Place = .{ .file = 0, .line = 0 },
    start: u32 = 0,
    depth: usize = std.math.maxInt(u32),
    /// Which call it was, to tell it from another at the same depth.
    call: u32 = 0,
};

const Why = enum { step, breakpoint, call, interrupt, failed };

/// The stack as shown while stopped.
const View = struct {
    frames: []const source.Frame,
    levels: []const Level,
    /// Chosen with `frame`, `up` and `down`; 0 is the innermost.
    selected: usize = 0,
    /// The script has already ended on an error.
    post_mortem: bool = false,
};

pub const Debugger = struct {
    /// `--debug`, as opposed to a script that only calls `breakpoint()`.
    full: bool,
    mode: Mode = .run,
    count: u32 = 1,
    origin: Origin = .{},
    levels: std.ArrayList(Level) = .empty,
    breakpoints: std.ArrayList(*Breakpoint) = .empty,
    next_number: u32 = 1,
    files: std.ArrayList(Loaded) = .empty,
    newlines: std.AutoHashMapUnmanaged(u16, []const u32) = .empty,
    /// Evaluating for the debugger: do not stop or record.
    busy: bool = false,
    interrupted: bool = false,
    /// `q` at the shell prompt: unwind to the prompt.
    aborting: bool = false,
    /// A forked child has said it will not stop.
    child_noted: bool = false,
    /// The levels when the last error was raised.
    failed_levels: []const Level = &.{},
    failed_stack: []const source.Frame = &.{},
    last_command: []const u8 = "",
    /// The next line `list` shows when repeated.
    list_next: u32 = 0,

    fn lineOf(d: *Debugger, span: Span) u32 {
        const offsets = d.newlines.get(span.file) orelse blk: {
            var offsets_found: std.ArrayList(u32) = .empty;
            for (source.get(span.file).text, 0..) |c, i| {
                if (c == '\n') offsets_found.append(mem.gpa, @intCast(i)) catch @panic("out of memory");
            }
            d.newlines.put(mem.gpa, span.file, offsets_found.items) catch @panic("out of memory");
            break :blk offsets_found.items;
        };
        var low: usize = 0;
        var high: usize = offsets.len;
        while (low < high) {
            const middle = (low + high) / 2;
            if (offsets[middle] < span.start) low = middle + 1 else high = middle;
        }
        return @intCast(low + 1);
    }

    fn record(d: *Debugger, depth: usize, env: *Env, span: Span) void {
        while (d.levels.items.len <= depth) d.levels.append(mem.gpa, .{}) catch @panic("out of memory");
        d.levels.items.len = depth + 1;
        d.levels.items[depth] = .{ .env = env, .span = span };
    }

    /// Called ahead of each statement.
    pub fn before(d: *Debugger, ip: *Interp, s: *const Stmt, env: *Env) Error!void {
        if (d.busy or s.span.file == source.builtin_file) return;
        switch (s.kind) {
            // Nothing happens at these.
            .block, .fn_decl, .defer_, .test_ => return,
            else => {},
        }
        const depth = ip.frames.items.len;
        const place: Place = .{ .file = s.span.file, .line = d.lineOf(s.span) };
        // Coming to a line, as opposed to moving along it.
        const arrived = depth >= d.levels.items.len or blk: {
            const old = d.levels.items[depth];
            break :blk old.env == null or old.span.file != place.file or d.lineOf(old.span) != place.line or s.span.start <= old.span.start;
        };
        d.record(depth, env, s.span);

        const hit: ?*Breakpoint = if (arrived) d.breakpointAt(place) else null;
        if (ip.in_child) return d.childPasses(ip, place, hit != null);

        var why: ?Why = null;
        if (d.interrupted) {
            why = .interrupt;
        } else if (hit != null) {
            why = .breakpoint;
        } else if (d.stepped(ip, place, s.span.start, depth)) {
            if (d.count > 1) {
                d.count -= 1;
                d.origin = originOf(ip, place, s.span.start, depth);
            } else why = .step;
        }
        const reason = why orelse return;
        if (hit) |b| b.hits += 1;
        try d.stop(ip, reason, hit);
    }

    fn originOf(ip: *const Interp, place: Place, at: u32, depth: usize) Origin {
        return .{ .place = place, .start = at, .depth = depth, .call = callAt(ip.frames.items, depth) };
    }

    fn callAt(frames: []const source.Frame, depth: usize) u32 {
        return if (depth == 0 or depth > frames.len) 0 else frames[depth - 1].call.start;
    }

    fn stepped(d: *const Debugger, ip: *const Interp, place: Place, at: u32, depth: usize) bool {
        const o = d.origin;
        const moved = place.file != o.place.file or place.line != o.place.line or at <= o.start;
        return switch (d.mode) {
            .run => false,
            .step => depth != o.depth or moved,
            .next => depth < o.depth or (depth == o.depth and callAt(ip.frames.items, depth) == o.call and moved),
            .finish => depth < o.depth,
        };
    }

    fn breakpointAt(d: *Debugger, place: Place) ?*Breakpoint {
        for (d.breakpoints.items) |b| {
            for (b.places.items) |p| {
                if (p.file == place.file and p.line == place.line) return b;
            }
        }
        return null;
    }

    /// A forked child shares the terminal with its parent, so it never reads
    /// it; say why nothing stopped.
    fn childPasses(d: *Debugger, ip: *Interp, place: Place, hit: bool) void {
        // Ctrl-C must end the child, as it would without a debugger.
        if (d.full and !ip.traps.contains(@intCast(@intFromEnum(linux.SIG.INT)))) signals.set(.INT, .default);
        if (d.child_noted or !(hit or d.mode == .step)) return;
        d.child_noted = true;
        tell(mem.print("dksh: not stopping at {s}:{d}: it runs in a separate process ($( ), a `|` step, subshell or &)\n", .{ source.get(place.file).name, place.line }));
    }

    /// Ctrl-C while the script runs.
    pub fn interrupt(d: *Debugger, ip: *Interp) void {
        if (ip.in_child) sys.exit(130);
        d.interrupted = true;
    }

    /// An error is being raised: keep what it could be looked at with.
    pub fn failing(d: *Debugger, stack: []const source.Frame) void {
        if (d.busy or !d.full) return;
        d.failed_levels = mem.gpa.dupe(Level, d.levels.items) catch return;
        d.failed_stack = stack;
    }

    /// The script is ending on an error nothing caught.
    pub fn postMortem(d: *Debugger, ip: *Interp) void {
        if (!d.full or d.busy or ip.in_child) return;
        const err = ip.err;
        const mine = d.failed_stack.ptr == err.stack.ptr and d.failed_stack.len == err.stack.len;
        const from = if (mine) d.failed_levels else d.levels.items;
        const levels = mem.gpa.alloc(Level, err.stack.len + 1) catch return;
        for (levels, 0..) |*l, i| l.* = if (i < from.len) from[i] else .{};
        levels[err.stack.len].span = err.span;
        var view: View = .{ .frames = err.stack, .levels = levels, .post_mortem = true };
        _ = d.session(ip, &view, .failed, null) catch {};
    }

    fn stop(d: *Debugger, ip: *Interp, why: Why, hit: ?*Breakpoint) Error!void {
        const depth = ip.frames.items.len;
        // A step that stays in the same call prints only the line.
        const same = why == .step and depth == d.origin.depth and callAt(ip.frames.items, depth) == d.origin.call;
        d.interrupted = false;
        d.mode = .run;
        d.count = 1;
        var view: View = .{
            .frames = mem.gpa.dupe(source.Frame, ip.frames.items) catch @panic("out of memory"),
            .levels = mem.gpa.dupe(Level, d.levels.items) catch @panic("out of memory"),
        };
        _ = try d.session(ip, &view, if (same) null else why, hit);
    }

    // ------------------------------------------------------------ session

    /// Read and do commands until one lets the script go on.
    fn session(d: *Debugger, ip: *Interp, view: *View, why: ?Why, hit: ?*Breakpoint) Error!void {
        var term: Terminal = .{};
        if (!term.take()) return;
        defer term.give();
        const interactive = ip.interactive;
        const trace = ip.trace;
        ip.interactive = false;
        ip.trace = false;
        defer {
            ip.interactive = interactive;
            ip.trace = trace;
        }

        d.list_next = 0;
        if (why) |w| {
            switch (w) {
                .step => {},
                .breakpoint => out("\nBreakpoint {d}, ", .{hit.?.number}),
                .call => out("\nbreakpoint(): ", .{}),
                .interrupt => out("\nInterrupted: ", .{}),
                .failed => out("\nThe script stopped on this error. Look around with bt, p and frame; c or q leaves.\n", .{}),
            }
            d.where(view);
        }
        d.sourceLine(view);

        while (true) {
            sys.write(1, "(dksh) ");
            var line = readCommand() orelse {
                if (was_interrupted) {
                    sys.write(1, "\nQuit\n");
                    continue;
                }
                sys.write(1, "\n");
                return d.quit(view, &term, interactive);
            };
            line = std.mem.trim(u8, line, " \t\r");
            if (line.len == 0) {
                line = d.last_command;
                if (line.len == 0) continue;
            } else {
                d.last_command = line;
                d.list_next = 0;
            }
            const cut = std.mem.indexOfAny(u8, line, " \t") orelse line.len;
            const word = line[0..cut];
            const rest = std.mem.trim(u8, line[cut..], " \t");

            if (is(word, &.{ "c", "continue" })) {
                d.mode = .run;
                return;
            } else if (is(word, &.{ "s", "step", "n", "next" })) {
                if (view.post_mortem) {
                    out("The script has ended; there is nothing to step. c or q leaves.\n", .{});
                    continue;
                }
                d.count = if (rest.len == 0) 1 else std.fmt.parseInt(u32, rest, 10) catch {
                    out("{s} takes a count\n", .{word});
                    continue;
                };
                d.mode = if (word[0] == 's') .step else .next;
                d.origin = d.originIn(view, 0);
                return;
            } else if (is(word, &.{ "finish", "fin" })) {
                if (view.post_mortem) {
                    out("The script has ended. c or q leaves.\n", .{});
                    continue;
                }
                if (view.frames.len - view.selected == 0) {
                    out("There is no caller to return to from the top level.\n", .{});
                    continue;
                }
                d.mode = .finish;
                d.origin = d.originIn(view, view.selected);
                return;
            } else if (is(word, &.{ "q", "quit", "kill", "exit" })) {
                return d.quit(view, &term, interactive);
            } else if (is(word, &.{ "bt", "backtrace", "where" })) {
                d.backtrace(view);
            } else if (is(word, &.{ "f", "frame" })) {
                if (std.mem.eql(u8, rest, "variable")) {
                    d.locals(ip, view);
                } else d.choose(view, rest);
            } else if (is(word, &.{ "up", "down" })) {
                const n = if (rest.len == 0) 1 else std.fmt.parseInt(usize, rest, 10) catch 1;
                const to = if (word[0] == 'u') view.selected + n else view.selected -| n;
                if (to > view.frames.len or to == view.selected) {
                    out("There is no frame {s} here.\n", .{word});
                    continue;
                }
                view.selected = to;
                d.where(view);
                d.sourceLine(view);
            } else if (is(word, &.{ "p", "print" })) {
                d.print(ip, view, rest);
            } else if (is(word, &.{ "b", "break" })) {
                d.addBreakpoint(view, rest);
            } else if (is(word, &.{ "d", "delete" })) {
                d.delete(rest);
            } else if (is(word, &.{"breakpoint"})) {
                // lldb's long forms.
                if (std.mem.eql(u8, rest, "list")) {
                    d.listBreakpoints();
                } else if (std.mem.startsWith(u8, rest, "delete")) {
                    d.delete(std.mem.trim(u8, rest[6..], " "));
                } else out("breakpoint list, or breakpoint delete [N]; b WHERE sets one\n", .{});
            } else if (is(word, &.{ "i", "info" })) {
                if (is(rest, &.{ "locals", "lo" })) {
                    d.locals(ip, view);
                } else if (is(rest, &.{ "b", "break", "breakpoints" })) {
                    d.listBreakpoints();
                } else out("info locals, or info breakpoints\n", .{});
            } else if (is(word, &.{ "l", "list" })) {
                d.list(view, rest);
            } else if (is(word, &.{"shell"})) {
                d.shell(ip, view, rest);
            } else if (is(word, &.{ "h", "help" })) {
                sys.write(1, help_text);
            } else if (is(word, &.{ "r", "run" })) {
                out("The script is already running; c continues it.\n", .{});
            } else {
                out("Undefined command: \"", .{});
                clean(word);
                out("\". Try \"help\"; \"p NAME\" shows a variable.\n", .{});
                d.last_command = "";
            }
        }
    }

    /// `q`: nothing more of the script runs. At the shell prompt the shell
    /// stays, and only the command being debugged is abandoned.
    fn quit(d: *Debugger, view: *const View, term: *Terminal, interactive: bool) Error!void {
        if (view.post_mortem) return;
        if (interactive) {
            d.aborting = true;
            return error.Exit;
        }
        term.give();
        sys.exit(1);
    }

    fn originIn(d: *Debugger, view: *const View, selected: usize) Origin {
        const depth = view.frames.len - selected;
        const level = levelOf(view, selected);
        return .{
            .place = .{ .file = level.span.file, .line = d.lineOf(level.span) },
            .start = level.span.start,
            .depth = depth,
            .call = callAt(view.frames, depth),
        };
    }

    fn levelOf(view: *const View, selected: usize) Level {
        const depth = view.frames.len - selected;
        if (depth < view.levels.len and view.levels[depth].env != null) return view.levels[depth];
        // Not recorded: the debugger started inside this call.
        var level: Level = if (depth < view.levels.len) view.levels[depth] else .{};
        if (level.span.end == 0 and depth < view.frames.len) level.span = view.frames[depth].call;
        return level;
    }

    fn nameOf(view: *const View, selected: usize) []const u8 {
        const depth = view.frames.len - selected;
        return if (depth == 0) "top level" else view.frames[depth - 1].label();
    }

    fn where(d: *Debugger, view: *const View) void {
        const level = levelOf(view, view.selected);
        clean(nameOf(view, view.selected));
        out(" at ", .{});
        clean(source.get(level.span.file).name);
        out(":{d}\n", .{d.lineOf(level.span)});
    }

    fn sourceLine(d: *Debugger, view: *const View) void {
        const level = levelOf(view, view.selected);
        _ = showLine(level.span.file, d.lineOf(level.span), "");
    }

    fn backtrace(d: *Debugger, view: *const View) void {
        const total = view.frames.len + 1;
        var k: usize = 0;
        while (k < total) : (k += 1) {
            // The middle of a very deep stack is not worth reading.
            if (total > 40 and k == 20) {
                out("... {d} more frames ...\n", .{total - 30});
                k = total - 10;
            }
            const level = levelOf(view, k);
            out("{s}#{d:<3} ", .{ if (k == view.selected) "*" else " ", k });
            clean(nameOf(view, k));
            out(" at ", .{});
            clean(source.get(level.span.file).name);
            out(":{d}\n", .{d.lineOf(level.span)});
        }
    }

    fn choose(d: *Debugger, view: *View, rest_in: []const u8) void {
        var rest = rest_in;
        if (std.mem.startsWith(u8, rest, "select ")) rest = std.mem.trim(u8, rest[7..], " ");
        if (rest.len > 0) {
            const n = std.fmt.parseInt(usize, rest, 10) catch view.frames.len + 1;
            if (n > view.frames.len) {
                out("No such frame; bt lists 0 to {d}.\n", .{view.frames.len});
                return;
            }
            view.selected = n;
        }
        out("#{d} ", .{view.selected});
        d.where(view);
        d.sourceLine(view);
    }

    fn envOf(ip: *Interp, view: *const View) *Env {
        const level = levelOf(view, view.selected);
        if (level.env) |e| return e;
        out("(this frame was not recorded; using the global scope)\n", .{});
        return ip.globals;
    }

    // ------------------------------------------------------- evaluating

    /// A parser that knows the names `env` can see, so `x = 1` is an
    /// assignment.
    fn parserFor(env: *Env, text: []const u8) parser.Parser {
        var p = parser.Parser.init(source.add("<debugger>", text));
        var scope: ?*Env = env;
        while (scope) |sc| : (scope = sc.parent) {
            for (sc.entries()) |entry| p.declare(entry.name);
        }
        return p;
    }

    fn print(d: *Debugger, ip: *Interp, view: *const View, text_in: []const u8) void {
        if (text_in.len == 0) {
            out("p takes an expression, such as: p name\n", .{});
            return;
        }
        const env = envOf(ip, view);
        const text = mem.dupe(text_in);
        const saved = ip.saveFlow();
        d.busy = true;
        defer {
            d.busy = false;
            ip.restoreFlow(saved);
        }

        var p = parserFor(env, text);
        const expr: ?*ast.Expr = p.parseExpr() catch null;
        if (expr) |e| {
            if (std.mem.trim(u8, p.src[p.pos..], " \t\n").len == 0) {
                const v = ip.eval(e, env) catch |err| return failed(ip, err);
                return show(v);
            }
        }
        // Not just an expression: an assignment, perhaps.
        var q = parserFor(env, text);
        const stmts = q.parseProgram() catch |err| return interp.reportParse(err);
        if (stmts.len != 1 or stmts[0].kind != .assign) {
            out("p takes an expression or an assignment; use shell for commands.\n", .{});
            return;
        }
        ip.execStmt(&stmts[0], env) catch |err| return failed(ip, err);
        const v = ip.eval(stmts[0].kind.assign.target, env) catch |err| return failed(ip, err);
        show(v);
    }

    /// `shell CMD`: one line of dksh, usually a command, in the chosen frame.
    fn shell(d: *Debugger, ip: *Interp, view: *const View, text_in: []const u8) void {
        if (text_in.len == 0) {
            out("shell takes a command, such as: shell ls -l\n", .{});
            return;
        }
        const env = envOf(ip, view);
        var p = parserFor(env, mem.dupe(text_in));
        const stmts = p.parseProgram() catch |err| return interp.reportParse(err);
        const saved = ip.saveFlow();
        const errexit = ip.errexit;
        ip.errexit = false;
        ip.last_status = 0;
        d.busy = true;
        defer {
            d.busy = false;
            ip.errexit = errexit;
            ip.restoreFlow(saved);
        }
        ip.execStmts(stmts, Env.create(env)) catch |err| return failed(ip, err);
        if (ip.last_status != 0) out("(exit status {d})\n", .{ip.last_status});
    }

    fn failed(ip: *Interp, err: Error) void {
        switch (err) {
            error.Raise => {
                out("error: ", .{});
                clean(ip.err.message);
                out("\n", .{});
            },
            error.Exit => out("exit does nothing here; q ends the script.\n", .{}),
            else => out("break, continue and return do nothing here.\n", .{}),
        }
    }

    fn locals(d: *Debugger, ip: *Interp, view: *const View) void {
        _ = d;
        const env = envOf(ip, view);
        // The outermost scope of the script or of a module.
        const top = env == ip.globals or env.parent == ip.base;
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        var scope: ?*Env = env;
        var shown: usize = 0;
        while (scope) |sc| : (scope = sc.parent) {
            // Inside a function, the file's own names are not locals.
            if (sc == ip.base or (!top and (sc == ip.globals or sc.parent == ip.base))) break;
            for (sc.entries()) |entry| {
                if (std.mem.startsWith(u8, entry.name, "__") or seen.contains(entry.name)) continue;
                seen.put(mem.gpa, entry.name, {}) catch return;
                // At the top level, the definitions are not variables.
                if (top) switch (entry.slot.value) {
                    .func, .class, .native, .group, .enum_type => continue,
                    else => {},
                };
                clean(entry.name);
                out(" = ", .{});
                show(entry.slot.value);
                shown += 1;
            }
            if (top) break;
        }
        if (shown == 0) out("No locals.\n", .{});
    }

    // ------------------------------------------------------ breakpoints

    fn addBreakpoint(d: *Debugger, view: *const View, spec_in: []const u8) void {
        const level = levelOf(view, view.selected);
        var spec = spec_in;
        if (spec.len == 0) {
            spec = mem.print("{d}", .{d.lineOf(level.span)});
        } else spec = mem.dupe(spec);
        const b = mem.gpa.create(Breakpoint) catch @panic("out of memory");
        b.* = .{ .number = d.next_number, .spec = spec };
        if (std.mem.lastIndexOfScalar(u8, spec, ':')) |colon| {
            b.file = spec[0..colon];
            b.line = std.fmt.parseInt(u32, spec[colon + 1 ..], 10) catch 0;
        } else if (std.fmt.parseInt(u32, spec, 10)) |n| {
            b.file = source.get(level.span.file).name;
            b.line = n;
        } else |_| b.name = spec;
        if (b.file != null and (b.line == 0 or b.file.?.len == 0)) {
            out("b takes LINE, FILE:LINE or a function name.\n", .{});
            return;
        }
        for (d.files.items) |f| resolve(b, f);
        // A loaded file with nothing at or after the line never will have.
        if (b.places.items.len == 0 and b.file != null) {
            for (d.files.items) |f| {
                if (fileMatches(source.get(f.id).name, b.file.?)) {
                    out("There is no code at or after line {d} of that file.\n", .{b.line});
                    return;
                }
            }
        }
        d.next_number += 1;
        d.breakpoints.append(mem.gpa, b) catch @panic("out of memory");
        if (b.places.items.len == 0) {
            out("Breakpoint {d} (", .{b.number});
            clean(spec);
            out(") is pending: no code loaded so far matches it.\n", .{});
            return;
        }
        for (b.places.items) |p| {
            out("Breakpoint {d} at ", .{b.number});
            clean(source.get(p.file).name);
            out(":{d}\n", .{p.line});
        }
    }

    fn fileMatches(name: []const u8, spec: []const u8) bool {
        if (std.mem.eql(u8, name, spec)) return true;
        return name.len > spec.len and std.mem.endsWith(u8, name, spec) and name[name.len - spec.len - 1] == '/';
    }

    /// Add the places in `f` that `b` means.
    fn resolve(b: *Breakpoint, f: Loaded) void {
        if (b.name) |name| {
            for (f.functions) |fun| {
                const full = std.mem.eql(u8, name, fun.name) or (fun.class.len > 0 and
                    name.len == fun.class.len + 1 + fun.name.len and std.mem.startsWith(u8, name, fun.class) and
                    name[fun.class.len] == '.' and std.mem.endsWith(u8, name, fun.name));
                if (full) addPlace(b, .{ .file = f.id, .line = fun.line });
            }
        } else if (fileMatches(source.get(f.id).name, b.file.?)) {
            for (f.lines) |line| {
                if (line >= b.line) return addPlace(b, .{ .file = f.id, .line = line });
            }
        }
    }

    fn addPlace(b: *Breakpoint, place: Place) void {
        for (b.places.items) |p| {
            if (p.file == place.file and p.line == place.line) return;
        }
        b.places.append(mem.gpa, place) catch @panic("out of memory");
    }

    fn delete(d: *Debugger, rest: []const u8) void {
        if (rest.len == 0) {
            d.breakpoints.clearRetainingCapacity();
            out("All breakpoints deleted.\n", .{});
            return;
        }
        const n = std.fmt.parseInt(u32, rest, 10) catch 0;
        for (d.breakpoints.items, 0..) |b, i| {
            if (b.number == n) {
                _ = d.breakpoints.orderedRemove(i);
                return;
            }
        }
        out("No such breakpoint; info breakpoints lists them.\n", .{});
    }

    fn listBreakpoints(d: *Debugger) void {
        if (d.breakpoints.items.len == 0) {
            out("No breakpoints.\n", .{});
            return;
        }
        for (d.breakpoints.items) |b| {
            out("{d:<3} ", .{b.number});
            clean(b.spec);
            if (b.places.items.len == 0) out("  (pending)", .{});
            for (b.places.items) |p| {
                out("  ", .{});
                clean(source.get(p.file).name);
                out(":{d}", .{p.line});
            }
            if (b.hits > 0) out("  (hit {d} time{s})", .{ b.hits, if (b.hits == 1) "" else "s" });
            out("\n", .{});
        }
    }

    // ------------------------------------------------------------ source

    fn list(d: *Debugger, view: *const View, rest: []const u8) void {
        const level = levelOf(view, view.selected);
        const here = d.lineOf(level.span);
        var file = level.span.file;
        var from: u32 = if (d.list_next != 0) d.list_next else here -| 4;
        if (rest.len > 0) {
            if (std.fmt.parseInt(u32, rest, 10)) |n| {
                from = n -| 4;
            } else |_| {
                var found = false;
                for (d.files.items) |f| for (f.functions) |fun| {
                    if (!found and std.mem.eql(u8, fun.name, rest)) {
                        found = true;
                        file = f.id;
                        from = fun.line -| 1;
                    }
                };
                if (!found) {
                    out("list takes a line number or a function name.\n", .{});
                    return;
                }
            }
        }
        if (from == 0) from = 1;
        var line = from;
        while (line < from + 10) : (line += 1) {
            const mark: []const u8 = if (file == level.span.file and line == here) "->" else "  ";
            if (!showLine(file, line, mark)) break;
        }
        if (line == from) out("(end of file)\n", .{});
        d.list_next = line;
        // Pressing Enter goes on from here.
        d.last_command = "list";
    }
};

const help_text =
    \\Commands, as in gdb and lldb. Enter alone repeats the last one.
    \\
    \\  s, step [N]       run to the next line, going into calls
    \\  n, next [N]       run to the next line, stepping over calls
    \\  finish            run until the current function returns
    \\  c, continue       run until a breakpoint
    \\  b, break WHERE    set a breakpoint: LINE, FILE:LINE or a function name
    \\  d, delete [N]     delete a breakpoint, or all of them
    \\  info breakpoints  list them
    \\  bt, backtrace     show the calls that led here
    \\  f, frame [N]      choose a call to look at; up and down move one
    \\  p, print EXPR     show a value; `p x = 5` changes it
    \\  info locals       show the variables here
    \\  l, list [WHERE]   show source around a line or a function
    \\  shell CMD         run a command
    \\  q, quit           end the script now: nothing more of it runs
    \\
;

fn is(word: []const u8, names: []const []const u8) bool {
    for (names) |n| if (std.mem.eql(u8, word, n)) return true;
    return false;
}

fn out(comptime fmt: []const u8, args: anytype) void {
    sys.write(1, mem.print(fmt, args));
}

/// Text from the script, made safe for the terminal.
fn clean(text: []const u8) void {
    var buf: std.ArrayList(u8) = .empty;
    source.printable(&buf, text, false);
    sys.write(1, buf.items);
}

fn showLine(file: u16, line: u32, mark: []const u8) bool {
    var it = std.mem.splitScalar(u8, source.get(file).text, '\n');
    var n: u32 = 1;
    while (it.next()) |text| : (n += 1) {
        if (n != line) continue;
        if (it.index == null and text.len == 0) return false;
        out("{s}{d}\t", .{ mark, line });
        clean(std.mem.trimEnd(u8, text, "\r"));
        out("\n", .{});
        return true;
    }
    return false;
}

/// The longest value shown, and how far into nested ones to go.
const max_shown = 2000;
const max_nesting = 4;
const max_items = 100;

fn show(v: Value) void {
    var buf: std.ArrayList(u8) = .empty;
    describe(&buf, v, 0);
    if (buf.items.len > max_shown) {
        buf.shrinkRetainingCapacity(max_shown);
        buf.appendSlice(mem.gpa, "...") catch {};
    }
    clean(buf.items);
    sys.write(1, "\n");
}

fn add(buf: *std.ArrayList(u8), text: []const u8) void {
    buf.appendSlice(mem.gpa, text) catch @panic("out of memory");
}

/// Like `print`, but objects show their fields, and a value that holds itself
/// cannot go on for ever.
fn describe(buf: *std.ArrayList(u8), v: Value, depth: usize) void {
    if (buf.items.len > max_shown) return;
    switch (v) {
        .str => value.display(buf, v, true),
        .array => |a| {
            if (depth >= max_nesting) return add(buf, "[...]");
            add(buf, "[");
            for (a.items.items, 0..) |item, i| {
                if (i == max_items) {
                    buf.print(mem.gpa, ", ... {d} items", .{a.items.items.len}) catch {};
                    break;
                }
                if (i > 0) add(buf, ", ");
                describe(buf, item, depth + 1);
            }
            add(buf, "]");
        },
        .map => |m| {
            if (depth >= max_nesting) return add(buf, "{...}");
            add(buf, "{");
            var it = m.m.iterator();
            var i: usize = 0;
            while (it.next()) |e| : (i += 1) {
                if (i == max_items) {
                    add(buf, ", ...");
                    break;
                }
                if (i > 0) add(buf, ", ");
                add(buf, e.key_ptr.*);
                add(buf, ": ");
                describe(buf, e.value_ptr.*, depth + 1);
            }
            add(buf, "}");
        },
        .object => |o| {
            add(buf, o.class.name);
            if (depth >= max_nesting) return add(buf, " {...}");
            add(buf, " {");
            var it = o.fields.iterator();
            var i: usize = 0;
            while (it.next()) |e| : (i += 1) {
                if (i > 0) add(buf, ", ");
                add(buf, e.key_ptr.*);
                add(buf, ": ");
                describe(buf, e.value_ptr.*, depth + 1);
            }
            add(buf, "}");
        },
        else => value.display(buf, v, true),
    }
}

// ---------------------------------------------------------------- terminal

var was_interrupted = false;

fn onInterrupt(_: linux.SIG) callconv(.c) void {
    @as(*volatile bool, &was_interrupted).* = true;
}

fn dupHigh(fd: sys.fd_t) sys.fd_t {
    const rc = linux.fcntl(fd, linux.F.DUPFD_CLOEXEC, 10);
    return if (linux.errno(rc) == .SUCCESS) @intCast(rc) else -1;
}

/// The controlling terminal, if this process may read it: a background job
/// would be stopped by the first read.
fn openTerminal() ?sys.fd_t {
    const fd = sys.open(mem.gpa, "/dev/tty", .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0) catch return null;
    defer sys.close(fd);
    var owner: linux.pid_t = 0;
    if (linux.errno(linux.tcgetpgrp(fd, &owner)) != .SUCCESS) return null;
    if (owner != @as(linux.pid_t, @intCast(linux.syscall1(.getpgid, 0)))) return null;
    const high = dupHigh(fd);
    return if (high < 0) null else high;
}

fn tell(text: []const u8) void {
    const fd = openTerminal() orelse return;
    defer sys.close(fd);
    sys.write(fd, text);
}

/// While stopped, standard input, output and error are the terminal, in the
/// usual line mode. Everything is put back as it was.
const Terminal = struct {
    fd: sys.fd_t = -1,
    saved: [3]sys.fd_t = .{ -1, -1, -1 },
    modes: ?linux.termios = null,
    on_int: linux.Sigaction = undefined,

    fn take(t: *Terminal) bool {
        t.fd = openTerminal() orelse return false;
        // A script's full screen steps aside while stopped.
        tui.pause();
        var m: linux.termios = undefined;
        if (linux.errno(linux.tcgetattr(t.fd, &m)) == .SUCCESS) {
            t.modes = m;
            m.lflag.ICANON = true;
            m.lflag.ECHO = true;
            m.lflag.ISIG = true;
            m.iflag.ICRNL = true;
            m.oflag.OPOST = true;
            _ = linux.tcsetattr(t.fd, .DRAIN, &m);
        }
        for (&t.saved, 0..) |*s, i| {
            s.* = dupHigh(@intCast(i));
            sys.dup2(t.fd, @intCast(i)) catch {};
        }
        // Ctrl-C at the prompt interrupts the read and nothing else.
        const act: linux.Sigaction = .{ .handler = .{ .handler = onInterrupt }, .mask = linux.sigemptyset(), .flags = 0 };
        _ = linux.sigaction(.INT, &act, &t.on_int);
        return true;
    }

    fn give(t: *Terminal) void {
        if (t.fd < 0) return;
        _ = linux.sigaction(.INT, &t.on_int, null);
        for (t.saved, 0..) |s, i| {
            if (s < 0) {
                sys.close(@intCast(i));
                continue;
            }
            sys.dup2(s, @intCast(i)) catch {};
            sys.close(s);
        }
        if (t.modes) |m| _ = linux.tcsetattr(t.fd, .DRAIN, &m);
        sys.close(t.fd);
        t.fd = -1;
        tui.unpause();
    }
};

/// One line from standard input (the terminal here); null at end of input or
/// after Ctrl-C, which `was_interrupted` tells apart.
fn readCommand() ?[]const u8 {
    @as(*volatile bool, &was_interrupted).* = false;
    var line: std.ArrayList(u8) = .empty;
    while (true) {
        var byte: [1]u8 = undefined;
        const rc = linux.read(0, &byte, 1);
        switch (linux.errno(rc)) {
            .SUCCESS => {},
            .INTR => if (@as(*volatile bool, &was_interrupted).*) return null else continue,
            else => return null,
        }
        if (rc == 0) return if (line.items.len > 0) line.items else null;
        if (byte[0] == '\n') return line.items;
        line.append(mem.gpa, byte[0]) catch return null;
    }
}

// ----------------------------------------------------------------- loading

/// The statement a call stops at first.
fn firstToRun(body: []const Stmt) ?*const Stmt {
    for (body) |*s| switch (s.kind) {
        .fn_decl, .defer_, .test_ => {},
        .block => |inner| if (firstToRun(inner)) |found| return found,
        else => return s,
    };
    return null;
}

/// What is gathered from the syntax tree of one file.
const Walk = struct {
    d: *Debugger,
    lines: std.ArrayList(u32) = .empty,
    functions: std.ArrayList(Function) = .empty,
    class: []const u8 = "",

    /// Visit every node below `node`, whatever its type.
    fn visit(w: *Walk, node: anytype) void {
        const T = @TypeOf(node);
        if (T == ast.Stmt) {
            switch (node.kind) {
                .block, .fn_decl, .defer_, .test_ => {},
                else => w.lines.append(mem.gpa, w.d.lineOf(node.span)) catch @panic("out of memory"),
            }
        }
        if (T == ast.FnDecl) {
            if (node.name.len > 0 and node.body.len > 0) {
                const first = firstToRun(node.body) orelse &node.body[0];
                w.functions.append(mem.gpa, .{ .name = node.name, .class = w.class, .line = w.d.lineOf(first.span) }) catch @panic("out of memory");
            }
        }
        const outer = w.class;
        defer w.class = outer;
        if (T == ast.ClassDecl) w.class = node.name;
        if (T == ast.FnDecl) w.class = if (node.name.len > 0) w.class else "";

        switch (@typeInfo(T)) {
            .pointer => |p| if (p.size == .one) {
                w.visit(node.*);
            } else if (p.child != u8) {
                for (node) |item| w.visit(item);
            },
            .optional => if (node) |item| w.visit(item),
            .@"struct" => if (T != Span) {
                inline for (@typeInfo(T).@"struct".field_names) |name| w.visit(@field(node, name));
            },
            .@"union" => switch (node) {
                inline else => |payload| w.visit(payload),
            },
            else => {},
        }
    }
};

fn create(ip: *Interp, full: bool) *Debugger {
    const d = mem.gpa.create(Debugger) catch @panic("out of memory");
    d.* = .{ .full = full };
    ip.debug = d;
    return d;
}

/// `dksh --debug`: stop before the first statement. False without a terminal.
pub fn begin(ip: *Interp) bool {
    const fd = openTerminal() orelse return false;
    sys.write(fd, "dksh debugger. \"help\" lists the commands, \"q\" quits.\n");
    sys.close(fd);
    const d = create(ip, true);
    d.mode = .step;
    signals.set(.INT, .catch_);
    return true;
}

/// `--debug`: the script is over.
pub fn ended(status: u8) void {
    tell(mem.print("[script ended with status {d}]\n", .{status}));
}

/// Whether `breakpoint()` should stop: there is a terminal, and someone is at
/// it (a script run with its input and errors elsewhere is not being watched).
fn watched() bool {
    if (!sys.isatty(0) and !sys.isatty(2)) return false;
    const fd = openTerminal() orelse return false;
    sys.close(fd);
    return true;
}

/// A file or prompt line has been parsed and is about to run.
pub fn loaded(ip: *Interp, stmts: []const Stmt, file: u16) void {
    if (ip.debug == null) {
        // Start keeping track early, so `bt` and `p` work at the first stop.
        if (ip.in_child or std.mem.indexOf(u8, source.get(file).text, "breakpoint") == null or !watched()) return;
        _ = create(ip, false);
    }
    const d = ip.debug.?;
    if (d.busy) return;
    var w: Walk = .{ .d = d };
    w.visit(stmts);
    std.mem.sort(u32, w.lines.items, {}, std.sort.asc(u32));
    const f: Loaded = .{ .id = file, .lines = w.lines.items, .functions = w.functions.items };
    d.files.append(mem.gpa, f) catch @panic("out of memory");
    for (d.breakpoints.items) |b| Debugger.resolve(b, f);
}

/// The `breakpoint()` function.
pub fn breakpointCall(ip: *Interp, span: Span) Error!void {
    if (ip.debug) |d| {
        if (d.busy) return;
        if (!d.full and !watched()) return;
    } else {
        if (!watched()) return;
        _ = create(ip, false);
    }
    const d = ip.debug.?;
    if (span.end == 0 or span.file == source.builtin_file) return;
    if (ip.in_child) {
        if (!d.child_noted) {
            d.child_noted = true;
            tell(mem.print("dksh: breakpoint() at {s}:{d} does not stop: it runs in a separate process ($( ), a `|` step, subshell or &)\n", .{ source.get(span.file).name, d.lineOf(span) }));
        }
        return;
    }
    const depth = ip.frames.items.len;
    const env = if (depth < d.levels.items.len) d.levels.items[depth].env orelse ip.globals else ip.globals;
    d.record(depth, env, span);
    try d.stop(ip, .call, null);
}

test "a breakpoint file name matches whole path parts" {
    try std.testing.expect(Debugger.fileMatches("lib/a.dksh", "a.dksh"));
    try std.testing.expect(Debugger.fileMatches("a.dksh", "a.dksh"));
    try std.testing.expect(!Debugger.fileMatches("lib/xa.dksh", "a.dksh"));
}
