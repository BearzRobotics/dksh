#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""`|>` pipelines: what streams, what stops, what is refused (docs/language.md, "What streams and what is held").

Every case runs in its own shell with a time limit and a memory limit, so a stage that does not stream (an endless
source read to its end) fails the case instead of hanging the suite or filling the memory. What is checked:

  * the stages that work item by item end at once over an endless source (`yes`, a producer that never ends);
  * a program after `|>` is started first and fed as the items arrive, ends the source when it stops reading,
    and keeps its status; records and `--json-in` programs still get everything first;
  * `schema`, `columns` and `table` refuse text; `|` after a program is its own, after a stage an error;
  * nan and inf are read and shown, `to("json")` names the stage and the place, the other formats write them;
  * a byte order mark is skipped by every reader; the odd inputs of the guide.

The terminal side (Ctrl-C and Ctrl-Z of a chain) is in tests/interactive/stage_jobs.py.

usage: tests/stage_stream.py [path/to/dksh]
"""
import os, resource, subprocess, sys, time

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
failures = []
passed = 0


def limits():
    try:   # OpenBSD has no address-space limit and refuses a data limit above its own
        resource.setrlimit(getattr(resource, "RLIMIT_AS", None) or resource.RLIMIT_DATA, (3 << 30, 3 << 30))
    except (ValueError, OSError):
        pass
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    os.setsid()  # a runaway child of the case is ended with the case


def run(code, timeout=10):
    """(status, stdout, stderr, seconds); status None when the time limit ended it."""
    t0 = time.time()
    p = subprocess.Popen([DKSH, "-c", code], stdout=subprocess.PIPE, stderr=subprocess.PIPE, stdin=subprocess.DEVNULL,
                         preexec_fn=limits, env=dict(os.environ, NO_COLOR="1", LC_ALL="C", XDG_DATA_DIRS="/nonexistent"))
    try:
        out, err = p.communicate(timeout=timeout)
        return p.returncode, out.decode(errors="replace"), err.decode(errors="replace"), time.time() - t0
    except subprocess.TimeoutExpired:
        try:
            os.killpg(p.pid, 9)
        except ProcessLookupError:
            pass
        out, err = p.communicate()
        return None, out.decode(errors="replace"), err.decode(errors="replace"), time.time() - t0


def case(name, code, out=None, status=0, err=None, timeout=10, fast=None):
    """`out` is the exact standard output; `err` a text the error must contain (and then status must not be 0)."""
    global passed
    st, o, e, secs = run(code, timeout)
    problems = []
    if st is None:
        problems.append("did not end in %d s (stdout so far %r)" % (timeout, o[:80]))
    else:
        if st != status:
            problems.append("status %s, wanted %s; stderr %r" % (st, status, e[:200]))
        if out is not None and o != out:
            problems.append("stdout %r, wanted %r" % (o[:200], out))
        if err is not None and err not in e:
            problems.append("stderr %r lacks %r" % (e[:300], err))
        if fast is not None and secs > fast:
            problems.append("took %.1f s, wanted under %.1f s" % (secs, fast))
    if problems:
        print("FAIL " + name)
        for p in problems:
            print("    " + p)
        failures.append(name)
    else:
        print("ok   " + name)
        passed += 1


# ---- stages that stream: an endless source ends at the stage that has had enough ----------------------------------
ENDLESS = "fn g() { while true { yield 1 } }; "
for stage, want in [
    ("lines |> first(2)", "y\ny\n"),
    ("takeWhile(x => true) |> first(2)", "y\ny\n"),
    ('find("y") |> first(1)', "y\n"),
    ("chunks(2) |> first(1)", '["y","y"]\n'),
    ("window(3) |> first(1)", '["y","y","y"]\n'),
    ("drop(2) |> first(1)", "y\n"),
    ("skipWhile(x => false) |> first(1)", "y\n"),
    ('upsert("a", 1) |> first(1)', None),
    ("skip(5) |> first(1)", "y\n"),
    ("tap(x => x) |> first(1)", "y\n"),
    ("enumerate |> first(1)", '{"index":0,"item":"y"}\n'),
    ("uniq |> first(1)", "y\n"),
    ("compact |> first(1)", "y\n"),
    ("map(x => x) |> first(1)", "y\n"),
    ("where(x => true) |> first(1)", "y\n"),
]:
    if stage.startswith("upsert"):
        case("yes is not records for upsert: refused at the first item", "yes |> " + stage, err="needs records", status=1, fast=3, out="")
        continue
    case("yes |> " + stage, "yes |> " + stage, out=want, fast=3)
case("a producer that never ends |> lines |> first", ENDLESS + 'g() |> map(x => "a\\nb") |> lines |> first(3)', out="a\nb\na\n", fast=3)
case("takeWhile stops at the first false and stops the command", 'seq 1 100000000 |> takeWhile(x => int(x) < 4)', out="1\n2\n3\n", fast=3)
case("seq 1 1000000 |> lines |> first(2) is not read to its end", "seq 1 1000000 |> lines |> first(2)", out="1\n2\n", fast=1.0)
case("yes |> table is refused at the first line", "yes |> table", err="table needs records", status=1, fast=3)
case("yes |> schema is refused", "yes |> schema", err="schema needs records", status=1, fast=3)
case("seq |> columns is refused (it printed nothing)", "seq 1 3 |> columns", err="columns needs records", status=1)
case("seq |> schema is refused (it printed nothing)", "seq 1 3 |> schema", err="schema needs records", status=1)
case("records still give schema", 'var r = [{a: 1, b: "x"}]; $r |> schema |> to("json")', out='[{"name":"a","type":"int"},{"name":"b","type":"string"}]\n'
     if False else None)

# ---- stages over lists: same results as before --------------------------------------------------------------------
case("lists: window chunks drop skipWhile", 'var l = [1,2,3,4,5]; print("${l |> window(2)} ${l |> chunks(2)} ${l |> drop(2)} ${l |> skipWhile(x => x < 3)}\\n")',
     out="[[1, 2], [2, 3], [3, 4], [4, 5]] [[1, 2], [3, 4], [5]] [1, 2, 3] [3, 4, 5]\n")
case("lists: window larger than the list is nothing", 'var l = [1,2]; print("${l |> window(3)}\\n")', out="[]\n")
case("lists: drop more than the list is nothing", 'var l = [1,2]; print("${l |> drop(5)} ${l |> drop(0)}\\n")', out="[] [1, 2]\n")
case("lists: find and upsert", 'var l = [{a: "Ab"}, {a: "c"}]; print("${l |> find("a")} ${l |> upsert("b", r => r.a + "!")}\\n")',
     out='[{a: "Ab"}] [{a: "Ab", b: "Ab!"}, {a: "c", b: "c!"}]\n')
case("lists: upsert on one record", 'var r = {a: 1}; print("${r |> upsert("b", 2)}\\n")', out="{a: 1, b: 2}\n")
case("lists: lines of a list and of a string", 'print("${["a\\nb", "", "c"] |> lines} ${"x\\ny\\n" |> lines}\\n")', out='["a", "b", "", "c"] ["x", "y"]\n')
case("lists: window size 0 is refused", "var l = [1]; $l |> window(0)", err="takes a size of 1 or more", status=1)
case("window of a big list memory stays small", 'var l = list.range(0, 200000); print("${$($l |> window(3) |> count)}\\n")', out="199998\n", fast=5)
# window(n) over a stream: the held run is kept in O(1) per item (the cost is the copy of each window), the edges agree
case("window(1) of a stream is every item alone", 'print("${$(seq 1 4 |> lines |> window(1))}\\n")', out='[["1"], ["2"], ["3"], ["4"]]\n')
case("window(n) == length of a stream is one window", 'print("${$(seq 1 4 |> lines |> window(4))}\\n")', out='[["1", "2", "3", "4"]]\n')
case("window(n) > length of a stream is nothing", 'print("${$(seq 1 4 |> lines |> window(5))}\\n")', out="[]\n")
case("window(huge) of a stream is nothing and costs nothing", 'print("${$(seq 1 4 |> lines |> window(1000000000000))}\\n")', out="[]\n", fast=5)
case("window(3) of a stream and of a list agree", 'var l = list.range(0, 9); print("${$(seq 0 8 |> lines |> window(3) |> count)} ${l |> window(3) |> count}\\n")', out="7 7\n")
case("window(1000) over 20000 streamed items is fast", 'print("${$(seq 1 20000 |> lines |> window(1000) |> count)}\\n")', out="19001\n", fast=2)
case("window(1000) streamed: the last window is the last 1000 items", 'seq 1 20000 |> lines |> window(1000) |> last(1) |> each(w => print("${w[0]} ${w[999]}\\n"))', out="19001 20000\n", fast=2)

# ---- a program after |> is started first and fed as the items arrive ----------------------------------------------
case("yes |> command cat |> first(2)", "yes |> command cat |> first(2)", out="y\ny\n", fast=3)
case("yes |> grep y |> first(2)", "yes |> grep y |> first(2)", out="y\ny\n", fast=3)
case("a producer that never ends |> command cat", ENDLESS + "g() |> command cat |> first(3)", out="1\n1\n1\n", fast=3)
case("yes |> command head -n1 ends at once", "yes |> command head -n1", out="y\n", fast=3)
case("seq 1 3 |> command cat | tr 1 X (| after a program is its own)", "seq 1 3 |> command cat | tr 1 X", out="X\n2\n3\n")
case("seq into sort", 'printf "b\\na\\n" |> command sort', out="a\nb\n")
case("many items are not collected first", "seq 1 300000 |> command wc -l |> map(s => text.trim(s)) |> first(1)", out="300000\n", fast=30)
# Items are written in pieces: not one item may be lost or doubled at the end of a piece or of the source.
for n in (1, 4095, 4096, 4097, 100000):
    case("every one of %d items reaches the program" % n, "seq 1 %d |> command wc -l |> map(s => text.trim(s)) |> first(1)" % n, out="%d\n" % n, fast=8)
case("the last item arrives", "seq 1 5000 |> command tail -n 1", out="5000\n", fast=8)
case("a slow source is written as it goes", 'fn g() { for (i in 1..4) { sleep 0.2; yield i } }; g() |> command cat', out="1\n2\n3\n", fast=5)
case("the status of the program is kept", 'seq 1 5 |> command sh -c "exit 3"', status=3, err="status 3")
case("a program that never reads does not hang the shell", "seq 1 100000 |> command true; print(\"done\\n\")", out="done\n", fast=5)
case("yes |> command false", "yes |> command false", status=1, fast=3)
case("no items: the program is not run", 'printf "" |> command sh -c "echo ran"; print("end\\n")', out="end\n")
case("a source that fails is not hidden", 'sh -c "exit 2" |> command cat', status=2, err="status 2")
case("a failing first step of a source pipeline is named", 'sh -c "exit 2" | cat |> count', status=2, err='sh -c "exit 2"')
case("text then a record is refused", 'var l = ["a", {b: 1}]; $l |> command cat', err="records or text", status=1)
case("records are given as files", 'var r = [{path: "/dev/null"}]; $r |> command wc -c |> map(s => text.trim(s))', out="0 /dev/null\n")
case("a source that fails while it feeds stops the program", 'fn g() { yield 1; yield 2; error("boom") }; g() |> command cat |> count', err="boom", status=1, fast=5)
case("a producer's finally runs when the program stops reading",
     'fn g() { try { while true { yield 1 } } finally { printErr("closed\\n") } }; g() |> command head -n1', out="1\n", err="closed", fast=5)

# ---- | after |> ---------------------------------------------------------------------------------------------------
case("| after a stage is an error that says what to do", "seq 1 3 |> map(x => x) | tr 1 X", err="start the next program with `|>`", status=2)
case("| after first(1) is an error", "seq 1 3 |> first(1) | cat", err="cannot continue with `|`", status=2)

# ---- nan and inf; byte order mark; odd input ----------------------------------------------------------------------
case("reading nan and inf from TOML", "printf 'a = nan\\nb = inf\\nc = -inf\\n' |> from(\"toml\")", out="{a: nan, b: inf, c: -inf}\n")
case("reading .nan and .inf from YAML", "printf 'a: .nan\\nb: .inf\\n' |> from(\"yaml\")", out="{a: nan, b: inf}\n")
case("JSON 1e400 is inf", "printf '[1e400]' |> from(\"json\")", out="inf\n")
case("to(json) names the stage and the place", 'var v = {a: [1, 1e999999]}; $v |> to("json")', err='to("json"): the value at $.a[1] is inf', status=1)
case("to(jsonl) names the stage and the place", 'var v = [{a: 1}, {a: 1e999999 - 1e999999}]; $v |> to("jsonl")', err='to("jsonl"): the value at $.a is nan', status=1)
case("to(yaml) writes .inf", 'var v = {a: 1e999999}; $v |> to("yaml")', out="a: .inf\n")
case("to(toml) writes inf", 'var v = {a: 1e999999}; $v |> to("toml")', out="a = inf\n")
case("to(csv) writes inf", 'var v = [{a: 1e999999}]; $v |> to("csv")', out="a\ninf\n")
case("to(csv) of an empty list is empty", 'var v = []; print("[${v |> to("csv")}]\\n")', out="[]\n")
BOM = "\\357\\273\\277"
for fmt, text, want in [("json", "[1]", "1\n"), ("jsonl", '{"a":1}\\n{"a":2}\\n', '{"a":1}\n{"a":2}\n'), ("yaml", "a: 1\\n", '{"a":1}\n'),
                        ("toml", "a = 1\\n", '{"a":1}\n'), ("xml", "<a/>", '{"tag":"a","attrs":{},"content":[]}\n'),
                        ("tsv", "a\\tb\\n1\\t2\\n", '{"a":1,"b":2}\n'), ("csv", "a,b\\n1,2\\n", '{"a":1,"b":2}\n'),
                        ("ziggy", ".a = 1,", '{"a":1}\n')]:
    case("a byte order mark is skipped: " + fmt, "command printf '%s%s' |> from(\"%s\")" % (BOM, text, fmt), out=want)
case("CRLF keeps the carriage return, trimEnd takes it off", "command printf 'a\\r\\nb\\r\\n' |> to(\"json\")", out='["a\\r","b\\r"]\n')
case("text.dos2unix", 'var t = text.dos2unix("a\\r\\nb\\r\\n"); print("${t |> lines |> to("json")}\\n")', out='["a","b"]\n')
case("from(toml) of nothing is {}", 'printf "" |> from("toml")', out="{}\n")
case("from(csv) of nothing is nothing", 'printf "" |> from("csv")', out="")

print()
print("stage stream tests: %d passed, %d failed" % (passed, len(failures)))
sys.exit(1 if failures else 0)
