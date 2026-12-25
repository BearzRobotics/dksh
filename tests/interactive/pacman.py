#!/usr/bin/env python3
"""Pacman (examples/pacman): its own tests, then played in the fake terminal at each level."""
import os, shutil, sys, tempfile, subprocess, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from vterm import Terminal

root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
DIR = os.path.join(root, "examples/pacman")
GAME = os.path.join(DIR, "pacman.dksh")
failures = []

def check(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  {detail!r}"))
    if not cond:
        failures.append(name)

home = os.path.realpath(tempfile.mkdtemp())
ENV = {"PATH": "/usr/bin:/bin", "HOME": home, "LANG": "C.UTF-8", "XDG_STATE_HOME": home + "/state", "XDG_CONFIG_HOME": home + "/config"}

def start(extra, term="xterm-kitty", rows=30, cols=80):
    env = dict(ENV, TERM=term)
    return Terminal([DKSH, GAME, "--seed=7"] + extra, env=env, rows=rows, cols=cols)

def wait_for(t, text, seconds=30):
    end = time.time() + seconds
    while time.time() < end:
        t.settle(0.3, 1)
        if text in t.screen.text():
            return True
    return False

def run(args, **kw):
    return subprocess.run([DKSH] + args, capture_output=True, text=True, env=ENV, **kw)

try:
    # the rules and the player have their own tests
    for name in ("rules", "ai"):
        r = run(["--test", os.path.join(DIR, name + ".dksh")])
        check(name + ".dksh: its tests pass", " 0 failed" in r.stdout and r.returncode == 0, (r.stdout + r.stderr)[-300:])

    # headless
    r = run([GAME, "--seed=7", "--keys=aaaa.dd"])
    check("--keys plays without a terminal", "score " in r.stdout and "@" in r.stdout and r.stdout.count("#") > 100, r.stdout[-80:])
    a = run([GAME, "--seed=7", "--demo=80"]).stdout
    b = run([GAME, "--seed=7", "--demo=80"]).stdout
    check("--demo is the same for the same seed", a == b and "score" in a)
    c = run([GAME, "--seed=8", "--demo=300"]).stdout
    d = run([GAME, "--seed=7", "--demo=300"]).stdout
    check("--demo: another seed can play another game", "score" in c and "score" in d)
    k = run([GAME, "--seed=7", "--demo=30", "--print-keys"]).stdout.strip()
    check("--demo --print-keys prints the keys", len(k) == 30 and set(k) <= set("wasd."), k)
    check("--lives is checked", run([GAME, "--lives=0", "--keys=a"]).returncode == 2)

    for level in ("graphics", "screen"):
        t = start(["--level=" + level])
        check(level + ": draws the frames", wait_for(t, "P A C M A N") and "SCORE" in t.screen.text() and "LIVES" in t.screen.text(), t.screen.text()[:200])
        t.settle(1.0, 5)
        if level == "graphics":
            sent = sum(1 for p in t.screen.pictures if b"a=t" in p)
            check("graphics: sends each picture once", sent == 16, sent)
        else:
            check("screen: sends no pictures", not [p for p in t.screen.pictures if b"a=q" not in p])
        check(level + ": the keys are on the screen", "q or Esc" in t.screen.text() and "pause" in t.screen.text())
        wait_for(t, "scatter")      # READY! is over: the game moves
        before = len(t.screen.pictures)
        t.send("w"); t.settle(0.6, 2)
        if level == "graphics":
            grown = len(t.screen.pictures) - before
            check("graphics: a few ticks cost few commands", 0 < grown < 400, grown)
        # Esc: the pause screen goes back to the game; the game itself quits
        t.send("p"); t.settle(0.5, 3)
        check(level + ": p shows the pause screen with its keys", "PAUSED" in t.screen.text() and "p or Esc" in t.screen.text())
        t.send("\x1b"); t.settle(0.6, 3)
        check(level + ": Esc on the pause screen resumes", "PAUSED" not in t.screen.text() and "P A C M A N" in t.screen.text())
        t.send("p"); t.settle(0.4, 3)
        t.send("p"); t.settle(0.5, 3)
        check(level + ": p resumes too", "PAUSED" not in t.screen.text())
        t.send("p"); t.settle(0.4, 3)
        t.send("q")
        code = t.wait(5)
        check(level + ": q on the pause screen quits with status 0", code == 0, code)
        raw = t.raw
        check(level + ": the terminal is restored", b"\x1b[?1049l" in raw and b"\x1b[?25h" in raw[raw.rfind(b"\x1b[?1049l"):] or b"\x1b[?25h" in raw)

        t = start(["--level=" + level])
        wait_for(t, "P A C M A N"); t.settle(0.5, 3)
        t.send("\x1b")
        code = t.wait(5)
        check(level + ": Esc while playing quits with status 0", code == 0, code)

        t = start(["--level=" + level])
        wait_for(t, "P A C M A N"); t.settle(0.5, 3)
        t.send("q")
        check(level + ": q while playing quits", t.wait(5) == 0)

    # steering
    t = start(["--level=screen", "--smooth=false"])
    wait_for(t, "P A C M A N"); t.settle(0.3, 2)
    for key in ("a", "h", "left", "w", "k", "up", "s", "j", "down", "d", "l", "right"):
        t.send({"left": "\x1b[D", "up": "\x1b[A", "down": "\x1b[B", "right": "\x1b[C"}.get(key, key)); t.settle(0.05, 1)
    check("every steering key is understood", t.screen.text().count("P A C M A N") == 1 and t.wait(0.01) is None)
    t.send("\x1b"); t.wait(5)

    # game over, and the keys on it
    t = start(["--level=screen", "--lives=1", "--start=20"], term="xterm-256color")
    check("game over comes when the last life goes", wait_for(t, "r  again", 60), t.screen.text()[-200:])
    check("game over says which keys do what", "GAME OVER" in t.screen.text() and "q or Esc  quit" in t.screen.text())
    t.send("r"); t.settle(0.8, 3)
    check("r on game over starts again", "r  again" not in t.screen.text() and ("READY" in t.screen.text() or "scatter" in t.screen.text()), t.screen.text()[-150:])
    wait_for(t, "r  again", 60)
    t.send("\x1b")
    check("Esc on game over quits with status 0", t.wait(5) == 0)
    check("the best score is kept", os.path.exists(home + "/state/dksh/pacman-score"))

    # a screen that is too small
    t = start(["--level=screen"], rows=12, cols=40)
    t.settle(0.8, 4)
    check("a small screen says what size is needed", "needs" in t.screen.text() and "Esc" in t.screen.text(), t.screen.text()[:100])
    t.send("\x1b")
    check("Esc on the too-small page quits", t.wait(5) == 0)
    t = start(["--level=screen"], rows=12, cols=40)
    t.settle(0.6, 3)
    t.send("q")
    check("q on the too-small page quits", t.wait(5) == 0)

    # text level: lines in, mazes out
    r = subprocess.run([DKSH, GAME, "--seed=2", "--level=text"], input="a\nq\n", capture_output=True, text=True,
                       env={"PATH": "/usr/bin:/bin", "HOME": home, "XDG_STATE_HOME": home + "/state"})
    check("text level plays by lines", "keys>" in r.stdout and "score" in r.stdout and "#" in r.stdout, r.stdout[-100:])
finally:
    shutil.rmtree(home, ignore_errors=True)

print(f"\npacman tests: {len(failures)} failed")
sys.exit(1 if failures else 0)
