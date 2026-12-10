# tree-sitter-dksh

A [tree-sitter](https://tree-sitter.github.io) grammar for dksh, with the
queries Neovim (nvim-treesitter), Helix and others use: `highlights.scm`,
`indents.scm`, `folds.scm`, `locals.scm` and `injections.scm`.

It is written from `docs/grammar.ebnf`, the source of truth for the syntax,
and has an external scanner (`src/scanner.c`) for the newline that ends a
statement: a newline does not end one inside brackets, after `&&`, `||`, `|`
and `,`, or when the next line goes on with `|>`, `else`, `catch` or `finally`.

## What it is, and is not

A line is read by its first word: a keyword, an assignment (`name =`,
`name +=`, `name++`), a call (`name(` with no space), or otherwise a command
with its words, redirections, `|`, `&&`, `||` and `&`; `|>` starts a value
pipe. The real parser also asks which names are declared, which a tree-sitter
grammar cannot, so the tree is exact for highlighting, folding and indenting
but is not a checker: use `dksh -n` or `dksh --lsp` for errors.

Known approximations:

- Words of a command are one part each: `$HOME/bin` is two words (`$HOME`,
  `/bin`), not one. The highlighting does not care.
- `n--` as a whole statement reads as a command word (`n++` is an
  assignment); in a `for (...; ...; i--)` header it is exact.
- A `$` before a closing quote (`"cost: 5$"`) is not accepted in a string.

## Tested

`python3 tests/treesitter.py` (part of `zig build spec`; skipped with a message
where `tree-sitter`, a C compiler or `nvim` is missing) does, in a temporary
copy and with temporary XDG directories:

1. `tree-sitter generate` (no conflict warnings) and `tree-sitter test` over
   `test/corpus`;
2. `tree-sitter parse` of every example, every spec script (apart from three
   that are wrong on purpose) and every dksh block of the documents, with no
   `ERROR` or `MISSING` node;
3. `tree-sitter query` for each file of `queries/`;
4. Neovim headless: the compiled parser registered with
   `vim.treesitter.language.add`, the file type found by the repo's
   `editors/vim`, every query parsed, and the standard capture names on the
   key tokens (keywords, strings, escapes, numbers, operators, functions,
   built-ins, types, parameters).

## Build and try

    cd editors/tree-sitter-dksh
    npm install                 # or use the tree-sitter CLI from your package manager
    tree-sitter generate        # writes src/parser.c, which is not committed
    tree-sitter test
    tree-sitter parse ../../examples/tetris/tetris.dksh

`src/parser.c` is about 1.7 MB and is **not committed**: every install flow
below regenerates it from `grammar.js` (which needs the `tree-sitter` CLI).
`tree-sitter.json` carries the grammar's metadata for CLI 0.25 and newer.

## Neovim: nvim-treesitter

The file type `dksh` comes from `editors/vim` (see [../vim/README.md](../vim/README.md)).

### `master` branch of nvim-treesitter

```lua
local parsers = require("nvim-treesitter.parsers").get_parser_configs()
parsers.dksh = {
  install_info = {
    url = "/path/to/dksh/editors/tree-sitter-dksh", -- a local path, or a git URL
    files = { "src/parser.c", "src/scanner.c" },
    requires_generate_from_grammar = true,          -- run `tree-sitter generate` first
  },
  filetype = "dksh",
}
```

Then `:TSInstall dksh`. Copy the queries once (nvim-treesitter looks for them
in the runtimepath):

    mkdir -p ~/.config/nvim/queries/dksh
    cp queries/*.scm ~/.config/nvim/queries/dksh/

and enable highlighting as usual (`highlight = { enable = true }`).

### `main` branch of nvim-treesitter

```lua
vim.api.nvim_create_autocmd("User", {
  pattern = "TSUpdate",
  callback = function()
    require("nvim-treesitter.parsers").dksh = {
      install_info = {
        url = "/path/to/dksh/editors/tree-sitter-dksh", -- a local path, or a git URL
        generate = true,                                -- run `tree-sitter generate`
        queries = "queries",                            -- install the queries too
      },
    }
  end,
})
vim.api.nvim_create_autocmd("FileType", {
  pattern = "dksh",
  callback = function() vim.treesitter.start() end,
})
```

Then `:TSInstall dksh`. The `main` branch is a rewrite that changes now and
then; the field names above are those of its `parsers.lua` at the time of
writing, so check them there if `:TSInstall` complains. (Written from its
documentation: only the grammar and the queries were run, in Neovim 0.11
with `vim.treesitter.language.add`, not an nvim-treesitter install.)

### No plugin at all

    cd editors/tree-sitter-dksh && tree-sitter generate && tree-sitter build -o dksh.so
    mkdir -p ~/.config/nvim/parser ~/.config/nvim/queries/dksh
    cp dksh.so ~/.config/nvim/parser/ && cp queries/*.scm ~/.config/nvim/queries/dksh/

then `:set filetype=dksh` and `:lua vim.treesitter.start()`. Neovim 0.11 ships
the tree-sitter runtime, so this needs nothing else.

## Keeping it current

The word lists in `queries/highlights.scm` (built-in functions, commands and
libraries) are generated: run `python3 gen.py` after the language changes.
`tests/toolsync.py` fails when they are stale, or when a keyword, operator or
stage of the language is missing from `grammar.js`.
