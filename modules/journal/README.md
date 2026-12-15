# journal: the systemd journal from dksh

`journal.dksh` reads and writes the journal through libsystemd, using `ffi`. It is a shipped module: a Linux
build installs it as `share/dksh/lib/journal.dksh`, and `etc/dksh/dkshrc.d/30-journal.dksh` imports it for every
shell, so `journal.read` is there at the prompt and `help journal` describes it (the module tells `help` itself, with
`module.help`). To leave it out, rename the drop-in to `30-journal.dksh.disabled`. It needs Linux with systemd,
`libsystemd.so.0` and the `dksh-ffi` helper. The BSDs have no journal.

```dksh
import "journal" as journal

for (e in journal.read({n: 5, unit: "ssh.service", priority: "warning"})) {
	print("${e.time} ${e.message}\n")
}
journal.send("backup finished", {priority: "info", fields: {JOB: "nightly"}})
```

- `journal.read(options)`: the last `n` entries (default 100; `n: null` for all), oldest first; with `since` (seconds since the epoch) the first `n` from then on, and `until` (the same) nothing later. Options `unit`, `priority` (that one or more urgent: a name from `emerg` to `debug`, or 0 to 7), `match` (`{FIELD: value or [values]}`), `boot` (`true` for this boot, or a boot id) and `grep` (a regex the message must match).
- `journal.follow(options, each)`: calls `each(entry)` for the last `n` entries (default 10), then for new ones as they arrive, until `each` returns `false`, `timeout` seconds pass or Ctrl-C. Options as `read`, without `since` and `until`.
- `journal.send(message, {priority, fields})`: one entry. Field names are capitals, digits and `_`.
- `journal.available()`: whether libsystemd and the helper can be opened.
- `jctl [-n N] [-u UNIT] [-p PRIORITY] [-g REGEX] [-b] [--since TIME] [--until TIME] [-f] [-o short|cat|json] [--view]`: a viewer (`jctl --help`, `man jctl`); priorities in color on a terminal. It is a shell function the drop-in defines, calling `share/dksh/lib/jctl.dksh`; it is not a program in `bin/`.

The entry `send` writes is stored by journald a moment later, so a read right after may not see it.
Run `tests/journal.sh` to check it against the real journal.
