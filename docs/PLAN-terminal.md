# Plan: terminal graphics, TUI widgets, `help` and `edit`

Written 2026-12-07. Built in phase 10 (2026-12-08) except where "Not built"
says otherwise. The functions are described in
`manpages/dksh-terminal.md`; the sections below are the plan as written.

The language server and the Microsoft Edit highlighting at the end were built in
phase 11 (no formatting, and Edit needs a source patch: `editors/`).

## The graphics protocol

Phase 10 offered part of it. On 2026-12-08 dksh moved to kitty-zig 0.2.0 and now
offers all of it (`docs/manpages/dksh-terminal.md`). The owner's rule: the
standard library covers the whole protocol, but what dksh ships uses only what
Ghostty supports, since the owner's terminal engine is built on libghostty-vt.

Choices made:

- The names stay in `term`, with settings maps, not one function per key.
- Commands wait for the terminal's answer unless `check: false`.
- The files a terminal deletes are made by dksh, never named by a script.
- Under tmux the attributes request is not used to end the wait for support:
  tmux answers it itself.

Not built: GNU screen passthrough.

## Not built

Also not built: leaving commands that start with a space out of the history in
any new way, and a split-layout widget (`help` places two boxes itself).

Tried on Kitty 0.45.0 and Ghostty 1.3.1 under a virtual X server, 2026-12-08.
Not tried: other terminals, tmux itself, a terminal on another machine.

## kitty-zig

The protocol code is its own library,
https://github.com/BearzRobotics/kitty-zig, and dksh uses release 0.2.0. Its
README says what Kitty and Ghostty were seen to do. Gaps are fixed there.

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
