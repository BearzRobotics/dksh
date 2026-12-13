// SPDX-License-Identifier: GPL-2.0-or-later
//! What `--trace`, `--coverage` and `--profile` collect while a script runs, and
//! the reports they write at the end. All of it hangs off one pointer
//! (`active`): when no such option is given it is null, and the interpreter
//! pays one comparison per statement, call and command.

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const source = @import("source.zig");
const json = @import("json.zig");
const value = @import("value.zig");
const width = @import("width.zig");

const Value = value.Value;
const Span = ast.Span;
const linux = @import("os.zig").linux;

pub const Format = enum { off, json, calls };

/// A variable set for one command only (`A=1 cmd`).
pub const Pair = struct { name: []const u8, value: []const u8 };

pub const Options = struct {
    format: Format = .off,
    coverage: bool = false,
    /// Where the coverage report goes as JSON; null is a text summary on standard error.
    coverage_file: ?[]const u8 = null,
    profile: bool = false,
    profile_file: ?[]const u8 = null,
};

const FuncStat = struct { calls: u64 = 0, total: u64 = 0, self: u64 = 0, active: u32 = 0 };
const CmdStat = struct { calls: u64 = 0, total: u64 = 0 };
const Active = struct { name: []const u8, start: u64, child: u64 = 0 };

pub const Analysis = struct {
    opts: Options,
    /// `file << 32 | start` of every statement parsed / run.
    declared: std.AutoArrayHashMapUnmanaged(u64, void) = .empty,
    executed: std.AutoArrayHashMapUnmanaged(u64, void) = .empty,
    funcs: std.StringArrayHashMapUnmanaged(FuncStat) = .empty,
    cmds: std.StringArrayHashMapUnmanaged(CmdStat) = .empty,
    stack: std.ArrayList(Active) = .empty,
    /// Self time by call path (`main;outer;inner`), for flame graphs.
    paths: std.StringArrayHashMapUnmanaged(u64) = .empty,
    started: u64 = 0,
    depth: u32 = 0,
};

pub var active: ?*Analysis = null;

/// The trace file named by DKSH_TRACE_FILE (set at startup), and its descriptor once opened.
pub var trace_path: ?[]const u8 = null;
var trace_fd: sys.fd_t = -1;

pub fn start(opts: Options) void {
    const a = mem.gpa.create(Analysis) catch @panic("out of memory");
    a.* = .{ .opts = opts, .started = mono() };
    active = a;
}

fn mono() u64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
}

fn wall() f64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.REALTIME, &ts);
    return @as(f64, @floatFromInt(ts.sec)) + @as(f64, @floatFromInt(ts.nsec)) / 1e9;
}

fn seconds(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / 1e9;
}

/// Where every trace line goes: standard error, or the file DKSH_TRACE_FILE names.
pub fn traceWrite(bytes: []const u8) void {
    if (trace_path) |p| {
        if (trace_fd < 0) {
            trace_fd = sys.open(mem.gpa, p, .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true, .CLOEXEC = true }, 0o666) catch {
                sys.write(2, mem.print("dksh: cannot write the trace to {s}: {s}\n", .{ p, sys.errnoText() }));
                trace_path = null;
                sys.write(2, bytes);
                return;
            };
        }
        sys.write(trace_fd, bytes);
        return;
    }
    sys.write(2, bytes);
}

// ------------------------------------------------------------------ coverage

/// The parser calls this for every statement it reads.
pub fn declare(span: Span) void {
    const a = active orelse return;
    if (!a.opts.coverage) return;
    a.declared.put(mem.gpa, key(span), {}) catch {};
}

fn key(span: Span) u64 {
    return (@as(u64, span.file) << 32) | span.start;
}

/// A statement is about to run.
pub fn statement(span: Span) void {
    const a = active orelse return;
    if (!a.opts.coverage) return;
    a.executed.put(mem.gpa, key(span), {}) catch {};
}

// ------------------------------------------------------------------- calls

/// The name a call is traced and profiled under.
pub fn funcName(name: []const u8, owner: []const u8, span: Span) []const u8 {
    if (owner.len > 0) return mem.print("{s}.{s}", .{ owner, if (name.len > 0) name else "fn" });
    if (name.len > 0) return name;
    return mem.print("fn@{s}:{d}", .{ std.fs.path.basename(source.get(span.file).name), source.locate(span).line });
}

fn brief(out: *std.ArrayList(u8), v: Value) void {
    var tmp: std.ArrayList(u8) = .empty;
    const bad = json.stringify(&tmp, v, 0, 0);
    if (bad != null or tmp.items.len > 400) {
        const label: []const u8 = switch (v) {
            .array => |x| mem.print("array of {d}", .{x.items.items.len}),
            .map => |m| mem.print("map of {d}", .{m.m.count()}),
            .str => |s| mem.print("{s}…", .{s[0..@min(s.len, 100)]}),
            else => v.typeName(),
        };
        json.writeQuoted(out, label);
        return;
    }
    out.appendSlice(mem.gpa, tmp.items) catch {};
}

fn site(out: *std.ArrayList(u8), span: Span) void {
    json.writeQuoted(out, source.get(span.file).name);
    out.print(mem.gpa, ",\"line\":{d}", .{source.locate(span).line}) catch {};
}

/// A function is called. Returns the start time to give to `leave`.
pub fn enter(name: []const u8, args: []const Value, span: Span) u64 {
    const a = active orelse return 0;
    const t = mono();
    a.depth += 1;
    if (a.opts.profile) {
        a.stack.append(mem.gpa, .{ .name = name, .start = t }) catch {};
        const e = a.funcs.getOrPutValue(mem.gpa, name, .{}) catch return t;
        e.value_ptr.active += 1;
    }
    switch (a.opts.format) {
        .off => {},
        .json => {
            var o: std.ArrayList(u8) = .empty;
            o.print(mem.gpa, "{{\"event\":\"call\",\"time\":{d:.6},\"function\":", .{wall()}) catch {};
            json.writeQuoted(&o, name);
            o.appendSlice(mem.gpa, ",\"file\":") catch {};
            site(&o, span);
            o.appendSlice(mem.gpa, ",\"args\":[") catch {};
            for (args, 0..) |v, i| {
                if (i > 0) o.append(mem.gpa, ',') catch {};
                brief(&o, v);
            }
            o.print(mem.gpa, "],\"depth\":{d}}}\n", .{a.depth}) catch {};
            traceWrite(o.items);
        },
        .calls => {
            var o: std.ArrayList(u8) = .empty;
            o.appendSlice(mem.gpa, "> ") catch {};
            source.printable(&o, source.get(span.file).name, false);
            o.print(mem.gpa, ":{d} ", .{source.locate(span).line}) catch {};
            source.printable(&o, name, false);
            o.append(mem.gpa, '(') catch {};
            for (args, 0..) |v, i| {
                if (i > 0) o.appendSlice(mem.gpa, ", ") catch {};
                brief(&o, v);
            }
            o.appendSlice(mem.gpa, ")\n") catch {};
            traceWrite(o.items);
        },
    }
    return t;
}

/// The call ended: with a value, or (`result` null) with an error.
pub fn leave(name: []const u8, t0: u64, result: ?Value) void {
    const a = active orelse return;
    const now = mono();
    const total = now - t0;
    defer a.depth -|= 1;
    if (a.opts.profile) {
        var child: u64 = 0;
        if (a.stack.items.len > 0) {
            var path: std.ArrayList(u8) = .empty;
            for (a.stack.items, 0..) |f, i| {
                if (i > 0) path.append(mem.gpa, ';') catch {};
                path.appendSlice(mem.gpa, f.name) catch {};
            }
            const own = total -| a.stack.items[a.stack.items.len - 1].child;
            if (a.paths.getPtr(path.items)) |slot| {
                slot.* += own;
                path.deinit(mem.gpa);
            } else a.paths.put(mem.gpa, path.items, own) catch {};
        }
        if (a.stack.pop()) |top| child = top.child;
        if (a.stack.items.len > 0) a.stack.items[a.stack.items.len - 1].child += total;
        if (a.funcs.getPtr(name)) |e| {
            e.calls += 1;
            e.active -|= 1;
            e.self += total -| child;
            if (e.active == 0) e.total += total;
        }
    }
    switch (a.opts.format) {
        .off => {},
        .json => {
            var o: std.ArrayList(u8) = .empty;
            o.print(mem.gpa, "{{\"event\":\"return\",\"time\":{d:.6},\"function\":", .{wall()}) catch {};
            json.writeQuoted(&o, name);
            o.print(mem.gpa, ",\"duration\":{d:.6},\"depth\":{d},", .{ seconds(total), a.depth }) catch {};
            if (result) |v| {
                o.appendSlice(mem.gpa, "\"value\":") catch {};
                brief(&o, v);
                o.appendSlice(mem.gpa, ",\"error\":false}\n") catch {};
            } else o.appendSlice(mem.gpa, "\"value\":null,\"error\":true}\n") catch {};
            traceWrite(o.items);
        },
        .calls => {
            var o: std.ArrayList(u8) = .empty;
            o.appendSlice(mem.gpa, "< ") catch {};
            source.printable(&o, name, false);
            if (result) |v| {
                o.appendSlice(mem.gpa, " returned ") catch {};
                brief(&o, v);
            } else o.appendSlice(mem.gpa, " failed") catch {};
            o.print(mem.gpa, " ({s})\n", .{duration(total)}) catch {};
            traceWrite(o.items);
        },
    }
}

// ---------------------------------------------------------------- commands

pub fn timing() bool {
    const a = active orelse return false;
    return a.opts.format == .json or a.opts.profile;
}

pub const Started = struct { mono: u64, wall: f64 };

pub fn began() Started {
    return .{ .mono = mono(), .wall = wall() };
}

/// A command finished (a pipeline's stages each report with the pipeline's time).
pub fn command(span: Span, function: ?[]const u8, argv: []const []const u8, sets: []const Pair, kind: []const u8, status: u8, began_at: Started) void {
    const a = active orelse return;
    const took = mono() - began_at.mono;
    if (a.opts.profile and std.mem.eql(u8, kind, "external") and argv.len > 0) {
        const e = a.cmds.getOrPutValue(mem.gpa, std.fs.path.basename(argv[0]), .{}) catch return;
        e.value_ptr.calls += 1;
        e.value_ptr.total += took;
    }
    if (a.opts.format != .json) return;
    var o: std.ArrayList(u8) = .empty;
    o.print(mem.gpa, "{{\"event\":\"command\",\"time\":{d:.6},\"file\":", .{began_at.wall}) catch {};
    site(&o, span);
    o.appendSlice(mem.gpa, ",\"function\":") catch {};
    if (function) |f| json.writeQuoted(&o, f) else o.appendSlice(mem.gpa, "null") catch {};
    o.appendSlice(mem.gpa, ",\"command\":[") catch {};
    for (argv, 0..) |s, i| {
        if (i > 0) o.append(mem.gpa, ',') catch {};
        json.writeQuoted(&o, s);
    }
    o.append(mem.gpa, ']') catch {};
    if (sets.len > 0) {
        o.appendSlice(mem.gpa, ",\"env\":{") catch {};
        for (sets, 0..) |s, i| {
            if (i > 0) o.append(mem.gpa, ',') catch {};
            json.writeQuoted(&o, s.name);
            o.append(mem.gpa, ':') catch {};
            json.writeQuoted(&o, s.value);
        }
        o.append(mem.gpa, '}') catch {};
    }
    o.appendSlice(mem.gpa, ",\"kind\":") catch {};
    json.writeQuoted(&o, kind);
    o.print(mem.gpa, ",\"duration\":{d:.6},\"status\":{d}}}\n", .{ seconds(took), status }) catch {};
    traceWrite(o.items);
}

// ----------------------------------------------------------------- reports

fn duration(ns: u64) []const u8 {
    const s = seconds(ns);
    if (s >= 1) return mem.print("{d:.3}s", .{s});
    if (s >= 0.001) return mem.print("{d:.1}ms", .{s * 1e3});
    return mem.print("{d:.0}µs", .{s * 1e6});
}

const FileLines = struct {
    name: []const u8,
    lines: []const u32, // the lines that hold a statement, ascending
    hit: []const bool,
};

/// Lines of each file that hold a statement, and which of them ran.
fn collect(a: *Analysis) []const FileLines {
    var out: std.ArrayList(FileLines) = .empty;
    var file: u32 = 0;
    // Files in the order they were read.
    var seen: std.AutoArrayHashMapUnmanaged(u32, void) = .empty;
    for (a.declared.keys()) |k| seen.put(mem.gpa, @intCast(k >> 32), {}) catch {};
    const ids = mem.gpa.dupe(u32, seen.keys()) catch return &.{};
    std.mem.sort(u32, ids, {}, std.sort.asc(u32));
    for (ids) |id| {
        file = id;
        const f = source.get(@intCast(id));
        // Only files that exist, and -c: not the shell's own scripts.
        if (!std.mem.eql(u8, f.name, "-c") and sys.kindOf(mem.gpa, f.name) != .file) continue;
        var declared: std.AutoArrayHashMapUnmanaged(u32, bool) = .empty;
        for (a.declared.keys()) |k| {
            if (@as(u32, @intCast(k >> 32)) != file) continue;
            declared.put(mem.gpa, lineOf(f.text, @intCast(k & 0xffffffff)), false) catch {};
        }
        for (a.executed.keys()) |k| {
            if (@as(u32, @intCast(k >> 32)) != file) continue;
            const line = lineOf(f.text, @intCast(k & 0xffffffff));
            if (declared.getPtr(line)) |p| p.* = true;
        }
        const lines = mem.gpa.dupe(u32, declared.keys()) catch continue;
        std.mem.sort(u32, lines, {}, std.sort.asc(u32));
        const hit = mem.gpa.alloc(bool, lines.len) catch continue;
        for (lines, 0..) |l, i| hit[i] = declared.get(l).?;
        out.append(mem.gpa, .{ .name = f.name, .lines = lines, .hit = hit }) catch {};
    }
    return out.items;
}

fn lineOf(text: []const u8, at: usize) u32 {
    var line: u32 = 1;
    for (text[0..@min(at, text.len)]) |c| {
        if (c == '\n') line += 1;
    }
    return line;
}

fn ranges(out: *std.ArrayList(u8), lines: []const u32, hit: []const bool, want: bool) void {
    var first = true;
    var i: usize = 0;
    while (i < lines.len) {
        if (hit[i] != want) {
            i += 1;
            continue;
        }
        var j = i;
        // Consecutive statements, not consecutive numbers: blank and comment lines between do not break a range.
        while (j + 1 < lines.len and hit[j + 1] == want) j += 1;
        if (!first) out.appendSlice(mem.gpa, ", ") catch {};
        first = false;
        if (lines[i] == lines[j]) out.print(mem.gpa, "{d}", .{lines[i]}) catch {} else out.print(mem.gpa, "{d}-{d}", .{ lines[i], lines[j] }) catch {};
        i = j + 1;
    }
}

fn count(hit: []const bool) usize {
    var n: usize = 0;
    for (hit) |h| {
        if (h) n += 1;
    }
    return n;
}

fn percent(part: usize, whole: usize) f64 {
    if (whole == 0) return 100;
    return @as(f64, @floatFromInt(part)) * 100.0 / @as(f64, @floatFromInt(whole));
}

fn coverageReport(a: *Analysis) void {
    const files = collect(a);
    var out: std.ArrayList(u8) = .empty;
    var all_lines: usize = 0;
    var all_hit: usize = 0;
    for (files) |f| {
        all_lines += f.lines.len;
        all_hit += count(f.hit);
    }
    if (a.opts.coverage_file != null) {
        out.print(mem.gpa, "{{\"files\":[", .{}) catch {};
        for (files, 0..) |f, i| {
            if (i > 0) out.append(mem.gpa, ',') catch {};
            out.appendSlice(mem.gpa, "{\"file\":") catch {};
            json.writeQuoted(&out, f.name);
            out.print(mem.gpa, ",\"lines\":{d},\"covered\":{d},\"percent\":{d:.1},\"executed\":[", .{ f.lines.len, count(f.hit), percent(count(f.hit), f.lines.len) }) catch {};
            var first = true;
            for (f.lines, f.hit) |l, h| {
                if (!h) continue;
                if (!first) out.append(mem.gpa, ',') catch {};
                first = false;
                out.print(mem.gpa, "{d}", .{l}) catch {};
            }
            out.appendSlice(mem.gpa, "],\"missed\":[") catch {};
            first = true;
            for (f.lines, f.hit) |l, h| {
                if (h) continue;
                if (!first) out.append(mem.gpa, ',') catch {};
                first = false;
                out.print(mem.gpa, "{d}", .{l}) catch {};
            }
            out.appendSlice(mem.gpa, "]}") catch {};
        }
        out.print(mem.gpa, "],\"total\":{{\"lines\":{d},\"covered\":{d},\"percent\":{d:.1}}}}}\n", .{ all_lines, all_hit, percent(all_hit, all_lines) }) catch {};
        const path = a.opts.coverage_file.?;
        sys.writeFile(mem.gpa, path, out.items, false) catch {
            sys.write(2, mem.print("dksh: cannot write the coverage report to {s}: {s}\n", .{ path, sys.errnoText() }));
        };
        return;
    }
    out.appendSlice(mem.gpa, "coverage:\n") catch {};
    for (files) |f| {
        const n = count(f.hit);
        out.print(mem.gpa, "  {s}: {d} of {d} lines ({d:.0}%)\n", .{ f.name, n, f.lines.len, percent(n, f.lines.len) }) catch {};
        if (n < f.lines.len) {
            out.appendSlice(mem.gpa, "    not run: ") catch {};
            ranges(&out, f.lines, f.hit, false);
            out.append(mem.gpa, '\n') catch {};
        }
    }
    if (files.len > 1) out.print(mem.gpa, "  total: {d} of {d} lines ({d:.0}%)\n", .{ all_hit, all_lines, percent(all_hit, all_lines) }) catch {};
    sys.write(2, out.items);
}

const Row = struct { name: []const u8, calls: u64, total: u64, self: u64 };

fn byTime(_: void, x: Row, y: Row) bool {
    if (x.self != y.self) return x.self > y.self;
    return std.mem.lessThan(u8, x.name, y.name);
}

fn pad(out: *std.ArrayList(u8), s: []const u8, w: usize, right: bool) void {
    const n = width.of(s);
    if (right) out.appendNTimes(mem.gpa, ' ', w -| n) catch {};
    out.appendSlice(mem.gpa, s) catch {};
    if (!right) out.appendNTimes(mem.gpa, ' ', w -| n) catch {};
}

fn profileReport(a: *Analysis) void {
    const total = mono() - a.started;
    var fns: std.ArrayList(Row) = .empty;
    for (a.funcs.keys(), a.funcs.values()) |k, v| fns.append(mem.gpa, .{ .name = k, .calls = v.calls, .total = v.total, .self = v.self }) catch {};
    var cmds: std.ArrayList(Row) = .empty;
    for (a.cmds.keys(), a.cmds.values()) |k, v| cmds.append(mem.gpa, .{ .name = k, .calls = v.calls, .total = v.total, .self = v.total }) catch {};
    std.mem.sort(Row, fns.items, {}, byTime);
    std.mem.sort(Row, cmds.items, {}, byTime);
    var out: std.ArrayList(u8) = .empty;
    if (a.opts.profile_file) |path| {
        out.print(mem.gpa, "{{\"total\":{d:.6},\"functions\":[", .{seconds(total)}) catch {};
        for (fns.items, 0..) |r, i| {
            if (i > 0) out.append(mem.gpa, ',') catch {};
            out.appendSlice(mem.gpa, "{\"name\":") catch {};
            json.writeQuoted(&out, r.name);
            out.print(mem.gpa, ",\"calls\":{d},\"total\":{d:.6},\"self\":{d:.6}}}", .{ r.calls, seconds(r.total), seconds(r.self) }) catch {};
        }
        out.appendSlice(mem.gpa, "],\"stacks\":[") catch {};
        for (a.paths.keys(), a.paths.values(), 0..) |k, v, i| {
            if (i > 0) out.append(mem.gpa, ',') catch {};
            out.appendSlice(mem.gpa, "{\"stack\":") catch {};
            json.writeQuoted(&out, k);
            out.print(mem.gpa, ",\"self\":{d:.6}}}", .{seconds(v)}) catch {};
        }
        out.appendSlice(mem.gpa, "],\"commands\":[") catch {};
        for (cmds.items, 0..) |r, i| {
            if (i > 0) out.append(mem.gpa, ',') catch {};
            out.appendSlice(mem.gpa, "{\"name\":") catch {};
            json.writeQuoted(&out, r.name);
            out.print(mem.gpa, ",\"calls\":{d},\"total\":{d:.6}}}", .{ r.calls, seconds(r.total) }) catch {};
        }
        out.appendSlice(mem.gpa, "]}\n") catch {};
        sys.writeFile(mem.gpa, path, out.items, false) catch {
            sys.write(2, mem.print("dksh: cannot write the profile to {s}: {s}\n", .{ path, sys.errnoText() }));
        };
        return;
    }
    out.print(mem.gpa, "profile: {s} in all\n", .{duration(total)}) catch {};
    const shown = 25;
    if (fns.items.len > 0) {
        var w: usize = 8;
        for (fns.items[0..@min(shown, fns.items.len)]) |r| w = @max(w, width.of(r.name));
        out.appendSlice(mem.gpa, "\n") catch {};
        pad(&out, "function", w, false);
        out.appendSlice(mem.gpa, "    calls      total       self\n") catch {};
        for (fns.items[0..@min(shown, fns.items.len)]) |r| {
            pad(&out, r.name, w, false);
            out.appendSlice(mem.gpa, "  ") catch {};
            pad(&out, mem.print("{d}", .{r.calls}), 7, true);
            out.appendSlice(mem.gpa, "  ") catch {};
            pad(&out, duration(r.total), 9, true);
            out.appendSlice(mem.gpa, "  ") catch {};
            pad(&out, duration(r.self), 9, true);
            out.append(mem.gpa, '\n') catch {};
        }
        if (fns.items.len > shown) out.print(mem.gpa, "... and {d} more (--profile=FILE has all)\n", .{fns.items.len - shown}) catch {};
    }
    if (cmds.items.len > 0) {
        var w: usize = 7;
        for (cmds.items[0..@min(shown, cmds.items.len)]) |r| w = @max(w, width.of(r.name));
        out.appendSlice(mem.gpa, "\n") catch {};
        pad(&out, "command", w, false);
        out.appendSlice(mem.gpa, "    calls      total\n") catch {};
        for (cmds.items[0..@min(shown, cmds.items.len)]) |r| {
            pad(&out, r.name, w, false);
            out.appendSlice(mem.gpa, "  ") catch {};
            pad(&out, mem.print("{d}", .{r.calls}), 7, true);
            out.appendSlice(mem.gpa, "  ") catch {};
            pad(&out, duration(r.total), 9, true);
            out.append(mem.gpa, '\n') catch {};
        }
        if (cmds.items.len > shown) out.print(mem.gpa, "... and {d} more (--profile=FILE has all)\n", .{cmds.items.len - shown}) catch {};
    }
    sys.write(2, out.items);
}

/// The script ended: write the reports.
pub fn finish() void {
    const a = active orelse return;
    active = null;
    if (a.opts.coverage) coverageReport(a);
    if (a.opts.profile) profileReport(a);
}

test "analysis: ranges join statements that follow each other, and the percentage" {
    var out: std.ArrayList(u8) = .empty;
    ranges(&out, &.{ 1, 2, 3, 5, 8, 9 }, &.{ true, false, false, true, false, false }, false);
    try std.testing.expectEqualStrings("2-3, 8-9", out.items);
    try std.testing.expectEqual(@as(f64, 100), percent(0, 0));
    try std.testing.expectEqual(@as(f64, 50), percent(1, 2));
}
