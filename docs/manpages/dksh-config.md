# NAME

dksh-config - startup files, the prompt, colors, history and the environment
of dksh

# DESCRIPTION

A **startup file** is a script that dksh runs by itself when it starts, so that
your settings are there every time. The **prompt** is the text the shell shows
when it waits for you to type. dksh reads startup files written in dksh. The system's files set a baseline and
the user's files come after them, so the user's choices win. Full guide:
`docs/shell.md`, chapter "System baseline, your tuning".

An **interactive** shell is one you type into. A **login** shell is the one
started when you log in (at a console, over ssh, with `su -`, or `dksh -l`).

In short: you can change the common things (prompt, colors, tables) with one command, `dksh config set NAME VALUE`, and no file needs editing. For anything more, write dksh lines in `~/.config/dksh/dkshrc.dksh`. Your file is read after the system's, so what you write wins.

# QUICK START

Turn the tables of `ls` and similar commands off, look at all settings, then go back:

    $ dksh config set tables off
    $ dksh config list
    prompt         full       default
    color          on         default
    tables         off        config.toml
    editor         -          default
    error-style    short      default
    complete-help  on         default
    $ dksh config reset tables

The three columns are the name, the value and where it comes from: `default`,
`config.toml`, or `environment` (a variable that is already set, such as
`EDITOR` or `NO_COLOR`). `dksh config get NAME` prints one value, `dksh config list --json` gives the list for a program, and `dksh config tui` opens a menu (it needs a terminal). The settings are kept in `$XDG_CONFIG_HOME/dksh/config.toml` (default `~/.config/dksh/config.toml`) and apply to every new interactive shell, before your `dkshrc.dksh`.

The words after `dksh config set` are the setting's name and its new value.
`dksh config reset NAME` goes back to the default. The names and values:

| Name | Values | What it does |
|---|---|---|
| `prompt` | `full` or `dir` | which prompt is shown |
| `color` | `on` or `off` | `off` sets `NO_COLOR` |
| `tables` | `on` or `off` | whether commands such as `ls` print tables at the prompt |
| `editor` | a command | the text editor; sets `EDITOR` |
| `error-style` | `short` or `full` | how much a failed command reports |
| `complete-help` | `on` or `off` | whether Tab runs a program's `--help` to complete its options |

Anything else is refused with status 2 and nothing is written:

    $ dksh config set prompt short
    dksh config: prompt is full or dir, not 'short'
    $ dksh config set bogus 1
    dksh config: there is no setting 'bogus'; the settings are: prompt color tables editor error-style complete-help

# FILES

/etc/dksh/profile.dksh, ~/.config/dksh/profile.dksh
: Login shells (`dksh -l`).

/usr/lib/profile.d/, /etc/profile.d/
: Snippets the login profile runs: `NAME.dksh` sourced, `NAME.sh` imported.

/etc/dksh/dkshrc.dksh
: Interactive shells, system part. The installed file loads every
  `/etc/dksh/dkshrc.d/*.dksh` in name order, then returns.

~/.config/dksh/dkshrc.dksh
: Interactive shells, your part. Read after the system's.

~/.local/state/dksh/history
: Command history, shared between sessions.

~/.local/share/dksh/lib
: Your modules, for `import name`.

~/.local/share/structured/NAME.json
: Your description files. See **dksh-descriptions**(5).

`$XDG_CONFIG_HOME`, `$XDG_STATE_HOME` and `$XDG_DATA_HOME` replace the `~/.config`,
`~/.local/state` and `~/.local/share` parts. `DKSH_SYSCONFDIR` replaces `/etc/dksh` (or the directory a packager built in with `-Dsysconfdir`).

# WHAT COMES WITH DKSH

`profile.dksh` sets a default `PATH` when there is none, `EDITOR` to `vi` when it
is not set, and `umask 022`. dksh never reads `/etc/profile`, which is `sh`
syntax.

After that `profile.dksh` runs the snippets in `/usr/lib/profile.d` and then
`/etc/profile.d` (`DKSH_PROFILE_D` names others), in name order: each `NAME.dksh`
is sourced, then every `NAME.sh` that has no `NAME.dksh` beside it runs in one
POSIX `sh` and the variables it set or changed are taken over. Only files that root
or you own are used, in directories that pass the same test, and never one that
everybody can write; one that its group can write is used only when that group is
root (gid 0: the group `wheel` on BSD and macOS). `DKSH_PROFILE_D_GROUP_WRITE=1` in the environment, or
`dksh --profile-d-group-write`, accepts group write for any group. Others are skipped
with a warning. A `.sh` cannot unset a variable or carry a function, an alias or the
second line of a value; use a `.dksh`. See `docs/shell.md`, "profile.d".

`dkshrc.dksh` defines the prompt (`fn prompt()`, in the FenrirOS colors: bold
cyan user, magenta `@`, yellow host, blue directory and sign, no colors when
`NO_COLOR` is set or `TERM` is `dumb`); the usual `ls`, `ll`, `la` and `l`
shortcuts, and `grep`, `egrep`, `fgrep` and `diff` with `--color=auto`, each only
when the program supports it (a function named `ls` is left out when `ls` can
give records, because it would take the table away); `LESS=-R` when `LESS` is not
set, so that `less` shows colors; and the loader for `dkshrc.d`. Copy the file to
`~/.config/dksh/dkshrc.dksh` to change it, or put a small file in
`/etc/dksh/dkshrc.d/`.

# THE PROMPT

There are two ways to choose your prompt. Set `PS1`, a variable holding a
**template** (text in which codes such as `\u` are replaced), or define a
function `fn prompt()` that returns the text.
Whichever you set last wins, so your file always beats the system's.

    env.PS1 = '\[\e[1;36m\]\u@\h\[\e[0m\] \w \$ '

Read it from the left: `\e[1;36m` switches to bold cyan, `\u@\h` is user@host,
`\e[0m` switches color off, `\w` is the directory, and `\$` is the final sign.
The `\[` and `\]` mark the color codes, which take no room on the line.

That puts the user name and host in cyan and then the directory, for example `ann@box ~/src $ ` (the colors show only on a terminal). To try a prompt without keeping it, type the line at the prompt; it is gone when the shell ends. To keep it, put the line in `~/.config/dksh/dkshrc.dksh`.

Escapes: `\u` user, `\h` host, `\w` directory, `\$` `$` or `#`, `\n` newline,
`\e` escape, `\[ \]` around color codes so the cursor stays right.
`PS2` is the continuation prompt and `PROMPT_DIRTRIM` the number of
directories `\w` keeps.

Hooks: functions named `precmd_NAME` run before each prompt and
`preexec_NAME` before each command. Every one of them runs, in name order,
so files can add hooks without overwriting each other.

# COLORS

`DKSH_COLORS` chooses the colors dksh uses while you type and in its messages.
It is like `LS_COLORS`: `name=numbers` items separated by colons. The numbers are
the terminal's color codes (31 red, 32 green, 33 yellow; `1;` adds bold).

This makes commands green and errors bold red:

    env.DKSH_COLORS = "command=32:error=1;31"

This one, with a `+`, makes commands yellow and leaves the other colors as they
are:

    env.DKSH_COLORS = "+command=33"

Names: command, stage, missing, keyword, string, variable, comment,
suggestion, error, warning, location, heading, directory, link. A value that
starts with `+` changes or adds the named entries and keeps the others.
`NO_COLOR` (not empty) or `TERM=dumb` turns every color off.

To color the output of `ls`, define a function (dksh has no aliases):

    fn ls(...rest) {
        command ls --color=auto @rest
    }

`...rest` collects the words typed after `ls`, `@rest` passes them on, and
`command ls` runs the program `ls` and not this function again.

# FAILURES AT THE PROMPT

At the prompt a failed command does not stop the shell and the program's own
message is all you see. With `set -e` at the prompt, the failure is reported in
one line (`status 1: cat nosuchfile`, with what the status means for 126, 127,
130, 134, 137, 139, 141 and 143). Scripts, `-c` strings and sourced files keep the
full report with the source box.

`DKSH_ERROR_STYLE`
: `full` gives the full report at the prompt too.

`DKSH_HISTORY_WARNING`
: `off`: no one-time warning when the history file cannot be written (the
  session carries on with its history in memory).

`DKSH_FFI`
: The path of the `dksh-ffi` helper that the `ffi` group needs, when it is not
  beside `dksh` or in `/usr/libexec/dksh`.

`DKSH_JOB_WARNING`
: `off`: no one-time warning when the system refuses `setpgid` (perhaps SELinux),
  and job control is limited.

# TABLES AND COMPLETION

`DKSH_TABLES`
: `off`: a program with a description file (`ls`, `df`, `du`, ...) prints its own
  text at the prompt, not a table. Records for `|>` are not affected. See
  **dksh-descriptions**(5).

`DKSH_DESCRIPTIONS`
: `off`: no program has a description, so `|>` gets each program's own text and
  nothing is shown as a table. Use it in a script or a test that must not depend
  on which description files the system has installed. See **dksh-descriptions**(5).

`DKSH_COMPLETE_HELP`
: `off`: Tab never runs a program's `--help` to complete its options.

`DKSH_TERM_LEVEL`
: `graphics`, `screen` or `text`: use no more of the terminal than that.

# COMING FROM ZSH

What zsh shares with bash is in "Coming from bash" in **dksh-scripting**(7). What
is particular to zsh:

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

At the prompt `ls` and other programs with a description file print a table. For
plain text run `command ls`; to turn the tables off, run
`dksh config set tables off` or set `DKSH_TABLES=off`.

# ENVIRONMENT

PS1, PS2, PROMPT_DIRTRIM
: The prompt, above.

DKSH_COLORS, NO_COLOR, TERM, COLORTERM
: Colors, above. `COLORTERM` is `truecolor` or `24bit` on terminals with 24-bit
  color.

DKSH_SYSCONFDIR
: The system startup files' directory, instead of `/etc/dksh`.

DKSH_ERROR_STYLE, DKSH_HISTORY_WARNING, DKSH_JOB_WARNING, DKSH_TABLES, DKSH_DESCRIPTIONS, DKSH_COMPLETE_HELP, DKSH_TERM_LEVEL
: As described above.

DKSH_LOG_LEVEL
: `debug`, `info`, `warn`, `error` or `off`: the level of a script's `log`
  lines until it sets another (default `info`).

DKSH_UPDATE
: For testing: when not empty, `testing.snapshot` replaces a snapshot whose text
  differs. See **dksh**(1).

DKSH_TRACE_FILE
: A file that `-x` and `--trace` append to, instead of standard error. See
  **dksh**(1).

XDG_CONFIG_HOME, XDG_STATE_HOME, XDG_DATA_HOME, XDG_DATA_DIRS
: Where the files above are, instead of `~/.config`, `~/.local/state`,
  `~/.local/share` and `/usr/local/share:/usr/share`.

CDPATH, HOME, PATH, PWD, OLDPWD, USER, TZ, EDITOR, LESS, COLUMNS, LINES, LANG, LC_ALL, LC_CTYPE, TERMINFO, TERMINFO_DIRS, TMUX
: As described in **dksh**(1). Inside the shell, `help environment` lists every
  variable dksh reads or sets.

# TROUBLESHOOTING

My change in `dkshrc.dksh` does nothing.
: That file is read only by an interactive shell. A login shell (`dksh -l`) reads `profile.dksh` instead; put variables such as `PATH` there. Start a new shell after the edit, or run `source ~/.config/dksh/dkshrc.dksh`. A mistake in the file is printed with its line when the shell starts.

My prompt looks right but the cursor is in the wrong place.
: Wrap every color code in `\[` and `\]` so that they are not counted as characters of the prompt.

A setting I made with `dksh config` seems ignored.
: Something in `dkshrc.dksh` sets it after the config does. `dksh config list` shows `config.toml` for a value from the config file; a line in `dkshrc.dksh` always wins over it.

`dksh config: prompt is full or dir, not 'short'`
: The value is not one the setting accepts. The message lists what is allowed.

Files are skipped with a warning in `profile.d`.
: A file there and its directory must be owned by root (or by you), not writable by everybody (`chmod o-w FILE`), and not writable by a group other than root (`chmod g-w FILE`, or `chgrp root FILE`). `DKSH_PROFILE_D_GROUP_WRITE=1` accepts group write.

# SEE ALSO

**dksh**(1), **dksh-scripting**(7), `docs/shell.md`.
