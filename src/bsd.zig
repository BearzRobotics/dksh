// SPDX-License-Identifier: GPL-2.0-or-later
//! The `std.os.linux` names, on the BSD family, over the C library. Grown by the compiler:
//! each name here is one dksh uses.
//!
//! Raw Linux calls return a `usize` that `errno` decodes (a small negative number is an error).
//! The C library returns -1 and sets `errno`. `ret` turns the second into the first, so a caller
//! cannot tell which system it is on.
const std = @import("std");
const builtin = @import("builtin");
const c = std.c;

pub const fd_t = c.fd_t;
pub const pid_t = c.pid_t;
pub const uid_t = c.uid_t;
pub const gid_t = c.gid_t;
pub const mode_t = c.mode_t;
pub const clockid_t = c.clockid_t;
pub const E = c.E;
pub const SIG = c.SIG;
pub const O = c.O;
pub const AT = c.AT;
pub const T = c.T;
pub const S = c.S;
/// `fcntl` commands. `DUPFD_CLOEXEC` has a different number on each system (and `std.c` lacks it on OpenBSD).
pub const F = struct {
    pub const GETFD: i32 = 1;
    pub const SETFD: i32 = 2;
    pub const SETFL: i32 = 4;
    pub const DUPFD_CLOEXEC: i32 = switch (@import("builtin").os.tag) {
        .freebsd, .dragonfly => 17,
        .netbsd => 12,
        .openbsd => 10,
        .macos, .ios => 67,
        else => @compileError("F.DUPFD_CLOEXEC: unknown system"),
    };
};
pub const SEEK = c.SEEK;
pub const POLL = c.POLL;
pub const SA = c.SA;
pub const AF = c.AF;
pub const SOCK = c.SOCK;
pub const V = c.V;
pub const timespec = c.timespec;
pub const termios = c.termios;
pub const winsize = c.winsize;
pub const pollfd = c.pollfd;
/// `rlim_t` is 64 bits on every 64-bit BSD; the C library names it signed, Linux unsigned.
pub const rlimit = extern struct { cur: u64, max: u64 };
pub const rlimit_resource = c.rlimit_resource;
pub const sigset_t = c.sigset_t;
pub const siginfo_t = c.siginfo_t;
pub const Sigaction = c.Sigaction;

/// W: the wait status macros, as functions of the status word.
pub const W = struct {
    pub const NOHANG: u32 = 1;
    pub const UNTRACED: u32 = 2;
    pub const CONTINUED: u32 = switch (builtin.os.tag) {
        .netbsd, .macos => 0x10,
        .openbsd => 8,
        else => 4, // FreeBSD, DragonFly
    };
    pub fn IFEXITED(s: u32) bool {
        return (s & 0o177) == 0;
    }
    pub fn EXITSTATUS(s: u32) u8 {
        return @truncate((s >> 8) & 0xff);
    }
    pub fn IFSIGNALED(s: u32) bool {
        const t = s & 0o177;
        return t != 0o177 and t != 0;
    }
    pub fn TERMSIG(s: u32) SIG {
        return @enumFromInt(s & 0o177);
    }
    pub fn IFSTOPPED(s: u32) bool {
        return (s & 0xff) == 0o177;
    }
    pub fn STOPSIG(s: u32) SIG {
        return @enumFromInt((s >> 8) & 0xff);
    }
};

pub fn errno(rc: usize) E {
    const signed: isize = @bitCast(rc);
    return if (signed > -4096 and signed < 0) @enumFromInt(@as(u16, @intCast(-signed))) else .SUCCESS;
}

/// The C library's answer as a raw-call answer.
fn ret(rc: anytype) usize {
    const signed: isize = @intCast(rc);
    if (signed == -1) {
        const e: isize = c._errno().*;
        return @bitCast(-e);
    }
    return @bitCast(signed);
}

pub fn getpid() pid_t {
    return c.getpid();
}
pub fn getppid() pid_t {
    return c.getppid();
}
pub fn getuid() uid_t {
    return c.getuid();
}
pub fn getgid() gid_t {
    return c.getgid();
}

pub fn write(fd: fd_t, buf: [*]const u8, count: usize) usize {
    return ret(c.write(fd, buf, count));
}
pub fn read(fd: fd_t, buf: [*]u8, count: usize) usize {
    return ret(c.read(fd, buf, count));
}
pub fn close(fd: fd_t) usize {
    return ret(c.close(fd));
}
pub fn kill(pid: pid_t, sig: SIG) usize {
    return ret(c.kill(pid, sig));
}
pub fn exit_group(status: u8) noreturn {
    c._exit(status);
}

pub fn getrandom(buf: [*]u8, len: usize, flags: u32) usize {
    _ = flags;
    c.arc4random_buf(buf, len);
    return len;
}

pub fn clock_gettime(clk: clockid_t, ts: *timespec) usize {
    return ret(c.clock_gettime(clk, ts));
}
pub fn nanosleep(req: *const timespec, rem: ?*timespec) usize {
    return ret(c.nanosleep(req, rem));
}

pub const SYS = enum { umask, getpgid, getsid };
pub fn syscall1(n: SYS, a: usize) usize {
    switch (n) {
        .umask => return c.umask(@intCast(a)),
        .getpgid => return ret(raw.getpgid(@intCast(a))),
        .getsid => return ret(raw.getsid(@intCast(a))),
    }
}

const libc_pty = struct {
    extern "c" fn posix_openpt(flags: c_int) c_int;
    extern "c" fn grantpt(fd: c_int) c_int;
    extern "c" fn unlockpt(fd: c_int) c_int;
    extern "c" fn ptsname(fd: c_int) ?[*:0]const u8;
};
/// A new pseudo-terminal master (`posix_openpt`, read and write, never the controlling terminal).
pub fn ptyMaster() usize {
    const flags: O = .{ .ACCMODE = .RDWR, .NOCTTY = true };
    return ret(libc_pty.posix_openpt(@bitCast(flags)));
}
pub fn grantpt(fd: fd_t) usize {
    return ret(libc_pty.grantpt(fd));
}
pub fn unlockpt(fd: fd_t) usize {
    return ret(libc_pty.unlockpt(fd));
}
pub fn ptsname(fd: fd_t) ?[*:0]const u8 {
    return libc_pty.ptsname(fd);
}

pub fn open(path: [*:0]const u8, flags: O, mode: mode_t) usize {
    return ret(c.open(path, flags, mode));
}
pub fn mkdir(path: [*:0]const u8, mode: mode_t) usize {
    return ret(c.mkdir(path, mode));
}
const libc_fifo = struct {
    extern "c" fn mkfifo(path: [*:0]const u8, mode: mode_t) c_int;
};
pub fn mkfifo(path: [*:0]const u8, mode: mode_t) usize {
    return ret(libc_fifo.mkfifo(path, mode));
}
pub fn rmdir(path: [*:0]const u8) usize {
    return ret(c.rmdir(path));
}
pub fn unlink(path: [*:0]const u8) usize {
    return ret(c.unlink(path));
}
pub fn rename(a: [*:0]const u8, b: [*:0]const u8) usize {
    return ret(c.rename(a, b));
}
pub fn chdir(path: [*:0]const u8) usize {
    return ret(c.chdir(path));
}
pub fn chmod(path: [*:0]const u8, mode: mode_t) usize {
    return ret(c.chmod(path, mode));
}
pub fn fchmod(fd: fd_t, mode: mode_t) usize {
    return ret(c.fchmod(fd, mode));
}
pub fn fchown(fd: fd_t, uid: uid_t, gid: gid_t) usize {
    return ret(c.fchown(fd, uid, gid));
}
pub fn fsync(fd: fd_t) usize {
    return ret(c.fsync(fd));
}
pub fn access(path: [*:0]const u8, mode: u32) usize {
    return ret(c.access(path, mode));
}
pub fn readlink(path: [*:0]const u8, buf: [*]u8, len: usize) usize {
    return ret(c.readlink(path, buf, len));
}
pub fn symlink(existing: [*:0]const u8, new: [*:0]const u8) usize {
    return ret(c.symlink(existing, new));
}
pub fn chown(path: [*:0]const u8, owner: uid_t, group: gid_t) usize {
    return ret(c.fchownat(c.AT.FDCWD, path, owner, group, 0));
}
pub fn utimensat(dirfd: fd_t, path: ?[*:0]const u8, times: ?*const [2]timespec, flags: u32) usize {
    return ret(c.utimensat(dirfd, path.?, times, flags));
}
pub fn getcwd(buf: [*]u8, len: usize) usize {
    _ = c.getcwd(buf, len) orelse return ret(@as(isize, -1));
    return std.mem.len(@as([*:0]const u8, @ptrCast(buf))) + 1; // like Linux: the length with the NUL
}
pub fn dup(fd: fd_t) usize {
    return ret(c.dup(fd));
}
pub fn dup2(old: fd_t, new: fd_t) usize {
    return ret(c.dup2(old, new));
}
pub fn lseek(fd: fd_t, off: i64, whence: usize) usize {
    return ret(c.lseek(fd, off, @intCast(whence)));
}
pub fn fcntl(fd: fd_t, cmd: i32, arg: usize) usize {
    return ret(c.fcntl(fd, cmd, arg));
}
pub fn ioctl(fd: fd_t, req: u32, arg: usize) usize {
    // Every one of these systems (macOS too, as Zig declares it) takes the request as a signed int, and requests
    // such as TIOCSWINSZ set the top bit: the same 32 bits.
    return ret(c.ioctl(fd, @bitCast(req), arg));
}
pub fn poll(fds: [*]pollfd, n: usize, timeout: i32) usize {
    return ret(c.poll(fds, @intCast(n), timeout));
}
pub fn pipe2(fds: *[2]fd_t, flags: O) usize {
    if (comptime builtin.os.tag.isDarwin()) {
        // macOS has no pipe2: make the pipe, then set the flags on both ends.
        if (c.pipe(fds) != 0) return ret(@as(isize, -1));
        for (fds) |fd| {
            if (flags.CLOEXEC) _ = c.fcntl(fd, F.SETFD, @as(usize, 1));
            if (flags.NONBLOCK) _ = c.fcntl(fd, 4, @as(usize, 0x4)); // F_SETFL, O_NONBLOCK
        }
        return 0;
    }
    return ret(c.pipe2(fds, flags));
}
pub fn socketpair(domain: i32, sock_type: i32, protocol: i32, fds: *[2]i32) usize {
    return ret(c.socketpair(@intCast(domain), @intCast(sock_type), @intCast(protocol), fds));
}
pub fn setpgid(pid: pid_t, pgid: pid_t) usize {
    return ret(c.setpgid(pid, pgid));
}
pub fn setsid() usize {
    return ret(c.setsid());
}
/// Linux's `tcgetpgrp` writes the group through a pointer, as the ioctl does.
pub fn tcgetpgrp(fd: fd_t, pgrp: *pid_t) usize {
    const g = raw.tcgetpgrp(fd);
    if (g < 0) return ret(@as(isize, -1));
    pgrp.* = g;
    return 0;
}
pub fn tcsetpgrp(fd: fd_t, pgrp: *const pid_t) usize {
    return ret(raw.tcsetpgrp(fd, pgrp.*));
}
pub fn tcgetattr(fd: fd_t, t: *termios) usize {
    return ret(c.tcgetattr(fd, t));
}
pub fn tcsetattr(fd: fd_t, act: anytype, t: *const termios) usize {
    return ret(c.tcsetattr(fd, act, t));
}
pub fn fork() usize {
    return ret(c.fork());
}
pub fn execve(path: [*:0]const u8, argv: [*:null]const ?[*:0]const u8, envp: [*:null]const ?[*:0]const u8) usize {
    return ret(c.execve(path, argv, envp));
}
pub fn waitpid(pid: pid_t, status: *i32, flags: u32) usize {
    return ret(c.waitpid(pid, status, @intCast(flags)));
}
/// C functions std.c does not declare for every BSD.
const raw = struct {
    extern "c" fn getgroups(n: c_int, list: [*]gid_t) c_int;
    extern "c" fn uname(u: *utsname) c_int;
    extern "c" fn __xuname(nmln: c_int, u: *utsname) c_int;
    extern "c" fn setitimer(which: c_int, new: *const itimerval, old: ?*itimerval) c_int;
    extern "c" fn madvise(addr: *anyopaque, len: usize, advice: c_int) c_int;
    extern "c" fn mprotect(addr: *anyopaque, len: usize, prot: c_int) c_int;
    extern "c" fn tcgetpgrp(fd: c_int) pid_t;
    extern "c" fn tcsetpgrp(fd: c_int, pgrp: pid_t) c_int;
    extern "c" fn getpgid(pid: pid_t) pid_t;
    extern "c" fn getsid(pid: pid_t) pid_t;
    extern "c" fn mkstemp(template: [*:0]u8) c_int;
};

pub fn getgroups(n: usize, list: [*]gid_t) usize {
    return ret(raw.getgroups(@intCast(n), list));
}

/// The fields every BSD names alike; each is a fixed array of 256 bytes.
pub const utsname = extern struct { sysname: [256]u8, nodename: [256]u8, release: [256]u8, version: [256]u8, machine: [256]u8 };
pub fn uname(u: *utsname) usize {
    // FreeBSD's `uname` is the old interface with 32-byte fields; `__xuname` takes the size the system uses today.
    if (comptime builtin.os.tag == .freebsd) return ret(raw.__xuname(256, u));
    return ret(raw.uname(u));
}
pub fn getrlimit(res: rlimit_resource, lim: *rlimit) usize {
    return ret(c.getrlimit(res, @ptrCast(lim)));
}
pub fn setrlimit(res: rlimit_resource, lim: *const rlimit) usize {
    return ret(c.setrlimit(res, @ptrCast(lim)));
}
pub fn flock(fd: fd_t, op: i32) usize {
    return ret(c.flock(fd, op));
}
pub fn sigemptyset() sigset_t {
    return std.mem.zeroes(sigset_t);
}
pub fn sigaddset(set: *sigset_t, sig: SIG) void {
    const n: u32 = @intFromEnum(sig) - 1;
    if (comptime @TypeOf(set.*) == u32) { // OpenBSD: the set is one word
        set.* |= @as(u32, 1) << @intCast(n);
    } else {
        set.__bits[n / 32] |= @as(u32, 1) << @intCast(n % 32);
    }
}
pub fn sigaction(sig: SIG, act: ?*const Sigaction, old: ?*Sigaction) usize {
    return ret(c.sigaction(sig, act, old));
}
pub fn sigprocmask(how: u32, set: ?*const sigset_t, old: ?*sigset_t) usize {
    return ret(c.sigprocmask(@intCast(how), set, old));
}

pub fn munmap(p: [*]const u8, len: usize) usize {
    return ret(c.munmap(@ptrCast(@alignCast(p)), len));
}

pub const itimerval = extern struct { interval: c.timeval, value: c.timeval };
pub fn setitimer(which: i32, new: *const itimerval, old: ?*itimerval) usize {
    return ret(raw.setitimer(which, new, old));
}

/// mmap with the Linux flag names; the numbers are the BSD ones.
pub const PROT = struct { READ: bool = false, WRITE: bool = false, EXEC: bool = false };
pub const MAP = struct {
    TYPE: enum { PRIVATE, SHARED } = .PRIVATE,
    ANONYMOUS: bool = false,
    NORESERVE: bool = false,
    /// Memory a stack pointer may point into. OpenBSD kills a process whose stack pointer is anywhere else.
    STACK: bool = false,
};
fn protBits(p: PROT) c_int {
    return (if (p.READ) @as(c_int, 1) else 0) | (if (p.WRITE) @as(c_int, 2) else 0) | (if (p.EXEC) @as(c_int, 4) else 0);
}
pub fn mmap(addr: ?[*]u8, len: usize, prot: PROT, flags: MAP, fd: fd_t, off: i64) usize {
    var f: c_int = if (flags.TYPE == .SHARED) 0x1 else 0x2;
    if (flags.ANONYMOUS) f |= 0x1000; // MAP_ANON on every BSD
    if (flags.STACK and builtin.os.tag == .openbsd) f |= 0x4000; // MAP_STACK (FreeBSD's and NetBSD's mean something else)
    const p = c.mmap(@ptrCast(@alignCast(addr)), len, .{ .READ = prot.READ, .WRITE = prot.WRITE, .EXEC = prot.EXEC }, @bitCast(f), fd, off);
    if (@intFromPtr(p) == std.math.maxInt(usize)) return ret(@as(isize, -1));
    return @intFromPtr(p);
}
pub fn mprotect(addr: [*]u8, len: usize, prot: PROT) usize {
    return ret(raw.mprotect(addr, len, protBits(prot)));
}
pub fn madvise(addr: [*]u8, len: usize, advice: i32) usize {
    return ret(raw.madvise(addr, len, advice));
}

pub const MFD = struct {
    pub const CLOEXEC: u32 = 1;
};
/// An unnamed file in memory or on disk: a temporary file with its name removed at once.
pub fn memfd_create(_: [*:0]const u8, _: u32) usize {
    var tmpl = "/tmp/dksh-mem.XXXXXX\x00".*;
    const fd = raw.mkstemp(@ptrCast(&tmpl));
    if (fd < 0) return ret(@as(isize, -1));
    _ = c.unlink(@ptrCast(&tmpl));
    _ = c.fcntl(fd, F.SETFD, @as(usize, 1)); // close on exec
    return @intCast(fd);
}

pub const statx_timestamp = struct { sec: i64, nsec: u32 };
pub const STATX = struct {
    TYPE: bool = false,
    MODE: bool = false,
    NLINK: bool = false,
    UID: bool = false,
    GID: bool = false,
    ATIME: bool = false,
    MTIME: bool = false,
    CTIME: bool = false,
    INO: bool = false,
    SIZE: bool = false,
};
/// The part of Linux's `statx` result dksh reads, filled from `fstatat`.
pub const Statx = struct {
    mode: u32,
    uid: u32,
    gid: u32,
    nlink: u32,
    ino: u64,
    size: u64,
    dev_major: u32,
    dev_minor: u32,
    atime: statx_timestamp,
    mtime: statx_timestamp,
    ctime: statx_timestamp,
};
fn stamp(ts: c.timespec) statx_timestamp {
    return .{ .sec = @intCast(ts.sec), .nsec = @intCast(ts.nsec) };
}
/// A device number as an unsigned value of its own width: macOS's `dev_t` is a signed 32-bit number that is
/// negative for devices such as /dev/null, so it cannot go through `@intCast`.
fn deviceBits(dev: anytype) u64 {
    const DevT = @TypeOf(dev);
    return @as(@Int(.unsigned, @typeInfo(DevT).int.bits), @bitCast(dev));
}
fn deviceMajor(dev: anytype) u32 {
    const d = deviceBits(dev);
    // macOS keeps the major number in the top byte of 32 bits; the others in bits 8..19 (NetBSD, FreeBSD).
    return if (builtin.os.tag.isDarwin()) @intCast((d >> 24) & 0xff) else @intCast((d >> 8) & 0xfff);
}
fn deviceMinor(dev: anytype) u32 {
    const d = deviceBits(dev);
    return if (builtin.os.tag.isDarwin()) @intCast(d & 0xffffff) else @intCast(d & 0xff);
}
pub fn statx(dirfd: i32, path: [*:0]const u8, flags: u32, _: STATX, out: *Statx) usize {
    var st: c.Stat = undefined;
    // std.c picks `fstatat$INODE64` on Intel macOS; the plain symbol there fills the old 32-bit-inode layout.
    const rc = c.fstatat(dirfd, path, &st, @intCast(flags));
    if (rc != 0) return ret(@as(isize, -1));
    out.* = .{
        .mode = @intCast(st.mode),
        .uid = @intCast(st.uid),
        .gid = @intCast(st.gid),
        .nlink = @intCast(st.nlink),
        .ino = @intCast(st.ino),
        .size = @intCast(st.size),
        .dev_major = deviceMajor(st.dev),
        .dev_minor = deviceMinor(st.dev),
        .atime = stamp(if (@hasField(c.Stat, "atim")) st.atim else st.atimespec),
        .mtime = stamp(if (@hasField(c.Stat, "mtim")) st.mtim else st.mtimespec),
        .ctime = stamp(if (@hasField(c.Stat, "ctim")) st.ctim else st.ctimespec),
    };
    return 0;
}
