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
const lib = @import("lib.zig");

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
    // Writing would follow the link and make the file it names, as cp refuses to.
    if (sys.kindOf(mem.gpa, dst) == .none) {
        const what = sys.typeOf(mem.gpa, dst) catch null;
        if (what != null) return ip.raiseFile(span, dst, "file.copy: not writing through the dangling link {s}; remove it first", .{dst});
    }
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

/// What `file.walk` was asked for.
const Walk = struct {
    want: ?[]const u8 = null, // "file", "dir" or "link"; null for everything
    depth: usize = std.math.maxInt(usize),
    hidden: bool = true,
    out: *value.Array,
};

/// A tree too big for the memory left is an error a script can catch, not the end of the shell: this is the one
/// call that can be asked for an unbounded answer (`file.walk("/")`).
fn walkOutOfMemory(ip: *Interp, span: Span, w: *Walk) Error {
    const found = w.out.items.items.len;
    w.out.items = .empty; // let the half-made answer go before the message is made
    @import("gc.zig").collect(); // the heap is full: reclaim it now, or the message below could not be made
    return ip.raise(span, "file.walk: out of memory after {d} paths; walk a smaller directory, or narrow it with `type`, `depth` or `hidden`", .{found});
}

fn walkDir(ip: *Interp, span: Span, w: *Walk, shown: []const u8, real: []const u8, level: usize) Error!void {
    const names = sys.listDir(mem.gpa, real) catch {
        // The top directory must be readable; one deeper down that is not is skipped, as find goes on.
        if (level == 1) return ip.raiseFile(span, real, "file.walk: cannot read {s}: {s}", .{ real, sys.errnoText() });
        return;
    };
    std.mem.sort([]u8, names, {}, lessThan);
    for (names) |name| {
        if (!w.hidden and name.len > 0 and name[0] == '.') continue;
        const child = if (shown.len == 0) name else std.fmt.allocPrint(mem.gpa, "{s}{s}{s}", .{ shown, if (std.mem.endsWith(u8, shown, "/")) "" else "/", name }) catch return walkOutOfMemory(ip, span, w);
        const real_child = std.fmt.allocPrint(mem.gpa, "{s}{s}{s}", .{ real, if (std.mem.endsWith(u8, real, "/")) "" else "/", name }) catch return walkOutOfMemory(ip, span, w);
        const kind = (sys.typeOf(mem.gpa, real_child) catch null) orelse continue;
        if (w.want == null or std.mem.eql(u8, w.want.?, kind)) w.out.items.append(mem.gpa, .{ .str = child }) catch return walkOutOfMemory(ip, span, w);
        if (std.mem.eql(u8, kind, "dir") and level < w.depth) try walkDir(ip, span, w, child, real_child, level + 1);
    }
}

/// `file.walk(dir, settings = {})`: every path under `dir`, at any depth, as `dir/sub/name`, a directory
/// before what it holds and the names of each directory in byte order. Links are listed, never followed.
/// Settings: `type` ("file", "dir" or "link"), `depth` (how many levels, 1 or more) and `hidden` (false leaves out
/// names that start with a dot, and does not go into such directories).
pub fn walk(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const dir = try path(ip, args[0], span, "file.walk", "the directory");
    var w: Walk = .{ .out = Value.newArray() };
    if (args.len > 1) {
        if (args[1] != .map) return ip.raise(span, "file.walk: the settings must be a map, got {s}", .{args[1].typeName()});
        var it = args[1].map.m.iterator();
        while (it.next()) |e| {
            const k = e.key_ptr.*;
            const v = e.value_ptr.*;
            if (std.mem.eql(u8, k, "type")) {
                if (v == .null_) continue;
                if (v != .str or !(std.mem.eql(u8, v.str, "file") or std.mem.eql(u8, v.str, "dir") or std.mem.eql(u8, v.str, "link") or std.mem.eql(u8, v.str, "any"))) return ip.raise(span, "file.walk: `type` is \"file\", \"dir\", \"link\" or \"any\"", .{});
                if (!std.mem.eql(u8, v.str, "any")) w.want = v.str;
            } else if (std.mem.eql(u8, k, "depth")) {
                if (v == .null_) continue;
                if (v != .int or v.int < 1) return ip.raise(span, "file.walk: `depth` is a whole number of 1 or more", .{});
                w.depth = @intCast(v.int);
            } else if (std.mem.eql(u8, k, "hidden")) {
                if (v != .bool_) return ip.raise(span, "file.walk: `hidden` must be true or false", .{});
                w.hidden = v.bool_;
            } else return ip.raise(span, "file.walk: unknown setting `{s}` (type, depth or hidden)", .{k});
        }
    }
    // "." is the directory you are in: its paths start at the name, as `glob` gives them.
    const shown: []const u8 = if (std.mem.eql(u8, dir, ".")) "" else dir;
    try walkDir(ip, span, &w, shown, dir, 1);
    return .{ .array = w.out };
}

fn modeArg(ip: *Interp, v: Value, span: Span) Error!u32 {
    if (v != .int or v.int < 0 or v.int > 0o7777) return ip.raise(span, "file.chmod: the mode is a whole number from 0 to 0o7777 (such as 0o644), got {s}", .{if (v == .int) mem.print("{d}", .{v.int}) else v.typeName()});
    return @intCast(v.int);
}

/// `file.chmod(path, mode)`: the permission bits (`0o644`); a link is followed.
pub fn chmod(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const p = try path(ip, args[0], span, "file.chmod", "the path");
    const mode = try modeArg(ip, args[1], span);
    sys.chmodPath(mem.gpa, p, mode) catch return ip.raiseFile(span, p, "file.chmod: cannot change {s}: {s}", .{ p, sys.errnoText() });
    return .null_;
}

fn idArg(ip: *Interp, v: Value, span: Span, what: []const u8) Error!u32 {
    if (v == .null_) return sys.unchanged;
    if (v != .int or v.int < 0 or v.int >= sys.unchanged) return ip.raise(span, "file.chown: {s} is a whole number (a user or group id) or null, got {s}", .{ what, if (v == .int) mem.print("{d}", .{v.int}) else v.typeName() });
    return @intCast(v.int);
}

/// `file.chown(path, uid, gid)`: the owner and group; null leaves one as it is; a link is followed.
pub fn chown(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const p = try path(ip, args[0], span, "file.chown", "the path");
    const uid = try idArg(ip, args[1], span, "the user");
    const gid = try idArg(ip, args[2], span, "the group");
    sys.chownPath(mem.gpa, p, uid, gid) catch return ip.raiseFile(span, p, "file.chown: cannot change {s}: {s}", .{ p, sys.errnoText() });
    return .null_;
}

/// `file.symlink(target, link)`: make `link` a symbolic link that holds the text `target` (not checked).
pub fn symlink(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const target = try path(ip, args[0], span, "file.symlink", "the target");
    const link = try path(ip, args[1], span, "file.symlink", "the link");
    sys.symlinkPath(mem.gpa, target, link) catch return ip.raiseFile(span, link, "file.symlink: cannot make {s}: {s}", .{ link, sys.errnoText() });
    return .null_;
}

/// `file.readLink(path)`: the text a symbolic link holds; an error when `path` is not a link.
pub fn readLink(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const p = try path(ip, args[0], span, "file.readLink", "the path");
    const text = sys.readLinkPath(mem.gpa, p) catch return ip.raiseFile(span, p, "file.readLink: cannot read {s}: {s}", .{ p, sys.errnoText() });
    return .{ .str = text };
}

/// `file.touch(path, time = null)`: make the file when it is not there, and set its modification and access
/// times to `time` (a datetime or seconds since 1970), or to now.
pub fn touch(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const p = try path(ip, args[0], span, "file.touch", "the path");
    var seconds: ?i64 = null;
    if (args.len > 1 and args[1] != .null_) {
        const moment = try lib.momentOfNamed(ip, args[1], span, "file.touch: ");
        seconds = moment.unix(lib.tzOf(ip)) orelse return ip.raise(span, "file.touch: the time needs a date", .{});
    }
    sys.touchPath(mem.gpa, p, seconds) catch return ip.raiseFile(span, p, "file.touch: cannot touch {s}: {s}", .{ p, sys.errnoText() });
    return .null_;
}

// ------------------------------------------------------------------ file.lock

const deadline = @import("deadline.zig");
const builtins = @import("builtins.zig");
const linux = @import("os.zig").linux;

/// `flock(2)` operations. The numbers are the same on Linux, the BSDs and macOS.
const lock_sh: i32 = 1;
const lock_ex: i32 = 2;
const lock_nb: i32 = 4;

/// A file this process holds a lock on, as device and inode: `flock` locks an open file description,
/// so a second `file.lock` of the same file in this process would wait for the first for ever.
const Held = struct { dev_major: u32, dev_minor: u32, ino: u64, shared: bool };

var held: std.ArrayList(Held) = .empty;

fn identity(gpa: std.mem.Allocator, p: []const u8, shared: bool) ?Held {
    const z = sys.dupeZ(gpa, p) catch return null;
    defer gpa.free(z);
    var sx: linux.Statx = undefined;
    if (linux.errno(linux.statx(linux.AT.FDCWD, z.ptr, 0, .{ .INO = true }, &sx)) != .SUCCESS) return null;
    return .{ .dev_major = @intCast(sx.dev_major), .dev_minor = @intCast(sx.dev_minor), .ino = @intCast(sx.ino), .shared = shared };
}

fn same(a: Held, b: Held) bool {
    return a.ino == b.ino and a.dev_major == b.dev_major and a.dev_minor == b.dev_minor;
}

/// `file.lock(path, fn, {timeout, shared})`: run `fn` while this process holds a lock on `path`, and
/// return what it returns. See docs/decisions/0007-file-lock.md.
pub fn lock(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const p = try path(ip, args[0], span, "file.lock", "the path");
    switch (args[1]) {
        .func => |f| {
            // It is called with nothing: say so here, before a lock is taken, not from inside the call.
            var needed: usize = 0;
            for (f.decl.params) |prm| {
                if (prm.default == null and !prm.rest and !prm.flag) needed += 1;
            }
            if (needed > 0) return ip.raise(span, "file.lock: the function is called with no arguments, but this one needs {d}", .{needed});
        },
        .native, .bound => {},
        else => return ip.raise(span, "file.lock: the second argument is the function to run while the lock is held, got {s}", .{args[1].typeName()}),
    }
    var timeout: ?f64 = null; // wait for ever
    var shared = false;
    if (args.len > 2) {
        if (args[2] != .map) return ip.raise(span, "file.lock options are a map such as {{timeout: 5, shared: true}}, got {s}", .{args[2].typeName()});
        var it = args[2].map.m.iterator();
        while (it.next()) |e| {
            const key = e.key_ptr.*;
            const v = e.value_ptr.*;
            if (std.mem.eql(u8, key, "timeout")) {
                const secs: f64 = switch (v) {
                    .int => |i| @floatFromInt(i),
                    .float => |f| f,
                    .null_ => -1,
                    else => return ip.raise(span, "file.lock: the option timeout is a number of seconds (0 tries once), got {s}", .{v.typeName()}),
                };
                if (v != .null_) {
                    if (secs < 0 or std.math.isNan(secs)) return ip.raise(span, "file.lock: the option timeout is not negative", .{});
                    timeout = secs;
                }
            } else if (std.mem.eql(u8, key, "shared")) {
                if (v != .bool_) return ip.raise(span, "file.lock: the option shared is true or false, got {s}", .{v.typeName()});
                shared = v.bool_;
            } else return ip.raise(span, "file.lock has two options, timeout and shared; \"{s}\" is not one", .{key});
        }
    }

    // The file is made when it is missing, and never removed: removing it would let two processes lock
    // two files of one name. A file or folder that cannot be opened for writing is locked read-only.
    const fd = sys.open(mem.gpa, p, .{ .ACCMODE = .RDWR, .CREAT = true, .CLOEXEC = true }, 0o600) catch blk: {
        const denied = sys.last_errno == .ACCES or sys.last_errno == .ROFS or sys.last_errno == .ISDIR or sys.last_errno == .PERM;
        if (!denied) return ip.raiseFile(span, p, "file.lock: cannot open {s}: {s}", .{ p, sys.errnoText() });
        break :blk sys.open(mem.gpa, p, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0) catch {
            // A folder: NetBSD's `sys.open` refuses a plain read-only open of one (its read would give raw
            // blocks), so it is opened as the folder it is.
            if (sys.last_errno != .ISDIR) return ip.raiseFile(span, p, "file.lock: cannot open {s}: {s}", .{ p, sys.errnoText() });
            break :blk sys.open(mem.gpa, p, .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }, 0) catch
                return ip.raiseFile(span, p, "file.lock: cannot open {s}: {s}", .{ p, sys.errnoText() });
        };
    };
    defer sys.close(fd);

    const me = identity(mem.gpa, p, shared) orelse return ip.raiseFile(span, p, "file.lock: cannot look at {s}: {s}", .{ p, sys.errnoText() });
    for (held.items) |h| {
        if (same(h, me) and !(h.shared and shared)) {
            return ip.raiseLock(span, p, "file.lock: {s} is already locked by this script; taking it again inside its own function would wait for ever", .{p});
        }
    }

    const op: i32 = (if (shared) lock_sh else lock_ex) | lock_nb;
    const start = deadline.now();
    while (true) {
        const rc = linux.flock(fd, op);
        switch (linux.errno(rc)) {
            .SUCCESS => break,
            .AGAIN, .INTR => {},
            else => |e| {
                sys.last_errno = e;
                return ip.raiseFile(span, p, "file.lock: cannot lock {s}: {s}", .{ p, sys.errnoText() });
            },
        }
        if (timeout) |t| if (deadline.now() - start >= t) {
            if (t == 0) return ip.raiseLock(span, p, "file.lock: {s} is locked by another process", .{p});
            return ip.raiseLock(span, p, "file.lock: {s} is still locked by another process after {d} seconds", .{ p, t });
        };
        // Wait the way sleep() does, and act on what ends a wait: a time limit, Ctrl-C, a trapped signal.
        try ip.attend(span);
        builtins.sleepFor(0.05);
    }
    // The lock goes when the descriptor closes (the defer above), and the kernel closes it if this process dies.
    held.append(mem.gpa, me) catch @panic("out of memory");
    defer _ = held.pop();
    return ip.callValue(args[1], &.{}, span);
}
