#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The tree-sitter grammar of editors/tree-sitter-dksh, generated, tested and run in Neovim.

Usage: treesitter.py

Skipped, with a message, when tree-sitter, a C compiler or nvim is missing.
Everything happens in a temporary copy (generated files are not kept in the
repository) and with temporary XDG directories: nothing is written to a home
directory.

  1. tree-sitter generate, then tree-sitter test (the corpus in test/corpus);
  2. every example, every spec script and every dksh block of the documents
     parses without an ERROR or MISSING node (the scripts that are wrong on
     purpose are listed below);
  3. the parser is compiled, and Neovim (headless, repo's editors/vim on the
     runtimepath, parser registered with vim.treesitter.language.add) checks
     the file type, that every query loads, and that the key tokens get the
     standard capture names.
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
GRAMMAR = os.path.join(ROOT, "editors/tree-sitter-dksh")
failures = []

# scripts that are wrong on purpose: tree-sitter must report an error there
INVALID = {"err_bad_escape.dksh", "err_slice_assign.dksh", "err_syntax_unclosed.dksh",
           "err_escape_hex_digits.dksh", "err_escape_hex_short.dksh",
          "err_backtick.dksh", "err_for_pair.dksh"}

# valid dksh the grammar does not take: a bare word with braces and a comma (`echo {a,b}c`)
OUTSIDE_GRAMMAR = {"warn_braces.dksh"}


def check(name, ok, detail=None):
    if not ok:
        failures.append(name)
        print("FAIL", name, "" if detail is None else str(detail)[:700])


def need(tool):
    return shutil.which(tool) is not None


missing = [t for t in ("tree-sitter", "nvim") if not need(t)] + ([] if need("cc") or need("gcc") else ["cc"])
if missing:
    print("tree-sitter tests skipped: not installed here:", ", ".join(missing))
    sys.exit(0)


def run(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, text=True, timeout=600, stdin=subprocess.DEVNULL, **kw)


def clean(out):
    return "\n".join(l for l in out.splitlines() if "parser directories" not in l and "init-config" not in l
                     and "configuration file" not in l and "language grammars" not in l and l.strip())


with tempfile.TemporaryDirectory() as work:
    g = os.path.join(work, "grammar")
    shutil.copytree(GRAMMAR, g, ignore=shutil.ignore_patterns("src", "node_modules", "build"))
    shutil.copytree(os.path.join(GRAMMAR, "src"), os.path.join(g, "src"), ignore=shutil.ignore_patterns("parser.c", "grammar.json", "node-types.json", "tree_sitter"))
    env = dict(os.environ, HOME=os.path.join(work, "home"), XDG_CONFIG_HOME=os.path.join(work, "cfg"),
               XDG_CACHE_HOME=os.path.join(work, "cache"), XDG_DATA_HOME=os.path.join(work, "data"), XDG_STATE_HOME=os.path.join(work, "state"))
    os.makedirs(env["HOME"])

    r = run(["tree-sitter", "generate"], cwd=g, env=env)
    check("tree-sitter generate succeeds with no conflict warning", r.returncode == 0 and "unnecessary conflicts" not in r.stderr, clean(r.stderr))
    r = run(["tree-sitter", "test"], cwd=g, env=env)
    check("tree-sitter test: the corpus passes", r.returncode == 0 and "failed parses: 0" in r.stdout, r.stdout[-600:] + r.stderr[-300:])
    cases = re.search(r"Total parses: (\d+)", r.stdout)
    check("the corpus has a case for each part of the language", cases is not None and int(cases.group(1)) >= 40, cases and cases.group(1))

    def errors(paths):
        bad = []
        for p in paths:
            o = run(["tree-sitter", "parse", p], cwd=g, env=env)
            if "ERROR" in o.stdout or "MISSING" in o.stdout or o.returncode != 0:
                bad.append(os.path.relpath(p, ROOT))
        return bad

    examples = sorted(glob.glob(os.path.join(ROOT, "examples/**/*.dksh"), recursive=True))
    spec = sorted(p for p in glob.glob(os.path.join(ROOT, "tests/spec/*.dksh")) if os.path.basename(p) not in INVALID | OUTSIDE_GRAMMAR)
    wrong = [p for p in glob.glob(os.path.join(ROOT, "tests/spec/*.dksh")) if os.path.basename(p) in INVALID]
    check(f"tree-sitter parses the {len(examples)} examples without an error node", not errors(examples), errors(examples))
    check(f"tree-sitter parses the {len(spec)} spec scripts without an error node", not errors(spec), errors(spec))
    check("tree-sitter finds the error in a script that is wrong on purpose", len(errors(wrong)) == len(wrong) and len(wrong) > 0, errors(wrong))

    blocks_dir = os.path.join(work, "blocks")
    os.makedirs(blocks_dir)
    count = 0
    docs = ["README.md"] + sorted(glob.glob(os.path.join(ROOT, "docs/*.md"))) + sorted(glob.glob(os.path.join(ROOT, "docs/manpages/*.md")))
    for path in docs:
        path = path if os.path.isabs(path) else os.path.join(ROOT, path)
        with open(path, encoding="utf-8") as f:
            for i, b in enumerate(re.findall(r"^```dksh\n(.*?)^```", f.read(), re.S | re.M)):
                with open(os.path.join(blocks_dir, f"{count}.dksh"), "w", encoding="utf-8") as o:
                    o.write(b)
                count += 1
    bad = errors(sorted(glob.glob(os.path.join(blocks_dir, "*.dksh"))))
    check(f"tree-sitter parses the {count} dksh blocks of the documents without an error node", count > 50 and not bad, bad)

    # every query loads against the grammar, and the captures name what they should
    for q in ("highlights", "indents", "folds", "locals", "injections"):
        o = run(["tree-sitter", "query", os.path.join(GRAMMAR, "queries", q + ".scm"), os.path.join(ROOT, "examples/tetris/tetris.dksh")], cwd=g, env=env)
        check(f"tree-sitter query: {q}.scm loads", o.returncode == 0 and "error" not in (o.stderr + o.stdout).lower().split("\n")[0], clean(o.stderr)[:300])

    so = os.path.join(work, "dksh.so")
    r = run(["tree-sitter", "build", "-o", so], cwd=g, env=env)
    check("tree-sitter build compiles the parser and the scanner", r.returncode == 0 and os.path.exists(so), clean(r.stderr))

    # ---- Neovim, headless, with temporary XDG directories
    sample = '''#!/usr/bin/env dksh
# a comment
const LIMIT = 0x1f
class Dog extends Animal {
    var name = "rex"
    fn speak(a, ...rest) { return "hi ${name}\\n" }
}
fn main() {
    if (x in xs) { print('one') } else { try { run() } catch (e) { print(e) } }
    for (i in 0..3) { yield i }
    var r = items |> where(.age > 30) |> map(x => x * 2) |> count()
    ls -la /tmp > out.txt
    var v = a orelse null
    var ok = true && !false
    cd /tmp
    var p = path.join(a, len(xs))
}
'''
    src = os.path.join(work, "sample")
    with open(src, "w", encoding="utf-8") as f:
        f.write(sample)
    out = os.path.join(work, "out.json")
    lua = os.path.join(work, "check.lua")
    with open(lua, "w", encoding="utf-8") as f:
        f.write(f'''
vim.opt.runtimepath:prepend({json.dumps(os.path.join(ROOT, "editors/vim"))})
vim.cmd("filetype on")
local result = {{}}
local ok, err = pcall(vim.treesitter.language.add, "dksh", {{ path = {json.dumps(so)} }})
result.loaded = ok and true or tostring(err)
vim.cmd("edit {src}")
result.filetype = vim.bo.filetype
vim.bo.filetype = "dksh"
local queries = {{}}
for _, name in ipairs({{ "highlights", "indents", "folds", "locals", "injections" }}) do
  local text = table.concat(vim.fn.readfile({json.dumps(os.path.join(GRAMMAR, "queries"))} .. "/" .. name .. ".scm"), "\\n")
  local qok, q = pcall(vim.treesitter.query.parse, "dksh", text)
  queries[name] = qok and true or tostring(q)
  if name == "highlights" and qok then result.query = q end
end
result.queries = queries
local caps = {{}}
if result.query then
  local parser = vim.treesitter.get_parser(0, "dksh")
  local tree = parser:parse()[1]
  for id, node in result.query:iter_captures(tree:root(), 0) do
    local text = vim.treesitter.get_node_text(node, 0)
    caps[#caps + 1] = {{ result.query.captures[id], text }}
  end
  result.root_error = tree:root():has_error()
end
result.query = nil
result.captures = caps
vim.fn.writefile({{ vim.json.encode(result) }}, {json.dumps(out)})
vim.cmd("qa!")
''')
    r = run(["nvim", "--headless", "-u", "NONE", "-i", "NONE", "-n", "-l", lua], env=env)
    if not os.path.exists(out):
        check("Neovim ran the check", False, (r.stdout + r.stderr)[-500:])
    else:
        with open(out, encoding="utf-8") as f:
            res = json.load(f)
        check("Neovim loads the compiled parser (vim.treesitter.language.add)", res.get("loaded") is True, res.get("loaded"))
        check("Neovim detects the filetype of a script that names dksh in its first line", res.get("filetype") == "dksh", res.get("filetype"))
        for name, state in res.get("queries", {}).items():
            check(f"Neovim parses queries/{name}.scm without errors", state is True, state)
        check("the sample parses without an error node", res.get("root_error") is False, res.get("root_error"))
        caps = {(c, t) for c, t in res.get("captures", [])}

        def got(capture, text):
            check(f"highlights: {text!r} is @{capture}", (capture, text) in caps,
                  sorted(c for c, t in caps if t == text))

        for capture, text in [
            ("comment", "# a comment"), ("keyword", "const"), ("keyword", "class"), ("keyword", "extends"), ("keyword", "var"),
            ("keyword.function", "fn"), ("keyword.return", "return"), ("keyword.return", "yield"),
            ("keyword.conditional", "if"), ("keyword.conditional", "else"), ("keyword.repeat", "for"),
            ("keyword.exception", "try"), ("keyword.exception", "catch"), ("keyword.operator", "in"), ("keyword.operator", "orelse"),
            ("number", "0x1f"), ("string", '"rex"'), ("boolean", "true"), ("boolean", "false"), ("constant.builtin", "null"),
            ("escape_sequence" if False else "string.escape", "\\n"), ("operator", "|>"), ("operator", "=>"), ("operator", ".."),
            ("operator", "&&"), ("operator", "!"), ("operator", ">"), ("operator", "*"),
            ("function", "main"), ("function", "speak"), ("function.builtin", "where"), ("function.builtin", "map"),
            ("function.builtin", "count"), ("function.call", "print"), ("function.call", "ls"), ("function.builtin", "cd"), ("function.builtin", "len"), ("module.builtin", "path"),
            ("type", "Dog"), ("type", "Animal"), ("variable.parameter", "a"), ("variable.parameter", "rest"),
            ("punctuation.bracket", "{"), ("punctuation.delimiter", ","),
        ]:
            got(capture, text)

print(f"\ntree-sitter tests: {len(failures)} failed")
sys.exit(1 if failures else 0)
