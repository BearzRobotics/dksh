// SPDX-License-Identifier: GPL-2.0-or-later
//! Error codes and `help:` lines. A hint is given only when it is likely to be
//! the fix; `tests/hints.py` applies the replacements it names and runs them.
//! The explanations of the codes are in helpdata.zig.

const std = @import("std");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const builtins = @import("builtins.zig");
const data = @import("helpdata.zig");

pub const Code = data.Code;

pub const Hint = struct { code: Code, text: []const u8 = "" };

pub fn codeText(code: Code) []const u8 {
    for (data.codes) |c| if (c.tag == code) return c.code;
    unreachable;
}

// ------------------------------------------------------------ similar names

/// Letters to add, remove, change or swap with a neighbour to get from `a` to `b`.
fn distance(a: []const u8, b: []const u8) usize {
    var d: [34][34]u8 = undefined;
    if (a.len > 32 or b.len > 32) return 64;
    for (0..a.len + 1) |i| d[i][0] = @intCast(i);
    for (0..b.len + 1) |j| d[0][j] = @intCast(j);
    for (1..a.len + 1) |i| {
        for (1..b.len + 1) |j| {
            const cost: u8 = if (a[i - 1] == b[j - 1]) 0 else 1;
            var v = @min(d[i - 1][j - 1] + cost, @min(d[i - 1][j], d[i][j - 1]) + 1);
            if (i > 1 and j > 1 and a[i - 1] == b[j - 2] and a[i - 2] == b[j - 1]) v = @min(v, d[i - 2][j - 2] + 1);
            d[i][j] = v;
        }
    }
    return d[a.len][b.len];
}

/// The one name close to `name`. Two equally close names give none: a guess
/// would be wrong half the time.
pub const Nearest = struct {
    name: []const u8,
    best: ?[]const u8 = null,
    at: usize = 64,
    tied: bool = false,

    pub fn add(n: *Nearest, candidate: []const u8) void {
        const limit: usize = if (n.name.len < 3) 0 else if (n.name.len < 6) 1 else 2;
        const d = distance(n.name, candidate);
        if (d == 0 or d > limit or d > n.at) return;
        if (d == n.at) {
            if (!std.mem.eql(u8, n.best.?, candidate)) n.tied = true;
            return;
        }
        n.best = candidate;
        n.at = d;
        n.tied = false;
    }

    pub fn get(n: Nearest) ?[]const u8 {
        return if (n.tied) null else n.best;
    }
};

// ----------------------------------------------------------------- literals

fn isName(s: []const u8) bool {
    if (s.len == 0 or !(std.ascii.isAlphabetic(s[0]) or s[0] == '_')) return false;
    for (s) |c| if (!(std.ascii.isAlphanumeric(c) or c == '_')) return false;
    return true;
}

/// `s` as a double-quoted dksh string.
fn quoted(s: []const u8) []const u8 {
    var o: std.ArrayList(u8) = .empty;
    o.append(mem.gpa, '"') catch {};
    for (s) |c| {
        if (c == '"' or c == '\\' or c == '$') o.append(mem.gpa, '\\') catch {};
        o.append(mem.gpa, c) catch {};
    }
    o.append(mem.gpa, '"') catch {};
    return o.items;
}

fn unquote(s: []const u8) []const u8 {
    if (s.len >= 2 and (s[0] == '"' or s[0] == '\'') and s[s.len - 1] == s[0]) return s[1 .. s.len - 1];
    return s;
}

/// The right side of a bash-style assignment, written as a dksh expression.
pub fn expression(rhs: []const u8) []const u8 {
    if (rhs.len == 0) return "\"\"";
    if (rhs[0] == '$' and isName(rhs[1..])) return mem.print("env.{s}", .{rhs[1..]});
    for (rhs) |c| {
        if (!(std.ascii.isAlphanumeric(c) or c == '_' or c == '.' or c == '/' or c == '-' or c == ':')) return rhs;
    }
    if (std.mem.eql(u8, rhs, "true") or std.mem.eql(u8, rhs, "false") or std.mem.eql(u8, rhs, "null")) return rhs;
    if (std.fmt.parseInt(i64, rhs, 0)) |_| return rhs else |_| {}
    if (std.ascii.isDigit(rhs[0])) {
        if (std.fmt.parseFloat(f64, rhs)) |_| return rhs else |_| {}
    }
    return quoted(rhs);
}

// ------------------------------------------------------------- parse errors

fn lineAt(src: []const u8, pos: usize) []const u8 {
    var a = @min(pos, src.len);
    while (a > 0 and src[a - 1] != '\n') a -= 1;
    var b = @min(pos, src.len);
    while (b < src.len and src[b] != '\n') b += 1;
    return std.mem.trim(u8, src[a..b], " \t\r");
}

fn leadingName(s: []const u8) []const u8 {
    var n: usize = 0;
    while (n < s.len and (std.ascii.isAlphanumeric(s[n]) or s[n] == '_')) n += 1;
    return s[0..n];
}

fn word(line: []const u8, w: []const u8) bool {
    return std.mem.eql(u8, leadingName(line), w);
}

/// A bash `case ... in` is open above `pos`.
fn inCase(src: []const u8, pos: usize) bool {
    var lines = std.mem.splitScalar(u8, src[0..@min(pos, src.len)], '\n');
    var open = false;
    while (lines.next()) |l| {
        const line = std.mem.trim(u8, l, " \t\r");
        if (word(line, "case") and std.mem.endsWith(u8, line, " in")) open = true;
        if (word(line, "esac")) open = false;
    }
    return open;
}

/// What a parse error at `pos` most likely is, when it is a habit from bash.
/// Only ever asked about source that has already failed to parse.
pub fn parse(src: []const u8, pos: usize, message: []const u8) ?Hint {
    if (std.mem.startsWith(u8, message, "dksh has no here-documents")) {
        return .{ .code = .here_document, .text = "give the text as a string: `cat <<< \"one line\"`, or \"\"\"...\"\"\" for several" };
    }
    const line = lineAt(src, pos);
    if (std.mem.indexOf(u8, line, "$((") != null) {
        return .{ .code = .arithmetic, .text = "arithmetic needs no special form: `${1 + 2}` in a command, `1 + 2` in an expression" };
    }
    if (std.mem.indexOf(u8, line, "${")) |at| {
        const rest = line[at + 2 ..];
        const name = leadingName(rest);
        if (name.len > 0 and (std.mem.startsWith(u8, rest[name.len..], ":-") or std.mem.startsWith(u8, rest[name.len..], ":="))) {
            return .{ .code = .default_value, .text = mem.print("write `${{env.{s} orelse \"value\"}}` (without `env.` for your own variable)", .{name}) };
        }
    }
    if (std.mem.indexOf(u8, line, ">&2") != null) {
        return .{ .code = .stderr_redirect, .text = "write to standard error with `printErr(\"message\")`" };
    }
    const first = leadingName(line);
    if (word(line, "function") or word(line, "def")) {
        const name = leadingName(std.mem.trimStart(u8, line[first.len..], " \t"));
        return .{ .code = .function_keyword, .text = mem.print("functions are written `fn {s}() {{ }}`", .{if (name.len > 0) name else "name"}) };
    }
    if (first.len > 0 and std.mem.startsWith(u8, std.mem.trimStart(u8, line[first.len..], " \t"), "()")) {
        const after = std.mem.trimStart(u8, std.mem.trimStart(u8, line[first.len..], " \t")[2..], " \t");
        if (std.mem.startsWith(u8, after, "{")) return .{ .code = .function_keyword, .text = mem.print("functions are written `fn {s}() {{ }}`", .{first}) };
    }
    if (word(line, "for")) {
        const rest = std.mem.trimStart(u8, line[3..], " \t");
        if (rest.len > 0 and rest[0] != '(') {
            const name = leadingName(rest);
            return .{ .code = .for_parentheses, .text = mem.print("write `for ({s} in [\"a\", \"b\"]) {{ }}`", .{if (name.len > 0) name else "x"}) };
        }
    }
    if (word(line, "case") or inCase(src, pos)) return .{ .code = .case_statement, .text = "use `switch (value) { \"a\" => print(1), else => print(2) }`" };
    const starts_block = word(line, "if") or word(line, "while") or word(line, "elif") or word(line, "until");
    const bash_words = std.mem.indexOf(u8, line, "; then") != null or std.mem.indexOf(u8, line, "; do") != null or
        std.mem.endsWith(u8, line, " then") or std.mem.endsWith(u8, line, " do");
    if ((starts_block and bash_words) or word(line, "then") or word(line, "do")) {
        return .{ .code = .bash_blocks, .text = "blocks use braces, with no then, do, fi or done: `if [ -f x ] { echo yes }`" };
    }
    if (starts_block and pos < src.len and src[pos] == '=' and (pos + 1 >= src.len or src[pos + 1] != '=')) {
        return .{ .code = .assign_in_condition, .text = "to compare, use `==`" };
    }
    return null;
}

// -------------------------------------------------------- missing commands

fn blockWord(name: []const u8) ?[]const u8 {
    for ([_][]const u8{ "then", "fi", "do", "done", "esac" }) |w| {
        if (std.mem.eql(u8, name, w)) return "blocks use braces, with no then, do, fi or done: `if [ -f x ] { echo yes }`";
    }
    if (std.mem.eql(u8, name, "elif")) return "write `else if`";
    return null;
}

/// A bash builtin that dksh does not have, with its dksh form.
fn bashBuiltin(argv: []const []const u8) ?Hint {
    const name = argv[0];
    if (blockWord(name)) |t| return .{ .code = .bash_blocks, .text = t };
    const arg: []const u8 = if (argv.len > 1) argv[1] else "";
    const eq = std.mem.indexOfScalar(u8, arg, '=');
    const left = if (eq) |i| arg[0..i] else arg;
    const right: []const u8 = if (eq) |i| arg[i + 1 ..] else "";
    const one = argv.len == 2 and isName(left);
    if (std.mem.eql(u8, name, "export")) {
        const text = if (one and eq != null) mem.print("write `env.{s} = {s}`", .{ left, quoted(right) }) else "set environment variables with `env.NAME = \"value\"`";
        return .{ .code = .bash_builtin, .text = text };
    }
    if (std.mem.eql(u8, name, "unset")) {
        const text = if (one and eq == null) mem.print("write `env.{s} = null`", .{left}) else "remove an environment variable with `env.NAME = null`";
        return .{ .code = .bash_builtin, .text = text };
    }
    for ([_][]const u8{ "local", "declare", "let", "typeset", "readonly" }) |w| {
        if (!std.mem.eql(u8, name, w)) continue;
        const keyword = if (std.mem.eql(u8, name, "readonly")) "const" else "var";
        const text = if (one and eq != null) mem.print("write `{s} {s} = {s}`", .{ keyword, left, expression(right) }) else mem.print("declare a variable with `{s} name = value`", .{keyword});
        return .{ .code = .bash_builtin, .text = text };
    }
    if (std.mem.eql(u8, name, "alias")) {
        var plain = one and eq != null and right.len > 0;
        for (right) |c| {
            if (!(std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, " _-./=", c) != null)) plain = false;
        }
        if (!plain) return .{ .code = .bash_builtin, .text = "dksh has no aliases; write a function: `fn ll(...args) { ls -l @args }`" };
        // A function that calls its own name would call itself.
        const self = std.mem.startsWith(u8, right, left) and (right.len == left.len or right[left.len] == ' ');
        return .{ .code = .bash_builtin, .text = mem.print("dksh has no aliases; write `fn {s}(...args) {{ {s}{s} @args }}`", .{ left, if (self) "command " else "", right }) };
    }
    return null;
}

/// The one command whose name is close to `name`: the shell's own first, then
/// programs on `path`.
fn nearCommand(name: []const u8, functions: []const []const u8, path: []const u8) ?[]const u8 {
    var own: Nearest = .{ .name = name };
    for (builtins.commandNames()) |c| own.add(c.name);
    for (functions) |f| own.add(f);
    if (own.get()) |b| return b;
    var other: Nearest = .{ .name = name };
    var it = std.mem.splitScalar(u8, path, ':');
    while (it.next()) |dir| {
        if (dir.len == 0) continue;
        const names = sys.listDir(mem.gpa, dir) catch continue;
        for (names) |n| other.add(n);
    }
    return other.get();
}

/// `argv[0]` was not found. `functions` are the script's own, `path` is PATH.
/// `read x`, with bash's -p and -s. `loop`: it is the condition of a `while`.
fn read(argv: []const []const u8, loop: bool) Hint {
    var prompt: []const u8 = "";
    var secret = false;
    var name: []const u8 = "line";
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const a = argv[i];
        if (a.len > 1 and a[0] == '-') {
            if (std.mem.indexOfScalar(u8, a, 's') != null) secret = true;
            if (a[a.len - 1] == 'p' and i + 1 < argv.len) {
                i += 1;
                prompt = argv[i];
            }
        } else if (isName(a)) name = a;
    }
    const text = if (loop)
        mem.print("to go over every line of input write `for ({s} in readLines()) {{ }}`", .{name})
    else
        mem.print("write `var {s} = {s}({s})`", .{ name, if (secret) "term.readPassword" else "input", if (prompt.len > 0) quoted(prompt) else "" });
    return .{ .code = .read_input, .text = text };
}

/// `x + 1`, `x == 1` or `x` alone, where `x` is a variable: a line that starts
/// with a name is a command.
pub fn variableCommand(argv: []const []const u8) Hint {
    const name = argv[0];
    const lead = mem.print("`{s}` is a variable, and a line that starts with a name is a command", .{name});
    if (argv.len == 1) return .{ .code = .command_not_found, .text = mem.print("`{s}` is a variable; to show it write `print({s})`", .{ name, name }) };
    const op = argv[1];
    for ([_][]const u8{ "==", "!=", "<", "<=", ">", ">=" }) |c| {
        if (std.mem.eql(u8, op, c)) return .{ .code = .command_not_found, .text = mem.print("{s}; to compare write `if ({s} {s} ...) {{ }}`", .{ lead, name, op }) };
    }
    for ([_][]const u8{ "+", "-", "*", "/", "%", "**", "|", "&", "^", "<<", ">>" }) |c| {
        if (!std.mem.eql(u8, op, c)) continue;
        const expr = std.mem.join(mem.gpa, " ", argv) catch return .{ .code = .command_not_found };
        return .{ .code = .command_not_found, .text = mem.print("{s}; to see the result write `print({s})`, to change the variable write `{s} = {s}`", .{ lead, expr, name, expr }) };
    }
    return .{ .code = .command_not_found, .text = mem.print("{s}; to show a value write `print(...)`, to change the variable write `{s} = ...`", .{ lead, name }) };
}

/// `5`, `-2`, `3.5`: a word that is a number.
fn isNumber(w: []const u8) bool {
    var i: usize = 0;
    if (i < w.len and w[i] == '-') i += 1;
    if (i >= w.len or !std.ascii.isDigit(w[i])) return false;
    while (i < w.len and (std.ascii.isDigit(w[i]) or w[i] == '.' or w[i] == '_')) i += 1;
    return i == w.len;
}

pub fn missingCommand(argv: []const []const u8, functions: []const []const u8, path: []const u8, loop: bool) Hint {
    if (bashBuiltin(argv)) |h| return h;
    if (std.mem.eql(u8, argv[0], "read")) return read(argv, loop);
    const name = argv[0];
    if (isNumber(name)) {
        return .{ .code = .command_not_found, .text = mem.print("`{s}` is a number, not a command; to show a value write `print({s})`, and a switch arm gives its value without braces: `pattern => {s}`", .{ name, name, name }) };
    }
    if (argv.len > 2 and isName(name) and (std.mem.eql(u8, argv[1], "==") or std.mem.eql(u8, argv[1], "!="))) {
        return .{ .code = .command_not_found, .text = mem.print("to compare values, put the condition in parentheses: `if ({s} {s} ...) {{ }}`", .{ name, argv[1] }) };
    }
    if (std.mem.indexOfScalar(u8, name, '/') == null) {
        if (nearCommand(name, functions, path)) |n| return .{ .code = .command_not_found, .text = mem.print("there is a command with a similar name: `{s}`", .{n}) };
    }
    return .{ .code = .command_not_found };
}

// ------------------------------------------------------------------ members

/// `where(.size > 1)` on items that are not records.
pub fn itemMethod(name: []const u8) []const u8 {
    const hint = method("x", name);
    if (hint.len == 0) return "";
    if (std.mem.eql(u8, name, "length") or std.mem.eql(u8, name, "size")) return "the items have no fields; write a function of the item: `x => len(x)`";
    return mem.print("the items have no fields; write a function of the item: `x => {s}(x)`", .{name});
}

/// `s.upper()`: functions take the value as their first argument.
pub fn method(object: []const u8, name: []const u8) []const u8 {
    if (std.mem.eql(u8, name, "length") or std.mem.eql(u8, name, "size")) return mem.print("write `len({s})`", .{object});
    for ([_][]const u8{ "upper", "lower", "trim", "split", "join", "replace", "contains", "startsWith", "endsWith", "toAscii", "fromAscii", "isAscii", "isUtf8", "nonAscii", "len", "push", "pop", "sort", "map", "filter", "indexOf", "substr", "chars", "insert", "remove", "keys", "values" }) |f| {
        if (std.mem.eql(u8, name, f)) return mem.print("functions take the value first: `{s}({s}, ...)`", .{ f, object });
    }
    return "";
}

test "similar names" {
    var n: Nearest = .{ .name = "ehco" };
    n.add("cd");
    n.add("echo");
    try std.testing.expectEqualStrings("echo", n.get().?);
    var tie: Nearest = .{ .name = "cat_" };
    tie.add("cat1");
    tie.add("cat2");
    try std.testing.expect(tie.get() == null);
}

test "codes are never reused" {
    // Every code ever given out, with what it means. A code that is dropped
    // stays here; a new one takes a new number.
    const given = [_][2][]const u8{
        .{ "E0001", "undefined_name" },       .{ "E0002", "renamed_function" },
        .{ "E0003", "assign_undeclared" },    .{ "E0004", "command_not_found" },
        .{ "E0005", "already_declared" },     .{ "E0006", "assign_constant" },
        .{ "E0007", "argument_count" },       .{ "E0008", "operand_types" },
        .{ "E0009", "condition_not_bool" },   .{ "E0010", "array_argument" },
        .{ "E0011", "missing_field" },        .{ "E0012", "no_members" },
        .{ "E0013", "index_range" },          .{ "E0014", "conversion" },
        .{ "E0101", "bash_blocks" },          .{ "E0102", "for_parentheses" },
        .{ "E0103", "function_keyword" },     .{ "E0104", "assign_in_condition" },
        .{ "E0105", "arithmetic" },           .{ "E0106", "default_value" },
        .{ "E0107", "here_document" },        .{ "E0108", "stderr_redirect" },
        .{ "E0109", "bash_builtin" },         .{ "E0110", "backticks" },
        .{ "E0111", "positional_parameter" }, .{ "E0112", "echo_variable_name" },
        .{ "E0113", "case_statement" },       .{ "E0114", "substitution_as_command" },
        .{ "E0015", "jump_outside_loop" },    .{ "E0115", "command_in_condition" },
        .{ "E0116", "jump_as_command" },      .{ "E0117", "compare_as_redirect" },
        .{ "E0118", "brace_block" },          .{ "E0119", "read_input" },
        .{ "E0120", "slash_comment" },    .{ "E0121", "reserved_name" },
        .{ "E0122", "space_before_paren" },
        .{ "E0123", "group_hidden" },
        .{ "E0124", "map_in_arm" },          .{ "E0125", "substitution_statements" },
    };
    for (given, 0..) |g, i| {
        for (given[0..i]) |other| try std.testing.expect(!std.mem.eql(u8, g[0], other[0]));
    }
    for (data.codes) |c| {
        var found = false;
        for (given) |g| {
            if (std.mem.eql(u8, g[0], c.code)) {
                try std.testing.expectEqualStrings(g[1], @tagName(c.tag));
                found = true;
            }
        }
        try std.testing.expect(found);
    }
    // Every tag has an explanation.
    inline for (@typeInfo(Code).@"enum".field_names) |name| {
        var found = false;
        for (data.codes) |c| found = found or std.mem.eql(u8, name, @tagName(c.tag));
        try std.testing.expect(found);
    }
}
