# Paint

    dksh examples/ui-mouse/mouse.dksh [--level=graphics|screen|text]

A grid of 24 by 10 cells and eight colors. It shows what a program needs beyond
drawing, written once for every terminal (docs/ui-toolkit.md):

- **The mouse** (`ui.run`'s `mouse`, `ui.hit`, `ui.clicks`): the left button
  paints and drags, the right button erases, the wheel changes the color, a
  click on a swatch picks it and a double click fills the row.
- **The keyboard does all of it**: arrows move, space paints, `x` erases,
  `[` `]` or `1` to `8` pick the color, `f` fills the row, `c` clears, `q` or
  Esc quits. At the text level, in `TERM=dumb`, on the Linux console and in any
  terminal that reports no mouse, only the mouse is lost.
- **Animation** (`ui.animation`, `animations` in `ui.run`): the spinner in the
  corner has four frames: pictures where the terminal shows them (Kitty
  graphics, also Ghostty), characters elsewhere. It does not use the animation of
  the Kitty protocol, which Ghostty lacks.

It needs 52 columns and 18 rows. At the text level it prints the grid once.
