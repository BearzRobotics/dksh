#!/usr/bin/env python3
"""modules/migrate: what a bash or zsh startup file becomes. Every conversion rule, every reason for leaving a
line, that the file read is never changed and nothing is written, that `show` prints and `tui` marks lines
through a pseudo-terminal. Usage: migrate.py [path of dksh]"""
import json, os, re, signal, subprocess, sys, tempfile, shutil, time
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
MOD = os.path.join(root, "modules/migrate/migrate")
failed = []; checks = 0
def check(name, ok, got=None):
    global checks
    checks += 1
    if not ok:
        failed.append(name); print("FAIL", name, "" if got is None else repr(got)[:400])

tmp = tempfile.mkdtemp()
env = dict(os.environ, HOME=tmp, LANG="C.UTF-8")
env.pop("EDITOR", None)
env["ALREADYEXPORTED"] = "1"

def report(src):
    f = os.path.join(tmp, "rc")
    open(f, "w").write(src)
    before = os.stat(f).st_mtime_ns
    code = 'import "%s" as migrate\nprint(json.stringify(migrate.read("%s")))' % (MOD, f)
    r = subprocess.run([DKSH, "-c", code], capture_output=True, text=True, env=env, timeout=60)
    check("read does not fail: " + src.split("\n")[0][:40], r.returncode == 0, r.stderr)
    check("the file is untouched", os.stat(f).st_mtime_ns == before and open(f).read() == src)
    return json.loads(r.stdout) if r.returncode == 0 else {"proposals": [], "skipped": []}

def one(src):
    r = report(src)
    return r["proposals"], r["skipped"]

# ---- conversions
for src, want in [
    ('export PATH="$PATH:/opt/bin"', 'env.PATH = "${env.PATH}:/opt/bin"'),
    ('export PATH=/opt/bin:$PATH', 'env.PATH = "/opt/bin:${env.PATH}"'),
    ('export PATH="$HOME/.local/bin:$PATH"', 'env.PATH = "${env.HOME}/.local/bin:${env.PATH}"'),
    ('export PATH="~/bin:$PATH"', 'env.PATH = "${env.HOME}/bin:${env.PATH}"'),
    ('export PATH="${HOME}/x:$PATH"', 'env.PATH = "${env.HOME}/x:${env.PATH}"'),
    ('export EDITOR=vim', 'env.EDITOR = "vim"'),
    ("export GREETING='hello world'", 'env.GREETING = "hello world"'),
    ('export ANDROID_HOME=$HOME/Android/Sdk  # sdk', 'env.ANDROID_HOME = "${env.HOME}/Android/Sdk"'),
    ('ALREADYEXPORTED=2', 'env.ALREADYEXPORTED = "2"'),
    ('. "$HOME/.cargo/env"', 'env.PATH = "${env.HOME}/.cargo/bin:${env.PATH}"'),
    ('source ~/.cargo/env', 'env.PATH = "${env.HOME}/.cargo/bin:${env.PATH}"'),
    ("alias ll='ls -alF'", 'fn ll(...rest) { ls -alF @rest }'),
    ("alias ls='ls --color=auto'", 'fn ls(...rest) { command ls --color=auto @rest }'),
    ('alias grep="grep --color=auto"', 'fn grep(...rest) { command grep --color=auto @rest }'),
]:
    p, s = one(src + "\n")
    check("converted: " + src, len(p) == 1 and p[0]["dksh"] == want and not s, (p, s))

# the file each line belongs in
p, _ = one('export A=1\nalias l="ls"\n')
check("exports go to profile, aliases to dkshrc", [x["target"] for x in p] == ["profile", "dkshrc"], p)

# ---- left alone, with a reason that names the problem
for src, word in [
    ('export FOO="$(cat /etc/hostname)"', "command substitution"),
    ('export BAR="${X:-y}"', "command substitution"),
    ('export BAZ=`date`', "command substitution"),
    ('eval "$(starship init bash)"', "init"),
    ('shopt -s histappend', "option"),
    ('set -o vi', "option"),
    ("PS1='\\u@\\h \\w\\$ '", "prompt"),
    ('HISTSIZE=1000', "history"),
    ('export HISTFILESIZE=2000', "history"),
    ('NOTEXPORTED=1', "not exported"),
    ('source ~/.bash_aliases', "not followed"),
    ('[ -f ~/x ] && . ~/x', "condition"),
    ("alias g='git log | head'", "alias"),
    ("alias ..='cd ..'", "function name"),
    ("alias a='echo $HOME'", "alias"),
    ('cd /tmp', "not recognized"),
]:
    p, s = one(src + "\n")
    check("left alone: " + src, not p and len(s) == 1 and word in s[0]["why"], (p, s))

# ---- structure: comments and blanks vanish, blocks and functions are not run through, line numbers are the file's
p, s = one('# a comment\n\nexport A=1\nif [ -d /x ]; then\n  export B=2\nfi\nmkcd() {\n  mkdir -p "$1"\n  export C=3\n}\nexport D=4\n')
check("a line inside an if is converted, with the note", [x["line"] for x in p if x["dksh"].startswith("env.B")] == [5] and "if" in (next(x for x in p if x["dksh"].startswith("env.B"))["note"] or ""), p)
check("a function body is not converted", not any(x["dksh"].startswith("env.C") for x in p), p)
check("the line after the block is again plain", any(x["dksh"] == 'env.D = "4"' and x["line"] == 11 and not x["note"] for x in p), p)
check("the if and the function are listed", {x["line"] for x in s} >= {4, 7}, s)
p, _ = one('export PATH="$PATH:/a" \\\n  # no\nexport E=5\n')
check("a line ending in a backslash goes on, and the numbers stay the file's", len(p) >= 1 and p[-1]["line"] == 3, p)

# ---- not a file
r = subprocess.run([DKSH, "-c", 'import "%s" as migrate\nmigrate.read("/no/such/file")' % MOD], capture_output=True, text=True, env=env)
check("a missing file is an error that says so", r.returncode != 0 and "is not a file" in r.stderr, r.stderr)

# ---- show: standard output, grouped, nothing else
f = os.path.join(tmp, "rc")
open(f, "w").write('export PATH="$PATH:/opt/bin"\nalias ll="ls -l"\nshopt -s x\n')
code = 'import "%s" as migrate\nmigrate.show(migrate.read("%s"))' % (MOD, f)
r = subprocess.run([DKSH, "-c", code], capture_output=True, text=True, env=env)
out = r.stdout
check("show prints to stdout and nothing to stderr", r.returncode == 0 and out and not r.stderr, r.stderr)
check("show groups by the file each line belongs in", out.index("---- for profile.dksh") < out.index('env.PATH = "${env.PATH}:/opt/bin"') < out.index("---- for dkshrc.dksh") < out.index("fn ll(...rest)"), out)
check("show lists what was not converted, with the reason", "not converted" in out and "shopt -s x" in out and "an option or key binding of the other shell" in out, out)
check("show says nothing was written", "Nothing was written" in out, out)
open(os.path.join(tmp, "review.dksh"), "w").write(out)
r2 = subprocess.run([DKSH, "-n", os.path.join(tmp, "review.dksh")], capture_output=True, text=True, env=env)
os.remove(os.path.join(tmp, "review.dksh"))
check("every line of the output is a comment or a dksh line (it parses)", r2.returncode == 0, r2.stderr)
code = 'import "%s" as migrate\nmigrate.show(migrate.read("%s"), {skipped: false})' % (MOD, f)
out2 = subprocess.run([DKSH, "-c", code], capture_output=True, text=True, env=env).stdout
check("skipped: false leaves the list out", "not converted" not in out2 and "fn ll" in out2, out2)
check("nothing was written anywhere", sorted(os.listdir(tmp)) == ["rc"], os.listdir(tmp))

# ---- files(): the ones that exist, in the order the shells read them
for n in [".bashrc", ".profile", ".zshrc", ".unrelated"]: open(os.path.join(tmp, n), "w").write("")
r = subprocess.run([DKSH, "-c", 'import "%s" as migrate\nprint(json.stringify(migrate.files()))' % MOD], capture_output=True, text=True, env=env)
check("files finds the startup files in HOME in reading order", r.returncode == 0 and [os.path.basename(x) for x in json.loads(r.stdout)] == [".profile", ".bashrc", ".zshrc"], r.stdout + r.stderr)

# ---- tui through a pty: Enter unmarks the first line, the entry at the end prints the rest
import pty, select, fcntl, termios, struct
open(f, "w").write('export A=1\nexport B=2\nexport C=3\n')
script = os.path.join(tmp, "tui.dksh")
open(script, "w").write('import "%s" as migrate\nmigrate.tui("%s")\n' % (MOD, f))
pid, fd = pty.fork()
if pid == 0:
    signal.signal(signal.SIGINT, signal.SIG_DFL); signal.signal(signal.SIGQUIT, signal.SIG_DFL)
    os.environ.update(env); os.environ["TERM"] = "xterm-256color"
    os.execv(DKSH, [DKSH, script])
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 100, 0, 0))
buf = b""
def pump(t):
    global buf
    end = time.time() + t
    while time.time() < end:
        r_, _, _ = select.select([fd], [], [], 0.1)
        if r_:
            try: buf += os.read(fd, 65536)
            except OSError: return
pump(1.5)
os.write(fd, b"\r"); pump(0.6)                       # unmark A
for _ in range(3): os.write(fd, b"\x1b[B"); pump(0.2)   # to "show the lines that are marked"
os.write(fd, b"\r"); pump(1.5)
text = re.sub(rb"\x1b\[[0-9;?]*[a-zA-Z]|\x1b[()][A-Z0-9]", b"", buf).decode("utf8", "replace")
tail = text[text.rindex("# migrate:"):] if "# migrate:" in text else ""
check("tui prints the marked lines when asked", 'env.B = "2"' in tail and 'env.C = "3"' in tail, text[-600:])
check("tui leaves out the line that was unmarked", 'env.A = "1"' not in tail, tail)
try: os.kill(pid, 9)
except ProcessLookupError: pass
try: os.waitpid(pid, 0)
except ChildProcessError: pass
check("tui wrote no file", sorted(os.listdir(tmp)) == sorted([".bashrc", ".profile", ".zshrc", ".unrelated", "rc", "tui.dksh"]), os.listdir(tmp))

# ---- tui without a terminal says what to use instead
r = subprocess.run([DKSH, "-c", 'import "%s" as migrate\nmigrate.tui("%s")' % (MOD, f)], capture_output=True, text=True, env=env, stdin=subprocess.DEVNULL)
check("tui without a terminal is refused and names migrate.show", r.returncode != 0 and "needs a terminal" in r.stderr and "migrate.show" in r.stderr, r.stderr)

shutil.rmtree(tmp, ignore_errors=True)
print("migrate: %d checks, %d failed" % (checks, len(failed)))
sys.exit(1 if failed else 0)
