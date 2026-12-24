#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Write the manual pages dksh-language(7) and dksh-scripting(7) from the guides.

    python3 tools/mkmanuals.py            rewrite docs/manpages/dksh-language.md and dksh-scripting.md
    python3 tools/mkmanuals.py --check    exit 1 if they differ from what the guides give (tests/manpages.py)

The guides (docs/language.md and docs/advanced-scripting.md) are the one source:
every example in them is run by tests/docs.py, so the manuals hold the same
tested text, and nothing has to be kept in step by hand. This script changes the
form only: the top headings become the sections of a manual page, code blocks
keep their fence and language, what a block printed follows it under "Output:",
and links to the other documents become the names
of the manual pages. The text a manual adds (NAME, DESCRIPTION, SEE ALSO) is in
PAGES below.
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

PAGES = [
    {
        "source": "docs/language.md",
        "target": "docs/manpages/dksh-language.md",
        "name": "dksh-language - the dksh scripting language",
        "description": """\
This is the complete reference for the dksh language: what a script may contain
and what it means. It covers source text, the two modes (commands and
expressions), values and types, variables and scope, strings, operators,
arrays and maps, control flow, functions, running commands, errors, signals
and cleanup, classes, modules, regular expressions, formatted output, every
function and library of the standard library, the shell around the language,
and the limits.

Every example was run, and what follows an example under "Output:" is what dksh
printed, or the example says in a comment what it prints.

Using the shell (prompt, editing keys, history, job control, the debugger,
editors) is in **dksh**(1) and **dksh-config**(5). Larger scripts and tasks
are in **dksh-scripting**(7). The exact syntax is in `docs/grammar.ebnf`.
Inside the shell, `help NAME` explains any function, builtin or topic named
here, `help categories` lists the groups of the help, and `help search WORD`
finds a word anywhere in it.

Changes that can break a script written for dksh 0.8 or earlier, in 0.9.0:
`dksh fmt` and the style use a tab for each level of indentation (`dksh fmt
--indent=4` writes spaces); `print` and `printErr` no longer end the line, so
write `print("text\\n")`; `write` is removed (`print` does what it did); older
changes are in the CHANGELOG.""",
        "see": "**dksh**(1), **dksh-scripting**(7), **dksh-config**(5), **dksh-terminal**(7),\n"
               "**dksh-descriptions**(5), `docs/language.md`, `docs/grammar.ebnf`.",
        "drop_h1": True,
    },
    {
        "source": "docs/advanced-scripting.md",
        "target": "docs/manpages/dksh-scripting.md",
        "name": "dksh-scripting - writing real programs in the dksh language",
        "synopsis": "    dksh script.dksh [args...]\n    #!/usr/bin/env dksh",
        "description": """\
This is the manual for scripts that have grown past a screen: they take
options, read files, call programs, clean up after themselves, and have to be
trusted to run at 3 a.m. It starts with the shape of a script, then answers the
common "how do I...?" questions one by one (input, files, text, data formats,
dates, arguments, functions, classes, cleanup, background jobs, the exit
status), and goes on to modules, how failure works, error classes, lazy data,
records from programs, running programs, signals, jobs, tests, debugging
(`-n`, `-x`, `--trace`, `--coverage`, `--profile`, the debugger, editor
debugging), speed and memory, portability from bash, and the patterns and
mistakes that come up most.

Every script here was run to make this page. What follows an example under
"Output:" is what dksh printed. The language itself is in **dksh-language**(7);
using the shell is in **dksh**(1). In the shell, `help NAME` explains a
function and `help search WORD` finds the task for a word.

Changes in 0.9.0 that can break a script: the style and `dksh fmt` use a tab for
each level of indentation; `print` and `printErr` no longer end the line, so
write `print("text\\n")`; `write` is removed (`print` does what it did). The
examples below use all three.""",
        "see": "**dksh**(1), **dksh-language**(7), **dksh-config**(5), **dksh-terminal**(7),\n"
               "**dksh-descriptions**(5), `docs/advanced-scripting.md`.",
        "drop_h1": True,
    },
]

# Where a link to another document points, as a manual page.
LINKS = {
    "language.md": "dksh-language(7)",
    "shell.md": "dksh(1)",
    "advanced-scripting.md": "dksh-scripting(7)",
    "ui-toolkit.md": "dksh-terminal(7)",
    "manpages/dksh-terminal.md": "dksh-terminal(7)",
    "manpages/dksh-descriptions.md": "dksh-descriptions(5)",
    "manpages/dksh-config.md": "dksh-config(5)",
    "manpages/dksh-modules.md": "dksh-modules(7)",
    "style.md": "docs/style.md",
}

FENCE = re.compile(r"^(\s*)```(.*)$")


def read(path):
    with open(os.path.join(ROOT, path), encoding="utf-8") as f:
        return f.read()


def link(m):
    text, target = m.group(1), m.group(2)
    if target.startswith("#"):
        return text
    if target.startswith(("http://", "https://")):
        return f"{text} <{target}>"
    page = LINKS.get(target.split("#", 1)[0])
    if page is None:
        return text
    name, _, section = page.partition("(")
    ref = f"**{name}**({section}" if section else f"`{page}`"
    bare = text.strip("`")
    if bare.endswith(".md") or bare in (target, target.split("#", 1)[0], name):
        return ref
    return f"{text} ({ref})"


LINK = re.compile(r"\[([^\]]+)\]\(([^)\s]+)\)")


def prose(line):
    return line


def links_pass(source):
    """Links, also those broken over two lines, outside the code blocks."""
    parts, inside, buf = [], False, []
    for line in source.split("\n"):
        if re.match(r"^\s*```", line):
            if not inside:
                parts.append(("text", "\n".join(buf)))
                buf = []
            buf.append(line)
            if inside:
                parts.append(("code", "\n".join(buf)))
                buf = []
            inside = not inside
            continue
        buf.append(line)
    parts.append(("code" if inside else "text", "\n".join(buf)))
    return "\n".join(LINK.sub(link, text) if kind == "text" else text for kind, text in parts)


def title(text):
    """Upper case, except what is in backticks (code keeps its case)."""
    return "".join(part if part.startswith("`") else part.upper() for part in re.split(r"(`[^`]*`)", text))


def convert(source, drop_h1):
    out = []
    lines = source.split("\n")
    i = 0
    seen_section = False
    in_toc = False
    last_run = None  # (info) of the dksh/sh block just written, for the output that follows
    while i < len(lines):
        line = lines[i]
        m = FENCE.match(line)
        if m:
            indent, info = m.group(1), m.group(2).strip()
            body = []
            i += 1
            while i < len(lines) and not re.match(r"^\s*```\s*$", lines[i]):
                body.append(lines[i][len(indent):] if lines[i].startswith(indent) else lines[i].lstrip())
                i += 1
            i += 1
            words = info.split()
            kind = words[0] if words else ""
            attrs = dict(w.split("=", 1) if "=" in w else (w, "") for w in words[1:])
            if not seen_section:
                continue
            if kind == "output":
                label = "Output:" if last_run in (None, "0") else f"Output (exit status {last_run}):"
                out += [indent + label, ""]
            elif "file" in attrs:
                out += [indent + f"File `{attrs['file']}`:", ""]
            elif kind == "sh" and "run" in words[1:]:
                out += [indent + "Run:", ""]
            # The fence keeps its language, so that a reader of the Markdown page can colour it.
            out.append(indent + "```" + kind)
            out += [(indent + b).rstrip() for b in body]
            out += [indent + "```", ""]
            last_run = attrs.get("status", "0") if (kind in ("dksh", "sh") and "run" in words[1:]) else None
            continue
        if line.startswith("# ") and drop_h1 and not seen_section:
            i += 1
            continue
        if line.startswith("## "):
            heading = line[3:].strip()
            if heading == "Contents":
                in_toc = True
                i += 1
                continue
            in_toc = False
            seen_section = True
            out += ["# " + title(prose(heading)), ""]
            i += 1
            continue
        if not seen_section:
            # The guide's own introduction and contents list: replaced by DESCRIPTION.
            # (language.md has no `## Contents`; its first `## ` ends it.)
            if line.startswith("## ") or (line.startswith("#") and not line.startswith("# ")):
                pass
            # A level-2 heading may be missing: the first heading of any level ends the preface.
            hm = re.match(r"^(#{2,}) ", line)
            if hm:
                seen_section = True
            else:
                i += 1
                continue
        if in_toc:
            if re.match(r"^\s*(\d+\.|-) \[", line) or not line.strip():
                i += 1
                continue
            in_toc = False
        hm = re.match(r"^(#{3,}) (.*)$", line)
        if hm:
            level = len(hm.group(1)) - 1
            out += ["#" * level + " " + prose(hm.group(2)), ""]
            i += 1
            continue
        if re.match(r"^---+\s*$", line):
            i += 1
            continue
        out.append(prose(line).rstrip())
        i += 1
    text = "\n".join(out)
    text = re.sub(r"\n{3,}", "\n\n", text).strip("\n")
    return text


def build(page):
    body = convert(links_pass(read(page["source"])), page["drop_h1"])
    head = ["<!-- Generated by tools/mkmanuals.py from %s: edit the guide, not this file. -->" % page["source"], "",
            "# NAME", "", page["name"], ""]
    if page.get("synopsis"):
        head += ["# SYNOPSIS", "", page["synopsis"], ""]
    head += ["# DESCRIPTION", "", page["description"], ""]
    return "\n".join(head) + "\n" + body + "\n\n# SEE ALSO\n\n" + page["see"] + "\n"


def main():
    check = "--check" in sys.argv
    stale = []
    for page in PAGES:
        text = build(page)
        path = os.path.join(ROOT, page["target"])
        old = open(path, encoding="utf-8").read() if os.path.exists(path) else ""
        if old != text:
            stale.append(page["target"])
            if not check:
                with open(path, "w", encoding="utf-8") as f:
                    f.write(text)
    if check and stale:
        print("stale: " + ", ".join(stale) + " (run python3 tools/mkmanuals.py)", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
