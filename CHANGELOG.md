# Changelog

## 0.16.0-alpha.13 (2027-01-01)

- `help trap` says that a Ctrl-C landing as a program finishes can be lost.
- `manpage.fromRoff` follows the definitions and conditions a page makes (`.ds`, `.de`, `.nr`, `.if`, `.ie`), so far fewer lines of pages such as `ssh`, `git` and `bash` are left out.
- Fixed: the tree-sitter grammar misread `.`, `,`, `[`, `]` and braces as arguments (`ls .`, `echo {a,b}c`).
- A test compares the function tables of the guides with `help`.
- `time.add` and `time.truncate` take an optional time zone, so that the result has the offset the zone has at that date (daylight saving).
- Fixed: `ui.box`, `ui.label` and the other drawing functions wrote escape codes when input was piped and output was a terminal.
- Fixed: `ui.menu` with a negative `selected` showed `Choose [0]` and returned -1; it starts at the first choice.
- Fixed: `term.readPassword` kept the carriage return of a Windows line ending.
- Fixed: `sortBy` with a two-item function, or with no argument, did not keep total rows last.
- Fixed: `{lang: null}`, `{big: null}`, `{si: null}` and `{align: null}` were errors; each means the default.
- Fixed: `math.round(x, 0)` and negative digits lost precision on large whole numbers.
- Fixed: `bytes.pack("f", ...)` wrote infinity for a number too big for 32 bits; it is an error.
- Fixed: `time.fromDos` accepted 60 and 62 seconds.
- Fixed: `path.dir("a//b")` returned `a/`.
- Fixed: `ui.rowAt(null, ...)` was an error; null is the whole screen.
- Changed: a decimal size above 1 or below 0 in `ui.split` is an error; 2.5 was read as 250%.
- Fixed: `ui.frame` with a partial rect showed the library's internals instead of saying what is missing.
- Changed: `ui.caps().colors` says `8` or `none` for such terminals; it said `16`.
- Changed: `gfx.checksum` includes the width and height, so its numbers differ from earlier versions.
- Changed: `text.regexEscape` also escapes spaces, `#`, tabs and line breaks, which the `x` flag skipped.
- Fixed: `time.format` ignored the `-` in `%-M`, `%-S`, `%-j` and other number codes.
- Fixed: some errors of `text.` and `regex.` functions did not name the group.
- Fixed: the tree-sitter grammar read a keyword used as a command argument (`sh --ex continue`, `echo for`) as the start of a statement.
## 0.16.0-alpha.12 (2027-01-01)

- Fixed: the tree-sitter grammar did not parse a command whose program is a variable, such as `$me -x script.dksh`.
- Fixed: `int()` of a number just outside the range of an int, such as `int(9.25e18)`, crashed dksh. It is a conversion error that can be caught, as other values too large are.
- Docs: every function and method says what it returns (`Returns`), and its arguments and defaults were read against the code; many rows that were wrong or missing are fixed.
- New manual page `dksh-reference(7)`: every `help` page, generated from the same source.
- New shipped module `manpage`: `manpage.toRoff` turns our Markdown pages into man(7), and `manpage.fromRoff` turns man(7) and mdoc(7) pages into Markdown, listing the lines it could not convert. `tools/mkroff.dksh` uses it.
- `help` usage lines of `pattern.replace`, `pattern.split` and `list.flatten` show defaults that can be typed (`all`, `none`); `null` was never accepted there.
- The reference docs have one source, `docs/source/*.md`; `tools/mkhelp.py` writes the `help` entries from it. Every `help` page is unchanged; `help --json` lists the entries in a new order.
- Docs: each `{name: value}` setting in a usage line has its own row, and the test requires it. `help regex` shows that you keep the result and call its methods, calls its argument `expression`, and says where the space goes in an optional word. `help errors` says that errors pass up through callers. `help color` lists the `DKSH_COLORS` names. The second copy of the usage line is gone.
- Fixed: `regex.replace(...)` and the other pattern methods written on `regex` itself suggested `text.replace(regex, ...)`, which is wrong. The hint now says to make a pattern and call the method on it, and the five `help regex.*` pages begin with that.
- Docs: every `help` entry that takes arguments lists each one and what it takes, and repeated sentences are gone. `tests/help_layout.py` fails when an argument in a usage line has no row.
- Docs: `help pty.write` says that writing after the program has ended is an error, as it has been since alpha.11.
- Docs: `help regex.test`, `regex.replace` and `regex.split` say what `s` and the other arguments are.
- Docs: new `help unicode` topic (also `utf-8`, `utf-16`) and a guide section; `help regex` and the guide end their regex text with patterns for other languages.
- Fixed: the tree-sitter grammar did not parse a `$` right before the closing quote of a double-quoted string, as in `"^a$"`, so highlighting broke there.

- Docs: new `help ascii` topic and an ASCII and Latin-1 section in the language guide.
- Docs: `help regex` and the guide's regex syntax are laid out in five steps, from plain characters to anchors, with what each pattern matches.
- Changed: in a double-quoted string `\0` followed by octal digits is one character, as `echo -e` and `PS1` read it: `"\033"` is the escape character. It was a NUL followed by the digits as text; write that as `"\x0033"`. Above 0177 is an error.
- Docs: new `help color` topic (also `colors`, `ansi`) and a Color section in the language guide: `term.style`, the codes, the reset and the prompt.
- Docs: `help term.style` is laid out in sections.
- Changed: keywords are drawn in bright blue (`94`) where they were dark blue (`34`), which is hard to read on a dark background. It applies at the prompt and wherever `help` and messages color code. `env.DKSH_COLORS = "+keyword=34"` brings the old color back.
- Docs: the examples of `help regex.replace` keep the text in a variable and print it before and after, so you see what was changed and that the original stays as it was.

## 0.16.0-alpha.11 (2026-12-26)

- Changed: an error from `csv.parse`, `tsv.parse`, `csv.load`, `tsv.load`, `csv.save`, `tsv.save`, `csv.stringify` and `tsv.stringify` names that function (`csv.parse: line 2: 3 fields where the first line has 2`). It said `from("csv")` or `to("csv")` for all of them, which a script that never wrote `from` could not place. The stages `from("csv")` and `to("csv")` still say their own name. The TSV error no longer tells you to use `to("csv")`.
- Fixed: `pty.write` after the program has ended gave no error, and the text went to a buffer nobody reads. It now stops with "the program has hung up", as `help pty.write` said it would.
- A `for (k, v in map)` (a habit from other languages) now says what to write: a loop has one name, `for (k in m)` goes over the keys, and the value is `m[k]`. It said "expression statement has no effect".
- The `--help` line of `-d`, `--debug` in a script that uses `cli.parse` reads "show debug output, if the script has any": the two flags only set `opts.debug`, and what that shows is up to the script. `help cli.parse` and the guide say so, with an example (`if (opts.debug) { ... }`).
- Fixed: a non-empty `NO_COLOR` kept bold, dim, underline and reverse in `term.style`, `ui.label`, `ui.box` and the `ui` canvas. It now sends no escape sequence at all, as no-color.org asks. (A menu that marks the chosen line with reverse shows no mark under `NO_COLOR`.)
- Docs: `help term.style` says what `NO_COLOR`, `TERM=dumb`, `DKSH_TERM_LEVEL=text` and a pipe do to the codes, and that there is no per-call switch; edge cases of `bytes.toInts`, `text.upper`, `text.repeat`, `text.fromAscii`, `table.parse`, `json.stringify`, `hash.sha256File`, `url.decode`, `envfile.parse`, `file.lock`, `lines`, `math.floor`, `numbers`, `flow.timeout`, `log.level`, `CommandError`, `list.flatten`, `term.bind`, `help` and `time.parse` (one argument or two).
- A backtick, `` `cmd` ``, gets a `help:` line: a command's output is `$(command)`. It was the one common bash habit with a bare error.
- Fixed: the error for a YAML text with two documents said that a merge key or a tag would also fail. They do not (a merge key stays a key named `<<`, a tag is ignored); it now says only that dksh reads one document.
- Docs, from a pass over every function entry of `help` (about 400, run by category; each claim below was run first): `help file.touch` no longer says a folder can be touched (it is an error); `help file.copy` says a replaced file keeps its own permissions; `help redirection` says a file that cannot be opened stops the script, and that `>&2`, `3>` and redirecting a call do not exist; `help regex.replace` says `${name}` (plain `$name` is not read); `help bytes.unpack` says `Q` is signed; `help testing.throws` says a plain string is text, not a pattern; `help pty.write` is right about a program that has ended; `help file.walk` about a link given as the folder. New notes on what a newcomer trips on: a list or map given to another name is the same one (`help arrays`); `list.sort`, `list.find`, `math.pow`, `math.log`, `int`, `operators`, `fn`, `for`, `time.parse`, `time.format`, `time.duration`, `time.when`, `glob`, `path.match`, `file.chmod` (octal), `file.write`, `csv.*`, `ini.*`, `table.parse`, `xml.*`, `yaml.*`, `json.parse`, `cli.parse`, modules, `ui.label`, `ui.box`, `ui.wrap`, `ui.canvas` and others. Found by running them, so each is a thing that surprised a reader.
- Docs: `dksh(1)` gives the right range of error codes (E0001 to E0129, with E0128 and E0129 among the habits from other shells), says the `hash` list is cleared at the next lookup after `PATH` changes, and the fish table writes `status()` for an expression. Read through line by line, and its examples run: the option, the bash, the builtin, the prompt and the debugger sections, `dksh fmt`, job control, Ctrl-R and the job messages on a terminal.

## 0.16.0-alpha.10 (2026-12-26)

- Docs: more of `help`, each rule run first. `help args`: everything after the script's name is an argument, even `-x`, `--help` and `--`; dksh's own options go before the name. `help records`: a record with no name is an error, not a quiet skip. `help hash`: the `hits` column, `set -h`, and a name that is not found fails with status 1. `help which`: `-a` lists the function, the builtin and every match in `PATH` order, and a missing name stops a script unless it is an `if` condition or `status(which NAME)`. `help modules`: `pub` covers functions and constants, and the two errors (a name that is not `pub`; a module not found, which lists where it looked). `help flowchart`: the script is not run, `--calls` goes with `svg` or `edges`, an unknown `--function` lists the valid ones. `help crash-dump`: no dump for a clean run or a caught error, `up` to see the caller's variables.
- Fixed: in the branch of an `if` on a command, `status()` is that command's own status, as `$?` is in bash. In the `else` after `grep -q x file` found nothing it was 0; it is 1 now (2 after `ls` of a missing path, 127 for a missing command). A branch in which no command runs leaves the status the script had, so a script that ends in such an `if` still exits as before. An `if` on an expression leaves the status alone.
- An undeclared variable with no similar name now gets a `help:` line: `a variable must be declared before it is used: `var n = ...``. It had none, and `echo $n` (a shell habit) is the usual way to meet it.
- The welcome a new user gets starts with what to read (`help`, `help coming`, `man dksh`, `dksh config tui`) and the language in one line; the `|>` explanation, which came first, follows it.
- Fixed (issue #2): `cli.parse`'s `--help` printed `(default: )` after an option whose default is the empty text, which tells the reader nothing. An empty text now shows no default, as a switch and an empty list already did; a default with something in it (`"world"`, `1`, `0`) is still shown. The guide and `help cli.parse` say which defaults are shown. The report's two other points (a `metavar`-like key to name the value, `[args...]` in the usage line of a script that takes none) are requests and are not done.
- Docs: `help if` and the guide say how to negate: a command takes `! cmd` with a space (`if ! grep -q x f { }`); a true-or-false value takes the `!` inside parentheses (`if (!done)`). `if !done` is read as a command called `!done` and fails, and `if !(n > 3)` is a syntax error; before, the help said only that `!` reverses. Also: the condition in parentheses must be a bool (an int, text or null is an error), with a second example. `help datetime`: a difference of two dates is a float of seconds, `weekday` is a name (`Saturday`), `unix` is seconds since 1970, and `time.add` stops at the end of a shorter month (31 January plus a month is 28 February).
- Docs: more of `help`, each rule run first. `help yield`: a sequence read twice is an error (call the function again), an endless one is cut short by `first(3)`, with an example. `help subshell`: returning anything but data is an error, and `exit` with a status other than 0 raises an error where the subshell was called (`try` catches it), with an example. `help test`: failures show their line, `dksh --test` ends with status 1 when a test fails, a normal run ignores the blocks. `help exit`: a negative number wraps (-1 is 255) and a non-number is an error. `help numbers`: whole-number division and `%` cut toward zero (`-7 / 2` is `-3`, `-7 % 2` is `-1`), whole-number division by zero is an error and a float gives `inf`, arithmetic that passes 64 bits is an error, and there is no `**`. `help status`, `umask`, `set`, `command`, `switch`, `fn` and `variables` were checked the same way and needed nothing.
- Docs: `help for` and `help defer`, and the same sections of the language guide, say what they left out, each rule run first: `for` goes through a list, a map (keys, in the order added), a range or a sequence, and text is an error (E0019: use `text.chars(s)`); a range that does not go up does not run; a `defer` runs at the end of its own block, so in a loop it runs every round, and sees the variables as they are then. Both have a second example. The Enums section now says exactly when `dksh -n` checks a `switch` on an enum (the value is `Name.member` or a variable set to one, or an arm is written `Name.member`) and when it cannot (a function's parameter or result).
- Changed: `dksh(1)` is made from `docs/manpages/dksh.md` like every other page; `docs/man/dksh.1` is no longer written by hand (`zig build manpages` writes it, `manpages-check` and the tests fail when it is stale). The Markdown page, which `dkman` shows, is now the whole manual of the command: it gained the sections that only the roff page had (COMING FROM BASH, SETTINGS, SHEBANG, INTERACTIVE USE, JOB CONTROL, DEBUGGER, LOGIN SHELL), and loses nothing the roff page said about options, environment variables and builtins (checked by name against `dksh --help` and `src/envvars.zig`). The roff page's language reference (values, strings, operators, control flow, functions, classes, regular expressions, the list of built-in functions) is dropped from `dksh(1)`: `dksh-language(7)` and `dksh-scripting(7)` have it in full. `man dksh` therefore got shorter (2376 lines to 1523) and `dkman dksh` longer (638 to 1237).
- New: `dksh(1)` has SECURITY CONSIDERATIONS (what the history file holds and with what permissions, scripts as programs), PRIVACY (nothing is sent anywhere) and SIGNALS (what Ctrl-C, Ctrl-Z, hang-up and TERM do at the prompt and in a script, and as process 1).
- Docs: the Enums section of the language guide says that an enum is not a number (`int()`, `<` and map keys are errors), that a `switch` on an enum must name every member, and has an example that the tests run.
- Fixed: the roff pages made from Markdown showed `*italic*` with its asterisks (80 places in `dksh-language(7)`); the generator sets it in italic now. The groff check runs `tbl`, since the page has tables.
- Docs: `help class` explains inheritance in full (one parent, overriding and `super`, the inherited `init`, the `super.init` rule, no redeclared fields, `isInstance`) with a second example, and `help extends`, `help super` and `help inheritance` open it; before, they said "nothing about extends". `help enum` says that a switch on an enum must name every choice, that an enum is not a number (no `int()`, no `<`, no map key) and shows a switch.
- Docs: the example in `help struct` has a method (`fn move(dx, dy)` changing the struct through `self`) and a copy, and the text says a method changes the struct it was called on.
- Fixed (issue #1): the `0.16.0-alpha.9` source tarball had no `zig-pkg/`, so a plain `zig build` from it needed the network (alpha.8 had it, added by hand). `scripts/release.sh` now adds `zig-pkg/` to the tarball itself, byte-for-byte reproducibly, and runs the new `scripts/check-tarball.sh`, which fails the release when a package named by `build.zig.zon` (or by one of those) is missing. Checked: the alpha.9 tarball fails the check; a tarball made the new way passes it and configures with no network and an empty Zig cache, where one without `zig-pkg/` fails on the first fetch. The Zig hash of the tarball does not change. The alpha.9 tarball on GitHub is not replaced; the next release carries it.
- Changed: `zig-out` is laid out like a root file system: the program, the helper, the manual pages, the documents, the modules, the examples and the editor files are under `zig-out/usr/{bin,lib,share}`, and the system configuration under `zig-out/etc`. Before, `bin`, `lib` and `share` sat beside `etc` at the top. A packager copies `zig-out/` over `/` (or `usr/` and `etc/` each to its place); the tests, the README and the guides use the new paths (`zig-out/usr/bin/dksh`, `XDG_DATA_DIRS=$PWD/zig-out/usr/share`).

## 0.16.0-alpha.9 (2026-12-25)

A note on the words below. **Breaking** is kept for a change that stops a working script from parsing or running. **Changed** is a mistake that used to pass silently and is now an error: a script that was relying on the bug sees it. Checked against every dksh script on the maintainer's system (about 110, including `dkreport`, the `dkde-*` scripts and the `dkbuild` ones): the only one that did any of these was `examples/tetris`, which declared a function twice, and it is fixed.

- Fixed: under `ulimit -v` (or `LimitAS=` in a service) the heap was a quarter of what the limit allows: the size was halved to a power of two and then halved again, so a 1 GiB limit gave a 256 MiB heap and 250 MB of live strings ended the script with `dksh: out of memory`. The heap is now two thirds of the largest size that fits. Without a limit nothing changes (16 GiB of address space, used as needed).
- Fixed: with the heap nearly full the collector ran again after almost every allocation, each time marking all the live data and freeing nothing: `file.walk("/")` under a 1 GiB limit took 26 s, against 2.4 s for a third of the paths. A collection forced by a full heap now waits until a sixteenth of the live data has been allocated since the last one; otherwise the allocation fails as it does when a script has used all its memory. The same walk now ends in 9 s with 1.1 million paths. (`file.walk` collects once before it raises its out-of-memory error, so the error can still be made.)
- Fixed (found by an audit of the shell and the language):
  - A redirection on a command that cannot run (`nosuch < file`, `nosuch <<< text`, and `read x <<< text`, a habit from bash) left the shell's standard input redirected: the shell read the file as its commands and then exited. It is undone now.
  - `trap("INT", fn)` ran only in a loop; when the line was one program, Ctrl-C ended the program and the handler never ran, against `docs/shell.md`. It runs once, after the program.
  - A paste kept the body of an escape sequence (`ESC [ 31 m` left `[31m` in the line); it is dropped whole now. Alt-Left and Alt-Right move by word, as Ctrl-Left and Ctrl-Right do.
  - `cd` and `rmdir` complete directories only, not plain files.
  - `time.format`: no `+` before `%U %W %V %y %C %D %x`; `%Y` and `%F` write four digits (`0005-01-02`). **Changed:** a code it does not know (`%Q`, `%f`, `%L`) is an error that names it, where it was printed as it stood.
  - **Changed:** `int("_1")`, `int("1_")` and `int("1__0")` are errors (they gave 1, 1 and 10); an underscore stands between two digits, as in `int("1_000")`.
  - **Breaking:** a function declared twice in one scope is an error, as a `var` is. The second used to replace the first without a word. A file that does this fails to parse and names the line; `examples/tetris/tetris.dksh` did it, and is fixed.
  - **Changed, in a corner:** `==` between an int and a float is exact. `9007199254740993 == 9007199254740992.0` was true (the int was turned into a double); it is false now, as in Python and JavaScript. `1 == 1.0` is still true.
  - Security: Ctrl-X Ctrl-E wrote the line to `/tmp/dksh-edit-PID.dksh`, a name another user could guess and make a link to a file of yours, which the line would then overwrite. It now makes a directory of its own (random name, mode 0700) and removes it after. `dksh fmt FILE` writes the file by way of a temporary one and a rename, as `.save` does; a full disk or a kill no longer leaves the source cut short.
  - A script that started many background jobs (`cmd &` in a loop) kept every finished one as a zombie until `wait` or exit, and could run out of process numbers. Finished jobs are collected as each new one starts. (Found by the robustness audit.)
  - The history file is cut to its last 8 MiB when it passes 16 MiB (a 200 MB file took 10 seconds to load at each start). `text.replace` refuses a result over 1 GiB, as `text.repeat` does, instead of running out of memory. The `dksh-ffi` helper answers a negative or tiny pointer with an error instead of dying of a signal.
  - A script stopped by SIGTERM (a `kill`, a `timeout`, a service stop) takes the programs it is running with it (they get SIGTERM); before, a pipeline was left behind. A background job (`cmd &`) goes on, as before. Linux only: it uses `PR_SET_PDEATHSIG`; on FreeBSD, NetBSD and OpenBSD a killed script still leaves its programs behind (FreeBSD has `procctl` for it, NetBSD and OpenBSD have no such call), found when the BSD tests ran.
  - `exit` and Ctrl-D with a job stopped by Ctrl-Z say so and stay; the next one leaves, as in bash. Before, the job was ended without a word.
  - New: the line editor's keys can be changed. A `[keys]` table in `config.toml` (`"ctrl-o" = "ctrl-k"`) or `term.bind(key, as)` makes a key do the work of another; `term.unbind(key)` and `term.bindings()`. `"none"` turns a key off. Enter, Ctrl-C, Ctrl-D, Ctrl-Z and Ctrl-J stay. There is still no vi mode; see `docs/shell.md`.
  - Docs: "Coming from bash" has a second table with 40 more habits (`"$HOME"` in quotes, `shift`, `getopts`, `${x%.txt}`, `until`, `pushd`, `set -o pipefail`, `time`, `!!`...) and the dksh way for each; `man dksh` has the same as COMING FROM BASH, and `tests/manpages.py` fails if the two differ. A trailing `\` continuing a command is documented.
  - Fixed: Ctrl-X Ctrl-E (open the line in `$VISUAL`/`$EDITOR`) did nothing on macOS, with no message, and on OpenBSD the kernel killed the shell: it asked for the random name of its private directory through the Linux system call interface, whose numbers mean something else there (on OpenBSD, `mkdirat`). It uses the same layer as the rest of the shell now. Found by the macOS runs of CI and by the OpenBSD tests; checked on Linux, FreeBSD, NetBSD and OpenBSD, and the macOS runs of CI check it again.
  - `sys.services()` knows dinit (what FenrirOS runs). It raised "no service manager known: systemctl is not installed" there. It reads the directories dinit searches (`/etc/dinit.d`, `/run/dinit.d`, `/usr/local/lib/dinit.d`, `/lib/dinit.d`), so the names and `enabled` (a link in a `boot.d` there) work for any user; `running` needs `dinitctl --system list`, which dinit allows to root, and is `null` otherwise. OpenRC, runit, s6 and sysvinit are not supported: the maintainer cannot run them, and a patch from someone who can test one is welcome (`src/services.dksh`).
  - `text.split(s, null, limit)`: null for the separator is the default (white space), so a limit can be given with it.
  - `yaml.parse` of several documents says `yaml.parse: invalid YAML: ...` and names what dksh cannot hold (a merge key, a tag).
  - `!!`, `!$` and `time cmd` get a `help:` line (`Up`, `Alt-.`, `time.measure(fn)`); the hint for `bind` no longer points at a `help keys` that is not about the editor.
  - `man dksh` lists the editing keys of this release; before, only `docs/shell.md` did.
  - Tests: `tests/interactive/debugger.py` and `stage_jobs.py` depended on the host's `cat` (util-core's draws a frame on a terminal and pages); they use `sed -n p`. New: `redirect_missing.py`, `trap_int.py`, `multiline.py`, `editing.py`, and the goldens `audit_fixes`, `duplicate_fn`, `fn_inner_scope`.
- New: line editor keys. Undo (Ctrl-_, Ctrl-/ on most terminals, or Ctrl-X Ctrl-U), Alt-Y (the kill before the one Ctrl-Y brought back), Alt-. (the last word of the previous command, and again of the one before), Alt-U / Alt-L / Alt-C (change the case of a word), Ctrl-V Tab (a literal Tab), and Ctrl-X Ctrl-E (edit the line in `$VISUAL` or `$EDITOR`; the result comes back to the prompt and is not run). Ctrl-P and Ctrl-N move between the lines of a multi-line command like Up and Down. vi mode is not provided; `docs/shell.md` says so and asks for a contribution from someone who can test it.
- New: Alt-Enter in the line editor inserts a newline at the cursor (a command of several lines can be typed, and a recalled one split), and Up/Down move between the lines of such a command, going on to the history only from its first or last line. Before, Up always left the command for the history, so a recalled multi-line command could not be edited in the middle, and Enter only continued a line that was unfinished, always at its end. Single-line commands behave as before.
- **Breaking:** every error a builtin raises now starts with the builtin's name, not only the type errors: `json.parse: invalid JSON at line 1, column 7: ...`, `time.parse: not a date or time: "x"`, `math.hex: a width is 1 to 64 bits, got 65`, `toml.stringify: a TOML document is a map, got int`, `list.collect: this sequence has already been used; ...`, `kill: unknown signal: NOSUCH`. The name is added in one place (`Interp.raise`), from the builtin that is running; script code, `error()`, `assert`, `exit`, `sys.requires` (a message for the person who runs the script) and `flow.timeout` keep their text. Error classes, `e.path`, codes and statuses are unchanged. A script that compares a whole `e.message` needs the prefix, or `text.contains`/`text.endsWith` on the part it means. `tests/stdlib_edges.names` counts 78 messages that still lack a name (most of them name their operation another way, such as `to("csv") needs records`), down from 1,003.
- Errors for a value of the wrong type name the function in about 65 more places (`text.upper: the argument must be a string, got int`, `int: the text must be ...`, `re.test: the argument must be ...`, `csv.load: the path must be ...`, `ini.parse: the text must be ...`). Same rule as above: a script that compares a whole message needs the prefix. `tests/stdlib_edges.names` now counts 373 messages that still lack their function's name, down from 1,003.
- New: `DKSH_DESCRIPTIONS=off` (also `0`, `no`, `false`) turns off every program description, dksh's own and the files in `structured/`: `|>` then gets each program's own text and nothing is shown as a table. Set it in a script or a test that must give the same result on a system with other description files installed (`env.DKSH_DESCRIPTIONS = "off"`). `DKSH_TABLES=off` is unchanged and narrower: it stops the tables at the prompt only, and records for `|>` stay, as the manual always said; the one-line summary in `help` and `dksh --help` claimed more and now says so. (On FenrirOS, `util-core`'s `wc` and `ls` ship descriptions, so `seq 3 |> command wc -l` gives a record, not text, unless this is set.)
- Fixed: `dksh-language(7)` and `dksh-scripting(7)` had not been regenerated after the guides gained new examples; `python3 tools/mkmanuals.py` and `dksh tools/mkroff.dksh` ran again.
- Tests: `tests/stage_stream.py` and `tests/spec/structured_pipeline.dksh` no longer read the host's description files (`XDG_DATA_DIRS` is `/nonexistent` there); `sys_shape` allows a `null` `version` and `versionId`, as the manual says a field `os-release` lacks is `null`.
- **Breaking for scripts that compare error text: the message of a failed call now starts with the name of the function.** `file.read("x")` used to say `cannot read x: No such file or directory`; it now says `file.read: cannot read x: No such file or directory`, as `file.readAt`, `file.copy`, `file.walk` and the others already did. A script that logs `e.message` could not tell which call failed. Nothing else changes: the error class (`FileError`), its `path`, the `E0020` code and its "similar name" hint, and the exit status are the same.
  - File errors, old text to new: `file.read`, `file.write`, `file.append`, `file.lines`, `path.type` (`cannot look at`), `readStdin` and `file.lines()` on standard input (`cannot read standard input`), `hash.sha256File` and the other `hash.*File` functions, `gfx.loadObj`, `cwd` (`cannot read the current directory`) and `sys.hostName` all gain `NAME: ` in front, so `cannot write x: ...` is `file.write: cannot write x: ...`.
  - The loaders and savers `json`, `toml`, `yaml`, `xml`, `ziggy`, `csv`, `tsv`, `zsv`, `envfile` and `ini` (`.load`, `.save`; `zsv.schema`) do the same: `json.load: cannot read x: ...`, `ini.save: cannot write x: ...`.
  - A value of the wrong type now names the function and the argument: `path must be a string, got int` is `file.read: the path must be a string, got int`. This covers `exists`, `isFile`, `isDir`, `isLink`, `glob`, `regex`, `file.read`, `file.write` (also `the contents`), `file.append`, `file.lines`, `path.type`, `path.base`, `path.dir`, `path.short`, and the loaders and savers above. `int("5", 99)` says `int(): base 99 is not between 2 and 36`.
  - **To update a script:** a test for part of the text, such as `"cannot read" in e.message`, still works. A test that compares the whole message, or that asks `startsWith("cannot read")`, needs the prefix, or better stops reading the text: catch the class (`catch (e: FileError)`) and use `e.path`. `e.message` is for people, not for programs.
  - Not changed: the messages of `dksh` itself when it cannot open a script (`dksh: cannot read nosuch.dksh`, status 127).
- Fixed: `file.walk` on a tree too big for the memory left (`file.walk("/")` under `ulimit -v`) ended the whole script with `dksh: out of memory`. It now raises an error a script can catch, `file.walk: out of memory after N paths; walk a smaller directory, or narrow it with `type`, `depth` or `hidden``, and the script goes on. A tree that fits is walked as before.
- `list.sample`, `bytes.random` and `sys.services` name themselves in their errors, as the changes above do for the file functions (`bytes.random: how many bytes must be an int, got null`).
- Documentation: `file.walk` (an array of strings, each starting with the directory you gave), the `text` functions that cut, search, trim, pad and fit, which `list` calls change their argument and what they return, regex named groups and the empty results, `file.append`, `readAt`, `chmod`, `symlink`, `readLink` and `touch`, and `list.shuffle`, `list.sample`, `sys.uuid` and `bytes.random` now have runnable examples that show the result. `text.cut` gives `null` when the separator is absent, and `list.remove(map, key)` gives `null` for a missing key; both are now written down.
- `cli.parse`: a short option may be one or two characters (`short: "if"`, typed `-if`, `-if=VALUE` or `-if VALUE`). A word that is exactly a two-character short wins over reading the same letters as grouped switches. New `named: true` options are typed as plain words `name=value`, as `dd` takes `if=` and `of=`; with named options and no positionals, an unknown `name=` is an error. The `--help` columns stay aligned. The help and the documents now say that `-h`/`--help` and `-d`/`--debug` come free, what `opts.args` holds, that a switch never takes the next word, and that a missing value ends the script with status 2.
- `cli.parse`: `--no-NAME` turns a switch off; `type: "count"` counts how often a switch is typed (`-vvv`); `env: "NAME"` reads the value from an environment variable when it was not typed (typed beats the variable, which beats the default).
- `cli.parse` takes `commands`: subcommands, each with its own `help`, `about` and `options`. `opts.command` names the one typed; `--help` lists the commands, and `tool add --help` shows that command.
- New library functions: `file.walk(dir, {type, depth, hidden})` lists everything under a directory at any depth; `file.chmod`, `file.chown`, `file.symlink`, `file.readLink` and `file.touch` change what `file.read` and `file.write` cannot; `list.shuffle`, `list.sample`, `sys.uuid` and `bytes.random` give random order, picks, identifiers and bytes; `text.padRight` and `text.center` join `text.padLeft`.
- `help --example NAME` prints only the example code of an entry, to copy or redirect into a file.
- The full-screen `help`: dragging the mouse over a page selects text and copies it to the clipboard (OSC 52) when the button is let go, and only the page is selected, not the topic list. `c` in a page opens a copy view with the mouse left to the terminal. `ui.text` takes `select: {x1, y1, x2, y2}` and returns `selection`.
- `help arrays` and the language reference say that `[]` and `{}` are the empty array and the empty map, with an example. `help cli.parse` has an example of `named: true`.

## 0.16.0-alpha.8 (2026-12-24)

- Releases carry a Debian package, `dksh_VERSION_amd64.deb`, built on Ubuntu 26.04 (`tools/mkdeb.sh`).
- regex-zig 0.9.0. Regular expressions behave as before.
- The Markdown forms of `dksh-language(7)` and `dksh-scripting(7)` keep their fenced code blocks and each block's language, so a reader can colour them.
- Fixed: `mandoc` warned about empty paragraphs in `dksh(1)`.
- Fixed: a signal that arrived during the last command of a script had its `trap` skipped. With an `EXIT` trap too, a signal handler that called `exit` cut the `EXIT` handler off before it did anything. The signal's handler now runs first, then the `EXIT` handler.

## 0.16.0-alpha.7 (2026-12-24)

- The manual pages, guides and error-code pages (`dksh --explain`) were rewritten for someone who has not scripted before, with the detail that left the `help` pages.
- Fixed: `file.move` to another file system wrote through a symbolic link at the destination (making or overwriting the file it named); the link is now replaced, as by `mv`.
- Fixed: `echo`, `pwd` and the other builtins reported success when what they printed could not be written (`echo x > /dev/full`); they now say so and fail with status 1. `pwd` and `$(pwd)` printed `/` in a deleted directory; it is now an error.
- Fixed: a redirection that cannot be opened ended the script even after `||`, in `if`, `!`, `status()`, under `set +e` or in a function used as a condition. It is now a failed command with status 1; where nothing handles it, the script stops as before (and `catch (e: FileError)` still takes it).
- Changed: `3> f`, `0> f`, `2< f`, `3>&-` and the like were silently taken as words; they are now syntax errors, before any file is touched (`echo 3 > f` is still the word `3`). `0<` is `<`. `>|`, `<>`, `>&N`, `trap 'cmd' EXIT` and a comma after a struct or class field say what to write instead. `&>>` is new. A bare `> file` empties or creates the file.
- Fixed: a background job that failed or was killed was reported `Done`; it now says `Exit 3`, `Terminated`, `Killed` and so on. `wait` takes a process id (`jobs -p`) and `%+`.
- Changed: `INT` and `QUIT` that the parent ignored stay ignored in the programs dksh runs (`PIPE` is still put back to its default, so `yes | head -n 1` ends quietly under a service manager that ignores it). Background jobs of a script or `-c` string ignore `INT` and `QUIT`, as in `sh`.
- Fixed: `dksh -n` (and `-n -s`) with the script on standard input ran it; it is now only checked.
- `-s` reads the script from standard input, the words after it being its arguments. Options may follow `-c` (`-c -- cmd`, `-c -e cmd`): a command string that starts with `-` now needs `--` before it.
- `profile.d`: files and directories that root's group (gid 0: `root` on Linux, `wheel` on BSD and macOS) can write are loaded. `DKSH_PROFILE_D_GROUP_WRITE=1` or `--profile-d-group-write` loads those any group can write; world-writable and other users' files are still refused.
- Changed: a line ending in CR LF loses both characters in the `lines` stage and `text.lines`, as it already did in `file.lines`, and in `input()`. A script that joins such lines again now writes LF line ends (`text.unix2dos` gives CR LF back).
- Changed: `ini.save` and `envfile.save` keep the comment lines, blank lines, order (and `export`) of an existing file and change only what differs; they no longer overwrite a file that does not parse.
- Changed: `re.replace(s, r, 0)` replaces nothing (it replaced everything), and `re.split` refuses a limit of 0, as `text.split` does; a negative count or limit is an error. Leave the count out to mean all.
- Changed: `math.min`, `math.max`, `math.clamp` and `math.sign` give `nan` when given `nan`, wherever it stands.
- Fixed: a UTF-8 byte order mark broke `ini`, `envfile` and `json` parsing and loading (and the first record of `from("jsonl")` on a string). `toml.save` dropped the comment at the top of a file when the first key was removed. `file.copy` wrote through a dangling symbolic link. Errors of `list.sum`, `list.sort`, `list.reverse`, `list.chunk` and `text.lines` named another function. `help sys.platform` now lists every value.
- New: `list.find(items, condition)` gives the first item that passes, or `null`; `list.merge(map, more...)` joins maps into a new one, a later value winning; `path.match(name, pattern)` tests a string against a wildcard pattern.
- Fixed: `exec > file` (and any `exec` with only redirections) did nothing; the redirections now hold for the rest of the shell, as in `sh`. `help --text categories` found nothing. `path.join("a//", "b")` gave `a//b` (slashes after a colon, as in `http://`, are kept). `math.min` and `math.max` given a list beside other values now say what is wrong.
- Fixed: `uniq` and `list.unique` kept both `1` and `1.0`, which are equal. `bytes.formatSize` printed "1024 KiB" just under 1 MiB. `ffi` cut an integer argument that did not fit its type; it is now an error (both signed and unsigned readings of the type's bits are still accepted). The documents said `log.fatal` writes when the level is `off`; it does not.
- `cli.parse` options take `positional: true`, for plain words filled by their place (`--help` names them, and a missing or extra word is an error), and `choices: [...]`, the only values allowed. With positionals, `opts.args` is empty.
- The `help` pages were rewritten for someone who has not scripted before, and `help` can show several examples for an entry.
- The error for a `grep`, `egrep`, `fgrep`, `rg`, `diff`, `cmp`, `test` or `[` that exits 1 now has a `help:` line: 1 is their answer ("no match", "differs", "false"), not a failure, and the line points to `capture(cmd)`, `status(cmd)`, `if cmd { }` and `cmd || true`. Other statuses and other commands are unchanged. The errors section of `docs/language.md` says the same and lists `capture(...)` among the places a failure does not stop a script.

## 0.16.0-alpha.6 (2026-12-21)

- Fixed: tables of `ls` had no colors but folders and links when `LS_COLORS` was not set, which is usual when dksh is the login shell (`dircolors` runs in `.bashrc`, not here). They now use GNU `ls`'s built-in colors then: an executable green, a pipe yellow, a socket magenta, a device bold yellow, setuid and setgid files, and the sticky and other-writable folders; folders and links keep dksh's own colors (`DKSH_COLORS`).
- Fixed: a link in a table of `ls` (`ls -l`) shows where it points, `name -> target`, as `ls -l` does (`/lib -> usr/lib`). Only the name is colored; the arrow and the target are not. The target comes from the `link_target` field of `ls --json`.
- `file.lock(path, fn, {timeout, shared})` runs `fn` while the script holds a lock on a file, so scripts take turns, and gives back what `fn` returns. The lock is `flock(2)` (the program `flock` and other tools see it), is let go when `fn` ends in any way and by the system if the process dies, is not inherited by the programs `fn` starts, and a second lock of the same file inside `fn` is an error, not a hang. `timeout` waits that many seconds (0 tries once; Ctrl-C, traps and time limits end a wait); `shared: true` takes a lock that other shared locks may share. A lock not got raises the new `LockError`, a `FileError` with `path`. Design: `docs/decisions/0007-file-lock.md`.

- The `pty` group runs a program on a pseudo-terminal: `pty.spawn(argv, {cwd, env, clearEnv, rows, cols, controlling})` gives a `Pty` handle; `pty.read`, `pty.write`, `pty.resize`, `pty.wait`, `pty.kill`, `pty.close` and `pty.ready` act on it. The program's output is bytes as it wrote them; at most 16 are open and each is closed when the script ends. `controlling: false` keeps the pty from being the program's controlling terminal, for a sandbox launcher such as `bwrap --new-session`. See `docs/decisions/0008-pty.md`.
- `term.readBytes(seconds, {ctrlC})` gives the bytes typed, undecoded, to forward them to a program on a pty.
- `term.writeRaw(bytes)` writes bytes to the terminal unchanged (unsafe for untrusted text) and is in order with `print` and the other `term` calls.

- Fixed: pasting at the prompt. A pasted newline ran the line at once, so a pasted block of commands ran before it could be read, and a pasted Tab started completion and was lost. The editor now asks the terminal for bracketed paste: the pasted text goes into the line unchanged (other control characters dropped) and runs when you press Enter. See `docs/decisions/0011-paste.md`.
- Changed: `dksh -c 'program args'` where the string is only one external program now *becomes* that program (as `bash -c` does) instead of staying as its parent. Tools that run `$SHELL -c` (`ssh host cmd`, `script -c`, `su -c`, cron) then reach the program with signals, `kill` and the exit status, and no wrapper shell is left. A failing lone program no longer gets dksh's "command failed" report: its own message is all there is (add another statement, or run it in a script, to get the report). See "Running a string" in docs/shell.md.
- Fixed: pasted lines after a command that asks for a password (`sudo`, `ssh`) were lost or taken as the password, on a terminal that does not mark pastes. dksh now keeps what has arrived after Enter and runs it as the next lines when the command ends. (With a marked paste nothing runs until Enter, as before.)
- Added: Alt-W copies the line to the terminal's clipboard (OSC 52) and to Ctrl-Y; the text killed with Ctrl-K, Ctrl-U, Ctrl-W lasts across lines, so Ctrl-Y brings back what an earlier line killed. See "Copy and paste" in docs/shell.md.
- `dksh config check` looks at every file dksh loads at start (the system and user `profile.dksh`, `config.toml`, `dkshrc.dksh`, and the files of `profile.d` and `dkshrc.d`), runs none of them, and reports files that do not parse, errors and warnings, a setting that is not allowed, and a file others can change. `--fix` renames functions that moved into groups (keeping `NAME.bak`) and takes world-write away.
- `sys.version()` gives the running dksh's version as a record, and `sys.requires("0.16.0-alpha.6")` ends a script with a clear error when dksh is older, ordered as semantic versions are (`alpha.5` < `alpha.10` < `rc.1` < the release). The version in `build.zig.zon` now moves to the next one when work begins after a release: see `docs/decisions/0009-version.md`.

## 0.16.0-alpha.5 (2026-12-19)

- Releases carry the VS Code extension, `dksh-VERSION.vsix`, listed in `SHA256SUMS`.
- The MCP server is installed, as `share/dksh/tools/mcp/server.dksh` with its README, so that each release carries the one that goes with its dksh.

## 0.16.0-alpha.4 (2026-12-18)

- The welcome also names `env.DKSH_TABLES`, which turns the tables at the prompt off and on in one shell.

## 0.16.0-alpha.3 (2026-12-18)

- The welcome a new user gets now shows `|>` with `|`, which programs give records, and how to turn that off and on; `dksh --welcome` prints it again.

## 0.16.0-alpha.2 (2026-12-18)

- `tools/mcp/server.dksh`: an MCP server, written in dksh, that gives a language model a `dksh` tool which runs a script and returns its output, errors and exit status. The tool's description teaches the differences from bash. See `tools/mcp/README.md`; `tools/mcp/test.py` runs in `zig build spec`.
- The starter `~/.config/dksh/profile.dksh` (in `etc/skel`) now puts `~/.local/bin` first on `PATH`; it was a commented line. An account that already exists is not changed.
- Fixed: on OpenBSD `sys.services()` was always empty: a function named `rcctl` inside it hid the `rcctl` program.
- The tool tests run on the BSDs: they no longer assume Linux's `/proc`, library names, `bash`, `setsid` or journal. `docs/man/dksh.1` has no `mandoc` warnings.
- Fixed: the cheat sheet `docs/llm.md` named `repeat` and `push`; they are `text.repeat` and `list.push`.
- A Pygments lexer for dksh, `editors/pygments/dksh_lexer.py` (installed to `share/dksh/syntax/`), for documentation tools and static sites that colour code with Pygments 2.19 or later: `pygmentize -l dksh_lexer.py:DkshLexer -x`. Its word lists are written by `editors/pygments/gen.py` from `src/helpdata.zig` and `src/parser.zig`. `tests/pygments_lexer.py` (in `zig build spec`) fails when a list is stale, when a keyword, command, function, library function, stage, field or method does not get its token type, or when any `.dksh` script of the repository or dksh block of the documents gives an Error token; `tests/toolsync.py` also checks the lists and that the prompt's keyword list (`src/repl.zig`) has every keyword of the compiler.

## 0.16.0-alpha.1 (2026-12-15)

- VS Code extension, from an audit: the setting is now `dksh.trace.server` (the one the language client reads; `dksh.server.trace` did nothing and is gone); `${ }` and `$( )` nest braces and parentheses in the grammar; the names in `fn`, `class`, `struct`, `enum` and `extends` declarations, method calls after a dot, `self` and `super`, `int`/`float`/`string`/`bool` types and `2>&1`, `2>`, `&>` and `<<<` are scoped; F5 with no `launch.json` runs in the file's folder (an explicit `cwd` wins); categories, keywords, `.vscodeignore`, a committed `package-lock.json` and the unused dynamic-configuration activation event removed; the README lists every setting, command, snippet, debugger option, limit and troubleshooting step; `docs/PACKAGING.md` says how to set the extension version at a release (alphas need a plain `x.y.z` and `--pre-release`). `tests/vscode_grammar.py` checks the scopes.
- Text: `text.split(s)` cuts at runs of white space and `text.split(s, sep, limit)` stops after `limit` pieces; `text.cut(s, sep)` splits at the first `sep` only; `text.trim`, `text.trimStart` and `text.trimEnd` take the characters to remove; `text.trimPrefix` and `text.trimSuffix`; `text.replace(s, old, new, count)`; `text.fit(s, columns, {align, ellipsis, fill})` makes text exactly that many terminal columns; `text.encode` and `text.decode` for `utf-8`, `utf-16le`, `utf-16be` and `latin1`; `text.regexEscape`. The `disk`, `evtx` and `registry` modules use `text.decode` and `text.encode` instead of their own UTF-16 loops.
- Lists, bytes, math, hash and path: `list.repeat(v, n)` (arrays and maps are copied for each place), `list.range(start, end, step)`, `bytes.slice(s, start)` (the length is optional), `math.round(x, digits)`, `hash.hmac("sha256" or "sha512", key, message)`, `path.clean(p)` and `path.relative(p, base)`.
- Added at the owner's request, although the audit found programs or stages that do the same (`mkdir -p`, `cp`, `mv`, `rm`, `ls`; `bytes.unpack`; the stages and the `in` operator):
  - `file.mkdir(path)` (parents too, no error when it exists), `file.copy(src, dst)`, `file.move(src, dst)` (`dst` may be a directory; a file crossing file systems is copied and removed), `file.remove(path)` (a file, a link or an empty directory, never a tree) and `file.list(dir)` (sorted names). They use the system layer of `file.read`, so they build for every system dksh runs on; errors name the path and the reason.
  - `bytes.u8`, `bytes.u16`, `bytes.u32` and `bytes.u64(s, at, {big: false})` read one number at an offset; the `evtx`, `registry`, `disk` and `journal` modules use them instead of `bytes.unpack(...)[0]`.
  - `math.gcd`, `math.divmod` (as `/` and `%`: toward zero, the remainder has the sign of the dividend), `math.trunc` and `math.isNaN`.
  - `list.sum`, `list.any`, `list.contains`, `list.sort`, `list.reverse`, `list.unique`, `list.flatten`, `list.zip`, `list.chunk` and `text.contains`, `text.indexOf`, `text.lines` run the code of the stage or operator of the same meaning (`sortBy`, `reverse`, `uniq`, `flatten`, `zip`, `chunks`, `any`, `lines`, `in`, `list.indexOf`), so there is one behaviour; each help text names it. `text.padLeft(s, width, fill)` pads by terminal columns, `text.title`, `text.reverse` (by characters) and `text.count(s, part)` (not the stage `count`, which counts items) are new.
- Time: `time.parse(text, format)` reads strptime formats (`%Y %y %m %d %e %j %H %I %M %S %f %p %b %B %a %A %z %s %T %F %R %D`); `time.at` and `time.format` take a zone (`Asia/Tokyo`, `UTC`, `EST5EDT`); `time.monotonic()`; `time.add(t, {years, months, days, hours, minutes, seconds})` and `time.truncate(t, unit)`.
- `journal.read` and `jctl -g` read the message first and the other fields only for the entries that match: a search over a range of the journal is about thirteen times faster. `journal.available()` says false where `sys.platform()` is not Linux.
- Hardened: every new function runs in the edge tests (`list.range` no longer allocates before it knows the size; `math.round` and `time.toFiletime` name themselves in their errors), `tests/fuzz_text_time.py` feeds them random input and checks the round trips, and `tests/interactive/jctl.py` checks `jctl` on a terminal (colors, `--view`, Ctrl-C in `-f`).
- kitty-zig 0.2.1.
- `|>` pipelines stream, are interruptible and stop like other jobs (found by an independent stress test):
  - `lines`, `takeWhile`, `skipWhile`, `chunks`, `window`, `drop`, `find` and `upsert` work item by item, so `yes |> lines |> first(2)`, `yes |> window(3) |> first(1)` and the like end at once instead of reading an endless source into memory, and `seq 1 1000000 |> lines |> first(2)` is as fast as without `lines` (it read all one million lines first). `table`, `list`, `schema` and `columns` still need every item, but refuse text at its first item. The stage table in `docs/language.md` has a column saying what each stage holds, and a new section says which stages stream.
  - A program after `|>` is started when the first item has arrived and is given the items as they are made, while the shell reads its answer: `yes |> command cat |> first(2)` and a producer that never ends now work. When the program stops reading, or ends, the source is stopped (EPIPE), so `yes |> head -n 1` ends at once. Records, which name files, are still all collected first.
  - Ctrl-C during such a chain ends the whole statement (130) and no program is started afterwards. Ctrl-Z stops the chain: the programs stop, the line waits as a job, `jobs` lists it and `fg` goes on where it stopped (`bg` refuses, as it does for a stopped loop). The programs of a source run in a process group of their own, as other jobs do. Ctrl-Z still does nothing to a stage that is only dksh (no process to stop) and inside a producer or a `trap`.
  - `|` after a program in a chain belongs to that program (`seq 1 3 |> command cat | tr 1 X`); after a stage it is an error, and the message now says to start the next program with `|>`. One rule, written in `docs/language.md`.
  - Showing `nan` or `inf` read from TOML or YAML (`a = nan`) no longer fails; `to("json")` and `to("jsonl")` name the stage and where the value is (`$.a[1]`); `to("yaml")`, `to("toml")`, `to("csv")` and `to("tsv")` write them as their formats can.
  - A UTF-8 byte order mark is skipped by every reader, not only `from("csv")`.
  - `schema` and `columns` of text raise "needs records", as the other stages do, and no longer print nothing.
  - Documented: Windows line ends (`text.dos2unix`, `text.trimEnd(l, "\r")`), why `from("toml")` of nothing is `{}`, `to("csv")` of an empty list, the cost of `window`.

- `jctl` is closer to `journalctl`: `-f`/`--follow`, `-b`/`--boot`, `--since` and `--until` (a date and time, `-2h`, `90m ago`, `yesterday`, `@SECONDS`), `-o short|cat|json`, `--view` (the full-screen viewer of `ui.view`), and priorities in color on a terminal. `journal.read` has `until`, `boot` and `n: null`; `journal.follow(options, each)` is new. `jctl(1)` is a manual page.
- `time.when(text)` reads a moment the way people write one (a time of today, a date's midnight, `now`, `today`, `yesterday`, `tomorrow`, `-2h`, `90m ago`, `@SECONDS`, and everything `time.parse` reads); the result always has a date.
- Windows times: `time.fromFiletime(ticks)` and `time.toFiletime(t)` (100-nanosecond ticks since 1601, as NTFS, the registry and event logs store them), and `time.fromDos(n)` and `time.toDos(t)` (the packed MS-DOS timestamp of FAT and zip).
- `text.dos2unix(s)` and `text.unix2dos(s)` change line ends as the commands of those names do.

- `import` honors `XDG_DATA_DIRS`: a bare name is looked up in `$XDG_DATA_HOME/dksh/lib`, then in `dksh/lib` under each directory of `XDG_DATA_DIRS` (default `/usr/local/share:/usr/share`), as `envvars` always said; it used two fixed system directories. The same list now serves the "module not found" message (E0021), the language server and the editor's completion for `import "..."`, which had looked in `~/.config/dksh/lib`, a directory `import` never searched. A relative entry in either variable is ignored. The guide, `help modules`, `help E0021` and dksh-modules(7) now say where `import` looks, including that a path with a `/` is relative to the importing file and a bare name is not.
- `error(CommandError(message, status))` is the documented way to end a function or a script with a chosen status (`return 3` leaves the status alone and `exit` ends the shell); `jctl` uses it for its status 2 and 1 and no longer prints a second error line. `help CommandError` and the guide have it.
- The interactive test helpers reset SIGINT and SIGQUIT in the program under test: a suite started as a background job (`&` from a script) hands those down as ignored, which made 19 Ctrl-C and pager checks fail. They pass whichever way the suite is started.
- Docs: where a `PATH` addition goes (`profile.dksh` for login shells, `dkshrc.dksh`, guarded, for a terminal that starts dksh without a login); `help text` and the bash table say `"x" in s` is the substring test (`text.contains` is the same test).
- Fixed: the shortcuts `dkshrc.dksh` ships (`ll`, `la`, `l`, and `ls`, `grep`, `egrep`, `fgrep`, `diff` with colors) dropped what you typed after them: they were written `fn ll(...rest) { ... @args }`, and `@args` is the script's own arguments, empty at the prompt, so `ll /etc` ran `ls -alF` with no path. They splice `@rest` now, and the guides and the starter `dkshrc.dksh` show the same form (a parameter named `args` hides the script's `args` and made `dksh -n` warn). `tests/wrappers.py` checks the files and the real calls. An existing `~/.config/dksh/dkshrc.dksh` that copied the old form should change `@args` to the name after `...`.
- `migrate`, a shipped module and migration aid for people coming from bash or zsh: `migrate.read(file)` reads one startup file (it does not follow `source` and runs nothing), `migrate.show(report)` prints the dksh lines for what it can convert (exports, aliases as functions, `. ~/.cargo/env`) under the file each belongs in (`profile.dksh` or `dkshrc.dksh`) and lists every other line with the reason, and `migrate.tui()` is a menu to mark the lines to print. It never writes a file or changes a variable. `migrate.files()` lists the startup files in your home. The help topic `coming` no longer answers to the name `migrate` (use `help coming`).
- `jctl` is no longer installed in `bin/`: the shipped modules stay under `share/dksh/lib`, and the `30-journal.dksh` drop-in defines `jctl` as a shell function. `jctl --help` (or `-h`) now prints a full help on standard output (description, every option with its values and default, exit status, examples), and bad usage (an unknown option, a missing or non-numeric value, an unknown priority) gets a message on standard error and status 2.
- Output that ends without a new line (`curl https://api.ipify.org`, `printf x`) is no longer wiped by the prompt. The prompt started with a return and a clear to the end of the screen, so the text vanished; now, as zsh does, a reverse `%` marks the cut-off line and the prompt is drawn on the next row. After output that ended in a new line nothing extra shows. (Found in 0.15.0 on Ubuntu.)
- Completion files: a command is described in `NAME.json` (its subcommands, its options with a line of help shown beside each in the list, and what each takes: files, directories, accounts, hosts, signals, jobs, processes, variables, devices, mount points, systemd units, git branches, network interfaces, fixed words, or the output of a program in a system directory). dksh comes with them for `git`, `systemctl`, `journalctl`, `ssh`, `ip`, `apk`, `ffmpeg`, `chown`, `chgrp` and `su`; yours in `$XDG_DATA_HOME/dksh/completions` or `$XDG_DATA_DIRS` come first, and packages can ship their own in `/usr/share/dksh/completions`. A file that is invalid, or silent about a place, leaves the usual completion. `complete.kind(kind, word)` gives the same candidates to your own `complete_NAME` functions. Nothing that worked changes: `complete_NAME` functions, the `--help` reader and the hand-written `mount`, `umount` and `kill` completions stay.
- profile.d: the login profile sources `NAME.dksh` and imports `NAME.sh` (POSIX sh, run in one `sh`, the variables it set or changed taken over) from `/usr/lib/profile.d` and then `/etc/profile.d`, in name order, `DKSH_PROFILE_D` naming other directories. Only files that root or the user own and nobody else can write are used; others are skipped with a warning. The install creates both directories with a README and an example in each form. Asked for by dkbuild for FenrirOS.
- Tables of `ls` (and `dir`, `vdir`) follow `LS_COLORS`: an executable is green, a folder, link, socket, pipe or device has the color the variable gives it, and `*.ext` patterns color a file by its name, in the order `ls` uses. Without `LS_COLORS` only folders and links are colored, as before. Only SGR parameters are taken from it.
- Objects, instances of classes and structs alike, keep their fields as a name list the class makes once and every object shares, plus one array of values per object, instead of a hash map each. Nothing in the language changes; making an object and reading or setting a field is cheaper (an object-heavy loop of 300,000 rounds: 0.19 s against 0.25 s).
- Language server (`dksh --lsp`), from an independent audit:
  - A syntax error no longer takes the rest of the file with it: the server blanks the broken line (or the broken `{ }` block) and parses again, up to 40 times, so symbols, hover, definition, references, signature help and the checks keep working after an error; completion forgets a `(` that a later line shows was never closed. The same repair reads the files a document imports.
  - Up to 20 syntax errors are reported (it was the first only), and an unclosed `(`, `[`, `{` or string is reported where it opens, with related information naming where the parser gave up (it was reported at the end of the file).
  - New checks, as the runtime would raise them: `import` of a file that is not found (E0021), `alias.name` for a name the imported file does not have (E0011) or does not make `pub` ("`helper` is not `pub` in module lib"), and the wrong number of arguments to a function of the file or a `pub` function of an imported file (E0007). Tested against every file in `tests/spec` and `examples`.
  - Signature help works for `alias.function(` and for methods (`d.m(1,`), and shows the comment above an imported function; hover and definition of a method look in the class of the instance (and its parents). Imports are looked up as `import` does, in `XDG_DATA_DIRS` too.
  - Completion: inside `$(` and after a plain `|` it offers commands and functions, not the statement keywords or files; `import "` in an unsaved buffer offers library modules only; `$` offers the variables and functions of the file, and environment names only when the word starts with a capital letter (`env.` still lists them all).
  - Limits are no longer silent: a file over the limit gets a warning diagnostic and a message on screen (once), and so does a document beyond the cap. The limits are up from 512 KiB to 4 MiB per file and from 256 to 1024 open documents.
  - Protocol: a request before `initialize` gets -32002, a second `initialize` and any request after `shutdown` get -32600, and a change to a document that was never opened is ignored.
  - `tests/lsp.py` has checks for all of it.

- Debug adapter (`dksh --dap`), fixed after an independent audit: `disconnect`, `terminate` and `pause` no longer hang while the script is blocked in an external command, `sleep` or a `$( )` (the adapter looks at the editor at once, answers, then ends the script's programs with SIGTERM and after a second SIGKILL, ends the output reader, and exits); no process is left after `disconnect`, `terminate`, the editor closing standard input, or SIGTERM, SIGINT or SIGHUP of the adapter (a process group of its own; on Linux also PR_SET_PDEATHSIG for a killed adapter). `pause` in a program is answered and stops the script at its next statement, and says so in the debug console. Without `cwd` the script now runs in its own folder (it ran in the adapter's); a relative `program` is found from `cwd`, else from the adapter's folder. `args` that is not a list and `stopOnEntry`, `noDebug` or `followChildren` that is not a boolean are refused with a message. `stackTrace` for an unknown thread is an error; a hover evaluates only names, fields, indexing and operators; a function with no name is `fn` in the stack, not `fn()`. Documented: no standard input under the debugger, no hit-count breakpoints, optimistic breakpoint verification.

## 0.15.0

- Shipped modules, loaded by drop-ins: `module.help` lets a module register its own help (shown under "Custom builtin" and as `group (cust. builtin)`); journal, `disk` (MBR/GPT partitions, file system signatures, BitLocker recognized and never unlocked) and `registry` (Windows registry hives) install to `share/dksh/lib` and are enabled by `etc/dksh/dkshrc.d/*.dksh`.
- `file.readAt(path, offset, length)` reads a piece of a file or device.
- `dksh -n` checks several files in one call.
- The line editor draws a long line (2000 bytes and more) at most every 100 ms plus a little for each 200 bytes, and once more when the input stops, while text keeps arriving; a big paste in pieces made it write ten million bytes for a hundred thousand characters, which a slow terminal could not take.
- Debug adapter child sessions: a `$( )`, a pipeline step, a `subshell` or a `&` job that reaches a breakpoint, `debug.breakpoint()` or a step asks the editor (`startDebugging`) for a session of its own, so breakpoints, stepping, the stack and variables work inside them. Launch setting `followChildren` (default on); editors without `supportsStartDebuggingRequest` keep the old "not stopping" note. The VS Code extension accepts the attach configurations dksh asks for.
- Language server: definition and hover follow `import` (to the file and line, with the comment above), and `textDocument/references` and `textDocument/documentHighlight` find the uses of a variable, parameter, function or class. Every documented LSP request now has a test.
- Ctrl-Z in a loop, a function or a list of commands stops the whole line, which is listed as one job; `fg` goes on where it stopped, `kill %N` unwinds it as Ctrl-C would (`defer` runs), and `bg` explains why it cannot run in the background.
- The interactive suites and a `dscl` check of `sys.users()` and `sys.groups()` run on the macOS runners of CI.
- Registry module: reads the transaction logs (`.LOG1`, `.LOG2`) of a hive Windows left dirty, checking each entry's checksum, and `registry.logs` examines them; a safe write subset (`setValue` in place, `save` to a new file); `registry.machine`, `services`, `autoruns` and `accounts` answer the common questions. `disk.check` finds a file system that is larger or smaller than its partition and damaged GPT headers.
- New shipped modules `evtx` (Windows event logs as records) and `winfiles` (`hosts`, `services`, `protocol`, `boot.ini`, scheduled tasks, answer files with passwords left out unless asked).
- `tests/modules.py` keeps every shipped module in step with the shell (help, install, docs, built-in calls, missing tools).
- Examples and docs brought up to date: the Doom sound crash (a function named `file` hid the `file` group), `doom-ffi` sound, and shadowing warnings in every example, module, tool and doc sample.

## 0.14.0

Tooling. A profiler (`tools/profile.sh` for dksh itself under `perf`, `dksh --profile=FILE` and `tools/flame.dksh` for the
script's own view), property lists (`plist`), descriptions for ZFS, data breakpoints in editors, and a stopped pipeline
listed whole. What is left of the roadmap's tooling list, because it needs a Mac or a design of its own, moved on:
debugging inside `$( )`, pipelines and `&` jobs under editors, Ctrl-Z stopping a whole function, accounts through `dscl`
and the interactive suites on a Mac.

### Added

- Profiling. `tools/profile.sh` runs a script under `perf` and draws a flame graph of dksh itself (eight benchmarks in
  `tools/bench`, `--diff` between two runs); `dksh --profile=FILE` now also writes `stacks`, the self time by call
  path, and `tools/flame.dksh` turns it into folded stacks for `flamegraph.pl`. See `docs/profiling.md`.
- `plist.parse` and `plist.load`: read macOS property lists, XML and binary (`bplist00`), as maps, arrays, strings,
  numbers, booleans, datetimes and byte strings. Read only. Tested against Python's `plistlib` and 4,000 corrupted files.
- Descriptions for `zfs list`/`get` and `zpool list`/`status`/`get` (OpenZFS `-j`, tested on FreeBSD 15): `records_key` now
  takes a map of records keyed by name, and `json_args_at: "subcommand"` puts the option after the subcommand.
- A pipeline stopped with Ctrl-Z is listed by the whole pipeline (`sleep 40 | cat`), not by its last command.
- Data breakpoints in editors (`dataBreakpointInfo`, `setDataBreakpoints`): a variable of a call or of the file, "break when value changes", the same as `watch` in the terminal debugger.

## 0.13.0

The standard library is regrouped (`text`, `list`, `file`, `debug`, `flow`) and stops moving: scripts can be written
against it. `dksh fmt --migrate` rewrites a script written for 0.12.0. Then the full bug audit, last, on Linux and on
FreeBSD, NetBSD and OpenBSD in virtual machines, and on macOS by continuous integration. New tests, all part of
`zig build spec`: `stdlib_edges.py` (every function with awkward arguments), `stage_edges.py` (every stage and regex
method), `sys_shape` (the facts about the system have one shape on every system), `roundtrip` (the data formats read
back what they wrote), `shell_semantics.py` (the shell against `/bin/sh`, and what it does differently on purpose),
`debug_differential.py` (a script does the same under the debugger), `fuzz_parser.py`, `fuzz_servers.py` (the language
server and the debug adapter) and `odd_input.py` (the line editor given a huge paste, narrow terminals, bad bytes and
key storms). yaml-zig 0.5.0.

### Changed

- `source FILE` in a loop took a new file number each time and stopped the shell with a panic at the 65,536th. The same file with the same text now keeps its number.
- A prompt that uses `${...}` or `$(...)` is parsed at every prompt, and each parse took one of the 65,535 file numbers: the 65,536th prompt of one interactive session stopped the shell with a panic (and every prompt leaked its text). The prompt, the history picker, `help` and `sys.services` now reuse one slot each. Found by running the parser fuzzer through Zig's own fuzzer (`zig build test --fuzz`), which ran out of file numbers the same way.
- On macOS `sys.users()`, `sys.groups()` and `sys.user()` ask the C library (`getpwent`, `getgrent`), which knows the accounts of the directory service; /etc/passwd there holds only the system accounts, so the person logged in was missing. Found by the new `sys_shape` test on the macOS CI machines.
- `yaml.stringify` (and `to("yaml")`, `yaml.save`) quote a string that a YAML 1.1 reader would take for something else: `yes`, `no`, `on`, `off`, `y`, `n`, `1_000`, `2024-01-01`, `12:30`. dksh reads YAML 1.2 and was not affected itself; PyYAML, Ruby and Go's yaml.v2 were. Map keys too (`"yes": 1`); the library yaml-zig 0.5.0 does it.
- The smallest int, `-9223372036854775808`, can be written as a literal; an error message that contains bytes that are not UTF-8 shows them as `\xNN`.
- `text.upper` and `text.lower` use the Unicode simple case mappings (é to É, Greek, Cyrillic, ...) on every system and in every locale, not ASCII only; `{lang: "tr"}` (or `"az"`) gives the Turkish dotted and dotless i. No `ß` to `SS`, no final-sigma rule. The table is `src/case_table.zig`, written by `tools/gen_case.py`.
- **JSON integers beyond 64 bits are an error** (`json.parse`, `from("json")`), as in TOML and Ziggy; they used to become a float and lose digits without a word.
- `sys.arch()` says the same words on every system as `sys.platform().arch` (Zig's architecture names: `x86_64`, `aarch64`, `x86`, `arm`, `riscv64`, `powerpc64le`, ...); the BSDs' `amd64` and `arm64` and Linux's `i686`, `armv7l`, `ppc64le` are translated.
- `kill(pid, 0)` asks whether a process exists (true or false); `sys.user().groups` lists a group once; `skip(n)` and `take(n)` say what is wrong with a bad count; a word like `x{a,b}y` warns that there is no brace expansion; error messages name the moved functions (`text.repeat:`, `list.pop()`, `flow.retry:`).
- `dksh fmt` reads the `.editorconfig` of each file (`indent_style`, `indent_size`, `tab_width`) when `--indent` is not given.
- `complete_NAME` functions can chain: `complete_git_10_system` and `complete_git_50_mine` (a digit after the underscore) are tried in name order after `complete_git`, and the first that returns an array answers.
- **The `text` group.** The functions that work on strings moved into a new group: `text.split`, `text.join`,
  `text.trim`, `text.slice`, `text.repeat`, `text.ord`, `text.chr`, `text.startsWith`, `text.endsWith`,
  `text.replace`, `text.upper`, `text.lower`, `text.shellQuote`, `text.chars`, `text.width`, `text.toAscii`,
  `text.fromAscii`, `text.isAscii`, `text.isUtf8` and `text.nonAscii`. The old bare names are gone and say where
  they went (``error: `split` is now `text.split` ``). `text` is a name scripts often use for a variable: a
  variable of that name hides the group (warned at the top of a file), and `std.text.split(...)` still reaches it.
  The stage `|> join(other, .key)` is not the function and keeps its name.
- **The `list` group:** `list.push`, `list.pop`, `list.insert`, `list.remove`, `list.indexOf`, `list.collect`,
  `list.keys` and `list.values` (they work on lists and maps; the stage `|> insert(...)` is not the function).
- **The `file` group:** `file.read`, `file.write`, `file.append`, `file.lines` (were `readFile`, `writeFile`,
  `appendFile`, `readLines`) and `file.tempDir`, `file.tempFile` (were `testing.tempDir`, `testing.tempFile`).
- **The `debug` group:** `debug.breakpoint`, `debug.pipeStatus`, and `debug.gc`, `debug.noLeak`,
  `debug.gcStress` (were `testing.gc`, `testing.noLeak`, `testing.gcStress`).
- **The `flow` group:** `flow.retry`, `flow.waitFor`, `flow.timeout`, the three a script that runs unattended needs.
- **`std.group.fn(...)`** is a call at the start of a statement, so a script that hid a group with a variable can
  still call it.
- **A byte-order mark** (EF BB BF, at the start of a file saved by some Windows editors) is no longer a syntax
  error: it is skipped, and `dksh fmt` leaves it where it was.
- **Vim:** `editors/vim/gen.py` writes the function, library and field lists of the syntax file from the compiler's
  help data (they had drifted: `csv`, `tsv`, `ffi`, `log`, `hash` and others were missing).
- **`dksh fmt --migrate FILE...`** rewrites a script's calls to the new names (`--check` and `--diff` work with it).
  It uses the same analysis as `dksh -n`, so a variable that is called `split` is left alone, and a call is written
  `std.text.split` where a variable named `text` would hide the group.

## 0.12.0

- **dksh runs on FreeBSD, NetBSD, OpenBSD and macOS** (Intel and Apple silicon), as well as Linux. Build with
  `zig build -Dtarget=x86_64-freebsd` (or `-netbsd`, `-openbsd`, `-macos`, `aarch64-macos`); these link the system's C
  library, Linux stays static. Everything the Linux build does works there: the terminal, the widgets, jobs, the
  debugger, `ffi` (the `dksh-ffi` helper is built for FreeBSD, NetBSD and OpenBSD; not yet for macOS), and the pictures where the terminal shows them. Tested on FreeBSD 15,
  NetBSD 11.1 and OpenBSD 8.0 in virtual machines (golden and interactive suites), and on macOS 15 by continuous
  integration. What each system differs in, and the known gaps, are in `docs/PORTING.md`.
- **Facts about the system on every BSD.** `sys.cpuCount()`, `sys.memory()`, `sys.uptime()`, `sys.loadavg()` and
  `sys.mounts()` read what each system gives (sysctl, `getmntinfo`); `df` follows. `sys.platform()` says which system
  dksh was built for, and the startup files are found by it (`-Dsysconfdir` overrides; macOS uses
  `/usr/local/etc/dksh`). `sys.exe()` no longer needs `/proc`.
- **The terminal without ncurses.** dksh reads terminfo itself, including NetBSD's `terminfo.cdb`; `TERM=dumb` and
  `unknown` get plain text. Pictures through POSIX shared memory work off Linux. `term.info()` says which description
  is used and where it came from.
- **`csv` and `tsv` groups:** `parse`, `stringify`, `load` and `save`.
- **Prebuilt packages** for Linux (musl and glibc), FreeBSD, NetBSD and OpenBSD, with a checksum file.
- **`dksh` on OpenBSD:** coroutine stacks are `MAP_STACK` (the kernel kills a process that runs on other memory),
  and keys typed ahead are kept when the terminal leaves key mode (OpenBSD discards them).
- **macOS:** `stat` of a device (`/dev/null` crashed on a signed device number) and the 64-bit inode layout on Intel.
- **Tests:** a test can be marked for some systems only (`NAME.only`) or have a result of its own for a system
  (`NAME.freebsd.out`); the interactive runner skips what a system cannot do and says so, and shows the detail under
  a failure. `tests/spec/feed` does not run on macOS (its file systems refuse non-UTF-8 names) and `write_full`
  needs `/dev/full`.

- **`examples/journal`: the systemd journal through `ffi`.** `journal.read({n, unit, priority, match, since, grep})` gives records (`time`, `priority`, `unit`, `identifier`, `pid`, `message`, `fields`), `journal.send(message, {priority, fields})` writes an entry, and `jctl.dksh` is a small viewer. It calls libsystemd (`sd_journal_*`) with `ffi`; it is an example and a test of `ffi`, not part of the shell. `tests/journal.sh` runs it against the real journal and skips without one.
- **`sys.users()`, `sys.groups()` and `sys.services()`.** The accounts of `/etc/passwd` and `/etc/group`, and the services of the system as its own manager reports them (systemctl, rcctl, service, `/etc/rc.d`, launchctl), the same shape on every system.
- **FreeBSD descriptions** for `df`, `ps`, `mount`, `sockstat`, `arp` and `jls` (their `--libxo json`), so `|>` gets records there too.
- **`table.parse` options `comment` and `quotes`**, for `/etc/hosts`, `/etc/ttys`, `sshd_config` and files like them.
- **The help browser has a search box** at the top of its list, as `dkman -b` does: type and the list narrows at once (every word must be in the name or the text), Backspace, Ctrl-W and Ctrl-U widen it, Esc clears it and then leaves. `/` no longer opens a separate prompt in the list; in a page it searches the page as before. `tests/interactive/help_search.py`.
## 0.11.0

- **`docs/llm.md` and `llms.txt`.** A cheat sheet for language models (and people in a hurry) writing dksh, with examples the tests run.
- **Faster.** Variable lookup skips scopes that cannot hold the name, a loop reuses the scope of its passes unless a function or class made in it still holds it, group names are looked up in a table, and the memory allocator finds its size class and slot without searching or dividing. About 18% less time on the Doom renderer and 25% fewer cycles over a mix of loops, lists, maps, methods and drawing (measured on an Intel N95). `tests/spec/loop_scope_reuse.dksh` keeps closures made in a loop honest; `tests/spec/object_fields.dksh` pins what a script can see of the fields of a class or a struct (declared fields only, declared order, a parent's fields first).
- The tree-sitter grammar accepts a call on an indexed value, `fs[0]()`.
- Doom: when its standard places have no WAD, the search of the home directory works (the module's own `find` function was shadowing the program).
- **Doom, in dksh** (`examples/doom/`). A walk through the real levels of a Doom WAD you own, read in place: a BSP software renderer with textured walls, floors and ceilings, sky, lighting and sprites; collision, doors, pickups, a pistol, the status bar and sound effects (played by `aplay`, `paplay` or `pw-play`). `doom.dksh` draws in the terminal (Kitty graphics, half blocks or text); `doom-ffi.dksh` shows it in an SDL2 window through `ffi`, with real key-down and key-up events. `tests/doom.sh` plays its rules without a terminal (it skips without a WAD). `Esc` opens the menu, as in the game (resume, restart the level, quit). No moving monsters, lifts, teleporters or music.
- **`~+` and `~-` are an error** that names `cwd()` and `env.OLDPWD`. They used to read as the home directory followed by `+` or `-`, a wrong path with no message.
- **JSON and bad UTF-8.** `json.stringify` writes a byte that is not valid UTF-8 as U+FFFD (it used to write the byte, which is not JSON), and `json.parse` refuses such input, as `yaml.parse` and `toml.parse` already did.
- **`dksh-ffi` for musl.** `-Dffi-target=x86_64-linux-musl` (or `-gnu`) builds the helper for the C library of the system it runs on; it is always dynamic. A helper built for glibc does not start on a musl system such as FenrirOS, and dksh now says so ("it could not be run") instead of only giving a status. `docs/ffi.md` explains it.
- **An EXIT trap that calls `exit(n)` sets the exit status.** It used to be ignored, so the script left with the status it had before the trap.
- **Running as init.** When dksh is process 1 it collects orphaned children as they die (a SIGCHLD handler that leaves the processes it started to `wait` and `jobs`), so scripts used as `init=` leave no zombies. New section "Running as init" in `docs/shell.md`.
- **`ffi`: C libraries.** `ffi.open`, `ffi.fn`, `ffi.alloc`, `ffi.free`, `ffi.read`, `ffi.write`, `ffi.errno`, `ffi.close`. dksh itself still links no C library; the calls are made by a separate program, `dksh-ffi` (linked to libc and libffi, built from source by `zig build`, `-Dffi=false` leaves it out), started on first use over a socket pair. A crash in a C library kills only the helper. `docs/ffi.md` says why.
- **`ffi` values that remember their helper.** `ffi.open` gives an `ffi.Library`, `ffi.alloc` (and any function that returns `ptr`) an `ffi.Pointer`, a struct with `address` and `generation`; `p.offset(n)`, `p.read(n)`, `p.write(bytes)`. Using a library, function, pointer or view after the helper stopped or was closed is an error that says so, never another helper's memory. `NULL` is `null` both ways; a number is no longer accepted for a `ptr` (and `p + 8` is `p.offset(8)`).
- **`ffi` crash and version handling.** After a crash dksh reports it and refuses every `ffi` call until `ffi.close()` (no silent restart; a call that was running is never repeated). dksh and `dksh-ffi` agree on a protocol number before the first call and refuse each other when it differs, naming the file; a helper that sends a broken handshake or vanishes mid-call is reported, never waited for. `tests/ffi_safety.sh` covers each case.
- **Views over C memory.** `Struct.at(pointer, layout)` is a struct whose fields stay in C memory: `r.w` and `r.w = 3` read and write one field where it lies; `r.read()` and `r.write(s)` copy all of it in one message. `docs/ffi.md` says when a view beats a copy.
- **`struct`.** `struct Point { x: int = 0  y: int = 0 }`: a value with typed fields (`string`, `int`, `float`, `bool`, or a struct or enum), copied when stored in a variable, a field, a list, a map or a parameter, compared by its fields, with methods and an implicit `self`, and no `extends`. `Point(1, 2)` or `Point(y: 5)`. `Name.unpack(layout, bytes)` and `value.pack(layout)` read and write the fields as bytes. `struct` is now a keyword.
- **Hidden groups.** A top-level `var`, `const`, `fn` or `import` that takes the name of a built-in group (`path`, `text`, `table`, `log`, ...) now warns on every run, and says the group is still there as `std.NAME`. New group `std` holds every other group (`std.path.join`). Names stay unreserved. Inside a function the warning is still only for `dksh -n`.
- **Commands of several words.** `fn "str shout"(text) { ... }` makes a subcommand called as `str shout hello`; the longest name that exists wins.
- **Language server reads imports.** After `alias.` the editor offers the `pub` names of the imported file.
- **More stages.** `drop(n)`, `takeWhile(cond)`, `skipWhile(cond)`, `chunks(n)`, `window(n)`, `upsert("field", v)`, `transpose` (a list of records as a record of lists, and back), `join(other, .key)` (with `{left: true}`), `items` (a record as `{key, value}` pairs), `find("text")`, and the set operations `union`, `intersect` and `except`. Also `math.avg`, `math.median` and `math.stddev`.
- **`fn` as a custom command.** Parameters can be flags: `--port: int = 22`, `--dry-run` (a switch: false unless given), `-v`. After a command they are typed as declared (`deploy web1 --port 2222 --dry-run`, or `--port=2222`); in the body `--dry-run` is `dryRun`, and in a call it is `dryRun: true`. Calls take named arguments (`f(1, b: 5)`, also after `|>`). A parameter may declare a type (`string`, `int`, `float`, `bool`): command words are converted and a mismatch names the parameter. The comment above `fn` and the one after each parameter are the function's help (`help NAME`, `NAME --help`), and the shell and the language server complete its flags. `dksh fmt` and the tree-sitter grammar know the new forms.
- **Standard library gaps.** `math`: `sqrt`, `pow`, `hypot`, `sin`/`cos`/`tan`/`asin`/`acos`/`atan`/`atan2`, `exp`, `log`/`log2`/`log10`, `sign`, `clamp`, `sum`, `seed` (a repeatable `math.random`) and the constants `math.pi`, `math.e`, `math.tau`. Strings and lists: `slice`, `repeat`, `ord`, `chr`. Readable numbers: `time.formatDuration` (`1h 30m 5s`) and `bytes.formatSize` (`1.5 KiB`). New groups `base64` and `url`, and `hash.sha1`, `sha512`, `md5`, `crc32` (each with a `File` form).
- **`bytes` conversions.** `bytes.get`, `bytes.toInts`, `bytes.fromInts`, `bytes.hex`, `bytes.fromHex`, and `bytes.pack` / `bytes.unpack`, which read and write fixed layouts (`"<4sii"`: little or big endian, 8 to 64 bit integers, floats, fixed strings) as binary files and C structures lay them out.
- **`gfx` group: DOS-level 3D.** A software rasterizer with a z-buffer: `gfx.buffer`, 2D drawing (`pixel`, `line`, `rect`), meshes (`cube`, `sphere`, `cone`, `cylinder`, `torus`, `plane`, or `gfx.loadObj`), and `gfx.render(buffer, scene, camera, {mode})` in wire, flat or Gouraud shading. `gfx.show` draws at the level the terminal has: Kitty pixels, true-color half blocks, or characters. `gfx.checksum` names exact pixels for tests.
- **`PATH = ...` hint.** A bash-style assignment to a name that was never declared now suggests `var PATH = "/sys:${env.PATH}:/x"`: a `$NAME` in the value becomes `${env.NAME}`.
- **`log` group.** `log.debug`, `log.info`, `log.warn` and `log.error` write `LEVEL: message` to standard error (the label colored only on a terminal, `NO_COLOR` respected); `log.fatal` writes `FATAL: message` and ends the script with status 1. `log.setup({level, timestamps, name, file, journal})` chooses the level (`debug`, `info`, `warn`, `error`, `off`), ISO 8601 timestamps, a log file, and the system journal through `logger` (skipped silently when it is missing); `log.level()` reads or sets the level. `DKSH_LOG_LEVEL` sets the first level.
- **Glue for admin scripts.** `retry(times, fn, {delay, backoff})`, `waitFor(fn, seconds, interval)` and `timeout(seconds, fn)` (an alarm timer; stops statements, `sleep` and running programs, SIGTERM then SIGKILL), `time.duration("1h30m")`, `time.since(t)`, and the `hash` group: `hash.sha256(text)` and `hash.sha256File(path)`. See "Logging and retrying in admin scripts" in the scripting guide.
- **Removed `testing.note` and `testing.warn`**: `log.info` and `log.warn` do that job, on standard error. `testing.passed`, `testing.failed` and `testing.section` stay.
- **Facts about the system.** `sys.os()` (id, name, like, version, versionId, pretty, codename, from `/etc/os-release`), `sys.which(name)`, `sys.arch()`, `sys.kernel()`, `sys.cpuCount()`, `sys.memory()`, `sys.uptime()`, `sys.loadavg()`, `sys.mounts()` and `sys.ppid()`. They read `/proc`, `/sys` and `/etc/os-release` and are the Linux-only part of the library, kept in `src/sysinfo.zig`.
- **`path.stat(p)`** (size, mode, perms, owner, group, times, type, links), **`path.ext`**, **`path.stem`**, **`path.abs`** and **`path.expand`**.
- **Three groups for system text files.** `envfile` (`KEY=value` files such as `/etc/os-release` and `.env`), `ini` (INI files and systemd units; `{duplicates: "list"}` for repeated keys) and `table` (the columns of `ps`, `df` and `ss`: `columns`, `skip`, `separator`, `fixed`, `types`, `header`). `envfile` and `ini` have `parse`, `stringify`, `load` and `save`; `save` replaces the whole file. `table` only reads.

- **`testing` grows into a test toolkit.** `testing.eq` and `testing.ne` show both values (and for lists and maps the first place they differ), `testing.throws(fn, pattern)`, `testing.approx`, `testing.matches`, `testing.skip(reason)`, `testing.tempDir` and `testing.tempFile` (removed when the test ends), `testing.env({...}, fn)`, `testing.snapshot(name, value)` (`DKSH_UPDATE` accepts a change), `testing.bench`, and checks of the garbage collector: `testing.gc()`, `testing.noLeak(fn)` (memory that keeps growing) and `testing.gcStress(n, fn)`.
- **`dksh --test` options:** `--filter=TEXT`, `--times`, `--memory` (change in live memory of each test), `--gc-stress=N` and `--json` (one JSON document). A skipped test prints `skip name (reason)`, and the summary adds `, N skipped` when any did; a run without these prints what it printed before.

## 0.10.1

- **Warning E0129: `"$env.HOME"` in a string.** In a string `$name` takes only the name, so this printed the whole environment followed by `.HOME`. The warning suggests `${env.HOME}`.
- **VS Code: templates.** `dksh: New File From Template...` starts a new file from a script, command-line program, text filter, data tool, full-screen app, class, module or output description. The same templates are snippets (`script`, `cli`, `filter`, `data`, `tui`, `class`, `module`, and `dksh-description` in JSON files). `tests/templates.py` runs every one.
- **Traditional manual pages.** `dksh-language(7)`, `dksh-scripting(7)`, `dksh-terminal(7)`, `dksh-config(5)` and `dksh-descriptions(5)` were installed only as Markdown, so `man dksh-scripting` found nothing. `tools/mkroff.dksh` (a dksh script) now writes them as roff into `docs/man/`, `zig build` installs both forms, and `tests/manpages.py` fails when they are stale. A system whose man program is dkman can ship only the `.md` files: see `docs/PACKAGING.md`.
- The VS Code extension gives `.dksh` files a `$` icon (in file-icon themes that show language icons).

## 0.10.0

A settings menu (`dksh config`) with a first-run welcome, boxed and colored tables, hints for bash habits, `source` that reloads, starter files for `/etc/skel`, and fixes found by stress testing, among them `ls --color` failing. Nothing here breaks a 0.9.0 script, except that a function with the same parameter name twice is now an error.

- **Hints for bash habits.** Arrays (`a=(1 2)`, `${a[@]}`), `${#x}`, `${x^^}`, `<( )`, `|&`, `(( ))`, `{1..5}`, and builtins such as `.`, `eval`, `shift`, `pushd`, `getopts`, `mapfile` and `until` now say how to write the same thing in dksh (code E0128 for the punctuation).
- **`source` reloads a file at an interactive shell**: its `var` and `const` replace the ones from last time. `source ~/.bashrc` says that dksh cannot read bash.
- **Tables on a terminal are boxed**, with centered headings and a `#` column that counts rows from 0 (as `$rows[0]` does). Corners are rounded, square on the Linux console, and `+-|` without a UTF-8 locale. Pipes, files and `$( )` get the plain columns as before.
- **More color in tables, and sizes read `862 B`, `3.3 KB`, `1.2 GB`.** Headings and row numbers are green, the box is gray, sizes cyan, times yellow; `DKSH_COLORS` gains `size`, `date` and `border`.
- **Fixed: `ls |> grep word` failed** when `grep` was also a function or variable, and so did `x && grep --version`.
- Fixed (found by stress testing):
  - a byte 0xFF typed or pasted at the prompt ended the shell;
  - a file name or program argument holding a zero byte was cut short at it,
    so `writeFile`, `exists`, `cd` and the like acted on another name;
  - `|> to("yaml")` dropped the line breaks a last multi-line string ends with;
  - the debugger adapter and `--postmortem` crashed on a line number or
    source reference far out of range;
  - `|> command ` meant something else with a blank after it, so `dksh fmt`
    refused the file;
  - reading more than memory holds said "System error (SUCCESS)";
  - a parameter named twice (`fn f(a, a)`) was accepted; it is an error now.
- **`dksh config`: the settings of the interactive shell**, with `list`, `get`, `set`, `reset` and a menu, `tui`. They are kept in `~/.config/dksh/config.toml` and your `dkshrc.dksh` still wins.
- **A welcome for a new user**, once, from the installed `dkshrc.dksh`, naming `help` and `dksh config tui`.
- **Fixed: `ls --color`, `grep --version` and the like failed** with "unexpected ..., expected end of statement" when `ls` or `grep` was also a variable or function name, as the installed `dkshrc.dksh` made them. `x--` and `x++` are now steps only where the statement ends.
- **`ll`, `la` and `l` are always defined**, and `ls` gets its color function whenever dksh has no table for it (an `ls` with `--json` but no `structured/ls.json` used to get neither).
- **Starter user files for `/etc/skel`.** `zig build` writes `etc/skel/.config/dksh/profile.dksh` and `dkshrc.dksh`, all comments, so a new account has a place to put its settings. The system files in `/etc/dksh` still supply the defaults.

## 0.9.0

Three breaking changes, all in how scripts are written: tabs are the indent style, `print` writes no newline, and `write` is gone. The rest is better editor completion, full manual pages, the guides installed with the program, and a text file with no `#!` line running as a dksh script. A 0.8.0 script that prints lines needs `\n` added (`print("x")` becomes `print("x\n")`); `write(x)` becomes `print(x)`.

- **The manual pages `dksh-language(7)` and `dksh-scripting(7)` are now full manuals** (about 2500 and 2400 lines): the language reference and the scripting guide, laid out as manual pages, with the output of every example. They are generated from `docs/language.md` and `docs/advanced-scripting.md` by `tools/mkmanuals.py`, so there is one text to keep right, and `tests/manpages.py` fails when a page is stale.
- **`zig build` installs the guides** to `share/doc/dksh/`: the language, shell and advanced scripting guides, the style, the UI toolkit, the grammar, the README and the changelog. They were only in the source tree; distributions now get them with the program.
- **A text file the kernel will not run is run by dksh.** `./hdr.dksh` with no `#!` on its first line (or a blank line before it) used to fail with "Exec format error"; dksh now runs it as a dksh script, as sh and bash do, and the error that remains for other files says what to do.
- **Breaking: the formatter and the style now use tabs.** `dksh fmt` indents with one tab per level (it wrote four spaces before), and every script, example, document and test we ship is formatted that way. `dksh fmt --indent=N` (N from 1 to 8) writes N spaces per level instead; there is no other option, and `--check` and `--diff` follow it. Commands, strings and comments are still left as written, so a tab or spaces inside them stay. The language server formats with a tab, or with `tabSize` spaces when the editor asks for `insertSpaces`; the VS Code extension, the Vim filetype plugin (`noexpandtab`, tab stop 4) and a new `.editorconfig` set tabs for `*.dksh`. In an error message a tab in the source line is shown as four spaces, under the line as well, so the caret stays on its column; the column in `file:line:col` counts a tab as one, so the column of an error in indented code is smaller than it was (`3:2` for a statement one tab in, where `3:5` was four spaces in). Help examples are shown with four spaces per tab. Scripts indented with spaces keep working; run `dksh fmt` to convert them.
- **Completion in the language server is rewritten to fit the place** (`src/lspcomplete.zig`). It decides where the cursor is (a line start, a value, after `|>`, after a dot, after `$`, in a class body, where a new name is made, in a map key, in a string or a comment) and offers only what fits there, ranked: your names first, then keywords, then built-in functions, then programs. A value position no longer offers statements or every program of `PATH`; `var `, `fn `, a parameter, a loop variable and a map key offer nothing, since you are making a name. After a dot it offers the keys of a map literal, the options of `cli.parse` (plus `args`, `debug`, `help`), the fields and methods of a class instance, `self`, enum members, `env`, a date or a regex. After `import "` and `cd` it lists files and directories, after `-` the options of the command (`-lp` as `-l` and `-p`), after `help` the topics. Functions insert their call with placeholders for the editor's snippets (a keyword inserts its shape, indented with a tab), documentation is sent when an item is selected, an answer is at most 200 items and says when it is incomplete. `.`, `$`, `>`, `/`, `-` and `"` trigger it. About 90 new checks in `tests/lsp.py`.
- **The VS Code extension turns off word based suggestions for dksh** (they offered words of other open files), keeps quick suggestions out of strings and comments, and selects the first (best ranked) item.
- **Breaking: `print` no longer adds a newline, and `write` is gone.** `print(a, b)` writes its arguments with one space between them and stops; end a line with `\n`: `print("n = ${n}\n")`. `printErr` is the same. `write(...)` was `print` without the newline, so it is now just `print`; `term.write` is untouched. Migrate with `print("x")` -> `print("x\n")` and `write(x)` -> `print(x)`; a call to the old names gets a hint that says so. The interactive shell ends an unfinished output line before it shows the next prompt. Every script, example, guide, manual page and help example was rewritten.

## 0.8.0

Debugging and tracing for people, editors and programs; Ziggy; a VS Code extension; completion in the language server. No breaking changes. The first four entries below are the features, the rest the details.

- **The shipped login profile completes `PATH`.** It used to set a path only when there was none; a login that handed over just `/usr/bin:/bin` (a display manager, a console) left `/sbin`, `/usr/sbin` and `/usr/local/*` out, so `ip` or `ifconfig` could not be found. It now keeps the `PATH` it was given, in order, and adds the missing standard directories at the end, as bash's built-in default path has them. Empty entries are dropped.
- **Ziggy**, the data language of [ziggy-lang.io](https://ziggy-lang.io): `ziggy.parse`, `ziggy.stringify(v, {structs: true})`, `ziggy.load` and `ziggy.save`, and `from("ziggy")` and `to("ziggy")` (`to("ziggy", {structs: true})`). Structs and dictionaries are maps, text is a string, an enum `.name` is the string `"name"` and a union `.name(v)` the map `{name: v}`; the document may be written without braces. Errors give line and column with a `help:` line. The reader is in dksh, follows version 0.1.0 of the language and is limited to 200 levels. What is lost on writing is in `docs/decisions/0006-ziggy.md`.
- **Debugging from an editor: `dksh --dap`.** The Debug Adapter Protocol on standard input and output, so VS Code and its open source builds, Neovim (nvim-dap), Helix and others get gutter breakpoints (with conditions, log messages and function names, also while the script runs), the call stack, variables that expand, hovers and watches, the debug console, *setVariable*, step in, over and out, pause, and a stop at an error nothing catches with its message. The editor's launch request names the script (`program`, `args`, `cwd`, `env`, `stopOnEntry`, `noDebug`). The script reads an empty standard input, and what it writes reaches the editor as output events through a small reader process, under a lock, so nothing it prints can break the protocol. It is built on the same stop data as `--json`. One thread; `$( )`, `|` steps, `subshell` and `&` are not stopped in; no attach. The VS Code extension in `editors/vscode/` registers it ("dksh: Debug This File", F5, a launch configuration), and `editors/README.md` has the Neovim and Helix settings. `tests/dap.py` drives it as an editor does, with garbage and fuzzed requests.
- **Better completion in the language server** (and so in VS Code, Neovim, Helix): programs on `PATH` where a command starts, files and directories after a `/` or `~/`, the names of `env.`, the fields of a date and the methods of a regex after a dot. It is quiet inside comments and plain strings and works inside `${ }`. `/` triggers it.
- **Tracing for programs, coverage and a profile.** `--trace=json` writes one JSON object a line: each command after it finished (file, line, function, the words as expanded, variables set for it, kind, start time, duration, status) and each function call and return (arguments, value, depth). `--trace=calls` is `-x` plus a line for each call and return; `--trace=text` is `-x`, whose output is unchanged. `DKSH_TRACE_FILE` sends all trace output (`-x`, `set -x` too) to a file. `--coverage[=FILE]` reports which lines ran (a summary on stderr, or JSON), also for `--test`; `--profile[=FILE]` reports calls, total and self time per function and the time per program (a table, or JSON). All three cost one comparison per statement, call and command when off. Work in a forked process is not measured. See the new section in `docs/shell.md`, `help trace`, and `dksh(1)`.
- **A debugger that programs can drive.** `dksh --debug --ex 'b total' --ex c --ex 'p numbers' script` gives the debugger its commands on the command line and needs no terminal (it talks on standard error; `-ex` is `--ex` because `-e` and `-x` are options already). `--json` makes everything it says one JSON object a line (`start`, `stop`, `frame`, `backtrace`, `locals`, `value`, `breakpoint`, `watchpoint`, `breakpoints`, `trace`, `output`, `note`, `prompt`, `exit`), with the stop as data: reason, file, line, function, source, the calls, the variables and the displays.
- **More in the debugger:** `b WHERE if CONDITION` (a condition that raises an error stops there and says why), `b WHERE do EXPR` (a trace point: show it and go on), `tbreak`, `until [LINE]`, `watch NAME` (stops at the statement after the variable changed, with the old and new value; ends with the call), `display EXPR`, `undisplay`, `info display`. `p` shows an array of records as a table and a long record as a list of its fields. A `p` that does not parse says why.
- **Crash dumps.** `--dump-on-error=FILE` writes the error, the calls with their variables and the source files as JSON when an error ends the script; `dksh --postmortem FILE` looks at it with `bt`, `frame`, `up`, `down`, `p`, `info locals` and `list`, with nothing running.
- **Following forks.** `set follow-fork child` makes the debugger stop in the processes that `$( )`, `|`, `subshell` and `&` start; the prompt names the process and processes that stop together take turns at the terminal. The default is as before: it does not stop there.
- **An extension for VS Code and its open source clones** (`editors/vscode/`): highlighting from a TextMate grammar generated from the compiler's word lists, the language server (`dksh --lsp`), and the commands "dksh: Run This File", "Check This File", "Open a dksh Terminal" and "Restart the Language Server". It uses only the common extension API, so it loads in VSCodium, Cursor and Theia as well; `npx @vscode/vsce package` makes the `.vsix`. `tests/toolsync.py` keeps the grammar in step with the compiler.

## 0.7.0

- **The help pages of `ui.*` and `term.*` are laid out to be read too.** The 40 longest of the 72 entries were one run-on paragraph; they are now short paragraphs, with the settings of a function, the keys of `term.readKey`, the shape of a mouse report and the parts of an app for `ui.run` as aligned lists. `tests/help_layout.py` holds every entry to the layout rules now, with no exemption. Corrected on the way: `ui.list` says what `focused` does, and `ui.run` at the text level calls `start` and `draw` once, not only `draw`.
- **The mouse, in the shell's terminal functions and in the toolkit.** `term.mouse(true | "drag" | "motion" | false)` asks the terminal to report the mouse inside a screen (xterm modes 1000, 1002/1003 and 1006); after that `term.readKey` gives a map for each report, `{type: "mouse", action, button, x, y, mods}` (`press`, `release`, `drag`, `move`, `wheel-up`, `wheel-down`, `wheel-left`, `wheel-right`; cells counted from 0; `mods` of `shift`, `alt`, `ctrl`), and a string for each key as before. A script that does not ask never gets one. The terminal is told to stop when the screen ends, and on Ctrl-C, SIGHUP, Ctrl-Z, errors and a line being read; a report that is cut short or garbled is dropped. `ui.caps().mouse` is true where the terminal reports it (not the text level, `TERM=dumb` or the Linux console). `ui.run` takes `mouse: fn(event)` (and `hover: true`); `ui.menu` (wheel, click, double click), `ui.confirm` (click Yes or No) and `ui.view` (wheel) use it; so do the help browser (click a topic or a category heading, wheel in either pane) and the history picker (click a line to pick, wheel). New helpers: `ui.hit`, `ui.rowAt`, `ui.clicks` (double clicks) and `ui.drag`. Games stay on the keyboard.
- **Animation in the toolkit, done by the toolkit so that it works everywhere:** `ui.animation(frames, {fps, loop})`, `ui.advance`, `ui.frameOf`, and `animations: [...]` in `ui.run`, which moves them by a fixed step at each tick; a sprite's frames are a picture at the graphics level and a glyph at the screen level, and the text level shows one frame. `ui.spinner(text)` turns on the current line while work goes on and writes `text...` and `text: done` at the text level. None of it uses the animation of the Kitty protocol, which Ghostty lacks. New example `examples/ui-mouse/mouse.dksh`, a paint program with a mouse and a spinner, written once for all three levels.
- **Help pages are laid out to be read.** The long entries were one run-on paragraph; they are now short paragraphs with a blank line between them, and lists of options, keys and cases are lines of their own, aligned (`help cd`, `help history`, `help set`, `help help`, `help modes` and about thirty more). The summary and the details are separated by a blank line. On a terminal the text form wraps prose at the width of the window (at most 100 columns), keeps lists as they are, and `help --json` is unchanged. A list item is one line in the source; the text form and the full screen both wrap it under its text (a hanging indent, also in `ui.text`, which now keeps the indent of an indented line when it wraps). `tests/help_layout.py` fails when a paragraph is longer than 450 characters, a list item longer than 300, or a code span is cut by the end of a line.
- **`help environment` lists the environment variables dksh reads and sets,** made from one list, `src/envvars.zig`. The manual pages are checked against it.
- **The manual pages are brought up to date and checked: `tests/manpages.py`.** `dksh(1)` (the roff page and the Markdown copy) lists every builtin with its options, including `which`, `status`, `echo`, `hash`, `pwd` and `umask -S`, every environment variable (new in the list: `DKSH_ERROR_STYLE`, `DKSH_TABLES`, `DKSH_COMPLETE_HELP`, `DKSH_HISTORY_WARNING`, `DKSH_JOB_WARNING`, `CDPATH`, `COLORTERM`, `COLUMNS`, `LINES`, `LANG`, `LC_ALL`, `LC_CTYPE`, `TMUX`, `EDITOR`, `LESS`), the `\xHH` escape, the one-line failure message and the range of error codes (E0001 to E0127). `dksh-config(5)` describes what comes with dksh and the failures, tables and completion settings. `dksh-language(7)` is now a reference for the whole language (types, operators, strings and escapes, slicing, control flow, functions, classes, errors, modules). The test fails when a builtin, a variable, an option, a keyword or an escape is missing from the page that must hold it, when the roff page has groff or mandoc warnings, and when a page documents a name the language dropped (`docs/dksh.1` still said `substr` and `filter`).
- **One way to handle options in every builtin.** `NAME --help` (and a lone `-h`, where the builtin has no `-h`) prints what `help NAME` prints and runs nothing, even in a pipeline. An unknown option is one error, status 2: `NAME: -x: invalid option`, the usage line from the help text, and a pointer to `help NAME`; the wrong number of operands reads the same (`too many arguments`, `missing argument`). `--` ends the options of `exit`, `source`, `jobs`, `fg`, `bg`, `wait`, `disown`, `hash`, `exec`, `umask`, `ulimit`, `status` and the rest that take operands. New options bash users type daily: `jobs -l` and `-p`, `wait -n`, `umask -S`, `history -c`. `tests/builtin_options.py` reads every option from the usage lines in `src/helpdata.zig`, and checks that each is accepted and an invented one is rejected.
- **`help` is grouped by category.** Every help entry has one of fourteen categories (Getting started, Language, Shell builtins, Input and output, Text and strings, Lists and records, Pipelines and stages, Files and paths, Data formats, Time and dates, Terminal and UI, System and processes, Errors and debugging, Modules and tools). The full-screen browser shows the topics under a heading for each; the heading is a topic too and shows the category's page, `[` and `]` jump between categories, and a search shows only the categories that hold a match. The plain text form (and `less`) prints a heading with its entries indented under it, in aligned columns, one line each. `help categories` lists the categories with their counts; `help CATEGORY` shows one (name ignoring case, a dash for a space, or a unique start of three letters: `help files-and-paths`, `help dat`; an entry of the same name wins, so `help time` is the group; a close misspelling gets a "did you mean"). Tab after `help` completes categories too, and `help --json` has a `category` field. A test fails when an entry has no category or a category has fewer than three entries.
- **A UI toolkit that works at all three terminal levels: write a script once (`docs/ui-toolkit.md`).** Every `ui` widget now works at the text level too: `ui.menu` is a numbered list (answer with a number or the start of a name), `ui.confirm` is `question [y/N]`, `ui.input` a prompt line, `ui.view` goes through `less -R` when tall, `ui.progress` prints `name: 40%` about every tenth, `ui.box`, `ui.label`, `ui.text`, `ui.list` and `ui.status` are plain lines. With no input to read they give the default and say so on standard error; only `term.screen` still needs a terminal. New: a canvas of named layers with sprites (pixels at the graphics level, characters elsewhere), damage tracking and one write per `ui.flush` (`ui.canvas`, `ui.layer`, `ui.dropLayer`, `ui.clearLayer`, `ui.put`, `ui.fill`, `ui.frame`, `ui.sprite`, `ui.putSprite`, `ui.flush`, `ui.redraw`, `ui.fit`, `ui.lines`, `ui.stats`), the event loop `ui.run` (keys, fixed-timestep ticks, resize, a `text` version, the terminal restored however it ends), layout (`ui.split`, `ui.center`, `ui.margin`), `ui.caps()` and `ui.level(opts.level)` for the standard `--level=` option (NO_COLOR, `TERM=dumb` and `DKSH_TERM_LEVEL` are honoured), and helpers `ui.plain`, `ui.wrap`, `ui.active`, `ui.textLevel`. The hot parts (cells, diff, escapes, restore) are Zig; the widgets, layout, text fallbacks and `ui.run` are dksh sources in `src/ui/` embedded in the binary and loaded on first use, so startup is unchanged; copy a file to change it. The old screen widgets are now `ui.drawBox`, `ui.drawLabel`, `ui.drawText`, `ui.drawList`, `ui.drawStatus` and `ui.drawProgress`. `term.readKey(seconds, {ctrlC: true})` returns `ctrl-c` as a key. Tetris, Pacman, the help browser and the history picker are ported and have no drawing code per level (Tetris 664 to 566 lines, Pacman 732 to about 571).
- **A full redraw of a canvas costs about a third fewer bytes at the screen level and 43% fewer at the graphics level, and no longer grows with the number of rows** (a Tetris-like 80 by 24 scene: 3910 to 2490 and 8586 to 4897 bytes). After `ui.redraw` a blank cell is known to be on the cleared screen and is not written; a change of style writes only what differs; a hop to a cell further along the row is a cursor-forward or the cells again, whichever is shorter; a row or column 1 is left out of a cursor move. A frame with nothing changed is still 0 bytes, a one-cell change still 17. `tests/interactive/ui_redraw.py` holds the byte budgets and replays random edits through a terminal that checks every cell's character and style after every frame; a unit test in `src/canvas.zig` does the same for random canvases, wide characters included.
- Fixed: a scope with many names could lose a name (an `Env` test was added); the cause was a dangling name in the library loader, not `Env`.
- **Every tool that reads dksh is checked against the compiler: `tests/toolsync.py` (the drift rule).** It reads the names in `src/helpdata.zig`, the keywords of `src/parser.zig`, the options of `dksh --help` and the error codes of `src/hints.zig`, and fails `zig build spec` when the formatter, the documents, the man pages, Vim, Microsoft Edit, tree-sitter or the language server lacks one (about 1,400 checks). What it found and fixed: the roff man page still documented `substr(s, start, length)`; `isUtf8` was in no man page; the Vim syntax colored the range `..` as a bracket; the Edit sample did not use eight keywords (`while`, `return`, `break`, `subshell`, `finally`, `true`, `false`, `null`) and its patch is now checked against `make-patch.sh`; the language server did not complete `else`, `catch`, `finally`, `extends`, `in`, `orelse`, `as`, `pub`, `true`, `false` or `null`. `docs/design.md` has a new step in "Before adding a feature": update fmt, docs, highlighting and the language server, and `tests/toolsync.py` must pass.
- **A tree-sitter grammar: `editors/tree-sitter-dksh/`** with `grammar.js` (from `docs/grammar.ebnf`), an external scanner for the statement-ending newline (`src/scanner.c`), `queries/` (`highlights.scm` with standard nvim-treesitter capture names, `indents.scm`, `folds.scm`, `locals.scm`, `injections.scm` marking `regex('...')` as regex), 43 corpus tests, `gen.py` (writes the word lists of the highlights from the compiler's lists) and install steps for the `master` and `main` branches of nvim-treesitter and for plain Neovim. `src/parser.c` (1.7 MB) is generated, not committed. `tests/treesitter.py` generates the parser, runs `tree-sitter test`, parses every example, every spec script (apart from three that are wrong on purpose) and every dksh block of the documents without an error node, runs `tree-sitter query` on each query file, and runs Neovim 0.11 headless with temporary XDG directories to check the file type, that every query parses and that about 45 key tokens get the standard captures; skipped with a message where `tree-sitter`, a C compiler or `nvim` is missing. It is a lexer-level reading like the Vim file: a line is a command, an assignment or a call by its first word, so it is exact for highlighting, folding and indenting and is no checker.
- **The language server offers quick fixes (`textDocument/codeAction`) for names the language dropped:** `$?` becomes `status`, `filter(` becomes `where(`, `contains(a, b)` becomes `b in a` and `substr(s, 2, 3)` becomes `s[2..5]`, only where the rewrite is certain (simple arguments, not in a comment, not a method), and completion offers the words the grammar reads only in some places (`else`, `catch`, `finally`, `extends`, `in`, `orelse`, `as`, `pub`, `true`, `false`, `null`). Tests in `tests/lsp.py`.
- **Vim: the range `..` is an operator** (`0..3`, `xs[1..]`, `xs[..2]`; `cd ..` is still a path). More cases in `tests/vim.py`: `=>`, `..`, `!~`, `<<=`, `\u{...}` and `\x41` escapes, triple strings with `${ }`, and every number form.
- **`\xHH` works inside double-quoted strings** (two hex digits, ASCII only: `"\x41"` is `A`). A byte above 7F is an error with the way to write it (`\u{e9}`), and every bad string escape has a code, E0127, with `--explain` text and a hint that lists the escapes. `echo -e` and `fromAscii` keep accepting every byte, since they write bytes.
- **Breaking: `type NAME` is gone; `which [-a] NAME...` says where a name comes from** (a function, a builtin or a program; `-a` lists every match, in the order bash's `type -a` does; status 0 only when every name was found; `which NAME |> ...` gives the records `type` gave). `type(x)` is now the only `type`: using the old form gives a hint pointing to `which`. `command -v` and `command -V` stay, for bash users. A function of your own named `which` still wins, `command which` runs the builtin and `/usr/bin/which` runs the program.
- **A failure reported at the prompt is one line** (when failures stop there, `set -e`): `status 1: cat nosuchfile`, `status 139 (crashed: segmentation fault, SIGSEGV): ./a.out`, or `status 2: ls /nosuch (in f())`, and no source box repeats what you typed. Scripts, `-c` and sourced files keep the full report. `DKSH_ERROR_STYLE=full` gives the full report at the prompt too.
- **Breaking: one way to filter, sort, slice and test for a piece of text.** The stages that take a field or a function of the item (`where`, `reject`, `select`, `sortBy`, `groupBy`, `uniq`, `any`, `all`, `each`, `map`) now also work as a function with the list first: `where(items, .age > 30)` is `items |> where(.age > 30)`, with the same arguments and the same result, so there is one rule to teach. The functions `filter(items, fn)` and `sort(items, cmp)` are gone: use `where` and `sortBy`. `sortBy` with no argument sorts the items themselves (`sortBy([3, 1, 2])`), and `sortBy` with a function of two items is a comparator (`sortBy(a, (x, y) => y - x)`). `substr(s, start, length)` is gone: use a slice, `s[start..end]`. `contains(s, sub)` is gone: use `sub in s`, which also works on lists and maps. Using an old name says what to write instead. Shipped scripts, examples, docs and the Vim syntax file are updated.
- **`history` takes a range and `-n`:** `history 20..30`, `100..`, `..10`, or a count for the last N; `-n` (`--no-numbers`) drops the numbers, so `history -n 20..30 > cmd.txt` needs no `cut`. Words still filter, `--` ends the options, and `history 20..30 |> ...` follows the range.
- **A history picker:** `history --pick`, and **Alt-R** at the prompt (with what you typed as the search): a full screen list (graphics and screen levels), search as you type, Ctrl-D this folder, Ctrl-O succeeded; Enter puts the command on the next prompt without running it. On a text terminal `history --pick` prints the plain list. Ctrl-R is unchanged.
- **Commands are remembered by place:** the shell keeps where each program it ran was found on `PATH` (3000 runs with a 300 directory PATH took 2.0 s, not 4.7 s). New builtin `hash` (`hash`, `hash -r`, `hash NAME`, `hash -d NAME`); `set +h` turns it off, `set -h` on. Cleared when `PATH` changes; a program that is gone is looked up again.
- **Removed: the `edit` builtin.** Programs read `$VISUAL` and `$EDITOR` themselves; `edit` now runs a program of that name, or is a missing command.
- **`dksh --explain CODE` is colored on a terminal** like the help pages and error snippets; `--no-color`, a non-empty `NO_COLOR`, `TERM=dumb` and a pipe give plain text.
- **A file that cannot be run says why (E0126, status 126):** `./tool` without the execute bit says `./tool is not executable` and names `chmod +x ./tool` or `dksh ./tool`; a directory says `is a directory`; a script whose `#!` interpreter is missing or not executable names the interpreter.
- Tests no longer read an installed `/etc/dksh` (`DKSH_SYSCONFDIR` is set for the interactive suites).
- **`docs/design.md`: one way to do it.** The rule that dksh keeps one native way per task, with a "which one do I use" table, the deliberate migration aids for bash users (`echo`, `source`, `PS1`, `test`, ...), and a checklist for features that overlap old ones. Its examples are run by `tests/docs.py`.
- **`status` shows the exit status of the last command** (what `$?` is in bash): type `status`, or write `status()` in an expression. Reading it does not change it, and `false || status` sees the status of `false`. `status(cmd)` still runs a command and gives its status. `$?` and `$status` now point to it (E0111); `echo $?` is an error without the confusing "no matches for glob pattern" after it.
- **`echo` is a builtin** with bash's rules: `echo [-neE] [word...]`, `-n` no newline, `-e` reads backslash escapes (`\n \t \e \xHH \uHHHH \0NNN \c`), `--` is printed like any word, an option list with another letter (`-x`, `-nx`) is printed as text. It no longer starts `/usr/bin/echo` (100,000 calls took 1.3 s instead of minutes on a busy machine); `command echo` is the builtin and `/usr/bin/echo` is the program; a `fn echo` still wins. `docs/language.md` has a new paragraph "Escapes in `print`, `echo` and strings".
- **Text to ASCII and back:** `toAscii(s, {mode, replacement})` writes readable ASCII (`"translit"`, the default: é to e, ß to ss, — to `--`, € to EUR, ½ to 1/2, curly quotes straight, arrows, box lines, Greek and Cyrillic romanised, spaces and invisible characters sorted out; what has no replacement becomes `?`), or loses nothing (`"escape"`: `\u{e9}`, `\\` for a backslash, `\xHH` for a byte that is not UTF-8), `"drop"`, or `"strict"` (an error naming the character, line and column). `fromAscii(s, {form, unknown})` reads the escapes back (and HTML entities with `form: "html"` or `"both"`): `fromAscii(toAscii(s, {mode: "escape"})) == s` for every string. `isAscii`, `isUtf8` and `nonAscii` (the first non-ASCII character as `{index, line, column, codepoint, char}`) check a text before saving it. The table is generated by `tools/gen_asciitable.py`. 7.7 million characters (about 10 MB) take 0.05 s to transliterate. Common tasks has "Save text as ASCII".
- **`--flowchart=svg` draws the calls between functions and can fit a shape.** Every call of a function of the script is a line from its box to the `start` of the function called, in the caller's colour, with rounded corners, a legend, and hover text naming caller, callee and line: solid for a call, dashed for a callback, dotted for a call through a variable or an object's method, thick for recursion; the top level comes first with an entry arrow. `--calls=off` draws the blocks alone and `--calls=numbers` numbers the calls in the order a run first meets them. New `--ratio=W:H` (`16:9`, `4:3`, `1:1`, decimals, `slide`, `paper`) and `--columns=N` lay the functions out in framed columns, in script order, to the nearest shape instead of one very long column. `--flowchart=edges` adds `call` lines. The ASCII drawing is unchanged.
- **`dksh fmt`: a formatter for dksh scripts.** `dksh fmt FILE...` rewrites files in place (prints nothing), `dksh fmt -` filters standard input to standard output, `--check` names the files that would change and exits 1 (for CI), `--diff` prints a unified diff. It sets layout only: four-space indentation, the opening brace on the line of what opens it (`} else {` on one line), one space around binary operators and after commas, no space inside brackets, maps as `{a: 1}` and blocks as `{ return x }`, no trailing space, at most one blank line, one final newline. **Commands, strings and comments are left exactly as written**, and so are your line breaks and trailing-comma lists. A syntax error exits 2 and leaves the file alone. The formatted text is parsed again and must give the same syntax tree; if it does not (exit 3) nothing is changed. Built on the parser (new `parser.Record` says where commands and blocks are) with a layout pass over the remaining tokens (`src/fmt.zig`). The language server answers `textDocument/formatting` (whole document; no range formatting). The style is in `docs/style.md`, with man page and guide entries; the scripts in `examples/`, `data/` and `src/` are formatted (`tests/fmt.py` checks it, and checks the whole corpus: idempotent, every comment kept, the spec suite passes on formatted copies). `fmt` is the first word of the command line only: a script named `fmt` runs as `dksh ./fmt`.
- **The default prompt uses FenrirOS's colors** (from dkbuild's `base-files/files/shrc`): bold cyan user, magenta `@`, yellow host, blue path and sign. Left out when `NO_COLOR` is set and not empty, or `TERM=dumb`. Existing user copies of `dkshrc` are not touched.
- **`help` opens its full screen at the screen level too**, not only where Kitty graphics work: a Linux console, xterm, tmux, screen and vt100-style terminals get the same browser (topics, `/` and `?` search, `n`/`N`, the keys of `less`, colors, resize), and the terminal is no longer asked about Kitty graphics first (the browser never drew a picture). At the text level (`TERM=dumb`, `DKSH_TERM_LEVEL=text`, `help --text`, a pipe or a file) `help` prints plain text through `less -R` when the page is long and `less` is in `PATH`. Before, a screen-level terminal got the whole topic list as plain text.
- **`cd` has bash's options:** `-L` (the default) keeps symbolic links in the working directory name, so `cwd()`, `env.PWD` and the prompt show `link` after `cd link` and `cd ..` returns to where the link is; `-P` resolves links first; the last of the two wins, `-e` with `-P` fails when the real directory cannot be read, `--` ends the options. `CDPATH` is searched for a relative name and `cd` prints the directory it found. `cd --help` shows the `help cd` page (a shared helper other builtins can use), and an unknown option (`cd -x`) is an error with the usage line and status 2; before, `cd -P link` said "too many arguments". New builtin `pwd [-L|-P]` (links kept by default). A shell started inside a link keeps the link's name from `PWD`. `help cd`, `docs/shell.md` ("Moving around"), the man pages and the language reference are updated.
- **Vim and Neovim support in `editors/vim/`** (installed to `share/vim/vimfiles/`): `syntax/dksh.vim`, `ftdetect/dksh.vim` (`*.dksh` and a `#!` line naming dksh), `indent/dksh.vim` and `ftplugin/dksh.vim`, with install steps for Vim, Neovim, vim-plug and lazy.nvim and the settings to start `dksh --lsp` from Neovim, nvim-lspconfig, vim-lsp, yegappan/lsp and coc.nvim. The syntax file is a lexer, so command words are a guess; keywords, built-ins, library functions, stages, strings with nested `${ }`, numbers, operators and redirections are exact. `tests/vim.py` runs Vim headless over every example, spec script and guide code block (no open region, the right group for about 70 tokens, `gg=G` leaves the examples unchanged) and fails when `src/helpdata.zig` or `src/parser.zig` has a word the syntax file lacks. Tried with Vim 9.1; Neovim is not installed on the development machine, so its instructions are untested.
- **The system configuration installs to `zig-out/etc/dksh/`** (`profile.dksh`, `dkshrc.dksh`, `dkshrc.d/`), not `share/dksh/`: these are the defaults, so a distribution copies the `etc/` tree to `/etc`. README and `docs/shell.md` say so.
- **The default `dkshrc` gives the usual distro shortcuts:** `ll`, `la` and `l` (with `ls`, GNU only, so util-core's table stays), colored `grep`, `egrep`, `fgrep` and `diff` (only when the program knows `--color`), and `LESS=-R` when unset. All except `LESS` are left out when `NO_COLOR` is set. Existing user copies of `dkshrc` are not touched.
- **Error messages tell you what to do.** Eight new codes with `--explain` text: E0016 division by zero, E0017 calling a value that is not a function, E0018 a value of the wrong type (every "needs X, got Y" message, with the usual conversion: `str(x)`, `int(x)`, `[x]`, `split(s, ",")`, `orelse`), E0019 a `for` over a number, text or null (`0..n`), E0020 a file that cannot be read or written (the reason in plain words, a file of nearly the same name, `mkdir -p` for a missing folder, `ls -l` and `chmod` for permissions), E0021 a module `import` cannot find (the places it looked), E0022 text that is not in the format it was read as (JSON, YAML, TOML, XML, CSV, JSONL: line and column, the line of the input, what the format wants), E0023 a number was expected (`exit abc`). Names other languages use get the dksh spelling (`toInt`, `length`, `toString`, `True`, `None`, `range`, `puts`, `append`, `strip`, and `HOME`, `${USER}` for `env.HOME`). `cd ~nobody` names the missing user, `cd wrk` suggests `work`. The "command failed" line says what a status means (126, 127, 130, 134, 137, 139, 141, 143). Tips without a code: a `switch` with no matching arm, a glob that matched nothing, indexing null, `${NAME}` not set, a recursion that never ends, `env.X = 5`, a null or list passed as a command argument. Description files that are skipped say where the JSON went wrong or which key is wrong. An `error("...")` of your own is never given a code or hint. Several messages changed: `invalid JSON at character N` is now `at line L, column C` (counted in characters).
- **`examples/pacman/`: Pacman written in dksh** (installed to `share/dksh/examples/pacman`), the second example game. A maze read from `maze.txt`; four ghosts with their own targets (chase, ambush, flank, shy) that find their way with a breadth-first search; scatter and chase modes, frightened mode, lives, levels that get faster. At the graphics level the sprites glide between cells; at the screen level it uses colored cells, and at the text level it is played a line at a time. `Esc` goes back one screen (pause back to the game) and quits from the game, game over and "too small" pages. `--keys`, `--demo` and `--seed` run it without a terminal; tests are in `rules.dksh`, `ai.dksh` and `tests/interactive/pacman.py`.
- **Breaking: `from("csv")` and `from("tsv")` read numbers and booleans as such.** A field that looks like an integer (`-?(0|[1-9][0-9]*)` that fits), a float (fraction or exponent, finite) or `true`/`false` (any case) is that value, so `where(.age > 30)` and `sortBy(.age)` work; an empty field, `007`, `+5`, `1e999`, a number too large for an int and any quoted CSV field stay text. `from("csv", {types: false})` keeps every value as text, as 0.6.0 did. `from("zsv")` is unchanged: its header says the types. The same stages take options for zsv only (`check`, `partition`, `dense`); the other formats take none.
- **`from("csv")`, `("tsv")` and `("zsv")` read a stream of lines as it arrives**, as `jsonl` does: `first(10)` stops the program, and `count`, `measure`, `last` and `uniq` hold no more than they need. A 64 MB, 1.5 million row CSV counted with `cat big.csv |> from("csv") |> count()` peaked at 2.1 GB before and 53 MB now; `|> uniq(.name) |> count()` 2.5 GB before, 66 MB now; `|> first(3)` 2.1 GB before, 4 MB now. A string or a list still gives a list. toml, yaml and xml are read from the whole text (their formats need it); zsv with options too.
- **`last`, `measure`, `sortBy` and `groupBy` read a sequence one item at a time.** `last(n)` keeps only n items and `measure` only its sums, so they no longer hold the stream (`cat big.csv |> last` 152 MB before, 53 MB now). `sortBy` and `groupBy` must hold every record, but no longer make a copy of the whole stream first (1.5 million rows: `sortBy` 2.6 GB before, 1.6 GB now; `groupBy` 2.5 GB before, 1.4 GB now), and `groupBy` sets a group's count once, not once per item. Documented in the language reference ("Memory").
- **A history file that cannot be written is reported once**, with the file and the reason; the session carries on with its history in memory. `DKSH_HISTORY_WARNING=off` silences it.
- **`help` pages a long page through `less -R`** on a terminal without graphics when the page is taller than the window and `less` is in `PATH`; otherwise, in a pipe, or when the page fits, it prints as before.
- Documented: `exit` and Ctrl-D leave running background jobs alone (a stopped job is ended by the system's hangup of orphaned groups); a program's single line over 16 MiB is refused (`readFile(path) |> from("json")` has no limit).
- **`count` and `reduce` use one item at a time** instead of collecting the whole sequence first, so `yes | head -n 50M |> count()` stays small (it needed 5.9 GB) and the producer is closed early. `sortBy`, `groupBy`, `last`, `uniq` and `measure` still hold their input, and `from("csv"/"zsv"/"toml"/"yaml"/"xml")` read the whole text first.
- **A refused `setpgid` is reported once per session** (a security policy such as SELinux can deny it over ssh): the message names the cause and `DKSH_JOB_WARNING=off` silences it. On hangup the shell also signals each job's processes directly, so jobs end when an ssh session drops.
- Fixed: the shipped prompt showed `null@host` when `USER` is unset (`su` without `-`, `env -i`); it now asks the system for the name.
- Found by stress testing on a FenrirOS machine (Linux 7.3.6, dinit, SELinux enforcing): a 30-minute mixed run stayed at about 65 MB; 20 shells sharing one history file kept it intact; 200 background jobs, signal storms, a full disk, a read-only filesystem and tight limits all ended with clean errors.

## 0.6.0

- **Documentation pass for 0.6.0.** New chapter "Common tasks" in `docs/advanced-scripting.md` (27 how-to entries, every example run by `tests/docs.py`). **`help search WORD...`** finds entries, error codes and those how-to entries by any word (`help search symlink`). Markdown manual pages, installed beside the roff `dksh.1`: `dksh.1.md`, `dksh-language.7.md`, `dksh-scripting.7.md`, `dksh-config.5.md`, and the existing `dksh-terminal.7.md` and `dksh-descriptions.5.md`. `tests/docs.py` checks that `dksh.1` and `dksh.1.md` agree on options, exit statuses and startup files, and that the task headings and `src/tasks.zig` agree.

- **`examples/tetris/`: Tetris written in dksh** (installed to `share/dksh/examples/tetris`). It draws kitty pictures on a terminal that shows them (each block is sent once, then placed), colored cells and box characters on any terminal that can place the cursor, and a line-at-a-time text mode otherwise. SRS rotation and kicks, 7-bag, hold, ghost, lock delay, line-clear flash, levels, high score in `$XDG_STATE_HOME/dksh/tetris-score`. Options: `--level`, `--seed`, `--start`, `--keys`, `--demo`, `--print-keys`. The rules (`rules.dksh`) and the demo player (`ai.dksh`) have `test` blocks; `tests/interactive/tetris.py` plays it in the fake terminal.

- **The system sets a baseline, your files tune it:** your settings win over `/etc/dksh`, in every case. Whichever of `PS1` and `fn prompt()` was set last is the prompt (before, `prompt()` always won, so a system `prompt()` could not be overridden by a user's `PS1`); `PS2` likewise. `DKSH_COLORS = "+command=33"` changes or adds only the entries named, a plain value replaces them all. `precmd` and `preexec` also run every `precmd_...` and `preexec_...` function in name order, so a system file and your own can each have one. Documented in docs/shell.md, "System baseline, your tuning".
- **`/etc/dksh/dkshrc.d/`:** the installed `dkshrc.dksh` runs every `*.dksh` there in name order, before your own file. A file with a mistake is named and skipped. `DKSH_SYSCONFDIR` points the system files somewhere else. The folder installs to `share/dksh/dkshrc.d/` with a README and an example.
- **`df -h |> ...` in a script works with util-core's `df`:** a command that starts a `|>` chain now drops the pure formatting options (`-h`, `--human-readable`, and `-H -k -m -P -B` where a description lists them to drop), as the prompt does. `-T`, `-i` and `--output`, which change the fields, are never dropped: the program's own error is right.
- Wording: util-core 0.5.0 (23 descriptions) and util-unix 0.7.0 (6) are released; they install to `PREFIX/share/structured/`.

- **A variable that hides a group is reported before anything runs (E0123):** `var path = "x"` followed by `path.base(...)` gave an error only when that line ran, after earlier commands had. It is now a warning where `path.base` is written, in a run, `-n` and the language server. A warning, not an error: names such as `path`, `time` and `json` are natural names for variables, and a variable that is a map may have that field.
- **Three messages say what is wrong:** a map as a switch arm (`1 => {a: 1}`, E0124: write `({a: 1})`), several statements in `$( )` (`$(a; b)`, E0125: put them in a function), and a bare number as a command (`{ 5 }` in a block arm: "`5` is a number, not a command").

- **An empty `NO_COLOR` counts as unset everywhere**, as no-color.org says; a non-empty one turns colors off at the prompt line, in messages, tables and `term.style` alike. This was already how the shell behaved; the documentation said the prompt treated an empty one differently, and now a test keeps all of it the same.

- **`trap(15, fn)` takes a signal number** as `kill(pid, 15)` does, not only a name or a number written as a string.

- **`print(obj)`, `printErr`, `write` and `"${obj}"` call a class's `toString()`**, as `str(obj)` did. Objects inside a list or map still show as `<Name object>`.

- **`print (x)` says what is wrong (E0122):** a space before `(` makes `print` a command. The message gives the call to write, `print(x)`, and says to quote the text if a command was meant.

- **A keyword, `true`, `false` or `null` cannot be a name (E0121):** `var if = 1` and `fn true() { }` were accepted and only failed when the name was used. Now the declaration is the error, in a run, `-n` and the language server. `in`, `as`, `else`, `catch`, `finally`, `extends`, `pub`, `test` and `orelse` stay usable as names.

- In the help pager a search line takes every character as text (`q`, `n`, space, `/`); Esc, Ctrl-G or Ctrl-C cancel it and stay on the page, and Esc or `q` leave the screen. `ui.input` cancels on Ctrl-G and takes a `ctrlC` setting.

- **`help` is colored and scrolls like `less`.** Code in a page (signatures,
  examples, `code` in prose) has the colors of the prompt, so `DKSH_COLORS`
  changes them; `NO_COLOR` (non-empty), `TERM=dumb` and `help --no-color` turn
  them off. `help --text` is colored too on a terminal, never into a pipe or file.
  A page longer than its window scrolls with `j k space b d u g G`, Page Up and
  Down; `/` and `?` search the page (a regular expression, plain text if it does
  not compile; case-insensitive unless it has a capital), `n` and `N` go to the
  next and previous match, matches are shown in reverse video, and the status line
  shows the position and the number of matches. A resize keeps the same text on
  top. In the topic list `/` still searches the topics.
- `ui.text` takes `styled: true` (keep colors in the text), `find` (show matches),
  and `line` (the text line to show first), and returns `line`, `hits` and `matches`.
- Fixed: the `modes` topic showed `\"x\"` where it meant `"x"`.

- **Documentation read through by hand and corrected:** the list of names a variable may not take, `print (x)`, the error texts, division by zero on floats, `trap` signals, `$( )` limits, `NO_COLOR`, `>&2`, nesting limits, and a complete example in `docs/language.md` that failed because a loop variable hid the `path` group.
- The default `dkshrc.dksh` colors `ls` (GNU `ls --color=auto`), unless `NO_COLOR` is
  set or `ls` can give records, so that its table at the prompt stays.

- **Arrow functions can have a `{ }` block as their body:** `trap("INT", sig => { cleanup() })`. A `{` after `=>` is a map when it is empty or starts with a key and a colon, as before; anything else is a block, which gives a value with `return`.
- **`identify` is optional in a description file.** Without it nothing is checked against `--help`; the files shipped with dksh keep it (a test checks). A description file that cannot be read now says so, once, like one with a mistake in it.
- **A line that starts with a variable now says so:** `x + 1`, `x == 1`, `x * 2` and `x` alone say that `x` is a variable and what to write (`print(x + 1)`, `x = x + 1`); `x[0]` and `x.a` as statements say to use `print`.
- **Assigning to a `const`, a function, a class, an enum or an import is found before anything runs** (E0006), by `dksh -n`, the language server and a plain run. It used to be found when the line ran, after earlier output.
- **`wait` with no argument is 0** however the jobs ended, as in bash, so `kill %1; wait` no longer stops a script. `wait %N` still gives that job's status.
- **`cmd || print("failed")`, `cmd || error("failed")`, `cmd || break`, `cmd || continue`, `cmd || return 1` and `cmd && log.warn("x")` now work:** after `&&` and `||` a call or a jump may stand, not only a command. A call counts as success. A declaration, `if`, loop or assignment there is E0116, now with a different text.
- **Documentation rewritten for use:** `docs/README.md` is an index;
  `docs/shell.md` is the guide to the shell (starting, startup files, prompt,
  keys, colors, history, completion, jobs, records and tables at the prompt,
  help and errors, debugging, terminals, environment, exit statuses, login
  shell, "Coming from bash" and "Coming from Python", troubleshooting);
  `docs/advanced-scripting.md` is a new guide with worked scripts; the language
  reference lost the sections that moved to the shell guide and gained a table
  of every error code. `docs/manpages/dksh-descriptions.md` documents the
  description file format.
- `tests/docs.py` now runs the examples of the shell guide and the advanced
  guide in a sandbox and compares their output with the page, checks that every
  error code, function, stage, command and shipped description is mentioned,
  and has `--record` to write the outputs of new examples.
- Fixed: `help from` and `help to` did not list `zsv`.
- Fixed (found by stress testing):
  - a file that sources itself crashed the shell;
  - `s += text` in a loop copied the whole string every time (seconds for a
    few hundred kilobytes);
  - `print`, `write`, `writeFile`, `appendFile` and pipeline results ignored a
    failed write, such as a full disk;
  - with standard error closed, messages came out on standard output;
  - pasting a long line at the prompt redrew it after every character;
  - Tab inserted a file name holding a line break unquoted;
  - `to("zsv")`, `to("csv")` and `to("tsv")` dropped a last row that was one
    empty field;
  - a caught `subshell` failure was still the script's exit status;
  - `$( )` gave empty text when there was no memory for the output;
  - builtins' messages passed on control characters from what they quoted.
- Running out of memory says so instead of printing a trace.
- `// comment` and `cmd || error("...")` now say what to write (E0120, E0116).
- **Tab completion** of arguments: devices and mount points, units, jobs and
  processes, ssh hosts, git branches, and other programs' options and
  subcommands from their `--help` (`DKSH_COMPLETE_HELP=off` turns that off).
- A second Tab opens a list to move through with Tab and the arrows.
- Up and Down show each command once.
- **Descriptions for many more programs:** the util-linux, iproute2 and systemd
  tools with JSON output, `pip`, `npm`, `cargo`, `gh`, `ffprobe`, `sensors`,
  `ethtool`, `iostat`, `mpstat`, and untested ones for LVM, `btrfs`, `lshw`,
  `nft`, `smartctl`, `nvme`, `podman` and `kubectl`. `|>` now gets records from
  them, not lines.
- New description key `only_options`; `records_key` may be a path or `*`.
- **dksh has descriptions for `lsblk`, `findmnt`, `lscpu`, `lsmem`, `lsns`,
  `lslocks`, `lsirq`, `systemctl`, `loginctl`, `journalctl`, `ip` and
  `docker`**, so `|>` gets records from them, not lines, and some show a table
  at the prompt. A description on disk comes first.
- Description files have new optional keys: `records_key`, `subcommands`,
  `value_options`, `no_json_options`, `table_operands` and `prompt`. A file
  that gives no JSON arguments now turns description off for its program.
- **Breaking: `printf` and `sprintf` are gone.** Format inside the string,
  `"${price:.2f}"`, with printf's codes. There is no `*` width.
- Added `write(...)`, `print` without the newline.
- **Breaking: `readLine` is now `input`.**
- `read x` now says what to write instead (E0119).
- Added `set -e`, `set +e`, `set -x` and `set +x`. Stopping at a failed command
  stays the default.
- **Changed: a command that cannot be found is an ordinary failed command**
  (status 127, or 126 when it cannot be run): `||`, `&&`, `!`, `if`, `+e` and
  the rest handle it. Its message is still written to its standard error.
- **zsv** (CSV with column types, an index and partitions): the `zsv` group and
  `from("zsv")`, `to("zsv")`.
- Added `isLink(p)` and `path.type(p)`, which tell files, directories, links,
  device nodes, pipes and sockets apart.
- **`subshell` can give a value:** `var r = subshell { return x }`.
- Fixed: names from a `source`d file could not be used in expressions or
  assigned to by a script, only at the prompt.
- **Changed: a function whose failure is looked at ends at the failing
  command.** In `f || x`, `f && x`, `! f`, `if f { }`, `while f { }`,
  `status(f)` and `capture(f)`, a command failing inside `f` ends `f` with that
  status instead of stopping the script. `error()` and mistakes still stop it.
- Added a `kill` builtin that takes job numbers (`kill %1`), `-9`, `-TERM`,
  `-s` and `-l`.
- Fixed: a lone program started with `&` ran under an extra shell process, so
  signalling the job's process left the program running.
- `yaml.save` writes an alias out in full when what it names was changed,
  instead of failing.
- Braces without spaces (`{echo x}`) and a `{ }` block on its own now say what
  to write (E0118).
- Documented what Ctrl-Z does inside a loop.

## 0.5.0

- **Changed: operator order is now Zig's.** `&`, `^`, `|` and `orelse` are one
  level, left to right: `4 | 1 & 3` is 1 (it was 5).
- **Changed: `break` and `continue` outside a loop are errors**, found before
  anything runs, also in a function or `subshell` inside a loop.
- Added `%=`.
- `cmd || break`, `if (test -d x)`, and `if n > 3` without parentheses now say
  what to write instead.
- Documented command mode, expression mode and each meaning of `|`, `||`,
  `|>`, `&` and `>`, with `help modes`.
- Fixed: Ctrl-C at the prompt ended the running program but not the loop around
  it, and could not stop a loop of the shell's own at all.
- Fixed: `list[f()] += 1` called `f()` twice.
- Fixed: dksh aborted at startup under a small `ulimit -v`.
- Fixed: a list or map that holds itself, or is nested very deeply, crashed
  `print`, `==` and `json.stringify`.
- Fixed: `exit` in a sourced file ended only the file.
- Fixed: `a & b` on one line was a syntax error.
- Fixed: `wait` could not be stopped with Ctrl-C; foreground commands used up
  job numbers.
- Fixed: environment names with `=` in them and values with a zero byte are
  now errors.
- `|`, `&&` and redirections after a block, redirecting a call, and
  `cmd | while ...` now say what is wrong.
- Fixed at the prompt: wide characters and two-line prompts misplaced the
  cursor; arguments such as `("a", 1)` were colored as missing commands.
- **The whole Kitty graphics protocol** (kitty-zig 0.2.0): transfer by file,
  temporary file and shared memory, image numbers, offsets in a cell, relative
  placements, Unicode placeholders (`term.placeholder`), every way of deleting,
  animation (`term.addFrame`, `term.animate`, `term.composeFrames`) and tmux
  passthrough. `term.image` and the others now wait for the terminal's answer,
  and what it refuses is an error; `check: false` sends without waiting.
- Stages after `|>` have their own color at the prompt.
- **`DKSH_COLORS`** sets the colors of typing, messages and tables.
- **terminfo:** the cursor, screen, colors and keys follow the entry for
  `TERM`, with the previous sequences where there is no database. A `dumb`
  terminal now gets plain line input at the prompt.
- **`term.level()`** is `"graphics"`, `"screen"` or `"text"`;
  `DKSH_TERM_LEVEL` lowers it.
- Documentation checked against the shell and corrected, and `tests/docs.py`
  added to `zig build spec` so that examples and the grammar are tested.
- **Language server:** `dksh --lsp` gives editors errors with their codes,
  completion, hover and signature help, go to definition and document symbols,
  without running anything. Setup is in `editors/`.
- **Microsoft Edit highlighting:** `editors/msedit/` holds a source patch.
- Fixed: very deeply nested source crashed the shell. It is now an error
  ("nested too deeply"), as is a statement chaining more than 2000 parts.

## 0.4.0

- **Terminal:** `term` can now draw full screens (`term.screen`, restored
  however it ends), read keys, and style text; the new `ui` group has boxes,
  lists, menus, dialogs and a progress bar.
- **Pictures:** `term.hasGraphics()` and `term.image()` use the Kitty graphics
  protocol, through kitty-zig. Parts of the protocol are not covered yet (see
  docs/PLAN-terminal.md).
- **`help` opens a full screen** on terminals with Kitty graphics. `--text`
  gives the old output, as do other terminals and pipes.
- **History search:** Ctrl-R now lists the matches, with words in any order and
  filters for this folder, this session and success. `history WORD...` searches
  from a script. This replaces the one-line incremental search.
- `sleep()` is no longer cut short when the script is suspended and resumed.
- Fixed: a program started at the prompt could run for a moment before it was
  given the terminal, and be stopped or refused if it read it at once.
- **Flowcharts:** `dksh --flowchart script.dksh` draws the control flow of the
  top level and of each function, method and `test` block, with line numbers,
  without running anything. `--flowchart=svg` writes a picture and
  `--function=NAME` draws one function.

## 0.3.0

- **Error codes and hints:** common mistakes show a code and, when the fix is
  likely, a `help:` line: similar names, wrong argument counts, and bash habits
  such as `export`, `then`/`fi`, `$(( ))`, `x=1`, `<<EOF` and `>&2`.
  `dksh --explain CODE` and `help CODE` show the cause, a failing example and
  the fixed one. A caught error has the code in `e.errorCode`.
- New warnings for bash habits that run but mean something else: backticks,
  `$1`/`$@`/`$#`/`$?` unquoted, and `echo name` where `name` is a variable.
- `<<` is now a syntax error (it failed when run before).
- **Breaking:** `errorCode` is a field of `Error`, so a subclass cannot declare
  a field of that name.
- Fixed: a lone `[` was taken for a file pattern, so the `[` command failed.
- **A debugger:** `dksh --debug script.dksh` and `breakpoint()`, with the
  commands of gdb and lldb: breakpoints, stepping, `bt`, `frame`, `p` (also
  assigning), `list`, `info locals`, `shell`. An uncaught error stops for a
  look at the variables. `help debugger`.
- Faster: function calls by about a fifth, method calls by about a third, and
  loops use far less memory. Behaviour is unchanged.
- **At the prompt, a program with a description file shows a table** (`ls`,
  `df -h`, `du -sh`...). Scripts, pipes, redirections, `command ls` and options
  about text give the program's own output. `env.DKSH_TABLES = "off"` turns it
  off.
- A `|>` chain ending on a terminal draws records as a table.
- Stages `table` and `list`, and `width(s)`, the terminal columns a string takes.
- `yaml` and `xml` groups, and `from`/`to` for both. `yaml.save` keeps comments.
- Description files may list `table_options` and `table_drop_options`.

## 0.2.0

- A command or `|` pipeline can start a `|>` chain: `ls |> where(.size > 1024)`.
  Programs with a description file give records, others lines. `$( )` around a
  chain gives its value, and `.field` names a field of the current item.
- Stages: `where first last skip uniq any all compact select reject get columns
  sortBy groupBy reverse map each insert update rename default flatten enumerate
  append prepend merge zip count measure reduce schema tap lines`, and `from`
  and `to` for JSON, JSON lines, CSV, TSV and TOML. Naming a field that no
  record has is an error, and a misspelt one is pointed out.
- A program can follow `|>`: `find . -name '*.o' |> rm`. Records are given to
  it as the files they name, all checked first; other items as lines.
- `jobs`, `history` and `type` give records before `|>`.
- History saves each command's time, folder and exit status. Old history files
  load; an older dksh reading a new file shows the extra data as junk. A new
  history file is readable only by its owner.
- `help`: documentation of every builtin, function and language topic, in the
  shell. `help --json` for tools.
- `edit [FILE...]` opens `$VISUAL`, `$EDITOR` or Microsoft Edit.
- `test "name" { }` blocks, run by `dksh --test`, and `assert()`.
- **Breaking:** many functions moved into groups; using an old name is an error
  that gives the new one. A startup file that still uses one is skipped.

  | Old | New |
  |---|---|
  | `baseName`, `dirName`, `shortPath` | `path.base`, `path.dir`, `path.short` |
  | `jsonParse`, `jsonStringify` | `json.parse`, `json.stringify` |
  | `now`, `date`, `time(fn)` | `time.now`, `time.format`, `time.measure` |
  | `hostName`, `pid` | `sys.hostName`, `sys.pid` |
  | `byteLen`, `byteSlice` | `bytes.len`, `bytes.slice` |
  | `readPassword`, `expandPrompt` | `term.readPassword`, `term.expandPrompt` |

- **Breaking:** `time.now()` gives a `datetime`, not a float; `.unix` is the
  seconds.
- **Breaking:** a module shows only what it marks `pub`.
- New: a `datetime` type; `toml` and `json` with `parse`, `stringify`, `load`
  and `save`; `math`, with `hex`, `oct` and `bin`; `cli.parse`; `capture(cmd)`;
  `insert`, `remove`, `indexOf`, `chars`; `path.join`; `sys.user`,
  `sys.scriptDir`.
- `import "name"` finds `name.dksh` or `name/main.dksh`, also under
  `/usr/local/share/dksh/lib`.
- Producers: a function with `yield` returns a lazy sequence, read by `for` or
  the new `collect()`; `map` and `filter` on a sequence stay lazy.
- **Breaking:** `yield` is now a reserved word.
- `enum`, and `switch` as a statement and as a value; an enum switch without
  `else` must name every member.
- Loop labels: `outer: for`, `break :outer`, `continue :outer`.
- `defer`; unpacking `var [a, b] = list`.
- Bit operators `& | ^ ~ << >>` and their assignments; `x orelse y`.
- `int(text, base)`; `printf` has `%b`.
- Error classes `Error`, `CommandError`, `FileError` and your own subclasses;
  `error(obj)`; `catch (e: Type)`, several in a row.
- **Breaking:** a caught error is an object, not a map: `keys(e)`, `e["message"]`
  and `jsonStringify(e)` no longer work, and only a `CommandError` has
  `status`.
- `env.NAME = null` removes a variable; `NAME=value command` sets one for that
  command; `pipeStatus()` gives the status of each step of the last pipeline.
- **Breaking:** `enum`, `switch` and `defer` are reserved words.
- Fixed: very deep recursion could crash the shell before the call limit was
  reached; it is now an error.

## 0.1.0

- **Breaking:** strings are counted in characters, not bytes: `len`, `s[i]`,
  slices, `substr`, `printf` width and precision, regex match `start`/`end`,
  `jsonParse` error positions, error columns, and glob `?` and `[...]`. A byte
  that is not valid UTF-8 counts as one character.
- `byteLen(s)` and `byteSlice(s, start, length)` for byte counts and binary data.
- **Breaking:** an uncaught failed command now ends a script with that
  command's exit status (before: always 1). `command not found` exits 127.
- **Breaking:** `-x` lines are now `+ file:line function: command`.
- Errors show the call stack; `catch` gets it as `e.stack`.
- A failed command is shown expanded, as it ran.
- Errors and warnings are colored on a terminal (`NO_COLOR` turns it off), and
  control characters in them are escaped.
- Fixed: at the prompt, an unclosed `"` or `'` in an expression now waits for
  the rest instead of failing.
- `trap()` rejects a handler that cannot take the signal name.
- Fixed: imported files appeared as `././name` in errors.
- Value pipe `|>`: `x |> f(a)` calls `f(x, a)` in-process; `|` is unchanged.
- Rest parameters: `fn f(a, ...rest)`.
- Arrow functions: `x => x * 2`, `(a, b) => a + b`.
- Slices `x[a..b]`, `x[a..]`, `x[..b]` on arrays and strings, `for (i in a..b)`,
  and `substr(s, start, length)`.
- `command NAME` runs a built-in or program past a function of that name;
  `command -v` and `-V`.
- Relicensed from MIT to GPL-2.0-or-later (0.0.1 and 0.0.2 were released under MIT).
- Requires Zig 0.17.1.
- Regular expressions now come from regex-zig 0.8.0. Changes for scripts:
  - Now errors: a literal `{` (write `\{`), `a{,2}`, `a**`, `x{1}{2}`, a lone `[` inside a
    class, `[\w-z]`, and very large Unicode repeats.
  - Changed meaning, with no error: `&&`, `--` and `~~` inside a class combine
    sets; `\<` and `\>` are word boundaries.
  - Now accepted: `(?i)` and other inline flags, and `\p{..}` without `u`.
  - With `u`, POSIX classes such as `[[:digit:]]` are Unicode too, as documented.
  - Fixed: wrong `\b`, and wrong choices in repeats that can match nothing.
- `--version` no longer prints a Unicode version.

## 0.0.2

- Add `examples/`: ten runnable scripts covering variables, collections, classes,
  errors, regex, pipelines, JSON and `trap` cleanup.

## 0.0.1

First tagged release. Everything in [SPEC.md](SPEC.md) is implemented.

**Shell and language**
- Command mode and expression mode; pipelines, redirection, globbing, job control.
- Values and types, closures, classes with single inheritance, modules.
- `try` / `catch` / `finally`, `trap()`, `subshell { }`, `! cmd`, `status()`.
- Regex engine (Pike VM, linear time, Unicode 16.0), `printf`, JSON, string and file helpers.
- Errors with file, line, column and the source line.

**Interactive**
- Line editor, history, Ctrl-R, prefix search, tab completion, history suggestions and colors.
- `PS1` / `PS2` with bash escapes, `prompt()`, `precmd()`, `preexec()`.
- Login shell support: profiles in every mode, SIGHUP to jobs, `ulimit`, `umask`.

**Tooling**
- Options: `-c -l -i -n -x -e/+e --dump-ast --tree -v -h`.
- Scripts with a foreign `#!` line (bash, sh, python, `env X`) are handed to that interpreter.
- Man page (`docs/dksh.1`) and language guide (`docs/language.md`).

**Known limits**
- Little real-world use; written by an AI under human direction (see the README).
- The aarch64 build has been cross-compiled and checked as a static ELF, but not run.
- The garbage collector (`src/gc.zig`) is conservative and hand-written.
- POSIX shell syntax sent to `$SHELL -c` by other tools is not understood.
- No aliases, here-documents, `eval`, brace expansion or process substitution.
