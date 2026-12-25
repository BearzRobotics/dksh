# Examples

Small scripts you can run and read. Each one starts with a comment that says
what it shows, the command to run it and what you should see.

**Start here.** Read them in this order: `hello`, `fizzbuzz`, `collections`,
`errors`, `pipeline`, then any other. Each is short enough to read in a minute.

## Running one

From the top of a source checkout, after `zig build`:

```
zig-out/usr/bin/dksh examples/hello.dksh Ada
```

prints

```
Hello, Ada!
called with 1 argument
```

If dksh is installed (`dksh` is on your `PATH`), type `dksh examples/hello.dksh`.
You can also make a script executable (`chmod +x examples/hello.dksh`) and run
`./examples/hello.dksh`; each has a `#!/usr/bin/dksh` first line, so that works
when dksh is installed there.
The four programs in folders (`tetris`, `doom`, `pacman`, `ui-mouse`) are also
installed, under `share/dksh/examples/`.

If a script prints `error: ...` and points at a line, that is dksh doing what
it promises: failing loudly. `trap_cleanup.dksh` does it on purpose.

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
| `pacman/` | Pacman with four ghosts; draws pictures, colored cells or text by what the terminal can do (see its README) |
| `ui-mouse/` | a paint program that shows the mouse, `ui.hit` and clicks in `ui` (see its README) |
| `trap_cleanup.dksh` | `trap("EXIT", ...)` cleanup that runs even on failure (exits 1 by design) |

See [docs/language.md](../docs/language.md) for the full reference.
