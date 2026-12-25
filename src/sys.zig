// SPDX-License-Identifier: GPL-2.0-or-later
//! Thin, libc-free wrappers over Linux system calls (SPEC 4.2).
//!
//! Everything returns Zig errors or plain values so the rest of dksh never
//! touches raw `usize` syscall results or errno decoding.

const std = @import("std");
const builtin = @import("builtin");
const linux = @import("os.zig").linux;
const signals = @import("signals.zig");
const deadline = @import("deadline.zig");

pub const fd_t = linux.fd_t;
pub const pid_t = linux.pid_t;

pub const Error = error{SysError};

/// Last errno seen by a failing wrapper, for building messages.
pub var last_errno: linux.E = .SUCCESS;

fn check(rc: usize) Error!usize {
    const e = linux.errno(rc);
    if (e != .SUCCESS) {
        last_errno = e;
        return error.SysError;
    }
    return rc;
}

/// Human text for the errno stored by the last failing call.
pub fn errnoText() []const u8 {
    return switch (last_errno) {
        .NOENT => "No such file or directory",
        .ACCES => "Permission denied",
        .NOTDIR => "Not a directory",
        .ISDIR => "Is a directory",
        .EXIST => "File exists",
        .INVAL => "Invalid argument",
        .ILSEQ => "the name holds a zero byte or bytes this file system does not accept",
        .NOEXEC => "Exec format error",
        .NOMEM => "Out of memory",
        .PIPE => "Broken pipe",
        .MFILE => "Too many open files",
        .NOTEMPTY => "Directory not empty",
        .LOOP => "Too many levels of symbolic links",
        .ROFS => "Read-only file system",
        .NOSPC => "No space left on device",
        .AGAIN => "Resource temporarily unavailable (too many processes?)",
        .PERM => "Operation not permitted",
        .NAMETOOLONG => "File name too long",
        .BUSY => "Device or resource busy",
        .XDEV => "Cross-device link",
        .IO => "Input/output error",
        .NFILE => "Too many open files in the system",
        .TXTBSY => "Text file busy",
        .FBIG => "File too large",
        .DQUOT => "Disk quota exceeded",
        .NODEV, .NXIO => "No such device",
        else => std.fmt.allocPrint(std.heap.page_allocator, "System error ({s})", .{@tagName(last_errno)}) catch "System error",
    };
}

/// Make a NUL-terminated copy of `s` in `gpa`.
/// The kernel would stop reading a name at a zero byte and act on what comes
/// before it, so such a string is refused.
pub fn dupeZ(gpa: std.mem.Allocator, s: []const u8) ![:0]u8 {
    if (std.mem.indexOfScalar(u8, s, 0) != null) {
        last_errno = .ILSEQ;
        return error.SysError;
    }
    const out = try gpa.allocSentinel(u8, s.len, 0);
    @memcpy(out, s);
    return out;
}

/// All of `data`, or an error: for output that must not be lost in silence.
pub fn writeAll(fd: fd_t, data: []const u8) Error!void {
    var rest = data;
    while (rest.len > 0) {
        const rc = linux.write(fd, rest.ptr, rest.len);
        if (linux.errno(rc) == .INTR) continue;
        rest = rest[try check(rc)..];
    }
}

/// Set when a write to standard output fails, so that the builtin that wrote
/// can report it (see `exec.runLocal`).
pub var stdout_failed: ?linux.E = null;

pub fn write(fd: fd_t, data: []const u8) void {
    var rest = data;
    while (rest.len > 0) {
        const rc = linux.write(fd, rest.ptr, rest.len);
        const e = linux.errno(rc);
        if (e == .INTR) continue;
        if (e != .SUCCESS) {
            if (fd == 1) stdout_failed = e;
            return;
        }
        rest = rest[rc..];
    }
}

/// Set by an interactive shell: Ctrl-C ends a read of standard input.
pub var interrupt_reads = false;

pub fn read(fd: fd_t, buf: []u8) Error!usize {
    while (true) {
        const rc = linux.read(fd, buf.ptr, buf.len);
        if (linux.errno(rc) == .INTR) {
            deadline.service();
            if (fd == 0 and interrupt_reads and signals.interruptPending()) return error.SysError;
            continue;
        }
        return check(rc);
    }
}

pub fn open(gpa: std.mem.Allocator, path: []const u8, flags: linux.O, mode: linux.mode_t) !fd_t {
    const z = try dupeZ(gpa, path);
    defer gpa.free(z);
    // NetBSD lets read(2) return the raw blocks of a directory where every other system says "Is a directory":
    // a plain read-only open of one is refused here, so that a file function says it everywhere.
    if (comptime builtin.os.tag == .netbsd) {
        if (flags.ACCMODE == .RDONLY and !flags.DIRECTORY) {
            var sx: linux.Statx = undefined;
            if (linux.errno(linux.statx(linux.AT.FDCWD, z.ptr, 0, .{ .TYPE = true, .MODE = true }, &sx)) == .SUCCESS and
                sx.mode & linux.S.IFMT == linux.S.IFDIR)
            {
                last_errno = .ISDIR;
                return error.SysError;
            }
        }
    }
    const rc = try check(linux.open(z.ptr, flags, mode));
    return @intCast(rc);
}

pub fn close(fd: fd_t) void {
    _ = linux.close(fd);
}

pub fn dup2(old: fd_t, new: fd_t) Error!void {
    _ = try check(linux.dup2(old, new));
}

pub fn dup(old: fd_t) Error!fd_t {
    return @intCast(try check(linux.dup(old)));
}

pub fn pipe() Error![2]fd_t {
    var fds: [2]fd_t = undefined;
    _ = try check(linux.pipe2(&fds, .{ .CLOEXEC = true }));
    return fds;
}

/// ioctl TIOCSWINSZ: set a terminal's size. The BSDs and macOS share the number (`_IOW('t', 103, struct winsize)`).
pub const set_winsize: u32 = if (@import("builtin").os.tag == .linux) linux.T.IOCSWINSZ else 0x80087467;

/// ioctl TIOCSCTTY: make a terminal the controlling terminal (`_IO('t', 97)` on the BSDs and macOS).
pub const set_ctty: u32 = if (@import("builtin").os.tag == .linux) linux.T.IOCSCTTY else 0x20007461;

pub const PtyPair = struct { master: fd_t, slave: fd_t };

/// A new pseudo-terminal of `rows` by `cols`. The master is close-on-exec and does not block; the slave is
/// close-on-exec too (a child's `dup2` onto 0, 1 and 2 clears that). Both are opened with `O_NOCTTY`, so neither
/// becomes the controlling terminal of this process.
pub fn openPty(gpa: std.mem.Allocator, rows: u16, cols: u16) !PtyPair {
    const ws: std.posix.winsize = .{ .row = rows, .col = cols, .xpixel = 0, .ypixel = 0 };
    if (comptime builtin.os.tag == .linux) {
        // No libc: the multiplexer, unlocked, whose number names the slave under /dev/pts.
        const master = try open(gpa, "/dev/ptmx", .{ .ACCMODE = .RDWR, .NOCTTY = true, .CLOEXEC = true, .NONBLOCK = true }, 0);
        errdefer close(master);
        var unlock: c_int = 0;
        _ = try check(linux.ioctl(master, linux.T.IOCSPTLCK, @intFromPtr(&unlock)));
        var number: c_uint = 0;
        _ = try check(linux.ioctl(master, linux.T.IOCGPTN, @intFromPtr(&number)));
        var name: [32]u8 = undefined;
        const path = std.fmt.bufPrint(&name, "/dev/pts/{d}", .{number}) catch unreachable;
        const slave = try open(gpa, path, .{ .ACCMODE = .RDWR, .NOCTTY = true, .CLOEXEC = true }, 0);
        errdefer close(slave);
        _ = try check(linux.ioctl(master, set_winsize, @intFromPtr(&ws)));
        return .{ .master = master, .slave = slave };
    }
    // The BSDs and macOS: the system's calls, then the slave by the name it gives.
    const master: fd_t = @intCast(try check(linux.ptyMaster()));
    errdefer close(master);
    _ = linux.fcntl(master, linux.F.SETFD, 1); // FD_CLOEXEC
    _ = linux.fcntl(master, linux.F.SETFL, 0x4); // O_NONBLOCK is 4 on every one of these systems
    _ = try check(linux.grantpt(master));
    _ = try check(linux.unlockpt(master));
    const name = linux.ptsname(master) orelse {
        last_errno = .NOTTY;
        return error.SysError;
    };
    const slave = try open(gpa, std.mem.span(name), .{ .ACCMODE = .RDWR, .NOCTTY = true, .CLOEXEC = true }, 0);
    errdefer close(slave);
    _ = try check(linux.ioctl(master, set_winsize, @intFromPtr(&ws)));
    return .{ .master = master, .slave = slave };
}

/// A file that lives only in memory, closed on exec.
pub fn memoryFile() Error!fd_t {
    return @intCast(try check(linux.memfd_create("dksh", linux.MFD.CLOEXEC)));
}

pub fn rewind(fd: fd_t) void {
    _ = linux.lseek(fd, 0, linux.SEEK.SET);
}

pub fn seek(fd: fd_t, to: u64) Error!void {
    _ = try check(linux.lseek(fd, @intCast(to), linux.SEEK.SET));
}

/// Clear close-on-exec on `fd` so a child keeps it.
pub fn setInheritable(fd: fd_t) void {
    _ = linux.fcntl(fd, linux.F.SETFD, 0);
}

/// The last thing `print` wrote left the line unfinished: the shell ends it before the next prompt.
pub var partial_line = false;

/// A debug adapter asks that every process it starts dies with it (`dksh --dap`): on Linux the kernel
/// sends SIGKILL to a child whose parent ends. Elsewhere there is no such call, and the adapter ends them itself.
pub var die_with_parent = false;

/// A script (not the interactive shell) asks its children to end with it: `kill $pid` of a script, or a `timeout`
/// that stops it, would leave a running pipeline behind. SIGTERM, so that a program can tidy up. A background job
/// (`cmd &`) is meant to go on, and `keepAfterParent` takes it off in the job's own process.
pub var term_with_parent = false;

fn dieWithParent() void {
    if (comptime builtin.os.tag != .linux) return;
    if (die_with_parent) {
        _ = linux.prctl(@intFromEnum(linux.PR.SET_PDEATHSIG), 9, 0, 0, 0);
    } else if (term_with_parent) {
        _ = linux.prctl(@intFromEnum(linux.PR.SET_PDEATHSIG), 15, 0, 0, 0);
    }
}

/// In a background job: it is not stopped when the shell that started it ends.
pub fn keepAfterParent() void {
    if (comptime builtin.os.tag != .linux) return;
    if (die_with_parent) return;
    _ = linux.prctl(@intFromEnum(linux.PR.SET_PDEATHSIG), 0, 0, 0, 0);
}

pub fn fork() Error!pid_t {
    partial_line = false; // a program that runs writes its own lines
    if (!init_mode) {
        const pid: pid_t = @intCast(try check(linux.fork()));
        if (pid == 0) dieWithParent() else deadline.track(pid);
        return pid;
    }
    // As PID 1: record the child before SIGCHLD can say anything about it.
    var chld = linux.sigemptyset();
    linux.sigaddset(&chld, .CHLD);
    var old: linux.sigset_t = undefined;
    _ = linux.sigprocmask(linux.SIG.BLOCK, &chld, &old);
    const rc = linux.fork();
    if (linux.errno(rc) != .SUCCESS) {
        _ = linux.sigprocmask(linux.SIG.SETMASK, &old, null);
        _ = try check(rc);
        unreachable;
    }
    const pid: pid_t = @intCast(rc);
    if (pid == 0) {
        // The child is no init: its own children are its own.
        init_mode = false;
        dieWithParent();
        const dfl: linux.Sigaction = .{ .handler = .{ .handler = linux.SIG.DFL }, .mask = linux.sigemptyset(), .flags = 0 };
        _ = linux.sigaction(.CHLD, &dfl, null);
    } else {
        remember(pid);
        deadline.track(pid);
    }
    _ = linux.sigprocmask(linux.SIG.SETMASK, &old, null);
    return pid;
}

// ----------------------------------------------------------- running as PID 1

/// True when dksh is process 1: every process whose parent dies becomes its
/// child, and someone must collect them. See docs/shell.md "Running as init".
pub var init_mode = false;

/// The processes this shell started and has not yet waited for. The reaper
/// leaves them alone, so it never takes a status a wait is waiting for.
var known: [1024]std.atomic.Value(pid_t) = @splat(.init(0));
var known_full = false;

fn remember(pid: pid_t) void {
    for (&known) |*slot| {
        if (slot.cmpxchgStrong(0, pid, .seq_cst, .seq_cst) == null) return;
    }
    known_full = true; // more than we can track: the reaper stops, rather than steal
}

/// Told of every child collected, with its wait status: `pty.zig` keeps the status of the children it started,
/// which the prompt's `waitpid(-1)` may collect first.
pub var on_reaped: ?*const fn (pid_t, u32) void = null;

fn forget(pid: pid_t) void {
    deadline.untrack(pid);
    if (!init_mode or pid <= 0) return;
    for (&known) |*slot| {
        if (slot.cmpxchgStrong(pid, 0, .seq_cst, .seq_cst) == null) return;
    }
}

fn isKnown(pid: pid_t) bool {
    for (&known) |*slot| {
        if (slot.load(.seq_cst) == pid) return true;
    }
    return false;
}

fn onChild(_: linux.SIG) callconv(.c) void {
    if (known_full) return;
    while (true) {
        var info: linux.siginfo_t = undefined;
        info.fields.common.first.piduid.pid = 0;
        const rc = linux.waitid(.ALL, 0, &info, linux.W.EXITED | linux.W.NOHANG | linux.W.NOWAIT, null);
        if (linux.errno(rc) != .SUCCESS) return;
        const pid = info.fields.common.first.piduid.pid;
        if (pid == 0 or isKnown(pid)) return;
        var st: i32 = 0;
        _ = linux.waitpid(pid, &st, linux.W.NOHANG);
    }
}

/// Call once at startup: when this is process 1, collect orphans as they die.
pub fn initReaper() void {
    if (comptime builtin.os.tag != .linux) return; // the orphan reaper reads Linux's siginfo
    if (linux.getpid() != 1) return;
    init_mode = true;
    const act: linux.Sigaction = .{ .handler = .{ .handler = onChild }, .mask = linux.sigemptyset(), .flags = linux.SA.RESTART | linux.SA.NOCLDSTOP };
    _ = linux.sigaction(.CHLD, &act, null);
}

/// What to do once, just before this process ends through `exit` (a debug adapter child session says goodbye).
pub var exit_hook: ?*const fn (u8) void = null;

pub fn exit(status: u8) noreturn {
    if (exit_hook) |hook| {
        exit_hook = null;
        hook(status);
    }
    linux.exit_group(status);
}

pub fn getpid() pid_t {
    return linux.getpid();
}

pub fn setpgid(pid: pid_t, pgid: pid_t) void {
    _ = linux.setpgid(pid, pgid);
}

pub const WaitResult = struct { pid: pid_t, status: u32 };

/// Like `waitpid`, but null when Ctrl-C arrives first (interactive shell).
pub fn waitpidOrInterrupt(pid: pid_t, flags: u32) Error!?WaitResult {
    while (true) {
        if (interrupt_reads and signals.interruptPending()) return null;
        var st: i32 = 0;
        const rc = linux.waitpid(pid, &st, flags);
        if (linux.errno(rc) == .INTR) {
            deadline.service();
            continue;
        }
        const r = try check(rc);
        if (r > 0 and (@as(u32, @bitCast(st)) & 0x7f) != 0x7f) {
            forget(@intCast(r));
            if (on_reaped) |f| f(@intCast(r), @bitCast(st));
        }
        return .{ .pid = @intCast(r), .status = @bitCast(st) };
    }
}

/// Wait for `pid` (or any child with -1). Retries on EINTR.
pub fn waitpid(pid: pid_t, flags: u32) Error!WaitResult {
    while (true) {
        var st: i32 = 0;
        const rc = linux.waitpid(pid, &st, flags);
        if (linux.errno(rc) == .INTR) {
            deadline.service();
            continue;
        }
        const r = try check(rc);
        if (r > 0 and (@as(u32, @bitCast(st)) & 0x7f) != 0x7f) {
            forget(@intCast(r));
            if (on_reaped) |f| f(@intCast(r), @bitCast(st));
        }
        return .{ .pid = @intCast(r), .status = @bitCast(st) };
    }
}

/// Decode a wait status into a shell exit status (128+sig for signals).
/// A wait status that says "continued", which each system writes its own way.
pub fn wasContinued(status: u32) bool {
    return switch (builtin.os.tag) {
        .freebsd, .dragonfly => status == 0x13, // SIGCONT
        .macos => status == (0x13 << 8 | 0o177), // stopped, by SIGCONT
        else => status == 0xffff, // Linux, NetBSD, OpenBSD
    };
}

pub fn exitStatus(status: u32) u8 {
    if (linux.W.IFEXITED(status)) return linux.W.EXITSTATUS(status);
    if (linux.W.IFSIGNALED(status)) return 128 +% @as(u8, @intCast(@backingInt(linux.W.TERMSIG(status))));
    if (linux.W.IFSTOPPED(status)) return 128 +% @as(u8, @intCast(@backingInt(linux.W.STOPSIG(status))));
    return 1;
}

/// execve; only returns on failure, with the errno stored.
pub fn execve(path: [:0]const u8, argv: [*:null]const ?[*:0]const u8, envp: [*:null]const ?[*:0]const u8) linux.E {
    return linux.errno(linux.execve(path.ptr, argv, envp));
}

pub fn chdir(gpa: std.mem.Allocator, path: []const u8) !void {
    const z = try dupeZ(gpa, path);
    defer gpa.free(z);
    _ = try check(linux.chdir(z.ptr));
}

pub fn getcwd(gpa: std.mem.Allocator) ![]u8 {
    var buf: [4096]u8 = undefined;
    const n = try check(linux.getcwd(&buf, buf.len));
    // The kernel returns the length including the NUL.
    return gpa.dupe(u8, buf[0 .. n - 1]);
}

/// True when `a` and `b` name the same file (same device and inode), links followed.
pub fn sameFile(gpa: std.mem.Allocator, a: []const u8, b: []const u8) bool {
    const za = dupeZ(gpa, a) catch return false;
    defer gpa.free(za);
    const zb = dupeZ(gpa, b) catch return false;
    defer gpa.free(zb);
    var sa: linux.Statx = undefined;
    var sb: linux.Statx = undefined;
    if (linux.errno(linux.statx(linux.AT.FDCWD, za.ptr, 0, .{ .INO = true }, &sa)) != .SUCCESS) return false;
    if (linux.errno(linux.statx(linux.AT.FDCWD, zb.ptr, 0, .{ .INO = true }, &sb)) != .SUCCESS) return false;
    return sa.ino == sb.ino and sa.dev_major == sb.dev_major and sa.dev_minor == sb.dev_minor;
}

pub const Kind = enum { none, file, dir, other };

pub fn kindOf(gpa: std.mem.Allocator, path: []const u8) Kind {
    const z = dupeZ(gpa, path) catch return .none;
    defer gpa.free(z);
    var sx: linux.Statx = undefined;
    const rc = linux.statx(linux.AT.FDCWD, z.ptr, 0, .{ .TYPE = true }, &sx);
    if (linux.errno(rc) != .SUCCESS) return .none;
    return switch (sx.mode & linux.S.IFMT) {
        linux.S.IFDIR => .dir,
        linux.S.IFREG => .file,
        else => .other,
    };
}

/// What `path` itself is, a link not followed. Null when there is nothing.
pub fn typeOf(gpa: std.mem.Allocator, path: []const u8) Error!?[]const u8 {
    const z = dupeZ(gpa, path) catch return null;
    defer gpa.free(z);
    var sx: linux.Statx = undefined;
    const rc = linux.statx(linux.AT.FDCWD, z.ptr, linux.AT.SYMLINK_NOFOLLOW, .{ .TYPE = true }, &sx);
    switch (linux.errno(rc)) {
        .SUCCESS => {},
        .NOENT, .NOTDIR => return null,
        else => |e| {
            last_errno = e;
            return error.SysError;
        },
    }
    return typeName(sx.mode);
}

/// The name `path.type` gives for the type bits of a file mode.
pub fn typeName(mode: u32) []const u8 {
    return switch (mode & linux.S.IFMT) {
        linux.S.IFREG => "file",
        linux.S.IFDIR => "dir",
        linux.S.IFLNK => "link",
        linux.S.IFBLK => "blockDevice",
        linux.S.IFCHR => "charDevice",
        linux.S.IFIFO => "pipe",
        linux.S.IFSOCK => "socket",
        else => "unknown",
    };
}

/// True when `path` is a regular file with any execute bit and we may run it.
pub fn isExecutable(gpa: std.mem.Allocator, path: []const u8) bool {
    if (kindOf(gpa, path) != .file) return false;
    const z = dupeZ(gpa, path) catch return false;
    defer gpa.free(z);
    return linux.errno(linux.access(z.ptr, 1)) == .SUCCESS;
}

pub fn readFile(gpa: std.mem.Allocator, path: []const u8) ![]u8 {
    const fd = try open(gpa, path, .{ .CLOEXEC = true }, 0);
    defer close(fd);
    return readAll(gpa, fd);
}

/// Up to `length` bytes of the file from `offset` on; fewer at the end of the file.
pub fn readAt(gpa: std.mem.Allocator, path: []const u8, offset: u64, length: usize) ![]u8 {
    const fd = try open(gpa, path, .{ .CLOEXEC = true }, 0);
    defer close(fd);
    if (offset > 0) _ = try check(linux.lseek(fd, @intCast(offset), linux.SEEK.SET));
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var buf: [65536]u8 = undefined;
    while (out.items.len < length) {
        const want = @min(buf.len, length - out.items.len);
        const n = try read(fd, buf[0..want]);
        if (n == 0) break;
        out.appendSlice(gpa, buf[0..n]) catch |e| {
            last_errno = .NOMEM;
            return e;
        };
    }
    return out.toOwnedSlice(gpa) catch |e| {
        last_errno = .NOMEM;
        return e;
    };
}

pub fn readAll(gpa: std.mem.Allocator, fd: fd_t) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var buf: [8192]u8 = undefined;
    while (true) {
        const n = try read(fd, &buf);
        if (n == 0) break;
        out.appendSlice(gpa, buf[0..n]) catch |e| {
            // Not a failed system call: say what it was for `errnoText`.
            last_errno = .NOMEM;
            return e;
        };
    }
    return out.toOwnedSlice(gpa) catch |e| {
        last_errno = .NOMEM;
        return e;
    };
}

pub fn writeFile(gpa: std.mem.Allocator, path: []const u8, data: []const u8, append: bool) !void {
    const fd = try open(gpa, path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = !append, .APPEND = append, .CLOEXEC = true }, 0o666);
    defer close(fd);
    try writeAll(fd, data);
}

/// Make the directory `path` (one level) with `mode`.
pub fn mkdir(gpa: std.mem.Allocator, path: []const u8, mode: linux.mode_t) Error!void {
    const z = dupeZ(gpa, path) catch {
        last_errno = .NOMEM;
        return error.SysError;
    };
    defer gpa.free(z);
    _ = try check(linux.mkdir(z.ptr, mode));
}

/// Make a named pipe at `path`.
pub fn mkfifo(gpa: std.mem.Allocator, path: []const u8, mode: linux.mode_t) Error!void {
    const z = dupeZ(gpa, path) catch {
        last_errno = .NOMEM;
        return error.SysError;
    };
    defer gpa.free(z);
    if (comptime builtin.os.tag == .linux) {
        _ = try check(linux.mknod(z.ptr, linux.S.IFIFO | mode, 0));
    } else {
        _ = try check(linux.mkfifo(z.ptr, mode));
    }
}

/// `chmod`: the permission bits of `path` (what a link points to, as chmod(1) does).
pub fn chmodPath(gpa: std.mem.Allocator, path: []const u8, mode: u32) Error!void {
    const z = dupeZ(gpa, path) catch return error.SysError;
    defer gpa.free(z);
    _ = try check(linux.chmod(z.ptr, @intCast(mode)));
}

/// `chown`: the owner and group of `path`; `unchanged` (all bits set) leaves one alone.
pub const unchanged: u32 = std.math.maxInt(u32);
pub fn chownPath(gpa: std.mem.Allocator, path: []const u8, uid: u32, gid: u32) Error!void {
    const z = dupeZ(gpa, path) catch return error.SysError;
    defer gpa.free(z);
    _ = try check(linux.chown(z.ptr, uid, gid));
}

/// Make the symbolic link `link`, which holds the text `target`.
pub fn symlinkPath(gpa: std.mem.Allocator, target: []const u8, link: []const u8) Error!void {
    const zt = dupeZ(gpa, target) catch return error.SysError;
    defer gpa.free(zt);
    const zl = dupeZ(gpa, link) catch return error.SysError;
    defer gpa.free(zl);
    _ = try check(linux.symlink(zt.ptr, zl.ptr));
}

/// What the symbolic link `path` holds (not followed).
pub fn readLinkPath(gpa: std.mem.Allocator, path: []const u8) Error![]u8 {
    const z = dupeZ(gpa, path) catch return error.SysError;
    defer gpa.free(z);
    var buf: [4096]u8 = undefined;
    const n = try check(linux.readlink(z.ptr, &buf, buf.len));
    if (n == buf.len) {
        last_errno = .NAMETOOLONG;
        return error.SysError;
    }
    return gpa.dupe(u8, buf[0..n]) catch {
        last_errno = .NOMEM;
        return error.SysError;
    };
}

/// `touch`: make the file `path` when it is not there, and set its access and modification times
/// to `seconds` since 1970, or to now when that is null.
pub fn touchPath(gpa: std.mem.Allocator, path: []const u8, seconds: ?i64) Error!void {
    const z = dupeZ(gpa, path) catch return error.SysError;
    defer gpa.free(z);
    const fd = open(gpa, path, .{ .ACCMODE = .WRONLY, .CREAT = true, .NOCTTY = true, .CLOEXEC = true }, 0o666) catch return error.SysError;
    close(fd);
    if (seconds) |sec| {
        const both = [2]linux.timespec{ .{ .sec = sec, .nsec = 0 }, .{ .sec = sec, .nsec = 0 } };
        _ = try check(linux.utimensat(linux.AT.FDCWD, z.ptr, &both, 0));
    } else {
        _ = try check(linux.utimensat(linux.AT.FDCWD, z.ptr, null, 0));
    }
}

/// Remove the file `path` (a link or a named pipe too); nothing when it is not there.
pub fn unlinkFile(gpa: std.mem.Allocator, path: []const u8) void {
    const z = dupeZ(gpa, path) catch return;
    defer gpa.free(z);
    _ = linux.unlink(z.ptr);
}

/// Remove the empty directory `path`; nothing when it is not there.
pub fn removeDir(gpa: std.mem.Allocator, path: []const u8) void {
    const z = dupeZ(gpa, path) catch return;
    defer gpa.free(z);
    _ = linux.rmdir(z.ptr);
}

/// Who owns the directory `path` and with what permission bits, a link not followed; null when it is not a directory.
pub fn dirOwner(gpa: std.mem.Allocator, path: []const u8) ?struct { uid: u32, mode: u32 } {
    const z = dupeZ(gpa, path) catch return null;
    defer gpa.free(z);
    var sx: linux.Statx = undefined;
    const rc = linux.statx(linux.AT.FDCWD, z.ptr, linux.AT.SYMLINK_NOFOLLOW, .{ .TYPE = true, .MODE = true, .UID = true }, &sx);
    if (linux.errno(rc) != .SUCCESS or sx.mode & linux.S.IFMT != linux.S.IFDIR) return null;
    return .{ .uid = sx.uid, .mode = sx.mode & 0o7777 };
}

/// Remove `path`: a file, a link (not followed), or a directory with all it
/// holds. Best effort: what cannot be removed is left.
pub fn removeTree(gpa: std.mem.Allocator, path: []const u8) void {
    const kind = (typeOf(gpa, path) catch return) orelse return;
    const z = dupeZ(gpa, path) catch return;
    defer gpa.free(z);
    if (!std.mem.eql(u8, kind, "dir")) {
        _ = linux.unlink(z.ptr);
        return;
    }
    _ = linux.chmod(z.ptr, 0o700);
    const names = listDir(gpa, path) catch &[_][]u8{};
    for (names) |name| {
        const child = std.fmt.allocPrint(gpa, "{s}/{s}", .{ path, name }) catch continue;
        removeTree(gpa, child);
    }
    _ = linux.rmdir(z.ptr);
}

/// Make the directory `path` and any missing parents; nothing to do when the directory is there.
pub fn mkdirAll(gpa: std.mem.Allocator, path: []const u8) Error!void {
    var p = path;
    while (p.len > 1 and p[p.len - 1] == '/') p = p[0 .. p.len - 1];
    mkdir(gpa, p, 0o777) catch |e| switch (last_errno) {
        // The BSDs answer a directory that is there (`/`) with EISDIR instead of EEXIST.
        .EXIST, .ISDIR => {
            if (kindOf(gpa, p) == .dir) return;
            last_errno = .EXIST;
            return e;
        },
        .NOENT => {
            const parent = std.fs.path.dirname(p) orelse return e;
            if (parent.len == 0) return e;
            try mkdirAll(gpa, parent);
            mkdir(gpa, p, 0o777) catch |e2| {
                if (last_errno == .EXIST and kindOf(gpa, p) == .dir) return;
                return e2;
            };
        },
        else => return e,
    };
}

/// Copy the contents of the file `src` to `dst`, replacing `dst`, which gets the permission bits of `src`.
pub fn copyFile(gpa: std.mem.Allocator, src: []const u8, dst: []const u8) Error!void {
    const zs = dupeZ(gpa, src) catch {
        last_errno = .NOMEM;
        return error.SysError;
    };
    defer gpa.free(zs);
    var sx: linux.Statx = undefined;
    _ = try check(linux.statx(linux.AT.FDCWD, zs.ptr, 0, .{ .TYPE = true, .MODE = true }, &sx));
    if (sx.mode & linux.S.IFMT == linux.S.IFDIR) {
        last_errno = .ISDIR;
        return error.SysError;
    }
    const from = open(gpa, src, .{ .CLOEXEC = true }, 0) catch return error.SysError;
    defer close(from);
    const to = open(gpa, dst, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, @intCast(sx.mode & 0o777)) catch return error.SysError;
    defer close(to);
    var buf: [65536]u8 = undefined;
    while (true) {
        const n = try read(from, &buf);
        if (n == 0) break;
        try writeAll(to, buf[0..n]);
    }
}

/// Rename `src` to `dst`, replacing a file there. Across file systems a file is copied and then removed.
pub fn moveFile(gpa: std.mem.Allocator, src: []const u8, dst: []const u8) Error!void {
    const zs = dupeZ(gpa, src) catch {
        last_errno = .NOMEM;
        return error.SysError;
    };
    defer gpa.free(zs);
    const zd = dupeZ(gpa, dst) catch {
        last_errno = .NOMEM;
        return error.SysError;
    };
    defer gpa.free(zd);
    _ = check(linux.rename(zs.ptr, zd.ptr)) catch |e| {
        if (last_errno != .XDEV) return e;
        const kind = (try typeOf(gpa, src)) orelse return e;
        if (!std.mem.eql(u8, kind, "file")) {
            last_errno = .XDEV;
            return e;
        }
        // A link at `dst` is replaced, as `rename` and `mv` do, never written through.
        if (try typeOf(gpa, dst)) |there| if (std.mem.eql(u8, there, "link")) {
            _ = try check(linux.unlink(zd.ptr));
        };
        try copyFile(gpa, src, dst);
        _ = try check(linux.unlink(zs.ptr));
    };
}

/// Remove the file or link `path`, or the empty directory `path`. Never what a directory holds.
pub fn removePath(gpa: std.mem.Allocator, path: []const u8) Error!void {
    const kind = (try typeOf(gpa, path)) orelse {
        last_errno = .NOENT;
        return error.SysError;
    };
    const z = dupeZ(gpa, path) catch {
        last_errno = .NOMEM;
        return error.SysError;
    };
    defer gpa.free(z);
    if (std.mem.eql(u8, kind, "dir")) {
        _ = try check(linux.rmdir(z.ptr));
    } else {
        _ = try check(linux.unlink(z.ptr));
    }
}

/// NetBSD keeps `readdir` for programs older than its 3.0 (a 32-bit inode number); the record layout std knows is `__readdir30`.
const readdir = if (builtin.os.tag == .netbsd) struct {
    extern "c" fn __readdir30(dir: *std.c.DIR) ?*std.c.dirent;
}.__readdir30 else std.c.readdir;

/// Names in directory `path` (no "." or ".."), unsorted.
pub fn listDir(gpa: std.mem.Allocator, path: []const u8) ![][]u8 {
    if (comptime builtin.os.tag != .linux) {
        // The BSDs lay a directory record out each their own way: ask the C library.
        const z = try dupeZ(gpa, path);
        defer gpa.free(z);
        const dir = std.c.opendir(z.ptr) orelse {
            last_errno = linux.errno(@bitCast(-@as(isize, std.c._errno().*)));
            return error.SysError;
        };
        defer _ = std.c.closedir(dir);
        var found: std.ArrayList([]u8) = .empty;
        while (readdir(dir)) |entry| {
            const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&entry.name)), 0);
            if (!std.mem.eql(u8, name, ".") and !std.mem.eql(u8, name, "..")) try found.append(gpa, try gpa.dupe(u8, name));
        }
        return found.toOwnedSlice(gpa);
    }
    const fd = try open(gpa, path, .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
    defer close(fd);
    var names: std.ArrayList([]u8) = .empty;
    var buf: [8192]u8 align(8) = undefined;
    while (true) {
        const n = try check(linux.getdents64(fd, &buf, buf.len));
        if (n == 0) break;
        var off: usize = 0;
        while (off < n) {
            const d: *align(1) linux.dirent64 = @ptrCast(&buf[off]);
            const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&buf[off + @offsetOf(linux.dirent64, "name")])), 0);
            if (!std.mem.eql(u8, name, ".") and !std.mem.eql(u8, name, "..")) {
                try names.append(gpa, try gpa.dupe(u8, name));
            }
            off += d.reclen;
        }
    }
    return names.toOwnedSlice(gpa);
}

pub fn hostName(gpa: std.mem.Allocator) ![]u8 {
    var u: linux.utsname = undefined;
    _ = try check(linux.uname(&u));
    return gpa.dupe(u8, std.mem.sliceTo(&u.nodename, 0));
}

pub fn getuid() u32 {
    return linux.getuid();
}

pub fn unixTime() i64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.REALTIME, &ts);
    return ts.sec;
}

pub fn isatty(fd: fd_t) bool {
    var t: linux.termios = undefined;
    return linux.errno(linux.tcgetattr(fd, &t)) == .SUCCESS;
}

/// The text of /etc/passwd or /etc/group. On macOS those files hold only the system accounts; the people
/// who log in are in the directory service, which only the C library asks (`getpwent`, `getgrent`), so
/// there the text is written from its answers in the same format.
pub fn accountFile(path: []const u8) ![]const u8 {
    if (builtin.os.tag != .macos) return readFile(mem_gpa(), path);
    var out: std.ArrayList(u8) = .empty;
    if (std.mem.eql(u8, path, "/etc/passwd")) {
        std.c.setpwent();
        defer std.c.endpwent();
        while (std.c.getpwent()) |pw| {
            const name = std.mem.span(pw.name orelse continue);
            try out.print(mem_gpa(), "{s}:*:{d}:{d}:{s}:{s}:{s}\n", .{ name, pw.uid, pw.gid, std.mem.span(pw.gecos orelse ""), std.mem.span(pw.dir orelse ""), std.mem.span(pw.shell orelse "") });
        }
        return out.items;
    }
    if (std.mem.eql(u8, path, "/etc/group")) {
        std.c.setgrent();
        defer std.c.endgrent();
        while (std.c.getgrent()) |gr| {
            const name = std.mem.span(gr.name orelse continue);
            try out.print(mem_gpa(), "{s}:*:{d}:", .{ name, gr.gid });
            var i: usize = 0;
            while (gr.mem[i]) |m| : (i += 1) try out.print(mem_gpa(), "{s}{s}", .{ if (i > 0) "," else "", std.mem.span(m) });
            try out.append(mem_gpa(), '\n');
        }
        return out.items;
    }
    return readFile(mem_gpa(), path);
}

/// Home directory of `name`, from /etc/passwd.
pub fn homeOf(name: []const u8) ?[]const u8 {
    const data = accountFile("/etc/passwd") catch return null;
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |line| {
        var f = std.mem.splitScalar(u8, line, ':');
        const n = f.next() orelse continue;
        if (!std.mem.eql(u8, n, name)) continue;
        _ = f.next();
        _ = f.next();
        _ = f.next();
        _ = f.next();
        return f.next();
    }
    return null;
}

/// User name for `uid`, from /etc/passwd.
pub fn userNameOf(uid: u32) ?[]const u8 {
    const data = accountFile("/etc/passwd") catch return null;
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |line| {
        var f = std.mem.splitScalar(u8, line, ':');
        const n = f.next() orelse continue;
        _ = f.next();
        const id = f.next() orelse continue;
        if ((std.fmt.parseInt(u32, id, 10) catch continue) == uid) return n;
    }
    return null;
}

fn mem_gpa() std.mem.Allocator {
    return @import("mem.zig").gpa;
}

/// Replace the contents of `path` so that it holds either the old data or the
/// new, never part: write a file beside it and rename that over it. A symbolic
/// link keeps pointing at the same file, and an existing file keeps its mode
/// and, when allowed, its owner.
pub fn writeAtomic(gpa: std.mem.Allocator, path: []const u8, data: []const u8) !void {
    // Follow links, so the rename replaces the file and not the link.
    var target: []const u8 = path;
    var hops: u8 = 0;
    while (true) : (hops += 1) {
        const z = try dupeZ(gpa, target);
        var buf: [4096]u8 = undefined;
        const rc = linux.readlink(z.ptr, &buf, buf.len);
        if (linux.errno(rc) != .SUCCESS) break;
        if (hops == 40 or rc == buf.len) {
            last_errno = .LOOP;
            return error.SysError;
        }
        const link = try gpa.dupe(u8, buf[0..rc]);
        target = if (link.len > 0 and link[0] == '/') link else if (std.fs.path.dirname(target)) |dir| try std.fs.path.join(gpa, &.{ dir, link }) else link;
    }

    var sx: linux.Statx = undefined;
    const tz = try dupeZ(gpa, target);
    const exists = linux.errno(linux.statx(linux.AT.FDCWD, tz.ptr, 0, .{ .TYPE = true, .MODE = true, .UID = true, .GID = true }, &sx)) == .SUCCESS;
    if (exists and sx.mode & linux.S.IFMT != linux.S.IFREG) {
        last_errno = if (sx.mode & linux.S.IFMT == linux.S.IFDIR) .ISDIR else .INVAL;
        return error.SysError;
    }

    var random: [6]u8 = undefined;
    _ = try check(linux.getrandom(&random, random.len, 0));
    for (&random) |*c| c.* = "abcdefghijklmnopqrstuvwxyz012345"[c.* % 32];
    const temp = try std.fmt.allocPrint(gpa, "{s}.dksh-{s}", .{ target, &random });
    const temp_z = try dupeZ(gpa, temp);
    // A new file gets the usual mode under the umask; a replacement starts
    // private and takes the old mode below.
    const fd = try open(gpa, temp, .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .CLOEXEC = true }, if (exists) 0o600 else 0o666);
    var open_fd = true;
    errdefer {
        if (open_fd) close(fd);
        _ = linux.unlink(temp_z.ptr);
    }
    var rest = data;
    while (rest.len > 0) {
        const rc = linux.write(fd, rest.ptr, rest.len);
        if (linux.errno(rc) == .INTR) continue;
        const n = try check(rc);
        rest = rest[n..];
    }
    if (exists) {
        _ = linux.fchown(fd, sx.uid, sx.gid); // fails for others' files unless root
        _ = try check(linux.fchmod(fd, @intCast(sx.mode & 0o7777)));
    }
    _ = try check(linux.fsync(fd));
    open_fd = false;
    close(fd);
    _ = try check(linux.rename(temp_z.ptr, tz.ptr));
}

/// Group name for `gid`, from /etc/group.
pub fn groupNameOf(gid: u32) ?[]const u8 {
    const data = accountFile("/etc/group") catch return null;
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |line| {
        var f = std.mem.splitScalar(u8, line, ':');
        const n = f.next() orelse continue;
        _ = f.next();
        const id = f.next() orelse continue;
        if ((std.fmt.parseInt(u32, id, 10) catch continue) == gid) return n;
    }
    return null;
}

/// A connected pair of Unix sockets, close on exec.
pub fn socketpair() Error![2]fd_t {
    var fds: [2]fd_t = undefined;
    _ = try check(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &fds));
    return fds;
}

/// The path of the running program, or an empty string.
/// How this program was started (argv[0]); set by `main`. Only OpenBSD, which has no way to ask the kernel,
/// needs it.
pub var argv0: []const u8 = "";
var self_path: ?[]const u8 = null;

/// The absolute path of this running program, or "" when the system cannot say. Each system has its own way:
/// Linux `/proc/self/exe`, FreeBSD and NetBSD a `sysctl`, macOS `_NSGetExecutablePath`, OpenBSD argv[0] and `PATH`.
pub fn selfPath(gpa: std.mem.Allocator) []const u8 {
    if (self_path) |p| return p;
    var buf: [4096]u8 = undefined;
    const found: []const u8 = switch (builtin.os.tag) {
        .linux => blk: {
            const rc = linux.readlink("/proc/self/exe", &buf, buf.len);
            break :blk if (linux.errno(rc) != .SUCCESS) "" else buf[0..rc];
        },
        .freebsd, .dragonfly => sysctlPath(&buf, &.{ 1, 14, 12, -1 }), // CTL_KERN, KERN_PROC, KERN_PROC_PATHNAME, this process
        .netbsd => sysctlPath(&buf, &.{ 1, 48, -1, 5 }), // CTL_KERN, KERN_PROC_ARGS, this process, KERN_PROC_PATHNAME
        .macos, .ios => blk: {
            var size: u32 = buf.len;
            if (darwin._NSGetExecutablePath(&buf, &size) != 0) break :blk "";
            break :blk std.mem.sliceTo(&buf, 0);
        },
        else => fromArgv0(gpa, &buf),
    };
    const kept = gpa.dupe(u8, found) catch return "";
    self_path = kept;
    return kept;
}

const darwin = struct {
    extern "c" fn _NSGetExecutablePath(buf: [*]u8, size: *u32) c_int;
};

fn sysctlPath(buf: *[4096]u8, mib: []const c_int) []const u8 {
    var len: usize = buf.len;
    if (std.c.sysctl(mib.ptr, @intCast(mib.len), buf, &len, null, 0) != 0 or len == 0) return "";
    return std.mem.sliceTo(buf[0..len], 0);
}

/// argv[0] made absolute: as it stands when it has a slash, otherwise the first match on `PATH`.
fn fromArgv0(gpa: std.mem.Allocator, buf: *[4096]u8) []const u8 {
    if (argv0.len == 0) return "";
    var candidate: [4096]u8 = undefined;
    if (std.mem.indexOfScalar(u8, argv0, '/') != null) {
        const z = dupeZ(gpa, argv0) catch return "";
        const r = std.c.realpath(z.ptr, buf) orelse return "";
        return std.mem.sliceTo(r, 0);
    }
    const path = std.mem.span(std.c.getenv("PATH") orelse return "");
    var dirs = std.mem.splitScalar(u8, path, ':');
    while (dirs.next()) |dir| {
        const full = std.fmt.bufPrintSentinel(&candidate, "{s}/{s}", .{ if (dir.len == 0) "." else dir, argv0 }, 0) catch continue;
        if (!isExecutable(gpa, full)) continue;
        const r = std.c.realpath(full.ptr, buf) orelse continue;
        return std.mem.sliceTo(r, 0);
    }
    return "";
}
