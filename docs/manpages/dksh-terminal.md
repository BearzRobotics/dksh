# NAME

dksh-terminal - the `term` and `ui` functions: full screens, keys, widgets and
pictures from a dksh script

# SYNOPSIS

    term.level()
    term.screen(fn)
    term.readKey(seconds = null, settings = {})
    term.hasGraphics()
    term.image(data, settings = {})
    ui.menu(items, settings = {})

# DESCRIPTION

A **terminal** is the window or console you type commands into. `term` writes to
the terminal and reads keys from it. `ui` is a toolkit with
widgets (ready-made pieces such as menus and boxes), layout (where each piece
goes), a canvas of layers (a drawing made of sheets laid on each other) and an
event loop (which draws, waits for a key, and draws again); it works at all three
levels, so a program is written once (see ui-toolkit.md in the source). Pictures use the Kitty graphics
protocol; a script asks with `term.hasGraphics()` and gives its own text when
the answer is no. `help NAME` describes each function.

In one line: use `term` when you want to place text, read single keys or show a picture, and `ui` when you want ready-made menus, questions and boxes. Both work, in a simpler form, when there is no screen at all.

The simplest use is a menu. Ask which of two things to do; `menu` gives the number of the choice, counted from 0 (`null` when there is no way to answer). Run in a terminal, the user sees a menu; with plain input, as here, a numbered list:

    var i = ui.menu(["start", "stop"])
    print("${i}\n")

The one argument is the list of choices. Saved as `menu.dksh`:

    $ echo 2 | dksh menu.dksh
    1) start
    2) stop
    Choose [1]: 1

(2 was typed, the second item, so the index printed is 1.)

A screen is a grid of **cells**, each holding one character. Columns (across) and
rows (down) are counted from 0 at the top left.

## Levels

`term.level()` says what the terminal can do, so a script can choose:

| Level | Means |
|---|---|
| `"graphics"` | pictures and full screens |
| `"screen"` | full screens: `screen` and `ui` |
| `"text"` | lines only: no terminal, one that cannot place the cursor (`dumb`), or the user asked for text |

    var picked = ui.menu(["start", "stop"])   # a menu, or a numbered list

At `"text"`, `term.screen` raises an error and `term.moveTo`, `term.clear` and
the like write nothing; the `ui` widgets write plain lines and ask on a line
(`menu` a numbered list, `confirm` `question [y/N]`, `input` `prompt:`, `view`
through `less -R`), so the example above needs no `if`. The prompt reads lines
with the terminal's own line editing: no colors in place, completion,
suggestions or history search.

The user lowers the level with `DKSH_TERM_LEVEL=screen` or `text`; it cannot
raise it.

The shell's own tools follow the levels too. `help` opens its full screen at
`"graphics"` and at `"screen"` (it draws no pictures); at `"text"`, with
`help --text`, or into a pipe it prints plain text, through `less -R` when the
page is taller than the window and `less` is installed.

## terminfo

The cursor, clearing, the alternate screen, the number of colors and the key
sequences come from the compiled terminfo database (term(5)) for `TERM`, looked
for in `$TERMINFO`, `~/.terminfo`, `$TERMINFO_DIRS` and the system's folders.
Without a database, or without an entry for `TERM`, dksh uses the sequences of
xterm-like terminals, so a rescue system works.

- With 8 or 16 colors, other colors become the nearest of those (grey stays
  grey); with none,
  only bold, underline and reverse remain, and there are no suggestions.
- A terminal without an alternate screen (the Linux console, vt100) is cleared
  on entering and leaving `screen`.
- terminfo says nothing about pictures. Those are asked of the terminal.

## If it does not work

`error: term.screen needs a terminal`
: The script was run with its output or input going elsewhere (a pipe, a file, cron). Check `term.isTerminal()` first, or use `ui` widgets, which fall back to lines. `term.level()` is `"text"` then.

`ui.menu: no input to answer with`, and the result is `null`
: At the text level the widgets read an answer from standard input and there was none (for example `</dev/null`). Test for `null` and give a default.

Colors or pictures do not show
: Run `print("${term.level()} ${term.hasGraphics()}\n")`. `text` means the terminal was not recognised or `DKSH_TERM_LEVEL=text` is set; `TERM=dumb` and `NO_COLOR` turn colors off on purpose.

# FUNCTIONS

## term

| Function | Effect |
|---|---|
| `isTerminal()` | standard input and output are a terminal, in the foreground |
| `size()` | `{columns, rows, width, height}`; the last two in pixels, 0 if unknown |
| `write(text, style)` | write text; control characters are replaced |
| `style(text, style)` | text wrapped in colors and styles |
| `moveTo(column, row)`, `clear()`, `cursor(visible)` | position, empty, show or hide |
| `screen(fn)` | run `fn` on the alternate screen and put the terminal back |
| `readKey(seconds, {ctrlC})` | the next key's name, or `null` when the time is up; `ctrlC: true` gives Ctrl-C as the key `ctrl-c` |
| `level()` | `"graphics"`, `"screen"` or `"text"` |
| `hasGraphics()` | the terminal shows pictures |
| `image(data, settings)` | send a picture, show it, return its id |
| `placeImage(image, settings)` | show a picture already sent |
| `deleteImage(image)`, `deleteImages(what)` | remove one, all of this shell's, or those named |
| `placeholder(id, settings)` | print the cells that show a virtual placement |
| `addFrame(image, data, settings)` | add an animation frame |
| `animate(image, settings)`, `composeFrames(image, from, to, settings)` | play an animation; draw one frame onto another |
| `readPassword(prompt)`, `expandPrompt(template)` | see dksh(1) |

Style settings: `fg`, `bg` (`black`, `red`, `green`, `yellow`, `blue`,
`magenta`, `cyan`, `white`, the same with `bright-`, or 0 to 255), `bold`,
`dim`, `underline`, `reverse`. A setting a function does not know is an error.

Key names: a character, or `enter`, `escape`, `tab`, `shift-tab`, `backspace`,
`delete`, `insert`, `up`, `down`, `left`, `right`, `home`, `end`, `pageup`,
`pagedown`, `f1` to `f12`, `ctrl-a`, `ctrl-space`, `alt-a`, `ctrl-right` and
the like, `resize`, `eof`.

`resize` means the screen must be drawn again: the size changed, or the script
was suspended and resumed, or the debugger had the terminal.

With `ctrlC: true`, a Ctrl-C that arrives while the script is drawing waits for
the next read, until a read without `ctrlC` or the end of the terminal session.
`readKey` also gives `null` when there is no terminal.

Without a terminal, `size()` uses `COLUMNS` and `LINES`, or 80 by 24.

### The mouse

`term.mouse(mode)` asks the terminal to report the mouse, inside `term.screen`
or `ui.run` (anywhere else it is an error): `true` or `"drag"` for presses,
releases and drags, `"motion"` for every movement too, `false` to stop. After
that `term.readKey` gives a map for each report and a string for each key:

    {type: "mouse", action: "press", button: "left", x: 12, y: 4, mods: ["ctrl"]}

`action` is `press`, `release`, `drag`, `move`, `wheel-up`, `wheel-down`,
`wheel-left` or `wheel-right`; `button` is `left`, `middle`, `right` or `none`;
`x` and `y` are the cell counted from 0 (the cells of `ui` rects); `mods` lists
`shift`, `alt` and `ctrl`. `term.mouse` gives `true` when it asked, and `false`
for `TERM=dumb` and the Linux console, which report no mouse (nothing is
written then). The screen gives the mouse back when it ends, however it ends
(Ctrl-C, SIGHUP, an error), and while a program line is being read or the
debugger has the terminal. A report cut short or garbled is dropped. Mouse
reports are only given after `term.mouse`, so a script that never asks reads
keys as before.

## ui

Widgets, which draw on a screen and write plain lines at the text level:
`box`, `label`, `text`, `list`, `status`, `progress` (they take `x`, `y`,
`width`, `height`; what is left out reaches the edge of the screen) and
`menu` (index or `null`), `confirm` (bool), `input` (text or `null`), `view`
(scroll until `q`), which wait for the user. Each uses a screen of its own, or
the one already open. With no input to read at the text level they give
`null` or `false` and say so on standard error.

| Function | Effect |
|---|---|
| `caps()` | `{level, colors, unicode, pictures, mouse, size}` |
| `level(option)` | the level, lowered by the standard `--level=` option |
| `split(rect, direction, sizes)`, `center(rect, w, h)`, `margin(rect, n)` | layout of rects: `{x, y, width, height}` rectangles of cells |
| `canvas(settings)`, `layer(c, name, settings)`, `dropLayer`, `clearLayer` | a grid made of layers |
| `put(c, layer, x, y, text, style)`, `fill(...)`, `frame(...)` | draw on a layer |
| `sprite(c, name, settings)`, `putSprite(c, layer, x, y, name)` | a picture with a character fallback |
| `flush(c)`, `redraw(c)`, `fit(c)`, `lines(c)`, `stats(c)` | draw what changed; draw all; follow the terminal's size; as text; bytes written |
| `run(app)` | the loop: `draw`, `key`, `tick`, `resize`, `text`, `mouse`, `hover`, `animations`; puts the terminal back however it ends |
| `hit(rect, x, y)`, `rowAt(rect, scroll, x, y)` | is a cell in a rect; which list item is under it |
| `clicks(settings)`, `drag()` | `feed(event)`: count clicks (a double click is 2); follow a drag |
| `animation(frames, settings)`, `advance(a, seconds)`, `frameOf(a)` | frames over time; `run` moves them by itself |
| `spinner(text, settings)` | a turning character on the current line while work goes on (a line at the text level) |
| `plain(text)`, `wrap(text, width)`, `active()`, `textLevel()` | helpers |
| `drawBox`, `drawLabel`, `drawText`, `drawList`, `drawStatus`, `drawProgress` | the screen halves of the widgets |

### Settings of the widgets

**`ui.text(settings)`** shows text that can scroll. With `select` it also returns `selection`: the selected text as it was written, with the line breaks of your text and not those of the wrapping (indentation added to a wrapped line is not part of it). A script copies it with OSC 52 (`print("\u{1b}]52;c;${base64.encode(selection)}\u{7}")`); a terminal that does not support that ignores it.

| Setting | Meaning |
|---|---|
| `text` | the text |
| `scroll` | the first line shown; 0 is the top |
| `wrap` | `false` stops long lines from wrapping |
| `styled` | keep the color codes in the text |
| `find` | mark matches in reverse video: a regular expression, else plain text; capitals make it case-sensitive |
| `line` | show this line of your text (from 0); it stays there when the width changes |
| `select` | a selection made with the mouse, `{x1, y1, x2, y2}`: two screen cells (the corners, in either order, both included). The text between them is shown in reverse video and is handed back as `selection` |
| `x`, `y`, `width`, `height` | where it goes |
| `fg`, `bg`, `bold`, `dim`, `underline`, `reverse` | colors and styles |

It gives back a map: `scroll` (kept in range), `lines` (after wrapping), `rows`
(the height of the area), `line` (the top line of your text), `hits` (the lines
where a match starts), `matches` and, with `select`, `selection`. At the text level all the text is written,
without colors.

**`ui.list(settings)`** shows items with one of them marked. The settings are
`items`, `selected` (0 is the first), `scroll`, `focused` (`true`: the selected
item is in reverse video; `false`: it is bold), `x`, `y`, `width`, `height`, and
colors and styles. It gives `{selected, scroll}`, scrolled so that the selected
item shows; pass `scroll` to the next call. At the text level each item is a
line, and the selected one starts with `>`.

**`ui.progress(settings)`** draws a progress bar. The settings are `value` (0 to
1), `label`, `x`, `y`, `width`, `height` (by default to the right edge, one line)
and `fg`, `bg`, `bold`, `dim`, `underline`, `reverse`. Outside a full screen,
with no `x` or `y`, it is one line updated in place, ended when `value` reaches
1. At the text level it writes `label: 40%` about every tenth. It gives nothing
back.

**`ui.input(prompt, settings)`** asks for a line. The settings are `value` (the
text to start with), `secret` and `ctrlC` (Ctrl-C then cancels, like Escape).
Escape or Ctrl-G cancels, and the answer is then `null`. On a screen Ctrl-U
empties the line. At the text level Enter alone keeps `value`, except when
`secret` is set. With no input it gives `null` and says so on standard error.

**`ui.fill(c, layer, text, style, rect)`** fills part of a layer. Empty text
makes the area see-through. `rect` is `{x, y, width, height}` and is the whole
layer when left out; to give only `rect`, pass `{}` as the style. It gives
nothing back.

**`ui.spinner(text, settings)`** turns about ten times a second. `{done: true}`
ends it with a check mark, and `{done: "text"}` with that message. At the text
level it writes `text...` once, then `text: done`. In a full screen use
`ui.animation`.

**`ui.animation(frames, settings)`** takes `fps` (default 8) and `loop` (default
`true`; `false` stops at the last frame). It draws the frames again and again,
so it works at every level (at the text level you see a still frame). It does
not use Kitty's own animation (`term.animate`), which Ghostty lacks.

**`ui.canvas(settings)`** takes `width` and `height` (by default the screen, at
most 1000 each) and `level` (`"graphics"`, `"screen"` or `"text"`, at most what
the terminal can do). It gives `{id, width, height, level}`. At the text level
the drawing is kept in memory; `ui.lines` gives it as text.

**`ui.sprite(c, name, settings)`** takes `glyph`, one line of text per row, for
terminals without pictures, `columns` and `rows` (default 1), and pixels. Pixels
are RGBA unless `format` says otherwise, with `width` and `height`. They are
sent to the terminal when first needed. It gives nothing back.

**`ui.run(app)`**: `resize(size)` is called before drawing again. Mouse
movements that pile up arrive as the last one. At the text level with no `text`
function, `start` and `draw` are called once and the canvas is printed as lines.
A misspelled part of `app` is an error.

The widgets, layout, text-level behavior and `run` are written in dksh
(`src/ui/*.dksh`, built in and loaded on first use): copy a file to change it.
The canvas, the cell drawing, keys and restoring the terminal are in Zig.

## Pictures

The functions cover the Kitty graphics protocol (the agreed way, first made by
the Kitty terminal, for a program to send pictures to a terminal). A
**placement** is one showing of a picture on the screen; one picture can be shown
several times. A picture is named by the id
`image` returns, or by `{number: n}` (the newest picture sent with that image
number). `image` takes the bytes of a PNG file; for pixels give
`format: "rgb"` or `"rgba"` with `width` and `height`. `zlib: true` says the
data is compressed already; a compressed PNG also needs `uncompressedSize`.
Pictures sent inside `screen` are removed when it ends.

`hasGraphics()` asks the terminal once and waits at most a second. It means
Kitty graphics. Without a terminal it is `false` and writes nothing.

Unless `check: false` is given, a function waits for the terminal's answer, and
what the terminal refuses is an error such as
`term.placeImage: the terminal refused: ENOENT:...`. Not every terminal answers
every mistake, and one that lacks a feature may answer that all is well.

### Showing

Settings of `image` and `placeImage`:

| Setting | Meaning |
|---|---|
| `columns`, `rows` | size in cells |
| `crop: {x, y, width, height}` | the part of the picture to show, in pixels |
| `cellX`, `cellY` | pixels into the first cell |
| `z` | below 0 is behind text |
| `keepCursor` | leave the cursor where it was |
| `placement` | a number for this placement; using it again moves it |
| `virtual` | show it through placeholder cells instead |
| `relative: {image, placement, columns, rows}` | next to another placement, that many cells away |
| `show: false` | `image` only: send, do not show |
| `id`, `number` | `image` only: choose the id, or give an image number and let the terminal choose |

A virtual placement is shown by `placeholder(id, {columns, rows})`, which prints
ordinary text cells (at the cursor, or from `x`, `y`). The picture then scrolls
and moves with the text, also under tmux. `columns` and `rows` must match.

### Sending

`medium` says how the data reaches the terminal:

| Medium | `data` is | Notes |
|---|---|---|
| `"direct"` (default) | the bytes | works over a network |
| `"file"` | a path | the terminal reads the file; `start` and `length` take part of it |
| `"tempFile"` | the bytes | dksh writes a new file in `/tmp`; the terminal reads and deletes it |
| `"sharedMemory"` | the bytes | the same through `/dev/shm` |

The last three need the terminal to be on the same machine as the script.

For the two media the terminal deletes, dksh makes the file itself: a new name
with random digits, readable by the user only. A script cannot give a path
there, so no file of the script's is ever deleted. With `"file"` the terminal
only reads, but it reads whatever file the path names, with the user's rights.

### Deleting

`deleteImages()` removes the pictures this shell sent. With a map it removes
what is named, which may include pictures other programs sent:

| Map | Removes |
|---|---|
| `{all: true}` | everything on the screen |
| `{image: id}`, `{image: id, placement: n}` | a picture, or one placement |
| `{cursor: true}` | what covers the cursor |
| `{cell: [column, row]}`, with `z` | what covers that cell (at that depth) |
| `{column: n}`, `{row: n}`, `{z: n}` | what is in that column, row or depth |
| `{idRange: [first, last]}` | pictures with those ids |
| `{frames: id}`, `{frames: id, frame: n}` | an animation frame |

`keep: true` takes pictures off the screen but keeps their data, so
`placeImage` can show them again. Kitty removes one animation frame per call:
frame `n`, or the first.

Naming two things in the map, or none, is an error. Naming one needs a terminal
with picture support. Ghostty has no animation, and removes more than what you
named for `cursor`, `cell` and `idRange`.

### Animation

The picture itself is frame 1. `addFrame` takes the same data settings as
`image`, plus `x`, `y`, `base` (a frame to draw on), `edit` (a frame to change),
`gap` (milliseconds), `replace` and `background` (`0xRRGGBBAA`). `animate` takes
`state` (`"run"`, `"stop"`, `"loading"`), `current`, `frame` with `gap`, and
`loops` (1 is for ever, n is n - 1 times).

### Ghostty

Seen with Ghostty 1.3.1 (and Kitty 0.45.0, which did all of the above):

| Feature | Ghostty |
|---|---|
| support query, all four media, image numbers, placeholders | works |
| `start` and `length` with `medium: "file"` | refused with an error |
| `relative` | ignored: the picture is shown at the cursor |
| `addFrame`, `animate`, `composeFrames` | ignored, without an error |
| deleting by `cursor`, `cell`, `idRange` | removes more than named |
| `cellX`, `cellY` with `columns`, `rows` | moves the picture; Kitty also shrinks it |

What dksh itself ships (`help`, the widgets, the examples) uses only what both
do; `tests/ghostty.py` checks that. A script of yours that uses the rest should
have something else to show, since it cannot ask whether a feature is there.

### tmux

Under tmux (`TMUX` set) the commands are wrapped to reach the terminal outside,
which needs `set -g allow-passthrough on`. tmux does not know where such a
picture is, so use `virtual` and `placeholder` there. GNU screen is not
supported.

# EXAMPLES

Ask which action to take, with a title over the menu:

    var picked = ui.menu(["start", "stop"], {title: "Service"})

Take over the whole screen, show the last key pressed in a box, and leave on `q`:

    term.screen(fn() {
        var key = ""
        while (key != "q") {
            term.clear()
            ui.box({width: 30, height: 5, title: "Keys"})
            ui.label({x: 2, y: 2, width: 26, text: "last: ${key}"})
            key = term.readKey()
        }
    })

Show a picture, or a word where the terminal cannot show pictures. `rows: 8`
makes it 8 rows high:

    if (term.hasGraphics()) {
        term.image(file.read("logo.png"), {rows: 8})
    } else {
        print("MyProgram\n")
    }

`examples/screen.dksh` is a longer one.

# INPUT AND OUTPUT

Without a terminal nothing is written to it: `moveTo`, `clear`, `cursor` and the
widgets that only draw do nothing, `write` and `style` give plain text,
`readKey` returns `null`, `hasGraphics` returns `false`, and `screen`, the
waiting widgets and the picture functions raise an error (`deleteImages()` does
nothing).

Strings given to widgets, `write` and `style` cannot control the terminal:
control characters and invalid UTF-8 show as U+FFFD, and `write` and `style`
let through only color and style sequences. `print` and `write` do not filter.

# ENVIRONMENT

TERM
: Names the terminfo entry. `dumb`, `linux` or empty: no pictures, and the
  terminal is not asked. `dumb` is text only and has no styles.

TERMINFO, TERMINFO_DIRS
: Where else to look for terminfo entries.

DKSH_TERM_LEVEL
: `screen` or `text`: do no more than that.

DKSH_COLORS
: dksh's own colors; see dksh(1).

TMUX
: Set by tmux: graphics commands are passed through it.

NO_COLOR
: When set and not empty, colors are left out; bold, underline and reverse stay.

COLUMNS, LINES
: The size reported when there is no terminal.

# SIGNALS

While `screen`, `readKey` or a widget is running:

| Signal | Behaviour |
|---|---|
| SIGINT (Ctrl-C) | the terminal is restored; a script ends with status 130 after its `defer`, `finally` and `EXIT` trap; at the prompt only the command stops |
| SIGTERM, SIGHUP, SIGQUIT, SIGPIPE, SIGALRM, SIGUSR1, SIGUSR2 | restored, then the usual effect |
| SIGTSTP (Ctrl-Z) | restored, stopped; set up again when continued |

A signal the script traps is left to its `trap`.

# LIMITATIONS

- SIGKILL, or a crash of the shell by a signal such as SIGSEGV, cannot restore
  the terminal. `reset(1)` does.
- At the interactive prompt Ctrl-Z does not suspend a screen run by the shell
  itself.
- No pictures under GNU screen.
- Tried on Kitty 0.45.0, Ghostty 1.3.1 and tmux 3.6 in Kitty, on a virtual
  display; not on other terminals or over a network. The Linux console and
  vt100 were only imitated.
- Boxes are drawn with Unicode characters whatever terminfo says.
- Only ANSI color sequences are written; a terminal with other ones gets none.
- Keys typed while the terminal is being asked about pictures are kept for the
  shell and for `readKey` and `input`; a program started next does not see
  them.
- Emoji built from several characters may be measured differently by the
  terminal.

# SEE ALSO

dksh(1), `help term`, `help ui`, `docs/ui-toolkit.md` in the source (the widgets and the
canvas that work at all three levels, written once),
https://sw.kovidgoyal.net/kitty/graphics-protocol/

# COPYRIGHT

Copyright 2026 Dakota Keeler. SPDX-License-Identifier: GPL-2.0-or-later.
