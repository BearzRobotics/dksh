#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The manual pages say what the shell does.

Usage: manpages.py /path/to/dksh

What each page must hold, checked against the sources:
  dksh(1), Markdown (docs/manpages/dksh.md) and the roff made from it (docs/man/dksh.1,
  by tools/mkroff.dksh, which `zig build manpages-check` runs):
    every builtin command, every environment variable (src/envvars.zig, the one
    list), every option of `dksh --help`, the `dksh fmt` command, `--explain`
    and the highest error code;
  dksh-config(5): every DKSH_ variable, the prompt variables and the XDG ones;
  dksh-language(7): every keyword and every string escape; and with dksh-scripting(7)
    generated from the guides by tools/mkmanuals.py, which tests/docs.py runs examples of;
  dksh-terminal(7): the terminal levels and the toolkit's pointer;
and the roff and Markdown copies agree on the list of builtins;
src/helpdata.zig's entries are what tools/mkhelp.py makes from docs/source.
Also: no page mentions a name the language dropped, and the roff page has no
warnings from groff or mandoc where one of them is installed.
"""
import glob
import os
import platform
import re
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
dksh = os.path.abspath(sys.argv[1])
failures = []


def check(name, ok, detail=None):
    if not ok:
        failures.append(name)
        print("FAIL", name, "" if detail is None else str(detail)[:400])


def read(path):
    with open(os.path.join(ROOT, path), encoding="utf-8") as f:
        return f.read()


def roff(t):
    t = re.sub(r"\\f[BIRP]", "", t)
    t = t.replace("\\-", "-").replace("\\e", "\\").replace("\\.", ".").replace("\\&", "")
    return t


def has(text, name):
    return re.search(r"(?<![\w.$-])" + re.escape(name) + r"(?![\w])", text) is not None


roff_page = roff(read("docs/man/dksh.1"))
pages = {
    "dksh(1) roff": roff_page,
    "dksh(1) markdown": read("docs/manpages/dksh.md"),
}
config = read("docs/manpages/dksh-config.md")
language = read("docs/manpages/dksh-language.md")
terminal = read("docs/manpages/dksh-terminal.md")
scripting = read("docs/manpages/dksh-scripting.md")

# ------------------------------------------------------------ what the sources hold
helpdata = read("src/helpdata.zig")
builtins = [n for n, k in re.findall(r'\.\{ \.name = "((?:[^"\\]|\\.)*)", \.kind = \.(\w+)', helpdata) if k == "command"]
env_list = re.findall(r'\.name = "([A-Z][A-Z0-9_]*)", \.use = \.(\w+), \.summary = "((?:[^"\\]|\\.)*)"', read("src/envvars.zig"))
env_names = [n for n, _, _ in env_list]
testing_only = {n for n, _, summary in env_list if summary.startswith("testing only")}
codes = sorted(set(re.findall(r"E\d{4}", read("src/hints.zig"))))
last_code = codes[-1] if codes else "E0001"
help_text = subprocess.run([dksh, "--help"], capture_output=True, text=True).stdout
options = sorted(set(re.findall(r"(?<![\w-])(--[a-z][a-z-]*)", help_text)))
keywords = re.findall(r'"(\w+)"', re.search(r"pub const keywords = \[_\]\[\]const u8\{(.*?)\};", read("src/parser.zig"), re.S).group(1))

check("the sources were read", len(builtins) > 15 and len(env_names) > 20 and len(options) > 8 and len(keywords) > 10 and len(codes) > 20,
      (len(builtins), len(env_names), len(options), len(keywords), len(codes)))

# every DKSH_ variable the sources use is in the list
used = set()
for d in ("src",):
    for f in os.listdir(os.path.join(ROOT, d)):
        if f.endswith((".zig", ".dksh")) and f not in ("helpdata.zig", "tasks.zig", "hints.zig", "envvars.zig"):
            used |= set(re.findall(r'"(DKSH_[A-Z0-9_]+)[="]', read(os.path.join(d, f))))
check("src/envvars.zig lists every DKSH_ variable the sources read", used <= set(env_names), sorted(used - set(env_names)))
for n in env_names:
    if n.startswith("DKSH_"):
        check(f"src/envvars.zig: {n} is used in the sources", n in used, n)

# ------------------------------------------------------------ dksh(1), both copies
for label, text in pages.items():
    check(f"{label} mentions every builtin command", all(has(text, b) for b in builtins), [b for b in builtins if not has(text, b)])
    check(f"{label} mentions every environment variable of src/envvars.zig", all(has(text, n) for n in env_names), [n for n in env_names if not has(text, n)])
    check(f"{label} mentions every option of dksh --help", all(o in text for o in options), [o for o in options if o not in text])
    check(f"{label} documents dksh fmt", "dksh fmt" in text or "dksh \\fBfmt" in text)
    check(f"{label} points to --explain and the error codes", "--explain" in text and ("E0001" in text or "E0001" in roff_page), None)
    check(f"{label} names the last error code {last_code}", last_code in text or last_code in config + language + scripting, last_code)
    for old in ("filter", "sort", "substr", "contains"):
        check(f"{label} does not document {old}( )", not re.search(r"(?<![\w.])" + old + r"\(", text), old)
    check(f"{label} has no `type NAME` command", not re.search(r"(?m)^\s*type NAME", text) and "type name..." not in text, None)

# each builtin's entry names the options of its usage line in helpdata.zig
def blocks_of(text):
    """The paragraphs of a page: split at blank lines and roff paragraph macros."""
    out, cur = [], []
    for line in text.split("\n"):
        if not line.strip() or re.match(r"\.(TP|PP|SH|SS|IP)\b", line):
            if cur:
                out.append(cur)
            cur = []
            continue
        cur.append(line)
    if cur:
        out.append(cur)
    return out


for label, text in pages.items():
    blocks = blocks_of(text)
    for b in builtins:
        m = re.search(r'\.name = "' + re.escape(b) + r'", \.kind = \.command[^\n]*?\.usage = "((?:[^"\\]|\\.)*)"', helpdata)
        if not m:
            continue
        flags = sorted(set(re.findall(r"(?<![\w-])(-[A-Za-z]|--[a-z][a-z-]*)(?![\w-])", m.group(1))))
        if not flags:
            continue
        mine = [bl for bl in blocks if re.search(r"(?:^|, |; )" + re.escape(b) + r"(?: |\[|,|$)", bl[0])]
        check(f"{label} has an entry for the builtin {b}", bool(mine), b)
        if mine:
            body = "\n".join("\n".join(bl) for bl in mine)
            lost = [f for f in flags if f not in body]
            check(f"{label}: the entry for {b} names its options {' '.join(flags)}", not lost, lost)

# ------------------------------------------------------------ dksh-config(5)
for n in env_names:
    if n.startswith(("DKSH_", "XDG_", "PS1", "PS2", "PROMPT_")) and n not in testing_only:
        check(f"dksh-config(5) mentions {n}", has(config, n), n)
for path in ("/etc/dksh", "dkshrc.d", "profile.dksh", "dkshrc.dksh", "DKSH_SYSCONFDIR"):
    check(f"dksh-config(5) mentions {path}", path in config)

# ------------------------------------------------------------ dksh-language(7)
SPECIAL = ["else", "in", "extends", "catch", "finally", "as", "pub", "orelse"]
for kw in keywords + SPECIAL + ["true", "false", "null"]:
    check(f"dksh-language(7) mentions the keyword {kw}", has(language, kw), kw)
for esc in ("\\n", "\\t", "\\r", "\\0", "\\e", "\\\\", '\\"', "\\$", "\\xHH", "\\u{"):
    check(f"dksh-language(7) mentions the escape {esc}", esc in language, esc)
for topic in ("types", "operators", "slic", "modules", "classes", "errors", "functions", "modes"):
    check(f"dksh-language(7) covers {topic}", topic in language.lower())

# what `help` says is written in docs/source and copied into src/helpdata.zig (tools/mkhelp.py)
check("the help entries are made from docs/source (python3 tools/mkhelp.py)",
      subprocess.run([sys.executable, os.path.join(ROOT, "tools/mkhelp.py"), "--check"]).returncode == 0, None)

# dksh-language(7) and dksh-scripting(7) are generated from the guides (tools/mkmanuals.py)
check("dksh-language(7) and dksh-scripting(7) are made from the guides (python3 tools/mkmanuals.py)",
      subprocess.run([sys.executable, os.path.join(ROOT, "tools/mkmanuals.py"), "--check"]).returncode == 0, None)
check("dksh-language(7) is a full manual", language.count("\n") > 1500, language.count("\n"))
check("dksh-scripting(7) is a full manual", scripting.count("\n") > 1500, scripting.count("\n"))

# ------------------------------------------------------------ dksh-terminal(7)
for word in ("graphics", "screen", "text", "DKSH_TERM_LEVEL", "help ui", "docs/ui-toolkit.md"):
    check(f"dksh-terminal(7) mentions {word}", word in terminal, word)

# ------------------------------------------------------------ dksh-modules(7): every function of every shipped module
modules_page = read("docs/manpages/dksh-modules.md")
for src in sorted(glob.glob(os.path.join(ROOT, "modules/*/*.dksh"))):
    mod = os.path.basename(os.path.dirname(src))
    if os.path.basename(src) != mod + ".dksh": continue   # a script beside the module (jctl.dksh) is not the module
    check(f"dksh-modules(7) has a section for {mod}", f"`{mod}`" in modules_page or f": {mod}" in modules_page or mod + "." in modules_page, mod)
    for fn in re.findall(r"^pub fn (\w+)\(", read(os.path.relpath(src, ROOT)), re.M):
        check(f"dksh-modules(7) documents {mod}.{fn}", f"{mod}.{fn}" in modules_page, f"{mod}.{fn}")
    check(f"dksh-modules(7) names the drop-in of {mod}", re.search(r"\d\d-" + mod + r"\.dksh", modules_page) is not None, mod)
check("dksh(1) points at dksh-modules(7)", "dksh-modules" in pages["dksh(1) markdown"])

# ------------------------------------------------------------ the roff page renders cleanly
# The roff pages in docs/man are made from the Markdown ones (tools/mkroff.dksh).
check("the roff manual pages are made from the Markdown ones (dksh tools/mkroff.dksh)",
      subprocess.run([dksh, os.path.join(ROOT, "tools/mkroff.dksh"), "--check"]).returncode == 0, None)
GROFF = shutil.which("groff")
if GROFF and platform.system() == "NetBSD":
    # NetBSD's man renders with mandoc (checked below); its old tbl rejects the tables' format line.
    print("skip the groff checks: NetBSD's groff is too old for the tables")
    GROFF = None
if GROFF:
    # -k reads UTF-8 input; NetBSD's old groff has no such option (the pages are ASCII: esc() in mkroff.dksh).
    utf8 = ["-k"] if subprocess.run(["groff", "-k", "-z"], input="", capture_output=True, text=True).returncode == 0 else []
    for name in sorted(os.listdir(os.path.join(ROOT, "docs/man"))):
        r = subprocess.run(["groff", "-man", "-Tutf8", "-ww", "-z", "-t", *utf8, os.path.join(ROOT, "docs/man", name)], capture_output=True, text=True)
        check("groff has no warnings for docs/man/" + name, r.stderr.strip() == "", r.stderr)
if GROFF:
    r = subprocess.run(["groff", "-t", "-man", "-Tutf8", "-ww", "-z", os.path.join(ROOT, "docs/man/dksh.1")], capture_output=True, text=True)
    check("groff has no warnings for docs/man/dksh.1", r.stderr.strip() == "", r.stderr)
if shutil.which("mandoc"):
    r = subprocess.run(["mandoc", "-T", "lint", "-W", "warning", os.path.join(ROOT, "docs/man/dksh.1")], capture_output=True, text=True)
    check("mandoc -T lint has no warnings for docs/man/dksh.1", r.stdout.strip() == "" and r.stderr.strip() == "", r.stdout + r.stderr)

# The tables of "Coming from bash" in docs/shell.md are in `man dksh` too (the page is written by hand, so a row added
# to one and not the other is found here). Each left cell must be there, as roff writes it.
_md = read("docs/shell.md")
_sec = _md[_md.index("## Coming from bash"):_md.index("## Coming from zsh")]
_dksh_plain = read("docs/manpages/dksh.md").replace("`", "")
_missing = []
for _line in _sec.split("\n"):
    if _line.startswith("|") and not _line.startswith("|---") and not _line.startswith("| bash"):
        _cells = [c.strip() for c in re.split(r"(?<!\\)\|", _line.strip().strip("|"))]
        if len(_cells) == 2:
            # The page's COMING FROM BASH is a definition list: the bash habit on a line, then `: the dksh way`.
            if _cells[0].replace("\\|", "|").replace("`", "") + "\n: " not in _dksh_plain: _missing.append(_cells[0])
check("every row of Coming from bash in docs/shell.md is in the COMING FROM BASH of docs/manpages/dksh.md", not _missing, _missing[:5])

for f in failures:
    pass
print(f"manual pages: {len(failures)} failed")
sys.exit(1 if failures else 0)
