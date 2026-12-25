// SPDX-License-Identifier: GPL-2.0-or-later
//! The `base64` and `url` groups, and more checksums for `hash`: sha1, sha512,
//! md5 and crc32 of a string or of a file. (md5 and sha1 are for comparing with
//! a number someone published; they are not for security.)

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const value = @import("value.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;

fn native(comptime name: []const u8, comptime min: u8, comptime max: u8, comptime f: value.NativeFn) value.Native {
    return .{ .name = name, .call = f, .min_args = min, .max_args = max };
}

pub const base64_natives = [_]value.Native{
    native("base64.encode", 1, 2, b64encode),
    native("base64.decode", 1, 1, b64decode),
};

pub const url_natives = [_]value.Native{
    native("url.encode", 1, 1, urlEncode),
    native("url.decode", 1, 1, urlDecode),
};

pub const hash_natives = [_]value.Native{
    native("hash.sha1", 1, 1, algo(std.crypto.hash.Sha1, "hash.sha1", false)),
    native("hash.sha1File", 1, 1, algo(std.crypto.hash.Sha1, "hash.sha1File", true)),
    native("hash.sha512", 1, 1, algo(std.crypto.hash.sha2.Sha512, "hash.sha512", false)),
    native("hash.sha512File", 1, 1, algo(std.crypto.hash.sha2.Sha512, "hash.sha512File", true)),
    native("hash.md5", 1, 1, algo(std.crypto.hash.Md5, "hash.md5", false)),
    native("hash.md5File", 1, 1, algo(std.crypto.hash.Md5, "hash.md5File", true)),
    native("hash.crc32", 1, 1, algo(std.hash.Crc32, "hash.crc32", false)),
    native("hash.crc32File", 1, 1, algo(std.hash.Crc32, "hash.crc32File", true)),
};

fn needStr(ip: *Interp, v: Value, span: Span, who: []const u8) Error![]const u8 {
    if (v != .str) return ip.raise(span, "{s}: needs a string, got {s}", .{ who, v.typeName() });
    return v.str;
}

// ------------------------------------------------------------------- base64

/// `base64.encode(s, {url: false, pad: true})`.
fn b64encode(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "base64.encode");
    var url = false;
    var pad = true;
    if (args.len > 1) {
        if (args[1] != .map) return ip.raise(span, "base64.encode: the options are {{url, pad}}", .{});
        var it = args[1].map.m.iterator();
        while (it.next()) |e| {
            const k = e.key_ptr.*;
            if (!std.mem.eql(u8, k, "url") and !std.mem.eql(u8, k, "pad")) return ip.raise(span, "base64.encode: unknown option {s}; the options are url and pad", .{k});
            if (e.value_ptr.* != .bool_) return ip.raise(span, "base64.encode: {s} is true or false", .{k});
        }
        if (args[1].map.get("url")) |v| url = v.bool_;
        if (args[1].map.get("pad")) |v| pad = v.bool_;
    }
    const codec = if (url) (if (pad) std.base64.url_safe else std.base64.url_safe_no_pad) else (if (pad) std.base64.standard else std.base64.standard_no_pad);
    const out = mem.gpa.alloc(u8, codec.Encoder.calcSize(s.len)) catch @panic("out of memory");
    return .{ .str = codec.Encoder.encode(out, s) };
}

/// `base64.decode(text)`: either alphabet, padding or none, blanks ignored.
fn b64decode(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "base64.decode");
    var clean: std.ArrayList(u8) = .empty;
    defer clean.deinit(mem.gpa);
    for (s) |c| switch (c) {
        ' ', '\n', '\r', '\t' => {},
        '-' => clean.append(mem.gpa, '+') catch @panic("out of memory"),
        '_' => clean.append(mem.gpa, '/') catch @panic("out of memory"),
        '=' => {},
        else => clean.append(mem.gpa, c) catch @panic("out of memory"),
    };
    const codec = std.base64.standard_no_pad;
    const size = codec.Decoder.calcSizeForSlice(clean.items) catch return ip.raise(span, "base64.decode: not valid base64", .{});
    const out = mem.gpa.alloc(u8, size) catch @panic("out of memory");
    codec.Decoder.decode(out, clean.items) catch return ip.raise(span, "base64.decode: not valid base64", .{});
    return .{ .str = out };
}

// ---------------------------------------------------------------------- url

fn unreserved(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.' or c == '~';
}

/// `url.encode(s)`: everything but letters, digits and `-_.~` as %XX.
fn urlEncode(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "url.encode");
    var out: std.ArrayList(u8) = .empty;
    for (s) |c| {
        if (unreserved(c)) {
            out.append(mem.gpa, c) catch @panic("out of memory");
        } else out.appendSlice(mem.gpa, &.{ '%', "0123456789ABCDEF"[c >> 4], "0123456789ABCDEF"[c & 15] }) catch @panic("out of memory");
    }
    return .{ .str = out.toOwnedSlice(mem.gpa) catch @panic("out of memory") };
}

/// `url.decode(s)`: %XX back to bytes. A `+` stays a plus.
fn urlDecode(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const s = try needStr(ip, args[0], span, "url.decode");
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] != '%') {
            out.append(mem.gpa, s[i]) catch @panic("out of memory");
            continue;
        }
        if (i + 2 >= s.len + 0 and i + 2 > s.len - 1 + 0 and i + 3 > s.len) return ip.raise(span, "url.decode: a % needs two hex digits", .{});
        const hi = std.fmt.charToDigit(s[i + 1], 16) catch return ip.raise(span, "url.decode: a % needs two hex digits", .{});
        const lo = std.fmt.charToDigit(s[i + 2], 16) catch return ip.raise(span, "url.decode: a % needs two hex digits", .{});
        out.append(mem.gpa, hi << 4 | lo) catch @panic("out of memory");
        i += 2;
    }
    return .{ .str = out.toOwnedSlice(mem.gpa) catch @panic("out of memory") };
}

// --------------------------------------------------------------------- hash

fn hexOf(bytes: []const u8) Value {
    const out = mem.gpa.alloc(u8, bytes.len * 2) catch @panic("out of memory");
    for (bytes, 0..) |c, k| {
        out[2 * k] = "0123456789abcdef"[c >> 4];
        out[2 * k + 1] = "0123456789abcdef"[c & 15];
    }
    return .{ .str = out };
}

fn algo(comptime H: type, comptime who: []const u8, comptime file: bool) value.NativeFn {
    const impl = struct {
        fn digest(h: *H) Value {
            if (H == std.hash.Crc32) {
                var b: [4]u8 = undefined;
                std.mem.writeInt(u32, &b, h.final(), .big);
                return hexOf(&b);
            }
            var d: [H.digest_length]u8 = undefined;
            h.final(&d);
            return hexOf(&d);
        }
        fn init() H {
            return if (H == std.hash.Crc32) H.init() else H.init(.{});
        }
        fn call(ip: *Interp, args: []const Value, span: Span) Error!Value {
            const s = try needStr(ip, args[0], span, who);
            var h = init();
            if (!file) {
                h.update(s);
                return digest(&h);
            }
            const fd = sys.open(mem.gpa, s, .{ .CLOEXEC = true }, 0) catch
                return ip.raiseFile(span, s, "{s}: cannot read {s}: {s}", .{ who, s, sys.errnoText() });
            defer sys.close(fd);
            const buf = mem.gpa.alloc(u8, 65536) catch @panic("out of memory");
            defer mem.gpa.free(buf);
            while (true) {
                const n = sys.read(fd, buf) catch return ip.raiseFile(span, s, "{s}: cannot read {s}: {s}", .{ who, s, sys.errnoText() });
                if (n == 0) break;
                h.update(buf[0..n]);
            }
            return digest(&h);
        }
    };
    return impl.call;
}
