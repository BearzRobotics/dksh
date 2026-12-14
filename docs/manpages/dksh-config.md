# NAME

dksh-config - startup files, the prompt, colors, history and the environment
of dksh

# DESCRIPTION

dksh reads startup files written in dksh. The system's files set a baseline and
the user's files come after them, so the user's choices win. Full guide:
`docs/shell.md`, chapter "System baseline, your tuning".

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
or you own and that nobody else can write are used; others are skipped with a
warning. A `.sh` cannot unset a variable or carry a function, an alias or the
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

Set `PS1` to a template, or define `fn prompt()` that returns the text.
Whichever you set last wins, so your file always beats the system's.

    env.PS1 = '\[\e[1;36m\]\u@\h\[\e[0m\] \w \$ '

Escapes: `\u` user, `\h` host, `\w` directory, `\$` `$` or `#`, `\n` newline,
`\e` escape, `\[ \]` around color codes so the cursor stays right.
`PS2` is the continuation prompt and `PROMPT_DIRTRIM` the number of
directories `\w` keeps.

Hooks: functions named `precmd_NAME` run before each prompt and
`preexec_NAME` before each command. Every one of them runs, in name order,
so files can add hooks without overwriting each other.

# COLORS

`DKSH_COLORS` is like `LS_COLORS`: `name=numbers` items separated by colons.

    env.DKSH_COLORS = "command=32:error=1;31"
    env.DKSH_COLORS = "+command=33"

Names: command, stage, missing, keyword, string, variable, comment,
suggestion, error, warning, location, heading, directory, link. A value that
starts with `+` changes or adds the named entries and keeps the others.
`NO_COLOR` (not empty) or `TERM=dumb` turns every color off.

To color the output of `ls`, define a function (dksh has no aliases):

    fn ls(...rest) { command ls --color=auto @rest }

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
  text at the prompt, not a table. See **dksh-descriptions**(5).

`DKSH_COMPLETE_HELP`
: `off`: Tab never runs a program's `--help` to complete its options.

`DKSH_TERM_LEVEL`
: `graphics`, `screen` or `text`: use no more of the terminal than that.

# ENVIRONMENT

PS1, PS2, PROMPT_DIRTRIM
: The prompt, above.

DKSH_COLORS, NO_COLOR, TERM, COLORTERM
: Colors, above. `COLORTERM` is `truecolor` or `24bit` on terminals with 24-bit
  color.

DKSH_SYSCONFDIR
: The system startup files' directory, instead of `/etc/dksh`.

DKSH_ERROR_STYLE, DKSH_HISTORY_WARNING, DKSH_JOB_WARNING, DKSH_TABLES, DKSH_COMPLETE_HELP, DKSH_TERM_LEVEL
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

# SEE ALSO

**dksh**(1), **dksh-scripting**(7), `docs/shell.md`.
