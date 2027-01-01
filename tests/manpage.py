#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The shipped module `manpage`: our pages go to roff and back with nothing left unconverted, and the ordinary man
and mdoc macros are read. Usage: manpage.py [path of dksh]"""
import glob, os, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "zig-out/usr/bin/dksh")
failed = []


def run(body, *args):
    with tempfile.TemporaryDirectory() as work:
        script = os.path.join(work, "t.dksh")
        with open(script, "w") as f:
            f.write('import "%s/modules/manpage/manpage" as manpage\n%s\n' % (ROOT, body))
        return subprocess.run([DKSH, script, *args], capture_output=True, text=True, cwd=work)


def check(name, ok, got=""):
    if not ok:
        failed.append(name)
        print("FAIL", name, repr(got)[:400])


def convert(roff):
    with tempfile.NamedTemporaryFile("w", suffix=".1", delete=False) as f:
        f.write(roff)
    r = run('var r = manpage.fromRoff(file.read(args[0]))\nprint(r.markdown)\nfor (u in r.unconverted) { printErr("${u.line}: ${u.text}\\n") }', f.name)
    os.unlink(f.name)
    check("fromRoff runs", r.returncode == 0, r.stderr)
    return r.stdout, r.stderr


for page in sorted(glob.glob(os.path.join(ROOT, "docs/man/*"))):
    out, left = convert(open(page).read())
    check(os.path.basename(page) + ": all of it is converted", left == "", left)
    check(os.path.basename(page) + ": NAME heading", out.startswith("# NAME\n"), out[:80])

man = r'''.TH TOOL 1
.SH NAME
tool \- does a thing
.SH OPTIONS
.TP
\fB\-a\fR, \fB\-\-all\fR
Show all.
.IP \(bu 2
first
.PP
.nf
tool \-a
.fi
.XYZ odd
'''
out, left = convert(man)
for want in ("# NAME\n\ntool - does a thing", "**-a**, **--all**\n: Show all.", "- first", "```\ntool -a\n```"):
    check("man: " + want.split("\n")[0], want in out, out)
check("man: an unknown request is reported with its line", left == "14: .XYZ odd\n", left)

mdoc = '''.Dd today
.Dt TOOL 1
.Os
.Sh NAME
.Nm tool
.Nd does a thing
.Sh SYNOPSIS
.Nm
.Op Fl a
.Ar file
.Bl -tag
.It Fl a
Show all.
.El
.Xr ls 1 .
'''
out, left = convert(mdoc)
for want in ("**tool**", "[**-a**]", "*file*", "**-a**\n: Show all.", "**ls**(1)."):
    check("mdoc: " + want.split("\n")[0], want in out, out)
check("mdoc: all of it is converted", left == "", left)

r = run('print(manpage.toRoff("# NAME\\n\\nt - x\\n"))')
check("toRoff takes the name from NAME", r.stdout.startswith('.TH T 1 "" "" "t"'), r.stdout + r.stderr)
r = run('manpage.toRoff("no name")')
check("toRoff without a name says so", r.returncode != 0 and "NAME" in r.stderr, r.stderr)

print("manpage module: %d failed" % len(failed))
sys.exit(1 if failed else 0)
