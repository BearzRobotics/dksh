# Platforms and porting

dksh is built, tested and supported on **Linux** (x86_64 and aarch64), and that
is all it is run on today. Other Unix-like systems (FreeBSD, OpenBSD, NetBSD,
macOS, illumos) are **not excluded by design**: nothing in the language or the
shell is Linux-specific on purpose. They are not supported yet because nobody has
built the operating system layer for them, and nobody here runs them to test it.
A port is welcome; this page says where the work is. Windows is a different kind
of system (no process groups, no `fork`) and is not a target.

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
