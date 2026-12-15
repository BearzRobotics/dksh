// SPDX-License-Identifier: GPL-2.0-or-later
//! Facts about the system that dksh reads for a script: `sys.os`, `sys.which`,
//! `sys.arch`, `sys.kernel`, `sys.cpuCount`, `sys.memory`, `sys.uptime`,
//! `sys.loadavg`, `sys.ppid`, `sys.mounts`, and the file-system functions
//! `path.stat`, `path.abs` and `path.expand`.
//!
//! On Linux this file reads /proc, /sys and /etc/os-release. On the BSDs and macOS the same facts come from
//! bsdinfo.zig (sysctl and the C library) and the result has the same shape, with null for a fact the system
//! does not have. The text parsing of the other new groups (envfile, ini, table) and the text-only path
//! functions (pathx.zig) do not depend on it.

const std = @import("std");
const builtin = @import("builtin");
const linux = @import("os.zig").linux;
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const bsdinfo = @import("bsdinfo.zig");
const value = @import("value.zig");
const datetime = @import("datetime.zig");
const cdpath = @import("cdpath.zig");
const envfile = @import("envfile.zig");
const pathx = @import("pathx.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;

fn str(s: []const u8) Value {
    return .{ .str = s };
}

fn needStr(ip: *Interp, v: Value, span: Span, what: []const u8) Error![]const u8 {
    if (v != .str) return ip.raise(span, "{s} must be a string, got {s}", .{ what, v.typeName() });
    return v.str;
}

fn envText(ip: *Interp, name: []const u8) []const u8 {
    const v = ip.env_map.get(name) orelse return "";
    return if (v == .str) v.str else "";
}

/// The current directory as `cwd()` gives it (links kept while PWD is right).
fn cwdOf(ip: *Interp, span: Span) Error![]const u8 {
    const pwd: ?[]const u8 = if (ip.env_map.get("PWD")) |v| (if (v == .str) v.str else null) else null;
    return cdpath.logical(mem.gpa, pwd) catch ip.raise(span, "cannot read the current directory: {s}", .{sys.errnoText()});
}

fn readProc(ip: *Interp, path: []const u8, span: Span) Error![]const u8 {
    return sys.readFile(mem.gpa, path) catch ip.raiseFile(span, path, "cannot read {s}: {s}", .{ path, sys.errnoText() });
}

fn clampInt(n: u64) Value {
    return .{ .int = std.math.cast(i64, n) orelse std.math.maxInt(i64) };
}

// ---------------------------------------------------------------------- os

const os_release_files = [_][]const u8{ "/etc/os-release", "/usr/lib/os-release" };

fn osField(entries: []const envfile.Entry, key: []const u8) ?[]const u8 {
    var found: ?[]const u8 = null;
    for (entries) |e| if (std.mem.eql(u8, e.key, key)) {
        found = e.value;
    };
    return found;
}

fn optStr(s: ?[]const u8) Value {
    return if (s) |t| str(t) else .null_;
}

/// The map `sys.os()` gives for the text of an os-release file.
pub fn osFromText(ip: *Interp, text: []const u8, file: []const u8, span: Span) Error!Value {
    var entries: std.ArrayList(envfile.Entry) = .empty;
    var failure: envfile.Failure = .{};
    if (!envfile.parse(mem.gpa, text, &entries, &failure)) {
        return ip.raiseFile(span, file, "cannot read {s}: line {d}: {s}", .{ file, failure.line, failure.message });
    }
    const m = Value.newMap();
    m.put("id", optStr(osField(entries.items, "ID")));
    m.put("name", optStr(osField(entries.items, "NAME")));
    const like = Value.newArray();
    if (osField(entries.items, "ID_LIKE")) |l| {
        var it = std.mem.tokenizeAny(u8, l, " \t");
        while (it.next()) |w| like.items.append(mem.gpa, str(w)) catch @panic("out of memory");
    }
    m.put("like", .{ .array = like });
    m.put("version", optStr(osField(entries.items, "VERSION")));
    m.put("versionId", optStr(osField(entries.items, "VERSION_ID")));
    m.put("pretty", optStr(osField(entries.items, "PRETTY_NAME")));
    m.put("codename", optStr(osField(entries.items, "VERSION_CODENAME")));
    return .{ .map = m };
}

/// The BSDs and macOS have no os-release file (FreeBSD has had one only lately): say what uname says.
fn osFromUname() Value {
    var u: linux.utsname = undefined;
    _ = linux.uname(&u);
    const sysname = std.mem.sliceTo(&u.sysname, 0);
    const release = mem.dupe(std.mem.sliceTo(&u.release, 0));
    const id: []const u8, const name: []const u8 = if (std.mem.eql(u8, sysname, "Darwin")) .{ "macos", "macOS" } else .{ mem.dupe(lowerAscii(sysname)), mem.dupe(sysname) };
    const m = Value.newMap();
    m.put("id", str(id));
    m.put("name", str(name));
    m.put("like", .{ .array = Value.newArray() });
    m.put("version", str(release));
    m.put("versionId", str(mem.dupe(release[0 .. std.mem.indexOfScalar(u8, release, '-') orelse release.len])));
    m.put("pretty", str(mem.print("{s} {s}", .{ name, release })));
    m.put("codename", .null_);
    return .{ .map = m };
}

fn lowerAscii(s: []const u8) []const u8 {
    const out = mem.gpa.alloc(u8, s.len) catch @panic("out of memory");
    for (s, 0..) |ch, i| out[i] = std.ascii.toLower(ch);
    return out;
}

/// sys.os(): the operating system, from /etc/os-release.
pub fn os(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = args;
    for (os_release_files) |file| {
        const text = sys.readFile(mem.gpa, file) catch continue;
        return osFromText(ip, text, file, span);
    }
    if (builtin.os.tag != .linux) return osFromUname();
    return ip.raise(span, "cannot find /etc/os-release or /usr/lib/os-release", .{});
}

// ------------------------------------------------------------------- which

/// sys.which(name): the first executable file called `name` on PATH, or null.
pub fn which(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const name = try needStr(ip, args[0], span, "sys.which: the name");
    if (name.len == 0) return .null_;
    const cwd = try cwdOf(ip, span);
    if (std.mem.indexOfScalar(u8, name, '/') != null) {
        const full = pathx.absolute(mem.gpa, cwd, name);
        return if (sys.isExecutable(mem.gpa, full)) str(full) else .null_;
    }
    var dirs = std.mem.splitScalar(u8, envText(ip, "PATH"), ':');
    while (dirs.next()) |dir| {
        const d = if (dir.len == 0) "." else dir;
        const candidate = pathx.absolute(mem.gpa, cwd, mem.print("{s}/{s}", .{ d, name }));
        if (sys.isExecutable(mem.gpa, candidate)) return str(candidate);
    }
    return .null_;
}

// ------------------------------------------------------------ uname, ppid

/// sys.platform(): what this dksh was built for, fixed when it was compiled. `sys.os()` says what is
/// installed on the machine; this says what the program running the script is. A script
/// that must act differently on Linux and on a BSD asks this one.
pub fn platform(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = ip;
    _ = args;
    _ = span;
    const m = Value.newMap();
    m.put("os", str(@tagName(builtin.os.tag)));
    m.put("arch", str(@tagName(builtin.cpu.arch)));
    m.put("abi", str(@tagName(builtin.abi)));
    m.put("libc", .{ .bool_ = builtin.link_libc });
    return .{ .map = m };
}

pub fn arch(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = ip;
    _ = args;
    _ = span;
    var u: linux.utsname = undefined;
    _ = linux.uname(&u);
    return str(archName(std.mem.sliceTo(&u.machine, 0)));
}

/// The machine type in the words of Zig's CPU architectures, which is what `sys.platform().arch`
/// says: `x86_64`, `aarch64`, `x86`, `arm`, `riscv64`, `powerpc64le`, `s390x`, `loongarch64`,
/// `mips64`, `sparc64` and so on. `uname` says the same thing differently from system to system
/// (`amd64` and `arm64` on the BSDs and macOS, `i686`, `armv7l`, `ppc64le` on Linux); a machine
/// type not in the table is passed on as `uname` gave it.
const machine_names = [_][2][]const u8{
    .{ "amd64", "x86_64" },        .{ "x86_64", "x86_64" },           .{ "x86-64", "x86_64" },
    .{ "i86pc", "x86" },           .{ "i386", "x86" },                .{ "i486", "x86" },
    .{ "i586", "x86" },            .{ "i686", "x86" },                .{ "arm64", "aarch64" },
    .{ "aarch64", "aarch64" },     .{ "aarch64_be", "aarch64_be" },   .{ "arm", "arm" },
    .{ "armv5tel", "arm" },        .{ "armv6l", "arm" },              .{ "armv7", "arm" },
    .{ "armv7l", "arm" },          .{ "armv8l", "arm" },              .{ "armv6", "arm" },
    .{ "armeb", "armeb" },         .{ "armv7b", "armeb" },            .{ "riscv", "riscv64" },
    .{ "riscv32", "riscv32" },     .{ "riscv64", "riscv64" },         .{ "ppc", "powerpc" },
    .{ "powerpc", "powerpc" },     .{ "ppcle", "powerpcle" },         .{ "ppc64", "powerpc64" },
    .{ "powerpc64", "powerpc64" }, .{ "ppc64le", "powerpc64le" },     .{ "powerpc64le", "powerpc64le" },
    .{ "s390x", "s390x" },         .{ "loongarch64", "loongarch64" }, .{ "loongarch32", "loongarch32" },
    .{ "mips", "mips" },           .{ "mipsel", "mipsel" },           .{ "mips64", "mips64" },
    .{ "mips64el", "mips64el" },   .{ "sparc", "sparc" },             .{ "sparc64", "sparc64" },
    .{ "sun4u", "sparc64" },       .{ "sun4v", "sparc64" },           .{ "m68k", "m68k" },
    .{ "alpha", "alpha" },         .{ "sh", "sh" },                   .{ "sh4", "sh" },
    .{ "parisc", "hppa" },         .{ "parisc64", "hppa64" },         .{ "arc", "arc" },
    .{ "csky", "csky" },           .{ "microblaze", "microblaze" },   .{ "or1k", "or1k" },
    .{ "xtensa", "xtensa" },       .{ "hexagon", "hexagon" },
};

fn archName(machine: []const u8) []const u8 {
    for (machine_names) |pair| {
        if (std.mem.eql(u8, machine, pair[0])) return pair[1];
    }
    return mem.dupe(machine);
}

pub fn kernel(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = ip;
    _ = args;
    _ = span;
    var u: linux.utsname = undefined;
    _ = linux.uname(&u);
    return str(mem.dupe(std.mem.sliceTo(&u.release, 0)));
}

pub fn ppid(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = ip;
    _ = args;
    _ = span;
    return .{ .int = linux.getppid() };
}

// ---------------------------------------------------------------- cpuCount

/// How many numbers a CPU list such as "0-3,5,7-8" names.
pub fn countRanges(list: []const u8) usize {
    var n: usize = 0;
    var it = std.mem.tokenizeScalar(u8, std.mem.trim(u8, list, " \t\r\n"), ',');
    while (it.next()) |part| {
        if (std.mem.indexOfScalar(u8, part, '-')) |dash| {
            const a = std.fmt.parseInt(usize, part[0..dash], 10) catch continue;
            const b = std.fmt.parseInt(usize, part[dash + 1 ..], 10) catch continue;
            if (b >= a) n += b - a + 1;
        } else {
            _ = std.fmt.parseInt(usize, part, 10) catch continue;
            n += 1;
        }
    }
    return n;
}

fn countProcessors(text: []const u8) usize {
    var n: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |l| if (std.mem.startsWith(u8, l, "processor")) {
        n += 1;
    };
    return n;
}

/// sys.cpuCount(): processors that are online.
pub fn cpuCount(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = ip;
    _ = args;
    _ = span;
    if (builtin.os.tag != .linux) return .{ .int = bsdinfo.cpuCount() orelse 1 };
    if (sys.readFile(mem.gpa, "/sys/devices/system/cpu/online")) |text| {
        const n = countRanges(text);
        if (n > 0) return .{ .int = @intCast(n) };
    } else |_| {}
    if (sys.readFile(mem.gpa, "/proc/cpuinfo")) |text| {
        const n = countProcessors(text);
        if (n > 0) return .{ .int = @intCast(n) };
    } else |_| {}
    return .{ .int = 1 };
}

// ------------------------------------------------------------------ memory

/// The value of `name:` in /proc/meminfo text, in bytes ("MemTotal: 123 kB").
pub fn meminfoBytes(text: []const u8, name: []const u8) ?u64 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |l| {
        if (!std.mem.startsWith(u8, l, name) or l.len <= name.len or l[name.len] != ':') continue;
        var f = std.mem.tokenizeAny(u8, l[name.len + 1 ..], " \t");
        const num = std.fmt.parseInt(u64, f.next() orelse return null, 10) catch return null;
        const unit = f.next() orelse return num;
        if (std.mem.eql(u8, unit, "kB")) return num *| 1024;
        return num;
    }
    return null;
}

fn optBytes(v: ?u64) Value {
    return if (v) |n| clampInt(n) else .null_;
}

/// sys.memory(): {total, free, available, swapTotal, swapFree} in bytes.
pub fn memory(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = args;
    if (builtin.os.tag != .linux) {
        const b = bsdinfo.memory() orelse return ip.raise(span, "cannot read the memory figures of this system", .{});
        const bm = Value.newMap();
        bm.put("total", optBytes(b.total));
        bm.put("free", optBytes(b.free));
        bm.put("available", optBytes(b.available));
        bm.put("swapTotal", optBytes(b.swap_total));
        bm.put("swapFree", optBytes(b.swap_free));
        return .{ .map = bm };
    }
    const text = try readProc(ip, "/proc/meminfo", span);
    const m = Value.newMap();
    m.put("total", optBytes(meminfoBytes(text, "MemTotal")));
    m.put("free", optBytes(meminfoBytes(text, "MemFree")));
    m.put("available", optBytes(meminfoBytes(text, "MemAvailable")));
    m.put("swapTotal", optBytes(meminfoBytes(text, "SwapTotal")));
    m.put("swapFree", optBytes(meminfoBytes(text, "SwapFree")));
    return .{ .map = m };
}

// ------------------------------------------------------- uptime, loadavg

/// The n-th white-space separated number of `text`.
pub fn numberAt(text: []const u8, n: usize) ?f64 {
    var it = std.mem.tokenizeAny(u8, text, " \t\r\n");
    var i: usize = 0;
    while (it.next()) |w| : (i += 1) {
        if (i == n) return std.fmt.parseFloat(f64, w) catch null;
    }
    return null;
}

pub fn uptime(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = args;
    if (builtin.os.tag != .linux) return .{ .float = bsdinfo.uptime() orelse return ip.raise(span, "cannot read the boot time of this system", .{}) };
    const text = try readProc(ip, "/proc/uptime", span);
    return .{ .float = numberAt(text, 0) orelse return ip.raise(span, "cannot read /proc/uptime: unexpected text", .{}) };
}

pub fn loadavg(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = args;
    const names = [_][]const u8{ "one", "five", "fifteen" };
    if (builtin.os.tag != .linux) {
        const l = bsdinfo.loadavg() orelse return ip.raise(span, "cannot read the load average of this system", .{});
        const lm = Value.newMap();
        for (names, 0..) |n, i| lm.put(n, .{ .float = l[i] });
        return .{ .map = lm };
    }
    const text = try readProc(ip, "/proc/loadavg", span);
    const m = Value.newMap();
    for (names, 0..) |n, i| {
        m.put(n, .{ .float = numberAt(text, i) orelse return ip.raise(span, "cannot read /proc/loadavg: unexpected text", .{}) });
    }
    return .{ .map = m };
}

// ------------------------------------------------------------------ mounts

/// `\040`-style escapes of /proc/self/mounts turned back into characters.
pub fn decodeOctal(gpa: std.mem.Allocator, s: []const u8) []const u8 {
    if (std.mem.indexOfScalar(u8, s, '\\') == null) return s;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] == '\\' and i + 3 < s.len + 0 and isOct(s[i + 1]) and isOct(s[i + 2]) and isOct(s[i + 3])) {
            const v = (@as(u16, s[i + 1] - '0') << 6) | (@as(u16, s[i + 2] - '0') << 3) | (s[i + 3] - '0');
            out.append(gpa, @truncate(v)) catch @panic("out of memory");
            i += 4;
        } else {
            out.append(gpa, s[i]) catch @panic("out of memory");
            i += 1;
        }
    }
    return out.items;
}

fn isOct(c: u8) bool {
    return c >= '0' and c <= '7';
}

pub const Mount = struct { device: []const u8, mountpoint: []const u8, fstype: []const u8, options: []const u8 };

/// One line of /proc/self/mounts, or null for a line that is not one.
pub fn parseMount(gpa: std.mem.Allocator, line: []const u8) ?Mount {
    var f = std.mem.tokenizeScalar(u8, line, ' ');
    const dev = f.next() orelse return null;
    const mp = f.next() orelse return null;
    const ty = f.next() orelse return null;
    const opts = f.next() orelse return null;
    return .{ .device = decodeOctal(gpa, dev), .mountpoint = decodeOctal(gpa, mp), .fstype = decodeOctal(gpa, ty), .options = decodeOctal(gpa, opts) };
}

pub fn mounts(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = args;
    if (builtin.os.tag != .linux) {
        const list = bsdinfo.mounts(mem.gpa) orelse return ip.raise(span, "cannot read the mounted file systems of this system", .{});
        const bout = Value.newArray();
        for (list) |mt| {
            const m = Value.newMap();
            m.put("device", str(mt.device));
            m.put("mountpoint", str(mt.mountpoint));
            m.put("type", str(mt.fstype));
            m.put("options", str(mt.options));
            bout.items.append(mem.gpa, .{ .map = m }) catch @panic("out of memory");
        }
        return .{ .array = bout };
    }
    const text = try readProc(ip, "/proc/self/mounts", span);
    const out = Value.newArray();
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |l| {
        const mt = parseMount(mem.gpa, l) orelse continue;
        const m = Value.newMap();
        m.put("device", str(mt.device));
        m.put("mountpoint", str(mt.mountpoint));
        m.put("type", str(mt.fstype));
        m.put("options", str(mt.options));
        out.items.append(mem.gpa, .{ .map = m }) catch @panic("out of memory");
    }
    return .{ .array = out };
}

// -------------------------------------------------------------- path.abs

/// path.abs(p): absolute and clean, from the current directory.
pub fn pathAbs(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const p = try needStr(ip, args[0], span, "path.abs: the path");
    return str(pathx.absolute(mem.gpa, try cwdOf(ip, span), p));
}

/// `path.clean(p)`: `p` with `.`, repeated slashes and what `..` cancels removed, without making it absolute.
/// A relative path keeps the `..` it cannot cancel; an empty result is `.`.
pub fn pathClean(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const p = try needStr(ip, args[0], span, "path.clean: the path");
    const absolute = p.len > 0 and p[0] == '/';
    var parts: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, p, '/');
    while (it.next()) |c| {
        if (c.len == 0 or std.mem.eql(u8, c, ".")) continue;
        if (std.mem.eql(u8, c, "..")) {
            if (parts.items.len > 0 and !std.mem.eql(u8, parts.items[parts.items.len - 1], "..")) {
                _ = parts.pop();
            } else if (!absolute) parts.append(mem.gpa, c) catch @panic("out of memory");
            continue;
        }
        parts.append(mem.gpa, c) catch @panic("out of memory");
    }
    var out: std.ArrayList(u8) = .empty;
    if (absolute) out.append(mem.gpa, '/') catch @panic("out of memory");
    for (parts.items, 0..) |c, i| {
        if (i > 0) out.append(mem.gpa, '/') catch @panic("out of memory");
        out.appendSlice(mem.gpa, c) catch @panic("out of memory");
    }
    if (out.items.len == 0) return str(".");
    return str(out.items);
}

/// `path.relative(p, base)`: how to get to `p` from the directory `base`; both are made absolute first
/// (against the current directory), without looking at symbolic links.
pub fn pathRelative(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const cwd = try cwdOf(ip, span);
    const p = pathx.absolute(mem.gpa, cwd, try needStr(ip, args[0], span, "path.relative: the path"));
    const base = pathx.absolute(mem.gpa, cwd, try needStr(ip, args[1], span, "path.relative: the base"));
    var a: std.ArrayList([]const u8) = .empty;
    var b: std.ArrayList([]const u8) = .empty;
    var ia = std.mem.tokenizeScalar(u8, p, '/');
    while (ia.next()) |c| a.append(mem.gpa, c) catch @panic("out of memory");
    var ib = std.mem.tokenizeScalar(u8, base, '/');
    while (ib.next()) |c| b.append(mem.gpa, c) catch @panic("out of memory");
    var common: usize = 0;
    while (common < a.items.len and common < b.items.len and std.mem.eql(u8, a.items[common], b.items[common])) common += 1;
    var out: std.ArrayList(u8) = .empty;
    var first = true;
    for (b.items[common..]) |_| {
        if (!first) out.append(mem.gpa, '/') catch @panic("out of memory");
        out.appendSlice(mem.gpa, "..") catch @panic("out of memory");
        first = false;
    }
    for (a.items[common..]) |c| {
        if (!first) out.append(mem.gpa, '/') catch @panic("out of memory");
        out.appendSlice(mem.gpa, c) catch @panic("out of memory");
        first = false;
    }
    if (out.items.len == 0) return str(".");
    return str(out.items);
}

// ----------------------------------------------------------- path.expand

/// The home directory for `~` (when `user` is empty) or `~user`, or null.
fn homeFor(ip: *Interp, user: []const u8) ?[]const u8 {
    if (user.len == 0) {
        const h = envText(ip, "HOME");
        if (h.len > 0) return h;
        const name = sys.userNameOf(sys.getuid()) orelse return null;
        return sys.homeOf(name);
    }
    return sys.homeOf(user);
}

/// `p` with a leading `~` or `~user` replaced; the text of `rest` follows it.
pub fn joinHome(gpa: std.mem.Allocator, home: []const u8, rest: []const u8) []const u8 {
    if (rest.len == 0) return home;
    const base = std.mem.trimEnd(u8, home, "/");
    return std.fmt.allocPrint(gpa, "{s}{s}", .{ base, rest }) catch @panic("out of memory");
}

pub fn pathExpand(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const p = try needStr(ip, args[0], span, "path.expand: the path");
    if (p.len == 0 or p[0] != '~') return str(p);
    const slash = std.mem.indexOfScalar(u8, p, '/') orelse p.len;
    const home = homeFor(ip, p[1..slash]) orelse return str(p);
    return str(joinHome(mem.gpa, home, p[slash..]));
}

// ------------------------------------------------------------- path.stat

fn timeValue(ip: *Interp, ts: linux.statx_timestamp) Value {
    const tz: ?[]const u8 = if (ip.env_map.get("TZ")) |t| (if (t == .str) t.str else null) else null;
    const d = datetime.fromUnix(ts.sec, ts.nsec, tz) orelse return .null_;
    return .{ .datetime = datetime.create(d) };
}

/// path.stat(p, {follow: true}): size, mode, owner and times; null when there is nothing.
pub fn pathStat(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const p = try needStr(ip, args[0], span, "path.stat: the path");
    var follow = true;
    if (args.len > 1) {
        if (args[1] != .map) return ip.raise(span, "path.stat options are a map such as {{follow: false}}, got {s}", .{args[1].typeName()});
        var it = args[1].map.m.iterator();
        while (it.next()) |e| {
            if (!std.mem.eql(u8, e.key_ptr.*, "follow")) return ip.raise(span, "path.stat has one option, follow; \"{s}\" is not one", .{e.key_ptr.*});
            if (e.value_ptr.* != .bool_) return ip.raise(span, "the option follow is true or false, got {s}", .{e.value_ptr.typeName()});
            follow = e.value_ptr.bool_;
        }
    }
    const z = sys.dupeZ(mem.gpa, p) catch return .null_;
    defer mem.gpa.free(z);
    var sx: linux.Statx = undefined;
    const want: linux.STATX = .{ .TYPE = true, .MODE = true, .NLINK = true, .UID = true, .GID = true, .ATIME = true, .MTIME = true, .CTIME = true, .SIZE = true };
    const rc = linux.statx(linux.AT.FDCWD, z.ptr, if (follow) 0 else linux.AT.SYMLINK_NOFOLLOW, want, &sx);
    switch (linux.errno(rc)) {
        .SUCCESS => {},
        .NOENT, .NOTDIR => return .null_,
        else => |e| {
            sys.last_errno = e;
            return ip.raiseFile(span, p, "cannot look at {s}: {s}", .{ p, sys.errnoText() });
        },
    }
    const m = Value.newMap();
    m.put("size", clampInt(sx.size));
    m.put("mode", .{ .int = sx.mode & 0o7777 });
    m.put("perms", str(mem.print("{o:0>4}", .{sx.mode & 0o7777})));
    m.put("uid", .{ .int = sx.uid });
    m.put("gid", .{ .int = sx.gid });
    m.put("owner", optStr(sys.userNameOf(sx.uid)));
    m.put("group", optStr(sys.groupNameOf(sx.gid)));
    m.put("mtime", timeValue(ip, sx.mtime));
    m.put("atime", timeValue(ip, sx.atime));
    m.put("ctime", timeValue(ip, sx.ctime));
    m.put("type", str(sys.typeName(sx.mode)));
    m.put("links", .{ .int = sx.nlink });
    return .{ .map = m };
}

// ------------------------------------------------------------------- tests

test "CPU lists" {
    try std.testing.expectEqual(@as(usize, 8), countRanges("0-7\n"));
    try std.testing.expectEqual(@as(usize, 4), countRanges("0,2-3,9"));
    try std.testing.expectEqual(@as(usize, 1), countRanges("0"));
    try std.testing.expectEqual(@as(usize, 0), countRanges(""));
    try std.testing.expectEqual(@as(usize, 2), countProcessors("processor\t: 0\nmodel\t: x\nprocessor\t: 1\n"));
}

test "meminfo lines" {
    const text = "MemTotal:       16384000 kB\nMemFree:         1024 kB\nMemAvailable:    8192 kB\nSwapTotal:             0 kB\nHugePages_Total:       0\n";
    try std.testing.expectEqual(@as(?u64, 16384000 * 1024), meminfoBytes(text, "MemTotal"));
    try std.testing.expectEqual(@as(?u64, 1024 * 1024), meminfoBytes(text, "MemFree"));
    try std.testing.expectEqual(@as(?u64, 0), meminfoBytes(text, "SwapTotal"));
    try std.testing.expectEqual(@as(?u64, null), meminfoBytes(text, "SwapFree"));
    try std.testing.expectEqual(@as(?u64, 0), meminfoBytes(text, "HugePages_Total"));
    try std.testing.expectEqual(@as(?u64, null), meminfoBytes(text, "Mem"));
}

test "numbers of /proc/uptime and /proc/loadavg" {
    try std.testing.expectEqual(@as(?f64, 12345.67), numberAt("12345.67 8901.23\n", 0));
    try std.testing.expectEqual(@as(?f64, 0.58), numberAt("0.52 0.58 0.59 1/467 12345\n", 1));
    try std.testing.expectEqual(@as(?f64, null), numberAt("1 2", 5));
}

test "mount lines with octal escapes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    const m = parseMount(gpa, "/dev/sdb1 /mnt/my\\040disk ext4 rw,relatime 0 0").?;
    try std.testing.expectEqualStrings("/dev/sdb1", m.device);
    try std.testing.expectEqualStrings("/mnt/my disk", m.mountpoint);
    try std.testing.expectEqualStrings("ext4", m.fstype);
    try std.testing.expectEqualStrings("rw,relatime", m.options);
    const t = parseMount(gpa, "tmpfs /tmp\\011x\\134y tmpfs rw 0 0").?;
    try std.testing.expectEqualStrings("/tmp\tx\\y", t.mountpoint);
    try std.testing.expect(parseMount(gpa, "too few") == null);
}

test "joining a home directory" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    try std.testing.expectEqualStrings("/home/u/x", joinHome(gpa, "/home/u", "/x"));
    try std.testing.expectEqualStrings("/home/u", joinHome(gpa, "/home/u", ""));
    try std.testing.expectEqualStrings("/x", joinHome(gpa, "/", "/x"));
    try std.testing.expectEqualStrings("/home/u/x", joinHome(gpa, "/home/u/", "/x"));
}

// ------------------------------------------------------------ users and groups

fn readEtc(ip: *Interp, path: []const u8, span: Span) Error![]const u8 {
    return sys.accountFile(path) catch ip.raise(span, "cannot read {s}", .{path});
}

/// A line of /etc/passwd or /etc/group worth reading: not blank, not a comment, not a `+` or `-` entry of NIS.
fn accountLine(line: []const u8) bool {
    const l = std.mem.trim(u8, line, " \t\r");
    return l.len > 0 and l[0] != '#' and l[0] != '+' and l[0] != '-';
}

/// sys.users(): the accounts of /etc/passwd as {name, uid, gid, gecos, home, shell}.
pub fn users(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = args;
    const text = try readEtc(ip, "/etc/passwd", span);
    const out = Value.newArray();
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (!accountLine(line)) continue;
        var f = std.mem.splitScalar(u8, std.mem.trimEnd(u8, line, "\r"), ':');
        const name = f.next() orelse continue;
        _ = f.next();
        const uid = std.fmt.parseInt(i64, f.next() orelse continue, 10) catch continue;
        const gid = std.fmt.parseInt(i64, f.next() orelse continue, 10) catch continue;
        const m = Value.newMap();
        m.put("name", str(name));
        m.put("uid", .{ .int = uid });
        m.put("gid", .{ .int = gid });
        m.put("gecos", str(f.next() orelse ""));
        m.put("home", str(f.next() orelse ""));
        m.put("shell", str(f.next() orelse ""));
        out.items.append(mem.gpa, .{ .map = m }) catch @panic("out of memory");
    }
    return .{ .array = out };
}

/// sys.groups(): the groups of /etc/group as {name, gid, members}.
pub fn groups(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = args;
    const text = try readEtc(ip, "/etc/group", span);
    const out = Value.newArray();
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (!accountLine(line)) continue;
        var f = std.mem.splitScalar(u8, std.mem.trimEnd(u8, line, "\r"), ':');
        const name = f.next() orelse continue;
        _ = f.next();
        const gid = std.fmt.parseInt(i64, f.next() orelse continue, 10) catch continue;
        const members = Value.newArray();
        var who = std.mem.splitScalar(u8, f.next() orelse "", ',');
        while (who.next()) |w| {
            if (w.len > 0) members.items.append(mem.gpa, str(w)) catch @panic("out of memory");
        }
        const m = Value.newMap();
        m.put("name", str(name));
        m.put("gid", .{ .int = gid });
        m.put("members", .{ .array = members });
        out.items.append(mem.gpa, .{ .map = m }) catch @panic("out of memory");
    }
    return .{ .array = out };
}

test "machine types are named the way Zig names architectures" {
    try std.testing.expectEqualStrings("x86_64", archName("amd64"));
    try std.testing.expectEqualStrings("aarch64", archName("arm64"));
    try std.testing.expectEqualStrings("x86", archName("i686"));
    try std.testing.expectEqualStrings("arm", archName("armv7l"));
    try std.testing.expectEqualStrings("powerpc64le", archName("ppc64le"));
    try std.testing.expectEqualStrings("riscv64", archName("riscv"));
    try std.testing.expectEqualStrings("somethingnew", archName("somethingnew"));
}
