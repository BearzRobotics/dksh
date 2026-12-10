# NAME

dksh - a Unix shell with a C-style scripting language

# SYNOPSIS

    dksh [options] [script [args...]]
    dksh [options] -c source [args...]
    dksh fmt [--check | --diff] file...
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

# OPTIONS

Short options may be combined (`-nx`). A leading `+` turns an option off.
Options come before the script name; everything after it goes to the script in
the `args` list.

-c source
: Run the string as a program. Remaining arguments become `args`.

-l
: Login shell: read the login profile first. Implied when argv[0] starts with
  a dash.

-i
: Interactive even if standard input is not a terminal.

-n
: Parse and resolve only. Reports errors and warnings. Runs nothing.

-x
: Trace. Print each command to standard error as `+ file:line function: cmd`
  before it runs.

-e, +e
: Failed commands stop the script (the default) / do not.

--dump-ast
: Print the syntax tree instead of running.

--tree
: Like `--dump-ast`, drawn as an ASCII tree.

--flowchart[=format]
: Draw the control flow instead of running. format is `ascii` (the default),
  `svg` or `edges`.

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
  output. Nothing in a document is run.

--test
: Run the script's `test` blocks. Exit 1 if any failed.

--debug
: Run the script, or the `-c` string, under the debugger.

--explain code [--no-color]
: Explain an error code such as E0001: the cause, a failing example and the
  fixed one. The code in it is colored like the prompt when the output is a
  terminal; `--no-color`, a non-empty `NO_COLOR`, `TERM=dumb` and a pipe turn
  that off.

-v, --version
: Print the version.

-h, --help
: Print usage.

--
: End of options.

# FORMATTING SCRIPTS

`dksh fmt` rewrites scripts in the dksh style: four-space indentation, the
opening brace on the line of what opens it, one space around binary operators,
no trailing space, at most one blank line in a row. It changes layout only.
Commands (their words, pipes, redirections, quoting and spacing), strings and
comments are left as written, and so are your line breaks.

fmt file...
: Rewrite each file in place. Prints nothing.

fmt -
: Read standard input and write the result to standard output.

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

HOME, PATH, PWD, OLDPWD, USER, TZ
: Used as usual.

XDG_CONFIG_HOME, XDG_STATE_HOME, XDG_DATA_HOME, XDG_DATA_DIRS
: Locations of the files below.

PS1, PS2, PROMPT_DIRTRIM
: The prompt templates. See **dksh-config**(5).

NO_COLOR, TERM
: Colors are off if NO_COLOR is set and not empty, or TERM is `dumb`.

DKSH_COLORS
: Colors of the prompt line and messages. See **dksh-config**(5).

DKSH_SYSCONFDIR
: The directory of the system startup files, instead of `/etc/dksh`.

DKSH_TERM_LEVEL
: `screen` or `text`: do no more than that with the terminal.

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

    dksh script.dksh a b          # args is ["a", "b"]
    dksh -c 'print(1 + 2)'        # 3
    dksh -n deploy.dksh           # check only
    dksh -x deploy.dksh 2> t.log  # record what ran

# SEE ALSO

**dksh-language**(7), **dksh-scripting**(7), **dksh-config**(5),
**dksh-terminal**(7), **dksh-descriptions**(5), `docs/README.md` in the source.

# BUGS

This project was written by an AI under human direction and has had little
real-world use. Expect bugs, in particular in the garbage collector and the
line editor. There are no aliases, here-documents, eval, brace expansion or
process substitution.
