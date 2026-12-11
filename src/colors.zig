// SPDX-License-Identifier: GPL-2.0-or-later
//! The colors dksh uses, and `DKSH_COLORS`, which changes them the way
//! `LS_COLORS` does for `ls`: `command=32:stage=35:missing=31`.
//!
//! A value is the parameters of an SGR sequence, nothing else: digits and `;`.
//! Whatever else the variable holds is ignored, so it cannot send the terminal
//! any other sequence. An empty value means no color. `NO_COLOR` is checked by
//! the callers and turns all of it off.
//!
//! Assigning `env.DKSH_COLORS = "+command=33"` (a leading `+`) keeps the entries
//! already there and changes or adds the ones given; any other value replaces
//! them. The merge is done where `env` is assigned, in the interpreter.

const std = @import("std");

pub const Item = enum {
    /// At the prompt: a word that names something to run.
    command,
    /// A stage after `|>`.
    stage,
    /// A command word that names nothing.
    missing,
    keyword,
    string,
    variable,
    comment,
    /// The history suggestion after the cursor.
    suggestion,
    /// In messages: "error", "warning", and the place they point to.
    @"error",
    warning,
    location,
    /// In tables: headings and row numbers, the names of folders and links,
    /// sizes, times, and the lines of the box.
    heading,
    directory,
    link,
    size,
    date,
    border,

    fn usual(i: Item) []const u8 {
        return switch (i) {
            .command => "32",
            .stage => "35",
            .missing => "31",
            .keyword => "34",
            .string => "33",
            .variable => "36",
            .comment, .suggestion => "90",
            .@"error" => "1;31",
            .warning => "1;33",
            .location => "1;34",
            .heading => "1;32",
            .directory => "1;34",
            .link, .size => "36",
            .date => "33",
            .border => "90",
        };
    }
};

/// Long enough for a 24-bit foreground and background with attributes.
const longest = 48;

fn valid(code: []const u8) bool {
    if (code.len > longest) return false;
    for (code) |c| {
        if (!std.ascii.isDigit(c) and c != ';') return false;
    }
    return true;
}

/// The parameters for `item`, given the text of `DKSH_COLORS`. The last valid
/// entry wins. Empty: leave it uncolored.
pub fn of(setting: []const u8, item: Item) []const u8 {
    var found = item.usual();
    // A leading `+` means "on top of the others"; in a value that came from
    // the environment there is nothing under it but the usual colors.
    var entries = std.mem.splitScalar(u8, if (setting.len > 0 and setting[0] == '+') setting[1..] else setting, ':');
    while (entries.next()) |entry| {
        const equals = std.mem.indexOfScalar(u8, entry, '=') orelse continue;
        if (!std.mem.eql(u8, entry[0..equals], @tagName(item))) continue;
        const code = entry[equals + 1 ..];
        if (valid(code)) found = code;
    }
    return found;
}

test "only SGR parameters get through" {
    const t = std.testing;
    try t.expectEqualStrings("32", of("", .command));
    try t.expectEqualStrings("38;5;200", of("command=38;5;200", .command));
    try t.expectEqualStrings("", of("command=", .command));
    try t.expectEqualStrings("7", of("command=1:command=7", .command));
    try t.expectEqualStrings("1;31", of("error=\x1b]0;x\x07:error=31m\x1b[2J:error=red", .@"error"));
    try t.expectEqualStrings("33", of("+command=33", .command));
    try t.expectEqualStrings("32", of("commands=1:command:=:command=1111111111111111111111111111111111111111111111111", .command));
}
