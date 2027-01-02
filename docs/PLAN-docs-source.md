# Plan: one source for the reference docs, and a `manpage` module

Written 2027-01-01. The owner agreed to it. Built: the source files, the
generator for `help` and dksh-reference(7), the `Returns` sections and the
`manpage` module. Not built: the guides' reference tables from these files.
They are written by hand; `tests/guide_tables.py` fails when a call in one
no longer agrees with `help`.

## The problem

A function is described twice: in its `help` entry (`src/helpdata.zig`, written
by hand) and in the tables of the guides. The two drift: `help pty.write` was
wrong for a release. `help` entries are also hard to edit, each being one long
line of Zig.

## The source

One Markdown file per category of the topic list, `docs/source/NAME.md` (not
per group: many entries, such as `print` and `where`, belong to no group). Each entry has the same
parts, in the same order:

    ## text.replace
    kind, category, usage, summary
    description
    ### Arguments
    ### Settings        (only if it has any)
    ### Returns
    ### Examples        (with their output, checked as now)

From these files a generator writes:

- `src/helpdata.zig`, what `help` shows;
- the reference pages in `docs/manpages` (for dkman), and from those the roff
  pages (for man);
- the reference tables inside the guides.

The guides' teaching text stays hand-written. Generated files are committed,
and a test fails when one is out of date, as `tests/manpages.py` does now. So
building dksh needs neither Python nor an earlier dksh.

## Order

1. Write the parser and generator, and move the entries over by script. The
   test of the move: every `help` page is the same, byte for byte, before and
   after. `help --json` has the same lines in a different order.
2. Add `Returns` to every function, and check each argument and default
   against the code while writing it.
3. Make the test require `Returns`.

## The `manpage` module

Shipped in `modules/manpage/`, written in dksh, like `journal` and `winfiles`.

    import "manpage" as manpage
    manpage.toRoff(markdown)     # our pages to man(7)
    manpage.fromRoff(roff)       # man(7) and mdoc(7) to our pages

- `tools/mkroff.dksh` becomes a thin script over `toRoff`; its output must not
  change.
- `toRoff` covers the Markdown our pages use (`docs/manpages/template.md`).
- `fromRoff` covers the ordinary macros of man(7) and mdoc(7). roff is a
  programming language, so what it cannot convert is reported with its line
  number, never dropped silently.
- Writing mdoc (BSD's native form) is left out until wanted: BSD `man` reads
  man(7).

## Open questions

- Should `help` also show the guides (`help guide regex`)? It would add about
  200 KB compressed, or 500 KB plain, to the binary. Not part of this plan
  unless the owner says so.
