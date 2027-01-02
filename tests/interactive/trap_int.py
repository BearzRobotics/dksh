#!/usr/bin/env python3
"""trap("INT", fn) takes Ctrl-C (docs/shell.md, "Job control and signals"): also when the line is one program, which
ends with the signal and leaves no later statement to run the handler. It ran only inside a loop before."""
import os, sys, tempfile, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ptylib import Session
root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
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
    """Type `line`, wait until it is running (it prints RUNNING-MARK; a slow machine has Ctrl-C reach the prompt
    otherwise), press Ctrl-C and give what followed."""
    s.clear(); s.send(line + "\r")
    end = time.time() + 15
    while b"RUNNING-MARK" not in s.buf and time.time() < end:
        s.read(0.03)  # short: expect() and read(1.0) wait for silence, and a loop that prints has none
    time.sleep(0.2)
    s.clear(); s.send("\x03"); s.expect("PS> ", 10); s.read(0.8)
    return s.text().replace("\r", "")

HANDLER = 'trap("INT", fn(sig) { print("GOT" + "TRAP-" + sig + "\\n") })\r'

s = session()
s.send(HANDLER); s.read(0.8)
out = ctrl_c_during(s, "sh -c 'echo RUNNIN\"\"G-MARK; sleep 5'")
check("Ctrl-C on a program runs the INT trap", "GOTTRAP-INT" in out, out)
check("once", out.count("GOTTRAP-INT") == 1, out)
check("and the prompt is back", out.rstrip().endswith("PS>"), out)
s.clear(); s.send("echo still-here\r"); s.read(1.0)
out = s.text().replace("\r", "")
check("the trap does not run again later", "GOTTRAP" not in out and "\nstill-here\n" in out, out)
# sleep(0.1), the built-in: a program such as `sleep 0.1` has the terminal while it runs, and a Ctrl-C
# that lands as it finishes is lost (in bash too), which made this check fail now and then.
out = ctrl_c_during(s, 'for (i in 0..50) { print("RUNNING-" + "MARK\\n"); sleep(0.1) }')
check("in a loop it still runs, once", out.count("GOTTRAP-INT") == 1, out)
s.close()

s = session()
out = ctrl_c_during(s, "sh -c 'echo RUNNIN\"\"G-MARK; sleep 5'")
check("without a trap Ctrl-C just ends the program", "GOTTRAP" not in out and out.rstrip().endswith("PS>"), out)
s.send("print(status(), \"\\n\")\r"); s.read(1.0)
check("with status 130", "\n130 \n" in s.text().replace("\r", ""), s.text())
s.close()

print("\n%d failed" % len(failures)); sys.exit(1 if failures else 0)
