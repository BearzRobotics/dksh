# NAME

dksh-language - the dksh scripting language in one page

# DESCRIPTION

The full guide is `docs/language.md` and the grammar is `docs/grammar.ebnf`.
`help NAME` in the shell explains any function, and `help search WORD` finds one.

## Two modes

Expression mode is used inside the parentheses of `if`, `while` and `for`,
after `=` in `var`, `const` and assignments, after `return`, inside `${...}`,
and inside function calls, `[...]` and `{...}`. Everything else is command
mode.

    var x = 5               # declaration
    x += 1                  # assignment
    print(x)                # call: 6
    echo $x                 # command
    if (x > 3) { echo big } # expression in parentheses
    if grep -q x file { }   # a command as condition

The same symbols mean different things: `|` pipes commands (bit or in an
expression), `||` and `&&` run the next command on failure or success (logical
in an expression), `&` runs in the background (bit and).

## Values

null, bool, int, float, string, list `[1, 2]`, map `{a: 1}`, datetime, regex,
functions, classes and enums. Strings: `"..."` expands `$name` and `${expr}`,
`'...'` does not. `${value:.2f}` formats with printf's codes.

## Control flow

`if`/`else`, `while`, `for (x in list)`, `for (i in 0..n)`, `switch`, `break`,
`continue`, labels, `defer`, `try`/`catch`/`finally`. Functions: `fn name(a,
b = 1, ...rest) { return a }`. Arrow functions: `x => x * 2`.

## Running programs

A command that fails stops the script (`set +e` changes that). `$(cmd)` is
its output, `@(cmd)` its lines, `status(cmd)` its status and `capture(cmd)`
a record with `out`, `err` and `status`. A bare `status` (or `status()` in an expression) is the exit status of the last
command, as `$?` is in bash. `cmd |> stage ...` passes records
through stages such as `where`, `sortBy`, `select`, `groupBy` and `count`.

## Data

`json`, `toml`, `yaml`, `xml`, `csv` and `zsv` have `parse`, `load`,
`stringify` and `save`, or `from("csv")` and `to("json")` as stages.

# SEE ALSO

**dksh**(1), **dksh-scripting**(7), `docs/language.md`, `docs/design.md` (which form to use when there are several).
