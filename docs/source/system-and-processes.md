# System and processes

## exit
- kind: command
- usage: exit [N]
- summary: End the shell with status N.

Stops the script (or closes the shell at the prompt) right there.

N is the exit status, a whole number from 0 to 255 handed back to whoever started the program: 0 means success, anything else means something went wrong. A larger or a negative number wraps around (256 becomes 0, -1 becomes 255), and one that is not a whole number is an error. Leave N out to use the status of the last command.

`defer` blocks and the trap("EXIT", ...) handler still run. In a subshell block it leaves only the subshell.

More: man dksh-language.

### Example
```dksh
echo before
exit 0
echo after
```
```output
before
```

### Example: run a cleanup on the way out
```dksh
trap("EXIT", sig => print("cleaning up\n"))
echo working
exit 0
```
```output
working
cleaning up
```

## jobs
- kind: command
- usage: jobs [-lp]
- summary: List background jobs.

A job is a command the shell is keeping track of: one you started with `&` (in the background), or paused with Ctrl-Z. jobs prints one line for each:

    [1]+  Running    sleep 100

    [1]        the job number; %1 names it to fg, bg, wait, kill
    +          the job used when you name none
    -l         also show the process id
    -p         show only the process ids

At the prompt, a finished job is reported as Done, or with how it failed
(Exit 3, Terminated, Killed). In a script, it can still show as Running
until `wait` collects it.

More: man dksh-scripting.

### Example
```dksh
sleep 0.1 &
jobs
wait
```
```output
[1]+  Running    sleep 0.1 &
```

## fg
- kind: command
- usage: fg [%N]
- summary: Bring a job to the foreground.

A job is a command started with `&`, or one you paused with Ctrl-Z. fg puts it in the foreground: the shell waits for it, and what you type goes to it. A paused job starts running again.

    fg        the current job (the newest one)
    fg %2     job number 2, as `jobs` numbers them

fg first shows the job's command, then waits. Its exit status (0 for success) is that of the job.

At the prompt:
    sleep 100         (press Ctrl-Z: the program pauses)
    fg                it carries on; Ctrl-C ends it

With no job to bring forward, or a number that does not exist, you get an error.

### Example
```dksh
sleep 0.1 &
fg
echo done
```
```output
done
```

## bg
- kind: command
- usage: bg [%N]
- summary: Let a stopped job run in the background.

Ctrl-Z pauses the program you are running. bg lets it carry on in the background, so you get your prompt back while it works.

    bg        the current job (the newest one)
    bg %2     job number 2, as `jobs` numbers them

At the prompt:

    sleep 100         (press Ctrl-Z: the program pauses)
    bg                it runs again, and you can type other commands

bg refuses a job stopped in the middle of a loop, function, list of commands or |> chain: use `fg` for it, or `kill %N` to end it.

With no job, or a number that does not exist, you get an error.
More: man dksh.

### Example
```dksh
try {
    bg
} catch (e) {
    print("${e.message}\n")
}
```
```output
bg: no current job
```

## wait
- kind: command
- usage: wait [-n | %N | PID]
- summary: Wait for background jobs to finish.

A command ending in `&` runs in the background. wait pauses until such jobs have finished.
  wait      every job; status 0 however they ended
  wait %1   job number 1; gives its status (%+ is the newest job)
  wait 1234 the job with that process id, as `jobs -p` prints it
  wait -n   whichever ends first; gives its status (127 with no jobs)

The status is the number a program ends with: 0 for success. A failed job makes `wait %1` or `wait -n` stop the script; write status(wait %1) to look at the number instead.
More: man dksh(1).

A job number that does not exist is an error. A job ended by a signal gives 128 plus the signal number: 143 after kill %1.

### Example
```dksh
echo hello > greeting.txt &
wait
cat greeting.txt
```
```output
hello
```

### Example: see how one job ended
```dksh
sh -c "exit 3" &
var code = status(wait %1)
print("the job ended with ${code}\n")
```
```output
the job ended with 3
```

## disown
- kind: command
- usage: disown [%N]
- summary: Forget a job, so it is not signalled when the shell ends.

A job is a command you started with `&` or paused with Ctrl-Z. When your terminal goes away (a closed window, a dropped remote connection), the shell tells its jobs to end. disown takes a job off that list.

    disown       the newest job
    disown %2    job number 2, as `jobs` numbers them

The program keeps running, but fg, bg, wait and kill %N can no longer reach it. A paused job cannot be resumed once the shell is gone.

More: man dksh-scripting.

### Example
```dksh
sleep 0.1 &
disown
jobs
echo gone from the list
```
```output
gone from the list
```

## kill
- kind: command
- usage: kill [-s SIGNAL | -SIGNAL] PID|%N... | kill -l [N]
- summary: Send a signal to processes or jobs.

A signal is a short message to a running program, usually asking it to end.

Targets (one or more):
    1234    a process id: the number of a running program
    %1      job number 1, a command you started with `&` (see `jobs`)
    %%      the current job (the newest one); %+ is the same

Signal (without one it is TERM, a polite "please finish"):
    -TERM   by name (or -s TERM)
    -9      by number: KILL, which a program cannot refuse
    -0      send nothing; only ask whether the process exists
    -l      list the signals

The status is 1 if something could not be signalled, 2 for an unknown signal.

More: man dksh-language.

-0 also fails, with status 1, for a process you may not signal. A pid of 0 means every process of your own group, you included.

### Example
```dksh
sleep 10 &
kill %1
if ! wait %1 {
    echo stopped
}
```
```output
stopped
```

## exec
- kind: command
- usage: exec CMD [ARG...]
- summary: Replace the shell with CMD.

The shell normally starts a program and waits for it. exec instead turns the shell itself into that program: nothing after it in the script runs. Use it at the end of a script that only sets things up.

    CMD       a program, found on PATH or given as a path
    ARG...    the words handed to it

CMD must be a program, not a built-in command or your own function. `defer` blocks and trap("EXIT", ...) do not run, because the shell is gone. With no CMD it does nothing.

A program that is not found is an error (status 127) you can catch. Inside a subshell block only the subshell is replaced.

### Example
```dksh
exec echo gone
echo never
```
```output
gone
```

### Example: set things up, then hand over
```dksh
env.GREETING = "hello"
exec printenv GREETING
```
```output
hello
```

## umask
- kind: command
- usage: umask [-S] [MODE]
- summary: Show or set the file creation mask, in octal.

Each file says who may read (4), write (2) and run (1) it: you, your group and everyone else. The umask lists what a new file must NOT get, as one octal digit for each:
  umask 022    others may read your new files, not change them
  umask 077    new files are private to you

  umask        show the mask
  umask MODE   set it (octal only)
  umask -S     show what is still allowed

It does not change files that already exist.
More: man dksh(1).

### Example
```dksh
umask 027
umask
```
```output
0027
```

### Example: make a file only you can read
```dksh
umask 077
echo secret > notes.txt
stat -c %a notes.txt
```
```output
600
```

## ulimit
- kind: command
- usage: ulimit [-HS] [-a] [-cdflmnstuv] [N|unlimited]
- summary: Show or set resource limits.

The system caps how much a program may use. ulimit shows or changes the caps for this shell and the programs it starts.

    -n open files     -t CPU seconds     -u processes
    -s stack (kB)     -v virtual memory (kB)     -c crash dump size
    -f size of a written file (used with no letter)

    ulimit -n              show it
    ulimit -n 1024         set it
    ulimit -a              list every limit

-S is the soft limit (in force now), -H the hard one (its ceiling); setting with neither sets both. Only root (the administrator) can raise a hard limit, so a lowered one stays lowered in that shell.

More: man dksh-language.

### Example
```dksh
ulimit -n
```

## exit
- kind: function
- usage: exit(status = 0)
- summary: End the script.

Stops the script right away; nothing after it runs.

### Arguments
    status    a whole number from 0 to 255 telling whoever ran the script how it went: 0 (the default) is success, anything else a problem. A number outside that range wraps around (256 becomes 0, -1 becomes 255).

### Returns
    It never returns: the script ends at this call.

`defer` blocks and the trap("EXIT", ...) handler still run. try/catch cannot stop an exit. Inside a subshell block it ends only the subshell.

### Example
```dksh
print("a\n")
exit(0)
print("b\n")
```
```output
a
```

### Example: stop early when there is nothing to do
```dksh
var files = glob("*.log")
if (len(files) == 0) {
    print("nothing to do\n")
    exit(0)
}
print("found ${len(files)}\n")
```
```output
nothing to do
```

## trap
- kind: function
- usage: trap(signal, fn)
- summary: Run fn when a signal arrives, or at "EXIT". fn takes the signal name.

A signal is a short message to a running program: INT when you press Ctrl-C, TERM when something asks it to stop. trap lets your script react, typically to tidy up.

### Arguments
    signal   "INT", "TERM", "HUP" and so on, or its number; "EXIT" means "when the script ends", even after an error
    fn       a function that is given the signal's name; leave it out (or give null) to put back the normal behavior

### Returns
    Nothing (null).

A signal with no trap of its own that ends the script skips the "EXIT" function: to tidy up then too, trap that signal and call exit in its function.

Your function waits until the running program has finished. KILL and STOP cannot be trapped.

At the prompt a program that is running has the terminal, so Ctrl-C goes to it; your script hears of it when the program ends because of it. A press that lands just as the program is finishing reaches nobody, and a loop of short programs carries on: press Ctrl-C again. Other shells do the same.

More: man dksh-language.

### Example
```dksh
trap("EXIT", sig => print("bye\n"))
print("hi\n")
```
```output
hi
bye
```

### Example: remove a temporary file however the script ends
```dksh
file.write("work.tmp", "data")
trap("EXIT", sig => file.remove("work.tmp"))
print("working\n")
```
```output
working
```

## kill
- kind: function
- usage: kill(pid, signal = "TERM")
- summary: Send a signal to a process.

A signal is a short message to a running program, usually asking it to end.

### Arguments
    pid       the process id, the number of a running program. A negative number means a whole process group (related programs).
    signal    a name ("TERM", "HUP", "KILL") or a number. Left out it is "TERM", a polite "please finish". "KILL" cannot be refused. 0 sends nothing and only asks whether the process exists.

### Returns
    Nothing (null) when a signal is sent.
    With signal 0: true when the process exists (even one you may not signal), false when it does not.

It raises an error if there is no such process or you may not signal it (not with signal 0).

For a job such as %1, use the kill command: kill %1.

### Example
```dksh
trap("USR1", s => print("got ${s}\n"))
kill(sys.pid(), "USR1")
sleep(0.05)
print("end\n")
```
```output
got USR1
end
```

## sleep
- kind: function
- usage: sleep(seconds)
- summary: Wait; fractions are allowed.

Pauses the script for a while, for instance between two tries.

### Arguments
    seconds    a number: 2, or 0.5 for half a second. 0 or more.

### Returns
    Nothing (null), once the time is over or the wait was ended early.

Ctrl-C or a signal you have trapped ends the wait early. Text such as "1" is not accepted: use int() or float(), or time.duration("1m30s") to get seconds from text.

Written as a command (sleep 2), it is the system's program, not this function: what it accepts depends on the system, and a trapped signal waits until it ends.

### Example
```dksh
sleep(0.01)
print("woke\n")
```
```output
woke
```

### Example: give the time as text
```dksh
sleep(time.duration("20ms"))
print("done\n")
```
```output
done
```

## sys
- kind: group
- usage: sys.NAME(...)
- summary: The system and this script.

The sys functions answer questions about the computer a script runs on and about the script itself: the operating system, the user, memory, processors, where the script's file is, whether a program is installed. Write the group's name, a dot and the function's name: sys.user().

`help sys.NAME` explains one of them.

Many give back a map, a set of named values; you read one with a dot, as in sys.user().name.

### Example
```dksh
if (sys.which("sh") != null) {
    print("sh is installed\n")
}
```
```output
sh is installed
```

### Example: adapt to the machine
```dksh
var workers = sys.cpuCount()
print("can run ${workers} jobs at once\n")
```

## sys.hostName
- kind: function
- usage: sys.hostName()
- summary: The name of this machine.

Asks for the computer's host name (what it calls itself on a network). It takes no arguments. Handy in messages and file names when a script runs on several machines.

### Returns
    The host name, as text. If the system cannot tell it, that is an error.

### Example
```dksh
var name = sys.hostName()
print("running on ${name}\n")
```

## sys.pid
- kind: function
- usage: sys.pid()
- summary: The process id of the shell.

Every running program has a number, its process id, that tells it apart. This is for the shell running your script. It takes no arguments.

### Returns
    The process id, a whole number.

### Example
```dksh
print("my process id is ${sys.pid()}\n")
```

### Example: make a temporary file name of your own
```dksh
var name = "work-${sys.pid()}.tmp"
file.write(name, "data")
print("${exists(name)}\n")
```
```output
true
```

## sys.uuid
- kind: function
- usage: sys.uuid()
- summary: A random UUID (version 4), as text.

Makes a new unique name from the system's random source (never from math.seed). It takes no arguments.

Use it for temporary names and identifiers, not as a secret.
More: man dksh-language.

### Returns
    Text of 36 characters, lower case, such as 3f2b8c1e-9d4a-4f6b-8a1c-5e7d2b9f0a34.

### Example
```dksh
var id = sys.uuid()
print("${len(id)} ${text.count(id, "-")}\n")
```
```output
36 4
```

## sys.user
- kind: function
- usage: sys.user()
- summary: Map with name, uid, gid, home and groups.

Tells you who is running the script. It takes no arguments. Read one value of the answer with a dot: sys.user().home.

### Returns
    A map (a set of named values):
    name      the user name, as text; null when the system has no account for this user number
    uid       the user's number, a whole number
    gid       the number of the user's main group
    home      the home directory, as text; null when there is no account
    groups    a list of the names of the groups the user is in (a group with no name is its number, as text)

### Example
```dksh
var me = sys.user()
print("hello ${me.name}, your files are in ${me.home}\n")
```

### Example: check for membership of a group
```dksh
if ("sudo" in sys.user().groups) {
    print("may use sudo\n")
} else {
    print("may not use sudo\n")
}
```

## sys.uid
- kind: function
- usage: sys.uid()
- summary: The user id of the shell.

Every user account has a number. This asks for the one the shell is running as. It takes no arguments.

### Returns
    The user's number, a whole number. 0 is root, the administrator account.

### Example
```dksh
print("user number ${sys.uid()}\n")
```

## sys.isRoot
- kind: function
- usage: sys.isRoot()
- summary: Is the shell running as root (user id 0).

Root is the administrator account, which may change anything on the system. It takes no arguments.

The answer is yes for root, including a program started with sudo (the command that runs something as root). A user who may use sudo is not root until the program is started with it.

Check it at the top of a script that needs those rights, to give a clear message instead of failing halfway.

### Returns
    true when the shell runs as root (user number 0), otherwise false.

### Example
```dksh
if (sys.isRoot()) {
    print("running as root\n")
} else {
    print("run this with sudo to change system files\n")
}
```

## sys.scriptDir
- kind: function
- usage: sys.scriptDir()
- summary: The directory of the file this call is written in.

Finds the folder holding the script file, so the script can find files kept beside it, wherever it was started from. It takes no arguments.

### Returns
    The full path of that folder, as text.
    null (no value) at the prompt and in `dksh -c`, where there is no file.

### Example
```dksh
print("${sys.scriptDir() == cwd()}\n")
```
```output
true
```

### Example: read a file that sits beside the script
```dksh
file.write("greeting.txt", "hello")
var beside = path.join(sys.scriptDir(), "greeting.txt")
print("${file.read(beside)}\n")
```
```output
hello
```

## sys.ppid
- kind: function
- usage: sys.ppid()
- summary: The process id of the parent of the shell.

Every running program has a number, its process id. This asks for the one of the program that started this shell, for instance your terminal or another script. It takes no arguments.

### Returns
    That process id, a whole number.

### Example
```dksh
print("started by process ${sys.ppid()}\n")
```

## sys.os
- kind: function
- usage: sys.os()
- summary: The operating system: id, name, like, version, versionId, pretty and codename.

Use it to act differently on different systems. It takes no arguments.

It reads /etc/os-release, or /usr/lib/os-release. With neither file, that is an error on Linux; the BSDs and macOS then answer from what the kernel says. For what dksh was built for, use sys.platform.

More: man dksh-language.

### Returns
    A map (a set of named values). A value the system does not give is null.
    id           short name to test against: "ubuntu", "fedora"
    name         the name to show people
    like         a list of the ids it is based on; empty when there are none
    version      the version as people read it, such as "24.04 LTS"
    versionId    the version as a short number, such as "24.04"
    pretty       the whole name with its version
    codename     the release's code name, such as "noble"

### Example
```dksh
var os = sys.os()
print("this is ${os.id}\n")
```

### Example: choose a command by system
```dksh
var os = sys.os()
var ids = [os.id] + os.like
if ("debian" in ids) {
    print("install with apt\n")
} else {
    print("use your system's package tool\n")
}
```

## sys.which
- kind: function
- usage: sys.which(name)
- summary: The full path of a program on PATH, or null.

The test for "is this tool installed?" before running it.

### Arguments
    name    the program's name, such as "curl", or a path to a file

### Returns
    The full path of the first runnable file with that name, as text.
    null (no value) when there is none, or when name is empty.

It looks through PATH (the list of directories searched for programs), in order. A name with a / in it is not searched for: that file itself is checked.

It only finds program files, not dksh's built-in commands or your functions.

### Example
```dksh
if (sys.which("sh") != null) {
    print("sh is installed\n")
}
```
```output
sh is installed
```

### Example: stop with a clear message when a tool is missing
```dksh
if (sys.which("no-such-program-x") == null) {
    print("please install no-such-program-x first\n")
}
```
```output
please install no-such-program-x first
```

## sys.platform
- kind: function
- usage: sys.platform()
- summary: What this dksh was built for, fixed when it was compiled: a map with os ("linux", "freebsd", ...), arch, abi and libc.

Says what the dksh program running your script was made for. It takes no
arguments.

Tested: Linux x86_64 and aarch64, FreeBSD, NetBSD and OpenBSD on x86_64,
macOS on both. Someone who builds dksh for another processor gets its name,
such as "arm" or "riscv64", and its abi, such as "gnueabihf".

It reads no files. Use it when a script must differ between Linux and a BSD.
To learn which distribution is installed, use sys.os.

### Returns
    A map (a set of named values):
    os      "linux", "freebsd", "netbsd", "openbsd" or "macos"
    arch    the processor, as text: "x86_64" or "aarch64" in tested builds
    abi     "none" (the usual Linux build, the BSDs, macOS), "gnu" (Linux with glibc) or "musl" (Linux with musl)
    libc    true when dksh uses the system C library, otherwise false

### Example
```dksh
var p = sys.platform()
print("built for ${p.os} on ${p.arch}\n")
```

### Example: act differently on a BSD
```dksh
if (sys.platform().os == "linux") {
    print("Linux\n")
} else {
    print("not Linux\n")
}
```

## sys.exe
- kind: function
- usage: sys.exe()
- summary: The absolute path of the running dksh, to run the shell that runs the script.

Finds the dksh program itself. It takes no arguments.

Use it when a script starts another dksh, so it gets this same one and not whichever comes first on PATH. Put it in a variable and run it with $ in front.

### Returns
    The full path of the running dksh, as text. If the system cannot say where it is, that is an error.

### Example
```dksh
var me = sys.exe()
$me -c 'echo hello from another dksh'
```
```output
hello from another dksh
```

## sys.version
- kind: function
- usage: sys.version()
- summary: The version of dksh that runs the script, as a map.

It takes no arguments.

To stop a script on a dksh that is too old, sys.requires does it for you.

### Returns
    A map (a set of named values):
    major, minor, patch    the three numbers of the version, as whole numbers
    pre                    the text after the dash, such as "alpha.5" or "rc.1"; null (no value) for a release
    text                   the whole version as text, such as "1.2.3-rc.1"

### Example
```dksh
print("dksh ${sys.version().text}\n")
```

### Example: tell a test version from a release
```dksh
var v = sys.version()
if (v.pre == null) {
    print("a release\n")
} else {
    print("a test version\n")
}
```

## sys.requires
- kind: function
- usage: sys.requires(version)
- summary: End the script with a clear error when dksh is older than version.

Put it first in a script that uses a newer feature, so an old dksh says so at once instead of failing halfway.

### Arguments
    version    the oldest dksh that will do, as text "MAJOR.MINOR.PATCH", or like "0.16.0-alpha.6"

### Returns
    Nothing (null) when this dksh is new enough. When it is older, it raises an error instead of returning.

An older dksh ends the script with "this script needs dksh ... or newer" (try/catch can catch it). A test version comes before its release.

A dksh too old to have sys.requires gives an unknown-function error.

### Example
```dksh
sys.requires("0.0.1")
print("new enough\n")
```
```output
new enough
```

### Example: see what happens on a dksh that is too old
```dksh
try {
    sys.requires("999.0.0")
} catch (e) {
    print("this dksh is too old\n")
}
```
```output
this dksh is too old
```

## sys.arch
- kind: function
- usage: sys.arch()
- summary: The machine type, such as x86_64 or aarch64.

Asks what kind of processor the machine has. It takes no arguments. Use it to pick the right file to download or install.

The words are Zig's names for processor types (Zig is the language dksh is written in), the same as sys.platform().arch, on every system: x86_64, x86, aarch64, arm, riscv64, riscv32, powerpc64le, powerpc64, powerpc, s390x, loongarch64, mips64, mips, sparc64 and the rest of that list. The `uname` program spells some differently (amd64, i686, armv7l, ppc64le); those are translated. A machine type not known is given as `uname` wrote it.

### Returns
    The processor type, as text, such as "x86_64" or "aarch64".

### Example
```dksh
print("this machine is ${sys.arch()}\n")
```

### Example: choose by processor
```dksh
switch (sys.arch()) {
    "x86_64" => {
        print("64-bit PC\n")
    }
    "aarch64" => {
        print("64-bit ARM\n")
    }
    else => {
        print("something else\n")
    }
}
```

## sys.kernel
- kind: function
- usage: sys.kernel()
- summary: The kernel release, such as 7.0.0-44-generic.

Asks for the version of the kernel: the core of the operating system, which talks to the hardware. It takes no arguments.

### Returns
    The kernel release, as text, such as "7.0.0-44-generic".

### Example
```dksh
print("kernel ${sys.kernel()}\n")
```

## sys.cpuCount
- kind: function
- usage: sys.cpuCount()
- summary: How many processors are online.

Counts the processors the system can use now. It takes no arguments. Handy to decide how many things to do at the same time.

### Returns
    A whole number, at least 1 (1 when the system does not say).

### Example
```dksh
print("${sys.cpuCount()} processors\n")
```

## sys.memory
- kind: function
- usage: sys.memory()
- summary: Memory in bytes: total, free, available, swapTotal and swapFree.

How much memory the machine has, and how much is free. It takes no arguments.

To ask "is there room?", use available rather than free. On Linux it is read from /proc/meminfo.

### Returns
    A map (a set of named values), each a whole number of bytes, or null when the system does not give it:
    total        all the memory
    free         memory nobody has touched
    available    what a program can get without swapping
    swapTotal    swap space: disk used when memory runs short
    swapFree     swap not in use

### Example
```dksh
var gib = sys.memory().total / 1073741824
print("${gib} GiB of memory\n")
```

### Example: check for room before a big job
```dksh
if (sys.memory().available > 100 * 1024 * 1024) {
    print("enough memory\n")
} else {
    print("not enough memory\n")
}
```

## sys.uptime
- kind: function
- usage: sys.uptime()
- summary: Seconds since the system started.

How long the computer has been running. It takes no arguments.

### Returns
    The number of seconds, as a float (a number with a fraction).

### Example
```dksh
var up = time.formatDuration(sys.uptime())
print("running for ${up}\n")
```

## sys.loadavg
- kind: function
- usage: sys.loadavg()
- summary: The load average: one, five and fifteen.

The load average says how busy the machine has been: roughly, how many programs were running or waiting to run. Compare it with sys.cpuCount(): a load above that number means work is queueing.

It takes no arguments.

### Returns
    A map (a set of named values) of floats (numbers with fractions):
    one        the average over the last minute
    five       the average over the last 5 minutes
    fifteen    the average over the last 15 minutes

### Example
```dksh
print("load in the last minute: ${sys.loadavg().one}\n")
```

### Example: is the machine busy?
```dksh
if (sys.loadavg().one > sys.cpuCount()) {
    print("busy\n")
} else {
    print("has room\n")
}
```

## sys.mounts
- kind: function
- usage: sys.mounts()
- summary: The mounted file systems: device, mountpoint, type and options.

A file system is mounted when a disk (or something that acts like one) is attached at a directory. It takes no arguments.

On Linux they come in the order of /proc/self/mounts. Spaces and other special characters in a name are given as they are, not as codes like \040.

### Returns
    A list of maps (sets of named values), one per mount, each value as text:
    device        what is mounted
    mountpoint    the directory where it appears
    type          the kind of file system, such as "ext4"
    options       the settings it was mounted with, such as "rw,relatime"

### Example
```dksh
for (m in sys.mounts()) {
    if (m.mountpoint == "/") {
        print("the root disk is ${m.type}\n")
        break
    }
}
```

## sys.users
- kind: function
- usage: sys.users()
- summary: The accounts of /etc/passwd: name, uid, gid, gecos, home and shell.

Lists the user accounts on this machine, from the file /etc/passwd. It takes no arguments.

Blank lines, comments and the `+` and `-` lines of NIS (an old way of sharing accounts over a network) are skipped. It works the same on Linux and the BSDs. Accounts that only a directory service (a central account server) knows are not in the file, so are not listed.

### Returns
    A list of maps (sets of named values), one per account, in the order of the file:
    name     the login name
    uid      the user's number, a whole number
    gid      the number of the user's main group, a whole number
    gecos    a comment, usually the person's full name; "" when there is none
    home     the home directory; "" when there is none
    shell    the program started at login; "" when none is given

### Example
```dksh
for (u in sys.users()) {
    if (u.uid == 0) {
        print("${u.name}\n")
    }
}
```

### Example: count the accounts
```dksh
print("${len(sys.users())} accounts\n")
```

## sys.groups
- kind: function
- usage: sys.groups()
- summary: The groups of /etc/group: name, gid and members.

A group is a named set of users that can be given rights together. It takes no arguments.

### Returns
    A list of maps (sets of named values), one per group, in the order of /etc/group:
    name       the group's name
    gid        its number, a whole number
    members    a list of the user names written in that line; it may be empty

### Example
```dksh
for (g in sys.groups()) {
    if (g.gid == 0) {
        print("group 0 is ${g.name}\n")
    }
}
```

## sys.services
- kind: function
- usage: sys.services()
- summary: The services of this system: name, enabled, running and manager.

A service is a program that runs in the background to provide something, such as a web server. It takes no arguments.

The system's own manager is asked: systemctl on Linux with systemd, dinitctl on Linux with dinit (FenrirOS), rcctl on OpenBSD, service on FreeBSD, the scripts of /etc/rc.d on NetBSD, launchctl on macOS.

Some managers cannot say everything cheaply: FreeBSD does not say what is running; NetBSD keeps what is enabled in rc.conf, a shell script, so it says neither; macOS does not say what is enabled; systemd gives no enabled for a unit with no unit file of its own name.

dinit says what runs only to a user the control socket admits (root), so for anyone else running is null, and enabled is whether a boot.d directory beside the service files (/etc/dinit.d, /lib/dinit.d and the other directories dinit searches) has a link of that name.

It raises an error when there is no manager it knows. OpenRC, runit, s6 and sysvinit are not known: they are welcome from someone who runs one and can test it (src/services.dksh is a short script; `help` shows how each manager is asked). The OpenBSD and macOS parts are written from their documentation and not yet run.

### Returns
    A list of maps (sets of named values), one per service:
    name       the service's name, as text
    enabled    true if it starts by itself at boot, false if not, null (no value) if the manager cannot say
    running    true if it is running now, false if not, null if the manager cannot say
    manager    "systemd", "dinit", "rcctl" (OpenBSD), "service" (FreeBSD), "rc.d" (NetBSD) or "launchd" (macOS)

### Example
```dksh
for (s in sys.services()) {
    if (s.running == true) {
        print("${s.name}\n")
    }
}
```

## pty
- kind: group
- usage: pty.NAME(...)
- summary: A program on a pseudo-terminal: start it, read, write, resize, wait for it.

Some programs only behave properly when a person seems to be at a terminal: a shell, an editor, anything that draws a screen or asks for keys. A pipe (the output of one program fed to another) is not enough for them. A pseudo-terminal, or pty, is a pretend terminal that your script sits at the other end of.

    pty.spawn     start a program on one, and get a handle (the value you name it by)
    pty.read      see what it has written
    pty.write     type to it
    pty.ready     wait until one has something to say
    pty.resize    change its screen size
    pty.wait      wait for it to end
    pty.kill      send it a signal
    pty.close     end it and tidy up

Only bytes are passed along: dksh does not draw the program's screen.

### Example
```dksh
var p = pty.spawn(["echo", "hi"])
var out = ""
while (true) {
    var chunk = pty.read(p, {timeout: 2})
    if (chunk == null || chunk == "") {
        break
    }
    out = "${out}${chunk}"
}
print("${text.trim(out)}\n")
pty.close(p)
```
```output
hi
```

## pty.spawn
- kind: function
- usage: pty.spawn(argv, {cwd, env, clearEnv, rows, cols, controlling})
- summary: Start a program on a new pseudo-terminal and give its handle.

Start a program on a pretend terminal (see `help pty`).

### Arguments
    argv    a list of text: the program and its arguments, such as ["ls", "-l"]. No shell: no splitting at spaces, no * expanding.

### Settings
    cwd            folder to start in (default: the current one)
    env            a map of environment variables to add or change; a value of null removes one
    clearEnv       true starts from an empty environment (default false)
    rows, cols     screen size, 1 to 65535 (default 24 by 80)
    controlling    false: the pty is not the program's controlling terminal, the one Ctrl-C and job control belong to (default true)

### Returns
    A handle of type Pty, the value you give the other pty functions (help Pty). It has two fields:
    id     the number of this pty within the script, a whole number
    pid    the process id (the system's number) of the program

A program that cannot start is an error. At most 16 ptys may be open: pty.close the ones you are done with.

More: man dksh-language.

### Example
```dksh
var p = pty.spawn(["echo", "hi"])
print("${text.trim(pty.read(p, {timeout: 2}))}\n")
pty.close(p)
```
```output
hi
```

## pty.read
- kind: function
- usage: pty.read(p, {timeout, max})
- summary: What the program has written: bytes, as they are.

Collects output from a program started with pty.spawn.

### Arguments
    p   the program, from pty.spawn

### Settings
    timeout    seconds to wait, 0 or more; 0 looks once; left out, it waits for ever
    max        the most bytes to take at once, at least 1 (default 65536; never more than 1048576)

### Returns
    The bytes that arrived, as text, as soon as there are any.
    "" (empty text) when the time ran out with nothing.
    null when the program has hung up (ended its output) and all was read.

One read rarely gets everything, so read in a loop. One character can arrive in two reads: join the pieces first. Ctrl-C, a trapped signal and a time limit end the wait.

Lines end in \r\n, as on a terminal.

### Example
```dksh
var p = pty.spawn(["echo", "ready"])
var out = ""
while (true) {
    var chunk = pty.read(p, {timeout: 2})
    if (chunk == null || chunk == "") {
        break
    }
    out = "${out}${chunk}"
}
print("${text.trim(out)}\n")
pty.close(p)
```
```output
ready
```

## pty.write
- kind: function
- usage: pty.write(p, bytes)
- summary: Send bytes to the program, as if typed.

Types text into a program started with pty.spawn.

### Arguments
    p       the program, from pty.spawn
    bytes   the text to type; end with \n to press Enter

### Returns
    Nothing (null), once the program has taken all the bytes.

It waits until the program has taken it all. What you type is echoed back in the output (passwords too) unless the program turned echo off. Writing after the program has ended is an error, "the program has hung up", and so is writing after pty.close.
More: man dksh-language.

### Example
```dksh
var p = pty.spawn(["cat"])
pty.write(p, "x\n")
var got = pty.read(p, {timeout: 2})
print("${text.contains(got, "x")}\n")
pty.close(p)
```
```output
true
```

## pty.resize
- kind: function
- usage: pty.resize(p, rows, cols)
- summary: Change the size the program sees.

Sets a new screen size for a program started with pty.spawn, as if you had dragged the terminal window.

### Arguments
    p       the handle from pty.spawn
    rows    lines, 1 to 65535
    cols    columns (characters across), 1 to 65535

### Returns
    Nothing (null).

The system tells the program's foreground processes (with the signal called WINCH), so a full-screen program draws itself again.

### Example
```dksh
var p = pty.spawn(["sh", "-c", "sleep 0.3; stty size"])
pty.resize(p, 40, 100)
var out = ""
while (true) {
    var chunk = pty.read(p, {timeout: 2})
    if (chunk == null || chunk == "") {
        break
    }
    out = "${out}${chunk}"
}
print("${text.trim(out)}\n")
pty.close(p)
```
```output
40 100
```

## pty.wait
- kind: function
- usage: pty.wait(p, {timeout})
- summary: The program's exit status; null when it has not ended in time.

Waits for a program started with pty.spawn to end.

### Arguments
    p          the handle from pty.spawn

### Settings
    timeout    seconds to wait, 0 or more; left out, it waits for ever

### Returns
    The program's exit status, a whole number: 0 means success; a program ended by a signal gives 128 plus the signal's number.
    null (no value) when the time ran out and it is still running.

A program that writes a lot can stall until you read it, so call pty.read before waiting for such a program.

More: man dksh-language.

### Example
```dksh
var p = pty.spawn(["sh", "-c", "exit 3"])
print("${pty.wait(p)}\n")
pty.close(p)
```
```output
3
```

### Example: give up after a while
```dksh
var p = pty.spawn(["sleep", "5"])
if (pty.wait(p, {timeout: 0.1}) == null) {
    print("still running\n")
}
pty.close(p)
```
```output
still running
```

## pty.kill
- kind: function
- usage: pty.kill(p, signal = "HUP")
- summary: Send a signal to the program's process group.

Sends a signal (a short message, usually asking to end) to a program started with pty.spawn.

### Arguments
    p         the handle from pty.spawn
    signal    a name or number, such as "TERM"; default "HUP" (the message a closing terminal sends)

### Returns
    Nothing (null).

It reaches the process group (the program and the helpers in its group) it started in. Programs it put in groups of their own are not reached. It raises an error when the program has ended already.

To end it and clean up in one go, use pty.close.

### Example
```dksh
var p = pty.spawn(["sleep", "5"])
pty.kill(p, "TERM")
print("${pty.wait(p, {timeout: 2})}\n")
pty.close(p)
```
```output
143
```

## pty.close
- kind: function
- usage: pty.close(p)
- summary: End the program and release the pty.

Finishes with a program started with pty.spawn.

### Arguments
    p    the handle from pty.spawn

### Returns
    Nothing (null).

It hangs up on the program (signal HUP to its process group, then closes the pty), waits half a second for it to leave, kills the process group if it stays, and collects it. Closing twice does nothing.

What the program started in groups of its own, or after setsid (which starts a separate session), is not ended by this: run it in a sandbox that ends with its parent when that must hold.

Every pty still open is closed when the script ends.

### Example
```dksh
var p = pty.spawn(["sleep", "5"])
pty.close(p)
print("${pty.wait(p)}\n")
```
```output
129
```

## pty.ready
- kind: function
- usage: pty.ready(list, {keyboard, timeout})
- summary: Wait until a pty has output, or a key was typed.

Wait on several programs, or watch the keyboard at the same time.

### Arguments
    list        a list of handles from pty.spawn

### Settings
    keyboard    true also waits for a key press (default false)
    timeout     seconds to wait, 0 or more; left out, for ever

### Returns
    A list of the handles that have something to read or have hung up (pty.read then gives null), in your order, followed by the text "keyboard" if a key was typed. A closed pty counts as ready.
    [] (an empty list) when the time ran out.

Read typed keys with term.readBytes.

### Example
```dksh
var p = pty.spawn(["sh", "-c", "echo up"])
var waiting = pty.ready([p], {timeout: 2})
print("${len(waiting)}\n")
pty.close(p)
```
```output
1
```

## Pty
- kind: function
- usage: var p = pty.spawn(argv)
- summary: The handle of a program on a pty: has id and pid.

A Pty is what pty.spawn gives back: the name you use for that running program: pass it to the other pty functions (`help pty`).

### Arguments
    argv   a list: the program and its arguments

### Returns
    pty.spawn returns the Pty, an object of type Pty with two fields:
    id     the number of this pty within the script, a whole number
    pid    the process id (the system's number) of the program

Treat its fields as read only. The pty functions check that a handle is one pty.spawn made.

### Example
```dksh
var p = pty.spawn(["true"])
print("${p.pid > 0}\n")
pty.close(p)
```
```output
true
```
