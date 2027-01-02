# The dksh language

**In one line:** dksh is a Unix shell whose scripts read like C: you declare
variables, functions have braces, and a failed command stops the script instead
of being ignored.

At the prompt dksh behaves like any shell: pipelines, redirection, globs, job
control, tab completion. In scripts you also get real types (numbers, text,
lists, maps), functions, classes and errors you can catch.

This is the reference for the language. Using the shell is in
[shell.md](shell.md), larger scripts in [advanced-scripting.md](advanced-scripting.md).
`SPEC.md` has the design rationale and `docs/grammar.ebnf` the exact syntax.
`man dksh-language` is this page laid out as a manual page; it is generated
from this file (`tools/mkmanuals.py`), so edit this file and not the manual.

Every example is run or parsed by the test suite. An example followed by an
`output` block shows exactly what it prints; in the others, a `# comment` after
a line shows the value.

## Where to start

You do not need to read this page from top to bottom.

1. **First hour.** [A quick tour](#a-quick-tour), then [Commands and
   expressions](#commands-and-expressions) (the one idea that is new if you
   know bash), then [Values and types](#values-and-types),
   [Variables and scope](#variables-and-scope), [Strings](#strings),
   [Control flow](#control-flow) and [Functions](#functions).
2. **Scripts that run programs.** [Running commands](#running-commands) and
   [Errors](#errors). Together they say what happens when a program fails.
3. **When you need it.** Classes, modules, regular expressions, formatted
   output and the [standard library reference](#standard-library-reference),
   which is a lookup table. `help NAME` in the shell shows the same facts for
   one function, with an example.

Words this page uses without stopping to explain them:

| Word | Meaning |
|---|---|
| command | a program or built-in and its words: `ls -l /tmp` |
| call | a function and its arguments in parentheses: `print("hi")` |
| expression | something that has a value: `1 + 2`, `name`, `len(items)` |
| array, list | an ordered collection: `[1, 2, 3]` |
| map | names and values: `{name: "dksh", port: 22}` |
| record | a map that stands for one thing, such as one row of `ls` |
| stage | a word after `\|>` that works on a list: `where`, `map`, `sortBy` |
| sequence | values that are made one at a time while you read them |
| error | a stop that a script can catch with `try` and `catch` |
| script | a text file of dksh lines that run one after another |
| statement | one complete instruction, usually one line |
| argument | one of the things given to a command or function |
| option, flag | an argument starting with `-` that changes what happens: `-l` |
| exit status | the number a program ends with: 0 means success |
| standard input, output, error | what a program reads, what it writes, and where it writes its complaints; all are the screen and keyboard unless you redirect them |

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
- [Structs](#structs)
- [Modules](#modules)
- [Regular expressions](#regular-expressions)
- [Unicode, UTF-8 and UTF-16](#unicode-utf-8-and-utf-16)
- [ASCII and Latin-1](#ascii-and-latin-1)
- [Formatted output](#formatted-output)
- [Standard library reference](#standard-library-reference)
- [The shell around the language](#the-shell-around-the-language)
- [A complete example](#a-complete-example)
- [Known limits](#known-limits)

---

## A quick tour

A script is a text file. Put this in `hello.dksh` and run it with `dksh
hello.dksh`:

```dksh run
var name = "dksh"
const times = 3
print("hello ${name}\n")
for (i in 0..times) {
	print("${i} ")
}
print("\n")
echo "a command: ${times * 2}"
var words = text.split("a,b,c", ",")
print("${len(words)} ${words}\n")
print("${[3, 1, 2] |> sortBy |> map(x => x * 10)}\n")
```

```output
hello dksh
0 1 2 
a command: 6
3 ["a", "b", "c"]
[10, 20, 30]
```

`var` makes a variable and `const` one that cannot change. `print` writes what
you give it and adds no newline, so end a line with `\n`. `${...}` inside a
string puts a value in the text. `echo` is a command, as in bash. The last line
passes a list through two steps with `|>`, each step feeding the next.

Line by line, the less obvious parts:

- `for (i in 0..times) { ... }` runs the lines in the braces once for each
  number from 0 up to, but not including, `times`.
- `text.split("a,b,c", ",")` cuts the first argument at every `,` and gives a
  list. `len` says how many items a list has.
- `sortBy` puts the list in order. `map(x => x * 10)` makes a new list: `x =>
  x * 10` is a small function that takes one item, `x`, and gives ten times it.

A longer script, mixing commands and functions:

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
	print("user exists\n")
}

if (len(dirs) > 3) {                    # an expression as the condition
	print("backed up ${len(dirs)} directories\n")
}
```

Things to notice:

- `fn backup(src, dest = backupRoot)` defines a function with two inputs.
  `src` must be given; `dest` is optional and is `backupRoot` when left out.
- `isDir(src)` asks whether `src` is a directory, `!` means "not", and
  `error(...)` stops with your message.
- `@(ls ...)` runs a command and gives a list with one item for each line it
  printed.
- `mkdir -p $dest` is a **command**: words separated by spaces, no commas,
  no parentheses. `print("...")` and `backup(d)` are **function calls**.
- `$dest` is always exactly one argument, even if it contains spaces.
- If `tar` fails, the script **stops** with an error pointing at that line.
- `if (...)` takes an expression, `if grep ... {` takes a command.

---

## Running dksh

There are three ways to start dksh:

```sh
dksh                       # the interactive shell: type a line, see the result
dksh script.dksh a b       # run a script; inside it, args is ["a", "b"]
dksh -c 'echo hello'       # run the text given in quotes
```

The options, the
shebang line, startup files and exit statuses are in
[the shell guide](shell.md#starting-dksh).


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

if (a < b) {
	print("block\n")
} print("no separator needed after }\n")
```

- Statements end at a newline or `;`. A statement that ends in `}` (`if`,
  `while`, `for`, `fn`, `class`, `enum`, `switch`, `try`) needs no separator
  before the next.
- Names are letters, digits and `_`, not starting with a digit.
- Keywords that cannot be used as a name: `var const if while for fn class
  return break continue try import subshell yield enum switch defer`. `true`,
  `false` and `null` are literals and cannot be names either. Declaring one as
  a variable, constant, function, class, enum, parameter, loop variable, caught
  error or import name is error E0121, found before anything runs. The words `else in extends catch finally as
  pub test orelse` are special only where the grammar expects them, so they
  are allowed as names.
- A *keyword* is a word the language has taken for itself. A *literal* is a
  value written out, such as `42`, `"text"` or `true`.
- Source is UTF-8 (the usual text encoding). A NUL byte (a byte of value 0) in
  a script is an error.

---

## Commands and expressions

**In short:** a line is either a *command* (`echo $n`) or *code* (`print(n + 1)`).
The same character can mean different things in each: `>` writes to a file in a
command and compares two numbers in code. dksh decides by fixed rules, listed
below, so you never have to guess.

```dksh run
var n = 5
echo $n
print("${n + 1}\n")
echo $n + 1
```

```output
5
6
5 + 1
```

`echo $n` is a command: its words are `echo` and the value of `n`. `print(...)`
is a function call, so what is inside the parentheses is code. The last line
is a command too, so `+` is just a word that `echo` prints. That is the most
common surprise for a newcomer, and the rules below explain it.

A shell has to keep commands terse (`ls -la > out.txt`) while a programming
language needs `>` and `<` as operators. dksh uses two modes with fixed rules.

**Expression mode** is used:

- inside the parentheses of `if (...)`, `while (...)`, `for (...)`
- after `=` in `var`, `const` and assignments, and after `return`
- inside `${...}` in a string or command word
- inside the parentheses of a function call: `name(...)`
- inside `[...]` array literals and `{...}` map literals

**Command mode** is used everywhere else.

dksh looks at the first words of a statement to decide what kind it is. In the
table, a *declaration* creates a new name (`var`, `fn` and the like), an
*assignment* changes the value of one that exists, and a *label* is a name
followed by `:` in front of a loop (see [for](#for)).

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
print("${x}\n")                # function call: print(7)  -> 7
echo $x                 # command; the word $x is replaced by 7
ls -l > /dev/null       # '>' here is a redirection, not "greater than"
if (x > 3) {   # '>' here is "greater than"
	echo big
}
```

Because scoping is lexical, dksh knows which names are variables. Assigning
to a name that was never declared is an error, never a command named `x`:

```
error[E0003]: `total` is not declared; use `var total = 5`
 --> script.dksh:2:1
  |
2 | total = 5
  | ^
more: dksh --explain E0003
```

A function call must have **no space** before the `(`. `print (x)` is read as
the command `print` followed by the word `(x`, which is a syntax error (E0122).
The message says to write `print(x)`; to pass the text itself, quote it:
`echo "(x)"`.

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
if (n > 3) {   # big
	print("big\n")
}
if test -d / {   # a directory
	print("a directory\n")
}
var upper_case = $(echo hi | tr a-z A-Z)
print("${upper_case}\n")                         # HI
print("${status(test -d /nowhere)}\n")           # 1
echo $n ${n + 1}                          # 5 6
```

### `|`, `||`, `|>`, `&` and `>`

The same symbol means different things in the two modes. The mode is always
decided by the rules above, never by what the values turn out to be.

In the table, an *int* is a whole number and a *bool* is `true` or `false`.
To *redirect* is to send a program's output to a file, or to read its input
from one. A program in the *background* runs while you go on typing. *Bit or*
and *bit and* combine the binary digits of two numbers; most scripts never
need them.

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

After `&&` and `||` in a command list you can write a command, a call, or
`break`, `continue` or `return`:

```dksh
for (i in [1, 2, 3]) {
	test $i -eq 2 && continue
	test $i -eq 3 && break
	print("${i}\n")                                  # 1
}
fn first_line(name) {
	test -f $name || return null              # a failed test leaves the function
	return file.lines(name)
}
test -d /nowhere || print("no such folder\n")   # a call handles the failure
```

A call counts as success, so the script goes on after `cmd || print("x")`;
`error("x")` raises as usual. `break`, `continue` and `return` end the list.
A declaration, an `if`, a loop or an assignment cannot follow `&&` or `||`
(E0116): use an `if`.

`|>` means the same in both: what is on the left goes to the stage or function
on the right. A command on the left gives its output as items; a value gives
itself. It is not `|`: `a | b` connects two programs by bytes, `a |> f` hands
values to `f` inside the shell. See "Value pipe".

```dksh
print("${6 | 1}\n")                              # 7
print("${[3, 1, 2] |> len}\n")                   # 3
var sorted = $(printf 'b\na\n' | sort)
print("${sorted == "a\nb"}\n")                   # true
var count_of = $(printf 'b\na\n' |> count)
print("${count_of}\n")                           # 2
```

### Common mistakes

| Written | What it does | Meant |
|---|---|---|
| `if n > 3 { }` | runs a command named `n`, writing to a file named `3` (dksh warns) | `if (n > 3) { }` |
| `if (test -d x) { }` | error: `( )` takes an expression | `if test -d x { }` |
| `var out = ls \| wc -l` | error: `ls` is not a variable | `var out = $(ls \| wc -l)` |
| `var d = a \|\| "vi"` | error: `\|\|` needs bools | `var d = a orelse "vi"` |
| `make \|\| ok = false` | error: an assignment cannot follow `\|\|` | `if ! make { ok = false }` |
| `print (x)` | E0122: `print` is read as a command | `print(x)` |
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

In plain words: `null` means "no value"; `bool` is yes or no; an `int` is a
whole number and a `float` a number with a decimal point; a `string` is text; an
`array` is a numbered list; a `map` is a list of values that each have a name; a
`fn` is a function kept as a value; a `regex` is a pattern to search text with.
`type(v)` tells you which one you have. "Immutable" means a string cannot be
changed in place, only replaced by a new one.

```dksh
print("${type(42)} ${type(3.0)} ${type("s")} ${type([1])} ${type({})} ${type(null)}\n")
# int float string array map null
print("${0x1f} ${0o755} ${0b101} ${1_000_000}\n")       # 31 493 5 1000000
print("${7 / 2} ${7.0 / 2} ${7 % 3}\n")               # 3 3.5 1
print("${0.1 + 0.2}\n")                           # 0.30000000000000004
print("${3.0} ${1e21}\n")                           # 3.0 1000000000000000000000.0
```

**Floats print as the shortest text that reads back as the same value**, and
a float with no fractional part keeps `.0` so its type stays visible.

**There is no implicit conversion** except into strings (interpolation and
command arguments). Mixing types is an error:

```dksh
print("${int("5") + 1}\n")            # 6
print("${float("1.5") * 2}\n")        # 3.0
print("${str(42) + "!"}\n")           # 42!
print("${bool("")} ${bool("x")} ${bool(0)} ${bool([])}\n")   # false true false false
# print("5" + 1)               # error: cannot apply `+` to string and int
```

**Conditions need real bools.** `if (1)`, `!"x"` and `1 && 2` are errors; use
`bool(v)` or a comparison:

```
error[E0009]: condition must be a bool, got int
 --> script.dksh:1:5
  |
1 | if (1) { print("yes") }
  |     ^
help: compare it, such as `!= 0`
more: dksh --explain E0009
```

**Equality:** `==` compares numbers by value (`1 == 1.0`), strings by
content, arrays and maps structurally, and objects and functions by identity.

```dksh
print("${1 == 1.0} ${"a" == "a"} ${[1, 2] == [1, 2]} ${{a: 1} == {a: 1}}\n")   # true true true true
```

Arrays, maps and objects are **reference values**: assigning one makes
another name for the same thing.

```dksh
var a = [1, 2]
var b = a
list.push(b, 3)
print("${a}\n")             # [1, 2, 3]
```

---

## Variables and scope

A *variable* is a name for a value. `var` declares one you may change later
(*mutable*), `const` one that stays as it is (*immutable*). Both need a value
at the start. *Scope* is the part of the script where a name can be used.

```dksh
var count = 0
const limit = 10
count += 1
# limit = 11             # error: cannot assign to constant `limit`
```

Scope is **lexical and block-based**: a variable declared inside `{ }` is gone
after the closing brace. Shadowing an outer variable is allowed (and `dksh -n`
warns about it).

**Names of the built-in groups.** `path`, `time`, `json`, `text`... are not
reserved: `var path = "/tmp"` is allowed, and the variable then hides the group
for the rest of that scope. At the top of a file this is warned about on every
run, because the group is gone for the whole file; inside a function it is said
only by `dksh -n`. The group is still there as `std.NAME`, so `std.path.join(a,
b)` works while `path` is a string. `path.join` stays the normal way to write
it; `std.` is only for the case where you hid the name. New groups can take a
name a script already uses, so each is announced in the release notes.

```dksh
fn show() {
	var path = "/tmp"
	print("${path} ${std.path.join("a", "b")}\n")
}
show()
```

```output
/tmp a/b
```

```dksh
var x = "outer"
if (true) {
	var x = "inner"      # a new variable
	print("${x}\n")             # inner
}
print("${x}\n")                 # outer
```

### Shell variables are not environment variables

The *environment* is a set of named texts that every program receives from the
one that started it, such as `HOME` and `PATH`. In dksh it is the `env` map.
Assigning to `env.NAME` *exports* the value: commands started afterwards see it.

```dksh
env.GREETING = "hello"
sh -c 'echo $GREETING'        # hello (the child sees it)
print("${env.HOME} ${env["PATH"]}\n")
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

### Common mistakes with values and variables

The messages below are what dksh prints; each has a `more:` line, so `dksh
--explain E0006` and so on show a fuller page.

| You wrote | dksh says | Fix |
|---|---|---|
| `const limit = 10` then `limit = 11` | `error[E0006]: cannot assign to constant` and the name | declare it with `var` if it has to change |
| `var x = 1` twice in one block | `error[E0005]: ... is already declared in this scope` (given when that line runs; `dksh -n` does not find it) | drop the second `var`: `x = 2` |
| `print("5" + 1)` | `error[E0008]: cannot apply `+` to string and int` | `int("5") + 1`, or `"5${1}"` to join text |
| `print(7 / 0)` | `error[E0016]: division by zero` | test the divisor first |
| `print(9223372036854775807 + 1)` | `error: integer overflow` | ints are 64-bit and never wrap; use a float |
| `var [a, b] = [1, 2, 3]` | `error: cannot unpack 3 item(s) into 2 name(s)` | the counts must match |
| `p.y` on an object with no field `y` | `error[E0011]: P has no field or method ...` | fields are fixed by the class |
| `for (i in 5) { }` | `error[E0019]: cannot iterate over int` | `for (i in 0..5) { }` |

---

## Strings

| Form | Interpolates? | Escapes? |
|---|---|---|
| `"double"` | yes | yes |
| `'single'` | no | no (a `'` cannot appear inside) |
| `"""triple"""` | yes | yes; multi-line, common indentation removed |

*Interpolating* means putting values into the text: in double quotes, `$name`
and `${...}` are replaced. An *escape* is a backslash and a letter that stands
for a character you cannot type easily: `\n` is a new line, `\t` a tab.

Escapes in double quotes: `\n \t \r \0 \e \\ \" \$ \x41 \033 \u{263A}`. `\0` followed by up to three octal digits is the character with that number, as `echo -e` reads it, so `\033` is the escape character (the same as `\e`); `\0` with no digits is NUL, and a number above 0177 is an error. `\xHH` takes exactly two hex digits and gives an ASCII character (00 to 7F); a byte above 7F is not text by itself, so `\xE9` is an error (E0127) and `\u{e9}` is the way to write é.

**Escapes in `print`, `echo` and strings.** The parser turns the escapes of a
double-quoted string into characters before any command sees it, and single
quotes never do. So `print("a\tb")` and `echo "a\tb"` both write a tab, while
`print('a\tb')` and `echo 'a\tb'` write the four characters `a\tb`. `print` writes
its values as they are and adds nothing. `echo` follows bash: `echo -e 'a\tb'`
reads the escapes itself (`\a \b \c \e \f \n \r \t \v \\ \0NNN \xHH \uHHHH
\UHHHHHHHH`), which matters for single-quoted text and for text that comes from
a variable or a file. `\xHH` also works inside double quotes, for ASCII values only (`"\x41"` is `A`); `echo -e` and `fromAscii` accept every byte, since they write bytes, and a string value must stay valid UTF-8. `--` is printed like any word.

```dksh
var name = "world"
var n = 3
print("hello ${name}! ${n * 2} $name\n")      # hello world! 6 world
print("${'literal $name ${n}'}\n")                  # literal $name ${n}
print("tab:\t|  quote:\"  dollar:\$  smile:\u{263A}\n")
print("${"a" + "b"} ${"abc"[1]} ${len("héllo")}\n")     # ab b 5
print("list: ${[1, 2]}  map: ${{k: "v"}}  null: ${null}\n")
```

`${...}` takes any expression. The short form `$name` takes just a name:

```dksh
var file = "report"
print("$file.txt\n")          # report.txt   ('.' ends the name)
print("${file}_final\n")      # report_final
```

Triple-quoted strings drop the newline after the opening quotes, the final
line if it holds only the closing quotes, and the **common leading
indentation**:

```dksh
var who = "dksh"
print("${"""
    Dear ${who},
      this line stays indented by two.
    Bye.
    """}\n")
# Dear dksh,
#   this line stays indented by two.
# Bye.
```

Strings are counted in **characters**: `len`, `s[i]`, slices and
regex match positions all agree. A character is one Unicode
code point, so an accented letter written as a letter plus a combining mark is
two, as are many emoji. A byte that is not valid UTF-8 counts as one character
and is kept exactly.

```dksh
var s = "héllo"
print("${len(s)} ${s[1]} ${s[1..3]}\n")    # 5 é él
print("${text.split("héé", "")}\n")        # ["h", "é", "é"]
```

For binary data, or wherever the size in bytes matters, use `bytes.len` and
`bytes.slice(s, start, length)`:

```dksh
print("${bytes.len("héllo")}\n")                    # 6
print("${bytes.len(bytes.slice("héllo", 0, 2))}\n")   # 2   (an h and half of the é)
```

Between bytes and numbers there are `bytes.get(s, i)`, `bytes.toInts(s)`,
`bytes.fromInts(list)`, `bytes.hex(s)` and `bytes.fromHex(text)`; and for
fixed layouts, the ones binary files and C structures use, `bytes.unpack` and
`bytes.pack`. A layout is a string of codes: `b B h H i I q Q` are 8, 16, 32 and
64 bit integers (lower case signed), `f d` floats, `x` a zero byte, `4s` a
string of exactly 4 bytes and `8z` one that stops at its first zero byte. A
leading `<` (the default) or `>` picks little or big endian, and a number
repeats a code. A number that does not fit is an error. A `Q` value above 2^63
reads as the negative number with the same bits, because an `int` is signed.

```dksh
var header = bytes.pack("<4sii", ["IWAD", 2306, 12371396])
print("${bytes.hex(header)}\n")
print("${bytes.unpack("<4sii", header)}\n")
print("${bytes.unpack(">hH", bytes.fromHex("fffe fffe"))}\n")
```

```output
49574144020900004475bc00
["IWAD", 2306, 12371396]
[-2, 65534]
```

Indexing an all-ASCII string takes the same time anywhere in it. In other
strings dksh walks from the last position used, so loops over `s[i]` are fine
in either direction, while jumping about a very long one costs time in
proportion to the distance.

### Slices

A slice copies part of a string or an array. Positions are counted from 0, so
the first character is at 0. In `s[1..3]`, 1 is where to start and 3 is where to
stop; the end is not included. Leave one side out to mean "from the start" or
"to the end".

```dksh
var s = "abcde"
print("${s[1..3]}\n")                  # bc
print("${s[2..]}\n")                   # cde
print("${s[..2]}\n")                   # ab
print("${s[..-1]}\n")                  # abcd      (negative counts from the end)
print("${s[1..][0..3]}\n")             # bcd       (start 1, length 3)
print("${s[-2..]}\n")                  # de        (the last two)
print("${[10, 20, 30, 40][1..3]}\n")   # [20, 30]
```

A bound outside the value, or a start after the end, is an error. A slice is a
new value, so assigning into one (`a[0..2][0] = 1`) is rejected. String slices
count characters, as indexing does.

---

## Operators

An *operator* is a sign such as `+` or `==` that works on values.
*Precedence* says which operator goes first: `1 + 2 * 3` is 7, because `*` is
higher in the table than `+`. *Associativity* says which goes first between two
of the same level: "left" means `10 - 4 - 3` is `(10 - 4) - 3`.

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
print("${1 + 2 * 3} ${(1 + 2) * 3} ${10 - 4 - 3} ${2 * 3 % 4}\n")    # 7 9 3 2
print("${true && false || true} ${!true} ${!(1 == 2)}\n")            # true false true
print("${1 < 2 ? "yes" : "no"}\n")                                # yes
print("${"a" + "b"} ${[1] + [2]}\n")                                # ab [1, 2]
print("${7 / 2} ${-7 / 2} ${-7 % 3} ${7.5 / 2}\n")                      # 3 -3 -1 3.75
print("${"x" in ["x", "y"]} ${"k" in {k: 1}} ${"ell" in "hello"}\n")  # true true true
```

The less familiar signs: `!` is "not", `&&` is "and", `||` is "or", `==` is
"equals", `!=` is "differs from", `%` is the remainder of a division, and
`a ? b : c` means "`b` if `a` is true, else `c`".

- `+` joins strings and arrays, and adds numbers.
- `/` on two ints is integer division (truncating); `/` and `%` by integer
  zero are errors. With a float, dividing by zero gives `inf`, `-inf` or `nan`.
  `%` is the remainder with the sign of the left side.
- `&&` and `||` need bools. They *short-circuit*: the right side is not worked
  out when the left side already gives the answer.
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
print("${4 | 1 & 3}\n")                        # 1
print("${4 | (1 & 3)}\n")                      # 5
print("${6 & 3 | 4}\n")                        # 6
print("${null orelse 1 | 2}\n")                # 3
print("${1 + 1 << 2}\n")                       # 8
print("${0b110 & 0b010 != 0}\n")               # true
```

```dksh
print("${0b1100 & 0b1010} ${1 << 4} ${~0}\n")      # 8 16 -1
print("${env.EDITOR orelse "vi"}\n")
```

```dksh
var line = "  # a comment"
if (line =~ '^\s*#') {
	print("comment line\n")
}
var i = 0
i++
i += 10
print("${i}\n")           # 11
```

---

## Arrays and maps

```dksh
var a = [3, 1, 2]
list.push(a, 4)                         # append
print("${a} ${len(a)} ${list.pop(a)}\n")           # [3, 1, 2, 4] 4 4  (pop removes and returns the last)
a[0] = 10                          # assign by index
print("${a[0]} ${a[-1]}\n")                 # 10 2           (negative counts from the end)
print("${sortBy(a)}\n")                   # [1, 2, 10]     (returns a new array)
print("${sortBy(a, fn(x, y) { return y - x })}\n")   # [10, 2, 1]  (a comparator returns a number)
print("${map([1, 2, 3], fn(x) { return x * x })}\n")                # [1, 4, 9]
print("${where([1, 2, 3, 4], fn(x) { return x % 2 == 0 })}\n")      # [2, 4]
print("${[1, 2] + [3]} ${2 in [1, 2]}\n")                             # [1, 2, 3] true
```

`list.push(a, 4)` takes the list first and then the value to add. The number in
`a[0]` is the *index*, the position counted from 0. A *comparator*, the function
given to `sortBy`, takes two items and says which comes first: a negative number
for the first, a positive one for the second, zero for either.

`[]` is an empty array and `{}` an empty map. Start from one and fill it as the
script runs:

```dksh
var oldLogs = []
for (name in ["a.log", "b.txt", "c.log"]) {
	if (text.endsWith(name, ".log")) {
		list.push(oldLogs, name)
	}
}
print("${len(oldLogs)} ${oldLogs}\n")           # 2 ["a.log", "c.log"]
var counts = {}
counts.a = 1
print("${counts}\n")                           # {a: 1}
```

In a map each value is stored under a *key*, its name. Maps keep insertion
order. Bare keys are strings; any string expression works
in `[ ]`:

```dksh
var m = {name: "dksh", "two words": 2}
m.extra = true                     # add a key
m["k"] = [1, 2]
print("${m}\n")                           # {name: "dksh", two words: 2, extra: true, k: [1, 2]}
print("${m.name} ${m["two words"]} ${m.missing}\n")    # dksh 2 null  (a missing key is null)
print("${list.keys(m)} ${list.values(m)} ${len(m)}\n")
print("${"name" in m} ${"zzz" in m}\n")     # true false
for (k in m) {
	print("${k}=${m[k]};")
}
print("\n")
```

Iterating a map visits its keys, in order. Iterating an array visits its
elements.

Index errors are loud:

```
error[E0013]: index 3 out of range (length 3)
 --> script.dksh:2:9
  |
2 | print(a[3])
  |         ^
more: dksh --explain E0013
```

---

## Control flow

### if / else

```dksh
var n = 7
if (n < 5) {
	print("small\n")
} else if (n < 10) {
	print("medium\n")
} else {
	print("large\n")
}
```

The condition is either `( expression )` or **a command**. A command counts
as true when it exits with status 0, and its failure does not stop the
script:

```dksh
if grep -q root /etc/passwd {
	print("root exists\n")
}
if test -f /etc/hostname && test -s /etc/hostname {
	print("non-empty\n")
}
if ! ping -c1 -W1 example.invalid >/dev/null 2>&1 {
	print("offline\n")
}
```

`! cmd` negates a command's status, so `if ! grep -q x file { ... }` runs the
block when `grep` fails. A negated pipeline is a test, not a failure: it never
stops the script. The negation applies to the whole pipeline (`! a | b` negates
the pipeline's status).

The `!` of a command needs a space after it. Written against the word, `if !done`
is read as a command called `!done` and fails ("command not found"), and
`if !(n > 3)` is a syntax error. To negate a true-or-false value, use parentheses
and put the `!` inside: `if (!done)`, `if (!(n > 3))`.

A command that cannot be found fails with status 127 (126 when the file cannot
be run), and is handled like any other failure: here the condition is false.
Its message is still written to standard error, so a typo is not silent:

```
error[E0004]: command not found: grpe
 --> script.dksh:1:4
  |
1 | if grpe -q x /etc/passwd { print("x") }
  |    ^^^^
help: there is a command with a similar name: `grep`
more: dksh --explain E0004
```

`2>/dev/null` on the command silences it. To ask whether a program is there,
use `if command -v git >/dev/null { }`.

### while

```dksh
var i = 0
while (i < 10) {
	i += 1
	if (i == 3) {   # skip to the next iteration
		continue
	}
	if (i == 6) {   # leave the loop
		break
	}
	print("${i} ")
}
print("\n")                            # 1 2 4 5
```

```dksh
while read_next_job {              # a command as the condition
	process
}
```

### for

```dksh
for (item in ["a", "b", "c"]) {   # prints a b c
	print("${item} ")
}
print("\n")
for (var i = 0; i < 3; i++) {   # prints 0 1 2
	print("${i} ")
}
print("\n")
for (i in 0..3) {   # prints 0 1 2
	print("${i} ")
}
print("\n")
for (var k = 10; k > 0; k -= 4) {   # prints 10 6 2
	print("${k} ")
}
print("\n")
for (f in glob("/etc/*.conf")) {
	print("${path.base(f)}\n")
}
for (line in @(ls /etc)) {
	echo "entry: $line"
}
```

There are two forms of `for`. `for (x in things)` runs the block once for each
item, with `x` set to that item. The other form has three parts separated by
`;`, as in `for (var i = 0; i < 3; i++)`: the first runs once at the start
(make a counter `i`), the second is tested before every round (go on while `i`
is below 3), and the third runs after every round (`i++` adds 1 to `i`).

`for (i in a..b)` counts from `a` up to, not including, `b`. Both must be ints;
if `b` is not above `a` the loop does not run. A range exists only here and in
slices: it is not a value.

`for (x in things)` goes through a list, a map (its keys, in the order they were
added), a range or a sequence. Text is not one of them: `for (c in "abc")` is an
error (E0019). To visit the letters write `for (c in text.chars(s))`, and for the
lines of a file `for (line in file.lines(path))`. The loop variable, and a `var`
in the three-part form, exist only inside the loop.

`break` and `continue` work in all loops. To leave or continue an outer loop,
label it:

```dksh
rows: for (i in 0..3) {
	for (j in 0..3) {
		if (j > i) {
			continue :rows
		}
		if (i == 2) {
			break :rows
		}
	}
}
```

### switch

```dksh
enum State { running, stopped, failed }

var s = State.stopped
switch (s) {
	.running => print("up\n"),
	.stopped, .failed => {
		print("down\n")
	},
}

var size = switch (4096) {
	0 => "empty",
	1..1024 => "small",           # 1024 not included
	else => "large",
}
```

`switch` compares one value with several cases and runs the one that fits. Each
line inside it is an *arm*: what to look for, then `=>`, then what to do.

- Arms are `patterns => expression` or `patterns => { block }`, separated by a
  comma or a new line. There is no fall-through.
- A pattern is a value (compared with `==`), a range of numbers, or `.name`,
  the member of the enum being switched on.
- A switch on an enum names every member or has `else`. `dksh -n` checks this
  where it can tell the enum; otherwise it is checked when the switch runs. Any
  other switch needs `else`.
- As a value, each arm gives the result; a block arm there may only leave
  (`return`, `break`, `error()`).
- A `{` after `=>` starts a block; wrap a map in parentheses: `1 => ({a: 1})`
  (a bare `{a: 1}` there is E0124). An empty `{ }` is a block that does nothing.

### Enums

An *enum* is a type with a fixed set of values that you name yourself, so a
misspelt one is an error. Use one where a value is "one of these few things": a
state, a mode, a kind. A string would do, but `"dwon"` is just another string;
`State.dwon` stops the script.

```dksh
enum State { up, down, failed }

fn label(s) {
	return switch (s) {
		.up => "ok",
		.down, .failed => "bad",
	}
}

print("${State.up} ${State.up.name} ${type(State.up)}\n")
for (s in State) {
	print("${s}: ${label(s)}\n")
}
print("${State.up == State.up} ${State.up == State.down}\n")
```

```output
State.up up State
State.up: ok
State.down: bad
State.failed: bad
true false
```

- `enum Name { a, b }` lists the members, separated by commas. A member is
  written `Name.a`. It prints as `Name.a`, `.name` gives the text (`"a"`), and
  `type()` gives the enum's name.
- A member is equal only to itself. Comparing it with a value of another type
  (`State.up == 0`) is `false`, not an error.
- `for (m in Name)` visits the members in the order they were written.
- Naming a member that does not exist is an error: ``State has no member `dwon` ``.
- **`switch`.** The arms of a switch on an enum are `.name`, the member (see
  [switch](#switch)). The switch must name every member or have `else`, so a
  member added later is not forgotten: the script stops and names the one that is
  missing (``this switch on State does not handle `.failed` ``). `dksh -n` checks
  this, and arms that name no member, where it can tell which enum is switched
  on: the value is `State.up` itself or a variable set to a member, or an arm is
  written `State.up` instead of `.up`. For a function's parameter or result it
  cannot, and the error comes when the switch runs.
- **An enum is not a number.** `int(State.up)` is an error (`cannot convert State
  to int`), and so is `State.up < State.down` (`cannot compare State and State`):
  a member has no order and no number, so it cannot be mixed up with one. It
  cannot be a map key (`map keys must be strings`): use `State.up.name`. `len(State)`
  is an error too; count the members with a `for` loop.
- To write a member to a file or hand it to another program, use its `.name`
  (`json.stringify` does this for you). A field of a `struct` can have an enum
  as its type (see [Structs](#structs)).

### defer

`defer` is for cleanup: write it right after making the thing that must be
removed, and you cannot forget. It runs a statement or a block when the surrounding block is left, however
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

It runs when its own block ends, which is the nearest `{ }` and not the whole
function: a `defer` inside an `if` runs at the end of the `if`, and one in a
loop body runs at the end of every round. An error raised inside a `defer`
reaches the caller like any other.

### Unpacking

```dksh
var [host, port] = text.split("example.org:22", ":")
const [first, _, third] = [1, 2, 3]        # _ skips an item
```

The array must have exactly as many items as there are names.

---

## Functions

A *function* is a piece of script with a name. You write it once with `fn` and
*call* it by writing its name and parentheses. The names in the parentheses of
the `fn` line are its *parameters*; the values you pass in a call are the
*arguments*. `return` ends the function and hands a value back to the caller.

```dksh
fn greet(name, greeting = "Hello") {
	return "${greeting}, ${name}!"
}
print("${greet("Dakota")}\n")              # Hello, Dakota!
print("${greet("Dakota", "Howdy")}\n")     # Howdy, Dakota!
```

- Parameters may have defaults; defaults can use earlier parameters.
- Calling with too few or too many arguments is an error:
  `two expects 2 argument(s), got 1`.
- A function without `return` returns `null`.
- Functions are values: store them in variables, arrays and maps, pass them
  around, return them.
- Functions are **hoisted** within their block, so order does not matter:

```dksh
fn later() {
	return hoisted()
}
fn hoisted() {
	return "ok"
}
print("${later()}\n")                      # ok
```

### Any number of arguments

A last parameter written `...name` collects the remaining arguments into an
array, which may be empty.

```dksh
fn tag(name, ...rest) {
	return "${name}: ${text.join(rest, " ")}"
}
print("${tag("a", "b", "c")}\n")           # a: b c
```

### Arrow functions

An arrow is a short anonymous function. Its body is an expression, whose value
it returns, or a `{ }` block of statements.

```dksh
print("${map([1, 2, 3], x => x * x)}\n")                   # [1, 4, 9]
print("${where([1, 2, 3, 4], x => x % 2 == 0)}\n")         # [2, 4]
print("${sortBy([2, 3, 1], (a, b) => b - a)}\n")           # [3, 2, 1]
trap("USR1", sig => {
	print("got ${sig}\n")
	print("cleaning up\n")
})
var label = n => {
	if (n < 0) {
		return "negative"
	}
	return "ok"
}
```

**A `{` after `=>` is a map if it is empty or starts with a key and a colon**
(`{a: 1}`, `{"a": 1}`): `x => {name: x}` returns a map, and so does
`x => {}`. Anything else is a block, including one that starts with a loop
label. A block gives a value only with `return`; without it the arrow gives
`null`, and a lone `x + 1` in a block is an error that says to write
`return x + 1`. To be sure of a block, or for an empty one, write
`fn(x) { ... }`; to be sure of a map, put it in parentheses: `x => ({name: x})`.
Inside a block, `break` and `continue` belong to loops inside it, and `return`
leaves the arrow.

### Closures

A function made inside another one may use the outer function's variables, and
keeps them alive after the outer one has returned. Such a function is a
*closure*. Closures capture variables **by reference**: they see the variable
itself, not a copy of its value.

```dksh
fn counter() {
	var c = 0
	return fn() {
		c += 1
		return c
	}
}
var next = counter()
next(); next()
print("${next()}\n")                       # 3
```

```dksh
var ops = {
	add: fn(a, b) {
		return a + b
	},
	mul: fn(a, b) {
		return a * b
	},
}
print("${ops.add(2, 3)} ${ops.mul(2, 3)}\n")   # 5 6
```

### Recursion

A function may call itself. It needs a case that stops; here that is `n <= 1`.

```dksh
fn fact(n) {
	if (n <= 1) {
		return 1
	}
	return n * fact(n - 1)
}
print("${fact(10)}\n")                     # 3628800
```

Calls nested more than 600 deep raise a "stack overflow" error instead of
crashing.

### Functions as commands

A function can be called **as an expression** or **as a command**.

```dksh
fn show(a, b = "dflt") {
	print("show: ${a} ${b}\n")
}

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

### Flags, types and named arguments

A function can be called as a command with flags, and as an expression with
named arguments; both reach the same parameters.

```dksh
# Deploy a host.
fn deploy(
	host,                # the machine to deploy to
	--port: int = 22,    # the ssh port
	--dry-run,           # show what would happen, do nothing
) {
	print("${host}:${port} dry=${dryRun}\n")
}

deploy web1                          # as a command: words, flags
deploy web1 --port 2222 --dry-run
deploy("web2", port: 8022)           # as an expression: name: value
help deploy
```

```output
web1:22 dry=false
web1:2222 dry=true
web2:8022 dry=false
Deploy a host.

usage: deploy host [--port int] [--dry-run]

  host  the machine to deploy to
  --port (int)  the ssh port
  --dry-run  show what would happen, do nothing
```

- **A flag** is declared with `--` and lower case words joined by hyphens:
  `--dry-run`, or with one dash and a letter, `-v`. After a command it is typed
  as declared: `--port 2222` (or `--port=2222`), `--dry-run`, `-v`. In the body
  it is a variable named in camelCase, `dryRun`, and as an expression argument
  it is `dryRun: true`.
- **A switch** is a flag with no default: `false` unless given. A flag that
  takes a value needs a default, as in `--port: int = 22`.
- **A type** after a parameter, `port: int`, is `string`, `int`, `float` or
  `bool`. A word typed after a command is converted (`2222` to an int) and a
  mismatch is an error that names the parameter; an expression call is checked
  the same way. An `int` may be given where a `float` is declared. Without a
  type, a command call gives strings, as before.
- **A named argument**, `deploy("web2", port: 8022)`, may follow the positional
  ones and may name any parameter; naming one that was also given by position
  is an error.
- **Help.** The comment lines directly above `fn` and the comment after each
  parameter are the function's help: `help deploy` and `deploy --help` print
  them with the usage line. Completion offers the flags after `-` or `--`, in
  the shell and in editors.
- **The pipeline.** `items |> f(x)` calls `f(items, x)`: the piped value is the
  first argument, so there is nothing special to write for it, and named
  arguments work there too. After a `|` the function reads its input with
  `readStdin()`.
- **Wrapping a program.** A function whose last parameter is `...rest` passes on
  every word it was not told about, flags included, and does not take `--help`
  for itself.

```dksh
fn scale(items, --by: int = 2) {
	return items |> map(x => x * by)
}
print("${[1, 2, 3] |> scale(by: 10)}\n")

fn ll(...rest) {
	print("${rest}\n")
}
ll -l --color /tmp               # a rest parameter takes every word, flags too
```

```output
[10, 20, 30]
["-l", "--color", "/tmp"]
```

**Commands of several words.** A quoted name of two or three words makes a
subcommand, as `git status` is the command `git` with the word `status`. It is
called as a command only, and the longest name that exists wins, so
`str shout x` runs `fn "str shout"` even when a `str` exists. Flags, types,
`--help` and completion work as for any `fn`.

```dksh
# Say something loudly.
fn "str shout"(word, --times: int = 1) {
	for (i in 0..times) {
		print("${text.upper(word)}!\n")
	}
}
str shout hello --times 2
```

```output
HELLO!
HELLO!
```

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
	if (n == 3) {   # stops the producer too
		break
	}
	print("${n}\n")                     # 0 1 2
}

fn upTo(n) {
	for (i in 0..n) {
		yield i
	}
}

print("${list.collect(upTo(4))}\n")                                          # [0, 1, 2, 3]
print("${upTo(10) |> where(x => x % 2 == 0) |> map(x => x * x) |> list.collect()}\n")   # [0, 4, 16, 36, 64]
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
fn lines(name) {
	try {
		for (line in file.lines(name)) {
			yield text.trim(line)
		}
	} finally {
		print("done with ${name}\n")
	}
}

for (line in lines("/etc/hostname")) {
	print("${line}\n")
	break
}
```

---

## Running commands

### Words, quoting and expansion

A command is words separated by spaces. Each word may contain pieces that
dksh *expands*, that is, replaces with something else before the program sees
it. A *glob* is a pattern such as `*.txt` that stands for the matching file
names. There are three rules that fix bash:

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
| `$name`, `$name.field` | variable (then `env`); `.field` applies only if the value is a map or object. In a quoted string `$name` takes only the name: write `"${env.HOME}"` (`"$env.HOME"` warns, E0129) |
| `${expr}` | any expression, converted to a string |
| `$(cmd)` | output of `cmd` as a string, one trailing newline removed |
| `@(cmd)` | output of `cmd` as an array of lines, spliced as separate arguments (whole word only) |
| `@name` | splice an array (whole word only) |
| `~`, `~user` | home directory (start of a word only) |
| `~+`, `~-` | an error: bash's current and previous directory are `cwd()` and `env.OLDPWD` here |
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

A *pipeline* is several programs in a row, joined by `|`, where each one reads
what the one before it writes.

- `a | b | c` connects standard output to standard input. The pipeline
  **fails if any command in it fails**, not just the last one. (An upstream
  command killed by SIGPIPE, as in `yes | head -n 1`, does not count.)
- `debug.pipeStatus()` is an array with the status of each step of the last `|`
  pipeline run by this shell (not one inside `$( )`). A single command does not
  change it.
- `a && b` runs `b` only if `a` succeeded, `a || b` only if it failed.
- `cmd &` runs in the background. The `&` ends the command, so
  `make & echo started` is two.
- A standalone `}` word always ends a command; quote it to pass a brace: `echo '}'`.

### Value pipe `|>`

**In short:** `|>` hands a list, a map or any other value from one step to the
next, so you can filter, sort and reshape data without parsing text. Use it
when you would reach for `grep`, `sort` and `awk` on structured data.

`|` connects processes with bytes. `|>` passes a *value* along, in the shell,
so arrays, maps and objects stay intact. `x |> f(a)` is `f(x, a)`, and `x |> f`
is `f(x)`. A chain may continue on the next line when it starts with `|>`.
Start with a list of records (maps with the same keys):

```dksh run
var people = [{name: "Ann", age: 31}, {name: "Bo", age: 20}, {name: "Cy", age: 44}]
var names = people
	|> where(.age > 25)
	|> map(.name)
print("${names}\n")
print("${people |> sortBy(.age) |> first(1)}\n")
print("${people |> count}\n")
```

```output
["Ann", "Cy"]
[{name: "Bo", age: 20}]
3
```

`where(.age > 25)` keeps the records whose `age` is above 25, and `.name` means
"the `name` of each item". Each step gets the result of the one before. The
table of stages is further down, and `help NAME` shows each one with an example.
A real program works the same way when it can give JSON, as here:

```dksh
var ifs = json.parse($(ip -j addr))             # external JSON tool into values
var names = ifs
	|> where(fn(i) {
		return i.operstate == "UP"
	})
	|> map(fn(i) {
		return i.ifname
	})
print("${names}\n")
```

#### A command as the source

A command, or a `|` pipeline, before `|>` hands over its output item by item.
The items are records (maps) when a [description file](#description-files) says
how to ask the program for JSON, and lines of text otherwise.

```text
ls /etc |> where(.size > 4096) |> sortBy(.size) |> select(.name, .size)
journalctl -f |> where(.MESSAGE =~ "error")     # journalctl has a description that comes with dksh
var big = $(ls -l |> where(.size > 1024))       # the result as a value
$big |> map(.name) |> command wc -l             # a variable starts with $
```

- At the start of a line a bare word is always a command and a variable is
  written `$name`. `ls |> ...` runs the program `ls` even if you have a
  function `ls`; `ls() |> ...` starts from the function's result.
- `$( )` containing stages gives the value itself (a list for records), not a
  string. Without stages or a program after `|>`, `$( )` is unchanged.
- Items are read as they arrive. When a stage has had enough, the command is
  stopped: `yes |> first(2)` prints two lines and ends, the way `yes | head -2`
  does. Which stages work item by item and which must see the whole input is
  listed under [What streams and what is held](#what-streams-and-what-is-held).
- If the command fails, or writes something that is not the JSON it promised,
  the chain raises an error, just as a failed command does. A command that a
  stage stopped early is not a failure: the stage stopped it (the status of a
  step is in `debug.pipeStatus()` when the source is a `|` pipeline).
- A source pipeline whose first step fails is named by that step:
  `ls /nonexistent | cat |> count` ends with "command failed with status 2:
  `ls /nonexistent`", as `ls /nonexistent | cat` does.
- **Ctrl-C** at the prompt ends the whole statement: the commands are stopped,
  no program that was still to start is started, and the status is 130.
  **Ctrl-Z** stops the commands of the chain and the statement with them; it is
  listed by `jobs` (`[1]+ Stopped  sleep 60 |> count`) and `fg` goes on where it
  stopped. `bg` refuses it, because the shell itself is reading the output and
  cannot go on without it. Ctrl-Z does nothing to a stage that is only dksh
  itself (`seq 1 3 |> each(f)`, a producer): no program is running that could
  be stopped. See [Job control](shell.md#job-control-and-signals).

#### Stages

These names are stages directly after `|>`. A function of your own with the
same name wins. `help NAME` shows each with an example.

**One rule for lists and chains.** The stages that take a field or a function of
the item (`where`, `sortBy`, `groupBy`, `uniq`, `any`, `all`, `each`, `map`,
`select`, `reject`) also work as a function with the list first. `where(items,
.age > 30)` is `items |> where(.age > 30)`: the same words, the same arguments
(`.field` or a function), the same result. There is no separate `filter` or
`sort` function; `sortBy` with no argument sorts the items themselves.

```dksh
var people = [{name: "Ann", age: 31}, {name: "Bo", age: 20}]
print("${where(people, .age > 30)}\n")                  # [{name: "Ann", age: 31}]
print("${people |> where(.age > 30) |> count()}\n")     # 1
print("${sortBy([3, 1, 2])} ${sortBy(people, .name)[0].name}\n")   # [1, 2, 3] Ann
print("${sortBy([3, 1, 2], (a, b) => b - a)}\n")        # [3, 2, 1]
```

In the table, `cond` is a test on one item (such as `.age > 25`), `f` is a
function, `n` is a number, and `.a` names a field of a record. The most used
ones, on a small list:

```dksh run
var people = [{name: "Ann", age: 31}, {name: "Bo", age: 20}, {name: "Cy", age: 44}]
print("${people |> map(.name) |> first(2)}\n")     # the first two names
print("${people |> skip(1) |> map(.name)}\n")      # all but the first
print("${people |> select(.name) |> last(1)}\n")   # keep only the name field
print("${[1, [2, 3]] |> flatten}\n")               # inner lists spread out
print("${[1, 2, 2] |> uniq}\n")                    # each item once
print("${[1, 2, 3] |> reduce((total, x) => total + x, 0)}\n")   # add them up
```

```output
["Ann", "Bo"]
["Bo", "Cy"]
[{name: "Cy"}]
[1, 2, 3]
[1, 2]
6
```

`reduce` takes two things: a function that gets the result so far and the next
item, and the value to start with (here 0).

| Stage | Result | Holds in memory |
|---|---|---|
| `where(cond)` | the items for which it is true | item |
| `first(n)`, `first` | the first `n` items; without `n`, the first item or `null` | item; stops the source |
| `last(n)`, `last` | the same from the end | `n` items |
| `skip(n)`, `drop(n)` | all but the first `n`, all but the last `n` | item; `n` items |
| `takeWhile(cond)`, `skipWhile(cond)` | the items before, and from, the first one for which `cond` is false | item; `takeWhile` stops the source |
| `chunks(n)`, `window(n)` | the items in lists of `n`, and every run of `n` in a row | `n` items |
| `uniq`, `uniq(.a)` | the first of each equal item; no sorting needed | one key per distinct item |
| `any(cond)`, `all(cond)` | `true` or `false` | item; stops at the answer |
| `compact`, `compact(.a)` | without nulls, or records where `.a` is null | item |
| `select(.a, .b)`, `reject(.a)` | only, or all but, those fields | item |
| `get(.a)`, `get("a.b")` | the value of a field | item |
| `columns`, `schema` | the field names; the names with their types | all |
| `insert("n", v)`, `update("n", v)`, `upsert("n", v)` | add, change, or set (add when missing) a field; `v` may be a function of the record | item |
| `rename("a", "b")`, `default("a", v)` | rename a field; fill in a missing or null one | item |
| `sortBy(.a, ...)` | sorted by fields or by a function; missing values last | all |
| `groupBy(.a)` | records `{key, count, items}` | all |
| `reverse` | last first | all |
| `map(f)`, `each(f)` | `f` of each item; call `f` for each and give nothing | item |
| `tap(f)` | call `f` and pass the item on | item |
| `flatten`, `flatten(.a)` | spread out inner lists | item |
| `enumerate` | records `{index, item}` | item |
| `append(x)`, `prepend(x)` | more items, from values or lists | item |
| `merge(r)`, `zip(list)` | add a record's fields; pairs | item |
| `join(other, .key)` | records of two lists that share a key value, as one record (`{left: true}` keeps unmatched rows) | all |
| `transpose` | a list of records as a record of lists, and back | all |
| `items` | a record as a list of `{key, value}` | one record |
| `find("text")` | the items, or records with a field, that show the text; case ignored | item |
| `union(list)`, `intersect(list)`, `except(list)` | set operations; each item once | all |
| `count`, `measure(.a)` | how many; `{count, sum, min, max, avg}` | item |
| `reduce(f, start)` | one value from all | item |
| `from(fmt)`, `from("csv", {types: false})`, `to(fmt)` | read or write `"json"`, `"jsonl"`, `"csv"`, `"tsv"`, `"zsv"`, `"toml"`, `"yaml"`, `"xml"` or `"ziggy"` | `jsonl`, `csv`, `tsv`, `zsv`: line; the other formats, and `to`: all |
| `lines` | a string split into lines | item |
| `table`, `table("a", "b")` | the records drawn as a table, as a string | all |
| `list`, `list("a")` | each record one field a line, as a string | all |

#### What streams and what is held

The last column of the table says how much a stage keeps. "item" means that it
works on one item at a time and gives it on at once, so the source may be
endless and memory does not grow. "`n` items" is a window the size you asked
for. "all" means the stage cannot give its first item before it has seen the
last (`sortBy`, `reverse`, `groupBy`, `join`, `to`), or gives one value for the
whole input (`columns`, `schema`, `table`, `list`), so it reads everything first
and the cost is one value per item. A source that never ends gives no answer to
those: `yes |> sortBy` runs until the memory is gone.

The stages that stream also stop their source. When `first(n)`, `takeWhile`,
`any` or `all` has its answer it ends the chain, and a command that is still
writing is stopped (it gets SIGPIPE, then SIGTERM, then SIGKILL, as it would
from `| head`):

```dksh
print("${$(yes |> lines |> find("y") |> chunks(2) |> first(2))}\n")   # [["y", "y"], ["y", "y"]]
print("${$(yes |> window(3) |> first(1))}\n")   # [["y", "y", "y"]]
print("${$(yes |> takeWhile(l => true) |> drop(1) |> first(1))}\n")   # ["y"]
```

Cheap to say and easy to forget: `lines` splits each item at line breaks, so it
streams too; `table` and `list` do not, but they refuse text at its first line
(`yes |> table` is an error at once, not after the whole of the endless output).
`schema` and `columns` take records, as `table` does: text is an error
("needs records"), not an empty answer.

Each `window(n)` is a new list of `n` items, so a stream of `m` items makes `m`
lists and the copying is `m * n`: `window(1000)` over a million items copies a
billion values. The memory stays at `n` items if the windows are used as they
come (`first`, `each`, `count`) over a stream, and a list result holds them
all: `window(n)` over a list in memory (or into a variable) keeps `m * n` values,
so use a stream when the list is long. Keeping the last `n` items costs a
constant time per item; the copy of each window is the whole cost.

A string or a list in memory is already held, and the stages then give lists. A
program's output, a producer, `from("csv")` of such a stream and the other
stages above give sequences, which are read once.

**Formats.** `from("jsonl")`, `from("csv")`, `from("tsv")` and `from("zsv")`
(without options) read a stream of lines as it arrives. `json`, `toml`, `yaml`,
`xml` and `ziggy`, and `zsv` with options, need the whole text, so a stream
given to them is read to its end first; `to(fmt)` writes one string for the
whole input.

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

CSV and TSV take field names from the first line. A field that looks like a
number or a boolean is read as one: an integer (`-?(0|[1-9][0-9]*)` that fits
in an int), a float (with a fraction or an exponent, and finite), or `true` or
`false` in any case. Everything else is text: an empty field, `007`, `+5`,
`1e999`, `0x10`, an integer too large for an int, and a CSV field that was
written in quotes. `from("csv", {types: false})` (and `from("tsv", ...)`) keeps
every value as text. CSV is quoted as in RFC 4180. TSV has no quoting, so a
value with a tab or a line break cannot be written.

Given a stream of lines (a program's output, or a producer), `from("csv")`,
`from("tsv")` and `from("zsv")` give records as the lines arrive, so `first(10)`
stops the program early and `count`, `measure`, `last` and `uniq` hold no more
than they need. Given a string or a list they give a list. `zsv` with options
(`check`, `partition`, `dense`) and the formats `json`, `toml`, `yaml`, `xml` and `ziggy`
need the whole text. `jsonl` is read line by line as well.

**Odd input.**

- A UTF-8 byte order mark at the start of the text (many Windows tools write
  one) is no part of the data: `from("json")`, `"jsonl"`, `"csv"`, `"tsv"`,
  `"zsv"`, `"toml"`, `"yaml"`, `"xml"` and `"ziggy"` skip it, and so do the
  `parse` and `load` of `json`, `ini` and `envfile`.
- A line ends at LF or at CR LF (Windows), and neither is part of it. This holds
  for the `lines` stage, `text.lines`, `file.lines` and `input()`; a carriage
  return at the end of the last line goes too. So a script that reads a Windows
  file line by line and joins the lines again writes plain LF line ends: use
  `text.unix2dos` to get CR LF back. A command's output piped straight into
  another stage, without `lines`, keeps the carriage return. The CSV and JSON
  readers accept both line ends.
- No input is no items for `from("csv")`, `"tsv"`, `"zsv"` and `"jsonl"`, and
  the empty document for the formats that always give one value: `from("toml")`
  of nothing is `{}` (a TOML file is a table, and an empty file is an empty
  table). `from("json")` of nothing is an error (a JSON text has one value), and
  `from("yaml")` of nothing is `null`.
- `nan` and `inf` can be read: TOML (`a = nan`, `b = -inf`) and YAML (`.nan`,
  `.inf`), and JSON numbers too large for a float (`1e400`) give them, and so
  does arithmetic. Reading and showing them is fine (`{a: nan}`). Writing them
  follows what the format can say: `to("yaml")` writes `.nan` and `.inf`,
  `to("toml")` writes `nan` and `inf`, `to("csv")` and `to("tsv")` write the
  words, and `to("json")` and `to("jsonl")` refuse, because JSON has no such
  numbers. The error names the stage and where the value is:
  `to("json"): the value at $.a[1] is inf, which JSON cannot hold`.
- `to("csv")` of an empty list is the empty string: with no records there are
  no field names to make a header of. A string is shown with a line end, so the
  prompt shows an empty line; `x |> to("csv")` as a value is `""`.

```dksh
var lines = $(command printf 'a\r\nb\r\n' |> map(l => text.trimEnd(l, "\r")) |> to("json"))
print("${lines}\n")   # ["a","b"]
print("${$(command printf '\xef\xbb\xbf[1, 2]' |> from("json"))}\n")   # [1, 2]
print("${$(printf 'a = nan\n' |> from("toml"))}\n")   # {a: nan}
```

A JSON document may be of any size when it is read with `file.read(path) |>
from("json")` or `json.load`. Read from a program (`cat big.json |>
from("json")`), a single line longer than 16 MiB is refused with "wrote more
than 16 MiB without ending a record", so that a program that never ends a line
cannot fill the memory; a document with line breaks has no such limit.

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

**Other items** arrive as lines on standard input, **as they are made**. The
program is started when the first item has arrived and is given the next ones as
it reads them, so `yes |> command cat |> first(2)` and a producer that never ends
(`fn g() { while true { yield 1 } }; g() |> command cat`) work, and a slow source
(`tail -f log |> grep --line-buffered x`) is answered as it goes. The shell reads
the program's output meanwhile, so neither side waits for the other. Giving
stops, and the source with it, when the program has read enough or ended: the
shell sees a closed pipe (EPIPE) as `| head` does, so `yes |> head -n 1` ends at
once with the status of `head`. A program that never reads (`yes |> command
sleep 5`) is simply written to until the pipe is full, and then waited for.
Records are different: they name files, so all of them must be known before the
program starts (see above), and the source is read to its end first. A source
that gives text first and a record later is an error ("fed records or text, not
both").

Items given to a program are text, numbers, booleans and dates, one per line;
a list or a record among text is an error.

```dksh
print("${$(seq 1 4 |> command grep -v 2)}\n")   # ["1", "3", "4"]
print("${$(seq 1 3 |> command cat | tr 1 X)}\n")   # ["X", "2", "3"]
print("${$(yes |> command cat |> first(2))}\n")   # ["y", "y"]
```

With no items at all the program is not run. At the end of a statement it writes
to the terminal itself, so pagers and editors work and `> file` applies to it.
Before another `|>`, or inside `$( )`, its output becomes items.

#### Mixing `|` and `|>`

`|` joins programs with bytes and `|>` passes values. They mix in one
direction: a `|` pipeline may come first, and nothing joined by `|` may come
after a `|>`.

```text
ls /etc | head -3 |> count()               # 3: bytes first, then values
echo hi | cat |> map(upper)                # HI
ls /etc |> first(2) |> tr a-z A-Z          # values first, then a program
```

- **`|` before `|>`.** The pipeline's output reaches the chain as items, one
  per line, so use a stage that works on items (`map(upper)`, `count()`,
  `where(...)`). A function that wants one string gets a sequence and fails:
  `echo hi | cat |> text.upper()` is error E0018. To use the whole output as one
  string, take it with `$( )`: `$(echo hi | cat) |> text.upper()`.
- **`|` after a stage is an error**, ``a `|>` chain cannot continue with `|` ``.
  To send the values to a program, make that program the next step with `|>`
  (see [Giving items to a program](#giving-items-to-a-program)), as in
  `|> tr a-z A-Z` above. Its output becomes items again before another `|>`.
- **`|` after a program is part of that program's command.** After `|>` there
  is either a stage (`map`, `first`, `count`, ...) or a program, and a program
  takes its own pipeline: `seq 1 3 |> command cat | tr 1 X` runs `cat | tr 1 X`
  as one command that is given the items, and `|> first(1) | cat` is an error
  because `first` is a stage. The rule has no other exception: a `|` can
  follow only what is a program.

#### Shell state

`jobs`, `history` and `which name...` give records before `|>`:

```text
history |> where(.status != 0) |> last(5) |> select(.command, .dir)
jobs |> where(.state == "stopped")
which ls cd |> select(.name, .kind)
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
╭───┬───────────┬───────────┬────────┬──────────────────╮
│ # │   name    │   type    │  size  │      mtime       │
├───┼───────────┼───────────┼────────┼──────────────────┤
│ 0 │ notes.txt │ file      │ 4.9 KB │ 2026-12-08 06:42 │
│ 1 │ src       │ directory │  160 B │ 2026-12-07 21:03 │
╰───┴───────────┴───────────┴────────┴──────────────────╯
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

A command that starts a `|>` chain (`df -h |> where(...)`, in a script too) drops
the pure formatting options on that list (`-h`, `--human-readable`, and `-H`, `-k`,
`-m`, `-P`, `-B` where a description lists them) before it asks for JSON, because a
program such as util-core's `df` refuses `--json` together with them and the chain
sees plain numbers anyway. Options that change which fields or rows there are, such
as `-i`, `-T` and `--output`, are never dropped: the program's own error is right.

In a table, sizes are in K, M, G (powers of 1024) and times are local; the
values given to `|>` are the plain numbers. A missing value is `-`, control
characters are escaped, `"total": true` rows come last under a line, and
`..._bytes` fields are not shown. When the terminal is too narrow the rightmost
columns are left out, or each record is listed one field a line;
`ls |> list` shows everything. Column widths come from the first 200 records,
or those that arrive in the first fraction of a second from a slow source.
`NO_COLOR` turns color off.

`text.width(s)` says how many columns a string takes on a terminal. Some terminals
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

*JSON* is a common text format for data: `{"name": "a", "size": 3}`. The file
above says: the program is `ip`, add `-json` to its arguments to get JSON, and
show these three columns. Each *key* in the table below is a name you may write
in such a file; "the arguments" are written as a list, as `["-json"]`.

| Key | Meaning |
|---|---|
| `version` | must be `1` |
| `command` | the program's name, as in the file name |
| `identify` | optional: text that `NAME --help` must contain, so that another program of the same name is not given options it does not know. Without it nothing is checked, so write it when other programs of that name exist |
| `json_args` | the arguments that turn JSON on |
| `json_in_args` | the arguments that make it take records on standard input |
| `json_in_needs` | options that must then be given, such as `-t` for `cp` |
| `path_key` | the field of its records that names the file (default `path`) |
| `shape` | `"map"` when its whole output is one record |
| `json_args_at` | `"end"` to add them after your arguments instead of before; `"subcommand"` to add them right after the subcommand (`zfs list -j`) |
| `columns` | which fields to show, and in what order, on a terminal; needed for a table at the prompt, unless `shape` is `"map"` |
| `types` | fields that are `"bytes"`, `"epoch_seconds"` or `"percent"`, for display |
| `table_options` | options that still give a table at the prompt: `"-a"`; `"-x="` or `"--name="` when it takes a value |
| `table_drop_options` | options that also keep the table but are left off the command line, such as `"-h"`, written the same way |
| `table_operands` | `true` when naming things still gives a table (`systemctl list-units 'ssh*'`) |
| `prompt` | `false` to give records to `\|>` but never replace the program's own output at the prompt |
| `records_key` | the output is an object and the list is under this key, as in `lsblk`'s `{"blockdevices": [...]}`; a path such as `"report.0.lv"`; or `"*"` for the only list in the object; where it is a map of records keyed by name (`zfs list -j`) its values are the records |
| `subcommands` | an object of entries named by subcommand words, `"list-units"` or `"volume ls"`; `""` is for none. An entry may have `json_args`, `json_args_at`, `records_key`, `path_key`, `shape`, `columns`, `types`, `table_options`, `table_drop_options`, `table_operands` and `prompt`, each in place of the outer one |
| `value_options` | options whose value is the next word, so that it is not taken for a subcommand: `"-H"`, `"--host"` |
| `no_json_options` | with one of these the program is left alone and `\|>` gets its lines: `"--format"`, `"--help"` |
| `only_options` | JSON is asked for only when every option given is in this list (`[]` for none at all). For a program whose other options act, or take no JSON |

The longest entry of `subcommands` that the words begin with applies. When none
does, the outer keys do; without outer `json_args` the program is not
described. A file that identifies the program and gives no `json_args`,
`json_in_args` or `subcommands` turns description off for it.

Other keys are ignored, silently, so that a later format can add some. The
program must write one JSON object per line or one array, or an object holding
the array (`records_key`). Relative directories are skipped, so a file in the
current directory is never used. util-core (0.6.0 and later) and util-unix
(0.8.0 and later) install descriptions for their commands; every key they use
is in the table above. Their commands that take file names have `--json-in`:
with `json_in_args` dksh gives them records on standard input instead of file
names on the command line, and with `json_in_needs` it refuses, before running
anything, when you left out an option such as `cp -t DIR`. `shape: "map"` is
for one object from names to values (`env`, `printenv`, `stty -a`); it is
shown as one record.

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
| FreeBSD: `df`, `ps`, `mount`, `sockstat`, `arp -a`, `jls` (through their `--libxo json`) | listing | `df` only |
| FreeBSD: `zfs list`/`get`, `zpool list`/`status`/`get` (OpenZFS 2.3 and later, `-j`; pool GUIDs do not fit an int, so `zpool` numbers stay text) | datasets and pools, with `properties` as `{value, source}` | no |
| `npm ls`/`outdated`, `cargo metadata`, `ffprobe`, `gh` (`pr`, `issue`, `release`, `repo`, `run` `list`) | one record or a list | no |
| `sensors`, `ethtool DEVICE`, `iostat`, `mpstat` | readings | no |
| macOS: `system_profiler`* (any data type) | the one list in the report | no |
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

Redirection connects a command to a file. A program has three streams: standard
input (`stdin`, number 0), standard output (`stdout`, 1) and standard error
(`stderr`, 2). *Truncate* means the file is emptied first; *append* means new
text goes after what is there. The `2` in `2> file` is the number of the error
stream.

| Form | Meaning |
|---|---|
| `> file` | stdout to file (truncate) |
| `>> file` | append |
| `< file` | stdin from file |
| `2> file`, `2>> file` | stderr to file |
| `&> file`, `&>> file` | stdout and stderr to file (truncate, append) |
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

`> file` with no command empties the file, or creates it. `0<` and `1>` are
`<` and `>`. No other descriptor exists: `3> f`, `0> f`, `>&2`, `>&3` and `3>&-`
are syntax errors, found before any file is opened (to pass the number as a
word, write a space: `echo 3 > f`). `>|` and `<>` do not exist either.
Redirection targets are expanded like any word and must produce exactly one
argument. If the file cannot be opened, the command does not run and has failed
with status 1: `||`, `if`, `!`, `status()` and `set +e` treat it like any failed
command, after the message is printed; otherwise the script stops, and
`catch (e: FileError)` can take it. The message is:

```
error: cannot open /nonexistent/file for writing: No such file or directory
 --> script.dksh:1:9
  |
1 | echo hi > /nonexistent/file
  |         ^^^^^^^^^^^^^^^^^^^
```

### Capturing output and status

To *capture* is to keep what a command says in a variable instead of letting it
reach the screen. `$(...)` gives its output as one string, `@(...)` as a list of
lines, and `status(...)` gives only the exit status.

```dksh
var host = $(hostname)                       # string, trailing newline removed
var lines = @(printf 'a\nb c\n\nd\n')        # ["a", "b c", "", "d"]
print("${len(lines)}\n")                            # 4

print("${status(true)} ${status(false)} ${status(sh -c 'exit 7')}\n")   # 0 1 7
var rc = status(grep -q nomatch /etc/passwd)
if (status(test -d /tmp) == 0) {
	print("tmp exists\n")
}
print("${status(no-such-command-xyz)}\n")           # 127   (status() never raises)
```

A bare `status` (a command) or `status()` (in an expression) is the exit status
of the last command, as `$?` is in bash. Reading it does not change it. After
a pipeline it is the pipeline's status; `debug.pipeStatus()` has each step.

```dksh
set +e
sh -c 'exit 3'
status                     # 3
var rc = status()          # 3 too
print("${status(true)} ${rc}\n")    # 0 3
true
```

`status(cmd)` leaves the last status alone: above, `status(true)` ran `true`,
yet `status` still says 3.

In the branch of an `if` on a command, `status` is that command's own status, as
`$?` is in bash, so the `else` can say why it was taken:

```dksh
if grep -q nosuchuser /etc/passwd {
	print("found\n")
} else {
	print("grep gave ${status()}\n")     # grep gave 1
}
```

Status 1 from `grep` means it found nothing; 2 would mean it could not read the file.

A branch in which no command runs leaves the status the script had before the
`if`, and an `if` on an expression, `if (n > 3)`, never changes it.

`$( )` and `@( )` hold one command, or commands joined with `|`, `&&` or `||`.
A `;` or a new line inside is a syntax error. If the captured command fails, the failure is an error (except inside
`status()`, an `if`/`while` condition, or the left of `&&`/`||`).

`capture(cmd)` gives all three results at once, as a map with `out`, `err` and
`status`. Like `status()` it never raises for a failed command, and one
trailing newline is removed from each stream.

```dksh
var r = capture(ls /nonexistent)
if (r.status != 0) {
	print("ls said: ${r.err}\n")
}
```

A line that only calculates `status(COMMAND)` and does nothing with the number is
an error.

### Built-in commands

Every builtin takes `--help` (and a lone `-h`, where `-h` is not an option), which
prints the page `help NAME` prints and runs nothing, even in a pipeline. An option a
builtin does not have is one error for all of them, status 2:
`NAME: -x: invalid option`, then `NAME: usage: ...` from the same text `help`
shows, then a line pointing at `help NAME`. Too many or too few operands read
the same way (`NAME: too many arguments`). `--` ends the options of a builtin
that takes operands. `echo` and `kill` read what follows them as words and
signals, so only `--help` is special there. In the shell, `cd -<Tab>` offers
the options of `cd`, taken from the same text.

In the first column, square brackets mean "optional" (do not type them), `|`
means "one of these", and `...` means "any number of". A *job* is a command line
you started that is still running or stopped; `%1` is job number 1. A *signal*
is a short message sent to a running program, such as `TERM` for "please stop".

| Command | Meaning |
|---|---|
| `echo [-neE] [word...]` | write the words with one space between and a newline; `-n` no newline, `-e` reads backslash escapes (`\n \t \e \xHH \uHHHH \0NNN \c`), as in bash |
| `cd [-L\|-P [-e]] [dir]` | change directory; no argument = `$HOME`; `cd -` = previous; sets `env.PWD`/`OLDPWD`. `-L` (default) keeps symbolic links in the name, `-P` resolves them; `--` ends the options; `$CDPATH` is searched for a relative name; `cd --help` shows the help page |
| `pwd [-L\|-P]` | print the working directory, links kept (default) or resolved |
| `exit [n]` | exit with status `n` (default: last status); `--` ends the options |
| `source file` | run a file in the current global scope; one file, no more |
| `set -e` `set +e` `set -x` `set +x` `set -h` `set +h` | stop at a failed command (the default) or go on; trace commands; remember where programs were found (the default) or look every time |
| `hash`, `hash -r`, `hash NAME`, `hash -d NAME` | show, clear, add or drop the remembered places of programs (see `docs/shell.md`) |
| `jobs [-lp]` `fg [%n]` `bg [%n]` `wait [-n \| %n]` `disown [%n]` | job control: `jobs -l` adds process ids, `-p` prints only them; `wait -n` waits for one job to end (127 when there is none) (see [Job control and signals](shell.md#job-control-and-signals)) |
| `kill [-s sig \| -sig] pid\|%n...`, `kill -l [n]` | send a signal (`TERM` unless given) to processes or jobs; `-0` only asks whether it is there |
| `exec cmd args...` | replace the shell with `cmd` |
| `history [-n] [-c] [RANGE] [WORD...]`, `history --pick` | `-c` forgets the history this shell holds (the file stays); print the command history, a range of it (`20..30`, `100..`, `..10`, or a count for the last N) without numbers with `-n`; `--pick` opens the full screen picker (records before `\|>`, with time, folder and status) |
| `which [-a] name...` | say where each name comes from: a function, a builtin or a program on `PATH`; `-a` lists every match; status 0 only when all were found. (`type(x)` is the type of a value; there is no `type name`) |
| `command name args...` | run the built-in or program, skipping functions; `command -v name` prints what would run (status 1 if nothing), `-V` describes it |
| `umask [-S] [mode]` | show or set the file creation mask (octal); `-S` shows it as `u=rwx,g=rx,o=rx` |
| `ulimit [-HS] [-a] [-cdflmnstuv] [n\|unlimited]` | show or set resource limits (units as in bash; no flag sets both soft and hard) |
| `help [name]` | documentation; a full screen on terminals that can place the cursor, graphics and screen levels (colored, scrolls like `less`, `/` searches), `--text` or the text level for plain text (through `less -R` when long), `--no-color` for no colors |

```dksh
cd /tmp
cd -                       # prints and returns to the previous directory
fn greet() {
}
which ls cd greet          # ls is /usr/bin/ls ; cd is a builtin ; greet is a function
umask 027
```

A few details about single builtins:

- `echo` prints `--` like any other word. `command echo` still runs the builtin;
  `/usr/bin/echo` runs the separate program.
- `kill` is built into dksh. To run the program instead, write its path,
  `/bin/kill`. `kill -l 9` names a signal number.

`ulimit` limits what a program started from here may use, and `umask` sets
which permissions new files do **not** get. The letters `ulimit` takes, and the
unit of each:

| Letter | Limit | Unit |
|---|---|---|
| `-c` | size of a core dump | blocks of 512 bytes |
| `-d` | data | kB |
| `-f` | size of a file written (used when you give no letter) | blocks of 512 bytes |
| `-l` | locked memory | kB |
| `-m` | memory in use (resident) | kB |
| `-n` | open files | a count |
| `-s` | stack | kB |
| `-t` | CPU time | seconds |
| `-u` | processes | a count |
| `-v` | virtual memory | kB |

`unlimited` removes a limit and `-a` lists them all. There are two limits of
each kind: the soft one (`-S`) is enforced now, and the hard one (`-H`) is the
highest the soft one may be raised to. Showing a limit gives the soft one unless
you write `-H`. Only root can raise a hard limit, and asking for more than is
allowed is an error.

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
file.write("lib.dksh", "var count = 1\nfn add(a, b) { return a + b }")
source lib.dksh
count += 1
print("${add(count, 1)}\n")       # 3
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
fn ls(...rest) {
	command ls --color=auto @rest
}
```

---

## Errors

**In short:** when a command fails or something goes wrong, the script stops and
the message says which line, and why. You choose what to do instead:

| You want to | Write |
|---|---|
| ignore a failure | `cmd \|\| true` |
| act on a failure | `if ! cmd { ... }` |
| get the details (message, status, place) | `try { ... } catch (e) { ... }` |
| run cleanup however the block ends | `defer cmd` or `finally { ... }` |
| stop with your own message | `error("text")` |

The sections below give each one with an example. dksh errors are loud and
tell you where they happened.

```
error: command failed with status 2: ls /nope
 --> backup.dksh:2:2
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
  of `&&` or `||`, negated with `!`, or wrapped in `status(...)` or
  `capture(...)`;
- a pipeline fails if any command in it fails;
- at the interactive prompt, errors are reported and the prompt returns; the
  shell never exits because a command failed.

Some programs use status 1 for an answer, not a failure: `grep` found no match
(`grep -c` prints `0` and still exits 1), `diff` found a difference, `test` was
false. They stop a script like any other command, and the error says so in its
`help:` line. When the answer is what you want, take it with `capture`, which
keeps the output and the status and never raises:

```dksh
var r = capture(readelf -d hello | grep -c NEEDED)
print("${r.out} libraries (status ${r.status})\n")      # 0 libraries (status 1)
```

or ask for the status alone with `status(cmd)`, test it with `if cmd { }`, or
say you do not care with `cmd || true`.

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
if ! install {
	print("still going\n")
}
# cleaning up
# still going
print("${status(install)}\n")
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

### What an error tells you

An error says what happened, where, and (in the `help:` line) what to try. A few
examples of the kinds you will meet:

```
error[E0020]: file.read: cannot read reprot.txt: No such file or directory
help: there is no `reprot.txt` in `.`; there is a similar name: `report.txt`

error[E0019]: cannot iterate over int
help: a number is not a range; to count up write `0..n`, as in `for (i in 0..5) { }`

error[E0021]: cannot find module "./util"
help: looked for `util.dksh` and `util/main.dksh` in `.`, `~/.local/share/dksh/lib`, `/usr/local/share/dksh/lib` and `/usr/share/dksh/lib`

error[E0022]: json.parse: invalid JSON at line 1, column 2: expected a string key
help: line 1 of the text reads `{a: 1}`; JSON keys are in double quotes: `{"name": 1}`
```

File errors (E0020) explain the system's reason: a missing file offers a file of
nearly the same name, a missing folder says to `mkdir -p` it, a refused read or
write says to look at `ls -l` and `chmod`. Names other languages use (`toInt`,
`length`, `True`, `None`, `range`, `HOME`) get the dksh spelling in the `help:`
line. The messages for errors that have no code of their own still carry a
`help:` line when the fix is plain, such as an `else` arm missing from a
`switch` or a glob that matched nothing.

### All error codes

Every code, with what it means. `dksh --explain CODE` gives the cause and an
example. Codes below E0100 are errors; E01xx are mostly hints and warnings.

| Code | Meaning |
|---|---|
| `E0001` | A name that was never declared |
| `E0002` | A function that moved or was removed |
| `E0003` | Assigning to a name that was never declared |
| `E0004` | A command that does not exist |
| `E0005` | Declaring a name twice in one block |
| `E0006` | Changing a const |
| `E0007` | Too many or too few arguments |
| `E0008` | An operator given the wrong types |
| `E0009` | A condition that is not true or false |
| `E0010` | A list used as one argument |
| `E0011` | A field that is not there |
| `E0012` | A value that has no fields or methods |
| `E0013` | An index past the end |
| `E0014` | Text that is not a number |
| `E0015` | break or continue outside a loop |
| `E0016` | Dividing by zero |
| `E0017` | Calling a value that is not a function |
| `E0018` | A value of the wrong type (what it wanted, what it got, the conversion) |
| `E0019` | A `for` loop over something that is not a collection |
| `E0020` | A file that cannot be read or written (the reason, and what to do) |
| `E0021` | A module that `import` cannot find (the places it looked) |
| `E0022` | Text that is not in the format it was read as (line, column, the input) |
| `E0023` | A number was expected (`exit abc`) |
| `E0101` | then, do, fi and done |
| `E0102` | for without parentheses |
| `E0103` | bash or Python function syntax |
| `E0104` | = where == was meant |
| `E0105` | $(( )) |
| `E0106` | ${name:-value} |
| `E0107` | Here-documents |
| `E0108` | >&2 |
| `E0109` | export, unset, local, alias, and `set` with an option it does not take |
| `E0110` | Backticks |
| `E0111` | $1, $@, $? and the like |
| `E0112` | echo name where $name was meant |
| `E0113` | case and esac |
| `E0114` | $( ) at the start of a line |
| `E0115` | A command in the ( ) of if or while |
| `E0116` | A declaration, loop or assignment after && or \|\| |
| `E0117` | A comparison without parentheses |
| `E0118` | Braces without spaces, or a lone block |
| `E0119` | Reading input with read |
| `E0120` | A // comment |
| `E0121` | A keyword or value used as a name |
| `E0122` | A space before the parenthesis of a call |
| `E0123` | A variable that hides a built-in group |
| `E0124` | A map as a switch arm |
| `E0125` | Several statements inside $( ) |
| `E0126` | A file that cannot be run |
| `E0127` | A string escape that does not exist |
| `E0128` | Bash punctuation: `a=(1 2)`, `${#x}`, `<( )` and the like |
| `E0129` | `"$env.HOME"` in a string (a warning; a field takes braces) |

### try / catch / finally

```dksh
try {
	mkdir /root/forbidden
} catch (e) {
	print("failed: ${e.message}\n")
	print("at ${e.file}:${e.line}:${e.column}\n")
}
```

`try` runs a block; if something in it fails, the script does not stop but runs
the `catch` block, where `e` describes what happened. You read its parts with a
dot: `e.message` is the text, `e.line` the line number.

`e` is an object of one of these classes (a *class* is a kind of object; see
[Classes](#classes)):

| Class | Raised by | Fields |
|---|---|---|
| `Error` | `error("text")` and the language itself | `message` `file` `line` `column` `stack` |
| `CommandError` | a failed or missing command, `$( )`, `subshell` | also `status` `argv` |
| `FileError` | `file.read` `file.lines` `file.write` `file.append`, redirections | also `path` |
| `LockError` | `file.lock` that could not get its lock | a `FileError`: also `path` |

`stack` lists the active calls, innermost first. Each entry has `function`
(`"Class.method"` for a method, `"fn"` for an unnamed function, `null` for an
`import`) and the `file`, `line` and `column` it was called from. An error
prints as its message.

```dksh
try {
	error("boom")
} catch (e) {
	print("${e.message}\n")   # boom
}
try {
	false
} catch (e) {
	print("${e.status} ${e.argv}\n")   # 1 ["false"]
}
try {
	print("${1 / 0}\n")
} catch (e) {
	print("${e.message}\n")   # division by zero
}
try {
	file.read("/nope")
} catch (e) {
	print("${e.path}\n")   # /nope
}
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
	if (port > 65535) {
		error(BadPort(port))
	}
	return port
}

try {
	check(99999)
} catch (e: BadPort) {
	print("${e.port} ${e.message}\n")                  # 99999 bad port 99999
} catch (e: CommandError) {
	print("command failed: ${e.status}\n")
}
```

`error("message")` raises a plain `Error`; `error(obj)` raises your object.

**Ending with a chosen status.** `return 3` gives the caller the value 3 and leaves
the status alone, and `exit` ends the whole shell. To end a function or a script
with a status, raise a `CommandError`: `CommandError(message, status = 1)` (`argv`
is empty). If nothing catches it, the function stops there and its status is the
one given; a script ends with it, and at the prompt the message is shown and
`status` says what you gave. A script that exits with a documented status of its own
(usage 2, no journal 1) does it this way.

```dksh
fn needs(n) {
	if (n < 1) {
		error(CommandError("needs: n must be 1 or more", 2))
	}
	return n
}
try {
	needs(0)
} catch (e: CommandError) {
	print("${e.status} ${e.message}\n")   # 2 needs: n must be 1 or more
}
```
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
		print("deployed\n")
	} finally {
		umount /mnt/deploy          # always runs, even if rsync failed
	}
}

fn early() {
	try {
		return "value"
	} finally {
		print("cleanup runs on return too\n")
	}
}
```

Errors propagate up through functions. An error raised inside `finally`
replaces the pending one.

### Exit status

- `exit(3)` or `exit 3` ends the script with status 3.
- The status is a whole number from 0 to 255. A larger number wraps around
  (256 becomes 0). Something that is not a number, as in `exit no`, is an error.
- An uncaught failed command ends it with **that command's status**.
- Any other uncaught error ends it with status 1 (syntax and name errors: 2).
- A command that cannot be found fails with status 127; a file that cannot
  be run (no execute permission, a directory, a `#!` interpreter that is
  missing) fails with 126 and says which (E0126). Both are ordinary failed
  commands.

```dksh
exit(0)                       # explicit success
```

---

## Signals, cleanup and subshells

### trap

A *signal* is a message the system sends to a running program: `INT` when you
press Ctrl-C, `TERM` when something asks it to stop. To *trap* a signal is to
say which function runs when it arrives. The first argument is the signal's
name, the second the function.

`trap(signal, fn)` registers a function that runs **between statements** when
the signal arrives (a long-running foreground command finishes first).
`trap("EXIT", fn)` runs when the shell exits, including after an error. A signal
that has no trap of its own and ends the script (a `TERM` from `kill`, say) skips
it; to run it then too, trap that signal and call `exit` in the handler.
Setting a new function for a signal replaces the old one.

```dksh
const lock = "/tmp/myscript.lock"
file.write(lock, str(sys.pid()))
trap("EXIT", fn(sig) {   # always remove the lock file
	rm -f $lock
})
trap("INT", fn(sig) {
	print("interrupted\n")
	exit(130)
})
trap("USR1", fn(sig) {
	print("got ${sig}\n")
})

kill(sys.pid(), "USR1")                                # got USR1
trap("USR1")                                       # reset to the default
```

- Signals: `EXIT`, and any signal that `kill -l` lists (`HUP`, `INT`, `USR1`,
  `TERM`, `CHLD`, `WINCH` and so on), by name with or without `SIG`, or by
  number (`15` or `"15"`). `trap` and `kill()` read a signal the same way, and
  a number outside 1 to 31 is an error. `KILL` and `STOP` cannot be trapped.
- The handler receives the signal name as a string.
- `trap(sig)` or `trap(sig, null)` restores the default.
- An `INT` or `QUIT` that was already ignored when dksh started stays ignored
  in the programs it runs, as in `sh` (at the prompt they work as usual). `PIPE`
  is always at its default in them, so `yes | head -n 1` ends quietly even under
  a service manager that ignores it.
- In a script or `-c` string, a background job (`&`) ignores `INT` and `QUIT`, so
  Ctrl-C at the terminal ends the script and not its background jobs.

`kill(pid, sig = "TERM")` sends a signal; a negative `pid` signals a process
group. The command `kill` also takes job numbers:

```dksh
sleep 10 &
kill %1
if ! wait %1 {   # stopped it; plain `wait` is always 0
	print("stopped it\n")
}
kill -l 143                            # TERM
```

`sleep(seconds)`, `time.now()` and `time.measure(fn)` help with timing:

```dksh
var secs = time.measure(fn() {
	sleep(0.25)
})
print("${secs >= 0.25}\n")              # true
print("${time.now().unix > 1700000000}\n")        # true
```

### subshell

`subshell` runs a block in a *child*: a copy of the shell that runs on its own
and then ends (*forked* is the system's word for making that copy). `cd`, variable changes,
`env` changes and `exit` stay inside; the parent continues unchanged.

```dksh
var before = cwd()
subshell {
	cd /
	env.TEMP_VAR = "only here"
	print("inside: ${cwd()}\n")      # inside: /
}
print("${cwd() == before}\n")           # true
print("${env.TEMP_VAR}\n")              # null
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
print("${found.here} ${found.count} ${count}\n")    # / 2 1
```

The value is copied from the child, so only data can come back: `null`,
booleans, numbers, strings, lists, maps, datetimes, and members of an enum
declared outside the block. A function, object, class or sequence is an error
(return `list.collect(...)` of a sequence). `defer` and `finally` run in the child,
`exit 0` gives `null`, and a failure raises as above, with the child's own
message printed first.

It inherits the whole environment. Change `env` inside it to give the commands
there something else, or run one with an empty environment using
`env -i NAME=value command`.

---

## Classes

Classes are optional: a script that never uses `class` pays nothing for them.
A *class* describes a kind of thing: the data each one holds (its *fields*) and
the functions that act on that data (its *methods*). One thing made from a class
is an *object*, or *instance*.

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

	fn toString() {
		return "Mount(${self.device})"
	}
}

var usb = Mount("/dev/sdb1", "/mnt/usb")
usb.mount()
print("${usb}\n")                           # Mount(/dev/sdb1)
```

- A class has **fields** (`var name = default`) and **methods** (`fn`).
  `self` is the instance inside methods.
- Calling the class name constructs an instance and runs `init` with the
  arguments, if there is one. Field defaults are evaluated for each instance.
- Fields not declared in the class cannot be added later; assigning to or
  reading an unknown field is an error.
- Objects are reference values compared by identity.
- `str(obj)`, `print(obj)`, `printErr(obj)`, `"${obj}"` and
  `"${obj:10s}"` call `obj.toString()` if the class defines it, and show
  `<Mount object>` if not. `toString` must return a string. An object that is
  inside a list or a map is shown as `<Mount object>`: use
  `items |> map(str)` to turn them into text first.

### Inheritance

A class can build on another: the new *child* class has everything the *parent*
has, and may add or replace things. That is *inheritance*. A class has at most
one parent. `extends` names the parent and `super` means "the parent's version":

```dksh
class Base {
	var name = "base"
	fn init(name) {
		self.name = name
	}
	fn describe() {
		return "I am ${self.name}"
	}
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
print("${c.describe()}\n")                 # I am kid (extra 7)
print("${isInstance(c, Base)} ${isInstance(c, Child)} ${isInstance(Base("x"), Child)}\n")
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

## Structs

A `struct` is data: a value with typed fields that is **copied** when you store
it. A `class` (above) is a thing with identity: assigning it shares one object.

```dksh
struct Point {
	x: int = 0
	y: int = 0

	fn move(dx, dy) {
		self.x += dx
		self.y += dy
	}
}

var a = Point(1, 2)
var b = a                   # a copy
b.move(10, 10)
print("${a} ${b} ${a == Point(1, 2)}\n")
var named = Point(y: 5)     # fields by name; the others take their default
print("${named}\n")
```

```output
Point {x: 1, y: 2} Point {x: 11, y: 12} true
Point {x: 0, y: 5}
```

- A field is written `name: type` with an optional `= default`. The types are
  `string`, `int`, `float` and `bool`, or the name of another `struct` or an
  `enum`. A field without a default must be given: `Point(...)` names the one
  that is missing. A value of the wrong type is an error, when it is built and
  when the field is assigned later. An `int` given to a `float` field becomes a
  float.
- `Name(a, b)` fills the fields in the order declared; `Name(y: 5)` by name.
- **Copies.** Storing a struct in a variable, a field, a list, a map or a
  parameter copies it, and the copy holds copies of its inner structs. A function
  that changes its parameter changes its own copy. A method changes the struct
  it was called on, through `self`.
- `==` compares the fields; two classes are equal only when they are the same
  object.
- A struct has methods and an implicit `self`, as a class does, but no `extends`:
  to reuse another, hold it in a field.
- **Bytes.** `Header.unpack(layout, bytes)` reads the fields in the order
  declared from the bytes, as `bytes.unpack` does; `h.pack(layout)` writes them.

```dksh
struct Header {
	magic: string
	count: int
	offset: int
}

var raw = bytes.pack("<4sii", ["IWAD", 2306, 12371396])
var h = Header.unpack("<4sii", raw)
print("${h.count} ${h.pack("<4sii") == raw}\n")
```

```output
2306 true
```

**Which to use.**

| | `struct` | `class` |
|---|---|---|
| assignment | copies | shares one object |
| fields | typed, with defaults | untyped, with a default value |
| inheritance | none; hold it in a field | `extends` |
| equality | by field values | the same object |
| bytes | `Name.unpack`, `value.pack` | none |

Use a struct for a record: a point, a header, a configuration. Use a class for
something with identity or behaviour that others share: a connection, a window,
an error.

---

## Modules

A *module* is a script file that other scripts use for its functions. The file
marks what it offers with `pub` (public). Another script brings it in with
`import "file" as name` and then writes `name.thing`. Below, the first block is
the module and the second a script that uses it.

```dksh
# lib/disks.dksh
pub const version = "1.0"
const limit = 8                       # private
pub fn listDevices() {
	return ["sda", "sdb"]
}
pub class Device {
	var name = ""
	fn init(n) {
		self.name = n
	}
}
```

```dksh
import "lib/disks" as disks
print("${disks.version} ${disks.listDevices()}\n")       # 1.0 ["sda", "sdb"]
var d = disks.Device("sda")
print("${d.name}\n")                                    # sda
```

- `import` runs a file **once** and binds its `pub` declarations under the given
  name. `pub` goes before a top-level `const`, `fn`, `class` or `enum`; there is
  no `pub var`. Everything else is private to the file, and asking for it is an
  error.
- A module cannot be changed from outside.
- `import "x"` looks for the file `x`, then `x.dksh`, then `x/main.dksh`, so a
  library can be one file or a folder.
- **Where `import` looks**, in this order, and the first file found wins:
  1. A path that contains a `/` (`./helpers`, `lib/disks`, `../common/x`) is
     looked up first **relative to the directory of the file that imports it**,
     not the current directory, so a script finds its own files however it is
     started. An absolute path (`/opt/tools/x`) is used as it is.
  2. The user's library directory: `$XDG_DATA_HOME/dksh/lib` (default
     `~/.local/share/dksh/lib`).
  3. The system's: `dksh/lib` under each directory of `$XDG_DATA_DIRS` (default
     `/usr/local/share:/usr/share`), in the order listed.
- A **bare name** (`import "utils" as u`, no `/`) skips step 1: it is a library,
  looked up only in the directories of steps 2 and 3. To import a file that sits
  next to yours, write `import "./utils"`.
- A relative entry in `XDG_DATA_HOME` or `XDG_DATA_DIRS` is ignored, as the XDG
  rules say, so the current directory never becomes a library directory by accident.
- When nothing is found the error (E0021, `help E0021`) lists the directories it
  looked in. To try a source tree's modules without installing them, set
  `XDG_DATA_DIRS` to the `share` directory of its build (`zig build` leaves it in
  `zig-out/usr/share`).

### Shipped modules, and help for your own

A module that dksh ships is a `.dksh` file in `share/dksh/lib` (`/usr/share/dksh/lib`), and a drop-in in
`/etc/dksh/dkshrc.d` imports it for every shell: the systemd journal is `journal.read` there on Linux, `disk.partitions` and `disk.filesystem` read partition tables and file system signatures (read only, for
looking at a Windows disk from Linux), and `registry.open`, `registry.key`, `registry.get` read Windows registry hive
files, and `evtx.open` and `evtx.read` read Windows event logs as records, and `winfiles.hosts`, `winfiles.task` and `winfiles.unattend` read its plain files, and `migrate.read`, `migrate.show` and `migrate.tui` print dksh lines for what a bash or zsh startup file sets (a migration aid: for you to review, nothing is written). `manpage.toRoff` and `manpage.fromRoff` convert manual pages between Markdown and roff. The modules are described in [dksh-modules(7)](manpages/dksh-modules.md); each also has a README in `modules/`. You do the
same for your own: put the file in `~/.local/share/dksh/lib` and `import` it from your `dkshrc.dksh`. Group the
functions as the module's alias (`journal.read`), or leave them bare.

`module.help({name, summary, usage, details, example, kind})` tells `help` about what a module added, so that `help
NAME` works and the name shows in the list.

The `name` and `summary` are required, and a key that is not in that list is an error. A name is letters, digits,
`_` and `-`, with at most one dot; a command or a group cannot have a dot. `kind` is `"function"` unless you say
otherwise.

An entry with no group is listed under **Custom builtin**, at the bottom
of the list; a name with a dot (`journal.read`) belongs to the group before it and is listed under **journal (cust.
builtin)**. `kind: "group"` gives the group its own line. A name that dksh has for itself cannot be registered; a
second call with the same name replaces the first.

```text
module.help({name: "journal", kind: "group", summary: "The systemd journal."})
module.help({name: "journal.read", usage: "journal.read({n, unit})", summary: "Entries as records."})
```

---

## Regular expressions

A *regular expression* (*regex*) is a pattern that describes text, such as "some
digits, a dash, some digits". In it most characters stand for themselves and a
few have a special meaning (see [Syntax](#syntax)). dksh uses [regex-zig](https://github.com/BearzRobotics/regex-zig). Each search
is **guaranteed linear time** in the length of the input, so a bad pattern can never hang the shell on a big file. The
price: no backreferences and no lookaround (they are rejected when the
pattern is compiled).

### Creating and using

```dksh
const kv = regex('^(?<key>\w+)\s*=\s*(?<value>.*)$', "m")

for (line in file.lines("/etc/os-release")) {
	var m = kv.match(line)
	if (m != null) {
		print("${m.key} -> ${m.value}\n")
	}
}

if (env.HOME =~ '^/root') {
	print("running as root\n")
}
```

Use single quotes for patterns, so backslashes need no doubling.

`pattern` below is the value `regex()` gave you, under whatever name you chose.

| Call | Returns |
|---|---|
| `regex(expression, flags = "")` | a compiled regex; an invalid pattern is an error |
| `pattern.test(s)` | `bool` |
| `pattern.match(s)` | `null`, or a map: `0` is the whole match, `1`... the groups, named groups by name, plus `start` and `end` (in characters) |
| `pattern.matchAll(s)` | array of match maps |
| `pattern.replace(s, replacement, count = null)` | string; `$1`, `${name}`, `$$` in the replacement refer to groups; a function receives the match map; without `count` every match is replaced, `count = 0` replaces none, a negative count is an error |
| `pattern.split(s, limit = null)` | array of strings; `limit` is the most pieces, 1 or more, the last holding the rest |

```dksh
var found = regex('(\d+)-(\d+)').match("range 10-20 ok")
print("${found[0]} ${found[1]} ${found[2]} ${found.start} ${found.end}\n")                   # 10-20 10 20 6 11
print("${regex('\d+').matchAll("a1b22c333")}\n")                 # three match maps
print("${regex('(\w)(\d)').replace("a1 b2 c3", '$2$1')}\n")      # 1a 2b 3c
print("${regex('(\w)(\d)').replace("a1 b2 c3", '<${1}>', 2)}\n") # <a> <b> c3
print("${regex('\d').replace("a1b2", fn(m) { return "[" + m[0] + "]" })}\n")   # a[1]b[2]
print("${regex('\s*,\s*').split("a , b,c ,d")}\n")               # ["a", "b", "c", "d"]
print("${regex(',').split("a,b,c", 2)}\n")                       # ["a", "b,c"]
```

An unmatched optional group is `null` in the match map.

Named groups, no match, and what `matchAll` and a bad pattern give back:

```dksh
const seq = regex('^(?<base>.+)\.(?<seq>[0-9A-F]{3})$')     # a name and a 3-digit hex suffix
var m = seq.match("kernel.0A1")
print("${m}\n")           # {0: "kernel.0A1", 1: "kernel", 2: "0A1", base: "kernel", seq: "0A1", start: 0, end: 10}
print("${m.base} ${m.seq} ${seq.match("kernel")}\n")         # kernel 0A1 null
print("${regex('\d+').matchAll("a1 b22")}\n")                # [{0: "1", start: 1, end: 2}, {0: "22", start: 4, end: 6}]
print("${regex('\d+').matchAll("none")}\n")                  # []
try {
	regex('(')
} catch (e) {
	print("${e.message}\n")      # invalid regex: unterminated group
}
```

A group counts both ways: `m[1]` is the first group, `m.base` the one named
`base`. `start` and `end` are positions in characters, `end` being one past the
last. `match` finds only the first match; use `matchAll` for every one.

### Syntax

Build a pattern in steps, and try each one with `pattern.test`.

**1. Plain characters** stand for themselves. `cat` matches `cat`, also inside
`bobcat`.

**2. One character out of several.**

| Pattern | Matches |
|---|---|
| `.` | any one character |
| `gr[ae]y` | `gray` or `grey` |
| `[0-9]` | any digit; a `-` between two characters is a range |
| `[^0-9]` | anything that is not a digit |
| `\d`, `\w`, `\s` | a digit; a letter, digit or `_`; white space |
| `\D`, `\W`, `\S` | the opposite of each |

**3. How many** of the thing before.

| Pattern | Means | Matches |
|---|---|---|
| `ab*c` | none or more | `ac`, `abc`, `abbc` |
| `ab+c` | one or more | `abc`, `abbc` |
| `colou?r` | none or one | `color`, `colour` |
| `\d{4}`, `\d{2,3}`, `\d{2,}` | 4; 2 or 3; 2 or more | digits |

They take as much as they can; with a `?` after them (*lazy*) as little.

**4. Groups** treat several characters as one thing. `(very )?good` matches
`good` and `very good`; `(cat|dog)s` matches `cats` and `dogs`, `|` meaning
or. A group's text can be read afterwards, as `m[1]`, `m[2]`; `(?<name> )`
gives it a name.

To make a whole word optional, put its space inside the group, so that the space
goes when the word does. `(very)? good` still asks for a space before `good`.

**5. Where it matches.** `^` is the start of the text and `$` the end (they
*anchor* the match), so `^cat$` matches only `cat`. `\b` is the edge of a word.

The characters `. * + ? ( ) [ ] { } ^ $ | \` have a meaning. Put `\` before one
to mean the character itself: `\.` is a real dot. Keep the brackets apart:
`[ab]` is one character, `a` or `b`; `(ab)` is the two characters `ab`;
`{3}` says how many.

```dksh
print("${regex('gr[ae]y').test("grey")} ${regex('^ab+c$').test("ac")}\n")        # true false
print("${regex('^(very )?good$').test("good")}\n")                              # true
print("${regex('^(very)? good$').test("good")}\n")                              # false
var m = regex('(\d+)x(\d+)').match("screen 80x24")
print("${m[1]} by ${m[2]}\n")                                                   # 80 by 24
```

The same in a table:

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
print("${regex('^\p{Lu}', "u").test("Ä")} ${regex('^\p{Lu}', "u").test("ä")}\n")   # true false
print("${regex('\p{Greek}+', "u").match("abc αβγ def")[0]}\n")                    # αβγ
print("${regex('\w+', "u").match("naïve!")[0]} ${regex('\w+').match("naïve!")[0]}\n")   # naïve na
print("${regex('hello', "i").test("HeLLo")}\n")                                   # true
print("${regex('^b', "m").test("a\nb")} ${regex('a.b', "s").test("a\nb")}\n")       # true true
var phone = regex('(\d{3}) - (\d{4})   # area, number', "x")
print("${phone.match("call 555-1234")[2]}\n")                                     # 1234
```

`\p{L}`, `\p{Lu}`, `\p{Nd}` match general categories and `\p{Greek}`,
`\p{Cyrillic}`, `\p{Han}` scripts (Unicode 18.0). `\P{..}` negates.

### Other languages

Literal text works as it is: `regex('день')`. A range such as `[A-Z]` is a run
of code points (see [Unicode](#unicode-utf-8-and-utf-16)), so each alphabet has
its own. Japanese has no capitals; it has two syllabaries and the kanji.

| Pattern | Matches |
|---|---|
| `[ぁ-ゖ]` | hiragana (or `\p{Hiragana}` with the `u` flag) |
| `[ァ-ヺー]` | katakana, with `ー`, the long vowel mark |
| `\p{Han}` | kanji and Chinese characters (`u` flag) |
| `[Ａ-Ｚ]`, `[０-９]` | full-width capitals and digits |
| `[А-ЯЁ]`, `[а-яё]` | Russian capitals and small letters |
| `[Α-Ω]` | Greek capitals |
| `[가-힣]` | Korean syllables |

```dksh
var line = "ラーメン ひらがな 漢字"
print("${regex('[ァ-ヺー]+').match(line)[0]}\n")        # ラーメン
print("${regex('\p{Hiragana}+', "u").match(line)[0]}\n")  # ひらがな
print("${regex('\p{Han}+', "u").match(line)[0]}\n")       # 漢字
print("${regex('день', "iu").test("ДЕНЬ")}\n")         # true
```

With the `u` flag `\p{L}` is a letter of any language, `\p{Lu}` a capital, and
`\w`, `\d`, `\s`, `\b` and `i` work beyond ASCII. `\p{Katakana}` alone does not
match `ー`, which Unicode counts as shared between scripts.

### Errors

Unsupported or invalid patterns fail with a pointer into the pattern:

```
error: invalid regex: backreferences are not supported (patterns must run in linear time)
  pattern: (a)\1
              ^^
```

---

## Unicode, UTF-8 and UTF-16

Unicode gives every character a number, its *code point*: `A` is 65, `é` is
233, `あ` is 12354. An *encoding* is the rule for storing those numbers as
bytes.

| Encoding | Bytes a character | Notes |
|---|---|---|
| UTF-8 | 1 to 4 | ASCII stays one byte. dksh text, and most files on Linux |
| UTF-16 | 2 or 4 | common on Windows; `utf-16le` (low byte first) and `utf-16be` |
| Latin-1 | 1 | only the first 256 code points |

`len(s)`, `s[i]` and slices count characters; `bytes.len(s)` counts bytes.
`"\u{3042}"` writes a character by its hex number, and `text.ord` and
`text.chr` go between characters and numbers.

```dksh
var s = "café あ"
print("${len(s)} ${bytes.len(s)}\n")        # 6 9
var data = text.encode("day", "utf-16le")
print("${bytes.len(data)} ${text.decode(data, "utf-16le")}\n")   # 6 day
```

### How UTF-16 works

UTF-16 counts in *units* of two bytes. Most characters are one unit; those above
U+FFFF, such as emoji, take two, called a *surrogate pair*. Which byte of a unit
comes first is the *byte order*.

| Character | Code point | `utf-16le` | `utf-16be` |
|---|---|---|---|
| `A` | U+0041 | `41 00` | `00 41` |
| `あ` | U+3042 | `42 30` | `30 42` |
| `😀` | U+1F600 | `3d d8 00 de` | `d8 3d de 00` |

A file usually starts with a *byte order mark*, the character U+FEFF, which
shows the order: bytes `ff fe` for little, `fe ff` for big.

### Reading and writing Windows files

The shipped `winfiles` module reads them for you:

```dksh
import "winfiles" as winfiles
file.write("win.txt", text.encode("\u{feff}one\r\n", "utf-16le"))
var t = winfiles.read("win.txt")
print("${len(t)}\n")        # 5
```

`winfiles.read` looks at the byte order mark, reads UTF-16 in either order or
UTF-8, removes the mark, and takes bytes that are not UTF-8 as Latin-1. Line
ends are left as they are, `\r\n` on Windows.

`text.decode` detects nothing: you name the encoding, and it keeps the mark.
Remove it, or `^` and comparisons fail: `text.trimPrefix(t, "\u{feff}")`. To
write a file that Windows takes for UTF-16, put the mark first, as above.

### Searching

The program `grep` reads bytes; convert a UTF-16 file first:
`iconv -f utf-16 -t utf-8 file | grep 'day'`. For patterns in other alphabets
see [Other languages](#other-languages).

Also: `é` can be one character or `e` and a combining accent, which look the same
and are not equal; a character such as `漢` takes two columns (`text.width`);
and a byte that is not UTF-8 counts as one character (`text.isUtf8` checks).

---

## ASCII and Latin-1

ASCII is the numbers 0 to 127 for the characters of English text. Latin-1
(ISO 8859-1) is its usual extension to 255, and Unicode uses the same numbers.
`text.ord(c)` gives the number of a character and `text.chr(n)` the character;
in a double-quoted string `\x41` (up to `\x7F`) and `\u{e9}` write one by its
hex number. Other sets also call themselves extended ASCII, such as the DOS
one (code page 437); their numbers above 127 differ.

Control characters (128 to 159 are more of them, not listed):

```text
dec hex char      dec hex char      dec hex char      dec hex char
  0  00  NUL        9  09  TAB       18  12  DC2       27  1B  ESC
  1  01  SOH       10  0A  LF        19  13  DC3       28  1C  FS
  2  02  STX       11  0B  VT        20  14  DC4       29  1D  GS
  3  03  ETX       12  0C  FF        21  15  NAK       30  1E  RS
  4  04  EOT       13  0D  CR        22  16  SYN       31  1F  US
  5  05  ENQ       14  0E  SO        23  17  ETB      127  7F  DEL
  6  06  ACK       15  0F  SI        24  18  CAN
  7  07  BEL       16  10  DLE       25  19  EM
  8  08  BS        17  11  DC1       26  1A  SUB
```

Often used: 0 is \0, 7 rings the bell, 8 is backspace, 9 is \t, 10 is \n (new line), 13 is \r, 27 is \e (escape).

Printable ASCII:

```text
dec hex char      dec hex char      dec hex char      dec hex char
 32  20  space     56  38  8         80  50  P        104  68  h
 33  21  !         57  39  9         81  51  Q        105  69  i
 34  22  "         58  3A  :         82  52  R        106  6A  j
 35  23  #         59  3B  ;         83  53  S        107  6B  k
 36  24  $         60  3C  <         84  54  T        108  6C  l
 37  25  %         61  3D  =         85  55  U        109  6D  m
 38  26  &         62  3E  >         86  56  V        110  6E  n
 39  27  '         63  3F  ?         87  57  W        111  6F  o
 40  28  (         64  40  @         88  58  X        112  70  p
 41  29  )         65  41  A         89  59  Y        113  71  q
 42  2A  *         66  42  B         90  5A  Z        114  72  r
 43  2B  +         67  43  C         91  5B  [        115  73  s
 44  2C  ,         68  44  D         92  5C  \        116  74  t
 45  2D  -         69  45  E         93  5D  ]        117  75  u
 46  2E  .         70  46  F         94  5E  ^        118  76  v
 47  2F  /         71  47  G         95  5F  _        119  77  w
 48  30  0         72  48  H         96  60  grave    120  78  x
 49  31  1         73  49  I         97  61  a        121  79  y
 50  32  2         74  4A  J         98  62  b        122  7A  z
 51  33  3         75  4B  K         99  63  c        123  7B  {
 52  34  4         76  4C  L        100  64  d        124  7C  |
 53  35  5         77  4D  M        101  65  e        125  7D  }
 54  36  6         78  4E  N        102  66  f        126  7E  ~
 55  37  7         79  4F  O        103  67  g
```

Latin-1:

```text
dec hex char      dec hex char      dec hex char      dec hex char
160  A0  nbsp     184  B8  ¸        208  D0  Ð        232  E8  è
161  A1  ¡        185  B9  ¹        209  D1  Ñ        233  E9  é
162  A2  ¢        186  BA  º        210  D2  Ò        234  EA  ê
163  A3  £        187  BB  »        211  D3  Ó        235  EB  ë
164  A4  ¤        188  BC  ¼        212  D4  Ô        236  EC  ì
165  A5  ¥        189  BD  ½        213  D5  Õ        237  ED  í
166  A6  ¦        190  BE  ¾        214  D6  Ö        238  EE  î
167  A7  §        191  BF  ¿        215  D7  ×        239  EF  ï
168  A8  ¨        192  C0  À        216  D8  Ø        240  F0  ð
169  A9  ©        193  C1  Á        217  D9  Ù        241  F1  ñ
170  AA  ª        194  C2  Â        218  DA  Ú        242  F2  ò
171  AB  «        195  C3  Ã        219  DB  Û        243  F3  ó
172  AC  ¬        196  C4  Ä        220  DC  Ü        244  F4  ô
173  AD  shy      197  C5  Å        221  DD  Ý        245  F5  õ
174  AE  ®        198  C6  Æ        222  DE  Þ        246  F6  ö
175  AF  ¯        199  C7  Ç        223  DF  ß        247  F7  ÷
176  B0  °        200  C8  È        224  E0  à        248  F8  ø
177  B1  ±        201  C9  É        225  E1  á        249  F9  ù
178  B2  ²        202  CA  Ê        226  E2  â        250  FA  ú
179  B3  ³        203  CB  Ë        227  E3  ã        251  FB  û
180  B4  ´        204  CC  Ì        228  E4  ä        252  FC  ü
181  B5  µ        205  CD  Í        229  E5  å        253  FD  ý
182  B6  ¶        206  CE  Î        230  E6  æ        254  FE  þ
183  B7  ·        207  CF  Ï        231  E7  ç        255  FF  ÿ
```

nbsp is a space that does not break a line; shy is a hyphen shown only where a line breaks; grave is the backtick.

---

## Formatted output

`print(a, b, ...)` writes its arguments separated by one space and **adds no
newline**: end a line with `\n` (`print("done\n")`). `printErr(...)` is the
same for standard error. `echo` is the command that ends its own line. In the
interactive shell, a line that `print` left unfinished is ended before the next
prompt.

Values are formatted where they stand, inside the string: `${value:spec}`,
with printf's codes after the `:`. It works in strings and in a command's words.
The *spec* says how the value should look. In `${price:8.2f}`, `8` is the least
width (spaces fill it up), `.2` asks for two digits after the point, and `f`
says it is a number with a fraction.

```dksh
var price = 3.5
var name = "né"
print("a ${1} ${true} ${[1, 2]}\n")              # a 1 true [1, 2]
print("${price:.2f} euros\n")              # 3.50 euros
print("[${42:5}][${42:-5}][${42:05}]\n")   # [   42][42   ][00042]
print("[${name:-8}][${name:8}]\n")         # [né      ][      né]
print("${255:x} ${255:#x} ${5:b} ${8:o} ${42:+}\n")   # ff 0xff 101 10 +42
print("no newline: ")
print("done\n")                            # no newline: done
echo "${price:8.3f}|"                    #    3.500|
```

| Part of the spec | Meaning |
|---|---|
| `-` | align left (needs a width); otherwise values align right |
| `+`, space | a sign, or a space, before a positive number |
| `0` | pad a number with zeros |
| `#` | `0x`, `0b` or `0` before `x`, `b` or `o`; keep `g`'s zeros |
| a number | the least width, in terminal columns, as `text.width()` counts |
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

### Color

There are two ways to color what a script prints. `term.style` names the color
and is the one to use:

```dksh
var bad = {fg: "bright-red", bold: true}
print("copy ", term.style("failed", bad), "\n")
```

It returns the text with the codes around it and the reset after it. It adds
none when output is not a terminal, when `TERM` is `dumb` or when `NO_COLOR` is
not empty, and a misspelled color stops the script. The settings are `fg`, `bg`,
`bold`, `dim`, `underline` and `reverse`; a color is `black`, `red`, `green`,
`yellow`, `blue`, `magenta`, `cyan` or `white`, the same with `bright-` in
front, or a number from 0 to 255. Keep styled text out of file names and data:
the codes are part of the string.

The other way is to write the escape sequence: the escape character, `[`, the
codes joined by `;`, and `m`. The escape character is `\e`, `\033` or `\x1b` in
a double-quoted string; single quotes leave it as written.

```dksh
print("\e[31mred\e[0m normal\n")
```

`\e[0m` is the reset. Without it the color stays on for everything printed
afterwards, the prompt included.

A user sets `NO_COLOR` (to anything but empty) to ask for no color.
`term.style` does that for you. With escape sequences it is the script's job:
dksh sends what you write, into files too. Check it yourself:

```dksh
var red = ""
var reset = ""
if ((env.NO_COLOR orelse "") == "") {
    red = "\e[31m"
    reset = "\e[0m"
}
print("${red}failed${reset}\n")
```

| Color | Text | Bright text | Background | Bright background |
|---|---|---|---|---|
| black | `30` | `90` | `40` | `100` |
| red | `31` | `91` | `41` | `101` |
| green | `32` | `92` | `42` | `102` |
| yellow | `33` | `93` | `43` | `103` |
| blue | `34` | `94` | `44` | `104` |
| magenta | `35` | `95` | `45` | `105` |
| cyan | `36` | `96` | `46` | `106` |
| white | `37` | `97` | `47` | `107` |

| Style | On | Off |
|---|---|---|
| bold | `1` | `22` |
| dim | `2` | `22` |
| underline | `4` | `24` |
| reverse | `7` | `27` |

| Code | What it does |
|---|---|
| `0` | resets everything |
| `39`, `49` | resets the text color, the background |
| `38;5;N`, `48;5;N` | text, background color number N (0 to 255) |
| `38;2;R;G;B`, `48;2;R;G;B` | text, background in red, green and blue (0 to 255 each) |

The last two rows need a terminal that has those colors. In `PS1`, put `\[` and
`\]` around each sequence so that it takes no width on the line. The
`/etc/issue` names such as `\e{red}` are not understood. `help color` has the
same tables at the prompt.

## Standard library reference

Common functions are global. The rest are in groups: `path`, `json`, `toml`,
`yaml`, `xml`, `plist`, `module`, `ziggy`, `zsv`, `envfile`, `ini`, `table`, `time`, `math`, `sys`, `cli`, `testing`, `bytes`, `term` and `ui`. A variable with a group's name
hides the group. Writing `path.base(x)` where `path` is such a variable is
warning E0123, given before anything runs (a variable that is a map may have a
field of that name, so it is a warning, not an error); `dksh -n` also warns where
the variable is declared. Names that are common for variables (`path`, `time`,
`json`) are allowed as names. Whatever is not a function here, such as copying a
whole directory tree or listing it in long form, is a command (`cp -r`, `ls -l`).

If you are new to the library, read it in this order: Output and input, Strings
and Collections (the everyday tools), [Files and paths](#files-and-paths), then
[Math](#math) and [Dates and times](#dates-and-times). The rest (terminal
screens, file formats, checksums, logging) you look up when you need it. The
tables are for looking things up; the examples show the result you will see.

Most functions fail with an error that names the function and says what is
wrong (`math.gcd: needs whole numbers, got float`). Where a group has errors
you are likely to meet, they are listed under its example.

### Output and input

| Function | Description |
|---|---|
| `print(...)` | write arguments separated by spaces; no newline (see Formatted output) |
| `printErr(...)` | same, to standard error |
| `input(prompt = "")` | read a line from standard input (`null` at end of input) |
| `term.readPassword(prompt = "")` | like `input` with terminal echo off |
| `file.lines(path = "-")` | lines of a file, or of standard input for `"-"` |
| `readStdin()` | all of standard input as a string |

A list prints as `[1, 2]` and a missing value as `null`. `print` writes to
standard output; `term.write` writes to the terminal (see Terminal screens).
An empty line in `file.lines` is the empty string `""`.

```dksh
for (line in file.lines("/etc/hosts")) {
	if (line =~ '^127') {
		print("${line}\n")
	}
}
```

#### Reading input

These take the place of bash's `read`.

| bash | dksh |
|---|---|
| `read -p "Name? " name` | `var name = input("Name? ")` |
| `read -s -p "Password: " pw` | `var pw = term.readPassword("Password: ")` |
| `while read line; do ... done` | `for (line in file.lines()) { ... }` |
| `all=$(cat)` | `var all = readStdin()` |

```dksh
var name = input("Name? ")             # null if the input has ended
if (name != null) {
	print("hello ${name}\n")
}

for (line in file.lines()) {            # e.g. ls | dksh script.dksh
	print("got ${line}\n")
}
```

To handle lines as they arrive, before the input ends, loop on `input`:

```dksh
while (true) {
	var line = input()
	if (line == null) {
		break
	}
	print("${line}\n")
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

A *collection* holds several items: an array or a map. A *sequence* is read one
item at a time; a *lazy* one does no work until it is read. In the calls below
`arr` is an array, `v` a value, `i` a position and `fn` a function of yours.

| Function | Description |
|---|---|
| `len(v)` | length of a string (characters), array or map |
| `list.push(arr, v)` | append (returns `null`) |
| `list.pop(arr)` | remove and return the last element (error if empty) |
| `list.insert(arr, i, v)` | put `v` before position `i`; `len(arr)` appends, negative counts from the end |
| `list.remove(arr, i)`, `list.remove(map, key)` | remove and return an item (`null` for a missing key) |
| `list.indexOf(v, x)` | position of the first `x` in an array, or of a substring (in characters); `null` if absent |
| `list.keys(map)`, `list.values(map)` | arrays of keys / values, in order |
| `sortBy(arr)`, `sortBy(arr, .field)`, `sortBy(arr, cmp)` | new sorted array: by the items themselves (numbers, strings or datetimes), by a field, or with `cmp(a, b)` returning a negative, zero or positive number |
| `map(arr, fn)` | new array of `fn(x)` for each element; on a sequence, a lazy sequence |
| `where(arr, fn)` | elements for which `fn(x)` is `true`; on a sequence, a lazy sequence |
| `list.collect(v)` | all items of a sequence as an array (a copy, for an array) |
| `list.repeat(v, n)` | a list of `n` copies of `v`; an array or map is copied for each place, so they are not shared |
| `list.find(items, cond)` | the first item that passes, or `null` |
| `list.merge(map, more...)` | a new map with the keys of them all; a later value wins |
| `list.shuffle(items)`, `list.sample(items, n)` | a new list in random order; `n` different items picked at random (an `n` larger than the list is an error). They use `math.random`'s numbers, so `math.seed(n)` repeats them; the list given is not changed |
| `list.sum(items)`, `list.any(items, cond)`, `list.contains(items, x)` | `math.sum`; the stage `any`; the operator `x in items` (also for a map's keys) |
| `list.sort(items, by...)`, `list.reverse(items)`, `list.unique(items, by...)`, `list.flatten(items, by...)`, `list.zip(items, other)`, `list.chunk(items, n)` | the stages `sortBy`, `reverse`, `uniq`, `flatten`, `zip` and `chunks`, called with the list first; they run the same code, so there is one behaviour. Added for those who look for these names in the group (they duplicate the stages) |
| `list.range(start, end, step = 1)` | the ints from `start` up to, not including, `end` (a negative `step` counts down); `for (i in 0..n)` counts without making the list; more than ten million numbers is an error |

### C libraries: `ffi`

A *shared library* is a file of ready-made functions that programs load, mostly
written in the C language. `ffi` calls such functions. dksh has no C library of its own, so a
helper program, `dksh-ffi`, does the calls; a crash in a C library kills only the
helper. The whole story, with the reason for the separate program, is in
[ffi.md](ffi.md).

| Function | Description |
|---|---|
| `ffi.open(path)` | load a shared library |
| `ffi.fn(lib, "name", ret, args, options)` | a function of the library, called like any function |
| `ffi.alloc(n)`, `ffi.free(p)` | zeroed bytes in the helper, and an `ffi.Pointer` to them (`null` is `NULL`) |
| `ffi.read(p, n)`, `ffi.write(p, bytes)` | bytes at a pointer |
| `Struct.at(p, layout)` | a struct whose fields stay in C memory (a view) |
| `ffi.errno()`, `ffi.close()` | C `errno` after the last call; stop the helper |

```dksh
var m = ffi.open("libm.so.6")
var pow = ffi.fn(m, "pow", "f64", ["f64", "f64"])
print("${pow(2, 10)}\n")
```

```output
1024.0
```

`ffi.open` takes the file name of the library. `ffi.fn` then takes four things:
that library, the function's name in it, the type it returns (`"f64"`, a
64-bit float) and a list of the types of its arguments (here two of them).

### Strings

| Function | Description |
|---|---|
| `text.chars(s)` | array of the characters |
| `text.width(s)` | columns the string takes on a terminal |
| `bytes.len(s)`, `bytes.slice(s, start, length = the rest)` | like `len` and a slice, counting bytes |
| `bytes.random(n)` | `n` bytes (0 to 1048576) from the system's random numbers, never from `math.seed`, as a binary string; show them with `bytes.hex` |
| `bytes.u8(s, at)`, `bytes.u16(s, at, {big})`, `bytes.u32(s, at, {big})`, `bytes.u64(s, at, {big})` | one unsigned number of 1, 2, 4 or 8 bytes at an offset; little endian, big endian with `big: true`; an offset out of range is an error (a `u64` above 2^63 is the signed number of the same bits, as `bytes.unpack` gives `Q`) |
| `bytes.get`, `bytes.toInts`, `bytes.fromInts`, `bytes.hex`, `bytes.fromHex`, `bytes.pack`, `bytes.unpack` | bytes to and from numbers, hex text and fixed layouts |
| `text.split(s, sep, limit)` | array of pieces; `sep = ""` splits into characters; without `sep`, at runs of white space with no empty pieces; `limit` is the most pieces, the last holding the rest |
| `text.contains(s, part)`, `text.indexOf(s, part)`, `text.count(s, part)` | `part in s`; the character position of the first `part`, or `null` (as `list.indexOf`); how many times `part` is in `s`, not overlapping (an empty `part` is an error) |
| `text.padLeft(s, width, fill = " ")` | `fill` in front up to `width` terminal columns (as `text.width` counts them); text that wide already is not cut |
| `text.padRight(s, width, fill = " ")` | `fill` after `s` up to `width` terminal columns; never cuts |
| `text.center(s, width, fill = " ")` | `fill` on both sides up to `width` columns; an odd rest goes after the text; never cuts |
| `text.title(s)`, `text.reverse(s)`, `text.lines(s)` | each word capitalised (rest lower case); the characters last first; the stage `lines` |
| `text.cut(s, sep)` | `[before, after]` at the first `sep`, or `null` |
| `text.join(arr, sep)` | pieces joined with `sep` (elements converted to text) |
| `text.trim(s, chars)`, `text.trimStart(s, chars)`, `text.trimEnd(s, chars)` | strip white space, or the characters in `chars`, at both ends or at one |
| `text.trimPrefix(s, p)`, `text.trimSuffix(s, p)` | remove `p` from the start or the end when it is there |
| `text.fit(s, columns, {align, ellipsis, fill})` | exactly `columns` terminal columns: cut (with the ellipsis) or padded; `align` is `left`, `right` or `center`; a wide character is never split in two, and `fill` must be a character one column wide |
| `text.encode(s, encoding)`, `text.decode(bytes, encoding)` | `utf-8`, `utf-16le`, `utf-16be` and `latin1`; what cannot be read becomes U+FFFD; a zero byte is kept; half of a UTF-16 pair or unit becomes U+FFFD too |
| `text.regexEscape(s)` | `s` for use inside a pattern: its syntax characters escaped |
| `text.slice(s, start, length)` | part of a string, counted in characters (it also works on a list, but `a[1..3]` is the way for both); a negative `start` counts from the end, and what lies outside is left out |
| `text.repeat(s, n)` | the string `n` times (there is no `*` for strings) |
| `text.dos2unix(s)`, `text.unix2dos(s)` | line ends CR LF to LF, and LF to CR LF, as the commands of those names do (a CR alone stays; an LF that follows a CR is not doubled) |
| `text.ord(s)`, `text.chr(n)` | the code point of a one-character string, and the character of a code point |
| `bytes.formatSize(n, {si})` | `1536` as `1.5 KiB` (`1.5 kB` with `si: true`) |
| `text.startsWith(s, p)`, `text.endsWith(s, p)` | tests; `sub in s` asks whether `s` holds `sub` |
| `text.replace(s, old, new, count)` | replace every occurrence, or the first `count` (`old` must not be empty) |
| `text.upper(s)`, `text.lower(s)` | case conversion by the Unicode simple mappings; `{lang: "tr"}` for Turkish |
| `text.shellQuote(s)` | `s` as one word that `sh` and dksh both read back unchanged |
| `text.toAscii(s, {mode, replacement})` | `s` as ASCII: `"translit"` (default) writes readable text (é to e, ß to ss, — to --), `"escape"` keeps everything (`\u{e9}`), `"drop"`, `"strict"` (an error with line and column) |
| `text.fromAscii(s, {form, unknown})` | reads `\u{e9}`, `\uXXXX`, `\UXXXXXXXX`, `\xHH` and `\\` back; `form: "html"` reads `&eacute;` and `&#233;` (two `\uXXXX` halves of a surrogate pair make one character); an unknown escape is an error with its line and column |
| `text.isAscii(s)`, `text.isUtf8(s)` | is every byte ASCII; is `s` valid UTF-8 |
| `text.nonAscii(s)` | the first character that is not ASCII as `{index, line, column, codepoint, char}`, or `null` |

```dksh
print("${text.split("a,b,c", ",")} ${text.join(["x", 1, true], "-")} ${text.trim("  pad \n")}\n")
# ["a", "b", "c"] x-1-true pad
print("${text.replace("a.b.c", ".", "/")} ${text.upper("MiXed")} ${text.shellQuote("it's a file")}\n")
# a/b/c MIXED 'it'\''s a file'
```

#### Reading numbers out of bytes: `bytes.u8`, `u16`, `u32`, `u64`

A binary file or network packet stores numbers as raw bytes. These four read
one unsigned number of 1, 2, 4 or 8 bytes at a position you give (the first
byte is position 0). Use them to read a header without learning `bytes.unpack`'s
layout letters. Numbers are little endian (the low byte first, as on x86 and
ARM); add `{big: true}` for big endian, the order of network protocols.

```dksh
var b = bytes.fromInts([1, 2, 0, 0, 0, 7, 255, 255])
print("${bytes.u8(b, 0)} ${bytes.u8(b, 1)}\n")                  # 1 2
print("${bytes.u16(b, 0)} ${bytes.u16(b, 0, {big: true})}\n")     # 513 258
print("${bytes.u32(b, 2, {big: true})}\n")                       # 7
print("${bytes.u64(b, 0)}\n")                                    # -273778395315711
```

`513` is `1 + 2 * 256`; read the same two bytes big endian and it is
`1 * 256 + 2`. Because an `int` is signed, a `u64` whose top bit is set shows as
the negative number with the same bits (the last line); `u8`, `u16` and `u32`
never go negative.

An offset that leaves too few bytes is an error, and so is a negative one:

```
error: bytes.u16: needs 2 bytes at offset 7; 1 are there
```

Check with `bytes.len(data)` first when the input is not yours.

#### What the new `list` and `text` names do

The `list` names below call the same code as the stage of the same meaning, so
there is one behaviour, only a spelling that is easier to find:

| Call | Result |
|---|---|
| `list.sort([3, 1, 2])` | `[1, 2, 3]` |
| `list.sort(people, "name")` | the items by their `name` field |
| `list.reverse([1, 2, 3])` | `[3, 2, 1]` |
| `list.unique([1, 2, 1, 3, 2])` | `[1, 2, 3]` (the first of each) |
| `list.flatten([[1, 2], [3]])` | `[1, 2, 3]` (one level) |
| `list.zip([1, 2], ["a", "b"])` | `[[1, "a"], [2, "b"]]` (stops at the shorter list) |
| `list.chunk([1, 2, 3, 4, 5], 2)` | `[[1, 2], [3, 4], [5]]` |
| `list.sum([1, 2, 3])` | `6` |
| `list.any([1, 5], fn(x) { return x > 4 })` | `true` |
| `list.contains([1, 2], 2)` | `true` |

A field is given as a string here (`"name"`); the `.name` form belongs to
`sortBy` and to the stages after `|>`.
The short `.name` form works only after `|>`. With `list.any` and the other
calls that take a test, write a function: `r => r.n > 1`. Text sorts with all
capital letters before all small ones. A map is not a list: to sort a map's
keys, sort `list.keys(m)`.

```dksh
var people = [{name: "Bo", age: 31}, {name: "Al", age: 31}, {name: "Cy", age: 25}]
for (p in list.sort(people, "name")) {   # prints Al Bo Cy
	print("${p.name} ")
}
print("\n")
print("${len(list.unique(people, "age"))}\n")                    # 2
print("${list.chunk(list.range(1, 8), 3)}\n")                   # [[1, 2, 3], [4, 5, 6], [7]]
```

Which calls change the list you give them, and what comes back:

| Call | Changes its argument? | Returns |
|---|---|---|
| `list.push(a, v)`, `list.insert(a, i, v)` | yes | `null` (`insert` puts `v` before position `i`; `i` equal to the length appends) |
| `list.pop(a)`, `list.remove(a, i)` | yes | the item taken out |
| `list.remove(m, key)` | yes | the value taken out; `null`, and no error, when the key is not there |
| `list.reverse(a)`, `list.shuffle(a)`, `list.merge(m, ...)` | no | a new list or map; the original stays as it was |
| `list.find(a, f)` | no | the first item for which `f` is true, or `null` |
| `list.sample(a, n)` | no | `n` items from different positions, in random order; an error when `n` is more than the list holds |
| `list.repeat(v, n)` | no | `n` separate copies of `v`; changing one (say, pushing onto an inner list) leaves the others alone |
| `list.sum(a)` | no | the total; `0` for an empty list; an error when an item is not a number |

```dksh
var a = [10, 20, 30]
var taken = list.remove(a, 1)
list.insert(a, 0, "first")
print("${taken} ${a}\n")                                   # 20 ["first", 10, 30]
var r = list.reverse(a)
print("${r} ${a}\n")                                       # [30, 10, "first"] ["first", 10, 30]
var m = {k: 1, z: 2}
print("${list.remove(m, "k")} ${list.remove(m, "nope")} ${m}\n")   # 1 null {z: 2}
print("${list.merge({a: 1, b: 2}, {b: 3, c: 4})}\n")       # {a: 1, b: 3, c: 4}
print("${list.find([3, 1, 2], fn(x) { return x > 9 })}\n")  # null
try {
	list.remove([1, 2, 3], 9)
} catch (e) {
	print("${e.message}\n")                                 # index 9 out of range (length 3)
}
```

`list.flatten(items)` goes one level down, so `[1, [2, [3]]]` becomes
`[1, 2, [3]]`. Its extra arguments are field names, not a depth: given records
whose `n` field is a list, `list.flatten(items, "n")` gives one record per
element, such as `{n: 1}`, `{n: 2}`, `{n: 3}`.

The four new `text` functions:

| Call | Result | Use it for |
|---|---|---|
| `text.padLeft("7", 3, "0")` | `007` | numbers that line up; width counts terminal columns, so a wide character takes two |
| `text.title("hello wORLD")` | `Hello World` | headings (the rest of each word becomes lower case) |
| `text.reverse("abc")` | `cba` | reversing by characters, not bytes |
| `text.count("banana", "an")` | `2` | how often a part occurs; matches do not overlap (`"aaaa"` holds `"aa"` twice) |

```dksh
print("[${text.padLeft("7", 3, "0")}] [${text.padLeft("é", 3)}] ${text.title("hello wORLD")}\n")   # [007] [  é] Hello World
print("${text.reverse("abc")} ${text.count("banana", "an")} ${text.count("aaaa", "aa")}\n")        # cba 2 2
```

Cutting, searching and trimming. Positions count characters from 0:

| Call | Result | Use it for |
|---|---|---|
| `text.slice("kernel.0A1", 7, 3)` | `0A1` | a piece by start and length |
| `text.cut("kernel.0A1", ".")` | `["kernel", "0A1"]` | splitting at the **first** separator into an array of two; `null` when the separator is not there |
| `text.indexOf("kernel.0A1", ".")` | `6` | where a part starts; `null` when it is not there |
| `text.contains("kernel", "ern")` | `true` | a yes or no |
| `text.trimPrefix("/var/log/apt", "/var/log/")` | `apt` | taking a known start off (nothing happens if it is not there) |
| `text.trimSuffix("kernel.0A1", ".0A1")` | `kernel` | taking a known end off |
| `text.trimStart("000A", "0")` | `A` | taking any of the given characters off the start |
| `text.trimEnd("a.log..", ".")` | `a.log` | the same at the end |
| `text.padRight("ab", 5, ".")` | `ab...` | the other side of `padLeft` |
| `text.center("ab", 6, "*")` | `**ab**` | centring in a width |
| `text.repeat("ab", 3)` | `ababab` | a line of dashes, a fill |
| `text.ord("A")`, `text.chr(66)` | `65`, `B` | a character and its code |
| `text.lines("a\nb\n")` | `["a", "b"]` | the lines of a text (one final newline does not add an empty last item) |
| `text.chars("hé")` | `["h", "é"]` | the characters, not the bytes |
| `text.regexEscape("a.b")` | `a\.b` | text that is to match itself inside a pattern |
| `text.width("hé")` | `2` | terminal columns the text takes |

```dksh
print("${text.cut("kernel.0A1", ".")} ${text.slice("kernel.0A1", 7, 3)}\n")            # ["kernel", "0A1"] 0A1
print("${text.indexOf("kernel.0A1", ".")} ${text.indexOf("kernel", "z")}\n")           # 6 null
print("${text.trimPrefix("/var/log/apt", "/var/log/")} ${text.trimSuffix("kernel.0A1", ".0A1")}\n")   # apt kernel
print("${text.trimStart("000A", "0")} ${text.trimEnd("a.log..", ".")}\n")              # A a.log
print("${text.padRight("ab", 5, ".")}|${text.center("ab", 6, "*")}\n")                 # ab...|**ab**
```

Fitting, encoding and quoting. `text.fit` cuts without an ellipsis unless you
give one, and the ellipsis counts toward the width:

```dksh
print("${text.fit("hello world", 8)}|${text.fit("hello world", 8, {ellipsis: "…"})}\n")   # hello wo|hello w…
print("${text.fit("hi", 8, {align: "right"})}|${text.fit("hi", 8, {align: "center", fill: "."})}\n")   #       hi|...hi...
print("${bytes.hex(text.encode("é", "latin1"))} ${bytes.hex(text.encode("é", "utf-8"))}\n")   # e9 c3a9
print("${text.decode(bytes.fromHex("e9"), "latin1")}\n")                  # é
print("${text.shellQuote("it's a b")} ${text.shellQuote("plain")}\n")      # 'it'\''s a b' plain
```

`text.shellQuote` makes a word that is safe to put in a command line: text that
needs no quoting comes back as it is, anything else is wrapped in single quotes.

Mistakes and what you see:

| You see | Fix |
|---|---|
| `list.chunk: chunks takes a size of 1 or more` | the size must be at least 1 |
| `list.sort: cannot sort string and int together without a comparison function` | give a function: `list.sort(items, fn(a, b) { return a - b })`, or make the items one type |
| `list.sort: sortBy takes a list or a sequence, got int` | the first argument is the list |
| `text.count: the part to count must not be empty` | count a real piece of text |
| `text.padLeft: the fill is one character that takes one column, got "ab"` | `fill` is a single character |
| `text.title: the text must be a string, got int` | `text.title(str(n))` |

### Files and paths

A *path* names a file or directory, such as `/etc/hosts`; `p` in the table is
one. A *symbolic link* is a file that only points to another path.

| Function | Description |
|---|---|
| `exists(p)`, `isFile(p)`, `isDir(p)` | tests; they follow a symbolic link, so a broken one does not exist |
| `isLink(p)` | is `p` itself a symbolic link |
| `path.type(p)` | what `p` itself is: `"file"`, `"dir"`, `"link"` and so on (the `switch` below has them all); `null` when there is nothing |
| `file.read(p)` | whole file as a string (error if unreadable) |
| `file.readAt(p, offset, length)` | a piece of a file or device from a byte offset (at most 1 GiB; fewer at the end); a negative offset or length, a length over 1 GiB or an unreadable file is an error |
| `file.write(p, s)`, `file.append(p, s)` | write or append |
| `file.mkdir(p)` | the directory and its missing parents (`mkdir -p`); nothing happens when it is there |
| `file.copy(src, dst)`, `file.move(src, dst)` | copy a file, or rename (a file at `dst` is replaced); `dst` may be a directory; `file.copy` refuses a `dst` that is a link to nothing; a file crossing file systems is copied and removed, a directory cannot cross; never a directory tree (`cp -r` is the program) |
| `file.remove(p)` | a file, a link (not its target) or an empty directory; never what a directory holds (`rm -r` is the program) |
| `file.list(dir)` | sorted names in a directory, without `.` and `..`, hidden ones included |
| `file.walk(dir, {type, depth, hidden})` | every path under `dir` at any depth, a folder before what it holds, names in byte order; `type` is `"file"`, `"dir"` or `"link"`, `depth` the levels to go down, `hidden: false` skips dot names and folders. Links are listed, never followed; a folder below the top that cannot be read is skipped. `"."` gives paths without `./` |
| `file.chmod(p, mode)` | set the permission bits to `mode`, a number from 0 to `0o7777` (`0o644`); a link is followed |
| `file.chown(p, uid, gid)` | set the owner and group by number; `null` leaves one alone; only root may give a file away |
| `file.symlink(target, link)`, `file.readLink(p)` | make a symbolic link holding the text `target` (not checked); the text a link holds (an error for anything else) |
| `file.touch(p, time = null)` | make the file when missing, and set its modification and access time to `time` (a datetime or seconds since 1970), or to now |
| `file.lock(p, fn, {timeout, shared})` | run `fn` while holding a lock on `p`, so scripts take turns; see "Taking turns" |
| `glob(pattern)` | sorted array of matching paths (empty if none; no error) |
| `cwd()` | current directory |
| `path.base(p)`, `path.dir(p)` | `path.base("/usr/lib/libc.so")` is `libc.so`, `path.dir` is `/usr/lib` |
| `path.join(a, b, ...)` | parts joined with one `/`; empty parts are skipped, and a later `/` does not start over |
| `path.short(p)` | replace the home directory prefix with `~` |
| `path.match(name, pattern)` | does the string fit a wildcard pattern (`*`, `?`, `[abc]`)? `path.match("a.c", "*.c")` is `true`; `*` also matches `/` |
| `path.ext(p)`, `path.stem(p)` | the extension with its dot, and the name without it: `path.ext("a.tar.gz")` is `.gz`, `path.stem` is `a.tar`; `.bashrc` has no extension |
| `path.clean(p)` | `.`, repeated slashes and what `..` cancels removed, not made absolute (`..` it cannot cancel stays); `.` for nothing |
| `path.relative(p, base)` | how to get to `p` from the directory `base` (both made absolute first; `.` for the same place) |
| `path.abs(p)` | absolute and tidy, from the current directory; `.`, `..` and repeated slashes go, links are not followed, the path need not exist |
| `path.expand(p)` | a leading `~` or `~user` replaced by a home directory; anything else unchanged |
| `path.stat(p, {follow: true})` | map with `size`, `mode`, `perms` (`"0644"`), `uid`, `gid`, `owner`, `group`, `mtime`, `atime`, `ctime`, `type` and `links`; `null` when there is nothing there |

#### Changing files: `file.mkdir`, `file.copy`, `file.move`, `file.remove`, `file.list`

These five do the everyday jobs of `mkdir -p`, `cp`, `mv`, `rm` and `ls`, and
they give you values: an error you can `catch`, and a list you can loop over,
with no quoting to get wrong. They work on one file or one directory at a time.
For a whole tree use the program (`cp -r`, `rm -r`).

```dksh
file.mkdir("demo/logs/2026")                  # makes demo, demo/logs and demo/logs/2026
file.write("demo/a.txt", "hello\n")
file.copy("demo/a.txt", "demo/b.txt")          # a second file with the same text
file.copy("demo/a.txt", "demo/logs")           # into a directory: demo/logs/a.txt
file.move("demo/b.txt", "demo/c.txt")          # a new name (a file at the new name is replaced)
print("${file.list("demo")}\n")                 # ["a.txt", "c.txt", "logs"]
print("${file.list("demo/logs")}\n")            # ["2026", "a.txt"]
file.remove("demo/c.txt")
print("${file.list("demo")}\n")                 # ["a.txt", "logs"]
for (name in file.list("demo")) {
	print("${name}: ${path.type(path.join("demo", name))}\n")
}
```

The loop prints `a.txt: file` and then `logs: dir`.

What to know:

- `file.list` gives names, not paths, sorted, hidden ones included (`.git` is
  there), without `.` and `..`. Join with `path.join(dir, name)`. `glob` is the
  one that skips hidden names.
- `file.mkdir` on a directory that is there does nothing, so it is safe to call
  at the top of a script.
- A new directory gets the mode 0777 less the umask. It is an error when the
  path, or one of its parents, is a file or cannot be written; the message
  names the path and the reason.
- `file.move` is also an error when both names are the same file, or when `dst`
  is a directory holding a non-empty directory where `src` would go. The
  message names the path and the reason.
- `file.copy` and `file.move` replace a file that is already at the new name,
  without asking. Check with `exists` first when that would be a loss.
- `file.remove` removes one file, one symbolic link (never what it points to)
  or one empty directory.

| You see | Because | Do |
|---|---|---|
| `file.copy: cannot copy a to b: No such file or directory` | `a` is missing, or the directory above `b` is | make the folder above `b` with `file.mkdir`, and check that `a` exists |
| `file.copy: demo is a directory; copy its files one by one` | it copies files, not trees | loop over `file.list`, or run `cp -r` |
| `file.remove: cannot remove demo: Directory not empty` | only empty directories can go | remove what is inside first (or `rm -r`, on purpose) |
| `file.mkdir: cannot make a.txt: File exists` | a file, not a directory, has that name | choose another name |
| `file.list: cannot read x: Not a directory` | `x` is a file | `isDir(x)` first |

All of these are error E0020 (an operating-system failure) and stop the script
unless you `try` them; see [Errors](#errors).

In an `if`, ask about the link first when it matters:

```dksh
var p = "/dev/null"                       # prints "something else"
if (isLink(p)) {
	print("symlink\n")
} else if (isDir(p)) {
	print("directory\n")
} else if (isFile(p)) {
	print("file\n")
} else if (exists(p)) {
	print("something else\n")
} else {
	print("missing\n")
}
```

`path.type` answers all of it at once, which suits `switch`:

```dksh
var p = "/dev/null"
switch (path.type(p)) {
	"file" => {
		print("file\n")
	}
	"dir" => {
		print("directory\n")
	}
	"link" => {
		print("symlink\n")
	}
	"blockDevice", "charDevice" => {   # this one
		print("device node\n")
	}
	"pipe", "socket" => {
		print("pipe or socket\n")
	}
	else => {
		print("missing\n")
	}
}
```

The programs `test` and `[` ask the same things (`test -b p`, `-c`, `-p`, `-S`,
`-L`, `-x`, `-s`) and are written without parentheses: `if test -x $p { }`.

#### Taking turns: `file.lock`

Two scripts that write the same file at the same moment spoil it. `file.lock`
makes them take turns: it runs a function while this script holds a lock on a
file, and gives back what the function returns.

```dksh
var count = file.lock("counter.lock", fn() {
	var n = exists("counter") ? int(file.read("counter")) : 0
	file.write("counter", str(n + 1))
	return n + 1
})
print("${count}\n")                                 # 1
```

The file named is only the lock, never what it guards: any file will do, and
it is made when it is missing and never removed. What to know:

- **The lock is let go for you.** When the function returns, when it raises an
  error (which then goes on), on `exit`, and when the process is killed: the
  system drops the lock with the process, so there is no stale lock to clean up
  after a crash (which a lock file made with `file.write` and `trap` cannot
  promise).
- **Waiting.** By default `file.lock` waits for its turn for ever. The option
  `timeout` is the seconds to wait; `{timeout: 0}` tries once. A lock that is
  not got raises a `LockError` (it is a `FileError`, with `path`). Ctrl-C, a
  trapped signal and a time limit end a wait at once.
- **Readers and writers.** `{shared: true}` takes a lock that other shared locks
  may sit beside; an exclusive one (the default) waits for all of them.
- **The same file twice.** A `file.lock` of a file inside a `file.lock` of the
  same file, in the same script, would wait for itself; it raises a `LockError`
  instead (two shared locks are fine).
- **Programs started inside.** They do not keep the lock: it ends with the
  function even when a background program is still running.
- **It is advisory.** It stops only those who ask for the same lock: other dksh
  scripts, the `flock` program, and anything that calls `flock(2)` on the file.
  Use a file on a local disk: `flock` is not reliable on every network file
  system.

```dksh
try {
	file.lock("job.lock", fn() {
		file.lock("job.lock", fn() {
		}, {timeout: 0})
	})
} catch (e: LockError) {
	print("${e.path}: busy\n")                      # job.lock: busy
}
```

### System and control

These ask about the computer and the running script. A *process id* is the
number the system gives each running program.

| Function | Description |
|---|---|
| `exit(status = 0)` | end the script |
| `error(message)`, `error(obj)` | raise an error (see Errors) |
| `debug.pipeStatus()` | status of each step of the last pipeline |
| `assert(cond, message = null)` | raise an error unless `cond` is `true` |
| `debug.breakpoint()` | stop in the debugger here (see [Testing and debugging](shell.md#testing-and-debugging)) |
| `kill(pid, sig = "TERM")`, `sleep(seconds)`, `trap(sig, fn)` | see Signals above |
| `term.expandPrompt(template)` | what `PS1` would show for a template (see The prompt) |
| `status(cmd)`, `capture(cmd)` | (special forms) run a command; see Capturing output and status |
| `complete.kind(kind, word = "")` | the things a kind of argument stands for that start with `word` (`file`, `dir`, `user`, `group`, `host`, `signal`, `job`, `pid`, `env`, `device`, `mountpoint`, `filesystem`, `unit`, `branch`, `iface`, `none`), the kinds a completion file uses, for a `complete_NAME` function |
| `sys.hostName()`, `sys.pid()` | host name, process id of the shell |
| `sys.uuid()` | a random version 4 UUID as text (36 characters), from the system's random numbers, never from `math.seed` |
| `sys.user()` | map with `name`, `uid`, `gid`, `home` and `groups` (names) |
| `sys.uid()`, `sys.isRoot()` | the user id of the process; whether it is 0 (root, or a program started with `sudo`) |
| `sys.scriptDir()` | absolute directory of the file the call is written in; `null` at the prompt and in `-c` |
| `sys.os()` | map with `id`, `name`, `like` (array), `version`, `versionId`, `pretty` and `codename`, from `/etc/os-release`; a field the file lacks is `null` |
| `sys.platform()` | map with `os` (`"linux"`, `"freebsd"`, `"netbsd"`, `"openbsd"`, `"macos"`), `arch` (tested: `"x86_64"`, `"aarch64"`), `abi` (`"none"`, `"gnu"`, `"musl"`) and `libc` (`true` when this dksh uses the system C library): what this dksh was built for, fixed at build time |
| `sys.exe()` | the absolute path of the running dksh, to run the shell that runs the script (`$me script.dksh` after `var me = sys.exe()`) |
| `sys.which(name)` | the full path of a program on `PATH`, or `null` |
| `sys.version()` | the version of dksh as `{major, minor, patch, pre, text}`; `pre` is `null` for a release |
| `sys.requires(v)` | ends the script with `this script needs dksh v or newer` when dksh is older (`sys.requires("0.16.0-alpha.6")`) |
| `sys.arch()`, `sys.kernel()` | the machine type (`x86_64`) and the kernel release |
| `sys.cpuCount()`, `sys.memory()` | processors online; map of `total`, `free`, `available`, `swapTotal`, `swapFree` in bytes |
| `sys.uptime()`, `sys.loadavg()` | seconds since boot; map of `one`, `five`, `fifteen` |
| `sys.mounts()` | array of `{device, mountpoint, type, options}` |
| `sys.users()` | array of `{name, uid, gid, gecos, home, shell}`, from `/etc/passwd` |
| `sys.groups()` | array of `{name, gid, members}`, from `/etc/group` |
| `sys.services()` | array of `{name, enabled, running, manager}` from the system's own manager (systemctl, dinitctl, rcctl, service, `/etc/rc.d`, launchctl); `enabled` and `running` are `null` where it cannot say (dinit says what runs to root only) |
| `sys.ppid()` | the parent process id |

About `complete.kind`: folders end in `/`, and `file` and `dir` take a word
that already includes folders (`photos/ca`). `branch` means git branches and
tags, `unit` means systemd units and `filesystem` means file system types. A
kind that does not exist is an error that lists the kinds.

```dksh
if ("sudo" in sys.user().groups) {
	print("may use sudo\n")
}
if (!sys.isRoot()) {
	printErr("run this with sudo\n")
}
var data = path.join(sys.scriptDir(), "data.toml")     # a file beside the script
```

`sys.os()` is for a script that has to act differently on different systems.
On Linux it is an error when there is no `os-release` file; on other systems
the answer then comes from the system's own name and release.
`sys.platform()` is the other question: not what is installed, but what the dksh
running the script was built for (`sys.platform().os == "freebsd"`). It never
reads a file, so it answers the same on a machine without `/etc/os-release`.
The tested builds are Linux on `x86_64` and `aarch64` (no libc with `abi`
`"none"`, glibc `"gnu"`, musl `"musl"`), FreeBSD, NetBSD and OpenBSD on
`x86_64`, and macOS on both (`abi` `"none"`, `libc` `true`). A build for another
processor reports Zig's name for it (`"arm"`, `"riscv64"`, ...) and its abi
(such as `"gnueabihf"`).
Switch on `id`, the short lower case name, and use `like` for a system based on
another (`id` is `"linuxmint"`, `like` is `["ubuntu", "debian"]`); show `name` or
`pretty` to people.

```dksh
fn packageTool(os) {
	for (id in [os.id] + os.like) {
		switch (id) {
			"debian", "ubuntu" => {
				return "apt"
			}
			"fedora", "rhel" => {
				return "dnf"
			}
			"arch" => {
				return "pacman"
			}
			"alpine", "fenriros" => {
				return "apk"
			}
			else => {
			}
		}
	}
	return null
}

var os = sys.os()
var tool = packageTool(os)
if (tool == null) {
	error("do not know how to install on ${os.pretty}")
}
if (sys.which("curl") == null) {
	print("curl is missing; install it with ${tool}\n")
}
```

The facts come from the files the system keeps (`/proc`, `/sys`,
`/etc/os-release`), so they are Linux facts, and each call reads them again.
`sys.memory().available` is what a program can use without swapping; `free` is
only the memory nobody has touched.

### Which dksh runs the script

A script that uses something new says so on its first line, and fails there
instead of halfway through:

```dksh
sys.requires("0.16.0-alpha.6")      # the first version with the pty group
print("dksh ${sys.version().major}.${sys.version().minor}\n")
```

Versions are `MAJOR.MINOR.PATCH`, with `-alpha.N`, `-beta.N` or `-rc.N` after
them for a version not yet released, and are ordered as semantic versioning
orders them: `0.16.0-alpha.5` is older than `0.16.0-alpha.10`, which is older
than `0.16.0-rc.1`, which is older than `0.16.0`. A dksh built between two
releases carries the number of the next one, so a script written against a new
function asks for the release that has it. Before `sys.requires` existed a
script could only test for a function (`help`, or `try`); a dksh without
`sys.requires` raises its ordinary unknown-function error, which is the right
message for such a version.

### Programs on a pseudo-terminal

A program that wants a terminal (a shell, an editor, anything that draws a
screen or reads keys) must be given one; a pipe is not enough. `pty.spawn`
starts a program on a new pseudo-terminal and gives a `Pty` handle, and the
other `pty` functions act on it. A pty carries bytes and nothing more: dksh does
not draw the program's screen, so what you do with the bytes is yours (read and
check them, as here, or pass them to a screen model of your own).

```dksh
var p = pty.spawn(["sh", "-c", "echo hi; exit 3"])
var out = ""
while (true) {
	var chunk = pty.read(p, {timeout: 2})       # "" after 2 s of silence, null once the program has hung up
	if (chunk == null || chunk == "") {
		break
	}
	out = "${out}${chunk}"
}
print("${text.trim(out)} ${pty.wait(p)}\n")     # hi 3
pty.close(p)
```

`pty.spawn(argv, {cwd, env, clearEnv, rows, cols, controlling})` takes the
command as a list of strings. They are run as given: there is no shell, no
splitting and no globbing, and the first is found on dksh's own `PATH`. `env`
adds variables to the program's environment (a `null` value removes one) and
`clearEnv: true` starts from an empty one. A program that cannot start raises an
error that says why.
The program gets the pseudo-terminal as its input, output and error, in a
session of its own. In a double-quoted string dksh reads `$` itself, so to pass
a `$` to a shell you start, write `\$` or use single quotes.

| Function | What it does |
|---|---|
| `pty.read(p, {timeout, max})` | what the program wrote, as bytes; `""` when the time ran out; `null` when the program has hung up and all was read |
| `pty.write(p, bytes)` | send bytes to the program, as if typed |
| `pty.resize(p, rows, cols)` | change the size the program sees; a full-screen program is told and draws again |
| `pty.wait(p, {timeout})` | the exit status (128 and the signal's number after a signal); `null` when the time ran out |
| `pty.kill(p, signal)` | a signal to the program's process group (`"HUP"` by default) |
| `pty.close(p)` | hang up, wait half a second, kill the process group if it stays, release the pty |
| `pty.ready(list, {keyboard, timeout})` | wait until one of the ptys has output (or hung up) or, with `keyboard: true`, a key was typed |

`pty.write` waits until the program has taken everything. What you write is
echoed back unless the program turned echo off, and it is an error when the
program has hung up. `pty.wait` still knows the status after the program was
collected (by a prompt or by `pty.close`). A program that writes a lot can stall
until it is read, so use `pty.read` before you wait for it.

To show a program inside your own full-screen program, wait for both at once,
and forward what was typed with `term.readBytes`, which gives the bytes the
terminal sent (an arrow key is its escape sequence) where `term.readKey` gives a
name. `term.writeRaw` writes bytes to the terminal exactly as given, so what you
read from the program can be shown (filtered, if you wish) in the same order as
your own drawing; it is unsafe for text you do not trust, which `term.write`
makes harmless.

```dksh
var p = pty.spawn(["cat"])
pty.write(p, "ok\n")                            # the terminal echoes it, then cat writes it back
var got = ""
while (len(got) < 8 && len(pty.ready([p], {timeout: 2})) > 0) {
	got = "${got}${pty.read(p, {timeout: 0})}"
}
print("${len(got)} bytes\n")                     # 8 bytes
pty.close(p)
```

What to know:

- **Close what you open.** At most 16 ptys may be open at once, and each is a
  process. A pty left open when the script ends is closed with it.
- **The pty is the program's terminal.** With `controlling: false` it is only
  its input and output, not its controlling terminal. That is what a launcher
  such as `bwrap --new-session` needs, which starts a session of its own: the
  shell inside is then started with `setsid -c`, and has job control and a
  working Ctrl-C.
- **`pty.close` ends the program's process group**, as far as a process can: a
  job that a shell put in a group of its own, or a program that called `setsid`,
  is not reached. Run the program in a sandbox that ends with its parent
  (`bwrap --unshare-all --die-with-parent`) when nothing may stay behind.
- **Bytes are not characters.** A character can arrive in two reads, and a
  program may write escape sequences; both are passed on untouched.
- Waiting is interruptible: Ctrl-C, a trapped signal and a time limit end a
  wait, as they end `sleep`.

### Terminal screens

`term` writes to the terminal and reads keys; `ui` is a toolkit whose widgets,
canvas and event loop work at all three levels (graphics, screen, text), so a
program is written once. `help term`, `help ui`,
[ui-toolkit](ui-toolkit.md) and [dksh-terminal](manpages/dksh-terminal.md)
describe every function.

```dksh
var i = ui.menu(["start", "stop"], {title: "Service"})   # index, or null
if (i != null && ui.confirm("Really?")) {
	print("you chose ${i}\n")
}
```

The menu is a full-screen list on a terminal and a numbered list that reads a
number or the start of a name at the text level; `confirm` is Yes/No or
`Really? [y/N]`. With no input to read, they give `null` and `false` and say
so on standard error.

A program that draws a scene (a game, a dashboard) uses a canvas of layers and
`ui.run`, which opens the screen, calls your functions and puts the terminal
back however it ends:

```dksh
var c = ui.canvas({level: ui.level("")})
ui.layer(c, "main", {x: 2, y: 1, width: 30, height: 2})
var count = 0
ui.run({canvas: c,
	draw: fn(full) {
		ui.put(c, "main", 0, 0, "count ${count}", {bold: true})
	},
	key: fn(k) {
		if (k == "+") {
			count += 1
		}
		if (k == "q" || k == "escape") {
			return "quit"
		}
	},
	text: fn() {
		print("count ${count}: use a terminal to change it\n")
	}
})
```

`ui.flush` writes only the cells that changed. A sprite has pixels for the
graphics level and characters for the rest. See [ui-toolkit](ui-toolkit.md).

To draw by hand on a screen, `term.screen` opens one and the draw functions
place things on it:

```dksh
if (term.isTerminal()) {
	term.screen(fn() {
		ui.box({width: 30, height: 5, title: "Choice"})
		ui.label({x: 2, y: 2, width: 26, text: "press a key"})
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
	term.image(file.read("logo.png"), {rows: 8})
} else {
	print("MyProgram\n")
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
`term.info()` says which entry that is: `TERM`, the file it was read from (or
`"built-in"` when there is none and the usual sequences are used), the number
of colors and the strings dksh draws with. dksh reads terminfo directories
and, on NetBSD, `/usr/share/misc/terminfo.cdb`.

```dksh
if (term.level() == "text") {
	print("plain output\n")
}
```

Functions not used above: `term.size()` gives the terminal's size,
`term.style(text, style)` wraps text in colors, `term.clear()` empties the
screen, `term.cursor(visible)` shows or hides the cursor, `term.moveTo(column,
row)` puts it somewhere. `term.bind(key, as)` makes a key of the line editor do what another key does (`term.unbind(key)` undoes it, `term.bindings()` lists them; see `docs/shell.md`). `ui.text(settings)` draws scrollable text,
`ui.list(settings)` a list with one item marked, `ui.status(text)` a bar on the
bottom line, `ui.input(prompt)` asks for a line, `ui.view(text)` shows text
until q, `ui.progress(settings)` draws a progress bar and `ui.confirm(question)`
asks yes or no; each also works at the text level. `ui.caps()` says what the
terminal can do, `ui.level(opts.level)` handles the standard `--level=` option,
`ui.split`, `ui.center` and `ui.margin` lay out rects. The canvas is
`ui.canvas`, `ui.layer`, `ui.dropLayer`, `ui.clearLayer`, `ui.put`, `ui.fill`,
`ui.frame`, `ui.sprite`, `ui.putSprite`, `ui.flush`, `ui.redraw`, `ui.fit`,
`ui.lines` and `ui.stats`; `ui.run` is its loop (with `mouse`, `hover` and
`animations`). The mouse: `term.mouse` asks for it, `term.readKey` gives each
report as a map, and `ui.hit`, `ui.rowAt`, `ui.clicks` and `ui.drag` find what
was clicked, count double clicks and follow drags. Animation: `ui.animation`,
`ui.advance`, `ui.frameOf` and `ui.spinner`. `ui.plain`, `ui.wrap`,
`ui.active`, `ui.textLevel` and the screen halves of the widgets (`ui.drawBox`,
`ui.drawLabel`, `ui.drawText`, `ui.drawList`, `ui.drawStatus`,
`ui.drawProgress`) are what the widgets are made of. For pictures `term.placeImage`, `term.deleteImage`, `term.deleteImages`,
`term.addFrame`, `term.animate` and `term.composeFrames` (see
[dksh-terminal](manpages/dksh-terminal.md)).

Strings given to `ui` and `term.write` cannot control the terminal, so file
names and other people's text are safe to draw. `print` does not filter them.

### Math

| Function | Description |
|---|---|
| `math.min(a, b, ...)`, `math.max(...)` | smallest or largest of the arguments, or of one array; `nan` if any is `nan` |
| `math.abs(n)` | absolute value |
| `math.floor(x)`, `math.ceil(x)`, `math.round(x)` | an `int`; `round` goes away from zero at a half |
| `math.round(x, digits)` | with `digits` above 0 a float with that many decimals; below 0 an int rounded to that power of ten (`math.round(1234, -2)` is `1200`) |
| `math.random()` | float from 0 up to 1 |
| `math.random(n)`, `math.random(a, b)` | int from 0 (or `a`) up to, not including, `n` (or `b`) |
| `math.hex(n, bits?)`, `math.oct`, `math.bin` | text with prefix; with `bits`, padded and two's complement |
| `math.sqrt(x)`, `math.pow(a, b)`, `math.hypot(a, b)` | root, power (whole when both are whole; there is no `**`) and hypotenuse; the root of a negative number is an error, not NaN |
| `math.sin`, `math.cos`, `math.tan`, `math.asin`, `math.acos`, `math.atan`, `math.atan2(y, x)` | trigonometry, in radians |
| `math.exp(x)`, `math.log(x, base?)`, `math.log2(x)`, `math.log10(x)` | exponent and logarithms (`log` is natural without a base) |
| `math.sign(x)`, `math.clamp(x, low, high)`, `math.sum(list)` | -1, 0 or 1; x held between two limits (both give `nan` for `nan`); the total of a list |
| `math.gcd(a, b)`, `math.divmod(a, b)` | the greatest common divisor (never negative); `[a / b, a % b]` of whole numbers, rounding toward zero like `/` and `%` (dividing by 0 is the usual error) |
| `math.trunc(x)`, `math.isNaN(x)` | the whole part as an int, toward zero; is it the float that is not a number (`x == x` cannot ask, NaN equals nothing) |
| `math.avg(list)`, `math.median(list)`, `math.stddev(list)` | the mean, the middle value, and the standard deviation (of the whole list) |
| `math.pi`, `math.e`, `math.tau` | constants |
| `math.seed(n)`, `math.seed()` | make `math.random` repeatable, or go back to the system's numbers |

```dksh
print("${math.hex(175)} ${math.oct(175)} ${math.bin(175)}\n")   # 0xaf 0o257 0b10101111
print("${math.bin(-1, 8)} ${math.hex(-175)}\n")               # 0b11111111 -0xaf
```

#### Whole-number helpers: `math.gcd`, `math.divmod`, `math.trunc`, `math.isNaN`

- `math.gcd(a, b)` is the largest whole number that divides both: use it to
  reduce a fraction or find a common step. It is never negative, and
  `math.gcd(0, 5)` is `5`.
- `math.divmod(a, b)` gives `[quotient, remainder]` in one call. Both round
  toward zero, exactly like `/` and `%`, so `math.divmod(-7, 2)` is `[-3, -1]`,
  not the `[-4, 1]` that Python gives. Both arguments are whole numbers.
- `math.trunc(x)` drops the fraction and gives an `int`: `-2.7` becomes `-2`
  (`math.floor` would give `-3`).
- `math.isNaN(x)` says whether a float is "not a number". Ask it this way:
  `x == x` cannot tell you, because NaN is equal to nothing, itself included.
  Most arithmetic here is an error before it makes a NaN (`math.sqrt(-1)`), so
  you meet one mostly from `float("nan")` or from data you read.

```dksh
print("${math.gcd(12, 18)} ${math.gcd(-4, 6)}\n")                # 6 2
var qr = math.divmod(125, 60)
print("${qr[0]} minutes, ${qr[1]} seconds left\n")               # 2 minutes, 5 seconds left
print("${math.divmod(-7, 2)} ${math.trunc(-2.7)} ${math.floor(-2.7)}\n")   # [-3, -1] -2 -3
print("${math.isNaN(float("nan"))} ${math.isNaN(1.5)}\n")        # true false
```

| You see | Because |
|---|---|
| `math.gcd: needs whole numbers, got float` | `gcd` and `divmod` take ints; use `math.trunc` or `int` first |
| `division by zero` (E0016) | `math.divmod(n, 0)`, as for `/` |
| `math.trunc() needs a number, got string` | the same for `math.isNaN`; use `float(text)` first |
| `math.trunc: cannot make an int of 1000000000000000000000000000000` | too large for 64 bits |

### Dates and times

A `datetime` is one of the four kinds TOML has: with an offset
(`2026-12-07T09:30:00-07:00`), local date and time, local date, or local time.

| Function | Description |
|---|---|
| `time.now()` | this moment, with the local offset |
| `time.at(seconds, zone)` | the moment so many seconds after 1970, seen in `zone` (a `TZ` value such as `Asia/Tokyo`, `UTC`, `EST5EDT`) when given |
| `time.parse(text, format)` | any of the four forms above; with a `format`, as strptime reads it (`%Y %y %m %d %e %j %H %I %M %S %f %p %b %B %a %A %z %s %T %F %R %D`) |
| `time.format(format = "%Y-%m-%d %H:%M:%S", when = now, zone)` | text via `strftime` conversions; `when` is a datetime or seconds, shown in `zone` when given |
| `time.monotonic()` | seconds from a clock that never goes back; use the difference of two readings |
| `time.add(t, {years, months, days, hours, minutes, seconds}, zone = null)` | calendar arithmetic: Jan 31 plus a month is the last day of February |
| `time.truncate(t, unit, zone = null)` | the start of the `second`, `minute`, `hour`, `day`, `week` (Monday), `month` or `year` |
| `time.measure(fn)` | run `fn()` and return the seconds it took, a float |
| `time.duration(text)` | seconds, as a float, for `"1h30m"`, `"90s"`, `"2d"`, `"1.5h"`, `"250ms"`, `"1d2h"`; units `ns us ms s m h d w`; text that is not a duration is an error |
| `time.formatDuration(seconds)` | seconds as `1h 30m 5s` (`250ms` under a second): the other way from `time.duration` |
| `time.since(t)` | seconds from a datetime, or from seconds since 1970, to now |
| `time.when(text)` | a moment from the way people write one: what `time.parse` reads, a time alone (today), a date alone (its midnight), `now`, `today`, `yesterday`, `tomorrow`, an offset from now (`-2h`, `+1d`, `90m ago`) and `@SECONDS`; always has a date, so `.unix` is a number |
| `time.fromFiletime(ticks)`, `time.toFiletime(t)` | a Windows FILETIME (100-nanosecond ticks since 1601-01-01 UTC) and the moment it stands for |
| `time.fromDos(n)`, `time.toDos(t)` | a packed MS-DOS (FAT, zip) timestamp, the date in the high 16 bits and the time in the low 16, and the local date and time it stands for |

A few rules:

- `time.parse` with a format: a space in the format matches any amount of white
  space, or none. A date needs the year, the month and the day. Day names (`%a`,
  `%A`) are read but not checked. `%I` needs `%p`.
- `time.add`: `years` and `months` must be whole numbers. The other units are
  added to the time as it is written, and the offset stays: across a daylight-saving
  change the offset shown is the old one (the instant is right). A time of day
  without a date cannot be moved. A unit that does not exist, such as `weeks`,
  is an error.
- `time.add` and `time.truncate` take a time zone, such as `"America/Chicago"`,
  as a third argument. The offset is then the one the zone has on the new date,
  years, months and days keep the time on the clock, and `time.truncate(t, "day",
  zone)` is that zone's midnight.
- `time.format` shows a date without a time of day as 00:00.

Fields: `year month day hour minute second nanosecond offset` (minutes),
`weekday`, `unix` (seconds). A part the value does not have is `null`.
Datetimes compare with `< <= > >=`; `a - b` is seconds; `a + n` and `a - n`
move by seconds (a date only by whole days). `TZ` and `/etc/localtime` are
honored.

```dksh
var due = time.parse("2026-12-31")
print("${due.weekday} ${due - 86400}\n")            # Thursday 2026-12-30
var start = time.now()
sleep(0.2)
print("${time.now() - start >= 0.2}\n")           # true
print("${time.format("%A, %B %-d %Y")}\n")        # today, such as Monday, December 7 2026
```

In a format, `%` and a letter stands for a part of the date; other characters
are written as they are. `time.format` turns a date into text and `time.parse`
reads text back. The codes used most:

| Code | Part | Example |
|---|---|---|
| `%Y`, `%m`, `%d` | year, month, day | `2026`, `12`, `31` |
| `%H`, `%M`, `%S` | hour (0 to 23), minute, second | `09`, `05`, `07` |
| `%A`, `%B` | name of the day, of the month | `Thursday`, `December` |
| `%F`, `%T` | short for `%Y-%m-%d` and `%H:%M:%S` | `2026-12-31`, `09:05:07` |

`time.format` accepts `%Y %y %C %m %d %e %H %I %k %l %M %S %p %P %A %a %B %b %h
%j %u %w %U %W %V %G %Z %z %s %F %T %R %D %c %x %X %n %t %%`, plus `%-d` style
flags to drop padding.

### JSON, TOML, YAML, XML and Ziggy

These are text formats for storing data, mostly in configuration files. To
*parse* is to read text into values (maps, lists, numbers); to *stringify* is
the opposite; `load` and `save` do the same with a file. The five groups work the
same way.

| Function | Description |
|---|---|
| `json.parse(s)`, `toml.parse(s)` | text to values; errors say where |
| `json.stringify(v, indent = 0)` | `indent` 1-16 pretty-prints; functions, objects and NaN are errors; bytes that are not valid UTF-8 become U+FFFD |
| `toml.stringify(map)` | a TOML document; a `null` entry is left out |
| `json.load(path)`, `toml.load(path)` | read a file |
| `json.save(path, v, indent = 2)`, `toml.save(path, map)` | write a file |
| `yaml.parse`, `yaml.stringify`, `yaml.load(path)`, `yaml.save(path, v)` | the same for YAML; `save` keeps comments |
| `xml.parse`, `xml.stringify`, `xml.load(path)`, `xml.save(path, v)` | the same for XML |
| `plist.parse(text)`, `plist.load(path)` | read a macOS property list, XML or binary (read only) |
| `ziggy.parse`, `ziggy.stringify(v, {structs: false})`, `ziggy.load(path)`, `ziggy.save(path, v, {structs: false})` | the same for Ziggy |

```dksh
var cfg = json.parse('{"name": "dksh", "tags": ["shell", "zig"], "port": 8080}')
print("${cfg.name} ${cfg.tags[1]} ${cfg.port + 1}\n")         # dksh zig 8081
cfg.debug = true
print("${json.stringify(cfg)}\n")
# {"name":"dksh","tags":["shell","zig"],"port":8080,"debug":true}
try {
	json.parse('{"a": }')
} catch (e) {
	print("${e.message}\n")
}
# json.parse: invalid JSON at line 1, column 7: unexpected character
```

```dksh
var app = toml.load("app.toml")
app.server.port = 8080
toml.save("app.toml", app)          # the file's comments stay
```

- A JSON integer beyond 64 bits (`123456789012345678901234567890`) is an error, as in TOML and Ziggy, and not a float
  that has lost its low digits; write it as a float (`1.5e30`) or a string. A string that is not UTF-8 is written
  with U+FFFD in place of the bad bytes.
- JSON objects and TOML tables become maps with their key order. TOML dates and
  times become `datetime` values; in JSON they are written as strings.
- `save` writes a new file beside the old one and renames it over it, so a
  failed write leaves the old file whole. Permissions are kept, and a symbolic
  link stays a link.
- `toml.save` and `yaml.save` make the file when it is missing.
- `toml.save` on an existing file changes only what differs: comments stay, and
  with no differences the file is not touched. Comments at the top of the file
  that a blank line separates from the first item stay when that item is
  removed. Comments inside arrays and inline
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
print("${doc.tag} ${doc.content[0].attrs.name} ${doc.content[0].content[0]}\n")   # hosts a up
print("${xml.stringify({tag: "note", attrs: {id: 1}, content: ["a < b"]})}\n")
# <note id="1">a &lt; b</note>
```

`content` holds elements and strings. Comments, the DOCTYPE and space between
elements are dropped, so `xml.save` replaces a file without them. External
entities are never read; nesting is limited to 128 levels and a document to
16 MiB.

**Ziggy** ([ziggy-lang.io](https://ziggy-lang.io), version 0.1.0) is read and
written by dksh itself. A struct `.{ .k = v }` and a dictionary `{ "k": v }` are
both a map, text is a string, and an enum `.name` or a union `.name(v)` become
the string `"name"` and the map `{name: v}`:

```dksh
var pkg = ziggy.parse("""
.name = "dksh",
.license = .spdx("GPL-2.0-or-later"),   // a union
.kind = .shell,                          // an enum
.ports = [80, 0x1BB],
""")
print("${pkg.name} ${pkg.license.spdx} ${pkg.kind} ${pkg.ports[1]}\n")   # dksh GPL-2.0-or-later shell 443
```

`ziggy.stringify` writes dictionaries, and with `{structs: true}` structs
whenever every key is a name, the document itself without its braces, as a
Ziggy config file is usually written:

```dksh
print("${ziggy.stringify({name: "dksh", ports: [80, 443]}, {structs: true})}\n")
# .name = "dksh",
# .ports = [80, 443],
print("${ziggy.stringify({"a b": 1, list: []})}\n")
# {
#   "a b": 1,
#   "list": [],
# }
```

A dksh `enum` value is written as `.name`. Nothing else is written as an enum or
a union, so a file whose tags a schema checks should not be rewritten by
`ziggy.save`, which also drops its comments. An empty document, a key written
twice and an integer beyond 64 bits are errors, and text may hold any bytes
(a byte that is not UTF-8 is written `\xNN`). Nesting is limited to 200 levels.
The mapping and what it loses are in
[decisions/0006-ziggy.md](decisions/0006-ziggy.md).

### System text files: `envfile`, `ini` and `table`

The files and tool output a system administrator reads most are not JSON. Three
groups read them without a hand-written parser. They work on text, so they behave
the same everywhere.

**`envfile`** reads `KEY=value` files: `/etc/os-release`, `/etc/default/*`,
`/etc/environment`, `.env`. `envfile.parse(text)` and `envfile.load(path)` give a
map of strings; `envfile.stringify(map)` and `envfile.save(path, map)` write one.

- A line is `KEY=value`, with `export ` allowed before the name. Blank lines and `#` comments are skipped.
- `'single quotes'` are literal. `"double quotes"` read `\"`, `\\`, `\n`, `\$` and ``\` ``. An unquoted value runs to the end of the line, and a ` #` after it starts a comment.
- Nothing is expanded: `PATH=$HOME/bin` gives the text `$HOME/bin`.
- Every value is a string (convert with `int()`), a repeated name keeps the last value, and a line that is not an assignment is an error that says its line and column.
- `save` and `stringify` take strings only, quote a value only when it needs it.
- `save` changes an existing file only where it differs: comment lines, blank lines, the order, `export` and comments after a value stay, a changed value keeps its quotes, new names go at the end and names not in the map are removed. A name written more than once stays so while its last value is the wanted one, and is otherwise written once. A file that does not parse is not overwritten.

**`ini`** reads INI files, systemd units, `.gitconfig` and `.desktop` files.
`[section]` lines become maps inside the result; keys before the first section are
entries of the result itself.

```dksh
var unit = ini.parse("[Unit]\nDescription = A thing\n\n[Service]\nExecStart=/bin/a\nExecStart=/bin/b\n", {duplicates: "list"})
print("${unit.Unit.Description[0]} ${unit.Service.ExecStart}\n")   # A thing ["/bin/a", "/bin/b"]
```

- `key = value` and `key: value` both work; names and values are trimmed and double quotes around a value are removed. `;` and `#` start a comment only at the start of a line.
- Every value is a string. A section that appears twice is merged.
- A repeated key keeps the last value. With `{duplicates: "list"}` **every** value is an array of all its values (so the type does not depend on the data); that is how to read a unit that repeats `ExecStart`.
- `ini.load(path, options)` reads a file and `ini.save(path, map)` writes one. `ini.stringify(map)` and `ini.save` write plain entries first, then a `[section]` for each map. A value is a string or an array of strings (repeated keys). Nothing deeper than a section can be written.
- `ini.save` changes an existing file only where it differs: comment lines, blank lines and the order stay, new names go after the others of their section, new sections at the end, and what is not in the map is removed. A name written several times stays as it is while its last value (or, for an array, the list of them) is the wanted one. A file that does not parse is not overwritten. Comment lines of a removed name or section stay.

**`table`** reads what `ps`, `df`, `ss`, `free` and `mount` print. `table.parse(text,
options)` gives an array of maps, one per row; it only reads, because nothing wants a table
written back.

```dksh
var rows = table.parse("USER  PID COMMAND\nroot    1 /sbin/init splash\nme    204 vim a.txt\n")
print("${rows[1].USER} ${rows[1].PID} ${rows[1].COMMAND}\n")   # me 204 vim a.txt
```

By default the first line names the columns, white space separates them, and the
last column takes the rest of the line, so a command with arguments stays whole. A
cell that a short line has no room for is `""`.

| Option | Meaning |
|---|---|
| `columns: [names]` | name the columns yourself: for a header with spaces, as in `df` (`Mounted on`). The first line is then data, unless `header: true` says to drop it |
| `skip: n` | drop the first `n` lines (a banner) |
| `separator: ":"` | one character between columns, as in `/etc/passwd`; there is then no header unless `header: true`, and unnamed columns are `column1`, `column2`, ... |
| `fixed: true` | cut every line where a header word starts, for left-aligned columns whose values hold spaces |
| `types: true` | turn whole numbers and decimals into numbers (`"007"` and `"49%"` stay strings) |
| `header: bool` | whether the first line is a header |
| `comment: "#"` | text that starts a comment, at the start of a line or after white space (`/etc/hosts`, `/etc/ttys`, `sshd_config`); the line is cut there |
| `quotes: true` | a word in double quotes is one column, the quotes removed (`/etc/ttys`) |

An option that does not exist is an error, and `fixed` cannot be combined with `separator`.

```dksh
var df = table.parse(capture(df -P).out, {columns: ["filesystem", "blocks", "used", "available", "capacity", "mount"], header: true, types: true})
for (d in df) {
	if (d.available < 1000000) {
		print("${d.mount} is nearly full\n")
	}
}
```

### csv and tsv

`csv` and `tsv` are the same reader and writer as the stages `from("csv")` and `to("csv")`, for when the
text or the file is not coming down a pipeline. The first row names the fields; whole numbers, decimals
and `true`/`false` become numbers and booleans, and an empty field is `""`.

| Call | Result |
|---|---|
| `csv.parse(text, options)`, `csv.load(path, options)` | an array of records; the option `{types: false}` keeps every field text |
| `csv.stringify(records)` | text with a header row, quoting a field that holds the separator, a quote or a line break; no final line break, as `to("csv")` |
| `csv.save(path, records)` | the file replaced as a whole, ending with a line break |

`tsv.parse`, `tsv.stringify`, `tsv.load` and `tsv.save` do the same with a tab between fields. Use the
stages (`file.read(p) |> from("csv")`) to read a stream as it arrives, and the groups for one value.

In `csv` and `tsv`, a row with more or fewer cells than the header is an error
(E0022) that gives the line number. A header with no rows gives an empty array,
and a quoted cell stays text. `tsv.stringify` makes a column for every name in
the records, in the order first seen; a record without that name leaves the cell
empty, and a cell holding a tab or a line break is an error.

```dksh
var rows = csv.parse("name,qty\napple,3\npear,5\n")
print("${rows[1].name} ${rows[0].qty + rows[1].qty}\n")
```

```output
pear 8
```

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
	print("${r.id} ${r.total}\n")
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
file.write("data.csv", "n,name\n1,a\n")
zsv.save("data.zsv", file.read("data.csv") |> from("csv"), {detect: true, md5: true})
```

An edit by hand can leave a partition map or checksum wrong: load with `check`
to find out, and `zsv.save` the records again to rebuild them.

### Waiting, trying again and time limits

Three global functions for scripts that run unattended. Each takes a function:
the work to do, written as `fn() { ... }`.

| Function | Description |
|---|---|
| `flow.retry(times, fn, {delay: 0, backoff: 1})` | call `fn` until it returns without an error, at most `times` calls; gives what it returned, and raises the last error when all of them failed. After a failure it waits `delay` seconds; the wait is multiplied by `backoff` each time. `exit`, Ctrl-C and a `timeout` that ran out are not tried again |
| `flow.waitFor(fn, seconds, interval = 0.5)` | call `fn` (it must return true or false) every `interval` seconds; `true` as soon as it says so, `false` when `seconds` have passed |
| `flow.timeout(seconds, fn)` | call `fn`; when it takes longer, raise `timed out after N seconds` (an error that `try` catches) |

`timeout` is checked between statements, while `sleep` waits and while a
program runs. A program that `fn` started gets SIGTERM, and SIGKILL two seconds
later when it is still there, so a hung `curl` does not keep the script
waiting. A loop whose body is empty has no statement to stop at. Limits nest, up to
eight deep.

```dksh
var tries = 0
var port = flow.retry(4, fn() {
	tries += 1
	if (tries < 3) {
		error("not ready")
	}
	return 8080
})
print("${port} after ${tries} tries\n")
try {
	flow.timeout(0.1, fn() {
		sleep(5)
	})
} catch (e) {
	print("${e.message}\n")
}
```

```output
8080 after 3 tries
timed out after 0.1 seconds
```

### Encodings and more checksums

An *encoding* rewrites data using only characters that are safe in a certain
place, such as a web address. `base64.encode(s, {url, pad})` and `base64.decode(text)` convert between bytes
and base64 text; `url: true` uses the URL-safe alphabet and `pad: false` leaves
off the `=`. Decoding reads either alphabet, with or without padding.
`url.encode(s)` and `url.decode(s)` do percent-encoding (everything except
letters, digits and `-_.~` becomes `%XX`). `hash` has `hash.sha1`, `hash.sha512`, `hash.md5`
and `hash.crc32` besides `sha256`, each also with a file form (`hash.sha1File`, `hash.sha512File`, `hash.md5File`, `hash.crc32File`); md5 and sha1 are for
comparing with a published number, not for security. Compression (gzip, xz) is
left to the programs that do it.

```dksh
print("${base64.encode("hello, world")} ${url.encode("a b&c")}\n")
print("${hash.md5("abc")}\n")
```

```output
aGVsbG8sIHdvcmxk a%20b%26c
900150983cd24fb0d6963f7d28e17f72
```

### Checksums: `hash`

A *checksum* (or *hash*) is a short fingerprint of some data: the same data
always gives the same one, and a changed byte gives a different one.
`hash.sha256(text)` and `hash.sha256File(path)` give the SHA-256 as 64
lowercase hexadecimal digits; the file is read in pieces. The other kinds are
listed under [Encodings and more checksums](#encodings-and-more-checksums).

```dksh
print("${hash.sha256("abc")}\n")
```

```output
ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
```

`hash.hmac(algorithm, key, message)` gives the HMAC (the keyed hash that signs web
hooks and API requests) as lowercase hex; the algorithms are `"sha256"` and
`"sha512"`.

```dksh
print("${hash.hmac("sha256", "key", "The quick brown fox jumps over the lazy dog")}\n")
```

```output
f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8
```

### 3D pictures: `gfx`

A software rasterizer, DOS-style: a pixel buffer, meshes, a camera, and a
z-buffer. The scene and the camera are plain values; only the inner loops are
native, so it is slow next to a graphics card and fast enough to turn a cube.

| Function | What it does |
|---|---|
| `gfx.buffer(w, h)`, `gfx.free(b)`, `gfx.size(b)` | make, release and measure a pixel buffer (colors are `0xRRGGBB` or `[r, g, b]`) |
| `gfx.clear(b, color)`, `gfx.pixel(b, x, y, color)`, `gfx.get(b, x, y)`, `gfx.line(b, x0, y0, x1, y1, color)`, `gfx.rect(b, x, y, w, h, color)` | 2D drawing; `y` grows downward and everything is clipped |
| `gfx.mesh(kind, {segments})`, `gfx.loadObj(path)`, `gfx.freeMesh(m)` | `cube`, `sphere`, `cone`, `cylinder`, `torus`, `plane`, or a Wavefront OBJ file |
| `gfx.render(b, scene, camera, options)` | draw `[{mesh, at, rotate, scale, color}]` seen from `{eye, target, fov}`; `mode` is `"wire"`, `"flat"` or `"gouraud"` |
| `gfx.checksum(b)`, `gfx.bytes(b)` | the exact pixels as a number (for tests) or as RGBA bytes (for `term.image` or a file) |
| `gfx.text(b, {width})`, `gfx.blocks(b, {width})`, `gfx.show(b, {width})` | the picture as characters, as true-color half blocks, or on the terminal at the best level it has |

`gfx.show` asks `term.level()`: on a terminal with Kitty graphics it sends the
pixels, on any other screen it draws two pixels per cell with the half block,
and without a terminal it prints characters. The same script therefore works
over ssh and in a pipe. In a scene `x` goes right, `y` up, and a camera at
`[0, 0, 3]` looks at the origin; rotations are radians. A triangle with a corner
closer than 0.05 to the camera is left out rather than clipped.

A buffer is 1 to 4096 pixels wide and high, and at most 16777216 pixels in all.

What `gfx.render` uses when you leave something out: a mesh is `at` `[0, 0, 0]`,
with no rotation, `scale` 1 (a number or `[x, y, z]`) and a light grey `color`.
The camera needs `eye`; `target` is `[0, 0, 0]`, `fov` is 60 degrees (1 to 170)
and `up` is `[0, 1, 0]`. The options are `mode` (`"gouraud"`), `light`
(`[0.4, 0.8, 0.6]`), `cull` (`true`; `false` also draws the back faces) and
`clear`, a color that fills the buffer first. In `"wire"` mode hidden lines show
through. An unknown key, or a camera without `eye`, is an error. `gfx.render`
returns nothing.

`gfx.loadObj` reads the `v x y z` lines of a Wavefront OBJ file as points and the
`f` lines as faces. The first point is number 1, a face has three or more
corners, and the `a/b/c` form and negative numbers work. The lighting is worked
out from the faces. Like `gfx.mesh`, it returns a number that names the mesh.

```dksh
var b = gfx.buffer(96, 48)
var scene = [
    {mesh: gfx.mesh("sphere"), at: [-0.7, 0, 0], color: 0xffffff},
    {mesh: gfx.mesh("cube"), at: [0.8, 0, 0], rotate: [0.4, 0.6, 0], color: 0xffffff},
]
gfx.render(b, scene, {eye: [0, 1.2, 3.2], fov: 50}, {mode: "gouraud"})
print(gfx.text(b, {width: 48}))
```

```output
                                                
                                                
                                                
                          -==###-               
                =*%#+:   .:=#@@@@@+-            
               +#%@@@%:  :::::*@@%%#+           
               -+*###*. .::::::====:            
                .:--:     ::::-==-.             
                           .:--:.               
                                                
                                                
                                                
```

### Logging: `log`

For scripts that run from cron or a service unit: levelled lines that say what
the script is doing, on standard error, so standard output stays for the
result.

| Function | Description |
|---|---|
| `log.debug(msg...)`, `log.info(msg...)`, `log.warn(msg...)`, `log.error(msg...)` | write `LEVEL: msg` to standard error; several arguments are joined with spaces, as `print` does; nothing when the level is below the current one |
| `log.fatal(msg...)` | write `FATAL: msg` (not when the level is `off`), then end the script with status 1, as `exit(1)` does |
| `log.setup(options = {})` | change the options given: `level`, `timestamps`, `name`, `file`, `journal` (below); an unknown option is an error |
| `log.level()`, `log.level(name)` | the current level's name, or set it |

The levels are `debug`, `info` (the default), `warn`, `error` and `off`. The
environment variable `DKSH_LOG_LEVEL` sets the level before the script says
anything; `log.setup` or `log.level` overrides it. The label is colored (gray,
cyan, yellow, red, bold red for fatal) only when standard error is a terminal,
`NO_COLOR` is empty and `TERM` is not `dumb`.

| Option | Description |
|---|---|
| `level` | one of the five levels |
| `timestamps` | `true`: lines on the screen start with the time, `2026-12-11T19:30:00-05:00 WARN: msg` |
| `name` | what the journal files the lines under (default `dksh`) |
| `file` | a path: every line that passes the level is appended there, without color and always with the timestamp. A path that cannot be written is an error at once |
| `journal` | `true`: also run `logger -t NAME -p user.LEVEL -- msg` for each line. Skipped silently when `logger` is not on `PATH`; it never fails the script |

```dksh
log.setup({level: "warn"})
log.info("not shown")
log.warn("disk is", "90% full")
print("${log.level()}\n")
```

```output
WARN: disk is 90% full
warn
```

### Checks and report lines for tests: `testing`

The group is for the `test` blocks that `dksh --test` runs (see
[Tests](advanced-scripting.md#tests)), and works in any script. `assert` stays
the plain check; these show what was wrong.

| Function | Effect |
|---|---|
| `testing.eq(actual, expected, message = null)`, `testing.ne(actual, other, message = null)` | fail unless the values are equal (`ne`: unless they differ), and show both; for lists and maps also the first place they differ, as `at .a[2]: expected 3, got 4` |
| `testing.throws(fn, pattern = null)` | fail unless `fn` raises an error; a string `pattern` must be in its message, a regex must match it; returns the message |
| `testing.approx(a, b, eps = 1e-9)` | fail unless two numbers differ by at most `eps` |
| `testing.matches(s, pattern)` | fail unless the string matches the regex (a string is taken as one) |
| `testing.skip(reason)` | end the running test as skipped; only in a test block run with `--test` |
| `file.tempDir()`, `file.tempFile(text = "")` | a new directory or file in a private directory under `$TMPDIR` (else `/tmp`); removed when the test ends, outside a test when the script ends |
| `testing.env({NAME: "value", OTHER: null}, fn)` | run `fn` with those environment variables set (null removes), then put them back, also after an error; returns what `fn` returns |
| `testing.snapshot(name, value)` | compare with `snapshots/NAME.snap` next to the file: a string as it is, anything else as indented JSON; a missing snapshot is written; a different one fails with a line diff, or is replaced when `DKSH_UPDATE` is set. The name is a plain file name (no `/` or `..`), the folder is next to the script that calls it, and writing a snapshot prints a `NOTE` line |
| `testing.bench(fn, {runs: 10, warmup: 1})` | seconds per call as `{min, median, mean, max, runs}` |
| `debug.gc()` | collect garbage now; `{live, collections}`, `live` in bytes |
| `debug.noLeak(fn, {runs: 50, slack: 262144})` | fail when calling `fn` keeps growing live memory (see below); returns `{growth, perRun}` |
| `debug.gcStress(n, fn)` | run `fn` collecting garbage every `n` allocations; returns what `fn` returns |
| `testing.passed(msg)`, `testing.failed(msg)`, `testing.section(title)` | print `PASSED: msg`, `FAILED: msg` or `== title ==` on standard output |

```dksh
try {
	testing.eq([1, [2, 3]], [1, [2, 4]])
} catch (e) {
	print("${e.message}\n")
}
print("${testing.throws(fn() { error("disk full") }, "full")}\n")
testing.approx(0.1 + 0.2, 0.3)
testing.env({GREETING: "hi"}, fn() {
	print("${env.GREETING}\n")
})
print("${env.GREETING}\n")
```

```output
testing.eq: expected [1, [2, 4]], got [1, [2, 3]]
  at [1][1]: expected 4, got 3
disk full
hi
null
```

**Report lines.** The three report functions print one line on standard output.
Several arguments are joined with spaces, as `print` does. The labels are
colored (green and red, and the heading bold) only when standard
output is a terminal, `NO_COLOR` is empty and `TERM` is not `dumb`; otherwise
the lines are plain. `dksh --test` colors its own `ok`, `FAIL` and `skip`
lines the same way.

```dksh
testing.section("parsing")
testing.passed("parser works")
testing.failed("lexer", "broke", 3)
```

```output
== parsing ==
PASSED: parser works
FAILED: lexer broke 3
```

**Memory.** dksh frees memory with a collector, so a program cannot lose
memory; what `noLeak` finds is memory that something still refers to, such as a
list that only grows or a cache that is never emptied. It calls `fn` once,
collects, notes the live bytes, calls it `runs` more times, collects again, and
fails when the live bytes grew by more than `slack`. The collector reads the
machine stack for pointers, so it may keep a few dead objects alive; `slack` is
how much growth to forgive, and a real leak shows as growth in proportion to
`runs`. `gcStress` runs `fn` with a collection every `n` allocations, which
finds values a program holds where the collector cannot see them; it is slow
with a small `n`. `dksh --test --gc-stress=N` does it for all the tests, and
`--memory` prints each test's change in live bytes.

```dksh
var cache = []
fn grow() {
	var row = []
	for (i in 0..200) {
		list.push(row, i)
	}
	list.push(cache, row)
}
try {
	debug.noLeak(grow, {runs: 20, slack: 1000})
} catch (e) {
	print("leak found\n")
}
```

```output
leak found
```

### Script arguments: `cli.parse`

When you run a script you can type more words after its name. Those words are
the script's **arguments**. An argument that starts with a dash, such as
`--times`, is an **option**: it changes how the script behaves. `cli.parse`
reads the arguments for you.

You tell it which options your script accepts. It gives back a value, usually
called `opts`, that holds what the person typed. Save this as `greet.dksh`:

```dksh file=greet.dksh
const opts = cli.parse({
	times: {short: "t", default: 1, help: "how many times to say it"},
	loud:  {default: false, help: "use capital letters"},
}, {about: "Say hello.", name: "greet"})

for (name in opts.args) {
	var line = "hello ${name}"
	if (opts.loud) {
		line = text.upper(line)
	}
	for (i in 0..opts.times) {
		print("${line}\n")
	}
}
```

Run it, first with only a name, then with options:

```sh run
dksh greet.dksh Ann
dksh greet.dksh --times 2 --loud Ann Bob
```

```output
hello Ann
HELLO ANN
HELLO ANN
HELLO BOB
HELLO BOB
```

Reading the script:

- `times` and `loud` are the names of the options. A person types `--times`;
  the script reads `opts.times`.
- `short: "t"` adds a short name of one or two characters, so `-t 2` means the same as
  `--times 2`; `short: "if"` is typed `-if` (see "More rules").
- `default` is the value when nobody types the option.
- `help` is the line that explains the option to the person running the script.
- `opts.args` holds every argument that was not an option: here, the names.
- `about` says what the whole script does, and `name` is what the script calls
  itself in messages (without it, the file's name).

Anyone can ask what a script accepts with `--help`:

```sh run
dksh greet.dksh --help
```

```output
Usage: greet [options] [args...]

Say hello.

Options:
  -t, --times NUMBER  how many times to say it (default: 1)
      --loud          use capital letters
  -h, --help          show this help and exit
  -d, --debug         show debug output, if the script has any
```

A mistake ends the script with status 2 and says what was wrong:

```sh run
dksh greet.dksh --times lots Ann
echo "status $?"
```

```output
greet: --times needs a whole number, got 'lots'
Try 'greet --help' for more information.
status 2
```

`-d` and `--debug` come with every script, and all they do is set `opts.debug` to
`true` (it is `false` otherwise). What debug output is, is up to the script:

```dksh
var opts = cli.parse({}, {name: "tool", args: ["-d"]})
if (opts.debug) {
	print("debug output is on\n")     # debug output is on
}
```

`--help` shows each option's default after its help text, as `(default: 1)`. A switch
(`default: false`), an option with no default, an empty list and an empty text
(`default: ""`) show none: an empty default means "work it out", and printing
`(default: )` would tell the reader nothing.

**Kinds of option.** The `default` decides what an option takes. `type` says it
outright: `"bool"`, `"int"`, `"float"`, `"string"`, `"list"`, `"datetime"` or `"count"`.

| You write | The person types | The script gets |
|---|---|---|
| `default: false` | `--loud` | a switch: `true` or `false` |
| `default: 1` | `--times 3` | a whole number |
| `default: 1.5` | `--wait 0.5` | a number with a fraction |
| `default: "world"` | `--name Ann` | text |
| `type: "list"` | `--skip a --skip b` | every value, in an array |
| `type: "datetime"` | `--since 2026-01-31` | a date |
| `type: "count"` | `-v`, `-vvv`, `--verbose --verbose` | how many times it was typed (a whole number; the `default`, 0 if left out, is where it starts) |
| neither | `--name Ann` | text, or `null` if not typed |

**Plain words with names.** A script often needs words that have no dash, such
as a folder to work on. With `positional: true` an option is filled by the
word's place instead of `--name`. `choices` lists the only values allowed, for
positionals and for ordinary options. Save this as `tag.dksh`:

```dksh file=tag.dksh
const opts = cli.parse({
	action: {positional: true, required: true, choices: ["add", "remove"], help: "what to do"},
	names:  {positional: true, type: "list", help: "who to do it to"},
}, {name: "tag"})

for (name in opts.names) {
	print("${opts.action} ${name}\n")
}
```

```sh run
dksh tag.dksh add ann bob
dksh tag.dksh rename ann
echo "status $?"
```

```output
add ann
add bob
tag: ACTION must be one of add, remove, got 'rename'
Try 'tag --help' for more information.
status 2
```

- The words are handed out in the order the names are listed.
- A missing `required` word is reported, and so is a word too many.
- A positional with `type: "list"` takes all the words that are left, so it
  goes last. A required positional cannot follow an optional one.
- With positionals, `opts.args` is empty.

**Named words, as `dd` takes `if=` and `of=`.** `named: true` makes an option
that is typed as a plain word `name=value`, in any order, with no dashes:

```
const opts = cli.parse({
	input: {named: true, required: true, help: "read from FILE"},
	of: {named: true, default: "-", help: "write to FILE"},
	bs: {named: true, type: "int", default: 512, help: "block size"},
}, {args: ["of=out.bin", "input=in.bin", "bs=0x10"]})
print("${opts.input} ${opts.of} ${opts.bs}\n")
```

- The name is the option's name written the same way as for `--name` (`dryRun`
  is typed `dry-run=1`). The value is everything after the first `=`, converted
  and checked like any option (`type`, `choices`, `default`, `required`, `help`;
  `type: "list"` may be given again and again).
- A named option has no dashes and no `short`, cannot be `positional`, and cannot
  be a switch. `--of=b` is not accepted for it.
- `--help` lists it under "Arguments" as `of=VALUE`.
- A word with an `=` that names no declared option stays a plain word in
  `opts.args`, except when the script declares named options and no positionals:
  then it is an error (`unknown argument inpu=`), so a mistyped name is not lost.
  After `--` every word is plain.

**Subcommands, as in `git commit` or `tool add FILE`.** The setting `commands`
names them. Each has a `help` line, an optional longer `about`, and its own
`options` (written like the options of the script, positionals included):

```
const opts = cli.parse({
	verbose: {short: "v", type: "count", help: "more output"},
}, {name: "tool", args: ["-v", "add", "-f", "a.txt"], commands: {
	add:    {help: "add a file", options: {
		force: {short: "f", default: false, help: "overwrite"},
		file:  {positional: true, required: true, help: "what to add"},
	}},
	remove: {help: "remove files", options: {names: {positional: true, type: "list"}}},
	list:   {help: "list files"},
}})
print("${opts.command} ${opts.file} ${opts.force} ${opts.verbose}\n")
```

- The first plain word names the command, and `opts.command` holds its name. The
  options of the script (here `--verbose`) may come before the command or after
  it; the options of a command only after it. The other commands' options are not
  in `opts`.
- No command, or one that is not listed, ends the script with status 2 and
  lists the commands. `tool --help` lists them with their `help` lines;
  `tool add --help` shows the usage of `add` with the options of the script
  and its own. Messages name the command (`tool add: FILE is required`).
- A command's options cannot use the name, long name or short name of an option
  of the script, and no option may be called `command`.
- Commands do not nest (a command has no `commands` of its own).
- The words after `--` are never read as the command.

**Turning a switch off, counting it, and reading the environment.**

- `--no-NAME` turns the switch `NAME` off: `--no-color` sets `color` to `false`
  (useful when its default is `true`). It also sets a count back to 0. If a
  switch is really named `noColor` (typed `--no-color`), that one wins. `--no-NAME=x`
  is an error, and so is `--no-NAME` for an option that is not a switch.
- A `count` switch adds one each time it is typed, grouped or not: `-vvv` gives
  `opts.verbose == 3` and `-v --verbose` gives 2. Like any switch it never takes
  the next word. `--verbose=false` sets it back to 0.
- `env: "APP_DIR"` lets a variable of the environment give the value when the
  option was not typed. A typed option beats the variable, which beats `default`.
  A variable that is unset or empty is ignored. A switch reads `true`, `1`,
  `false` or `0` (a count reads a whole number); other options read the text as if
  it had been typed, so `type`, `choices` and `required` apply, and a wrong value
  stops the script with status 2 naming the variable (`--n (from APP_N) needs a
  whole number, got 'x'`). `--help` shows `(env: APP_DIR)`. A positional cannot
  have `env`. A `required` option is satisfied by its variable.

**More rules.**

- `required: true` stops the script unless the person types the option.
- A name of two words has a capital in the script and a dash on the command
  line: `dryRun` is typed `--dry-run` and read as `opts.dryRun`.
- `--times 3`, `--times=3`, `-t 3` and `-t3` all mean the same. Switches can be
  grouped (`-vx`). After `--`, nothing is read as an option.
- **Which options take the next word** depends only on the option's kind, never
  on its name or its length. A switch (`default: false`, or `type: "bool"`) never
  takes a value: `--version x` leaves `x` as a plain word, and `-a -v -p -r` with
  four switches sets all four. Every other kind (text, number, date, list) takes
  one. In a group such as `-vo file`, switches are set from left to right, and an
  option that takes a value takes the rest of the word (`-ofile`) or, when nothing
  is left, the next word; so `-ov` means `-o` with the value `v`.
- What `cli.parse` does not do: it does not shorten long names (`--verb` is not
  `--verbose`), it does not read `-t=3` as `-t 3` (the value would be `=3`; write
  `-t 3`, `-t3` or `--times=3`), and the items of a `type: "list"` option are always
  text (`--n 2` gives `"2"`, even with a number default; convert with `int(...)`).
  A word that looks like a negative number (`-5`) or is a lone `-` is a plain word,
  unless an option has the short name `5`. Numbers are read in decimal or hex
  (`0x10`). It has no options that exclude each other, and no
  built-in `--version`; test `opts.version` yourself and print the version.
- An option that takes a value (`--logdir PATH`) uses the next word as the value,
  even when that word starts with a dash (`--logdir -x` gives `-x`). If there is no
  next word, the script stops with `--logdir needs a value` and status 2.
- A two-character short such as `short: "if"` is typed as one word, `-if 3` or
  `-if=3`, and is never grouped or followed directly by its value. When a word
  matches a two-character short exactly, that option wins over reading the letters
  as grouped one-character switches (`-if` is then not `-i -f`). A two-character
  short may start with `h` or `d` (only `-h` and `-d` alone are reserved).
- Every script gets `-h`, `--help`, and `-d`, `--debug`, which only sets
  `opts.debug`. Your options cannot be named `help`, `debug` or `args`, or use
  `-h` or `-d`.
- The setting `args` gives `cli.parse` a list to read instead of what was
  typed, to try things out.

---

## The shell around the language

Using the prompt, the line editor, history, completion, job control, tables
and records at the prompt, help and error codes, the debugger, `--test`,
flowcharts, editors, terminals, environment variables, exit statuses and
login shells are described in [the shell guide](shell.md). Moving from other
languages is in [Coming from bash](advanced-scripting.md#coming-from-bash) and
[Coming from Python](advanced-scripting.md#coming-from-python). Larger scripts are in
[Advanced scripting](advanced-scripting.md).


---

## A complete example

A log-rotation script using most of the language:

```dksh
#!/usr/bin/dksh
# rotate.dksh DIR [DAYS] — compress old logs, write a JSON report.

if (len(args) < 1) {
	printErr("usage: rotate.dksh DIR [DAYS]\n")
	exit(2)
}

const logDir = args[0]
const days = len(args) > 1 ? int(args[1]) : 7
const lock = "/tmp/rotate.lock"

if (exists(lock)) {
	error("another rotation is running (${lock})")
}
file.write(lock, str(sys.pid()))
trap("EXIT", fn(sig) {
	rm -f $lock
})

class Report {
	var done = []
	var failed = []
	var bytes = 0

	fn add(name, size) {
		list.push(self.done, name)
		self.bytes += size
	}
	fn fail(name, why) {
		list.push(self.failed, {file: name, reason: why})
	}
	fn toJson() {
		return json.stringify({compressed: self.done, failed: self.failed,
							  bytes: self.bytes, finished: time.format("%F %T")}, 2)
	}
}

var report = Report()
var old = @(find $logDir -name '*.log' -mtime +${days})

for (log in old) {
	var size = int(text.trim($(wc -c < $log)))
	try {
		gzip -f $log
		report.add(path.base(log), size)
	} catch (e) {
		report.fail(path.base(log), e.message)
	}
}

file.write("${logDir}/rotation-report.json", report.toJson())
print("${len(report.done)} compressed, ${len(report.failed)} failed, ${report.bytes} bytes\n")
if (len(report.failed) > 0) {
	exit(1)
}
```

Run it with tracing to see every command:

```sh
dksh -x rotate.dksh /var/log/myapp 14
```

---

## Known limits

Things dksh does not do, or does differently than you might expect. You can skip
this until one of them surprises you.

- Source nested more than 500 levels deep is refused (a block counts one level,
  each `(` or `[` two), and so is a statement chaining more than 2000
  operators, members, calls, stages or `else if`s.
- A standalone `}` word always ends a command (`echo }` needs quotes).
- Functions used as commands run in-process; inside a pipeline or as a
  background job they run in a forked child, so their variable changes do not
  persist.
- You never free memory yourself. A *collector* finds what nothing refers to
  any more (it is a conservative tracing collector, not reference counting, so
  values that refer to each other in a circle are collected too).
- `$( )` and `@( )` hold one command, or commands joined with `|`, `&&` or `||`,
  not several statements.
- A trap handler runs between statements; it cannot interrupt a command that
  is already running.
- `file.lines` reads the whole input before giving the first line. To read as
  lines arrive, start a chain with a command (`tail -f log |> ...`).
- There are no aliases; use functions.
- The debugger stops in forked parts (`$( )`, `|` steps, `subshell`, `&`) only
  after `set follow-fork child`. Ctrl-C while dksh itself reads input (`input`) takes effect after
  the line is read.
