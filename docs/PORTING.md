# Platforms and porting

dksh is built and tested on **Linux** (x86_64 and aarch64). A port to the BSD family and macOS
is under way (branch `bsd-port`); this page says what is done and where the work is. Windows is
a different kind of system (no process groups, no `fork`) and is not a target.

| System | Builds | Runs the golden tests | Notes |
|---|---|---|---|
| Linux, no libc (the default) | yes | yes | one static binary, raw system calls |
| Linux with glibc (`-Dlibc=true`) | yes | yes | for the prebuilt glibc binary |
| FreeBSD 15 (x86_64) | yes | yes, in a virtual machine | links the system libc; tests of GNU programs and Linux facts are skipped |
| NetBSD, OpenBSD | yes | not yet run | |
| macOS (arm64, x86_64) | yes | in CI only (`.github/workflows/ci.yml`) | Apple allows macOS only on Apple hardware |
| DragonFly, illumos | no | | Zig cannot provide a libc for them |
| Redox | no | | blocked: Zig has no Redox target (`-target x86_64-redox` is `UnknownOperatingSystem`), and no stable libc ABI to build against |

What a script can ask: `sys.platform()` says what this dksh was built for (`os`, `arch`, `abi`,
`libc`), fixed at build time; `sys.os()` says what is installed (from `/etc/os-release`).

## The rules that keep a port possible

1. **Operating system calls stay in the operating system layer** (the files
   below). The interpreter, parser, formatter, help, the value types and the
   formats (JSON, TOML, YAML, XML, Ziggy, ZSV, ini, envfile, table) are plain
   Zig and run anywhere Zig does.
2. **Code that reads Linux files goes in one place.** `/proc`, `/sys` and
   `/etc/os-release` are read only from `src/sysinfo.zig` (the `sys` facts such as
   `sys.memory()` and `sys.mounts()`), which a port replaces as a whole. A
   function that needs another kind of fact says so in its error and does not
   guess.
3. **A feature that cannot work elsewhere fails with a clear message**, not a
   crash: the debugger and `--postmortem` (they use `ptrace`) are the main case.

### Redox

Not started, and blocked outside dksh: this Zig (0.17.1) does not know Redox as an operating system, so there is nothing
for `bsd.zig` to be compiled for. When Zig adds the target, the work is the same as for the BSDs (a first run of
scripts through `bsd.zig` over `relibc`), plus what Redox does not have or does differently: `/proc` (it has schemes),
`memfd`, full process groups and job control, `ptrace`. Until then the options are Zig's experimental C backend with
Redox's own toolchain, or a hand-written target layer; neither is worth it. Revisit when Zig gains the target.

## How the port is built

`src/os.zig` is the one door: `os.linux` is `std.os.linux` on Linux, and `src/bsd.zig` elsewhere.
`bsd.zig` gives the same names, with the same way of returning (a result that `errno` decodes), over
the C library, so the rest of dksh does not know which system it is on. It grows by what the compiler
asks for. A fact that has no equivalent is a clear error, not a guess.

The golden tests (`tests/run_spec.sh`) have two conventions for systems that differ: `NAME.only`
lists the systems a test is for (a test of a GNU program or of `/proc` is skipped elsewhere), and
`NAME.OS.out` (also `.err`, `.status`) is the result on one system when it differs on purpose.

### Where the system files go

User files are `~/.config/dksh` and `~/.local/state/dksh` on every system. The system directory is built in, chosen by what dksh is built for (`build.zig`, `defaultSysconfdir`);
`zig build -Dsysconfdir=DIR` changes it, and `DKSH_SYSCONFDIR` overrides it at run time. The place a
system keeps a package's configuration differs:

| System | `-Dsysconfdir` |
|---|---|
| Linux, dksh as the system shell | `/etc/dksh` |
| FreeBSD | `/usr/local/etc/dksh` |
| NetBSD (pkgsrc) | `/usr/pkg/etc/dksh` |
| OpenBSD | `/etc/dksh` |
| macOS | `/usr/local/etc/dksh` (macOS has no standard; a Homebrew formula passes `-Dsysconfdir` for its own prefix, `/opt/homebrew/etc/dksh` on Apple silicon) |

Every one of them also needs the installed `dksh` listed in `/etc/shells` before `chsh` accepts it.

## What differs between the systems

Found by running dksh on each one; none of it is a dksh limit you can set.

- **Terminal descriptions.** Linux, macOS and the pkgsrc and ports packages keep terminfo as a tree of files;
  dksh reads those. NetBSD keeps them in one file, `/usr/share/misc/terminfo.cdb`, which dksh reads too (the
  format is NetBSD's own, not ncurses'). FreeBSD's base system has no compiled terminfo at all (it uses
  termcap): dksh then draws with the usual xterm sequences, which suits every terminal that is not a Linux
  console or a VT100. `term.info()` says which description is in use. NetBSD's `xterm-256color` describes 8
  colors, and dksh follows the description.
- **Pictures by shared memory.** Where there is no `/dev/shm` (the BSDs, macOS) the object is made with
  `shm_open`. macOS allows 31 characters in the name; the terminal protocol's name is longer, so
  `medium: "sharedMemory"` is an error there. File and temporary-file transfer work.
- **Pasting.** NetBSD's pseudo-terminal drops input that is written faster than about a kilobyte at a time,
  whatever the reader does (a program that reads every byte at once loses them too). A paste of several
  kilobytes into any program on NetBSD can lose its end; the tests paste in pieces.
- **Job control.** The wait status of a continued process is written differently on each system; dksh asks
  `sys.wasContinued`.
- **System facts.** `sys.memory`, `uptime`, `loadavg`, `mounts` and `cpuCount` come from sysctl and the C
  library (`src/bsdinfo.zig`). `available` memory is free plus inactive pages, an estimate.

## What a port touches

| File | What is Linux-specific |
|---|---|
| `src/sys.zig` | the thin wrappers over system calls: `fork`, `execve`, `pipe`, `dup2`, `wait`, signals, `uname`, file status |
| `src/jobs.zig`, `src/exec.zig`, `src/signals.zig` | process groups, terminal ownership, `waitpid` flags, signal numbers, `/proc` for job state |
| `src/term.zig`, `src/editor.zig` | `termios` and window-size ioctls (the request numbers and structure layouts differ) |
| `src/gc.zig` | `mmap` reservation and the machine-stack and register roots (per architecture) |
| `src/sysinfo.zig` | `/proc`, `/sys`, `/etc/os-release` |
| `src/debug.zig`, `src/dap.zig` | `ptrace` and the register layout |
| `src/prompt.zig`, `src/argcomplete.zig` | a few `/proc` and `/etc/passwd` reads |

There are about 350 direct uses of `std.os.linux` in these files. The work is to
put them behind one platform module per operating system, with the call numbers
and structure layouts of that system.

## The libc question

dksh links no C library (SPEC 4.2), so one static binary runs on any Linux. The
other systems differ:

- **FreeBSD, OpenBSD, NetBSD:** system calls are reachable without libc on some,
  not on all. A port may need a `-Dlibc` build option that links the system
  libc. That is acceptable for a port: the no-libc rule is a promise about the
  Linux binary, not a reason to leave other systems out.
- **macOS:** Apple does not support programs that make system calls directly, so
  a port must link `libSystem`. `ptrace` is restricted there.
- **FreeBSD's Linux compatibility layer** may run the Linux binary unchanged.
  That is untested; job control and the debugger are the likely failures.

## If you want to port it

Start with `sys.zig` and `term.zig`: with those two a non-interactive
`dksh -c 'print(1)'` works, and then `jobs.zig` and `exec.zig` give pipelines and
job control. Run the tests with `zig build test spec cli`; the interactive
suites under `tests/interactive/` need a pseudo-terminal and show what still
fails. Send the changes back as a branch that keeps the Linux build unchanged.
