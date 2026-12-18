# 0.16.0: the hardening release

The plan for 0.16.0, from the owner (2026-12-14). The release is about finding the failures that ordinary use does not,
and about leaving a permanent test infrastructure that keeps finding them. (Status, 2026-12-18: released as
0.16.0-alpha.1 and alpha.2; this page is the plan as written, and `CHANGELOG.md` says what was built.)
`docs/ROADMAP.md` has the place of this release in the order.

**The rule of the release.** Every defect found while hardening is investigated for its underlying cause and for the
related failure modes. A correction addresses the whole class of defects wherever practical, with permanent regression
coverage. Every discovered bug becomes a permanent regression test. The regression corpus starts being collected
now, not in 0.16.0: every strange behavior met between now and then is test data.

## 1. Language and parser stress testing

The parser must survive arbitrary input without crashing the shell. Every malformed input produces a controlled
diagnostic or another documented outcome.

- Empty scripts; extremely large scripts; millions of statements.
- Deeply nested expressions, functions and loops; recursive and mutually recursive functions.
- Unterminated strings; malformed escape sequences; invalid UTF-8; embedded null bytes.
- Unicode variable names where supported; extremely long identifiers.
- Integer overflow and underflow; division by zero; floating-point infinity and NaN.
- Invalid operator combinations.
- Unexpected end of file at every possible token boundary.
- Malformed and nested command substitutions.
- Ambiguity between shell commands and language expressions.

## 2. Automated fuzzing

A permanent part of the repository, with grammar-aware generation and random mutation. Interpreter fuzzing runs in an
isolated environment with resource limits and with external command execution disabled or mocked.

| Target | Input |
|---|---|
| Lexer | Arbitrary bytes |
| Parser | Arbitrary tokens and source |
| Interpreter | Generated valid scripts |
| Expression evaluator | Random expression trees |
| Glob engine | Random patterns and filenames |
| JSON parser | Malformed and deeply nested objects |
| Structured pipelines | Random records and schemas |
| FFI protocol | Malformed messages against a mock helper |
| Description files | Random and incomplete definitions |
| Configuration | Missing, invalid and contradictory settings |
| Completion engine | Partial commands and arbitrary cursor positions |
| Syntax highlighter | Incomplete and malformed source |

## 3. Memory and resource management

An interactive shell may stay running for months. A shell executing the same bounded workload repeatedly should
reach a stable memory footprint.

| Test | Initial stress target |
|---|---|
| Variable assignments | 10 million |
| Function invocations | 10 million |
| Array modifications | 1 million |
| Map insertions and deletions | 1 million |
| Scope creation and destruction | 1 million |
| Command substitutions | 100,000 |
| External process launches | 100,000 |
| Pipeline executions | 100,000 |
| FFI calls | 1 million |
| Interactive prompt cycles | 100,000 |
| Interactive session | 72 hours |
| Extended soak test | 7 days |

Monitor resident memory, heap allocations, file descriptors, zombie and orphaned processes, socket handles,
temporary files, thread counts and stack consumption. Also test allocation failure: fail each allocation point in
turn and verify cleanup and error handling (Zig's allocator design makes this practical).

## 4. Unix pipeline torture testing

`yes | head -n 1`; `yes | head -n 1000000 | wc -l`; `cat /dev/zero | head -c 1073741824 | wc -c`;
`printf 'hello\n' | cat | cat | cat | cat | cat | wc -l`.

Pipelines of 2, 10, 50, 100 and 500 stages, and more stages than the system permits. Broken pipes, early consumer
exit, SIGPIPE, slow producers and consumers, full pipe buffers, a failed command in the middle, commands that never
end, simultaneous stdout and stderr, binary data, empty output, partial writes, interrupted system calls, descriptor
exhaustion. Excessive workloads fail gracefully at the system's limits.

## 5. Structured pipeline torture testing

The `|>` implementation gets its own suite.

| Scenario | Expected behavior |
|---|---|
| Empty JSON array | Valid empty result |
| Empty object | Preserve object |
| Mixed record types | Documented handling |
| Missing fields | Predictable behavior |
| Duplicate keys | Defined behavior |
| Deep nesting | Controlled depth limit |
| Invalid or truncated JSON | Useful diagnostic |
| ANSI escape contamination | Reject or handle predictably |
| Extremely large integers | No silent precision loss |
| Unicode strings | Preserve data |
| External command failure | Preserve failure information |
| Missing description file | Documented fallback |
| Invalid description file | Controlled diagnostic |
| Explicit format override | Respect user choice |
| Mixed `\|` and `\|>` | Correct format transitions |

Benchmark datasets from 10 records to 10 million, memory permitting, to find where an operation materializes a whole
dataset or serializes objects repeatedly.

## 6. Interactive shell and job control

Automated pseudo-terminal tests for all of it: Ctrl+C during execution, parsing and completion; Ctrl+D at an empty
prompt; Ctrl+Z during pipelines; rapid repeated interrupts; background jobs; foreground restoration; several stopped
jobs; terminal and SSH disconnection; window resizing, also during completion; multiline input; bracketed paste and
large pastes; corrupted history files; concurrent history writers; terminal state restored after failed commands;
background processes that read the terminal.

| Environment | Priority |
|---|---|
| Linux virtual console | Critical |
| dkconsole | Critical |
| dkde-term | Critical |
| Ghostty, Kitty, xterm, tmux | High |
| GNU Screen | Medium |
| SSH | Critical |
| Serial console | Critical |
| Dumb terminal | High |

## 7. FFI failure and stress testing

`dksh-ffi` is a separate process with its own lifecycle. Missing helper; wrong protocol version; missing dynamic
loader, libraries and symbols; helper crash, termination during a request, freeze; truncated messages; invalid
response lengths; repeated open and close; stale function, library and pointer handles; rapid allocation and
deallocation; shell exit with an active helper; interrupted calls; large transfers; helper state across subshells and
forks. Test libraries that deliberately return errors, block or terminate. **A helper failure must never silently
replay a native operation.**

## 8. Filesystem edge cases

A fixture generator for file names with spaces, tabs, newlines, quotes, backslashes, dollar signs, leading hyphens,
wildcards, Unicode, invalid UTF-8 bytes and terminal escapes; and for broken and circular symbolic links,
permission-denied directories, read-only and full file systems, exhausted inodes, deleted and renamed working
directories, extremely deep trees, concurrent modification, FIFOs, sockets, device files and disconnected network
mounts. Destructive conditions use disposable file systems.

| File system | Priority |
|---|---|
| ext3/4, Btrfs, tmpfs, OverlayFS, procfs, sysfs | Critical |
| ext2, XFS, ZFS, FAT32, exFAT, NTFS, ISO9660, SMB/CIFS | High |
| NFS | Medium |

ext2, OverlayFS and recovery environments are specifically included.

## 9. System resource exhaustion

In disposable VMs or containers; the shell keeps working where it can and reports resource failures clearly.

| Resource | Test conditions |
|---|---|
| Available memory | 32, 64, 128, 256 MiB |
| File descriptors | 16, 32, 64, 256 |
| Process limit | Near exhaustion |
| Disk space | Near zero and full |
| Stack | Restricted sizes |
| CPU | Throttled |
| Environment | Empty and oversized |
| PATH | Missing, empty, malformed |
| HOME | Missing or inaccessible |
| TERM | Missing, unknown, invalid |
| Locale | C, UTF-8, missing |

## 10. FenrirOS recovery testing

A release requirement for the Linux build: disposable FenrirOS VMs with a progressively damaged userspace.

| Condition | Expected behavior |
|---|---|
| Missing libc or dynamic loader | Starts |
| Missing /usr | Starts if installed on an accessible root |
| Missing /etc/passwd, /etc/group, /proc, /sys, /tmp | Graceful degradation |
| Read-only root file system | Interactive shell works |
| Missing home directory | Interactive shell works |
| Missing startup configuration | Sensible defaults |
| Missing dksh-ffi | Everything except FFI works |
| Missing terminal database | Basic interactive mode |
| Initramfs | Functional recovery shell |
| Chroot | Functional shell |
| PID 1 (`init=/bin/dksh`) | Explicitly tested and documented |

PID 1 needs special attention: signal handling and reaping orphaned children. Real boot failures are a source of
regression scenarios.

## 11. Custom user built-in testing

Whether the module mechanism of 0.15.0 is usable by third parties: a build without, with one and with several custom
built-ins; duplicate names; conflicts with standard built-ins; missing dependencies; invalid registration and
arguments; allocation failures; large return values; structured pipeline input and output; interrupt handling;
resource cleanup; documentation and help integration. The journal and the Windows readers get synthetic fixtures and
disposable disk images: valid, truncated, incomplete and unsupported data. A third example module is written using
only the published documentation, to expose undocumented assumptions.

## 12. Performance and flame graphs

Permanent benchmarks (using the profiler of 0.14.0) for startup latency, parser throughput, arithmetic, strings,
variable lookup, function calls, recursion, arrays and maps, JSON, structured pipelines, external commands, FFI,
globbing, completion, history search and large administrative scripts. CPU flame graphs, allocation profiles and
wall-clock times for each. Informational at first; baselines before thresholds.

| Compared with | For |
|---|---|
| dash | Startup and traditional execution |
| bash | General administrative scripting |
| fish | Interactive responsiveness |
| zsh | Interactive features |
| nushell | Structured data |
| PowerShell | Administrative object processing |
| tcsh | Traditional C-like shell behavior |
| earlier dksh releases | Regressions |

## 13. Real-world administrative workloads

Permanent integration tests where practical: system information collection, backups, rsync orchestration, package
management, log analysis, disk usage, file system inspection, service management, network diagnostics, build
automation, dkbuild wrappers, git maintenance, ISO generation, QEMU management, user and group reports, installation
and recovery scripts. Where writing the script is needlessly hard, note it on a separate list of language
deficiencies for 0.17.0.

## 14. Cross-platform matrix

FenrirOS, Ubuntu, Debian, Alpine, Fedora and Arch (full); FreeBSD, NetBSD, OpenBSD (full supported features);
DragonFly BSD where supported; macOS (full supported features). Every officially supported architecture, with
attention to x86-64 and AArch64; optimized and safety-enabled builds both.

## 15. Permanent testing infrastructure

    tests/
        unit/  integration/  regression/  conformance/
        fuzz/  (corpus/ lexer/ parser/ interpreter/ structured/ ffi/)
        stress/  (memory/ processes/ pipelines/ filesystem/ resources/)
        interactive/  portability/  recovery/  extensions/  fixtures/  real-world/  soak/
    benchmarks/
        startup/ language/ structured/ ffi/ interactive/ external/ flamegraphs/ baselines/

Adapted to the existing layout. Build steps: `zig build test`, `test-integration`, `test-regression`, `test-fuzz`,
`test-stress`, `test-interactive`, `test-recovery`, `test-extensions`, `test-soak`, `test-all`; `benchmark`,
`benchmark-compare`, `flamegraph`.

## 16. Testing frequency

| When | Tests |
|---|---|
| Every commit | Unit, regression, parser, documentation |
| Every pull request | Integration, interactive, short stress |
| Nightly | Fuzzing, resource exhaustion, performance |
| Weekly | Full platform matrix, extended stress |
| Release candidate | Recovery VMs, the complete regression suite, a 72-hour soak |
| Final release | Seven-day soak and daily-driver evaluation |

## 17. Release acceptance criteria (blockers)

- No known reproducible shell crashes from ordinary or malformed script input.
- No known unbounded memory growth during bounded workloads; no file descriptor leaks; no unreaped child processes.
- No known pipeline deadlocks under supported conditions.
- No silent data corruption; no silent FFI operation replay.
- All previous regression tests pass; all supported documentation examples pass.
- All supported platforms pass their required tests; recovery environment tests pass.
- All major performance regressions investigated.
- The seven-day soak test completed.
- Every fixed defect has a regression test where practical.
- At least 30 days of actual daily-driver use.

## 18. Wider command completion (owner, 2026-12-14: in the alpha)

Added to this release by the owner. It adds files and options only: no syntax, no stdlib name and no existing
behavior changes, and `complete_NAME` functions and the `--help` reader keep working as they are.

- **Completion files**, one data file per command (`share/dksh/completions/NAME.json` or the format that matches the
  description files), listing subcommands, options, which options take a value and of what kind (file, directory,
  user, host, one of a set, the output of a declared command). Looked up in the same places as description files
  (`XDG_DATA_HOME`, `XDG_DATA_DIRS`), so users and packages add their own. Shipped for the common tools first: git,
  ssh, systemctl, mount, ip, zfs, kill, the package managers. They also serve programs whose `--help` reads badly and
  scripts in `PATH`, which dksh never runs.
- **Better use of `--help`:** more formats, and subcommands (`git commit --<Tab>` reads `git commit --help`), cached by
  program and modification time as now.
- **Argument sources by name:** users, groups, hosts (`known_hosts`, the ssh config), signals, job numbers, process
  ids, environment variable names, block devices, systemd units, git branches.
- **Descriptions beside candidates** in the list.
- **A small `complete` group** for functions of one's own (candidates from files, directories or the sources above).
  A new group name; chaining by `complete_NAME_10_system` stays.
- Not done: bash completion scripts (`complete -F`, `_init_completion`), which depend on bash internals.
- Limits kept: only compiled programs in root-only system directories are run for `--help`, with a time limit;
  anything a completion file runs is declared in it and runs under the same limits. Fuzz the completion engine and
  the completion files (section 2).

## 19. profile.d drop-in directories (owner, via dkbuild, 2026-12-14: for 0.16.0)

Asked for by the owner and passed on by dkbuild. FenrirOS's `/etc/dksh/profile.dksh` (dkbuild's dksh package, r3) does this
already, and dkde-session reads that file when it starts a session; the dksh default should do the same so that
dkbuild can drop its copy. Additive: the profile gains drop-in directories.

1. `profile.dksh` sources every `NAME.dksh` in `/usr/lib/profile.d` (the packages') and then `/etc/profile.d` (local),
   in name order.
2. It runs the `NAME.sh` files of the same two directories in ONE `sh` and takes over the variables they set or
   changed; a `NAME.sh` with a `NAME.dksh` beside it is skipped. This is for the many packages that ship a POSIX
   snippet that only adds to `PATH` (rustup, dotnet, claude-code, flatpak). dkbuild's version runs
   `sh -c 'for f; do [ -r "$f" ] && . "$f"; done >/dev/null 2>&1; echo @@FENRIR-ENV@@; env' sh FILES` and reads the lines
   after the marker, skipping PWD, OLDPWD, SHLVL, _, SHELL, LINES and COLUMNS. Known gap, to document: the import cannot
   carry an unset variable, a function or an alias, and a value that spans lines is cut at its first line; the `.dksh`
   route is for those.
3. The install creates `/etc/profile.d` and `/usr/lib/profile.d` (empty), so a package can drop a snippet there.
4. Real examples in both forms (a PATH-only `.dksh` snippet beside its `.sh`), documented in `dksh-config(5)` and
   `docs/PACKAGING.md`, with a test that runs the profile over a fixture tree.
5. Decided (dkbuild confirmed FenrirOS fits: both directories and their parents are root:root 755, files 644): the
   `.sh` AND the `.dksh` files are used only when the directory and the file are root-owned and not group- or
   world-writable, as the completion code does for `--help` (a `.dksh` runs with the user's own rights at login, so a
   writable one is as risky as a `.sh`). One that fails the check is skipped with a single warning naming it, not an
   error. Say so in the documentation and test it with fixture trees that are writable.

## Milestones

The alpha, beta and release-candidate steps first proposed (alpha.1 to rc.2) were only a suggestion and are not
used. **One alpha: 0.16.0-alpha.1**, made from the work above (the infrastructure and baselines first, then fuzzing and
the stress, interactive, FFI, recovery and platform tests as far as they go, the wider command completion of section 18, and the profile.d directories of section 19), released as soon as it is ready. After it,
the project rests until the alpha has had real use; the findings of that use decide what 0.16.0 becomes. The 30 days
of daily-driver use and the long soaks in the acceptance criteria belong to the final 0.16.0, not to the alpha.
