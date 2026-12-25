#!/usr/bin/env python3
"""`help --text` on a terminal: a page taller than the window goes
through `less -R` when there is a less in PATH, and is printed as before
when there is none, when it fits, or when output is not a terminal. A fake
less (a script that records how it was called) stands in for the real one."""
import os, stat, subprocess, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ptylib import Session
root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
failures = []
def check(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  {detail!r}"))
    if not cond: failures.append(name)

home = os.path.realpath(tempfile.mkdtemp())
fake = home + "/fake"; os.mkdir(fake)
log = home + "/less.log"
with open(fake + "/less", "w") as f:
    f.write(f'#!/bin/sh\necho "ARGS: $*" > {log}\ncat >> {log}\n')
os.chmod(fake + "/less", 0o755)
bare = home + "/bare"; os.mkdir(bare)       # a PATH with no less (and no other program)

def session(path, extra=None):
    env = {"HOME": home, "DKSH_SYSCONFDIR": home + "/no-system-config", "XDG_CONFIG_HOME": home + "/c", "XDG_STATE_HOME": home + "/s",
           "XDG_DATA_HOME": home + "/d", "XDG_DATA_DIRS": home + "/nodata",
           "TERM": "xterm-256color", "PATH": path}
    env.pop("NO_COLOR", None)
    env.update(extra or {})
    s = Session([DKSH], cwd=home, env=env)
    s.read(0.6); s.clear()
    return s

def logged():
    try: return open(log).read()
    except FileNotFoundError: return None

# a long page: through less -R
s = session(fake + ":/usr/bin:/bin")
s.send("help --text\r"); s.read(1.2)
got = logged()
check("long page goes through less", got is not None and got.startswith("ARGS: -R\n"), got and got[:40])
check("the page reaches less whole", "stages" in (got or "").lower(), (got or "")[:200])
s.clear(); s.send("echo after\r")
check("the shell is back after the pager", s.expect("after"), s.text())
os.remove(log)

# a page that fits the window is printed directly
s.send("help --text sys.uid\r"); s.read(1.0)
check("a short page is not paged", logged() is None, logged())
s.close()

# no less in PATH: printed as before
s = session(bare + ":/nonexistent")
s.send("help --text\r"); s.read(1.2)
check("without less the page is printed", logged() is None and "help" in s.text().lower() and len(s.text().splitlines()) > 24, s.text()[:200])
s.close()

# output that is not a terminal is never paged
out = subprocess.run([DKSH, "-c", "help --text"], env={"PATH": fake + ":/usr/bin:/bin", "TERM": "xterm-256color", "HOME": home,
                     "DKSH_SYSCONFDIR": home + "/no-system-config", "XDG_CONFIG_HOME": home + "/c", "XDG_STATE_HOME": home + "/s"}, capture_output=True, text=True, timeout=20)
check("a pipe is not paged", logged() is None and len(out.stdout.splitlines()) > 24, logged())

# NO_COLOR: still paged, and no color codes written into the pager
s = session(fake + ":/usr/bin:/bin", {"NO_COLOR": "1"})
s.send("help --text\r"); s.read(1.2)
got = logged() or ""
check("NO_COLOR: paged without color codes", got.startswith("ARGS: -R") and "\x1b[" not in got, got[:80])
s.close()
# Plain `help` on the same terminal is the full screen now, not a page for less
if os.path.exists(log): os.remove(log)
s = session(fake + ":/usr/bin:/bin")
s.send("help\r"); s.read(1.2)
check("plain help on xterm-256color is the full screen, not less", logged() is None and "\x1b[?1049h" in s.buf.decode(errors="replace"), logged())
s.send("q"); s.read(0.5)
s.close()
sys.exit(1 if failures else 0)
