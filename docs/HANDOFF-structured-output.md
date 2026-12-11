# Handoff: structured (JSON) output across dksh, util-core and util-unix

**Historical, 2026-12-08.** The dksh part is long done, differently from step B
below: see `decisions/0003-structured-pipeline.md` and `docs/language.md`. dksh
no longer has its own regex engine (it uses regex-zig), and the dksh branches
named here are merged. The notes on util-core and util-unix were not checked
again.

Written 2026-11-14 for the next Claude (or human). Read this first, then
`util-unix/docs/decisions/0007-json-output.md` (the rules) and
`util-core/docs/decisions/0003-json-output.md` (how each command was done).

## Goal

The owner wanted dksh (a C-like Unix shell in Zig, `/stuff/git/dksh`) to be able
to pass *objects* between commands, as pwsh and nushell do, without giving up
Unix-correct `|`. The plan that came out of the conversation:

1. A value pipe `|>` in dksh that calls a function with a value, in-process.
2. A `--json` form on the owner's own utilities (util-core, util-unix) for the
   commands whose output is records or a structured value, and only those.
3. dksh natives/wrappers that run a utility with its JSON flag and parse the
   result, so a script can write `ls("/etc") |> filter(...)`.

Steps 1 and 2 are done and verified. Step 3 is **not started**.

## Decisions the owner made (do not re-litigate)

- dksh stays on its **own regex engine** (`src/regex.zig`); regex-zig 0.1.0 was
  judged not ready (no linear-time engine, no UTF-8 yet).
- dksh is now **GPL-2.0-or-later** (relicensed from MIT; 0.0.1 shipped as MIT) and
  needs **Zig 0.17.1**.
- JSON only for commands where it makes sense: records or structured values.
  Byte filters (cat, sort, sed...), actions (cp, rm, chmod...) and commands that
  print one string or number (whoami, nproc, hostname, tty, arch...) get none.
- Every change must keep the GNU text output byte-identical and must not touch
  a documented deviation. `--json` is a long option only and is **kept out of
  `--help`** (help text is compared with GNU's by the tests).
- All work is on branches so it can be discarded. Nothing is merged to `main`.

## Repositories, branches and what is on them

All four repos have clean working trees; everything below is committed.

| Repo | Branch | Commits ahead of `main` | Content |
|---|---|---|---|
| `/stuff/git/dksh` | `value-pipe` | 1 (+ this file) | `\|>` operator, golden test, docs |
| `/stuff/git/dksh` | `gpl2-zig-0.17.1` | 1 | GPL-2.0-or-later, SPDX headers, Zig 0.17.1 |
| `/stuff/git/util-core` | `structured-output` | 7 | `--json` for 14 commands, `find -json`, `tree -J` fixes |
| `/stuff/git/util-unix` | `structured-output` | 4 | `--json` for uname, id, who, the conventions |
| `/stuff/git/aimgr` | `update-md-zig-0.6.0` | 1 | vendored md-zig 0.4.0 -> 0.6.0 (owner asked for this) |

The two dksh branches are independent (both branch from `main`) and will need
merging together; expect a trivial conflict at most (`CHANGELOG.md`).
dkman and gtroff-zig already use md-zig 0.6.0; nothing else uses md-zig.

### dksh `value-pipe`
- `x |> f(a)` is `f(x, a)`; `x |> f` is `f(x)`. Implemented as a **parser
  desugar** (`parsePipeTail` in `src/parser.zig`), so the interpreter, resolver
  and tree/dump code are untouched. A chain may continue on the next line when it
  starts with `|>`. Works in expressions and at the start of a statement.
- Existing `|` is untouched.
- Test: `tests/spec/value_pipe.*` (spec suite: 61/61). Docs: "Value pipe" in
  `docs/language.md`, `docs/grammar.ebnf`, `CHANGELOG.md`.
- Limits: a statement cannot begin with a literal (`[1,2,3]` alone parses as a
  command); `|>` binds loosest, so `x |> f() == 3` needs parentheses.

### util-unix `structured-output` (commands: uname, id, who)
- `src/lib/json.zig` (string escaping; invalid UTF-8 becomes U+FFFD), a
  `writeJson` beside each text writer in `src/lib/`, `--json` in the wrappers.
- `docs/decisions/0007-json-output.md` holds **the conventions every `--json`
  command follows** (framing, key names, value types, errors). Read it.
- Tests: `sh test/test_json.sh` (12 checks), `test_uname.sh` 34/34.
- Pre-existing, **not caused by this work** (identical on `main` with GNU 9.7
  installed): `test_id.sh` 182/190 (GNU prints `...: No such file or directory`
  for unknown ids on this glibc; ours does not) and `test_who.sh` 19/89 (GNU
  printed nothing for the synthetic utmp files; cause not investigated).

### util-core `structured-output`
Library modules (all exported from `src/lib.zig`): `fileinfo`, `fsusage`,
`diskusage`, `wordcount`, `dateinfo`, `digestinfo`, `json`. Each command's text
path is unchanged; the JSON hook sits where the command already has finished
values. `docs/decisions/0003-json-output.md` has one section per command group.

| Command | Form | Output | Text baseline (unchanged) | JSON test |
|---|---|---|---|---|
| `stat` | `--json` | one object per operand | 989/989 | `test_stat_json.sh` 254 |
| `df` | `--json` | one array | 290/290 | `test_df_json.sh` 26 |
| `du` | `--json` | one array | 315/315 | `test_du_json.sh` 33 |
| `ls`, `dir`, `vdir` | `--json` | one array, `-l` semantics | 1291 / 38 / 38 | `test_ls_json.sh` 44 |
| `wc` | `--json` | one object per input + total | 82/82 | `test_wc_json.sh` 46 |
| `printenv` | `--json` | one object NAME->value | 14/14 | `test_printenv_json.sh` 15 |
| `date` | `--json` | one object per date | 3755/3755 | `test_date_json.sh` 502 |
| `md5sum`..`sha512sum`, `b2sum`, `cksum` | `--json` | one object per input | 116 each / 556 | `test_hashsum_json.sh` 69 |
| `find` | `-json` (an **action**, like `-print`) | one object per file, streamed | 1987/1987 | `test_find_json.sh` 37 |
| `tree` | none: use existing `-J` | tree 2.3.1's own shape | 741/741 | in `test_tree.sh` |

`tree`: no flag was added because `-J`/`-X` already exist and match the real
tree 2.3.1 (the reference). Extra cases found and fixed four gaps (`-f`,
`-h`/`--si`, `--timefmt`, `--du`); known leftover differences are listed in
`docs/compatibility/tree.md`.

Deliberately **left out**, with reasons in decision 0003: `factor` (numbers can
exceed 2^53, text form already trivial), `users` (covered by `who --json`),
`locate` (`@(locate x)` already yields the list), `numfmt`/`seq` (filters),
`env` (option grammar too complex; `printenv --json` covers listing).

## What still needs to happen

### A. Before anything is merged
1. Run the **whole** util-core differential suite on the branch
   (`cd /stuff/git/util-core && sh test/run_all_tests.sh`). Only per-command
   baselines were run. Also run `zig build test` and the util-unix suite.
2. Investigate the pre-existing `who` failures (70) and `id` failures (8) in
   util-unix, or decide they are environment issues and document them.
3. Review the decision records: util-unix 0007 and util-core 0003.
4. Owner decision needed: **one PR per repo or per command group**, and whether
   to bump versions / write changelog entries (util-unix `CHANGELOG.md` has an
   "Unreleased" line that mentions only uname/id/who; util-core has none).

### B. dksh integration (step 3, the real payoff; not started)
1. Merge `value-pipe` and `gpl2-zig-0.17.1` (rebuild and rerun
   `zig build test spec cli`, `tests/interactive/run.py`, the fuzzer).
2. Add a generic native, e.g. `runJson(cmd, args...)`: run `cmd` with its JSON
   flag, capture stdout, parse. Several commands emit **one object per line**
   (id, stat, wc, date, checksums, `find -json`), others one array or object, so
   a small `jsonLines()` helper is needed too. Today
   `$(id --json) |> jsonParse()` already works for single objects.
3. Named wrappers (a startup prelude in `data/`, or Zig natives):
   `statInfo`, `lsInfo`, `dfInfo`, `duInfo`, `findInfo`, `idInfo`, `whoInfo`...
   **Do not shadow the real commands** in command mode (`id`, `ls`...): use
   distinct names or a namespace. Check the resolution order in
   `docs/language.md` ("Built-in commands": function, builtin, PATH).
4. Decide how dksh finds the utilities. Default recommendation: plain PATH, so
   dksh stays dependency-free and a rescue system still works. Optional later:
   a `-Dutils` build that links `util_unix`/`util_core` as libraries so natives
   skip the fork (the library modules above are already shaped for that).
5. Golden tests for each wrapper (`tests/spec/`), docs in `docs/language.md`,
   example scripts (an `examples/` directory does not exist yet), CHANGELOG.

### C. Optional remaining `--json` work
- util-unix: `getent` (passwd, group, hosts, services only), `pinky`, `stty -a`.
  Least valuable; `id`/`who`/`uname` cover most needs.
- Convention 5 of decision 0007 (`name_bytes`, the hex of a file name that is
  not valid UTF-8) is **not implemented** for stat, ls or find: such names show
  U+FFFD in `name`. Listed in decision 0003.
- `src/json.zig` exists as two copies (util-core, util-unix). Revisit if a
  third consumer appears.

## Things that will bite you

- **Builds are slow.** A change to any shared module in util-core rebuilds ~100
  binaries (3 to 15 minutes with the machine loaded). The default Zig cache is
  not writable in the sandbox: always pass `--cache-dir <scratchpad>/zc-xx`
  (`AccessDenied` on `manifest_create` otherwise). Run builds in the background.
- **Do not edit sources while a build runs**, and do not wait with
  `pgrep -f "maker build"` (it matches its own shell and never ends); wait on
  the PID instead.
- **Tests need real GNU.** `/usr/bin` on this machine is GNU coreutils 9.7 now
  (Ubuntu tries to force uutils; the test library refuses a non-GNU oracle).
  tree 2.3.1 is `/usr/bin/tree`. findutils/grep/sed are GNU in `/usr/bin`.
- **Vacuous comparisons.** Two programs that both fail print nothing and
  "match". Every JSON comparison script guards with `[ -n "$gnu" ]`. Keep that.
- **Locale.** Run comparisons with `LC_ALL=C` (the suites do). `date`'s default
  format and `tree`'s sort order differ in `en_US.UTF-8`.
- `ls --json` forces `-l` semantics: a symlink to a directory is listed as a
  link, not descended into (unlike plain `ls`). Layout, colour and quoting
  options are accepted and ignored with `--json`. Documented in
  `util-core/docs/compatibility/ls.md`.
- `wc` keeps its documented deviation (UTF-8 code points for `-m`, ASCII
  whitespace for words); its JSON reports those counts.
- Zig formats a signed integer with a fill width as `+2009`; clamp to unsigned
  before using `{d:0>4}` (this was a real bug in `dateinfo.zig`).

## Quick verification

```
# dksh (branch value-pipe)
cd /stuff/git/dksh && zig build --cache-dir /tmp/zc test spec cli
./zig-out/bin/dksh -c 'print("${3 |> double()}\n")'     # after defining double

# util-core (branch structured-output); needs GNU oracles
cd /stuff/git/util-core && zig build --cache-dir /tmp/zc
for t in stat df du ls wc printenv date hashsum find; do sh test/test_${t}_json.sh | tail -1; done

# util-unix
cd /stuff/git/util-unix && zig build --cache-dir /tmp/zc && sh test/test_json.sh | tail -1
```
