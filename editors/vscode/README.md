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

You need `dksh` on your `PATH` (or set `dksh.path`). Each release has the
extension as `dksh-VERSION.vsix`
([releases](https://github.com/BearzRobotics/dksh/releases)): download it and
give it to the `--install-extension` command below. Or build it from the
checkout and install the file it makes:

```sh
cd editors/vscode
npm install                       # also installs the test tools; package-lock.json pins them
npx @vscode/vsce package          # writes dksh-0.16.0.vsix (the version in package.json)
code --install-extension dksh-0.16.0.vsix     # or: codium, cursor, ...
```

Or in the editor: Extensions, `...`, "Install from VSIX...".

To try it without installing, open `editors/vscode` in the editor and press F5
(an Extension Development Host starts with it loaded).

## What you get

- Highlighting: keywords, commands, library names, `|>` stages, strings with
  `${ }` and `$( )` (nested braces and parentheses are followed), numbers,
  redirections (`2>&1`, `&>`, `<<<`), names in `fn`, `class`, `struct`, `enum`
  and `extends` declarations, method calls after a dot, `self` and `super`, and
  the types `string`, `int`, `float` and `bool`. The word lists are generated from
  the compiler (`python3 gen.py`) and checked by `tests/toolsync.py`;
  `tests/vscode_grammar.py` checks the scopes of sample lines.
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
  `noDebug`, `followChildren`) and the limits.
- **dksh: Run This File** (the play button): runs the file in a terminal, in
  the file's directory. (`Ctrl+F5`, run without debugging, is the editor's own
  and starts it through the debug adapter with `noDebug`.) Arguments come from `dksh.run.arguments`.
- **dksh: Check This File**: `dksh -n`, errors only, nothing runs.
- **dksh: New File From Template...**: a new unsaved file that starts from a template: script, command-line program (options and `--help`), text filter, data tool, full-screen app, class, struct, command with flags, binary file header, C library (`ffi`), module, or an output description. The same templates are snippets, so in an empty file type `script`, `cli`, `filter`, `data`, `tui`, `class`, `struct`, `command`, `header`, `ffi` or `module` (in a `.json` file `dksh-description`) and press Tab. VS Code has no file templates of its own, so a command and snippets are how an extension offers them. A new file is not executable until you `chmod +x` it.
- **dksh: Open a dksh Terminal**: an interactive dksh.
- **dksh: Restart the Language Server**, after you install a new dksh.

## Commands

| Command | What it does |
|---|---|
| `dksh: Run This File` | runs `dksh FILE ARGS` in a terminal named "dksh", in the file's folder; the arguments are `dksh.run.arguments`. The file must be saved (it is saved first unless `dksh.run.saveFirst` is off) |
| `dksh: Check This File (dksh -n)` | `dksh -n FILE` in the same terminal: errors only |
| `dksh: Debug This File` | starts a debug session on the file with `dksh.run.arguments` as its arguments and the file's folder as its `cwd` |
| `dksh: Open a dksh Terminal` | an interactive dksh as a terminal |
| `dksh: Restart the Language Server` | stops and starts `dksh --lsp` again (after installing a new dksh) |
| `dksh: New File From Template...` | see above |

Run and Debug are in the run menu of the editor title bar for dksh files.

## Snippets

Type a prefix in an empty `.dksh` file and press Tab: `script` (also `shebang`,
`dksh`), `cli` (`program`, `main`), `filter` (`stdin`, `lines`), `data`
(`report`, `table`), `class`, `struct`, `command` (`flags`), `header`
(`binary`), `ffi` (`clib`), `module` (`lib`), `tui` (`app`, `screen`). In a
`.json` file, `dksh-description` (`description`) gives an output description
for `dksh-descriptions(5)`.

## Language server: what works and what does not

Works: errors and warnings (those of `dksh -n`, with their codes and `help:`
lines), completion, hover, signature help, go to definition (also through
`import`), find references and highlights of a name, document symbols
(Outline, breadcrumbs), quick fixes, and whole-document formatting.
The full list and the details are in [editors/README.md](../README.md#what-the-server-does).

Known limits:

- No rename, no workspace symbols (Ctrl+T), no semantic tokens (colors come from
  the grammar alone), no folding ranges (VS Code folds by indentation and the
  brackets in `language-configuration.json`), no range formatting.
- A file with syntax errors shows up to 20 of them, one for each statement it could not read; the other features keep working on the rest of the file.
- Files over 4 MiB are not checked.
- Imported files are followed one level for definition and hover.

## Debugging

`F5`, or **dksh: Debug This File**, starts `dksh --dap`.

- With no `launch.json`, `F5` debugs the file in the editor, **in that file's
  folder** (`cwd` is `${fileDirname}`). An explicit `cwd` in `launch.json`
  always wins; a launch configuration without `cwd` runs where VS Code starts
  the adapter (normally the workspace folder).
- `Ctrl+F5` (run without debugging) sets `noDebug`: breakpoints are ignored.

Launch options (`.vscode/launch.json`):

| Option | Default | Meaning |
|---|---|---|
| `program` | `${file}` (required) | the script to run |
| `args` | `[]` | its arguments (the script's `args`) |
| `cwd` | `${workspaceFolder}` in the generated configuration | the directory to run in |
| `env` | `{}` | variables added to the script's environment |
| `stopOnEntry` | `false` | stop before the first statement |
| `noDebug` | `false` | run without the debugger |
| `followChildren` | `true` | a session of its own for a `$( )`, pipeline step, `subshell` or `&` job that reaches a breakpoint or a step |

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
      "env": {"LEVEL": "debug"},
      "stopOnEntry": true
    }
  ]
}
```

The `attach` configurations that appear in a session list ("dksh child 4711")
are opened by dksh itself for child processes; do not write them by hand.

Limits of the debugger:

- The script's standard input is empty in a debug session: a script that reads
  stdin gets end of file. Run it with **dksh: Run This File** (a terminal) to
  type input.
- No hit-count breakpoints (conditions and log messages work).
- A breakpoint is shown as set at once and corrected by an event when the file
  is read: a line with no code moves to the next line that has some, and a
  breakpoint in an imported file is confirmed only when that file is loaded.
- One thread per session; it starts a script and cannot attach to a running one.
- `sleep 100` or another program the script waits for is not interrupted by
  pause; the stop comes when it returns.

The details are in [Debugging from an editor](../../docs/shell.md#debugging-from-an-editor-dap).

## Settings

| Setting | Default | |
|---|---|---|
| `dksh.path` | `dksh` | the program: a name on `PATH` or a full path; used for the server, run, check, debug and the terminal. Changing it restarts the server. Example: `"dksh.path": "/opt/dksh/bin/dksh"` |
| `dksh.server.enabled` | `true` | run `dksh --lsp`; with `false` only highlighting, snippets and run/debug work |
| `dksh.trace.server` | `off` | `off`, `messages` or `verbose`: logs the protocol between the editor and the server in the "dksh" output channel (the standard setting of the language client; it applies at once) |
| `dksh.run.arguments` | `[]` | arguments for the script when run or debugged from the commands. Example: `"dksh.run.arguments": ["--days", "3"]` |
| `dksh.run.saveFirst` | `true` | save before run, check or debug |

Formatting uses the server (`Shift+Alt+F`); `dksh` is set as the default
formatter for dksh files, with a tab per level (the server formats with tabs or
spaces as your `editor.insertSpaces` says).

## When it does not start

- "dksh: cannot start ... Install dksh or set dksh.path": the program was not
  found. Run `which dksh` in a terminal, or set `dksh.path` to the full path
  (the editor may have a different `PATH` than your shell, for example when it is
  started from a desktop menu).
- Logs: View, Output, choose "dksh". Set `dksh.trace.server` to `verbose` to see
  every request. Run `dksh --lsp` in a terminal to see that it starts (it waits
  for input; press Ctrl+D).
- Highlighting works without the server; if colors are missing, check that the
  language mode in the status bar says "dksh" (a file with no `.dksh` suffix
  needs a `#!` line that names dksh).
- To report a problem: open an issue at
  <https://github.com/BearzRobotics/dksh/issues> with the dksh version
  (`dksh --version`), the extension version, the "dksh" output with
  `dksh.trace.server` set to `verbose`, and a small file that shows it.

## Building and releasing the extension

`npm install` (the lock file `package-lock.json` is committed, so the same
versions are installed every time), `python3 gen.py` after the compiler's word
lists change, `node --check extension.js`, and `npx @vscode/vsce package`.
`.vscodeignore` keeps the dev files out of the `.vsix`. The version in
`package.json` is the dksh release's `.version` in `build.zig.zon`
(`tests/toolsync.py` fails when they differ). How to bump it, and the rule for
alphas, is in [Packaging dksh](../../docs/PACKAGING.md#the-vs-code-extension-at-a-release).
