// SPDX-License-Identifier: GPL-2.0-or-later
//! The structured pipeline: a command as the source of `|>`, the description
//! files that say how to ask a program for JSON, the stages, and how records
//! are shown. See docs/decisions/0003-structured-pipeline.md.
//!
//! Everything a program writes is untrusted: records have a size limit, and
//! nothing reaches a terminal with control characters in it.

const std = @import("std");
const linux = std.os.linux;
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const source = @import("source.zig");
const json = @import("json.zig");
const value = @import("value.zig");
const builtins = @import("builtins.zig");
const exec = @import("exec.zig");
const seq = @import("seq.zig");
const jobs = @import("jobs.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Env = value.Env;
const Span = ast.Span;
const Error = value.Error;

/// Names that mean a stage directly after `|>`.
pub const stage_names = [_][]const u8{ "where", "first", "select", "sortBy", "map", "from", "to" };

pub fn isStage(name: []const u8) bool {
    for (stage_names) |s| if (std.mem.eql(u8, s, name)) return true;
    return false;
}

/// The hidden parameter of the function that `.field` makes.
pub const item_name = "\x00item";

/// Longest record or line taken from a program.
const record_max = 16 * 1024 * 1024;

// ------------------------------------------------------------- descriptions

pub const Description = struct {
    json_args: []const []const u8,
    at_end: bool,
    columns: ?[]const []const u8,
};

const Probe = struct { key: []const u8, ok: bool };
var probes: std.ArrayList(Probe) = .empty;
var warned: std.ArrayList([]const u8) = .empty;

fn envText(ip: *Interp, name: []const u8) []const u8 {
    const v = ip.env_map.get(name) orelse return "";
    return if (v == .str) v.str else "";
}

/// The user's data directory, then the system's. Only absolute paths: a
/// description adds arguments, so it must never come from the current directory.
fn dataDirs(ip: *Interp) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const home_data = envText(ip, "XDG_DATA_HOME");
    const home = envText(ip, "HOME");
    if (std.fs.path.isAbsolute(home_data)) {
        out.append(mem.gpa, home_data) catch @panic("out of memory");
    } else if (std.fs.path.isAbsolute(home)) {
        out.append(mem.gpa, mem.print("{s}/.local/share", .{home})) catch @panic("out of memory");
    }
    var system = envText(ip, "XDG_DATA_DIRS");
    if (system.len == 0) system = "/usr/local/share:/usr/share";
    var it = std.mem.splitScalar(u8, system, ':');
    while (it.next()) |d| {
        if (std.fs.path.isAbsolute(d)) out.append(mem.gpa, d) catch @panic("out of memory");
    }
    return out.items;
}

fn stringList(v: ?Value) ?[]const []const u8 {
    const a = v orelse return null;
    if (a != .array or a.array.items.items.len == 0) return null;
    const out = mem.gpa.alloc([]const u8, a.array.items.items.len) catch @panic("out of memory");
    for (a.array.items.items, out) |item, *o| {
        if (item != .str or std.mem.indexOfScalar(u8, item.str, 0) != null) return null;
        o.* = item.str;
    }
    return out;
}

/// Seconds and nanoseconds of the last change, as text for a cache key.
fn stamp(path: []const u8) []const u8 {
    const z = sys.dupeZ(mem.gpa, path) catch return "";
    var sx: linux.Statx = undefined;
    if (linux.errno(linux.statx(linux.AT.FDCWD, z.ptr, 0, .{ .MTIME = true, .SIZE = true }, &sx)) != .SUCCESS) return "";
    return mem.print("{d}.{d}.{d}", .{ sx.mtime.sec, sx.mtime.nsec, sx.size });
}

fn warn(file: []const u8, why: []const u8) void {
    for (warned.items) |w| if (std.mem.eql(u8, w, file)) return;
    warned.append(mem.gpa, file) catch return;
    var line: std.ArrayList(u8) = .empty;
    line.appendSlice(mem.gpa, "dksh: ignoring ") catch return;
    source.printable(&line, file, false);
    line.print(mem.gpa, ": {s}\n", .{why}) catch return;
    sys.write(2, line.items);
}

fn nap(ms: u32) void {
    const t: linux.timespec = .{ .sec = 0, .nsec = @as(isize, ms) * 1_000_000 };
    _ = linux.nanosleep(&t, null);
}

/// Wait up to `ms` for a child; true when it is gone, with its status.
fn reap(pid: sys.pid_t, ms: u32, status: *u8) bool {
    var waited: u32 = 0;
    while (true) {
        const r = sys.waitpid(pid, linux.W.NOHANG) catch return true;
        if (r.pid != 0) {
            status.* = sys.exitStatus(r.status);
            return true;
        }
        if (waited >= ms) return false;
        nap(2);
        waited += 2;
    }
}

/// What `path --help` prints, both streams; null when it could not be run.
fn helpText(ip: *Interp, path: []const u8) ?[]const u8 {
    const rc = linux.memfd_create("dksh-help", linux.MFD.CLOEXEC);
    if (linux.errno(rc) != .SUCCESS) return null;
    const out: sys.fd_t = @intCast(rc);
    defer sys.close(out);
    const z = sys.dupeZ(mem.gpa, path) catch return null;
    const argv = mem.gpa.alloc(?[*:0]const u8, 3) catch return null;
    argv[0] = z.ptr;
    argv[1] = "--help";
    argv[2] = null;
    const envp = exec.buildEnvp(ip);
    const pid = sys.fork() catch return null;
    if (pid == 0) {
        if (ip.interactive) jobs.resetSignals();
        const nul = sys.open(mem.gpa, "/dev/null", .{ .ACCMODE = .RDWR }, 0) catch sys.exit(127);
        sys.dup2(nul, 0) catch sys.exit(127);
        sys.dup2(out, 1) catch sys.exit(127);
        sys.dup2(out, 2) catch sys.exit(127);
        _ = sys.execve(z, @ptrCast(argv.ptr), envp);
        sys.exit(127);
    }
    var status: u8 = 0;
    if (!reap(pid, 3000, &status)) {
        _ = linux.kill(pid, .KILL);
        _ = sys.waitpid(pid, 0) catch {};
        return null;
    }
    _ = linux.lseek(out, 0, linux.SEEK.SET);
    const buf = mem.gpa.alloc(u8, 256 * 1024) catch return null;
    var n: usize = 0;
    while (n < buf.len) {
        const got = sys.read(out, buf[n..]) catch break;
        if (got == 0) break;
        n += got;
    }
    return buf[0..n];
}

/// The description for the program `path`, written as `word`, if one applies.
pub fn describe(ip: *Interp, word: []const u8, path: []const u8) ?Description {
    // A program named relative to the current directory gets no description.
    if (!std.fs.path.isAbsolute(path)) return null;
    if (std.mem.indexOfScalar(u8, word, '/') != null and !std.fs.path.isAbsolute(word)) return null;
    const name = std.fs.path.basename(word);
    for (dataDirs(ip)) |dir| {
        const file = mem.print("{s}/structured/{s}.json", .{ dir, name });
        if (sys.kindOf(mem.gpa, file) != .file) continue;
        const fd = sys.open(mem.gpa, file, .{ .CLOEXEC = true }, 0) catch continue;
        defer sys.close(fd);
        const buf = mem.gpa.alloc(u8, 64 * 1024) catch @panic("out of memory");
        var n: usize = 0;
        while (n < buf.len) {
            const got = sys.read(fd, buf[n..]) catch break;
            if (got == 0) break;
            n += got;
        }
        var failure: json.Failure = undefined;
        const doc = json.parse(buf[0..n], &failure) orelse {
            warn(file, "not valid JSON");
            continue;
        };
        if (doc != .map) {
            warn(file, "not a JSON object");
            continue;
        }
        const m = doc.map;
        const version = m.get("version") orelse Value.null_;
        if (version != .int or version.int != 1) {
            warn(file, "\"version\" is not 1");
            continue;
        }
        const command = m.get("command") orelse Value.null_;
        if (command != .str or !std.mem.eql(u8, command.str, name)) {
            warn(file, "\"command\" does not match the file name");
            continue;
        }
        const identify = stringList(m.get("identify")) orelse {
            warn(file, "\"identify\" must be a list of strings");
            continue;
        };
        const args = stringList(m.get("json_args")) orelse {
            // A command that only takes records has no JSON output.
            if (m.get("json_args") != null) warn(file, "\"json_args\" must be a list of strings");
            continue;
        };

        const key = mem.print("{s}\x00{s}\x00{s}\x00{s}", .{ path, stamp(path), file, stamp(file) });
        var ok: ?bool = null;
        for (probes.items) |p| {
            if (std.mem.eql(u8, p.key, key)) ok = p.ok;
        }
        if (ok == null) {
            const help = helpText(ip, path);
            var all = help != null;
            if (help) |text| for (identify) |want| {
                if (std.mem.indexOf(u8, text, want) == null) all = false;
            };
            probes.append(mem.gpa, .{ .key = key, .ok = all }) catch @panic("out of memory");
            ok = all;
        }
        if (!ok.?) continue; // describes another program of this name

        const at = m.get("json_args_at") orelse Value.null_;
        return .{
            .json_args = args,
            .at_end = at == .str and std.mem.eql(u8, at.str, "end"),
            .columns = stringList(m.get("columns")),
        };
    }
    return null;
}

// ------------------------------------------------------- a command's output

/// A command as the source of a chain. Nothing runs until the first item is
/// asked for.
pub const Proc = struct {
    list: *ast.CommandList,
    env: *Env,
    /// Items for the command's standard input (`x |> command prog`).
    input: ?Value,
    span: Span,

    running: ?exec.Spawned = null,
    buf: std.ArrayList(u8) = .empty,
    /// Start of the next item in `buf`.
    pos: usize = 0,
    eof: bool = false,
    /// Whether the JSON is one array, or values one after another.
    wrapper: enum { unknown, array, closed, stream } = .unknown,
    // Where the scan of an unfinished value has got to.
    scan: usize = 0,
    depth: usize = 0,
    in_string: bool = false,
    escaped: bool = false,

    pub fn columns(p: *const Proc) ?[]const []const u8 {
        const r = p.running orelse return null;
        const d = r.desc orelse return null;
        return d.columns;
    }
};

pub fn source_(list: *ast.CommandList, env: *Env, input: ?Value, span: Span) Value {
    const p = mem.gpa.create(Proc) catch @panic("out of memory");
    p.* = .{ .list = list, .env = env, .input = input, .span = span };
    return seq.fromProc(p);
}

/// Put the items fed to a program into a file in memory it can read from.
fn inputFile(ip: *Interp, input: Value, span: Span) Error!sys.fd_t {
    var text: std.ArrayList(u8) = .empty;
    if (input == .str) {
        text.appendSlice(mem.gpa, input.str) catch @panic("out of memory");
    } else {
        const items = try itemsOf(ip, input, span, "what is fed to a program");
        for (items.items.items) |item| {
            switch (item) {
                .str, .int, .float, .bool_, .datetime, .enum_value => {},
                else => return ip.raise(span, "a program is fed lines of text, not {s}; pick one field, as in `map(.name)`", .{item.typeName()}),
            }
            text.appendSlice(mem.gpa, value.toDisplayString(item)) catch @panic("out of memory");
            text.append(mem.gpa, '\n') catch @panic("out of memory");
        }
    }
    const rc = linux.memfd_create("dksh-input", linux.MFD.CLOEXEC);
    if (linux.errno(rc) != .SUCCESS) return ip.raise(span, "cannot feed the command: {s}", .{@tagName(linux.errno(rc))});
    const fd: sys.fd_t = @intCast(rc);
    sys.write(fd, text.items);
    _ = linux.lseek(fd, 0, linux.SEEK.SET);
    return fd;
}

fn start(ip: *Interp, p: *Proc) Error!void {
    const in: sys.fd_t = if (p.input) |v| try inputFile(ip, v, p.span) else -1;
    defer if (in >= 0) sys.close(in);
    p.running = try exec.spawnSource(ip, p.list, p.env, in);
}

/// Read more of the program's output.
fn fill(ip: *Interp, p: *Proc) Error!void {
    if (p.pos > 64 * 1024) {
        const left = p.buf.items.len - p.pos;
        std.mem.copyForwards(u8, p.buf.items[0..left], p.buf.items[p.pos..]);
        p.buf.shrinkRetainingCapacity(left);
        p.scan -|= p.pos;
        p.pos = 0;
    }
    if (p.buf.items.len - p.pos > record_max) {
        return ip.raise(p.span, "{s} wrote more than {d} MiB without ending a record", .{ programName(p), record_max >> 20 });
    }
    var chunk: [16 * 1024]u8 = undefined;
    const n = sys.read(p.running.?.fd, &chunk) catch return ip.raise(p.span, "cannot read from {s}: {s}", .{ programName(p), sys.errnoText() });
    if (n == 0) {
        p.eof = true;
    } else p.buf.appendSlice(mem.gpa, chunk[0..n]) catch @panic("out of memory");
}

fn programName(p: *const Proc) []const u8 {
    const r = p.running orelse return "the command";
    var line: std.ArrayList(u8) = .empty;
    source.printable(&line, r.name, false);
    return line.items;
}

fn nextLine(ip: *Interp, p: *Proc) Error!?Value {
    while (true) {
        p.scan = @max(p.scan, p.pos);
        if (std.mem.indexOfScalarPos(u8, p.buf.items, p.scan, '\n')) |end| {
            const line = mem.dupe(p.buf.items[p.pos..end]);
            p.pos = end + 1;
            p.scan = p.pos;
            return .{ .str = line };
        }
        p.scan = p.buf.items.len;
        if (p.eof) {
            if (p.pos == p.buf.items.len) return null;
            const line = mem.dupe(p.buf.items[p.pos..]);
            p.pos = p.buf.items.len;
            return .{ .str = line };
        }
        try fill(ip, p);
    }
}

/// The end of the JSON value starting at `pos`, or null when more is needed.
fn scanValue(p: *Proc) ?usize {
    const b = p.buf.items;
    const first = b[p.pos];
    if (first != '{' and first != '[' and first != '"') {
        var i = p.pos;
        while (i < b.len) : (i += 1) {
            switch (b[i]) {
                ' ', '\t', '\r', '\n', ',', ']', '}' => return @max(i, p.pos + 1),
                else => {},
            }
        }
        return if (p.eof) i else null;
    }
    var i = @max(p.scan, p.pos);
    while (i < b.len) : (i += 1) {
        const c = b[i];
        if (p.in_string) {
            if (p.escaped) {
                p.escaped = false;
            } else if (c == '\\') {
                p.escaped = true;
            } else if (c == '"') {
                p.in_string = false;
                if (p.depth == 0) return i + 1;
            }
        } else switch (c) {
            '"' => p.in_string = true,
            '{', '[' => p.depth += 1,
            '}', ']' => {
                if (p.depth <= 1) return i + 1;
                p.depth -= 1;
            },
            else => {},
        }
    }
    p.scan = i;
    return null;
}

fn badJson(ip: *Interp, p: *Proc, text: []const u8, why: []const u8) Error {
    var shown: std.ArrayList(u8) = .empty;
    if (text.len > 0) {
        shown.appendSlice(mem.gpa, ": ") catch @panic("out of memory");
        source.printable(&shown, text[0..@min(text.len, 60)], false);
    }
    return ip.raise(p.span, "{s} did not give JSON ({s}){s}", .{ programName(p), why, shown.items });
}

fn nextJson(ip: *Interp, p: *Proc) Error!?Value {
    while (true) {
        // Between values.
        if (p.depth == 0 and !p.in_string) {
            while (p.pos < p.buf.items.len) {
                switch (p.buf.items[p.pos]) {
                    ' ', '\t', '\r', '\n' => p.pos += 1,
                    ',' => if (p.wrapper == .array) {
                        p.pos += 1;
                    } else break,
                    else => break,
                }
            }
        }
        if (p.pos == p.buf.items.len) {
            if (!p.eof) {
                try fill(ip, p);
                continue;
            }
            if (p.wrapper == .array) {
                // A program that failed explains it better than we can.
                try finish(ip, p);
                return badJson(ip, p, "", "the array was cut off");
            }
            return null;
        }
        const c = p.buf.items[p.pos];
        switch (p.wrapper) {
            .unknown => if (c == '[') {
                p.wrapper = .array;
                p.pos += 1;
                continue;
            } else {
                p.wrapper = .stream;
            },
            .array => if (c == ']') {
                p.wrapper = .closed;
                p.pos += 1;
                continue;
            },
            .closed => return badJson(ip, p, p.buf.items[p.pos..], "text after the array"),
            .stream => {},
        }
        const end = scanValue(p) orelse {
            if (!p.eof) {
                try fill(ip, p);
                continue;
            }
            const rest = p.buf.items[p.pos..];
            try finish(ip, p);
            return badJson(ip, p, rest, "the output was cut off");
        };
        const text = mem.dupe(p.buf.items[p.pos..end]);
        p.pos = end;
        p.scan = end;
        p.depth = 0;
        p.in_string = false;
        p.escaped = false;
        var failure: json.Failure = undefined;
        return json.parse(text, &failure) orelse return badJson(ip, p, text, failure.message);
    }
}

pub fn next(ip: *Interp, p: *Proc) Error!?Value {
    if (p.running == null) try start(ip, p);
    const item = blk: {
        if (p.running.?.desc != null) break :blk nextJson(ip, p);
        break :blk nextLine(ip, p);
    } catch |e| {
        stop(p);
        return e;
    };
    if (item == null) try finish(ip, p);
    return item;
}

/// The output has ended: wait, and fail if the command did.
fn finish(ip: *Interp, p: *Proc) Error!void {
    const r = &p.running.?;
    if (r.fd < 0) return;
    sys.close(r.fd);
    r.fd = -1;
    const codes = mem.gpa.alloc(u8, r.pids.len) catch @panic("out of memory");
    var status: u8 = 0;
    var failed: usize = r.pids.len - 1;
    for (r.pids, 0..) |pid, i| {
        codes[i] = 0;
        const w = sys.waitpid(pid, 0) catch continue;
        codes[i] = sys.exitStatus(w.status);
        if (codes[i] == 141 and i + 1 < r.pids.len) continue;
        if (codes[i] != 0) {
            status = codes[i];
            failed = i;
        }
    }
    if (r.pids.len > 1) ip.pipe_status = codes;
    ip.last_status = status;
    if (status != 0 and ip.errexit) return exec.raiseSource(ip, r.*, failed, status);
}

/// The consumer stopped early: close the pipe and make sure the command ends.
pub fn stop(p: *Proc) void {
    const r = if (p.running) |*r| r else return;
    if (r.fd < 0) return;
    sys.close(r.fd);
    r.fd = -1;
    var status: u8 = 0;
    for (r.pids) |pid| {
        // As `| head` would; then firmer, for one that is not writing.
        if (reap(pid, 0, &status)) continue;
        _ = linux.kill(pid, .PIPE);
        if (reap(pid, 100, &status)) continue;
        _ = linux.kill(pid, .TERM);
        if (reap(pid, 1000, &status)) continue;
        _ = linux.kill(pid, .KILL);
        _ = sys.waitpid(pid, 0) catch {};
    }
}

// ------------------------------------------------------------------- stages

fn isTotal(v: Value) bool {
    if (v != .map) return false;
    const t = v.map.get("total") orelse return false;
    return t == .bool_ and t.bool_;
}

/// All items of an array or sequence.
fn itemsOf(ip: *Interp, v: Value, span: Span, what: []const u8) Error!*value.Array {
    return switch (v) {
        .array => |a| a,
        .seq => |q| (try seq.collect(ip, q, span)).array,
        else => ip.raise(span, "{s} must be a list or a sequence, got {s}", .{ what, v.typeName() }),
    };
}

fn needCall(ip: *Interp, f: Value, span: Span) Error!void {
    switch (f) {
        .func, .native, .bound, .class => {},
        else => return ip.raise(span, "expected a function or `.field`, got {s}", .{f.typeName()}),
    }
}

/// The name in a `.name` argument, or in a string.
fn fieldName(ip: *Interp, v: Value, span: Span) Error![]const u8 {
    if (v == .str) return v.str;
    if (v == .func) {
        const d = v.func.decl;
        if (d.params.len == 1 and std.mem.eql(u8, d.params[0].name, item_name)) {
            if (d.body[0].kind.return_) |e| {
                if (e.kind == .member and e.kind.member.obj.kind == .ident and std.mem.eql(u8, e.kind.member.obj.kind.ident, item_name)) return e.kind.member.name;
            }
        }
    }
    return ip.raise(span, "select takes field names: `.name` or \"name\"", .{});
}

pub fn pick(ip: *Interp, names: []const []const u8, item: Value, span: Span) Error!Value {
    if (item != .map and item != .object) return ip.raise(span, "select needs records, got {s}", .{item.typeName()});
    const out = Value.newMap();
    for (names) |n| {
        const v = if (item == .map) item.map.get(n) orelse Value.null_ else item.object.fields.get(n) orelse Value.null_;
        out.put(n, v);
    }
    return .{ .map = out };
}

fn arrayWith(columns: ?[]const []const u8) *value.Array {
    const a = Value.newArray();
    a.columns = columns;
    return a;
}

fn push(a: *value.Array, v: Value) void {
    a.items.append(mem.gpa, v) catch @panic("out of memory");
}

const Key = struct { item: Value, keys: []const Value };

fn order(ip: *Interp, a: Key, b: Key, span: Span) Error!i64 {
    for (a.keys, b.keys) |x, y| {
        // Missing values go last.
        if (x == .null_ or y == .null_) {
            if (x == .null_ and y == .null_) continue;
            return if (x == .null_) 1 else -1;
        }
        const c = try builtins.compare(ip, x, y, null, span);
        if (c != 0) return c;
    }
    return 0;
}

/// A stable merge sort: the comparison can fail.
fn sortKeys(ip: *Interp, items: []Key, tmp: []Key, span: Span) Error!void {
    if (items.len < 2) return;
    const mid = items.len / 2;
    try sortKeys(ip, items[0..mid], tmp[0..mid], span);
    try sortKeys(ip, items[mid..], tmp[mid..], span);
    var i: usize = 0;
    var j: usize = mid;
    var k: usize = 0;
    while (i < mid and j < items.len) : (k += 1) {
        if ((try order(ip, items[j], items[i], span)) < 0) {
            tmp[k] = items[j];
            j += 1;
        } else {
            tmp[k] = items[i];
            i += 1;
        }
    }
    while (i < mid) : (i += 1) {
        tmp[k] = items[i];
        k += 1;
    }
    while (j < items.len) : (j += 1) {
        tmp[k] = items[j];
        k += 1;
    }
    @memcpy(items, tmp[0..items.len]);
}

fn sortBy(ip: *Interp, input: Value, by: []const Value, span: Span) Error!Value {
    for (by) |f| {
        if (f != .str) try needCall(ip, f, span);
    }
    const in = try itemsOf(ip, input, span, "what sortBy takes");
    var rows: std.ArrayList(Key) = .empty;
    var totals: std.ArrayList(Value) = .empty;
    for (in.items.items) |item| {
        if (isTotal(item)) {
            totals.append(mem.gpa, item) catch @panic("out of memory");
            continue;
        }
        const keys = mem.gpa.alloc(Value, by.len) catch @panic("out of memory");
        for (by, keys) |f, *key| {
            if (f == .str) {
                if (item != .map and item != .object) return ip.raise(span, "sortBy(\"{s}\") needs records, got {s}", .{ f.str, item.typeName() });
                key.* = if (item == .map) item.map.get(f.str) orelse Value.null_ else item.object.fields.get(f.str) orelse Value.null_;
            } else key.* = try ip.callValue(f, &.{item}, span);
        }
        rows.append(mem.gpa, .{ .item = item, .keys = keys }) catch @panic("out of memory");
    }
    const tmp = mem.gpa.alloc(Key, rows.items.len) catch @panic("out of memory");
    try sortKeys(ip, rows.items, tmp, span);
    const out = arrayWith(in.columns);
    for (rows.items) |r| push(out, r.item);
    for (totals.items) |t| push(out, t);
    return .{ .array = out };
}

fn parseJson(ip: *Interp, input: Value, span: Span) Error!Value {
    var text: []const u8 = undefined;
    if (input == .str) {
        text = input.str;
    } else {
        const lines = try itemsOf(ip, input, span, "what from takes");
        var all: std.ArrayList(u8) = .empty;
        for (lines.items.items, 0..) |line, i| {
            if (line != .str) return ip.raise(span, "from(\"json\") needs text, got {s}", .{line.typeName()});
            if (i > 0) all.append(mem.gpa, '\n') catch @panic("out of memory");
            all.appendSlice(mem.gpa, line.str) catch @panic("out of memory");
        }
        text = all.items;
    }
    var failure: json.Failure = undefined;
    return json.parse(text, &failure) orelse ip.raise(span, "from(\"json\"): {s} at byte {d}", .{ failure.message, failure.offset });
}

fn formatName(ip: *Interp, name: []const u8, args: []const Value, span: Span) Error!void {
    if (args.len != 1 or args[0] != .str) return ip.raise(span, "{s} takes a format, as in {s}(\"json\")", .{ name, name });
    if (!std.mem.eql(u8, args[0].str, "json")) return ip.raise(span, "{s} knows only \"json\" so far", .{name});
}

/// `input |> name(args)`.
pub fn stage(ip: *Interp, name: []const u8, input: Value, args: []const Value, span: Span) Error!Value {
    if (std.mem.eql(u8, name, "from")) {
        try formatName(ip, name, args, span);
        return parseJson(ip, input, span);
    }
    if (std.mem.eql(u8, name, "to")) {
        try formatName(ip, name, args, span);
        const v = if (input == .seq) try seq.collect(ip, input.seq, span) else input;
        var out: std.ArrayList(u8) = .empty;
        if (json.stringify(&out, v, 0, 0)) |bad| return ip.raise(span, "{s} has no JSON form", .{bad});
        return .{ .str = out.items };
    }
    if (std.mem.eql(u8, name, "sortBy")) {
        if (args.len == 0) return ip.raise(span, "sortBy needs a field, as in sortBy(.name)", .{});
        return sortBy(ip, input, args, span);
    }
    if (std.mem.eql(u8, name, "select")) {
        if (args.len == 0) return ip.raise(span, "select needs field names, as in select(.name)", .{});
        const names = mem.gpa.alloc([]const u8, args.len) catch @panic("out of memory");
        for (args, names) |a, *n| n.* = try fieldName(ip, a, span);
        switch (input) {
            .map, .object => return pick(ip, names, input, span),
            .seq => |q| return seq.select(ip, q, names, span),
            else => {
                const in = try itemsOf(ip, input, span, "what select takes");
                const out = arrayWith(names);
                for (in.items.items) |item| push(out, try pick(ip, names, item, span));
                return .{ .array = out };
            },
        }
    }
    if (std.mem.eql(u8, name, "first")) {
        if (args.len > 1 or (args.len == 1 and (args[0] != .int or args[0].int < 0))) return ip.raise(span, "first takes nothing, or how many", .{});
        if (args.len == 0) {
            if (input == .seq) {
                const q = input.seq;
                try seq.begin(ip, q, span);
                const item = seq.next(ip, q, span) catch |e| {
                    try seq.close(ip, q, span);
                    return e;
                };
                try seq.close(ip, q, span);
                return item orelse .null_;
            }
            const in = try itemsOf(ip, input, span, "what first takes");
            return if (in.items.items.len > 0) in.items.items[0] else .null_;
        }
        const n: usize = @intCast(args[0].int);
        if (input == .seq) return seq.first(ip, input.seq, n, span);
        const in = try itemsOf(ip, input, span, "what first takes");
        const out = arrayWith(in.columns);
        for (in.items.items[0..@min(n, in.items.items.len)]) |item| push(out, item);
        return .{ .array = out };
    }
    // where and map take one function.
    if (args.len != 1) return ip.raise(span, "{s} takes one function", .{name});
    try needCall(ip, args[0], span);
    const where = std.mem.eql(u8, name, "where");
    if (input == .seq) {
        return seq.layer(ip, if (where) .where else .map, input.seq, args[0], span);
    }
    const in = try itemsOf(ip, input, span, if (where) "what where takes" else "what map takes");
    const out = arrayWith(if (where) in.columns else null);
    for (in.items.items) |item| {
        if (where) {
            if (isTotal(item)) continue;
            if (try keep(ip, args[0], item, span)) push(out, item);
        } else push(out, try ip.callValue(args[0], &.{item}, span));
    }
    return .{ .array = out };
}

/// Does `where` keep this item?
pub fn keep(ip: *Interp, f: Value, item: Value, span: Span) Error!bool {
    const r = try ip.callValue(f, &.{item}, span);
    if (r != .bool_) return ip.raise(span, "where needs true or false, got {s}", .{r.typeName()});
    return r.bool_;
}

pub fn skipsTotals(item: Value) bool {
    return isTotal(item);
}

// ------------------------------------------------------------------ display

/// One value inside a record, safe for a terminal.
fn cell(line: *std.ArrayList(u8), v: Value) void {
    switch (v) {
        .null_ => line.append(mem.gpa, '-') catch {},
        .str => |s| source.printable(line, s, false),
        .map, .array => {
            var text: std.ArrayList(u8) = .empty;
            if (json.stringify(&text, v, 0, 0) != null) {
                text.clearRetainingCapacity();
                value.display(&text, v, false);
            }
            source.printable(line, text.items, false);
        },
        else => source.printable(line, value.toDisplayString(v), false),
    }
}

fn hidden(key: []const u8) bool {
    return std.mem.endsWith(u8, key, "_bytes");
}

fn record(line: *std.ArrayList(u8), m: *value.Map, columns: ?[]const []const u8) void {
    var any = false;
    if (columns) |names| {
        for (names) |n| {
            const v = m.get(n) orelse continue;
            if (any) line.appendSlice(mem.gpa, "  ") catch {};
            source.printable(line, n, false);
            line.appendSlice(mem.gpa, ": ") catch {};
            cell(line, v);
            any = true;
        }
    }
    if (any) {
        if (isTotal(.{ .map = m })) line.appendSlice(mem.gpa, "  (total)") catch {};
        return;
    }
    var it = m.m.iterator();
    while (it.next()) |e| {
        if (hidden(e.key_ptr.*)) continue;
        if (any) line.appendSlice(mem.gpa, "  ") catch {};
        source.printable(line, e.key_ptr.*, false);
        line.appendSlice(mem.gpa, ": ") catch {};
        cell(line, e.value_ptr.*);
        any = true;
    }
}

/// One item of a list. To a terminal it is made readable and safe; anywhere
/// else records are JSON lines and text is passed on unchanged.
fn showItem(ip: *Interp, v: Value, columns: ?[]const []const u8, tty: bool, span: Span) Error!void {
    var line: std.ArrayList(u8) = .empty;
    if (tty) {
        switch (v) {
            .map => |m| record(&line, m, columns),
            else => cell(&line, v),
        }
    } else switch (v) {
        .map, .array, .null_ => if (json.stringify(&line, v, 0, 0)) |bad| return ip.raise(span, "cannot write {s}", .{bad}),
        else => line.appendSlice(mem.gpa, value.toDisplayString(v)) catch {},
    }
    line.append(mem.gpa, '\n') catch {};
    sys.write(1, line.items);
}

/// The result of a chain written as a statement.
pub fn show(ip: *Interp, v: Value, span: Span) Error!void {
    const tty = sys.isatty(1);
    switch (v) {
        .null_ => {},
        .seq => |q| {
            try seq.begin(ip, q, span);
            while (true) {
                const item = seq.next(ip, q, span) catch |e| {
                    try seq.close(ip, q, span);
                    return e;
                };
                showItem(ip, item orelse break, seq.columnsOf(q), tty, span) catch |e| {
                    try seq.close(ip, q, span);
                    return e;
                };
            }
            try seq.close(ip, q, span);
        },
        .array => |a| for (a.items.items) |item| try showItem(ip, item, a.columns, tty, span),
        .map => |m| if (tty) {
            var it = m.m.iterator();
            while (it.next()) |e| {
                if (hidden(e.key_ptr.*)) continue;
                var line: std.ArrayList(u8) = .empty;
                source.printable(&line, e.key_ptr.*, false);
                line.appendSlice(mem.gpa, ": ") catch {};
                cell(&line, e.value_ptr.*);
                line.append(mem.gpa, '\n') catch {};
                sys.write(1, line.items);
            }
        } else try showItem(ip, v, null, false, span),
        else => try showItem(ip, v, null, tty, span),
    }
}

test "the end of a value is found across reads" {
    var p: Proc = .{ .list = undefined, .env = undefined, .input = null, .span = .{} };
    p.buf.appendSlice(mem.gpa, "{\"a\":\"}\\\"") catch unreachable;
    try std.testing.expectEqual(@as(?usize, null), scanValue(&p));
    p.buf.appendSlice(mem.gpa, "]\",\"b\":[1,{}]} 5") catch unreachable;
    const end = scanValue(&p).?;
    try std.testing.expectEqualStrings("{\"a\":\"}\\\"]\",\"b\":[1,{}]}", p.buf.items[0..end]);
}
