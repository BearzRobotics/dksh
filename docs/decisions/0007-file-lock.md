# 0007: `file.lock`, a lock for scripts that share a file

2026-12-20. Status: proposed, not built. Asked for by a project that writes progress files from several
processes and has no way to take turns.

## Context

What the source shows today (checked 2026-12-20):

- `flock` is used inside dksh only, on its own output files (`src/debug.zig`, `src/dap.zig`). `src/bsd.zig`
  already wraps `flock` for the BSDs and macOS. No script can reach it.
- There is no open-file value among the file functions (`file.read`, `file.write`, `file.append`, ...): each
  call opens, works and closes. A lock that outlives one call has nowhere to live unless we add a kind of value.
- `docs/language.md` ("trap") shows the lock a script writes by hand: `file.write(lock, str(sys.pid()))` and
  `trap("EXIT", ...)`. It is wrong after a crash (the file stays) and racy (two scripts both see no file).
- Waiting in dksh is done in short pieces so that Ctrl-C, a trapped signal and a time limit end it
  (`sleepFor` in `src/builtins.zig`, using `signals.anyPending`, `term.wasInterrupted`, `deadline.fired`).
- The workarounds the requester named: the `flock` program (a new dependency, and it cannot guard several
  statements of one script) and `file.mkdir` as a lock (stale after a crash, which is the very problem).

## Decision

One function, a lock held for the length of a function you give it:

```dksh
file.lock("/var/run/job.lock", fn() { ... })                     # waits for its turn
file.lock(path, fn() { ... }, {timeout: 0})                      # does not wait: raises LockError at once
file.lock(path, fn() { ... }, {timeout: 5, shared: true})        # wait up to 5 s; several readers may share
```

- Returns what the function returns. An error in the function leaves the lock released and travels on.
- The lock is released when the function ends, however it ends (return, error, `exit`, a signal that stops the
  script), and by the kernel if the process dies (kill -9, power cut). No lock is ever stale.
- `timeout`: seconds to wait; absent means wait for ever; `0` means try once. A lock not obtained raises
  `LockError` (a `FileError` with `.path` and `.held_by` when the system can say) which `catch` handles. One
  function, so no separate `tryLock` and nothing to pick between (the project keeps one way to do a thing).
- `shared: true` takes a shared lock, for readers; the default is exclusive.
- Built on `flock(2)`: the same lock as the `flock` program and other tools that use `flock`, so a script and a
  C program or a shell script can guard the same file. It is advisory: it stops only those who ask for it.

### Why a function and not a handle

A handle (`var h = file.lock(p)` and `h.release()`) is forgettable: a lock that outlives its code because
someone returned early. With a function the end of the lock is in the text. It also needs no new kind of value,
no finalizer on garbage collection, and no rule for what a copied handle means. If a second use appears that a
function cannot express, a handle can be added later without changing this.

### Details that decide whether it is right

1. **The lock file.** Opened `O_RDWR|O_CREAT|O_CLOEXEC`, mode 0600 (umask applies). If that fails with a
   permission or read-only error, retry `O_RDONLY` on a file that exists: `flock` needs no write access, so a
   lock on a read-only file or a directory works. The file is never removed by dksh: removing a lock file lets
   two processes lock two different files of the same name.
2. **`O_CLOEXEC`, always.** A command started inside the function (`rsync`, `sleep 60 &`) must not inherit the
   descriptor, or it would keep the lock after dksh ended or the function returned. A test checks exactly this.
3. **Forks that do not exec** (`subshell { }`, a background group) share the open file description, so the lock
   lasts until the last of them ends. Documented; to verify against `src/jobs.zig` which constructs fork.
4. **Same process, same file.** `flock` locks per open file description, so a second `file.lock` of the same
   file inside the first would wait for itself for ever. dksh remembers (device, inode) of the locks it holds and
   raises `LockError` ("already held by this script") instead. A shared lock inside a shared lock is allowed.
5. **Waiting.** `flock(LOCK_NB)` in a loop of at most 100 ms sleeps, as `sleepFor` does, so Ctrl-C, `trap` and
   time limits work. (A blocking `flock` would not return on a signal that arrives just before the call.)
   Fairness is not promised: a waiter may starve under contention; documented.
6. **Coroutines.** What happens if the function yields while holding a lock is to be decided by reading
   `src/coro.zig`; the safe default is to raise, as the lock belongs to the call that holds it.
7. **Network file systems.** `flock` on NFS is emulated through `fcntl` on Linux and is not reliable on all
   servers. Documented as a limit: use a local file.
8. **Targets.** Linux (`std.os.linux.flock`), FreeBSD, NetBSD, OpenBSD, macOS (`bsd.flock`). Redox: parked with
   the port. No other function is needed, so `docs/PORTING.md` gets one line.

### Alternatives rejected

- `fcntl` record locks (POSIX locks): released when the process closes any descriptor of the file, even one
  opened elsewhere, which would silently drop the lock if a script reads the same file. Open-file-description
  locks (`F_OFD_SETLK`) fix that on Linux but do not exist on the BSDs.
- `lockf`: the same trap as `fcntl`.
- Lock directory with `file.mkdir`: stale after a crash.
- A `flock` helper program: a documented backend dependency and no way to hold it across statements.

## Tests (before the feature is called done)

- Two dksh processes: the second with `timeout: 0` raises `LockError` while the first holds; gets the lock when
  the first ends. Shared and exclusive combinations (4 cases).
- The holder killed with `kill -9`: the next `file.lock` succeeds at once.
- A command with `sleep 30 &` started inside the function: after the function returns, another process gets the
  lock (the descriptor was not inherited).
- An error, `return`, `exit` and a trapped signal inside the function all release.
- The same file locked twice in one script: `LockError`, no hang.
- Ctrl-C and a time limit end a wait within 0.2 s.
- The lock is the same one the `flock` program takes (`flock -n FILE true` fails while held).
- A read-only file and a directory can be locked; a missing directory raises `FileError` with the path.
- Run in the Linux suite, FreeBSD, NetBSD, OpenBSD and both macOS runners.

## Documentation

`docs/language.md` (the file table and the "trap" example, which becomes `file.lock`), `docs/manpages/`,
`helpdata` entry with a runnable example (the help examples are executed by the test suite), `CHANGELOG.md`,
and the error class in the table of errors.

## Open questions for the maintainer

1. Is `{timeout: 0}` raising acceptable, or should the not-obtained case return `false`? (Raising keeps the return
   value of the function unambiguous; I recommend it.)
2. Name: `file.lock` reads well; the alternative `file.withLock` says more. I recommend `file.lock`.
3. May a lock be taken on a path whose file does not exist and cannot be created (raises) or only on existing
   files? Recommend: create it, as `flock(1)` does.
