// SPDX-License-Identifier: GPL-2.0-or-later
//! The `gfx` group: DOS-level 3D. A software rasterizer with a z-buffer draws
//! meshes (cube, sphere, cone, cylinder, torus, plane, or an OBJ file) into a
//! pixel buffer, as wire frames or with flat or Gouraud shading. The scene and
//! the camera are plain script values; only the inner loops are native.
//!
//! `gfx.show` puts a buffer on the terminal at the best level it has: real
//! pixels (Kitty graphics), half-block cells in true color, or plain text.
//!
//! Conventions: x to the right, y up, z toward the viewer's back (a camera at
//! `[0, 0, 3]` looks at the origin). Front faces wind counter-clockwise as seen
//! from outside. A color is 0xRRGGBB. Nothing nearer the camera than 0.05 is
//! drawn: a triangle with a corner closer than that is dropped, not clipped.

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const value = @import("value.zig");
const term = @import("term.zig");
const screen = @import("screen.zig");
const graphics = @import("graphics.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;

fn native(comptime name: []const u8, comptime min: u8, comptime max: u8, comptime f: value.NativeFn) value.Native {
    return .{ .name = "gfx." ++ name, .call = f, .min_args = min, .max_args = max };
}

/// The members of the `gfx` group.
pub const natives = [_]value.Native{
    native("buffer", 2, 2, bufferNew),
    native("free", 1, 1, bufferFree),
    native("size", 1, 1, bufferSize),
    native("clear", 1, 2, clear),
    native("pixel", 4, 4, pixelSet),
    native("get", 3, 3, pixelGet),
    native("line", 6, 6, lineDraw),
    native("rect", 6, 6, rectFill),
    native("mesh", 1, 2, meshNew),
    native("loadObj", 1, 1, loadObj),
    native("freeMesh", 1, 1, meshFree),
    native("render", 3, 4, render),
    native("checksum", 1, 1, checksum),
    native("bytes", 1, 1, bytes),
    native("text", 1, 2, textOf),
    native("blocks", 1, 2, blocksOf),
    native("show", 1, 2, show),
};

// ------------------------------------------------------------------ vectors

const Vec = [3]f32;

fn sub(a: Vec, b: Vec) Vec {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
}
fn add(a: Vec, b: Vec) Vec {
    return .{ a[0] + b[0], a[1] + b[1], a[2] + b[2] };
}
fn scale(a: Vec, k: f32) Vec {
    return .{ a[0] * k, a[1] * k, a[2] * k };
}
fn dot(a: Vec, b: Vec) f32 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}
fn cross(a: Vec, b: Vec) Vec {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}
fn length(a: Vec) f32 {
    return @sqrt(dot(a, a));
}
fn unit(a: Vec) Vec {
    const l = length(a);
    return if (l < 1e-12) .{ 0, 0, 0 } else scale(a, 1 / l);
}

// -------------------------------------------------------------------- meshes

const Tri = struct {
    i: [3]u32,
    /// Bit k set: the edge from corner k to corner k+1 shows in a wire frame.
    edges: u8 = 7,
};

const Mesh = struct {
    v: []Vec,
    n: []Vec,
    t: []Tri,
};

const Builder = struct {
    v: std.ArrayList(Vec) = .empty,
    t: std.ArrayList(Tri) = .empty,

    fn vert(b: *Builder, p: Vec) u32 {
        b.v.append(mem.gpa, p) catch @panic("out of memory");
        return @intCast(b.v.items.len - 1);
    }

    fn tri(b: *Builder, a: u32, c: u32, d: u32, edges: u8) void {
        b.t.append(mem.gpa, .{ .i = .{ a, c, d }, .edges = edges }) catch @panic("out of memory");
    }

    /// A quad a b c d as two triangles; the diagonal does not show.
    fn quad(b: *Builder, a: u32, c: u32, d: u32, e: u32) void {
        b.tri(a, c, d, 0b011);
        b.tri(a, d, e, 0b110);
    }

    /// Make every triangle face away from the point `inside(centroid)` names.
    fn orient(b: *Builder, comptime inside: fn (Vec) Vec) void {
        for (b.t.items) |*t| {
            const p = [3]Vec{ b.v.items[t.i[0]], b.v.items[t.i[1]], b.v.items[t.i[2]] };
            const n = cross(sub(p[1], p[0]), sub(p[2], p[0]));
            const c = scale(add(add(p[0], p[1]), p[2]), 1.0 / 3.0);
            if (dot(n, sub(c, inside(c))) < 0) {
                // (a, b, c) becomes (a, c, b); the edges are renamed to match.
                std.mem.swap(u32, &t.i[1], &t.i[2]);
                const e = t.edges;
                t.edges = ((e >> 2) & 1) | (e & 2) | ((e & 1) << 2);
            }
        }
    }

    /// Smooth normals: the average of the faces that share a vertex.
    fn finish(b: *Builder) Mesh {
        const n = mem.gpa.alloc(Vec, b.v.items.len) catch @panic("out of memory");
        @memset(n, .{ 0, 0, 0 });
        for (b.t.items) |t| {
            const p = [3]Vec{ b.v.items[t.i[0]], b.v.items[t.i[1]], b.v.items[t.i[2]] };
            const f = cross(sub(p[1], p[0]), sub(p[2], p[0]));
            for (t.i) |k| n[k] = add(n[k], f);
        }
        for (n) |*x| x.* = unit(x.*);
        return .{
            .v = b.v.toOwnedSlice(mem.gpa) catch @panic("out of memory"),
            .n = n,
            .t = b.t.toOwnedSlice(mem.gpa) catch @panic("out of memory"),
        };
    }
};

fn origin(_: Vec) Vec {
    return .{ 0, 0, 0 };
}

fn onRing(p: Vec) Vec {
    // The middle of the tube of the torus nearest p.
    const r = @sqrt(p[0] * p[0] + p[2] * p[2]);
    if (r < 1e-9) return .{ 0, 0, 0 };
    return .{ p[0] / r * torus_major, 0, p[2] / r * torus_major };
}

const torus_major: f32 = 0.35;
const torus_minor: f32 = 0.15;

fn cubeMesh() Mesh {
    var b: Builder = .{};
    // normal, u, v with u x v = normal
    const faces = [6][3]Vec{
        .{ .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } },
        .{ .{ -1, 0, 0 }, .{ 0, 0, 1 }, .{ 0, 1, 0 } },
        .{ .{ 0, 1, 0 }, .{ 0, 0, 1 }, .{ 1, 0, 0 } },
        .{ .{ 0, -1, 0 }, .{ 1, 0, 0 }, .{ 0, 0, 1 } },
        .{ .{ 0, 0, 1 }, .{ 1, 0, 0 }, .{ 0, 1, 0 } },
        .{ .{ 0, 0, -1 }, .{ 0, 1, 0 }, .{ 1, 0, 0 } },
    };
    for (faces) |f| {
        const c = scale(f[0], 0.5);
        const u = scale(f[1], 0.5);
        const w = scale(f[2], 0.5);
        const a = b.vert(sub(sub(c, u), w));
        const d = b.vert(sub(add(c, u), w));
        const e = b.vert(add(add(c, u), w));
        const g = b.vert(add(sub(c, u), w));
        b.quad(a, d, e, g);
    }
    return b.finish();
}

fn sphereMesh(seg: u32) Mesh {
    var b: Builder = .{};
    const rings = seg;
    const sectors = seg * 2;
    var r: u32 = 0;
    while (r <= rings) : (r += 1) {
        const th = std.math.pi * @as(f32, @floatFromInt(r)) / @as(f32, @floatFromInt(rings));
        var s: u32 = 0;
        while (s < sectors) : (s += 1) {
            const ph = 2 * std.math.pi * @as(f32, @floatFromInt(s)) / @as(f32, @floatFromInt(sectors));
            _ = b.vert(.{ 0.5 * @sin(th) * @cos(ph), 0.5 * @cos(th), 0.5 * @sin(th) * @sin(ph) });
        }
    }
    r = 0;
    while (r < rings) : (r += 1) {
        var s: u32 = 0;
        while (s < sectors) : (s += 1) {
            const s2 = (s + 1) % sectors;
            b.quad(r * sectors + s, r * sectors + s2, (r + 1) * sectors + s2, (r + 1) * sectors + s);
        }
    }
    b.orient(origin);
    return b.finish();
}

fn pointOnCircle(y: f32, radius: f32, k: u32, n: u32) Vec {
    const a = 2 * std.math.pi * @as(f32, @floatFromInt(k % n)) / @as(f32, @floatFromInt(n));
    return .{ radius * @cos(a), y, radius * @sin(a) };
}

fn cylinderMesh(seg: u32) Mesh {
    var b: Builder = .{};
    var s: u32 = 0;
    while (s < seg) : (s += 1) {
        const a = b.vert(pointOnCircle(-0.5, 0.5, s, seg));
        const c = b.vert(pointOnCircle(-0.5, 0.5, s + 1, seg));
        const d = b.vert(pointOnCircle(0.5, 0.5, s + 1, seg));
        const e = b.vert(pointOnCircle(0.5, 0.5, s, seg));
        b.quad(a, c, d, e);
    }
    inline for (.{ -0.5, 0.5 }) |y| {
        const mid = b.vert(.{ 0, y, 0 });
        s = 0;
        while (s < seg) : (s += 1) {
            const p = b.vert(pointOnCircle(y, 0.5, s, seg));
            const q = b.vert(pointOnCircle(y, 0.5, s + 1, seg));
            b.tri(mid, p, q, 0b110);
        }
    }
    b.orient(origin);
    return b.finish();
}

fn coneMesh(seg: u32) Mesh {
    var b: Builder = .{};
    var s: u32 = 0;
    while (s < seg) : (s += 1) {
        const p = b.vert(pointOnCircle(-0.5, 0.5, s, seg));
        const q = b.vert(pointOnCircle(-0.5, 0.5, s + 1, seg));
        const apex = b.vert(.{ 0, 0.5, 0 });
        b.tri(p, q, apex, 0b011);
    }
    const mid = b.vert(.{ 0, -0.5, 0 });
    s = 0;
    while (s < seg) : (s += 1) {
        const p = b.vert(pointOnCircle(-0.5, 0.5, s, seg));
        const q = b.vert(pointOnCircle(-0.5, 0.5, s + 1, seg));
        b.tri(mid, p, q, 0b110);
    }
    b.orient(origin);
    return b.finish();
}

fn torusMesh(seg: u32) Mesh {
    var b: Builder = .{};
    const around = seg * 2;
    const tube = @max(seg / 2, 3);
    var i: u32 = 0;
    while (i < around) : (i += 1) {
        const a = 2 * std.math.pi * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(around));
        var j: u32 = 0;
        while (j < tube) : (j += 1) {
            const t = 2 * std.math.pi * @as(f32, @floatFromInt(j)) / @as(f32, @floatFromInt(tube));
            const r = torus_major + torus_minor * @cos(t);
            _ = b.vert(.{ r * @cos(a), torus_minor * @sin(t), r * @sin(a) });
        }
    }
    i = 0;
    while (i < around) : (i += 1) {
        const inext = (i + 1) % around;
        var j: u32 = 0;
        while (j < tube) : (j += 1) {
            const j2 = (j + 1) % tube;
            b.quad(i * tube + j, inext * tube + j, inext * tube + j2, i * tube + j2);
        }
    }
    b.orient(onRing);
    return b.finish();
}

fn planeMesh() Mesh {
    var b: Builder = .{};
    const a = b.vert(.{ -0.5, 0, -0.5 });
    const c = b.vert(.{ -0.5, 0, 0.5 });
    const d = b.vert(.{ 0.5, 0, 0.5 });
    const e = b.vert(.{ 0.5, 0, -0.5 });
    b.quad(a, c, d, e);
    // The underside is a second face with its own corners.
    const a2 = b.vert(.{ -0.5, 0, -0.5 });
    const c2 = b.vert(.{ -0.5, 0, 0.5 });
    const d2 = b.vert(.{ 0.5, 0, 0.5 });
    const e2 = b.vert(.{ 0.5, 0, -0.5 });
    b.quad(a2, e2, d2, c2);
    const m = b.finish();
    // Orient both faces: the first up, the second down.
    for (m.t, 0..) |*t, k| {
        const p = [3]Vec{ m.v[t.i[0]], m.v[t.i[1]], m.v[t.i[2]] };
        const n = cross(sub(p[1], p[0]), sub(p[2], p[0]));
        const want: f32 = if (k < 2) 1 else -1;
        if (n[1] * want < 0) {
            std.mem.swap(u32, &t.i[1], &t.i[2]);
            const e0 = t.edges;
            t.edges = ((e0 >> 2) & 1) | (e0 & 2) | ((e0 & 1) << 2);
        }
    }
    for (m.n, 0..) |*n, k| n.* = .{ 0, if (k < 4) 1 else -1, 0 };
    return m;
}

// ------------------------------------------------------------------- storage

const Buffer = struct {
    w: u32,
    h: u32,
    px: []u8, // RGBA
    z: []f32, // 1 / depth; 0 is far away
};

var buffers: std.ArrayList(?*Buffer) = .empty;
var meshes: std.ArrayList(?*Mesh) = .empty;

const max_side: i64 = 4096;
const max_pixels: i64 = 16 * 1024 * 1024;

fn number(ip: *Interp, v: Value, span: Span, who: []const u8, what: []const u8) Error!f64 {
    return switch (v) {
        .int => |i| @floatFromInt(i),
        .float => |f| f,
        else => ip.raise(span, "{s}: {s} must be a number, got {s}", .{ who, what, v.typeName() }),
    };
}

fn whole(ip: *Interp, v: Value, span: Span, who: []const u8, what: []const u8) Error!i64 {
    return switch (v) {
        .int => |i| i,
        .float => |f| if (std.math.isFinite(f) and @abs(f) < 1e9) @intFromFloat(@round(f)) else ip.raise(span, "{s}: {s} is not a usable number", .{ who, what }),
        else => ip.raise(span, "{s}: {s} must be a number, got {s}", .{ who, what, v.typeName() }),
    };
}

fn bufferOf(ip: *Interp, v: Value, span: Span, who: []const u8) Error!*Buffer {
    if (v == .int and v.int >= 1 and v.int <= buffers.items.len) {
        if (buffers.items[@intCast(v.int - 1)]) |b| return b;
    }
    return ip.raise(span, "{s}: no such buffer; gfx.buffer(width, height) makes one", .{who});
}

fn meshOf(ip: *Interp, v: Value, span: Span, who: []const u8) Error!*Mesh {
    if (v == .int and v.int >= 1 and v.int <= meshes.items.len) {
        if (meshes.items[@intCast(v.int - 1)]) |m| return m;
    }
    return ip.raise(span, "{s}: no such mesh; gfx.mesh(\"cube\") makes one", .{who});
}

/// 0xRRGGBB, or [r, g, b] with 0 to 255.
fn colorOf(ip: *Interp, v: Value, span: Span, who: []const u8) Error![3]u8 {
    switch (v) {
        .int => |i| {
            const c: u32 = @intCast(@as(u64, @bitCast(i)) & 0xffffff);
            return .{ @truncate(c >> 16), @truncate(c >> 8), @truncate(c) };
        },
        .array => |a| {
            if (a.items.items.len != 3) return ip.raise(span, "{s}: a color is 0xRRGGBB or [r, g, b]", .{who});
            var out: [3]u8 = undefined;
            for (a.items.items, 0..) |x, k| {
                const f = try number(ip, x, span, who, "a color channel");
                out[k] = @intFromFloat(std.math.clamp(@round(f), 0, 255));
            }
            return out;
        },
        else => return ip.raise(span, "{s}: a color is 0xRRGGBB or [r, g, b], got {s}", .{ who, v.typeName() }),
    }
}

fn vecOf(ip: *Interp, v: Value, span: Span, who: []const u8, what: []const u8) Error!Vec {
    if (v != .array or v.array.items.items.len != 3) return ip.raise(span, "{s}: {s} must be [x, y, z]", .{ who, what });
    var out: Vec = undefined;
    for (v.array.items.items, 0..) |x, k| out[k] = @floatCast(try number(ip, x, span, who, what));
    if (!std.math.isFinite(out[0]) or !std.math.isFinite(out[1]) or !std.math.isFinite(out[2])) return ip.raise(span, "{s}: {s} is not finite", .{ who, what });
    return out;
}

fn bufferNew(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const w = try whole(ip, args[0], span, "gfx.buffer", "the width");
    const h = try whole(ip, args[1], span, "gfx.buffer", "the height");
    if (w < 1 or h < 1 or w > max_side or h > max_side or w * h > max_pixels)
        return ip.raise(span, "gfx.buffer: a buffer is 1 to {d} pixels on a side, and at most {d} pixels", .{ max_side, max_pixels });
    const b = mem.gpa.create(Buffer) catch @panic("out of memory");
    const n: usize = @intCast(w * h);
    b.* = .{
        .w = @intCast(w),
        .h = @intCast(h),
        .px = mem.gpa.alloc(u8, n * 4) catch @panic("out of memory"),
        .z = mem.gpa.alloc(f32, n) catch @panic("out of memory"),
    };
    @memset(b.px, 0);
    @memset(b.z, 0);
    for (buffers.items, 0..) |slot, k| if (slot == null) {
        buffers.items[k] = b;
        return .{ .int = @intCast(k + 1) };
    };
    buffers.append(mem.gpa, b) catch @panic("out of memory");
    return .{ .int = @intCast(buffers.items.len) };
}

fn bufferFree(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const b = try bufferOf(ip, args[0], span, "gfx.free");
    mem.gpa.free(b.px);
    mem.gpa.free(b.z);
    mem.gpa.destroy(b);
    buffers.items[@intCast(args[0].int - 1)] = null;
    return .null_;
}

fn bufferSize(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const b = try bufferOf(ip, args[0], span, "gfx.size");
    const m = Value.newMap();
    m.put("width", .{ .int = b.w });
    m.put("height", .{ .int = b.h });
    return .{ .map = m };
}

fn clear(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const b = try bufferOf(ip, args[0], span, "gfx.clear");
    const c: [3]u8 = if (args.len > 1) try colorOf(ip, args[1], span, "gfx.clear") else .{ 0, 0, 0 };
    var i: usize = 0;
    while (i < b.px.len) : (i += 4) {
        b.px[i] = c[0];
        b.px[i + 1] = c[1];
        b.px[i + 2] = c[2];
        b.px[i + 3] = 255;
    }
    @memset(b.z, 0);
    return .null_;
}

fn put(b: *Buffer, x: i64, y: i64, c: [3]u8) void {
    if (x < 0 or y < 0 or x >= b.w or y >= b.h) return;
    const i = (@as(usize, @intCast(y)) * b.w + @as(usize, @intCast(x))) * 4;
    b.px[i] = c[0];
    b.px[i + 1] = c[1];
    b.px[i + 2] = c[2];
    b.px[i + 3] = 255;
}

fn pixelSet(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const b = try bufferOf(ip, args[0], span, "gfx.pixel");
    put(b, try whole(ip, args[1], span, "gfx.pixel", "x"), try whole(ip, args[2], span, "gfx.pixel", "y"), try colorOf(ip, args[3], span, "gfx.pixel"));
    return .null_;
}

fn pixelGet(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const b = try bufferOf(ip, args[0], span, "gfx.get");
    const x = try whole(ip, args[1], span, "gfx.get", "x");
    const y = try whole(ip, args[2], span, "gfx.get", "y");
    if (x < 0 or y < 0 or x >= b.w or y >= b.h) return .null_;
    const i = (@as(usize, @intCast(y)) * b.w + @as(usize, @intCast(x))) * 4;
    return .{ .int = (@as(i64, b.px[i]) << 16) | (@as(i64, b.px[i + 1]) << 8) | b.px[i + 2] };
}

/// Clip a line to the buffer (Liang-Barsky), then step it.
fn drawLine(b: *Buffer, x0: f64, y0: f64, x1: f64, y1: f64, c: [3]u8) void {
    const lim = 1e7;
    if (@abs(x0) > lim or @abs(y0) > lim or @abs(x1) > lim or @abs(y1) > lim) return;
    var t0: f64 = 0;
    var t1: f64 = 1;
    const dx = x1 - x0;
    const dy = y1 - y0;
    const p = [4]f64{ -dx, dx, -dy, dy };
    const q = [4]f64{ x0, @as(f64, @floatFromInt(b.w - 1)) - x0, y0, @as(f64, @floatFromInt(b.h - 1)) - y0 };
    for (p, q) |pk, qk| {
        if (pk == 0) {
            if (qk < 0) return;
        } else {
            const r = qk / pk;
            if (pk < 0) {
                if (r > t1) return;
                if (r > t0) t0 = r;
            } else {
                if (r < t0) return;
                if (r < t1) t1 = r;
            }
        }
    }
    var ax: i64 = @intFromFloat(@round(x0 + t0 * dx));
    var ay: i64 = @intFromFloat(@round(y0 + t0 * dy));
    const bx: i64 = @intFromFloat(@round(x0 + t1 * dx));
    const by: i64 = @intFromFloat(@round(y0 + t1 * dy));
    const sx: i64 = if (ax < bx) 1 else -1;
    const sy: i64 = if (ay < by) 1 else -1;
    const ddx: i64 = @intCast(@abs(bx - ax));
    const ddy: i64 = -@as(i64, @intCast(@abs(by - ay)));
    var err = ddx + ddy;
    while (true) {
        put(b, ax, ay, c);
        if (ax == bx and ay == by) break;
        const e2 = 2 * err;
        if (e2 >= ddy) {
            err += ddy;
            ax += sx;
        }
        if (e2 <= ddx) {
            err += ddx;
            ay += sy;
        }
    }
}

fn lineDraw(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const b = try bufferOf(ip, args[0], span, "gfx.line");
    const x0 = try number(ip, args[1], span, "gfx.line", "x0");
    const y0 = try number(ip, args[2], span, "gfx.line", "y0");
    const x1 = try number(ip, args[3], span, "gfx.line", "x1");
    const y1 = try number(ip, args[4], span, "gfx.line", "y1");
    if (!std.math.isFinite(x0 + y0 + x1 + y1)) return ip.raise(span, "gfx.line: the ends must be finite numbers", .{});
    drawLine(b, x0, y0, x1, y1, try colorOf(ip, args[5], span, "gfx.line"));
    return .null_;
}

fn rectFill(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const b = try bufferOf(ip, args[0], span, "gfx.rect");
    const x = try whole(ip, args[1], span, "gfx.rect", "x");
    const y = try whole(ip, args[2], span, "gfx.rect", "y");
    const w = try whole(ip, args[3], span, "gfx.rect", "width");
    const h = try whole(ip, args[4], span, "gfx.rect", "height");
    const c = try colorOf(ip, args[5], span, "gfx.rect");
    var yy = @max(y, 0);
    const y_end = @min(y + h, @as(i64, b.h));
    const x_start = @max(x, 0);
    const x_end = @min(x + w, @as(i64, b.w));
    while (yy < y_end) : (yy += 1) {
        var xx = x_start;
        while (xx < x_end) : (xx += 1) put(b, xx, yy, c);
    }
    return .null_;
}

// -------------------------------------------------------------- mesh values

fn storeMesh(m: Mesh) Value {
    const p = mem.gpa.create(Mesh) catch @panic("out of memory");
    p.* = m;
    for (meshes.items, 0..) |slot, k| if (slot == null) {
        meshes.items[k] = p;
        return .{ .int = @intCast(k + 1) };
    };
    meshes.append(mem.gpa, p) catch @panic("out of memory");
    return .{ .int = @intCast(meshes.items.len) };
}

fn meshNew(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .str) return ip.raise(span, "gfx.mesh: the kind is a string: cube, sphere, cone, cylinder, torus or plane", .{});
    var seg: u32 = 24;
    if (args.len > 1) {
        if (args[1] != .map) return ip.raise(span, "gfx.mesh: the second argument is {{segments: n}}", .{});
        var it = args[1].map.m.iterator();
        while (it.next()) |e| {
            if (!std.mem.eql(u8, e.key_ptr.*, "segments")) return ip.raise(span, "gfx.mesh: unknown option {s}; the option is segments", .{e.key_ptr.*});
        }
        if (args[1].map.get("segments")) |s| {
            const n = try whole(ip, s, span, "gfx.mesh", "segments");
            if (n < 3 or n > 256) return ip.raise(span, "gfx.mesh: segments is 3 to 256", .{});
            seg = @intCast(n);
        }
    }
    const kind = args[0].str;
    if (std.mem.eql(u8, kind, "cube")) return storeMesh(cubeMesh());
    if (std.mem.eql(u8, kind, "sphere")) return storeMesh(sphereMesh(@max(seg / 2, 3)));
    if (std.mem.eql(u8, kind, "cone")) return storeMesh(coneMesh(seg));
    if (std.mem.eql(u8, kind, "cylinder")) return storeMesh(cylinderMesh(seg));
    if (std.mem.eql(u8, kind, "torus")) return storeMesh(torusMesh(@max(seg / 2, 6)));
    if (std.mem.eql(u8, kind, "plane")) return storeMesh(planeMesh());
    return ip.raise(span, "gfx.mesh: no shape \"{s}\"; cube, sphere, cone, cylinder, torus or plane", .{kind});
}

fn meshFree(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const m = try meshOf(ip, args[0], span, "gfx.freeMesh");
    mem.gpa.free(m.v);
    mem.gpa.free(m.n);
    mem.gpa.free(m.t);
    mem.gpa.destroy(m);
    meshes.items[@intCast(args[0].int - 1)] = null;
    return .null_;
}

/// Wavefront OBJ: `v x y z` and `f a b c ...` (`a/b/c` and negative indices
/// work; the rest is ignored). Faces with more than three corners are fanned.
fn parseObj(text: []const u8) ?Mesh {
    var b: Builder = .{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len < 2) continue;
        var words = std.mem.tokenizeAny(u8, line, " \t");
        const head = words.next() orelse continue;
        if (std.mem.eql(u8, head, "v")) {
            var p: Vec = undefined;
            for (&p) |*c| c.* = std.fmt.parseFloat(f32, words.next() orelse return null) catch return null;
            if (!std.math.isFinite(p[0] + p[1] + p[2])) return null;
            _ = b.vert(p);
        } else if (std.mem.eql(u8, head, "f")) {
            var idx: [64]u32 = undefined;
            var n: usize = 0;
            while (words.next()) |w| {
                const slash = std.mem.indexOfScalar(u8, w, '/') orelse w.len;
                const k = std.fmt.parseInt(i64, w[0..slash], 10) catch return null;
                const count: i64 = @intCast(b.v.items.len);
                const at = if (k < 0) count + k else k - 1;
                if (at < 0 or at >= count or n >= idx.len) return null;
                idx[n] = @intCast(at);
                n += 1;
            }
            if (n < 3) return null;
            for (1..n - 1) |k| b.tri(idx[0], idx[k], idx[k + 1], 7);
        }
    }
    if (b.t.items.len == 0) return null;
    return b.finish();
}

fn loadObj(ip: *Interp, args: []const Value, span: Span) Error!Value {
    if (args[0] != .str) return ip.raise(span, "gfx.loadObj: the path must be a string", .{});
    const data = sys.readFile(mem.gpa, args[0].str) catch
        return ip.raiseFile(span, args[0].str, "gfx.loadObj: cannot read {s}: {s}", .{ args[0].str, sys.errnoText() });
    defer mem.gpa.free(data);
    const m = parseObj(data) orelse return ip.raise(span, "gfx.loadObj: {s} is not an OBJ file dksh can read (v and f lines, at least one face)", .{args[0].str});
    return storeMesh(m);
}

// ---------------------------------------------------------------- rendering

const Mode = enum { wire, flat, gouraud };

const Rot = [3]Vec;

fn rotation(r: Vec) Rot {
    const cx = @cos(r[0]);
    const sx = @sin(r[0]);
    const cy = @cos(r[1]);
    const sy = @sin(r[1]);
    const cz = @cos(r[2]);
    const sz = @sin(r[2]);
    // R = Rz * Ry * Rx
    return .{
        .{ cz * cy, cz * sy * sx - sz * cx, cz * sy * cx + sz * sx },
        .{ sz * cy, sz * sy * sx + cz * cx, sz * sy * cx - cz * sx },
        .{ -sy, cy * sx, cy * cx },
    };
}

fn rotate(m: Rot, v: Vec) Vec {
    return .{ dot(m[0], v), dot(m[1], v), dot(m[2], v) };
}

const Camera = struct {
    eye: Vec,
    right: Vec,
    up: Vec,
    forward: Vec,
    focal: f32,
};

const Screen = struct { x: f32, y: f32, iz: f32 };

fn project(cam: Camera, b: *const Buffer, p: Vec) ?Screen {
    const d = sub(p, cam.eye);
    const z = dot(d, cam.forward);
    if (z < 0.05) return null;
    const aspect = @as(f32, @floatFromInt(b.w)) / @as(f32, @floatFromInt(b.h));
    const sx = dot(d, cam.right) * cam.focal / aspect / z;
    const sy = dot(d, cam.up) * cam.focal / z;
    return .{
        .x = (sx * 0.5 + 0.5) * @as(f32, @floatFromInt(b.w)),
        .y = (0.5 - sy * 0.5) * @as(f32, @floatFromInt(b.h)),
        .iz = 1 / z,
    };
}

fn shade(c: [3]u8, k: f32) [3]u8 {
    const f = std.math.clamp(k, 0, 1);
    return .{
        @intFromFloat(@as(f32, @floatFromInt(c[0])) * f),
        @intFromFloat(@as(f32, @floatFromInt(c[1])) * f),
        @intFromFloat(@as(f32, @floatFromInt(c[2])) * f),
    };
}

fn edgeFn(ax: f32, ay: f32, bx: f32, by: f32, px: f32, py: f32) f32 {
    return (bx - ax) * (py - ay) - (by - ay) * (px - ax);
}

/// Fill one triangle with a z-buffer. `k` is the light at each corner (the
/// same three numbers for flat shading).
fn fillTriangle(b: *Buffer, s: [3]Screen, k: [3]f32, c: [3]u8) void {
    const area = edgeFn(s[0].x, s[0].y, s[1].x, s[1].y, s[2].x, s[2].y);
    if (@abs(area) < 1e-6) return;
    const minx = @max(0, @as(i64, @intFromFloat(@floor(@min(s[0].x, @min(s[1].x, s[2].x))))));
    const maxx = @min(@as(i64, b.w) - 1, @as(i64, @intFromFloat(@ceil(@max(s[0].x, @max(s[1].x, s[2].x))))));
    const miny = @max(0, @as(i64, @intFromFloat(@floor(@min(s[0].y, @min(s[1].y, s[2].y))))));
    const maxy = @min(@as(i64, b.h) - 1, @as(i64, @intFromFloat(@ceil(@max(s[0].y, @max(s[1].y, s[2].y))))));
    var y = miny;
    while (y <= maxy) : (y += 1) {
        var x = minx;
        while (x <= maxx) : (x += 1) {
            const px = @as(f32, @floatFromInt(x)) + 0.5;
            const py = @as(f32, @floatFromInt(y)) + 0.5;
            const w0 = edgeFn(s[1].x, s[1].y, s[2].x, s[2].y, px, py) / area;
            const w1 = edgeFn(s[2].x, s[2].y, s[0].x, s[0].y, px, py) / area;
            const w2 = 1 - w0 - w1;
            if (w0 < 0 or w1 < 0 or w2 < 0) continue;
            const iz = w0 * s[0].iz + w1 * s[1].iz + w2 * s[2].iz;
            const at = @as(usize, @intCast(y)) * b.w + @as(usize, @intCast(x));
            if (iz <= b.z[at]) continue;
            b.z[at] = iz;
            put(b, x, y, shade(c, w0 * k[0] + w1 * k[1] + w2 * k[2]));
        }
    }
}

const ambient: f32 = 0.2;

fn lightOf(n: Vec, light: Vec) f32 {
    return ambient + (1 - ambient) * @max(0, dot(n, light));
}

fn drawObject(b: *Buffer, cam: Camera, m: *const Mesh, at: Vec, rot: Rot, sc: Vec, c: [3]u8, mode: Mode, light: Vec, cull: bool) void {
    const world = mem.gpa.alloc(Vec, m.v.len) catch @panic("out of memory");
    defer mem.gpa.free(world);
    const wn = mem.gpa.alloc(Vec, m.v.len) catch @panic("out of memory");
    defer mem.gpa.free(wn);
    const scr = mem.gpa.alloc(?Screen, m.v.len) catch @panic("out of memory");
    defer mem.gpa.free(scr);
    for (m.v, 0..) |p, i| {
        world[i] = add(rotate(rot, .{ p[0] * sc[0], p[1] * sc[1], p[2] * sc[2] }), at);
        wn[i] = unit(rotate(rot, .{ m.n[i][0] / @max(sc[0], 1e-6), m.n[i][1] / @max(sc[1], 1e-6), m.n[i][2] / @max(sc[2], 1e-6) }));
        scr[i] = project(cam, b, world[i]);
    }
    for (m.t) |t| {
        const a = world[t.i[0]];
        const fn_ = unit(cross(sub(world[t.i[1]], a), sub(world[t.i[2]], a)));
        const facing = dot(fn_, sub(a, cam.eye)) < 0;
        if (cull and !facing and mode != .wire) continue;
        const s0 = scr[t.i[0]] orelse continue;
        const s1 = scr[t.i[1]] orelse continue;
        const s2 = scr[t.i[2]] orelse continue;
        switch (mode) {
            .wire => {
                if (cull and !facing) continue;
                const s = [3]Screen{ s0, s1, s2 };
                for (0..3) |e| {
                    if (t.edges & (@as(u8, 1) << @intCast(e)) == 0) continue;
                    const p = s[e];
                    const q = s[(e + 1) % 3];
                    drawLine(b, p.x, p.y, q.x, q.y, c);
                }
            },
            .flat => {
                const l = lightOf(if (facing) fn_ else scale(fn_, -1), light);
                fillTriangle(b, .{ s0, s1, s2 }, .{ l, l, l }, c);
            },
            .gouraud => {
                const flip: f32 = if (facing) 1 else -1;
                fillTriangle(b, .{ s0, s1, s2 }, .{
                    lightOf(scale(wn[t.i[0]], flip), light),
                    lightOf(scale(wn[t.i[1]], flip), light),
                    lightOf(scale(wn[t.i[2]], flip), light),
                }, c);
            },
        }
    }
}

fn checkKeys(ip: *Interp, who: []const u8, m: *value.Map, allowed: []const []const u8, span: Span) Error!void {
    var it = m.m.iterator();
    while (it.next()) |e| {
        var ok = false;
        for (allowed) |a| if (std.mem.eql(u8, a, e.key_ptr.*)) {
            ok = true;
        };
        if (!ok) return ip.raise(span, "{s}: unknown key {s}", .{ who, e.key_ptr.* });
    }
}

/// `gfx.render(buffer, scene, camera, options?)`. The scene is a list of
/// `{mesh, at, rotate, scale, color}`; the camera `{eye, target, fov}`.
fn render(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const who = "gfx.render";
    const b = try bufferOf(ip, args[0], span, who);
    if (args[1] != .array) return ip.raise(span, "{s}: the scene is a list of objects, got {s}", .{ who, args[1].typeName() });
    if (args[2] != .map) return ip.raise(span, "{s}: the camera is {{eye, target, fov}}, got {s}", .{ who, args[2].typeName() });
    const cm = args[2].map;
    try checkKeys(ip, who, cm, &.{ "eye", "target", "fov", "up" }, span);
    const eye = try vecOf(ip, cm.get("eye") orelse return ip.raise(span, "{s}: the camera needs an eye", .{who}), span, who, "the eye");
    const target: Vec = if (cm.get("target")) |t| try vecOf(ip, t, span, who, "the target") else .{ 0, 0, 0 };
    const up: Vec = if (cm.get("up")) |t| try vecOf(ip, t, span, who, "up") else .{ 0, 1, 0 };
    const fov = if (cm.get("fov")) |f| try number(ip, f, span, who, "fov") else 60;
    if (!(fov > 1 and fov < 170)) return ip.raise(span, "{s}: fov is degrees between 1 and 170", .{who});
    const fwd = unit(sub(target, eye));
    if (length(fwd) == 0) return ip.raise(span, "{s}: the eye and the target are the same point", .{who});
    var right = unit(cross(fwd, up));
    if (length(right) == 0) return ip.raise(span, "{s}: up must not point along the view", .{who});
    right = unit(right);
    const cam: Camera = .{
        .eye = eye,
        .right = right,
        .up = cross(right, fwd),
        .forward = fwd,
        .focal = @floatCast(1 / @tan(std.math.degreesToRadians(fov) / 2)),
    };

    var mode: Mode = .gouraud;
    var light: Vec = unit(.{ 0.4, 0.8, 0.6 });
    var cull = true;
    var wipe: ?[3]u8 = null;
    if (args.len > 3) {
        if (args[3] != .map) return ip.raise(span, "{s}: the options are a map", .{who});
        const o = args[3].map;
        try checkKeys(ip, who, o, &.{ "mode", "light", "cull", "clear" }, span);
        if (o.get("mode")) |mv| {
            if (mv != .str) return ip.raise(span, "{s}: mode is \"wire\", \"flat\" or \"gouraud\"", .{who});
            mode = std.meta.stringToEnum(Mode, mv.str) orelse return ip.raise(span, "{s}: mode is \"wire\", \"flat\" or \"gouraud\"", .{who});
        }
        if (o.get("light")) |lv| light = unit(try vecOf(ip, lv, span, who, "light"));
        if (o.get("cull")) |cv| {
            if (cv != .bool_) return ip.raise(span, "{s}: cull is true or false", .{who});
            cull = cv.bool_;
        }
        if (o.get("clear")) |cv| wipe = try colorOf(ip, cv, span, who);
    }
    if (wipe) |c| {
        _ = try clear(ip, &.{ args[0], .{ .int = (@as(i64, c[0]) << 16) | (@as(i64, c[1]) << 8) | c[2] } }, span);
    }

    for (args[1].array.items.items) |obj| {
        if (obj != .map) return ip.raise(span, "{s}: each object is {{mesh, at, rotate, scale, color}}", .{who});
        try checkKeys(ip, who, obj.map, &.{ "mesh", "at", "rotate", "scale", "color" }, span);
        const mesh = try meshOf(ip, obj.map.get("mesh") orelse return ip.raise(span, "{s}: an object needs a mesh", .{who}), span, who);
        const at: Vec = if (obj.map.get("at")) |v| try vecOf(ip, v, span, who, "at") else .{ 0, 0, 0 };
        const rot: Vec = if (obj.map.get("rotate")) |v| try vecOf(ip, v, span, who, "rotate") else .{ 0, 0, 0 };
        var sc: Vec = .{ 1, 1, 1 };
        if (obj.map.get("scale")) |v| {
            if (v == .array) {
                sc = try vecOf(ip, v, span, who, "scale");
            } else {
                const k: f32 = @floatCast(try number(ip, v, span, who, "scale"));
                sc = .{ k, k, k };
            }
        }
        const c: [3]u8 = if (obj.map.get("color")) |v| try colorOf(ip, v, span, who) else .{ 200, 200, 200 };
        drawObject(b, cam, mesh, at, rotation(rot), sc, c, mode, light, cull);
    }
    return .null_;
}

// ------------------------------------------------------------------- output

fn checksum(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const b = try bufferOf(ip, args[0], span, "gfx.checksum");
    // The size is part of the picture: 4 by 1 and 2 by 2 differ.
    var hasher = std.hash.Fnv1a_64.init();
    for ([_]usize{ b.w, b.h }) |side| {
        var le: [8]u8 = undefined;
        std.mem.writeInt(u64, &le, side, .little);
        hasher.update(&le);
    }
    hasher.update(b.px);
    const h = hasher.final();
    // A 62-bit number, so it is the same everywhere a script reads it.
    return .{ .int = @intCast(h & 0x3fffffffffffffff) };
}

fn bytes(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const b = try bufferOf(ip, args[0], span, "gfx.bytes");
    return .{ .str = mem.dupe(b.px) };
}

/// The average color of a box of the buffer.
fn average(b: *const Buffer, x0: usize, y0: usize, x1: usize, y1: usize) [3]u8 {
    var sum = [3]u64{ 0, 0, 0 };
    var n: u64 = 0;
    var y = y0;
    while (y < @min(@max(y1, y0 + 1), b.h)) : (y += 1) {
        var x = x0;
        while (x < @min(@max(x1, x0 + 1), b.w)) : (x += 1) {
            const i = (y * b.w + x) * 4;
            sum[0] += b.px[i];
            sum[1] += b.px[i + 1];
            sum[2] += b.px[i + 2];
            n += 1;
        }
    }
    if (n == 0) return .{ 0, 0, 0 };
    return .{ @intCast(sum[0] / n), @intCast(sum[1] / n), @intCast(sum[2] / n) };
}

fn widthOption(ip: *Interp, who: []const u8, v: ?Value, default: u32, max: u32, span: Span) Error!u32 {
    const o = v orelse return default;
    if (o != .map) return ip.raise(span, "{s}: the options are {{width: n}}", .{who});
    try checkKeys(ip, who, o.map, &.{"width"}, span);
    const w = o.map.get("width") orelse return default;
    const n = try whole(ip, w, span, who, "width");
    if (n < 1 or n > max) return ip.raise(span, "{s}: width is 1 to {d}", .{ who, max });
    return @intCast(n);
}

const ramp = " .:-=+*#%@";

fn textLines(b: *const Buffer, cols: u32) []const u8 {
    // A text cell is about twice as tall as wide.
    const rows = @max(1, (@as(u64, b.h) * cols + b.w) / (2 * @as(u64, b.w)));
    var out: std.ArrayList(u8) = .empty;
    var r: u64 = 0;
    while (r < rows) : (r += 1) {
        var c: u64 = 0;
        while (c < cols) : (c += 1) {
            const x0: usize = @intCast(c * b.w / cols);
            const x1: usize = @intCast((c + 1) * b.w / cols);
            const y0: usize = @intCast(r * b.h / rows);
            const y1: usize = @intCast((r + 1) * b.h / rows);
            const a = average(b, x0, y0, x1, y1);
            const lum = (@as(u32, a[0]) * 299 + @as(u32, a[1]) * 587 + @as(u32, a[2]) * 114) / 1000;
            out.append(mem.gpa, ramp[lum * ramp.len / 256]) catch @panic("out of memory");
        }
        out.append(mem.gpa, '\n') catch @panic("out of memory");
    }
    return out.toOwnedSlice(mem.gpa) catch @panic("out of memory");
}

fn blockLines(b: *const Buffer, cols: u32) []const u8 {
    const prows = @max(2, (@as(u64, b.h) * cols + b.w - 1) / b.w);
    const rows = (prows + 1) / 2;
    var out: std.ArrayList(u8) = .empty;
    var r: u64 = 0;
    while (r < rows) : (r += 1) {
        var c: u64 = 0;
        while (c < cols) : (c += 1) {
            const x0: usize = @intCast(c * b.w / cols);
            const x1: usize = @intCast((c + 1) * b.w / cols);
            const ya: usize = @intCast(2 * r * b.h / (2 * rows));
            const yb: usize = @intCast((2 * r + 1) * b.h / (2 * rows));
            const yc: usize = @intCast((2 * r + 2) * b.h / (2 * rows));
            const top = average(b, x0, ya, x1, yb);
            const low = average(b, x0, yb, x1, yc);
            const s = std.fmt.allocPrint(mem.gpa, "\x1b[38;2;{d};{d};{d};48;2;{d};{d};{d}m\u{2580}", .{ top[0], top[1], top[2], low[0], low[1], low[2] }) catch @panic("out of memory");
            defer mem.gpa.free(s);
            out.appendSlice(mem.gpa, s) catch @panic("out of memory");
        }
        out.appendSlice(mem.gpa, "\x1b[0m\n") catch @panic("out of memory");
    }
    return out.toOwnedSlice(mem.gpa) catch @panic("out of memory");
}

/// `gfx.text(buffer, {width})`: the picture as characters, dark to light.
fn textOf(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const b = try bufferOf(ip, args[0], span, "gfx.text");
    const cols = try widthOption(ip, "gfx.text", if (args.len > 1) args[1] else null, 72, 500, span);
    return .{ .str = textLines(b, cols) };
}

/// `gfx.blocks(buffer, {width})`: half-block cells in true color.
fn blocksOf(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const b = try bufferOf(ip, args[0], span, "gfx.blocks");
    const cols = try widthOption(ip, "gfx.blocks", if (args.len > 1) args[1] else null, @min(b.w, 200), 500, span);
    return .{ .str = blockLines(b, cols) };
}

/// `gfx.show(buffer, {width})`: the picture on the terminal, at the level it
/// has: "graphics" sends the pixels, "screen" draws half blocks, "text" prints
/// characters.
fn show(ip: *Interp, args: []const Value, span: Span) Error!Value {
    const b = try bufferOf(ip, args[0], span, "gfx.show");
    const level = (try graphics.termLevel(ip, &.{}, span)).str;
    const cols_now = term.size().columns;
    if (std.mem.eql(u8, level, "graphics")) {
        _ = try widthOption(ip, "gfx.show", if (args.len > 1) args[1] else null, 1, 500, span);
        const o = Value.newMap();
        o.put("format", .{ .str = "rgba" });
        o.put("width", .{ .int = b.w });
        o.put("height", .{ .int = b.h });
        if (args.len > 1 and args[1] == .map) if (args[1].map.get("width")) |w| o.put("columns", w);
        _ = try graphics.image(ip, &.{ .{ .str = b.px }, .{ .map = o } }, span);
        sys.write(1, "\n");
    } else if (std.mem.eql(u8, level, "screen")) {
        const cols = try widthOption(ip, "gfx.show", if (args.len > 1) args[1] else null, @min(@min(b.w, cols_now), 500), 500, span);
        sys.write(1, blockLines(b, cols));
    } else {
        const cols = try widthOption(ip, "gfx.show", if (args.len > 1) args[1] else null, @min(72, @max(cols_now, 20)), 500, span);
        sys.write(1, textLines(b, cols));
    }
    return .{ .str = level };
}

// --------------------------------------------------------------------- tests

fn faceOut(m: Mesh, comptime inside: fn (Vec) Vec) !void {
    for (m.t) |t| {
        const p = [3]Vec{ m.v[t.i[0]], m.v[t.i[1]], m.v[t.i[2]] };
        const n = cross(sub(p[1], p[0]), sub(p[2], p[0]));
        if (length(n) < 1e-9) continue;
        const c = scale(add(add(p[0], p[1]), p[2]), 1.0 / 3.0);
        try std.testing.expect(dot(n, sub(c, inside(c))) > 0);
    }
}

test "every solid faces outward" {
    try faceOut(cubeMesh(), origin);
    try faceOut(sphereMesh(8), origin);
    try faceOut(cylinderMesh(12), origin);
    try faceOut(coneMesh(12), origin);
    try faceOut(torusMesh(12), onRing);
}

test "a cube has twelve edges in a wire frame" {
    const m = cubeMesh();
    var shown: usize = 0;
    for (m.t) |t| shown += @popCount(t.edges & 7);
    // Each of the 12 edges belongs to two faces, so it counts twice.
    try std.testing.expectEqual(@as(usize, 24), shown);
}

test "obj faces are fanned and negative indices count from the end" {
    const m = parseObj("v 0 0 0\nv 1 0 0\nv 1 1 0\nv 0 1 0\nf 1 2 3 4\nf -4 -3 -2\n").?;
    try std.testing.expectEqual(@as(usize, 3), m.t.len);
    try std.testing.expect(parseObj("f 1 2 3\n") == null);
}
