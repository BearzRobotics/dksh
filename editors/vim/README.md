# dksh for Vim and Neovim

Runtime files for the dksh language: syntax highlighting, indentation, filetype
detection and a few settings. They are plain Vim script and work in Vim 8 and 9
and, as far as the script goes, in Neovim.

| File | What it does |
|---|---|
| `ftdetect/dksh.vim` | `*.dksh` files, and any file whose first line names dksh (`#!/usr/bin/dksh`, `#!/usr/bin/env dksh`, `#!/usr/bin/env -S dksh ...`) |
| `syntax/dksh.vim` | highlighting, see below |
| `indent/dksh.vim` | indents after `{`, `(`, `[` and a trailing `\`, dedents a line that starts with a closer |
| `ftplugin/dksh.vim` | `#` comments (`gcc` plugins and `gq` use them), `gf` on `import "./name"` opens `name.dksh`, tabs (four columns wide) |

`zig build` installs them to `PREFIX/share/vim/vimfiles/`.

## Install

**Vim 8 or 9, one user.** From a checkout of dksh:

    mkdir -p ~/.vim/pack/dksh/start
    cp -r editors/vim ~/.vim/pack/dksh/start/dksh

**Neovim, one user:**

    mkdir -p ~/.local/share/nvim/site/pack/dksh/start
    cp -r editors/vim ~/.local/share/nvim/site/pack/dksh/start/dksh

**Every user (a package or `zig build`).** Vim reads `/usr/share/vim/vimfiles` and
`/usr/local/share/vim/vimfiles`. Neovim may not; add the directory yourself in
`init.lua`:

    vim.opt.runtimepath:append("/usr/share/vim/vimfiles")

or in `init.vim`:

    set runtimepath+=/usr/share/vim/vimfiles

**vim-plug** (the files are in a sub-folder of the repository):

    Plug 'BearzRobotics/dksh', { 'rtp': 'editors/vim' }

**lazy.nvim:**

    { "BearzRobotics/dksh", lazy = false,
      init = function(plugin) vim.opt.rtp:append(plugin.dir .. "/editors/vim") end }

## What is highlighted

dksh has a command mode and an expression mode, and which one applies depends on
how a statement starts. Vim cannot parse that, so the syntax file is a lexer that
guesses from the text of a line. It is exact for everything that has a fixed
spelling and approximate for command words.

| Group | What | Linked to |
|---|---|---|
| `dkshStorage`, `dkshConditional`, `dkshRepeat`, `dkshFlow`, `dkshException`, `dkshDeclaration`, `dkshInclude` | keywords: `var const pub`, `if else switch orelse`, `while for in`, `return break continue yield defer`, `try catch finally`, `fn class enum extends subshell test`, `import as` | `StorageClass`, `Conditional`, `Repeat`, `Statement`, `Exception`, `Keyword`, `Include` |
| `dkshBoolean`, `dkshNull`, `dkshNumber`, `dkshFloat` | `true false`, `null`, `42 0x1f 0o17 0b101 1_000`, `3.5 1e-3` | `Boolean`, `Constant`, `Number`, `Float` |
| `dkshString`, `dkshEscape` | `"..."`, `'...'`, `"""..."""` and the escapes in them | `String`, `SpecialChar` |
| `dkshInterpDelim`, `dkshVariable`, `dkshSpread` | `${ }`, `$( )`, `@( )`, `$name`, `@name` (the code inside is highlighted too) | `Special`, `Identifier` |
| `dkshComment`, `dkshShebang`, `dkshTodo` | `# ...` (only at the start of a word: `a#b` is not a comment), `#!...` on line 1 | `Comment`, `PreProc`, `Todo` |
| `dkshFuncDef`, `dkshTypeDef`, `dkshLabel` | the name after `fn`, after `class`, `enum` and `extends`, and `outer:` before a loop | `Function`, `Type`, `Label` |
| `dkshBuiltin`, `dkshField`, `dkshMethod`, `dkshSpecialVar` | built-in functions (`print(`), library functions (`path.base`, `json.parse`, `term.size`), date fields (`t.year`), regex methods (`r.test(`), `env` | `Function`, `Identifier` |
| `dkshCall` | any other name followed at once by `(` | `Function` |
| `dkshStage`, `dkshStageUser` | the name after `\|>`: known stages, and any other | `Special`, `Function` |
| `dkshCommand`, `dkshBuiltinCmd`, `dkshOption` | a word where a command starts (not before `=`, `(` or `:`), built-in commands such as `cd`, `-l` and `--color` | `Identifier`, `Statement`, `PreProc` |
| `dkshOperator`, `dkshRedirect`, `dkshJob`, `dkshTilde`, `dkshContinue` | `\|> \|\| && == =~ => ...`, `2>&1 &>`, `%1`, `~`, a trailing `\` | `Operator`, `Special` |

To change a color, link the group in your `vimrc`:

    highlight link dkshStage Type

Where a word could be a command or a variable (a name alone at the start of a
line that is neither assigned, called nor followed by a colon), the syntax file
calls it a command, as dksh does. A map key followed by `:` is not one.

The word lists (keywords, built-in commands and functions, library groups, stages)
are checked against `src/helpdata.zig` and `src/parser.zig` by `tests/vim.py`, so
a new built-in that nobody added here fails the test.

## Markdown

To highlight ```` ```dksh ```` blocks in Markdown files:

    let g:markdown_fenced_languages = ['dksh']

(In Neovim with Tree-sitter, Markdown code blocks use the Tree-sitter grammar for
the language, so this does not apply; there is no Tree-sitter grammar for dksh.)

## The language server

`dksh --lsp` reports errors as you type, completes names, shows hover text and
signature help and goes to definitions. See [../README.md](../README.md) for what
it does and does not do. The command is `dksh --lsp`, on standard input and
output, and the language id is `dksh`.

**Neovim 0.11 or later:**

    vim.lsp.config("dksh", { cmd = { "dksh", "--lsp" }, filetypes = { "dksh" } })
    vim.lsp.enable("dksh")

**Neovim before 0.11:**

    vim.api.nvim_create_autocmd("FileType", {
      pattern = "dksh",
      callback = function(args)
        vim.lsp.start({
          name = "dksh",
          cmd = { "dksh", "--lsp" },
          root_dir = vim.fs.dirname(vim.api.nvim_buf_get_name(args.buf)),
        })
      end,
    })

**nvim-lspconfig:**

    require("lspconfig.configs").dksh = {
      default_config = {
        cmd = { "dksh", "--lsp" },
        filetypes = { "dksh" },
        root_dir = function(fname) return vim.fs.dirname(fname) end,
      },
    }
    require("lspconfig").dksh.setup({})

**Vim with vim-lsp:**

    if executable('dksh')
      autocmd User lsp_setup call lsp#register_server({
            \ 'name': 'dksh',
            \ 'cmd': {server_info -> ['dksh', '--lsp']},
            \ 'allowlist': ['dksh'],
            \ })
    endif

**Vim with yegappan/lsp:**

    call LspAddServer([#{name: 'dksh', filetype: ['dksh'], path: 'dksh', args: ['--lsp']}])

**coc.nvim** (`:CocConfig`):

    { "languageserver": { "dksh": { "command": "dksh", "args": ["--lsp"], "filetypes": ["dksh"] } } }

## If it does not work

No colors in a `.dksh` file.
: Run `:set filetype?`. It should say `filetype=dksh`. If it says nothing, the files are not on the runtime path: `:set runtimepath?` must list the directory you copied them to (see Install), and `syntax on` and `filetype plugin indent on` must be in your `vimrc` (Neovim has them by default). Run `:set filetype=dksh` to try by hand.

A script without the `.dksh` ending is not recognised.
: Detection looks at the first line. Start it with `#!/usr/bin/env dksh` or `#!/usr/bin/dksh`.

`gg=G` re-indents with tabs and I want spaces.
: The files use tabs, like `dksh fmt`. Run `dksh fmt --indent=4 FILE` for spaces, or set `expandtab` and `shiftwidth=4` in your own `ftplugin/dksh.vim`.

The language server does not start.
: Check that `dksh` is on the editor's `PATH` and that `dksh --version` works in the same shell. In Neovim, `:checkhealth vim.lsp` and `:LspLog` show the reason.

## Tests

`python3 tests/vim.py` runs Vim without a user configuration (`vim -u NONE -es`)
over every example, golden-test script and `dksh` code block in the guides, and
checks that the right token gets the right group, that no region stays open and
that `gg=G` leaves the examples as they are. Without `vim` or `nvim` the word-list
checks still run and the others are skipped. It was written and run with Vim 9.1;
the Neovim instructions above have not been tried in Neovim.
