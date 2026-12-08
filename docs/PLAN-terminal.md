# Plan: terminal graphics, TUI widgets, `help` and `edit`

Written 2026-12-07. Built in phase 10 (2026-12-08) except where "Not built"
says otherwise. The functions are described in
`manpages/dksh-terminal.md`; the sections below are the plan as written.

The language server and the Microsoft Edit highlighting at the end were built in
phase 11 (no formatting, and Edit needs a source patch: `editors/`).

## Not built

Graphics is not "full support" yet. kitty-zig at c19a0fa lacks these, and they
are to be added there, not in dksh:

- file and temporary-file transfer;
- image numbers;
- pixel offsets inside a cell;
- delete forms other than one image and all;
- relative placements;
- Unicode placeholders;
- animation: frames, composition, control.

The library has these and dksh does not offer them yet:

- shared memory (the caller must make the object);
- the terminal's replies as errors: pictures are sent quietly, so one the
  terminal rejects fails silently, and reading replies needs a reader that
  keeps them apart from keys;
- tmux passthrough, so there are no pictures under tmux.

`term.image` and `term.placeImage` take a map of settings, so each of these can
be added as a setting without changing callers.

Also not built: leaving commands that start with a space out of the history in
any new way, and a split-layout widget (`help` places two boxes itself).

Never tried on a real terminal: all of it was tested through a pseudo-terminal
with a fake that answers or ignores the queries. That a picture appears, where
it appears, and how kitty and other terminals behave must still be checked.

## What the owner asked for

- The standard library has full support for the kitty graphics protocol.
- A function tests whether the terminal supports it, so a script can give its
  own text fallback.
- The standard library has basic widgets for simple TUIs, and functions for
  writing to the screen.
- A built-in `help`. With kitty support it opens a TUI, like the old DOS help,
  covering all built-in commands. `--text` (or similar) overrides the TUI.
  Without kitty support it prints text.

Everything below is a proposal for how to do that, including the names.

## 1. Screen primitives (`term`)

A built-in map of functions, as `env` is a built-in map.

- `term.size()`: columns, rows, and the pixel size where the terminal gives it
- `term.write(s)`, `term.moveTo(col, row)`, `term.clear()`, `term.style(s, opts)`
- `term.readKey(timeout)`: one key, with arrows and the like named
- `term.screen(fn)`: raw mode and the alternate screen around `fn`

`term.screen` must restore the terminal however `fn` ends: return, error,
Ctrl-C, SIGTERM, suspend and resume. Raw mode already exists in `editor.zig`;
share it.

## 2. Detection

`term.hasGraphics()` returns a bool.

Send the protocol's query action followed by a primary device attributes
request. A graphics reply that arrives before the attributes reply means yes.
Do not rely on `TERM`.

- False when stdin or stdout is not a terminal, and nothing is written then.
- Bounded wait, so a silent terminal cannot hang the shell.
- Cache the answer for the session.
- Under tmux or screen the answer is whatever the query returns; passthrough
  wrapping is a later decision.
- Keys typed while waiting must not be lost.

## 3. Graphics

"Full support" means the whole protocol:

| Part | Content |
|---|---|
| Formats | PNG, RGB, RGBA, optional zlib compression |
| Transfer | chunked inline data, file, temporary file, shared memory |
| Placement | cell size, source rectangle, offsets, z-index, cursor movement, relative placements, Unicode placeholders |
| Lifetime | image ids and numbers, every delete form, terminal replies as errors |
| Animation | frames, composition, control |

dksh passes PNG through and does not decode JPEG or other formats. Inline
transfer is the only one that works over ssh, so it is the default.

To check first: that `readFile` and strings are safe for binary data.

## 4. Widgets (`ui`)

Small set to start: box, label, scrollable list, menu, text view, text input,
confirm, progress bar, status line. A split layout (list beside text) covers
`help`. Widgets draw with `term` only and work without graphics, so scripts can
use them on any terminal.

## 5. `help`

Done, with `edit` (section 6). The text lives in `src/helpdata.zig`, which
`--explain` and the language server read too.

    help              TUI if the terminal has graphics, else the topic list
    help NAME         that topic
    help --text       text always

- Text also when stdin or stdout is not a terminal (`help cd | less`).
- A builtin, so a user's own `help` function still wins.
- Covers builtins, standard library functions and language topics.
- One source for the text, embedded in the binary, so a rescue system has it.
  A test fails when a builtin or native has no entry.

Zig or script: write the TUI in dksh, embedded in the binary, with a thin
builtin that runs it. It is the first real user of `ui`, and will show what the
widgets lack.

## 6. `edit`

A builtin that opens an editor; dksh does not write one of its own.

    edit [FILE...]

1. `$VISUAL`, then `$EDITOR`
2. otherwise Microsoft Edit, found on `PATH` as `msedit` (its name on Ubuntu)
   or `edit` (its name on FenrirOS)
3. otherwise an error saying no editor is configured

An `edit` that is a link to `run-mailcap` (Ubuntu's `/usr/bin/edit`) is not
Microsoft Edit: skip it.

- The file names are passed through unchanged, and the exit status is the
  editor's.
- `$VISUAL` and `$EDITOR` may hold arguments (`code --wait`): split on spaces,
  with no other expansion.
- A user's own `edit` function still wins. An `edit` program stays reachable by
  its path.
- It needs no `term` or `ui` work, and `help` lists it.

## 7. History search

The owner asked for more advanced history search. Today there is incremental
Ctrl-R, prefix search on Up/Down and the grey suggestion; the history file
holds command lines only.

Proposed, to be confirmed:

- Ctrl-R opens a list of matches, newest first, without duplicates, using the
  `ui` list. Fuzzy matching, several words in any order.
- Filters: this directory, this session, succeeded only.
- `history PATTERN` searches from a script or a pipe.

The filters need the time, directory, exit status and session stored with each
entry. Old history files must still load. Commands typed with a leading space
could be left out, since richer history is more sensitive.

## Long term: language server

The owner's long-term goal is an LSP for the dksh language: diagnostics,
completion, hover, go to definition, formatting. The parser and resolver are
the base. Two things to keep in mind while doing other work:

- keep source spans on every node and symbol;
- keep one machine-readable source for builtin and native documentation, which
  `help` and the server can both read.

A language server also needs a parser that recovers after an error and goes on.
Not yet checked: whether this one can.

## Long term: syntax highlighting in Microsoft Edit

The owner wants `.dksh` files highlighted in `edit`/`msedit`. First find out
how Microsoft Edit takes new languages in the installed version: a definition
file loaded at run time, or one that has to be built into the editor (a patch
upstream, or in FenrirOS's package). Not yet checked.

Recognise `.dksh` and a `dksh` shebang. `docs/grammar.ebnf` is the reference
for the rules.

## kitty-zig

The protocol code is now its own library,
https://github.com/BearzRobotics/kitty-zig. dksh pins commit c19a0fa, from
before its 0.1.0 release of 2026-12-08; moving to the release and offering what
it adds is still to do. Sections 2 and 3
use it: `detect` for the support check, `graphics` for images. Its README lists
what "full support" still lacks; add those there, not in dksh.

## Code to reuse from util-terminal

The util-terminal session reports kitty graphics (encode, place, delete,
transfer choice), terminal detection, and a TUI cell grid with key and mouse
decoding, a menu bar and layout, in its module `util_terminal`
(GPL-2.0-or-later, Zig, API not stable). Look at it before writing any of
sections 1 to 4: use it as a dependency, copy parts, or write our own.

Its advice: use our own image ids and delete only those; read the terminal's
replies before writing more; images do not survive redraws inside tmux. Its
character width table is short and has no grapheme clusters.

## Order

1. `term` primitives and detection
2. `edit`, then `help --text` and the topic source
3. `ui` widgets
4. `help` TUI
5. Graphics
6. History search (after the `ui` list exists)

The language server and editor highlighting are long-term goals, after these.

SPEC.md (sections 6 and 7), `docs/language.md` and `docs/dksh.1` change with
each step. Manual pages follow `docs/manpages/template.md`, leaving out the
sections that do not apply. Screen behaviour is tested through a pty, as
`tests/interactive/run.py` does.
