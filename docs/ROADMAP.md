# Roadmap

Written 2026-12-07. Details are in the plan files named in each phase. Phases 1
to 4 and the order debugger, hints, flowchart were agreed with the owner. Where
the help text, `edit` and the terminal work fall is proposed.

## Owner's rules, 2026-12-07

- The roadmap is agreed as written.
- Documentation is updated along the way, as part of each phase.
- Release after phases 1, 4, 8, 10 and 14.

## Done

- Regular expressions from regex-zig; released in 0.1.0.
- Syntax step 1 (branch `language-step1`): `...args`, `command`, arrows, ranges,
  slices, `substr`.
- kitty-zig created with the protocol code from util-terminal.

## Phases

| # | Phase | Content | Plan |
|---|---|---|---|
| 1 | Errors and strings (done, 0.1.0) | color, call stack, expanded command, exit status, trace, two bugs; strings count characters | debugging |
| 2 | Streaming (done) | lazy sequence, `yield` | interpreter, stages |
| 3 | Language, library, TOML, help, `edit` (done) | `enum`, `switch`, labels, error classes, bit operators, the script conveniences, date type, grouped functions, `pub`, TOML and JSON, `env` removal and per-command settings, `sys.user`, pipeline statuses, one embedded source of help text, `help` as text, `edit` | stdlib, terminal |
| 4 | Structured pipeline (done, 0.2.0) | commands into `|>`, description files, `$( )` records, `.field`, first stages, JSON and CSV, misspelt field check, `jobs`, `history` and `type` as records, history saving time, folder and status | stages |
| 5 | Tables and formats (done) | tables by default, the `table` and `list` stages, `width()`, YAML, XML | stages, review |
| 6 | Speed (done) | cheaper scopes and calls; numbered slots were not added (decision 0005) | interpreter |
| 7 | Debugger (done) | `--debug`, `breakpoint()`, gdb/lldb commands | debugging |
| 8 | Hints (done, 0.3.0) | `help:` lines, `--explain` | debugging |
| 9 | Flowchart (done) | ASCII and SVG | debugging |
| 10 | Terminal (done, 0.4.0; the whole graphics protocol added after phase 12) | `term`, detection, widgets, help TUI, graphics, history search | terminal |
| 11 | Editor support (done) | language server; highlighting file (`.lsh`) for Microsoft Edit | terminal |
| 12 | Documentation check (done) | every document read against the shell and brought up to date | |
| 13 | Bug hunt (done) | find and fix | |
| 14 | Usable release (done, 0.5.0) | | |

The owner added phases 11 to 14 on 2026-12-07; phase 14 is a release as well.
`docs/grammar.ebnf` is the grammar file. It changes with every phase that
changes the language, and phases 11 and 12 depend on it.

The highlighting file is `dksh.lsh`, added to the owner's Microsoft Edit
package by a patch that puts it in the right directory (owner, 2026-12-07).

## After 0.5.0 (released in 0.6.0)

Asked for by the owner on 2026-12-08 and done, not yet released: names from
`source` in scripts, `subshell` values, `isLink` and `path.type`, zsv, a
missing command as an ordinary failure, `set`, `input`, `${value:spec}` and
`write`, and descriptions for common system tools.

## Later

Second wave of stages.

## Outside dksh

- kitty-zig: dksh uses 0.2.0, which covers the whole protocol.
- terminfo and `term.level()` were added after phase 12 as well.
- Description files: util-core 0.5.0 ships 23 and util-unix 0.7.0 ships 6
  (`chgrp chmod chown id uname who`), installed to `PREFIX/share/structured/`.
  dksh reads format version 1, with optional keys added after 0.5.0
  (`records_key`, `subcommands`, `value_options`, `no_json_options`,
  `table_operands`, `prompt`), and ships its own for some system tools.

## Completion and more descriptions

Asked for by the owner on 2026-12-08 and done: argument completion, a list to
move through, history without repeats, and descriptions for the programs with
JSON output in the major packages. Left: descriptions marked untested in the
guide; zfs, whose JSON is keyed by name; programs without JSON (`ps`, `ss`,
`free`, `apt`, `nmcli`), which would need a text-table reader.

## After phase 13

Fixed in phase 13: see CHANGELOG.md. The five questions it left were answered
by the owner on 2026-12-08, taking the recommendations, and are done:

- Ctrl-Z inside a loop stays as it is (as bash does), now documented.
- `kill` is a builtin and knows job numbers.
- `f || true` handles a command failing inside `f`.
- `yaml.save` writes aliases out in full where needed.
- `{echo x}` stays an error, with a hint.

## From stress testing

Decided by the owner and done on branch `gaps`: a call may follow `&&`/`||`
(`cmd || print("failed")`), and plain `wait` succeeds after a kill
(`wait %N` gives that job's status).

## After the stress test: documentation

`docs/README.md` is the index. `docs/shell.md` (using the shell),
`docs/language.md` (the language), `docs/advanced-scripting.md` and
`docs/manpages/dksh-descriptions.md` were written or rewritten on 2026-12-08 for
the owner to test drive, and `tests/docs.py` runs their examples.

Found while writing them, all fixed on branch `gaps`: `dksh -n` reports an
assignment to a constant before anything runs; `x + 1` as a statement has a
hint; `identify` is optional in a description file; arrow functions may have a
`{ }` block body (`sig => { ... }`). `docs/language.md` was checked against the
built binary: every example runs and every function in its tables has a help entry.

## After reading language.md by hand

The prose of `docs/language.md` was read line by line on 2026-12-09, every
statement of behaviour tried against the shell, and `shell.md` and
`advanced-scripting.md` checked against it. The text is corrected. What it
found in the shell itself, seven things. All are fixed on branch `seven`:

- A keyword, `true`, `false` or `null` cannot be a name (E0121).
- `print (x)` says what the space means (E0122).
- `print(obj)`, `printErr`, `write` and `"${obj}"` call `toString()`.
- `trap(15, fn)` takes a number, as `kill(pid, 15)` does.
- An empty `NO_COLOR` counts as unset everywhere. It already did; the
  documentation was wrong, and a test now keeps it so.
- A variable that hides a group is reported where the group's function is used,
  before anything runs (E0123). Not an error: `path`, `time` and `json` are
  natural names, and a map may have such a field.
- Layering (also on branch `seven`): the last of `PS1` and `prompt()` wins, `DKSH_COLORS` takes a `+` form, `/etc/dksh/dkshrc.d/`, chained `precmd_...`/`preexec_...` hooks, and the pure formatting options dropped before `|>`.
  Not done: `complete_NAME` functions still replace each other (a user's takes the system's place).
- A map as a switch arm (E0124), several statements in `$( )` (E0125) and a bare
  number as a command now say what is wrong.

## The help screen: colors and a pager

On 2026-12-09, at the owner's request, the full-screen `help` got syntax colors
(the prompt's, off with `NO_COLOR`, `TERM=dumb` or `--no-color`) and a pager like
`less`: scrolling keys, `/` and `?` search with `n` and `N`, a position and match
count on the status line. Branch `help-pager`. Not done: mouse-wheel scrolling,
because `term.readKey` reports no mouse events (that needs mouse reporting in
`term`, a larger change).

Final documentation pass, 2026-12-09 (branch `docs-final`, not merged): the
"Common tasks" chapter, `help search`, and the Markdown man pages for dksh,
dksh-language, dksh-scripting and dksh-config, installed with the others.

## After 0.6.0 (released in 0.7.0)

Asked for by the owner on 2026-12-09 and 2026-12-10 and done: the stress-test
fixes, the system configuration under `etc/dksh` (profile, dkshrc, dkshrc.d)
with the FenrirOS prompt colors, the error message audit, `dksh fmt`, `which`,
`echo` and `\xHH`, history ranges and the picker, `hash`, the builtin options
pass (`--help` and one error form for every builtin), help grouped by category
and written in short paragraphs, the manual pages brought up to date, the UI
toolkit (widgets that work at graphics, screen and text level, the canvas, the
mouse and animation) with Tetris, Pacman, the help browser and the history
picker rewritten on it, and the tree-sitter grammar, Vim and language server
brought in step with the compiler. Breaking changes are listed in the
changelog under 0.7.0.

Left for later: the mouse in games, pixel mouse coordinates, an indeterminate
progress widget, animation in the Tetris and Pacman effects, resending
pictures only when a terminal loses them.

## After 0.7.0 (released in 0.8.0)

Asked for by the owner on 2026-12-10 and done: the debugger for programs and
machines (`--ex`, `--json`, conditional breakpoints, `tbreak`, `until`,
`watch`, `display`, trace points, crash dumps and `--postmortem`, `set
follow-fork`), a Debug Adapter Protocol server (`--dap`) with an extension for
VS Code and its open source clones (which also starts the language server),
structured tracing (`--trace=json`, `DKSH_TRACE_FILE`), `--coverage` and
`--profile`, Ziggy as a data format, better completion in the language server
(programs on `PATH`, files, `env.` names), and a login profile that completes
`PATH`. Nothing in 0.8.0 breaks a 0.7.0 script.

Left for later: the debugger stopping inside `$( )`, pipelines and `&` jobs
under DAP, data breakpoints in editors, a Ziggy schema reader, extracting the
Ziggy parser into its own package, the Neovim and Helix settings tried in the
editors themselves.

## After 0.8.0 (released in 0.9.0)

Asked for by the owner on 2026-12-11 and done: tabs as the one indent style
(`dksh fmt --indent=N` for spaces), `print` without a newline and `write`
removed, completion in the language server rewritten to fit the place (ranking,
snippets, members, options, files) with word-based suggestions turned off in
the VS Code extension, the manual pages `dksh-language(7)` and
`dksh-scripting(7)` made full manuals (generated from the guides by
`tools/mkmanuals.py`), the guides installed to `share/doc/dksh`, and a text file
without a usable `#!` line run as a dksh script. Breaking changes are listed in
the changelog under 0.9.0.

Left for later: `.editorconfig` read by `dksh fmt`, the debugger stopping inside
`$( )`, pipelines and `&` jobs under DAP, a Ziggy schema reader, the Ziggy
parser as its own package, the mouse in games, the Neovim and Helix settings
tried in the editors themselves.

## After 0.9.0 (released in 0.10.0)

Asked for by the owner on 2026-12-11 and done: boxed and colored tables with
sizes as `3.3 KB`, hints for bash habits, `source` reloading a file at the
prompt, `dksh config` (list, get, set, reset and a menu) with a welcome on first
use, starter files for `/etc/skel`, and a stress-test round. Fixed along the
way: `--words` after a variable or function name were read as a decrement.

Left from the stress test: a byte-order mark at the start of a script is not
skipped; after Ctrl-Z a pipeline job can be listed by its last command only;
Ctrl-Z inside a function stops one command and the function goes on.

## After 0.10.0 (released in 0.11.0)

Done: structured stages, `struct`, `ffi` with the separate `dksh-ffi` helper
(pointers and libraries that remember their helper, explicit crash recovery, a
protocol number, views over C memory), the PID 1 reaper, Doom in dksh, a faster
interpreter (scope masks, loop scope reuse, size-class allocator), the cheat sheet
for language models (`docs/llm.md`, `llms.txt`).

Left: fixed-slot field layout for objects (an internal change, the `object_fields`
spec pins the behaviour), a byte-order mark at the start of a script, and the
stress-test leftovers above.

## For discussion later: a shell-neutral structured-pipe spec

Raised on 2026-12-11. Not started, and not to be started until dksh's own
structured pipeline (`|>`, description files, `--json-in`) has had more use and
its bugs are found. The aim would be a spec that other shells and programs can
adopt, without changing `|` (bytes) or dictating a `|>` syntax.

The proposal that started it (a capability flag, environment variables or a
control file descriptor to negotiate formats, JSON descriptions kept as
compatibility adapters) has good principles and weaker mechanisms. Our view so
far:

- Keep `|` as bytes; make structured behavior explicit, and keep input and
  output separate. Both are already so: the `|>` you type is the boundary, and a
  description has `json_args` (output) and `json_in_args` (input).
- Discovery by running the program (`--structured-capabilities`) has side
  effects and startup cost, and few existing tools would add it. A static
  description file is nothing to execute and covers tools that already have
  `--json` (`lsblk`, `ip -j`, `systemctl`). Descriptions are the discovery
  layer, not a stopgap. Environment variables leak to child processes; a control
  descriptor is avoidable complexity.
- What a neutral spec would hold: the description-file format (already in
  `dksh-descriptions(5)`), one default framing (JSON Lines, with arrays and
  "object holding the list" kept as legacy shapes), type conventions (dates,
  sizes, non-UTF-8 paths, null), and error rules (malformed records reported
  apart from the exit status; SIGPIPE and EPIPE).
- The smallest step is publishing that text as its own repository, as with
  regex-zig. No code change is needed. It only counts once a second consumer,
  for example nushell reading `share/structured/*.json`, uses it.

Questions to settle before drafting, by testing dksh itself: what happens when
a program with a description writes invalid JSON; how a mixed `|` and `|>`
pipeline is handled; how a description is matched to a program (by name as typed
today, and whether the resolved path or a version should also count); and how
color flags, user overrides and standard error interact with the inserted
arguments.
