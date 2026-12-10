# Pacman

    dksh examples/pacman/pacman.dksh [--level=graphics|screen|text] [--seed=N] [--start=1..20] [--lives=1..9] [--smooth=false]

Eat every dot while four ghosts hunt you. A power pellet turns the ghosts
blue for a while: touch one then and it goes back to its house (200 points,
then 400, 800, 1600 for each more on the same pellet). Each cleared maze starts
the next level, which is faster. An extra life comes at every 10000 points.

It uses `term.level()`: pictures (Kitty graphics, also Ghostty) when the
terminal shows them, with Pacman and the ghosts gliding from cell to cell;
colored cells otherwise; and a text mode (type keys, a line at a time) when
there is no cursor control. `--level` picks a lower level, and
`--smooth=false` turns the gliding off.

## Keys

| key | does |
|---|---|
| arrows, `w` `a` `s` `d`, `h` `j` `k` `l` | steer (the turn is made at the next place you can) |
| `p` | pause |
| `q` or `Esc` | quit |

`Esc` goes back one screen, and quits when there is no screen to go back to:

| where you are | `Esc` | other keys |
|---|---|---|
| the game | quits | `p` pauses, `q` quits |
| the pause screen | goes back to the game | `p` resumes too, `q` quits |
| game over | quits | `r` plays again, `q` quits |
| "terminal too small" | quits | `q` quits |

The screen says which keys do what ("p or Esc  resume").

## The ghosts

Each ghost has its own rule. While they chase:

| ghost | goes for |
|---|---|
| Blinky (red) | Pacman |
| Pinky (pink) | the cell four ahead of Pacman: an ambush |
| Inky (cyan) | twice the way from Blinky to the cell two ahead of Pacman: a flank |
| Clyde (orange) | Pacman, until he is within eight cells; then his corner: he is shy |

Every so often they scatter, each to its own corner (the modes take turns:
30 ticks of scatter, 90 of chase, and so on, the clock stopping while they
are frightened). A frightened ghost chooses its way at random. An eaten ghost
finds its way home as two glowing eyes.

The way is found with a breadth-first search: from the cell a ghost wants to
reach, count the steps to every cell, then step to the neighbour with the
smallest count. `rules.distances()` is that search, in about twenty lines.

## Files

- `pacman.dksh`: the screen, the keys and the loop.
- `rules.dksh`: the rules, the ghosts and the search, with tests
  (`dksh --test examples/pacman/rules.dksh`).
- `ai.dksh`: the player of `--demo`, with tests.
- `maze.txt`: the maze. `#` wall, `.` dot, `o` power pellet, `-` the ghosts'
  door, `@` where Pacman starts, `1` to `4` where the ghosts start. A floor
  cell at both ends of a row is a tunnel. Edit it and run the game: the
  size of the maze is read from the file (the screen needs 2 columns per cell).

## Without a terminal

`--keys="aaw  d"` plays those keys (each lets one tick pass) and prints the
maze; `--seed=7 --demo=200` lets the computer play 200 ticks (`--print-keys`
shows the keys it pressed). The same seed always gives the same game.
