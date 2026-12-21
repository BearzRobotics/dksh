# Platforms and porting

dksh is built and tested on **Linux** (x86_64 and aarch64), **FreeBSD**, **NetBSD**, **OpenBSD** and
**macOS**. The BSD and macOS port has been part of dksh since 0.12.0 (see `CHANGELOG.md`); this page says
what differs on each system and what is still missing. Windows is a different kind of system (no process
groups, no `fork`) and is not a target.

| System | Builds | Runs the golden tests | Notes |
|---|---|---|---|
| Linux, no libc (the default) | yes | yes | one static binary, raw system calls |
| Linux with glibc (`-Dlibc=true`) | yes | yes | for the prebuilt glibc binary |
| FreeBSD 15 (x86_64) | yes | yes, in a virtual machine | links the system libc; tests of GNU programs and Linux facts are skipped |
| NetBSD 11 | yes | yes, in a virtual machine | links the system libc |
| OpenBSD 8 | yes | yes, in a virtual machine | links the system libc |
| macOS 15 (arm64 and Intel) | yes | yes, in CI (`.github/workflows/ci.yml`) | Apple allows macOS only on Apple hardware; the `dksh-ffi` helper is not built there yet |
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
   crash. The debugger does not use `ptrace` and works on every system; what differs is listed under
   "What differs between the systems".

### Redox

Not started in `main`; the work is parked on the branch `redox`. This Zig (0.17.1) does not know Redox, but a patch set
exists (kept outside this repository, with notes on Redox schemes read from the kernel and relibc source) that
cross-compiles C and Zig programs for `x86_64-redox`, and programs built that way have run on a Redox guest. So the
blocker is now the patched toolchain, not the target, and the standard library is shaped so that a port does not
change its names.

**What the library already assumes, so a Redox port is a new branch in a few files and not a new library:**

- Every function that names a file takes a path *string* and passes it to the system unchanged. A Redox path such as
  `/scheme/sys/uname` (or the older `sys:uname`) is a path like any other; nothing parses `/` into parts except `path.*`,
  which is for names on disk.
- Facts about the machine are read in **one file, `src/sysinfo.zig`**, one branch per system (Linux `/proc`, the BSDs
  through `bsd.zig` and sysctl). A system that lacks a fact raises an error that says so, never a made-up value.
- Process control lives behind `src/os.zig`, so `fork`, `exec`, signals and process groups are the only place that
  would learn Redox's differences.

**What each `sys.*` function would read on Redox** (from the scheme notes; items marked "check" were not run on a guest):

| Function | Linux source | Redox source |
|---|---|---|
| `sys.kernel`, `sys.os` | `uname` | `uname` (relibc reads `/scheme/sys/uname`: four lines, `Redox`, version, architecture, build) |
| `sys.cpuCount` | `/proc/cpuinfo` | `/scheme/sys/cpu` (`CPUs: N`) |
| `sys.memory` | `/proc/meminfo` | `/scheme/sys/memstat` (check the fields) |
| `sys.uptime` | `/proc/uptime` | `clock_gettime(CLOCK_MONOTONIC)` (`/scheme/time/4`) |
| `sys.loadavg` | `/proc/loadavg` | none known: an error that says Redox has no load average |
| `sys.mounts` | `/proc/self/mounts` | no mount table: the schemes under `/scheme` are listed instead (decision below) |
| `sys.exe` | `/proc/self/exe` | `argv[0]` through `realpath`, or a `PATH` search; `/scheme/sys/exe` is cut at 32 bytes and must not be used |
| `sys.users`, `sys.groups` | `/etc/passwd`, `/etc/group` | the same files (check) |
| the process list (`ps`, job completion, `jobs.zig`) | `/proc/PID/stat` | `/scheme/sys/context` (one table of all processes) |
| `pty` for the terminal tests | `/dev/ptmx` | `/scheme/pty/ptmx` (job control on it is untested) |

**Decided (owner, 2026-12-13):** on Redox `sys.mounts()` lists the schemes under `/scheme` as records with the same
fields as on other systems where they make sense (`path` is the scheme path, such as `/scheme/tcp`) and `null` where they
do not (sizes, for a scheme that has none). One function answers "what is mounted"; no `sys.schemes()`.

Not available on Redox, and failing with a clear message: `memfd`, and anything that needs `/proc/PID/cmdline`
or `environ` (there is none).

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
- **Pseudo-terminals (`pty.spawn`).** Linux opens `/dev/ptmx`, unlocks it and reads the number of the slave
  with ioctls; the BSDs and macOS use libc's `posix_openpt`, `grantpt`, `unlockpt` and `ptsname`. The ioctl numbers
  `TIOCSWINSZ` and `TIOCSCTTY` are written out in `src/sys.zig` (the standard library lacks them on macOS), and
  the BSDs take the ioctl request as a signed int, so `bsd.zig` passes the 32 bits unchanged. These systems hold
  little output in a pty, so a program must keep reading while it writes. macOS is built and run by CI only.
- **Job control.** The wait status of a continued process is written differently on each system; dksh asks
  `sys.wasContinued`.
- **System facts.** `sys.memory`, `uptime`, `loadavg`, `mounts` and `cpuCount` come from sysctl and the C
  library (`src/bsdinfo.zig`). `available` memory is free plus inactive pages, an estimate.

## Configuration files, by system

dksh is an administrator's shell, so what matters is how much of each system's configuration a script can read as
data. "Reads with" names the dksh function that works today. **Checked** means it was run on FreeBSD 15 or NetBSD 11.1
(2026-12-12); **unchecked** means the entry is from the system's documentation (OpenBSD, macOS) and is not yet run.
A gap says what is missing.

| What | Linux | FreeBSD | NetBSD | OpenBSD | macOS | Reads with |
|---|---|---|---|---|---|---|
| Accounts | `/etc/passwd` | `/etc/passwd` (and root-only `master.passwd`) | the same | the same | directory services (`dscl`); `/etc/passwd` has the system accounts only | `sys.users()`, `table.parse(..., {separator: ":"})`. **Checked** on both BSDs. Gap: macOS users |
| Groups | `/etc/group` | the same | the same | the same | `dscl` | `sys.groups()`. **Checked** |
| Host name | `/etc/hostname` | `hostname=` in `rc.conf` | `/etc/myname` | `/etc/myname` | `scutil --get HostName` | `sys.hostName()` asks the kernel on every system |
| Services | systemd units | `/etc/rc.conf`, `/etc/rc.d`, `/usr/local/etc/rc.d` | `/etc/rc.conf`, `/etc/rc.d` | `/etc/rc.conf.local`, `rcctl` | launchd property lists | `sys.services()`. `envfile.load` reads FreeBSD's `rc.conf` (**checked**). Gap: NetBSD's is a shell script that sources the defaults (`envfile` refuses it); macOS needs a property-list reader |
| Kernel settings | `/etc/sysctl.conf`, `/etc/sysctl.d` | `/etc/sysctl.conf` | `/etc/sysctl.conf` (uses `?=`) | `/etc/sysctl.conf` | `/etc/sysctl.conf` (rare) | `envfile.load` on FreeBSD (**checked**). Gap: NetBSD's `?=` |
| Boot loader | GRUB, systemd-boot | `/boot/loader.conf` | `/boot.cfg` | `/etc/boot.conf` | none | `envfile.load` on FreeBSD (**checked**). Gap: the others |
| Mounts | `/etc/fstab` | `/etc/fstab` | `/etc/fstab` | `/etc/fstab` | `/etc/fstab` (rare) | `table.parse(text, {columns: [...], header: false, comment: "#"})`. **Checked**. `sys.mounts()` lists what is mounted: **checked** on FreeBSD and NetBSD, written for macOS, not yet for OpenBSD |
| Name resolution | `/etc/resolv.conf`, `/etc/hosts` | the same | the same | the same | the same | `table.parse` with `comment: "#"`. **Checked** |
| SSH server | `/etc/ssh/sshd_config` | the same | the same | the same | `/etc/ssh/sshd_config` | `table.parse` with `comment` (a `Match` block is read as plain lines). **Checked** |
| Network interfaces | NetworkManager, netplan, systemd-networkd | `ifconfig_*` in `rc.conf` | `ifconfig_*` in `rc.conf`, `/etc/ifconfig.*` | `/etc/hostname.<if>` | `networksetup` | `ini.load` for networkd and NetworkManager; `envfile` for FreeBSD. Gap: OpenBSD's per-interface files (lines of `ifconfig` arguments) |
| Scheduled jobs | `/etc/crontab`, `/etc/cron.d` | `/etc/crontab` | `/etc/crontab` | `/etc/crontab` | launchd | `table.parse` with seven columns and `comment`. **Checked** on FreeBSD |
| Terminals | `/etc/inittab` or systemd | `/etc/ttys` | `/etc/ttys` | `/etc/ttys` | none | `table.parse` with `comment` and `quotes`. **Checked** |
| Log routing | `rsyslog.conf`, `journald.conf` | `/etc/syslog.conf` | `/etc/syslog.conf` | `/etc/syslog.conf` | `/etc/asl.conf` | `table.parse` (selector, action). **Checked**. `ini.load` for `journald.conf` |
| Login classes | `/etc/login.defs` | `/etc/login.conf` | `/etc/login.conf` | `/etc/login.conf` | none | Gap: `login.conf` is a termcap-style capability file; `login.defs` is `KEY value` lines (`table.parse`) |
| Firewall | nftables, iptables | `/etc/pf.conf`, `ipfw` | `/etc/npf.conf`, `pf.conf` | `/etc/pf.conf` | `/etc/pf.conf` | Gap: a language of its own; only line text today |
| Privilege | `/etc/sudoers` | `/usr/local/etc/sudoers`, `doas.conf` | `/usr/pkg/etc/sudoers` | `/etc/doas.conf` | `/etc/sudoers` | Gap: both have grammars of their own |
| Time | `chrony.conf`, `timesyncd.conf` | `/etc/ntp.conf` | `/etc/ntp.conf` | `/etc/ntpd.conf` | `systemsetup` | `table.parse` with `comment` for the simple forms |
| Release | `/etc/os-release` | `/etc/os-release` | none | none | `sw_vers` | `sys.os()` reads the file where there is one and `uname` elsewhere (**checked** on FreeBSD and NetBSD) |
| Terminal database | compiled terminfo | termcap only (no compiled terminfo) | `/usr/share/misc/terminfo.cdb` | terminfo and termcap (**unchecked**) | `/usr/share/terminfo` (**unchecked**) | `term.info()`; dksh reads compiled terminfo directories and NetBSD's `terminfo.cdb` itself, and falls back to ANSI when there is none |
| Programs' output | util-linux, systemd tools (JSON) | `--libxo json` for `df`, `ps`, `mount`, `sockstat`, `arp`, `jls` | text | text | text | descriptions that ship with dksh; `table.parse` for the text ones |

What follows from the table, in order of how often an administrator would meet it:

1. NetBSD's `rc.conf` and `sysctl.conf`: a lenient `envfile` reading (skip lines that are not assignments, take `?=`)
   would cover both. It is a second way to read a file; decide whether it is worth it.
2. OpenBSD's `sys.memory()` and `sys.mounts()`; the interface files `hostname.<if>`.
3. A property-list reader for macOS (`launchd`, `defaults`), if macOS ever gets more than a build.
4. `login.conf`, `pf.conf`, `sudoers` and `doas.conf`: formats of their own, read as text until a reader is worth
   writing.

## macOS: where it keeps its configuration

Written 2026-12-12 from public documentation and a web search, not from a Mac: every entry is **unchecked** until the
CI job (`.github/workflows/ci.yml`) or a Mac runs it. Many macOS services do not use `/etc` at all; they keep
property lists (plists) under `/Library/Preferences` and `/Library/LaunchDaemons`, and `/etc` is a link to `/private/etc`.

| What | Where | Format | dksh |
|---|---|---|---|
| Accounts and groups | the directory service: `dscl . -list /Users`, files under `/var/db/dslocal/nodes/Default/users/*.plist`; `/etc/passwd` has the system accounts only | plist | `sys.users()` and `sys.groups()` ask the C library (`getpwent`, `getgrent`), which asks the directory service; `tests/spec/sys_accounts_dscl.dksh` compares them with `dscl . -list` on the macOS runner |
| Services | `/System/Library/LaunchDaemons` (Apple), `/Library/LaunchDaemons` (installed), `/Library/LaunchAgents`, `~/Library/LaunchAgents` | plist | `sys.services()` runs `launchctl list` (written, not run) |
| `PATH` | `/etc/paths`, `/etc/paths.d/*` (one directory per line), read by `path_helper` | text | `readLines`; the profile's `PATH` work could use it |
| Network | `/Library/Preferences/SystemConfiguration/preferences.plist`; `networksetup`, `scutil --dns` | plist, text | gap |
| Name resolution | `/etc/hosts`; `/etc/resolv.conf` is generated (use `scutil --dns`) | text | `table.parse` with `comment` |
| Mounts | no `/etc/fstab` (edit with `vifs`); `/etc/auto_master` (autofs), `/etc/synthetic.conf` (root-level names) | text | `sys.mounts()` through `getmntinfo` (written, not run); `table.parse` for the two files |
| SSH | `/etc/ssh/sshd_config`, `/etc/ssh/sshd_config.d/*` | text | `table.parse` with `comment` |
| Firewall | `/etc/pf.conf`, `/etc/pf.anchors/` | pf syntax | gap, as on the BSDs |
| Privilege | `/etc/sudoers`, `/etc/sudoers.d/` | its own | gap |
| Logging | `/etc/asl.conf`, `/etc/newsyslog.conf`, unified logging (`log show`) | text | `table.parse` for the first two |
| Scheduled jobs | `launchd` plists (cron exists, `/usr/lib/cron`) | plist | gap |
| Shells | `/etc/shells`, `/etc/zshrc`, `/etc/profile` | text | `readLines` |
| Release | `sw_vers`, `/System/Library/CoreServices/SystemVersion.plist` | plist | `sys.os()` uses `uname` (Darwin → `macos`); gap: the version number |
| Hardware | `system_profiler -json SPHardwareDataType` (and other types) | JSON | a description file would give records through `\|>`: not written |
| Disks | `diskutil list -plist`, `diskutil info -plist` | plist | gap |

Two tools turn plists into something dksh reads: `plutil -convert json -o - FILE` and `defaults export DOMAIN -` (a
plist on standard output). dksh also reads plists itself: `plist.load(path)` and `plist.parse(text)` (XML and binary, read only). Without
them, `plutil -convert json -o - /Library/LaunchDaemons/x.plist |> from("json")` works too.

Sources: [config locations](https://cloudstreet-dev.github.io/macOS-and-Unix/appendices/config-locations.html),
[the `/etc` directory](https://www.oreilly.com/library/view/mac-os-x/0596003560/apas01s01.html),
[launchd locations](https://book.hacktricks.xyz/macos-hardening/macos-auto-start-locations).

## What a port touches

The Linux-specific code is behind two files. `src/os.zig` chooses between `std.os.linux` and
`src/bsd.zig`; `src/sys.zig` wraps the system calls (`fork`, `execve`, `pipe`, `wait`, signals, file
status). Terminal ioctls (`termios`, window size) are in `src/term.zig` and `src/editor.zig`, process
groups and job state in `src/jobs.zig`, `src/exec.zig` and `src/signals.zig`, the garbage collector's
stack and register roots (per architecture) in `src/gc.zig`, and the facts of `/proc`, `/sys` and
`/etc/os-release` in `src/sysinfo.zig`. A new system adds its names to `bsd.zig` (or a module like it)
and a branch in `sysinfo.zig`.

## The libc question

dksh links no C library (SPEC 4.2), so one static binary runs on any Linux. The
other systems differ:

- **FreeBSD, OpenBSD, NetBSD:** the builds link the system's C library; only
  the Linux binary is static with no libc. The no-libc rule is a promise about
  the Linux binary, not a reason to leave other systems out.
- **macOS:** Apple does not support programs that make system calls directly, so
  the build links `libSystem`. `ptrace` is restricted there.
- **FreeBSD's Linux compatibility layer** may run the Linux binary unchanged.
  That is untested; job control and the debugger are the likely failures.

## If you want to port it

Start with `sys.zig` and `term.zig`: with those two a non-interactive
`dksh -c 'print(1)'` works, and then `jobs.zig` and `exec.zig` give pipelines and
job control. Run the tests with `zig build test spec cli`; the interactive
suites under `tests/interactive/` need a pseudo-terminal and show what still
fails. Send the changes back as a branch that keeps the Linux build unchanged.

## PureDarwin

[PureDarwin](https://puredarwin.org/) is an effort to boot the open source parts of macOS as a system of its own.
The maintainer would like dksh to run there. It is very rough today and dksh has **not been built or run on it**.

The macOS build is the place to start, since both are Darwin, with these things to check: whether `libSystem` there
has what the macOS build links, how the system's own tool chain and Zig's macOS target fit together, and which of
the paths in [macOS: where it keeps its configuration](#macos-where-it-keeps-its-configuration) exist there.
