#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Writes the help entries of src/helpdata.zig, and the manual page dksh-reference(7), from docs/source/*.md.

    python3 tools/mkhelp.py            rewrite both
    python3 tools/mkhelp.py --check    exit 1 if one differs from the sources

After it, `dksh tools/mkroff.dksh` writes the roff form of the manual page.

A source file is one category of the topic list:

    # Category name

    ## name
    - kind: function
    - usage: name(a, b = 1)
    - summary: One line.
    - aliases: other, another

    The description, printed as written. `### Arguments`, `### Settings` and
    `### Returns` head their rows, which are indented four spaces.

    ### Example
    ```dksh
    print("hi\\n")
    ```
    ```output
    hi
    ```

    ### Example: what this one shows
    ...

`usage` and `aliases` may be left out. An example without an `output` block is
one whose output varies. `{{environment}}` stands for the list of environment
variables in src/envvars.zig. The fences `dksh newline` and `output no-newline` say
that the text ends, or does not end, with a line break.
"""
import os
import re
import sys
import textwrap

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SOURCE = os.path.join(ROOT, "docs/source")
TARGET = os.path.join(ROOT, "src/helpdata.zig")
REFERENCE = os.path.join(ROOT, "docs/manpages/dksh-reference.md")
BEGIN = "pub const entries = [_]Entry{\n"
END = "\n};\n"

# The order the entries are written in. `help` shows both entries of a name that
# has two (`help table`, `help hash`, `help debug`) in this order, so it is fixed.
FILES = [
    "getting-started", "language", "shell-builtins", "input-and-output",
    "text-and-strings", "lists-and-records", "files-and-paths", "data-formats",
    "pipelines-and-stages", "time-and-dates", "terminal-and-ui",
    "system-and-processes", "modules-and-tools", "errors-and-debugging",
]
KINDS = ("command", "function", "form", "group", "method", "field", "topic", "stage")
HEADINGS = {
    "### Arguments": "Arguments",
    "### Settings": "Settings, written {name: value}; all optional",
    "### Returns": "Returns",
}


# Text the shell takes from the code, so that it is not written twice.
SPLICES = {"{{environment}}": "envvars.text"}


class Bad(Exception):
    pass


def fenced(lines, i, language, path):
    """The text of the fence opening at lines[i] and the line after it."""
    info = lines[i][3:]
    if info.split(" ")[0] != language:
        raise Bad(f"{path}:{i + 1}: expected a ```{language} block")
    end = i + 1
    while end < len(lines) and lines[end] != "```":
        end += 1
    if end == len(lines):
        raise Bad(f"{path}:{i + 1}: the block is not closed")
    body = lines[i + 1:end]
    if language == "dksh":
        text = "\n".join(body) + ("\n" if info == "dksh newline" else "")
    else:
        text = "".join(l + "\n" for l in body)
        if info == "output no-newline":
            text = text[:-1]
    return text, end + 1


def read(path):
    with open(path, encoding="utf-8", newline="") as f:
        lines = f.read().split("\n")
    if not lines[0].startswith("# "):
        raise Bad(f"{path}:1: the first line is `# Category name`")
    category, entries, i = lines[0][2:], [], 1
    while i < len(lines):
        if lines[i] == "":
            i += 1
            continue
        if not lines[i].startswith("## "):
            raise Bad(f"{path}:{i + 1}: expected `## name`")
        e = {"name": lines[i][3:], "category": category, "examples": []}
        i += 1
        while i < len(lines) and lines[i].startswith("- "):
            key, _, value = lines[i][2:].partition(": ")
            if key not in ("kind", "usage", "summary", "aliases") or key in e:
                raise Bad(f"{path}:{i + 1}: unknown or repeated `{key}`")
            e[key] = value
            i += 1
        if e.get("kind") not in KINDS or "summary" not in e:
            raise Bad(f"{path}: {e['name']}: needs a summary and a kind, one of {', '.join(KINDS)}")
        details = []
        while i < len(lines) and not lines[i].startswith(("## ", "### Example")):
            details.append(HEADINGS.get(lines[i], lines[i]))
            i += 1
        # one blank line on each side separates the description from the rest
        if details and details[0] == "":
            details.pop(0)
        if details and details[-1] == "":
            details.pop()
        e["details"] = "\n".join(details)
        while i < len(lines) and lines[i].startswith("### Example"):
            title = lines[i][len("### Example"):].removeprefix(": ")
            example, i = fenced(lines, i + 1, "dksh", path)
            output = None
            if i < len(lines) and lines[i].startswith("```"):
                output, i = fenced(lines, i, "output", path)
            if bool(title) != bool(e["examples"]):
                raise Bad(f"{path}: {e['name']}: the first example has no title, each later one has")
            e["examples"].append((title, example, output))
            while i < len(lines) and lines[i] == "":
                i += 1
        entries.append(e)
    return entries


def string(s):
    """A Zig string literal."""
    out = []
    for c in s:
        if c in '\\"':
            out.append("\\" + c)
        elif c == "\n":
            out.append("\\n")
        elif c == "\t":
            out.append("\\t")
        elif c.isprintable():
            out.append(c)
        else:
            out.append("\\u{%x}" % ord(c))
    return '"' + "".join(out) + '"'


def example_fields(example, output):
    text = f".example = {string(example)}"
    if output is not None:
        text += f", .output = {string(output)}"
    return text


def zig(e):
    fields = [f".name = {string(e['name'])}", f".kind = .{e['kind']}", f".category = {string(e['category'])}"]
    for key in ("usage", "summary"):
        if key in e:
            fields.append(f".{key} = {string(e[key])}")
    if e["details"]:
        details = string(e["details"])
        for mark, code in SPLICES.items():
            details = details.replace(mark, f'" ++ {code} ++ "')
        fields.append(f".details = {details}")
    if e["examples"]:
        _, example, output = e["examples"][0]
        fields.append(example_fields(example, output))
    if len(e["examples"]) > 1:
        more = [f".{{ .title = {string(t)}, {example_fields(x, o)} }}" for t, x, o in e["examples"][1:]]
        fields.append(".more = &.{ " + ", ".join(more) + " }")
    if "aliases" in e:
        fields.append(".aliases = &.{ " + ", ".join(string(a) for a in e["aliases"].split(", ")) + " }")
    return "    .{ " + ", ".join(fields) + " },"


def load():
    names = sorted(f[:-3] for f in os.listdir(SOURCE) if f.endswith(".md"))
    if names != sorted(FILES):
        raise Bad(f"docs/source holds {', '.join(names)}; tools/mkhelp.py lists {', '.join(sorted(FILES))}")
    return [e for name in FILES for e in read(os.path.join(SOURCE, name + ".md"))]


def wrap_row(line, width=76):
    """An indented line of a description, wrapped under its second column."""
    if len(line) <= width:
        return [line]
    indent = len(line) - len(line.lstrip())
    column = re.match(r" *\S.*?\S {2,}(?=\S)", line)
    hang = len(column.group(0)) if column and len(column.group(0)) < 40 else indent
    return textwrap.wrap(line[indent:], width, initial_indent=" " * indent, subsequent_indent=" " * hang,
                         break_long_words=False, break_on_hyphens=False)


def prose(line):
    """A line of text as Markdown: a word with an asterisk is code, not the start of italics."""
    parts = line.split("`")
    for i in range(0, len(parts), 2):
        parts[i] = re.sub(r"[^\s()]*\*[^\s()]*", lambda m: m.group(0) if m.group(0) == "*" else f"`{m.group(0)}`", parts[i])
    return "`".join(parts)


def description(details):
    out, block = [], []

    def close():
        if block:
            out.extend([""] + block + [""])
            block.clear()

    for line in details.replace("{{environment}}", "The variables are listed under ENVIRONMENT in **dksh**(1).").split("\n"):
        if line.startswith(" "):
            block.extend(wrap_row(line if line.startswith("    ") else "    " + line.lstrip()))
        elif line == "":
            if block:
                block.append("")
        else:
            while block and block[-1] == "":
                block.pop()
            close()
            if line in HEADINGS.values():
                out.extend(["", "### " + line.split(",")[0]])
            elif not line.startswith("More: man "):
                out.extend(["", prose(line)])
    while block and block[-1] == "":
        block.pop()
    close()
    return out


def reference(entries, order):
    names = [e["name"] for e in entries]
    out = ["<!-- Generated by tools/mkhelp.py from docs/source: edit those files, not this one. -->", "",
           "# NAME", "", "dksh-reference - every builtin, function and topic of dksh", "",
           "# DESCRIPTION", "",
           "What `help NAME` shows, for every name, in the order of the topic list. The language is explained in",
           "**dksh-language**(7); error codes are explained by `dksh --explain CODE`."]
    for category in order:
        out += ["", "# " + category.upper()]
        for e in entries:
            if e["category"] != category:
                continue
            kind = f" ({e['kind']})" if names.count(e["name"]) > 1 else ""
            out += ["", "## " + e["name"] + kind, "", prose(e["summary"])]
            if e.get("usage"):
                out += [""] + ["    " + l for l in e["usage"].split("\n")]
            out += description(e["details"])
            for title, example, output in e["examples"]:
                out += ["", "Example" + (f": {title}" if title else "") + ":", "", "```dksh"] + example.rstrip("\n").split("\n") + ["```"]
                if output:
                    out += ["", "Output:", "", "```"] + output.rstrip("\n").split("\n") + ["```"]
    out += ["", "# SEE ALSO", "", "**dksh**(1), **dksh-language**(7), **dksh-scripting**(7), **dksh-modules**(7)"]
    return re.sub(r"\n{3,}", "\n\n", "\n".join(out)) + "\n"


def main():
    with open(TARGET, encoding="utf-8") as f:
        old = f.read()
    start = old.index(BEGIN) + len(BEGIN)
    end = old.index(END, start)
    try:
        entries = load()
        new = old[:start] + "\n".join(zig(e) for e in entries) + old[end:]
    except Bad as problem:
        print(problem, file=sys.stderr)
        return 1
    order = re.findall(r'^    \.\{ \.name = "([^"]+)", \.summary', old, re.M)
    written = {TARGET: new, REFERENCE: reference(entries, order)}
    stale = []
    for path, text in written.items():
        current = open(path, encoding="utf-8").read() if os.path.exists(path) else None
        if text != current:
            stale.append(os.path.relpath(path, ROOT))
            if "--check" not in sys.argv[1:]:
                with open(path, "w", encoding="utf-8") as f:
                    f.write(text)
    if "--check" in sys.argv[1:] and stale:
        print(f"stale: {', '.join(stale)} (run python3 tools/mkhelp.py)", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
