#!/usr/bin/env python3
"""Rebinding editing keys: `term.bind(key, as)` in a startup file, and a [keys] table in config.toml. A bound key
does the work of another; "none" does nothing; a bad entry is said and the others stand; Enter and Ctrl-C stay."""
import os, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ptylib import Session
root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
failures = []
def check(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  {detail!r}"))
    if not cond: failures.append(name)
def start(config="", rc=""):
    home = os.path.realpath(tempfile.mkdtemp())
    os.makedirs(home + "/c/dksh")
    if config: open(home + "/c/dksh/config.toml", "w").write(config)
    if rc: open(home + "/c/dksh/dkshrc.dksh", "w").write(rc)
    env = {"HOME": home, "XDG_CONFIG_HOME": home + "/c", "XDG_STATE_HOME": home + "/s", "XDG_DATA_HOME": home + "/d",
           "XDG_DATA_DIRS": home + "/nodata", "NO_COLOR": "", "TERM": "xterm", "PS1": "PS> "}
    s = Session([DKSH], cwd=home, env=env); s.read(1.0); return s
def run(s, keys, wait=0.8):
    s.clear(); s.send(keys); s.read(wait); return s.text()

s = start(config='[keys]\n"ctrl-o" = "ctrl-k"\n"alt-j" = "ctrl-u"\n"ctrl-t" = "none"\n')
out = run(s, "echo XXXX\x01\x06\x06\x06\x06\x06\x0f" + "echo ok1\r")        # Ctrl-O (as Ctrl-K) kills from the cursor on
check("config.toml: Ctrl-O does what Ctrl-K does", "\necho ok1\n" in out and "XXXX\n" not in out, out)
out = run(s, "echo junk\x1bjecho ok2\r")                                     # Alt-J (as Ctrl-U) kills the line before
check("config.toml: Alt-J does what Ctrl-U does", "\nok2\n" in out and "junk\n" not in out, out)
out = run(s, "echo ab\x14\x14\r")                                            # Ctrl-T is unbound, so it does not swap
check("\"none\" does nothing", "\nab\n" in out, out)
s.close()

s = start(rc='term.bind("ctrl-g", "ctrl-a")\nterm.bind("alt-b", "up")\n')
out = run(s, "echo world\x07hello \r")                                       # Ctrl-G (as Ctrl-A) goes to the start
check("term.bind in dkshrc.dksh", "\nhello echo world\n" in out or "hello echo world" in out, out)
s.send("echo second\r"); s.read(0.6)
out = run(s, "\x1bb\r")                                                      # Alt-B as Up: the last command again
check("a key bound to Up recalls history", "\nsecond\n" in out, out)
s.close()

s = start(config='[keys]\n"ctrl-o" = "ctrl-k"\n"enter" = "tab"\n"ctrl-c" = "ctrl-a"\n"bogus" = "ctrl-a"\n"alt-q" = "nokey"\n')
text = s.text()
check("bad entries are said", text.count("is not used") == 4, text)
out = run(s, "echo XY\x02\x0f" + "echo ok3\r")
check("the good entry stands", "\nXecho ok3\n" in out and "XY\n" not in out, out)
out = run(s, "echo fine\r")
check("Enter is still Enter", "\nfine\n" in out, out)
s.close()

s = start()
out = run(s, "term.bind(\"ctrl-o\", \"ctrl-k\")\r")
out = run(s, "print(term.bindings(), term.unbind(\"ctrl-o\"), term.unbind(\"ctrl-o\"), \"\\n\")\r")
check("bindings() and unbind()", '{ctrl-o: "ctrl-k"} true false' in out, out)
out = run(s, "term.bind(\"hyper-x\", \"ctrl-k\")\r")
check("an unknown key is an error that names the choices", "term.bind: \"hyper-x\" is not a key" in out, out)
s.close()
print("\n%d failed" % len(failures)); sys.exit(1 if failures else 0)
