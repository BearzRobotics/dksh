#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The shell part of dksh against /bin/sh, and against what dksh promises where it differs.

Each case is a command line run in a directory with a few files. `same` cases must print exactly what /bin/sh prints
for the same line (quoting, globbing, redirection, pipes, lists, substitution, the things every shell agrees on).
`says` cases give the expected output: the places where dksh does something else on purpose (no word splitting of a
variable, no brace expansion, a failing command stops the script) are written down here, so a change to them is a decision.

usage: tests/shell_semantics.py [path/to/dksh]
"""
import os
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "zig-out/usr/bin/dksh")
failures = []

SAME = [
    # words and quotes
    'echo a  b', 'echo "a  b"', 'echo a\\ b', 'echo "a\\"b"', "echo ''", 'echo a""b', "echo 'it'\\''s'",
    'echo "tab\there"', 'echo a"b c"d', "echo \"a'b\"", "echo 'a\"b'", 'echo "*"', "echo '*'", 'echo \\*',
    'echo ~ | wc -c | tr -d " "', 'echo "~"', 'echo a~', 'echo ~root',
    # globs
    'echo *', 'echo *.txt', 'echo ?.txt', 'echo [ab].txt', 'echo [!a].txt', 'echo [a-b].txt', 'echo sub/*', 'echo */c.txt',
    'echo *x*', 'echo s*', 'echo "sp ace"*', 'echo [', 'echo a.t?t', 'ls -d *.txt', 'ls sub/*',
    # redirections
    'echo hi > f1; cat f1', 'echo hi > f1; echo more >> f1; cat f1', 'echo hi > f1; cat < f1', 'echo hi > f1; wc -c < f1 | tr -d " "',
    'ls nonexist 2>&1 | wc -l | tr -d " "', 'echo a > f1 2>&1; cat f1', 'echo x >/dev/null; echo y',
    
    # pipes and lists
    'echo a | cat', 'printf "b\\na\\n" | sort', 'printf "b\\na\\n" | sort | head -1', 'echo a | cat | cat | cat', 'true && echo y', 'false || echo n',
    'true && echo a || echo b', 'false && echo a || echo b', 'echo a; echo b', 'echo a;echo b', 'false || false || echo c',
    # substitution
    'echo $(echo hi)', 'echo "$(echo a  b)"', 'echo $(echo a)b', 'echo "x$(echo y)z"', 'echo $(echo $(echo deep))', 
    
    # built-ins and the environment
    'cd sub; pwd | sed "s|.*/||"', 'cd sub; cd ..; pwd | sed "s|.*/||"', 'cd sub && echo ok', 'cd /nonexistent 2>/dev/null || echo no',
    'FOO=1 env | grep -c "^FOO=1$"', 
    # arguments with odd characters
    'printf "%s|" a "b c" d', 'printf "%s|" "" x', 'printf "%s|" a*', 'printf "%s|" "a*"', 'printf "[%s]" "$(echo "")"',
    'printf "%s\\n" "é日本"', 'printf "%s\\n" "a\\\\b"', 
]

SAYS = [
    # a variable is one word, never split (`$x` is `${x}` as an argument)
    ('var x = "a b"; printf "%s|" $x', 'a b|'),
    ('var x = "*"; echo $x', '*'),
    ('var a = ["a b", "c"]; printf "%s|" @a', 'a b|c|'),
    ('var x = ""; printf "[%s]" $x', '[]'),
    ('env.FOO = "a b"; sh -c \'echo "$FOO"\'', 'a b'),
    # a command substitution is one word too, and loses one trailing newline (not all of them)
    ('printf "[%s]" $(printf "a  b")', '[a  b]'),
    ('var o = $(printf "a\\nb"); printf "[%s]" $o', '[a\nb]'),
    ('print("${len($(printf "a\\n\\n"))}\\n")', '2'),
    # no brace expansion; the word is passed as written
    ('echo {a,b}c 2>/dev/null', '{a,b}c'),
    # `status` is the last status, not `$?`
    ('false || true; print("${status()}\\n")', '0'),
    ('sh -c "exit 3" || print("${status()}\\n")', '3'),
    # a failing command stops the script; `||` and `if` take the status
    ('false; echo not reached', ''),
    ('ls /nonexistent-x 2>/dev/null; echo done', ''),
    ('if (false) { echo a } else { echo b }', 'b'),
    ('false || echo ok', 'ok'),
    ('ls /nonexistent-x 2>/dev/null || echo failed', 'failed'),
    # a glob that matches nothing is an error, not the pattern as text
    ('echo nomatch* 2>/dev/null; echo after', ''),
    ('echo "nomatch*"', 'nomatch*'),
    # strings and interpolation
    ('var n = 3; print("n=${n + 1}\\n")', 'n=4'),
    ('print("a\\u{e9}\\n")', 'a\u00e9'),
    ('print("\\$HOME\\n")', '$HOME'),
    # here-strings; the here-document is an error with a hint
    ('cat <<< "one line"', 'one line'),
    ('var t = """a\n  b"""; print("${t}\\n")', 'a\n  b'),
    # environment variables are env.NAME
    ('env.ZZ = "1"; sh -c \'echo $ZZ\'', '1'),
    ('print("${env.HOME == env.HOME}\\n")', 'true'),
    # pipelines and functions and control flow
    ('echo a | cat >/dev/null; print("${debug.pipeStatus()}\\n")', '[0, 0]'),
    ('fn f(a, b = 2) { return a + b }; print("${f(1)} ${f(1, 5)}\\n")', '3 6'),
    ('for (i in 0..3) { printf "%s" $i }; echo', '012'),
    ('var i = 0; while (i < 3) { i += 1 }; print("${i}\\n")', '3'),
    ('try { error("x") } catch (e) { print("caught ${e.message}\\n") }', 'caught x'),
    ('defer print("d\\n"); print("b\\n")', 'b\nd'),
]


def setup():
    d = tempfile.mkdtemp(prefix="shell-sem-")
    for f in ["a.txt", "b.txt", "c.dat", "sp ace.txt", ".hid", "x1", "x2"]:
        open(os.path.join(d, f), "w").write("x\n")
    os.mkdir(os.path.join(d, "sub"))
    open(os.path.join(d, "sub", "c.txt"), "w").write("c\n")
    return d


def run(argv, cmd, d):
    work = os.path.join(tempfile.mkdtemp(prefix="shell-sem-run-"), "w")
    os.mkdir(work)
    for f in os.listdir(d):
        s = os.path.join(d, f)
        if os.path.isdir(s):
            os.mkdir(os.path.join(work, f))
            for g in os.listdir(s):
                open(os.path.join(work, f, g), "w").write("c\n")
        else:
            open(os.path.join(work, f), "w").write("x\n")
    env = dict(os.environ, LC_ALL="C.UTF-8", HOME="/home/example-user")
    try:
        p = subprocess.run(argv + [cmd], capture_output=True, cwd=work, timeout=20, env=env, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        return None
    return p.stdout.decode("utf-8", "replace").rstrip("\n")


def main():
    d = setup()
    same = says = 0
    for cmd in SAME:
        want = run(["/bin/sh", "-c"], cmd, d)
        got = run([DKSH, "-c"], cmd, d)
        same += 1
        if got != want:
            failures.append(cmd)
            print("FAIL same as sh: %s\n    sh:   %r\n    dksh: %r" % (cmd, want, got))
    for cmd, want in SAYS:
        if want is None:
            continue
        got = run([DKSH, "-c"], cmd, d)
        says += 1
        if got != want.rstrip("\n"):
            failures.append(cmd)
            print("FAIL says: %s\n    want: %r\n    got:  %r" % (cmd, want, got))
    print("\n%d lines the same as /bin/sh, %d that dksh does differently on purpose" % (same, says))
    print("shell semantics tests: %d failed" % len(failures))
    return 1 if failures else 0


sys.exit(main())
