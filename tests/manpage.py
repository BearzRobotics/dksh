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

# what a page defines or asks of roff: nothing is lost in silence
out, left = convert('.TH X 1\n.de QQ\n..\n.de XX\nbody\n.  .\n.SH AFTER\nkept\n.ig\nhidden\n.  .\nshown\n')
check("a body closed with `.  .` ends there", "# AFTER" in out and "kept" in out and "shown" in out and "hidden" not in out, out)
out, left = convert('.TH X 1\n.de XX\nno end\n.SH AFTER\nkept\n')
check("a definition with no end loses nothing and is reported", "kept" in out and left.startswith("2: .de XX"), (out, left))
out, left = convert('.TH X 1\n.if n\\{\\\n.SH ONE\nfirst\n.\\}\n.if \\n(.f \\{\\\nsecond\n.\\}\n.ie \\n(.q third\n.el fourth\n')
check("a condition before a brace is read", "# ONE" in out and "first" in out, out)
check("what cannot be decided is kept and reported", all(w in out for w in ("second", "third", "fourth")) and len(left.splitlines()) == 2, (out, left))
out, left = convert('.TH X 1\n.de XX\n.ie \\\\n(.$=1 one \\\\$1\n.el two\n..\n.XX a\n.nr y 2\n.nr y +1\n.if \\ny=3 added\n')
check("argument count and added registers", "one a" in out and "two" not in out and "added" in out and left == "", (out, left))
out, left = convert('.TH X 1\n.ie n \\{\\\n.ie t no\n.el yes\n.\\}\n.el OUTEREL\n')
check("nested .ie and .el", "yes" in out and "OUTEREL" not in out and "no" not in out.split(), (out, left))
out, left = convert('.TH X 1\na \\\nb\n.zz\n')
check("line numbers are those of the page", left == "4: .zz\n", left)

r = run('print(manpage.toRoff("# NAME\\n\\nt - x\\n"))')
check("toRoff takes the name from NAME", r.stdout.startswith('.TH T 1 "" "" "t"'), r.stdout + r.stderr)
r = run('manpage.toRoff("no name")')
check("toRoff without a name says so", r.returncode != 0 and "NAME" in r.stderr, r.stderr)

print("manpage module: %d failed" % len(failed))
sys.exit(1 if failed else 0)
