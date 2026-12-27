# Advanced scripting with dksh

This guide is for when a script grows past a screen: it takes options, reads
files, calls programs, must clean up after itself, and has to be trusted to run
at 3 a.m. It assumes you have read the first pages of [the language
reference](language.md) and know what `var`, `fn` and `if (...)` look like.

`man dksh-scripting` is this guide laid out as a manual page; it is generated
from this file (`tools/mkmanuals.py`), so edit this file and not the manual.

Every script here was run to make this page. What follows an example is what
dksh printed. Examples that cannot be run unattended say so in their source;
`tests/docs.py` lists them.

If you know Python and not bash: dksh scripts read like C or JavaScript, and
the shell part is the same as everywhere. Comments start with `#`, not `//`.

## How to read this guide

You do not read it in order.

1. Read [The shape of a script](#the-shape-of-a-script) once. It is one complete
   script, run, with every part explained.
2. Then use [Common tasks](#common-tasks) as a cookbook: each entry answers one
   "how do I...?" with a short example and its output, and stands alone. From a
   shell, `help search WORD` finds the entry for a word.
3. When a script misbehaves, read [Failure](#failure-what-stops-a-script) and
   [Patterns and mistakes](#patterns-and-mistakes). They list the messages dksh
   prints and what to change.
4. The other chapters (modules, producers, data formats, jobs, tests, speed)
   you read when the script needs them.

## Contents

1. [The shape of a script](#the-shape-of-a-script)
2. [Common tasks](#common-tasks)
3. [Modules](#modules)
4. [Failure: what stops a script](#failure-what-stops-a-script)
5. [Error classes and cleanup](#error-classes-and-cleanup)
6. [Producers and lazy data](#producers-and-lazy-data)
7. [Records from programs](#records-from-programs)
8. [Data formats](#data-formats)
9. [Running programs](#running-programs)
10. [Signals and traps](#signals-and-traps)
11. [Jobs](#jobs)
12. [Logging and retrying in admin scripts](#logging-and-retrying-in-admin-scripts)
13. [Tests](#tests)
14. [Debugging](#debugging)
15. [Speed and memory](#speed-and-memory)
16. [Portability](#portability)
17. [Patterns and mistakes](#patterns-and-mistakes)

## The shape of a script

A **script** is a file of instructions that dksh carries out from top to bottom,
so that you do not have to type them one at a time.

A larger script has the same parts, in the same order: a first line that names
the interpreter, a comment saying what it does, its options, checks of its
input, the work, and the report. This one counts the levels in some log files.
First the data:

```text file=logs/a.log
2026-12-01 INFO started
2026-12-01 WARN disk 91%
2026-12-01 ERROR db timeout
2026-12-02 INFO started
2026-12-02 ERROR db timeout
```

```text file=logs/b.log
2026-12-03 INFO started
2026-12-03 ERROR cache miss
bad line
```

And the script:

```dksh file=logsum.dksh
#!/usr/bin/env dksh
# logsum [-n N] [--json] DIR: count the levels in the .log files of DIR.

const opts = cli.parse({
	top:  {short: "n", default: 2, type: "int", help: "how many error messages to list"},
	json: {short: "j", default: false, type: "bool", help: "print JSON instead of text"},
}, {about: "Count log levels.", name: "logsum"})

if (len(opts.args) != 1) {
	printErr("logsum: give one directory (see --help)\n")
	exit(2)
}
const dir = opts.args[0]
if (!isDir(dir)) {
	printErr("logsum: ${dir} is not a directory\n")
	exit(2)
}

class Tally {
	var levels = {}
	var errors = {}
	var skipped = 0

	fn add(line) {
		var words = text.split(line, " ")
		if (len(words) < 3) {
			error("not a log line: ${line}")
		}
		var level = words[1]
		var message = text.join(words[2..], " ")
		self.levels[level] = (self.levels[level] orelse 0) + 1
		if (level == "ERROR") {
			self.errors[message] = (self.errors[message] orelse 0) + 1
		}
	}
}

var tally = Tally()
for (logfile in glob(path.join(dir, "*.log"))) {
	for (line in file.lines(logfile)) {
		try {
			tally.add(line)
		} catch (e) {
			tally.skipped += 1
		}
	}
}

if (opts.json) {
	print("${json.stringify({levels: tally.levels, skipped: tally.skipped})}\n")
	exit(0)
}
for (level in sortBy(list.keys(tally.levels))) {
	print("${level:-6} ${tally.levels[level]:3}\n")
}
var messages = sortBy(list.keys(tally.errors))
for (message in messages[0..math.min(opts.top, len(messages))]) {
	print("  ${tally.errors[message]}x ${message}\n")
}
print("skipped ${tally.skipped}\n")
```

```sh run
dksh logsum.dksh logs
```

```output
ERROR    3
INFO     3
WARN     1
  1x cache miss
  2x db timeout
skipped 1
```

Every script that calls `cli.parse` gets `--help` and `-h`, and `--debug` and
`-d`. Your own options cannot use those letters.

```sh run
dksh logsum.dksh --help
echo "status $?"
dksh logsum.dksh --json -n 1 logs
dksh logsum.dksh
echo "status $?"
```

```output
Usage: logsum [options] [args...]

Count log levels.

Options:
  -n, --top NUMBER  how many error messages to list (default: 2)
  -j, --json        print JSON instead of text
  -h, --help        show this help and exit
  -d, --debug       show debug output, if the script has any
status 0
{"levels":{"INFO":3,"WARN":1,"ERROR":3},"skipped":1}
logsum: give one directory (see --help)
status 2
```

Reading the parts that may be new:

- `const` and `var` make a **variable**: a name that holds a value. A `var` can
  be given a new value later; a `const` cannot.
- `cli.parse` reads the words typed after the script's name. It is given two
  things. The first lists the options the script accepts (`top` and `json`).
  The second describes the script: `about` says what it does and `name` is what
  it calls itself in messages. [Take arguments and
  options](#take-arguments-and-options) explains each part.
- `fn` makes a **function**, a named piece of work you can run again. A function
  inside a `class` is called a **method**.
- `for` repeats its block once for each item, and `if` runs its block only when
  the condition in the parentheses is true.
- `try` runs its block, and if something in it goes wrong, the `catch` block
  runs in place of the rest.

Things to copy from it:

- **The first line.** `#!/usr/bin/env dksh` finds dksh on `PATH`. Make the file
  executable with `chmod +x` and run it as `./logsum.dksh`.
- **Check input first,** and exit with status 2 for a usage mistake. The
  [exit status table](shell.md#exit-statuses) lists what dksh uses.
- **Error messages go to standard error** with `printErr`, so a pipe of the
  script's output stays clean.
- **A class holds state** that several functions share. Fields are declared
  with `var`; methods use `self`.
- **A struct holds data.** `struct Point { x: int = 0 }` has typed fields and is
  copied when stored, so a function that changes its argument cannot change the
  caller's value. (This script needs only a class.) Use a struct for a record, a class for something with identity.
- **`try` around one bad item** keeps one bad line from ending the run.
- **`const`** for what never changes: assigning to it is an error (E0006), found
  before anything runs, also by `-n`.

Check a script without running it:

```sh run
dksh -n logsum.dksh && echo "no problems found"
```

```output
no problems found
```

`-n` reports syntax errors, undeclared names and warnings.

## Common tasks

Short answers to "how do I...?", in the order scripts need them. Each task
stands alone, and every example was run. The [language reference](language.md)
has the full rules, and `help NAME` in the shell has a page for every function.
To search by a word, type `help search WORD`: `help search input` finds this
chapter's entry on reading input.

### Read a line of input

`input(prompt)` prints the prompt, waits for a line and gives it back as text,
without the line ending (LF, or CR LF from Windows). It is Python's `input()`.

```dksh file=ask.dksh
var name = input("Name? ")
var age = int(input("Age? "))
print("hello $name, next year you will be ${age + 1}\n")
```

```sh run
printf 'Sam\n30\n' | dksh ask.dksh
```

```output
Name? Age? hello Sam, next year you will be 31
```

What you read is always text: use `int()` for a whole number or `float()` for one with a
fraction. A line
that is not a number is an error (`cannot convert "abc" to int`). When the input
ends (Ctrl-D, or nothing left in a pipe) `input` gives `null`, the value that
means "nothing here". Writing `orelse` and another value after it gives a
default to use instead of `null`:

```dksh file=default.dksh
var name = input("Name? ") orelse "nobody"
print("hello $name\n")
```

```sh run
dksh default.dksh < /dev/null
```

```output
Name? hello nobody
```

An empty answer is `""`, not `null`.

### Read a password

`term.readPassword(prompt)` reads a line without showing it. It needs a
**terminal** (a window or screen that a person types into), so it cannot run
here.

```dksh
var secret = term.readPassword("Password: ")
if (secret == null) {
	printErr("no password given\n")
	exit(1)
}
```

### Make a menu that works everywhere

These functions ask the person questions and show them progress. The names that
start with `ui.` belong to the user interface group.

`ui.menu`, `ui.confirm`, `ui.input`, `ui.progress` and `ui.view` work at every
terminal level: a full-screen list on a terminal, and plain lines (a numbered
list, `question [y/N]`, `name: 40%`) in a pipe, over `ssh` without a terminal
type, or with `NO_COLOR` and `TERM=dumb`. One script serves all of them. With
no input to read they give `null` (or `false`) and say so on standard error.
For a game or a dashboard, see `ui.run` and [the ui toolkit](ui-toolkit.md).

In the next example, the first thing given to `ui.menu` is the list of choices,
and `title` is the line written above them. It gives back the position of the
choice, counted from 0, or `null` when there was no answer.

```dksh
var i = ui.menu(["start", "stop"], {title: "Service"})
if (i == null) {
	exit(1)
}
print("chose ${i}\n")
```

### React to a click

A program that runs full screen can respond to the mouse as well as the
keyboard. `ui.run` runs such a program: you give it your functions, and it calls
them when something happens. Ask for the mouse with a `mouse` function in `ui.run`; it is called with a map
for each press, release, drag and turn of the wheel, and the terminal is told to
stop reporting however the program ends. Cells are counted from 0, like every
rect of `ui`, so `ui.hit` finds what was clicked. Keep keys for everything the
mouse does: the text level, `TERM=dumb` and the Linux console have no mouse, and
the program must still work there.

```dksh skip=needs a terminal
var c = ui.canvas({level: ui.level("")})
ui.layer(c, "main", {x: 2, y: 1, width: 30, height: 3})
var button = {x: 2, y: 2, width: 10, height: 1}
var clicks = ui.clicks()
var count = 0

fn draw(full) {
	ui.put(c, "main", 0, 0, "clicked ${count} times", {bold: true})
	ui.put(c, "main", 0, 1, "[ click me ]", {reverse: true})
}

fn mouse(event) {
	if (event.action == "press" && event.button == "left" && ui.hit(button, event.x, event.y)) {
		count += clicks.feed(event) == 2 ? 10 : 1      # a double click counts ten
	}
}

fn key(name) {
	if (name == " ") {
		count += 1                                   # the keyboard does it too
	}
	if (name == "q" || name == "escape") {
		return "quit"
	}
}

ui.run({canvas: c, draw: draw, key: key, mouse: mouse,
	text: fn() {
		print("use a terminal to click\n")
	}})
```

The parts of `ui.run`'s map: `canvas` is the drawing surface, `draw` puts the
picture on it, `key` is called for each key, `mouse` for each mouse report, and
`text` is what runs when there is no terminal to draw on.

A report is a **map** (a set of named values, written `{name: value}`), so a
click can be tried without a mouse:

```dksh run
var button = {x: 2, y: 1, width: 10, height: 1}
var clicks = ui.clicks()
var press = {type: "mouse", action: "press", button: "left", x: 4, y: 1, mods: []}
print("${ui.hit(button, press.x, press.y)}\n")
print("${clicks.feed(press)} ${clicks.feed(press)}\n")
print("${ui.hit(button, 20, 1)}\n")
```

```output
true
1 2
false
```

`ui.drag()` follows the left button (`start`, `move`, `end`), `ui.rowAt` finds
the item of a list under the pointer, and `ui.run`'s `hover: true` also reports
movement with no button down. See [the ui toolkit](ui-toolkit.md) and
`examples/ui-mouse/mouse.dksh`, a small paint program that also animates.

### Read the lines of a file, or of standard input

**Standard input** is where a program reads from when you give it no file: the
keyboard, or the output of another program sent to it with `|`.

`file.lines(path)` gives the lines of a file as a list. `file.lines()` with no
path reads standard input. `file.read(path)` gives the whole file as one string,
and `readStdin()` all of standard input. The lines come without their ends: a
Windows end, CR LF, is taken off whole, so writing the lines back with `"\n"`
changes such a file to Unix line ends.

```dksh file=lines.dksh
file.write("fruit.txt", "apple\nbanana\ncherry\n")
for (line in file.lines("fruit.txt")) {
	print("got $line\n")
}
print("${len(file.lines("fruit.txt"))} lines\n")
for (line in file.lines()) {
	print("from stdin: $line\n")
}
```

```sh run
printf 'one\ntwo\n' | dksh lines.dksh
```

```output
got apple
got banana
got cherry
3 lines
from stdin: one
from stdin: two
```

`file.write(path, text)` replaces a file and `file.append(path, text)` adds to
it. Both raise an error you can catch if the file cannot be written.

### Print and format output

`print` writes what you give it in the parentheses, with a space between the
values. It does not end the line: write `\n` (the new line character) where you
want the line to end. Inside a string, `$name` and `${expression}` put a value in place. A format
after a colon, `${value:format}`, sets how it looks.

```dksh run
var name = "Sam"
var price = 3.14159
var n = 42
print("hi $name, next year ${n + 1}\n")
print("price: ${price:.2f}\n")        # 2 decimals
print("[${n:5}] [${n:05}]\n")         # width 5, then zero-padded
print("[${name:-8}] [${name:8}]\n")   # left aligned, right aligned
print("${255:x} ${255:X} ${5:b}\n")   # hex, HEX, binary
print("${'single quotes keep $name as it is'}\n")
```

```output
hi Sam, next year 43
price: 3.14
[   42] [00042]
[Sam     ] [     Sam]
ff FF 101
single quotes keep $name as it is
```

The format letters are the ones `printf` uses in C: `d` whole number, `f` decimal
(`.2f` for two places), `s` text, `x` hex, `b` binary, `e` scientific. A `-`
before the width aligns left.

Because `print` adds no new line, a progress line is just `print(".")`.
`printErr(...)` writes to **standard error**, a second output meant for
messages, so it stays out of a pipe:

```dksh run
print("working")
print(".")
print(".\n")
printErr("this goes to standard error\n")
```

```output
working..
this goes to standard error
```

### Test whether a path exists, and what it is

A **path** is the name of a file or directory (a folder), such as
`site/index.html`. A **link** is a name that points to another path.
`exists`, `isFile`, `isDir` and `isLink` take a path and answer yes or no. They
go in an `if` with parentheses:

```dksh run
file.write("note.txt", "hi\n")
mkdir -p folder
ln -s note.txt shortcut
ln -s nowhere broken

for (p in ["note.txt", "folder", "shortcut", "broken", "missing"]) {
	if (isLink(p)) {
		print("$p: a link\n")
	} else if (isDir(p)) {
		print("$p: a directory\n")
	} else if (isFile(p)) {
		print("$p: a file\n")
	} else {
		print("$p: not there\n")
	}
}
```

```output
note.txt: a file
folder: a directory
shortcut: a link
broken: a link
missing: not there
```

`isFile`, `isDir` and `exists` follow links, so a link to a file is a file and
a broken link does not exist. Ask `isLink` first if the difference matters.
`path.type(p)` looks at the path itself, so it says `"link"` for both links, and
gives `null` when there is nothing. It tells apart everything a `switch` needs:

```dksh run
for (p in ["note.txt", "folder", "shortcut", "broken", "missing", "/dev/null"]) {
	var what = switch (path.type(p)) {
		"file" => "a file",
		"dir" => "a directory",
		"link" => "a link",
		"blockDevice", "charDevice" => "a device",
		"pipe", "socket" => "a pipe or socket",
		else => "not there",
	}
	print("$p: $what\n")
}
```

```output
note.txt: a file
folder: a directory
shortcut: a link
broken: a link
missing: not there
/dev/null: a device
```

The types are `"file"`, `"dir"`, `"link"`, `"blockDevice"`, `"charDevice"`,
`"pipe"` and `"socket"`.

### Make, copy, move, remove and list files

Five functions do the daily file jobs and give you values instead of text to
parse. Their errors can be caught like any other. The program is still the
right tool for a whole tree (`cp -r`, `rm -r`).

```dksh run
file.mkdir("site/css")                      # like mkdir -p; fine if it is there
file.write("site/index.html", "<p>hi</p>\n")
file.copy("site/index.html", "site/backup.html")
file.move("site/backup.html", "site/css")   # into a directory, keeping the name
for (name in file.list("site")) {
	print("${name}\n")
}
print("${file.list("site/css")}\n")
file.remove("site/css/backup.html")
file.remove("site/css")                     # an empty directory may go
print("${file.list("site")}\n")

try {
	file.remove("site")                     # not empty: refused
} catch (e) {
	print("refused: ${e.message}\n")
}
```

```output
css
index.html
["backup.html"]
["index.html"]
refused: file.remove: cannot remove site: Directory not empty
```

`file.list` gives sorted names (hidden ones too), never `.` or `..`.
`file.walk(dir)` gives every path below a directory, at any depth, in order, a
folder before what it holds. `file.walk("site", {type: "file", depth: 2})` keeps
the files of the top two levels, and `hidden: false` leaves out names that start
with a dot. It never follows a link, and it only lists: nothing is changed.
`file.copy` and `file.move` replace a file already at the new name, so check
with `exists` first when that would hurt. Nothing here that changes
files ever goes into a directory (`file.walk` only lists): that is what stops a
typo from deleting a tree. `file.copy` will not
write through a link that points at nothing.

`file.walk` gives an array of strings, so `len`, `for` and the `list.*`
functions work on it. Each string is the directory you passed, a `/`, and the
path below it (`"logs/apt/history.log"`); `file.walk(".")` leaves off the `./`.
Without `type` it lists folders as well as files. Keep the root off a path with
`text.trimPrefix` when you want the part below it.

```dksh run
file.mkdir("logs/apt")
file.write("logs/syslog", "a\n")
file.write("logs/apt/history.log", "b\n")
var all = file.walk("logs")
print("${type(all)}, ${len(all)} paths\n")
for (p in file.walk("logs", {type: "file"})) {
	print("${p}\n")
}
print("${file.walk("logs", {type: "file", depth: 1})}\n")
```

```output
array, 3 paths
logs/apt/history.log
logs/syslog
["logs/syslog"]
```

`file.chmod("run.sh", 0o755)` sets permission bits (the number is written in
octal), `file.chown(p, uid, gid)` sets the owner (`null` leaves one as it is),
`file.symlink("real.txt", "alias.txt")` makes a symbolic link and
`file.readLink("alias.txt")` says where it points, and `file.touch(p)` makes an
empty file or sets the time of one that is there (`file.touch(p, 86400)` sets
it to a moment you give).

```dksh run
file.write("notes.cfg", "hello\n")
file.append("notes.cfg", "world\n")                 # added at the end; the file is made if it is not there
print("${file.read("notes.cfg")}")
print("[${file.readAt("notes.cfg", 6, 5)}] [${file.readAt("notes.cfg", 100, 5)}]\n")   # start, then length; past the end is ""
file.chmod("notes.cfg", 0o640)
print("${$(stat -c %a notes.cfg)}\n")
file.symlink("notes.cfg", "notes.lnk")             # the target, then the link to make
print("${file.readLink("notes.lnk")} ${isLink("notes.lnk")}\n")
try {
	file.readLink("notes.cfg")                       # not a link
} catch (e) {
	print("${e.message}\n")
}
file.touch("blank.cfg")                              # an empty file, or a new time for one that is there
file.touch("notes.cfg", 86400)                       # seconds since 1970
print("${isFile("blank.cfg")} ${$(stat -c %Y notes.cfg)}\n")
```

```output
hello
world
[world] []
640
notes.cfg true
file.readLink: cannot read notes.cfg: Invalid argument
true 86400
```

The ones that change something (`append`, `chmod`, `symlink`, `touch`) return
`null`. Every one raises an error that names the file when it fails (a missing
directory, a name already taken for `file.symlink`).
`file.chown` needs the right to change the owner, so it is not shown here:
`file.chown(p, null, null)` changes nothing and is a safe way to test a call.

### Run a command and use its output

A **command** runs a program. `$(command)` runs it and gives what it printed,
without the last newline. `capture(command)` gives a **record** (named values,
like a map) with `out` (what it printed), `err` (its error messages) and
`status`, and never raises an error for a failed command:

```dksh run
var today = $(echo 2026-12-09)
print("today is $today\n")

var r = capture(sh -c 'echo out; echo oops 1>&2; exit 3')
print("status ${r.status}\n")
print("out: ${r.out}\n")
print("err: ${r.err}\n")
```

```output
today is 2026-12-09
status 3
out: out
err: oops
```

`status(command)` gives only the exit status, as a number: `status(test -d /tmp)`
is 0. The **exit status** is the number a program leaves behind when it ends: 0
for success and anything else for failure. A script chooses its own with
`exit`, as in `exit(3)`.

### Handle a command that fails or is missing

By default a failed command stops the script, with a message that names the
command and its status. A command that is not found fails the same way (with
status 127). You decide what happens with the failure. In each case below the
script goes on:

```dksh run
# 1. || runs the right side when the left one fails
false || echo "false failed"
nosuchprogram 2>/dev/null || echo "no such program"

# 2. an if tests the command: no parentheses around a command
if grep -q needle /dev/null {
	echo "found"
} else {
	echo "not found"
}

# 3. try and catch give you the details
try {
	sh -c 'exit 4'
} catch (e: CommandError) {
	print("status ${e.status}\n")
}

# 4. calls work after || too
false || print("handled with a call\n")
```

```output
false failed
no such program
not found
status 4
handled with a call
```

`set +e` turns the stop off for the rest of the script, so that failures are
ignored unless you test them. `set -e` turns it back on. Leave it on in scripts
that change things: carrying on after a failed `cd` is how files get deleted
from the wrong place.

```dksh run
set +e
false
echo "still running"
set -e
```

```output
still running
```

[Failure: what stops a script](#failure-what-stops-a-script) has the whole rule.

### Get a value out of a subshell

A **block** is the lines between `{` and `}`. A **subshell** is a copy of the
shell that runs a block and then goes away, so what the block changes is gone
with it. `subshell` before a block does this. A `cd` or a change to a
variable stays inside. The block can hand a value back with `return`:

```dksh run
var before = cwd()
var count = subshell {
	cd /usr
	return len(glob("*"))
}
print("${count > 0} ${cwd() == before}\n")
```

```output
true true
```

Numbers, text, lists, maps and dates can come back. A function or an object
cannot, and says so.

### Set environment variables

The **environment** is a set of named texts that every program you start gets a
copy of, such as `HOME` (your home directory). `env.NAME` reads and sets one. Setting it to `null` removes it. `NAME=value command` sets it for one
command only.

```dksh run
env.GREETING = "hello"
sh -c 'echo $GREETING'
GREETING=once sh -c 'echo $GREETING'
sh -c 'echo $GREETING'
env.GREETING = null
print("${env.GREETING}\n")
print("${env.HOME != null}\n")
```

```output
hello
once
hello
null
true
```

### Loop over things

A **loop** runs a block more than once. `for` runs it once for each item of a
list or a range (`0..3` is the numbers from 0 up to 3). `while` runs it as long
as its condition is true. In `list.keys(ages)`, `list.keys` gives the names in
a map.

```dksh run
for (i in 0..3) {                  # 0 1 2: the end is not included
	print("${i}\n")
}
for (word in ["a", "b"]) {
	print("${word}\n")
}
var ages = {ann: 31, bob: 27}
for (name in list.keys(ages)) {
	print("${name} ${ages[name]}\n")
}
var n = 3
while (n > 0) {
	print("$n ")
	n = n - 1
}
print("liftoff\n")
```

```output
0
1
2
a
b
ann 31
bob 27
3 2 1 liftoff
```

`glob(pattern)` lists the files that match, as a list you can loop over. In the
pattern, `*` stands for any run of characters:

```dksh run
touch one.log two.log three.txt
for (f in glob("*.log")) {
	print("${f}\n")
}
print("${len(glob("*.txt"))}\n")
```

```output
one.log
two.log
3
```

`break` and `continue` work in any loop; they are an error outside one.

### Work with text

A piece of text is called a **string**. The functions that start with `text.`
take the string first: `text.trim` removes the spaces at both ends,
`text.split(s, ",")` cuts `s` into a list at each comma, `text.join` puts a
list back together, and `text.replace(s, old, new)` swaps one piece for
another.

```dksh run
var line = "  alpha, beta ,gamma  "
var parts = text.split(text.trim(line), ",")
print("${parts}\n")
print("${text.join(map(parts, p => text.trim(p)), "|")}\n")
print("${text.upper("abc")} ${text.lower("ABC")} ${len("héllo")}\n")
print("${text.replace("a-b-c", "-", "+")}\n")
print("${"st" in "haystack"} ${text.startsWith("haystack", "hay")} ${text.endsWith("haystack", "ack")}\n")
print("${"haystack"[3..6]}\n")
print("${list.indexOf("haystack", "st")}\n")
```

```output
["alpha", " beta ", "gamma"]
alpha|beta|gamma
ABC abc 5
a+b+c
true true true
sta
3
```

`len` counts characters, not bytes. A text is addressed by position with a slice: `text[start..end]`, where the
end is not included, and `"st" in text` asks whether it holds a piece.

A **regular expression** is a pattern that describes text, such as "one or more
digits" (`[0-9]+`). `regex(...)` builds one, and `=~` tests a string against a
pattern:

```dksh run
var entry = "2026-12-09 ERROR db timeout after 30s"
var m = regex("(\\d+)s").match(entry)
print("${m != null}\n")
print("${entry =~ "ERROR"}\n")
print("${regex("[0-9]+").replace(entry, "N")}\n")
print("${regex(" +").split("a  b   c")}\n")
```

```output
true
true
N-N-N ERROR db timeout after Ns
["a", "b", "c"]
```

The regex engine has no backreferences or lookaround, and cannot run for
exponential time on any input.

### Save text as ASCII

**ASCII** is the small set of characters every computer agrees on: English
letters, digits and common punctuation. `text.toAscii(s)` writes readable
ASCII: accents lose their marks, and the
punctuation and signs people paste into a text have plain forms. `isAscii`
asks first, and `nonAscii` says where the first other character is.

```dksh run
var title = "Café — “naïve” €5 ½ ß"
print("${text.toAscii(title)}\n")
print("${text.isAscii(title)} ${text.isAscii(text.toAscii(title))}\n")
var at = text.nonAscii(title)
print("first non-ASCII character: line ${at.line} column ${at.column} is ${at.char}\n")
print("${text.toAscii("日本 😀")} ${text.toAscii("日本 😀", {replacement: "_"})} ${text.toAscii("é1日2", {mode: "drop"})}\n")
```

```output
Cafe -- "naive" EUR5 1/2 ss
false true
first non-ASCII character: line 1 column 4 is é
?? ? __ _ 12
```

Control characters such as new lines are kept, and text that is already ASCII
comes back unchanged.

The second thing you may give `text.toAscii` is a map of settings. `mode` says
what to do with other characters. The default mode, `"translit"`, is for reading: some of the text is lost.
`{mode: "escape"}` loses nothing. A character becomes `\u{e9}`, and `fromAscii`
reads it back, so a file in this form can be restored exactly. `"drop"`
removes what is not ASCII, and `"strict"` is an error that names the
character, its line and its column.

```dksh run
var msg = "Zoë wrote: C:\\temp \u{2014} “ok”"
var safe = text.toAscii(msg, {mode: "escape"})
print("${safe}\n")
print("${text.isAscii(safe)} ${text.fromAscii(safe) == msg}\n")
```

```output
Zo\u{eb} wrote: C:\\temp \u{2014} \u{201c}ok\u{201d}
true true
```

To save a file, convert the text first. For the output of a program, each
line goes through `map`:

```dksh
file.write("notes-ascii.txt", text.toAscii(file.read("notes.txt")))
var lines = @(cat notes.txt)       # the lines of a program's output
var clean = map(lines, text.toAscii)
```

`fromAscii` also reads HTML entities when asked (`{form: "html"}`, or `"both"`),
and `{unknown: "keep"}` leaves text it does not understand as it is, such as a
Windows path in a file that has no escapes.

### Work with numbers

```dksh run
print("${int("42") + 1} ${float("2.5") * 2} ${7 / 2} ${7 % 2}\n")
print("${0xff} ${0o17} ${0b101} ${1_000_000}\n")
print("${math.hex(255)} ${math.oct(8)} ${math.bin(5)}\n")
print("${int("ff", 16)} ${math.floor(2.7)} ${math.ceil(2.1)} ${math.round(2.5)}\n")
print("${math.min(3, 1, 2)} ${math.max(3, 1, 2)} ${math.abs(-4)}\n")
print("${5 & 3} ${5 | 3} ${5 ^ 3} ${1 << 4} ${256 >> 2}\n")
```

```output
43 5.0 3 1
255 15 5 1000000
0xff 0o10 0b101
255 2 3 3
1 3 4
1 7 6 16 64
```

Whole numbers divide to whole numbers (`7 / 2` is 3); use `7 / 2.0` for 3.5.
`&`, `^` and `|` have the same precedence and go left to right, as in Zig:
use parentheses when you mix them with anything else.

### Read and write data files

A **data format** is an agreed way to write lists and maps in a file so that
other programs can read them: JSON, TOML and YAML are three. Each has the same
four functions. To read, `parse` takes a string and `load` takes a file. To
write, `stringify` gives text and `save(path, value)` writes a file.

```dksh run
var config = {name: "web", ports: [80, 443], debug: false}

json.save("config.json", config)
print("${file.read("config.json")}\n")

var back = json.load("config.json")
print("${back.ports[1]}\n")

toml.save("config.toml", config)
print("${file.read("config.toml")}\n")
print("${toml.load("config.toml").name}\n")

yaml.save("config.yaml", config)
print("${file.read("config.yaml")}\n")
```

```output
{
  "name": "web",
  "ports": [
    80,
    443
  ],
  "debug": false
}

443
name = "web"
ports = [80, 443]
debug = false

web
name: web
ports:
  - 80
  - 443
debug: false
```

`save` on a TOML or YAML file that exists changes the values and keeps its
comments. XML has `xml.parse` and `xml.load`, giving a tree of records with
`tag`, `attrs` and `content`. `plist.parse` and `plist.load` read macOS property lists, in
XML or binary form. CSV, TSV and zsv rows come in as records through
`from`:

```dksh file=people.csv
name,age,city
Ann,31,Oslo
Bob,27,Rome
Cy,45,Oslo
```

```dksh file=people.zsv
name~str~0~zsv,age~u8,city~str
Ann,31,Oslo
Bob,27,Rome
Cy,45,Oslo
```

CSV is a table written as text: one row on each line, with commas between the
cells, and the column names on the first line. `|>` passes values from one step
to the next: here `from("csv")` turns the lines into records, `where` keeps the
ones that pass a test, `get` takes one field, and `to("json")` writes JSON.

```dksh run
var people = $(cat people.csv |> from("csv"))
print("${people |> where(.age > 30) |> get(.name) |> to("json")}\n")
```

```output
["Ann","Cy"]
```

`from("csv")` and `from("tsv")` read a field that looks like a number or a
boolean as one: `31` is an integer, `4.5` a float, `true` and `false` (in any
case) are booleans, so `.age > 30` compares numbers. Everything else stays
text: an empty field, `007` (a leading zero marks an identifier, not a number),
`+5`, `1e999`, a number too large for an integer, and any field that was
written in quotes. To keep every value as text, as a spreadsheet export of
codes might need, write `from("csv", {types: false})`. A zsv file has the types
in its header instead, so numbers come back as numbers whatever they look like.
`zsv.stringify` chooses the types from the values:

```dksh run
var rows = [{name: "Ann", age: 31}, {name: "Bob", age: 27}]
file.write("ages.zsv", zsv.stringify(rows))
print("${file.read("ages.zsv")}\n")
print("${$(cat ages.zsv |> from("zsv") |> where(.age > 30) |> get(.name) |> to("json"))}\n")
```

```output
name~str~0~zsv,age~u8
Ann,31
Bob,27

["Ann"]
```

[Data formats](#data-formats) has more, including the zsv column types.

### Read system files and ask about the system

Files such as `/etc/os-release` hold `KEY=value` lines, and units and `.conf`
files are INI. `envfile` and `ini` read them into maps, and `table` reads the
columns that `ps` and `df` print. Each has a `parse` function that works on
text, so a script can be tried on a sample, and `envfile` and `ini` also `load`
a file. Every value is a string, unless you ask `table.parse` for
`{types: true}`. In the example, `duplicates: "list"` tells `ini.load` to keep
every value of a name that appears twice.

```text file=unit.service
[Unit]
Description=A thing
After=network.target

[Service]
ExecStart=/bin/a
ExecStart=/bin/b
```

```dksh run
var unit = ini.load("unit.service", {duplicates: "list"})
print("${unit.Unit.Description[0]}\n")
print("${len(unit.Service.ExecStart)} commands\n")

var env = envfile.parse("NAME=\"My OS\"\nID=myos # the short name\n")
print("${env.NAME} ${env.ID}\n")

var rows = table.parse("USER  PID COMMAND\nroot    1 /sbin/init splash\nme    204 vim a.txt\n", {types: true})
for (r in rows) {
	print("${r.PID + 1} ${r.COMMAND}\n")
}
```

```output
A thing
2 commands
My OS myos
2 /sbin/init splash
205 vim a.txt
```

For facts that are not in a file you write, ask `sys`: `sys.os()` for the
system (switch on its `id`, such as `"ubuntu"`, and show `name` to people),
`sys.which("curl")` for whether a program is installed (a path, or `null`),
`sys.memory()`, `sys.cpuCount()`, `sys.mounts()` and `path.stat(p)` for a
file's owner, permissions and times. They read the system when called, and they
are Linux facts.

### Sort, filter and group records

After `|>`, each line or record goes through **stages**: steps that each do one
thing to the items and pass them on. A leading dot names a field of the current
item, so `.age` is "this record's age". `r => r.city == "Oslo"` is a short
function: it takes a record, called `r`, and answers whether its city is Oslo.

```dksh run
var people = $(cat people.csv |> from("csv"))
print("${people |> where(r => r.city == "Oslo") |> count}\n")
print("${people |> sortBy(.name) |> last(1) |> get(.name) |> to("json")}\n")
print("${people |> groupBy(.city) |> select(.key, .count) |> to("json")}\n")
print("${people |> select(.name, .age) |> first(2) |> to("json")}\n")
```

```output
2
["Cy"]
[{"key":"Oslo","count":2},{"key":"Rome","count":1}]
[{"name":"Ann","age":31},{"name":"Bob","age":27}]
```

Numbers sort as numbers. With `{types: false}` the values are text and
`sortBy(.age)` sorts the digits as characters ("100" before "27").

```dksh run
var people = $(cat people.zsv |> from("zsv"))
print("${people |> where(.age > 30) |> sortBy(.age) |> get(.name) |> to("json")}\n")
print("${people |> reduce((sum, r) => sum + r.age, 0)}\n")
```

```output
["Ann","Cy"]
103
```

`help stages` lists all the stages. A program shows records when it has a
description file, as the [Records from programs](#records-from-programs) chapter
explains: `ls |> where(.size > 1024)`, `ip link |> where(.operstate == "UP")`.

### Work with dates and times

```dksh run
env.TZ = "UTC0"                                  # times in UTC for this example
print("${time.format("%Y-%m-%d %H:%M", time.at(0))}\n") # seconds since 1970
var later = time.parse("2026-12-09 10:30:00")
print("${later.year} ${later.month} ${later.day} ${later.weekday}\n")
print("${time.format("%A %d %B %Y", later)}\n")
print("${time.now().unix > 1700000000}\n")
```

```output
1970-01-01 00:00
2026 12 9 Wednesday
Wednesday 09 December 2026
true
```

`time.format(format, when)` takes the format first and the moment second (the
moment defaults to now). In the format, `%Y` is the year, `%m` the month, `%d`
the day, `%H` the hour and `%M` the minute. `time.parse(text)` reads a date, a
time or both.

### Time how long something takes

`time.measure` is given a function, runs it, and gives back the seconds it
took. `fn() { ... }` is a function with no name, written where it is needed.

```dksh run
var secs = time.measure(fn() {
	sleep(0.2)
})
print("${secs >= 0.2} ${secs < 1.0}\n")
```

```output
true true
```

`sleep(seconds)` waits, and accepts fractions. A **datetime** is a value that
holds a moment, such as the one `time.now()` gives. Subtracting one datetime
from another gives the seconds between them as a float (a number with a
fraction).

### Take arguments and options

The words typed after a script's name are its **arguments**: in
`dksh greet.dksh --times 2 Ann`, they are `--times`, `2` and `Ann`. One that
starts with a dash is an **option**, which changes how the script behaves.

`cli.parse` reads them for you. You list each option your script accepts, with
`default` (the value when it is not typed), `short` (a short name of one or two characters) and
`help` (a line explaining it). It gives back a value, here `opts`: each option
is in it under its own name, and everything else is in `opts.args`. Anyone
running the script can type `--help` to see the options. `help cli.parse`, and
"Script arguments" in the language manual, explain every part: switches that
count (`type: "count"`, so `-vvv` gives 3), `--no-NAME` to turn a switch off,
values read from an environment variable (`env: "APP_DIR"`), words typed
`name=value` as `dd` takes them (`named: true`), and subcommands such as
`tool add FILE` (`commands`).

Save this as `greet.dksh`, then run it as shown below:

```dksh file=greet.dksh
#!/usr/bin/env dksh
# greet [--shout] [--times N] NAME...
const opts = cli.parse({
	shout: {short: "s", default: false, type: "bool", help: "use capital letters"},
	times: {short: "t", default: 1, type: "int", help: "how many times"},
}, {about: "Say hello.", name: "greet"})

if (len(opts.args) == 0) {
	printErr("greet: give at least one name (see --help)\n")
	exit(2)
}
for (name in opts.args) {
	for (i in 0..opts.times) {
		var line = "hello $name"
		print("${opts.shout ? text.upper(line) : line}\n")
	}
}
```

```sh run
dksh greet.dksh --shout --times 2 Ann Bob
dksh greet.dksh --help
```

```output
HELLO ANN
HELLO ANN
HELLO BOB
HELLO BOB
Usage: greet [options] [args...]

Say hello.

Options:
  -s, --shout         use capital letters
  -t, --times NUMBER  how many times (default: 1)
  -h, --help          show this help and exit
  -d, --debug         show debug output, if the script has any
```

### Write functions

A function is a piece of work with a name, so you write it once and use it many
times. The names in its parentheses are its **parameters**: they receive the
values you give when you use it. A parameter can have a default
(`greeting = "hello"`), and `...numbers` collects all the remaining values into
a list. A function gives a value back with `return`.

```dksh run
fn greet(name, greeting = "hello") {
	return "$greeting, $name"
}
fn total(...numbers) {
	var sum = 0
	for (n in numbers) {
		sum = sum + n
	}
	return sum
}
print("${greet("Ann")}\n")
print("${greet("Bob", "welcome")}\n")
print("${total(1, 2, 3)} ${total()}\n")
var double = x => x * 2
print("${map([1, 2, 3], double)}\n")
```

```output
hello, Ann
welcome, Bob
6 0
[2, 4, 6]
```

An arrow function `x => expression` is a short function with one expression.
With braces, `x => { return ... }`, it holds statements, and a block gives a
value only through `return`.

### Group data with classes, structs and enums

These three keep related things together. A **class** describes an object that
holds data (its fields) and functions that work on it (its methods); an object
is one thing that every holder shares. A `struct` is a value that is copied,
with typed fields (see "Structs" in the language guide). An **enum** is a value
that can only be one of the names you list. Inside a method, `self` is the
object it was called on. `switch` picks an answer by the value, and `.debug` is
short for `Level.debug`.

```dksh run
enum Level { debug, info, error }

class Counter {
	var count = 0
	fn add(n = 1) {
		self.count = self.count + n
	}
}

var c = Counter()
c.add()
c.add(5)
print("${c.count}\n")

var level = Level.info
var how = switch (level) {
	.debug => "chatty",
	.info => "normal",
	.error => "quiet",
}
print("${how}\n")
```

```output
6
normal
```

### Share code between files

`import "./file.dksh" as name` loads a file as a **module** (a file of code for
other files to use) that shows its `pub` (public) names. `source file` runs a file in the current scope, so its functions and
variables become yours.

```dksh file=tools.dksh
pub fn shout(s) {
	return text.upper(s) + "!"
}
fn hidden() {
	return 1
}
var visible_after_source = "from tools"
```

```dksh run
import "./tools.dksh" as tools
print("${tools.shout("hello")}\n")

source tools.dksh
print("${visible_after_source}\n")
```

```output
HELLO!
from tools
```

A relative path is read from the folder you run the script in. Use
`sys.scriptDir()` to find files that sit next to the script:
`import "${sys.scriptDir()}/tools.dksh" as tools`.

### Clean up when the script ends

Cleaning up means undoing what a script set up, such as removing a temporary
file. `defer` runs a command when the block ends, however it ends. A **signal**
is a short message sent to a running program, usually asking it to stop.
`trap(name, function)` runs the function when that signal arrives; the name
`"EXIT"` means "when the script ends".

```dksh run
trap("EXIT", fn(sig) {
	echo "bye"
})
fn work() {
	defer echo "cleaning up"
	echo "working"
}
work()
echo "done"
```

```output
working
cleaning up
done
bye
```

### Run something in the background and wait for it

A command with `&` after it runs **in the background**: the script goes on
without waiting for it. Such a running command is a **job**.

```dksh run
sleep 0.2 &
echo "started"
jobs |> count
wait
echo "finished"
```

```output
started
1
finished
```

`wait` waits for every background job. `kill %1` ends job 1. `fg` and `bg`
bring a stopped job to the front or let it run behind.

### Choose a random number

`math.random(a, b)` gives a whole number from `a` up to, but not including,
`b`. `list.shuffle(items)` gives a new list in random order,
`list.sample(items, 3)` three different items, and `sys.uuid()` a random
identifier such as `3f2b8c1e-9d4a-4f6b-8a1c-5e7d2b9f0a34`. `math.seed(n)` makes
`math.random`, `list.shuffle` and `list.sample` repeat, which helps in tests;
`sys.uuid()` and `bytes.random(n)` never repeat.

```dksh run
var roll = math.random(1, 7)        # 1 to 6: the end is not included
print("${roll >= 1 && roll <= 6}\n")
var pick = ["red", "green", "blue"][math.random(0, 3)]
print("${len(pick) > 0}\n")
```

```output
true
true
```

Random results change on every run, so the example below prints what is always
true of them: `shuffle` returns a new list and leaves the old one alone, `sample`
gives different items, the same seed gives the same order, a UUID is 36
characters with four dashes, and `bytes.random(8)` is 8 bytes (16 hex digits).

```dksh run
var cards = [1, 2, 3, 4, 5]
var mixed = list.shuffle(cards)
print("${cards} ${list.sort(mixed)}\n")           # cards is unchanged; mixed holds the same items
var three = list.sample(cards, 3)
print("${len(three)} ${len(list.unique(three))}\n")   # 3 items, all different
math.seed(7)
var first = list.shuffle(cards)
math.seed(7)
print("${first == list.shuffle(cards)}\n")        # the same seed repeats the order
var id = sys.uuid()
print("${len(id)} ${id != sys.uuid()} ${text.count(id, "-")}\n")
var salt = bytes.random(8)
print("${bytes.len(salt)} ${len(bytes.hex(salt))}\n")
```

```output
[1, 2, 3, 4, 5] [1, 2, 3, 4, 5]
3 3
true
36 true 4
8 16
```

### Set the exit status

`exit(n)` ends the script with status `n`. The status of the last command is
the script's status when it ends without `exit`. Use 0 for success, 1 for a
failure, 2 for a mistake in how the script was called.

```dksh run status=3
echo "about to stop"
exit(3)
```

```output
about to stop
```

### Change the prompt and its colors

Put these in `~/.config/dksh/dkshrc.dksh`. The **prompt** is the text the shell shows when it waits for a command. `PS1`
holds it, and takes the escapes bash users know: `\u` is the user, `\h` the
computer, `\w` the directory. Single quotes keep the backslashes:

```dksh
env.PS1 = '\[\e[1;36m\]\u@\h\[\e[0m\] \w \$ '
```

That makes `dakota@host` bold cyan. `\[ ... \]` marks the color codes, so the
cursor stays in the right place. For a prompt you compute, define `fn prompt()`
and return the text. Whichever of `PS1` and `prompt()` you set last wins, so
yours always beats the system's. [The shell guide](shell.md#the-prompt) lists
every escape.

`DKSH_COLORS` changes the colors of what you type and of messages. A value that
starts with `+` adds to the colors already set instead of replacing them:

```dksh
env.DKSH_COLORS = "+command=33:string=36"
```

### Color the output of `ls`

An **alias** is a short name for a longer command. dksh has no aliases; a
function does the same. The `dkshrc.dksh` that dksh
installs already colors GNU `ls`. To do it yourself:

```dksh
fn ls(...rest) {
	command ls --color=auto @rest
}
```

`command ls` runs the program itself, not your function. A function named `ls`
also stops the table that a program with a description file shows at the
prompt, so the installed file defines it only when `ls` gives no records.

### Find where the configuration files are

| What | Where |
|---|---|
| your startup file | `~/.config/dksh/dkshrc.dksh` (login shells also read `profile.dksh`) |
| the system's | `/etc/dksh/dkshrc.dksh`, then every `*.dksh` in `/etc/dksh/dkshrc.d/` |
| history | `~/.local/state/dksh/history` |
| your libraries | `~/.local/share/dksh/lib` |
| your description files | `~/.local/share/structured/NAME.json` |

A **description file** tells dksh how to get records from a program; see
[Records from programs](#records-from-programs).

The system files come first and are the baseline; yours come after and win.
[The shell guide](shell.md#system-baseline-your-tuning) has the details.

## Modules

A **module** is a file of code that other files use. Put code you use twice in a
file of its own and `import` it. A module shows only what it marks `pub`
(public); everything else is private to the file.

In `import "lib/log" as applog`, the text in quotes says which file, and the
name after `as` is what your script calls it: `applog.log(...)` is the `log`
function of that file.

```dksh file=lib/log.dksh
# lib/log.dksh: a small logger.
const names = {debug: 0, info: 1, warn: 2}
var threshold = 1

pub fn setLevel(name) {
	threshold = names[name]
}

pub fn log(level, message) {
	if (names[level] >= threshold) {
		printErr("[${level}] ${message}\n")
	}
}

pub class Timer {
	var started = null
	fn init() {
		self.started = time.now()
	}
	fn seconds() {
		return time.now() - self.started
	}
}
```

```dksh run
import "lib/log" as applog

applog.log("debug", "hidden: the level is info")
applog.log("info", "shown")
applog.setLevel("debug")
applog.log("debug", "shown now")

var t = applog.Timer()
print("${t.seconds() >= 0.0}\n")
```

```output
[info] shown
[debug] shown now
true
```

A path with a `/` is looked up from the importing file's folder. A module runs
once, however many files import it, and nobody outside can change its
variables, only call its `pub` functions. Asking for a private name is an error:

```dksh run status=1
import "lib/log" as applog
print("${applog.names}\n")
```

```output
error: `names` is not `pub` in module applog
 --> _example.dksh:2:10
  |
2 | print("${applog.names}\n")
  |          ^^^^^^^^^^^^
```

A module has a method called `init` in the class above: `init` runs when an
object is made, to set up its fields.

A bare name (`import "util" as u`) is searched in `$XDG_DATA_HOME/dksh/lib`
(default `~/.local/share/dksh/lib`), then `/usr/local/share/dksh/lib`, then
`/usr/share/dksh/lib`. That is where to install a library for every script of
a user or a machine. The file may be `util`, `util.dksh` or `util/main.dksh`.

```dksh file=data/dksh/lib/util.dksh
pub fn shout(s) {
	return text.upper(s) + "!"
}
```

```dksh run
import "util" as u
print("${u.shout("hello")}\n")
```

```output
HELLO!
```

`sys.scriptDir()` is the folder of the file the call is written in, which is
how a script finds the files that ship next to it:

```dksh
const here = sys.scriptDir()
const template = path.join(here, "templates", "report.txt")
```

Keep modules free of work at the top level except declarations. A module that
prints or runs commands when imported surprises whoever imports it.

## Failure: what stops a script

This is the part to get right. A command **fails** when its exit status is not 0.
An **error** is dksh's word for something that went wrong; if nothing handles
it, the script stops. The **call stack** is the list of functions that were
running at that moment. In a script:

- **A command that fails stops the script**, with its call stack, unless you
  handle it. That includes a command that cannot be found.
- **A mistake in the code** (`error()`, a type error, an index out of range)
  stops the script, wherever it happens.
- **A command whose failure you look at** does not stop it. You look at it by
  using it as a condition, or with `||`, `&&`, `!`, `status()` or `capture()`.

The default is on purpose. A script that carries on after a failed `cd` or
`mkdir` does the next thing in the wrong place.

```dksh run status=1
echo "before"
false
echo "never printed"
```

```output
before
error: command failed with status 1: false
 --> _example.dksh:2:1
  |
2 | false
  | ^^^^^
```

The five ways to look at a failure:

```dksh run
# 1. as a condition (grep -q looks for the word and prints nothing)
if grep -q needle /etc/hostname {
	print("found\n")
} else {
	print("not found\n")
}

# 2. with || and &&
test -d /nowhere || echo "no such folder"
test -d / && echo "a folder"

# 3. negated
if ! test -e /nowhere {
	print("missing\n")
}

# 4. as a number
var rc = status(sh -c "exit 4")
print("status ${rc}\n")

# 5. with all of it
var r = capture(sh -c 'echo out; echo err >&2; exit 3')
print("${r.status} ${r.out} ${r.err}\n")
```

```output
not found
no such folder
a folder
missing
status 4
3 out err
```

After `||` and `&&` you can write a command, a call, or `break`, `continue`
or `return`:

```dksh run status=1
test -d /nowhere || echo "no such folder"
test -d /nowhere || print("also no such folder\n")
test -d /nowhere || printErr("giving up\n")
test -d /nowhere || exit(1)
print("not reached\n")
```

```output
no such folder
also no such folder
giving up
```

A call counts as success, so `cmd || print("x")` handles the failure: the
script goes on. `error("x")` raises as it always does. `break`, `continue` and
`return` leave the loop or function, and end the list, so they come last. A
declaration, an `if`, a loop or an assignment cannot follow `&&` or `||`; the
error says to use an `if`.

### A command that is not found

A missing command is an ordinary failed command with status 127 (126 when it
exists and cannot be run). Handle it like any other:

```dksh run
nosuchprogram 2>/dev/null || echo "not installed, carrying on"
var rc = status(nosuchprogram 2>/dev/null)
print("${rc}\n")
try {
	nosuchprogram 2>/dev/null
} catch (e: CommandError) {
	print("caught ${e.status} ${e.argv}\n")
}
```

```output
not installed, carrying on
127
caught 127 ["nosuchprogram"]
```

The message "command not found" is still written, to the command's standard
error, so a typo does not go unnoticed. `2>/dev/null` silences it for the one
command.

### Carrying on after failures

`set +e` stops the stopping, from that line on, and `set -e` starts it again.
`dksh +e script.dksh` or a first line of `#!/usr/bin/dksh +e` does it for the whole
script.

```dksh run status=1
set +e
false
print("carried on\n")
set -e
print("stopping is back on\n")
false
print("never printed\n")
```

```output
carried on
stopping is back on
error: command failed with status 1: false
 --> _example.dksh:6:1
  |
6 | false
  | ^^^^^
```

Use it for a section that really is best effort, such as removing old files.
Do not use it to make errors go away: a script that ignores failures reports
success when it did nothing.

### A function whose failure you look at

A function can be handled like a command. The first command that fails inside
it ends it there, and its status is the function's:

```dksh run
fn install() {
	defer echo "cleaning up"
	false
	echo "not reached"
}

install || echo "install failed"
if ! install {
	print("still going\n")
}
print("${status(install)}\n")
```

```output
cleaning up
install failed
cleaning up
still going
cleaning up
1
```

Only a failed command ends a function this way. A mistake in the function
itself, such as `error("...")`, still stops the script. In an expression,
`if (install()) { }`, a failure inside is an error, because `||` and `if (...)`
there work on values. Use `if install { }`.

### Pipelines

A **pipeline** is programs joined with `|`, so that each reads what the one
before it wrote. A pipeline fails when any of its programs fails. The status of each step is in
`debug.pipeStatus()`:

```dksh run
var rc = status(sh -c 'echo data; exit 1' | cat)
print("${rc} ${debug.pipeStatus()}\n")
```

```output
data
1 [1, 0]
```

### The choice, in short

| You want | Write |
|---|---|
| to stop on failure (the default) | nothing |
| to do something else when it fails | `cmd \|\| echo "..."` or `if ! cmd { }` |
| the status as a number | `status(cmd)` |
| output, errors and status | `capture(cmd)` |
| to ignore it, knowingly | `status(cmd)` and not looking, or `set +e` in a section |
| to react to the kind of failure | `try { } catch (e: CommandError) { }` |
| to clean up whatever happens | `defer` or `finally` |

## Error classes and cleanup

Every error is an object of a **class**, which says what kind of error it is.
A **subclass** is a more exact kind of another class. `try` runs a block;
`catch (e: FileError)` takes over if the block raises a `FileError` or one of its
subclasses, and `e` is the error. dksh has `Error`; `CommandError` (with `status` and `argv`); `FileError` (with
`path`); and `LockError`, a `FileError` that `file.lock` raises. Your own errors
**extend** `Error`, which means they are subclasses of it. In the example,
`super.init(...)` sets up the `Error` part with the message, and `error(...)`
raises the error:

```dksh run
class ConfigError extends Error {
	var key = ""
	fn init(key, why) {
		super.init("config ${key}: ${why}")
		self.key = key
	}
}

fn port(config) {
	if (!("port" in config)) {
		error(ConfigError("port", "missing"))
	}
	if (type(config.port) != "int") {
		error(ConfigError("port", "not a number"))
	}
	return config.port
}

for (config in [{port: 8080}, {}, {port: "x"}]) {
	try {
		print("port ${port(config)}\n")
	} catch (e: ConfigError) {
		print("bad config: ${e.message} (key ${e.key})\n")
	}
}

try {
	file.read("/nonexistent")
} catch (e: FileError) {
	print("file error: ${e.path}\n")
} catch (e) {
	print("something else\n")
}
```

```output
port 8080
bad config: config port: missing (key port)
bad config: config port: not a number (key port)
file error: /nonexistent
```

Catch the narrowest class you can handle and let the rest go up. `catch (e)`
with nothing after it hides mistakes in your own code.

Every error has `message`, `file`, `line`, `column` and `stack`. To add detail
and pass it on, raise a new error from the `catch`:

```dksh run status=1
fn load(name) {
	try {
		return file.read(name)
	} catch (e: FileError) {
		error("cannot load ${name}: ${e.message}")
	}
}
load("/nonexistent")
```

```output
error: cannot load /nonexistent: file.read: cannot read /nonexistent: No such file or directory
 --> _example.dksh:5:3
  |
5 |         error("cannot load ${name}: ${e.message}")
  |         ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
  in load()   called at _example.dksh:8   load("/nonexistent")
```

### Cleanup that always runs

`defer` runs when the block it is in ends, last first, however it ends. Put it
right after the thing it undoes:

```dksh run
fn work() {
	var lock = "work.lock"
	file.write(lock, str(sys.pid()))
	defer rm -f $lock
	defer print("released\n")

	print("working\n")
	false
	print("not reached\n")
}

print("${status(work)}\n")
print("${exists("work.lock")}\n")
```

```output
working
released
1
false
```

`finally` does the same for a `try` block, and also on `return`, `break` and
`continue`. `defer` is shorter when the cleanup belongs to the whole function.

Ctrl-C and `kill` are different: a signal ends the running program and the
script. `defer` and `finally` still run; `catch` does not take it. See
[Signals and traps](#signals-and-traps).

## Producers and lazy data

"Lazy" means that nothing is made before it is needed. A **producer** is a
function with `yield` in it. It makes items one at a time: `yield n` hands `n`
to whoever is reading and pauses the function there until the next item is asked
for. Nothing is computed until something asks. That is how a script handles
more data than fits in memory, or stops early without wasting work.

```dksh run
fn primes() {
	var n = 2
	while (true) {
		var isPrime = true
		for (d in 2..n) {
			if (d * d > n) {
				break
			}
			if (n % d == 0) {
				isPrime = false
				break
			}
		}
		if (isPrime) {
			yield n
		}
		n++
	}
}

for (p in primes()) {
	if (p > 30) {
		break
	}
	print("${p} ")
}
print("\n")
print("${primes() |> first(5) |> list.collect()}\n")
print("${list.collect(primes() |> where(x => x % 4 == 1) |> first(4))}\n")
```

```output
2 3 5 7 11 13 17 19 23 29
[2, 3, 5, 7, 11]
[5, 13, 17, 29]
```

A prime is a whole number that only 1 and itself divide. `break` leaves a loop,
and `%` is the remainder of a division.

`primes()` never ends, and that is fine: `break` and `first(5)` stop it, and
`map`, `filter` and the stages between a producer and its reader work one item
at a time. `collect` turns what is left into an array.

Rules worth knowing:

- A sequence can be read **once**. Call the producer again for a fresh one.
- Stopping early runs the producer's `finally` blocks, so it can close what it
  opened.
- An error inside a producer reaches the loop that reads it.
- `return` ends a producer; it cannot return a value.

A producer is the way to read a big file without holding it, and to put
structure on lines:

```text file=access.log
10.0.0.1 GET /index.html 200
10.0.0.2 GET /missing 404
10.0.0.1 POST /login 302
10.0.0.3 GET /index.html 200
```

```dksh run
fn requests(name) {
	for (line in file.lines(name)) {
		var [ip, method, url, code] = text.split(line, " ")
		yield {ip: ip, method: method, url: url, code: int(code)}
	}
}

var errors = requests("access.log") |> where(.code >= 400) |> list.collect()
print("${errors}\n")

var perIp = requests("access.log") |> groupBy(.ip) |> select(.key, .count)
print("${perIp}\n")
```

```output
[{ip: "10.0.0.2", method: "GET", url: "/missing", code: 404}]
[{key: "10.0.0.1", count: 2}, {key: "10.0.0.2", count: 1}, {key: "10.0.0.3", count: 1}]
```

`file.lines` reads a whole file before it gives the first line. To read as lines
arrive, start the chain with a command: `tail -f log |> first(3)`.

## Records from programs

[The shell guide](shell.md#structured-data-at-the-prompt) shows how a program
with a description gives records after `|>`. A **record** is one item with named
fields, like one row of a table. In a script, the same chain gives
you values you can use: `$(...)` around it gives an array of maps.

A chain is a value followed by stages, each after a `|>`: `where` keeps items
that pass a test, `sortBy` puts them in order, `select` keeps some fields, `map`
changes each item, `reduce` combines them all into one value (starting from the
last thing you give it, here `0`), `groupBy` collects items with the same value,
`update` changes one field, and `any` and `all` ask whether some or every item
passes.

You can write the same chain over your own data. The stages are the same, so a
script can be tried on a list and then pointed at a program.

```dksh run
var fruit = [
	{name: "apple", kg: 1.5, color: "red"},
	{name: "plum", kg: 0.2, color: "purple"},
	{name: "cherry", kg: 0.1, color: "red"},
]

var reds = fruit |> where(.color == "red") |> sortBy(.kg) |> select(.name, .kg)
print("${reds}\n")

var total = fruit |> map(.kg) |> reduce((a, b) => a + b, 0)
print("total kg: ${total}\n")

print("${fruit |> groupBy(.color) |> select(.key, .count)}\n")
print("${fruit |> update("kg", .kg * 1000) |> map(.kg)}\n")
print("${fruit |> any(.kg > 1)} ${fruit |> all(.kg > 1)}\n")
```

```output
[{name: "cherry", kg: 0.1}, {name: "apple", kg: 1.5}]
total kg: 1.8
[{key: "red", count: 2}, {key: "purple", count: 1}]
[1500.0, 200.0, 100.0]
true false
```

A field name starts with a dot and means "this record's field". A name that no
record has is an error with a suggestion, not a silent `null`:

```dksh run status=1
var fruit = [{name: "apple", kg: 1.5}]
print("${fruit |> where(.wieght > 1)}\n")
```

```output
error[E0011]: no field `wieght` in this record (it has: name, kg): cannot compare null and int
 --> _example.dksh:2:25
  |
2 | print("${fruit |> where(.wieght > 1)}\n")
  |                         ^^^^^^^^^^^
more: dksh --explain E0011
  in fn()   called at _example.dksh:2   print("${fruit |> where(.wieght > 1)}\n")
```

### Your own description

A **description** is a small JSON file that tells dksh how to get records from a
program. When a program prints JSON but has no description, write one in your data
directory, and every script and prompt that uses the program gets records:

```sh file=bin/ports exec
#!/bin/sh
case "$1" in
--help) echo "usage: ports [--json]" ;;
--json) echo '{"ports":[{"port":22,"name":"ssh"},{"port":80,"name":"http"},{"port":443,"name":"https"}]}' ;;
*) printf '22 ssh\n80 http\n443 https\n' ;;
esac
```

```json file=data/structured/ports.json
{
  "version": 1,
  "command": "ports",
  "identify": ["--json"],
  "json_args": ["--json"],
  "records_key": "ports",
  "columns": ["port", "name"]
}
```

```dksh run
var web = $(ports |> where(.port < 100) |> map(.name))
print("${web}\n")
```

```output
["ssh", "http"]
```

The parts of the file: `version` is the version of this format, `command` is the
program's name, `json_args` are the arguments that make it print JSON, and
`columns` are the fields to show, in order.

`identify` is optional. It is text that `ports --help` must contain, so that a
different program called `ports` is never given `--json`. Without it nothing is
checked, which is fine for a file you wrote for your own machine; files for
system-wide use should keep it. A file that has a mistake in it is ignored, and
dksh says which file and why, once.

`records_key` says the list is inside an object. Programs with subcommands
(`docker ps`, `systemctl list-units`) use `subcommands`. The whole format is in
[dksh-descriptions](manpages/dksh-descriptions.md).

## Data formats

These formats are for keeping data in files and passing it between programs.
JSON, TOML, YAML, XML, CSV, TSV and ZSV are built in, with the same shape for
each: `parse` and `stringify` for text, `load` and `save` for files, and
`from` and `to` as stages.

```text file=app.toml
# The web server.
[server]
host = "localhost"   # change in production
port = 8080

[limits]
connections = 100
```

```dksh run
var config = toml.load("app.toml")
print("${config.server.port} ${config.limits}\n")

config.server.port = 9090
toml.save("app.toml", config)
print("${file.read("app.toml")}\n")
```

```output
8080 {connections: 100}
# The web server.
[server]
host = "localhost" # change in production
port = 9090

[limits]
connections = 100
```

`toml.save` and `yaml.save` change only what you changed. The comments stay,
which is what you want in a file people also edit by hand; `ini.save` and
`envfile.save` do the same for their files. If a
change cannot be made without losing something, the file is left alone and you
get an error.

JSON is data without a layout. `json.parse` turns text into values;
`json.stringify(value)` turns them back into one line of text, and a second
number, the indent, spreads it over lines:

```dksh run
var doc = json.parse('{"name": "dksh", "tags": ["shell", "zig"], "port": 8080}')
print("${doc.tags[1]} ${doc.port + 1}\n")
print("${json.stringify(doc)}\n")
print("${json.stringify(doc, 2)}\n")

try {
	json.parse("{oops}")
} catch (e) {
	print("${e.message}\n")
}
```

```output
zig 8081
{"name":"dksh","tags":["shell","zig"],"port":8080}
{
  "name": "dksh",
  "tags": [
    "shell",
    "zig"
  ],
  "port": 8080
}
json.parse: invalid JSON at line 1, column 2: expected a string key
```

CSV and TSV give records (`from("csv")`); a field that looks like a number or a
boolean is read as one, and `from("csv", {types: false})` keeps text. **ZSV** is
CSV that also says what the columns are, so numbers come back as numbers:

```dksh run
var rows = [{id: 1, name: "ann", score: 9.5}, {id: 2, name: "bob", score: null}]
var zdoc = rows |> to("zsv")
print("${zdoc}\n")
var back = zdoc |> from("zsv")
print("${back}\n")
print("${type(back[0].score)} ${type(back[0].id)}\n")
```

```output
id~u8~0~zsv,name~str,score~f64
1,ann,9.5
2,bob,
[{id: 1, name: "ann", score: 9.5}, {id: 2, name: "bob", score: null}]
float int
```

ZSV is plain CSV to any other tool. The names in the header carry the types, as
in `score~f64`. More in the language reference, "zsv: CSV with types".

Pick a format by who reads the file. People edit TOML and YAML. Programs
exchange JSON. Spreadsheets read CSV.

## Running programs

Starting other programs is most of what scripts do. Anything that does not start
like a declaration or a call is a command: the first word is a program, the rest
are its **arguments**, the words it is given. Four rules cover most
scripts.

**A variable is one word, never split.** `$name` stays a single argument even
if it holds spaces, so quoting mistakes do not turn one file into two.

```dksh run
var name = "my file.txt"
file.write(name, "x\n")
ls -1 $name
rm $name
```

```output
my file.txt
```

**A list is spliced with `@`.** `@files` becomes one argument per item, and
`@(cmd)` is the lines of a command's output as a list:

```dksh run
var files = ["a b.txt", "c.txt"]
for (f in files) {
	file.write(f, "x\n")
}
ls -1 @files
var count = $(ls -1 @files | wc -l)
print("count: ${count}\n")
var all = @(ls -1 @files)
print("${len(all)} ${all}\n")
```

```output
a b.txt
c.txt
count: 2
2 ["a b.txt", "c.txt"]
```

**`$( )` is the output as text,** with the last newline removed. Use it for one
value. Use `capture(cmd)` when you also need the errors and the status.

**Redirections** send a program's output to a file, or take its input from one.
They are the usual ones, and work in a command only:

| Write | Meaning |
|---|---|
| `cmd > f`, `cmd >> f` | standard output to a file, replacing or appending |
| `cmd < f` | standard input from a file |
| `cmd 2> f`, `cmd 2>&1`, `cmd &> f` | errors to a file; errors to the output; both to a file |
| `cmd <<< "text"` | the text as standard input |

```dksh run
var report = "alpha\nbeta\n"
cat <<< $report > out.txt
wc -l < out.txt
sh -c 'echo to-out; echo to-err >&2' > both.txt 2>&1
cat both.txt
```

```output
3
to-out
to-err
```

### The environment

`env` is a map of strings. Setting a key changes the environment of every program
started afterwards; `null` removes it. To change it for one command, write the
assignment in front of it.

```dksh run
env.GREETING = "hello"
sh -c 'echo "$GREETING"'
env.GREETING = null
sh -c 'echo "[$GREETING]"'
LANG=C sh -c 'echo "$LANG"'
print("${env.LANG orelse "unset"}\n")
```

```output
hello
[]
C
C.UTF-8
```

A variable declared with `var` is **not** in the environment. Programs never
see it unless you pass it as an argument or put it in `env`.

### Changing directory without surprises

`cd` changes the directory for the rest of the script, and for a function that
called it. When a function must not move the caller, run the work in a
`subshell`. Its `cd`, `env` and variable changes stay inside, and it can give
a value back:

```dksh run
var before = cwd()
subshell {
	cd /
	env.MODE = "inside"
	print("${cwd()} ${env.MODE}\n")
}
print("${cwd() == before} ${env.MODE}\n")

var has = subshell {
	cd /usr
	return len(glob("*")) > 0
}
print("${has}\n")
```

```output
/ inside
true null
true
```

A `subshell` can return data (numbers, text, lists, maps, dates, enum values).
A function or object cannot cross, because the child process is gone when the
value comes back. A failure inside it, or `exit(N)`, ends the subshell with
that status, and the parent gets an error with the same status.

### Pipes: `|` and `|>`

`a | b` connects two programs by bytes, as in any shell. `a |> f` hands
values to a stage. Mixing them is the usual way to tidy a program's output:

```dksh run
var big = $(printf '3\n12\n7\n' | sort -n | tail -1)
print("${big}\n")
var n = $(printf '3\n12\n7\n' |> map(int) |> where(x => x > 5) |> count)
print("${n}\n")
```

```output
12
2
```

Use `|` when the next step is a program that reads text. Use `|>` when you
want values, so the next step can name fields.

## Signals and traps

A **signal** is a short message to a running program. `TERM` asks it to end (the
`kill` command sends it), `INT` is what Ctrl-C sends, and `USR1` is free for your
own use. A script ends when a signal that nothing handles arrives. To clean up first,
register a function with `trap(name, function)`, where `name` says which signal
and `function` is what to run. It runs **between statements**, not in the
middle of a running program. `trap("EXIT", fn)` runs when the script ends, for
whatever reason.
One case is left out: a signal with no trap of its own that ends the script
(such as `TERM`) skips it, so trap that signal too, as below.

```dksh file=svc.dksh
const lock = "svc.lock"
file.write(lock, "x")
trap("TERM", fn(sig) {
	print("stopping\n")
	exit(0)
})
trap("EXIT", fn(sig) {
	rm -f svc.lock
	print("lock removed\n")
})
print("ready\n")
while (true) {
	sleep(0.1)
}
```

A **lock file** is a file that says "a copy of this is running". The script is
started in the background, sent TERM, and waited for. In these lines of the
shell, `$!` is the process id (the number of a running program) of what was just
started:

```sh run
dksh svc.dksh &
pid=$!
sleep 1
kill -TERM $pid
wait $pid
echo "status $?"
test -e svc.lock && echo "lock left behind"
true
```

```output
ready
stopping
lock removed
status 0
```

A few points:

- A handler gets the signal's name. `exit(0)` in the TERM handler ends the
  script with status 0; without it the script would carry on.
- The `EXIT` handler runs after the TERM handler's `exit`, so the lock is
  removed on every path out.
- `KILL` and `STOP` cannot be trapped.
- A handler runs between statements. It cannot interrupt a program that is
  already running, so a signal that arrives during a long program is handled
  when the program ends.
- In an interactive shell Ctrl-C ends the command and the loops around it. In
  a script, Ctrl-C ends the script.

`kill(pid, signal)` sends a signal from a script. `kill(sys.pid(), "USR1")`
signals yourself, which is how you test a handler:

```dksh run
trap("USR1", fn(sig) {
	print("got ${sig}\n")
})
kill(sys.pid(), "USR1")
print("after\n")
```

```output
got USR1
after
```

A temporary file or directory is the most common thing to clean up. Make it,
then `defer` its removal on the next line, so no path out can leave it behind:

```dksh run
var tmp = $(mktemp -d)
defer rm -rf $tmp
file.write(path.join(tmp, "work"), "data")
print("${isDir(tmp)} ${len(glob(path.join(tmp, "*")))}\n")
```

```output
true 1
```

## Jobs

A command followed by `&` runs in the background: the script goes on while it
runs, and it is called a **job**. Jobs are numbered from 1, and `%1` means job 1.
**Job control** is the shell's way of pausing a job and bringing it back. A script
has it off, so there is no Ctrl-Z, but `jobs`, `wait`, `kill` and `disown` work:

```dksh run
sleep 30 &
sleep 30 &
jobs
kill %1 %2
print("${status(wait %1)}\n")
print("${status(wait)}\n")
```

```output
[1]-  Running    sleep 30 &
[2]+  Running    sleep 30 &
143
0
```

`wait` with no argument waits for every job and succeeds, however they ended:
a job you killed does not stop the script. `wait %N` waits for one job and gives
its own status; a job killed by TERM has status 143, which is 128 plus the
signal number, 15. Look at that status as you would any command's:
`wait %1 || true`, `status(wait %1)`, or an `if`:

```dksh run
sh -c 'exit 3' &
if ! wait %1 {
	echo "stopped"
}
```

```output
stopped
```

To learn how each job ended, wait for it by number:

```dksh run
sh -c 'exit 0' &
sh -c 'exit 3' &
print("first ${status(wait %1)}\n")
print("second ${status(wait %2)}\n")
```

```output
first 0
second 3
```

For parallel work with results, run each piece in a function with `&` and
collect the output files afterwards.

In the list `jobs` prints, `+` marks the newest job, the one used when you name
none, and the others show `-`. With `jobs |>` each job is a record with `id`,
`pid`, `state`, `status` and `command`. In a script the list is not updated by
itself, so a finished job can show as Running until `wait` collects it.

`wait` also takes the process id that `jobs -p` prints (`wait 1234`), and `%+`
for the newest job. A background job of a script ignores Ctrl-C (INT) and
Ctrl-\\ (QUIT); end it with `kill`.

`disown %N` makes the shell forget a job: the program keeps running, but `fg`,
`bg`, `wait` and `kill %N` can no longer reach it. With no job, or a number that
does not exist, it is an error.

## Logging and retrying in admin scripts

**cron** and **service units** (systemd) are ways for a computer to start a
script by itself, at a set time or when it boots. Such a script has nobody
watching it. It
should say what it is doing, wait for things that are not ready yet, and give up
on things that hang. Standard output is for the result; the lines about
progress go to standard error through the `log` group, so a pipe or a file that
catches the result stays clean.

A **log** is the record of what a script did. `log.debug`, `log.info`,
`log.warn` and `log.error` each write one line with that label. `log.setup` takes
a map of settings; `level` is the least important label that is still written.

```dksh run
log.setup({level: "debug"})
log.debug("reading the settings")
log.info("starting", 3, "jobs")
log.warn("disk is", "90% full")
log.error("cannot reach", "db1")
print("result\n")
```

```output
DEBUG: reading the settings
INFO: starting 3 jobs
WARN: disk is 90% full
ERROR: cannot reach db1
result
```

The level (`debug`, `info`, `warn`, `error`, `off`) decides what is written, and
the environment can set it before the script runs: `DKSH_LOG_LEVEL=debug
./backup.dksh`. On a terminal the labels are colored; `NO_COLOR` turns that off.
`log.fatal` writes the line and ends the script with status 1, which is what a
cron mail should say when the work cannot go on:

```dksh run status=1
fn needFile(path) {
	if (!isFile(path)) {
		log.fatal("missing", path)
	}
}
needFile("/nonexistent/settings.toml")
print("not reached\n")
```

```output
FATAL: missing /nonexistent/settings.toml
```

For a record that outlives the run, give `log.setup` a file:

```dksh skip=writes to /var/log
log.setup({
	file: "/var/log/backup.log",
	timestamps: true,
	name: "backup",
	journal: true,
})
```

`file` appends every line that passes the level to that file (plain text).
`timestamps` puts the time on each line. `name` says which script wrote it.
`journal` also hands the line to the system journal through `logger`, when that
program is installed. `log.setup` changes only the settings it is given.

**Trying again.** Some failures pass: a service that is still starting, a lock
that is held for a moment. `flow.retry(times, fn, settings)` calls the function
`fn` until it returns without an error, at most `times` times. `delay` is the
seconds to wait after a failure, and `backoff` multiplies that wait each time.
When the last try fails, that error is the one the script sees.

```dksh run
var tries = 0
var answer = flow.retry(5, fn() {
	tries += 1
	log.info("try", tries)
	if (tries < 3) {
		error("not ready")
	}
	return "up"
}, {delay: 0.01, backoff: 2})
print("${answer} after ${tries} tries\n")
```

```output
INFO: try 1
INFO: try 2
INFO: try 3
up after 3 tries
```

**Waiting.** `flow.waitFor(fn, seconds, interval = 0.5)` calls `fn`, which answers
`true` (ready) or `false` (not yet), until it says yes or `seconds` have passed.
`interval` is the pause between calls. It gives `true` or `false`, and what to do
about `false` is yours to say.

```dksh run
var count = 0
var ready = flow.waitFor(fn() {
	count += 1
	return count >= 3
}, 5, 0.01)
if (!ready) {
	log.fatal("the service never came up")
}
print("ready\n")
```

```output
ready
```

**Time limits.** `flow.timeout(seconds, fn)` stops work that hangs. It raises
`timed out after N seconds`, which `try` catches. `seconds` is the longest the
function `fn` may take. A program that the function
started is sent SIGTERM, and SIGKILL two seconds later if it is still running,
so it does not stay behind.

```dksh run
try {
	flow.timeout(0.2, fn() {
		sh -c "sleep 30"
	})
} catch (e) {
	log.error(e.message)
}
print("went on\n")
```

```output
ERROR: timed out after 0.2 seconds
went on
```

The limit is checked between statements, while `sleep` waits and while a
program runs; a loop with an empty body has no statement to stop at. Put a
`retry` outside a `timeout` to give each try its own limit. `time.duration`
turns text from a config file into seconds (`time.duration("1h30m")` is
`5400.0`), and `time.since(t)` is the seconds from a datetime or a file's
modification time in seconds to now.

**Checksums.** `hash.sha256(text)` and `hash.sha256File(path)` give the SHA-256
as lowercase hexadecimal (digits and `a` to `f`). It is a fingerprint of the
bytes: if the file changes at all, so does the result. Use it for checking a
download or noticing that a file changed.

```dksh run
file.write("download.bin", "abc")
var want = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
if (hash.sha256File("download.bin") != want) {
	log.fatal("checksum differs")
}
print("checksum ok\n")
```

```output
checksum ok
```

## Tests

A **test** is a small piece of code that checks that other code does what you
meant. A `test` block has a name in quotes and sits next to the code it checks.
`assert(condition)` fails the test if the condition is not true; a second thing,
a message, says what was wrong. Run normally, the file ignores
the blocks. Run with `--test`, dksh reads the file's functions, classes and
imports, **skips every other statement**, and runs the blocks in order.

```dksh file=mathlib.dksh
fn clamp(x, lo, hi) {
	if (x < lo) {
		return lo
	}
	if (x > hi) {
		return hi
	}
	return x
}

fn mean(items) {
	if (len(items) == 0) {
		error("mean of nothing")
	}
	var sum = 0
	for (x in items) {
		sum += x
	}
	return sum / len(items)
}

test "clamp keeps values in range" {
	assert(clamp(5, 0, 10) == 5)
	assert(clamp(-1, 0, 10) == 0)
	assert(clamp(99, 0, 10) == 10, "too high")
}

test "mean of numbers" {
	assert(mean([2, 4, 6]) == 4)
}

test "mean of nothing is an error" {
	var failed = false
	try {
		mean([])
	} catch (e) {
		failed = true
	}
	assert(failed)
}

print("this line runs only when the file is run as a script\n")
```

```sh run
dksh --test mathlib.dksh
echo "status $?"
dksh mathlib.dksh
```

```output
ok   clamp keeps values in range
ok   mean of numbers
ok   mean of nothing is an error
3 passed, 0 failed
status 0
this line runs only when the file is run as a script
```

Because the other statements are skipped, a script's own top-level code does
not run under `--test`. That makes a layout easy: put the work in functions,
call `main()` at the bottom, and test the functions.

A test fails when it raises an error: a failed `assert`, a failed command, or
`exit`. The status is 1 if any test failed.

```dksh file=broken.dksh
test "adds" {
	assert(1 + 1 == 3, "arithmetic is broken")
}
test "still runs" {
	assert(true)
}
```

```sh run status=1
dksh --test broken.dksh
```

```output
error: assertion failed: arithmetic is broken
 --> broken.dksh:2:2
  |
2 |     assert(1 + 1 == 3, "arithmetic is broken")
  |     ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
FAIL adds
ok   still runs
1 passed, 1 failed
```

### Seeing what went wrong

`assert(a == b)` only says that it failed. `testing.eq(actual, expected)` shows
both values, and for lists and maps the first place they differ; `testing.ne`,
`testing.throws(fn, pattern)` (the function must raise, and its message must
fit the pattern), `testing.approx(a, b, eps)` and `testing.matches(s, regex)`
are the other checks. The whole group is in the language reference, under
"Checks and report lines for tests".

```dksh file=checks.dksh
fn parsePort(s) {
	var p = int(s)
	if (p < 1 || p > 65535) {
		error("port out of range: ${p}")
	}
	return p
}

test "ports" {
	testing.eq(parsePort("80"), 80)
	testing.throws(fn() {
		parsePort("99999")
	}, "out of range")
}

test "wrong on purpose" {
	testing.eq(parsePort("81"), 80)
}
```

```sh run status=1
dksh --test checks.dksh 2>&1
```

```output
ok   ports
error: testing.eq: expected 80, got 81
  --> checks.dksh:17:2
   |
17 |     testing.eq(parsePort("81"), 80)
   |     ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
FAIL wrong on purpose
1 passed, 1 failed
```

### Skipping, fixtures, snapshots

A **fixture** is something a test needs in place before it runs, such as a file.
A **snapshot** is a saved copy of a result, to compare later results with.

`testing.skip("reason")` ends the test as skipped, not failed; the run prints
`skip name (reason)` and ends with `1 passed, 0 failed, 1 skipped`. A skip is
not a failure, so the exit status stays 0.

`file.tempDir()` and `file.tempFile(text)` give a new directory or file
in a private folder that is removed when the test ends, so a test does not
need `defer`. `testing.env({NAME: "value"}, fn)` runs `fn` with environment
variables set and puts them back afterwards.

`testing.snapshot(name, value)` compares a value with `snapshots/NAME.snap`
next to the file. The first run writes it; later runs fail with a line diff
when the value changed. To accept a change, run once with `DKSH_UPDATE=1`.
Read the diff in the version control system before committing the new file.

```dksh file=snap.dksh
test "report" {
	testing.snapshot("report", {name: "dksh", tags: ["shell", "zig"]})
}
```

```sh run
dksh --test snap.dksh
dksh --test snap.dksh
cat snapshots/report.snap
```

```output
NOTE: snapshot report written
ok   report
1 passed, 0 failed
ok   report
1 passed, 0 failed
{
  "name": "dksh",
  "tags": [
    "shell",
    "zig"
  ]
}
```

### Timing and memory

A **benchmark** times the same work several times. `testing.bench(fn, {runs: 10,
warmup: 1})` calls `fn` once to warm up (not counted) and then 10 times. It
returns `{min, median, mean, max,
runs}` in seconds. `debug.noLeak(fn)` fails when calling `fn` many times
keeps growing the live memory, and `debug.gcStress(n, fn)` runs `fn` with a
garbage collection every `n` allocations; `debug.gc()` collects and returns
`{live, collections}`. The memory checks look for what is still referred to,
not for lost memory: dksh has a **garbage collector**, which frees what the script
can no longer reach.

### Choosing and reporting

These words go before the file's name, as in `dksh --test --times FILE`.

| Option | Effect |
|---|---|
| `--filter=TEXT` | run only the tests whose name holds `TEXT` |
| `--times` | add the time each test took: `ok   name (0.012s)` |
| `--memory` | add the change in live memory of each test: `ok   name +12.0 KB` |
| `--gc-stress=N` | collect garbage every `N` allocations while the tests run |
| `--json` | print one JSON document instead of lines: `{tests: [{name, status, seconds, error?, reason?}], passed, failed, skipped}`; the tests' own output goes to standard error |

```sh run
dksh --test --filter=report snap.dksh
dksh --test --json snap.dksh | grep -E '"(status|passed|failed|skipped)"'
```

```output
ok   report
1 passed, 0 failed
      "status": "ok",
  "passed": 1,
  "failed": 0,
  "skipped": 0
```

Tips:

- Tests share the file's variables, so build fixtures in the block itself.
- To test code that runs programs, point them at a temporary folder and
  `defer` its removal.
- To test a script as a whole, run it with `capture`:

```dksh run
file.write("hello.dksh", "print(\"hello\", args)\n")
var r = capture(dksh hello.dksh a b)
print("${r.status} ${r.out}\n")
```

```output
0 hello ["a", "b"]
```

## Debugging

**Debugging** is finding out why a script does not do what you meant. Start with
what is cheap.

**Check without running.** `dksh -n script.dksh` finds syntax errors,
undeclared names and warnings. Run it first, and put it in a pre-commit hook.

**Watch what ran.** `dksh -x script.dksh` writes each command to standard
error as it runs, after expansion, one argument at a time, quoted so word
boundaries show:

```dksh file=trace.dksh
var name = "my file"
echo $name | tr a-z A-Z
```

```sh run
dksh -x trace.dksh
```

```output
+ trace.dksh:2: echo 'my file'
+ trace.dksh:2: tr a-z A-Z
MY FILE
```

`set -x` and `set +x` turn the trace on and off inside a script, to look at
one section.

For more than a look: `dksh --trace=calls` adds a line for each function call
and return, `--trace=json` writes the trace as JSON lines with times for a
program to read, `--coverage` lists the lines that never ran and `--profile`
shows where the time went. See [Tracing, coverage and
profiling](shell.md#tracing-coverage-and-profiling).

**Read the error.** An error shows the line, the call stack, and often a
`help:` line. `dksh --explain CODE` shows more. A command that failed is shown
as it ran, so the values in it are the ones to look at.

**Draw it.** `dksh --flowchart script.dksh` shows what a script can do without
running it. It is the quickest way to see why a branch is never taken:

```dksh file=clamp.dksh
fn clamp(x, lo, hi) {
	if (x < lo) {
		return lo
	}
	if (x > hi) {
		return hi
	}
	return x
}
```

```sh run
dksh --flowchart --function=clamp clamp.dksh
```

```output
== fn clamp(x, lo, hi)    line 1
   ( start )
        |
2  < if (x < lo) >- no ---+
        | yes             |
3    [ return lo ]--------|-----+
                          |     |
        v<----------------+     |
5  < if (x > hi) >- no ------+  |
        | yes                |  |
6    [ return hi ]-----------|--+
                             |  |
        v<-------------------+  |
8  [ return x ]                 |
        |                       |
        v<----------------------+
   ( return )
```

`--flowchart=svg` writes a picture. `--tree` shows how dksh parsed a line.

**The debugger's commands.** A **debugger** runs your script a step at a time
and lets you look at the variables. A **breakpoint** is a line where you ask it
to stop. At the `(dksh)` prompt:

| Command | Does |
|---|---|
| `s [N]` | run to the next line, going into calls |
| `n [N]` | run to the next line, stepping over calls |
| `until [LINE]` | like `n`, but does not go round a loop again; with a line, run to it |
| `finish` | run until the current function has returned |
| `c` | run until a breakpoint |
| `b 12`, `b load` | set a breakpoint on a line or a function |
| `b total if len(numbers) == 0` | stop there only when the condition is true |
| `b 5 do sum` | show `sum` each time line 5 is reached, without stopping |
| `tbreak WHERE` | a breakpoint that is deleted when it is hit |
| `watch NAME` | stop when the variable changes |
| `d [N]` | delete one breakpoint or watch, or all of them |
| `info breakpoints` | list breakpoints and watches |
| `display EXPR`, `undisplay [N]` | show a value at every stop; stop showing it |
| `bt` | the calls that led here |
| `frame N`, `up`, `down` | choose which call to look at |
| `p EXPR` | show a value; `p x = 5` changes a variable |
| `info locals` | the variables of the chosen call |
| `list` | show the source |
| `shell CMD` | run a command, with the call's variables |
| `help`, `q` | list the commands; end the script |

Enter on an empty line repeats the last command. Under `--debug`, an error that
nothing catches stops in the debugger before dksh exits. `$( )`, the steps of a
`|` pipeline, `subshell` and `&` run in processes of their own and do not
stop unless you say `set follow-fork child`. With `--json` the debugger writes
one JSON object on each line, for programs to read.

**Crash dumps.** `dksh --dump-on-error=crash.json script.dksh` writes a file when
an error that nothing catches ends the script: the error, the calls with their
variables, and the source. `dksh --postmortem crash.json` opens it with `bt`,
`frame`, `up`, `down`, `p`, `info locals` and `list`; `c` or `q` leaves. Nothing
runs, so `step`, `next`, `finish`, `shell` and changing a variable are refused.
A function held in a variable comes back as its text. `--ex` and `--json` work
as they do with `--debug`. A dump may hold secrets, so look before you send it.

**Stop and look.** `dksh --debug script.dksh` opens the debugger before the
first statement, and `debug.breakpoint()` stops at that line. The commands are
gdb's and lldb's: `b`, `c`, `n`, `s`, `bt`, `p`, `info locals`, `finish`.
Conditions (`b total if len(numbers) == 0`), `watch`, `tbreak`, `display` and
crash dumps (`--dump-on-error`) are there too. The debugger asks a terminal for
its commands, so it does not run in this guide's tests; a program or a script
can give it commands with `--ex` instead (`dksh --debug --ex 'b total' --ex c
--ex 'p numbers' script.dksh`), and an editor drives it with `--dap`. The [shell
guide](shell.md#the-debugger) has a worked session.

```dksh skip=terminal
fn average(numbers) {
	debug.breakpoint()          # stops here when run, with all the variables
	var sum = 0
	for (n in numbers) {
		sum += n
	}
	return sum / len(numbers)
}
print("${average([1, 2, 3])}\n")
```

When a problem comes and goes, make it happen again before changing code:
write the smallest script that shows it, then use the tools above on that.

## Speed and memory

dksh is a tree-walking **interpreter**: it reads your script and carries it out
directly, without first turning it into machine code. It is fast enough for scripts, and the
time is nearly always spent in the programs the script starts. Look there
first, with `time cmd` or `time.measure`.

**Memory is automatic.** A collector frees what nothing refers to, and cycles
are collected too. You do not free anything. A loop that makes a million small
maps does not run out of memory as long as it does not keep them.

**Hold less.** The common cause of a large script is holding every item when
one at a time is enough. Compare:

```dksh run
fn squares(n) {
	for (i in 0..n) {
		yield i * i
	}
}

var all = list.collect(squares(100000))             # holds 100,000 numbers
print("${len(all)}\n")

var small = squares(100000) |> where(x => x % 1000 == 0) |> count
print("${small}\n")                                   # holds one at a time
```

```output
100000
1000
```

**Build strings in pieces.** Appending with `+=` in a loop is fine for
thousands of items. For very many, push the parts onto a list and `join`:

```dksh run
var parts = []
for (i in 0..50000) {
	list.push(parts, "line ${i}")
}
var joined = text.join(parts, "\n")
print("${len(parts)} ${len(joined)}\n")
```

```output
50000 538889
```

**Measure.** `time.measure(fn)` gives the seconds a function took:

```dksh run
var seconds = time.measure(fn() {
	var total = 0
	for (i in 0..200000) {
		total += i
	}
})
print("${seconds < 5.0}\n")
```

```output
true
```

Things that cost:

- Starting a program costs far more than any dksh statement. Run one `find`
  instead of a program per file; give a program all its arguments at once with
  `@list`.
- `$( )` and `capture` hold the whole output. Use `|>` and a producer, or a
  pipe, for large output.
- `file.read` and `file.lines` read the whole file first. For a very large file,
  start the chain with a command (`cat big.log |> where(...)`), which streams.
- A `|` pipeline is one process per program. A `|>` chain runs in the shell.

## Portability

**Portability** is whether a script still works on another computer, for another
user, or when something else starts it.

**Scripts.** Name the interpreter on the first line:

```sh file=hello exec
#!/usr/bin/env dksh
print("hello from", args)
```

```sh run
./hello one two
```

```output
hello from ["one", "two"]
```

`#!/usr/bin/env dksh` finds dksh on `PATH`. `#!/usr/bin/dksh` names it exactly,
which is safer under cron and systemd, where `PATH` is short. Options go after
the full path, as one group: `#!/usr/bin/dksh -xe`. Linux hands everything after
the interpreter to it as a single argument, so `env dksh -x` does not work.

**Other interpreters.** dksh never tries to read sh or bash syntax. If a file's
first line names another interpreter, `dksh file` hands the file to it:

```sh file=old.sh exec
#!/bin/sh
echo "run by sh: $0"
```

```sh run
dksh old.sh | sed 's/:.*//'
```

```output
run by sh
```

**Other users and environments.**

- A script reads **no** startup file. Its `PATH` and `env` are whatever the
  caller passed in, so under `cron`, `systemd` or `sudo` set what you need at
  the top: `env.PATH = "/usr/local/bin:/usr/bin:/bin"`.
- `sudo` usually cleans the environment, and `su -` starts a new one. A script
  run as another user may not see your `PATH` or your `XDG_*` variables. Use
  full paths, and do not rely on `~`.
- What `env.HOME` holds depends on how the script was started. `sys.user().home`
  is the home of the user the process runs as.
- `ssh host 'cmd'` hands the string to that user's login shell: see
  [Using dksh as your login shell](shell.md#using-dksh-as-your-login-shell).

**No bash required.** On Linux the default build of dksh is one static binary
with no libraries to find, so a script that uses only dksh and the system's
programs runs on a minimal system, an initramfs, or a container with nothing
else in it. dksh is built and tested on Linux, FreeBSD, NetBSD, OpenBSD and
macOS; outside Linux it links the system's C library (see
[the porting notes](PORTING.md)).

Check what a script needs: `dksh -n script.dksh` for the syntax, and
`which NAME` in the shell for each program you call.

### Coming from bash

dksh reads like C, not like `sh`. Variables are declared, blocks use braces, and
a variable never splits into words.
This table is for people who know bash; if you do not, you can skip it.

| bash | dksh |
|---|---|
| `x=5` | `var x = 5` |
| `readonly x=5` | `const x = 5` |
| `echo "$x"` | `echo $x` (never splits, so no quotes are needed) or `print(x)` |
| `export X=1` | `env.X = "1"` |
| `unset X` | `env.X = null` |
| `LANG=C sort f` | `LANG=C sort f` |
| `case $x in ... esac` | `switch (x) { ... }` |
| `${PIPESTATUS[@]}` | `debug.pipeStatus()` |
| `${X:-default}` | `env.X orelse "default"` (only when unset, not when empty) |
| `$((a + b))` | `a + b` in expression mode: `var s = a + b` |
| `${#arr[@]}` | `len(arr)` |
| `"${arr[@]}"` | `@arr` |
| `arr+=(x)` | `list.push(arr, x)` |
| `for f in *.txt; do ...; done` | `for (f in glob("*.txt")) { ... }` or `for (f in @(ls *.txt)) { ... }` |
| `if [ -f x ]; then ...; fi` | `if (isFile("x")) { ... }` |
| `if [ "$a" = "b" ]` | `if (a == "b")` |
| `[[ $s =~ ^a ]]` | `if (s =~ '^a') { ... }` |
| `[[ $s == *abc* ]]` (does `s` contain `abc`) | `if ("abc" in s) { ... }` (`text.contains(s, "abc")` is the same test) |
| `x=$(cmd)` | `var x = $(cmd)` |
| `mapfile -t a < <(cmd)` | `var a = @(cmd)` |
| `cmd; echo $?` | `cmd` then `status` (a number), or `var rc = status(cmd)` |
| `set -e`, `set +e`, `set -x`, `set -h` | the same; `-e` is the default for scripts; `-h` remembers where programs were found. Other `set` options do not exist |
| `cmd \|\| true` | `cmd \|\| true` (a failed command is handled by `\|\|`, `if`, `!`, `status(cmd)`) |
| `read -p "Name? " n` | `var n = input("Name? ")` |
| `printf '%.2f\n' $x` | `print("${x:.2f}")` |
| `echo -n text` | `print("text")` (it adds no newline) |
| `source ~/.bashrc` | `source ~/.config/dksh/dkshrc.dksh`; it reloads, and bash files cannot be read |
| `if ! cmd; then` | `if ! cmd { ... }` |
| `f() { echo $1; }` | `fn f(a) { print(a) }` |
| `trap 'rm $f' EXIT` | `trap("EXIT", fn(s) { rm -f $f })` |
| `(cd /tmp; ls)` | `subshell { cd /tmp; ls }` |
| `alias ll='ls -l'` | `fn ll(...rest) { ls -l @rest }` |
| `cat <<EOF ... EOF` | `cat <<< "..."` with a multi-line string (a here-document is an error, `E0107`) |
| `a{1,2}.txt` | not supported; build the list: `["a1.txt", "a2.txt"]` |
| `eval "$s"` | not supported |
| `source f` | `source f` (runs in the global scope) |
| `$RANDOM`, `$$`, `$?` | `math.random(n)`, `sys.pid()`, `status` or `status(cmd)` |

The table writes blocks on one line to save room. In a script, write them like
this:

```dksh run
var name = "x.txt"
if (isFile(name)) {
	print("a file\n")
} else {
	print("no file\n")
}
```

```output
no file
```

Not supported: here-documents, `eval`, aliases, brace expansion, process
substitution (`<(cmd)`), and descriptor copies other than `2>&1`.

At the prompt `ls`, `df`, `du` and other programs with a description file print a
table. For the program's own text, run `command ls` or put it in a pipe
(`ls | cat`). To turn the tables off, run `dksh config set tables off` (kept for
every shell), write `env.DKSH_TABLES = "off"` (this shell), or start dksh with
`DKSH_TABLES=off`; `"on"` turns them back on. Records for `|>` do not depend on
it. To get a program's own text from `|>` as well, set `DKSH_DESCRIPTIONS` to
`"off"`: no program has a description then, so a script or a test gives the same
result whichever description files the system has installed.

### Coming from Python

This section is for people who know Python. Most of the language will feel
familiar. These are the places where it does not.

| Python | dksh |
|---|---|
| `print(f"hi {name}")` | `print("hi $name")` or `"hi ${name}"` |
| `f"{x:.2f}"` | `"${x:.2f}"` |
| `input("Name? ")` | `input("Name? ")` (gives `null` at the end of input) |
| `if x:` ... `elif` ... `else:` | `if (x) { } else if (y) { } else { }` |
| indentation | braces |
| `and`, `or`, `not` | `&&`, `\|\|`, `!` |
| `None`, `True`, `False` | `null`, `true`, `false` |
| `def f(a, b=1, *rest):` | `fn f(a, b = 1, ...rest) { }` |
| `lambda x: x + 1` | `x => x + 1` |
| `for x in xs:` | `for (x in xs) { }` |
| `for i in range(3):` | `for (i in 0..3) { }` |
| `d = {"a": 1}` | `var d = {a: 1}` |
| `d["a"]`, `d.get("a")` | `d.a`, `d["a"]` (a missing key is `null`) |
| `"a" in d`, `x in lst` | the same |
| `xs[1:]`, `xs[-1]` | `xs[1..]`, `xs[-1]` |
| `len(xs)` | `len(xs)` (counts characters in a string) |
| `try: ... except E as e:` | `try { } catch (e: E) { }` |
| `finally`, `raise` | `finally`, `error("...")` |
| `with open(f) as h:` | `file.read(f)`, `file.write(f, text)`, `defer` for cleanup |
| `class B(A):` | `class B extends A { }` |
| `import json`, `json.loads(s)` | built in: `json.parse(s)` |
| `os.environ["HOME"]` | `env.HOME` |
| `sys.argv[1:]` | `args` |
| `os.path.join(a, b)` | `path.join(a, b)` |
| `subprocess.run(["ls", "-l"])` | `ls -l` |
| `subprocess.run(..., capture_output=True)` | `capture(ls -l)` |
| `out = subprocess.check_output(...)` | `var out = $(ls -l)` |
| `# comment` | `# comment` (`//` is not a comment) |
| `"x" * 3`, `2 ** 3` | not supported |
| `s.upper()` | `text.upper(s)`: strings have no methods; functions take them |
| `is None` | `== null` |

The table shows blocks on one line to save room. In a script, write them like
this:

```dksh run
try {
	error("no good")
} catch (e) {
	print("${e.message}\n")
} finally {
	print("done\n")
}
```

```output
no good
done
```

What is new to a Python programmer:

- **A line that starts with a name is a command**, unless the name is a
  declared variable followed by `=` or the name is followed at once by `(`.
  `ls -l` runs a program, and `x + 1` on its own line is a command named `x`.
  See "Commands and expressions" in the language reference.
- **`|` and `|>`** are not bit-or. In a command `|` is a pipe; `|>` passes values
  along. In an expression `|` is bit-or.
- **A failed command stops the script**, like an uncaught exception. Handle it
  with `||`, `if`, `status()` or `try`.
- **Variables are declared** with `var` or `const`. `x = 1` on a name that does
  not exist is an error, which catches typos.
- **Strings count characters**, not bytes: `len("héllo")` is 5.

### Coming from nushell or PowerShell

Like nushell and PowerShell, dksh passes records between stages and prints a table at the prompt. The difference is that a plain `|` is still bytes, as in every Unix shell: values flow only after `|>`. A program gives records when it has a description file (`help descriptions`), such as `ls` from util-core; otherwise `|>` gets its lines.

| nushell / PowerShell | dksh |
|---|---|
| `ls \| where size > 1mb` | `ls \|> where(.size > 1000000)` |
| `get name` | `get(.name)` |
| `select name size` | `select(.name, .size)` |
| `sort-by size \| reverse` | `sortBy(.size) \|> reverse` |
| `first 3, last 3` | `first(3), last(3)` |
| `length` | `count` |
| `each {\|r\| $r.name }` | `map(r => r.name), or each` |
| `reduce {\|it, acc\| $acc + $it.size }` | `reduce((acc, r) => acc + r.size, 0)` |
| `group-by kind` | `groupBy(.kind)` |
| `open f.json` | `json.load("f.json")` |
| `from json, to json` | `from("json"), to("json")` |
| `let x = 5, let mut x = 5` | `const x = 5, var x = 5` |
| `$env.HOME` | `env.HOME` |
| `$"hello ($name)"` | `"hello ${name}"` |
| `if $x > 1 { } else { }` | `if (x > 1) { } else { }` |
| `def f [a] { }` | `fn f(a) { }` |
| `str upcase` | `text.upper(s)` |
| `into int` | `int(s)` |
| `Get-ChildItem \| Where-Object` | `ls \|> where(...)` |
| `Select-Object, Sort-Object` | `select, sortBy` |
| `ForEach-Object { $_ }` | `map(x => x)` |
| `$env:HOME` | `env.HOME` |

Try it without any description file. This makes three records, keeps the big
ones and shows the names:

```sh run
dksh -c 'echo "[{\"name\":\"a\",\"size\":3},{\"name\":\"b\",\"size\":9}]" |> from("json") |> where(.size > 4) |> get(.name) |> print'
```

```output
["b"]
```

In the stages, `.field` means a field of the current item. Strings have no methods: `text.upper(s)`, not `s.to_upper()`. Errors are caught with `try` and `catch (e)`.

## Patterns and mistakes

A **pattern** here is a way of writing something that has proved to work.

### Patterns that work

**Check first, then act.** Test the whole input at the top and exit with
status 2 for a usage mistake, as `logsum` does, so a bad call changes nothing.

**Offer a dry run.** A **dry run** shows what a script would do without doing
it. Wrap each action in one function. Here the option is named `dry`, so it is
typed `--dry` (an option named `dryRun` would be typed `--dry-run`). The setting
`args` gives `cli.parse` a list to read instead of what was typed, to try things
out. `command @cmd` runs the words in the list `cmd` as a command:

```dksh run
const opts = cli.parse({
	dry: {short: "n", default: false, type: "bool", help: "only show what would happen"},
}, {args: ["--dry"]})

fn doit(...cmd) {
	if (opts.dry) {
		print("would run: ${text.join(cmd, " ")}\n")
		return
	}
	command @cmd
}

doit("rm", "-rf", "build")
doit("echo", "done")
```

```output
would run: rm -rf build
would run: echo done
```

**Write a file atomically.** "Atomically" means all at once or not at all. Write to a temporary name next to it, then rename.
A reader sees the old file or the new one, never half of one:

```dksh run
fn writeAtomic(name, content) {
	var tmp = "${name}.tmp.${sys.pid()}"
	defer rm -f $tmp
	file.write(tmp, content)
	mv $tmp $name
}

writeAtomic("state.json", json.stringify({runs: 3}))
print("${file.read("state.json")}\n")
```

```output
{"runs":3}
```

**Make it safe to run twice.** Check the state before changing it:

```dksh run
fn ensureDir(d) {
	if (isDir(d)) {
		return false
	}
	mkdir -p $d
	return true
}
print("${ensureDir("cache")} ${ensureDir("cache")}\n")
```

```output
true false
```

**Return data, print at the edge.** Let functions return values and print
once, at the end, in a human format or `--json`. Output and logic then test
separately.

**Keep a lock.** Make it with `file.write`, remove it with `defer` or an `EXIT`
trap, as under [Signals and traps](#signals-and-traps).

### Mistakes, with what dksh says

Most of these come from habits of other shells. dksh catches them and says what
to write:

Each line below runs `dksh -c`, which runs the text after it as a script.
`head -1` keeps only the first line of the message.

```sh run
dksh -c 'var n = 5
if n > 3 { print("big\n") }' 2>&1 | head -4
echo ---
dksh -c 'x = 1' 2>&1 | head -1
echo ---
dksh -c '// a comment' 2>&1 | head -1
echo ---
dksh -c 'var l = [1, 2]
echo $l' 2>&1 | head -1
echo ---
dksh -c 'var out = ls | wc -l' 2>&1 | head -1
echo ---
dksh -c 'false || var x = 1' 2>&1 | head -1
true
```

```output
warning[E0117]: `>` redirects here; it does not compare
 --> -c:2:6
  |
2 | if n > 3 { print("big\n") }
---
error[E0003]: `x` is not declared; use `var x = 1`
---
error[E0120]: a comment starts with `#`, not `//`
---
error[E0010]: an array cannot be used as one argument; use @name to splice it
---
error[E0001]: undefined variable `ls`
---
error[E0116]: `var` cannot follow `&&` or `||`, which join commands and calls; write `if ! false { ... }`
```

| Mistake | Why | Write |
|---|---|---|
| `if n > 3 { }` | the line is a command, and `>` redirects | `if (n > 3) { }` |
| `if (test -d x) { }` | `( )` takes an expression | `if test -d x { }` |
| `var out = ls \| wc -l` | the right side is an expression | `var out = $(ls \| wc -l)` |
| `a \|\| b` for a default | `\|\|` is for bools | `a orelse b` |
| `echo $list` | a list is not one word | `echo @list` |
| `make \|\| ok = false` | an assignment cannot follow `\|\|` (E0116) | `if ! make { ok = false }` |
| `x + 1` as a statement | a name first means a command | `var y = x + 1` |
| `print (x)` with a space | `print` is read as a command (E0122) | `print(x)` |
| `export X=1` | no such command | `env.X = "1"` |
| `$?`, `$1`, `$@` | not in dksh | `status` (or `status()`), `status(cmd)`, `args[0]`, `args` |
| `a \|> f \| sort` | a `\|>` chain cannot continue with `\|` | `a \|> f \|> sort` |
| `==` on text and numbers | `"5" == 5` is false | convert: `int("5") == 5` |
| catching everything | hides mistakes in your own code | `catch (e: FileError)` |
| assuming a command succeeded | it stops the script, which is usually right | handle it only where you can do something useful |

### The three meanings of `|`

In a command, `|` is a pipe. In an expression, `|` is bit-or. `|>` passes
values. `||` is "or else run" in a command and "or" on bools in an expression.
The mode is decided by how the statement starts, never by what the values are.
The rules are in the [language reference](language.md#commands-and-expressions).

```dksh run
# "bit-or" combines the binary digits of two numbers
print("${6 | 1}\n")                                  # bit-or: 7
print("${1 | 2 & 0}\n")                              # one level, left to right: 0
var n = $(printf 'b\na\n' | sort | head -1)   # a pipe of programs
print("${n}\n")
print("${[3, 1, 2] |> sortBy(x => x) |> first(1)}\n")
```

```output
7
0
a
[1]
```

`&`, `^`, `|` and `orelse` have one precedence level and go left to right, as in
Zig, so `1 | 2 & 0` is `(1 | 2) & 0`. Use parentheses when you mix them.
