#!/usr/bin/env python3
"""The ui toolkit (docs/ui-toolkit.md): the widgets at the graphics, screen and
text levels (with a terminal and with piped input), the canvas, resize, Ctrl-C,
and the number of bytes a frame costs.

    python3 tests/interactive/ui.py ./zig-out/usr/bin/dksh
"""
import os, re, shutil, subprocess, sys, tempfile, time

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from vterm import Terminal

DKSH = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "zig-out/usr/bin/dksh")
HOME = os.path.realpath(tempfile.mkdtemp(prefix="dksh-ui-"))
ENV = {"PATH": "/usr/bin:/bin", "HOME": HOME, "TERM": "xterm-kitty", "LANG": "C.UTF-8",
       "XDG_STATE_HOME": HOME + "/state", "DKSH_SYSCONFDIR": HOME + "/no-system-config", "XDG_CONFIG_HOME": HOME + "/config"}
failures = []
number = 0


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else "  " + str(detail)[-1500:]))
    if not ok:
        failures.append(name)


def script(text):
    global number
    number += 1
    path = "%s/s%d.dksh" % (HOME, number)
    open(path, "w").write(text)
    return path


def piped(text, stdin, **env):
    e = dict(ENV)
    e.update(env)
    e.pop("TERM", None)
    return subprocess.run([DKSH, script(text)], env=e, cwd=HOME, input=stdin, capture_output=True, timeout=30, start_new_session=True)


def start(text, rows=24, cols=80, **env):
    e = dict(ENV)
    e.update(env)
    return Terminal([DKSH, script(text)], env=e, cwd=HOME, rows=rows, cols=cols)


def restored(t):
    return t.modes() == (True, True) and t.screen.alt is None and t.screen.cursor


def state(t):
    return "modes=%s alt=%s cursor=%s status=%s\n%s" % (t.modes(), t.screen.alt is not None, t.screen.cursor, t.status, t.screen.text())


try:
    # ---------------------------------------------------- text level, piped
    menu = 'print("chose", ui.menu(["apple", "banana", "blueberry"], {title: "Fruit"}))'
    for stdin, want in ((b"2\n", "chose 1"), (b"app\n", "chose 0"), (b"BANANA\n", "chose 1"), (b"\n", "chose 0"),
                        (b"b\n2\n", "chose 1"), (b"9\nx\n3\n", "chose 2")):
        p = piped(menu, stdin)
        check("text menu, input %r" % stdin, want.encode() in p.stdout and p.returncode == 0 and b"1) apple" in p.stdout, (p.stdout, p.stderr))
    p = piped(menu, b"b\n2\n")
    check("text menu says when a name is not one choice", b"is not one of the choices" in p.stderr, p.stderr)
    p = piped(menu, b"")
    check("text menu with no input: null and a note", b"chose null" in p.stdout and b"no input to answer with" in p.stderr, (p.stdout, p.stderr))

    ask = 'print("answer", ui.confirm("Delete it?"))'
    for stdin, want in ((b"y\n", "true"), (b"YES\n", "true"), (b"n\n", "false"), (b"\n", "false"), (b"what\ny\n", "true")):
        p = piped(ask, stdin)
        check("text confirm, input %r" % stdin, ("answer " + want).encode() in p.stdout and b"Delete it? [y/N]" in p.stdout, (p.stdout, p.stderr))
    p = piped(ask, b"")
    check("text confirm with no input: no, with a note", b"answer false" in p.stdout and b"no input to answer with" in p.stderr, (p.stdout, p.stderr))

    p = piped('print("[${ui.input("Name", {value: "bob"})}]")', b"ann\n")
    check("text input", b"Name [bob]: " in p.stdout and b"[ann]" in p.stdout, p.stdout)
    p = piped('print("[${ui.input("Name", {value: "bob"})}]")', b"\n")
    check("text input: an empty line keeps the value", b"[bob]" in p.stdout, p.stdout)
    p = piped('print(ui.input("Name"))', b"")
    check("text input with no input: null", b"null" in p.stdout and p.returncode == 0, (p.stdout, p.stderr))

    nobin = HOME + "/nobin"
    os.makedirs(nobin, exist_ok=True)
    long_text = 'ui.view(text.join(map(text.split(text.trim($(seq 100)), "\\n"), n => "line ${n}"), "\\n"), {title: "Log"})'
    p = piped(long_text, b"", PATH=nobin + ":/usr/bin:/bin")
    check("text view writes the text", p.stdout.startswith(b"Log\n\nline 1\n") and p.stdout.endswith(b"line 100\n"), p.stdout[:60])

    # ------------------------------------------------ text level on a terminal
    t = start('print("chose", ui.menu(["apple", "banana"]))\nprint("ok", ui.confirm("Sure?"))\nui.progress({value: 0.5, label: "job"})', TERM="dumb")
    check("TERM=dumb: the menu is a numbered list", t.expect("1) apple") and "alt" and t.screen.alt is None, state(t))
    t.send("2\r")
    check("TERM=dumb: a number chooses", t.expect("chose 1"), state(t))
    t.send("y\r")
    check("TERM=dumb: confirm asks on a line", t.expect("Sure? [y/N]") and t.expect("ok true") and t.expect("job: 50%"), state(t))
    t.wait()
    check("TERM=dumb: nothing moved the cursor", b"\x1b[" not in t.raw.replace(b"\x1b[?", b""), t.raw[:200])
    t.close()

    # ------------------------------------------------- screen and graphics
    for level_env in ({}, {"DKSH_TERM_LEVEL": "screen"}):
        label = "graphics" if not level_env else "screen"
        t = start('var i = ui.menu(["apple", "banana", "cherry"], {title: "Fruit"})\nprint("chose", i)', **level_env)
        check(label + ": menu is drawn", t.expect("Fruit") and t.expect("banana"), state(t))
        t.send("\x1b[B\r")
        t.wait()
        check(label + ": menu returns the index", "chose 1" in t.screen.text() and restored(t), state(t))
        t.close()
        t = start('print("answer", ui.confirm("Go on?"))', **level_env)
        t.expect("Go on?")
        t.send("y")
        t.wait()
        check(label + ": confirm", "answer true" in t.screen.text() and restored(t), state(t))
        t.close()

    # ------------------------------------------------- the canvas
    # the same program in a file that prints the byte counts to a log, drawn with ui.run
    prog = '''
var c = ui.canvas({level: ui.level("")})
ui.layer(c, "bg", {z: 0})
ui.layer(c, "fg", {x: 3, y: 2, width: 20, height: 3, z: 1})
ui.sprite(c, "pip", {glyph: "[]", columns: 2, fg: "yellow", bg: "blue", pixels: "\\x01\\x02\\x03\\x7f", width: 1, height: 1})
var log = []
var n = 0
ui.run({canvas: c, draw: fn(full) {
    if (full) {
        ui.layer(c, "bg", {width: term.size().columns, height: term.size().rows})
        ui.fill(c, "bg", ".", {fg: 8})
    }
    ui.put(c, "fg", 0, 0, n == 0 ? "hello" : "jello", {bold: true})
    ui.putSprite(c, "fg", 6, 0, "pip")
}, key: fn(k) {
    n += 1
    if (k == "q") { file.write("%s", text.join(log, " ")); return "quit" }
    list.push(log, str(ui.stats(c).lastBytes))
}})
'''
    for label, env in (("screen", {"DKSH_TERM_LEVEL": "screen"}), ("graphics", {})):
        logfile = "%s/log-%s" % (HOME, label)
        t = start(prog % logfile, **env)
        check(label + ": the canvas draws layers", t.expect("hello") and "...." in t.screen.text(), state(t))
        t.send("x")
        t.settle(0.4, 3)
        check(label + ": a change shows", "jello" in t.screen.text() and "hello" not in t.screen.text(), state(t))
        if label == "graphics":
            check("graphics: the sprite is sent once and placed", sum(1 for p in t.screen.pictures if b"a=t" in p) == 1
                  and any(b"a=p" in p for p in t.screen.pictures), t.screen.pictures)
        for _ in range(2):
            t.send("x")
            t.settle(0.3, 3)
        t.send("q")
        code = t.wait()
        log = open(logfile).read().split() if os.path.exists(logfile) else []
        check(label + ": q ends with status 0 and the terminal is back", code == 0 and restored(t), state(t))
        # the first frame writes everything; the next one changes one cell, the one after none
        check(label + ": a frame writes only what changed (%s bytes)" % log[:3],
              len(log) >= 3 and int(log[0]) > 1500 and 0 < int(log[1]) < 40 and int(log[2]) == 0, log)
        t.close()

    # a resize redraws, Ctrl-C and errors restore the terminal
    t = start(prog % (HOME + "/log-r"), DKSH_TERM_LEVEL="screen")
    t.expect("hello")
    t.resize(30, 100)
    t.settle(0.6, 4)
    rows = t.screen.text().split("\n")
    check("resize: the canvas draws again at the new size", "hello" in t.screen.text() and len(rows) == 30 and len(rows[29]) == 100, state(t))
    t.send("\x03")
    t.wait()
    check("Ctrl-C leaves a ui.run program and restores the terminal", restored(t) and t.status != 0, state(t))
    t.close()
    t = start('ui.run({draw: fn(full) { ui.label({text: "boom"}) }, key: fn(k) { error("broken") }})', DKSH_TERM_LEVEL="screen")
    t.expect("boom")
    t.send("x")
    t.wait()
    check("an error in a handler restores the terminal", restored(t) and "broken" in t.screen.text(), state(t))
    t.close()

    # the text level of ui.run: the program's own version, or the canvas as lines
    p = piped('var c = ui.canvas({width: 10, height: 2})\nui.layer(c, "a")\nui.put(c, "a", 1, 0, "hi")\nui.run({canvas: c})', b"")
    check("text level ui.run without a text version prints the canvas", p.stdout == b" hi\n\n", (p.stdout, p.stderr))
    p = piped('ui.run({text: fn() { print("by lines\\n") }, draw: fn(f) { print("no") }})', b"")
    check("text level ui.run calls the text version", p.stdout == b"by lines\n", p.stdout)

    # ------------------------------------------------- the cost of a frame
    # A Tetris-like frame: 200 cells of a board, one piece moves, text changes.
    frame = '''
var c = ui.canvas({level: ui.level("")})
ui.layer(c, "board", {x: 14, y: 1, width: 20, height: 20, z: 1})
ui.layer(c, "stats", {z: 2})
ui.sprite(c, "empty", {glyph: " .", columns: 2, fg: 238, bg: 234})
ui.sprite(c, "block", {glyph: "  ", columns: 2, bg: 51})
var report = ""
ui.run({canvas: c, fps: 60, draw: fn(full) {
    for (i in 0..200) { ui.putSprite(c, "board", (i %% 10) * 2, i / 10, "empty") }
    for (i in 0..4) { ui.putSprite(c, "board", 8, step + i, "block") }
    ui.clearLayer(c, "stats")
    ui.put(c, "stats", 1, 9, "${score}", {bold: true})
}, key: fn(k) {
    if (k == "q") { file.write("%s", report); return "quit" }
}, tick: fn() {
    step = (step + 1) %% 16
    score += 40
    if (step %% 2 == 0) { report += "${ui.stats(c).lastBytes} " }
}})
'''.replace("ui.run(", "var step = 0\nvar score = 0\nui.run(", 1)
    for label, env in (("screen", {"DKSH_TERM_LEVEL": "screen"}),):
        logfile = HOME + "/frames"
        t = start(frame % logfile, **env)
        t.expect(".")
        t.settle(2.0, 3)
        t.send("q")
        t.wait()
        sizes = [int(x) for x in open(logfile).read().split()] if os.path.exists(logfile) else []
        steady = sizes[3:]
        check(label + ": a falling piece costs few bytes a frame (mean %.0f of %d frames)" % (sum(steady) / max(len(steady), 1), len(steady)),
              len(steady) > 10 and sum(steady) / len(steady) < 400, sizes)
        t.close()
finally:
    shutil.rmtree(HOME, ignore_errors=True)

print("\nui tests: %d failed" % len(failures))
sys.exit(1 if failures else 0)
