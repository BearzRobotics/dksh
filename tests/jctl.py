#!/usr/bin/env python3
"""jctl (modules/journal/jctl.dksh): its help and its refusals, which need no journal. Help is on standard output with
status 0 in both spellings, 78 columns at most, says every option; a bad use says why on standard error with status 2
and prints nothing on standard output. Usage: jctl.py [path of dksh]"""
import os, re, subprocess, sys
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/bin/dksh")
MOD = os.path.join(root, "modules/journal/jctl")
JOURNAL = os.path.join(root, "modules/journal")
failed = []; checks = 0
def check(name, ok, got=None):
    global checks
    checks += 1
    if not ok:
        failed.append(name); print("FAIL", name, "" if got is None else repr(got)[:300])

def jctl(*argv):
    # status is the exit status of main, which the shell function turns into the command's status
    code = 'import "%s" as jctl\nvar rc = jctl.main(%s)\nexit(rc)' % (MOD, json_list(argv))
    return subprocess.run([DKSH, "-c", code], capture_output=True, text=True, timeout=60,
                          env=dict(os.environ, XDG_DATA_HOME=os.path.join(root, "zig-out/share")))
def json_list(a): return "[" + ", ".join('"%s"' % x.replace("\\", "\\\\").replace('"', '\\"') for x in a) + "]"

for flag in ("-h", "--help"):
    r = jctl(flag)
    check(flag + ": status 0, help on stdout, nothing on stderr", r.returncode == 0 and r.stdout.startswith("jctl - ") and not r.stderr, (r.returncode, r.stderr))
h = jctl("-h").stdout
check("help has the sections", all(x in h for x in ("USAGE:", "DESCRIPTION:", "OPTIONS:", "EXIT STATUS:", "EXAMPLES:", "DOCUMENTATION:")), h[:200])
check("help names every option", all(re.search(r"^\s+%s\b" % re.escape(o), h, re.M) for o in ("-n N", "-u UNIT", "-p PRIORITY", "-g REGEX", "-h, --help")))
check("help says the default and the priority names", "Default: 20" in h and all(p in h for p in ("emerg 0", "debug 7")))
check("help fits 78 columns", max(len(l) for l in h.split("\n")) <= 78, max(h.split("\n"), key=len))
check("help works redirected: no escape codes", "\x1b" not in h)
for argv, word in [(["-x"], "unknown option -x"), (["foo"], "takes no operands"), (["-n"], "needs a value"), (["-n", "abc"], "whole number"),
                   (["-n", "-1"], "whole number"), (["-p", "loud"], "-p needs"), (["-u"], "needs a value"), (["-g"], "needs a value")]:
    r = jctl(*argv)
    check("refused: jctl " + " ".join(argv), r.returncode == 2 and word in r.stderr and "--help" in r.stderr and not r.stdout, (r.returncode, r.stderr, r.stdout))
print("jctl: %d checks, %d failed" % (checks, len(failed)))
sys.exit(1 if failed else 0)
