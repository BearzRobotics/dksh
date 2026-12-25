#!/usr/bin/env python3
"""Ctrl-C and Ctrl-Z during a `|>` chain on a terminal (docs/shell.md, "Job control and signals").

  * the first Ctrl-C ends the whole statement: the programs are killed, a program that was still to start is not
    started, the prompt comes back, nothing of the statement is left;
  * Ctrl-Z stops the programs of the chain (state T), `jobs` lists the statement as Stopped, `fg` goes on where it
    stopped and the chain finishes with its result, `kill %1` ends it, `bg` refuses it.

The programs are found by an argument no other process has (`sleep 7341`, `yes ZZMARK1`)."""
import os, re, subprocess, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ptylib import Session

root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
failures = []
LOG = []  # what each session showed before it was cleared, for the detail of a failed check
_clear = Session.clear


def _logged_clear(self):
    LOG.append(self.text()[-160:])
    _clear(self)


Session.clear = _logged_clear


def check(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name)
    if not cond:
        print("    " + repr(detail)[:3000])
        failures.append(name)


def procs(*marks):
    """{pid: state} of the processes whose command line holds one of `marks`."""
    out = subprocess.run(["ps", "-ax", "-o", "pid=", "-o", "stat=", "-o", "command="], capture_output=True, text=True).stdout
    found = {}
    for line in out.splitlines():
        m = re.match(r"\s*(\d+)\s+(\S+)\s+(.*)$", line)
        if m and any(k in m.group(3) for k in marks) and "ps -ax" not in m.group(3) and "stage_jobs" not in m.group(3):
            found[int(m.group(1))] = m.group(2)
    return found


def ps_dump():
    """What `ps` shows of the programs of these tests, for the detail of a failed check."""
    out = subprocess.run(["ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "stat=", "-o", "command="], capture_output=True, text=True).stdout
    return [l.strip()[:90] for l in out.splitlines() if re.search(r"sleep 73|ZZMARK|bin/dksh", l) and "ps -ax" not in l and "python" not in l.lower()][:8]


def killall(*marks):
    for pid in procs(*marks):
        try:
            os.kill(pid, 9)
        except ProcessLookupError:
            pass


CURRENT = []  # the open session: while the test waits it must keep reading, as a terminal does


def wait_for(cond, seconds=5.0):
    """Poll `cond`. The terminal is read meanwhile: a pty of the BSDs holds little output, and a shell
    whose output is not read stops at the write (a real terminal always reads)."""
    end = time.time() + seconds
    while time.time() < end:
        if cond():
            return True
        if CURRENT:
            try:
                CURRENT[-1].read(0.05)
            except OSError:
                pass
        time.sleep(0.05)
    return cond()


def session():
    # $PAGER and the host's cat are not part of what is tested: a cat that pages on a terminal (util-core's does, and
    # ignores Ctrl-C while it does) is why the fed program here is `sed -n p`.
    s = Session([DKSH], env={"PS1": "> ", "PAGER": "cat", "BAT_PAGER": "cat"})
    s.read(1.0)
    CURRENT.append(s)
    return s


def alive(s, name):
    s.clear()
    s.send("echo alive-%s\n" % name)
    return s.expect("alive-" + name, 3)


def interrupt_case(name, command, marks):
    s = session()
    s.send(command + "\n")
    t0 = time.time()
    started = wait_for(lambda: len(procs(*marks)) > 0, 20)
    LOG.append("started after %.1f s" % (time.time() - t0))
    s.read(0.3)
    s.clear()
    s.send("\x03")
    gone = wait_for(lambda: len(procs(*marks)) == 0, 5)
    s.read(0.5)
    check(name + ": programs started", started, (procs(*marks), s.text()[-300:], LOG[-4:], ps_dump()))
    check(name + ": the first Ctrl-C ends them all", gone, procs(*marks))
    check(name + ": the prompt is back", alive(s, name.split()[0]), s.text()[-200:])
    killall(*marks)
    s.send("exit\n")
    s.close()


interrupt_case("feeder producer ^C", "command yes ZZMARK1 |> command sleep 7341", ["ZZMARK1", "sleep 7341"])
interrupt_case("silent producer ^C", "command sleep 7342 |> command sed -n p", ["sleep 7342"])
interrupt_case("count ^C", "command sleep 7343 |> count", ["sleep 7343"])
interrupt_case("endless to program ^C", "command yes ZZMARK2 |> command sed -n p |> count", ["ZZMARK2"])

# Ctrl-Z, jobs, fg, ^C
s = session()
s.send("command sleep 7345 |> count\n")
wait_for(lambda: len(procs("sleep 7345")) > 0)
s.read(0.3)
s.clear()
s.send("\x1a")
stopped = wait_for(lambda: all("T" in st for st in procs("sleep 7345").values()) and procs("sleep 7345"))
check("Ctrl-Z stops the program of a chain", stopped, procs("sleep 7345"))
check("Ctrl-Z reports the job", s.expect("Stopped", 10), (s.text()[-200:], ps_dump()))
s.clear()
s.send("jobs\n")
s.read(0.6)
check("jobs lists the chain as one job", "Stopped" in s.text() and "sleep 7345 |> count" in s.text(), s.text()[-200:])
s.clear()
s.send("bg\n")
s.read(0.6)
check("bg refuses it", "cannot run in the background" in s.text() and all("T" in st for st in procs("sleep 7345").values()), s.text()[-300:])
s.clear()
s.send("fg\n")
resumed = wait_for(lambda: procs("sleep 7345") and all("T" not in st for st in procs("sleep 7345").values()))
check("fg goes on", resumed, (procs("sleep 7345"), s.text()[-200:], LOG[-5:], ps_dump()))
s.send("\x03")
gone = wait_for(lambda: len(procs("sleep 7345")) == 0)
s.read(0.5)
check("Ctrl-C ends it after fg", gone, procs("sleep 7345"))
check("the prompt is back", alive(s, "a"))
killall("sleep 7345")
s.send("exit\n")
s.close()

# a chain that finishes after fg gives its result
s = session()
s.send("command sleep 3 |> count\n")
s.read(1.0)
s.send("\x1a")
s.read(1.0)
s.clear()
s.send("fg\n")
s.read(5.0)
check("fg: the chain finishes and prints its result", re.search(r"^0\s*$", s.text(), re.M) is not None, s.text()[-200:])
check("the prompt is back after the result", alive(s, "b"))
s.send("exit\n")
s.close()

# kill %1 ends a stopped chain and the programs
s = session()
s.send("command yes ZZMARK3 |> command sleep 7346\n")
wait_for(lambda: len(procs("sleep 7346")) > 0)
s.read(0.3)
s.send("\x1a")
wait_for(lambda: all("T" in st for st in procs("sleep 7346", "ZZMARK3").values()) and procs("sleep 7346"))
s.expect("Stopped", 3)
check("both programs of a fed chain stop", procs("sleep 7346") and all("T" in st for st in procs("sleep 7346").values()), procs("sleep 7346", "ZZMARK3"))
s.clear()
s.send("kill %1\n")
gone = wait_for(lambda: len(procs("sleep 7346", "ZZMARK3")) == 0)
s.read(0.5)
check("kill %1 ends the chain and its programs", gone, procs("sleep 7346", "ZZMARK3"))
check("the prompt is back after kill", alive(s, "c"))
killall("sleep 7346", "ZZMARK3")
s.send("exit\n")
s.close()

# a quiet source after a fed program started: the shell waits on the source, and Ctrl-C and Ctrl-Z reach the program
s = session()
s.send("command sh -c 'echo x; exec sleep 7347' |> command sed -n p\n")
wait_for(lambda: len(procs("sleep 7347")) > 0)
s.read(0.5)
s.send("\x03")
gone = wait_for(lambda: len(procs("sleep 7347")) == 0)
s.read(0.5)
check("quiet source, fed program: Ctrl-C ends both and gives the prompt back", gone and alive(s, "d"), (procs("sleep 7347"), s.text()[-200:], ps_dump()))
killall("sleep 7347")
s.clear()
s.send("command sh -c 'echo x; exec sleep 7348' |> command sed -n p\n")
wait_for(lambda: len(procs("sleep 7348")) > 0)
s.read(0.5)
s.clear()
s.send("\x1a")
check("quiet source, fed program: Ctrl-Z stops the chain and reports the job", s.expect("Stopped", 5), (s.text()[-200:], ps_dump()))
s.clear()
s.send("kill %1\n")
gone = wait_for(lambda: len(procs("sleep 7348")) == 0)
s.read(0.5)
check("quiet source, fed program: kill %1 ends the source", gone, procs("sleep 7348"))
check("the prompt is back after that kill", alive(s, "e"))
killall("sleep 7347", "sleep 7348")
s.send("exit\n")
s.close()

print()
print("%d failed" % len(failures))
sys.exit(1 if failures else 0)
