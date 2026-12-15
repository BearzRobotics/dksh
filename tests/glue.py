#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The `log` group, retry/waitFor/timeout, time.duration/time.since and `hash`.

Usage: glue.py /path/to/dksh

Each script runs in its own empty directory with a small environment.
"""
import os
import re
import stat
import subprocess
import sys
import tempfile
import time

dksh = os.path.abspath(sys.argv[1])
failed = 0


def check(name, ok, detail=""):
    global failed
    print(("ok   " if ok else "FAIL ") + name)
    if not ok:
        failed += 1
        if detail:
            print("     " + str(detail).strip().replace("\n", "\n     ")[:700])


def run(source, env_extra=None, path="/usr/bin:/bin", timeout=60):
    with tempfile.TemporaryDirectory() as tmp:
        tmp = os.path.realpath(tmp)
        with open(os.path.join(tmp, "t.dksh"), "w") as f:
            f.write(source)
        env = {"PATH": path, "HOME": tmp, "XDG_STATE_HOME": tmp, "LC_ALL": "C.UTF-8", "TZ": "UTC"}
        env.update(env_extra or {})
        t0 = time.time()
        r = subprocess.run([dksh, "t.dksh"], cwd=tmp, env=env, capture_output=True, text=True,
                           stdin=subprocess.DEVNULL, timeout=timeout)
        r.seconds = time.time() - t0
        r.dir = tmp
        r.files = {n: open(os.path.join(tmp, n)).read() for n in os.listdir(tmp) if n != "t.dksh" and os.path.isfile(os.path.join(tmp, n))}
        return r


# ------------------------------------------------------------------ log
r = run('log.debug("d")\nlog.info("i", 1)\nlog.warn("w")\nlog.error("e")\n')
check("log: the default level shows info and up, on stderr, plain off a terminal",
      r.stdout == "" and r.stderr == "INFO: i 1\nWARN: w\nERROR: e\n" and r.returncode == 0, r.stderr)
r = run('log.setup({level: "debug"})\nlog.debug("d")\nprint("${log.level()}\\n")\n')
check("log: level debug shows debug", r.stderr == "DEBUG: d\n" and r.stdout == "debug\n", r.stderr)
r = run('log.setup({level: "error"})\nlog.warn("w")\nlog.error("e")\n')
check("log: error hides warn", r.stderr == "ERROR: e\n", r.stderr)
r = run('log.setup({level: "off"})\nlog.error("e")\nprint("${log.level()}\\n")\nlog.level("warn")\nlog.info("x")\nlog.warn("y")\n')
check("log: off, and log.level(name) sets it", r.stderr == "WARN: y\n" and r.stdout == "off\n", r.stderr)
r = run('log.info("x")\nprint("${log.level()}\\n")', {"DKSH_LOG_LEVEL": "warn"})
check("log: DKSH_LOG_LEVEL sets the first level", r.stderr == "" and r.stdout == "warn\n", r.stderr)
r = run('log.info("x")', {"DKSH_LOG_LEVEL": "loud"})
check("log: a bad DKSH_LOG_LEVEL is said once and info is used", "DKSH_LOG_LEVEL=loud" in r.stderr and "INFO: x" in r.stderr, r.stderr)
r = run('log.setup({timestamps: true})\nlog.warn("w")\n')
check("log: timestamps are ISO 8601 with an offset",
      re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(Z|[+-]\d\d:\d\d) WARN: w\n", r.stderr) is not None, r.stderr)
r = run('log.setup({file: "out.log", level: "warn"})\nlog.info("a")\nlog.warn("b", 2)\nlog.error("c")\n')
lines = r.files.get("out.log", "").splitlines()
check("log: file gets passing lines, plain, with a timestamp",
      len(lines) == 2 and re.fullmatch(r"\d{4}-\d\d-\d\dT\S+ WARN: b 2", lines[0]) and lines[1].endswith(" ERROR: c")
      and "\x1b" not in r.files["out.log"], r.files)
r = run('log.fatal("cannot go on", 7)\nprint("after\\n")\n')
check("log: fatal ends the script with status 1", r.returncode == 1 and r.stderr == "FATAL: cannot go on 7\n" and r.stdout == "", (r.returncode, r.stderr))
r = run('log.setup({level: "off"})\nlog.fatal("x")\n')
check("log: fatal with the level off still ends the script", r.returncode == 1 and r.stderr == "", (r.returncode, r.stderr))
r = run('try { log.setup({colour: true}) } catch (e) { print("${e.message}\\n") }\ntry { log.setup({level: "loud"}) } catch (e) { print("${e.message}\\n") }\n')
check("log: unknown option and bad level are errors that name them",
      "unknown option `colour`" in r.stdout and "`loud` is not a level" in r.stdout, r.stdout)
r = run('log.info("x")', {"NO_COLOR": ""})
check("log: no color when not a terminal", "\x1b" not in r.stderr, repr(r.stderr))
# a fake logger: journal on and off
with tempfile.TemporaryDirectory() as bindir:
    bindir = os.path.realpath(bindir)
    out = os.path.join(bindir, "calls")
    lg = os.path.join(bindir, "logger")
    with open(lg, "w") as f:
        f.write('#!/bin/sh\nprintf "%s|" "$@" >> ' + out + '\necho >> ' + out + '\n')
    os.chmod(lg, 0o755)
    r = run('log.setup({journal: true, name: "backup"})\nlog.warn("disk", "full")\nlog.debug("quiet")\n', path=bindir + ":/usr/bin:/bin")
    calls = open(out).read() if os.path.exists(out) else ""
    check("log: journal runs logger with the name, priority and message",
          calls == "-t|backup|-p|user.warning|--|disk full|\n" and r.returncode == 0, calls)
r = run('log.setup({journal: true})\nlog.warn("x")\nprint("fine\\n")\n', path="/nonexistent")
check("log: journal without logger on PATH is skipped silently", r.returncode == 0 and r.stdout == "fine\n" and r.stderr == "WARN: x\n", (r.returncode, r.stderr))

# ----------------------------------------------------------- duration, since
r = run('for (t in ["1h30m", "90s", "2d", "1.5h", "250ms", "1d2h", "1w"]) { print("${time.duration(t)} ") }\nprint("\\n")\n')
check("time.duration: units and sums", r.stdout.split() == ["5400.0", "90.0", "172800.0", "5400.0", "0.25", "93600.0", "604800.0"], r.stdout + r.stderr)
r = run('try { time.duration("soon") } catch (e) { print("${e.message}\\n") }\n')
check("time.duration: bad text names it", "`soon` is not a duration" in r.stdout, r.stdout)
r = run('var s = time.since(time.now())\nvar a = time.since(time.at(time.now().unix - 100))\nvar b = time.since(time.now().unix - 50)\nprint("${s >= 0.0 && s < 5.0} ${a > 99.0 && a < 105.0} ${b > 49.0 && b < 55.0}\\n")\n')
check("time.since: datetime and epoch seconds", r.stdout == "true true true\n", r.stdout + r.stderr)

# ------------------------------------------------------------------- retry
r = run('var n = 0\nvar v = flow.retry(5, fn() {\n  n += 1\n  if (n < 3) { error("not yet ${n}") }\n  return n\n})\nprint("${v}\\n")\n')
check("retry: returns the value of the first success", r.stdout == "3\n", r.stdout + r.stderr)
r = run('var n = 0\ntry { flow.retry(3, fn() { n += 1\n error("fail ${n}") }) } catch (e) { print("${e.message} ${n}\\n") }\n')
check("retry: the last error is raised after all the tries", r.stdout == "fail 3 3\n", r.stdout + r.stderr)
r = run('var n = 0\nflow.retry(3, fn() { n += 1\n if (n < 3) { error("x") } }, {delay: 0.2, backoff: 2})\nprint("ok\\n")\n')
check("retry: delay and backoff wait 0.2 then 0.4 seconds", r.stdout == "ok\n" and 0.55 <= r.seconds < 3, r.seconds)
r = run('try { flow.retry(0, fn() {}) } catch (e) { print("${e.message}\\n") }\ntry { flow.retry(2, fn() {}, {wait: 1}) } catch (e) { print("${e.message}\\n") }\n')
check("retry: bad arguments are errors", "at least 1" in r.stdout and "unknown option `wait`" in r.stdout, r.stdout)
r = run('flow.retry(3, fn() { exit(4) })\n')
check("retry: exit is not retried", r.returncode == 4, r.returncode)

# ----------------------------------------------------------------- waitFor
r = run('var n = 0\nprint("${flow.waitFor(fn() { n += 1\n return n >= 3 }, 5, 0.05)}\\n")\n')
check("waitFor: true when the function says so", r.stdout == "true\n", r.stdout + r.stderr)
r = run('print("${flow.waitFor(fn() { return false }, 0.3, 0.05)}\\n")\n')
check("waitFor: false when the time is up", r.stdout == "false\n" and 0.25 <= r.seconds < 5, (r.stdout, r.seconds))

# ----------------------------------------------------------------- timeout
r = run('print("${flow.timeout(5, fn() { return 7 })}\\n")\n')
check("timeout: gives the function's value", r.stdout == "7\n", r.stdout + r.stderr)
r = run('try { flow.timeout(0.3, fn() { var i = 0\n while (true) { i += 1 } }) } catch (e) { print("${e.message}\\n") }\nprint("after\\n")\n', timeout=30)
check("timeout: a busy loop is stopped", r.stdout == "timed out after 0.3 seconds\nafter\n" and r.seconds < 10, (r.stdout, r.stderr, r.seconds))
r = run('try { flow.timeout(0.3, fn() { sleep(30) }) } catch (e) { print("${e.message}\\n") }\n', timeout=40)
check("timeout: sleep is cut short", r.stdout == "timed out after 0.3 seconds\n" and r.seconds < 10, (r.stdout, r.stderr, r.seconds))
r = run('try { flow.timeout(0.3, fn() { sh -c "sleep 30" }) } catch (e) { print("${e.message}\\n") }\nprint("after\\n")\n', timeout=40)
check("timeout: a running program is stopped", r.stdout == "timed out after 1 seconds\nafter\n".replace("1 seconds", "0.3 seconds") and r.seconds < 15, (r.stdout, r.stderr, r.seconds))
r = run('try { flow.timeout(0.3, fn() { sh -c "trap \'\' TERM; sleep 30" }) } catch (e) { print("${e.message}\\n") }\n', timeout=60)
check("timeout: a program that ignores TERM is killed", r.stdout.startswith("timed out after 0.3") and r.seconds < 20, (r.stdout, r.stderr, r.seconds))
r = run('try { var o = flow.timeout(0.3, fn() { return $(sh -c "sleep 30") }) } catch (e) { print("${e.message}\\n") }\n', timeout=40)
check("timeout: a captured program is stopped", r.stdout.startswith("timed out after 0.3") and r.seconds < 15, (r.stdout, r.stderr, r.seconds))
r = run('flow.timeout(0.2, fn() { sleep(30) })\nprint("no\\n")\n', timeout=40)
check("timeout: uncaught, it ends the script with an error", r.returncode != 0 and "timed out after 0.2 seconds" in r.stderr and r.stdout == "", (r.returncode, r.stderr))
r = run('print("${flow.timeout(10, fn() { return flow.timeout(0.2, fn() { sleep(30) }) })}\\n")\n', timeout=40)
check("timeout: nested limits end the inner one first", r.returncode != 0 and "timed out after 0.2 seconds" in r.stderr, (r.stdout, r.stderr))
r = run('flow.timeout(5, fn() { sleep(0.1) })\nsleep(0.5)\nprint("fine\\n")\n')
check("timeout: nothing fires after the function is done", r.stdout == "fine\n" and r.returncode == 0, r.stderr)
r = run('try { flow.timeout(0, fn() {}) } catch (e) { print("${e.message}\\n") }\n')
check("timeout: the seconds must be more than 0", "more than 0" in r.stdout, r.stdout)

# -------------------------------------------------------------------- hash
r = run('print("${hash.sha256("abc")}\\n${hash.sha256("")}\\n")\nfile.write("f", "abc")\nprint("${hash.sha256File("f")}\\n")\n')
check("hash: sha256 of text and of a file",
      r.stdout == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\n"
      "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855\n"
      "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\n", r.stdout + r.stderr)
r = run('try { hash.sha256File("missing") } catch (e) { print("${e.message}\\n") }\n')
check("hash: a missing file is an error that names it", "missing" in r.stdout, r.stdout)

# ----------------------------------------------- time.when, Windows times, line ends
r = run('env.TZ = "UTC0"\nfor (t in ["2026-12-14 09:00", "2026-12-14", "@86400", "2026-12-14T09:00:00Z"]) { print("${time.when(t).unix} ") }\nprint("\\n")\n')
check("time.when: date and time, date, @SECONDS, an offset form", r.stdout.split() == ["1797238800", "1797206400", "86400", "1797238800"], r.stdout + r.stderr)
r = run('var a = time.when("-2h").unix\nvar b = time.when("90m ago").unix\nvar n = time.when("now").unix\nprint("${n - a >= 7199 && n - a <= 7201} ${n - b >= 5399 && n - b <= 5401} ${time.when("+1d").unix - n >= 86399}\\n")\n')
check("time.when: -2h, 90m ago, +1d are counted from now", r.stdout == "true true true\n", r.stdout + r.stderr)
r = run('env.TZ = "UTC0"\nvar today = time.when("today")\nprint("${time.when("tomorrow").unix - today.unix} ${today.unix - time.when("yesterday").unix} ${time.when("10:30").unix - today.unix} ${today.hour}\\n")\n')
check("time.when: today, yesterday, tomorrow and a time of today", r.stdout == "86400 86400 37800 0\n", r.stdout + r.stderr)
r = run('for (t in ["banana", "", "-", "+x", "@", "@x", "5x ago"]) { try { time.when(t) } catch (e) { print("${text.startsWith(e.message, "time.when: ")} ") } }\nprint("\\n")\ntry { time.when(5) } catch (e) { print("${e.message}\\n") }\n')
check("time.when: text it cannot read is an error that names the function", r.stdout.split("\n")[0].split() == ["true"] * 7 and "must be a string" in r.stdout, r.stdout + r.stderr)
r = run('env.TZ = "UTC0"\nvar d = time.fromFiletime(133801234567890000)\nprint("${d} ${d.unix} ${time.toFiletime(d)} ${time.toFiletime(0)} ${time.toFiletime(time.parse("1601-01-01T00:00:00Z"))}\\n")\n')
check("time.fromFiletime and toFiletime: the Windows epoch and 100ns ticks", r.stdout == "2024-12-31T12:57:36.789Z 1735649856 133801234567890000 116444736000000000 0\n", r.stdout + r.stderr)
r = run('try { time.fromFiletime(1.5) } catch (e) { print("${e.message}\\n") }\ntry { time.toFiletime(time.parse("10:30")) } catch (e) { print("${e.message}\\n") }\ntry { time.fromFiletime(9223372036854775807) } catch (e) { print("${e.message}\\n") }\n')
check("time.fromFiletime and toFiletime: refusals say what is wrong", r.stdout.count("time.") == 3 and "whole number" in r.stdout and "no date" in r.stdout and "outside the years" in r.stdout, r.stdout + r.stderr)
r = run('var d = time.fromDos(0x5A8E6000)\nprint("${d} ${time.toDos(d) == 0x5A8E6000} ${time.toDos(time.parse("1980-01-01T00:00:00")) == 0x00210000} ${time.toDos(time.parse("2025-04-14T12:00:01"))== 0x5A8E6000}\\n")\n')
check("time.fromDos and toDos: the packed date and time, odd seconds down", r.stdout == "2025-04-14T12:00:00 true true true\n", r.stdout + r.stderr)
r = run('for (n in [0, 0x00210000 - 1, -1, 4294967296, 0x5A8E6000 | 0x1F]) { try { time.fromDos(n) } catch (e) { print("bad ") } }\nprint("\\n")\ntry { time.toDos(time.parse("1970-01-01")) } catch (e) { print("${e.message}\\n") }\ntry { time.toDos(time.parse("10:30")) } catch (e) { print("${e.message}\\n") }\n')
check("time.fromDos and toDos: invalid values and years out of range are errors", r.stdout.split("\n")[0].split().count("bad") >= 4 and "1980 to 2107" in r.stdout and "no date" in r.stdout, r.stdout + r.stderr)
r = run('var a = "a\\r\\nb\\r\\n\\rc\\r"\nvar u = text.dos2unix(a)\nprint("${bytes.toInts(u)} ${bytes.toInts(text.unix2dos("a\\nb\\r\\nc\\n"))} ${text.unix2dos(text.unix2dos("x\\ny")) == "x\\r\\ny"} ${text.dos2unix(text.unix2dos("p\\nq\\n")) == "p\\nq\\n"} ${text.dos2unix("") == ""}\\n")\n')
check("text.dos2unix and unix2dos: CR LF both ways, a lone CR stays, nothing is doubled",
      r.stdout == "[97, 10, 98, 10, 13, 99, 13] [97, 13, 10, 98, 13, 10, 99, 13, 10] true true true\n", r.stdout + r.stderr)
r = run('file.write("w.txt", "one\\r\\ntwo\\r\\n")\nfile.write("w.txt", text.dos2unix(file.read("w.txt")))\nprint("${len(file.read("w.txt"))}\\n")\ntry { text.dos2unix(5) } catch (e) { print("${e.message}\\n") }\n')
check("text.dos2unix: converts a file's text; a non-string is an error", r.stdout.startswith("8\n") and "text.dos2unix: needs a string" in r.stdout, r.stdout + r.stderr)

print()
print(f"{failed} failed")
sys.exit(1 if failed else 0)
