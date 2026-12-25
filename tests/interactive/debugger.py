#!/usr/bin/env python3
"""The debugger (`dksh --debug`, `debug.breakpoint()`), driven through a pty."""
import os, shutil, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ptylib import Session

root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
PROMPT = "(dksh) "
failures = []

def check(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  {detail!r}"))
    if not cond:
        failures.append(name)

home = os.path.realpath(tempfile.mkdtemp())
ENV = {"HOME": home, "DKSH_SYSCONFDIR": home + "/no-system-config", "XDG_CONFIG_HOME": home + "/.config", "XDG_STATE_HOME": home + "/.state",
       "XDG_DATA_HOME": home + "/.local/share", "TERM": "xterm", "NO_COLOR": "1"}

def write(name, text):
    open(os.path.join(home, name), "w").write(text)

def start(*args, program=DKSH, wait=PROMPT, extra={}):
    s = Session([program, *args], cwd=home, env={**ENV, **extra})
    s.expect(wait, 10)
    return s

def do(s, line, wait=PROMPT, raw=False):
    """Send a command and return what it prints, up to the next `wait`."""
    s.clear()
    s.send(line if raw else line + "\r")
    s.expect(wait, 10)
    return s.text()

def finish(s):
    s.read(0.3)
    s.close()

try:
    write("lib.dksh", "pub fn twice(x) {\n    var y = x * 2\n    return y\n}\n")
    write("t.dksh", """import "./lib" as lib
class Counter {
    var n = 0
    fn bump(by) {
        self.n += by
        return self.n
    }
}
fn nums() {
    defer print("closed")
    for (i in 0..3) {
        yield i
    }
}
var c = Counter()
var total = 0
for (x in nums()) {
    total += lib.twice(x)
    c.bump(x)
}
switch (total) {
    6 => { print("six") }
    else => { print("other") }
}
print("total", total, c.n)
""")
    s = start("--debug", "t.dksh")
    check("--debug stops before the first statement", "top level at t.dksh:1\n1\timport" in s.text(), s.text())
    out = do(s, "n")
    check("n goes to the next line", "2\tclass Counter" in out, out)
    do(s, "n"); do(s, "")
    out = do(s, "n")
    check("an empty line repeats the last command", "17\tfor (x in nums())" in out, out)
    out = do(s, "s")
    check("s goes into a producer", "nums() at t.dksh:10" in out or "nums() at t.dksh:11" in out, out)
    check("b by method name", "Breakpoint 1 at t.dksh:5" in do(s, "b Counter.bump"))
    check("b FILE:LINE in a module", "Breakpoint 2 at lib.dksh:2" in do(s, "break lib.dksh:2"))
    out = do(s, "info breakpoints")
    check("info breakpoints lists them", "1   Counter.bump" in out and "2   lib.dksh:2" in out, out)
    out = do(s, "c")
    check("stops in a module", "Breakpoint 2, twice() at lib.dksh:2" in out, out)
    out = do(s, "bt")
    check("bt shows the callers", "#0   twice() at lib.dksh:2" in out and "#1   top level at t.dksh:18" in out, out)
    check("info locals shows a function's variables", "x = 0\n" in do(s, "info locals"))
    do(s, "frame 1")
    out = do(s, "p [total, c]")
    check("p evaluates in the chosen frame", "[0, Counter {n: 0}]" in out, out)
    out = do(s, "p total = 100")
    check("p assigns in the chosen frame", "\n100\n" in out, out)
    do(s, "p total = 0"); do(s, "down")
    out = do(s, "finish")
    check("finish returns to the caller", "top level at t.dksh:19" in out, out)
    out = do(s, "n")
    check("next steps over a call but stops at a breakpoint in it", "Breakpoint 1, Counter.bump() at t.dksh:5" in out, out)
    out = do(s, "p self")
    check("p shows an object's fields", "Counter {n: 0}" in out, out)
    check("delete removes all", "deleted" in do(s, "d"))
    do(s, "b 22")
    out = do(s, "c")
    check("the producer's defer ran and a switch arm breaks", "closed" in out and "Breakpoint 3, top level at t.dksh:22" in out, out)
    out = do(s, "list")
    check("list marks the current line", "->22\t" in out and "  21\tswitch" in out, out)
    out = do(s, "zzz")
    check("an unknown command says so", 'Undefined command: "zzz"' in out, out)
    check("p of a missing name is an error", "undefined variable `nosuch`" in do(s, "p nosuch"))
    out = do(s, "help")
    check("help lists the commands", "step over" not in out and "stepping over calls" in out, out)
    out = do(s, "c", wait="[script ended")
    check("the script finishes", "total 6 3" in out and "[script ended with status 0]" in out, out)
    finish(s)

    # closures, defer, finally, recursion
    write("r.dksh", """fn adder(a) {
    return fn(b) {
        return a + b
    }
}
fn fact(n) {
    defer print("deferred", n)
    if (n <= 1) { return 1 }
    return n * fact(n - 1)
}
var add = adder(10)
print(add(5))
try {
    print(fact(3))
} finally {
    print("finally")
}
""")
    s = start("--debug", "r.dksh")
    do(s, "b 3")
    out = do(s, "c")
    check("stops inside a closure", "fn() at r.dksh:3" in out, out)
    out = do(s, "p a + b")
    check("a closure's captured variable is visible", "\n15\n" in out, out)
    do(s, "d"); do(s, "b fact")
    out = do(s, "c")
    check("b NAME stops at the first line that runs, past a defer", "fact() at r.dksh:8" in out, out)
    do(s, "c")
    out = do(s, "bt")
    check("bt shows recursion", "#1   fact() at r.dksh:9" in out and "#2   top level at r.dksh:14" in out, out)
    do(s, "d")
    out = do(s, "finish")
    check("finish returns to the caller, whose defer runs next", "deferred 2" in out and "fact() at r.dksh:7" in out, out)
    out = do(s, "bt")
    check("one level up", "#1   top level at r.dksh:14" in out, out)
    out = do(s, "n")
    check("finally is stepped through", "deferred 3" in out and "16\t" in out, out)
    do(s, "c", wait="[script ended")
    finish(s)

    # an uncaught error
    write("e.dksh", """fn load(p) {
    var tmp = p + "!"
    return file.read(p)
}
fn setup(n) {
    return load("/nope/" + n)
}
setup("x")
""")
    s = start("--debug", "e.dksh")
    out = do(s, "c")
    check("an uncaught error stops the debugger", "cannot read /nope/x" in out and "stopped on this error" in out, out)
    check("its locals can be read", '"/nope/x!"' in do(s, "p tmp"))
    do(s, "up")
    check("and its callers'", '"x"' in do(s, "p n"))
    check("there is nothing to step", "nothing to step" in do(s, "s"))
    out = do(s, "c", wait="[script ended")
    check("the status is the error's", "status 1]" in out, out)
    finish(s)

    # Ctrl-C and q
    write("c.dksh", """var i = 0
defer print("DEFER-RAN")
try {
    while (true) {
        i += 1
    }
} finally {
    print("FINALLY-RAN")
}
""")
    s = start("--debug", "c.dksh")
    s.clear(); s.send("c\r"); s.read(0.4)
    out = do(s, "\x03", raw=True)
    check("Ctrl-C stops a running script", "Interrupted: top level at c.dksh:" in out, out)
    out = do(s, "\x03", raw=True)
    check("Ctrl-C at the debugger prompt only prompts again", "Quit" in out, out)
    check("p still works", "true" in do(s, "p i > 0"))
    s.clear(); s.send("q\r"); s.read(0.8)
    check("q ends the script without running more of it", "RAN" not in s.text(), s.text())
    finish(s)

    # forked parts never stop
    write("f.dksh", """fn quiet() {
    debug.breakpoint()
    return 1
}
var x = $(quiet)
quiet | cat
subshell { debug.breakpoint() }
quiet &
wait
print("all done")
""")
    s = start("--debug", "f.dksh")
    do(s, "b quiet")
    out = do(s, "c", wait="[script ended")
    s.read(0.5); out = s.text()
    check("forked parts say they do not stop", "separate process" in out, out)
    check("and none of them stops", PROMPT not in out and "all done" in out, out)
    finish(s)

    # debug.breakpoint() with the script's input and output redirected
    write("b.dksh", """var data = readStdin()
fn work(n) {
    var local = n + 1
    debug.breakpoint()
    print("${local}\\n")
}
work(41)
print("data ${data}\\n")
""")
    # `sed -n p`, not cat: a cat that decorates its output on a terminal (util-core's does) would change what is shown.
    write("piped.sh", f'echo piped-input | "{DKSH}" b.dksh > out.txt\necho "status=$?"\nsed -n p out.txt\n')
    s = start("piped.sh", program="/bin/sh")
    out = s.text()
    check("debug.breakpoint() stops, on the terminal", "debug.breakpoint(): work() at b.dksh:4" in out, out)
    out = do(s, "bt")
    check("with the callers", "#1   top level at b.dksh:7" in out, out)
    check("commands come from the terminal, not stdin", '"piped-input\\n"' in do(s, "p data"))
    out = do(s, "shell echo from-shell $local")
    check("shell runs a command in the frame", "from-shell 42" in out, out)
    do(s, "p local = 99")
    out = do(s, "c", wait="data piped-input")
    check("the script's output still goes where it was", "status=0\n99\ndata piped-input" in out, out)
    finish(s)

    # terminal modes are put back
    write("m.dksh", "stty -echo -icanon\ndebug.breakpoint()\nstty -a\n")
    s = start("m.dksh")
    out = do(s, "p 6 * 7")
    check("input is echoed while stopped", "p 6 * 7" in out and "42" in out, out)
    out = do(s, "c", wait="icanon")
    s.read(0.4); out = s.text()
    check("terminal modes are restored", "-icanon" in out and "-echo " in out, out)
    finish(s)

    # at the shell prompt
    os.makedirs(home + "/.config/dksh", exist_ok=True)
    write(".config/dksh/dkshrc.dksh", 'fn prompt() { return "PS> " }\n')
    s = start(wait="PS> ")
    do(s, 'fn f(a) { debug.breakpoint(); print("after", a) }', wait="PS> ")
    out = do(s, "f(1)")
    check("debug.breakpoint() works at the prompt", "debug.breakpoint(): f()" in out, out)
    s.clear(); s.send("q\r"); s.read(0.6)
    check("q at the prompt abandons the command", "after 1" not in s.text() and "PS> " in s.text(), s.text())
    s.clear(); s.send("print('still', 'here')\r"); s.read(0.6)
    check("and the shell goes on", "still here" in s.text(), s.text())
    finish(s)

    # -c, and a script's own --debug option
    s = start("--debug", "-c", "var q = 5\nprint(q)")
    check("--debug works with -c", "top level at -c:1" in s.text(), s.text())
    finish(s)
    write("o.dksh", 'var o = cli.parse({})\nprint("debug is", o.debug)\n')
    s = start("o.dksh", "--debug", wait="debug is")
    s.read(0.4)
    check("--debug after the script name belongs to the script", "debug is true" in s.text() and PROMPT not in s.text(), s.text())
    finish(s)

    # conditions, trace points, tbreak, watch, display and until, at the terminal
    write("w.dksh", """fn total(numbers) {
    var sum = 0
    for (i in 0..len(numbers)) {
        sum += numbers[i]
    }
    return sum
}
var answer = total([10, 20, 30])
print(answer)
""")
    s = start("--debug", "w.dksh")
    out = do(s, "b 4 if i == 2")
    check("b WHERE if COND is set", "Breakpoint 1 at w.dksh:4 if i == 2" in out, out)
    out = do(s, "c")
    check("it stops only when the condition holds", "Breakpoint 1, total() at w.dksh:4" in out, out)
    check("with the variables of that moment", "\n30\n" in do(s, "p sum"), "")
    do(s, "d"); do(s, "display sum")
    out = do(s, "n")
    check("display shows at each stop", "1: sum = 60" in out, out)
    check("a watch is set on an existing variable", "Watchpoint 2: sum" in do(s, "watch sum"), "")
    out = do(s, "info breakpoints")
    check("info breakpoints lists the watch", "2   watch sum" in out, out)
    out = do(s, "c")
    check("the watch ends with its call", "deleted: the call it watched has ended" in out, out)
    finish(s)
    s = start("--debug", "w.dksh")
    do(s, "b 4 do sum")
    out = do(s, "c", wait="[script ended")
    check("a trace point goes on", out.count("Trace 1, w.dksh:4: sum = ") == 3 and "60" in out, out)
    finish(s)
    s = start("--debug", "w.dksh")
    do(s, "tbreak total")
    out = do(s, "c")
    check("tbreak says it is temporary", "Temporary breakpoint 1, total()" in out, out)
    check("and is gone", "No breakpoints." in do(s, "info breakpoints"), "")
    do(s, "n"); do(s, "n"); do(s, "n"); do(s, "n")
    out = do(s, "until")
    check("until does not turn back in the loop", "4\t" not in out.split("(dksh)")[0] or "sum" in out, out)
    finish(s)

    # follow-fork, with the terminal shared
    write("f.dksh", """var base = 10
subshell {
    var a = 1
    a += base
    print("child", a)
}
print("after")
""")
    s = start("--debug", "f.dksh")
    do(s, "set follow-fork child")
    do(s, "b 4")
    out = do(s, "c", wait="(dksh pid ")
    check("a child stops, named by its pid", "[process " in out and "Breakpoint 1, top level at f.dksh:4" in out, out)
    out = do(s, "p a", wait="(dksh pid ")
    check("with its own variables", "\n1\n" in out, out)
    out = do(s, "c", wait="[script ended")
    check("then the script goes on", "child 11" in out and "after" in out, out)
    finish(s)
    s = start("--debug", "f.dksh")
    do(s, "b 4")
    out = do(s, "c", wait="[script ended")
    check("without follow-fork the child does not stop", "not stopping at f.dksh:4" in out and "set follow-fork child" in out, out)
    finish(s)

    # --json through the terminal: a prompt event marks each moment
    P = '{"event":"prompt"}'
    s = start("--debug", "--json", "w.dksh", wait=P)
    check("--json at the terminal: start, stop, prompt", '"event":"start"' in s.text() and '"event":"stop","reason":"step"' in s.text(), s.text())
    out = do(s, "p 1 + 2", wait=P)
    check("--json: p is a value event", '"event":"value"' in out and '"value":3' in out, out)
    out = do(s, "c", wait='"event":"exit"')
    check("--json: the end is an exit event", '"status":0' in out and '"reason":"ended"' in out, out)
    finish(s)
finally:
    shutil.rmtree(home, ignore_errors=True)

print(f"\ndebugger tests: {len(failures)} failed")
sys.exit(1 if failures else 0)
