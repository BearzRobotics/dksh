// SPDX-License-Identifier: GPL-2.0-or-later
//! Every environment variable dksh reads or sets. This is the one list: the
//! help topic `environment` is made from it, and tests/manpages.py checks that
//! the manual pages mention each name here, and that each `DKSH_` name used in
//! the sources is here.

pub const Use = enum { reads, sets, both };

pub const Var = struct {
    name: []const u8,
    use: Use,
    /// One short line (at most 60 characters), no full stop.
    summary: []const u8,
};

pub const list = [_]Var{
    .{ .name = "CDPATH", .use = .reads, .summary = "where `cd` looks for a relative directory" },
    .{ .name = "COLORTERM", .use = .reads, .summary = "truecolor or 24bit: the terminal has 24-bit color" },
    .{ .name = "COLUMNS", .use = .reads, .summary = "the width, when the terminal does not say" },
    .{ .name = "DKSH_COLORS", .use = .reads, .summary = "colors of the prompt line and messages" },
    .{ .name = "DKSH_COMPLETE_HELP", .use = .reads, .summary = "off: do not run --help to complete options" },
    .{ .name = "DKSH_DESCRIPTIONS", .use = .reads, .summary = "off: no program has a description: `|>` gets plain text, no tables" },
    .{ .name = "DKSH_ERROR_STYLE", .use = .reads, .summary = "full: the whole error box at the prompt too" },
    .{ .name = "DKSH_FFI", .use = .reads, .summary = "the path of the dksh-ffi helper, when it is not beside dksh" },
    .{ .name = "DKSH_FMT_UNCHECKED", .use = .reads, .summary = "testing only: dksh fmt skips its own check" },
    .{ .name = "DKSH_GC_STRESS", .use = .reads, .summary = "testing only: collect garbage every N allocations" },
    .{ .name = "DKSH_HISTORY_WARNING", .use = .reads, .summary = "off: no warning when history cannot be saved" },
    .{ .name = "DKSH_JOB_WARNING", .use = .reads, .summary = "off: no warning when process groups are refused" },
    .{ .name = "DKSH_LOG_LEVEL", .use = .reads, .summary = "debug, info, warn, error or off: the level of log" },
    .{ .name = "DKSH_PROFILE_D_GROUP_WRITE", .use = .reads, .summary = "1: load profile.d files that any group can write" },
    .{ .name = "DKSH_SYSCONFDIR", .use = .reads, .summary = "where the system startup files are (built-in default)" },
    .{ .name = "DKSH_TABLES", .use = .reads, .summary = "off: no tables at the prompt (records for `|>` stay; see DKSH_DESCRIPTIONS)" },
    .{ .name = "DKSH_UPDATE", .use = .reads, .summary = "testing: rewrite the snapshots that differ" },
    .{ .name = "DKSH_TERM_LEVEL", .use = .reads, .summary = "graphics, screen or text: use no more than that" },
    .{ .name = "DKSH_TRACE_FILE", .use = .reads, .summary = "write -x and --trace output to this file, not stderr" },
    .{ .name = "EDITOR", .use = .sets, .summary = "profile.dksh sets vi when it is not set" },
    .{ .name = "HOME", .use = .reads, .summary = "the home directory: ~, cd, the startup files" },
    .{ .name = "LANG", .use = .reads, .summary = "UTF-8 or not, for the width of characters" },
    .{ .name = "LC_ALL", .use = .reads, .summary = "the same, and it wins over LC_CTYPE and LANG" },
    .{ .name = "LC_CTYPE", .use = .reads, .summary = "the same, and it wins over LANG" },
    .{ .name = "LESS", .use = .sets, .summary = "dkshrc.dksh sets -R when it is not set" },
    .{ .name = "LINES", .use = .reads, .summary = "the height, when the terminal does not say" },
    .{ .name = "NO_COLOR", .use = .reads, .summary = "set and not empty: no colors" },
    .{ .name = "OLDPWD", .use = .both, .summary = "the directory before the last cd; `cd -` goes there" },
    .{ .name = "PATH", .use = .reads, .summary = "where programs are looked for" },
    .{ .name = "PROMPT_DIRTRIM", .use = .reads, .summary = "how many directories of the path the prompt shows" },
    .{ .name = "PS1", .use = .reads, .summary = "the prompt template" },
    .{ .name = "PS2", .use = .reads, .summary = "the template of a continuation line" },
    .{ .name = "PWD", .use = .both, .summary = "the working directory, kept by cd" },
    .{ .name = "TERM", .use = .reads, .summary = "dumb: no colors and no cursor addressing" },
    .{ .name = "TERMINFO", .use = .reads, .summary = "a terminfo directory to look in first" },
    .{ .name = "TERMINFO_DIRS", .use = .reads, .summary = "more terminfo directories, separated by :" },
    .{ .name = "TMUX", .use = .reads, .summary = "set inside tmux: pictures pass through it" },
    .{ .name = "TZ", .use = .reads, .summary = "the time zone of local times" },
    .{ .name = "USER", .use = .reads, .summary = "the user name shown by the prompt" },
    .{ .name = "XDG_CONFIG_HOME", .use = .reads, .summary = "where the user's startup files are (~/.config)" },
    .{ .name = "XDG_DATA_DIRS", .use = .reads, .summary = "where descriptions, completions and modules are found" },
    .{ .name = "XDG_DATA_HOME", .use = .reads, .summary = "the same, for the user (~/.local/share)" },
    .{ .name = "XDG_STATE_HOME", .use = .reads, .summary = "where history is kept (~/.local/state)" },
};

fn padded(comptime name: []const u8) []const u8 {
    comptime var s: []const u8 = name;
    inline while (s.len < 28) s = s ++ " ";
    return s;
}

/// The lines of the help topic `environment`: two spaces, the name, the summary.
pub const text = blk: {
    var s: []const u8 = "";
    for (list) |v| s = s ++ "  " ++ padded(v.name) ++ v.summary ++ "\n";
    break :blk s;
};

test "every summary is one short line" {
    const std = @import("std");
    for (list) |v| {
        try std.testing.expect(v.summary.len <= 60);
        try std.testing.expect(v.name.len < 28);
    }
}
