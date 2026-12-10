# The `ui` toolkit

A script is written once and works at all three terminal levels. Nobody
should keep three copies of a program: one with pictures, one with colored
cells, one with plain lines. The toolkit does that work.

| level      | the terminal                         | what a program gets                       |
|------------|--------------------------------------|-------------------------------------------|
| `graphics` | places the cursor and shows pictures | cells, and pictures (Kitty graphics)      |
| `screen`   | places the cursor                    | cells with colors and attributes          |
| `text`     | cannot (`TERM=dumb`, a pipe, ...)    | lines of text; questions asked on a line  |

`term.level()` says which one this is. `DKSH_TERM_LEVEL=screen` or `text`
lowers it; nothing raises it. Plain text always works: a terminal is used to
make a program better, never to make it possible.

## What is in Zig and what is in dksh

The split follows what must be fast and what must be right when a script is
broken, against what a user may want to read and change.

**Zig** (`src/screen.zig`, `src/canvas.zig`, `src/term.zig`, `src/terminfo.zig`):

- the cell grid and the damage tracking: the canvas composes its layers and
  writes only the cells that changed, in one `write`;
- escape codes and what the terminal can do (terminfo, the level, colors,
  the width of characters, `ui.caps`);
- keys, resizes and timeouts (`term.readKey`);
- picture placement bookkeeping (which picture sits in which cell);
- putting the terminal back on exit, Ctrl-C, SIGHUP and errors. This never
  depends on script code running.

**dksh** (`src/ui/*.dksh`, built into the shell and loaded on the first use
of `ui.box`, `ui.menu` and the like, so starting the shell costs nothing):

- the widgets: `ui.box`, `label`, `text`, `list`, `status`, `progress`,
  `menu`, `confirm`, `input`, `view`, `frame`;
- layout: `ui.split`, `ui.center`, `ui.margin`;
- the text-level fallbacks (numbered prompts, `less -R`);
- `ui.level` and `ui.run`, the event loop.

You can copy any of these files, change them and use them as your own
module: they are ordinary dksh and say so in their first lines. The shipped
help browser, history picker, Tetris and Pacman are built from the same
parts.

## Widgets that work everywhere

| call | graphics, screen | text |
|------|------------------|------|
| `ui.box({title})` | a frame | a line `-- title --` |
| `ui.label({text})` | one line at a position | the line |
| `ui.text({text})` | wrapped, scrollable text | the text |
| `ui.list({items, selected})` | a list with the choice marked | `> item` lines |
| `ui.status(text)` | the bottom row | the line |
| `ui.progress({value, label})` | a bar (one updating line outside a screen) | `label: 40%`, about every tenth |
| `ui.menu(items, {title})` | a menu; arrows, Enter | numbered list; a number or the start of a name |
| `ui.confirm(question)` | Yes / No | `question [y/N]` |
| `ui.input(prompt, {value, secret})` | a box with the line | `prompt: ` (hidden when `secret`) |
| `ui.view(text, {title})` | scrollable page | the text, through `less -R` when it is longer than the terminal |

At the text level a question reads a line from standard input. When there
is none, `confirm` answers no, `menu` and `input` answer `null`, and a note
goes to standard error: `ui.confirm: no input to answer with`.

```
if (ui.confirm("Delete ${name}?")) {
    rm ${name}
}
var i = ui.menu(["start", "stop", "status"], {title: "Service"})
```

`ui.caps()` says what the terminal can do:

```
{level: "screen", colors: "256", unicode: "unicode", pictures: false,
 mouse: false, size: {columns: 80, rows: 24, ...}}
```

`colors` is `none` (`NO_COLOR`, `TERM=dumb`, the text level), `16`, `256` or
`truecolor`. `unicode` is `unicode` or `ascii`, from the locale. Mouse
reporting is not offered yet, so `mouse` is false.

`ui.level(option)` is the helper for the standard `--level=` option of a
program: it gives the terminal's level, or the lower one asked for, and an
error for a name that is not one.

## Layout

A rect is `{x, y, width, height}` in cells; `null` is the whole screen.

- `ui.split(rect, "rows" | "columns", sizes)`: the rect cut into parts. A size
  is a number of cells, a fraction like `0.3`, or `"fill"`.
- `ui.center(rect, width, height)`: a rect of that size in the middle.
- `ui.margin(rect, n)` or `ui.margin(rect, [top, right, bottom, left])`.

## The canvas

For a program that draws a scene (a game, a dashboard) there is a canvas:
named layers of cells. A cell is a character with colors and attributes and,
at the graphics level, may carry a picture.

```
var c = ui.canvas({level: ui.level(opts.level)})
ui.layer(c, "board", {x: 2, y: 1, width: 20, height: 10, z: 1})
ui.put(c, "board", 0, 0, "hello", {fg: "green", bold: true})
ui.flush(c)                        # writes only what changed
```

| call | does |
|------|------|
| `ui.canvas({width, height, level})` | a grid, by default the size of the terminal |
| `ui.layer(c, name, {x, y, width, height, z})` | make or move a layer; higher `z` lies over |
| `ui.put(c, layer, x, y, text, style)` | text from a cell on |
| `ui.fill(c, layer, text, style, rect)` | repeat text over a rect; `""` makes it transparent |
| `ui.frame(c, layer, rect, title, style)` | a box of line characters |
| `ui.clearLayer(c, layer)` / `ui.dropLayer(c, layer)` | |
| `ui.sprite(c, name, {glyph, columns, rows, pixels, width, height, fg, bg, ...})` | define a picture |
| `ui.putSprite(c, layer, x, y, name)` | draw it; `x` and `y` may be fractions |
| `ui.flush(c)` | draw what changed; returns the bytes written |
| `ui.redraw(c)` | clear and draw everything again |
| `ui.fit(c)` | follow the size of the terminal |
| `ui.lines(c)` | the grid as lines of plain text |
| `ui.stats(c)` | `{flushes, bytes, lastBytes, lastCells}` |

A style is `{fg, bg, bold, dim, underline, reverse}`; colors are 0 to 255 or
`"red"`, `"bright-blue"`... and are lowered to what the terminal has.
Anything with control characters in it is drawn as the replacement character:
a string cannot control the terminal.

### What a frame costs

`ui.flush` writes only the cells that changed, in as few bytes as it can:

- A run of cells is written without a cursor move between them; a short hop
  over unchanged cells is a cursor-forward, or, when it is shorter, the cells
  themselves again. A move to a column or a row 1 leaves that number out.
- A change of style writes only what differs (`48;5;234` and not a reset and
  everything again), or the reset and everything when that is shorter. The
  terminal starts and ends every flush in the default style.
- `ui.redraw` clears the screen, so afterwards a blank cell in the default
  style is known to be there and is not written. A canvas that has never
  been flushed does not know the screen, and writes every cell once.

The bytes of the Tetris-like scene and the help-like list of
`tests/interactive/ui_redraw.py` (80 columns; `ui.stats(c).lastBytes`),
before this encoding and now:

| step | screen, 24 rows | graphics, 24 rows |
|------|-----------------|-------------------|
| first frame (nothing known) | 3910 → 3673 | 8586 → 7957 |
| full redraw (`ui.redraw`, a resize) | 3910 → 2490 | 8586 → 4897 |
| full redraw, 31 rows | 4519 → 2490 | 9195 → 4897 |
| nothing changed | 0 | 0 |
| one number changes | 17 | 17 |
| sixty moves of a piece | 1998 → 1876 | 6846 → 6439 |
| a help-like list, first frame | 2567 → 2504 | 2567 → 2504 |
| twenty moves of the chosen line | 1205 → 1103 | 1205 → 1103 |

A full redraw no longer grows with the size of the screen, only with what is
on it. At the graphics level a placement is about 49 bytes and a picture that
moves costs a delete and a placement; `ui.redraw` also sends the pictures
again, which is most of what a resize costs there (tens of kilobytes for the
Tetris blocks).

The test replays the bytes through a terminal that keeps every cell's
character, colors, bold, dim, underline and reverse, after every frame of
random edits, and a unit test in `src/canvas.zig` does the same for random
canvases with wide characters, so a shorter encoding cannot drop a style.

A **sprite** is a picture of `columns` by `rows` cells with two looks: RGBA
`pixels` for the graphics level, and `glyph` (with the style) for every other
level. The program says what a sprite is; the canvas picks the look. With
pictures a sprite given fractional coordinates sits that far into a cell, so
things glide; without, it is drawn in the nearest cell. A picture is placed
only where nothing was drawn over it by a higher layer.

At the text level the canvas keeps its cells in memory and `ui.flush` writes
nothing; `ui.lines` gives the scene as lines, which is what `ui.run` prints
when a program gives no text version of its own.

## The loop

```
ui.run({
    canvas: c,            # flushed after each draw; follows the terminal's size
    fps: 30,              # how often tick is called
    start: fn() { ... },
    draw: fn(full) { ... },       # full: first frame, or after a resize
    key: fn(name) { ... },        # "quit", or {quit: value}, ends the loop
    tick: fn() { ... },
    resize: fn(size) { ... },
    text: fn() { ... },           # the text-level version of the whole program
})
```

`ui.run` opens the screen, calls `draw` and flushes, waits for a key or the
next tick, and calls `key` and `tick`. A resize redraws everything; the
program does not handle it unless it wants to move things. The terminal is put
back however the loop ends: a quit, an error, Ctrl-C, SIGHUP. At the text
level there is no loop: `text` is called, or else `draw` once and the canvas
is printed as lines.

Esc: a program with layers goes back one layer on Esc and leaves only from the
first one. `ui.run` leaves the choice to `key`; the shipped programs do this.

## A program written once

```
#!/usr/bin/env dksh
# Count with +, -, q. The same file draws pictures, cells or lines.
var count = 0
var c = ui.canvas({level: ui.level("")})
ui.layer(c, "main", {x: 2, y: 1, width: 30, height: 3})
ui.sprite(c, "dot", {glyph: "()", fg: "black", bg: "yellow", columns: 2})

fn draw(full) {
    ui.clearLayer(c, "main")
    ui.put(c, "main", 0, 0, "count: ${count}", {bold: true})
    for (i in 0..math.min(count, 10)) { ui.putSprite(c, "main", i * 2, 1, "dot") }
}

fn key(name) {
    if (name == "+") { count += 1 }
    if (name == "-") { count -= 1 }
    if (name == "q" || name == "escape") { return "quit" }
}

ui.run({canvas: c, draw: draw, key: key, text: fn() {
    print("count: ${count}   (use a terminal to change it)")
}})
```

## What is not there

- Mouse input. Ghostty reports it, but `term.readKey` does not decode it yet.
- Animated pictures and relative placements: Ghostty does not have them, so
  shipped programs do not use them (`tests/ghostty.py`).
