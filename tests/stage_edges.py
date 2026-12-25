#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Every stage and every regex method, given the input and arguments that break things.

Each stage of `|>` is run over a set of awkward subjects (null, a number, text, an empty and a full list, records,
records with a missing field, a mixed list, a map, a long list) with every awkward argument in the first place and
pairs of them (field selectors such as `.a` and `.a.b` among them). The regex methods get awkward patterns and
subjects, including a pattern that would take exponential time in a backtracking engine. A call may succeed or
raise an error. It must not crash the interpreter, hang, use more than a gigabyte, or write an error message that is
not text.

usage: tests/stage_edges.py [path/to/dksh] [--only NAME]
"""
import os
import re
import resource
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
argv = sys.argv[1:]
ONLY = argv[argv.index("--only") + 1] if "--only" in argv else None
args = [a for i, a in enumerate(argv) if not a.startswith("--") and not (i > 0 and argv[i - 1] == "--only")]
DKSH = os.path.abspath(args[0]) if args else os.path.join(ROOT, "zig-out/usr/bin/dksh")

STAGES = ["where", "first", "select", "sortBy", "map", "from", "to", "last", "skip", "drop", "takeWhile", "skipWhile",
          "chunks", "window", "upsert", "transpose", "join", "items", "find", "union", "intersect", "except", "uniq",
          "any", "all", "compact", "reject", "get", "columns", "groupBy", "reverse", "each", "insert", "update",
          "rename", "default", "flatten", "enumerate", "append", "prepend", "merge", "zip", "count", "measure",
          "reduce", "schema", "tap", "lines", "table", "list"]

SUBJECTS = [
    "null", "0", '""', '"a\\nb\\n\\nc"', "[]", "[1, 2, 3]", '["b", "a", "b"]', "[{a: 1, b: 2}, {a: 2, b: 1}]",
    '[{a: 1}, "x", null, 3]', "[{a: {b: 1}}, {a: {b: 2}}, {c: 1}]", "{a: 1, b: [1, 2]}", "[[1, [2]], 3]",
    "[1.5, -2, 9223372036854775807]", '[{a: "é日本"}, {a: ""}]', 'bytes.fromInts([255, 254])',
]
ARGS = ["null", "0", "1", "-1", "9223372036854775807", '""', '"a"', '"abc"', ".a", ".a.b", ".zz", "(x) => x",
        "(x) => x == 1", "(a, b) => a", "[1]", "{a: 1}", "true", '"csv"', '"json"']
PAIRS = ["null", "1", '"a"', ".a", "(x) => x", "[1]", '"csv"']


def limits():
    resource.setrlimit(getattr(resource, "RLIMIT_AS", None) or resource.RLIMIT_DATA, (1 << 30, 1 << 30))
    os.setsid()


def calls_for(stage):
    out = []
    for s in SUBJECTS:
        out.append("%s |> %s" % (s, stage))
        for a in ARGS:
            out.append("%s |> %s(%s)" % (s, stage, a))
        for a in PAIRS:
            for b in PAIRS:
                out.append("%s |> %s(%s, %s)" % (s, stage, a, b))
    return out


REGEX_PATTERNS = ['"a+"', '"(a*)*b"', '"(a|aa)+$"', '"(?i)ABC"', '"\\\\p{L}+"', '"[a-"', '"("', '")"', '"a{99999}"', '"\\\\"',
                  '"(?<n>a)"', '"^$"', '""', '"."', '"[^a]"', '"a**"', '"\\\\d{1,3}(,\\\\d{3})*"', '"(?:a)(?=b)"']
REGEX_SUBJECTS = ['""', '"aaa"', '"é日本😀"', "text.repeat(\"a\", 50000)", "text.repeat(\"a\", 40) + \"c\"", "bytes.fromInts([255, 97])",
                  "null", "1", "[]"]
REGEX_METHODS = ["test", "match", "matchAll", "replace", "split"]


def regex_calls():
    out = []
    for p in REGEX_PATTERNS:
        out.append("regex(%s)" % p)
        for s in REGEX_SUBJECTS:
            for m in REGEX_METHODS:
                if m == "replace":
                    for r in ['""', '"x"', '"$1"', '"\\${n}"', '"\\\\"', "null"]:
                        out.append("regex(%s).%s(%s, %s)" % (p, m, s, r))
                        out.append("regex(%s).%s(%s, %s, 1)" % (p, m, s, r))
                        out.append("regex(%s).%s(%s, %s, -1)" % (p, m, s, r))
                elif m == "split":
                    for lim in ["null", "0", "1", "-1", "9223372036854775807"]:
                        out.append("regex(%s).%s(%s, %s)" % (p, m, s, lim))
                else:
                    out.append("regex(%s).%s(%s)" % (p, m, s))
    return out


def run(label, calls, cwd):
    lines = []
    for c in calls:
        if label == "regex":
            lines.append('try { var r = %s; print("ok\\n") } catch (e) { print("E ", e.message, "\\n") }' % c)
        else:
            lines.append('try { var r = list.collect(%s); print("ok\\n") } catch (e) { print("E ", e.message, "\\n") }' % c)
    path = os.path.join(cwd, "stage.dksh")
    open(path, "w").write("\n".join(lines) + "\n")
    try:
        p = subprocess.run([DKSH, path], capture_output=True, cwd=cwd, timeout=120, preexec_fn=limits, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        return "hang (120 s)"
    err = p.stderr.decode("utf-8", "replace")
    out = p.stdout
    if p.returncode < 0 or p.returncode >= 128:
        return "killed or crashed (status %d)" % p.returncode
    if "panic" in err:
        return "panic: " + err.strip().splitlines()[0][:150]
    if p.returncode != 0:
        return "stopped early (status %d): %s" % (p.returncode, (err.strip().splitlines() or [""])[0][:200])
    try:
        text = out.decode("utf-8")
    except UnicodeDecodeError:
        return "an error message that is not UTF-8 text"
    answered = [l for l in text.split("\n") if l == "ok" or l.startswith("E ")]
    if len(answered) != len(calls):
        return "answered %d of %d calls" % (len(answered), len(calls))
    return None


def main():
    cwd = tempfile.mkdtemp(prefix="stage-edges-")
    failures = []
    total = 0
    for st in STAGES:
        if ONLY and st != ONLY:
            continue
        calls = calls_for(st)
        total += len(calls)
        problem = run(st, calls, cwd)
        if problem:
            failures.append(st)
            print("FAIL stage %s: %s" % (st, problem))
    if not ONLY or ONLY == "regex":
        calls = regex_calls()
        total += len(calls)
        problem = run("regex", calls, cwd)
        if problem:
            failures.append("regex")
            print("FAIL regex: %s" % problem)
    print("\n%d stage and method calls with awkward input" % total)
    print("stage edge tests: %d failed" % len(failures))
    return 1 if failures else 0


sys.exit(main())
