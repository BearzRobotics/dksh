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
`~/.local/state` and `~/.local/share` parts. `DKSH_SYSCONFDIR` replaces `/etc/dksh`.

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

    fn ls(...args) { command ls --color=auto @args }

# ENVIRONMENT

PS1, PS2, PROMPT_DIRTRIM, DKSH_COLORS, DKSH_SYSCONFDIR, DKSH_TERM_LEVEL, NO_COLOR,
TERM, XDG_CONFIG_HOME, XDG_STATE_HOME, XDG_DATA_HOME, XDG_DATA_DIRS
: As described above and in **dksh**(1).

# SEE ALSO

**dksh**(1), **dksh-scripting**(7), `docs/shell.md`.
