// SPDX-License-Identifier: GPL-2.0-or-later
//! The `help` builtin, text only (docs/PLAN-terminal.md section 5).

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const value = @import("value.zig");
const builtins = @import("builtins.zig");
const structured = @import("structured.zig");
const parser = @import("parser.zig");
const interp = @import("interp.zig");
const data = @import("helpdata.zig");
const Interp = interp.Interp;

const Entry = data.Entry;
pub const entries = &data.entries;

const Out = std.ArrayList(u8);

fn put(o: *Out, comptime fmt: []const u8, args: anytype) void {
    o.appendSlice(mem.gpa, mem.print(fmt, args)) catch @panic("out of memory");
}

fn indented(o: *Out, text: []const u8) void {
    var it = std.mem.splitScalar(u8, std.mem.trimEnd(u8, text, "\n"), '\n');
    while (it.next()) |line| put(o, "    {s}\n", .{line});
}

fn matches(e: Entry, name: []const u8) bool {
    if (std.mem.eql(u8, e.name, name)) return true;
    for (e.aliases) |a| if (std.mem.eql(u8, a, name)) return true;
    return false;
}

fn kindName(k: data.Kind) []const u8 {
    return switch (k) {
        .command => "command",
        .function => "function",
        .form => "special form",
        .group => "group",
        .method => "method",
        .stage => "stage",
        .field => "field",
        .topic => "topic",
    };
}

fn show(o: *Out, e: Entry) void {
    if (o.items.len > 0) put(o, "\n", .{});
    put(o, "{s} ({s})\n", .{ e.name, kindName(e.kind) });
    if (e.kind == .group) {
        put(o, "\n{s}\n\n", .{e.summary});
        for (entries) |m| {
            if (m.kind == .group or m.name.len <= e.name.len + 1) continue;
            if (!std.mem.startsWith(u8, m.name, e.name) or m.name[e.name.len] != '.') continue;
            put(o, "  {s}\n      {s}\n", .{ m.usage, m.summary });
        }
        return;
    }
    if (e.usage.len > 0) put(o, "\n    {s}\n", .{e.usage});
    put(o, "\n{s}\n", .{e.summary});
    if (e.details.len > 0) put(o, "{s}\n", .{e.details});
    if (e.example.len > 0) {
        put(o, "\nExample:\n", .{});
        indented(o, e.example);
    }
    if (e.output) |out| {
        put(o, "Output:\n", .{});
        indented(o, out);
    }
}

fn section(o: *Out, title: []const u8, kind: data.Kind, grouped: bool) void {
    put(o, "\n{s}\n", .{title});
    for (entries) |e| {
        if (e.kind != kind) continue;
        if (!grouped and std.mem.indexOfScalar(u8, e.name, '.') != null) continue;
        put(o, "  {s: <12} {s}\n", .{ e.name, e.summary });
    }
}

fn overview(o: *Out) void {
    put(o, "help NAME shows one entry. Programs have their own manuals: man NAME.\n", .{});
    section(o, "Commands", .command, false);
    section(o, "Functions", .function, false);
    section(o, "Special forms", .form, false);
    section(o, "Stages, after |>", .stage, false);
    section(o, "Groups (help NAME lists the members)", .group, false);
    section(o, "Language", .topic, false);
}

fn jsonString(o: *Out, s: []const u8) void {
    o.append(mem.gpa, '"') catch return;
    for (s) |c| switch (c) {
        '"' => put(o, "\\\"", .{}),
        '\\' => put(o, "\\\\", .{}),
        '\n' => put(o, "\\n", .{}),
        '\t' => put(o, "\\t", .{}),
        else => if (c < 0x20) put(o, "\\u{x:0>4}", .{c}) else o.append(mem.gpa, c) catch return,
    };
    o.append(mem.gpa, '"') catch return;
}

/// Every entry as one JSON object per line, for tools.
fn asJson(o: *Out) void {
    for (entries) |e| {
        put(o, "{{\"name\":", .{});
        jsonString(o, e.name);
        put(o, ",\"kind\":\"{s}\",\"usage\":", .{@tagName(e.kind)});
        jsonString(o, e.usage);
        put(o, ",\"summary\":", .{});
        jsonString(o, e.summary);
        put(o, ",\"details\":", .{});
        jsonString(o, e.details);
        put(o, ",\"example\":", .{});
        jsonString(o, e.example);
        put(o, ",\"output\":", .{});
        if (e.output) |out| jsonString(o, out) else put(o, "null", .{});
        put(o, "}}\n", .{});
    }
    for (data.codes) |c| {
        put(o, "{{\"name\":\"{s}\",\"kind\":\"code\",\"warning\":{},\"summary\":", .{ c.code, c.warning });
        jsonString(o, c.title);
        put(o, ",\"details\":", .{});
        jsonString(o, c.cause);
        put(o, ",\"example\":", .{});
        jsonString(o, c.bad);
        put(o, ",\"fix\":", .{});
        jsonString(o, c.good);
        put(o, "}}\n", .{});
    }
}

fn codeEntry(name: []const u8) ?data.Explain {
    for (data.codes) |c| if (std.ascii.eqlIgnoreCase(c.code, name)) return c;
    return null;
}

fn showCode(o: *Out, c: data.Explain) void {
    if (o.items.len > 0) put(o, "\n", .{});
    put(o, "{s}: {s}\n\n{s}\n", .{ c.code, c.title, c.cause });
    put(o, "\n{s}:\n", .{if (c.warning) "This warns" else "This fails"});
    indented(o, c.bad);
    put(o, "\nThis works:\n", .{});
    indented(o, c.good);
}

/// `dksh --explain CODE`.
pub fn explain(name: []const u8) u8 {
    const c = codeEntry(name) orelse {
        sys.write(2, if (name.len == 0) "dksh: --explain needs a code, such as E0001\n" else mem.print("dksh: no error code {s}\n", .{name}));
        return 1;
    };
    var o: Out = .empty;
    showCode(&o, c);
    sys.write(1, o.items);
    return 0;
}

pub fn run(ip: *Interp, argv: []const []const u8, span: ast.Span) value.Error!u8 {
    _ = span;
    var o: Out = .empty;
    var status: u8 = 0;
    var asked = false;
    for (argv[1..]) |name| {
        if (std.mem.eql(u8, name, "--text")) continue; // there is only text so far
        asked = true;
        if (std.mem.eql(u8, name, "--json")) {
            asJson(&o);
            continue;
        }
        if (codeEntry(name)) |c| {
            showCode(&o, c);
            continue;
        }
        var found = false;
        for (entries) |e| {
            if (!matches(e, name)) continue;
            found = true;
            show(&o, e);
            if (e.kind == .stage) {
                if (builtins.findExecutable(ip, e.name)) |p| put(&o, "\nThere is also a program of this name, {s}. After |> write `command {s}` to run it.\n", .{ p, e.name });
            }
        }
        if (found) continue;
        const own = if (ip.globals.lookup(name)) |v| v.value == .func else false;
        if (own) {
            put(&o, "{s} is a function defined in this shell; dksh has no help for it.\n", .{name});
        } else if (builtins.renamed(name)) |new| {
            put(&o, "{s} is now {s}; see: help {s}\n", .{ name, new, new });
        } else if (builtins.findExecutable(ip, name)) |p| {
            put(&o, "{s} is not part of dksh; it is the program {s}.\nSee its manual: man {s}\n", .{ name, p, name });
        } else {
            sys.write(2, mem.print("help: nothing about {s}\n", .{name}));
            status = 1;
        }
    }
    if (!asked) overview(&o);
    sys.write(1, o.items);
    return status;
}

// ------------------------------------------------------------------- tests

fn has(name: []const u8, kind: data.Kind) bool {
    for (entries) |e| if (e.kind == kind and std.mem.eql(u8, e.name, name)) return true;
    return false;
}

fn expectEntry(name: []const u8, kind: data.Kind) !void {
    if (has(name, kind)) return;
    std.debug.print("no help entry for {s} {s}\n", .{ @tagName(kind), name });
    return error.MissingHelp;
}

test "everything callable has an entry" {
    for (builtins.commandNames()) |c| try expectEntry(c.name, .command);
    for (builtins.nativeNames()) |n| try expectEntry(n.name, .function);
    for (builtins.groupNames()) |g| {
        try expectEntry(g.name, .group);
        for (g.members) |m| try expectEntry(m.name, .function);
    }
    for (builtins.regexMethodNames()) |m| try expectEntry(mem.print("regex.{s}", .{m.name}), .method);
    inline for (@typeInfo(interp.DateField).@"enum".field_names) |f| try expectEntry("datetime." ++ f, .field);
    for ([_][]const u8{ "Error", "CommandError", "FileError" }) |n| try expectEntry(n, .function);
    for ([_][]const u8{ "status", "capture" }) |n| try expectEntry(n, .form);
    for (structured.stage_names) |n| try expectEntry(n, .stage);
    for (parser.keywords) |k| {
        var found = false;
        for (entries) |e| found = found or matches(e, k);
        if (!found) {
            std.debug.print("no help entry for the keyword {s}\n", .{k});
            return error.MissingHelp;
        }
    }
}

test "every entry names something real and has an example" {
    for (entries, 0..) |e, i| {
        for (entries[0..i]) |other| {
            try std.testing.expect(!(other.kind == e.kind and std.mem.eql(u8, other.name, e.name)));
        }
        if (e.kind != .group and e.example.len == 0) {
            std.debug.print("no example for {s}\n", .{e.name});
            return error.NoExample;
        }
        const real = switch (e.kind) {
            .command => builtins.isCommandName(e.name),
            .function => builtins.find(e.name) != null or std.mem.endsWith(u8, e.name, "Error") or blk: {
                for (builtins.groupNames()) |g| for (g.members) |m| if (std.mem.eql(u8, m.name, e.name)) break :blk true;
                break :blk false;
            },
            .group => builtins.isGroup(e.name),
            .stage => structured.isStage(e.name),
            else => true,
        };
        if (!real) {
            std.debug.print("help entry for {s} {s}, which does not exist\n", .{ @tagName(e.kind), e.name });
            return error.StaleHelp;
        }
    }
}
