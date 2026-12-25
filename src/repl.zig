// SPDX-License-Identifier: GPL-2.0-or-later
//! The interactive loop: prompt, read, run (SPEC 6).

const std = @import("std");
const os_shim = @import("os.zig").linux; // not std.os.linux: that is the Linux system call numbers, wrong on the BSDs and macOS
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const cdpath = @import("cdpath.zig");
const parser = @import("parser.zig");
const structured = @import("structured.zig");
const editor = @import("editor.zig");
const historypick = @import("historypick.zig");
const config = @import("config.zig");
const complete = @import("complete.zig");
const jobs = @import("jobs.zig");
const signals = @import("signals.zig");
const prompts = @import("prompt.zig");
const interp_mod = @import("interp.zig");
const Interp = interp_mod.Interp;
const value_mod = @import("value.zig");
const Value = value_mod.Value;

fn envStr(ip: *Interp, name: []const u8) ?[]const u8 {
    const v = ip.env_map.get(name) orelse return null;
    return if (v == .str and v.str.len > 0) v.str else null;
}

fn configDir(ip: *Interp) []const u8 {
    if (envStr(ip, "XDG_CONFIG_HOME")) |d| return mem.print("{s}/dksh", .{d});
    return mem.print("{s}/.config/dksh", .{envStr(ip, "HOME") orelse ""});
}

/// Run the hook `name` and then every function called `name_...`, in name order,
/// so that a system file and the user's own file can each have one: the system's
/// `precmd_10_title`, the user's `precmd_50_timer`, or just `precmd`. Errors
/// are reported and never stop the rest.
fn runHooks(ip: *Interp, name: []const u8, args: []const Value) void {
    var chained: std.ArrayList([]const u8) = .empty;
    for (ip.globals.entries()) |e| {
        if (e.slot.value != .func) continue;
        if (e.name.len > name.len + 1 and std.mem.startsWith(u8, e.name, name) and e.name[name.len] == '_') chained.append(mem.gpa, e.name) catch return;
    }
    std.mem.sort([]const u8, chained.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    if (ip.globals.lookup(name)) |slot| if (slot.value == .func) callHook(ip, slot.value.func, args);
    for (chained.items) |n| {
        if (ip.globals.lookup(n)) |slot| if (slot.value == .func) callHook(ip, slot.value.func, args);
    }
}

fn callHook(ip: *Interp, f: *value_mod.Func, args: []const Value) void {
    _ = ip.callFunc(f, null, args, .{}) catch |e| {
        if (e == error.Raise) ip.report();
    };
}

/// Where the system's files are: the directory built in (`-Dsysconfdir`, `/etc/dksh` unless a packager chose
/// another), or `DKSH_SYSCONFDIR` (for tests, and for a system that keeps them elsewhere).
fn systemDir(ip: *Interp) []const u8 {
    return envStr(ip, "DKSH_SYSCONFDIR") orelse @import("build_options").sysconfdir;
}

fn stateDir(ip: *Interp) []const u8 {
    if (envStr(ip, "XDG_STATE_HOME")) |d| return mem.print("{s}/dksh", .{d});
    return mem.print("{s}/.local/state/dksh", .{envStr(ip, "HOME") orelse ""});
}

fn sourceIfExists(ip: *Interp, path: []const u8) void {
    const text = sys.readFile(mem.gpa, path) catch return;
    _ = ip.runSource(path, text, ip.globals);
}

fn defaultPrompt(ip: *Interp) []const u8 {
    const uid = sys.getuid();
    const user = envStr(ip, "USER") orelse sys.userNameOf(uid) orelse "user";
    const host = sys.hostName(mem.gpa) catch "host";
    const cwd = sys.getcwd(mem.gpa) catch "?";
    var shown = cwd;
    if (envStr(ip, "HOME")) |h| {
        if (h.len > 1 and std.mem.startsWith(u8, cwd, h) and (cwd.len == h.len or cwd[h.len] == '/')) shown = mem.print("~{s}", .{cwd[h.len..]});
    }
    return mem.print("{s}@{s} {s} {c} ", .{ user, host, shown, @as(u8, if (uid == 0) '#' else '>') });
}

/// The prompt: the `prompt` function, `PS1` or the default, whichever was set last.
fn promptText(ip: *Interp) []const u8 {
    switch (prompts.choice(ip)) {
        .function => |f| {
            const r = ip.callFunc(f, null, &.{}, .{}) catch |e| {
                if (e == error.Raise) ip.report();
                return defaultPrompt(ip);
            };
            if (r == .str) return r.str;
        },
        .template => |t| return prompts.render(ip, t),
        .none => {},
    }
    return defaultPrompt(ip);
}

const Ctx = struct {
    ip: *Interp,
    /// Whether a command word resolves, cached until the next prompt.
    known: std.StringHashMapUnmanaged(bool) = .empty,
};

const keyword_list = [_][]const u8{ "var", "const", "if", "else", "while", "for", "fn", "class", "struct", "return", "break", "continue", "try", "catch", "finally", "import", "subshell", "extends", "in", "yield", "enum", "switch", "defer" };

/// A call such as `json.load` in command position.
fn groupMember(word: []const u8) bool {
    const dot = std.mem.indexOfScalar(u8, word, '.') orelse return false;
    const group = @import("builtins.zig").findGroup(word[0..dot]) orelse return false;
    return group.members.contains(word[dot + 1 ..]);
}

fn commandExists(ctx: *Ctx, word: []const u8) bool {
    if (ctx.known.get(word)) |v| return v;
    const ip = ctx.ip;
    var ok = false;
    if (ip.globals.lookup(word) != null) {
        ok = true;
    } else if (@import("builtins.zig").findCommand(word) != null or @import("builtins.zig").find(word) != null or groupMember(word)) {
        ok = true;
    } else if (std.mem.indexOfScalar(u8, word, '/') != null) {
        ok = sys.kindOf(mem.gpa, word) != .none;
    } else if (std.mem.startsWith(u8, word, "~") or std.mem.startsWith(u8, word, "$")) {
        ok = true;
    } else ok = @import("builtins.zig").findExecutable(ip, word) != null;
    ctx.known.put(mem.gpa, mem.dupe(word), ok) catch {};
    return ok;
}

/// Syntax colors: command words (green when they resolve, red when not),
/// stages after `|>`, keywords, quoted text, `$variables` and comments.
fn highlightHook(ctx_ptr: *anyopaque, text: []const u8, classes: []u8) void {
    const ctx: *Ctx = @ptrCast(@alignCast(ctx_ptr));
    const C = editor.Class;
    var i: usize = 0;
    var cmd_pos = true;
    // Past a `|>` the line holds stages and expressions, not commands.
    var in_chain = false;
    // For each open `(`, whether it holds an expression: no commands there.
    var parens: [64]bool = undefined;
    var depth: usize = 0;
    while (i < text.len) {
        const ch = text[i];
        if (ch == '#' and (i == 0 or std.mem.indexOfScalar(u8, " \t\n;|&(", text[i - 1]) != null)) {
            while (i < text.len and text[i] != '\n') : (i += 1) classes[i] = C.comment;
            continue;
        }
        if (ch == '|' and i + 1 < text.len and text[i + 1] == '>') {
            in_chain = true;
            cmd_pos = true;
            i += 2;
            continue;
        }
        if (in_chain and (ch == '(' or ch == '|' or ch == '&' or ch == '{')) {
            cmd_pos = false;
            i += 1;
            continue;
        }
        if (ch == '(') {
            // `$(`, `status(` and `capture(` hold a command.
            const before = text[0..i];
            const command = std.mem.endsWith(u8, before, "$") or std.mem.endsWith(u8, before, "status") or std.mem.endsWith(u8, before, "capture");
            if (depth < parens.len) parens[depth] = !command;
            depth += 1;
            in_chain = false;
            cmd_pos = command;
            i += 1;
            continue;
        }
        if (ch == ')' and depth > 0) {
            depth -= 1;
            cmd_pos = false;
            i += 1;
            continue;
        }
        const in_expression = depth > 0 and depth <= parens.len and parens[depth - 1];
        if (ch == '\n' or ch == ';' or ch == '|' or ch == '&' or ch == '{') {
            in_chain = false;
            // `{name: 1}` is a map; a block's brace stands alone.
            const map = ch == '{' and i + 1 < text.len and text[i + 1] != ' ' and text[i + 1] != '\n';
            cmd_pos = !map and (ch == '{' or !in_expression);
            i += 1;
            continue;
        }
        if (ch == ' ' or ch == '\t' or ch == ')' or ch == '<' or ch == '>' or ch == '}') {
            i += 1;
            continue;
        }
        // One word.
        const start = i;
        var quote: u8 = 0;
        while (i < text.len) : (i += 1) {
            const c = text[i];
            if (quote != 0) {
                classes[i] = C.string;
                if (c == '\\' and quote == '"' and i + 1 < text.len) {
                    i += 1;
                    classes[i] = C.string;
                } else if (c == '$' and quote == '"' and i + 1 < text.len and (std.ascii.isAlphabetic(text[i + 1]) or text[i + 1] == '_' or text[i + 1] == '{')) {
                    classes[i] = C.variable;
                } else if (c == quote) quote = 0;
                continue;
            }
            if (c == '"' or c == '\'') {
                quote = c;
                classes[i] = C.string;
                continue;
            }
            if (c == '\\' and i + 1 < text.len) {
                i += 1;
                continue;
            }
            if (c == ' ' or c == '\t' or c == '\n' or c == ';' or c == '|' or c == '&' or c == '(' or c == ')' or c == '<' or c == '>') break;
            if (c == '$' and i + 1 < text.len and (std.ascii.isAlphabetic(text[i + 1]) or text[i + 1] == '_' or text[i + 1] == '{' or text[i + 1] == '(')) classes[i] = C.variable;
        }
        // After `NAME=value` the command is still to come.
        // A key or an argument of a call is not a command.
        const listed = i > start and (text[i - 1] == ',' or text[i - 1] == ':');
        if (cmd_pos and !listed and !complete.isAssignment(text[start..i])) {
            const word = text[start..i];
            var cls: u8 = undefined;
            var is_kw = false;
            for (keyword_list) |k| {
                if (std.mem.eql(u8, k, word)) is_kw = true;
            }
            const runs_program = in_chain and std.mem.eql(u8, word, "command");
            if (is_kw) {
                cls = C.keyword;
            } else if (in_chain and (structured.isStage(word) or runs_program)) {
                cls = C.stage;
            } else cls = if (commandExists(ctx, word)) C.command_ok else C.command_bad;
            for (start..i) |k| {
                if (classes[k] == C.plain) classes[k] = cls;
            }
            // After these the next word is still a command position (`if grep ...`, `else if`).
            if (runs_program) in_chain = false;
            cmd_pos = runs_program or is_kw and !std.mem.eql(u8, word, "var") and !std.mem.eql(u8, word, "const") and !std.mem.eql(u8, word, "fn") and !std.mem.eql(u8, word, "class") and !std.mem.eql(u8, word, "import") and !std.mem.eql(u8, word, "for") and !std.mem.eql(u8, word, "catch") and !std.mem.eql(u8, word, "extends") and !std.mem.eql(u8, word, "enum");
        } else if (!cmd_pos) cmd_pos = false;
    }
}

/// The classes the prompt would give `text`, for callers that show code (the
/// help). A word that names nothing counts as a command: documentation shows
/// programs that may not be installed. `classes` starts as zeros.
var history_warned = false;

/// Say once that the history file cannot be written (a read-only or full disk,
/// a security policy): this session's commands then live in memory only.
fn warnHistory(ip: *Interp) void {
    const why = editor.takeHistoryFailure() orelse return;
    if (history_warned) return;
    history_warned = true;
    if (envStr(ip, "DKSH_HISTORY_WARNING")) |v| {
        if (std.mem.eql(u8, v, "off") or std.mem.eql(u8, v, "0") or std.mem.eql(u8, v, "no")) return;
    }
    sys.write(2, mem.print("dksh: warning: cannot write the history file {s}: {s}.\n" ++
        "      Commands you type are kept for this session only.\n" ++
        "      Set DKSH_HISTORY_WARNING=off to stop this message.\n", .{ editor.historyFile(), why }));
}

pub fn classify(ip: *Interp, text: []const u8, classes: []u8) void {
    var ctx: Ctx = .{ .ip = ip };
    highlightHook(&ctx, text, classes);
    for (classes) |*c| {
        if (c.* == editor.Class.command_bad) c.* = editor.Class.command_ok;
    }
}

fn isComplete(ctx: *anyopaque, text: []const u8) bool {
    _ = ctx;
    // A trailing backslash continues the line.
    var bs: usize = 0;
    var i = text.len;
    while (i > 0 and text[i - 1] == '\\') : (i -= 1) bs += 1;
    if (bs % 2 == 1) return false;
    const file = @import("source.zig").add("<prompt>", text);
    var p = parser.Parser.init(file);
    _ = p.parseProgram() catch |e| return e != error.Incomplete;
    return true;
}

fn completeHook(ctx: *anyopaque, text: []const u8, cursor: usize) ?editor.Completion {
    const c: *Ctx = @ptrCast(@alignCast(ctx));
    return complete.complete(c.ip, text, cursor);
}

/// Login shells read the profile files first, whether they then run a
/// command, a script or the prompt (`su - user -c cmd`, `sudo -i cmd`).
pub fn sourceProfiles(ip: *Interp) void {
    sourceIfExists(ip, mem.print("{s}/profile.dksh", .{systemDir(ip)}));
    sourceIfExists(ip, mem.print("{s}/profile.dksh", .{configDir(ip)}));
}

pub fn run(ip: *Interp, login: bool, force: bool) u8 {
    if (!force and !sys.isatty(0)) {
        // Input redirected: behave like a script read from standard input.
        const text = sys.readAll(mem.gpa, 0) catch return 1;
        return ip.runSource("<stdin>", text, ip.globals);
    }
    sys.term_with_parent = false; // the interactive shell leaves its children to the terminal and to `hup`
    ip.interactive = true;
    ip.errexit = false;
    jobs.initInteractive();
    // Inherit PWD while it names this directory (so a shell started inside a link
    // keeps the link's name), else the real path.
    {
        const inherited: ?[]const u8 = if (ip.env_map.get("PWD")) |v| (if (v == .str) v.str else null) else null;
        if (cdpath.logical(mem.gpa, inherited)) |cwd| ip.env_map.put("PWD", .{ .str = cwd }) else |_| {}
    }

    // Login profiles were already read by main (for every mode).
    _ = login;
    // `dksh config`'s settings: the variables first, so that the system's file
    // follows them; its prompt choice after that file; the user's file last.
    const dir_prompt = config.apply(ip, configDir(ip));
    sourceIfExists(ip, mem.print("{s}/dkshrc.dksh", .{systemDir(ip)}));
    if (dir_prompt) _ = ip.runSource("<config>", "fn prompt() { return \"${path.short(cwd())} > \" }\n", ip.globals);
    sourceIfExists(ip, mem.print("{s}/dkshrc.dksh", .{configDir(ip)}));

    editor.loadHistory(mem.print("{s}/history", .{stateDir(ip)}));

    var ctx: Ctx = .{ .ip = ip };
    const no_color = envStr(ip, "NO_COLOR") != null;
    const dumb = if (envStr(ip, "TERM")) |t| std.mem.eql(u8, t, "dumb") else true;
    const hooks: editor.Hooks = .{
        .ctx = &ctx,
        .isComplete = isComplete,
        .complete = completeHook,
        .highlight = highlightHook,
        .colors = !no_color and !dumb,
    };

    while (true) {
        jobs.reapAndReport();
        ctx.known = .empty; // PATH may have changed since the last command
        // `precmd()` runs before every prompt, like bash's PROMPT_COMMAND.
        runHooks(ip, "precmd", &.{});
        // `print` does not end its line; the prompt starts on a line of its own.
        if (sys.partial_line) {
            sys.write(1, "\n");
            sys.partial_line = false;
        }
        const prompt = promptText(ip);
        // A Ctrl-C from before this line is not about it.
        signals.clearInterrupt();
        ip.interrupting = false;
        const cont: []const u8 = if (prompts.template(ip, "PS2")) |t| prompts.render(ip, t) else "... ";
        const line = editor.readLine(prompt, cont, hooks) orelse {
            sys.write(1, "exit\n");
            if (jobs.exitWarning(@intCast(ip.cmd_number), false)) continue;
            return ip.last_status;
        };
        if (editor.takeEdit()) |text| {
            editInEditor(ip, text);
            continue;
        }
        if (editor.takePick()) |typed| {
            const query = std.mem.trim(u8, typed, " \t\n");
            _ = historypick.run(ip, editor.parseRequest(if (query.len > 0) &.{query} else &.{}), .{}) catch {};
            continue;
        }
        if (std.mem.trim(u8, line, " \t\n").len == 0) continue;
        editor.addHistory(line);
        warnHistory(ip);
        ip.cmd_number += 1;
        // `preexec(cmd)` sees the line just before it runs. Its errors are
        // reported but never stop the command.
        runHooks(ip, "preexec", &.{.{ .str = mem.dupe(line) }});
        signals.clearInterrupt();
        ip.interrupting = false;
        const st = jobs.runLine(ip, "<stdin>", mem.dupe(line));
        // A program that ended the line was killed by Ctrl-C: a `trap("INT", ...)` is to take it, though no statement
        // is left to run it between.
        if (signals.interruptPending() and ip.traps.contains(@backingInt(@import("os.zig").linux.SIG.INT))) ip.runTraps() catch {};
        if (ip.interrupting) {
            // After the `^C` the terminal echoed.
            sys.write(2, "\n");
            ip.interrupting = false;
            ip.exit_code = 0;
        }
        ip.last_status = st;
        editor.finishHistory(st);
        warnHistory(ip);
        if (ip.exit_code != 0 or ip.exit_requested) return ip.exit_code;
    }
}

/// Ctrl-X Ctrl-E: the line goes to a file, $VISUAL or $EDITOR edits it, and the next prompt holds what comes
/// back (it does not run: press Enter once it reads right). With no editor named, or a failed one, the line
/// comes back as it was.
fn editInEditor(ip: *Interp, text: []const u8) void {
    editor.setPending(text);
    const named = for ([_][]const u8{ "VISUAL", "EDITOR" }) |name| {
        const v = ip.env_map.get(name) orelse continue;
        if (v == .str and std.mem.trim(u8, v.str, " \t").len > 0) break v.str;
    } else {
        sys.write(2, "dksh: Ctrl-X Ctrl-E: set VISUAL or EDITOR to the editor to use\n");
        return;
    };
    // A directory of its own, made here with a name nobody can guess and mode 0700: a file with a name known
    // in advance in a shared /tmp could be a link planted to have this line written over another file.
    var dir: []const u8 = "";
    var tries: usize = 0;
    while (tries < 20) : (tries += 1) {
        var random: [6]u8 = undefined;
        if (os_shim.errno(os_shim.getrandom(&random, random.len, 0)) != .SUCCESS) break;
        const hex = std.fmt.bytesToHex(random, .lower);
        const cand = mem.print("{s}/dksh-edit-{s}", .{ std.mem.trimEnd(u8, tempDir(ip), "/"), &hex });
        sys.mkdir(mem.gpa, cand, 0o700) catch {
            if (sys.last_errno == .EXIST) continue;
            break;
        };
        dir = cand;
        break;
    }
    if (dir.len == 0) {
        sys.write(2, "dksh: Ctrl-X Ctrl-E: cannot make a private directory in the temporary directory\n");
        return;
    }
    const path = mem.print("{s}/line.dksh", .{dir});
    defer sys.removeDir(mem.gpa, dir);
    sys.writeFile(mem.gpa, path, text, false) catch {
        sys.write(2, mem.print("dksh: Ctrl-X Ctrl-E: cannot write {s}\n", .{path}));
        return;
    };
    defer sys.unlinkFile(mem.gpa, path);
    // Each word of the editor's name, and the path, single-quoted: a space or a `$` in either stays as it is.
    var cmd: std.ArrayList(u8) = .empty;
    var words = std.mem.tokenizeAny(u8, named, " \t");
    while (words.next()) |w| {
        if (std.mem.indexOfScalar(u8, w, '\'') != null) {
            sys.write(2, "dksh: Ctrl-X Ctrl-E: a quote in the editor's name is not supported\n");
            return;
        }
        cmd.print(mem.gpa, "'{s}' ", .{w}) catch return;
    }
    cmd.print(mem.gpa, "'{s}'", .{path}) catch return;
    const st = jobs.runLine(ip, "<edit>", cmd.items);
    if (st != 0) sys.write(2, mem.print("dksh: Ctrl-X Ctrl-E: the editor ended with status {d}; the line is as it was in the file\n", .{st}));
    const back = sys.readFile(mem.gpa, path) catch {
        sys.write(2, mem.print("dksh: Ctrl-X Ctrl-E: cannot read {s} back: {s}\n", .{ path, sys.errnoText() }));
        return;
    };
    editor.setPending(std.mem.trimEnd(u8, back, "\n"));
}

fn tempDir(ip: *Interp) []const u8 {
    if (ip.env_map.get("TMPDIR")) |v| if (v == .str and v.str.len > 0) return v.str;
    return "/tmp";
}
