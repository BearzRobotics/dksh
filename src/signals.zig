// SPDX-License-Identifier: GPL-2.0-or-later
//! Signal traps for scripts (`trap("INT", fn)`). The handler only records
//! that a signal arrived; the interpreter runs the script's function between
//! statements, where it is safe to run arbitrary code.

const std = @import("std");
const builtin = @import("builtin");
const linux = @import("os.zig").linux;

/// Bit n set = signal n arrived and has not been handled yet.
pub var pending: u32 = 0;

fn handler(sig: linux.SIG) callconv(.c) void {
    _ = @atomicRmw(u32, &pending, .Or, @as(u32, 1) << @intCast(@backingInt(sig)), .monotonic);
}

pub fn anyPending() bool {
    return @atomicLoad(u32, &pending, .monotonic) != 0;
}

const int_bit = @as(u32, 1) << @intCast(@backingInt(linux.SIG.INT));

pub fn interruptPending() bool {
    return @atomicLoad(u32, &pending, .monotonic) & int_bit != 0;
}

/// A Ctrl-C that only the foreground job received: act on it as our own.
pub fn noteInterrupt() void {
    _ = @atomicRmw(u32, &pending, .Or, int_bit, .monotonic);
}

pub fn clearInterrupt() void {
    _ = @atomicRmw(u32, &pending, .And, ~int_bit, .monotonic);
}

/// Take and clear the set of pending signals.
pub fn takePending() u32 {
    return @atomicRmw(u32, &pending, .Xchg, 0, .monotonic);
}

const Named = struct { name: []const u8, sig: linux.SIG };

/// Signal names dksh knows. `PWR` is Linux's; the BSDs have no such signal (they have INFO and EMT instead).
pub const names = common_names ++ if (builtin.os.tag == .linux) [_]Named{.{ .name = "PWR", .sig = .PWR }} else [_]Named{.{ .name = "INFO", .sig = .INFO }};

const common_names = [_]Named{
    .{ .name = "HUP", .sig = .HUP },
    .{ .name = "INT", .sig = .INT },
    .{ .name = "QUIT", .sig = .QUIT },
    .{ .name = "USR1", .sig = .USR1 },
    .{ .name = "USR2", .sig = .USR2 },
    .{ .name = "PIPE", .sig = .PIPE },
    .{ .name = "ALRM", .sig = .ALRM },
    .{ .name = "TERM", .sig = .TERM },
    .{ .name = "CHLD", .sig = .CHLD },
    .{ .name = "CONT", .sig = .CONT },
    .{ .name = "TSTP", .sig = .TSTP },
    .{ .name = "WINCH", .sig = .WINCH },
    .{ .name = "KILL", .sig = .KILL },
    .{ .name = "STOP", .sig = .STOP },
    .{ .name = "ILL", .sig = .ILL },
    .{ .name = "TRAP", .sig = .TRAP },
    .{ .name = "ABRT", .sig = .ABRT },
    .{ .name = "BUS", .sig = .BUS },
    .{ .name = "FPE", .sig = .FPE },
    .{ .name = "SEGV", .sig = .SEGV },
    .{ .name = "TTIN", .sig = .TTIN },
    .{ .name = "TTOU", .sig = .TTOU },
    .{ .name = "URG", .sig = .URG },
    .{ .name = "XCPU", .sig = .XCPU },
    .{ .name = "XFSZ", .sig = .XFSZ },
    .{ .name = "VTALRM", .sig = .VTALRM },
    .{ .name = "PROF", .sig = .PROF },
    .{ .name = "IO", .sig = .IO },
    .{ .name = "SYS", .sig = .SYS },
};

/// "INT", "SIGINT" or a number.
pub fn parse(text: []const u8) ?linux.SIG {
    var t = text;
    if (std.mem.startsWith(u8, t, "SIG")) t = t[3..];
    for (names) |n| if (std.mem.eql(u8, n.name, t)) return n.sig;
    const num = std.fmt.parseInt(u8, t, 10) catch return null;
    if (num == 0 or num >= 32) return null;
    return @fromBackingInt(@intCast(num));
}

pub fn nameOf(sig: linux.SIG) []const u8 {
    for (names) |n| if (n.sig == sig) return n.name;
    return "?";
}

pub const Disposition = enum { catch_, default, ignore };

pub fn set(sig: linux.SIG, d: Disposition) void {
    const act: linux.Sigaction = .{
        .handler = .{ .handler = switch (d) {
            .catch_ => handler,
            .default => linux.SIG.DFL,
            .ignore => linux.SIG.IGN,
        } },
        .mask = linux.sigemptyset(),
        .flags = 0,
    };
    _ = linux.sigaction(sig, &act, null);
}
