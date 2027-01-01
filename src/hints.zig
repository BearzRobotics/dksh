// SPDX-License-Identifier: GPL-2.0-or-later
//! Error codes and `help:` lines. A hint is given only when it is likely to be
//! the fix; `tests/hints.py` applies the replacements it names and runs them.
//! The explanations of the codes are in helpdata.zig.

const std = @import("std");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const builtins = @import("builtins.zig");
const data = @import("helpdata.zig");
const chars = @import("text.zig");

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
/// `$PATH:/x` as the string `"${env.PATH}:/x"`; null when the text has anything
/// more than plain `$NAME`s (quotes, backslashes, `$(`, `${`, backticks).
fn interpolated(rhs: []const u8) ?[]const u8 {
    var out: std.ArrayList(u8) = .empty;
    out.append(mem.gpa, '"') catch {};
    var i: usize = 0;
    while (i < rhs.len) {
        const c = rhs[i];
        if (c == '"' or c == '\\' or c == '`') return null;
        if (c != '$') {
            out.append(mem.gpa, c) catch {};
            i += 1;
            continue;
        }
        var j = i + 1;
        while (j < rhs.len and (std.ascii.isAlphanumeric(rhs[j]) or rhs[j] == '_')) j += 1;
        if (j == i + 1 or std.ascii.isDigit(rhs[i + 1])) return null;
        out.print(mem.gpa, "${{env.{s}}}", .{rhs[i + 1 .. j]}) catch {};
        i = j;
    }
    out.append(mem.gpa, '"') catch {};
    return out.items;
}

pub fn expression(rhs: []const u8) []const u8 {
    if (rhs.len == 0) return "\"\"";
    if (rhs[0] == '$' and isName(rhs[1..])) return mem.print("env.{s}", .{rhs[1..]});
    if (std.mem.indexOfScalar(u8, rhs, '$') != null) if (interpolated(rhs)) |text| return text;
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

/// Bash's own punctuation, found anywhere in a line that did not parse.
fn bashSyntax(line: []const u8) ?[]const u8 {
    const has = struct {
        fn f(l: []const u8, what: []const u8) bool {
            return std.mem.indexOf(u8, l, what) != null;
        }
    }.f;
    if (has(line, "${#")) return "the length of text or a list is `len(x)`, written `${len(x)}` in a command";
    if (has(line, "[@]}") or has(line, "[*]}")) return "a list's items as separate words are `@name`";
    if (std.mem.indexOf(u8, line, "${")) |at| {
        const rest = line[at + 2 ..];
        const name = leadingName(rest);
        if (name.len > 0 and rest.len > name.len) {
            const op = rest[name.len];
            if (op == '^') return mem.print("write `${{text.upper({s})}}`", .{name});
            if (op == ',') return mem.print("write `${{text.lower({s})}}`", .{name});
            if (op == '#' or op == '%') return mem.print("cut text with `text.replace({s}, \"old\", \"\")` or a slice `{s}[start..end]`", .{ name, name });
        }
    }
    if (has(line, "<(") or has(line, ">(")) return "dksh has no process substitution; capture with `$(command)`, or write to a file from `path.tempFile()`";
    if (has(line, "|&")) return "write `command 2>&1 | other`";
    if (std.mem.startsWith(u8, line, "((")) return "arithmetic needs no special form: `n++`, `n += 2`, `if (n > 3) { }`";
    if (std.mem.indexOf(u8, line, "=(")) |at| {
        var name_start = at;
        while (name_start > 0 and (std.ascii.isAlphanumeric(line[name_start - 1]) or line[name_start - 1] == '_')) name_start -= 1;
        if (name_start < at) return mem.print("a list is written `var {s} = [1, 2, 3]`", .{line[name_start..at]});
    }
    return null;
}

/// What a parse error at `pos` most likely is, when it is a habit from bash.
/// Only ever asked about source that has already failed to parse.
pub fn parse(src: []const u8, pos: usize, message: []const u8) ?Hint {
    if (std.mem.startsWith(u8, message, "dksh has no here-documents")) {
        return .{ .code = .here_document, .text = "give the text as a string: `cat <<< \"one line\"`, or \"\"\"...\"\"\" for several" };
    }
    const line = lineAt(src, pos);
    // `cmd` is bash's older form of $(cmd).
    if (std.mem.startsWith(u8, message, "unexpected '`'")) {
        return .{ .code = .bash_syntax, .text = "a command's output is `$(command)`, as in `var x = $(echo hi)`" };
    }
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
    if (bashSyntax(line)) |text| return .{ .code = .bash_syntax, .text = text };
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
    if (std.mem.eql(u8, name, "type")) {
        const text = if (argv.len > 1 and argv[1].len > 0 and argv[1][0] != '-')
            mem.print("`type NAME` is `which {s}`: where a command comes from; `type(x)` is the kind of a value", .{argv[1]})
        else
            "`which NAME` says where a command comes from; `type(x)` is the kind of a value";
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
    for (bash_commands) |c| {
        if (std.mem.eql(u8, name, c[0])) return .{ .code = .bash_builtin, .text = c[1] };
    }
    return null;
}

/// Bash builtins with nothing to read from their words: what to do instead.
const bash_commands = [_][2][]const u8{
    .{ ".", "write `source FILE` (the file must be dksh)" },
    .{ "[[", "write `if (a == b) { }` for values, or `if [ -f x ] { }` with single brackets" },
    .{ "((", "arithmetic needs no special form: `n++`, `n = n + 1`, `if (n > 3) { }`" },
    .{ ":", "to do nothing write `true`; an empty block `{ }` also does nothing" },
    .{ "eval", "dksh has no eval; keep a command in a list and run `@words`, or in a function" },
    .{ "shift", "a script's arguments are the list `args`: use `args[1..]`" },
    .{ "unalias", "dksh has no aliases; a shortcut is a function, and `command NAME` runs the program past it" },
    .{ "shopt", "dksh has no shell options of that kind: a pattern that matches nothing is an error (`glob(p)` gives an empty list)" },
    .{ "getopts", "write `var o = cli.parse(args, {...})`; see `help cli.parse`" },
    .{ "mapfile", "write `var lines = @(command)` or `var lines = file.lines()`" },
    .{ "readarray", "write `var lines = @(command)` or `var lines = file.lines()`" },
    .{ "pushd", "dksh has no directory stack: keep `var here = cwd()` and `cd $here`, or run in `subshell { cd dir; ... }`" },
    .{ "popd", "dksh has no directory stack: keep `var here = cwd()` and `cd $here`, or run in `subshell { cd dir; ... }`" },
    .{ "dirs", "dksh has no directory stack; `pwd` shows where you are" },
    .{ "logout", "write `exit`" },
    .{ "select", "write `var pick = ui.menu([...])`; see `help ui.menu`" },
    .{ "until", "write `while ! command { }`, or `while (!done) { }`" },
    .{ "trap", "dksh's `trap` is a function that takes a signal name and a function: `trap(\"EXIT\", fn(s) { rm -f $tmp })`" },
    .{ "builtin", "write the command's name; `command NAME` runs the program past a function" },
    .{ "enable", "dksh cannot turn its builtins off; `command NAME` runs the program" },
    .{ "complete", "completion comes from the program or its description file; see `help completion`" },
    .{ "compgen", "dksh has no compgen; Tab completes at the prompt" },
    .{ "compopt", "dksh has no compopt; Tab completes at the prompt" },
    .{ "bind", "make a key do what another does with term.bind(\"ctrl-o\", \"ctrl-k\"), or a [keys] table in config.toml; the keys are under \"Editing keys\" in `man dksh`" },
    .{ "!!", "dksh has no history expansion: Up (or Ctrl-P) brings back the last command, Alt-. its last word, Ctrl-R searches" },
    .{ "!$", "dksh has no history expansion: Alt-. puts the last word of the previous command on the line" },
    .{ "time", "time a piece of work with `time.measure(fn)`: `var secs = time.measure(() => { sleep 1 })`" },
    .{ "caller", "run the script with `--debug` or `--trace=calls` to see who called" },
    .{ "fc", "the arrow keys and Ctrl-R bring back earlier commands" },
};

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
        mem.print("to go over every line of input write `for ({s} in file.lines()) {{ }}`", .{name})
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
    return mem.print("the items have no fields; write a function of the item: `x => {s}(x)`", .{builtins.renamed(name) orelse name});
}

/// `s.upper()`: functions take the value as their first argument.
pub fn method(object: []const u8, name: []const u8) []const u8 {
    // `regex.replace(...)`, as the help pages are titled: these are methods of the pattern that regex() makes.
    if (std.mem.eql(u8, object, "regex")) {
        for ([_][]const u8{ "test", "match", "matchAll", "replace", "split" }) |f| {
            if (std.mem.eql(u8, name, f)) return mem.print("`regex` makes a pattern; call `{s}` on that: `var pattern = regex('...')`, then `pattern.{s}(...)`", .{ f, f });
        }
    }
    if (std.mem.eql(u8, name, "length") or std.mem.eql(u8, name, "size")) return mem.print("write `len({s})`", .{object});
    if (std.mem.eql(u8, name, "contains")) return mem.print("write `x in {s}`: it asks whether text, a list or a map holds x", .{object});
    if (std.mem.eql(u8, name, "sort")) return mem.print("write `sortBy({s})`", .{object});
    if (std.mem.eql(u8, name, "filter")) return mem.print("write `where({s}, x => ...)`", .{object});
    if (std.mem.eql(u8, name, "substr")) return mem.print("cut text with a slice: `{s}[start..end]`", .{object});
    for ([_][]const u8{ "upper", "lower", "trim", "split", "join", "replace", "startsWith", "endsWith", "toAscii", "fromAscii", "isAscii", "isUtf8", "nonAscii", "len", "push", "pop", "map", "indexOf", "chars", "insert", "remove", "keys", "values" }) |f| {
        if (std.mem.eql(u8, name, f)) return mem.print("functions take the value first: `{s}({s}, ...)`", .{ builtins.renamed(f) orelse f, object });
    }
    return "";
}

// ----------------------------------------------------- statuses and files

/// What an exit status usually means, as ` (text)` for the "command failed"
/// line; empty for the ordinary ones. 128 + N is a program ended by signal N.
pub fn statusMeaning(status: i64) []const u8 {
    return switch (status) {
        126 => " (found, but it cannot run: not executable, or the wrong kind of file)",
        127 => " (command not found)",
        129 => " (hung up: SIGHUP)",
        130 => " (interrupted: Ctrl-C, SIGINT)",
        131 => " (quit: SIGQUIT)",
        132 => " (illegal instruction: SIGILL)",
        134 => " (aborted: SIGABRT, usually a failed internal check)",
        135 => " (bus error: SIGBUS)",
        136 => " (arithmetic error: SIGFPE)",
        137 => " (killed: SIGKILL; often the system ran out of memory)",
        139 => " (crashed: segmentation fault, SIGSEGV)",
        141 => " (wrote to a closed pipe: SIGPIPE)",
        143 => " (terminated: SIGTERM)",
        else => "",
    };
}

/// A `help:` line for a command that exited 1 where 1 is usually an answer, not
/// a failure: `grep` found nothing, `diff` found a difference, `test` was false.
/// Empty for every other command, and for `grep` with any other status (2 is a
/// real error).
pub fn noAnswerHint(argv: []const []const u8, status: i64) []const u8 {
    if (status != 1 or argv.len == 0) return "";
    const name = std.fs.path.basename(argv[0]);
    const answers = [_][]const u8{ "grep", "egrep", "fgrep", "rg", "diff", "cmp", "test", "[" };
    for (answers) |a| {
        if (std.mem.eql(u8, name, a)) return mem.print(
            "`{s}` exits 1 to say \"no match\", \"differs\" or \"false\", which is not a failure; if that is expected, use `capture(cmd)` (output and status, never raises), `status(cmd)`, `if cmd {{ }}` or `cmd || true`",
            .{name},
        );
    }
    return "";
}

/// A `help:` line for a file that could not be opened. `writing` is true for
/// a file the program tried to create or change.
pub fn fileHint(path: []const u8, e: @import("os.zig").linux.E, writing: bool) []const u8 {
    return switch (e) {
        .NOENT => noEntry(path, writing),
        .ACCES, .PERM => if (writing)
            "you may not write there; `ls -ld` on the file or its folder shows who owns it and who may write, and `chmod` or running as the owner changes that"
        else
            "you may not read it; `ls -l` shows who owns the file and who may read it, and `chmod` or running as the owner changes that",
        .ISDIR => mem.print("`{s}` is a folder; name a file inside it, such as `{s}/name`", .{ path, std.mem.trimEnd(u8, path, "/") }),
        .NOTDIR => "a part of the path is a file, not a folder",
        .ROFS => "the disk is mounted read-only",
        .NOSPC => "the disk is full; `df -h` shows how much room is left",
        .MFILE => "this shell has too many files open; `ulimit -n` shows the limit",
        .LOOP => "symbolic links lead back to themselves; `ls -l` shows where each one points",
        .NAMETOOLONG => "a name in the path is too long (most systems allow 255 bytes per name)",
        else => "",
    };
}

fn noEntry(path: []const u8, writing: bool) []const u8 {
    const dir = std.fs.path.dirname(path) orelse ".";
    const base = std.fs.path.basename(path);
    const names = sys.listDir(mem.gpa, dir) catch {
        if (writing) return mem.print("the folder `{s}` does not exist; make it first with `mkdir -p {s}`", .{ dir, dir });
        return mem.print("the folder `{s}` does not exist or cannot be listed", .{dir});
    };
    var near: Nearest = .{ .name = base };
    for (names) |n| near.add(n);
    if (near.get()) |n| return mem.print("there is no `{s}` in `{s}`; there is a similar name: `{s}`", .{ base, dir, n });
    if (writing) return mem.print("the folder `{s}` exists but is not writable here, or part of the path is missing", .{dir});
    return mem.print("there is no `{s}` in `{s}`; `ls {s}` shows what is there", .{ base, dir, dir });
}

/// The `help:` line for a name that is not declared and is like no name that is: a variable exists only after
/// `var` or `const`, and a typo of a name that is declared gets the similar name instead.
pub fn undeclared(name: []const u8) []const u8 {
    return mem.print("a variable must be declared before it is used: `var {s} = ...`", .{name});
}

/// A `help:` line for a name another language or shell would use.
pub fn foreignName(name: []const u8) ?[]const u8 {
    // HOME, PATH, USER: the name of an environment variable, written as in a shell.
    if (name.len >= 2 and std.ascii.isUpper(name[0])) {
        var caps = true;
        for (name) |c| caps = caps and (std.ascii.isUpper(c) or std.ascii.isDigit(c) or c == '_');
        if (caps) return mem.print("an environment variable is read as `env.{s}`, or as `${{env.{s}}}` in text", .{ name, name });
    }
    const table = [_][2][]const u8{
        .{ "toInt", "`int(x)` turns text into a whole number" },
        .{ "parseInt", "`int(x)` turns text into a whole number" },
        .{ "atoi", "`int(x)` turns text into a whole number" },
        .{ "Integer", "`int(x)` turns text into a whole number" },
        .{ "toFloat", "`float(x)` turns text into a number with a fraction" },
        .{ "parseFloat", "`float(x)` turns text into a number with a fraction" },
        .{ "atof", "`float(x)` turns text into a number with a fraction" },
        .{ "length", "`len(x)` is the length of text, a list or a map" },
        .{ "size", "`len(x)` is the length of text, a list or a map" },
        .{ "count", "`len(x)` is the length of text, a list or a map" },
        .{ "strlen", "`len(x)` is the length of text, a list or a map" },
        .{ "toString", "`str(x)` is the text form of a value; inside text write `\"${x}\"`" },
        .{ "tostring", "`str(x)` is the text form of a value; inside text write `\"${x}\"`" },
        .{ "String", "`str(x)` is the text form of a value; inside text write `\"${x}\"`" },
        .{ "puts", "`print(\"${x}\\n\")` shows a value and ends the line; `print` adds no newline" },
        .{ "println", "`print(\"${x}\\n\")` shows a value and ends the line; `print` adds no newline" },
        .{ "console", "`print(\"${x}\\n\")` shows a value and ends the line; `print` adds no newline" },
        .{ "True", "write `true`" },
        .{ "False", "write `false`" },
        .{ "None", "write `null`" },
        .{ "nil", "write `null`" },
        .{ "NULL", "write `null`" },
        .{ "Null", "write `null`" },
        .{ "undefined", "write `null`" },
        .{ "append", "`list.push(list, x)` adds an item at the end" },
        .{ "strip", "`text.trim(s)` removes whitespace at both ends" },
        .{ "substring", "cut text with a slice: `s[start..end]`" },
        .{ "write", "`write` is gone: `print(...)` writes its arguments separated by spaces and does not add a newline, so write `print(\"text\\n\")` for a line; `term.write(...)` writes to the terminal" },
        .{ "substr", "cut text with a slice: `s[start..end]`; `substr(s, 2, 3)` was `s[2..5]`" },
        .{ "contains", "`x in s` asks whether text, a list or a map holds x" },
        .{ "filter", "`where(items, x => ...)` or `items |> where(.age > 30)` keeps the items that match" },
        .{ "sort", "`sortBy(items)` sorts the items themselves, `sortBy(items, .name)` by a field, `sortBy(items, (a, b) => a - b)` with a comparator" },
        .{ "range", "a range is written `0..n`, as in `for (i in 0..5) { }`" },
        .{ "sorted", "`sortBy(list)` gives a new sorted list" },
        .{ "toUpperCase", "`text.upper(s)` makes ASCII capitals" },
        .{ "toLowerCase", "`text.lower(s)` makes ASCII lower case" },
        .{ "isdir", "`isDir(path)` asks whether a path is a folder" },
        .{ "is_dir", "`isDir(path)` asks whether a path is a folder" },
        .{ "isfile", "`isFile(path)` asks whether a path is a file" },
        .{ "is_file", "`isFile(path)` asks whether a path is a file" },
        .{ "getenv", "environment variables are read as `env.NAME`" },
        .{ "raw_input", "`input()` reads a line from standard input" },
        .{ "open", "`file.read(path)` reads a file, `file.write(path, text)` writes one" },
    };
    for (table) |t| if (std.mem.eql(u8, t[0], name)) return t[1];
    return null;
}

// --------------------------------------------------- wrong types, bad data

fn firstWord(s: []const u8) []const u8 {
    var end: usize = 0;
    while (end < s.len and (std.ascii.isAlphanumeric(s[end]) or s[end] == '_')) end += 1;
    return s[0..end];
}

/// A hint for the many "X needs Y, got Z" messages, found from the message
/// itself. Null when it is not that kind of message.
pub fn typeMismatch(message: []const u8) ?Hint {
    const at = std.mem.lastIndexOf(u8, message, " got ") orelse return null;
    const head = message[0..at];
    const got = firstWord(message[at + 5 ..]);
    const wanted = struct {
        fn has(h: []const u8, w: []const u8) bool {
            return std.mem.indexOf(u8, h, w) != null;
        }
    };
    const orelse_hint = "it is null: a name that was never set or a key that is missing; check it, or give a fallback such as `x orelse \"default\"`";
    if (std.mem.eql(u8, got, "null")) return .{ .code = .argument_type, .text = orelse_hint };
    const scalar = std.mem.eql(u8, got, "int") or std.mem.eql(u8, got, "float") or std.mem.eql(u8, got, "bool");
    const text_got = std.mem.eql(u8, got, "string");
    if (wanted.has(head, "map keys must be strings")) {
        if (scalar) return .{ .code = .argument_type, .text = "turn the key into text with `str(x)`" };
    }
    if (wanted.has(head, "must be a string") or wanted.has(head, "needs text") or wanted.has(head, "needs lines of text")) {
        if (scalar) return .{ .code = .argument_type, .text = "turn it into text with `str(x)`, or write `\"${x}\"`" };
    }
    if (wanted.has(head, "must be an int") or wanted.has(head, "needs a number") or wanted.has(head, "needs numbers") or wanted.has(head, "must be an number")) {
        if (text_got) return .{ .code = .argument_type, .text = "turn text into a number with `int(x)` or `float(x)`" };
    }
    if (wanted.has(head, "list or a sequence") or wanted.has(head, "must be an array") or wanted.has(head, "needs a sequence")) {
        if (text_got) return .{ .code = .argument_type, .text = "cut the text into a list first, such as `text.split(s, \",\")`" };
        if (scalar) return .{ .code = .argument_type, .text = "put it in a list: `[x]`" };
        if (std.mem.eql(u8, got, "map")) return .{ .code = .argument_type, .text = "a map is not a list; `list.values(m)` or `list.keys(m)` are lists" };
    }
    if (wanted.has(head, "needs records") or wanted.has(head, "needs a record")) {
        if (text_got) return .{ .code = .argument_type, .text = "text becomes records with `from(\"json\")`, `from(\"csv\")` and the other formats" };
        return .{ .code = .argument_type, .text = "records are maps such as `{name: \"a\", size: 1}`" };
    }
    if (wanted.has(head, "true or false") or wanted.has(head, "must be a bool") or wanted.has(head, "needs a bool")) {
        return .{ .code = .argument_type, .text = "compare it, such as `x != 0` or `x != \"\"`" };
    }
    if (wanted.has(head, "map keys must be strings") or wanted.has(head, "must be a map") or wanted.has(head, "needs a map") or wanted.has(head, "options must be a map")) {
        return .{ .code = .argument_type, .text = "a map is written `{key: value}`" };
    }
    return .{ .code = .argument_type };
}

/// 1-based line and column (counted in characters) of `offset` in `text`.
pub fn lineColumn(text: []const u8, offset: usize) struct { line: usize, col: usize } {
    var line: usize = 1;
    var start: usize = 0;
    const end = @min(offset, text.len);
    for (text[0..end], 0..) |c, i| if (c == '\n') {
        line += 1;
        start = i + 1;
    };
    return .{ .line = line, .col = chars.scan(text[start..end]) + 1 };
}

/// What the line `line` of `text` says, cut to fit and shown in backticks.
fn excerpt(text: []const u8, line: usize, col: usize) []const u8 {
    var it = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 1;
    var row: []const u8 = "";
    while (it.next()) |l| : (n += 1) if (n == line) {
        row = std.mem.trimEnd(u8, l, "\r");
        break;
    };
    if (row.len == 0) return "";
    const from = if (col > 30) col - 30 else 0;
    const to = @min(row.len, col + 30);
    if (from >= to) return "";
    return mem.print("{s}{s}{s}", .{ if (from > 0) "..." else "", row[from..to], if (to < row.len) "..." else "" });
}

/// A `help:` line for text that is not valid in `format`: the line of the
/// input and what that format wants.
pub fn dataHint(format: []const u8, text: []const u8, line: usize, col: usize, why: []const u8) []const u8 {
    const shown = excerpt(text, line, col);
    const has = struct {
        fn in(h: []const u8, w: []const u8) bool {
            return std.mem.indexOf(u8, h, w) != null;
        }
    }.in;
    var tip: []const u8 = "";
    const end = lineColumn(text, text.len);
    if (std.mem.eql(u8, format, "JSON") and text.len > 0 and end.line == line and end.col == col) {
        tip = "the text stops early: a closing `}`, `]` or `\"` is missing";
    } else if (std.mem.eql(u8, format, "JSON")) {
        const at = if (line == 1) @min(col - 1, text.len -| 1) else 0;
        if (has(why, "string key")) tip = "JSON keys are in double quotes: `{\"name\": 1}`";
        if (has(why, "unexpected character") and line == 1 and text.len > at and text[at] == '\'') tip = "JSON text uses double quotes, never single quotes";
        if (tip.len == 0 and has(why, "unexpected character")) tip = "this is not JSON here; if the text is another format, name it in `from(\"yaml\")`, `from(\"toml\")` and so on";
        if (has(why, "expected ','")) tip = "a comma separates items and the last one has none; a missing comma gives this too";
        if (has(why, "expected ':'")) tip = "a key is followed by a colon: `\"name\": value`";
        if (has(why, "end of input")) tip = "the text stops early: a closing `}`, `]` or `\"` is missing";
        if (has(why, "after the value")) tip = "one value per text; for one value per line use `from(\"jsonl\")`";
    } else if (std.mem.eql(u8, format, "YAML")) {
        tip = if (has(why, "flow")) "a `[` or `{` is not closed" else "indent with spaces, not tabs, and put a space after the `:` in `key: value`";
    } else if (std.mem.eql(u8, format, "TOML")) {
        tip = if (has(why, "expected value")) "a value follows `=`: text in quotes, a number, true or false, a `[list]` or `{table}`" else "a TOML line is `key = value`; tables are `[name]`; text is in quotes";
    } else if (std.mem.eql(u8, format, "Ziggy")) {
        tip = if (has(why, "bare word")) "text is in double quotes, `\"x\"`; `.x` is an enum, and `true`, `false` and `null` are the only plain words"
        else if (has(why, "is missing")) "the text stops early: a closing `}`, `]`, `)` or `\"` is missing"
        else if (has(why, "dictionary key") or has(why, "struct field")) "a struct is `.{ .name = value }`; a dictionary is `{ \"name\": value }`"
        else if (has(why, "expected `,`")) "a comma separates values, and a missing one gives this; the last may have a trailing comma"
        else "Ziggy is `.name = value,` fields, or one value: \"text\", numbers, true, false, null, [lists], { \"k\": v } and .{ .k = v }";
    } else if (std.mem.eql(u8, format, "XML")) {
        tip = if (has(why, "end tag")) "close tags in the opposite order they were opened" else "every `<tag>` needs a `</tag>` (or ends with `/>`), and a `&` in text is written `&amp;`";
    } else if (std.mem.eql(u8, format, "CSV")) {
        tip = "a field that holds a comma, a quote or a line end is in double quotes, and every line needs the same number of fields";
    }
    if (shown.len == 0) return tip;
    if (tip.len == 0) return mem.print("line {d} of the text reads `{s}`", .{ line, shown });
    return mem.print("line {d} of the text reads `{s}`; {s}", .{ line, shown, tip });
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
        .{ "E0016", "division_by_zero" },     .{ "E0017", "not_callable" },
        .{ "E0018", "argument_type" },        .{ "E0019", "not_iterable" },
        .{ "E0020", "file_access" },          .{ "E0021", "module_not_found" },
        .{ "E0022", "bad_data" },             .{ "E0023", "bad_number" },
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
        .{ "E0126", "not_executable" },
        .{ "E0127", "bad_escape" },
        .{ "E0128", "bash_syntax" },
        .{ "E0129", "env_in_string" },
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
