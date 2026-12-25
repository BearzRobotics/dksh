// SPDX-License-Identifier: GPL-2.0-or-later
//! Runtime values (SPEC 5.3).

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const regex = @import("regex.zig");
const Interp = @import("interp.zig").Interp;
const Seq = @import("seq.zig").Seq;
const datetime = @import("datetime.zig");

pub const Error = error{
    /// A dksh error is pending in `Interp.err`.
    Raise,
    Break,
    Continue,
    Return,
    /// `exit` was called; the status is in `Interp.exit_code`.
    Exit,
};

pub const Array = struct {
    items: std.ArrayList(Value) = .empty,
    /// Which fields of its records to show, when a command or stage said.
    columns: ?[]const []const u8 = null,
    /// Which field of its records names a file.
    path_key: ?[]const u8 = null,
    /// What some fields hold, so a table can show them.
    units: ?[]const FieldUnit = null,
};

/// From a description file's `types`.
pub const Unit = enum { bytes, epoch_seconds, percent };
pub const FieldUnit = struct { name: []const u8, unit: Unit };

pub const Map = struct {
    m: std.StringArrayHashMapUnmanaged(Value) = .empty,

    pub fn get(self: *const Map, key: []const u8) ?Value {
        return self.m.get(key);
    }
    pub fn put(self: *Map, key: []const u8, v: Value) void {
        self.m.put(mem.gpa, key, v) catch @panic("out of memory");
    }
};

pub const Var = struct { value: Value, is_const: bool };

/// One scope. Most hold a parameter or two, so the names sit in the scope
/// itself and are searched in order; only a large scope builds an index.
/// A `*Var` stays good until the next `declare` in the same scope.
pub const Env = struct {
    parent: ?*Env = null,
    len: u32 = 0,
    /// A bit for each name declared here (see `bitOf`): a clear bit means the name is not in this scope.
    /// The top bit is `captured`.
    mask: u32 = 0,
    /// Used once there are more names than `small` holds.
    more: []Entry = &.{},
    index: ?*std.StringHashMapUnmanaged(u32) = null,
    small: [inline_names]Entry = undefined,

    /// `self`, its class and one argument fit without a second allocation.
    const inline_names = 3;
    /// Beyond this many names, search by hash.
    const index_after = 12;

    pub const Entry = struct { name: []const u8, slot: Var };

    /// Names are short and mostly differ at once, so compare them in place.
    inline fn sameName(a: []const u8, b: []const u8) bool {
        if (a.len != b.len) return false;
        for (a, b) |x, y| {
            if (x != y) return false;
        }
        return true;
    }

    /// Which of the 32 bits of `mask` a name sets. Not a hash, only three cheap reads; two names
    /// may share a bit, which costs a search of the scope and never a wrong answer.
    inline fn bitOf(name: []const u8) u32 {
        if (name.len == 0) return 1;
        const h: u8 = name[0] +% name[name.len - 1] *% 5 +% @as(u8, @truncate(name.len)) *% 3;
        return @as(u32, 1) << @as(u5, @truncate(h % 31));
    }

    const captured_bit: u32 = 1 << 31;

    /// Something that outlives the scope (a function or class made in it) keeps this scope and its
    /// parents: a loop must then give its next pass a new scope instead of reusing this one.
    pub fn capture(self: *Env) void {
        var e: ?*Env = self;
        while (e) |cur| : (e = cur.parent) {
            if (cur.mask & captured_bit != 0) break;
            cur.mask |= captured_bit;
        }
    }

    /// The scope of one pass of a loop, for the next pass: this one, emptied, when nothing holds on to
    /// it, otherwise a new one.
    pub fn nextPass(self: *Env, parent: *Env) *Env {
        if (self.mask & captured_bit != 0) return create(parent);
        for (self.entries()) |*e| e.* = .{ .name = "", .slot = .{ .value = .null_, .is_const = false } };
        self.len = 0;
        self.mask = 0;
        self.index = null;
        self.more = &.{};
        return self;
    }

    pub fn create(parent: ?*Env) *Env {
        const e = mem.gpa.create(Env) catch @panic("out of memory");
        e.* = .{ .parent = parent };
        return e;
    }

    /// The names declared directly here, in the order they were declared.
    pub fn entries(self: *Env) []Entry {
        return if (self.more.len != 0) self.more[0..self.len] else self.small[0..self.len];
    }

    /// The variable called `name` in this scope only.
    pub fn local(self: *Env, name: []const u8) ?*Var {
        if (self.mask & bitOf(name) == 0) return null;
        return self.search(name);
    }

    fn search(self: *Env, name: []const u8) ?*Var {
        if (self.index) |index| {
            const i = index.get(name) orelse return null;
            return &self.more[i].slot;
        }
        for (self.entries()) |*e| {
            if (sameName(e.name, name)) return &e.slot;
        }
        return null;
    }

    pub fn declare(self: *Env, name: []const u8, v: Value, is_const: bool) void {
        if (self.local(name)) |slot| {
            slot.* = .{ .value = v, .is_const = is_const };
            return;
        }
        const room: usize = if (self.more.len != 0) self.more.len else inline_names;
        if (self.len == room) {
            const bigger = mem.gpa.alloc(Entry, room * 2 + 2) catch @panic("out of memory");
            @memcpy(bigger[0..self.len], self.entries());
            // Do not keep old values alive through the slots left behind.
            if (self.more.len == 0) @memset(std.mem.asBytes(&self.small), 0);
            self.more = bigger;
        }
        const i = self.len;
        self.len += 1;
        self.mask |= bitOf(name);
        self.entries()[i] = .{ .name = name, .slot = .{ .value = v, .is_const = is_const } };
        if (self.index) |index| {
            index.put(mem.gpa, name, i) catch @panic("out of memory");
        } else if (self.len > index_after) {
            const index = mem.gpa.create(std.StringHashMapUnmanaged(u32)) catch @panic("out of memory");
            index.* = .empty;
            for (self.entries(), 0..) |e, n| index.put(mem.gpa, e.name, @intCast(n)) catch @panic("out of memory");
            self.index = index;
        }
    }

    pub fn lookup(self: *Env, name: []const u8) ?*Var {
        const bit = bitOf(name);
        var e: ?*Env = self;
        while (e) |cur| : (e = cur.parent) {
            if (cur.mask & bit != 0) {
                if (cur.search(name)) |v| return v;
            }
        }
        return null;
    }
};

pub const Func = struct {
    decl: *ast.FnDecl,
    env: *Env,
    /// Class whose method this is (used to resolve `super`).
    owner: ?*Class = null,
    /// Receiver for bound methods.
    self_obj: ?*Object = null,
};

pub const NativeFn = *const fn (ip: *Interp, args: []const Value, span: ast.Span) Error!Value;

pub const Native = struct {
    name: []const u8,
    call: NativeFn,
    min_args: u8,
    max_args: u8,
};

/// A native method with its receiver already attached (`re.test`).
pub const Bound = struct { recv: Value, native: *const Native };

pub const Class = struct {
    name: []const u8,
    parent: ?*Class,
    fields: []const ast.FieldDecl,
    methods: std.StringHashMapUnmanaged(*Func) = .empty,
    env: *Env,
    /// `Error` and the classes that extend it.
    is_error: bool = false,
    /// A `struct`: copied when stored, compared by its fields.
    is_struct: bool = false,
    /// The names of the fields of an object of this class, the parent's first: made when the class is declared.
    layout: []const []const u8 = &.{},

    pub fn findMethod(self: *Class, name: []const u8) ?*Func {
        var c: ?*Class = self;
        while (c) |cur| : (c = cur.parent) {
            if (cur.methods.get(name)) |m| return m;
        }
        return null;
    }

    pub fn isSubclassOf(self: *Class, other: *Class) bool {
        var c: ?*Class = self;
        while (c) |cur| : (c = cur.parent) {
            if (cur == other) return true;
        }
        return false;
    }
};

pub const Enum = struct {
    name: []const u8,
    /// Order of declaration, so a subshell knows which are its own.
    serial: u64 = 0,
    members: []const EnumValue,

    pub fn find(self: *const Enum, name: []const u8) ?*const EnumValue {
        for (self.members) |*m| {
            if (std.mem.eql(u8, m.name, name)) return m;
        }
        return null;
    }
};

pub const EnumValue = struct { owner: *const Enum, name: []const u8 };

/// A built-in group of functions such as `path`, or an imported module. Its
/// members cannot be changed.
pub const Group = struct {
    name: []const u8,
    module: bool = false,
    members: std.StringArrayHashMapUnmanaged(Value) = .empty,
    /// The names a module declares without `pub`.
    private: std.StringHashMapUnmanaged(void) = .empty,
};

/// A struct whose fields are in C memory (`Rect.at(pointer, layout)`): each field is read or written
/// where it lies, when the script asks. There are no values in `Object.fields`.
pub const View = struct {
    address: u64,
    /// The session of the helper program the address belongs to; a later session refuses it.
    generation: u32,
    /// The layout as given, for comparing and showing, and the bytes it covers.
    layout: []const u8,
    size: usize,
    /// One per field of the struct, in order.
    fields: []const ViewField,
};

/// Where a field lies, and how to read it: `format` is a layout of that one value, as `bytes.unpack` takes.
pub const ViewField = struct { offset: usize, size: usize, format: []const u8 };

/// The fields of an object, in order. The names are a list the class made once and every object of it
/// shares (never changed in place); each object holds only its values. Looking a field up is a scan of a
/// few short names, with no hashing and no allocation of its own. A name the class does not declare (an
/// error object gets `status` and `path`) is added by giving the object a longer list of its own.
pub const Fields = struct {
    names: []const []const u8 = &.{},
    vals: []Value = &.{},

    /// Fields named by `layout`, all null until set.
    pub fn init(layout: []const []const u8) Fields {
        const vals = mem.gpa.alloc(Value, layout.len) catch @panic("out of memory");
        @memset(vals, .null_);
        return .{ .names = layout, .vals = vals };
    }

    fn slot(self: *const Fields, name: []const u8) ?usize {
        for (self.names, 0..) |n, i| {
            if (n.len == name.len and std.mem.eql(u8, n, name)) return i;
        }
        return null;
    }

    pub fn get(self: *const Fields, name: []const u8) ?Value {
        return self.vals[self.slot(name) orelse return null];
    }

    pub fn getPtr(self: *Fields, name: []const u8) ?*Value {
        return &self.vals[self.slot(name) orelse return null];
    }

    pub fn contains(self: *const Fields, name: []const u8) bool {
        return self.slot(name) != null;
    }

    pub fn count(self: *const Fields) usize {
        return self.names.len;
    }

    pub fn keys(self: *const Fields) []const []const u8 {
        return self.names;
    }

    pub fn values(self: *const Fields) []Value {
        return self.vals;
    }

    /// Set a field, adding it at the end when the object has none of that name.
    pub fn put(self: *Fields, _: std.mem.Allocator, name: []const u8, v: Value) error{OutOfMemory}!void {
        if (self.slot(name)) |i| {
            self.vals[i] = v;
            return;
        }
        const names = try mem.gpa.alloc([]const u8, self.names.len + 1);
        const vals = try mem.gpa.alloc(Value, self.names.len + 1);
        @memcpy(names[0..self.names.len], self.names);
        @memcpy(vals[0..self.names.len], self.vals);
        names[self.names.len] = name;
        vals[self.names.len] = v;
        self.names = names;
        self.vals = vals;
    }

    pub const Entry = struct { key_ptr: *const []const u8, value_ptr: *Value };

    pub const Iterator = struct {
        fields: *Fields,
        at: usize = 0,

        pub fn next(it: *Iterator) ?Entry {
            if (it.at >= it.fields.names.len) return null;
            defer it.at += 1;
            return .{ .key_ptr = &it.fields.names[it.at], .value_ptr = &it.fields.vals[it.at] };
        }
    };

    pub fn iterator(self: *Fields) Iterator {
        return .{ .fields = self };
    }
};

pub const Object = struct {
    class: *Class,
    fields: Fields = .{},
    view: ?*const View = null,
    /// While a `catch` handles this error: where it was raised, so raising it
    /// again keeps that place.
    origin: ?*const anyopaque = null,
};

pub const Value = union(enum) {
    null_,
    bool_: bool,
    int: i64,
    float: f64,
    str: []const u8,
    array: *Array,
    map: *Map,
    func: *Func,
    native: *const Native,
    bound: *Bound,
    regex: *regex.Regex,
    object: *Object,
    class: *Class,
    seq: *Seq,
    enum_type: *const Enum,
    enum_value: *const EnumValue,
    datetime: *const datetime.DateTime,
    group: *Group,

    pub fn newStr(s: []const u8) Value {
        return .{ .str = mem.dupe(s) };
    }

    pub fn newArray() *Array {
        const a = mem.gpa.create(Array) catch @panic("out of memory");
        a.* = .{};
        return a;
    }

    pub fn newMap() *Map {
        const m = mem.gpa.create(Map) catch @panic("out of memory");
        m.* = .{};
        return m;
    }

    pub fn typeName(self: Value) []const u8 {
        return switch (self) {
            .null_ => "null",
            .bool_ => "bool",
            .int => "int",
            .float => "float",
            .str => "string",
            .array => "array",
            .map => "map",
            .func, .native, .bound => "fn",
            .regex => "regex",
            .object => |o| o.class.name,
            .class => "class",
            .seq => "sequence",
            .enum_type => "enum",
            .enum_value => |e| e.owner.name,
            .datetime => "datetime",
            .group => |g| if (g.module) "module" else "group",
        };
    }
};

pub fn arrayOf(items: []const Value) Value {
    const a = Value.newArray();
    a.items.appendSlice(mem.gpa, items) catch @panic("out of memory");
    return .{ .array = a };
}

/// Shortest string that reads back as the same float (SPEC 7.3).
pub fn formatFloat(buf: *std.ArrayList(u8), f: f64) void {
    if (std.math.isNan(f)) {
        buf.appendSlice(mem.gpa, "nan") catch {};
        return;
    }
    if (std.math.isInf(f)) {
        buf.appendSlice(mem.gpa, if (f < 0) "-inf" else "inf") catch {};
        return;
    }
    const start = buf.items.len;
    buf.print(mem.gpa, "{d}", .{f}) catch {};
    if (std.mem.indexOfScalar(u8, buf.items[start..], '.') == null) buf.appendSlice(mem.gpa, ".0") catch {};
}

/// The containers being written, to stop at one that holds itself.
const Open = struct {
    /// Deeper than this is shown as `...`.
    const max = 200;
    at: [max]usize = undefined,
    len: usize = 0,

    fn enter(o: *Open, ptr: usize) bool {
        if (o.len == max or std.mem.indexOfScalar(usize, o.at[0..o.len], ptr) != null) return false;
        o.at[o.len] = ptr;
        o.len += 1;
        return true;
    }
};

/// Text form used by interpolation and `str()`.
pub fn display(buf: *std.ArrayList(u8), v: Value, quote_strings: bool) void {
    var open: Open = .{};
    show(buf, v, quote_strings, &open);
}

fn show(buf: *std.ArrayList(u8), v: Value, quote_strings: bool, open: *Open) void {
    switch (v) {
        .null_ => buf.appendSlice(mem.gpa, "null") catch {},
        .bool_ => |b| buf.appendSlice(mem.gpa, if (b) "true" else "false") catch {},
        .int => |i| buf.print(mem.gpa, "{d}", .{i}) catch {},
        .float => |f| formatFloat(buf, f),
        .str => |s| {
            if (quote_strings) {
                buf.append(mem.gpa, '"') catch {};
                buf.appendSlice(mem.gpa, s) catch {};
                buf.append(mem.gpa, '"') catch {};
            } else buf.appendSlice(mem.gpa, s) catch {};
        },
        .array => |a| {
            if (!open.enter(@intFromPtr(a))) return buf.appendSlice(mem.gpa, "[...]") catch {};
            defer open.len -= 1;
            buf.append(mem.gpa, '[') catch {};
            for (a.items.items, 0..) |item, i| {
                if (i > 0) buf.appendSlice(mem.gpa, ", ") catch {};
                show(buf, item, true, open);
            }
            buf.append(mem.gpa, ']') catch {};
        },
        .map => |m| {
            if (!open.enter(@intFromPtr(m))) return buf.appendSlice(mem.gpa, "{...}") catch {};
            defer open.len -= 1;
            buf.append(mem.gpa, '{') catch {};
            var i: usize = 0;
            var it = m.m.iterator();
            while (it.next()) |e| : (i += 1) {
                if (i > 0) buf.appendSlice(mem.gpa, ", ") catch {};
                buf.appendSlice(mem.gpa, e.key_ptr.*) catch {};
                buf.appendSlice(mem.gpa, ": ") catch {};
                show(buf, e.value_ptr.*, true, open);
            }
            buf.append(mem.gpa, '}') catch {};
        },
        .func => |f| buf.print(mem.gpa, "<fn {s}>", .{if (f.decl.name.len > 0) f.decl.name else "anonymous"}) catch {},
        .native => |n| buf.print(mem.gpa, "<builtin {s}>", .{n.name}) catch {},
        .bound => |b| buf.print(mem.gpa, "<method {s}>", .{b.native.name}) catch {},
        .regex => |r| buf.print(mem.gpa, "<regex {s}>", .{r.pattern}) catch {},
        .object => |o| if (o.class.is_error) {
            // An error prints as its message.
            const message = o.fields.get("message") orelse Value.null_;
            if (quote_strings) {
                buf.print(mem.gpa, "<{s}: ", .{o.class.name}) catch {};
                if (!open.enter(@intFromPtr(o))) return buf.appendSlice(mem.gpa, "...>") catch {};
                defer open.len -= 1;
                show(buf, message, false, open);
                buf.append(mem.gpa, '>') catch {};
            } else {
                if (!open.enter(@intFromPtr(o))) return buf.appendSlice(mem.gpa, "...") catch {};
                defer open.len -= 1;
                show(buf, message, false, open);
            }
        } else if (o.view) |vw| {
            buf.print(mem.gpa, "{s} view at 0x{x}", .{ o.class.name, vw.address }) catch {};
        } else if (o.class.is_struct) {
            buf.print(mem.gpa, "{s} {{", .{o.class.name}) catch {};
            if (!open.enter(@intFromPtr(o))) return buf.appendSlice(mem.gpa, "...}") catch {};
            defer open.len -= 1;
            for (o.fields.keys(), o.fields.values(), 0..) |k, fv, i| {
                if (i > 0) buf.appendSlice(mem.gpa, ", ") catch {};
                buf.print(mem.gpa, "{s}: ", .{k}) catch {};
                show(buf, fv, true, open);
            }
            buf.append(mem.gpa, '}') catch {};
        } else buf.print(mem.gpa, "<{s} object>", .{o.class.name}) catch {},
        .class => |c| buf.print(mem.gpa, "<class {s}>", .{c.name}) catch {},
        .seq => |q| buf.print(mem.gpa, "<sequence {s}>", .{q.name()}) catch {},
        .enum_type => |e| buf.print(mem.gpa, "<enum {s}>", .{e.name}) catch {},
        .enum_value => |e| buf.print(mem.gpa, "{s}.{s}", .{ e.owner.name, e.name }) catch {},
        .datetime => |d| d.format(buf),
        .group => |g| buf.print(mem.gpa, "<{s} {s}>", .{ if (g.module) "module" else "group", g.name }) catch {},
    }
}

pub fn toDisplayString(v: Value) []const u8 {
    if (v == .str) return v.str;
    var buf: std.ArrayList(u8) = .empty;
    display(&buf, v, false);
    return buf.items;
}

/// An int and a float are equal when the float is that whole number, exactly: past 2^53 a float cannot tell
/// neighbouring ints apart, and converting the int would call them all equal.
fn intEqualsFloat(i: i64, f: f64) bool {
    if (f != @floor(f) or !(f >= -0x1p63 and f < 0x1p63)) return false; // a fraction, NaN, infinity, or out of int64
    return i == @as(i64, @intFromFloat(f));
}

pub fn equal(a: Value, b: Value) bool {
    switch (a) {
        .null_ => return b == .null_,
        .bool_ => |x| return b == .bool_ and b.bool_ == x,
        .int => |x| return switch (b) {
            .int => |y| x == y,
            .float => |y| intEqualsFloat(x, y),
            else => false,
        },
        .float => |x| return switch (b) {
            .int => |y| intEqualsFloat(y, x),
            .float => |y| x == y,
            else => false,
        },
        .str => |x| return b == .str and std.mem.eql(u8, x, b.str),
        .array, .map => return containersEqual(a, b),
        .func => |x| return b == .func and b.func == x,
        .native => |x| return b == .native and b.native == x,
        .bound => |x| return b == .bound and b.bound == x,
        .regex => |x| return b == .regex and b.regex == x,
        .object => |x| {
            if (b != .object) return false;
            if (b.object == x) return true;
            if (!x.class.is_struct or x.class != b.object.class) return false;
            if (x.view != null or b.object.view != null) {
                const l = x.view orelse return false;
                const r = b.object.view orelse return false;
                return l.address == r.address and l.generation == r.generation and std.mem.eql(u8, l.layout, r.layout);
            }
            for (x.fields.keys(), x.fields.values()) |k, v| {
                const w = b.object.fields.get(k) orelse return false;
                if (!equal(v, w)) return false;
            }
            return true;
        },
        .class => |x| return b == .class and b.class == x,
        .seq => |x| return b == .seq and b.seq == x,
        .enum_type => |x| return b == .enum_type and b.enum_type == x,
        .enum_value => |x| return b == .enum_value and b.enum_value == x,
        .datetime => |x| return b == .datetime and datetime.equal(x.*, b.datetime.*),
        .group => |x| return b == .group and b.group == x,
    }
}

/// Without recursion: lists and maps may be nested very deeply, or hold
/// themselves. A pair already being compared is taken as equal.
fn containersEqual(a: Value, b: Value) bool {
    var todo: std.ArrayList([2]Value) = .empty;
    var seen: std.AutoHashMapUnmanaged([2]usize, void) = .empty;
    var x = a;
    var y = b;
    while (true) {
        switch (x) {
            .array => |p| {
                if (y != .array) return false;
                if (p != y.array) {
                    if (p.items.items.len != y.array.items.items.len) return false;
                    for (p.items.items, y.array.items.items) |m, n| {
                        if (!later(&todo, &seen, m, n)) return false;
                    }
                }
            },
            .map => |p| {
                if (y != .map) return false;
                if (p != y.map) {
                    if (p.m.count() != y.map.m.count()) return false;
                    var it = p.m.iterator();
                    while (it.next()) |e| {
                        const other = y.map.m.get(e.key_ptr.*) orelse return false;
                        if (!later(&todo, &seen, e.value_ptr.*, other)) return false;
                    }
                }
            },
            else => unreachable,
        }
        const next = todo.pop() orelse return true;
        x = next[0];
        y = next[1];
    }
}

/// Compare two items now, or queue them when they are containers.
fn later(todo: *std.ArrayList([2]Value), seen: *std.AutoHashMapUnmanaged([2]usize, void), a: Value, b: Value) bool {
    const pair: [2]usize = switch (a) {
        .array => |p| .{ @intFromPtr(p), if (b == .array) @intFromPtr(b.array) else return false },
        .map => |p| .{ @intFromPtr(p), if (b == .map) @intFromPtr(b.map) else return false },
        else => return equal(a, b),
    };
    const entry = seen.getOrPut(mem.gpa, pair) catch @panic("out of memory");
    if (!entry.found_existing) todo.append(mem.gpa, .{ a, b }) catch @panic("out of memory");
    return true;
}

test "float display is the shortest round-trip text and keeps .0" {
    var buf: std.ArrayList(u8) = .empty;
    inline for (.{ .{ 0.1, "0.1" }, .{ 3.0, "3.0" }, .{ 1.0 / 3.0, "0.3333333333333333" }, .{ -2.5, "-2.5" } }) |c| {
        buf.clearRetainingCapacity();
        formatFloat(&buf, c[0]);
        try std.testing.expectEqualStrings(c[1], buf.items);
    }
}

test "equality: numbers compare across int and float, containers structurally" {
    try std.testing.expect(equal(.{ .int = 1 }, .{ .float = 1.0 }));
    try std.testing.expect(!equal(.{ .int = 1 }, .{ .str = "1" }));
    const a = arrayOf(&.{ .{ .int = 1 }, .{ .str = "x" } });
    const b = arrayOf(&.{ .{ .int = 1 }, .{ .str = "x" } });
    try std.testing.expect(equal(a, b));
}

test "a scope with many names finds each, however they were added" {
    const e = Env.create(null);
    var names: [30][]const u8 = undefined;
    for (&names, 0..) |*n, i| n.* = mem.print("name{d}", .{i});
    // in two runs, as when several files are run in one scope
    for (names[0..19], 0..) |n, i| e.declare(n, .{ .int = @intCast(i) }, true);
    for (names[19..], 19..) |n, i| e.declare(n, .{ .int = @intCast(i) }, true);
    for (names, 0..) |n, i| {
        const slot = e.lookup(mem.print("{s}", .{n})) orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual(@as(i64, @intCast(i)), slot.value.int);
    }
}
