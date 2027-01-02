#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The function tables of the guides agree with `help`.

Usage: guide_tables.py [path/to/dksh]

The tables are written by hand (they group functions and say more than a help
summary), so they can drift. For every `name(args)` in the first cell of a row
of a "| Function |" table: `help name` exists, one of the forms of its usage
line takes that many arguments, and a default written in both places is the
same. The tables may name an argument more briefly (`p` for `path`).
"""
import json, os, re, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
dksh = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "zig-out/usr/bin/dksh"))
home = tempfile.mkdtemp()
env = {"HOME": home, "PATH": "/usr/bin:/bin", "XDG_CONFIG_HOME": home, "XDG_DATA_HOME": home}
out = subprocess.run([dksh, "-c", "help --json"], capture_output=True, text=True, env=env, cwd=home, timeout=30).stdout
usage = {e["name"]: e.get("usage", "") for e in map(json.loads, out.splitlines())}


def arguments(call):
    """The arguments of `name(a, b = 1, {c, d})`, split at the outer commas."""
    inner = call[call.index("(") + 1:call.rindex(")")]
    parts, depth, part = [], 0, ""
    for ch in inner:
        depth += ch in "([{"
        depth -= ch in ")]}"
        if ch == "," and depth == 0:
            parts.append(part.strip())
            part = ""
        else:
            part += ch
    return [p for p in parts + [part.strip()] if p]


def split_default(arg):
    name, eq, default = arg.partition("=")
    return name.strip().rstrip("?"), default.strip() if eq else None


failures, checked = [], 0
for guide in ("docs/language.md", "docs/advanced-scripting.md"):
    in_table = fenced = False
    for number, line in enumerate(open(os.path.join(ROOT, guide), encoding="utf-8"), 1):
        fenced ^= line.startswith("```")
        if fenced or not line.startswith("|"):
            in_table = False
            continue
        if re.match(r"\| *Function *\|", line):
            in_table = True
            continue
        if not in_table or set(line.strip()) <= set("|-: "):
            continue
        cell = re.split(r"(?<!\\)\|", line)[1]
        for call in re.findall(r"`([A-Za-z_][\w.]*\(.*?\))`", cell):
            name = call[:call.index("(")]
            if name[0].isupper():
                continue  # a method of a struct or class of the example's own
            checked += 1
            where = f"{guide}:{number}: `{call}`"
            if name not in usage:
                failures.append(f"{where}: help has no {name}")
                continue
            forms = [u.strip() for u in re.split(r"  or  | \\\| | \| ", usage[name]) if "(" in u]
            given = [split_default(a) for a in arguments(call)]
            wrong = None
            for form in forms:
                known = [split_default(a) for a in arguments(form)]
                names = [k[0] for k in known]
                open_ended = any(n.startswith("...") or n.endswith("...") for n in names)
                required = sum(1 for n, d in known if d is None and not n.startswith(("{", "...")) and not n.endswith("..."))
                wrong = None
                if not open_ended and not required <= len(given) <= len(known):
                    wrong = f"{len(given)} arguments"
                for (g, gd), (k, kd) in zip(given, known):
                    if gd is not None and kd is not None and gd != kd:
                        wrong = f"default of {g} is {gd} here and {kd} in help"
                if wrong is None:
                    break
            if wrong:
                failures.append(f"{where}: {wrong}, help has {usage[name]}")

for f in failures:
    print("FAIL " + f)
print(f"guide tables: {checked} calls, {len(failures)} failed")
sys.exit(1 if failures or not checked else 0)
