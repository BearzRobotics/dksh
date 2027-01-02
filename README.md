# dksh

A classic interactive Unix shell (pipelines, redirection, job control, tab
completion) with a scripting language that reads like C instead of `sh`:
declared variables, real types, braces, functions with named parameters,
classes, linear-time regular expressions, and errors that stop the script
instead of being silently ignored.

```
#!/usr/bin/dksh

fn backup(src, dest = "/mnt/backup") {
    if (!isDir(src)) { error("not a directory: ${src}") }
    mkdir -p $dest
    tar -czf "${dest}/${path.base(src)}.tar.gz" $src
}

for (d in @(ls -d /etc /home/*)) { backup(d) }
```

It is one static binary written in pure Zig with **no libc and no
runtime dependencies**, so it keeps working on a rescue system even when `/usr/lib`
is damaged. Built and tested on Linux (x86_64 and aarch64, glibc and musl), FreeBSD, NetBSD, OpenBSD and macOS (`docs/PORTING.md`). The no-libc, static form is the Linux binary; the other systems link their own C library.

**Status:** early (0.x). All milestones in [SPEC.md](SPEC.md) are implemented, but
it has had very little real-world use. Do not make it the login shell of a
machine you cannot recover. See [CHANGELOG.md](CHANGELOG.md) and
[docs/ROADMAP.md](docs/ROADMAP.md), which lists known problems.

## Try it in one minute

After the build in the next section, run the dksh you just made (use `dksh` if you installed it):

```
$ zig-out/usr/bin/dksh -c 'var n = 3; print("n times two is ${n * 2}\n")'
n times two is 6
$ zig-out/usr/bin/dksh examples/hello.dksh Ada
Hello, Ada!
called with 1 argument
$ zig-out/usr/bin/dksh                    # the interactive shell; leave with exit or Ctrl-D
```

Where to read next:

| You are | Start with |
|---|---|
| going to use it as a shell | [docs/shell.md](docs/shell.md), the "Start here" section |
| going to write scripts | [examples/README.md](examples/README.md), then [docs/language.md](docs/language.md) |
| wondering why it is different | [docs/philosophy.md](docs/philosophy.md) |
| coming from bash, zsh or fish | "Coming from" in [docs/shell.md](docs/shell.md) |

## Install

Needs Zig 0.17.1. The five Zig libraries it uses,
[regex-zig](https://github.com/BearzRobotics/regex-zig),
[toml-zig](https://github.com/BearzRobotics/toml-zig),
[yaml-zig](https://github.com/BearzRobotics/yaml-zig),
[xml-zig](https://github.com/BearzRobotics/xml-zig) and
[kitty-zig](https://github.com/BearzRobotics/kitty-zig), are fetched by the
first build and linked statically.

```
zig build -Doptimize=ReleaseSafe                 # zig-out/usr/bin/dksh (about 14 MB, static)
sudo install -m 755 zig-out/usr/bin/dksh /usr/bin/dksh
sudo install -m 644 zig-out/usr/share/man/man1/dksh.1 /usr/share/man/man1/dksh.1
```

`zig build` also installs the manual pages, each in two forms: roff for
`man`, and the same text as Markdown (`NAME.SECTION.md`) for `dkman`. They are
`dksh(1)`, `dksh-language(7)` (the language reference), `dksh-scripting(7)`
(writing real programs), `dksh-config(5)`, `dksh-terminal(7)`, `dksh-reference(7)` (every
builtin and function, as `help` shows them) and
`dksh-descriptions(5)`, all under `zig-out/usr/share/man/`. A system whose man
program is `dkman` needs only the `.md` files; see `docs/PACKAGING.md`. The guides (the
language, the shell, advanced scripting, the style, the UI toolkit, the grammar,
this README and the changelog) under `zig-out/usr/share/doc/dksh/`. The system startup
files (the defaults) go to `zig-out/etc/dksh/`, including the `dkshrc.d/`
directory; copy that `etc/` tree to `/etc`. Drop your own `*.dksh` files into
`/etc/dksh/dkshrc.d/` to extend them.

Other targets: `-Dtarget=aarch64-linux-none` (cross-compiled and checked as a
static ELF, but not yet run on ARM hardware).

### As a login shell

```
echo /usr/bin/dksh | sudo tee -a /etc/shells
sudo cp -r zig-out/etc/dksh /etc/
sudo cp -r zig-out/etc/skel/. /etc/skel/   # starter files for new users
sudo useradd -m -s /usr/bin/dksh dkshtest && sudo su - dkshtest    # try it on a throwaway user first
chsh -s /usr/bin/dksh                                              # only then
```

See "Using dksh as your login shell" in [docs/shell.md](docs/shell.md#using-dksh-as-your-login-shell)
for what runs when, and the one real catch: tools that send POSIX shell syntax
to `$SHELL -c`.

### As a Zig dependency

```
zig fetch --save https://github.com/BearzRobotics/dksh/releases/download/v0.16.0-alpha.13/dksh-0.16.0-alpha.13.tar.gz
```

```zig
// build.zig
const dksh = b.dependency("dksh", .{ .target = target, .optimize = optimize });
b.installArtifact(dksh.artifact("dksh"));
```

## Features

- Pipelines, redirection, globbing, job control, `&&` / `||`, command substitution.
- A C-like language: `var`/`const`, real types, `if`/`while`/`for`, functions and
  closures, classes with single inheritance, `struct` values with typed fields,
  functions used as commands with `--flags`, modules, `try`/`catch`/`finally`,
  `trap`, `subshell`, JSON, `${value:.2f}`, and calls into C libraries (`ffi`).
- Structured pipelines: `ls |> where(.size > 1024) |> sortBy(.name)`, CSV, JSON,
  TOML, YAML, XML and Ziggy, and records handed to commands
  (`find . -name '*.o' |> rm`). A program such
  as `ls` gives records only when a description file for it is installed
  (`structured/ls.json`; see the guide); otherwise it gives lines.
- Linear-time regular expressions with Unicode support (no backreferences or lookaround).
- A line editor with history, Ctrl-R, completion (including your own
  `complete_<cmd>` functions), history suggestions and syntax colors.
- Bash-style `PS1`/`PS2` prompts, plus `prompt()`, `precmd()` and `preexec()`.
- Errors that stop the script and point at the file, line and column, with
  `--explain` for common mistakes.
- A debugger (`--debug`) with conditions, watches, trace points and displays,
  a JSON mode and `--ex` commands for programs, crash dumps
  (`--dump-on-error`, `--postmortem`), a Debug Adapter Protocol server for
  editors (`--dap`) and flowcharts of a script (`--flowchart`).
- `-x` tracing (also as JSON lines with timings), `--coverage`, `--profile`, `-n` checking, `--tree` to draw the syntax tree.
- Full screens, widgets and Kitty graphics from scripts (`term`, `ui`),
  following terminfo, with a text level for plain terminals.
- Built-in `help` for every function and language feature, and `test` blocks
  run by `dksh --test`.
- `dksh config` (`list`, `get`, `set`, `reset`, `tui`) changes the settings of the prompt; a new user is told so once.
- Programs with a description show boxed tables at the prompt, and records after `|>`.
- Bash habits get a `help:` line with the dksh way to write them.
- Scripts whose `#!` line names another interpreter (bash, sh, python) run under it.
- A formatter (`dksh fmt script.dksh`: layout only, your commands, strings and
  comments stay as written; a tab per level, or `--indent=N` for spaces; `--check` for CI, `--diff`; in Vim, `setlocal
  formatprg=dksh\ fmt\ -`), described in [docs/style.md](docs/style.md).
- A built-in language server (`dksh --lsp`), Vim and Neovim syntax, indent and
  filetype files, a tree-sitter grammar for Neovim, an extension for VS Code and its
  open source clones, a Debug Adapter Protocol server, and highlighting for
  Microsoft Edit; see [editors](editors/README.md).
- An MCP server, written in dksh, that gives a language model a `dksh` tool; see [tools/mcp](tools/mcp/README.md).

## Test

```
zig build test                 # unit tests (parser, regex, glob, time, GC)
zig build spec                 # golden tests, help examples, documents, hints, flowcharts, language server, formatter
zig build cli                  # command-line option tests
python3 tests/interactive/run.py zig-out/usr/bin/dksh       # line editor and job control through a pty
python3 tests/interactive/config.py zig-out/usr/bin/dksh       # dksh config, its menu and the welcome
python3 tests/interactive/debugger.py zig-out/usr/bin/dksh  # the debugger
python3 tests/debug_batch.py zig-out/usr/bin/dksh           # the debugger without a terminal (also run by zig build spec)
python3 tests/dap.py zig-out/usr/bin/dksh                   # the Debug Adapter Protocol server
python3 tests/tracing.py zig-out/usr/bin/dksh               # --trace, --coverage, --profile
python3 tests/ziggy.py zig-out/usr/bin/dksh                 # Ziggy: parser, writer, stages, fuzz
python3 tests/interactive/terminal.py zig-out/usr/bin/dksh  # term, ui, help screen, history search
python3 tests/fuzz_parser.py zig-out/usr/bin/dksh 2000   # parser fuzzing
python3 tests/lsp.py zig-out/usr/bin/dksh --fuzz 500       # language server fuzzing
python3 tests/vim.py                                    # the Vim syntax file, against the language (needs vim or nvim)
python3 tests/toolsync.py zig-out/usr/bin/dksh              # fmt, docs, Vim, Edit, tree-sitter and the language server against the compiler's lists
python3 tests/treesitter.py                             # the tree-sitter grammar, generated and run in Neovim (needs tree-sitter and nvim)
DKSH_GC_STRESS=3 tests/run_spec.sh zig-out/usr/bin/dksh   # golden tests with a GC every 3 allocations
```

## Use

```
dksh                       interactive shell
dksh script.dksh a b       run a script (args is ["a", "b"])
dksh -c 'source'           run a string
dksh -n script.dksh        parse and check only
dksh -x script.dksh        trace each command, expanded, to stderr
dksh --trace=json script.dksh   the same as JSON lines, with timings and function calls
dksh --coverage script.dksh     which lines ran
dksh --profile script.dksh      time per function and program
dksh --tree script.dksh    draw the syntax tree as ASCII art
dksh --help                all options
```

Documentation: start at [docs/README.md](docs/README.md); [docs/philosophy.md](docs/philosophy.md) says what dksh is for and what it refuses to do. The
[shell guide](docs/shell.md) is for using dksh, the
[language reference](docs/language.md) for writing it,
[advanced scripting](docs/advanced-scripting.md) for larger scripts, and there
are the [grammar](docs/grammar.ebnf), the [man page](docs/man/dksh.1) and the full
design in [SPEC.md](SPEC.md).

## A note on AI

**This project was written by an AI.** The code, tests, documentation and
this README were produced by Claude (Anthropic's AI model, via Claude Code)
working from a specification and under the direction of the repository owner,
who set the goals, made the design decisions in `SPEC.md`, and reviewed the
results at the level of behavior, not line by line.

What that means for you:

- **It has not had a full human code review.** The test suites, a mutation
  fuzzer and a garbage-collector stress mode found real bugs during
  development, and they all pass, but passing tests are not proof of
  correctness. Expect bugs, especially in the garbage collector
  (`src/gc.zig`), which is hand-written and conservative, and in the line
  editor.
- **Treat it as untrusted for anything important.** Read the code before
  using it on systems where a wrong `rm`, a hung terminal or a crash would
  matter.
- **Some tests encode the AI's own reading of the spec.** Expected outputs
  were checked by eye, so the tests show the shell is consistent, not that
  every behavior is right.
- **Copyright in AI-generated code is unsettled** in many jurisdictions. The
  project is released under the GNU General Public License, version 2 or
  later (see [LICENSE](LICENSE)), by the repository owner, but nobody can promise how much of it is copyrightable.
  The license's warranty disclaimer applies in full.

Bug reports and reviews are very welcome.

## License

[GPL-2.0-or-later](LICENSE) © 2026 Dakota Keeler.

**dksh uses [regex-zig](https://github.com/BearzRobotics/regex-zig)**,
Copyright (c) 2026 Dakota James Owen Keeler, linked statically under
`LGPL-2.1-or-later WITH Simple-Library-Usage-exception`. Its Unicode tables are
under the [Unicode License](https://www.unicode.org/license.txt).

**dksh uses [toml-zig](https://github.com/BearzRobotics/toml-zig)**,
Copyright (c) 2026 Dakota James Owen Keeler, linked statically under
`LGPL-2.1-or-later WITH Simple-Library-Usage-exception`.

**dksh uses [yaml-zig](https://github.com/BearzRobotics/yaml-zig)**,
Copyright (c) 2026 Dakota James Owen Keeler, linked statically under
`LGPL-2.1-or-later WITH Simple-Library-Usage-exception`.

**dksh uses [xml-zig](https://github.com/BearzRobotics/xml-zig)**,
Copyright (c) 2026 Dakota James Owen Keeler, linked statically under
`LGPL-2.1-or-later WITH Simple-Library-Usage-exception`.

**dksh uses [kitty-zig](https://github.com/BearzRobotics/kitty-zig)**,
Copyright (c) 2026 Dakota James Owen Keeler, linked statically under
`LGPL-2.1-or-later WITH Simple-Library-Usage-exception`.

The character width table (`src/width_table.zig`) is derived from the Unicode
Character Database, under the
[Unicode License](https://www.unicode.org/license.txt).
