# NAME

dksh - a Unix shell with a C-style scripting language

# SYNOPSIS

    dksh [options] [script [args...]]
    dksh [options] -c source [args...]
    dksh fmt [--indent=N] [--check | --diff] file...
    dksh fmt -

# DESCRIPTION

dksh is an interactive shell with pipelines, redirection, job control, tab
completion, history and a programmable prompt. It is also a scripting language
that reads like C instead of sh: declared variables, real types, braces,
functions, classes, regular expressions, and errors that stop the script
instead of being ignored.

It is one static binary with no runtime dependencies. It does not run sh or
bash syntax. A script whose first line names another interpreter (for example
`#!/usr/bin/bash`) is handed to that interpreter.

This page is the short reference. The language is in **dksh-language**(7), a
guide with common tasks is in **dksh-scripting**(7), startup files and the
prompt are in **dksh-config**(5). The full guides are `docs/language.md`,
`docs/advanced-scripting.md` and `docs/shell.md` in the source. Inside the
shell, `help NAME` explains one thing, `help categories` lists the groups of
the topic list (`help CATEGORY` shows one) and `help search WORD` finds it.

# FIRST STEPS

If you know a little bash: type commands as usual (`ls -l`, `cd /tmp`, `grep x file | sort`). What differs is the language around them. A variable is made with `var` and read with `$`, a block uses braces, and the text of a string is put into place with `${ }`:

    $ var name = "world"
    $ print("hello ${name}\n")
    hello world

Put the same lines in a file and run it:

    $ dksh hello.dksh a b

Inside a script the arguments are in the list `args` (`["a", "b"]`). Check a script without running it with `dksh -n hello.dksh`: no output and status 0 mean it is well formed. When something is unclear, type `help` (a full-screen guide), `help NAME` for one thing, or `help search WORD`. Code you wrote for bash will not run unchanged; the BUGS section lists what dksh leaves out on purpose.

# OPTIONS

Short options may be combined (`-nx`). A leading `+` turns an option off.
Options come before the script name; everything after it goes to the script in
the `args` list.

-c source
: Run the string as a program: the first word after `-c` that is not an option
  (`-c -- cmd`, `-c -e cmd`). Remaining arguments become `args`.

-s
: Read the program from standard input, all of it before it runs; the words
  after `-s` become `args`.

--profile-d-group-write
: With `-l`, let the login profile load `profile.d` files that any group can
  write (see **dksh-config**(5)).

-l
: Login shell: read the login profile first. Implied when argv[0] starts with
  a dash.

-i
: Interactive even if standard input is not a terminal.

-n
: Parse and resolve only. Reports errors and warnings. Runs nothing, also when
  the script comes from standard input. File names
  after the first are checked too (`dksh -n a.dksh b.dksh c.dksh`); the status
  is the worst of them (127 when a file cannot be read), so one call checks a
  whole directory: `dksh -n examples/*.dksh`.

-x
: Trace. Print each command to standard error as `+ file:line function: cmd`
  before it runs.

--trace=format
: Trace in another form than `-x`. `text` is `-x`. `calls` is `-x` plus a line
  when a function is called (`> file:line name(args)`) and when it returns
  (`< name returned value (time)`). `json` writes one JSON object a line, for
  programs: each command when it has finished (`file`, `line`, `function`,
  `command` as expanded, `env`, `kind`, `time`, `duration`, `status`), and each
  call and return of a function with its arguments and value. The trace goes to
  standard error, or to the file `DKSH_TRACE_FILE` names.

--coverage[=file]
: Run the script (with `--test`, its tests) and report which lines that start a
  statement ran, in the script and in the files it imports: a summary on
  standard error, or JSON in `file`. With `--test`, the lines that did not run are what
  the tests leave untested.

--profile[=file]
: Run the script and report the time spent: each function (calls, total time,
  self time without the functions it called) and each program it ran. A table
  on standard error, or JSON in `file`.

-e, +e
: Failed commands stop the script (the default) / do not.

--dump-ast
: Print the syntax tree instead of running.

--tree
: Like `--dump-ast`, drawn as an ASCII tree.

--flowchart[=format]
: Draw the control flow instead of running. format is `ascii` (the default),
  `svg` or `edges`.
  In the `ascii` picture `[ ]` is a step, `< >` a choice, `( )` a start or end,
  and `{ }` a boundary such as `try`. A `|` leads on to the next box; a line on
  the right is a jump to the `v<` where it arrives, and `^` marks one that goes
  back up. The `svg` picture also draws a line from every call to the start of
  the function it calls.

--function=name
: With `--flowchart`, draw only that function or `Class.method`.

--ratio=W:H
: With `--flowchart=svg`, lay the functions out in columns so the picture has
  this shape: `16:9`, `4:3`, `1:1`, a decimal such as `1.6:1`, or `slide`
  (16:9) or `paper` (A4 across). Without it the functions are in one column.

--columns=N
: With `--flowchart=svg`, put the functions in at most N columns instead.

--calls=on|off|numbers
: With `--flowchart=svg` or `edges`, show which function calls which: lines
  from each call to the start of the function called (on, the default), none
  (off), or lines numbered in the order a run first meets them (numbers).

--lsp
: Serve editors with the Language Server Protocol on standard input and
  output (JSON-RPC with `Content-Length` framing; no other option or file is
  allowed). Nothing in a document is run; the files it imports are only parsed.
  It gives diagnostics (the errors and warnings of `-n`, up to 20 syntax errors,
  and checks of imports and of the number of arguments of calls), hover,
  definition, references, highlights, document symbols, completion, signature
  help (for functions, `alias.function(` and methods), formatting and quick
  fixes. A file with a syntax error is repaired in memory so that these keep
  working after the error. At most 1024 documents of at most 4 MiB each are
  followed; beyond that the user gets a warning, once on screen and in the
  document's diagnostics. A request before `initialize` gets error -32002; a
  second `initialize` or a request after `shutdown` gets -32600. Exit status
  0 after `shutdown` and `exit`, 1 when the input ends or `exit` comes without
  `shutdown`. See the Editors section of the guide (`docs/shell.md`).

  The quick fixes rewrite names dksh does not have: `$?` to `status`, `filter`
  to `where`, `contains` to the operator `in`, and `substr` to a slice.
  Formatting is that of `dksh fmt`. An unclosed bracket is reported where it
  opens. If the server does not start, check that `dksh` is on the editor's
  `PATH`, which can differ from your shell's; the editor's language server log
  shows the reason. `dksh --lsp` run by hand waits silently for input (Ctrl-D
  ends it). Setup files are in `editors/` in the source.

--test
: Run the script's `test` blocks. Exit 1 if any failed. A test that calls
  `testing.skip` is reported as skipped, which is not a failure.

--filter=text
: With `--test`, run only the tests whose name holds *text*.

--times
: With `--test`, add the time each test took to its line.

--memory
: With `--test`, add the change in live memory of each test to its line.

--gc-stress=n
: With `--test`, collect garbage every *n* allocations while the tests run.

--debug
: Run the script, or the `-c` string, under the debugger.

--ex command
: With `--debug` or `--postmortem`, a debugger command to run; repeat the option
  for more. No terminal is needed: the debugger talks on standard error. The
  commands are used one at a time over all the stops, and when they run out
  while the script is stopped the script ends as `q` ends it (status 1).

--json
: With `--debug` or `--postmortem`, the debugger writes one JSON object on each
  line: `start`, `stop`, `frame`, `backtrace`, `locals`, `value`, `breakpoint`,
  `watchpoint`, `breakpoints`, `trace`, `output`, `note`, `prompt` and `exit`
  events, for programs to read. With `--test`, the results as one JSON
  document: `{tests: [{name, status, seconds, error?, reason?}], passed,
  failed, skipped}`; the tests' own output then goes to standard error.

--dap
: Speak the Debug Adapter Protocol on standard input and output, so that an
  editor can set breakpoints, step, and look at the calls and variables of a
  script. It takes no script: the editor's launch request names it, with its
  arguments, directory and environment. The script runs in its own folder
  unless the request gives `cwd`; `args` must be a list and `stopOnEntry` a
  boolean, or the launch is refused. The script's standard input is empty
  (`input()` gives null, `$(cat)` an empty string: use the editor's Run command
  for a script that reads input) and its output reaches the editor as output
  events. `disconnect`, `terminate`, the editor closing standard input and
  SIGTERM, SIGINT or SIGHUP end the script's programs (SIGTERM, then SIGKILL),
  even while it waits in `sleep` or a program; `pause` there is answered and
  takes effect at the next statement. Hit-count breakpoints are not supported,
  and a breakpoint may be shown as verified before its file is loaded; a later
  `breakpoint` event corrects it. A `$( )`, a pipeline
  step, a `subshell` or a `&` job that reaches a breakpoint or a step gets a
  debug session of its own when the editor can start sessions
  (`supportsStartDebuggingRequest`); the launch setting `"followChildren":
  false` turns that off, and the child then runs on without stopping. See
  `editors/README.md` and the debugger section of `docs/shell.md`.
  It starts a script; it cannot attach to one that is already running.

--dump-on-error=file
: When an error that nothing catches ends the script, write the error, the
  calls with their variables and the source files to file as JSON.

--postmortem file
: Look at a crash dump with the debugger's commands (`bt`, `frame`, `up`,
  `down`, `p`, `info locals`, `list`). Nothing runs.
  `--ex` and `--json` work as with `--debug`. `step`, `next`, `finish`, `shell`
  and changing a variable are refused, a function held in a variable comes back
  as its text, and `c` or `q` leaves. The dump holds the values of variables, so
  it may hold secrets.

--explain code [--no-color]
: Explain an error code such as E0001: the cause, a failing example and the
  fixed one. The code in it is colored like the prompt when the output is a
  terminal; `--no-color`, a non-empty `NO_COLOR`, `TERM=dumb` and a pipe turn
  that off.

--welcome
: Print the welcome a new user gets: how `|>` and `|` work together, and how
  to turn a program's records off and on.

-v, --version
: Print the version.

-h, --help
: Print usage.

--
: End of options.

# FORMATTING SCRIPTS

`dksh fmt` rewrites scripts in the dksh style: one tab per level (`--indent=N` writes N spaces
instead, 1 to 8), the opening brace on the line of what opens it, one space around binary operators,
no trailing space, at most one blank line in a row. It changes layout only.
Commands (their words, pipes, redirections, quoting and spacing), strings and
comments are left as written, and so are your line breaks.

fmt file...
: Rewrite each file in place. Prints nothing.

fmt -
: Read standard input and write the result to standard output.

--indent=N
: With `fmt`, indent with N spaces per level (1 to 8) instead of one tab. Without it `fmt` reads the file's `.editorconfig` (`indent_style`, `indent_size`, `tab_width`).

--check
: With `fmt`, change nothing; print the name of each file that would change and
  exit 1 if there is one.

--diff
: With `fmt`, change nothing; print what would change as a unified diff.

Status 2 is a syntax error (reported as `-n` reports it; the file is not
changed) or a file that cannot be read or written. Status 3 means the result
would not have the same meaning, which is a bug in `dksh fmt`; the file is not
changed. A script named `fmt` is run as `dksh ./fmt`. The style is described in
`docs/style.md`; **dksh --lsp** also formats a document.

# BUILTIN COMMANDS

These run inside the shell because they change its state. The first word of a
command is looked up as a function of yours, then a builtin, then a program in
`PATH` (or the path given, if it contains a slash).

Every builtin takes `--help` (and a lone `-h` where `-h` is not an option): it
prints what `help NAME` prints and runs nothing. An option a builtin does not
have gives `NAME: -x: invalid option`, its usage line and a hint, with status 2;
the wrong number of operands is reported the same way. `--` ends the options of
a builtin that takes operands.

echo [-neE] [word...]
: Write the words with one space between them and a newline. `-n` leaves out
  the newline; `-e` reads backslash escapes in the words (`\n \t \e \xHH
  \uHHHH \0NNN`, and `\c` to stop); `-E` (the default) does not. Quoting is done
  before echo sees the words. `print(...)` is the dksh way for values.

cd [-L|-P [-e]] [dir]
: Change directory. No argument means `$HOME`; `-` means the previous
  directory. Sets `env.PWD` and `env.OLDPWD`. `-L` (the default) keeps symbolic
  links in the name; `-P` resolves them first (with `-e`, it fails when the real
  directory cannot be read). `$CDPATH` is searched for a relative name.
  The last of `-L` and `-P` wins. After `cd link` (with `-L`), `cwd()` and the
  prompt say `link`, and `cd ..` goes back to where the link is; with `-P`,
  `cd ..` goes to the real parent. `--` ends the options, for a name that starts
  with a dash (`cd -- -name`, or `cd ./-name`). A missing folder, or a file, is
  an error that offers a similar name if there is one.

  `CDPATH` is a list of directories separated by colons. A name that does not
  start with `/`, `./` or `../` (and is not `.` or `..`) is looked up in each of
  them; an empty entry is the current folder. `cd` prints the folder when
  `CDPATH` is what found it.

pwd [-L|-P]
: Print the working directory: links kept (the default) or resolved.
  It takes nothing but `-L` or `-P`. In a script, `cwd()` gives the same text as a
  value.

exit [n]
: Exit with status n (default: the last status). Background jobs keep running.

set -e, set +e, set -x, set +x, set -h, set +h
: Stop at a failed command (the default) or go on; trace commands to standard
  error, or stop; remember where programs were found on `PATH` (the default,
  `-h`) or look every time (`+h`). It holds for the whole shell from that point.
  `error()` and mistakes in the code still stop a script after `set +e`. `set`
  does not make variables; use `var x = 5`.

source file
: Run a file in the current global scope; also written `. file`.

jobs [-lp], fg [%n], bg [%n], wait [-n | %n | pid], disown [%n]
: Job control. `jobs -l` adds process ids and `-p` prints only them; `wait -n`
  waits for one job to end (127 when there is none). Ctrl-Z stops the
  foreground job. When it ran inside a loop, a function or a list of commands
  (`f()`, `a; b`), the whole line stops with it and is listed as one job;
  `fg` goes on where it stopped, `kill %n` ends it as Ctrl-C would (its `defer`
  blocks run), and `bg` refuses it with an error, because the rest of the line
  would wait for the program. The same holds for a `|>` chain whose source or
  program is an external command (`sleep 60 |> count`): the programs stop and
  the statement waits with them as one job. Ctrl-C ends the whole chain
  (status 130), and no program that was still to start is started. A stage
  that is only dksh (`seq 1 3 |> each(f)`) has no process to stop, so Ctrl-Z does
  nothing to it. See the job control section of `docs/shell.md`.

  `wait` with no argument is 0 however the jobs ended, and `wait %n` and
  `wait -n` give the job's status, so a failed job stops a script unless you
  write `status(wait %1)`. `wait pid` takes a process id as `jobs -p` prints it
  (127 when it is no job of this shell), and `%+` names the newest job. A
  finished job is reported as `Done`, `Exit n`, or the signal that ended it.
  In a script or `-c` string, background jobs ignore INT and QUIT. `bg` and `disown` with no job, or a job number that
  does not exist, are errors.

kill [-s sig | -sig] pid|%n..., kill -l [n]
: Send a signal, TERM unless given, to processes or jobs (`%%` is the current
  one). `-0` only asks whether the process is there, and `-l` names signals.

exec cmd [arg...]
: Replace the shell with cmd.

history [-n] [-c] [--pick] [range] [word...]
: Print the command history, or the lines holding every word. A range is N (the
  last N), `A..B`, `A..` or `..B`, with the numbers the list shows; `-n` drops
  the numbers; `-c` forgets the history this shell holds (the file stays);
  `--pick`, or Alt-R at the prompt, opens a full-screen list with search as you
  type. Each command is saved with its time, folder and exit status.

  Words may match in any order, and a word in lower case also matches capital
  letters. Put `--` before a word that starts with a dash. A script has no typed
  commands, so `history` prints nothing there. `-c` forgets only this shell's
  copy; a new shell reads the saved file again.

  In the `--pick` list, Ctrl-D keeps only the commands run in this folder,
  Ctrl-O only those that succeeded, and Enter puts the command on the prompt
  without running it. In the list Ctrl-R opens at the prompt, Enter runs the
  line, Tab puts it on the prompt to edit, Ctrl-D is this folder, Ctrl-S this
  session, Ctrl-O only successes, and Esc cancels.

hash [-r | -d name... | name...]
: Show the programs whose place on `PATH` is remembered, with how often each
  ran; `-r` forgets all, a name looks it up now, `-d` forgets one. `set +h`
  turns it off.
  `hash NAME` fails when there is no such program, and `hash -d NAME` when it
  was not remembered.

which [-a] name...
: Say where a name comes from: a function, a builtin or a program (`-a` lists
  every match). Status 0 only when every name was found.

command name args... | command -v|-V name
: Run the builtin or program name, skipping functions. `-v` prints what would
  run and fails if nothing would; `-V` describes it.

status | status() | status(command)
: The status of the last command; with a command, run it and give its status
  without raising an error.

umask [-S] [mode]
: Show or set the file creation mask (octal); `-S` shows it as `u=rwx,g=rx,o=rx`.
  A new mask is given in octal only (`u=rwx` is not accepted). It applies to the
  programs the shell starts too.

ulimit [-HS] [-a] [-cdflmnstuv] [n|unlimited]
: Show or set resource limits. With neither `-H` nor `-S` both the soft and hard
  limit are set.

  The letters and their units: `-c` core dump size (blocks of 512 bytes), `-d`
  data (kB), `-f` size of a file written (blocks of 512 bytes; the default),
  `-l` locked memory (kB), `-m` resident memory (kB), `-n` open files, `-s`
  stack (kB), `-t` CPU seconds, `-u` processes, `-v` virtual memory (kB).
  `unlimited` removes a limit and `-a` lists all. The soft limit (`-S`) is the
  one enforced, the hard limit (`-H`) its ceiling; showing gives the soft one
  unless `-H` is given. Only root can raise a hard limit, and asking for more
  than is allowed is an error.

help [--text] [--no-color | --json] [name... | category | categories | search word...]
: Show the documentation of builtins, functions, methods and language topics.
  On a terminal that can place the cursor it opens a full screen; otherwise, with
  `--text`, in a pipe and in a script it prints text. `help` lists everything
  under a heading for each category; `help categories` lists the categories and
  `help files-and-paths` shows one. `--json` prints every entry as JSON lines.
  `help E0004` explains an error code and `help myFunction` shows the comment
  written above a function of yours. In the full screen the arrows choose, Enter
  reads, `/` searches, and `q` or Esc quits.

# COMING FROM FISH

Like fish, dksh never splits a variable on spaces, and has syntax highlighting
and suggestions from history built in. The habits:

| fish | dksh |
|---|---|
| `set x 5` | `var x = 5` |
| `set -x X 1` | `env.X = "1"` |
| `set -e X` | `env.X = null` |
| `set x (cmd)` | `var x = $(cmd)` |
| `$argv` | `args` |
| `$status` | `status` |
| `function f; ...; end` | `fn f(a) { ... }` |
| `alias ll 'ls -l'` | `fn ll(...rest) { ls -l @rest }` |
| `abbr -a gco 'git checkout'` | `fn gco(...rest) { git checkout @rest }` |
| `if test -f x; ...; end` | `if (isFile("x")) { ... }` |
| `cmd1; and cmd2` | `cmd1 && cmd2` |
| `cmd1; or cmd2` | `cmd1 \|\| cmd2` |
| `for i in (seq 3)` | `for (i in 1..4) { ... }` (the end is not included) |
| `string upper $s` | `text.upper(s)` |
| `string split , $s` | `text.split(s, ",")` |
| `string match -r '^a' $s` | `s =~ '^a'` |
| `math 1 + 2` | `1 + 2`, in an expression |
| `$PATH` (a list) | `env.PATH` is one string: `text.split(env.PATH, ":")` |
| `set -U` (universal variables) | none: put the setting in `dkshrc.dksh`, or in `dksh config` |
| `fish_prompt` | `fn prompt()` |

The syntax is not fish's: an expression is in parentheses and blocks use braces, not `end`.

At the prompt `ls`, `df` and other programs with a description file print a
table. `command ls` gives the program's own text. To turn tables off, run
`dksh config set tables off`, or write `env.DKSH_TABLES = "off"`.

For bash and Python see **dksh-scripting**(7), for zsh **dksh-config**(5).

# EXIT STATUS

| Status | Meaning |
|---|---|
| 0 | Success. |
| 1 | A runtime error other than a failed command. |
| 2 | A syntax or name error, a bad option, or a non-dksh script given to `-n`. |
| 126, 127 | A file could not be executed; a command or script interpreter was not found. |
| 130 | Ended by Ctrl-C. |

`exit(n)` ends a script with status `n`. An uncaught failed command ends it
with that command's status. A command killed by a signal has status 128 plus
the signal number.

# ENVIRONMENT

The variables the shell itself reads or sets (inside the shell, `help
environment` lists them from the same table):

HOME, PATH, PWD, OLDPWD, USER, TZ, CDPATH
: Used as usual. `cd` sets PWD and OLDPWD; CDPATH is searched by `cd`; TZ is the
  time zone of local times.

XDG_CONFIG_HOME, XDG_STATE_HOME, XDG_DATA_HOME, XDG_DATA_DIRS
: Locations of the files below.

PS1, PS2, PROMPT_DIRTRIM
: The prompt templates. See **dksh-config**(5).

NO_COLOR, TERM, COLORTERM
: Colors are off if NO_COLOR is set and not empty, or TERM is `dumb`.
  COLORTERM `truecolor` or `24bit` says the terminal has 24-bit color.

COLUMNS, LINES
: The size, when there is no terminal to ask.

LANG, LC_ALL, LC_CTYPE
: Whether the terminal speaks UTF-8, for the width of characters.

TERMINFO, TERMINFO_DIRS, TMUX
: Where terminfo entries are; set inside tmux, so pictures pass through it.

DKSH_COLORS
: Colors of the prompt line and messages. See **dksh-config**(5).

DKSH_PROFILE_D_GROUP_WRITE
: `1`: the login profile loads `profile.d` files and directories that any group
  can write, not only group root. See **dksh-config**(5).

DKSH_SYSCONFDIR
: The directory of the system startup files, instead of `/etc/dksh`.

DKSH_TRACE_FILE
: Where `-x` and `--trace` write, instead of standard error. Lines are appended.

DKSH_TERM_LEVEL
: `graphics`, `screen` or `text`: do no more than that with the terminal.

DKSH_ERROR_STYLE
: `full`: a failed command at the prompt prints the full report with the source
  box. The default is one line.

DKSH_TABLES
: `off`: a program with a description file prints its own text, not a table.

DKSH_COMPLETE_HELP
: `off`: Tab never runs a program's `--help` to complete its options.

DKSH_FFI
: The path of the `dksh-ffi` helper (the `ffi` group), when it is not beside `dksh`.

DKSH_HISTORY_WARNING, DKSH_JOB_WARNING
: `off`: no one-time warning when the history file cannot be written, or when
  the system refuses `setpgid` and job control is limited.

DKSH_LOG_LEVEL
: `debug`, `info`, `warn`, `error` or `off`: the level of a script's `log` lines
  until it sets another (default `info`).

DKSH_GC_STRESS, DKSH_FMT_UNCHECKED
: For testing: run the garbage collector every N allocations; make `dksh fmt`
  skip its own check of the result.

DKSH_UPDATE
: For testing: when not empty, `testing.snapshot` replaces a snapshot whose
  text differs, instead of failing.

EDITOR, LESS
: Set by the startup files that come with dksh (`vi`, and `-R` so that `less`
  shows colors), and only when they are not set already.

# ERRORS

An error stops a script and shows the file, line, column and source line, then
the calls that led there. At the prompt a failure never ends the shell; with
`set -e` at the prompt a failed command is reported in one line, such as
`status 1: cat nosuchfile`, with what the status usually means for 126, 127,
130, 134, 137, 139, 141 and 143. Scripts, `-c` strings and sourced files keep
the full report, and `DKSH_ERROR_STYLE=full` gives it at the prompt too.

Common mistakes carry a code, shown as `error[E0004]`: `dksh --explain E0004`
(or `help E0004`) gives the cause and a failing example with the fix. Codes run
from E0001 to E0127. E0001 to E0023, E0126 and E0127 are mistakes in the code or
the files it uses; E0101 to E0125 are habits from other shells. A code never
changes its meaning.

# FILES

/etc/dksh/profile.dksh, $XDG_CONFIG_HOME/dksh/profile.dksh
: Login startup files.

/etc/dksh/dkshrc.dksh, $XDG_CONFIG_HOME/dksh/dkshrc.dksh
: Interactive startup files. The user's file is read after the system's.

/etc/dksh/dkshrc.d/*.dksh
: Run in name order by `/etc/dksh/dkshrc.dksh`, before the user's own file.

$XDG_STATE_HOME/dksh/history
: Command history (default `~/.local/state/dksh/history`).

$XDG_DATA_HOME/dksh/lib, /usr/local/share/dksh/lib, /usr/share/dksh/lib
: Module search path for bare import names.

$XDG_DATA_HOME/structured, $XDG_DATA_DIRS/structured
: Description files for the value pipe. See **dksh-descriptions**(5).

# EXAMPLES

Run a script and give it arguments (the script prints `arg: a`, `arg: b`; `args` is `["a", "b"]`):

    dksh script.dksh a b

Run one line of dksh and print the result:

    $ dksh -c 'print("${1 + 2}\n")'
    3

Check a script without running it. Nothing is printed when it is fine (status 0). A mistake is shown with its place, and the status is 2:

    $ dksh -n deploy.dksh
    $ printf 'if (true {\n' > bad.dksh; dksh -n bad.dksh
    error: expected ')'
     --> bad.dksh:1:10
      |
    1 | if (true {
      |          ^

Record what a script ran. `-x` prints each command, with its file and line, to standard error before it runs; function calls are shown by `--trace=calls`:

    $ dksh -x -c 'echo hi'
    + -c:1: echo hi
    hi

Explain an error code from a message (`error[E0003]`):

    dksh --explain E0003

Format a script in place, or only list the files that would change:

    dksh fmt deploy.dksh
    dksh fmt --check src/*.dksh

# TROUBLESHOOTING

`error[E0003]: `x` is not declared; use `var x = 5``
: You wrote `x=5` as in bash. Declare it: `var x = 5`. Other bash habits have codes E0101 to E0125; `dksh --explain CODE` shows the dksh way.

`error: expected '('` after `for x in 1 2; do ...`
: dksh has no `do ... done`. Write `for (x in [1, 2]) { ... }`.

`error: command failed with status 1: cat nosuchfile`
: A program failed and a script stops at a failed command (the default). The program's own message is printed just above. Put `set +e` before the command, or run it as `status(cat nosuchfile)` to get the status and go on.

`error[E0004]: command not found: NAME`
: The first word is not a function, a builtin or a program in `PATH`. Check the spelling; `which NAME` says where a name comes from; `echo $PATH` shows where programs are looked for. For a program in the current folder write `./NAME`.

A script ends with status 2
: A syntax error. Run `dksh -n script.dksh` to see the line and column.

A script from bash does nothing useful
: dksh does not read sh or bash syntax. A script whose first line is `#!/usr/bin/bash` is handed to bash; one without it is read as dksh and fails with a syntax error.

# SEE ALSO

**dksh-language**(7), **dksh-scripting**(7), **dksh-config**(5),
**dksh-terminal**(7), **dksh-descriptions**(5), **dksh-modules**(7), `docs/README.md` in the source.

# BUGS

This project was written by an AI under human direction and has had little
real-world use. Expect bugs, in particular in the garbage collector and the
line editor. There are no aliases, here-documents, eval, brace expansion or
process substitution.
