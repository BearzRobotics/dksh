# Editor support

`dksh --lsp` is a language server (Language Server Protocol, on standard input
and output), built into the shell. For Vim and Neovim there are
[syntax, indent and filetype files](vim/README.md); for Neovim's tree-sitter
(and Helix and others) a [tree-sitter grammar with queries](tree-sitter-dksh/README.md);
for Microsoft Edit, which has no such client, [syntax highlighting](msedit/README.md).

## What the server does

| Feature | Notes |
|---|---|
| Errors and warnings | those of `dksh -n`, with their error codes and `help:` lines |
| Completion | your names, keywords, builtins; group members after `.`; stages after `\|>` |
| Hover and signature help | from the same text as `help` |
| Go to definition | names declared in the same file |
| Document symbols | top-level declarations, with class and enum members |
| Quick fixes | `textDocument/codeAction`: `$?` to `status`, `filter(` to `where(`, `contains(a, b)` to `b in a`, `substr(s, 2, 3)` to `s[2..5]`, where the rewrite is certain |
| Formatting | `textDocument/formatting`: the same as `dksh fmt` (see [the style](../docs/style.md)); a document with a syntax error gets no edit. Range formatting is not offered |

It reads the text the editor sends and nothing else: nothing in a document is
run, and imported files are not opened.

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
indent = { tab-width = 4, unit = "    " }
language-servers = ["dksh"]
```

## VS Code and others

Any client that can start a server on standard input and output works: the
command is `dksh --lsp`, the language id `dksh`, the files `*.dksh`.

VS Code needs an extension to start one. A small one is two files in a folder
under `~/.vscode/extensions/`, followed by `npm install vscode-languageclient`
there. `package.json`:

```json
{
  "name": "dksh", "publisher": "local", "version": "0.0.1",
  "engines": { "vscode": "^1.82.0" },
  "main": "./extension.js",
  "contributes": { "languages": [ { "id": "dksh", "extensions": [".dksh"], "firstLine": "^#!.*dksh" } ] },
  "activationEvents": ["onLanguage:dksh"]
}
```

`extension.js`:

```js
const { LanguageClient } = require("vscode-languageclient/node");
let client;
exports.activate = () => {
  client = new LanguageClient("dksh", "dksh",
    { command: "dksh", args: ["--lsp"] },
    { documentSelector: [{ language: "dksh" }] });
  return client.start();
};
exports.deactivate = () => client?.stop();
```

The server is tested by `tests/lsp.py`. These editor settings have not been
tried in the editors themselves.
