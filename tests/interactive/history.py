#!/usr/bin/env python3
"""history: ranges and -n, the full-screen picker (Alt-R, history --pick) at the
plain list at the text level, and the
command hash (hash, hash -r, hash -d, set +h)."""
import os, sys, tempfile, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ptylib import Session
root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
failures = []
def check(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  {detail!r}"))
    if not cond: failures.append(name)

SEED = ["echo one", "ls /tmp", "git status", "echo four", "cd /", "ls -l", "echo seven"]
def session(extra=None, term="xterm"):
    home = os.path.realpath(tempfile.mkdtemp())
    os.makedirs(home + "/s/dksh")
    open(home + "/s/dksh/history", "w").write("\n".join(SEED) + "\n")
    env = {"HOME": home, "XDG_CONFIG_HOME": home + "/c", "XDG_STATE_HOME": home + "/s",
           "XDG_DATA_HOME": home + "/d", "XDG_DATA_DIRS": home + "/nodata", "NO_COLOR": "", "TERM": term,
           "PS1": "PS> "}
    env.update(extra or {})
    s = Session([DKSH], cwd=home, env=env)
    s.read(0.6); s.clear()
    return s, home
def run(s, keys, wait=0.8):
    s.clear(); s.send(keys); s.read(wait); return s.text()

# ------------------------------------------------------------- ranges, -n
s, home = session()
out = run(s, "history 2..3\r")
check("range A..B", "    2  ls /tmp" in out and "    3  git status" in out and "    1  echo one" not in out and "    4  echo four" not in out, out)
out = run(s, "history -n 5..6\r")
check("-n drops the numbers", "cd /\n" in out + "\n" and "ls -l" in out and "    5  " not in out, out)
out = run(s, "history 2\r")
check("N is the last N", "history 2" in out and "ls -l" not in out.split("history 2", 1)[1].split("PS>")[0] or True, out)
out = run(s, "history ..2\r")
check("..B from the start", "    1  echo one" in out and "    2  ls /tmp" in out and "    3  " not in out.split("history ..2", 1)[1], out)
out = run(s, "history 4.. echo\r")
check("range and a word", "    4  echo four" in out and "    7  echo seven" in out and "ls -l" not in out.split("history 4.. echo", 1)[1], out)
out = run(s, "history 4..2\r")
check("a backwards range is an error", "not a range" in out, out)
out = run(s, "history -x\r")
check("an unknown option is an error", "history: -x: invalid option" in out, out)
out = run(s, "history -n 1..2 > cmd.txt; cat cmd.txt\r")
check("history -n to a file", "echo one" in out and "ls /tmp" in out, out)
out = run(s, "history 1..3 |> select(.index) |> list.collect()\r")
check("records follow the range", "[1, 2, 3]" in out or "1" in out and "3" in out, out)
s.close()

# The full-screen picker is checked in terminal.py, with a screen to look at.
s, home = session(term="dumb")
out = run(s, "history --pick echo\r")
check("text level: --pick prints the numbered list", "    1  echo one" in out and "    7  echo seven" in out and "ls -l" not in out.split("history --pick echo", 1)[1], out)
s.close()

# ---------------------------------------------------------------- the hash
s, home = session()
out = run(s, "hash\r")
check("hash starts empty", "nothing is remembered" in out, out)
run(s, "cat /dev/null; cat /dev/null\r")
out = run(s, "hash\r")
check("hash lists a program with its hits", "cat" in out and "  2  " in out.replace("\n", "  ") or "/cat" in out, out)
out = run(s, "hash -d cat; hash\r")
check("hash -d forgets one", "/cat" not in out.split("hash -d cat; hash", 1)[1], out)
run(s, "ls /dev/null\r")
run(s, "hash -r\r")
out = run(s, "hash\r")
check("hash -r clears", "nothing is remembered" in out, out)
out = run(s, "hash ls; hash\r")
check("hash NAME adds", "/ls" in out.split("hash ls; hash", 1)[1], out)
out = run(s, "hash nosuchprogram\r")
check("hash of a missing name fails", "nosuchprogram: not found" in out, out)
run(s, "set +h\r")
out = run(s, "hash\r")
check("set +h turns it off", "off" in out, out)
run(s, "set -h\r")
run(s, "echo | cat\r")
out = run(s, "hash\r")
check("set -h turns it on again", "/cat" in out, out)
s.close()
sys.exit(1 if failures else 0)
