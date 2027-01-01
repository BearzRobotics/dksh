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
import shutil
import subprocess
import sys
import tempfile

dksh = os.path.abspath(sys.argv[1])

CASES = [
    # bash habits
    ('PATH = /sys:$PATH:/x', "E0003", '`var PATH = "/sys:${env.PATH}:/x"`', 'var PATH = "/sys:${env.PATH}:/x"'),
    ('P = $HOME', "E0003", "`var P = env.HOME`", 'var P = env.HOME'),
    ('. /dev/null', "E0109", "`source FILE`", 'source /dev/null'),
    ('!!', "E0109", "history expansion", 'echo ok'),
    ('echo a\n!$', "E0109", "Alt-.", 'echo a'),
    ('time sleep 0', "E0109", "`time.measure(fn)`", 'var secs = time.measure(() => { sleep 0 })'),
    ('print("h: $env.HOME\\n")', "E0129", "`${env.HOME}`", 'print("h: ${env.HOME}\\n")'),
    ('var n = 0\n((n++))', "E0128", "`n++`", 'var n = 0\nn++'),
    ('a=(1 2 3)\necho @a', "E0128", "`var a = [1, 2, 3]`", 'var a = [1, 2, 3]\necho @a'),
    ('var s = "ab"\necho ${#s}', "E0128", "`len(x)`", 'var s = "ab"\necho ${len(s)}'),
    ('var a = [1]\necho ${a[@]}', "E0128", "`@name`", 'var a = [1]\necho @a'),
    ('var s = "ab"\necho ${s^^}', "E0128", "`${text.upper(s)}`", 'var s = "ab"\necho ${text.upper(s)}'),
    ('var s = "AB"\necho ${s,,}', "E0128", "`${text.lower(s)}`", 'var s = "AB"\necho ${text.lower(s)}'),
    ('cat <(echo hi)', "E0128", "`$(command)`", 'echo $(echo hi)'),
    ('echo hi |& cat', "E0128", "`command 2>&1 | other`", 'echo hi 2>&1 | cat'),
    ('echo {1..3}', "E0128", "`1..4`", 'for (i in 1..4) { print(i) }'),
    # a name with no one similar: declare it (two equally near names count as none)
    ('print(qqqqzzzz)', "E0001", "`var qqqqzzzz = ...`", 'var qqqqzzzz = 1\nprint(qqqqzzzz)'),
    ('var abc = 1\nvar abd = 1\nprint(abe)', "E0001", "`var abe = ...`", 'var abe = 1\nprint(abe)'),
    # a pattern method called on `regex` itself, as the help pages are titled
    ('print(regex.replace("a1", "x"))', "E0012", "`pattern.replace(...)`", 'var pattern = regex("1")\nprint(pattern.replace("a1", "x"))'),
    ('print(regex.test("a1"))', "E0012", "`pattern.test(...)`", 'var pattern = regex("1")\nprint(pattern.test("a1"))'),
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
    ('print(text.split())', "E0007", "`text.split(s, sep = white space, limit = all)`", 'print(text.split("a b"))'),
    ('print("n" + 1)', "E0008", "`str(x)`", 'print("n" + str(1))'),
    ('var n = 1\nprint("n is " + n)', "E0008", '`"${...}"`', 'var n = 1\nprint("n is ${n}")'),
    ('print("5" - 1)', "E0008", "`int(x)`", 'print(int("5") - 1)'),
    ('if (1) { }', "E0009", "`!= 0`", 'if (1 != 0) { }'),
    ('if ("") { }', "E0009", '`!= ""`', 'if ("" != "") { }'),
    ('var a = [1, 2]\necho $a', "E0010", "`@a`", 'var a = [1, 2]\necho @a'),
    ('var s = "a"\nprint(s.upper())', "E0012", "`text.upper(s, ...)`", 'var s = "a"\nprint(text.upper(s))'),
    ('var s = "é"\nprint(s.toAscii())', "E0012", "`text.toAscii(s, ...)`", 'var s = "é"\nprint(text.toAscii(s))'),
    ('var a = [1]\na.push(2)', "E0012", "`list.push(a, ...)`", 'var a = [1]\nlist.push(a, 2)'),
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
    ('var a = ["xy"] |> where(.size > 1) |> list.collect', "E0012", "`x => len(x)`", 'var a = ["xy"] |> where(x => len(x) > 1) |> list.collect'),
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
    ('type cd', "E0109", "`which cd`", 'which cd'),
    ('type', "E0109", "`type(x)` is the kind of a value", 'print(type(1))'),
    ('print("caf\\xE9")', "E0127", "`\\u{e9}`", 'print("caf\\u{e9}")'),
    ('print("x\\x4")', "E0127", "needs a second hex digit", 'print("x\\x41")'),
    ('print("a\\qb")', "E0127", "the escapes are", 'print("a\\nb")'),
    ('local x=5\necho $x', "E0109", "`var x = 5`", 'var x = 5\necho $x'),
    ('readonly y=abc', "E0109", '`const y = "abc"`', 'const y = "abc"'),
    ('read -p "Name? " name', "E0119", '`var name = input("Name? ")`', 'var name = input("Name? ")'),
    ('read -s pw', "E0119", "`var pw = term.readPassword()`", 'var pw = "x"'),
    ('while read -r row { }', "E0119", "`for (row in file.lines()) { }`", 'for (row in file.lines()) { }'),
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
    ('echo $?', "E0111", "`status`", 'status'),
    ('echo $status', "E0111", "`status`", 'status'),
    ('var x = status', "E0111", "`status()`", 'var x = status()'),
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
    # names from other languages
    ('print(toInt("5"))', "E0001", "`int(x)`", 'print(int("5"))'),
    ('print(parseInt("5"))', "E0001", "`int(x)`", 'print(int("5"))'),
    ('print(length([1]))', "E0001", "`len(x)`", 'print(len([1]))'),
    ('print(toString(1))', "E0001", "`str(x)`", 'print(str(1))'),
    ('print(True)', "E0001", "`true`", 'print(true)'),
    ('print(False)', "E0001", "`false`", 'print(false)'),
    ('var x = None', "E0001", "`null`", 'var x = null'),
    ('puts("a")', "E0001", '`print("${x}\\n")`', 'print("a\\n")'),
    ('var a = ["x"]\nappend(a, "y")', "E0001", "`list.push(list, x)`", 'var a = ["x"]\nlist.push(a, "y")'),
    ('print(strip(" a "))', "E0001", "`text.trim(s)`", 'print(text.trim(" a "))'),
    ('print(range(3))', "E0001", "`0..n`", 'for (i in 0..3) { print(i) }'),
    ('print(getenv("HOME"))', "E0001", "`env.NAME`", 'print(env.HOME)'),
    ('print(HOME)', "E0001", "`env.HOME`", 'print(env.HOME)'),
    ('echo ${HOME}', "E0001", "`env.HOME`", 'echo ${env.HOME}'),
    # runtime errors that now explain themselves
    ('var n = 0\nprint(10 / n)', "E0016", "`d != 0 ? a / d : 0`", 'var n = 0\nprint(n != 0 ? 10 / n : 0)'),
    ('print(10 % 0)', "E0016", "if (d != 0) { ... }", 'print(10 % 3)'),
    ('var x = 1\nx()', "E0017", "leave out the `( )`", 'var x = 1\nprint(x)'),
    ('var x = null\nx()', "E0017", "never set", 'var x = 1\nprint(x)'),
    ('for (i in 3) { }', "E0019", "`0..n`", 'for (i in 0..3) { }'),
    ('for (c in "a,b") { }', "E0019", "`text.split(s", 'for (c in text.split("a,b", ",")) { }'),
    ('var x = null\nfor (i in x) { }', "E0019", "orelse", 'var x = null\nfor (i in x orelse []) { }'),
    ('print(len(5))', "E0018", "`len(str(n))`", 'print(len(str(5)))'),
    ('print(len(null))', "E0018", "orelse", 'print(len(null orelse ""))'),
    ('print(text.upper(5))', "E0018", "`str(x)`", 'print(text.upper(str(5)))'),
    ('print(text.replace("a", 1, "b"))', "E0018", "`str(x)`", 'print(text.replace("a", "1", "b"))'),
    ('var v = null\nprint(text.upper(v))', "E0018", "orelse", 'var v = null\nprint(text.upper(v orelse ""))'),
    ('exit abc', "E0023", "`exit 3`", 'exit 0'),
    ('import "./nosuch" as n', "E0021", "`/usr/share/dksh/lib`", 'var n = 1'),
    ('import "nosuch" as n', "E0021", "`nosuch/main.dksh`", 'var n = 1'),
    ('var t = file.read("nosuch.txt")', "E0020", "`ls .`", 'var t = ""'),
    ('file.write("report.txt", "x")\nvar t = file.read("reprot.txt")', "E0020", "`report.txt`", 'file.write("report.txt", "x")\nvar t = file.read("report.txt")'),
    ('var t = file.read("/nosuch/dir/a.txt")', "E0020", "`/nosuch/dir`", 'var t = ""'),
    ('file.write("/nosuch/dir/a.txt", "x")', "E0020", "`mkdir -p /nosuch/dir`", 'file.write("a.txt", "x")'),
    ('var t = file.read("/etc")', "E0020", "is a folder", 'var t = ""'),
    ('echo hi > /proc/nosuch/x', "E0020", "`mkdir -p /proc/nosuch`", 'echo hi > x.txt'),
    # text that is not in the format it was read as
    ('var x = json.parse("{a: 1}")', "E0022", "JSON keys are in double quotes", 'var x = json.parse("{\\"a\\": 1}")'),
    ('var x = json.parse("{\\"a\\": \'b\'}")', "E0022", "double quotes, never single", 'var x = json.parse("{\\"a\\": 1}")'),
    ('var x = json.parse("[1, 2")', "E0022", "closing `}`, `]` or", 'var x = json.parse("[1, 2]")'),
    ('var x = json.parse("[1 2]")', "E0022", "a comma separates items", 'var x = json.parse("[1, 2]")'),
    ('var x = "{bad" |> from("json")', "E0022", "line 1 of the text reads `{bad`", 'var x = "{\\"a\\": 1}" |> from("json")'),
    ('var x = yaml.parse("a: [1")', "E0022", "is not closed", 'var x = yaml.parse("a: [1]")'),
    ('var x = toml.parse("a = ")', "E0022", "a value follows `=`", 'var x = toml.parse("a = 1")'),
    ('var x = ziggy.parse("[1, bar]")', "E0022", "text is in double quotes", 'var x = ziggy.parse("[1, \\"bar\\"]")'),
    ('var x = xml.parse("<a><b></a>")', "E0022", "opposite order", 'var x = xml.parse("<a><b></b></a>")'),
    ('var x = "a,b\\n1" |> from("csv")', "E0022", "the same number of fields", 'var x = "a,b\\n1,2" |> from("csv")'),
    ('var x = "{\\"a\\": 1}\\n{bad" |> from("jsonl")', "E0022", "line 1 of the text reads `{bad`", 'var x = "{\\"a\\": 1}" |> from("jsonl")'),
]

# Mistakes that must not get a hint, and ordinary code that must stay quiet.
QUIET = [
    'echo user', 'var user = "a"\necho "user"', "var user = 1\necho 'user'",
    "echo '$1' '$@' '`x`'", 'echo "a `quoted` word"', 'var user = 1\necho user name',
    'echo a$', 'echo hi &> out.txt', 'cat <<< hi', 'var x = 1 << 2\nprint(x)',
    'switch (1) { 1 => {}, else => {} }', 'var s = $(echo a | cat && echo b)', 'echo "(a)"', 'echo a \\(b\\)', 'var ls = 1\nls /', 'var date = 1\ndate +%s > /dev/null',
    'var in = 1\nvar as = 2\nvar else = 3\nvar catch = 4\nvar test = 5\nvar pub = 6\nvar orelse = 7\nvar extends = 8\nvar finally = 9\nprint(in + as)',
]
NO_HINT = ['zzqqxx_nothing']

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
    # FreeBSD has /usr/bin/cd, type, read, alias and so on: there the line runs that program and there is nothing to hint.
    first = bad.split()[0]
    if code in ("E0109", "E0119") and (first in ("type", "read", "while", "alias") and shutil.which("read") or first == "time" and shutil.which("time")):
        print(f"skip {bad.splitlines()[0]}: this system has a program of that name")
        continue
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

# The exit status of a failed command is explained, and cd names a missing user.
for status, words in ((126, "not executable"), (127, "command not found"), (130, "Ctrl-C"), (137, "SIGKILL"), (139, "segmentation fault"), (143, "SIGTERM")):
    r = run(f"sh -c 'exit {status}'")
    if f"command failed with status {status} (" not in r.stderr or words not in r.stderr:
        fail(f"status {status} is explained as {words}", status, r)
r = run("sh -c 'exit 1'")
if "command failed with status 1:" not in r.stderr:
    fail("an ordinary status has no explanation", "1", r)
for cmd in ("grep -c NEEDED /dev/null", "diff /dev/null /etc/hosts", "test -d /nonexistent-x"):
    r = run(cmd)
    if "command failed with status 1:" not in r.stderr or "capture(cmd)" not in r.stderr:
        fail("a status 1 that is an answer points to capture", cmd, r)
r = run("grep -q root /etc/shadow-does-not-exist")
if "capture(cmd)" in r.stderr:
    fail("grep status 2 is a real error, no capture hint", "grep", r)
r = run("sh -c 'exit 1'")
if "capture(cmd)" in r.stderr:
    fail("an ordinary status 1 has no capture hint", "sh", r)
r = run("cd ~nosuchuser")
if "there is no user named `nosuchuser`" not in r.stderr:
    fail("cd ~nosuchuser names the missing user", "cd", r)
r = run("mkdir work\ncd wrk")
if "did you mean `work`" not in r.stderr:
    fail("cd suggests a folder of nearly the same name", "cd", r)
r = run("file.write(\"a.txt\", \"x\")\ncd a.txt")
if "a file; `cd` takes a folder" not in r.stderr:
    fail("cd says a file is not a folder", "cd", r)
for text, words in (('var x = null\nprint(x[0])', "check it, or give a fallback"), ('switch (3) { 1 => print(1) }', None), ('echo *.nomatch', "an empty list instead of an error"), ('env.X = 5', "`env.NAME = str(x)`"), ('echo ${NOPE}', None)):
    r = run(text)
    if r.returncode == 0 or (words and words not in r.stderr):
        fail("a tip is shown", text, r)
# error("...") with a message that looks like a type error keeps its text and gets no code
r = run('error("wanted a list, got int")')
if codes(r) or "help:" in r.stderr:
    fail("a script's own error message is left alone", "error", r)

# A script can read the code.
r = run('try { var a = [1]\nprint(a[5]) } catch (e) { print("${e.errorCode}\\n") }\ntry { error("x") } catch (e) { print("${e.errorCode}\\n") }')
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
