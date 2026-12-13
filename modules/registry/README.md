# registry: Windows registry hive files, read only

`registry.dksh` reads the hive files of a Windows installation (`SYSTEM`, `SOFTWARE`, `SAM`, `SECURITY`,
`NTUSER.DAT`, `BCD`): keys, values of every type, last-write times, big data. It is a shipped module:
`share/dksh/lib/registry.dksh`, imported for every shell by `etc/dksh/dkshrc.d/45-registry.dksh` (rename that file to
`45-registry.dksh.disabled` to leave it out), and `help registry` describes it. Mounting the Windows disk stays the
system's job (`ntfs-3g`); the hive is read as an ordinary file and never changed.

```dksh
import "registry" as registry

var h = registry.open("/mnt/windows/Windows/System32/config/SOFTWARE")
print("${registry.windows(h).product} build ${registry.windows(h).build}\n")
for (p in registry.installed(h)) { print("${p.name} ${p.version}\n") }
print("${registry.get(h, "Microsoft\\Windows NT\\CurrentVersion", "ProductName")}\n")
```

- `registry.open(path)`: a handle, to give to the others.
- `registry.key(hive, path)`: `{name, path, written, subkeys, values}`, or null. A path is keys joined by a backslash
  (a slash works too), case does not matter, `""` is the root. A value is `{name, type, data}`.
- `registry.get(hive, path, name = "")`: one value, decoded (`REG_SZ` text, `REG_MULTI_SZ` a list, `REG_DWORD` and
  `REG_QWORD` numbers, the rest bytes as a string); `""` is the default value.
- `registry.subkeys(hive, path = "")` and `registry.walk(hive, path = "", limit = 100000)` list keys.
- `registry.open(path, {logs, write})`: a hive Windows did not close cleanly (Fast Startup, hibernation, a crash: its two
  sequence numbers differ) is brought up to date from the transaction logs next to it, `SOFTWARE.LOG1` and `.LOG2`, the
  way Windows does at boot, each log entry only if its checksum is right. `h.recovery` says what was applied;
  `registry.logs(path)` shows what the logs hold without opening anything. `logs: false` reads the hive as it is.
- Writing is opt-in and small: `registry.open(path, {write: true})`, then `registry.setValue(hive, path, name, value)`
  changes a value that exists, in place, when the new data fits the room the old data has (a longer one needs a new
  cell; it is refused, nothing changes), and `registry.save(hive, to)` writes a new file with the logs applied and the
  checksum right. Replacing the original needs `{inPlace: true}`. Do not edit a disk Windows has hibernated.
- `registry.installed(hive)` and `registry.windows(hive)` answer the common questions of a SOFTWARE hive.

`tests/registry_hive.py` checks it against hivex (`hivexsh`, `hivexregedit`) on hives that
`tests/registry/hivebuilder.py` writes, and `tests/modules.py` keeps every module in step with the shell.

## Questions about a Windows installation

| Function | Hive | Answer |
|---|---|---|
| `registry.windows(h)` | SOFTWARE | product, edition, build, version, install date, owner |
| `registry.installed(h)` | SOFTWARE | programs with name, version, publisher, size |
| `registry.machine(h)` | SYSTEM | computer name, time zone, UTC offset, last shutdown |
| `registry.services(h)` | SYSTEM | services and drivers: start type, kind, program, account |
| `registry.autoruns(h)` | SOFTWARE, NTUSER.DAT | what starts at login or boot (Run, RunOnce, Winlogon shell) |
| `registry.accounts(h)` | SAM | local accounts: enabled, has a password record, last logon; never the hash |
