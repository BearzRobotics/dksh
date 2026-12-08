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
| 10 | Terminal (done, 0.4.0; the rest of the graphics protocol waits on kitty-zig) | `term`, detection, widgets, help TUI, graphics, history search | terminal |
| 11 | Editor support (done) | language server; highlighting file (`.lsh`) for Microsoft Edit | terminal |
| 12 | Documentation check (done) | every document read against the shell and brought up to date | |
| 13 | Bug hunt | find and fix | |
| 14 | Usable release | | |

The owner added phases 11 to 14 on 2026-12-07; phase 14 is a release as well.
`docs/grammar.ebnf` is the grammar file. It changes with every phase that
changes the language, and phases 11 and 12 depend on it.

The highlighting file is `dksh.lsh`, added to the owner's Microsoft Edit
package by a patch that puts it in the right directory (owner, 2026-12-07).

## Later

Second wave of stages.

## Outside dksh

- kitty-zig: released 0.1.0 with the full protocol on 2026-12-08, after dksh's
  phase 10. dksh still pins an earlier commit (c19a0fa); moving to it is open.
- Description files: util-core has them on an unreleased branch; util-unix has
  none yet. dksh reads format version 1.

## Known problems for phase 13

- At the prompt, Ctrl-C ends the current command but not the loop around it.
- Under `ulimit -v` below about 256 MB, dksh aborts at startup: the collector
  cannot reserve its heap.
- `if (test -d x)` is read as an expression and fails to parse.
- `cmd || break` and `cmd || continue` fail with "command not found", with no hint.
- `break` and `continue` outside a loop are accepted, also by `-n`.
  `dksh -c 'echo a; break; echo b'` ends after `a` with status 0. In a function
  they end the caller's loop:
  `while (true) { fn f() { break }; f(); print("x") }` prints nothing and ends.
- A hint shows an internal name: `dksh -c 'var a = ["x"] |> where(.size > 1)'`
  says ``help: write `len(\x00item)` ``.
- `%=` does not exist: after `var a = 1`, `a %= 2` is "command not found: a",
  with no hint, and `-n` accepts it.
- Question, not clearly a bug: `|` binds looser than `&`, `^` and `orelse`
  (SPEC 5.11). In Zig they share one level. `-c 'print(6 & 3 | 4)'` and its like
  agree, but `print(4 | 1 & 3)` is 5 here and 1 in Zig.
- The line editor counts one column per character, so wide characters can
  misplace the cursor on the input line, although `width()` knows better.
