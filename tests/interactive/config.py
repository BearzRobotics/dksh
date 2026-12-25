#!/usr/bin/env python3
"""`dksh config tui`, the settings at startup and the first welcome."""
import os, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ptylib import Session

root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
failures = []

def check(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  {detail!r}"))
    if not cond:
        failures.append(name)

home = os.path.realpath(tempfile.mkdtemp())
# The system file as it is installed, which says the welcome.
etc = home + "/etc"
os.makedirs(etc)
open(etc + "/dkshrc.dksh", "w").write(open(root + "/data/dkshrc.dksh").read())

def start(args=[], term="xterm"):
    return Session([DKSH] + args, cwd=home, env={"HOME": home, "DKSH_SYSCONFDIR": etc, "XDG_CONFIG_HOME": home + "/.config",
                   "XDG_STATE_HOME": home + "/.state", "XDG_DATA_HOME": home + "/.local/share",
                   "TERM": term, "LANG": "C.UTF-8", "PATH": "/usr/bin:/bin"}, cols=100)

def shell():
    s = start()
    s.expect("> ", 10)
    s.read(0.5)
    seen = s.text()
    s.send("exit\r")
    s.read(1.0)
    s.close()
    return seen

first = shell()
check("a new user is welcomed", "Welcome to dksh" in first and "dksh config tui" in first, first)
second = shell()
check("only once", "Welcome" not in second, second)

# A terminal that cannot show a screen gets the numbered menu.
t = start(["config", "tui"], term="dumb")
check("the menu lists the settings", t.expect("Choose [1]", 10) and "tables" in t.text(), t.text())
t.clear()
t.send("1\r")
check("a setting offers its values", t.expect("(default)", 10), t.text())
t.expect("Choose [1]", 10)
t.clear()
t.send("2\r")
check("and is set", t.expect("config.toml", 10), t.text())
t.expect("Choose [1]", 10)
t.send("7\r")
t.read(1.0)
t.close()
try:
    written = open(home + "/.config/dksh/config.toml").read()
except OSError as e:
    written = str(e)
check("in the settings file", written == 'prompt = "dir"\n', written)
out = shell()
check("a new shell uses it", out.rstrip().endswith("~ >") and "@" not in out, out)

open(home + "/.config/dksh/dkshrc.dksh", "w").write('fn prompt() { return "MINE> " }\n')
out = shell()
check("the user's own file wins", "MINE>" in out, out)

print(f"config tests: {len(failures)} failed")
sys.exit(1 if failures else 0)
