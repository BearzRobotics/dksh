#!/usr/bin/env python3
"""Interactive tests (SPEC 10): drive dksh through a pty with keystrokes."""
import os, sys, tempfile, shutil
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ptylib import Session

root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/bin/dksh")
failures = []

def check(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  {detail!r}"))
    if not cond:
        failures.append(name)

def start(home, rc=None):
    os.makedirs(home + "/.config/dksh", exist_ok=True)
    open(home + "/.config/dksh/dkshrc.dksh", "w").write(rc or 'fn prompt() { return "PS> " }\n')
    s = Session([DKSH], cwd=home, env={"HOME": home, "XDG_CONFIG_HOME": home + "/.config",
                "XDG_STATE_HOME": home + "/.state", "TERM": "xterm", "USER": "tester"})
    s.read(0.5); s.clear()
    return s

def run(s, keys, wait=0.7):
    s.clear(); s.send(keys); s.read(wait)
    return s.text()

home = tempfile.mkdtemp()
try:
    open(home + "/hello world.txt", "w").write("x")
    os.makedirs(home + "/subdir")
    s = start(home)

    out = run(s, "echo hi\r")
    check("runs a command", "\nhi\n" in out, out)
    run(s, "var x = 41\r")
    check("state persists across lines", "42" in run(s, "print(x + 1)\r"))
    check("custom prompt", "PS> " in out)

    out = run(s, "echo hel\t\r")
    check("tab completes a file with a space (escaped)", "hello world.txt" in out, out)
    out = run(s, "cd sub\t\rpwd\r")
    check("tab completes a directory", out.rstrip().split("\n")[-2].endswith("/subdir") or "subdir" in out, out)
    run(s, "cd ..\r")
    out = run(s, "pri\t\t")
    check("tab at command position lists/ completes", "print(" in out or "printf" in out, out)
    run(s, "\x15")  # clear line
    out = run(s, "var longname1 = 1\rvar longname2 = 2\rprint($lon\t")
    run(s, "\x15")
    out = run(s, "print(longname\t\t")
    check("variable completion lists candidates", "longname1" in out and "longname2" in out, out)
    run(s, "\x15")

    run(s, "echo first-cmd\r")
    run(s, "echo second-cmd\r")
    out = run(s, "echo f\x1b[A")
    check("Up with a typed prefix searches history by prefix", "echo first-cmd" in out, out)
    run(s, "\x15")
    out = run(s, "\x12second")
    check("Ctrl-R incremental search", "(reverse-i-search)`second': echo second-cmd" in out, out)
    run(s, "\r")

    out = run(s, "if (true) {\rprint(\"inside\")\r}\r")
    check("unclosed brace continues on the next line", "inside" in out and "... " in out, out)

    out = run(s, "echo abc\x01X\r", 1.0)
    check("Ctrl-A moves to the start", "command not found: Xecho" in out, out)
    out = run(s, "echo one two\x17\x17echo done\r")
    check("Ctrl-W deletes a word", "done" in out, out)

    out = run(s, "false\r")
    check("failed command at the prompt does not exit the shell", "PS> " in out, out)
    out = run(s, "nosuchcmd_xyz\r")
    check("unknown command is reported", "command not found" in out, out)

    # PS1 / PS2 / precmd
    base_env = {"HOME": home, "XDG_CONFIG_HOME": home + "/.config", "XDG_STATE_HOME": home + "/.state", "TERM": "xterm", "USER": "tester"}
    def start_rc(rc, extra=None):
        open(home + "/.config/dksh/dkshrc.dksh", "w").write(rc)
        e = dict(base_env); e.update(extra or {})
        s = Session([DKSH], cwd=home, env=e)
        s.read(0.6); return s
    s = start_rc("env.PS1 = '\\[\\e[32m\\]\\u\\[\\e[0m\\] [\\W] \\$ '\nenv.PS2 = '..> '\n")
    raw = s.buf.decode(errors="replace")
    check("PS1 expands \\u \\W \\$", "tester [~] $ " in s.text(), s.text())
    check("PS1 keeps color escapes but drops the \\[ \\] markers", "\x1b[32m" in raw and "\x01" not in raw and "\x02" not in raw, raw)
    out = run(s, "if (true) {\r")
    check("PS2 is the continuation prompt", "..> " in out, out)
    run(s, "}\r")
    out = run(s, "print(1 + 1)\r")
    check("PS1 still shown after commands", "2" in out and "tester [" in out, out)
    s.close()
    s = start_rc("env.PS1 = 'n=\\# s=\\? > '\n")
    run(s, "false\r"); out = run(s, "true\r")
    check("\\# counts commands and \\? is the last status", "n=3 s=0 > " in out or "n=2 s=0 > " in out, out)
    out = run(s, "false\r")
    out = run(s, "\r")
    check("\\? shows a failing status", "s=1 > " in out, out)
    s.close()
    s = start_rc("env.PS1 = 'ignored> '\nfn prompt() { return 'func> ' }\n")
    check("a prompt() function wins over PS1", "func> " in s.text() and "ignored> " not in s.text(), s.text())
    s.close()
    s = start_rc("fn precmd() { printErr('PRECMD-RAN') }\nenv.PS1 = 'p> '\n")
    out = run(s, "echo one\r")
    check("precmd runs before each prompt", out.count("PRECMD-RAN") == 1 and out.rstrip().endswith("p>") and out.index("PRECMD-RAN") < out.rindex("p> "), out)
    s.close()
    s = start_rc("env.PS1 = 'p> '\nvar started = null\nfn preexec(cmd) { started = time.now(); printErr('PREEXEC[' + cmd + ']') }\nfn precmd() { if (started != null) { var t = time.now() - started; started = null; if (t > 0.3) { printErr(sprintf('took %.1fs', t)) } } }\n")
    out = run(s, "echo hi\r")
    check("preexec receives the line before it runs", "PREEXEC[echo hi]\nhi\n" in out, out)
    out = run(s, "sleep 0.6\r", 1.4)
    check("preexec + precmd can time a command", "took 0.6s" in out or "took 0.7s" in out, out)
    out = run(s, "\r")
    check("an empty line does not run preexec", "PREEXEC" not in out, out)
    out = run(s, "if (true) {\rprint('multi')\r}\r")
    check("preexec gets a multi-line command as one string", "PREEXEC[if (true) {\nprint('multi')\n}]" in out, out)
    s.close()
    s = start_rc("env.PS1 = 'p> '\nfn preexec(cmd) { error('hook failed') }\n")
    out = run(s, "echo still-runs\r")
    check("an error in preexec is reported but the command still runs", "hook failed" in out and "still-runs" in out, out)
    s.close()
    s = start_rc("", {"PS1": "inherited:\\w> "})
    check("an exported PS1 from the environment is used", "inherited:~> " in s.text(), s.text())
    s.close()
    s = start_rc("env.PS1 = 'bad ${nosuchvar} > '\n")
    check("a broken template is shown as is, with one error", "bad ${nosuchvar} > " in s.text() and s.text().count("undefined variable") == 1, s.text())
    out = run(s, "echo still-works\r")
    check("a broken template does not break the shell or repeat its error", "still-works" in out and "undefined variable" not in out, out)
    s.close()
    open(home + "/.config/dksh/dkshrc.dksh", "w").write('fn prompt() { return "PS> " }\n')
    s = start(home)

    out = run(s, "command umas\t\r")
    check("completes a command name after `command`", "command umask" in out, out)
    out = run(s, "help path.jo\t\r")
    check("completes a help name", "path.join (function)" in out, out)
    run(s, "var twice = n =>\r")
    run(s, "n * 2\r")
    check("an arrow continues on the next line", "14" in run(s, "print(twice(7))\r"))

    # Autosuggestion, highlighting, per-command completion
    run(s, "echo suggestion-source-line\r")
    out = run(s, "echo sugg")
    check("autosuggestion is drawn dim after the cursor", "\x1b[90m" in s.buf.decode(errors="replace") and "estion-source-line" in out, out)
    run(s, "\x1b[C")
    out = run(s, "\r")
    check("Right arrow accepts the suggestion", "suggestion-source-line" in out, out)
    s.clear(); s.send("nosuchcmd_q"); s.read(0.4)
    check("unknown command is drawn red", "\x1b[31m" in s.buf.decode(errors="replace"))
    run(s, "\x15")
    s.clear(); s.send("echo \"s\" $HOME"); s.read(0.4)
    raw = s.buf.decode(errors="replace")
    check("strings yellow, variables cyan", "\x1b[33m" in raw and "\x1b[36m" in raw)
    run(s, "\x15")
    run(s, "fn complete_deploy(words, word) { return [\"staging\", \"production\"] }\r")
    out = run(s, "deploy st\t")
    check("user-defined per-command completion", "deploy staging" in out, out)
    run(s, "\x15")
    out = run(s, "deploy \t\t")
    check("lists candidates from complete_<cmd>", "staging" in out and "production" in out, out)
    run(s, "\x15")

    # Job control
    run(s, "sleep 30\r", 0.4)
    out = run(s, "\x03", 0.8)
    check("Ctrl-C interrupts the foreground job, not the shell", "PS> " in out, out)
    run(s, "sleep 30\r", 0.4)
    out = run(s, "\x1a", 1.0)
    check("Ctrl-Z stops the job", "Stopped" in out and "sleep 30" in out, out)
    out = run(s, "jobs\r")
    check("jobs lists the stopped job", "[1]" in out and "Stopped" in out, out)
    out = run(s, "bg\r")
    check("bg resumes it", "Running" in out, out)
    out = run(s, "jobs\r")
    check("job is running, not stopped", "Running" in out and "Stopped" not in out, out)
    run(s, "fg\r", 0.5)
    out = run(s, "\x03", 0.8)
    check("fg then Ctrl-C", "PS> " in out, out)
    out = run(s, "jobs\r")
    check("job table is empty afterwards", "sleep" not in out.split("jobs", 1)[-1], out)
    out = run(s, "sleep 0.2 &\r", 0.4)
    check("background job announces itself", "[1] " in out, out)
    out = run(s, "wait\r", 1.0)
    check("wait returns", out.rstrip().endswith("PS>"), out)
    out = run(s, "yes | head -n 2\r")
    check("pipeline with early-closing reader", "y\ny" in out.replace("\r", "") and "error" not in out, out)

    run(s, 'var q = "ab\r'); run(s, 'cd"\r')
    out = run(s, "print(len(q))\r")
    check("an unclosed string waits for the rest", "\n5\n" in out and "error" not in out, out)

    s.send("\x04"); out = s.read(0.8)
    check("Ctrl-D exits", "exit" in out, out)
    s.close()
    hist = open(home + "/.state/dksh/history").read()
    check("history file records commands", "echo first-cmd" in hist and "var x = 41" in hist, hist)

    # SIGHUP (terminal closed) hangs up background and stopped jobs
    import signal, subprocess, time
    def sleeping(): return subprocess.run(["pgrep", "-f", "^sleep 987"], capture_output=True).returncode == 0
    for label, keys, stop in (("background job", "sleep 987 &\r", False), ("background pipeline", "sleep 987 | cat &\r", False), ("stopped job", "sleep 987\r", True)):
        s = start(home)
        s.send(keys); s.read(0.6)
        if stop:
            s.send("\x1a"); s.read(0.8)
        was = sleeping()
        os.kill(s.pid, signal.SIGHUP); time.sleep(1.0)
        check(f"SIGHUP hangs up a {label}", was and not sleeping())
        subprocess.run(["pkill", "-f", "^sleep 987"])
        try: os.waitpid(s.pid, 0)
        except ChildProcessError: pass
        s.close()

    # diagnostics are colored on a terminal only, and never with NO_COLOR
    def diag(args, **env):
        e = {"HOME": home, "NO_COLOR": "", "TERM": "xterm"}
        e.update(env)
        d = Session([DKSH] + args, cwd=home, env=e)
        d.read(0.8)
        raw = d.buf.decode(errors="replace")
        d.close()
        return raw
    failing = ["-c", 'fn f() { error("boom") }\nf()']
    raw = diag(failing)
    check("error is colored on a terminal", "\x1b[1;31merror\x1b[0m" in raw and "\x1b[1mf()\x1b[0m" in raw, raw)
    raw = diag(failing, NO_COLOR="1")
    check("NO_COLOR turns color off", "boom" in raw and "\x1b" not in raw, raw)
    raw = diag(failing, TERM="dumb")
    check("TERM=dumb turns color off", "boom" in raw and "\x1b" not in raw, raw)
    raw = diag(["-n", "-c", "var a = 1\nif (true) { var a = 2 }"])
    check("-n warning is yellow", "\x1b[1;33mwarning\x1b[0m" in raw, raw)
    raw = diag(["-c", 'env.NO_COLOR = "1"\nerror("boom")'])
    check("a script can set NO_COLOR", "boom" in raw and "\x1b" not in raw, raw)

    # producers at the prompt: defined over several lines, survive errors
    s = start(home, 'fn prompt() { return "PS> " }\n')
    run(s, "fn gen() {\rtry { yield 1\ryield 2 } finally { print(\"clean\" + \"ed\") }\r}\r")
    out = run(s, "for (x in gen()) { print(\"item\", x) }\r")
    check("a producer typed at the prompt runs", "item 2" in out and "cleaned" in out, out)
    out = run(s, "for (x in gen()) { error(\"stop\") }\r")
    check("an error in the loop cleans the producer up", "cleaned" in out and "stop" in out, out)
    out = run(s, "for (x in gen()) { sleep 5; break }\r", 0.5)
    s.send("\x03"); s.read(1.0); out = s.text()
    check("Ctrl-C on a command inside the loop cleans the producer up", "cleaned" in out, out)
    out = run(s, "print(collect(gen()))\r")
    check("the shell and producers still work afterwards", "[1, 2]" in out, out)
    s.close()

    # the structured pipeline at the prompt
    os.makedirs(home + "/bin", exist_ok=True)
    open(home + "/bin/dkt-stuck", "w").write("#!/bin/sh\necho '{\"name\":\"a\\u001b]0;x\",\"n\":1}'\nexec sleep 30\n")
    open(home + "/bin/dkt-rows", "w").write("#!/bin/sh\n[ \"$1\" = --help ] && exec echo --json\necho '[{\"name\":\"a\\u001b]0;x\",\"n\":1,\"name_bytes\":\"eA==\"}]'\n")
    os.chmod(home + "/bin/dkt-stuck", 0o755)
    os.chmod(home + "/bin/dkt-rows", 0o755)
    os.makedirs(home + "/.local/share/structured", exist_ok=True)
    open(home + "/.local/share/structured/dkt-rows.json", "w").write(
        '{"version":1,"command":"dkt-rows","identify":["--json"],"json_args":["--json"]}')
    s = start(home, 'fn prompt() { return "PS> " }\nenv.PATH = env.HOME + "/bin:" + env.PATH\n')
    run(s, "env.XDG_DATA_HOME = null\r")
    out = run(s, "dkt-rows |> where(.n > 0)\r")
    check("records are shown readably", "name: a\\x1b]0;x  n: 1\n" in out and "name_bytes" not in out, out)
    check("a record cannot send escapes to the terminal", b"\x1b]0;" not in s.buf, s.buf)
    out = run(s, "dkt-stuck |> map(l => \"got\" + \" it\")\r")
    s.clear(); s.send("\x03"); s.read(1.0)
    check("Ctrl-C ends a waiting chain", "PS> " in s.text(), s.text())
    left = []
    for d in os.listdir("/proc"):
        try:
            stat = open(f"/proc/{d}/stat").read()
        except OSError:
            continue
        if int(stat.rsplit(")", 1)[1].split()[1]) == s.pid:
            left.append(stat)
    check("no process is left behind", not left, left)
    out = run(s, "yes |> where(l => false)\r", 0.5)
    s.clear(); s.send("\x03"); s.read(1.0)
    out = run(s, "echo still-\"here\"\r")
    check("Ctrl-C ends a busy chain", "still-here" in out, out)
    out = run(s, "dkt-rows |> wh\t")
    check("tab completes a stage after |>", "where(" in out, out)
    s.close()

    # history: old files, time, folder, status, two shells, jobs
    hh = home + "/hist"
    os.makedirs(hh + "/.state/dksh")
    hfile = hh + "/.state/dksh/history"
    open(hfile, "w").write("echo from-old\nif (true) {\\n}\n\x1f+broken\n\x1f=nokey\t1\n")
    a = start(hh)
    b = start(hh)
    run(a, "false\r")
    run(b, "echo from-b\r")
    run(a, "cd /\r")
    run(a, "true\r")
    out = run(a, "history |> select(.command, .dir, .status) |> to(\"jsonl\")\r")
    check("old history lines load without details",
          '{"command":"echo from-old","dir":null,"status":null}' in out, out)
    check("history keeps status and folder",
          '{"command":"false","dir":"%s","status":1}' % hh in out and '{"command":"true","dir":"/","status":0}' in out, out)
    out = run(a, "history |> where(.time != null) |> map(.time.year > 2000) |> uniq\r")
    check("history keeps the time", "\ntrue\n" in out, out)
    a.close(); b.close()
    c = start(hh)
    out = run(c, "history |> select(.command, .status) |> to(\"jsonl\")\r")
    check("two shells' history both survive",
          '{"command":"false","status":1}' in out and '{"command":"echo from-b","status":0}' in out, out)
    run(c, "sleep 5 &\r")
    out = run(c, "jobs |> where(.state == \"running\") |> map(.command)\r")
    check("jobs gives records", "\nsleep 5" in out, out)
    c.close()
    os.remove(hfile)
    d = start(hh)
    run(d, "echo x\r")
    d.close()
    check("a new history file is readable only by its owner", os.stat(hfile).st_mode & 0o77 == 0, oct(os.stat(hfile).st_mode))

    # exit builtin and login profile
    s = start(home, 'fn prompt() { return "PS> " }\n')
    out = run(s, "exit 3\r", 0.8)
    s.close()
    open(home + "/.config/dksh/profile.dksh", "w").write('env.FROM_PROFILE = "yes"\n')
    s = Session([DKSH, "-l"], cwd=home, env={"HOME": home, "XDG_CONFIG_HOME": home + "/.config",
                "XDG_STATE_HOME": home + "/.state", "TERM": "xterm"})
    s.read(0.5)
    out = run(s, "echo $FROM_PROFILE\r")
    check("login shell reads profile.dksh", "yes" in out, out)
    s.close()
finally:
    shutil.rmtree(home, ignore_errors=True)

print(f"\ninteractive tests: {len(failures)} failed")
sys.exit(1 if failures else 0)
