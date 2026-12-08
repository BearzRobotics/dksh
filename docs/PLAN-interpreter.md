# Plan: the interpreter

Written 2026-12-07.

## Owner's direction

- Keep and optimize the tree walker, if that works.
- Scripts' own functions can produce items one at a time.

## Proposal

- Resolver gives each variable a numbered slot, replacing most name lookups.
  Command-mode `$name`, the prompt and the debugger still need the names.
  Do it before the debugger. Measure `fib(30)` (0.40 s on 2026-12-07,
  ReleaseFast) and a 3,000,000-step loop (0.29 s) before and after.
- `yield expr` in a function makes it produce items. Design it together with
  the lazy sequence type.
- Each running producer gets its own stack, and the interpreter switches
  between them. To settle in that design: the collector must scan every such
  stack; the switch is per architecture (x86_64, aarch64); stopping early must
  run `finally` blocks; errors need the call stack across the switch; fork.

No bytecode or VM.
