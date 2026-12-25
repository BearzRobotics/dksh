#!/usr/bin/env python3
"""The mouse and animation of the ui toolkit (docs/ui-toolkit.md), in the fake
terminal at the graphics and screen levels: the reports term.readKey decodes,
garbled and cut-short ones, the mouse given back however a screen ends, the
widgets and programs that use it, and the animation that moves by itself.

    python3 tests/interactive/ui_mouse.py ./zig-out/usr/bin/dksh
"""
import os, re, shutil, signal, subprocess, sys, tempfile, time

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from vterm import Terminal

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DKSH = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "zig-out/usr/bin/dksh")
HOME = os.path.realpath(tempfile.mkdtemp(prefix="dksh-mouse-"))
ENV = {"PATH": "/usr/bin:/bin", "HOME": HOME, "TERM": "xterm-kitty", "LANG": "C.UTF-8",
       "XDG_STATE_HOME": HOME + "/state", "DKSH_SYSCONFDIR": HOME + "/no-system-config",
       "XDG_CONFIG_HOME": HOME + "/config", "XDG_DATA_HOME": HOME + "/data", "XDG_DATA_DIRS": HOME + "/nodata"}
ON = [1000, 1002, 1006]
MOTION = [1000, 1003, 1006]
failures = []
number = 0


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else "  " + str(detail)[-1500:]))
    if not ok:
        failures.append(name)


def script(text):
    global number
    number += 1
    path = "%s/m%d.dksh" % (HOME, number)
    open(path, "w").write(text)
    return path


def start(text, rows=24, cols=80, path=None, **env):
    e = dict(ENV)
    e.update(env)
    return Terminal([DKSH, path or script(text)], env=e, cwd=HOME, rows=rows, cols=cols)


def report(code, x, y, press=True):
    """The SGR report of the terminal for a cell counted from 0."""
    return "\x1b[<%d;%d;%d%s" % (code, x + 1, y + 1, "M" if press else "m")


def double_click(t, x, y):
    """Both clicks in one write: a slow machine can take longer than the interval between two separate ones."""
    one = report(0, x, y) + report(0, x, y, False)
    t.send(one + one)
    t.settle(0.25, 3)


def click(t, x, y, code=0):
    t.send(report(code, x, y) + report(code, x, y, False))
    t.settle(0.25, 3)


def state(t):
    return "mouse=%s modes=%s alt=%s status=%s\n%s" % (t.mouse_modes(), t.modes(), t.screen.alt is not None, t.status, t.screen.text())


def back(t):
    """The terminal as the shell would find it: no mouse, the main screen, the cursor."""
    return t.mouse_modes() == [] and t.modes() == (True, True) and t.screen.alt is None and t.screen.cursor


try:
    # ------------------------------------------------- the reports, decoded
    events = '''
var seen = []
term.screen(fn() {
    term.mouse(%s)
    term.write("ready")
    while (true) {
        var k = term.readKey()
        if (k == "q" || k == "eof") { break }
        list.push(seen, k)
    }
})
for (e in seen) {
    print(type(e) == "map" ? "${e.type} ${e.action} ${e.button} ${e.x},${e.y} [${text.join(e.mods, "+")}]\\n" : "key ${e}\\n")
}
'''
    t = start(events % "true")
    check("term.mouse(true) asks for presses, drags and the SGR form", t.expect("ready") and t.mouse_modes() == ON, state(t))
    script_events = [
        (report(0, 11, 4), "mouse press left 11,4 []"),
        (report(0, 11, 4, False), "mouse release left 11,4 []"),
        (report(32, 12, 4), "mouse drag left 12,4 []"),
        (report(35, 13, 5), "mouse move none 13,5 []"),
        (report(64, 0, 0), "mouse wheel-up none 0,0 []"),
        (report(65, 0, 0), "mouse wheel-down none 0,0 []"),
        (report(66, 1, 1), "mouse wheel-left none 1,1 []"),
        (report(2, 2, 2), "mouse press right 2,2 []"),
        (report(1, 2, 2), "mouse press middle 2,2 []"),
        (report(20, 3, 3), "mouse press left 3,3 [shift+ctrl]"),
        (report(8, 3, 3), "mouse press left 3,3 [alt]"),
        ("a", "key a"),
        # garbled reports are dropped and the next key still comes
        ("\x1b[<0;x;5M" + "b", "key b"),
        ("\x1b[<0;12M" + "c", "key c"),
        ("\x1b[<0;0;5M" + "d", "key d"),
        ("\x1b[<9;1;1Q" + "e", "key e"),
        ("\x1b[<0;1;1;1M" + "f", "key f"),
        ("\x1b[<0;99999999;1M" + "g", "key g"),
    ]
    for data, _ in script_events:
        t.send(data)
        t.pump(0.06)
    # one that is cut short, then a key
    t.send("\x1b[<0;1")
    t.settle(0.2, 2)
    t.send("h")
    t.pump(0.1)
    t.send("q")
    t.wait()
    text = t.screen.text()
    want = [w for _, w in script_events if w] + ["key h"]
    where, ordered = 0, True
    for line in want:
        found = text.find(line + "\n", where) if line != want[-1] else text.find(line, where)
        if found < 0:
            ordered = False
            break
        where = found + len(line)
    check("each report is a map with action, button, cell from 0 and mods; keys stay strings", ordered, text)
    check("a garbled or cut-short report is dropped, never typed, and the key after it comes",
          "key ;" not in text and "key <" not in text and "key M" not in text and "key 9" not in text, text)
    check("the mouse is given back when the screen ends", back(t) and t.status == 0, state(t))
    t.close()

    t = start(events % '"motion"')
    check('term.mouse("motion") asks for every movement', t.expect("ready") and t.mouse_modes() == MOTION, state(t))
    t.send(report(35, 4, 5) + "q")
    t.wait()
    check("movement with no button is a move", "mouse move none 4,5 []" in t.screen.text() and back(t), state(t))
    t.close()

    # ----------------------------------------- not asked: nothing changes
    t = start(events.replace("    term.mouse(%s)\n", ""))
    check("a screen that does not ask has no mouse", t.expect("ready") and t.mouse_modes() == [], state(t))
    t.send(report(0, 5, 5) + report(0, 5, 5, False) + "a")
    t.pump(0.2)
    t.send("q")
    t.wait()
    text = t.screen.text()
    check("a stray report is no key and no event", "key a" in text and "mouse" not in text and "key <" not in text and "key [" not in text, text)
    t.close()

    t = start('print("${term.readKey(0.3)}\\n")')
    t.send(report(0, 5, 5))
    t.wait()
    check("outside a screen a report is dropped too", "null" in t.screen.text() or t.status == 0, state(t))
    t.close()

    t = start('try { term.mouse(true) } catch (e) { print("${e.message}\\n") }\ntry { term.mouse("sideways") } catch (e) { print("${e.message}\\n") }')
    t.wait()
    check("term.mouse outside a screen is an error; a wrong mode is too",
          "term.mouse needs a screen" in t.screen.text() and "the mode is" in t.screen.text(), state(t))
    t.close()

    # ----------------------------------------- the mouse is given back, however it ends
    def ends(label, body, how):
        t = start("term.screen(fn() {\n    term.mouse(true)\n    term.write(\"ready\")\n%s\n})\nprint(\"after\")" % body)
        on = t.expect("ready") and t.mouse_modes() == ON
        how(t)
        t.wait()
        check(label, on and back(t), state(t))
        t.close()

    ends("Ctrl-C", "    term.readKey()", lambda t: t.send("\x03"))
    ends("an error", "    term.readKey()\n    error(\"boom\")", lambda t: t.send("x"))
    ends("exit", "    term.readKey()\n    exit(3)", lambda t: t.send("x"))
    ends("SIGHUP", "    term.readKey()", lambda t: os.killpg(t.group(), signal.SIGHUP))
    ends("SIGTERM", "    term.readKey()", lambda t: os.killpg(t.group(), signal.SIGTERM))
    ends("a loop that ignores keys", "    while (true) { term.readKey(0.05) }", lambda t: os.killpg(t.group(), signal.SIGHUP))

    t = start('''
term.screen(fn() {
    term.mouse("motion")
    term.screen(fn() {
        term.mouse(true)
        term.write("inner")
        term.readKey()
    })
    term.write("outer")
    term.readKey()
})
''')
    check("an inner screen has its own mode", t.expect("inner") and t.mouse_modes() == ON, state(t))
    t.send("x")
    check("and gives the outer one back as it found it", t.expect("outer") and t.mouse_modes() == MOTION, state(t))
    t.send("x")
    t.wait()
    check("the last screen turns it all off", back(t), state(t))
    t.close()

    # a line read inside a screen must not receive reports as text
    t = start('''
term.screen(fn() {
    term.mouse(true)
    term.write("ready")
    term.readKey()
    var line = input("name: ")
    term.write("got [${line}]")
    term.readKey()
})
''')
    t.expect("ready")
    t.send("x")
    t.settle(0.3, 3)
    check("while a line is read the mouse is off", t.mouse_modes() == [], state(t))
    t.send("ab\r")
    t.expect("got [ab]")
    t.settle(0.3, 3)
    check("and on again after it", t.mouse_modes() == ON, state(t))
    t.send("x")
    t.wait()
    t.close()

    # ----------------------------------------- ui.caps().mouse
    caps = 'print("${ui.caps().mouse}\\n")'
    for term_name, level, want in (("xterm-256color", "screen", "true"), ("xterm-kitty", "", "true"), ("linux", "screen", "false"),
                                   ("dumb", "", "false"), ("xterm-256color", "text", "false")):
        env = {"TERM": term_name}
        if level:
            env["DKSH_TERM_LEVEL"] = level
        t = start(caps, **env)
        t.wait()
        check("caps.mouse on %s at level %s is %s" % (term_name, level or "auto", want), want in t.screen.text(), state(t))
        t.close()

    # ----------------------------------------- the widgets
    for label, env in (("graphics", {}), ("screen", {"DKSH_TERM_LEVEL": "screen"})):
        menu = 'var i = ui.menu(["apple", "banana", "cherry"], {title: "Fruit"})\nprint("chose", i)'
        t = start(menu, **env)
        t.expect("banana")
        check(label + ": the menu asks for the mouse", t.mouse_modes() == ON, state(t))
        x, y = t.find("banana")
        click(t, x + 1, y)
        t.send("\r")
        t.wait()
        check(label + ": a click chooses a menu item", "chose 1" in t.screen.text() and back(t), state(t))
        t.close()

        t = start(menu, **env)
        t.expect("banana")
        x, y = t.find("cherry")
        double_click(t, x + 1, y)
        t.wait()
        check(label + ": a double click takes it", "chose 2" in t.screen.text() and back(t), state(t))
        t.close()

        t = start(menu, **env)
        t.expect("banana")
        x, y = t.find("apple")
        click(t, x + 1, y)
        time.sleep(0.6)
        click(t, x + 1, y)
        t.send("\x1b")
        t.wait()
        check(label + ": two slow clicks are not a double click", "chose null" in t.screen.text() and back(t), state(t))
        t.close()

        t = start(menu, **env)
        t.expect("banana")
        x, y = t.find("banana")
        t.send(report(65, x, y) + report(65, x, y) + report(65, x, y) + "\r")
        t.wait()
        check(label + ": the wheel moves the choice", "chose 2" in t.screen.text(), state(t))
        t.close()

        ask = 'print("answer", ui.confirm("Go on?"))'
        t = start(ask, **env)
        t.expect("Go on?")
        t.expect("Yes")
        x, y = t.find("Yes")
        click(t, x + 3, y)
        t.wait()
        check(label + ": a click on Yes", "answer true" in t.screen.text() and back(t), state(t))
        t.close()
        t = start(ask, **env)
        t.expect("Go on?")
        t.expect("No")
        x, y = t.find("No")
        click(t, x + 2, y)
        t.wait()
        check(label + ": a click on No", "answer false" in t.screen.text() and back(t), state(t))
        t.close()

        view = 'ui.view(text.join(map(text.split(text.trim($(seq 100)), "\\n"), n => "line ${n}"), "\\n"), {title: "Log"})\nprint("done")'
        t = start(view, **env)
        t.expect("line 1")
        top = re.search(r"\bline 1\b", t.screen.text()) is not None
        t.send(report(65, 10, 5) * 3)
        t.settle(0.4, 3)
        scrolled = re.search(r"\bline 1\b", t.screen.text()) is None and "line 10" in t.screen.text()
        check(label + ": the wheel scrolls a view", top and scrolled, state(t))
        t.send("q")
        t.wait()
        check(label + ": and it ends cleanly", "done" in t.screen.text() and back(t), state(t))
        t.close()

    # ----------------------------------------- hit-testing and the helpers, without a terminal
    p = subprocess.run([DKSH, "-c", '''
var press = fn(x, y) { return {type: "mouse", action: "press", button: "left", x: x, y: y, mods: []} }
var box = {x: 2, y: 1, width: 4, height: 3}
print("${ui.hit(box, 2, 1)} ${ui.hit(box, 5, 3)} ${ui.hit(box, 6, 1)} ${ui.hit(box, 2, 4)} ${ui.hit(box, 1, 1)} ${ui.hit(null, 99, 99)}\\n")
print("${ui.rowAt({x: 0, y: 2, width: 10, height: 5}, 10, 4, 4)} ${ui.rowAt({x: 0, y: 2, width: 10, height: 5}, 10, 4, 7)} ${ui.rowAt({x: 0, y: 2, width: 10, height: 5}, 10, 10, 4)}\\n")
var clicks = ui.clicks()
print("${clicks.feed(press(1, 1))} ${clicks.feed(press(1, 1))} ${clicks.feed(press(1, 1))} ${clicks.feed(press(2, 1))}\\n")
print("${clicks.feed({type: "mouse", action: "release", button: "left", x: 2, y: 1, mods: []})} ${clicks.feed("a")}\\n")
var slow = ui.clicks({interval: 0.0})
print("${slow.feed(press(1, 1))} ${slow.feed(press(1, 1))}\\n")
var d = ui.drag()
var at = fn(action, x, y) { return {type: "mouse", action: action, button: "left", x: x, y: y, mods: []} }
print("${d.feed(at("drag", 1, 1))}\\n")
var s = d.feed(at("press", 2, 3))
var m = d.feed(at("drag", 5, 1))
var e = d.feed(at("release", 6, 1))
print("${s.state} ${m.state} ${m.dx} ${m.dy} ${e.state} ${e.fromX} ${e.fromY} ${d.feed(at("drag", 7, 7))}\\n")
try { ui.clicks({speed: 1}) } catch (err) { print("${err.message}\\n") }
'''], env=dict(ENV, DKSH_TERM_LEVEL="text"), capture_output=True, text=True, timeout=30)
    want = ["true true false false false true", "12 null null", "1 2 3 1", "null null", "1 1", "null",
            "start move 3 -2 end 2 3 null", "ui.clicks: unknown setting `speed`"]
    check("ui.hit, ui.rowAt, ui.clicks and ui.drag", p.stdout.splitlines() == want, (p.stdout, p.stderr))

    # ----------------------------------------- ui.run: the mouse, hover, bursts, animations
    app = '''
var log = []
var moves = 0
var c = ui.canvas({level: ui.level("")})
ui.layer(c, "main", {x: 0, y: 0, width: 40, height: 3})
ui.run({canvas: c, hover: %s,
    draw: fn(full) { ui.put(c, "main", 0, 0, "moves ${moves}") },
    mouse: fn(e) {
        if (e.action == "move") { moves += 1 }
        if (e.action == "press") { list.push(log, "${e.button}@${e.x},${e.y}") }
        if (e.action == "wheel-down") { return {quit: "wheel"} }
    },
    key: fn(k) { if (k == "q") { return "quit" } }})
print("${text.join(log, " ")} moves ${moves}\\n")
'''
    t = start(app % "true")
    t.expect("moves 0")
    check("ui.run asks for the mouse when the app has `mouse`, and for movement with `hover`", t.mouse_modes() == MOTION, state(t))
    burst = "".join(report(35, 5 + i % 20, 3 + i % 5) for i in range(300))
    t.send(burst)
    t.settle(0.5, 4)
    click(t, 7, 2)
    t.send("q")
    t.wait()
    out = t.screen.text()
    m = re.search(r"left@7,2 moves (\d+)", out)
    check("a burst of movements reaches the program as a few, and the click and key after it do too",
          m is not None and 1 <= int(m.group(1)) < 150 and back(t), (out, state(t)))
    t.close()

    t = start(app % "false")
    t.expect("moves 0")
    check("without `hover` only presses, releases and drags are asked for", t.mouse_modes() == ON, state(t))
    t.send(report(65, 1, 1))
    t.wait()
    check("an app can end with {quit: value} from the mouse", back(t) and t.status == 0, state(t))
    t.close()

    t = start('ui.run({draw: fn(full) { }, key: fn(k) { return "quit" }})\nprint("no mouse asked")')
    t.settle(0.5, 3)
    asked = t.mouse_modes()
    t.send("x")
    t.wait()
    check("a program with no `mouse` function never asks for the mouse", asked == [] and "no mouse asked" in t.screen.text(), state(t))
    t.close()

    anim = '''
var c = ui.canvas({level: ui.level("")})
ui.layer(c, "main", {x: 0, y: 0, width: 20, height: 2})
var a = ui.animation(["<A>", "<B>", "<C>"], {fps: 10})
var once = ui.animation(["1", "2", "3"], {fps: 20, loop: false})
ui.run({canvas: c, fps: 20, animations: [a, once],
    draw: fn(full) { ui.put(c, "main", 0, 0, ui.frameOf(a) + " " + ui.frameOf(once) + " " + str(once.done)) },
    key: fn(k) { if (k == "q") { return "quit" } }})
'''
    t = start(anim)
    seen, end = set(), time.time() + 3.0
    while time.time() < end and len(seen) < 3:
        t.pump(0.05)
        m = re.search(r"<([ABC])>", t.screen.text())
        if m:
            seen.add(m.group(1))
    check("ui.run moves the animations in `animations` by itself, in order", seen == {"A", "B", "C"}, (seen, state(t)))
    t.settle(0.4, 2)
    check("an animation that does not loop stops on its last frame", "3 true" in t.screen.text(), state(t))
    t.send("q")
    t.wait()
    t.close()

    p = subprocess.run([DKSH, "-c", 'var a = ui.animation(["a"])\nui.run({animations: [a]})'], env=dict(ENV, DKSH_TERM_LEVEL="text"), capture_output=True, text=True, timeout=30)
    check("animations without fps is an error", p.returncode != 0 and "need `fps`" in p.stderr, (p.stdout, p.stderr))
    p = subprocess.run([DKSH, "-c", 'ui.animation([])'], env=dict(ENV, DKSH_TERM_LEVEL="text"), capture_output=True, text=True, timeout=30)
    check("an animation with no frames is an error", p.returncode != 0 and "at least one frame" in p.stderr, (p.stdout, p.stderr))
    p = subprocess.run([DKSH, "-c", '''
var a = ui.animation(["x", "y", "z"], {fps: 2})
var seen = []
for (i in 0..8) { list.push(seen, ui.frameOf(a)); ui.advance(a, 0.25) }
print("${text.join(seen, "")}\\n")
var b = ui.animation(["x", "y"], {fps: 1, loop: false})
ui.advance(b, 10)
print("${ui.frameOf(b)} ${b.done}\\n")
'''], env=dict(ENV, DKSH_TERM_LEVEL="text"), capture_output=True, text=True, timeout=30)
    check("frames follow the time: wrapping and stopping", p.stdout.splitlines() == ["xxyyzzxx", "y true"], (p.stdout, p.stderr))

    # ----------------------------------------- the spinner
    p = subprocess.run([DKSH, "-c", 'ui.spinner("Loading")\nui.spinner("Loading")\nui.spinner("Loading", {done: true})\nui.spinner("Next")\nui.spinner("Next", {done: "all good"})'],
                       env=dict(ENV, DKSH_TERM_LEVEL="text"), capture_output=True, text=True, timeout=30)
    check("the spinner at the text level: a line, and a line when done",
          p.stdout.splitlines() == ["Loading...", "Loading: done", "Next...", "Next: all good"], (p.stdout, p.stderr))
    t = start('for (i in 0..12) {\n    ui.spinner("Working")\n    sleep(0.05)\n}\nui.spinner("Working", {done: true})\nprint("end")')
    t.wait()
    raw = t.raw.decode(errors="replace")
    frames = set(re.findall(r"([⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏]) Working", raw))
    check("the spinner on a terminal turns on one line and ends with a check mark", len(frames) >= 2 and "✓ Working" in t.screen.text() and "end" in t.screen.text(), (frames, state(t)))
    check("and leaves no mouse or screen mode behind", back(t), state(t))
    t.close()

    # ----------------------------------------- the programs that use it
    # the help browser
    for label, env in (("graphics", {}), ("screen", {"DKSH_TERM_LEVEL": "screen"})):
        t = Terminal([DKSH, "-c", "help"], env=dict(ENV, **env), cwd=HOME, rows=30, cols=100)
        t.expect("Topics")
        t.expect("modes")
        t.settle(0.3, 3)
        check(label + ": the help browser asks for the mouse", t.mouse_modes() == ON, state(t))
        x, y = t.find("modes", 30)
        click(t, x + 1, y)
        check(label + ": a click on a topic shows it", t.expect("Command mode, expression mode"), state(t))
        x, y = t.find("Getting started", 30)
        click(t, x + 2, y)
        check(label + ": a click on a category heading shows its page", t.expect("(category)"), state(t))
        x, y = t.find("Entries")
        click(t, x + 2, y)
        check(label + ": a click on the page moves the keys there", t.expect("j/k space/b"), state(t))
        t.send(report(65, 2, 5))
        check(label + ": the wheel over the list moves the choice three topics", t.expect("Command mode, expression mode"), state(t))
        t.send("q")
        t.wait()
        check(label + ": and leaves the terminal clean", back(t), state(t))
        t.close()

    # the history picker, from an interactive shell
    os.makedirs(HOME + "/state/dksh", exist_ok=True)
    seed = ["echo one", "ls /tmp", "git status", "echo four", "cd /", "ls -l", "echo seven"]
    open(HOME + "/state/dksh/history", "w").write("\n".join(seed) + "\n")
    t = Terminal([DKSH], env=dict(ENV, PS1="PS> "), cwd=HOME, rows=24, cols=80)
    t.settle(0.8, 3)
    t.send("history --pick\r")
    t.expect("dksh history")
    t.expect("git status")
    t.settle(0.3, 3)
    check("the history picker asks for the mouse", t.mouse_modes() == ON, state(t))
    x, y = t.find("git status")
    click(t, x + 2, y)
    t.settle(0.5, 3)
    check("a click on a line picks it: the command is on the prompt line", "PS> git status" in t.screen.text() and t.mouse_modes() == [], state(t))
    t.send("\x03")
    t.close()

    # ----------------------------------------- the example
    example = os.path.join(ROOT, "examples/ui-mouse/mouse.dksh")
    for label, env in (("screen", {"DKSH_TERM_LEVEL": "screen"}), ("graphics", {})):
        t = start("", path=example, rows=24, cols=80, **env)
        t.expect("paint")
        t.settle(0.4, 3)
        check(label + ": paint draws a grid and asks for the mouse", " ." in t.screen.text() and t.mouse_modes() == ON, state(t))
        # the cell at column 5, row 3 of the grid: two columns wide, from (2, 2)
        gx, gy = 2 + 2 * 5, 2 + 3

        def row(y):
            return "".join(t.screen.cells[y])

        def away():
            # the keyboard cursor is drawn over the cell it is on: move it off
            t.send("k")
            t.settle(0.25, 2)

        before = row(gy)[gx:gx + 2]
        click(t, gx, gy)
        away()
        painted = row(gy)[gx:gx + 2]
        check(label + ": a left click paints a cell (%r then %r)" % (before, painted), before == " ." and painted == "  ", state(t))
        click(t, gx, gy, code=2)
        away()
        check(label + ": a right click erases it", row(gy)[gx:gx + 2] == " .", state(t))
        t.send(report(0, gx, gy) + report(32, gx + 2, gy) + report(32, gx + 4, gy) + report(0, gx + 4, gy, False))
        t.settle(0.4, 3)
        away()
        check(label + ": dragging paints a run of cells", row(gy)[gx:gx + 6] == "      ", state(t))
        # two quick clicks on another row fill it
        both = report(0, gx, gy + 2) + report(0, gx, gy + 2, False)
        t.send(both + both)
        t.settle(0.4, 3)
        away()
        check(label + ": a double click fills the row", row(gy + 2)[2:2 + 48] == " " * 48, state(t))
        # the keyboard does the same
        t.send("c")
        t.settle(0.3, 2)
        check(label + ": c clears the grid", row(gy)[gx:gx + 2] == " ." and row(gy + 2)[2:6] == " . .", state(t))
        click(t, 2 + 2 * 3, 2 + 1)
        t.send("cll j")
        t.settle(0.4, 3)
        check(label + ": the keys move the cursor and space paints (at column 5, row 1)", row(2 + 1)[2 + 10:2 + 12] == "  " and row(2 + 1)[2 + 8:2 + 10] == " .", state(t))
        # the spinner turns by itself
        seen = set()
        end = time.time() + 3.0
        while time.time() < end and len(seen) < 3:
            t.pump(0.05)
            title = "".join(t.screen.cells[0])
            seen.add(title[2 + 2 * 24 - 2:2 + 2 * 24])
        check(label + ": the spinner turns (saw %s)" % sorted(seen), len(seen) >= 2 or label == "graphics", state(t))
        if label == "graphics":
            check("graphics: the spinner is a picture", len(t.screen.pictures) > 0, len(t.screen.pictures))
        t.send("q")
        t.wait()
        check(label + ": q ends it and the terminal is clean", back(t) and t.status == 0, state(t))
        t.close()

    p = subprocess.run([DKSH, example], env=dict(ENV, DKSH_TERM_LEVEL="text"), capture_output=True, text=True, timeout=30, input="")
    check("paint at the text level prints the grid", p.returncode == 0 and ". " in p.stdout and "paint" in p.stdout, (p.stdout[:200], p.stderr))
finally:
    shutil.rmtree(HOME, ignore_errors=True)

print("\nmouse tests: %d failed" % len(failures))
sys.exit(1 if failures else 0)
