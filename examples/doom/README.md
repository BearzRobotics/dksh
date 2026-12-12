# Doom, in dksh

A walk through the real Doom levels, written entirely in dksh: the WAD file is
read and parsed in dksh, and the picture is drawn by a software renderer written
in dksh. It is much slower than the real game and it is not the whole game: see
"What is and is not here".

You need a Doom WAD that you own (`DOOM.WAD`, `DOOM2.WAD`, ...). It is not part of
this repository and is never copied: dksh reads it where it is. With no argument
the program looks in the Steam library folders, `~/.local/share/games/doom`,
`/usr/share/games/doom` and the current directory, and then searches your home
directory.

```sh
dksh examples/doom/doom.dksh                    # find the WAD, play the first map
dksh examples/doom/doom.dksh --map E1M3 --width 320
dksh examples/doom/doom.dksh /path/to/DOOM.WAD
dksh examples/doom/doom.dksh --list             # the maps in the WAD
dksh examples/doom/doom-ffi.dksh                # the same game in an SDL2 window
```

It needs a dksh built from this repository (it uses `struct`, `ffi` and the
newer `gfx` and `bytes` functions).

## Keys

| Key | |
|---|---|
| `w` `s` or up, down | move |
| `a` `d` or left, right | turn |
| `q` `e` | step sideways |
| `space` | open a door, press a switch (the exit switch ends the level) |
| `f` | fire the pistol |
| `r` | toggle running (shift, in the window version) |
| `Esc` | the menu: resume, restart the level, quit (up, down, enter choose; `Esc` again goes back to the game). `Ctrl-C` quits at once in the terminal; closing the window quits |

`doom-ffi.dksh` needs a window system (X11 or Wayland). On a bare Linux console
without one, SDL can draw straight to the screen with `SDL_VIDEODRIVER=kmsdrm`
(through libdrm), which needs access to the DRM device and no other program
holding the screen; inside a terminal, use `doom.dksh`.

A terminal reports a key being pressed but not released, so in `doom.dksh` a held
key moves in short bursts. `doom-ffi.dksh` opens an SDL2 window instead, which
reports keys going down and up, so a held key is a held key.

## Speed

`--width` is the picture's width in pixels (the height is three quarters of it).
Measured in CPU time on one machine, a frame takes about:

| `--width` | a frame | frames a second |
|---|---|---|
| 160 | 36 ms | 27 |
| 240 (the default) | 87 ms | 11 |
| 320 (Doom's own) | 155 ms | 6 |

The terminal's own drawing costs more on top: Kitty graphics send the picture,
other terminals get two pixels per cell as half blocks, and a terminal with
neither gets characters.

## What is and is not here

Here: the real maps, walls with their textures and Doom's peg rules, floors and
ceilings with their flats, the sky, distance lighting, sprites for items,
scenery and monsters, a player that collides with walls and steps, doors, pickups
(health, armor, ammunition), a pistol that kills what it hits, the status bar,
and sound effects played by a program on the system (`aplay`, `paplay` or
`pw-play`, whichever is installed; `--sound off` turns them off).

Not here: monsters that move or attack (they stand where the map puts them and
can be shot), lifts, teleporters, keys that lock doors, other weapons, the
automap, music, saving, and anything from the original game's rules beyond
walking, opening and shooting. Damage and the exit are simple on purpose.

## How it works

| File | |
|---|---|
| `wad.dksh` | the WAD: header, lump directory, finding the file |
| `level.dksh` | a map: vertexes, lines, sectors and the BSP tree, each read with one `bytes.unpack` |
| `textures.dksh` | the palette, light tables, wall textures built from patches, flats, sprites |
| `render.dksh` | the renderer: the BSP tree walked front to back, a column at a time |
| `things.dksh` | which sprite and kind each thing number is |
| `game.dksh` | the player, collision, doors, pickups, shooting |
| `session.dksh` | what the two programs share: opening a map, drawing a frame, the status bar |
| `sound.dksh` | Doom sound lumps written as WAV files and played by a program |
| `doom.dksh` | the terminal version |
| `doom-ffi.dksh` | the window version, calling SDL2 through `ffi` |

Things worth reading in the code: a lump's records are read with a single
`bytes.unpack("<{n}H", ...)` and kept as plain lists; `bytes.len` and not `len`
counts the bytes of binary data; the renderer fills floors per column and shades
them in bands; and `doom-ffi.dksh` calls a C library for a window and keyboard
events, which dksh has no code for, and checks it with `--selftest`, using SDL's
dummy video driver so it needs no screen.

## Testing without a terminal

```sh
dksh examples/doom/doom.dksh --shot frame.pam --keys "wwww"    # play keys, write a picture
dksh examples/doom/doom.dksh --bench 20 --width 160             # time the drawing
dksh examples/doom/doom-ffi.dksh --selftest                     # the SDL path, with no window
tests/doom.sh                                                   # the game's rules (skips without a WAD)
```

`--shot` writes a PAM image (RGBA, `P7`), which most image tools and libraries
read. With `--keys`, each character is a key held for a tenth of a second and `.`
waits.
