# evtx: Windows event logs, read only

`evtx.dksh` reads `.evtx` files, the event logs in `Windows/System32/winevt/Logs` of a Windows installation, and gives
the events as records, so `|> where(.level == "error")` works on the logs of a dead system. It is a shipped module:
`share/dksh/lib/evtx.dksh`, imported for every shell by `etc/dksh/dkshrc.d/50-evtx.dksh` (rename that file to
`50-evtx.dksh.disabled` to leave it out), and `help evtx` describes it. Mounting the Windows disk stays the system's
job (`ntfs-3g`); the log is read as an ordinary file and never changed.

```dksh
import "evtx" as evtx

var events = evtx.open("/mnt/windows/Windows/System32/winevt/Logs/System.evtx")
print("${evtx.info(events).records} events\n")
for (e in evtx.read(events, {n: 20, level: "error"})) {
	print("${e.record} ${e.provider} ${e.id} ${json.stringify(e.data)}\n")
}
```

- `evtx.open(path)`: a handle, to give to the others.
- `evtx.info(events)`: `{version, chunks, records, first, last, next_record, dirty, full}`; `first` and `last` are times.
- `evtx.read(events, {n, id, level, provider, since, until})`: the newest `n` events that match (default 100), oldest
  first. `level` is this or more severe: `"critical"`, `"error"`, `"warning"`, `"information"`, `"verbose"` or 1 to 5.
  An event is `{record, time, id, level, level_name, provider, provider_guid, channel, computer, task, opcode, keywords,
  process, thread, user, data, values}`: `time` is seconds since 1970 (as in `journal.read`), `data` the named fields as a
  map (numbers, hex as text, times, byte strings as hex, text lists), `values` the fields that have no name.

The text of an event's message is stored in the provider's DLL on the Windows disk, not in the log, so it is not here:
provider, id and the data say what happened. Only the current format is read (Windows Vista and later).

`tests/evtx_log.py` builds logs with `tests/evtx/evtxbuilder.py` (every value type, several chunks, damaged files) and,
with `EVTX_LOGS=a.evtx:b.evtx`, also decodes real logs kept outside the repository; `tests/modules.py` keeps every
module in step with the shell.
