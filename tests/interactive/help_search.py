#!/usr/bin/env python3
"""The search box at the top of the help browser's list: typing narrows the list
at once, Backspace, Ctrl-W and Ctrl-U widen it, Esc clears it and then leaves.

    python3 tests/interactive/help_search.py ./zig-out/usr/bin/dksh
"""
import os, sys, tempfile

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from vterm import Terminal

DKSH = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "zig-out/usr/bin/dksh")
HOME = os.path.realpath(tempfile.mkdtemp(prefix="dksh-helpsearch-"))
ENV = {"PATH": "/usr/bin:/bin", "HOME": HOME, "TERM": "xterm-256color", "LANG": "C.UTF-8", "DKSH_TERM_LEVEL": "screen",
       "XDG_STATE_HOME": HOME + "/state", "DKSH_SYSCONFDIR": HOME + "/no-system-config",
       "XDG_CONFIG_HOME": HOME + "/config", "XDG_DATA_HOME": HOME + "/data", "XDG_DATA_DIRS": HOME + "/nodata"}
failures = []
checks = 0


def check(name, ok, detail=""):
    global checks
    checks += 1
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else "  " + str(detail)[-1500:]))
    if not ok:
        failures.append(name)


def left(t):
    """The left panel's text: the first 30 columns of every row."""
    return "\n".join(line[:30] for line in t.screen.text().split("\n"))


t = Terminal([DKSH, "-c", "help"], env=ENV, cwd=HOME, rows=30, cols=100)
t.expect("Topics")
t.settle(0.3, 3)
check("the box is there, empty, above the list", "> _" in left(t) and "Getting started" in left(t), t.screen.text())

t.send("json.p")
t.settle(0.4, 3)
panel = left(t)
check("typing narrows the list at once", "> json.p" in panel and "json.parse" in panel and "Getting started" not in panel, t.screen.text())

t.send("\x7f")
t.settle(0.3, 3)
check("Backspace takes a character back", "> json." in left(t) and "> json.p" not in left(t), left(t))

t.send("\x15")
t.settle(0.3, 3)
check("Ctrl-U clears the box and the whole list is back", "Getting started" in left(t), left(t))

t.send("zzzqqq")
t.settle(0.3, 3)
check("nothing matches: the page says so", "Nothing matches" in t.screen.text(), t.screen.text())
t.send("\x17")
t.settle(0.3, 3)
check("Ctrl-W takes the word back", "Getting started" in left(t) and "Nothing matches" not in t.screen.text(), left(t))

t.send("yaml pars")
t.settle(0.4, 3)
check("every word must match", "yaml.parse" in left(t) and "json.parse" not in left(t), left(t))

t.send("\x1b")
t.settle(0.4, 3)
check("Esc clears the box and stays", "Getting started" in left(t) and "> _" in left(t), t.screen.text())
t.send("\x1b")
code = t.wait()
check("Esc on an empty box leaves", code == 0, code)
t.close()

print("%d checks, %d failed" % (checks, len(failures)))
sys.exit(1 if failures else 0)
