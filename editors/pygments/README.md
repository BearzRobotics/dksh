# dksh for Pygments

`dksh_lexer.py` is a [Pygments](https://pygments.org/) lexer (`DkshLexer`, name `dksh`, file names `*.dksh`,
MIME type `text/x-dksh`) for tools that colour code at publication time: static site generators,
Sphinx, `pygmentize`. It needs Pygments 2.19 or later and nothing else, and it is one file. `zig build`
installs it to `PREFIX/share/dksh/syntax/dksh_lexer.py`.

```
pygmentize -l editors/pygments/dksh_lexer.py:DkshLexer -x -f html script.dksh
pygmentize -l editors/pygments/dksh_lexer.py:DkshLexer -x -f terminal256 script.dksh
```

From Python, put the file on `sys.path` and `from dksh_lexer import DkshLexer`; to have Pygments find it
by name (`-l dksh`), register it as a plugin through the `pygments.lexers` entry point of your own package.

## Token types

| Token | Used for |
|---|---|
| `Keyword`, `Keyword.Declaration`, `Keyword.Namespace` | `if`, `for`, ...; `var`, `const`, `fn`, `class`, ...; `import`, `as` |
| `Keyword.Constant` | `true`, `false`, `null` |
| `Name.Builtin` | built-in functions (`print(`), library functions (`text.split`), stages after `\|>`, built-in commands (`cd`, `echo`) |
| `Name.Builtin.Pseudo` | `env`, `self`, `args` |
| `Name.Function` | a function being defined or called, a command word, a stage of your own |
| `Name.Class` | the name after `class`, `struct`, `enum`, `extends` |
| `Name.Variable` | `$name`, `@name`, a declared or assigned name, the name in `env.NAME` |
| `Name.Property` | a member after a dot, the `.field` of `where(.size > 1)` |
| `Name.Attribute` | a command option: `-l`, `--color=auto` |
| `Operator`, `Punctuation` | `\|>`, `=>`, `..`, comparison, redirections (`2>&1`, `>>`); brackets, commas |
| `String.Double`, `String.Single`, `String.Escape` | `"text"` and `"""text"""`; `'raw'`; `\n`, `\u{1f600}` |
| `String.Interpol` | `${ }`, `$( )` and `$name` inside a string, and the format after the `:` of `${x:.2f}` |
| `String.Regex` | the string of `regex('...')` and the right side of `=~` and `!~` |
| `Number.Integer`, `.Hex`, `.Oct`, `.Bin`, `.Float` | `1_000`, `0x1f`, `0o17`, `0b101`, `3.14`, `1e9` |
| `Comment.Single`, `Comment.Hashbang` | `# note`; the `#!` first line |

## How it reads the two modes

dksh has a command mode and an expression mode, and a regular-expression lexer cannot tell them
apart exactly. The lexer follows the rules of the prompt's colors and of the Vim file: a word where a
command can start (a line start, or after `;`, `&&`, `||`, `|`, `{`, `$(`, `if`, `while`) is a command
unless an assignment, a call, an index, a label or a map key follows it; after `var`, `const`, `return`,
`yield` and an assignment the rest of the line is an expression. It is a reading for colour, not a
checker. Known limits: words in a command's arguments that spell a keyword (`echo in the end`) are
coloured as keywords; `;` inside `var a = 1; echo hi` does not start a command; a backtick or an
unterminated single quote gives an `Error` token.

## Keeping it right

The word lists between the `BEGIN` and `END` markers are written by `gen.py` from `src/helpdata.zig` and
`src/parser.zig`: run `python3 editors/pygments/gen.py` after the language changes. Two tests fail when
it lags, so a new keyword, function or stage cannot be forgotten:

- `tests/pygments_lexer.py` (part of `zig build spec`; skipped with a message when Pygments 2.19 or later
  is missing) checks that the lists are the compiler's, that every keyword, command, function, library
  function, stage, field and method gets its token type, that every `.dksh` script of the repository and
  every dksh block of the documents lexes with no `Error` token and gives the text back, and the forms
  above. Name more directories on its command line, or in `DKSH_LEXER_CORPUS` (colon separated), to lex
  your own scripts too.
- `tests/toolsync.py` runs `gen.py --check` too.
