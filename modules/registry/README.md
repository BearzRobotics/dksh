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
- `registry.installed(hive)` and `registry.windows(hive)` answer the common questions of a SOFTWARE hive.

`tests/registry_hive.py` checks it against hivex (`hivexsh`, `hivexregedit`) on hives that
`tests/registry/hivebuilder.py` writes, and `tests/modules.py` keeps every module in step with the shell.
