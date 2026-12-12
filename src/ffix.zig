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
const bytesx = @import("bytesx.zig");
const builtins = @import("builtins.zig");

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;

var sock: ?sys.fd_t = null;
var helper_pid: sys.pid_t = 0;
var last_errno: i64 = 0;
/// Where the helper came from, for the messages.
var helper_path: []const u8 = "";
/// Counts the helper programs started. A library, a function or a pointer remembers the one it
/// came from, and is refused in any other: the new helper has none of what the old one held.
var session: u32 = 0;
/// The helper stopped on its own. Nothing starts it again until the script says it knows: `ffi.close()`.
var stopped_alone = false;

/// What dksh and `dksh-ffi` say to each other. An exact match is needed; it moves only when a
/// message changes, not with a release of either.
const protocol: i64 = 1;

/// The structs a script gets: written in dksh, declared when the shell starts, found as `ffi.Pointer`
/// and `ffi.Library`. `generation` is the session the value belongs to.
pub const prelude =
    \\struct Pointer {
    \\    address: int = 0
    \\    generation: int = 0
    \\    fn offset(n) { return Pointer(address: self.address + n, generation: self.generation) }
    \\    fn read(size) { return ffi.read(self, size) }
    \\    fn write(data) { ffi.write(self, data) }
    \\    fn toString() { return "Pointer(0x${self.address:x})" }
    \\}
    \\struct Library {
    \\    handle: int = 0
    \\    generation: int = 0
    \\    path: string = ""
    \\}
;
pub var pointer_class: ?*value.Class = null;
pub var library_class: ?*value.Class = null;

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
    if (stopped_alone) return ip.raiseTip("call `ffi.close()`, then open the libraries and make the functions again", span, "ffi: the helper program stopped earlier, and everything it held (libraries, functions, memory) is gone", .{});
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
    helper_path = path;
    const r = ask(ip, "{\"op\":\"hello\"}", span) catch |e| {
        abandon();
        return e;
    };
    const theirs = r.get("protocol") orelse .null_;
    if (theirs != .int) {
        abandon();
        return ip.raiseTip("is it the dksh-ffi that came with this dksh?", span, "ffi: {s} did not answer like dksh-ffi (it gave no protocol number)", .{path});
    }
    if (theirs.int != protocol) {
        abandon();
        return ip.raiseTip("install the dksh-ffi that belongs to this dksh, or the dksh that belongs to it", span, "ffi: {s} speaks protocol {d}, and this dksh needs protocol {d}", .{ path, theirs.int, protocol });
    }
    session += 1;
    return pair[0];
}

/// Give up a helper that did not pass the handshake: it may not stop by itself, so it is made to.
fn abandon() void {
    if (sock) |s| sys.close(s);
    sock = null;
    if (helper_pid != 0) {
        _ = @import("os.zig").linux.kill(helper_pid, .KILL);
        _ = sys.waitpid(helper_pid, 0) catch {};
        helper_pid = 0;
    }
}

fn stop() void {
    stopped_alone = false;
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
    stopped_alone = true;
    return ip.raiseTip("call `ffi.close()`, then open the libraries again; the call that was running may have done part of its work, so it is not repeated for you", span, "ffi: the helper program stopped{s}; its libraries, functions and memory are gone", .{status});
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

/// Refuse what belongs to a session of the helper that is over.
fn checkSession(ip: *Interp, generation_of: Value, what: []const u8, span: Span) Error!void {
    if (generation_of != .int or generation_of.int != session or sock == null) {
        return ip.raiseTip("it was made before the helper program stopped or was closed; make it again", span, "ffi: this {s} is from an earlier session of the helper program", .{what});
    }
}

fn isClass(v: Value, class: ?*value.Class) bool {
    return v == .object and class != null and v.object.class == class.?;
}

fn newStruct(class: *value.Class, names: []const []const u8, values: []const Value) Value {
    const o = mem.gpa.create(value.Object) catch @panic("out of memory");
    o.* = .{ .class = class };
    for (names, values) |n, v| o.fields.put(mem.gpa, n, v) catch @panic("out of memory");
    return .{ .object = o };
}

/// A pointer from the helper: `null` for 0, else a `Pointer` of this session.
fn makePointer(ip: *Interp, address: Value, span: Span) Error!Value {
    if (address != .int) return ip.raise(span, "ffi: the helper sent an address that is not a number", .{});
    if (address.int == 0) return .null_;
    if (address.int < 0) return ip.raise(span, "ffi: the helper sent an address that dksh cannot hold", .{});
    return newStruct(pointer_class.?, &.{ "address", "generation" }, &.{ address, .{ .int = session } });
}

/// The address of a `Pointer` (or 0 for `null`), once it is known to belong to this session.
fn addressOf(ip: *Interp, v: Value, who: []const u8, what: []const u8, span: Span) Error!i64 {
    if (v == .null_) return 0;
    if (!isClass(v, pointer_class)) return ip.raise(span, "{s}: {s} must be a Pointer (from ffi.alloc, or a function that returns ptr) or null, got {s}", .{ who, what, v.typeName() });
    try checkSession(ip, v.object.fields.get("generation").?, "pointer", span);
    const a = v.object.fields.get("address").?;
    if (a != .int or a.int < 0) return ip.raise(span, "{s}: {s} has no usable address", .{ who, what });
    return a.int;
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
/// already loaded (libc). Gives an `ffi.Library` to hand to `ffi.fn`.
pub fn open(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const path = try needStr(ip, args[0], "ffi.open", "the path", span);
    const r = try request(ip, "open", &.{.{ "path", path }}, &.{}, span);
    return newStruct(library_class.?, &.{ "handle", "generation", "path" }, &.{ r.get("lib") orelse .null_, .{ .int = session }, .{ .str = path } });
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
    if (!isClass(args[0], library_class)) return ip.raise(span, "ffi.fn: the first argument is a library from ffi.open, got {s}", .{args[0].typeName()});
    try checkSession(ip, args[0].object.fields.get("generation").?, "library", span);
    const name = try needStr(ip, args[1], "ffi.fn", "the name", span);
    try checkType(ip, args[2], "ffi.fn", true, span);
    const arg_types: Value = if (args.len > 3) args[3] else .{ .array = Value.newArray() };
    if (arg_types != .array) return ip.raise(span, "ffi.fn: the argument types are a list, got {s}", .{arg_types.typeName()});
    for (arg_types.array.items.items) |t| try checkType(ip, t, "ffi.fn", false, span);
    const r = try request(ip, "sym", &.{.{ "name", name }}, &.{.{ "lib", args[0].object.fields.get("handle").? }}, span);
    const rec = Value.newMap();
    rec.put("sym", r.get("sym") orelse .null_);
    rec.put("session", .{ .int = session });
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
    try checkSession(ip, rec.get("session").?, "function", span);
    const types_of = rec.get("args").?.array.items.items;
    const values = Value.newArray();
    for (given, types_of, 0..) |g, t, i| {
        if (std.mem.eql(u8, t.str, "ptr")) {
            const who = mem.print("{s}", .{rec.get("name").?.str});
            const what = mem.print("argument {d}", .{i + 1});
            values.items.append(mem.gpa, .{ .int = try addressOf(ip, g, who, what, span) }) catch @panic("out of memory");
        } else values.items.append(mem.gpa, g) catch @panic("out of memory");
    }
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
    if (std.mem.eql(u8, ret, "ptr")) return makePointer(ip, v, span);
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

/// `ffi.alloc(n)`: n zeroed bytes in the helper; a `Pointer` to them.
pub fn alloc(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const n = try needInt(ip, args[0], "ffi.alloc", "the size", span);
    const r = try request(ip, "alloc", &.{}, &.{.{ "size", .{ .int = n } }}, span);
    return makePointer(ip, r.get("ptr") orelse .null_, span);
}

/// `ffi.free(p)`: give the memory back. `null` is allowed, as in C.
pub fn free(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const p = try addressOf(ip, args[0], "ffi.free", "the pointer", span);
    if (p == 0) return .null_;
    _ = try request(ip, "free", &.{}, &.{.{ "ptr", .{ .int = p } }}, span);
    return .null_;
}

fn readRaw(ip: *Interp, address: i64, n: i64, who: []const u8, span: Span) Error![]const u8 {
    if (address == 0) return ip.raise(span, "{s}: the pointer is null", .{who});
    const r = try request(ip, "read", &.{}, &.{ .{ "ptr", .{ .int = address } }, .{ "size", .{ .int = n } } }, span);
    const hex = (r.get("hex") orelse Value{ .str = "" }).str;
    const out = mem.gpa.alloc(u8, hex.len / 2) catch @panic("out of memory");
    _ = std.fmt.hexToBytes(out, hex) catch return ip.raise(span, "{s}: the helper sent bad hex", .{who});
    return out;
}

fn writeRaw(ip: *Interp, address: i64, data: []const u8, who: []const u8, span: Span) Error!void {
    if (address == 0) return ip.raise(span, "{s}: the pointer is null", .{who});
    var hex: std.ArrayList(u8) = .empty;
    for (data) |b| hex.print(mem.gpa, "{x:0>2}", .{b}) catch @panic("out of memory");
    _ = try request(ip, "write", &.{.{ "hex", hex.items }}, &.{.{ "ptr", .{ .int = address } }}, span);
}

/// `ffi.read(p, n)`: n bytes at a pointer, as a byte string.
pub fn read(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const p = try addressOf(ip, args[0], "ffi.read", "the pointer", span);
    const n = try needInt(ip, args[1], "ffi.read", "the size", span);
    return .{ .str = try readRaw(ip, p, n, "ffi.read", span) };
}

/// `ffi.write(p, bytes)`: bytes at a pointer.
pub fn write(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const p = try addressOf(ip, args[0], "ffi.write", "the pointer", span);
    const data = try needStr(ip, args[1], "ffi.write", "the bytes", span);
    try writeRaw(ip, p, data, "ffi.write", span);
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

// ------------------------------------------------------------------ views

fn bytesFn(name: []const u8) Value {
    return builtins.findGroup("bytes").?.members.get(name).?;
}

/// `Struct.at(pointer, layout)`: a struct whose fields stay in C memory. The layout is the one of
/// `bytes.unpack`, and gives one value for each field; nothing is read until a field is.
pub fn structAt(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const cls = args[0].class;
    const who = mem.print("{s}.at", .{cls.name});
    const address = try addressOf(ip, args[1], who, "the pointer", span);
    if (address == 0) return ip.raise(span, "{s}: the pointer is null", .{who});
    const text = mem.dupe(try needStr(ip, args[2], who, "the layout", span));
    const l = try bytesx.parseLayout(ip, who, text, span);
    const endian: u8 = if (l.big) '>' else '<';
    var fields: std.ArrayList(value.ViewField) = .empty;
    var offset: usize = 0;
    for (l.items.items) |it| {
        switch (it.code) {
            'x' => offset += it.count,
            's', 'z' => {
                fields.append(mem.gpa, .{ .offset = offset, .size = it.count, .format = mem.print("{c}{d}{c}", .{ endian, it.count, it.code }) }) catch @panic("out of memory");
                offset += it.count;
            },
            else => {
                const w = bytesx.width(it.code);
                for (0..it.count) |_| {
                    fields.append(mem.gpa, .{ .offset = offset, .size = w, .format = mem.print("{c}{c}", .{ endian, it.code }) }) catch @panic("out of memory");
                    offset += w;
                }
            },
        }
    }
    if (fields.items.len != cls.fields.len) {
        return ip.raise(span, "{s}: the layout gives {d} value(s), the struct has {d} field(s)", .{ who, fields.items.len, cls.fields.len });
    }
    const vw = mem.gpa.create(value.View) catch @panic("out of memory");
    vw.* = .{ .address = @intCast(address), .generation = session, .layout = text, .size = offset, .fields = fields.items };
    const o = mem.gpa.create(value.Object) catch @panic("out of memory");
    o.* = .{ .class = cls, .view = vw };
    return .{ .object = o };
}

fn viewRead(ip: *Interp, vw: *const value.View, i: usize, span: Span) Error!Value {
    try checkSession(ip, .{ .int = vw.generation }, "view", span);
    const f = vw.fields[i];
    const data = try readRaw(ip, @intCast(vw.address + f.offset), @intCast(f.size), "view", span);
    const list = try ip.callValue(bytesFn("unpack"), &.{ .{ .str = f.format }, .{ .str = data } }, span);
    return list.array.items.items[0];
}

fn viewNative(name: []const u8, call: value.NativeFn, args: u8, o: *value.Object) Value {
    const n = mem.gpa.create(value.Native) catch @panic("out of memory");
    n.* = .{ .name = name, .min_args = args, .max_args = args, .call = call };
    const b = mem.gpa.create(value.Bound) catch @panic("out of memory");
    b.* = .{ .recv = .{ .object = o }, .native = n };
    return .{ .bound = b };
}

/// A member of a view: a field, read where it lies, or `read`, `write`, `pointer`. Null when the
/// name is neither (a method of the struct, or a mistake: the caller says which).
pub fn viewMember(ip: *Interp, o: *value.Object, vw: *const value.View, name: []const u8, span: Span) Error!?Value {
    for (o.class.fields, 0..) |f, i| {
        if (std.mem.eql(u8, f.name, name)) return try viewRead(ip, vw, i, span);
    }
    if (std.mem.eql(u8, name, "read")) return viewNative("view.read", viewReadAll, 1, o);
    if (std.mem.eql(u8, name, "write")) return viewNative("view.write", viewWriteAll, 2, o);
    if (std.mem.eql(u8, name, "pointer")) return viewNative("view.pointer", viewPointer, 1, o);
    return null;
}

/// `view.field = v`: write that field where it lies. False when `name` is not a field.
pub fn viewStore(ip: *Interp, o: *value.Object, vw: *const value.View, name: []const u8, v: Value, span: Span) Error!bool {
    for (o.class.fields, 0..) |f, i| {
        if (!std.mem.eql(u8, f.name, name)) continue;
        try checkSession(ip, .{ .int = vw.generation }, "view", span);
        const checked = try ip.checkField(o.class, f, v, span);
        const items = Value.newArray();
        items.items.append(mem.gpa, checked) catch @panic("out of memory");
        const packed_bytes = try ip.callValue(bytesFn("pack"), &.{ .{ .str = vw.fields[i].format }, .{ .array = items } }, span);
        try writeRaw(ip, @intCast(vw.address + vw.fields[i].offset), packed_bytes.str, "view", span);
        return true;
    }
    return false;
}

/// `view.read()`: all the fields, copied into a struct of their own (one message, whatever the size).
fn viewReadAll(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const o = args[0].object;
    const vw = o.view.?;
    try checkSession(ip, .{ .int = vw.generation }, "view", span);
    const data = try readRaw(ip, @intCast(vw.address), @intCast(vw.size), "view.read", span);
    const list = try ip.callValue(bytesFn("unpack"), &.{ .{ .str = vw.layout }, .{ .str = data } }, span);
    return ip.instantiateStruct(o.class, list.array.items.items, &.{}, span);
}

/// `view.write(s)`: all the fields from a struct of the same kind (one message, whatever the size).
fn viewWriteAll(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const o = args[0].object;
    const vw = o.view.?;
    try checkSession(ip, .{ .int = vw.generation }, "view", span);
    const s = args[1];
    if (s != .object or s.object.class != o.class or s.object.view != null) {
        return ip.raise(span, "view.write: needs a {s} value that is not a view (a view's own `read()` gives one), got {s}", .{ o.class.name, s.typeName() });
    }
    const values = Value.newArray();
    for (s.object.fields.values()) |fv| values.items.append(mem.gpa, fv) catch @panic("out of memory");
    const data = try ip.callValue(bytesFn("pack"), &.{ .{ .str = vw.layout }, .{ .array = values } }, span);
    try writeRaw(ip, @intCast(vw.address), data.str, "view.write", span);
    return .null_;
}

/// `view.pointer()`: where the struct lies.
fn viewPointer(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const vw = args[0].object.view.?;
    try checkSession(ip, .{ .int = vw.generation }, "view", span);
    return makePointer(ip, .{ .int = @intCast(vw.address) }, span);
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
