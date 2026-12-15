// SPDX-License-Identifier: GPL-2.0-or-later
//! More of the `file` group: `file.mkdir`, `file.copy`, `file.move`, `file.remove` and `file.list`.
//! They do what the programs mkdir -p, cp, mv, rm and ls do for one file, without starting a
//! program, and through the same system layer as `file.read` (`sys.zig`), so they behave alike on
//! every system dksh builds for. They never go into a directory's contents except `file.list`.

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const value = @import("value.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;

fn path(ip: *Interp, v: Value, span: Span, who: []const u8, what: []const u8) Error![]const u8 {
    if (v != .str) return ip.raise(span, "{s}: {s} must be a string, got {s}", .{ who, what, v.typeName() });
    if (v.str.len == 0) return ip.raise(span, "{s}: {s} must not be empty", .{ who, what });
    return v.str;
}

/// `to`, or `to/name-of-from` when `to` is a directory.
fn into(from: []const u8, to: []const u8) []const u8 {
    if (sys.kindOf(mem.gpa, to) != .dir) return to;
    var base = from;
    while (base.len > 1 and base[base.len - 1] == '/') base = base[0 .. base.len - 1];
    base = std.fs.path.basename(base);
    return std.fmt.allocPrint(mem.gpa, "{s}{s}{s}", .{ to, if (std.mem.endsWith(u8, to, "/")) "" else "/", base }) catch @panic("out of memory");
}

/// `file.mkdir(path)`: the directory and any parents it lacks; no error when it is already there.
pub fn mkdir(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const p = try path(ip, args[0], span, "file.mkdir", "the path");
    sys.mkdirAll(mem.gpa, p) catch return ip.raiseFile(span, p, "file.mkdir: cannot make {s}: {s}", .{ p, sys.errnoText() });
    return .null_;
}

/// The path a failure is about, for the hint: a missing path is the destination's folder when the source is there.
fn blamed(src: []const u8, dst: []const u8) []const u8 {
    if (sys.last_errno == .NOENT and sys.kindOf(mem.gpa, src) != .none) return dst;
    return src;
}

/// `file.copy(src, dst)`: the contents of the file `src` in `dst`; `dst` may be a directory.
pub fn copy(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const src = try path(ip, args[0], span, "file.copy", "the source");
    const given = try path(ip, args[1], span, "file.copy", "the destination");
    const dst = into(src, given);
    if (sys.kindOf(mem.gpa, src) == .dir) return ip.raise(span, "file.copy: {s} is a directory; copy its files one by one", .{src});
    if (sys.sameFile(mem.gpa, src, dst)) return ip.raise(span, "file.copy: {s} and {s} are the same file", .{ src, dst });
    sys.copyFile(mem.gpa, src, dst) catch return ip.raiseFile(span, blamed(src, dst), "file.copy: cannot copy {s} to {s}: {s}", .{ src, dst, sys.errnoText() });
    return .null_;
}

/// `file.move(src, dst)`: rename; `dst` may be a directory; a file already at `dst` is replaced.
pub fn move(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const src = try path(ip, args[0], span, "file.move", "the source");
    const given = try path(ip, args[1], span, "file.move", "the destination");
    const dst = into(src, given);
    if (sys.sameFile(mem.gpa, src, dst)) return ip.raise(span, "file.move: {s} and {s} are the same file", .{ src, dst });
    sys.moveFile(mem.gpa, src, dst) catch return ip.raiseFile(span, blamed(src, dst), "file.move: cannot move {s} to {s}: {s}", .{ src, dst, sys.errnoText() });
    return .null_;
}

/// `file.remove(path)`: a file, a link (not what it points to) or an empty directory.
pub fn remove(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const p = try path(ip, args[0], span, "file.remove", "the path");
    sys.removePath(mem.gpa, p) catch return ip.raiseFile(span, p, "file.remove: cannot remove {s}: {s}", .{ p, sys.errnoText() });
    return .null_;
}

fn lessThan(_: void, a: []u8, b: []u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

/// `file.list(dir)`: the names in a directory, sorted by bytes; no `.` and `..`.
pub fn list(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const p = try path(ip, args[0], span, "file.list", "the directory");
    const names = sys.listDir(mem.gpa, p) catch return ip.raiseFile(span, p, "file.list: cannot read {s}: {s}", .{ p, sys.errnoText() });
    std.mem.sort([]u8, names, {}, lessThan);
    const out = Value.newArray();
    for (names) |n| out.items.append(mem.gpa, .{ .str = n }) catch @panic("out of memory");
    return .{ .array = out };
}
