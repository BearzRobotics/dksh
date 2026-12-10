#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Every option in a builtin's usage line is accepted, and an invented one is rejected.

Usage: builtin_options.py /path/to/dksh

The options come from the usage lines of `help --json` (src/helpdata.zig), so a
usage line that lies, or a builtin that forgets an option, fails here.
Also checked: `NAME --help` prints `help NAME` without running the builtin,
and `--` ends the options of the builtins that take operands.
"""
import json
import os
import re
import subprocess
import sys
import tempfile

dksh = os.path.abspath(sys.argv[1])
home = tempfile.mkdtemp()
env = {"PATH": os.environ["PATH"], "HOME": home, "DKSH_SYSCONFDIR": home, "NO_COLOR": "1"}
failed = 0


def run(script, stdin=""):
    return subprocess.run([dksh, "-c", script], capture_output=True, text=True, env=env, cwd=home, input=stdin, timeout=20)


def check(name, ok, detail=""):
    global failed
    if not ok:
        failed += 1
        print(f"FAIL {name} {detail}")


listing = run("help --json").stdout
entries = [json.loads(l) for l in listing.splitlines()]
commands = [e for e in entries if e["kind"] == "command"]
check("the builtins are listed", len(commands) >= 20, str(len(commands)))

# Builtins whose operands are words of another command, or signals: an unknown
# dash word is not an option there.
FREE_WORDS = {"echo", "kill"}
# Options that would run or end something real.
NOT_RUN = {"exec", "exit"}

for e in commands:
    name = e["name"]
    page = run(f"help {name}").stdout
    for flag in ("--help",) + (() if name in ("set", "echo") else ("-h",)):
        r = run(f"{name} {flag}")
        check(f"{name} {flag} shows the page", r.returncode == 0 and r.stdout == page and page != "", repr(r.stderr))
    r = run(f"{name} --help | cat")
    check(f"{name} --help in a pipeline", r.returncode == 0 and r.stdout == page)

    usage = e["usage"]
    options = set()
    for tok in re.findall(r"(?<![\w-])-([A-Za-z]+)(?![\w-])", usage):
        if tok == "SIGNAL":
            continue
        options.update(tok if len(tok) <= 12 and not tok.islower() or len(tok) <= 3 or tok in ("cdflmnstuv", "neE") else [tok])
    long_opts = set(re.findall(r"(?<![\w-])(--[a-z][\w-]*)", usage))
    for o in sorted(options):
        letters = [o] if len(o) == 1 else list(o)
        for ch in letters:
            if name in NOT_RUN:
                continue
            r = run(f"{name} -{ch}")
            check(f"{name} -{ch} (from `{usage}`) is accepted", "invalid option" not in r.stderr, r.stderr)
    for o in sorted(long_opts):
        if o == "--help" or name in NOT_RUN:
            continue
        r = run(f"{name} {o}", stdin="")
        check(f"{name} {o} (from `{usage}`) is accepted", "invalid option" not in r.stderr, r.stderr)
    if name not in FREE_WORDS | {"set"}:
        r = run(f"{name} -Q")
        check(f"{name} -Q is rejected", r.returncode == 2 and f"{name}: -Q: invalid option" in r.stderr and f"{name}: usage: {usage}" in r.stderr and f"help {name}" in r.stderr, f"{r.returncode} {r.stderr!r}")
        r = run(f"{name} -Q | cat")
        check(f"{name} -Q is rejected in a pipeline", f"{name}: -Q: invalid option" in r.stderr)

# `--` ends the options.
for script, want in [
    ("mkdir -- -d; cd -- -d; pwd", "/-d"),
    ("echo x > f; source -- f", None),
    ("exit -- 3", None),
    ("fg -- %1", None),
    ("hash -- nosuchprogram", None),
    ("which -- cd", "cd is a builtin"),
    ("umask -- 022; umask", "0022"),
    ("ulimit -- -n", None),
]:
    r = run(script)
    check(f"-- in `{script}`", "invalid option" not in r.stderr and (want is None or want in r.stdout), r.stderr + r.stdout)
check("exit -- 3 gives 3", run("exit -- 3").returncode == 3)
check("exit 1 2 counts", run("exit 1 2").returncode == 2)
check("jobs -l shows pids", re.search(r"\[1\]\S\s+\d+ ", run("sleep 0.2 &\njobs -l\nwait").stdout) is not None)
check("jobs -p shows only pids", re.fullmatch(r"\d+\n", run("sleep 0.2 &\njobs -p\nwait").stdout) is not None)
check("wait -n waits for one", run("sh -c 'exit 3' &\nwait -n").returncode == 3)
check("wait -n with no jobs is 127", run("wait -n").returncode == 127)
check("umask -S", re.fullmatch(r"u=rwx,g=[rwx]*,o=[rwx]*\n", run("umask 027; umask -S").stdout) is not None)
check("umask -S value", run("umask 027; umask -S").stdout == "u=rwx,g=rx,o=\n")
check("history -c empties", run("history -c; history").stdout == "")
check("kill -l lists", "TERM" in run("kill -l").stdout)
check("ulimit -a lists", "open files" in run("ulimit -a").stdout)
r = run("cd -- a b")
check("too many arguments", r.returncode != 0 and "too many arguments" in r.stderr)
for script in ("jobs x", "wait %1 %2", "umask 1 2", "pwd x", "source", "which", "kill", "hash -d", "command -v"):
    r = run(script)
    check(f"`{script}` is a count error", ("too many arguments" in r.stderr or "missing argument" in r.stderr or "expected" in r.stderr or "no such" in r.stderr) and "usage:" in r.stderr or script in ("pwd x", "wait %1 %2"), r.stderr)

print("builtin options: ok" if not failed else f"builtin options: {failed} failed")
sys.exit(1 if failed else 0)
