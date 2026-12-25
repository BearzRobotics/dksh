#!/usr/bin/env python3
"""A redirection on a command that cannot run (not found, or `read x <<< text`, a habit from bash) is undone with the
command: the shell still reads its commands from the terminal and writes to it. Before, `nosuch < file` and
`nosuch <<< text` left standard input redirected: the shell read the file as its commands and then exited."""
import os, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ptylib import Session
root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
failures = []
def check(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  {detail!r}"))
    if not cond: failures.append(name)

def after(command, files=()):
    home = os.path.realpath(tempfile.mkdtemp())
    open(home + "/in.txt", "w").write("echo from-the-file\n")
    env = {"HOME": home, "XDG_CONFIG_HOME": home + "/c", "XDG_STATE_HOME": home + "/s", "XDG_DATA_HOME": home + "/d",
           "XDG_DATA_DIRS": home + "/nodata", "NO_COLOR": "", "TERM": "xterm", "PS1": "PS> "}
    s = Session([DKSH], cwd=home, env=env)
    s.read(0.6); s.clear()
    s.send(command + "\r"); s.read(1.5); s.clear()
    s.send("echo ok-after\r"); s.read(1.2)
    text = s.text().replace("\r", "")
    s.close()
    written = {f: open(home + "/" + f).read() for f in files if os.path.exists(home + "/" + f)}
    return text, written

for command in ["nosuch < in.txt", "nosuch <<< foo", "read x <<< foo", "nosuch > out.txt", "nosuch 2> err.txt", "nosuch >> out.txt"]:
    text, written = after(command, ["out.txt", "err.txt"])
    check(f"{command}: the shell goes on", "\nok-after\n" in text, text[-160:])
    check(f"{command}: it ran nothing from the file", "from-the-file" not in text, text[-160:])
    check(f"{command}: later output is not in the file", all("ok-after" not in v for v in written.values()), written)

print("\n%d failed" % len(failures)); sys.exit(1 if failures else 0)
