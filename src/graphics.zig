// SPDX-License-Identifier: GPL-2.0-or-later
//! The `term` functions for pictures: the Kitty graphics protocol, encoded by
//! kitty-zig.
//!
//! A picture is named by the id `term.image` gives, or by `{number: n}`. Unless
//! told `check: false`, every command waits for the terminal's word, and what
//! it refuses is an error.
//!
//! Files and the terminal: for the media "tempFile" and "sharedMemory" the
//! terminal deletes what it reads. dksh therefore makes those itself, from
//! bytes the script gives, so no file a script names is ever deleted. Medium
//! "file" is only read.

const std = @import("std");
const builtin = @import("builtin");
const linux = @import("os.zig").linux;
const kitty = @import("kitty_zig");
const mem = @import("mem.zig");
const env_source = @import("source.zig");
const sys = @import("sys.zig");
const value = @import("value.zig");
const term = @import("term.zig");
const terminfo = @import("terminfo.zig");
const screen = @import("screen.zig");
const ast = @import("ast.zig");
const Interp = @import("interp.zig").Interp;
const Error = @import("interp.zig").Error;

const Value = value.Value;
const Span = ast.Span;
const Options = screen.Options;
const Image = kitty.graphics.Image;

const placement_keys = [_][]const u8{ "columns", "rows", "z", "keepCursor", "placement", "crop", "cellX", "cellY", "virtual", "relative", "check" };
const data_keys = [_][]const u8{ "format", "width", "height", "medium", "zlib", "uncompressedSize", "start", "length", "check" };

fn available(ip: *Interp) bool {
    return term.hasGraphics(screen.envText(ip, "TERM"), screen.envText(ip, "TMUX").len > 0, ip.interactive);
}

fn needGraphics(ip: *Interp, name: []const u8, span: Span) Error!void {
    if (!available(ip)) return ip.raise(span, "{s}: this terminal has no Kitty graphics; test term.hasGraphics() first", .{name});
}

pub fn hasGraphics(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = args;
    _ = span;
    return .{ .bool_ = available(ip) };
}

fn positive(v: Value) ?u32 {
    if (v != .int or v.int <= 0 or v.int > std.math.maxInt(u32)) return null;
    return @intCast(v.int);
}

/// What this terminal can do for a script: "graphics", "screen" or "text".
pub fn termLevel(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = args;
    _ = span;
    const name: []const u8 = if (!term.hasScreen() or !terminfo.drawable())
        "text"
    else if (available(ip))
        "graphics"
    else
        "screen";
    return .{ .str = name };
}

/// What dksh knows of the terminal: `TERM`, where its description was read from ("built-in" when there is none and
/// the usual sequences are used), the number of colors, and the strings of the description that dksh draws with.
pub fn termInfo(ip: *Interp, args: []const Value, span: Span) Error!Value {
    _ = ip;
    _ = args;
    _ = span;
    const m = Value.newMap();
    m.put("name", .{ .str = mem.dupe(env_source.envText("TERM")) });
    const caps = Value.newMap();
    if (terminfo.entry()) |e| {
        m.put("source", .{ .str = mem.dupe(terminfo.foundIn()) });
        m.put("colors", .{ .int = e.colors });
        for (std.enums.values(terminfo.Cap)) |cap| {
            const text = e.strings.get(cap);
            if (text.len > 0) caps.put(@tagName(cap), .{ .str = mem.dupe(text) });
        }
    } else {
        m.put("source", .{ .str = "built-in" });
        m.put("colors", .{ .int = 0 });
    }
    m.put("caps", .{ .map = caps });
    return .{ .map = m };
}

/// An id, or `{number: n}`.
fn reference(ip: *Interp, name: []const u8, v: Value, span: Span) Error!Image {
    if (positive(v)) |id| return .{ .id = id };
    if (v == .map and v.map.m.count() == 1) {
        if (v.map.get("number")) |n| {
            if (positive(n)) |number| return .{ .number = number };
        }
    }
    return ip.raise(span, "{s}: a picture is named by the image id term.image gave, or by {{number: n}}", .{name});
}

fn signed(o: Options, key: []const u8) Error!i32 {
    return @intCast(std.math.clamp(try o.number(key, 0), std.math.minInt(i32), std.math.maxInt(i32)));
}

fn placementOf(ip: *Interp, o: Options, name: []const u8, span: Span) Error!kitty.graphics.Placement {
    var p: kitty.graphics.Placement = .{
        .columns = try o.maybe("columns"),
        .rows = try o.maybe("rows"),
        .placement_id = try o.maybe("placement"),
        .keep_cursor = try o.flag("keepCursor", false),
        .cell_x = (try o.maybe("cellX")) orelse 0,
        .cell_y = (try o.maybe("cellY")) orelse 0,
        .virtual = try o.flag("virtual", false),
    };
    if ((p.columns orelse 1) == 0 or (p.rows orelse 1) == 0) return ip.raise(span, "{s}: columns and rows start at 1", .{name});
    if (o.get("z") != null) p.z = try signed(o, "z");
    if (o.get("crop")) |c| {
        const crop = try Options.of(ip, name, c, &.{ "x", "y", "width", "height" }, span);
        p.crop = .{
            .x = (try crop.maybe("x")) orelse 0,
            .y = (try crop.maybe("y")) orelse 0,
            .width = (try crop.maybe("width")) orelse 0,
            .height = (try crop.maybe("height")) orelse 0,
        };
    }
    if (o.get("relative")) |v| {
        const r = try Options.of(ip, name, v, &.{ "image", "placement", "columns", "rows" }, span);
        const parent = (try r.maybe("image")) orelse 0;
        const placement = (try r.maybe("placement")) orelse 0;
        if (parent == 0 or placement == 0) return ip.raise(span, "{s}: relative needs the parent's image id and placement", .{name});
        if (p.virtual) return ip.raise(span, "{s}: a virtual placement cannot be relative", .{name});
        p.relative = .{ .image_id = parent, .placement_id = placement, .columns = try signed(r, "columns"), .rows = try signed(r, "rows") };
    }
    return p;
}

/// What is sent: the bytes themselves, or the name of a file or object.
const Source = struct {
    format: kitty.graphics.Format,
    width: u32,
    height: u32,
    medium: kitty.graphics.Medium,
    payload: []const u8,
    zlib: bool,
    size: ?u32,
    offset: ?u32,
    /// A file dksh made for the terminal to take away.
    made: ?[:0]const u8 = null,

    /// Remove what the terminal did not take.
    fn cleanUp(s: Source) void {
        const path = s.made orelse return;
        if (s.medium == .shared_memory and builtin.os.tag != .linux) {
            _ = std.c.shm_unlink(path.ptr);
        } else _ = linux.unlink(path.ptr);
    }
};

fn mediumOf(ip: *Interp, o: Options, name: []const u8, span: Span) Error!kitty.graphics.Medium {
    const text = try o.text("medium", "direct");
    const names = [_]struct { []const u8, kitty.graphics.Medium }{
        .{ "direct", .direct },
        .{ "file", .file },
        .{ "tempFile", .temporary_file },
        .{ "sharedMemory", .shared_memory },
    };
    for (names) |n| {
        if (std.mem.eql(u8, text, n[0])) return n[1];
    }
    return ip.raise(span, "{s}: medium is \"direct\", \"file\", \"tempFile\" or \"sharedMemory\"", .{name});
}

/// A new file only the user can read, with a name the terminal accepts.
fn makeFile(ip: *Interp, name: []const u8, directory: []const u8, data: []const u8, span: Span) Error![:0]const u8 {
    var random: [8]u8 = undefined;
    if (linux.errno(linux.getrandom(&random, random.len, 0)) != .SUCCESS) return ip.raise(span, "{s}: no random numbers", .{name});
    // Where there is no /dev/shm (the BSDs, macOS) the object is made the way the terminal opens it: shm_open.
    const posix_shm = builtin.os.tag != .linux and std.mem.eql(u8, directory, "/dev/shm");
    const path = sys.dupeZ(mem.gpa, mem.print("{s}/{s}-dksh-{x}", .{
        if (posix_shm) "" else directory,
        kitty.graphics.temporary_file_marker,
        std.mem.readInt(u64, &random, .little),
    })) catch @panic("out of memory");
    const fd: i32 = if (posix_shm) blk: {
        const flags: c_int = @bitCast(std.c.O{ .ACCMODE = .RDWR, .CREAT = true, .EXCL = true });
        const r = std.c.shm_open(path.ptr, flags, @as(c_uint, 0o600));
        if (r < 0) return ip.raise(span, "{s}: cannot make a shared memory object", .{name});
        break :blk r;
    } else sys.open(mem.gpa, path, .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .NOFOLLOW = true, .CLOEXEC = true }, 0o600) catch
        return ip.raise(span, "{s}: cannot make a file in {s}", .{ name, directory });
    defer sys.close(fd);
    if (posix_shm and data.len > 0) {
        // A POSIX shared memory object is sized and then filled through a mapping; FreeBSD has no write on it.
        const fail = struct {
            fn at(p_: [:0]const u8) void {
                _ = std.c.shm_unlink(p_.ptr);
            }
        };
        if (std.c.ftruncate(fd, @intCast(data.len)) != 0) {
            fail.at(path);
            return ip.raise(span, "{s}: cannot size the shared memory object", .{name});
        }
        const map = std.c.mmap(null, data.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
        if (map == std.c.MAP_FAILED) {
            fail.at(path);
            return ip.raise(span, "{s}: cannot map the shared memory object", .{name});
        }
        const bytes: [*]u8 = @ptrCast(map);
        @memcpy(bytes[0..data.len], data);
        _ = std.c.munmap(@ptrCast(@alignCast(map)), data.len);
        return path;
    }
    var rest = data;
    while (rest.len > 0) {
        const rc = linux.write(fd, rest.ptr, rest.len);
        const e = linux.errno(rc);
        if (e == .INTR) continue;
        if (e != .SUCCESS or rc == 0) {
            if (posix_shm) _ = std.c.shm_unlink(path.ptr) else _ = linux.unlink(path.ptr);
            return ip.raise(span, "{s}: cannot write to {s}", .{ name, directory });
        }
        rest = rest[rc..];
    }
    return path;
}

/// Check the data and the settings about it. Nothing is made yet.
fn sourceOf(ip: *Interp, o: Options, name: []const u8, data_value: Value, span: Span) Error!Source {
    if (data_value != .str) return ip.raise(span, "{s} needs the picture's data (readFile), got {s}", .{ name, data_value.typeName() });
    const data = data_value.str;
    const format_name = try o.text("format", "png");
    const format: kitty.graphics.Format = if (std.mem.eql(u8, format_name, "png"))
        .png
    else if (std.mem.eql(u8, format_name, "rgb"))
        .rgb
    else if (std.mem.eql(u8, format_name, "rgba"))
        .rgba
    else
        return ip.raise(span, "{s}: format is \"png\", \"rgb\" or \"rgba\"", .{name});
    var s: Source = .{
        .format = format,
        .width = (try o.maybe("width")) orelse 0,
        .height = (try o.maybe("height")) orelse 0,
        .medium = try mediumOf(ip, o, name, span),
        .payload = data,
        .zlib = try o.flag("zlib", false),
        .size = try o.maybe("length"),
        .offset = try o.maybe("start"),
    };
    if ((s.size != null or s.offset != null) and s.medium != .file) return ip.raise(span, "{s}: start and length are for medium \"file\"", .{name});
    if (format != .png and (s.width == 0 or s.height == 0)) return ip.raise(span, "{s}: pixel data needs width and height", .{name});
    const uncompressed = try o.maybe("uncompressedSize");
    if (format == .png and s.zlib) {
        s.size = uncompressed orelse return ip.raise(span, "{s}: compressed PNG data needs uncompressedSize", .{name});
    } else if (uncompressed != null) {
        return ip.raise(span, "{s}: uncompressedSize is for compressed PNG data", .{name});
    }
    if (s.medium == .file) {
        if (data.len == 0 or std.mem.indexOfScalar(u8, data, 0) != null) return ip.raise(span, "{s}: medium \"file\" needs a path", .{name});
        const absolute = if (std.fs.path.isAbsolute(data)) data else blk: {
            const dir = sys.getcwd(mem.gpa) catch return ip.raise(span, "{s}: cannot tell the current folder", .{name});
            break :blk mem.print("{s}/{s}", .{ dir, data });
        };
        if (sys.kindOf(mem.gpa, absolute) != .file) return ip.raise(span, "{s}: no file {s}", .{ name, term.clean(data, false) });
        s.payload = absolute;
        return s;
    }
    if (format == .png) {
        if (!s.zlib and !std.mem.startsWith(u8, data, "\x89PNG\r\n\x1a\n")) return ip.raise(span, "{s}: this is not PNG data; for pixels give format, width and height", .{name});
    } else {
        const per: u64 = if (format == .rgb) 3 else 4;
        if (!s.zlib and @as(u64, s.width) * s.height * per != data.len) return ip.raise(span, "{s}: {d} by {d} {s} is {d} bytes, got {d}", .{ name, s.width, s.height, format_name, @as(u64, s.width) * s.height * per, data.len });
    }
    if (data.len == 0) return ip.raise(span, "{s}: the picture is empty", .{name});
    return s;
}

/// For the media the terminal takes away: put the bytes where it can.
fn prepare(ip: *Interp, s: *Source, name: []const u8, span: Span) Error!void {
    switch (s.medium) {
        .temporary_file => {
            s.made = try makeFile(ip, name, "/tmp", s.payload, span);
            s.payload = s.made.?;
        },
        .shared_memory => {
            // macOS keeps a shared memory name to 31 characters; the terminal looks for the marker in a longer one.
            if (builtin.os.tag == .macos) return ip.raise(span, "{s}: medium \"sharedMemory\" is not possible on macOS (its names are 31 characters at most); use \"tempFile\"", .{name});
            // A POSIX shared memory object is a file here; its name is the
            // file's without the folder.
            s.made = try makeFile(ip, name, "/dev/shm", s.payload, span);
            s.payload = if (builtin.os.tag == .linux) s.made.?["/dev/shm".len..] else s.made.?;
        },
        .direct, .file => {},
    }
}

fn takenAway(medium: kitty.graphics.Medium) bool {
    return medium == .temporary_file or medium == .shared_memory;
}

/// Send commands, and when `check` is set turn a refusal into an error.
fn send(ip: *Interp, name: []const u8, commands: []const u8, about: Image, check: bool, span: Span) Error!term.Answer {
    if (!check) {
        sys.write(1, commands);
        return .{};
    }
    const answer = term.exchange(commands, about, ip.interactive) orelse return ip.raise(span, "{s}: cannot ask the terminal", .{name});
    if (!answer.ok) return ip.raise(span, "{s}: the terminal refused: {s}", .{ name, term.clean(answer.message, false) });
    return answer;
}

pub fn image(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const name = "term.image";
    const o = try Options.of(ip, name, if (args.len > 1) args[1] else null, &(placement_keys ++ data_keys ++ [_][]const u8{ "id", "number", "show" }), span);
    var s = try sourceOf(ip, o, name, args[0], span);
    const p = try placementOf(ip, o, name, span);
    var id: ?u32 = null;
    if (o.get("id")) |v| id = positive(v) orelse return ip.raise(span, "{s}: an image id is a number above 0", .{name});
    var number: ?u32 = null;
    if (o.get("number")) |v| number = positive(v) orelse return ip.raise(span, "{s}: an image number is a number above 0", .{name});
    if (id != null and number != null) return ip.raise(span, "{s}: give id or number, not both", .{name});
    const show = try o.flag("show", true);
    // The terminal must be asked for the id it chose, and a file it should
    // take must not be removed before it has.
    const check = try o.flag("check", true) or number != null or takenAway(s.medium);
    try needGraphics(ip, name, span);
    if (number == null and id == null) id = term.newImageId();
    try prepare(ip, &s, name, span);
    defer s.cleanUp();

    // Kitty does not check the parent of a relative placement made while
    // transmitting, so that one is sent as a command of its own.
    const together = show and p.relative == null;
    const here: kitty.graphics.Placement = if (together) p else .{};
    var out: std.Io.Writer.Allocating = .init(mem.gpa);
    kitty.graphics.writeImage(&out.writer, s.payload, .{
        .format = s.format,
        .action = if (together) .transmit_display else .transmit,
        .width = s.width,
        .height = s.height,
        .columns = here.columns,
        .rows = here.rows,
        .id = id,
        .number = number,
        .placement_id = here.placement_id,
        .crop = here.crop,
        .z = here.z,
        .cell_x = here.cell_x,
        .cell_y = here.cell_y,
        .virtual = here.virtual,
        .keep_cursor = here.keep_cursor,
        .quiet = !check,
        .medium = s.medium,
        .zlib = s.zlib,
        .size = s.size,
        .offset = s.offset,
        .passthrough = term.passthrough(),
    }) catch return ip.raise(span, "{s}: cannot send this picture", .{name});
    const about: Image = if (number) |n| .{ .number = n } else .{ .id = id.? };
    if (show and !together) {
        var put = p;
        put.quiet = !check;
        kitty.graphics.writePlaceImage(&out.writer, about, put, term.passthrough()) catch @panic("out of memory");
    }
    if (id) |v| term.remember(v);
    const answer = send(ip, name, out.written(), about, check, span) catch |e| {
        if (id) |v| term.forget(v);
        return e;
    };
    if (number != null) {
        const chosen = answer.id orelse return ip.raise(span, "{s}: the terminal did not say which id it chose", .{name});
        term.remember(chosen);
        return .{ .int = chosen };
    }
    return .{ .int = id.? };
}

pub fn placeImage(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const name = "term.placeImage";
    const o = try Options.of(ip, name, if (args.len > 1) args[1] else null, &placement_keys, span);
    const ref = try reference(ip, name, args[0], span);
    var p = try placementOf(ip, o, name, span);
    const check = try o.flag("check", true);
    p.quiet = !check;
    try needGraphics(ip, name, span);
    var out: std.Io.Writer.Allocating = .init(mem.gpa);
    kitty.graphics.writePlaceImage(&out.writer, ref, p, term.passthrough()) catch @panic("out of memory");
    _ = try send(ip, name, out.written(), ref, check, span);
    return .null_;
}

fn writeDelete(what: kitty.graphics.Delete, free: bool) void {
    var out: std.Io.Writer.Allocating = .init(mem.gpa);
    kitty.graphics.writeDelete(&out.writer, what, free, true, term.passthrough()) catch @panic("out of memory");
    sys.write(1, out.written());
}

pub fn deleteImage(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const name = "term.deleteImage";
    const ref = try reference(ip, name, args[0], span);
    try needGraphics(ip, name, span);
    switch (ref) {
        .id => |id| {
            writeDelete(.{ .image = .{ .id = id } }, true);
            term.forget(id);
        },
        .number => |n| writeDelete(.{ .number = .{ .number = n } }, true),
    }
    return .null_;
}

fn pair(ip: *Interp, name: []const u8, what: []const u8, v: Value, span: Span) Error![2]u32 {
    if (v == .array and v.array.items.items.len == 2) {
        const a = v.array.items.items[0];
        const b = v.array.items.items[1];
        if (a == .int and b == .int and a.int >= 0 and b.int >= 0 and a.int < std.math.maxInt(u32) and b.int < std.math.maxInt(u32)) {
            return .{ @intCast(a.int), @intCast(b.int) };
        }
    }
    return ip.raise(span, "{s}: `{s}` is a list of two numbers", .{ name, what });
}

/// With no argument, every picture this shell has put up. A map names what to
/// delete, and may reach pictures other programs put there.
pub fn deleteImages(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const name = "term.deleteImages";
    if (args.len == 0 or args[0] == .null_) {
        if (sys.isatty(1)) term.deleteImages();
        return .null_;
    }
    const o = try Options.of(ip, name, args[0], &.{ "all", "image", "placement", "cursor", "frames", "frame", "cell", "z", "idRange", "column", "row", "keep" }, span);
    const free = !try o.flag("keep", false);

    var selectors: u32 = 0;
    for ([_][]const u8{ "all", "image", "cursor", "frames", "cell", "idRange", "column", "row" }) |key| {
        if (o.get(key) != null) selectors += 1;
    }
    const z: ?i32 = if (o.get("z") != null) try signed(o, "z") else null;
    // z alone is a selector; with cell it narrows it.
    if (z != null and o.get("cell") == null) selectors += 1;
    if (selectors != 1) return ip.raise(span, "{s}: name one thing to delete: all, image, cursor, frames, cell, z, idRange, column or row", .{name});
    const placement = try o.maybe("placement");
    if (placement != null and o.get("image") == null) return ip.raise(span, "{s}: `placement` goes with `image`", .{name});
    const frame = try o.maybe("frame");
    if (frame != null and (o.get("frames") == null or frame.? == 0)) return ip.raise(span, "{s}: `frame` goes with `frames`, and frames are numbered from 1", .{name});

    const what: kitty.graphics.Delete = if (o.get("image")) |v| switch (try reference(ip, name, v, span)) {
        .id => |id| .{ .image = .{ .id = id, .placement = placement } },
        .number => |n| .{ .number = .{ .number = n, .placement = placement } },
    } else if (o.get("frames")) |v| blk: {
        const ref = try reference(ip, name, v, span);
        break :blk if (frame) |n| .{ .frame = .{ .image = ref, .number = n } } else .{ .frames = ref };
    } else if (o.get("cell")) |v| blk: {
        // Cells count from 0 here, as for term.moveTo, and from 1 on the wire.
        const c = try pair(ip, name, "cell", v, span);
        break :blk if (z) |level| .{ .cell_z = .{ .x = c[0] + 1, .y = c[1] + 1, .z = level } } else .{ .cell = .{ .x = c[0] + 1, .y = c[1] + 1 } };
    } else if (o.get("idRange")) |v| blk: {
        const r = try pair(ip, name, "idRange", v, span);
        if (r[0] == 0 or r[1] < r[0]) return ip.raise(span, "{s}: idRange goes from a first id to a last one", .{name});
        break :blk .{ .id_range = .{ .first = r[0], .last = r[1] } };
    } else if (o.get("column") != null)
        .{ .column = ((try o.maybe("column")) orelse 0) +| 1 }
    else if (o.get("row") != null)
        .{ .row = ((try o.maybe("row")) orelse 0) +| 1 }
    else if (z) |level|
        .{ .z = level }
    else if (try o.flag("cursor", false))
        .at_cursor
    else if (try o.flag("all", false))
        .visible
    else
        return ip.raise(span, "{s}: all and cursor are given as true", .{name});

    try needGraphics(ip, name, span);
    writeDelete(what, free);
    if (what == .image and what.image.placement == null and free) term.forget(what.image.id);
    return .null_;
}

/// Print the cells a virtual placement shows itself in.
pub fn placeholder(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const name = "term.placeholder";
    const id = positive(args[0]) orelse return ip.raise(span, "{s}: needs the image id term.image gave", .{name});
    const o = try Options.of(ip, name, args[1], &.{ "columns", "rows", "placement", "x", "y" }, span);
    const columns = (try o.maybe("columns")) orelse 0;
    const rows = (try o.maybe("rows")) orelse 0;
    const limit = kitty.placeholder.diacritics.len;
    if (columns == 0 or rows == 0 or columns > limit or rows > limit) return ip.raise(span, "{s}: columns and rows are from 1 to {d}", .{ name, limit });
    const x = try o.maybe("x");
    const y = try o.maybe("y");
    if ((x == null) != (y == null)) return ip.raise(span, "{s}: give both x and y, or neither", .{name});
    const placement = try o.maybe("placement");
    try needGraphics(ip, name, span);
    var out: std.Io.Writer.Allocating = .init(mem.gpa);
    var row: u32 = 0;
    while (row < rows) : (row += 1) {
        if (x) |column| {
            out.writer.writeAll(terminfo.moveTo(@intCast(@min(column, 100_000)), @intCast(@min(y.?, 100_000) + row))) catch @panic("out of memory");
        } else if (row > 0) {
            out.writer.writeAll("\n") catch @panic("out of memory");
        }
        kitty.placeholder.writeRow(&out.writer, .{ .image_id = id, .placement_id = placement, .columns = columns }, row) catch
            return ip.raise(span, "{s}: a placement is at most {d}", .{ name, 0xffffff });
    }
    sys.write(1, out.written());
    return .null_;
}

pub fn addFrame(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const name = "term.addFrame";
    const o = try Options.of(ip, name, if (args.len > 2) args[2] else null, &(data_keys ++ [_][]const u8{ "x", "y", "base", "edit", "gap", "replace", "background" }), span);
    const ref = try reference(ip, name, args[0], span);
    var s = try sourceOf(ip, o, name, args[1], span);
    const check = try o.flag("check", true) or takenAway(s.medium);
    var frame: kitty.animation.Frame = .{
        .format = s.format,
        .width = s.width,
        .height = s.height,
        .x = (try o.maybe("x")) orelse 0,
        .y = (try o.maybe("y")) orelse 0,
        .base = try o.maybe("base"),
        .edit = try o.maybe("edit"),
        .replace = try o.flag("replace", false),
        .background = try o.maybe("background"),
        .medium = s.medium,
        .zlib = s.zlib,
        .size = s.size,
        .offset = s.offset,
        .quiet = !check,
    };
    if (o.get("gap") != null) frame.gap = try signed(o, "gap");
    try needGraphics(ip, name, span);
    frame.passthrough = term.passthrough();
    try prepare(ip, &s, name, span);
    defer s.cleanUp();
    var out: std.Io.Writer.Allocating = .init(mem.gpa);
    kitty.animation.writeFrame(&out.writer, ref, s.payload, frame) catch return ip.raise(span, "{s}: cannot send this frame", .{name});
    _ = try send(ip, name, out.written(), ref, check, span);
    return .null_;
}

pub fn animate(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const name = "term.animate";
    const o = try Options.of(ip, name, args[1], &.{ "state", "current", "frame", "gap", "loops", "check" }, span);
    const ref = try reference(ip, name, args[0], span);
    const check = try o.flag("check", true);
    var c: kitty.animation.Control = .{
        .current = try o.maybe("current"),
        .frame = try o.maybe("frame"),
        .loops = try o.maybe("loops"),
        .quiet = !check,
    };
    if (o.get("gap") != null) c.gap = try signed(o, "gap");
    if (o.get("state") != null) {
        const text = try o.text("state", "");
        c.state = if (std.mem.eql(u8, text, "run"))
            .run
        else if (std.mem.eql(u8, text, "stop"))
            .stop
        else if (std.mem.eql(u8, text, "loading"))
            .run_loading
        else
            return ip.raise(span, "{s}: state is \"run\", \"stop\" or \"loading\"", .{name});
    }
    try needGraphics(ip, name, span);
    var out: std.Io.Writer.Allocating = .init(mem.gpa);
    kitty.animation.writeControl(&out.writer, ref, c, term.passthrough()) catch @panic("out of memory");
    _ = try send(ip, name, out.written(), ref, check, span);
    return .null_;
}

pub fn composeFrames(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const name = "term.composeFrames";
    const o = try Options.of(ip, name, if (args.len > 3) args[3] else null, &.{ "width", "height", "sourceX", "sourceY", "x", "y", "replace", "check" }, span);
    const ref = try reference(ip, name, args[0], span);
    const source = positive(args[1]) orelse return ip.raise(span, "{s}: frames are numbered from 1", .{name});
    const destination = positive(args[2]) orelse return ip.raise(span, "{s}: frames are numbered from 1", .{name});
    const check = try o.flag("check", true);
    const c: kitty.animation.Compose = .{
        .source = source,
        .destination = destination,
        .width = try o.maybe("width"),
        .height = try o.maybe("height"),
        .source_x = (try o.maybe("sourceX")) orelse 0,
        .source_y = (try o.maybe("sourceY")) orelse 0,
        .x = (try o.maybe("x")) orelse 0,
        .y = (try o.maybe("y")) orelse 0,
        .replace = try o.flag("replace", false),
        .quiet = !check,
    };
    try needGraphics(ip, name, span);
    var out: std.Io.Writer.Allocating = .init(mem.gpa);
    kitty.animation.writeCompose(&out.writer, ref, c, term.passthrough()) catch @panic("out of memory");
    _ = try send(ip, name, out.written(), ref, check, span);
    return .null_;
}
