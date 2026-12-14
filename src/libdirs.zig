// SPDX-License-Identifier: GPL-2.0-or-later
//! The library directories `import "name"` searches after the files next to the importing one: the user's,
//! then the system's. One list for the interpreter, its "not found" message, the language server and the
//! editor's completion, so that they cannot disagree.
const std = @import("std");
const mem = @import("mem.zig");

/// `$XDG_DATA_HOME/dksh/lib` (else `~/.local/share/dksh/lib`), then `dksh/lib` under each directory of
/// `XDG_DATA_DIRS` (default `/usr/local/share:/usr/share`). As the XDG rules say, a relative entry is ignored.
pub fn list(data_home: []const u8, home: []const u8, data_dirs: []const u8) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    if (std.fs.path.isAbsolute(data_home)) {
        out.append(mem.gpa, mem.print("{s}/dksh/lib", .{data_home})) catch @panic("out of memory");
    } else if (home.len > 0) {
        out.append(mem.gpa, mem.print("{s}/.local/share/dksh/lib", .{home})) catch @panic("out of memory");
    }
    const system = if (data_dirs.len > 0) data_dirs else "/usr/local/share:/usr/share";
    var it = std.mem.splitScalar(u8, system, ':');
    while (it.next()) |d| {
        if (std.fs.path.isAbsolute(d)) out.append(mem.gpa, mem.print("{s}/dksh/lib", .{std.mem.trimEnd(u8, d, "/")})) catch @panic("out of memory");
    }
    return out.items;
}

test "the user's directory comes first, then each system directory" {
    const dirs = list("/d/data", "/home/u", "/opt/share:/usr/share:relative");
    try std.testing.expectEqual(@as(usize, 3), dirs.len);
    try std.testing.expectEqualStrings("/d/data/dksh/lib", dirs[0]);
    try std.testing.expectEqualStrings("/opt/share/dksh/lib", dirs[1]);
    try std.testing.expectEqualStrings("/usr/share/dksh/lib", dirs[2]);
    const plain = list("", "/home/u", "");
    try std.testing.expectEqualStrings("/home/u/.local/share/dksh/lib", plain[0]);
    try std.testing.expectEqualStrings("/usr/local/share/dksh/lib", plain[1]);
    try std.testing.expectEqualStrings("/usr/share/dksh/lib", plain[2]);
}
