# Design: one way to do it

**In short:** for each simple job there is one form that the documentation
teaches. A second form exists only when it does a different job, or when it is
labeled a migration aid for people coming from bash. If you only want to know
which form to use, go to [Which one do I use](#which-one-do-i-use).

dksh is meant to be learned from a page or two of examples, by people who may
know little bash. A language where every simple task has several spellings
cannot be learned that way: the learner has to read other people's scripts
before they can write their own. So dksh keeps to this rule.

**Each simple task has one native way.** The guide shows that way and the
examples use it.

The rule has three parts.

1. **One native form per task.** When two forms do the same job, one is the
   native one, and the documentation says which. The table below names it.
2. **A second form is a migration aid, and says so.** A few forms exist only
   because people arrive from bash or another POSIX shell and type them without
   thinking. `echo` is the clearest. A migration aid is kept on purpose, is
   labeled "for bash users" where it is documented, and names the native form.
   The other half of the same idea is a hint: when a bash habit has no dksh
   meaning (`export X=1`, `$?`, `$1`, `fi`), the error says what to write
   instead (codes E0101 to E0125, E0128 and E0129, `dksh --explain CODE`).
3. **A new feature that overlaps an old one has to say why.** See the checklist
   at the end.

Two forms with different jobs are not a violation. `$( )` gives a string,
`@( )` gives lines and `capture()` gives the output, the errors and the status:
three results, three forms.

## Which one do I use

| To | Use | The other forms |
|---|---|---|
| write a line of text | `print("${x}\n")` | `print` adds no newline. `echo x` ends its line and is for bash users; `printErr(x)` goes to standard error |
| build text from values | `"hello ${name}"` | `text.join(list, sep)` for a list. `str(x)` converts one value |
| take part of a string or list | a slice, `s[1..3]` | none: `substr` is gone |
| ask whether something is inside | `x in s` | `text.contains(s, x)` and `list.contains(items, x)` run the very same code; they exist because people look for the name, not as a second behaviour |
| add to a list | `list.push(list, x)` | `list += [x]` also works |
| keep a command's output | `$(cmd)` text, `@(cmd)` lines | `capture(cmd)` when you also want the errors and the status |
| ask whether a command worked | `status(cmd)` | `capture(cmd).status` when you also want its output |
| go on after a command fails | `cmd \|\| true` | `try { } catch (e) { }` when you need the error; `set +e` for a whole script |
| ask about a path | `isFile(p)`, `isDir(p)`, `exists(p)` | `path.type(p)` for a `switch` on every kind. `test -f p` and `[ -f p ]` are for bash users |
| read a file | `file.read(p)`, or `file.lines(p)` for its lines | `cat p` is a program; `p` read in a pipeline is `cat p \|> lines` |
| write a file | `file.write(p, text)` | `cmd > p` for what a command prints |
| take turns on a file with other scripts | `file.lock(p, fn)` | the program `flock` for a whole command line; `file.lock` guards several statements |
| make, copy, move or remove one file or directory | `file.mkdir(p)`, `file.copy(a, b)`, `file.move(a, b)`, `file.remove(p)` | the programs `mkdir`, `cp`, `mv` and `rm` for whole trees (`cp -r`) and for their options |
| list a directory | `file.list(dir)` for the names, `glob("dir/*")` for matching paths, `file.walk(dir)` for everything below it | `ls` shows them to a person; `ls \|> where(...)` gives records |
| sort a list | `sortBy(items)` | `list.sort(items)` runs the same code (likewise `list.reverse`, `list.unique`, `list.flatten`, `list.zip`, `list.chunk` and the stages of those names) |
| read data in text you hold | `json.parse(s)` | `s \|> from("json")` in a chain |
| read data from a file | `json.load(p)` | `file.read(p) \|> from("json")` |
| read data from a command | `cmd \|> from("json")` | `json.parse($(cmd))` |
| repeat | `for (x in list) { }` | `\|> each(f)` inside a chain; `while` for a condition |
| write a function | `fn name(a) { }` | `x => x + 1` for a one-line function given to another function |
| set the prompt | `fn prompt() { }` | `PS1` with bash escapes is for bash users |
| use code in another file | `import "lib" as lib` | `source lib.dksh` is for bash users and shares the global scope |
| set an environment variable | `env.NAME = "value"` | nothing: `export` is a hint |

```dksh run
var name = "dksh"
print("hello, ")
print("${name}\n")
var words = ["a", "b"]
list.push(words, "c")
print("${text.join(words, "-")} ${"b" in words} ${"hello"[1..3]}\n")
```

```output
hello, dksh
a-b-c true el
```

### Commands and their results

```dksh run
var out = $(printf 'a\nb\n')
var lines = @(printf 'a\nb\n')
var all = capture(sh -c 'echo out; echo err >&2; exit 3')
print("${len(out)} ${len(lines)} ${all.out} ${all.err} ${all.status}\n")
```

```output
3 2 out err 3
```

### When a command fails

A command that fails and is not handled stops the script. There is one tool for
each thing you might want to do about it, and they do not overlap:

| You want | Write |
|---|---|
| to ignore the failure | `cmd \|\| true` |
| to branch on it | `if cmd { }` or `if ! cmd { }` |
| the number | `status(cmd)` |
| the number and the output | `capture(cmd)` |
| the error, with its message and place | `try { } catch (e) { }` |
| every failure ignored from here on | `set +e` |

```dksh run
false || print("handled with ||\n")
print("${status(false)}\n")
try { false } catch (e) { print("caught, status ${e.status}\n") }
print("${capture(false).status}\n")
```

```output
handled with ||
1
caught, status 1
1
```

### Files and data

```dksh run
file.write("t.json", json.stringify({a: 1}))
print("${isFile("t.json")} ${path.type("t.json")} ${json.load("t.json").a}\n")
var rec = $(cat t.json |> from("json"))
print("${rec.a}\n")
```

```output
true file 1
1
```

### Loops and short functions

```dksh run
for (n in [1, 2]) { print("${n}\n") }
print("${map([1, 2], n => n * 2)}\n")
```

```output
1
2
[2, 4]
```

## The migration aids

These forms exist for people who come from bash. They are deliberate, and each
names the native form so that a new script can use it.

| Form | For | Native form |
|---|---|---|
| `echo` | writing a line | `print("${x}\n")` (`print` adds no newline) |
| `source file` | running a file in this scope | `import "file" as name` |
| `PS1`, `PS2` with `\u \h \w` | the prompt | `fn prompt() { }` |
| `test`, `[ ]` | asking about a file | `isFile(p)`, `isDir(p)`, `exists(p)`, `path.type(p)` |
| `which name` | what a name runs: a function, a built-in or a program (`-a`: every match) | the native form. `command -v name` and `command -V name` are kept for bash users and say the same. `type name` does not exist: `type(v)` with parentheses is the one `type`, the type of a value |
| `exit n`, `kill %1`, `sleep 1` | the same as the functions `exit(n)`, `kill(pid, sig)`, `sleep(s)` | the function, in an expression |

Where bash has a form that dksh does not accept, a hint says so and names the
dksh form instead. `export`, `unset`, `local`, `alias`, here-documents,
backticks, `$((...))`, `${x:-y}`, `$1`, `$?` and `case` are all in that group.

## Two modes, one function

A name can be called with parentheses in an expression or as a command word in a
line of shell. `exit(3)` and `exit 3`, `kill(pid, "TERM")` and `kill %1`, `sleep(1)`
and `sleep 1` do the same thing. That is the two-mode design of the language, not
a duplicate: a shell line is written as a command, and a program is written with
calls. Use the form that fits the line you are writing.

## Before adding a feature

A change that gives dksh a second way to do something has to pass these:

1. **Is it a different job?** If the results or the failure rules differ, it is
   a different tool. Say so in the help page, in one sentence.
2. **If it is the same job, which is native?** Name the native form in the new
   help page and in this document's table. If the new form is the native one,
   say what happens to the old one.
3. **Is it a migration aid?** Then label it "for bash users" in the guide and the
   help page, add it to the list above, and name its native form.
4. **Does a hint do the job?** A bash habit that has no good meaning in dksh gets
   an error code and a hint, not a second form.
5. **Do the examples use the native form?** The guide, the man pages and the
   shipped scripts show the native form; a migration aid appears only where it
   is explained.
6. **Do the tools know it?** A new keyword, operator, built-in, function, stage,
   option or error code is not finished until each tool that reads dksh knows
   it: update **fmt** (`src/fmt.zig`, and a case in `tests/toolsync.py` for new
   syntax), the **docs** (`docs/language.md`, `docs/shell.md`, the man pages
   in `docs/manpages/` (the roff in `docs/man/` is made from them by `zig build manpages`), the help text), the **highlighting**
   (Vim in `editors/vim`, Microsoft Edit in `editors/msedit` followed by
   `make-patch.sh`, tree-sitter in `editors/tree-sitter-dksh` followed by
   `python3 gen.py`, Pygments in `editors/pygments` followed by
   `python3 gen.py`; the prompt's own colors in `src/repl.zig` keep their
   keyword list by hand) and the **language server** (`src/lsp.zig`; most of it is
   read from `src/helpdata.zig` and `src/parser.zig`, so listing the thing there
   covers it). `tests/toolsync.py` reads the compiler's own lists and fails
   `zig build test spec` when one of them lags, so this step cannot be
   forgotten; `tests/treesitter.py` checks the grammar when `tree-sitter` and
   `nvim` are installed, and `tests/pygments_lexer.py` checks the Pygments lexer
   (every word gets its token, every script and document block lexes without an
   Error token) when Pygments 2.19 or later is installed.
7. **Do the manual pages and the help read well?** A new builtin goes into
   `dksh(1)` (roff and Markdown, with its options), a new environment variable
   into `src/envvars.zig` (the one list: `help environment` and the pages are
   made and checked from it) and into `dksh-config(5)`, a new keyword or escape
   into `dksh-language(7)`. Help text is short paragraphs separated by a blank
   line, with a list as indented lines, one item to a line (both the text form
   and the full screen wrap an item under its text);
   `tests/manpages.py` and `tests/help_layout.py` fail when a page lags or a
   paragraph runs on.
