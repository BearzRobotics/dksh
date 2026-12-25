#!/usr/bin/env python3
"""A history file that cannot be written: dksh says so once per session, keeps
working, and says nothing when DKSH_HISTORY_WARNING=off."""
import os, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ptylib import Session
root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
failures = []
def check(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  {detail!r}"))
    if not cond: failures.append(name)

def session(extra=None, broken=True):
    home = os.path.realpath(tempfile.mkdtemp())
    if broken:   # the history "file" is a folder: it can never be opened for writing
        os.makedirs(home + "/s/dksh/history")
    env = {"HOME": home, "DKSH_SYSCONFDIR": home + "/no-system-config", "XDG_CONFIG_HOME": home + "/c", "XDG_STATE_HOME": home + "/s",
           "XDG_DATA_HOME": home + "/d", "XDG_DATA_DIRS": home + "/nodata", "NO_COLOR": "", "TERM": "xterm"}
    env.update(extra or {})
    s = Session([DKSH], cwd=home, env=env)
    s.read(0.6); s.clear()
    return s, home
def run(s, keys, wait=0.8):
    s.clear(); s.send(keys); s.read(wait); return s.text()

s, home = session()
out = run(s, "echo one\r")
check("first command: warning shown", "cannot write the history" in out and "DKSH_HISTORY_WARNING" in out, out)
check("the command still ran", "one" in out.replace("echo one", ""), out)
out = run(s, "echo two\r")
check("second command: shell works", "two" in out, out)
check("second command: warning not repeated", "cannot write the history" not in out, out)
s.close()

s, home = session({"DKSH_HISTORY_WARNING": "off"})
out = run(s, "echo one\r")
check("DKSH_HISTORY_WARNING=off silences it", "cannot write the history" not in out and "one" in out, out)
s.close()

s, home = session(broken=False)
out = run(s, "echo one\r")
check("a writable history gives no warning", "cannot write the history" not in out, out)
check("and the command is recorded", "echo one" in open(home + "/s/dksh/history").read())
s.close()
sys.exit(1 if failures else 0)
