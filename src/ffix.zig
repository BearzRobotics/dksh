// SPDX-License-Identifier: GPL-2.0-or-later
//! The `ffi` group: call functions of C libraries.
//!
//! dksh links no C library and cannot load one, so the calls are made by a
//! helper program, `dksh-ffi` (src/ffi/helper.zig), started on first use and
//! talked to over a socket pair. docs/ffi.md says why. Here: the protocol, and
//! the functions a script sees.

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const value = @import("value.zig");
const sys = @import("sys.zig");
const json = @import("json.zig");
const exec = @import("exec.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;

var sock: ?sys.fd_t = null;
var helper_pid: sys.pid_t = 0;
var last_errno: i64 = 0;

fn candidates(ip: *Interp) []const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    if (ip.env_map.get("DKSH_FFI")) |v| if (v == .str and v.str.len > 0) list.append(mem.gpa, v.str) catch {};
    const me = sys.selfPath(mem.gpa);
    if (std.fs.path.dirname(me)) |dir| list.append(mem.gpa, mem.print("{s}/dksh-ffi", .{dir})) catch {};
    for ([_][]const u8{ "/usr/libexec/dksh/dksh-ffi", "/usr/lib/dksh/dksh-ffi", "/usr/local/libexec/dksh/dksh-ffi", "/usr/bin/dksh-ffi", "/usr/local/bin/dksh-ffi" }) |p| list.append(mem.gpa, p) catch {};
    return list.items;
}

fn start(ip: *Interp, span: Span) Error!sys.fd_t {
    if (sock) |s| return s;
    var found: ?[]const u8 = null;
    for (candidates(ip)) |p| {
        if (sys.kindOf(mem.gpa, p) == .file) {
            found = p;
            break;
        }
    }
    const path = found orelse return ip.raiseTip("build it with `zig build` (without -Dffi=false) and install it beside dksh, or set DKSH_FFI to its path", span, "ffi needs the helper program dksh-ffi, and it is not installed", .{});
    const pair = sys.socketpair() catch return ip.raise(span, "ffi: cannot make a socket pair: {s}", .{sys.errnoText()});
    const pid = sys.fork() catch return ip.raise(span, "ffi: cannot start the helper: {s}", .{sys.errnoText()});
    if (pid == 0) {
        sys.close(pair[0]);
        if (pair[1] != 3) {
            sys.dup2(pair[1], 3) catch sys.exit(126);
        } else sys.setInheritable(3);
        // dup2 clears close-on-exec on the copy; a stray 3 that was the socket itself needs it cleared.
        const z = sys.dupeZ(mem.gpa, path) catch sys.exit(126);
        const argv = [_:null]?[*:0]const u8{ z.ptr, null };
        _ = sys.execve(z, &argv, exec.buildEnvp(ip));
        sys.exit(127);
    }
    sys.close(pair[1]);
    sock = pair[0];
    helper_pid = pid;
    const r = try ask(ip, "{\"op\":\"hello\"}", span);
    _ = r;
    return pair[0];
}

fn stop() void {
    if (sock) |s| sys.close(s);
    sock = null;
    if (helper_pid != 0) {
        _ = sys.waitpid(helper_pid, 0) catch {};
        helper_pid = 0;
    }
}

fn readExact(fd: sys.fd_t, buf: []u8) bool {
    var got: usize = 0;
    while (got < buf.len) {
        const n = sys.read(fd, buf[got..]) catch return false;
        if (n == 0) return false;
        got += n;
    }
    return true;
}

/// Send one request and read its reply, as a map. An error reply is raised.
fn ask(ip: *Interp, text: []const u8, span: Span) Error!*value.Map {
    const fd = sock orelse return ip.raise(span, "ffi: the helper is not running", .{});
    var len: [4]u8 = undefined;
    std.mem.writeInt(u32, &len, @intCast(text.len), .little);
    sys.write(fd, &len);
    sys.write(fd, text);
    if (!readExact(fd, &len)) return helperDied(ip, span);
    const n = std.mem.readInt(u32, &len, .little);
    if (n > (128 << 20)) return helperDied(ip, span);
    const body = mem.gpa.alloc(u8, n) catch @panic("out of memory");
    if (!readExact(fd, body)) return helperDied(ip, span);
    var failure: json.Failure = undefined;
    const v = json.parse(body, &failure) orelse return ip.raise(span, "ffi: the helper sent something that is not JSON", .{});
    if (v != .map) return ip.raise(span, "ffi: the helper sent something that is not a record", .{});
    const ok = v.map.get("ok") orelse .null_;
    if (ok != .bool_ or !ok.bool_) {
        const msg = v.map.get("error") orelse Value{ .str = "unknown error" };
        return ip.raise(span, "ffi: {s}", .{value.toDisplayString(msg)});
    }
    return v.map;
}

fn helperDied(ip: *Interp, span: Span) Error {
    var status: []const u8 = "";
    if (helper_pid != 0) {
        if (sys.waitpid(helper_pid, 0)) |r| {
            const code = sys.exitStatus(r.status);
            status = mem.print(" (status {d}{s})", .{ code, if (code > 128) ", a signal: the C library crashed" else if (code == 127 or code == 126) ", it could not be run: it must be built for this system's C library (see -Dffi-target in docs/ffi.md)" else "" });
        } else |_| {}
        helper_pid = 0;
    }
    if (sock) |s| sys.close(s);
    sock = null;
    return ip.raise(span, "ffi: the helper program stopped{s}; the next call starts it again, but its libraries and memory are gone", .{status});
}

fn send(ip: *Interp, fields: Value, span: Span) Error!*value.Map {
    _ = try start(ip, span);
    var out: std.ArrayList(u8) = .empty;
    if (json.stringify(&out, fields, 0, 0)) |bad| return ip.raise(span, "ffi: cannot send a {s}", .{bad});
    return ask(ip, out.items, span);
}

fn request(ip: *Interp, op: []const u8, pairs: []const [2][]const u8, extra: []const struct { []const u8, Value }, span: Span) Error!*value.Map {
    const m = Value.newMap();
    m.put("op", .{ .str = op });
    for (pairs) |p| m.put(p[0], .{ .str = p[1] });
    for (extra) |e| m.put(e[0], e[1]);
    return send(ip, .{ .map = m }, span);
}

fn needStr(ip: *Interp, v: Value, who: []const u8, what: []const u8, span: Span) Error![]const u8 {
    if (v != .str) return ip.raise(span, "{s}: {s} must be a string, got {s}", .{ who, what, v.typeName() });
    return v.str;
}

fn needInt(ip: *Interp, v: Value, who: []const u8, what: []const u8, span: Span) Error!i64 {
    if (v != .int) return ip.raise(span, "{s}: {s} must be an int, got {s}", .{ who, what, v.typeName() });
    return v.int;
}

/// `ffi.open(path)`: load a library. "" is the program itself and what it
/// already loaded (libc). Gives a library to hand to `ffi.fn`.
pub fn open(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], "ffi.open", "the path", span);
    const r = try request(ip, "open", &.{.{ "path", path }}, &.{}, span);
    return r.get("lib") orelse .null_;
}

const types = [_][]const u8{ "void", "i8", "u8", "i16", "u16", "i32", "u32", "i64", "u64", "f32", "f64", "ptr", "cstr" };

fn checkType(ip: *Interp, name: Value, who: []const u8, allow_void: bool, span: Span) Error!void {
    if (name != .str) return ip.raise(span, "{s}: a type is a name such as \"i32\", got {s}", .{ who, name.typeName() });
    for (types) |t| {
        if (std.mem.eql(u8, t, name.str) and (allow_void or !std.mem.eql(u8, t, "void"))) return;
    }
    return ip.raise(span, "{s}: no type `{s}`; the types are void (for a result), i8 u8 i16 u16 i32 u32 i64 u64 f32 f64 ptr cstr", .{ who, name.str });
}

/// `ffi.fn(lib, "name", "ret", ["arg", ...], {fixed: n})`: a function of the library, to call like
/// any other. `fixed` marks a variadic function: how many arguments are the named ones.
pub fn fnOf(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .int) return ip.raise(span, "ffi.fn: the first argument is a library from ffi.open, got {s}", .{args[0].typeName()});
    const name = try needStr(ip, args[1], "ffi.fn", "the name", span);
    try checkType(ip, args[2], "ffi.fn", true, span);
    const arg_types: Value = if (args.len > 3) args[3] else .{ .array = Value.newArray() };
    if (arg_types != .array) return ip.raise(span, "ffi.fn: the argument types are a list, got {s}", .{arg_types.typeName()});
    for (arg_types.array.items.items) |t| try checkType(ip, t, "ffi.fn", false, span);
    const r = try request(ip, "sym", &.{.{ "name", name }}, &.{.{ "lib", args[0] }}, span);
    const rec = Value.newMap();
    rec.put("sym", r.get("sym") orelse .null_);
    rec.put("name", .{ .str = name });
    rec.put("ret", args[2]);
    rec.put("args", arg_types);
    if (args.len > 4) {
        if (args[4] != .map) return ip.raise(span, "ffi.fn: the options are a record such as {{fixed: 1}}", .{});
        rec.put("fixed", args[4].map.get("fixed") orelse .null_);
    }
    const n = mem.gpa.create(value.Native) catch @panic("out of memory");
    n.* = .{ .name = mem.print("ffi.{s}", .{name}), .min_args = 1, .max_args = 255, .call = callFn };
    const b = mem.gpa.create(value.Bound) catch @panic("out of memory");
    b.* = .{ .recv = .{ .map = rec }, .native = n };
    return .{ .bound = b };
}

fn callFn(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const rec = args[0].map;
    const want = rec.get("args").?.array.items.items.len;
    const given = args[1..];
    if (given.len != want) return ip.raise(span, "{s}() takes {d} argument(s), got {d}", .{ rec.get("name").?.str, want, given.len });
    const values = Value.newArray();
    for (given) |g| values.items.append(mem.gpa, g) catch @panic("out of memory");
    const m = Value.newMap();
    m.put("op", .{ .str = "call" });
    m.put("sym", rec.get("sym").?);
    m.put("ret", rec.get("ret").?);
    m.put("args", rec.get("args").?);
    m.put("values", .{ .array = values });
    if (rec.get("fixed")) |f| if (f != .null_) m.put("fixed", f);
    const r = try send(ip, .{ .map = m }, span);
    last_errno = if (r.get("errno")) |e| (if (e == .int) e.int else 0) else 0;
    const v = r.get("value") orelse .null_;
    // The helper writes 1024.0 as 1024; a function that returns a float gives a float.
    const ret = rec.get("ret").?.str;
    if (v == .int and (std.mem.eql(u8, ret, "f64") or std.mem.eql(u8, ret, "f32"))) return .{ .float = @floatFromInt(v.int) };
    return v;
}

/// `ffi.errno()`: the C `errno` after the last call.
pub fn errnoOf(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = ip;
    _ = args;
    _ = span;
    return .{ .int = last_errno };
}

/// `ffi.alloc(n)`: n zeroed bytes in the helper; the address, to pass as `ptr`.
pub fn alloc(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const n = try needInt(ip, args[0], "ffi.alloc", "the size", span);
    const r = try request(ip, "alloc", &.{}, &.{.{ "size", .{ .int = n } }}, span);
    return r.get("ptr") orelse .null_;
}

pub fn free(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const p = try needInt(ip, args[0], "ffi.free", "the pointer", span);
    _ = try request(ip, "free", &.{}, &.{.{ "ptr", .{ .int = p } }}, span);
    return .null_;
}

/// `ffi.read(ptr, n)`: n bytes at an address, as a byte string.
pub fn read(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const p = try needInt(ip, args[0], "ffi.read", "the pointer", span);
    const n = try needInt(ip, args[1], "ffi.read", "the size", span);
    const r = try request(ip, "read", &.{}, &.{ .{ "ptr", .{ .int = p } }, .{ "size", .{ .int = n } } }, span);
    const hex = (r.get("hex") orelse Value{ .str = "" }).str;
    const out = mem.gpa.alloc(u8, hex.len / 2) catch @panic("out of memory");
    _ = std.fmt.hexToBytes(out, hex) catch return ip.raise(span, "ffi.read: the helper sent bad hex", .{});
    return .{ .str = out };
}

/// `ffi.write(ptr, bytes)`: bytes at an address.
pub fn write(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const p = try needInt(ip, args[0], "ffi.write", "the pointer", span);
    const data = try needStr(ip, args[1], "ffi.write", "the bytes", span);
    var hex: std.ArrayList(u8) = .empty;
    for (data) |b| hex.print(mem.gpa, "{x:0>2}", .{b}) catch @panic("out of memory");
    _ = try request(ip, "write", &.{.{ "hex", hex.items }}, &.{.{ "ptr", .{ .int = p } }}, span);
    return .null_;
}

/// `ffi.close()`: stop the helper. Its libraries and memory go with it.
pub fn close(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = ip;
    _ = args;
    _ = span;
    stop();
    return .null_;
}

pub const natives = [_]value.Native{
    .{ .name = "ffi.open", .call = open, .min_args = 1, .max_args = 1 },
    .{ .name = "ffi.fn", .call = fnOf, .min_args = 3, .max_args = 5 },
    .{ .name = "ffi.errno", .call = errnoOf, .min_args = 0, .max_args = 0 },
    .{ .name = "ffi.alloc", .call = alloc, .min_args = 1, .max_args = 1 },
    .{ .name = "ffi.free", .call = free, .min_args = 1, .max_args = 1 },
    .{ .name = "ffi.read", .call = read, .min_args = 2, .max_args = 2 },
    .{ .name = "ffi.write", .call = write, .min_args = 2, .max_args = 2 },
    .{ .name = "ffi.close", .call = close, .min_args = 0, .max_args = 0 },
};
