# Plan: the interpreter

Written 2026-12-07. Both items are done: producers in phase 2 (decision 0001),
speed in phase 6 (decision 0005).

## Owner's direction

- Keep and optimize the tree walker, if that works.
- Scripts' own functions can produce items one at a time.

## Proposal

- Faster variables and calls. Done in phase 6 without numbered slots: see
  decision 0005.
- `yield expr` in a function makes it produce items. Design it together with
  the lazy sequence type.
- Each running producer gets its own stack, and the interpreter switches
  between them. To settle in that design: the collector must scan every such
  stack; the switch is per architecture (x86_64, aarch64); stopping early must
  run `finally` blocks; errors need the call stack across the switch; fork.

No bytecode or VM.
