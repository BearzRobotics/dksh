#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Run the example of every `help` entry and compare what it prints.

Usage: help_examples.py /path/to/dksh

Each example runs from its own file in a new, empty directory, with an empty
standard input and a minimal environment whose HOME is that directory.
"""
import json
import os
import subprocess
import sys
import tempfile

dksh = os.path.abspath(sys.argv[1])
listing = subprocess.run([dksh, "-c", "help --json"], capture_output=True, text=True, check=True)
entries = [json.loads(line) for line in listing.stdout.splitlines()]
failed = ran = 0
for e in entries:
    if not e["example"]:
        continue
    ran += 1
    with tempfile.TemporaryDirectory() as tmp:
        tmp = os.path.realpath(tmp)
        script = os.path.join(tmp, "example.dksh")
        with open(script, "w") as f:
            f.write(e["example"] + "\n")
        env = {"PATH": "/usr/bin:/bin", "HOME": tmp, "XDG_STATE_HOME": tmp, "LC_ALL": "C.UTF-8"}
        try:
            r = subprocess.run([dksh, "example.dksh"], cwd=tmp, env=env, capture_output=True,
                               text=True, stdin=subprocess.DEVNULL, timeout=20)
        except subprocess.TimeoutExpired:
            print(f"FAIL {e['kind']} {e['name']}: timed out")
            failed += 1
            continue
        wrong = r.returncode != 0 or (e["output"] is not None and r.stdout != e["output"])
        if wrong:
            failed += 1
            print(f"FAIL {e['kind']} {e['name']}: status {r.returncode}")
            print(f"  expected {e['output']!r}\n  got      {r.stdout!r}\n  stderr   {r.stderr[:400]!r}")
print(f"help examples: {ran - failed} passed, {failed} failed")
sys.exit(1 if failed or not ran else 0)
