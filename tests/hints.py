#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Every `help:` line must be right.

Usage: hints.py /path/to/dksh

Each case is a script with a mistake, its code, the replacement its `help:` line
(or message) names, and the same script with that replacement made. The mistake
must give exactly that code and name the replacement; the fixed script must run.
"""
import os
import re
import subprocess
import sys
import tempfile

dksh = os.path.abspath(sys.argv[1])

CASES = [
    # similar names
    ('var count = 1\nprint(cont)', "E0001", "`count`", 'var count = 1\nprint(count)'),
    ('prnt("x")', "E0001", "`print`", 'print("x")'),
    ('var total = 1\necho ${totl}', "E0001", "`total`", 'var total = 1\necho ${total}'),
    ('ehco hi', "E0004", "`echo`", 'echo hi'),
    ('fn deploy() { echo ok }\ndeply', "E0004", "`deploy`", 'fn deploy() { echo ok }\ndeploy'),
    ('var f = {size: 1}\nprint(f.sizee + 1)', "E0011", "`size`", 'var f = {size: 1}\nprint(f.size + 1)'),
    ('class P { var name = "a" }\nprint(P().nmae)', "E0011", "`name`", 'class P { var name = "a" }\nprint(P().name)'),
    # assignments
    ('x=1\necho $x', "E0003", "`var x = 1`", 'var x = 1\necho $x'),
    ('x=hello\necho $x', "E0003", '`var x = "hello"`', 'var x = "hello"\necho $x'),
    ('dir=/usr/bin\necho $dir', "E0003", '`var dir = "/usr/bin"`', 'var dir = "/usr/bin"\necho $dir'),
    ('h=$HOME\necho $h', "E0003", '`var h = env.HOME`', 'var h = env.HOME\necho $h'),
    ('empty=\necho $empty', "E0003", '`var empty = ""`', 'var empty = ""\necho $empty'),
    ('var n = 1\nvar n = 2', "E0005", "`n = ...`", 'var n = 1\nn = 2'),
    ('const n = 1\nn = 2', "E0006", "`var`", 'var n = 1\nn = 2'),
    # calls and types
    ('fn f(a, b = 2) { }\nf(1, 2, 3)', "E0007", "`f(a, b = ...)`", 'fn f(a, b = 2) { }\nf(1, 2)'),
    ('print(split("a b"))', "E0007", "`split(s, sep)`", 'print(split("a b", " "))'),
    ('print("n" + 1)', "E0008", "`str(x)`", 'print("n" + str(1))'),
    ('var n = 1\nprint("n is " + n)', "E0008", '`"${...}"`', 'var n = 1\nprint("n is ${n}")'),
    ('print("5" - 1)', "E0008", "`int(x)`", 'print(int("5") - 1)'),
    ('if (1) { }', "E0009", "`!= 0`", 'if (1 != 0) { }'),
    ('if ("") { }', "E0009", '`!= ""`', 'if ("" != "") { }'),
    ('var a = [1, 2]\necho $a', "E0010", "`@a`", 'var a = [1, 2]\necho @a'),
    ('var s = "a"\nprint(s.upper())', "E0012", "`upper(s, ...)`", 'var s = "a"\nprint(upper(s))'),
    ('var a = [1]\na.push(2)', "E0012", "`push(a, ...)`", 'var a = [1]\npush(a, 2)'),
    ('var a = [1]\nprint(a.length)', "E0012", "`len(a)`", 'var a = [1]\nprint(len(a))'),
    # jumps and conditions
    ('if true {echo x}', "E0118", "", 'if true { echo x }'),
    ('{echo x}', "E0118", "", 'echo x'),
    ('if (test -d /) { echo y }', "E0115", "`if test -d / {`", 'if test -d / { echo y }'),
    ('if ([ -d / ]) { echo y }', "E0115", "`if [ -d / ] {`", 'if [ -d / ] { echo y }'),
    ('while (grep -q nothing /dev/null) { }', "E0115", "`while grep -q nothing /dev/null {`", 'while grep -q nothing /dev/null { }'),
    ('false || var x = 1', "E0116", "`if ! false { ... }`", 'if ! false { var x = 1 }'),
    ('var n = 0\ntrue && n += 1', "E0116", "`if true { ... }`", 'var n = 0\nif true { n += 1 }'),
    ('false || if true { }', "E0116", "`if ! false { ... }`", 'if ! false { if true { } }'),
    ('var a = ["xy"] |> where(.size > 1) |> collect', "E0012", "`x => len(x)`", 'var a = ["xy"] |> where(x => len(x) > 1) |> collect'),
    ('var date = 5\nif date > 3 { }', "E0117", "`(date > 3)`", 'var date = 5\nif (date > 3) { }'),
    # renamed
    ('print(baseName("/a/b"))', "E0002", "`path.base`", 'print(path.base("/a/b"))'),
    ('print(dirName("/a/b"))', "E0002", "`path.dir`", 'print(path.dir("/a/b"))'),
    ('print(shortPath("/a/b"))', "E0002", "`path.short`", 'print(path.short("/a/b"))'),
    ('print(jsonParse("1"))', "E0002", "`json.parse`", 'print(json.parse("1"))'),
    ('print(jsonStringify(1))', "E0002", "`json.stringify`", 'print(json.stringify(1))'),
    ('print(now())', "E0002", "`time.now`", 'print(time.now())'),
    ('print(date("%Y"))', "E0002", "`time.format`", 'print(time.format("%Y"))'),
    ('print(hostName())', "E0002", "`sys.hostName`", 'print(sys.hostName())'),
    ('print(pid())', "E0002", "`sys.pid`", 'print(sys.pid())'),
    ('print(byteLen("a"))', "E0002", "`bytes.len`", 'print(bytes.len("a"))'),
    ('print(byteSlice("abc", 0, 1))', "E0002", "`bytes.slice`", 'print(bytes.slice("abc", 0, 1))'),
    ('var p = expandPrompt("x")', "E0002", "`term.expandPrompt`", 'var p = term.expandPrompt("x")'),
    # bash habits
    ('if [ -d /tmp ]; then echo y; fi', "E0101", "`if [ -f x ] { echo yes }`", 'if [ -d /tmp ] { echo y }'),
    ('while false; do echo y; done', "E0101", "`if [ -f x ] { echo yes }`", 'while false { echo y }'),
    ('if [ -d /tmp ]\nthen\necho y\nfi', "E0101", "braces", 'if [ -d /tmp ] {\necho y\n}'),
    ('for f in a b; do echo $f; done', "E0102", '`for (f in ["a", "b"]) { }`', 'for (f in ["a", "b"]) { echo $f }'),
    ('function f() { echo hi }\nf', "E0103", "`fn f() { }`", 'fn f() { echo hi }\nf'),
    ('f() { echo hi }\nf', "E0103", "`fn f() { }`", 'fn f() { echo hi }\nf'),
    ('var a = 1\nif (a = 1) { }', "E0104", "`==`", 'var a = 1\nif (a == 1) { }'),
    ('var a = 1\nwhile (a = 2) { }', "E0104", "`==`", 'var a = 1\nwhile (a == 2) { }'),
    ('echo $((1 + 2))', "E0105", "`${1 + 2}`", 'echo ${1 + 2}'),
    ('echo ${HOME:-/x}', "E0106", '`${env.HOME orelse "value"}`', 'echo ${env.HOME orelse "value"}'),
    ('cat <<EOF\nhi\nEOF', "E0107", '`cat <<< "one line"`', 'cat <<< "one line"'),
    ('cat <<EOF\na\nb\nEOF', "E0107", '"""..."""', 'cat <<< """\na\nb\n"""'),
    ('echo bad >&2', "E0108", '`printErr("message")`', 'printErr("message")'),
    ('export A=1', "E0109", '`env.A = "1"`', 'env.A = "1"'),
    ('export MSG=\'say "hi" $x\'', "E0109", '`env.MSG = "say \\"hi\\" \\$x"`', 'env.MSG = "say \\"hi\\" \\$x"'),
    ('unset A', "E0109", "`env.A = null`", 'env.A = null'),
    ('local x=5\necho $x', "E0109", "`var x = 5`", 'var x = 5\necho $x'),
    ('readonly y=abc', "E0109", '`const y = "abc"`', 'const y = "abc"'),
    ('read -p "Name? " name', "E0119", '`var name = input("Name? ")`', 'var name = input("Name? ")'),
    ('read -s pw', "E0119", "`var pw = term.readPassword()`", 'var pw = "x"'),
    ('while read -r row { }', "E0119", "`for (row in readLines()) { }`", 'for (row in readLines()) { }'),
    ('var n = 1 // one', "E0120", "", 'var n = 1 # one'),
    ('var x = 1\nprint (x)', "E0122", "`print(x)`", 'var x = 1\nprint(x)'),
    ('print ("a", 1)', "E0122", '`print("a", 1)`', 'print("a", 1)'),
    ('print (path.join("a", "b"))', "E0122", '`print(path.join("a", "b"))`', 'print(path.join("a", "b"))'),
    ('path.join ("a", "b")', "E0122", '`path.join("a", "b")`', 'var j = path.join("a", "b")'),
    ('fn f(a) { }\nf (1)', "E0122", "`f(1)`", 'fn f(a) { }\nf(1)'),
    # a variable that hides a group
    ('var path = "/a/b"\nprint(path.base("/x/y"))', "E0123", "`path_`", 'var file = "/a/b"\nprint(path.base(file))'),
    ('fn f(json) { return json.parse("1") }', "E0123", "`json_`", 'fn f(doc) { return json.parse("1") }'),
    # a map in a switch arm, several statements in $( ), a number as a command
    ('print(switch (1) { 1 => {a: 1}, else => null })', "E0124", "`({a: 1})`", 'print(switch (1) { 1 => ({a: 1}), else => null })'),
    ('print(switch (1) { 1 => {"a": 1}, else => null })', "E0124", '`({"a": 1})`', 'print(switch (1) { 1 => ({"a": 1}), else => null })'),
    ('/etc/passwd', "E0126", "`chmod +x /etc/passwd`", 'cat /etc/passwd'),
    ('/tmp', "E0126", "`ls /tmp`", 'ls /tmp'),
    ('var s = $(echo a; echo b)', "E0125", "`$(name)`", 'fn both() { echo a; echo b }\nvar s = $(both)'),
    ('var s = $(echo a\necho b)', "E0125", "`$(name)`", 'fn both() { echo a; echo b }\nvar s = $(both)'),
    ('print(switch (1) { 1 => { 5 }, else => 0 })', "E0004", "`pattern => 5`", 'print(switch (1) { 1 => 5, else => 0 })'),
    # reserved names
    ('var if = 1', "E0121", "`if_`", 'var if_ = 1'),
    ('const while = 2', "E0121", "`while_`", 'const while_ = 2'),
    ('var true = 1', "E0121", "`true_`", 'var true_ = 1'),
    ('var null = 1', "E0121", "`null_`", 'var null_ = 1'),
    ('fn for() { }', "E0121", "`for_`", 'fn for_() { }'),
    ('class fn { }', "E0121", "`fn_`", 'class fn_ { }'),
    ('enum switch { a }', "E0121", "`switch_`", 'enum switch_ { a }'),
    ('fn f(return) { }', "E0121", "`return_`", 'fn f(return_) { }'),
    ('var [a, defer] = [1, 2]', "E0121", "`defer_`", 'var [a, defer_] = [1, 2]'),
    ('for (false in [1]) { }', "E0121", "`false_`", 'for (false_ in [1]) { }'),
    ('try { } catch (try) { }', "E0121", "`try_`", 'try { } catch (try_) { }'),
    ('import "x" as import', "E0121", "`import_`", 'var import_ = 1'),
    ('set -u', "E0109", "`set` takes -e and +e", 'set +e'),
    ("alias ll='ls -d'\nll /", "E0109", "`fn ll(...args) { ls -d @args }`", 'fn ll(...args) { ls -d @args }\nll /'),
    ("alias ls='ls -d'\nls /", "E0109", "`fn ls(...args) { command ls -d @args }`", 'fn ls(...args) { command ls -d @args }\nls /'),
    ('if (true) { }\nfi', "E0101", "braces", 'if (true) { }'),
    ('var x = "a"\ncase $x in\na) ;;\nesac', "E0113", '`switch (value) { "a" => print(1), else => print(2) }`', 'var value = "a"\nswitch (value) { "a" => print(1), else => print(2) }'),
    ('echo `echo a b`', "E0110", "`$(echo a b)`", 'echo $(echo a b)'),
    ('echo $1', "E0111", "`${args[0]}`", 'if (len(args) > 0) { echo ${args[0]} }'),
    ('echo $@', "E0111", "`@args`", 'echo @args'),
    ('echo $#', "E0111", "`${len(args)}`", 'echo ${len(args)}'),
    ('echo $$', "E0111", "`${sys.pid()}`", 'echo ${sys.pid()}'),
    ('echo $?', "E0111", "`status(cmd)`", 'echo ${status(true)}'),
    ('var user = "a"\necho user', "E0112", "`echo $user`", 'var user = "a"\necho $user'),
    ('var user = "a"\necho user', "E0112", '`echo "user"`', 'var user = "a"\necho "user"'),
    ('$(echo no-such-command-here)', "E0114", "`echo`", 'echo $(echo no-such-command-here)'),
    ('$(echo no-such-command-here)', "E0114", "`var x = `", 'var x = $(echo no-such-command-here)'),
    ('var x = 1\nif x == 1 { }', "E0004", "`if (x == ...) { }`", 'var x = 1\nif (x == 1) { }'),
    ('var x = 1\nx + 1', "E0004", "`print(x + 1)`", 'var x = 1\nprint(x + 1)'),
    ('var x = 1\nx + 1', "E0004", "`x = x + 1`", 'var x = 1\nx = x + 1'),
    ('var x = 1\nx == 1', "E0004", "`if (x == ...) { }`", 'var x = 1\nif (x == 1) { }'),
    ('var x = 1\nx * 2', "E0004", "`print(x * 2)`", 'var x = 1\nprint(x * 2)'),
    ('var x = 1\nx', "E0004", "`print(x)`", 'var x = 1\nprint(x)'),
    ('var x = [1]\nx[0]', "", "`print(x[0])`", 'var x = [1]\nprint(x[0])'),
    ('var x = {a: 1}\nx.a', "", "`print(x.a)`", 'var x = {a: 1}\nprint(x.a)'),
]

# Mistakes that must not get a hint, and ordinary code that must stay quiet.
QUIET = [
    'echo user', 'var user = "a"\necho "user"', "var user = 1\necho 'user'",
    "echo '$1' '$@' '`x`'", 'echo "a `quoted` word"', 'var user = 1\necho user name',
    'echo a$', 'echo hi &> out.txt', 'cat <<< hi', 'var x = 1 << 2\nprint(x)',
    'switch (1) { 1 => {}, else => {} }', 'var s = $(echo a | cat && echo b)', 'echo "(a)"', 'echo a \\(b\\)', 'var ls = 1\nls /', 'var date = 1\ndate +%s > /dev/null',
    'var in = 1\nvar as = 2\nvar else = 3\nvar catch = 4\nvar test = 5\nvar pub = 6\nvar orelse = 7\nvar extends = 8\nvar finally = 9\nprint(in + as)',
]
NO_HINT = ['zzqqxx_nothing', 'print(qqqqzzzz)', 'var abc = 1\nvar abd = 1\nprint(abe)']

failed = 0


def run(text):
    with tempfile.TemporaryDirectory() as tmp:
        with open(os.path.join(tmp, "t.dksh"), "w") as f:
            f.write(text + "\n")
        env = {"PATH": "/usr/bin:/bin", "HOME": tmp, "XDG_STATE_HOME": tmp, "LC_ALL": "C.UTF-8"}
        return subprocess.run([dksh, "t.dksh"], cwd=tmp, env=env, capture_output=True, text=True,
                              stdin=subprocess.DEVNULL, timeout=20)


def codes(r):
    return sorted(set(re.findall(r"^(?:error|warning)\[(E\d+)\]", r.stderr, re.M)))


def fail(what, text, r):
    global failed
    failed += 1
    print(f"FAIL {what}: {text!r}\n  status {r.returncode}\n  {r.stderr[:600]!r}")


for bad, code, names, good in CASES:
    r = run(bad)
    said = "\n".join(l for l in r.stderr.splitlines() if l.startswith(("help:", "error", "warning")))
    if codes(r) != ([code] if code else []) or names not in said:
        fail(f"expected {code} naming {names}", bad, r)
        continue
    r = run(good)
    if r.returncode != 0 or codes(r):
        fail("the suggested form does not work", good, r)
for text in QUIET:
    r = run(text)
    if r.returncode != 0 or r.stderr:
        fail("should run quietly", text, r)
for text in NO_HINT:
    r = run(text)
    if r.returncode == 0 or "\nhelp:" in r.stderr:
        fail("should fail without a hint", text, r)

# A script can read the code.
r = run('try { var a = [1]\nprint(a[5]) } catch (e) { print(e.errorCode) }\ntry { error("x") } catch (e) { print(e.errorCode) }')
if r.stdout != "E0013\nnull\n":
    fail("e.errorCode", "catch", r)
# --explain and help CODE say the same thing.
a = subprocess.run([dksh, "--explain", "e0001"], capture_output=True, text=True)
b = subprocess.run([dksh, "-c", "help E0001"], capture_output=True, text=True)
if a.returncode != 0 or a.stdout != b.stdout or "E0001" not in a.stdout:
    failed += 1
    print("FAIL --explain and help differ")
if subprocess.run([dksh, "--explain", "E9999"], capture_output=True).returncode != 1:
    failed += 1
    print("FAIL --explain with an unknown code")

print(f"hints: {len(CASES) + len(QUIET) + len(NO_HINT)} cases, {failed} failed")
sys.exit(1 if failed else 0)
