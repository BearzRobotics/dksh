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
                _ = b.node(.step, lineOf(e.span), sourceText(e.span), depth);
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
                b.loop(w.label, w.body, c, if (forever) "" else "yes", if (forever) null else "no", depth);
            },
            .for_in => |f| {
                const label = if (f.label) |l| mem.print("{s}: ", .{l}) else "";
                const over = if (f.to) |to| mem.print("{s}..{s}", .{ sourceText(f.iter.span), sourceText(to.span) }) else sourceText(f.iter.span);
                const c = b.node(.choice, line, mem.print("{s}for ({s} in {s})", .{ label, f.name, over }), depth);
                b.loop(f.label, f.body, c, "next", "done", depth);
            },
            .for_c => |f| {
                const label = if (f.label) |l| mem.print("{s}: ", .{l}) else "";
                if (f.init) |i| _ = b.node(.step, lineOf(i.span), sourceText(i.span), depth);
                const cond = if (f.cond) |c| sourceText(c.span) else "";
                const c = b.node(if (f.cond == null) .step else .choice, line, mem.print("{s}for (; {s};)", .{ label, cond }), depth);
                const frame = b.push(.{ .loop = .{ .label = f.label } });
                b.from(c, if (f.cond == null) "" else "yes");
                b.stmts(f.body, depth + 1);
                b.pop();
                b.also(frame.loop.continues.items);
                if (f.step) |st| _ = b.node(.step, lineOf(st.span), sourceText(st.span), depth + 1);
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
                _ = b.node(.step, line, takes(s, v), depth);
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
                _ = b.node(.step, line, takes(s, v.init), depth);
            },
            .unpack => |u| {
                b.valueSwitches(u.init, true, depth);
                _ = b.node(.step, line, takes(s, u.init), depth);
            },
            .assign => |a| {
                if (a.value) |v| b.valueSwitches(v, true, depth);
                _ = b.node(.step, line, takes(s, a.value), depth);
            },
            .yield_ => |e| {
                b.valueSwitches(e, true, depth);
                _ = b.node(.step, line, takes(s, e), depth);
            },
            .expr => |e| {
                if (e.kind == .switch_) return b.switchOn(e.kind.switch_, depth);
                b.valueSwitches(e, false, depth);
                _ = b.node(.step, line, sourceText(s.span), depth);
                b.ending(e);
            },
            .command => |cl| b.commands(cl, depth),
            .import, .show => _ = b.node(.step, line, sourceText(s.span), depth),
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

    fn function(c: *Collector, d: *const ast.FnDecl, name: []const u8) void {
        var params: []const u8 = "";
        for (d.params, 0..) |p, i| {
            params = mem.print("{s}{s}{s}{s}{s}", .{ params, if (i > 0) ", " else "", if (p.rest) "..." else "", p.name, if (p.default != null) " = ..." else "" });
        }
        add(Chart, &c.charts, build(mem.print("fn {s}({s})", .{ name, params }), name, lineOf(d.span), d.body, true));
        c.walk(d.body, mem.print("{s}.", .{name}));
    }

    /// Find the functions, methods and tests declared anywhere in `list`.
    fn walk(c: *Collector, list: []const ast.Stmt, prefix: []const u8) void {
        for (list) |s| switch (s.kind) {
            .fn_decl => |d| c.function(d, mem.print("{s}{s}", .{ prefix, d.name })),
            .class_decl => |cl| for (cl.methods) |m| c.function(m, mem.print("{s}{s}.{s}", .{ prefix, cl.name, m.name })),
            .test_ => |t| {
                add(Chart, &c.charts, build(mem.print("test \"{s}\"", .{t.name}), "", lineOf(s.span), t.body, true));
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

fn drawSvg(out: *std.ArrayList(u8), p: *const Placed, top: usize) void {
    const chart = p.chart;
    const left = 6 * cell_w;
    const X = struct {
        fn of(column: usize) usize {
            return left + column * cell_w;
        }
    };
    const Y = struct {
        fn of(base: usize, row: usize) usize {
            return base + row * cell_h + cell_h / 2;
        }
    };
    const spine = X.of(p.spine) + cell_w / 2;
    for (chart.edges.items, 0..) |e, i| {
        const from_y = Y.of(top, p.box_row[e.from]);
        if (isStraight(e)) {
            const low = p.last_row[e.from] + 1;
            emit(out, "<path class=\"edge\" d=\"M{d} {d}V{d}\" marker-end=\"url(#arrow)\"/>\n", .{ spine, from_y + 8, Y.of(top, p.box_row[e.to]) - 9 });
            svgText(out, spine + 6, Y.of(top, low), e.label, "label");
            continue;
        }
        const rail = p.rails.items[p.rail_of[e.to].?];
        const rx = X.of(p.rail_base + rail.column * Placed.rail_step) + cell_w / 2;
        const sy = Y.of(top, p.edge_row[i]);
        const ay = Y.of(top, p.arrive_row[e.to]);
        const end = Y.of(top, p.box_row[e.to]) - 9;
        const beside = p.edge_row[i] == p.box_row[e.from];
        const sx = if (beside) X.of(p.box_end[e.from]) else spine;
        if (!beside) emit(out, "<path class=\"edge\" d=\"M{d} {d}V{d}\"/>\n", .{ spine, from_y + 8, sy });
        emit(out, "<path class=\"edge\" d=\"M{d} {d}H{d}V{d}H{d}V{d}\" marker-end=\"url(#arrow)\"/>\n", .{ sx, sy, rx, ay, spine, end });
        // Below the line when it hangs under the box, clear of the box.
        svgText(out, sx + 12, if (beside) sy - 6 else sy + 7, e.label, "label");
    }
    for (chart.nodes.items, 0..) |n, i| {
        const y = Y.of(top, p.box_row[i]);
        const x = X.of(indentOf(n));
        const w = X.of(p.box_end[i]) - x;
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

pub const Result = union(enum) {
    drawn: []const u8,
    /// `--function` named none of these.
    unknown: []const u8,
};

/// Charts for a parsed script, or only for the function named `only`.
pub fn render(stmts: []const ast.Stmt, format: Format, only: ?[]const u8) Result {
    var c: Collector = .{};
    c.walk(stmts, "");
    var charts: std.ArrayList(Chart) = .empty;
    if (only) |want| {
        var names: []const u8 = "";
        for (c.charts.items) |ch| {
            if (std.mem.eql(u8, ch.name, want)) add(Chart, &charts, ch);
            if (ch.name.len > 0) names = mem.print("{s}{s}{s}", .{ names, if (names.len > 0) ", " else "", ch.name });
        }
        if (charts.items.len == 0) return .{ .unknown = shown(names, 400) };
    } else {
        const top = build("top level", "", 0, stmts, false);
        // A file of declarations only has nothing at the top to show.
        if (top.nodes.items.len > 2 or c.charts.items.len == 0) add(Chart, &charts, top);
        charts.appendSlice(mem.gpa, c.charts.items) catch oom();
    }

    var out: std.ArrayList(u8) = .empty;
    const heading = struct {
        fn of(ch: *const Chart) []const u8 {
            return if (ch.line > 0) mem.print("{s}    line {d}", .{ ch.title, ch.line }) else ch.title;
        }
    };
    switch (format) {
        .ascii, .edges => for (charts.items, 0..) |*ch, i| {
            if (i > 0) add(u8, &out, '\n');
            emit(&out, "== {s}\n", .{heading.of(ch)});
            if (format == .edges) {
                drawEdges(&out, ch);
            } else {
                const p = place(ch);
                drawAscii(&out, &p);
            }
        },
        .svg => {
            var body: std.ArrayList(u8) = .empty;
            var y: usize = 8;
            var w: usize = 320;
            for (charts.items) |*ch| {
                const p = place(ch);
                const title = heading.of(ch);
                svgText(&body, 8, y + 8, title, "title");
                y += 2 * cell_h;
                drawSvg(&body, &p, y);
                y += (p.rows.items.len + 2) * cell_h;
                w = @max(w, 6 * cell_w + (p.width_() + 2) * cell_w);
                w = @max(w, (width.of(title) + 2) * cell_w);
            }
            emit(&out,
                \\<?xml version="1.0" encoding="UTF-8"?>
                \\<svg xmlns="http://www.w3.org/2000/svg" width="{d}" height="{d}" viewBox="0 0 {d} {d}">
                \\<style>
                \\text {{ font: 13px monospace; fill: #111; }}
                \\.title {{ font-weight: bold; }}
                \\.line {{ fill: #777; font-size: 11px; }}
                \\.label {{ fill: #06c; font-size: 11px; }}
                \\.edge {{ fill: none; stroke: #555; stroke-width: 1.2; }}
                \\.step {{ fill: #fff; stroke: #333; }}
                \\.choice {{ fill: #fff6d5; stroke: #8a6d00; }}
                \\.terminal {{ fill: #e4f0e4; stroke: #2e6b2e; }}
                \\.mark {{ fill: #eee; stroke: #777; stroke-dasharray: 4 2; }}
                \\</style>
                \\<defs><marker id="arrow" viewBox="0 0 8 8" refX="7" refY="4" markerWidth="7" markerHeight="7" orient="auto"><path d="M0 0L8 4L0 8z" fill="#555"/></marker></defs>
                \\<rect width="100%" height="100%" fill="#fff"/>
                \\
            , .{ w, y, w, y });
            out.appendSlice(mem.gpa, body.items) catch oom();
            out.appendSlice(mem.gpa, "</svg>\n") catch oom();
        },
    }
    return .{ .drawn = out.items };
}
