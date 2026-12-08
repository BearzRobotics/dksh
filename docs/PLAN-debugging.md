# Plan: errors, tracing, debugging, flowcharts

Written 2026-12-07. Done: section 1 (except naming `|>` stages) and sections 2
to 5. Section 5 was built with a different drawing from the sketch below: one box
per row with jumps on rails to the right, which cannot overlap whatever the
script does (`src/flowchart.zig`; `tests/flowchart.py` follows the drawn lines
and compares them with the graph and with real runs). For section 2, the codes are listed in
`src/helpdata.zig`, the hints are made in `src/hints.zig`, and `tests/hints.py`
applies each suggested replacement and runs it. `docs/language.md` describes
what was built; the sections below are the plan as written, so "today" and
"known bugs" in them mean 2026-12-07 before phase 1, and both bugs are fixed.
The codes differ from the sketch (an undefined variable is `E0001`).
Still not done: errors in a `|>` stage naming the stage and the item.

## What the owner asked for

- A call stack in errors, the expanded command, a better trace, and a way to
  stop and look around. The owner is learning gdb and lldb.
- An option that draws a flowchart of a program, ASCII or SVG, as a debugging
  aid.
- As in Rust: a short suggested fix for common errors, and a way to read a
  fuller explanation.

Everything below is a proposal for how to do that.

## 1. Errors

- Colored by default (owner, 2026-12-07); plain when `NO_COLOR` is set and not
  empty. Proposed as well: plain when stderr is not a terminal or `TERM=dumb`,
  so logs and pipes get no escape codes.
- Call stack, always shown; the middle is cut when it is very deep. Scripts get
  it as `e.stack`.
- A failed command is shown expanded (`ls /nope`, not `ls $dir`), and an
  uncaught failure exits with the command's status (today: 1).
- Errors in a `|>` stage name the stage and the item.
- Known bugs: imported files show as `././lib.dksh`; a trap handler with the
  wrong parameters is reported at line 1.

## 2. Hints and explanations

    error[E0012]: undefined variable `cont`
     --> a.dksh:3:7
      |
    3 | print(cont)
      |       ^^^^
    help: there is a variable with a similar name: `count`
    more: dksh --explain E0012

- `help:` only when the fix is likely to be right.
- Codes are stable and never reused. Not every error needs one.
- `dksh --explain CODE` and `help CODE` give the cause, a failing example and
  the fixed one. A test runs both examples.
- The text is embedded, with the same source as `help` (PLAN-terminal.md).

## 3. Trace

    + nest.dksh:3 backup: ls /nope

## 4. Debugger

`dksh --debug script.dksh` stops before the first statement; `breakpoint()` in a
script stops there. Without a terminal, `breakpoint()` does nothing.

Commands are those gdb and lldb share, so practice carries over:

| Command | Does |
|---|---|
| `b FILE:LINE`, `b NAME` | set a breakpoint |
| `s`, `n`, `finish`, `c` | step in, step over, step out, continue |
| `bt`, `frame N` | stack, choose a frame |
| `p EXPR` | print; assignment changes the variable |
| `list`, `info locals`, `q` | source, variables, quit |
| `shell CMD` | run a command |

Done 2026-12-08 (`src/debug.zig`); `docs/language.md` is the reference.

- The interpreter calls the debugger before each statement when `Interp.debug`
  is set. It records the scope and place at each call depth, which is what `bt`,
  `frame` and `p` read.
- Forked parts (`$( )`, `|` stages, `subshell`, `&`) do not stop, and say so:
  parent and child would both read the terminal. Debugging them would need one
  process to own the terminal and talk to the others; not planned.
- An uncaught error is inspected after unwinding: the scopes are kept, but
  `defer` and `finally` have run. Stopping before them would mean knowing at
  the raise whether anything catches the error.
- Not done: conditional breakpoints, watchpoints, a return value from
  `finish`, line editing at the `(dksh)` prompt.

## 5. Flowchart

    dksh --flowchart script.dksh              ASCII on stdout
    dksh --flowchart=svg script.dksh > x.svg

One chart for the top level and one per function. Nothing is run. dksh lays out
both itself, with no outside program.

    fn deploy(dir)
          |
    < exists(dir)? >--- no ---> [ error("missing") ]
          | yes
    [ cp -r $dir /srv ]
          |
       (return)

## Order (agreed by the owner, 2026-12-07)

After step 1 of PLAN-stages.md:

1. Call stack, expanded command, exit status, trace, the two bugs.
2. Then streaming and the stages, which report errors through it.
3. Debugger.
4. Hints and `--explain`, growing as errors are met.
5. Flowchart.
