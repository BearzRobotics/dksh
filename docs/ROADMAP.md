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

## After 0.5.0

Asked for by the owner on 2026-12-08 and done, not yet released: names from
`source` in scripts, `subshell` values, `isLink` and `path.type`, zsv, a
missing command as an ordinary failure, `set`, `input`, `${value:spec}` and
`write`, and descriptions for common system tools.

## Later

Second wave of stages.

## Outside dksh

- kitty-zig: dksh uses 0.2.0, which covers the whole protocol.
- terminfo and `term.level()` were added after phase 12 as well.
- Description files: util-core has them on an unreleased branch; util-unix has
  none yet. dksh reads format version 1, with optional keys added after 0.5.0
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

For the owner to decide:

- `cmd || error("failed")` and `cmd || print("...")` are errors, since `&&` and
  `||` join commands. Allowing a call there would make a common line work.
  `cmd || print failed` runs the system's `print` program.
- `wait` with no job gives the status of a job that failed or was killed, so
  `kill %1; wait` stops a script. bash's plain `wait` succeeds.

## After the stress test: documentation

`docs/README.md` is the index. `docs/shell.md` (using the shell),
`docs/language.md` (the language), `docs/advanced-scripting.md` and
`docs/manpages/dksh-descriptions.md` were written or rewritten on 2026-12-08 for
the owner to test drive, and `tests/docs.py` runs their examples.

Found while writing them, left for the owner:

- `dksh -n` does not find an assignment to a constant (E0006 comes when the
  line runs).
- A statement such as `x + 1` says "command not found: x", with no hint that `x`
  is a variable.
- `identify` is required in a description file; a file without it is ignored
  with a message, and the format's documentation did not say so until now.
- `cmd || print("x")` and `wait` after `kill`: see the two owner questions
  above; the guides describe today's behaviour and mark both places with
  `owner-question` comments in `docs/advanced-scripting.md`.

