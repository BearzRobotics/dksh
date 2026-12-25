#!/usr/bin/env python3
"""Wrapper functions pass on what the user typed. In `fn ll(...rest) { ls -l @args }` the `@args` is the script's
own `args` (empty at the prompt), not the function's: ll /etc silently ran `ls -l`. This checks that no shipped
file or guide has that, or a parameter named `args` (which hides the script's `args` and makes `dksh -n` warn),
and that the shipped dkshrc.dksh wrappers really hand their arguments to the program.
Usage: wrappers.py [path of dksh]"""
import glob, os, re, subprocess, sys
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
os.chdir(root)
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
failed = []; checks = 0
def check(name, ok, got=None):
    global checks
    checks += 1
    if not ok:
        failed.append(name); print("FAIL", name, "" if got is None else repr(got)[:300])

files = [f for f in glob.glob("data/**/*", recursive=True) + glob.glob("docs/*.md") + glob.glob("docs/manpages/*.md") + glob.glob("modules/*/*")
         if os.path.isfile(f) and not os.path.basename(f).startswith(("PLAN", "REVIEW"))]
bad_splice, bad_param = [], []
for f in sorted(files):
    for n, line in enumerate(open(f, errors="replace").read().split("\n"), 1):
        m = re.search(r"\.\.\.(\w+)\s*\)", line)
        if not m: continue
        if m.group(1) == "args":
            bad_param.append("%s:%d" % (f, n))
        elif "@args" in line.split(m.group(0), 1)[1]:
            bad_splice.append("%s:%d" % (f, n))
check("no function splices @args after declaring another rest name", not bad_splice, bad_splice)
check("no function has a parameter named args", not bad_param, bad_param)

# the real thing: the shipped wrappers pass the path on (an ls that is not there says which path it was given)
for call in ("ll", "la", "l"):
    r = subprocess.run([DKSH, "-c", "source %s/data/dkshrc.dksh\n%s /nonexistent-dir-for-test" % (root, call)],
                       capture_output=True, text=True, timeout=60, env=dict(os.environ, NO_COLOR="1", DKSH_SYSCONFDIR="/nonexistent"))
    check("the shipped %s passes its arguments to ls" % call, "nonexistent-dir-for-test" in r.stderr, r.stderr)
print("wrappers: %d checks, %d failed" % (checks, len(failed)))
sys.exit(1 if failed else 0)
