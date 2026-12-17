#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Rewrite the word lists of dksh_lexer.py from the compiler's own tables.

    python3 editors/pygments/gen.py          rewrite the blocks between the BEGIN/END markers
    python3 editors/pygments/gen.py --check  exit 1 if they are stale (tests/pygments.py and tests/toolsync.py do this)

The lists come from src/helpdata.zig (commands, functions, library groups and
their members, stages, fields, methods) and from `pub const keywords` in
src/parser.zig. The few words the grammar reads only where it expects them
(`else`, `in`, ...) and the choice of token types are kept by hand in the lexer
and checked by tests/pygments.py.
"""
import os
import re
import sys
import textwrap

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
LEXER = os.path.join(HERE, "dksh_lexer.py")


def read(path):
    with open(os.path.join(ROOT, path), encoding="utf-8") as f:
        return f.read()


H = {}
for n, k in re.findall(r'\.\{ \.name = "((?:[^"\\]|\\.)*)", \.kind = \.(\w+)', read("src/helpdata.zig")):
    H.setdefault(k, []).append(n)

keywords = re.findall(r'"(\w+)"', re.search(r"pub const keywords = \[_\]\[\]const u8\{(.*?)\};", read("src/parser.zig"), re.S).group(1))
commands = H.get("command", [])
functions = sorted({f for f in H.get("function", []) if "." not in f} | set(H.get("form", [])))
stages = H.get("stage", [])
groups = H.get("group", [])
members = {g: [] for g in groups}
for f in H.get("function", []):
    if "." in f and f.split(".")[0] in members:
        g, m = f.split(".", 1)
        members[g].append(m)
fields = [f.split(".", 1)[1] for f in H.get("field", [])]
methods = [f.split(".", 1)[1] for f in H.get("method", [])]


def words(name, items):
    body = textwrap.fill(", ".join(repr(i) for i in items), width=96, initial_indent="    ", subsequent_indent="    ")
    return "%s = [\n%s,\n]" % (name, body)


blocks = {
    "keywords": words("KEYWORDS", keywords),
    "commands": words("COMMANDS", commands),
    "functions": words("FUNCTIONS", functions),
    "stages": words("STAGES", stages),
    "fields": words("FIELDS", fields),
    "methods": words("METHODS", methods),
    "modules": "MODULES = {\n" + "".join(
        "    %r: [%s],\n" % (g, ", ".join(repr(m) for m in members[g])) for g in groups) + "}",
}

with open(LEXER, encoding="utf-8") as f:
    text = f.read()
new = text
for name, body in blocks.items():
    pat = re.compile(r"(^# BEGIN %s\n)(.*?)(^# END %s$)" % (name, name), re.S | re.M)
    m = pat.search(new)
    if m is None:
        sys.exit("dksh_lexer.py has no BEGIN/END %s block" % name)
    new = new[:m.start(2)] + body + "\n" + new[m.end(2):]
if "--check" in sys.argv:
    sys.exit(0 if new == text else 1)
with open(LEXER, "w", encoding="utf-8") as f:
    f.write(new)
