#!/usr/bin/env python3
"""Bracketed paste (docs/decisions/0011-paste.md): the editor asks the terminal to mark a paste, takes it as text
(a newline does not run the line, a Tab does not complete, a control character does nothing), and turns the
mode off again while a command runs and when it ends; and copying (Alt-W, Ctrl-Y)."""
import os, sys, tempfile, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ptylib import Session
root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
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
s.send(BEGIN + b'print("ONE\\n")\nprint("a\tb\\n")\x07\x1b[?25h' + END)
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
# A terminal that does not mark pastes sends them as typing. A program that asks for a password flushes the terminal
# input when it turns the echo off (sudo, ssh and getpass all do), so the lines after it would be lost, or taken as
# the password: dksh keeps them and runs them, in order, after the command. getpass stands in for sudo.
ask = "python3 -c \"import getpass; print('G' + 'OT:' + getpass.getpass('Password: '))\""
for label, chunks in (("in one piece", [ask + "\necho AFTER1\necho AFTER2\n"]),
                      ("in pieces 5 ms apart", [ask + "\necho AFT", "ER1\necho AF", "TER2\n"]),
                      ("in pieces 60 ms apart", [ask + "\necho AFT", "ER1\necho AF", "TER2\n"])):
    if "60 ms" in label and sys.platform == "darwin":
        # macOS hands the pieces over with delays of its own (the 5 ms pieces arrived over 30 ms apart there), so a
        # fixed 60 ms gap says nothing about the window; the 5 ms pieces above are the check there.
        print("skip typing %s: macOS delivers pty input with delays of its own" % label)
        continue
    s = start()
    s.clear()
    for i, c in enumerate(chunks):
        s.send(c.encode())
        if i + 1 < len(chunks):
            time.sleep(0.06 if "60 ms" in label else 0.005)
    s.read(2.0)
    asked = s.text()
    check("typing %s: the command asks and nothing was taken as its password" % label,
          "Password:" in asked and "GOT:" not in asked and "AFTER" not in asked.replace("echo AFTER", "").replace("echo AFT", ""), asked)
    s.send(b"hunter2\r")
    s.read(2.0)
    done = s.text()
    check("typing %s: the password is what was typed for it" % label, "GOT:hunter2" in done, done)
    check("typing %s: the lines after the command then run, in order" % label,
          done.find("AFTER1") != -1 and done.find("AFTER2") > done.find("AFTER1") and "Sorry" not in done, done)
    s.close()

# Copying: Alt-W copies the line to Ctrl-Y and to the terminal's clipboard (OSC 52); what was killed on one line comes
# back with Ctrl-Y on a later one.
s = start()
s.clear()
s.send(b"echo copy me")
s.send(b"\x1bw")
s.read(0.6)
check("Alt-W sends the line to the terminal's clipboard", b"\x1b]52;c;ZWNobyBjb3B5IG1l\x07" in s.buf, s.buf[-200:])
s.send(b"\x15")                      # Ctrl-U: the line is gone
s.send(b"\x19")                      # Ctrl-Y: and comes back from what Alt-W kept
s.read(0.5)
check("Ctrl-Y brings back the copied line", s.text().rstrip().endswith("echo copy me"), s.text()[-120:])
s.send(b"\x15")
s.send(b"echo xyz-killed\x15\r")    # kill a whole line, then run the empty one
s.read(0.5)
s.clear()
s.send(b"\x19")
s.read(0.5)
check("Ctrl-Y on a later line brings back what an earlier line killed", "echo xyz-killed" in s.text(), s.text()[-160:])
s.close()

sys.exit(1 if failures else 0)
