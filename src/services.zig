// SPDX-License-Identifier: GPL-2.0-or-later
//! `sys.services()`. The work is a dksh script (services.dksh) that asks the system's own service manager;
//! this file runs it and calls its `list`.

const std = @import("std");
const ast = @import("ast.zig");
const value = @import("value.zig");
const parser = @import("parser.zig");
const resolver = @import("resolver.zig");
const Interp = @import("interp.zig").Interp;

const script = @embedFile("services.dksh");

pub fn list(ip: *Interp, args: []const value.Value, span: ast.Span) value.Error!value.Value {
    _ = args;
    // Our own script: not stepped through, traced, or affected by the names a user has defined.
    const debugger = ip.debug;
    const trace = ip.trace;
    ip.debug = null;
    ip.trace = false;
    defer {
        ip.debug = debugger;
        ip.trace = trace;
    }
    const program = parser.parseTransient("services.dksh", script) catch return ip.raise(span, "sys.services: the built-in script does not parse", .{});
    _ = resolver.resolve(program.stmts);
    const env = value.Env.create(ip.base);
    try ip.execStmts(program.stmts, env);
    const entry = env.lookup("serviceList").?.value;
    return ip.callValue(entry, &.{}, span);
}
