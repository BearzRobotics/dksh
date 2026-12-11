#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The debugger without a terminal: --ex, --json, conditions, watches, crash dumps, follow-fork.

Usage: debug_batch.py /path/to/dksh

Everything here runs with no terminal: the commands come from --ex and the
debugger talks on standard error (tests/interactive/debugger.py drives the
terminal side).
"""
import json
import os
import subprocess
import sys
import tempfile

dksh = os.path.abspath(sys.argv[1])
home = tempfile.mkdtemp()
env = {"PATH": os.environ["PATH"], "HOME": home, "DKSH_SYSCONFDIR": home, "NO_COLOR": "1"}
failed = 0


def check(name, ok, detail=""):
    global failed
    if not ok:
        failed += 1
        print(f"FAIL {name} {str(detail)[:700]}")


def write(name, text):
    with open(os.path.join(home, name), "w") as f:
        f.write(text)


def run(*args, stdin=""):
    r = subprocess.run([dksh, *args], capture_output=True, text=True, env=env, cwd=home, input=stdin, timeout=60)
    return r


def debug(script, commands, *extra):
    args = ["--debug", *extra]
    for c in commands:
        args += ["--ex", c]
    return run(*args, script)


def events(r):
    return [json.loads(l) for l in r.stderr.splitlines() if l.startswith("{")]


write("avg.dksh", """fn total(numbers) {
    var sum = 0
    for (i in 0..len(numbers)) {
        sum += numbers[i]
    }
    return sum
}

fn average(numbers) {
    var t = total(numbers)
    return t / len(numbers)
}

print("${average([10, 20, 30])}\\n")
""")

# ---- --ex: no terminal, debugger on standard error, script output on standard output
r = debug("avg.dksh", ["b total", "c", "bt", "p numbers", "info locals", "c"])
check("--ex runs without a terminal", r.returncode == 0, (r.returncode, r.stderr))
check("the script's output stays on standard output", r.stdout == "20\n", r.stdout)
check("the debugger talks on standard error", "Breakpoint 1, total() at avg.dksh:2" in r.stderr and "#1   average() at avg.dksh:10" in r.stderr, r.stderr)
check("commands are shown after the prompt", "(dksh) p numbers\n[10, 20, 30]\n" in r.stderr, r.stderr)
check("the end of the script is reported", "[script ended with status 0]" in r.stderr, r.stderr)

r = debug("avg.dksh", ["b total", "c"])
check("commands used up end the script with status 1", r.returncode == 1 and "used up" in r.stderr, (r.returncode, r.stderr))
r = run("--debug", "avg.dksh")
check("--debug without a terminal and without --ex says what to do", r.returncode == 2 and "--ex" in r.stderr, r.stderr)
r = run("--ex", "c", "avg.dksh")
check("--ex without --debug is refused", r.returncode == 2 and "--ex goes with --debug" in r.stderr, r.stderr)
r = run("--json", "avg.dksh")
check("--json without --debug is refused", r.returncode == 2 and "--json goes with" in r.stderr, r.stderr)

# ---- conditions, trace points, tbreak, until, watch, display
r = debug("avg.dksh", ["b 4 if i == 2", "c", "p sum", "p i", "c"])
check("a condition stops only when true", "Breakpoint 1, total() at avg.dksh:4" in r.stderr and "(dksh) p sum\n30\n" in r.stderr and "(dksh) p i\n2\n" in r.stderr, r.stderr)
r = debug("avg.dksh", ["b 4 do sum", "c"])
check("a trace point shows the value and goes on", r.stderr.count("Trace 1, avg.dksh:4: sum = ") == 3 and "[script ended" in r.stderr, r.stderr)
r = debug("avg.dksh", ["tbreak total", "c", "info breakpoints", "c"])
check("tbreak is gone after the hit", "Temporary breakpoint 1, total()" in r.stderr and "No breakpoints." in r.stderr, r.stderr)
r = debug("avg.dksh", ["b 3 if nosuch > 1", "c"])
check("a condition that fails stops and says why", "The condition of breakpoint 1, `nosuch > 1`, failed: undefined variable `nosuch`" in r.stderr, r.stderr)
r = debug("avg.dksh", ["b total if 1 +"])
check("a condition that does not parse is refused", "does not work as an expression" in r.stderr and "Breakpoint 1" not in r.stderr.split("(dksh) b total")[1], r.stderr)
r = debug("avg.dksh", ["b total if", "b total foo"])
check("b says what it takes after the place", "if needs a condition" in r.stderr and "takes `if CONDITION` and `do EXPRESSION`" in r.stderr, r.stderr)
r = debug("avg.dksh", ["b total", "c", "n", "n", "until", "until", "p i", "until", "until", "until", "c"])
check("until does not turn back in a loop", "total() at avg.dksh:6" in r.stderr or "\n6\t    return sum" in r.stderr, r.stderr)
r = debug("avg.dksh", ["b total", "c", "until 6", "p sum", "c"])
check("until LINE runs to the line", "(dksh) p sum\n60\n" in r.stderr, r.stderr)
r = debug("avg.dksh", ["b total", "c", "n", "watch sum", "c", "c", "c", "c"])
check("watch stops on every change with old and new", "Old value = 0\nNew value = 10" in r.stderr and "Old value = 10\nNew value = 30" in r.stderr and "Old value = 30\nNew value = 60" in r.stderr, r.stderr)
check("a watch ends with its call", "deleted: the call it watched has ended" in r.stderr, r.stderr)
r = debug("avg.dksh", ["b total", "c", "watch sum"])
check("watch refuses a name that does not exist yet", "There is no variable called sum here" in r.stderr, r.stderr)
r = debug("avg.dksh", ["watch 1+1"])
check("watch refuses an expression and points to b if", "not an expression" in r.stderr and "b WHERE if CONDITION" in r.stderr, r.stderr)
r = debug("avg.dksh", ["b total", "c", "n", "display sum", "n", "n", "c"])
check("display shows at each stop", "1: sum = 0" in r.stderr and "1: sum = 10" in r.stderr, r.stderr)
r = debug("avg.dksh", ["p 1+"])
check("p says why an expression does not parse", "`1+` does not parse as an expression" in r.stderr, r.stderr)
write("recs.dksh", 'var rows = [{name: "a", n: 1}, {name: "b", n: 2}]\nvar one = {first: "a long first value here", second: "a long second value here", third: "x"}\nprint(len(rows))\n')
r = debug("recs.dksh", ["n", "n", "p rows", "p one", "q"])
check("p shows an array of records as a table", "name  n\na     1\nb     2" in r.stderr.replace("  ", "  "), r.stderr)
check("p shows a long record a field a line", "first:  a long first value here\nsecond: a long second value here" in r.stderr, r.stderr)

# ---- --json
r = debug("avg.dksh", ["b total do numbers", "b 4 if i == 1", "c", "bt", "p numbers", "info locals", "up", "info breakpoints", "q"], "--json")
ev = events(r)
kinds = [e["event"] for e in ev]
check("--json: every line is JSON", all(l.startswith("{") for l in r.stderr.splitlines() if l), r.stderr)
check("--json: start, stop, breakpoint events", kinds[:2] == ["start", "stop"] and kinds.count("breakpoint") == 2, kinds)
stop = [e for e in ev if e["event"] == "stop"][1]
check("--json: the stop has its data", stop["reason"] == "breakpoint" and stop["file"] == "avg.dksh" and stop["line"] == 4 and stop["function"] == "total" and stop["breakpoint"] == 2, stop)
check("--json: the stop has frames and locals", [f["function"] for f in stop["frames"]] == ["total", "average", None] and {l["name"]: l["value"] for l in stop["locals"]}["sum"] == 10, stop)
check("--json: the source line is there", stop["source"] == "        sum += numbers[i]", stop)
check("--json: a trace point is an event", any(e["event"] == "trace" and e["value"] == [10, 20, 30] for e in ev), kinds)
check("--json: p gives the value as JSON", any(e["event"] == "value" and e["expression"] == "numbers" and e["value"] == [10, 20, 30] and e["type"] == "array" for e in ev), ev)
check("--json: bt, locals, frame, breakpoints events", {"backtrace", "locals", "frame", "breakpoints"} <= set(kinds), kinds)
check("--json: quit ends with an exit event", ev[-1]["event"] == "exit" and ev[-1]["reason"] == "quit" and ev[-1]["status"] == 1, ev[-1])
r = debug("avg.dksh", ["c"], "--json")
ev = events(r)
check("--json: the end of the script is an exit event", ev[-1] == {"event": "exit", "status": 0, "reason": "ended"}, ev[-1])
r = debug("avg.dksh", ["p nothing", "foo"], "--json")
ev = events(r)
check("--json: other output is an output event", any(e["event"] == "output" and e["command"] == "foo" and "Undefined command" in e["text"] for e in ev), ev)

# ---- crash dumps
write("crash.dksh", """fn inner(items) {
    var first = items[5]
    return first
}
fn outer(n) {
    var data = [1, 2, 3]
    var cfg = {name: "x", n: n}
    return inner(data)
}
print("start")
var result = outer(7)
""")
r = run("--dump-on-error=crash.json", "crash.dksh")
check("--dump-on-error reports the error as usual and writes the file", r.returncode == 1 and "error[E0013]" in r.stderr and "crash dump written to crash.json" in r.stderr, r.stderr)
dump = json.load(open(os.path.join(home, "crash.json")))
check("the dump has the error, frames, locals and sources", dump["error"]["code"] == "E0013" and [f["function"] for f in dump["frames"]] == ["inner", "outer", None]
      and "crash.dksh" in dump["sources"] and {l["name"]: l["value"] for l in dump["frames"][1]["locals"]}["cfg"] == {"name": "x", "n": 7}, dump)
r = run("--dump-on-error=ok.json", "-c", "print(1)")
check("no dump is written when nothing fails", r.returncode == 0 and not os.path.exists(os.path.join(home, "ok.json")), r.stderr)
r = run("--postmortem", "crash.json", "--ex", "bt", "--ex", "frame 1", "--ex", "info locals", "--ex", "p cfg", "--ex", "p data = 3", "--ex", "l", "--ex", "step", "--ex", "shell ls", "--ex", "c")
check("--postmortem browses the dump", "#2   top level at crash.dksh:11" in r.stderr and "cfg = {name: \"x\", n: 7}" in r.stderr and "->8\t    return inner(data)" in r.stderr, r.stderr)
check("--postmortem is read only", "only looked at: p cannot change" in r.stderr and "shell runs nothing" in r.stderr and "nothing to step" in r.stderr, r.stderr)
check("--postmortem shows the error", "error: index 5 out of range (length 3)" in r.stderr and r.returncode == 0, r.stderr)
r = run("--postmortem", "crash.json", "--json", "--ex", "p n", "--ex", "up", "--ex", "p n")
ev = events(r)
check("--postmortem --json gives a stop with the error", ev[1]["event"] == "stop" and ev[1]["reason"] == "error" and ev[1]["code"] == "E0013" and ev[1]["message"] == "index 5 out of range (length 3)", ev[:2])
check("--postmortem --json: up chooses the caller", [e for e in ev if e["event"] == "value"][-1]["value"] == 7, ev)
r = run("--postmortem", "nothing.json", "--ex", "q")
check("--postmortem of a missing file says so", r.returncode == 127 and "cannot read the crash dump nothing.json" in r.stderr, r.stderr)
write("bad.json", '{"x": 1}')
r = run("--postmortem", "bad.json", "--ex", "q")
check("--postmortem of another file says what is missing", r.returncode == 2 and 'no "dksh_dump" entry' in r.stderr, r.stderr)
write("notjson.json", "{")
r = run("--postmortem", "notjson.json", "--ex", "q")
check("--postmortem of text that is not JSON says so", r.returncode == 2 and "it is not JSON" in r.stderr, r.stderr)
r = run("--postmortem", "crash.json", "crash.dksh")
check("--postmortem takes no script", r.returncode == 2 and "takes no script" in r.stderr, r.stderr)

# ---- follow-fork
write("fork.dksh", """var base = 10
fn twice(n) {
    var r = n * 2
    return r
}
subshell {
    var a = 1
    a += base
    print("child ${a}\\n")
}
var out = $(echo hi)
subshell {
    var z = twice(4)
    print("${z}\\n")
}
print("after ${out}\\n")
""")
r = debug("fork.dksh", ["c"])
check("by default a child is not stopped in", r.stdout == "child 11\n8\nafter hi\n" and "[script ended with status 0]" in r.stderr, (r.stdout, r.stderr))
r = debug("fork.dksh", ["set follow-fork child", "b 8", "b twice", "c", "p a", "bt", "c", "p r", "bt", "c"])
check("set follow-fork child stops in a subshell", "Breakpoint 1, top level at fork.dksh:8" in r.stderr and "(dksh pid " in r.stderr and "[process " in r.stderr, r.stderr)
check("a child has its own variables and calls", "p a\n1\n" in r.stderr.replace("(dksh pid ", "(dksh pid ").split(") ", 1)[-1] or "\n1\n" in r.stderr, r.stderr)
check("a breakpoint in a function is found in the child", "Breakpoint 2, twice() at fork.dksh:3" in r.stderr and "#1   top level at fork.dksh:13" in r.stderr, r.stderr)
check("the script goes on after the children", r.stdout == "child 11\n8\nafter hi\n", r.stdout)
r = debug("fork.dksh", ["set follow-fork x", "set follow-fork", "set nothing"])
check("set follow-fork says what it takes", "follow-fork is child or parent, not x." in r.stderr and "set follow-fork child|parent is the only setting." in r.stderr, r.stderr)

print("debug batch: ok" if not failed else f"debug batch: {failed} failed")
sys.exit(1 if failed else 0)
