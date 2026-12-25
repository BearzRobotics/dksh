#!/usr/bin/env python3
# only: linux -- the refusal is made with a Linux seccomp filter (x86-64)
"""A system that refuses setpgid (SELinux does on some images): dksh must say
so once, keep working, and stay quiet when DKSH_JOB_WARNING=off.

The refusal is made with a seccomp filter (x86-64 only) installed in a small
launcher before dksh starts."""
import ctypes, os, platform, struct, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

if len(sys.argv) > 2 and sys.argv[1] == "--launch":
    # launcher: deny setpgid with EACCES, then become dksh
    NR_SETPGID, EACCES = 109, 13
    ins = [
        (0x20, 0, 0, 4),                                   # ld arch
        (0x15, 1, 0, 0xC000003E),                          # x86_64? skip next if so
        (0x06, 0, 0, 0x7FFF0000),                          # other arch: allow
        (0x20, 0, 0, 0),                                   # ld nr
        (0x15, 0, 1, NR_SETPGID),
        (0x06, 0, 0, 0x00050000 | EACCES),                 # ERRNO(EACCES)
        (0x06, 0, 0, 0x7FFF0000),                          # allow
    ]
    prog = b"".join(struct.pack("HBBI", c, jt, jf, k) for c, jt, jf, k in ins)
    buf = ctypes.create_string_buffer(prog)
    class Fprog(ctypes.Structure):
        _fields_ = [("len", ctypes.c_ushort), ("filter", ctypes.c_void_p)]
    fp = Fprog(len(ins), ctypes.cast(buf, ctypes.c_void_p))
    libc = ctypes.CDLL(None, use_errno=True)
    libc.prctl(38, 1, 0, 0, 0)                             # NO_NEW_PRIVS
    if libc.prctl(22, 2, ctypes.byref(fp)) != 0:           # SECCOMP_MODE_FILTER
        sys.exit(99)
    os.execv(sys.argv[2], sys.argv[2:])

if platform.machine() != "x86_64":
    print("skip: x86-64 only"); sys.exit(0)
from ptylib import Session
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
failures = []
def check(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  {detail!r}"))
    if not cond: failures.append(name)

home = os.path.realpath(tempfile.mkdtemp())
def session(extra):
    env = {"HOME": home, "DKSH_SYSCONFDIR": home + "/no-system-config", "XDG_CONFIG_HOME": home + "/c", "XDG_STATE_HOME": home + "/s",
           "XDG_DATA_HOME": home + "/d", "XDG_DATA_DIRS": home + "/nodata", "NO_COLOR": "", "TERM": "xterm"}
    env.update(extra)
    s = Session([sys.executable, os.path.abspath(__file__), "--launch", DKSH], cwd=home, env=env)
    s.read(0.6); s.clear()
    return s
def run(s, keys, wait=0.8):
    s.clear(); s.send(keys); s.read(wait); return s.text()

s = session({})
out = run(s, "sleep 0.1\r")
check("first job: warning shown", "process groups" in out and "DKSH_JOB_WARNING" in out, out)
out = run(s, "echo second\r")
check("second job: shell works", "second" in out, out)
out = run(s, "sleep 0.1\r")
check("second job: warning not repeated", "process groups" not in out, out)
# the terminal hangs up: the job must still get the HUP, group or not
import subprocess, signal, time
run(s, "sleep 4711 &\r")
before = subprocess.run(["pgrep", "-f", "^sleep 4711$"], capture_output=True, text=True).stdout.split()
os.kill(s.pid, signal.SIGHUP)
time.sleep(1.0)
after = subprocess.run(["pgrep", "-f", "^sleep 4711$"], capture_output=True, text=True).stdout.split()
check("SIGHUP reaches a job that has no group of its own", len(before) == 1 and not after, (before, after))
for p in after: os.kill(int(p), signal.SIGKILL)

s = session({"DKSH_JOB_WARNING": "off"})
out = run(s, "sleep 0.1\r")
check("DKSH_JOB_WARNING=off silences it", "process groups" not in out, out)
s.send("exit\r"); s.read(0.3)

sys.exit(1 if failures else 0)
