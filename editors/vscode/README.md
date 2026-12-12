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
npx @vscode/vsce package          # writes dksh-0.11.0.vsix
code --install-extension dksh-0.11.0.vsix     # or: codium, cursor, ...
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
  The extension turns VS Code's word based suggestions off for dksh files, so
  the menu holds what the server offers and not words of other open files; to
  have them back, set `"[dksh]": {"editor.wordBasedSuggestions": "matchingDocuments"}`.
- **Debugging** (`F5`, or **dksh: Debug This File**): `dksh --dap`, the Debug
  Adapter Protocol. Breakpoints in the gutter, with conditions and log messages
  (right click a breakpoint); function breakpoints; a stop at an error nothing
  catches ("Uncaught errors"); the call stack, variables that expand, hovers,
  watch expressions and the debug console; step over, in and out; pause; change
  a variable in the Variables view. The script's output appears in the debug
  console. A launch configuration is optional: with none, `F5` debugs the open
  file. See [Debugging from an editor](../../docs/shell.md#debugging-from-an-editor-dap)
  for the launch settings (`program`, `args`, `cwd`, `env`, `stopOnEntry`,
  `noDebug`) and the limits.
- **dksh: Run This File** (the play button): runs the file in a terminal, in
  the file's directory. (`Ctrl+F5`, run without debugging, is the editor's own
  and starts it through the debug adapter with `noDebug`.) Arguments come from `dksh.run.arguments`.
- **dksh: Check This File**: `dksh -n`, errors only, nothing runs.
- **dksh: New File From Template...**: a new unsaved file that starts from a template: script, command-line program (options and `--help`), text filter, data tool, full-screen app, class, struct, command with flags, binary file header, C library (`ffi`), module, or an output description. The same templates are snippets, so in an empty file type `script`, `cli`, `filter`, `data`, `tui`, `class`, `struct`, `command`, `header`, `ffi` or `module` (in a `.json` file `dksh-description`) and press Tab. VS Code has no file templates of its own, so a command and snippets are how an extension offers them. A new file is not executable until you `chmod +x` it.
- **dksh: Open a dksh Terminal**: an interactive dksh.
- **dksh: Restart the Language Server**, after you install a new dksh.

## A launch configuration

`.vscode/launch.json`, if you want arguments or a directory:

```json
{
  "version": "0.2.0",
  "configurations": [
    {
      "type": "dksh",
      "request": "launch",
      "name": "Debug deploy.dksh",
      "program": "${workspaceFolder}/deploy.dksh",
      "args": ["--days", "3"],
      "cwd": "${workspaceFolder}",
      "stopOnEntry": false
    }
  ]
}
```

## Settings

| Setting | Default | |
|---|---|---|
| `dksh.path` | `dksh` | the program: a name on `PATH` or a full path |
| `dksh.server.enabled` | `true` | run `dksh --lsp` |
| `dksh.server.trace` | `off` | `messages` or `verbose` logs the protocol in the "dksh" output |
| `dksh.run.arguments` | `[]` | arguments for the script when run |
| `dksh.run.saveFirst` | `true` | save before run or check |

Formatting uses the server (`Shift+Alt+F`); `dksh` is set as the default
formatter for dksh files, with a tab per level (the server formats with tabs or spaces as your `editor.insertSpaces` says).

## When it does not start

Open View, Output, "dksh". "cannot start" means `dksh` was not found: install it
or set `dksh.path`. Run `dksh --lsp` in a terminal to see that it starts (it
waits for input; press Ctrl+D).
