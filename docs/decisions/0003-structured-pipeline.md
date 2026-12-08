# 0003: commands as the source of `|>`

2026-12-08. Phase 4 of the roadmap, first half. The design is in
`PLAN-structured-pipeline.md` and `REVIEW-language.md`; this records how it was
built and what had to be decided on the way.

## Model

The source of a chain is a lazy sequence (see 0001) backed by processes. Nothing
runs until an item is asked for, and the consumers that already close producers
also stop processes. So `where`, `map`, `select` and `first` stream, and only
`sortBy`, `to` and `$( )` hold the whole result.

Closing early: close the pipe, send SIGPIPE, then SIGTERM after 100 ms and
SIGKILL after 1 s. A program that is neither writing nor dying cannot hold the
shell.

The processes stay in the shell's process group, so Ctrl-C reaches them while
the shell reads. They are not jobs: Ctrl-Z is ignored for them.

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
