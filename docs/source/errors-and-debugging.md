# Errors and debugging

## assert
- kind: function
- usage: assert(cond, message = null)
- summary: Raise an error unless cond is true.

Check something that must be true, so that a mistake is noticed where it happens and not later.

### Arguments
    cond      the thing that must be true, such as len(names) > 0 or port == 80; it must be true or false
    message   text saying what should have been true, added to the error (default null: none)

### Returns
    Nothing (null) when cond is true. When it is false, it raises an error instead.

When cond is false, assert raises the error "assertion failed" with your message (see help errors).

### Example
```dksh
var names = ["Ann", "Bob"]
assert(len(names) > 0, "no names given")
print("ready\n")
```
```output
ready
```

### Example: seeing the message when the check fails
```dksh
var price = -5
try {
    assert(price >= 0, "price must not be negative")
} catch (e) {
    print("${e.message}\n")
}
```
```output
assertion failed: price must not be negative
```

## debug.breakpoint
- kind: function
- usage: debug.breakpoint()
- summary: Stop in the debugger here.

Pause a script at this line so that you can look around: the values of variables, which function called which, and what happens next, one line at a time. This is done with the debugger (help debugger lists its commands).

It takes no arguments.

It only pauses when there is someone to type the commands, that is, when the script runs at a terminal (or under dksh --debug). Without a terminal the script goes on as if the line were not there. It also goes on inside a part that runs in a separate copy of the shell, such as $( ), unless you give the debugger the command set follow-fork child.

### Returns
    Nothing (null), when the script goes on.

### Example
```dksh
var total = 40 + 2
debug.breakpoint()
print("total is ${total}\n")
```
```output
total is 42
```

## debug.pipeStatus
- kind: function
- usage: debug.pipeStatus()
- summary: Status of each step of the last `|` pipeline.

A pipeline is two or more commands joined by |, where each one reads what the one before it writes. When a program ends it leaves a number, its exit status: 0 means success, anything else means it failed. debug.pipeStatus() is for the statuses of all the steps of the last | pipeline, so you can see which one failed.

It takes no arguments.

It is about | pipelines only, not about chains written with |>. A failed pipeline stops a script, so run it inside status( ) (or if, or ||) when you want to look at the numbers afterwards.

It keeps the numbers of the last | pipeline until the next one runs.

### Returns
    A list of whole numbers, one for each step, from left to right.
    [] (an empty list) when no pipeline has run yet.

### Example
```dksh
var last = status(false | true)
print("${debug.pipeStatus()}\n")
```
```output
[1, 0]
```

### Example: finding the step that failed
```dksh
file.write("words.txt", "apple\nbanana\n")
var last = status(cat words.txt | grep cherry | sort)
var steps = debug.pipeStatus()
print("cat ${steps[0]}, grep ${steps[1]}, sort ${steps[2]}\n")
```
```output
cat 0, grep 1, sort 0
```

## error
- kind: function
- usage: error(message) | error(errorObject)
- summary: Raise an error.

Stops with an error of your own, when your script cannot go on.

### Arguments
    message       the text to show
    errorObject   or an error value to raise, such as CommandError("no", 2); other objects are not accepted

### Returns
    It never returns: it raises the error.

A try and catch around it continues in the catch part; otherwise the script ends and shows the message and line. See help errors.
More: man dksh-language.

Any value is turned into text for the message: error(5) has the message "5".

### Example
```dksh
try {
    error("the disk is full")
} catch (e) {
    print("problem: ${e.message}\n")
}
```
```output
problem: the disk is full
```

## status
- kind: command
- usage: status | status() | status(COMMAND)
- summary: The last command's exit status (like $? in bash); status(COMMAND) runs a command and gives its status, never raises.

Every command ends with an exit status: 0 means it worked, anything else means it failed or answered "no". In bash it is $?.

status           alone on a line, prints the last command's status
status()         gives the last status as a value
status(COMMAND)  runs COMMAND and gives its status as a value

### Arguments
    COMMAND   the command to run, typed as usual, without quotes around it

A failed command normally stops a script; status(COMMAND) never raises an error for that. Store or print its result.

In the branch of an `if` on a command, status is that command's own status, as $? is in bash: in the `else` after `if grep -q x file { }` it is 1 (2 if grep failed). A branch in which no command runs leaves the status as it was before the `if`.

More: man dksh-language.

The command's own messages are still printed: only the failure is held back. A missing command gives 127.

### Example
```dksh
var found = status(false)
print("${found}\n")
```
```output
1
```

### Example: asking whether a word is in a file
```dksh
file.write("fruit.txt", "apple\nbanana\n")
var code = status(grep -q cherry fruit.txt)
if (code == 1) {
    print("no cherries\n")
}
```
```output
no cherries
```

## Error
- kind: function
- usage: Error(message)
- summary: The base class of errors; extend it for your own.

Error(message) makes an error and error() raises it. error("text") does both, so you need Error mostly for your own kinds of error.

### Arguments
    message   what went wrong, as text (default "")

### Returns
    An error value (an object), not yet raised. Its fields, also what a caught e has:
    message      the text
    file         the file where it was raised, as text ("" until raised)
    line         the line number there (0 until raised)
    column       the position in that line (0 until raised)
    stack        a list of maps {function, file, line, column}, one for each call that led there ([] until raised)
    errorCode    dksh's code for a known mistake, such as "E0004", as text; otherwise null

class NoStock extends Error makes a new kind. Its init calls super.init(message) and may store more on self. catch (e: NoStock) takes only that kind; catch (e: Error) takes every error.

### Example
```dksh
class NoStock extends Error {
    var item = ""

    fn init(item) {
        super.init("out of ${item}")
        self.item = item
    }
}

try {
    error(NoStock("apples"))
} catch (e: NoStock) {
    print("${e.message}; reorder ${e.item}\n")
}
```
```output
out of apples; reorder apples
```

## CommandError
- kind: function
- usage: catch (e: CommandError); error(CommandError(message, status = 1))
- summary: A failed or missing command; has status and argv. Raise one yourself to end a function with a chosen status.

The error for a command that fails or is not found: Its status field is the exit status, its argv field the command and its words. catch (e: CommandError) takes only these.

    error(CommandError("jctl: bad option", 2))

### Arguments
    message   what went wrong, as text (default "")
    status    the exit status, 1 to 255 (default 1)
    argv      a list: the command and its words (default [])

### Returns
    An error value of kind CommandError, not yet raised. It has the fields of Error (help Error) and:
    status    the exit status, a whole number
    argv      a list of text: the command and its words; [] for one you made without them

Raise your own like this to end a function or script with a chosen status. return does not set the status, and exit ends the whole shell.
More: man dksh-language.

0 is accepted as a status but means nothing.

### Example
```dksh
try {
    sh -c 'exit 7'
} catch (e: CommandError) {
    print("the command ended with status ${e.status}\n")
}
```
```output
the command ended with status 7
```

## FileError
- kind: function
- usage: catch (e: FileError)
- summary: A file that could not be read or written; has path.

The kind of error you get when a file cannot be read or written: file.read, file.lines, file.write, file.append, and the redirections > >> < (which send a command's output into a file, or read its input from one).

Its path field is the file, its message says why. catch (e: FileError) takes only these errors, so other mistakes are not hidden.

### Arguments
    message   what went wrong, as text (default ""), when you make one yourself with FileError(message, path)
    path      the file it is about, as text (default "")

### Returns
    FileError(message, path) gives an error value, not yet raised, with the fields of Error (help Error) and:
    path    the file it is about, as text

### Example
```dksh
try {
    file.read("notes.txt")
} catch (e: FileError) {
    print("cannot read ${e.path}\n")
}
```
```output
cannot read notes.txt
```

### Example: using a default when there is no file yet
```dksh
var name = "stranger"
try {
    name = file.read("name.txt")
} catch (e: FileError) {
    print("no ${e.path}, using the default\n")
}
print("hello ${name}\n")
```
```output
no name.txt, using the default
hello stranger
```

## LockError
- kind: function
- usage: catch (e: LockError)
- summary: A file.lock that could not be had in time, or taken twice; a FileError, has path.

file.lock(path, fn) makes sure only one script at a time runs the function fn, by holding a lock file (help file.lock). LockError is the error you get when the lock cannot be had within the time allowed, or when you ask for a lock you already hold.

It is a kind of FileError, so its path is the lock file, and a catch (e: FileError) takes it as well.

### Arguments
    message   what went wrong, as text (default ""), when you make one yourself with LockError(message, path)
    path      the lock file, as text (default "")

### Returns
    LockError(message, path) gives an error value, not yet raised, with the fields of Error (help Error) and:
    path    the lock file, as text

### Example
```dksh
try {
    file.lock("backup.lock", fn() {
        file.lock("backup.lock", fn() {
            print("never printed\n")
        })
    })
} catch (e: LockError) {
    print("already locked: ${e.path}\n")
}
```
```output
already locked: backup.lock
```

## log
- kind: group
- usage: log.NAME(...)
- summary: Levelled log lines on standard error, for scripts that run unattended.

A group for scripts that run with nobody watching, such as from a timer or a service. Instead of print, write messages with a level that says how serious they are:
    log.debug   small details, hidden unless you ask for them
    log.info    normal progress
    log.warn    something looks wrong
    log.error   something failed
    log.fatal   give up: write the message and end the script

The messages go to standard error, the place for messages, so they do not mix with the results your script prints on standard output. log.setup chooses the level and where the lines go. help log.NAME explains one.

### Example
```dksh
log.setup({level: "warn"})
log.info("this is hidden")
log.warn("this is shown")
print("done\n")
```
```output
done
```

## log.debug
- kind: function
- usage: log.debug(message...)
- summary: Log a line at level debug, the label gray.

Write a detail that helps when you are hunting for a problem, but would be noise the rest of the time.

### Arguments
    message   one or more values to write

### Returns
    Nothing (null), whether or not the line was shown.

You can give several values, separated by commas; they are joined with spaces, as print does.

The line goes to standard error (the place for messages, apart from the results that print writes) as LEVEL: message. The label is colored only when standard error is a terminal, NO_COLOR is empty and TERM is not dumb.

Normally these lines are not shown, because the current level is info. To see them, call log.setup({level: "debug"}) or log.level("debug"), or set the environment variable DKSH_LOG_LEVEL=debug before running the script.

The levels from least to most serious are debug, info, warn, error and off.

### Example
```dksh
log.setup({level: "debug"})
log.debug("looking in folder", "photos")
print("done\n")
```
```output
done
```

## log.info
- kind: function
- usage: log.info(message...)
- summary: Log a line at level info, the label cyan.

Write a normal progress message: what the script is doing now.

### Arguments
    message   one or more values to write

### Returns
    Nothing (null), whether or not the line was shown.

You can give several values, separated by commas; they are joined with spaces, as print does.

The line goes to standard error (the place for messages, apart from the results that print writes) as LEVEL: message. The label is colored only when standard error is a terminal, NO_COLOR is empty and TERM is not dumb.

It is shown unless the level is set to warn, error or off (log.setup, log.level, DKSH_LOG_LEVEL; the default is info).

### Example
```dksh
var jobs = 3
log.info("starting", jobs, "jobs")
print("done\n")
```
```output
done
```

## log.warn
- kind: function
- usage: log.warn(message...)
- summary: Log a line at level warn, the label yellow.

Write a warning: something is not right, but the script goes on.

### Arguments
    message   one or more values to write

### Returns
    Nothing (null), whether or not the line was shown.

You can give several values, separated by commas; they are joined with spaces, as print does.

The line goes to standard error (the place for messages, apart from the results that print writes) as LEVEL: message. The label is colored only when standard error is a terminal, NO_COLOR is empty and TERM is not dumb.

It is shown unless the level is set to error or off (log.setup, log.level, DKSH_LOG_LEVEL; the default is info).

### Example
```dksh
var percent = 90
log.warn("disk is", "${percent}% full")
print("done\n")
```
```output
done
```

## log.error
- kind: function
- usage: log.error(message...)
- summary: Log a line at level error, the label red.

Write that something failed. The script goes on; to stop it too, use log.fatal or error().

### Arguments
    message   one or more values to write

### Returns
    Nothing (null), whether or not the line was shown.

You can give several values, separated by commas; they are joined with spaces, as print does.

The line goes to standard error (the place for messages, apart from the results that print writes) as LEVEL: message. The label is colored only when standard error is a terminal, NO_COLOR is empty and TERM is not dumb.

It is shown unless the level is set to off (log.setup, log.level, DKSH_LOG_LEVEL; the default is info).

### Example
```dksh
log.error("cannot reach the server")
print("done\n")
```
```output
done
```

## log.fatal
- kind: function
- usage: log.fatal(message...)
- summary: Log `FATAL: message` and end the script with status 1.

Write a last message and end the script, when it cannot go on.

### Arguments
    message   one or more values to write

### Returns
    It never returns: the script ends.

The line on standard error is FATAL: message.

The script then ends with exit status 1 (the number that tells whoever started it that it failed), as exit(1) does. try and catch cannot stop this, and traps for EXIT (code registered with trap to run when the script ends) still run.

With the level set to "off", no line is written, but the script still ends.

### Example
```dksh
var disk_ok = true
if (!disk_ok) {
    log.fatal("the disk is gone")
}
print("fine\n")
```
```output
fine
```

## log.setup
- kind: function
- usage: log.setup(options = {})
- summary: Choose the level, timestamps, a log file, the journal and a name.

Choose how the log functions behave, once near the start of a script. Give only what you want to change.

### Arguments
    options   a map of the settings below (default {}: change nothing)

### Settings
    level        "debug", "info", "warn", "error" or "off" (default "info")
    timestamps   true: start each screen line with the time (default false)
    file         add every line that is shown to this file, with the time; null stops that (default null)
    journal      true: also send lines to the system log with the logger program; skipped silently if it is not installed (default false)
    name         the program name for the journal; null for the default, dksh

### Returns
    Nothing (null).

An unknown option, a wrong type or a file that cannot be written is an error.
More: man dksh-language.

### Example
```dksh
log.setup({level: "warn"})
log.info("hidden")
print("${log.level()}\n")
```
```output
warn
```

### Example: keeping a copy of the lines in a file
```dksh
log.setup({file: "backup.log"})
log.warn("disk is nearly full")
print("${"WARN: disk is nearly full" in file.read("backup.log")}\n")
```
```output
true
```

## log.level
- kind: function
- usage: log.level(name = none)
- summary: The current level's name; with an argument, set it.

Ask which log level is in use, or set it. The level is the lowest seriousness that gets written: debug, info (the default), warn, error or off.

### Arguments
    name   "debug", "info", "warn", "error" or "off"; leave out to ask

### Returns
    With no argument: the current level's name, as text.
    With a name: nothing (null).

With a name, such as log.level("error"), it sets the level; a name that is not one of the five is an error.

The environment variable DKSH_LOG_LEVEL (a setting given to the script from outside, as in DKSH_LOG_LEVEL=debug dksh backup.dksh) is read the first time logging is used, and a call in the script overrides it.

Level names are lower case: "INFO" is an error.

### Example
```dksh
log.level("error")
print("${log.level()}\n")
```
```output
error
```

### Example: seeing the default
```dksh
print("${log.level()}\n")
```
```output
info
```

## flow.retry
- kind: function
- usage: flow.retry(times, fn, {delay: 0, backoff: 1})
- summary: Call fn until it returns without an error; at most `times` calls.

Runs a function again when it fails, for things such as network requests.

### Arguments
    times   the most tries, 1 or more
    fn      the function to run; it takes no arguments

### Settings
    delay     seconds to wait after a failure, 0 or more (default 0)
    backoff   the delay is multiplied by this after each failure, more than 0 (default 1)

### Returns
    What fn returns on the first try that works. When none works, it raises the last error instead.

When every try fails, the last error is raised. exit, Ctrl-C and a timeout are not retried.
More: man dksh-language.

### Example
```dksh
var tries = 0
var answer = flow.retry(5, fn() {
    tries += 1
    if (tries < 3) {
        error("not ready yet")
    }
    return "ready"
})
print("${answer} after ${tries} tries\n")
```
```output
ready after 3 tries
```

## flow.waitFor
- kind: function
- usage: flow.waitFor(fn, seconds, interval = 0.5)
- summary: Call fn every interval seconds until it returns true; false when the time is up.

Keep checking until something becomes true, such as a file appearing.

### Arguments
    fn         the check: a function with no arguments that returns true (ready) or false (not yet); anything else is an error
    seconds    the longest time to keep checking, 0 or more; fn is called at least once
    interval   the pause between checks, in seconds, more than 0 (default 0.5)

### Returns
    true as soon as fn returns true; false when the time is up. The false is not an error, so look at it.

### Example
```dksh
var checks = 0
var ready = flow.waitFor(fn() {
    checks += 1
    return checks >= 3
}, 5, 0.01)
print("${ready}\n")
```
```output
true
```

### Example: handling the case where it never happens
```dksh
var seen = flow.waitFor(fn() {
    return exists("done.txt")
}, 0.05, 0.01)
if (!seen) {
    print("done.txt did not appear\n")
}
```
```output
done.txt did not appear
```

## flow.timeout
- kind: function
- usage: flow.timeout(seconds, fn)
- summary: Call fn; raise `timed out after N seconds` when it takes longer.

Run a function but do not let it take forever.

### Arguments
    seconds   the longest it may take: more than 0, at most a year
    fn        the function to run; it takes no arguments

### Returns
    What fn returns, when it finishes in time. Otherwise it raises an error instead.

If it takes longer, an error "timed out after N seconds" is raised, which try and catch can take.

A program fn started is told to stop (SIGTERM), and killed (SIGKILL) two seconds later. The time is checked between statements, so a loop with an empty body is not stopped. Limits can be nested, up to 8 deep.

### Example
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

## debug.gc
- kind: function
- usage: debug.gc()
- summary: Collect garbage now: `{live, collections}`.

dksh frees memory that your script no longer uses, by itself; this is called garbage collection. debug.gc() makes it happen right now and reports how much memory is still in use. It is for looking into memory use, not something a normal script needs.

It takes no arguments.

### Returns
    A map (a set of named values):
    live           the bytes held by values still in use after the collection, a whole number
    collections    how many collections have happened so far, a whole number

### Example
```dksh
var info = debug.gc()
print("${info.live > 0}\n")
```
```output
true
```

## debug.noLeak
- kind: function
- usage: debug.noLeak(fn, {runs: 50, slack: 262144})
- summary: Fail when calling `fn` many times keeps growing live memory.

Check that calling a function many times does not use more and more memory. A "leak" is memory something still holds, such as a list that only grows.

### Arguments
    fn   the function to call; it takes no arguments

### Settings
    runs    how many more times to call it, at least 1 (default 50)
    slack   bytes of growth to forgive, 0 or more (default 262144)

### Returns
    When it passes, a map (a set of named values):
    growth    how many bytes live memory grew, a whole number (it may be 0 or below)
    perRun    growth divided by runs, rounded toward zero
    When the growth is over slack, it raises an error instead.

It calls fn once, measures memory, calls fn runs more times and measures again. Growth over slack is an error.

### Example
```dksh
fn steady() {
    var row = [1, 2, 3]
}

print("${debug.noLeak(steady).growth < 262144}\n")
```
```output
true
```

## debug.gcStress
- kind: function
- usage: debug.gcStress(n, fn)
- summary: Run `fn` collecting garbage every `n` allocations.

A tool for hunting memory bugs: it runs a function while collecting garbage (freeing unused memory) very often. It finds values the program holds where the collector cannot see them, which would otherwise show up only rarely.

### Arguments
    n    collect every n memory requests, a whole number, 1 or more
    fn   the function to run; it takes no arguments

### Returns
    What fn returns.

With a small n it is slow. dksh --test --gc-stress=N does the same for all tests.

### Example
```dksh
var count = debug.gcStress(50, fn() {
    var words = []
    for (i in 0..100) {
        list.push(words, "word${i}")
    }
    return len(words)
})
print("${count}\n")
```
```output
100
```

## errors
- kind: topic
- summary: try, catch and finally.
- aliases: try, catch, finally

A failing command, a missing file or a wrong value raises an error. An uncaught one stops the script and shows the line. To handle it:

    try {
        the code that may fail
    } catch (e) {
        what to do
    } finally {
        always runs (optional)
    }

catch (e: Type) takes only that class and those built on it; the first catch that fits is used. A try needs a catch, a finally or both.

An error passes up through the functions that called the failing one until a try catches it, so a function that may fail needs nothing special: put the try where something can be done about it.

Classes: Error, CommandError (status, argv), FileError (path), LockError. Raise with error(). e has message, file, line, column and stack.

For commands: cmd || true ignores a failure, if ! cmd acts on it.

More: man dksh-language.

### Example
```dksh
try {
    mkdir nosuch/folder
} catch (e) {
    print("could not make the folder, status ${e.status}\n")
} finally {
    print("done\n")
}
```
```output
could not make the folder, status 1
done
```

## debugger
- kind: topic
- summary: Stepping through a script: dksh --debug.
- aliases: --debug, debug

Run a script one line at a time and look at its variables:

    dksh --debug script.dksh

It stops before the first statement. debug.breakpoint() in a script also stops there. The commands are like gdb's:

    s / n            step into a call / run it in one go
    finish, c        run to the return / to the next stop
    b WHERE          breakpoint: LINE, FILE:LINE or function name
    p EXPR           print a value
    bt, list         the call stack, the source
    help, q          all commands, quit

Without a terminal, give each command with --ex.

More: man dksh-scripting.

### Example
```dksh
var total = 40 + 2
debug.breakpoint()
print("${total}\n")
```
```output
42
```

## dap
- kind: topic
- summary: Debugging from an editor: dksh --dap.
- aliases: --dap, DAP

DAP (Debug Adapter Protocol) is how code editors talk to debuggers: breakpoints beside lines, calls, variables, stepping. It is the same debugger as dksh --debug (help debugger).

Your editor starts dksh --dap itself; see editors/README.md to set it up. The launch request takes program (required), args, cwd, env and stopOnEntry. Breakpoints take a condition and a log message.

Limits: the script's input is empty (input() gives null). Hit counts are not supported. $( ), | steps, subshell and & are stopped in only if the editor supports child debug sessions. It cannot attach to a running script. Stop ends the script's programs too.
Without an editor:
    dksh --debug --ex step --ex "print a" --ex "continue" script.dksh
If it does not work, check that dksh is on the editor's PATH.

More: man dksh(1), and docs/shell.md.

### Example
```dksh
# an editor runs this kind of script; you can also try the debugger without one
file.write("count.dksh", 'var a = 1
print("${a}\n")
')
var me = sys.exe()
$me --debug --ex step --ex "print a" --ex "continue" count.dksh 2>&1
```
```output
top level at count.dksh:1
1	var a = 1
(dksh) step
2	print("${a}\n")
(dksh) print a
1
(dksh) continue
1
[script ended with status 0]
```

## crash-dump
- kind: topic
- summary: Save the state of a failed script: --dump-on-error.
- aliases: --dump-on-error, --postmortem, postmortem

A crash dump records the state of a script when it failed, to look at later or send with a bug report.

    dksh --dump-on-error=crash.json script.dksh

writes it when an uncaught error ends the script: the error, the calls with their variables, and the source.

    dksh --postmortem crash.json

opens it with debugger commands (help debugger): bt, frame N, up, down, p EXPR, info locals, list, and c or q to leave. Nothing runs.

A script that ends well writes no dump, and neither does an error that a `try` catches. p and info locals look at the frame you are in: `up` goes to the caller to see its variables.

The dump holds the values of variables, which may include secrets; check it before you send it.
More: man dksh-scripting.

### Example
```dksh
file.write("bad.dksh", 'var count = 3
error("boom")
')
var me = sys.exe()
var failed = status($me --dump-on-error=crash.json bad.dksh)
$me --postmortem crash.json --ex 'p count' --ex q 2>&1
```
```output
dksh crash dump of bad.dksh. "help" lists the commands, "q" leaves.

error: boom
This is a crash dump: it is only looked at. bt, frame, up, down, p, info locals and list work; c or q leaves.
top level at bad.dksh:2
2	error("boom")
(dksh) p count
3
(dksh) q
```

## trace
- kind: topic
- summary: Watching a run: -x, --trace, --coverage, --profile.
- aliases: -x, --trace, --coverage, --profile, coverage, profile, tracing

Ways to watch a run. Put the option before the script name, as in dksh -x script.dksh:
    -x               show each command, values filled in, before it runs
    --trace=FORMAT   text, calls (also function calls) or json
    --coverage[=F]   which lines ran: a summary, or JSON in file F
    --profile[=F]    time spent in each function and program

Traces go to standard error, or are added to the file named in DKSH_TRACE_FILE. Work in $( ), a | step, subshell or & is not measured by coverage and profile.
More: man dksh(1).

### Example
```dksh
file.write("hello.dksh", 'var who = "Ann"
echo hello $who
')
var me = sys.exe()
$me -x hello.dksh 2>&1
```
```output
+ hello.dksh:2: echo hello Ann
hello Ann
```
