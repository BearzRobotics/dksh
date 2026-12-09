# Advanced scripting with dksh

This guide is for when a script grows past a screen: it takes options, reads
files, calls programs, must clean up after itself, and has to be trusted to run
at 3 a.m. It assumes you have read the first pages of [the language
reference](language.md) and know what `var`, `fn` and `if (...)` look like.

Every script here was run to make this page. What follows an example is what
dksh printed. Examples that cannot be run unattended say so in their source;
`tests/docs.py` lists them.

If you know Python and not bash: dksh scripts read like C or JavaScript, and
the shell part is the same as everywhere. Comments start with `#`, not `//`.

## Contents

1. [The shape of a script](#the-shape-of-a-script)
2. [Modules](#modules)
3. [Failure: what stops a script](#failure-what-stops-a-script)
4. [Error classes and cleanup](#error-classes-and-cleanup)
5. [Producers and lazy data](#producers-and-lazy-data)
6. [Records from programs](#records-from-programs)
7. [Data formats](#data-formats)
8. [Running programs](#running-programs)
9. [Signals and traps](#signals-and-traps)
10. [Jobs](#jobs)
11. [Tests](#tests)
12. [Debugging](#debugging)
13. [Speed and memory](#speed-and-memory)
14. [Portability](#portability)
15. [Patterns and mistakes](#patterns-and-mistakes)

## The shape of a script

A larger script has the same parts, in the same order: a first line that names
the interpreter, a comment saying what it does, its options, checks of its
input, the work, and the report. This one counts the levels in some log files.
First the data:

```text file=logs/a.log
2026-12-01 INFO started
2026-12-01 WARN disk 91%
2026-12-01 ERROR db timeout
2026-12-02 INFO started
2026-12-02 ERROR db timeout
```

```text file=logs/b.log
2026-12-03 INFO started
2026-12-03 ERROR cache miss
bad line
```

And the script:

```dksh file=logsum.dksh
#!/usr/bin/env dksh
# logsum [-n N] [--json] DIR: count the levels in the .log files of DIR.

const opts = cli.parse({
    top:  {short: "n", default: 2, type: "int", help: "how many error messages to list"},
    json: {short: "j", default: false, type: "bool", help: "print JSON instead of text"},
}, {about: "Count log levels.", name: "logsum"})

if (len(opts.args) != 1) {
    printErr("logsum: give one directory (see --help)")
    exit(2)
}
const dir = opts.args[0]
if (!isDir(dir)) {
    printErr("logsum: ${dir} is not a directory")
    exit(2)
}

class Tally {
    var levels = {}
    var errors = {}
    var skipped = 0

    fn add(line) {
        var words = split(line, " ")
        if (len(words) < 3) { error("not a log line: ${line}") }
        var level = words[1]
        var message = join(words[2..], " ")
        self.levels[level] = (self.levels[level] orelse 0) + 1
        if (level == "ERROR") {
            self.errors[message] = (self.errors[message] orelse 0) + 1
        }
    }
}

var tally = Tally()
for (file in glob(path.join(dir, "*.log"))) {
    for (line in readLines(file)) {
        try {
            tally.add(line)
        } catch (e) {
            tally.skipped += 1
        }
    }
}

if (opts.json) {
    print(json.stringify({levels: tally.levels, skipped: tally.skipped}))
    exit(0)
}
for (level in sort(keys(tally.levels))) {
    print("${level:-6} ${tally.levels[level]:3}")
}
var messages = sort(keys(tally.errors))
for (message in messages[0..math.min(opts.top, len(messages))]) {
    print("  ${tally.errors[message]}x ${message}")
}
print("skipped ${tally.skipped}")
```

```sh run
dksh logsum.dksh logs
```

```output
ERROR    3
INFO     3
WARN     1
  1x cache miss
  2x db timeout
skipped 1
```

Every script that calls `cli.parse` gets `--help` and `-h`, and `--debug` and
`-d`. Your own options cannot use those letters.

```sh run
dksh logsum.dksh --help
echo "status $?"
dksh logsum.dksh --json -n 1 logs
dksh logsum.dksh
echo "status $?"
```

```output
Usage: logsum [options] [args...]

Count log levels.

Options:
  -n, --top NUMBER  how many error messages to list (default: 2)
  -j, --json        print JSON instead of text
  -h, --help        show this help and exit
  -d, --debug       turn on debug output
status 0
{"levels":{"INFO":3,"WARN":1,"ERROR":3},"skipped":1}
logsum: give one directory (see --help)
status 2
```

Things to copy from it:

- **The first line.** `#!/usr/bin/env dksh` finds dksh on `PATH`. Make the file
  executable with `chmod +x` and run it as `./logsum.dksh`.
- **Check input first,** and exit with status 2 for a usage mistake. The
  [exit status table](shell.md#exit-statuses) lists what dksh uses.
- **Error messages go to standard error** with `printErr`, so a pipe of the
  script's output stays clean.
- **A class holds state** that several functions share. Fields are declared
  with `var`; methods use `self`.
- **`try` around one bad item** keeps one bad line from ending the run.
- **`const`** for what never changes: assigning to it is an error (E0006), found
  before anything runs, also by `-n`.

Check a script without running it:

```sh run
dksh -n logsum.dksh && echo "no problems found"
```

```output
no problems found
```

`-n` reports syntax errors, undeclared names and warnings.

## Modules

Put code you use twice in a file of its own and `import` it. A module shows
only what it marks `pub`; everything else is private to the file.

```dksh file=lib/log.dksh
# lib/log.dksh: a small logger.
const names = {debug: 0, info: 1, warn: 2}
var threshold = 1

pub fn setLevel(name) { threshold = names[name] }

pub fn log(level, message) {
    if (names[level] >= threshold) {
        printErr("[${level}] ${message}")
    }
}

pub class Timer {
    var started = null
    fn init() { self.started = time.now() }
    fn seconds() { return time.now() - self.started }
}
```

```dksh run
import "lib/log" as log

log.log("debug", "hidden: the level is info")
log.log("info", "shown")
log.setLevel("debug")
log.log("debug", "shown now")

var t = log.Timer()
print(t.seconds() >= 0.0)
```

```output
[info] shown
[debug] shown now
true
```

A path with a `/` is looked up from the importing file's folder. A module runs
once, however many files import it, and nobody outside can change its
variables, only call its `pub` functions. Asking for a private name is an error:

```dksh run status=1
import "lib/log" as log
print(log.names)
```

```output
error: `names` is not `pub` in module log
 --> _example.dksh:2:7
  |
2 | print(log.names)
  |       ^^^^^^^^^
```

A bare name (`import "util" as u`) is searched in `$XDG_DATA_HOME/dksh/lib`
(default `~/.local/share/dksh/lib`), then `/usr/local/share/dksh/lib`, then
`/usr/share/dksh/lib`. That is where to install a library for every script of
a user or a machine. The file may be `util`, `util.dksh` or `util/main.dksh`.

```dksh file=data/dksh/lib/util.dksh
pub fn shout(s) { return upper(s) + "!" }
```

```dksh run
import "util" as u
print(u.shout("hello"))
```

```output
HELLO!
```

`sys.scriptDir()` is the folder of the file the call is written in, which is
how a script finds the files that ship next to it:

```dksh
const here = sys.scriptDir()
const template = path.join(here, "templates", "report.txt")
```

Keep modules free of work at the top level except declarations. A module that
prints or runs commands when imported surprises whoever imports it.

## Failure: what stops a script

This is the part to get right. In a script:

- **A command that fails stops the script**, with its call stack, unless you
  handle it. That includes a command that cannot be found.
- **A mistake in the code** (`error()`, a type error, an index out of range)
  stops the script, wherever it happens.
- **A command whose failure you look at** does not stop it. You look at it by
  using it as a condition, or with `||`, `&&`, `!`, `status()` or `capture()`.

The default is on purpose. A script that carries on after a failed `cd` or
`mkdir` does the next thing in the wrong place.

```dksh run status=1
echo "before"
false
echo "never printed"
```

```output
before
error: command failed with status 1: false
 --> _example.dksh:2:1
  |
2 | false
  | ^^^^^
```

The five ways to look at a failure:

```dksh run
# 1. as a condition
if grep -q needle /etc/hostname { print("found") } else { print("not found") }

# 2. with || and &&
test -d /nowhere || echo "no such folder"
test -d / && echo "a folder"

# 3. negated
if ! test -e /nowhere { print("missing") }

# 4. as a number
var rc = status(sh -c "exit 4")
print("status", rc)

# 5. with all of it
var r = capture(sh -c 'echo out; echo err >&2; exit 3')
print(r.status, r.out, r.err)
```

```output
not found
no such folder
a folder
missing
status 4
3 out err
```

After `||` and `&&` you can write a command, a call, or `break`, `continue`
or `return`:

```dksh run status=1
test -d /nowhere || echo "no such folder"
test -d /nowhere || print("also no such folder")
test -d /nowhere || printErr("giving up")
test -d /nowhere || exit(1)
print("not reached")
```

```output
no such folder
also no such folder
giving up
```

A call counts as success, so `cmd || print("x")` handles the failure: the
script goes on. `error("x")` raises as it always does. `break`, `continue` and
`return` leave the loop or function, and end the list, so they come last. A
declaration, an `if`, a loop or an assignment cannot follow `&&` or `||`; the
error says to use an `if`.

### A command that is not found

A missing command is an ordinary failed command with status 127 (126 when it
exists and cannot be run). Handle it like any other:

```dksh run
nosuchprogram 2>/dev/null || echo "not installed, carrying on"
var rc = status(nosuchprogram 2>/dev/null)
print(rc)
try {
    nosuchprogram 2>/dev/null
} catch (e: CommandError) {
    print("caught", e.status, e.argv)
}
```

```output
not installed, carrying on
127
caught 127 ["nosuchprogram"]
```

The message "command not found" is still written, to the command's standard
error, so a typo does not go unnoticed. `2>/dev/null` silences it for the one
command.

### Carrying on after failures

`set +e` stops the stopping, from that line on, and `set -e` starts it again.
`dksh +e script.dksh` or a first line of `#!/usr/bin/dksh +e` does it for the whole
script.

```dksh run status=1
set +e
false
print("carried on")
set -e
print("stopping is back on")
false
print("never printed")
```

```output
carried on
stopping is back on
error: command failed with status 1: false
 --> _example.dksh:6:1
  |
6 | false
  | ^^^^^
```

Use it for a section that really is best effort, such as removing old files.
Do not use it to make errors go away: a script that ignores failures reports
success when it did nothing.

### A function whose failure you look at

A function can be handled like a command. The first command that fails inside
it ends it there, and its status is the function's:

```dksh run
fn install() {
    defer echo "cleaning up"
    false
    echo "not reached"
}

install || echo "install failed"
if ! install { print("still going") }
print(status(install))
```

```output
cleaning up
install failed
cleaning up
still going
cleaning up
1
```

Only a failed command ends a function this way. A mistake in the function
itself, such as `error("...")`, still stops the script. In an expression,
`if (install()) { }`, a failure inside is an error, because `||` and `if (...)`
there work on values. Use `if install { }`.

### Pipelines

A pipeline fails when any of its programs fails. The status of each step is in
`pipeStatus()`:

```dksh run
var rc = status(sh -c 'echo data; exit 1' | cat)
print(rc, pipeStatus())
```

```output
data
1 [1, 0]
```

### The choice, in short

| You want | Write |
|---|---|
| to stop on failure (the default) | nothing |
| to do something else when it fails | `cmd \|\| echo "..."` or `if ! cmd { }` |
| the status as a number | `status(cmd)` |
| output, errors and status | `capture(cmd)` |
| to ignore it, knowingly | `status(cmd)` and not looking, or `set +e` in a section |
| to react to the kind of failure | `try { } catch (e: CommandError) { }` |
| to clean up whatever happens | `defer` or `finally` |

## Error classes and cleanup

`try` and `catch` catch errors of a class and its subclasses. dksh has
`Error`; `CommandError` (with `status` and `argv`); and `FileError` (with
`path`). Your own errors extend `Error`:

```dksh run
class ConfigError extends Error {
    var key = ""
    fn init(key, why) {
        super.init("config ${key}: ${why}")
        self.key = key
    }
}

fn port(config) {
    if (!("port" in config)) { error(ConfigError("port", "missing")) }
    if (type(config.port) != "int") { error(ConfigError("port", "not a number")) }
    return config.port
}

for (config in [{port: 8080}, {}, {port: "x"}]) {
    try {
        print("port", port(config))
    } catch (e: ConfigError) {
        print("bad config:", e.message, "(key ${e.key})")
    }
}

try {
    readFile("/nonexistent")
} catch (e: FileError) {
    print("file error:", e.path)
} catch (e) {
    print("something else")
}
```

```output
port 8080
bad config: config port: missing (key port)
bad config: config port: not a number (key port)
file error: /nonexistent
```

Catch the narrowest class you can handle and let the rest go up. `catch (e)`
with nothing after it hides mistakes in your own code.

Every error has `message`, `file`, `line`, `column` and `stack`. To add detail
and pass it on, raise a new error from the `catch`:

```dksh run status=1
fn load(name) {
    try {
        return readFile(name)
    } catch (e: FileError) {
        error("cannot load ${name}: ${e.message}")
    }
}
load("/nonexistent")
```

```output
error: cannot load /nonexistent: cannot read /nonexistent: No such file or directory
 --> _example.dksh:5:9
  |
5 |         error("cannot load ${name}: ${e.message}")
  |         ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
  in load()   called at _example.dksh:8   load("/nonexistent")
```

### Cleanup that always runs

`defer` runs when the block it is in ends, last first, however it ends. Put it
right after the thing it undoes:

```dksh run
fn work() {
    var lock = "work.lock"
    writeFile(lock, str(sys.pid()))
    defer rm -f $lock
    defer print("released")

    print("working")
    false
    print("not reached")
}

print(status(work))
print(exists("work.lock"))
```

```output
working
released
1
false
```

`finally` does the same for a `try` block, and also on `return`, `break` and
`continue`. `defer` is shorter when the cleanup belongs to the whole function.

Ctrl-C and `kill` are different: a signal ends the running program and the
script. `defer` and `finally` still run; `catch` does not take it. See
[Signals and traps](#signals-and-traps).

## Producers and lazy data

A function with `yield` in it makes items one at a time and pauses between
them. Nothing is computed until something asks. That is how a script handles
more data than fits in memory, or stops early without wasting work.

```dksh run
fn primes() {
    var n = 2
    while (true) {
        var isPrime = true
        for (d in 2..n) {
            if (d * d > n) { break }
            if (n % d == 0) { isPrime = false; break }
        }
        if (isPrime) { yield n }
        n++
    }
}

for (p in primes()) {
    if (p > 30) { break }
    write("${p} ")
}
print()
print(primes() |> first(5) |> collect())
print(collect(primes() |> where(x => x % 4 == 1) |> first(4)))
```

```output
2 3 5 7 11 13 17 19 23 29
[2, 3, 5, 7, 11]
[5, 13, 17, 29]
```

`primes()` never ends, and that is fine: `break` and `first(5)` stop it, and
`map`, `filter` and the stages between a producer and its reader work one item
at a time. `collect` turns what is left into an array.

Rules worth knowing:

- A sequence can be read **once**. Call the producer again for a fresh one.
- Stopping early runs the producer's `finally` blocks, so it can close what it
  opened.
- An error inside a producer reaches the loop that reads it.
- `return` ends a producer; it cannot return a value.

A producer is the way to read a big file without holding it, and to put
structure on lines:

```text file=access.log
10.0.0.1 GET /index.html 200
10.0.0.2 GET /missing 404
10.0.0.1 POST /login 302
10.0.0.3 GET /index.html 200
```

```dksh run
fn requests(file) {
    for (line in readLines(file)) {
        var [ip, method, url, code] = split(line, " ")
        yield {ip: ip, method: method, url: url, code: int(code)}
    }
}

var errors = requests("access.log") |> where(.code >= 400) |> collect()
print(errors)

var perIp = requests("access.log") |> groupBy(.ip) |> select(.key, .count)
print(perIp)
```

```output
[{ip: "10.0.0.2", method: "GET", url: "/missing", code: 404}]
[{key: "10.0.0.1", count: 2}, {key: "10.0.0.2", count: 1}, {key: "10.0.0.3", count: 1}]
```

`readLines` reads a whole file before it gives the first line. To read as lines
arrive, start the chain with a command: `tail -f log |> first(3)`.

## Records from programs

[The shell guide](shell.md#structured-data-at-the-prompt) shows how a program
with a description gives records after `|>`. In a script, the same chain gives
you values you can use: `$(...)` around it gives an array of maps.

You can write the same chain over your own data. The stages are the same, so a
script can be tried on a list and then pointed at a program.

```dksh run
var fruit = [
    {name: "apple", kg: 1.5, color: "red"},
    {name: "plum", kg: 0.2, color: "purple"},
    {name: "cherry", kg: 0.1, color: "red"},
]

var reds = fruit |> where(.color == "red") |> sortBy(.kg) |> select(.name, .kg)
print(reds)

var total = fruit |> map(.kg) |> reduce((a, b) => a + b, 0)
print("total kg:", total)

print(fruit |> groupBy(.color) |> select(.key, .count))
print(fruit |> update("kg", .kg * 1000) |> map(.kg))
print(fruit |> any(.kg > 1), fruit |> all(.kg > 1))
```

```output
[{name: "cherry", kg: 0.1}, {name: "apple", kg: 1.5}]
total kg: 1.8
[{key: "red", count: 2}, {key: "purple", count: 1}]
[1500.0, 200.0, 100.0]
true false
```

A field name starts with a dot and means "this record's field". A name that no
record has is an error with a suggestion, not a silent `null`:

```dksh run status=1
var fruit = [{name: "apple", kg: 1.5}]
print(fruit |> where(.wieght > 1))
```

```output
error[E0011]: no field `wieght` in this record (it has: name, kg): cannot compare null and int
 --> _example.dksh:2:22
  |
2 | print(fruit |> where(.wieght > 1))
  |                      ^^^^^^^^^^^
more: dksh --explain E0011
  in fn()   called at _example.dksh:2   print(fruit |> where(.wieght > 1))
```

### Your own description

When a program prints JSON but has no description, write one in your data
directory, and every script and prompt that uses the program gets records:

```sh file=bin/ports exec
#!/bin/sh
case "$1" in
--help) echo "usage: ports [--json]" ;;
--json) echo '{"ports":[{"port":22,"name":"ssh"},{"port":80,"name":"http"},{"port":443,"name":"https"}]}' ;;
*) printf '22 ssh\n80 http\n443 https\n' ;;
esac
```

```json file=data/structured/ports.json
{
  "version": 1,
  "command": "ports",
  "identify": ["--json"],
  "json_args": ["--json"],
  "records_key": "ports",
  "columns": ["port", "name"]
}
```

```dksh run
var web = $(ports |> where(.port < 100) |> map(.name))
print(web)
```

```output
["ssh", "http"]
```

`identify` is optional. It is text that `ports --help` must contain, so that a
different program called `ports` is never given `--json`. Without it nothing is
checked, which is fine for a file you wrote for your own machine; files for
system-wide use should keep it. A file that has a mistake in it is ignored, and
dksh says which file and why, once.

`records_key` says the list is inside an object. Programs with subcommands
(`docker ps`, `systemctl list-units`) use `subcommands`. The whole format is in
[dksh-descriptions](manpages/dksh-descriptions.md).

## Data formats

JSON, TOML, YAML, XML, CSV, TSV and ZSV are built in, with the same shape for
each: `parse` and `stringify` for text, `load` and `save` for files, and
`from` and `to` as stages.

```text file=app.toml
# The web server.
[server]
host = "localhost"   # change in production
port = 8080

[limits]
connections = 100
```

```dksh run
var config = toml.load("app.toml")
print(config.server.port, config.limits)

config.server.port = 9090
toml.save("app.toml", config)
print(readFile("app.toml"))
```

```output
8080 {connections: 100}
# The web server.
[server]
host = "localhost" # change in production
port = 9090

[limits]
connections = 100
```

`toml.save` and `yaml.save` change only what you changed. The comments stay,
which is what you want in a file people also edit by hand. If a
change cannot be made without losing something, the file is left alone and you
get an error.

JSON is data without a layout:

```dksh run
var doc = json.parse('{"name": "dksh", "tags": ["shell", "zig"], "port": 8080}')
print(doc.tags[1], doc.port + 1)
print(json.stringify(doc))
print(json.stringify(doc, 2))

try {
    json.parse("{oops}")
} catch (e) {
    print(e.message)
}
```

```output
zig 8081
{"name":"dksh","tags":["shell","zig"],"port":8080}
{
  "name": "dksh",
  "tags": [
    "shell",
    "zig"
  ],
  "port": 8080
}
invalid JSON at character 1: expected a string key
```

CSV and TSV give records whose values are all text (`from("csv")`). **ZSV** is
CSV that also says what the columns are, so numbers come back as numbers:

```dksh run
var rows = [{id: 1, name: "ann", score: 9.5}, {id: 2, name: "bob", score: null}]
var text = rows |> to("zsv")
print(text)
var back = text |> from("zsv")
print(back)
print(type(back[0].score), type(back[0].id))
```

```output
id~u8~0~zsv,name~str,score~f64
1,ann,9.5
2,bob,
[{id: 1, name: "ann", score: 9.5}, {id: 2, name: "bob", score: null}]
float int
```

ZSV is plain CSV to any other tool. The names in the header carry the types, as
in `score~f64`. More in the language reference, "zsv: CSV with types".

Pick a format by who reads the file. People edit TOML and YAML. Programs
exchange JSON. Spreadsheets read CSV. A script that reads CSV and needs numbers
should convert with `int()` or `float()` or use ZSV.

## Running programs

Anything that does not start like a declaration or a call is a command: the
first word is a program, the rest are its arguments. Four rules cover most
scripts.

**A variable is one word, never split.** `$name` stays a single argument even
if it holds spaces, so quoting mistakes do not turn one file into two.

```dksh run
var name = "my file.txt"
writeFile(name, "x\n")
ls -1 $name
rm $name
```

```output
my file.txt
```

**A list is spliced with `@`.** `@files` becomes one argument per item, and
`@(cmd)` is the lines of a command's output as a list:

```dksh run
var files = ["a b.txt", "c.txt"]
for (f in files) { writeFile(f, "x\n") }
ls -1 @files
var count = $(ls -1 @files | wc -l)
print("count:", count)
var all = @(ls -1 @files)
print(len(all), all)
```

```output
a b.txt
c.txt
count: 2
2 ["a b.txt", "c.txt"]
```

**`$( )` is the output as text,** with the last newline removed. Use it for one
value. Use `capture(cmd)` when you also need the errors and the status.

**Redirections** are the usual ones, in a command only:

| Write | Meaning |
|---|---|
| `cmd > f`, `cmd >> f` | standard output to a file, replacing or appending |
| `cmd < f` | standard input from a file |
| `cmd 2> f`, `cmd 2>&1`, `cmd &> f` | errors to a file; errors to the output; both to a file |
| `cmd <<< "text"` | the text as standard input |

```dksh run
var report = "alpha\nbeta\n"
cat <<< $report > out.txt
wc -l < out.txt
sh -c 'echo to-out; echo to-err >&2' > both.txt 2>&1
cat both.txt
```

```output
3
to-out
to-err
```

### The environment

`env` is a map of strings. Setting a key changes the environment of every program
started afterwards; `null` removes it. To change it for one command, write the
assignment in front of it.

```dksh run
env.GREETING = "hello"
sh -c 'echo "$GREETING"'
env.GREETING = null
sh -c 'echo "[$GREETING]"'
LANG=C sh -c 'echo "$LANG"'
print(env.LANG orelse "unset")
```

```output
hello
[]
C
C.UTF-8
```

A variable declared with `var` is **not** in the environment. Programs never
see it unless you pass it as an argument or put it in `env`.

### Changing directory without surprises

`cd` changes the directory for the rest of the script, and for a function that
called it. When a function must not move the caller, run the work in a
`subshell`. Its `cd`, `env` and variable changes stay inside, and it can give
a value back:

```dksh run
var before = cwd()
subshell {
    cd /
    env.MODE = "inside"
    print(cwd(), env.MODE)
}
print(cwd() == before, env.MODE)

var has = subshell {
    cd /usr
    return len(glob("*")) > 0
}
print(has)
```

```output
/ inside
true null
true
```

A `subshell` can return data (numbers, text, lists, maps, dates, enum values).
A function or object cannot cross, because the child process is gone when the
value comes back. A failure inside it, or `exit(N)`, ends the subshell with
that status, and the parent gets an error with the same status.

### Pipes: `|` and `|>`

`a | b` connects two programs by bytes, as in any shell. `a |> f` hands
values to a stage. Mixing them is the usual way to tidy a program's output:

```dksh run
var big = $(printf '3\n12\n7\n' | sort -n | tail -1)
print(big)
var n = $(printf '3\n12\n7\n' |> map(int) |> where(x => x > 5) |> count)
print(n)
```

```output
12
2
```

Use `|` when the next step is a program that reads text. Use `|>` when you
want values, so the next step can name fields.

## Signals and traps

A script ends when a signal that nothing handles arrives. To clean up first,
register a function with `trap`. It runs **between statements**, not in the
middle of a running program. `trap("EXIT", fn)` runs when the script ends, for
whatever reason.

```dksh file=svc.dksh
const lock = "svc.lock"
writeFile(lock, "x")
trap("TERM", fn(sig) { print("stopping"); exit(0) })
trap("EXIT", fn(sig) { rm -f svc.lock; print("lock removed") })
print("ready")
while (true) { sleep(0.1) }
```

The script is started in the background, sent TERM, and waited for:

```sh run
dksh svc.dksh &
pid=$!
sleep 1
kill -TERM $pid
wait $pid
echo "status $?"
test -e svc.lock && echo "lock left behind"
true
```

```output
ready
stopping
lock removed
status 0
```

A few points:

- A handler gets the signal's name. `exit(0)` in the TERM handler ends the
  script with status 0; without it the script would carry on.
- The `EXIT` handler runs after the TERM handler's `exit`, so the lock is
  removed on every path out.
- `KILL` and `STOP` cannot be trapped.
- A handler runs between statements. It cannot interrupt a program that is
  already running, so a signal that arrives during a long program is handled
  when the program ends.
- In an interactive shell Ctrl-C ends the command and the loops around it. In
  a script, Ctrl-C ends the script.

`kill(pid, signal)` sends a signal from a script. `kill(sys.pid(), "USR1")`
signals yourself, which is how you test a handler:

```dksh run
trap("USR1", fn(sig) { print("got", sig) })
kill(sys.pid(), "USR1")
print("after")
```

```output
got USR1
after
```

A temporary file or directory is the most common thing to clean up. Make it,
then `defer` its removal on the next line, so no path out can leave it behind:

```dksh run
var tmp = $(mktemp -d)
defer rm -rf $tmp
writeFile(path.join(tmp, "work"), "data")
print(isDir(tmp), len(glob(path.join(tmp, "*"))))
```

```output
true 1
```

## Jobs

A command followed by `&` runs in the background. A script has job control off,
so there is no Ctrl-Z, but `jobs`, `wait`, `kill` and `disown` work:

```dksh run
sleep 30 &
sleep 30 &
jobs
kill %1 %2
print(status(wait %1))
print(status(wait))
```

```output
[1]-  Running    sleep 30 &
[2]+  Running    sleep 30 &
143
0
```

`wait` with no argument waits for every job and succeeds, however they ended:
a job you killed does not stop the script. `wait %N` waits for one job and gives
its own status; a job killed by TERM has status 143, which is 128 plus the
signal number, 15. Look at that status as you would any command's:
`if ! wait %1 { echo "stopped" }`, `wait %1 || true`, or `status(wait %1)`.

To learn how each job ended, wait for it by number:

```dksh run
sh -c 'exit 0' &
sh -c 'exit 3' &
print("first", status(wait %1))
print("second", status(wait %2))
```

```output
first 0
second 3
```

For parallel work with results, run each piece in a function with `&` and
collect the output files afterwards.

## Tests

A `test` block sits next to the code it checks. Run normally, the file ignores
the blocks. Run with `--test`, dksh reads the file's functions, classes and
imports, **skips every other statement**, and runs the blocks in order.

```dksh file=mathlib.dksh
fn clamp(x, lo, hi) {
    if (x < lo) { return lo }
    if (x > hi) { return hi }
    return x
}

fn mean(items) {
    if (len(items) == 0) { error("mean of nothing") }
    var sum = 0
    for (x in items) { sum += x }
    return sum / len(items)
}

test "clamp keeps values in range" {
    assert(clamp(5, 0, 10) == 5)
    assert(clamp(-1, 0, 10) == 0)
    assert(clamp(99, 0, 10) == 10, "too high")
}

test "mean of numbers" {
    assert(mean([2, 4, 6]) == 4)
}

test "mean of nothing is an error" {
    var failed = false
    try { mean([]) } catch (e) { failed = true }
    assert(failed)
}

print("this line runs only when the file is run as a script")
```

```sh run
dksh --test mathlib.dksh
echo "status $?"
dksh mathlib.dksh
```

```output
ok   clamp keeps values in range
ok   mean of numbers
ok   mean of nothing is an error
3 passed, 0 failed
status 0
this line runs only when the file is run as a script
```

Because the other statements are skipped, a script's own top-level code does
not run under `--test`. That makes a layout easy: put the work in functions,
call `main()` at the bottom, and test the functions.

A test fails when it raises an error: a failed `assert`, a failed command, or
`exit`. The status is 1 if any test failed.

```dksh file=broken.dksh
test "adds" {
    assert(1 + 1 == 3, "arithmetic is broken")
}
test "still runs" {
    assert(true)
}
```

```sh run status=1
dksh --test broken.dksh
```

```output
error: assertion failed: arithmetic is broken
 --> broken.dksh:2:5
  |
2 |     assert(1 + 1 == 3, "arithmetic is broken")
  |     ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
FAIL adds
ok   still runs
1 passed, 1 failed
```

Tips:

- Tests share the file's variables, so build fixtures in the block itself.
- To test code that runs programs, point them at a temporary folder and
  `defer` its removal.
- To test a script as a whole, run it with `capture`:

```dksh run
writeFile("hello.dksh", "print(\"hello\", args)\n")
var r = capture(dksh hello.dksh a b)
print(r.status, r.out)
```

```output
0 hello ["a", "b"]
```

## Debugging

Start with what is cheap.

**Check without running.** `dksh -n script.dksh` finds syntax errors,
undeclared names and warnings. Run it first, and put it in a pre-commit hook.

**Watch what ran.** `dksh -x script.dksh` writes each command to standard
error as it runs, after expansion, one argument at a time, quoted so word
boundaries show:

```dksh file=trace.dksh
var name = "my file"
echo $name | tr a-z A-Z
```

```sh run
dksh -x trace.dksh
```

```output
+ trace.dksh:2: echo 'my file'
+ trace.dksh:2: tr a-z A-Z
MY FILE
```

`set -x` and `set +x` turn the trace on and off inside a script, to look at
one section.

**Read the error.** An error shows the line, the call stack, and often a
`help:` line. `dksh --explain CODE` shows more. A command that failed is shown
as it ran, so the values in it are the ones to look at.

**Draw it.** `dksh --flowchart script.dksh` shows what a script can do without
running it. It is the quickest way to see why a branch is never taken:

```dksh file=clamp.dksh
fn clamp(x, lo, hi) {
    if (x < lo) { return lo }
    if (x > hi) { return hi }
    return x
}
```

```sh run
dksh --flowchart --function=clamp clamp.dksh
```

```output
== fn clamp(x, lo, hi)    line 1
   ( start )
        |
2  < if (x < lo) >- no ---+
        | yes             |
2    [ return lo ]--------|-----+
                          |     |
        v<----------------+     |
3  < if (x > hi) >- no ------+  |
        | yes                |  |
3    [ return hi ]-----------|--+
                             |  |
        v<-------------------+  |
4  [ return x ]                 |
        |                       |
        v<----------------------+
   ( return )
```

`--flowchart=svg` writes a picture. `--tree` shows how dksh parsed a line.

**Stop and look.** `dksh --debug script.dksh` opens the debugger before the
first statement, and `breakpoint()` stops at that line. The commands are
gdb's and lldb's: `b`, `c`, `n`, `s`, `bt`, `p`, `info locals`, `finish`.
The debugger needs a terminal, so it cannot run in this guide's tests; the
[shell guide](shell.md#the-debugger) has a worked session.

```dksh skip=terminal
fn average(numbers) {
    breakpoint()          # stops here when run, with all the variables
    var sum = 0
    for (n in numbers) { sum += n }
    return sum / len(numbers)
}
print(average([1, 2, 3]))
```

When a problem comes and goes, make it happen again before changing code:
write the smallest script that shows it, then use the tools above on that.

## Speed and memory

dksh is a tree-walking interpreter. It is fast enough for scripts, and the
time is nearly always spent in the programs the script starts. Look there
first, with `time cmd` or `time.measure`.

**Memory is automatic.** A collector frees what nothing refers to, and cycles
are collected too. You do not free anything. A loop that makes a million small
maps does not run out of memory as long as it does not keep them.

**Hold less.** The common cause of a large script is holding every item when
one at a time is enough. Compare:

```dksh run
fn squares(n) { for (i in 0..n) { yield i * i } }

var all = collect(squares(100000))             # holds 100,000 numbers
print(len(all))

var small = squares(100000) |> where(x => x % 1000 == 0) |> count
print(small)                                   # holds one at a time
```

```output
100000
1000
```

**Build strings in pieces.** Appending with `+=` in a loop is fine for
thousands of items. For very many, push the parts onto a list and `join`:

```dksh run
var parts = []
for (i in 0..50000) { push(parts, "line ${i}") }
var text = join(parts, "\n")
print(len(parts), len(text))
```

```output
50000 538889
```

**Measure.** `time.measure(fn)` gives the seconds a function took:

```dksh run
var seconds = time.measure(fn() {
    var total = 0
    for (i in 0..200000) { total += i }
})
print(seconds < 5.0)
```

```output
true
```

Things that cost:

- Starting a program costs far more than any dksh statement. Run one `find`
  instead of a program per file; give a program all its arguments at once with
  `@list`.
- `$( )` and `capture` hold the whole output. Use `|>` and a producer, or a
  pipe, for large output.
- `readFile` and `readLines` read the whole file first. For a very large file,
  start the chain with a command (`cat big.log |> where(...)`), which streams.
- A `|` pipeline is one process per program. A `|>` chain runs in the shell.

## Portability

**Scripts.** Name the interpreter on the first line:

```sh file=hello exec
#!/usr/bin/env dksh
print("hello from", args)
```

```sh run
./hello one two
```

```output
hello from ["one", "two"]
```

`#!/usr/bin/env dksh` finds dksh on `PATH`. `#!/usr/bin/dksh` names it exactly,
which is safer under cron and systemd, where `PATH` is short. Options go after
the full path, as one group: `#!/usr/bin/dksh -xe`. Linux hands everything after
the interpreter to it as a single argument, so `env dksh -x` does not work.

**Other interpreters.** dksh never tries to read sh or bash syntax. If a file's
first line names another interpreter, `dksh file` hands the file to it:

```sh file=old.sh exec
#!/bin/sh
echo "run by sh: $0"
```

```sh run
dksh old.sh | sed 's/:.*//'
```

```output
run by sh
```

**Other users and environments.**

- A script reads **no** startup file. Its `PATH` and `env` are whatever the
  caller passed in, so under `cron`, `systemd` or `sudo` set what you need at
  the top: `env.PATH = "/usr/local/bin:/usr/bin:/bin"`.
- `sudo` usually cleans the environment, and `su -` starts a new one. A script
  run as another user may not see your `PATH` or your `XDG_*` variables. Use
  full paths, and do not rely on `~`.
- What `env.HOME` holds depends on how the script was started. `sys.user().home`
  is the home of the user the process runs as.
- `ssh host 'cmd'` hands the string to that user's login shell: see
  [Using dksh as your login shell](shell.md#using-dksh-as-your-login-shell).

**No bash required.** dksh is one static binary with no libraries to find, so
a script that uses only dksh and the system's programs runs on a minimal
system, an initramfs, or a container with nothing else in it. dksh needs
Linux; it has no Windows or macOS build.

Check what a script needs: `dksh -n script.dksh` for the syntax, and
`type NAME` in the shell for each program you call.

## Patterns and mistakes

### Patterns that work

**Check first, then act.** Test the whole input at the top and exit with
status 2 for a usage mistake, as `logsum` does, so a bad call changes nothing.

**Offer `--dry-run`.** Wrap each action in one function:

```dksh run
const opts = cli.parse({dry: {short: "n", default: false, type: "bool", help: "only show what would happen"}},
                       {args: ["--dry"]})

fn doit(...cmd) {
    if (opts.dry) {
        print("would run:", join(cmd, " "))
        return
    }
    command @cmd
}

doit("rm", "-rf", "build")
doit("echo", "done")
```

```output
would run: rm -rf build
would run: echo done
```

**Write a file atomically.** Write to a temporary name next to it, then rename.
A reader sees the old file or the new one, never half of one:

```dksh run
fn writeAtomic(file, text) {
    var tmp = "${file}.tmp.${sys.pid()}"
    defer rm -f $tmp
    writeFile(tmp, text)
    mv $tmp $file
}

writeAtomic("state.json", json.stringify({runs: 3}))
print(readFile("state.json"))
```

```output
{"runs":3}
```

**Make it safe to run twice.** Check the state before changing it:

```dksh run
fn ensureDir(d) {
    if (isDir(d)) { return false }
    mkdir -p $d
    return true
}
print(ensureDir("cache"), ensureDir("cache"))
```

```output
true false
```

**Return data, print at the edge.** Let functions return values and print
once, at the end, in a human format or `--json`. Output and logic then test
separately.

**Keep a lock.** Make it with `writeFile`, remove it with `defer` or an `EXIT`
trap, as under [Signals and traps](#signals-and-traps).

### Mistakes, with what dksh says

Most of these come from habits of other shells. dksh catches them and says what
to write:

```sh run
dksh -c 'var n = 5
if n > 3 { print("big") }' 2>&1 | head -4
echo ---
dksh -c 'x = 1' 2>&1 | head -1
echo ---
dksh -c '// a comment' 2>&1 | head -1
echo ---
dksh -c 'var l = [1, 2]
echo $l' 2>&1 | head -1
echo ---
dksh -c 'var out = ls | wc -l' 2>&1 | head -1
echo ---
dksh -c 'false || var x = 1' 2>&1 | head -1
true
```

```output
warning[E0117]: `>` redirects here; it does not compare
 --> -c:2:6
  |
2 | if n > 3 { print("big") }
---
error[E0003]: `x` is not declared; use `var x = 1`
---
error[E0120]: a comment starts with `#`, not `//`
---
error[E0010]: an array cannot be used as one argument; use @name to splice it
---
error[E0001]: undefined variable `ls`
---
error[E0116]: `var` cannot follow `&&` or `||`, which join commands and calls; write `if ! false { ... }`
```

| Mistake | Why | Write |
|---|---|---|
| `if n > 3 { }` | the line is a command, and `>` redirects | `if (n > 3) { }` |
| `if (test -d x) { }` | `( )` takes an expression | `if test -d x { }` |
| `var out = ls \| wc -l` | the right side is an expression | `var out = $(ls \| wc -l)` |
| `a \|\| b` for a default | `\|\|` is for bools | `a orelse b` |
| `echo $list` | a list is not one word | `echo @list` |
| `make \|\| ok = false` | an assignment cannot follow `\|\|` (E0116) | `if ! make { ok = false }` |
| `x + 1` as a statement | a name first means a command | `var y = x + 1` |
| `print (x)` with a space | `print` is read as a command: a syntax error | `print(x)` |
| `export X=1` | no such command | `env.X = "1"` |
| `$?`, `$1`, `$@` | not in dksh | `status(cmd)`, `args[0]`, `args` |
| `a \|> f \| sort` | a `\|>` chain cannot continue with `\|` | `a \|> f \|> sort` |
| `==` on text and numbers | `"5" == 5` is false | convert: `int("5") == 5` |
| catching everything | hides mistakes in your own code | `catch (e: FileError)` |
| assuming a command succeeded | it stops the script, which is usually right | handle it only where you can do something useful |

### The three meanings of `|`

In a command, `|` is a pipe. In an expression, `|` is bit-or. `|>` passes
values. `||` is "or else run" in a command and "or" on bools in an expression.
The mode is decided by how the statement starts, never by what the values are.
The rules are in the [language reference](language.md#commands-and-expressions).

```dksh run
print(6 | 1)                                  # bit-or: 7
print(1 | 2 & 0)                              # one level, left to right: 0
var n = $(printf 'b\na\n' | sort | head -1)   # a pipe of programs
print(n)
print([3, 1, 2] |> sortBy(x => x) |> first(1))
```

```output
7
0
a
[1]
```

`&`, `^`, `|` and `orelse` have one precedence level and go left to right, as in
Zig, so `1 | 2 & 0` is `(1 | 2) & 0`. Use parentheses when you mix them.
