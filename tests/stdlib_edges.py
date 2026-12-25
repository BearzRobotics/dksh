#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Every built-in function, called with the arguments that break things.

For each function in src/builtins.zig the arguments are taken from a pool of awkward values (null, zero,
negative, the largest int, a float, the empty string, text with non-ASCII characters, bytes that are not
UTF-8, an empty and a full list, a map, a function) and the function is called in a `try` with every value
in every place, up to three places. A call may succeed or raise an error; what it must not do is crash
the interpreter (a panic, a signal), hang, use more than a gigabyte of memory, or write a message that is not
text. A function that is not safe to call this way (it ends the shell, waits for input, draws on the terminal)
is listed in SKIP with the reason.

An error message that does not name the function it came from is counted and listed with --names;
that is a quality measure, not a failure, unless it has grown since the list in tests/stdlib_edges.names.

usage: tests/stdlib_edges.py [path/to/dksh] [--names] [--only NAME] [--bless-names]
"""
import itertools
import os
import re
import resource
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
argv = sys.argv[1:]
ONLY = argv[argv.index("--only") + 1] if "--only" in argv else None
args = [a for i, a in enumerate(argv) if not a.startswith("--") and not (i > 0 and argv[i - 1] == "--only")]
DKSH = os.path.abspath(args[0]) if args else os.path.join(ROOT, "zig-out/usr/bin/dksh")
SHOW_NAMES = "--names" in sys.argv
BLESS = "--bless-names" in sys.argv
NAMES_FILE = os.path.join(ROOT, "tests/stdlib_edges.names")

# name or group prefix -> why it is not called
SKIP = {
    "exit": "ends the shell", "kill": "signals processes", "sleep": "waits", "readStdin": "reads input",
    "input": "reads input", "trap": "changes signal handling", "debug.breakpoint": "stops in the debugger",
    "debug.gcStress": "slow by design", "debug.noLeak": "runs a function many times",
    "flow.": "waits and retries", "term.": "needs a terminal", "ui.": "needs a terminal",
    "gfx.": "needs a terminal", "ffi.": "loads libraries", "testing.": "needs the test runner",
    "cli.": "may end the shell", "sys.which": None, "sys.services": None,
}
SKIP = {k: v for k, v in SKIP.items() if v}

POOL = [
    "null", "0", "-1", "9223372036854775807", "1.5", '""', '"abc"', '"é日本😀"',
    "bytes.fromInts([255, 254])", "-9223372036854775808", '"a\\u{0}b"', 'text.repeat("x", 100000)',
    "[[[[1]]]]", '"/"', "1e300", "-0.0", "[]", "[1, 2, 3]", "{}", "{a: 1}", "true", "((x) => x)",
]
DEFAULTS = ['"abc"', "1", "[1, 2]"]


def functions():
    src = open(os.path.join(ROOT, "src/builtins.zig")).read()
    out = {}
    for m in re.finditer(r'native\("([\w.]+)",\s*(\d+),\s*(\d+),', src):
        out[m.group(1)] = (int(m.group(2)), min(int(m.group(3)), 3))
    return out


def skipped(name):
    for k, why in SKIP.items():
        if name == k or (k.endswith(".") and name.startswith(k)):
            return why
    return None


# As root, a call that names "/" would really move or copy into it, or change its mode, owner or times
# (file.chmod("/", 0) made the whole system unreadable to everyone else); those are left out then.
ROOT_UNSAFE = {"file.copy", "file.move", "file.remove", "file.mkdir", "file.chmod", "file.chown", "file.touch"}
# Calls that list a whole tree: with "/" the answer is every path on the machine, and takes as long as that is big.
BIG_TREE = {"file.walk"}


def calls(name, lo, hi):
    seen = set()
    for n in range(lo, hi + 1):
        if n == 0:
            seen.add(())
        elif n == 1:
            for a in POOL:
                seen.add((a,))
        elif n == 2:
            for a in POOL:
                for b in POOL:
                    seen.add((a, b))
        else:
            for pos in range(n):
                for v in POOL:
                    t = list(DEFAULTS[:n])
                    t[pos] = v
                    seen.add(tuple(t))
    if name in ROOT_UNSAFE and os.geteuid() == 0:
        seen = {c for c in seen if '"/"' not in c}
    # The whole file system is as big as the machine; walk_memory() below checks what a tree too big for memory does.
    if name in BIG_TREE:
        seen = {c for c in seen if '"/"' not in c}
    return sorted(seen)


def limits():
    # OpenBSD has no address-space limit: its data limit is the nearest thing.
    which = getattr(resource, "RLIMIT_AS", None) or resource.RLIMIT_DATA
    resource.setrlimit(which, (1 << 30, 1 << 30))
    os.setsid()


def run_one(name, lo, hi, cwd):
    lines = []
    cs = calls(name, lo, hi)
    for a in cs:
        lines.append("try { var r = %s(%s); print(\"ok\\n\") } catch (e) { print(\"E \", e.message, \"\\n\") }" % (name, ", ".join(a)))
    path = os.path.join(cwd, "edge.dksh")
    open(path, "w").write("\n".join(lines) + "\n")
    try:
        p = subprocess.run([DKSH, path], capture_output=True, cwd=cwd, timeout=60, preexec_fn=limits, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        return cs, None, "hang (60 s)", []
    out = p.stdout.decode("utf-8", "replace")
    err = p.stderr.decode("utf-8", "replace")
    problem = None
    if p.returncode < 0 or p.returncode >= 128 and p.returncode not in (130,):
        problem = "killed or crashed (status %d)" % p.returncode
    elif "panic" in err or "thread" in err and "panic" in out:
        problem = "panic: " + err.strip().splitlines()[0][:150]
    elif p.returncode != 0 and re.search(r"undefined variable|is now `", err):
        return cs, p, "NOT A FUNCTION", []
    elif p.returncode != 0:
        problem = "stopped early (status %d): %s" % (p.returncode, (err.strip().splitlines() or [""])[0][:150])
    answered = [l for l in out.split("\n") if l == "ok" or l.startswith("E ")]
    if problem is None and len(answered) != len(cs):
        problem = "answered %d of %d calls" % (len(answered), len(cs))
    try:
        p.stdout.decode("utf-8")
    except UnicodeDecodeError:
        if name != "error":  # error(x) raises the message the script chose
            problem = problem or "an error message that is not UTF-8 text"
    unnamed = []
    short = name.split(".")[-1].lower()
    for l in answered:
        if l.startswith("E ") and short not in l.lower() and name not in l:
            unnamed.append(l[2:])
    return cs, p, problem, unnamed


def walk_memory():
    """A tree too big for the memory left is an error the script can catch, and the script goes on."""
    script = ('try { var r = file.walk("/"); print("walked\\n") } '
              'catch (e) { print("E ", e.message, "\\n") }\nprint("after\\n")\n')
    def small():
        which = getattr(resource, "RLIMIT_AS", None) or resource.RLIMIT_DATA
        resource.setrlimit(which, (128 << 20, 128 << 20))
        os.setsid()
    try:
        p = subprocess.run([DKSH, "-c", script], capture_output=True, timeout=60, preexec_fn=small, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        return "hang (60 s) walking a tree larger than memory"
    out = p.stdout.decode("utf-8", "replace")
    if "after" not in out or p.returncode != 0:
        return "a tree larger than memory ended the script (status %d): %s" % (p.returncode, (p.stderr.decode("utf-8", "replace").strip().splitlines() or [""])[0][:120])
    # On a machine whose whole tree fits in 128 MiB the walk succeeds, which is fine too.
    if "walked" not in out and "file.walk: out of memory" not in out:
        return "unexpected answer: " + out.strip()[:120]
    return None


def heap_size():
    """Under `ulimit -v` of 1 GiB the heap holds what a quarter of it could not: the heap was 256 MiB there
    (a power of two, halved), and is now two thirds of what the limit leaves. 250 MB of live strings: an
    out-of-memory exit before, and 1 s now."""
    script = ('var keep = []\nvar chunk = text.repeat("x", 100000)\n'
              'for (i in 0..2500) { list.push(keep, chunk + str(i)) }\nprint("held " + str(len(keep)) + "\\n")\n')
    def one_gib():
        which = getattr(resource, "RLIMIT_AS", None) or resource.RLIMIT_DATA
        resource.setrlimit(which, (1 << 30, 1 << 30))
        os.setsid()
    try:
        p = subprocess.run([DKSH, "-c", script], capture_output=True, timeout=60, preexec_fn=one_gib, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        return "hang (60 s) holding 250 MB under a 1 GiB limit"
    out = p.stdout.decode("utf-8", "replace")
    if p.returncode != 0 or "held 2500" not in out:
        return "250 MB of live strings did not fit under a 1 GiB limit (status %d): %s" % (p.returncode, (p.stderr.decode("utf-8", "replace").strip().splitlines() or [""])[0][:100])
    return None


def main():
    fns = functions()
    failures, counts, unnamed_all = [], {}, {}
    ran = 0
    for name in sorted(fns):
        if ONLY and name != ONLY:
            continue
        if skipped(name):
            continue
        lo, hi = fns[name]
        # A directory of its own for each function: file.symlink("/", "abc") must not make a later
        # file.walk("abc") walk the machine. rmtree does not follow links.
        cwd = tempfile.mkdtemp(prefix="edges-")
        try:
            cs, p, problem, unnamed = run_one(name, lo, hi, cwd)
        finally:
            shutil.rmtree(cwd, ignore_errors=True)
        if problem == "NOT A FUNCTION":
            continue
        ran += 1
        if problem:
            failures.append((name, problem))
            print("FAIL %s: %s" % (name, problem))
        counts[name] = len(set(unnamed))
        unnamed_all[name] = sorted(set(unnamed))
    if not ONLY:
        problem = heap_size()
        if problem:
            failures.append(("gc heap", problem))
            print("FAIL gc heap: %s" % problem)
    if not ONLY or ONLY == "file.walk":
        problem = walk_memory()
        if problem:
            failures.append(("file.walk", problem))
            print("FAIL file.walk: %s" % problem)
    total_unnamed = sum(counts.values())
    print("\n%d functions called with awkward arguments, %d skipped" % (ran, sum(1 for n in fns if skipped(n))))
    # error messages that do not name their function
    known = {}
    if os.path.exists(NAMES_FILE):
        for line in open(NAMES_FILE):
            n, _, c = line.strip().partition(" ")
            if n:
                known[n] = int(c)
    if BLESS:
        with open(NAMES_FILE, "w") as f:
            for n in sorted(counts):
                if counts[n]:
                    f.write("%s %d\n" % (n, counts[n]))
        print("wrote", NAMES_FILE)
    worse = [(n, c, known.get(n, 0)) for n, c in counts.items() if c > known.get(n, 0)]
    if SHOW_NAMES:
        for n in sorted(unnamed_all):
            for m in unnamed_all[n][:6]:
                print("  %s: %s" % (n, m[:110]))
    print("%d distinct error messages do not name their function" % total_unnamed)
    for n, c, was in worse:
        if known:
            print("FAIL %s: %d messages without its name (was %d)" % (n, c, was))
            failures.append((n, "more unnamed messages"))
    print("\nstdlib edge tests: %d failed" % len(failures))
    return 1 if failures else 0


sys.exit(main())
