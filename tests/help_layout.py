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
    because the colors of the rest of the page depend on it;
  - every argument named in a usage line has its own row in `details`: the name at the start of an
    indented or plain line, followed by two spaces or more (`    path   the file to read`). A mention in
    a sentence does not count: the reader has to be able to find what each argument is.
Every entry is held to it, the ui.* and term.* ones too.
"""
import json
import os
import re
import subprocess
import sys
import tempfile

dksh = os.path.abspath(sys.argv[1])
home = tempfile.mkdtemp()
env = {"PATH": os.environ["PATH"], "HOME": home, "DKSH_SYSCONFDIR": home, "NO_COLOR": "1"}
PROSE_MAX = 450
LIST_MAX = 300
CODE_MAX = 100

out = subprocess.run([dksh, "-c", "help --json"], capture_output=True, text=True, env=env, cwd=home, timeout=30).stdout
entries = [json.loads(l) for l in out.splitlines() if l.startswith("{")]
failed = []
checked = 0


def bad(name, why):
    failed.append(f"{name}: {why}")


def arguments(usage):
    """The names between the parentheses of every call in a usage line."""
    names = []
    usage = re.sub(r"\{[^{}]*\}|\[[^\[\]]*\]|\"[^\"]*\"", "", usage)  # option maps, lists and text defaults
    while True:
        inner = re.search(r"[\w.]*\(([^()]*)\)", usage)  # the innermost call first
        if not inner:
            return names
        for part in inner.group(1).split(","):
            word = part.split("=")[0].strip().lstrip(".").rstrip(".?")
            if re.fullmatch(r"[A-Za-z_]\w*", word) and word not in names:
                names.append(word)
        usage = usage[:inner.start()] + usage[inner.end():]


def settings(usage):
    """The names of the {name: value} settings written in a usage line."""
    return [k for blob in re.findall(r"\{([^{}]*:[^{}]*)\}", usage) for k in re.findall(r"(\w+)\s*:", blob)]


def listed(name, details):
    row = r"^\s*(?:[\w.]+,\s*)*%s(?:,\s*[\w.]+)*(?:\s{2,}|,)" % re.escape(name)
    return re.search(row, details, re.M)


for e in entries:
    name = e["name"]
    checked += 1
    details = e.get("details") or ""
    # the indented usage forms inside the text are not a description of the arguments
    rows = "\n".join(l for l in details.split("\n") if not re.match(r"\s*[\w.]+\(.*\)\s*$", l))
    for word in arguments(e.get("usage") or ""):
        if not listed(word, rows):
            bad(name, f"the argument `{word}` of the usage line is not listed: add a row `{word}   what it is`")
    if e["kind"] in ("function", "method", "form", "stage") and "Returns" not in details.split("\n"):
        bad(name, "no `Returns` section: say what comes back")
    for word in settings(e.get("usage") or ""):
        if not listed(word, rows):
            bad(name, f"the setting `{word}` of the usage line is not listed: add a row `{word}   what it does`")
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
print(f"help layout: {checked} entries checked, {len(failed)} failed")
sys.exit(1 if failed else 0)
