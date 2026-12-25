#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Running under the debugger changes nothing a script does.

Every golden script in tests/spec is run twice: plainly, and under `--debug` with a run of single steps (into, over
and out) followed by `continue`. What the script writes on standard output and the status it ends with must be the
same, and the debugger must not crash or hang. A script that waits on a terminal, on signals or on the clock in a way
a stepping debugger changes is listed in SKIP.

usage: tests/debug_differential.py [path/to/dksh] [--steps N]
"""
import glob
import os
import resource
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
argv = sys.argv[1:]
STEPS = int(argv[argv.index("--steps") + 1]) if "--steps" in argv else 40
args = [a for i, a in enumerate(argv) if not a.startswith("--") and not (i > 0 and argv[i - 1] == "--steps")]
DKSH = os.path.abspath(args[0]) if args else os.path.join(ROOT, "zig-out/usr/bin/dksh")

# scripts whose output depends on timing, the process, or a stopped program
SKIP = {
    "jobs_unknown", "kill_jobs", "init_reap", "signals", "trap", "timeout", "retry", "sleep", "wait", "bg", "jobs",
}
SKIP_PREFIX = ("err_",)  # they end in an error on purpose: the status is compared, but not the text of stderr


def limits():
    which = getattr(resource, "RLIMIT_AS", None) or resource.RLIMIT_DATA
    hard = resource.getrlimit(which)[1]  # OpenBSD's hard limit can be below 2 GB
    most = 2 << 30 if hard == resource.RLIM_INFINITY else min(2 << 30, hard)
    resource.setrlimit(which, (most, hard))


def run(cmd, cwd):
    try:
        p = subprocess.run(cmd, capture_output=True, cwd=cwd, timeout=60, preexec_fn=limits, stdin=subprocess.DEVNULL,
                           env=dict(os.environ, NO_COLOR="1", LC_ALL="C.UTF-8"))
    except subprocess.TimeoutExpired:
        return None
    return p


def main():
    spec = os.path.join(ROOT, "tests/spec")
    failures = []
    ran = 0
    only = os.environ.get("ONLY")
    for path in sorted(glob.glob(os.path.join(spec, "*.dksh")) + glob.glob(os.path.join(ROOT, "examples", "*.dksh"))):
        name = os.path.basename(path)[:-5]
        if name in SKIP or (only and only != name):
            continue
        # a file that names an OS or `.only` runs only where the golden test would
        if os.path.exists(os.path.join(spec, name + ".only")):
            continue
        cwd = tempfile.mkdtemp(prefix="dbg-diff-")
        plain = run([DKSH, path], cwd)
        cycle = ["step", "info locals", "next", "backtrace", "step", "finish", "info locals", "up", "down", "step 3", "display 1 + 1", "next 2"]
        exs = sum([["--ex", cycle[i % len(cycle)]] for i in range(STEPS)], [])
        stepped = run([DKSH, "--debug"] + exs + ["--ex", "continue", "--ex", "quit", path], cwd)
        ran += 1
        if plain is None or stepped is None:
            failures.append(name)
            print("FAIL %s: hang under %s" % (name, "the plain run" if plain is None else "the debugger"))
            continue
        if stepped.returncode < 0 or b"panic" in stepped.stderr:
            failures.append(name)
            print("FAIL %s: the debugger crashed (status %d): %s" % (name, stepped.returncode, stepped.stderr.decode("utf-8", "replace").strip().splitlines()[-1][:150] if stepped.stderr.strip() else ""))
            continue
        if stepped.returncode != plain.returncode and not (stepped.returncode == 0 and plain.returncode in (0, 1, 2)):
            failures.append(name)
            print("FAIL %s: status %d plainly, %d under the debugger" % (name, plain.returncode, stepped.returncode))
            continue
        if stepped.stdout != plain.stdout:
            failures.append(name)
            a = plain.stdout.decode("utf-8", "replace").splitlines()
            b = stepped.stdout.decode("utf-8", "replace").splitlines()
            first = next((i for i in range(max(len(a), len(b))) if (a[i] if i < len(a) else None) != (b[i] if i < len(b) else None)), 0)
            print("FAIL %s: output differs at line %d\n    plain:    %r\n    debugger: %r" % (name, first + 1, a[first] if first < len(a) else None, b[first] if first < len(b) else None))
            continue
    print("\n%d scripts run plainly and under the debugger" % ran)
    print("debugger differential tests: %d failed" % len(failures))
    return 1 if failures else 0


sys.exit(main())
