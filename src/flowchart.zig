// SPDX-License-Identifier: GPL-2.0-or-later
//! `dksh --flowchart`: the control flow of a script, without running it.
//!
//! Each function, method and `test` block (and the top level) becomes a graph.
//! The drawing has one box per row, in source order, indented by nesting. An
//! edge to the next row runs straight down; every other edge (a branch, a loop
//! back, `break`, `return`, an error) runs along a rail on the right, one rail
//! for each destination, like the jump arrows beside a disassembly. Nothing
//! overlaps however tangled the script is. The SVG uses the same placement.

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const source = @import("source.zig");
const width = @import("width.zig");

pub const Format = enum { ascii, svg, edges };

/// Columns of script text in a box, and of a label on an edge.
const text_columns = 46;
const label_columns = 18;
/// Nesting beyond this is no longer indented.
const max_indent = 6;

const Shape = enum {
    /// Something that is done.
    step,
    /// A choice: more than one way out.
    choice,
    /// Where a chart starts or ends.
    terminal,
    /// A boundary: `try`, `finally`, deferred cleanup, `subshell`.
    mark,
};

const Node = struct { shape: Shape, line: u32, text: []const u8, depth: u32 };
const Edge = struct { from: u32, to: u32, label: []const u8 };

const Chart = struct {
    title: []const u8,
    /// What `--function` matches; empty for the top level and tests.
    name: []const u8 = "",
    line: u32 = 0,
    nodes: std.ArrayList(Node) = .empty,
    edges: std.ArrayList(Edge) = .empty,
    /// Where each node calls a function of the script, as written.
    calls: std.ArrayList(CallRef) = .empty,
    /// The class of a method, which a bare name cannot reach.
    class: []const u8 = "",
    is_method: bool = false,
};

fn oom() noreturn {
    @panic("out of memory");
}

fn add(comptime T: type, list: *std.ArrayList(T), item: T) void {
    list.append(mem.gpa, item) catch oom();
}

// -------------------------------------------------------------------- text

/// The source of `span` on one line: comments dropped, white space closed up.
fn sourceText(span: ast.Span) []const u8 {
    const text = source.get(span.file).text;
    const start: usize = @min(span.start, text.len);
    const end: usize = @min(@max(span.end, span.start), text.len);
    var out: std.ArrayList(u8) = .empty;
    var quote: u8 = 0;
    var space = false;
    var i = start;
    while (i < end) : (i += 1) {
        const c = text[i];
        if (quote == 0) {
            if (c == '#' and (i == start or std.ascii.isWhitespace(text[i - 1]) or text[i - 1] == ';')) {
                while (i + 1 < end and text[i + 1] != '\n') i += 1;
                continue;
            }
            if (c == '\\' and i + 1 < end and text[i + 1] == '\n') {
                space = true;
                i += 1;
                continue;
            }
            if (std.ascii.isWhitespace(c)) {
                space = true;
                continue;
            }
        }
        if (space and out.items.len > 0) add(u8, &out, ' ');
        space = false;
        add(u8, &out, c);
        if (c == '\\' and quote != '\'' and i + 1 < end) {
            i += 1;
            add(u8, &out, text[i]);
        } else if (quote == 0 and (c == '"' or c == '\'')) {
            quote = c;
        } else if (c == quote) {
            quote = 0;
        }
        // Nothing longer than this is ever shown.
        if (out.items.len > 8 * text_columns) break;
    }
    return std.mem.trimEnd(u8, out.items, "; ");
}

/// `s` made safe to show and no wider than `columns`. Control characters, the
/// characters that reorder text and bytes that are not UTF-8 are spelled out.
fn shown(s: []const u8, columns: usize) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    // Where to cut if the whole does not fit.
    var cut: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const n = std.unicode.utf8ByteSequenceLength(s[i]) catch 0;
        var cp: ?u21 = null;
        if (n > 0 and i + n <= s.len) cp = std.unicode.utf8Decode(s[i..][0..n]) catch null;
        if (cp) |c| {
            if (c == '\n') {
                out.appendSlice(mem.gpa, "\\n") catch oom();
            } else if (c == '\t') {
                out.appendSlice(mem.gpa, "\\t") catch oom();
            } else if (c < 0x20 or c == 0x7f) {
                out.appendSlice(mem.gpa, mem.print("\\x{x:0>2}", .{c})) catch oom();
            } else if ((c >= 0x80 and c < 0xa0) or (c >= 0x200b and c <= 0x200f) or (c >= 0x2028 and c <= 0x202e) or (c >= 0x2060 and c <= 0x2069) or c == 0xfeff or c == 0xfffe or c == 0xffff) {
                out.appendSlice(mem.gpa, mem.print("\\u{{{x}}}", .{c})) catch oom();
            } else out.appendSlice(mem.gpa, s[i..][0..n]) catch oom();
            i += n;
        } else {
            out.appendSlice(mem.gpa, mem.print("\\x{x:0>2}", .{s[i]})) catch oom();
            i += 1;
        }
        const w = width.of(out.items);
        if (w + 3 <= columns) cut = out.items.len;
        if (w > columns) return mem.print("{s}...", .{out.items[0..cut]});
    }
    return out.items;
}

/// Where each line of the file being drawn starts.
var line_starts: std.ArrayList(u32) = .empty;
var line_file: ?u16 = null;

fn lineOf(span: ast.Span) u32 {
    if (line_file != span.file) {
        line_file = span.file;
        line_starts = .empty;
        add(u32, &line_starts, 0);
        for (source.get(span.file).text, 1..) |c, next| {
            if (c == '\n') add(u32, &line_starts, @intCast(next));
        }
    }
    const after = std.sort.upperBound(u32, line_starts.items, span.start, struct {
        fn order(at: u32, start: u32) std.math.Order {
            return std.math.order(at, start);
        }
    }.order);
    return @intCast(after);
}

// ---------------------------------------------------------------- building

/// An edge that has left a node and not yet reached one.
const Pend = struct { from: u32, label: []const u8 = "" };
const Pends = std.ArrayList(Pend);

const JumpKind = enum { break_, continue_, return_, raise, exit };
const Jump = struct { kind: JumpKind, label: ?[]const u8, pends: []const Pend };

/// What surrounds the statement being built, and can catch a jump out of it.
const Frame = union(enum) {
    loop: struct { label: ?[]const u8, breaks: Pends = .empty, continues: Pends = .empty },
    /// `finally` or `defer`: every way out goes through it first.
    cleanup: std.ArrayList(Jump),
    catches: Pends,
    subshell: struct { leaves: Pends = .empty, failed: bool = false },
};

const Builder = struct {
    chart: Chart,
    /// The edges that go to whatever comes next.
    open: Pends = .empty,
    /// Which edge joins each pair of nodes already joined.
    joined: std.AutoHashMapUnmanaged(u64, usize) = .empty,
    frames: std.ArrayList(*Frame) = .empty,
    returns: Pends = .empty,
    raises: Pends = .empty,
    exits: Pends = .empty,

    /// Note the calls in what node `id` shows.
    fn scanner(b: *Builder, id: u32) Scan {
        return .{ .out = &b.chart.calls, .node = id };
    }

    /// A value that is a `switch` was drawn above its statement, with arms of
    /// their own; anything else is read for calls.
    fn scanValue(b: *Builder, id: u32, e: *const ast.Expr) void {
        if (e.kind == .switch_) return;
        b.scanner(id).expr(e);
    }

    fn connect(b: *Builder, pends: []const Pend, to: u32) void {
        for (pends) |p| {
            const key = @as(u64, p.from) << 32 | to;
            const slot = b.joined.getOrPut(mem.gpa, key) catch oom();
            if (slot.found_existing) {
                const e = &b.chart.edges.items[slot.value_ptr.*];
                if (p.label.len > 0 and !std.mem.eql(u8, e.label, p.label)) {
                    e.label = if (e.label.len == 0) p.label else shown(mem.print("{s}, {s}", .{ e.label, p.label }), label_columns);
                }
                continue;
            }
            slot.value_ptr.* = b.chart.edges.items.len;
            add(Edge, &b.chart.edges, .{ .from = p.from, .to = to, .label = p.label });
        }
    }

    /// A new node that everything open leads to; flow goes on from it.
    fn node(b: *Builder, shape: Shape, line: u32, text: []const u8, depth: u32) u32 {
        const id: u32 = @intCast(b.chart.nodes.items.len);
        add(Node, &b.chart.nodes, .{ .shape = shape, .line = line, .text = shown(text, text_columns), .depth = depth });
        b.connect(b.open.items, id);
        b.open = .empty;
        add(Pend, &b.open, .{ .from = id });
        return id;
    }

    fn from(b: *Builder, id: u32, label: []const u8) void {
        b.open = .empty;
        add(Pend, &b.open, .{ .from = id, .label = label });
    }

    fn take(b: *Builder) []const Pend {
        const p = b.open.items;
        b.open = .empty;
        return p;
    }

    fn also(b: *Builder, pends: []const Pend) void {
        b.open.appendSlice(mem.gpa, pends) catch oom();
    }

    fn push(b: *Builder, f: Frame) *Frame {
        const p = mem.gpa.create(Frame) catch oom();
        p.* = f;
        add(*Frame, &b.frames, p);
        return p;
    }

    fn pop(b: *Builder) void {
        _ = b.frames.pop();
    }

    /// Send `pends` where a jump of this kind goes from here.
    fn jump(b: *Builder, kind: JumpKind, label: ?[]const u8, pends: []const Pend) void {
        if (pends.len == 0) return;
        var i = b.frames.items.len;
        while (i > 0) {
            i -= 1;
            switch (b.frames.items[i].*) {
                .loop => |*l| {
                    if (kind != .break_ and kind != .continue_) continue;
                    if (label) |want| {
                        if (l.label == null or !std.mem.eql(u8, l.label.?, want)) continue;
                    }
                    const list = if (kind == .break_) &l.breaks else &l.continues;
                    list.appendSlice(mem.gpa, pends) catch oom();
                    return;
                },
                .cleanup => |*jumps| {
                    add(Jump, jumps, .{ .kind = kind, .label = label, .pends = pends });
                    return;
                },
                .catches => |*list| {
                    if (kind != .raise) continue;
                    list.appendSlice(mem.gpa, pends) catch oom();
                    return;
                },
                // Nothing leaves a subshell's process.
                .subshell => |*s| {
                    s.leaves.appendSlice(mem.gpa, pends) catch oom();
                    if (kind == .raise) s.failed = true;
                    return;
                },
            }
        }
        const list = switch (kind) {
            .return_ => &b.returns,
            .raise => &b.raises,
            .exit => &b.exits,
            // The parser rejects these outside a loop.
            .break_, .continue_ => &b.returns,
        };
        list.appendSlice(mem.gpa, pends) catch oom();
    }

    fn stmts(b: *Builder, list: []const ast.Stmt, depth: u32) void {
        for (list, 0..) |s, i| {
            if (s.kind == .defer_) {
                _ = b.node(.mark, lineOf(s.span), sourceText(s.span), depth);
                b.protected(.{ .rest = list[i + 1 ..] }, s.kind.defer_, mem.print("deferred on line {d}", .{lineOf(s.span)}), lineOf(s.span), depth);
                return;
            }
            b.stmt(s, depth);
        }
    }

    const Guarded = union(enum) {
        /// What follows a `defer` in its block.
        rest: []const ast.Stmt,
        try_: ast.Stmt,
    };

    /// `body`, then `after` on every way out of it.
    fn protected(b: *Builder, body: Guarded, after: []const ast.Stmt, title: []const u8, line: u32, depth: u32) void {
        const frame = b.push(.{ .cleanup = .empty });
        switch (body) {
            .rest => |r| b.stmts(r, depth),
            .try_ => |s| b.tryCatch(s, depth),
        }
        b.pop();
        const normal = b.take();
        const jumps = frame.cleanup.items;
        b.also(normal);
        for (jumps) |j| for (j.pends) |p| {
            add(Pend, &b.open, .{ .from = p.from, .label = if (p.label.len > 0) p.label else jumpName(j.kind) });
        };
        _ = b.node(.mark, line, title, depth);
        b.stmts(after, depth + 1);
        const out = b.take();
        if (normal.len > 0) b.also(out);
        // Then on to where each jump was going.
        for (jumps, 0..) |j, i| {
            const seen = for (jumps[0..i]) |k| {
                if (k.kind == j.kind and sameLabel(k.label, j.label)) break true;
            } else false;
            if (seen) continue;
            var then: Pends = .empty;
            for (out) |p| add(Pend, &then, .{ .from = p.from, .label = if (j.label) |l| mem.print("{s} :{s}", .{ jumpName(j.kind), l }) else jumpName(j.kind) });
            b.jump(j.kind, j.label, then.items);
        }
    }

    fn tryCatch(b: *Builder, s: ast.Stmt, depth: u32) void {
        const t = s.kind.try_;
        const head = b.node(.mark, lineOf(s.span), "try", depth);
        if (t.catches.len == 0) {
            b.stmts(t.body, depth + 1);
            return;
        }
        const frame = b.push(.{ .catches = .empty });
        b.stmts(t.body, depth + 1);
        b.pop();
        var done: Pends = .empty;
        done.appendSlice(mem.gpa, b.take()) catch oom();
        // Anything in the body can fail, not only an `error()` written there.
        add(Pend, &b.open, .{ .from = head, .label = "error" });
        b.also(frame.catches.items);
        for (t.catches) |c| {
            if (c.type) |ty| {
                const test_ = b.node(.choice, lineOf(c.span), mem.print("catch ({s}: {s})", .{ c.name, sourceText(ty.span) }), depth);
                b.from(test_, "yes");
                b.stmts(c.body, depth + 1);
                done.appendSlice(mem.gpa, b.take()) catch oom();
                b.from(test_, "no");
            } else {
                _ = b.node(.step, lineOf(c.span), mem.print("catch ({s})", .{c.name}), depth);
                b.stmts(c.body, depth + 1);
                done.appendSlice(mem.gpa, b.take()) catch oom();
                // It takes everything, so later ones are never reached.
                break;
            }
        }
        var uncaught: Pends = .empty;
        for (b.take()) |p| add(Pend, &uncaught, .{ .from = p.from, .label = "not caught" });
        b.jump(.raise, null, uncaught.items);
        b.also(done.items);
    }

    /// The choice a `switch` makes, and its arms.
    fn switchOn(b: *Builder, sw: *const ast.Switch, depth: u32) void {
        const head = b.node(.choice, lineOf(sw.span), mem.print("switch ({s})", .{sourceText(sw.subject.span)}), depth);
        b.scanner(head).expr(sw.subject);
        var done: Pends = .empty;
        for (sw.arms) |a| {
            var label: []const u8 = "";
            for (a.patterns) |p| {
                const one = sourceText(p.span);
                label = if (label.len == 0) one else mem.print("{s}, {s}", .{ label, one });
            }
            b.from(head, shown(label, label_columns));
            b.arm(a.body, depth + 1);
            done.appendSlice(mem.gpa, b.take()) catch oom();
        }
        if (sw.else_) |body| {
            b.from(head, "else");
            b.arm(body, depth + 1);
            done.appendSlice(mem.gpa, b.take()) catch oom();
        }
        b.open = .empty;
        b.also(done.items);
    }

    fn arm(b: *Builder, body: ast.ArmBody, depth: u32) void {
        switch (body) {
            .block => |list| b.stmts(list, depth),
            .expr => |e| {
                if (e.kind == .switch_) return b.switchOn(e.kind.switch_, depth);
                const id = b.node(.step, lineOf(e.span), sourceText(e.span), depth);
                b.scanner(id).expr(e);
                b.ending(e);
            },
        }
    }

    /// `error(...)` and `exit(...)` do not come back.
    fn ending(b: *Builder, e: *const ast.Expr) void {
        if (e.kind != .call or e.kind.call.callee.kind != .ident) return;
        const name = e.kind.call.callee.kind.ident;
        if (std.mem.eql(u8, name, "error")) b.jump(.raise, null, b.take());
        if (std.mem.eql(u8, name, "exit")) b.jump(.exit, null, b.take());
    }

    /// A `switch` used as a value is drawn before the statement that takes it
    /// when it is the whole value, or has arms that can leave.
    fn valueSwitches(b: *Builder, e: *const ast.Expr, whole: bool, depth: u32) void {
        switch (e.kind) {
            .switch_ => |sw| {
                var blocks = if (sw.else_) |x| x == .block else false;
                for (sw.arms) |a| {
                    if (a.body == .block) blocks = true;
                }
                if (whole or blocks) b.switchOn(sw, depth);
            },
            .unary => |u| b.valueSwitches(u.e, false, depth),
            .binary => |x| {
                b.valueSwitches(x.l, false, depth);
                b.valueSwitches(x.r, false, depth);
            },
            .call => |c| for (c.args) |a| b.valueSwitches(a, false, depth),
            .array => |items| for (items) |a| b.valueSwitches(a, false, depth),
            .map => |entries| for (entries) |m| b.valueSwitches(m.value, false, depth),
            else => {},
        }
    }

    /// A statement that takes a `switch`'s value does not repeat the switch,
    /// which is drawn just above it.
    fn takes(s: ast.Stmt, value: ?*const ast.Expr) []const u8 {
        const v = value orelse return sourceText(s.span);
        if (v.kind != .switch_) return sourceText(s.span);
        const before = sourceText(.{ .file = s.span.file, .start = s.span.start, .end = v.kind.switch_.span.start });
        return mem.print("{s} (the value above)", .{before});
    }

    fn commands(b: *Builder, cl: *const ast.CommandList, depth: u32) void {
        const n = cl.rest.len + 1;
        // The edges waiting for each part of an `&&` / `||` list.
        const waiting = mem.gpa.alloc(Pends, n) catch oom();
        @memset(waiting, .empty);
        var done: Pends = .empty;
        for (0..n) |i| {
            const p = if (i == 0) cl.first else cl.rest[i - 1].p;
            if (i > 0) {
                b.open = .empty;
                b.also(waiting[i].items);
            }
            var text = sourceText(.{ .file = p.span.file, .start = p.span.start, .end = p.span.end });
            if (cl.background and i == n - 1 and !std.mem.endsWith(u8, text, "&")) text = mem.print("{s} &", .{text});
            const id = b.node(if (n > 1 and i < n - 1) .choice else .step, lineOf(p.span), text, depth);
            var scan = b.scanner(id);
            scan.pipeline(p);
            if (i > 0) if (cl.rest[i - 1].stmt) |tail| scan.stmt(tail.*);
            if (leavesShell(p) and !cl.background) {
                b.jump(.exit, null, b.take());
                continue;
            }
            if (i > 0) if (cl.rest[i - 1].stmt) |tail| switch (tail.kind) {
                .break_, .continue_ => |label| {
                    b.jump(if (tail.kind == .break_) .break_ else .continue_, label, b.take());
                    continue;
                },
                .return_ => {
                    b.jump(.return_, null, b.take());
                    continue;
                },
                else => {},
            };
            b.open = .empty;
            // `&&` parts run after success, `||` parts after failure.
            for ([_]bool{ true, false }) |ok| {
                const next: ?usize = for (i + 1..n) |j| {
                    if (cl.rest[j - 1].and_ == ok) break j;
                } else null;
                const label: []const u8 = if (n == 1 or i == n - 1) "" else if (ok) "ok" else "fails";
                add(Pend, if (next) |j| &waiting[j] else &done, .{ .from = id, .label = label });
            }
        }
        b.open = .empty;
        b.also(done.items);
    }

    fn leavesShell(p: ast.Pipeline) bool {
        if (p.cmds.len != 1 or p.cmds[0].words.len == 0) return false;
        const parts = p.cmds[0].words[0].parts;
        return parts.len == 1 and parts[0] == .text and !parts[0].text.quoted and std.mem.eql(u8, parts[0].text.s, "exit");
    }

    fn condText(c: ast.Cond) []const u8 {
        return switch (c) {
            .expr => |e| mem.print("({s})", .{sourceText(e.span)}),
            .cmd => |cl| sourceText(cl.span),
        };
    }

    fn condLine(c: ast.Cond) u32 {
        return switch (c) {
            .expr => |e| lineOf(e.span),
            .cmd => |cl| lineOf(cl.span),
        };
    }

    fn stmt(b: *Builder, s: ast.Stmt, depth: u32) void {
        const line = lineOf(s.span);
        switch (s.kind) {
            // Declarations are not steps; functions get charts of their own.
            .fn_decl, .class_decl, .enum_decl, .test_ => {},
            .defer_ => unreachable,
            .block => |list| b.stmts(list, depth),
            .if_ => |i| {
                const c = b.node(.choice, line, mem.print("if {s}", .{condText(i.cond)}), depth);
                b.scanner(c).cond(i.cond);
                b.from(c, "yes");
                b.stmts(i.then, depth + 1);
                const then = b.take();
                b.from(c, "no");
                if (i.else_) |e| {
                    // `else if` chains stay at one depth.
                    const chain = e.len == 1 and e[0].kind == .if_;
                    b.stmts(e, if (chain) depth else depth + 1);
                }
                b.also(then);
            },
            .while_ => |w| {
                const forever = w.cond == .expr and w.cond.expr.kind == .bool_ and w.cond.expr.kind.bool_;
                const label = if (w.label) |l| mem.print("{s}: ", .{l}) else "";
                const c = b.node(if (forever) .step else .choice, line, mem.print("{s}while {s}", .{ label, condText(w.cond) }), depth);
                b.scanner(c).cond(w.cond);
                b.loop(w.label, w.body, c, if (forever) "" else "yes", if (forever) null else "no", depth);
            },
            .for_in => |f| {
                const label = if (f.label) |l| mem.print("{s}: ", .{l}) else "";
                const over = if (f.to) |to| mem.print("{s}..{s}", .{ sourceText(f.iter.span), sourceText(to.span) }) else sourceText(f.iter.span);
                const c = b.node(.choice, line, mem.print("{s}for ({s} in {s})", .{ label, f.name, over }), depth);
                var scan = b.scanner(c);
                scan.expr(f.iter);
                if (f.to) |to| scan.expr(to);
                b.loop(f.label, f.body, c, "next", "done", depth);
            },
            .for_c => |f| {
                const label = if (f.label) |l| mem.print("{s}: ", .{l}) else "";
                if (f.init) |i| {
                    const id = b.node(.step, lineOf(i.span), sourceText(i.span), depth);
                    b.scanner(id).stmt(i.*);
                }
                const cond = if (f.cond) |c| sourceText(c.span) else "";
                const c = b.node(if (f.cond == null) .step else .choice, line, mem.print("{s}for (; {s};)", .{ label, cond }), depth);
                if (f.cond) |ce| b.scanner(c).expr(ce);
                const frame = b.push(.{ .loop = .{ .label = f.label } });
                b.from(c, if (f.cond == null) "" else "yes");
                b.stmts(f.body, depth + 1);
                b.pop();
                b.also(frame.loop.continues.items);
                if (f.step) |st| {
                    const id = b.node(.step, lineOf(st.span), sourceText(st.span), depth + 1);
                    b.scanner(id).stmt(st.*);
                }
                b.connect(b.take(), c);
                if (f.cond != null) b.from(c, "done");
                b.also(frame.loop.breaks.items);
            },
            .break_, .continue_ => |label| {
                _ = b.node(.step, line, sourceText(s.span), depth);
                b.jump(if (s.kind == .break_) .break_ else .continue_, label, b.take());
            },
            .return_ => |v| {
                if (v) |e| b.valueSwitches(e, true, depth);
                const id = b.node(.step, line, takes(s, v), depth);
                if (v) |e| b.scanValue(id, e);
                b.jump(.return_, null, b.take());
            },
            .try_ => |t| {
                if (t.finally_) |f| {
                    // `finally` is a keyword with no node of its own: take
                    // the line of what it runs.
                    const at = if (f.len > 0) lineOf(f[0].span) else line;
                    b.protected(.{ .try_ = s }, f, "finally", at, depth);
                } else b.tryCatch(s, depth);
            },
            .subshell => |list| {
                _ = b.node(.mark, line, "subshell (its own process)", depth);
                const frame = b.push(.{ .subshell = .{} });
                b.stmts(list, depth + 1);
                b.pop();
                b.also(frame.subshell.leaves.items);
                const end = b.node(.mark, line, "end of subshell", depth);
                if (frame.subshell.failed) {
                    var p: Pends = .empty;
                    add(Pend, &p, .{ .from = end, .label = "if it failed" });
                    b.jump(.raise, null, p.items);
                }
            },
            .var_decl => |v| {
                b.valueSwitches(v.init, true, depth);
                const id = b.node(.step, line, takes(s, v.init), depth);
                b.scanValue(id, v.init);
            },
            .unpack => |u| {
                b.valueSwitches(u.init, true, depth);
                const id = b.node(.step, line, takes(s, u.init), depth);
                b.scanValue(id, u.init);
            },
            .assign => |a| {
                if (a.value) |v| b.valueSwitches(v, true, depth);
                const id = b.node(.step, line, takes(s, a.value), depth);
                b.scanner(id).expr(a.target);
                if (a.value) |v| b.scanValue(id, v);
            },
            .yield_ => |e| {
                b.valueSwitches(e, true, depth);
                const id = b.node(.step, line, takes(s, e), depth);
                b.scanValue(id, e);
            },
            .expr => |e| {
                if (e.kind == .switch_) return b.switchOn(e.kind.switch_, depth);
                b.valueSwitches(e, false, depth);
                const id = b.node(.step, line, sourceText(s.span), depth);
                b.scanner(id).expr(e);
                b.ending(e);
            },
            .command => |cl| b.commands(cl, depth),
            .import => _ = b.node(.step, line, sourceText(s.span), depth),
            .show => |x| {
                const id = b.node(.step, line, sourceText(s.span), depth);
                b.scanner(id).expr(x.e);
            },
        }
    }

    /// The body of a `while` or `for (x in ...)` whose test is node `head`.
    fn loop(b: *Builder, label: ?[]const u8, body: []const ast.Stmt, head: u32, enter: []const u8, leave: ?[]const u8, depth: u32) void {
        const frame = b.push(.{ .loop = .{ .label = label } });
        b.from(head, enter);
        b.stmts(body, depth + 1);
        b.pop();
        b.also(frame.loop.continues.items);
        b.connect(b.take(), head);
        if (leave) |l| b.from(head, l);
        b.also(frame.loop.breaks.items);
    }
};

fn jumpName(k: JumpKind) []const u8 {
    return switch (k) {
        .break_ => "break",
        .continue_ => "continue",
        .return_ => "return",
        .raise => "error",
        .exit => "exit",
    };
}

fn sameLabel(a: ?[]const u8, b: ?[]const u8) bool {
    if (a == null or b == null) return a == null and b == null;
    return std.mem.eql(u8, a.?, b.?);
}

fn build(title: []const u8, name: []const u8, line: u32, body: []const ast.Stmt, in_function: bool) Chart {
    var b: Builder = .{ .chart = .{ .title = shown(title, 2 * text_columns), .name = name, .line = line } };
    _ = b.node(.terminal, 0, "start", 0);
    b.stmts(body, 0);
    b.also(b.returns.items);
    if (b.open.items.len > 0) _ = b.node(.terminal, 0, if (in_function) "return" else "end", 0);
    b.open = .empty;
    if (b.raises.items.len > 0) {
        b.also(b.raises.items);
        _ = b.node(.terminal, 0, if (in_function) "error, to the caller" else "stops with an error", 0);
        b.open = .empty;
    }
    if (b.exits.items.len > 0) {
        b.also(b.exits.items);
        _ = b.node(.terminal, 0, "exit", 0);
    }
    return b.chart;
}

// -------------------------------------------------------------- collecting

const Collector = struct {
    charts: std.ArrayList(Chart) = .empty,
    /// Only note which names the script declares; draw nothing yet.
    index_only: bool = false,

    fn function(c: *Collector, d: *const ast.FnDecl, name: []const u8, class: []const u8) void {
        if (c.index_only) {
            if (class.len > 0) known_methods.put(mem.gpa, d.name, {}) catch oom() else known_fns.put(mem.gpa, d.name, {}) catch oom();
            c.walk(d.body, mem.print("{s}.", .{name}));
            return;
        }
        var params: []const u8 = "";
        for (d.params, 0..) |p, i| {
            params = mem.print("{s}{s}{s}{s}{s}", .{ params, if (i > 0) ", " else "", if (p.rest) "..." else "", p.name, if (p.default != null) " = ..." else "" });
        }
        var chart = build(mem.print("fn {s}({s})", .{ name, params }), name, lineOf(d.span), d.body, true);
        chart.class = class;
        chart.is_method = class.len > 0;
        add(Chart, &c.charts, chart);
        c.walk(d.body, mem.print("{s}.", .{name}));
    }

    /// Find the functions, methods and tests declared anywhere in `list`.
    fn walk(c: *Collector, list: []const ast.Stmt, prefix: []const u8) void {
        for (list) |s| switch (s.kind) {
            .fn_decl => |d| c.function(d, mem.print("{s}{s}", .{ prefix, d.name }), ""),
            .class_decl => |cl| {
                if (c.index_only) known_classes.put(mem.gpa, cl.name, {}) catch oom();
                for (cl.methods) |m| c.function(m, mem.print("{s}{s}.{s}", .{ prefix, cl.name, m.name }), cl.name);
            },
            // `var f = name`: calls of `f` are calls of `name`.
            .var_decl => |v| if (c.index_only and v.init.kind == .ident) aliases.put(mem.gpa, v.name, v.init.kind.ident) catch oom(),
            .assign => |a| if (c.index_only and a.op == .set and a.target.kind == .ident) {
                if (a.value) |v| if (v.kind == .ident) aliases.put(mem.gpa, a.target.kind.ident, v.kind.ident) catch oom();
            },
            .test_ => |t| {
                if (!c.index_only) add(Chart, &c.charts, build(mem.print("test \"{s}\"", .{t.name}), "", lineOf(s.span), t.body, true));
                c.walk(t.body, prefix);
            },
            .block, .defer_, .subshell => |b| c.walk(b, prefix),
            .if_ => |i| {
                c.walk(i.then, prefix);
                if (i.else_) |e| c.walk(e, prefix);
            },
            .while_ => |w| c.walk(w.body, prefix),
            .for_in => |f| c.walk(f.body, prefix),
            .for_c => |f| c.walk(f.body, prefix),
            .try_ => |t| {
                c.walk(t.body, prefix);
                for (t.catches) |x| c.walk(x.body, prefix);
                if (t.finally_) |f| c.walk(f, prefix);
            },
            .expr => |e| if (e.kind == .switch_) {
                for (e.kind.switch_.arms) |a| {
                    if (a.body == .block) c.walk(a.body.block, prefix);
                }
                if (e.kind.switch_.else_) |x| {
                    if (x == .block) c.walk(x.block, prefix);
                }
            },
            else => {},
        };
    }
};

// ------------------------------------------------------------------- calls

/// How a name was used where a node calls or mentions a function.
const RefKind = enum { call, value, member };
const CallRef = struct { node: u32, name: []const u8, base: []const u8 = "", kind: RefKind, line: u32 };

/// What a connector means. `indirect` is a call through a variable that holds
/// a function, or through a method of a class that cannot be known.
pub const EdgeKind = enum { direct, callback, indirect };
const CallEdge = struct { from: usize, node: u32, to: usize, kind: EdgeKind, line: u32, number: u32 = 0 };

/// The names a script declares, found before any chart is built so that only
/// the calls that can matter are kept.
var known_fns: std.StringHashMapUnmanaged(void) = .empty;
var known_methods: std.StringHashMapUnmanaged(void) = .empty;
var known_classes: std.StringHashMapUnmanaged(void) = .empty;
/// `var f = name`: the name a variable was given.
var aliases: std.StringHashMapUnmanaged([]const u8) = .empty;

fn resetIndex() void {
    known_fns = .empty;
    known_methods = .empty;
    known_classes = .empty;
    aliases = .empty;
}

fn isKnown(n: []const u8) bool {
    if (known_fns.contains(n) or known_classes.contains(n)) return true;
    if (aliases.get(n)) |target| return known_fns.contains(target);
    return false;
}

/// Reads what a node shows for the functions it calls.
const Scan = struct {
    out: *std.ArrayList(CallRef),
    node: u32,

    fn ref(s: *const Scan, kind: RefKind, name: []const u8, base: []const u8, span: ast.Span) void {
        add(CallRef, s.out, .{ .node = s.node, .name = name, .base = base, .kind = kind, .line = lineOf(span) });
    }

    fn cond(s: *const Scan, c: ast.Cond) void {
        switch (c) {
            .expr => |e| s.expr(e),
            .cmd => |cl| s.cmdList(cl),
        }
    }

    fn expr(s: *const Scan, e: *const ast.Expr) void {
        switch (e.kind) {
            .null_, .bool_, .int, .float, .shell_var, .last_status => {},
            .str => |parts| for (parts) |p| switch (p) {
                .expr => |x| s.expr(x),
                .lit => {},
            },
            .ident => |n| if (isKnown(n)) s.ref(.value, n, "", e.span),
            .array => |items| for (items) |x| s.expr(x),
            .map => |entries| for (entries) |m| {
                s.expr(m.key);
                s.expr(m.value);
            },
            .unary => |u| s.expr(u.e),
            .binary => |b| {
                s.expr(b.l);
                s.expr(b.r);
            },
            .ternary => |t| {
                s.expr(t.c);
                s.expr(t.a);
                s.expr(t.b);
            },
            .named => |n| s.expr(n.value),
            .call => |c| {
                switch (c.callee.kind) {
                    .ident => |n| if (isKnown(n)) s.ref(.call, n, "", e.span),
                    .member => |m| {
                        const base = if (m.obj.kind == .ident) m.obj.kind.ident else "";
                        if (known_methods.contains(m.name)) s.ref(.member, m.name, base, e.span);
                        s.expr(m.obj);
                    },
                    else => s.expr(c.callee),
                }
                for (c.args) |a| s.expr(a);
            },
            .index => |i| {
                s.expr(i.obj);
                s.expr(i.idx);
            },
            .slice => |sl| {
                s.expr(sl.obj);
                if (sl.lo) |x| s.expr(x);
                if (sl.hi) |x| s.expr(x);
            },
            .member => |m| s.expr(m.obj),
            // An anonymous function runs where it is called; its calls are shown here.
            .fn_ => |d| s.stmts(d.body),
            .cmd_sub => |c| s.cmdList(c.list),
            .status, .capture => |l| s.cmdList(l),
            .switch_ => |sw| {
                s.expr(sw.subject);
                for (sw.arms) |a| s.arm(a.body);
                if (sw.else_) |x| s.arm(x);
            },
            .formatted => |f| s.expr(f.value),
            .subshell => |b| s.stmts(b),
            .source => |x| {
                s.cmdList(x.list);
                if (x.input) |i| s.expr(i);
            },
            .pipe_name => |p| {
                s.expr(p.source);
                if (isKnown(p.name)) s.ref(.call, p.name, "", e.span);
            },
            .stage => |st| {
                s.expr(st.input);
                for (st.args) |a| s.expr(a);
            },
            .collected => |x| s.expr(x),
        }
    }

    fn arm(s: *const Scan, body: ast.ArmBody) void {
        switch (body) {
            .expr => |e| s.expr(e),
            .block => |list| s.stmts(list),
        }
    }

    fn word(s: *const Scan, w: ast.Word) void {
        for (w.parts) |part| switch (part) {
            .text, .var_, .tilde => {},
            .expr, .splice => |x| s.expr(x),
            .cmd_sub => |c| s.cmdList(c.list),
        };
    }

    fn command(s: *const Scan, c: ast.Command) void {
        // A function of that name is what a command word runs.
        if (c.words.len > 0) {
            const w = c.words[0];
            if (w.parts.len == 1 and w.parts[0] == .text and !w.parts[0].text.quoted and isKnown(w.parts[0].text.s)) {
                s.ref(.call, w.parts[0].text.s, "", w.span);
            }
        }
        for (c.words) |w| s.word(w);
        for (c.redirs) |r| if (r.target) |t| s.word(t);
        for (c.assigns) |a| s.word(a.value);
    }

    fn pipeline(s: *const Scan, p: ast.Pipeline) void {
        for (p.cmds) |c| s.command(c);
    }

    fn cmdList(s: *const Scan, l: *const ast.CommandList) void {
        s.pipeline(l.first);
        for (l.rest) |ch| {
            s.pipeline(ch.p);
            if (ch.stmt) |st| s.stmt(st.*);
        }
    }

    fn stmts(s: *const Scan, list_: []const ast.Stmt) void {
        for (list_) |st| s.stmt(st);
    }

    fn stmt(s: *const Scan, st: ast.Stmt) void {
        switch (st.kind) {
            .var_decl => |v| s.expr(v.init),
            .unpack => |u| s.expr(u.init),
            .assign => |a| {
                s.expr(a.target);
                if (a.value) |v| s.expr(v);
            },
            .if_ => |i| {
                s.cond(i.cond);
                s.stmts(i.then);
                if (i.else_) |e| s.stmts(e);
            },
            .while_ => |w| {
                s.cond(w.cond);
                s.stmts(w.body);
            },
            .for_in => |f| {
                s.expr(f.iter);
                if (f.to) |t| s.expr(t);
                s.stmts(f.body);
            },
            .for_c => |f| {
                if (f.init) |x| s.stmt(x.*);
                if (f.cond) |c| s.expr(c);
                if (f.step) |x| s.stmt(x.*);
                s.stmts(f.body);
            },
            .fn_decl, .class_decl, .enum_decl, .test_, .import, .break_, .continue_ => {},
            .return_ => |v| if (v) |e| s.expr(e),
            .yield_ => |e| s.expr(e),
            .defer_, .subshell, .block => |b| s.stmts(b),
            .try_ => |t| {
                s.stmts(t.body);
                for (t.catches) |c| s.stmts(c.body);
                if (t.finally_) |f| s.stmts(f);
            },
            .expr => |e| s.expr(e),
            .command => |cl| s.cmdList(cl),
            .show => |x| s.expr(x.e),
        }
    }
};

/// The chart whose function `name` is, as seen from the chart named `from`:
/// a function nested in it, then in what holds it, then a top-level one.
/// Methods have no bare name.
fn lookupFn(charts: []const Chart, from: []const u8, name: []const u8) ?usize {
    var scope = from;
    while (true) {
        const want = if (scope.len > 0) mem.print("{s}.{s}", .{ scope, name }) else name;
        for (charts, 0..) |c, i| {
            if (!c.is_method and c.name.len > 0 and std.mem.eql(u8, c.name, want)) return i;
        }
        if (scope.len == 0) return null;
        scope = if (std.mem.lastIndexOfScalar(u8, scope, '.')) |dot| scope[0..dot] else "";
    }
}

fn methodChart(charts: []const Chart, class: []const u8, name: []const u8) ?usize {
    for (charts, 0..) |c, i| {
        if (c.is_method and std.mem.eql(u8, c.class, class) and std.mem.endsWith(u8, c.name, name) and
            c.name.len > name.len and c.name[c.name.len - name.len - 1] == '.') return i;
    }
    return null;
}

fn addEdge(list: *std.ArrayList(CallEdge), e: CallEdge) void {
    for (list.items) |x| {
        if (x.from == e.from and x.node == e.node and x.to == e.to and x.kind == e.kind) return;
    }
    add(CallEdge, list, e);
}

/// Every call the charts make to each other, in the order the charts and
/// their nodes come.
fn resolve(charts: []const Chart) []CallEdge {
    var out: std.ArrayList(CallEdge) = .empty;
    for (charts, 0..) |ch, ci| {
        for (ch.calls.items) |r| {
            switch (r.kind) {
                .call, .value => {
                    const kind: EdgeKind = if (r.kind == .value) .callback else .direct;
                    if (lookupFn(charts, ch.name, r.name)) |t| {
                        addEdge(&out, .{ .from = ci, .node = r.node, .to = t, .kind = kind, .line = r.line });
                    } else if (known_classes.contains(r.name)) {
                        // `Name(...)` builds an object: its `init`, when there is one.
                        if (methodChart(charts, r.name, "init")) |t| addEdge(&out, .{ .from = ci, .node = r.node, .to = t, .kind = kind, .line = r.line });
                    } else if (aliases.get(r.name)) |target| {
                        if (lookupFn(charts, ch.name, target)) |t| addEdge(&out, .{ .from = ci, .node = r.node, .to = t, .kind = .indirect, .line = r.line });
                    }
                },
                .member => {
                    // `Class.method(...)` is exact; `self.method(...)` is this class.
                    if (known_classes.contains(r.base)) {
                        if (methodChart(charts, r.base, r.name)) |t| {
                            addEdge(&out, .{ .from = ci, .node = r.node, .to = t, .kind = .direct, .line = r.line });
                            continue;
                        }
                    }
                    if (std.mem.eql(u8, r.base, "self") and ch.class.len > 0) {
                        if (methodChart(charts, ch.class, r.name)) |t| {
                            addEdge(&out, .{ .from = ci, .node = r.node, .to = t, .kind = .direct, .line = r.line });
                            continue;
                        }
                    }
                    // Any object: every class that has such a method, when few do.
                    var found: usize = 0;
                    for (charts) |c| {
                        if (c.is_method and std.mem.endsWith(u8, c.name, r.name) and c.name.len > r.name.len and c.name[c.name.len - r.name.len - 1] == '.') found += 1;
                    }
                    if (found == 0 or found > 3) continue;
                    for (charts, 0..) |c, t| {
                        if (c.is_method and std.mem.endsWith(u8, c.name, r.name) and c.name.len > r.name.len and c.name[c.name.len - r.name.len - 1] == '.') {
                            addEdge(&out, .{ .from = ci, .node = r.node, .to = t, .kind = .indirect, .line = r.line });
                        }
                    }
                },
            }
        }
    }
    return out.items;
}

/// Number the calls in the order a run meets them: the top level's nodes in
/// source order, going into each function the first time it is called.
fn numberCalls(charts: []const Chart, edges: []CallEdge, main: ?usize) void {
    const seen = mem.gpa.alloc(bool, charts.len) catch oom();
    @memset(seen, false);
    var counter: u32 = 0;
    const walker = struct {
        fn go(cs: []const Chart, es: []CallEdge, visited: []bool, count: *u32, ci: usize) void {
            visited[ci] = true;
            for (0..cs[ci].nodes.items.len) |n| {
                for (es) |*e| {
                    if (e.from != ci or e.node != n) continue;
                    count.* += 1;
                    e.number = count.*;
                    if (!visited[e.to]) go(cs, es, visited, count, e.to);
                }
            }
        }
    };
    if (main) |m| walker.go(charts, edges, seen, &counter, m);
}

// ----------------------------------------------------------------- placing

/// A row of the drawing: what is on it, left of the rails.
const Row = struct {
    /// The node whose box this row holds.
    box: ?u32 = null,
    /// Columns used from the left; a line to a rail starts here.
    used: usize = 0,
    left: []const u8 = "",
    /// The rail this row joins, and whether it arrives (`v<--+`) there.
    rail: ?usize = null,
};

const Rail = struct { to: u32, low: usize, high: usize, column: usize = 0 };

const Placed = struct {
    chart: *const Chart,
    rows: std.ArrayList(Row) = .empty,
    rails: std.ArrayList(Rail) = .empty,
    /// The column of the line that runs straight down.
    spine: usize = 0,
    /// The column of the first rail.
    rail_base: usize = 0,
    /// Row of each node's box, of its arrival, and of each edge's start.
    box_row: []usize = &.{},
    arrive_row: []usize = &.{},
    edge_row: []usize = &.{},
    /// Right edge of each node's box, and the last row of its ways out.
    box_end: []usize = &.{},
    last_row: []usize = &.{},
    /// The rail that arrives at each node.
    rail_of: []?usize = &.{},

    const rail_step = 3;

    fn width_(p: *const Placed) usize {
        var columns: usize = 0;
        for (p.rails.items) |r| columns = @max(columns, r.column + 1);
        var w = p.rail_base + columns * rail_step;
        for (p.rows.items) |r| w = @max(w, r.used);
        return w;
    }
};

fn indentOf(n: Node) usize {
    // `@min` with a constant gives a type just wide enough for it.
    return 2 * @as(usize, @min(n.depth, max_indent));
}

fn brackets(s: Shape) [2][]const u8 {
    return switch (s) {
        .step => .{ "[ ", " ]" },
        .choice => .{ "< ", " >" },
        .terminal => .{ "( ", " )" },
        .mark => .{ "{ ", " }" },
    };
}

fn spaces(n: usize) []const u8 {
    const s = mem.gpa.alloc(u8, n) catch oom();
    @memset(s, ' ');
    return s;
}

fn isStraight(e: Edge) bool {
    return e.to == e.from + 1;
}

fn place(chart: *const Chart) Placed {
    var p: Placed = .{ .chart = chart };
    var deepest: usize = 0;
    for (chart.nodes.items) |n| deepest = @max(deepest, indentOf(n));
    p.spine = deepest + 3;
    const n = chart.nodes.items.len;
    p.box_row = mem.gpa.alloc(usize, n) catch oom();
    p.arrive_row = mem.gpa.alloc(usize, n) catch oom();
    p.box_end = mem.gpa.alloc(usize, n) catch oom();
    p.last_row = mem.gpa.alloc(usize, n) catch oom();
    p.edge_row = mem.gpa.alloc(usize, chart.edges.items.len) catch oom();

    // The edges that need rails, grouped by where they start.
    const out = mem.gpa.alloc(std.ArrayList(usize), n) catch oom();
    @memset(out, .empty);
    const jumped = mem.gpa.alloc(bool, n) catch oom();
    @memset(jumped, false);
    const straight = mem.gpa.alloc(?usize, n) catch oom();
    @memset(straight, null);
    for (chart.edges.items, 0..) |e, i| {
        if (isStraight(e)) {
            straight[e.to] = i;
        } else {
            add(usize, &out[e.from], i);
            jumped[e.to] = true;
        }
    }

    var widest: usize = 0;
    for (chart.nodes.items, 0..) |node, i| {
        // The row above the box: the way in.
        if (i > 0) {
            const s = straight[i];
            const label = if (s) |e| chart.edges.items[e].label else "";
            const text = if (label.len > 0) mem.print("{s}| {s}", .{ spaces(p.spine), label }) else if (s != null) mem.print("{s}|", .{spaces(p.spine)}) else "";
            add(Row, &p.rows, .{ .left = text, .used = width.of(text) });
            if (jumped[i]) {
                // Always below a row of its own, which shows with a line or
                // a gap whether the box above also leads here.
                p.arrive_row[i] = p.rows.items.len;
                add(Row, &p.rows, .{ .left = mem.print("{s}v<", .{spaces(p.spine)}), .used = p.spine + 2 });
            }
        }

        const b = brackets(node.shape);
        var inner = node.text;
        const least = p.spine + 2;
        const have = indentOf(node) + 4 + width.of(inner);
        if (have < least) inner = mem.print("{s}{s}", .{ inner, spaces(least - have) });
        const box = mem.print("{s}{s}{s}{s}", .{ spaces(indentOf(node)), b[0], inner, b[1] });
        p.box_end[i] = width.of(box);
        p.box_row[i] = p.rows.items.len;
        add(Row, &p.rows, .{ .box = @intCast(i), .left = box, .used = p.box_end[i] });

        // Ways out that are not straight down: the first beside the box, the
        // rest hanging below it.
        const falls = i + 1 < n and straight[i + 1] != null;
        for (out[i].items, 0..) |e, k| {
            const label = chart.edges.items[e].label;
            var row = p.box_row[i];
            if (k > 0) {
                row = p.rows.items.len;
                const joint: []const u8 = if (falls or k + 1 < out[i].items.len) "+" else "`";
                add(Row, &p.rows, .{ .left = mem.print("{s}{s}", .{ spaces(p.spine), joint }), .used = p.spine + 1 });
            }
            const r = &p.rows.items[row];
            if (label.len > 0) {
                r.left = mem.print("{s}- {s} ", .{ r.left, label });
                r.used = width.of(r.left);
            }
            p.edge_row[e] = row;
        }
        p.last_row[i] = p.rows.items.len - 1;
    }
    for (p.rows.items) |r| widest = @max(widest, r.used);
    p.rail_base = widest + 3;

    // One rail for each node that is jumped to, short ones innermost.
    const rail_of = mem.gpa.alloc(?usize, n) catch oom();
    @memset(rail_of, null);
    p.rail_of = rail_of;
    for (chart.edges.items, 0..) |e, i| {
        if (isStraight(e)) continue;
        const row = p.edge_row[i];
        if (rail_of[e.to]) |r| {
            const rail = &p.rails.items[r];
            rail.low = @min(rail.low, row);
            rail.high = @max(rail.high, row);
        } else {
            const arrive = p.arrive_row[e.to];
            rail_of[e.to] = p.rails.items.len;
            add(Rail, &p.rails, .{ .to = e.to, .low = @min(row, arrive), .high = @max(row, arrive) });
        }
    }
    const order = mem.gpa.alloc(usize, p.rails.items.len) catch oom();
    for (order, 0..) |*o, i| o.* = i;
    std.mem.sort(usize, order, p.rails.items, struct {
        fn less(rails: []Rail, a: usize, b: usize) bool {
            const x = rails[a].high - rails[a].low;
            const y = rails[b].high - rails[b].low;
            return if (x != y) x < y else rails[a].low < rails[b].low;
        }
    }.less);
    // Rails sharing a column keep a row between them.
    var columns: std.ArrayList(std.ArrayList(usize)) = .empty;
    for (order) |r| {
        const rail = &p.rails.items[r];
        const free: ?usize = for (columns.items, 0..) |taken, c| {
            const clash = for (taken.items) |o| {
                const other = p.rails.items[o];
                if (rail.low <= other.high + 1 and other.low <= rail.high + 1) break true;
            } else false;
            if (!clash) break c;
        } else null;
        const c = free orelse blk: {
            add(std.ArrayList(usize), &columns, .empty);
            break :blk columns.items.len - 1;
        };
        add(usize, &columns.items[c], r);
        rail.column = c;
    }
    for (chart.edges.items, 0..) |e, i| {
        if (!isStraight(e)) p.rows.items[p.edge_row[i]].rail = rail_of[e.to];
    }
    for (p.rails.items, 0..) |rail, i| p.rows.items[p.arrive_row[rail.to]].rail = i;
    return p;
}

// ------------------------------------------------------------------- ascii

fn drawAscii(out: *std.ArrayList(u8), p: *const Placed) void {
    const chart = p.chart;
    var number: usize = 1;
    for (chart.nodes.items) |n| number = @max(number, std.fmt.count("{d}", .{n.line}));
    var columns: usize = 0;
    for (p.rails.items) |r| columns = @max(columns, r.column + 1);

    // The rows just above an edge that leads back up, by rail.
    var upward: std.AutoHashMapUnmanaged(u64, void) = .empty;
    for (chart.edges.items, 0..) |e, k| {
        if (isStraight(e) or p.edge_row[k] <= p.arrive_row[e.to]) continue;
        upward.put(mem.gpa, @as(u64, p.edge_row[k] - 1) << 32 | p.rail_of[e.to].?, {}) catch oom();
    }

    for (p.rows.items, 0..) |row, y| {
        var line: std.ArrayList(u8) = .empty;
        const gutter = mem.gpa.alloc(u8, number + 2) catch oom();
        @memset(gutter, ' ');
        if (row.box) |b| {
            const l = chart.nodes.items[b].line;
            if (l > 0) {
                const t = mem.print("{d}", .{l});
                @memcpy(gutter[number - t.len ..][0..t.len], t);
            }
        }
        line.appendSlice(mem.gpa, gutter) catch oom();
        line.appendSlice(mem.gpa, row.left) catch oom();

        // The rail area, from the end of what is on the left.
        const total = p.rail_base + columns * Placed.rail_step;
        const cells = mem.gpa.alloc(u8, total -| row.used) catch oom();
        @memset(cells, ' ');
        const at = struct {
            fn f(c: []u8, used: usize, x: usize) *u8 {
                return &c[x - used];
            }
        }.f;
        const target: ?usize = if (row.rail) |r| p.rail_base + p.rails.items[r].column * Placed.rail_step else null;
        if (target) |x| {
            var i = row.used;
            while (i < x) : (i += 1) at(cells, row.used, i).* = '-';
        }
        for (p.rails.items, 0..) |rail, i| {
            if (y < rail.low or y > rail.high) continue;
            const x = p.rail_base + rail.column * Placed.rail_step;
            if (x < row.used) continue;
            // Mark rails that lead back up.
            const up = upward.contains(@as(u64, y) << 32 | i);
            const joins = row.rail != null and row.rail.? == i;
            at(cells, row.used, x).* = if (joins) '+' else if (up) '^' else '|';
        }
        line.appendSlice(mem.gpa, cells) catch oom();
        out.appendSlice(mem.gpa, std.mem.trimEnd(u8, line.items, " ")) catch oom();
        add(u8, out, '\n');
    }
}

// --------------------------------------------------------------------- svg

const cell_w = 8;
const cell_h = 20;

fn escapeXml(s: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (s) |c| switch (c) {
        '&' => out.appendSlice(mem.gpa, "&amp;") catch oom(),
        '<' => out.appendSlice(mem.gpa, "&lt;") catch oom(),
        '>' => out.appendSlice(mem.gpa, "&gt;") catch oom(),
        '"' => out.appendSlice(mem.gpa, "&quot;") catch oom(),
        '\'' => out.appendSlice(mem.gpa, "&apos;") catch oom(),
        else => add(u8, &out, c),
    };
    return out.items;
}

fn emit(out: *std.ArrayList(u8), comptime fmt: []const u8, args: anytype) void {
    out.appendSlice(mem.gpa, mem.print(fmt, args)) catch oom();
}

/// Text that fits its columns whatever font the reader has.
fn svgText(out: *std.ArrayList(u8), x: usize, y: usize, s: []const u8, class: []const u8) void {
    const w = width.of(s);
    if (w == 0) return;
    emit(out, "<text x=\"{d}\" y=\"{d}\" class=\"{s}\" textLength=\"{d}\" lengthAdjust=\"spacingAndGlyphs\" xml:space=\"preserve\">{s}</text>\n", .{ x, y + 4, class, w * cell_w, escapeXml(s) });
}

fn drawSvg(out: *std.ArrayList(u8), p: *const Placed, top: usize, ox: usize) void {
    const chart = p.chart;
    const left = ox + 6 * cell_w;
    const X = struct {
        left: usize,
        fn of(self: @This(), column: usize) usize {
            return self.left + column * cell_w;
        }
    };
    const xs: X = .{ .left = left };
    const Y = struct {
        fn of(base: usize, row: usize) usize {
            return base + row * cell_h + cell_h / 2;
        }
    };
    const spine = xs.of(p.spine) + cell_w / 2;
    for (chart.edges.items, 0..) |e, i| {
        const from_y = Y.of(top, p.box_row[e.from]);
        if (isStraight(e)) {
            const low = p.last_row[e.from] + 1;
            emit(out, "<path class=\"edge\" d=\"M{d} {d}V{d}\" marker-end=\"url(#arrow)\"/>\n", .{ spine, from_y + 8, Y.of(top, p.box_row[e.to]) - 9 });
            svgText(out, spine + 6, Y.of(top, low), e.label, "label");
            continue;
        }
        const rail = p.rails.items[p.rail_of[e.to].?];
        const rx = xs.of(p.rail_base + rail.column * Placed.rail_step) + cell_w / 2;
        const sy = Y.of(top, p.edge_row[i]);
        const ay = Y.of(top, p.arrive_row[e.to]);
        const end = Y.of(top, p.box_row[e.to]) - 9;
        const beside = p.edge_row[i] == p.box_row[e.from];
        const sx = if (beside) xs.of(p.box_end[e.from]) else spine;
        if (!beside) emit(out, "<path class=\"edge\" d=\"M{d} {d}V{d}\"/>\n", .{ spine, from_y + 8, sy });
        emit(out, "<path class=\"edge\" d=\"M{d} {d}H{d}V{d}H{d}V{d}\" marker-end=\"url(#arrow)\"/>\n", .{ sx, sy, rx, ay, spine, end });
        // Below the line when it hangs under the box, clear of the box.
        svgText(out, sx + 12, if (beside) sy - 6 else sy + 7, e.label, "label");
    }
    for (chart.nodes.items, 0..) |n, i| {
        const y = Y.of(top, p.box_row[i]);
        const x = xs.of(indentOf(n));
        const w = xs.of(p.box_end[i]) - x;
        switch (n.shape) {
            .choice => emit(out, "<polygon class=\"choice\" points=\"{d},{d} {d},{d} {d},{d} {d},{d} {d},{d} {d},{d}\"/>\n", .{ x, y, x + 8, y - 9, x + w - 8, y - 9, x + w, y, x + w - 8, y + 9, x + 8, y + 9 }),
            .terminal => emit(out, "<rect class=\"terminal\" x=\"{d}\" y=\"{d}\" width=\"{d}\" height=\"18\" rx=\"9\"/>\n", .{ x, y - 9, w }),
            .step => emit(out, "<rect class=\"step\" x=\"{d}\" y=\"{d}\" width=\"{d}\" height=\"18\"/>\n", .{ x, y - 9, w }),
            .mark => emit(out, "<rect class=\"mark\" x=\"{d}\" y=\"{d}\" width=\"{d}\" height=\"18\" rx=\"3\"/>\n", .{ x, y - 9, w }),
        }
        svgText(out, x + 2 * cell_w, y, n.text, "code");
        if (n.line > 0) emit(out, "<text x=\"{d}\" y=\"{d}\" class=\"line\" text-anchor=\"end\">{d}</text>\n", .{ left - 8, y + 4, n.line });
    }
}

// ------------------------------------------------------------------ output

fn drawEdges(out: *std.ArrayList(u8), c: *const Chart) void {
    for (c.nodes.items, 0..) |n, i| emit(out, "node {d} line {d} {s}\n", .{ i, n.line, n.text });
    for (c.edges.items) |e| {
        emit(out, "edge {d} {d} {s}\n", .{ e.from, e.to, e.label });
    }
}

// -------------------------------------------------------------------- grid

pub const CallsMode = enum { on, off, numbers };

pub const Options = struct {
    /// Draw only this function or `Class.method`.
    only: ?[]const u8 = null,
    /// The width : height the SVG should have; null keeps one column.
    ratio: ?f64 = null,
    /// A number of columns instead of a ratio.
    columns: ?usize = null,
    calls: CallsMode = .on,
    /// What the picture is called: the script's file.
    name: []const u8 = "",
};

/// `16:9`, `4:3`, a decimal such as `1.6:1`, or `slide` or `paper`.
pub fn parseRatio(text: []const u8) ?f64 {
    if (std.mem.eql(u8, text, "slide")) return 16.0 / 9.0;
    if (std.mem.eql(u8, text, "paper")) return 297.0 / 210.0;
    const colon = std.mem.indexOfScalar(u8, text, ':') orelse return null;
    const w = std.fmt.parseFloat(f64, text[0..colon]) catch return null;
    const h = std.fmt.parseFloat(f64, text[colon + 1 ..]) catch return null;
    if (!(w > 0 and h > 0) or w > 1000 or h > 1000) return null;
    return w / h;
}

const pad = 12;
const vgap = 14;
const margin = 20;
const lane_w = 7;
const gutter_pad = 12;
const min_gutter = 24;
const chan_pad = 10;
const legend_row = 18;
const title_h = 26;
const palette = [_][]const u8{ "#d62728", "#1f77b4", "#2ca02c", "#9467bd", "#e6850e", "#0f9fb0", "#8c564b", "#d6409f" };

const Via = enum { same, top, bottom };

/// One connector, from a call node to the start of the function it calls.
const Route = struct {
    edge: usize,
    /// The gutter it leaves by and the one it arrives by: gutter g is right of column g-1.
    dg: usize,
    ag: usize,
    via: Via,
    /// Heights from the top of the blocks.
    y_dep: i32,
    y_arr: i32,
    lane1: usize = 0,
    lane2: usize = 0,
    chan: usize = 0,
};

const Geo = struct {
    k: usize,
    col_of: []usize,
    y_in_col: []usize,
    col_w: []usize,
    col_x: []usize,
    gutter_x: []usize,
    width: usize,
    height: usize,
    header_h: usize,
    top_h: usize,
    blocks_h: usize,
    routes: []Route,
    top_lanes: usize,
    legend_rows: usize,
};

/// What the layout needs to know about the charts.
const Plan = struct {
    placed: []const Placed,
    bw: []const usize,
    bh: []const usize,
    edges: []const CallEdge,
    /// Widths of the legend items, in pixels.
    legend: []const usize,
    title_w: usize,
};

const LaneSpan = struct { lo: i32, hi: i32, id: usize };

fn laneOrder(_: void, a: LaneSpan, b: LaneSpan) bool {
    if (a.lo != b.lo) return a.lo < b.lo;
    if (a.hi != b.hi) return a.hi < b.hi;
    return a.id < b.id;
}

/// Give each span a lane so that no two spans in one lane come closer than `gap`.
/// Lane numbers go to `lanes[span.id]`; the result is how many lanes there are.
fn assignLanes(spans: []LaneSpan, lanes: []usize, gap: i32) usize {
    std.mem.sort(LaneSpan, spans, {}, laneOrder);
    var ends: std.ArrayList(i32) = .empty;
    for (spans) |sp| {
        var lane: usize = 0;
        while (lane < ends.items.len and ends.items[lane] + gap > sp.lo) lane += 1;
        if (lane == ends.items.len) add(i32, &ends, sp.hi) else ends.items[lane] = sp.hi;
        lanes[sp.id] = lane;
    }
    return ends.items.len;
}

/// Split the blocks, in order, into at most `k` columns. Balanced: each column
/// takes about the same share of the total height, so asking for more columns
/// than a tall block allows still spreads the rest out. Otherwise: as few and as
/// short as the tallest block allows.
fn columnsOf(h: []const usize, k: usize, balanced: bool) []usize {
    const n = h.len;
    if (balanced) {
        const col_of = mem.gpa.alloc(usize, n) catch oom();
        var total: usize = 0;
        for (h) |x| total += x;
        var cum: usize = 0;
        var last_raw: usize = std.math.maxInt(usize);
        var col: usize = 0;
        for (h, 0..) |x, i| {
            const raw = @min(k - 1, (cum + x / 2) * k / @max(total, 1));
            if (i > 0 and raw != last_raw) col += 1;
            last_raw = raw;
            col_of[i] = col;
            cum += x;
        }
        return col_of;
    }
    var lo: usize = 0;
    var total: usize = 0;
    for (h) |x| {
        lo = @max(lo, x);
        total += x + vgap;
    }
    var hi = total;
    const Fit = struct {
        fn count(heights: []const usize, cap: usize) usize {
            var cols: usize = 1;
            var cur: usize = 0;
            for (heights) |x| {
                const next = if (cur == 0) x else cur + vgap + x;
                if (next > cap) {
                    cols += 1;
                    cur = x;
                } else cur = next;
            }
            return cols;
        }
    };
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (Fit.count(h, mid) <= k) hi = mid else lo = mid + 1;
    }
    const col_of = mem.gpa.alloc(usize, n) catch oom();
    var col: usize = 0;
    var cur: usize = 0;
    for (h, 0..) |x, i| {
        const next = if (cur == 0) x else cur + vgap + x;
        if (next > lo) {
            col += 1;
            cur = x;
        } else cur = next;
        col_of[i] = col;
    }
    return col_of;
}

fn legendRowsFor(items: []const usize, avail: usize) usize {
    if (items.len == 0) return 0;
    var rows: usize = 1;
    var x: usize = 0;
    for (items) |w| {
        if (x > 0 and x + w > avail) {
            rows += 1;
            x = 0;
        }
        x += w + 18;
    }
    return rows;
}

fn layout(plan: *const Plan, want: usize, balanced: bool) Geo {
    const n = plan.bh.len;
    const col_of = columnsOf(plan.bh, want, balanced);
    var k: usize = 0;
    for (col_of) |c| k = @max(k, c + 1);

    const y_in_col = mem.gpa.alloc(usize, n) catch oom();
    const col_w = mem.gpa.alloc(usize, k) catch oom();
    const col_h = mem.gpa.alloc(usize, k) catch oom();
    @memset(col_w, 0);
    @memset(col_h, 0);
    for (0..n) |i| {
        const c = col_of[i];
        y_in_col[i] = if (col_h[c] == 0) 0 else col_h[c] + vgap;
        col_h[c] = y_in_col[i] + plan.bh[i];
        col_w[c] = @max(col_w[c], plan.bw[i]);
    }
    var blocks_h: usize = 0;
    for (col_h) |h| blocks_h = @max(blocks_h, h);

    // Routes: where each connector starts and ends, and by which way it goes.
    const routes = mem.gpa.alloc(Route, plan.edges.len) catch oom();
    const slots = mem.gpa.alloc(usize, plan.edges.len) catch oom();
    for (plan.edges, 0..) |e, i| {
        var slot: usize = 0;
        for (plan.edges[0..i]) |x| {
            if (x.from == e.from and x.node == e.node) slot += 1;
        }
        slots[i] = slot;
        const offsets = [_]i32{ 5, -5, 8, -8, 3, -3 };
        const pl = &plan.placed[e.from];
        const inner: i32 = @intCast(pad + 2 * cell_h);
        const y_dep: i32 = @as(i32, @intCast(y_in_col[e.from])) + inner + @as(i32, @intCast(pl.box_row[e.node] * cell_h + cell_h / 2)) + offsets[slot % offsets.len];
        const y_arr: i32 = @as(i32, @intCast(y_in_col[e.to])) + inner + cell_h / 2;
        const dg = col_of[e.from] + 1;
        const ag = col_of[e.to] + 1;
        const h0: i32 = @intCast(blocks_h);
        const via: Via = if (dg == ag) .same else if (y_dep + y_arr <= 2 * h0 - y_dep - y_arr) .top else .bottom;
        routes[i] = .{ .edge = i, .dg = dg, .ag = ag, .via = via, .y_dep = y_dep, .y_arr = y_arr };
    }

    // Lanes in the gutters, by interval colouring.
    const lane_of = mem.gpa.alloc(usize, 2 * routes.len) catch oom();
    @memset(lane_of, 0);
    const gutter_lanes = mem.gpa.alloc(usize, k + 1) catch oom();
    @memset(gutter_lanes, 0);
    for (1..k + 1) |g| {
        var spans: std.ArrayList(LaneSpan) = .empty;
        for (routes, 0..) |r, i| {
            const sky: i32 = -1_000_000;
            const deep: i32 = 1_000_000;
            switch (r.via) {
                .same => if (r.dg == g) add(LaneSpan, &spans, .{ .lo = @min(r.y_dep, r.y_arr), .hi = @max(r.y_dep, r.y_arr), .id = 2 * i }),
                .top => {
                    if (r.dg == g) add(LaneSpan, &spans, .{ .lo = sky, .hi = r.y_dep, .id = 2 * i });
                    if (r.ag == g) add(LaneSpan, &spans, .{ .lo = sky, .hi = r.y_arr, .id = 2 * i + 1 });
                },
                .bottom => {
                    if (r.dg == g) add(LaneSpan, &spans, .{ .lo = r.y_dep, .hi = deep, .id = 2 * i });
                    if (r.ag == g) add(LaneSpan, &spans, .{ .lo = r.y_arr, .hi = deep, .id = 2 * i + 1 });
                },
            }
        }
        gutter_lanes[g] = assignLanes(spans.items, lane_of, 6);
    }
    // Lanes in the channel above and below the blocks, by the gutters they span.
    var top_spans: std.ArrayList(LaneSpan) = .empty;
    var bottom_spans: std.ArrayList(LaneSpan) = .empty;
    for (routes, 0..) |r, i| {
        const span: LaneSpan = .{ .lo = @intCast(@min(r.dg, r.ag)), .hi = @intCast(@max(r.dg, r.ag)), .id = i };
        if (r.via == .top) add(LaneSpan, &top_spans, span);
        if (r.via == .bottom) add(LaneSpan, &bottom_spans, span);
    }
    const chan_lane = mem.gpa.alloc(usize, routes.len) catch oom();
    @memset(chan_lane, 0);
    const top_lanes = assignLanes(top_spans.items, chan_lane, 1);
    const bottom_lanes = assignLanes(bottom_spans.items, chan_lane, 1);
    for (routes, 0..) |*r, i| {
        r.lane1 = lane_of[2 * i];
        r.lane2 = if (r.via == .same) lane_of[2 * i] else lane_of[2 * i + 1];
        r.chan = chan_lane[i];
    }

    // Columns left to right, a gutter after each.
    const col_x = mem.gpa.alloc(usize, k) catch oom();
    const gutter_x = mem.gpa.alloc(usize, k + 1) catch oom();
    var x: usize = margin;
    for (0..k) |c| {
        col_x[c] = x;
        x += col_w[c];
        gutter_x[c + 1] = x;
        const lanes = gutter_lanes[c + 1];
        x += if (lanes > 0) lanes * lane_w + 2 * gutter_pad else if (c + 1 < k) min_gutter else 0;
    }
    const total_w = @max(x + margin, 2 * margin + plan.title_w);

    const rows = legendRowsFor(plan.legend, total_w - 2 * margin);
    const header_h = title_h + (if (rows > 0) rows * legend_row + 8 else 0);
    const top_h = if (top_lanes > 0) top_lanes * lane_w + 2 * chan_pad else 0;
    const bottom_h = if (bottom_lanes > 0) bottom_lanes * lane_w + 2 * chan_pad else 0;
    return .{
        .k = k,
        .col_of = col_of,
        .y_in_col = y_in_col,
        .col_w = col_w,
        .col_x = col_x,
        .gutter_x = gutter_x,
        .width = total_w,
        .height = margin + header_h + top_h + blocks_h + bottom_h + margin,
        .header_h = header_h,
        .top_h = top_h,
        .blocks_h = blocks_h,
        .routes = routes,
        .top_lanes = top_lanes,
        .legend_rows = rows,
    };
}

/// The layout whose shape is nearest the wanted ratio, or the one for `columns`.
fn bestLayout(plan: *const Plan, o: Options) Geo {
    if (o.columns) |c| return layout(plan, @max(1, @min(c, plan.bh.len)), true);
    const want = o.ratio orelse return layout(plan, 1, false);
    var best = layout(plan, 1, false);
    var best_score = ratioScore(best, want);
    var k: usize = 2;
    while (k <= plan.bh.len and k <= 48) : (k += 1) {
        for ([_]bool{ false, true }) |balanced| {
            const g = layout(plan, k, balanced);
            const score = ratioScore(g, want);
            // Nearer the shape; or as near, and smaller.
            if (score < best_score - 0.0005 or (@abs(score - best_score) <= 0.0005 and g.width * g.height < best.width * best.height)) {
                best = g;
                best_score = score;
            }
        }
    }
    return best;
}

fn ratioScore(g: Geo, want: f64) f64 {
    const have = @as(f64, @floatFromInt(g.width)) / @as(f64, @floatFromInt(g.height));
    return @abs(@log(have) - @log(want));
}

// ------------------------------------------------------------ svg: the grid

fn heading(ch: *const Chart) []const u8 {
    return if (ch.line > 0) mem.print("{s}    line {d}", .{ ch.title, ch.line }) else ch.title;
}

/// A path through `pts` (each turn follows a horizontal or a vertical run) with rounded corners.
fn roundedPath(out: *std.ArrayList(u8), pts_in: []const [2]i32) void {
    // Drop points that repeat or lie on a straight run.
    var pts: std.ArrayList([2]i32) = .empty;
    for (pts_in) |p| {
        if (pts.items.len > 0 and pts.items[pts.items.len - 1][0] == p[0] and pts.items[pts.items.len - 1][1] == p[1]) continue;
        add([2]i32, &pts, p);
    }
    emit(out, "M{d} {d}", .{ pts.items[0][0], pts.items[0][1] });
    var i: usize = 1;
    while (i < pts.items.len) : (i += 1) {
        const a = pts.items[i - 1];
        const b = pts.items[i];
        if (i + 1 == pts.items.len) {
            emit(out, "L{d} {d}", .{ b[0], b[1] });
            break;
        }
        const c = pts.items[i + 1];
        const r_in: i32 = @min(4, @divTrunc(@max(@abs(b[0] - a[0]), @abs(b[1] - a[1])), 2));
        const r_out: i32 = @min(4, @divTrunc(@max(@abs(c[0] - b[0]), @abs(c[1] - b[1])), 2));
        const r = @min(r_in, r_out);
        const dx_in: i32 = std.math.sign(b[0] - a[0]);
        const dy_in: i32 = std.math.sign(b[1] - a[1]);
        const dx_out: i32 = std.math.sign(c[0] - b[0]);
        const dy_out: i32 = std.math.sign(c[1] - b[1]);
        // A point on the same line as both neighbours needs no corner.
        if (dx_in == dx_out and dy_in == dy_out) continue;
        emit(out, "L{d} {d}Q{d} {d} {d} {d}", .{ b[0] - dx_in * r, b[1] - dy_in * r, b[0], b[1], b[0] + dx_out * r, b[1] + dy_out * r });
    }
}

const StyleDef = struct { dash: []const u8, width: []const u8 };

fn edgeStyle(e: CallEdge) StyleDef {
    if (e.from == e.to) return .{ .dash = "", .width = "2.8" };
    return switch (e.kind) {
        .direct => .{ .dash = "", .width = "1.6" },
        .callback => .{ .dash = " stroke-dasharray=\"6 3\"", .width = "1.6" },
        .indirect => .{ .dash = " stroke-dasharray=\"1.5 3.5\" stroke-linecap=\"round\"", .width = "1.8" },
    };
}

fn drawLegendEntry(out: *std.ArrayList(u8), x: usize, y: usize, color: []const u8, dash: []const u8, w: []const u8, label: []const u8) usize {
    emit(out, "<path d=\"M{d} {d}H{d}\" fill=\"none\" stroke=\"{s}\" stroke-width=\"{s}\"{s}/>\n", .{ x, y, x + 24, color, w, dash });
    svgText(out, x + 30, y, label, "legend");
    return 30 + width.of(label) * cell_w + 18;
}

fn drawGrid(out: *std.ArrayList(u8), charts: []const Chart, plan: *const Plan, geo: Geo, o: Options, edges: []const CallEdge, has_main: bool) void {
    const n = charts.len;
    const calls_on = o.calls != .off and edges.len > 0;
    // One colour per function that calls, in the order they first do.
    const color_of = mem.gpa.alloc(usize, n) catch oom();
    @memset(color_of, std.math.maxInt(usize));
    var callers: std.ArrayList(usize) = .empty;
    for (edges) |e| {
        if (color_of[e.from] == std.math.maxInt(usize)) {
            color_of[e.from] = callers.items.len % palette.len;
            add(usize, &callers, e.from);
        }
    }

    emit(out,
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<svg xmlns="http://www.w3.org/2000/svg" width="{d}" height="{d}" viewBox="0 0 {d} {d}">
        \\<style>
        \\text {{ font: 13px monospace; fill: #111; }}
        \\.title {{ font-weight: bold; }}
        \\.head {{ font-weight: bold; font-size: 15px; }}
        \\.line {{ fill: #777; font-size: 11px; }}
        \\.label {{ fill: #06c; font-size: 11px; }}
        \\.legend {{ fill: #333; font-size: 11px; }}
        \\.num {{ fill: #fff; font-size: 9px; font-weight: bold; text-anchor: middle; }}
        \\.edge {{ fill: none; stroke: #555; stroke-width: 1.2; }}
        \\.frame {{ fill: none; stroke: #cfcfcf; }}
        \\.step {{ fill: #fff; stroke: #333; }}
        \\.choice {{ fill: #fff6d5; stroke: #8a6d00; }}
        \\.terminal {{ fill: #e4f0e4; stroke: #2e6b2e; }}
        \\.mark {{ fill: #eee; stroke: #777; stroke-dasharray: 4 2; }}
        \\</style>
        \\<defs><marker id="arrow" viewBox="0 0 8 8" refX="7" refY="4" markerWidth="7" markerHeight="7" orient="auto"><path d="M0 0L8 4L0 8z" fill="#555"/></marker>
        \\
    , .{ geo.width, geo.height, geo.width, geo.height });
    for (palette, 0..) |c, i| {
        emit(out, "<marker id=\"ah{d}\" viewBox=\"0 0 8 8\" refX=\"7\" refY=\"4\" markerWidth=\"7\" markerHeight=\"7\" orient=\"auto\"><path d=\"M0 0L8 4L0 8z\" fill=\"{s}\"/></marker>\n", .{ i, c });
    }
    emit(out, "</defs>\n<rect width=\"100%\" height=\"100%\" fill=\"#fff\"/>\n", .{});

    // The header: what this is, and how to read the lines.
    var calls_total: usize = 0;
    for (edges) |_| calls_total += 1;
    const functions = if (has_main) n - 1 else n;
    const name = if (o.name.len > 0) std.fs.path.basename(o.name) else "script";
    const head = mem.print("{s}  -  {d} function{s}, {d} call{s}", .{ shown(name, 60), functions, if (functions == 1) "" else "s", calls_total, if (calls_total == 1) "" else "s" });
    svgText(out, margin, margin + 10, head, "head");
    if (calls_on) {
        var lx: usize = margin;
        var ly: usize = margin + title_h + 6;
        const avail = geo.width - 2 * margin;
        const entries = legendItems(charts, callers.items, o.calls == .numbers);
        for (entries) |en| {
            if (lx > margin and lx - margin + en.w > avail) {
                lx = margin;
                ly += legend_row;
            }
            lx += drawLegendItem(out, lx, ly, en, color_of);
        }
    }

    const blocks_y = margin + geo.header_h + geo.top_h;
    for (0..n) |i| {
        const ch = &charts[i];
        const p = &plan.placed[i];
        const c = geo.col_of[i];
        const bx = geo.col_x[c];
        const by = blocks_y + geo.y_in_col[i];
        emit(out, "<rect class=\"frame\" x=\"{d}\" y=\"{d}\" width=\"{d}\" height=\"{d}\" rx=\"6\"/>\n", .{ bx, by, geo.col_w[c], plan.bh[i] });
        const ox = bx + pad;
        const title = if (has_main and i == 0) mem.print("{s} (entry)", .{heading(ch)}) else heading(ch);
        svgText(out, ox + 8, by + pad + 8, title, "title");
        const top = by + pad + 2 * cell_h;
        drawSvg(out, p, top, ox);
        if (has_main and i == 0) {
            const ty = top + cell_h / 2;
            emit(out, "<g><title>the script starts here</title><path class=\"edge\" d=\"M{d} {d}H{d}\" marker-end=\"url(#arrow)\"/></g>\n", .{ ox + 12, ty, ox + 6 * cell_w - 2 });
        }
    }
    if (!calls_on) {
        out.appendSlice(mem.gpa, "</svg>\n") catch oom();
        return;
    }

    // The connectors, over the charts.
    const bottom_y = blocks_y + geo.blocks_h;
    var numbers_at: std.ArrayList(NumberMark) = .empty;
    for (geo.routes) |r| {
        const e = edges[r.edge];
        const from = &plan.placed[e.from];
        const to = &plan.placed[e.to];
        const fx = geo.col_x[geo.col_of[e.from]] + pad + 6 * cell_w;
        const tx = geo.col_x[geo.col_of[e.to]] + pad + 6 * cell_w;
        const x_s: i32 = @intCast(fx + from.box_end[e.node] * cell_w);
        const x_t: i32 = @intCast(tx + to.box_end[0] * cell_w + 2);
        const y_s: i32 = @as(i32, @intCast(blocks_y)) + r.y_dep;
        const y_t: i32 = @as(i32, @intCast(blocks_y)) + r.y_arr;
        const lane_x = struct {
            fn at(g: *const Geo, gutter: usize, lane: usize) i32 {
                return @intCast(g.gutter_x[gutter] + gutter_pad + lane * lane_w + lane_w / 2);
            }
        }.at;
        const x1 = lane_x(&geo, r.dg, r.lane1);
        const x2 = lane_x(&geo, r.ag, r.lane2);
        var pts: std.ArrayList([2]i32) = .empty;
        add([2]i32, &pts, .{ x_s, y_s });
        add([2]i32, &pts, .{ x1, y_s });
        if (r.via == .same) {
            add([2]i32, &pts, .{ x1, y_t });
        } else {
            const cy: i32 = if (r.via == .top)
                @intCast(margin + geo.header_h + chan_pad + r.chan * lane_w + lane_w / 2)
            else
                @intCast(bottom_y + chan_pad + r.chan * lane_w + lane_w / 2);
            add([2]i32, &pts, .{ x1, cy });
            add([2]i32, &pts, .{ x2, cy });
            add([2]i32, &pts, .{ x2, y_t });
        }
        add([2]i32, &pts, .{ x_t, y_t });
        const st = edgeStyle(e);
        const color = palette[color_of[e.from]];
        const what = switch (e.kind) {
            .direct => "calls",
            .callback => "passes as a callback",
            .indirect => "calls (through a variable or an object)",
        };
        emit(out, "<g class=\"call\"><title>{s} {s} {s} (line {d})</title><path d=\"", .{ escapeXml(calleeName(&charts[e.from])), what, escapeXml(calleeName(&charts[e.to])), e.line });
        roundedPath(out, pts.items);
        emit(out, "\" fill=\"none\" stroke=\"{s}\" stroke-width=\"{s}\"{s} marker-end=\"url(#ah{d})\"/></g>\n", .{ color, st.width, st.dash, color_of[e.from] });
        if (o.calls == .numbers and e.number > 0) add(NumberMark, &numbers_at, .{ .x = x_s + 11, .y = y_s, .n = e.number, .color = color });
    }
    for (numbers_at.items) |m| {
        emit(out, "<circle cx=\"{d}\" cy=\"{d}\" r=\"6.5\" fill=\"{s}\"/><text x=\"{d}\" y=\"{d}\" class=\"num\">{d}</text>\n", .{ m.x, m.y, m.color, m.x, m.y + 3, m.n });
    }
    out.appendSlice(mem.gpa, "</svg>\n") catch oom();
}

const NumberMark = struct { x: i32, y: i32, n: u32, color: []const u8 };

/// What a chart is called when something calls it.
fn calleeName(ch: *const Chart) []const u8 {
    if (ch.name.len > 0) return ch.name;
    return if (ch.line == 0) "top level" else ch.title;
}

const LegendItem = struct { w: usize, kind: enum { caller, style }, text: []const u8, caller: usize = 0, dash: []const u8 = "", width: []const u8 = "1.6" };

fn legendItems(charts: []const Chart, callers: []const usize, numbered: bool) []const LegendItem {
    var out: std.ArrayList(LegendItem) = .empty;
    for (callers) |ci| {
        const text = shown(calleeName(&charts[ci]), 26);
        add(LegendItem, &out, .{ .w = 30 + width.of(text) * cell_w + 18, .kind = .caller, .text = text, .caller = ci });
    }
    const styles = [_]struct { t: []const u8, d: []const u8, w: []const u8 }{
        .{ .t = "call", .d = "", .w = "1.6" },
        .{ .t = "callback", .d = " stroke-dasharray=\"6 3\"", .w = "1.6" },
        .{ .t = "through a variable or object", .d = " stroke-dasharray=\"1.5 3.5\" stroke-linecap=\"round\"", .w = "1.8" },
        .{ .t = "recursion", .d = "", .w = "2.8" },
    };
    for (styles) |st| add(LegendItem, &out, .{ .w = 30 + width.of(st.t) * cell_w + 18, .kind = .style, .text = st.t, .dash = st.d, .width = st.w });
    if (numbered) add(LegendItem, &out, .{ .w = 30 + width.of("order of the first run") * cell_w + 18, .kind = .style, .text = "order of the first run", .dash = "", .width = "0" });
    return out.items;
}

fn drawLegendItem(out: *std.ArrayList(u8), x: usize, y: usize, en: LegendItem, color_of: []const usize) usize {
    switch (en.kind) {
        .caller => return drawLegendEntry(out, x, y, palette[color_of[en.caller]], "", "1.6", en.text),
        .style => {
            if (std.mem.eql(u8, en.width, "0")) {
                emit(out, "<circle cx=\"{d}\" cy=\"{d}\" r=\"6.5\" fill=\"#555\"/><text x=\"{d}\" y=\"{d}\" class=\"num\">1</text>\n", .{ x + 12, y, x + 12, y + 3 });
                svgText(out, x + 30, y, en.text, "legend");
                return en.w;
            }
            return drawLegendEntry(out, x, y, "#555", en.dash, en.width, en.text);
        },
    }
}

pub const Result = union(enum) {
    drawn: []const u8,
    /// `--function` named none of these.
    unknown: []const u8,
};

/// Charts for a parsed script, or only for the function named `only`.
pub fn render(stmts: []const ast.Stmt, format: Format, o: Options) Result {
    resetIndex();
    var ix: Collector = .{ .index_only = true };
    ix.walk(stmts, "");
    var c: Collector = .{};
    c.walk(stmts, "");
    var charts: std.ArrayList(Chart) = .empty;
    var has_main = false;
    if (o.only) |want| {
        var names: []const u8 = "";
        for (c.charts.items) |ch| {
            if (std.mem.eql(u8, ch.name, want)) add(Chart, &charts, ch);
            if (ch.name.len > 0) names = mem.print("{s}{s}{s}", .{ names, if (names.len > 0) ", " else "", ch.name });
        }
        if (charts.items.len == 0) return .{ .unknown = shown(names, 400) };
    } else {
        const top = build("top level", "", 0, stmts, false);
        // A file of declarations only has nothing at the top to show.
        if (top.nodes.items.len > 2 or c.charts.items.len == 0) {
            add(Chart, &charts, top);
            has_main = true;
        }
        charts.appendSlice(mem.gpa, c.charts.items) catch oom();
    }
    var edges: []CallEdge = &.{};
    if (o.calls != .off) {
        edges = resolve(charts.items);
        if (o.calls == .numbers) numberCalls(charts.items, edges, if (has_main) 0 else null);
    }

    var out: std.ArrayList(u8) = .empty;
    switch (format) {
        .ascii, .edges => for (charts.items, 0..) |*ch, i| {
            if (i > 0) add(u8, &out, '\n');
            emit(&out, "== {s}\n", .{heading(ch)});
            if (format == .edges) {
                drawEdges(&out, ch);
                for (edges) |e| {
                    if (e.from != i) continue;
                    const kind = @tagName(e.kind);
                    if (e.number > 0) {
                        emit(&out, "call {d} {s} {d} {s}\n", .{ e.node, kind, e.number, heading(&charts.items[e.to]) });
                    } else emit(&out, "call {d} {s} {s}\n", .{ e.node, kind, heading(&charts.items[e.to]) });
                }
            } else {
                const p = place(ch);
                drawAscii(&out, &p);
            }
        },
        .svg => {
            const n = charts.items.len;
            const placed = mem.gpa.alloc(Placed, n) catch oom();
            const bw = mem.gpa.alloc(usize, n) catch oom();
            const bh = mem.gpa.alloc(usize, n) catch oom();
            for (charts.items, 0..) |*ch, i| {
                placed[i] = place(ch);
                const title = if (has_main and i == 0) mem.print("{s} (entry)", .{heading(ch)}) else heading(ch);
                bw[i] = 2 * pad + @max(6 * cell_w + (placed[i].width_() + 2) * cell_w, (width.of(title) + 2) * cell_w);
                bh[i] = 2 * pad + 2 * cell_h + placed[i].rows.items.len * cell_h;
            }
            const callers = mem.gpa.alloc(bool, n) catch oom();
            @memset(callers, false);
            var legend: std.ArrayList(usize) = .empty;
            if (edges.len > 0 and o.calls != .off) {
                var used: std.ArrayList(usize) = .empty;
                for (edges) |e| {
                    if (!callers[e.from]) {
                        callers[e.from] = true;
                        add(usize, &used, e.from);
                    }
                }
                for (legendItems(charts.items, used.items, o.calls == .numbers)) |en| add(usize, &legend, en.w);
            }
            const name = if (o.name.len > 0) std.fs.path.basename(o.name) else "script";
            const plan: Plan = .{
                .placed = placed,
                .bw = bw,
                .bh = bh,
                .edges = if (o.calls == .off) &.{} else edges,
                .legend = legend.items,
                .title_w = width.of(mem.print("{s}  -  {d} functions, {d} calls", .{ shown(name, 60), n, edges.len })) * cell_w,
            };
            const geo = bestLayout(&plan, o);
            drawGrid(&out, charts.items, &plan, geo, o, if (o.calls == .off) &.{} else edges, has_main);
        },
    }
    return .{ .drawn = out.items };
}
