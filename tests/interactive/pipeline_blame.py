#!/usr/bin/env python3
"""With `set -e` a failing pipeline is reported by the stage that failed, not the last one: `false | true` said
`status 1: true` at the prompt (a script already named the right stage)."""
import os, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ptylib import Session
root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
failures = []
def check(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  {detail!r}"))
    if not cond: failures.append(name)

def report(command):
    home = os.path.realpath(tempfile.mkdtemp())
    env = {"HOME": home, "XDG_CONFIG_HOME": home + "/c", "XDG_STATE_HOME": home + "/s", "XDG_DATA_HOME": home + "/d",
           "XDG_DATA_DIRS": home + "/nodata", "NO_COLOR": "", "TERM": "xterm", "PS1": "PS> "}
    s = Session([DKSH], cwd=home, env=env)
    s.read(0.6); s.send("set -e\r"); s.read(0.6); s.clear()
    s.send(command + "\r"); s.read(1.5)
    text = s.text().replace("\r", "")
    s.close()
    return [l for l in text.split("\n") if l.startswith("status ")]

for command, blamed in [("false | true", "status 1: false"), ("true | false", "status 1: false"),
                        ("sh -c 'exit 3' | sed -n p", "status 3: sh -c"), ("true | true | false", "status 1: false")]:
    got = report(command)
    check(f"{command}: {blamed}", len(got) == 1 and got[0].startswith(blamed), got)

print("\n%d failed" % len(failures)); sys.exit(1 if failures else 0)
