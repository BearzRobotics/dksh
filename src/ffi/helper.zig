// SPDX-License-Identifier: GPL-2.0-or-later
//! dksh-ffi: the helper that calls C libraries for dksh.
//!
//! dksh itself links no libc and cannot load a shared library. This program is
//! linked to the C library and libffi, is started by dksh when a script first
//! uses `ffi`, and does what dksh asks over a socket pair: open a library, find a
//! function, call it, and read and write memory. If a C library crashes, only
//! this process dies.
//!
//! Wire format: a 4-byte little-endian length, then a JSON object. Every
//! request is answered with one reply `{"ok": true, ...}` or `{"ok": false,
//! "error": "..."}`. The conversation is in docs/ffi.md.

const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");
const build_options = @import("build_options");

const gpa = std.heap.c_allocator;

var libs: std.ArrayList(?*anyopaque) = .empty;
var syms: std.ArrayList(?*anyopaque) = .empty;

fn readAll(fd: c_int, buf: []u8) bool {
    var got: usize = 0;
    while (got < buf.len) {
        const n = c.read(fd, buf[got..].ptr, buf.len - got);
        if (n <= 0) return false;
        got += @intCast(n);
    }
    return true;
}

fn writeAll(fd: c_int, data: []const u8) bool {
    var put: usize = 0;
    while (put < data.len) {
        const n = c.write(fd, data[put..].ptr, data.len - put);
        if (n <= 0) return false;
        put += @intCast(n);
    }
    return true;
}

fn reply(fd: c_int, body: []const u8) bool {
    var len: [4]u8 = undefined;
    std.mem.writeInt(u32, &len, @intCast(body.len), .little);
    return writeAll(fd, &len) and writeAll(fd, body);
}

fn jsonString(out: *std.ArrayList(u8), s: []const u8) void {
    out.append(gpa, '"') catch return;
    for (s) |ch| switch (ch) {
        '"' => out.appendSlice(gpa, "\\\"") catch return,
        '\\' => out.appendSlice(gpa, "\\\\") catch return,
        '\n' => out.appendSlice(gpa, "\\n") catch return,
        '\r' => out.appendSlice(gpa, "\\r") catch return,
        '\t' => out.appendSlice(gpa, "\\t") catch return,
        0...8, 11, 12, 14...31 => out.print(gpa, "\\u{x:0>4}", .{ch}) catch return,
        else => out.append(gpa, ch) catch return,
    };
    out.append(gpa, '"') catch return;
}

fn fail(fd: c_int, comptime fmt: []const u8, args: anytype) bool {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    const msg = std.fmt.allocPrint(gpa, fmt, args) catch return false;
    defer gpa.free(msg);
    out.appendSlice(gpa, "{\"ok\":false,\"error\":") catch return false;
    jsonString(&out, msg);
    out.append(gpa, '}') catch return false;
    return reply(fd, out.items);
}

/// A pointer from a request as an address: not negative, and not in the first page, which no object is in
/// (a null or a small number is a mistake in the script, and would kill this process with a signal).
fn address(p: i64) ?usize {
    const a = std.math.cast(usize, p) orelse return null;
    return if (a < 4096) null else a;
}

fn okInt(fd: c_int, key: []const u8, v: i64) bool {
    const text = std.fmt.allocPrint(gpa, "{{\"ok\":true,\"{s}\":{d}}}", .{ key, v }) catch return false;
    defer gpa.free(text);
    return reply(fd, text);
}

const Kind = enum { void, i8, u8, i16, u16, i32, u32, i64, u64, f32, f64, ptr, cstr };

fn kindOf(name: []const u8) ?Kind {
    return std.meta.stringToEnum(Kind, name);
}

fn ffiType(k: Kind) *c.ffi_type {
    return switch (k) {
        .void => &c.ffi_type_void,
        .i8 => &c.ffi_type_sint8,
        .u8 => &c.ffi_type_uint8,
        .i16 => &c.ffi_type_sint16,
        .u16 => &c.ffi_type_uint16,
        .i32 => &c.ffi_type_sint32,
        .u32 => &c.ffi_type_uint32,
        .i64 => &c.ffi_type_sint64,
        .u64 => &c.ffi_type_uint64,
        .f32 => &c.ffi_type_float,
        .f64 => &c.ffi_type_double,
        .ptr, .cstr => &c.ffi_type_pointer,
    };
}

/// Whether `x` passes through an integer type without losing bits. Both readings
/// of the bits are accepted (-1 as a u32, 0xFFFFFFFF as an i32), as scripts use
/// them for masks; only a value that would be cut short is refused.
fn fits(k: Kind, x: i64) bool {
    const bits: u6 = switch (k) {
        .i8, .u8 => 8,
        .i16, .u16 => 16,
        .i32, .u32 => 32,
        else => return true,
    };
    return x >= -(@as(i64, 1) << (bits - 1)) and x < (@as(i64, 1) << bits);
}

fn asInt(v: std.json.Value) ?i64 {
    return switch (v) {
        .integer => |i| i,
        .float => |f| @intFromFloat(f),
        .bool => |b| @intFromBool(b),
        .null => 0,
        else => null,
    };
}

fn asFloat(v: std.json.Value) ?f64 {
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => null,
    };
}

fn field(obj: std.json.ObjectMap, key: []const u8) ?std.json.Value {
    return obj.get(key);
}

fn zdupe(s: []const u8) ![:0]u8 {
    const buf = try gpa.allocSentinel(u8, s.len, 0);
    @memcpy(buf, s);
    return buf;
}

fn hexDigit(n: u8) u8 {
    return "0123456789abcdef"[n];
}

fn handle(fd: c_int, obj: std.json.ObjectMap) bool {
    const op = if (field(obj, "op")) |o| (if (o == .string) o.string else "") else "";
    if (std.mem.eql(u8, op, "hello")) return reply(fd, "{\"ok\":true,\"implementation\":\"dksh-ffi\",\"protocol\":1,\"version\":\"" ++ build_options.version ++ "\"}");
    if (std.mem.eql(u8, op, "open")) {
        const path = if (field(obj, "path")) |p| (if (p == .string) p.string else "") else "";
        const z = zdupe(path) catch return fail(fd, "out of memory", .{});
        defer gpa.free(z);
        const h = c.dlopen(if (path.len == 0) null else z.ptr, c.RTLD_NOW);
        if (h == null) return fail(fd, "{s}", .{std.mem.span(c.dlerror())});
        libs.append(gpa, h) catch return fail(fd, "out of memory", .{});
        return okInt(fd, "lib", @intCast(libs.items.len - 1));
    }
    if (std.mem.eql(u8, op, "sym")) {
        const lib = asInt(field(obj, "lib") orelse .null) orelse -1;
        const name = if (field(obj, "name")) |p| (if (p == .string) p.string else "") else "";
        if (lib < 0 or lib >= libs.items.len) return fail(fd, "no such library", .{});
        const z = zdupe(name) catch return fail(fd, "out of memory", .{});
        defer gpa.free(z);
        _ = c.dlerror();
        const s = c.dlsym(libs.items[@intCast(lib)], z.ptr);
        if (s == null) return fail(fd, "no function `{s}` in that library", .{name});
        syms.append(gpa, s) catch return fail(fd, "out of memory", .{});
        return okInt(fd, "sym", @intCast(syms.items.len - 1));
    }
    if (std.mem.eql(u8, op, "alloc")) {
        const n = asInt(field(obj, "size") orelse .null) orelse -1;
        if (n < 0 or n > (1 << 30)) return fail(fd, "alloc takes a size up to 1 GiB", .{});
        const p = c.calloc(1, @intCast(@max(n, 1)));
        if (p == null) return fail(fd, "out of memory", .{});
        return okInt(fd, "ptr", @intCast(@intFromPtr(p)));
    }
    if (std.mem.eql(u8, op, "free")) {
        const p = asInt(field(obj, "ptr") orelse .null) orelse 0;
        if (p == 0) return reply(fd, "{\"ok\":true}"); // free(NULL) does nothing
        const addr = address(p) orelse return fail(fd, "free takes a pointer that alloc gave", .{});
        c.free(@ptrFromInt(addr));
        return reply(fd, "{\"ok\":true}");
    }
    if (std.mem.eql(u8, op, "read")) {
        const p = asInt(field(obj, "ptr") orelse .null) orelse 0;
        const n = asInt(field(obj, "size") orelse .null) orelse -1;
        const addr = address(p) orelse return fail(fd, "read takes a pointer and a size up to 64 MiB", .{});
        if (n < 0 or n > (1 << 26)) return fail(fd, "read takes a pointer and a size up to 64 MiB", .{});
        const src: [*]const u8 = @ptrFromInt(addr);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(gpa);
        out.appendSlice(gpa, "{\"ok\":true,\"hex\":\"") catch return fail(fd, "out of memory", .{});
        for (src[0..@intCast(n)]) |b| {
            out.append(gpa, hexDigit(b >> 4)) catch return false;
            out.append(gpa, hexDigit(b & 15)) catch return false;
        }
        out.appendSlice(gpa, "\"}") catch return false;
        return reply(fd, out.items);
    }
    if (std.mem.eql(u8, op, "write")) {
        const p = asInt(field(obj, "ptr") orelse .null) orelse 0;
        const hex = if (field(obj, "hex")) |h| (if (h == .string) h.string else "") else "";
        const addr = address(p) orelse return fail(fd, "write takes a pointer and bytes", .{});
        if (hex.len % 2 != 0) return fail(fd, "write takes a pointer and bytes", .{});
        const dst: [*]u8 = @ptrFromInt(addr);
        var i: usize = 0;
        while (i < hex.len) : (i += 2) {
            dst[i / 2] = std.fmt.parseInt(u8, hex[i .. i + 2], 16) catch return fail(fd, "bad hex", .{});
        }
        return reply(fd, "{\"ok\":true}");
    }
    if (std.mem.eql(u8, op, "call")) return call(fd, obj);
    return fail(fd, "unknown request `{s}`", .{op});
}

fn call(fd: c_int, obj: std.json.ObjectMap) bool {
    const sym = asInt(field(obj, "sym") orelse .null) orelse -1;
    if (sym < 0 or sym >= syms.items.len) return fail(fd, "no such function", .{});
    const ret_name = if (field(obj, "ret")) |r| (if (r == .string) r.string else "void") else "void";
    const ret = kindOf(ret_name) orelse return fail(fd, "unknown return type `{s}`", .{ret_name});
    const types = (field(obj, "args") orelse return fail(fd, "call needs args", .{}));
    const values = (field(obj, "values") orelse return fail(fd, "call needs values", .{}));
    if (types != .array or values != .array or types.array.items.len != values.array.items.len) return fail(fd, "the values do not match the argument types", .{});
    const n = types.array.items.len;
    if (n > 32) return fail(fd, "at most 32 arguments", .{});
    var kinds: [32]Kind = undefined;
    var ffi_types: [32]?*c.ffi_type = undefined;
    var slots: [32]u64 = undefined;
    var ptrs: [32]?*anyopaque = undefined;
    var temps: [32]?[*]u8 = @splat(null);
    defer for (temps) |t| if (t) |p| c.free(p);
    for (0..n) |i| {
        const tn = types.array.items[i];
        if (tn != .string) return fail(fd, "argument types are names", .{});
        const k = kindOf(tn.string) orelse return fail(fd, "unknown argument type `{s}`", .{tn.string});
        if (k == .void) return fail(fd, "an argument cannot be void", .{});
        kinds[i] = k;
        ffi_types[i] = ffiType(k);
        const v = values.array.items[i];
        slots[i] = 0;
        switch (k) {
            .f64 => {
                const f = asFloat(v) orelse return fail(fd, "argument {d} must be a number", .{i + 1});
                @as(*f64, @ptrCast(&slots[i])).* = f;
            },
            .f32 => {
                const f = asFloat(v) orelse return fail(fd, "argument {d} must be a number", .{i + 1});
                @as(*f32, @ptrCast(&slots[i])).* = @floatCast(f);
            },
            .cstr => {
                if (v == .null) {
                    slots[i] = 0;
                } else {
                    if (v != .string) return fail(fd, "argument {d} must be a string", .{i + 1});
                    const mem = c.malloc(v.string.len + 1) orelse return fail(fd, "out of memory", .{});
                    const dst: [*]u8 = @ptrCast(mem);
                    @memcpy(dst[0..v.string.len], v.string);
                    dst[v.string.len] = 0;
                    temps[i] = dst;
                    slots[i] = @intFromPtr(dst);
                }
            },
            else => {
                const x = asInt(v) orelse return fail(fd, "argument {d} must be an integer", .{i + 1});
                if (!fits(k, x)) return fail(fd, "argument {d}: {d} does not fit in {s}", .{ i + 1, x, tn.string });
                slots[i] = @bitCast(x);
            },
        }
        ptrs[i] = &slots[i];
    }
    // A small integer is passed in its own width by libffi; the slot is little endian,
    // so the low bytes are the value on the machines this runs on.
    var cif: c.ffi_cif = undefined;
    const fixed = asInt(field(obj, "fixed") orelse .null);
    const status = if (fixed) |nf|
        c.ffi_prep_cif_var(&cif, c.FFI_DEFAULT_ABI, @intCast(nf), @intCast(n), ffiType(ret), @ptrCast(&ffi_types))
    else
        c.ffi_prep_cif(&cif, c.FFI_DEFAULT_ABI, @intCast(n), ffiType(ret), @ptrCast(&ffi_types));
    if (status != c.FFI_OK) return fail(fd, "cannot prepare that call", .{});
    var result: [2]u64 = .{ 0, 0 };
    std.c._errno().* = 0; // the thread's errno, on every system
    c.ffi_call(&cif, @ptrCast(syms.items[@intCast(sym)]), &result, @ptrCast(&ptrs));
    const err: c_int = std.c._errno().*;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    out.print(gpa, "{{\"ok\":true,\"errno\":{d},\"value\":", .{err}) catch return false;
    switch (ret) {
        .void => out.appendSlice(gpa, "null") catch return false,
        .i8 => out.print(gpa, "{d}", .{@as(i8, @truncate(@as(i64, @bitCast(result[0]))))}) catch return false,
        .u8 => out.print(gpa, "{d}", .{@as(u8, @truncate(result[0]))}) catch return false,
        .i16 => out.print(gpa, "{d}", .{@as(i16, @truncate(@as(i64, @bitCast(result[0]))))}) catch return false,
        .u16 => out.print(gpa, "{d}", .{@as(u16, @truncate(result[0]))}) catch return false,
        .i32 => out.print(gpa, "{d}", .{@as(i32, @truncate(@as(i64, @bitCast(result[0]))))}) catch return false,
        .u32 => out.print(gpa, "{d}", .{@as(u32, @truncate(result[0]))}) catch return false,
        .i64 => out.print(gpa, "{d}", .{@as(i64, @bitCast(result[0]))}) catch return false,
        .u64 => out.print(gpa, "{d}", .{@as(i64, @bitCast(result[0]))}) catch return false,
        .f32 => out.print(gpa, "{d}", .{@as(f32, @bitCast(@as(u32, @truncate(result[0]))))}) catch return false,
        .f64 => out.print(gpa, "{d}", .{@as(f64, @bitCast(result[0]))}) catch return false,
        .ptr => out.print(gpa, "{d}", .{@as(i64, @bitCast(result[0]))}) catch return false,
        .cstr => {
            if (result[0] == 0) {
                out.appendSlice(gpa, "null") catch return false;
            } else {
                const p: [*:0]const u8 = @ptrFromInt(@as(usize, @intCast(result[0])));
                const s = std.mem.span(p);
                if (!std.unicode.utf8ValidateSlice(s)) return fail(fd, "the function returned text that is not UTF-8; take it as `ptr` and read the bytes", .{});
                jsonString(&out, s);
            }
        },
    }
    out.append(gpa, '}') catch return false;
    return reply(fd, out.items);
}

const about = "dksh-ffi " ++ build_options.version ++ " (protocol 1): the helper that calls C libraries for dksh.\n" ++
    \\
    \\This program is not run by hand. dksh starts it the first time a script uses
    \\`ffi`, and talks to it over a socket on file descriptor 3.
    \\
    \\To use it, write a dksh script:
    \\
    \\    var m = ffi.open("libm.so.6")
    \\    var pow = ffi.fn(m, "pow", "f64", ["f64", "f64"])
    \\    print("${pow(2, 10)}\n")
    \\
    \\Where to read more:
    \\    docs/ffi.md          how ffi works, pointers, views, crashes, installing this helper
    \\    help ffi             in dksh, the functions with examples
    \\    man dksh-language    the "C libraries" section
    \\
    \\Options: -h, --help (this text), -V, --version.
    \\
;

fn say(fd: c_int, text: []const u8) void {
    _ = writeAll(fd, text);
}

/// True when file descriptor 3 is a socket, as dksh makes it. Anything else means a person ran this by hand.
fn hasSocket() bool {
    if (builtin.os.tag == .linux) {
        // Not through the C library's `struct stat`: musl's is opaque to translate-c.
        const linux = std.os.linux;
        var sx: linux.Statx = undefined;
        if (linux.errno(linux.statx(3, "", linux.AT.EMPTY_PATH, .{ .TYPE = true }, &sx)) != .SUCCESS) return false;
        return sx.mode & linux.S.IFMT == linux.S.IFSOCK;
    }
    var st: c.struct_stat = undefined;
    if (c.fstat(3, &st) != 0) return false;
    return (st.st_mode & c.S_IFMT) == c.S_IFSOCK;
}

pub fn main(init: std.process.Init.Minimal) u8 {
    for (init.args.vector[1..]) |arg| {
        const a = std.mem.span(arg);
        if (std.mem.eql(u8, a, "-h") or std.mem.eql(u8, a, "--help") or std.mem.eql(u8, a, "help")) {
            say(1, about);
            return 0;
        }
        if (std.mem.eql(u8, a, "-V") or std.mem.eql(u8, a, "--version")) {
            say(1, "dksh-ffi " ++ build_options.version ++ " (protocol 1)\n");
            return 0;
        }
        say(2, "dksh-ffi: unknown option `");
        say(2, a);
        say(2, "`; try --help\n");
        return 2;
    }
    if (!hasSocket()) {
        say(2, about);
        say(2, "dksh-ffi: there is no dksh on file descriptor 3, so there is nothing to do. Run a dksh script that uses `ffi` instead.\n");
        return 2;
    }
    // The socket is file descriptor 3, given by dksh.
    const fd: c_int = 3;
    while (true) {
        var len_buf: [4]u8 = undefined;
        if (!readAll(fd, &len_buf)) return 0; // dksh went away
        const len = std.mem.readInt(u32, &len_buf, .little);
        if (len > (64 << 20)) return 1;
        const body = gpa.alloc(u8, len) catch return 1;
        defer gpa.free(body);
        if (!readAll(fd, body)) return 0;
        const parsed = std.json.parseFromSlice(std.json.Value, gpa, body, .{}) catch {
            if (!fail(fd, "not valid JSON", .{})) return 1;
            continue;
        };
        defer parsed.deinit();
        if (parsed.value != .object) {
            if (!fail(fd, "a request is an object", .{})) return 1;
            continue;
        }
        if (!handle(fd, parsed.value.object)) return 1;
    }
}
