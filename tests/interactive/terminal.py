#!/usr/bin/env python3
"""The terminal features (term, ui, graphics, full-screen help, history search)
driven through a pty with a small fake terminal.

    python3 tests/interactive/terminal.py ./zig-out/usr/bin/dksh
"""
import resource
resource.setrlimit(resource.RLIMIT_CORE, (0, 0))  # SIGQUIT tests must not leave core files (258 MB on OpenBSD)
import base64
import re
import os, shutil, signal, struct, subprocess, sys, tempfile, time

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from vterm import Terminal, QUERY

DKSH = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "zig-out/usr/bin/dksh")
HOME = os.path.realpath(tempfile.mkdtemp(prefix="dksh-term-"))
ENV = {
    "PATH": "/usr/bin:/bin", "HOME": HOME, "TERM": "xterm-kitty", "LANG": "C.UTF-8",
    "PS1": "\\W > ", "XDG_STATE_HOME": HOME + "/state", "DKSH_SYSCONFDIR": HOME + "/no-system-config", "XDG_CONFIG_HOME": HOME + "/config",
}
# A PATH with no `less`: a long help page is then printed, not paged.
NOBIN = HOME + "/nobin"
os.makedirs(NOBIN, exist_ok=True)
PNG = bytes.fromhex(
    "89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c4890000000d"
    "4944415478da63f8cfc0f01f0005050101a52dd3600000000049454e44ae426082")
open(HOME + "/dot.png", "wb").write(PNG)

passed = failed = 0
failures = []
number = 0


def check(name, ok, detail=""):
    global passed, failed
    if ok:
        passed += 1
    else:
        failed += 1
        failures.append(name)
        print("FAIL", name)
        if detail:
            print("    " + str(detail)[-2000:].replace("\n", "\n    "))


# What the terminal is described by: a compiled terminfo database. FreeBSD's base system has none (it uses
# termcap), so a TERM that needs its description (linux and vt100 have no alternate screen) is not tested there.
TERMINFO_DIRS = ["/etc/terminfo", "/lib/terminfo", "/usr/share/terminfo", "/usr/lib/terminfo", "/usr/local/share/terminfo", "/usr/pkg/share/terminfo"]
HAS_TERMINFO = any(os.path.exists(d + "/l/linux") or os.path.exists(d + "/6c/linux") for d in TERMINFO_DIRS) or os.path.exists("/usr/share/misc/terminfo.cdb")  # NetBSD keeps them in one file
skipped = []


def skip(name, why):
    skipped.append(name)
    print("skip %s: %s" % (name, why))


def script(text):
    global number
    number += 1
    path = "%s/s%d.dksh" % (HOME, number)
    open(path, "w").write(text)
    return path


def start(text, env=None, args=(), **kw):
    e = dict(ENV)
    e.update(env or {})
    return Terminal([DKSH, *args, script(text)], env=e, cwd=HOME, **kw)


def restored(t):
    return t.modes() == (True, True) and t.screen.alt is None and t.screen.cursor


def state(t):
    return "modes=%s alt=%s cursor=%s status=%s\n%s\nraw=%r" % (
        t.modes(), t.screen.alt is not None, t.screen.cursor, t.status, t.screen.text(), t.raw[-600:])


# ------------------------------------------------------------- not a terminal

def piped(text, **env):
    e = dict(ENV)
    e.update(env)
    return subprocess.run([DKSH, script(text)], env=e, cwd=HOME, capture_output=True,
                          stdin=subprocess.DEVNULL, timeout=20, start_new_session=True)


p = piped('''
print("${term.isTerminal()} ${term.hasGraphics()} ${term.readKey(0)}\\n")
term.clear()
term.moveTo(1, 1)
term.cursor(false)
term.deleteImages()
ui.box({width: 10, height: 3, title: "x"})
ui.label({text: "x"})
ui.list({items: ["a"], height: 2})
ui.status("x")
ui.progress({value: 0.5})
var r = ui.text({text: "a\\nb", width: 5, height: 1})
print("${r.lines}\\n")
term.write(term.style("plain", {fg: "red", bold: true}) + "\\n")
print("${term.size().columns}\\n")
''')
check("piped: the widgets write plain lines and nothing that moves a cursor",
      p.stdout == b"false false null\n-- x --\nx\n> a\nx\n50%\na\nb\n2\nplain\n80\n" and p.stderr == b"", (p.stdout, p.stderr))
p = piped('term.screen(fn() { })')
check("piped: term.screen says it needs a terminal",
      p.returncode != 0 and b"needs a terminal" in p.stderr and b"\x1b" not in p.stdout, p.stderr)
for call, out in [('print("${ui.menu(["a"])}\\n")', b"1) a\nChoose [1]: null\n"), ('print("${ui.confirm("?")}\\n")', b"? [y/N] false\n"),
                  ('print("${ui.input("?")}\\n")', b"?: null\n"), ('ui.view("x")', b"x\n")]:
    p = piped(call)
    check("piped: %s asks on a line and gives the default" % call, p.returncode == 0 and p.stdout == out
          and (b"no input to answer with" in p.stderr or call.startswith("ui.view")) and b"\x1b" not in p.stdout, (p.stdout, p.stderr))
p = piped('term.image(file.read("dot.png"))')
check("piped: term.image refuses", p.returncode != 0 and b"no Kitty graphics" in p.stderr and p.stdout == b"", p.stderr)
p = piped("help\nhelp cd")
check("piped: help is text", p.returncode == 0 and b"\x1b" not in p.stdout and b"cd [-L|-P [-e]] [DIR]" in p.stdout, p.stdout[:300])

# ------------------------------------------------------------------ detection

SHOW = 'print("graphics ${term.hasGraphics()} ${term.hasGraphics()}\\n")'
for kind, want in (("yes", "true"), ("no", "false"), ("silent", "false")):
    t0 = time.time()
    t = start(SHOW, graphics=kind)
    code = t.wait()
    took = time.time() - t0
    check("detection %s" % kind, code == 0 and "graphics %s %s" % (want, want) in t.screen.text() and restored(t), state(t))
    check("detection %s asks once" % kind, t.raw.count(QUERY) == 1, t.raw)
    check("detection %s is bounded" % kind, took < 3, took)
    check("detection %s echoes no answer" % kind, "OK" not in t.screen.text() and "62;4c" not in t.screen.text(), state(t))
    t.close()

for name in ("dumb", "linux", ""):
    t = start(SHOW, env={"TERM": name})
    t.wait()
    check("TERM=%r is not asked" % name, QUERY not in t.raw and "graphics false false" in t.screen.text(), state(t))
    t.close()

t = start(SHOW + '\nvar a = input()\nprint("line ${a}\\n")')
t.extra_before_answer = b"hello\r"
t.wait()
check("a line typed during detection is not lost", "line hello" in t.screen.text(), state(t))
t.close()

t = start(SHOW + '\nvar k = [term.readKey(2), term.readKey(2), term.readKey(2)]\nprint("keys ${text.join(k, ",")}\\n")', graphics="silent")
t.extra_before_answer = b"ab\x1b[A"
t.wait()
check("keys typed while a silent terminal is waited for are kept", "keys a,b,up" in t.screen.text(), state(t))
t.close()

# ----------------------------------------------------------------------- keys

KEYS = '''
term.screen(fn() {
    var got = []
    term.write("ready")
    while (true) {
        var k = term.readKey()
        if (k == "q") { break }
        list.push(got, k)
    }
    file.write("keys.txt", text.join(got, " "))
})
'''
t = start(KEYS)
t.expect("ready")
for seq in ["a", "é", "\r", "\t", "\x1b[Z", "\x7f", "\x1b[3~", "\x1b[2~", "\x1b[A", "\x1b[B", "\x1b[C", "\x1b[D",
            "\x1b[H", "\x1b[F", "\x1b[5~", "\x1b[6~", "\x1bOP", "\x1b[24~", "\x01", "\x1bx", "\x1b[1;5C",
            "\x1b_Gi=31;OK\x1b\\", "\x1b[?62c", " "]:
    t.send(seq)
    t.settle(0.08)
t.send("\x1b")
t.settle(0.3)
t.send("q")
code = t.wait()
got = open(HOME + "/keys.txt").read() if os.path.exists(HOME + "/keys.txt") else ""
want = ("a é enter tab shift-tab backspace delete insert up down right left home end pageup pagedown "
        "f1 f12 ctrl-a alt-x ctrl-right   escape")
check("key names, and replies are not keys", code == 0 and got == want, repr(got))
t.close()

t = start('term.screen(fn() { var k = term.readKey(0.2)\n file.write("to.txt", str(k)) })')
t.wait()
check("readKey times out with null", open(HOME + "/to.txt").read() == "null", state(t))
t.close()

# ------------------------------------------------- the terminal is put back

t = start('var r = term.screen(fn() { term.write("inside")\n term.readKey()\n return 7 })\nprint("result ${r}\\n")')
check("screen is entered", t.expect("inside") and t.screen.alt is not None and not t.screen.cursor
      and t.modes() == (False, False), state(t))
t.send("x")
code = t.wait()
check("restored after return", code == 0 and restored(t) and "result 7" in t.screen.text(), state(t))
t.close()

for label, body, code_wanted, text in [
    ("error", 'error("boom")', 1, "boom"),
    ("exit", "exit(3)", 3, ""),
    ("exec", "exec echo replaced", 0, "replaced"),
    ("failed command", "false", 1, ""),
]:
    t = start('term.screen(fn() {\n %s \n})' % body)
    code = t.wait()
    check("restored after %s" % label, code == code_wanted and restored(t) and text in t.screen.text(), state(t))
    t.close()

t = start('''
try { term.screen(fn() { term.screen(fn() { error("deep") }) }) } catch (e) { print("caught ${e.message}\\n") }
term.screen(fn() { term.write("again")
 term.readKey() })
print("done\\n")
''')
check("restored after a caught error, and usable again", t.expect("again") and t.screen.alt is not None
      and "caught deep" in "".join("".join(r) for r in t.screen.main), state(t))
t.send("x")
t.wait()
check("restored after nested screens", restored(t) and "done" in t.screen.text(), state(t))
t.close()

LOOPS = {
    "waiting for a key": 'term.readKey()',
    "a busy loop": 'var i = 0\n while (true) { i++ }',
    "an empty loop": 'while (true) { }',
    "sleep": 'sleep(30)',
    "a command": 'sleep 30',
}
for label, body in LOOPS.items():
    t = start('''
defer print("deferred\\n")
trap("EXIT", fn(sig) { print("exit-trap\\n") })
term.screen(fn() { term.write("busy")
 %s
 print("not reached") })
''' % body)
    t.expect("busy")
    t.settle(0.3)
    t.send("\x03")
    code = t.wait()
    out = t.screen.text()
    check("Ctrl-C during %s" % label,
          code in (130, -2) and restored(t) and "not reached" not in out, state(t))
    if label != "a command":
        check("Ctrl-C during %s runs defer and the EXIT trap" % label, "deferred" in out and "exit-trap" in out, state(t))
    t.close()

for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGQUIT, signal.SIGINT, signal.SIGUSR1, signal.SIGALRM):
    for label, body in (("a key", "term.readKey()"), ("a loop", "while (true) { var x = 1 }")):
        t = start('term.screen(fn() { term.write("busy")\n %s })' % body)
        t.expect("busy")
        t.settle(0.2)
        os.kill(t.pid, sig)
        code = t.wait()
        want = (130, -2) if sig == signal.SIGINT else (-int(sig),)
        check("restored on %s while on %s" % (sig.name, label), code in want and restored(t), state(t))
        t.close()

t = start('term.write("busy")\nvar k = term.readKey()\nprint("key ${k}\\n")')
t.expect("busy")
t.settle(0.2)
os.kill(t.pid, signal.SIGTERM)
code = t.wait()
check("restored on SIGTERM during readKey with no screen", code == -15 and restored(t), state(t))
t.close()

t = start('''
trap("TERM", fn(sig) { print("trapped\\n")
 exit(5) })
term.screen(fn() { term.write("busy")
 term.readKey() })
''')
t.expect("busy")
t.settle(0.2)
os.kill(t.pid, signal.SIGTERM)
code = t.wait()
check("a script's own TERM trap runs and the screen is left", code == 5 and restored(t) and b"trapped" in t.raw, state(t))
t.close()

SUSPEND = '''
term.screen(fn() { term.write("busy")
 var k = term.readKey()
 while (k == "resize") { term.clear()
  term.write("redrawn")
  k = term.readKey() }
 file.write("susp.txt", k) })
print("end\\n")
'''
t = Terminal([DKSH], env=dict(ENV), cwd=HOME)
t.expect("$")
t.settle()
t.send("%s %s\r" % (DKSH, script(SUSPEND)))
t.expect("busy")
t.settle(0.3)
t.send("\x1a")
t.expect("Stopped")
t.settle()
check("Ctrl-Z stops the script with the screen left", t.screen.alt is None and t.screen.cursor and "Stopped" in t.screen.text(), state(t))
t.send("fg\r")
check("fg sets the screen up again and asks for a redraw",
      t.expect("redrawn") and t.screen.alt is not None and t.modes() == (False, False), state(t))
t.send("z")
t.expect("end")
t.settle()
check("restored after suspend and resume", t.screen.alt is None and t.screen.cursor and "end" in t.screen.text()
      and open(HOME + "/susp.txt").read() == "z", state(t))
t.close()

t = start(SUSPEND)
t.expect("busy")
t.settle(0.2)
t.send("\x1a")
t.settle(0.5)
t.send("w")
code = t.wait()
check("Ctrl-Z with nothing to resume the script does not hang it", code == 0 and restored(t), state(t) + str(code))
t.close()

t = start('''
term.screen(fn() {
    stty echo icanon
    term.write("ready")
    file.write("k.txt", term.readKey(5) orelse "timeout")
})
''')
t.expect("ready")
t.settle(0.2)
t.send("y")
code = t.wait()
check("keys still arrive one at a time after a command changed the modes", open(HOME + "/k.txt").read() == "y" and restored(t), state(t))
t.close()

t = start('''
term.screen(fn() {
    try { ui.menu(["a"]) } catch (e) { }
    term.write("outer")
    term.readKey()
})
''')
t.expect("a")
t.send("\r")
check("a widget inside a screen leaves the outer screen up", t.expect("outer") and t.screen.alt is not None, state(t))
t.send("x")
t.wait()
t.close()

t = start('''
fn gen() {
    yield 1
    term.screen(fn() { term.write("in-producer")
     term.readKey() })
    yield 2
}
trap("EXIT", fn(sig) { print("exit-trap\\n") })
for (x in gen()) { print("got ${x}") }
print("not reached")
''')
t.expect("in-producer")
t.settle(0.2)
t.send("\x03")
code = t.wait()
check("Ctrl-C with a screen inside a producer", restored(t) and code == 130 and "exit-trap" in t.screen.text()
      and "not reached" not in t.screen.text(), state(t))
t.close()

t = start('''
fn gen() {
    term.screen(fn() { term.write("x")
     error("inside producer") })
    yield 1
}
for (x in gen()) { }
''')
code = t.wait()
check("an error with a screen inside a producer", code == 1 and restored(t) and "inside producer" in t.screen.text(), state(t))
t.close()

t = start('''
fn gen() { yield 1
 yield 2 }
term.screen(fn() { for (x in gen()) { break } })
print("after\\n")
''')
code = t.wait()
check("a producer abandoned inside a screen", code == 0 and restored(t) and "after" in t.screen.text(), state(t))
t.close()

t = start('''
term.screen(fn() {
    term.write("busy")
    debug.breakpoint()
    var k = term.readKey()
    file.write("dbg.txt", k)
    term.write("back")
    term.readKey()
})
''', args=("--debug",))
check("the debugger stops before the script", t.expect("(dksh)"), state(t))
t.send("c\r")
check("debug.breakpoint() inside a screen stops", t.expect("debug.breakpoint():"), state(t))
t.settle(0.5)
check("the debugger prompt is on the normal screen, in line mode",
      t.screen.alt is None and t.screen.cursor and t.modes() == (True, True), state(t))
t.send("c\r")
check("the screen comes back after the debugger", t.expect("back") and t.screen.alt is not None
      and t.modes() == (False, False) and open(HOME + "/dbg.txt").read() == "resize", state(t))
t.send("x")
t.settle()
if "(dksh)" in t.screen.text():
    t.send("c\r")
t.wait()
check("restored after debugging", restored(t), state(t))
t.close()

t = start('''
var name = term.screen(fn() {
    term.write("name? ")
    return input()
})
print("hello ${name}\\n")
''')
t.expect("name?")
t.send("Ann\r")
code = t.wait()
check("input inside a screen", code == 0 and "hello Ann" in t.screen.text() and restored(t), state(t))
t.close()

# Typed while the screen still reads single keys: Enter must end the line all
# the same.
t = start('''
var name = term.screen(fn() {
    term.write("name? ")
    sleep(0.5)
    return input()
})
print("hello ${name}\\n")
''')
t.expect("name?")
t.send("Ann\r")
code = t.wait()
check("a line typed ahead of input() inside a screen", code == 0 and "hello Ann" in t.screen.text() and restored(t), state(t))
t.close()

# readPassword discards earlier input, so its prompt must come after that.
t = start('print("pw ${term.screen(fn() { return term.readPassword("word? ") })}\\n")')
t.expect("word?")
t.send("sesame\r")
code = t.wait()
check("an answer to the readPassword prompt inside a screen", code == 0 and "pw sesame" in t.screen.text() and restored(t), state(t))
t.close()

t = start('''
term.write("ready")
sleep(0.5)
var k = term.readKey(2)
sleep(0.5)
var line = input()
print("got ${k} ${line}\\n")
''')
t.expect("ready")
t.send("\r")
t.settle(0.1)
t.send("Bo\r")
code = t.wait()
check("Enter typed before readKey and input", code == 0 and "got enter Bo" in t.screen.text(), state(t))
t.close()

# ------------------------------------------------------------------ injection

EVIL = r'''
var evil = "a\e]0;PWNED\u{7}b\e[2Jc\u{9b}d\r\ne"
term.screen(fn() {
    ui.box({width: 40, height: 10, title: evil})
    ui.label({x: 1, y: 1, width: 30, text: evil})
    ui.list({x: 1, y: 2, width: 30, height: 2, items: [evil, "two"]})
    ui.text({x: 1, y: 4, width: 30, height: 3, text: evil})
    ui.status(evil)
    ui.progress({x: 1, y: 8, width: 30, value: 0.5, label: evil})
    term.moveTo(0, 12)
    term.write(evil)
    term.write(term.style(evil, {bold: true}))
    term.moveTo(0, 20)
    term.write("drawn")
    term.readKey()
})
ui.menu([evil], {title: evil})
ui.confirm(evil)
ui.input(evil, {value: evil})
ui.view(evil, {title: evil})
'''
t = start(EVIL)
t.expect("drawn")
for key in ("x", "\x1b", "n", "\x1b", "q"):
    t.settle(0.3)
    t.send(key)
code = t.wait()
bad = [s for s in (b"\x1b]0;", b"\x07", b"\x1b[2Jc", b"\xc2\x9b") if s in t.raw]
check("widgets draw no escape sequence from their strings", code == 0 and not bad and restored(t), (bad, state(t)))
t.close()

t = start('term.screen(fn() { ui.label({x: 70, width: 10, text: "日本語日本語日本語"})\n ui.label({y: 1, width: 6, text: "abcdefghij"})\n term.write("|")\n term.readKey() })')
t.expect("abcde…|")
first = t.screen.text().split("\n")[0]
check("text is cut to the width, wide characters counted", first.strip() == "日本語日…", repr(first))
t.send("x")
t.wait()
t.close()

# -------------------------------------------------------------------- widgets

t = start('var i = ui.menu(["apple", "banana", "cherry"], {title: "Fruit"})\nprint("chose ${i}\\n")')
# The title is drawn before the items, and a slow machine can be between the two: wait for each.
check("menu is drawn", t.expect("Fruit", 20) and t.expect("banana", 20) and t.expect("cherry", 20), state(t))
t.send("\x1b[B\x1b[B\x1b[B\x1b[A\r")
t.wait()
check("menu returns the chosen index", "chose 1" in t.screen.text() and restored(t), state(t))
t.close()
t = start('print("chose ${ui.menu(["a"])}\\n")')
t.expect("a")
t.send("\x1b")
t.wait()
check("Escape leaves a menu with null", "chose null" in t.screen.text(), state(t))
t.close()
for send, want in (("y", "true"), ("n", "false"), ("\r", "false"), ("\t\r", "true")):
    t = start('print("answer ${ui.confirm("Delete it?")}\\n")')
    t.expect("Delete it?")
    t.send(send)
    t.wait()
    check("confirm %r" % send, "answer %s" % want in t.screen.text(), state(t))
    t.close()
t = start('print("name [${ui.input("Name")}]")')
t.expect("Name")
t.send("Zoé x\x7f\x7f\r")
t.wait()
check("input edits and returns text", "name [Zoé]" in t.screen.text(), state(t))
t.close()
t = start('ui.view(text.join(map(text.split(text.trim($(seq 100)), "\\n"), n => "line ${n}"), "\\n"), {title: "Log"})\nprint("closed\\n")')
t.expect("line 1")
t.send("\x1b[F")
check("view scrolls to the end", t.expect("line 100"), state(t))
t.send("q")
t.wait()
check("view closes", "closed" in t.screen.text() and restored(t), state(t))
t.close()

for rows, cols in ((1, 1), (2, 5), (3, 12)):
    t = start('print("${ui.menu(["one", "two"], {title: "T"})}\\n")\nui.view("some text here")\nui.confirm("sure?")\nui.input("x")\nhelp', rows=rows, cols=cols)
    for key in ("\r", "q", "n", "\r", "\x1b"):
        t.settle(0.3)
        t.send(key)
    code = t.wait()
    check("widgets and help survive %dx%d" % (cols, rows), code == 0 and restored(t), state(t))
    t.close()

# ------------------------------------------------------------------- graphics

t = start('''
term.screen(fn() {
    var id = term.image(file.read("dot.png"), {columns: 4, rows: 2})
    term.placeImage(id, {columns: 2, z: -1, crop: {x: 0, y: 0, width: 1, height: 1}})
    var raw = term.image("\\u{1}\\u{2}\\u{3}", {format: "rgb", width: 1, height: 1, show: false})
    file.write("ids.txt", "${id} ${raw}")
    term.write("shown")
    term.readKey()
})
''')
t.expect("shown")
t.send("x")
code = t.wait()
ids = open(HOME + "/ids.txt").read().split()
pics = [p for p in t.screen.pictures if b"a=q" not in p]
check("pictures are sent with our own ids", code == 0 and len(ids) == 2 and ids[0] != ids[1]
      and any(b"a=T" in p and b"f=100" in p and ("i=" + ids[0]).encode() in p and b"c=4" in p for p in pics)
      and any(b"a=p" in p and b"z=-1" in p for p in pics)
      and any(b"f=24" in p and b"a=t" in p for p in pics), pics)
deletes = [p for p in pics if b"a=d" in p]
check("leaving the screen deletes those pictures and no others",
      len(deletes) == 2 and all(any(("i=" + i).encode() in p for p in deletes) for i in ids), deletes)
t.close()

t = start('var id = term.image(file.read("dot.png"))\nterm.deleteImage(id)\nterm.image(file.read("dot.png"))\nterm.deleteImages()')
code = t.wait()
check("deleteImage and deleteImages", code == 0 and sum(b"a=d" in p for p in t.screen.pictures) == 2, t.screen.pictures)
t.close()

for bad, why in (('term.image("hello")', "not PNG"), ('term.image("abc", {format: "rgb", width: 2, height: 2})', "bytes"),
                 ('term.image("abc", {format: "gif"})', "format"), ('term.image(file.read("dot.png"), {colums: 1})', "unknown setting"),
                 ('term.image(file.read("dot.png"), {columns: 0})', "start at 1"), ('term.placeImage("x")', "image id"),
                 ('ui.box({colour: 1})', "unknown setting"), ('term.style("x", {fg: "pink"})', "unknown color")):
    t = start(bad)
    code = t.wait()
    check("%s is refused" % bad, code != 0 and why in t.screen.text() and not any(b"a=T" in p for p in t.screen.pictures), state(t))
    t.close()
t = start('term.image(file.read("dot.png"))', graphics="no")
code = t.wait()
check("term.image without graphics raises", code != 0 and "no Kitty graphics" in t.screen.text() and not any(b"a=T" in p for p in t.screen.pictures), state(t))
t.close()


def commands(t):
    return [p for p in t.screen.pictures if b"a=q" not in p]


def keys(p):
    return dict(k.split(b"=", 1) for k in p[1:].split(b";")[0].split(b",") if b"=" in k)


def payload(p):
    return base64.b64decode(p.split(b";", 1)[1])


# Media. What the terminal takes away is made by dksh; a script's file stays.
# macOS keeps a shared memory name to 31 characters, so there "sharedMemory" is an error (docs/PORTING.md).
MAC = sys.platform == "darwin"
t = start('''
var a = term.image("${sys.scriptDir()}/dot.png", {medium: "file", start: 0, length: 10})
var b = term.image("dot.png", {medium: "file"})
var c = term.image(file.read("dot.png"), {medium: "tempFile"})
''' + ("" if MAC else '''var d = term.image(file.read("dot.png"), {medium: "sharedMemory"})
''') + '''print("sent\\n")
''')
code = t.wait()
media = [p for p in commands(t) if b"t=" in p]
kinds = {keys(p)[b"t"]: payload(p) for p in media}
check("file transfer names the file, absolute, with its slice", code == 0 and len(media) == (3 if MAC else 4)
      and payload(media[0]) == (HOME + "/dot.png").encode() and payload(media[1]) == (HOME + "/dot.png").encode()
      and keys(media[0]).get(b"S") == b"10", media or state(t))
temp = kinds.get(b"t", b"").decode()
shm = kinds.get(b"s", b"").decode()
check("a temporary file is dksh's own, in /tmp, with the marker",
      temp.startswith("/tmp/tty-graphics-protocol-dksh-"), kinds)
if MAC:
    t.close()
    t = start('term.image(file.read("dot.png"), {medium: "sharedMemory"})')
    code = t.wait()
    check("shared memory is refused on macOS, and says why", code != 0 and "31 characters" in t.screen.text(), state(t))
    check("what the terminal did not take is removed, and the script's file stays",
          temp and not os.path.exists(temp) and os.path.exists(HOME + "/dot.png"), temp)
else:
    check("shared memory is dksh's own object", shm.startswith("/tty-graphics-protocol-dksh-"), kinds)
    check("what the terminal did not take is removed, and the script's file stays",
          temp and shm and not os.path.exists(temp) and not os.path.exists("/dev/shm" + shm)
          and os.path.exists(HOME + "/dot.png"), (temp, shm))
t.close()

# Everything else a placement can say, and image numbers.
t = start('''
var base = term.image(file.read("dot.png"), {placement: 7, cellX: 2, cellY: 3})
var chosen = term.image(file.read("dot.png"), {number: 5, show: false})
term.placeImage({number: 5}, {placement: 2, relative: {image: base, placement: 7, columns: -1, rows: 2}})
term.placeImage(base, {virtual: true, columns: 3, rows: 2})
term.placeholder(base, {columns: 3, rows: 2})
term.deleteImage({number: 5})
print("\\n")
print("chosen ${chosen}\\n")
''')
code = t.wait()
pics = commands(t)
check("an image number gives the id the terminal chose", code == 0 and "chosen 905" in t.screen.text(), state(t))
check("offsets, relative and virtual placements are sent",
      any(keys(p).get(b"X") == b"2" and keys(p).get(b"Y") == b"3" and keys(p).get(b"p") == b"7" for p in pics)
      and any(keys(p).get(b"I") == b"5" and keys(p).get(b"H") == b"-1" and keys(p).get(b"V") == b"2" and keys(p).get(b"Q") == b"7" for p in pics)
      and any(keys(p).get(b"U") == b"1" for p in pics), pics)
check("placeholder cells are printed", t.raw.count("\U0010EEEE".encode()) == 6, t.raw)
t.close()

# Every way of deleting.
t = start('''
var id = term.image(file.read("dot.png"))
term.deleteImages({all: true, keep: true})
term.deleteImages({image: id, placement: 3})
term.deleteImages({image: {number: 4}})
term.deleteImages({cursor: true})
term.deleteImages({frames: id})
term.deleteImages({frames: id, frame: 2})
term.deleteImages({cell: [0, 1]})
term.deleteImages({cell: [2, 3], z: -4})
term.deleteImages({idRange: [5, 9]})
term.deleteImages({column: 0})
term.deleteImages({row: 6})
term.deleteImages({z: 8})
''')
code = t.wait()
got = [keys(p) for p in commands(t) if b"a=d" in p]
check("every delete form", code == 0 and [g.get(b"d") for g in got]
      == [b"a", b"I", b"N", b"C", b"F", b"F", b"P", b"Q", b"R", b"X", b"Y", b"Z"]
      and got[5].get(b"r") == b"2" and got[6].get(b"x") == b"1" and got[6].get(b"y") == b"2" and got[9].get(b"x") == b"1" and got[10].get(b"y") == b"7",
      got or state(t))
t.close()

# Animation.
t = start('''
var id = term.image("abc", {format: "rgb", width: 1, height: 1})
term.addFrame(id, "def", {format: "rgb", width: 1, height: 1, gap: 100, base: 1, background: 255})
term.animate(id, {state: "run", loops: 1, current: 1, frame: 2, gap: 50})
term.composeFrames(id, 1, 2, {width: 1, height: 1, replace: true})
print("animated\\n")
''')
code = t.wait()
pics = commands(t)
check("frames, control and composition", code == 0 and "animated" in t.screen.text()
      and any(b"a=f" in p and b"z=100" in p for p in pics) and any(b"a=a" in p and b"s=3" in p for p in pics)
      and any(b"a=c" in p and b"C=1" in p for p in pics), pics or state(t))
t.close()

# What the terminal refuses is an error a script can catch.
t = start('''
try {
    term.image(file.read("dot.png"))
} catch (e) {
    print("caught ${e.message}\\n")
}
term.image(file.read("dot.png"), {check: false})
print("unchecked\\n")
term.placeImage(1)
''')
t.refuse = b"ENOENT:no such image\x07"
t.refuse = b"ENOENT:no such image"
code = t.wait()
check("a refusal is a dksh error", code != 0 and "caught term.image: the terminal refused: ENOENT:no such image" in t.screen.text()
      and "unchecked" in t.screen.text() and "term.placeImage: the terminal refused" in t.screen.text(), state(t))
t.close()

# Keys typed while an answer is awaited are not lost.
t = start('var id = term.image(file.read("dot.png"))\nprint("keys ${term.readKey(3)} ${term.readKey(3)}\\n")', graphics="yes")
t.extra_before_answer = b"ab"
code = t.wait()
check("typing during a question is kept", code == 0 and "keys a b" in t.screen.text(), state(t))
t.close()

# Under tmux the commands are wrapped, and the answers still arrive.
t = start('term.image(file.read("dot.png"))\nprint("ok ${term.hasGraphics()}\\n")', env={"TMUX": "/x,1,0", "TERM": "tmux-256color"})
code = t.wait()
check("tmux passthrough", code == 0 and "ok true" in t.screen.text() and t.raw.count(b"\x1bPtmux;") >= 3
      and b"\x1b_Ga=T" not in t.raw.replace(b"\x1b\x1b", b""), state(t))
t.close()

for bad, why in (('term.image("/x", {medium: "temp"})', "medium is"),
                 ('term.image(file.read("dot.png"), {start: 1})', "are for medium"),
                 ('term.image("nowhere", {medium: "file"})', "no file"),
                 ('term.image(file.read("dot.png"), {id: 1, number: 2})', "not both"),
                 ('term.image(file.read("dot.png"), {relative: {image: 1}})', "relative needs"),
                 ('term.deleteImages({all: true, row: 1})', "name one thing"),
                 ('term.deleteImages({placement: 1, row: 1})', "goes with"),
                 ('term.placeholder(1, {columns: 9999, rows: 1})', "from 1 to"),
                 ('term.animate(1, {state: "go"})', "state is")):
    t = start(bad)
    code = t.wait()
    check("%s is refused" % bad, code != 0 and why in t.screen.text() and not commands(t), state(t))
    t.close()

t = start('term.write(term.style("red", {fg: "red", bold: true}))', env={"NO_COLOR": "1"})
t.wait()
check("NO_COLOR drops bold and color", b"red" in t.raw and b"\x1b[1m" not in t.raw and b"\x1b[1;31m" not in t.raw and b"red\x1b[0m" not in t.raw, t.raw)
t.close()
t = start('term.write(term.style("red", {fg: "bright-red", bg: 17}))')
t.wait()
check("colors are sent", b"\x1b[91;48;5;17mred\x1b[0m" in t.raw, t.raw)
t.close()

# ----------------------------------------------------------------------- help

t = start('help\nprint("left\\n")')
check("help opens full screen with graphics", t.expect("Type to search") and t.screen.alt is not None
      and "Topics" in t.screen.text(), state(t))
check("help opens at the first category", t.expect("Getting started (category)"), state(t))
t.send("\x1b[B")
check("help moves through the topics", t.expect("help (command)"), state(t))
t.settle()
t.resize(30, 100)
check("help redraws after a resize", t.expect("Type to search") and len(t.screen.text().split("\n")) == 30
      and "help (command)" in t.screen.text(), state(t))
t.send("readKey")
t.expect("term.readKey")
t.settle(0.5)
check("help searches", "> readKey" in t.screen.text() and "term.readKey" in t.screen.text(), state(t))
t.send("\x1b")
t.settle(0.3)
t.send("\x1b")
code = t.wait()
check("help quits cleanly", code == 0 and restored(t) and "left" in t.screen.text(), state(t))
t.close()

# The page of a topic: colors, scrolling like less, and searching it.

def pane(t):
    side = max(16, min(30, t.screen.cols // 3))
    return ["".join(r[side + 2:t.screen.cols - 2]).rstrip() for r in t.screen.cells[2:t.screen.rows - 2]]


def status(t):
    return "".join(t.screen.cells[-1]).strip()


def has_color(pen):
    return any(isinstance(x, tuple) for x in pen)


# A drag with the mouse over the page copies what it covers, and only that (OSC 52).
t = start("help sys.hostName")
ok_ = t.expect("Example:")
t.settle()
rows_ = t.screen.text().split("\n")
where = [(i, r.find("Example:")) for i, r in enumerate(rows_) if r.find("Example:") > 20]
if ok_ and where:
    row, col = where[0]
    t.send("\x1b[<0;%d;%dM" % (col + 1, row + 1))
    t.send("\x1b[<32;%d;%dM" % (col + 7, row + 1))
    t.send("\x1b[<0;%d;%dm" % (col + 7, row + 1))
    t.settle()
check("help copies what a mouse drag covers on the page", ok_ and bool(where) and b"\x1b]52;c;RXhhbXBsZQ==\x07" in t.raw, t.raw[-400:])
t.send("q")
t.wait()
t.close()

# The copy view: only the page, no panels, so a plain drag copies just the page.
t = start("help sys.hostName")
ok_ = t.expect("c plain  q")
t.send("c")
ok_ = ok_ and t.expect("Copy view")
t.settle()
rows_ = t.screen.text().split("\n")
check("help copy view shows the page without the topic list", ok_ and "Topics" not in t.screen.text()
      and any(r.startswith("sys.hostName") for r in rows_), state(t))
t.send("c")
check("help copy view goes back to the panels", t.expect("Topics"), state(t))
t.send("q")
t.wait()
t.close()

t = start("help sys.hostName")
ok_ = t.expect("Example:")
t.settle()
check("help colors code like the prompt", ok_ and ("fg", 34) in (t.screen.pen_of("var") or ())
      and "bold" in (t.screen.pen_of("Example:") or ()), (t.screen.pen_of("var"), state(t)))
t.send("q")
t.wait()
t.close()
for label, env, args in (("NO_COLOR", {"NO_COLOR": "1"}, ()), ("--no-color", {}, ("--no-color",))):
    t = start("help %s sys.hostName" % ("--no-color" if args else ""), env=env)
    check("help has no colors with %s" % label, t.expect("Example:") and t.screen.alt is not None
          and not has_color(t.screen.pen_of("var") or frozenset()) and "bold" not in (t.screen.pen_of("Example:") or ()), state(t))
    t.send("q")
    t.wait()
    t.close()
t = start("help sys.hostName", env={"NO_COLOR": ""})
ok_ = t.expect("Example:")
t.settle()
check("an empty NO_COLOR leaves the colors on", ok_ and ("fg", 34) in (t.screen.pen_of("var") or ()), state(t))
t.send("q")
t.wait()
t.close()

t = start("help --text sys.hostName")
t.wait()
check("help --text colors the code on a terminal", b"\x1b[34mvar\x1b[0m" in t.raw, t.raw[-500:])
t.close()
t = start("help --text --no-color sys.hostName")
t.wait()
check("help --text --no-color has no colors", b"\x1b[3" not in t.raw and b"var name" in t.raw, t.raw[-500:])
t.close()
t = start("help --text sys.hostName", env={"NO_COLOR": "1"})
t.wait()
check("help --text has no colors with NO_COLOR", b"\x1b[3" not in t.raw and b"var name" in t.raw, t.raw[-500:])
t.close()
p = piped("help --text sys.hostName\nhelp sys.hostName", NO_COLOR="")
check("help into a pipe has no escape sequences", p.returncode == 0 and b"\x1b" not in p.stdout and b"var name" in p.stdout, p.stdout[:300])

t = start("help term")
check("a long page shows where it is", t.expect("%") and t.expect("j/k space/b") and len(pane(t)) == 20, state(t))
first = pane(t)
t.send("j")
t.settle()
check("j scrolls a line", pane(t)[:-1] == first[1:], (first, pane(t)))
t.send("k")
t.settle()
check("k scrolls back", pane(t) == first, (first, pane(t)))
t.send(" ")
t.settle()
page = pane(t)
check("space scrolls a page", page != first and page[0] == "" or page[0] != first[0], (first, page))
t.send("b")
t.settle()
check("b scrolls a page back", pane(t) == first, (first, pane(t)))
t.send("d")
t.settle()
half = pane(t)
check("d scrolls half a page", half[0] == first[9] or half[0] == first[10] or half[0] == first[8], (first, half))
t.send("u")
t.settle()
check("u scrolls half a page back", pane(t) == first, (first, pane(t)))
t.send("G")
t.settle()
check("G goes to the end", t.expect("END") and pane(t) != first, state(t))
t.send("g")
t.settle()
check("g goes to the start", pane(t) == first and "END" not in status(t), state(t))
t.send("\x1b[6~")
t.settle()
check("Page Down works", pane(t) != first, state(t))
t.send("\x1b[5~")
t.settle()
check("Page Up works", pane(t) == first, state(t))

t.send("/")
t.expect("Search page")
t.send("readkey\r")
check("/ finds a match, in any case, and shows how many", t.expect("matches") and "reverse" in (t.screen.pen_of("readKey") or ()), state(t))
shown = pane(t)
t.send("n")
t.settle()
check("n goes to the next match", pane(t) != shown or "No more matches" in status(t), state(t))
t.send("N")
t.settle()
t.send("G")
t.settle()
t.send("?")
t.expect("backwards")
t.send("\x15readkey\r")
t.settle()
check("? searches backwards", "readKey" in "\n".join(pane(t)) and "END" not in status(t), state(t))
t.send("/")
t.expect("Search page")
t.send("\x15zzzqq\r")
check("a pattern that is not there is said so", t.expect("Pattern not found: zzzqq"), state(t))
t.send("/")
t.expect("Search page")
t.send("\x15READKEY\r")
check("capitals make the search exact", t.expect("Pattern not found: READKEY"), state(t))
t.send("/")
t.expect("Search page")
t.send("\x15term\\.(read|exp\r")
check("a bad pattern is searched for as text", t.expect("Pattern not found") or t.expect("matches"), state(t))
t.send("g")
t.settle()
t.send("/")
t.expect("Search page")
t.send("\x15term\\.re[a-z]+Key\r")
check("a pattern is a regular expression", t.expect("matches") and "reverse" in (t.screen.pen_of("term.readKey") or ()), state(t))
t.send("/")
t.expect("Search page")
t.send("\x15\r")
check("an empty search clears it", t.expect("Search cleared") and "reverse" not in (t.screen.pen_of("term.readKey") or ()), state(t))
t.send("\x1b")
code = t.wait()
check("Esc leaves help from a page", code == 0 and restored(t), state(t))
t.close()

# In a search line every character is text; Esc, Ctrl-G and Ctrl-C cancel it.
t = start("help help")
check("help help opens on its page", t.expect("q/Esc quit") and t.screen.alt is not None, state(t))
t.send("/")
t.expect("Search page")
t.send("quit")
t.settle()
check("q, u, i, t are text in the search line", "quit" in "\n".join("".join(r) for r in t.screen.cells[t.screen.rows // 2 - 2:t.screen.rows // 2 + 3]), state(t))
t.send("\r")
check("typing /quit finds quit without leaving the screen",
      t.expect("matches") and t.screen.alt is not None and "reverse" in (t.screen.pen_of("quit") or ()), state(t))
t.send("/")
t.expect("Search page")
t.send("\x15qn j/k \x1b")
t.settle()
check("/ then Esc keeps the page, and its keys were text",
      t.screen.alt is not None and "Search page" not in t.screen.text() and "/quit: 1 matches" in status(t), state(t))
for label, key in (("Ctrl-G", "\x07"), ("Ctrl-C", "\x03")):
    t.send("/")
    t.expect("Search page")
    t.settle()          # a Ctrl-C while the script is still drawing the box ends the script, as it should
    t.send("xyz" + key)
    t.settle()
    check("%s cancels the search line and stays in help" % label,
          t.screen.alt is not None and "Search page" not in t.screen.text() and "/quit: 1 matches" in status(t), state(t))
t.send("n")
t.settle()
check("the last search is still the pattern", "No more matches" in status(t) or "reverse" in (t.screen.pen_of("quit") or ()), state(t))
started = time.time()
t.send("\x1b")
code = t.wait(limit=3)
check("a lone Esc leaves help at once", code == 0 and restored(t) and time.time() - started < 1.5, (time.time() - started, state(t)))
t.close()

t = start("help term")
t.expect("%")
t.send("\x1b[B")
t.send("\x1b[6~")
t.send("\x1b[5~")
t.settle()
check("arrow and page keys are not taken for Esc", t.screen.alt is not None and "%" in status(t) + t.screen.text(), state(t))
t.send("q")
check("q leaves help from a page", t.wait() == 0 and restored(t), state(t))
t.close()
t = start("help")
t.expect("Topics")
t.send("\x1b")
check("Esc leaves help from the list", t.wait() == 0 and restored(t), state(t))
t.close()

# The list is grouped under a heading for each category
def side_of(t):
    side = max(16, min(30, t.screen.cols // 3))
    return ["".join(r[2:side - 1]).rstrip() for r in t.screen.cells[2:t.screen.rows - 2]]

t = start("help")
check("the list opens on the first heading", t.expect("Getting started (category)"), state(t))
check("the list has headings and indented entries", "Getting started" in side_of(t) and "  commands" in side_of(t) and "Language" in side_of(t), side_of(t))
t.send("]")
check("] goes to the next category", t.expect("Language (category)"), state(t))
t.send("]")
t.send("]")
check("] again and again", t.expect("Input and output (category)"), state(t))
t.send("[")
check("[ goes back one category", t.expect("Shell builtins (category)"), state(t))
t.send("\x1b[B")
check("Down goes into the category", t.expect("cd (command)"), state(t))
t.send("[")
check("[ from inside goes to the heading", t.expect("Shell builtins (category)"), state(t))
t.send("readKey")
t.expect("term.readKey")
t.settle()
check("a search shows only the categories that hold a match",
      "Terminal and UI" in side_of(t) and "Language" not in side_of(t) and "Shell builtins" not in side_of(t), side_of(t))
t.send("\x1b")
t.settle(0.3)
t.send("\x1b")
check("the grouped list quits cleanly", t.wait() == 0 and restored(t), state(t))
t.close()

t = start("help files-and-paths")
check("help CATEGORY opens at the category's page", t.expect("Files and paths (category)") and t.expect("file.read"), state(t))
t.send("q")
t.wait()
t.close()

t = start("help")
t.expect("Getting started")
t.resize(24, 60)
t.settle()
check("the grouped list fits a narrow window", "Getting started" in side_of(t) and len(t.screen.text().split("\n")) == 24, state(t))
t.send("q")
t.wait()
t.close()

t = start("help term")
t.expect("%")
# six lines down: the top line is a member's usage, which wraps the same at both widths
for _ in range(6):
    t.send("j")
t.settle()
top = pane(t)[0]
t.resize(24, 64)
t.expect("%")
t.settle()
check("a resize keeps the text on top", pane(t)[0].split()[0:2] == top.split()[0:2] and len(pane(t)) == 20, (top, pane(t)))
t.send("q")
t.wait()
t.close()

t = start("help cd")
check("help NAME opens at that topic", t.expect("cd (command)") and t.screen.alt is not None, state(t))
t.send("q")
t.wait()
t.close()

# The text level: plain pages, no full screen
for label, text, kw, env in (("--text", "help --text\nhelp --text cd", {}, {}),
                             ("TERM=dumb", "help\nhelp cd", {}, {"TERM": "dumb"}),
                             ("DKSH_TERM_LEVEL=text", "help\nhelp cd", {}, {"DKSH_TERM_LEVEL": "text"})):
    t = start(text, env=dict({"PATH": NOBIN}, **env), **kw)
    code = t.wait()
    check("help is text with %s" % label, code == 0 and b"\x1b[?1049h" not in t.raw
          and b"cd [-L|-P [-e]] [DIR]" in re.sub(rb"\x1b\[[0-9;]*m", b"", t.raw), state(t))
    if label == "--text":
        check("help --text asks the terminal nothing", QUERY not in t.raw, t.raw[:200])
    t.close()

# The screen level (no Kitty graphics): the same full screen, and the terminal is not asked about pictures
for term_name, kw in (("xterm-256color", {"graphics": "no"}), ("xterm-256color", {"graphics": "silent"}),
                      ("linux", {}), ("vt100", {}), ("screen", {"graphics": "no"}), ("tmux-256color", {"graphics": "no"})):
    label = "TERM=%s%s" % (term_name, " (%s)" % kw["graphics"] if kw else "")
    if term_name in ("linux", "vt100") and not HAS_TERMINFO:
        skip("help at the screen level, " + label, "no terminfo database on this system")
        continue
    started = time.time()
    t = start("help\nprint(\"left\")", env={"TERM": term_name}, **kw)
    # the Linux console and vt100 have no alternate screen; the others do
    has_alt = term_name not in ("linux", "vt100")
    check("help opens full screen at the screen level, " + label, t.expect("Topics") and (t.screen.alt is not None) == has_alt
          and time.time() - started < 2.5 and QUERY not in t.raw, state(t))
    t.send("\x1b[B")
    check("... moves through the topics, " + label, t.expect("help (command)"), state(t))
    t.send("readKey")
    t.expect("term.readKey")
    t.settle(0.5)
    check("... searches, " + label, "> readKey" in t.screen.text() and "term.readKey" in t.screen.text(), state(t))
    t.send("\x1b")
    t.settle(0.3)
    t.send("\x1b")
    code = t.wait()
    check("... quits and restores the terminal, " + label, code == 0 and restored(t) and "left" in t.screen.text(), state(t))
    t.close()

# NO_COLOR at the screen level: still the full screen, no color codes
t = start("help sys.hostName", env={"TERM": "xterm-256color", "NO_COLOR": "1"}, graphics="no")
check("screen level: NO_COLOR keeps the full screen without colors", t.expect("Example:") and t.screen.alt is not None
      and not has_color(t.screen.pen_of("var") or frozenset()) and "bold" not in (t.screen.pen_of("Example:") or ()), state(t))
t.send("q"); t.wait(); t.close()

# a page opened by name, and the page keys, at the screen level
t = start("help term", env={"TERM": "linux"})
check("screen level: help NAME opens at that topic", t.expect("term (group)") or t.expect("term"), state(t))
t.send("\x1b[6~")
t.settle()
t.send("q")
check("screen level: Page Down then q leaves help", t.wait() == 0 and restored(t), state(t))
t.close()

t = start('var topics = 1\nfn help() { print("my own help\\n") }\nhelp')
t.wait()
check("a user's help function wins", "my own help" in t.screen.text() and QUERY not in t.raw, state(t))
t.close()
t = start('fn map(a, b) { error("mine") }\nfn browse() { }\nhelp')
check("the browser is not affected by the script's names", t.expect("Topics"), state(t))
t.send("\x1b")
code = t.wait()
check("... and quits", code == 0, state(t))
t.close()


# --------------------------------------------------------- at the prompt

def shell(env=None, **kw):
    e = dict(ENV)
    e.update(env or {})
    s = Terminal([DKSH], env=e, cwd=HOME, **kw)
    s.expect("$")
    s.settle()
    return s


def run(s, line, want=None):
    s.send(line + "\r")
    if want:
        s.expect(want)
    s.settle()


t = shell()
run(t, "help", "Topics")
t.send("\x1b")
t.settle()
run(t, "echo back-$((6*7))" if False else 'print("back", 6 * 7)', "back 42")
check("help at the prompt, then the prompt works", "back 42" in t.screen.text() and t.screen.alt is None, state(t))
run(t, "help", "Topics")
t.send("\x03")
t.settle()
run(t, 'print("alive", 1 + 1)', "alive 2")
check("Ctrl-C closes help and keeps the shell", "alive 2" in t.screen.text() and t.screen.alt is None, state(t))
run(t, 'term.screen(fn() { while (true) { } })')
t.send("\x03")
t.settle()
run(t, 'print("still", 2 + 2)', "still 4")
check("Ctrl-C stops a screen at the prompt and keeps the shell", "still 4" in t.screen.text() and t.screen.alt is None, state(t))
run(t, 'term.screen(fn() { sleep 30 })')
t.send("\x03")
t.settle()
run(t, 'print("yet", 3 + 3)', "yet 6")
check("Ctrl-C on a command inside a screen at the prompt", "yet 6" in t.screen.text() and t.screen.alt is None, state(t))
run(t, 'term.screen(fn() { term.write("held")\n term.readKey() })')
t.expect("held")
os.kill(t.pid, signal.SIGHUP)
code = t.wait()
check("SIGHUP at the prompt inside a screen leaves it", code == 129 and restored(t), state(t))
t.close()

t = shell(env={"PATH": NOBIN}, graphics="silent")
t.extra_before_answer = b"print('typed', 'ahead')\r"
run(t, "print(term.hasGraphics())", "typed ahead")
check("a command typed while the shell waits for the terminal still runs", "typed ahead" in t.screen.text(), state(t))
t.close()

# A program started at the prompt is in the foreground from its first moment,
# even when the shell is slow to say so: strace delays the shell's own calls
# (without -f the programs it starts run freely).
if shutil.which("strace") and subprocess.run(["strace", "-o", "/dev/null", "true"], capture_output=True).returncode == 0:
    probe = script('file.append("front.txt", "${term.isTerminal()}\\n")')
    t = Terminal([shutil.which("strace"), "-o", "/dev/null", "-e", "trace=ioctl", "-e", "inject=ioctl:delay_enter=100000", DKSH],
                 env=dict(ENV), cwd=HOME)
    t.expect("$", 20)
    t.settle(1)
    t.send("for (i in 0..3) { %s %s }\r" % (DKSH, probe))
    t.settle(3, 40)
    got = open(HOME + "/front.txt").read().split() if os.path.exists(HOME + "/front.txt") else []
    check("a program from the prompt starts in the foreground", got == ["true"] * 3, (got, state(t)))
    t.close()
else:
    print("skipped: no usable strace for the foreground check")

# -------------------------------------------------------------- history search

shutil.rmtree(HOME + "/state", ignore_errors=True)
os.makedirs(HOME + "/other", exist_ok=True)
t = shell()
for line in ["echo alpha-one", "echo beta two", "false echo-failed", "cd other", "echo gamma-in-other", "cd ..", "echo beta two"]:
    run(t, line)
t.send("exit\r")
t.wait()
t.close()

t = shell()
run(t, "echo session-only")
t.send("\x12")
check("Ctrl-R lists the history", t.expect("history>") and "echo alpha-one" in t.screen.text(), state(t))
t.settle()
listed = [l[2:] for l in t.screen.text().split("history>")[-1].split("\n")[1:-1]]
check("each command is listed once, newest first", listed[0] == "echo session-only"
      and len(listed) == len(set(listed)) and listed.index("echo beta two") < listed.index("echo alpha-one"), state(t))
t.send("two bet")
t.settle()
rows = [l for l in t.screen.text().split("\n") if l.startswith("> ")]
check("words match in any order", rows and rows[-1] == "> echo beta two", state(t))
t.send("\x15gmio")
t.settle()
check("letters may be spread out", "> echo gamma-in-other" in t.screen.text(), state(t))
t.send("\x15\x13")
t.settle()
below = t.screen.text().split("history>")[-1]
check("Ctrl-S keeps this session", "[this session]" in below and "session-only" in below and "alpha-one" not in below, state(t))
t.send("\x13\x0f")
t.settle()
below = t.screen.text().split("history>")[-1]
check("Ctrl-O keeps what succeeded", "[succeeded]" in below and "echo-failed" not in below and "alpha-one" in below, state(t))
t.send("\x0f\x04")
t.settle()
below = t.screen.text().split("history>")[-1]
check("Ctrl-D keeps this folder", "[this folder]" in below and "gamma-in-other" not in below and "alpha-one" in below, state(t))
t.send("\x1b")
t.settle()
check("Escape closes the list", "history>" not in t.screen.text(), state(t))
t.send("\x12alpha\r")
check("Enter runs the chosen line", t.expect("\nalpha-one"), state(t))
t.settle()
t.send("\x12gamma\t")
t.settle()
check("Tab puts the line there to edit", t.screen.text().rstrip().endswith("echo gamma-in-other") and "history>" not in t.screen.text(), state(t))
t.send("-more\r")
check("... and it can be edited", t.expect("\ngamma-in-other-more"), state(t))
t.settle()
t.send("typed\x12zzzzqq")
t.settle()
check("no match is said", "(nothing matches)" in t.screen.text(), state(t))
t.send("\x07")
t.settle()
check("Ctrl-G gives the line back", t.screen.text().rstrip().endswith("typed"), state(t))
t.send("\x15")
t.settle()
run(t, "history beta two", "echo beta two")
check("history WORD... filters", "alpha-one" not in t.screen.text().split("history beta two")[-1], state(t))
run(t, 'var h = $(history alpha |> map(.command))')
run(t, 'print("found", len(h) > 0, len(where(h, c => !("alpha" in c))) == 0)')
check("history WORD before |> filters too", "found true true" in t.screen.text(), state(t))
t.send("exit\r")
t.wait()
t.close()

t = shell(rows=6, cols=20)
t.send("\x12")
t.settle()
t.send("\x12\x12\x12\x12\x12\x12\x12\x12")
t.settle()
t.send("\x1b")
t.settle()
run(t, 'print("ok")', "ok")
check("history search in a small terminal", "ok" in t.screen.text(), state(t))
t.close()

# ------------------------------------------------------------------- colors

def painted(t, code, word):
    return b"\x1b[" + code + b"m" + word in t.raw


t = Terminal([DKSH], env=dict(ENV), cwd=HOME)
t.expect("$")
t.settle()
t.send("ls |> where .size |> command wc")
t.settle()
check("stages have their own color and programs stay green",
      painted(t, b"32", b"ls") and painted(t, b"35", b"where") and painted(t, b"35", b"command")
      and painted(t, b"32", b"wc"), t.raw[-600:])
t.send("\x03")
t.settle()
run(t, 'env.DKSH_COLORS = "command=38;5;208:missing=4;31:string="')
t.raw = t.raw[:0]
t.plain, t.seen = b"", 0
t.send('ls nosuch; nosuchthing "q"')
t.settle()
check("DKSH_COLORS changes the typing colors", painted(t, b"38;5;208", b"ls") and painted(t, b"4;31", b"nosuchthing")
      and b'\x1b[33m"' not in t.raw, t.raw[-600:])
t.send("\x03")
t.settle()
t.close()

BAD = "error=35;1\x1b]0;owned\x07:warning=2J\x1b[2J:error=31m\x1b[2J"
t = start("nosuch(1)", env={"DKSH_COLORS": "error=1;35:location=4"})
t.wait()
check("DKSH_COLORS colors messages", painted(t, b"1;35", b"error") and painted(t, b"4", b"-->"), t.raw[:300])
t.close()
t = start("nosuch(1)", env={"DKSH_COLORS": BAD})
t.wait()
check("DKSH_COLORS cannot send other sequences", painted(t, b"1;31", b"error") and b"owned" not in t.raw
      and b"\x1b[2J" not in t.raw, t.raw[:300])
t.close()
for extra, want in (({"DKSH_COLORS": "heading=4;36"}, True), ({"NO_COLOR": "1", "DKSH_COLORS": "heading=4;36:error=1;35"}, False)):
    t = Terminal([DKSH], env=dict(ENV, **extra), cwd=HOME)
    t.expect("$")
    t.settle()
    run(t, "history |> first(1)", "index")
    run(t, "nosuchthing(1)", "nosuchthing")
    if want:
        check("DKSH_COLORS colors table headings", b"\x1b[4;36m" in t.raw, t.raw[-600:])
    else:
        check("NO_COLOR wins over DKSH_COLORS", b"\x1b[4;36m" not in t.raw and b"\x1b[1;35m" not in t.raw, t.raw[-600:])
    t.close()

# ----------------------------------------------------------------- terminfo

def entry(magic, colors, strings):
    """A compiled terminfo file (term(5))."""
    size = 2 if magic == 0o432 else 4
    names = b"made|a test entry\0"
    numbers = [-1] * 13 + [colors]
    table, offsets = b"", [-1] * 400
    for index, text in strings.items():
        offsets[index] = len(table)
        table += text + b"\0"
    pad = b"\0" if len(names) % 2 else b""
    return (struct.pack("<6h", magic, len(names), 0, len(numbers), len(offsets), len(table)) + names + pad
            + b"".join(n.to_bytes(size, "little", signed=True) for n in numbers)
            + struct.pack("<%dh" % len(offsets), *offsets) + table)


DRAW = r"""
print("level ${term.level()}\\n")
try {
    term.screen(fn() {
        ui.box({width: 12, height: 3})
        term.moveTo(2, 1)
        term.write("hi", {fg: "bright-red", bold: true})
        var k = term.readKey()
        file.write("key.txt", str(k))
    })
} catch (e) {
    print("${e.message}\\n")
}
print("end\\n")
"""


def draw(name, key="x", env=None, graphics="no"):
    if os.path.exists(HOME + "/key.txt"):
        os.remove(HOME + "/key.txt")
    t = start(DRAW, env=dict(env or {}, TERM=name), graphics=graphics)
    if t.expect("hi", 4, where="raw"):
        t.settle(0.2, 2)
        t.send(key)
    code = t.wait()
    got = open(HOME + "/key.txt").read() if os.path.exists(HOME + "/key.txt") else None
    return t, code, got


if not HAS_TERMINFO:
    skip("the linux console and vt100 drawing", "no terminfo database on this system")

# NetBSD's xterm-256color describes 8 colors; dksh follows the description, so the bright red below is not drawn there.
COLORS_256 = int(subprocess.run([DKSH, "-c", "print(term.info().colors)"], env=dict(ENV, TERM="xterm-256color"), capture_output=True, text=True).stdout.strip() or 0)
t, code, key = draw("xterm-256color", "\x1bOP")
if COLORS_256 < 256:
    skip("xterm-256color drawing", "this system's description of it has %d colors" % COLORS_256)
else:
  check("xterm-256color", code == 0 and b"level screen" in t.raw and b"\x1b[?1049h" in t.raw and b"\x1b[1;91m" in t.raw
      and b"\x1b[?1049l" in t.raw and key == "f1" and restored(t), state(t))
t.close()
if HAS_TERMINFO:
    t, code, key = draw("linux", "\x1b[[B")
    check("linux console", code == 0 and b"level screen" in t.raw and b"?1049" not in t.raw and b"\x1b[1;31m" in t.raw
          and b"[1;91m" not in t.raw and key == "f2" and t.modes() == (True, True), state(t))
    t.close()
    t, code, key = draw("vt100", "\x1bOA")
    check("vt100 has no colors", code == 0 and b"level screen" in t.raw and b"?1049" not in t.raw and b"\x1b[1mhi" in t.raw
          and b"[91m" not in t.raw and key == "up" and b"$<" not in t.raw, state(t))
    t.close()
for name in ("dumb", "unknown"):
    t, code, key = draw(name)
    check("%s is text only" % name, code == 0 and b"level text" in t.raw and b"cannot draw a screen" in t.raw
          and b"end" in t.raw and b"\x1b[?" not in t.raw and key is None, state(t))
    t.close()
for label, name, env in (("a TERM nobody knows", "no-such-terminal", {}),
                         ("no database", "xterm-256color", {"TERMINFO_DIRS": "/nonexistent"}),
                         ("a TERM that is a path", "../../etc/passwd", {})):
    t, code, key = draw(name, "\x1b[A", env)
    check("%s: the usual sequences" % label, code == 0 and b"\x1b[?1049h\x1b[H\x1b[2J\x1b[?25l" in t.raw
          and b"\x1b[1;91m" in t.raw and key == "up" and restored(t), state(t))
    t.close()
for forced, name in (("text", "text"), ("screen", "screen"), ("nonsense", "graphics")):
    t, code, key = draw("xterm-kitty", env={"DKSH_TERM_LEVEL": forced}, graphics="yes")
    check("DKSH_TERM_LEVEL=%s" % forced, code == 0 and ("level " + name).encode() in t.raw
          and (QUERY in t.raw) == (name == "graphics") and (key == "x") == (name != "text"), state(t))
    t.close()

# Entries of our own, in both number sizes, from TERMINFO and ~/.terminfo.
for magic, where, letter in ((0o432, "TERMINFO", "m"), (0o1036, "home", "6d")):
    top = HOME + ("/ti-%o" % magic if where == "TERMINFO" else "/.terminfo")
    os.makedirs(top + "/" + letter, exist_ok=True)
    # clear, cup, setaf, kf1
    made = entry(magic, 8, {5: b"\x1b[2J", 10: b"\x1b[%i%p1%d;%p2%df", 359: b"\x1b[3%p1%dm", 66: b"\x1b[Q"})
    open(top + "/" + letter + "/made", "wb").write(made)
    t, code, key = draw("made", "\x1b[Q", {"TERMINFO": top} if where == "TERMINFO" else {})
    check("an entry from %s" % where, code == 0 and b"\x1b[2;3f" in t.raw and b"\x1b[1;31mhi" in t.raw and key == "f1", state(t))
    t.close()
    os.remove(top + "/" + letter + "/made")

# Broken files and things that are not files: the usual sequences, no hang.
top = HOME + "/ti-bad"
os.makedirs(top + "/m", exist_ok=True)
good = entry(0o432, 8, {10: b"\x1b[%i%p1%d;%p2%dH"})
broken = [good[:5], good[:20], good[:-3], b"\x1a\x01" + b"\xff" * 40, b"x" * 100000, b""]
for i, data in enumerate(broken):
    open(top + "/m/made%d" % i, "wb").write(data)
os.mkfifo(top + "/m/madepipe")
os.mkdir(top + "/m/madedir")
for name in ["made%d" % i for i in range(len(broken))] + ["madepipe", "madedir"]:
    t = start('print("level ${term.level()}\\n")\nterm.screen(fn() { term.write("hi") })', env={"TERM": name, "TERMINFO": top}, graphics="no")
    code = t.wait(8)
    check("broken terminfo %s" % name, code == 0 and b"hi" in t.raw, state(t))
    t.close()

# The prompt.
def prompt_on(name, env=None):
    t = Terminal([DKSH], env=dict(ENV, TERM=name, **(env or {})), cwd=HOME, graphics="no")
    t.expect("$")
    t.settle()
    return t


for label, name, env in (("dumb", "dumb", {}), ("forced text", "xterm-256color", {"DKSH_TERM_LEVEL": "text"})):
    t = prompt_on(name, env)
    run(t, "if (true) {")
    run(t, 'print("sum", 1 + 1) }', "sum 2")
    check("%s prompt writes no escape sequences" % label, "sum 2" in t.screen.text() and b"\x1b" not in t.raw, t.raw[-500:])
    t.send("\x04")
    check("%s prompt ends at end of input" % label, t.wait() == 0, state(t))
    t.close()
# Every byte can arrive at the prompt; none of them means the end of input.
t = prompt_on("xterm-256color")
t.send(b"\xff")
t.settle()
run(t, 'print("still", 6 * 7)', "still 42")
check("a byte 0xFF does not end the shell", "still 42" in t.screen.text(), state(t))
t.close()
# Ctrl-C at a plain prompt drops the line being typed.
t = prompt_on("dumb", {"PS1": "> "})
t.send("echo dropped")
t.settle()
t.send("\x03")
t.settle()
run(t, 'print("sum", 2 + 3)', "sum 5")
run(t, "if (true) {")
t.send("\x03")
t.settle()
run(t, 'print("sum", 3 + 4)', "sum 7")
check("dumb prompt: Ctrl-C drops the line and an unfinished block",
      "sum 5" in t.screen.text() and "sum 7" in t.screen.text() and "not found" not in t.screen.text(), state(t))
t.close()

# Wide characters take two columns on the input line.
t = prompt_on("xterm-256color", {"PS1": "> "})
t.send("echo 日本語")
t.settle()
check("wide characters: cursor after them", t.screen.x == 13, (t.screen.x, t.screen.y))
t.send("\x01" + "\x1b[C" * 6)
t.settle()
check("wide characters: moving right passes two columns", t.screen.x == 9, (t.screen.x, t.screen.y))
t.send("\x05\x7f")
t.settle()
check("wide characters: backspace", t.screen.x == 11 and "> echo 日本" in t.screen.text() and "語" not in t.screen.text(), t.screen.text())
t.close()
t = prompt_on("xterm-256color", {"PS1": "> "})
t.resize(24, 20)
t.settle()
# 7 columns are used; 6 wide characters fit in the other 13, the rest wrap.
t.send("echo " + "日" * 8)
t.settle()
check("wide characters: one that does not fit goes to the next row", t.screen.x == 4, (t.screen.x, t.screen.y, t.screen.text()))
t.close()

# A prompt of two lines is drawn over itself, not again below.
t = prompt_on("xterm-256color", {"PS1": "above\\nbelow> "})
t.send("echo abc")
t.settle()
check("a two-line prompt is redrawn in place", t.screen.text().count("above") == 1 and "below> echo abc" in t.screen.text(), t.screen.text())
t.close()

# A call's arguments are not colored as commands.
t = prompt_on("xterm-256color", {"PS1": "> "})
t.send('print("a", 1)')
t.settle()
# Only the finished line: half-typed words are rightly red.
last = t.raw.rsplit(b"\x1b[J", 1)[-1]
check("no argument is colored as a missing command", b"\x1b[31m" not in last and b'"a"' in last, last)
t.close()

if HAS_TERMINFO:
    t = prompt_on("linux", {"DKSH_COLORS": "command=38;5;226"})
    t.send("echo")
    t.settle()
    check("linux prompt uses eight colors", b"\x1b[33mecho" in t.raw and b"38;5" not in t.raw, t.raw[-500:])
    t.close()
    t = prompt_on("vt100")
    run(t, "echo plain-vt", "plain-vt")
    t.send("echo")
    t.settle()
    check("vt100 prompt uses no colors", b"[32m" not in t.raw and b"[90m" not in t.raw and "plain-vt" in t.screen.text(), t.raw[-500:])
    t.close()
else:
    skip("linux and vt100 prompt colors", "no terminfo database on this system")

shutil.rmtree(HOME, ignore_errors=True)
for name in failures:
    print("failed:", name)
print("%d passed, %d failed, %d skipped" % (passed, failed, len(skipped)))
sys.exit(1 if failed else 0)
