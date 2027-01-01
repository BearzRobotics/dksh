# The dksh shell

This guide is about using dksh: starting it, typing at the prompt, finding
help, running jobs, fixing mistakes, and setting it up as your login shell.

- [The language](language.md) is the reference for what you write.
- [Advanced scripting](advanced-scripting.md) is a guide to larger scripts.
- [The documents](README.md) lists everything else.

The examples in this guide run when the tests run, so what they print is what
dksh printed. Examples that need a terminal, root or a network are marked in
the source and listed by `tests/docs.py`.

## Contents

- [Start here: your first ten minutes](#start-here-your-first-ten-minutes)
- [Starting dksh](#starting-dksh)
- [Startup files](#startup-files)
- [Moving around](#moving-around)
- [The prompt](#the-prompt)
- [Editing keys](#editing-keys)
- [Colors](#colors)
- [History](#history)
- [Tab completion](#tab-completion)
- [Remembering where programs are](#remembering-where-programs-are)
- [Job control and signals](#job-control-and-signals)
- [Structured data at the prompt](#structured-data-at-the-prompt)
- [Help, errors and hints](#help-errors-and-hints)
- [Testing and debugging](#testing-and-debugging)
- [Formatting scripts](#formatting-scripts)
- [Editors](#editors)
- [Terminals, levels and pictures](#terminals-levels-and-pictures)
- [Environment variables](#environment-variables)
- [Exit statuses](#exit-statuses)
- [Running as init](#running-as-init)
- [Using dksh as your login shell](#using-dksh-as-your-login-shell)
- [Coming from bash](#coming-from-bash)
- [Coming from zsh](#coming-from-zsh)
- [Coming from fish](#coming-from-fish)
- [Coming from nushell or PowerShell](#coming-from-nushell-or-powershell)
- [Coming from Python](#coming-from-python)
- [Troubleshooting](#troubleshooting)

## Start here: your first ten minutes

*In short: type `dksh`, use it like any shell, and learn the four things that
differ from bash. Everything else in this guide is a reference you can come
back to.*

A *shell* is the program that reads what you type and runs it. A *script* is a
file holding the same kind of lines, so that you can run them again. dksh is
both a shell and a language for scripts. bash is the shell most Linux systems
use; where this guide compares, you can skip the comparison if you never used
it.

If you know a little bash, most of what you type works as you expect:

- **pipes** (`ls | wc -l`): one program's output becomes the next one's input;
- **redirection** (`ls > list.txt`): the output goes into a file;
- `cd` to change folders;
- **globs** (`*.txt`): a pattern that stands for every matching file name;
- `&&` (`mkdir new && cd new`): run the second only if the first worked;
- Ctrl-C to stop what is running.

Start it:

```
$ dksh
u@host ~ > echo hello
hello
u@host ~ > ls | wc -l
12
u@host ~ > exit
```

`exit` or Ctrl-D on an empty line leaves. The prompt shows your user, host and
folder; [The prompt](#the-prompt) changes it.

**The four differences you will meet first.**

1. **Variables are declared.** `var n = 3` makes one; `n = 4` changes it; using
   a name that was never declared is an error, not an empty string. Print with
   `echo $n` or `print("n is ${n}\n")`.
2. **Environment variables are `env.NAME`.** Write `env.EDITOR = "vi"`, not
   `export EDITOR=vi`. A variable is never split on spaces behind your back.
3. **A failing command is an error.** In a script, the first command that
   fails stops it and tells you the line. At the prompt only that command
   fails and you carry on.
4. **Blocks use braces.** The lines that belong to an `if` or a `for` go
   between `{` and `}`. There is no `then` and no `fi`:

   ```dksh
   var n = 5
   if (n > 3) {
   	print("big\n")
   }
   for (file in glob("*.txt")) {
   	print("${file}\n")
   }
   ```

What a mistake looks like. Typing a bash habit gets you the fix, not a riddle:

```
u@host ~ > export PATH=/x
error[E0109]: command not found: export
 --> <stdin>:1:1
  |
1 | export PATH=/x
  | ^^^^^^
help: write `env.PATH = "/x"`
more: dksh --explain E0109
```

**Where to go next, in order.**

| You want to | Read |
|---|---|
| change the prompt or the colors | [The prompt](#the-prompt), [Colors](#colors) |
| set `PATH`, make helper functions, keep settings | [Startup files](#startup-files) |
| find an old command | [History](#history) (Ctrl-R) |
| type less | [Tab completion](#tab-completion) |
| run things in the background, stop them | [Job control and signals](#job-control-and-signals) |
| filter `ls`, `df` and other output as data | [Structured data at the prompt](#structured-data-at-the-prompt) |
| look something up inside dksh | type `help`, or `help NAME` ([Help, errors and hints](#help-errors-and-hints)) |
| write scripts | [The language](language.md) |
| use dksh as your login shell | [login shell](#using-dksh-as-your-login-shell) (try it on a throwaway user first) |
| port your bash habits | [Coming from bash](#coming-from-bash) |

If something does not work, see [Troubleshooting](#troubleshooting).

## Starting dksh

There are three ways to start dksh. The words after a script or a string are its
*arguments*: what you hand to it. It reads them from the list called `args`.

| You type | What it does |
|---|---|
| `dksh` | start the *interactive shell*: you type, it answers (when standard input, the keyboard, is a terminal) |
| `dksh script.dksh a b` | run the file `script.dksh`; `args` is `["a", "b"]` |
| `dksh -c 'print("hi")' a b` | run the text between the quotes; `args` is `["a", "b"]` |

An *option* is a word that starts with a dash and changes how dksh behaves. It
goes before the script name. Words after the script name belong to the script.
These are the ones you are likely to want first:

```sh
dksh -c 'print("sum: ${1 + 2}\n")'        # run one line; prints sum: 3
dksh -c 'print("${args}\n")' one two      # prints ["one", "two"]
dksh -n deploy.dksh                       # check the script, run nothing
dksh -x deploy.dksh                       # show each command as it runs
```

- **`-c`** runs a line of dksh without making a file.
- **`-n`** finds mistakes before they can do harm. No output means it found
  nothing wrong.
- **`-x`** helps when a script does something you did not expect. The list goes
  to *standard error*, the stream for messages, so
  `dksh -x deploy.dksh 2> trace.log` keeps it in a file.

Every option, by what it is for. You do not need to learn them.

**How it runs**

| Option | Meaning |
|---|---|
| `-c source` | run the string: the first word after `-c` that is not an option (`-c -- cmd`, `-c -e cmd`) |
| `-s` | read the script from standard input (all of it, before it runs); the words after it are `args` |
| `-i` | interactive even if standard input is not a terminal |
| `-l` | *login shell*, the kind you get when you log in: read `profile.dksh` first (also when the name dksh was started under, `argv[0]`, starts with `-`) |
| `--profile-d-group-write` | with `-l`: let the profile load `profile.d` files that any group can write (see "profile.d") |
| `-e` / `+e` | a command that fails stops the script (this is the default) / does not stop it |
| `--` | end of options: what follows is not an option even if it starts with a dash |

**Checking and watching a script**

| Option | Meaning |
|---|---|
| `-n` | parse and resolve only: read the script, look up its names, report errors and warnings (including a variable that hides another), run nothing; further file names after the script are checked too, and the worst status is the answer |
| `-x` | trace: print each command to standard error as `+ file:line function: cmd arg ...` before it runs, with variables filled in and quotes showing where each word begins and ends |
| `--trace=FORMAT` | `text` (as `-x`), `calls` (`-x` and a line for each function call and return) or `json` (one object a line, for programs); see [Tracing, coverage and profiling](#tracing-coverage-and-profiling) |
| `--coverage[=FILE]` | run, then report the lines that ran: a summary, or JSON in `FILE` |
| `--profile[=FILE]` | run, then report the time per function and program: a table, or JSON in `FILE` |

**Tests** (see [Testing a script](#testing-a-script))

| Option | Meaning |
|---|---|
| `--test` | run the script's `test` blocks |
| `--filter=TEXT` | with `--test`: only the tests whose name holds `TEXT` |
| `--times` | with `--test`: the time each test took |
| `--memory` | with `--test`: the change in the memory each test uses |
| `--gc-stress=N` | with `--test`: free unused memory ("collect garbage") every `N` allocations while the tests run; for finding faults in dksh itself |

**Finding bugs** (see [The debugger](#the-debugger))

| Option | Meaning |
|---|---|
| `--debug` | run under the debugger, which stops the script so you can look at it |
| `--ex COMMAND` | with `--debug` or `--postmortem`: a debugger command to run; repeat it for more. No terminal is needed |
| `--json` | with `--debug` or `--postmortem`: the debugger writes one JSON object a line (see [Debugging without a terminal](#debugging-without-a-terminal)); with `--test`: the results as one JSON document |
| `--dap` | speak the Debug Adapter Protocol on standard input and output, for editors; the editor's launch request names the script (see [Debugging from an editor](#debugging-from-an-editor-dap)) |
| `--dump-on-error=FILE` | when an error ends the script, write the error, the calls and their variables to `FILE` (see [Crash dumps](#crash-dumps)) |
| `--postmortem FILE` | look at such a crash dump with the debugger's commands; nothing runs |

**Looking at a script without running it**

| Option | Meaning |
|---|---|
| `--flowchart[=svg]` | draw the control flow, the order things can happen in (see [Flowcharts](#flowcharts)); `--function=NAME` for one function; with `svg`, `--ratio=W:H`, `--columns=N` and `--calls=on\|off\|numbers` |
| `--tree` | draw how dksh read the script, as an ASCII tree (`\|--`, `` `-- ``), with `[line:col]` on statements |
| `--dump-ast` | the same, written compactly as S-expressions (nested parentheses) with `line:col` |

**Help and the rest**

| Option | Meaning |
|---|---|
| `-h`, `--help` | print usage |
| `-v`, `--version` | print the version |
| `--explain CODE` | explain an error code such as `E0001` |
| `--welcome` | print the welcome a new user gets: where to start reading, then `\|>` and `\|`, and records on or off |
| `--lsp` | help an editor while you write (see [Editors](#editors)) |
| `fmt [--indent=N] [--check \| --diff] FILE...` | not an option but a command of `dksh`: tidy the layout of scripts (see [Formatting](#formatting-scripts)) |

Short options combine: `-nx` is `-n` and `-x`, `-xc 'echo hi'` is `-x` and `-c`.
A leading `+` turns an option off, as in `+e`.

### Running a string

`dksh -c 'string' [args...]` runs the string as a program, once, and then ends.
You may type it yourself, but mostly other programs do it when they need "a
shell to run this command": `ssh host cmd` (run a command on another machine),
`su -c` (as another user), `cron` (at a set time), or an editor.

```sh
dksh -c 'print("${args}\n")' a b      # prints ["a", "b"]
```

What to expect:

- **Checked first.** The whole string is read and its names are looked up before
  anything runs. A syntax or name error runs nothing and gives status `2`. (A
  command's *status* is the number it ends with: `0` means it worked.)
- **No startup files.** `dkshrc.dksh` is for interactive shells, and
  `profile.dksh` (with `profile.d`) is read only with `-l`
  (`dksh -l -c 'cmd'`; a login shell started by `ssh host cmd` is one).
- **Not interactive.** No prompt, no history, no job control, no tables chosen
  for the terminal, no `PS1`. A command started in the background with `&` is
  not waited for when the string ends.
- **Arguments** are the words after the string, in `args`.
- **Input and output** are the caller's: the string reads what the caller sends
  and writes where the caller points.
- **Failures** are as in a script: a failed command stops the string with a
  report (`error: command failed with status N`, with its place) unless `+e`;
  `exit(n)` ends it with status `n`.
- **Traps** (`EXIT` and signal traps, code set to run at the end or when a signal
  arrives) work as in a script.

The status is that of the last command, or of the one that stopped the string:

| Status | When |
|---|---|
| the command's own | usually |
| 128 plus the signal number | a program was killed by a signal (143 for TERM) |
| `2` | a syntax error, or nothing after `-c` |
| `127` | a program was not found |
| `126` | a program cannot be run |
| `0` | an empty string |

**One program becomes the program.** When the string is only one external program with its arguments
(redirections and `VAR=value` before it are fine), dksh does not wait for it: it *becomes* the program, as
`bash -c` does. The process the caller started is then the program itself, so a Ctrl-C or a `kill` reaches it,
its exit status is the caller's, and no wrapper shell is left in the process tree. The status table above
holds either way; what differs is that a failing lone program has no dksh report, since dksh is gone: its own
message is all there is (`dksh -c 'ls /nosuch'` shows only `ls`'s message). A program that cannot be found or
run is still reported by dksh, with status 127 or 126.

dksh stays the parent, and reports as in [Statuses](#statuses), when it has more to do: a second statement,
`&&`, `||`, a pipeline, a background `&`, a builtin or a function, a `trap`, or an open `pty`; with `--check`,
`--test`, `--debug` or a trace run it never replaces itself.

**Exit status of dksh itself:** `0` success, the status of a command whose
failure ended the script, `1` any other runtime error, `2` a syntax or name
error or a bad option, `127` script or command not found. `exit(n)` or `exit n`
ends a script with status `n`.

### Shebang

You can run a script like any program, without typing `dksh` first. Two things
are needed. First, its first line says which program reads it. That line starts
with `#!` and is often called the *shebang*. Put this in `deploy.dksh`:

```sh
#!/usr/bin/dksh
print("hello from", args)
```

Second, mark the file as runnable ("executable"), once:

```sh
chmod +x deploy.dksh
```

Then run it. The `./` means "in this folder":

```sh
./deploy.dksh staging          # args is ["staging"]
```

The system (the *kernel*) reads the `#!` line and starts dksh. To dksh the line
is an ordinary comment.

- `#!/usr/bin/env dksh` also works if `dksh` is on `PATH`.
- Options may follow on the same line, e.g. `#!/usr/bin/dksh -x` to trace the
  script (Linux passes everything after the interpreter as a single argument,
  so use at most one option group such as `-xe`).
- The line is only special as line 1; later `#!` lines are plain comments.

**Scripts for other interpreters.** dksh never tries to run `sh` or bash
syntax. If a file's `#!` line names something other than dksh, then
`dksh file` hands the file to that interpreter (like the kernel would), with
the same arguments, instead of trying to parse it:

```sh
$ cat backup.sh
#!/usr/bin/bash
files=(a b c); echo "${#files[@]} files"
$ dksh backup.sh          # runs under bash
3 files
$ dksh -n backup.sh       # checking is refused, never executed
dksh: backup.sh is a bash script, not a dksh script; not checked
```

This works for `/usr/bin/bash`, `#!/bin/sh -e`, `#!/usr/bin/env python3`, and
so on. Executing such a script as a command (`./backup.sh`, or
`backup.sh` from `PATH`) works the same way, because dksh asks the kernel to
run it. Options like `-x` apply to dksh scripts only. If the interpreter does
not exist you get `cannot run /no/such/interp` and status 127.

## Startup files

*In short: two files hold your settings, one for login shells and one for every interactive shell; most people only need `dkshrc.dksh`.*

A *startup file* is a script dksh runs by itself when it starts, so that your
settings are there every time. A *login shell* is the one you get when you log
in. An *interactive shell* is any shell you type at.

| File | Read by |
|---|---|
| `/etc/dksh/profile.dksh` | login shells |
| `$XDG_CONFIG_HOME/dksh/profile.dksh` (default `~/.config/dksh/`) | login shells |
| `/etc/dksh/dkshrc.dksh` | interactive shells |
| `$XDG_CONFIG_HOME/dksh/dkshrc.dksh` | interactive shells |

**Where a PATH addition goes.** `PATH` is the list of folders, separated by
colons, where dksh looks for programs. `profile.dksh` is read only by login shells, and
`dkshrc.dksh` by every interactive shell. If you log in with dksh (a console,
`ssh host`, `su -`), `profile.dksh` is the place, and it also reaches
`ssh host command` and `su - user -c command`, which never read `dkshrc.dksh`. A
terminal window on a desktop usually starts dksh without a login, and the desktop's
own login did not read dksh's profile either; there the line goes in
`dkshrc.dksh`, where a nested shell would add it again unless it checks:

```dksh skip=interactive
# ~/.config/dksh/dkshrc.dksh: add a tool's directory to PATH once
const zvm = "${env.HOME}/.zvm/bin"
# only if the folder exists and is not in PATH yet
if (path.type(zvm) == "dir" && !(zvm in text.split(env.PATH, ":"))) {
	env.PATH = "${env.PATH}:${zvm}"
}
```

If both cases apply to you, put it in both files; the check makes the second a
no-op. `migrate` (see `help migrate`) prints such lines from your bash files.

`zig build` also writes starter versions of the two user files to
`etc/skel/.config/dksh/`. Installed in `/etc/skel`, they are copied into the home
of every account made afterwards (`useradd -m`, `adduser`). One line is in use:
`profile.dksh` puts `~/.local/bin` first on `PATH`, once. The rest is commented
out, so the system's settings apply until the user changes one. An existing
account can copy the files from `/etc/skel/.config/dksh/`.

### Settings: dksh config

The few things most people change have a command and a menu, so no file needs
editing. Start with the menu:

```sh skip=interactive
dksh config tui
```

Or do one thing at a time. See each value, and where it is from:

```sh skip=interactive
dksh config list
```

Change one, here turning tables off:

```sh skip=interactive
dksh config set tables off
```

Put it back to the default:

```sh skip=interactive
dksh config reset tables
```

Look at every file dksh loads at start for mistakes:

```sh skip=interactive
dksh config check
```

| Name | Values | Meaning |
|---|---|---|
| `prompt` | `full`, `dir` | `full` is the system's prompt (user, host, folder); `dir` the folder only |
| `color` | `on`, `off` | `off` sets `NO_COLOR`, for the shell and the programs it starts |
| `tables` | `on`, `off` | whether `ls`, `df` and the like show tables |
| `editor` | a command | sets `EDITOR` |
| `error-style` | `short`, `full` | how a failed command is reported at the prompt |
| `complete-help` | `on`, `off` | whether Tab may run `--help` to learn a program's options |

`dksh config check` reads the files a new shell loads, in the order it loads
them, and runs none of them:

1. the system's and your `profile.dksh`;
2. `config.toml`, where the settings above are kept;
3. the system's and your `dkshrc.dksh`;
4. the files in the `profile.d` and `dkshrc.d` folders beside them (dksh does
   not read those itself, but a startup file may `source`, that is run, them).

It tells you:

- which files are not there (that is fine);
- which cannot be read as dksh (they do not *parse*);
- which have the errors and warnings `dksh -n` would give;
- which setting in `config.toml` is not allowed;
- which file somebody else could change. A file that everybody can write to, or
  that belongs to another user, runs with your rights.

It exits 1 when a file has an error. The usual cause is a file written for an
older dksh. This repairs that:

```sh skip=interactive
dksh config check --fix
```

`--fix` renames the functions that moved into groups (what `dksh fmt --migrate`
does), keeps the old file as `NAME.bak` beside it, and takes the write
permission away from everybody. It changes nothing else: a file that does not
parse or a setting that is not allowed is for you to correct.

They are kept in `$XDG_CONFIG_HOME/dksh/config.toml` (default
`~/.config/dksh/`). A new interactive shell applies them before your
`dkshrc.dksh`, so what you write by hand there wins. Your comments in the file
are kept. The `dkshrc.dksh` that dksh installs also greets a new user once and
names this command.

Scripts read none of these. dksh never reads `/etc/profile` (it is `sh`
syntax); systems that use dksh as a login shell ship `/etc/dksh/profile.dksh`
instead. Example `~/.config/dksh/dkshrc.dksh`:

```dksh
env.EDITOR = "vi"
env.PATH = "${env.HOME}/bin:${env.PATH}"

# ll: a long listing of this folder, or of the one you name
fn ll(dir = ".") {
	ls -la $dir
}

# mkcd: make a folder and go into it
fn mkcd(dir) {
	mkdir -p $dir
	cd $dir
}

# up 2: go two folders up
fn up(n = 1) {
	var p = ""
	for (var i = 0; i < n; i++) {
		p = p + "../"
	}
	cd $p
}

fn prompt() {
	return "${path.short(cwd())} > "
}
```

A *function* (`fn`) is a named set of commands. bash users know *aliases*,
short names for a command; dksh has none, because functions do the same job and
take arguments: `ll /etc`, `mkcd a/b/c`, `up 2`. What the alias
`ls='ls --color=auto'` does is written:

```dksh
fn ls(...rest) {
	command ls --color=auto @rest
}
```

`...rest` collects every word typed after `ls`, `@rest` passes them on one by
one, and `command ls` runs the program rather than this function again.

A function named `ls` has one cost. Some programs have a *description file*
that lets dksh show their output as a table (see
[Structured data at the prompt](#structured-data-at-the-prompt)). A function in
such a program's place gives the program's own text instead. So the
`dkshrc.dksh` that dksh installs decides:

- If `ls` can be a table, it is left alone. That needs an `ls` with `--json`,
  and `structured/ls.json` in `~/.local/share`, `/usr/local/share` or
  `/usr/share`. The table colors the names itself. With `LS_COLORS` set it
  follows it, as `ls` does (an executable green, a folder, a link, a file by its
  `*.ext`). Without it, GNU `ls`'s built-in colors apply (an executable green, a
  pipe yellow; folders and links use dksh's own).
- Otherwise, and unless `NO_COLOR` is set, `ls` is a function that adds
  `--color=auto`.

`ll`, `la` and `l` are always defined.

A variable that holds a function is called like one. `command ls` runs the
program itself.

### System baseline, your tuning

A system (or a distribution) sets a baseline in `/etc/dksh/`, and you tune it in
your own `dkshrc.dksh`. The rule is that **your settings win**, because your file
is read after the system's. What that means for each thing a startup file can set:

| What | The system sets it | When you set it too |
|---|---|---|
| prompt: `PS1`, `PS2`, `fn prompt()` | any of them | whichever was set **last** wins, however each is written: the system's `PS1` loses to your `prompt()`, and your `PS1` loses to a `prompt()` you define after it. Assigning at the prompt counts too |
| `DKSH_COLORS` | `env.DKSH_COLORS = "command=32:..."` | a plain value replaces the whole setting; a value that starts with `+` changes or adds only the entries it names |
| `env.PATH`, other variables | `env.PATH = "/opt/x/bin:${env.PATH}"` | the last assignment wins; build on the old value to keep the system's part |
| `fn precmd()`, `fn preexec(cmd)` | one function each | yours **replaces** it. To have both, give each a suffix: `precmd_10_title` (system) and `precmd_50_timer` (yours). The hook runs `precmd`, then every `precmd_...` in name order. `preexec` works the same |
| `complete_NAME` functions | a function per command | yours replaces it, unless you give each a suffix: `complete_git_10_system` and `complete_git_50_mine` (a digit after the underscore). They are tried in name order and the first that does not return `null` answers; if all return `null`, the usual completion runs |
| description files (`structured/NAME.json`) | in the system data directory | a file in `$XDG_DATA_HOME/dksh/structured/` is used instead of the system's of the same name (see "Structured data at the prompt") |
| `DKSH_TABLES` | `env.DKSH_TABLES = "off"` | the last assignment wins |
| functions and variables | any | the last definition wins |

The files are read in this order:

1. for a login shell only: `/etc/dksh/profile.dksh`, then your `profile.dksh`;
2. for an interactive shell: `/etc/dksh/dkshrc.dksh`;
3. its *drop-ins* (extra files added beside it) from `/etc/dksh/dkshrc.d/`;
4. last, your own `dkshrc.dksh`.

Profiles are for login shells and set `env`, the environment variables that
programs you start can see. The `dkshrc` files are for interactive shells.

**`/etc/dksh/dkshrc.d/`.** The `dkshrc.dksh` that dksh installs runs every `*.dksh`
file in `dkshrc.d` next to it, in name order (`10-colors.dksh` before
`20-prompt.dksh`), before your own file. A distribution adds one file per topic
instead of editing `dkshrc.dksh`. The files share the global scope, as `source`
does, so what one defines the next one and your own file can use. A file with
a mistake is reported with its name and skipped; the others still load. Files
that do not end in `.dksh` are ignored. `DKSH_SYSCONFDIR` names another
directory in place of `/etc/dksh`, which is how the examples here are tested. The
built-in directory depends on what dksh was built for (`/etc/dksh` on Linux and OpenBSD,
`/usr/local/etc/dksh` on FreeBSD and macOS, `/usr/pkg/etc/dksh` on NetBSD);
a packager can choose another with `zig build -Dsysconfdir=DIR`. The variable wins when set.

A system baseline in `/etc/dksh/dkshrc.d/10-colors.dksh`:

```dksh skip=startup-file
env.DKSH_COLORS = "command=36:stage=35:error=1;31"
env.PS1 = '\u@\h \w \$ '
```

and your tuning in `~/.config/dksh/dkshrc.dksh`, changing one color and not the
rest, and replacing the prompt:

```dksh skip=startup-file
env.DKSH_COLORS = "+command=33"            # command=36 becomes command=33, the rest stays

# set after the system's PS1, so this one wins
fn prompt() {
	return "${path.short(cwd())} > "
}
```

A *hook* is a function dksh calls by itself at a certain moment; `precmd` is
called before each prompt. To add to a hook instead of replacing it, give yours
a suffix (an ending such as `_50_timer`); the system's `precmd` (or
`precmd_10_title`) still runs. This one assumes a `started` variable like the one
in [The prompt](#the-prompt):

```dksh skip=startup-file
fn precmd_50_timer() {
	if (started != null) {
		printErr("took ${time.now() - started}s\n")
		started = null
	}
}
```

## Moving around

*In short: `cd`, `pwd`, `cd -` and `CDPATH` work as in bash; links are kept in the name.*

The *working directory* (or folder) is where you are: file names without a
leading `/` are looked for there.

```sh skip=interactive
cd /tmp          # go to /tmp
pwd              # print where you are: /tmp
cd               # go to your home folder
cd -             # go back to the previous folder, and print it
```

In a script, `cwd()` gives the folder as a value you can store. The variables
`PWD` (where you are) and `OLDPWD` (where you were) are kept up to date.

A *symbolic link* is a file that points to another file or folder. Links are
kept in the name by default (`-L`), as in bash: after
`cd link`, the prompt and `cwd()` say `link`, and `cd ..` goes back to where the
link is, not to the real parent. `cd -P link` resolves the link first and lands
in the real directory; the last of `-L` and `-P` wins, and `-e` with `-P` fails
if the real directory cannot be read.

```sh
cd /var/run          # a link to /run on many systems
pwd                  # /var/run
pwd -P               # /run
cd -P /var/run       # now in /run itself
```

`--` ends the options, for a directory whose name starts with a dash: `cd -- -odd`
(or `cd ./-odd`). `cd --help` shows the help page, as `help cd` does; an option
it does not know is an error that shows the usage line.

`CDPATH` is a colon-separated list of directories. A relative name that does not
start with `./` or `../` is looked up in each of them, in order (an empty entry
means the current directory), and `cd` prints the directory when it found it
this way:

```sh
env.CDPATH = "${env.HOME}/src"
cd dksh              # goes to ~/src/dksh and prints it
```

## The prompt

*In short: set `PS1` for a quick change, or write a `prompt()` function when you want to compute something.*

The *prompt* is the text dksh prints when it waits for you, such as
`dakota@box ~/src $ `. dksh offers two ways to set it, and you can mix them.

**1. `PS1` and `PS2` with bash escapes.** Set `env.PS1` (or `var PS1`) in your
`dkshrc.dksh`. An *escape* is a backslash and a letter that stands for
something, such as `\u` for your user name; the table below lists them. `PS2` is
the continuation prompt shown while a brace, quote or
parenthesis is open (default `... `). A `PS1` exported by a parent shell is
honored too.

```dksh
env.PS1 = '\[\e[32m\]\u@\h\[\e[0m\]:\[\e[34m\]\w\[\e[0m\]\$ '
env.PS2 = '> '
env.PROMPT_DIRTRIM = "3"       # show at most the last 3 directories in \w
```

Use **single quotes** so the backslashes and `$` reach the prompt code
unchanged. With double quotes dksh reads `\w` as a string escape and stops with
`error[E0127]: unknown escape` (`\u` gives `expected {`), so the fix is to swap the quotes.

*What you will see:* with `env.PS1 = '\u@\h \w \$ '` the prompt becomes
`dakota@box ~/src $ `.

| Escape | Expands to |
|---|---|
| `\u` | user name |
| `\h`, `\H` | host name up to the first dot / the full host name |
| `\w` | working directory, with the home directory as `~` (see `PROMPT_DIRTRIM`) |
| `\W` | basename of the working directory (`~` in your home) |
| `\$` | `#` for root, `$` otherwise |
| `\t`, `\T` | time `HH:MM:SS`, 24-hour / 12-hour |
| `\@`, `\A` | time `HH:MM AM/PM` / `HH:MM` |
| `\d` | date, like `Sat Oct 31` |
| `\D{format}` | time with any `time.format()` format: `\D{%Y-%m-%d %H:%M}` (empty braces: `%H:%M:%S`) |
| `\j` | number of jobs the shell is managing |
| `\!` | history number of this command |
| `\#` | command number of this command in the session |
| `\?` | **dksh extension:** exit status of the previous command |
| `\s`, `\v`, `\V` | `dksh`, the version as `major.minor`, the full version |
| `\l` | name of the terminal device |
| `\n`, `\r`, `\a`, `\e` | newline, carriage return, bell, escape character |
| `\nnn` | the character with that octal code |
| `\\` | a backslash |
| `\[`, `\]` | start/end of a run of non-printing characters (colors); they take no width on the line |

After the escapes are expanded, dksh string interpolation runs, so a prompt
can compute anything:

```dksh
env.PS1 = '\w ${status(test -w .) == 0 ? "" : "[ro] "}$(git branch --show-current 2>/dev/null) \$ '
env.PS1 = '[\?] ${env.USER}@\h > '
```

`${expr}` is any dksh expression, `$name` a variable, `$(cmd)` command
output. If the template cannot be evaluated (an undefined name, a syntax
error), dksh prints one error and shows the template as it is, so you always
get a prompt.

**2. A `prompt()` function.** If you define `fn prompt()`, it is the prompt unless a `PS1` was set after it
(whichever is set last wins; see "System baseline, your tuning").
It returns the whole prompt string and may use any code. Escape sequences in
the returned string take no width. Use `term.expandPrompt()` inside it to reuse the
escapes:

```dksh
fn prompt() {
	var branch = $(git branch --show-current 2>/dev/null)
	var tag = branch == "" ? "" : " (${branch})"
	return term.expandPrompt('\[\e[36m\]\w\[\e[0m\]') + tag + " > "
}
```

`term.expandPrompt(template)` returns what `PS1` would show for a template, which
also makes a prompt easy to preview:

```dksh
print("${term.expandPrompt('\u@\h:\w\$ ')}\n")      # dakota@box:~/src$
```

**`precmd()`.** If you define `fn precmd()`, it runs before every prompt,
like bash's `PROMPT_COMMAND`. Use it to set the window title or refresh data
the prompt shows:

```dksh
fn precmd() {
	# show the folder as the window title; the odd characters are the
	# terminal's own command for that (OSC 0)
	print("\e]0;${path.short(cwd())}\e\\")
}
```

**`preexec(cmd)`.** If you define `fn preexec(cmd)`, it runs right after you
press Enter and before the command starts; `cmd` is the exact line you typed
(a multi-line command arrives as one string with newlines). It does not run
for empty lines, for commands inside scripts or functions, or for commands
run by other hooks. If it raises an error, the error is reported and the
command still runs. Together with `precmd` it makes timing a command easy:

```dksh
var started = null

fn preexec(cmd) {
	started = time.now()
}

fn precmd() {
	if (started != null) {
		var secs = time.now() - started
		started = null
		if (secs > 2.0) {
			printErr("took ${secs:.1f}s\n")
		}
	}
}
```

Or show the running command in the terminal title:

```dksh
fn preexec(cmd) {
	print("\e]0;${cmd}\e\\")
}
```

If no `PS1` or `prompt` is defined, the default is `user@host dir > `
(`#` instead of `>` for root).

**Output without a final new line.** A command such as `curl https://api.ipify.org` or
`printf x` can leave the cursor in the middle of a row. The prompt would then start
on top of that text, so dksh does what zsh does: it writes a reverse-video `%` after
the output and draws the prompt on the next row, and the output stays readable
(`162.246.113.4%`). After output that ended in a new line, and after a command with no
output, nothing extra appears. This needs a terminal that wraps long lines at the last
column, which all current ones do.

## Editing keys

*In short: the usual Emacs-style keys, plus suggestions from your history.*

"Ctrl-A" means hold the Ctrl key and press A; Alt works the same way. To
*kill* text is to cut it out, so that Ctrl-Y can put it back.

| Keys | Action |
|---|---|
| Ctrl-A / Ctrl-E, Home / End | start / end of line (End at the end accepts the suggestion) |
| Ctrl-B / Ctrl-F, Left / Right | back / forward one character (Right at the end accepts the suggestion) |
| Alt-B / Alt-F, Ctrl-Left / Ctrl-Right | back / forward one word |
| Ctrl-D | delete the character under the cursor; **on an empty line, exit** |
| Backspace, Ctrl-H, Delete | delete backwards / forwards |
| Ctrl-K | kill to end of line |
| Ctrl-U | kill to start of line |
| Ctrl-W, Alt-Backspace | kill the previous word |
| Alt-D | kill the next word |
| Ctrl-Y | bring back the last killed or copied text (it lasts for the whole session, across lines) |
| Alt-W | copy the whole line: to Ctrl-Y, and to the terminal's clipboard |
| Ctrl-T | swap the characters around the cursor |
| Ctrl-_ (also Ctrl-/ on most terminals), Ctrl-X Ctrl-U | undo: back to the line as it was before the last change; a run of typing is one step; again goes further back |
| Alt-Y | right after Ctrl-Y: replace what it brought back with the kill before it; again goes further back |
| Alt-. | the last word of the previous command; again, of the one before |
| Alt-U / Alt-L / Alt-C | upper-case / lower-case / capitalize the word at the cursor, and move past it |
| Ctrl-V (or Ctrl-Q), then Tab | put in a Tab instead of completing |
| Ctrl-X Ctrl-E | edit the line in `$VISUAL` or `$EDITOR` (a file of the line, opened in it); what you save comes back to the prompt, **not run**: check it, then Enter. With neither set, it says so and leaves the line |
| Ctrl-L | clear the screen |
| Ctrl-C | cancel the current line |
| Up / Down, Ctrl-P / Ctrl-N | in a command of several lines, the line above / below; from its first / last line (or in one line), the previous / next history entry; with text already typed, only entries that **start with it**; each command once |
| Ctrl-R | search the history (see [History](#history)) |
| Tab | complete; again to choose from a list |
| Enter | run the line; if a brace, quote or parenthesis is unclosed, continue on the next line |
| Alt-Enter | a new line at the cursor, even when the command is whole: type a command of several lines, or split one you recalled |

**Changing a key.** A key can be made to do what another key does: in
`~/.config/dksh/config.toml`,

```toml
[keys]
"ctrl-o" = "ctrl-k"     # Ctrl-O kills to the end of the line, as Ctrl-K does
"alt-j"  = "ctrl-u"
"ctrl-t" = "none"       # Ctrl-T does nothing
```

or, from `dkshrc.dksh` (or at the prompt, for this session), `term.bind("ctrl-o", "ctrl-k")`;
`term.unbind(key)` undoes it and `term.bindings()` lists them. A key is written
`ctrl-LETTER`, `alt-KEY` (`alt-enter`, `alt-f`), `up`, `down`, `left`, `right`, `home`,
`end`, `delete`, `backspace`, `tab`, `shift-tab`, `ctrl-left`, `ctrl-right`, `enter`, or `none`
for no work. The right-hand side is the key that does the work *now*, so there is no table
of action names to learn: look the key up above. A key is not bound to a key that is itself
bound. Enter, Ctrl-C, Ctrl-D, Ctrl-Z and Ctrl-J cannot be moved (the terminal or the end of the line
needs them). A bad line in `[keys]` is said at the start and the rest stand. The keys after
Ctrl-X (Ctrl-X Ctrl-E, Ctrl-X Ctrl-U) are not rebindable.

**Not in the editor.** There is no vi mode
(`set -o vi`): the editor is Emacs-style only, and a vi mode would be welcome from someone
who uses vi and can test it properly. The key handling is in `src/editor.zig`, and the
interactive suites in `tests/interactive/` (`multiline.py` and `editing.py` show how a key
is tested) are where it would be checked.

### Copy and paste

**Pasting.** A paste is text, not typing: dksh asks the terminal to mark it, so pasting
several lines puts them all in the line to read and edit, and runs nothing until you
press Enter. Then they run one after another, in order. A Tab in a paste stays a Tab;
other control characters and escape sequences are dropped, so a copied page cannot
send keys to your shell. If the end of a paste never comes, Ctrl-C or one second of
silence ends it. (Every current terminal marks pastes; the request is `ESC [ ? 2004 h`.)

**Pasting commands that ask for something** (`sudo`, `ssh`, `passwd`): a paste such as

```
sudo apt update
echo done
```

does not feed `echo done` to sudo's password prompt. With a marked paste the whole
text waits in the line until you press Enter. When the terminal does not mark pastes
(or the text is fed as typing, as `tmux send-keys` does), dksh takes what has already
arrived after the Enter, up to a short pause in the input, keeps it, and runs it as
the next lines when the command ends, in order. What arrives later than that, while
the command already runs, belongs to the command, as in any shell.

**Copying.** Select with the mouse and copy with the terminal's own keys for text on
the screen. In the line editor, Alt-W copies the whole line to the terminal's
clipboard (the escape sequence OSC 52, which most terminals take; tmux needs
`set -g set-clipboard on`) and to Ctrl-Y. Ctrl-K, Ctrl-U, Ctrl-W and Alt-D kill text
to Ctrl-Y; it stays available on the lines after, until dksh ends.

Multi-line input: Enter continues the command while a brace, quote or parenthesis is unclosed, or the line ends with a backslash (`./configure \` and the next line, as in bash; in a script too);
**Alt-Enter** starts a new line wherever the cursor is, for a command that is already whole.
Up and Down move between the lines of the command (the history only from its first or last
line), so a command recalled from the history can be edited in the middle, and Enter runs
the whole of it:

```
u@host ~ > if (true) {
...   print("multi-line")
... }
multi-line
```

## Colors

The prompt line is colored as you type. A **suggestion** from your history
follows the cursor in grey; Right, End or Ctrl-E accepts it.

| What | Color |
|---|---|
| a command word that is a function, builtin or program | green |
| a command word that is none of them | red |
| a stage after `\|>` | magenta |
| a keyword | bright blue |
| quoted text | yellow |
| `$variables` | cyan |
| comments | grey |

Error messages, warnings and tables are colored too. `NO_COLOR` set to a
value that is not empty, or `TERM=dumb`, turns every color off, at the prompt
and in messages, tables and `term.style` alike, and with them bold, dim, underline
and reverse in `term.style` and the `ui` calls: no escape sequence is sent. An empty `NO_COLOR` counts as
unset, as no-color.org says. `NO_COLOR` wins over `DKSH_COLORS`.

To color what your own scripts print, see `help color` or "Color" in the
[language guide](language.md#color).

`DKSH_COLORS` changes the colors, the way `LS_COLORS` does for `ls`:

```dksh
env.DKSH_COLORS = "command=32:stage=35:missing=31:keyword=94:string=33"
```

A value that starts with `+` keeps the entries already set and changes or adds
only the ones named: `env.DKSH_COLORS = "+command=33"`. A system file sets a
baseline this way and your own file tunes it; a value without the `+` replaces
everything.

| Name | Colors | Usually |
|---|---|---|
| `command`, `missing` | a command word that resolves, or does not | `32`, `31` |
| `stage` | a stage after `|>` | `35` |
| `keyword`, `string`, `variable`, `comment` | as named | `94`, `33`, `36`, `90` |
| `suggestion` | the history suggestion | `90` |
| `error`, `warning`, `location` | messages | `1;31`, `1;33`, `1;34` |
| `heading`, `directory`, `link` | tables: headings and row numbers, folder and link names | `1;32`, `1;34`, `36` |
| `size`, `date`, `border` | tables: sizes, times, the box | `36`, `33`, `90` |

A value is the numbers of an SGR sequence, such as `1;31` or `38;5;208`; an
empty value means no color. Anything else is ignored, so the variable cannot
send the terminal other sequences. `NO_COLOR` turns all of it off.

## History

*In short: every command is saved; press Ctrl-R to search it, or Up to repeat one.*

The *history* is the list of commands you have run. Every command is appended to `$XDG_STATE_HOME/dksh/history` (default
`~/.local/state/dksh/history`) as it runs, so sessions share it. The
`history` command prints it, and `history git push` only the lines holding both
words. Each command is saved with its time, folder and exit status, which
`history |> ...` gives as `time`, `dir` and `status`. If the file cannot be
written (a full or read-only disk, a security policy), dksh says so once, keeps
the history of the session in memory and carries on; `DKSH_HISTORY_WARNING=off`
silences the message.

**Ctrl-R** lists matches under the prompt, newest first, each command once.
Type words in any order; scattered letters (`gco` for `git checkout`) match
too, after whole words.

| Key | Action |
|---|---|
| Up / Down, Ctrl-R | choose |
| Enter | run the line |
| Tab | put it on the prompt to edit |
| Ctrl-D | only commands run in this folder |
| Ctrl-S | only this session's |
| Ctrl-O | only those that succeeded |
| Esc, Ctrl-G, Ctrl-C | cancel |

### A range of the history, without the numbers

`history` takes a *range*, the part of the list you want, written with the
numbers it prints. `-n` (`--no-numbers`) drops the numbers, so what you did can
be kept in a file:

```dksh
history 20..30                  # entries 20 to 30, numbered
history 100..                   # from 100 to the end
history ..10                    # the first ten
history 15                      # the last 15
history -n 20..30 > cmd.txt     # the commands only, one per line
history -n 20..30 docker        # the lines in that range that hold "docker"
history -- 404                  # the lines holding 404 (after `--` everything is a word)
```

A number alone means "the last N". The same range works before `|>`:
`history 20..30 |> select(.command)`. A range written backwards, or an unknown
option, is an error that says so.

### The history picker

`history --pick` (and **Alt-R** at the prompt, which starts it with what you
typed so far) opens a full screen list of your commands, newest first, each
once, with how long ago it ran, its exit status when it was not 0, and below
it the full text, time, folder and status of the one marked. Type to search
(every word must appear; lower case ignores case). Up, Down, PageUp, PageDown,
Home and End move. Ctrl-D keeps the commands run in this folder, Ctrl-O those
that succeeded, Ctrl-U clears the search. **Enter puts the command on the next
prompt, without running it**, so you can edit it first; Esc, Ctrl-G and Ctrl-C
leave. The picker draws on the terminal levels `graphics` and `screen`; on
`text` (a dumb terminal, or output that is not a terminal) `history --pick`
prints the plain numbered list, as `history` does. Ctrl-R, Up and Down are
unchanged.

## Remembering where programs are

You can skip this section; it is about speed. dksh remembers where each program it ran was found on `PATH`, so the next run
costs one check, not one per directory (with a 300 directory PATH, 3000 runs
took 2.0 s instead of 4.7 s). The `hash` builtin shows and manages it:

```
hash            # the programs remembered and how often each ran
hash -r         # forget them all
hash NAME       # look NAME up now and remember it
hash -d NAME    # forget NAME
set +h          # do not remember, look every time (set -h turns it back on)
```

The table starts empty. It is cleared when `PATH` changes, and a program that
was removed or is no longer executable is looked up again, so a new `ls`
earlier on the `PATH` is found after `hash -r` (or any change of `PATH`).
Functions, builtins and names with a slash never use the table.

## Tab completion

*In short: press Tab to finish a word and Tab twice to see the choices; teach it your own commands with a `complete_NAME` function or a JSON file.*

*Completion* means dksh finishes a word for you. Type `cd Doc` and press Tab,
and the line becomes `cd Documents/`.

When several things fit, Tab adds what they share and a second Tab lists them
under the line. Tab and the arrow keys move through the list, Enter takes the
marked one, Escape leaves the line as it was, and typing on takes it and goes on.

- **Command position:** keywords, builtins, functions, variables, standard
  library functions and executables in `PATH`.
- **Argument position:** files and directories, quoted correctly when they
  contain spaces; `~/` is understood.
- **After `$` or inside `${`:** variable names.
- **After a dot on a variable:** fields and methods of maps and objects, and
  the methods of regexes.
- **Common commands:** `mount` (devices and fstab entries, types after `-t`),
  `umount` (what is mounted), `kill` (jobs, your processes by number or name,
  signals after `-`). These also work after `sudo`.
- **Completion files** describe a command: its subcommands, its options with a
  line of help each (shown beside them in the list), and what each takes. dksh
  comes with them for `git`, `systemctl`, `journalctl`, `ssh`, `ip`, `apk`,
  `ffmpeg`, `chown`, `chgrp` and `su`, such as `git checkout` taking branches and
  tags, `systemctl start` taking unit names and `ssh` taking hosts from
  `~/.ssh/config` and `known_hosts` (not hashed ones). They also work after
  `sudo`. See Completion files below.
- **Options and subcommands** of other programs come from their `--help`.
- **Per-command completion:** define `fn complete_<command>(words, word)` that
  returns an array (a list) of candidate strings. `words` holds the command's words
  typed so far and `word` the one being completed. Return `null` to fall back
  to file names. Characters in the command name other than letters, digits
  and `_` become `_`. A system file and your own can each add one by naming it
  `complete_NAME_10_system`, `complete_NAME_50_mine` (a digit after the
  underscore): they are tried in name order and the first that returns an array
  answers.

```dksh
fn complete_deploy(words, word) {
	if (len(words) == 1) {
		return ["staging", "production", "preview"]
	}
	if (words[1] == "staging") {
		return ["--dry-run", "--force"]
	}
	return null
}
# Now:  deploy st<Tab>  ->  deploy staging
#       deploy staging -<Tab><Tab>  lists --dry-run --force
```

### Completion files

You only need this to teach Tab about a command without writing a function.
JSON is a plain-text way of writing lists and named values.

A completion file is `NAME.json` in `dksh/completions` under `$XDG_DATA_HOME`
(default `~/.local/share`) or one of `$XDG_DATA_DIRS` (default
`/usr/local/share:/usr/share`); yours comes before the system's, which comes
before the ones built into dksh. A package puts its own in
`/usr/share/dksh/completions/`. It is data, not a program: dksh reads it when you
press Tab, and a file that is not valid JSON or has nothing to say about the place
you are at is ignored without a word, leaving the usual completion (the
`--help` reader, then file names). It is separate from a description file
(`share/structured/NAME.json`, what a command prints): one says what you can type
after a command, the other what comes out.

```json
{
  "options": [
    {"names": ["-v", "--verbose"], "help": "say more"},
    {"names": ["--color"], "value": ["always", "never", "auto"], "help": "when"},
    {"names": ["-u", "--user"], "value": "user"}
  ],
  "subcommands": {
    "start": {"help": "begin work", "options": [{"names": ["--fast"]}], "args": ["slow", "fast"]},
    "stop":  {"help": "end work", "args": "none"},
    "load":  {"help": "a file", "args": "file"},
    "pair":  {"positional": ["dir", ["red", "green"]]}
  }
}
```

- **`options`:** `names` are the spellings (`-v`, `--verbose`), `help` a line shown
  beside them in the list, `value` what the option takes (leave it out for a flag).
  A long option that takes a value completes with `=` (`--color=al<Tab>` gives
  `--color=always`), and the word after `--color` completes too. Options of a
  subcommand come with those of the command.
- **`subcommands`:** each has a `help`, its own `options`, and again `subcommands`.
- **`args`:** what the arguments take. **`positional`:** one entry per argument,
  the last repeating, for a command whose arguments differ. Without either, a
  subcommand's arguments are file names.
- **Kinds** (for `value`, `args` and `positional`): `file`, `dir`, `user`, `group`,
  `host`, `signal`, `job`, `pid`, `env` (variable names), `device`, `mountpoint`,
  `filesystem`, `unit` (systemd), `branch` (git branches and tags), `iface`
  (network interfaces) and `none` (nothing, not even file names); a list of
  words (`["always", "never"]`); or `{"run": ["program", "argument"], "field": 0}`,
  the first (or `field`-th) column of what a program prints, one value per line.
  A `run` obeys the rule for `--help` below: only a compiled program in a system
  directory that only root can change, with no input and one second.

Inside your own `complete_NAME` function, `complete.kind(kind, word)` gives the
same candidates as a list, starting with `word`: `return complete.kind("user", word)`.

**Reading `--help` runs the program** when you press Tab, so dksh does that only
for a compiled program (and `pip` and `npm`) in `/usr/bin`, `/bin`, `/usr/sbin`,
`/sbin`, `/usr/local/bin` or `/usr/local/sbin` that only root can change. It
gets no input, terminal or display and one second, and `shutdown`, `reboot`,
`mkfs` and the like are never run. `env.DKSH_COMPLETE_HELP = "off"` turns it off.

## Job control and signals

*In short: Ctrl-C ends a command, Ctrl-Z pauses it, `bg` and `fg` resume it; the same keys work on a `|>` chain.*

Some words first. A *job* is a command line you started. It runs in the
*foreground* (the shell waits for it) or in the *background* (you get the prompt
back at once; end the line with `&` to start it that way). A *signal* is a short
message that asks a program to stop or pause; the keys below send them.

```sh skip=interactive
sleep 100 &      # start in the background
jobs             # list the jobs; this one is number 1
fg %1            # bring job 1 to the foreground
```

- Every pipeline runs in its own process group; the foreground job owns the
  terminal. So does the program in front of `|>`; see below.
- **Ctrl-C** ends the command you typed, not the shell: the program running
  and any loop or function around it. `defer` and `finally` still run, `catch`
  does not take it, and the status is 130. A `trap("INT", ...)` takes it
  instead.
- **Leaving with a stopped job.** `exit` or Ctrl-D with a job stopped by Ctrl-Z
  says `dksh: 1 stopped job; ...` and stays, because leaving ends the job. The next
  `exit` or Ctrl-D, with no command between, leaves; so does one after `fg`, `bg` or
  `kill %N` has dealt with the job. A script's `exit` is never held back.
- **Ctrl-Z** stops the foreground job. When the program was the whole line,
  only it stops, and `fg` or `bg` goes on with it. When it ran inside a loop, a
  function or a list of commands (`for (...) { ... }`, `f()`, `a; b`), the
  **whole line stops** with it and is listed as one job (`[1]+  Stopped  f()`);
  `fg` goes on where it stopped, and a second Ctrl-Z stops it again under the
  same number. `bg` refuses such a job (the rest of the line waits for the
  program), `kill %n` ends it as Ctrl-C would, and its `defer` blocks run.
  Ctrl-C ends the loop.
- **A `|>` chain** (`sleep 60 |> count`, `yes |> command cat |> first(2)`) is
  stopped and resumed like any other line. Its programs run in a process group
  of their own while the shell reads their output, so Ctrl-C and Ctrl-Z reach
  them and not the shell. Ctrl-C ends the whole statement, with status 130: the
  programs are killed, a program the chain had not started yet is never started,
  and nothing of the statement is left running. Ctrl-Z stops the programs, and
  the statement waits with them as one job (`[1]+  Stopped    sleep 60 |> count`):
  `fg` goes on where it stopped; `bg` refuses it, because the shell itself reads
  the output and cannot go on without it; `kill %1` ends it. The shell notices
  a stop within a tenth of a second. Limits: a stage that is dksh itself and no
  program (`seq 1 3 |> each(f)`, a producer's `yield`) has no process to stop, so
  Ctrl-Z does nothing to it; and inside a producer, a `trap` handler or a
  `timeout` the line cannot wait, so a `|>` chain run there ignores Ctrl-Z.
  With several programs in a chain (`a |> command b`), the one started last
  has the terminal, and it is the one Ctrl-C and Ctrl-Z reach first.
- The job commands (`%n` is job number n; `[ ]` means you may leave it out):

  | Command | What it does |
  |---|---|
  | `jobs` | list the jobs; `jobs -l` adds process ids (the system's numbers for running programs), `jobs -p` prints only those |
  | `fg [%n]` | resume a job in the foreground |
  | `bg [%n]` | resume a job in the background |
  | `wait` | wait for every job; its status is 0 however they ended |
  | `wait %n`, `wait PID`, `wait %+` | wait for one job and give its status (`%+` is the newest) |
  | `wait -n` | wait for whichever job ends first |
  | `disown [%n]` | make the shell forget a job |
  | `kill %n` | send a job a signal, to end it |
- When a background job finishes, the shell reports it before the next prompt:
  `Done`, or how it failed (`Exit 3`, `Terminated`, `Killed`, `Segmentation fault`).
- **`exit` and Ctrl-D leave background jobs running**, as bash does: a job
  started with `&` goes on after the shell has gone. A *stopped* job does not:
  once its shell is gone nothing can resume it, and the system ends it with a
  hangup. Use `disown` to make that explicit, `nohup` to start a program
  that ignores the hangup of a terminal. A hangup of the terminal itself (a
  dropped ssh connection) is different: the shell sends SIGHUP to every job and
  exits.
- In scripts job control is off: Ctrl-C ends the script, and `&` just runs the
  command in the background.

```
u@host ~ > sleep 100
^Z
[1]+  Stopped    sleep 100
u@host ~ > bg
[1]+  Running    sleep 100
u@host ~ > jobs
[1]+  Running    sleep 100
u@host ~ > fg
sleep 100
^C
u@host ~ >
```

## Structured data at the prompt

*In short: after `|>`, programs that have a description give you rows with named fields instead of lines of text.*

Programs print text. dksh can get **records** from some of them instead: each
row of the output arrives with named parts (*fields*), such as `name` and
`size`. So you can filter and reshape the output without cutting text apart.
`|>` is the sign that passes records on to the next step (a *stage*), such as
`where`, which keeps some of them.

A program gets records when it has a **description**: a small JSON file that
says which option makes the program print JSON. When you put `|>` after such a
program, dksh runs it with that option. Without a description you get lines of
text, one item per line.

A table on the terminal is drawn in a box, with a `#` column that numbers the
rows from 0, as `$rows[0]` would:

```text
╭───┬───────┬─────┬────────╮
│ # │ name  │ kg  │ color  │
├───┼───────┼─────┼────────┤
│ 0 │ apple │ 1.5 │ red    │
│ 1 │ plum  │ 0.2 │ purple │
╰───┴───────┴─────┴────────╯
```

Through a pipe, into a file or inside `$( )` it is plain columns with no frame.

Here is a program with a description. The program prints three fruits; with
`--json` it prints them as JSON lines.

```sh file=bin/fruit exec
#!/bin/sh
case "$1" in
--help) echo "usage: fruit [--json]" ;;
--json)
  echo '{"name":"apple","kg":1.5,"color":"red"}'
  echo '{"name":"plum","kg":0.2,"color":"purple"}'
  echo '{"name":"melon","kg":3,"color":"green"}' ;;
*) echo "apple 1.5 red"; echo "plum 0.2 purple"; echo "melon 3 green" ;;
esac
```

```json file=data/structured/fruit.json
{
  "version": 1,
  "command": "fruit",
  "identify": ["--json"],
  "json_args": ["--json"],
  "columns": ["name", "kg", "color"]
}
```

Without `|>`, the program prints what it always printed. After `|>`, you have
records:

```sh run
fruit
echo ---
dksh -c 'fruit |> where(.kg > 1) |> select(.name, .kg) |> to("json")'
echo ---
dksh -c 'fruit |> sortBy(.kg) |> reverse |> first(2) |> get(.name)'
```

```output
apple 1.5 red
plum 0.2 purple
melon 3 green
---
[{"name":"apple","kg":1.5},{"name":"melon","kg":3}]
---
melon
apple
```

A field name starts with a dot. A name that no record has is an error, and a
close one is suggested:

```sh run status=0
dksh -c 'fruit |> where(.wieght > 1)' 2>&1 | head -2
```

```output
error[E0011]: no field `wieght` in this record (it has: name, kg, color): cannot compare null and int
 --> -c:1:16
```

To keep the result, put the chain in `$( )`. You get an array of records:

```dksh run
var red = $(fruit |> where(.color == "red"))
print("${type(red)} ${red[0].name} ${red[0].kg}\n")
```

```output
array apple 1.5
```

### Tables

At the prompt, a program whose description lists `columns` and that is not
followed by `|>` is shown as a table, when the terminal is a terminal:

```text
u@host ~ > fruit
╭───┬───────┬─────┬────────╮
│ # │ name  │ kg  │ color  │
├───┼───────┼─────┼────────┤
│ 0 │ apple │ 1.5 │ red    │
│ 1 │ plum  │ 0.2 │ purple │
│ 2 │ melon │ 3   │ green  │
╰───┴───────┴─────┴────────╯
```

`|> table` and `|> list` do the same on purpose, anywhere. A table is only for
you. In a script, in a pipe, with a redirection, or after `command`, a program
prints what it always prints. `env.DKSH_TABLES = "off"` turns the tables off.

A description can also list the options that still give a table
(`table_options`). With any other option the program prints what it always
prints.

### Where descriptions come from

dksh looks for `structured/NAME.json` in `$XDG_DATA_HOME` (default
`~/.local/share`), then in each directory of `$XDG_DATA_DIRS` (default
`/usr/local/share:/usr/share`). The first one found is used, so a file of your
own beats a system one, and both beat the ones built into dksh. A relative
directory is skipped. A file with a mistake in it is ignored with a message.

The format is in [dksh-descriptions](manpages/dksh-descriptions.md) and in the
language reference. `identify`
is optional: it is text that `NAME --help` must contain, so that another
program of the same name is not given options it does not know. Leave it out
in a file of your own and nothing is checked.

### Programs that have a description

dksh has descriptions of its own for the util-linux, iproute2 and systemd tools
that print JSON, for `pip`, `npm`, `docker`, `ffprobe`, `sensors`, `ethtool`,
`iostat`, `mpstat` and more: 54 programs. The table in the language reference,
[Descriptions that come with dksh](language.md#descriptions-that-come-with-dksh),
says which give a table at the prompt and which were written from the manual
without being run.

util-core (0.6.0 and later, 71 descriptions: `ls`, `df`, `du`, `stat`, `find`,
`cp`, `wc`, `sum` and more) and util-unix (0.8.0 and later, 11: `chgrp`,
`chmod`, `chown`, `chcon`, `id`, `uname`, `who`, `groups`, `getent`, `pinky`,
`stty`) ship descriptions for their own commands. dksh reads them and has no
copy of them: none of its 54 shares a name with theirs. A command that takes
file names has `--json-in`, which dksh uses when you pipe records into it. They install to
`PREFIX/share/structured/`, which dksh reads through `XDG_DATA_DIRS`. Until you
install those versions, the commands give lines, and examples such as
`ls |> where(.size > 1024)` do not work.

Programs that have **no** JSON output cannot have a description: `ps`, `ss`,
`free`, `lsof`, `apt`, `dpkg-query`, `nmcli`, `snap`, `swapon`, `zramctl` and
`lslogins` among them. Use them the traditional way, which still works with
dksh's `|`:

```sh run
printf 'a 1\nb 2\nc 3\n' | awk '$2 > 1 { print $1 }'
```

```output
b
c
```

`|>` still works after them: each line of text is one item.

### The shell's own records

`jobs`, `history` and `which NAME...` give records after `|>` and text
otherwise. `help "shell records"` lists the fields.

```
u@host ~ > history |> where(.status != 0) |> last(3) |> select(.command, .dir)
```

## Help, errors and hints

*In short: type `help` to browse everything dksh documents; errors name the line and often the fix.*

**`help`** lists everything dksh documents, grouped under categories: commands,
functions, stages, error codes and topics. These are the ways to ask:

```sh skip=interactive
help                        # browse everything
help len                    # one entry, with an example and its output
help search symlink         # every entry that mentions a word
help --text len             # plain text instead of the full screen
help --example len          # only the example code, to copy or redirect
help --json                 # one JSON entry per line, for programs
```

**Which form you see** depends on what your terminal can do (`term.level()`; see
[Terminals, levels and pictures](#terminals-levels-and-pictures)):

- **Full screen**, at the `graphics` and `screen` levels: a terminal that can
  place the cursor, such as a Linux console, xterm, tmux or kitty. `help` and
  `help NAME` open the screen described below.
- **Plain text**, at the `text` level: `TERM=dumb`, `DKSH_TERM_LEVEL=text`,
  `help --text`, or output that goes into a pipe or a file. A page taller than
  the window is shown through the pager `less -R` (a program that shows a
  screenful at a time) when output is a terminal and `less` is in `PATH`.

`help search` finds entries, error codes and the how-to chapters of the guide
that hold every word you give.

**Categories.** Every entry is in one of fourteen categories (Getting started,
Language, Shell builtins, Input and output, Text and strings, Lists and records,
Pipelines and stages, Files and paths, Data formats, Time and dates, Terminal
and UI, System and processes, Errors and debugging, Modules and tools).
`help categories` lists them with the number of entries in each. `help CATEGORY`
shows the page of one: what it covers, every entry with its summary, and related
categories. The name is matched ignoring case; a dash stands for a space
(`help files-and-paths`, which Tab completes); and three letters are enough when
they start only one name (`help dat`). A name that is also an entry means the
entry (`help time` is the group `time`, `help errors` the topic): write more of
the category's name (`help time-and`, `help errors-and`) or use
`help categories`. A name nothing matches, but that is close to a category,
says which one it may have been. In the plain text form, `help` prints a heading
for each category with its entries indented under it, name and summary in
columns; the members of a group (`json.parse`) are on the group's page.

**The full screen** has the topics on the left and the page of one on the
right. Code in a page is colored as the prompt colors it, and `DKSH_COLORS`
changes those colors. `NO_COLOR` (when not empty), `TERM=dumb` and
`help --no-color` turn the colors off. `help --text` colors the page too when
it goes to a terminal, never into a pipe or a file.

In the list, the topics are under a heading for each category (the heading
is a topic too: it shows the category's page). A search box is the first row of
the list, and it has the focus: what you type goes into it and the list narrows
at once, to the topics that hold every word, in the name first and then in the
text (only the categories that hold a match are shown). Backspace, Ctrl-W and
Ctrl-U take it back; Esc clears it, and leaves when it is empty. Up and Down
(or Ctrl-N and Ctrl-P) choose, and with the box empty `]` and `[` go to the next
and the previous category. Enter or Right reads the page, and a click on the box
puts you back in it. A drag over the page copies what it covers (below). In a page, the keys are those of `less`:

| Key | What it does |
|---|---|
| `j`, Down / `k`, Up | one line down / up |
| Space, `f`, Page Down / `b`, Page Up | a page down / up |
| `d` / `u` | half a page down / up |
| `g`, Home / `G`, End | the start / the end |
| `/` TEXT Enter | search forward; `?` searches backward |
| `n` / `N` | the next / the previous match, in the direction of the search |
| Tab, Left | back to the list |
| `c` | the copy view: only the page, with no mouse capture, to select and copy with the terminal |
| `q`, Esc | quit |

In a search line every character is text, including `q`, `n`, `j`, space and
`/`; Enter runs the search, and Esc, Ctrl-G or Ctrl-C cancel it and stay on the
page. A lone Esc is told from the start of a key sequence (arrows, Page Up) by
a 50 ms wait.

**Copying text.** The full screen uses the mouse (the wheel scrolls, a click picks
a topic), so the terminal passes your drag to dksh instead of selecting text.
**Drag over the page with the left button** to select text: it is shown in
reverse video, and when you let go it is copied to the clipboard with the escape
sequence OSC 52 (most terminals take it; tmux needs `set-clipboard on`; one that
does not just ignores it). The status line says "Copied N characters". Only the
page is selected, never the topic list, the frames or the status line, and the
line breaks are those of the original text, not those of the wrapping. A click
without a drag, a key or the wheel clears the selection. Since the terminal
passes the mouse to dksh, the terminal's own selection needs Shift+drag (Alt or
Option in some), and that one selects whole screen lines, the topic list
included. If your terminal ignores OSC 52, press `c` in a page for the **copy
view**: only the page, the full width of the window, with the mouse left to the
terminal, so a plain drag copies just the page. `c`, `q` or Esc go back. To get the example alone, run
`help --example NAME`: it prints only the code, with no heading or colors, so
`help --example cli.parse > try.dksh` gives you a file to edit. `help --text NAME`
prints the whole page as plain text.

The status line shows which lines are on screen and how far down the page they
are (`END` at the bottom). The text of a search is a regular expression, as in
`regex` (linear time, no backreferences); one that does not compile is searched
for as plain text. A pattern without capital letters ignores case, one with a
capital does not, as with `less -i`. Matches are shown in reverse video, and the
status line says how many there are, or `Pattern not found`. An empty search
clears them. A resize keeps the same text on top.

```sh run
dksh -c 'help len'
```

```output
len (function)

    len(v)

Length of a string (in characters), array or map.

Arguments
    v   what to measure: a string (text), an array (a list) or a map (named values)

Returns
    A whole number: the characters of a string (len("héllo") is 5), the items of an array, or the names in a map. Empty ones give 0. v is not changed.

A number or null is an error: use len(str(n)) for digits, and bytes.len for the size in bytes.

Example:
    var names = ["Ann", "Bob"]
    print("${len(names)} people\n")
Output:
    2 people

Another example: text and maps
    print("${len("héllo")}\n")
    var ages = {Ann: 34, Bob: 29, Cid: 41}
    print("${len(ages)}\n")
Output:
    5
    3
```

Topics cover the language: `help modes`, `help pipes`, `help errors`,
`help descriptions` and more. Tab completes the names.

**Error messages** say where, show the line and point at the place. Common
mistakes have a code (such as `E0109`) and, when the fix is likely, a `help:`
line. Here `-c:1:1` means: in the `-c` string, line 1, column 1.

```sh run status=127
dksh -c 'export PATH=/x'
```

```output
error[E0109]: command not found: export
 --> -c:1:1
  |
1 | export PATH=/x
  | ^^^^^^
help: write `env.PATH = "/x"`
more: dksh --explain E0109
```

`dksh --explain E0004` (or `help E0004`) shows the cause, an example that fails
and the example fixed. These habits are caught, with the fix:

| You type | dksh says |
|---|---|
| `export X=1` | use `env.X = "1"` |
| `x=1` | declare it: `var x = 1` |
| `read x` | `var x = input("prompt")` |
| `echo $((1 + 2))` | use `${1 + 2}` |
| `cmd >&2` | `printErr("...")`; `2>&1` is the only descriptor copy |
| `cat <<EOF` | a multi-line string and `<<<` |
| `if ...; then` | braces: `if (...) { }` |
| `// comment` | comments start with `#` |
| `make \|\| ok = false` | an assignment cannot follow `\|\|`; use `if ! make` (below) |
| `if n > 3 {` | a warning: this writes a file named `3`; write `if (n > 3) {` |

For the `make` line, write:

```dksh
var ok = true
if ! make {
	ok = false
}
```

**Warnings** do not stop anything. Backticks, an unquoted `$1`, and
`echo name` where `name` is a variable are the usual ones. `dksh -n file`
shows them without running the script.

**Color** in messages follows the same rules as everywhere: `NO_COLOR` turns it
off.

### Statuses

A failed command is an error with its status:

```sh run status=3
dksh -c 'sh -c "exit 3"; print("not reached\n")'
```

```output
error: command failed with status 3: sh -c 'exit 3'
 --> -c:1:1
  |
1 | sh -c "exit 3"; print("not reached\n")
  | ^^^^^^^^^^^^^^
```

(`dksh -c 'sh -c "exit 3"'`, a string that is only one program, runs no further
statement, so dksh *becomes* that program, as `bash -c` does: its status is the exit
status, and there is no report. See [Running a string](#running-a-string).)

At the prompt a failed command does not stop the shell, and the program's own
message is all you see. With `set -e` at the prompt (failures stop) the failure is
reported as **one line**, since the program has just said what went wrong, and no
source box repeats the line you typed: `status 1: cat nosuchfile`, or
`status 2: ls /nosuch (in f())` when it happened inside a function you typed. A
script, a `-c` string and a file you `source` keep the full report above, with the
place in the file. `DKSH_ERROR_STYLE=full` gives the full report at the prompt
too.

The line also says what a status usually means, when it is one of these:

| Status | Shown as |
|---|---|
| 126 | found, but it cannot run: not executable, or the wrong kind of file |
| 127 | command not found |
| 130 | interrupted: Ctrl-C, SIGINT |
| 134 | aborted: SIGABRT, usually a failed internal check |
| 137 | killed: SIGKILL; often the system ran out of memory |
| 139 | crashed: segmentation fault, SIGSEGV |
| 141 | wrote to a closed pipe: SIGPIPE |
| 143 | terminated: SIGTERM |

(128 plus N is a program ended by signal N; a few other signals are named
too.) Any other status is shown as the number alone.

See [Exit statuses](#exit-statuses) for the full list.

## Testing and debugging

### Testing a script

*In short:* write `test "name" { ... }` blocks in the script, and run
`dksh --test script.dksh` to run only them.

A *test* is a few lines that check your own code gives the answer you expect.
`assert(...)` is the check: it raises an error when what is in the parentheses is
false. `test` blocks sit beside the code they test and are skipped when the script runs
normally:

```dksh
fn double(n) {
	return n * 2
}

test "doubles" {
	assert(double(2) == 4)
	assert(double(0) == 0, "zero stays zero")
}

echo "this runs only without --test"
```

```
$ dksh --test script.dksh
ok   doubles
1 passed, 0 failed
```

- `--test` makes the file's functions, classes, enums, imports and variables,
  **skips its other statements**, then runs each block in order. A variable's
  value is still computed, commands in it included.
- A test fails when it raises an error (a failed `assert`, a failed command) or
  calls `exit`. The exit status is 1 if any test failed.
- Tests share the file's variables.
- `assert(cond, message = null)` works anywhere, not only in tests.
- The block is recognised only as `test "name" {` on one line at the top level,
  with no `$` in the name. `test -d dir` and `test "$a" = b` are the program
  `test`, as always.
- Tests in imported files are not run.
- `testing.skip(reason)` ends a test as skipped (`skip name (reason)`); the
  summary then ends `, N skipped`, and the status stays 0.

More options go with `--test`, one at a time:

- `--filter=TEXT` runs only the tests whose name holds the text:
  `dksh --test --filter=double script.dksh`.
- `--times` adds the time each test took to its line.
- `--memory` adds the change in live memory (what the test left in use).
- `--gc-stress=N` frees unused memory every `N` allocations while the tests run.
  It is for finding faults in dksh itself.
- `--json` prints the results as one document for programs:
  `{tests: [{name, status, seconds, error?, reason?}], passed, failed, skipped}`.
  The tests' own output then goes to standard error.

- The `testing` group has checks that show their values (`testing.eq`,
  `throws`, `approx`, `matches`), temporary files, snapshots, `bench` and
  memory checks: see the language reference, "Checks and report lines for
  tests", and the chapter Tests in the scripting guide.


### The debugger

*In short:* `dksh --debug script.dksh` runs the script one step at a time, so
you can look at the variables when it goes wrong.

Use it when a script prints the wrong thing and you cannot see why. A *debugger*
stops the script at a place you choose (a *breakpoint*), lets you look at the
variables there, and then runs it on line by line. It stops before the first
statement. A call to `debug.breakpoint()` in a script stops at that line, with
or without `--debug`. The commands are the ones gdb and lldb use, so practice
carries over.

The line shown at a stop is the one **about to run**.

A worked session. This script should print 20, and prints 16 (try it: save it
as `average.dksh`). The text after each command below is a note for you; do not
type it:

```dksh
# average.dksh
fn total(numbers) {
	var sum = 0
	for (i in 1..len(numbers)) {
		sum += numbers[i]
	}
	return sum
}

fn average(numbers) {
	var t = total(numbers)
	return t / len(numbers)
}

print("${average([10, 20, 30])}\n")
```

```
$ dksh --debug average.dksh
dksh debugger. "help" lists the commands, "q" quits.
top level at average.dksh:15
15	print("${average([10, 20, 30])}\n")
(dksh) b total                     break when total() is called
Breakpoint 1 at average.dksh:3
(dksh) c                           continue to it

Breakpoint 1, total() at average.dksh:3
3	    var sum = 0
(dksh) bt                          how did we get here?
*#0   total() at average.dksh:3
 #1   average() at average.dksh:11
 #2   top level at average.dksh:15
(dksh) n                           run this line
4	    for (i in 1..len(numbers)) {
(dksh) n
5	        sum += numbers[i]
(dksh) p i                         the first index should be 0
1
(dksh) p numbers[0]                so this 10 is never added
10
(dksh) finish                      run the rest of total()
average() at average.dksh:12
12	    return t / len(numbers)
(dksh) p t                         50, not 60
50
(dksh) q
```

The loop starts at 1 instead of 0, so the first number is never added: 20 + 30
is 50, and 50 / 3 is 16. The fix is `for (i in 0..len(numbers))`. (`bt` marks the
call you are looking at with `*`.)

*If it does not work:* without a terminal, `--debug` stops with `dksh: --debug
needs a terminal, or --ex COMMAND to give it commands`; give it `--ex` commands
(see [Debugging without a terminal](#debugging-without-a-terminal)). `b nosuch`
answers `Breakpoint 1 (nosuch) is pending: no code loaded so far matches it.`:
the name is spelled wrong, or lives in a file that is not read yet. `b 99` past
the end of the file says `There is no code at or after line 99 of that file.`

| Command | Long form | Does |
|---|---|---|
| `s [N]` | `step` | run to the next line, going into calls |
| `n [N]` | `next` | run to the next line, stepping over calls |
| `until [LINE]` | `u` | like `next`, but a loop that turns back is not run again; with a line, run to it (or until the call returns) |
| `finish` | | run until the current function has returned |
| `c` | `continue` | run until a breakpoint |
| `b 12`, `b lib.dksh:3`, `b load`, `b Disk.free` | `break` | set a breakpoint on a line or a function |
| `b WHERE if COND` | | stop there only when `COND` is true |
| `b WHERE do EXPR` | | a trace point: show `EXPR` each time and go on |
| `tbreak WHERE` | `tb` | a breakpoint that is deleted when it is hit; takes `if` and `do` too |
| `watch NAME` | | stop when the variable `NAME` changes |
| `d [N]` | `delete`, `breakpoint delete` | delete one breakpoint or watch, or all |
| `info breakpoints` | `i b`, `breakpoint list` | list them, the watches too |
| `display EXPR`, `undisplay [N]` | | show `EXPR` at every stop; stop showing it |
| `info display` | | list the displays |
| `set follow-fork child\|parent` | | stop in the processes that `$( )`, `\|`, `subshell` and `&` start (see [Following forks](#following-forks)) |
| `bt` | `backtrace`, `where` | the calls that led here; `#0` is the current one |
| `f N`, `up`, `down` | `frame N`, `frame select N` | choose which call to look at |
| `p EXPR` | `print` | show a value; `p x = 5` changes a variable. An array of records is a table, a long record a list of its fields |
| `info locals` | `frame variable` | the variables of the chosen call |
| `l`, `list 40`, `list load` | `list` | show source; `->` marks the current line |
| `shell CMD` | | run a command, with the call's variables |
| `help` | `h` | list the commands |
| `q` | `quit`, Ctrl-D | end the script at once |

An empty line repeats the last command, so after one `n`, Enter steps on.

### Conditions, trace points, watches and displays

A breakpoint can carry a condition, `if`, and an expression to show, `do`:

```
(dksh) b total if len(numbers) == 0       stop only for an empty list
Breakpoint 1 at average.dksh:3 if len(numbers) == 0
(dksh) b 5 do sum                         show sum each time, never stop
Breakpoint 2 at average.dksh:5 do sum
(dksh) tbreak average                     stop once, then forget it
Temporary breakpoint 3 at average.dksh:11
```

- The condition is an ordinary expression, evaluated in the call that reaches
  the line, and it must be true or false. A condition or a `do` expression that
  does not parse is refused when you set it. One that raises an error when it
  runs **stops** there and says why, so a mistake in it cannot make the
  breakpoint silently never fire.
- A trace point shows `Trace 2, average.dksh:5: sum = 20` and goes on. It is the
  one way to log a value without editing the script; `-x` logs commands.
- `watch NAME` looks at a variable of the chosen call before every statement and
  stops when its value has changed, with the old and the new value. It stops
  at the statement **after** the one that changed it (the debugger works a
  statement at a time), and it ends with the call (`Watchpoint 2 (sum)
  deleted: the call it watched has ended.`). A file-level variable is watched
  for the whole run. `NAME` is a variable that exists now: `watch sum` before
  `var sum = 0` has run is refused. A watch slows the script down, since every
  statement compares the value.
- `display EXPR` shows `1: sum = 50` at every stop, in the call that stopped. An
  expression that fails shows `<error: ...>` there, for example after the call
  that has the variable returns.
- `until` is `next` that does not turn back: at the last line of a loop body it
  goes on to the first line after the loop. `until 40` runs to line 40 of the
  current file, or until the current call returns.

- `p` and `shell` see the variables of the frame chosen with `frame`.
- `q` ends the script as killing it would: no `defer`, `finally` or `trap`
  runs. At the shell prompt it abandons the command and keeps the shell; the
  command's `defer` and `finally` do run.
- Ctrl-C while the script runs stops it where it is. A program it is waiting
  for is interrupted as usual.
- Under `--debug`, an error that nothing catches stops the debugger before dksh
  exits, so `bt`, `frame` and `p` show the variables as they were. `defer` and
  `finally` have already run by then. `c` or `q` leaves.
- The debugger reads and writes the terminal, so redirecting the script's input
  or output does not disturb it. Without a terminal, `--debug` is an error
  unless it is given its commands with `--ex` (see
  [Debugging without a terminal](#debugging-without-a-terminal)), and
  `debug.breakpoint()` does nothing; so does a `debug.breakpoint()` in a script whose
  standard input and standard error are both redirected.
- `$( )`, the steps of a `|` pipeline, `subshell` and `&` run in separate
  processes. By default the debugger does not stop in them, and says so when it
  would have; `set follow-fork child` makes it stop (see
  [Following forks](#following-forks)).
- `--debug` before the script name is the debugger. After it, it is the
  script's own option (`cli.parse` gives every script `--debug`).

### Debugging without a terminal

`--ex COMMAND` gives the debugger its commands on the command line, so a script,
a test or a program can drive it. Repeat it for each command, in order:

```sh
dksh --debug --ex 'b total if len(numbers) == 3' --ex c --ex bt --ex 'p numbers' average.dksh
```

- No terminal is needed. The debugger talks on **standard error**, and each
  command is shown after the prompt, so a log reads like a session. Standard
  output stays the script's own.
- The commands are used one at a time, over all the stops: `c` goes on to the
  next stop and the next command is read there. When the commands are used up
  while the script is stopped, the script is ended as `q` ends it (status 1)
  and the debugger says so. To run the script to its end, finish with `c`; the
  debugger ends with the script if nothing stops it again.
- `-ex` is not the spelling: `-e` and `-x` are options of their own, and
  `-ex` would mean both.
- A process that `set follow-fork child` follows has its own copy of the
  commands that were left, as it has its own copy of everything else.

`--json` makes everything the debugger says a JSON object on a line of its own,
with or without `--ex` (without it the commands are typed or piped to the
terminal as usual, and each `{"event":"prompt"}` marks the moment the debugger
is ready for one). `dksh --debug --json --ex ... script` is meant for programs;
each line has an `event`:

| `event` | When | Other keys |
|---|---|---|
| `start` | the debugger begins | `version`, `pid` |
| `stop` | the script has stopped | `reason`, `pid`, `function`, `class`, `module`, `label`, `file`, `line`, `source`, `selected`, `frames`, `locals`, `displays`, and `breakpoint`, `note`, `watch`, `message` and `code` where they apply |
| `frame` | `frame`, `up` or `down` chose another call | the same as `stop`, without `reason` |
| `backtrace` | `bt` | `selected`, `frames` |
| `locals` | `info locals` | `locals` |
| `value` | `p EXPR` | `expression`, `type`, `value`, `text` |
| `breakpoint`, `watchpoint` | `b`, `tbreak` or `watch` set one | `number`, `spec`, `temporary`, `condition`, `action`, `hits`, `pending`, `places` |
| `breakpoints` | `info breakpoints` | `breakpoints` |
| `trace` | a `do` breakpoint was passed | `breakpoint`, `file`, `line`, `expression`, `value`, `text` |
| `output` | any other command printed text | `command`, `text` |
| `note` | something said outside a command | `text` |
| `prompt` | the debugger waits for a typed command (not with `--ex`) | |
| `exit` | the script ended, or `q` | `status`, `reason` (`ended` or `quit`) |

`reason` of a `stop` is `step`, `breakpoint`, `call` (a `debug.breakpoint()` in the
script), `interrupt`, `watch` or `error`. `frames` lists the calls innermost
first, each with `index`, `function` (null at the top level), `class`, `module`,
`label`, `file` and `line`; `locals` lists `name`, `type` and `value` of the
chosen call. A `value` is JSON: strings, numbers, booleans, null, arrays and
maps as they are, an object as `{"class": ..., "fields": {...}}`, and what JSON
cannot hold (a function, a date) as its text.

### Crash dumps

`--dump-on-error=FILE` writes a JSON file when an error that nothing catches ends
the script, after the error has been reported as usual. It holds the error (message, code, file and line),
the calls with their variables, and the text of the source files, so that it can
be looked at later, on another machine, or attached to a bug report:

```sh
dksh --dump-on-error=crash.json deploy.dksh
dksh --postmortem crash.json
```

`--postmortem FILE` opens the dump with the debugger's commands: `bt`, `frame`,
`up`, `down`, `p`, `info locals` and `list`. Nothing runs, so `step`, `next` and
`finish` say so, and `shell` and an assignment in `p` are refused; `c` or `q`
leaves. Values come back as the data they were saved as: a function in a
variable shows as its text. `--dump-on-error` also works under `--debug`.
`--ex` and `--json` work with `--postmortem` as they do with `--debug`.

### Following forks

`$( )`, the steps of a `|` pipeline, `subshell` and `&` run dksh code in a
forked process. `set follow-fork child` makes the debugger stop in those
processes too, at their breakpoints and when you `step` into them:

```
(dksh) set follow-fork child
(dksh) b 8
(dksh) c
[process 4021, started by the script]

Breakpoint 1, top level at fork.dksh:8
8	    a += base
(dksh pid 4021) p a
```

- The prompt names the process (`(dksh pid 4021)`) while you are in a child. `c`
  lets that process go on and the script's run continues; `q` ends that
  process only, with status 1.
- Several processes that stop together (the steps of a pipeline) take turns at
  the terminal.
- `next` and `finish` in the parent step over a child, as they step over a call.
- Each process has its own copy of the debugger's state from the moment it is
  forked: a breakpoint set inside a child is not set in the parent, and one set
  in the parent afterwards is not in a child already running.
- Only dksh code in the child can be stopped in: a program that `$(echo hi)` or
  a pipeline runs is not dksh. A `&` job under job control is not in the
  foreground of the terminal and cannot read it; the debugger says so and the
  job goes on.

Differences from gdb and lldb: the script is already started at the first
prompt (there is no `run`), a loop's `for` or `while` line is stopped at once
and not on every pass, and `n` or `finish` stop at the next line that runs, even
if that is further up than the caller.

### Debugging from an editor (DAP)

*In short:* an editor can start `dksh --dap` for you, and then you set
breakpoints by clicking in the margin of the editor. You never type
`dksh --dap` yourself.

*DAP* is the Debug Adapter Protocol, the common language that editors use to
talk to debuggers. It does the same job as `dksh --debug`, with buttons. For
Neovim (with nvim-dap) the whole setup is this, in `init.lua`:

```lua
local dap = require("dap")
dap.adapters.dksh = { type = "executable", command = "dksh", args = { "--dap" } }
dap.configurations.dksh = { {
  type = "dksh", request = "launch", name = "Debug this file",
  program = "${file}", cwd = "${workspaceFolder}",
} }
```

The VS Code extension registers the debugger itself; Helix is in
[editors/](../editors/README.md). Then put a breakpoint on a line and start
"Debug this file".

The rest of this section is the detail: what the editor can do, the launch
settings, and the limits.

`dksh --dap` speaks the [Debug Adapter Protocol](https://microsoft.github.io/debug-adapter-protocol/)
on standard input and output, so that an editor can show gutter breakpoints,
the calls, the variables and a watch list, and step with buttons. It is the
same debugger as `--debug`, reached through a different door, and it is not tied to
one editor: VS Code and its open source builds, Neovim (nvim-dap), Helix and
others start it. The editor sets it up (see [editors/](../editors/README.md));
you do not run it by hand.

The editor sends a *launch request*, not a script on the command line:

```json
{"type": "dksh", "request": "launch", "program": "${file}",
 "args": ["--days", "3"], "cwd": "${workspaceFolder}",
 "env": {"LEVEL": "debug"}, "stopOnEntry": false}
```

| Setting | Meaning |
|---|---|
| `program` | the script to run (required): a string. A relative name is looked for in `cwd` if that is given, else in the folder the adapter was started in (the editor's workspace) |
| `args` | its arguments, a list of strings (default: none): its `args`. Anything else is refused |
| `cwd` | the directory to run in, a string. Default: the folder the script is in, not the editor's workspace |
| `env` | variables to add to its environment: a map of strings |
| `stopOnEntry` | `true` or `false`: stop before the first statement; `false` by default. Anything else is refused |
| `noDebug` | `true` or `false`: run without stopping, breakpoints are ignored; `false` by default. Anything else is refused |
| `followChildren` | `true` or `false`: open a session for a child process that stops (see below); `true` by default, and only for an editor that can start sessions |

A launch request that cannot be used is answered with an error that says which setting is wrong and why
(`launch "args" is a list of strings, such as ["one", "two"], not string`, `launch "program" /x/y.dksh is not a
file that can be read`, `launch "cwd" /nope cannot be entered: ...`), and the editor shows it. Nothing is started.

**Where the script runs.** Without `cwd` the script runs in its own folder: `launch` with `program:
"${file}"` and no `cwd` makes `pwd`, `open("data.txt")` and relative paths in the script mean the folder of the
script, as when you run it by hand from there. A script that wants the workspace asks for it with `"cwd":
"${workspaceFolder}"`. (Before 0.16.0 the script ran in the folder the adapter was started in.)

What the editor can do:

- **Breakpoints** on lines, with a *condition* (a dksh expression, as in
  `b WHERE if CONDITION`) and a *log message* (`i is {i}` writes the text with
  each `{expression}` filled in, and the script goes on). A breakpoint on a line
  with no code moves to the next line that has some, and the editor is told. They
  can be changed while the script runs.
- **Function breakpoints**: a function or `Class.method` name.
- **Data breakpoints**: while the script is stopped, a variable of a call or of the file (in the
  Variables panel, "Break when value changes") stops the script after the statement that changes it, as
  `watch` does. A field of a map or an item of a list cannot be watched, and a watch ends with the
  call that owns the variable.
- **Exceptions**: "Uncaught errors", on by default, stops where an error that
  nothing catches ends the script, with its calls and variables as they were.
  *exceptionInfo* gives the error message and code.
- **Stepping**: continue, step over (`next`), step in (`step`), step out (`finish`),
  and pause.
- **Looking**: the call stack; for each call its *Locals* and *Globals* (a
  top-level frame has one scope, *Variables*); arrays, maps and objects expand,
  and long arrays are fetched in pages; hovers and watch expressions are dksh
  expressions evaluated in the chosen call; the debug console takes an
  expression or an assignment, as `p` does; *setVariable* changes a variable, an
  array element, a map entry or a field.

What the script writes to standard output and standard error reaches the editor
as *output* events (so it shows in the debug console), and its standard input
is empty: nothing a script prints can disturb the protocol. When it ends the
editor gets *exited* with its status, then *terminated*.

**Child sessions.** `$( )`, a `|` step, a `subshell` and a `&` job run in processes of their own. When the
editor says it can start debug sessions (`supportsStartDebuggingRequest` in its `initialize`: VS Code, nvim-dap
and others do), a child that reaches a breakpoint, a `debug.breakpoint()` or a step does not just pass: it asks the
editor for a session of its own, with a `startDebugging` request for an `attach` configuration

```json
{"type": "dksh", "request": "attach", "name": "dksh child 4711", "childPipe": "c4711-1", "token": "…"}
```

and waits up to 30 seconds. The editor starts another `dksh --dap`; that one answers `initialize`, sees
`childPipe` in the attach request, and only passes bytes between the editor and two named pipes that the child
made in `/tmp/dksh-dap-UID` (a directory that is yours and closed to others; the pipes are removed as soon as
the session is up, and `token` is checked, so no other program can take the session). The child then answers the
editor on its own session: its stops, its call stack (the first process's calls above it, as they were when it
forked), its variables, `evaluate`, `next`, `stepIn`, `stepOut` and `continue` work as in the first session, and the
session ends with the child (*exited*, *terminated*). `disconnect` in a child session lets that child go on
without a session; `terminate` ends it. A child inside a child asks through the session it belongs to. A child
that never stops opens nothing. A child that cannot get a session (the editor did not answer, the token was
wrong) goes on without stopping, and the first session's debug console says why. Without
`supportsStartDebuggingRequest`, or with `"followChildren": false`, a child does not stop, as before, and the
console says so once.

Limits:

- One thread per session. What a child prints still reaches the first session's debug console. A child's session
  looks at the editor's requests only when the child is stopped: *pause* and breakpoint changes made while it runs
  take effect at its next stop.
- While the script runs, the adapter looks at the editor's requests every 256
  statements, and at once while the script waits for a program, `sleep` or a `$( )`
  (see "Ending a session" below). Setting breakpoints, `pause` and stopping work then.
- Displays and `until` are commands of the terminal debugger; the editor's watch list is
  evaluated at each stop instead.
- It starts a script; it cannot attach to one that is running.
- Hit counts, the script's standard input and breakpoints in files not yet
  read are under "Known limits" below.

**Ending a session.** `disconnect`, `terminate`, the editor closing its end (standard input), SIGTERM,
SIGINT and SIGHUP of the adapter, and the end of the script all do the same: the request is answered first,
then every program the script started (a `sleep 300`, a `$( )`, a `&` job) gets SIGTERM, whatever is left a
second later gets SIGKILL, the reader process of the output goes, the editor gets *exited* and *terminated*
(`terminate`), and the adapter exits. This works while the script is blocked in a program or in `sleep(...)` too:
the adapter looks at the editor within a tenth of a second, whatever the script is doing. The adapter leads a
process group of its own and the script's programs are in it; a program that leaves the group (`setsid`) is not
reached. On Linux every process the script starts also asks the kernel for SIGKILL when the adapter dies without
running any code (killed with SIGKILL, a crash); on FreeBSD, NetBSD, OpenBSD and macOS that cannot be asked, so
only the reader process ends then, and a program the script was waiting for may live on. Exit status of the
adapter: 1 after `disconnect` or `terminate`, 128 plus the signal number after a signal, 0 after a normal end.

**`pause`.** While the script runs statements, `pause` stops it at the next one (*stopped*, reason `pause`).
While it waits for a program or a `sleep` there is no statement to stop at, and a running program cannot be
stopped without ending it. `pause` is then answered (success) and the debug console says "the script is waiting
for a program or a sleep, which cannot be stopped from here"; the script stops at its next statement, when the
program is done. To end the program, use Stop (`terminate`) or Disconnect.

**Hovers.** A hover (`evaluate` with context `hover`) never changes anything: it accepts names, numbers, strings
without `${ }`, fields, indexing and operators (`sum + n * 10`, `data.items[i + 1]`, `a == b`), and refuses
calls, assignments (`=`, `+=`), `$( )` and anything else with the error "hover shows names, fields, indexing and
operators only". The debug console (`repl`) and the watch list evaluate anything, with the side effects it has;
a watch expression that calls a function runs it at every stop.

**Frames and threads.** A frame is named after its function (`total()`, `Account.deposit()`); a function with no
name is `fn`. There is one thread, with id 1; `stackTrace` for any other id, or without one, is an error.

**Known limits.**

- *The script cannot read standard input.* Under the debugger standard input belongs to the editor (the protocol
  runs on it), so the script's own standard input is `/dev/null`: `input()` gives `null` and `$(cat)` gives an
  empty string, with no error and no prompt. To run a script that reads input, use the editor's Run command
  without debugging (a terminal run of `dksh script.dksh`, which has your terminal), or `dksh --debug` in a
  terminal, or give the data in a file the script opens.
- *Hit counts are not supported.* A breakpoint's `hitCondition` is ignored, and the adapter says so with
  `supportsHitConditionalBreakpoints: false`. Use a condition with a counter in the script instead:
  `if (count == 5)`, or `b LINE if i == 4` in the terminal debugger.
- *Breakpoint verification is optimistic.* `setBreakpoints` for a file the script has not loaded yet (an imported
  module, or any file before the script starts) answers `verified: true` at once, because dksh cannot know
  where the code is until it reads the file. When the file is read, a `breakpoint` event (reason `changed`)
  gives the line the breakpoint really sits on (a line with no code moves to the next one that has some) or,
  with `verified: false` and a `message`, says why it cannot be set (no code at or after the line). Watch the
  editor's gutter: a breakpoint that was drawn solid may turn hollow with that message.

**If it does not work:** if a debug session hangs on Stop, update to 0.16.0 (before it, a script blocked in `sleep` or
a program was not interrupted and its programs outlived the adapter); `ps -o pid,pgid,args --forest` shows
what is left. "launch ... is refused" messages name the setting. A script that behaves differently under the
editor than by hand usually differs in the folder it runs in (see "Where the script runs"), in standard input
(above), or in its environment (`env` in the launch request is added to the editor's).

### Tracing, coverage and profiling

*In short:* `-x` shows each command as it runs, `--coverage` shows which lines
never ran, `--profile` shows where the time went.

Three options watch a script run. None of them changes what it does, and none
costs anything when it is not given.

**`-x` and `--trace`.** `-x` writes `+ file:line function: command` before each
command (see [Starting dksh](#starting-dksh)). `--trace=FORMAT` chooses the form:

| Format | Writes |
|---|---|
| `text` | the same as `-x` |
| `calls` | `-x`, and a line when a function is called and when it returns |
| `json` | one JSON object a line, for programs to read |

```text
$ dksh --trace=calls total.dksh
> total.dksh:6 total([1,2,3])
< total returned 6 (33µs)
6
```

(`total.dksh` defines `total(xs)` and calls it on line 6. The trace goes to
standard error and the script's own output to standard output, so they may come
in either order on a terminal. Times differ on every run.)

In `json` each command is written **after** it has finished, with how long it
took and its status. The objects:

| `event` | Fields |
|---|---|
| `command` | `time` (Unix seconds), `file`, `line`, `function` (the function it ran in, or `null`), `command` (the words after expansion), `env` (variables set for this command only, when there are any), `kind` (`external`, `builtin`, `function` or `missing`), `duration` (seconds), `status` |
| `call` | `time`, `function` (`name`, or `Class.name`), `file` and `line` of the call, `args` (as JSON; a long value is shortened to its type), `depth` |
| `return` | `time`, `function`, `duration`, `value`, `error` (true when it ended in an error, and then `value` is `null`), `depth` |

The steps of a `|` pipeline run together, so each one's `duration` is the time
of the whole pipeline. A command in `$( )`, a `|` step or a `subshell` is
traced too: it is a process of its own, and writes its own lines.

The trace goes to standard error. Set `DKSH_TRACE_FILE` to a file name and every
trace (`-x`, `set -x`, `--trace`) is appended to that file instead, so that a
script's own error output stays clean:

```sh
DKSH_TRACE_FILE=run.jsonl dksh --trace=json deploy.dksh
```

**`--coverage`** runs the script and then says which lines did not run. With
`--test` it runs the tests, so it shows what they leave untested. A line counts
when a statement starts on it; the script and every file it imports are
measured, the shell's own scripts are not.

```dksh file=cover.dksh
fn sign(n) {
	if (n < 0) {
		return -1
	}
	return 1
}

print("${sign(5)}\n")
```

```sh run
dksh --coverage cover.dksh 2>&1
```

```output
1
coverage:
  cover.dksh: 4 of 5 lines (80%)
    not run: 3
```

`--coverage=report.json` writes JSON instead: `files` (each with `file`,
`lines`, `covered`, `percent`, `executed` and `missed`, the last two lists of
line numbers) and a `total`.

**`--profile`** runs the script and then writes where the time went: for each
function the number of `calls`, `total` time (from call to return; a function
that calls itself is counted once) and `self` time (without the functions it
called), and for each program it ran the calls and the time. The table is
sorted by self time and holds the 25 longest. `--profile=profile.json` writes
all of it as JSON (`total`, `functions`, `stacks`, `commands`). `stacks` is the self
time by call path (`main;outer;inner`); `tools/flame.dksh` turns it into the
folded form that flame graph tools read (see `docs/profiling.md`).

```text
$ dksh --profile build.dksh
profile: 2.5ms in all

function    calls      total       self
total           1       12µs       12µs

command    calls      total
cat            1      1.3ms
```

Limits: the reports of `--coverage` and `--profile` are written when the
script ends, by `exit` too, but not when it is killed. Work done in a separate
process (`$( )`, a `|` step, `subshell`, `&`) is not measured: only the time the
shell waited for it shows. The three go with a script or `-c`, not with `-n`,
`--tree`, `--dump-ast`, `--flowchart` or the prompt.

### Flowcharts

*In short:* `dksh --flowchart script.dksh` draws what the script can do as
boxes and arrows, without running it. Use it to understand a script you did
not write, or to check that your own branches go where you meant.

`dksh --flowchart script.dksh` draws what a script can do, without running it:
one chart for the top level, and one for each function, method and `test`
block. `--flowchart=svg` writes the same charts as one SVG picture, and
`--function=NAME` (or `Class.method`) draws just one.

```dksh
# deploy.dksh
fn deploy(dir) {
	if (!isDir(dir)) {
		error("missing ${dir}")
	}
	cp -r $dir /srv
}
```

```
$ dksh --flowchart --function=deploy deploy.dksh
== fn deploy(dir)    line 2
   ( start )
        |
3  < if (!isDir(dir)) >- no -------+
        | yes                      |
4    [ error("missing ${dir}") ]---|--+
                                   |  |
        v<-------------------------+  |
6  [ cp -r $dir /srv ]                |
        |                             |
   ( return )                         |
                                      |
        v<----------------------------+
   ( error, to the caller )
```

How to read it:

- Boxes are in source order, indented by nesting, with their line numbers.
  `[ ]` is a step, `< >` a choice, `( )` a start or end, `{ }` a boundary such
  as `try`, `finally` or deferred cleanup.
- A `|` under a box leads straight on to the next one. A line to the right is a
  jump: follow it up or down to the `v<` where it arrives, as with the jump
  arrows beside a disassembly. `^` marks one that goes back up. Lines that only
  cross do not connect.
- `try` has an `error` way out because anything inside it can fail. Elsewhere
  only `error()`, `exit` and `catch` blocks are drawn: every command can also
  fail and stop the script.
- `finally` and `defer` are on every way out of their block, and then lead on
  to where each way was going.
- Long text is cut with `...`. Anonymous functions, expressions such as
  `a ? b : c`, and imported files are not opened up.

```
$ dksh --flowchart=svg script.dksh > script.svg
```

#### The SVG picture: shape and calls

The SVG has one framed block for each function, and a line from every call to
the start of the function it calls, so you can follow a run from the top of the
script into the functions it uses.

**Shape.** By default the blocks are in one column, which for a big script is a
very long picture. `--ratio=W:H` lays them out in columns instead, in the
order they come in the script (down each column, then on to the next), so that
the picture is as near as it can be to that shape:

```
$ dksh --flowchart=svg --ratio=16:9 game.dksh > game.svg      # for a slide
$ dksh --flowchart=svg --ratio=paper game.dksh > game.svg     # A4 across
$ dksh --flowchart=svg --columns=3 game.dksh > game.svg       # three columns
```

`16:9`, `4:3`, `1:1` and any `W:H` work, and so do the names `slide` (16:9) and
`paper` (A4 across). `--ratio` and `--columns` are only for `--flowchart=svg`:
the text drawing has no shape to fit, and the `edges` form is not a picture.

**Calls.** Each connector leaves the box that makes the call, runs along the
free lanes between the blocks, and ends with an arrow at the `start` of the
function called. The colour is the caller's, and the legend at the top names
them:

- a solid line is a call of a function of the script, by name (`f(x)`, or a
  command word such as `deploy`);
- a dashed line passes a function as a value, as a callback: `map(items, double)`;
- a dotted line is a call through a variable that holds a function (`var f =
  double`, then `f(1)`) or a method of an object, which can be any class that
  has one, up to three;
- a thicker line is recursion: a function calling itself;
- the top level (the script itself) comes first and has an arrow into its start.

Hover over a line in a browser to see who calls whom, and at which line.
`--calls=numbers` numbers the connectors in the order a run first meets them,
going into each function the first time it is called. `--calls=off` draws the
blocks only.

Programs and built-in commands are not functions of the script, so a call of
`ls` or `print` has no connector; the box shows the command itself. Calls
inside an anonymous function are drawn from the box that makes the function.
`--flowchart=edges` lists the same calls as text, after each chart's own edges:
`call NODE KIND FUNCTION`, where KIND is `direct`, `callback` or `indirect`
(with the number before the function when `--calls=numbers`). The ASCII drawing
shows boxes only.

### Other tools

**Syntax and names:** `dksh -n script.dksh` reads the script and looks up its
names without running anything. It catches syntax errors, undefined variables, `super.init`
omissions and warns about shadowed variables.

**What actually ran:** `dksh -x script.dksh` prints each command to stderr
after expansion, with arguments quoted so word boundaries are visible:

```dksh
# trace.dksh
var f = "a b"
echo $f "it's" | tr a-z A-Z
```

```
$ dksh -x trace.dksh
+ trace.dksh:3: echo 'a b' 'it'\''s'
+ trace.dksh:3: tr a-z A-Z
A B IT'S
```

Inside a function the line also names it: `+ trace.dksh:2 backup: ls /nope`.

**How it was parsed:** `dksh --tree script.dksh` draws the syntax tree, with
`[line:col]` on statements:

```
$ dksh --tree -c 'var x = 1 + 2'
Program
`-- var x   [1:1]
    `-- +
        |-- 1
        `-- 2
```

`--dump-ast` prints the same thing as compact S-expressions. Neither format is
stable; they are for debugging the language itself.

## Formatting scripts

*Formatting* a script means tidying its layout so that it is easy to read:

```sh
dksh fmt script.dksh
```

The file is rewritten in place with:

- one tab of indentation for each level of `{ }`;
- the opening brace on the line of what opens it;
- one space around operators such as `==` and `+`;
- no spaces at the ends of lines.

It changes layout only. **Commands, strings and comments are left exactly as you
wrote them**, and so are your line breaks, so formatting an existing script
changes little. So write `if` blocks on several lines yourself.

To see what would change without changing anything, add `--diff`. Here is an
untidy script:

```dksh file=messy.dksh
fn pick(x)
{
if (x==1) {return "one"}
else
{
return "many"   # keep this
}
}
ls   -la  |  grep  x   > out.txt
```

```sh run
dksh fmt --diff messy.dksh
```

```output
--- messy.dksh
+++ messy.dksh (formatted)
@@ -1,9 +1,6 @@
-fn pick(x)
-{
-if (x==1) {return "one"}
-else
-{
-return "many"   # keep this
-}
+fn pick(x) {
+	if (x == 1) { return "one" } else {
+		return "many"   # keep this
+	}
 }
 ls   -la  |  grep  x   > out.txt
```

In that output a line with `-` is the old one and a line with `+` the new one.

The other forms:

- `dksh fmt FILE...` rewrites each file you name and prints nothing.
- `dksh fmt -` reads standard input and writes the result to standard output.
- `dksh fmt --indent=4 FILE` indents with 4 spaces per level instead of a tab
  (any number from 1 to 8).
- `dksh fmt --check FILE...` changes nothing and names the files that would
  change, with exit status 1. It suits an automatic check before publishing.

Without `--indent`, the nearest `.editorconfig` file is read, so that your editor
and the formatter agree (`indent_style`, `indent_size`, `tab_width`; sections
`[*]`, `[*.dksh]`, `[*.{dksh,sh}]`). Standard input has no file, so none is
looked up. A syntax error exits 2 and leaves the file alone. The rules, the exit
statuses and editor setup are in [The dksh style](style.md).

## Editors

`dksh --lsp` is a language server (and `dksh --dap` a debugger for
editors: see [Debugging from an editor](#debugging-from-an-editor-dap)): errors and warnings as you type, completion,
hover and signature help, go to definition, document symbols, formatting (the
same as [`dksh fmt`](#formatting-scripts)) and quick fixes for the names the
language dropped (`$?`, `filter`, `contains`, `substr`). It never runs
anything in the file. Setup for Neovim, Helix and VS Code, syntax, indent and
filetype files for Vim and Neovim (installed to `share/vim/vimfiles`), a
tree-sitter grammar with queries for Neovim's nvim-treesitter, and
highlighting for Microsoft Edit, are in [editors/](../editors/README.md).

### The language server

*In short:* point your editor at the command `dksh --lsp`, and it shows errors
as you type, completes names and shows help on hover. Nothing in your file is
run.

A *language server* is a program an editor starts to learn about a language.
For Neovim 0.11 or later this is the whole setup, in `init.lua`:

```lua
vim.filetype.add({ extension = { dksh = "dksh" } })
vim.lsp.config("dksh", { cmd = { "dksh", "--lsp" }, filetypes = { "dksh" } })
vim.lsp.enable("dksh")
```

Helix and VS Code are in [editors/](../editors/README.md); the VS Code extension
starts the server itself. Then open a file with a mistake. With

```dksh skip=mistake-on-purpose
var a = 1
print(b)
```

the editor underlines `b` and shows `undefined variable `b``, with the code
`E0001`; `dksh --explain E0001` says more. These are the same errors and warnings as `dksh -n`.

The rest of this section is for people who set the server up or write an
editor plugin: first the problems and their fixes, then what it answers, then
its exact behavior.

**If it does not work.**

- *No hover or completion for an imported name.* The file was not found (look for the `E0021` diagnostic: a bare
  name is searched only in the library directories, write `./name` for a file beside yours), or it is over
  4 MiB, or `XDG_DATA_DIRS` in the editor's environment differs from your shell's.
- *"is not `pub`".* Put `pub` before the declaration in the imported file (a `pub` value must be `const`).
- *A false report.* The checks name a call only when the function is declared once; send the
  file as a bug if one is wrong.
- *Nothing works after an error.* Look at the first diagnostic: the editor shows the first error of up to 20; fix
  that one, as later lines may be read through a repair.
- *The editor says the server did not start.* Run `dksh --version` in the terminal the editor was started from:
  the editor must find `dksh` in its own `PATH`, which can differ from your shell's.
- *Run it by hand* to see what an editor sees: `dksh --lsp` waits for framed JSON on standard input;
  `tests/lsp.py` in the source drives it the way an editor would.

#### What the server answers

The server speaks JSON-RPC 2.0 with `Content-Length` framing on standard input and output, and
takes no other option or file: an editor starts it as `dksh --lsp`. It reads each document the editor
sends (the whole text, on every change), parses it and answers; the files a document
imports are read and parsed, never run. Positions are UTF-16 code units, as the protocol says.
`serverInfo.version` is the version of the build (`dksh --version`).

| Capability | What it does |
|---|---|
| diagnostics | the errors and warnings of `dksh -n`, with their codes (`E0001`...), a `help:` line when there is a fix, and the checks of imports and calls below |
| `hover` | the declaration of a name of the file, of `alias.name` in an imported file (with the comment lines above it), of a method of an instance (`d.bark`, `self.m`), and the help text of a built-in |
| `definition` | where a name of the file is declared; the other file and line for `alias.name`; the top of the file for the alias itself |
| `references`, `documentHighlight` | the uses of a name that resolve to the same declaration, in code only (not comments or plain text) |
| `documentSymbol` | functions, classes with their members, enums, variables, constants and imports |
| `completion` (triggers `. $ > / - "`, with `completionItem/resolve`) | see below |
| `signatureHelp` (triggers `(` and `,`) | the parameters of a function of the file, of `alias.name(` in an imported file, of a method (`d.m(1,`) and of a built-in; the active parameter follows the commas |
| `formatting` | the same as `dksh fmt`; follows the editor's tab setting |
| `codeAction` (`quickfix`) | the names the language dropped: `$?` becomes `status`, a call of `filter` becomes `where`, `contains` becomes `in`, `substr` becomes a slice |

**Completion** depends on where the cursor is:

| Place | Offered |
|---|---|
| start of a statement | names of the file (nearest first), keywords, built-in functions, libraries, commands, programs of `PATH` that start with what you typed |
| a value (after `=`, in `( )`, `[ ]`, `${ }`) | names, `true false null`, functions, libraries |
| the first word of a command inside `$(`, or after a plain `|` | functions of the file, builtin commands and programs; never keywords or files |
| after `\|>` | stages, then functions |
| after `alias.` | the `pub` names of the imported file |
| after `object.` | fields and methods of the class (parents included), the keys of a map literal, the fields of a date |
| after `env.` | the names of the environment |
| after `$` | the variables and functions of the file; environment names too, only once the word after `$` starts with a capital letter (`$HO` offers `HOME`; `env.` offers all) |
| `import "` | the `.dksh` files and folders beside the document, and the modules of the library directories; a document with no place on disk (an unsaved buffer) gets the modules only |
| arguments of a command | its options, then files |

#### How it behaves, in detail

**Imports** are resolved as `import` does at run time: a path with a `/` is looked up beside the
importing file, then in the library directories; a bare name only in the library directories
(`$XDG_DATA_HOME/dksh/lib`, then `dksh/lib` under each directory of `XDG_DATA_DIRS`); each as `name.dksh` and
`name/main.dksh`. Only one level is read: what an imported file imports is its own business.

**A damaged file.** A file being typed is rarely valid, and one broken statement does not take the
features for the rest of the file with it. On a syntax error the server blanks the
culprit with spaces (so every position stays) and parses again, up to 40 times (fewer for
a very large file with many errors: the failed parses may read 16 MiB in all). The culprit is the line where the parser stopped, or the
line above it when that ends in an operator, comma or opening bracket (`xs |>`, `var q =`); a line that opens a
`{` is blanked down to its `}`; an unclosed `{` is closed at the end of the text; an unclosed `(`, `[` or
string is blanked from its line. The tree of the repaired text feeds symbols, hover, definition, references,
signature help and the checks; completion reads the text itself, and forgets a `(` or `[` that a later line
(no more indented, starting with `var`, `fn`, `if`, `return`...) shows was never closed. The same
repair is applied to the files a document imports, and a `pub` line that the repair blanked is still read
by its text, so hover and definition on `alias.name` work in a module being edited. The unused-variable and
undefined-name warnings are given only for a file that needs no repair, as they would be wrong after one.

**Syntax errors** are all reported, up to 20, each at the line where it is; an error on the line right after
the previous one is dropped, as it may be the repair's doing. An unclosed bracket or string is
reported where it opens ("`(` is never closed"), with related information naming where the parser gave up
(the end of the file, or the token that came where `)` was expected).

**Diagnostics the server adds to those of `dksh -n`:**

| Code | Severity | When |
|---|---|---|
| `E0021` | error | `import "./missing.dksh"`: no file in the places above (not given for a document with no place on disk and a relative path) |
| none | error | `alias.name` where the imported file declares `name` without `pub`: "`helper` is not `pub` in module lib" (the runtime's own message) |
| `E0011` | error | `alias.name` where the imported file has no such name: "module lib has no `x`" |
| `E0007` | error | a call to a function of the file (declared once) or a `pub` function of an imported file with too few arguments (a parameter without a default, not given by name), too many (and no `...rest`), or a named argument that is no parameter |

These are what the program would raise when it runs the line, found without running it. A name
declared twice, a parameter or variable that shadows a function, a call in a `|>` stage, a method and a class
constructor are not checked, so a clean file is never flagged.

**Limits.** A document over 4 MiB is not checked: it gets one warning ("larger than 4 MiB"), a
`window/showMessage` once per session, and no hover, completion or symbols. At most 1024 documents are
followed; one opened beyond that gets a warning diagnostic, and the same message is shown once. A message over
16 MiB is skipped with an error. At most 200 diagnostics are sent for a document and 5000 symbols
are made. Measured on a release build: a change to an 11 KB file takes about 1 ms, a 650 KB file 40 ms, a
4 MiB file 0.35 s (0.7 s with 40 syntax errors to repair), and 1024 open files of 10 KB use about 500 MB of memory,
so keep generated files out of the editor's server.

**Protocol order.** A request before `initialize` gets error -32002; a second `initialize` and any request after
`shutdown` get -32600; `exit` ends the server (status 0 after `shutdown`, 1 without). A change to a document
that was never opened is ignored.

## Terminals, levels and pictures

A *terminal* is the window or console you type into. They differ in what they
can draw. dksh asks and adapts. `term.level()` says which of three it found:

| Level | Means |
|---|---|
| `"graphics"` | pictures and full screens |
| `"screen"` | full screens |
| `"text"` | lines only: no terminal, `TERM=dumb`, or you asked |

```sh run
dksh -c 'print("${term.level()}\n")'
```

```output
text
```

`DKSH_TERM_LEVEL=screen` or `text` lowers the level; nothing raises it. The
cursor, colors and keys come from the terminal database (terminfo) for `TERM`;
without one, dksh uses the sequences of xterm-like terminals. Pictures use the
Kitty graphics protocol and work in Kitty and Ghostty (some parts only in
Kitty), and through tmux when `allow-passthrough` is on.

The functions are `term` (screens, keys, pictures) and `ui` (boxes, menus,
dialogs, progress bars). The full list is in the
[terminal manual](manpages/dksh-terminal.md) (`man dksh-terminal`).

**Tetris** (`examples/tetris`, installed to `share/dksh/examples/tetris`) is a
whole game written with these functions. Run `dksh examples/tetris/tetris.dksh`.
It draws pictures at `"graphics"`, colored cells at `"screen"` and a line at a
time at `"text"`. `--keys` shows the keys; `--demo` lets a computer player play.

**Pacman** (`examples/pacman`, installed to `share/dksh/examples/pacman`) is the
second: a maze read from `maze.txt`, four ghosts with their own rules whose way
is found by a breadth-first search, and, at `"graphics"`, pictures that glide
between cells (`term.placeImage` with `cellX` and `cellY`). Run
`dksh examples/pacman/pacman.dksh`. In both games `Esc` goes back one screen (the
pause screen back to the game) and quits only from the game itself, the game-over
screen or a "terminal too small" page; the screen names the keys.

**Paint** (`examples/ui-mouse`, installed to `share/dksh/examples/ui-mouse`) is
a small program for the mouse and animation: a grid you color with the mouse
(left paints and drags, right erases, the wheel changes the color, a double
click fills a row) or the keyboard, and a spinner that turns by itself (a
picture at `"graphics"`, a character at `"screen"`). Run
`dksh examples/ui-mouse/mouse.dksh`. The same file works at every level; the
mouse is a second way to what the keys do, so a terminal without one loses
nothing.

## Environment variables

dksh reads these. Anything else is for the programs it starts.

| Variable | Meaning |
|---|---|
| `HOME`, `USER`, `PATH` | as usual; `PATH` finds programs and completes command names |
| `TZ` | the time zone for `time` functions (otherwise `/etc/localtime`) |
| `PWD`, `OLDPWD` | set by `cd` (with symbolic links kept unless `-P`); `cd -` uses `OLDPWD` |
| `CDPATH` | directories `cd` searches for a relative name |
| `PS1`, `PS2`, `PROMPT_DIRTRIM` | the prompt (see [The prompt](#the-prompt)) |
| `NO_COLOR` | no colors anywhere, when it is not empty; an empty value counts as unset |
| `DKSH_COLORS` | colors, as `name=SGR:name=SGR`; a leading `+` adds to the ones set |
| `DKSH_SYSCONFDIR` | where the system files are, instead of the built-in directory (`/etc/dksh` on Linux; see above) |
| `DKSH_TABLES` | `off`: no tables at the prompt (records for `|>` stay) |
| `DKSH_DESCRIPTIONS` | `off`: no program has a description: `|>` gets plain text and there are no tables |
| `DKSH_TRACE_FILE` | a file that `-x` and `--trace` append to, instead of standard error |
| `DKSH_TERM_LEVEL` | `screen` or `text`: lower the terminal level |
| `DKSH_COMPLETE_HELP` | `off`: Tab never runs a program's `--help` |
| `DKSH_ERROR_STYLE` | `full`: at the prompt, a failed command prints the full report with the source box (the default is one line) |
| `DKSH_HISTORY_WARNING` | `off`: no one-time warning when the history file cannot be written |
| `DKSH_FFI` | the path of the `dksh-ffi` helper that `ffi` needs; tried first, and skipped if it is not a file (see [ffi](ffi.md)) |
| `DKSH_JOB_WARNING` | `off`: no one-time warning when the system refuses `setpgid` (job control is then limited) |
| `TERM`, `TERMINFO`, `TERMINFO_DIRS` | which terminal, and where its database is |
| `TMUX` | set inside tmux; pictures then pass through it |
| `COLUMNS`, `LINES` | the size when there is no terminal to ask: the width of tables, and what `term.size()` gives (80 and 24 if unset) |
| `DKSH_LOG_LEVEL` | `debug`, `info`, `warn`, `error` or `off`: the level of the `log` group until a script sets another (default `info`) |
| `DKSH_GC_STRESS` | for testing: run the garbage collector every N allocations |
| `DKSH_UPDATE` | for testing: `testing.snapshot` replaces a snapshot that differs |
| `XDG_CONFIG_HOME` | startup files (default `~/.config`) |
| `XDG_STATE_HOME` | the history (default `~/.local/state`) |
| `XDG_DATA_HOME`, `XDG_DATA_DIRS` | descriptions and modules |
| `VISUAL`, `EDITOR` | read by other programs (git, crontab, ...); `profile.dksh` sets `EDITOR=vi` when it is unset |

An *environment variable* is a named value that every program you start can
read. In a script they are in `env`, a *map* (a set of named values):

```dksh
print("${env.HOME}\n")          # read one
env.GREETING = "hello"          # set one
if ("GREETING" in env) {
	print("it is set\n")
}
env.GREETING = null             # remove it
LANG=C sort names.txt           # set one for this command only
```

## Exit statuses

*In short:* 0 is success; anything else is a failure, and the number says which
kind. Scripts and other programs read it (`status`, `$?` in other shells) to
decide what to do next.

| Status | Means |
|---|---|
| 0 | success |
| 1 | a runtime error, such as `error("...")`, a failed `assert`, a failed test |
| 2 | a syntax or name error, or a bad option |
| the command's status | a command failed and stopped the script |
| 126 | a program was found and cannot be run (see below) |
| 127 | a command, or the script file, was not found |
| 128 + N | a program was ended by signal N (137 is `kill -9`) |
| 130 | ended by Ctrl-C |
| N | `exit(N)` or `exit N` |

What a few of them look like (all run on the real shell):

```text
$ dksh -c 'error("x")'; echo $?                 # 1: an error nothing caught
$ dksh -c 'var = '; echo $?                     # 2: a syntax error
$ dksh nosuch.dksh; echo $?                     # 127
dksh: cannot read nosuch.dksh: No such file or directory
$ dksh -c './tool'; echo $?                     # 126, when ./tool is not executable
error[E0126]: ./tool is not executable
help: make it executable with `chmod +x ./tool`, or run it as `dksh ./tool`
$ dksh -c '/tmp'; echo $?                       # 126
error[E0126]: /tmp is a directory
```

A script whose `#!` line names an interpreter that is missing or not
executable also gives 126 and says which one.

To see the status of the last command, type `status` (bash writes this `$?`;
dksh has no such variable). Reading it does not change it, so `status` twice
gives the same number.

- In an expression, such as after `=`, write `status()`.
- After a pipeline it is the pipeline's status: it fails if any step fails.
  `debug.pipeStatus()` has every step.
- `status(cmd)` runs a command and gives its status without stopping the script
  when it fails.
- `capture(cmd)` runs it and gives three things: `out` (what it printed), `err`
  (its messages) and `status`.

```dksh
set +e
sh -c 'exit 3'
status                 # 3
var rc = status()      # the same number, in an expression
```

## Running as init

*In short:* dksh can be the very first program the kernel (the core of the
system) starts, which is known as *init* or *PID 1* (process number 1), but then
**you** write the boot script. It does none of init's jobs for you, except
collecting orphaned child processes. Skip this chapter unless you build a
minimal system or a rescue image.

dksh is static and needs no libc, no loader and no shared library, so it can
be the first process: boot with `init=/usr/bin/dksh` and give it a script, or
a login shell on the console. As PID 1 it is only a shell. It does nothing that
init does, so the script must:

- **mount** `/proc`, `/sys`, `/dev` (and `/run`, `/tmp`) before anything needs
  them: `mount -t proc proc /proc`, and so on;
- **never exit**. If PID 1 exits the kernel panics. End the script with a loop
  or an `exec` of a login shell, and make `exit` impossible to reach;
- **reap orphans**. Every process whose parent dies is given to PID 1. dksh does
  this itself when it is process 1: it keeps a list of the processes it started,
  and collects any other child that dies, so a zombie does not stay. The
  statuses of its own children and jobs are left for `wait` and `jobs`;
- **handle signals yourself**. The kernel gives PID 1 no default action for
  a signal it has no handler for, so Ctrl-C and `kill 1` do nothing unless the
  script traps them.

**SELinux.** On a system with SELinux in enforcing mode, booting with
`init=/usr/bin/dksh` needed `enforcing=0` on the kernel command line to work.
The likely cause is that the policy expects `/usr/bin/dksh` to be labeled as an
init executable, so that the kernel's first process moves into the init domain;
a shell has no such label. This has not been looked into. Either boot with
`enforcing=0` (or `selinux=0`) while testing, or give the file the label the
policy uses for init.

Checked on Linux in a PID namespace (`unshare -r -p -f --mount-proc dksh
script.dksh`): `sys.pid()` is 1, and a child orphaned by `sh -c 'sleep 1 &'`
is collected, not left as a zombie. It was also booted as the real PID 1 of a
Linux kernel in qemu (`tests/qemu_init.sh dksh KERNEL`: an initramfs holding dksh
as `/init` and a static busybox): it is process 1, collects the orphans, still
gives `status()` the status of its own children, and the machine powers off
cleanly. That script is not part of `zig build test`, because it needs a kernel
image you can read.

## Using dksh as your login shell

*In short:* install it, list it in `/etc/shells`, try it on a throwaway
account, and only then run `chsh`.

A *login shell* is the program you get when you log in, on the console, by
`ssh` or with `su -`. dksh is a single static binary, so it can be a login
shell even when `/usr/lib` is damaged. To try it safely:

```sh
# 1. install the binary and the default startup files
sudo install -m 755 zig-out/usr/bin/dksh /usr/bin/dksh
sudo cp -r zig-out/etc/dksh /etc/     # profile, dkshrc and dkshrc.d, the defaults
sudo cp -r zig-out/etc/skel/. /etc/skel/   # starter files for new users

# 2. register it as a valid login shell
echo /usr/bin/dksh | sudo tee -a /etc/shells

# 3. test BEFORE changing your shell: a login session as a throwaway user
sudo useradd -m -s /usr/bin/dksh dkshtest
sudo su - dkshtest                    # interactive login
sudo su - dkshtest -c 'echo $PATH'    # non-interactive login
ssh dkshtest@localhost 'echo ok'      # remote command

# 4. only then
chsh -s /usr/bin/dksh
```

Keep a second root session (or a root account with bash) open while you test,
and note `chsh -s /bin/bash` is the way back.

In step 3, `sudo` runs a command as the administrator (*root*), and `chsh`
("change shell") sets which shell you get at login.

*If you are locked out:* log in as root (or from a rescue system) and run
`chsh -s /bin/bash USER` (or `usermod -s /bin/bash USER` on Linux). `chsh`
refuses a shell that is not listed in `/etc/shells`, which is why step 2
comes first. A login that ends at once usually means the path in
`/etc/passwd` is wrong: `getent passwd USER` shows it and `ls -l` on that path
shows whether the file exists and is executable.

**What runs when:**

| How it starts | Reads |
|---|---|
| console login, `su -`, `sudo -i`, `ssh host` (interactive) | profile files, then the rc files |
| `su - user -c cmd`, `sudo -i cmd` (login, non-interactive) | profile files, then runs `cmd` |
| `ssh host cmd`, `scp`, `rsync`, `sftp`, `su user -c cmd` | nothing: runs `$SHELL -c cmd` |
| `dksh script.dksh` | nothing |

The profile dksh ships keeps the `PATH` the login gave, in its order, and adds
at the end any of `/usr/local/sbin`, `/usr/local/bin`, `/usr/sbin`, `/usr/bin`,
`/sbin` and `/bin` that is missing (bash's built-in default path has all six); on NetBSD it also
adds `/usr/pkg/sbin` and `/usr/pkg/bin`, where pkgsrc installs programs.
Empty entries, which mean the current directory, are dropped.

**profile.d.** After the `PATH` step the profile runs the snippets that packages and
administrators drop into `/usr/lib/profile.d` (the packages') and then `/etc/profile.d`
(this machine's); `DKSH_PROFILE_D`, a list with colons, names other directories (a system whose files
live under `/usr/pkg/etc`). In each directory, in name order:

| File | What happens |
|---|---|
| `NAME.dksh` | sourced, as dksh code. The form for anything beyond adding directories to `PATH`: unsetting a variable, a function, an alias |
| `NAME.sh` | POSIX `sh`, the form many packages ship for other shells too (rustup, dotnet, flatpak add to `PATH` this way). All of them run in one `sh`, and the variables they set or changed (what `env` shows) come back to dksh. Skipped when a `NAME.dksh` sits beside it |
| `NAME.dksh.disabled`, `NAME.sh.disabled`, `README` | not run; the install ships an example in each form |

The import cannot carry a variable that was unset, a function or an alias, and a
value that spans lines is cut at its first line; use a `.dksh` for those. `PWD`, `OLDPWD`, `SHLVL`, `_`, `SHELL`,
`LINES` and `COLUMNS` are never taken over.

A file is used only when it and its directory belong to root, or to the user who runs dksh,
and not everybody can write them (group write is accepted when the group is root, gid 0; with
`DKSH_PROFILE_D_GROUP_WRITE=1` or `dksh --profile-d-group-write`, for any group): both kinds run with
your rights at every login, so one that
others can write would be a way in. One that fails the check is skipped, and a warning
names it; a `.dksh` with a mistake is reported and skipped, and the next one still runs.

dksh never reads `/etc/profile` or `~/.profile` (they are `sh` syntax). Put
what they would set up in `/etc/dksh/profile.dksh` or
`~/.config/dksh/profile.dksh`: `PATH`, `umask`, `ulimit`, `EDITOR`, and so on.
When the terminal hangs up, dksh sends SIGHUP to its jobs and exits.

```dksh
# /etc/dksh/profile.dksh
fn completePath(value) {
	var dirs = []
	for (d in text.split(value, ":")) {
		if (d != "") {
			list.push(dirs, d)
		}
	}
	for (d in ["/usr/local/sbin", "/usr/local/bin", "/usr/sbin", "/usr/bin", "/sbin", "/bin"]) {
		if (!(d in dirs)) {
			list.push(dirs, d)
		}
	}
	return text.join(dirs, ":")
}
env.PATH = completePath(env.PATH orelse "")
umask 022
ulimit -c 0          # no core files
```

**The catch: tools that send POSIX shell syntax to `$SHELL -c`.** `ssh host
'cmd'` hands the string to your login shell. Plain commands, `&&`, `;`, `|`,
`$(...)`, `2>&1`, `~`, `$HOME`, `NAME=value cmd` and the `[ ... ]` program all
work in dksh. These do not, because they are `sh`-only syntax:

| Written by a tool or by habit | In dksh |
|---|---|
| `export VAR=value` | `env.VAR = "value"` |
| `echo msg >&2` | `printErr("msg")`; for a program, `sh -c 'cmd >&2'`. The only descriptor copy is `2>&1` |
| `$((1 + 2))` | `${1 + 2}` |
| `${var:-default}` | `${env.var orelse "default"}` |
| `[[ ... ]]` | `[ ... ]`, `test`, or an expression such as `isFile("x")` |
| `if ...; then ...; fi`, `for ...; do ...; done` | dksh's `if` and `for` |

Most tools are fine (Ansible, make, git hooks and cron all use `/bin/sh`
explicitly). If one breaks, make it call `sh -c '...'` itself, or run the
command as `ssh host sh -c '...'` / `ssh host bash -c '...'`. Executable
scripts with a `#!/usr/bin/bash` line always run under bash, whatever your
login shell is (see [Shebang](#shebang)).

## Coming from bash

*In short:* dksh reads like C, not like `sh`. Variables are declared, blocks
use braces, and a variable never splits into words. Typing a bash habit at the
prompt gets an error that names the dksh way, so you can learn as you go. This
table is for reading ahead. `help coming` in the shell starts these pages:
`help bash`, `help zsh`, `help fish` and `help nushell`.

The same thing in both shells, first the one you know:

In bash:

```text
name="Ada Lovelace"
echo "hello $name"
ls | wc -l
```

In dksh:

```dksh
var name = "Ada Lovelace"
echo hello $name
ls | wc -l
```

The tables below write `{ ... }` on one line to fit in a cell. In a script,
spread it over several lines:

```dksh
if (isFile("x")) {
	print("x is there\n")
}
```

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

**More habits.** The same kind of table for what bash users type without thinking. Where
there is no row for a habit, the prompt names the dksh way when you type it.

| bash | dksh |
|---|---|
| `"$HOME"`, `"$USER"` in double quotes | `"${env.HOME}"`. A bare `$HOME` word still works, as in `cd $HOME`; inside quotes only your own variables are read with `$name` |
| `$1`, `$@`, `$#` | `args[0]`, `@args` (as arguments to a command), `len(args)`. `args` is a constant list |
| `shift` | `var rest = args[1..]` |
| `getopts` | `cli.parse(options)`, which also makes `--help` |
| `while read line; do ...; done < f` | `for (line in file.lines("f")) { ... }` |
| `for i in {1..3}` | `for (i in 1..4) { ... }` (the end is not included) |
| `for ((i=0; i<3; i++))` | `for (var i = 0; i < 3; i++) { ... }` |
| `until cmd; do ... done` | `while (!cond) { ... }`; for a command, `while (status(cmd) != 0) { ... }` |
| `((x = x + 1))`, `let x+=1`, `x=$((x+1))` | `x += 1` (declare it first with `var`) |
| `declare -A m`, `declare -a a`, `local v` | `var m = {}`, `var a = []`, `var v = 0`; a `var` in a function is local |
| `${x%.txt}`, `${x#pre}` | `text.trimSuffix(x, ".txt")`, `text.trimPrefix(x, "pre")` (the text itself, not a pattern) |
| `${x//a/b}`, `${x^^}` | `text.replace(x, "a", "b")`, `text.upper(x)` |
| `${#x}` | `len(x)` (characters; `bytes.len(x)` for bytes) |
| `${!name}` (the variable named by another) | `env[name]` for an environment variable |
| `7 / 2`, `$((7 % 2))` | `7 / 2` is `3` (whole numbers divide to a whole number), `7 % 2` is `1`; `7.0 / 2` is `3.5` |
| `$((2 ** 3))` | `math.pow(2, 3)`; there is no `**` |
| `IFS=, read a b <<< "1,2"` | `var [a, b] = text.split("1,2", ",")` |
| `read -a arr` | `var arr = text.split(line, " ")` |
| `$'a\tb'` | `"a\tb"` (a double-quoted string reads `\n`, `\t` and `\u{...}`) |
| `cmd1 \|& cmd2` | `cmd1 2>&1 \| cmd2` |
| `cmd &> file` | `cmd > file 2>&1` (`&>` also works) |
| `exec 3< f`, `>&3` | not supported: only `<`, `>`, `2>` and `2>&1` redirect |
| `cmd > >(other)`, `diff <(a) <(b)` | no process substitution: use a pipe, or `var x = $(a)` and give it to the other command in a here-string |
| `time cmd` | `time.measure(fn() { cmd })`: the seconds it took |
| `type ls`, `command -v ls` | `which ls`, or `sys.which("ls")` for the path in a script |
| `$SECONDS`, `$LINENO`, `$BASHPID`, `$PPID`, `$HOSTNAME`, `$UID` | `time.measure`, none, `sys.pid()`, `sys.ppid()`, `sys.hostName()`, `sys.uid()` |
| `set -o pipefail` | the default: a pipeline fails when any stage fails (`debug.pipeStatus()` has each) |
| `set -u` | the default: an undeclared variable is an error |
| `set -o noclobber`, `shopt` | none: dksh has one behavior |
| `shopt -s globstar`, `**/*.c` | `file.walk(".", {type: "file"})` |
| `. file` | `source file` |
| `` `cmd` `` | `$(cmd)` |
| `~+` | `cwd()` or `pwd` |
| `!!`, `!$`, `fc` | Up, Alt-. (the last word of the line before), Ctrl-R; `history` lists them. `!!` stays text |
| `pushd`, `popd`, `dirs` | none: `cd -` goes back one. A script keeps a list, or uses `subshell { cd dir; ... }` |
| `select x in a b` | `ui.menu(items)` |
| `complete`, `compgen`, `bind` | completion is built in; `bind` is `term.bind(key, as)` ([Changing a key](#editing-keys)) |
| `coproc` | none |
| `wait -n`, `disown`, `nohup`, `umask`, `ulimit`, `hash` | the same |

Not supported (and not planned): POSIX `sh`/bash syntax of any kind,
here-documents, `eval`, aliases, brace expansion,
process substitution (`<(cmd)`), `>&2`-style descriptor duplication other than
`2>&1`.


**Tables at the prompt (every shell).** `ls`, `df`, `du` and other programs that have a
description file print a table at the prompt, not the text you are used to. For
the program's own text, run `command ls` or put it in a pipe (`ls | cat`). To
turn the tables off, run `dksh config set tables off` (kept for every shell),
write `env.DKSH_TABLES = "off"` (this shell only), or start dksh with
`DKSH_TABLES=off` in its environment; `on` turns them back on. Records for `|>`
do not depend on it (`help tables`). `DKSH_DESCRIPTIONS=off` is the switch for those: no
program has a description then, so `|>` gets each program's own text too.

## Coming from zsh

Most of what zsh and bash share is in [Coming from bash](#coming-from-bash). What is particular to zsh:

| zsh | dksh |
|---|---|
| arrays count from 1: `a[1]` | arrays count from 0: `a[0]` |
| `setopt`, `unsetopt` | none: dksh has one behavior |
| `print -r -- text` | `print("text\n")` |
| `typeset x=5`, `local x=5` | `var x = 5` (inside a function it is local) |
| `typeset -A m; m[k]=v` | `var m = {k: v}` |
| `${(f)$(cmd)}` | `@(cmd)`: the lines of the output |
| `${(s:,:)s}` | `text.split(s, ",")` |
| `$path` (an array) | `env.PATH` is one string: `text.split(env.PATH, ":")` |
| `*(.)`, `*(/)` (glob qualifiers) | `glob("*")`, then `isFile(f)`, `isDir(f)` or `path.type(f)` |
| `**/*.zig` | `glob` goes one folder down at most: use `file.walk(".", {type: "file"})` and keep the names that end in `.zig`, or `@(find . -name '*.zig')` |
| `PROMPT`, `RPROMPT` | `fn prompt()` in `dkshrc.dksh` returns the prompt |
| `compinit`, `compdef` | completion is built in; there is no setup |
| syntax highlighting and autosuggestion plugins | built in |

A variable is never word-split, as in zsh. A pattern such as `*.txt` is expanded only where you write `glob("*.txt")` or give it to a command that globs.


## Coming from fish

Like fish, dksh never splits a variable on spaces, and has syntax highlighting and history suggestions built in. The habits:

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


## Coming from nushell or PowerShell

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


## Coming from Python

Most of the language will feel familiar. These are the places where it does
not.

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

## Troubleshooting

*In short:* find your message below; each entry says what it means and what to
type next. `dksh --explain CODE` explains any `E0...` code, and `dksh -n file`
checks a script without running it.

**`export`, `x=1` or another bash habit gives an error.** That is intended: the error names the dksh way (`env.X = "1"` for an environment variable, `var x = 1` for a new variable). The table in [Help, errors and hints](#help-errors-and-hints) lists them.

**My `PS1` gives `error[E0127]: expected `{` after `\u`` (or `unknown escape`).** The value is in double quotes, where `\u` and `\h` are string escapes. Use single quotes: `env.PS1 = '\u@\h \$ '`.

**A command word is red.** dksh found no function, builtin or program of that
name in `PATH`. `which NAME` says what it finds.

**`ls |> where(.size > 1)` fails with `string has no members`.** Without a description the stage gets lines of text, and a line has no `.size`. `ls` has no description until util-core is installed (see "Programs that have a description").

**`|>` gives text, not records.** The program has no description. `help
descriptions` says how dksh looks. Check that the file is
`structured/NAME.json` under `$XDG_DATA_HOME` or `$XDG_DATA_DIRS`, that
`NAME --help` contains the `identify` text, and read the message dksh printed
(a bad file is ignored with one line saying why).

**No table appears at the prompt.** The description has no `columns`, or says
`"prompt": false`, or you passed an option it does not list in
`table_options`, or `DKSH_TABLES` is `off`.

**Tab shows only file names.** Options come from `--help`, which dksh runs only
for programs in system folders that only root can change. Define
`fn complete_NAME(words, word)` for your own programs. See Tab completion.

**Colors are wrong or missing.** `NO_COLOR` or `TERM=dumb`? `TERM` set to a
terminal that does not exist makes dksh use the sequences of xterm-like
terminals. `DKSH_COLORS` with a mistake in it is ignored.

**The prompt is plain and has no history search.** `term.level()` is
`"text"`: dksh is not on a terminal, `TERM=dumb`, or `DKSH_TERM_LEVEL=text`.

**A script works in the shell and not from `ssh host cmd`.** The command line
is handed to your login shell as a string, in `sh` syntax. See
[Using dksh as your login shell](#using-dksh-as-your-login-shell).

**Something is slow.** `dksh -x script` shows each command as it runs.
`time.measure(fn)` times a function. Building a long string with `+=` is fine;
reading a huge file into one array is not (`file.lines` reads all of it).
Instead, start a chain with a command, which hands over lines as they arrive:

```sh skip=interactive
cat big.log |> first(5)
``` See [Advanced scripting](advanced-scripting.md).

**`dksh: cannot read nosuch.dksh: No such file or directory`** (status 127). The script
name is wrong or you are in another folder: `ls` shows what is here.

**`error[E0126]: ./tool is not executable`** (status 126). Run `chmod +x ./tool`, or `dksh ./tool`.

**`error[E0001]: undefined variable `x``** or **`error[E0003]: `y` is not declared; use `var y = 3``.** A name is used
before it is declared, or misspelled. Declare it with `var`.

**`ffi needs the helper program dksh-ffi, and it is not installed`.** Only `ffi` is affected. See [ffi](ffi.md#installing-the-helper).

**`dksh: --debug needs a terminal, or --ex COMMAND to give it commands`.** See
[Debugging without a terminal](#debugging-without-a-terminal).

**A crash or wrong behaviour.** Run the script with `dksh -n` first. If dksh
itself is wrong, keep the smallest script that shows it and report it at
https://github.com/BearzRobotics/dksh/issues.
