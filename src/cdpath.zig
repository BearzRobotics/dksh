//! Working-directory names for `cd`, `pwd` and `cwd()`: the logical name (what
//! the user typed, symbolic links kept) and the physical one (links resolved).

const std = @import("std");
const sys = @import("sys.zig");
const mem = @import("mem.zig");

/// Resolve `.`, `..` and repeated slashes of an absolute path, by the text alone.
pub fn canonical(gpa: std.mem.Allocator, abs: []const u8) []u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    defer parts.deinit(gpa);
    var it = std.mem.tokenizeScalar(u8, abs, '/');
    while (it.next()) |part| {
        if (std.mem.eql(u8, part, ".")) continue;
        if (std.mem.eql(u8, part, "..")) {
            _ = parts.pop();
            continue;
        }
        parts.append(gpa, part) catch @panic("out of memory");
    }
    var out: std.ArrayList(u8) = .empty;
    for (parts.items) |part| {
        out.append(gpa, '/') catch @panic("out of memory");
        out.appendSlice(gpa, part) catch @panic("out of memory");
    }
    if (out.items.len == 0) out.append(gpa, '/') catch @panic("out of memory");
    return out.toOwnedSlice(gpa) catch @panic("out of memory");
}

/// The working directory as the user knows it: `pwd_var` (the value of PWD) while
/// it still names the current directory, else the physical path.
pub fn logical(gpa: std.mem.Allocator, pwd_var: ?[]const u8) ![]u8 {
    if (pwd_var) |p| {
        if (p.len > 0 and p[0] == '/' and sys.sameFile(gpa, p, ".")) return gpa.dupe(u8, p);
    }
    return sys.getcwd(gpa);
}

test "canonical resolves dots and slashes" {
    const gpa = std.testing.allocator;
    const cases = [_][2][]const u8{
        .{ "/a/b/../c", "/a/c" },
        .{ "/a//b/./c/", "/a/b/c" },
        .{ "/..", "/" },
        .{ "/", "/" },
        .{ "/a/..", "/" },
        .{ "/a/b/../../..", "/" },
    };
    for (cases) |c| {
        const got = canonical(gpa, c[0]);
        defer gpa.free(got);
        try std.testing.expectEqualStrings(c[1], got);
    }
}
