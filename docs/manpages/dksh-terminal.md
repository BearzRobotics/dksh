# NAME

dksh-terminal - the `term` and `ui` functions: full screens, keys, widgets and
pictures from a dksh script

# SYNOPSIS

    term.screen(fn)
    term.readKey(seconds = null)
    term.hasGraphics()
    term.image(data, settings = {})
    ui.menu(items, settings = {})

# DESCRIPTION

`term` writes to the terminal and reads keys from it. `ui` draws widgets with
plain text, so they work on any terminal. Pictures use the Kitty graphics
protocol; a script asks with `term.hasGraphics()` and gives its own text when
the answer is no. `help NAME` describes each function.

Columns and rows are counted from 0 at the top left.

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
| `readKey(seconds)` | the next key's name, or `null` when the time is up |
| `hasGraphics()` | the terminal shows pictures |
| `image(data, settings)` | send a picture, show it, return its id |
| `placeImage(id, settings)` | show a picture already sent |
| `deleteImage(id)`, `deleteImages()` | remove one, or all of this shell's |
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

## ui

Drawn at once: `box`, `label`, `text`, `list`, `status`, `progress`. They take
`x`, `y`, `width`, `height`; what is left out reaches the edge of the screen.

Wait for the user: `menu` (index or `null`), `confirm` (bool), `input` (text or
`null`), `view` (scroll until `q`). Each uses a screen of its own, or the one
already open, and clears it.

## Pictures

`image` takes the bytes of a PNG file. For pixels give `format: "rgb"` or
`"rgba"` with `width` and `height`; `zlib: true` says they are compressed
already. Other settings: `columns`, `rows`, `keepCursor`, `show`, `id`.
`placeImage` takes `columns`, `rows`, `z`, `keepCursor`, `placement` and
`crop: {x, y, width, height}`. Pictures sent inside `screen` are removed when
it ends.

# EXAMPLES

    var picked = ui.menu(["start", "stop"], {title: "Service"})

    term.screen(fn() {
        var key = ""
        while (key != "q") {
            term.clear()
            ui.box({width: 30, height: 5, title: "Keys"})
            ui.label({x: 2, y: 2, width: 26, text: "last: ${key}"})
            key = term.readKey()
        }
    })

    if (term.hasGraphics()) {
        term.image(readFile("logo.png"), {rows: 8})
    } else {
        print("MyProgram")
    }

`examples/screen.dksh` is a longer one.

# INPUT AND OUTPUT

Without a terminal nothing is written to it: `moveTo`, `clear`, `cursor` and the
widgets that only draw do nothing, `write` and `style` give plain text,
`readKey` returns `null`, `hasGraphics` returns `false`, and `screen`, the
waiting widgets and `image` raise an error.

Strings given to widgets, `write` and `style` cannot control the terminal:
control characters and invalid UTF-8 show as U+FFFD, and `write` and `style`
let through only color and style sequences. `print` and `printf` do not filter.

# ENVIRONMENT

TERM
: `dumb`, `linux` or empty: no pictures, and the terminal is not asked. `dumb`
  also turns styles off.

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
- No pictures under tmux or screen.
- Not in dksh yet: file and temporary-file transfer, shared memory, image
  numbers, offsets inside a cell, relative placements, Unicode placeholders,
  animation, the other delete forms, and the terminal's replies as errors (a
  picture the terminal rejects fails silently).
- Keys typed while the terminal is being asked about pictures are kept for the
  shell and for `readKey` and `readLine`; a program started next does not see
  them.
- Emoji built from several characters may be measured differently by the
  terminal.

# SEE ALSO

dksh(1), `help term`, `help ui`, https://sw.kovidgoyal.net/kitty/graphics-protocol/

# COPYRIGHT

Copyright 2026 Dakota Keeler. SPDX-License-Identifier: GPL-2.0-or-later.
