#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Run the example of every `help` entry and compare what it prints.

Usage: help_examples.py /path/to/dksh

Each example runs from its own file in a new, empty directory, with an empty
standard input and a minimal environment whose HOME is that directory.
"""
import json
import os
import platform
import re
import subprocess
import sys
import tempfile

dksh = os.path.abspath(sys.argv[1])
FFI = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "zig-out/usr/bin/dksh-ffi")
listing = subprocess.run([dksh, "-c", "help --json"], capture_output=True, text=True, check=True)
entries = [json.loads(line) for line in listing.stdout.splitlines()]
failed = ran = 0
LINUX = platform.system() == "Linux"
# The BSDs keep the service managers in /usr/sbin.
PATH = "/usr/bin:/bin" if LINUX else "/usr/bin:/bin:/usr/sbin:/sbin"
# Examples that name something only Linux has, with the reason. Every skip is printed.
ELSEWHERE = {} if LINUX else {
    "ffi.open": "libm.so.6 is glibc's name for the math library",
    "ffi.fn": "libm.so.6 is glibc's name for the math library",
}
if platform.system() in ("FreeBSD", "Darwin"):
    ELSEWHERE["E0119"] = "the system has a `read` program, so `read` runs it"

# The same for one example among an entry's: a word of it that only Linux has.
ELSEWHERE_WITH = [] if LINUX else [
    ("stat -c", "`stat -c` is GNU's"),
    ("cp -t", "`cp -t` is GNU's"),
    ("/usr/bin/ls", "`ls` is in /bin"),
]


def same(name, got, want):
    # The example of `echo` counts with wc, and BSD wc pads its numbers with blanks.
    if name == "echo" and not LINUX:
        got = re.sub(r"(?m)^ +", "", got)
    return got == want


# A further example of an entry is run and compared like its first.
entries += [dict(e, name=e["name"], example=m["example"], output=m["output"]) for e in entries for m in e.get("more", [])]

for e in entries:
    if not e["example"]:
        continue
    if e["name"] in ELSEWHERE:
        print(f"skip {e['name']}: {ELSEWHERE[e['name']]}")
        continue
    text = e["example"] + (e.get("output") or "")
    reason = next((why for word, why in ELSEWHERE_WITH if word in text), None)
    if reason:
        print(f"skip {e['name']}: {reason}")
        continue
    ran += 1
    if e["kind"] == "code":
        # The failing example raises exactly this code; the fixed one runs.
        for text, wanted in ((e["example"], True), (e["fix"], False)):
            with tempfile.TemporaryDirectory() as tmp:
                with open(os.path.join(tmp, "example.dksh"), "w") as f:
                    f.write(text + "\n")
                env = {"PATH": PATH, "HOME": tmp, "XDG_STATE_HOME": tmp, "LC_ALL": "C.UTF-8", "DKSH_FFI": FFI}
                r = subprocess.run([dksh, "example.dksh"], cwd=tmp, env=env, capture_output=True,
                                   text=True, stdin=subprocess.DEVNULL, timeout=20)
                codes = sorted(set(re.findall(r"^(?:error|warning)\[(E\d+)\]", r.stderr, re.M)))
                if wanted:
                    ok = codes == [e["name"]] and (r.returncode == 0) == e["warning"]
                else:
                    ok = codes == [] and r.returncode == 0
                if not ok:
                    failed += 1
                    which = "failing" if wanted else "fixed"
                    print(f"FAIL code {e['name']} ({which}): status {r.returncode} codes {codes}\n  {r.stderr[:400]!r}")
                    break
        continue
    with tempfile.TemporaryDirectory() as tmp:
        tmp = os.path.realpath(tmp)
        script = os.path.join(tmp, "example.dksh")
        with open(script, "w") as f:
            f.write(e["example"] + "\n")
        env = {"PATH": PATH, "HOME": tmp, "XDG_STATE_HOME": tmp, "LC_ALL": "C.UTF-8", "DKSH_FFI": FFI}
        try:
            r = subprocess.run([dksh, "example.dksh"], cwd=tmp, env=env, capture_output=True,
                               text=True, stdin=subprocess.DEVNULL, timeout=20)
        except subprocess.TimeoutExpired:
            print(f"FAIL {e['kind']} {e['name']}: timed out")
            failed += 1
            continue
        wrong = r.returncode != 0 or (e["output"] is not None and not same(e["name"], r.stdout, e["output"]))
        if wrong:
            failed += 1
            print(f"FAIL {e['kind']} {e['name']}: status {r.returncode}")
            print(f"  expected {e['output']!r}\n  got      {r.stdout!r}\n  stderr   {r.stderr[:400]!r}")
print(f"help examples: {ran - failed} passed, {failed} failed")
sys.exit(1 if failed or not ran else 0)
