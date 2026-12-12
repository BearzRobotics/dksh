// SPDX-License-Identifier: GPL-2.0-or-later
//! The operating system layer's one door (docs/PORTING.md).
//!
//! `linux` is the set of system calls, constants and structures the rest of dksh uses,
//! under the names `std.os.linux` gives them. On Linux it is exactly `std.os.linux`, called
//! without a C library (SPEC 4.2). On the BSDs it is `bsd.zig`: the same names and the same
//! way of returning (a result that `errno` decodes), built over the system's C library,
//! because those systems do not promise stable raw system calls.

const builtin = @import("builtin");
const std = @import("std");

pub const linux = switch (builtin.os.tag) {
    .linux => std.os.linux,
    else => @import("bsd.zig"),
};
