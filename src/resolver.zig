// SPDX-License-Identifier: GPL-2.0-or-later
//! Name resolution before execution (SPEC 4): typos in variable names are
//! caught early, and `super.init` rules for classes are checked.

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const builtins = @import("builtins.zig");
const hints = @import("hints.zig");
const source = @import("source.zig");
const sys = @import("sys.zig");

const Expr = ast.Expr;
const Stmt = ast.Stmt;
const Span = ast.Span;

pub const Diag = struct { message: []const u8, span: Span, warning: bool = false, code: ?hints.Code = null, hint: []const u8 = "" };

/// Print a diagnostic.
pub fn report(d: Diag) void {
    const code: ?[]const u8 = if (d.code) |c| hints.codeText(c) else null;
    sys.write(2, source.renderHint(if (d.warning) "warning" else "error", d.message, d.span, code, d.hint));
}

/// Set by `dksh -n` to also report shadowed variables.
pub var warn_shadow = false;

const Binding = union(enum) {
    /// The name is an enum with these members.
    enum_type: *const ast.EnumDecl,
    /// The name holds a member of that enum.
    enum_value: *const ast.EnumDecl,
};

const Scope = struct {
    /// What is known about a name, for checking switches.
    types: std.StringHashMapUnmanaged(Binding) = .empty,
    /// Names whose declaration has been passed.
    visible: std.StringHashMapUnmanaged(void) = .empty,
    /// Names declared with `var` or `const`, once passed.
    variables: std.StringHashMapUnmanaged(void) = .empty,
    /// Every name declared directly in this block (for forward use inside fns).
    all: std.StringHashMapUnmanaged(void) = .empty,
    /// The names of this block that cannot be assigned: `const`, functions,
    /// classes, enums and imports.
    constants: std.StringHashMapUnmanaged(void) = .empty,
};

const Resolver = struct {
    scopes: std.ArrayList(Scope) = .empty,
    diags: std.ArrayList(Diag) = .empty,
    fn_depth: u32 = 0,
    in_method: bool = false,
    /// Names assigned anywhere, found by a first pass: their type is not known.
    assigned: *std.StringHashMapUnmanaged(void),
    /// The program runs `source` somewhere (also found by the first pass), and
    /// whether this pass has gone by one. From there on, and in any function
    /// of such a program, an unknown name may come from the file read.
    sources: *bool,
    source_seen: bool = false,

    fn oom() noreturn {
        @panic("out of memory");
    }

    fn push(r: *Resolver, stmts: []const Stmt) void {
        var s: Scope = .{};
        for (stmts) |st| switch (st.kind) {
            .var_decl => |d| {
                s.all.put(mem.gpa, d.name, {}) catch oom();
                if (d.is_const) s.constants.put(mem.gpa, d.name, {}) catch oom();
            },
            .unpack => |u| for (u.names) |name| {
                s.all.put(mem.gpa, name, {}) catch oom();
                if (u.is_const and !std.mem.eql(u8, name, "_")) s.constants.put(mem.gpa, name, {}) catch oom();
            },
            .fn_decl => |f| {
                s.all.put(mem.gpa, f.name, {}) catch oom();
                s.constants.put(mem.gpa, f.name, {}) catch oom();
                s.visible.put(mem.gpa, f.name, {}) catch oom(); // hoisted
            },
            .class_decl => |c| {
                s.all.put(mem.gpa, c.name, {}) catch oom();
                s.constants.put(mem.gpa, c.name, {}) catch oom();
            },
            .enum_decl => |d| {
                s.all.put(mem.gpa, d.name, {}) catch oom();
                s.constants.put(mem.gpa, d.name, {}) catch oom();
                s.types.put(mem.gpa, d.name, .{ .enum_type = d }) catch oom();
            },
            .import => |im| {
                s.all.put(mem.gpa, im.alias, {}) catch oom();
                s.constants.put(mem.gpa, im.alias, {}) catch oom();
            },
            else => {},
        };
        r.scopes.append(mem.gpa, s) catch oom();
    }

    fn pop(r: *Resolver) void {
        _ = r.scopes.pop();
    }

    fn declare(r: *Resolver, name: []const u8, span: Span) void {
        // At the top of a file this is always said: the group is not reachable
        // by its name for the rest of the file. Inside a function, only with -n.
        if ((warn_shadow or r.scopes.items.len == 2) and builtins.isGroup(name) and !std.mem.eql(u8, name, "std")) {
            r.warn(span, "`{s}` hides the built-in group of that name; it is still `std.{s}`", .{ name, name });
        }
        if (warn_shadow and std.mem.eql(u8, name, "input")) r.warn(span, "`input` hides the built-in function of that name", .{});
        if (warn_shadow and r.scopes.items.len > 1) {
            var i = r.scopes.items.len - 1;
            while (i > 0) {
                i -= 1;
                if (r.scopes.items[i].visible.contains(name)) {
                    r.warn(span, "`{s}` shadows a variable from an outer scope", .{name});
                    break;
                }
            }
        }
        const top = &r.scopes.items[r.scopes.items.len - 1];
        _ = top.types.remove(name);
        top.visible.put(mem.gpa, name, {}) catch oom();
        top.all.put(mem.gpa, name, {}) catch oom();
    }

    /// Is `name`, as seen here, one that cannot be assigned?
    fn isConstant(r: *Resolver, name: []const u8) bool {
        var i = r.scopes.items.len;
        while (i > 0) {
            i -= 1;
            if (r.scopes.items[i].visible.contains(name)) return r.scopes.items[i].constants.contains(name);
        }
        // Not passed yet: a function body may use what is declared below it.
        i = r.scopes.items.len;
        while (i > 0) {
            i -= 1;
            if (r.scopes.items[i].all.contains(name)) return r.scopes.items[i].constants.contains(name);
        }
        return false;
    }

    fn err(r: *Resolver, span: Span, comptime fmt: []const u8, args: anytype) void {
        r.diags.append(mem.gpa, .{ .message = mem.print(fmt, args), .span = span }) catch oom();
    }

    fn warn(r: *Resolver, span: Span, comptime fmt: []const u8, args: anytype) void {
        r.diags.append(mem.gpa, .{ .message = mem.print(fmt, args), .span = span, .warning = true }) catch oom();
    }

    /// Code and `help:` line of the diagnostic just added.
    fn mark(r: *Resolver, code: hints.Code, hint: []const u8) void {
        const d = &r.diags.items[r.diags.items.len - 1];
        d.code = code;
        d.hint = hint;
    }

    /// Words that run, but are most likely a habit from bash.
    fn habits(r: *Resolver, cmd: ast.Command) void {
        for (cmd.words) |w| {
            if (w.parts.len == 0 or w.parts[0] != .text or w.parts[0].text.quoted) continue;
            const t = w.parts[0].text.s;
            if (t.len > 1 and t[0] == '`') {
                const src = source.get(w.span.file).text;
                const from = @min(w.span.start + 1, src.len);
                const line_end = std.mem.indexOfScalarPos(u8, src, from, '\n') orelse src.len;
                if (std.mem.indexOfScalar(u8, src[from..line_end], '`')) |n| {
                    r.warn(w.span, "backticks are ordinary characters in dksh", .{});
                    r.mark(.backticks, mem.print("to capture a command's output write `$({s})`", .{src[from..][0..n]}));
                }
            }
        }
        // `{1..5}` is passed on as those five characters.
        for (cmd.words) |w| {
            if (w.parts.len != 1 or w.parts[0] != .text or w.parts[0].text.quoted) continue;
            const t = w.parts[0].text.s;
            if (t.len < 6 or t[0] != '{' or t[t.len - 1] != '}') continue;
            const dots = std.mem.indexOf(u8, t, "..") orelse continue;
            const a = std.fmt.parseInt(i64, t[1..dots], 10) catch continue;
            const b = std.fmt.parseInt(i64, t[dots + 2 .. t.len - 1], 10) catch continue;
            r.warn(w.span, "braces do not make a list in dksh", .{});
            r.mark(.bash_syntax, mem.print("a range is written `{d}..{d}`, which stops before {d}: `for (i in {d}..{d}) {{ }}`", .{ a, b +| 1, b +| 1, a, b +| 1 }));
        }
        // `x{a,b}y` is passed on as it is written: there is no brace expansion.
        for (cmd.words) |w| {
            if (w.parts.len != 1 or w.parts[0] != .text or w.parts[0].text.quoted) continue;
            const t = w.parts[0].text.s;
            const open = std.mem.indexOfScalar(u8, t, '{') orelse continue;
            const close = std.mem.indexOfScalarPos(u8, t, open, '}') orelse continue;
            if (std.mem.indexOfScalar(u8, t[open..close], ',') == null) continue;
            if (std.mem.indexOfAny(u8, t, "\\$\"'") != null) continue;
            r.warn(w.span, "braces do not make a list in dksh", .{});
            r.mark(.bash_syntax, "there is no brace expansion: the word is passed as written; write the words out, or use a loop over a list");
        }
        for (cmd.words) |w| for (w.parts) |part| {
            if (part != .text or part.text.quoted) continue;
            const t = part.text.s;
            const at = std.mem.indexOfScalar(u8, t, '$') orelse continue;
            if (at + 1 >= t.len) continue;
            const c = t[at + 1];
            const hint: []const u8 = switch (c) {
                '1'...'9' => mem.print("a script's arguments are `args`: `${{args[{d}]}}`", .{c - '1'}),
                '@', '*' => "all of a script's arguments are `@args`",
                '#' => "the number of arguments is `${len(args)}`",
                '?' => "the last command's status is `status`, or `status()` in an expression; `status(cmd)` runs a command and gives its status",
                '$' => "the shell's process id is `${sys.pid()}`",
                else => continue,
            };
            // `$?` is a glob pattern too: running it would only say "no matches".
            if (c == '?') r.err(w.span, "`${c}` is not a variable in dksh", .{c}) else r.warn(w.span, "`${c}` is not a variable in dksh", .{c});
            r.mark(.positional_parameter, hint);
        };
        r.comparison(cmd);
        r.variableTimes(cmd);
        // `echo name` where `name` is a variable of this script.
        if (cmd.words.len != 2) return;
        const first = cmd.words[0];
        const second = cmd.words[1];
        if (first.parts.len != 1 or first.parts[0] != .text or !std.mem.eql(u8, first.parts[0].text.s, "echo")) return;
        if (second.parts.len != 1 or second.parts[0] != .text or second.parts[0].text.quoted) return;
        const name = second.parts[0].text.s;
        for (r.scopes.items) |scope| {
            if (!scope.variables.contains(name)) continue;
            r.warn(second.span, "this prints the word `{s}`, not the variable", .{name});
            r.mark(.echo_variable_name, mem.print("write `echo ${s}`, or `echo \"{s}\"` to mean the word", .{ name, name }));
            return;
        }
    }

    /// `n * 2`, where `n` is a variable: the line is a command named `n`, and `*`
    /// is a pattern for file names.
    fn variableTimes(r: *Resolver, cmd: ast.Command) void {
        if (cmd.words.len < 2) return;
        const first = cmd.words[0];
        const second = cmd.words[1];
        if (first.parts.len != 1 or first.parts[0] != .text or first.parts[0].text.quoted) return;
        if (second.parts.len != 1 or second.parts[0] != .text or second.parts[0].text.quoted) return;
        const name = first.parts[0].text.s;
        const op = second.parts[0].text.s;
        if (!std.mem.eql(u8, op, "*") and !std.mem.eql(u8, op, "**")) return;
        for (r.scopes.items) |scope| {
            if (!scope.variables.contains(name)) continue;
            r.warn(first.span, "`{s}` is a variable, and a line that starts with a name is a command", .{name});
            var text: std.ArrayList(u8) = .empty;
            for (cmd.words) |w| {
                if (w.parts.len != 1 or w.parts[0] != .text or w.parts[0].text.quoted) {
                    text.clearRetainingCapacity();
                    break;
                }
                if (text.items.len > 0) text.append(mem.gpa, ' ') catch oom();
                text.appendSlice(mem.gpa, w.parts[0].text.s) catch oom();
            }
            r.mark(.command_not_found, if (text.items.len > 0) mem.print("to compute with it write `print({s})`", .{text.items}) else "to compute with it write `print(...)`");
            return;
        }
    }

    /// `n > 3` without parentheses, where `n` is a variable.
    fn comparison(r: *Resolver, cmd: ast.Command) void {
        if (cmd.words.len != 1 or cmd.redirs.len != 1) return;
        const first = cmd.words[0];
        if (first.parts.len != 1 or first.parts[0] != .text or first.parts[0].text.quoted) return;
        const name = first.parts[0].text.s;
        const redirect = cmd.redirs[0];
        const sign: []const u8 = switch (redirect.kind) {
            .out => ">",
            .in => "<",
            else => return,
        };
        const target = redirect.target orelse return;
        if (target.parts.len != 1 or target.parts[0] != .text or target.parts[0].text.quoted) return;
        const t = target.parts[0].text.s;
        // `>= 3` redirects to a file named `=`.
        if (t.len == 0 or !(std.ascii.isDigit(t[0]) or t[0] == '=')) return;
        for (r.scopes.items) |scope| {
            if (!scope.variables.contains(name)) continue;
            r.warn(redirect.span, "`{s}` redirects here; it does not compare", .{sign});
            r.mark(.compare_as_redirect, mem.print("to compare, put it in parentheses: `({s} {s}{s}{s})`", .{ name, sign, if (t[0] == '=') "" else " ", t }));
            return;
        }
    }

    fn known(r: *Resolver, name: []const u8) bool {
        if (builtins.find(name) != null or builtins.isGroup(name)) return true;
        var i = r.scopes.items.len;
        while (i > 0) {
            i -= 1;
            const s = r.scopes.items[i];
            if (s.visible.contains(name)) return true;
            if (r.fn_depth > 0 and s.all.contains(name)) return true;
        }
        return false;
    }

    /// `path.base` where `path` is a variable of the script: it hides the
    /// group, and the call would fail only when it runs. Said before anything
    /// does, so that earlier commands have not already run. A warning, not an
    /// error: the variable may be a map that has this field.
    /// `"$env.HOME"`: in a string `$name` takes only the name, so this puts the
    /// whole environment in the text and then `.HOME`. `env` is always a map, so
    /// it is certain; for other names the text may be meant.
    fn envField(r: *Resolver, x: *const Expr, next: ?ast.StrPart) void {
        if (x.kind != .ident or !std.mem.eql(u8, x.kind.ident, "env")) return;
        const n = next orelse return;
        if (n != .lit or n.lit.len < 2 or n.lit[0] != '.') return;
        const c = n.lit[1];
        if (!(std.ascii.isAlphabetic(c) or c == '_')) return;
        var end: usize = 1;
        while (end < n.lit.len and (std.ascii.isAlphanumeric(n.lit[end]) or n.lit[end] == '_')) end += 1;
        const field = n.lit[1..end];
        r.warn(x.span, "`$env` in a string is the whole environment, followed by the text `.{s}`", .{field});
        r.mark(.env_in_string, mem.print("a field takes braces: `${{env.{s}}}`", .{field}));
    }

    /// `testing.tempDir` after it moved to `file.tempDir`.
    fn movedMember(r: *Resolver, span: Span, obj: *const Expr, field: []const u8) void {
        if (obj.kind != .ident or !builtins.isGroup(obj.kind.ident)) return;
        const dotted = mem.print("{s}.{s}", .{ obj.kind.ident, field });
        const now = builtins.renamed(dotted) orelse return;
        var i = r.scopes.items.len;
        while (i > 0) {
            i -= 1;
            if (r.scopes.items[i].visible.contains(obj.kind.ident)) return;
        }
        r.err(span, "`{s}` is now `{s}`", .{ dotted, now });
        r.mark(.renamed_function, mem.print("write `{s}`", .{now}));
    }

    fn hiddenGroup(r: *Resolver, span: Span, obj: *const Expr, field: []const u8) void {
        if (obj.kind != .ident) return;
        const name = obj.kind.ident;
        if (!builtins.isGroup(name)) return;
        const g = builtins.findGroup(name) orelse return;
        if (!g.members.contains(field)) return;
        var i = r.scopes.items.len;
        while (i > 0) {
            i -= 1;
            const sc = r.scopes.items[i];
            if (!sc.visible.contains(name) and !(r.fn_depth > 0 and sc.all.contains(name))) continue;
            r.warn(span, "`{s}` is a variable here, so `{s}.{s}` is not the built-in function; rename the variable to use the group", .{ name, name, field });
            r.mark(.group_hidden, mem.print("rename the variable: `{s}_` or a name that is not a group", .{name}));
            return;
        }
    }

    fn binding(r: *Resolver, name: []const u8) ?Binding {
        var i = r.scopes.items.len;
        while (i > 0) {
            i -= 1;
            if (r.scopes.items[i].types.get(name)) |b| return b;
            if (r.scopes.items[i].visible.contains(name)) return null;
        }
        return null;
    }

    /// The enum that `e` names a member of, when that can be told.
    fn enumOfMember(r: *Resolver, e: *const Expr) ?*const ast.EnumDecl {
        if (e.kind != .member or e.kind.member.obj.kind != .ident) return null;
        const b = r.binding(e.kind.member.obj.kind.ident) orelse return null;
        return if (b == .enum_type) b.enum_type else null;
    }

    fn has(d: *const ast.EnumDecl, name: []const u8) bool {
        for (d.members) |m| {
            if (std.mem.eql(u8, m, name)) return true;
        }
        return false;
    }

    /// Check the arms against the enum, when the types are known here.
    fn checkSwitch(r: *Resolver, sw: *const ast.Switch) void {
        var known_enum: ?*const ast.EnumDecl = r.enumOfMember(sw.subject);
        if (sw.subject.kind == .ident) {
            if (r.binding(sw.subject.kind.ident)) |b| {
                if (b == .enum_value) known_enum = b.enum_value;
            }
        }
        for (sw.arms) |arm| for (arm.patterns) |pat| {
            if (pat.kind != .value) continue;
            if (r.enumOfMember(pat.kind.value)) |d| {
                const name = pat.kind.value.kind.member.name;
                if (!has(d, name)) r.err(pat.span, "{s} has no member `{s}`", .{ d.name, name });
                if (known_enum == null) known_enum = d;
            }
        };
        const d = known_enum orelse return;
        for (sw.arms) |arm| for (arm.patterns) |pat| {
            if (pat.kind == .dot and !has(d, pat.kind.dot)) r.err(pat.span, "{s} has no member `{s}`", .{ d.name, pat.kind.dot });
        };
        if (sw.else_ != null) return;
        next: for (d.members) |m| {
            for (sw.arms) |arm| for (arm.patterns) |pat| switch (pat.kind) {
                .dot => |name| if (std.mem.eql(u8, name, m)) continue :next,
                .value => |x| if (x.kind == .member and std.mem.eql(u8, x.kind.member.name, m)) continue :next,
                .range => {},
            };
            r.err(sw.span, "this switch on {s} does not handle `.{s}`", .{ d.name, m });
        }
    }

    fn armBody(r: *Resolver, body: ast.ArmBody) void {
        switch (body) {
            .expr => |e| r.expr(e),
            .block => |b| r.block(b),
        }
    }

    fn block(r: *Resolver, stmts: []const Stmt) void {
        r.push(stmts);
        defer r.pop();
        for (stmts) |*s| r.stmt(s);
    }

    fn cond(r: *Resolver, c: ast.Cond) void {
        switch (c) {
            .expr => |e| r.expr(e),
            .cmd => |cl| r.commandList(cl),
        }
    }

    fn stmt(r: *Resolver, s: *const Stmt) void {
        switch (s.kind) {
            .var_decl => |d| {
                r.expr(d.init);
                r.declare(d.name, s.span);
                r.scopes.items[r.scopes.items.len - 1].variables.put(mem.gpa, d.name, {}) catch oom();
                if (r.enumOfMember(d.init)) |en| {
                    if (d.is_const or !r.assigned.contains(d.name)) {
                        r.scopes.items[r.scopes.items.len - 1].types.put(mem.gpa, d.name, .{ .enum_value = en }) catch oom();
                    }
                }
            },
            .assign => |a| {
                if (a.target.kind == .ident) r.assigned.put(mem.gpa, a.target.kind.ident, {}) catch oom();
                if (a.target.kind == .ident and r.isConstant(a.target.kind.ident)) {
                    r.err(a.target.span, "cannot assign to constant `{s}`", .{a.target.kind.ident});
                    r.mark(.assign_constant, "declare it with `var` if it has to change");
                }
                r.expr(a.target);
                if (a.value) |v| r.expr(v);
            },
            .if_ => |i| {
                r.cond(i.cond);
                r.block(i.then);
                if (i.else_) |e| r.block(e);
            },
            .while_ => |w| {
                r.cond(w.cond);
                r.block(w.body);
            },
            .for_in => |f| {
                r.expr(f.iter);
                if (f.to) |t| r.expr(t);
                r.push(&.{});
                r.declare(f.name, s.span);
                r.block(f.body);
                r.pop();
            },
            .for_c => |f| {
                r.push(&.{});
                defer r.pop();
                if (f.init) |i| r.stmt(i);
                if (f.cond) |c| r.expr(c);
                if (f.step) |st| r.stmt(st);
                r.block(f.body);
            },
            .fn_decl => |d| r.function(d, false),
            .class_decl => |c| r.class(c),
            .enum_decl => |d| {
                r.declare(d.name, s.span);
                r.scopes.items[r.scopes.items.len - 1].types.put(mem.gpa, d.name, .{ .enum_type = d }) catch oom();
            },
            .return_ => |e| if (e) |x| r.expr(x),
            .yield_ => |e| r.expr(e),
            .break_, .continue_ => {},
            .defer_ => |body| r.block(body),
            .unpack => |u| {
                r.expr(u.init);
                for (u.names) |name| {
                    if (!std.mem.eql(u8, name, "_")) r.declare(name, s.span);
                }
            },
            .try_ => |t| {
                r.block(t.body);
                for (t.catches) |c| {
                    if (c.type) |t_expr| r.expr(t_expr);
                    r.push(&.{});
                    r.declare(c.name, c.span);
                    r.block(c.body);
                    r.pop();
                }
                if (t.finally_) |f| r.block(f);
            },
            .subshell => |b| r.block(b),
            .test_ => |t| r.block(t.body),
            .import => |im| r.declare(im.alias, s.span),
            .expr => |e| r.expr(e),
            .command => |cl| r.commandList(cl),
            .show => |sh| {
                r.expr(sh.e);
                for (sh.redirs) |rd| if (rd.target) |t| r.word(t);
            },
            .block => |b| r.block(b),
        }
    }

    fn function(r: *Resolver, d: *ast.FnDecl, is_method: bool) void {
        r.fn_depth += 1;
        defer r.fn_depth -= 1;
        r.push(&.{});
        defer r.pop();
        const saved = r.in_method;
        r.in_method = is_method or r.in_method;
        defer r.in_method = saved;
        if (is_method) {
            r.declare("self", d.span);
            r.declare("super", d.span);
        }
        for (d.params) |p| {
            if (p.default) |def| r.expr(def);
            r.declare(p.name, d.span);
        }
        r.block(d.body);
    }

    fn callsSuperInit(stmts: []const Stmt) bool {
        for (stmts) |s| {
            switch (s.kind) {
                .expr => |e| if (isSuperInit(e)) return true,
                .if_ => |i| {
                    if (callsSuperInit(i.then)) return true;
                    if (i.else_) |el| if (callsSuperInit(el)) return true;
                },
                .block => |b| if (callsSuperInit(b)) return true,
                else => {},
            }
        }
        return false;
    }

    fn isSuperInit(e: *const Expr) bool {
        if (e.kind != .call) return false;
        const callee = e.kind.call.callee;
        if (callee.kind != .member) return false;
        const m = callee.kind.member;
        return m.obj.kind == .ident and std.mem.eql(u8, m.obj.kind.ident, "super") and std.mem.eql(u8, m.name, "init");
    }

    fn class(r: *Resolver, c: *ast.ClassDecl) void {
        if (c.parent) |p| {
            if (!r.known(p)) r.err(c.span, "unknown parent class `{s}`", .{p});
        }
        r.declare(c.name, c.span);
        r.push(&.{});
        defer r.pop();
        for (c.fields) |f| {
            if (f.ty_name.len > 0 and !std.mem.eql(u8, f.ty_name, c.name) and !r.known(f.ty_name)) {
                r.err(f.span, "unknown type `{s}` for field `{s}`; the types are string, int, float, bool, or the name of a struct or enum", .{ f.ty_name, f.name });
            }
            if (f.has_init) r.expr(f.init);
        }
        for (c.methods) |m| {
            r.function(m, true);
            if (c.parent != null and std.mem.eql(u8, m.name, "init") and !callsSuperInit(m.body)) {
                r.err(m.span, "`init` in class {s} must call super.init(...)", .{c.name});
            }
        }
    }

    fn commandList(r: *Resolver, cl: *const ast.CommandList) void {
        r.pipeline(cl.first);
        for (cl.rest) |ch| {
            if (ch.stmt) |tail| r.stmt(tail) else r.pipeline(ch.p);
        }
    }

    fn pipeline(r: *Resolver, p: ast.Pipeline) void {
        for (p.cmds) |c| {
            if (c.words.len > 0 and @import("parser.zig").Parser.isSourceWord(c.words[0])) {
                r.sources.* = true;
                r.source_seen = true;
            }
            r.habits(c);
            for (c.words) |w| r.word(w);
            for (c.redirs) |rd| if (rd.target) |t| r.word(t);
            for (c.assigns) |a| r.word(a.value);
        }
    }

    fn word(r: *Resolver, w: ast.Word) void {
        for (w.parts) |part| switch (part) {
            .expr => |e| r.expr(e),
            .cmd_sub => |c| r.commandList(c.list),
            .splice => |e| r.expr(e),
            else => {},
        };
    }

    fn expr(r: *Resolver, e: *const Expr) void {
        switch (e.kind) {
            .null_, .bool_, .int, .float => {},
            .str => |parts| for (parts, 0..) |p, i| switch (p) {
                .expr => |x| {
                    r.expr(x);
                    r.envField(x, if (i + 1 < parts.len) parts[i + 1] else null);
                },
                else => {},
            },
            .ident => |name| {
                if (std.mem.eql(u8, name, "super") or std.mem.eql(u8, name, "self")) {
                    if (!r.in_method) r.err(e.span, "`{s}` is only valid inside a method", .{name});
                } else if (!r.known(name)) {
                    // A file that `source`s another may get its names from it, so an unknown name is not reported
                    // there. A name that dksh moved or removed is: a script does not define a function called `split`.
                    const sourced = r.sources.* and (r.source_seen or r.fn_depth > 0);
                    if (builtins.removed(name)) |hint| {
                        r.err(e.span, "`{s}` was removed", .{name});
                        r.mark(.renamed_function, hint);
                    } else if (builtins.renamed(name)) |new| {
                        r.err(e.span, "`{s}` is now `{s}`", .{ name, new });
                        r.mark(.renamed_function, mem.print("write `{s}`", .{new}));
                    } else if (std.mem.eql(u8, name, "status")) {
                        r.err(e.span, "`status` is not a variable", .{});
                        r.mark(.positional_parameter, "the last command's status is the command `status`, or `status()` in an expression; `status(cmd)` runs a command and gives its status");
                    } else if (!sourced) {
                        r.err(e.span, "undefined variable `{s}`", .{name});
                        var near: hints.Nearest = .{ .name = name };
                        // Looking at every name costs; the first errors are enough.
                        if (r.diags.items.len <= 50) {
                            for (r.scopes.items) |scope| {
                                var it = scope.visible.keyIterator();
                                while (it.next()) |k| near.add(k.*);
                            }
                            for (builtins.nativeNames()) |n| near.add(n.name);
                        }
                        r.mark(.undefined_name, if (hints.foreignName(name)) |text| text else if (near.get()) |n| mem.print("there is a similar name: `{s}`", .{n}) else hints.undeclared(name));
                    }
                }
            },
            .array => |items| for (items) |i| r.expr(i),
            .map => |entries| for (entries) |en| {
                r.expr(en.key);
                r.expr(en.value);
            },
            .unary => |u| r.expr(u.e),
            .binary => |b| {
                r.expr(b.l);
                r.expr(b.r);
            },
            .ternary => |t| {
                r.expr(t.c);
                r.expr(t.a);
                r.expr(t.b);
            },
            .named => |n| r.expr(n.value),
            .call => |c| {
                r.expr(c.callee);
                for (c.args) |a| r.expr(a);
            },
            .index => |i| {
                r.expr(i.obj);
                r.expr(i.idx);
            },
            .slice => |sl| {
                r.expr(sl.obj);
                if (sl.lo) |x| r.expr(x);
                if (sl.hi) |x| r.expr(x);
            },
            .member => |m| {
                r.movedMember(e.span, m.obj, m.name);
                r.hiddenGroup(e.span, m.obj, m.name);
                r.expr(m.obj);
            },
            .fn_ => |d| r.function(d, false),
            .cmd_sub => |c| r.commandList(c.list),
            .status, .capture => |cl| r.commandList(cl),
            .shell_var, .last_status => {},
            .source => |src| {
                if (src.input) |in| r.expr(in);
                r.commandList(src.list);
            },
            .pipe_name => |pn| r.expr(pn.source),
            .stage => |st| {
                r.expr(st.input);
                for (st.args) |a| r.expr(a);
            },
            .collected => |inner| r.expr(inner),
            .subshell => |b| r.block(b),
            .formatted => |f| r.expr(f.value),
            .switch_ => |sw| {
                r.expr(sw.subject);
                for (sw.arms) |arm| {
                    for (arm.patterns) |pat| switch (pat.kind) {
                        .dot => {},
                        .value => |x| r.expr(x),
                        .range => |range| {
                            r.expr(range.lo);
                            r.expr(range.hi);
                        },
                    };
                    r.armBody(arm.body);
                }
                if (sw.else_) |body| r.armBody(body);
                r.checkSwitch(sw);
            },
        }
    }
};

/// Check a parsed program. Returns errors and warnings (empty when clean).
pub fn resolve(stmts: []const Stmt) []const Diag {
    // The first pass only finds which names are assigned.
    var assigned: std.StringHashMapUnmanaged(void) = .empty;
    var sources = false;
    _ = pass(stmts, &assigned, &sources);
    return pass(stmts, &assigned, &sources);
}

fn pass(stmts: []const Stmt, assigned: *std.StringHashMapUnmanaged(void), sources: *bool) []const Diag {
    var r: Resolver = .{ .assigned = assigned, .sources = sources };
    // The implicit globals every program starts with.
    var base: Scope = .{};
    base.visible.put(mem.gpa, "env", {}) catch @panic("out of memory");
    base.visible.put(mem.gpa, "args", {}) catch @panic("out of memory");
    for (@import("parser.zig").error_classes) |name| base.visible.put(mem.gpa, name, {}) catch @panic("out of memory");
    var it = @import("parser.zig").global_names.keyIterator();
    while (it.next()) |k| base.visible.put(mem.gpa, k.*, {}) catch @panic("out of memory");
    r.scopes.append(mem.gpa, base) catch @panic("out of memory");
    r.block(stmts);
    return r.diags.items;
}
