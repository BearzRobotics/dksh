// SPDX-License-Identifier: GPL-2.0-or-later
//! `history --pick` and Alt-R: choose an earlier command in a full-screen
//! list (historypick.dksh). What is chosen starts the next prompt; it is not
//! run. A terminal that cannot show a screen gets the plain numbered list.

const std = @import("std");
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const value = @import("value.zig");
const parser = @import("parser.zig");
const interp = @import("interp.zig");
const resolver = @import("resolver.zig");
const editor = @import("editor.zig");
const graphics = @import("graphics.zig");
const datetime = @import("datetime.zig");
const lib = @import("lib.zig");
const Interp = interp.Interp;

const script = @embedFile("historypick.dksh");

/// "5m", "3h", "12d": how long ago, in the one unit that fits. Empty when
/// the time is not known.
fn ago(now: i64, then: ?i64) []const u8 {
    const t = then orelse return "";
    const d = @max(0, now - t);
    if (d < 90) return mem.print("{d}s", .{d});
    if (d < 5400) return mem.print("{d}m", .{@divTrunc(d + 30, 60)});
    if (d < 129600) return mem.print("{d}h", .{@divTrunc(d + 1800, 3600)});
    if (d < 86400 * 400) return mem.print("{d}d", .{@divTrunc(d + 43200, 86400)});
    return mem.print("{d}y", .{@divTrunc(d, 86400 * 365)});
}

fn text(ip: *Interp, then: ?i64) []const u8 {
    const t = then orelse return "unknown time";
    const d = datetime.fromUnix(t, 0, lib.tzOf(ip)) orelse return "unknown time";
    return mem.print("{d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}", .{ d.year, d.month, d.day, d.hour, d.minute });
}

pub fn run(ip: *Interp, req: editor.Request, span: ast.Span) value.Error!u8 {
    const level = (graphics.termLevel(ip, &.{}, span) catch return 1).str;
    if (std.mem.eql(u8, level, "text") or !ip.interactive or !sys.isatty(0) or !sys.isatty(1)) {
        var plain = req;
        plain.pick = false;
        editor.printHistory(plain);
        return 0;
    }
    const all = editor.entries();
    const now = sys.unixTime();
    const list = value.Value.newArray();
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    const numbers = editor.selectedNumbers(req);
    var i = numbers.len;
    while (i > 0) {
        i -= 1;
        const n = numbers[i];
        const e = all[n - 1];
        if ((seen.getOrPut(mem.gpa, e.command) catch break).found_existing) continue;
        const m = value.Value.newMap();
        m.put("n", .{ .int = @intCast(n) });
        m.put("command", .{ .str = e.command });
        m.put("ago", .{ .str = ago(now, e.time) });
        m.put("when", .{ .str = text(ip, e.time) });
        m.put("dir", if (e.dir) |d| .{ .str = d } else .null_);
        m.put("status", if (e.status) |st| .{ .int = st } else .null_);
        list.items.append(mem.gpa, .{ .map = m }) catch @panic("out of memory");
    }
    const here = sys.getcwd(mem.gpa) catch "";

    // Our own script: not stepped through, traced, or affected by the names a
    // user has defined.
    const debugger = ip.debug;
    const trace = ip.trace;
    ip.debug = null;
    ip.trace = false;
    defer {
        ip.debug = debugger;
        ip.trace = trace;
    }
    const program = parser.parseTransient("historypick.dksh", script) catch return ip.raise(span, "history: the built-in picker does not parse", .{});
    _ = resolver.resolve(program.stmts);
    const env = value.Env.create(ip.base);
    try ip.execStmts(program.stmts, env);
    const entry = env.lookup("pick").?.value;
    const typed: []const u8 = req.query;
    const got = ip.callValue(entry, &.{ .{ .array = list }, .{ .str = typed }, .{ .str = here } }, span) catch |e| {
        if (e == error.Raise and std.mem.eql(u8, ip.err.message, "interrupted")) return 130;
        return e;
    };
    if (got == .str) editor.setPending(got.str);
    return 0;
}
