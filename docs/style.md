# The dksh style, and `dksh fmt`

dksh is a language in the C and Zig family, and its code looks like theirs.
`dksh fmt` writes that layout for you, so nobody has to argue about it or fix it
by hand. This page is the style, then the tool.

**In short:** run `dksh fmt script.dksh` and the file is laid out the dksh way.
It changes spacing and indentation only, never your commands, strings,
comments or line breaks, and it refuses to write a file whose meaning would
change. To try it without changing anything: `dksh fmt --diff script.dksh`.

## What it changes, and what it never touches

`dksh fmt` changes **layout**: indentation (a tab per level), the space between the parts of an
expression, where an opening brace goes, blank lines and trailing space. It does
not change anything else.

- **Commands are yours.** A line the shell reads as a command (`ls -la | grep x
  > out`, `cp -r a b && echo done`) keeps its words, pipes, redirections,
  quoting and spacing exactly as you wrote them. The shell does not reformat a
  command, because spaces in one can mean something. Only the indentation of the
  line, and the blank lines around it, are set.
- **Strings are yours.** Everything between the quotes, `${ ... }` included, and
  every triple-quoted string, is left alone.
- **Comments are yours.** A `#` comment stays where it is. One on its own line
  takes the indentation of the code around it. One after code keeps the space
  you put before it, so columns you lined up stay lined up. The first line of a
  script (`#!/usr/bin/env dksh`) is not touched.
- **Your line breaks are yours.** It never joins two lines or splits one, apart
  from the brace and `else` rules below. A list you wrote one item to a line
  stays that way, and so does a `|>` chain.

Before it writes anything it parses the result and checks that the program is
the same, comment for comment. If it ever is not, the file is left as it was and
you are told. That check has never failed on the code in this repository.

## The rules

**One tab per level.** (`dksh fmt --indent=4` writes four spaces per level instead, 1 to 8 are
accepted; nothing else in the style changes. A project can set this once in an
`.editorconfig` beside its scripts, with `indent_style`, `indent_size` and
`tab_width`; `--indent` wins over the file, and standard input is never looked up.) A line that continues inside `(`, `[` or `{`
is indented one level more than the line that opened it, whatever column the
bracket was in. A line that starts with `|>` continues the statement above it,
one level in.

```dksh
fn describe(items) {
	var names = items
		|> where(.size > 0)
		|> map(.name)
	return {
		count: len(names),
		first: names[0],
	}
}
```

**The opening brace is on the line of what opens it**, and `else`, `catch` and
`finally` follow the closing brace on the same line.

```text
fn pick(x)                 # before
{
    if (x > 0)
    {
        return 1
    }
    else
    {
        return 2
    }
}
```

```dksh
fn pick(x) {
	if (x > 0) {
		return 1
	} else {
		return 2
	}
}
```

**One space around binary operators and after a comma.** No space inside `( )`
or `[ ]`, none between a function and its parenthesis, none after a prefix
operator.

```dksh
var total = price * count + tax
var inside = lo <= x && x < hi
var negative = -x + !done
print("${add(1, 2)} ${[1, 2, 3]}\n")
```

**Maps have no space inside the braces, and a space after the colon.** Blocks
do have one: `{ return x }`. An empty one is `{}`.

```dksh
var point = {x: 1, y: 2}
var double = fn(n) { return n * 2 }
```

**Conditions and ternaries.** A space between `if`, `while`, `for`, `switch` or
`catch` and its parenthesis. A ternary has spaces around `?` and `:`.

```dksh
if (ready) { start() }
var label = n == 1 ? "item" : "items"
```

**A trailing comma keeps the lines.** Write a list or map one item to a line and
the formatter keeps it that way and indents the items. Write it on one line and
it stays on one line.

```dksh
var steps = [
	"fetch",
	"build",
	"test",
]
```

**At most one blank line in a row**, none at the start of a file, none right
after `{` or right before `}`, none at the end. The file ends in one newline.

**Names.** `fmt` does not rename anything; the code in this repository uses
`camelCase` for functions and variables (`loadConfig`, `nextDrop`),
`UPPER_CASE` for constants (`MIN_COLUMNS`), and `CapitalCase` for classes,
structs and enums. A variable is not named like a built-in group (`path`, `time`,
`text`, `file`, `table`, `log`...): at the top of a file that is a warning.

**Line length** is not checked: break a long line where it reads best, with
a bracket, and the indentation follows.

## Using it

```sh
dksh fmt script.dksh              # rewrite the file; prints nothing
dksh fmt a.dksh b.dksh lib/*.dksh # any number of files
dksh fmt --check script.dksh      # change nothing; name each file that would change
dksh fmt --diff script.dksh       # change nothing; print what would change
dksh fmt - < script.dksh          # read standard input, write standard output
```

| Status | Means |
|---|---|
| `0` | done; with `--check`, every file was already formatted |
| `1` | `--check` found a file that would change (the names are printed) |
| `2` | a syntax error (reported as `dksh -n` reports it, and the file is not changed), or a file that cannot be read or written |
| `3` | the formatted program would not mean the same (a bug in `dksh fmt`: please report it); the file is not changed |

The other files on the command line are still done when one fails. A file keeps
its mode and owner, since it is written in place.

`dksh fmt` is a command of `dksh`, not of the shell: it is not available as a
word at the prompt. Use `dksh fmt` there, as above. (If you have a script that
is itself called `fmt`, run it as `dksh ./fmt`.)

`dksh fmt --migrate script.dksh` is a different job: it does not touch the
layout, it only writes the new name of a function that moved into a group in an
older script (`split(s, ",")` becomes `text.split(s, ",")`). Add `--diff` to see
what it would change first. Run it once on an old script, then run `dksh fmt`
for the layout.

For continuous integration, `dksh fmt --check $(git ls-files '*.dksh')` fails the
build when something is not formatted.

## In your editor

- **Language server.** `dksh --lsp` answers `textDocument/formatting` with one
  edit that replaces the document; a document with a syntax error gets no edit.
  In Neovim, `vim.lsp.buf.format()` does it; see [editors](../editors/README.md).
- **Any editor** that can pipe a buffer through a program: `dksh fmt -`. In Vim
  or Neovim, `:%!dksh fmt -` formats the buffer, and
  `setlocal formatprg=dksh\ fmt\ -` makes `gggqG` do the same (tried with Vim on
  a valid file). On a buffer with a syntax error the program prints its message
  on standard error and nothing on standard output, and an editor may then take
  that as the new text: press `u` to undo. The language server does not have
  this problem.

## Why these choices

- A shell script is mostly commands, and a command's spacing and quoting are
  its meaning, so the formatter leaves them alone. Reformatting a command would
  be a way to break a script.
- Joining and splitting lines is where formatters start to disagree with their
  users. Keeping your line breaks means that formatting an existing file changes
  little, and a diff of a formatted file shows what you changed.
- Braces on the line of the thing they open is the C, Java and Zig convention,
  and the one every example in these documents already used.
