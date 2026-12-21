// SPDX-License-Identifier: GPL-2.0-or-later
//! The "Common tasks" chapter of docs/advanced-scripting.md, as far as
//! `help search` is concerned: each task's title (exactly as the chapter's
//! heading) and the words someone might look for it by. tests/docs.py checks
//! that the titles here and the chapter's headings are the same.

pub const Task = struct {
    title: []const u8,
    words: []const u8,
};

pub const tasks = [_]Task{
    .{ .title = "Read a line of input", .words = "input read prompt ask question keyboard readline stdin type answer" },
    .{ .title = "Read a password", .words = "password secret hidden term.readPassword" },
    .{ .title = "Make a menu that works everywhere", .words = "menu choose choice select list confirm yes no ui.menu ui.confirm ui.input tui terminal text level canvas ui.run progress" },
    .{ .title = "React to a click", .words = "mouse click double click drag wheel scroll ui.hit ui.clicks ui.drag ui.rowAt term.mouse hover event press release animation ui.animation spinner" },
    .{ .title = "Read the lines of a file, or of standard input", .words = "readLines readFile stdin file lines read writeFile appendFile" },
    .{ .title = "Print and format output", .words = "print printf sprintf format width padding decimals hex newline printErr stderr echo output" },
    .{ .title = "Test whether a path exists, and what it is", .words = "exists isFile isDir isLink path.type symlink link directory device node pipe socket test -f -d if" },
    .{ .title = "Make, copy, move, remove and list files", .words = "file.lock lock flock mutex exclusive file.mkdir file.copy file.move file.remove file.list mkdir cp mv rm ls directory folder copy move rename delete remove list create names" },
    .{ .title = "Run a command and use its output", .words = "command output capture status substitution result run call program" },
    .{ .title = "Handle a command that fails or is missing", .words = "fail failure error missing not found || try catch set +e -e stop exit status 127" },
    .{ .title = "Get a value out of a subshell", .words = "subshell value return child copy" },
    .{ .title = "Set environment variables", .words = "env environment export variable unset NAME=value" },
    .{ .title = "Loop over things", .words = "for while loop range glob list map break continue iterate" },
    .{ .title = "Work with text", .words = "string text split join trim replace upper lower regex slice in indexOf pattern" },
    .{ .title = "Save text as ASCII", .words = "ascii utf8 utf-8 toAscii fromAscii isAscii isUtf8 nonAscii transliterate accents unicode escape save encoding convert" },
    .{ .title = "Work with numbers", .words = "number int float math hex octal binary bit round floor integer" },
    .{ .title = "Read and write data files", .words = "json toml yaml xml ziggy csv zsv parse load save stringify config file data" },
    .{ .title = "Read system files and ask about the system", .words = "os-release envfile ini table ps df ss systemd unit conf sys.os sys.which sys.memory sys.mounts path.stat administrator install package distribution ubuntu debian" },
    .{ .title = "Sort, filter and group records", .words = "sort filter group records pipeline stages where sortBy groupBy select |> table" },
    .{ .title = "Work with dates and times", .words = "date time datetime format parse now clock" },
    .{ .title = "Time how long something takes", .words = "timing measure benchmark sleep wait seconds" },
    .{ .title = "Take arguments and options", .words = "arguments options flags cli.parse help argv parameters" },
    .{ .title = "Write functions", .words = "function fn default arguments return args rest" },
    .{ .title = "Group data with classes, structs and enums", .words = "class enum switch object method struct" },
    .{ .title = "Share code between files", .words = "import source module pub library include dot" },
    .{ .title = "Clean up when the script ends", .words = "cleanup trap defer exit finally signal" },
    .{ .title = "Run something in the background and wait for it", .words = "background job jobs wait & kill fg bg parallel" },
    .{ .title = "Choose a random number", .words = "random dice number pick" },
    .{ .title = "Set the exit status", .words = "exit status code return" },
    .{ .title = "Change the prompt and its colors", .words = "prompt PS1 PS2 color colour DKSH_COLORS" },
    .{ .title = "Color the output of `ls`", .words = "color colour ls alias --color function" },
    .{ .title = "Find where the configuration files are", .words = "config configuration dkshrc profile history startup files where" },
};
