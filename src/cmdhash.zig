// SPDX-License-Identifier: GPL-2.0-or-later
//! Where the programs run so far were found, like bash's `hash`: a command
//! name found by walking PATH is remembered, so the next run is one `stat`
//! and not one per directory. The table starts empty, is cleared when PATH
//! changes, drops a program that is gone or no longer executable, and can be
//! cleared (`hash -r`) or turned off (`set +h`).

const std = @import("std");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const interp = @import("interp.zig");
const Interp = interp.Interp;

const Entry = struct { path: [:0]const u8, hits: u64 };

var table: std.StringArrayHashMapUnmanaged(Entry) = .empty;
/// The PATH the table was made for.
var seen_path: []const u8 = "";
/// `set -h` (the default) uses the table; `set +h` does not.
pub var enabled = true;

fn pathOf(ip: *Interp) []const u8 {
    const pv = ip.env_map.get("PATH");
    return if (pv) |p| (if (p == .str) p.str else "/usr/bin:/bin") else "/usr/bin:/bin";
}

fn walk(path: []const u8, name: []const u8) ?[:0]const u8 {
    var it = std.mem.splitScalar(u8, path, ':');
    while (it.next()) |dir| {
        const full = std.fs.path.join(mem.gpa, &.{ if (dir.len == 0) "." else dir, name }) catch continue;
        if (sys.isExecutable(mem.gpa, full)) return sys.dupeZ(mem.gpa, full) catch null;
    }
    return null;
}

/// The program `name` stands for. A name with a slash is that file. `run`
/// is true when the program is about to run: it is counted, and remembered
/// when it had to be searched for.
pub fn find(ip: *Interp, name: []const u8, run: bool) ?[:0]const u8 {
    if (std.mem.indexOfScalar(u8, name, '/') != null) {
        if (sys.isExecutable(mem.gpa, name)) return sys.dupeZ(mem.gpa, name) catch null;
        return null;
    }
    const path = pathOf(ip);
    if (!enabled) return walk(path, name);
    if (!std.mem.eql(u8, path, seen_path)) {
        table.clearRetainingCapacity();
        seen_path = mem.dupe(path);
    }
    if (table.getPtr(name)) |e| {
        if (sys.isExecutable(mem.gpa, e.path)) {
            if (run) e.hits += 1;
            return e.path;
        }
        _ = table.orderedRemove(name);
    }
    const found = walk(path, name) orelse return null;
    if (run) table.put(mem.gpa, mem.dupe(name), .{ .path = found, .hits = 1 }) catch {};
    return found;
}

/// `hash NAME`: look it up now and remember it.
pub fn add(ip: *Interp, name: []const u8) bool {
    if (std.mem.indexOfScalar(u8, name, '/') != null) return false;
    const path = pathOf(ip);
    if (!std.mem.eql(u8, path, seen_path)) {
        table.clearRetainingCapacity();
        seen_path = mem.dupe(path);
    }
    const found = walk(path, name) orelse return false;
    table.put(mem.gpa, mem.dupe(name), .{ .path = found, .hits = 0 }) catch {};
    return true;
}

pub fn remove(name: []const u8) bool {
    return table.orderedRemove(name);
}

pub fn clear() void {
    table.clearRetainingCapacity();
}

pub fn count() usize {
    return table.count();
}

/// The table as lines "hits  path", in the order the programs were first run.
pub fn list() []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it = table.iterator();
    while (it.next()) |e| out.print(mem.gpa, "{d: >6}  {s}\n", .{ e.value_ptr.hits, e.value_ptr.path }) catch {};
    return out.items;
}
