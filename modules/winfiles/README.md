# winfiles: the plain files of a Windows installation, read only

`winfiles.dksh` reads the text and XML files of a Windows installation (mounted, or a copy) and gives them back as
data. A shipped module: `share/dksh/lib/winfiles.dksh`, imported for every shell by
`etc/dksh/dkshrc.d/55-winfiles.dksh` (rename it to `55-winfiles.dksh.disabled` to leave it out); `help winfiles`
describes it. Nothing is written.

```dksh
import "winfiles" as winfiles

var etc = "/mnt/windows/Windows/System32/drivers/etc"
for (h in winfiles.hosts("${etc}/hosts")) { print("${h.address} ${h.names}\n") }
var t = winfiles.task("/mnt/windows/Windows/System32/Tasks/Microsoft/Windows/Defrag/ScheduledDefrag")
print("${t.uri}: ${t.actions[0].command} ${t.actions[0].arguments}\n")
```

| Function | File | Answer |
|---|---|---|
| `winfiles.read(path)` | any Windows text file | the text, whether it is UTF-16 (either order), UTF-8 with or without a mark, or Latin-1 |
| `winfiles.hosts(path)` | `hosts`, `lmhosts` | `[{address, names, comment}]` |
| `winfiles.services(path)` | `services` | `[{name, port, protocol, aliases, comment}]` |
| `winfiles.protocols(path)` | `protocol` | `[{name, number, aliases, comment}]` |
| `winfiles.bootini(path)` | `boot.ini` (XP and before) | `{timeout, default, systems: [{path, name, options}], other}` |
| `winfiles.task(path)` | a file in `Windows/System32/Tasks` | `{uri, author, description, date, enabled, hidden, principal, triggers, actions}` |
| `winfiles.unattend(path, {secrets})` | `unattend.xml`, `autounattend.xml` | `{passes, accounts, computer_name, product_key, time_zone}` |

An answer file can hold passwords. They are replaced by `"<redacted>"` in the answer unless you pass `{secrets: true}`;
`accounts` says which accounts have one (`has_password`) either way.

`tests/winfiles.py` writes these files in every encoding and checks the answers; `tests/modules.py` keeps the module
in step with the shell.
