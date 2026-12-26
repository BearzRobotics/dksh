# dksh documentation

dksh is a Unix shell with a scripting language that reads like C. These are the
documents, in the order most people need them.

## Read first

| If you want to | Read |
|---|---|
| install it, try it, and see what it is | [README](../README.md) |
| use the shell: prompt, keys, history, completion, jobs, tables, help | [The dksh shell](shell.md) |
| write scripts: every keyword, type, operator and function | [The dksh language](language.md) |
| write larger scripts: modules, errors, data, processes, tests, debugging | [Advanced scripting](advanced-scripting.md) |
| coming from bash | [Coming from bash](shell.md#coming-from-bash) |
| coming from Python | [Coming from Python](shell.md#coming-from-python) |
| look something up fast | `help` in the shell, then `help NAME`; `man dksh` |

## Reference

| Document | What it is |
|---|---|
| [language.md](language.md) | the language reference, with every standard library function |
| [grammar.ebnf](grammar.ebnf) | the exact syntax; tested against the shell |
| [llm.md](llm.md) | a cheat sheet for language models writing dksh; also `llms.txt` in the repository root |
| [ffi.md](ffi.md) | calling C libraries, and why it runs in a separate program |
| [philosophy.md](philosophy.md) | why dksh is built the way it is: a shell for administrators that must work when the system does not |
| [style.md](style.md) | the dksh style and `dksh fmt`, the formatter |
| [PORTING.md](PORTING.md) | the platforms, and what a port to another Unix-like system touches |
| [PACKAGING.md](PACKAGING.md) | what a package of dksh holds; which manual pages to ship |
| [manpages/dksh.md](manpages/dksh.md) | the manual page `dksh(1)` in Markdown (`dksh.1.md`), for `dkman`; the source of the roff page |
| [man/dksh.1](man/dksh.1) | the same page in roff, for `man dksh`; made from the Markdown by `zig build manpages`, never edited |
| [manpages/dksh-language.md](manpages/dksh-language.md) | the language on one page: `man dksh-language` |
| [manpages/dksh-scripting.md](manpages/dksh-scripting.md) | how to do common things, condensed from the "Common tasks" chapter: `man dksh-scripting` |
| [manpages/dksh-config.md](manpages/dksh-config.md) | startup files, `dkshrc.d`, the prompt, `DKSH_COLORS`, history: `man dksh-config` |
| [manpages/dksh-terminal.md](manpages/dksh-terminal.md) | the `term` and `ui` functions: screens, keys, widgets, pictures |
| [manpages/dksh-descriptions.md](manpages/dksh-descriptions.md) | the files that give a program record output; for people who write them |
| [../SPEC.md](../SPEC.md) | the design and the reasons for it |
| [../examples/](../examples/README.md) | small runnable scripts |
| [../editors/](../editors/README.md) | the language server and editor setup |
| [../tools/mcp/](../tools/mcp/README.md) | the MCP server: a `dksh` tool for language models |

## Design notes

For people who work on dksh, or want to know why it is the way it is.

| Document | What it is |
|---|---|
| [ROADMAP.md](ROADMAP.md) | the phases, what is done, and what is left |
| [decisions/](decisions/) | one note per large decision: producers, dates, records, XML, scopes |
| `PLAN-*.md` | what was planned before each area was built |
| [design.md](design.md) | the rule that keeps dksh small: one native way to do each thing, and which form to use |
| [REVIEW-language.md](REVIEW-language.md) | the review of the language that led to its present shape |
| [../CHANGELOG.md](../CHANGELOG.md) | what changed in each release |

## How the documents stay true

`tests/docs.py` runs with the other tests (`zig build spec`). It parses every
example, runs the ones in the shell guide and the advanced guide in a sandbox and
compares what they print with what the page shows, tries each rule of the
grammar, and checks that every help entry, error code and shipped description
file is mentioned. If a page says something dksh no longer does, the test
fails.

An example in the shell guide or the advanced guide is a fenced block whose
first line says what it is:

| Fence | Meaning |
|---|---|
| ` ```dksh ` | parsed and resolved, not run |
| ` ```dksh run ` | run as a script; the ` ```output ` block after it is what it prints, with errors |
| ` ```sh run ` | run with `dksh` on the path |
| ` ```dksh file=NAME ` | saved as that file for the examples after it, until the next `##` heading; any kind of block may have `file=`, and `exec` makes it executable |
| ` ```... skip=WHY ` | not run, because of WHY: a terminal, root, a network |

`python3 tests/docs.py path/to/dksh --record` rewrites the output blocks from
what the examples print, to be read before they are committed.
