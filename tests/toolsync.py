#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The drift rule: every tool that knows the language must know what the compiler knows.

Usage: toolsync.py /path/to/dksh

The authoritative lists come from the compiler: the names in src/helpdata.zig,
the keywords of src/parser.zig, the options of `dksh --help` and the error
codes of src/hints.zig. This checks the formatter, the documents and man pages,
the Vim, Microsoft Edit and tree-sitter highlighting and the language server
against them. A new feature that one of them lacks fails `zig build spec`.
"""
import os
import re
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
dksh = os.path.abspath(sys.argv[1])
failures = []


def check(name, ok, detail=None):
    if not ok:
        failures.append(name)
        print("FAIL", name, "" if detail is None else repr(detail)[:500])


def read(path):
    with open(os.path.join(ROOT, path), encoding="utf-8") as f:
        return f.read()


def has(text, name):
    return re.search(r"(?<![\w.])" + re.escape(name) + r"(?![\w])", text) is not None


# ------------------------------------------------------------ what the compiler knows
H = {}
for n, k in re.findall(r'\.\{ \.name = "((?:[^"\\]|\\.)*)", \.kind = \.(\w+)', read("src/helpdata.zig")):
    H.setdefault(k, []).append(n)
KEYWORDS = re.findall(r'"(\w+)"', re.search(r"pub const keywords = \[_\]\[\]const u8\{(.*?)\};", read("src/parser.zig"), re.S).group(1))
# words the grammar reads only where it expects them (docs/language.md, "Source text")
SPECIAL = ["else", "in", "extends", "catch", "finally", "as", "pub", "orelse"]
LITERALS = ["true", "false", "null"]
CODES = sorted(set(re.findall(r"E\d{4}", read("src/hints.zig"))))
STAGES = H.get("stage", [])
COMMANDS = H.get("command", [])
PLAIN_FUNCTIONS = sorted({f for f in H.get("function", []) if "." not in f} | set(H.get("form", [])))
MEMBERS = [f for f in H.get("function", []) if "." in f]
GROUPS = H.get("group", [])
# names the language dropped; none may be documented as present (old-name hints keep them)
REMOVED = ["filter", "sort", "substr", "contains"]
check("helpdata.zig was read", len(COMMANDS) > 10 and len(PLAIN_FUNCTIONS) > 20 and len(STAGES) > 20 and len(KEYWORDS) > 10,
      {k: len(v) for k, v in H.items()})

help_text = subprocess.run([dksh, "--help"], capture_output=True, text=True).stdout
OPTIONS = sorted(set(re.findall(r"(?<![\w-])(--[a-z][a-z-]*)", help_text)))
check("dksh --help lists options", len(OPTIONS) > 8, help_text[:200])

# ------------------------------------------------------------ the documents
lang = read("docs/language.md")
shell = read("docs/shell.md")
design = read("docs/design.md")
readme = read("README.md")


def roff(t):
    return re.sub(r"\\f[BIRP]", " ", t).replace("\\-", "-")


man_roff = roff(read("docs/man/dksh.1"))
man_md = "".join(read("docs/manpages/" + f) for f in sorted(os.listdir(os.path.join(ROOT, "docs/manpages"))) if f.endswith(".md"))
man_all = man_roff + man_md

for kind, names in (("command", COMMANDS), ("function", PLAIN_FUNCTIONS), ("stage", STAGES), ("group", GROUPS)):
    check(f"docs/language.md documents every {kind} of helpdata.zig", all(has(lang, n) for n in names), [n for n in names if not has(lang, n)])
    check(f"the man pages document every {kind} of helpdata.zig", all(has(man_all, n) for n in names), [n for n in names if not has(man_all, n)])
check("docs/language.md documents every library function of helpdata.zig",
      all(has(lang, m) or has(lang, m.split(".")[1]) for m in MEMBERS), [m for m in MEMBERS if not has(lang, m)])
check("docs/language.md documents every method and field of helpdata.zig",
      all(re.search(r"\b" + m.split(".")[1] + r"\b", lang) for m in H.get("method", []) + H.get("field", [])), None)
for kw in KEYWORDS + SPECIAL:
    check(f"docs/language.md mentions the keyword {kw}", has(lang, kw))
for c in CODES:
    check(f"docs/language.md lists the error code {c}", c in lang)
for opt in OPTIONS:
    check(f"docs/shell.md documents {opt}", opt in shell)
    check(f"the man page dksh.1 documents {opt}", opt.replace("-", "\\-") in read("docs/man/dksh.1") or opt in man_roff)
    check(f"README.md or docs/shell.md or the man pages mention {opt}", opt in readme + shell + man_all)
table = re.findall(r"^\| `(-[^`]*)`", shell, re.M)
table_opts = {o for row in table for o in re.findall(r"(?<![\w-])(--?[A-Za-z][\w-]*)", row)}
check("the option table of docs/shell.md has no option that dksh --help lacks",
      all(o in help_text for o in table_opts), sorted(o for o in table_opts if o not in help_text))
for short in re.findall(r"^\s+(-[a-z])\b", help_text, re.M):
    check(f"docs/shell.md documents {short}", re.search(r"`" + short + r"[ `/]", shell) is not None)
check("dksh --help names the fmt command", "dksh fmt" in help_text and "dksh fmt" in shell)
for old in REMOVED:
    for label, text in (("docs/language.md", lang), ("docs/shell.md", shell), ("the man pages", man_all)):
        check(f"{label} does not document the removed {old}( )", not re.search(r"(?<![\w.])" + old + r"\(", text), None)
for stale in ("share/dksh/profile", "zig-out/usr/share/dksh/dkshrc", "share/dksh/dkshrc"):
    check(f"no document mentions the old path {stale}", stale not in lang + shell + man_all + readme + design)
check("the removed edit builtin is not documented as a command",
      not re.search(r"^\| `edit\b", lang + shell, re.M) and "\\fBedit\\fR" not in man_roff, None)

# ------------------------------------------------------------ the formatter
blocks = []
for path in ("docs/language.md", "docs/shell.md", "docs/advanced-scripting.md", "docs/design.md", "README.md"):
    p = os.path.join(ROOT, path)
    if os.path.exists(p):
        blocks += [(path, b) for b in re.findall(r"^```dksh\n(.*?)^```", read(path), re.S | re.M)]
blocks += [("man", b) for b in re.findall(r"^```dksh\n(.*?)^```", man_md, re.S | re.M)]
with tempfile.TemporaryDirectory() as work:
    parsed = changed = unstable = 0
    for i, (src, text) in enumerate(blocks):
        f = os.path.join(work, f"b{i}.dksh")
        with open(f, "w") as fh:
            fh.write(text)
        r = subprocess.run([dksh, "fmt", "-"], input=text, capture_output=True, text=True)
        if r.returncode == 2:
            continue  # a fragment, not a program
        parsed += 1
        if r.returncode == 3:
            changed += 1
            print("fmt changed the meaning of a block of", src, text[:80])
            continue
        again = subprocess.run([dksh, "fmt", "-"], input=r.stdout, capture_output=True, text=True)
        if again.stdout != r.stdout:
            unstable += 1
            print("fmt is not stable on a block of", src, text[:80])
    check("the formatter reads the example blocks of the documents", parsed > 50, parsed)
    check("the formatter never changes the syntax tree of a documented example", changed == 0, changed)
    check("the formatter is idempotent on the documented examples", unstable == 0, unstable)
    # constructs the grammar has; each must survive a round trip
    CASES = {
        "class": 'class A extends B {\n    var x = 1\n    fn f() {\n        return self.x\n    }\n}\n',
        "struct": "struct P {\n    x: int = 0\n    fn f() {\n        return self.x\n    }\n}\n",
        "enum": "enum Color { red, green }\n",
        "switch": "var v = switch (x) {\n    1, 2 => \"a\"\n    else => \"b\"\n}\n",
        "try": "try {\n    f()\n} catch (e: CommandError) {\n    print(e)\n} finally {\n    g()\n}\n",
        "defer": "fn f() {\n    defer print(\"x\")\n}\n",
        "label": "outer: for (i in 0..3) {\n    break :outer\n}\n",
        "producer": "fn gen() {\n    yield 1\n    yield 2\n}\n",
        "arrow block": "var f = (a, b) => {\n    return a + b\n}\n",
        "chain": "items |> where(.n > 1) |> map(x => x * 2) |> count()\n",
        "triple": 'var s = """\n  hello ${x}\n"""\n',
        "regex": "var r = regex('\\d+', \"i\")\n",
        "substitution": "var a = @(ls)\nvar b = $(date)\n",
        "redirect": "cat a >> b 2>&1\nsort < in > out\n",
        "background": "sleep 1 &\n",
        "membership": 'if ("a" in xs) {\n    print(1)\n}\n',
        "slice": "var t = xs[1..3]\nvar u = xs[..2]\n",
        "orelse": "var v = a orelse b\n",
        "trailing comma": "var m = {a: 1, b: 2,}\n",
    }
    for name, text in CASES.items():
        r = subprocess.run([dksh, "fmt", "-"], input=text, capture_output=True, text=True)
        check(f"the formatter handles {name}", r.returncode in (0,) and r.stdout.strip() != "", (r.returncode, r.stderr))
        if r.returncode == 0:
            again = subprocess.run([dksh, "fmt", "-"], input=r.stdout, capture_output=True, text=True)
            check(f"the formatter is stable on {name}", again.stdout == r.stdout, (r.stdout, again.stdout))

# ------------------------------------------------------------ Vim and Neovim
vim = read("editors/vim/syntax/dksh.vim")
for w in KEYWORDS + SPECIAL + LITERALS:
    check(f"Vim highlights the keyword {w}", re.search(r"'" + w + "'", vim) is not None or (w == "as" and "as\\>" in vim))
for n in COMMANDS + PLAIN_FUNCTIONS + STAGES:
    check(f"Vim highlights {n}", re.search(r"'" + re.escape(n) + "'", vim) is not None)
for op in ("|>", "=>", "..", "orelse"):
    check(f"Vim highlights the operator {op}", op in vim)
check("the Vim word lists are generated from the compiler's (python3 editors/vim/gen.py)",
      subprocess.run([sys.executable, os.path.join(ROOT, "editors/vim/gen.py"), "--check"]).returncode == 0)

# ------------------------------------------------------------ the prompt's own colors, and the Pygments lexer
repl = read("src/repl.zig")
prompt_kw = re.findall(r'"(\w+)"', re.search(r"const keyword_list = \[_\]\[\]const u8\{(.*?)\};", repl, re.S).group(1))
for w in KEYWORDS:
    check(f"the prompt (src/repl.zig keyword_list) colors the keyword {w}", w in prompt_kw)
check("the Pygments word lists are generated from the compiler's (python3 editors/pygments/gen.py)",
      subprocess.run([sys.executable, os.path.join(ROOT, "editors/pygments/gen.py"), "--check"]).returncode == 0)
lexer_src = read("editors/pygments/dksh_lexer.py")
for w in SPECIAL + LITERALS:
    check(f"the Pygments lexer knows the word {w}", has(lexer_src, w))

# ------------------------------------------------------------ Microsoft Edit
lsh = read("editors/msedit/dksh.lsh")
for w in KEYWORDS + SPECIAL + LITERALS:
    check(f"the Edit definition knows the keyword {w}", has(lsh, w))
for op in ("|>",):
    check(f"the Edit definition knows {op}", op in lsh)
check("the Edit definition does not know the removed edit builtin", not re.search(r"\bedit\b\|", lsh), None)
sample = read("editors/msedit/dksh.dksh")
for w in KEYWORDS + SPECIAL + LITERALS:
    check(f"the Edit sample uses the keyword {w}", has(sample, w))
with tempfile.TemporaryDirectory() as work:
    for f in ("dksh.lsh", "dksh.dksh", "make-patch.sh", "dksh-syntax.patch"):
        with open(os.path.join(work, f), "w", encoding="utf-8") as o:
            o.write(read("editors/msedit/" + f))
    subprocess.run(["sh", os.path.join(work, "make-patch.sh")], check=True)
    with open(os.path.join(work, "dksh-syntax.patch"), encoding="utf-8") as f:
        check("dksh-syntax.patch is made from dksh.lsh and dksh.dksh (run editors/msedit/make-patch.sh)", f.read() == read("editors/msedit/dksh-syntax.patch"), None)

# ------------------------------------------------------------ VS Code and clones (TextMate grammar)
vs = "editors/vscode/"
check("the VS Code grammar is generated from the compiler's word lists (python3 editors/vscode/gen.py)",
      subprocess.run([sys.executable, os.path.join(ROOT, vs, "gen.py"), "--check"]).returncode == 0, None)
tm = read(vs + "syntaxes/dksh.tmLanguage.json")
for w in KEYWORDS + SPECIAL + LITERALS:
    check(f"the VS Code grammar knows the keyword {w}", has(tm, w))
for n in COMMANDS + PLAIN_FUNCTIONS + STAGES:
    check(f"the VS Code grammar knows {n}", has(tm, n))
pkg = read(vs + "package.json")
check("the VS Code extension starts the server with --lsp", '"--lsp"' in read(vs + "extension.js"), None)
# vsce rejects a pre-release string (0.16.0-alpha.1), so the extension has the plain x.y.z (docs/PACKAGING.md)
check("the VS Code extension has the version of the release (without a pre-release suffix)", re.search(r'"version": "([^"]+)"', pkg).group(1) == re.search(r'\.version = "([^"-]+)', read("build.zig.zon")).group(1), None)

# ------------------------------------------------------------ tree-sitter
ts = "editors/tree-sitter-dksh/"
grammar = read(ts + "grammar.js")
for w in KEYWORDS + SPECIAL + ["true", "false", "null"]:
    check(f"the tree-sitter grammar knows the keyword {w}", re.search(r"'" + w + "'", grammar) is not None)
stage_rule = re.search(r"stage_name: _ => choice\((.*?)\),\n  \},", grammar, re.S)
stage_names = re.findall(r"'(\w+)'", stage_rule.group(1)) if stage_rule else []
check("the tree-sitter stage names are the stages of helpdata.zig", sorted(stage_names) == sorted(STAGES),
      (set(STAGES) ^ set(stage_names)))
for op in ("|>", "=>", "..", "orelse", "..."):
    check(f"the tree-sitter grammar knows {op}", ("'" + op + "'") in grammar)
for f in ("highlights.scm", "indents.scm", "folds.scm", "locals.scm"):
    check(f"tree-sitter-dksh/queries/{f} exists", os.path.exists(os.path.join(ROOT, ts, "queries", f)))
check("the tree-sitter word lists are generated from the compiler's (python3 gen.py)",
      subprocess.run([sys.executable, os.path.join(ROOT, ts, "gen.py"), "--check"]).returncode == 0, None)
rules = set(re.findall(r"^    (\w+): ", grammar, re.M)) | set(re.findall(r"alias\([^;]*?, \$\.(\w+)\)", grammar))
ext = re.search(r"externals: \$ => \[(.*?)\]", grammar, re.S)
rules |= set(re.findall(r"\$\.(\w+)", ext.group(1))) if ext else set()
used = set(re.findall(r"\$\.(\w+)", grammar))
check("every rule the tree-sitter grammar uses is defined", used <= rules, sorted(used - rules))
queries = "".join(read(ts + "queries/" + f) for f in sorted(os.listdir(os.path.join(ROOT, ts, "queries"))))
nodes = set(re.findall(r"\((\w+)[ \n)]", queries)) - {"any", "set"}
check("every node the tree-sitter queries name is a rule of the grammar",
      all(n in rules or n in ("identifier",) for n in nodes), sorted(n for n in nodes if n not in rules))
check("the tree-sitter package lists the file type", '"dksh"' in read(ts + "package.json"))
check("tree-sitter corpus tests exist", len(os.listdir(os.path.join(ROOT, ts, "test/corpus"))) >= 3)

# ------------------------------------------------------------ the language server
lsp = read("src/lsp.zig") + read("src/lspcomplete.zig")
check("completion offers the keywords of the parser", "parser.keywords" in lsp)
check("completion offers the helpdata entries", "help.entries" in lsp or "helpdata" in lsp)
for w in SPECIAL + LITERALS:
    check(f"the language server completes {w}", re.search(r'"' + w + '"', lsp) is not None)
for code in CODES:
    pass  # codes are carried by hints.zig itself: addDiagnostic uses hints.codeText
check("the language server reports the error code of a diagnostic", "codeText" in lsp)
for feature in ("codeActionProvider", "documentFormattingProvider", "hoverProvider", "signatureHelpProvider", "completionProvider", "documentSymbolProvider"):
    check(f"the language server advertises {feature}", feature in lsp)

print(f"\ntoolsync: {len(failures)} failed")
sys.exit(1 if failures else 0)
