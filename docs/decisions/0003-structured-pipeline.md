# 0003: commands as the source of `|>`

2026-12-08. Phase 4 of the roadmap, first half. The design is in
`PLAN-structured-pipeline.md` and `REVIEW-language.md`; this records how it was
built and what had to be decided on the way.

## Model

The source of a chain is a lazy sequence (see 0001) backed by processes. Nothing
runs until an item is asked for, and the consumers that already close producers
also stop processes. So `where`, `map`, `select`, `first` and the other stages
that go item by item stream, and only `sortBy`, `to`, `$( )` and the few others
that need every item hold the whole result (the table in `docs/language.md`).

Closing early: close the pipe, send SIGPIPE, then SIGTERM after 100 ms and
SIGKILL after 1 s. A program that is neither writing nor dying cannot hold the
shell.

The processes stay in the shell's process group, so Ctrl-C reaches them while
the shell reads. They are not jobs: Ctrl-Z is ignored for them.

*Changed 2026-12-14 (0.16.0, after a stress test).* An interactive shell now
puts the processes of a source in a group of their own and gives that group the
terminal while it reads, as for any foreground job. Ctrl-C then reaches only the
programs, and the shell ends the statement when it sees one die of SIGINT.
Ctrl-Z stops the group; the shell notices within 100 ms (it waits for the
output with a timeout, and looks at the children when that runs out), puts the
whole line to sleep as a job (jobs.zig `sourceStopped`, the same machinery that
stops a loop around a program), and `fg` continues the group and the line. It
works only where the line owns its stack (not inside a producer, a `trap` or a
`timeout`); there the old rule stays: the processes share the shell's group and
ignore Ctrl-Z. A program that is given the items (`x |> command prog`) is started
at the first item and fed while its output is read (poll on both pipes, the
write non-blocking), so an endless source works; records are still collected
first, because they name files.

## Trust

Program output is data. On a terminal it is escaped. A record may be at most
16 MiB. Description files are read only from absolute data directories, and a
program is given `json_args` only after its `--help` contains the `identify`
strings (checked with no input and a 3 s limit).

## Decided here

- A script's own function with a stage's name wins over the stage.
- `first` without a number gives the item itself; `first(n)` gives a list.
- `where` drops `"total": true` rows; `sortBy` keeps them, after the rest.
- `shape: "map"` output is one item.
- `> file` may follow a chain; `|` may not.
- `|> command prog` takes text; records are refused rather than guessed at.

## Not yet

(As of the first half of phase 4. All of these have been built since.)

The other stages, a check for misspelt field names, CSV, and giving records to a
command as its arguments or JSON input (`json_in_args`).
