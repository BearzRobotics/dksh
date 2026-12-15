# Examples

Small, runnable dksh scripts. Run one with `dksh examples/NAME.dksh [args]`,
or `chmod +x` it and run it directly (each has a `#!/usr/bin/dksh` line).

| Script | Shows |
|---|---|
| `hello.dksh` | variables, interpolation, `args`, functions with defaults |
| `fizzbuzz.dksh` | `while`, `if`/`else if`, integer math |
| `collections.dksh` | arrays, maps, `map`/`filter`/`sort`, closures, `window`, `chunks`, set operations, `math.avg` |
| `classes.dksh` | classes, `extends`, `super`, `isInstance`; and a struct, which is copied |
| `errors.dksh` | `try`/`catch`/`finally`, failed commands as errors |
| `regex.dksh` | regular expressions: named groups, replace, split, `=~` |
| `pipeline.dksh` | pipes, redirection, `$(...)` and `@(...)` capture, `trap`, `join` of two lists |
| `json.dksh` | `json.stringify` / `json.parse` |
| `files.dksh` | a directory report using `find`, `path.stat` and a struct |
| `structs.dksh` | structs: typed fields, copies, `==` by fields, bytes into a struct |
| `commands.dksh` | a `fn` as a command: flags, types, named arguments, `--help`, a two-word command |
| `ffi.dksh` | calling C libraries with `ffi` (needs `dksh-ffi`) |
| `doom/` | a walk through the real Doom levels in a software renderer written in dksh, in the terminal and (through `ffi` and SDL2) in a window; needs a Doom WAD you own (see its README) |
| `screen.dksh` | a full-screen menu with `term` and `ui`, and a picture where the terminal shows them |
| `tetris/` | a Tetris that draws pictures, colored cells or text by what the terminal can do (see its README) |
| `trap_cleanup.dksh` | `trap("EXIT", ...)` cleanup that runs even on failure (exits 1 by design) |

See [docs/language.md](../docs/language.md) for the full reference.
