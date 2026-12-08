# 0001: producers (`yield`) and sequences

2026-12-07. Phase 2 of the roadmap. The owner wants scripts' own functions to
produce items one at a time, and the tree walker kept.

## Model

A function whose body has `yield` is a producer. Calling it binds the
arguments and returns a **sequence**; the body runs only as items are asked for.
A sequence is used once, by `for` or `collect`; `map` and `filter` wrap one in
another that is still lazy. There is no manual `next()`.

Because only `for` and `collect` ask for items, and both always finish or stop
the sequence before they are left, **a half-run producer can never be
abandoned**. No finalizers are needed.

## Stacks

Each started producer has its own stack and the interpreter switches between
them (`src/coro.zig`): a few instructions per architecture, x86_64 and aarch64,
saving the callee-saved registers and the stack pointer. No libc, no threads.

- 8 MiB reserved per stack, the usual size of the main stack, so what works in
  an ordinary function works in a producer. Only touched pages use memory.
- A 64 KiB guard below it, with no access.
- A few finished stacks are kept for reuse.
- A producer counts toward the call depth limit, so recursion through producers
  ends in the ordinary "stack overflow" error, not in a crash.

## Garbage collector

The collector is conservative. Every stack that has not finished is a root: the
running one from the current stack pointer, every other one from its saved
pointer, where the switch left the registers. This is safe to do
unconditionally because no producer can be abandoned.

## Stopping early

`break`, `return`, an error or `exit` in the consumer resumes the producer once
with a stop flag. Its `yield` then behaves like `return`, so `finally` blocks run
and `catch` does not see it. `yield` while stopping is an error. An error raised
by that cleanup replaces the one that stopped the loop, as in `finally`.

## Errors

An error inside a producer reaches the consumer like one from a call. While a
producer runs, its frame is on the call stack, above the consumer's.

## Fork

`subshell`, `$( )` and pipeline stages fork; the child has a copy of every stack
and ends with `exit`, so it never switches back into the parent's code. `yield`
inside `subshell` is rejected by the parser. A sequence already in use cannot be
used again, in the child either.

## Limits

- A producer cannot be run as a command (`name` alone or in a `|` pipeline);
  it gives values, not output.
- At most 600 `map`/`filter` layers on one sequence.
