# 0011: bracketed paste in the line editor

Status: accepted (a bug found on the maintainer's report, 2026-12-20; the report is in docs/bugs/001-paste.md,
which is not committed).

## Problem

The editor read a paste as keystrokes: each pasted newline was Enter (the line ran at once, so a block of
commands copied from a page ran before it could be read), each Tab started completion and was lost, and control
characters acted as keys.

## Decision

While the editor reads a line it writes `ESC [ ? 2004 h`; the terminal then wraps a paste in `ESC [ 200 ~` and
`ESC [ 201 ~`. The editor takes what is between as text: line ends become newlines of the buffer (the buffer is
already multi-line), a tab stays a tab, valid UTF-8 stays, every other control character is dropped, so that an
escape sequence in a paste cannot reach the screen or the program. Nothing runs until Enter. The mode is turned off
whenever the editor leaves raw mode (so while a command runs, since a program that did not ask for it must not get
the marks), when dksh ends, and in the crash path (`term.restoreNow`). A paste is limited to 16 MiB, and a terminal
that never ends one is waited for one second at a time, and Ctrl-C ends it.

A terminal that ignores the request sends a paste as typing. That used to be run line by line, and a program that
asks for a password (sudo, ssh, passwd) lost the later lines: it flushes the terminal input when it turns the echo
off, or reads the next line as the password. Found by the maintainer, reproduced with real sudo on the test machine
(2026-12-21). So when a line is accepted, input that has already arrived is moved into the editor's own typed-ahead
queue (`term.keepTypeAhead`: 10 ms for the first of it, then until 100 ms of silence, at most 1 MiB) and read first at
the next prompt. This is a timing heuristic, kept to the one case that needs it: with a marked paste there is nothing
to take, and ordinary typing has nothing waiting. What arrives after the window, while the command runs, is the
command's. The cost: text pasted on purpose for a program (`cat`, then a block) is held until that program ends.

## Copying

Alt-W copies the line to the kill ring and to the terminal's clipboard with OSC 52 (the terminal may ignore it).
It does not copy on every kill: killing is not asking for the clipboard to be overwritten. The kill ring is one
variable for the session, not per line.

## Tests

`tests/interactive/paste.py`: Alt-W and Ctrl-Y; a stand-in for sudo (getpass) pasted with lines after it, in one piece and in pieces; the request, two pasted lines with a tab and a bell character held until Enter, the mode off
while a command runs and at exit, and an escape sequence in a paste.
