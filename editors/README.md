# Editor support

`dksh --lsp` is a language server (Language Server Protocol, on standard input
and output), built into the shell. For Vim and Neovim there are
[syntax, indent and filetype files](vim/README.md); for VS Code and its open source
clones (VSCodium, Cursor, Theia) [an extension](vscode/README.md); for Neovim's tree-sitter
(and Helix and others) a [tree-sitter grammar with queries](tree-sitter-dksh/README.md);
for Microsoft Edit, which has no such client, [syntax highlighting](msedit/README.md).

## Debugging from an editor

`dksh --dap` is a debugger for editors that speak the Debug Adapter Protocol: it
shows breakpoints in the gutter (with conditions and log messages), the calls
and the variables, a watch list and step buttons, and stops at an error nothing
catches. The VS Code extension registers it; for Neovim and Helix the settings
are below. The details, the launch settings and the limits are in
[Debugging from an editor](../docs/shell.md#debugging-from-an-editor-dap).

Neovim, with [nvim-dap](https://github.com/mfussenegger/nvim-dap), in `init.lua`:

```lua
local dap = require("dap")
dap.adapters.dksh = { type = "executable", command = "dksh", args = { "--dap" } }
dap.configurations.dksh = { {
  type = "dksh", request = "launch", name = "Debug this file",
  program = "${file}", cwd = "${workspaceFolder}",
} }
```

Helix: add the debugger to the `dksh` language of the [Helix](#helix) settings below.

## What the server does

| Feature | Notes |
|---|---|
| Errors and warnings | those of `dksh -n`, with their error codes and `help:` lines |
| Completion | your names, keywords, builtins; group members after `.`; stages after `\|>`; programs on `PATH` where a command starts; files and directories after a `/` or `~/`; `env.` names; the fields of a date and the methods of a regex after `.`. None inside a comment or a plain string, but inside `${ }` |
| Hover and signature help | from the same text as `help` |
| Go to definition | names declared in the same file |
| Document symbols | top-level declarations, with class and enum members |
| Quick fixes | `textDocument/codeAction`: `$?` to `status`, `filter(` to `where(`, `contains(a, b)` to `b in a`, `substr(s, 2, 3)` to `s[2..5]`, where the rewrite is certain |
| Formatting | `textDocument/formatting`: the same as `dksh fmt` (see [the style](../docs/style.md)), with a tab per level, or `tabSize` spaces when the editor asks for `insertSpaces`; a document with a syntax error gets no edit. Range formatting is not offered |

It reads the text the editor sends: nothing in a document is run, and imported
files are not opened. Completion also lists the directories of `PATH` and the
directory you are completing a path in; it reads names and never opens a file.

Limits:

- A file with a syntax error shows that one error. The other features still
  work as far as the rest of the file can be read.
- Definitions, hover and completion do not follow `import`.
- Files over 512 KiB are not checked.

## Neovim (0.11 or later)

For highlighting, indentation and `*.dksh` detection, install the
[Vim files](vim/README.md) first. Then, for the server, in `init.lua`:

```lua
vim.filetype.add({ extension = { dksh = "dksh" } })
vim.lsp.config("dksh", { cmd = { "dksh", "--lsp" }, filetypes = { "dksh" } })
vim.lsp.enable("dksh")
```

For scripts without `.dksh`, also add a pattern that reads the `#!` line:

```lua
vim.filetype.add({ pattern = { [".*"] = { function(_, buf)
  local first = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ""
  if first:match("^#!.*dksh") then return "dksh" end
end, { priority = -math.huge } } } })
```

## Helix

In `~/.config/helix/languages.toml`:

```toml
[language-server.dksh]
command = "dksh"
args = ["--lsp"]

[[language]]
name = "dksh"
scope = "source.dksh"
file-types = ["dksh"]
shebangs = ["dksh"]
comment-token = "#"
indent = { tab-width = 4, unit = "\t" }
language-servers = ["dksh"]

[language.debugger]
name = "dksh"
transport = "stdio"
command = "dksh"
args = ["--dap"]

[[language.debugger.templates]]
name = "launch"
request = "launch"
completion = [ { name = "script", completion = "filename" } ]
args = { program = "{0}" }
```

## VS Code, VSCodium and others

The [extension in `vscode/`](vscode/README.md) gives highlighting, starts the
server and adds "Run This File". It uses only the common extension API and a
plain TextMate grammar, so it loads in VS Code, VSCodium, Cursor and Theia alike.

Any other client that can start a server on standard input and output works too:
the command is `dksh --lsp`, the language id `dksh`, the files `*.dksh`.

The server is tested by `tests/lsp.py` and the debugger by `tests/dap.py`. The extension was packaged and installed
in VS Code, and its grammar checked with `vscode-textmate`; the Neovim and Helix
settings have not been tried in those editors.
