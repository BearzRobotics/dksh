#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""--trace, --coverage and --profile, and DKSH_TRACE_FILE.

Usage: tracing.py /path/to/dksh
"""
import json
import os
import subprocess
import sys
import tempfile

dksh = os.path.abspath(sys.argv[1])
failed = []


def check(name, ok, got=None):
    if not ok:
        failed.append(name)
        print("FAIL", name, "" if got is None else repr(got)[:600])


def run(args, env=None, cwd=None):
    e = dict(os.environ)
    e.pop("DKSH_TRACE_FILE", None)
    e.update(env or {})
    return subprocess.run([dksh] + args, capture_output=True, text=True, env=e, cwd=cwd, timeout=60)


SCRIPT = """fn total(xs) {
    var s = 0
    for (x in xs) {
        s += x
    }
    return s
}

fn unused() {
    print("never")
}

fn fail() {
    error("boom")
}

var r = total([1, 2, 3])
print("${r}\\n")
if (r > 100) {
    print("big")
}
echo hi | cat
A=1 true
"""

L = {t: i + 1 for i, t in enumerate(SCRIPT.splitlines())}
CALL, ECHO, TRUE = L["var r = total([1, 2, 3])"], L["echo hi | cat"], L["A=1 true"]
UNUSED, BIG = L["    print(\"never\")"], L["    print(\"big\")"]

with tempfile.TemporaryDirectory() as d:
    path = os.path.join(d, "a.dksh")
    with open(path, "w") as f:
        f.write(SCRIPT)

    # ---- -x is as it was
    r = run(["-x", path])
    check("-x writes the text trace", "+ %s:%d: echo hi\n" % (path, ECHO) in r.stderr and "+ %s:%d: A=1 true\n" % (path, TRUE) in r.stderr, r.stderr)
    r2 = run(["--trace=text", path])
    check("--trace=text is -x", r2.stderr == r.stderr and r2.stdout == r.stdout, r2.stderr)

    # ---- json
    r = run(["--trace=json", path])
    check("json trace: the script's output is unchanged", r.stdout == "6\nhi\n", r.stdout)
    events = [json.loads(l) for l in r.stderr.splitlines()]
    check("json trace: every line is an object", all(isinstance(e, dict) for e in events), r.stderr)
    cmds = [e for e in events if e["event"] == "command"]
    check("json trace: the commands", [c["command"] for c in cmds] == [["echo", "hi"], ["cat"], ["true"]], cmds)
    c = cmds[2]
    check("json trace: a command's fields", c["file"] == path and c["line"] == TRUE and c["env"] == {"A": "1"} and c["kind"] == "external"
          and c["status"] == 0 and c["duration"] >= 0 and c["time"] > 1e9 and c["function"] is None, c)
    check("json trace: kinds", cmds[0]["kind"] == "builtin" and cmds[1]["kind"] == "external", cmds)
    call = [e for e in events if e["event"] == "call"][0]
    ret = [e for e in events if e["event"] == "return"][0]
    check("json trace: a call", call["function"] == "total" and call["args"] == [[1, 2, 3]] and call["line"] == CALL and call["depth"] == 1, call)
    check("json trace: a return", ret["function"] == "total" and ret["value"] == 6 and ret["error"] is False and ret["duration"] >= 0, ret)
    r = run(["--trace=json", "-c", "fn f() { return 1 }\nfn g() { return f() + 1 }\nprint(g())"])
    names = [(e["event"], e["function"], e["depth"]) for e in map(json.loads, r.stderr.splitlines())]
    check("json trace: nested calls", names == [("call", "g", 1), ("call", "f", 2), ("return", "f", 2), ("return", "g", 1)], names)
    r = run(["--trace=json", "-c", "fn f() { error(\"boom\") }\ntry { f() } catch (e) { print(\"caught\") }"])
    ev = [json.loads(l) for l in r.stderr.splitlines()]
    check("json trace: a call that fails", ev[-1]["event"] == "return" and ev[-1]["error"] is True and ev[-1]["value"] is None, r.stderr)
    r = run(["--trace=json", "-c", "fn f() { ls /nonexistent-dir-x }\nf()"])
    ev = [json.loads(l) for l in r.stderr.splitlines() if l.startswith("{")]
    cm = [e for e in ev if e["event"] == "command"]
    check("json trace: a command in a function, with its failure", cm and cm[0]["function"] == "f" and cm[0]["status"] != 0, r.stderr)
    big = os.path.join(d, "big.txt")
    with open(big, "w") as f:
        f.write("x" * 1000)
    r = run(["--trace=json", "-c", "fn f(s) { return 1 }\nf(file.read(\"%s\"))" % big])
    check("json trace: a long argument is shortened", len(r.stderr) < 600 and json.loads(r.stderr.splitlines()[0])["args"][0].endswith("…"), r.stderr)

    # ---- calls
    r = run(["--trace=calls", path])
    lines = r.stderr.splitlines()
    check("calls trace: call and return lines", "> %s:%d total([1,2,3])" % (path, CALL) in lines and any(l.startswith("< total returned 6 (") for l in lines), r.stderr)
    check("calls trace: -x lines too", "+ %s:%d: echo hi" % (path, ECHO) in lines, r.stderr)

    # ---- DKSH_TRACE_FILE
    out = os.path.join(d, "trace.log")
    r = run(["--trace=json", path], env={"DKSH_TRACE_FILE": out})
    check("trace file: nothing on stderr", r.stderr == "", r.stderr)
    with open(out) as f:
        n1 = len(f.read().splitlines())
    check("trace file: the lines are there", n1 == 5, n1)
    run(["-x", path], env={"DKSH_TRACE_FILE": out})
    with open(out) as f:
        text = f.read()
    check("trace file: -x appends to it too", len(text.splitlines()) == n1 + 3 and "+ %s:%d: echo hi" % (path, ECHO) in text, text)
    r = run(["-x", path], env={"DKSH_TRACE_FILE": "/nonexistent-dir-x/t"})
    check("trace file: an unwritable file is said once, the trace goes to stderr", r.stderr.count("cannot write the trace") == 1 and "echo hi" in r.stderr, r.stderr)

    # ---- coverage
    r = run(["--coverage", path])
    check("coverage: the script's output is unchanged", r.stdout == "6\nhi\n", r.stdout)
    check("coverage: the summary", "coverage:\n  %s: " % path in r.stderr and "    not run: %d, %d, %d\n" % (UNUSED, L["    error(\"boom\")"], BIG) in r.stderr, r.stderr)
    rep = os.path.join(d, "cov.json")
    r = run(["--coverage=" + rep, path])
    check("coverage=FILE: nothing on stderr", r.stderr == "", r.stderr)
    with open(rep) as f:
        j = json.load(f)
    fl = j["files"][0]
    check("coverage json", fl["file"] == path and UNUSED in fl["missed"] and BIG in fl["missed"] and CALL in fl["executed"] and fl["lines"] == fl["covered"] + len(fl["missed"])
          and j["total"]["lines"] == fl["lines"], j)
    lib = os.path.join(d, "lib.dksh")
    with open(lib, "w") as f:
        f.write("pub fn used() { return 1 }\npub fn spare() {\n    return 2\n}\n")
    main = os.path.join(d, "m.dksh")
    with open(main, "w") as f:
        f.write('import "./lib" as lib\nprint(lib.used())\n\ntest "uses" {\n    assert(lib.used() == 1)\n}\n')
    r = run(["--coverage", main])
    check("coverage: imported files are measured", "lib.dksh" in r.stderr and "total:" in r.stderr and "lib.dksh: 2 of 3 lines (67%)\n    not run: 3\n" in r.stderr, r.stderr)
    r = run(["--test", "--coverage", main])
    check("coverage with --test counts the tests", "ok   uses" in r.stdout and "m.dksh: 3 of 4 lines (75%)\n    not run: 2\n" in r.stderr, (r.stdout, r.stderr))
    r = run(["--coverage", "-c", "print(1)\nif (false) {\n    print(2)\n}"])
    check("coverage of -c", "  -c: 2 of 3 lines (67%)\n    not run: 3\n" in r.stderr, r.stderr)
    r = run(["--coverage", "-c", "print(1)\nexit(3)"])
    check("coverage is written after exit, and the status is kept", r.returncode == 3 and "coverage:" in r.stderr, (r.returncode, r.stderr))

    # ---- profile
    prof = os.path.join(d, "prof.json")
    r = run(["--profile=" + prof, "-c", "fn inner() { sleep(0.05) }\nfn outer() { inner()\n inner() }\nouter()\nsleep 0.02"])
    check("profile=FILE: nothing on stderr", r.stderr == "", r.stderr)
    with open(prof) as f:
        j = json.load(f)
    fn = {x["name"]: x for x in j["functions"]}
    check("profile: calls", fn["inner"]["calls"] == 2 and fn["outer"]["calls"] == 1, fn)
    check("profile: total and self", fn["inner"]["total"] >= 0.09 and fn["outer"]["total"] >= 0.09 and fn["outer"]["self"] < 0.05 and fn["inner"]["self"] >= 0.09, fn)
    check("profile: the run took at least the sum", j["total"] >= 0.1, j["total"])
    r = run(["--profile=" + prof, "-c", "sh -c 'exit 0'\nsh -c 'exit 0'\nfn f() { f2() }\nfn f2() { return 1 }\nf()\n"])
    with open(prof) as f:
        j = json.load(f)
    check("profile: programs", [c for c in j["commands"] if c["name"] == "sh"][0]["calls"] == 2, j)
    r = run(["--profile", "-c", "fn f(n) { if (n > 0) { f(n - 1) } }\nf(3)\nsh -c true"])
    check("profile: the table", "profile:" in r.stderr and "function" in r.stderr and "command" in r.stderr and "calls" in r.stderr, r.stderr)
    r = run(["--profile=" + prof, "-c", "fn f(n) { if (n > 0) { f(n - 1) } }\nf(3)"])
    with open(prof) as f:
        j = json.load(f)
    f1 = j["functions"][0]
    check("profile: recursion counts the outer call's time once", f1["calls"] == 4 and f1["total"] >= f1["self"] - 1e-9 and f1["total"] <= j["total"], j)
    st = {s["stack"]: s["self"] for s in j["stacks"]}
    check("profile: stacks by call path", set(st) == {"f", "f;f", "f;f;f", "f;f;f;f"}, st)
    r = run(["--profile=" + prof, "-c", "fn a() { b() }\nfn b() { sleep(0.03) }\na()\nb()"])
    with open(prof) as f:
        j = json.load(f)
    st = {s["stack"]: s["self"] for s in j["stacks"]}
    check("profile: the same function under two callers", st.get("a;b", 0) >= 0.03 and st.get("b", 0) >= 0.03 and "a" in st, st)

    # ---- the options are checked
    r = run(["--trace=xml", path])
    check("--trace=xml is refused", r.returncode == 2 and "text, calls or json" in r.stderr, (r.returncode, r.stderr))
    r = run(["--trace", path])
    check("--trace alone is refused", r.returncode == 2 and "text, calls or json" in r.stderr, (r.returncode, r.stderr))
    for opt in ("--coverage", "--profile"):
        r = run([opt, "-n", path])
        check(opt + " with -n is refused", r.returncode == 2 and "do not go with" in r.stderr, (r.returncode, r.stderr))
        r = run([opt])
        check(opt + " without a script is refused", r.returncode == 2 and "need a script" in r.stderr, (r.returncode, r.stderr))
        r = run([opt + "=", path])
        check(opt + "= without a name is refused", r.returncode == 2 and "needs a file name" in r.stderr, (r.returncode, r.stderr))
    r = run(["--coverage=/nonexistent-dir-x/c.json", path])
    check("an unwritable report is said", "cannot write the coverage report" in r.stderr and r.returncode == 0, (r.returncode, r.stderr))

    # ---- off means off
    r = run([path])
    check("without options nothing extra is written", r.stderr == "" and r.stdout == "6\nhi\n", r.stderr)

print("tracing tests: %d failed" % len(failed))
sys.exit(1 if failed else 0)
