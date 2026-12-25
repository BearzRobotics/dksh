#!/usr/bin/env python3
"""A script that is stopped by SIGTERM takes its running programs with it, and a background job it started goes on.
`timeout 10 dksh script` and `kill` of a service left `sleep` behind before.  usage: tests/signals_script.py [dksh]"""
import os, signal, subprocess, sys, tempfile, time
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "zig-out/usr/bin/dksh")
failures = 0
if sys.platform != "linux":
    print("signals_script: skipped (a script's programs end with it through PR_SET_PDEATHSIG, a Linux call; docs/PORTING.md)"); sys.exit(0)
def alive(tag):
    out = subprocess.run(["pgrep", "-f", tag], capture_output=True, text=True).stdout.split()
    return len(out)
def case(name, script, tag_fg, tag_bg):
    global failures
    env = dict(os.environ, HOME=tempfile.mkdtemp())
    p = subprocess.Popen([DKSH, "-c", script], env=env, stdin=subprocess.DEVNULL)
    time.sleep(1.0)
    p.send_signal(signal.SIGTERM); p.wait(); time.sleep(0.5)
    fg, bg = alive(tag_fg), (alive(tag_bg) if tag_bg else 0)
    subprocess.run(["pkill", "-f", "sleep 8[0-9][0-9]\\.5"])
    ok = fg == 0 and (tag_bg is None or bg == 1)
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else f"  (programs left: foreground {fg}, background {bg})"))
    failures += not ok
case("a pipeline ends with the script", "sleep 801.5 | sleep 802.5", "sleep 80[12]\\.5", None)
case("a command substitution's program ends with it", 'var x = $(sleep 803.5)', "sleep 803\\.5", None)
case("a background job goes on", "sleep 804.5 &\nsleep 805.5", "sleep 805\\.5", "sleep 804\\.5")
print("%d failed" % failures); sys.exit(1 if failures else 0)
