#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive `dksh --dap` as an editor would, and abuse it.

Usage: dap.py /path/to/dksh
"""
import json
import os
import select
import subprocess
import sys
import tempfile
import time

dksh = os.path.abspath(sys.argv[1])
failed = []
checks = 0


def check(name, ok, got=None):
    global checks
    checks += 1
    if not ok:
        failed.append(name)
        print("FAIL", name, "" if got is None else repr(got)[:700])


class Client:
    def __init__(self, cwd=None):
        self.proc = subprocess.Popen([dksh, "--dap"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=subprocess.PIPE, cwd=cwd)
        self.seq = 0
        self.buf = b""
        self.events = []
        self.every = []
        self.responses = {}
        self.reverse = []

    def raw(self, data):
        self.proc.stdin.write(data)
        self.proc.stdin.flush()

    def send(self, command, arguments=None):
        self.seq += 1
        m = {"seq": self.seq, "type": "request", "command": command}
        if arguments is not None:
            m["arguments"] = arguments
        body = json.dumps(m).encode()
        self.raw(b"Content-Length: %d\r\n\r\n" % len(body) + body)
        return self.seq

    def _more(self, timeout):
        r, _, _ = select.select([self.proc.stdout], [], [], timeout)
        if not r:
            return False
        chunk = os.read(self.proc.stdout.fileno(), 65536)
        if not chunk:
            return None
        self.buf += chunk
        return True

    def message(self, timeout=20):
        """The next message, or None at the end of the stream or after the timeout."""
        deadline = time.time() + timeout
        while True:
            head, sep, rest = self.buf.partition(b"\r\n\r\n")
            if sep:
                assert head.startswith(b"Content-Length: "), head[:60]
                n = int(head[len(b"Content-Length: "):])
                if len(rest) >= n:
                    self.buf = rest[n:]
                    return json.loads(rest[:n].decode("utf-8"))
            left = deadline - time.time()
            if left <= 0:
                return None
            got = self._more(left)
            if got is None:
                return None

    def response(self, request_seq, timeout=20):
        """The response to a request; events met on the way are kept."""
        if request_seq in self.responses:
            return self.responses.pop(request_seq)
        while True:
            m = self.message(timeout)
            if m is None:
                return None
            if m["type"] == "response":
                if m["request_seq"] == request_seq:
                    return m
                self.responses[m["request_seq"]] = m
            else:
                self.file(m)

    def file(self, m):
        """Keep a message that is not the response being waited for: a request of the adapter's (startDebugging) or an event."""
        if m["type"] == "response":
            self.responses[m["request_seq"]] = m
        elif m["type"] == "request":
            self.reverse.append(m)
        else:
            self.events.append(m)
            self.every.append(m)

    def reverse_request(self, command, timeout=20):
        """The next request the adapter makes of the editor, such as startDebugging; answered with success."""
        deadline = time.time() + timeout
        while True:
            for i, r in enumerate(self.reverse):
                if r["command"] == command:
                    del self.reverse[i]
                    body = json.dumps({"seq": 900000 + r["seq"], "type": "response", "request_seq": r["seq"], "success": True, "command": command}).encode()
                    self.raw(b"Content-Length: %d\r\n\r\n" % len(body) + body)
                    return r
            left = deadline - time.time()
            if left <= 0:
                return None
            m = self.message(left)
            if m is None:
                return None
            self.file(m)

    def call(self, command, arguments=None, timeout=20):
        return self.response(self.send(command, arguments), timeout)

    def event(self, name, timeout=20):
        """The next event of that name (earlier ones of other names are dropped)."""
        while True:
            for i, e in enumerate(self.events):
                if e["event"] == name:
                    del self.events[: i + 1]
                    return e
            m = self.message(timeout)
            if m is None:
                return None
            self.file(m)

    def drain(self, timeout=2):
        while True:
            m = self.message(timeout)
            if m is None:
                return
            self.file(m)

    def output(self, category):
        return "".join(e["body"]["output"] for e in self.every if e["event"] == "output" and e["body"].get("category") == category)

    def close(self):
        try:
            self.proc.stdin.close()
        except Exception:
            pass
        try:
            self.proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.proc.wait()
        self.proc.stdout.close()
        self.proc.stderr.close()
        return self.proc.returncode


def session(script, breakpoints=None, stop_on_entry=False, args=None, env=None, exception_filters=("uncaught",), functions=None, cwd=None, children=None):
    """Launch `script` (text) the way an editor does, up to configurationDone."""
    work = tempfile.mkdtemp()
    path = os.path.join(work, "script.dksh")
    with open(path, "w") as f:
        f.write(script)
    c = Client(cwd=cwd)
    init_args = {"adapterID": "dksh", "linesStartAt1": True, "columnsStartAt1": True}
    if children is not None:
        init_args["supportsStartDebuggingRequest"] = children
    r = c.call("initialize", init_args)
    check("initialize succeeds", r and r["success"], r)
    launch = {"program": path, "stopOnEntry": stop_on_entry}
    if children is False:
        launch["followChildren"] = False
    if args:
        launch["args"] = args
    if env:
        launch["env"] = env
    seq = c.send("launch", launch)
    init = c.event("initialized")
    check("initialized event follows launch", init is not None, None)
    for src, lines in (breakpoints or {}).items():
        r = c.call("setBreakpoints", {"source": {"path": path}, "breakpoints": lines})
        check("setBreakpoints answers", r and r["success"], r)
    if functions:
        r = c.call("setFunctionBreakpoints", {"breakpoints": [{"name": n} for n in functions]})
        check("setFunctionBreakpoints answers", r and r["success"], r)
    c.call("setExceptionBreakpoints", {"filters": list(exception_filters)})
    r = c.call("configurationDone")
    check("configurationDone succeeds", r and r["success"], r)
    lr = c.response(seq)
    check("launch succeeds", lr and lr["success"], lr)
    return c, path


SCRIPT = """\
fn total(numbers) {
    var sum = 0
    for (n in numbers) {
        sum += n
    }
    return sum
}
var data = {name: "x", items: [1, 2, 3]}
print("hello\\n")
var t = total([1, 2, 3])
print("sum ${t}\\n")
"""

# ---- a whole session: entry, breakpoint with a condition, look around, change, step, finish
c, path = session(SCRIPT, breakpoints={"s": [{"line": 4, "condition": "n == 2"}]}, stop_on_entry=True)
st = c.event("stopped")
check("stopOnEntry stops with reason entry", st and st["body"]["reason"] == "entry", st)
r = c.call("threads")
check("one thread", r["body"]["threads"][0]["id"] == 1, r)
r = c.call("stackTrace", {"threadId": 1})
frames = r["body"]["stackFrames"]
check("the entry stop is at the first statement", frames[0]["line"] == 1 or frames[0]["line"] == 8, frames)
check("a frame names its file by path", frames[0]["source"]["path"] == path, frames[0])
c.call("continue", {"threadId": 1})
st = c.event("stopped")
check("the conditional breakpoint stops with reason breakpoint", st and st["body"]["reason"] == "breakpoint", st)
check("the stop names the breakpoint it hit", st and len(st["body"].get("hitBreakpointIds", [])) == 1, st)
r = c.call("stackTrace", {"threadId": 1})
frames = r["body"]["stackFrames"]
check("the stack has total() over the top level", [f["name"] for f in frames][:1] == ["total()"] and len(frames) == 2, frames)
check("the stop is at line 4", frames[0]["line"] == 4, frames[0])
r = c.call("scopes", {"frameId": frames[0]["id"]})
scopes = r["body"]["scopes"]
check("a call has Locals and Globals", [s["name"] for s in scopes] == ["Locals", "Globals"], scopes)
r = c.call("variables", {"variablesReference": scopes[0]["variablesReference"]})
names = {v["name"]: v for v in r["body"]["variables"]}
check("the locals are sum, n and numbers", {"sum", "n", "numbers"} <= set(names), names)
check("n is 2 at the stop", names["n"]["value"] == "2" and names["n"]["type"] == "int", names["n"])
check("an array can be expanded", names["numbers"]["variablesReference"] > 0 and names["numbers"].get("indexedVariables") == 3, names["numbers"])
r = c.call("variables", {"variablesReference": names["numbers"]["variablesReference"]})
check("the elements of the array", [v["value"] for v in r["body"]["variables"]] == ["1", "2", "3"], r)
r = c.call("variables", {"variablesReference": names["numbers"]["variablesReference"], "start": 1, "count": 1})
check("an array is paged", [v["value"] for v in r["body"]["variables"]] == ["2"], r)
r = c.call("evaluate", {"expression": "sum + n * 10", "frameId": frames[0]["id"], "context": "hover"})
check("evaluate a hover", r["success"] and r["body"]["result"] == "21", r)
r = c.call("evaluate", {"expression": "n + ", "frameId": frames[0]["id"], "context": "watch"})
check("a watch that does not parse fails with a reason", r["success"] is False and "parse" in r["message"], r)
r = c.call("evaluate", {"expression": "len(numbers)", "frameId": frames[0]["id"], "context": "repl"})
check("evaluate in the debug console", r["success"] and r["body"]["result"].strip() == "3", r)
r = c.call("evaluate", {"expression": "data", "frameId": frames[1]["id"], "context": "watch"})
check("a map in the top-level frame", r["success"] and r["body"]["variablesReference"] > 0, r)
r = c.call("variables", {"variablesReference": r["body"]["variablesReference"]})
check("the keys of a map", {v["name"] for v in r["body"]["variables"]} == {"name", "items"}, r)
r = c.call("setVariable", {"variablesReference": scopes[0]["variablesReference"], "name": "sum", "value": "100"})
check("setVariable changes a local", r["success"] and r["body"]["value"] == "100", r)
r = c.call("evaluate", {"expression": "sum", "frameId": frames[0]["id"], "context": "watch"})
check("the change is seen", r["body"]["result"] == "100", r)
r = c.call("setVariable", {"variablesReference": scopes[0]["variablesReference"], "name": "sum", "value": "nope +"})
check("setVariable with a bad value says why", r["success"] is False and r["message"], r)
c.call("next", {"threadId": 1})
st = c.event("stopped")
check("next stops with reason step", st and st["body"]["reason"] == "step", st)
r = c.call("stackTrace", {"threadId": 1})
check("next goes on to the next pass of the loop", r["body"]["stackFrames"][0]["line"] == 4, r["body"]["stackFrames"][0])
c.call("stepOut", {"threadId": 1})
st = c.event("stopped")
r = c.call("stackTrace", {"threadId": 1})
check("stepOut returns to the top level", st and len(r["body"]["stackFrames"]) == 1, r)
c.call("setBreakpoints", {"source": {"path": path}, "breakpoints": []})
c.call("continue", {"threadId": 1})
ex = c.event("exited")
check("the script ends with exit code 0", ex and ex["body"]["exitCode"] == 0, ex)
check("terminated follows", c.event("terminated") is not None, None)
c.drain(1)
check("the script's output is forwarded", "hello\n" in c.output("stdout") and "sum 105" in c.output("stdout").replace("sum ", "sum "), c.output("stdout"))
r = c.call("disconnect", {})
check("disconnect after the end is answered", r is not None and r["success"], r)
check("the adapter exits 0 or 1 cleanly", c.close() in (0, 1), None)

# ---- an uncaught error stops with reason exception
c, path = session("var xs = [1]\nprint(xs[5])\nprint(\"after\")\n")
st = c.event("stopped")
check("an uncaught error stops with reason exception", st and st["body"]["reason"] == "exception", st)
check("the stop says what went wrong", st and "text" in st["body"] and st["body"]["text"], st)
r = c.call("exceptionInfo", {"threadId": 1})
check("exceptionInfo says the error", r["success"] and r["body"]["description"], r)
r = c.call("stackTrace", {"threadId": 1})
check("the error stop has the frame", r["success"] and r["body"]["stackFrames"][0]["line"] == 2, r)
r = c.call("next", {"threadId": 1})
check("there is nothing to step after the error", r["success"] is False and "error" in r["message"], r)
c.call("continue", {"threadId": 1})
ex = c.event("exited")
check("the script's status is the exit code", ex and ex["body"]["exitCode"] != 0, ex)
c.drain(1)
check("the error message reaches the editor as stderr", "xs[5]" in c.output("stderr") or "index" in c.output("stderr").lower(), c.output("stderr"))
c.close()

# ---- the filter off: no stop at the error
c, path = session("var xs = [1]\nprint(xs[5])\n", exception_filters=())
ex = c.event("exited")
check("without the filter an error does not stop", ex and ex["body"]["exitCode"] != 0, ex)
c.close()

# ---- the script's output keeps its framing: quotes, newlines, control bytes, long lines, unicode
text = 'say "hi"\\n\u00e9\u4e2d\U0001F600 ' + "x" * 3000
c, path = session("print(\"" + text.replace("\\n", "\\n").replace('"', '\\"') + "\")\nprintErr(\"to stderr\")\nsh -c 'printf \"\\\\001raw\\\\377bytes\\\\n\"'\n")
ex = c.event("exited")
c.drain(1)
out = c.output("stdout")
check("long output with unicode arrives whole", "x" * 3000 in out and "\u00e9\u4e2d\U0001F600" in out, out[:80])
check("a program's bytes are not lost or break the framing", "raw" in out and "bytes" in out, out[-60:])
check("standard error is its own category", "to stderr" in c.output("stderr"), c.output("stderr"))
check("every message parsed (a broken frame would have failed the read)", ex is not None, None)
c.close()

# ---- the script gets its arguments and environment, and reads nothing from the editor's stream
c, path = session("print(args)\nprint(env.DAP_TEST)\nvar line = input()\nprint(line)\n", args=["a", "b c"], env={"DAP_TEST": "yes"})
ex = c.event("exited")
c.drain(1)
out = c.output("stdout")
check("launch args and env reach the script", '["a", "b c"]' in out and "yes" in out, out)
check("the script reads an empty standard input", ex and "exitCode" in ex["body"], ex)
c.close()

# ---- log points print and go on
c, path = session("var t = 0\nfor (i in 1..4) {\n    t += i\n}\nprint(t)\n", breakpoints={"s": [{"line": 3, "logMessage": "i is {i} and t is {t}"}]})
ex = c.event("exited")
c.drain(1)
logged = "".join(e["body"]["output"] for e in c.every if e["event"] == "output" and e["body"].get("category") == "console")
check("a log point writes its message each time", "i is 1 and t is 0\n" in logged and "i is 3 and t is 3\n" in logged, logged)
check("a log point does not stop", not any(e["event"] == "stopped" for e in c.every), c.every[:3])
c.close()

# ---- function breakpoints
c, path = session(SCRIPT, functions=["total"])
st = c.event("stopped")
r = c.call("stackTrace", {"threadId": 1})
check("a function breakpoint stops in the function", st and r["body"]["stackFrames"][0]["name"] == "total()", r)
r = c.call("terminate", {})
check("terminate is answered", r and r["success"], r)
check("terminate ends with terminated", c.event("terminated") is not None, None)
c.close()

# ---- a breakpoint on a line with no code is moved to the next line that has some
c, path = session("var a = 1\n\n\nvar b = 2\nprint(b)\n", breakpoints={"s": [{"line": 2}]})
st = c.event("stopped")
r = c.call("stackTrace", {"threadId": 1})
check("a breakpoint on a blank line moves down to code", st and r["body"]["stackFrames"][0]["line"] == 4, r)
c.call("terminate", {})
c.close()

# ---- pause while the script runs
c, path = session("var i = 0\nwhile (true) {\n    i += 1\n}\n")
time.sleep(0.5)
r = c.call("pause", {"threadId": 1})
check("pause is accepted while running", r and r["success"], r)
st = c.event("stopped")
check("pause stops with reason pause", st and st["body"]["reason"] == "pause", st)
r = c.call("evaluate", {"expression": "i > 0", "context": "watch"})
check("the loop has run", r and r["success"] and r["body"]["result"] == "true", r)
c.call("terminate", {})
c.close()

# ---- breakpoints changed while the script runs
c, path = session("var i = 0\nwhile (true) {\n    i += 1\n}\n")
time.sleep(0.3)
r = c.call("setBreakpoints", {"source": {"path": path}, "breakpoints": [{"line": 3}]})
check("a breakpoint can be set while the script runs", r and r["success"], r)
st = c.event("stopped")
check("and it is hit", st and st["body"]["reason"] == "breakpoint", st)
c.call("terminate", {})
c.close()

# ---- while it runs, looking at it is refused with a reason
c, path = session("var i = 0\nwhile (true) {\n    i += 1\n}\n")
r = c.call("stackTrace", {"threadId": 1})
check("stackTrace while running is refused with a reason", r and r["success"] is False and "running" in r["message"], r)
c.call("terminate", {})
c.close()

# ---- the editor going away ends the script
c, path = session("var i = 0\nwhile (true) {\n    i += 1\n}\n")
c.proc.stdin.close()
try:
    code = c.proc.wait(timeout=15)
except subprocess.TimeoutExpired:
    code = None
    c.proc.kill()
check("closing standard input ends the adapter", code is not None, code)

# ---- requests that cannot be done, and what they say
c = Client()
r = c.call("stackTrace", {"threadId": 1})
check("a request before initialize is refused with a reason", r and r["success"] is False and r["message"], r)
r = c.call("initialize", {})
check("initialize announces the exception filter", r["body"]["exceptionBreakpointFilters"][0]["filter"] == "uncaught", r)
check("initialize announces conditions, log points, setVariable and terminate",
      all(r["body"].get(k) for k in ("supportsConditionalBreakpoints", "supportsLogPoints", "supportsSetVariable", "supportsTerminateRequest", "supportsConfigurationDoneRequest")), r["body"])
r = c.call("attach", {})
check("attach is refused and says what to do", r["success"] is False and "launch" in r["message"], r)
r = c.call("launch", {})
check("launch without a program says what is missing", r["success"] is False and "program" in r["message"], r)
r = c.call("launch", {"program": "/no/such/script.dksh"})
check("launch of a missing file says which", r["success"] is False and "/no/such/script.dksh" in r["message"], r)
r = c.call("launch", {"program": "/tmp", "cwd": "/no/such/dir"})
check("launch with a bad cwd says which", r["success"] is False and "/no/such/dir" in r["message"], r)
r = c.call("launch", {"program": "/etc/hosts", "args": [1]})
check("launch args must be strings", r["success"] is False and "args" in r["message"], r)
r = c.call("frobnicate", {})
check("an unknown request is refused by name", r["success"] is False and "frobnicate" in r["message"], r)
r = c.call("setBreakpoints", {"breakpoints": []})
check("setBreakpoints without a source says so", r["success"] is False and "source" in r["message"], r)
r = c.call("disconnect", {})
check("disconnect before launch is answered", r and r["success"], r)
check("and the adapter exits 0", c.close() == 0, None)

# ---- garbage on the wire does not stop it
c = Client()
c.raw(b"\x00\xff\xfe garbage with no header at all\r\n\r\n")
c.raw(b"Content-Length: banana\r\n\r\n")
c.raw(b"Content-Length: 5\r\n\r\n{nope")
c.raw(b"Content-Length: 2\r\n\r\n[]")
c.raw(b"Content-Length: 4\r\n\r\nnull")
c.raw(b"Content-Length: 99999999999\r\n\r\n")
c.raw(os.urandom(5000))
c.raw(b"\r\n\r\n" * 10)
r = c.call("initialize", {})
check("a request after garbage is answered", r and r["success"], r)
r = c.call("disconnect", {})
check("and disconnect still works", r and r["success"], r)
check("the adapter exited without a crash", c.close() == 0, None)

# ---- fuzz: random requests with random arguments, before and after launch
import random

rng = random.Random(7)
commands = ["initialize", "launch", "setBreakpoints", "setFunctionBreakpoints", "setExceptionBreakpoints", "configurationDone", "threads",
            "stackTrace", "scopes", "variables", "evaluate", "setVariable", "continue", "next", "stepIn", "stepOut", "pause", "source",
            "exceptionInfo", "attach", "restart", "loadedSources", "completions", "nonsense"]


def junk(depth=0):
    kind = rng.choice(["int", "str", "none", "bool", "list", "map", "big"])
    if kind == "int":
        return rng.choice([0, 1, -1, 2, 10 ** 12, 7])
    if kind == "str":
        return rng.choice(["", "x", "n + 1", "/etc/hostname", "[0", "\u00e9", "a" * 300])
    if kind == "none":
        return None
    if kind == "bool":
        return rng.random() < 0.5
    if kind == "big":
        return 10 ** 30
    if depth > 2:
        return 1
    if kind == "list":
        return [junk(depth + 1) for _ in range(rng.randint(0, 3))]
    return {rng.choice(["line", "source", "path", "name", "breakpoints", "frameId", "variablesReference", "expression", "value", "program", "args", "env", "filters", "start", "count", "threadId", "sourceReference", "context"]): junk(depth + 1) for _ in range(rng.randint(0, 4))}


for round_ in range(6):
    c, path = session(SCRIPT, breakpoints={"s": [{"line": 4}]}, stop_on_entry=True)
    for _ in range(60):
        cmd = rng.choice(commands)
        if cmd in ("continue", "next", "stepIn", "stepOut", "terminate", "disconnect"):
            continue
        args = junk() if rng.random() < 0.8 else None
        if cmd == "launch" or cmd == "initialize":
            args = {"program": 5} if rng.random() < 0.5 else args
        c.send(cmd, args if isinstance(args, dict) or args is None else {"arguments": args})
    c.drain(1.5)
    alive = c.proc.poll() is None
    check("fuzz round %d: the adapter is still running" % round_, alive, c.proc.poll())
    if alive:
        r = c.call("threads")
        check("fuzz round %d: and answers" % round_, r and r["success"], r)
        c.call("terminate", {})
    c.close()

# ---- numbers far out of range are answered, not a crash
c, path = session(SCRIPT, breakpoints={"s": [{"line": 10 ** 12}]}, stop_on_entry=True)
r = c.call("setBreakpoints", {"source": {"path": path}, "breakpoints": [{"line": 10 ** 18}]})
check("a breakpoint line far out of range", r and r["success"], r)
r = c.call("source", {"sourceReference": 5000})
check("a sourceReference that was never given", r and r["success"] is False, r)
c.call("terminate", {})
c.close()

# ---- data breakpoints: watch a variable, stop when it changes
DATA = """\
var count = 0
var box = {n: 1}
fn bump(by) {
    var local = 0
    local += by
    count += by
    return local
}
bump(1)
bump(2)
print("done ${count}\\n")
"""
c, path = session(DATA, breakpoints={"s": [{"line": 5}]})
st = c.event("stopped")
r = c.call("scopes", {"frameId": c.call("stackTrace", {"threadId": 1})["body"]["stackFrames"][0]["id"]})
scopes = r["body"]["scopes"]
loc = scopes[0]["variablesReference"]
glob = scopes[1]["variablesReference"]
r = c.call("dataBreakpointInfo", {"variablesReference": glob, "name": "count"})
check("a global can be watched", r and r["success"] and r["body"]["dataId"] and "write" in r["body"]["accessTypes"], r)
gid = r["body"]["dataId"]
r = c.call("dataBreakpointInfo", {"variablesReference": glob, "name": "nothing"})
check("a name that is not there has no dataId", r and r["success"] and r["body"]["dataId"] is None, r)
r = c.call("variables", {"variablesReference": glob})
boxref = [v for v in r["body"]["variables"] if v["name"] == "box"][0]["variablesReference"]
r = c.call("dataBreakpointInfo", {"variablesReference": boxref, "name": "n"})
check("a field of a map cannot be watched", r and r["success"] and r["body"]["dataId"] is None, r)
r = c.call("dataBreakpointInfo", {"variablesReference": loc, "name": "local"})
lid = r["body"]["dataId"]
r = c.call("setDataBreakpoints", {"breakpoints": [{"dataId": gid}, {"dataId": lid}]})
check("setDataBreakpoints verifies both", r and r["success"] and [b["verified"] for b in r["body"]["breakpoints"]] == [True, True], r)
c.call("continue", {"threadId": 1})
st = c.event("stopped")
check("a watched local stops when it changes, as a data breakpoint", st and st["body"]["reason"] == "data breakpoint", st)
frames = c.call("stackTrace", {"threadId": 1})["body"]["stackFrames"]
check("the stop is on the line after the change", frames[0]["line"] == 6, frames[0])
r = c.call("setDataBreakpoints", {"breakpoints": [{"dataId": gid}]})
check("a list without the local drops it and keeps the global", r and [b["verified"] for b in r["body"]["breakpoints"]] == [True], r)
c.call("continue", {"threadId": 1})
st = c.event("stopped")
frames = c.call("stackTrace", {"threadId": 1})["body"]["stackFrames"]
check("the global stops the script when bump changes it", st and st["body"]["reason"] == "data breakpoint" and frames[0]["line"] == 7, [st, frames[0]])
r = c.call("setDataBreakpoints", {"breakpoints": []})
check("an empty list clears them", r and r["success"] and r["body"]["breakpoints"] == [], r)
c.call("continue", {"threadId": 1})
st = c.event("stopped")
check("only the line breakpoint stops it now", st and st["body"]["reason"] == "breakpoint", st)
c.call("continue", {"threadId": 1})
ev = c.event("terminated")
check("then the script runs to the end", ev is not None, None)
c.close()

# ---- child sessions: a breakpoint inside $( ), a pipeline step or a & job gets a session of its own
CHILD_SCRIPT = """\
fn greet(name) {
    var msg = "hello " + name
    print("${msg}\\n")
}
%s
print("after\\n")
"""


def attach_child(parent, token_ok=True, timeout=20):
    """Play the editor: take the parent's startDebugging request and start the second adapter for it."""
    rev = parent.reverse_request("startDebugging", timeout)
    if rev is None:
        return None, None
    cfg = rev["arguments"]["configuration"]
    child = Client()
    child.call("initialize", {"adapterID": "dksh", "linesStartAt1": True, "columnsStartAt1": True, "supportsStartDebuggingRequest": True})
    args = dict(cfg)
    if not token_ok:
        args["token"] = "wrong"
    seq = child.send("attach", args)
    return child, (rev, cfg, seq)


def finish_attach(child, seq):
    init = child.event("initialized")
    child.call("setExceptionBreakpoints", {"filters": ["uncaught"]})
    r = child.call("configurationDone")
    ar = child.response(seq)
    return init, r, ar


for label, line in (("$( )", 'var s = $(greet world)\nprint("got ${s}")'), ("a pipeline step", "greet world | cat"), ("a & job", "greet world &\nwait")):
    c, path = session(CHILD_SCRIPT % line, breakpoints={"s": [{"line": 2}]}, children=True)
    child, info = attach_child(c)
    check("a breakpoint inside %s asks the editor for a session" % label, child is not None, None)
    if child is None:
        c.close()
        continue
    rev, cfg, seq = info
    check("%s: startDebugging asks for an attach to dksh with a pipe name and a token" % label, rev["arguments"]["request"] == "attach" and cfg["type"] == "dksh" and cfg["request"] == "attach" and cfg["childPipe"] and len(cfg["token"]) == 32, rev)
    init, r, ar = finish_attach(child, seq)
    check("%s: the child session is configured and attached" % label, init is not None and r and r["success"] and ar and ar["success"], [init, r, ar])
    st = child.event("stopped")
    check("%s: the child stops at the breakpoint" % label, st and st["body"]["reason"] == "breakpoint", st)
    frames = child.call("stackTrace", {"threadId": 1})["body"]["stackFrames"]
    check("%s: in greet(), line 2" % label, frames[0]["name"] == "greet()" and frames[0]["line"] == 2, frames[0])
    r = child.call("threads")
    check("%s: the thread is named for the child" % label, r and "child" in r["body"]["threads"][0]["name"], r)
    scopes = child.call("scopes", {"frameId": frames[0]["id"]})["body"]["scopes"]
    names = {v["name"]: v["value"] for v in child.call("variables", {"variablesReference": scopes[0]["variablesReference"]})["body"]["variables"]}
    check("%s: the child's variables are readable" % label, names.get("name") == '"world"' or names.get("name") == "world", names)
    r = child.call("evaluate", {"expression": "name + \"!\"", "frameId": frames[0]["id"], "context": "repl"})
    check("%s: evaluate works in the child" % label, r and r["success"] and "world!" in r["body"]["result"], r)
    child.call("next", {"threadId": 1})
    st = child.event("stopped")
    frames = child.call("stackTrace", {"threadId": 1})["body"]["stackFrames"]
    check("%s: next steps the child to line 3" % label, st and st["body"]["reason"] == "step" and frames[0]["line"] == 3, [st, frames[0]])
    child.call("continue", {"threadId": 1})
    ex = child.event("terminated")
    check("%s: the child session ends when the child does" % label, ex is not None, None)
    child.close()
    st = c.event("terminated", 30)
    check("%s: the first session runs on to its end" % label, st is not None, None)
    check("%s: the script's output reached the first session" % label, "after" in c.output("stdout"), c.output("stdout"))
    c.close()

# the child session can leave without ending the child, and a wrong token is refused
c, path = session(CHILD_SCRIPT % 'var s = $(greet world)\nprint("got ${s}")', breakpoints={"s": [{"line": 2}]}, children=True)
child, info = attach_child(c)
init, r, ar = finish_attach(child, info[2])
child.event("stopped")
r = child.call("disconnect")
check("a child session may disconnect", r and r["success"], r)
child.close()
check("the child goes on after its session left, and the first session ends", c.event("terminated", 30) is not None, None)
check("the first session got the child's output", "got hello world" in c.output("stdout"), c.output("stdout"))
c.close()

c, path = session(CHILD_SCRIPT % 'var s = $(greet world)\nprint("got ${s}")', breakpoints={"s": [{"line": 2}]}, children=True)
child, info = attach_child(c, token_ok=False)
rev, cfg, seq = info
ar = child.response(seq)
check("a session with the wrong token is refused", ar is not None and not ar["success"], ar)
child.close()
check("the child does not stop for it, and the script ends", c.event("terminated", 40) is not None, None)
check("the refusal is said in the first session", "did not stop" in c.output("console"), c.output("console"))
c.close()

# debug.breakpoint() in a child stops in its own session, with no breakpoint set
c, path = session("fn f() {\n    debug.breakpoint()\n    return 7\n}\nvar s = $(f)\nprint(\"got ${s}\\n\")\n", children=True)
child, info = attach_child(c)
check("debug.breakpoint() inside $( ) asks for a session", child is not None, None)
if child is not None:
    finish_attach(child, info[2])
    st = child.event("stopped")
    check("debug.breakpoint() in the child stops there", st is not None and st["body"]["reason"] in ("breakpoint", "step", "pause", "entry"), st)
    child.call("continue", {"threadId": 1})
    check("the child session ends with the child", child.event("terminated") is not None, None)
    child.close()
    check("the first session runs on to its end", c.event("terminated", 30) is not None, None)
c.close()

# an editor that cannot start sessions, or a launch that turns them off, gets the old note
for label, kw in (("an editor without startDebugging", {"children": None}), ("followChildren false", {"children": False})):
    c, path = session(CHILD_SCRIPT % 'var s = $(greet world)\nprint("got ${s}")', breakpoints={"s": [{"line": 2}]}, **kw)
    check("%s: the child does not ask for a session" % label, c.reverse_request("startDebugging", 3) is None, None)
    check("%s: the script ends without a stop" % label, c.event("terminated", 30) is not None and not any(e["event"] == "stopped" for e in c.every), None)
    check("%s: the output says it did not stop in the child" % label, "not stopping" in c.output("console"), c.output("console"))
    c.close()

# a child that never stops opens nothing
c, path = session(CHILD_SCRIPT % 'var s = $(greet world)\nprint("got ${s}")', children=True)
check("no breakpoint, no session", c.event("terminated", 30) is not None and c.reverse_request("startDebugging", 1) is None, None)
c.close()

# a second adapter told to attach to a pipe that is not there says so, and a path is not a pipe name
c2 = Client()
c2.call("initialize", {"adapterID": "dksh"})
r = c2.call("attach", {"childPipe": "c1-1", "token": "x"})
check("attach to a pipe nobody waits on is answered with a reason", r and not r["success"] and "gone" in r["message"], r)
c2.close()
c2 = Client()
c2.call("initialize", {"adapterID": "dksh"})
r = c2.call("attach", {"childPipe": "../../etc/passwd", "token": "x"})
check("a childPipe that is a path is refused", r and not r["success"] and "name" in r["message"], r)
c2.close()

# ---- the end: a script blocked in a program or a sleep must still be answered, and nothing is left behind
def proc_table():
    table = {}
    if not os.path.exists("/proc/self/stat"):  # the BSDs: no Linux /proc
        out = subprocess.run(["ps", "-axo", "pid=", "-o", "ppid=", "-o", "stat="], capture_output=True, text=True, check=True).stdout
        for line in out.splitlines():
            pid, ppid, state = line.split()[:3]
            table[int(pid)] = (state[0], int(ppid))
        return table
    for name in os.listdir("/proc"):
        if not name.isdigit():
            continue
        try:
            with open("/proc/%s/stat" % name) as f:
                rest = f.read().rsplit(")", 1)[1].split()
        except OSError:
            continue
        table[int(name)] = (rest[0], int(rest[1]))  # state, parent
    return table


def descendants(pid):
    table = proc_table()
    found = []
    todo = [pid]
    while todo:
        top = todo.pop()
        for p, (state, parent) in table.items():
            if parent == top and p not in found:
                found.append(p)
                todo.append(p)
    return found


def alive(pids):
    table = proc_table()
    return [p for p in pids if p in table and table[p][0] != "Z"]


def blocked_session(body):
    c, path = session('print("start\\n")\n' + body + '\nprint("after\\n")\n')
    deadline = time.time() + 20
    while "start" not in c.output("stdout") and time.time() < deadline:
        m = c.message(1)
        if m:
            c.file(m)
    time.sleep(0.4)
    kids = descendants(c.proc.pid)
    return c, kids


def ended_by(c, kids, label, limit=6):
    t0 = time.time()
    try:
        c.proc.wait(timeout=limit)
    except subprocess.TimeoutExpired:
        check("%s: the adapter ends within %d seconds" % (label, limit), False, None)
        c.proc.kill()
        c.proc.wait()
    check("%s: the adapter ends in time" % label, time.time() - t0 < limit, None)
    time.sleep(0.3)
    check("%s: the program and the reader are gone" % label, alive(kids) == [], alive(kids))
    for p in alive(kids):
        os.kill(p, 9)


for what in ("sleep 300", "sleep(300)", "var s = $(sleep 300)"):
    for how in ("disconnect", "terminate"):
        label = "%s then %s" % (what, how)
        c, kids = blocked_session(what)
        check("%s: something to wait for runs" % label, len(kids) >= 2 or what == "sleep(300)", kids)
        t0 = time.time()
        r = c.call(how, timeout=5)
        check("%s: it is answered" % label, r is not None and r["success"], r)
        check("%s: answered quickly" % label, time.time() - t0 < 4, time.time() - t0)
        if how == "terminate":
            check("%s: terminated is sent" % label, c.event("terminated", 5) is not None, None)
        ended_by(c, kids, label)
        c.proc.stdout.close()
        c.proc.stderr.close()
        c.proc.stdin.close() if not c.proc.stdin.closed else None

for how in ("eof", "SIGTERM", "SIGINT"):
    c, kids = blocked_session("sleep 300")
    if how == "eof":
        c.proc.stdin.close()
    else:
        os.kill(c.proc.pid, getattr(__import__("signal"), how))
    ended_by(c, kids, "sleep 300 then " + how)

# pause cannot stop a program: it is answered, says so, and the script stops at its next statement
c, kids = blocked_session("sleep 2")
t0 = time.time()
r = c.call("pause", {"threadId": 1}, timeout=5)
check("pause in a sleep is answered", r is not None and r["success"] and time.time() - t0 < 1.5, r)
c.drain(0.5)
check("pause in a sleep says the script is in a program", "waiting for a program" in c.output("console"), c.output("console"))
st = c.event("stopped", 10)
check("pause in a sleep stops after it, with reason pause", st is not None and st["body"]["reason"] == "pause", st)
r = c.call("disconnect", timeout=5)
check("disconnect after that is answered", r is not None and r["success"], r)
ended_by(c, kids, "pause then disconnect")

# ---- the launch: where the script runs
def raw_launch(client_cwd, launch):
    c = Client(cwd=client_cwd)
    c.call("initialize", {"adapterID": "dksh"})
    seq = c.send("launch", launch)
    while True:
        m = c.message(10)
        if m is None:
            return c, None, None
        if m["type"] == "response" and m["request_seq"] == seq:
            return c, m, seq
        if m["type"] == "event" and m["event"] == "initialized":
            c.call("setExceptionBreakpoints", {"filters": []})
            c.call("configurationDone")
            return c, c.response(seq), seq


where = os.path.realpath(tempfile.mkdtemp())
elsewhere = os.path.realpath(tempfile.mkdtemp())
sub = os.path.join(where, "sub")
os.mkdir(sub)
with open(os.path.join(sub, "pwd.dksh"), "w") as f:
    f.write("pwd\n")
c, r, _ = raw_launch(elsewhere, {"program": os.path.join(sub, "pwd.dksh")})
c.event("terminated", 20)
check("no cwd: the script runs in its own folder", c.output("stdout").strip() == sub, c.output("stdout"))
c.close()
c, r, _ = raw_launch(elsewhere, {"program": os.path.join(sub, "pwd.dksh"), "cwd": where})
c.event("terminated", 20)
check("cwd given: the script runs there", c.output("stdout").strip() == where, c.output("stdout"))
c.close()
c, r, _ = raw_launch(where, {"program": "sub/pwd.dksh"})
c.event("terminated", 20)
check("a relative program is found from the adapter's folder, and runs in its own", r and r["success"] and c.output("stdout").strip() == sub, (r, c.output("stdout")))
c.close()
c, r, _ = raw_launch(elsewhere, {"program": "pwd.dksh", "cwd": sub})
c.event("terminated", 20)
check("a relative program is found from cwd", r and r["success"] and c.output("stdout").strip() == sub, (r, c.output("stdout")))
c.close()
c, r, _ = raw_launch(elsewhere, {"program": "pwd.dksh"})
check("a relative program that is not there is refused", r is not None and not r["success"] and "not a file" in r["message"], r)
c.close()

for label, launch, word in (("args that is a string", {"args": "one two"}, "args"), ("args that is a number", {"args": 3}, "args"),
                            ("stopOnEntry that is a string", {"stopOnEntry": "yes"}, "stopOnEntry"), ("noDebug that is a number", {"noDebug": 1}, "noDebug"),
                            ("cwd that is a list", {"cwd": ["x"]}, "cwd")):
    launch["program"] = os.path.join(sub, "pwd.dksh")
    c, r, _ = raw_launch(elsewhere, launch)
    check("%s is refused with its name" % label, r is not None and not r["success"] and word in r["message"], r)
    c.close()

# ---- stackTrace of a thread that is not there; hover that only looks; names of functions with no name
HOVER = """\
var n = 0
var data = {items: [10, 20]}
fn bump() {
    n += 1
    return n
}
var f = fn(x) {
    return x + 1
}
var r = f(1)
print("n is ${n}\\n")
"""
c, path = session(HOVER, breakpoints={"s": [{"line": 8}]})
st = c.event("stopped", 20)
r = c.call("stackTrace", {"threadId": 2})
check("stackTrace of an unknown thread is an error", r and not r["success"] and "thread" in r["message"], r)
r = c.call("stackTrace", {})
check("stackTrace without a thread is an error", r and not r["success"], r)
r = c.call("stackTrace", {"threadId": 1})
frames = r["body"]["stackFrames"]
check("a function with no name is called fn, without ()", frames[0]["name"] == "fn", frames)
for text, ok in (("bump()", False), ("n = 5", False), ("data.items[0]", True), ("n", True), ("data[\"items\"][1 + 0]", True),
                 ("$(echo hi)", False), ("data[bump()]", False), ("\"a${bump()}\"", False), ("n += 1", False), ("a\nb", False)):
    r = c.call("evaluate", {"expression": text, "context": "hover", "frameId": 2})
    check("hover %r %s" % (text, "is shown" if ok else "is refused"), r is not None and r["success"] == ok, r)
r = c.call("evaluate", {"expression": "n", "context": "hover", "frameId": 2})
check("hover changed nothing", r and r["success"] and r["body"]["result"] == "0", r)
r = c.call("evaluate", {"expression": "bump()", "context": "watch", "frameId": 2})
check("a watch expression may still call", r and r["success"], r)
c.call("disconnect")
c.close()

# ---- the option checks
r = subprocess.run([dksh, "--dap", "script.dksh"], capture_output=True, text=True, timeout=20)
check("--dap with a script is refused with a reason", r.returncode == 2 and "launch request" in r.stderr, r)
r = subprocess.run([dksh, "--dap", "--debug"], capture_output=True, text=True, timeout=20)
check("--dap with --debug is refused", r.returncode == 2, r)
r = subprocess.run([dksh, "--dap"], input=b"", capture_output=True, timeout=20)
check("--dap with nothing on standard input ends at once", r.returncode == 0, r)

print("dap: %d of %d checks passed" % (checks - len(failed), checks))
sys.exit(1 if failed else 0)
