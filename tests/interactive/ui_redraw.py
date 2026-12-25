#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""What the canvas writes (docs/ui-toolkit.md, "What a frame costs"):

  1. the bytes a frame costs, for a Tetris-like scene and a list like the help
     browser: a first frame, a still frame, one cell, a full redraw, sixty
     moves, at the screen and graphics levels, 24 and 31 rows, against budgets;
  2. correctness: random edits are drawn frame by frame, and after every frame
     the screen of a terminal that replays the bytes (glyph, colors, bold, dim,
     underline, reverse of every cell) is compared with what was drawn.

    python3 tests/interactive/ui_redraw.py ./zig-out/usr/bin/dksh [--table]
"""
import json, os, random, sys, tempfile, time

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import vterm
from vterm import Terminal

HERE = os.path.dirname(os.path.abspath(__file__))
DKSH = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("--") else "zig-out/usr/bin/dksh")
HOME = os.path.realpath(tempfile.mkdtemp(prefix="dksh-redraw-"))
ENV = {"PATH": "/usr/bin:/bin", "HOME": HOME, "TERM": "xterm-kitty", "LANG": "C.UTF-8",
       "XDG_STATE_HOME": HOME + "/state", "DKSH_SYSCONFDIR": HOME + "/no-system-config", "XDG_CONFIG_HOME": HOME + "/config"}
failures = []


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else "  " + str(detail)[-900:]))
    if not ok:
        failures.append(name)


# ------------------------------------------------ a terminal that knows its pens

class PenScreen(vterm.Screen):
    """The screen of vterm, with every style a cell can have: a pen is the set of
    ("fg", n), ("bg", n), "bold", "dim", "underline", "reverse"."""

    def styles(self, params):
        codes = [int(p) if p.isdigit() else 0 for p in params.split(";")] if params else [0]
        pen = set(self.pen)
        drop = lambda kind: {x for x in pen if not (isinstance(x, tuple) and x[0] == kind)}
        i = 0
        while i < len(codes):
            c = codes[i]
            if c == 0:
                pen = set()
            elif c == 1:
                pen.add("bold")
            elif c == 2:
                pen.add("dim")
            elif c == 4:
                pen.add("underline")
            elif c == 7:
                pen.add("reverse")
            elif c == 22:
                pen -= {"bold", "dim"}
            elif c == 24:
                pen -= {"underline"}
            elif c == 27:
                pen -= {"reverse"}
            elif 30 <= c <= 37:
                pen = drop("fg") | {("fg", c - 30)}
            elif 90 <= c <= 97:
                pen = drop("fg") | {("fg", c - 90 + 8)}
            elif c == 39:
                pen = drop("fg")
            elif 40 <= c <= 47:
                pen = drop("bg") | {("bg", c - 40)}
            elif 100 <= c <= 107:
                pen = drop("bg") | {("bg", c - 100 + 8)}
            elif c == 49:
                pen = drop("bg")
            elif c in (38, 48) and i + 2 < len(codes) and codes[i + 1] == 5:
                kind = "fg" if c == 38 else "bg"
                pen = drop(kind) | {(kind, codes[i + 2])}
                i += 2
            else:
                raise ValueError("a sequence the canvas should not write: %r" % params)
            i += 1
        self.pen = frozenset(pen)


vterm.Screen = PenScreen

COLORS = {"black": 0, "red": 1, "green": 2, "yellow": 3, "blue": 4, "magenta": 5, "cyan": 6, "white": 7}


def pen_of(style):
    pen = set()
    for key, kind in (("fg", "fg"), ("bg", "bg")):
        if key in style:
            v = style[key]
            pen.add((kind, COLORS[v] if isinstance(v, str) else v))
    for name in ("bold", "dim", "underline", "reverse"):
        if style.get(name):
            pen.add(name)
    return frozenset(pen)


# ------------------------------------------------------------------- 1. bytes

# What a step may cost at most (bytes). The values before this encoding, with
# the same scene, were: first frame 3910/8586 (24 rows, screen/graphics), full
# redraw 3910/8586, sixty moves 1998/6846, list first 2567, list 20 moves 1205.
BUDGET = {
    ("screen", 24): {"first frame": 3700, "still frame": 0, "score changes": 17, "full redraw": 2550, "60 moves": 1900, "list first": 2550, "list 20 moves": 1130},
    ("screen", 31): {"first frame": 4300, "still frame": 0, "score changes": 17, "full redraw": 2550, "60 moves": 1900, "list first": 3200, "list 20 moves": 1130},
    ("graphics", 24): {"first frame": 8200, "still frame": 0, "score changes": 17, "full redraw": 5100, "60 moves": 6800, "list first": 2550, "list 20 moves": 1130},
    ("graphics", 31): {"first frame": 8800, "still frame": 0, "score changes": 17, "full redraw": 5100, "60 moves": 6800, "list first": 3200, "list 20 moves": 1130},
}


def run_scene(level, rows):
    out = "%s/scene-%s-%d" % (HOME, level, rows)
    env = dict(ENV)
    if level == "screen":
        env["DKSH_TERM_LEVEL"] = "screen"
    t = Terminal([DKSH, HERE + "/ui_redraw_scene.dksh", level, str(rows), out], env=env, rows=rows, cols=80)
    end = time.time() + 30
    while time.time() < end and not os.path.exists(out):
        t.pump(0.3)
    t.settle(0.2, 2.0)
    t.close()
    if not os.path.exists(out):
        return {}
    return dict(line.split("\t") for line in open(out).read().split("\n") if line)


table = {}
for level, rows in (("screen", 24), ("screen", 31), ("graphics", 24), ("graphics", 31)):
    got = run_scene(level, rows)
    table[(level, rows)] = got
    for name, limit in BUDGET[(level, rows)].items():
        n = int(got.get(name, 10 ** 9))
        check("%s/%d %s: %d bytes (at most %d)" % (level, rows, name, n, limit), n <= limit)
if "--table" in sys.argv:
    names = list(next(iter(table.values())))
    print("%-16s" % "" + "".join("%12s" % ("%s/%d" % k) for k in table))
    for n in names:
        print("%-16s" % n + "".join("%12s" % table[k].get(n, "?") for k in table))

# -------------------------------------------------------------- 2. correctness

TEXTS = ["hello", "a", "─│┌┐", " ", "  topic 12", "é", "[]", "████", "ab cd", "x", "Tetris 99", "·"]
STYLES = [{}, {"bold": True}, {"dim": True}, {"underline": True}, {"reverse": True}, {"fg": "red"}, {"fg": 9},
          {"fg": 196}, {"bg": 234}, {"fg": 238, "bg": 234}, {"bold": True, "underline": True, "fg": 46, "bg": 21},
          {"reverse": True, "dim": True, "fg": 15}, {"bold": True, "dim": True, "bg": "yellow"}, {"bg": 200}]


def make_plan(rnd, level):
    w, h = rnd.randint(8, 70), rnd.randint(3, 22)
    steps = []
    for step in range(14):
        ops = []
        for _ in range(rnd.randint(1, 6)):
            kind = rnd.choice(["put", "put", "put", "fill", "clear", "put"])
            if kind == "put":
                ops.append({"kind": "put", "x": rnd.randint(-2, w + 1), "y": rnd.randint(-1, h), "text": rnd.choice(TEXTS), "style": rnd.choice(STYLES)})
            elif kind == "fill":
                ops.append({"kind": "fill", "x": rnd.randint(0, w - 1), "y": rnd.randint(0, h - 1), "w": rnd.randint(1, 30), "h": rnd.randint(1, 4),
                            "text": rnd.choice([" ", "·", "ab"]), "style": rnd.choice(STYLES)})
            elif rnd.random() < 0.3:
                ops.append({"kind": "clear"})
        steps.append({"ops": ops, "redraw": step % 6 == 5})
    return {"width": w, "height": h, "level": level, "steps": steps}


class Model:
    def __init__(self, w, h):
        self.w, self.h = w, h
        self.clear()

    def clear(self):
        self.cells = [[(" ", frozenset())] * self.w for _ in range(self.h)]

    def set(self, x, y, ch, pen):
        if 0 <= x < self.w and 0 <= y < self.h:
            self.cells[y][x] = (ch, pen)

    def apply(self, op):
        if op["kind"] == "clear":
            self.clear()
        elif op["kind"] == "put":
            for i, ch in enumerate(op["text"]):
                self.set(op["x"] + i, op["y"], ch, pen_of(op["style"]))
        elif op["kind"] == "fill":
            text, k = op["text"], 0
            for y in range(op["y"], min(op["y"] + op["h"], self.h)):
                x = op["x"]
                while x < min(op["x"] + op["w"], self.w):
                    for ch in text:
                        if x < min(op["x"] + op["w"], self.w):
                            self.set(x, y, ch, pen_of(op["style"]))
                            x += 1


def replay(level, seed):
    rnd = random.Random(seed)
    plan = make_plan(rnd, level)
    path = "%s/plan-%s-%d.json" % (HOME, level, seed)
    json.dump(plan, open(path, "w"))
    env = dict(ENV)
    if level == "screen":
        env["DKSH_TERM_LEVEL"] = "screen"
    t = Terminal([DKSH, HERE + "/ui_redraw_random.dksh", path], env=env, rows=plan["height"], cols=plan["width"])
    model = Model(plan["width"], plan["height"])
    t.settle(0.4, 5.0)
    for number, step in enumerate(plan["steps"]):
        for op in step["ops"]:
            model.apply(op)
        t.settle(0.15, 4.0)
        bad = None
        for y in range(plan["height"]):
            for x in range(plan["width"]):
                want = model.cells[y][x]
                have = (t.screen.cells[y][x], t.screen.pens[y][x])
                if want != have:
                    bad = (y, x, want, have)
                    break
            if bad:
                break
        if bad:
            t.close()
            return "seed %d step %d: row %d column %d wants %r, the terminal has %r" % ((seed, number) + bad)
        t.send("n")
    t.send("q")
    t.close()
    return None


for level in ("screen", "graphics"):
    for seed in range(6):
        problem = replay(level, seed)
        check("%s: random edits, seed %d, every frame shows what was drawn" % (level, seed), problem is None, problem)

print("ui_redraw tests: %d failed" % len(failures))
sys.exit(1 if failures else 0)
