# Modules and tools

## debug
- kind: group
- usage: debug.NAME(...)
- summary: Find out what a script is doing.

A group of tools for finding out what a script is doing: pause it in the debugger, see which step of a pipeline failed, and look at how much memory it uses.

The functions are listed below; help debug.NAME explains one, for example help debug.breakpoint. To watch a whole run without changing the script, see help trace and help debugger.

### Example
```dksh
var last = status(false | true)
print("steps ended with ${debug.pipeStatus()}\n")
```
```output
steps ended with [1, 0]
```

## flow
- kind: group
- usage: flow.NAME(...)
- summary: Retry, wait and time out, for scripts that run unattended.

A group for scripts that run with nobody watching, where something may fail for a moment or take far too long:
    flow.retry     try something again when it fails
    flow.waitFor   keep checking until something is ready
    flow.timeout   give up when something takes too long

Each one takes a function (a piece of code you pass along, written with fn) and runs it for you. help flow.retry and the others explain the settings.

### Example
```dksh
var answer = flow.retry(3, fn() {
    return 42
})
print("${answer}\n")
```
```output
42
```

### Example: giving up on a slow step
```dksh
try {
    flow.timeout(0.1, fn() {
        sleep(5)
    })
} catch (e) {
    print("${e.message}\n")
}
```
```output
timed out after 0.1 seconds
```

## module
- kind: group
- usage: module.NAME(...)
- summary: What a module tells the shell about itself.

A module is a .dksh file of functions that you load with import (help modules). This group is for what a module tells the shell about itself, so that people can look it up with help.

It has one function, module.help.

### Example
```dksh
module.help({name: "greet", summary: "Say hello.", usage: "greet(name)"})
help greet
```
```output
greet (function)

    greet(name)

Say hello.
```

## module.help
- kind: function
- usage: module.help({name, summary, usage, details, example, kind})
- summary: Register help for a function or command a module added.

Lets people type help and the name of a function you wrote, as for dksh's own. Call it once per name, in the module or your startup file.

It takes one map (a set of named values); name and summary are needed, and every value is text.

### Arguments
    name      greet or journal.read (at most one dot)
    summary   one line saying what it does
    usage     how to write the call (default: the name)
    details   a longer explanation (default: none)
    example   a short script that shows it (default: none)
    kind      "function" (default), "command" or "group"

### Returns
    Nothing (null).

journal.read is listed under the journal group; a name with no group is under Custom builtin. A command or group name cannot have a dot.

A name dksh uses itself, a missing name or summary, or an unknown key is an error. Registering again replaces the text.

More: man dksh-language.

### Example
```dksh
module.help({name: "greet", summary: "Say hello.", usage: "greet(name)"})
var page = $(help greet)
print("${"Say hello." in page}\n")
```
```output
true
```

## testing
- kind: group
- usage: testing.NAME(...)
- summary: Checks and report lines for tests: eq, throws, skip, temporary files, snapshots, bench and garbage-collector checks.

A group for checking that your code does what you expect. The checks (testing.eq, testing.ne, testing.throws, testing.approx, testing.matches) stop with an error that shows the values when something is wrong. There are also helpers for tests: skipping, temporary environment variables, saved snapshots, timing, and report lines such as PASSED: and FAILED:.

They work in any script. They are most useful in test blocks, which dksh --test runs (help test). Temporary files for tests are made with file.tempDir() and file.tempFile(), and the memory checks are debug.noLeak and debug.gcStress. help testing.NAME explains one.

### Example
```dksh
fn double(n) {
    return n * 2
}

testing.eq(double(4), 8)
testing.passed("double works")
```
```output
PASSED: double works
```

## cli
- kind: group
- usage: cli.NAME(...)
- summary: Script arguments.

A group for the words typed after your script's name, such as --times 3 Ann in dksh greet.dksh --times 3 Ann. These words are called the script's arguments.

It has one function, cli.parse, which reads them for you. help cli.parse explains it.

### Example
```dksh
var opts = cli.parse({
    times: {default: 1, help: "how many times"},
}, {args: ["--times", "2", "Ann"]})
print("${opts.times} ${opts.args}\n")
```
```output
2 ["Ann"]
```

## testing.passed
- kind: function
- usage: testing.passed(message)
- summary: Print `PASSED: message` on standard output, the label green.

Print a line that reports success, such as for your own test script. The line is PASSED: message on standard output (where print writes), with the label in green. It does not check anything: use testing.eq or assert for that.

### Arguments
    message   what worked; more values may follow

### Returns
    Nothing (null).


The label is colored only when standard output is a terminal, NO_COLOR is empty and TERM is not dumb.
Several arguments are joined with spaces, as print does.

### Example
```dksh
testing.passed("parser works")
```
```output
PASSED: parser works
```

## testing.failed
- kind: function
- usage: testing.failed(message)
- summary: Print `FAILED: message` on standard output, the label red.

Print a line that reports a failure. The line is FAILED: message on standard output (where print writes), with the label in red. It only prints: the script goes on and no error is raised.

### Arguments
    message   what did not work; more values may follow

### Returns
    Nothing (null).


The label is colored only when standard output is a terminal, NO_COLOR is empty and TERM is not dumb.
Several arguments are joined with spaces, as print does.

### Example
```dksh
testing.failed("parser works")
```
```output
FAILED: parser works
```

### Example: reporting either result
```dksh
var total = 2 + 2
if (total == 5) {
    testing.passed("adding")
} else {
    testing.failed("adding: got", total)
}
```
```output
FAILED: adding: got 4
```

## testing.section
- kind: function
- usage: testing.section(title)
- summary: Print a bold heading `== title ==` on standard output.

Print a heading so that the report lines of a test script are easier to read. The line printed is == title == on standard output, in bold only when standard output is a terminal, NO_COLOR is empty and TERM is not dumb.

### Arguments
    title   the heading text; more values may follow, joined with spaces

### Returns
    Nothing (null).

### Example
```dksh
testing.section("parsing")
testing.passed("reads a number")
```
```output
== parsing ==
PASSED: reads a number
```

## testing.eq
- kind: function
- usage: testing.eq(actual, expected, message = null)
- summary: Fail unless the two values are equal, and show both.

The check to use in tests: it fails unless two values are equal (==), and shows both.

### Arguments
    actual     what your code gave
    expected   what it should have given
    message    optional; replaces the name testing.eq in the error

### Returns
    Nothing (null) when they are equal. When they are not, it raises an error instead.

For lists and records it also says where they first differ.
More: man dksh-language.

### Example
```dksh
var total = 2 + 2
testing.eq(total, 4)
print("ok\n")
```
```output
ok
```

### Example: what a failed check says
```dksh
try {
    testing.eq([1, [2, 3]], [1, [2, 4]])
} catch (e) {
    print("${e.message}\n")
}
```
```output
testing.eq: expected [1, [2, 4]], got [1, [2, 3]]
  at [1][1]: expected 4, got 3
```

## testing.ne
- kind: function
- usage: testing.ne(actual, other, message = null)
- summary: Fail when the two values are equal.

The opposite of testing.eq: check that two values are NOT the same. Use it when a change must have happened, such as a new name being different from the old one.

### Arguments
    actual    what your code gave
    other     the value it must differ from
    message   optional; replaces the name testing.ne in the error

### Returns
    Nothing (null) when they differ. When they are equal, it raises an error that shows the value.

### Example
```dksh
testing.ne("new.txt", "old.txt")
print("they differ\n")
```
```output
they differ
```

### Example: when the two are the same
```dksh
try {
    testing.ne(3, 3)
} catch (e) {
    print("${e.message}\n")
}
```
```output
testing.ne: the values are equal: 3
```

## testing.throws
- kind: function
- usage: testing.throws(fn, pattern = null)
- summary: Fail unless `fn` raises an error; return its message.

A plain string is checked as text, not as a pattern.

### Arguments
    fn        the function with the code to try
    pattern   text the error message must contain, or a regex(...) value that matches it (default null: any message will do)

### Returns
    The message of the error fn raised, as text. When the check fails, it raises its own error instead.

The check fails when fn returns normally. An exit inside fn is not caught: it ends the whole script.

### Example
```dksh
var msg = testing.throws(fn() {
    error("disk full")
}, "full")
print("${msg}\n")
```
```output
disk full
```

### Example: a check that fails because nothing went wrong
```dksh
try {
    testing.throws(fn() {
        return 1
    })
} catch (e) {
    print("${e.message}\n")
}
```
```output
testing.throws: the function returned 1 and raised no error
```

## testing.approx
- kind: function
- usage: testing.approx(a, b, eps = 1e-9)
- summary: Fail unless two numbers differ by at most `eps`.

Check that two numbers are nearly equal. Numbers with a fraction are stored with tiny rounding errors, so 0.1 + 0.2 is not exactly 0.3; use this instead of testing.eq for them.

### Arguments
    a     the first number
    b     the second number
    eps   how far apart they may be (default 1e-9)

### Returns
    Nothing (null) when they are close enough. Otherwise it raises an error that shows the values.

The difference is the plain distance between them (absolute), not a percentage.

Both must be numbers, and eps must not be negative.

### Example
```dksh
testing.approx(0.1 + 0.2, 0.3)
print("close\n")
```
```output
close
```

### Example: allowing a bigger difference
```dksh
testing.approx(3.14, 3.14159, 0.01)
print("close enough\n")
```
```output
close enough
```

## testing.matches
- kind: function
- usage: testing.matches(s, pattern)
- summary: Fail unless the string matches the regex.

Check that text has a certain shape, such as a version number or a date.

### Arguments
    s         the text to check
    pattern   a regex, or a string used as one

### Returns
    Nothing (null) when the pattern is found in s. Otherwise it raises an error that shows both.

pattern is a regex (a way to describe a shape of text: ^ "at the start", \d "a digit", + "one or more"), or a string taken as one. Use single quotes, which keep the backslashes.

See help regex.

### Example
```dksh
testing.matches("v1.2.3", '^v\d+')
print("matches\n")
```
```output
matches
```

### Example: when it does not match
```dksh
try {
    testing.matches("latest", '^v\d+')
} catch (e) {
    print("${e.message}\n")
}
```
```output
testing.matches: "latest" does not match "^v\d+"
```

## testing.skip
- kind: function
- usage: testing.skip(reason)
- summary: End the running test as skipped.

Leave a test out on purpose, for example with no network, instead of letting it fail.

### Arguments
    reason   text saying why the test is left out

### Returns
    It never returns: the test block ends at this call. Outside a test it raises an error.

It only works inside a test block run with dksh --test (help test), which prints skip name (reason) and counts the test as skipped, not failed. Anywhere else it is an error.

### Example
```dksh
file.write("net_test.dksh", '
test "download" {
    testing.skip("no network")
}
')
var me = sys.exe()
$me --test net_test.dksh
```
```output
skip download (no network)
0 passed, 0 failed, 1 skipped
```

## testing.env
- kind: function
- usage: testing.env(map, fn)
- summary: Run `fn` with environment variables set, then put them back.

Runs a function with environment variables set (named settings programs read, such as HOME), then puts them back.

### Arguments
    map   a map of variable names to values: text sets the variable, null removes it for the time being
    fn    the function to run with them

### Returns
    What fn returns (null when fn returns nothing).

The variables are restored even after an error.
More: man dksh-language.

### Example
```dksh
testing.env({GREETING: "hi"}, fn() {
    print("${env.GREETING}\n")
})
print("${env.GREETING}\n")
```
```output
hi
null
```

### Example: using the result
```dksh
var name = testing.env({USER: "tester"}, fn() {
    return env.USER
})
print("${name}\n")
```
```output
tester
```

## testing.snapshot
- kind: function
- usage: testing.snapshot(name, value)
- summary: Compare a value with the text saved in snapshots/NAME.snap.

The value is saved as snapshots/NAME.snap beside the script (text as it is, other values as JSON).

### Arguments
    name    a plain file name for the snapshot
    value   the value to save and compare

### Returns
    Nothing (null) when the snapshot matches, is first written or is replaced. A difference raises an error.

The first run writes the file, passes and prints a NOTE. Later runs compare: a difference is an error showing the changed lines. If the change is wanted, setting the environment variable DKSH_UPDATE (to anything but empty, such as 1) replaces the snapshot.

More: man dksh-language.

### Example
```dksh
testing.snapshot("greeting", "hello\n")
testing.snapshot("greeting", "hello\n")
```
```output
NOTE: snapshot greeting written
```

## testing.bench
- kind: function
- usage: testing.bench(fn, {runs: 10, warmup: 1})
- summary: Time `fn`: `{min, median, mean, max, runs}` in seconds.

Time how long a piece of code takes, by running it several times.

### Arguments
    fn   the function to time; it takes no arguments

### Settings
    runs     how many times to run it and measure, a whole number, at least 1 (default 10)
    warmup   calls made first that are not counted, 0 or more (default 1)

### Returns
    A map (a set of named values); the times are floats in seconds for one call:
    min       the fastest run
    median    the middle one
    mean      the average
    max       the slowest
    runs      how many runs were measured, a whole number

### Example
```dksh
var t = testing.bench(fn() {
    var sum = 0
    for (i in 0..1000) {
        sum += i
    }
}, {runs: 5})
print("${t.runs} ${t.min <= t.median && t.median <= t.max}\n")
```
```output
5 true
```

## cli.parse
- kind: function
- usage: cli.parse(options, settings = {})
- summary: Read the options typed after a script's name, such as --times 3.

Words typed after a script's name are its arguments, as in dksh greet.dksh --times 3 Ann. One starting with a dash is an option. You list the options you accept, and cli.parse reads what was typed.

### Arguments
    options    a map naming each option the script accepts
    settings   optional: a map of the settings below

### Settings
    about      a line of text shown under the usage line (default: none)
    name       the program name in the usage (default: the script's file name)
    args       a list of text read instead of what was typed, to try things out (default: the script's arguments)
    commands   subcommands, such as {add: {help: "add a file", options: {...}}}; each may have help, about and options

### Returns
    A map (a set of named values), called opts here, with one value for each option you listed, under the name you gave it:
    a switch is true or false; "count" a whole number; a number option a number; "datetime" a date and time; text options text; "list" a list of text.
    An option not typed has its default. With no default: a switch is false, a count 0, a list [], and the others null.
    opts.args holds the words that are not options, as text, in order. It is [] once you declare a positional option: the words go to that.
    opts.debug is true when -d or --debug was typed, otherwise false.
    opts.command, only with commands, is the name of the command typed; that command's options are in the map too.
    It does not return after --help or a mistake in the arguments: the script ends.

Each option is described by a map. Its default decides its kind: false is a switch, 1 a whole number, 1.5 a decimal, "x" text. type: may name it instead: "bool", "int", "float", "string", "list" (may be typed again and again), "datetime" or "count".

An option's map may also hold help, short (one or two characters, as -t or -if), required, choices, positional: true (a word with no --name), and named: true (a word typed name=value, like dd if=a of=b). dryRun is typed --dry-run.

Type "count" adds up a switch typed again and again (-vvv). env: "NAME" takes the value from that environment variable when it was not typed. --no-NAME turns a switch off.

The usage line shows the words that are not options as [args...].

After a bare --, every word is a plain word, even one that starts with a dash.

Two options come free, and you may not declare your own help, debug or args, nor use -h or -d:

    -h, --help    prints the usage and the list of your options (with their help text, defaults and choices; a switch, an empty text and an empty list show no default) on standard output, then ends the script with status 0. Your script never sees it.
    -d, --debug   only sets opts.debug to true (false otherwise). It turns nothing on by itself: test it in your script, as in if (opts.debug) { print("more detail\n") }. What debug output is, is up to you.

A wrong argument (an unknown option, a missing value, a value not in choices, a missing required one) prints a message and a hint to try --help on standard error and ends the script with status 2: try cannot catch it.

With commands, for a script typed as tool add FILE, one of the commands must be typed; --help lists them.

More: man dksh-language.

### Example
```dksh
var opts = cli.parse({
    times: {short: "t", default: 1, help: "how many times"},
}, {args: ["-t", "2", "Ann"]})

for (name in opts.args) {
    for (i in 0..opts.times) {
        print("hello ${name}\n")
    }
}
```
```output
hello Ann
hello Ann
```

### Example: words typed name=value, as dd takes if= and of=
```dksh
var opts = cli.parse({
    input: {named: true, required: true, help: "file to read"},
    of: {named: true, default: "-", help: "file to write"},
}, {args: ["of=out.bin", "input=in.bin"]})

print("${opts.input} ${opts.of}\n")
```
```output
in.bin out.bin
```

## modules
- kind: topic
- summary: Splitting a program into files.
- aliases: import, pub

You can split a program into files and load one from another with import. A loaded file is a module. Only what it marks with pub (public) is visible.

    import "./name" as n

This reads name.dksh, or name/main.dksh, next to the importing file, whatever folder you are in. n.two() then calls its function two. A path with a / works the same way.

pub marks a function or a constant. Using a name that is not pub is an error that names it (`hidden` is not `pub` in module n). A module that is not found is an error that lists the folders it looked in.

A name without a / (import "utils" as u) is a library, installed for use anywhere, looked for in ~/.local/share/dksh/lib and the system's dksh/lib folders, not next to your file.

More: man dksh-modules.

Top-level code in a module runs once, when it is first imported. import needs as. A pub value must be const: pub var is an error. A field of a module cannot be assigned: m.K = 3 is an error.

### Example
```dksh
file.write("greetings.dksh", '
pub fn hello(name) {
    return "hello ${name}"
}
')
import "./greetings" as greetings
print("${greetings.hello("Ann")}\n")
```
```output
hello Ann
```

## descriptions
- kind: topic
- summary: How dksh gets records from a program.

Commands print text for people. Many can also print JSON (a text format for data). A description file tells dksh which options ask for it, so |> gets records: ls |> where(.size > 1000).

It is structured/NAME.json under ~/.local/share (or $XDG_DATA_HOME, or $XDG_DATA_DIRS):
    {"version": 1, "command": "NAME", "identify": ["--json"],
     "json_args": ["--json"]}

    version     must be 1
    command     the program's name, as in the file name
    json_args   the options that switch JSON on
    identify    optional: text NAME --help must contain
dksh ships many for system tools. Without one, |> gets lines of text.

More: man dksh-descriptions.

### Example
```dksh
mkdir -p data/structured
file.write("data/structured/pet.json", '
{"version": 1, "command": "pet", "json_args": ["--json"]}
')
file.write("pet", '#!/bin/sh
echo "{\"name\": \"Rex\"}"
')
chmod +x pet
env.XDG_DATA_HOME = cwd() + "/data"
env.PATH = cwd() + ":" + env.PATH
pet |> map(.name)
```
```output
Rex
```

## test
- kind: topic
- summary: Test blocks and dksh --test.

A test is a named block that checks something, at the top level of a file:

    test "adds two numbers" {
        assert(add(1, 2) == 3)
    }

It runs only with dksh --test file, which skips the file's other statements (but keeps functions and variables) and reports each block. See help testing for more checks. --filter=TEXT picks tests by name. A failing test shows its line, and dksh --test ends with status 1 when any test fails, so a script or CI can use it. A normal run of the file ignores the test blocks.

More: man dksh-scripting.

### Example
```dksh
file.write("math.dksh", '
fn add(a, b) {
    return a + b
}

test "adds" {
    testing.eq(add(1, 2), 3)
}
')
var me = sys.exe()
$me --test math.dksh
```
```output
ok   adds
1 passed, 0 failed
```

## lsp
- kind: topic
- summary: Editor support: dksh --lsp.
- aliases: --lsp, editor

LSP (Language Server Protocol) is how editors get help for a language. dksh --lsp is that helper; your editor starts it, and nothing in your file is run. Setup for Neovim, Helix and VS Code is in editors/ in the dksh source.

An editor gets:
    the errors and warnings of dksh -n, and checks of imports and calls
    completion, hover and help for arguments
    go to definition, references and symbols
    quick fixes for dropped names, and formatting

A file over 4 MiB, or over 1024 open documents, is not followed.

If it does not start: dksh must be on the editor's PATH (run dksh --version in its terminal). The editor's language server log shows why.
More: man dksh.

### Example
```dksh
# the editor runs "dksh --lsp"; -n shows the same errors from a command line
file.write("typo.dksh", 'print("hi\n")
')
var me = sys.exe()
$me -n typo.dksh
print("no mistakes\n")
```
```output
no mistakes
```

## flowchart
- kind: topic
- summary: Drawing a script: dksh --flowchart.
- aliases: --flowchart, flowcharts

Draws the paths through a script without running it:
    dksh --flowchart script.dksh

  --flowchart=ascii|svg|edges   text (default), a drawing, or lines of calls
  --function=NAME               only that function or Class.method
  --ratio=W:H, --columns=N      shape of the svg
  --calls=on|off|numbers        calls between functions (with svg or edges only)

[ ] step, < > choice, ( ) start or end.

The script is not run. A name for --function that is not there is an error that lists the functions the script has.
More: man dksh(1).

### Example
```dksh
file.write("hi.dksh", 'print("hi\n")
')
var me = sys.exe()
$me --flowchart hi.dksh
```
```output
== top level
   ( start )
      |
1  [ print("hi\n") ]
      |
   ( end )
```
