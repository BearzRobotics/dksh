#!/usr/bin/env python3
"""Completion files: dksh's shipped ones (git, systemctl, ssh, ip, ffmpeg, ...) and one in XDG_DATA_HOME/dksh/completions,
driven through a pty with Tab. Also checks that every shipped file is valid and uses only the documented keys and kinds.
Usage: completion_files.py [path of dksh]"""
import json, os, shutil, sys, tempfile, time, glob
here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(here, "interactive"))
from ptylib import Session
root = os.path.dirname(here)
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
failed = []; checks = 0
def check(name, ok, got=None):
    global checks
    checks += 1
    if not ok:
        failed.append(name); print("FAIL", name, "" if got is None else repr(got)[-500:])

# 1. every shipped file: valid JSON, only known keys and kinds
KINDS = {"file", "dir", "user", "group", "host", "signal", "job", "pid", "env", "device", "mountpoint", "filesystem", "unit", "branch", "iface", "none"}
NODE_KEYS = {"help", "options", "subcommands", "args", "positional"}
OPT_KEYS = {"names", "help", "value"}
def kind_ok(k):
    if isinstance(k, str): return k in KINDS
    if isinstance(k, list): return all(isinstance(w, str) for w in k)
    return isinstance(k, dict) and set(k) <= {"run", "field"} and isinstance(k.get("run"), list) and all(isinstance(w, str) for w in k["run"])
def node_problems(n, where):
    bad = []
    if not isinstance(n, dict): return [where + ": not an object"]
    for k in n:
        if k not in NODE_KEYS: bad.append("%s: unknown key %s" % (where, k))
    for o in n.get("options", []):
        if not isinstance(o, dict) or not set(o) <= OPT_KEYS or not o.get("names") or not all(isinstance(x, str) and x.startswith("-") for x in o["names"]):
            bad.append("%s: bad option %r" % (where, o))
        elif "value" in o and not kind_ok(o["value"]): bad.append("%s: bad value kind in %r" % (where, o))
    if "args" in n and not kind_ok(n["args"]): bad.append(where + ": bad args")
    if "positional" in n and not (isinstance(n["positional"], list) and all(kind_ok(k) for k in n["positional"])): bad.append(where + ": bad positional")
    for name, s in n.get("subcommands", {}).items(): bad += node_problems(s, where + " " + name)
    return bad
files = sorted(glob.glob(os.path.join(root, "src/completions/*.json")))
check("there are shipped completion files", len(files) >= 8, files)
for f in files:
    try:
        spec = json.load(open(f))
    except Exception as e:
        check(os.path.basename(f) + " is valid JSON", False, str(e)); continue
    problems = node_problems(spec, os.path.basename(f))
    check(os.path.basename(f) + " uses only documented keys and kinds", not problems, problems[:3])

# 2. through a pty
home = os.path.realpath(tempfile.mkdtemp())
data = home + "/data"
os.makedirs(data + "/dksh/completions")
def tool(name, spec):
    open(data + "/dksh/completions/%s.json" % name, "w").write(spec if isinstance(spec, str) else json.dumps(spec))
tool("mytool", {"options": [{"names": ["-v", "--verbose"], "help": "say more"}, {"names": ["--color"], "value": ["always", "never", "auto"], "help": "when"},
                            {"names": ["-u", "--user"], "value": "user"}],
                "subcommands": {"start": {"help": "begin work", "options": [{"names": ["--fast"], "help": "hurry"}], "args": ["slow", "fast", "medium"]},
                                "stop": {"help": "end work", "args": "none"},
                                "load": {"help": "a file", "args": "file"},
                                "pair": {"positional": ["dir", ["red", "green"]]}}})
tool("broken", "{ not json")
tool("empty", {})
os.makedirs(home + "/.config/dksh", exist_ok=True)
open(home + "/.config/dksh/dkshrc.dksh", "w").write('fn prompt() { return "PS> " }\n')
open(home + "/zzfile.txt", "w").write("x")
def start():
    s = Session([DKSH], cwd=home, env={"HOME": home, "DKSH_SYSCONFDIR": home + "/none", "XDG_CONFIG_HOME": home + "/.config", "XDG_STATE_HOME": home + "/.state",
        "XDG_DATA_HOME": data, "XDG_DATA_DIRS": home + "/nodata", "NO_COLOR": "", "TERM": "xterm", "USER": "tester", "LANG": "C.UTF-8"}, cols=100)
    s.read(0.5); s.clear(); return s
def run(s, keys, wait=0.8):
    s.clear(); s.send(keys); s.read(wait); return s.text()
s = start()
def line(keys, wait=0.8):
    out = run(s, keys, wait); run(s, "\x15", 0.2); return out

check("a subcommand completes", "mytool start " in line("mytool sta\t"))
out = line("mytool \t\t", 1.0)
check("the list names each subcommand with its help", "start  begin work" in out and "stop  end work" in out, out)
check("an option completes in the subcommand and in its parent", "--fast" in line("mytool start --f\t") and "--verbose" in line("mytool start --verb\t"))
check("options of the other subcommand are not offered", "--fast" not in line("mytool stop --f\t"))
check("a long option with a fixed value takes =", "--color=" in line("mytool --col\t"))
check("--option=VALUE completes the value", "--color=always" in line("mytool --color=al\t"))
check("the value after an option word completes", "mytool --color never " in line("mytool --color nev\t"))
check("a user kind offers account names", "mytool -u root " in line("mytool -u roo\t"))
check("fixed words complete as the argument", "mytool start fast " in line("mytool start fa\t"))
out = line("mytool --\t\t", 1.0)
check("the help of an option is in the list", "--verbose  say more" in out and "--color  when" in out, out)
check("args none offers no file names", "zzfile" not in line("mytool stop zz\t"))
check("args file offers file names", "zzfile.txt" in line("mytool load zz\t"))
check("positional: the first is a directory, the second fixed words", "mytool pair subdir gre" not in line("mytool pair x\t") and "mytool pair x green " in line("mytool pair x gr\t"))
check("an invalid file is ignored without a word on the screen", "error" not in line("broken zz\t").lower() and "zzfile.txt" in line("broken zz\t"))
check("an empty file leaves the usual completion", "zzfile.txt" in line("empty zz\t"))

# the shipped ones
check("git: a subcommand", "git checkout " in line("git chec\t"))
out = line("git sta\t\t", 1.0)
check("git: the help of a subcommand is in the list", "stash  set changes aside" in out and "status  show the state" in out, out)
check("git: an option of a subcommand", "--amend " in line("git commit --am\t"))
check("git: a nested subcommand", "git stash pop " in line("git stash po\t"))
check("systemctl: a subcommand", "systemctl daemon-reload " in line("systemctl daemon-rel\t"))
check("systemctl: an option value", "--state=failed" in line("systemctl list-units --state=fai\t") or "--state failed" in line("systemctl --state fai\t"))
check("ip: an object and its verb", "ip link show " in line("ip link sh\t"))
check("ssh: the value of -o", "StrictHostKeyChecking=" in line("ssh -o StrictH\t"))
check("ffmpeg: a codec", "libvpx-vp9 " in line("ffmpeg -c:v libvpx-v\t"))
check("ffmpeg: a preset", "ultrafast " in line("ffmpeg -preset ultraf\t"))
check("journalctl: a priority", "warning " in line("journalctl -p warn\t"))
check("chown: the first argument is an account", "chown root " in line("chown roo\t"))
# complete.kind in a script's own function
run(s, 'fn complete_greet(words, word) { return complete.kind("user", word) }\r', 0.5)
check("complete.kind gives accounts to a complete_NAME function", "greet root " in line("greet roo\t"))
run(s, 'fn complete_pick(words, word) { return complete.kind("dir", word) }\r', 0.5)
os.makedirs(home + "/dirone"); open(home + "/dirone/inner", "w").write("")
check("complete.kind('dir') gives directories with a slash and no files", "pick dirone/" in line("pick dirt\t") or "pick dirone/" in line("pick diro\t"))
out = run(s, 'print(complete.kind("signal", "HU"))\r', 0.6)
check("complete.kind at the prompt", '["HUP"]' in out, out)
out = run(s, 'complete.kind("nonsense")\r', 0.6)
check("an unknown kind names the kinds", "does not know the kind" in out and "branch" in out, out)
s.close()
shutil.rmtree(home, ignore_errors=True)
print("completion files: %d of %d checks passed" % (checks - len(failed), checks))
sys.exit(1 if failed else 0)
