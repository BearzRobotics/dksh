# 0005: Cheaper scopes instead of numbered slots

2026-12-08. Phase 6.

## Context

PLAN-interpreter.md proposed that the resolver give each variable a numbered
slot. A profile showed the time per call going to three things: looking names up
through a hash table per scope, allocating those tables, and, for methods,
allocations and string comparisons that were not needed at all.

## Decision

Keep finding variables by name, and make that cheap.

- A scope holds its first three names in itself and searches them in order; a
  scope with more than twelve builds an index.
- A block that declares nothing runs in its parent's scope.
- `obj.method()` calls the method without making a bound copy first.
- Up to four arguments to a script function stay on the stack.
- Built-in functions are found through a table built at compile time.

Numbered slots were not added. A name here can come to mean another variable
while the program runs: a closure made above a `var` in the same block sees the
new variable once it exists (`tests/spec/scoping.dksh`), and `source`, the
prompt and `$name` all add or find names at run time. Slots would need the
resolver to reproduce all of that exactly, and the debugger needs the names
anyway. After this change, looking up names is 14 to 26 percent of the
instructions in the benchmarks, which bounds what slots could still gain.

## Results (x86_64, ReleaseFast, best of five)

| Benchmark | Before | After |
|---|---|---|
| `fib(30)` | 0.42 s | 0.33 s |
| 3,000,000-step loop | 0.29 s, 52 MB | 0.25 s, 3 MB |
| 1,000,000 method calls | 0.28 s | 0.18 s |
| 2,000,000 built-in calls | 0.20 s | 0.16 s |
| Startup | 0.68 ms | 0.69 ms |

`tests/diff_scopes.py OLD NEW` compares two builds on random programs full of
shadowing, closures and late declarations.
