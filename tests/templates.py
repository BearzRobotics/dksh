#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The templates of the VS Code extension must work.

Usage: templates.py /path/to/dksh

editors/vscode/snippets/*.json holds the snippets, and `dksh: New File From
Template...` offers them as new files. Each is expanded the way the editor does
(a placeholder becomes its default text), then checked and run, so that a
template that stops being valid dksh fails here and not in front of a user.
"""
import json
import os
import re
import subprocess
import sys
import tempfile

dksh = os.path.abspath(sys.argv[1])
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
snip = os.path.join(root, "editors", "vscode", "snippets")
failed = 0


def check(name, ok, detail=""):
    global failed
    print(("ok   " if ok else "FAIL ") + name)
    if not ok:
        failed += 1
        if detail:
            print("     " + detail.strip().replace("\n", "\n     ")[:600])


def expand(snippet):
    text = "\n".join(snippet["body"])
    text = re.sub(r"\$\{\d+:([^}]*)\}", r"\1", text)
    text = re.sub(r"\$\d", "", text)
    text = re.sub(r"\\\$", "$", text)
    return text + "\n"


def run(args, **kw):
    return subprocess.run([dksh] + args, capture_output=True, text=True, timeout=30, **kw)


dk = json.load(open(os.path.join(snip, "dksh.json")))
js = json.load(open(os.path.join(snip, "json.json")))

# The extension must offer every snippet, and each name it uses must exist.
ext = open(os.path.join(root, "editors", "vscode", "extension.js")).read()
for m in re.finditer(r'file: "(\w+)\.json", name: "([^"]+)"', ext):
    table = {"dksh": dk, "json": js}[m.group(1)]
    check("the command offers an existing snippet: " + m.group(2), m.group(2) in table)
offered = set(re.findall(r'name: "([^"]+)"', ext))
for name in list(dk) + list(js):
    check("the command offers " + name, name in offered)

pkg = json.load(open(os.path.join(root, "editors", "vscode", "package.json")))
for s in pkg["contributes"]["snippets"]:
    check("snippet file exists: " + s["path"], os.path.exists(os.path.join(root, "editors", "vscode", s["path"])))
for lang in pkg["contributes"]["languages"]:
    for side in lang.get("icon", {}).values():
        check("icon exists: " + side, os.path.exists(os.path.join(root, "editors", "vscode", side)))

with tempfile.TemporaryDirectory() as tmp:
    for name, snippet in dk.items():
        path = os.path.join(tmp, name.replace(" ", "_") + ".dksh")
        open(path, "w").write(expand(snippet))
        r = run(["-n", path])
        check(name + ": dksh -n", r.returncode == 0 and r.stderr == "", r.stderr)

    def script(name):
        return os.path.join(tmp, name.replace(" ", "_") + ".dksh")

    r = run([script("Script")])
    check("Script runs", r.returncode == 0, r.stderr)

    r = run([script("Command-line program"), "--help"])
    check("Command-line program: --help", r.returncode == 0 and "Usage" in r.stdout, r.stdout + r.stderr)
    r = run([script("Command-line program"), "--shout", "ann"])
    check("Command-line program: runs with an argument", r.returncode == 0, r.stderr)
    r = run([script("Command-line program")])
    check("Command-line program: no argument is a usage error", r.returncode == 2, r.stderr)

    r = run([script("Text filter")], input="a\nb\n")
    check("Text filter: standard input", r.returncode == 0 and r.stdout == "a\nb\n", r.stdout + r.stderr)
    data = os.path.join(tmp, "in.txt")
    open(data, "w").write("x\ny\n")
    r = run([script("Text filter"), data])
    check("Text filter: a file", r.returncode == 0 and r.stdout == "x\ny\n", r.stdout + r.stderr)

    r = run([script("Data tool")], input='[{"name": "a", "size": 1}, {"name": "b", "size": 2}]')
    check("Data tool: a JSON list", r.returncode == 0 and r.stdout == "a\t1\nb\t2\n", r.stdout + r.stderr)

    r = run([script("Struct")])
    check("Struct runs and copies", r.returncode == 0 and "Point {x: 1, y: 2} Point {x: 11, y: 12}" in r.stdout, r.stdout + r.stderr)
    r = run([script("Command with flags")])
    check("Command with flags runs", r.returncode == 0 and "deploy example.org:2222" in r.stdout, r.stdout + r.stderr)
    hdr = os.path.join(tmp, "h.bin")
    open(hdr, "wb").write(b"IWAD\x02\x09\x00\x00")
    r = run([script("Binary file header"), hdr])
    check("Binary file header reads a file", r.returncode == 0 and r.stdout == "IWAD 2306\n", r.stdout + r.stderr)
    if sys.platform == "linux" and os.path.exists(os.path.join(root, "zig-out", "usr", "bin", "dksh-ffi")):  # the template loads libm.so.6
        r = subprocess.run([dksh, script("C library")], capture_output=True, text=True, timeout=30,
                           env=dict(os.environ, DKSH_FFI=os.path.join(root, "zig-out", "usr", "bin", "dksh-ffi")))
        check("C library calls pow", r.returncode == 0 and r.stdout == "1024.0\n", r.stdout + r.stderr)

    r = run([script("Class")])
    check("Class runs", r.returncode == 0 and "Thing example" in r.stdout, r.stdout + r.stderr)

    # The module is imported by its own name, from the file it is saved as.
    lib = os.path.join(tmp, "mod")
    os.makedirs(lib)
    open(os.path.join(lib, "lib.dksh"), "w").write(expand(dk["Module"]))
    open(os.path.join(lib, "main.dksh"), "w").write('import "./lib" as lib\nprint("${lib.greet("x")} ${lib.version}\\n")\n')
    r = run([os.path.join(lib, "main.dksh")])
    check("Module: import and call", r.returncode == 0 and r.stdout == "hello x 1.0\n", r.stdout + r.stderr)

    r = run([script("Full-screen app")], stdin=subprocess.DEVNULL)
    check("Full-screen app: says it needs a terminal", r.returncode == 1 and "needs a terminal" in r.stderr, r.stdout + r.stderr)

    # The description: valid JSON that makes `|>` give records for a real program.
    text = expand(js["dksh output description"])
    doc = json.loads(text)
    check("Description: version 1 and a command", doc.get("version") == 1 and doc.get("command") == "tool")
    xdg = os.path.join(tmp, "share")
    os.makedirs(os.path.join(xdg, "structured"))
    open(os.path.join(xdg, "structured", "tool.json"), "w").write(text)
    bindir = os.path.join(tmp, "bin")
    os.makedirs(bindir)
    prog = os.path.join(bindir, "tool")
    open(prog, "w").write('#!/bin/sh\ncase "$1" in\n--help) echo "usage: tool [--json]" ;;\n--json) echo \'{"name":"a","size":10}\' ;;\nesac\n')
    os.chmod(prog, 0o755)
    env = dict(os.environ, PATH=bindir + ":" + os.environ["PATH"], XDG_DATA_HOME=xdg)
    r = run(["-c", "tool |> map(fn(r) { return r.name })"], env=env)
    check("Description: |> gives records", r.returncode == 0 and "a" in r.stdout, r.stdout + r.stderr)

print("templates: %d failed" % failed)
sys.exit(1 if failed else 0)
