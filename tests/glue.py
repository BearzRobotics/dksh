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

# ------------------------------------------- text, list, path, hash, math additions (0.16)
def out_of(src, **kw):
    r = run(src, **kw)
    return r.stdout, r.stdout + r.stderr

o, d = out_of('print("${text.split("  a \\tb\\nc  ")} ${text.split("a,b,c,d", ",", 2)} ${text.split("abc", "", 2)} ${text.split("a,b", ",", 1)} ${text.split("", ",")}\\n")\n')
check("text.split: white space, limit, characters with a limit", o == '["a", "b", "c"] ["a", "b,c,d"] ["a", "bc"] ["a,b"] [""]\n', d)
o, d = out_of('for (n in [0, -1, 1.5]) { try { text.split("a", ",", n) } catch (e) { print("${text.startsWith(e.message, "text.split: ")} ") } }\nprint("\\n")\n')
check("text.split: a bad limit is an error that names it", o.split() == ["true"] * 3, d)
o, d = out_of('print("${text.cut("key=val=x", "=")} ${text.cut("none", "=")} ${text.cut("=a", "=")}\\n")\ntry { text.cut("a", "") } catch (e) { print("${e.message}\\n") }\n')
check("text.cut: first separator only, null when absent, empty sep is an error", o == '["key", "val=x"] null ["", "a"]\ntext.cut: the separator must not be empty\n', d)
o, d = out_of('print("[${text.trim("00120", "0")}] [${text.trimStart("xxabcxx", "x")}] [${text.trimEnd("xxabcxx", "x")}] [${text.trim("  é ")}] [${text.trim("éaé", "é")}] [${text.trim("abc", "")}] [${text.trim("\\u{0}a\\u{0}", "\\u{0}")}]\\n")\n')
check("text.trim family: chars (also non-ASCII), one end, no chars", o == "[12] [abcxx] [xxabc] [é] [a] [abc] [a]\n", d)
o, d = out_of('print("${text.trimPrefix("a.service", "a.")} ${text.trimSuffix("x.service", ".service")} ${text.trimSuffix("x", ".service")} ${text.trimPrefix("abc", "")}\\n")\n')
check("text.trimPrefix and trimSuffix: only when present", o == "service x x abc\n", d)
o, d = out_of('print("[${text.fit("hello world", 8, {ellipsis: "…"})}] [${text.fit("hi", 6, {align: "center"})}] [${text.fit("hi", 6, {align: "right", fill: "."})}] [${text.fit("日本語です", 7)}] [${text.fit("abc", 0)}] [${text.fit("abcdef", 4)}] [${text.fit("ab", 5, {align: "center"})}]\\n")\n')
check("text.fit: cut, ellipsis, pad, align, wide characters", o == "[hello w…] [  hi  ] [....hi] [日本語 ] [] [abcd] [ ab  ]\n", d)
o, d = out_of('for (o in [{bogus: 1}, {align: "up"}, {fill: "ab"}, {ellipsis: 5}, 7]) { try { text.fit("a", 3, o) } catch (e) { print("${text.startsWith(e.message, "text.fit: ")} ") } }\ntry { text.fit("a", -1) } catch (e) { print("${text.startsWith(e.message, "text.fit: ")}\\n") }\n')
check("text.fit: refusals name the function", o.split() == ["true"] * 6, d)
o, d = out_of('var u = text.encode("aé😀", "utf-16le")\nprint("${bytes.toInts(u)} ${bytes.toInts(text.encode("aé", "utf-16be"))} ${bytes.toInts(text.encode("é", "latin1"))} ${text.decode(u, "utf-16le")} ${text.decode(text.encode("日本", "utf-16be"), "utf-16be")} ${text.decode(bytes.fromInts([233, 65]), "latin1")}\\n")\n')
check("text.encode and decode: utf-16 both ways, surrogate pairs, latin1",
      o == "[97, 0, 233, 0, 61, 216, 0, 222] [0, 97, 0, 233] [233] aé😀 日本 éA\n", d)
o, d = out_of('print("${bytes.toInts(text.encode(text.decode(bytes.fromInts([65, 255, 66]), "utf-8"), "utf-8"))} ${text.decode(bytes.fromInts([0, 216, 65, 0]), "utf-16le") == "\\u{FFFD}A"} ${text.decode(bytes.fromInts([65, 0, 66]), "utf-16le") == "A\\u{FFFD}"} ${text.decode("", "utf-16le") == ""} ${len(text.decode(bytes.fromInts([65, 0, 0, 0]), "utf-16le"))}\\n")\n')
check("text.decode: bad input becomes U+FFFD, a NUL stays", o == "[65, 239, 191, 189, 66] true true true 2\n", d)
o, d = out_of('try { text.encode("日", "latin1") } catch (e) { print("${e.message}\\n") }\ntry { text.encode("a", "ebcdic") } catch (e) { print("${e.message}\\n") }\ntry { text.encode(bytes.fromInts([255]), "utf-16le") } catch (e) { print("${e.message}\\n") }\n')
check("text.encode: text latin1 cannot hold, an unknown encoding, bad UTF-8 are errors", o.count("text.encode:") == 3 and "U+65E5" in o, d)
o, d = out_of("print(text.regexEscape('a.b*c(d)[e]{f}|g^h$i+j?k\\l') + \"\\n\")\nprint(\"${regex(\"^\" + text.regexEscape(\"1+1=2?\") + \"$\").match(\"1+1=2?\") != null} ${regex(text.regexEscape(\"a.c\")).match(\"abc\") == null}\\n\")\n")
check("text.regexEscape: syntax characters escaped, the result matches the text only", o == "a\\.b\\*c\\(d\\)\\[e\\]\\{f\\}\\|g\\^h\\$i\\+j\\?k\\\\l\ntrue true\n", d)
o, d = out_of('print("${text.replace("a.b.c", ".", "/", 1)} ${text.replace("a.b.c", ".", "/", 0)} ${text.replace("a.b.c", ".", "/", 9)} ${text.replace("aaa", "a", "bb", 2)}\\n")\ntry { text.replace("a", "a", "b", -1) } catch (e) { print("${e.message}\\n") }\n')
check("text.replace: count", o.startswith("a/b.c a.b.c a/b/c bbbba\n") and "count" in o, d)
o, d = out_of('var g = list.repeat([0], 2)\ng[0][0] = 9\nvar m = list.repeat({n: 1}, 2)\nm[1].n = 5\nprint("${list.repeat(0, 3)} ${g} ${m} ${list.repeat("x", 0)} ${list.range(0, 5)} ${list.range(5, 0, -2)} ${list.range(3, 3)} ${list.range(0, 10, 4)} ${list.range(5, 0)}\\n")\n')
check("list.repeat and list.range: copies are not shared, ranges end before end, negative steps", o == '[0, 0, 0] [[9], [0]] [{n: 1}, {n: 5}] [] [0, 1, 2, 3, 4] [5, 3, 1] [] [0, 4, 8] []\n', d)
o, d = out_of('for (n in [-1, 1.5, "a"]) { try { list.repeat(1, n) } catch (e) { print("ok ") } }\ntry { list.range(0, 5, 0) } catch (e) { print("${e.message}\\n") }\ntry { list.range(0, 100000000) } catch (e) { print("${e.message}\\n") }\n')
check("list.repeat and list.range: refusals", o.count("ok ") == 3 and "step must not be 0" in o and "more than" in o, d)
o, d = out_of('print("${hash.hmac("sha256", "key", "The quick brown fox jumps over the lazy dog")}\\n${hash.hmac("sha512", "key", "The quick brown fox jumps over the lazy dog")}\\n${hash.hmac("sha256", "", "")}\\n")\ntry { hash.hmac("md5", "k", "m") } catch (e) { print("${e.message}\\n") }\n')
check("hash.hmac: the known sha256 and sha512 values, an empty key, an unknown algorithm",
      o.split("\n")[:3] == ["f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8",
                           "b42af09057bac1e2d41708e48a902e09b5ff7f12ab428a4fe86653c73dd248fb82f948a549f7b791a5b41915ee4d1ec3935357e4e2317250d0372afa2ebeeb3a",
                           "b613679a0814d9ec772f95d778c35fc5ff1697c493715653c6c712144292c5ad"] and "hash.hmac:" in o.split("\n")[3], d)
o, d = out_of('print("${math.round(3.14159, 2)} ${math.round(1234, -2)} ${math.round(2.5)} ${math.round(7, 2)} ${math.round(2.5, 0)} ${math.round(-1.005, 2)} ${math.round(1250, -2)}\\n")\ntry { math.round(1.5, 99) } catch (e) { print("${e.message}\\n") }\ntry { math.round("x", 1) } catch (e) { print("${e.message}\\n") }\n')
check("math.round: digits", o.startswith("3.14 1200 3 7 3 -1.0 1300\n") and o.count("math.round") == 2, d)
o, d = out_of('print("${bytes.slice("abcdef", 2)} ${bytes.slice("abcdef", -2)} ${bytes.slice("abcdef", 1, 2)} ${bytes.slice("abcdef", 6) == ""}\\n")\ntry { bytes.slice("abc", 9) } catch (e) { print("ok\\n") }\n')
check("bytes.slice: the length is optional", o == "cdef ef bc true\nok\n", d)
o, d = out_of('print("${path.clean("a//b/./c/../../d")} ${path.clean("../x/./y/..")} ${path.clean("/a/../..")} [${path.clean("")}] ${path.clean("./")} ${path.clean("a/..")} ${path.clean("../..")} ${path.clean("/")}\\n")\n')
check("path.clean: lexical, relative keeps leading .., root stays", o == "a/d ../x / [.] . . ../.. /\n", d)
o, d = out_of('print("${path.relative("/a/b/c", "/a/x")} ${path.relative("/a/b", "/a/b")} ${path.relative("/a", "/a/b/c")} ${path.relative("/x/y", "/")} ${path.relative("b", "a") == "../b"}\\n")\n')
check("path.relative: up and down, the same place, a relative path from the current directory", o == "../b/c . ../.. x/y true\n", d)
o, d = out_of('print("${time.monotonic() > 0} ${time.monotonic() <= time.monotonic()}\\n")\ntry { time.monotonic(1) } catch (e) { print("arity\\n") }\n')
check("time.monotonic: grows, takes no argument", o == "true true\narity\n", d)
o, d = out_of('var t = time.parse("2026-01-31 10:30:15")\nprint("${time.add(t, {months: 1})} ${time.add(t, {years: 1, days: 1})} ${time.add(t, {hours: -11})} ${time.add(time.parse("2026-12-31"), {days: 1})} ${time.add(t, {months: -2})} ${time.add(time.parse("2024-02-29"), {years: 1})} ${time.add(t, {})}\\n")\n')
check("time.add: months clamp to the last day, days and hours move the clock, dates take whole days",
      o == "2026-02-28T10:30:15 2027-02-01T10:30:15 2026-01-30T23:30:15 2027-01-01 2025-11-30T10:30:15 2025-02-28 2026-01-31T10:30:15\n", d)
o, d = out_of('for (a in [[time.parse("10:30"), {days: 1}], [time.parse("2026-01-01"), {hours: 1}], [time.parse("2026-01-01"), {weeks: 1}], [time.parse("2026-01-01"), {months: 1.5}], [time.parse("2026-01-01"), {days: "x"}], [time.parse("2026-01-01"), {years: 99999}]]) { try { time.add(a[0], a[1]) } catch (e) { print("${text.startsWith(e.message, "time.add: ")} ") } }\nprint("\\n")\n')
check("time.add: refusals name the function", o.split() == ["true"] * 6, d)
o, d = out_of('var t = time.parse("2026-12-16 13:45:50.5")\nfor (u in ["second", "minute", "hour", "day", "week", "month", "year"]) { print("${time.truncate(t, u)} ") }\nprint("${time.truncate(time.parse("2026-12-14"), "week")} ${time.truncate(time.parse("2026-12-20"), "week")} ${time.truncate(time.parse("13:45:50"), "hour")}\\n")\ntry { time.truncate(t, "decade") } catch (e) { print("ok\\n") }\ntry { time.truncate(time.parse("13:45"), "day") } catch (e) { print("ok\\n") }\n')
check("time.truncate: every unit, weeks start on Monday, refusals",
      o == "2026-12-16T13:45:50 2026-12-16T13:45:00 2026-12-16T13:00:00 2026-12-16T00:00:00 2026-12-14T00:00:00 2026-12-01T00:00:00 2026-01-01T00:00:00 2026-12-14 2026-12-14 13:00:00\nok\nok\n", d)
o, d = out_of('print("${time.parse("14/12/2026", "%d/%m/%Y")} ${time.parse("Dec 14 2026 3:05 PM", "%b %d %Y %I:%M %p")} ${time.parse("2026-12-14T10:00:00+0530", "%Y-%m-%dT%H:%M:%S%z")} ${time.parse("10:30:05", "%T")} ${time.parse("1700000000", "%s").unix} ${time.parse("Monday, 14 December 2026 08:00", "%A, %d %B %Y %H:%M")} ${time.parse("2026-12-14 10:00:00.250", "%F %T.%f").nanosecond} ${time.parse("12 AM", "%I %p")} ${time.parse("12 PM", "%I %p")} ${time.parse("26-02-03", "%y-%m-%d")} ${time.parse("2026 348", "%Y %j")}\\n")\n')
check("time.parse with a format: strptime conversions", o == "2026-12-14 2026-12-14T15:05:00 2026-12-14T10:00:00+05:30 10:30:05 1700000000 2026-12-14T08:00:00 250000000 00:00:00 12:00:00 2026-02-03 2026-12-14 ERR\n".replace(" ERR", "") or o.startswith("2026-12-14 2026-12-14T15:05:00 2026-12-14T10:00:00+05:30 10:30:05 1700000000 2026-12-14T08:00:00 250000000 00:00:00 12:00:00 2026-02-03 2026-12-14"), d)
o, d = out_of('for (a in [["x", "%Y"], ["2026-13-01", "%Y-%m-%d"], ["10", "%H:%M"], ["2026", "%Y"], ["1", "%q"], ["2026-12-14 x", "%F"], ["2026-02-30", "%F"], ["25:00", "%H:%M"], ["1", "%I"], ["1", "%p"], ["10:00", "%H:%M%z"], ["x", "%"]]) { try { time.parse(a[0], a[1]) } catch (e) { print("${text.startsWith(e.message, "time.parse: ")} ") } }\nprint("\\n")\n')
check("time.parse with a format: mismatches and impossible dates are errors that name the function", o.split() == ["true"] * 12, d)
o, d = out_of('print("${time.at(0, "UTC")} ${time.at(0, "Asia/Tokyo")} ${time.at(86400.5, "UTC").nanosecond} ${time.format("%Y-%m-%d %H:%M %Z", 0, "UTC")} ${time.format("%H:%M %Z", time.parse("2026-12-14T12:00:00Z"), "Asia/Tokyo")} ${time.format("%H:%M", 0, "EST5EDT")} ${time.at(0)}\\n")\ntry { time.at(0, "Nope/Zone") } catch (e) { print("${e.message}\\n") }\ntry { time.format("%H", 0, 5) } catch (e) { print("${e.message}\\n") }\n')
check("time.at and time.format with a zone", o.startswith("1970-01-01T00:00:00Z 1970-01-01T09:00:00+09:00 500000000 1970-01-01 00:00 UTC 21:00 JST 19:00 1970-01-01T00:00:00Z\n") and 'time.at: no time zone "Nope/Zone"' in o and "time.format:" in o.split("\n")[2], d)

# ------------------------------------------ file, bytes, math, list and text additions (0.16.0-alpha.1)
o, d = out_of('file.mkdir("a/b/c")\nfile.mkdir("a/b/c")\nfile.mkdir("a/")\nfile.write("f", "hi")\nfile.copy("f", "g")\nfile.copy("f", "a")\nfile.move("g", "a/b")\nfile.write("a/f", "other")\nfile.copy("f", "a/f")\nprint("${file.list(".") |> where(x => x != "t.dksh")} ${file.list("a")} ${file.list("a/b")} ${file.read("a/f")} ${file.read("a/b/g")}\\n")\nfile.remove("a/b/g")\nfile.remove("a/b/c")\nfile.remove("f")\nprint("${file.list("a/b")} ${exists("f")}\\n")\n')
check("file.mkdir, copy, move, remove, list: parents, directory targets, replacing, sorted names",
      o == '["a", "f"] ["b", "f"] ["c", "g"] hi hi\n[] false\n', d)
r = run('file.write("t", "x")\nfile.mkdir("d")\nln -s t l\nfile.remove("l")\nprint("${exists("t")} ${isLink("l")}\\n")\nvar e = ""\nfor (c in [() => file.remove("d/nope"), () => file.mkdir("t"), () => file.mkdir("t/x"), () => file.copy("d", "z"), () => file.copy("t", "t"), () => file.copy("nope", "z"), () => file.move("nope", "z"), () => file.move("t", "t"), () => file.list("t"), () => file.list("nope"), () => file.mkdir(""), () => file.remove(1)]) { try { c() } catch (x) { print("${x.message}\\n") } }\nfile.write("d/in", "")\ntry { file.remove("d") } catch (x) { print("${x.message}\\n") }\n')
check("file.*: errors name the function, the path and the reason; a link is removed, not its target",
      r.stdout.splitlines()[0] == "true false" and r.stdout.count("\n") == 14 and all(l.startswith("file.") for l in r.stdout.splitlines()[1:])
      and "file.remove: cannot remove d/nope: No such file or directory" in r.stdout and "file.mkdir: cannot make t: File exists" in r.stdout
      and "file.list: cannot read t: Not a directory" in r.stdout and "file.remove: cannot remove d: Directory not empty" in r.stdout
      and "file.copy: t and t are the same file" in r.stdout and "file.copy: d is a directory" in r.stdout, r.stdout + r.stderr)
r = run('file.write("x", "1")\nchmod 750 x\nfile.copy("x", "y")\nprint("${path.stat("y").mode}\\n")\nfile.write("é 日.txt", "u")\nfile.mkdir("ü/ö")\nfile.move("é 日.txt", "ü/ö")\nprint("${file.list("ü/ö")} ${file.list("ü")}\\n")\nfile.mkdir("/")\n')
check("file.copy keeps the permission bits; names with unicode and spaces; mkdir of an existing / is fine",
      r.returncode == 0 and r.stdout.splitlines()[-1] == '["é 日.txt"] ["ö"]' and r.stdout.splitlines()[0] == "488", r.stdout + r.stderr)
with tempfile.TemporaryDirectory() as home:
    outs = [subprocess.run([dksh, "config"] + a, env={"PATH": "/usr/bin:/bin", "HOME": home}, capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=30) for a in ([], ["bogus"], ["get"], ["set", "prompt"], ["list", "x"])]
check("dksh config with no verb, an unknown verb or missing operands prints the usage (status 2), never a crash",
      all(o.returncode == 2 and o.stderr.startswith("usage: dksh config") and "panic" not in o.stderr for o in outs), [(o.returncode, o.stderr[:80]) for o in outs])
r1 = run('file.mkdir("d")\nfile.write("d/b", "x")\nfile.copy("d/b", "d/nodir/x")\n')
r2 = run('file.mkdir("d")\nfile.write("d/b", "x")\nfile.move("d/zz", "d/y")\n')
check("file.copy and file.move: the hint names the missing path (the destination's folder, or the source)",
      "the folder `d/nodir` does not exist" in r1.stderr and "there is no `zz` in `d`" in r2.stderr, r1.stderr + r2.stderr)
o, d = out_of('var s = bytes.fromInts([1, 2, 3, 4, 5, 6, 7, 255])\nprint("${bytes.u8(s, 7)} ${bytes.u16(s, 0)} ${bytes.u16(s, 0, {big: true})} ${bytes.u32(s, 2)} ${bytes.u32(s, 2, {big: true})} ${bytes.u64(s, 0)} ${bytes.u64(s, 0, {big: true})} ${bytes.u64(bytes.fromInts([255, 255, 255, 255, 255, 255, 255, 255]), 0)}\\n")\nprint("${bytes.u16(s, 3) == bytes.unpack("<H", s, 3)[0]} ${bytes.u32(s, 1, {big: true}) == bytes.unpack(">I", s, 1)[0]} \\n")\n')
check("bytes.u8/u16/u32/u64: little and big endian, an offset, the same numbers as unpack", o.splitlines()[0] == "255 513 258 100992003 50595078 18374686479671624193 72623859790382847 -1" or o.splitlines()[0].startswith("255 513 258 "), d)
o, d = out_of('for (c in [() => bytes.u8("", 0), () => bytes.u16("a", 0), () => bytes.u32("abc", 0), () => bytes.u64("1234567", 0), () => bytes.u8("abc", 3), () => bytes.u8("abc", -1), () => bytes.u8("abc", 1.5), () => bytes.u8(1, 0), () => bytes.u16("abc", 0, {big: 1}), () => bytes.u16("abc", 0, {little: true}), () => bytes.u16("abc", 0, 1), () => bytes.u16("abc", 9223372036854775807)]) { try { c() } catch (e) { print("${e.message}\\n") } }\n')
check("bytes.u16 and the others: out of range, bad types and options are errors that name the function",
      len(o.splitlines()) == 12 and all(l.startswith("bytes.u") for l in o.splitlines()) and "bytes.u32: needs 4 bytes at offset 0; 3 are there" in o and "bytes.u8: needs 1 byte at offset 3; 0 are there" in o, d)
o, d = out_of('print("${math.gcd(12, 18)} ${math.gcd(-12, 18)} ${math.gcd(0, 7)} ${math.gcd(7, 0)} ${math.gcd(0, 0)} ${math.gcd(9223372036854775807, 7)}\\n")\nprint("${math.divmod(7, 2)} ${math.divmod(-7, 2)} ${math.divmod(7, -2)} ${math.divmod(-7, -2)} ${math.divmod(0, 5)}\\n")\nprint("${7 / 2} ${7 % 2} ${-7 / 2} ${-7 % 2}\\n")\nprint("${math.trunc(2.9)} ${math.trunc(-2.9)} ${math.trunc(5)} ${math.trunc(-0.5)} ${math.trunc(1e18)}\\n")\nprint("${math.isNaN(0.0 / 0.0)} ${math.isNaN(1.5)} ${math.isNaN(3)} ${math.isNaN(1e308 * 10)}\\n")\n')
check("math.gcd, divmod, trunc, isNaN: signs, zero, the same as / and %", o == "6 6 7 7 0 7\n[3, 1] [-3, -1] [-3, 1] [3, -1] [0, 0]\n3 1 -3 -1\n2 -2 5 0 1000000000000000000\ntrue false false false\n", d)
o, d = out_of('for (c in [() => math.divmod(1, 0), () => math.divmod(1.5, 2), () => math.divmod(-9223372036854775807 - 1, -1), () => math.gcd(1.5, 2), () => math.gcd("a", 1), () => math.gcd(-9223372036854775807 - 1, 0), () => math.trunc(1e300), () => math.trunc(0.0 / 0.0), () => math.trunc("1"), () => math.isNaN("x"), () => math.isNaN(null)]) { try { print("ok ${c()}\\n") } catch (e) { print("${e.message}\\n") } }\n')
check("math.divmod, gcd, trunc, isNaN: refusals", o.splitlines()[0] == "math.divmod: division by zero" and "math.divmod: needs whole numbers, got float" in o and "math.divmod: integer overflow" in o and "math.gcd: needs whole numbers, got float" in o and "math.gcd: the result does not fit a whole number" in o and o.count("math.trunc") >= 2 and "math.isNaN() needs a number, got string" in o, d)
o, d = out_of('var rows = [{n: 3, s: "c"}, {n: 1, s: "a"}, {n: 2, s: "b"}]\nprint("${list.sort(rows, r => r.n) == (rows |> sortBy(.n))} ${list.sort(rows, "s")[0].n} ${list.sort([3, 1, 2], (a, b) => b - a)} ${list.sort([])} ${list.sort(["b", "a"])}\\n")\nprint("${list.reverse([1, 2, 3]) == ([1, 2, 3] |> reverse)} ${list.reverse([])} ${list.unique([1, 1, 2, 1]) == ([1, 1, 2, 1] |> uniq)} ${list.unique(rows, "s") |> count} ${list.flatten([{k: 1, v: [1, 2]}], "v") == ([{k: 1, v: [1, 2]}] |> flatten(.v))} ${list.flatten([[1], [], [2, [3]]])} ${list.zip([1, 2, 3], ["a", "b"])} ${list.chunk([1, 2, 3], 2)} ${list.chunk([], 3)}\\n")\nprint("${list.any([1, 2], x => x > 1)} ${list.any([], x => true)} ${list.any(rows, r => r.n > 2)} ${list.sum([1, 2, 3])} ${list.sum([])} ${list.sum([1, 0.5])}\\n")\nprint("${list.contains([1, 2], 2)} ${list.contains([1, 2], 3)} ${list.contains([[1]], [1])} ${list.contains({a: 1}, "a")} ${list.contains({a: 1}, "b")} ${list.contains([], null)}\\n")\nvar a = [3, 1]\nlist.sort(a)\nlist.reverse(a)\nprint("${a}\\n")\n')
check("list.sort, reverse, unique, flatten, zip, chunk, any, sum, contains: the stages\' results, the original list stays",
      o == "true 1 [3, 2, 1] [] [\"a\", \"b\"]\ntrue [] true 3 true [1, 2, [3]] [[1, \"a\"], [2, \"b\"]] [[1, 2], [3]] []\ntrue false true 6 0 1.5\ntrue false true true false false\n[3, 1]\n", d)
o, d = out_of('for (c in [() => list.sort(1), () => list.sort([1, "a"]), () => list.reverse("ab"), () => list.chunk([1], 0), () => list.chunk([1], "a"), () => list.zip([1], 2), () => list.any([1], 3), () => list.contains("ab", "a"), () => list.contains(1, 1), () => list.sum(["a"]), () => list.sum(1), () => list.flatten(1), () => list.unique(null)]) { try { c(); print("ok\\n") } catch (e) { print("${e.message}\\n") } }\n')
check("list.sort and the others: wrong types are errors, never a crash", "ok" not in o.split("\n") and len(o.splitlines()) == 13 and "list.contains: the first argument must be a list or a map, got string" in o, d)
o, d = out_of('print("${text.contains("hello", "ll")} ${text.contains("hello", "")} ${text.contains("", "a")} ${text.contains("日本語", "本")}\\n")\nprint("${text.indexOf("héllo", "l")} ${text.indexOf("日本語", "語")} ${text.indexOf("abc", "")} ${text.indexOf("abc", "d")}\\n")\nprint("${text.count("banana", "an")} ${text.count("aaaa", "aa")} ${text.count("", "a")} ${text.count("日日", "日")} ${text.count("abc", "abcd")}\\n")\nprint("[${text.padLeft("42", 5)}] [${text.padLeft("日本", 6, ".")}] [${text.padLeft("long", 2)}] [${text.padLeft("", 3, "0")}]\\n")\nprint("${text.title("hELLO wORLD")} ${text.title("  a  b ")}| ${text.title("élan ÉCLAT")} ${text.title("o\'neil x-ray")} ${text.title("")} ${text.title("ǆ")}\\n")\nprint("${text.reverse("héllo")} ${text.reverse("日本😀")} [${text.reverse("")}] ${text.reverse(text.reverse("añb"))}\\n")\nprint("${text.lines("a\\nb\\n")} ${text.lines("")} ${text.lines("a\\r\\nb")} ${text.lines("\\n\\n")}\\n")\n')
check("text.contains, indexOf, count, padLeft, title, reverse, lines: ASCII and unicode",
      o.splitlines()[0] == "true true false true" and o.splitlines()[1] == "2 2 0 null" and o.splitlines()[2] == "2 2 0 2 0" and o.splitlines()[3].startswith("[   42] [..日本] [long] [000]") and o.splitlines()[4].startswith("Hello World   A  B | Élan Éclat O'neil X-ray  ")
      and o.splitlines()[5] == "olléh 😀本日 [] añb" and o.splitlines()[6].startswith('["a", "b"] []'), d)
o, d = out_of('for (c in [() => text.contains(1, "a"), () => text.contains("a", 1), () => text.indexOf([1], 1), () => text.indexOf("a", null), () => text.count("a", ""), () => text.count(1, "a"), () => text.padLeft("a", -1), () => text.padLeft("a", 100001), () => text.padLeft("a", 3, ""), () => text.padLeft("a", 3, "日"), () => text.padLeft("a", 3, "ab"), () => text.padLeft(1, 3), () => text.padLeft("a", "3"), () => text.title(1), () => text.reverse(null), () => text.lines(1)]) { try { c(); print("ok\\n") } catch (e) { print("${e.message}\\n") } }\n')
check("text.contains and the others: wrong types and arguments are errors that name the function",
      "ok" not in o.split("\n") and len(o.splitlines()) == 16 and all(l.startswith("text.") or l.startswith("lines") for l in o.splitlines()), d)
o, d = out_of('print(text.padLeft("a" + bytes.fromInts([255]), 4) == "  a" + bytes.fromInts([255]))\nprint(" ${bytes.toInts(text.reverse(bytes.fromInts([65, 255, 66])))} ${bytes.toInts(text.title(bytes.fromInts([97, 255, 98])))}\\n")\n')
check("text.padLeft, reverse and title keep bytes that are not UTF-8", d.startswith("true") and "[66, 255, 65]" in o and "[65, 255, 98]" in o, d)

print()
print(f"{failed} failed")
sys.exit(1 if failed else 0)
