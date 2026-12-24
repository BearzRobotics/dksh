// SPDX-License-Identifier: GPL-2.0-or-later
//! Text-only path functions: `path.ext`, `path.stem`, and the lexical cleaning
//! that `path.abs` uses. Nothing here touches the file system.

const std = @import("std");
const glob = @import("glob.zig");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const value = @import("value.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;

/// The last component of `p`, trailing slashes ignored: "dir/a.txt/" is "a.txt".
pub fn lastComponent(p: []const u8) []const u8 {
    const t = std.mem.trimEnd(u8, p, "/");
    const at = std.mem.lastIndexOfScalar(u8, t, '/') orelse return t;
    return t[at + 1 ..];
}

/// Where the extension of a file name starts, or null when it has none. A dot
/// at the start is part of the name (".bashrc"), and "." and ".." have none.
fn dotAt(name: []const u8) ?usize {
    if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return null;
    const at = std.mem.lastIndexOfScalar(u8, name, '.') orelse return null;
    if (at == 0) return null;
    return at;
}

/// "a.tar.gz" gives ".gz"; ".bashrc", "Makefile" and "" give "".
pub fn ext(p: []const u8) []const u8 {
    const name = lastComponent(p);
    const at = dotAt(name) orelse return "";
    return name[at..];
}

/// "a.tar.gz" gives "a.tar"; ".bashrc" gives ".bashrc".
pub fn stem(p: []const u8) []const u8 {
    const name = lastComponent(p);
    const at = dotAt(name) orelse return name;
    return name[0..at];
}

/// An absolute path with `.`, `..` and repeated slashes removed. `..` at the
/// root stays at the root. Symbolic links are not looked at.
pub fn clean(gpa: std.mem.Allocator, abs: []const u8) []const u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    defer parts.deinit(gpa);
    var it = std.mem.splitScalar(u8, abs, '/');
    while (it.next()) |c| {
        if (c.len == 0 or std.mem.eql(u8, c, ".")) continue;
        if (std.mem.eql(u8, c, "..")) {
            _ = parts.pop();
            continue;
        }
        parts.append(gpa, c) catch @panic("out of memory");
    }
    if (parts.items.len == 0) return "/";
    var out: std.ArrayList(u8) = .empty;
    for (parts.items) |c| {
        out.append(gpa, '/') catch @panic("out of memory");
        out.appendSlice(gpa, c) catch @panic("out of memory");
    }
    return out.items;
}

/// `p` made absolute against `cwd` (used when `p` is relative), then cleaned.
pub fn absolute(gpa: std.mem.Allocator, cwd: []const u8, p: []const u8) []const u8 {
    if (p.len > 0 and p[0] == '/') return clean(gpa, p);
    const joined = std.fmt.allocPrint(gpa, "{s}/{s}", .{ cwd, p }) catch @panic("out of memory");
    return clean(gpa, joined);
}

// ----------------------------------------------------------------- natives

fn needPath(ip: *Interp, v: Value, span: Span, name: []const u8) Error![]const u8 {
    if (v != .str) return ip.raise(span, "{s} needs a path (a string), got {s}", .{ name, v.typeName() });
    return v.str;
}

pub fn pathExt(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return .{ .str = ext(try needPath(ip, args[0], span, "path.ext")) };
}

pub fn pathStem(ip: *Interp, args: []const Value, span: Span) Error!Value {
    return .{ .str = stem(try needPath(ip, args[0], span, "path.stem")) };
}

/// `path.match(name, pattern)`: the shell's wildcards, against a string.
pub fn pathMatch(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const name = try needPath(ip, args[0], span, "path.match");
    const pattern = try needPath(ip, args[1], span, "path.match");
    return .{ .bool_ = glob.fnmatch(pattern, name) };
}

// ------------------------------------------------------------------- tests

test "ext and stem" {
    const cases = [_][3][]const u8{
        .{ "a.txt", ".txt", "a" },
        .{ "a.tar.gz", ".gz", "a.tar" },
        .{ "/x/y/a.tar.gz", ".gz", "a.tar" },
        .{ ".bashrc", "", ".bashrc" },
        .{ "/home/u/.bashrc", "", ".bashrc" },
        .{ ".a.b", ".b", ".a" },
        .{ "Makefile", "", "Makefile" },
        .{ "dir/a.txt/", ".txt", "a" },
        .{ "a.", ".", "a" },
        .{ "a..b", ".b", "a." },
        .{ ".", "", "." },
        .{ "..", "", ".." },
        .{ "/", "", "" },
        .{ "", "", "" },
        .{ "dir.d/file", "", "file" },
    };
    for (cases) |c| {
        try std.testing.expectEqualStrings(c[1], ext(c[0]));
        try std.testing.expectEqualStrings(c[2], stem(c[0]));
    }
}

test "clean and absolute" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    const cases = [_][3][]const u8{
        .{ "/home/u", "a/b", "/home/u/a/b" },
        .{ "/home/u", "./a//b/", "/home/u/a/b" },
        .{ "/home/u", "../x", "/home/x" },
        .{ "/home/u", "../../../../x", "/x" },
        .{ "/home/u", "/etc/../usr/./bin", "/usr/bin" },
        .{ "/home/u", "", "/home/u" },
        .{ "/home/u", ".", "/home/u" },
        .{ "/", "..", "/" },
        .{ "/home/u", "/..", "/" },
        .{ "/home/u", "/", "/" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[2], absolute(gpa, c[0], c[1]));
}
