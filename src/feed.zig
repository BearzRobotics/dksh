// SPDX-License-Identifier: GPL-2.0-or-later
//! Records given to a command, as in `find . |> rm`: each record's file is
//! passed with the description's JSON input option, or as arguments after
//! `--`. The command may delete things, so every record is checked before
//! anything runs, and none is ever skipped quietly.

const std = @import("std");
const linux = @import("os.zig").linux;
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const source = @import("source.zig");
const value = @import("value.zig");
const json = @import("json.zig");
const stages = @import("stages.zig");
const structured = @import("structured.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Span = ast.Span;
const Error = value.Error;

/// Bytes of file names given to one run of a command.
const batch_bytes = 64 * 1024;
const replacement = "\u{FFFD}";

fn oom() noreturn {
    @panic("out of memory");
}

/// Commands whose last operand is where things go: given records they need the
/// destination as an option, or the last record would become the target.
const into_directory = [_][]const u8{ "cp", "mv", "ln", "install" };
/// As those, with no such option.
const no_records = [_][]const u8{ "rsync", "scp" };
/// Commands that take file names and never read data from standard input.
const names_only = [_][]const u8{ "rm", "rmdir", "unlink", "shred", "touch", "cp", "mv", "ln", "chmod", "chown", "chgrp" };

fn oneOf(name: []const u8, list: []const []const u8) bool {
    for (list) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

fn shown(s: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    source.printable(&out, s, false);
    return out.items;
}

/// Text instead of records, for a command that would ignore it.
pub fn checkText(ip: *Interp, argv0: []const u8, span: Span) Error!void {
    const name = std.fs.path.basename(argv0);
    if (!oneOf(name, &names_only)) return;
    return ip.raise(span, "{s} takes files, which are records with a `path`; this is plain text (try `map(s => ({{path: s}}))`)", .{shown(name)});
}

/// `s` without the bytes that are not UTF-8, and without U+FFFD.
fn plain(s: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        const n = std.unicode.utf8ByteSequenceLength(s[i]) catch 0;
        if (n > 0 and i + n <= s.len and std.unicode.utf8ValidateSlice(s[i..][0..n])) {
            if (!std.mem.eql(u8, s[i..][0..n], replacement)) out.appendSlice(mem.gpa, s[i..][0..n]) catch oom();
            i += n;
        } else i += 1;
    }
    return out.items;
}

fn get(item: Value, key: []const u8) ?Value {
    return switch (item) {
        .map => |m| m.get(key),
        .object => |o| o.fields.get(key),
        else => null,
    };
}

/// The bytes of the name of the file `item` is about.
fn pathOf(ip: *Interp, item: Value, key: []const u8, span: Span) Error![]const u8 {
    const named = get(item, key);
    var path: []const u8 = undefined;
    const raw = get(item, mem.print("{s}_bytes", .{key}));
    if (raw != null and raw.? != .null_) {
        // The name is not UTF-8: its bytes, in hexadecimal.
        const hex = raw.?;
        if (hex != .str or hex.str.len % 2 != 0) return ip.raise(span, "a record's `{s}_bytes` is not hexadecimal", .{key});
        const out = mem.gpa.alloc(u8, hex.str.len / 2) catch oom();
        _ = std.fmt.hexToBytes(out, hex.str) catch return ip.raise(span, "a record's `{s}_bytes` is not hexadecimal", .{key});
        if (named) |n| {
            if (n != .str or !std.mem.eql(u8, plain(n.str), plain(out))) {
                return ip.raise(span, "a record's `{s}` and `{s}_bytes` name different files", .{ key, key });
            }
        }
        path = out;
    } else {
        const n = named orelse return ip.raise(span, "a record has no `{s}` to say which file it is; nothing was run", .{key});
        if (n != .str) return ip.raise(span, "a record's `{s}` is {s}, not a file name", .{ key, n.typeName() });
        if (std.mem.indexOf(u8, n.str, replacement) != null) {
            return ip.raise(span, "the name {s} has lost bytes (U+FFFD) and the record has no `{s}_bytes`", .{ shown(n.str), key });
        }
        path = n.str;
    }
    if (path.len == 0) return ip.raise(span, "a record has an empty `{s}`; nothing was run", .{key});
    if (std.mem.indexOfScalar(u8, path, 0) != null) return ip.raise(span, "a record's `{s}` contains a zero byte", .{key});
    return path;
}

/// The files of the records, leaving out `"total": true` rows.
pub fn paths(ip: *Interp, items: []const Value, key: []const u8, span: Span) Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (items) |item| {
        if (stages.isTotal(item)) continue;
        out.append(mem.gpa, try pathOf(ip, item, key, span)) catch oom();
    }
    return out.items;
}

fn givesOption(argv: []const []const u8, need: []const u8) bool {
    for (argv[1..]) |a| {
        if (std.mem.eql(u8, a, "--")) break;
        if (std.mem.eql(u8, a, need)) return true;
        if (need.len == 2 and need[0] == '-') {
            // `-rt DIR`, `-tDIR`
            if (a.len > 1 and a[0] == '-' and a[1] != '-') {
                // After an option that takes a value, the rest is its value.
                const valued: []const u8 = if (std.mem.eql(u8, std.fs.path.basename(argv[0]), "install")) "Smog" else "S";
                for (a[1..]) |c| {
                    if (c == need[1]) return true;
                    if (std.mem.indexOfScalar(u8, valued, c) != null) break;
                }
            }
            if (need[1] == 't' and std.mem.startsWith(u8, a, "--target-directory")) return true;
        }
    }
    return false;
}

pub const Plan = struct {
    /// The arguments for each run.
    runs: []const []const []const u8,
    /// Standard input for the (one) run, or -1.
    input: sys.fd_t = -1,
};

/// How to give `files` to the command `argv`, found at `path` (null for a
/// builtin).
pub fn plan(ip: *Interp, argv: []const []const u8, path: ?[]const u8, files: []const []const u8, span: Span) Error!Plan {
    const name = std.fs.path.basename(argv[0]);
    if (oneOf(name, &no_records)) return ip.raise(span, "{s} cannot take records: the last file would be taken as the destination", .{shown(name)});
    if (oneOf(name, &into_directory) and !givesOption(argv, "-t")) {
        return ip.raise(span, "{s} given records needs the destination as `-t DIR`; nothing was run", .{shown(name)});
    }
    const desc: ?structured.Description = if (path) |p| structured.describe(ip, argv, p) else null;
    if (desc) |d| if (d.json_in_args) |extra| {
        for (d.json_in_needs) |need| {
            if (!givesOption(argv, need)) return ip.raise(span, "{s} given records needs {s}; nothing was run", .{ shown(name), shown(need) });
        }
        var text: std.ArrayList(u8) = .empty;
        for (files) |f| {
            const m = Value.newMap();
            if (std.unicode.utf8ValidateSlice(f)) {
                m.put("path", .{ .str = f });
            } else {
                var lossy: std.ArrayList(u8) = .empty;
                var i: usize = 0;
                while (i < f.len) {
                    const n = std.unicode.utf8ByteSequenceLength(f[i]) catch 0;
                    if (n > 0 and i + n <= f.len and std.unicode.utf8ValidateSlice(f[i..][0..n])) {
                        lossy.appendSlice(mem.gpa, f[i..][0..n]) catch oom();
                        i += n;
                    } else {
                        lossy.appendSlice(mem.gpa, replacement) catch oom();
                        i += 1;
                    }
                }
                var hex: std.ArrayList(u8) = .empty;
                for (f) |c| hex.print(mem.gpa, "{x:0>2}", .{c}) catch oom();
                m.put("path", .{ .str = lossy.items });
                m.put("path_bytes", .{ .str = hex.items });
            }
            if (json.stringify(&text, .{ .map = m }, 0, 0)) |_| unreachable;
            text.append(mem.gpa, '\n') catch oom();
        }
        const rc = linux.memfd_create("dksh-records", linux.MFD.CLOEXEC);
        if (linux.errno(rc) != .SUCCESS) return ip.raise(span, "cannot feed the command: {s}", .{@tagName(linux.errno(rc))});
        const fd: sys.fd_t = @intCast(rc);
        sys.write(fd, text.items);
        _ = linux.lseek(fd, 0, linux.SEEK.SET);
        const runs = mem.gpa.alloc([]const []const u8, 1) catch oom();
        runs[0] = std.mem.concat(mem.gpa, []const u8, &.{ argv[0..1], extra, argv[1..] }) catch oom();
        return .{ .runs = runs, .input = fd };
    };
    // As arguments, a bounded number at a time. After `--` a name that starts
    // with `-` cannot be read as an option.
    var ended = false;
    for (argv[1..]) |a| {
        if (std.mem.eql(u8, a, "--")) ended = true;
    }
    var runs: std.ArrayList([]const []const u8) = .empty;
    var at: usize = 0;
    while (at < files.len) {
        var one: std.ArrayList([]const u8) = .empty;
        one.appendSlice(mem.gpa, argv) catch oom();
        if (!ended) one.append(mem.gpa, "--") catch oom();
        var size: usize = 0;
        while (at < files.len and (size == 0 or size + files[at].len + 9 <= batch_bytes)) : (at += 1) {
            one.append(mem.gpa, files[at]) catch oom();
            size += files[at].len + 9;
        }
        runs.append(mem.gpa, one.items) catch oom();
    }
    return .{ .runs = runs.items };
}
