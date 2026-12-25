#!/usr/bin/env python3
"""Interactive tests (SPEC 10): drive dksh through a pty with keystrokes."""
import re
import json, os, subprocess, sys, tempfile, shutil, time

GNU_LS = b"GNU" in subprocess.run(["ls", "--version"], capture_output=True).stdout
def _root_only(p):
    # dksh runs `--help` only for programs in system directories that only root can change
    st = os.stat(p)
    return st.st_uid == 0 and not st.st_mode & 0o002 and (not st.st_mode & 0o020 or st.st_gid == 0)
_ls = shutil.which("ls")
LS_TRUSTED = bool(_ls) and _root_only(os.path.dirname(os.path.realpath(_ls))) and _root_only(os.path.realpath(_ls))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ptylib import Session

root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
# The tests say themselves when NO_COLOR is set; one the build runner (or a developer) exports must not leak in.
os.environ.pop("NO_COLOR", None)
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
failures = []

def check(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  {detail!r}"))
    if not cond:
        failures.append(name)

def start(home, rc=None, cols=100):
    os.makedirs(home + "/.config/dksh", exist_ok=True)
    open(home + "/.config/dksh/dkshrc.dksh", "w").write(rc or 'fn prompt() { return "PS> " }\n')
    s = Session([DKSH], cwd=home, env={"HOME": home, "DKSH_SYSCONFDIR": home + "/no-system-config", "XDG_CONFIG_HOME": home + "/.config",
                "XDG_STATE_HOME": home + "/.state", "XDG_DATA_HOME": home + "/.local/share",
                "XDG_DATA_DIRS": home + "/nodata", "NO_COLOR": "", "DKSH_TABLES": "",
                "TERM": "xterm", "USER": "tester", "LANG": "C.UTF-8"}, cols=cols)
    s.read(0.5); s.clear()
    return s

def boxed_names(out):
    """The heading line of a boxed table of files."""
    return re.search(r"│ +name +│", out) is not None

def run(s, keys, wait=0.7):
    s.clear(); s.send(keys); s.read(wait)
    return s.text()

home = os.path.realpath(tempfile.mkdtemp())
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
    check("Ctrl-R searches the history", "history> second\n> echo second-cmd" in out, out)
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
    base_env = {"HOME": home, "DKSH_SYSCONFDIR": home + "/no-system-config", "XDG_CONFIG_HOME": home + "/.config", "XDG_STATE_HOME": home + "/.state", "TERM": "xterm", "USER": "tester"}
    def start_rc(rc, extra=None):
        open(home + "/.config/dksh/dkshrc.dksh", "w").write(rc)
        e = dict(base_env); e.update(extra or {})
        s = Session([DKSH], cwd=home, env=e)
        s.read(0.6)
        for _ in range(10):  # a slow machine takes longer than that to show the prompt: read until it is quiet
            if not s.read(0.5):
                break
        return s
    s = start_rc("env.PS1 = '\\[\\e[32m\\]\\u\\[\\e[0m\\] [\\W] \\$ '\nenv.PS2 = '..> '\n")
    raw = s.buf.decode(errors="replace")
    check("PS1 expands \\u \\W \\$", re.search(r"tester \[~\] [$#] ", s.text()), s.text())
    check("PS1 keeps color escapes but drops the \\[ \\] markers", "\x1b[32m" in raw and "\x01" not in raw and "\x02" not in raw, raw)
    out = run(s, "if (true) {\r")
    check("PS2 is the continuation prompt", "..> " in out, out)
    run(s, "}\r")
    out = run(s, "print(1 + 1)\r")
    check("PS1 still shown after commands", "2" in out and "tester [" in out, out)
    s.close()
    # cd keeps a symbolic link in the name (the prompt shows it); -P shows the real directory
    os.makedirs(home + "/cdreal/sub", exist_ok=True)
    if not os.path.islink(home + "/cdlink"):
        os.symlink(home + "/cdreal", home + "/cdlink")
    cdetc = home + "/etc-cd"
    os.makedirs(cdetc, exist_ok=True)
    shutil.copy(root + "/data/dkshrc.dksh", cdetc + "/dkshrc.dksh")
    s = start_rc("", {"DKSH_SYSCONFDIR": cdetc, "USER": "tester", "NO_COLOR": "1"})
    out = run(s, "cd cdlink\r")
    check("the prompt shows the link's name after cd", re.search(r"~/cdlink [>#] ", out) and "cdreal" not in out, out)
    out = run(s, "pwd -P\r")
    check("pwd -P shows the real directory", "/cdreal" in out, out)
    out = run(s, "cd ..\r")
    check("cd .. after a link goes back to where the link is", "tester@" in out and re.search(r"~ [>#] ", out), out)
    out = run(s, "cd -P cdlink\r")
    check("cd -P shows the real directory in the prompt", re.search(r"~/cdreal [>#] ", out), out)
    out = run(s, "cd -x\r")
    check("an unknown cd option shows the usage", "invalid option" in out and "usage: cd [-L|-P [-e]] [DIR]" in out, out)
    s.close()
    # whichever of PS1 and prompt() was set last wins, also at the prompt
    s = start_rc("fn prompt() { return 'FN> ' }\nenv.PS1 = 'ENV> '\nvar PS2 = '..2 '\n")
    check("PS1 set after prompt() wins", "ENV> " in s.text() and "FN> " not in s.text(), s.text())
    out = run(s, "fn prompt() { return 'FN2> ' }\r"); out = run(s, "\r")
    check("prompt() defined at the prompt wins over an earlier PS1", "FN2> " in out, out)
    out = run(s, "var PS1 = 'VAR> '\r"); out = run(s, "\r")
    check("a variable PS1 set later wins over prompt()", "VAR> " in out and "FN2> " not in out, out)
    out = run(s, "env.PS1 = 'ENV2> '\r"); out = run(s, "\r")
    check("env.PS1 set later wins over the variable", "ENV2> " in out and "VAR> " not in out, out)
    s.close()
    s = start_rc("env.PS1 = 'ENV> '\nfn prompt() { return 'FN> ' }\n")
    check("prompt() set after PS1 wins", "FN> " in s.text() and "ENV> " not in s.text(), s.text())
    s.close()
    # the system's baseline, then the user's tuning: dkshrc.d drop-ins, in order
    sysdir = home + "/etc-dksh"
    os.makedirs(sysdir + "/dkshrc.d", exist_ok=True)
    shutil.copy(root + "/data/dkshrc.dksh", sysdir + "/dkshrc.dksh")
    open(sysdir + "/dkshrc.d/10-a.dksh", "w").write("env.PS1 = 'SYS> '\nvar base = 1\nenv.DKSH_COLORS = 'command=31'\n")
    open(sysdir + "/dkshrc.d/20-bad.dksh", "w").write("this is (( bad\n")
    open(sysdir + "/dkshrc.d/30-c.dksh", "w").write("var later = base + 1\n")
    open(sysdir + "/dkshrc.d/40-skipped.txt", "w").write("var neverRuns = 1\n")
    s = start_rc("print('user sees', later)\n", {"DKSH_SYSCONFDIR": sysdir})
    out = s.text()
    check("dkshrc.d files run, in order, with global scope", "user sees 2" in out, out)
    check("a failing drop-in is named, and the others still run", "20-bad.dksh was skipped" in out, out)
    check("the system's PS1 is the baseline", "SYS> " in out, out)
    s.close()
    s = start_rc("env.PS1 = 'USER> '\nenv.DKSH_COLORS = '+stage=35'\nprint(env.DKSH_COLORS)\n", {"DKSH_SYSCONFDIR": sysdir})
    out = s.text()
    check("the user's PS1 wins over the system's", "USER> " in out and "SYS> " not in out.split("USER> ")[-1], out)
    check("+ adds to the system's colors", "command=31:stage=35" in out, out)
    s.close()
    s = start_rc("fn precmd_10_a() { print('HOOK-A') }\nfn precmd_50_b() { print('HOOK-B') }\nfn precmd() { print('HOOK-0') }\n")
    out = run(s, "\r")
    check("precmd and precmd_... functions all run, in name order", "HOOK-0" in out and out.index("HOOK-0") < out.index("HOOK-A") < out.index("HOOK-B"), out)
    s.close()
    # the shipped prompt with USER empty: the system's name for the user, never "null"
    bare = home + "/etc-bare"
    os.makedirs(bare, exist_ok=True)
    shutil.copy(root + "/data/dkshrc.dksh", bare + "/dkshrc.dksh")
    s = start_rc("", {"DKSH_SYSCONFDIR": bare, "USER": ""})
    out = s.text()
    check("shipped prompt without USER shows a real name", "@" in out and "null@" not in out and out.lstrip()[:1] != "@", out)
    s.close()
    # the shipped prompt uses FenrirOS's colors, and drops them for NO_COLOR and TERM=dumb
    s = start_rc("", {"DKSH_SYSCONFDIR": bare, "USER": "tester", "TERM": "xterm-256color"})
    raw = s.buf.decode(errors="replace")
    check("shipped prompt: cyan user, magenta @, yellow host, blue path", "\x1b[1;36mtester\x1b[1;35m@\x1b[1;33m" in raw and "\x1b[1;34m " in raw, raw)
    s.close()
    s = start_rc("", {"DKSH_SYSCONFDIR": bare, "USER": "tester", "NO_COLOR": "1"})
    check("shipped prompt: no colors under NO_COLOR", "\x1b[1;3" not in s.buf.decode(errors="replace") and "tester@" in s.text(), s.buf)
    s.close()
    s = start_rc("", {"DKSH_SYSCONFDIR": bare, "USER": "tester", "TERM": "dumb"})
    check("shipped prompt: no colors on a dumb terminal", "\x1b[1;3" not in s.buf.decode(errors="replace"), s.buf)
    s.close()
    # `status` shows the last command's status, like $? in bash, and reading it does not change it
    s = start_rc("env.PS1 = 'S> '\n")
    run(s, "false\r")
    out = run(s, "status\r")
    check("status after a failed command shows 1", "\n1\r" in out.replace("\r\n", "\n\r") or "1" in out.split("status")[-1], out)
    out = run(s, "status\r")
    check("status again still shows 1 (reading it does not change it)", "1" in out.split("status")[-1], out)
    run(s, "true\r")
    out = run(s, "status\r")
    check("status after a command that worked shows 0", "0" in out.split("status")[-1], out)
    out = run(s, "echo $?\r")
    check("$? says to use status", "`status`" in out, out)
    s.close()
    s = start_rc("fn prompt() { return 'FNUSER> ' }\n", {"DKSH_SYSCONFDIR": sysdir})
    check("the user's prompt() wins over the system's PS1", "FNUSER> " in s.text(), s.text())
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
    s = start_rc("fn precmd() { printErr(\"PRECMD-RAN\\n\") }\nenv.PS1 = 'p> '\n")
    out = run(s, "echo one\r")
    check("precmd runs before each prompt", out.count("PRECMD-RAN") == 1 and out.rstrip().endswith("p>") and out.index("PRECMD-RAN") < out.rindex("p> "), out)
    s.close()
    s = start_rc("env.PS1 = 'p> '\nvar started = null\nfn preexec(cmd) { started = time.now(); printErr(\"PREEXEC[\" + cmd + \"]\\n\") }\nfn precmd() { if (started != null) { var t = time.now() - started; started = null; if (t > 0.3) { printErr(\"took ${t:.1f}s\\n\") } } }\n")
    out = run(s, "echo hi\r")
    check("preexec receives the line before it runs", "PREEXEC[echo hi]\nhi\n" in out, out)
    out = run(s, "sleep 0.6\r", 1.4)
    check("preexec + precmd can time a command", re.search(r"took 0\.[6-9]s", out) is not None, out)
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

    out = run(s, "fn go(on: bool, --dry-run) {}\rgo \t\t\x15")
    check("a bool parameter completes true and false", "true" in out and "false" in out, out)
    out = run(s, "command umas\t\r")
    check("completes a command name after `command`", "command umask" in out, out)
    out = run(s, "help --text sys.cpuC\t\r")
    check("completes a help name", "sys.cpuCount (function)" in out, out)
    run(s, "\x15")
    out = run(s, "cd -\t\t")
    check("completes the options of a builtin from its usage line", all(o in out for o in ("-L", "-P", "-e", "--help")), out)
    run(s, "\x15")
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

    # A finished job says how it ended, as in bash.
    out = run(s, "true &\r", 0.5) + run(s, "\r")
    check("a job that succeeded is Done", "Done" in out, out)
    out = run(s, "sh -c 'exit 3' &\r", 0.5) + run(s, "\r")
    check("a job that failed gives its status", "Exit 3" in out and "Done" not in out, out)
    out = run(s, "sleep 30 &\r") + run(s, "kill %+\r") + run(s, "\r")
    check("a killed job names the signal", "Terminated" in out and "Done" not in out, out)
    out = run(s, "sleep 30 &\r") + run(s, "kill -KILL %+\r") + run(s, "\r")
    check("a job killed outright says Killed", "Killed" in out, out)
    # `sleep` leaves its signals as it got them (a shell need not: FreeBSD's `sh -c` ignores QUIT on its own).
    out = run(s, "sleep 30 &\r") + run(s, "kill -INT %+\r") + run(s, "\r")
    interrupted = "Interrupt" in out
    out += run(s, "sleep 30 &\r") + run(s, "kill -QUIT %+\r") + run(s, "\r")
    # Where a helper takes the core of a program that dies of QUIT (apport, systemd-coredump on a CI runner), the job
    # shows as Stopped for a while: it was not ignoring QUIT either. A job that ignored it would say nothing.
    after_quit = out.split("-QUIT", 1)[-1]
    check("background jobs at a terminal do not ignore Ctrl-C or Ctrl-\\", interrupted and ("Quit" in after_quit or "Stopped" in after_quit), out)
    run(s, "kill -KILL %+\r"); run(s, "\r")  # whatever is left of the job
    out = run(s, "sleep 0.2 &\r", 0.4)
    check("background job announces itself", re.search(r"\[\d+\] ", out) is not None, out)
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
    # a number of seconds of this run's own, so that another run of these tests
    # (or any other sleep) on the machine is not mistaken for ours
    nap = 5000000 + os.getpid()
    def sleeping(): return subprocess.run(["pgrep", "-f", f"^sleep {nap}$|^sleep {nap} "], capture_output=True).returncode == 0
    for label, keys, stop in (("background job", f"sleep {nap} &\r", False), ("background pipeline", f"sleep {nap} | cat &\r", False), ("stopped job", f"sleep {nap}\r", True)):
        s = start(home)
        s.send(keys); s.read(0.6)
        if stop:
            s.send("\x1a"); s.read(0.8)
        was = sleeping()
        os.kill(s.pid, signal.SIGHUP); time.sleep(1.0)
        check(f"SIGHUP hangs up a {label}", was and not sleeping())
        subprocess.run(["pkill", "-f", f"^sleep {nap}"])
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

    # NO_COLOR counts when it is not empty: at the prompt line as in messages
    def typed(unset=False, **env):
        e = {"HOME": home, "DKSH_SYSCONFDIR": home + "/no-system-config", "XDG_CONFIG_HOME": home + "/.config", "XDG_STATE_HOME": home + "/.state",
             "TERM": "xterm", "NO_COLOR": ""}
        e.update(env)
        if unset:
            del e["NO_COLOR"]
        t = Session([DKSH], cwd=home, env=e)
        t.read(0.6)
        t.send("echo hi")
        t.read(0.6)
        raw = t.buf.decode(errors="replace")
        t.send("\x03")
        t.close()
        return raw
    check("an empty NO_COLOR leaves the prompt line colored", "\x1b[32mecho" in typed(), typed())
    check("an unset NO_COLOR leaves the prompt line colored", "\x1b[32mecho" in typed(unset=True))
    raw = typed(NO_COLOR="1")
    check("NO_COLOR=1 turns the prompt line colors off", "echo hi" in raw and "\x1b[32m" not in raw, raw)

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
    out = run(s, "print(list.collect(gen()))\r")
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
    check("records are shown as a table", "│ a\\x1b]0;x │ 1 │" in out and "name_bytes" not in out, out)
    check("a record cannot send escapes to the terminal", b"\x1b]0;" not in s.buf, s.buf)
    out = run(s, "dkt-stuck |> map(l => \"got\" + \" it\")\r")
    s.clear(); s.send("\x03"); s.read(1.0)
    check("Ctrl-C ends a waiting chain", "PS> " in s.text(), s.text())
    left = []
    if os.path.isdir("/proc/self"):
        for d in os.listdir("/proc"):
            try:
                stat = open(f"/proc/{d}/stat").read()
            except OSError:
                continue
            if int(stat.rsplit(")", 1)[1].split()[1]) == s.pid:
                left.append(stat)
    else:  # no /proc (the BSDs): ask ps for the children of the shell
        ps = subprocess.run(["ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "command="], capture_output=True, text=True).stdout
        left = [l for l in ps.splitlines() if l.split()[1:2] == [str(s.pid)]]
    check("no process is left behind", not left, left)
    out = run(s, "yes |> where(l => false)\r", 0.5)
    s.clear(); s.send("\x03"); s.read(1.0)
    out = run(s, "echo still-\"here\"\r")
    check("Ctrl-C ends a busy chain", "still-here" in out, out)
    out = run(s, "dkt-rows |> wh\t")
    check("tab completes a stage after |>", "where(" in out, out)
    s.close()

    # Ctrl-C ends the whole command typed at the prompt, loops included
    s = start(home, 'fn prompt() { return "PS> " }\n')
    for name, line in [
            ("a loop running programs", "while (true) { sleep 0.2 }"),
            ("a loop with one long program", "for (i in 0..9) { sleep 30; echo af\"\"ter-$i }"),
            ("an empty loop", "while (true) {}"),
            ("an empty for", "for (;;) {}"),
            ("a loop of builtins", "var n = 0; while (true) { n++ }"),
            ("a loop that catches errors", "while (true) { try { sleep 30 } catch (e) { print(\"caug\" + \"ht\") } }"),
            ("a try with finally", "try { sleep 30; echo af\"\"ter-try } finally { sleep 0.1 }"),
            ("sleep()", "sleep(30); echo af\"\"ter-sleep"),
            ("a substitution", "var y = $(sleep 30); echo af\"\"ter-sub"),
            ("input()", "var z = input(); echo af\"\"ter-read"),
    ]:
        # Not at 0.6 s: a loop of `sleep 0.2` has just ended a program then, and a Ctrl-C struck while the terminal
        # belongs to a group with no process left (between the program's end and the shell taking the terminal back)
        # goes to nobody, as in every shell that has job control. The wait is in the middle of a sleep instead.
        run(s, line + "\r", 0.5)
        s.send("\x03"); s.read(2.0)
        if name == "a loop running programs":
            # a Ctrl-C struck as a program ends goes to nobody (as in every shell with job control): press again, as a user does
            for _ in range(4):
                if "PS> " in s.text().split("^C")[-1]:
                    break
                s.send("\x03"); s.read(1.0)
        got = s.text()
        out = run(s, "echo still-\"here\"\r")
        check("Ctrl-C ends " + name, "still-here" in out and "after-" not in got and "caught" not in got and "error" not in got, got + out)
    # Stress check, off by default (DKSH_STRESS=1): it takes minutes, and on a slow runner it can outlast the suite.
    if os.environ.get("DKSH_STRESS"):
        # A Ctrl-C at any moment ends a loop that starts programs one after the other, or the next one does. A Ctrl-C can
        # be lost for a moment: between a program's end and the shell taking the terminal back, the terminal sends it to a
        # group with no process left (as in every shell with job control; a loop of nothing but tiny programs is in that
        # moment a good part of the time). So: a few presses, never a wedged shell, and not a program that takes the
        # Ctrl-C for itself (it came to a child that had not yet reset its signal handling, and the loop went on).
        import random
        s2 = start(home, 'fn prompt() { return "PS> " }\n')
        rnd = random.Random(11)
        most = 0
        trials = 30
        for i in range(trials):
            s2.clear(); s2.send("echo go\"\"ing; while (true) { /bin/true }\r")
            s2.expect("going", 10)
            time.sleep(rnd.random() * 0.3)
            s2.clear()
            presses = 0
            while presses < 8:
                presses += 1
                s2.send("\x03")
                if s2.expect("PS> ", 0.7):
                    break
            else:
                presses = 99
            most = max(most, presses)
            if presses == 99:
                break
        check("a Ctrl-C ends a loop of programs started one after the other (at most 8 presses, whenever it is struck)", most < 99, "still running after 8 presses")
        s2.close()
    run(s, "sleep 30 &\r")
    run(s, "wait\r", 0.5)
    s.send("\x03"); s.read(0.8)
    out = run(s, "echo still-\"here\"; jobs\r")
    check("Ctrl-C ends wait and keeps the job", "still-here" in out and "[1]+  Running" in out, out)
    out = run(s, "sleep 0.1\rsleep 30 &\rjobs\r", 1.0)
    check("foreground commands do not use up job numbers", "[2]+  Running" in out, out)
    out = run(s, "kill %2; sleep 0.3\r", 1.0)
    out = run(s, "echo left=$(jobs |> count)\r")
    check("kill %n ends a background job", "left=1" in out, out)
    run(s, "sleep 40 | cat\r", 0.8)
    out = run(s, "\x1a", 1.0)
    check("a stopped pipeline is listed whole, not by its last command", "Stopped" in out and "sleep 40 | cat" in out, out)
    out = run(s, "kill %%; sleep 0.3\r", 1.0)
    out = run(s, "echo left=$(jobs |> count)\r")
    check("kill ends a stopped job", "left=1" in out, out)
    # Ctrl-Z stops the whole command line, not only the program it was running
    run(s, "for (i in 1..3) { echo step-$i; sleep 30 }\r", 1.0)
    out = run(s, "\x1a", 1.5)
    check("Ctrl-Z in a loop stops the whole loop, listed whole", "Stopped" in out and "for (i in 1..3)" in out and "step-2" not in out, out)
    out = run(s, "jobs\r")
    check("jobs lists the loop as one job", "[1]" in out and "Stopped" in out and "for (i in 1..3)" in out, out)
    out = run(s, "bg\r")
    check("bg says why a stopped loop cannot run in the background", "whole command line" in out and "fg" in out, out)
    run(s, "fg\r", 0.5)
    out = run(s, "\x03", 1.0)
    out = run(s, "echo after-\"loop\"; jobs\r")
    check("fg goes on with the loop, and Ctrl-C then ends it", "after-loop" in out and "step-3" not in out and "Stopped" not in out, out)
    run(s, "fn work() { echo one-\"a\"; sleep 0.8; echo two-\"b\" }\r")
    run(s, "work()\r", 0.3)
    out = run(s, "\x1a", 1.0)
    check("Ctrl-Z in a function stops the function", "Stopped" in out and "work()" in out and "two-b" not in out, out)
    out = run(s, "fg\r", 2.0)
    check("fg resumes the function where it stopped", "two-b" in out and "PS> " in out, out)
    out = run(s, "jobs\r")
    check("the job is gone when the function ends", "work" not in out.split("jobs", 1)[-1], out)
    run(s, "fn tidy() { defer print(\"tid\" + \"ied\"); sleep 30; echo not-\"reached\" }\r")
    run(s, "tidy()\r", 0.4)
    out = run(s, "\x1a", 1.0)
    out = run(s, "kill %%\r", 1.5)
    out += run(s, "sleep 0.3\r", 0.8)
    out += run(s, "jobs\r", 0.8)
    check("kill ends a stopped function and runs its defer", "tidied" in out, out)
    check("kill leaves nothing of it behind", "tidy()" not in out.split("jobs", 1)[-1] and "not-reached" not in out, out)
    run(s, "fn two() { sleep 0.5; echo first-\"done\"; sleep 0.5; echo second-\"done\" }\r")
    run(s, "two()\r", 0.2)
    out = run(s, "\x1a", 0.8)
    out = run(s, "fg %2\r" if False else "fg\r", 0.2)
    out = run(s, "\x1a", 1.0)
    check("a stopped function can stop again, under its job number", "Stopped" in out and "two()" in out and "second-done" not in out, out)
    out = run(s, "fg\r", 2.0)
    check("and goes on after the second fg", "second-done" in out, out)
    out = run(s, "sleep 0.1; echo plain-\"line\"\r", 0.8)
    check("a line that was not stopped runs as before", "plain-line" in out, out)
    run(s, "sleep 30; echo whole-\"list\"\r", 0.4)
    out = run(s, "\x1a", 1.0)
    check("Ctrl-Z in a list of commands stops the list", "Stopped" in out and "whole-list" not in out, out)
    out = run(s, "kill %%; sleep 0.3\r", 1.0)
    out = run(s, "echo left=$(jobs |> count)\r")
    check("and kill ends it", "left=0" in out or "left=1" in out and "whole-list" not in s.text(), out)
    run(s, "fn f() { defer print(\"clean\" + \"ed\"); sleep 30 }\r")
    run(s, "f()\r", 0.5)
    s.send("\x03"); s.read(0.8)
    check("Ctrl-C runs defer", "cleaned" in s.text(), s.text())
    run(s, "trap(\"INT\", s => print(\"trap\" + \"ped\"))\r")
    run(s, "sleep 30; echo after\"\"-trap\r", 0.5)
    s.send("\x03"); s.read(0.8)
    got = s.text()
    check("a trap on INT takes Ctrl-C instead", "trapped" in got and "after-trap" in got, got)
    out = run(s, "trap(\"INT\", null); while (true) {}\r", 0.5)
    s.send("\x03"); s.read(0.8)
    out = run(s, "echo still-\"here\"\r")
    check("removing the trap restores Ctrl-C", "still-here" in out, out)
    s.close()

    # a described program typed at the prompt shows a table
    th = home + "/tables"
    os.makedirs(th + "/bin")
    os.makedirs(th + "/.local/share/structured")
    def program(name, body, **description):
        with open(th + "/bin/" + name, "w") as f:
            f.write('#!/bin/sh\n[ "$1" = --help ] && exec echo --json\necho "$*" >> "$HOME/ran-' + name + '"\n' + body)
        os.chmod(th + "/bin/" + name, 0o755)
        d = {"version": 1, "command": name, "identify": ["--json"], "json_args": ["--json"],
             "columns": ["name", "size", "type"], "types": {"size": "bytes"}, "path_key": "path"}
        d.update(description)
        with open(th + "/.local/share/structured/" + name + ".json", "w") as f:
            json.dump(d, f)
    rows = ('case "$*" in *--json*) cat <<\'E\'\n[{"name":"d","size":4096,"type":"directory"},'
            '{"name":"f","size":3,"type":"file"},{"name":"total","size":4099,"total":true}]\nE\n;;\n'
            '*) echo PLAIN-TEXT ;;\nesac\n')
    program("dkt-ls", rows, table_options=["-a"], table_drop_options=["-h", "--human", "-B="])
    # a program that refuses --json together with formatting (like util-core's df)
    refuse = ('case "$*" in *--json*) for a in "$@"; do case "$a" in -h|-T|-i|--human-readable|--output*)\n'
              'echo "dkt-df: --json cannot be combined with $a" >&2; exit 2;; esac; done;; esac\n')
    program("dkt-df", refuse + rows, table_options=["-a"], table_drop_options=["-h", "-T", "--human-readable"])
    program("dkt-wide", 'echo \'[{"name":"nnnnnnnnnn","a":"aaaaaaaaaa","b":"bbbbbbbbbb","c":"cccccccccc"}]\'\n',
            columns=["name", "a", "b", "c"])
    program("dkt-text", "echo not json at all\nexit 3\n")
    program("dkt-slow", 'echo \'{"name":"early","size":1}\'\nexec sleep 30\n')
    program("dkt-map", 'echo \'{"HOME":"/h","TERM":"x"}\'\n', shape="map")
    program("dkt-sub", rows.replace("[{", '{"items":[{', 1).replace('true}]', 'true}]}'), path_key=None,
            records_key="items", table_options=["-a"],
            subcommands={"ls": {}, "ls all": {"prompt": False}, "find": {"table_operands": True}, "rm": {"columns": []}})
    rc = 'fn prompt() { return "PS> " }\nenv.PATH = env.HOME + "/bin:" + env.PATH\n'
    def ran(name):
        try:
            return open(th + "/ran-" + name).read().splitlines()
        except OSError:
            return []
    t = start(th, rc)
    out = run(t, "dkt-ls\r")
    check("a described program shows a table",
          bool(re.search(r"│ d +│ 4.0 KB │ directory │", out) and re.search(r"│ f +│ +3 B │ file +│", out)), out)
    check("a total row stands apart", bool(re.search(r"total +│ 4.0 KB", out)), out)
    check("a table uses color", b"\x1b[1;34md" in t.buf, t.buf)
    out = run(t, "dkt-ls -a\r")
    check("an allowed option keeps the table", boxed_names(out) and ran("dkt-ls")[-1] == "--json -a", (out, ran("dkt-ls")))
    out = run(t, "dkt-ls -ha --human -B 4 -a\r")
    check("dropped options keep the table and are left off",
          boxed_names(out) and ran("dkt-ls")[-1] == "--json -a -a", (out, ran("dkt-ls")))
    before = len(ran("dkt-ls"))
    out = run(t, "dkt-ls -z\r")
    check("another option gives the program's text, run once",
          "\nPLAIN-TEXT\n" in out and ran("dkt-ls")[before:] == ["-z"], (out, ran("dkt-ls")))
    for line, what in [("command dkt-ls\r", "command"), ("dkt-ls | cat\r", "a pipe"), (th + "/bin/dkt-ls\r", "a path"),
                       ("print($(dkt-ls))\r", "$()"), ("dkt-ls > out; cat out\r", "a redirection"),
                       ("if (true) { dkt-ls }\r", "a block"), ("dkt-ls && true\r", "&&")]:
        out = run(t, line)
        check(what + " keeps the program's text", "PLAIN-TEXT" in out and not boxed_names(out), out)
    open(th + "/s.dksh", "w").write("dkt-ls\n")
    out = run(t, DKSH + " s.dksh\r")
    check("a script keeps the program's text", "PLAIN-TEXT" in out, out)
    # a command that starts a |> chain drops the pure formatting options, as the prompt does
    open(th + "/df.dksh", "w").write('dkt-df -h |> map(.name)\ndkt-df --human-readable -a |> map(.name)\n'
                                     'dkt-df -T |> map(.name)\n')
    out = run(t, DKSH + " df.dksh\r", 1.5)
    check("-h before |> is dropped, as at the prompt", ran("dkt-df")[0] == "--json" and ran("dkt-df")[1] == "--json -a", (out, ran("dkt-df")))
    check("-T before |> is not dropped: the program's own error", "cannot be combined with -T" in out and ran("dkt-df")[2] == "--json -T", (out, ran("dkt-df")))
    out = run(t, "dkt-text\r")
    check("output that is not JSON passes through, run once", "\nnot json at all\n" in out and len(ran("dkt-text")) == 1, (out, ran("dkt-text")))
    out = run(t, 'history |> where(.command == "dkt-text") |> map(.status)\r')
    check("the exit status of a table is the program's", "\n3\n" in out, out)
    out = run(t, "dkt-sub -a ls\r")
    check("a list inside an object is the table", boxed_names(out) and ran("dkt-sub")[-1] == "--json -a ls", (out, ran("dkt-sub")))
    out = run(t, "dkt-sub find x\r")
    check("table_operands allows names", boxed_names(out), (out, ran("dkt-sub")))
    for line, what in [("dkt-sub ls x\r", "a name nothing allows"), ("dkt-sub ls all\r", "prompt: false")]:
        out = run(t, line)
        check(what + " keeps the program's text", not boxed_names(out) and "--json" not in ran("dkt-sub")[-1], (out, ran("dkt-sub")))
    out = run(t, "dkt-map\r")
    check("a map shape is listed", "HOME: /h\nTERM: x\n" in out, out)
    out = run(t, "dkt-slow\r", 1.0)
    check("a slow source shows what it has", "early" in out, out)
    t.send("\x03"); t.read(1.0)
    check("Ctrl-C ends a table", "still-ok" in run(t, "echo still-\"ok\"\r"))
    run(t, 'env.NO_COLOR = "1"\r')
    run(t, "dkt-ls\r")
    check("NO_COLOR leaves tables plain", b"\x1b[1;34m" not in t.buf and b"\x1b[1mname" not in t.buf, t.buf)
    run(t, 'env.DKSH_TABLES = "off"\r')
    out = run(t, "dkt-ls\r")
    check("DKSH_TABLES=off turns tables off", "PLAIN-TEXT" in out, out)
    t.close()
    t = start(th, rc, cols=46)
    out = run(t, "dkt-wide\r")
    check("a narrow terminal leaves out columns and says so",
          bool(re.search(r"│ +name +│ +a +│ +b +│", out)) and "not shown: c" in out, out)
    t.close()
    t = start(th, rc, cols=20)
    out = run(t, "dkt-wide\r")
    check("a very narrow terminal lists fields", "name: nnnnnnnnnn\na:    aaaaaaaaaa\n" in out, out)
    t.close()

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

    # completion: history once each, the list, arguments
    ch = os.path.realpath(tempfile.mkdtemp())
    for n in ("alpha1", "alpha2"):
        open(ch + "/" + n, "w").write("")
    os.makedirs(ch + "/many"); os.makedirs(ch + "/bin"); os.makedirs(ch + "/.ssh")
    os.makedirs(ch + "/repo/.git/refs/heads/topic")
    open(ch + "/repo/.git/refs/heads/topic/blue", "w").write("0\n")
    open(ch + "/repo/.git/packed-refs", "w").write("0123 refs/tags/release-9\n")
    open(ch + "/.ssh/config", "w").write("Host buildbox *.lan\n")
    open(ch + "/.ssh/known_hosts", "w").write("[otherbox]:2222,10.0.0.1 ssh-ed25519 x\n|1|hash ssh-rsa y\n")
    for i in range(300):
        open(ch + "/many/f%03d" % i, "w").write("")
    open(ch + "/bin/mytool", "w").write("#!/bin/sh\ntouch %s/ran\n" % ch)
    os.chmod(ch + "/bin/mytool", 0o755)
    s = start(ch, 'fn prompt() { return "PS> " }\nenv.PATH = "' + ch + '/bin:" + env.PATH\n')
    for c in ("echo one-a", "echo two-b", "echo one-a"):
        run(s, c + "\r")
    out = run(s, "echo \x1b[A\x1b[A\r")
    check("Up shows each command once", "\ntwo-b\n" in out, out)
    out = run(s, "echo alp\t\t")
    check("a second Tab lists the choices", "alpha1" in out and "alpha2" in out, out)
    out = run(s, "\t\t\r\r")
    check("the list is moved through and Enter takes the choice", "\nalpha2\n" in out, out)
    out = run(s, "echo alpha\t\t\t\x1b")
    out = run(s, "\r")
    check("Escape leaves the line as it was", "\nalpha\n" in out, out)
    out = run(s, "echo alpha\t\t\t more\r")
    check("typing after a choice takes it", "\nalpha1  more\n" in out or "\nalpha1 more\n" in out, out)
    out = run(s, "echo many/f\t\t", 1.0)
    check("a long list is shown in pages", "of " in out and "300 choices" in out, out)
    run(s, "\x1b"); run(s, "\x15")
    out = run(s, "echo ls --almost\t\r", 1.5)
    check("words after echo are not another command's options", "--almost-all" not in out, out)
    if GNU_LS and LS_TRUSTED:
        out = run(s, "ls --almost\t", 4.0)
        check("options come from --help", "--almost-all" in out, out)
    else:
        print("skip options come from --help: this system's ls is not GNU, or sits in a directory that is not root's alone (dksh will not run it)")
    run(s, "\x15")
    run(s, "mytool --\t\t", 1.5); run(s, "\x15")
    run(s, "mytool \t\t", 1.0); run(s, "\x1b"); run(s, "\x15")
    check("a program outside the system folders is not run by Tab", not os.path.exists(ch + "/ran"))
    out = run(s, "ssh build\t")
    check("ssh completes a host from its config", "ssh buildbox" in out, out)
    run(s, "\x15")
    out = run(s, "ssh me@other\t")
    check("ssh completes a known host after user@", "me@otherbox" in out, out)
    run(s, "\x15")
    # A mount point this system has: /proc on Linux, /usr or /home on a BSD.
    mp = next((m for m in ("/proc", "/home", "/usr", "/var", "/boot") if os.path.ismount(m)), None)
    if mp:
        out = run(s, "umount " + mp[:-1] + "\t")
        check("umount completes a mount point", "umount " + mp in out, out)
    run(s, "\x15")
    run(s, "sleep 30 &\r")
    out = run(s, "kill %\t")
    check("kill completes a job", "kill %1" in out, out)
    run(s, "\r")
    run(s, "cd repo\r")
    out = run(s, "git chec\t")
    check("git completes a command", "git checkout" in out, out)
    out = run(s, "top\t")
    check("git completes a branch", "topic/blue" in out, out)
    run(s, "\x15")
    out = run(s, "git checkout rel\t")
    check("git completes a packed tag", "release-9" in out, out)
    run(s, "\x15")
    run(s, 'fn complete_ssh(words, word) { return ["mine-only"] }\r')
    out = run(s, "ssh \t")
    check("a script's own completion wins", "ssh mine-only" in out, out)
    run(s, "\x15")
    s.close()
    shutil.rmtree(ch, ignore_errors=True)

    # a name with a line break is completed in quotes; a pasted line is drawn once
    os.makedirs(home + "/odd")
    open(home + "/odd/two\nlines", "w").close()
    s = start(home)
    run(s, "test -e odd/\t")
    out = run(s, "\r")
    check("tab quotes a file name holding a line break", "error" not in out and "... " not in out, out)
    s.clear()
    text = 'print(len("' + "x" * 8000 + '"))\r'
    paced = sys.platform.startswith("netbsd")
    if paced:
        # NetBSD's pty drops what arrives faster than about a kilobyte at a time, whatever the reader is: in pieces,
        # taking the echo meanwhile (or both ends wait for each other).
        for i in range(0, len(text), 256):
            s.send(text[i:i + 256]); s.read(0.02)
    else:
        s.send(text)
    s.read(1.5)
    check("a long pasted line runs", "\n8000\n" in s.text(), s.text()[-200:])
    if paced:
        print("skip a pasted line is not redrawn per character: the paste had to arrive in pieces on this system")
    else:
        check("a pasted line is not redrawn per character", len(s.buf) < 60000, len(s.buf))
    s.close()

    # exit builtin and login profile
    s = start(home, 'fn prompt() { return "PS> " }\n')
    out = run(s, "exit 3\r", 0.8)
    s.close()
    open(home + "/.config/dksh/profile.dksh", "w").write('env.FROM_PROFILE = "yes"\n')
    s = Session([DKSH, "-l"], cwd=home, env={"HOME": home, "DKSH_SYSCONFDIR": home + "/no-system-config", "XDG_CONFIG_HOME": home + "/.config",
                "XDG_STATE_HOME": home + "/.state", "TERM": "xterm"})
    s.read(0.5)
    out = run(s, "echo $FROM_PROFILE\r")
    check("login shell reads profile.dksh", "yes" in out, out)
    s.close()
finally:
    shutil.rmtree(home, ignore_errors=True)

if subprocess.run([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), "debugger.py"), DKSH]).returncode != 0:
    failures.append("debugger")

if subprocess.run([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), "tetris.py"), DKSH]).returncode != 0:
    failures.append("tetris")

print(f"\ninteractive tests: {len(failures)} failed")
sys.exit(1 if failures else 0)
