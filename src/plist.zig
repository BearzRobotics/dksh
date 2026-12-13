// SPDX-License-Identifier: GPL-2.0-or-later
//! Property lists, the files of launchd, preferences and `SystemVersion.plist`:
//! the XML form and the binary form (`bplist00`). Read only. A dict is a map,
//! an array an array, `<data>` the bytes as a string, `<date>` a zoned datetime
//! in UTC, `<integer>`, `<real>`, `<true/>` and `<false/>` what they say. A
//! binary UID is a map `{uid: N}`.

const std = @import("std");
const xml = @import("xml_zig");
const mem = @import("mem.zig");
const value = @import("value.zig");
const datetime = @import("datetime.zig");

const Value = value.Value;

pub const max_depth = 64;

/// Why a property list could not be read.
pub const Failure = struct { message: []const u8 = "" };

pub fn isBinary(text: []const u8) bool {
    return std.mem.startsWith(u8, text, "bplist");
}

pub fn parse(text: []const u8, fail: *Failure) ?Value {
    if (isBinary(text)) return parseBinary(text, fail);
    return parseXml(text, fail);
}

fn bad(fail: *Failure, message: []const u8) ?Value {
    fail.message = message;
    return null;
}

// ---------------------------------------------------------------------- XML

const xml_options: xml.dom.Options = .{
    .reader = .{ .namespaces = false, .max_depth = 128, .max_input_bytes = 64 * 1024 * 1024 },
    .keep_comments = false,
    .trim_blank_text = true,
};

fn textOf(el: *const xml.Element) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (el.children) |node| switch (node) {
        .text, .cdata => |t| out.appendSlice(mem.gpa, t) catch @panic("out of memory"),
        else => {},
    };
    return out.items;
}

fn childElements(el: *const xml.Element) []const *const xml.Element {
    var out: std.ArrayList(*const xml.Element) = .empty;
    for (el.children) |node| switch (node) {
        .element => |c| out.append(mem.gpa, c) catch @panic("out of memory"),
        else => {},
    };
    return out.items;
}

fn parseXml(text: []const u8, fail: *Failure) ?Value {
    var diag: xml.Diagnostic = .{};
    var doc = xml.Document.parse(mem.gpa, text, xml_options, &diag) catch {
        fail.message = mem.print("not XML at line {d}, column {d}: {s}", .{ diag.line, diag.column, diag.message });
        return null;
    };
    defer doc.deinit();
    if (!std.mem.eql(u8, doc.root.name.qualified, "plist")) return bad(fail, "the root element is not <plist>");
    const kids = childElements(doc.root);
    if (kids.len != 1) return bad(fail, "<plist> must hold exactly one value");
    return xmlValue(kids[0], 0, fail);
}

fn xmlValue(el: *const xml.Element, depth: u32, fail: *Failure) ?Value {
    if (depth >= max_depth) return bad(fail, "nested too deeply");
    const name = el.name.qualified;
    if (std.mem.eql(u8, name, "dict")) {
        const kids = childElements(el);
        if (kids.len % 2 != 0) return bad(fail, "a <dict> has a <key> without a value");
        const m = Value.newMap();
        var i: usize = 0;
        while (i < kids.len) : (i += 2) {
            if (!std.mem.eql(u8, kids[i].name.qualified, "key")) return bad(fail, "a <dict> holds <key> and a value, in turn");
            const v = xmlValue(kids[i + 1], depth + 1, fail) orelse return null;
            m.put(textOf(kids[i]), v);
        }
        return .{ .map = m };
    }
    if (std.mem.eql(u8, name, "array")) {
        const a = Value.newArray();
        for (childElements(el)) |c| {
            const v = xmlValue(c, depth + 1, fail) orelse return null;
            a.items.append(mem.gpa, v) catch @panic("out of memory");
        }
        return .{ .array = a };
    }
    if (std.mem.eql(u8, name, "string")) return .{ .str = textOf(el) };
    if (std.mem.eql(u8, name, "true")) return .{ .bool_ = true };
    if (std.mem.eql(u8, name, "false")) return .{ .bool_ = false };
    if (std.mem.eql(u8, name, "integer")) {
        const t = std.mem.trim(u8, textOf(el), " \t\r\n");
        const n = std.fmt.parseInt(i64, t, 0) catch return bad(fail, "an <integer> that is not a 64-bit integer");
        return .{ .int = n };
    }
    if (std.mem.eql(u8, name, "real")) {
        const t = std.mem.trim(u8, textOf(el), " \t\r\n");
        const f = std.fmt.parseFloat(f64, t) catch return bad(fail, "a <real> that is not a number");
        return .{ .float = f };
    }
    if (std.mem.eql(u8, name, "date")) {
        const t = std.mem.trim(u8, textOf(el), " \t\r\n");
        const d = datetime.parse(t) orelse return bad(fail, "a <date> that is not an ISO 8601 date and time");
        return .{ .datetime = datetime.create(d) };
    }
    if (std.mem.eql(u8, name, "data")) {
        var clean: std.ArrayList(u8) = .empty;
        for (textOf(el)) |c| switch (c) {
            ' ', '\n', '\r', '\t', '=' => {},
            else => clean.append(mem.gpa, c) catch @panic("out of memory"),
        };
        const codec = std.base64.standard_no_pad;
        const size = codec.Decoder.calcSizeForSlice(clean.items) catch return bad(fail, "<data> that is not base64");
        const out = mem.gpa.alloc(u8, size) catch @panic("out of memory");
        codec.Decoder.decode(out, clean.items) catch return bad(fail, "<data> that is not base64");
        return .{ .str = out };
    }
    return bad(fail, mem.print("<{s}> is not a property-list type", .{name}));
}

// ------------------------------------------------------------------- binary

const Bin = struct {
    data: []const u8,
    offsets: []const u8,
    offset_size: usize,
    ref_size: usize,
    count: usize,
    fail: *Failure,
    /// Objects entered so far: a list that points back at itself must end.
    steps: usize = 0,
};

fn be(bytes: []const u8) u64 {
    var n: u64 = 0;
    for (bytes) |b| n = (n << 8) | b;
    return n;
}

fn parseBinary(text: []const u8, fail: *Failure) ?Value {
    if (text.len < 8 + 32 or !std.mem.startsWith(u8, text, "bplist00")) return bad(fail, "not a binary property list (version other than 00, or too short)");
    const trailer = text[text.len - 32 ..];
    const offset_size: usize = trailer[6];
    const ref_size: usize = trailer[7];
    const count = be(trailer[8..16]);
    const top = be(trailer[16..24]);
    const table = be(trailer[24..32]);
    if (offset_size < 1 or offset_size > 8 or ref_size < 1 or ref_size > 8) return bad(fail, "a bad trailer");
    if (count == 0 or count > text.len) return bad(fail, "a bad object count");
    if (top >= count) return bad(fail, "the top object does not exist");
    if (table < 8 or table > text.len - 32 or count * offset_size > text.len - 32 - table) return bad(fail, "the offset table is outside the file");
    var b: Bin = .{
        .data = text[0 .. text.len - 32],
        .offsets = text[@intCast(table)..][0..@intCast(count * offset_size)],
        .offset_size = offset_size,
        .ref_size = ref_size,
        .count = @intCast(count),
        .fail = fail,
    };
    return object(&b, @intCast(top), 0);
}

/// The size field after a marker: the low nibble, or an integer object when it is 0xF.
fn lengthAt(b: *Bin, pos: *usize, nibble: u8) ?usize {
    if (nibble != 0xF) return nibble;
    if (pos.* >= b.data.len) return null;
    const m = b.data[pos.*];
    if (m >> 4 != 1) return null;
    const n = @as(usize, 1) << @intCast(m & 0xF);
    if (n > 8 or pos.* + 1 + n > b.data.len) return null;
    const v = be(b.data[pos.* + 1 ..][0..n]);
    pos.* += 1 + n;
    if (v > b.data.len) return null;
    return @intCast(v);
}

fn binDate(secs: f64, fail: *Failure) ?Value {
    if (!std.math.isFinite(secs) or secs < -62135596800 - 978307200 or secs > 253402300799 - 978307200) return bad(fail, "a date out of range");
    const whole = @floor(secs);
    const nanos: u32 = @intFromFloat(@min(999_999_999, @floor((secs - whole) * 1e9)));
    const d = datetime.fromUtc(@as(i64, @intFromFloat(whole)) + 978307200, nanos) orelse return bad(fail, "a date out of range");
    return .{ .datetime = datetime.create(d) };
}

fn ref(b: *Bin, at: usize) usize {
    return @intCast(be(b.data[at..][0..b.ref_size]));
}

fn object(b: *Bin, index: usize, depth: u32) ?Value {
    if (depth >= max_depth) return bad(b.fail, "nested too deeply");
    b.steps += 1;
    if (b.steps > 4 * b.data.len + 16) return bad(b.fail, "the objects refer to each other in a loop");
    if (index >= b.count) return bad(b.fail, "a reference to an object that does not exist");
    const off: usize = @intCast(be(b.offsets[index * b.offset_size ..][0..b.offset_size]));
    if (off < 8 or off >= b.data.len) return bad(b.fail, "an object outside the file");
    const marker = b.data[off];
    const kind = marker >> 4;
    const low = marker & 0xF;
    var pos = off + 1;
    switch (kind) {
        0x0 => return switch (low) {
            0x0 => .null_,
            0x8 => .{ .bool_ = false },
            0x9 => .{ .bool_ = true },
            else => bad(b.fail, "an object of an unknown kind"),
        },
        0x1 => {
            const n = @as(usize, 1) << @intCast(low);
            if (n > 16 or pos + n > b.data.len) return bad(b.fail, "an integer outside the file");
            if (n == 16) {
                if (be(b.data[pos..][0..8]) != 0 and be(b.data[pos..][0..8]) != std.math.maxInt(u64)) return bad(b.fail, "an integer wider than 64 bits");
                return .{ .int = @bitCast(be(b.data[pos + 8 ..][0..8])) };
            }
            const v = be(b.data[pos..][0..n]);
            // Eight bytes are signed; shorter ones are not.
            if (n == 8) return .{ .int = @bitCast(v) };
            return .{ .int = @intCast(v) };
        },
        0x2 => {
            if (low == 2 and pos + 4 <= b.data.len) {
                const f: f32 = @bitCast(@as(u32, @intCast(be(b.data[pos..][0..4]))));
                return .{ .float = f };
            }
            if (low == 3 and pos + 8 <= b.data.len) return .{ .float = @bitCast(be(b.data[pos..][0..8])) };
            return bad(b.fail, "a real of an unknown size");
        },
        0x3 => {
            if (low != 3 or pos + 8 > b.data.len) return bad(b.fail, "a date of an unknown size");
            return binDate(@bitCast(be(b.data[pos..][0..8])), b.fail);
        },
        0x4, 0x5, 0x6 => {
            const n = lengthAt(b, &pos, low) orelse return bad(b.fail, "a bad length");
            const width: usize = if (kind == 0x6) 2 else 1;
            if (n > (b.data.len - pos) / width) return bad(b.fail, "a string or data outside the file");
            const raw = b.data[pos..][0 .. n * width];
            if (kind == 0x4 or kind == 0x5) return .{ .str = mem.dupe(raw) };
            var units: std.ArrayList(u16) = .empty;
            var i: usize = 0;
            while (i < n) : (i += 1) units.append(mem.gpa, std.mem.nativeToLittle(u16, @intCast(be(raw[i * 2 ..][0..2])))) catch @panic("out of memory");
            const view = std.unicode.utf16LeToUtf8Alloc(mem.gpa, units.items) catch return bad(b.fail, "a string that is not valid UTF-16");
            return .{ .str = view };
        },
        0x8 => {
            const n = @as(usize, low) + 1;
            if (pos + n > b.data.len) return bad(b.fail, "a UID outside the file");
            const m = Value.newMap();
            m.put("uid", .{ .int = @intCast(be(b.data[pos..][0..n]) & std.math.maxInt(i64)) });
            return .{ .map = m };
        },
        0xA, 0xD => {
            const n = lengthAt(b, &pos, low) orelse return bad(b.fail, "a bad length");
            const per: usize = if (kind == 0xD) 2 else 1;
            if (n > b.data.len / b.ref_size / per) return bad(b.fail, "a list outside the file");
            if (pos + n * per * b.ref_size > b.data.len) return bad(b.fail, "a list outside the file");
            if (kind == 0xA) {
                const a = Value.newArray();
                var i: usize = 0;
                while (i < n) : (i += 1) {
                    const v = object(b, ref(b, pos + i * b.ref_size), depth + 1) orelse return null;
                    a.items.append(mem.gpa, v) catch @panic("out of memory");
                }
                return .{ .array = a };
            }
            const m = Value.newMap();
            var i: usize = 0;
            while (i < n) : (i += 1) {
                const k = object(b, ref(b, pos + i * b.ref_size), depth + 1) orelse return null;
                if (k != .str) return bad(b.fail, "a dict key that is not a string");
                const v = object(b, ref(b, pos + (n + i) * b.ref_size), depth + 1) orelse return null;
                m.put(k.str, v);
            }
            return .{ .map = m };
        },
        else => return bad(b.fail, "an object of an unknown kind"),
    }
}
