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
const linux = @import("os.zig").linux;
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const source = @import("source.zig");
const parser = @import("parser.zig");
const signals = @import("signals.zig");
const tui = @import("term.zig");
const value = @import("value.zig");
const interp = @import("interp.zig");
const json = @import("json.zig");
const table = @import("table.zig");
const stages = @import("stages.zig");
const hints = @import("hints.zig");
const dap = @import("dap.zig");

const Interp = interp.Interp;
const Value = value.Value;
const Env = value.Env;
const Error = value.Error;
const Stmt = ast.Stmt;
const Span = ast.Span;

/// What is running at one depth of calls: 0 is the top level.
pub const Level = struct { env: ?*Env = null, span: Span = .{} };

pub const Place = struct { file: u16, line: u32 };

pub const Breakpoint = struct {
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
    /// `b WHERE if CONDITION`: stop only when it is true.
    cond: ?[]const u8 = null,
    /// `b WHERE do EXPRESSION`: show the value and go on, without stopping.
    action: ?[]const u8 = null,
    /// `tbreak`: gone after the first stop.
    temp: bool = false,
    /// `watch NAME`: no place, but a variable.
    watch: ?*Watch = null,
};

/// A variable of one call that is looked at before every statement.
pub const Watch = struct {
    name: []const u8,
    env: *Env,
    /// The call it belongs to, to know when that call has ended.
    depth: usize,
    call: u32,
    /// What it shows now, and before the change that stopped the script.
    value: []const u8,
    prev: []const u8 = "",
    /// The call has ended.
    gone: bool = false,
};

/// `display EXPR`: shown at each stop.
const Display = struct { number: u32, text: []const u8 };

const Function = struct { name: []const u8, class: []const u8, line: u32 };

/// What is known of one loaded file.
pub const Loaded = struct {
    id: u16,
    /// Lines where a statement starts, in order.
    lines: []const u32,
    functions: []const Function,
};

pub const Mode = enum { run, step, next, finish, until_ };

/// Where a `step`, `next` or `finish` started.
const Origin = struct {
    place: Place = .{ .file = 0, .line = 0 },
    start: u32 = 0,
    depth: usize = std.math.maxInt(u32),
    /// Which call it was, to tell it from another at the same depth.
    call: u32 = 0,
};

pub const Why = enum { step, breakpoint, call, interrupt, failed, watch };

/// The stack as shown while stopped.
pub const View = struct {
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
    /// `set follow-fork child`: stop in the processes that `$( )`, `|`, subshell and `&` start.
    follow_child: bool = false,
    /// The process this state belongs to; a forked child sees another.
    pid: i32 = 0,
    /// The first process, whose prompt carries no pid.
    root_pid: i32 = 0,
    /// A line of the commands that may not be given in a crash dump being browsed.
    read_only: bool = false,
    /// There is no debugging, only the keeping of what a crash dump needs: Ctrl-C is not for it.
    recording_only: bool = false,
    /// `--dump-on-error=FILE`.
    dump_path: ?[]const u8 = null,
    /// What the stop in progress has to say besides where it is (a watch, a failed condition).
    stop_note: []const u8 = "",
    stop_watch: ?*Watch = null,
    displays: std.ArrayList(Display) = .empty,
    next_display: u32 = 1,
    /// How many `watch`es there are.
    watches: u32 = 0,
    /// `until LINE`: the place it stops at.
    until_bp: ?*Breakpoint = null,
    /// The text of the command being done, for the machine-readable replies.
    command: []const u8 = "",
    /// A reply of its own has been written for this command.
    replied: bool = false,
    /// What a crash dump says went wrong, and its error code.
    dump_error: []const u8 = "",
    dump_code: []const u8 = "",

    pub fn lineOf(d: *Debugger, span: Span) u32 {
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
        if (dap.active and !ip.in_child) dap.tick(d, ip);
        const depth = ip.frames.items.len;
        const place: Place = .{ .file = s.span.file, .line = d.lineOf(s.span) };
        // Coming to a line, as opposed to moving along it.
        const arrived = depth >= d.levels.items.len or blk: {
            const old = d.levels.items[depth];
            break :blk old.env == null or old.span.file != place.file or d.lineOf(old.span) != place.line or s.span.start <= old.span.start;
        };
        d.record(depth, env, s.span);

        if (ip.in_child) {
            if (!d.follow_child and !dap.childSessions()) return d.childPasses(ip, place, arrived and d.anyBreakpointAt(place));
            d.forked(ip);
        }

        var why: ?Why = null;
        d.stop_note = "";
        d.stop_watch = null;
        if (d.watches > 0) {
            if (d.checkWatches(ip)) |w| {
                d.stop_watch = w;
                why = .watch;
            }
        }
        const hit: ?*Breakpoint = if (arrived) d.breakpointHit(ip, place, env) else null;
        if (d.interrupted) {
            why = .interrupt;
        } else if (why == null and hit != null) {
            why = .breakpoint;
        } else if (why == null and hit == null and d.stepped(ip, place, s.span.start, depth)) {
            if (d.count > 1) {
                d.count -= 1;
                d.origin = originOf(ip, place, s.span.start, depth);
            } else why = .step;
        }
        const reason = why orelse return;
        try d.stop(ip, reason, if (reason == .breakpoint) hit else null);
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
            .until_ => blk: {
                if (depth < o.depth) break :blk true;
                if (depth != o.depth or callAt(ip.frames.items, depth) != o.call) break :blk false;
                // `until LINE` stops there; `until` goes on while a loop turns back.
                if (d.until_bp) |b| break :blk matches(b, place);
                break :blk place.file != o.place.file or place.line > o.place.line;
            },
        };
    }

    fn matches(b: *const Breakpoint, place: Place) bool {
        for (b.places.items) |p| {
            if (p.file == place.file and p.line == place.line) return true;
        }
        return false;
    }

    fn anyBreakpointAt(d: *Debugger, place: Place) bool {
        for (d.breakpoints.items) |b| if (matches(b, place)) return true;
        return false;
    }

    /// The breakpoint to stop at here: one whose condition holds. A trace point
    /// (`do`) shows its value and goes on. A condition that fails stops, with
    /// the reason in `stop_note`: a breakpoint that silently never fires is worse.
    fn breakpointHit(d: *Debugger, ip: *Interp, place: Place, env: *Env) ?*Breakpoint {
        var found: ?*Breakpoint = null;
        for (d.breakpoints.items) |b| {
            if (!matches(b, place)) continue;
            switch (d.condition(ip, b, env)) {
                .no => continue,
                .yes => {},
                .failed => |message| {
                    b.hits += 1;
                    d.stop_note = message;
                    return b;
                },
            }
            b.hits += 1;
            if (b.action) |action| {
                d.trace(ip, b, place, action, env);
                continue;
            }
            if (found == null) found = b;
        }
        return found;
    }

    const Condition = union(enum) { yes, no, failed: []const u8 };

    fn condition(d: *Debugger, ip: *Interp, b: *const Breakpoint, env: *Env) Condition {
        const text = b.cond orelse return .yes;
        switch (d.evaluate(ip, env, text)) {
            .failed => |m| return .{ .failed = mem.print("The condition of breakpoint {d}, `{s}`, failed: {s}\nThe script stopped there so that you can see why. Fix it with: d {d}, then b again.", .{ b.number, text, m, b.number }) },
            .ok => |v| {
                if (v != .bool_) return .{ .failed = mem.print("The condition of breakpoint {d}, `{s}`, is a {s}, not true or false.\nThe script stopped there so that you can see why. Fix it with: d {d}, then b again.", .{ b.number, text, v.typeName(), b.number }) };
                return if (v.bool_) .yes else .no;
            },
        }
    }

    /// A trace point: say where and what the expression is, and go on.
    fn trace(d: *Debugger, ip: *Interp, b: *const Breakpoint, place: Place, action: []const u8, env: *Env) void {
        var shown: std.ArrayList(u8) = .empty;
        var fields: ?Value = null;
        switch (d.evaluate(ip, env, action)) {
            .ok => |v| {
                describe(&shown, v, 0);
                fields = v;
            },
            .failed => |m| shown.print(mem.gpa, "<error: {s}>", .{m}) catch {},
        }
        if (dap.active) {
            const message = switch (fields orelse .null_) {
                .str => |text| text,
                else => shown.items,
            };
            return dap.logpoint(source.get(place.file).name, place.line, message);
        }
        if (json_mode) {
            const m = Value.newMap();
            m.put("event", Value.newStr("trace"));
            m.put("breakpoint", .{ .int = b.number });
            m.put("file", Value.newStr(source.get(place.file).name));
            m.put("line", .{ .int = place.line });
            m.put("expression", Value.newStr(action));
            m.put("value", if (fields) |v| jsonOf(v, 0) else .null_);
            m.put("text", Value.newStr(shown.items));
            return event(m);
        }
        var line: std.ArrayList(u8) = .empty;
        line.print(mem.gpa, "Trace {d}, ", .{b.number}) catch {};
        source.printable(&line, source.get(place.file).name, false);
        line.print(mem.gpa, ":{d}: ", .{place.line}) catch {};
        source.printable(&line, action, false);
        line.appendSlice(mem.gpa, " = ") catch {};
        source.printable(&line, shown.items, false);
        line.append(mem.gpa, '\n') catch {};
        emitText(line.items);
    }

    /// Look at the watched variables. The one that changed, if any.
    fn checkWatches(d: *Debugger, ip: *Interp) ?*Watch {
        var found: ?*Watch = null;
        var i: usize = 0;
        while (i < d.breakpoints.items.len) {
            const b = d.breakpoints.items[i];
            const w = b.watch orelse {
                i += 1;
                continue;
            };
            const alive = w.depth == 0 or (ip.frames.items.len >= w.depth and callAt(ip.frames.items, w.depth) == w.call);
            if (!alive) {
                _ = d.breakpoints.orderedRemove(i);
                d.watches -= 1;
                if (found == null) {
                    w.gone = true;
                    found = w;
                    d.stop_note = mem.print("Watchpoint {d} ({s}) deleted: the call it watched has ended.\n", .{ b.number, w.name });
                }
                continue;
            }
            i += 1;
            const slot = w.env.lookup(w.name) orelse continue;
            var buf: std.ArrayList(u8) = .empty;
            describe(&buf, slot.value, 0);
            if (std.mem.eql(u8, buf.items, w.value)) continue;
            w.prev = w.value;
            w.value = buf.items;
            b.hits += 1;
            if (found == null) {
                found = w;
                d.stop_note = mem.print("Watchpoint {d}: {s}\nOld value = {s}\nNew value = {s}\n", .{ b.number, w.name, w.prev, w.value });
            }
        }
        return found;
    }

    /// The first statement of a forked child that the debugger follows.
    fn forked(d: *Debugger, ip: *const Interp) void {
        const me = sys.getpid();
        if (me == d.pid) return;
        d.pid = me;
        // `next` and `finish` were about the parent's line; the child stops at its own breakpoints.
        if (d.mode != .step) d.mode = .run;
        d.count = 1;
        d.interrupted = false;
        d.until_bp = null;
        // Ctrl-C must end the child, as it would without a debugger.
        if (d.full and !ip.traps.contains(@intCast(@backingInt(linux.SIG.INT)))) signals.set(.INT, .default);
    }

    /// A forked child shares the terminal with its parent, so it never reads
    /// it; say why nothing stopped.
    fn childPasses(d: *Debugger, ip: *Interp, place: Place, hit: bool) void {
        // Ctrl-C must end the child, as it would without a debugger.
        if (d.full and !ip.traps.contains(@intCast(@backingInt(linux.SIG.INT)))) signals.set(.INT, .default);
        if (d.child_noted or !(hit or d.mode == .step)) return;
        d.child_noted = true;
        tell(mem.print("dksh: not stopping at {s}:{d}: it runs in a separate process ($( ), a `|` step, subshell or &); set follow-fork child stops there\n", .{ source.get(place.file).name, place.line }));
    }

    /// Ctrl-C while the script runs.
    pub fn interrupt(d: *Debugger, ip: *Interp) void {
        if (ip.in_child) sys.exit(130);
        if (d.recording_only) return;
        d.interrupted = true;
    }

    /// An error is being raised: keep what it could be looked at with.
    pub fn failing(d: *Debugger, stack: []const source.Frame) void {
        if (d.busy or !(d.full or d.dump_path != null)) return;
        d.failed_levels = mem.gpa.dupe(Level, d.levels.items) catch return;
        d.failed_stack = stack;
    }

    /// The script is ending on an error nothing caught.
    pub fn postMortem(d: *Debugger, ip: *Interp) void {
        if (d.busy or ip.in_child or !(d.full or d.dump_path != null)) return;
        const err = ip.err;
        const mine = d.failed_stack.ptr == err.stack.ptr and d.failed_stack.len == err.stack.len;
        const from = if (mine) d.failed_levels else d.levels.items;
        const levels = mem.gpa.alloc(Level, err.stack.len + 1) catch return;
        for (levels, 0..) |*l, i| l.* = if (i < from.len) from[i] else .{};
        levels[err.stack.len].span = err.span;
        var view: View = .{ .frames = err.stack, .levels = levels, .post_mortem = true };
        d.dump_error = err.message;
        d.dump_code = if (err.code) |c| hints.codeText(c) else "";
        if (d.dump_path) |path| d.writeDump(ip, &view, path);
        if (!d.full) return;
        if (dap.active and !dap.stop_on_error) return;
        _ = d.session(ip, &view, .failed, null) catch {};
    }

    fn stop(d: *Debugger, ip: *Interp, why: Why, hit: ?*Breakpoint) Error!void {
        const depth = ip.frames.items.len;
        // A step that stays in the same call prints only the line.
        const same = why == .step and depth == d.origin.depth and callAt(ip.frames.items, depth) == d.origin.call;
        d.interrupted = false;
        d.mode = .run;
        d.count = 1;
        d.until_bp = null;
        if (hit) |b| if (b.temp) d.remove(b);
        var view: View = .{
            .frames = mem.gpa.dupe(source.Frame, ip.frames.items) catch @panic("out of memory"),
            .levels = mem.gpa.dupe(Level, d.levels.items) catch @panic("out of memory"),
        };
        _ = try d.session(ip, &view, if (same) null else why, hit);
    }

    pub fn remove(d: *Debugger, b: *Breakpoint) void {
        for (d.breakpoints.items, 0..) |x, i| {
            if (x == b) {
                _ = d.breakpoints.orderedRemove(i);
                if (b.watch != null) d.watches -= 1;
                return;
            }
        }
    }

    // ------------------------------------------------------------ session

    /// Read and do commands until one lets the script go on.
    fn session(d: *Debugger, ip: *Interp, view: *View, why: ?Why, hit: ?*Breakpoint) Error!void {
        if (dap.active) return dap.session(d, ip, view, why, hit);
        var term: Terminal = .{};
        if (batch == null and !term.take()) {
            if (d.pid != d.root_pid) sys.write(2, mem.print("dksh: [pid {d}] not stopping: this process is not in the foreground of the terminal (a & job?)\n", .{d.pid}));
            return;
        }
        defer term.give();
        in_session = true;
        defer in_session = false;
        const interactive = ip.interactive;
        const trace_on = ip.trace;
        ip.interactive = false;
        ip.trace = false;
        defer {
            ip.interactive = interactive;
            ip.trace = trace_on;
        }
        reply.clearRetainingCapacity();
        captured = if (json_mode) &reply else null;
        defer {
            d.flushReply();
            captured = null;
            d.stop_note = "";
            d.stop_watch = null;
        }

        d.list_next = 0;
        d.reportStop(ip, view, why, hit);

        while (true) {
            d.flushReply();
            if (batch == null) {
                if (json_mode) {
                    // Whoever drives the debugger through a terminal knows it is ready for a command.
                    const m = Value.newMap();
                    m.put("event", Value.newStr("prompt"));
                    event(m);
                } else put(d.prompt());
            }
            var line = nextCommand() orelse {
                if (batch == null and was_interrupted) {
                    put("\nQuit\n");
                    continue;
                }
                if (batch != null) {
                    d.note("The commands given with --ex are used up: the script is stopped here.\n");
                } else put("\n");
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
            if (batch != null and !json_mode) out("{s}{s}\n", .{ d.prompt(), line });
            d.command = line;
            d.replied = false;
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
            } else if (is(word, &.{ "u", "until" })) {
                if (view.post_mortem) {
                    out("The script has ended; there is nothing to run. c or q leaves.\n", .{});
                    continue;
                }
                if (!d.setUntil(view, rest)) continue;
                d.mode = .until_;
                d.count = 1;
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
                } else d.choose(ip, view, rest);
            } else if (is(word, &.{ "up", "down" })) {
                const n = if (rest.len == 0) 1 else std.fmt.parseInt(usize, rest, 10) catch 1;
                const to = if (word[0] == 'u') view.selected + n else view.selected -| n;
                if (to > view.frames.len or to == view.selected) {
                    out("There is no frame {s} here.\n", .{word});
                    continue;
                }
                view.selected = to;
                d.showFrame(ip, view, false);
            } else if (is(word, &.{ "p", "print" })) {
                d.print(ip, view, rest);
            } else if (is(word, &.{ "b", "break" })) {
                d.addBreakpoint(view, rest, false);
            } else if (is(word, &.{ "tb", "tbreak" })) {
                d.addBreakpoint(view, rest, true);
            } else if (is(word, &.{"watch"})) {
                d.addWatch(ip, view, rest);
            } else if (is(word, &.{"display"})) {
                d.addDisplay(ip, view, rest);
            } else if (is(word, &.{"undisplay"})) {
                d.undisplay(rest);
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
                } else if (is(rest, &.{ "b", "break", "breakpoints", "watch", "watchpoints" })) {
                    d.listBreakpoints();
                } else if (is(rest, &.{"display"})) {
                    d.listDisplays();
                } else out("info locals, info breakpoints, or info display\n", .{});
            } else if (is(word, &.{ "l", "list" })) {
                d.list(view, rest);
            } else if (is(word, &.{"set"})) {
                d.setOption(rest);
            } else if (is(word, &.{"shell"})) {
                if (d.read_only) {
                    out("A crash dump is only looked at: shell runs nothing here.\n", .{});
                    continue;
                }
                d.shell(ip, view, rest);
            } else if (is(word, &.{ "h", "help" })) {
                put(help_text);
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
    pub fn quit(d: *Debugger, view: *const View, term: *Terminal, interactive: bool) Error!void {
        if (view.post_mortem) return;
        if (interactive) {
            d.aborting = true;
            return error.Exit;
        }
        d.flushReply();
        if (json_mode) {
            const m = Value.newMap();
            m.put("event", Value.newStr("exit"));
            m.put("status", .{ .int = 1 });
            m.put("reason", Value.newStr("quit"));
            m.put("pid", .{ .int = d.pid });
            event(m);
        }
        term.give();
        sys.exit(1);
    }

    fn prompt(d: *const Debugger) []const u8 {
        if (d.pid != d.root_pid) return mem.print("(dksh pid {d}) ", .{d.pid});
        return "(dksh) ";
    }

    /// A line for the person or program at the other end, outside a command's reply.
    fn note(d: *const Debugger, text: []const u8) void {
        _ = d;
        tell(text);
    }

    /// What a stop says: where, why, and what is on show.
    fn reportStop(d: *Debugger, ip: *Interp, view: *View, why: ?Why, hit: ?*Breakpoint) void {
        if (json_mode) {
            event(d.stopEvent(ip, view, "stop", why, hit));
            return;
        }
        if (d.pid != d.root_pid) out("[process {d}, started by the script]\n", .{d.pid});
        if (why) |w| {
            switch (w) {
                .step => {},
                .breakpoint => out("\n{s} {d}, ", .{ if (hit.?.temp) "Temporary breakpoint" else "Breakpoint", hit.?.number }),
                .call => out("\ndebug.breakpoint(): ", .{}),
                .interrupt => out("\nInterrupted: ", .{}),
                .watch => out("\n{s}", .{d.stop_note}),
                .failed => {
                    if (d.dump_error.len > 0) {
                        out("\nerror: ", .{});
                        clean(d.dump_error);
                        out("\n", .{});
                    }
                    if (d.read_only) {
                        out("This is a crash dump: it is only looked at. bt, frame, up, down, p, info locals and list work; c or q leaves.\n", .{});
                    } else out("\nThe script stopped on this error. Look around with bt, p and frame; c or q leaves.\n", .{});
                },
            }
            d.where(view);
        }
        if (d.stop_note.len > 0 and (why == null or why.? == .breakpoint or why.? == .step)) {
            put(d.stop_note);
            put("\n");
        }
        d.sourceLine(view);
        d.showDisplays(ip, view);
    }

    /// `until [LINE]`: false when LINE does not name code.
    fn setUntil(d: *Debugger, view: *const View, rest: []const u8) bool {
        d.until_bp = null;
        if (rest.len == 0) return true;
        const line = std.fmt.parseInt(u32, rest, 10) catch {
            out("until takes a line number, such as: until 40; alone it runs on past the end of a loop.\n", .{});
            return false;
        };
        const level = levelOf(view, view.selected);
        const b = mem.gpa.create(Breakpoint) catch @panic("out of memory");
        b.* = .{ .number = 0, .spec = rest, .file = source.get(level.span.file).name, .line = line };
        for (d.files.items) |f| resolve(b, f);
        if (b.places.items.len == 0) {
            out("There is no code at or after line {d} of this file.\n", .{line});
            return false;
        }
        d.until_bp = b;
        return true;
    }

    /// `set follow-fork child|parent`.
    fn setOption(d: *Debugger, rest: []const u8) void {
        var it = std.mem.tokenizeAny(u8, rest, " \t");
        const name = it.next() orelse {
            out("follow-fork {s}\n", .{if (d.follow_child) "child" else "parent"});
            return;
        };
        if (!std.mem.eql(u8, name, "follow-fork")) {
            out("set follow-fork child|parent is the only setting.\n", .{});
            return;
        }
        const v = it.next() orelse {
            out("follow-fork is {s}. set follow-fork child stops in the processes that $( ), `|`, subshell and & start; parent (the default) does not.\n", .{if (d.follow_child) "child" else "parent"});
            return;
        };
        if (std.mem.eql(u8, v, "child")) {
            d.follow_child = true;
        } else if (std.mem.eql(u8, v, "parent")) {
            d.follow_child = false;
        } else {
            out("follow-fork is child or parent, not {s}.\n", .{v});
            return;
        }
        out("follow-fork {s}\n", .{v});
    }

    pub fn originIn(d: *Debugger, view: *const View, selected: usize) Origin {
        const depth = view.frames.len - selected;
        const level = levelOf(view, selected);
        return .{
            .place = .{ .file = level.span.file, .line = d.lineOf(level.span) },
            .start = level.span.start,
            .depth = depth,
            .call = callAt(view.frames, depth),
        };
    }

    pub fn levelOf(view: *const View, selected: usize) Level {
        const depth = view.frames.len - selected;
        if (depth < view.levels.len and view.levels[depth].env != null) return view.levels[depth];
        // Not recorded: the debugger started inside this call.
        var level: Level = if (depth < view.levels.len) view.levels[depth] else .{};
        if (level.span.end == 0 and depth < view.frames.len) level.span = view.frames[depth].call;
        return level;
    }

    pub fn nameOf(view: *const View, selected: usize) []const u8 {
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
        if (json_mode) {
            const m = Value.newMap();
            m.put("event", Value.newStr("backtrace"));
            m.put("selected", .{ .int = @intCast(view.selected) });
            m.put("frames", .{ .array = d.framesValue(view) });
            d.replied = true;
            return event(m);
        }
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

    fn choose(d: *Debugger, ip: *Interp, view: *View, rest_in: []const u8) void {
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
        d.showFrame(ip, view, true);
    }

    /// The chosen call: where it is and its line.
    fn showFrame(d: *Debugger, ip: *Interp, view: *View, numbered: bool) void {
        if (json_mode) {
            d.replied = true;
            return event(d.stopEvent(ip, view, "frame", null, null));
        }
        if (numbered) out("#{d} ", .{view.selected});
        d.where(view);
        d.sourceLine(view);
    }

    pub fn envOf(ip: *Interp, view: *const View) *Env {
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

    pub const Eval = union(enum) { ok: Value, failed: []const u8 };

    fn failureText(ip: *const Interp, err: Error) []const u8 {
        return switch (err) {
            error.Raise => mem.dupe(ip.err.message),
            error.Exit => "exit does nothing here; q ends the script",
            else => "break, continue and return do nothing here",
        };
    }

    /// The problem with `text` as one expression, or null.
    pub fn parseProblem(text: []const u8) ?[]const u8 {
        var p = parserFor(Env.create(null), mem.dupe(text));
        _ = p.parseExpr() catch return mem.dupe(parser.diag.message);
        if (std.mem.trim(u8, p.src[p.pos..], " \t\n").len != 0) return "it is more than one expression";
        return null;
    }

    /// Evaluate one expression for the debugger, in `env`, without stopping and without
    /// disturbing the script's own error or loop state.
    pub fn evaluate(d: *Debugger, ip: *Interp, env: *Env, text_in: []const u8) Eval {
        const text = mem.dupe(text_in);
        const saved = ip.saveFlow();
        const was_busy = d.busy;
        d.busy = true;
        defer {
            d.busy = was_busy;
            ip.restoreFlow(saved);
        }
        var p = parserFor(env, text);
        const expr = p.parseExpr() catch return .{ .failed = mem.print("`{s}` does not parse: {s}", .{ text_in, parser.diag.message }) };
        if (std.mem.trim(u8, p.src[p.pos..], " \t\n").len != 0) return .{ .failed = mem.print("`{s}` is more than one expression", .{text_in}) };
        const v = ip.eval(expr, env) catch |err| return .{ .failed = failureText(ip, err) };
        return .{ .ok = v };
    }

    pub fn print(d: *Debugger, ip: *Interp, view: *const View, text_in: []const u8) void {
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
        const why_not = if (expr == null) mem.dupe(parser.diag.message) else "";
        if (expr) |e| {
            if (std.mem.trim(u8, p.src[p.pos..], " \t\n").len == 0) {
                const v = ip.eval(e, env) catch |err| return failed(ip, err);
                return d.report(ip, text_in, v);
            }
        }
        // Not just an expression: an assignment, perhaps.
        var q = parserFor(env, text);
        const stmts = q.parseProgram() catch |err| return interp.reportParse(err);
        if (stmts.len != 1 or stmts[0].kind != .assign) {
            if (why_not.len > 0) {
                out("`{s}` does not parse as an expression: {s}\n", .{ text_in, why_not });
            } else out("p takes an expression or an assignment; use shell for commands.\n", .{});
            return;
        }
        if (d.read_only) {
            out("A crash dump is only looked at: p cannot change a variable here.\n", .{});
            return;
        }
        ip.execStmt(&stmts[0], env) catch |err| return failed(ip, err);
        const v = ip.eval(stmts[0].kind.assign.target, env) catch |err| return failed(ip, err);
        d.report(ip, text_in, v);
    }

    /// A value `p` has computed.
    fn report(d: *Debugger, ip: *Interp, text: []const u8, v: Value) void {
        if (json_mode) {
            const m = Value.newMap();
            m.put("event", Value.newStr("value"));
            m.put("expression", Value.newStr(text));
            m.put("type", Value.newStr(v.typeName()));
            m.put("value", jsonOf(v, 0));
            var buf: std.ArrayList(u8) = .empty;
            describe(&buf, v, 0);
            m.put("text", Value.newStr(buf.items));
            d.replied = true;
            return event(m);
        }
        showPretty(ip, v);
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

    pub const Local = struct { name: []const u8, value: Value };

    /// The variables of the call whose scope is `env`.
    pub fn collectLocals(ip: *Interp, env: *Env) []const Local {
        var found: std.ArrayList(Local) = .empty;
        // The outermost scope of the script or of a module.
        const top = env == ip.globals or env.parent == ip.base;
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        var scope: ?*Env = env;
        while (scope) |sc| : (scope = sc.parent) {
            // Inside a function, the file's own names are not locals.
            if (sc == ip.base or (!top and (sc == ip.globals or sc.parent == ip.base))) break;
            for (sc.entries()) |entry| {
                if (std.mem.startsWith(u8, entry.name, "__") or seen.contains(entry.name)) continue;
                seen.put(mem.gpa, entry.name, {}) catch break;
                // At the top level, the definitions are not variables.
                if (top) switch (entry.slot.value) {
                    .func, .class, .native, .group, .enum_type => continue,
                    else => {},
                };
                found.append(mem.gpa, .{ .name = entry.name, .value = entry.slot.value }) catch break;
            }
            if (top) break;
        }
        return found.items;
    }

    fn locals(d: *Debugger, ip: *Interp, view: *const View) void {
        const vars = collectLocals(ip, envOf(ip, view));
        if (json_mode) {
            const m = Value.newMap();
            m.put("event", Value.newStr("locals"));
            m.put("locals", .{ .array = localsValue(vars) });
            d.replied = true;
            return event(m);
        }
        for (vars) |l| {
            clean(l.name);
            out(" = ", .{});
            show(l.value);
        }
        if (vars.len == 0) out("No locals.\n", .{});
    }

    // ------------------------------------------------------ breakpoints

    /// `b WHERE [if CONDITION] [do EXPRESSION]`, and `tbreak`.
    fn addBreakpoint(d: *Debugger, view: *const View, spec_in: []const u8, temp: bool) void {
        const level = levelOf(view, view.selected);
        var loc = std.mem.trim(u8, spec_in, " \t");
        var cond: ?[]const u8 = null;
        var action: ?[]const u8 = null;
        if (std.mem.indexOfAny(u8, loc, " \t")) |at| {
            var tail = std.mem.trim(u8, loc[at..], " \t");
            loc = loc[0..at];
            if (std.mem.startsWith(u8, tail, "if ") or std.mem.eql(u8, tail, "if")) {
                tail = std.mem.trim(u8, tail[2..], " \t");
                if (std.mem.indexOf(u8, tail, " do ")) |k| {
                    action = std.mem.trim(u8, tail[k + 4 ..], " \t");
                    tail = std.mem.trim(u8, tail[0..k], " \t");
                }
                cond = tail;
            } else if (std.mem.startsWith(u8, tail, "do ") or std.mem.eql(u8, tail, "do")) {
                action = std.mem.trim(u8, tail[2..], " \t");
            } else {
                out("After the place, b takes `if CONDITION` and `do EXPRESSION`, such as: b total if len(numbers) == 0, or b 12 do x. Not: ", .{});
                clean(tail);
                out("\n", .{});
                return;
            }
            if (cond != null and cond.?.len == 0) {
                out("if needs a condition, such as: b total if len(numbers) == 0\n", .{});
                return;
            }
            if (action != null and action.?.len == 0) {
                out("do needs an expression to show, such as: b 12 do x\n", .{});
                return;
            }
            if (cond) |c| if (parseProblem(c)) |m| {
                out("The condition `{s}` does not work as an expression: {s}\n", .{ c, m });
                return;
            };
            if (action) |a| if (parseProblem(a)) |m| {
                out("The expression `{s}` after do does not work: {s}\n", .{ a, m });
                return;
            };
        }
        var spec: []const u8 = undefined;
        if (loc.len == 0) {
            spec = mem.print("{d}", .{d.lineOf(level.span)});
        } else spec = mem.dupe(loc);
        const b = mem.gpa.create(Breakpoint) catch @panic("out of memory");
        b.* = .{ .number = d.next_number, .spec = spec, .cond = if (cond) |c| mem.dupe(c) else null, .action = if (action) |a| mem.dupe(a) else null, .temp = temp };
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
        if (json_mode) {
            d.replied = true;
            return event(breakpointValue(b, "breakpoint"));
        }
        const kind: []const u8 = if (temp) "Temporary breakpoint" else "Breakpoint";
        if (b.places.items.len == 0) {
            out("{s} {d} (", .{ kind, b.number });
            clean(spec);
            out(") is pending: no code loaded so far matches it.\n", .{});
            return;
        }
        for (b.places.items) |p| {
            out("{s} {d} at ", .{ kind, b.number });
            clean(source.get(p.file).name);
            out(":{d}", .{p.line});
            if (b.cond) |c| {
                out(" if ", .{});
                clean(c);
            }
            if (b.action) |a| {
                out(" do ", .{});
                clean(a);
            }
            out("\n", .{});
        }
    }

    /// A breakpoint for the editor protocol: nothing is said about it. `bad` is why it cannot be set.
    pub const Made = union(enum) { ok: *Breakpoint, bad: []const u8 };

    pub fn plainBreakpoint(d: *Debugger, file: ?[]const u8, line: u32, name: ?[]const u8, cond: ?[]const u8, action: ?[]const u8) Made {
        if (cond) |c| if (parseProblem(c)) |m| return .{ .bad = mem.print("The condition `{s}` does not work as an expression: {s}", .{ c, m }) };
        if (action) |a| if (parseProblem(a)) |m| return .{ .bad = mem.print("The log message does not work: {s}", .{m}) };
        const spec = if (name) |n| mem.dupe(n) else mem.print("{s}:{d}", .{ file.?, line });
        const b = mem.gpa.create(Breakpoint) catch @panic("out of memory");
        b.* = .{ .number = d.next_number, .spec = spec, .cond = if (cond) |c| mem.dupe(c) else null, .action = if (action) |a| mem.dupe(a) else null };
        if (name) |n| b.name = mem.dupe(n) else {
            b.file = mem.dupe(file.?);
            b.line = line;
        }
        for (d.files.items) |f| resolve(b, f);
        d.next_number += 1;
        d.breakpoints.append(mem.gpa, b) catch @panic("out of memory");
        return .{ .ok = b };
    }

    /// Whether a loaded file is the one the breakpoint names.
    pub fn knowsFile(d: *const Debugger, b: *const Breakpoint) bool {
        const spec = b.file orelse return true;
        for (d.files.items) |f| if (fileMatches(source.get(f.id).name, spec)) return true;
        return false;
    }

    /// `target = rhs`, done in `env`, for an editor that changes a variable. The new value, or why not.
    pub fn assignTo(d: *Debugger, ip: *Interp, env: *Env, target: []const u8, rhs: []const u8) Eval {
        const text = mem.print("{s} = {s}", .{ target, rhs });
        const saved = ip.saveFlow();
        const was_busy = d.busy;
        d.busy = true;
        defer {
            d.busy = was_busy;
            ip.restoreFlow(saved);
        }
        var q = parserFor(env, text);
        const stmts = q.parseProgram() catch return .{ .failed = mem.print("`{s}` does not parse: {s}", .{ text, parser.diag.message }) };
        if (stmts.len != 1 or stmts[0].kind != .assign) return .{ .failed = mem.print("`{s}` is not an assignment", .{text}) };
        ip.execStmt(&stmts[0], env) catch |err| return .{ .failed = failureText(ip, err) };
        const v = ip.eval(stmts[0].kind.assign.target, env) catch |err| return .{ .failed = failureText(ip, err) };
        return .{ .ok = v };
    }

    pub const Watched = union(enum) { ok: *Breakpoint, empty, expression, missing };

    /// A watch on the variable `name` as frame `k` of `view` sees it. Says nothing; the callers do.
    pub fn watchIn(d: *Debugger, ip: *Interp, view: *View, k: usize, name: []const u8) Watched {
        if (name.len == 0) return .empty;
        for (name) |c| {
            if (!(std.ascii.isAlphanumeric(c) or c == '_')) return .expression;
        }
        const was = view.selected;
        view.selected = k;
        defer view.selected = was;
        const env = envOf(ip, view);
        var scope: ?*Env = env;
        while (scope) |sc| : (scope = sc.parent) {
            if (sc.local(name) != null) break;
        }
        const holder = scope orelse return .missing;
        const file_level = holder == ip.globals or holder.parent == ip.base;
        const depth: usize = if (file_level) 0 else view.frames.len - view.selected;
        var buf: std.ArrayList(u8) = .empty;
        describe(&buf, holder.local(name).?.value, 0);
        const w = mem.gpa.create(Watch) catch @panic("out of memory");
        w.* = .{ .name = mem.dupe(name), .env = holder, .depth = depth, .call = callAt(view.frames, depth), .value = buf.items };
        const b = mem.gpa.create(Breakpoint) catch @panic("out of memory");
        b.* = .{ .number = d.next_number, .spec = mem.print("watch {s}", .{name}), .watch = w };
        d.next_number += 1;
        d.watches += 1;
        d.breakpoints.append(mem.gpa, b) catch @panic("out of memory");
        return .{ .ok = b };
    }

    /// `watch NAME`.
    fn addWatch(d: *Debugger, ip: *Interp, view: *View, rest: []const u8) void {
        switch (d.watchIn(ip, view, view.selected, rest)) {
            .empty => out("watch takes the name of a variable, such as: watch sum\n", .{}),
            .expression => {
                out("watch takes the name of a variable, not an expression: ", .{});
                clean(rest);
                out("\nTo stop when an expression becomes true, use b WHERE if CONDITION.\n", .{});
            },
            .missing => out("There is no variable called {s} here: info locals lists the ones this call has. watch needs one that exists already.\n", .{rest}),
            .ok => |b| {
                if (json_mode) {
                    d.replied = true;
                    return event(breakpointValue(b, "watchpoint"));
                }
                out("Watchpoint {d}: {s}\n", .{ b.number, b.watch.?.name });
            },
        }
    }

    fn addDisplay(d: *Debugger, ip: *Interp, view: *const View, rest: []const u8) void {
        if (rest.len == 0) return d.showDisplays(ip, view);
        const env = levelOf(view, view.selected).env orelse ip.globals;
        switch (d.evaluate(ip, env, rest)) {
            .failed => |m| {
                out("display: {s}\n", .{m});
                return;
            },
            .ok => {},
        }
        const n = d.next_display;
        d.next_display += 1;
        d.displays.append(mem.gpa, .{ .number = n, .text = mem.dupe(rest) }) catch @panic("out of memory");
        if (!json_mode) d.showOne(ip, env, d.displays.items[d.displays.items.len - 1]);
    }

    fn showOne(d: *Debugger, ip: *Interp, env: *Env, disp: Display) void {
        out("{d}: ", .{disp.number});
        clean(disp.text);
        out(" = ", .{});
        switch (d.evaluate(ip, env, disp.text)) {
            .ok => |v| show(v),
            .failed => |m| {
                out("<error: ", .{});
                clean(m);
                out(">\n", .{});
            },
        }
    }

    fn showDisplays(d: *Debugger, ip: *Interp, view: *const View) void {
        if (json_mode) return;
        const env = levelOf(view, view.selected).env orelse ip.globals;
        for (d.displays.items) |disp| d.showOne(ip, env, disp);
    }

    fn undisplay(d: *Debugger, rest: []const u8) void {
        if (rest.len == 0) {
            d.displays.clearRetainingCapacity();
            out("All displays deleted.\n", .{});
            return;
        }
        const n = std.fmt.parseInt(u32, rest, 10) catch 0;
        for (d.displays.items, 0..) |x, i| {
            if (x.number == n) {
                _ = d.displays.orderedRemove(i);
                return;
            }
        }
        out("No such display; info display lists them.\n", .{});
    }

    fn listDisplays(d: *Debugger) void {
        if (d.displays.items.len == 0) {
            out("No displays. display EXPR shows an expression at every stop.\n", .{});
            return;
        }
        for (d.displays.items) |x| {
            out("{d}: ", .{x.number});
            clean(x.text);
            out("\n", .{});
        }
    }

    pub fn fileMatches(name: []const u8, spec: []const u8) bool {
        if (std.mem.eql(u8, name, spec)) return true;
        if (name.len > spec.len and std.mem.endsWith(u8, name, spec) and name[name.len - spec.len - 1] == '/') return true;
        // An editor names a file by its whole path; the script may have been started by a shorter one.
        return spec.len > name.len and std.mem.endsWith(u8, spec, name) and spec[spec.len - name.len - 1] == '/';
    }

    /// Add the places in `f` that `b` means.
    pub fn resolve(b: *Breakpoint, f: Loaded) void {
        if (b.name) |name| {
            for (f.functions) |fun| {
                const full = std.mem.eql(u8, name, fun.name) or (fun.class.len > 0 and
                    name.len == fun.class.len + 1 + fun.name.len and std.mem.startsWith(u8, name, fun.class) and
                    name[fun.class.len] == '.' and std.mem.endsWith(u8, name, fun.name));
                if (full) addPlace(b, .{ .file = f.id, .line = fun.line });
            }
        } else if (b.file != null and fileMatches(source.get(f.id).name, b.file.?)) {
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
            d.watches = 0;
            out("All breakpoints deleted.\n", .{});
            return;
        }
        const n = std.fmt.parseInt(u32, rest, 10) catch 0;
        for (d.breakpoints.items) |b| {
            if (b.number == n) return d.remove(b);
        }
        out("No such breakpoint; info breakpoints lists them.\n", .{});
    }

    fn listBreakpoints(d: *Debugger) void {
        if (json_mode) {
            const m = Value.newMap();
            m.put("event", Value.newStr("breakpoints"));
            const arr = Value.newArray();
            for (d.breakpoints.items) |b| arr.items.append(mem.gpa, .{ .map = breakpointValue(b, "breakpoint") }) catch {};
            m.put("breakpoints", .{ .array = arr });
            d.replied = true;
            return event(m);
        }
        if (d.breakpoints.items.len == 0) {
            out("No breakpoints.\n", .{});
            return;
        }
        for (d.breakpoints.items) |b| {
            out("{d:<3} ", .{b.number});
            clean(b.spec);
            if (b.temp) out("  (temporary)", .{});
            if (b.cond) |c| {
                out("  if ", .{});
                clean(c);
            }
            if (b.action) |a| {
                out("  do ", .{});
                clean(a);
            }
            if (b.watch == null and b.places.items.len == 0) out("  (pending)", .{});
            for (b.places.items) |p| {
                out("  ", .{});
                clean(source.get(p.file).name);
                out(":{d}", .{p.line});
            }
            if (b.hits > 0) out("  (hit {d} time{s})", .{ b.hits, if (b.hits == 1) "" else "s" });
            out("\n", .{});
        }
    }

    // ------------------------------------------------- machine-readable replies

    fn whyName(why: ?Why) []const u8 {
        const w = why orelse return "step";
        return switch (w) {
            .step => "step",
            .breakpoint => "breakpoint",
            .call => "call",
            .interrupt => "interrupt",
            .failed => "error",
            .watch => "watch",
        };
    }

    pub fn frameValue(d: *Debugger, view: *const View, k: usize) *value.Map {
        const level = levelOf(view, k);
        const depth = view.frames.len - k;
        const m = Value.newMap();
        m.put("index", .{ .int = @intCast(k) });
        if (depth == 0) {
            m.put("function", .null_);
            m.put("class", Value.newStr(""));
            m.put("module", .{ .bool_ = false });
        } else {
            const f = view.frames[depth - 1];
            m.put("function", Value.newStr(f.name));
            m.put("class", Value.newStr(f.owner));
            m.put("module", .{ .bool_ = f.module });
        }
        m.put("label", Value.newStr(nameOf(view, k)));
        m.put("file", Value.newStr(source.get(level.span.file).name));
        m.put("line", .{ .int = d.lineOf(level.span) });
        return m;
    }

    /// The calls that led here, innermost first.
    pub fn framesValue(d: *Debugger, view: *const View) *value.Array {
        const arr = Value.newArray();
        const total = @min(view.frames.len + 1, 500);
        var k: usize = 0;
        while (k < total) : (k += 1) arr.items.append(mem.gpa, .{ .map = d.frameValue(view, k) }) catch {};
        return arr;
    }

    /// What a stop is, as data: where, why, the calls, the variables and the displays.
    /// `kind` is "stop" when the script has stopped and "frame" when another call was chosen.
    /// This is the one description of a stop; everything that reports one builds on it.
    pub fn stopEvent(d: *Debugger, ip: *Interp, view: *const View, kind: []const u8, why: ?Why, hit: ?*Breakpoint) *value.Map {
        const level = levelOf(view, view.selected);
        const m = Value.newMap();
        m.put("event", Value.newStr(kind));
        if (std.mem.eql(u8, kind, "stop")) m.put("reason", Value.newStr(whyName(why)));
        m.put("pid", .{ .int = d.pid });
        // Where the chosen call is: its function, file and line.
        const here = d.frameValue(view, view.selected);
        var fields = here.m.iterator();
        while (fields.next()) |e| {
            if (!std.mem.eql(u8, e.key_ptr.*, "index")) m.put(e.key_ptr.*, e.value_ptr.*);
        }
        m.put("selected", .{ .int = @intCast(view.selected) });
        if (lineText(level.span.file, d.lineOf(level.span))) |t| m.put("source", Value.newStr(t)) else m.put("source", .null_);
        if (hit) |b| m.put("breakpoint", .{ .int = b.number });
        if (d.stop_note.len > 0) m.put("note", Value.newStr(std.mem.trimEnd(u8, d.stop_note, "\n")));
        if (d.stop_watch) |w| {
            const wm = Value.newMap();
            wm.put("name", Value.newStr(w.name));
            wm.put("old", Value.newStr(w.prev));
            wm.put("new", Value.newStr(w.value));
            wm.put("ended", .{ .bool_ = w.gone });
            m.put("watch", .{ .map = wm });
        }
        if (why != null and why.? == .failed) {
            m.put("message", Value.newStr(d.dump_error));
            m.put("code", if (d.dump_code.len > 0) Value.newStr(d.dump_code) else .null_);
        }
        m.put("frames", .{ .array = d.framesValue(view) });
        m.put("locals", .{ .array = if (level.env) |e| localsValue(collectLocals(ip, e)) else Value.newArray() });
        const shown = Value.newArray();
        const env = level.env orelse ip.globals;
        for (d.displays.items) |disp| {
            const dm = Value.newMap();
            dm.put("number", .{ .int = disp.number });
            dm.put("expression", Value.newStr(disp.text));
            switch (d.evaluate(ip, env, disp.text)) {
                .ok => |v| dm.put("value", jsonOf(v, 0)),
                .failed => |f| dm.put("error", Value.newStr(f)),
            }
            shown.items.append(mem.gpa, .{ .map = dm }) catch {};
        }
        m.put("displays", .{ .array = shown });
        return m;
    }

    /// The reply that ends the command being done, when it printed text.
    fn flushReply(d: *Debugger) void {
        if (!json_mode) return;
        defer {
            reply.clearRetainingCapacity();
            d.replied = false;
        }
        if (d.replied or reply.items.len == 0) return;
        const m = Value.newMap();
        m.put("event", Value.newStr("output"));
        m.put("command", Value.newStr(d.command));
        m.put("text", Value.newStr(reply.items));
        event(m);
    }

    /// `--dump-on-error`: the error, the calls and their variables, and the source they came from.
    fn writeDump(d: *Debugger, ip: *Interp, view: *const View, path: []const u8) void {
        const m = Value.newMap();
        m.put("dksh_dump", .{ .int = 1 });
        m.put("version", Value.newStr(@import("build_options").version));
        const em = Value.newMap();
        em.put("message", Value.newStr(d.dump_error));
        em.put("code", if (d.dump_code.len > 0) Value.newStr(d.dump_code) else .null_);
        const at = levelOf(view, 0);
        em.put("file", Value.newStr(source.get(at.span.file).name));
        em.put("line", .{ .int = d.lineOf(at.span) });
        m.put("error", .{ .map = em });
        const frames = Value.newArray();
        const sources = Value.newMap();
        var k: usize = 0;
        while (k <= view.frames.len) : (k += 1) {
            const fm = d.frameValue(view, k);
            const level = levelOf(view, k);
            fm.put("locals", .{ .array = if (level.env) |e| localsValue(collectLocals(ip, e)) else Value.newArray() });
            frames.items.append(mem.gpa, .{ .map = fm }) catch {};
            const f = source.get(level.span.file);
            if (level.span.file != source.builtin_file and f.name.len > 0 and f.name[0] != '<' and sources.get(f.name) == null and f.text.len <= 1 << 20) {
                sources.put(mem.dupe(f.name), Value.newStr(f.text));
            }
        }
        m.put("frames", .{ .array = frames });
        m.put("sources", .{ .map = sources });
        var buf: std.ArrayList(u8) = .empty;
        if (json.stringify(&buf, .{ .map = m }, 2, 0)) |bad| {
            sys.write(2, mem.print("dksh: cannot make the crash dump: {s} has no JSON form\n", .{bad}));
            return;
        }
        buf.append(mem.gpa, '\n') catch return;
        sys.writeFile(mem.gpa, path, buf.items, false) catch {
            sys.write(2, mem.print("dksh: cannot write the crash dump to {s}: {s}\n", .{ path, sys.errnoText() }));
            return;
        };
        sys.write(2, mem.print("dksh: crash dump written to {s}; look at it with: dksh --postmortem {s}\n", .{ path, path }));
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

// -------------------------------------------------------------- talking

/// The commands given with `--ex`, and how many have been used. With them the
/// debugger needs no terminal and talks on standard error, so that standard
/// output stays the script's own.
var batch: ?[]const []const u8 = null;
var batch_next: usize = 0;
/// `--json`: everything the debugger says is one JSON object a line.
pub var json_mode = false;
/// A session is in progress, with the terminal (if any) on standard input and output.
var in_session = false;
/// In JSON mode, the text a command prints, until its reply is written.
pub var captured: ?*std.ArrayList(u8) = null;
pub var reply: std.ArrayList(u8) = .empty;

/// Write to whoever is debugging: standard error with `--ex`, the terminal otherwise.
fn emitText(text: []const u8) void {
    if (dap.active) return dap.console(text);
    if (batch != null) return sys.write(2, text);
    if (in_session) return sys.write(1, text);
    const fd = openTerminal() orelse return;
    defer sys.close(fd);
    sys.write(fd, text);
}

fn put(text: []const u8) void {
    if (captured) |c| {
        c.appendSlice(mem.gpa, text) catch {};
        return;
    }
    emitText(text);
}

/// One JSON object, on a line of its own.
fn event(m: *value.Map) void {
    var buf: std.ArrayList(u8) = .empty;
    if (json.stringify(&buf, .{ .map = m }, 0, 0) != null) return;
    buf.append(mem.gpa, '\n') catch return;
    emitText(buf.items);
}

/// The next command: from `--ex`, or typed. Null at the end.
fn nextCommand() ?[]const u8 {
    if (batch) |commands| {
        if (batch_next >= commands.len) return null;
        batch_next += 1;
        return commands[batch_next - 1];
    }
    return readCommand();
}

pub fn lineText(file: u16, line: u32) ?[]const u8 {
    var it = std.mem.splitScalar(u8, source.get(file).text, '\n');
    var n: u32 = 1;
    while (it.next()) |text| : (n += 1) {
        if (n != line) continue;
        if (it.index == null and text.len == 0) return null;
        return std.mem.trimEnd(u8, text, "\r");
    }
    return null;
}

/// A value as JSON data. What JSON cannot say is text: a function is
/// `"<function f>"`, an object is a map with its class and fields.
pub fn jsonOf(v: Value, depth: usize) Value {
    switch (v) {
        .null_, .bool_, .int, .str => return v,
        .float => |f| {
            if (std.math.isNan(f) or std.math.isInf(f)) return textOf(v);
            return v;
        },
        .enum_value, .datetime => return textOf(v),
        .array => |a| {
            if (depth >= max_nesting) return Value.newStr("[...]");
            const out_array = Value.newArray();
            for (a.items.items, 0..) |item, i| {
                if (i == max_items) {
                    out_array.items.append(mem.gpa, Value.newStr(mem.print("... {d} items in all", .{a.items.items.len}))) catch {};
                    break;
                }
                out_array.items.append(mem.gpa, jsonOf(item, depth + 1)) catch {};
            }
            return .{ .array = out_array };
        },
        .map => |m| {
            if (depth >= max_nesting) return Value.newStr("{...}");
            const out_map = Value.newMap();
            var it = m.m.iterator();
            var i: usize = 0;
            while (it.next()) |e| : (i += 1) {
                if (i == max_items) break;
                out_map.put(e.key_ptr.*, jsonOf(e.value_ptr.*, depth + 1));
            }
            return .{ .map = out_map };
        },
        .object => |o| {
            const out_map = Value.newMap();
            out_map.put("class", Value.newStr(o.class.name));
            if (depth >= max_nesting) return .{ .map = out_map };
            const fields = Value.newMap();
            var it = o.fields.iterator();
            while (it.next()) |e| fields.put(e.key_ptr.*, jsonOf(e.value_ptr.*, depth + 1));
            out_map.put("fields", .{ .map = fields });
            return .{ .map = out_map };
        },
        else => return textOf(v),
    }
}

fn textOf(v: Value) Value {
    var buf: std.ArrayList(u8) = .empty;
    value.display(&buf, v, false);
    return Value.newStr(buf.items);
}

fn localsValue(list: []const Debugger.Local) *value.Array {
    const arr = Value.newArray();
    for (list) |l| {
        const m = Value.newMap();
        m.put("name", Value.newStr(l.name));
        m.put("type", Value.newStr(l.value.typeName()));
        m.put("value", jsonOf(l.value, 0));
        arr.items.append(mem.gpa, .{ .map = m }) catch {};
    }
    return arr;
}

fn breakpointValue(b: *const Breakpoint, kind: []const u8) *value.Map {
    const m = Value.newMap();
    m.put("event", Value.newStr(kind));
    m.put("number", .{ .int = b.number });
    m.put("spec", Value.newStr(b.spec));
    m.put("temporary", .{ .bool_ = b.temp });
    m.put("condition", if (b.cond) |c| Value.newStr(c) else .null_);
    m.put("action", if (b.action) |a| Value.newStr(a) else .null_);
    m.put("hits", .{ .int = b.hits });
    m.put("pending", .{ .bool_ = b.watch == null and b.places.items.len == 0 });
    const places = Value.newArray();
    for (b.places.items) |p| {
        const pm = Value.newMap();
        pm.put("file", Value.newStr(source.get(p.file).name));
        pm.put("line", .{ .int = p.line });
        places.items.append(mem.gpa, .{ .map = pm }) catch {};
    }
    m.put("places", .{ .array = places });
    if (b.watch) |w| m.put("watch", Value.newStr(w.name));
    return m;
}

const help_text =
    \\Commands, as in gdb and lldb. Enter alone repeats the last one.
    \\
    \\  s, step [N]         run to the next line, going into calls
    \\  n, next [N]         run to the next line, stepping over calls
    \\  until [LINE]        like next, but a loop is not run again; or run to LINE
    \\  finish              run until the current function returns
    \\  c, continue         run until a breakpoint
    \\  b, break WHERE      set a breakpoint: LINE, FILE:LINE or a function name
    \\                      b WHERE if COND stops only when COND is true
    \\                      b WHERE do EXPR shows EXPR each time and goes on
    \\  tbreak WHERE        a breakpoint that is deleted when it is hit
    \\  watch NAME          stop when the variable NAME changes
    \\  d, delete [N]       delete a breakpoint or watch, or all of them
    \\  info breakpoints    list them
    \\  display EXPR        show EXPR at every stop; undisplay [N] stops it
    \\  info display        list the displays
    \\  bt, backtrace       show the calls that led here
    \\  f, frame [N]        choose a call to look at; up and down move one
    \\  p, print EXPR       show a value; `p x = 5` changes it
    \\  info locals         show the variables here
    \\  l, list [WHERE]     show source around a line or a function
    \\  set follow-fork child|parent
    \\                      stop in the processes that $( ), |, subshell and & start
    \\  shell CMD           run a command
    \\  q, quit             end the script now: nothing more of it runs
    \\
;

fn is(word: []const u8, names: []const []const u8) bool {
    for (names) |n| if (std.mem.eql(u8, word, n)) return true;
    return false;
}

fn out(comptime fmt: []const u8, args: anytype) void {
    put(mem.print(fmt, args));
}

/// Text from the script, made safe for the terminal.
fn clean(text: []const u8) void {
    var buf: std.ArrayList(u8) = .empty;
    source.printable(&buf, text, false);
    put(buf.items);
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
    put("\n");
}

/// A value for `p`: an array of records is a table, a long record a list of its
/// fields, and anything else as `show` has it.
fn showPretty(ip: *Interp, v: Value) void {
    var buf: std.ArrayList(u8) = .empty;
    var t: table.Table = .{ .opts = .{ .width = table.terminalWidth(columnsOf(ip)), .to = &buf } };
    switch (v) {
        .array => |a| {
            const items = a.items.items;
            if (items.len < 2) return show(v);
            for (items) |item| if (!stages.isRecord(item)) return show(v);
            for (items, 0..) |item, i| {
                if (i == max_items) break;
                t.add(item);
            }
            t.finish();
            if (items.len > max_items) buf.print(mem.gpa, "... {d} rows in all\n", .{items.len}) catch {};
        },
        .map, .object => {
            var line: std.ArrayList(u8) = .empty;
            describe(&line, v, 0);
            if (line.items.len <= 72) return show(v);
            t.opts.listing = true;
            t.add(v);
            t.finish();
        },
        else => return show(v),
    }
    put(buf.items);
}

fn columnsOf(ip: *Interp) []const u8 {
    const c = ip.env_map.get("COLUMNS") orelse return "";
    return if (c == .str) c.str else "";
}

fn add(buf: *std.ArrayList(u8), text: []const u8) void {
    buf.appendSlice(mem.gpa, text) catch @panic("out of memory");
}

/// Like `print`, but objects show their fields, and a value that holds itself
/// cannot go on for ever.
pub fn describe(buf: *std.ArrayList(u8), v: Value, depth: usize) void {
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

/// Something to say outside a command's reply.
fn tell(text: []const u8) void {
    if (json_mode) {
        const m = Value.newMap();
        m.put("event", Value.newStr("note"));
        m.put("text", Value.newStr(std.mem.trimEnd(u8, text, "\n")));
        return event(m);
    }
    emitText(text);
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
        // Processes that stop at the same time (a followed child, the steps of a pipeline) take turns.
        _ = linux.flock(t.fd, 2);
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
    const me = sys.getpid();
    d.* = .{ .full = full, .pid = me, .root_pid = me };
    ip.debug = d;
    return d;
}

/// What `--debug` is told on the command line.
pub const Options = struct {
    /// `--ex COMMAND`, in order.
    commands: []const []const u8 = &.{},
    /// `--json`.
    json: bool = false,
    /// `--dump-on-error=FILE`.
    dump_path: ?[]const u8 = null,
};

/// `dksh --debug`: stop before the first statement. False when there is
/// nobody to talk to: no terminal, and no `--ex` commands.
pub fn begin(ip: *Interp, o: Options) bool {
    json_mode = o.json;
    if (o.commands.len > 0) {
        batch = o.commands;
    } else {
        const fd = openTerminal() orelse return false;
        if (!o.json) sys.write(fd, "dksh debugger. \"help\" lists the commands, \"q\" quits.\n");
        sys.close(fd);
    }
    const d = create(ip, true);
    d.dump_path = o.dump_path;
    d.mode = .step;
    signals.set(.INT, .catch_);
    if (o.json) {
        const m = Value.newMap();
        m.put("event", Value.newStr("start"));
        m.put("version", Value.newStr(@import("build_options").version));
        m.put("pid", .{ .int = d.pid });
        event(m);
    }
    return true;
}

/// `dksh --dap`: the editor's launch request has been read; stop before the first statement
/// only if it asked to. The breakpoints it set so far are put in place.
pub fn beginDap(ip: *Interp, stop_on_entry: bool, no_debug: bool) void {
    const d = create(ip, true);
    d.mode = if (stop_on_entry) .step else .run;
    dap.attach(d, no_debug);
}

/// `--dump-on-error=FILE` without the debugger: keep what a crash dump needs.
pub fn recordFor(ip: *Interp, path: []const u8) void {
    const d = create(ip, false);
    d.dump_path = path;
    d.recording_only = true;
}

/// `--debug`: the script is over.
pub fn ended(status: u8) void {
    if (dap.active) return dap.finish(status);
    if (json_mode) {
        const m = Value.newMap();
        m.put("event", Value.newStr("exit"));
        m.put("status", .{ .int = status });
        m.put("reason", Value.newStr("ended"));
        return event(m);
    }
    tell(mem.print("[script ended with status {d}]\n", .{status}));
}

/// `dksh --postmortem FILE`: look at a crash dump that `--dump-on-error` wrote. Nothing runs.
pub fn postmortem(ip: *Interp, path: []const u8, o: Options) u8 {
    const text = sys.readFile(mem.gpa, path) catch {
        sys.write(2, mem.print("dksh: cannot read the crash dump {s}: {s}\n", .{ path, sys.errnoText() }));
        return 127;
    };
    const bad = struct {
        fn say(p: []const u8, why: []const u8) u8 {
            sys.write(2, mem.print("dksh: {s} is not a crash dump from this dksh: {s}\n", .{ p, why }));
            return 2;
        }
    }.say;
    var failure: json.Failure = undefined;
    const root = json.parse(text, &failure) orelse return bad(path, mem.print("it is not JSON ({s} at byte {d})", .{ failure.message, failure.offset }));
    if (root != .map or root.map.get("dksh_dump") == null) return bad(path, "it has no \"dksh_dump\" entry; --dump-on-error=FILE writes one");
    const frames_in = root.map.get("frames") orelse return bad(path, "it has no \"frames\"");
    if (frames_in != .array or frames_in.array.items.items.len == 0) return bad(path, "\"frames\" is empty");
    const sources = root.map.get("sources");

    json_mode = o.json;
    if (o.commands.len > 0) {
        batch = o.commands;
    } else if (openTerminal()) |fd| {
        sys.close(fd);
    } else {
        sys.write(2, "dksh: --postmortem needs a terminal, or --ex COMMAND to give the commands\n");
        return 2;
    }
    const d = create(ip, true);
    d.read_only = true;
    const items = frames_in.array.items.items;
    const n = items.len - 1;
    const levels = mem.gpa.alloc(Level, n + 1) catch @panic("out of memory");
    const frames = mem.gpa.alloc(source.Frame, n) catch @panic("out of memory");
    var files: std.StringHashMapUnmanaged(u16) = .empty;
    // `items[k]` is the call k from the innermost; the top level is last.
    for (items, 0..) |item, k| {
        if (item != .map) return bad(path, "a frame is not a map");
        const name = strField(item, "file") orelse "<unknown>";
        const line: u32 = @intCast(std.math.clamp(intField(item, "line") orelse 1, 1, std.math.maxInt(u32)));
        const file = files.get(name) orelse blk: {
            var text_of: []const u8 = "";
            if (sources) |sv| if (sv == .map) if (sv.map.get(name)) |t| if (t == .str) {
                text_of = t.str;
            };
            const id = source.add(mem.dupe(name), if (text_of.len > 0) text_of else mem.print("{s}", .{"(the source is not in the dump)\n"}));
            files.put(mem.gpa, mem.dupe(name), id) catch {};
            break :blk id;
        };
        // The span is at the start of the line, so that the line is found again.
        var start: u32 = 0;
        var seen: u32 = 1;
        for (source.get(file).text, 0..) |c, i| {
            if (seen == line) break;
            if (c == '\n') {
                seen += 1;
                start = @intCast(i + 1);
            }
        }
        const depth = n - k;
        const env = Env.create(ip.base);
        if (item.map.get("locals")) |ls| if (ls == .array) for (ls.array.items.items) |l| {
            if (l != .map) continue;
            const key = strField(l, "name") orelse continue;
            env.declare(mem.dupe(key), l.map.get("value") orelse .null_, false);
        };
        levels[depth] = .{ .env = env, .span = .{ .file = file, .start = start, .end = start } };
        if (depth > 0) frames[depth - 1] = .{
            .name = strField(item, "function") orelse "",
            .owner = strField(item, "class") orelse "",
            .call = .{ .file = file, .start = start, .end = start },
            .module = if (item.map.get("module")) |m| m == .bool_ and m.bool_ else false,
        };
    }
    // A call was made from the line the caller is on.
    for (frames, 0..) |*f, i| f.call = levels[i].span;
    if (root.map.get("error")) |e| {
        d.dump_error = strField(e, "message") orelse "";
        d.dump_code = strField(e, "code") orelse "";
    }
    const script = if (strField(root, "script")) |s| s else strField(items[n], "file") orelse "the script";
    if (json_mode) {
        const m = Value.newMap();
        m.put("event", Value.newStr("start"));
        m.put("version", Value.newStr(@import("build_options").version));
        m.put("pid", .{ .int = d.pid });
        m.put("dump", Value.newStr(path));
        event(m);
    } else sys.write(if (batch != null) 2 else 1, mem.print("dksh crash dump of {s}. \"help\" lists the commands, \"q\" leaves.\n", .{script}));
    var view: View = .{ .frames = frames, .levels = levels, .post_mortem = true };
    signals.set(.INT, .catch_);
    _ = d.session(ip, &view, .failed, null) catch {};
    return 0;
}

fn strField(v: Value, name: []const u8) ?[]const u8 {
    if (v != .map) return null;
    const f = v.map.get(name) orelse return null;
    return if (f == .str) f.str else null;
}

fn intField(v: Value, name: []const u8) ?i64 {
    if (v != .map) return null;
    const f = v.map.get(name) orelse return null;
    return if (f == .int) f.int else null;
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
        if (!d.follow_child and !dap.childSessions()) {
            if (!d.child_noted) {
                d.child_noted = true;
                tell(mem.print("dksh: debug.breakpoint() at {s}:{d} does not stop: it runs in a separate process ($( ), a `|` step, subshell or &); set follow-fork child stops there\n", .{ source.get(span.file).name, d.lineOf(span) }));
            }
            return;
        }
        d.forked(ip);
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

test "jsonOf keeps JSON data and makes text of the rest" {
    try std.testing.expect(jsonOf(.{ .int = 3 }, 0) == .int);
    try std.testing.expect(jsonOf(.{ .float = std.math.nan(f64) }, 0) == .str);
    const arr = Value.newArray();
    arr.items.append(mem.gpa, .{ .bool_ = true }) catch unreachable;
    const v = jsonOf(.{ .array = arr }, 0);
    try std.testing.expect(v == .array and v.array.items.items.len == 1);
    try std.testing.expect(jsonOf(.{ .array = arr }, max_nesting).str.len > 0);
}
