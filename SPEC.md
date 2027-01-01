# dksh — Specification

Status: **Draft v0.2**. Anything marked **OPEN** is an undecided question.
Resolve it here before writing code that depends on it.

---

## 1. Vision

A classic interactive Unix shell (pipelines, redirection, job control, tab
completion) with a scripting language that reads like C instead of `sh`.

You use it like bash at the prompt. You write scripts in it the way you'd
write a small C or JavaScript program: declared variables, real types,
braces, functions with named parameters, and errors that stop the script
instead of being silently ignored.

```
#!/usr/bin/dksh

const backupRoot = "/mnt/backup"

fn backup(src, dest = backupRoot) {
    if (!isDir(src)) {
        error("not a directory: ${src}")
    }
    mkdir -p $dest
    tar -czf "${dest}/${path.base(src)}.tar.gz" $src
}

var dirs = @(ls -d /etc /home/*)        # command output, one line per element
for (d in dirs) {
    backup(d)
}

if grep -q dakota /etc/passwd {         # a command as the condition
    print("user exists")
}

if (len(dirs) > 3) {                    # an expression as the condition
    print("backed up ${len(dirs)} directories")
}
```

### 1.1 Relationship to the rest of the system

- `/bin/sh` is dash and `/bin/bash` is bash. They run every existing script
  unchanged.
- dksh is a login shell and its own scripting language. dksh scripts start
  with `#!/usr/bin/dksh`.
- dksh never tries to run `sh` or bash syntax.

## 2. Goals and non-goals

### Goals (v1)

- A comfortable interactive shell: line editing, history, history search,
  tab completion, a programmable prompt, and job control.
- A scripting language with C-style control flow and expressions, real
  types, lexical scoping, and functions.
- No word splitting and no surprise glob expansion: a variable is always
  exactly one argument unless you explicitly splice an array.
- Errors are loud by default: a failed command stops a script unless the
  script checks for it.
- Error messages point at the file, line and column, with the source line
  shown.
- A single static binary written in pure Zig, with no libc and no runtime
  dependencies, so it works on dkrescue even when `/usr/lib` is damaged.

### Non-goals (v1)

These are explicitly out of scope. Adding any of them requires changing this
spec first.

- **POSIX `sh` or bash compatibility** of any kind.
- **Here-documents.** Multi-line strings and `<<<` cover the same need.
- **`eval`** of strings as code.
- **Aliases.** Functions do the same job.
- **Multiple inheritance, interfaces or mixins.** Classes have single
  inheritance only (see 5.9).
- **Regex backreferences and lookaround.** They rule out the linear-time
  engine (see 5.12).
- **NSS, locales and DNS.** Users and groups come straight from `/etc/passwd`
  and `/etc/group` (see 4.2).
- **A plugin or extension API.**
- **Windows.** It has no process groups and no `fork`.
- **Supporting other Unix-like systems today.** dksh is built and tested on
  Linux only. Because no libc is linked, the same binary runs on musl and glibc
  systems alike. FreeBSD, macOS and the like are not excluded by design, only
  not done yet: see `docs/PORTING.md`.

## 3. Stack

| Layer | Choice | Notes |
|---|---|---|
| Language | **Zig**, pure | Same pinned version as dkde. No C code in the repository. |
| libc | **None** | The binary talks to the kernel through Zig's standard library (see 4.2). |
| Dependencies | **The owner's Zig libraries only** | regex-zig, toml-zig, yaml-zig, xml-zig and kitty-zig: pure Zig, linked statically. No readline, no PCRE. The line editor is ours. |
| Linking | **Static**, always | The same binary runs on dkrescue and on any x86_64 Linux. |
| Build | `zig build` | Default target `x86_64-linux-none`; `aarch64-linux-none` should build too. |

## 4. Architecture

dksh is one binary built from these modules:

| Module | Job |
|---|---|
| `parser` | Recursive descent straight from source, with no separate lexer, because command mode and expression mode read text differently (see 5.1). Every node of the tree (`ast`) carries its source span for error messages. |
| `resolver` | Resolves names to lexical scopes before execution, so typos in variable names are caught early. |
| `interp` | Tree-walking interpreter for statements and expressions. |
| `exec` | Runs external commands: `fork`/`exec`, pipes, redirections, process groups. |
| `jobs` | Job control: process groups, terminal ownership, `SIGCHLD`, stopped jobs. |
| `value`, `gc` | Runtime values and their memory management (see 5.3). |
| `builtins`, `lib` | Built-in commands and the standard library functions. |
| `editor`, `repl` | Interactive line editor on raw termios, and the prompt loop. |
| `complete` | Tab completion. |
| `structured`, `stages`, `table` | `\|>` command sources, stages and tables. |

### 4.1 Running modes

| Invocation | Behaviour |
|---|---|
| `dksh` on a terminal | Interactive. |
| `dksh -l` or `argv[0]` starting with `-` | Interactive login shell (see 6.4). |
| `dksh script.dksh args...` | Runs the script. `args` is available as the `args` array. |
| `dksh -c 'source'` | Runs the string. When the string is one external program (redirections and `VAR=value` before it allowed; no second statement, `&&`, pipeline or `&`) and the shell has nothing left to do (no trap, background job, open pty, debugger or profile run), dksh replaces itself with the program, as `bash -c` does: the caller's process is the program, no wrapper stays. A program that cannot be found or run is still reported by dksh (127, 126). |
| `dksh -n script.dksh` | Parses and resolves only; reports errors without running anything. |
| `dksh -x ...` | Traces each command to standard error before it runs, with its file, line and function. |
| `dksh -i` | Interactive even when standard input is not a terminal. |
| `dksh -e` / `+e` | Failed commands stop the script (default) / do not. |
| `dksh --dump-ast ...` | Prints the syntax tree instead of running. |
| `dksh --tree ...` | Same, drawn as an ASCII tree. |
| `dksh --flowchart[=ascii\|svg\|edges] ...` | Draws the control flow of the top level and of each function, method and `test` block, with source line numbers; `--function=NAME` draws one. Nothing is run, and script text is escaped. |
| `dksh --test script.dksh` | Runs the script's `test` blocks (7.1). |
| `dksh --lsp` | Language server on standard input and output. It parses and resolves what the editor sends; it runs nothing and opens no files. |
| `dksh --debug script.dksh` | Runs the script under the debugger (4.1.1). |
| `dksh -v` / `--version`, `-h` / `--help` | Version and usage. |

#### 4.1.1 Debugger

`--debug` stops before the first statement; `debug.breakpoint()` stops at its line.
The commands are those gdb and lldb share: `b s n finish c bt frame p list
info locals shell help q`, with their long names; an empty line repeats the
last one.

- Input and output are `/dev/tty`, never the script's streams, and the terminal
  modes are put back afterwards.
- Without a terminal, `--debug` exits with status 2 and `debug.breakpoint()` does
  nothing.
- A forked child (`$( )`, a `|` step, `subshell`, `&`) never stops; it says so.
- Under `--debug`, an uncaught error stops for inspection after unwinding.
- When not debugging, the only cost is one test of a pointer per statement.

### 4.2 No libc

dksh never links a C library. Everything libc would normally provide comes
from Zig's standard library or from dksh's own code:

| Need | Provided by |
|---|---|
| System calls (`fork`, `execve`, `pipe`, `dup2`, `setpgid`, `waitpid`, signals) | `std.os.linux` / `std.posix` |
| Terminal control (`tcgetattr`, `tcsetpgrp`, window size) | termios ioctls through `std.posix` |
| `~user` expansion, `which`, prompt user name | parsing `/etc/passwd` and `/etc/group` directly |
| Host name | the `uname` system call |
| Local time (prompt, `time`) | parsing `/etc/localtime` (TZif) with `std.tz`; `TZ` overrides it |
| Globbing and `fnmatch` | dksh's own `glob` module |
| Number formatting | `std.fmt` (see 7.3) |

This is also why NSS (LDAP or network user databases) and locales are
non-goals: there's no libc to provide them. On dkrescue that costs nothing.

## 5. Language

### 5.1 Command mode and expression mode

A shell has to keep commands terse (`ls -la > out.txt`) while a programming
language needs operators like `>` and `<`. dksh solves this with two modes and
fixed rules for which one applies. There is no guessing.

**Expression mode** is used:

- inside the parentheses of `if (...)`, `while (...)` and `for (...)`
- after `=` in `var`, `const` and assignments, and after `return`
- inside `${...}` in a string
- inside the parentheses of a function call: `name(...)`
- inside `[...]` array literals and `{...}` map literals

**Command mode** is used everywhere else.

A statement is classified by how it starts:

| Statement starts with | It is |
|---|---|
| a keyword (`var`, `const`, `if`, `while`, `for`, `fn`, `class`, `enum`, `switch`, `return`, `yield`, `break`, `continue`, `defer`, `try`, `import`, `subshell`), `pub` before a declaration, a label before a loop, or `test "name" {` | that construct |
| a name declared in scope, followed by `=`, `+=`, `-=`, `*=`, `/=`, `%=`, `&=`, `\|=`, `^=`, `<<=`, `>>=`, `++` or `--` | an assignment |
| a name immediately followed by `(` with no space | a function call |
| anything else | a command |

Because scoping is lexical (5.4), the parser knows which names are declared,
so `x = 5` is an assignment when `x` is a variable and the error
"`x` is not declared; use `var x = 5`" when it isn't. It is never silently
run as a command named `x`.

`break` and `continue` belong to a loop of the same function; anywhere else
they are an error found before anything runs. After `&&` and `||` a command,
a call (`cmd || print("x")`), `break`, `continue` or `return` may stand; a
declaration, `if`, loop or assignment may not (E0116).

`|`, `||`, `&&`, `&`, `>`, `>>` and `<` are the shell's in command mode (pipe,
and/or lists, background, redirections) and operators in expression mode. `|>`
is the value pipe in both.

### 5.2 Grammar summary

The full grammar lives in `docs/grammar.ebnf` and is the source of truth.
In outline:

```
program     = { statement terminator } ;
terminator  = newline | ";" ;

statement   = varDecl | assignment | ifStmt | whileStmt | forStmt
            | fnDecl | classDecl | enumDecl | switch | returnStmt | yieldStmt
            | tryStmt | deferStmt | importStmt
            | "break" [ ":" name ] | "continue" [ ":" name ] | callStmt | commandList ;

varDecl     = ( "var" | "const" ) ( name | "[" name { "," name } "]" ) "=" expr ;
ifStmt      = "if" condition block { "else" "if" condition block } [ "else" block ] ;
whileStmt   = "while" condition block ;
condition   = "(" expr ")" | commandList ;       (* expression or command status *)
forStmt     = "for" "(" ( name "in" expr [ ".." expr ]
                        | [ varDecl ] ";" [ expr ] ";" [ expr ] ) ")" block ;
fnDecl      = "fn" name "(" [ params ] ")" block ;
params      = param { "," param } [ "," "..." name ] | "..." name ;
param       = name [ "=" expr ] ;
tryStmt     = "try" block { "catch" "(" name [ ":" type ] ")" block } [ "finally" block ] ;
enumDecl    = "enum" name "{" name { "," name } "}" ;
switch      = "switch" "(" expr ")" "{" { patterns "=>" ( block | expr ) } "}" ;
deferStmt   = "defer" ( block | statement ) ;

commandList = pipeline { ( "&&" | "||" ) pipeline } [ "&" ] ;
pipeline    = command { "|" command } ;
command     = { name "=" word } word { word | redirect } ;
redirect    = ( ">" | ">>" | "<" | "2>" | "2>>" | "&>" | "&>>" | "2>&1" | "<<<" ) word ;
```

### 5.3 Values and types

| Type | Literal | Notes |
|---|---|---|
| `null` | `null` | |
| `bool` | `true`, `false` | |
| `int` | `42`, `0x1f`, `0o755`, `1_000` | 64-bit signed. Overflow is an error, not wraparound. |
| `float` | `3.14`, `1e-3` | 64-bit. |
| `string` | `"…"`, `'…'`, `"""…"""` | Byte strings, expected to be UTF-8. Immutable. Counted in characters. |
| `array` | `[1, 2, 3]` | Ordered, growable. |
| `map` | `{"key": 1, name: 2}` | Insertion-ordered. Bare keys are strings. |
| `fn` | `fn(x) { … }` | First-class, closures capture by reference. |
| `regex` | `regex('^\d+$')` | A compiled regular expression (5.12). |
| sequence | from a producer | Lazy; read once (5.7). |
| `datetime` | from `time.now()`, `time.at`, `time.parse` | A moment or a date, with its offset (`docs/decisions/0002-date-time.md`). |
| enum value | `State.running` | One of the names of an `enum Name { a, b }`. |
| object | `Point(1, 2)` | An instance of a class (5.9). |

Positions and lengths of strings are in characters: Unicode code points, with
each byte of invalid UTF-8 counting as one and kept as it is. This holds for
`len`, indexing, slices, `substr`, regex match offsets, glob
`?` and `[...]`, and the columns in errors. `bytes.len` and `bytes.slice` count
bytes.

- There is no implicit conversion between types except into strings for
  interpolation and command arguments. `"5" + 1` is an error; use
  `int("5") + 1`.
- Arrays, maps and objects are reference values. Strings, numbers, booleans
  and `null` are plain values.
- Memory is managed by a conservative mark-and-sweep collector (`src/gc.zig`)
  behind the normal allocator interface, not by reference counting. This is
  invisible to scripts, and it also collects reference cycles.

### 5.4 Variables and scope

- `var` declares a mutable variable, `const` an immutable one. Both require
  an initial value.
- Scope is lexical and block-based: a variable declared inside `{ }` is gone
  after the closing brace.
- Shadowing an outer variable in an inner block is allowed and produces a
  warning with `dksh -n`.
- Shell variables are **not** environment variables. The environment is the
  `env` map: `env.PATH`, `env["HOME"]`. Assigning to `env.NAME` exports it
  to commands started afterwards; assigning `null` removes it.
  `NAME=value command` sets it for that command only.
- `var [a, b] = array` declares one name for each item; `_` skips one.
- In command mode, `$name` looks up a variable first, then `env`.

### 5.5 Strings and expansion

- `"double quotes"` interpolate: `"${expr}"` and the short form `"$name"`.
- `'single quotes'` are literal.
- `"""triple quotes"""` are multi-line and interpolate. The common leading
  indentation is removed.
- Escapes in double quotes: `\n \t \r \e \\ \" \$ \xHH` (two hex digits, 00 to 7F) `\0NNN` (`\0` and up to three octal digits, at most 0177; alone it is NUL) `\u{…}`, and a `\` at the
  end of a line joins it to the next.

**In command mode, the three rules that fix bash:**

1. **No word splitting.** `$file` is always exactly one argument, even if it
   contains spaces.
2. **Splicing is explicit.** `@list` expands an array into one argument per
   element. `$list` on an array is an error.
3. **Globs that match nothing are an error**, not a literal `*.txt` passed
   to the command. Quoted words are never globbed.

### 5.6 Commands, pipelines and capture

- Pipelines `|`, sequencing `;` and newline, `&&`, `||`, background `&`.
- Redirections as in 5.2. `<<< expr` sends a string as standard input.
- `$(command)` runs a command and evaluates to its standard output as a
  string, with one trailing newline removed.
- `@(command)` evaluates to an array of its output lines.
- In expression mode, `status(command)` runs a command and evaluates to its
  exit status as an `int` without raising an error.
- A command or `|` pipeline followed by `|>` is the source of a value chain: its
  output arrives item by item, as records when a description file applies and
  as lines otherwise. There a bare word is a command and a variable is `$name`.
  `$( )` around a chain evaluates to its value. Stages
  (`docs/PLAN-stages.md`; later additions: `drop`, `takeWhile`, `skipWhile`, `chunks`,
  `window`, `upsert`, `transpose`, `join`, `items`, `find`, `union`, `intersect`,
  `except`) follow `|>`, with `.field` for a field
  of the current item. A field that no record has is an error. See
  `docs/decisions/0003-structured-pipeline.md`.
- A program may follow `|>`. Records are given to it as the files they name:
  through the description's `json_in_args` when it has them, else as arguments
  after `--`, in several runs when long. All records are checked before
  anything runs, `"total": true` rows are left out, and `cp`, `mv`, `ln` and
  `install` need `-t`. Other items arrive as lines on standard input. With no
  items the program is not run. At the end of a statement its output is left
  alone; elsewhere it becomes items.
- At the prompt, a described program that is a whole statement shows a table
  when standard input and output are terminals. Everything else, an option not
  known to suit a table included, gives the program's own output, decided before
  it runs. `DKSH_TABLES=off` turns this off. `DKSH_DESCRIPTIONS=off` turns off every
  description: `|>` then gets each program's own text as well (records do not depend on `DKSH_TABLES`).

### 5.7 Functions

```
fn greet(name, greeting = "Hello") {
    return "${greeting}, ${name}!"
}

var msg = greet("Dakota")                 # called as an expression

fn shout(name) {
    print(greet(name))
}
shout Dakota | tr a-z A-Z                 # called as a command
```

- Parameters can have defaults. Calling with too few or too many arguments
  is an error.
- Called **as an expression**, a function returns the value of `return`
  (`null` if none).
- Called **as a command**, every argument arrives as a string, its output is
  whatever it prints, and its exit status is 0 unless it raises an error.
  This is what lets functions sit in pipelines.
- Functions are closures and can be stored in variables, arrays and maps.
- A function containing `yield` is a **producer**: calling it returns a lazy
  sequence, read once by `for` or `list.collect()`; `map` and `filter` on a sequence
  stay lazy. Leaving the loop early stops the producer and runs its `finally`
  blocks. It may only `return` without a value, and cannot be run as a command.
  See `docs/decisions/0001-producers.md`.
- A last parameter written `...name` collects the remaining arguments into
  an array.
- An arrow is a short anonymous function that returns one expression:
  `x => x * 2`, `(a, b) => a + b`; or has a `{ }` block as its body:
  `sig => { print("signal") }`. After `=>` a `{` is a map when it is empty or starts
  with a key and a colon, and a block otherwise; a block gives a value with
  `return`.
- `command NAME ...` runs the built-in or program NAME, skipping functions, so
  a function can wrap a command of the same name.

### 5.8 Errors

- In a script, a command that exits non-zero **raises an error**, which stops
  the script unless it's caught.
- Except, as in any sane shell:
  - the command is the condition of `if` or `while`
  - it's on the left of `&&` or `||`
  - it's wrapped in `status(...)` or `capture(...)`
- In those places a function or sourced file run as a command ends at its first
  failing command, with that status. `defer` and `finally` run. Only command
  failures, which include a command not found: `error()` and mistakes still stop
  the script.
- A pipeline fails if any command in it fails, not just the last one.
- `try { … } catch (e) { … } finally { … }` catches errors; `finally` runs
  however the body ends, and either clause may be left out (not both).
- `e` is an object of class `Error` (`message`, `file`, `line`, `column`,
  `stack`: the active calls, innermost first), `CommandError` (also `status`,
  `argv`), `FileError` (also `path`), `LockError` (a `FileError`) or a script's subclass of `Error`.
- `catch (e: Type)` takes that class and its subclasses; several may follow one
  another and the first match wins. `catch (e)` takes all and comes last.
- An uncaught failed command ends the script with that command's status; other
  uncaught errors end it with 1.
- `error("message")` raises an error from script code; `error(obj)` raises an
  object of a class that extends `Error`.
- `defer` runs a statement or block when its block is left, last first.
- At the interactive prompt, errors are reported and the prompt returns. The
  shell never exits because a command failed.

Error output always shows where the problem is:

```
error: command failed with status 2: ls /nope
 --> backup.dksh:2:5
  |
2 |     ls $dir
  |     ^^^^^^^
  in backup()   called at backup.dksh:4   backup("/nope")
```

A failed command is shown expanded. Diagnostics are colored only on a
terminal, never with a non-empty `NO_COLOR` or `TERM=dumb`, and never carry
raw control characters.

Common mistakes have a stable code, shown as `error[E0004]:` and available to a
script as `e.errorCode` (`null` otherwise). A `help:` line follows when the fix
is likely to be right, and `more: dksh --explain CODE` points to the cause, a
failing example and the fixed one. A code is never given a second meaning.
Codes from E0101 are habits from other shells; the ones that do not stop a
script are warnings.

### 5.9 Classes (optional)

Classes are part of the language but entirely opt-in: a script that never
uses `class` pays nothing for it.

```
class Mount {
    var device = ""
    var point = ""

    fn init(device, point) {
        self.device = device
        self.point = point
    }

    fn isMounted() {
        return status(mountpoint -q $self.point) == 0
    }

    fn mount() {
        if (!self.isMounted()) {
            mount $self.device $self.point
        }
    }
}

var usb = Mount("/dev/sdb1", "/mnt/usb")
usb.mount()
```

- A class has fields (declared with `var` and a default value) and methods
  (`fn`). `self` refers to the instance inside methods.
- Calling the class name constructs an instance and runs `init` with the
  arguments, if `init` exists.
- Fields not declared in the class can't be added later; assigning to an
  undeclared field is an error.
- Objects are reference values, compared by identity.
- `str(obj)` calls `obj.toString()` if the class defines it.

**Inheritance** is single, which is enough to share setup and checks
between related types without the complications of multiple inheritance:

```
class UsbMount extends Mount {
    var label = ""

    fn init(device, point, label) {
        super.init(device, point)
        self.label = label
    }

    fn mount() {
        print("mounting ${self.label}")
        super.mount()
    }
}
```

- `extends` names one parent class. The child has all the parent's fields
  and methods, and can add its own.
- A method with the same name as a parent method overrides it.
  `super.name(...)` calls the parent's version.
- A child that defines `init` must call `super.init(...)` if the parent has
  one; leaving it out is an error caught by the resolver.
- Redeclaring a parent's field in the child is an error.
- `isInstance(obj, Class)` is true for the class and every class that
  extends it.

### 5.10 Modules

```
import "lib/disks" as disks
disks.listDevices()
```

- `import` runs a file once and binds its `pub` declarations under the given
  name. `pub` marks a top-level `const`, `fn`, `class` or `enum`; nothing else
  is visible, and a module cannot be changed from outside.
- `x` is looked for as the file `x`, `x.dksh`, then `x/main.dksh`.
- Relative paths resolve from the importing file's directory. Bare names
  search `$XDG_DATA_HOME/dksh/lib`, `/usr/local/share/dksh/lib` and
  `/usr/share/dksh/lib`.

### 5.11 Operators

From highest to lowest precedence:

| Operators | Associativity |
|---|---|
| `()` call, `[]` index and slice, `.` member | left |
| `!`, `~`, unary `-` | right |
| `*`, `/`, `%` | left |
| `+`, `-` | left |
| `<<`, `>>` | left |
| `&`, `^`, `\|`, `orelse` | left |
| `<`, `<=`, `>`, `>=` | left |
| `==`, `!=`, `=~`, `!~` | left |
| `&&` | left |
| `\|\|` | left |
| `? :` | right |

- `+` concatenates strings and arrays, and adds numbers.
- `/` on two ints is integer division; dividing by zero is an error.
- `=~` matches a string against a regex: `line =~ '^\s*#'`. The right side
  may be a `regex` value or a string, which is compiled once and cached.
  `!~` is its negation. Both sit with `==` and `!=` in the precedence table.
- `&&` and `||` short-circuit, and mean the same thing as they do between
  commands: "only if this succeeded" and "only if this failed".
- `in` tests membership: `"x" in list`, `"key" in map`.
- `&`, `|`, `^`, `~`, `<<`, `>>` work on ints and bind tighter than comparison,
  as in Zig, where `&`, `^`, `|` and `orelse` are one level: `4 | 1 & 3` is
  `(4 | 1) & 3`. A shift count is 0 to 63.
- `a orelse b` is `a` unless it is `null`; `b` is evaluated only then.
- `switch` is a statement or a value, with no fall-through. Patterns are values,
  number ranges and, for enums, `.name`. An enum switch covers every member or
  has `else`; `dksh -n` checks that where it knows the enum, and the switch
  checks it when it runs. Other switches need `else`.
- Loops may be labelled (`name: for`) for `break :name` and `continue :name`.

### 5.12 Regular expressions

dksh uses regex-zig (the Rust `regex` syntax, linear-time engines only).
Each search is **guaranteed linear time** in the length of the input; a pattern
too large for that is refused. A byte that is not valid UTF-8 matches as
U+FFFD.

**Syntax** (single-quoted strings are literal, so backslashes don't need
doubling):

| Feature | Syntax |
|---|---|
| Literals and escapes | `a`, `\.`, `\n`, `\t`, `\x41`, `\u{263A}` |
| Any character | `.` (not newline unless the `s` flag is set) |
| Classes | `[abc]`, `[^a-z]`, `\d \D \w \W \s \S`, POSIX `[[:alpha:]]` etc. |
| Anchors | `^ $` (line-based with the `m` flag), `\A \z`, `\b \B` |
| Quantifiers | `* + ? {n} {n,} {n,m}`, lazy forms `*? +? ?? {n,m}?` |
| Groups | `( )` capturing, `(?: )` non-capturing, `(?<name> )` named |
| Alternation | `a\|b` |
| Flags | `i` case-insensitive, `m` multi-line, `s` dot matches newline, `x` extended (whitespace and `#` comments ignored) |

Matching works on UTF-8: `.` and classes match whole code points, and
`\w`/`\d` are ASCII unless the `u` flag selects Unicode properties.

With `u`, `\w`, `\d`, `\s` and `\b` follow Unicode, `i` uses Unicode case
folding, and `\p{…}`/`\P{…}` match general categories (`\p{L}`, `\p{Lu}`)
and scripts (`\p{Greek}`).

The Unicode tables are part of regex-zig.

**Not supported** (see non-goals): backreferences (`\1`) and lookaround
(`(?=…)`, `(?<=…)`). Patterns that use them are rejected when compiled, with
an error pointing at the offending part of the pattern.

**API:**

```
const kv = regex('^(?<key>\w+)\s*=\s*(?<value>.*)$', "m")

for (line in text.split(file.read("/etc/dksh/settings"), "\n")) {
    var m = kv.match(line)
    if (m != null) {
        print("${m.key} -> ${m.value}")
    }
}

if (env.HOME =~ '^/root') { print("running as root") }
```

| Method | Returns |
|---|---|
| `regex(pattern, flags = "")` | a compiled `regex`; an invalid pattern is an error |
| `re.test(s)` | `bool` |
| `re.match(s)` | `null`, or a map: `0` is the whole match, `1`… are groups, named groups by name, plus `start` and `end` |
| `re.matchAll(s)` | an array of match maps |
| `re.replace(s, replacement, count = null)` | a string. `$1`, `${name}` in `replacement` refer to groups; a function receives the match map. No count means all; `count = 0` means none; negative is an error. |
| `re.split(s, limit = null)` | an array of strings; `limit`, 1 or more, is the most pieces |


## 6. Interactive shell

### 6.1 Line editor

- Emacs-style keys by default (Ctrl-A, Ctrl-E, Ctrl-W, Alt-B, Alt-F, …).
- Multi-line editing: an unclosed brace, quote or parenthesis continues on
  the next line.
- History stored in `$XDG_STATE_HOME/dksh/history`, shared between sessions
  by appending each command as it's run.
- Ctrl-R lists the matching history under the prompt, newest first and each
  command once. Every word typed must match, in any order; whole words rank
  before scattered letters, and a lower-case word matches either case. Enter
  runs the line, Tab puts it there to edit, Escape or Ctrl-G cancels. Ctrl-D,
  Ctrl-S and Ctrl-O keep only this folder, this session, or what succeeded.
- Up/Down with a partly typed line search history by prefix.
- A paste is text, not typing. The editor asks the terminal to mark a paste (bracketed paste, `ESC [ ? 2004 h`)
  while it reads a line, and turns that off while a command runs and when dksh ends. What was pasted goes into the
  line as it is: a newline is a newline of the line (it does not run it, Enter does), a Tab is a Tab, and other
  control characters are dropped. Ctrl-C, or one second without input, ends a paste that has no end mark.
- Without the marks (a terminal that does not send them, or text fed as typing) a paste is typing. When a line is
  accepted, input that has already arrived is taken from the terminal (waiting 10 ms for the first of it, then until
  100 ms of silence, at most 1 MiB), kept, and read by the editor as the next lines when the command ends: a program
  that reads the terminal (sudo, ssh) never gets the lines pasted after its command.
- Alt-W copies the line to the kill ring and to the terminal's clipboard (OSC 52, at most 100 KB). The kill ring
  (Ctrl-K, Ctrl-U, Ctrl-W, Alt-D, Alt-Backspace, Alt-W; Ctrl-Y inserts it) lasts for the session.

### 6.2 Completion

- Command position: builtins, functions, and executables in `PATH`.
- Argument position: files and directories, quoted correctly when they
  contain spaces.
- After `$` or inside `${`: variable names.
- After `.` on an object or map: field and method names, where known.
- A function `complete_<command>` supplies the completions for that command's
  arguments, and comes first.
- `mount`, `umount`, `systemctl`, `kill`, `ssh` and `git` complete their own
  arguments. Other programs' options and subcommands come from `--help`, run
  only for compiled programs in root-owned system folders
  (`DKSH_COMPLETE_HELP=off` disables).
- A second Tab opens a list moved through with Tab and the arrows.
- Up and Down offer each history command once, where it was run last.

### 6.3 Prompt

The prompt is whatever the `prompt` function returns, so it can show
anything a script can compute:

```
fn prompt() {
    return "${env.USER}@${sys.hostName()} ${path.short(cwd())} > "
}
```

If no `prompt` function is defined, the default is `user@host dir > `,
with `#` instead of `>` for root.

### 6.4 Startup files

| File | Read by |
|---|---|
| `/etc/dksh/profile.dksh` | login shells |
| `$XDG_CONFIG_HOME/dksh/profile.dksh` | login shells |
| `/etc/dksh/dkshrc.dksh` | interactive shells |
| `$XDG_CONFIG_HOME/dksh/dkshrc.dksh` | interactive shells |

Scripts read none of these.

**dksh has its own login profile.** `/etc/profile` is `sh` syntax and dksh
never reads it. Systems that use dksh as a login shell ship
`/etc/dksh/profile.dksh` with the equivalent settings (`PATH`, `umask`,
locale-independent defaults). dksh installs a default one from
`data/profile.dksh`, and dkrescue's build installs its own.

### 6.5 Job control

- Every pipeline runs in its own process group. The foreground job owns the
  terminal (`tcsetpgrp`).
- Ctrl-C ends the command typed at the prompt, loops and functions included,
  not the shell. `defer` and `finally` run; `catch` does not take it; `$?` is
  130. A script's `trap("INT", ...)` takes it instead. Ctrl-Z stops the
  foreground job; a loop around it goes on to its next step.
- `jobs`, `fg [%n]`, `bg [%n]`, `wait [%n]`, `disown [%n]` and `kill %n`.
- When a background job finishes, the shell reports it before the next
  prompt.
- In scripts job control is off: Ctrl-C ends the script, and `&` just runs
  in the background.

## 7. Built-ins and standard library

### 7.1 Built-in commands

These run inside the shell process, because they change its state:

`cd`, `exit`, `set` (only `-e`, `+e`, `-x`, `+x`), `source`, `jobs`, `fg`, `bg`, `wait`, `disown`, `kill`, `exec`,
`history`, `which [-a]` (shows whether a name is a function, builtin or file, and where),
`command` (`command NAME ...` skips functions; `-v` and `-V` say what NAME is),
`umask`, `ulimit`, `edit` and `help`.

`source FILE` (or `. FILE`) runs a file in the global scope. In a program that
uses it, an undeclared name or assignment after a `source`, or inside a
function, is left to be reported when it runs.

Before `|>`, `jobs`, `history` and `which` give records: `id`, `pid`, `state`,
`status`, `command`; `index`, `command`, `time`, `dir`, `status`; and `name`,
`kind`, `path`. The history file keeps each command's time, folder and exit
status; lines written by an older dksh load without them. Each line is appended
with one write, and a new file is readable only by its owner.

`edit [FILE...]` runs `$VISUAL`, else `$EDITOR` (split on spaces, no other
expansion), else Microsoft Edit found as `msedit` or `edit` on `PATH`; a link to
`run-mailcap` is skipped. It runs as an ordinary program, so job control,
redirection and the exit status are the editor's.

`history [WORD...]` prints the history, or the lines holding every word.

`help [--text] [NAME...]` shows the documentation embedded in the binary:
every builtin, function, method and language topic, each with an example. On a
terminal with Kitty graphics, `help` and `help NAME` open a full screen with the
topics beside the text (`src/help.dksh`). The text is colored with the colors of
the prompt (`NO_COLOR`, `TERM=dumb` and `--no-color` turn that off), a page longer
than its window scrolls with the keys of `less`, and `/` and `?` search it.
Otherwise, and with `--text` or when output is not a terminal, they print it
(in color only to a terminal).
`help` lists them, `help GROUP` a group, and `help --json` gives one JSON object
per entry. For a program it points to `man`. Tests fail when something callable
has no entry or an example does not print what its entry says.

`docs/source/*.md` is the source of these entries, one file per category of the
topic list, in the format `tools/mkhelp.py` describes. That script writes them
into `src/helpdata.zig`, which is committed, so building dksh needs no Python;
`tests/manpages.py` fails when the two differ. The same script writes
`docs/manpages/dksh-reference.md`, the manual page dksh-reference(7). A change to what `help` says is
made in `docs/source`, never in the generated lines. The categories and the
error explanations are still written in `src/helpdata.zig`. Generating the
guides' tables from the same files is planned (`docs/PLAN-docs-source.md`).
Every function, method and stage entry has a `Returns` section
(`tests/help_layout.py`).

`test "name" { }` at the top level of a file is skipped in a normal run.
`dksh --test file` makes the file's functions, classes, enums, imports and
variables, skips its other statements, runs the blocks in order and exits 1 if
any raised or called `exit`; a test that calls `testing.skip(reason)` is
skipped, which is not a failure. `--filter=TEXT` runs the tests whose name holds
the text, `--times` and `--memory` add the time and the change in live memory
to each line, `--gc-stress=N` collects garbage every N allocations while the
tests run, and `--json` prints the results as one JSON document. `assert(cond,
message)` raises when `cond` is false. `test` followed by anything else remains the program `test`.

A slice `x[a..b]`, `x[a..]` or `x[..b]` copies part of an array or string. The
end is not included, negative bounds count from the end, and a bound outside
the value is an error. `x[a..][0..n]` takes `n` items from `a`. `for (i in
a..b)` counts from `a` up to, not including, `b`.

### 7.2 Standard library

Functions callable from expressions. Names are `camelCase`. A function belongs
in the library only if no command can do it, if it works on dksh values, or if
it is a cheap test or small read used all the time.

Global:

| Area | Functions |
|---|---|
| Output and input | `print(...)`, `printErr(...)`, `write(...)`, `input(prompt = "")`, `file.lines(path = "-")`, `readStdin()` |
| Types | `type(v)`, `int(v, base = none)`, `float(v)`, `str(v)`, `bool(v)`, `isInstance(v, Class)` |
| Collections | `len(v)`, `list.push(arr, v)`, `list.pop(arr)`, `list.insert(arr, i, v)`, `list.remove(arr or map, i or key)`, `list.repeat(v, n)`, `list.range(start, end, step = 1)`, `list.indexOf(v, x)`, `list.contains(v, x)`, `list.sum(arr)`, `list.any(arr, f)`, `list.find(arr, f)`, `list.merge(map, ...)`, `list.sort(arr, ...)`, `list.reverse(arr)`, `list.unique(arr, ...)`, `list.flatten(arr, ...)`, `list.zip(arr, other)`, `list.chunk(arr, n)`, `list.keys(map)`, `list.values(map)`, `map(arr, fn)`, `list.collect(seq)`; `where(arr, f)`, `sortBy(arr, ...)`, `groupBy`, `uniq` and the other item stages also work as functions with the list first (the stage `|>` form is the same call), `list.shuffle(items)`, `list.sample(items, n)` |
| Strings | `text.slice(s, start, length)`, `text.repeat(s, n)`, `text.dos2unix(s)`, `text.unix2dos(s)`, `text.cut(s, sep)`, `text.contains(s, part)`, `text.indexOf(s, part)`, `text.count(s, part)`, `text.padLeft(s, width, fill)`, `text.title(s)`, `text.reverse(s)`, `text.lines(s)`, `text.trimStart(s, chars)`, `text.trimEnd(s, chars)`, `text.trimPrefix(s, p)`, `text.trimSuffix(s, p)`, `text.fit(s, columns, options)`, `text.encode(s, encoding)`, `text.decode(bytes, encoding)`, `text.regexEscape(s)`, `text.ord(s)`, `text.chr(n)`, `text.chars(s)`, `text.split(s, sep)`, `text.join(arr, sep)`, `text.trim(s)`, `text.startsWith(s, p)`, `text.endsWith(s, p)`, `text.replace(s, old, new)`, `text.upper(s)`, `text.lower(s)`, `text.shellQuote(s)`, `regex(pattern, flags)` (5.12), `text.width(s)`, `text.toAscii(s, options)`, `text.fromAscii(s, options)`, `text.isAscii(s)`, `text.isUtf8(s)`, `text.nonAscii(s)`, `text.padRight(s, width, fill)`, `text.center(s, width, fill)` |
| Files | `exists(p)`, `isFile(p)`, `isDir(p)`, `isLink(p)`, `path.type(p)`, `file.read(p)`, `file.readAt(p, offset, length)`, `file.lock(p, fn, {timeout, shared})`, `file.write(p, s)`, `file.append(p, s)`, `file.mkdir(p)`, `file.copy(src, dst)`, `file.move(src, dst)`, `file.remove(p)`, `file.list(dir)`, `glob(pattern)`, `cwd()`, `file.walk(dir, {type, depth, hidden})`, `file.chmod(p, mode)`, `file.chown(p, uid, gid)`, `file.symlink(target, link)`, `file.readLink(p)`, `file.touch(p, time = null)` |
| Numbers and bytes | `math.gcd(a, b)`, `math.divmod(a, b)` (as `/` and `%`), `math.trunc(x)`, `math.isNaN(x)`, `bytes.u8(s, at)`, `bytes.u16(s, at, {big})`, `bytes.u32(s, at, {big})`, `bytes.u64(s, at, {big})`, `bytes.random(n)`, `sys.uuid()` |
| Control | `assert(cond, message = null)`, `debug.breakpoint()`, `exit(status = 0)`, `error(message or Error)`, `trap(sig, fn)`, `kill(pid, sig = "TERM")`, `sleep(seconds)`, `flow.retry(times, fn, options = {})`, `flow.waitFor(fn, seconds, interval = 0.5)`, `flow.timeout(seconds, fn)`, `debug.pipeStatus()`, `status(cmd)`, `capture(cmd)` |

The classes `Error`, `CommandError`, `FileError` and `LockError` (a `FileError` that `file.lock` raises) are global too (5.8).

#### 7.2.00 Checking the startup files

`dksh config check [--fix]` looks at the files a new interactive shell loads, in its order (the system's and
the user's `profile.dksh`, `config.toml`, the system's and the user's `dkshrc.dksh`, then the `*.dksh` files of
`profile.d` and `dkshrc.d` beside them, reported as not read by dksh itself), and runs none of them. A file that
is not there is not a problem. For each file it reports a parse error, the errors and warnings of `dksh -n`, a
`config.toml` that `dksh config` would refuse, and a file that is writable by everybody or owned by a user other
than the caller or root. The status is 1 when a file has an error, else 0. `--fix` applies only what is
mechanical: it renames moved functions as `dksh fmt --migrate` does, after saving the old content to `NAME.bak`
(and it does not overwrite a `.bak` that exists), and removes the world-write permission of a file the caller owns.
See docs/decisions/0010-config-check.md.

#### 7.2.0 Versions

`sys.version()` gives `{major, minor, patch, pre, text}` for the running dksh (`pre` is `null` for a release).
`sys.requires(v)` raises an `Error` when the running dksh is older than `v` and does nothing otherwise. A
version is `MAJOR.MINOR.PATCH` with an optional `-pre.release`; anything else is an error. Order is that of
semantic versioning (2.0.0): compare the three numbers, a pre-release is older than its release, and
pre-release parts are compared one by one, numbers as numbers and before words. A build made after a release and
before the next carries the next version's number (docs/decisions/0009-version.md).

#### 7.2.1 Programs on a pseudo-terminal

`pty.spawn(argv, {cwd, env, clearEnv, rows, cols, controlling})` starts the program `argv` (a list of
strings, run as given, no shell) on a new pseudo-terminal, in a session of its own, and gives a `Pty`
handle (`id`, `pid`). `env` adds variables (a `null` value removes one) and `clearEnv` starts empty.
With `controlling: false` the pty is not made the program's controlling terminal. At most 16 ptys are
open; a 17th `pty.spawn` raises an `Error`. `pty.read` gives `""` when its time ran out and `null`
once the program has hung up and all was read; its bytes are not decoded. `pty.wait` gives the exit
status (128 plus the signal after a signal) and keeps it after the child was collected, also by a
prompt's reaping. `pty.close` sends `HUP` to the process group, closes the master, waits 0.5 s, then
kills the group; closing twice does nothing, and every open pty is closed when the script ends. The
master is never inherited by another program. Waits are ended by Ctrl-C, a trapped signal and a time
limit, as `sleep` is.

Groups. A group is looked up like a built-in name, so a variable of the same
name hides it (`-n` warns).

| Group | Functions |
|---|---|
| `path` | `base`, `dir`, `short`, `join`, `type`, `ext`, `stem`, `abs`, `clean`, `relative`, `expand`, `stat` |
| `json`, `toml`, `yaml`, `xml`, `ziggy` | `parse`, `stringify`, `load`, `save` |
| `envfile`, `ini` | `parse`, `stringify`, `load`, `save`: strings only; `save` keeps the comments and order of an existing file and does not overwrite one that does not parse |
| `table` | `parse` (reads only) |
| `csv`, `tsv` | `parse`, `stringify`, `load`, `save`: the reader and writer of `from("csv")` and `to("csv")` |
| `zsv` | `parse`, `stringify`, `load`, `save`, `schema`: format version 0 |
| `time` | `now`, `at`, `parse`, `format`, `measure`, `duration`, `since`, `formatDuration`, `when`, `fromFiletime`, `toFiletime`, `fromDos`, `toDos`, `monotonic`, `add`, `truncate` |
| `log` | `debug`, `info`, `warn`, `error`, `fatal`, `setup`, `level` |
| `pty` | `spawn`, `read`, `write`, `resize`, `wait`, `kill`, `close`, `ready`: a program on a pseudo-terminal, as bytes; `spawn` gives a `Pty` handle (7.2.1) |
| `hash` | `sha256`, `sha256File`, `sha1`, `sha1File`, `sha512`, `sha512File`, `md5`, `md5File`, `crc32`, `crc32File`, `hmac` |
| `ffi` | `open`, `fn`, `alloc`, `free`, `read`, `write`, `errno`, `close` (C libraries, through the helper `dksh-ffi`) |
| `std` | every other group by name (`std.path.join`): the way back to a group a script hid |
| `base64` | `encode`, `decode` |
| `url` | `encode`, `decode` |
| `gfx` | `buffer`, `free`, `size`, `clear`, `pixel`, `get`, `line`, `rect`, `mesh`, `loadObj`, `freeMesh`, `render`, `checksum`, `bytes`, `text`, `blocks`, `show` |
| `math` | `min`, `max`, `abs`, `floor`, `ceil`, `round`, `random`, `hex`, `oct`, `bin`, `seed`, `sum`, `sqrt`, `pow`, `hypot`, `sin`, `cos`, `tan`, `asin`, `acos`, `atan`, `atan2`, `exp`, `log`, `log2`, `log10`, `sign`, `clamp`, `avg`, `median`, `stddev`; constants `pi`, `e`, `tau` |
| `complete` | `kind(kind, word = "")`: what a kind of argument stands for (`file`, `dir`, `user`, `group`, `host`, `signal`, `job`, `pid`, `env`, `device`, `mountpoint`, `filesystem`, `unit`, `branch`, `iface`, `none`) that starts with `word`, for a `complete_NAME` function |
| `sys` | `hostName`, `pid`, `user`, `uid`, `isRoot`, `scriptDir`, `ppid`, `os`, `platform`, `exe`, `which`, `arch`, `kernel`, `version`, `requires`, `cpuCount`, `memory`, `uptime`, `loadavg`, `mounts`, `users`, `groups`, `services` |
| `cli` | `parse` |
| `testing` | `passed`, `failed`, `section`, `eq`, `ne`, `throws`, `approx`, `matches`, `skip`, `tempDir`, `tempFile`, `env`, `snapshot`, `bench`, `gc`, `noLeak`, `gcStress` |
| `bytes` | `len`, `slice`, `get`, `toInts`, `fromInts`, `hex`, `fromHex`, `pack`, `unpack`, `formatSize` |
| `term` | `isTerminal`, `level`, `size`, `write`, `style`, `moveTo`, `bind`, `unbind`, `bindings`, `clear`, `cursor`, `screen`, `readKey`, `mouse`, `hasGraphics`, `image`, `placeImage`, `deleteImage`, `deleteImages`, `placeholder`, `addFrame`, `animate`, `composeFrames`, `readPassword`, `expandPrompt` |
| `ui` | `box`, `label`, `text`, `list`, `status`, `progress`, `menu`, `confirm`, `input`, `view`, `drawBox`, `drawLabel`, `drawText`, `drawList`, `drawStatus`, `drawProgress`, `plain`, `wrap`, `textLevel`, `active`, `caps`, `level`, `split`, `center`, `margin`, `canvas`, `layer`, `dropLayer`, `clearLayer`, `put`, `fill`, `frame`, `sprite`, `putSprite`, `flush`, `redraw`, `fit`, `lines`, `stats`, `run`, `hit`, `rowAt`, `clicks`, `drag`, `animation`, `advance`, `frameOf`, `spinner` |

The `datetime` type is described in `docs/decisions/0002-date-time.md`, the XML
mapping in `docs/decisions/0004-xml.md`. TOML, YAML and XML are read and written
with toml-zig, yaml-zig and xml-zig.

The `sys` facts (`os`, `memory`, `mounts`, ...), `path.stat`, `path.abs` and
`path.expand` read the running system and are the only functions of this group
that are Linux-specific; they are in `src/sysinfo.zig`. `envfile`, `ini`,
`table`, `path.ext` and `path.stem` work on text and are not.

The terminal functions are described in `docs/manpages/dksh-terminal.md`. They
keep these promises:

- `term.screen` restores the terminal however its function ends, including
  Ctrl-C, the signals that would end the process, and suspension.
- Without a terminal nothing is written to one.
- Strings drawn by widgets cannot send escape sequences.
- The mouse is reported only after `term.mouse` asked for it, only inside a
  screen, and is turned off again when the screen ends however it ends (and
  while a line is read, and for `TERM=dumb` and the Linux console it is not
  asked for at all). A report cut short or garbled is dropped: it is never
  typed. Without the request `term.readKey` gives strings only.
- `term.readBytes` gives the bytes typed, undecoded; `term.writeRaw` writes bytes unchanged and
  is unsafe for untrusted text. Both are one `read` or `write` with no buffer of dksh's, so
  `print`, `term.write`, the `term` drawing calls and `term.writeRaw` arrive in the order called.
- `term.bind(key, as)` makes a key of the line editor do the work of another (`"none"`: nothing); `term.unbind(key)` undoes it, `term.bindings()` lists them. A `[keys]` table of `config.toml` does the same at start. Enter, Ctrl-C, Ctrl-D, Ctrl-Z and Ctrl-J cannot be bound.
- `term.hasGraphics` waits at most a second and keeps keys typed meanwhile.
- A graphics command the terminal refuses is an error (unless `check: false`).
- dksh never has the terminal delete a file a script named: the temporary
  files and shared memory objects it deletes are made by dksh.
- Nothing dksh ships needs a graphics feature Ghostty lacks
  (`tests/ghostty.py`).
- `DKSH_COLORS` can only choose SGR parameters; `NO_COLOR` overrides it.
- Cursor, screen, color and key sequences follow the terminfo entry for `TERM`,
  read by dksh itself; without one the xterm sequences are used. `TERM` names a
  file, never a path, and a broken entry is ignored.
- `DKSH_TERM_LEVEL` can only lower what dksh does with the terminal.

### 7.3 Number formatting

- **Interpolation and `str()`** print floats as the **shortest string that
  reads back as the same value** (`0.1` prints as `0.1`, not
  `0.1000000000000000055`). Integers print in decimal. A float with no
  fractional part keeps a `.0` (`3.0`), so the type stays visible.
- **`${value:spec}` takes printf's codes**, in strings and command words:
  - flags `-`, `+`, space, `#`, `0`; width (terminal columns) and precision,
    each at most 1000, no `*`
  - types `d i u o x X b f F e E g G a A c s`, optional when the value's type
    settles it
  - a spec that does not fit the value is an error: at check time for a
    literal, else when it runs
  - `printf` and `sprintf` are not functions; `printf` the program is a
    program like any other

## 8. Shared conventions

- Code conventions and the documentation standard are the same as dkde's
  (sections 6.4 and 6.5 of the dkde spec): `zig fmt`, Zig's official naming,
  `//!` module comments, `///` on every public declaration, comments that
  explain *why*.
- `docs/grammar.ebnf` is the source of truth for syntax. A change to the
  parser that isn't reflected there is a bug.
- `docs/language.md` is the user-facing language guide and is updated in
  the same change as any language feature.

## 9. Repository layout

```
build.zig, build.zig.zon
README.md, SPEC.md, CHANGELOG.md, LICENSE
data/               default startup files, installed to share/dksh
docs/               README.md, shell.md, language.md, advanced-scripting.md, grammar.ebnf, dksh.1, ROADMAP.md, plans,
                    decisions/, manpages/, source/ (what `help` says)
editors/            editor support
examples/           small scripts
src/                one flat directory of .zig files, and help.dksh
tests/
  spec/             golden tests: name.dksh with name.out / name.err / name.status
  interactive/      line editor, debugger and terminal tests run through a pty
  *.py, *.sh        help examples, documents, hints, flowcharts, language
                    server, parser fuzzer, command-line options
tools/              generator for the character width table
```

## 10. Testing

- **Golden tests** (`tests/spec/`): each `.dksh` file runs with its expected
  stdout, stderr and exit status checked byte for byte. Every language
  feature and every error message has at least one.
- **Interactive tests** run the shell under a pseudo-terminal and drive it
  with keystrokes: line editing, completion, Ctrl-C, Ctrl-Z, `fg`, and the
  terminal functions against a small fake terminal.
- **Unit tests** for the lexer, parser and value types.
- **Parser fuzzing** (`tests/fuzz_parser.py`): the parser must never crash or
  hang, whatever the input.
- **Document tests** (`tests/docs.py`): the dksh blocks in the documents are
  checked and run, and the grammar is tried production by production.
- `dksh -n` is run over every golden test to make sure parse-only mode
  agrees with execution.
- **Language server tests** (`tests/lsp.py`) speak the protocol to the
  binary, with damaged messages, hostile documents and random edits.
- Nesting depth and chain length are limited by the parser, so that no input
  can overflow the stack of a later pass.

## 11. Milestones

Each milestone is merged only when all its acceptance criteria pass.

### S0 — Commands
- Lexer and parser for command mode. Simple commands, pipelines,
  redirections, `&&`, `||`, `;`, `&`. `-c` and script files.
- **Done when:** `ls -la | grep conf > out.txt && echo ok` works as a script
  and with `-c`.

### S1 — Values and variables
- `var`, `const`, all types and literals, interpolation, `$name`, `@list`,
  `$(...)`, `@(...)`, `env`, the no-splitting and glob rules.
- **Done when:** a filename with spaces passes through `$file` as one
  argument, and an unmatched glob is an error.

### S2 — Control flow and functions
- `if`/`else`, `while`, both `for` forms, `break`, `continue`, `fn`,
  `return`, closures, functions called as commands.
- **Done when:** a function can be used in a pipeline, and both kinds of
  `if` condition work.

### S3 — Errors
- Failed-command semantics, pipeline failure, `try`/`catch`, `error()`,
  `status()`, and source-located error messages. `dksh -n`.
- **Done when:** every error in the golden tests shows the right file, line,
  column and source line.

### S4 — Interactive shell
- Line editor, history, Ctrl-R, completion, `prompt`, startup files.
- **Done when:** it's comfortable to use dksh as your daily interactive
  shell (job control aside).

### S5 — Job control
- Everything in 6.5.
- **Done when:** `vim`, Ctrl-Z, `bg`, `fg`, and Ctrl-C on a long-running
  pipeline all behave correctly.

### S6 — Standard library
- Everything in 7.2.
- **Done when:** a real dkrescue maintenance script (mounting, backup, log
  checking) can be written without calling out to `awk` or `sed` for basic
  string handling.

### S7 — Classes
- Everything in 5.9, including single inheritance and `super`.
- **Done when:** a child class can override a method, call the parent's
  version with `super`, and `isInstance` works across the hierarchy.

### S8 — Regular expressions
- Everything in 5.12.
- Unicode support with the `u` flag, including `\p{…}`, from regex-zig's
  tables.
- **Done when:** the engine passes a test suite adapted from RE2's, rejects
  backreferences and lookaround with a clear error, a pathological pattern
  like `(a*)*b` against 100,000 `a`s finishes in linear time, and
  `regex('^\p{Lu}', "u")` matches `Ä` but not `ä`.

### S9 — Modules
- Everything in 5.10.

### S10 — dkrescue integration
- Static `x86_64-linux-none` build, `/etc/dksh/profile.dksh` and
  `dkshrc.dksh`, `/etc/shells` entry, man page.
- **Done when:** a dkrescue image can use dksh as root's login shell, and
  `file /usr/bin/dksh` reports a static binary with no interpreter.

## 12. Implementation notes

Where the implementation made a choice the spec leaves open, or differs:

- **Memory.** A tracing collector replaces reference counting (see 5.3). It
  scans the stack, callee-saved registers and writable data segments, so
  `-fomit-frame-pointer` is disabled. `DKSH_GC_STRESS=N` collects every N
  allocations and is used to test the roots.
- **Pipelines and SIGPIPE.** A non-final stage killed by SIGPIPE (status 141)
  does not fail the pipeline, so `yes | head` works (extends 5.8).
- **`$( )` / `@( )`** contain one command list, not several statements.
- **Command words.** A standalone `}` always ends a command. `$obj.field` in
  command mode is a field access only when the value is a map or object;
  otherwise `.field` stays literal text (so `cp $f $f.bak` works).
- **Functions as commands** run in-process, except inside a pipeline or as a
  background job, where they run in a forked child.
- **Conditions** (`if`, `while`, `?:`, `!`, `&&`, `||`) require real bools.
- **`sort`** returns a new array; its comparator returns an int.
- **Regex errors** show the pattern with a caret under the offending part.
- **`umask`** is also built in, because the default login profile uses it.
- **`subshell` as a value:** `subshell { return x }` copies `x` back from the
  child through a file in memory: data types, datetimes and enum members
  declared before the fork; anything else is an error.
- **Additions beyond the original spec:** `finally`, `subshell { }`, `trap()`
  (signal handlers run between statements; `EXIT` runs at shell exit),
  the process, input and JSON functions in 7.2, history suggestions, syntax
  colors and `complete_<command>` functions for per-command completion.
- **Missing commands.** A command that cannot be found fails with status 127
  (126 when it cannot be run) and is handled like any other failure. Its message
  is written to its standard error even when handled, so a typo is seen.
- **`!` negation.** `! cmd` (or `! a | b`) swaps success and failure and is
  exempt from the raise-on-failure rule, like a condition.
- **Foreign shebangs.** `dksh file` where the first line is `#!interp` for an
  interpreter other than dksh (also `#!/usr/bin/env interp`) executes that
  interpreter on the file with the same arguments, keeping the rule that dksh
  never parses sh or bash syntax. `-n`, `--dump-ast`, `--tree` and `--flowchart` refuse such
  files (status 2) instead of running them.
- **Prompts.** Besides `fn prompt()` (6.3), `PS1` and `PS2` (a global variable
  or `env`) are expanded with bash's backslash escapes (`\u \h \w \W \$ \t \d
  \D{fmt} \j \! \# \[ \] \e \nnn` ...) plus `\?` (previous status), then with
  dksh string interpolation (`${expr}`, `$name`, `$(cmd)`). Order: `prompt()`,
  then `PS1`, then the default. `PS2` is the continuation prompt, `PROMPT_DIRTRIM`
  trims `\w`, `fn precmd()` runs before each prompt, `fn preexec(cmd)` runs after Enter and before
  the command (errors reported, command still runs), and `term.expandPrompt(t)`
  renders a template. A template that fails to evaluate is shown unexpanded after
  one error message.
- **Login shells.** `-l` (or an argv[0] starting with `-`) reads the profile
  files in every mode: interactive, `-c` and scripts, as `su - user -c cmd` and
  `sudo -i cmd` need. Checks (`-n`, `--tree`, `--flowchart`) never execute it. A hangup
  (SIGHUP) from the terminal sends SIGHUP to every job and ends the shell.
  Background jobs and subshells keep their children in the job's own process
  group.
- **`ulimit`** is also built in (`-c -d -f -l -m -n -s -t -u -v`, `-H`, `-S`,
  `-a`), because login profiles use it.
- **Closing braces.** A standalone `}` also ends a command when it is followed
  by `)`, `,`, `]` or `}`, so `fn(s) { rm -f $f }` works as an argument.
- **Parse-only mode** (`dksh -n`) also reports shadowed variables as warnings.

## 13. Open questions

None at the moment.

### Resolved

- Memory management: tracing collector instead of reference counting (12).

- Unicode regex classes: the `u` flag ships in S8 (5.12).
- Login environment: dksh has its own `/etc/dksh/profile.dksh` (6.4).
- Inheritance: single, with `extends` and `super` (5.9).
- Regular expressions: linear-time engine (5.12), first built in and since
  replaced by regex-zig.
- Float formatting: shortest round-trip (7.3).
- Formatting: `${value:spec}` with printf's codes (7.3).
- Implementation: pure Zig, no libc, always static (3, 4.2).
