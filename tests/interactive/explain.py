#!/usr/bin/env python3
"""dksh --explain CODE is colored on a terminal, plain with --no-color,
NO_COLOR, TERM=dumb and when it goes to a pipe."""
import os, subprocess, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ptylib import Session
root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
failures = []
def check(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  {detail!r}"))
    if not cond: failures.append(name)

def explain(args, extra=None, term="xterm-256color"):
    home = os.path.realpath(tempfile.mkdtemp())
    env = {"HOME": home, "XDG_CONFIG_HOME": home + "/c", "XDG_STATE_HOME": home + "/s", "TERM": term,
           "PATH": "/usr/bin:/bin", "NO_COLOR": ""}
    env.update(extra or {})
    s = Session([DKSH, "--explain"] + args, cwd=home, env=env)
    s.read(1.5)
    out = s.buf.decode(errors="replace").replace("\r", "")
    s.close()
    return out

on = explain(["E0001"])
check("on a terminal the example is colored", "\x1b[" in on and "E0001" in on and "This fails:" in on, on)
check("code in the cause is colored too (a command word)", "\x1b[3" in on or "\x1b[9" in on, on)
off = explain(["E0001", "--no-color"])
check("--no-color after the code: plain", "\x1b" not in off and "This works:" in off, off)
off = explain(["--no-color", "E0001"])
check("--no-color before the code: plain", "\x1b" not in off and "This works:" in off, off)
off = explain(["E0001"], {"NO_COLOR": "1"})
check("NO_COLOR: plain", "\x1b" not in off and "This works:" in off, off)
off = explain(["E0001"], {"NO_COLOR": ""})
check("an empty NO_COLOR does not turn color off", "\x1b[" in off, off)
off = explain(["E0001"], term="dumb")
check("TERM=dumb: plain", "\x1b" not in off and "This works:" in off, off)
p = subprocess.run([DKSH, "--explain", "E0001"], capture_output=True, text=True)
check("a pipe: plain", "\x1b" not in p.stdout and "This fails:" in p.stdout, p.stdout)
a = explain(["E0001", "--no-color"]).strip()
check("the words are the same with and without color", a == p.stdout.strip(), (a[:80], p.stdout[:80]))
sys.exit(1 if failures else 0)
