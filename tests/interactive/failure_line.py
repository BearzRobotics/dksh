#!/usr/bin/env python3
"""A failed command at the prompt (when failures stop, `set -e`) gets one line, not the
boxed report; scripts keep the box; DKSH_ERROR_STYLE=full brings the box back."""
import os, shutil, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ptylib import Session

root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
failures = []


def check(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  {detail!r}"))
    if not cond:
        failures.append(name)


home = os.path.realpath(tempfile.mkdtemp())
os.makedirs(home + "/.config/dksh")
open(home + "/.config/dksh/dkshrc.dksh", "w").write('fn prompt() { return "PS> " }\n')
open(home + "/fail.dksh", "w").write("cat nosuchfile\n")
os.makedirs(home + "/bin")
open(home + "/bin/crash", "w").write("#!/bin/sh\nexit 139\n")
os.chmod(home + "/bin/crash", 0o755)
# `dksh` on the PATH is the one under test, not whatever the system has installed.
os.symlink(DKSH, home + "/bin/dksh")
ls_status = "2" if sys.platform.startswith("linux") else "1"  # GNU ls says 2 for a missing file, BSD ls says 1


def session(extra=None):
    env = {"HOME": home, "DKSH_SYSCONFDIR": home + "/no-system-config", "XDG_CONFIG_HOME": home + "/.config",
           "XDG_STATE_HOME": home + "/.state", "TERM": "xterm", "USER": "tester", "NO_COLOR": "1",
           "PATH": home + "/bin:/usr/bin:/bin"}
    env.update(extra or {})
    s = Session([DKSH], cwd=home, env=env, cols=100)
    s.read(0.6)
    s.clear()
    return s


def run(s, line, wait=0.9):
    s.clear()
    s.send(line + "\r")
    s.read(wait)
    return s.text()


try:
    s = session()
    check("by default a failed command at the prompt prints only the program's message",
          "error:" not in run(s, "cat nosuchfile") and "status 1" not in s.text())
    run(s, "set -e")
    out = run(s, "false")
    check("with set -e a failed command is one line", "status 1: false" in out and "-->" not in out and "error" not in out, out)
    out = run(s, "cat nosuchfile")
    check("one line, after the program's own message", out.count("status 1:") == 1 and "-->" not in out and "No such file" in out, out)
    out = run(s, "true | false")
    check("in a pipeline the failing command is named", "status 1: false" in out and "-->" not in out, out)
    run(s, "fn f() { ls /nosuch }")
    out = run(s, "f")
    check("inside a function typed at the prompt: the command and the function", f"status {ls_status}: ls /nosuch (in f())" in out and "-->" not in out, out)
    out = run(s, "crash")
    check("a status with a meaning says it", "status 139 (crashed: segmentation fault" in out and "-->" not in out, out)
    out = run(s, "status")
    check("bare status still shows the last status", out.split("\n")[1].strip() == "139" or "139" in out, out)
    out = run(s, "source fail.dksh")
    check("a sourced file keeps the full report", "error: command failed with status 1: cat nosuchfile" in out and "fail.dksh:1:1" in out, out)
    out = run(s, "dksh fail.dksh")
    check("a script run from the prompt keeps the full report", "error: command failed with status 1: cat nosuchfile" in out and "fail.dksh:1:1" in out, out)
    s.close()

    s = session({"DKSH_ERROR_STYLE": "full"})
    run(s, "set -e")
    out = run(s, "cat nosuchfile")
    check("DKSH_ERROR_STYLE=full brings the box back", "error: command failed with status 1: cat nosuchfile" in out and "<stdin>:1:1" in out, out)
    s.close()

    s = session({"NO_COLOR": ""})
    run(s, "set -e")
    s.clear(); s.send("false\r"); s.read(0.9)
    raw = s.buf.decode(errors="replace")
    check("the line is in the error color", "\x1b[" in raw.split("false", 1)[1] and "status 1: false" in raw, raw[-200:])
    s.close()

    s = session()
    run(s, "set -e")
    out = run(s, "nosuchcmd")
    check("a command that is not found keeps its own message and hint", "command not found: nosuchcmd" in out and "-->" in out, out)
    s.close()
finally:
    shutil.rmtree(home, ignore_errors=True)

print(f"\nfailure line tests: {len(failures)} failed")
sys.exit(1 if failures else 0)
