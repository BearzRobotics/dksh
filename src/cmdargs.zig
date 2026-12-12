// SPDX-License-Identifier: GPL-2.0-or-later
//! A function called as a command: `deploy web1 --port 22 --dry-run`. The words
//! after the name are sorted into positional values and flags by the function's
//! declaration, and converted to the types it declares. Untyped parameters get
//! strings, as they always did.

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const value = @import("value.zig");
const interp = @import("interp.zig");
const Interp = interp.Interp;
const NamedArg = interp.NamedArg;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;

pub const Bound = struct { args: []const Value, named: []const NamedArg };

fn displayName(f: *value.Func) []const u8 {
    return if (f.decl.name.len > 0) f.decl.name else "function";
}

fn flagNamed(params: []const ast.Param, word: []const u8) ?ast.Param {
    for (params) |p| {
        if (!p.flag or p.name.len == 1) continue;
        if (std.mem.eql(u8, interp.Interp.kebabOf(p.name), word)) return p;
    }
    return null;
}

fn shortFlag(params: []const ast.Param, c: u8) ?ast.Param {
    for (params) |p| {
        if (p.flag and p.name.len == 1 and p.name[0] == c) return p;
    }
    return null;
}

/// The text a word stands for, as the declared type.
fn convert(ip: *Interp, f: *value.Func, p: ast.Param, word: []const u8, span: Span) Error!Value {
    const t = p.ty orelse return .{ .str = word };
    switch (t) {
        .string => return .{ .str = word },
        .int => return .{ .int = std.fmt.parseInt(i64, word, 0) catch return ip.raise(span, "{s}: `{s}` must be a whole number, got '{s}'", .{ displayName(f), p.name, word }) },
        .float => return .{ .float = std.fmt.parseFloat(f64, word) catch return ip.raise(span, "{s}: `{s}` must be a number, got '{s}'", .{ displayName(f), p.name, word }) },
        .bool => {
            if (std.mem.eql(u8, word, "true")) return .{ .bool_ = true };
            if (std.mem.eql(u8, word, "false")) return .{ .bool_ = false };
            return ip.raise(span, "{s}: `{s}` must be true or false, got '{s}'", .{ displayName(f), p.name, word });
        },
    }
}

fn flagList(f: *value.Func) []const u8 {
    var o: std.ArrayList(u8) = .empty;
    for (f.decl.params) |p| {
        if (!p.flag) continue;
        if (o.items.len > 0) o.appendSlice(mem.gpa, ", ") catch @panic("out of memory");
        o.appendSlice(mem.gpa, if (p.name.len == 1) mem.print("-{s}", .{p.name}) else mem.print("--{s}", .{interp.Interp.kebabOf(p.name)})) catch @panic("out of memory");
    }
    return if (o.items.len == 0) "it has no flags" else mem.print("its flags are {s}", .{o.items});
}

pub fn bind(ip: *Interp, f: *value.Func, words: []const []const u8, span: Span) Error!Bound {
    const params = f.decl.params;
    const has_rest = params.len > 0 and params[params.len - 1].rest;
    var positional: std.ArrayList(ast.Param) = .empty;
    for (params) |p| if (!p.flag and !p.rest) positional.append(mem.gpa, p) catch @panic("out of memory");

    var args: std.ArrayList(Value) = .empty;
    var named: std.ArrayList(NamedArg) = .empty;
    var i: usize = 0;
    var only_positional = false;
    while (i < words.len) : (i += 1) {
        const w = words[i];
        var flag: ?ast.Param = null;
        var attached: ?[]const u8 = null;
        if (!only_positional) {
            if (std.mem.eql(u8, w, "--")) {
                only_positional = true;
                continue;
            }
            if (w.len > 2 and std.mem.startsWith(u8, w, "--")) {
                var name = w[2..];
                if (std.mem.indexOfScalar(u8, name, '=')) |eq| {
                    attached = name[eq + 1 ..];
                    name = name[0..eq];
                }
                flag = flagNamed(params, name);
                if (flag == null) {
                    if (has_rest) {
                        args.append(mem.gpa, .{ .str = w }) catch @panic("out of memory");
                        continue;
                    }
                    return ip.raise(span, "{s}: no flag {s}; {s}", .{ displayName(f), w, flagList(f) });
                }
            } else if (w.len == 2 and w[0] == '-' and std.ascii.isAlphabetic(w[1])) {
                flag = shortFlag(params, w[1]);
                if (flag == null) {
                    if (has_rest) {
                        args.append(mem.gpa, .{ .str = w }) catch @panic("out of memory");
                        continue;
                    }
                    return ip.raise(span, "{s}: no flag {s}; {s}", .{ displayName(f), w, flagList(f) });
                }
            }
        }
        if (flag) |p| {
            if (p.default == null and p.ty == .bool) {
                // a switch
                if (attached) |a| {
                    named.append(mem.gpa, .{ .name = p.name, .value = try convert(ip, f, p, a, span) }) catch @panic("out of memory");
                } else named.append(mem.gpa, .{ .name = p.name, .value = .{ .bool_ = true } }) catch @panic("out of memory");
            } else {
                const text = attached orelse blk: {
                    i += 1;
                    if (i >= words.len) return ip.raise(span, "{s}: the flag {s} needs a value", .{ displayName(f), w });
                    break :blk words[i];
                };
                named.append(mem.gpa, .{ .name = p.name, .value = try convert(ip, f, p, text, span) }) catch @panic("out of memory");
            }
            continue;
        }
        // a positional word
        const k = args.items.len;
        if (k < positional.items.len) {
            args.append(mem.gpa, try convert(ip, f, positional.items[k], w, span)) catch @panic("out of memory");
        } else args.append(mem.gpa, .{ .str = w }) catch @panic("out of memory");
    }
    return .{ .args = args.items, .named = named.items };
}

/// `name --help` or `name -h`, when the function declares no flag of that name.
pub fn wantsHelp(f: *value.Func, words: []const []const u8) bool {
    // A function that passes its words on (a rest parameter) leaves --help to the program.
    const ps = f.decl.params;
    if (ps.len > 0 and ps[ps.len - 1].rest) return false;
    for (words) |w| {
        if (std.mem.eql(u8, w, "--")) return false;
        if (std.mem.eql(u8, w, "--help") and flagNamed(f.decl.params, "help") == null) return true;
        if (std.mem.eql(u8, w, "-h") and shortFlag(f.decl.params, 'h') == null) return true;
    }
    return false;
}

/// What `name --help` and `help name` show for a function.
pub fn helpText(f: *value.Func) []const u8 {
    var o: std.ArrayList(u8) = .empty;
    const name = displayName(f);
    if (f.decl.doc.len > 0) o.print(mem.gpa, "{s}\n\n", .{f.decl.doc}) catch {};
    o.print(mem.gpa, "usage: {s}", .{name}) catch {};
    for (f.decl.params) |p| {
        if (p.flag) {
            o.print(mem.gpa, " [{s}]", .{flagUsage(p)}) catch {};
        } else if (p.rest) {
            o.print(mem.gpa, " [{s}...]", .{p.name}) catch {};
        } else if (p.default != null) {
            o.print(mem.gpa, " [{s}]", .{p.name}) catch {};
        } else o.print(mem.gpa, " {s}", .{p.name}) catch {};
    }
    o.append(mem.gpa, '\n') catch {};
    var any = false;
    for (f.decl.params) |p| {
        if (!any) o.appendSlice(mem.gpa, "\n") catch {};
        any = true;
        const label = if (!p.flag) p.name else if (p.name.len == 1) mem.print("-{s}", .{p.name}) else mem.print("--{s}", .{interp.Interp.kebabOf(p.name)});
        const ty: []const u8 = if (p.ty != null and !(p.flag and p.default == null)) mem.print(" ({s})", .{@tagName(p.ty.?)}) else "";
        o.print(mem.gpa, "  {s}{s}", .{ label, ty }) catch {};
        if (p.doc.len > 0) o.print(mem.gpa, "  {s}", .{p.doc}) catch {};
        o.append(mem.gpa, '\n') catch {};
    }
    return o.items;
}

fn flagUsage(p: ast.Param) []const u8 {
    const dash: []const u8 = if (p.name.len == 1) "-" else "--";
    const shown = if (p.name.len == 1) p.name else interp.Interp.kebabOf(p.name);
    if (p.default == null) return mem.print("{s}{s}", .{ dash, shown });
    return mem.print("{s}{s} {s}", .{ dash, shown, if (p.ty) |t| @tagName(t) else "VALUE" });
}
