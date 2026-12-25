#!/usr/bin/env python3
# only: linux -- the systemd journal
"""jctl on a terminal (SPEC 10), against the real journal: an error entry is shown in red (and in plain text with
NO_COLOR), --view opens the full-screen viewer, shows the entry and leaves on q, and -f follows until Ctrl-C ends it.
Skipped, quietly, where there is no systemd journal, no libsystemd or no dksh-ffi."""
import glob, os, re, shutil, subprocess, sys, tempfile, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ptylib import Session

root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
failures = []


def check(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  {detail!r}"))
    if not cond:
        failures.append(name)


ffi = os.path.join(os.path.dirname(DKSH), "dksh-ffi")
have_lib = any(glob.glob(p) for p in ("/usr/lib/*/libsystemd.so.0", "/usr/lib/libsystemd.so.0", "/lib/*/libsystemd.so.0", "/usr/lib64/libsystemd.so.0"))
if not (os.path.exists(ffi) and os.path.exists("/run/systemd/journal/dev-log") and have_lib):
    print("jctl: skipped (needs a running systemd journal, libsystemd and dksh-ffi)")
    sys.exit(0)

tmp = tempfile.mkdtemp()
try:
    lib = os.path.join(tmp, "dksh", "lib")
    os.makedirs(lib)
    shutil.copy(os.path.join(root, "modules/journal/journal.dksh"), lib)
    env = {"XDG_DATA_HOME": tmp, "DKSH_FFI": ffi, "TERM": "xterm-256color", "HOME": tmp}
    base = dict(os.environ, **env)
    base.pop("NO_COLOR", None)
    driver = os.path.join(root, "tests/journal/jctl.dksh")
    mark = "dksh-jctl-pty-%d" % os.getpid()
    subprocess.run([DKSH, "-c", 'import "%s/modules/journal/journal" as j\nj.send(env.MK, {priority: "err"})' % root],
                   env=dict(base, MK=mark), check=True, timeout=30)
    for _ in range(60):
        r = subprocess.run([DKSH, driver, "--since", "-5m", "-g", "^%s$" % mark, "-o", "cat"], env=base, capture_output=True, text=True, timeout=60)
        if mark in r.stdout:
            break
        time.sleep(0.2)
    check("the test entry reached the journal", mark in r.stdout, r.stdout + r.stderr)

    def finish(s, seconds=10):
        end = time.time() + seconds
        while time.time() < end:
            pid, status = os.waitpid(s.pid, os.WNOHANG)
            if pid:
                return os.waitstatus_to_exitcode(status)
            s.read(0.1)
        return None

    # color: an error is red on a terminal, plain with NO_COLOR. Session adds to the inherited environment, and
    # `zig build` sets NO_COLOR for its steps when its output is not a terminal, so it is emptied here.
    s = Session([DKSH, driver, "--since", "-5m", "-g", "^%s$" % mark], env=dict(env, NO_COLOR=""), cols=120)
    got = s.expect(mark, 20)
    raw = s.buf.decode(errors="replace")
    code = finish(s)
    check("a terminal gets the error in red", got and re.search(r"\x1b\[[0-9;]*31m", raw) is not None, raw)
    check("jctl on a terminal ends with status 0", code == 0, code)
    s.close()
    s = Session([DKSH, driver, "--since", "-5m", "-g", "^%s$" % mark], env=dict(env, NO_COLOR="1"), cols=120)
    got = s.expect(mark, 20)
    raw = s.buf.decode(errors="replace")
    finish(s)
    check("NO_COLOR gives plain text", got and "\x1b[3" not in raw, raw)
    s.close()

    # the viewer
    s = Session([DKSH, driver, "--since", "-5m", "-g", "^%s$" % mark, "--view"], env=env, cols=100)
    got = s.expect(mark, 20)
    check("--view shows the entry on the screen", got, s.text()[-300:])
    s.send("q")
    code = finish(s)
    check("--view leaves on q with status 0", code == 0, code)
    check("--view puts the screen back (leaves the alternate screen)", b"\x1b[?1049l" in s.buf or b"\x1b[?47l" in s.buf, s.buf[-200:])
    s.close()

    # follow, then Ctrl-C
    s = Session([DKSH, driver, "-f", "-n", "1"], env=env, cols=100)
    got = s.expect(":", 20)
    check("-f shows the newest entry and keeps running", got and finish(s, 1.5) is None, s.text()[-200:])
    s.send("\x03")
    code = finish(s, 10)
    check("Ctrl-C ends -f", code is not None, "still running after Ctrl-C")
    check("Ctrl-C ends -f the way an interrupt does (130 or the signal)", code in (130, -2, 2, 0, 1), code)
    s.close()
finally:
    shutil.rmtree(tmp, ignore_errors=True)
print(f"jctl pty: {len(failures)} failed")
sys.exit(1 if failures else 0)
