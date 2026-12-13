#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The `testing` group and the options of `dksh --test`.

Usage: testing.py /path/to/dksh

Runs small scripts with --test and checks the lines, the status and the JSON,
the skips, the temporary files, the snapshots, and the checks that show their
values. Each script gets its own empty directory.
"""
import json
import os
import re
import subprocess
import sys
import tempfile

dksh = os.path.abspath(sys.argv[1])
failed = 0


def check(name, ok, detail=""):
    global failed
    print(("ok   " if ok else "FAIL ") + name)
    if not ok:
        failed += 1
        if detail:
            print("     " + str(detail).strip().replace("\n", "\n     ")[:700])


def run(args, cwd, env_extra=None, stdin=subprocess.DEVNULL):
    env = {"PATH": "/usr/bin:/bin", "HOME": cwd, "XDG_STATE_HOME": cwd, "LC_ALL": "C.UTF-8", "TMPDIR": cwd}
    env.update(env_extra or {})
    return subprocess.run([dksh] + args, cwd=cwd, env=env, capture_output=True, text=True, stdin=stdin, timeout=120)


def case(name, source, args=None, env=None, expect_status=None, expect_out=None, expect_err=None, regex_out=None):
    with tempfile.TemporaryDirectory() as tmp:
        tmp = os.path.realpath(tmp)
        with open(os.path.join(tmp, "t.dksh"), "w") as f:
            f.write(source)
        r = run(["--test"] + (args or []) + ["t.dksh"], tmp, env)
        ok = True
        if expect_status is not None and r.returncode != expect_status:
            ok = False
        if expect_out is not None and r.stdout != expect_out:
            ok = False
        if regex_out is not None and not re.search(regex_out, r.stdout, re.M):
            ok = False
        if expect_err is not None and expect_err not in r.stderr:
            ok = False
        check(name, ok, f"status {r.returncode}\nstdout: {r.stdout!r}\nstderr: {r.stderr!r}")
        return r, tmp


# ---- skipping and the summary
case("skip is not a failure", '''
test "a" { assert(true) }
test "b" { testing.skip("no network") }
test "c" { assert(true) }
''', expect_status=0, expect_out="ok   a\nskip b (no network)\nok   c\n2 passed, 0 failed, 1 skipped\n")
case("no skip: the summary is as it was", 'test "a" { }\n', expect_status=0, expect_out="ok   a\n1 passed, 0 failed\n")
case("a skip stops the test", '''
var after = false
test "a" { testing.skip("x")
	after = true
}
test "b" { assert(!after) }
''', expect_status=0, expect_out="skip a (x)\nok   b\n1 passed, 0 failed, 1 skipped\n")
case("a try block does not catch a skip", '''
test "a" {
	try { testing.skip("x") } catch (e) { assert(false, "caught") }
}
''', expect_status=0, expect_out="skip a (x)\n0 passed, 0 failed, 1 skipped\n")
r = run(["-c", 'try { testing.skip("x") } catch (e) { print("${e.message}\\n") }'], tempfile.gettempdir())
check("skip outside --test is an error", "only in a `test` block" in r.stdout or "works only in a `test` block" in r.stdout, r.stdout + r.stderr)

# ---- the checks that show their values
case("eq shows the first difference", '''
test "a" { testing.eq({a: [1, 2, 3]}, {a: [1, 2, 4]}) }
''', expect_status=1, expect_err="testing.eq: expected {a: [1, 2, 4]}, got {a: [1, 2, 3]}\n  at .a[2]: expected 4, got 3")
case("eq on scalars", 'test "a" { testing.eq(1, 2) }\n', expect_status=1, expect_err="testing.eq: expected 2, got 1")
case("eq takes a message", 'test "a" { testing.eq(1, 2, "the answer") }\n', expect_status=1, expect_err="the answer: expected 2, got 1")
case("eq passes", 'test "a" { testing.eq([1, {a: 2}], [1, {a: 2}])\n testing.eq(1, 1.0) }\n', expect_status=0)
case("eq names a missing key and an extra one", '''
test "a" { testing.eq({a: 1}, {a: 1, b: 2}) }
test "b" { testing.eq({a: 1, c: 3}, {a: 1}) }
test "c" { testing.eq([1, 2], [1, 2, 3]) }
''', expect_status=1, expect_err="at .b: expected 2, got no such key")
case("ne", 'test "a" { testing.ne(1, 2) }\ntest "b" { testing.ne(1, 1) }\n', expect_status=1, expect_err="testing.ne: the values are equal: 1")
case("throws returns the message", '''
test "a" {
	var m = testing.throws(fn() { error("disk full") })
	testing.eq(m, "disk full")
	testing.throws(fn() { error("disk full") }, "full")
	testing.throws(fn() { error("disk full") }, regex('^disk'))
}
''', expect_status=0)
case("throws fails when nothing is raised", 'test "a" { testing.throws(fn() { return 3 }) }\n', expect_status=1, expect_err="testing.throws: the function returned 3 and raised no error")
case("throws fails on the wrong message", 'test "a" { testing.throws(fn() { error("disk full") }, "empty") }\n', expect_status=1, expect_err='the error was "disk full", which does not contain "empty"')
case("approx", 'test "a" { testing.approx(1.0000001, 1, 1e-3) }\ntest "b" { testing.approx(1, 2) }\n', expect_status=1, expect_err="testing.approx: 1 and 2 differ by 1")
case("matches", 'test "a" { testing.matches("v1.2", \'^v\\d\') }\ntest "b" { testing.matches("x", \'^v\') }\n', expect_status=1, expect_err='testing.matches: "x" does not match')

# ---- temporary files and the environment
case("temp files go when the test ends", '''
var seen = ""
test "a" {
	seen = file.tempDir()
	var f = file.tempFile("hello")
	assert(file.read(f) == "hello")
	assert(isDir(seen))
	seen = path.dir(f)
}
test "b" { assert(!exists(seen), "left behind: ${seen}") }
''', expect_status=0, expect_out="ok   a\nok   b\n2 passed, 0 failed\n")
case("env sets and restores, also after an error", '''
test "a" {
	env.KEEP = "1"
	testing.env({KEEP: null, MADE: "x"}, fn() {
		assert(env.KEEP == null)
		assert(env.MADE == "x")
	})
	assert(env.KEEP == "1")
	assert(env.MADE == null)
	testing.throws(fn() { testing.env({MADE: "y"}, fn() { error("boom") }) })
	assert(env.MADE == null)
}
''', expect_status=0)

# ---- snapshots
with tempfile.TemporaryDirectory() as tmp:
    tmp = os.path.realpath(tmp)
    with open(os.path.join(tmp, "t.dksh"), "w") as f:
        f.write('test "a" { testing.snapshot("data", {x: [1, 2]}) }\n')
    r = run(["--test", "t.dksh"], tmp)
    check("snapshot: the first run writes it", r.returncode == 0 and "NOTE: snapshot data written" in r.stdout
          and os.path.exists(os.path.join(tmp, "snapshots", "data.snap")), r.stdout + r.stderr)
    r = run(["--test", "t.dksh"], tmp)
    check("snapshot: the second run passes", r.returncode == 0 and "NOTE" not in r.stdout, r.stdout + r.stderr)
    with open(os.path.join(tmp, "t.dksh"), "w") as f:
        f.write('test "a" { testing.snapshot("data", {x: [1, 3]}) }\n')
    r = run(["--test", "t.dksh"], tmp)
    check("snapshot: a change fails with a line diff", r.returncode == 1 and "- " in r.stderr and "+ " in r.stderr and "DKSH_UPDATE" in r.stderr, r.stderr)
    r = run(["--test", "t.dksh"], tmp, {"DKSH_UPDATE": "1"})
    check("snapshot: DKSH_UPDATE replaces it", r.returncode == 0 and "updated" in r.stdout, r.stdout + r.stderr)
    r = run(["--test", "t.dksh"], tmp)
    check("snapshot: and the new one passes", r.returncode == 0, r.stdout + r.stderr)
case("snapshot: a name with a slash or .. is refused", 'test "a" { testing.snapshot("../x", "t") }\ntest "b" { testing.snapshot("a/b", "t") }\n',
     expect_status=1, expect_err="a plain file name")

# ---- bench and the collector
case("bench", '''
test "a" {
	var b = testing.bench(fn() { var s = 0\n for (i in 0..100) { s += i } }, {runs: 4})
	assert(b.runs == 4 && b.min <= b.median && b.median <= b.max && b.mean >= b.min)
}
''', expect_status=0)
case("gc reports live bytes", 'test "a" { var s = debug.gc()\n assert(s.live > 0 && s.collections > 0) }\n', expect_status=0)
case("noLeak finds a list that only grows", '''
var cache = []
fn grow() {
	var row = []
	for (i in 0..200) { list.push(row, i) }
	list.push(cache, row)
}
test "a" { debug.noLeak(grow, {runs: 20, slack: 1000}) }
''', expect_status=1, expect_err="debug.noLeak: possible leak: live memory grew by")
case("noLeak passes when memory is steady", '''
fn steady() {
	var row = []
	for (i in 0..200) { list.push(row, i) }
}
test "a" { var r = debug.noLeak(steady)\n assert(r.growth < 262144) }
''', expect_status=0)
case("gcStress returns the value and restores the setting", '''
test "a" {
	var n = debug.gcStress(20, fn() {
		var t = []
		for (i in 0..200) { list.push(t, "x${i}") }
		return len(t)
	})
	testing.eq(n, 200)
}
''', expect_status=0)
case("a bad setting is named", 'test "a" { debug.noLeak(fn() { }, {runz: 3}) }\n', expect_status=1, expect_err="debug.noLeak: unknown setting `runz`")

# ---- the options of --test
many = '''
test "alpha" { assert(true) }
test "beta" { assert(false, "no") }
test "gamma" { testing.skip("later") }
'''
case("--filter", many, ["--filter=a"], expect_status=1, expect_out="ok   alpha\nFAIL beta\nskip gamma (later)\n1 passed, 1 failed, 1 skipped\n")
case("--filter narrows", many, ["--filter=alp"], expect_status=0, expect_out="ok   alpha\n1 passed, 0 failed\n")
case("--times", 'test "a" { }\n', ["--times"], expect_status=0, regex_out=r"^ok   a \(\d+\.\d{3}s\)$")
case("--memory", 'test "a" { var x = []\n for (i in 0..5000) { list.push(x, i) } }\ntest "b" { }\n', ["--memory"], expect_status=0, regex_out=r"^ok   a [+-]?\d+(\.\d)? (B|KB|MB)$")
case("--gc-stress runs the tests", 'test "a" { var t = []\n for (i in 0..300) { list.push(t, "x${i}") }\n assert(len(t) == 300) }\n', ["--gc-stress=25"], expect_status=0, expect_out="ok   a\n1 passed, 0 failed\n")

with tempfile.TemporaryDirectory() as tmp:
    tmp = os.path.realpath(tmp)
    with open(os.path.join(tmp, "t.dksh"), "w") as f:
        f.write('test "ok one" { print("noise\\n") }\ntest "bad" { assert(false, "nope") }\ntest "skipped" { testing.skip("why") }\n')
    r = run(["--test", "--json", "t.dksh"], tmp)
    try:
        doc = json.loads(r.stdout)
    except ValueError as e:
        doc = None
    check("--json: standard output is one JSON document", doc is not None, r.stdout)
    if doc:
        names = [(t["name"], t["status"]) for t in doc["tests"]]
        check("--json: tests and statuses", names == [("ok one", "ok"), ("bad", "fail"), ("skipped", "skip")], names)
        check("--json: counts, error and reason", (doc["passed"], doc["failed"], doc["skipped"]) == (1, 1, 1)
              and "nope" in doc["tests"][1]["error"] and doc["tests"][2]["reason"] == "why"
              and all(isinstance(t["seconds"], float) for t in doc["tests"]), doc)
    check("--json: the tests' output goes to standard error", "noise" in r.stderr and r.returncode == 1, r.stderr)
    r = run(["--filter=x", "-c", "1"], tmp)
    check("--filter without --test is an error", r.returncode == 2 and "goes with --test" in r.stderr, r.stderr)
    r = run(["--test", "--gc-stress=0", "t.dksh"], tmp)
    check("--gc-stress needs a number", r.returncode == 2, r.stderr)

print("testing: %d failed" % failed)
sys.exit(1 if failed else 0)
