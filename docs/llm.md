# dksh for language models: a cheat sheet

For a model (or a person in a hurry) who must write dksh code without having seen
it. dksh is a Unix shell with a C-like scripting language. Everything here is
checked by the tests, so it is true of this version. The full reference is
[language.md](language.md); in a shell, `help NAME` explains any function.

## Run it

```
dksh script.dksh            run a file
dksh -c 'print("hi\n")'     run a string
dksh -n a.dksh b.dksh      only check them (parse and resolve names; every file, every warning)
dksh fmt script.dksh        the formatter (see style.md)
dksh --test file.dksh       run the tests in a file
```

## The shape of the language

Blocks use braces, statements need no semicolons, `#` starts a comment. A line that
starts with a name that is not a variable or function is a **command** (a
program to run), as in any shell.

```dksh run
var name = "dksh"
const n = 3
var items = [1, 2, 3]
var ages = {"ann": 31, "bo": 27}

fn double(x) {
	return x * 2
}

for (i in items) {
	print("${double(i)} ")
}
print("\n")
if (n > 2 && name == "dksh") {
	print("${name} has ${len(items)} items, ann is ${ages["ann"]}\n")
}
```

```output
2 4 6 
dksh has 3 items, ann is 31
```

## Pipelines carry values, not only text

`|>` passes a value to a stage. Stages such as `lines`, `table`, `sortBy` and
`map` work on lists and records; a program's output is text until a stage reads it.

```dksh run
var rows = [{"name": "a", "size": 9}, {"name": "b", "size": 3}]
print("${rows |> sortBy(.size) |> map(.name)}\n")
```

```output
["b", "a"]
```

## Running programs

`@(COMMAND)` runs a program and gives its output as a list of lines; a command that
fails raises an error unless you ask for its status.

```dksh run
var out = @(echo hello)
print("${out} ${status(false)} ${status(true)}\n")
print("${[1, 2, 3] |> map(x => x * 2)}\n")
```

```output
["hello"] 1 0
[2, 4, 6]
```

## Structs and classes

```dksh run
struct Point {
	x: int
	y: int
	fn norm1() {
		return self.x + self.y
	}
}

var p = Point(3, 4)
var q = p            # a struct is copied when stored
q.x = 10
print("${p} ${q} ${p.norm1()} ${p == Point(3, 4)}\n")
```

```output
Point {x: 3, y: 4} Point {x: 10, y: 4} 7 true
```

A `class` is shared, not copied, and has `extends`. A subclass `init` calls
`super.init(...)`.

## Errors

```dksh run
try {
	var v = [1, 2][5]
} catch (e) {
	print("caught: ${e.message}\n")
}
```

```output
caught: index 5 out of range (length 2)
```

## C libraries

`ffi` calls C functions through a separate helper program (see [ffi.md](ffi.md)).
A pointer is an `ffi.Pointer`, `NULL` is `null`, and `Struct.at(pointer, layout)`
keeps a struct's fields in C memory. After a crash, call `ffi.close()`.

## Things that are different from what you expect

- `/` on integers truncates. There is no `??`: use `orelse`.
- Strings do not multiply (`"-" * 3` is an error): use `text.repeat`.
- `len(s)` counts characters; `bytes.len(s)` counts bytes.
- Map keys are strings. `list.push(items, v)` appends; there is no list comprehension
  and no `range()` function (`for (i in 0..n)` is the loop).
- `$?` does not exist; use `status()` (the last status) or `status(COMMAND)`, which runs a
  command and never raises. Signals: `kill -TERM PID`.
- A statement that starts with a name is a command. To use a value there, write
  `print("${value |> ...}")` or assign it first.
- Field selectors in stages are written `.name`.
- Objects (classes and structs) do not convert to JSON; convert the fields.
- A module-level function named like a program (say `find`) hides that program
  inside the module.
- `pub` at module level needs `const`.
- Layouts for binary data are given where you call (`Header.unpack("<4sii", raw)`,
  `h.pack("<4sii")`), not in the struct.

## Where to look

| Need | Go to |
|---|---|
| every function, with an example | `help NAME` in the shell, [language.md](language.md) |
| the exact syntax | [grammar.ebnf](grammar.ebnf) |
| shell use: prompt, history, jobs | [shell.md](shell.md) |
| larger scripts, modules, tests | [advanced-scripting.md](advanced-scripting.md) |
| small programs that run | [../examples/](../examples/README.md) |
