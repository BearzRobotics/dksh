// SPDX-License-Identifier: GPL-2.0-or-later
//! The structured pipeline: a command as the source of `|>`, the description
//! files that say how to ask a program for JSON, the stages, and how records
//! are shown. See docs/decisions/0003-structured-pipeline.md.
//!
//! Everything a program writes is untrusted: records have a size limit, and
//! nothing reaches a terminal with control characters in it.

const std = @import("std");
const linux = @import("os.zig").linux;
const ast = @import("ast.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const hints = @import("hints.zig");
const source = @import("source.zig");
const json = @import("json.zig");
const value = @import("value.zig");
const builtins = @import("builtins.zig");
const exec = @import("exec.zig");
const seq = @import("seq.zig");
const jobs = @import("jobs.zig");
const signals = @import("signals.zig");
const stages = @import("stages.zig");
const feed = @import("feed.zig");
const editor = @import("editor.zig");
const datetime = @import("datetime.zig");
const lib = @import("lib.zig");
const table = @import("table.zig");
const Interp = @import("interp.zig").Interp;

const Value = value.Value;
const Env = value.Env;
const Span = ast.Span;
const Error = value.Error;

pub const stage_names = stages.names;
pub const isStage = stages.isStage;
pub const isItemStage = stages.isItemStage;

/// The hidden parameter of the function that `.field` makes.
pub const item_name = "\x00item";

/// Longest record or line taken from a program.
const record_max = 16 * 1024 * 1024;

// ------------------------------------------------------------- descriptions

pub const Description = struct {
    /// Null when the program has no JSON output.
    json_args: ?[]const []const u8,
    at_end: bool,
    /// `json_args_at: "subcommand"`: right after the subcommand's words (`zfs list -j`).
    after_sub: bool = false,
    /// Null when it takes no records.
    json_in_args: ?[]const []const u8,
    json_in_needs: []const []const u8,
    path_key: ?[]const u8,
    columns: ?[]const []const u8,
    units: ?[]const value.FieldUnit,
    /// Options that still give records (`table_options`), when it says.
    table_options: ?[]const []const u8,
    /// Options to leave out of the command line for a table
    /// (`table_drop_options`).
    table_drop_options: ?[]const []const u8,
    /// The output is one record, not a list.
    one_record: bool,
    /// The output is an object, and the list is under this key.
    records_key: ?[]const u8 = null,
    /// False when a table at the prompt would misrepresent the output.
    prompt: bool = true,
    /// A table is right even when the command names things.
    table_operands: bool = false,
    /// Where in the command line the subcommand's words are.
    words_at: []const usize = &.{},
};

/// The descriptions that come with dksh. Any file on disk comes first.
const shipped = [_][2][]const u8{
    .{ "arp", @embedFile("descriptions/arp.json") },
    .{ "bootctl", @embedFile("descriptions/bootctl.json") },
    .{ "bridge", @embedFile("descriptions/bridge.json") },
    .{ "btrfs", @embedFile("descriptions/btrfs.json") },
    .{ "busctl", @embedFile("descriptions/busctl.json") },
    .{ "cargo", @embedFile("descriptions/cargo.json") },
    .{ "coredumpctl", @embedFile("descriptions/coredumpctl.json") },
    .{ "dcb", @embedFile("descriptions/dcb.json") },
    .{ "devlink", @embedFile("descriptions/devlink.json") },
    .{ "df", @embedFile("descriptions/df.json") },
    .{ "dmesg", @embedFile("descriptions/dmesg.json") },
    .{ "docker", @embedFile("descriptions/docker.json") },
    .{ "ethtool", @embedFile("descriptions/ethtool.json") },
    .{ "ffprobe", @embedFile("descriptions/ffprobe.json") },
    .{ "fincore", @embedFile("descriptions/fincore.json") },
    .{ "findmnt", @embedFile("descriptions/findmnt.json") },
    .{ "gh", @embedFile("descriptions/gh.json") },
    .{ "hostnamectl", @embedFile("descriptions/hostnamectl.json") },
    .{ "iostat", @embedFile("descriptions/iostat.json") },
    .{ "ip", @embedFile("descriptions/ip.json") },
    .{ "jls", @embedFile("descriptions/jls.json") },
    .{ "journalctl", @embedFile("descriptions/journalctl.json") },
    .{ "kubectl", @embedFile("descriptions/kubectl.json") },
    .{ "loginctl", @embedFile("descriptions/loginctl.json") },
    .{ "losetup", @embedFile("descriptions/losetup.json") },
    .{ "lsblk", @embedFile("descriptions/lsblk.json") },
    .{ "lsclocks", @embedFile("descriptions/lsclocks.json") },
    .{ "lscpu", @embedFile("descriptions/lscpu.json") },
    .{ "lsfd", @embedFile("descriptions/lsfd.json") },
    .{ "lshw", @embedFile("descriptions/lshw.json") },
    .{ "lsipc", @embedFile("descriptions/lsipc.json") },
    .{ "lsirq", @embedFile("descriptions/lsirq.json") },
    .{ "lslocks", @embedFile("descriptions/lslocks.json") },
    .{ "lsmem", @embedFile("descriptions/lsmem.json") },
    .{ "lsns", @embedFile("descriptions/lsns.json") },
    .{ "lvs", @embedFile("descriptions/lvs.json") },
    .{ "mount", @embedFile("descriptions/mount.json") },
    .{ "mpstat", @embedFile("descriptions/mpstat.json") },
    .{ "networkctl", @embedFile("descriptions/networkctl.json") },
    .{ "nft", @embedFile("descriptions/nft.json") },
    .{ "npm", @embedFile("descriptions/npm.json") },
    .{ "nstat", @embedFile("descriptions/nstat.json") },
    .{ "nvme", @embedFile("descriptions/nvme.json") },
    .{ "pip", @embedFile("descriptions/pip.json") },
    .{ "pip3", @embedFile("descriptions/pip3.json") },
    .{ "podman", @embedFile("descriptions/podman.json") },
    .{ "ps", @embedFile("descriptions/ps.json") },
    .{ "pvs", @embedFile("descriptions/pvs.json") },
    .{ "rdma", @embedFile("descriptions/rdma.json") },
    .{ "resolvectl", @embedFile("descriptions/resolvectl.json") },
    .{ "rfkill", @embedFile("descriptions/rfkill.json") },
    .{ "sensors", @embedFile("descriptions/sensors.json") },
    .{ "smartctl", @embedFile("descriptions/smartctl.json") },
    .{ "sockstat", @embedFile("descriptions/sockstat.json") },
    .{ "system_profiler", @embedFile("descriptions/system_profiler.json") },
    .{ "systemctl", @embedFile("descriptions/systemctl.json") },
    .{ "systemd-analyze", @embedFile("descriptions/systemd-analyze.json") },
    .{ "tc", @embedFile("descriptions/tc.json") },
    .{ "udevadm", @embedFile("descriptions/udevadm.json") },
    .{ "vgs", @embedFile("descriptions/vgs.json") },
    .{ "wipefs", @embedFile("descriptions/wipefs.json") },
    .{ "zfs", @embedFile("descriptions/zfs.json") },
    .{ "zpool", @embedFile("descriptions/zpool.json") },
};

const Probe = struct { key: []const u8, ok: bool };
var probes: std.ArrayList(Probe) = .empty;
var warned: std.ArrayList([]const u8) = .empty;

fn envText(ip: *Interp, name: []const u8) []const u8 {
    const v = ip.env_map.get(name) orelse return "";
    return if (v == .str) v.str else "";
}

/// The user's data directory, then the system's. Only absolute paths: a
/// description adds arguments, so it must never come from the current directory.
pub fn dataDirs(ip: *Interp) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const home_data = envText(ip, "XDG_DATA_HOME");
    const home = envText(ip, "HOME");
    if (std.fs.path.isAbsolute(home_data)) {
        out.append(mem.gpa, home_data) catch @panic("out of memory");
    } else if (std.fs.path.isAbsolute(home)) {
        out.append(mem.gpa, mem.print("{s}/.local/share", .{home})) catch @panic("out of memory");
    }
    var system = envText(ip, "XDG_DATA_DIRS");
    if (system.len == 0) system = "/usr/local/share:/usr/share";
    var it = std.mem.splitScalar(u8, system, ':');
    while (it.next()) |d| {
        if (std.fs.path.isAbsolute(d)) out.append(mem.gpa, d) catch @panic("out of memory");
    }
    return out.items;
}

fn stringList(v: ?Value) ?[]const []const u8 {
    const a = v orelse return null;
    if (a != .array or a.array.items.items.len == 0) return null;
    const out = mem.gpa.alloc([]const u8, a.array.items.items.len) catch @panic("out of memory");
    for (a.array.items.items, out) |item, *o| {
        if (item != .str or std.mem.indexOfScalar(u8, item.str, 0) != null) return null;
        o.* = item.str;
    }
    return out;
}

/// `types`: field name to unit. Units not known here are left alone.
fn unitList(v: ?Value) ?[]const value.FieldUnit {
    const m = v orelse return null;
    if (m != .map) return null;
    var out: std.ArrayList(value.FieldUnit) = .empty;
    var it = m.map.m.iterator();
    while (it.next()) |e| {
        if (e.value_ptr.* != .str) continue;
        const unit = std.meta.stringToEnum(value.Unit, e.value_ptr.str) orelse continue;
        out.append(mem.gpa, .{ .name = e.key_ptr.*, .unit = unit }) catch @panic("out of memory");
    }
    return out.items;
}

/// Seconds and nanoseconds of the last change, as text for a cache key.
fn stamp(path: []const u8) []const u8 {
    const z = sys.dupeZ(mem.gpa, path) catch return "";
    var sx: linux.Statx = undefined;
    if (linux.errno(linux.statx(linux.AT.FDCWD, z.ptr, 0, .{ .MTIME = true, .SIZE = true }, &sx)) != .SUCCESS) return "";
    return mem.print("{d}.{d}.{d}", .{ sx.mtime.sec, sx.mtime.nsec, sx.size });
}

fn warn(file: []const u8, why: []const u8) void {
    for (warned.items) |w| if (std.mem.eql(u8, w, file)) return;
    warned.append(mem.gpa, file) catch return;
    var line: std.ArrayList(u8) = .empty;
    line.appendSlice(mem.gpa, "dksh: ignoring ") catch return;
    source.printable(&line, file, false);
    line.print(mem.gpa, ": {s}\n", .{why}) catch return;
    sys.write(2, line.items);
}

fn nap(ms: u32) void {
    const t: linux.timespec = .{ .sec = 0, .nsec = @as(isize, ms) * 1_000_000 };
    _ = linux.nanosleep(&t, null);
}

/// Wait up to `ms` for a child; true when it is gone, with its status.
fn reap(pid: sys.pid_t, ms: u32, status: *u8) bool {
    var waited: u32 = 0;
    while (true) {
        const r = sys.waitpid(pid, linux.W.NOHANG) catch return true;
        if (r.pid != 0) {
            status.* = sys.exitStatus(r.status);
            return true;
        }
        if (waited >= ms) return false;
        nap(2);
        waited += 2;
    }
}

/// What `path --help` prints, both streams; null when it could not be run.
fn helpText(ip: *Interp, path: []const u8) ?[]const u8 {
    const rc = linux.memfd_create("dksh-help", linux.MFD.CLOEXEC);
    if (linux.errno(rc) != .SUCCESS) return null;
    const out: sys.fd_t = @intCast(rc);
    defer sys.close(out);
    const z = sys.dupeZ(mem.gpa, path) catch return null;
    const argv = mem.gpa.alloc(?[*:0]const u8, 3) catch return null;
    argv[0] = z.ptr;
    argv[1] = "--help";
    argv[2] = null;
    const envp = exec.buildEnvp(ip);
    const pid = sys.fork() catch return null;
    if (pid == 0) {
        if (ip.interactive) jobs.resetSignals();
        const nul = sys.open(mem.gpa, "/dev/null", .{ .ACCMODE = .RDWR }, 0) catch sys.exit(127);
        sys.dup2(nul, 0) catch sys.exit(127);
        sys.dup2(out, 1) catch sys.exit(127);
        sys.dup2(out, 2) catch sys.exit(127);
        _ = sys.execve(z, @ptrCast(argv.ptr), envp);
        sys.exit(127);
    }
    var status: u8 = 0;
    if (!reap(pid, 3000, &status)) {
        _ = linux.kill(pid, .KILL);
        _ = sys.waitpid(pid, 0) catch {};
        return null;
    }
    _ = linux.lseek(out, 0, linux.SEEK.SET);
    const buf = mem.gpa.alloc(u8, 256 * 1024) catch return null;
    var n: usize = 0;
    while (n < buf.len) {
        const got = sys.read(out, buf[n..]) catch break;
        if (got == 0) break;
        n += got;
    }
    return buf[0..n];
}

/// Whether `list` has the option written as `arg`, alone or as `--name=`.
fn hasOption(list: []const []const u8, arg: []const u8) bool {
    for (list) |o| {
        if (std.mem.eql(u8, arg, o)) return true;
        if (std.mem.startsWith(u8, o, "--") and arg.len > o.len and arg[o.len] == '=' and std.mem.startsWith(u8, arg, o)) return true;
    }
    return false;
}

/// The command line as a description sees it: where the words that are not
/// options or their values are, and whether an option rules JSON out.
const Line = struct { words_at: []const usize, refused: bool };

fn readLine(argv: []const []const u8, value_options: []const []const u8, refuse: []const []const u8) Line {
    var words: std.ArrayList(usize) = .empty;
    var refused = false;
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const a = argv[i];
        if (std.mem.eql(u8, a, "--")) break;
        if (a.len < 2 or a[0] != '-') {
            words.append(mem.gpa, i) catch @panic("out of memory");
            continue;
        }
        if (hasOption(refuse, a)) refused = true;
        if (hasOption(value_options, a)) {
            // `--name=value` holds its own.
            if (std.mem.indexOfScalar(u8, a, '=') == null) i += 1;
            continue;
        }
        if (a[1] == '-') continue;
        for (a[1..], 1..) |letter, at| {
            const one: []const u8 = &.{ '-', letter };
            if (hasOption(refuse, one)) refused = true;
            if (hasOption(value_options, one)) {
                // The rest of the word, or the next, is its value.
                if (at + 1 == a.len) i += 1;
                break;
            }
        }
    }
    return .{ .words_at = words.items, .refused = refused };
}

/// Whether every option on the command line is in `only` (`only_options`).
fn onlyOptions(argv: []const []const u8, value_options: []const []const u8, only: []const Value) bool {
    const listed = struct {
        fn has(list: []const Value, option: []const u8) bool {
            for (list) |o| {
                if (o != .str) continue;
                if (std.mem.eql(u8, o.str, option)) return true;
                if (std.mem.startsWith(u8, o.str, "--") and option.len > o.str.len and option[o.str.len] == '=' and std.mem.startsWith(u8, option, o.str)) return true;
            }
            return false;
        }
    }.has;
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const a = argv[i];
        if (std.mem.eql(u8, a, "--")) break;
        if (a.len < 2 or a[0] != '-') continue;
        if (listed(only, a)) {
            if (hasOption(value_options, a) and std.mem.indexOfScalar(u8, a, '=') == null) i += 1;
            continue;
        }
        if (a[1] == '-') return false;
        for (a[1..], 1..) |letter, at| {
            const one: []const u8 = &.{ '-', letter };
            if (!listed(only, one)) return false;
            if (hasOption(value_options, one)) {
                if (at + 1 == a.len) i += 1;
                break;
            }
        }
    }
    return true;
}

/// The entry of `subcommands` that the command line names: the longest whose
/// words come first. "" is for a command line with no words.
fn subcommand(subs: Value, argv: []const []const u8, words_at: []const usize, length: *usize) ?Value {
    var found: ?Value = null;
    var it = subs.map.m.iterator();
    while (it.next()) |e| {
        if (e.value_ptr.* != .map) continue;
        var parts = std.mem.tokenizeScalar(u8, e.key_ptr.*, ' ');
        var n: usize = 0;
        const matches = while (parts.next()) |part| : (n += 1) {
            if (n >= words_at.len or !std.mem.eql(u8, argv[words_at[n]], part)) break false;
        } else n > 0 or words_at.len == 0;
        if (matches and (found == null or n > length.*)) {
            found = e.value_ptr.*;
            length.* = n;
        }
    }
    return found;
}

/// A key of the subcommand's entry, else of the whole file.
fn key(m: *value.Map, sub: ?Value, name: []const u8) ?Value {
    if (sub) |s| if (s.map.get(name)) |v| return v;
    return m.get(name);
}

fn readFile(file: []const u8) ?[]const u8 {
    if (sys.kindOf(mem.gpa, file) != .file) return null;
    const fd = sys.open(mem.gpa, file, .{ .CLOEXEC = true }, 0) catch {
        warn(file, mem.print("cannot be read: {s}", .{sys.errnoText()}));
        return null;
    };
    defer sys.close(fd);
    const buf = mem.gpa.alloc(u8, 64 * 1024) catch @panic("out of memory");
    var n: usize = 0;
    while (n < buf.len) {
        const got = sys.read(fd, buf[n..]) catch break;
        if (got == 0) break;
        n += got;
    }
    return buf[0..n];
}

/// Whether a setting such as `DKSH_TABLES` or `DKSH_DESCRIPTIONS` says no.
fn saysOff(setting: []const u8) bool {
    for ([_][]const u8{ "off", "0", "no", "false" }) |no| if (std.mem.eql(u8, setting, no)) return true;
    return false;
}

/// The description for the program `path`, run as `argv`, if one applies. `DKSH_DESCRIPTIONS=off` turns every
/// description off: `|>` then gets the program's own text, and nothing is shown as a table. (`DKSH_TABLES=off` is
/// narrower: it only stops the tables at the prompt, and records for `|>` stay.)
pub fn describe(ip: *Interp, argv: []const []const u8, path: []const u8) ?Description {
    if (saysOff(envText(ip, "DKSH_DESCRIPTIONS"))) return null;
    const word = argv[0];
    // A program named relative to the current directory gets no description.
    if (!std.fs.path.isAbsolute(path)) return null;
    if (std.mem.indexOfScalar(u8, word, '/') != null and !std.fs.path.isAbsolute(word)) return null;
    const name = std.fs.path.basename(word);
    const dirs = dataDirs(ip);
    // The files on disk in order, then dksh's own.
    var at: usize = 0;
    while (at <= dirs.len) : (at += 1) {
        var file: []const u8 = "";
        const text = if (at < dirs.len) blk: {
            file = mem.print("{s}/structured/{s}.json", .{ dirs[at], name });
            break :blk readFile(file) orelse continue;
        } else for (shipped) |s| {
            if (std.mem.eql(u8, s[0], name)) break s[1];
        } else return null;

        var failure: json.Failure = undefined;
        const doc = json.parse(text, &failure) orelse {
            const where = hints.lineColumn(text, failure.offset);
            warn(file, mem.print("not valid JSON, at line {d}, column {d}: {s}", .{ where.line, where.col, failure.message }));
            continue;
        };
        if (doc != .map) {
            warn(file, mem.print("the top level is {s}, but a description is a JSON object: {{\"version\": 1, \"command\": \"name\", ...}}", .{doc.typeName()}));
            continue;
        }
        const m = doc.map;
        const version = m.get("version") orelse Value.null_;
        if (version != .int or version.int != 1) {
            warn(file, "\"version\" must be the number 1 (the only format this dksh reads)");
            continue;
        }
        const command = m.get("command") orelse Value.null_;
        if (command != .str or !std.mem.eql(u8, command.str, name)) {
            warn(file, mem.print("\"command\" must be \"{s}\", the name the file is called after", .{name}));
            continue;
        }
        // Without `identify` nothing is checked: the file says it fits.
        const identify: []const []const u8 = blk: {
            const v = m.get("identify") orelse break :blk &.{};
            if (v == .array and v.array.items.items.len == 0) break :blk &.{};
            break :blk stringList(v) orelse {
                warn(file, "\"identify\" must be a list of strings");
                continue;
            };
        };
        var subs = m.get("subcommands");
        if (subs != null and subs.? != .map) {
            warn(file, "\"subcommands\" must be an object");
            subs = null;
        }

        const probe = mem.print("{s}\x00{s}\x00{s}\x00{s}", .{ path, stamp(path), file, if (at < dirs.len) stamp(file) else name });
        var ok: ?bool = null;
        for (probes.items) |p| {
            if (std.mem.eql(u8, p.key, probe)) ok = p.ok;
        }
        if (ok == null and identify.len == 0) ok = true;
        if (ok == null) {
            const help = helpText(ip, path);
            var all = help != null;
            if (help) |shown| for (identify) |want| {
                if (std.mem.indexOf(u8, shown, want) == null) all = false;
            };
            probes.append(mem.gpa, .{ .key = probe, .ok = all }) catch @panic("out of memory");
            ok = all;
        }
        if (!ok.?) continue; // describes another program of this name

        // From here this file is the answer, even when the answer is nothing.
        const line = readLine(argv, stringList(m.get("value_options")) orelse &.{}, stringList(m.get("no_json_options")) orelse &.{});
        var words: usize = 0;
        const sub = if (subs) |s| subcommand(s, argv, line.words_at, &words) else null;

        var args = stringList(key(m, sub, "json_args"));
        if (args == null and key(m, sub, "json_args") != null) warn(file, "\"json_args\" must be a list of strings");
        if (line.refused) args = null;
        if (key(m, sub, "only_options")) |only| {
            if (only != .array or !onlyOptions(argv, stringList(m.get("value_options")) orelse &.{}, only.array.items.items)) args = null;
        }
        const in_args = stringList(m.get("json_in_args"));
        if (in_args == null and m.get("json_in_args") != null) warn(file, "\"json_in_args\" must be a list of strings");
        if (args == null and in_args == null) return null;

        const place = key(m, sub, "json_args_at") orelse Value.null_;
        const path_key = key(m, sub, "path_key") orelse Value.null_;
        const shape = key(m, sub, "shape") orelse Value.null_;
        const records = key(m, sub, "records_key") orelse Value.null_;
        const prompt = key(m, sub, "prompt") orelse Value.null_;
        const operands = key(m, sub, "table_operands") orelse Value.null_;
        return .{
            .json_args = args,
            .at_end = place == .str and std.mem.eql(u8, place.str, "end"),
            .after_sub = place == .str and std.mem.eql(u8, place.str, "subcommand"),
            .json_in_args = in_args,
            .json_in_needs = stringList(m.get("json_in_needs")) orelse &.{},
            .path_key = if (path_key == .str) path_key.str else null,
            .columns = stringList(key(m, sub, "columns")),
            .units = unitList(key(m, sub, "types")),
            .table_options = stringList(key(m, sub, "table_options")),
            .table_drop_options = stringList(key(m, sub, "table_drop_options")),
            .one_record = shape == .str and std.mem.eql(u8, shape.str, "map"),
            .records_key = if (records == .str) records.str else null,
            .prompt = !(prompt == .bool_ and !prompt.bool_),
            .table_operands = operands == .bool_ and operands.bool_,
            .words_at = line.words_at[0..words],
        };
    }
    return null;
}

/// `argv` with the description's JSON arguments, first or last (but never
/// after `--`).
pub fn withJson(d: Description, argv: []const []const u8) []const []const u8 {
    var at: usize = 1;
    if (d.after_sub and d.words_at.len > 0) at = d.words_at[d.words_at.len - 1] + 1;
    if (d.at_end) {
        at = argv.len;
        for (argv[1..], 1..) |a, i| if (std.mem.eql(u8, a, "--")) {
            at = i;
            break;
        };
    }
    return std.mem.concat(mem.gpa, []const u8, &.{ argv[0..at], d.json_args.?, argv[at..] }) catch @panic("out of memory");
}

// ------------------------------------------------------- a command's output

/// A command as the source of a chain. Nothing runs until the first item is
/// asked for.
pub const Proc = struct {
    list: *ast.CommandList,
    env: *Env,
    /// Items for the command's standard input (`x |> command prog`).
    input: ?Value,
    span: Span,

    running: ?exec.Spawned = null,
    buf: std.ArrayList(u8) = .empty,
    /// Start of the next item in `buf`.
    pos: usize = 0,
    eof: bool = false,
    /// Whether the JSON is one array, or values one after another.
    wrapper: enum { unknown, array, closed, stream } = .unknown,
    /// What is left of a list taken out of an object (`records_key`).
    unwrapped: []const Value = &.{},
    // Where the scan of an unfinished value has got to.
    scan: usize = 0,
    depth: usize = 0,
    in_string: bool = false,
    escaped: bool = false,
    /// `jobs`, `history` or `type`: records made by the shell itself.
    ready: ?*value.Array = null,
    ready_at: usize = 0,
    /// Nothing was given to the command, so it does not run.
    nothing: bool = false,
    /// The output is one record.
    one_record: bool = false,
    /// The command writes where the shell does; there are no items.
    direct: bool = false,
    /// What the source of the fed records called its files.
    fed_key: ?[]const u8 = null,
    /// Text still to be given to the command, as it arrives from this source
    /// (`yes |> command cat`): the command is started first and fed as it reads.
    feed_src: ?*seq.Seq = null,
    /// The command that was being fed before this one, while this one waits for its source (see `feeding`).
    feed_outer: ?*Proc = null,
    /// The command's standard input, while it is open.
    feed_fd: sys.fd_t = -1,
    /// Lines pulled from `feed_src` and not yet written.
    feed_out: std.ArrayList(u8) = .empty,
    feed_at: usize = 0,
    /// The last item took long to arrive, so the command's answer to the one before is waited for a moment.
    feed_slow: bool = false,
    /// How many items the next piece may hold: 1, then twice as many each time, up to 4096.
    feed_batch: u32 = 1,
    /// Whether the command has answered such a wait; once it has not, it is not waited for again.
    feed_lag: bool = true,

    pub fn columns(p: *const Proc) ?[]const []const u8 {
        if (p.ready) |a| return a.columns;
        const r = p.running orelse return null;
        const d = r.desc orelse return null;
        return d.columns;
    }

    pub fn units(p: *const Proc) ?[]const value.FieldUnit {
        if (p.ready) |a| return a.units;
        const r = p.running orelse return null;
        const d = r.desc orelse return null;
        return d.units;
    }

    pub fn pathKey(p: *const Proc) ?[]const u8 {
        const r = p.running orelse return null;
        const d = r.desc orelse return null;
        return d.path_key;
    }
};

pub fn source_(list: *ast.CommandList, env: *Env, input: ?Value, span: Span) Value {
    const p = mem.gpa.create(Proc) catch @panic("out of memory");
    p.* = .{ .list = list, .env = env, .input = input, .span = span };
    return seq.fromProc(p);
}

/// The command that ends a statement, `... |> less`: given the items, with
/// its output left alone.
pub fn runDirect(ip: *Interp, list: *ast.CommandList, env: *Env, input: Value, span: Span) Error!void {
    const p = mem.gpa.create(Proc) catch @panic("out of memory");
    p.* = .{ .list = list, .env = env, .input = input, .span = span, .direct = true };
    try start(ip, p);
    if (p.nothing) return;
    pump(ip, p) catch |e| {
        stop(ip, p) catch {};
        return e;
    };
    while (true) {
        finish(ip, p) catch |e| {
            exec.dropRuns(&p.running.?);
            return e;
        };
        if (!try exec.nextRun(ip, &p.running.?)) return;
    }
}

/// Put lines of text into a file in memory a program can read from.
fn textFile(ip: *Interp, text: []const u8, span: Span) Error!sys.fd_t {
    const rc = linux.memfd_create("dksh-input", linux.MFD.CLOEXEC);
    if (linux.errno(rc) != .SUCCESS) return ip.raise(span, "cannot feed the command: {s}", .{@tagName(linux.errno(rc))});
    const fd: sys.fd_t = @intCast(rc);
    sys.write(fd, text);
    _ = linux.lseek(fd, 0, linux.SEEK.SET);
    return fd;
}

/// Start the command, feeding it what came before `|>`: records as the files
/// they name, text as lines of input. With nothing to give, it does not run.
fn start(ip: *Interp, p: *Proc) Error!void {
    var input = p.input orelse {
        if (try shellRecords(ip, p)) return;
        p.running = try exec.spawnSource(ip, p.list, p.env, -1, null, p.span, !p.direct);
        return;
    };
    if (input == .str) {
        const fd = try textFile(ip, input.str, p.span);
        defer sys.close(fd);
        p.running = try exec.spawnSource(ip, p.list, p.env, fd, null, p.span, !p.direct);
        return;
    }
    if (input == .seq) {
        const q = input.seq;
        try seq.begin(ip, q, p.span);
        const first = seq.next(ip, q, p.span) catch |e| {
            seq.close(ip, q, p.span) catch {};
            return e;
        };
        if (first == null) {
            try seq.close(ip, q, p.span);
            p.nothing = true;
            return;
        }
        if (!stages.isRecord(first.?)) return startStream(ip, p, q, first.?);
        // Records are given as the files they name: all of them must be known first.
        const all = Value.newArray();
        all.items.append(mem.gpa, first.?) catch @panic("out of memory");
        while (true) {
            const item = seq.next(ip, q, p.span) catch |e| {
                seq.close(ip, q, p.span) catch {};
                return e;
            } orelse break;
            all.items.append(mem.gpa, item) catch @panic("out of memory");
        }
        all.columns = seq.columnsOf(q);
        all.path_key = seq.pathKeyOf(q);
        all.units = seq.unitsOf(q);
        try seq.close(ip, q, p.span);
        input = .{ .array = all };
    }
    if (stages.isRecord(input)) {
        const one = Value.newArray();
        one.items.append(mem.gpa, input) catch @panic("out of memory");
        input = .{ .array = one };
    }
    if (input != .array) return ip.raise(p.span, "a program is fed text or records, not {s}", .{input.typeName()});
    const items = input.array.items.items;
    var records: usize = 0;
    for (items) |item| {
        if (stages.isRecord(item)) records += 1;
    }
    if (records > 0) {
        if (records != items.len) return ip.raise(p.span, "a program is fed records or text, not both", .{});
        const files = try feed.paths(ip, items, input.array.path_key orelse "path", p.span);
        if (files.len == 0) {
            p.nothing = true;
            return;
        }
        p.running = try exec.spawnSource(ip, p.list, p.env, -1, files, p.span, !p.direct);
        return;
    }
    if (items.len == 0) {
        p.nothing = true;
        return;
    }
    var text: std.ArrayList(u8) = .empty;
    for (items) |item| {
        switch (item) {
            .str, .int, .float, .bool_, .datetime, .enum_value => {},
            else => return ip.raise(p.span, "a program is fed text or records, not {s}", .{item.typeName()}),
        }
        text.appendSlice(mem.gpa, value.toDisplayString(item)) catch @panic("out of memory");
        text.append(mem.gpa, '\n') catch @panic("out of memory");
    }
    if (p.list.first.cmds[0].words.len > 0) {
        const w = p.list.first.cmds[0].words[0];
        if (w.parts.len == 1 and w.parts[0] == .text) try feed.checkText(ip, w.parts[0].text.s, p.span);
    }
    const fd = try textFile(ip, text.items, p.span);
    defer sys.close(fd);
    p.running = try exec.spawnSource(ip, p.list, p.env, fd, null, p.span, !p.direct);
}

/// The line a program is given for an item.
fn feedLine(ip: *Interp, p: *Proc, item: Value) Error!void {
    switch (item) {
        .str, .int, .float, .bool_, .datetime, .enum_value => {},
        .map, .object => return ip.raise(p.span, "a program is fed records or text, not both", .{}),
        else => return ip.raise(p.span, "a program is fed text or records, not {s}", .{item.typeName()}),
    }
    p.feed_out.appendSlice(mem.gpa, value.toDisplayString(item)) catch @panic("out of memory");
    p.feed_out.append(mem.gpa, '\n') catch @panic("out of memory");
}

/// Start the command now and give it the items as they arrive.
fn startStream(ip: *Interp, p: *Proc, q: *seq.Seq, first: Value) Error!void {
    errdefer seq.close(ip, q, p.span) catch {};
    if (p.list.first.cmds[0].words.len > 0) {
        const w = p.list.first.cmds[0].words[0];
        if (w.parts.len == 1 and w.parts[0] == .text) try feed.checkText(ip, w.parts[0].text.s, p.span);
    }
    try feedLine(ip, p, first);
    const fds = sys.pipe() catch return ip.raise(p.span, "cannot create pipe: {s}", .{sys.errnoText()});
    exec.feed_close = fds[1];
    defer exec.feed_close = -1;
    p.running = exec.spawnSource(ip, p.list, p.env, fds[0], null, p.span, !p.direct) catch |e| {
        sys.close(fds[0]);
        sys.close(fds[1]);
        return e;
    };
    sys.close(fds[0]);
    // Never waits for room: it is the shell that reads the output meanwhile.
    _ = linux.fcntl(fds[1], linux.F.SETFL, @as(u32, @bitCast(linux.O{ .NONBLOCK = true })));
    p.feed_fd = fds[1];
    p.feed_src = q;
}

/// No more is given to the command: it sees the end of its input, and what
/// feeds it is stopped if it has not ended.
fn endFeed(ip: *Interp, p: *Proc) Error!void {
    if (p.feed_fd >= 0) sys.close(p.feed_fd);
    p.feed_fd = -1;
    p.feed_out.clearRetainingCapacity();
    p.feed_at = 0;
    const q = p.feed_src orelse return;
    p.feed_src = null;
    try seq.close(ip, q, p.span);
}

fn now() f64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(f64, @floatFromInt(ts.sec)) + @as(f64, @floatFromInt(ts.nsec)) / 1e9;
}

/// Read more of the output of a command that is being fed: give it input as
/// it takes it, and return when it has written something or ended. With no
/// output to read (`... |> less` at the end of a statement), feed it until its
/// input has ended.
fn pump(ip: *Interp, p: *Proc) Error!void {
    const out = p.running.?.fd;
    var chunk: [16 * 1024]u8 = undefined;
    while (true) {
        if (ip.promptInterrupt()) return ip.interrupted();
        const open = p.feed_fd >= 0;
        if (out < 0 and !open) return;
        if (open and p.feed_out.items.len > p.feed_at) {
            // A program that has gone must not kill the shell: the write says so (EPIPE).
            var old: linux.Sigaction = undefined;
            _ = linux.sigaction(.PIPE, &.{ .handler = .{ .handler = linux.SIG.IGN }, .mask = linux.sigemptyset(), .flags = 0 }, &old);
            const w = linux.write(p.feed_fd, p.feed_out.items[p.feed_at..].ptr, p.feed_out.items.len - p.feed_at);
            _ = linux.sigaction(.PIPE, &old, null);
            switch (linux.errno(w)) {
                .SUCCESS => {
                    p.feed_at += w;
                    if (p.feed_at == p.feed_out.items.len) {
                        p.feed_out.clearRetainingCapacity();
                        p.feed_at = 0;
                        // The source ended while this was waiting to be written: now the command's input ends.
                        if (p.feed_src == null) {
                            try endFeed(ip, p);
                            continue;
                        }
                    }
                },
                .INTR, .AGAIN => {},
                // The command no longer reads: nothing more is made for it.
                else => {
                    try endFeed(ip, p);
                    continue;
                },
            }
        }
        const pending = p.feed_out.items.len - p.feed_at;
        const pulling = p.feed_fd >= 0 and pending == 0 and p.feed_src != null;
        const waits = p.feed_slow and p.feed_lag;
        // Every pass looks at the command's output: a pass is a whole piece of items now, not one.
        {
            var fds = [2]linux.pollfd{
                .{ .fd = out, .events = linux.POLL.IN, .revents = 0 },
                .{ .fd = p.feed_fd, .events = linux.POLL.OUT, .revents = 0 },
            };
            const watching: usize = if (p.feed_fd >= 0 and pending > 0) 2 else 1;
            const grouped = p.running.?.pgid != 0;
            // With no output to watch, only the write to the command says that it has gone, and OpenBSD's poll does
            // not wake for a pipe nobody reads any more: look at the command now and then (see pollChildren).
            const timeout: i32 = if (pulling) (if (waits and out >= 0) 30 else 0) else if (grouped or out < 0) 100 else if (waiting_table != null) 200 else -1;
            const rc = linux.poll(&fds, watching, timeout);
            if (linux.errno(rc) == .INTR) continue;
            if (out >= 0 and fds[0].revents & (linux.POLL.IN | linux.POLL.HUP | linux.POLL.ERR) != 0) {
                const n = sys.read(out, &chunk) catch return ip.raise(p.span, "cannot read from {s}: {s}", .{ programName(p), sys.errnoText() });
                if (n == 0) {
                    p.eof = true;
                    try endFeed(ip, p);
                } else {
                    p.buf.appendSlice(mem.gpa, chunk[0..n]) catch @panic("out of memory");
                    if (p.feed_slow) p.feed_lag = true;
                }
                return;
            }
            if (pulling and waits and rc == 0) p.feed_lag = false;
            if (!pulling) {
                if (rc == 0) {
                    if (waiting_table) |t| t.flush();
                    try pollChildren(ip, p);
                }
                continue;
            }
        }
        if (pulling) {
            // A source that answers at once is read until there is a good piece to write: one system call
            // for each item costs more than the rest of the work (seconds for a few hundred thousand items on
            // NetBSD). A source that is slow is written for at once, so that nothing waits behind it.
            var pulled: u32 = 0;
            while (true) {
                const started = now();
                p.feed_outer = feeding;
                feeding = p;
                defer feeding = p.feed_outer;
                const item = try seq.next(ip, p.feed_src.?, p.span);
                p.feed_slow = now() - started > 0.002;
                if (item) |it| {
                    try feedLine(ip, p, it);
                } else {
                    // What was read is still to be written: the source is finished with now, and the command's
                    // input is closed when the last of it has been taken (see below).
                    if (p.feed_out.items.len > p.feed_at) {
                        const q = p.feed_src.?;
                        p.feed_src = null;
                        try seq.close(ip, q, p.span);
                    } else try endFeed(ip, p);
                    break;
                }
                pulled += 1;
                if (p.feed_slow or pulled >= p.feed_batch or p.feed_out.items.len - p.feed_at >= 32 * 1024) break;
            }
            // The first pieces are small, so that the first lines come back at once; a long run grows to big ones.
            p.feed_batch = if (p.feed_slow) 1 else @min(p.feed_batch * 2, 4096);
        }
    }
}

// ------------------------------------------------------------ shell records

fn record1(pairs: []const struct { []const u8, Value }) Value {
    const m = Value.newMap();
    for (pairs) |kv| m.put(kv[0], kv[1]);
    return .{ .map = m };
}

fn text_(s: []const u8) Value {
    return .{ .str = s };
}

/// `jobs`, `history` and `which NAME` before `|>` are asked of the shell
/// itself, since only it knows.
fn shellRecords(ip: *Interp, p: *Proc) Error!bool {
    if (p.list.first.cmds.len != 1) return false;
    const cmd = p.list.first.cmds[0];
    if (cmd.words.len == 0 or cmd.redirs.len != 0 or cmd.words[0].parts.len != 1) return false;
    const first_part = cmd.words[0].parts[0];
    if (first_part != .text or first_part.text.quoted) return false;
    const name = first_part.text.s;
    const Which = enum { jobs, history, which };
    const which = std.meta.stringToEnum(Which, name) orelse return false;
    const out = Value.newArray();
    const add = struct {
        fn add(a: *value.Array, v: Value) void {
            a.items.append(mem.gpa, v) catch @panic("out of memory");
        }
    }.add;
    switch (which) {
        .jobs => {
            jobs.reapAndReport();
            out.columns = &.{ "id", "pid", "state", "command" };
            for (jobs.list()) |j| add(out, record1(&.{
                .{ "id", .{ .int = j.id } },
                .{ "pid", .{ .int = j.pid } },
                .{ "state", text_(j.state) },
                .{ "status", if (j.status) |st| .{ .int = st } else .null_ },
                .{ "command", text_(j.command) },
            }));
        },
        .history => {
            out.columns = &.{ "index", "command", "time", "dir", "status" };
            const tz = lib.tzOf(ip);
            var words: std.ArrayList([]const u8) = .empty;
            for (cmd.words[1..]) |w| try exec.expandWord(ip, w, p.env, &words);
            const req = editor.parseRequest(words.items);
            if (req.problem) |why| return ip.raise(cmd.span, "history: {s}", .{why});
            const all = editor.entries();
            for (editor.selectedNumbers(req)) |number| add(out, record1(&.{
                .{ "index", .{ .int = @intCast(number) } },
                .{ "command", text_(all[number - 1].command) },
                .{ "time", if (all[number - 1].time) |t| (if (datetime.fromUnix(t, 0, tz)) |d| .{ .datetime = datetime.create(d) } else .null_) else .null_ },
                .{ "dir", if (all[number - 1].dir) |d| text_(d) else .null_ },
                .{ "status", if (all[number - 1].status) |st| .{ .int = st } else .null_ },
            }));
        },
        .which => {
            out.columns = &.{ "name", "kind", "path" };
            var argv: std.ArrayList([]const u8) = .empty;
            for (cmd.words[1..]) |w| try exec.expandWord(ip, w, p.env, &argv);
            var all = false;
            var first_name: usize = 0;
            while (first_name < argv.items.len and std.mem.startsWith(u8, argv.items[first_name], "-") and argv.items[first_name].len > 1) : (first_name += 1) {
                if (std.mem.eql(u8, argv.items[first_name], "--")) {
                    first_name += 1;
                    break;
                }
                for (argv.items[first_name][1..]) |f| {
                    if (f != 'a') return ip.raise(cmd.span, "which: {s}: invalid option; usage: which [-a] NAME...", .{argv.items[first_name]});
                    all = true;
                }
            }
            if (first_name >= argv.items.len) return ip.raise(cmd.span, "which: expected a name; usage: which [-a] NAME...", .{});
            for (argv.items[first_name..]) |n| {
                var found = false;
                const own = if (ip.globals.lookup(n)) |v| v.value == .func else false;
                if (own) {
                    add(out, record1(&.{ .{ "name", text_(n) }, .{ "kind", text_("function") }, .{ "path", .null_ } }));
                    found = true;
                }
                if ((all or !found) and builtins.findCommand(n) != null) {
                    add(out, record1(&.{ .{ "name", text_(n) }, .{ "kind", text_("builtin") }, .{ "path", .null_ } }));
                    found = true;
                }
                if (all or !found) {
                    if (all and std.mem.indexOfScalar(u8, n, '/') == null) {
                        const path_env: []const u8 = if (ip.env_map.get("PATH")) |v| (if (v == .str) v.str else "") else "";
                        var dirs = std.mem.splitScalar(u8, path_env, ':');
                        while (dirs.next()) |dir| {
                            const cand = mem.print("{s}/{s}", .{ if (dir.len == 0) "." else std.mem.trimEnd(u8, dir, "/"), n });
                            if (sys.isExecutable(mem.gpa, cand)) {
                                add(out, record1(&.{ .{ "name", text_(n) }, .{ "kind", text_("program") }, .{ "path", text_(cand) } }));
                                found = true;
                            }
                        }
                    } else if (builtins.findExecutable(ip, n)) |hit| {
                        add(out, record1(&.{ .{ "name", text_(n) }, .{ "kind", text_("program") }, .{ "path", text_(hit) } }));
                        found = true;
                    }
                }
                if (!found) return ip.raiseCommand(cmd.span, 1, argv.items, "which: {s}: not found", .{n});
            }
        },
    }
    p.ready = out;
    return true;
}

/// Read more of the program's output.
fn fill(ip: *Interp, p: *Proc) Error!void {
    if (p.pos > 64 * 1024) {
        const left = p.buf.items.len - p.pos;
        std.mem.copyForwards(u8, p.buf.items[0..left], p.buf.items[p.pos..]);
        p.buf.shrinkRetainingCapacity(left);
        p.scan -|= p.pos;
        p.pos = 0;
    }
    if (p.buf.items.len - p.pos > record_max) {
        return ip.raise(p.span, "{s} wrote more than {d} MiB without ending a record", .{ programName(p), record_max >> 20 });
    }
    if (p.feed_fd >= 0) return pump(ip, p);
    if (p.running.?.pgid != 0) {
        // In a group of its own: look now and then whether it was stopped.
        var flushed = false;
        while (true) {
            var fds = [_]linux.pollfd{.{ .fd = p.running.?.fd, .events = linux.POLL.IN, .revents = 0 }};
            const rc = linux.poll(&fds, 1, 100);
            if (linux.errno(rc) == .INTR) {
                if (ip.promptInterrupt()) return ip.interrupted();
                continue;
            }
            if (rc != 0) break;
            if (!flushed) {
                if (waiting_table) |t| t.flush();
                flushed = true;
            }
            try pollChildren(ip, p);
            var c = feeding;
            while (c) |f| : (c = f.feed_outer) {
                if (f != p and f.running != null) try pollChildren(ip, f);
            }
            if (feeding != null and ip.promptInterrupt()) return ip.interrupted();
        }
    } else if (waiting_table) |t| {
        var fds = [_]linux.pollfd{.{ .fd = p.running.?.fd, .events = linux.POLL.IN, .revents = 0 }};
        if (linux.poll(&fds, 1, 200) == 0) t.flush();
    }
    var chunk: [16 * 1024]u8 = undefined;
    const n = sys.read(p.running.?.fd, &chunk) catch return ip.raise(p.span, "cannot read from {s}: {s}", .{ programName(p), sys.errnoText() });
    if (n == 0) {
        p.eof = true;
        // Ctrl-C ended what was running: the statement ends, with no result.
        if (ip.promptInterrupt()) return ip.interrupted();
    } else p.buf.appendSlice(mem.gpa, chunk[0..n]) catch @panic("out of memory");
}

fn programName(p: *const Proc) []const u8 {
    const r = p.running orelse return "the command";
    var line: std.ArrayList(u8) = .empty;
    source.printable(&line, r.name, false);
    return line.items;
}

fn nextLine(ip: *Interp, p: *Proc) Error!?Value {
    while (true) {
        p.scan = @max(p.scan, p.pos);
        if (std.mem.indexOfScalarPos(u8, p.buf.items, p.scan, '\n')) |end| {
            const line = mem.dupe(p.buf.items[p.pos..end]);
            p.pos = end + 1;
            p.scan = p.pos;
            return .{ .str = line };
        }
        p.scan = p.buf.items.len;
        if (p.eof) {
            if (p.pos == p.buf.items.len) return null;
            const line = mem.dupe(p.buf.items[p.pos..]);
            p.pos = p.buf.items.len;
            return .{ .str = line };
        }
        try fill(ip, p);
    }
}

/// The end of the JSON value starting at `pos`, or null when more is needed.
fn scanValue(p: *Proc) ?usize {
    const b = p.buf.items;
    const first = b[p.pos];
    if (first != '{' and first != '[' and first != '"') {
        var i = p.pos;
        while (i < b.len) : (i += 1) {
            switch (b[i]) {
                ' ', '\t', '\r', '\n', ',', ']', '}' => return @max(i, p.pos + 1),
                else => {},
            }
        }
        return if (p.eof) i else null;
    }
    var i = @max(p.scan, p.pos);
    while (i < b.len) : (i += 1) {
        const c = b[i];
        if (p.in_string) {
            if (p.escaped) {
                p.escaped = false;
            } else if (c == '\\') {
                p.escaped = true;
            } else if (c == '"') {
                p.in_string = false;
                if (p.depth == 0) return i + 1;
            }
        } else switch (c) {
            '"' => p.in_string = true,
            '{', '[' => p.depth += 1,
            '}', ']' => {
                if (p.depth <= 1) return i + 1;
                p.depth -= 1;
            },
            else => {},
        }
    }
    p.scan = i;
    return null;
}

fn badJson(ip: *Interp, p: *Proc, text: []const u8, why: []const u8) Error {
    var shown: std.ArrayList(u8) = .empty;
    if (text.len > 0) {
        shown.appendSlice(mem.gpa, ": ") catch @panic("out of memory");
        source.printable(&shown, text[0..@min(text.len, 60)], false);
    }
    return ip.raise(p.span, "{s} did not give JSON ({s}){s}", .{ programName(p), why, shown.items });
}

/// The list that `records_key` names in an object: a key; a path such as
/// `report.0.lv`; or `*` for the only list there. A map of records keyed by
/// name gives its values.
fn wrappedList(top: Value, records: []const u8) ?[]const Value {
    var found: ?Value = top.map.get(records);
    if (found == null and std.mem.eql(u8, records, "*")) {
        var it = top.map.m.iterator();
        while (it.next()) |e| {
            if (e.value_ptr.* != .array) continue;
            if (found != null) return null;
            found = e.value_ptr.*;
        }
    } else if (found == null) {
        var at = top;
        var parts = std.mem.splitScalar(u8, records, '.');
        while (parts.next()) |part| {
            if (at == .map) {
                at = at.map.get(part) orelse return null;
            } else if (at == .array) {
                const i = std.fmt.parseInt(usize, part, 10) catch return null;
                if (i >= at.array.items.items.len) return null;
                at = at.array.items.items[i];
            } else return null;
        }
        found = at;
    }
    const list = found orelse return null;
    if (list == .map) {
        // Records keyed by name (`zfs list -j`): the values, which hold the name too.
        var out: std.ArrayList(Value) = .empty;
        var it = list.map.m.iterator();
        while (it.next()) |e| out.append(mem.gpa, e.value_ptr.*) catch @panic("out of memory");
        return out.items;
    }
    return if (list == .array) list.array.items.items else null;
}

fn nextJson(ip: *Interp, p: *Proc) Error!?Value {
    while (true) {
        if (p.unwrapped.len > 0) {
            defer p.unwrapped = p.unwrapped[1..];
            return p.unwrapped[0];
        }
        // Between values.
        if (p.depth == 0 and !p.in_string) {
            while (p.pos < p.buf.items.len) {
                switch (p.buf.items[p.pos]) {
                    ' ', '\t', '\r', '\n' => p.pos += 1,
                    ',' => if (p.wrapper == .array) {
                        p.pos += 1;
                    } else break,
                    else => break,
                }
            }
        }
        if (p.pos == p.buf.items.len) {
            if (!p.eof) {
                try fill(ip, p);
                continue;
            }
            if (p.wrapper == .array) {
                // A program that failed explains it better than we can.
                try finish(ip, p);
                return badJson(ip, p, "", "the array was cut off");
            }
            return null;
        }
        const c = p.buf.items[p.pos];
        switch (p.wrapper) {
            .unknown => if (c == '[') {
                p.wrapper = .array;
                p.pos += 1;
                continue;
            } else {
                p.wrapper = .stream;
            },
            .array => if (c == ']') {
                p.wrapper = .closed;
                p.pos += 1;
                continue;
            },
            .closed => return badJson(ip, p, p.buf.items[p.pos..], "text after the array"),
            .stream => {},
        }
        const end = scanValue(p) orelse {
            if (!p.eof) {
                try fill(ip, p);
                continue;
            }
            const rest = p.buf.items[p.pos..];
            try finish(ip, p);
            return badJson(ip, p, rest, "the output was cut off");
        };
        const text = mem.dupe(p.buf.items[p.pos..end]);
        p.pos = end;
        p.scan = end;
        p.depth = 0;
        p.in_string = false;
        p.escaped = false;
        var failure: json.Failure = undefined;
        const parsed = json.parse(text, &failure) orelse return badJson(ip, p, text, failure.message);
        if (p.running) |r| if (r.desc) |d| if (d.records_key) |records| {
            if (parsed == .map) if (wrappedList(parsed, records)) |list| {
                p.unwrapped = list;
                continue;
            };
        };
        return parsed;
    }
}

pub fn next(ip: *Interp, p: *Proc) Error!?Value {
    if (p.running == null and p.ready == null and !p.nothing) {
        try start(ip, p);
        if (p.running) |r| p.one_record = r.desc != null and r.desc.?.one_record;
    }
    if (p.ready) |a| {
        if (p.ready_at >= a.items.items.len) return null;
        p.ready_at += 1;
        return a.items.items[p.ready_at - 1];
    }
    if (p.nothing) return null;
    while (true) {
        const item = blk: {
            if (p.running.?.desc != null) break :blk nextJson(ip, p);
            break :blk nextLine(ip, p);
        } catch |e| {
            stop(ip, p) catch {};
            return e;
        };
        if (item != null) return item;
        finish(ip, p) catch |e| {
            // A failed run stops those that have not happened.
            exec.dropRuns(&p.running.?);
            return e;
        };
        // More files than one run takes: the next one.
        if (!try exec.nextRun(ip, &p.running.?)) return null;
        p.buf = .empty;
        p.pos = 0;
        p.scan = 0;
        p.eof = false;
        p.wrapper = .unknown;
    }
}

/// Look, without waiting, for a process of a source that has stopped or ended.
/// A stop (Ctrl-Z) stops the whole line with it, until `fg`.
fn pollChildren(ip: *Interp, p: *Proc) Error!void {
    const r = &p.running.?;
    if (r.pgid == 0 or r.done) return;
    var stopped = false;
    for (r.pids, 0..) |pid, i| {
        if (r.reaped[i] >= 0) continue;
        const w = sys.waitpid(pid, linux.W.NOHANG | linux.W.UNTRACED) catch {
            r.reaped[i] = 0;
            continue;
        };
        if (w.pid == 0) continue;
        if (linux.W.IFSTOPPED(w.status)) {
            stopped = true;
        } else {
            r.reaped[i] = @intCast(w.status);
            // Killed by Ctrl-C, which only reached its group: the statement ends too.
            if (linux.W.IFSIGNALED(w.status) and linux.W.TERMSIG(w.status) == .INT) signals.noteInterrupt();
        }
    }
    if (stopped) try stoppedAt(ip, p);
}

fn stoppedAt(ip: *Interp, p: *Proc) Error!void {
    const r = &p.running.?;
    // The others of the group are stopping too: take their news now, or each would be told later as another stop.
    var waited: u32 = 0;
    while (waited < 500) {
        var pending = false;
        for (r.pids, 0..) |pid, i| {
            if (r.reaped[i] >= 0) continue;
            const w = sys.waitpid(pid, linux.W.NOHANG | linux.W.UNTRACED) catch {
                r.reaped[i] = 0;
                continue;
            };
            if (w.pid == 0) pending = true else if (!linux.W.IFSTOPPED(w.status)) r.reaped[i] = @intCast(w.status);
        }
        if (!pending) break;
        nap(5);
        waited += 5;
    }
    const finished = mem.gpa.alloc(bool, r.pids.len) catch @panic("out of memory");
    for (r.reaped, finished) |c, *f| f.* = c >= 0;
    switch (jobs.sourceStopped(ip, r.pids, finished, r.pgid)) {
        .went_on => {},
        .ended => return ip.interrupted(),
    }
}

/// Wait for the commands of a source whose output has ended.
fn wait(ip: *Interp, p: *Proc) Error!u8 {
    const r = &p.running.?;
    if (r.done) return ip.last_status;
    r.done = true;
    if (r.fd >= 0) sys.close(r.fd);
    r.fd = -1;
    const codes = mem.gpa.alloc(u8, r.pids.len) catch @panic("out of memory");
    var status: u8 = 0;
    r.failed = r.pids.len - 1;
    for (r.pids, 0..) |pid, i| {
        codes[i] = 0;
        var raw: u32 = undefined;
        if (r.reaped[i] >= 0) {
            raw = @intCast(r.reaped[i]);
        } else while (true) {
            const w = sys.waitpid(pid, if (r.pgid != 0) linux.W.UNTRACED else 0) catch break;
            if (linux.W.IFSTOPPED(w.status)) {
                r.done = false;
                try stoppedAt(ip, p);
                r.done = true;
                continue;
            }
            raw = w.status;
            r.reaped[i] = @intCast(raw);
            break;
        }
        if (r.reaped[i] < 0) continue;
        codes[i] = sys.exitStatus(raw);
        // Killed by Ctrl-C, which only reached its group: the statement ends too.
        if (r.pgid != 0 and linux.W.IFSIGNALED(raw) and linux.W.TERMSIG(raw) == .INT) signals.noteInterrupt();
        if (codes[i] == 141 and i + 1 < r.pids.len) continue;
        if (codes[i] != 0) {
            status = codes[i];
            r.failed = i;
        }
    }
    if (r.held) {
        r.held = false;
        jobs.releaseTerminal(r.pgid);
    }
    if (r.pids.len > 1) ip.pipe_status = codes;
    ip.last_status = status;
    return status;
}

/// The output has ended: wait, and fail if the command did.
fn finish(ip: *Interp, p: *Proc) Error!void {
    if (p.running.?.done) return;
    const status = try wait(ip, p);
    if (p.running.?.pgid != 0 and ip.promptInterrupt()) return ip.interrupted();
    if (status != 0 and ip.errexit) return exec.raiseSource(ip, p.running.?, p.running.?.failed, status);
}

/// The consumer stopped early: close the pipe and make sure the command ends.
pub fn stop(ip: *Interp, p: *Proc) Error!void {
    const fed = p.feed_src;
    p.feed_src = null;
    if (p.feed_fd >= 0) sys.close(p.feed_fd);
    p.feed_fd = -1;
    stopCommand(p);
    if (fed) |q| try seq.close(ip, q, p.span);
}

fn stopCommand(p: *Proc) void {
    const r = if (p.running) |*r| r else return;
    exec.dropRuns(r);
    if (r.held) {
        r.held = false;
        jobs.releaseTerminal(r.pgid);
    }
    if (r.fd < 0) return;
    sys.close(r.fd);
    r.fd = -1;
    r.done = true;
    // A stopped process only ends when it runs again.
    if (r.pgid != 0) _ = linux.kill(-r.pgid, .CONT);
    var status: u8 = 0;
    for (r.pids) |pid| {
        // As `| head` would; then firmer, for one that is not writing.
        if (reap(pid, 0, &status)) continue;
        _ = linux.kill(pid, .PIPE);
        if (reap(pid, 100, &status)) continue;
        _ = linux.kill(pid, .TERM);
        if (reap(pid, 1000, &status)) continue;
        _ = linux.kill(pid, .KILL);
        _ = sys.waitpid(pid, 0) catch {};
    }
}

// ------------------------------------------------------------------ display

/// The table being filled, shown early when its source is slow.
var waiting_table: ?*table.Table = null;

/// The fed commands that are waiting for their source to give more, the latest first. A source that is quiet blocks
/// in `fill`, and Ctrl-Z or Ctrl-C of the terminal went to the fed command: `fill` looks at them too.
var feeding: ?*Proc = null;

/// One value, safe for a terminal.
fn cell(line: *std.ArrayList(u8), v: Value) void {
    switch (v) {
        .null_ => line.append(mem.gpa, '-') catch {},
        .str => |s| source.printable(line, s, false),
        .map, .array => {
            var text: std.ArrayList(u8) = .empty;
            if (json.stringify(&text, v, 0, 0) != null) {
                text.clearRetainingCapacity();
                value.display(&text, v, false);
            }
            source.printable(line, text.items, false);
        },
        else => source.printable(line, value.toDisplayString(v), false),
    }
}

/// One item of a list that is not a record. To a terminal it is made safe;
/// anywhere else records are JSON lines and text is passed on unchanged.
fn showItem(ip: *Interp, v: Value, tty: bool, span: Span) Error!void {
    var line: std.ArrayList(u8) = .empty;
    if (tty) {
        cell(&line, v);
    } else switch (v) {
        .map, .array, .null_ => if (json.stringify(&line, v, 0, 0)) |bad| {
            // Reading `nan` or `inf` out of a TOML or YAML file is fine, and so is showing it: in dksh's own notation.
            if (!std.mem.eql(u8, bad, "nan or inf")) return ip.raise(span, "cannot write {s}", .{bad});
            line.clearRetainingCapacity();
            value.display(&line, v, false);
        },
        else => line.appendSlice(mem.gpa, value.toDisplayString(v)) catch {},
    }
    line.append(mem.gpa, '\n') catch {};
    sys.writeAll(1, line.items) catch return ip.raise(span, "cannot write to standard output: {s}", .{sys.errnoText()});
}

/// How to draw on standard output as it is now.
pub fn terminalStyle(ip: *Interp, columns: ?[]const []const u8, units: ?[]const value.FieldUnit) table.Options {
    return .{
        .columns = columns,
        .units = units,
        .width = table.terminalWidth(envText(ip, "COLUMNS")),
        .color = envText(ip, "NO_COLOR").len == 0 and !std.mem.eql(u8, envText(ip, "TERM"), "dumb"),
        .tz = lib.tzOf(ip),
        .border = border(ip),
    };
}

/// A box around a table that a person is looking at; none through a pipe.
fn border(ip: *Interp) table.Border {
    if (!sys.isatty(1)) return .none;
    for ([_][]const u8{ "LC_ALL", "LC_CTYPE", "LANG" }) |name| {
        const v = envText(ip, name);
        if (v.len == 0) continue;
        if (std.ascii.findIgnoreCase(v, "utf-8") == null and std.ascii.findIgnoreCase(v, "utf8") == null) return .ascii;
        return if (std.mem.eql(u8, envText(ip, "TERM"), "linux")) .square else .rounded;
    }
    return .ascii;
}

/// Items shown on a terminal: records as a table, anything else a line each.
const Screen = struct {
    t: ?table.Table = null,

    fn item(sc: *Screen, ip: *Interp, v: Value, columns: ?[]const []const u8, units: ?[]const value.FieldUnit, span: Span) Error!void {
        if (!stages.isRecord(v)) {
            sc.end();
            return showItem(ip, v, true, span);
        }
        if (sc.t == null) {
            sc.t = .{ .opts = terminalStyle(ip, columns, units) };
            waiting_table = &sc.t.?;
        }
        sc.t.?.add(v);
    }

    fn end(sc: *Screen) void {
        waiting_table = null;
        if (sc.t) |*t| t.finish();
        sc.t = null;
    }
};

fn showRecord(ip: *Interp, v: Value, units: ?[]const value.FieldUnit) void {
    var t: table.Table = .{ .opts = terminalStyle(ip, null, units) };
    t.opts.listing = true;
    t.add(v);
    t.finish();
}

/// The result of a chain written as a statement.
pub fn show(ip: *Interp, v: Value, span: Span) Error!void {
    const tty = sys.isatty(1);
    switch (v) {
        .null_ => {},
        .seq => |q| {
            try seq.begin(ip, q, span);
            var screen: Screen = .{};
            defer screen.end();
            while (true) {
                const next_item = seq.next(ip, q, span) catch |e| {
                    screen.end();
                    try seq.close(ip, q, span);
                    return e;
                };
                const it = next_item orelse break;
                const shown = if (!tty)
                    showItem(ip, it, false, span)
                else if (seq.isOneRecord(q) and stages.isRecord(it))
                    showRecord(ip, it, seq.unitsOf(q))
                else
                    screen.item(ip, it, seq.columnsOf(q), seq.unitsOf(q), span);
                shown catch |e| {
                    screen.end();
                    try seq.close(ip, q, span);
                    return e;
                };
            }
            screen.end();
            try seq.close(ip, q, span);
        },
        .array => |a| {
            var screen: Screen = .{};
            defer screen.end();
            for (a.items.items) |it| {
                if (tty) try screen.item(ip, it, a.columns, a.units, span) else try showItem(ip, it, false, span);
            }
        },
        .map, .object => if (tty) showRecord(ip, v, null) else try showItem(ip, v, false, span),
        .str => |s| if (tty) {
            var line: std.ArrayList(u8) = .empty;
            source.printable(&line, s, true);
            line.append(mem.gpa, '\n') catch {};
            sys.write(1, line.items);
        } else try showItem(ip, v, false, span),
        else => try showItem(ip, v, tty, span),
    }
}

// ----------------------------------------------------- tables at the prompt

/// Which options still allow a table. `keep` are passed on to the program.
/// `drop` ask for what a table does anyway and are left out of the command
/// line, since the program refuses them together with JSON. "--name=" and
/// "-x=" take a value.
const TableOptions = struct {
    keep: []const []const u8 = &.{},
    drop: []const []const u8 = &.{},
};

/// The listing programs. A description can say instead, with `table_options`
/// and `table_drop_options`.
fn builtinOptions(name: []const u8) TableOptions {
    for ([_][]const u8{ "ls", "dir", "vdir" }) |n| if (std.mem.eql(u8, name, n)) return .{ .keep = &.{
        "-a",          "-A",               "-d",      "-h",        "-l",           "-r",
        "-R",          "-S",               "-t",      "-U",        "-v",           "-X",
        "--all",       "--sort=",          "--time=", "--reverse", "--almost-all", "--directory",
        "--recursive", "--human-readable",
    } };
    if (std.mem.eql(u8, name, "du")) return .{
        .keep = &.{ "-a", "-c", "-d=", "-s", "-x", "-L", "-P", "--all", "--total", "--summarize", "--one-file-system", "--max-depth=", "--dereference" },
        .drop = &.{ "-h", "--human-readable" },
    };
    if (std.mem.eql(u8, name, "df")) return .{
        .keep = &.{ "-a", "-l", "-t=", "-x=", "--all", "--local", "--total", "--type=", "--exclude-type=" },
        .drop = &.{ "-h", "--human-readable", "-T", "--print-type" },
    };
    return .{};
}

fn matchesLong(list: []const []const u8, arg: []const u8) bool {
    for (list) |o| {
        if (std.mem.eql(u8, arg, o) or (std.mem.endsWith(u8, o, "=") and std.mem.startsWith(u8, arg, o))) return true;
    }
    return false;
}

/// Whether the one-letter option takes a value; null when it is not listed.
fn shortOption(list: []const []const u8, letter: u8) ?bool {
    for (list) |o| {
        if (o.len < 2 or o[0] != '-' or o[1] != letter) continue;
        if (o.len == 2) return false;
        if (o.len == 3 and o[2] == '=') return true;
    }
    return null;
}

/// Options that only change how numbers are written. A command that starts a
/// `|>` chain is asked for JSON, which the program refuses together with
/// these, and the chain sees numbers anyway: so these are dropped there, as
/// they are for a table at the prompt. Options that change which fields or
/// rows there are (`-i`, `-T`, `--output`) are not on this list: the program's
/// own error is right for them.
const formatting = [_][]const u8{ "-h", "-H", "-k", "-m", "-P", "-B=", "--human-readable", "--si", "--block-size=", "--portability" };

fn inFormatting(o: []const u8) bool {
    for (formatting) |f| if (std.mem.eql(u8, f, o)) return true;
    return false;
}

/// `args` without the pure formatting options that the description (or, for
/// ls, du and df, dksh's own list) says to drop at the prompt.
pub fn withoutFormatting(name: []const u8, d: Description, args: []const []const u8) []const []const u8 {
    const drop = if (d.table_options == null and d.table_drop_options == null) builtinOptions(name).drop else d.table_drop_options orelse &.{};
    var only: std.ArrayList([]const u8) = .empty;
    for (drop) |o| if (inFormatting(o)) only.append(mem.gpa, o) catch @panic("out of memory");
    if (only.items.len == 0) return args;
    var out: std.ArrayList([]const u8) = .empty;
    var options_done = false;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (options_done or a.len < 2 or a[0] != '-') {
            out.append(mem.gpa, a) catch @panic("out of memory");
        } else if (std.mem.eql(u8, a, "--")) {
            options_done = true;
            out.append(mem.gpa, a) catch @panic("out of memory");
        } else if (a[1] == '-') {
            if (!matchesLong(only.items, a)) out.append(mem.gpa, a) catch @panic("out of memory");
        } else {
            // A cluster such as -lh: take out the dropped letters that need no value.
            var kept: std.ArrayList(u8) = .empty;
            kept.append(mem.gpa, '-') catch @panic("out of memory");
            for (a[1..], 1..) |ch, at| {
                if (shortOption(only.items, ch)) |takes| {
                    if (!takes) continue;
                    // The rest of the word or the next word is its value: leave it as written.
                    kept.appendSlice(mem.gpa, a[at..]) catch @panic("out of memory");
                    break;
                }
                kept.append(mem.gpa, ch) catch @panic("out of memory");
            }
            if (kept.items.len > 1) out.append(mem.gpa, kept.items) catch @panic("out of memory");
        }
    }
    return out.items;
}

/// The arguments to run with, when they leave a program's output something to
/// make a table of; null when the person wants the program's own text, which
/// any option not known here means. Decided before running: a program is
/// never run a second time.
fn tableArguments(name: []const u8, d: Description, args: []const []const u8) ?[]const []const u8 {
    const allowed: TableOptions = if (d.table_options == null and d.table_drop_options == null)
        builtinOptions(name)
    else
        .{ .keep = d.table_options orelse &.{}, .drop = d.table_drop_options orelse &.{} };
    var out: std.ArrayList([]const u8) = .empty;
    var operands: usize = 0;
    var options_done = false;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (!options_done and std.mem.eql(u8, a, "--")) {
            options_done = true;
        } else if (!options_done and a.len > 2 and a[0] == '-' and a[1] == '-') {
            if (matchesLong(allowed.drop, a)) continue;
            if (!matchesLong(allowed.keep, a)) return null;
        } else if (!options_done and a.len > 1 and a[0] == '-') {
            var kept: std.ArrayList(u8) = .empty;
            kept.append(mem.gpa, '-') catch @panic("out of memory");
            var value_next = false;
            var drop_next = false;
            var at: usize = 1;
            letters: while (at < a.len) : (at += 1) {
                if (shortOption(allowed.drop, a[at])) |takes_value| {
                    if (!takes_value) continue;
                    // The rest, or the next word, is its value.
                    drop_next = at + 1 == a.len;
                    break :letters;
                }
                const takes_value = shortOption(allowed.keep, a[at]) orelse return null;
                if (!takes_value) {
                    kept.append(mem.gpa, a[at]) catch @panic("out of memory");
                    continue;
                }
                kept.appendSlice(mem.gpa, a[at..]) catch @panic("out of memory");
                value_next = at + 1 == a.len;
                break :letters;
            }
            if (kept.items.len > 1) out.append(mem.gpa, kept.items) catch @panic("out of memory");
            if (value_next and i + 1 < args.len) {
                i += 1;
                out.append(mem.gpa, args[i]) catch @panic("out of memory");
            }
            if (drop_next) i += 1;
            continue;
        } else {
            // `+FORMAT` and standard input are about text; other operands
            // are files only for programs that name files.
            if (a.len == 0 or a[0] == '+' or std.mem.eql(u8, a, "-")) return null;
            if (std.mem.indexOfScalar(usize, d.words_at, i + 1) == null) {
                if (d.path_key == null and !d.table_operands and !std.mem.eql(u8, name, "df")) return null;
                operands += 1;
            }
        }
        out.append(mem.gpa, a) catch @panic("out of memory");
    }
    // These read the keyboard when given no file.
    const reads_input = std.mem.eql(u8, name, "wc") or std.mem.eql(u8, name, "cksum") or std.mem.endsWith(u8, name, "sum");
    if (operands == 0 and reads_input) return null;
    return out.items;
}

/// For a command typed at the prompt whose result should be a table: its
/// description, and the command line to ask for JSON with. `DKSH_TABLES=off`
/// turns this off.
pub const Shown = struct { desc: Description, argv: []const []const u8 };

pub fn promptDescription(ip: *Interp, argv: []const []const u8, path: []const u8) ?Shown {
    if (saysOff(envText(ip, "DKSH_TABLES"))) return null;
    const name = argv[0];
    if (std.mem.indexOfScalar(u8, name, '/') != null) return null;
    const d = describe(ip, argv, path) orelse return null;
    if (d.json_args == null or !d.prompt) return null;
    if (d.columns == null and !d.one_record) return null;
    const args = tableArguments(name, d, argv[1..]) orelse return null;
    const kept = std.mem.concat(mem.gpa, []const u8, &.{ argv[0..1], args }) catch @panic("out of memory");
    return .{ .desc = d, .argv = withJson(d, kept) };
}

test "every shipped description says how to recognise its program" {
    var failure: json.Failure = undefined;
    for (shipped) |d| {
        const doc = json.parse(d[1], &failure) orelse return error.TestUnexpectedResult;
        const id = doc.map.get("identify") orelse return error.TestUnexpectedResult;
        try std.testing.expect(id == .array and id.array.items.items.len > 0);
    }
}

test "which command lines become tables" {
    const t = std.testing;
    const d: Description = .{ .json_args = &.{"--json"}, .at_end = false, .json_in_args = null, .json_in_needs = &.{}, .path_key = "path", .columns = null, .units = null, .table_options = null, .table_drop_options = null, .one_record = false };
    try t.expect(tableArguments("ls", d, &.{ "-la", "x" }) != null);
    try t.expect(tableArguments("ls", d, &.{"-1"}) == null);
    try t.expect(tableArguments("ls", d, &.{"--color=auto"}) == null);
    try t.expect(tableArguments("ls", d, &.{ "--", "-1" }) != null);
    const du = tableArguments("du", d, &.{ "-sh", "-d", "1", "x" }).?;
    try t.expectEqual(@as(usize, 4), du.len);
    try t.expectEqualStrings("-s", du[0]);
    try t.expect(tableArguments("du", d, &.{"-sk"}) == null);
    try t.expect(tableArguments("wc", d, &.{}) == null);
    try t.expect(tableArguments("wc", d, &.{ "-l", "x" }) == null);
}

/// Show a described program's output as a table, and give its status.
pub fn showPrompt(ip: *Interp, spawned: exec.Spawned, span: Span) Error!u8 {
    var p: Proc = .{ .list = undefined, .env = undefined, .input = null, .span = span, .running = spawned };
    const d = spawned.desc.?;
    p.one_record = d.one_record;
    var screen: Screen = .{};
    defer screen.end();
    errdefer stopCommand(&p);

    // A program that answers in text after all is passed through as it is.
    var at: usize = 0;
    while (true) {
        while (at < p.buf.items.len and std.ascii.isWhitespace(p.buf.items[at])) at += 1;
        if (at < p.buf.items.len or p.eof) break;
        try fill(ip, &p);
    }
    if (at < p.buf.items.len and p.buf.items[at] != '{' and p.buf.items[at] != '[') {
        sys.write(1, p.buf.items);
        var chunk: [16 * 1024]u8 = undefined;
        while (!p.eof) {
            const n = sys.read(p.running.?.fd, &chunk) catch break;
            if (n == 0) break;
            sys.write(1, chunk[0..n]);
        }
    } else while (try nextJson(ip, &p)) |item| {
        if (p.one_record and stages.isRecord(item)) {
            showRecord(ip, item, d.units);
        } else try screen.item(ip, item, d.columns, d.units, span);
    }
    screen.end();
    return try wait(ip, &p);
}

test "the end of a value is found across reads" {
    var p: Proc = .{ .list = undefined, .env = undefined, .input = null, .span = .{} };
    p.buf.appendSlice(mem.gpa, "{\"a\":\"}\\\"") catch unreachable;
    try std.testing.expectEqual(@as(?usize, null), scanValue(&p));
    p.buf.appendSlice(mem.gpa, "]\",\"b\":[1,{}]} 5") catch unreachable;
    const end = scanValue(&p).?;
    try std.testing.expectEqualStrings("{\"a\":\"}\\\"]\",\"b\":[1,{}]}", p.buf.items[0..end]);
}
