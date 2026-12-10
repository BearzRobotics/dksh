#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Checks the Vim support in editors/vim: the syntax file against the language.

    python3 tests/vim.py             run the checks
    python3 tests/vim.py --show FILE print FILE as the syntax file sees it

Vim runs headless (`vim -u NONE -N -es`); without vim or nvim the checks are
skipped, and the word-list checks (no editor needed) still run.
"""
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
VIM_DIR = os.path.join(ROOT, "editors/vim")
EDITOR = shutil.which("vim") or shutil.which("nvim")

failures = []


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name)
    if not ok:
        failures.append(name)
        if detail:
            print("    " + str(detail)[:400])


def read(path):
    with open(os.path.join(ROOT, path), encoding="utf-8") as f:
        return f.read()


# ------------------------------------------------------------ running vim

SCRIPT = r"""
set nocompatible
let &runtimepath = $DKSH_VIM . ',' . &runtimepath
filetype plugin indent on
syntax on
let s:out = []
for s:f in readfile($DKSH_LIST)
  try
    silent execute 'edit' fnameescape(s:f)
    setlocal filetype=dksh
    syntax sync fromstart
    let s:rows = []
    for s:l in range(1, line('$'))
      let s:names = []
      for s:c in range(1, strlen(getline(s:l)) + 1)
        call add(s:names, join(map(synstack(s:l, s:c), 'synIDattr(v:val, "name")'), '>'))
      endfor
      call add(s:rows, s:names)
    endfor
    call add(s:out, json_encode({'file': s:f, 'ft': &filetype, 'rows': s:rows}))
  catch
    call add(s:out, json_encode({'file': s:f, 'ft': 'ERROR ' . v:exception, 'rows': []}))
  endtry
  silent! bwipeout!
endfor
call writefile(s:out, $DKSH_OUT)
qa!
"""


def run_vim(args_script, env_extra, timeout=300):
    with tempfile.TemporaryDirectory() as work:
        script = os.path.join(work, "run.vim")
        with open(script, "w") as f:
            f.write(args_script)
        env = dict(os.environ, **env_extra, DKSH_VIM=VIM_DIR, HOME=work, TERM="dumb")
        cmd = [EDITOR, "-u", "NONE", "-i", "NONE", "-n", "-N", "-es", "-S", script]
        if os.path.basename(EDITOR) == "nvim":
            cmd = [EDITOR, "-u", "NONE", "-i", "NONE", "-n", "--headless", "-es", "-S", script]
        r = subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL)
        return r


def analyze(paths):
    """{path: (filetype, [[stack per byte] per line])}"""
    with tempfile.TemporaryDirectory() as work:
        listing = os.path.join(work, "list")
        out = os.path.join(work, "out")
        with open(listing, "w") as f:
            f.write("\n".join(paths) + "\n")
        r = run_vim(SCRIPT, {"DKSH_LIST": listing, "DKSH_OUT": out})
        if not os.path.exists(out):
            raise RuntimeError("vim wrote nothing: " + r.stdout + r.stderr)
        result = {}
        with open(out, encoding="utf-8") as f:
            for line in f:
                d = json.loads(line)
                result[d["file"]] = (d["ft"], d["rows"])
        return result


def leaf(stack):
    return stack.split(">")[-1] if stack else ""


def tokens(text, rows):
    """[(group, text)] as runs of the leaf syntax group, per line."""
    out = []
    for lineno, line in enumerate(text.split("\n")):
        if lineno >= len(rows):
            break
        raw = line.encode()
        names = rows[lineno]
        i = 0
        while i < len(raw):
            g = leaf(names[i]) if i < len(names) else ""
            j = i
            while j < len(raw) and (leaf(names[j]) if j < len(names) else "") == g:
                j += 1
            out.append((g, raw[i:j].decode(errors="replace")))
            i = j
    return out


if "--show" in sys.argv:
    path = os.path.abspath(sys.argv[sys.argv.index("--show") + 1])
    ft, rows = analyze([path])[path]
    with open(path, encoding="utf-8") as f:
        text = f.read()
    for g, t in tokens(text, rows):
        if t.strip():
            print(f"{g or '-':18} {t!r}")
    sys.exit(0)


# ------------------------------------------------------------ the word lists

def section(text, name):
    m = re.search(r'^" BEGIN %s\n(.*?)^" END %s$' % (re.escape(name), re.escape(name)), text, re.S | re.M)
    return re.findall(r"'([^']+)'", m.group(1)) if m else None


def lists():
    text = read("editors/vim/syntax/dksh.vim")
    names = re.findall(r'^" BEGIN (\S+)$', text, re.M)
    words = {n: section(text, n) for n in names}
    modules = {}
    m = re.search(r'^" BEGIN modules\n(.*?)^" END modules$', text, re.S | re.M)
    for mod, members in re.findall(r"'(\w+)': \[([^\]]*)\]", m.group(1)):
        modules[mod] = re.findall(r"'(\w+)'", members)
    return words, modules


def helpdata():
    """{kind: [names]} from src/helpdata.zig."""
    out = {}
    for name, kind in re.findall(r'\.\{ \.name = "((?:[^"\\]|\\.)*)", \.kind = \.(\w+)', read("src/helpdata.zig")):
        out.setdefault(kind, []).append(name)
    return out


def drift():
    words, modules = lists()
    keywords = [w for n, v in words.items() if n.startswith("keywords") for w in v]
    parser = re.search(r"pub const keywords = \[_\]\[\]const u8\{(.*?)\};", read("src/parser.zig"), re.S)
    declared = re.findall(r'"(\w+)"', parser.group(1))
    check("every keyword of the parser is in the syntax file",
          all(k in keywords for k in declared), [k for k in declared if k not in keywords])
    # words the grammar reads only where it expects them (docs/language.md, "Source text")
    special = ["else", "in", "extends", "catch", "finally", "as", "pub", "test", "orelse"]
    check("the words special only in places are in the syntax file",
          all(k in keywords or k in ("as", "test") for k in special), [k for k in special if k not in keywords])
    check("true, false and null are in the syntax file", sorted(words["literals"]) == ["false", "null", "true"])

    h = helpdata()
    commands = h.get("command", [])
    check("every built-in command of helpdata.zig is in the syntax file",
          all(c in words["commands"] for c in commands), [c for c in commands if c not in words["commands"]])
    check("the syntax file lists no command helpdata.zig lacks (apart from edit, being removed)",
          all(c in commands or c == "edit" for c in words["commands"]), [c for c in words["commands"] if c not in commands])

    plain = [f for f in h.get("function", []) if "." not in f] + h.get("form", [])
    check("every built-in function of helpdata.zig is in the syntax file",
          all(f in words["functions"] for f in plain), [f for f in plain if f not in words["functions"]])
    check("the syntax file lists no function helpdata.zig lacks",
          all(f in plain for f in words["functions"]), [f for f in words["functions"] if f not in plain])

    groups = h.get("group", [])
    dotted = [f for f in h.get("function", []) if "." in f and f.split(".")[0] in groups]
    missing = [f for f in dotted if f.split(".", 1)[1] not in modules.get(f.split(".")[0], [])]
    check("every library function (path.base, json.parse, ...) is in the syntax file", not missing, missing)
    extra = [m + "." + f for m, fs in modules.items() for f in fs if m + "." + f not in dotted]
    check("the syntax file lists no library function helpdata.zig lacks", not extra, extra)
    check("every library group is in the syntax file", all(g in modules for g in groups),
          [g for g in groups if g not in modules])

    fields = [f.split(".", 1)[1] for f in h.get("field", [])]
    check("the date fields are in the syntax file", sorted(fields) == sorted(words["fields"]), (fields, words["fields"]))
    methods = [f.split(".", 1)[1] for f in h.get("method", [])]
    check("the regex methods are in the syntax file", sorted(methods) == sorted(words["methods"]), (methods, words["methods"]))
    stages = h.get("stage", [])
    check("every stage of helpdata.zig is in the syntax file",
          all(s in words["stages"] for s in stages), [s for s in stages if s not in words["stages"]])
    check("the syntax file lists no stage helpdata.zig lacks",
          all(s in stages for s in words["stages"]), [s for s in words["stages"] if s not in stages])


drift()

if not EDITOR:
    print("skip the checks that run Vim: neither vim nor nvim is installed")
    print(f"\nvim tests: {len(failures)} failed")
    sys.exit(1 if failures else 0)
print("running the checks with", EDITOR)


# ------------------------------------------------------------ what gets what

# (source, [(group, text), ...] that must be there, [(group, text), ...] that must not)
CASES = [
    ("var x = 5\nconst big = 0x1f + 1_000 + 0b101 + 0o17 + 3.5e-2\n",
     [("dkshStorage", "var"), ("dkshStorage", "const"), ("dkshNumber", "5"), ("dkshOperator", "="), ("dkshNumber", "0x1f"),
      ("dkshNumber", "1_000"), ("dkshNumber", "0b101"), ("dkshNumber", "0o17"), ("dkshFloat", "3.5e-2")], []),
    ("fn greet(name, ...rest) {\n    return name orelse \"x\"\n}\npub fn big() {}\n",
     [("dkshDeclaration", "fn"), ("dkshFuncDef", "greet"), ("dkshOperator", "..."), ("dkshFlow", "return"),
      ("dkshConditional", "orelse"), ("dkshStorage", "pub"), ("dkshFuncDef", "big")], []),
    ("class Point extends Base {\n}\nenum State { running, stopped }\n",
     [("dkshDeclaration", "class"), ("dkshTypeDef", "Point"), ("dkshDeclaration", "extends"), ("dkshTypeDef", "Base"),
      ("dkshDeclaration", "enum"), ("dkshTypeDef", "State")], []),
    ('print("a ${1 + 2} $x\\n ${f("b ${c}")}")\n',
     [("dkshBuiltin", "print"), ("dkshInterpDelim", "${"), ("dkshNumber", "2"), ("dkshVariable", "$x"), ("dkshEscape", "\\n"),
      ("dkshCall", "f")], []),
    ("var s = 'it ${not} $x'\n", [("dkshString", "'it ${not} $x'")], [("dkshVariable", "$x"), ("dkshInterpDelim", "${")]),
    ('var t = """\n  hello ${name} # not a comment\n"""\nvar u = 1\n',
     [("dkshInterpDelim", "${"), ("dkshStorage", "var")], [("dkshComment", "# not a comment")]),
    ("echo a#b # a note\n", [("dkshBuiltinCmd", "echo"), ("dkshComment", "# a note")], [("dkshComment", "#b # a note")]),
    ("#!/usr/bin/env dksh\necho hi\n", [("dkshShebang", "#!/usr/bin/env dksh")], []),
    ("ls -la --color=auto /tmp | grep foo > out 2>&1 &\n",
     [("dkshCommand", "ls"), ("dkshOption", "-la"), ("dkshOption", "--color"), ("dkshOperator", "|"), ("dkshCommand", "grep"),
      ("dkshOperator", ">"), ("dkshRedirect", "2>&1"), ("dkshOperator", "&")], []),
    ("cd /tmp && exit 1\nfg %1\ncd ~/x\n",
     [("dkshBuiltinCmd", "cd"), ("dkshBuiltinCmd", "exit"), ("dkshBuiltinCmd", "fg"), ("dkshJob", "%1"), ("dkshTilde", "~")], []),
    ("[1, 2] |> where(.x > 1) |> first(1) |> custom\n",
     [("dkshOperator", "|>"), ("dkshStage", "where"), ("dkshAccessor", ".x"), ("dkshStage", "first"), ("dkshStageUser", "custom")], []),
    ("var o = $(echo hi | tr a-z A-Z)\nvar l = @(ls)\n",
     [("dkshInterpDelim", "$("), ("dkshBuiltinCmd", "echo"), ("dkshCommand", "tr"), ("dkshInterpDelim", "@(")], []),
    ("if (a) { b } else if (c) { d } else { e }\nwhile (x) { break }\nfor (i in xs) { continue }\n"
     "switch (v) { }\ntry { f() } catch (e) { g() } finally { h() }\ndefer { x() }\nfn p() { yield 1 }\n"
     'import "./lib" as lib\nsubshell { }\n',
     [("dkshConditional", "if"), ("dkshConditional", "else"), ("dkshRepeat", "while"), ("dkshRepeat", "for"), ("dkshRepeat", "in"),
      ("dkshFlow", "break"), ("dkshFlow", "continue"), ("dkshConditional", "switch"), ("dkshException", "try"),
      ("dkshException", "catch"), ("dkshException", "finally"), ("dkshFlow", "defer"), ("dkshFlow", "yield"),
      ("dkshInclude", "import"), ("dkshInclude", "as"), ("dkshDeclaration", "subshell")], []),
    ("var q = ok ? 1 : 2\n", [("dkshOperator", "?"), ("dkshOperator", ":")], []),
    ("var a = [true, false, null]\n", [("dkshBoolean", "true"), ("dkshBoolean", "false"), ("dkshNull", "null")], []),
    ("x = path.base(p) + json.stringify(v) + str(math.max(1, 2))\nterm.size()\ntime.now()\n",
     [("dkshBuiltin", "path.base"), ("dkshBuiltin", "json.stringify"), ("dkshBuiltin", "str"), ("dkshBuiltin", "math.max"),
      ("dkshBuiltin", "term.size"), ("dkshBuiltin", "time.now")], [("dkshCommand", "x"), ("dkshCommand", "term.size")]),
    ("var y = t.year + r.test(s)\nenv.PATH = \"x\"\n", [("dkshField", "year"), ("dkshMethod", "test"), ("dkshSpecialVar", "env")], []),
    ("echo @args ${x} $y\nf(@xs)\n", [("dkshSpread", "@args"), ("dkshVariable", "$y"), ("dkshSpread", "@xs")], []),
    ("outer: for (i in a) { }\n", [("dkshLabel", "outer")], [("dkshCommand", "outer")]),
    ("foo(1)\nPoint(1, 2)\n", [("dkshCall", "foo"), ("dkshCall", "Point")], [("dkshCommand", "foo"), ("dkshCommand", "Point")]),
    ("x = 5\nx += 1\nobj.y = 2\nlist[0] = 1\ni++\nvar m = {a: 1, b: 2}\n",
     [("dkshStorage", "var")], [("dkshCommand", "x"), ("dkshCommand", "obj.y"), ("dkshCommand", "list"), ("dkshCommand", "i"),
                                 ("dkshCommand", "a"), ("dkshCommand", "b")]),
    ('test "adds" { assert(1 + 1 == 2) }\n', [("dkshDeclaration", "test"), ("dkshBuiltin", "assert"), ("dkshOperator", "==")], []),
    ("var x = 1 + \\\n    2\n", [("dkshContinue", "\\")], []),
    ("echo hi >> f\ncat <<< \"s\"\nsort < in\n", [("dkshOperator", ">>"), ("dkshOperator", "<<<"), ("dkshOperator", "<")], []),
    ("if grep -q x f { echo y }\nwhile ! ping -c1 h { sleep(1) }\n",
     [("dkshCommand", "grep"), ("dkshOption", "-q"), ("dkshCommand", "ping"), ("dkshBuiltin", "sleep")], []),
    ('print("héllo ☺ ${1}")\nvar after = 1\n', [("dkshStorage", "var")], []),
    ("var f = x => x * 2\nvar g = (a, b) => { return a }\n", [("dkshOperator", "=>"), ("dkshFlow", "return")], []),
    ("for (i in 0..3) { }\nvar d = xs[1..]\nvar e = xs[..2]\nvar f = xs[1..3]\ncd ..\n",
     [("dkshRepeat", "in"), ("dkshOperator", ".."), ("dkshBuiltinCmd", "cd")], [("dkshOperator", "..\n")]),
    ('var k = "k" in m\nvar c = a !~ b\nx <<= 2\nx >>= 1\nx |= 4\nx ^= 1\nvar o = a orelse b\n',
     [("dkshRepeat", "in"), ("dkshOperator", "!~"), ("dkshOperator", "<<="), ("dkshOperator", ">>="), ("dkshConditional", "orelse")], []),
    ('print("\\x41 \\u{1F600} \\e[0m \\0 \\n \\t \\" \\$")\n',
     [("dkshEscape", "\\x41"), ("dkshEscape", "\\u{1F600}"), ("dkshEscape", "\\e"), ("dkshEscape", "\\0"), ("dkshEscape", "\\n"),
      ("dkshEscape", "\\t")], []),
    ('var t = """\n  line\\x41 ${x} $y $(date)\n"""\n',
     [("dkshEscape", "\\x41"), ("dkshInterpDelim", "${"), ("dkshVariable", "$y"), ("dkshInterpDelim", "$(")], []),
    ("var n = [1_000, 0xFF_ff, 0b1_0, 0o7_7, 1_0.5e+3, 2e3, 7]\n",
     [("dkshNumber", "1_000"), ("dkshNumber", "0xFF_ff"), ("dkshNumber", "0b1_0"), ("dkshNumber", "0o7_7"), ("dkshFloat", "1_0.5e+3"),
      ("dkshFloat", "2e3"), ("dkshNumber", "7")], []),
    ("var re = line =~ '^\\\\s*#' && !done\n", [("dkshOperator", "=~"), ("dkshString", "'^\\\\s*#'"), ("dkshOperator", "!")], []),
]


def groups_of(sources):
    with tempfile.TemporaryDirectory() as work:
        paths = []
        for i, src in enumerate(sources):
            p = os.path.join(work, f"case{i}.dksh")
            with open(p, "w", encoding="utf-8") as f:
                f.write(src)
            paths.append(p)
        res = analyze(paths)
        return [tokens(src, res[p][1]) for src, p in zip(sources, paths)], [res[p][0] for p in paths]


toks, fts = groups_of([c[0] for c in CASES])
for (src, want, unwanted), tk, ft in zip(CASES, toks, fts):
    first = src.split("\n")[0][:50]
    got = {(g, t) for g, t in tk}
    lost = [w for w in want if w not in got]
    check(f"tokens of: {first}", ft == "dksh" and not lost, (ft, lost, [x for x in tk if x[1].strip()][:30]))
    seen = [u for u in unwanted if u in got]
    if unwanted:
        check(f"no wrong tokens in: {first}", not seen, seen)


# ------------------------------------------------------------ real files

REGIONS = {"dkshBlock", "dkshParen", "dkshBrack", "dkshInterp", "dkshCmdSub", "dkshString"}
# a line at the left margin may continue a block, but not a ${ or a $(
OPEN_AT_MARGIN = {"dkshInterp", "dkshCmdSub"}


def corpus_check(label, paths, strict_end):
    res = analyze(paths)
    bad = []
    for path in paths:
        ft, rows = res[path]
        with open(path, encoding="utf-8") as f:
            lines = f.read().split("\n")
        if ft != "dksh":
            bad.append((path, "filetype " + ft))
            continue
        if any("Error" in s for r in rows for s in r):
            bad.append((path, "a syntax group named Error"))
        if sum(len(r) for r in rows) and not any(s for r in rows for s in r):
            bad.append((path, "nothing highlighted"))
        # a top-level line starts at the left margin; no region may be open there
        for n, r in enumerate(rows):
            if r and n < len(lines) and lines[n][:1] not in ("", " ", "\t", "}", ")", "]", "#", "[", "(", "{", '"', "'", "$", "@") and set(r[0].split(">")) & OPEN_AT_MARGIN:
                bad.append((path, f"line {n + 1} starts inside {r[0]}"))
                break
        if strict_end:
            last = [r for r in rows if r]
            if last and set(last[-1][-1].split(">")) & REGIONS:
                bad.append((path, "a region is still open at the end: " + last[-1][-1]))
    check(f"{label}: {len(paths)} files highlight with no open region and no error", not bad, bad[:5])
    return res


scripts = sorted(glob.glob(os.path.join(ROOT, "examples/**/*.dksh"), recursive=True)
                 + glob.glob(os.path.join(ROOT, "tests/spec/*.dksh"))
                 + glob.glob(os.path.join(ROOT, "data/**/*.dksh"), recursive=True)
                 + glob.glob(os.path.join(ROOT, "editors/**/*.dksh"), recursive=True))
# specs that are about a syntax error are not valid code
scripts = [p for p in scripts if not os.path.basename(p).startswith("err_syntax")]
corpus_check("examples, specs, data, editors", scripts, True)


def doc_blocks(page):
    text = read(page)
    lines, i, out = text.split("\n"), 0, []
    while i < len(lines):
        m = re.match(r"^(\s*)```(\w*)\s*$", lines[i])
        if not m:
            i += 1
            continue
        start, body = i, []
        i += 1
        while i < len(lines) and not re.match(r"^\s*```\s*$", lines[i]):
            body.append(lines[i][len(m.group(1)):])
            i += 1
        i += 1
        if m.group(2) == "dksh" and body:
            out.append((start + 1, "\n".join(body) + "\n"))
    return out


with tempfile.TemporaryDirectory() as work:
    paths, where = [], {}
    for page in ("docs/language.md", "docs/shell.md", "docs/advanced-scripting.md", "README.md", "docs/manpages/dksh-scripting.md"):
        for line, body in doc_blocks(page):
            p = os.path.join(work, f"b{len(paths)}.dksh")
            with open(p, "w", encoding="utf-8") as f:
                f.write(body)
            paths.append(p)
            where[p] = f"{page}:{line}"
    res = analyze(paths)
    bad = []
    for p in paths:
        ft, rows = res[p]
        last = [r for r in rows if r]
        if ft != "dksh" or any("Error" in s for r in rows for s in r) or (last and set(last[-1][-1].split(">")) & REGIONS):
            bad.append((where[p], ft if ft != "dksh" else (last[-1][-1] if last else "Error")))
    check(f"the {len(paths)} dksh code blocks of the guides end with no open region", not bad, bad[:8])


# ------------------------------------------------------------ detection and options

DETECT = r"""
set nocompatible
let &runtimepath = $DKSH_VIM . ',' . &runtimepath
filetype plugin indent on
syntax on
let s:out = []
for s:f in readfile($DKSH_LIST)
  silent execute 'edit' fnameescape(s:f)
  call add(s:out, s:f . "	" . &filetype . "	" . &commentstring . "	" . &suffixesadd . "	" . (&expandtab ? 'et' : 'noet') . &shiftwidth)
  bwipeout!
endfor
call writefile(s:out, $DKSH_OUT)
qa!
"""

with tempfile.TemporaryDirectory() as work:
    cases = {
        "a.dksh": ("echo hi\n", "dksh"),
        "run": ("#!/usr/bin/env dksh\necho hi\n", "dksh"),
        "run2": ("#!/usr/bin/dksh\necho hi\n", "dksh"),
        "run3": ("#!/usr/bin/env -S dksh --flag\n", "dksh"),
        "other": ("#!/bin/sh\necho hi\n", "sh"),
        "notdksh": ("#!/usr/bin/env python3\nprint(1)\n", "python"),
        "dkshell.txt": ("#!/bin/sh\n", "sh"),
    }
    listing = os.path.join(work, "list")
    for name, (body, _) in cases.items():
        with open(os.path.join(work, name), "w") as f:
            f.write(body)
    with open(listing, "w") as f:
        f.write("\n".join(os.path.join(work, n) for n in cases) + "\n")
    out = os.path.join(work, "out")
    run_vim(DETECT, {"DKSH_LIST": listing, "DKSH_OUT": out})
    got = {}
    if os.path.exists(out):
        for line in open(out).read().splitlines():
            parts = line.split("\t")
            got[os.path.basename(parts[0])] = parts[1:]
    for name, (_, want) in cases.items():
        ft = got.get(name, ["?"])[0]
        check(f"filetype of {name} is {want}", ft == want, ft)
    o = got.get("a.dksh", [])
    check("the filetype plugin sets commentstring, suffixesadd and four spaces",
          len(o) == 4 and o[1] == "# %s" and o[2] == ".dksh" and o[3] == "et4", o)


# ------------------------------------------------------------ indent

INDENT = r"""
set nocompatible
let &runtimepath = $DKSH_VIM . ',' . &runtimepath
filetype plugin indent on
syntax on
let s:out = []
for s:f in readfile($DKSH_LIST)
  silent execute 'edit' fnameescape(s:f)
  setlocal filetype=dksh
  syntax sync fromstart
  silent normal! gg=G
  call add(s:out, json_encode({'file': s:f, 'lines': getline(1, '$')}))
  bwipeout!
endfor
call writefile(s:out, $DKSH_OUT)
qa!
"""

with tempfile.TemporaryDirectory() as work:
    sources = sorted(glob.glob(os.path.join(ROOT, "examples/**/*.dksh"), recursive=True))
    listing, out = os.path.join(work, "list"), os.path.join(work, "out")
    with open(listing, "w") as f:
        f.write("\n".join(sources) + "\n")
    run_vim(INDENT, {"DKSH_LIST": listing, "DKSH_OUT": out})
    moved, total = [], 0
    if os.path.exists(out):
        for line in open(out, encoding="utf-8"):
            d = json.loads(line)
            with open(d["file"], encoding="utf-8") as f:
                orig = f.read().split("\n")
            if orig and orig[-1] == "":
                orig.pop()
            for n, (a, b) in enumerate(zip(orig, d["lines"])):
                total += 1
                if a != b:
                    moved.append((os.path.relpath(d["file"], ROOT), n + 1, a, b))
    check(f"gg=G leaves the {total} lines of the examples as they are", total > 0 and not moved, moved[:6])


print(f"\nvim tests: {len(failures)} failed")
sys.exit(1 if failures else 0)
