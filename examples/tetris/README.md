# Tetris

    dksh examples/tetris/tetris.dksh [--level=graphics|screen|text] [--seed=N] [--start=1..15]

It uses `term.level()`: pictures (Kitty graphics, also Ghostty) when the
terminal shows them, colored cells otherwise, and a text mode (type keys, a
line at a time) when there is no cursor control. `--level` picks a lower level.

Keys: `a`/`d` or arrows or `h`/`l` move, `w`/`k`/up/`x` turn, `z` turns back,
`s`/`j`/down drops a row, space drops all the way, `c` holds, `p` pauses, `q` or Esc quits. Esc goes back one step: from the pause page it resumes the game, and from the game (or the game-over page) it quits.

Files: `tetris.dksh` (screen and loop), `rules.dksh` (the rules, with tests),
`ai.dksh` (the player of `--demo`, with tests). Run the tests with
`dksh --test examples/tetris/rules.dksh`.

Without a terminal: `--keys="aaw  d"` plays those keys and prints the board;
`--seed=7 --demo=40` lets the computer play 40 pieces (`--print-keys` shows
the keys it pressed). The same seed always gives the same pieces.
