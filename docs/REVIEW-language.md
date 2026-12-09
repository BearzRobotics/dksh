# Language review before the new features

Written 2026-12-07, for decisions by the owner. It covers what
`PLAN-structured-pipeline.md` and `PLAN-terminal.md` need from the language.
"Today" lines were checked on the `value-pipe` build; the rest is proposal.

Status, 2026-12-08: acted on. Section A and the table of defaults are built
(phases 2 to 5), and section B too, with slices and ranges written `a[0..2]` and
`for (i in 0..n)` rather than `slice()` and `range()`. At the prompt,
`command ls` and options about text give plain output. The text below is the
record of the decisions and is not updated.

## Owner decision, 2026-12-07: structured output is the default

For programs that support `--json`, dksh uses it by default, to give the kind
of output nushell and pwsh give. This replaces "commands print text by default"
in `PLAN-structured-pipeline.md`.

The owner confirmed it the same day: a program with `--json` gives
nushell/pwsh formatting. The programs are known from description files, which
carry the `--json` and `--json-in` options, and this is to be documented.

util-core 0.5.0 (and util-unix 0.7.0) ship these, installed to `PREFIX/share/structured/` (was the `features` worktree;
`data/structured/README.md` is the reference). It differs from the shape in
`PLAN-structured-pipeline.md`:

- installed as `share/structured/NAME.json`, read only from the system and user
  data directories;
- `identify` lists strings that `--help` must contain, not `--version`;
- `json_in_args` and `json_in_needs` say how to feed a program records, and
  `json_args_at` where the JSON option goes.

dksh should read this format and keep no list of its own. When a description
has `json_in_args`, use it for `|> rm` and the like, which avoids argument
length limits; otherwise pass paths as arguments. The manual lists what is
supported and how to add a description.

Where the default applies, below, is the working reading. The owner has not
said anything about scripts in particular:

| `ls` ... | dksh runs | Result |
|---|---|---|
| at the prompt, output to the terminal | with the JSON option | a table |
| `\|> where(...)` | with the JSON option | records |
| `\| grep x`, `> file`, `$(...)`, `@(...)` | unchanged | the program's own text |
| in a script, not piped to `\|>` | unchanged | the program's own text |

The last two rows keep `|` as bytes and keep scripts predictable.

Still to settle: how to ask for the plain text at the prompt (`command ls` is
the natural way), and what happens with options that only shape text
(`ls --color`, `-C`, `-1`), which `--json` ignores. Proposal: such an option
means the user wants text.

This also removes most of the reason to wrap `ls` for colour: the table
renderer can colour by file type itself.

## Owner's answers to section A, 2026-12-07

- (2) `name()` meaning "my function" is fine.
- (3) `sortBy` and `groupBy`.
- (4) Asked whether to add streaming. Recommended: yes.
- (5) Settle it with the util-* projects. Questions sent to the util-core
  session (which covers util-unix) and the util-terminal session.

## What the util-* sessions answered, 2026-12-07

Reported by those sessions; not checked from dksh.

- Description format version 1 can be built against. Expect only new keys, so
  ignore unknown ones. Files install to `PREFIX/share/structured/`.
- util-core: `features` branch, no release date. util-unix does not ship
  descriptions yet. util-terminal has them in `master`, local only.
- A table must: keep `"total": true` rows out of sort, where and group, and
  show them apart; hide `*_bytes` keys but pass `path_bytes` on; cope with null
  and missing values; show a `shape: "map"` result and a lone record as
  key/value; cope with arrays and objects in a cell.
- A table must also replace control characters in cells (names are untrusted)
  and honour `NO_COLOR`.
- `tree -J`, `grep --json` and the diff tools have no description on purpose:
  plain JSON, not tables.
- Line-by-line output: `find -json`, `stat`, `wc`, the checksum tools, and
  `ls`, `du`, `df` with `--json=lines`.

## A. Decide before building the pipeline

### 1. What may start a `|>` chain

Today: `x |> print` at the start of a statement fails with `command not found:
x`, and `printf "a\n" |> f` fails with `empty command`. The plan adds commands
as sources, so a bare first word becomes ambiguous.

Proposal: a declared variable is a value; anything else is a command. dksh
already knows which names are declared and uses that for assignment.

### 2. Functions that wrap commands

With `fn ls(...args) { command ls --color=auto @args }`, what is
`ls |> where(...)`? Under "function first" it is the function, which prints
text and returns nothing, so the interactive wrapper breaks the pipeline.

Proposal: a command-style source of `|>` (`ls -l |> ...`) skips user functions
and runs the program with its description. A call (`ls() |> ...`) uses the
function's return value.

### 3. Names after `|>`

Today `sort`, `map` and `filter` are ordinary global functions, and `x |> f` is
exactly `f(x)`. The plan wants stages that exist only after `|>` and, failing
that, programs.

Superseded by the owner's direction in `PLAN-stages.md`: stages work only after
`|>`, and `command` reaches a program of the same name.

Also: library names are camelCase (`jsonParse`, `readLines`), the plan writes
`sort_by` and `group_by`. Proposal: `sortBy`, `groupBy`.

### 4. Streaming

Today `|>` is a plain call, so each stage receives a finished array. The plan's
`--json=lines`, "show results before the command ends" and an early stop after
`first(10)` need a lazy sequence type that stages and `for` can consume.

This is the largest choice here. Adding it later changes what every stage
accepts. Proposal: design it now, even if the first stages are eager.

### 5. What a record knows about itself

Description files give column order and types (`bytes`, `epoch_seconds`).
Today a map carries neither, so `table` cannot use them after a few stages.

Proposal: the sequence from (4) carries the description; a stage that changes
the shape (`map`) drops it.

## B. Gaps that make scripts awkward

| Need | Today | Proposal |
|---|---|---|
| Short predicates | `fn(f) => expr` is an error; write `fn(f) { return expr }` | add `=>` |
| Any number of arguments | none | `...args` (agreed) |
| Run the program behind a function | full path only | `command` (agreed) |
| Slices and ranges | `a[0..2]` is an error, no `range` | `slice()`, `range()` |
| Text by character | `len("héllo")` is 6, `s[1]` is half a character | `chars()`, `width()`, `slice()`; widgets and tables cannot align without `width` |
| Misspelt field | `r.sizee` is `null`, so `where` silently keeps nothing | `where` and `sortBy` reject a field no record has |
| Options for widgets | no named arguments | pass a map; no new syntax |

## C. Already fine

- `m.f(1)` works as a statement, so `term.` and `ui.` can be built-in maps.
- `readFile` and `writeFile` keep NUL bytes (3 written, 3 read), which the
  graphics work needs. Other string functions were not checked for this.
- A `|>` chain may continue on the next line inside a call.

## Suggested order

1. Decide section A.
2. Add the section B items, which are small and independent of each other.
3. Then the pipeline, then the terminal work.

`edit`, `command` and the `term` primitives do not depend on section A.
