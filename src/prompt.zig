// SPDX-License-Identifier: GPL-2.0-or-later
//! Prompt strings: bash-style `PS1`/`PS2` escapes plus dksh interpolation.
//!
//! A template goes through two steps:
//!   1. backslash escapes (`\u`, `\w`, `\$`, `\[`...`\]`, ...), as in bash;
//!   2. dksh string interpolation: `${expr}`, `$name` and `$(command)`.
//! If step 2 fails (an undefined name, say), the error is shown once and the
//! text after step 1 is used as it is, so a typo never leaves you without a prompt.

const std = @import("std");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const time = @import("time.zig");
const parser = @import("parser.zig");
const editor = @import("editor.zig");
const jobs = @import("jobs.zig");
const ast = @import("ast.zig");
const Interp = @import("interp.zig").Interp;
const value_mod = @import("value.zig");

pub const version = @import("build_options").version;

// Markers that survive interpolation. 1 and 2 are the editor's "zero width"
// brackets; 3 stands for `\$` until the very end so it is not interpolated.
const non_printing_start: u8 = 1;
const non_printing_end: u8 = 2;
const dollar_marker: u8 = 3;

fn envStr(ip: *Interp, name: []const u8) ?[]const u8 {
    const v = ip.env_map.get(name) orelse return null;
    return if (v == .str and v.str.len > 0) v.str else null;
}

fn timeText(ip: *Interp, fmt: []const u8) []const u8 {
    const ts = sys.unixTime();
    return time.strftime(fmt, time.localCivil(ts, envStr(ip, "TZ")), ts);
}

/// `\w` with the home directory shown as `~`, trimmed by `PROMPT_DIRTRIM`.
fn workingDir(ip: *Interp) []const u8 {
    const cwd = sys.getcwd(mem.gpa) catch return "?";
    var shown: []const u8 = cwd;
    var tilde = false;
    if (envStr(ip, "HOME")) |h| {
        if (h.len > 1 and std.mem.startsWith(u8, cwd, h) and (cwd.len == h.len or cwd[h.len] == '/')) {
            shown = cwd[h.len..];
            tilde = true;
        }
    }
    const keep: usize = blk: {
        const s = envStr(ip, "PROMPT_DIRTRIM") orelse break :blk 0;
        break :blk std.fmt.parseInt(usize, s, 10) catch 0;
    };
    if (keep > 0) {
        var parts: std.ArrayList([]const u8) = .empty;
        var it = std.mem.tokenizeScalar(u8, shown, '/');
        while (it.next()) |p| parts.append(mem.gpa, p) catch {};
        if (parts.items.len > keep) {
            const tail = parts.items[parts.items.len - keep ..];
            const joined = std.mem.join(mem.gpa, "/", tail) catch return shown;
            return mem.print("{s}.../{s}", .{ if (tilde) "~/" else "", joined });
        }
    }
    if (tilde) return mem.print("~{s}", .{shown});
    return shown;
}

fn ttyName() []const u8 {
    var buf: [128]u8 = undefined;
    const n = @import("os.zig").linux.readlink("/proc/self/fd/0", &buf, buf.len);
    if (@import("os.zig").linux.errno(n) != .SUCCESS) return "tty";
    return mem.dupe(std.fs.path.basename(buf[0..n]));
}

fn hostShort(full: []const u8) []const u8 {
    return if (std.mem.indexOfScalar(u8, full, '.')) |i| full[0..i] else full;
}

/// Step 1: bash backslash escapes.
fn expandEscapes(ip: *Interp, t: []const u8) []const u8 {
    var o: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < t.len) : (i += 1) {
        if (t[i] != '\\' or i + 1 >= t.len) {
            o.append(mem.gpa, t[i]) catch {};
            continue;
        }
        i += 1;
        const c = t[i];
        switch (c) {
            'a' => o.append(mem.gpa, 7) catch {},
            'e' => o.append(mem.gpa, 27) catch {},
            'n' => o.append(mem.gpa, '\n') catch {},
            'r' => o.append(mem.gpa, '\r') catch {},
            '\\' => o.append(mem.gpa, '\\') catch {},
            '[' => o.append(mem.gpa, non_printing_start) catch {},
            ']' => o.append(mem.gpa, non_printing_end) catch {},
            '$' => o.append(mem.gpa, dollar_marker) catch {},
            'u' => {
                const user = envStr(ip, "USER") orelse sys.userNameOf(sys.getuid()) orelse "user";
                o.appendSlice(mem.gpa, user) catch {};
            },
            'h' => o.appendSlice(mem.gpa, hostShort(sys.hostName(mem.gpa) catch "host")) catch {},
            'H' => o.appendSlice(mem.gpa, sys.hostName(mem.gpa) catch "host") catch {},
            'w' => o.appendSlice(mem.gpa, workingDir(ip)) catch {},
            'W' => {
                const w = workingDir(ip);
                if (std.mem.eql(u8, w, "~") or std.mem.eql(u8, w, "/")) {
                    o.appendSlice(mem.gpa, w) catch {};
                } else o.appendSlice(mem.gpa, std.fs.path.basename(w)) catch {};
            },
            's' => o.appendSlice(mem.gpa, "dksh") catch {},
            'v' => {
                // major.minor: the text up to the second dot ("0.16.0-alpha.1" gives "0.16").
                const first = std.mem.indexOfScalar(u8, version, '.') orelse version.len;
                const second = if (first < version.len) std.mem.indexOfScalarPos(u8, version, first + 1, '.') orelse version.len else version.len;
                o.appendSlice(mem.gpa, version[0..second]) catch {};
            },
            'V' => o.appendSlice(mem.gpa, version) catch {},
            'j' => o.print(mem.gpa, "{d}", .{jobs.count()}) catch {},
            'l' => o.appendSlice(mem.gpa, ttyName()) catch {},
            '!' => o.print(mem.gpa, "{d}", .{editor.historyCount() + 1}) catch {},
            '#' => o.print(mem.gpa, "{d}", .{ip.cmd_number + 1}) catch {},
            '?' => o.print(mem.gpa, "{d}", .{ip.last_status}) catch {}, // dksh extension
            'd' => o.appendSlice(mem.gpa, timeText(ip, "%a %b %d")) catch {},
            't' => o.appendSlice(mem.gpa, timeText(ip, "%H:%M:%S")) catch {},
            'T' => o.appendSlice(mem.gpa, timeText(ip, "%I:%M:%S")) catch {},
            '@' => o.appendSlice(mem.gpa, timeText(ip, "%I:%M %p")) catch {},
            'A' => o.appendSlice(mem.gpa, timeText(ip, "%H:%M")) catch {},
            'D' => {
                // \D{strftime format}
                if (i + 1 < t.len and t[i + 1] == '{') {
                    if (std.mem.indexOfScalarPos(u8, t, i + 2, '}')) |end| {
                        const fmt = t[i + 2 .. end];
                        o.appendSlice(mem.gpa, timeText(ip, if (fmt.len == 0) "%H:%M:%S" else fmt)) catch {};
                        i = end;
                        continue;
                    }
                }
                o.appendSlice(mem.gpa, "\\D") catch {};
            },
            '0'...'7' => {
                // \nnn: up to three octal digits.
                var v: u16 = 0;
                var n: usize = 0;
                while (n < 3 and i < t.len and t[i] >= '0' and t[i] <= '7') : (n += 1) {
                    v = v * 8 + (t[i] - '0');
                    i += 1;
                }
                i -= 1;
                o.append(mem.gpa, @truncate(v)) catch {};
            },
            else => {
                o.append(mem.gpa, '\\') catch {};
                o.append(mem.gpa, c) catch {};
            },
        }
    }
    return o.items;
}

var error_shown = false;

/// Index just past the bracket that closes the one at `open`, skipping quoted
/// text and nested brackets. An unterminated bracket runs to the end.
fn matchingClose(text: []const u8, open: usize) usize {
    var depth: usize = 0;
    var i = open;
    var quote: u8 = 0;
    while (i < text.len) : (i += 1) {
        const c = text[i];
        if (quote != 0) {
            if (c == '\\' and quote == '"' and i + 1 < text.len) {
                i += 1;
            } else if (c == quote) quote = 0;
            continue;
        }
        switch (c) {
            '"', '\'' => quote = c,
            '{', '(' => depth += 1,
            '}', ')' => {
                depth -= 1;
                if (depth == 0) return i + 1;
            },
            else => {},
        }
    }
    return text.len;
}

/// Step 2: evaluate `$(cmd)`, `${expr}` and `$name` with dksh's string rules.
fn interpolate(ip: *Interp, text: []const u8) []const u8 {
    if (std.mem.indexOfScalar(u8, text, '$') == null) return text;
    var src: std.ArrayList(u8) = .empty;
    src.appendSlice(mem.gpa, "var __ps = \"") catch return text;
    // Literal text is escaped for a dksh string; `${...}` and `$(...)` are code
    // and are copied as they are, up to their matching close.
    var i: usize = 0;
    while (i < text.len) {
        const c = text[i];
        if (c == '$' and i + 1 < text.len and (text[i + 1] == '{' or text[i + 1] == '(')) {
            const end = matchingClose(text, i + 1);
            src.appendSlice(mem.gpa, text[i..end]) catch {};
            i = end;
            continue;
        }
        if (c == '\\' or c == '"') src.append(mem.gpa, '\\') catch {};
        src.append(mem.gpa, c) catch {};
        i += 1;
    }
    src.append(mem.gpa, '"') catch {};

    const prog = parser.parseTransient("<prompt>", src.items) catch {
        if (!error_shown) {
            error_shown = true;
            sys.write(2, mem.print("dksh: prompt: {s}\n", .{parser.diag.message}));
        }
        return text;
    };
    if (prog.stmts.len != 1 or prog.stmts[0].kind != .var_decl) return text;
    const v = ip.eval(prog.stmts[0].kind.var_decl.init, ip.globals) catch |e| {
        if (e == error.Raise and !error_shown) {
            error_shown = true;
            sys.write(2, mem.print("dksh: prompt: {s} (showing the template as it is)\n", .{ip.err.message}));
        }
        return text;
    };
    return if (v == .str) v.str else text;
}

/// Expand a prompt template (the value of PS1 or PS2).
pub fn render(ip: *Interp, text: []const u8) []const u8 {
    const step1 = expandEscapes(ip, text);
    const step2 = interpolate(ip, step1);
    const sign: u8 = if (sys.getuid() == 0) '#' else '$';
    const out = mem.gpa.dupe(u8, step2) catch return step2;
    for (out) |*c| {
        if (c.* == dollar_marker) c.* = sign;
    }
    return out;
}

// ----------------------------------------------------------------- layers
//
// A prompt can be set three ways: `fn prompt()` (or `var prompt = fn ...`), a
// variable `PS1`, and `env.PS1`; `PS2` two (variable and `env`). Whichever was
// set last wins, so a system file can set a baseline and the user's own file,
// read after it, overrides it, however each one is written. The interpreter
// calls `touch` when a name is assigned or declared; the number it stamps is
// the order. A `PS1` that the program was started with has no stamp and loses to
// anything set since. `fn prompt()` counts where the declaration stands in the
// file, not where the interpreter makes functions ready.

var counter: u64 = 0;
var stamp_ps1_env: u64 = 0;
var stamp_ps1_var: u64 = 0;
var stamp_ps2_env: u64 = 0;
var stamp_ps2_var: u64 = 0;
var stamp_fn: u64 = 0;

fn next() u64 {
    counter += 1;
    return counter;
}

/// A variable or function called `name` was declared or assigned.
pub fn touch(name: []const u8) void {
    if (std.mem.eql(u8, name, "PS1")) stamp_ps1_var = next() else if (std.mem.eql(u8, name, "PS2")) stamp_ps2_var = next() else if (std.mem.eql(u8, name, "prompt")) stamp_fn = next();
}

/// `env.PS1` or `env.PS2` was assigned.
pub fn touchEnv(name: []const u8) void {
    if (std.mem.eql(u8, name, "PS1")) stamp_ps1_env = next() else if (std.mem.eql(u8, name, "PS2")) stamp_ps2_env = next();
}

fn globalText(ip: *Interp, name: []const u8) ?[]const u8 {
    if (ip.globals.lookup(name)) |slot| {
        if (slot.value == .str) return slot.value.str;
    }
    return null;
}

/// How the prompt is made.
pub const Choice = union(enum) {
    function: *value_mod.Func,
    template: []const u8,
    none,
};

/// The setting of the prompt that was made last.
pub fn choice(ip: *Interp) Choice {
    var best: Choice = .none;
    var best_stamp: u64 = 0;
    var found = false;
    if (envStr(ip, "PS1")) |t| {
        best = .{ .template = t };
        best_stamp = stamp_ps1_env;
        found = true;
    }
    if (globalText(ip, "PS1")) |t| {
        if (!found or stamp_ps1_var >= best_stamp) {
            best = .{ .template = t };
            best_stamp = stamp_ps1_var;
            found = true;
        }
    }
    if (ip.globals.lookup("prompt")) |slot| {
        if (slot.value == .func and (!found or stamp_fn >= best_stamp)) best = .{ .function = slot.value.func };
    }
    return best;
}

/// The template for PS2: the variable or `env`, whichever was set last.
pub fn template(ip: *Interp, name: []const u8) ?[]const u8 {
    const e = envStr(ip, name);
    const g = globalText(ip, name);
    if (g != null and (e == null or stamp_ps2_var >= stamp_ps2_env)) return g;
    return e;
}
