// SPDX-License-Identifier: GPL-2.0-or-later
//! Stacks for producers (`yield`) and the switch between them. See
//! docs/decisions/0001-producers.md.
//!
//! A switch saves the callee-saved registers on the old stack, stores its stack
//! pointer, and restores the same from the new stack. Everything else is
//! already saved by the compiler, since the switch is an ordinary call to it.

const std = @import("std");
const builtin = @import("builtin");
const linux = @import("os.zig").linux;

const stack_size: usize = 10 << 20;
const guard_size: usize = 64 << 10;
const map_size = guard_size + stack_size;
/// Room kept below the last function call, for what runs inside it.
pub const stack_margin: usize = 512 << 10;

/// Lowest address calls on the main stack should reach: set once by `setMainFloor` at the start of the program, so
/// that code that recurses on its input (the parser) can stop before the system's limit does it with a crash.
pub var main_floor: usize = 0;

/// Work out `main_floor` from the stack limit of the process; call it from the outermost function.
pub fn setMainFloor(frame: usize) void {
    var limit: usize = 8 << 20;
    var r: linux.rlimit = undefined;
    if (linux.errno(linux.getrlimit(.STACK, &r)) == .SUCCESS) limit = @intCast(@min(r.cur, 256 << 20));
    main_floor = frame -| (limit -| @min(stack_margin, limit / 4));
}

/// The lowest address the running stack's calls should reach, or 0 when unknown.
pub fn currentFloor() usize {
    if (current.base != 0) return current.floor();
    return main_floor;
}

/// The registered name of the builtin that is running (null while script code runs): `Interp.raise` puts it
/// in front of a message that lacks it. Each coroutine has its own, so a producer's builtin does not name an
/// error of the script that consumes it.
pub var native_name: ?[]const u8 = null;

pub const Coro = struct {
    native: ?[]const u8 = null,
    /// Saved stack pointer while this one is not running.
    sp: usize = 0,
    /// Start of the mapping (the guard), 0 for the main stack.
    base: usize = 0,
    /// Who to switch back to.
    caller: *Coro = undefined,
    prev: ?*Coro = null,
    next: ?*Coro = null,
    entry: *const fn (*anyopaque) void = undefined,
    arg: *anyopaque = undefined,
    finished: bool = false,

    /// Lowest address calls on this stack should reach.
    pub fn floor(c: *const Coro) usize {
        return c.base + guard_size + stack_margin;
    }

    pub fn top(c: *const Coro) usize {
        return c.base + map_size;
    }
};

pub var main_stack: Coro = .{};
/// The stack now running.
pub var current: *Coro = &main_stack;
/// Every stack made by `create` and not yet destroyed.
var live: ?*Coro = null;

var spare: [4]usize = @splat(0);
var spare_len: usize = 0;

/// `switchRegisters(save_sp, new_sp)`. Naked, so it is exactly these
/// instructions; arguments arrive in the C calling convention's registers.
fn switchCode() callconv(.naked) void {
    switch (builtin.cpu.arch) {
        .x86_64 => asm volatile (
            \\pushq %%rbp
            \\pushq %%rbx
            \\pushq %%r12
            \\pushq %%r13
            \\pushq %%r14
            \\pushq %%r15
            \\movq %%rsp, (%%rdi)
            \\movq %%rsi, %%rsp
            \\popq %%r15
            \\popq %%r14
            \\popq %%r13
            \\popq %%r12
            \\popq %%rbx
            \\popq %%rbp
            \\retq
        ),
        .aarch64 => asm volatile (
            \\sub sp, sp, #160
            \\stp x19, x20, [sp, #0]
            \\stp x21, x22, [sp, #16]
            \\stp x23, x24, [sp, #32]
            \\stp x25, x26, [sp, #48]
            \\stp x27, x28, [sp, #64]
            \\stp x29, x30, [sp, #80]
            \\stp d8, d9, [sp, #96]
            \\stp d10, d11, [sp, #112]
            \\stp d12, d13, [sp, #128]
            \\stp d14, d15, [sp, #144]
            \\mov x9, sp
            \\str x9, [x0]
            \\mov sp, x1
            \\ldp x19, x20, [sp, #0]
            \\ldp x21, x22, [sp, #16]
            \\ldp x23, x24, [sp, #32]
            \\ldp x25, x26, [sp, #48]
            \\ldp x27, x28, [sp, #64]
            \\ldp x29, x30, [sp, #80]
            \\ldp d8, d9, [sp, #96]
            \\ldp d10, d11, [sp, #112]
            \\ldp d12, d13, [sp, #128]
            \\ldp d14, d15, [sp, #144]
            \\add sp, sp, #160
            \\ret
        ),
        else => @compileError("coro: unsupported architecture"),
    }
}

fn switchRegisters(save_sp: *usize, new_sp: usize) void {
    const f: *const fn (*usize, usize) callconv(.c) void = @ptrCast(&switchCode);
    f(save_sp, new_sp);
}

/// First code run on a new stack.
fn start() callconv(.c) noreturn {
    const c = current;
    c.entry(c.arg);
    c.finished = true;
    leave();
    unreachable; // a finished stack is never entered again
}

fn mapStack() ?usize {
    if (spare_len > 0) {
        spare_len -= 1;
        return spare[spare_len];
    }
    const rc = linux.mmap(null, map_size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true, .NORESERVE = true, .STACK = @import("builtin").os.tag == .openbsd }, -1, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    if (linux.errno(linux.mprotect(@ptrFromInt(rc), guard_size, .{})) != .SUCCESS) {
        _ = linux.munmap(@ptrFromInt(rc), map_size);
        return null;
    }
    return rc;
}

/// Prepare `c` to run `entry(arg)` at its first `enter`. `c` must stay at the
/// same address, in memory the collector scans, until `destroy`.
pub fn create(c: *Coro, entry: *const fn (*anyopaque) void, arg: *anyopaque) error{OutOfMemory}!void {
    const base = mapStack() orelse return error.OutOfMemory;
    c.* = .{ .base = base, .entry = entry, .arg = arg };
    const end = c.top();
    // Build the frame `switchCode` expects, returning into `start`.
    switch (builtin.cpu.arch) {
        .x86_64 => {
            // After `ret`, rsp is 8 below a 16-byte boundary, as after a call.
            const words: [*]usize = @ptrFromInt(end - 8 * 8);
            @memset(words[0..8], 0);
            words[6] = @intFromPtr(&start);
            c.sp = @intFromPtr(words);
        },
        .aarch64 => {
            const words: [*]usize = @ptrFromInt(end - 160);
            @memset(words[0..20], 0);
            words[11] = @intFromPtr(&start); // x30
            c.sp = @intFromPtr(words);
        },
        else => unreachable,
    }
    c.next = live;
    if (live) |l| l.prev = c;
    live = c;
}

/// Run `c` until it calls `leave` or its entry function returns.
pub fn enter(c: *Coro) void {
    const from = current;
    c.caller = from;
    current = c;
    from.native = native_name;
    native_name = c.native;
    switchRegisters(&from.sp, c.sp);
}

/// Switch back to whoever entered the current stack.
pub fn leave() void {
    const c = current;
    current = c.caller;
    c.native = native_name;
    native_name = current.native;
    switchRegisters(&c.sp, current.sp);
}

/// Release the stack of a finished coroutine.
pub fn destroy(c: *Coro) void {
    std.debug.assert(c != current and c.finished);
    if (c.prev) |p| p.next = c.next else live = c.next;
    if (c.next) |n| n.prev = c.prev;
    if (spare_len < spare.len) {
        spare[spare_len] = c.base;
        spare_len += 1;
    } else _ = linux.munmap(@ptrFromInt(c.base), map_size);
    c.base = 0;
}

/// For the collector: every stack except the running one, as address ranges.
pub fn scanSuspended(main_top: usize, scan: *const fn (usize, usize) void) void {
    if (current != &main_stack and main_top > main_stack.sp) scan(main_stack.sp, main_top);
    var it = live;
    while (it) |c| : (it = c.next) {
        if (c != current) scan(c.sp, c.top());
    }
}

test "switching keeps both stacks and their locals" {
    const State = struct {
        got: u32 = 0,
        fn run(arg: *anyopaque) void {
            const s: *@This() = @ptrCast(@alignCast(arg));
            var local: u32 = 1;
            while (local <= 3) : (local += 1) {
                s.got = local * 10;
                leave();
            }
        }
    };
    var state: State = .{};
    var c: Coro = .{};
    try create(&c, State.run, &state);
    var seen: u32 = 0;
    while (true) {
        enter(&c);
        if (c.finished) break;
        seen += state.got;
    }
    destroy(&c);
    try std.testing.expectEqual(@as(u32, 60), seen);
}
