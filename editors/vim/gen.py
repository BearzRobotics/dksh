#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Rewrite the function, library and field lists of syntax/dksh.vim from src/helpdata.zig.

    python3 editors/vim/gen.py          rewrite the three blocks between the BEGIN/END markers
    python3 editors/vim/gen.py --check  exit 1 if they are stale

The other lists (keywords, commands, stages) are kept by hand and checked by tests/vim.py.
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
SYN = os.path.join(HERE, "syntax", "dksh.vim")

H = {}
with open(os.path.join(ROOT, "src/helpdata.zig"), encoding="utf-8") as f:
    for n, k in re.findall(r'\.\{ \.name = "((?:[^"\\]|\\.)*)", \.kind = \.(\w+)', f.read()):
        H.setdefault(k, []).append(n)


def wrap(items, first, rest, width=78):
    lines, cur = [], first
    for i in items:
        w = "'%s', " % i
        if len(cur) + len(w) > width and cur.strip() not in ("", "\\"):
            lines.append(cur.rstrip())
            cur = rest
        cur += w
    lines.append(cur.rstrip().rstrip(","))
    return "\n".join(lines)


functions = sorted({f for f in H.get("function", []) if "." not in f} | set(H.get("form", [])))
groups = H.get("group", [])
members = {}
for f in H.get("function", []):
    if "." in f and f.split(".")[0] in groups:
        g, m = f.split(".", 1)
        members.setdefault(g, []).append(m)
fields = [f.split(".", 1)[1] for f in H.get("field", [])]

blocks = {
    "functions": "let s:functions = [" + wrap(functions, "", "      \\ ").lstrip() + "]",
    "modules": "let s:modules = {\n" + "".join(
        "      \\ '%s': [%s],\n" % (g, ", ".join("'%s'" % m for m in members.get(g, []))) for g in groups) + "      \\ }",
    "fields": "let s:fields = [" + wrap(fields, "", "      \\ ").lstrip() + "]",
}

with open(SYN, encoding="utf-8") as f:
    text = f.read()
new = text
for name, body in blocks.items():
    pat = re.compile(r'(^" BEGIN %s\n)(.*?)(^" END %s$)' % (name, name), re.S | re.M)
    m = pat.search(new)
    old = m.group(2)
    # keep any line of the old block that is not part of the list (comments)
    new = new[:m.start(2)] + body + "\n" + new[m.end(2):]
if "--check" in sys.argv:
    sys.exit(0 if new == text else 1)
with open(SYN, "w", encoding="utf-8") as f:
    f.write(new)
