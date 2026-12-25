#!/usr/bin/env python3
"""A history file past 16 MiB is cut to its last 8 MiB at the start (from a whole line), and the newest commands stay."""
import os, sys, tempfile, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ptylib import Session
root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
failures = []
def check(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  {detail!r}"))
    if not cond: failures.append(name)
home = os.path.realpath(tempfile.mkdtemp())
os.makedirs(home + "/s/dksh")
hist = home + "/s/dksh/history"
with open(hist, "w") as f:
    for i in range(450000): f.write("echo line %d padding padding padding padding\n" % i)
before = os.path.getsize(hist)
env = {"HOME": home, "XDG_CONFIG_HOME": home + "/c", "XDG_STATE_HOME": home + "/s", "XDG_DATA_HOME": home + "/d",
       "XDG_DATA_DIRS": home + "/nodata", "NO_COLOR": "", "TERM": "xterm", "PS1": "PS> "}
t0 = time.time()
s = Session([DKSH], cwd=home, env=env)
s.expect("PS> ", 60)   # reading and cutting 20 MB takes a while on a slow runner
s.clear(); s.send("\x1b[A")
end = time.time() + 20
while b"echo line 449999 " not in s.buf and time.time() < end:
    s.read(0.2)
shown = s.text()
s.close()
after = os.path.getsize(hist)
check("the file was over the cap", before > 16 << 20, before)
check("it is cut to about half the cap", 7 << 20 < after < 9 << 20, after)
check("the newest command is the one Up gives", "echo line 449999 " in shown, shown[-200:])
text = open(hist).read()
check("the cut is at the start of a line", text.startswith("echo line "), text[:40])
print("\n%d failed" % len(failures)); sys.exit(1 if failures else 0)
