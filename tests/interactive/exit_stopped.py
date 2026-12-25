#!/usr/bin/env python3
"""`exit` and Ctrl-D with a job stopped by Ctrl-Z: the first says so and stays (leaving would end the job), the next
one, with no command between, leaves; with no stopped job they leave at once. As bash does."""
import os, sys, tempfile, time, subprocess
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ptylib import Session
root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
failures = []
def check(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  {detail!r}"))
    if not cond: failures.append(name)
def start():
    home = os.path.realpath(tempfile.mkdtemp())
    env = {"HOME": home, "XDG_CONFIG_HOME": home + "/c", "XDG_STATE_HOME": home + "/s", "XDG_DATA_HOME": home + "/d",
           "XDG_DATA_DIRS": home + "/nodata", "NO_COLOR": "", "TERM": "xterm", "PS1": "PS> "}
    s = Session([DKSH], cwd=home, env=env); s.read(0.7); return s
def running(s, wait=6.0):
    """Whether the shell is still there. A shell that is leaving takes a moment (a slow runner): wait for it."""
    end = time.time() + wait
    while True:
        try: pid, _ = os.waitpid(s.pid, os.WNOHANG)
        except ChildProcessError: return False
        if pid != 0: return False
        if time.time() > end: return True
        time.sleep(0.1)
def stop_one(s):
    s.send("sleep 6677\r"); s.read(0.5); s.send("\x1a"); s.read(0.8)
s = start(); s.send("exit\r"); s.read(0.8)
check("no stopped job: exit leaves", not running(s), s.text()[-120:]); s.close() if running(s) else None

s = start(); stop_one(s); s.clear(); s.send("exit\r"); s.read(0.8)
check("a stopped job: exit says so and stays", running(s, 1.0) and "stopped job" in s.text(), s.text()[-200:])
s.send("exit\r"); s.read(0.8)
check("exit again leaves", not running(s), s.text()[-120:]); s.close() if running(s) else None
subprocess.run(["pkill", "-f", "sleep 6677"])

s = start(); stop_one(s); s.clear(); s.send("\x04"); s.read(0.8)
check("Ctrl-D with a stopped job stays", running(s, 1.0) and "stopped job" in s.text(), s.text()[-200:])
s.send("\x04"); s.read(0.8)
check("Ctrl-D again leaves", not running(s), s.text()[-120:]); s.close() if running(s) else None
subprocess.run(["pkill", "-f", "sleep 6677"])

s = start(); stop_one(s); s.send("exit\r"); s.read(0.6); s.send("echo between\r"); s.read(0.5); s.send("exit\r"); s.read(0.8)
check("a command between: the warning is given again", running(s, 1.0), s.text()[-200:])
s.send("kill %1\r"); s.read(0.8); s.send("exit\r"); s.read(1.0)
check("and with the job gone, exit leaves", not running(s), s.text()[-200:]); s.close() if running(s) else None
subprocess.run(["pkill", "-f", "sleep 6677"])
print("\n%d failed" % len(failures)); sys.exit(1 if failures else 0)
