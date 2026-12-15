// SPDX-License-Identifier: GPL-2.0-or-later
//! Lazy sequences: a producer (a function with `yield`), or `map`/`filter` over
//! another sequence. `for` and `collect` are the only consumers, and they
//! always leave a sequence finished, so no half-run producer is ever dropped.
//! See docs/decisions/0001-producers.md.

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const coro = @import("coro.zig");
const value = @import("value.zig");
const interp = @import("interp.zig");
const structured = @import("structured.zig");
const stages = @import("stages.zig");

const Value = value.Value;
const Interp = interp.Interp;
const Error = value.Error;
const Span = ast.Span;

/// Most `map`/`filter` layers on one source: each is a native call deep.
const max_layers = 600;

pub const Gen = struct {
    func: *value.Func,
    /// The scope with the arguments already bound.
    scope: *value.Env,
    /// Where the producer was called.
    call: Span,
    stack: coro.Coro = .{},
    started: bool = false,
    /// Set by `yield`, taken by `next`.
    item: ?Value = null,
    /// The consumer stopped early: `yield` now acts as `return`.
    stop: bool = false,
    outcome: ?Error = null,
    ip: *Interp,
};

pub const Layer = struct {
    source: *Seq,
    func: Value,
    span: Span,
    /// For `where` and `map`: the fields their argument reads.
    check: ?*stages.Check = null,
};

pub const Seq = struct {
    kind: union(enum) {
        gen: *Gen,
        /// A command's output.
        proc: *structured.Proc,
        map: Layer,
        filter: Layer,
        /// As filter, leaving out `"total": true` rows.
        where: Layer,
        select: struct { source: *Seq, names: []const []const u8, check: ?*stages.Check },
        first: struct { source: *Seq, left: usize },
        /// The items of a list.
        list: struct { items: *value.Array, at: usize = 0 },
        /// A stage that works row by row.
        op: *stages.Op,
    },
    state: enum { unused, active, done } = .unused,
    layers: u16 = 0,

    pub fn name(s: *const Seq) []const u8 {
        return switch (s.kind) {
            .gen => |g| if (g.func.decl.name.len > 0) g.func.decl.name else "fn",
            .proc => "command",
            .map => "map",
            .filter => "filter",
            .where => "where",
            .select => "select",
            .first => "first",
            .list => "list",
            .op => |o| @tagName(o.kind),
        };
    }

    pub fn setCheck(s: *Seq, check: ?*stages.Check) void {
        switch (s.kind) {
            .map, .where => |*l| l.check = check,
            else => unreachable,
        }
    }

    /// What this one reads from; null at a producer or a command.
    fn under(s: *Seq) ?*Seq {
        return switch (s.kind) {
            .gen, .proc, .list => null,
            .op => |o| o.source,
            .map, .filter, .where => |l| l.source,
            .select => |l| l.source,
            .first => |l| l.source,
        };
    }
};

/// The columns to show, as a command's description or `select` gave them.
pub fn columnsOf(s: *const Seq) ?[]const []const u8 {
    return switch (s.kind) {
        .gen, .map => null,
        .proc => |p| p.columns(),
        .list => |l| l.items.columns,
        .op => |o| o.columns(columnsOf(o.source)),
        .filter, .where => |l| columnsOf(l.source),
        .select => |l| l.names,
        .first => |l| columnsOf(l.source),
    };
}

/// The field that names a record's file, as the source said.
pub fn pathKeyOf(s: *const Seq) ?[]const u8 {
    return switch (s.kind) {
        .gen, .map => null,
        .proc => |p| p.pathKey(),
        .list => |l| l.items.path_key,
        .op => |o| pathKeyOf(o.source),
        .filter, .where => |l| pathKeyOf(l.source),
        .select => |l| pathKeyOf(l.source),
        .first => |l| pathKeyOf(l.source),
    };
}

/// What the source said some fields hold. A stage that keeps a field's name
/// keeps its unit.
pub fn unitsOf(s: *const Seq) ?[]const value.FieldUnit {
    return switch (s.kind) {
        .gen, .map => null,
        .proc => |p| p.units(),
        .list => |l| l.items.units,
        .op => |o| unitsOf(o.source),
        .filter, .where => |l| unitsOf(l.source),
        .select => |l| unitsOf(l.source),
        .first => |l| unitsOf(l.source),
    };
}

/// A command whose output is one record rather than a list of them.
pub fn isOneRecord(s: *const Seq) bool {
    return s.kind == .proc and s.kind.proc.one_record;
}

pub fn fromList(items: *value.Array) Value {
    return new(.{ .kind = .{ .list = .{ .items = items } } });
}

pub fn op(ip: *Interp, o: *stages.Op, span: Span) Error!Value {
    return new(.{ .kind = .{ .op = o }, .layers = try deeper(ip, o.source, span) });
}

fn new(init: Seq) Value {
    const s = mem.gpa.create(Seq) catch @panic("out of memory");
    s.* = init;
    return .{ .seq = s };
}

/// The value of calling a producer.
pub fn producer(ip: *Interp, func: *value.Func, scope: *value.Env, call: Span) Value {
    const g = mem.gpa.create(Gen) catch @panic("out of memory");
    g.* = .{ .func = func, .scope = scope, .call = call, .ip = ip };
    return new(.{ .kind = .{ .gen = g } });
}

pub fn fromProc(p: *structured.Proc) Value {
    return new(.{ .kind = .{ .proc = p } });
}

fn deeper(ip: *Interp, source: *Seq, span: Span) Error!u16 {
    if (source.layers >= max_layers) return ip.raise(span, "more than {d} stages on one sequence", .{max_layers});
    return source.layers + 1;
}

pub fn layer(ip: *Interp, kind: enum { map, filter, where }, source: *Seq, func: Value, span: Span) Error!Value {
    const layers = try deeper(ip, source, span);
    const l: Layer = .{ .source = source, .func = func, .span = span };
    return new(.{
        .kind = switch (kind) {
            .map => .{ .map = l },
            .filter => .{ .filter = l },
            .where => .{ .where = l },
        },
        .layers = layers,
    });
}

pub fn select(ip: *Interp, source: *Seq, names: []const []const u8, check: ?*stages.Check, span: Span) Error!Value {
    return new(.{ .kind = .{ .select = .{ .source = source, .names = names, .check = check } }, .layers = try deeper(ip, source, span) });
}

pub fn first(ip: *Interp, source: *Seq, n: usize, span: Span) Error!Value {
    return new(.{ .kind = .{ .first = .{ .source = source, .left = n } }, .layers = try deeper(ip, source, span) });
}

/// Claim `s` for one consumer.
pub fn begin(ip: *Interp, s: *Seq, span: Span) Error!void {
    var it: ?*Seq = s;
    while (it) |one| : (it = one.under()) {
        if (one.state != .unused) {
            return ip.raise(span, "this sequence has already been used; call the producer again for a new one", .{});
        }
    }
    it = s;
    while (it) |one| : (it = one.under()) one.state = .active;
}

/// The next item, or null at the end. `begin` must have succeeded.
pub fn next(ip: *Interp, s: *Seq, span: Span) Error!?Value {
    if (s.state == .done) return null;
    switch (s.kind) {
        .proc => |p| {
            const item = try structured.next(ip, p);
            if (item == null) s.state = .done;
            return item;
        },
        .list => |*l| {
            if (l.at >= l.items.items.items.len) {
                s.state = .done;
                return null;
            }
            l.at += 1;
            return l.items.items.items[l.at - 1];
        },
        .op => |o| {
            const v = try stages.step(ip, o);
            if (v == null) {
                s.state = .done;
                try close(ip, o.source, span);
            }
            return v;
        },
        .where => |l| {
            while (try next(ip, l.source, span)) |v| {
                if (stages.isTotal(v)) continue;
                if (l.check) |c| c.see(v);
                if (try stages.keep(ip, l.func, v, l.span)) return v;
            }
            s.state = .done;
            if (l.check) |c| try c.done(ip);
            return null;
        },
        .select => |l| {
            const v = (try next(ip, l.source, span)) orelse {
                s.state = .done;
                if (l.check) |c| try c.done(ip);
                return null;
            };
            if (l.check) |c| c.see(v);
            return try stages.pick(ip, l.names, v, span);
        },
        .first => |*l| {
            const v: ?Value = if (l.left > 0) try next(ip, l.source, span) else null;
            if (v != null) l.left -= 1;
            // Stop the source as soon as enough has arrived.
            if (v == null or l.left == 0) {
                s.state = .done;
                try close(ip, l.source, span);
            }
            return v;
        },
        .gen => |g| {
            try run(ip, g, span);
            if (g.item) |v| {
                g.item = null;
                return v;
            }
            s.state = .done;
            if (g.outcome) |e| return e;
            return null;
        },
        .map => |l| {
            const v = (try next(ip, l.source, span)) orelse {
                s.state = .done;
                if (l.check) |c| try c.done(ip);
                return null;
            };
            if (l.check) |c| c.see(v);
            return try ip.callValue(l.func, &.{v}, l.span);
        },
        .filter => |l| {
            while (try next(ip, l.source, span)) |v| {
                const keep = try ip.callValue(l.func, &.{v}, l.span);
                if (keep != .bool_) return ip.raise(l.span, "filter function must return a bool, got {s}", .{keep.typeName()});
                if (keep.bool_) return v;
            }
            s.state = .done;
            return null;
        },
    }
}

/// Switch to the producer until it yields or ends.
fn run(ip: *Interp, g: *Gen, span: Span) Error!void {
    if (!g.stop and ip.depth >= interp.max_depth) {
        return ip.raise(span, "stack overflow: calls nested more than {d} deep", .{interp.max_depth});
    }
    if (!g.started) {
        coro.create(&g.stack, body, g) catch return ip.raise(span, "out of memory: no room for a producer's stack", .{});
        g.started = true;
    }
    ip.depth += 1;
    ip.frames.append(mem.gpa, .{ .name = g.func.decl.name, .owner = if (g.func.owner) |o| o.name else "", .call = g.call }) catch @panic("out of memory");
    const outer = ip.gen;
    ip.gen = g;
    const floor = ip.stack_floor;
    ip.stack_floor = g.stack.floor();
    coro.enter(&g.stack);
    ip.stack_floor = floor;
    ip.gen = outer;
    _ = ip.frames.pop();
    ip.depth -= 1;
    if (g.stack.finished) coro.destroy(&g.stack);
}

/// Runs on the producer's own stack.
fn body(arg: *anyopaque) void {
    const g: *Gen = @ptrCast(@alignCast(arg));
    g.ip.execStmts(g.func.decl.body, g.scope) catch |e| switch (e) {
        error.Return, error.Break, error.Continue => {},
        error.Raise, error.Exit => g.outcome = e,
    };
}

/// The `yield` statement.
pub fn yield(ip: *Interp, v: Value, span: Span) Error!void {
    const g = ip.gen orelse return ip.raise(span, "`yield` outside a producer", .{});
    if (g.stop) return ip.raise(span, "cannot yield while the producer is being stopped", .{});
    g.item = v;
    coro.leave();
    if (g.stop) return error.Return;
}

/// Stop `s`: a suspended producer runs its `finally` blocks and ends. The
/// pending error, return value and exit status of the consumer are kept unless
/// that cleanup itself fails.
pub fn close(ip: *Interp, s: *Seq, span: Span) Error!void {
    if (s.state == .done) return;
    s.state = .done;
    switch (s.kind) {
        .map, .filter, .where => |l| return close(ip, l.source, span),
        .select => |l| return close(ip, l.source, span),
        .first => |l| return close(ip, l.source, span),
        .proc => |pr| try structured.stop(ip, pr),
        .list => {},
        .op => |o| return close(ip, o.source, span),
        .gen => |g| {
            if (!g.started or g.stack.base == 0) return;
            const saved = ip.saveFlow();
            g.stop = true;
            g.outcome = null;
            try run(ip, g, span);
            if (g.outcome) |e| return e;
            ip.restoreFlow(saved);
        },
    }
}

/// All remaining items as an array.
pub fn collect(ip: *Interp, s: *Seq, span: Span) Error!Value {
    try begin(ip, s, span);
    const out = Value.newArray();
    while (true) {
        const item = next(ip, s, span) catch |e| {
            try close(ip, s, span);
            return e;
        };
        out.items.append(mem.gpa, item orelse break) catch @panic("out of memory");
    }
    out.columns = columnsOf(s);
    out.path_key = pathKeyOf(s);
    out.units = unitsOf(s);
    try close(ip, s, span);
    return .{ .array = out };
}
