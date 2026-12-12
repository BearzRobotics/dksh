// SPDX-License-Identifier: GPL-2.0-or-later
//! The `testing` group: report lines, checks that show their values, skipping,
//! temporary files, a scoped environment, snapshots, timing, and checks of the
//! garbage collector. It is for the `test` blocks that `dksh --test` runs, and
//! works in any script; `skip` and the temporary files that go with a test
//! need the runner.

const std = @import("std");
const linux = std.os.linux;
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const value = @import("value.zig");
const gc = @import("gc.zig");
const json = @import("json.zig");
const regex = @import("regex.zig");
const source = @import("source.zig");
const builtins = @import("builtins.zig");
const table = @import("table.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;

fn native(comptime name: []const u8, comptime min: u8, comptime max: u8, comptime f: value.NativeFn) value.Native {
    return .{ .name = "testing." ++ name, .call = f, .min_args = min, .max_args = max };
}

const many: u8 = 255;

/// A failed check. Its text says "expected X, got Y", which is not a type
/// mistake, so it takes none of the conversion hints of `raise`.
fn fail(ip: *Interp, span: Span, comptime fmt: []const u8, args: anytype) Error {
    ip.raise(span, fmt, args) catch {};
    ip.err.code = null;
    ip.err.hint = "";
    return error.Raise;
}

/// The members of the `testing` group.
pub const natives = [_]value.Native{
    native("passed", 1, many, passed),
    native("failed", 1, many, failed),
    native("note", 1, many, note),
    native("warn", 1, many, warn),
    native("section", 1, many, section),
    native("eq", 2, 3, eq),
    native("ne", 2, 3, ne),
    native("throws", 1, 2, throws),
    native("approx", 2, 3, approx),
    native("matches", 2, 2, matches),
    native("skip", 1, 1, skip),
    native("tempDir", 0, 0, tempDir),
    native("tempFile", 0, 1, tempFile),
    native("env", 2, 2, scopedEnv),
    native("snapshot", 2, 2, snapshot),
    native("bench", 1, 2, bench),
    native("gc", 0, 0, collect),
    native("noLeak", 1, 2, noLeak),
    native("gcStress", 2, 2, gcStress),
};

// ------------------------------------------------------------ the runner

/// What `dksh --test` was asked for beyond running the blocks.
pub const RunOptions = struct {
    /// Run only the tests whose name holds this text.
    filter: ?[]const u8 = null,
    /// One JSON document on standard output instead of a line per test.
    json: bool = false,
    /// Append the time each test took.
    times: bool = false,
    /// Append the change in live memory of each test.
    memory: bool = false,
    /// Collect garbage every this many allocations while the blocks run.
    gc_stress: usize = 0,
};

pub const Status = enum { ok, fail, skip };

/// What one test did.
pub const Result = struct {
    name: []const u8,
    status: Status = .ok,
    seconds: f64 = 0,
    /// The error message of a failed test.
    err: []const u8 = "",
    /// Why a test skipped itself.
    reason: []const u8 = "",
    /// Change in live memory (bytes), when `--memory` asked.
    memory: ?i64 = null,
};

/// The line of one test: `ok   name`, `FAIL name` or `skip name (why)`, then
/// the time and memory when they were asked for.
pub fn resultLine(opts: RunOptions, r: Result) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    const label = switch (r.status) {
        .ok => source.styled(1, "32", "ok  "),
        .fail => source.styled(1, "31", "FAIL"),
        .skip => source.styled(1, "33", "skip"),
    };
    out.print(mem.gpa, "{s} {s}", .{ label, r.name }) catch @panic("out of memory");
    if (r.status == .skip) out.print(mem.gpa, " ({s})", .{r.reason}) catch @panic("out of memory");
    if (opts.times) out.print(mem.gpa, " ({d:.3}s)", .{r.seconds}) catch @panic("out of memory");
    if (r.memory) |delta| {
        out.append(mem.gpa, ' ') catch @panic("out of memory");
        if (delta > 0) out.append(mem.gpa, '+') catch @panic("out of memory");
        if (delta < 0) out.append(mem.gpa, '-') catch @panic("out of memory");
        table.size(&out, if (delta < 0) -delta else delta);
    }
    out.append(mem.gpa, '\n') catch @panic("out of memory");
    return out.items;
}

/// `3 passed, 1 failed`, with `, 2 skipped` when any skipped.
pub fn summary(passed_n: usize, failed_n: usize, skipped_n: usize) []const u8 {
    const text = if (skipped_n > 0)
        mem.print("{d} passed, {d} failed, {d} skipped", .{ passed_n, failed_n, skipped_n })
    else
        mem.print("{d} passed, {d} failed", .{ passed_n, failed_n });
    return mem.print("{s}\n", .{source.styled(1, if (failed_n == 0) "32" else "31", text)});
}

/// The whole run as one JSON document.
pub fn jsonReport(results: []const Result, passed_n: usize, failed_n: usize, skipped_n: usize) []const u8 {
    const list = Value.newArray();
    for (results) |r| {
        const m = Value.newMap();
        m.put("name", .{ .str = r.name });
        m.put("status", .{ .str = switch (r.status) {
            .ok => "ok",
            .fail => "fail",
            .skip => "skip",
        } });
        m.put("seconds", .{ .float = r.seconds });
        if (r.status == .fail) m.put("error", .{ .str = r.err });
        if (r.status == .skip) m.put("reason", .{ .str = r.reason });
        if (r.memory) |delta| m.put("memory", .{ .int = delta });
        list.items.append(mem.gpa, .{ .map = m }) catch @panic("out of memory");
    }
    const doc = Value.newMap();
    doc.put("tests", .{ .array = list });
    doc.put("passed", .{ .int = @intCast(passed_n) });
    doc.put("failed", .{ .int = @intCast(failed_n) });
    doc.put("skipped", .{ .int = @intCast(skipped_n) });
    var out: std.ArrayList(u8) = .empty;
    _ = json.stringify(&out, .{ .map = doc }, 2, 0);
    out.append(mem.gpa, '\n') catch @panic("out of memory");
    return out.items;
}

/// Set while a `test` block runs.
var in_test = false;
/// Why the running test skipped itself; set by `testing.skip`.
pub var skip_reason: ?[]const u8 = null;

pub fn beginTest() void {
    in_test = true;
    skip_reason = null;
}

pub fn endTest() void {
    cleanup();
    in_test = false;
    skip_reason = null;
}

// ------------------------------------------------------------ report lines

/// A line on standard output with a colored label: plain when output is not a
/// terminal, `NO_COLOR` is set or `TERM` is dumb.
fn line(ip: *Interp, args: []const Value, span: Span, code: []const u8, label: []const u8) Error!Value {
    const msg = try builtins.joinArgs(ip, args, span);
    return builtins.output(ip, mem.print("{s} {s}\n", .{ source.styled(1, code, label), msg }), span);
}

fn passed(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return line(ip, args, span, "32", "PASSED:");
}

fn failed(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return line(ip, args, span, "31", "FAILED:");
}

fn note(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return line(ip, args, span, "90", "NOTE:");
}

fn warn(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return line(ip, args, span, "33", "WARN:");
}

fn section(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const msg = try builtins.joinArgs(ip, args, span);
    return builtins.output(ip, mem.print("{s}\n", .{source.styled(1, "1", mem.print("== {s} ==", .{msg}))}), span);
}

// ------------------------------------------------------------- arguments

fn needFn(ip: *Interp, v: Value, span: Span, who: []const u8, what: []const u8) Error!Value {
    switch (v) {
        .func, .native, .bound => return v,
        else => return ip.raise(span, "{s}: {s} must be a function, got {s}", .{ who, what, v.typeName() }),
    }
}

fn needInt(ip: *Interp, v: Value, span: Span, who: []const u8, what: []const u8) Error!i64 {
    if (v != .int) return ip.raise(span, "{s}: {s} must be an int, got {s}", .{ who, what, v.typeName() });
    return v.int;
}

fn needNumber(ip: *Interp, v: Value, span: Span, who: []const u8, what: []const u8) Error!f64 {
    return switch (v) {
        .int => |i| @floatFromInt(i),
        .float => |f| f,
        else => ip.raise(span, "{s}: {s} must be a number, got {s}", .{ who, what, v.typeName() }),
    };
}

/// The settings map at `args[at]` (if given) must hold only `allowed` keys.
fn checkOptions(ip: *Interp, args: []const Value, at: usize, span: Span, who: []const u8, allowed: []const []const u8) Error!?*value.Map {
    if (args.len <= at or args[at] == .null_) return null;
    if (args[at] != .map) return ip.raise(span, "{s}: the settings must be a map such as {{runs: 10}}, got {s}", .{ who, args[at].typeName() });
    const m = args[at].map;
    var it = m.m.iterator();
    outer: while (it.next()) |e| {
        for (allowed) |name| if (std.mem.eql(u8, name, e.key_ptr.*)) continue :outer;
        return ip.raise(span, "{s}: unknown setting `{s}`", .{ who, e.key_ptr.* });
    }
    return m;
}

fn intSetting(ip: *Interp, m: ?*value.Map, key: []const u8, default: i64, min: i64, span: Span, who: []const u8) Error!i64 {
    const v = (m orelse return default).get(key) orelse return default;
    const n = try needInt(ip, v, span, who, mem.print("`{s}`", .{key}));
    if (n < min) return ip.raise(span, "{s}: `{s}` must be at least {d}, got {d}", .{ who, key, min, n });
    return n;
}

// ------------------------------------------------------------ comparisons

const clip_at = 200;

fn describe(v: Value) []const u8 {
    var buf: std.ArrayList(u8) = .empty;
    value.display(&buf, v, true);
    if (buf.items.len > clip_at) {
        var end: usize = clip_at;
        while (end > 0 and (buf.items[end] & 0xC0) == 0x80) end -= 1;
        return mem.print("{s}...", .{buf.items[0..end]});
    }
    return buf.items;
}

fn isContainer(v: Value) bool {
    return v == .array or v == .map;
}

/// Where two values first differ, as `at .a[2]: expected 3, got 4`. `path` is
/// the way down to the values given. Null when they are equal.
fn firstDiff(path: *std.ArrayList(u8), expected: Value, got: Value, depth: usize) ?[]const u8 {
    if (value.equal(expected, got)) return null;
    if (depth < 64) {
        if (expected == .array and got == .array) {
            const e = expected.array.items.items;
            const g = got.array.items.items;
            for (0..@min(e.len, g.len)) |i| {
                const mark = path.items.len;
                path.print(mem.gpa, "[{d}]", .{i}) catch {};
                if (firstDiff(path, e[i], g[i], depth + 1)) |d| return d;
                path.shrinkRetainingCapacity(mark);
            }
            if (e.len != g.len) return mem.print("at {s}: expected {d} items, got {d}", .{ whereText(path), e.len, g.len });
        } else if (expected == .map and got == .map) {
            var it = expected.map.m.iterator();
            while (it.next()) |en| {
                const mark = path.items.len;
                path.print(mem.gpa, ".{s}", .{en.key_ptr.*}) catch {};
                if (got.map.get(en.key_ptr.*)) |other| {
                    if (firstDiff(path, en.value_ptr.*, other, depth + 1)) |d| return d;
                } else return mem.print("at {s}: expected {s}, got no such key", .{ whereText(path), describe(en.value_ptr.*) });
                path.shrinkRetainingCapacity(mark);
            }
            var extra = got.map.m.iterator();
            while (extra.next()) |en| {
                if (expected.map.get(en.key_ptr.*) == null) {
                    return mem.print("at {s}.{s}: unexpected key, with {s}", .{ whereText(path), en.key_ptr.*, describe(en.value_ptr.*) });
                }
            }
        }
    }
    return mem.print("at {s}: expected {s}, got {s}", .{ whereText(path), describe(expected), describe(got) });
}

fn whereText(path: *const std.ArrayList(u8)) []const u8 {
    return if (path.items.len == 0) "the top" else mem.dupe(path.items);
}

/// `testing.eq(actual, expected, message = null)`
fn eq(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const got = args[0];
    const expected = args[1];
    if (value.equal(expected, got)) return .null_;
    const who = if (args.len > 2 and args[2] != .null_) value.toDisplayString(args[2]) else "testing.eq";
    var path: std.ArrayList(u8) = .empty;
    const where = firstDiff(&path, expected, got, 0).?;
    if (isContainer(expected) and isContainer(got)) {
        return fail(ip, span, "{s}: expected {s}, got {s}\n  {s}", .{ who, describe(expected), describe(got), where });
    }
    return fail(ip, span, "{s}: expected {s}, got {s}", .{ who, describe(expected), describe(got) });
}

/// `testing.ne(actual, other, message = null)`
fn ne(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (!value.equal(args[0], args[1])) return .null_;
    const who = if (args.len > 2 and args[2] != .null_) value.toDisplayString(args[2]) else "testing.ne";
    return fail(ip, span, "{s}: the values are equal: {s}", .{ who, describe(args[0]) });
}

/// `testing.approx(a, b, eps = 1e-9)`: the numbers differ by at most `eps`.
fn approx(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const a = try needNumber(ip, args[0], span, "testing.approx", "the first value");
    const b = try needNumber(ip, args[1], span, "testing.approx", "the second value");
    const eps = if (args.len > 2) try needNumber(ip, args[2], span, "testing.approx", "eps") else 1e-9;
    if (eps < 0) return ip.raise(span, "testing.approx: eps must not be negative, got {d}", .{eps});
    const d = @abs(a - b);
    if (d <= eps) return .null_;
    return fail(ip, span, "testing.approx: {s} and {s} differ by {d}, more than {d}", .{ describe(args[0]), describe(args[1]), d, eps });
}

/// `testing.matches(s, pattern)`: the string matches a regex (or a string taken as one).
fn matches(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .str) return ip.raise(span, "testing.matches: the first value must be a string, got {s}", .{args[0].typeName()});
    const re = try regexOf(ip, args[1], span, "testing.matches");
    if (builtins.regexTest(re, args[0].str)) return .null_;
    return fail(ip, span, "testing.matches: {s} does not match {s}", .{ describe(args[0]), describe(args[1]) });
}

fn regexOf(ip: *Interp, v: Value, span: Span, who: []const u8) Error!*regex.Regex {
    switch (v) {
        .regex => |r| return r,
        .str => |s| return regex.compile(s, "") catch ip.raise(span, "{s}: invalid regex: {s}", .{ who, regex.last_error }),
        else => return ip.raise(span, "{s}: the pattern must be a regex or a string, got {s}", .{ who, v.typeName() }),
    }
}

/// `testing.throws(fn, pattern = null)`: `fn` must raise an error. A string
/// pattern must be part of its message; a regex must match it. Returns the message.
fn throws(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const f = try needFn(ip, args[0], span, "testing.throws", "the first argument");
    var re: ?*regex.Regex = null;
    var text: ?[]const u8 = null;
    if (args.len > 1 and args[1] != .null_) {
        if (args[1] == .str) text = args[1].str else re = try regexOf(ip, args[1], span, "testing.throws");
    }
    const returned = ip.callValue(f, &.{}, span) catch |e| {
        if (e != error.Raise) return e;
        const message = mem.dupe(ip.err.message);
        if (text) |t| {
            if (std.mem.indexOf(u8, message, t) == null) {
                return fail(ip, span, "testing.throws: the error was {s}, which does not contain {s}", .{ describe(.{ .str = message }), describe(.{ .str = t }) });
            }
        }
        if (re) |r| {
            if (!builtins.regexTest(r, message)) {
                return fail(ip, span, "testing.throws: the error was {s}, which does not match {s}", .{ describe(.{ .str = message }), describe(args[1]) });
            }
        }
        return .{ .str = message };
    };
    return fail(ip, span, "testing.throws: the function returned {s} and raised no error", .{describe(returned)});
}

// ---------------------------------------------------------------- skipping

/// `testing.skip(reason)`: end the running test as skipped.
fn skip(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (!in_test) return fail(ip, span, "testing.skip works only in a `test` block run with `dksh --test`", .{});
    if (args[0] != .str) return ip.raise(span, "testing.skip: the reason must be a string, got {s}", .{args[0].typeName()});
    skip_reason = args[0].str;
    return error.Exit;
}

// -------------------------------------------------------- temporary files

var temp_root: ?[]const u8 = null;
var temp_pid: i32 = 0;
var temp_count: usize = 0;

fn tempBase(ip: *Interp) []const u8 {
    if (ip.env_map.get("TMPDIR")) |v| {
        if (v == .str and v.str.len > 0) return v.str;
    }
    return "/tmp";
}

/// The private directory of the running test (or of the process), made on first use.
fn tempRoot(ip: *Interp, span: Span, who: []const u8) Error![]const u8 {
    if (temp_root) |r| return r;
    var tries: usize = 0;
    while (tries < 20) : (tries += 1) {
        var random: [6]u8 = undefined;
        if (linux.errno(linux.getrandom(&random, random.len, 0)) != .SUCCESS) return ip.raise(span, "{s}: no random numbers", .{who});
        const name = std.fmt.bytesToHex(random, .lower);
        const path = mem.print("{s}/dksh-test-{s}", .{ tempBase(ip), &name });
        sys.mkdir(mem.gpa, path, 0o700) catch {
            if (sys.last_errno == .EXIST) continue;
            return ip.raise(span, "{s}: cannot make a directory in {s}: {s}", .{ who, tempBase(ip), sys.errnoText() });
        };
        temp_root = path;
        temp_pid = sys.getpid();
        temp_count = 0;
        return path;
    }
    return ip.raise(span, "{s}: cannot find a free name in {s}", .{ who, tempBase(ip) });
}

/// Remove the temporary files. Only the process that made them does.
pub fn cleanup() void {
    const root = temp_root orelse return;
    if (temp_pid != sys.getpid()) return;
    sys.removeTree(mem.gpa, root);
    temp_root = null;
    temp_count = 0;
}

/// `testing.tempDir()`: a new empty directory, removed when the test ends.
fn tempDir(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = args;
    const root = try tempRoot(ip, span, "testing.tempDir");
    temp_count += 1;
    const path = mem.print("{s}/d{d}", .{ root, temp_count });
    sys.mkdir(mem.gpa, path, 0o700) catch return ip.raise(span, "testing.tempDir: cannot make {s}: {s}", .{ path, sys.errnoText() });
    return .{ .str = path };
}

/// `testing.tempFile(text = "")`: a new file holding `text`, removed when the test ends.
fn tempFile(ip: *Interp, args: []const Value, span: Span) Error!Value {
    var text: []const u8 = "";
    if (args.len > 0) {
        if (args[0] != .str) return ip.raise(span, "testing.tempFile: the text must be a string, got {s}", .{args[0].typeName()});
        text = args[0].str;
    }
    const root = try tempRoot(ip, span, "testing.tempFile");
    temp_count += 1;
    const path = mem.print("{s}/f{d}", .{ root, temp_count });
    sys.writeFile(mem.gpa, path, text, false) catch return ip.raise(span, "testing.tempFile: cannot write {s}: {s}", .{ path, sys.errnoText() });
    return .{ .str = path };
}

// ------------------------------------------------------------- environment

const Saved = struct { name: []const u8, old: ?Value };

fn restoreEnv(ip: *Interp, saved: []const Saved) void {
    var i = saved.len;
    while (i > 0) {
        i -= 1;
        if (saved[i].old) |old| {
            ip.env_map.put(saved[i].name, old);
        } else _ = ip.env_map.m.orderedRemove(saved[i].name);
    }
}

/// `testing.env({NAME: "value", OTHER: null}, fn)`: run `fn` with these
/// variables set (null removes one), then put them back.
fn scopedEnv(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .map) return ip.raise(span, "testing.env: the first argument must be a map of names to strings or null, got {s}", .{args[0].typeName()});
    const f = try needFn(ip, args[1], span, "testing.env", "the second argument");
    var it = args[0].map.m.iterator();
    while (it.next()) |e| {
        const v = e.value_ptr.*;
        if (v != .str and v != .null_) return ip.raise(span, "testing.env: {s} must be a string or null, got {s}", .{ e.key_ptr.*, v.typeName() });
    }
    var saved: std.ArrayList(Saved) = .empty;
    defer restoreEnv(ip, saved.items);
    var set = args[0].map.m.iterator();
    while (set.next()) |e| {
        const name = mem.dupe(e.key_ptr.*);
        saved.append(mem.gpa, .{ .name = name, .old = ip.env_map.get(name) }) catch @panic("out of memory");
        try ip.storeKey(ip.env_map, name, e.value_ptr.*, span);
    }
    return ip.callValue(f, &.{}, span);
}

// --------------------------------------------------------------- snapshots

fn lineOf(text: []const u8) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| out.append(mem.gpa, l) catch @panic("out of memory");
    if (out.items.len > 0 and out.items[out.items.len - 1].len == 0) _ = out.pop();
    return out.items;
}

fn lineDiff(old: []const u8, new: []const u8) []const u8 {
    const a = lineOf(old);
    const b = lineOf(new);
    var out: std.ArrayList(u8) = .empty;
    var shown: usize = 0;
    var more: usize = 0;
    for (0..@max(a.len, b.len)) |i| {
        const x: ?[]const u8 = if (i < a.len) a[i] else null;
        const y: ?[]const u8 = if (i < b.len) b[i] else null;
        if (x != null and y != null and std.mem.eql(u8, x.?, y.?)) continue;
        if (shown >= 10) {
            more += 1;
            continue;
        }
        shown += 1;
        out.print(mem.gpa, "\n  line {d}:", .{i + 1}) catch {};
        if (x) |l| out.print(mem.gpa, "\n  - {s}", .{l}) catch {};
        if (y) |l| out.print(mem.gpa, "\n  + {s}", .{l}) catch {};
    }
    if (more > 0) out.print(mem.gpa, "\n  ... and {d} more lines differ", .{more}) catch {};
    return out.items;
}

/// `testing.snapshot(name, value)`: compare with `snapshots/NAME.snap` next to
/// the file this is called from. A missing snapshot is written; with
/// `DKSH_UPDATE` set a different one is replaced.
fn snapshot(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .str) return ip.raise(span, "testing.snapshot: the name must be a string, got {s}", .{args[0].typeName()});
    const name = args[0].str;
    if (name.len == 0 or std.mem.indexOfAny(u8, name, "/\x00") != null or std.mem.indexOf(u8, name, "..") != null) {
        return ip.raise(span, "testing.snapshot: the name must be a plain file name, without `/` or `..`, got {s}", .{describe(args[0])});
    }
    var text: []const u8 = undefined;
    if (args[1] == .str) {
        text = args[1].str;
    } else {
        var out: std.ArrayList(u8) = .empty;
        if (json.stringify(&out, args[1], 2, 0)) |bad| return ip.raise(span, "testing.snapshot: cannot write {s} as a snapshot ({s}); give a string or plain data", .{ args[1].typeName(), bad });
        out.append(mem.gpa, '\n') catch @panic("out of memory");
        text = out.items;
    }
    const dir = source.get(span.file).dir orelse ".";
    const folder = mem.print("{s}/snapshots", .{dir});
    const file = mem.print("{s}/{s}.snap", .{ folder, name });
    const old = sys.readFile(mem.gpa, file) catch {
        sys.mkdir(mem.gpa, folder, 0o755) catch {};
        sys.writeFile(mem.gpa, file, text, false) catch return ip.raise(span, "testing.snapshot: cannot write {s}: {s}", .{ file, sys.errnoText() });
        _ = try builtins.output(ip, mem.print("{s} snapshot {s} written\n", .{ source.styled(1, "90", "NOTE:"), name }), span);
        return .null_;
    };
    if (std.mem.eql(u8, old, text)) return .null_;
    if (ip.env_map.get("DKSH_UPDATE")) |u| {
        if (u == .str and u.str.len > 0) {
            sys.writeFile(mem.gpa, file, text, false) catch return ip.raise(span, "testing.snapshot: cannot write {s}: {s}", .{ file, sys.errnoText() });
            _ = try builtins.output(ip, mem.print("{s} snapshot {s} updated\n", .{ source.styled(1, "90", "NOTE:"), name }), span);
            return .null_;
        }
    }
    return fail(ip, span, "testing.snapshot: {s} differs from {s} (run with DKSH_UPDATE=1 to accept the new text){s}", .{ name, file, lineDiff(old, text) });
}

// ------------------------------------------------------------------- timing

pub fn now() f64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(f64, @floatFromInt(ts.sec)) + @as(f64, @floatFromInt(ts.nsec)) / 1e9;
}

/// `testing.bench(fn, {runs: 10, warmup: 1})`: seconds per call, as
/// `{min, median, mean, max, runs}`.
fn bench(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const who = "testing.bench";
    const f = try needFn(ip, args[0], span, who, "the first argument");
    const settings = try checkOptions(ip, args, 1, span, who, &.{ "runs", "warmup" });
    const runs: usize = @intCast(try intSetting(ip, settings, "runs", 10, 1, span, who));
    const warmup: usize = @intCast(try intSetting(ip, settings, "warmup", 1, 0, span, who));
    for (0..warmup) |_| _ = try ip.callValue(f, &.{}, span);
    const times = mem.gpa.alloc(f64, runs) catch @panic("out of memory");
    var sum: f64 = 0;
    for (times) |*t| {
        const start = now();
        _ = try ip.callValue(f, &.{}, span);
        t.* = now() - start;
        sum += t.*;
    }
    std.mem.sort(f64, times, {}, std.sort.asc(f64));
    const median = if (runs % 2 == 1) times[runs / 2] else (times[runs / 2 - 1] + times[runs / 2]) / 2;
    const m = Value.newMap();
    m.put("min", .{ .float = times[0] });
    m.put("median", .{ .float = median });
    m.put("mean", .{ .float = sum / @as(f64, @floatFromInt(runs)) });
    m.put("max", .{ .float = times[runs - 1] });
    m.put("runs", .{ .int = @intCast(runs) });
    return .{ .map = m };
}

// ------------------------------------------------------ garbage collector

/// `testing.gc()`: collect now; `{live, collections}`, live in bytes.
fn collect(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = ip;
    _ = args;
    _ = span;
    gc.collect();
    const m = Value.newMap();
    m.put("live", .{ .int = @intCast(gc.liveBytes()) });
    m.put("collections", .{ .int = @intCast(gc.collections) });
    return .{ .map = m };
}

/// `testing.noLeak(fn, {runs: 50, slack: 262144})`: run `fn` once, note the
/// live memory after a collection, run it `runs` more times, collect again,
/// and fail when memory grew by more than `slack` bytes. A collector that
/// scans the stack for pointers may keep a few dead objects, so a small
/// growth is not a leak: `slack` is how much to forgive.
fn noLeak(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const who = "testing.noLeak";
    const f = try needFn(ip, args[0], span, who, "the first argument");
    const settings = try checkOptions(ip, args, 1, span, who, &.{ "runs", "slack" });
    const runs = try intSetting(ip, settings, "runs", 50, 1, span, who);
    const slack = try intSetting(ip, settings, "slack", 262144, 0, span, who);
    _ = try ip.callValue(f, &.{}, span);
    gc.collect();
    const before: i64 = @intCast(gc.liveBytes());
    var i: i64 = 0;
    while (i < runs) : (i += 1) _ = try ip.callValue(f, &.{}, span);
    gc.collect();
    const growth: i64 = @as(i64, @intCast(gc.liveBytes())) - before;
    const per = @divTrunc(growth, runs);
    if (growth > slack) {
        return fail(ip, span, "testing.noLeak: possible leak: live memory grew by {d} bytes over {d} runs (about {d} per run)", .{ growth, runs, per });
    }
    const m = Value.newMap();
    m.put("growth", .{ .int = growth });
    m.put("perRun", .{ .int = per });
    return .{ .map = m };
}

/// `testing.gcStress(n, fn)`: run `fn` collecting garbage every `n`
/// allocations; returns what `fn` returns.
fn gcStress(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const who = "testing.gcStress";
    const n = try needInt(ip, args[0], span, who, "n");
    if (n < 1) return ip.raise(span, "{s}: n must be at least 1, got {d}", .{ who, n });
    const f = try needFn(ip, args[1], span, who, "the second argument");
    const saved = gc.stress;
    gc.stress = @intCast(n);
    defer gc.stress = saved;
    return ip.callValue(f, &.{}, span);
}

test "lineDiff names the lines that differ" {
    try std.testing.expectEqualStrings("\n  line 2:\n  - b\n  + x", lineDiff("a\nb\nc\n", "a\nx\nc\n"));
    try std.testing.expectEqualStrings("\n  line 3:\n  + c", lineDiff("a\nb\n", "a\nb\nc\n"));
    try std.testing.expectEqualStrings("", lineDiff("a\n", "a\n"));
}

test "firstDiff finds the path to the first difference" {
    const a = Value.newArray();
    const b = Value.newArray();
    a.items.append(mem.gpa, .{ .int = 1 }) catch unreachable;
    b.items.append(mem.gpa, .{ .int = 1 }) catch unreachable;
    const m1 = Value.newMap();
    const m2 = Value.newMap();
    m1.put("k", .{ .array = a });
    m2.put("k", .{ .array = b });
    var path: std.ArrayList(u8) = .empty;
    try std.testing.expect(firstDiff(&path, .{ .map = m1 }, .{ .map = m2 }, 0) == null);
    b.items.items[0] = .{ .int = 2 };
    path = .empty;
    try std.testing.expectEqualStrings("at .k[0]: expected 1, got 2", firstDiff(&path, .{ .map = m1 }, .{ .map = m2 }, 0).?);
}

test "describe clips a long value" {
    const long: [500]u8 = @splat('x');
    const text = describe(.{ .str = &long });
    try std.testing.expect(text.len < 300 and std.mem.endsWith(u8, text, "..."));
}
