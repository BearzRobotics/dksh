# Packaging dksh

`zig build -Doptimize=ReleaseSafe --prefix /usr` (or any prefix, then copy the
tree) installs everything a package needs. A package of dksh holds:

| From the install tree | To | What |
|---|---|---|
| `bin/dksh` | `/usr/bin/dksh` | the shell, one static binary. Add it to `/etc/shells` |
| `etc/dksh/` | `/etc/dksh/` | the system's startup files (`profile.dksh`, `dkshrc.dksh`, `dkshrc.d/`) |
| `share/dksh/completions/NAME.json` | `/usr/share/dksh/completions/` | completion files a package ships for a command (its subcommands, options and what they take); dksh has its own for `git`, `systemctl`, `ssh` and a few more built in, and a file here comes first |
| `lib/profile.d/`, `etc/profile.d/` | `/usr/lib/profile.d/`, `/etc/profile.d/` | the drop-in directories of the login profile: a README and two disabled examples each, so that the directories exist. Packages put `NAME.dksh` or `NAME.sh` snippets in the first, the administrator in the second; both must be root-owned and not group- or world-writable |
| `etc/skel/.config/dksh/` | `/etc/skel/.config/dksh/` | what a new account's home starts with: commented starter files |
| `share/man/` | `/usr/share/man/` | the manual pages, see below |
| `share/doc/dksh/` | `/usr/share/doc/dksh/` | the guides, the grammar, the README and the changelog |
| `share/dksh/`, `share/vim/` | `/usr/share/` | the examples, the modules (`share/dksh/lib`), the editor files |
| `share/dksh/tools/mcp/` | `/usr/share/dksh/tools/mcp/` | the MCP server, which gives a language model a `dksh` tool (see its README) |
| `share/dksh/lib/manpage.dksh` | `/usr/share/dksh/lib/` | Markdown and roff manual pages, each from the other, imported by the drop-in `etc/dksh/dkshrc.d/65-manpage.dksh` (all systems) |
| `share/dksh/lib/winfiles.dksh` | `/usr/share/dksh/lib/` | plain Windows files (hosts, services, tasks, answer files), imported by the drop-in `etc/dksh/dkshrc.d/55-winfiles.dksh` (all systems) |
| `share/dksh/lib/evtx.dksh` | `/usr/share/dksh/lib/` | the event log module, imported by the drop-in `etc/dksh/dkshrc.d/50-evtx.dksh` (all systems) |
| `share/dksh/lib/registry.dksh` | `/usr/share/dksh/lib/` | the registry module, imported by the drop-in `etc/dksh/dkshrc.d/45-registry.dksh` (all systems) |
| `share/dksh/lib/migrate.dksh` | `/usr/share/dksh/lib/` | the migration aid (prints dksh lines from a bash or zsh startup file for review; never writes), imported by the drop-in `etc/dksh/dkshrc.d/60-migrate.dksh` (all systems) |
| `share/dksh/lib/disk.dksh` | `/usr/share/dksh/lib/` | the disk module, imported by the drop-in `etc/dksh/dkshrc.d/40-disk.dksh` (all systems) |
| `share/dksh/lib/journal.dksh`, `share/dksh/lib/jctl.dksh` | `/usr/share/dksh/lib/` | the journal module and the `jctl` viewer (Linux builds with `ffi` only), loaded by the drop-in `etc/dksh/dkshrc.d/30-journal.dksh`, which defines the `jctl` function. Nothing of the module goes in `bin/` |

Build with `-Dcpu=baseline` for a package that must run on any machine of the
architecture.

## Manual pages: roff and Markdown

Each page is installed twice:

| Page | roff (for `man`) | Markdown (for `dkman`) |
|---|---|---|
| `dksh(1)` | `man1/dksh.1` | `man1/dksh.1.md` |
| `dksh-language(7)` | `man7/dksh-language.7` | `man7/dksh-language.7.md` |
| `dksh-scripting(7)` | `man7/dksh-scripting.7` | `man7/dksh-scripting.7.md` |
| `dksh-terminal(7)` | `man7/dksh-terminal.7` | `man7/dksh-terminal.7.md` |
| `dksh-reference(7)` | `man7/dksh-reference.7` | `man7/dksh-reference.7.md` |
| `dksh-modules(7)` | `man7/dksh-modules.7` | `man7/dksh-modules.7.md` |
| `dksh-config(5)` | `man5/dksh-config.5` | `man5/dksh-config.5.md` |
| `dksh-descriptions(5)` | `man5/dksh-descriptions.5` | `man5/dksh-descriptions.5.md` |

The Markdown is the source. `docs/man/*` is made from it by
`dksh tools/mkroff.dksh` (`zig build manpages` does it), `dksh(1)` included, and a test
fails when the two differ. No roff page is written by hand: change the Markdown and run
`zig build manpages`.

**A system whose man program is `dkman` ships only the `.md` files** and leaves
the roff out: dkman reads Markdown, and the roff would be a second copy of the
same text that nothing opens. FenrirOS is one such system. A system with the
usual `man` (man-db, mandoc) needs the roff files, since those programs do not
read Markdown; the `.md` files can stay out there.

When both programs are installed, ship both forms.

## Before a release

Run `zig build release-check` first. It fails when a generated manual page is
behind its source, or an example in a document or in `help` no longer prints
what it says. CI runs the same step on every push.

For a stale page, run `zig build manpages`: it writes `dksh-language(7)` and
`dksh-scripting(7)` from the guides (`tools/mkmanuals.py`) and then every roff
page from the Markdown ones (`tools/mkroff.dksh`). Commit what it wrote.
`zig build manpages-check` is the same without writing: it only says whether a
page is stale, and `scripts/release.sh` runs it, so a source archive is never
made from a commit with a stale page.

`scripts/release.sh` makes the source tarball (`dist/dksh-VERSION.tar.gz`). It is
`git archive` of `HEAD` plus `zig-pkg/`, the fetched dependencies, which are not in git
(`.gitignore`) but must be in the release so that it builds offline. Run `zig build` once
before it, so that `zig-pkg/` is there. The script then runs `scripts/check-tarball.sh`,
which fails the release when a package that `build.zig.zon` names, or that one of those
names, is missing from `zig-pkg/`. Run it by hand on any tarball:
`scripts/check-tarball.sh dist/dksh-VERSION.tar.gz`. The Zig hash `zig fetch` prints is the
same with or without `zig-pkg/`, since `.paths` in `build.zig.zon` leaves it out.

Pack an archive with `tar --mode=go-w --owner=0 --group=0`: a checkout may be
group-writable, and unpacking over `/` must not loosen `/etc` or `/usr`.

## The Debian package at a release

Build the `x86_64-linux-gnu` install tree as for its archive, then run
`tools/mkdeb.sh PREFIX VERSION OUTDIR`. It needs `dpkg-deb`, strips the
programs, keeps only the roff manual pages, marks everything in `/etc` as a
configuration file and adds `/usr/bin/dksh` to `/etc/shells` on installation.

## The VS Code extension at a release

`editors/vscode/` builds a `.vsix` (`npm install`, then `npx @vscode/vsce package`).
At every release, in this order:

1. Set `"version"` in `editors/vscode/package.json` to the `.version` of
   `build.zig.zon` (`tests/toolsync.py` fails when they differ). Run `npm install --package-lock-only`
   in `editors/vscode` so `package-lock.json` carries the same version, and commit both.
2. **An alpha, beta or release candidate** (`0.16.0-alpha.1`): `vsce` and the Marketplace reject semver
   pre-release strings, so `package.json` and `build.zig.zon` cannot both carry it. Give the extension the plain
   `x.y.z` of the coming release (`0.16.0`) and build with `npx @vscode/vsce package --pre-release`
   (publish with `vsce publish --pre-release`); the final release uses the same number without the flag.
   `tests/toolsync.py` compares `package.json` with the `build.zig.zon` version up to the `-`, so it passes.
3. `python3 editors/vscode/gen.py` (the grammar), then `tests/toolsync.py`, `tests/templates.py` and
   `tests/vscode_grammar.py`.
4. `npx @vscode/vsce package` and install the `.vsix` in an editor once to see that it activates.

## Structured output

dksh gets records from a program that has a description file,
`share/structured/NAME.json`. The packages of util-core and util-unix must
install those files; dksh carries none of its own for them. See
`dksh-descriptions(5)`.
