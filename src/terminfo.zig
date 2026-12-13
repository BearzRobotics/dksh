// SPDX-License-Identifier: GPL-2.0-or-later
//! The compiled terminfo database, read without ncurses (term(5)), for what
//! dksh draws: the cursor, clearing, the alternate screen, colors and keys.
//!
//! When there is no database, or no entry for `TERM` (a rescue system), the
//! usual ANSI sequences are used. Everything read from a file is data: sizes
//! and offsets are checked, strings are bounded, and the parameter language of
//! `tparm` has no loops, a small stack and a bounded output.
//!
//! terminfo says nothing about pictures; those are asked of the terminal.

const std = @import("std");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const source = @import("source.zig");

/// The capabilities used, with their places in the compiled table (term.h).
pub const Cap = enum(u16) {
    clear = 5,
    el = 6,
    ed = 7,
    cup = 10,
    home = 12,
    civis = 13,
    cnorm = 16,
    cuu1 = 19,
    bold = 27,
    smcup = 28,
    rev = 34,
    sgr0 = 39,
    rmcup = 40,
    kbs = 55,
    kdch1 = 59,
    kcud1 = 61,
    kf1 = 66,
    kf10 = 67,
    kf2 = 68,
    kf3 = 69,
    kf4 = 70,
    kf5 = 71,
    kf6 = 72,
    kf7 = 73,
    kf8 = 74,
    kf9 = 75,
    khome = 76,
    kich1 = 77,
    kcub1 = 79,
    knp = 81,
    kpp = 82,
    kcuf1 = 83,
    kcuu1 = 87,
    cud = 107,
    cub = 111,
    cuf = 112,
    cuu = 114,
    kcbt = 148,
    kend = 164,
    kf11 = 216,
    kf12 = 217,
    kmous = 355,
    setaf = 359,
};

const max_colors = 13;
const longest_file = 64 * 1024;
const longest_string = 128;
const cap_count = @typeInfo(Cap).@"enum".fields.len;

const keys = [_]struct { Cap, []const u8 }{
    .{ .kcuu1, "up" },     .{ .kcud1, "down" },   .{ .kcub1, "left" },     .{ .kcuf1, "right" },
    .{ .khome, "home" },   .{ .kend, "end" },     .{ .kpp, "pageup" },     .{ .knp, "pagedown" },
    .{ .kdch1, "delete" }, .{ .kich1, "insert" }, .{ .kcbt, "shift-tab" }, .{ .kf1, "f1" },
    .{ .kf2, "f2" },       .{ .kf3, "f3" },       .{ .kf4, "f4" },         .{ .kf5, "f5" },
    .{ .kf6, "f6" },       .{ .kf7, "f7" },       .{ .kf8, "f8" },         .{ .kf9, "f9" },
    .{ .kf10, "f10" },     .{ .kf11, "f11" },     .{ .kf12, "f12" },
};

pub const Entry = struct {
    colors: u32 = 0,
    strings: std.EnumArray(Cap, []const u8) = .initFill(""),

    fn get(e: *const Entry, cap: Cap) []const u8 {
        return e.strings.get(cap);
    }
};

fn half(data: []const u8, at: usize) i32 {
    return std.mem.readInt(i16, data[at..][0..2], .little);
}

/// The entry in a compiled file, its strings pointing into `data`; null when
/// the file is not one.
pub fn parse(data: []const u8) ?Entry {
    if (data.len < 12 or data.len > longest_file) return null;
    const number_size: usize = switch (std.mem.readInt(u16, data[0..2], .little)) {
        0o432 => 2,
        0o1036 => 4,
        else => return null,
    };
    var count: [5]usize = undefined;
    for (&count, 0..) |*c, i| {
        const n = half(data, 2 + 2 * i);
        if (n < 0) return null;
        c.* = @intCast(n);
    }
    const names, const bools, const numbers, const offsets, const table_size = count;
    const numbers_at = 12 + names + bools + ((names + bools) & 1);
    const offsets_at = numbers_at + numbers * number_size;
    const table_at = offsets_at + offsets * 2;
    if (table_at + table_size > data.len) return null;
    const table = data[table_at..][0..table_size];

    var e: Entry = .{};
    if (numbers > max_colors) {
        const at = numbers_at + max_colors * number_size;
        const n: i32 = if (number_size == 2) half(data, at) else std.mem.readInt(i32, data[at..][0..4], .little);
        if (n > 0) e.colors = @intCast(n);
    }
    for (std.enums.values(Cap)) |cap| {
        const index: usize = @backingInt(cap);
        if (index >= offsets) continue;
        const offset = half(data, offsets_at + 2 * index);
        if (offset < 0 or offset >= table.len) continue;
        const rest = table[@intCast(offset)..];
        const end = std.mem.indexOfScalar(u8, rest, 0) orelse continue;
        if (end <= longest_string) e.strings.set(cap, rest[0..end]);
    }
    return e;
}

// ================================================== NetBSD's terminfo.cdb
//
// NetBSD keeps every terminal in one file, /usr/share/misc/terminfo.cdb: a constant database (cdbr(3): a hash
// table built once, with Bob Jenkins' hash) whose records are libterminfo's own layout, not ncurses'. The
// layout is described in NetBSD's lib/libterminfo/term_private.h; the numbers below are the places of the
// capabilities in its term.h. Everything read is data: every offset and length is checked.

/// Where each capability is in NetBSD's table of strings (TICODE_*).
const netbsd_places = [_]struct { Cap, u16 }{
    .{ .clear, 17 },  .{ .el, 19 },    .{ .ed, 20 },    .{ .cup, 26 },   .{ .home, 28 },  .{ .civis, 29 }, .{ .cnorm, 32 },
    .{ .cuu1, 35 },   .{ .bold, 52 },  .{ .smcup, 53 }, .{ .rev, 69 },   .{ .sgr0, 85 },  .{ .rmcup, 86 }, .{ .kbs, 123 },
    .{ .kdch1, 136 }, .{ .kcud1, 138 }, .{ .kf1, 146 },  .{ .kf10, 155 }, .{ .kf2, 147 },  .{ .kf3, 148 },  .{ .kf4, 149 },
    .{ .kf5, 150 },   .{ .kf6, 151 },  .{ .kf7, 152 },  .{ .kf8, 153 },  .{ .kf9, 154 },  .{ .khome, 211 }, .{ .kich1, 212 },
    .{ .kcub1, 214 }, .{ .knp, 221 },  .{ .kpp, 224 },  .{ .kcuf1, 233 }, .{ .kcuu1, 269 }, .{ .cud, 302 },  .{ .cub, 307 },
    .{ .cuf, 309 },   .{ .cuu, 312 },  .{ .kcbt, 125 }, .{ .kend, 140 }, .{ .kf11, 156 }, .{ .kf12, 157 }, .{ .kmous, 218 },
    .{ .setaf, 347 },
};
const netbsd_colors_place = 14; // TICODE_colors, among the numbers

fn le16(d: []const u8, at: usize) ?u16 {
    if (at + 2 > d.len) return null;
    return std.mem.readInt(u16, d[at..][0..2], .little);
}

fn le32(d: []const u8, at: usize) ?u32 {
    if (at + 4 > d.len) return null;
    return std.mem.readInt(u32, d[at..][0..4], .little);
}

fn jenkinsMix(a: *u32, b: *u32, c: *u32) void {
    a.* -%= b.*;
    a.* -%= c.*;
    a.* ^= c.* >> 13;
    b.* -%= c.*;
    b.* -%= a.*;
    b.* ^= a.* << 8;
    c.* -%= a.*;
    c.* -%= b.*;
    c.* ^= b.* >> 13;
    a.* -%= b.*;
    a.* -%= c.*;
    a.* ^= c.* >> 12;
    b.* -%= c.*;
    b.* -%= a.*;
    b.* ^= a.* << 16;
    c.* -%= a.*;
    c.* -%= b.*;
    c.* ^= b.* >> 5;
    a.* -%= b.*;
    a.* -%= c.*;
    a.* ^= c.* >> 3;
    b.* -%= c.*;
    b.* -%= a.*;
    b.* ^= a.* << 10;
    c.* -%= a.*;
    c.* -%= b.*;
    c.* ^= b.* >> 15;
}

/// NetBSD's mi_vector_hash(3): three 32-bit hashes of `key`.
pub fn vectorHash(key: []const u8, seed: u32) [3]u32 {
    var a: u32 = 0x9e3779b9;
    var b: u32 = 0x9e3779b9;
    var c: u32 = seed;
    var k = key;
    while (k.len >= 12) {
        a +%= std.mem.readInt(u32, k[0..4], .little);
        b +%= std.mem.readInt(u32, k[4..8], .little);
        c +%= std.mem.readInt(u32, k[8..12], .little);
        jenkinsMix(&a, &b, &c);
        k = k[12..];
    }
    c +%= @truncate(key.len);
    // the rest, up to 11 bytes: the first eight into a and b, the others into c above its low byte
    for (k, 0..) |byte, i| {
        const v: u32 = byte;
        switch (i) {
            0...3 => a +%= v << @intCast(8 * i),
            4...7 => b +%= v << @intCast(8 * (i - 4)),
            else => c +%= v << @intCast(8 * (i - 8) + 8),
        }
    }
    jenkinsMix(&a, &b, &c);
    return .{ a, b, c };
}

fn cdbSize(n: u32) u32 {
    return if (n < 0x100) 1 else if (n < 0x10000) 2 else 4;
}

fn cdbNumber(d: []const u8, at: usize, size: u32) ?u32 {
    return switch (size) {
        1 => if (at < d.len) @as(u32, d[at]) else null,
        2 => if (le16(d, at)) |v| @as(u32, v) else null,
        else => le32(d, at),
    };
}

/// Record number `index` of a cdbr file, or null.
fn cdbRecord(d: []const u8, index: u32) ?[]const u8 {
    if (d.len < 40 or !std.mem.eql(u8, d[0..8], "NBCDB\n\x00\x01")) return null;
    const data_size = le32(d, 24) orelse return null;
    const entries = le32(d, 28) orelse return null;
    const entries_index = le32(d, 32) orelse return null;
    if (index >= entries) return null;
    const offset_size = cdbSize(data_size);
    const index_size = cdbSize(entries_index);
    var offsets: usize = 40 + @as(usize, entries_index) * index_size;
    if (offsets % offset_size != 0) offsets += offset_size - offsets % offset_size;
    const data_at = offsets + (@as(usize, entries) + 1) * offset_size;
    if (data_at + data_size > d.len) return null;
    const start = cdbNumber(d, offsets + @as(usize, index) * offset_size, offset_size) orelse return null;
    const end = cdbNumber(d, offsets + (@as(usize, index) + 1) * offset_size, offset_size) orelse return null;
    if (start > end or end > data_size) return null;
    return d[data_at + start ..][0 .. end - start];
}

/// What the file holds under `key` (the key's own bytes and the NUL after them): a candidate only; the
/// database does not check the key, so the record must say it is for that name.
fn cdbFind(d: []const u8, key: []const u8) ?[]const u8 {
    if (d.len < 40) return null;
    const entries = le32(d, 28) orelse return null;
    const entries_index = le32(d, 32) orelse return null;
    const seed = le32(d, 36) orelse return null;
    if (entries == 0 or entries_index == 0) return null;
    var padded: [128]u8 = undefined;
    if (key.len + 1 > padded.len) return null;
    @memcpy(padded[0..key.len], key);
    padded[key.len] = 0;
    const h = vectorHash(padded[0 .. key.len + 1], seed);
    const index_size = cdbSize(entries_index);
    var sum: u32 = 0;
    for (h) |x| {
        sum +%= cdbNumber(d, 40 + @as(usize, x % entries_index) * index_size, index_size) orelse return null;
    }
    return cdbRecord(d, sum % entries);
}

/// A count-prefixed string of a record: its bytes, with the NUL, and where the record goes on.
fn counted(r: []const u8, at: usize) ?struct { []const u8, usize } {
    const n = le16(r, at) orelse return null;
    if (at + 2 + n > r.len) return null;
    return .{ r[at + 2 ..][0..n], at + 2 + n };
}

fn nameMatches(name: []const u8, record_name: []const u8, aliases: []const u8) bool {
    const own = std.mem.sliceTo(record_name, 0);
    if (std.mem.eql(u8, own, name)) return true;
    var it = std.mem.splitScalar(u8, std.mem.sliceTo(aliases, 0), '|');
    while (it.next()) |a| if (a.len > 0 and std.mem.eql(u8, a, name)) return true;
    return false;
}

/// The entry for `name` in the bytes of a terminfo.cdb file, its strings pointing into `file`.
pub fn parseNetbsd(file: []const u8, name: []const u8) ?Entry {
    var record = cdbFind(file, name) orelse return null;
    if (record.len >= 5 and record[0] == 2) { // an alias: the number of the record it stands for
        record = cdbRecord(file, le32(record, 1) orelse return null) orelse return null;
    }
    if (record.len == 0 or (record[0] != 1 and record[0] != 3)) return null;
    const wide = record[0] == 3; // numbers of 32 bits
    const record_name, var at = counted(record, 1) orelse return null;
    const aliases, at = counted(record, at) orelse return null;
    _, at = counted(record, at) orelse return null; // the description
    if (!nameMatches(name, record_name, aliases)) return null;

    var e: Entry = .{};
    // Each block: its length (counting the count after it), the count, then the entries.
    const flags_len = le16(record, at) orelse return null;
    at += 2 + if (flags_len > 0) @as(usize, flags_len) else 0;
    const nums_len = le16(record, at) orelse return null;
    at += 2;
    if (nums_len > 0) {
        const block_end = at + nums_len;
        if (block_end > record.len) return null;
        var n = le16(record, at) orelse return null;
        var p = at + 2;
        while (n > 0) : (n -= 1) {
            const index = le16(record, p) orelse return null;
            const value: i32 = if (wide) @bitCast(le32(record, p + 2) orelse return null) else @as(i16, @bitCast(le16(record, p + 2) orelse return null));
            p += if (wide) 6 else 4;
            if (index == netbsd_colors_place and value > 0) e.colors = @intCast(value);
        }
        at = block_end;
    }
    const strs_len = le16(record, at) orelse return null;
    at += 2;
    if (strs_len > 0) {
        if (at + strs_len > record.len) return null;
        var n = le16(record, at) orelse return null;
        var p = at + 2;
        while (n > 0) : (n -= 1) {
            const index = le16(record, p) orelse return null;
            const text, p = counted(record, p + 2) orelse return null;
            if (text.len < 2 or text.len - 1 > longest_string) continue; // empty, or too long
            for (netbsd_places) |place| {
                if (place[1] == index) e.strings.set(place[0], text[0 .. text.len - 1]);
            }
        }
    }
    return e;
}

const netbsd_database = "/usr/share/misc/terminfo.cdb";
const longest_database = 8 * 1024 * 1024;

fn inNetbsdDatabase(name: []const u8) ?Entry {
    if (sys.kindOf(mem.gpa, netbsd_database) != .file) return null;
    const fd = sys.open(mem.gpa, netbsd_database, .{ .CLOEXEC = true, .NONBLOCK = true, .NOCTTY = true }, 0) catch return null;
    defer sys.close(fd);
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(mem.gpa);
    var chunk: [16384]u8 = undefined;
    while (buf.items.len <= longest_database) {
        const n = sys.read(fd, &chunk) catch break;
        if (n == 0) break;
        buf.appendSlice(mem.gpa, chunk[0..n]) catch return null;
    }
    const found = parseNetbsd(buf.items, name) orelse return null;
    found_in = netbsd_database;
    // The strings point into the whole file: keep copies of just these.
    var e: Entry = .{ .colors = found.colors };
    for (std.enums.values(Cap)) |cap| e.strings.set(cap, mem.dupe(found.strings.get(cap)));
    return e;
}

/// A terminal name must name a file, never a path.
pub fn validName(name: []const u8) bool {
    if (name.len == 0 or name.len > 100 or name[0] == '.') return false;
    for (name) |c| {
        if (c <= ' ' or c >= 0x7f or c == '/') return false;
    }
    return true;
}

fn inDirectory(directory: []const u8, name: []const u8) ?Entry {
    if (directory.len == 0 or directory[0] != '/') return null;
    // Under the first letter, or its code where letter case is not kept.
    for ([_][]const u8{
        mem.print("{s}/{c}/{s}", .{ directory, name[0], name }),
        mem.print("{s}/{x:0>2}/{s}", .{ directory, name[0], name }),
    }) |path| {
        // Not a pipe or a device, which could keep us waiting.
        if (sys.kindOf(mem.gpa, path) != .file) continue;
        const fd = sys.open(mem.gpa, path, .{ .CLOEXEC = true, .NONBLOCK = true, .NOCTTY = true }, 0) catch continue;
        defer sys.close(fd);
        var buf: std.ArrayList(u8) = .empty;
        var chunk: [4096]u8 = undefined;
        while (buf.items.len <= longest_file) {
            const n = sys.read(fd, &chunk) catch break;
            if (n == 0) break;
            buf.appendSlice(mem.gpa, chunk[0..n]) catch return null;
        }
        if (parse(buf.items)) |e| {
            found_in = path;
            return e;
        }
    }
    return null;
}

const system_directories = [_][]const u8{ "/etc/terminfo", "/lib/terminfo", "/usr/share/terminfo", "/usr/lib/terminfo", "/usr/local/share/terminfo", "/usr/pkg/share/terminfo" };

fn systemEntry(name: []const u8) ?Entry {
    for (system_directories) |d| {
        if (inDirectory(d, name)) |e| return e;
    }
    return inNetbsdDatabase(name); // only NetBSD has the file
}

/// ncurses' order: `$TERMINFO`, `~/.terminfo`, `$TERMINFO_DIRS` (an empty item
/// there stands for the system's own), then the system's.
fn find(name: []const u8, terminfo: []const u8, home: []const u8, dirs: []const u8) ?Entry {
    if (!validName(name)) return null;
    if (inDirectory(terminfo, name)) |e| return e;
    if (home.len > 0) {
        if (inDirectory(mem.print("{s}/.terminfo", .{home}), name)) |e| return e;
    }
    if (dirs.len > 0) {
        var it = std.mem.splitScalar(u8, dirs, ':');
        while (it.next()) |d| {
            const found = if (d.len == 0) systemEntry(name) else inDirectory(d, name);
            if (found) |e| return e;
        }
        return null;
    }
    return systemEntry(name);
}

// ======================================================= the one in use

/// Where the entry in use was read from.
var found_in: []const u8 = "";

pub fn foundIn() []const u8 {
    return found_in;
}

var loaded: ?Entry = null;
var loaded_for: []const u8 = "";
var asked = false;

/// The database entry for the script's `TERM`, or null to use the usual
/// sequences. Read again only when the variables change.
pub fn entry() ?*const Entry {
    const name = source.envText("TERM");
    const terminfo = source.envText("TERMINFO");
    const home = source.envText("HOME");
    const dirs = source.envText("TERMINFO_DIRS");
    const key = mem.print("{s}\x00{s}\x00{s}\x00{s}", .{ name, terminfo, home, dirs });
    if (!asked or !std.mem.eql(u8, key, loaded_for)) {
        asked = true;
        loaded_for = key;
        loaded = find(name, terminfo, home, dirs);
    }
    return if (loaded) |*e| e else null;
}

// ================================================================ tparm

/// Expand a capability's `%` operations with up to two parameters, leaving out
/// `$<..>` delays. The result is at most `out.len` bytes.
pub fn expand(out: []u8, cap: []const u8, first: i32, second: i32) []const u8 {
    var p = [9]i32{ first, second, 0, 0, 0, 0, 0, 0, 0 };
    var stack: [16]i32 = @splat(0);
    var depth: usize = 0;
    var variables: [52]i32 = @splat(0);
    var w = std.Io.Writer.fixed(out);
    var i: usize = 0;

    const push = struct {
        fn f(s: *[16]i32, d: *usize, v: i32) void {
            if (d.* < s.len) {
                s[d.*] = v;
                d.* += 1;
            }
        }
    }.f;
    const pop = struct {
        fn f(s: *[16]i32, d: *usize) i32 {
            if (d.* == 0) return 0;
            d.* -= 1;
            return s[d.*];
        }
    }.f;

    while (i < cap.len) {
        const c = cap[i];
        if (c == '$' and i + 1 < cap.len and cap[i + 1] == '<') {
            if (std.mem.indexOfScalarPos(u8, cap, i + 2, '>')) |end| {
                i = end + 1;
                continue;
            }
        }
        if (c != '%') {
            w.writeByte(c) catch break;
            i += 1;
            continue;
        }
        i += 1;
        if (i >= cap.len) break;
        const op = cap[i];
        i += 1;
        switch (op) {
            '%' => w.writeByte('%') catch break,
            'c' => w.writeByte(@truncate(@as(u32, @bitCast(pop(&stack, &depth))))) catch break,
            'p' => if (i < cap.len and cap[i] >= '1' and cap[i] <= '9') {
                push(&stack, &depth, p[cap[i] - '1']);
                i += 1;
            },
            'P', 'g' => if (i < cap.len and std.ascii.isAlphabetic(cap[i])) {
                const v = cap[i];
                const n: usize = if (std.ascii.isLower(v)) v - 'a' else @as(usize, v - 'A') + 26;
                if (op == 'P') variables[n] = pop(&stack, &depth) else push(&stack, &depth, variables[n]);
                i += 1;
            },
            '\'' => if (i + 1 < cap.len) {
                push(&stack, &depth, cap[i]);
                i += 2;
            },
            '{' => {
                var n: i32 = 0;
                while (i < cap.len and std.ascii.isDigit(cap[i])) : (i += 1) n = n *| 10 +| (cap[i] - '0');
                if (i < cap.len and cap[i] == '}') i += 1;
                push(&stack, &depth, n);
            },
            'l' => _ = pop(&stack, &depth), // parameters here are numbers
            'i' => {
                p[0] +|= 1;
                p[1] +|= 1;
            },
            '+', '-', '*', '/', 'm', '&', '|', '^', '=', '>', '<', 'A', 'O' => {
                const b = pop(&stack, &depth);
                const a = pop(&stack, &depth);
                push(&stack, &depth, switch (op) {
                    '+' => a +% b,
                    '-' => a -% b,
                    '*' => a *% b,
                    '/' => if (b == 0 or (b == -1 and a == std.math.minInt(i32))) 0 else @divTrunc(a, b),
                    'm' => if (b == 0 or b == -1) 0 else @rem(a, b),
                    '&' => a & b,
                    '|' => a | b,
                    '^' => a ^ b,
                    '=' => @intFromBool(a == b),
                    '>' => @intFromBool(a > b),
                    '<' => @intFromBool(a < b),
                    'A' => @intFromBool(a != 0 and b != 0),
                    else => @intFromBool(a != 0 or b != 0),
                });
            },
            '!' => push(&stack, &depth, @intFromBool(pop(&stack, &depth) == 0)),
            '~' => push(&stack, &depth, ~pop(&stack, &depth)),
            '?', ';' => {},
            't' => if (pop(&stack, &depth) == 0) {
                i = skip(cap, i, true);
            },
            'e' => i = skip(cap, i, false),
            else => {
                // %[:][flags][width[.precision]]d, o, x, X or s
                i -= 1;
                if (cap[i] == ':') i += 1;
                var zero = false;
                var width: usize = 0;
                while (i < cap.len and std.mem.indexOfScalar(u8, "-+# ", cap[i]) != null) i += 1;
                if (i < cap.len and cap[i] == '0') zero = true;
                while (i < cap.len and std.ascii.isDigit(cap[i])) : (i += 1) width = @min(width * 10 + (cap[i] - '0'), 32);
                if (i < cap.len and cap[i] == '.') i += 1;
                while (i < cap.len and std.ascii.isDigit(cap[i])) i += 1;
                if (i >= cap.len) break;
                const conversion = cap[i];
                i += 1;
                if (std.mem.indexOfScalar(u8, "doxXs", conversion) == null) continue;
                var digits: [40]u8 = undefined;
                const v = pop(&stack, &depth);
                const u: u32 = @bitCast(v);
                const text = switch (conversion) {
                    'o' => std.fmt.bufPrint(&digits, "{o}", .{u}),
                    'x' => std.fmt.bufPrint(&digits, "{x}", .{u}),
                    'X' => std.fmt.bufPrint(&digits, "{X}", .{u}),
                    else => std.fmt.bufPrint(&digits, "{d}", .{v}),
                } catch continue;
                var pad = width -| text.len;
                while (pad > 0) : (pad -= 1) w.writeByte(if (zero) '0' else ' ') catch break;
                w.writeAll(text) catch break;
            },
        }
    }
    return w.buffered();
}

/// Skip a branch of `%? .. %t .. %e .. %;`: to after the matching `%;`, or,
/// from a false test, to after a matching `%e`.
fn skip(cap: []const u8, from: usize, to_else: bool) usize {
    var i = from;
    var nested: usize = 0;
    while (i + 1 < cap.len) {
        if (cap[i] != '%') {
            i += 1;
            continue;
        }
        const op = cap[i + 1];
        i += 2;
        if (op == '?') {
            nested += 1;
        } else if (op == ';') {
            if (nested == 0) return i;
            nested -= 1;
        } else if (op == 'e' and to_else and nested == 0) {
            return i;
        }
    }
    return cap.len;
}

// ============================================================ sequences

fn plain(cap: Cap, usual: []const u8) []const u8 {
    const e = entry() orelse return usual;
    var buf: [longest_string]u8 = undefined;
    return mem.dupe(expand(&buf, e.get(cap), 0, 0));
}

pub fn clear() []const u8 {
    return plain(.clear, "\x1b[H\x1b[2J");
}

pub fn showCursor() []const u8 {
    return plain(.cnorm, "\x1b[?25h");
}

pub fn hideCursor() []const u8 {
    return plain(.civis, "\x1b[?25l");
}

pub fn clearToEnd() []const u8 {
    return plain(.ed, "\x1b[J");
}

/// Attributes and colors off.
pub fn reset() []const u8 {
    return plain(.sgr0, "\x1b[0m");
}

/// To the alternate screen, cleared, without a cursor. A terminal with no
/// such screen is only cleared.
pub fn enterScreen() []const u8 {
    if (entry() == null) return "\x1b[?1049h\x1b[H\x1b[2J\x1b[?25l";
    return mem.print("{s}{s}{s}", .{ plain(.smcup, ""), clear(), hideCursor() });
}

pub fn leaveScreen() []const u8 {
    const e = entry() orelse return "\x1b[0m\x1b[?25h\x1b[?1049l";
    const back = if (e.get(.rmcup).len > 0) plain(.rmcup, "") else clear();
    return mem.print("{s}{s}{s}", .{ reset(), showCursor(), back });
}

/// The cursor to a column and row, counted from 0.
pub fn moveTo(column: i32, row: i32) []const u8 {
    const e = entry() orelse return mem.print("\x1b[{d};{d}H", .{ row + 1, column + 1 });
    var buf: [longest_string * 2]u8 = undefined;
    return mem.dupe(expand(&buf, e.get(.cup), row, column));
}

fn relative(n: usize, many: Cap, one: []const u8, usual: u8) []const u8 {
    const e = entry() orelse return mem.print("\x1b[{d}{c}", .{ n, usual });
    const count: i32 = @intCast(@min(n, 100_000));
    var buf: [longest_string * 2]u8 = undefined;
    if (e.get(many).len > 0) return mem.dupe(expand(&buf, e.get(many), count, 0));
    // One step at a time.
    var out: std.ArrayList(u8) = .empty;
    const step = expand(&buf, one, 0, 0);
    for (0..@min(n, 1000)) |_| out.appendSlice(mem.gpa, step) catch break;
    return out.items;
}

pub fn up(n: usize) []const u8 {
    return relative(n, .cuu, if (entry()) |e| e.get(.cuu1) else "", 'A');
}

pub fn down(n: usize) []const u8 {
    return relative(n, .cud, "\n", 'B');
}

pub fn right(n: usize) []const u8 {
    return relative(n, .cuf, "\x1b[C", 'C');
}

/// Terminals that cannot be drawn on, with or without a database (ncurses' own
/// `unknown` has no cursor addressing either).
fn noScreen() bool {
    const name = source.envText("TERM");
    return std.mem.eql(u8, name, "dumb") or std.mem.eql(u8, name, "unknown");
}

/// Whether the cursor can be put anywhere (a screen can be drawn).
pub fn canAddress() bool {
    const e = entry() orelse return !noScreen();
    return e.get(.cup).len > 0;
}

/// Whether a line can be edited in place.
pub fn canEdit() bool {
    const e = entry() orelse return !noScreen();
    return (e.get(.cuu1).len > 0 or e.get(.cuu).len > 0) and (e.get(.ed).len > 0 or e.get(.el).len > 0);
}

/// How many colors to use: 0, 8, 16 or 256.
pub fn colorCount() u32 {
    const e = entry() orelse return 256;
    // Only ANSI color sequences are written.
    if (!std.mem.startsWith(u8, e.get(.setaf), "\x1b[")) return 0;
    return if (e.colors >= 256) 256 else if (e.colors >= 16) 16 else if (e.colors >= 8) 8 else 0;
}

/// Whether it is worth asking the terminal for the mouse: not `dumb`, not the
/// Linux console. An unknown terminal is asked; one that cannot ignores it.
pub fn mouseAllowed() bool {
    const name = source.envText("TERM");
    return !(name.len == 0 or std.mem.eql(u8, name, "dumb") or std.mem.startsWith(u8, name, "linux"));
}

/// Whether the terminal reports the mouse when asked for it (xterm's modes
/// 1000, 1002, 1003 and 1006, which Ghostty, kitty and xterm have). The Linux
/// console lists a mouse key but only the gpm daemon reports it, so it does
/// not count; a terminal that ignores the request is harmless to ask.
pub fn canMouse() bool {
    if (!mouseAllowed()) return false;
    const name = source.envText("TERM");
    const e = entry() orelse {
        for ([_][]const u8{ "xterm", "kitty", "ghostty", "foot", "alacritty", "wezterm", "tmux", "screen" }) |known| {
            if (std.mem.indexOf(u8, name, known) != null) return true;
        }
        return false;
    };
    return e.get(.kmous).len > 0;
}

/// The name of the key that sends `sequence`, as the database has it.
pub fn keyName(sequence: []const u8) ?[]const u8 {
    const e = entry() orelse return null;
    for (keys) |k| {
        const s = e.get(k[0]);
        if (s.len > 1 and std.mem.eql(u8, s, sequence)) return k[1];
    }
    return null;
}

pub fn bold() []const u8 {
    return plain(.bold, "\x1b[1m");
}

pub fn reverse() []const u8 {
    return plain(.rev, "\x1b[7m");
}

// ================================================================ levels

/// How much dksh may do with the terminal.
pub const Level = enum { text, screen, graphics };

/// The most the user allows: `DKSH_TERM_LEVEL` can only lower it.
pub fn forced() Level {
    return std.meta.stringToEnum(Level, source.envText("DKSH_TERM_LEVEL")) orelse .graphics;
}

/// Whether full screens may be drawn on this terminal.
pub fn drawable() bool {
    return forced() != .text and canAddress();
}

/// Whether the prompt may edit the line in place.
pub fn editable() bool {
    return forced() != .text and canEdit();
}

// ================================================================ colors

/// The nearest of the 16 basic colors to one of the 256.
fn basic(n: u32) u32 {
    if (n < 16) return n;
    if (n >= 232) {
        const level = 8 + 10 * (n - 232);
        return if (level < 64) 0 else if (level < 160) 8 else if (level < 224) 7 else 15;
    }
    const c = n - 16;
    return fromCube(c / 36, c / 6 % 6, c % 6);
}

/// Components from 0 to 5.
fn fromCube(r: u32, g: u32, b: u32) u32 {
    const most = @max(r, g, b);
    if (most == 0) return 0;
    const bits = @as(u32, @intFromBool(r * 2 >= most)) | @as(u32, @intFromBool(g * 2 >= most)) << 1 |
        @as(u32, @intFromBool(b * 2 >= most)) << 2;
    return if (most >= 5) bits + 8 else bits;
}

fn addColor(out: *std.ArrayList(u8), color: u32, background: bool, count: u32) void {
    const base: u32 = if (background) 40 else 30;
    var code = base + (color & 7);
    // Grey stays 90 on eight colors too: terminals that say eight, such as
    // plain "xterm" and the Linux console, show it, and the other way to ask,
    // bold black, cannot be seen on many.
    if (color >= 8 and (count >= 16 or (color == 8 and !background))) code += 60;
    add(out, mem.print("{d}", .{code}));
}

fn add(out: *std.ArrayList(u8), code: []const u8) void {
    if (out.items.len > 0) out.append(mem.gpa, ';') catch return;
    out.appendSlice(mem.gpa, code) catch {};
}

/// SGR parameters (digits and `;`) as a terminal with `count` colors takes
/// them. Bold, underline and the like stay.
pub fn adaptTo(params: []const u8, count: u32) []const u8 {
    if (count >= 256 or params.len == 0) return params;
    var numbers: [24]u32 = undefined;
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, params, ';');
    while (it.next()) |text| {
        if (n == numbers.len) break;
        numbers[n] = std.fmt.parseInt(u32, text, 10) catch 0;
        n += 1;
    }
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const v = numbers[i];
        if (v == 38 or v == 48) {
            var color: ?u32 = null;
            if (i + 2 < n and numbers[i + 1] == 5) {
                color = basic(@min(numbers[i + 2], 255));
                i += 2;
            } else if (i + 4 < n and numbers[i + 1] == 2) {
                color = fromCube(@min(numbers[i + 2], 255) / 51, @min(numbers[i + 3], 255) / 51, @min(numbers[i + 4], 255) / 51);
                i += 4;
            } else break;
            if (count >= 8) addColor(&out, color.?, v == 48, count);
        } else if ((v >= 30 and v <= 37) or (v >= 40 and v <= 47)) {
            if (count >= 8) add(&out, mem.print("{d}", .{v}));
        } else if ((v >= 90 and v <= 97) or (v >= 100 and v <= 107)) {
            if (count >= 8) addColor(&out, v % 10 + 8, v >= 100, count);
        } else if (v == 39 or v == 49) {
            if (count >= 8) add(&out, mem.print("{d}", .{v}));
        } else add(&out, mem.print("{d}", .{v}));
    }
    return out.items;
}

pub fn adapt(params: []const u8) []const u8 {
    return adaptTo(params, colorCount());
}

// ================================================================= tests

const testing = std.testing;

test "parameters" {
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("\x1b[3;5H", expand(&buf, "\x1b[%i%p1%d;%p2%dH", 2, 4));
    // xterm-256color's setaf
    const setaf = "\x1b[%?%p1%{8}%<%t3%p1%d%e%p1%{16}%<%t9%p1%{8}%-%d%e38;5;%p1%d%;m";
    try testing.expectEqualStrings("\x1b[31m", expand(&buf, setaf, 1, 0));
    try testing.expectEqualStrings("\x1b[91m", expand(&buf, setaf, 9, 0));
    try testing.expectEqualStrings("\x1b[38;5;200m", expand(&buf, setaf, 200, 0));
    try testing.expectEqualStrings("a", expand(&buf, "a$<50>", 0, 0));
}

test "hostile parameter strings end" {
    var buf: [8]u8 = undefined;
    for ([_][]const u8{
        "%",                                                           "%p",                       "%{999999999999999999}%d", "%?%t", "%?%p1%t%?%t%;", "%e",
        "%'",                                                          "%99999999d",               "%+%+%/%m%d",              "$<",   "%P%g",          "%{0}%{0}%/%d",
        "%p1%p1%p1%p1%p1%p1%p1%p1%p1%p1%p1%p1%p1%p1%p1%p1%p1%p1%p1%d", "aaaaaaaaaaaaaaaaaaaaaaaa",
    }) |s| {
        try testing.expect(expand(&buf, s, 7, -1).len <= buf.len);
    }
}

test "hostile files" {
    var data: [600]u8 = undefined;
    var seed: u64 = 0x2545f4914f6cdd1d;
    for (0..3000) |round| {
        for (&data) |*b| {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            b.* = @truncate(seed);
        }
        data[0] = if (round % 2 == 0) 0x1a else 0x1e;
        data[1] = if (round % 2 == 0) 0x01 else 0x02;
        // Small sizes, so that most pass the first checks.
        if (round % 3 != 0) {
            for ([_]usize{ 3, 5, 7, 9, 11 }) |at| data[at] = if (at == 9) 1 else 0;
        }
        const e = parse(data[0 .. round % data.len]) orelse continue;
        for (e.strings.values) |s| try testing.expect(s.len <= longest_string);
    }
}

test "fewer colors" {
    try testing.expectEqualStrings("38;5;208", adaptTo("38;5;208", 256));
    try testing.expectEqualStrings("1", adaptTo("1;31", 0));
    try testing.expectEqualStrings("90", adaptTo("90", 8));
    try testing.expectEqualStrings("90", adaptTo("90", 16));
    try testing.expectEqualStrings("31;44", adaptTo("91;104", 8));
    try testing.expectEqualStrings("1;31", adaptTo("1;38;5;208", 8)); // orange
    try testing.expectEqualStrings("33", adaptTo("38;5;226", 8)); // yellow
    try testing.expectEqualStrings("", adaptTo("38;5;1", 0));
    try testing.expectEqualStrings("4", adaptTo("4;38;2;1;2;3", 0));
    try testing.expectEqualStrings("", adaptTo("38;5", 8));
}

test "names" {
    try testing.expect(validName("xterm-256color"));
    for ([_][]const u8{ "", "..", ".x", "a/b", "../../etc/passwd", "a b", "x\x1b" }) |n| try testing.expect(!validName(n));
}

test "NetBSD's vector hash" {
    // t_mi_vector_hash.c of NetBSD (seed 0)
    const cases = [_]struct { []const u8, [3]u32 }{
        .{ "hello, world", .{ 0xd38f7f21, 0xbf6be9ab, 0x37a0e989 } },
        .{ "", .{ 0x9b2ec03d, 0xdb2b69ae, 0xbd49d10d } },
        .{ "a", .{ 0x9454baa3, 0xb711c708, 0x29eec818 } },
        .{ "abcd", .{ 0x5f128df3, 0xf5a667a6, 0x5ae61fa5 } },
        .{ "abcdefghi", .{ 0xe380defc, 0xfc35a811, 0x3a7b0a5f } },
        .{ "abcdefghijkl", .{ 0x92253599, 0x7b6ff99e, 0x0b1b3ea5 } },
        .{ "abcdefghijklmnop", .{ 0x2cf18103, 0x638c9268, 0xfa1ecf51 } },
    };
    for (cases) |c| try std.testing.expectEqual(c[1], vectorHash(c[0], 0));
}

test "hostile terminfo.cdb" {
    var junk: [300]u8 = undefined;
    var prng = std.Random.DefaultPrng.init(7);
    for (0..200) |_| {
        prng.random().bytes(&junk);
        @memcpy(junk[0..8], "NBCDB\n\x00\x01");
        _ = parseNetbsd(junk[0..prng.random().intRangeAtMost(usize, 0, junk.len)], "xterm");
    }
    try std.testing.expect(parseNetbsd("", "xterm") == null);
}
