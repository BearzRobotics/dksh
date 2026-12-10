# Plan: stages for `|>`

Written 2026-12-07. The input was a list of suggestions from ChatGPT that the
owner passed on.

Status, 2026-12-08: the first wave, the formats, discovery through `help` and
all of the build order are done (phases 3 to 5). The second wave is not built.
`help stages` and `docs/language.md` describe what exists. In the sketches
below, `open("x.toml")` was never built: use `toml.load("x.toml")`.

## Owner's direction, 2026-12-07

- Balance usefulness against hiding real commands.
- Stages work only after `|>`.
- Discovery like PowerShell's `Get-Help`, for our own things.
- The first set is a good start but very limited.
- Structured formats: JSON, CSV, TOML, YAML, XML, using the owner's toml-zig,
  yaml-zig and xml-zig at their latest releases.

## Names that are also programs (proposed)

A stage name means the stage only directly after `|>`. In `|`, at the start of a
line and in a function call it means what it always did. To run a program of
the same name after `|>`:

    files |> command diff other.txt

`command` (already agreed) is then the one escape, nothing becomes
unreachable, and the set can be generous. `help NAME` says when a stage shares
its name with a program on `PATH`.

## Discovery (proposed)

| Want | dksh | PowerShell |
|---|---|---|
| What is there | `help stages`, `help commands` | `Get-Command` |
| How to use one | `help where`: synopsis, syntax, examples | `Get-Help` |
| What is in this data | `... \|> schema` | `Get-Member` |
| What is this name | `which NAME` | `Get-Command NAME` |

Every stage, builtin and library function has a help entry with an example. A
test fails when an entry is missing and runs the examples. The same text feeds
`help` and, later, the language server.

## First wave

| Group | Stages |
|---|---|
| Choose rows | `where`, `first`, `last`, `skip`, `uniq`, `any`, `all`, `compact` |
| Choose fields | `select`, `reject`, `get`, `columns` |
| Order and group | `sortBy`, `groupBy`, `reverse` |
| Change | `map`, `each`, `insert`, `update`, `rename`, `default`, `flatten`, `enumerate` |
| Combine | `append`, `prepend`, `merge`, `zip` |
| Summarise | `count`, `measure`, `reduce` |
| Look | `schema`, `table`, `list`, `tap` |
| Convert | `from`, `to`, `lines` |

## Second wave

`chunk`, `window`, `partition`, `scan`, `wrap`, `sample`, `shuffle`,
`transpose`, `pivot`, `assert`, `query`, `tee`; comparing collections
(`compare`, `union`, `intersect`, `difference`); a database-style join, under a
name other than `join`; the interactive `view` family, after the `ui` widgets.

## Not planned

Second names for the same thing (`distinct`, `take`, `remove`, `concat`);
`str`, `math`, `date`, `path` as stages (they are functions in expressions);
CBOR, MessagePack, JSON5, semver, bit operations, `parallel`, charts until
there is a need.

## Formats

    open("x.toml") |> get("server.port")
    ... |> to("yaml")        text |> from("xml")

| Format | Source |
|---|---|
| JSON, lines of JSON | dksh's own |
| TOML | toml-zig |
| YAML | yaml-zig |
| XML | xml-zig |
| CSV, TSV | written in dksh |

Add each library when its stage is built, pinned to the latest release then.
XML is a tree, not records: its mapping to maps and arrays needs its own short
design.

## Syntax

**Decided by the owner, 2026-12-07:** a leading dot means a field of the current
record. Bare words as in nushell (`where size > 1024`) read best, but `>` would
make them more complicated than they are worth.

    ls |> where(.size > 1024) |> sortBy(.size) |> select("name", "size")

**Also decided, 2026-12-07:** an arrow makes a short function, for items with
no fields or when the whole item needs a name. It works anywhere a function
does, not only after `|>`.

    readLines("/etc/hosts") |> where(line => startsWith(line, "127"))

No clash with variables or with `>` redirection.

**Also decided, 2026-12-07:** at the start of a `|>` line, variables keep their
`$` and a bare word is always a command.

    $files |> where(.size > 1024)
    ls -l  |> where(.size > 1024)

**Also decided:** a result is saved with `$( )`, which gives records when the
line inside ends in stages.

    var big = $(ls -l |> where(.size > 1024))

**Also decided:** ranges in brackets and in `for`, end not included.

    a[1..3]    a[2..]    a[..2]    for (i in 0..10) { }

**Also agreed:** `...args` collects any number of arguments, and `command` runs
the program behind a function or stage of the same name.

## Build order (proposed)

1. `...args`, `command`, arrows, ranges: small, and useful without the pipeline.
2. The lazy sequence type (streaming).
3. Commands as sources of `|>`, description files, `$( )` records.
4. The `.field` form and the first wave of stages.
5. Table output by default at the prompt.

Step 1 is implemented (branch `language-step1`).
