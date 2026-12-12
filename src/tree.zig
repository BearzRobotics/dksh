// SPDX-License-Identifier: GPL-2.0-or-later
//! `dksh --tree`: draw the syntax tree as ASCII art.
//!
//!   Program
//!   |-- var x
//!   |   `-- +
//!   `-- call print

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const source = @import("source.zig");

const Node = struct {
    label: []const u8,
    kids: std.ArrayList(*Node) = .empty,

    fn add(n: *Node, child: *Node) void {
        n.kids.append(mem.gpa, child) catch @panic("out of memory");
    }
};

fn node(comptime fmt: []const u8, args: anytype) *Node {
    const n = mem.gpa.create(Node) catch @panic("out of memory");
    n.* = .{ .label = mem.print(fmt, args) };
    return n;
}

fn quoted(s: []const u8) []const u8 {
    var o: std.ArrayList(u8) = .empty;
    o.append(mem.gpa, '"') catch {};
    for (s) |c| switch (c) {
        '\n' => o.appendSlice(mem.gpa, "\\n") catch {},
        '\t' => o.appendSlice(mem.gpa, "\\t") catch {},
        '"' => o.appendSlice(mem.gpa, "\\\"") catch {},
        else => o.append(mem.gpa, c) catch {},
    };
    o.append(mem.gpa, '"') catch {};
    return o.items;
}

fn opSymbol(op: ast.BinOp) []const u8 {
    return switch (op) {
        .add => "+",
        .sub => "-",
        .mul => "*",
        .div => "/",
        .mod => "%",
        .lt => "<",
        .le => "<=",
        .gt => ">",
        .ge => ">=",
        .eq => "==",
        .ne => "!=",
        .match => "=~",
        .nomatch => "!~",
        .in => "in",
        .and_ => "&&",
        .or_ => "||",
        .bit_and => "&",
        .bit_or => "|",
        .bit_xor => "^",
        .shl => "<<",
        .shr => ">>",
        .orelse_ => "orelse",
    };
}

fn armNode(body: ast.ArmBody) *Node {
    return switch (body) {
        .expr => |e| exprNode(e),
        .block => |b| blockNode("block", b),
    };
}

fn exprNode(e: *const ast.Expr) *Node {
    switch (e.kind) {
        .null_ => return node("null", .{}),
        .bool_ => |b| return node("{}", .{b}),
        .int => |i| return node("{d}", .{i}),
        .float => |f| return node("{d}", .{f}),
        .ident => |n| return node("{s}", .{n}),
        .str => |parts| {
            if (parts.len == 1 and parts[0] == .lit) return node("{s}", .{quoted(parts[0].lit)});
            const n = node("string", .{});
            for (parts) |p| switch (p) {
                .lit => |s| n.add(node("{s}", .{quoted(s)})),
                .expr => |x| {
                    const w = node("interpolate", .{});
                    w.add(exprNode(x));
                    n.add(w);
                },
            };
            return n;
        },
        .array => |items| {
            const n = node("array", .{});
            for (items) |it| n.add(exprNode(it));
            return n;
        },
        .map => |entries| {
            const n = node("map", .{});
            for (entries) |en| {
                const pair = node("entry", .{});
                pair.add(exprNode(en.key));
                pair.add(exprNode(en.value));
                n.add(pair);
            }
            return n;
        },
        .unary => |u| {
            const n = node("{s}", .{switch (u.op) {
                .not => "!",
                .neg => "neg",
                .bit_not => "~",
            }});
            n.add(exprNode(u.e));
            return n;
        },
        .binary => |b| {
            const n = node("{s}", .{opSymbol(b.op)});
            n.add(exprNode(b.l));
            n.add(exprNode(b.r));
            return n;
        },
        .ternary => |t| {
            const n = node("?:", .{});
            n.add(exprNode(t.c));
            n.add(exprNode(t.a));
            n.add(exprNode(t.b));
            return n;
        },
        .named => |nm| {
            const n = node("named", .{});
            n.add(exprNode(nm.value));
            return n;
        },
        .call => |c| {
            const n = node("call", .{});
            n.add(exprNode(c.callee));
            for (c.args) |a| n.add(exprNode(a));
            return n;
        },
        .index => |i| {
            const n = node("index", .{});
            n.add(exprNode(i.obj));
            n.add(exprNode(i.idx));
            return n;
        },
        .slice => |sl| {
            const n = node("slice", .{});
            n.add(exprNode(sl.obj));
            if (sl.lo) |x| {
                const k = node("from", .{});
                k.add(exprNode(x));
                n.add(k);
            }
            if (sl.hi) |x| {
                const k = node("to", .{});
                k.add(exprNode(x));
                n.add(k);
            }
            return n;
        },
        .member => |m| {
            const n = node(".{s}", .{m.name});
            n.add(exprNode(m.obj));
            return n;
        },
        .fn_ => |d| return fnNode(d, "fn (anonymous)"),
        .cmd_sub => |c| {
            const n = node("{s}", .{if (c.lines) "@( ) lines" else "$( ) capture"});
            n.add(listNode(c.list));
            return n;
        },
        .capture => |c| {
            const n = node("capture( )", .{});
            n.add(listNode(c));
            return n;
        },
        .last_status => return node("status( )", .{}),
        .status => |c| {
            const n = node("status( )", .{});
            n.add(listNode(c));
            return n;
        },
        .shell_var => |v| return node("${s}", .{v.name}),
        .source => |src| {
            const n = node("command source", .{});
            if (src.input) |in| n.add(exprNode(in));
            n.add(listNode(src.list));
            return n;
        },
        .pipe_name => |pn| {
            const n = node("|> {s} (function or program)", .{pn.name});
            n.add(exprNode(pn.source));
            return n;
        },
        .stage => |st| {
            const n = node("|> {s}", .{st.name});
            n.add(exprNode(st.input));
            for (st.args) |a| n.add(exprNode(a));
            return n;
        },
        .collected => |inner| {
            const n = node("$( ) chain", .{});
            n.add(exprNode(inner));
            return n;
        },
        .subshell => |b| return blockNode("subshell", b),
        .formatted => |f| {
            const n = node("format :{s}", .{f.format.text});
            n.add(exprNode(f.value));
            return n;
        },
        .switch_ => |sw| {
            const n = node("switch", .{});
            n.add(exprNode(sw.subject));
            for (sw.arms) |arm| {
                const a = node("arm", .{});
                for (arm.patterns) |pat| switch (pat.kind) {
                    .dot => |name| a.add(node(".{s}", .{name})),
                    .value => |x| a.add(exprNode(x)),
                    .range => |range| {
                        const r = node("range", .{});
                        r.add(exprNode(range.lo));
                        r.add(exprNode(range.hi));
                        a.add(r);
                    },
                };
                a.add(armNode(arm.body));
                n.add(a);
            }
            if (sw.else_) |body| {
                const a = node("else", .{});
                a.add(armNode(body));
                n.add(a);
            }
            return n;
        },
    }
}

fn wordNode(w: ast.Word) *Node {
    // One-part words print on a single line; mixed words show their parts.
    if (w.parts.len == 1) {
        switch (w.parts[0]) {
            .text => |t| return node("word {s}{s}", .{ quoted(t.s), if (t.quoted) " (quoted)" else "" }),
            .var_ => |v| {
                var s: std.ArrayList(u8) = .empty;
                s.print(mem.gpa, "${s}", .{v.name}) catch {};
                for (v.fields) |f| s.print(mem.gpa, ".{s}", .{f}) catch {};
                return node("word {s}", .{s.items});
            },
            else => {},
        }
    }
    const n = node("word", .{});
    for (w.parts) |p| switch (p) {
        .text => |t| n.add(node("text {s}{s}", .{ quoted(t.s), if (t.quoted) " (quoted)" else " (glob-eligible)" })),
        .var_ => |v| n.add(node("var ${s}", .{v.name})),
        .expr => |x| {
            const k = node("interpolate", .{});
            k.add(exprNode(x));
            n.add(k);
        },
        .cmd_sub => |c| {
            const k = node("{s}", .{if (c.lines) "@( ) lines" else "$( ) capture"});
            k.add(listNode(c.list));
            n.add(k);
        },
        .splice => |x| {
            const k = node("splice @", .{});
            k.add(exprNode(x));
            n.add(k);
        },
        .tilde => |u| n.add(node("home ~{s}", .{u})),
    };
    return n;
}

fn pipeNode(p: ast.Pipeline) *Node {
    const inner: *Node = blk: {
        if (p.cmds.len == 1) break :blk cmdNode(p.cmds[0]);
        const n = node("pipeline", .{});
        for (p.cmds) |c| n.add(cmdNode(c));
        break :blk n;
    };
    if (!p.negate) return inner;
    const not = node("! (negate status)", .{});
    not.add(inner);
    return not;
}

fn cmdNode(c: ast.Command) *Node {
    const n = node("command", .{});
    for (c.words) |w| n.add(wordNode(w));
    for (c.assigns) |a| {
        const k = node("set {s}", .{a.name});
        k.add(wordNode(a.value));
        n.add(k);
    }
    for (c.redirs) |r| {
        const k = node("redirect {s}", .{@tagName(r.kind)});
        if (r.target) |t| k.add(wordNode(t));
        n.add(k);
    }
    return n;
}

fn listNode(cl: *const ast.CommandList) *Node {
    if (cl.rest.len == 0 and !cl.background) return pipeNode(cl.first);
    const n = node("{s}", .{if (cl.background) "list (background)" else "list"});
    n.add(pipeNode(cl.first));
    for (cl.rest) |ch| {
        const k = node("{s}", .{if (ch.and_) "&& then" else "|| else"});
        k.add(if (ch.stmt) |tail| stmtNode(tail) else pipeNode(ch.p));
        n.add(k);
    }
    return n;
}

fn condNode(c: ast.Cond) *Node {
    const n = node("condition", .{});
    switch (c) {
        .expr => |e| n.add(exprNode(e)),
        .cmd => |cl| {
            const k = node("command status", .{});
            k.add(listNode(cl));
            n.add(k);
        },
    }
    return n;
}

fn blockNode(label: []const u8, stmts: []const ast.Stmt) *Node {
    const n = node("{s}", .{label});
    for (stmts) |*s| n.add(stmtNode(s));
    return n;
}

fn fnNode(d: *const ast.FnDecl, label: []const u8) *Node {
    const n = node("{s}", .{label});
    if (d.params.len > 0) {
        const ps = node("params", .{});
        for (d.params) |p| {
            const k = node("{s}{s}", .{ if (p.rest) "..." else "", p.name });
            if (p.default) |def| {
                const dn = node("default", .{});
                dn.add(exprNode(def));
                k.add(dn);
            }
            ps.add(k);
        }
        n.add(ps);
    }
    n.add(blockNode("body", d.body));
    return n;
}

fn stmtNode(s: *const ast.Stmt) *Node {
    if (!s.is_pub) return plainStmtNode(s);
    const k = node("pub", .{});
    k.add(plainStmtNode(s));
    return k;
}

fn plainStmtNode(s: *const ast.Stmt) *Node {
    const loc = source.locate(s.span);
    const n: *Node = switch (s.kind) {
        .var_decl => |d| blk: {
            const k = node("{s} {s}", .{ if (d.is_const) "const" else "var", d.name });
            k.add(exprNode(d.init));
            break :blk k;
        },
        .assign => |a| blk: {
            const k = node("assign {s}", .{@tagName(a.op)});
            k.add(exprNode(a.target));
            if (a.value) |v| k.add(exprNode(v));
            break :blk k;
        },
        .if_ => |i| blk: {
            const k = node("if", .{});
            k.add(condNode(i.cond));
            k.add(blockNode("then", i.then));
            if (i.else_) |e| k.add(blockNode("else", e));
            break :blk k;
        },
        .while_ => |x| blk: {
            const k = node("{s}{s}while", .{ x.label orelse "", if (x.label != null) ": " else "" });
            k.add(condNode(x.cond));
            k.add(blockNode("body", x.body));
            break :blk k;
        },
        .for_in => |f| blk: {
            const k = node("{s}{s}for {s} in", .{ f.label orelse "", if (f.label != null) ": " else "", f.name });
            k.add(exprNode(f.iter));
            if (f.to) |t| {
                const upto = node("up to", .{});
                upto.add(exprNode(t));
                k.add(upto);
            }
            k.add(blockNode("body", f.body));
            break :blk k;
        },
        .for_c => |f| blk: {
            const k = node("{s}{s}for (;;)", .{ f.label orelse "", if (f.label != null) ": " else "" });
            if (f.init) |i| {
                const w = node("init", .{});
                w.add(stmtNode(i));
                k.add(w);
            }
            if (f.cond) |c| {
                const w = node("test", .{});
                w.add(exprNode(c));
                k.add(w);
            }
            if (f.step) |st| {
                const w = node("step", .{});
                w.add(stmtNode(st));
                k.add(w);
            }
            k.add(blockNode("body", f.body));
            break :blk k;
        },
        .fn_decl => |d| fnNode(d, mem.print("fn {s}", .{d.name})),
        .class_decl => |c| blk: {
            const k = node("{s} {s}{s}{s}", .{ if (c.is_struct) "struct" else "class", c.name, if (c.parent != null) " extends " else "", c.parent orelse "" });
            for (c.fields) |f| {
                const fk = if (c.is_struct) node("field {s}: {s}", .{ f.name, if (f.ty) |t| @tagName(t) else f.ty_name }) else node("field {s}", .{f.name});
                if (f.has_init) fk.add(exprNode(f.init));
                k.add(fk);
            }
            for (c.methods) |m| k.add(fnNode(m, mem.print("method {s}", .{m.name})));
            break :blk k;
        },
        .enum_decl => |d| blk: {
            const k = node("enum {s}", .{d.name});
            for (d.members) |m| k.add(node("{s}", .{m}));
            break :blk k;
        },
        .return_ => |r| blk: {
            const k = node("return", .{});
            if (r) |e| k.add(exprNode(e));
            break :blk k;
        },
        .yield_ => |e| blk: {
            const k = node("yield", .{});
            k.add(exprNode(e));
            break :blk k;
        },
        .break_ => |label| node("break{s}{s}", .{ if (label != null) " :" else "", label orelse "" }),
        .continue_ => |label| node("continue{s}{s}", .{ if (label != null) " :" else "", label orelse "" }),
        .defer_ => |body| blockNode("defer", body),
        .unpack => |u| blk: {
            const k = node("{s} [unpack]", .{if (u.is_const) "const" else "var"});
            for (u.names) |name| k.add(node("{s}", .{name}));
            k.add(exprNode(u.init));
            break :blk k;
        },
        .try_ => |t| blk: {
            const k = node("try", .{});
            k.add(blockNode("body", t.body));
            for (t.catches) |c| {
                const handler = blockNode(mem.print("catch {s}", .{c.name}), c.body);
                if (c.type) |class| {
                    const typed = node("type", .{});
                    typed.add(exprNode(class));
                    handler.add(typed);
                }
                k.add(handler);
            }
            if (t.finally_) |f| k.add(blockNode("finally", f));
            break :blk k;
        },
        .subshell => |b| blockNode("subshell", b),
        .test_ => |t| blockNode(mem.print("test {s}", .{quoted(t.name)}), t.body),
        .import => |im| node("import {s} as {s}", .{ quoted(im.path), im.alias }),
        .expr => |e| exprNode(e),
        .command => |cl| listNode(cl),
        .show => |sh| blk: {
            const n = node("show", .{});
            n.add(exprNode(sh.e));
            break :blk n;
        },
        .block => |b| blockNode("block", b),
    };
    // Tag the statement with where it starts.
    n.label = mem.print("{s}   [{d}:{d}]", .{ n.label, loc.line, loc.col });
    return n;
}

fn render(o: *std.ArrayList(u8), n: *const Node, prefix: []const u8, last: bool, root: bool) void {
    if (root) {
        o.print(mem.gpa, "{s}\n", .{n.label}) catch {};
    } else {
        o.print(mem.gpa, "{s}{s}{s}\n", .{ prefix, if (last) "`-- " else "|-- ", n.label }) catch {};
    }
    const child_prefix = if (root) "" else mem.print("{s}{s}", .{ prefix, if (last) "    " else "|   " });
    for (n.kids.items, 0..) |k, i| render(o, k, child_prefix, i + 1 == n.kids.items.len, false);
}

/// Render a whole program as an ASCII tree.
pub fn program(stmts: []const ast.Stmt) []const u8 {
    const root = node("Program", .{});
    for (stmts) |*s| root.add(stmtNode(s));
    var o: std.ArrayList(u8) = .empty;
    render(&o, root, "", true, true);
    return o.items;
}
