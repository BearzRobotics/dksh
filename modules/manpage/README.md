# manpage: Markdown and roff manual pages, each from the other

`manpage.dksh` turns dksh's Markdown manual pages into man(7) pages, and man(7)
or mdoc(7) pages into that Markdown. A shipped module:
`share/dksh/lib/manpage.dksh`, imported for every shell by
`etc/dksh/dkshrc.d/65-manpage.dksh` (rename it to `65-manpage.dksh.disabled` to
leave it out); `help manpage` describes it. Nothing is written to disk by the
module itself.

```dksh
import "manpage" as manpage

file.write("tool.1", manpage.toRoff(file.read("tool.1.md"), {name: "tool"}))
var page = manpage.fromRoff(file.read("tool.1"))
print(page.markdown)
```

`toRoff` reads the Markdown that `docs/manpages/template.md` shows.
`tools/mkroff.dksh` uses it for dksh's own pages.

`fromRoff` reads the ordinary macros, and follows the strings, macros, number
registers and simple conditions a page defines. roff is a programming language:
a page that uses more of it is converted in part, and every line left out is in
`unconverted` with its number. Check that list before you
rely on the result.
