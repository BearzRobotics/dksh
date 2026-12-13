# Roadmap

Updated 2026-12-12. The history of each release is in CHANGELOG.md; the decisions are in the `docs/PLAN-*.md`
files and `docs/decisions/`. This file says what is next and in what order.

## Owner's rules

- The roadmap is agreed as written; the owner changes it.
- Documentation, examples, the editor files (VS Code, tree-sitter, Vim, the language server) and the manual
  pages are updated in the same change as the feature, and `tests/docs.py`, `tests/toolsync.py` and
  `tests/manpages.py` fail when they are not.
- A release is tested on the test machine and its virtual machines as well as on the development machine.
- Scripts shipped with dksh use nothing beyond what Ghostty supports of the kitty graphics protocol.

## Released

0.1.0 to 0.11.0, in order: errors and strings, streaming, the language and library, the structured pipeline,
tables and formats, speed, the debugger and DAP server, hints, flowcharts, the terminal and its widgets, editor
support, documentation, a bug hunt, regular expressions, completion and descriptions, `dksh config`, `dksh fmt`,
`struct`, `ffi`, Doom in dksh, the cheat sheet for language models. See CHANGELOG.md.

## Next release: the BSDs and prebuilt binaries

Goal: dksh runs everywhere Zig has a libc for, and the release ships binaries.

- **Ported (branch `bsd-port`, not merged):** FreeBSD, NetBSD (golden and interactive tests pass on both), the
  `sys.*` facts through sysctl, the terminal through terminfo (NetBSD's `terminfo.cdb` is read too), the
  system startup directory by target, `sys.users`, `sys.groups`, `sys.services`, libxo descriptions for FreeBSD's
  tools. macOS compiles and has a CI job that has never run.
- **To do before the release:** OpenBSD (install a VM, memory and mount facts, run both suites); a table of each
  BSD's configuration files against the dksh parser that reads them, and the gaps (`docs/PORTING.md`); the final run
  of every suite on Linux, FreeBSD, NetBSD and OpenBSD; merge the branch.
- **Prebuilt packages:** Linux musl and glibc, FreeBSD, NetBSD and OpenBSD (each with its `dksh-ffi` where the
  system allows it), a checksum file, and a note to dkbuild.
- **macOS:** unverified until the CI job runs; not a reason to hold the release.
- **Redox** is not a priority. It lives on branch `redox` (a libc file option and the relibc differences in the
  shim) until an upstream Zig supports the target; the owner is waiting to hear whether upstream support is
  possible. What to do meanwhile: read how Redox keeps its configuration (`/etc`, `/scheme`) so the table above has a
  Redox column, as for the BSDs.

## The release after: a stdlib to script in

Goal, from the owner: a shell in which one can start scripting for real, because the standard library has stopped
moving. The plan is `docs/PLAN-groups.md`.

1. Merge the port first (the regrouping touches almost every file).
2. Fill the table of moved names (`renamed()` in `builtins.zig`) so an old name says where it went; add
   `dksh fmt --migrate`.
3. Move the families: `text`, `list`, `file`, `debug`, `flow`; the Unix core (`exit` `trap` `kill` `sleep` `cwd`
   `exists` `isFile` `isDir` `isLink` `glob` `readStdin` `input`) and the language words and types stay bare. No
   aliases: one way to do a thing.
4. Design every function so that a new system (Redox is the next candidate) needs no rework of the library: the
   rules are in `docs/PLAN-groups.md`, "Design for more systems".
5. Look for every shortcoming of the standard library: functions that scripts keep rewriting, inconsistent names
   and argument orders, errors that do not say enough, missing options, formats and system facts that only one
   system has.
6. Bring every example, document, manual page, the VS Code and tree-sitter grammars and the language server
   to the new names.
7. **A full bug audit of the source**, the last step of the stdlib rework and done after it: the rework changes a lot of
   code, so an audit before it would have to be repeated. Tested on the test machine and every virtual machine, before the
   release. (The release before this one, with the BSDs, is only tested on every system, not audited.)
   Every suspected bug is first reproduced on the test machine (a virtual machine for the BSDs); a finding that cannot be
   reproduced is dropped or noted, not fixed. Then the documents, manual pages, Vim, tree-sitter and VS Code files are
   brought up to date, and the release is made.

## The release after that: rescue-disk modules

Idea from the owner, 2026-12-12; nothing is designed yet. Many Linux rescue disks are also used on Windows machines,
so dksh could ship a few optional modules (like `examples/journal`, written in dksh, not part of the core) that read
what an administrator needs from a Windows disk, offline and read-only first:

- **Registry hives** (`regf`: SYSTEM, SOFTWARE, SAM, SECURITY, NTUSER.DAT, and the boot configuration `BCD`): keys,
  values, last-write times, and the questions people actually ask, such as installed programs, services and how they
  start, the machine name and time zone, the Windows version, run-on-login entries, and the local accounts (names
  and state, not passwords). Changing a hive (enabling a service, fixing a boot entry) only after reading works.
- **Event logs** (`.evtx`) as records, so `|> where(.level == "error")` works on a dead system's logs.
- **Disk layout:** MBR and GPT partition tables, filesystem signatures, and BitLocker detection (never an unlock),
  for Linux disks as much as Windows ones.
- **Other Windows files** that are plain data: `unattend.xml`, scheduled-task XML, `boot.ini`, `hosts`.
- Mounting stays the system's job (`ntfs-3g`, `mount`): dksh reads the files, it does not reimplement a filesystem
  driver.

The modules are written in dksh over `bytes`, `file` and `hash`, which makes them a test of the standard library from the
release before. Open questions for the owner: native Zig readers instead of dksh modules if the registry is too slow;
which of these may write; whether they ship in the main package or apart.

## Backlog

Nothing here is scheduled. Items are what earlier phases left, with the stale ones removed.

- Language: a byte-order mark at the start of a script is not skipped; fixed-slot field layout for objects (an
  internal change, `object_fields` pins the behaviour); `complete_NAME` functions replace each other instead of
  chaining.
- Job control: after Ctrl-Z a pipeline job is listed by its last command only; Ctrl-Z inside a function stops one
  command and the function goes on.
- Debugger: stopping inside `$( )`; pipelines and `&` jobs under DAP; data breakpoints in editors.
- Editors: the Neovim and Helix settings tried in the editors themselves; `.editorconfig` read by `dksh fmt`.
- Ziggy: a schema reader; the parser as its own package.
- Terminal and games: the mouse in games, pixel mouse coordinates, an indeterminate progress widget, animation in
  the Tetris and Pacman effects, resending pictures only when a terminal loses them.
- macOS: a property-list reader (XML and binary) for launchd, preferences and `SystemVersion.plist`; accounts through `dscl`;
  a description for `system_profiler -json`.
- Descriptions: zfs (its JSON is keyed by name); the entries marked untested in the guide; more FreeBSD, NetBSD
  and OpenBSD tools (those that print text go through `table.parse`).
- ffi: the checks and tests of the hardening list that are still open (`docs/ffi.md`).
- The systemd journal (`examples/journal`) is an example and a test of `ffi`; whether it should become a library
  that ships is for later.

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
