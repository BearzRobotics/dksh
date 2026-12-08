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
};

pub const Seq = struct {
    kind: union(enum) {
        gen: *Gen,
        map: Layer,
        filter: Layer,
    },
    state: enum { unused, active, done } = .unused,
    layers: u16 = 0,

    pub fn name(s: *const Seq) []const u8 {
        return switch (s.kind) {
            .gen => |g| if (g.func.decl.name.len > 0) g.func.decl.name else "fn",
            .map => "map",
            .filter => "filter",
        };
    }
};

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

pub fn layer(ip: *Interp, kind: enum { map, filter }, source: *Seq, func: Value, span: Span) Error!Value {
    if (source.layers >= max_layers) return ip.raise(span, "more than {d} map/filter layers on one sequence", .{max_layers});
    const l: Layer = .{ .source = source, .func = func, .span = span };
    return new(.{
        .kind = switch (kind) {
            .map => .{ .map = l },
            .filter => .{ .filter = l },
        },
        .layers = source.layers + 1,
    });
}

/// Claim `s` for one consumer.
pub fn begin(ip: *Interp, s: *Seq, span: Span) Error!void {
    var it = s;
    while (true) {
        if (it.state != .unused) {
            return ip.raise(span, "this sequence has already been used; call the producer again for a new one", .{});
        }
        it = switch (it.kind) {
            .gen => break,
            .map, .filter => |l| l.source,
        };
    }
    it = s;
    while (true) {
        it.state = .active;
        it = switch (it.kind) {
            .gen => break,
            .map, .filter => |l| l.source,
        };
    }
}

/// The next item, or null at the end. `begin` must have succeeded.
pub fn next(ip: *Interp, s: *Seq, span: Span) Error!?Value {
    if (s.state == .done) return null;
    switch (s.kind) {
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
                return null;
            };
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
        .map, .filter => |l| return close(ip, l.source, span),
        .gen => |g| {
            if (!g.started or g.stack.base == 0) return;
            const err = ip.err;
            const ret = ip.ret;
            const exit_code = ip.exit_code;
            g.stop = true;
            g.outcome = null;
            try run(ip, g, span);
            if (g.outcome) |e| return e;
            ip.err = err;
            ip.ret = ret;
            ip.exit_code = exit_code;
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
    try close(ip, s, span);
    return .{ .array = out };
}
