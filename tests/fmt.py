#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Tests for `dksh fmt`.

  1. golden files: tests/fmt/NAME.dksh is formatted and compared with
     NAME.fmt.dksh (`--bless` rewrites the expected files); the expected file
     must be a fixed point.
  2. the whole corpus (tests/spec, examples, data, src, the code blocks of the
     docs): formatting succeeds (exit 2 only for the files that are meant to
     be wrong), is idempotent, keeps every own-line comment, and a formatted
     tree gives the same tree (the formatter checks this itself and exits 3
     when it does not).
  3. the spec suite passes on a formatted copy of tests/spec.
  4. the shipped scripts are already formatted (`dksh fmt --check`).
  5. the command line: in place, --check, --diff, standard input, exit codes.

usage: tests/fmt.py [path/to/dksh] [--bless]
"""
import glob
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
args = [a for a in sys.argv[1:] if not a.startswith("--")]
BLESS = "--bless" in sys.argv
DKSH = os.path.abspath(args[0]) if args else os.path.join(ROOT, "zig-out/usr/bin/dksh")
failures = []


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name)
    if not ok:
        failures.append(name)
        if detail:
            print("    " + str(detail)[:400].replace("\n", "\n    "))


def fmt(text, *flags):
    r = subprocess.run([DKSH, "fmt", *flags, "-"], input=text, capture_output=True, text=True, timeout=60)
    return r.returncode, r.stdout, r.stderr


def comments(text):
    return sorted(l.strip() for l in text.split("\n") if l.strip().startswith("#"))


# ------------------------------------------------------------------ 1. golden
for src in sorted(glob.glob(os.path.join(ROOT, "tests/fmt/*.dksh"))):
    if src.endswith(".fmt.dksh"):
        continue
    want_path = src[: -len(".dksh")] + ".fmt.dksh"
    rc, out, err = fmt(open(src).read())
    name = os.path.basename(src)
    check(f"golden {name}: formats", rc == 0, err)
    if BLESS and rc == 0:
        open(want_path, "w").write(out)
    want = open(want_path).read() if os.path.exists(want_path) else None
    check(f"golden {name}: matches {os.path.basename(want_path)}", out == want, f"got:\n{out}")
    rc, again, _ = fmt(out)
    check(f"golden {name}: the result is a fixed point", rc == 0 and again == out)

# ------------------------------------------------------------------ 2. corpus
corpus = []
for pat in ("tests/spec/*.dksh", "examples/**/*.dksh", "data/*.dksh", "data/dkshrc.d/*", "src/*.dksh"):
    for f in sorted(glob.glob(os.path.join(ROOT, pat), recursive=True)):
        if f.endswith("README"):
            continue
        corpus.append((os.path.relpath(f, ROOT), open(f).read()))
n = 0
for f in sorted(glob.glob(os.path.join(ROOT, "docs/**/*.md"), recursive=True)) + [os.path.join(ROOT, "README.md"), os.path.join(ROOT, "examples/tetris/README.md")]:
    if not os.path.exists(f):
        continue
    for m in re.finditer(r"^```dksh\n(.*?)^```", open(f).read(), re.S | re.M):
        n += 1
        corpus.append((f"{os.path.relpath(f, ROOT)} block {n}", m.group(1)))
# Files that are wrong on purpose: exit 2, and nothing else is wrong with them.
bad = bad_syntax = bad_idem = bad_comments = bad_unsafe = 0
details = []
for name, text in corpus:
    rc, out, err = fmt(text)
    if rc == 2:
        # a syntax error: the plain parser must say the same
        r = subprocess.run([DKSH, "-n", "-c", text], capture_output=True, text=True)
        if r.returncode != 2:
            bad_syntax += 1
            details.append(f"{name}: fmt says syntax error, dksh -n does not: {err[:100]}")
        continue
    if rc != 0:
        bad_unsafe += 1
        details.append(f"{name}: exit {rc}: {err[:120]}")
        continue
    rc2, again, _ = fmt(out)
    if rc2 != 0 or again != out:
        bad_idem += 1
        details.append(f"{name}: not idempotent")
    if comments(text) != comments(out):
        bad_comments += 1
        details.append(f"{name}: comments changed")
    if " " in "".join(l[: len(l) - len(l.lstrip(" \t"))] for l in out.split("\n")) and "\"\"\"" not in out:
        details.append(f"{name}: a space in indentation")
    if not out.endswith("\n") and out:
        details.append(f"{name}: no final newline")
# The examples in docs/style.md are the style: each must be formatted already.
style = open(os.path.join(ROOT, "docs/style.md")).read()
for m_ in re.finditer(r"^```dksh\n(.*?)^```", style, re.S | re.M):
    rc, out, err = fmt(m_.group(1))
    check("docs/style.md: a dksh example is formatted already: " + m_.group(1).split("\n")[0][:40], rc == 0 and out == m_.group(1), out)
check(f"corpus: {len(corpus)} files and doc blocks format (no exit 3)", bad_unsafe == 0, "\n".join(details))
check("corpus: a syntax error is a syntax error for dksh -n too", bad_syntax == 0, "\n".join(details))
check("corpus: formatting twice changes nothing more", bad_idem == 0, "\n".join(details))
check("corpus: every own-line comment is kept", bad_comments == 0, "\n".join(details))

# --------------------------------------------- 3. the spec suite on formatted code
tmp = tempfile.mkdtemp()
try:
    # two levels down, with the shipped modules beside: a spec script imports them as "../../modules/..."
    spec = os.path.join(tmp, "tests", "spec")
    shutil.copytree(os.path.join(ROOT, "tests/spec"), spec)
    shutil.copytree(os.path.join(ROOT, "modules"), os.path.join(tmp, "modules"))
    os.makedirs(os.path.join(tmp, "src")); shutil.copy(os.path.join(ROOT, "src/services.dksh"), os.path.join(tmp, "src/services.dksh"))  # tests/spec/services_dinit.dksh sources it
    todo = [f for f in sorted(glob.glob(spec + "/*.dksh"))]
    # in place, many files in one run; the ones that are wrong on purpose exit 2 and stay
    r = subprocess.run([DKSH, "fmt", *todo], capture_output=True, text=True, timeout=300)
    check("spec copy: dksh fmt FILE... runs over the whole suite", r.returncode in (0, 2) and "means" not in r.stderr, r.stderr[-300:])
    # error line numbers move when lines are joined or split: only compare what formatting cannot change
    changed = sum(1 for f in todo if open(f).read() != open(os.path.join(ROOT, "tests/spec", os.path.basename(f))).read())
    env = dict(os.environ, SPEC_DIR=spec)
    r = subprocess.run([shutil.which("bash") or "sh", os.path.join(ROOT, "tests/run_spec.sh"), DKSH], capture_output=True, text=True, env=env, timeout=1200)
    tail = r.stdout.strip().split("\n")[-1] if r.stdout.strip() else ""
    # Layout changes line numbers in a few expected messages; those, and only those, may differ.
    fails = [l for l in r.stdout.split("\n") if l.startswith("FAIL")]
    ok_names = [l for l in fails if ": err differs" in l]
    check(f"spec copy: formatted ({changed} of {len(todo)} files changed) gives the same output", all(": err differs" in l for l in fails), "\n".join(fails))
    # .editorconfig: the nearest file decides, root stops the search, --indent beats it
    ec = os.path.join(tmp, "ec")
    os.makedirs(os.path.join(ec, "sub"))
    open(os.path.join(ec, ".editorconfig"), "w").write("root = true\n[*.dksh]\nindent_style = space\nindent_size = 2\n")
    open(os.path.join(ec, "sub", ".editorconfig"), "w").write("[*.{dksh,txt}]\nindent_size = 3\n")
    src = "fn f() {\nprint(1)\n}\n"
    for rel in ("a.dksh", "sub/b.dksh", "c.dksh"):
        open(os.path.join(ec, rel), "w").write(src)
    subprocess.run([DKSH, "fmt", "a.dksh", "sub/b.dksh"], cwd=ec)
    subprocess.run([DKSH, "fmt", "--indent=4", "c.dksh"], cwd=ec)
    got = [open(os.path.join(ec, r)).read().split("\n")[1] for r in ("a.dksh", "sub/b.dksh", "c.dksh")]
    check(".editorconfig sets the indentation, the nearest file wins, --indent beats it",
          got == ["  print(1)", "   print(1)", "    print(1)"], got)
finally:
    shutil.rmtree(tmp, ignore_errors=True)

# --------------------------------------------- 4. the shipped scripts are formatted
shipped = []
for pat in ("examples/**/*.dksh", "data/*.dksh", "src/*.dksh"):
    shipped += sorted(glob.glob(os.path.join(ROOT, pat), recursive=True))
r = subprocess.run([DKSH, "fmt", "--check", *shipped], capture_output=True, text=True)
check(f"shipped scripts ({len(shipped)}) are formatted", r.returncode == 0, r.stdout + r.stderr)

# --------------------------------------------------------- 5. the command line
tmp = tempfile.mkdtemp()
try:
    messy = "if (x==1)\n{\nprint( 1 )\n}\n"
    tidy = "if (x == 1) {\n\tprint(1)\n}\n"
    tidy4 = "if (x == 1) {\n    print(1)\n}\n"
    p = os.path.join(tmp, "a.dksh")
    open(p, "w").write(messy)
    r = subprocess.run([DKSH, "fmt", "--check", p], capture_output=True, text=True)
    check("--check names the file and exits 1", r.returncode == 1 and r.stdout.strip() == p and open(p).read() == messy, (r.returncode, r.stdout))
    r = subprocess.run([DKSH, "fmt", "--diff", p], capture_output=True, text=True)
    check("--diff prints a unified diff and changes nothing", r.returncode == 0 and r.stdout.startswith("--- ") and "\n+\tprint(1)" in r.stdout and open(p).read() == messy, r.stdout)
    r = subprocess.run([DKSH, "fmt", p], capture_output=True, text=True)
    check("FILE rewrites it in place and prints nothing", r.returncode == 0 and r.stdout == "" and r.stderr == "" and open(p).read() == tidy, (r.stdout, r.stderr))
    r = subprocess.run([DKSH, "fmt", "--check", p], capture_output=True, text=True)
    check("--check on a formatted file exits 0, says nothing", r.returncode == 0 and r.stdout == "")
    r = subprocess.run([DKSH, "fmt", "--diff", p], capture_output=True, text=True)
    check("--diff on a formatted file prints nothing", r.returncode == 0 and r.stdout == "")
    mode_before = os.stat(p).st_mode
    os.chmod(p, 0o755)
    open(p, "w").write(messy)
    subprocess.run([DKSH, "fmt", p])
    check("rewriting keeps the file's mode", os.stat(p).st_mode & 0o777 == 0o755)

    r = subprocess.run([DKSH, "fmt", "-"], input=messy, capture_output=True, text=True)
    check("- reads standard input, writes standard output", r.returncode == 0 and r.stdout == tidy)

    r = subprocess.run([DKSH, "fmt", "--indent=4", "-"], input=messy, capture_output=True, text=True)
    check("--indent=4 indents with four spaces", r.returncode == 0 and r.stdout == tidy4, r.stdout)
    r = subprocess.run([DKSH, "fmt", "--indent=2", "-"], input=tidy4, capture_output=True, text=True)
    check("--indent=2 re-indents a formatted file", r.returncode == 0 and r.stdout == "if (x == 1) {\n  print(1)\n}\n", r.stdout)
    r = subprocess.run([DKSH, "fmt", "--indent=4", "--check", p], capture_output=True, text=True)
    check("--check follows --indent: a tab file is not formatted for four spaces", r.returncode == 1 and r.stdout.strip() == p, (r.returncode, r.stdout))
    for bad_width in ("--indent=0", "--indent=9", "--indent=x", "--indent=", "--indent", "--indent=tab", "--indent=-1"):
        r = subprocess.run([DKSH, "fmt", bad_width, "-"], input=messy, capture_output=True, text=True)
        check(f"{bad_width} is refused with a clear message", r.returncode == 2 and "1 to 8" in r.stderr and "help:" in r.stderr, r.stderr)
    # a tab or spaces inside a string or a command stay as written
    rc, out, _ = fmt("if (x) {\n  var s = \"a\tb   c\"\n  echo  a\tb\n}\n")
    check("tabs and spaces inside strings and commands stay", rc == 0 and out == "if (x) {\n\tvar s = \"a\tb   c\"\n\techo  a\tb\n}\n", repr(out))

    bad = os.path.join(tmp, "bad.dksh")
    open(bad, "w").write("if (x) {\n")
    r = subprocess.run([DKSH, "fmt", bad], capture_output=True, text=True)
    check("a syntax error exits 2 with the usual message and leaves the file alone", r.returncode == 2 and "unclosed" in r.stderr and bad in r.stderr and open(bad).read() == "if (x) {\n", r.stderr)
    r = subprocess.run([DKSH, "fmt", bad, p], capture_output=True, text=True)
    check("one bad file does not stop the others", r.returncode == 2 and open(p).read() == tidy)
    r = subprocess.run([DKSH, "fmt", os.path.join(tmp, "nope.dksh")], capture_output=True, text=True)
    check("a missing file exits 2", r.returncode == 2 and "nope.dksh" in r.stderr, r.stderr)
    r = subprocess.run([DKSH, "fmt", "--check", "--diff", p], capture_output=True, text=True)
    check("--check and --diff together are refused", r.returncode == 2)
    r = subprocess.run([DKSH, "fmt", "--bogus", p], capture_output=True, text=True)
    check("an unknown option is refused", r.returncode == 2 and "unknown option" in r.stderr)
    r = subprocess.run([DKSH, "fmt"], capture_output=True, text=True)
    check("no file is a usage error", r.returncode == 2 and "usage" in r.stderr)
    r = subprocess.run([DKSH, "fmt", "--help"], capture_output=True, text=True)
    check("--help prints the usage", r.returncode == 0 and "usage: dksh fmt" in r.stdout)
    # a script called fmt is still reachable
    script = os.path.join(tmp, "fmt")
    open(script, "w").write('print("ran\\n")\n')
    r = subprocess.run([DKSH, "./fmt"], capture_output=True, text=True, cwd=tmp)
    check("a script named fmt runs as ./fmt", r.stdout == "ran\n", r.stderr)
    # CRLF input, trailing space, a missing final newline and an empty file
    rc, out, _ = fmt("var x = 1   \r\nvar y = 2")
    check("CRLF and a missing final newline are fixed", rc == 0 and out == "var x = 1\nvar y = 2\n", repr(out))
    rc, out, _ = fmt("\n\n  \n")
    check("a file with only blank lines becomes empty", rc == 0 and out == "")
finally:
    shutil.rmtree(tmp, ignore_errors=True)

print(f"\nfmt tests: {len(failures)} failed")
sys.exit(1 if failures else 0)
