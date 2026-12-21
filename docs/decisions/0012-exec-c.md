# 0012: `dksh -c 'program'` becomes the program

Status: accepted (the maintainer asked for it after a report from a program that runs `$SHELL -c`, 2026-12-21).

## Problem

`dksh -c 'sleep 30'` forked the program and waited. Many programs run the login shell as `$SHELL -c 'cmd'`
(`ssh host cmd`, `script -c`, `su -c`, `xterm -e`, cron, editors); on a system where dksh is the login shell, a
wrapper dksh stood between the caller and the command, in the same process group. A Ctrl-C reached both and the
wrapper died first, so `script` closed the terminal under the command; `kill PID` of the shell hit the wrapper; the
process tree had an extra process. bash execs the command in this case, and dash does not.

## Decision

When the whole `-c` string is **one statement that is one plain command** (no `&&` or `||`, pipeline, `&`, or `!`)
and its target is an external program, dksh does what `exec` does after the redirections and the `VAR=value`
assignments of the command: it sets the terminal back, resets its signal dispositions and executes the program.
Every failure to execute (not found, not executable, a `#!` interpreter missing) is reported exactly as in a forked
child, with status 127 or 126.

It is not done when the shell has something left to do: an interactive shell, a trap or `EXIT` handler, a background
job or an open pty, a debugger, a profile or trace run, `--check`, `--test`. The text is judged after the parse and
the check, so a syntax error is reported as before.

## Cost

A failing program no longer gets dksh's "command failed with status N" report: with no shell left there is no one
to give it. The status is the program's, and its own message is on the screen, as with bash. A second statement
(`dksh -c 'prog; true'`) keeps the report. Documented in docs/shell.md ("Running a string", "Statuses").

## Tests

`tests/spec/exec_c.dksh`: from inside, whether a wrapper stands between the program and its caller, for the shapes
that exec and the ones that do not, the status and output, and a missing program. Checked by mutation: with the
shortcut off every shape reads "wrapped".
