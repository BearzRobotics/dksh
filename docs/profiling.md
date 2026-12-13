# Profiling dksh

To find what to make faster, `tools/profile.sh` runs a script under `perf` and draws a flame graph of dksh running it.
Linux only; it needs `perf` and Brendan Gregg's FlameGraph scripts (`git clone https://github.com/brendangregg/FlameGraph`;
set `FLAMEGRAPH=DIR` if it is not in `/stuff/agit/FlameGraph` or `~/FlameGraph`).

```
tools/profile.sh tools/bench/calls.dksh           # profile-out/calls.svg, and calls.folded beside it
tools/profile.sh --all                            # every benchmark in tools/bench
tools/profile.sh --diff before.folded after.folded   # red: more time now, blue: less
tools/profile.sh --off-cpu tools/bench/spawn.dksh    # where it waits (needs root or perf_event_paranoid=-1)
```

The graph is of an optimized build that keeps its symbols (`-Doptimize=ReleaseFast`, not stripped), made into
`zig-out-profile/`; stacks are followed by frame pointer. Open the SVG in a browser: it is searchable and each box
zooms.

## The benchmarks

One file each, so that a graph answers one question.

| File | Question |
|---|---|
| `arith.dksh` | the interpreter's own overhead: arithmetic in a loop |
| `variables.dksh` | scope lookup: reads from nested scopes |
| `calls.dksh` | function calls: frames and arguments |
| `parse.dksh` | the lexer and parser: a very large script |
| `json.dksh` | a large JSON pipeline |
| `spawn.dksh` | process creation: many short external commands |
| `ffi.dksh` | repeated `ffi` calls: the socket to `dksh-ffi` |
| `startup.sh` | interactive startup |

A CPU graph does not sample a sleeping process: a dksh that waits for the `ffi` helper or a child looks efficient in
it. For those use `--off-cpu`. To judge a change, run the same benchmark before and after, keep both `.folded` files,
and draw the difference with `--diff`.

## The script's own view

`tools/profile.sh` shows dksh running; `dksh --profile=FILE` shows the script. The JSON has the self time of every
call path, and `tools/flame.dksh` writes it as folded stacks (one `a;b;c MICROSECONDS` line each), the input of
`flamegraph.pl`:

```sh
dksh --profile=run.json script.dksh
dksh tools/flame.dksh run.json > run.folded
flamegraph.pl run.folded > run.svg
```

Only functions the script defines are in it; work in `$( )`, `|` steps, `subshell` and `&` is not measured. The BSDs
have their own profilers (`pmcstat` on FreeBSD, `ktrace`); the perf route is Linux only.
