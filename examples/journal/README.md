# journal: the systemd journal from dksh

`journal.dksh` reads and writes the journal through libsystemd, using `ffi`. It is an example of what `ffi`
can do and a test of it, not part of the shell. It needs Linux with systemd, `libsystemd.so.0` and the
`dksh-ffi` helper. The BSDs have no journal.

```dksh
import "./journal" as journal

for (e in journal.read({n: 5, unit: "ssh.service", priority: "warning"})) {
	print("${e.time} ${e.message}\n")
}
journal.send("backup finished", {priority: "info", fields: {JOB: "nightly"}})
```

- `journal.read(options)`: the last `n` entries (default 100), oldest first; with `since` (seconds since the epoch) the first `n` from then on. Options `unit`, `priority` (that one or more urgent: a name from `emerg` to `debug`, or 0 to 7), `match` (`{FIELD: value or [values]}`) and `grep` (a regex the message must match).
- `journal.send(message, {priority, fields})`: one entry. Field names are capitals, digits and `_`.
- `journal.available()`: whether libsystemd and the helper can be opened.
- `jctl.dksh [-n N] [-u UNIT] [-p PRIORITY] [-g REGEX]`: a viewer.

The entry `send` writes is stored by journald a moment later, so a read right after may not see it.
Run `tests/journal.sh` to check it against the real journal.
