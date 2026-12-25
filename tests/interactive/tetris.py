#!/usr/bin/env python3
"""Tetris (examples/tetris), played in the fake terminal at each level."""
import os, shutil, sys, tempfile, subprocess
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from vterm import Terminal

root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
GAME = os.path.join(root, "examples/tetris/tetris.dksh")
failures = []

def check(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  {detail!r}"))
    if not cond:
        failures.append(name)

home = os.path.realpath(tempfile.mkdtemp())
def start(extra, term="xterm-kitty", rows=30, cols=80):
    env = {"PATH": "/usr/bin:/bin", "HOME": home, "TERM": term, "LANG": "C.UTF-8",
           "XDG_STATE_HOME": home + "/state", "DKSH_SYSCONFDIR": home + "/no-system-config", "XDG_CONFIG_HOME": home + "/config"}
    return Terminal([DKSH, GAME, "--seed=7"] + extra, env=env, rows=rows, cols=cols)

try:
    # headless
    r = subprocess.run([DKSH, GAME, "--seed=7", "--keys= "], capture_output=True, text=True)
    check("--keys plays without a terminal", "score 34" in r.stdout or "score 3" in r.stdout, r.stdout[-80:])
    a = subprocess.run([DKSH, GAME, "--seed=7", "--demo=40"], capture_output=True, text=True).stdout
    b = subprocess.run([DKSH, GAME, "--seed=7", "--demo=40"], capture_output=True, text=True).stdout
    check("--demo is the same for the same seed", a == b and "lines" in a)

    for level in ("graphics", "screen"):
        t = start(["--level=" + level])
        t.expect("T E T R I S", 20)  # a slow runner takes longer than the settle below to show the first frame
        t.settle(1.0, 6)
        text = t.screen.text()
        check(level + ": draws the frames", "T E T R I S" in text and "Hold" in text and "Next" in text, text[:200])
        if level == "graphics":
            check("graphics: sends each picture once", sum(1 for p in t.screen.pictures if b"a=t" in p) == 15, sum(1 for p in t.screen.pictures if b"a=t" in p))
        else:
            check("screen: sends no pictures", not [p for p in t.screen.pictures if b"a=q" not in p])
        before = len(t.screen.pictures)
        t.send("a"); t.settle(0.4, 3)
        if level == "graphics":
            grown = len(t.screen.pictures) - before
            check("graphics: a move costs few commands", 0 < grown < 40, grown)
        t.send(" "); t.settle(0.5, 3)
        check(level + ": hard drop scores", "SCORE" in t.screen.text() and "\n  0 " not in t.screen.text().split("SCORE")[1][:12])
        t.send("p"); t.settle(0.4, 3)
        check(level + ": pause shows a message", "PAUSED" in t.screen.text())
        t.send("p"); t.settle(0.4, 3)
        check(level + ": resume removes it", "PAUSED" not in t.screen.text())
        t.send("q")
        code = t.wait(5)
        check(level + ": q quits with status 0", code == 0, code)
        raw = t.raw
        check(level + ": the terminal is restored", b"\x1b[?1049l" in raw and b"\x1b[?25h" in raw[raw.rfind(b"\x1b[?1049l"):] or b"\x1b[?25h" in raw)

    t = start(["--level=screen"], rows=12, cols=40)
    t.settle(0.8, 4)
    check("a small screen says what size is needed", "needs" in t.screen.text(), t.screen.text()[:100])
    t.send("q"); t.wait(5)

    # Esc goes back one layer: off the pause page, then out of the game
    for level in ("graphics", "screen"):
        t = start(["--level=" + level])
        t.settle(1.0, 6)
        t.send("p"); t.settle(0.4, 3)
        t.expect("Esc resumes", 10)
        check(level + ": the pause page says Esc resumes", "Esc resumes" in t.screen.text())
        t.send("\x1b"); t.settle(0.8, 3)
        check(level + ": Esc on the pause page goes back to the game", "PAUSED" not in t.screen.text())
        t.send("\x1b")
        code = t.wait(5)
        check(level + ": Esc in the game quits with status 0", code == 0, code)

    # text level: lines in, boards out
    r = subprocess.run([DKSH, GAME, "--seed=2", "--level=text"], input="a\nq\n", capture_output=True, text=True,
                       env={"PATH": "/usr/bin:/bin", "HOME": home, "XDG_STATE_HOME": home + "/state"})
    check("text level plays by lines", "keys>" in r.stdout and "score" in r.stdout, r.stdout[-100:])
finally:
    shutil.rmtree(home, ignore_errors=True)

print(f"\ntetris tests: {len(failures)} failed")
sys.exit(1 if failures else 0)
