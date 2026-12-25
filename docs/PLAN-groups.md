# Plan: one place for every built-in function

Proposed 2026-12-12 for the owner to decide. Nothing of the moves is built. Since the proposal, `csv` and `tsv` groups were added (item 8 below), and `sys` gained `users`, `groups` and `services`.

## Why

`docs/PLAN-stdlib.md` decided that new functions are grouped and that some make sense ungrouped, to be
examined later. The groups grew (26 now); the ungrouped functions did not move. Today 311 functions are
documented: 246 live in groups and **65 are bare**. A script cannot tell from a name where a function lives, and the bare names
are ordinary words (`keys`, `values`, `type`, `input`, `join`, `slice`, `width`, `insert`, `timeout`, `error`,
`map`...) that scripts use as variable names. A variable hides the function for the rest of its scope, and
`insert` and `map` are also names of stages in `|>`, `join` is also a stage, `kill`, `sleep` and `exit` are also
commands. Nothing in the wild uses dksh yet (PLAN-stdlib.md), so moving them costs the least now.

## What exists

Groups, by size: `ui` 48, `math` 31, `term` 23, `sys` 18, `gfx` 17, `testing` 17, `path` 10, `hash` 10,
`bytes` 10, `ffi` 8, `time` 8, `log` 7, `zsv` 5; the data formats `json` `toml` `yaml` `xml` `ziggy` `ini`
`envfile` all have `parse` `stringify` `load` `save` (4 each); `csv` and `tsv` have the same four, over `from("csv")` and `to("csv")`; `base64` and `url` have `encode` and
`decode`; `table` and `cli` have `parse`.

Bare functions, by what they do (65):

| Kind | Names |
|---|---|
| Text (21) | `regex` `split` `join` `trim` `slice` `repeat` `ord` `chr` `startsWith` `endsWith` `replace` `upper` `lower` `shellQuote` `chars` `width` `toAscii` `fromAscii` `isAscii` `isUtf8` `nonAscii` |
| Files and paths (10) | `exists` `isFile` `isDir` `isLink` `readFile` `writeFile` `appendFile` `readLines` `glob` `cwd` |
| Errors and debugging (9) | `error` `assert` `breakpoint` `retry` `waitFor` `timeout` and the classes `Error` `CommandError` `FileError` |
| Lists and maps (8) | `len` `push` `pop` `keys` `values` `collect` `remove` `indexOf` |
| Language (6) | `type` `int` `float` `str` `bool` `isInstance` |
| Input and output (4) | `print` `printErr` `input` `readStdin` |
| System and processes (4) | `exit` `trap` `kill` `sleep` |
| Pipelines (3) | `pipeStatus` `map` `insert` |

## What is missing or inconsistent

1. **No group for text.** The strings are the largest bare family, and the docs already speak of a `text`
   group that does not exist (it will be called `text`).
2. **No group for errors or debugging.** `error`, `assert`, `breakpoint`, `retry`, `waitFor`, `timeout` are
   bare; `log.error` and `log.debug` exist beside them with other meanings (`log.error` writes a line,
   `error` raises); `testing.*` holds `gc`, `noLeak` and `gcStress`, which are debugging tools; `pipeStatus` is
   about the last pipeline.
3. **Files are in two places.** `path` has `stat`, `abs`, `expand`; the questions about the same path
   (`exists`, `isFile`, `isDir`, `isLink`) and `glob` are bare; reading and writing contents are bare.
   PLAN-stdlib.md refused an `fs` group because commands do the work; these few functions are what remain.
4. **`sys` is half of the system.** `sys` answers questions about the machine and the process, but `exit`,
   `trap`, `kill`, `sleep`, `cwd` are bare and `sleep` also belongs to `time`.
5. **Things that are useful outside tests live in `testing`:** `tempDir`, `tempFile`, `env`.
6. **Formatting is scattered:** `math.hex/oct/bin`, `bytes.formatSize`, `time.formatDuration`, `path.short`,
   `text.width` (bare `width`). Each is in the domain of its argument, which is right; it only needs a rule
   (below).
8. **CSV had no group** (added): it was reachable only as the stages `from("csv")` and `to("csv")`, while every other format that
   `from` reads had `parse`, `stringify`, `load` and `save`. `csv` and `tsv` now have them; the stages stay for streams. The other
   formats the stages know (`json` `jsonl` `toml` `yaml` `xml` `ziggy` `zsv`) all have groups, except `jsonl`, which could be
   `json.parseLines` and `json.stringifyLines` if a script ever needs it outside a pipeline.
7. **Same word, different meaning:** `bytes.len` / `len`, `bytes.slice` / `slice`, `bytes.hex` / `math.hex`,
   `hash.*` / the shell command `hash`, `log.level` / `term.level`.

## The rule

The point of the groups is to organize the standard library. A function is bare only if it is one of four things
(the owner added the Unix core on 2026-12-12):

- **a type or its conversion:** `int` `float` `str` `bool` `type` `isInstance`, the classes `Error`
  `CommandError` `FileError`, and `regex`;
- **the language's own words:** `print` `printErr` `input` `len` `assert` `error` `exit`;
- **the Unix core:** what a shell script already expects at top level, the dksh forms of the POSIX shell
  builtins and of `test`: `exit` `trap` `kill` `sleep` `cwd` (`pwd`) `exists` `isFile` `isDir` `isLink` (`test -e -f -d -L`)
  `glob` `readStdin` and `input` (`read`). Someone who knows `sh` finds them where `sh` has them, and they are
  few and stable;
- **a stage in `|>`** (those have their own namespace and stay as they are).

Everything else is in a group named for what its argument is or what it acts on. Names that a script is
likely to use as variables are not worth reserving.

## Proposal

New groups, and what moves into them. Old names go away and say where they went (see Mechanics).

| Group | Receives | Notes |
|---|---|---|
| `text` (new) | `split` `join` `trim` `slice` `repeat` `ord` `chr` `startsWith` `endsWith` `replace` `upper` `lower` `shellQuote` `chars` `width` `toAscii` `fromAscii` `isAscii` `isUtf8` `nonAscii` | `text.width` is the display width. `len` stays bare: it is the one word every collection answers. |
| `list` (new) | `push` `pop` `insert` `remove` `indexOf` `collect` `keys` `values` | `indexOf` is for lists and text alike and lives here. `keys` and `values` could be a `map` group instead; `list` for both is simpler. |
| `file` (new) | `readFile`→`file.read`, `writeFile`→`file.write`, `appendFile`→`file.append`, `readLines`→`file.lines`, `testing.tempDir/tempFile`→`file.tempDir/tempFile` | "load/save" stay for structured data, "read/write" for raw text. |
| `path` | unchanged | `exists` `isFile` `isDir` `isLink` `glob` stay bare (Unix core); no second spelling in the group |
| `sys`, `time` | unchanged | `cwd` `trap` `kill` `sleep` stay bare (Unix core) |
| `debug` (new) | `breakpoint` `pipeStatus` `testing.gc` `testing.noLeak` `testing.gcStress` | what a person uses to find a fault |
| `flow` (new) | `retry` `waitFor` `timeout` | the three for scripts that run unattended (docs/language.md); the name is the weakest in this plan |
| `testing` | keeps its assertions and `bench` `snapshot` `skip` `section` | |
| `log` | unchanged | `log.error` stays: it writes. `error()` raises. |

Left as they are: the format groups, `base64`, `url`, `hash`, `bytes`, `math`, `term`, `ui`, `gfx`, `ffi`,
`table`, `cli`. Of the groups that exist, `bytes` is the only one that mixes two ideas (binary data, and
`formatSize` for a size in bytes); `formatSize` could move to `math`, but it reads well where it is.

After the move 26 bare functions remain: the Unix core (`exit` `trap` `kill` `sleep` `cwd` `exists` `isFile` `isDir` `isLink` `glob` `readStdin`
`input`), the language words (`print` `printErr` `len` `assert` `error`), the conversions and types (`type` `int` `float` `str` `bool`
`isInstance` `regex`) and the three classes.

Arrays and maps are primitive types, like strings and numbers: they stay out of any group, and the functions that work on them
(`push`, `keys`, ...) go in `list`.

## Decisions for the owner

1. **How far:** decided: the rule above, with the Unix core staying bare. The Unix core gets no second spelling in a
   group (one way to do a thing).
2. **`text`** (decided: `str` is taken by the conversion `str(x)`, which stays a plain function like `int`, `float` and `bool`).
3. **`list` for both lists and maps,** or `list` and `map`.
4. **The name `flow`.**
5. **When:** one release that moves everything, after the port is merged. Doing it in pieces makes every
   script change several times.

## Design for more systems (owner, 2026-12-12)

The regrouped standard library must not need another rework when a system like Redox is added. So each function is
designed against what the systems differ in, not against Linux:

- **A function answers a question; it does not name a file.** `sys.users()` is right, `readFile("/etc/passwd")` is not:
  Redox's accounts use `;` and have no password field; macOS keeps them in a directory service. The function, not the
  script, knows where and how to read.
- **Facts that a system cannot give are `null`, never an error and never made up.** `sys.memory()` has `total: null`
  where there is no sysctl or `/proc` (Redox, today OpenBSD). The same shape on every system, so a script tests for `null`.
- **No Linux numbers or layouts in the interface.** Signal numbers, `errno` values, open flags, wait statuses, struct
  layouts and `termios` flags differ (they already differ among the BSDs). Names are the interface: `trap("USR1", f)`, not
  `trap(10, f)`; a function that returns a status returns what the system calls say, through a name.
- **Paths are not always a tree of files.** Redox has schemes (`/scheme/tcp/...`); there is no mount table file, and
  `sys.mounts()` may be empty. `path` functions work on text and do not assume `/dev`, `/proc` or `/sys`; a function that
  needs one says so in its help and returns `null` or an error that names the missing system.
- **Services, packages and network are questions with several managers.** `sys.services()` already asks the system's own
  manager (systemctl, dinitctl, rcctl, service, `/etc/rc.d`, launchctl; Redox would read its TOML units). Anything like it in the
  new groups (`sys.packages()`, `sys.network()`) takes the same shape: a record with `manager` in it and `null` for what
  that manager cannot say.
- **A system's missing call is a documented gap, not a hidden one.** Redox has no `waitid`, `accept4`, `memfd_create` or
  `getrusage`; a stdlib function that would need one falls back or says it is not available on this system. The list is
  in `docs/PORTING.md`.
- **One test per function runs on every system** (`tests/spec`, with per-system goldens where the answer differs, the
  `.only` convention where a function cannot exist). A function with no way to test it on a BSD is not finished.

### What Redox adds (from the Redox port's notes, `/stuff/git/zig-redox/REDOX-SCHEMES.md`, read from source, 2026-12-13)

- No `/proc` or `/sys`. The nearest are `/scheme/sys/{uname,cpu,memstat,context}`; `context` is a table of all processes,
  so `sys.processes()` has a source there. `/scheme/proc/<pid>/` is process control, not command line or environment.
- `sys.exe()` cannot rely on a link to the executable: `/scheme/sys/exe` is only the name given to `exec`. Use `argv[0]`
  resolved through `PATH`.
- Time spent by a process (`getrusage`) is a stub that reports success and fills nothing: a `time` function must treat
  that as unknown (`null`), not zero.
- Plain-file quirks: `mknod`/`mkfifo` make regular files, `utimensat` stores `UTIME_NOW`/`UTIME_OMIT` as times, open flags
  are not Linux's (read-only is 1). The stdlib names flags and never passes Linux numbers.
- The default login shell is `ion`, which has no `( )` and writes `2>&1` as `&>`: anything in the stdlib that builds a
  shell command line for another shell has to say which shell it writes for, or avoid one.
- A missing C library call is reported as "not implemented on this system" with a pointer to the system's library
  project, not as a crash or silence.

## Mechanics

- **Old names say where they went.** `src/builtins.zig` already has the two tables for this (`removed()` and
  `renamed()`, old name → new name; `baseName` → `path.base` is one). Add the moved names to `renamed()`; the error for an
  undefined variable then reads ``error: `split` is now `text.split` ``. Names that are variables in the script are
  not touched.
- **A migrator, so that the release does not need hand editing:** `dksh fmt --migrate` rewrites a file's calls
  to the new names. The formatter already parses and rewrites scripts; it knows what is a call and what is a
  variable. Run over `examples/`, `data/`, `tests/` and the docs it makes the repository itself the test.
- **One table drives everything:** the move table, the help entries, the completion data, the VS Code grammar,
  the language server and the manual pages all come from the same word lists. `tests/toolsync.py`,
  `tests/docs.py` and `tests/manpages.py` already fail when they disagree, which is the safety net.
- **Release notes** announce each new group name, since a script may already use it as a variable
  (docs/language.md, "Names of the built-in groups"). `text`, `list`, `file`, `debug` and `flow` are all
  plausible variable names: `dksh -n` warns for them in the same way it does for `path`.
- **`std.` stays** as the way to reach a group a variable has hidden.

## Order

1. Merge the BSD port first: this plan touches almost every file the port touched.
2. Fill `renamed()` with the move table; no function moves yet.
3. Move one family (text), run the migrator over the repository, fix what it shows, then the rest.
4. Update `docs/language.md`, SPEC.md 7.2, the manual pages and the release notes in the same change.

## Review of the library for 0.13.0 (steps 4 and 5)

A first pass over the 25 bare functions and the groups, for names, argument order and what other systems
(BSDs, macOS, a later Redox port) need. Nothing here is a bug; these are the places a script author trips.

- **File tests are bare, file reading is grouped.** `exists`, `isFile`, `isDir`, `isLink`, `glob` and `cwd` stay bare
  (Unix core, like `test -f`), while `file.read` and friends are grouped. Every one takes a path string, so a
  system whose paths name schemes (Redox `file:/...`) needs no change to them. Decided (owner, 2026-12-13): they stay bare.
- **Two ways to read standard input:** `input()` reads a line, `readStdin()` all of it. Different jobs; kept.
- **`map` is bare, `list` is a group.** `map` is lazy and works on any sequence, not only lists, so it stays bare.
- **System facts are per system.** `sys.*` functions that a system cannot answer raise an error that names the
  system (never a wrong value); the BSD and macOS runs of the golden tests check this.
