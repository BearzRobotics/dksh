# Plan: standard library and modules

Written 2026-12-07. Built in phase 3 of ROADMAP.md, `yaml` and `xml` in phase 5,
`ui` in phase 10. SPEC.md 7.2 lists what exists. CSV became `from("csv")` and
`to("csv")`, not a group. "Proposed", "today" and "none exist" below are as of
the writing.

## Decided by the owner

- New functions are grouped; some make sense ungrouped. Examine the existing
  ones and group as needed.
- Only `pub fn` is visible outside a module (as in Zig). Assumed to cover
  `pub const` and `pub class` too.
- This is a traditional shell: no Python-like library. Commands, `|`, `|>`, `>`
  and `>>` do most things.

## What belongs in the library (proposed)

A function is added only if one of these holds:

1. no command can do it (values, types, errors, signals, the terminal);
2. it works on dksh strings, lists or maps;
3. it is a cheap test or small file read used all the time in scripts.

Everything else is a command. So there is no `fs` group: listing, details,
copying and deleting are `ls`, `stat`, `cp`, `rm`.

## Grouping (proposed)

| Global | Names |
|---|---|
| Output, input | `print` `printErr` `printf` `sprintf` `readLine` `readLines` `readStdin` |
| Types | `type` `int` `float` `str` `bool` `isInstance` |
| Lists, maps | `len` `push` `pop` `keys` `values` `sort` `map` `filter` |
| Strings | `split` `join` `trim` `substr` `startsWith` `endsWith` `contains` `replace` `upper` `lower` `shellQuote` `regex` |
| Files | `exists` `isFile` `isDir` `readFile` `writeFile` `appendFile` `glob` `cwd` |
| Control | `exit` `error` `trap` `kill` `sleep` |

| Group | Functions (old name) |
|---|---|
| `path` | `base` (`baseName`), `dir` (`dirName`), `short` (`shortPath`), `join` (new) |
| `json` | `parse` (`jsonParse`), `stringify` (`jsonStringify`) |
| `time` | `now` (`now`), `format` (`date`), `measure` (`time`) |
| `sys` | `hostName`, `pid` |
| `bytes` | `len` (`byteLen`), `slice` (`byteSlice`) |
| `term` | `readPassword`, `expandPrompt`, and PLAN-terminal.md |
| `math` (new) | `min` `max` `abs` `floor` `ceil` `round` `random` |
| `ui` (new) | PLAN-terminal.md |

New globals: `indexOf`, `chars`, `width`.

Old names are removed, not kept as second names; using one says where it went.
A variable with a group's name (`path` is a likely one) hides the group; `-n`
should warn.

## Data formats

The owner, 2026-12-07: the split above is right, nothing in the wild uses dksh
yet, and TOML should be first class because their projects configure with it.

Proposed: every format is a group with the same functions.

    var cfg = toml.load("app.toml")
    cfg.server.port = 8080
    toml.save("app.toml", cfg)        // keeps the file's comments

- `json`, `toml`, later `yaml`, `csv`, `xml`: `parse`, `stringify`, `load`,
  `save`; also `from("toml")` and `to("toml")` in a pipeline.
- toml-zig keeps comments through parse, edit and write (not inside arrays and
  inline tables). A dksh map carries none, so `save` applies the map to the
  existing document instead of writing it fresh.
- TOML dates read as the `datetime` type agreed later
  (decisions/0002-date-time.md), and `save` leaves an unchanged one as it is.

## Language additions in phase 3

Agreed by the owner, 2026-12-07:

- Keep classes; no `struct`.
- `enum Name { a, b }`, used as `Name.a`.
- `switch`: a value as well as a statement; no fall-through; on enums, numbers,
  strings and ranges; an enum switch covers every value or has `else`, checked by
  `-n`; short `.a` only in arm patterns.
- Labels on loops: `outer: for ...`, `break :outer`, `continue :outer`.
- `insert` and `remove` for arrays.

## Numbers

Literals `0x`, `0o`, `0b` and `_` exist, and `int()` reads those prefixes. The
owner asked for conversion between the bases in the math library. Proposed:

- `math.hex(n)`, `math.oct(n)`, `math.bin(n)` give `"0xaf"`, `"0o257"`,
  `"0b10101111"`. An optional width in bits pads, and shows a negative number in
  two's complement: `math.bin(-1, 8)` is `"0b11111111"`.
- `int(s, base)` reads text without a prefix: `int("af", 16)`.
- `printf` gets `%b`. `%#o` stays as in C (`010`).
- Bit operators `&` `|` `^` `~` `<<` `>>` in expressions (none exist today).
  Agreed by the owner, 2026-12-07.

## Errors

Agreed by the owner, 2026-12-07, to be judged again once real scripts exist.

Handling stays optional: an uncaught error stops the script with its call stack.
Command failures keep their exit status; there are no other error numbers.

- A built-in class `Error` (`message`, `file`, `line`, `column`, `stack`), with
  `CommandError` (`status`, `argv`) and `FileError` (`path`).
- A script's own errors extend `Error` and add fields; `error(obj)` raises one.
  `error("text")` stays.
- `catch (e: Type)`, several in a row, first match wins; `catch (e)` takes all.
  An error that matches none goes on up.
- Today `e` is a map, so `keys(e)` stops working.

## Script conveniences

Agreed by the owner, 2026-12-07:

- `cli.parse(options)` for script arguments. Every script that uses it gets
  `-h`, `--help` and `-d`, `--debug`; scripts cannot reuse `-h` or `-d`.
  `--debug` sets `opts.debug` for the script to act on; the debugger is started
  with `dksh --debug script.dksh`.
- `capture(cmd)` gives `out`, `err` and `status`.
- `x orelse fallback` for `null`.
- `sys.scriptDir()`.
- `defer`, as in Zig.
- Unpacking: `var [name, port] = split(line, ":")`.
- `assert()` and `dksh --test`.
- A date and time type.

dksh is a system scripting language: networking, archives, hashing and the like
are left to programs.

## Environment

Agreed by the owner for phase 3. `env` is already a map of strings. To add:

- removing a variable: `env.NAME = null`;
- setting one for a single command: `LANG=C sort file` (an error today).

## Shell state as data

Agreed by the owner, 2026-12-07. Only what the shell alone knows; files,
processes and disks come from commands.

| What | Phase |
|---|---|
| status of each step of the last `|` pipeline | 3 |
| `sys.user`: name, uid, groups, home | 3 |
| `jobs`, `history`, `type` give records after `\|>`, text otherwise | 4 |
| history saves time, folder and status (history search needs it too) | 4 |

## Modules (proposed apart from `pub`)

- `import "disks"` finds `disks.dksh` or `disks/main.dksh`.
- Search also `/usr/local/share/dksh/lib`.
- No package manager.
