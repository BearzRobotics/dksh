# dksh for VS Code and its open source clones

Highlighting, the language server and run commands for
[dksh](https://github.com/BearzRobotics/dksh) scripts (`*.dksh`, or a `#!` line
that names dksh).

Nothing here is specific to Microsoft's build: the extension uses only the common
extension API, the grammar is a plain TextMate grammar, and the server is
`dksh --lsp` on standard input and output. It works in VS Code, VSCodium, Cursor,
Eclipse Theia / Code-OSS builds, and any other editor that loads `.vsix` files.
(Editors with their own plugin systems use [the other files in `editors/`](../README.md)
and the same `dksh --lsp`.)

## Install

You need `dksh` on your `PATH` (or set `dksh.path`). Build the extension and
install the file it makes:

```sh
cd editors/vscode
npm install
npx @vscode/vsce package          # writes dksh-0.7.0.vsix
code --install-extension dksh-0.7.0.vsix     # or: codium, cursor, ...
```

Or in the editor: Extensions, `...`, "Install from VSIX...".

To try it without installing, open `editors/vscode` in the editor and press F5
(an Extension Development Host starts with it loaded).

## What you get

- Highlighting: keywords, commands, library names, stages, strings with
  interpolation, numbers. The word lists are generated from the compiler
  (`python3 gen.py`) and checked by `tests/toolsync.py`.
- The language server: errors with their `E0000` codes and `help:` lines,
  completion, hover, signature help, go to definition, symbols, quick fixes and
  formatting (see [what the server does](../README.md#what-the-server-does)).
- **dksh: Run This File** (`Ctrl+F5`, or the play button): runs the file in a
  terminal, in the file's directory. Arguments come from `dksh.run.arguments`.
- **dksh: Check This File**: `dksh -n`, errors only, nothing runs.
- **dksh: Open a dksh Terminal**: an interactive dksh.
- **dksh: Restart the Language Server**, after you install a new dksh.

## Settings

| Setting | Default | |
|---|---|---|
| `dksh.path` | `dksh` | the program: a name on `PATH` or a full path |
| `dksh.server.enabled` | `true` | run `dksh --lsp` |
| `dksh.server.trace` | `off` | `messages` or `verbose` logs the protocol in the "dksh" output |
| `dksh.run.arguments` | `[]` | arguments for the script when run |
| `dksh.run.saveFirst` | `true` | save before run or check |

Formatting uses the server (`Shift+Alt+F`); `dksh` is set as the default
formatter for dksh files, with four-space indent.

## When it does not start

Open View, Output, "dksh". "cannot start" means `dksh` was not found: install it
or set `dksh.path`. Run `dksh --lsp` in a terminal to see that it starts (it
waits for input; press Ctrl+D).
