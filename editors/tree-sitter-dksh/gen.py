#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Write the word lists of queries/highlights.scm from the compiler's own lists.

    python3 gen.py          rewrite the lists
    python3 gen.py --check  exit 1 if they are stale (tests/toolsync.py does this)
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


def helpdata():
    out = {}
    for name, kind in re.findall(r'\.\{ \.name = "((?:[^"\\]|\\.)*)", \.kind = \.(\w+)', read(os.path.join(ROOT, "src/helpdata.zig"))):
        out.setdefault(kind, []).append(name)
    return out


def wrap(words, indent=4, width=96):
    lines, cur = [], ""
    for w in words:
        item = '"%s"' % w
        if len(cur) + len(item) + 1 > width - indent and cur:
            lines.append(cur)
            cur = item
        else:
            cur = (cur + " " + item) if cur else item
    lines.append(cur)
    return ("\n" + " " * indent).join(lines)


def sections():
    h = helpdata()
    functions = sorted({f for f in h.get("function", []) if "." not in f} | set(h.get("form", [])))
    # library members (`path.base`) are written `.base` after the group name: the member names
    members = sorted({f.split(".", 1)[1] for f in h.get("function", []) if "." in f})
    commands = sorted(h.get("command", []))
    groups = sorted(h.get("group", []))
    return {"functions": functions, "commands": commands, "groups": groups, "members": members}


def render(text):
    s = sections()
    spec = {
        "functions": ("(call_expression function: (identifier) @function.builtin\n  (#any-of? @function.builtin\n    %s))", s["functions"]),
        "commands": ("(command_name (identifier) @function.builtin\n  (#any-of? @function.builtin\n    %s))", s["commands"]),
        "groups": ("(member_expression object: (identifier) @module.builtin\n  (#any-of? @module.builtin\n    %s))", s["groups"]),
    }
    for name, (fmt, words) in spec.items():
        body = fmt % wrap(words)
        text = re.sub(r"(; BEGIN %s\n).*?(; END %s\n)" % (name, name), lambda m: m.group(1) + body + "\n" + m.group(2), text, flags=re.S)
    return text


if __name__ == "__main__":
    path = os.path.join(HERE, "queries/highlights.scm")
    old = read(path)
    new = render(old)
    if "--check" in sys.argv:
        sys.exit(0 if old == new else 1)
    with open(path, "w", encoding="utf-8") as f:
        f.write(new)
