# Roadmap

Updated 2026-12-18 (0.16.0-alpha.5 released; 0.15.0 is the last full release). The history of each release is in CHANGELOG.md; the decisions are in the `docs/PLAN-*.md`
files and `docs/decisions/`. This file says what is next and in what order.

## Owner's rules

- The roadmap is agreed as written; the owner changes it.
- Documentation, examples, the editor files (VS Code, tree-sitter, Vim, the language server) and the manual
  pages are updated in the same change as the feature, and `tests/docs.py`, `tests/toolsync.py` and
  `tests/manpages.py` fail when they are not.
- A release is tested on the test machine and its virtual machines as well as on the development machine.
- Scripts shipped with dksh use nothing beyond what Ghostty supports of the kitty graphics protocol.

## Released

0.1.0 to 0.15.0, in order: errors and strings, streaming, the language and library, the structured pipeline,
tables and formats, speed, the debugger and DAP server, hints, flowcharts, the terminal and its widgets, editor
support, documentation, a bug hunt, regular expressions, completion and descriptions, `dksh config`, `dksh fmt`,
`struct`, `ffi`, Doom in dksh, the cheat sheet for language models, the BSDs and prebuilt packages, the regrouped
standard library and its audit, the tooling cycle (profiler, `plist`, ZFS descriptions, data breakpoints). See CHANGELOG.md.

## Schedule

One theme per release cycle, in this order. The owner changes it.

| Release | Theme | What is in it |
|---|---|---|
| **0.12.0** (released 2026-12-13) | The BSDs and prebuilt binaries | FreeBSD, NetBSD, OpenBSD, macOS; prebuilt packages for Linux (musl, glibc) and the BSDs |
| **0.13.0** (released 2026-12-13) | The standard library to script in | Regroup, shortcomings, every example and document, the editors and syntax highlighting (VS Code, tree-sitter, Vim, language server), then the full bug audit |
| **0.14.0** (released 2026-12-13) | Tooling | The profiler (flamegraphs), `plist`, ZFS descriptions, data breakpoints, whole-pipeline jobs; the rest moved on (see below) |
| **0.15.0** (released 2026-12-14) | Modules shipped as `.dksh` files | The systemd journal and the Windows-disk readers, loaded the way a user loads their own builtins |
| **0.16.0** | Hardening and daily-driver readiness | Fuzzing, stress and resource tests, pty and recovery tests, FFI failure tests, performance baselines, cross-platform matrix, soaks; the plan is `docs/PLAN-hardening.md` |
| later | Unscheduled | Ziggy, terminal and games, the shell-neutral structured-pipe spec, Redox (waits for upstream Zig) |

## 0.12.0: the BSDs and prebuilt binaries (released 2026-12-13)

dksh runs on FreeBSD 15, NetBSD 11.1, OpenBSD 8.0 and macOS 15 (Intel and Apple silicon), with `ffi` on the three BSDs.
Prebuilt packages for Linux (musl and glibc), FreeBSD, NetBSD and OpenBSD, with checksums, are on the release page.
The changelog and `docs/PORTING.md` say what differs between the systems.

Known gaps, written down, not hidden: no prebuilt macOS package and no `dksh-ffi` for macOS; `tests/spec/feed` is
skipped on macOS (its file systems refuse non-UTF-8 names); `write_full` is skipped on macOS and OpenBSD (no
`/dev/full`); the macOS interactive suites have no runner. Redox stays on branch `redox` until an upstream Zig
supports the target.

## 0.13.0: a stdlib to script in (released 2026-12-13)

**Done.** All eight steps below were carried out; the history is in CHANGELOG.md.

Goal, from the owner: a shell in which one can start scripting for real, because the standard library has stopped
moving. The plan is `docs/PLAN-groups.md`. The full audit is the last step: the rework changes a lot of code, so an
audit before it would be done twice.

1. Merge the port first (the regrouping touches almost every file).
2. Fill the table of moved names (`renamed()` in `builtins.zig`) so an old name says where it went; add
   `dksh fmt --migrate`.
3. Move the families: `text`, `list`, `file`, `debug`, `flow`; the Unix core (`exit` `trap` `kill` `sleep` `cwd`
   `exists` `isFile` `isDir` `isLink` `glob` `readStdin` `input`) and the language words and types stay bare. No
   aliases: one way to do a thing.
4. Design every function so that a new system (Redox is the next candidate) needs no rework of the library: the rules
   are in `docs/PLAN-groups.md`, "Design for more systems", and "What Redox adds".
5. Look for every shortcoming of the standard library: functions that scripts keep rewriting, inconsistent names and
   argument orders, errors that do not say enough, missing options, formats and system facts that only one system has.
6. Language small fixes that belong with it: a byte-order mark (the three bytes `EF BB BF` that some Windows editors
   put at the start of a UTF-8 file) is not skipped at the start of a script, and fails the first line;
   `complete_NAME` functions replace each other instead of chaining; fixed-slot field layout for objects.
7. Editors, with the syntax highlighting: every example, document, manual page, the VS Code and tree-sitter grammars,
   the Vim files and the language server brought to the new names; the Neovim and Helix settings tried in the
   editors themselves; `.editorconfig` read by `dksh fmt`.
8. **The full bug audit of the source**, last, tested on the test machine and every virtual machine. Every suspected
   bug is first reproduced there (a finding that cannot be reproduced is dropped or noted, not fixed). Then the
   documents and editor files are checked once more, and the release is made.

## 0.14.0: tooling (released 2026-12-13)

One cycle for what was left of the tools; each item is independent.

- **Debugger:** (done: data breakpoints in editors; child sessions for `$( )`, pipelines and `&` jobs under DAP).
- **Job control:** (done: a stopped pipeline is listed whole; Ctrl-Z in a function or loop stops the whole line).
- **`ffi`:** (done: the hardening list is implemented and every case is in `tests/ffi_safety.sh`: crash, stale handles after close and restart, protocol check, a stand-in helper that misbehaves; nothing is open.)
- **Descriptions:** (zfs done; a BSD tool that Linux also has under the same name, such as `wc`, `du` and `last`, gets no description: `|>` would give records there and text lines on Linux, and the `feed` test caught it); the entries marked untested in the guide; more FreeBSD, NetBSD and
  OpenBSD tools (those that print text go through `table.parse`).
- **macOS extras:** (done: the `plist` reader) a property-list reader (XML and binary) for launchd, preferences and `SystemVersion.plist`;
  a description for `system_profiler -json`.
- **Profiler (flamegraphs), from the owner, 2026-12-13:** run dksh and get a flamegraph of it running, to find what
  to make faster. Tools on the development machine: `perf` and Brendan Gregg's FlameGraph scripts
  (`stackcollapse-perf.pl`, `flamegraph.pl`, `difffolded.pl`), cloned at `/stuff/agit/FlameGraph`.
  - **Route A, outside dksh (first):** an optimized build that keeps its symbols (`-Doptimize=ReleaseFast`, not stripped),
    `perf record -F 997 --call-graph dwarf -- dksh bench.dksh`, `perf script`, `stackcollapse-perf.pl`, `flamegraph.pl`.
    A script in `tools/` does the three steps and writes the SVG. Needs no change to dksh.
  - **Benchmarks, one file each,** so a graph answers one question: arithmetic in a loop (interpreter overhead); variable
    reads (scope lookup); function calls (frames and arguments); parsing a very large script (lexer, parser); a large
    JSON pipeline; repeated external commands (process creation); repeated `ffi` calls (the socket to `dksh-ffi`);
    interactive startup.
  - **Off-CPU graphs** as well as CPU ones: a CPU profile does not sample a sleeping process, so a dksh that waits
    for the `ffi` helper or a child would look efficient. Differential graphs (`difffolded.pl`, red for more, blue for
    less) before and after a change, with the same workload and sampling rate.
  - **Route B, inside dksh (second):** `dksh --profile FILE script` samples the dksh call stack on a timer, a script's
    functions and the builtins they call, and writes folded stacks; a small dksh program turns them into an SVG or a
    picture in the terminal. This shows the script's view, which route A cannot.
  - The BSDs have their own profilers (`pmcstat` on FreeBSD, `kdump`/`ktrace`); only Linux is in scope for the first
    version.

## 0.15.0: modules shipped as `.dksh` files (released 2026-12-14)

The systemd journal (today `examples/journal`) and the Windows-disk readers (below) ship as real `.dksh` files, not
as examples. They load the way a user loads their own custom builtins: a module is a file that `import` runs once, and a
`dkshrc.d` drop-in (or a profile) imports it so that its functions are there in every shell. Needs designing: where
the files install (a system module directory next to `share/dksh/`), the one-line drop-in that enables each, whether the
functions appear as a group (`journal.read`), how a module says it needs `ffi` and a library (the journal does), and
what it does when that is missing (a clear error, as `journal.available()` does now).

- **The systemd journal:** `journal.read`, `journal.send`, the viewer; uses `ffi` and `libsystemd`.
- **Windows-disk readers**, from the owner, 2026-12-12; many Linux rescue disks are also used on Windows machines.
  Offline and read-only first:
  - **Registry hives** (`regf`: SYSTEM, SOFTWARE, SAM, SECURITY, NTUSER.DAT, and the boot configuration `BCD`): keys,
    values, last-write times, and the questions people ask, such as installed programs, services and how they start,
    the machine name and time zone, the Windows version, run-on-login entries, and the local accounts (names and
    state, not passwords). Changing a hive only after reading works.
  - **Event logs** (`.evtx`) as records, so `|> where(.level == "error")` works on a dead system's logs.
  - **Disk layout:** MBR and GPT partition tables, filesystem signatures, BitLocker detection (never an unlock).
  - **Other plain Windows files:** `unattend.xml`, scheduled-task XML, `boot.ini`, `hosts`.
  - Mounting stays the system's job (`ntfs-3g`, `mount`): dksh reads the files, it does not reimplement a driver.
  - Open questions: native Zig readers if the registry is too slow in dksh; which of these may write.

- **Tooling left-overs from 0.14.0, moved here by the owner (2026-12-13), with the language server and the debugger
  "flushed out and done in this release":**
  - The language server and the debugger audited end to end: every request, every stop reason, every editor feature
    in `docs/shell.md` has a test.
  - The untested entries in the descriptions guide (they need root or hardware) stay in the backlog.
- **Tests that keep the modules honest** (`tests/modules.py`, in `zig build spec`).

## 0.16.0: hardening and daily-driver readiness (alpha.1 released 2026-12-15)

The plan is in `docs/PLAN-hardening.md`: language and parser stress tests, permanent fuzzing, memory and resource
tests, pipeline and structured-pipeline torture tests, pseudo-terminal tests of the interactive shell, FFI failure
tests, file system and resource-exhaustion tests, FenrirOS recovery tests (including PID 1), tests of the module
mechanism, performance baselines against other shells, real administrative workloads, the platform matrix, and
the soaks. The rule: every defect found is traced to its cause and its class, and gets a regression test. The
regression corpus is collected from now on. Language deficiencies found are listed for 0.17.0.
Wider command completion (completion files, argument sources, descriptions in the list) is part of it, at the owner's request. The release was planned as one alpha, 0.16.0-alpha.1; 0.16.0-alpha.2 (2026-12-18) followed with the MCP server, and alpha.3 and alpha.4 with the longer welcome and `--welcome`, and alpha.5 (2026-12-19) with the VS Code extension and the MCP server in the release. The project now rests until it has had real use.

## Unscheduled

- Ziggy: a schema reader; the parser as its own package.
- Terminal and games: the mouse in games, pixel mouse coordinates, an indeterminate progress widget, animation in the
  Tetris and Pacman effects, resending pictures only when a terminal loses them.
- Redox: back on the schedule when an upstream Zig supports the target (branch `redox`, `docs/PORTING.md`).
- The shell-neutral structured-pipe spec (below).
- Zig's own fuzzer (`zig build test --fuzz`): look again with a later Zig. In 0.17.1 the parser fuzz test crashes inside the
  collector (`gc.zig`) and then reports a corrupted coverage file; the cause is unknown (the collector is not
  thread-safe, and the fuzzer may use threads). The Python fuzzers in `zig build spec` cover the parser, LSP and DAP meanwhile.

## Work queue (2026-12-13 and after)

What Claude works through without being asked again, in order. Outward steps need the owner's word each time: a push of
a branch, a release. `main` is merged only for a release.

1. 0.12.0: done (released, dkbuild told).
2. 0.13.0: done (the regrouped library, the audit, released 2026-12-13).
3. 0.14.0: done (tooling, released 2026-12-13).
4. 0.15.0: done (modules shipped as `.dksh` files: journal, disk, registry, evtx, winfiles; the tooling left-overs; released 2026-12-14).
5. Take in the Redox scheme work-up when Redox is back on the schedule (`docs/PORTING.md`).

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
