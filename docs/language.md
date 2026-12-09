# The dksh language

dksh is a Unix shell whose scripting language reads like C. At the prompt it
behaves like any shell: pipelines, redirection, globs, job control, tab
completion. In scripts you get declared variables, real types, braces,
functions, classes and errors that stop the script instead of being ignored.

This guide is the user-facing reference. `SPEC.md` has the design rationale,
`docs/grammar.ebnf` the exact syntax, and `man dksh` a condensed version of
this page.

Every example below is checked with `dksh -n`, and the ones that print
something show their output as comments.

- [A quick tour](#a-quick-tour)
- [Running dksh](#running-dksh)
- [Source text](#source-text)
- [Commands and expressions](#commands-and-expressions)
- [Values and types](#values-and-types)
- [Variables and scope](#variables-and-scope)
- [Strings](#strings)
- [Operators](#operators)
- [Arrays and maps](#arrays-and-maps)
- [Control flow](#control-flow)
- [Functions](#functions)
- [Running commands](#running-commands)
- [Errors](#errors)
- [Signals, cleanup and subshells](#signals-cleanup-and-subshells)
- [Classes](#classes)
- [Modules](#modules)
- [Regular expressions](#regular-expressions)
- [Formatted output](#formatted-output)
- [Standard library reference](#standard-library-reference)
- [Interactive use](#interactive-use)
- [Using dksh as your login shell](#using-dksh-as-your-login-shell)
- [Testing a script](#testing-a-script)
- [Debugging a script](#debugging-a-script)
- [Editors](#editors)
- [Coming from bash](#coming-from-bash)
- [A complete example](#a-complete-example)
- [Known limits](#known-limits)

---

## A quick tour

```dksh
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

Things to notice:

- `mkdir -p $dest` is a **command**: words separated by spaces, no commas,
  no parentheses. `print("...")` and `backup(d)` are **function calls**.
- `$dest` is always exactly one argument, even if it contains spaces.
- If `tar` fails, the script **stops** with an error pointing at that line.
- `if (...)` takes an expression, `if grep ... {` takes a command.

---

## Running dksh

| Invocation | Meaning |
|---|---|
| `dksh` | interactive shell (when stdin is a terminal) |
| `dksh script.dksh a b` | run a script; `args` is `["a", "b"]` |
| `dksh -c 'source' a b` | run a string; `args` is `["a", "b"]` |

| Option | Meaning |
|---|---|
| `-c source` | run the string |
| `-l` | login shell: read `profile.dksh` first (also when argv[0] starts with `-`) |
| `-i` | interactive even if standard input is not a terminal |
| `-n` | parse and resolve only; report errors and warnings (including shadowed variables), run nothing |
| `-x` | trace: print each command to stderr as `+ file:line function: cmd arg ...` after expansion, before it runs; arguments are quoted so word boundaries are visible |
| `-e` / `+e` | failed commands stop the script (the default) / do not |
| `--dump-ast` | parse and resolve, then print the syntax tree (S-expressions with `line:col`) instead of running |
| `--test` | run the script's `test` blocks (see Testing a script) |
| `--debug` | run under the debugger (see Debugging a script) |
| `--explain CODE` | explain an error code such as `E0001` |
| `--lsp` | serve editors (see Editors) |
| `--flowchart[=svg]` | draw the control flow instead of running (see Flowcharts); `--function=NAME` for one function |
| `--tree` | like `--dump-ast`, but drawn as an ASCII tree (`\|--`, `` `-- ``), with `[line:col]` on statements |
| `-v`, `--version` | print the version |
| `-h`, `--help` | print usage |
| `--` | end of options |

Short flags combine: `-nx`, `-xc 'echo hi'`, `+e`.

```sh
dksh -c 'print("sum:", 1 + 2)'            # sum: 3
dksh -c 'print(args)' one two             # ["one", "two"]
dksh -n deploy.dksh && echo "syntax ok"   # check without running
dksh -x deploy.dksh 2> trace.log          # record exactly what ran
```

**Exit status of dksh itself:** `0` success, the status of a command whose
failure ended the script, `1` any other runtime error, `2` a syntax or name
error or a bad option, `127` script or command not found. `exit(n)` or `exit n`
ends a script with status `n`.

### Shebang

The first line of an executable script names the interpreter. dksh needs no
special handling: the kernel reads the `#!` line and starts dksh, and dksh
treats that line as an ordinary comment.

```sh
#!/usr/bin/dksh
print("hello from", args)
```

```sh
chmod +x deploy.dksh
./deploy.dksh staging          # args == ["staging"]
```

- `#!/usr/bin/env dksh` also works if `dksh` is on `PATH`.
- Options may follow on the same line, e.g. `#!/usr/bin/dksh -x` to trace the
  script (Linux passes everything after the interpreter as a single argument,
  so use at most one option group such as `-xe`).
- The line is only special as line 1; later `#!` lines are plain comments.

**Scripts for other interpreters.** dksh never tries to run `sh` or bash
syntax. If a file's `#!` line names something other than dksh, then
`dksh file` hands the file to that interpreter (like the kernel would), with
the same arguments, instead of trying to parse it:

```sh
$ cat backup.sh
#!/usr/bin/bash
files=(a b c); echo "${#files[@]} files"
$ dksh backup.sh          # runs under bash
3 files
$ dksh -n backup.sh       # checking is refused, never executed
dksh: backup.sh is a bash script, not a dksh script; not checked
```

This works for `/usr/bin/bash`, `#!/bin/sh -e`, `#!/usr/bin/env python3`, and
so on. Executing such a script as a command (`./backup.sh`, or
`backup.sh` from `PATH`) works the same way, because dksh asks the kernel to
run it. Options like `-x` apply to dksh scripts only. If the interpreter does
not exist you get `cannot run /no/such/interp` and status 127.

---

## Source text

```dksh
# A comment runs from # to the end of the line.
var a = 1; var b = 2        # ';' or a newline ends a statement
var long = 1 + \
           2                # a backslash continues the line

var total = (                # newlines are ignored inside (), [] and {}
    a +
    b
)

if (a < b) { print("block") } print("no separator needed after }")
```

- Statements end at a newline or `;`. A statement that ends in `}` (`if`,
  `while`, `for`, `fn`, `class`, `enum`, `switch`, `try`) needs no separator
  before the next.
- Names are letters, digits and `_`, not starting with a digit.
- Reserved words: `var const if else while for in fn class extends return
  break continue try catch finally import as subshell yield enum switch defer
  true false null`. (`pub`, `test` and `orelse` are special only where the
  grammar expects them.)
- Source is UTF-8. A NUL byte in a script is an error.

---

## Commands and expressions

A shell has to keep commands terse (`ls -la > out.txt`) while a programming
language needs `>` and `<` as operators. dksh uses two modes with fixed rules,
so there is never any guessing.

**Expression mode** is used:

- inside the parentheses of `if (...)`, `while (...)`, `for (...)`
- after `=` in `var`, `const` and assignments, and after `return`
- inside `${...}` in a string or command word
- inside the parentheses of a function call: `name(...)`
- inside `[...]` array literals and `{...}` map literals

**Command mode** is used everywhere else.

A statement is classified by how it starts:

| It starts with | It is |
|---|---|
| `var const if while for fn class enum switch defer return yield break continue try import subshell` | that construct |
| `pub` before a declaration, a label before a loop, `test "name" {` | that construct |
| a declared name followed by `=`, `+=`, `-=`, `*=`, `/=`, `%=`, `&=`, `\|=`, `^=`, `<<=`, `>>=`, `++` or `--` (or `.` / `[` right after the name) | an assignment |
| a name immediately followed by `(` | a function call |
| anything else | a command |

```dksh
var x = 5               # declaration (expression after '=')
x = x + 1               # assignment
x += 1
print(x)                # function call: print(7)  -> 7
echo $x                 # command; the word $x is replaced by 7
ls -l > /dev/null       # '>' here is a redirection, not "greater than"
if (x > 3) { echo big } # '>' here is "greater than"
```

Because scoping is lexical, dksh knows which names are variables. Assigning
to a name that was never declared is an error, never a command named `x`:

```
error: `total` is not declared; use `var total = 5`
 --> script.dksh:2:1
  |
2 | total = 5
  | ^
```

A function call must have **no space** before the `(`. `print (x)` is a
command named `print` with the argument `(x)`.

### Moving between the modes

| You are writing | and want | Write |
|---|---|---|
| a condition | to test a command | `if grep -q x file { }` (no parentheses) |
| a condition | to test values | `if (n > 3) { }` (parentheses) |
| an expression | a command's output | `$(cmd)`, or `@(cmd)` for a list of lines |
| an expression | a command's exit status | `status(cmd)` |
| an expression | output, errors and status | `capture(cmd)` |
| a command | a value as one argument | `$name`, `${n + 1}`, or `@name` for a list |

```dksh
var n = 5
if (n > 3) { print("big") }               # big
if test -d / { print("a directory") }     # a directory
var upper_case = $(echo hi | tr a-z A-Z)
print(upper_case)                         # HI
print(status(test -d /nowhere))           # 1
echo $n ${n + 1}                          # 5 6
```

### `|`, `||`, `|>`, `&` and `>`

The same symbol means different things in the two modes. The mode is always
decided by the rules above, never by what the values turn out to be.

| Symbol | In a command | In an expression |
|---|---|---|
| `a \| b` | send the output of `a` to `b` | bit or of two ints |
| `a \|\| b` | run `b` only if `a` failed | true if either bool is true |
| `a && b` | run `b` only if `a` succeeded | true if both bools are true |
| `a &` | run `a` in the background | (`a & b` is bit and) |
| `a > f` | write the output of `a` to the file `f` | greater than |
| `a >> f` | append to the file | shift right |
| `a < f` | read input from the file | less than |
| `<<` | (`<<<` gives a string as input) | shift left |
| `&> f`, `2> f` | redirect errors (and output) | not available |
| `! a` | succeed when `a` fails | not |

`|>` means the same in both: what is on the left goes to the stage or function
on the right. A command on the left gives its output as items; a value gives
itself. It is not `|`: `a | b` connects two programs by bytes, `a |> f` hands
values to `f` inside the shell. See "Value pipe".

```dksh
print(6 | 1)                              # 7
print([3, 1, 2] |> len)                   # 3
var sorted = $(printf 'b\na\n' | sort)
print(sorted == "a\nb")                   # true
var count_of = $(printf 'b\na\n' |> count)
print(count_of)                           # 2
```

### Common mistakes

| Written | What it does | Meant |
|---|---|---|
| `if n > 3 { }` | runs a command named `n`, writing to a file named `3` (dksh warns) | `if (n > 3) { }` |
| `if (test -d x) { }` | error: `( )` takes an expression | `if test -d x { }` |
| `var out = ls \| wc -l` | error: `ls` is not a variable | `var out = $(ls \| wc -l)` |
| `var d = a \|\| "vi"` | error: `\|\|` needs bools | `var d = a orelse "vi"` |
| `make \|\| break` | error: `break` is not a command | `if ! make { break }` |
| `print (x)` | runs a command named `print` | `print(x)` |
| `a \|> f \| sort` | error: a `\|>` chain cannot continue with `\|` | `a \|> f \|> sort` |

---

## Values and types

| Type | Literals | Notes |
|---|---|---|
| `null` | `null` | |
| `bool` | `true`, `false` | |
| `int` | `42`, `0x1f`, `0o755`, `0b101`, `1_000` | 64-bit signed. Overflow is an error, not wraparound |
| `float` | `3.14`, `1e-3`, `2.5E10` | 64-bit |
| `string` | `"..."`, `'...'`, `"""..."""` | bytes, expected UTF-8, immutable; counted in characters |
| `array` | `[1, 2, 3]` | ordered, growable |
| `map` | `{"key": 1, name: 2}` | insertion ordered; bare keys are strings |
| `fn` | `fn(x) { return x }` | first class; closures capture by reference |
| `regex` | `regex('^\d+$')` | compiled regular expression |
| enum value | `State.running` | one of the names listed by an `enum` |
| object | `Point(1, 2)` | instance of a class |

```dksh
print(type(42), type(3.0), type("s"), type([1]), type({}), type(null))
# int float string array map null
print(0x1f, 0o755, 0b101, 1_000_000)       # 31 493 5 1000000
print(7 / 2, 7.0 / 2, 7 % 3)               # 3 3.5 1
print(0.1 + 0.2)                           # 0.30000000000000004
print(3.0, 1e21)                           # 3.0 1000000000000000000000.0
```

**Floats print as the shortest text that reads back as the same value**, and
a float with no fractional part keeps `.0` so its type stays visible.

**There is no implicit conversion** except into strings (interpolation and
command arguments). Mixing types is an error:

```dksh
print(int("5") + 1)            # 6
print(float("1.5") * 2)        # 3.0
print(str(42) + "!")           # 42!
print(bool(""), bool("x"), bool(0), bool([]))   # false true false false
# print("5" + 1)               # error: cannot apply `+` to string and int
```

**Conditions need real bools.** `if (1)`, `!"x"` and `1 && 2` are errors; use
`bool(v)` or a comparison:

```
error: condition must be a bool, got int
 --> script.dksh:1:5
  |
1 | if (1) { print("yes") }
  |     ^
```

**Equality:** `==` compares numbers by value (`1 == 1.0`), strings by
content, arrays and maps structurally, and objects and functions by identity.

```dksh
print(1 == 1.0, "a" == "a", [1, 2] == [1, 2], {a: 1} == {a: 1})   # true true true true
```

Arrays, maps and objects are **reference values**: assigning one makes
another name for the same thing.

```dksh
var a = [1, 2]
var b = a
push(b, 3)
print(a)             # [1, 2, 3]
```

---

## Variables and scope

`var` declares a mutable variable, `const` an immutable one. Both need an
initial value.

```dksh
var count = 0
const limit = 10
count += 1
# limit = 11             # error: cannot assign to constant `limit`
```

Scope is **lexical and block-based**: a variable declared inside `{ }` is gone
after the closing brace. Shadowing an outer variable is allowed (and `dksh -n`
warns about it).

```dksh
var x = "outer"
if (true) {
    var x = "inner"      # a new variable
    print(x)             # inner
}
print(x)                 # outer
```

### Shell variables are not environment variables

The environment is the `env` map. Assigning to `env.NAME` exports it to
commands started afterwards:

```dksh
env.GREETING = "hello"
sh -c 'echo $GREETING'        # hello (the child sees it)
print(env.HOME, env["PATH"])
var local = "shell only"
sh -c 'echo [$local]'         # [] (not exported)
```

`env.NAME = null` removes a variable. `NAME=value` before a command sets it for
that command only:

```dksh
LANG=C sort names.txt
env.GREETING = null
```

The value is one word, expanded like any other but never globbed. At the start
of a statement write it without spaces around `=`; `NAME` must not be a dksh
variable, or the line is read as an assignment.

In **command mode**, `$name` looks up a variable first, then `env`. In
strings, `$name` and `${expr}` are interpolation (see below).

`args` is the array of script arguments. `dksh script.dksh a b` gives
`args == ["a", "b"]`.

---

## Strings

| Form | Interpolates? | Escapes? |
|---|---|---|
| `"double"` | yes | yes |
| `'single'` | no | no (a `'` cannot appear inside) |
| `"""triple"""` | yes | yes; multi-line, common indentation removed |

Escapes in double quotes: `\n \t \r \0 \e \\ \" \$ \u{263A}`.

```dksh
var name = "world"
var n = 3
print("hello ${name}! ${n * 2} $name")      # hello world! 6 world
print('literal $name ${n}')                  # literal $name ${n}
print("tab:\t|  quote:\"  dollar:\$  smile:\u{263A}")
print("a" + "b", "abc"[1], len("héllo"))     # ab b 5
print("list: ${[1, 2]}  map: ${{k: "v"}}  null: ${null}")
```

`${...}` takes any expression. The short form `$name` takes just a name:

```dksh
var file = "report"
print("$file.txt")          # report.txt   ('.' ends the name)
print("${file}_final")      # report_final
```

Triple-quoted strings drop the newline after the opening quotes, the final
line if it holds only the closing quotes, and the **common leading
indentation**:

```dksh
var who = "dksh"
print("""
    Dear ${who},
      this line stays indented by two.
    Bye.
    """)
# Dear dksh,
#   this line stays indented by two.
# Bye.
```

Strings are counted in **characters**: `len`, `s[i]`, slices, `substr`,
regex match positions all agree. A character is one Unicode
code point, so an accented letter written as a letter plus a combining mark is
two, as are many emoji. A byte that is not valid UTF-8 counts as one character
and is kept exactly.

```dksh
var s = "héllo"
print(len(s), s[1], s[1..3])    # 5 é él
print(split("héé", ""))        # ["h", "é", "é"]
```

For binary data, or wherever the size in bytes matters, use `bytes.len` and
`bytes.slice(s, start, length)`:

```dksh
print(bytes.len("héllo"))                    # 6
print(bytes.len(bytes.slice("héllo", 0, 2)))   # 2   (an h and half of the é)
```

Indexing an all-ASCII string takes the same time anywhere in it. In other
strings dksh walks from the last position used, so loops over `s[i]` are fine
in either direction, while jumping about a very long one costs time in
proportion to the distance.

### Slices

A slice copies part of a string or an array. The end is not included.

```dksh
var s = "abcde"
print(s[1..3])                  # bc
print(s[2..])                   # cde
print(s[..2])                   # ab
print(s[..-1])                  # abcd      (negative counts from the end)
print(s[1..][0..3])             # bcd       (start 1, length 3)
print(substr(s, 1, 3))          # bcd       (the same, as a function)
print([10, 20, 30, 40][1..3])   # [20, 30]
```

A bound outside the value, or a start after the end, is an error. A slice is a
new value, so assigning into one (`a[0..2][0] = 1`) is rejected. String slices
count characters, as indexing does.

---

## Operators

From highest to lowest precedence:

| Operators | Associativity |
|---|---|
| `()` call, `[]` index, `.` member | left |
| `!`, `~`, unary `-` | right |
| `*` `/` `%` | left |
| `+` `-` | left |
| `<<` `>>` | left |
| `&` `^` `\|` `orelse` | left |
| `<` `<=` `>` `>=` `in` | left |
| `==` `!=` `=~` `!~` | left |
| `&&` | left |
| `\|\|` | left |
| `? :` | right |

```dksh
print(1 + 2 * 3, (1 + 2) * 3, 10 - 4 - 3, 2 * 3 % 4)    # 7 9 3 2
print(true && false || true, !true, !(1 == 2))            # true false true
print(1 < 2 ? "yes" : "no")                                # yes
print("a" + "b", [1] + [2])                                # ab [1, 2]
print(7 / 2, -7 / 2, -7 % 3, 7.5 / 2)                      # 3 -3 -1 3.75
print("x" in ["x", "y"], "k" in {k: 1}, "ell" in "hello")  # true true true
```

- `+` joins strings and arrays, and adds numbers.
- `/` on two ints is integer division (truncating); dividing by zero is an
  error. `%` is the remainder with the sign of the left side.
- `&&` and `||` short-circuit and need bools.
- `in` tests membership in an array, a key in a map, a substring in a string.
- `=~` matches a string against a regex: `line =~ '^\s*#'`. The right side
  may be a `regex` value or a string (compiled once and cached). `!~` negates.
- `&  |  ^  ~  <<  >>` work on the bits of ints. `<<` drops bits that leave the
  top, `>>` keeps the sign, and a shift is by 0 to 63.
- The order is Zig's. `&`, `^`, `|` and `orelse` are **one level**, taken left
  to right, below `+` and the shifts and above comparisons. So
  `x & 0xff == 0` means `(x & 0xff) == 0`, and `4 | 1 & 3` is `(4 | 1) & 3`,
  not `4 | (1 & 3)` as in C. Use parentheses when you mix them.
- `a orelse b` is `a`, or `b` when `a` is `null`; `b` is only evaluated then.
- Assignment operators: `=  +=  -=  *=  /=  %=  &=  |=  ^=  <<=  >>=  ++  --`.
  The list and index in `list[next()] += 1` are worked out once.

```dksh
print(4 | 1 & 3)                        # 1
print(4 | (1 & 3))                      # 5
print(6 & 3 | 4)                        # 6
print(null orelse 1 | 2)                # 3
print(1 + 1 << 2)                       # 8
print(0b110 & 0b010 != 0)               # true
```

```dksh
print(0b1100 & 0b1010, 1 << 4, ~0)      # 8 16 -1
print(env.EDITOR orelse "vi")
```

```dksh
var line = "  # a comment"
if (line =~ '^\s*#') { print("comment line") }
var i = 0
i++
i += 10
print(i)           # 11
```

---

## Arrays and maps

```dksh
var a = [3, 1, 2]
push(a, 4)                         # append
print(a, len(a), pop(a))           # [3, 1, 2] 4 4  (pop removes and returns the last)
a[0] = 10                          # assign by index
print(a[0], a[-1])                 # 10 2           (negative counts from the end)
print(sort(a))                     # [1, 2, 10]     (returns a new array)
print(sort(a, fn(x, y) { return y - x }))   # [10, 2, 1]  (comparator returns an int)
print(map([1, 2, 3], fn(x) { return x * x }))                # [1, 4, 9]
print(filter([1, 2, 3, 4], fn(x) { return x % 2 == 0 }))     # [2, 4]
print([1, 2] + [3], 2 in [1, 2])                             # [1, 2, 3] true
```

Maps keep insertion order. Bare keys are strings; any string expression works
in `[ ]`:

```dksh
var m = {name: "dksh", "two words": 2}
m.extra = true                     # add a key
m["k"] = [1, 2]
print(m)                           # {name: "dksh", two words: 2, extra: true, k: [1, 2]}
print(m.name, m["two words"], m.missing)    # dksh 2 null  (a missing key is null)
print(keys(m), values(m), len(m))
print("name" in m, "zzz" in m)     # true false
for (k in m) { write("${k}=${m[k]};") }
print()
```

Iterating a map visits its keys, in order. Iterating an array visits its
elements.

Index errors are loud:

```
error: index 3 out of range (length 3)
 --> script.dksh:2:9
  |
2 | print(a[3])
  |         ^
```

---

## Control flow

### if / else

```dksh
var n = 7
if (n < 5) {
    print("small")
} else if (n < 10) {
    print("medium")
} else {
    print("large")
}
```

The condition is either `( expression )` or **a command**. A command counts
as true when it exits with status 0, and its failure does not stop the
script:

```dksh
if grep -q root /etc/passwd { print("root exists") }
if test -f /etc/hostname && test -s /etc/hostname { print("non-empty") }
if ! ping -c1 -W1 example.invalid >/dev/null 2>&1 { print("offline") }
```

`! cmd` negates a command's status, so `if ! grep -q x file { ... }` runs the
block when `grep` fails. A negated pipeline is a test, not a failure: it never
stops the script. The negation applies to the whole pipeline (`! a | b` negates
the pipeline's status).

A command that cannot be found fails with status 127 (126 when the file cannot
be run), and is handled like any other failure: here the condition is false.
Its message is still written to standard error, so a typo is not silent:

```
error[E0004]: command not found: grpe
 --> script.dksh:1:4
  |
1 | if grpe -q x /etc/passwd { print("x") }
  |    ^^^^
```

`2>/dev/null` on the command silences it. To ask whether a program is there,
use `if command -v git >/dev/null { }`.

### while

```dksh
var i = 0
while (i < 10) {
    i += 1
    if (i == 3) { continue }       # skip to the next iteration
    if (i == 6) { break }          # leave the loop
    write("${i} ")
}
print()                            # 1 2 4 5
```

```dksh
while read_next_job {              # a command as the condition
    process
}
```

### for

```dksh
for (item in ["a", "b", "c"]) { write("${item} ") }          # a b c
print()
for (var i = 0; i < 3; i++) { write("${i} ") }               # 0 1 2
print()
for (i in 0..3) { write("${i} ") }                           # 0 1 2
print()
for (var k = 10; k > 0; k -= 4) { write("${k} ") }           # 10 6 2
print()
for (f in glob("/etc/*.conf")) { print(path.base(f)) }
for (line in @(ls /etc)) { echo "entry: $line" }
```

`for (i in a..b)` counts from `a` up to, not including, `b`. Both must be ints;
if `b` is not above `a` the loop does not run. A range exists only here and in
slices: it is not a value.

`break` and `continue` work in all loops. To leave or continue an outer loop,
label it:

```dksh
rows: for (i in 0..3) {
    for (j in 0..3) {
        if (j > i) { continue :rows }
        if (i == 2) { break :rows }
    }
}
```

### switch

```dksh
enum State { running, stopped, failed }

var s = State.stopped
switch (s) {
    .running => print("up"),
    .stopped, .failed => { print("down") },
}

var size = switch (4096) {
    0 => "empty",
    1..1024 => "small",           # 1024 not included
    else => "large",
}
```

- Arms are `patterns => expression` or `patterns => { block }`, separated by a
  comma or a new line. There is no fall-through.
- A pattern is a value (compared with `==`), a range of numbers, or `.name`,
  the member of the enum being switched on.
- A switch on an enum names every member or has `else`. `dksh -n` checks this
  where it can tell the enum; otherwise it is checked when the switch runs. Any
  other switch needs `else`.
- As a value, each arm gives the result; a block arm there may only leave
  (`return`, `break`, `error()`).
- A `{` after `=>` starts a block; wrap a map in parentheses.

### Enums

`enum Name { a, b }` lists names. A member is written `Name.a`, compares equal
only to itself, prints as `Name.a`, and has `.name` (`"a"`). `for (m in Name)`
visits the members in order. `json.stringify` writes the name.

### defer

`defer` runs a statement or a block when the surrounding block is left, however
it is left: at its end, by `return`, `break`, an error or `exit`. Several run in
reverse order.

```dksh
fn build() {
    var work = $(mktemp -d)
    defer rm -rf $work
    cp -r src $work
    make -C $work/src
}
```

A `defer` runs with the variables as they are then. It cannot `return`, `yield`
or `break` out of itself.

### Unpacking

```dksh
var [host, port] = split("example.org:22", ":")
const [first, _, third] = [1, 2, 3]        # _ skips an item
```

The array must have exactly as many items as there are names.

---

## Functions

```dksh
fn greet(name, greeting = "Hello") {
    return "${greeting}, ${name}!"
}
print(greet("Dakota"))              # Hello, Dakota!
print(greet("Dakota", "Howdy"))     # Howdy, Dakota!
```

- Parameters may have defaults; defaults can use earlier parameters.
- Calling with too few or too many arguments is an error:
  `two expects 2 argument(s), got 1`.
- A function without `return` returns `null`.
- Functions are values: store them in variables, arrays and maps, pass them
  around, return them.
- Functions are **hoisted** within their block, so order does not matter:

```dksh
fn later() { return hoisted() }
fn hoisted() { return "ok" }
print(later())                      # ok
```

### Any number of arguments

A last parameter written `...name` collects the remaining arguments into an
array, which may be empty.

```dksh
fn tag(name, ...rest) { return "${name}: ${join(rest, " ")}" }
print(tag("a", "b", "c"))           # a: b c
```

### Arrow functions

An arrow is a short anonymous function that returns one expression.

```dksh
print(map([1, 2, 3], x => x * x))                   # [1, 4, 9]
print(filter([1, 2, 3, 4], x => x % 2 == 0))        # [2, 4]
print(sort([2, 3, 1], (a, b) => b - a))             # [3, 2, 1]
```

The body is always an expression, so `x => {name: x}` returns a map. For
statements, write `fn(x) { ... }`.

### Closures

Closures capture variables **by reference**:

```dksh
fn counter() {
    var c = 0
    return fn() { c += 1; return c }
}
var next = counter()
next(); next()
print(next())                       # 3
```

```dksh
var ops = {
    add: fn(a, b) { return a + b },
    mul: fn(a, b) { return a * b },
}
print(ops.add(2, 3), ops.mul(2, 3))   # 5 6
```

### Recursion

```dksh
fn fact(n) {
    if (n <= 1) { return 1 }
    return n * fact(n - 1)
}
print(fact(10))                     # 3628800
```

Calls nested more than 600 deep raise a "stack overflow" error instead of
crashing.

### Functions as commands

A function can be called **as an expression** or **as a command**.

```dksh
fn show(a, b = "dflt") { print("show:", a, b) }

show("x")                  # expression call
show one two               # command call: every argument is a string
show Dakota | tr a-z A-Z   # SHOW: DAKOTA DFLT   -- its output works in pipelines
```

- As an expression it returns the value of `return` (`null` if none).
- As a command every argument arrives as a string, its output is whatever it
  prints, and its exit status is 0 unless it raises an error, or a command in
  it fails where that is looked at (see Errors).
- Inside a pipeline, or with a background `&`, the function runs in a forked
  child, so changes it makes to variables do not persist.

### Producers: `yield`

A function with `yield` in it is a **producer**. Calling it does not run it: it
returns a **sequence**, and the body runs only as items are asked for. Each
`yield` hands over one item and pauses there.

```dksh
fn numbers() {
    var i = 0
    while (true) {
        yield i
        i++
    }
}

for (n in numbers()) {
    if (n == 3) { break }        # stops the producer too
    print(n)                     # 0 1 2
}

fn upTo(n) { for (i in 0..n) { yield i } }

print(collect(upTo(4)))                                          # [0, 1, 2, 3]
print(upTo(10) |> filter(x => x % 2 == 0) |> map(x => x * x) |> collect())   # [0, 4, 16, 36, 64]
```

- A sequence is read with `for` or `collect`. `map` and `filter` on a sequence
  give another sequence and do no work until it is read.
- A sequence can be read **once**. Call the producer again for a new one.
- Arguments are bound at the call; the body runs later, so it sees the values
  captured variables have then.
- `return` with no value ends a producer. Returning a value is an error.
- Leaving the loop early (`break`, `return`, an error, `exit`) stops the
  producer: its `finally` blocks run, and `catch` does not see the stop. It
  cannot `yield` while stopping.
- An error inside a producer reaches the loop that reads it.
- Methods can be producers (`init` cannot). `yield` is not allowed in
  `subshell`.
- A producer gives values, not output, so it cannot be run as a command or put
  in a `|` pipeline.

```dksh
fn lines(path) {
    try {
        for (line in readLines(path)) { yield trim(line) }
    } finally {
        print("done with ${path}")
    }
}

for (line in lines("/etc/hostname")) { print(line); break }
```

---

## Running commands

### Words, quoting and expansion

A command is words separated by spaces. Each word may contain pieces that
dksh expands. There are three rules that fix bash:

1. **No word splitting.** `$file` is always exactly one argument.
2. **Splicing is explicit.** `@list` expands an array into one argument per
   element. `$list` on an array is an error.
3. **A glob that matches nothing is an error**, not a literal `*.txt` passed
   to the command. Quoted words are never globbed.

```dksh
const f = "a file with spaces.txt"
printf '[%s]\n' $f              # [a file with spaces.txt]    one argument
printf '[%s]\n' "$f"            # same
printf '[%s]\n' '$f'            # [$f]                        single quotes: literal
printf '[%s]\n' pre-$f-post     # [pre-a file with spaces.txt-post]

var words = ["one two", "three"]
printf '[%s]\n' @words          # [one two]  [three]          one argument per element
# echo $words                   # error: an array cannot be used as one argument; use @name to splice it
```

Pieces of a word:

| Piece | Meaning |
|---|---|
| `$name`, `$name.field` | variable (then `env`); `.field` applies only if the value is a map or object |
| `${expr}` | any expression, converted to a string |
| `$(cmd)` | output of `cmd` as a string, one trailing newline removed |
| `@(cmd)` | output of `cmd` as an array of lines, spliced as separate arguments (whole word only) |
| `@name` | splice an array (whole word only) |
| `~`, `~user` | home directory (start of a word only) |
| `*  ?  [abc]  [a-z]  [!x]` | glob characters (unquoted only) |
| `'...'`, `"..."`, `\x` | quoting |

```dksh
var d = $(mktemp -d)
cd $d
touch b.txt a.txt c.log .hidden
echo *.txt             # a.txt b.txt         (sorted; dotfiles need a leading .)
echo "*.txt"           # *.txt               (quoted: not a glob)
echo [ab].txt ?.log    # a.txt b.txt c.log
echo ~/projects        # /home/you/projects
echo $(date +%Y)       # 2026
echo "today: $(date +%F)"
rm -rf $d
```

```
error: no matches for glob pattern: *.zzz
 --> script.dksh:2:6
  |
2 | echo *.zzz
  |      ^^^^^
```

There is no brace expansion (`{a,b}`) and no recursive `**`. Use `glob()` or
`find` for those.

`$obj.field` in command mode is a field access when the value is a map or
object; otherwise `.field` stays literal text, so `cp $f $f.bak` works as you
expect:

```dksh
var cfg = {path: "/etc/hostname"}
cat $cfg.path                    # field access
var f = "notes"
echo $f.bak                      # notes.bak
```

### Pipelines, lists and background

```dksh
printf 'x\ny\nz\n' | grep -v y | tr a-z A-Z    # X  Z
mkdir -p out && echo made || echo failed
cmd1; cmd2                       # sequence ( ; or newline )
sleep 10 &                       # run in the background
```

- `a | b | c` connects standard output to standard input. The pipeline
  **fails if any command in it fails**, not just the last one. (An upstream
  command killed by SIGPIPE, as in `yes | head -n 1`, does not count.)
- `pipeStatus()` is an array with the status of each step of the last `|`
  pipeline run by this shell (not one inside `$( )`). A single command does not
  change it.
- `a && b` runs `b` only if `a` succeeded, `a || b` only if it failed.
- `cmd &` runs in the background. The `&` ends the command, so
  `make & echo started` is two.
- A standalone `}` word always ends a command; quote it to pass a brace: `echo '}'`.

### Value pipe `|>`

`|` connects processes with bytes. `|>` passes a *value* along, in the shell,
so arrays, maps and objects stay intact. `x |> f(a)` is `f(x, a)`, and `x |> f`
is `f(x)`. A chain may continue on the next line when it starts with `|>`.

```dksh
var ifs = json.parse($(ip -j addr))             # external JSON tool into values
var names = ifs
  |> filter(fn(i) { return i.operstate == "UP" })
  |> map(fn(i) { return i.ifname })
print(names)
```

#### A command as the source

A command, or a `|` pipeline, before `|>` hands over its output item by item.
The items are records (maps) when a [description file](#description-files) says
how to ask the program for JSON, and lines of text otherwise.

```text
ls /etc |> where(.size > 4096) |> sortBy(.size) |> select(.name, .size)
journalctl -f |> where(line => "error" in line)
var big = $(ls -l |> where(.size > 1024))       # the result as a value
$big |> map(.name) |> command wc -l             # a variable starts with $
```

- At the start of a line a bare word is always a command and a variable is
  written `$name`. `ls |> ...` runs the program `ls` even if you have a
  function `ls`; `ls() |> ...` starts from the function's result.
- `$( )` containing stages gives the value itself (a list for records), not a
  string. Without stages or a program after `|>`, `$( )` is unchanged.
- Items are read as they arrive. When a stage has had enough, the command is
  stopped.
- If the command fails, or writes something that is not the JSON it promised,
  the chain raises an error, just as a failed command does.

#### Stages

These names are stages directly after `|>`. A function of your own with the
same name wins. `help NAME` shows each with an example.

| Stage | Result |
|---|---|
| `where(cond)` | the items for which it is true |
| `first(n)`, `first` | the first `n` items; without `n`, the first item or `null` |
| `last(n)`, `last` | the same from the end |
| `skip(n)` | all but the first `n` |
| `uniq`, `uniq(.a)` | the first of each equal item; no sorting needed |
| `any(cond)`, `all(cond)` | `true` or `false` |
| `compact`, `compact(.a)` | without nulls, or records where `.a` is null |
| `select(.a, .b)`, `reject(.a)` | only, or all but, those fields |
| `get(.a)`, `get("a.b")` | the value of a field |
| `columns`, `schema` | the field names; the names with their types |
| `insert("n", v)`, `update("n", v)` | add or change a field; `v` may be a function of the record |
| `rename("a", "b")`, `default("a", v)` | rename a field; fill in a missing or null one |
| `sortBy(.a, ...)` | sorted by fields or by a function; missing values last |
| `groupBy(.a)` | records `{key, count, items}` |
| `reverse` | last first |
| `map(f)`, `each(f)` | `f` of each item; call `f` for each and give nothing |
| `tap(f)` | call `f` and pass the item on |
| `flatten`, `flatten(.a)` | spread out inner lists |
| `enumerate` | records `{index, item}` |
| `append(x)`, `prepend(x)` | more items, from values or lists |
| `merge(r)`, `zip(list)` | add a record's fields; pairs |
| `count`, `measure(.a)` | how many; `{count, sum, min, max, avg}` |
| `reduce(f, start)` | one value from all |
| `from(fmt)`, `to(fmt)` | read or write `"json"`, `"jsonl"`, `"csv"`, `"tsv"`, `"zsv"`, `"toml"`, `"yaml"` or `"xml"` |
| `lines` | a string split into lines |
| `table`, `table("a", "b")` | the records drawn as a table, as a string |
| `list`, `list("a")` | each record one field a line, as a string |

Rows marked `"total": true` (as `wc` and `du` may give) are left out by
`where`, `count`, `measure`, `groupBy` and when records are given to a command,
and `sortBy` keeps them last.

In their arguments `.name` means that field of the current item:
`where(.size > 1024)` is `where(f => f.size > 1024)`. Use an arrow function
when you need the whole item. Naming a field that none of the records has is an
error, so a misspelling is not taken for an empty result. When
arithmetic, a comparison or a method fails because a record lacks the field,
the error says so and suggests a close name. Records may still differ:
`.a == null` and `.a orelse 0` are fine.

CSV and TSV take field names from the first line and every value is text. CSV
is quoted as in RFC 4180. TSV has no quoting, so a value with a tab or a line
break cannot be written.

#### Giving items to a program

A program may follow `|>`, written as you would type it:

```text
find . -name '*.o' |> rm
ls |> where(.size == 0) |> rm
find . -name '*.jpg' |> cp -t ~/backup
$names |> less
```

A lone name that is a function (yours or a built-in) is called instead; write
`|> command sort` for a program that shares its name with a function or stage.

**Records** are given as the files they name: the field the source's
description names (`path_key`), else `path`, using `path_bytes` for a name that
is not UTF-8. If the program's description has `json_in_args`, they are sent to
it as JSON. Otherwise they become arguments after `--`, so a name starting with
`-` is not an option, in several runs when there are many; a failed run stops
the rest.

Because the program may destroy things:

- every record is checked before anything runs; one with no usable name, or one
  mixed with plain text, is an error;
- if the command before them fails, nothing is run;
- `cp`, `mv`, `ln` and `install` need `-t DIR`, or the last file would be taken
  as the destination; `rsync` and `scp` are refused;
- `rm`, `touch` and the like are refused plain text. Say what it is:
  `map(s => ({path: s}))`.

**Other items** arrive as lines on standard input.

With no items at all the program is not run. At the end of a statement it writes
to the terminal itself, so pagers and editors work and `> file` applies to it.
Before another `|>`, or inside `$( )`, its output becomes items.

#### Shell state

`jobs`, `history` and `type name...` give records before `|>`:

```text
history |> where(.status != 0) |> last(5) |> select(.command, .dir)
jobs |> where(.state == "stopped")
type ls cd |> select(.name, .kind)
```

#### What is printed

A chain used as a statement writes its result. To a terminal, records are drawn
as a table (a single record one field a line); elsewhere, one JSON object per
line. Text is written as it is, except that on a terminal control characters are
shown escaped. `>` and `>>` may end the chain. (A program at the end of a chain writes for
itself, as above.)

#### Tables

At the prompt, a described program shows a table when you type just the
command and its output is the terminal:

```text
$ ls
name       type       size  mtime
notes.txt  file       4.9K  2026-12-08 06:42
src        directory   160  2026-12-07 21:03
```

You get the program's own output instead:

- in scripts, pipes, redirections, `$( )`, `@( )`, blocks, `&&`, `||` and `&`;
- with `command ls`, or a path such as `/bin/ls`;
- with an option that is not known to make sense for a table (`ls -1`,
  `ls --color`, `find . -name x`). This is decided before the program runs; it
  is never run twice;
- after `env.DKSH_TABLES = "off"` (put it in `dkshrc.dksh`).

`ls`, `du` and `df` keep the table with their usual options (`ls -la`,
`du -sh`, `df -h`). Other programs keep it only without options, unless their
description lists `table_options` or `table_drop_options`. A program shown as a table cannot be
stopped with Ctrl-Z.

In a table, sizes are in K, M, G (powers of 1024) and times are local; the
values given to `|>` are the plain numbers. A missing value is `-`, control
characters are escaped, `"total": true` rows come last under a line, and
`..._bytes` fields are not shown. When the terminal is too narrow the rightmost
columns are left out, or each record is listed one field a line;
`ls |> list` shows everything. Column widths come from the first 200 records,
or those that arrive in the first fraction of a second from a slow source.
`NO_COLOR` turns color off.

`width(s)` says how many columns a string takes on a terminal. Some terminals
draw some emoji differently.

#### Description files

A description tells dksh how to get JSON out of a program. It is a file
`structured/NAME.json` under `$XDG_DATA_HOME` (default `~/.local/share`) or a
directory of `$XDG_DATA_DIRS` (default `/usr/local/share:/usr/share`). They
come with the programs they describe, or you write them, and dksh has some for
common system tools (below). Without one for `ls`, for example, `ls |> ...`
gives lines of text, and the examples above that use `.size` need it.

```json
{
  "version": 1,
  "command": "ip",
  "identify": ["-json"],
  "json_args": ["-json"],
  "columns": ["ifname", "operstate", "mtu"]
}
```

| Key | Meaning |
|---|---|
| `version` | must be `1` |
| `command` | the program's name, as in the file name |
| `identify` | text that `NAME --help` must contain, so that another program of the same name is not given options it does not know |
| `json_args` | the arguments that turn JSON on |
| `json_in_args` | the arguments that make it take records on standard input |
| `json_in_needs` | options that must then be given, such as `-t` for `cp` |
| `path_key` | the field of its records that names the file (default `path`) |
| `shape` | `"map"` when its whole output is one record |
| `json_args_at` | `"end"` to add them after your arguments instead of before |
| `columns` | which fields to show, and in what order, on a terminal; needed for a table at the prompt, unless `shape` is `"map"` |
| `types` | fields that are `"bytes"`, `"epoch_seconds"` or `"percent"`, for display |
| `table_options` | options that still give a table at the prompt: `"-a"`; `"-x="` or `"--name="` when it takes a value |
| `table_drop_options` | options that also keep the table but are left off the command line, such as `"-h"`, written the same way |
| `table_operands` | `true` when naming things still gives a table (`systemctl list-units 'ssh*'`) |
| `prompt` | `false` to give records to `\|>` but never replace the program's own output at the prompt |
| `records_key` | the output is an object and the list is under this key, as in `lsblk`'s `{"blockdevices": [...]}`; a path such as `"report.0.lv"`; or `"*"` for the only list in the object |
| `subcommands` | an object of entries named by subcommand words, `"list-units"` or `"volume ls"`; `""` is for none. An entry may have `json_args`, `json_args_at`, `records_key`, `path_key`, `shape`, `columns`, `types`, `table_options`, `table_drop_options`, `table_operands` and `prompt`, each in place of the outer one |
| `value_options` | options whose value is the next word, so that it is not taken for a subcommand: `"-H"`, `"--host"` |
| `no_json_options` | with one of these the program is left alone and `\|>` gets its lines: `"--format"`, `"--help"` |
| `only_options` | JSON is asked for only when every option given is in this list (`[]` for none at all). For a program whose other options act, or take no JSON |

The longest entry of `subcommands` that the words begin with applies. When none
does, the outer keys do; without outer `json_args` the program is not
described. A file that identifies the program and gives no `json_args`,
`json_in_args` or `subcommands` turns description off for it.

Other keys are ignored. The program must write one JSON object per line or one
array, or an object holding the array (`records_key`). Relative directories are
skipped, so a file in the current directory is never used. util-core installs
descriptions for its commands.

#### Descriptions that come with dksh

| Program | Records from | Table at the prompt |
|---|---|---|
| `lsblk`, `findmnt`, `lscpu`, `lsmem` | any listing | no: their own trees and summaries say more |
| `lsns`, `lslocks`, `lsirq` | any listing | yes |
| `systemctl` | `list-units` (or nothing), `list-unit-files`, `list-sockets`, `list-timers` | yes, except `list-timers` |
| `loginctl` | `list-sessions` (or nothing), `list-users` | yes |
| `journalctl` | the log | no |
| `ip` | any object | `link`, `route`, `neigh` when only listing; not `addr` |
| `docker` | `images`, `volume ls`, `network ls`, `ps` | yes, except `ps` |
| `lsfd`, `lsclocks`, `fincore`, `rfkill`, `losetup`, `wipefs` | listing | yes |
| `lsipc`, `dmesg` | listing | no |
| `busctl`, `systemd-analyze security` | `list` (or nothing) | yes |
| `hostnamectl`, `resolvectl`, `udevadm info`, `systemd-analyze plot`, `networkctl`*, `bootctl list`*, `coredumpctl`* | status and lists | no |
| `bridge`, `tc`, `nstat`, `rdma`, `devlink`, `dcb`* | listing | `bridge fdb` and `tc qdisc` |
| `pip list`, `pip3 list` | installed packages | yes |
| `npm ls`/`outdated`, `cargo metadata`, `ffprobe`, `gh` (`pr`, `issue`, `release`, `repo`, `run` `list`) | one record or a list | no |
| `sensors`, `ethtool DEVICE`, `iostat`, `mpstat` | readings | no |
| `lvs`*, `pvs`*, `vgs`*, `btrfs device stats`*, `lshw`*, `nft list`*, `smartctl`*, `nvme list`*, `podman`*, `kubectl get`* | listing | no |

\* Written from the program's documentation and not yet run: it needs root,
hardware or a program that was not at hand. Tell us, or put a corrected file of
the same name under `~/.local/share/structured`.

`ps`, `ss`, `free`, `lsof`, `apt`, `dpkg-query`, `nmcli`, `snap`, `swapon`,
`zramctl` and `lslogins` have no JSON output, so `|>` gets their lines.
`sfdisk -J DEVICE` writes JSON but `-J` is a command of its own, so it is not
added for you: use `sfdisk -J DEVICE |> from("json")`.

```text
lsblk |> where(.type == "disk") |> select(.name, .size)
systemctl --type=service |> where(.active == "failed") |> map(.unit)
journalctl -n 100 |> where(.PRIORITY == "3") |> map(.MESSAGE)
docker images |> where(.Repository == "debian")
```

A file of yours or from the program's own package comes first. They apply to
`|>`, so a script that read lines from one of these programs through `|>` now
gets records; `|`, `$( )` and `@( )` see the program's text as before.

### Redirection

| Form | Meaning |
|---|---|
| `> file` | stdout to file (truncate) |
| `>> file` | append |
| `< file` | stdin from file |
| `2> file`, `2>> file` | stderr to file |
| `&> file` | stdout and stderr to file |
| `2>&1` | stderr to wherever stdout goes |
| `<<< word` | send a string as stdin (a newline is added) |

```dksh
echo first > out.txt
echo second >> out.txt
cat < out.txt                                    # first second
sh -c 'echo out; echo err 1>&2' > both.txt 2>&1  # both streams into the file
sh -c 'echo x; echo y 1>&2' &> all.txt
cat <<< "here string"                            # here string
var s = "interpolated ${1 + 1}"
cat <<< $s                                       # interpolated 2
sort <<< "b
a"                                               # a  b
```

There are no here-documents (`<<EOF`): use a multi-line string with `<<<`.
Redirection targets are expanded like any word and must produce exactly one
argument. If the file cannot be opened, you get one error pointing at it:

```
error: cannot open /nonexistent/file for writing: No such file or directory
 --> script.dksh:1:9
  |
1 | echo hi > /nonexistent/file
  |         ^^^^^^^^^^^^^^^^^^^
```

### Capturing output and status

```dksh
var host = $(hostname)                       # string, trailing newline removed
var lines = @(printf 'a\nb c\n\nd\n')        # ["a", "b c", "", "d"]
print(len(lines))                            # 4

print(status(true), status(false), status(sh -c 'exit 7'))   # 0 1 7
var rc = status(grep -q nomatch /etc/passwd)
if (status(test -d /tmp) == 0) { print("tmp exists") }
print(status(no-such-command-xyz))           # 127   (status() never raises)
```

`$( )` and `@( )` hold one command list (pipelines with `|`, `&&`, `||`).
If the captured command fails, the failure is an error (except inside
`status()`, an `if`/`while` condition, or the left of `&&`/`||`).

`capture(cmd)` gives all three results at once, as a map with `out`, `err` and
`status`. Like `status()` it never raises for a failed command, and one
trailing newline is removed from each stream.

```dksh
var r = capture(ls /nonexistent)
if (r.status != 0) { print("ls said: ${r.err}") }
```

### Built-in commands

| Command | Meaning |
|---|---|
| `cd [dir]` | change directory; no argument = `$HOME`; `cd -` = previous; sets `env.PWD`/`OLDPWD` |
| `exit [n]` | exit with status `n` (default: last status) |
| `source file` | run a file in the current global scope |
| `set -e` `set +e` `set -x` `set +x` | stop at a failed command (the default) or go on; trace commands |
| `jobs` `fg [%n]` `bg [%n]` `wait [%n]` `disown [%n]` | job control (see Interactive use) |
| `kill [-s sig \| -sig] pid\|%n...`, `kill -l [n]` | send a signal (`TERM` unless given) to processes or jobs; `-0` only asks whether it is there |
| `exec cmd args...` | replace the shell with `cmd` |
| `history` | print the command history (records before `\|>`, with time, folder and status) |
| `type name...` | say whether a name is a function, builtin or file |
| `command name args...` | run the built-in or program, skipping functions; `command -v name` prints what would run (status 1 if nothing), `-V` describes it |
| `umask [mode]` | show or set the file creation mask (octal) |
| `ulimit [-HS] [-a] [-cdflmnstuv] [n\|unlimited]` | show or set resource limits (units as in bash; no flag sets both soft and hard) |
| `edit [file...]` | open files in `$VISUAL`, else `$EDITOR`, else Microsoft Edit (`msedit` or `edit`) |
| `help [name]` | documentation; a full screen on terminals with Kitty graphics, `--text` for plain text |

```dksh
cd /tmp
cd -                       # prints and returns to the previous directory
fn greet() { }
type ls cd greet           # ls is /usr/bin/ls ; cd is a builtin ; greet is a function
umask 027
```

A script stops at the first command whose failure nothing handles. `set +e`
turns that off from that line on, for the whole script, and `set -e` turns it
back on; `dksh +e script` starts with it off. `error()`, type errors and other
mistakes stop the script either way.

```dksh
set +e
false                      # the script goes on
rm /no/such/file
set -e
echo done                  # done
```

What `source` reads becomes part of the script, as with `. .\file` in pwsh:
its functions, variables and classes can be used afterwards.

```dksh
writeFile("lib.dksh", "var count = 1\nfn add(a, b) { return a + b }")
source lib.dksh
count += 1
print(add(count, 1))       # 3
```

The check before a script runs cannot know what the file holds. So after a
`source`, and inside the functions of a script that has one, a name the script
never declares is only reported when the line runs. Use `import` and `pub` to
keep names apart and checked.

Resolution order for the first word: user function, then built-in command,
then an executable found in `PATH` (or the path given if it contains `/`).
`command` skips the first step, so a function can wrap a command of its own
name:

```dksh
fn ls(...args) { command ls --color=auto @args }
```

---

## Errors

dksh errors are loud and tell you where they happened.

```
error: command failed with status 2: ls /nope
 --> backup.dksh:2:5
  |
2 |     ls $dir
  |     ^^^^^^^
  in backup()   called at backup.dksh:4   backup("/nope")
```

The message shows a failed command **as it ran**, after expansion and quoted
as `-x` quotes it; very long ones are shortened. Remember that this puts the
values of variables, secrets included, into error output.

Under the source line are the calls that led there, innermost first. Very deep
stacks are cut in the middle.

Errors and warnings are colored on a terminal. They are plain when standard
error is not a terminal, when `NO_COLOR` is set and not empty, or when `TERM`
is `dumb`. Control characters in messages are shown as escapes such as `\x1b`.

In a script:

- a command that **exits non-zero raises an error**, which stops the script
  unless it is caught;
- except when the command is the condition of `if` or `while`, the left side
  of `&&` or `||`, negated with `!`, or wrapped in `status(...)`;
- a pipeline fails if any command in it fails;
- at the interactive prompt, errors are reported and the prompt returns; the
  shell never exits because a command failed.

#### A function whose failure is looked at

In those same places, a function (or a sourced file) may fail like any command:
the first command that fails inside it **ends it there**, and that command's
status is the function's. Nothing after it runs, but `defer` and `finally` do.

```dksh
fn install() {
    defer echo "cleaning up"
    false                      # stands for a step that fails
    echo "not reached"
}

install || echo "install failed"
# cleaning up
# install failed
if ! install { print("still going") }
# cleaning up
# still going
print(status(install))
# cleaning up
# 1
```

Only a command's failure is taken this way, a command that cannot be found
included. `error()`, a type error, an index out of range and other mistakes
stop the script even after `||`. A failed command that you caught and raised again with
`error(e)` counts as `error()`.

This is about calling a function as a command. In an expression, as in
`if (install()) { }`, `||` joins two bools and a failed command inside is an
error: use `try`, or write `if install { }`.

### Error codes and help

Common mistakes carry a code, and a `help:` line when the fix is likely:

```
error[E0004]: command not found: ehco
 --> deploy.dksh:3:1
  |
3 | ehco starting
  | ^^^^
help: there is a command with a similar name: `echo`
more: dksh --explain E0004
```

`dksh --explain E0004` (or `help E0004`) shows the cause, a failing example and
the fixed one. A script reads the code from `e.errorCode`, which is `null` for
errors that have none, including those raised with `error()`.

Coming from bash, these are caught and answered:

| You typed | dksh |
|---|---|
| `if [ -f x ]; then ...; fi` | `if [ -f x ] { ... }` |
| `for f in a b; do ...; done` | `for (f in ["a", "b"]) { ... }` |
| `function f() { }`, `f() { }` | `fn f() { }` |
| `case $x in ... esac` | `switch (x) { ... }` |
| `x=1` | `var x = 1` |
| `export A=1`, `unset A` | `env.A = "1"`, `env.A = null` |
| `$((1 + 2))` | `${1 + 2}` |
| `${A:-x}` | `${env.A orelse "x"}` |
| `<<EOF` | `<<< """..."""` |
| `>&2` | `printErr("...")` |
| `` `cmd` `` (warning) | `$(cmd)` |
| `$1`, `$@`, `$#` (warning) | `${args[0]}`, `@args`, `${len(args)}` |

### try / catch / finally

```dksh
try {
    mkdir /root/forbidden
} catch (e) {
    print("failed:", e.message)
    print("at ${e.file}:${e.line}:${e.column}")
}
```

`e` is an object of one of these classes:

| Class | Raised by | Fields |
|---|---|---|
| `Error` | `error("text")` and the language itself | `message` `file` `line` `column` `stack` |
| `CommandError` | a failed or missing command, `$( )`, `subshell` | also `status` `argv` |
| `FileError` | `readFile` `readLines` `writeFile` `appendFile`, redirections | also `path` |

`stack` lists the active calls, innermost first. Each entry has `function`
(`"Class.method"` for a method, `"fn"` for an unnamed function, `null` for an
`import`) and the `file`, `line` and `column` it was called from. An error
prints as its message.

```dksh
try { error("boom") } catch (e) { print(e.message) }               # boom
try { false } catch (e) { print(e.status, e.argv) }                # 1 ["false"]
try { print(1 / 0) } catch (e) { print(e.message) }                # division by zero
try { readFile("/nope") } catch (e) { print(e.path) }              # /nope
```

`catch (e: Type)` takes only errors of that class and its subclasses. Several
may follow one another; the first that matches runs. `catch (e)` takes all and
comes last. An error that matches none goes on up.

Your own errors extend `Error`:

```dksh
class BadPort extends Error {
    var port = 0
    fn init(port) {
        super.init("bad port ${port}")
        self.port = port
    }
}

fn check(port) {
    if (port > 65535) { error(BadPort(port)) }
    return port
}

try {
    check(99999)
} catch (e: BadPort) {
    print(e.port, e.message)                  # 99999 bad port 99999
} catch (e: CommandError) {
    print("command failed:", e.status)
}
```

`error("message")` raises a plain `Error`; `error(obj)` raises your object.
Raising the caught object again inside its `catch` keeps the place it first came
from. An uncaught `CommandError` ends the script with its `status`.

`finally` runs however the body ends: success, a caught error, an uncaught
error, `return`, `break` or `continue`. `catch` is optional when there is a
`finally`; a `try` needs at least one of them.

```dksh
fn deploy(target) {
    mount $target /mnt/deploy
    try {
        rsync -a build/ /mnt/deploy/
        print("deployed")
    } finally {
        umount /mnt/deploy          # always runs, even if rsync failed
    }
}

fn early() {
    try { return "value" } finally { print("cleanup runs on return too") }
}
```

Errors propagate up through functions. An error raised inside `finally`
replaces the pending one.

### Exit status

- `exit(3)` or `exit 3` ends the script with status 3.
- An uncaught failed command ends it with **that command's status**.
- Any other uncaught error ends it with status 1 (syntax and name errors: 2).
- A command that cannot be found fails with status 127 (`permission denied`
  for a file that cannot be executed: 126), like any other failed command.

```dksh
exit(0)                       # explicit success
```

---

## Signals, cleanup and subshells

### trap

`trap(signal, fn)` registers a function that runs **between statements** when
the signal arrives (a long-running foreground command finishes first).
`trap("EXIT", fn)` runs when the shell exits, including after an error.

```dksh
const lock = "/tmp/myscript.lock"
writeFile(lock, str(sys.pid()))
trap("EXIT", fn(sig) { rm -f $lock })              # always remove the lock file
trap("INT", fn(sig) { print("interrupted"); exit(130) })
trap("USR1", fn(sig) { print("got", sig) })

kill(sys.pid(), "USR1")                                # got USR1
trap("USR1")                                       # reset to the default
```

- Signals: `HUP INT QUIT USR1 USR2 PIPE ALRM TERM CHLD CONT TSTP WINCH`, by
  name (with or without `SIG`) or by number. `KILL` and `STOP` cannot be trapped.
- The handler receives the signal name as a string.
- `trap(sig)` or `trap(sig, null)` restores the default.

`kill(pid, sig = "TERM")` sends a signal; a negative `pid` signals a process
group. The command `kill` also takes job numbers:

```dksh
sleep 10 &
kill %1
if ! wait { print("stopped it") }      # stopped it
kill -l 143                            # TERM
```
 `sleep(seconds)`, `time.now()` and `time.measure(fn)` help with timing:

```dksh
var secs = time.measure(fn() { sleep(0.25) })
print(secs >= 0.25)              # true
print(time.now().unix > 1700000000)        # true
```

### subshell

`subshell { ... }` runs the block in a forked child. `cd`, variable changes,
`env` changes and `exit` stay inside; the parent continues unchanged.

```dksh
var before = cwd()
subshell {
    cd /
    env.TEMP_VAR = "only here"
    print("inside:", cwd())      # inside: /
}
print(cwd() == before)           # true
print(env.TEMP_VAR)              # null
```

A non-zero status from the subshell raises
`subshell exited with status N`.

Used as a value, it gives what its `return` gives, or `null`:

```dksh
var count = 1
var found = subshell {
    cd /
    count = 2                     # changes only the child's copy
    return {"here": cwd(), "count": count}
}
print(found.here, found.count, count)    # / 2 1
```

The value is copied from the child, so only data can come back: `null`,
booleans, numbers, strings, lists, maps, datetimes, and members of an enum
declared outside the block. A function, object, class or sequence is an error
(return `collect(...)` of a sequence). `defer` and `finally` run in the child,
`exit 0` gives `null`, and a failure raises as above, with the child's own
message printed first.

It inherits the whole environment. Change `env` inside it to give the commands
there something else, or run one with an empty environment using
`env -i NAME=value command`.

---

## Classes

Classes are optional: a script that never uses `class` pays nothing for them.

```dksh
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

    fn toString() { return "Mount(${self.device})" }
}

var usb = Mount("/dev/sdb1", "/mnt/usb")
usb.mount()
print(str(usb))                      # Mount(/dev/sdb1)
```

- A class has **fields** (`var name = default`) and **methods** (`fn`).
  `self` is the instance inside methods.
- Calling the class name constructs an instance and runs `init` with the
  arguments, if there is one. Field defaults are evaluated for each instance.
- Fields not declared in the class cannot be added later; assigning to or
  reading an unknown field is an error.
- Objects are reference values compared by identity.
- `str(obj)` calls `obj.toString()` if the class defines it.

### Inheritance

Single inheritance with `extends` and `super`:

```dksh
class Base {
    var name = "base"
    fn init(name) { self.name = name }
    fn describe() { return "I am ${self.name}" }
}

class Child extends Base {
    var extra = 0
    fn init(name, extra) {
        super.init(name)            # required when the parent has init
        self.extra = extra
    }
    fn describe() {
        return super.describe() + " (extra ${self.extra})"
    }
}

var c = Child("kid", 7)
print(c.describe())                 # I am kid (extra 7)
print(isInstance(c, Base), isInstance(c, Child), isInstance(Base("x"), Child))
# true true false
```

- A method with the same name as a parent's method overrides it;
  `super.name(...)` calls the parent's version.
- A child that defines `init` must call `super.init(...)` if the parent has
  one. Leaving it out is a compile-time error.
- Redeclaring a parent's field in the child is an error.
- `isInstance(obj, Class)` is true for the class and every class that
  extends it.

---

## Modules

```dksh
# lib/disks.dksh
pub const version = "1.0"
const limit = 8                       # private
pub fn listDevices() { return ["sda", "sdb"] }
pub class Device {
    var name = ""
    fn init(n) { self.name = n }
}
```

```dksh
import "lib/disks" as disks
print(disks.version, disks.listDevices())       # 1.0 ["sda", "sdb"]
var d = disks.Device("sda")
print(d.name)                                    # sda
```

- `import` runs a file **once** and binds its `pub` declarations under the given
  name. `pub` goes before a top-level `const`, `fn`, `class` or `enum`; there is
  no `pub var`. Everything else is private to the file, and asking for it is an
  error.
- A module cannot be changed from outside.
- `import "x"` looks for the file `x`, then `x.dksh`, then `x/main.dksh`, so a
  library can be one file or a folder.
- A path containing `/` is first relative to the importing file's directory.
- Otherwise, and for a bare name (`import "utils" as u`), the search is
  `$XDG_DATA_HOME/dksh/lib` (default `~/.local/share/dksh/lib`),
  `/usr/local/share/dksh/lib`, then `/usr/share/dksh/lib`.

---

## Regular expressions

dksh uses [regex-zig](https://github.com/BearzRobotics/regex-zig). Each search
is **guaranteed linear time** in the length of the input, so a bad pattern can never hang the shell on a big file. The
price: no backreferences and no lookaround (they are rejected when the
pattern is compiled).

### Creating and using

```dksh
const kv = regex('^(?<key>\w+)\s*=\s*(?<value>.*)$', "m")

for (line in readLines("/etc/os-release")) {
    var m = kv.match(line)
    if (m != null) {
        print("${m.key} -> ${m.value}")
    }
}

if (env.HOME =~ '^/root') { print("running as root") }
```

Use single quotes for patterns, so backslashes need no doubling.

| Call | Returns |
|---|---|
| `regex(pattern, flags = "")` | a compiled regex; an invalid pattern is an error |
| `re.test(s)` | `bool` |
| `re.match(s)` | `null`, or a map: `0` is the whole match, `1`... the groups, named groups by name, plus `start` and `end` (in characters) |
| `re.matchAll(s)` | array of match maps |
| `re.replace(s, replacement, count = 0)` | string; `$1`, `${name}`, `$$` in the replacement refer to groups; a function receives the match map; `count = 0` replaces all |
| `re.split(s, limit = 0)` | array of strings |

```dksh
var m = regex('(\d+)-(\d+)').match("range 10-20 ok")
print(m[0], m[1], m[2], m.start, m.end)                   # 10-20 10 20 6 11
print(regex('\d+').matchAll("a1b22c333"))                 # three match maps
print(regex('(\w)(\d)').replace("a1 b2 c3", '$2$1'))      # 1a 2b 3c
print(regex('(\w)(\d)').replace("a1 b2 c3", '<${1}>', 2)) # <a> <b> c3
print(regex('\d').replace("a1b2", fn(m) { return "[" + m[0] + "]" }))   # a[1]b[2]
print(regex('\s*,\s*').split("a , b,c ,d"))               # ["a", "b", "c", "d"]
print(regex(',').split("a,b,c", 2))                       # ["a", "b,c"]
```

An unmatched optional group is `null` in the match map.

### Syntax

| Feature | Syntax |
|---|---|
| Literals, escapes | `a`  `\.`  `\n \t \r \f \v \a \e`  `\x41`  `\x{41}`  `\u{263A}` |
| Any character | `.` (not newline unless flag `s`) |
| Classes | `[abc]  [^a-z]  [a-c0-9_]`  `\d \D \w \W \s \S`  POSIX `[[:alpha:]] [[:^digit:]]` |
| Anchors | `^ $` (per line with flag `m`), `\A` start of text, `\z` end of text, `\b \B` word boundary |
| Quantifiers | `*  +  ?  {n}  {n,}  {n,m}`, lazy: `*?  +?  ??  {n,m}?` |
| Groups | `( )` capturing, `(?: )` non-capturing, `(?<name> )` named |
| Alternation | `a\|b` (leftmost alternative wins, like Perl) |

| Flag | Meaning |
|---|---|
| `i` | case-insensitive |
| `m` | `^` and `$` match at line boundaries |
| `s` | `.` matches newline |
| `x` | extended: whitespace and `# comments` in the pattern are ignored |
| `u` | Unicode: `\w \d \s \b` follow Unicode, `i` uses Unicode case folding, and `\p{..}` is available |

POSIX classes and escapes are ASCII unless the `u` flag is set. Matching
always works on whole UTF-8 characters: `.` matches `é` as one character. A
byte that is not valid UTF-8 (a file name can hold one) matches as one U+FFFD
character, so `.` and `[^x]` cover it.

The syntax is that of the Rust `regex` crate. Take care with these:

- Inside a class, `&&`, `--` and `~~` combine sets, and `[` opens a nested
  class. Write `\&`, `\-`, `\~` or `\[` for the character.
- `\<` and `\>` are the start and end of a word. Write `<` and `>` alone.
- A literal `{` is written `\{`.
- Inline flags such as `(?i)` work too.

```dksh
print(regex('^\p{Lu}', "u").test("Ä"), regex('^\p{Lu}', "u").test("ä"))   # true false
print(regex('\p{Greek}+', "u").match("abc αβγ def")[0])                    # αβγ
print(regex('\w+', "u").match("naïve!")[0], regex('\w+').match("naïve!")[0])   # naïve na
print(regex('hello', "i").test("HeLLo"))                                   # true
print(regex('^b', "m").test("a\nb"), regex('a.b', "s").test("a\nb"))       # true true
var phone = regex('(\d{3}) - (\d{4})   # area, number', "x")
print(phone.match("call 555-1234")[2])                                     # 1234
```

`\p{L}`, `\p{Lu}`, `\p{Nd}` match general categories and `\p{Greek}`,
`\p{Cyrillic}`, `\p{Han}` scripts (Unicode 18.0). `\P{..}` negates.

### Errors

Unsupported or invalid patterns fail with a pointer into the pattern:

```
error: invalid regex: backreferences are not supported (patterns must run in linear time)
  pattern: (a)\1
              ^^
```

---

## Formatted output

`print(a, b, ...)` writes its arguments separated by spaces plus a newline,
`write(...)` the same without the newline, and `printErr(...)` to standard
error.

Values are formatted where they stand, inside the string: `${value:spec}`,
with printf's codes after the `:`. It works in strings and in a command's words.

```dksh
var price = 3.5
var name = "né"
print("a", 1, true, [1, 2])              # a 1 true [1, 2]
print("${price:.2f} euros")              # 3.50 euros
print("[${42:5}][${42:-5}][${42:05}]")   # [   42][42   ][00042]
print("[${name:-8}][${name:8}]")         # [né      ][      né]
print("${255:x} ${255:#x} ${5:b} ${8:o} ${42:+}")   # ff 0xff 101 10 +42
write("no newline: ")
print("done")                            # no newline: done
echo "${price:8.3f}|"                    #    3.500|
```

| Part of the spec | Meaning |
|---|---|
| `-` | align left (needs a width); otherwise values align right |
| `+`, space | a sign, or a space, before a positive number |
| `0` | pad a number with zeros |
| `#` | `0x`, `0b` or `0` before `x`, `b` or `o`; keep `g`'s zeros |
| a number | the least width, in terminal columns, as `width()` counts |
| `.` and a number | digits after the point (`f`, `e`), significant digits (`g`), or the most characters of text |
| type | `d i u` whole, `x X` hex, `o` octal, `b` binary, `f F e E g G a A` floating, `c` one character, `s` text |

The type letter may be left out: an int is `d`, a float with a precision is
`f` (`${price:.2}`), anything else is text. A float with only a width prints as
usual, aligned. An int with a precision needs a letter (`${n:.2f}`).

A spec that is not one, or does not fit the value, is an error: before the
script runs when the value is written there (`${"x":d}`), else when it runs.
Widths are at most 1000. There is no `*` for a width held in a variable.

The expression comes first and keeps its own colons, so
`${ok ? 1 : 2:03}` formats the chosen number.

### If you know Python f-strings

| Python | dksh |
|---|---|
| `f"{price:.2f}"` | `"${price:.2f}"` |
| `f"{n:5}"`, `f"{n:05}"` | `"${n:5}"`, `"${n:05}"` |
| `f"{name:<8}"` | `"${name:-8}"` |
| `f"{name:>8}"`, `f"{name:8}"` | `"${name:8}"` (text aligns right unless `-`) |
| `f"{n:x}"`, `f"{n:#b}"` | `"${n:x}"`, `"${n:#b}"` |
| `f"{{literal}}"` | `"{literal}"` (braces are ordinary; `\$` for a literal `$`) |

Python's `^` (centre), `,` (thousands) and `%` types do not exist.

The program `printf` is still there for command mode (`printf '%s\n' @list`).
The functions `printf` and `sprintf` are gone.

---

## Standard library reference

Common functions are global. The rest are in groups: `path`, `json`, `toml`,
`yaml`, `xml`, `zsv`, `time`, `math`, `sys`, `cli`, `bytes`, `term` and `ui`. A variable with a group's name
hides the group; `dksh -n` warns about that. Everything else, such as listing,
copying and deleting files, is a command.

### Output and input

| Function | Description |
|---|---|
| `print(...)` | write arguments separated by spaces, plus a newline |
| `printErr(...)` | same, to standard error |
| `write(...)` | like `print`, with no newline (see Formatted output) |
| `input(prompt = "")` | read a line from standard input (`null` at end of input) |
| `term.readPassword(prompt = "")` | like `input` with terminal echo off |
| `readLines(path = "-")` | lines of a file, or of standard input for `"-"` |
| `readStdin()` | all of standard input as a string |

```dksh
for (line in readLines("/etc/hosts")) { if (line =~ '^127') { print(line) } }
```

#### Reading input

These take the place of bash's `read`.

| bash | dksh |
|---|---|
| `read -p "Name? " name` | `var name = input("Name? ")` |
| `read -s -p "Password: " pw` | `var pw = term.readPassword("Password: ")` |
| `while read line; do ... done` | `for (line in readLines()) { ... }` |
| `all=$(cat)` | `var all = readStdin()` |

```dksh
var name = input("Name? ")             # null if the input has ended
if (name != null) { print("hello ${name}") }

for (line in readLines()) {            # e.g. ls | dksh script.dksh
    print("got ${line}")
}
```

To handle lines as they arrive, before the input ends, loop on `input`:

```dksh
while (true) {
    var line = input()
    if (line == null) { break }
    print(line)
}
```

### Types and conversion

| Function | Description |
|---|---|
| `type(v)` | `"null" "bool" "int" "float" "string" "array" "map" "fn" "regex" "class" "enum" "datetime" "group" "module"`, or the class or enum name |
| `int(v)` | from float (truncates), bool, or string (`"42"`, `"0x1f"`, `"1_000"`); else error |
| `int(text, base)` | digits in base 2 to 36, without a prefix: `int("af", 16)` |
| `float(v)` | from int or string |
| `str(v)` | text form; calls `toString()` on objects |
| `bool(v)` | `false` for `null`, `false`, `0`, `0.0`, `""`, `[]`, `{}`; otherwise `true` |
| `isInstance(obj, Class)` | true if `obj` is an instance of `Class` or a subclass |

### Collections

| Function | Description |
|---|---|
| `len(v)` | length of a string (characters), array or map |
| `push(arr, v)` | append (returns `null`) |
| `pop(arr)` | remove and return the last element (error if empty) |
| `insert(arr, i, v)` | put `v` before position `i`; `len(arr)` appends, negative counts from the end |
| `remove(arr, i)`, `remove(map, key)` | remove and return an item (`null` for a missing key) |
| `indexOf(v, x)` | position of the first `x` in an array, or of a substring (in characters); `null` if absent |
| `keys(map)`, `values(map)` | arrays of keys / values, in order |
| `sort(arr, cmp = null)` | new sorted array; default order for numbers, strings or datetimes; `cmp(a, b)` returns a negative, zero or positive int |
| `map(arr, fn)` | new array of `fn(x)` for each element; on a sequence, a lazy sequence |
| `filter(arr, fn)` | elements for which `fn(x)` is `true`; on a sequence, a lazy sequence |
| `collect(v)` | all items of a sequence as an array (a copy, for an array) |

### Strings

| Function | Description |
|---|---|
| `substr(s, start, length)` | `length` characters from `start`; negative `start` counts from the end |
| `chars(s)` | array of the characters |
| `width(s)` | columns the string takes on a terminal |
| `bytes.len(s)`, `bytes.slice(s, start, length)` | like `len` and `substr`, counting bytes |
| `split(s, sep)` | array of pieces; `sep = ""` splits into characters |
| `join(arr, sep)` | pieces joined with `sep` (elements converted to text) |
| `trim(s)` | strip leading and trailing whitespace |
| `startsWith(s, p)`, `endsWith(s, p)`, `contains(s, sub)` | tests |
| `replace(s, old, new)` | replace every occurrence (`old` must not be empty) |
| `upper(s)`, `lower(s)` | ASCII case conversion |
| `shellQuote(s)` | `s` as one word that `sh` and dksh both read back unchanged |

```dksh
print(split("a,b,c", ","), join(["x", 1, true], "-"), trim("  pad \n"))
# ["a", "b", "c"] x-1-true pad
print(replace("a.b.c", ".", "/"), upper("MiXed"), shellQuote("it's a file"))
# a/b/c MIXED 'it'\''s a file'
```

### Files and paths

| Function | Description |
|---|---|
| `exists(p)`, `isFile(p)`, `isDir(p)` | tests; they follow a symbolic link, so a broken one does not exist |
| `isLink(p)` | is `p` itself a symbolic link |
| `path.type(p)` | what `p` itself is, see below; `null` when there is nothing |
| `readFile(p)` | whole file as a string (error if unreadable) |
| `writeFile(p, s)`, `appendFile(p, s)` | write or append |
| `glob(pattern)` | sorted array of matching paths (empty if none; no error) |
| `cwd()` | current directory |
| `path.base(p)`, `path.dir(p)` | `path.base("/usr/lib/libc.so")` is `libc.so`, `path.dir` is `/usr/lib` |
| `path.join(a, b, ...)` | parts joined with one `/`; empty parts are skipped, and a later `/` does not start over |
| `path.short(p)` | replace the home directory prefix with `~` |

In an `if`, ask about the link first when it matters:

```dksh
var p = "/dev/null"
if (isLink(p)) { print("symlink") }
else if (isDir(p)) { print("directory") }
else if (isFile(p)) { print("file") }
else if (exists(p)) { print("something else") }
else { print("missing") }                         # something else
```

`path.type` answers all of it at once, which suits `switch`:

```dksh
var p = "/dev/null"
switch (path.type(p)) {
    "file" => { print("file") }
    "dir" => { print("directory") }
    "link" => { print("symlink") }
    "blockDevice", "charDevice" => { print("device node") }    # this one
    "pipe", "socket" => { print("pipe or socket") }
    else => { print("missing") }
}
```

The programs `test` and `[` ask the same things (`test -b p`, `-c`, `-p`, `-S`,
`-L`, `-x`, `-s`) and are written without parentheses: `if test -x $p { }`.

### System and control

| Function | Description |
|---|---|
| `exit(status = 0)` | end the script |
| `error(message)`, `error(obj)` | raise an error (see Errors) |
| `pipeStatus()` | status of each step of the last pipeline |
| `assert(cond, message = null)` | raise an error unless `cond` is `true` |
| `breakpoint()` | stop in the debugger here (see Debugging a script) |
| `kill(pid, sig = "TERM")`, `sleep(seconds)`, `trap(sig, fn)` | see Signals above |
| `term.expandPrompt(template)` | what `PS1` would show for a template (see The prompt) |
| `status(cmd)`, `capture(cmd)` | (special forms) run a command; see Capturing output and status |
| `sys.hostName()`, `sys.pid()` | host name, process id of the shell |
| `sys.user()` | map with `name`, `uid`, `gid`, `home` and `groups` (names) |
| `sys.scriptDir()` | absolute directory of the file the call is written in; `null` at the prompt and in `-c` |

```dksh
if ("sudo" in sys.user().groups) { print("may use sudo") }
var data = path.join(sys.scriptDir(), "data.toml")     # a file beside the script
```

### Terminal screens

`term` writes to the terminal and reads keys; `ui` draws widgets, which work on
any terminal. `help term`, `help ui` and
[dksh-terminal](manpages/dksh-terminal.md) describe every function.

```dksh
if (term.isTerminal()) {
    var i = ui.menu(["start", "stop"], {title: "Service"})   # index, or null
    term.screen(fn() {
        ui.box({width: 30, height: 5, title: "Choice"})
        ui.label({x: 2, y: 2, width: 26, text: "you chose ${i}"})
        term.readKey()
    })
}
```

`term.screen` puts the terminal back however the function ends: return, error,
`exit`, Ctrl-C, a signal, or Ctrl-Z (and sets it up again afterwards).

Pictures use the Kitty graphics protocol. Ask first, and give your own text
where there are none:

```dksh
if (term.hasGraphics()) {
    term.image(readFile("logo.png"), {rows: 8})
} else {
    print("MyProgram")
}
```

The rest of the protocol is there too: transfer by file or shared memory,
image numbers, placements next to others, pictures placed with text cells
(`term.placeholder`), every way of deleting, and animation. What the terminal
refuses is an error. Ghostty lacks animation and relative placements; see
[dksh-terminal](manpages/dksh-terminal.md) for each feature.

`term.level()` says whether to draw at all: `"graphics"`, `"screen"` or
`"text"` (a pipe, a `dumb` terminal, or `DKSH_TERM_LEVEL=text`). Cursor, colors
and keys follow the terminfo entry for `TERM`.

```dksh
if (term.level() == "text") {
    print("plain output")
}
```

Strings given to `ui` and `term.write` cannot control the terminal, so file
names and other people's text are safe to draw. `print` does not filter them.

### Math

| Function | Description |
|---|---|
| `math.min(a, b, ...)`, `math.max(...)` | smallest or largest of the arguments, or of one array |
| `math.abs(n)` | absolute value |
| `math.floor(x)`, `math.ceil(x)`, `math.round(x)` | an `int`; `round` goes away from zero at a half |
| `math.random()` | float from 0 up to 1 |
| `math.random(n)`, `math.random(a, b)` | int from 0 (or `a`) up to, not including, `n` (or `b`) |
| `math.hex(n, bits?)`, `math.oct`, `math.bin` | text with prefix; with `bits`, padded and two's complement |

```dksh
print(math.hex(175), math.oct(175), math.bin(175))   # 0xaf 0o257 0b10101111
print(math.bin(-1, 8), math.hex(-175))               # 0b11111111 -0xaf
```

### Dates and times

A `datetime` is one of the four kinds TOML has: with an offset
(`2026-12-07T09:30:00-07:00`), local date and time, local date, or local time.

| Function | Description |
|---|---|
| `time.now()` | this moment, with the local offset |
| `time.at(seconds)` | the moment so many seconds after 1970 |
| `time.parse(text)` | any of the four forms above |
| `time.format(format = "%Y-%m-%d %H:%M:%S", when = now)` | text via `strftime` conversions; `when` is a datetime or seconds |
| `time.measure(fn)` | run `fn()` and return the seconds it took, a float |

Fields: `year month day hour minute second nanosecond offset` (minutes),
`weekday`, `unix` (seconds). A part the value does not have is `null`.
Datetimes compare with `< <= > >=`; `a - b` is seconds; `a + n` and `a - n`
move by seconds (a date only by whole days). `TZ` and `/etc/localtime` are
honored.

```dksh
var due = time.parse("2026-12-31")
print(due.weekday, due - 86400)            # Thursday 2026-12-30
var start = time.now()
sleep(0.2)
print(time.now() - start >= 0.2)           # true
print(time.format("%A, %B %-d %Y"))        # Monday, December 7 2026
```

`time.format` accepts `%Y %y %C %m %d %e %H %I %k %l %M %S %p %P %A %a %B %b %h
%j %u %w %U %W %V %G %Z %z %s %F %T %R %D %c %x %X %n %t %%`, plus `%-d` style
flags to drop padding.

### JSON, TOML, YAML and XML

The four groups work the same way.

| Function | Description |
|---|---|
| `json.parse(s)`, `toml.parse(s)` | text to values; errors say where |
| `json.stringify(v, indent = 0)` | `indent` 1-16 pretty-prints; functions, objects and NaN are errors |
| `toml.stringify(map)` | a TOML document; a `null` entry is left out |
| `json.load(path)`, `toml.load(path)` | read a file |
| `json.save(path, v, indent = 2)`, `toml.save(path, map)` | write a file |

```dksh
var cfg = json.parse('{"name": "dksh", "tags": ["shell", "zig"], "port": 8080}')
print(cfg.name, cfg.tags[1], cfg.port + 1)         # dksh zig 8081
cfg.debug = true
print(json.stringify(cfg))
# {"name":"dksh","tags":["shell","zig"],"port":8080,"debug":true}
try { json.parse('{"a": }') } catch (e) { print(e.message) }
# invalid JSON at character 6: unexpected character
```

```dksh
var app = toml.load("app.toml")
app.server.port = 8080
toml.save("app.toml", app)          # the file's comments stay
```

- JSON objects and TOML tables become maps with their key order. TOML dates and
  times become `datetime` values; in JSON they are written as strings.
- `save` writes a new file beside the old one and renames it over it, so a
  failed write leaves the old file whole. Permissions are kept, and a symbolic
  link stays a link.
- `toml.save` on an existing file changes only what differs: comments stay, and
  with no differences the file is not touched. Comments inside arrays and inline
  tables are lost, and layout is tidied (spacing, number style). A file that is
  not valid TOML is not overwritten.

**YAML** (`yaml.parse`, `stringify`, `load`, `save`) holds one document. Keys
become strings, aliases become copies (with a limit, so a small file cannot
expand without end), and numbers too large for dksh stay strings. `yaml.save`
keeps comments like `toml.save`. Because aliases load as copies, changing one
of them, or what they name, changes only that place: an alias that would now
say something else is written out in full. If it cannot write what you asked
without changing something else, it raises a `FileError` and leaves the file.

**XML** is not records, so an element is a map:

```dksh
var doc = xml.parse('<hosts><host name="a">up</host></hosts>')
print(doc.tag, doc.content[0].attrs.name, doc.content[0].content[0])   # hosts a up
print(xml.stringify({tag: "note", attrs: {id: 1}, content: ["a < b"]}))
# <note id="1">a &lt; b</note>
```

`content` holds elements and strings. Comments, the DOCTYPE and space between
elements are dropped, so `xml.save` replaces a file without them. External
entities are never read; nesting is limited to 128 levels and a document to
16 MiB.

### zsv: CSV with types

[zsv](https://codeberg.org/jangorecki/zsv) is CSV whose header row also says
what each column holds. The rows are ordinary CSV, so any CSV reader still
reads the file; it only sees long column names.

```dksh
var sales = [
    {id: 1, year: 2024, total: 2.5},
    {id: 2, year: 2025, total: null},
    {id: 4, year: 2025, total: 4},
]
zsv.save("sales.zsv", sales, {index: "id", partition: "year"})
cat sales.zsv
# id~u8-index~0~zsv,year~u16-partition{2024@0|2025@11},total~f64
# 1,2024,2.5
# 2,2025,
# 4,2025,4

for (r in zsv.load("sales.zsv", {partition: 2025})) {
    print(r.id, r.total)
}
# 2 null
# 4 4.0
```

The fields come back as numbers, not text, and an empty one as `null`.

Reading gives each field its column's type: a whole number for `u8` to `i128`,
a float for `f32` and `f64`, `true` or `false` for `bool`, text otherwise. An
empty field is `null` and `""` is an empty string. A field that is not of its
column's type is an error naming the line. An integer too large for dksh stays
a string of its digits. A header without the `~zsv` mark is read as plain CSV.

| Function | Description |
|---|---|
| `zsv.load(path, options)`, `zsv.parse(text, options)` | records |
| `zsv.stringify(records, options)`, `zsv.save(path, records, options)` | a zsv file; `save` replaces the file |
| `zsv.schema(path)` | what the header says: `columns` (`name`, `type`, `index`, `partitions`), `separator`, `rowPerLine`, `time`, `md5` |
| `from("zsv")`, `to("zsv")` | the same in a pipeline, with no options |

Reading options:

| Option | Meaning |
|---|---|
| `partition` | a value, or a list of them: only those rows. `load` reads only the header and those parts of the file |
| `dense` | where the index skips numbers, put in rows that are all `null` |
| `check` | also verify the index, the partition map, the row-per-line mark and the checksum |

Writing chooses each type from the values: the narrowest integer type, else
`f64`, else `bool`, else `str`. Datetimes, lists and maps are written as text
in a `str` column. Options:

| Option | Meaning |
|---|---|
| `types` | a map of column name to type, such as `{date: ""}` for none declared |
| `detect` | also read numbers and booleans out of strings, as when converting CSV |
| `index` | an integer column whose values grow from row to row |
| `partition` | a column to group by; rows with the same value are brought together |
| `rpl`, `ts`, `md5` | add "every row is one line", the time written, a checksum of the rows |
| `sep` | another separator than `,` |

```dksh
# Convert a CSV file, letting zsv find the types.
writeFile("data.csv", "n,name\n1,a\n")
zsv.save("data.zsv", readFile("data.csv") |> from("csv"), {detect: true, md5: true})
```

An edit by hand can leave a partition map or checksum wrong: load with `check`
to find out, and `zsv.save` the records again to rebuild them.

### Script arguments: `cli.parse`

```dksh
var opts = cli.parse({
    days:    {short: "n", default: 7, help: "age in days"},
    dryRun:  {default: false, help: "change nothing"},
    exclude: {short: "x", type: "list", help: "skip a name"},
}, {about: "Remove old logs."})

if (opts.debug) { printErr("days: ${opts.days}") }
for (dir in opts.args) { echo $dir }
```

Run as `clean.dksh -n 30 --dry-run -x a -x b /var/log`.

- Each option may have `short`, `default`, `help`, `required` and `type`
  (`"bool"`, `"int"`, `"float"`, `"string"`, `"list"`, `"datetime"`). Without
  `type` it follows the default; without either it is a string.
- The long name is the key, with `dryRun` written `--dry-run`.
- `--days 30`, `--days=30`, `-n 30` and `-n30` are the same; flags can be
  grouped (`-vx`); `--` ends the options.
- Every script gets `-h`, `--help` and `-d`, `--debug`; `-h` and `-d` cannot be
  reused. `--debug` only sets `opts.debug`.
- Other arguments are in `opts.args`.
- `--help` prints the help and exits 0. A mistake on the command line prints a
  message and exits 2.
- Settings: `about`, `name` (default: the script's file name), `args` (default:
  `args`).

---

## Interactive use

Run `dksh` in a terminal. The prompt, line editor, history and completion
are built in; there is no readline dependency.

### Editing keys

| Keys | Action |
|---|---|
| Ctrl-A / Ctrl-E, Home / End | start / end of line (End at the end accepts the suggestion) |
| Ctrl-B / Ctrl-F, Left / Right | back / forward one character (Right at the end accepts the suggestion) |
| Alt-B / Alt-F, Ctrl-Left / Ctrl-Right | back / forward one word |
| Ctrl-D | delete the character under the cursor; **on an empty line, exit** |
| Backspace, Ctrl-H, Delete | delete backwards / forwards |
| Ctrl-K | kill to end of line |
| Ctrl-U | kill to start of line |
| Ctrl-W, Alt-Backspace | kill the previous word |
| Alt-D | kill the next word |
| Ctrl-Y | paste the last killed text |
| Ctrl-T | swap the characters around the cursor |
| Ctrl-L | clear the screen |
| Ctrl-C | cancel the current line |
| Up / Down, Ctrl-P / Ctrl-N | previous / next history entry; with text already typed, only entries that **start with it**; each command once |
| Ctrl-R | search the history (see History) |
| Tab | complete; again to choose from a list |
| Enter | run the line; if a brace, quote or parenthesis is unclosed, continue on the next line |

Multi-line input just works:

```
u@host ~ > if (true) {
...   print("multi-line")
... }
multi-line
```

### Tab completion

When several things fit, Tab adds what they share and a second Tab lists them
under the line. Tab and the arrow keys move through the list, Enter takes the
marked one, Escape leaves the line as it was, and typing on takes it and goes on.

- **Command position:** keywords, builtins, functions, variables, standard
  library functions and executables in `PATH`.
- **Argument position:** files and directories, quoted correctly when they
  contain spaces; `~/` is understood.
- **After `$` or inside `${`:** variable names.
- **After a dot on a variable:** fields and methods of maps and objects, and
  the methods of regexes.
- **Common commands:** `mount` (devices and fstab entries, types after `-t`),
  `umount` (what is mounted), `systemctl` (commands, then unit names), `kill`
  (jobs, your processes by number or name, signals after `-`), `ssh` (hosts from
  `~/.ssh/config` and `known_hosts`, not hashed ones) and `git` (commands, then
  branches and tags). These also work after `sudo`.
- **Options and subcommands** of other programs come from their `--help`.
- **Per-command completion:** define `fn complete_<command>(words, word)` that
  returns an array of candidate strings. `words` holds the command's words
  typed so far and `word` the one being completed. Return `null` to fall back
  to file names. Characters in the command name other than letters, digits
  and `_` become `_`.

```dksh
fn complete_deploy(words, word) {
    if (len(words) == 1) { return ["staging", "production", "preview"] }
    if (words[1] == "staging") { return ["--dry-run", "--force"] }
    return null
}
# Now:  deploy st<Tab>  ->  deploy staging
#       deploy staging -<Tab><Tab>  lists --dry-run --force
```

**Reading `--help` runs the program** when you press Tab, so dksh does that only
for a compiled program (and `pip` and `npm`) in `/usr/bin`, `/bin`, `/usr/sbin`,
`/sbin`, `/usr/local/bin` or `/usr/local/sbin` that only root can change. It
gets no input, terminal or display and one second, and `shutdown`, `reboot`,
`mkfs` and the like are never run. `env.DKSH_COMPLETE_HELP = "off"` turns it off.

### Suggestions and colors

A grey **suggestion** from your history follows the cursor; Right, End or
Ctrl-E accepts it. Syntax colors: command words are green when they resolve
to a function, builtin or executable and red when they do not; stages after
`|>` are magenta; keywords are blue, quoted text yellow, `$variables` cyan,
comments grey. Set `NO_COLOR` (or use `TERM=dumb`) to turn both off.

`DKSH_COLORS` changes the colors, the way `LS_COLORS` does for `ls`:

```dksh
env.DKSH_COLORS = "command=32:stage=35:missing=31:keyword=34:string=33"
```

| Name | Colors | Usually |
|---|---|---|
| `command`, `missing` | a command word that resolves, or does not | `32`, `31` |
| `stage` | a stage after `|>` | `35` |
| `keyword`, `string`, `variable`, `comment` | as named | `34`, `33`, `36`, `90` |
| `suggestion` | the history suggestion | `90` |
| `error`, `warning`, `location` | messages | `1;31`, `1;33`, `1;34` |
| `heading`, `directory`, `link` | tables | `1`, `1;34`, `36` |

A value is the numbers of an SGR sequence, such as `1;31` or `38;5;208`; an
empty value means no color. Anything else is ignored, so the variable cannot
send the terminal other sequences. `NO_COLOR` turns all of it off.

### The prompt

dksh offers two ways to set the prompt, and you can mix them.

**1. `PS1` and `PS2` with bash escapes.** Set `env.PS1` (or `var PS1`) in your
`dkshrc.dksh`. `PS2` is the continuation prompt shown while a brace, quote or
parenthesis is open (default `... `). A `PS1` exported by a parent shell is
honored too.

```dksh
env.PS1 = '\[\e[32m\]\u@\h\[\e[0m\]:\[\e[34m\]\w\[\e[0m\]\$ '
env.PS2 = '> '
env.PROMPT_DIRTRIM = "3"       # show at most the last 3 directories in \w
```

Use **single quotes** so the backslashes and `$` reach the prompt code
unchanged.

| Escape | Expands to |
|---|---|
| `\u` | user name |
| `\h`, `\H` | host name up to the first dot / the full host name |
| `\w` | working directory, with the home directory as `~` (see `PROMPT_DIRTRIM`) |
| `\W` | basename of the working directory (`~` in your home) |
| `\$` | `#` for root, `$` otherwise |
| `\t`, `\T` | time `HH:MM:SS`, 24-hour / 12-hour |
| `\@`, `\A` | time `HH:MM AM/PM` / `HH:MM` |
| `\d` | date, like `Sat Oct 31` |
| `\D{format}` | time with any `time.format()` format: `\D{%Y-%m-%d %H:%M}` (empty braces: `%H:%M:%S`) |
| `\j` | number of jobs the shell is managing |
| `\!` | history number of this command |
| `\#` | command number of this command in the session |
| `\?` | **dksh extension:** exit status of the previous command |
| `\s`, `\v`, `\V` | `dksh`, the version as `major.minor`, the full version |
| `\l` | name of the terminal device |
| `\n`, `\r`, `\a`, `\e` | newline, carriage return, bell, escape character |
| `\nnn` | the character with that octal code |
| `\\` | a backslash |
| `\[`, `\]` | start/end of a run of non-printing characters (colors); they take no width on the line |

After the escapes are expanded, dksh string interpolation runs, so a prompt
can compute anything:

```dksh
env.PS1 = '\w ${status(test -w .) == 0 ? "" : "[ro] "}$(git branch --show-current 2>/dev/null) \$ '
env.PS1 = '[\?] ${env.USER}@\h > '
```

`${expr}` is any dksh expression, `$name` a variable, `$(cmd)` command
output. If the template cannot be evaluated (an undefined name, a syntax
error), dksh prints one error and shows the template as it is, so you always
get a prompt.

**2. A `prompt()` function.** If you define `fn prompt()`, it wins over `PS1`.
It returns the whole prompt string and may use any code. Escape sequences in
the returned string take no width. Use `term.expandPrompt()` inside it to reuse the
escapes:

```dksh
fn prompt() {
    var branch = $(git branch --show-current 2>/dev/null)
    var tag = branch == "" ? "" : " (${branch})"
    return term.expandPrompt('\[\e[36m\]\w\[\e[0m\]') + tag + " > "
}
```

`term.expandPrompt(template)` returns what `PS1` would show for a template, which
also makes a prompt easy to preview:

```dksh
print(term.expandPrompt('\u@\h:\w\$ '))      # dakota@box:~/src$
```

**`precmd()`.** If you define `fn precmd()`, it runs before every prompt,
like bash's `PROMPT_COMMAND`. Use it to set the window title or refresh data
the prompt shows:

```dksh
fn precmd() {
    write("\e]0;${path.short(cwd())}\e\\")          # terminal title (OSC 0, ST-terminated)
}
```

**`preexec(cmd)`.** If you define `fn preexec(cmd)`, it runs right after you
press Enter and before the command starts; `cmd` is the exact line you typed
(a multi-line command arrives as one string with newlines). It does not run
for empty lines, for commands inside scripts or functions, or for commands
run by other hooks. If it raises an error, the error is reported and the
command still runs. Together with `precmd` it makes timing a command easy:

```dksh
var started = null
fn preexec(cmd) { started = time.now() }
fn precmd() {
    if (started != null) {
        var secs = time.now() - started
        started = null
        if (secs > 2.0) { printErr("took ${secs:.1f}s") }
    }
}
```

Or show the running command in the terminal title:

```dksh
fn preexec(cmd) { write("\e]0;${cmd}\e\\") }
```

If no `PS1` or `prompt` is defined, the default is `user@host dir > `
(`#` instead of `>` for root).

### Startup files

| File | Read by |
|---|---|
| `/etc/dksh/profile.dksh` | login shells |
| `$XDG_CONFIG_HOME/dksh/profile.dksh` (default `~/.config/dksh/`) | login shells |
| `/etc/dksh/dkshrc.dksh` | interactive shells |
| `$XDG_CONFIG_HOME/dksh/dkshrc.dksh` | interactive shells |

Scripts read none of these. dksh never reads `/etc/profile` (it is `sh`
syntax); systems that use dksh as a login shell ship `/etc/dksh/profile.dksh`
instead. Example `~/.config/dksh/dkshrc.dksh`:

```dksh
env.EDITOR = "vi"
env.PATH = "${env.HOME}/bin:${env.PATH}"

fn ll(dir = ".") { ls -la $dir }
fn mkcd(dir) { mkdir -p $dir; cd $dir }
fn up(n = 1) {
    var p = ""
    for (var i = 0; i < n; i++) { p = p + "../" }
    cd $p
}

fn prompt() { return "${path.short(cwd())} > " }
```

There are no aliases; functions do the same job and take arguments:
`ll /etc`, `mkcd a/b/c`, `up 2`. What an alias such as `ls='ls --color=auto'`
does is written `fn ls(...args) { command ls --color=auto @args }`.

### History

Every command is appended to `$XDG_STATE_HOME/dksh/history` (default
`~/.local/state/dksh/history`) as it runs, so sessions share it. The
`history` command prints it, and `history git push` only the lines holding both
words. Each command is saved with its time, folder and exit status, which
`history |> ...` gives as `time`, `dir` and `status`.

**Ctrl-R** lists matches under the prompt, newest first, each command once.
Type words in any order; scattered letters (`gco` for `git checkout`) match
too, after whole words.

| Key | Action |
|---|---|
| Up / Down, Ctrl-R | choose |
| Enter | run the line |
| Tab | put it on the prompt to edit |
| Ctrl-D | only commands run in this folder |
| Ctrl-S | only this session's |
| Ctrl-O | only those that succeeded |
| Esc, Ctrl-G, Ctrl-C | cancel |

### Job control

- Every pipeline runs in its own process group; the foreground job owns the
  terminal.
- **Ctrl-C** ends the command you typed, not the shell: the program running
  and any loop or function around it. `defer` and `finally` still run, `catch`
  does not take it, and the status is 130. A `trap("INT", ...)` takes it
  instead.
- **Ctrl-Z** stops the foreground job. Inside a loop or function that stops
  only the program running at that moment (`fg` brings it back); the loop goes
  on to its next step. Ctrl-C ends the loop.
- `jobs` lists jobs; `fg [%n]` and `bg [%n]` resume one in the foreground or
  background; `wait [%n]` waits; `disown [%n]` forgets one; `kill %n` signals
  one.
- When a background job finishes, the shell reports it before the next prompt.
- In scripts job control is off: Ctrl-C ends the script, and `&` just runs the
  command in the background.

```
u@host ~ > sleep 100
^Z
[1]+  Stopped    sleep 100
u@host ~ > bg
[1]+  Running    sleep 100
u@host ~ > jobs
[1]+  Running    sleep 100
u@host ~ > fg
sleep 100
^C
u@host ~ >
```

---

## Using dksh as your login shell

dksh is a single static binary, so it can be a login shell even when
`/usr/lib` is damaged. To try it safely:

```sh
# 1. install the binary and the default startup files
sudo install -m 755 zig-out/bin/dksh /usr/bin/dksh
sudo mkdir -p /etc/dksh
sudo cp zig-out/share/dksh/profile.dksh /etc/dksh/profile.dksh
sudo cp zig-out/share/dksh/dkshrc.dksh  /etc/dksh/dkshrc.dksh   # optional

# 2. register it as a valid login shell
echo /usr/bin/dksh | sudo tee -a /etc/shells

# 3. test BEFORE changing your shell: a login session as a throwaway user
sudo useradd -m -s /usr/bin/dksh dkshtest
sudo su - dkshtest                    # interactive login
sudo su - dkshtest -c 'echo $PATH'    # non-interactive login
ssh dkshtest@localhost 'echo ok'      # remote command

# 4. only then
chsh -s /usr/bin/dksh
```

Keep a second root session (or a root account with bash) open while you test,
and note `chsh -s /bin/bash` is the way back.

**What runs when:**

| How it starts | Reads |
|---|---|
| console login, `su -`, `sudo -i`, `ssh host` (interactive) | profile files, then the rc files |
| `su - user -c cmd`, `sudo -i cmd` (login, non-interactive) | profile files, then runs `cmd` |
| `ssh host cmd`, `scp`, `rsync`, `sftp`, `su user -c cmd` | nothing: runs `$SHELL -c cmd` |
| `dksh script.dksh` | nothing |

dksh never reads `/etc/profile` or `~/.profile` (they are `sh` syntax). Put
what they would set up in `/etc/dksh/profile.dksh` or
`~/.config/dksh/profile.dksh`: `PATH`, `umask`, `ulimit`, `EDITOR`, and so on.
When the terminal hangs up, dksh sends SIGHUP to its jobs and exits.

```dksh
# /etc/dksh/profile.dksh
if (!("PATH" in env)) {
    env.PATH = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
}
umask 022
ulimit -c 0          # no core files
```

**The catch: tools that send POSIX shell syntax to `$SHELL -c`.** `ssh host
'cmd'` hands the string to your login shell. Plain commands, `&&`, `;`, `|`,
`$(...)`, `2>&1`, `~`, `$HOME`, `NAME=value cmd` and the `[ ... ]` program all
work in dksh. These do not, because they are `sh`-only syntax:

| Written by a tool or by habit | In dksh |
|---|---|
| `export VAR=value` | `env.VAR = "value"` |
| `cmd >&2` | `cmd 2>&1`, or `printErr(...)` |
| `$((1 + 2))` | `${1 + 2}` |
| `${var:-default}` | `${env.var orelse "default"}` |
| `[[ ... ]]` | `[ ... ]`, `test`, or an expression such as `isFile("x")` |
| `if ...; then ...; fi`, `for ...; do ...; done` | dksh's `if` and `for` |

Most tools are fine (Ansible, make, git hooks and cron all use `/bin/sh`
explicitly). If one breaks, make it call `sh -c '...'` itself, or run the
command as `ssh host sh -c '...'` / `ssh host bash -c '...'`. Executable
scripts with a `#!/usr/bin/bash` line always run under bash, whatever your
login shell is (see Shebang).

---

## Testing a script

`test` blocks sit beside the code they test and are skipped when the script runs
normally:

```dksh
fn double(n) { return n * 2 }

test "doubles" {
    assert(double(2) == 4)
    assert(double(0) == 0, "zero stays zero")
}

echo "this runs only without --test"
```

```
$ dksh --test script.dksh
ok   doubles
1 passed, 0 failed
```

- `--test` makes the file's functions, classes, enums, imports and variables,
  **skips its other statements**, then runs each block in order. A variable's
  value is still computed, commands in it included.
- A test fails when it raises an error (a failed `assert`, a failed command) or
  calls `exit`. The exit status is 1 if any test failed.
- Tests share the file's variables.
- `assert(cond, message = null)` works anywhere, not only in tests.
- The block is recognised only as `test "name" {` on one line at the top level,
  with no `$` in the name. `test -d dir` and `test "$a" = b` are the program
  `test`, as always.
- Tests in imported files are not run.

---

## Debugging a script

### The debugger

`dksh --debug script.dksh` stops before the first statement. A call to
`breakpoint()` in a script stops at that line, with or without `--debug`. The
commands are the ones gdb and lldb use, so practice carries over.

The line shown at a stop is the one **about to run**.

A worked session. This script should print 20, and prints 16:

```dksh
# average.dksh
fn total(numbers) {
    var sum = 0
    for (i in 1..len(numbers)) {
        sum += numbers[i]
    }
    return sum
}

fn average(numbers) {
    var t = total(numbers)
    return t / len(numbers)
}

print(average([10, 20, 30]))
```

```
$ dksh --debug average.dksh
dksh debugger. "help" lists the commands, "q" quits.
top level at average.dksh:15
15	print(average([10, 20, 30]))
(dksh) b total                     break when total() is called
Breakpoint 1 at average.dksh:3
(dksh) c                           continue to it

Breakpoint 1, total() at average.dksh:3
3	    var sum = 0
(dksh) bt                          how did we get here?
*#0   total() at average.dksh:3
 #1   average() at average.dksh:11
 #2   top level at average.dksh:15
(dksh) n                           run this line
4	    for (i in 1..len(numbers)) {
(dksh) n
5	        sum += numbers[i]
(dksh) p i                         the first index should be 0
1
(dksh) p numbers[0]                so this 10 is never added
10
(dksh) finish                      run the rest of total()
average() at average.dksh:12
12	    return t / len(numbers)
(dksh) p t                         50, not 60
50
(dksh) q
```

| Command | Long form | Does |
|---|---|---|
| `s [N]` | `step` | run to the next line, going into calls |
| `n [N]` | `next` | run to the next line, stepping over calls |
| `finish` | | run until the current function has returned |
| `c` | `continue` | run until a breakpoint |
| `b 12`, `b lib.dksh:3`, `b load`, `b Disk.free` | `break` | set a breakpoint on a line or a function |
| `d [N]` | `delete`, `breakpoint delete` | delete one breakpoint, or all |
| `info breakpoints` | `i b`, `breakpoint list` | list them |
| `bt` | `backtrace`, `where` | the calls that led here; `#0` is the current one |
| `f N`, `up`, `down` | `frame N`, `frame select N` | choose which call to look at |
| `p EXPR` | `print` | show a value; `p x = 5` changes a variable |
| `info locals` | `frame variable` | the variables of the chosen call |
| `l`, `list 40`, `list load` | `list` | show source; `->` marks the current line |
| `shell CMD` | | run a command, with the call's variables |
| `help` | `h` | list the commands |
| `q` | `quit`, Ctrl-D | end the script at once |

An empty line repeats the last command, so after one `n`, Enter steps on.

- `p` and `shell` see the variables of the frame chosen with `frame`.
- `q` ends the script as killing it would: no `defer`, `finally` or `trap`
  runs. At the shell prompt it abandons the command and keeps the shell; the
  command's `defer` and `finally` do run.
- Ctrl-C while the script runs stops it where it is. A program it is waiting
  for is interrupted as usual.
- Under `--debug`, an error that nothing catches stops the debugger before dksh
  exits, so `bt`, `frame` and `p` show the variables as they were. `defer` and
  `finally` have already run by then. `c` or `q` leaves.
- The debugger reads and writes the terminal, so redirecting the script's input
  or output does not disturb it. Without a terminal, `--debug` is an error and
  `breakpoint()` does nothing; so does a `breakpoint()` in a script whose
  standard input and standard error are both redirected.
- `$( )`, the steps of a `|` pipeline, `subshell` and `&` run in separate
  processes. The debugger does not stop in them, and says so when it would
  have.
- `--debug` before the script name is the debugger. After it, it is the
  script's own option (`cli.parse` gives every script `--debug`).

Differences from gdb and lldb: the script is already started at the first
prompt (there is no `run`), a loop's `for` or `while` line is stopped at once
and not on every pass, and `n` or `finish` stop at the next line that runs, even
if that is further up than the caller.

### Flowcharts

`dksh --flowchart script.dksh` draws what a script can do, without running it:
one chart for the top level, and one for each function, method and `test`
block. `--flowchart=svg` writes the same charts as one SVG picture, and
`--function=NAME` (or `Class.method`) draws just one.

```dksh
# deploy.dksh
fn deploy(dir) {
    if (!isDir(dir)) {
        error("missing ${dir}")
    }
    cp -r $dir /srv
}
```

```
$ dksh --flowchart --function=deploy deploy.dksh
== fn deploy(dir)    line 2
   ( start )
        |
3  < if (!isDir(dir)) >- no -------+
        | yes                      |
4    [ error("missing ${dir}") ]---|--+
                                   |  |
        v<-------------------------+  |
6  [ cp -r $dir /srv ]                |
        |                             |
   ( return )                         |
                                      |
        v<----------------------------+
   ( error, to the caller )
```

How to read it:

- Boxes are in source order, indented by nesting, with their line numbers.
  `[ ]` is a step, `< >` a choice, `( )` a start or end, `{ }` a boundary such
  as `try`, `finally` or deferred cleanup.
- A `|` under a box leads straight on to the next one. A line to the right is a
  jump: follow it up or down to the `v<` where it arrives, as with the jump
  arrows beside a disassembly. `^` marks one that goes back up. Lines that only
  cross do not connect.
- `try` has an `error` way out because anything inside it can fail. Elsewhere
  only `error()`, `exit` and `catch` blocks are drawn: every command can also
  fail and stop the script.
- `finally` and `defer` are on every way out of their block, and then lead on
  to where each way was going.
- Long text is cut with `...`. Anonymous functions, expressions such as
  `a ? b : c`, and imported files are not opened up.

```
$ dksh --flowchart=svg script.dksh > script.svg
```

### Other tools

**Syntax and names:** `dksh -n script.dksh` parses and resolves without
running anything. It catches syntax errors, undefined variables, `super.init`
omissions and warns about shadowed variables.

**What actually ran:** `dksh -x script.dksh` prints each command to stderr
after expansion, with arguments quoted so word boundaries are visible:

```dksh
# trace.dksh
var f = "a b"
echo $f "it's" | tr a-z A-Z
```

```
$ dksh -x trace.dksh
+ trace.dksh:3: echo 'a b' 'it'\''s'
+ trace.dksh:3: tr a-z A-Z
A B IT'S
```

Inside a function the line also names it: `+ trace.dksh:2 backup: ls /nope`.

**How it was parsed:** `dksh --tree script.dksh` draws the syntax tree, with
`[line:col]` on statements:

```
$ dksh --tree -c 'var x = 1 + 2'
Program
`-- var x   [1:1]
    `-- +
        |-- 1
        `-- 2
```

`--dump-ast` prints the same thing as compact S-expressions. Neither format is
stable; they are for debugging the language itself.

## Editors

`dksh --lsp` is a language server: errors and warnings as you type, completion,
hover and signature help, go to definition and document symbols. It never runs
anything in the file. Setup for Neovim, Helix and VS Code, and highlighting for
Microsoft Edit, are in [editors/](../editors/README.md).

---

## Coming from bash

| bash | dksh |
|---|---|
| `x=5` | `var x = 5` |
| `readonly x=5` | `const x = 5` |
| `echo "$x"` | `echo $x` (never splits) or `print(x)` |
| `export X=1` | `env.X = "1"` |
| `unset X` | `env.X = null` |
| `LANG=C sort f` | `LANG=C sort f` |
| `case $x in ... esac` | `switch (x) { ... }` |
| `${PIPESTATUS[@]}` | `pipeStatus()` |
| `${X:-default}` | `env.X orelse "default"` (only when unset, not when empty) |
| `$((a + b))` | `a + b` in expression mode: `var s = a + b` |
| `${#arr[@]}` | `len(arr)` |
| `"${arr[@]}"` | `@arr` |
| `arr+=(x)` | `push(arr, x)` |
| `for f in *.txt; do ...; done` | `for (f in glob("*.txt")) { ... }` or `for (f in @(ls *.txt)) { ... }` |
| `if [ -f x ]; then ...; fi` | `if (isFile("x")) { ... }` |
| `if [ "$a" = "b" ]` | `if (a == "b")` |
| `[[ $s =~ ^a ]]` | `if (s =~ '^a') { ... }` |
| `x=$(cmd)` | `var x = $(cmd)` |
| `mapfile -t a < <(cmd)` | `var a = @(cmd)` |
| `cmd; echo $?` | `var rc = status(cmd)` |
| `set -e`, `set +e`, `set -x` | the same; `-e` is the default for scripts. Other `set` options do not exist |
| `cmd \|\| true` | `try { cmd } catch (e) { }` or `status(cmd)` |
| `if ! cmd; then` | `if ! cmd { ... }` |
| `f() { echo $1; }` | `fn f(a) { print(a) }` |
| `trap 'rm $f' EXIT` | `trap("EXIT", fn(s) { rm -f $f })` |
| `(cd /tmp; ls)` | `subshell { cd /tmp; ls }` |
| `alias ll='ls -l'` | `fn ll(...args) { ls -l @args }` |
| `cat <<EOF ... EOF` | `cat <<< "..."` with a multi-line string |
| `echo foo >&2` | `printErr("foo")` |
| `a{1,2}.txt` | not supported; build the list: `["a1.txt", "a2.txt"]` |
| `eval "$s"` | not supported |
| `source f` | `source f` (runs in the global scope) |
| `$RANDOM`, `$$`, `$?` | `math.random(n)`, `sys.pid()`, `status(cmd)` |

Not supported (and not planned): POSIX `sh`/bash syntax of any kind,
here-documents, `eval`, aliases, brace expansion,
process substitution (`<(cmd)`), `>&2`-style descriptor duplication other than
`2>&1`.

---

## A complete example

A log-rotation script using most of the language:

```dksh
#!/usr/bin/dksh
# rotate.dksh DIR [DAYS] — compress old logs, write a JSON report.

if (len(args) < 1) {
    printErr("usage: rotate.dksh DIR [DAYS]")
    exit(2)
}

const logDir = args[0]
const days = len(args) > 1 ? int(args[1]) : 7
const lock = "/tmp/rotate.lock"

if (exists(lock)) { error("another rotation is running (${lock})") }
writeFile(lock, str(sys.pid()))
trap("EXIT", fn(sig) { rm -f $lock })

class Report {
    var done = []
    var failed = []
    var bytes = 0

    fn add(name, size) {
        push(self.done, name)
        self.bytes += size
    }
    fn fail(name, why) { push(self.failed, {file: name, reason: why}) }
    fn toJson() {
        return json.stringify({compressed: self.done, failed: self.failed,
                              bytes: self.bytes, finished: time.format("%F %T")}, 2)
    }
}

var report = Report()
var old = @(find $logDir -name '*.log' -mtime +${days})

for (path in old) {
    var size = int($(stat -c %s $path))
    try {
        gzip -f $path
        report.add(path.base(path), size)
    } catch (e) {
        report.fail(path.base(path), e.message)
    }
}

writeFile("${logDir}/rotation-report.json", report.toJson())
print("${len(report.done)} compressed, ${len(report.failed)} failed, ${report.bytes} bytes")
if (len(report.failed) > 0) { exit(1) }
```

Run it with tracing to see every command:

```sh
dksh -x rotate.dksh /var/log/myapp 14
```

---

## Known limits

- Source nested more than 500 levels deep, or a statement chaining more than
  2000 operators, members, calls, stages or `else if`s, is refused.
- A standalone `}` word always ends a command (`echo }` needs quotes).
- Functions used as commands run in-process; inside a pipeline or as a
  background job they run in a forked child, so their variable changes do not
  persist.
- Memory is reclaimed by a conservative tracing collector, not reference
  counting; reference cycles are collected.
- `$( )` and `@( )` hold one command list, not several statements.
- A trap handler runs between statements; it cannot interrupt a command that
  is already running.
- `readLines` reads the whole input before giving the first line. To read as
  lines arrive, start a chain with a command (`tail -f log |> ...`).
- There are no aliases; use functions.
- The debugger cannot stop in forked parts (`$( )`, `|` steps, `subshell`,
  `&`). Ctrl-C while dksh itself reads input (`input`) takes effect after
  the line is read.
