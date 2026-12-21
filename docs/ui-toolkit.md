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

## The smallest program

In one line: ask the user a question with `ui.confirm`, and the same script works in a full screen and in a plain pipe.

```
var name = "old.log"
if (ui.confirm("Delete ${name}?")) {
	print("deleting ${name}\n")
} else {
	print("kept ${name}\n")
}
```

In a terminal that places the cursor the user sees a Yes / No question. At the text level, here with `echo y | dksh ask.dksh`, it is a line:

```
Delete old.log? [y/N] deleting old.log
```

Answering `n`, or giving no input at all (`dksh ask.dksh </dev/null`), takes the else branch; with no input dksh also says so on standard error: `ui.confirm: no input to answer with`. A script that asks should expect that answer when it runs from cron or a pipe.

If something does not draw: `print("${term.level()}\n")` tells which level you got. `text` is what a pipe, `TERM=dumb` and `DKSH_TERM_LEVEL=text` give, and then the widgets are plain lines by design.

## What is in Zig and what is in dksh

The split follows what must be fast and what must be right when a script is
broken, against what a user may want to read and change.

**Zig** (`src/screen.zig`, `src/canvas.zig`, `src/term.zig`, `src/terminfo.zig`):

- the cell grid and the damage tracking: the canvas composes its layers and
  writes only the cells that changed, in one `write`;
- escape codes and what the terminal can do (terminfo, the level, colors,
  the width of characters, `ui.caps`);
- keys, the mouse, resizes and timeouts (`term.readKey`, `term.mouse`);
- picture placement bookkeeping (which picture sits in which cell);
- putting the terminal back on exit, Ctrl-C, SIGHUP and errors. This never
  depends on script code running.

**dksh** (`src/ui/*.dksh`, built into the shell and loaded on the first use
of `ui.box`, `ui.menu` and the like, so starting the shell costs nothing):

- the widgets: `ui.box`, `label`, `text`, `list`, `status`, `progress`,
  `menu`, `confirm`, `input`, `view`, `frame`;
- layout: `ui.split`, `ui.center`, `ui.margin`;
- the mouse helpers (`ui.hit`, `ui.rowAt`, `ui.clicks`, `ui.drag`) and animation
  (`ui.animation`, `ui.advance`, `ui.frameOf`, `ui.spinner`);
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
`truecolor`. `unicode` is `unicode` or `ascii`, from the locale. `mouse` is
true on a terminal that reports the mouse when asked (xterm, Ghostty, kitty,
tmux...: its terminfo entry has a mouse key) and false at the text level, for
`TERM=dumb` and on the Linux console, which reports no mouse. A program does
not need to look: asking for the mouse where it is not reported does nothing,
and a program whose keys do everything its mouse does loses nothing.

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
    mouse: fn(event) { ... },     # asks for the mouse; "quit" ends, like `key`
    hover: true,                  # `mouse` also hears movement with no button down
    animations: [spin],           # ui.animation(...) values moved on at each tick
})
```

`ui.run` opens the screen, calls `draw` and flushes, waits for a key or the
next tick, and calls `key` and `tick`. A resize redraws everything; the
program does not handle it unless it wants to move things. The terminal is put
back however the loop ends: a quit, an error, Ctrl-C, SIGHUP. At the text
level there is no loop: `text` is called, or else `start` and `draw` once and
the canvas is printed as lines.

Esc: a program with layers goes back one layer on Esc and leaves only from the
first one. `ui.run` leaves the choice to `key`; the shipped programs do this.

## The mouse

A program asks for the mouse, and the terminal then reports presses,
releases, drags and the wheel. `ui.run` does the asking when the app has a
`mouse` function; a program with its own loop calls `term.mouse(true)` inside
`term.screen`. Keys stay strings (`term.readBytes` gives the bytes typed, undecoded, for a program that forwards them to a program on a `pty`); each mouse report arrives from `term.readKey`
(or as the argument of `mouse`) as a map:

```
{type: "mouse", action: "press", button: "left", x: 12, y: 4, mods: ["ctrl"]}
```

| field | values |
|-------|--------|
| `action` | `press`, `release`, `drag` (moving with a button down), `move` (moving with none: only with `hover` or `term.mouse("motion")`), `wheel-up`, `wheel-down`, `wheel-left`, `wheel-right` |
| `button` | `left`, `middle`, `right`, `none` (movement, the wheel) |
| `x`, `y` | the cell, counted from 0 like every rect of `ui` (the terminal counts from 1; the toolkit does not) |
| `mods` | an array of `"shift"`, `"alt"`, `"ctrl"` |

A few helpers do what every program with a mouse needs:

| call | does |
|------|------|
| `ui.hit(rect, x, y)` | is the cell inside the rect? (`null` is the whole screen) |
| `ui.rowAt(rect, scroll, x, y)` | which item of a list drawn in `rect` from item `scroll` is under the cell |
| `ui.clicks({interval})` | `feed(event)` gives 1, 2 (a double click), 3... for left presses on the same cell within `interval` seconds (0.4); `null` for other events |
| `ui.drag()` | `feed(event)` follows the left button: `{state: "start" \| "move" \| "end", x, y, fromX, fromY, dx, dy}` |

```
var clicks = ui.clicks()
fn mouse(event) {
    var row = ui.rowAt(listRect, top, event.x, event.y)
    if (row != null && event.action == "press") {
        selected = row
        if (clicks.feed(event) == 2) { return {quit: row} }    # a double click
    }
}
ui.run({draw: draw, key: key, mouse: mouse})
```

The widgets use it already: in `ui.menu` the wheel moves, a click chooses an
item and a double click takes it; `ui.confirm` has clickable Yes and No;
`ui.view` scrolls with the wheel; the shipped help browser shows a topic or
a category heading on a click (a double click reads it) and scrolls the pane
under the wheel; the history picker picks the line you click. Games stay on
the keyboard.

**Rules the toolkit keeps:**

- The mouse is only on while a screen is open and the program asked. A
  program that did not ask never sees a report, and the shell never does: the
  terminal is told to stop when the screen ends, on a quit, an error, Ctrl-C,
  SIGHUP and Ctrl-Z, and told again when a stopped program continues. A screen
  inside another (a menu in a program that has the mouse) gives the mouse back
  as it found it.
- A report that is cut short or garbled is dropped. It is never delivered as
  keys and never swallows the keys after it.
- A run of movements arrives as its last place, so a slow `draw` does not fall
  behind the pointer.
- There is no mouse at the text level, and the keyboard does everything. Write
  the keys first; the mouse is a second way to the same actions.

Pixel coordinates (mode 1016) are not offered: cells are enough for the toolkit
and not every terminal has them.

## Animation

An animation here is another frame at the next moment, chosen by the program,
so it works at every level: a picture at the graphics level, a glyph at the
screen level, one still frame at the text level. It does not use the
animation of the Kitty protocol (`term.animate`, in the advanced part of
`term`): Ghostty does not have it, and shipped programs keep to what Ghostty
does.

```
for (way in 0..4) {
    ui.sprite(c, "spin${way}", {glyph: ["-", "\\", "|", "/"][way], columns: 1,
        pixels: spinnerPixels(way), width: 16, height: 16})    # pixels at the graphics level
}
var spin = ui.animation(["spin0", "spin1", "spin2", "spin3"], {fps: 8})
fn draw(full) { ui.putSprite(c, "main", 0, 0, ui.frameOf(spin)) }
ui.run({canvas: c, fps: 30, draw: draw, key: key, animations: [spin]})
```

`ui.animation(frames, {fps, loop})` is a value over time: the frames can be
anything (sprite names, text). `ui.advance(a, seconds)` lets time pass and
`ui.frameOf(a)` is the frame to show now. `ui.run` advances the animations in
its `animations` list by `1 / fps` at each tick: a fixed step, whatever the
speed of the drawing. An animation with `loop: false` stops on its last frame
and has `done: true`.

Outside a full screen there is `ui.spinner(text)`: call it in the loop of the
work and it shows a frame of the moment on the current line; `ui.spinner(text,
{done: true})` ends it with a check mark. At the text level it writes `text...`
once and `text: done` at the end: no animation, one line each.

```
for (file in files) {
    ui.spinner("Checking ${file}")
    check(file)
}
ui.spinner("Checking", {done: "all good"})
```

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

- Mouse pixel coordinates, and the mouse at the text level.
- Animated pictures and relative placements of the Kitty protocol: Ghostty does
  not have them, so shipped programs do not use them (`tests/ghostty.py`); the
  animation above does the same in the toolkit.
