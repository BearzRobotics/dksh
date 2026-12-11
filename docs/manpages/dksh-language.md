# NAME

dksh-language - the dksh scripting language

# DESCRIPTION

This is the reference for the language: what a script may contain and what it
means. How to use the shell is in **dksh**(1) and **dksh-config**(5); a guide
with tasks is **dksh-scripting**(7). The long guide is `docs/language.md` in the
source, and the grammar is `docs/grammar.ebnf`.

Inside the shell, `help NAME` explains any function, builtin or topic named here,
`help categories` lists the groups of the help, and `help search WORD` finds a
word anywhere in it.

# SOURCE TEXT

A comment runs from `#` to the end of the line. Statements end at a newline or
`;`. A backslash at the end of a line continues it, and newlines are ignored
inside `( )`, `[ ]` and `{ }`. A statement that ends in `}` needs no separator
before the next.

Words that mean something to the parser:

    var const if else while for in fn class extends return break continue
    try catch finally import as subshell yield enum switch defer pub
    true false null orelse

One tab per level, the opening brace on the line of what opens it. `dksh
fmt` writes scripts that way (`dksh fmt --help`).

# THE TWO MODES

Every statement is read in one of two modes, by how it starts.

Expression mode is used inside the parentheses of `if`, `while` and `for`, after
`=` in `var`, `const` and assignments, after `return`, inside `${ }`, inside the
parentheses of a call, and inside `[ ]` and `{ }` literals. Command mode is
everywhere else.

    var x = 5               # a declaration
    x += 1                  # an assignment
    print("${x}\n")                # a call: 6
    echo $x                 # a command
    if (x > 3) { echo big } # an expression in parentheses
    if grep -q x file { }   # a command as the condition

The same symbols mean different things:

| Symbol | In a command | In an expression |
|---|---|---|
| `\|` | pipe bytes to the next command | bit or |
| `\|\|` | run the next if this failed | either bool is true |
| `&&` | run the next if this succeeded | both bools are true |
| `&` | at the end: run in the background | bit and |
| `> >> <` | redirect | greater than, shift right, less than |
| `!` | succeed when the command fails | not |
| `\|>` | the same in both: give the left side to a stage or function | |

Common mistakes: `if n > 3 {` runs a command named `n` and writes a file named
`3`; write `if (n > 3) {`. `var d = a || "vi"` is an error; the default is
`a orelse "vi"`. `print (x)`, with a space, runs a command named `print`. `help
modes` has the rest.

# TYPES AND VALUES

| Type | Examples |
|---|---|
| null, bool | `null`, `true`, `false` |
| int | `42`, `0x1f`, `0o755`, `0b101`, `1_000`: 64 bits, overflow is an error |
| float | `3.14`, `1e-3`: 64 bits, printed so that it reads back, `3.0` |
| string | `"text"`, `'text'`: UTF-8, immutable, counted in characters |
| array | `[1, 2, 3]`: ordered, growable, negative indexes count from the end |
| map | `{name: "x", "two words": 2}`: insertion ordered, a missing key is null |
| function | `fn(x) { return x }`, `x => x * 2`: first class, closures |
| regex | `regex('^\d+$')`: a compiled regular expression |
| datetime | `time.now()`: with offset, local date and time, date, time |
| enum value | `State.running` |
| object | an instance of a class |

There is no implicit conversion except into strings (interpolation and command
arguments): `"5" + 1` is an error, `int("5") + 1` is 6. Conditions, `!`, `&&` and
`||` need real bools. `==` compares numbers by value (`1 == 1.0`), strings by
content, arrays and maps structurally, objects and functions by identity.
Arrays, maps and objects are reference values. `type(x)` names the type of a
value.

`var` declares a variable and `const` one that cannot change; both need an
initial value. Scope is lexical, by block. Shell variables are not environment
variables: the environment is the `env` map, and assigning to `env.NAME`
exports it to the commands started afterwards. In a command, `$name` looks at
variables first, then `env`. `args` is the array of script arguments.

    const limit = 10
    var n = 0
    env.GREETING = "hello"
    sh -c 'echo $GREETING'      # hello

# STRINGS AND ESCAPES

| Form | Meaning |
|---|---|
| `"double"` | interpolates `$name` and `${expression}`; escapes below |
| `'single'` | literal: no escapes, no interpolation |
| `"""triple"""` | multi-line, interpolates; drops the newline after the opening quotes and the common leading indentation |

Escapes in double quotes: `\n` newline, `\t` tab, `\r` return, `\0` NUL, `\e`
escape, `\\` a backslash, `\"` a quote, `\$` a dollar sign, `\xHH` an ASCII
character by two hex digits (00 to 7F: `"\x41"` is `A`), and `\u{263A}` any
character by code point. A byte above 7F is not text by itself, so `"\xE9"` is
an error (E0127); write `"\u{e9}"`. An escape that does not exist is E0127 too.

`${value:spec}` formats a value with printf's codes: flags, width, `.precision`
and a type (`d x X o b f e g c s`): `${3.14159:.2f}`, `${n:05d}`. `help format`.

# OPERATORS

From the tightest to the loosest:

| Operators | Notes |
|---|---|
| `( ) [ ] .` | call, index, member |
| `! ~ -x` | not, bit not, minus (right to left) |
| `* / %` | `/` on two ints is integer division; dividing by zero is an error |
| `+ -` | `+` also joins strings and arrays |
| `<< >>` | shifts of 0 to 63 |
| `& ^ \| orelse` | one level, left to right, as in Zig: `4 \| 1 & 3` is `(4 \| 1) & 3` |
| `< <= > >= in` | `in` tests an array element, a map key or a substring |
| `== != =~ !~` | `=~` matches a string against a regex or string pattern |
| `&&` | short-circuit, bools only |
| `\|\|` | short-circuit, bools only |
| `? :` | right to left |

`x orelse y` is `y` only when `x` is null. `x |> f(a)` calls `f(x, a)`. The
assignment operators are `= += -= *= /= %= &= |= ^= <<= >>= ++ --`.

# SLICING AND INDEXING

`x[i]` is an item (a string gives a one-character string). `x[a..b]`, `x[a..]`
and `x[..b]` copy part of an array or string; the end is not included, negative
bounds count from the end, and a bound outside the value is an error. String
slices count characters. Assigning into a slice is an error. A map is read with
`m.key` or `m["two words"]`. `for (i in 0..n)` counts from 0 to n - 1.

# CONTROL FLOW

    if (n < 5) { print("small\n") } else if (n < 10) { print("medium\n") } else { print("large\n") }
    while (i < 10) { i += 1 }
    for (item in ["a", "b"]) { print("${item}\n") }
    for (var i = 0; i < 3; i++) { print("${i}\n") }
    for (key in someMap) { print("${key}\n") }

A condition is `( expression )` or a command, true when it exits with status 0.
`break` and `continue` work in all loops, and a loop may be labelled:
`outer: for ... { break :outer }`.

`switch` has no fall-through. A pattern is a value, a range of numbers (the end
excluded) or `.name` for an enum member; an enum switch names every member or
has `else`.

    enum State { running, stopped }
    switch (s) {
        .running => print("up\n"),
        .stopped => { print("down\n") },
    }
    var size = switch (n) { 0 => "empty", 1..1024 => "small", else => "large" }

`defer rm -rf $work` runs when the block is left, however it is left.
`var [host, port] = split(line, ":")` unpacks an array.

# FUNCTIONS

    fn greet(name, greeting = "Hello") { return "${greeting}, ${name}!" }
    fn total(...numbers) {
        var sum = 0
        for (n in numbers) { sum += n }
        return sum
    }
    var double = x => x * 2

Parameters may have defaults, which can use earlier ones; a last `...name`
collects the rest into an array. A wrong number of arguments is an error. A
function without `return` returns null. Functions are hoisted within their
block and close over variables by reference.

A function containing `yield` is a producer: calling it gives a sequence that
runs only as items are asked for. A function can also be called as a command:
its arguments are then strings, its output is what it prints, and its status is
0 unless it raises an error.

# CLASSES AND ENUMS

    class Mount {
        var device = ""
        fn init(device) { self.device = device }
        fn describe() { return "mount of ${self.device}" }
    }
    class UsbMount extends Mount {
        fn init(device) { super.init(device) }
    }

A class has fields (`var name = default`) and methods (`fn`); `self` is the
instance. Calling the class constructs an instance and runs `init`. A field
that the class does not declare cannot be read or set. Inheritance is single:
`extends`, `super.name(...)`, and a child `init` must call `super.init(...)` if
the parent has one. `isInstance(obj, Class)` is true for the class and its
subclasses. `str(obj)` calls `toString()` if defined. An `enum` names its members;
`for (m in State)` visits them.

# ERRORS

An uncaught error stops the script. In a script a command that exits non-zero is
an error too, unless it is a condition, left of `&&` or `||`, after `!`, or
inside `status()`; `set +e` turns that off for the shell.

    try {
        mount $dev /mnt
    } catch (e: CommandError) {
        printErr("failed with ${e.status}: ${e.message}\n")
    } finally {
        umount /mnt
    }

`catch (e)` takes every error; `catch (e: Type)` takes a class and its
subclasses. The classes are `Error` (message, file, line, column, stack),
`CommandError` (also status, argv) and `FileError` (also path); extend `Error`
for your own and raise it with `error(obj)`. `error("message")` raises a plain
one. `finally` runs however the body ends.

Common mistakes have a code such as `E0004`: `dksh --explain E0004` or `help
E0004` gives the cause, a failing example and the fix. The codes run from E0001
to E0127; E0101 to E0125 are habits from other shells. `help errors`.

# MODULES

`import "./name" as n` runs a file once and binds its `pub` declarations under
`n`. `pub` goes before a top-level `const`, `fn`, `class` or `enum`. The file
looked for is `name`, `name.dksh` and `name/main.dksh`; a path with a slash is
relative to the importing file, and a bare name is searched in
`~/.local/share/dksh/lib`, `/usr/local/share/dksh/lib` and `/usr/share/dksh/lib`.
`source file` runs a file in the current scope instead.

# COMMANDS AND VALUES

A command line starting with a name runs a function of yours, a builtin or a
program. `$(cmd)` is its output, `@(cmd)` its lines, `status(cmd)` its status,
and `capture(cmd)` a record with `out`, `err` and `status`. A bare `status` is
the status of the last command, as `$?` is in bash. `cmd |> stage ...` passes
the output on as records through stages such as `where`, `sortBy`, `select`,
`groupBy` and `count` (`help stages`, `help records`). Data formats `json`,
`toml`, `yaml`, `xml`, `ziggy`, `csv` and `zsv` have `parse`, `load`, `stringify` and
`save`, or `from("csv")` and `to("json")` as stages.

`subshell { }` runs a block in a child process, so its changes to variables, the
environment and the directory do not last. `trap("INT", fn)` registers a handler
between statements. Regular expressions are `regex('...')` or the `=~` operator
(`help regex`).

# THE HELP GROUPS

`help CATEGORY` shows one: `getting-started`, `language`, `shell-builtins`,
`input-and-output`, `text-and-strings`, `lists-and-records`, `pipelines-and-stages`,
`files-and-paths`, `data-formats`, `time-and-dates`, `terminal-and-ui`,
`system-and-processes`, `errors-and-debugging` and `modules-and-tools`.

# SEE ALSO

**dksh**(1), **dksh-scripting**(7), **dksh-config**(5), **dksh-terminal**(7),
`docs/language.md`, `docs/design.md` (which form to use when there are several).
