#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The text of every help entry is laid out to be read.

Usage: help_layout.py /path/to/dksh

Read from `help --json` (src/helpdata.zig). The rules:
  - a run of prose lines (lines that do not start with a space) is at most 450
    characters: longer text is broken into paragraphs with a blank line;
  - an indented line of `details` (a list, a table of options or keys) is one
    item of at most 300 characters; `help` wraps it under its text, so it is
    not broken by hand;
  - a usage line and an example line are at most 100 columns;
  - the backticks of a line are paired: a code span is never cut by a line end,
    because the colors of the rest of the page depend on it.
The ui.* and term.* entries are not held to this yet (their page is still
being written); EXEMPT lists the prefixes.
"""
import json
import os
import subprocess
import sys
import tempfile

dksh = os.path.abspath(sys.argv[1])
home = tempfile.mkdtemp()
env = {"PATH": os.environ["PATH"], "HOME": home, "DKSH_SYSCONFDIR": home, "NO_COLOR": "1"}
EXEMPT = ("ui.", "term.")
PROSE_MAX = 450
LIST_MAX = 300
CODE_MAX = 100

out = subprocess.run([dksh, "-c", "help --json"], capture_output=True, text=True, env=env, cwd=home, timeout=30).stdout
entries = [json.loads(l) for l in out.splitlines() if l.startswith("{")]
failed = []
checked = 0
skipped = 0


def bad(name, why):
    failed.append(f"{name}: {why}")


for e in entries:
    name = e["name"]
    if name.startswith(EXEMPT) or name in ("ui", "term"):
        skipped += 1
        continue
    checked += 1
    details = e.get("details") or ""
    for para in details.split("\n\n"):
        prose = [l for l in para.split("\n") if l and not l.startswith(" ")]
        n = sum(len(l) for l in prose)
        if n > PROSE_MAX:
            bad(name, f"a paragraph of {n} characters (break it, at most {PROSE_MAX}): {prose[0][:50]}...")
    for l in details.split("\n"):
        if l.startswith(" ") and len(l) > LIST_MAX:
            bad(name, f"a list item of {len(l)} characters (at most {LIST_MAX}): {l.strip()[:50]}...")
        if l.count("`") % 2:
            bad(name, f"unpaired backtick: {l[:60]}")
    for field in ("usage", "example"):
        for l in (e.get(field) or "").split("\n"):
            if len(l) > CODE_MAX:
                bad(name, f"a {field} line of {len(l)} columns (at most {CODE_MAX}): {l[:50]}...")
    if "\t" in details:
        bad(name, "a tab in details")

for f in failed:
    print("FAIL", f)
print(f"help layout: {checked} entries checked, {skipped} ui/term entries not yet, {len(failed)} failed")
sys.exit(1 if failed else 0)
