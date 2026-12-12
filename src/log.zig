// SPDX-License-Identifier: GPL-2.0-or-later
//! The `log` group: levelled lines for scripts that run unattended. A line is
//! written to standard error with a colored label; it can also go to a file
//! and to the system journal (through the `logger` program).

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const value = @import("value.zig");
const source = @import("source.zig");
const builtins = @import("builtins.zig");
const cmdhash = @import("cmdhash.zig");
const exec = @import("exec.zig");
const lib = @import("lib.zig");
const datetime = @import("datetime.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;

fn native(comptime name: []const u8, comptime min: u8, comptime max: u8, comptime f: value.NativeFn) value.Native {
    return .{ .name = "log." ++ name, .call = f, .min_args = min, .max_args = max };
}

const many: u8 = 255;

/// The members of the `log` group.
pub const natives = [_]value.Native{
    native("debug", 1, many, debug),
    native("info", 1, many, info),
    native("warn", 1, many, warn),
    native("error", 1, many, err),
    native("fatal", 1, many, fatal),
    native("setup", 0, 1, setup),
    native("level", 0, 1, levelOf),
};

const Level = enum(u8) { debug, info, warn, err, off };

const level_names = [_][]const u8{ "debug", "info", "warn", "error", "off" };

fn parseLevel(text: []const u8) ?Level {
    for (level_names, 0..) |n, i| if (std.mem.eql(u8, n, text)) return @enumFromInt(i);
    return null;
}

// ------------------------------------------------------------------ state

var threshold: Level = .info;
var started = false;
var timestamps = false;
var program: ?[]const u8 = null;
var file: ?[]const u8 = null;
var journal = false;

/// The first use reads `DKSH_LOG_LEVEL`; a call in the script overrides it.
fn begin(ip: *Interp) void {
    if (started) return;
    started = true;
    const v = ip.env_map.get("DKSH_LOG_LEVEL") orelse return;
    if (v != .str or v.str.len == 0) return;
    if (parseLevel(v.str)) |l| {
        threshold = l;
    } else {
        sys.write(2, mem.print("log: DKSH_LOG_LEVEL={s} is not a level (debug, info, warn, error, off); using info\n", .{v.str}));
    }
}

// ----------------------------------------------------------------- lines

fn timestamp(ip: *Interp) []const u8 {
    var d = datetime.now(lib.tzOf(ip));
    d.nanosecond = 0;
    return d.text();
}

/// The `logger` program, when there is one on PATH.
fn loggerPath(ip: *Interp) ?[:0]const u8 {
    return cmdhash.find(ip, "logger", false);
}

/// Hand one line to the system journal. Best effort: never an error.
fn toJournal(ip: *Interp, lvl: []const u8, msg: []const u8) void {
    const path = loggerPath(ip) orelse return;
    const tag = program orelse "dksh";
    const priority = mem.print("user.{s}", .{lvl});
    const words = [_][]const u8{ "logger", "-t", tag, "-p", priority, "--", msg };
    const argv = mem.gpa.alloc(?[*:0]const u8, words.len + 1) catch return;
    for (words, 0..) |w, i| {
        const z = sys.dupeZ(mem.gpa, w) catch return;
        argv[i] = z.ptr;
    }
    argv[words.len] = null;
    const envp = exec.buildEnvp(ip);
    const pid = sys.fork() catch return;
    if (pid == 0) {
        // Quiet: whatever logger says is not the script's output.
        if (sys.open(mem.gpa, "/dev/null", .{ .ACCMODE = .RDWR }, 0)) |null_fd| {
            sys.dup2(null_fd, 0) catch {};
            sys.dup2(null_fd, 1) catch {};
            sys.dup2(null_fd, 2) catch {};
        } else |_| {}
        _ = sys.execve(path, @ptrCast(argv.ptr), envp);
        sys.exit(127);
    }
    _ = sys.waitpid(pid, 0) catch {};
}

/// Write one line: `label` is "WARN:" and the like, `code` its color, `lvl`
/// the journal's name for the priority.
fn emit(ip: *Interp, span: Span, at: Level, label: []const u8, code: []const u8, lvl: []const u8, args: []const Value) Error!void {
    begin(ip);
    if (@intFromEnum(at) < @intFromEnum(threshold)) return;
    const msg = try builtins.joinArgs(ip, args, span);
    const stamp = if (timestamps) mem.print("{s} ", .{timestamp(ip)}) else "";
    sys.write(2, mem.print("{s}{s} {s}\n", .{ stamp, source.styled(2, code, label), msg }));
    sys.partial_line = false;
    if (file) |path| {
        sys.writeFile(mem.gpa, path, mem.print("{s} {s} {s}\n", .{ timestamp(ip), label, msg }), true) catch {};
    }
    if (journal) toJournal(ip, lvl, msg);
}

fn debug(ip: *Interp, args: []const Value, span: Span) Error!Value {
    try emit(ip, span, .debug, "DEBUG:", "90", "debug", args);
    return .null_;
}

fn info(ip: *Interp, args: []const Value, span: Span) Error!Value {
    try emit(ip, span, .info, "INFO:", "36", "info", args);
    return .null_;
}

fn warn(ip: *Interp, args: []const Value, span: Span) Error!Value {
    try emit(ip, span, .warn, "WARN:", "33", "warning", args);
    return .null_;
}

fn err(ip: *Interp, args: []const Value, span: Span) Error!Value {
    try emit(ip, span, .err, "ERROR:", "31", "err", args);
    return .null_;
}

/// `log.fatal(msg...)`: an error line, then the script ends with status 1.
fn fatal(ip: *Interp, args: []const Value, span: Span) Error!Value {
    try emit(ip, span, .err, "FATAL:", "1;31", "crit", args);
    ip.exit_code = 1;
    return error.Exit;
}

// ----------------------------------------------------------- the settings

fn levelFrom(ip: *Interp, v: Value, span: Span, who: []const u8) Error!Level {
    if (v != .str) return ip.raise(span, "{s}: the level must be a string, got {s}", .{ who, v.typeName() });
    return parseLevel(v.str) orelse ip.raise(span, "{s}: `{s}` is not a level; the levels are debug, info, warn, error and off", .{ who, v.str });
}

/// `log.level()` gives the level's name; `log.level("debug")` sets it.
fn levelOf(ip: *Interp, args: []const Value, span: Span) Error!Value {
    begin(ip);
    if (args.len == 0) return .{ .str = level_names[@intFromEnum(threshold)] };
    threshold = try levelFrom(ip, args[0], span, "log.level");
    return .null_;
}

/// `log.setup({level, timestamps, name, file, journal})`: change the options
/// given; the others stay as they were.
fn setup(ip: *Interp, args: []const Value, span: Span) Error!Value {
    begin(ip);
    if (args.len == 0) return .null_;
    if (args[0] != .map) return ip.raise(span, "log.setup: the options must be a map, got {s}", .{args[0].typeName()});
    // Check everything before changing anything.
    var new_level = threshold;
    var new_stamps = timestamps;
    var new_name = program;
    var new_file = file;
    var new_journal = journal;
    var it = args[0].map.m.iterator();
    while (it.next()) |e| {
        const key = e.key_ptr.*;
        const v = e.value_ptr.*;
        if (std.mem.eql(u8, key, "level")) {
            new_level = try levelFrom(ip, v, span, "log.setup");
        } else if (std.mem.eql(u8, key, "timestamps")) {
            if (v != .bool_) return ip.raise(span, "log.setup: `timestamps` must be true or false, got {s}", .{v.typeName()});
            new_stamps = v.bool_;
        } else if (std.mem.eql(u8, key, "journal")) {
            if (v != .bool_) return ip.raise(span, "log.setup: `journal` must be true or false, got {s}", .{v.typeName()});
            new_journal = v.bool_;
        } else if (std.mem.eql(u8, key, "name")) {
            if (v == .null_) {
                new_name = null;
            } else if (v == .str) {
                new_name = mem.dupe(v.str);
            } else return ip.raise(span, "log.setup: `name` must be a string or null, got {s}", .{v.typeName()});
        } else if (std.mem.eql(u8, key, "file")) {
            if (v == .null_) {
                new_file = null;
            } else if (v == .str) {
                new_file = mem.dupe(v.str);
                // A path that cannot be written is found now, not on the first line.
                sys.writeFile(mem.gpa, v.str, "", true) catch return ip.raiseFile(span, v.str, "cannot write {s}: {s}", .{ v.str, sys.errnoText() });
            } else return ip.raise(span, "log.setup: `file` must be a path or null, got {s}", .{v.typeName()});
        } else {
            return ip.raise(span, "log.setup: unknown option `{s}`; the options are level, timestamps, name, file and journal", .{key});
        }
    }
    threshold = new_level;
    timestamps = new_stamps;
    program = new_name;
    file = new_file;
    journal = new_journal;
    return .null_;
}

test "levels have names" {
    try std.testing.expectEqual(@as(?Level, .warn), parseLevel("warn"));
    try std.testing.expectEqual(@as(?Level, null), parseLevel("loud"));
}
