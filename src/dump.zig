// SPDX-License-Identifier: GPL-2.0-or-later
//! `dksh --dump-ast`: print the syntax tree as indented S-expressions.
//! Meant for debugging the language itself, not as a stable format.

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const source = @import("source.zig");

const Out = std.ArrayList(u8);

fn pad(o: *Out, depth: usize) void {
    o.appendNTimes(mem.gpa, ' ', depth * 2) catch {};
}

fn w(o: *Out, comptime fmt: []const u8, args: anytype) void {
    o.print(mem.gpa, fmt, args) catch {};
}

fn str(o: *Out, s: []const u8) void {
    o.append(mem.gpa, '"') catch {};
    for (s) |c| switch (c) {
        '\n' => o.appendSlice(mem.gpa, "\\n") catch {},
        '"' => o.appendSlice(mem.gpa, "\\\"") catch {},
        '\\' => o.appendSlice(mem.gpa, "\\\\") catch {},
        else => o.append(mem.gpa, c) catch {},
    };
    o.append(mem.gpa, '"') catch {};
}

fn expr(o: *Out, e: *const ast.Expr) void {
    switch (e.kind) {
        .null_ => w(o, "null", .{}),
        .bool_ => |b| w(o, "{}", .{b}),
        .int => |i| w(o, "{d}", .{i}),
        .float => |f| w(o, "{d}", .{f}),
        .str => |parts| {
            w(o, "(str", .{});
            for (parts) |p| {
                o.append(mem.gpa, ' ') catch {};
                switch (p) {
                    .lit => |s| str(o, s),
                    .expr => |x| {
                        w(o, "${{", .{});
                        expr(o, x);
                        w(o, "}}", .{});
                    },
                }
            }
            w(o, ")", .{});
        },
        .ident => |n| w(o, "{s}", .{n}),
        .array => |items| {
            w(o, "(array", .{});
            for (items) |it| {
                o.append(mem.gpa, ' ') catch {};
                expr(o, it);
            }
            w(o, ")", .{});
        },
        .map => |entries| {
            w(o, "(map", .{});
            for (entries) |en| {
                w(o, " (", .{});
                expr(o, en.key);
                o.append(mem.gpa, ' ') catch {};
                expr(o, en.value);
                w(o, ")", .{});
            }
            w(o, ")", .{});
        },
        .unary => |u| {
            w(o, "({s} ", .{@tagName(u.op)});
            expr(o, u.e);
            w(o, ")", .{});
        },
        .binary => |b| {
            w(o, "({s} ", .{@tagName(b.op)});
            expr(o, b.l);
            o.append(mem.gpa, ' ') catch {};
            expr(o, b.r);
            w(o, ")", .{});
        },
        .ternary => |t| {
            w(o, "(? ", .{});
            expr(o, t.c);
            o.append(mem.gpa, ' ') catch {};
            expr(o, t.a);
            o.append(mem.gpa, ' ') catch {};
            expr(o, t.b);
            w(o, ")", .{});
        },
        .named => |n| {
            w(o, "(named {s} ", .{n.name});
            expr(o, n.value);
            w(o, ")", .{});
        },
        .call => |c| {
            w(o, "(call ", .{});
            expr(o, c.callee);
            for (c.args) |a| {
                o.append(mem.gpa, ' ') catch {};
                expr(o, a);
            }
            w(o, ")", .{});
        },
        .index => |i| {
            w(o, "(index ", .{});
            expr(o, i.obj);
            o.append(mem.gpa, ' ') catch {};
            expr(o, i.idx);
            w(o, ")", .{});
        },
        .slice => |sl| {
            w(o, "(slice ", .{});
            expr(o, sl.obj);
            o.append(mem.gpa, ' ') catch {};
            if (sl.lo) |x| expr(o, x);
            w(o, "..", .{});
            if (sl.hi) |x| expr(o, x);
            w(o, ")", .{});
        },
        .member => |m| {
            w(o, "(. ", .{});
            expr(o, m.obj);
            w(o, " {s})", .{m.name});
        },
        .fn_ => |d| w(o, "(fn/{d})", .{d.params.len}),
        .cmd_sub => |c| {
            w(o, "({s} ", .{if (c.lines) "@(" else "$("});
            commandList(o, c.list);
            w(o, ")", .{});
        },
        .formatted => |f| {
            w(o, "(format \"{s}\" ", .{f.format.text});
            expr(o, f.value);
            w(o, ")", .{});
        },
        .subshell => |b| {
            w(o, "(subshell\n", .{});
            block(o, b, 1);
            w(o, ")", .{});
        },
        .switch_ => |sw| {
            w(o, "(switch ", .{});
            expr(o, sw.subject);
            for (sw.arms) |arm| {
                w(o, " (arm", .{});
                for (arm.patterns) |pat| switch (pat.kind) {
                    .dot => |name| w(o, " .{s}", .{name}),
                    .value => |x| {
                        w(o, " ", .{});
                        expr(o, x);
                    },
                    .range => |range| {
                        w(o, " ", .{});
                        expr(o, range.lo);
                        w(o, "..", .{});
                        expr(o, range.hi);
                    },
                };
                armDump(o, arm.body);
                w(o, ")", .{});
            }
            if (sw.else_) |body| {
                w(o, " (else", .{});
                armDump(o, body);
                w(o, ")", .{});
            }
            w(o, ")", .{});
        },
        .capture => |c| {
            w(o, "(capture ", .{});
            commandList(o, c);
            w(o, ")", .{});
        },
        .last_status => w(o, "(status)", .{}),
        .status => |c| {
            w(o, "(status ", .{});
            commandList(o, c);
            w(o, ")", .{});
        },
        .shell_var => |v| {
            w(o, "(shell-var {s}", .{v.name});
            for (v.fields) |f| w(o, ".{s}", .{f});
            w(o, ")", .{});
        },
        .source => |src| {
            w(o, "(source ", .{});
            if (src.input) |in| {
                expr(o, in);
                w(o, " ", .{});
            }
            commandList(o, src.list);
            w(o, ")", .{});
        },
        .pipe_name => |pn| {
            w(o, "(pipe-name {s} ", .{pn.name});
            expr(o, pn.source);
            w(o, ")", .{});
        },
        .stage => |st| {
            w(o, "(stage {s} ", .{st.name});
            expr(o, st.input);
            for (st.args) |a| {
                w(o, " ", .{});
                expr(o, a);
            }
            w(o, ")", .{});
        },
        .collected => |inner| {
            w(o, "(collected ", .{});
            expr(o, inner);
            w(o, ")", .{});
        },
    }
}

fn word(o: *Out, wd: ast.Word) void {
    w(o, "(word", .{});
    for (wd.parts) |p| {
        o.append(mem.gpa, ' ') catch {};
        switch (p) {
            .text => |t| {
                if (t.quoted) w(o, "q", .{});
                str(o, t.s);
            },
            .var_ => |v| {
                w(o, "${s}", .{v.name});
                for (v.fields) |f| w(o, ".{s}", .{f});
            },
            .expr => |x| {
                w(o, "${{", .{});
                expr(o, x);
                w(o, "}}", .{});
            },
            .cmd_sub => |c| {
                w(o, "({s} ", .{if (c.lines) "@(" else "$("});
                commandList(o, c.list);
                w(o, ")", .{});
            },
            .splice => |x| {
                w(o, "@", .{});
                expr(o, x);
            },
            .tilde => |u| w(o, "~{s}", .{u}),
        }
    }
    w(o, ")", .{});
}

fn commandList(o: *Out, cl: *const ast.CommandList) void {
    w(o, "(list", .{});
    pipeline(o, cl.first);
    for (cl.rest) |ch| {
        w(o, " {s}", .{if (ch.and_) "&&" else "||"});
        if (ch.stmt) |tail| {
            o.append(mem.gpa, ' ') catch {};
            switch (tail.kind) {
                .expr => |e| expr(o, e),
                .break_ => |label| w(o, "(break{s}{s})", .{ if (label != null) " :" else "", label orelse "" }),
                .continue_ => |label| w(o, "(continue{s}{s})", .{ if (label != null) " :" else "", label orelse "" }),
                .return_ => |r| {
                    w(o, "(return", .{});
                    if (r) |e| {
                        o.append(mem.gpa, ' ') catch {};
                        expr(o, e);
                    }
                    w(o, ")", .{});
                },
                else => {},
            }
        } else pipeline(o, ch.p);
    }
    if (cl.background) w(o, " &", .{});
    w(o, ")", .{});
}

fn pipeline(o: *Out, p: ast.Pipeline) void {
    w(o, " ({s}", .{if (p.negate) "pipe!" else "pipe"});
    for (p.cmds) |c| {
        w(o, " (cmd", .{});
        for (c.words) |wd| {
            o.append(mem.gpa, ' ') catch {};
            word(o, wd);
        }
        for (c.assigns) |a| {
            w(o, " (set {s} ", .{a.name});
            word(o, a.value);
            w(o, ")", .{});
        }
        for (c.redirs) |r| {
            w(o, " ({s}", .{@tagName(r.kind)});
            if (r.target) |t| {
                o.append(mem.gpa, ' ') catch {};
                word(o, t);
            }
            w(o, ")", .{});
        }
        w(o, ")", .{});
    }
    w(o, ")", .{});
}

fn armDump(o: *Out, body: ast.ArmBody) void {
    switch (body) {
        .expr => |e| {
            w(o, " ", .{});
            expr(o, e);
        },
        .block => |b| {
            w(o, " {{\n", .{});
            block(o, b, 1);
            w(o, "}}", .{});
        },
    }
}

fn cond(o: *Out, c: ast.Cond) void {
    switch (c) {
        .expr => |e| expr(o, e),
        .cmd => |cl| commandList(o, cl),
    }
}

fn block(o: *Out, stmts: []const ast.Stmt, depth: usize) void {
    for (stmts) |*s| stmt(o, s, depth);
}

fn stmt(o: *Out, s: *const ast.Stmt, depth: usize) void {
    pad(o, depth);
    const loc = source.locate(s.span);
    if (s.is_pub) w(o, "pub ", .{});
    switch (s.kind) {
        .var_decl => |d| {
            w(o, "({s} {s} ", .{ if (d.is_const) "const" else "var", d.name });
            expr(o, d.init);
            w(o, ")", .{});
        },
        .assign => |a| {
            w(o, "(assign {s} ", .{@tagName(a.op)});
            expr(o, a.target);
            if (a.value) |v| {
                o.append(mem.gpa, ' ') catch {};
                expr(o, v);
            }
            w(o, ")", .{});
        },
        .if_ => |i| {
            w(o, "(if ", .{});
            cond(o, i.cond);
            w(o, "\n", .{});
            block(o, i.then, depth + 1);
            if (i.else_) |e| {
                pad(o, depth);
                w(o, "else\n", .{});
                block(o, e, depth + 1);
            }
            pad(o, depth);
            w(o, ")", .{});
        },
        .while_ => |x| {
            if (x.label) |l| w(o, "{s}: ", .{l});
            w(o, "(while ", .{});
            cond(o, x.cond);
            w(o, "\n", .{});
            block(o, x.body, depth + 1);
            pad(o, depth);
            w(o, ")", .{});
        },
        .for_in => |f| {
            if (f.label) |l| w(o, "{s}: ", .{l});
            w(o, "(for {s} in ", .{f.name});
            expr(o, f.iter);
            if (f.to) |t| {
                w(o, " .. ", .{});
                expr(o, t);
            }
            w(o, "\n", .{});
            block(o, f.body, depth + 1);
            pad(o, depth);
            w(o, ")", .{});
        },
        .for_c => |f| {
            if (f.label) |l| w(o, "{s}: ", .{l});
            w(o, "(for;;\n", .{});
            if (f.init) |i| stmt(o, i, depth + 1);
            if (f.cond) |c| {
                pad(o, depth + 1);
                expr(o, c);
                w(o, "\n", .{});
            }
            if (f.step) |st| stmt(o, st, depth + 1);
            block(o, f.body, depth + 1);
            pad(o, depth);
            w(o, ")", .{});
        },
        .fn_decl => |d| {
            w(o, "(fn {s}(", .{d.name});
            for (d.params, 0..) |p, i| {
                if (i > 0) w(o, ", ", .{});
                w(o, "{s}{s}", .{ if (p.rest) "..." else "", p.name });
                if (p.default) |def| {
                    w(o, "=", .{});
                    expr(o, def);
                }
            }
            w(o, ")\n", .{});
            block(o, d.body, depth + 1);
            pad(o, depth);
            w(o, ")", .{});
        },
        .class_decl => |c| {
            w(o, "({s} {s}", .{ if (c.is_struct) "struct" else "class", c.name });
            if (c.parent) |p| w(o, " extends {s}", .{p});
            w(o, "\n", .{});
            for (c.fields) |f| {
                pad(o, depth + 1);
                w(o, "(field {s} ", .{f.name});
                if (c.is_struct) w(o, "{s} ", .{if (f.ty) |t| @tagName(t) else f.ty_name});
                if (f.has_init) expr(o, f.init) else w(o, "required", .{});
                w(o, ")\n", .{});
            }
            for (c.methods) |m| {
                pad(o, depth + 1);
                w(o, "(method {s}/{d})\n", .{ m.name, m.params.len });
            }
            pad(o, depth);
            w(o, ")", .{});
        },
        .enum_decl => |d| {
            w(o, "(enum {s}", .{d.name});
            for (d.members) |m| w(o, " {s}", .{m});
            w(o, ")", .{});
        },
        .return_ => |r| {
            w(o, "(return", .{});
            if (r) |e| {
                o.append(mem.gpa, ' ') catch {};
                expr(o, e);
            }
            w(o, ")", .{});
        },
        .yield_ => |e| {
            w(o, "(yield ", .{});
            expr(o, e);
            w(o, ")", .{});
        },
        .break_ => |label| w(o, "(break{s}{s})", .{ if (label != null) " :" else "", label orelse "" }),
        .continue_ => |label| w(o, "(continue{s}{s})", .{ if (label != null) " :" else "", label orelse "" }),
        .defer_ => |body| {
            w(o, "(defer\n", .{});
            block(o, body, depth + 1);
            pad(o, depth);
            w(o, ")", .{});
        },
        .unpack => |u| {
            w(o, "({s} [", .{if (u.is_const) "const" else "var"});
            for (u.names, 0..) |name, i| w(o, "{s}{s}", .{ if (i > 0) " " else "", name });
            w(o, "] ", .{});
            expr(o, u.init);
            w(o, ")", .{});
        },
        .try_ => |t| {
            w(o, "(try\n", .{});
            block(o, t.body, depth + 1);
            for (t.catches) |c| {
                pad(o, depth);
                w(o, "catch {s}", .{c.name});
                if (c.type) |class| {
                    w(o, ": ", .{});
                    expr(o, class);
                }
                w(o, "\n", .{});
                block(o, c.body, depth + 1);
            }
            if (t.finally_) |f| {
                pad(o, depth);
                w(o, "finally\n", .{});
                block(o, f, depth + 1);
            }
            pad(o, depth);
            w(o, ")", .{});
        },
        .test_ => |t| {
            w(o, "(test \"{s}\"\n", .{t.name});
            block(o, t.body, depth + 1);
            pad(o, depth);
            w(o, ")", .{});
        },
        .subshell => |b| {
            w(o, "(subshell\n", .{});
            block(o, b, depth + 1);
            pad(o, depth);
            w(o, ")", .{});
        },
        .import => |im| w(o, "(import \"{s}\" as {s})", .{ im.path, im.alias }),
        .expr => |e| expr(o, e),
        .command => |cl| commandList(o, cl),
        .show => |sh| {
            w(o, "(show ", .{});
            expr(o, sh.e);
            for (sh.redirs) |rd| {
                w(o, " ({s}", .{@tagName(rd.kind)});
                if (rd.target) |t| {
                    w(o, " ", .{});
                    word(o, t);
                }
                w(o, ")", .{});
            }
            w(o, ")", .{});
        },
        .block => |b| {
            w(o, "(block\n", .{});
            block(o, b, depth + 1);
            pad(o, depth);
            w(o, ")", .{});
        },
    }
    w(o, "  ; {d}:{d}\n", .{ loc.line, loc.col });
}

/// Render a whole program.
pub fn program(stmts: []const ast.Stmt) []const u8 {
    var o: Out = .empty;
    block(&o, stmts, 0);
    return o.items;
}
