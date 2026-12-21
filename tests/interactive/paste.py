#!/usr/bin/env python3
"""Bracketed paste (docs/decisions/0011-paste.md): the editor asks the terminal to mark a paste, takes it as text
(a newline does not run the line, a Tab does not complete, a control character does nothing), and turns the
mode off again while a command runs and when it ends."""
import os, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ptylib import Session
root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/bin/dksh")
failures = []
def check(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  {detail!r}"))
    if not cond: failures.append(name)

def start():
    home = os.path.realpath(tempfile.mkdtemp())
    os.makedirs(home + "/.config/dksh")
    open(home + "/.config/dksh/dkshrc.dksh", "w").write('fn prompt() { return "PS> " }\n')
    env = {"HOME": home, "DKSH_SYSCONFDIR": home + "/none", "XDG_CONFIG_HOME": home + "/.config", "XDG_STATE_HOME": home + "/s",
           "XDG_DATA_HOME": home + "/d", "XDG_DATA_DIRS": home + "/nodata", "TERM": "xterm", "NO_COLOR": "1"}
    s = Session([DKSH], cwd=home, env=env)
    s.read(0.8)
    return s
ON, OFF, BEGIN, END = b"\x1b[?2004h", b"\x1b[?2004l", b"\x1b[200~", b"\x1b[201~"

s = start()
check("the prompt asks for bracketed paste", ON in s.buf, s.buf[-80:])
s.clear()
s.send(BEGIN + b'print("ONE\\n")\nprint("a\tb\\n")\x03\x1b[?25h' + END)
s.read(0.8)
before = s.text()
check("a pasted newline does not run the line", "ONE" not in before.replace('print("ONE', ""), before)
check("both lines are in the buffer, the tab kept", 'print("ONE' in before and "print(\"a\tb" in before, before)
s.clear()
s.send(b"\r")
s.read(1.0)
out = s.text()
check("Enter runs the pasted text, a tab in it is a tab", "ONE" in out and "a\tb" in out, out)
check("the mode is off while the command ran and on at the next prompt", s.buf.find(OFF) >= 0 and s.buf.rfind(ON) > s.buf.find(OFF), s.buf)
s.clear()
s.send(b"exit\r")
s.read(0.6)
check("the mode is off when the shell ends", OFF in s.buf, s.buf)
s.close()

s = start()
s.clear()
s.send(b"\x1b[200~echo \x1b]0;title\x07hi\x1b[201~\r")   # an escape sequence in a paste is not passed on
s.read(0.8)
check("an escape sequence in a paste is dropped", b"\x1b]0;title" not in s.buf, s.buf)
s.close()
s = start()
s.clear()
s.send(b"\x1b[200~echo never ends\n")      # no end mark ever comes
s.read(0.5)
s.send(b"\x03")                              # Ctrl-C throws the paste away
s.read(0.5)
s.clear()
s.send(b"echo alive\r")
s.read(1.0)
out = s.text()
check("Ctrl-C ends a paste that never ends, and its text is dropped", "alive" in out and "never ends" not in out.replace("echo alive", ""), out)
s.close()

s = start()
s.clear()
s.send(b"\x1b[200~echo idle")                # the end mark is lost: after a second of silence it is over
s.read(2.0)
s.send(b"\r")
s.read(0.8)
check("a paste that goes silent ends by itself, its text kept", "idle" in s.text().replace("echo idle", ""), s.text())
s.close()
sys.exit(1 if failures else 0)
