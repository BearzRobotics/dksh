// SPDX-License-Identifier: GPL-2.0-or-later
//! What `sys.cpuCount`, `sys.memory`, `sys.uptime`, `sys.loadavg` and `sys.mounts` read from /proc on Linux,
//! for the BSDs and macOS: from sysctl and the C library. Every function says "unknown" (null) rather than
//! guess, and sysinfo.zig turns that into the same map the Linux code gives, with null for a fact the
//! system does not have.
//!
//! The record layouts below were taken from the headers of FreeBSD 15 and NetBSD 11 (offsetof, run on the
//! systems) and are written out here because Zig's std does not carry them. OpenBSD and macOS are marked.

const std = @import("std");
const builtin = @import("builtin");
const c = std.c;

const os = builtin.os.tag;

pub const Memory = struct { total: ?u64 = null, free: ?u64 = null, available: ?u64 = null, swap_total: ?u64 = null, swap_free: ?u64 = null };
pub const Mount = struct { device: []const u8, mountpoint: []const u8, fstype: []const u8, options: []const u8 };

// ------------------------------------------------------------------ sysctl

fn byMib(mib: []const c_int, buf: []u8) ?usize {
    var len: usize = buf.len;
    if (c.sysctl(mib.ptr, @intCast(mib.len), buf.ptr, &len, null, 0) != 0) return null;
    return len;
}

fn mibInt(comptime T: type, mib: []const c_int) ?T {
    var v: [8]u8 align(8) = undefined;
    const n = byMib(mib, v[0..@sizeOf(T)]) orelse return null;
    if (n != @sizeOf(T)) return null;
    return std.mem.bytesToValue(T, v[0..@sizeOf(T)]);
}

/// A number by its sysctl name (FreeBSD, NetBSD and macOS have names; OpenBSD does not).
fn named(comptime T: type, name: [:0]const u8) ?T {
    if (os == .openbsd) return null;
    var v: [8]u8 align(8) = undefined;
    var len: usize = @sizeOf(T);
    if (c.sysctlbyname(name.ptr, &v, &len, null, 0) != 0 or len != @sizeOf(T)) return null;
    return std.mem.bytesToValue(T, v[0..@sizeOf(T)]);
}

const CTL_KERN = 1;
const CTL_VM = 2;
const CTL_HW = 6;
const HW_NCPU = 3;

// --------------------------------------------------------------------- cpus

pub fn cpuCount() ?u32 {
    const online: ?c_int = switch (os) {
        .netbsd => mibInt(c_int, &.{ CTL_HW, 16 }), // HW_NCPUONLINE
        .openbsd => mibInt(c_int, &.{ CTL_HW, 25 }), // HW_NCPUONLINE
        else => null,
    };
    const n = online orelse mibInt(c_int, &.{ CTL_HW, HW_NCPU }) orelse return null;
    return if (n > 0) @intCast(n) else null;
}

// ------------------------------------------------------------------ memory

pub fn memory() ?Memory {
    var m: Memory = .{};
    switch (os) {
        .freebsd => {
            const ps: u64 = named(u32, "vm.stats.vm.v_page_size") orelse 4096;
            m.total = named(u64, "hw.physmem");
            if (named(u32, "vm.stats.vm.v_free_count")) |f| m.free = f * ps;
            if (m.free) |f| m.available = f + (@as(u64, named(u32, "vm.stats.vm.v_inactive_count") orelse 0)) * ps;
            // One record per swap device: pages in all, pages in use (xswdev: nblks at 20, used at 24).
            var mib: [4]c_int = undefined;
            var miblen: usize = 2;
            if (c.sysctlnametomib("vm.swap_info", &mib[0], &miblen) == 0 and miblen == 2) {
                var total: u64 = 0;
                var used: u64 = 0;
                var i: c_int = 0;
                while (i < 64) : (i += 1) {
                    mib[2] = i;
                    var rec: [64]u8 align(8) = undefined;
                    const got = byMib(mib[0..3], &rec) orelse break;
                    if (got < 28) break;
                    total += std.mem.readInt(u32, rec[20..24], builtin.cpu.arch.endian());
                    used += std.mem.readInt(u32, rec[24..28], builtin.cpu.arch.endian());
                }
                m.swap_total = total * ps;
                m.swap_free = (total -| used) * ps;
            }
        },
        .netbsd => {
            // struct uvmexp_sysctl: int64 fields. pagesize 0, npages 24, free 32, active 40, inactive 48,
            // filepages 576, swpages 136, swpginuse 144.
            var buf: [1024]u8 align(8) = undefined;
            const n = byMib(&.{ CTL_VM, 5 }, &buf) orelse return null; // VM_UVMEXP2
            if (n < 584) return null;
            const f = struct {
                fn at(b: []const u8, off: usize) u64 {
                    return @intCast(@max(0, std.mem.readInt(i64, b[off..][0..8], builtin.cpu.arch.endian())));
                }
            }.at;
            const ps = f(&buf, 0);
            m.total = f(&buf, 24) * ps;
            m.free = f(&buf, 32) * ps;
            m.available = (f(&buf, 32) + f(&buf, 48)) * ps; // free and inactive pages
            m.swap_total = f(&buf, 136) * ps;
            m.swap_free = (f(&buf, 136) -| f(&buf, 144)) * ps;
        },
        .openbsd => {
            // struct uvmexp (sysctl vm.uvmexp, {CTL_VM, 4}), int32 fields, measured on OpenBSD 8.0:
            // pagesize 0, npages 12, free 16, inactive 24, swpages 104, swpginuse 108.
            var buf: [512]u8 align(8) = undefined;
            const n = byMib(&.{ CTL_VM, 4 }, &buf) orelse return null;
            if (n < 112) return null;
            const f = struct {
                fn at(b: []const u8, off: usize) u64 {
                    return @intCast(@max(0, std.mem.readInt(i32, b[off..][0..4], builtin.cpu.arch.endian())));
                }
            }.at;
            const ps = f(&buf, 0);
            m.total = f(&buf, 12) * ps;
            m.free = f(&buf, 16) * ps;
            m.available = (f(&buf, 16) + f(&buf, 24)) * ps; // free and inactive pages
            m.swap_total = f(&buf, 104) * ps;
            m.swap_free = (f(&buf, 104) -| f(&buf, 108)) * ps;
        },
        .macos => {
            m.total = named(u64, "hw.memsize");
            const ps: u64 = named(u32, "vm.pagesize") orelse @as(u64, named(u32, "hw.pagesize") orelse 16384);
            if (named(u32, "vm.page_free_count")) |f| m.free = f * ps;
            if (m.free) |f| m.available = f + (@as(u64, named(u32, "vm.page_speculative_count") orelse 0)) * ps;
            // struct xsw_usage { u64 total, avail, used; u32 pagesize; bool encrypted }
            var v: [32]u8 align(8) = undefined;
            var len: usize = v.len;
            if (c.sysctlbyname("vm.swapusage", &v, &len, null, 0) == 0 and len >= 24) {
                m.swap_total = std.mem.readInt(u64, v[0..8], builtin.cpu.arch.endian());
                m.swap_free = std.mem.readInt(u64, v[8..16], builtin.cpu.arch.endian());
            }
        },
        else => return null,
    }
    return if (m.total == null) null else m;
}

// ------------------------------------------------------------------ uptime

/// Seconds since the system started: the clock now minus kern.boottime.
pub fn uptime() ?f64 {
    const id: c_int = if (os == .netbsd) 83 else 21; // KERN_BOOTTIME
    var tv: [16]u8 align(8) = undefined;
    const n = byMib(&.{ CTL_KERN, id }, &tv) orelse return null;
    if (n < 16) return null;
    const e = builtin.cpu.arch.endian();
    const sec: i64 = std.mem.readInt(i64, tv[0..8], e);
    // The fraction is microseconds (a timeval: FreeBSD, OpenBSD, macOS) or, on NetBSD, nanoseconds (a timespec);
    // an i32 or an i64, so the low word either way.
    const frac: i64 = std.mem.readInt(i32, tv[8..12], e);
    const per_second: f64 = if (os == .netbsd) 1e9 else 1e6;
    var now: c.timespec = undefined;
    if (c.clock_gettime(.REALTIME, &now) != 0) return null;
    const secs = @as(f64, @floatFromInt(now.sec - sec)) + (@as(f64, @floatFromInt(now.nsec)) / 1e9 - @as(f64, @floatFromInt(frac)) / per_second);
    return if (secs >= 0) secs else null;
}

// ----------------------------------------------------------------- loadavg

extern "c" fn getloadavg(loadavg: [*]f64, nelem: c_int) c_int;

pub fn loadavg() ?[3]f64 {
    var l: [3]f64 = undefined;
    return if (getloadavg(&l, 3) == 3) l else null;
}

// ------------------------------------------------------------------ mounts

extern "c" fn getmntinfo(mntbufp: *?[*]u8, flags: c_int) c_int;
extern "c" fn __getmntinfo90(mntbufp: *?[*]u8, flags: c_int) c_int;
extern "c" fn @"getmntinfo$INODE64"(mntbufp: *?[*]u8, flags: c_int) c_int;

const Layout = struct { size: usize, flags_at: usize, flags_wide: bool, fstype_at: usize, fstype_len: usize, on_at: usize, from_at: usize };

const layout: ?Layout = switch (os) {
    .freebsd => .{ .size = 2344, .flags_at = 8, .flags_wide = true, .fstype_at = 280, .fstype_len = 16, .on_at = 1320, .from_at = 296 },
    .netbsd => .{ .size = 3296, .flags_at = 0, .flags_wide = true, .fstype_at = 192, .fstype_len = 32, .on_at = 224, .from_at = 1248 },
    // OpenBSD 8.0: 32-bit f_flags at 0; f_fstypename[16] at 120, f_mntonname[90] at 136, f_mntfromname[90] at 226.
    .openbsd => .{ .size = 568, .flags_at = 0, .flags_wide = false, .fstype_at = 120, .fstype_len = 16, .on_at = 136, .from_at = 226 },
    .macos => .{ .size = 2168, .flags_at = 64, .flags_wide = false, .fstype_at = 72, .fstype_len = 16, .on_at = 88, .from_at = 1112 },
    else => null,
};

fn cstr(b: []const u8) []const u8 {
    return std.mem.sliceTo(b, 0);
}

/// Mount flags that mean the same on every system here.
fn options(gpa: std.mem.Allocator, flags: u64) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(gpa, if (flags & 0x1 != 0) "ro" else "rw") catch @panic("out of memory");
    const more = [_]struct { bit: u64, name: []const u8 }{
        .{ .bit = 0x2, .name = "sync" },
        .{ .bit = 0x4, .name = "noexec" },
        .{ .bit = 0x8, .name = "nosuid" },
        .{ .bit = switch (os) {
            .freebsd, .macos => 0x10000000,
            .netbsd => 0x4000000,
            .openbsd => 0x8000,
            else => 0,
        }, .name = "noatime" },
        .{ .bit = if (os == .freebsd) 0 else 0x10, .name = "nodev" },
    };
    for (more) |o| if (o.bit != 0 and flags & o.bit != 0) {
        out.append(gpa, ',') catch @panic("out of memory");
        out.appendSlice(gpa, o.name) catch @panic("out of memory");
    };
    return out.items;
}

pub fn mounts(gpa: std.mem.Allocator) ?[]Mount {
    const l = layout orelse return null;
    var buf: ?[*]u8 = null;
    const n: c_int = switch (os) {
        .netbsd => __getmntinfo90(&buf, 2),
        .macos => if (builtin.cpu.arch == .x86_64) @"getmntinfo$INODE64"(&buf, 2) else getmntinfo(&buf, 2),
        else => getmntinfo(&buf, 2),
    }; // MNT_NOWAIT
    if (n <= 0 or buf == null) return null;
    const e = builtin.cpu.arch.endian();
    var out: std.ArrayList(Mount) = .empty;
    var i: usize = 0;
    while (i < @as(usize, @intCast(n))) : (i += 1) {
        const rec = buf.?[i * l.size ..][0..l.size];
        const flags: u64 = if (l.flags_wide) std.mem.readInt(u64, rec[l.flags_at..][0..8], e) else std.mem.readInt(u32, rec[l.flags_at..][0..4], e);
        out.append(gpa, .{
            .device = gpa.dupe(u8, cstr(rec[l.from_at..@min(rec.len, l.from_at + 1024)])) catch @panic("out of memory"),
            .mountpoint = gpa.dupe(u8, cstr(rec[l.on_at..@min(rec.len, l.on_at + 1024)])) catch @panic("out of memory"),
            .fstype = gpa.dupe(u8, cstr(rec[l.fstype_at..][0..l.fstype_len])) catch @panic("out of memory"),
            .options = options(gpa, flags),
        }) catch @panic("out of memory");
    }
    return out.items;
}
