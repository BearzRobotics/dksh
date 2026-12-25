#!/usr/bin/env python3
"""trap("INT", fn) takes Ctrl-C (docs/shell.md, "Job control and signals"): also when the line is one program, which
ends with the signal and leaves no later statement to run the handler. It ran only inside a loop before."""
import os, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ptylib import Session
root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/bin/dksh")
failures = []
def check(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  {detail!r}"))
    if not cond: failures.append(name)

def session():
    home = os.path.realpath(tempfile.mkdtemp())
    env = {"HOME": home, "XDG_CONFIG_HOME": home + "/c", "XDG_STATE_HOME": home + "/s", "XDG_DATA_HOME": home + "/d",
           "XDG_DATA_DIRS": home + "/nodata", "NO_COLOR": "", "TERM": "xterm", "PS1": "PS> "}
    s = Session([DKSH], cwd=home, env=env)
    s.read(0.6); s.clear()
    return s
def ctrl_c_during(s, line):
    s.send(line + "\r"); s.read(0.7); s.clear(); s.send("\x03"); s.read(1.5)
    return s.text().replace("\r", "")

HANDLER = 'trap("INT", fn(sig) { print("GOT" + "TRAP-" + sig + "\\n") })\r'

s = session()
s.send(HANDLER); s.read(0.8)
out = ctrl_c_during(s, "sleep 5")
check("Ctrl-C on a program runs the INT trap", "GOTTRAP-INT" in out, out)
check("once", out.count("GOTTRAP-INT") == 1, out)
check("and the prompt is back", out.rstrip().endswith("PS>"), out)
s.clear(); s.send("echo still-here\r"); s.read(1.0)
out = s.text().replace("\r", "")
check("the trap does not run again later", "GOTTRAP" not in out and "\nstill-here\n" in out, out)
out = ctrl_c_during(s, "for (i in 0..50) { sleep 0.1 }")
check("in a loop it still runs, once", out.count("GOTTRAP-INT") == 1, out)
s.close()

s = session()
out = ctrl_c_during(s, "sleep 5")
check("without a trap Ctrl-C just ends the program", "GOTTRAP" not in out and out.rstrip().endswith("PS>"), out)
s.send("print(status(), \"\\n\")\r"); s.read(1.0)
check("with status 130", "\n130 \n" in s.text().replace("\r", ""), s.text())
s.close()

print("\n%d failed" % len(failures)); sys.exit(1 if failures else 0)
