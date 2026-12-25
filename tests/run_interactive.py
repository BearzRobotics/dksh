#!/usr/bin/env python3
"""Run the interactive suites (tests/interactive/*.py): the ones that need a pseudo-terminal.

usage: tests/run_interactive.py [path/to/dksh] [NAME ...]

A suite for one system says so in its first lines, and why:

    # only: linux -- a seccomp filter makes the system refuse setpgid

Several systems are separated by spaces or commas (`# only: freebsd netbsd -- ...`). The names are the lower case
`uname -s`: linux, freebsd, netbsd, openbsd, darwin. On any other system the suite is not run, and this
runner says so by name and reason, so a skip is always on the screen. A marker without a reason is an error.
The golden tests have the same convention in a NAME.only file (tests/run_spec.sh).

Exit status: 0 when every suite that ran passed."""
import os, platform, re, subprocess, sys, time
import resource
# One line per suite as it ends, even when the output goes to a file or a pipe: a run takes minutes.
sys.stdout.reconfigure(line_buffering=True)
resource.setrlimit(resource.RLIMIT_CORE, (0, 0))  # SIGQUIT tests must not leave core files (258 MB on OpenBSD)

here = os.path.dirname(os.path.abspath(__file__))
root = os.path.dirname(here)
args = sys.argv[1:]
dksh = os.path.abspath(args.pop(0)) if args and (os.path.sep in args[0] or args[0].endswith("dksh")) else os.path.join(root, "zig-out/usr/bin/dksh")
wanted = set(args)
system = platform.system().lower()
HELPERS = {"ptylib", "vterm"}  # libraries of the suites, not suites

def marker(path):
    """(systems, reason) from `# only: ... -- reason` in the first lines, or None."""
    with open(path) as f:
        for _, line in zip(range(25), f):
            m = re.match(r"\s*#\s*only:\s*(.*)$", line)
            if not m:
                continue
            body = m.group(1)
            if "--" not in body or not body.split("--", 1)[1].strip():
                return ([], "")
            names, reason = body.split("--", 1)
            return (re.split(r"[\s,]+", names.strip()), reason.strip())
    return None

passed = failed = skipped = 0
started = time.time()
for name in sorted(os.listdir(os.path.join(here, "interactive"))):
    if not name.endswith(".py"):
        continue
    suite = name[:-3]
    if suite in HELPERS or (wanted and suite not in wanted):
        continue
    path = os.path.join(here, "interactive", name)
    only = marker(path)
    if only is not None:
        systems, reason = only
        if not systems or not reason:
            print(f"FAIL {suite}: its `# only:` marker needs systems and a reason (`# only: linux -- why`)")
            failed += 1
            continue
        if system not in systems:
            print(f"skip {suite}: only {' '.join(systems)} ({reason})")
            skipped += 1
            continue
    t0 = time.time()
    try:
        # A suite that stops is made to say where (faulthandler writes every thread's stack after 540 s), before the 600 s end.
        boot = "import faulthandler, runpy, sys; faulthandler.dump_traceback_later(540, exit=True); sys.argv = [sys.argv[1], sys.argv[2]]; runpy.run_path(sys.argv[0], run_name='__main__')"
        run = subprocess.run([sys.executable, "-c", boot, path, dksh], capture_output=True, text=True, timeout=600)
        code, out = run.returncode, run.stdout + run.stderr
    except subprocess.TimeoutExpired as e:
        code, out = 1, "timed out after 600 seconds\n" + ((e.stdout or b"").decode(errors="replace") if isinstance(e.stdout, bytes) else (e.stdout or ""))
    checks = sum(1 for l in out.splitlines() if l.startswith("ok "))
    for l in out.splitlines():  # some suites only print a total: "283 passed, 0 failed"
        m = re.match(r"(\d+) passed", l)
        if m:
            checks = max(checks, int(m.group(1)))
    bad = [l for l in out.splitlines() if l.startswith("FAIL ")]
    # A suite that prints its own "skip:" (a machine it cannot run on) is reported as skipped, not as passed.
    own_skip = next((l for l in out.splitlines() if l.startswith("skip")), None)
    if code == 0 and not bad:
        if own_skip and checks == 0:
            print(f"skip {suite}: {own_skip.split(':', 1)[-1].strip()}")
            skipped += 1
        else:
            print(f"ok   {suite} ({checks} checks, {time.time() - t0:.0f}s)")
            passed += 1
    else:
        print(f"FAIL {suite} ({len(bad)} failed)")
        # The FAIL lines with the detail each prints under it (indented), so a failure on a machine far away can be read.
        lines = out.splitlines()
        shown = 0
        for k, l in enumerate(lines):
            if l.startswith("FAIL ") and shown < 40:
                shown += 1
                print("     " + re.sub(r" {4,}", " ~ ", l)[:700])
                for d in lines[k + 1:k + 7]:
                    if not d.startswith("    "):
                        break
                    print("       " + d.strip()[:300])
        if not bad:
            print(f"     exit status {code}")
            print("     " + re.sub(r" {4,}", " ~ ", lines[0])[:700] if lines else "")
            for l in lines[-30:]:
                print("     " + re.sub(r" {4,}", " ~ ", l)[:700])
        failed += 1
print(f"interactive suites: {passed} passed, {failed} failed, {skipped} skipped on {system} ({time.time() - started:.0f}s)")
sys.exit(1 if failed else 0)
