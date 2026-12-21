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

/// What GNU `ls` colors when `LS_COLORS` is not set (its built-in table), without `di` and `ln`: a folder and a
/// link keep dksh's own `directory` and `link` colors, which `DKSH_COLORS` changes.
pub const ls_defaults = "ex=01;32:pi=33:so=01;35:bd=01;33:cd=01;33:su=37;41:sg=30;43:tw=30;42:ow=34;42:st=37;44";

/// The SGR parameters `LS_COLORS` gives a file in a listing, or null when it says nothing about it (the
/// caller then uses dksh's own colors). `kind` is the file type as the table has it ("directory",
/// "symlink", "fifo", "socket", "char_device", "block_device", anything else is a plain file), `mode` the
/// ten characters of `ls -l` ("-rwxr-xr-x"), `name` the file name. The order is ls's: a folder by its
/// sticky and other-writable bits, a plain file by setuid, setgid, then any execute bit (`ex`), then the
/// `*.ext` patterns, then `fi`.
pub fn ofListing(ls_colors: []const u8, kind: []const u8, mode: []const u8, name: []const u8) ?[]const u8 {
    if (ls_colors.len == 0) return null;
    const m = if (mode.len >= 10) mode else "----------";
    const eql = std.mem.eql;
    if (eql(u8, kind, "directory")) {
        const sticky = m[9] == 't' or m[9] == 'T';
        const other_write = m[8] == 'w';
        if (sticky and other_write) if (lsEntry(ls_colors, "tw")) |c| return c;
        if (other_write) if (lsEntry(ls_colors, "ow")) |c| return c;
        if (sticky) if (lsEntry(ls_colors, "st")) |c| return c;
        return lsEntry(ls_colors, "di");
    }
    if (eql(u8, kind, "symlink")) return lsEntry(ls_colors, "ln");
    if (eql(u8, kind, "fifo")) return lsEntry(ls_colors, "pi");
    if (eql(u8, kind, "socket")) return lsEntry(ls_colors, "so");
    if (eql(u8, kind, "block_device")) return lsEntry(ls_colors, "bd");
    if (eql(u8, kind, "char_device")) return lsEntry(ls_colors, "cd");
    if (m[3] == 's' or m[3] == 'S') if (lsEntry(ls_colors, "su")) |c| return c;
    if (m[6] == 's' or m[6] == 'S') if (lsEntry(ls_colors, "sg")) |c| return c;
    if (m[3] == 'x' or m[3] == 's' or m[6] == 'x' or m[6] == 's' or m[9] == 'x' or m[9] == 't') if (lsEntry(ls_colors, "ex")) |c| return c;
    // `*.tar=01;31`: the last matching pattern wins, as in ls.
    var found: ?[]const u8 = null;
    var parts = std.mem.splitScalar(u8, ls_colors, ':');
    while (parts.next()) |part| {
        if (part.len < 3 or part[0] != '*') continue;
        const equals = std.mem.indexOfScalar(u8, part, '=') orelse continue;
        const pattern = part[1..equals];
        if (pattern.len > 0 and std.mem.endsWith(u8, name, pattern) and valid(part[equals + 1 ..])) found = part[equals + 1 ..];
    }
    if (found) |c| return c;
    return lsEntry(ls_colors, "fi");
}

/// The value of `key=` in an `LS_COLORS` text; the last one wins. Only SGR parameters are accepted.
fn lsEntry(ls_colors: []const u8, key: []const u8) ?[]const u8 {
    var found: ?[]const u8 = null;
    var parts = std.mem.splitScalar(u8, ls_colors, ':');
    while (parts.next()) |part| {
        const equals = std.mem.indexOfScalar(u8, part, '=') orelse continue;
        if (std.mem.eql(u8, part[0..equals], key) and valid(part[equals + 1 ..])) found = part[equals + 1 ..];
    }
    return found;
}

test "LS_COLORS colors a listing the way ls does" {
    const t = std.testing;
    const lsc = "rs=0:di=01;34:ln=01;36:ex=01;32:su=37;41:pi=33:*.tar=01;31:*.png=01;35:fi=0:tw=30;42";
    try t.expectEqualStrings("01;34", ofListing(lsc, "directory", "drwxr-xr-x", "src").?);
    try t.expectEqualStrings("30;42", ofListing(lsc, "directory", "drwxrwxrwt", "tmp").?);
    try t.expectEqualStrings("01;36", ofListing(lsc, "symlink", "lrwxrwxrwx", "l").?);
    // An executable is green, a setuid one has its own color, a data file has none.
    try t.expectEqualStrings("01;32", ofListing(lsc, "file", "-rwxr-xr-x", "run.sh").?);
    try t.expectEqualStrings("37;41", ofListing(lsc, "file", "-rwsr-xr-x", "sudo").?);
    try t.expectEqualStrings("01;31", ofListing(lsc, "file", "-rw-r--r--", "a.tar").?);
    try t.expectEqualStrings("01;35", ofListing(lsc, "file", "-rw-r--r--", "pic.png").?);
    try t.expectEqualStrings("0", ofListing(lsc, "file", "-rw-r--r--", "notes").?);
    try t.expectEqualStrings("33", ofListing(lsc, "fifo", "prw-r--r--", "p").?);
    // Without LS_COLORS, ls's own defaults: an executable is green, a pipe yellow.
    try t.expectEqualStrings("01;32", ofListing(ls_defaults, "file", "-rwxr-xr-x", "run").?);
    try t.expect(ofListing(ls_defaults, "file", "-rw-r--r--", "notes.md") == null);
    try t.expect(ofListing(ls_defaults, "directory", "drwxr-xr-x", "d") == null);
    // Nothing set: dksh's own colors apply. Anything but SGR parameters is ignored.
    try t.expect(ofListing("", "directory", "drwxr-xr-x", "d") == null);
    try t.expect(ofListing("di=\x1b]0;x\x07", "directory", "drwxr-xr-x", "d") == null);
}
