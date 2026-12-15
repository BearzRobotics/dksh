#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The TextMate grammar and the package of the VS Code extension.

Usage: vscode_grammar.py

Always runs: the grammar and package.json are valid JSON, every `include`
names something that exists, and the package declares what the extension reads.
Runs when node and vscode-textmate are installed (`npm install` in
editors/vscode, or VSCODE_TEXTMATE_DIR names a node_modules directory): tokenizes
sample lines with tests/vscode_grammar.js and checks the scopes. Without them
that part is skipped and says why.
"""
import json
import os
import re
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
VS = os.path.join(ROOT, "editors", "vscode")
failed = 0


def check(name, ok, detail=""):
    global failed
    print(("ok   " if ok else "FAIL ") + name)
    if not ok:
        failed += 1
        if detail:
            print("     " + str(detail)[:600])


grammar = json.load(open(os.path.join(VS, "syntaxes", "dksh.tmLanguage.json"), encoding="utf-8"))
pkg = json.load(open(os.path.join(VS, "package.json"), encoding="utf-8"))
ext = open(os.path.join(VS, "extension.js"), encoding="utf-8").read()

# ---- always: structure
repo = grammar["repository"]
bad = []


def walk(node):
    if isinstance(node, dict):
        inc = node.get("include")
        if inc and inc.startswith("#") and inc[1:] not in repo:
            bad.append(inc)
        for k in ("match", "begin", "end"):
            if k in node:
                try:
                    re.compile(node[k].replace("(?<=^|", "(?:^|").replace("\\A", "^"))
                except re.error as e:
                    # Oniguruma differences (variable lookbehind) are fine; only gross breakage matters
                    if "look-behind" not in str(e):
                        bad.append("regex %r: %s" % (node[k], e))
        for v in node.values():
            walk(v)
    elif isinstance(node, list):
        for v in node:
            walk(v)


walk(grammar)
check("the grammar's includes and regexes are sound", not bad, bad)
used = set(re.findall(r'"#(\w+)"', json.dumps(grammar)))
dead = [k for k in repo if k not in used]
check("every repository entry of the grammar is used", not dead, dead)

props = pkg["contributes"]["configuration"]["properties"]
check("dksh.trace.server is declared (vscode-languageclient reads <id>.trace.server)",
      props.get("dksh.trace.server", {}).get("enum") == ["off", "messages", "verbose"])
check("the unused dksh.server.trace is gone", "dksh.server.trace" not in props)
for key in props:
    check("setting " + key + " is read by extension.js or the language client",
          key == "dksh.trace.server" or key.split(".", 1)[1] in ext or key.replace("dksh.", "") in ext)
check("no dynamic debug configuration event without a provider",
      "onDebugDynamicConfigurations:dksh" not in pkg["activationEvents"] or "provideDebugConfigurations" in ext)
check("categories include Debuggers and Snippets", {"Debuggers", "Snippets"} <= set(pkg["categories"]))
check("the extension version is a plain x.y.z (vsce rejects pre-release strings)",
      re.fullmatch(r"\d+\.\d+\.\d+", pkg["version"]) is not None)
check("package-lock.json is committed", os.path.exists(os.path.join(VS, "package-lock.json")))
check(".vscodeignore exists", os.path.exists(os.path.join(VS, ".vscodeignore")))
check("F5 with no launch.json sets cwd to the file's folder", "path.dirname(editor.document.uri.fsPath)" in ext.replace("require(\"path\")", "path"))

# ---- with node: scopes
# (source line, [(token text, a scope the token must have)])
CASES = [
    ('var s = "${map(l, fn(x) { return x * 2 })}\\n"',
     [("map", "support.function.builtin"), ("}", "string.quoted.double"), ("\\n", "constant.character.escape")]),
    ('var s = "${ {a: 1}.a } after"', [("after", "string.quoted.double")]),
    ('var s = "x ${f(1)} y $(echo (a) b) z"', [("z", "string.quoted.double"), ("b", "meta.substitution")]),
    ('fn add(a: int, b = 2) {', [("add", "entity.name.function.dksh"), ("int", "storage.type")]),
    ('pub fn run() {', [("pub", "storage.modifier"), ("run", "entity.name.function.dksh")]),
    ('fn init(a) {', [("init", "entity.name.function.constructor")]),
    ('class Dog extends Base {', [("Dog", "entity.name.type.class"), ("Base", "entity.other.inherited-class")]),
    ('struct P {', [("P", "entity.name.type.struct")]),
    ('enum E {', [("E", "entity.name.type.enum")]),
    ('\tx: float = 1.5', [("float", "storage.type")]),
    ('self.name = name', [("self", "variable.language.self")]),
    ('super.init(x)', [("super", "variable.language.self"), ("init", "entity.name.function.method")]),
    ('x.foo(1).bar(2)', [("foo", "entity.name.function.method"), ("bar", "entity.name.function.method")]),
    ('cmd 2>&1', [("2>&1", "keyword.operator.redirect")]),
    ('cmd 2> err.txt', [("2>", "keyword.operator.redirect")]),
    ('cmd 2>> err.txt', [("2>>", "keyword.operator.redirect")]),
    ('cmd &> all.txt', [("&>", "keyword.operator.redirect")]),
    ('cat <<< "hello"', [("<<<", "keyword.operator.redirect")]),
    ('var n = 2 + 3', [("2", "constant.numeric")]),
    ('items |> where(.age > 3) |> map(f)', [("where", "support.function.stage"), (".age", "variable.other.property"), ("map", "support.function.stage")]),
    ('try { f() } catch (e: Error) {', [("catch", "keyword.control"), ("e", "variable.parameter"), ("Error", "entity.name.type")]),
    ('x = y orelse z', [("orelse", "keyword.control")]),
    ('test "adds" {', [("test", "keyword.declaration")]),
    ('subshell { yield 1 }', [("subshell", "keyword.declaration"), ("yield", "keyword.control")]),
    ('echo "a#b" # c', [("# c", "comment.line")]),
]


def node_part():
    node = shutil.which("node")
    if not node:
        print("skip the scope tests: node is not installed")
        return
    lines = [c[0] for c in CASES]
    p = subprocess.run([node, os.path.join(ROOT, "tests", "vscode_grammar.js")], input=json.dumps(lines),
                       capture_output=True, text=True)
    if p.returncode == 3:
        print("skip the scope tests: vscode-textmate is not installed (run npm install in editors/vscode, or set VSCODE_TEXTMATE_DIR)")
        return
    if p.returncode != 0:
        check("the tokenizer runs", False, p.stderr)
        return
    res = json.loads(p.stdout)
    for (src, wants), toks in zip(CASES, res["lines"]):
        for text, scope in wants:
            hit = [t for t in toks if t[0].strip() == text]
            check("%s: %r is %s" % (src, text, scope), any(scope in t[1] for t in hit), toks)
    check("no sample leaves a rule open", res["depth"] == 1, res["depth"])


node_part()
print("%d failed" % failed if failed else "all passed")
sys.exit(1 if failed else 0)
