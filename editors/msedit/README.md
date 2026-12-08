# dksh highlighting for Microsoft Edit

Edit builds its highlighting into the editor, so this is a source patch.

| File | What it is |
|---|---|
| `dksh.lsh` | the definition (MIT, like the editor) |
| `dksh.dksh` | a sample, for checking the result |
| `dksh-syntax.patch` | adds both to the editor's source |
| `make-patch.sh` | rebuilds the patch after editing the other two |

## Apply

From the editor's source tree:

    patch -p1 < dksh-syntax.patch
    cargo build --release -p edit

In a package recipe, copy the patch beside the other patches, add it to the
list and raise the package release.

Tested with microsoft/edit at commit `b7f8322` (after 2.0.0), alone and after
the GNU assembly and batch highlighting patches. The patch only adds files.

## Check while editing the definition

    cargo run -p lsh -- render --input assets/highlighting-tests/dksh.dksh crates/lsh/definitions

## What it cannot do

- **Scripts without `.dksh`:** Edit chooses a language by file name only, not by
  a `#!` line. Add them to `~/.config/msedit/settings.json`:

      { "files.associations": { "**/bin/mytool": "dksh" } }

- **Command and expression mode** are approximated line by line. A word where a
  command can start is shown as a command unless an assignment, call or label
  follows, so a continuation line of an expression can be colored wrongly.
