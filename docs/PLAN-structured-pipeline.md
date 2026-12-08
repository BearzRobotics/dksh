# Plan: objects through `|>` with the real commands

Written 2026-12-07 by the Claude working on util-core and util-unix. A note for
later. It replaces step B.3 ("named
wrappers") of `HANDOFF-structured-output.md`; the rest of that file stands.

Status, 2026-12-08: built in phases 4 and 5. What differs: later decisions in
`REVIEW-language.md` and `PLAN-stages.md` (tables by default at the prompt,
`sortBy` and `groupBy`, `.field`), and decision 0003. Descriptions are read from
`structured/NAME.json` in the data directories. "Where dksh is now" and the
list of what util-core and util-unix offer are as of 2026-12-07.

## What the owner asked for

- `|` stays bytes between processes. Commands print text by default, in dksh as
  in any shell.
- `|>` carries objects, with nushell/PowerShell-like stages (sort, where, uniq,
  format, ...) that make no sense on a `|`.
- The commands are the real ones (util-core, util-unix, others), not hundreds of
  builtins rewritten inside the shell.
- Programs do **not** guess that their input is JSON. dksh knows when it is
  passing objects, so it says so with a flag.

## Where dksh is now

`x |> f(a)` is `f(x, a)`, a parser desugar (`parsePipeTail` in
`src/parser.zig`). The left side is a value. A command cannot be the left side
yet.

## Plan

### 1. A command as the source of a chain

    ls /etc |> where(fn(f) { return f.size > 4096 }) |> sort_by("size")

When a command line is followed by `|>`, dksh:

1. finds the program (usual resolution order),
2. looks up its description (below),
3. adds the JSON option, runs it, and parses standard output into an array of
   maps. Standard error and the exit status behave as for any command.

A program with no description gives an array of lines, as `@( )` does.

### 2. Stages are dksh functions

`where`, `sort_by`, `uniq`, `select`, `first`, `last`, `group_by`, `table`.
Stages exist only after `|>`, so one called `sort` or `uniq` does not shadow
the command used with `|`. `filter` and `map` work today. A shorter form such as `where size > 4096` would be new syntax: decide
later.

### 3. The end of a chain

- Standard output is a terminal: print a table, using the description's default
  columns (an `ls` record has about 30 keys).
- Otherwise: one JSON object per line, so redirection keeps the data.
- A stage that turns records into text (`to_text`) leads back to `|`.

### 4. Feeding records to a command

    find . -name '*.o' |> rm

Preferred: dksh takes each record's path and passes the paths as arguments
after `--`, in batches. This works with any program, including ones with no
JSON support. Where a path has `path_bytes` (not valid UTF-8), use those bytes.
A record without a path is an error, never skipped. A record with
`"total": true` is a sum, not a file (`du -c` has `"path": "total"` on it):
leave it out.

**Decided by the owner, 2026-12-07: the command runs directly.** No extra stage
is needed (the owner: the risk is real, but `| xargs rm` has it already).

So a name after `|>` resolves in the usual order: a function (stages included),
then a builtin, then a program. This changes today's rule that the name is
always a function. A stage named like a command (`sort`, `uniq`) therefore wins
after `|>`; the program is still reachable by its path.

With no records, do not run the command at all, so that nothing can fall back
to "the current directory".

### 5. Description files, not wrapper scripts

util-core installs `share/structured/NAME.json` for each command with records
in or out; the format is in util-core's `data/structured/README.md`. Anything
else (`ip -j`, `lsblk -J`) can be added by writing such a file. For `ls`:

    {
      "version": 1,
      "command": "ls",
      "identify": ["--json[=lines]"],
      "json_args": ["--json=lines"],
      "path_key": "path",
      "columns": ["name", "type", "size", "mtime", "user", "group", "mode_string"],
      "types": { "size": "bytes", "mtime": "epoch_seconds" }
    }

- `identify`: strings the program's `--help` must contain, so that GNU `ls` (or
  an older util-core) is not given an option it lacks. Cache the answer per file
  and mtime.
- Read descriptions from the system data directory and the user's own, never
  from the current directory: a description adds arguments to a command.

## What util-core and util-unix offer today, and what is missing

Today (util-core 0.4.0, util-unix 0.6.0): `--json` on `ls dir vdir stat df du
wc date printenv`, the checksum tools, `grep` (ripgrep's shape), `diff cmp
diff3 sdiff`, `uname id who`; `find -json`; `tree -J`. Listings are one array,
per-operand commands one object per line. The rules are in
`util-unix/docs/decisions/0007-json-output.md`.

Done after those releases (in util-core's `features` branch, unreleased): every
file record has `path`, and `path_bytes` for a name that is not UTF-8; `ls`,
`du` and `df` take `--json=lines`; `rm cp mv stat du wc touch shred` and the
checksum tools take `--json-in`.

Still to come: descriptions and `--json-in` for util-unix commands.
