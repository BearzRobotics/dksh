#!/usr/bin/env python3
"""multi-line input: Alt-Enter puts a newline at the cursor, Up and Down move between the lines of a command
(the history only from its first or last line), and a recalled multi-line command can be edited in the middle."""
import os, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ptylib import Session
root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
failures = []
def check(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  {detail!r}"))
    if not cond: failures.append(name)

def session(history=()):
    home = os.path.realpath(tempfile.mkdtemp())
    os.makedirs(home + "/s/dksh")
    open(home + "/s/dksh/history", "w").write("".join(h + "\n" for h in history))
    env = {"HOME": home, "XDG_CONFIG_HOME": home + "/c", "XDG_STATE_HOME": home + "/s",
           "XDG_DATA_HOME": home + "/d", "XDG_DATA_DIRS": home + "/nodata", "NO_COLOR": "", "TERM": "xterm", "PS1": "PS> "}
    s = Session([DKSH], cwd=home, env=env)
    s.read(0.6); s.clear()
    return s
def run(s, keys, wait=0.8):
    s.clear(); s.send(keys); s.read(wait); return s.text()

UP, DOWN, LEFT, ALT_ENTER, CTRL_A = "\x1b[A", "\x1b[B", "\x1b[D", "\x1b\r", "\x01"

# Alt-Enter in the middle of a finished line: the line splits, nothing runs yet, and Enter runs both halves.
s = session()
out = run(s, 'print("a")' + LEFT * 4 + ALT_ENTER)
check("Alt-Enter does not run the line", "\na\r\n" not in out and "PS> print(" in out, out)
out = run(s, "\r")
check("both halves run as one command", "\na\r\n" in out.replace("\r\n", "\n").replace("\n", "\r\n"), out)
s.close()

# Three lines made with Alt-Enter, Up twice to the first, a new first line inserted there: they run in order.
s = session()
run(s, 'print("one\\n")' + ALT_ENTER + 'print("two\\n")')
run(s, UP + CTRL_A)
run(s, 'print("zero\\n")' + ALT_ENTER)
out = run(s, "\r")
text = out.replace("\r", "")
check("an edit above runs first, in order", "zero\none\ntwo" in text, out)
s.close()

# A recalled multi-line command: Up goes through its lines first, then on to the older history.
s = session(["echo older", "if (true) {\\n  print(\"in\")\\n}"])
out = run(s, UP)
check("Up recalls the last command", "if (true)" in out, out)
out = run(s, UP)
check("Up from the last line moves inside the command", "echo older" not in out, out)
out = run(s, UP + UP)
check("Up from the first line goes on to older history", "echo older" in out, out)
s.close()

# Ctrl-P and Ctrl-N are Up and Down.
s = session(["echo older", "if (true) {\\n  print(\"in\")\\n}"])
run(s, "\x10")
out = run(s, "\x10")
check("Ctrl-P moves inside a recalled command too", "echo older" not in out, out)
out = run(s, "\x10\x10")
check("and goes on to older history from its first line", "echo older" in out, out)
s.close()

# a backslash at the end of the line continues the command, as in bash (./configure \ ...)
s = session()
out = run(s, "echo one \\\r")
check("a trailing backslash continues the line instead of running it", "\none\n" not in out, out)
out = run(s, "  two \\\r")
out += run(s, "  three\r")
check("and the whole command runs at the end", "\none two three\n" in out, out)
out = run(s, "printf '%s\\n' a \\\r  b\r")
check("it also works when the parts are typed at once", "\na\nb\n" in out, out)
s.close()

print("\n%d failed" % len(failures)); sys.exit(1 if failures else 0)
