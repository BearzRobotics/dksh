# NAME

dksh-scripting - how to do common things in a dksh script

# SYNOPSIS

    dksh script.dksh [args...]
    #!/usr/bin/env dksh

# DESCRIPTION

Short answers to "how do I...?", each with a working example. This is a
condensed copy of the chapter "Common tasks" of `docs/advanced-scripting.md`,
which has the output of every example and much more (modules, failure rules,
producers, data formats, jobs, debugging). The language is in
**dksh-language**(7). In the shell, `help NAME` explains a function and
`help search WORD` finds the task for a word.

# COMMON TASKS

## Read a line of input

`input(prompt)` prints the prompt, waits for a line and gives it back as text,
without the newline. It is Python's `input()`.

    # file: ask.dksh
    var name = input("Name? ")
    var age = int(input("Age? "))
    print("hello $name, next year you will be ${age + 1}\n")

    printf 'Sam\n30\n' | dksh ask.dksh

    # file: default.dksh
    var name = input("Name? ") orelse "nobody"
    print("hello $name\n")

    dksh default.dksh < /dev/null

## Read a password

`term.readPassword(prompt)` reads a line without showing it. It needs a
terminal, so it cannot run here.

    var secret = term.readPassword("Password: ")
    if (secret == null) {
        printErr("no password given\n")
        exit(1)
    }

## Read the lines of a file, or of standard input

`readLines(path)` gives the lines of a file as a list. `readLines()` with no
path reads standard input. `readFile(path)` gives the whole file as one string,
and `readStdin()` all of standard input.

    # file: lines.dksh
    writeFile("fruit.txt", "apple\nbanana\ncherry\n")
    for (line in readLines("fruit.txt")) {
        print("got $line\n")
    }
    print("${len(readLines("fruit.txt"))} lines\n")
    for (line in readLines()) {
        print("from stdin: $line\n")
    }

    printf 'one\ntwo\n' | dksh lines.dksh

## Print and format output

`print` writes its arguments with a space between them and ends the line.
Inside a string, `$name` and `${expression}` put a value in place. A format
after a colon, `${value:format}`, sets how it looks.

    var name = "Sam"
    var price = 3.14159
    var n = 42
    print("hi $name, next year ${n + 1}\n")
    print("price: ${price:.2f}\n")        # 2 decimals
    print("[${n:5}] [${n:05}]\n")         # width 5, then zero-padded
    print("[${name:-8}] [${name:8}]\n")   # left aligned, right aligned
    print("${255:x} ${255:X} ${5:b}\n")   # hex, HEX, binary
    print("${'single quotes keep $name as it is'}\n")

    print("working")
    print(".")
    print(".\n")
    printErr("this goes to standard error\n")

## Test whether a path exists, and what it is

`exists`, `isFile`, `isDir` and `isLink` answer yes or no. They go in an `if`
with parentheses:

    writeFile("note.txt", "hi\n")
    mkdir -p folder
    ln -s note.txt shortcut
    ln -s nowhere broken

    for (p in ["note.txt", "folder", "shortcut", "broken", "missing"]) {
        if (isLink(p)) {
            print("$p: a link\n")
        } else if (isDir(p)) {
            print("$p: a directory\n")
        } else if (isFile(p)) {
            print("$p: a file\n")
        } else {
            print("$p: not there\n")
        }
    }

    for (p in ["note.txt", "folder", "shortcut", "broken", "missing", "/dev/null"]) {
        var what = switch (path.type(p)) {
            "file" => "a file",
            "dir" => "a directory",
            "link" => "a link",
            "blockDevice", "charDevice" => "a device",
            "pipe", "socket" => "a pipe or socket",
            else => "not there",
        }
        print("$p: $what\n")
    }

## Run a command and use its output

`$(command)` gives what the command printed, without the last newline.
`capture(command)` gives a record with `out`, `err` and `status`, and never
raises an error for a failed command:

    var today = $(echo 2026-12-09)
    print("today is $today\n")

    var r = capture(sh -c 'echo out; echo oops 1>&2; exit 3')
    print("status ${r.status}\n")
    print("out: ${r.out}\n")
    print("err: ${r.err}\n")

## Handle a command that fails or is missing

By default a failed command stops the script, with a message that names the
command and its status. A command that is not found fails the same way (with
status 127). You decide what happens with the failure. In each case below the
script goes on:

    # 1. || runs the right side when the left one fails
    false || echo "false failed"
    nosuchprogram 2>/dev/null || echo "no such program"

    # 2. an if tests the command: no parentheses around a command
    if grep -q needle /dev/null {
        echo "found"
    } else {
        echo "not found"
    }

    # 3. try and catch give you the details
    try {
        sh -c 'exit 4'
    } catch (e: CommandError) {
        print("status ${e.status}\n")
    }

    # 4. calls work after || too
    false || print("handled with a call\n")

    set +e
    false
    echo "still running"
    set -e

## Get a value out of a subshell

`subshell { ... }` runs the block in a copy of the shell. A `cd` or a change to a
variable stays inside. The block can hand a value back with `return`:

    var before = cwd()
    var count = subshell {
        cd /usr
        return len(glob("*"))
    }
    print("${count > 0} ${cwd() == before}\n")

## Set environment variables

`env.NAME` reads and sets a variable of the environment. Programs you start
see it. Setting it to `null` removes it. `NAME=value command` sets it for one
command only.

    env.GREETING = "hello"
    sh -c 'echo $GREETING'
    GREETING=once sh -c 'echo $GREETING'
    sh -c 'echo $GREETING'
    env.GREETING = null
    print("${env.GREETING}\n")
    print("${env.HOME != null}\n")

## Loop over things

    for (i in 0..3) { print("${i}\n") }                    # 0 1 2: the end is not included
    for (word in ["a", "b"]) { print("${word}\n") }
    var ages = {ann: 31, bob: 27}
    for (name in keys(ages)) { print("${name} ${ages[name]}\n") }
    var n = 3
    while (n > 0) { print("$n "); n = n - 1 }
    print("liftoff\n")

    touch one.log two.log three.txt
    for (f in glob("*.log")) { print("${f}\n") }
    print("${len(glob("*.txt"))}\n")

## Work with text

    var line = "  alpha, beta ,gamma  "
    var parts = split(trim(line), ",")
    print("${parts}\n")
    print("${join(map(parts, p => trim(p)), "|")}\n")
    print("${upper("abc")} ${lower("ABC")} ${len("héllo")}\n")
    print("${replace("a-b-c", "-", "+")}\n")
    print("${"st" in "haystack"} ${startsWith("haystack", "hay")} ${endsWith("haystack", "ack")}\n")
    print("${"haystack"[3..6]}\n")
    print("${indexOf("haystack", "st")}\n")

    var log = "2026-12-09 ERROR db timeout after 30s"
    var m = regex("(\\d+)s").match(log)
    print("${m != null}\n")
    print("${log =~ "ERROR"}\n")
    print("${regex("[0-9]+").replace(log, "N")}\n")
    print("${regex(" +").split("a  b   c")}\n")

## Save text as ASCII

    var title = "Café — “naïve” €5 ½ ß"
    print("${toAscii(title)}\n")
    print("${isAscii(title)} ${isAscii(toAscii(title))} ${isUtf8(title)}\n")
    var at = nonAscii(title)
    print("first non-ASCII character: line ${at.line} column ${at.column} is ${at.char}\n")
    print("${toAscii("日本 😀")} ${toAscii("日本 😀", {replacement: "_"})} ${toAscii("é1日2", {mode: "drop"})}\n")

    var text = "Zoë wrote: C:\\temp \u{2014} “ok”"
    var safe = toAscii(text, {mode: "escape"})
    print("${safe}\n")
    print("${isAscii(safe)} ${fromAscii(safe) == text}\n")

    writeFile("notes-ascii.txt", toAscii(readFile("notes.txt")))
    var lines = @(cat notes.txt)       # the lines of a program's output
var clean = map(lines, toAscii)

`toAscii` modes: `"translit"` (the default, readable, lossy), `"escape"` (lossless,
`fromAscii` reads it back), `"drop"` and `"strict"` (an error with the line and column).

## Work with numbers

    print("${int("42") + 1} ${float("2.5") * 2} ${7 / 2} ${7 % 2}\n")
    print("${0xff} ${0o17} ${0b101} ${1_000_000}\n")
    print("${math.hex(255)} ${math.oct(8)} ${math.bin(5)}\n")
    print("${int("ff", 16)} ${math.floor(2.7)} ${math.ceil(2.1)} ${math.round(2.5)}\n")
    print("${math.min(3, 1, 2)} ${math.max(3, 1, 2)} ${math.abs(-4)}\n")
    print("${5 & 3} ${5 | 3} ${5 ^ 3} ${1 << 4} ${256 >> 2}\n")

## Read and write data files

Every format has the same functions: `parse` for a string, `load` for a file,
`stringify` for text and `save` for a file.

    var config = {name: "web", ports: [80, 443], debug: false}

    json.save("config.json", config)
    print("${readFile("config.json")}\n")

    var back = json.load("config.json")
    print("${back.ports[1]}\n")

    toml.save("config.toml", config)
    print("${readFile("config.toml")}\n")
    print("${toml.load("config.toml").name}\n")

    yaml.save("config.yaml", config)
    print("${readFile("config.yaml")}\n")

    # file: people.csv
    name,age,city
    Ann,31,Oslo
    Bob,27,Rome
    Cy,45,Oslo

    # file: people.zsv
    name~str~0~zsv,age~u8,city~str
    Ann,31,Oslo
    Bob,27,Rome
    Cy,45,Oslo

    var people = $(cat people.csv |> from("csv"))
    print("${people |> where(.age > 30) |> get(.name) |> to("json")}\n")

    var rows = [{name: "Ann", age: 31}, {name: "Bob", age: 27}]
    writeFile("ages.zsv", zsv.stringify(rows))
    print("${readFile("ages.zsv")}\n")
    print("${$(cat ages.zsv |> from("zsv") |> where(.age > 30) |> get(.name) |> to("json"))}\n")

`from("csv")` and `from("tsv")` read a field that looks like a number or a
boolean as one, so `.age > 30` compares numbers. Text stays text: an empty field,
`007` (a leading zero marks an identifier), `+5`, a number too large for an
integer, and a CSV field written in quotes. `from("csv", {types: false})` keeps
every value as text. When the lines come from a program, the records are read as
they arrive, so `first(10)`, `count`, `measure` and `last` never hold the whole
file; `sortBy` and `groupBy` hold every record. A JSON document read from a
program has a limit of 16 MiB for one line; `readFile(path) |> from("json")` has
none.

## Sort, filter and group records

After `|>`, each line or record goes through stages. A leading dot names a field
of the current item:

    var people = $(cat people.csv |> from("csv"))
    print("${people |> where(r => r.city == "Oslo") |> count}\n")
    print("${people |> sortBy(.name) |> last(1) |> get(.name) |> to("json")}\n")
    print("${people |> groupBy(.city) |> select(.key, .count) |> to("json")}\n")
    print("${people |> select(.name, .age) |> first(2) |> to("json")}\n")

    var people = $(cat people.zsv |> from("zsv"))
    print("${people |> where(.age > 30) |> sortBy(.age) |> get(.name) |> to("json")}\n")
    print("${people |> reduce((sum, r) => sum + r.age, 0)}\n")

## Work with dates and times

    env.TZ = "UTC0"                                  # times in UTC for this example
    print("${time.format("%Y-%m-%d %H:%M", time.at(0))}\n") # seconds since 1970
    var later = time.parse("2026-12-09 10:30:00")
    print("${later.year} ${later.month} ${later.day} ${later.weekday}\n")
    print("${time.format("%A %d %B %Y", later)}\n")
    print("${time.now().unix > 1700000000}\n")

## Time how long something takes

    var secs = time.measure(fn() { sleep(0.2) })
    print("${secs >= 0.2} ${secs < 1.0}\n")

## Take arguments and options

`cli.parse(options, settings)` reads the script's arguments. Each option names
what it takes: `short`, `default`, `type` (`"bool"`, `"int"`, `"float"`,
`"string"`, `"list"`, `"datetime"`), `help` and `required`. What is left over
after the options is `opts.args`. Every script that uses it gets `-h`,
`--help`, `-d` and `--debug` for free.

    # file: greet.dksh
    #!/usr/bin/env dksh
    # greet [--shout] [--times N] NAME...
    const opts = cli.parse({
        shout: {short: "s", default: false, type: "bool", help: "use capital letters"},
        times: {short: "t", default: 1, type: "int", help: "how many times"},
    }, {about: "Say hello.", name: "greet"})

    if (len(opts.args) == 0) {
        printErr("greet: give at least one name (see --help)\n")
        exit(2)
    }
    for (name in opts.args) {
        for (i in 0..opts.times) {
            var line = "hello $name"
            print("${opts.shout ? upper(line) : line}\n")
        }
    }

    dksh greet.dksh --shout --times 2 Ann Bob
    dksh greet.dksh --help

## Write functions

A parameter can have a default, and `...rest` collects the remaining arguments
into a list. A function gives a value back with `return`.

    fn greet(name, greeting = "hello") {
        return "$greeting, $name"
    }
    fn total(...numbers) {
        var sum = 0
        for (n in numbers) { sum = sum + n }
        return sum
    }
    print("${greet("Ann")}\n")
    print("${greet("Bob", "welcome")}\n")
    print("${total(1, 2, 3)} ${total()}\n")
    var double = x => x * 2
    print("${map([1, 2, 3], double)}\n")

## Group data with classes and enums

    enum Level { debug, info, error }

    class Counter {
        var count = 0
        fn add(n = 1) { self.count = self.count + n }
    }

    var c = Counter()
    c.add()
    c.add(5)
    print("${c.count}\n")

    var level = Level.info
    print("${switch (level) { .debug => "chatty", .info => "normal", .error => "quiet" }}\n")

## Share code between files

`import "./file.dksh" as name` loads a file as a module that shows its `pub`
names. `source file` runs a file in the current scope, so its functions and
variables become yours.

    # file: tools.dksh
    pub fn shout(text) { return upper(text) + "!" }
    fn hidden() { return 1 }
    var visible_after_source = "from tools"

    import "./tools.dksh" as tools
    print("${tools.shout("hello")}\n")

    source tools.dksh
    print("${visible_after_source}\n")

## Clean up when the script ends

`defer` runs a command when the block ends, however it ends. `trap` runs a
function when a signal arrives or the script exits.

    trap("EXIT", fn(sig) { echo "bye" })
    fn work() {
        defer echo "cleaning up"
        echo "working"
    }
    work()
    echo "done"

## Run something in the background and wait for it

    sleep 0.2 &
    echo "started"
    jobs |> count
    wait
    echo "finished"

## Choose a random number

    var roll = math.random(1, 7)        # 1 to 6: the end is not included
    print("${roll >= 1 && roll <= 6}\n")
    var pick = ["red", "green", "blue"][math.random(0, 3)]
    print("${len(pick) > 0}\n")

## Set the exit status

`exit(n)` ends the script with status `n`. The status of the last command is
the script's status when it ends without `exit`. Use 0 for success, 1 for a
failure, 2 for a mistake in how the script was called.

    echo "about to stop"
    exit(3)

## Change the prompt and its colors

Put these in `~/.config/dksh/dkshrc.dksh`. `PS1` takes the escapes bash users
know, and single quotes keep the backslashes:

    env.PS1 = '\[\e[1;36m\]\u@\h\[\e[0m\] \w \$ '

    env.DKSH_COLORS = "+command=33:string=36"

## Color the output of `ls`

dksh has no aliases; a function does the same. The `dkshrc.dksh` that dksh
installs already colors GNU `ls`. To do it yourself:

    fn ls(...args) { command ls --color=auto @args }

## Find where the configuration files are

| What | Where |
|---|---|
| your startup file | `~/.config/dksh/dkshrc.dksh` (login shells also read `profile.dksh`) |
| the system's | `/etc/dksh/dkshrc.dksh`, then every `*.dksh` in `/etc/dksh/dkshrc.d/` |
| history | `~/.local/state/dksh/history` |
| your libraries | `~/.local/share/dksh/lib` |
| your description files | `~/.local/share/structured/NAME.json` |

# SEE ALSO

**dksh**(1), **dksh-language**(7), **dksh-config**(5), **dksh-terminal**(7),
`docs/advanced-scripting.md`.
