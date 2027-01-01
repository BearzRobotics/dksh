#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The Pygments lexer of editors/pygments, against the language.

Usage: pygments_lexer.py [extra-script-dir ...]

  1. the word lists of dksh_lexer.py are the compiler's (gen.py --check);
  2. every keyword, command, function, library function, stage, field and method
     the compiler knows gets the token type it should, in the place it is used;
  3. every script of the repository (examples, tests, the .dksh files elsewhere)
     and every dksh block of the documents lexes with no Error token, and the
     tokens joined give back the text;
  4. the forms of the language that matter get their token: the structured pipe,
     interpolation, the regular-expression literals, the number forms, the
     redirections, the hashbang.

Directories named on the command line (or in DKSH_LEXER_CORPUS, separated by
colons) are lexed too: a project that writes dksh can add its own scripts.

Skipped, with a message, when Pygments 2.19 or later is not installed.
"""
import glob
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HERE = os.path.join(ROOT, "editors", "pygments")
failures = []


def check(name, ok, detail=None):
    if not ok:
        failures.append(name)
        print("FAIL", name, "" if detail is None else str(detail)[:700])


try:
    import pygments
    from pygments.token import Error, Token
except ImportError:
    print("Pygments tests skipped: the pygments module is not installed here")
    sys.exit(0)
major, minor = (int(x) for x in re.findall(r"\d+", pygments.__version__)[:2])
if (major, minor) < (2, 19):
    print("Pygments tests skipped: Pygments %s is older than 2.19" % pygments.__version__)
    sys.exit(0)

sys.path.insert(0, HERE)
import dksh_lexer
from dksh_lexer import DkshLexer

lexer = DkshLexer()


def read(path):
    with open(os.path.join(ROOT, path), encoding="utf-8") as f:
        return f.read()


def lex(text):
    return [(t, v) for t, v in lexer.get_tokens(text) if v.strip()]


def kind(text, word, want, within=None):
    """The token type of `word` in `text` is `want` (or a sub-type of it)."""
    got = [t for t, v in lex(text) if v == word]
    return bool(got) and all(t in want for t in got), got


# ------------------------------------------------------------ what the compiler knows
H = {}
for n, k in re.findall(r'\.\{ \.name = "((?:[^"\\]|\\.)*)", \.kind = \.(\w+)', read("src/helpdata.zig")):
    H.setdefault(k, []).append(n)
KEYWORDS = re.findall(r'"(\w+)"', re.search(r"pub const keywords = \[_\]\[\]const u8\{(.*?)\};", read("src/parser.zig"), re.S).group(1))
COMMANDS = H.get("command", [])
FUNCTIONS = sorted({f for f in H.get("function", []) if "." not in f} | set(H.get("form", [])))
STAGES = H.get("stage", [])
GROUPS = H.get("group", [])
MEMBERS = [f for f in H.get("function", []) if "." in f and f.split(".")[0] in GROUPS]
FIELDS = [f.split(".", 1)[1] for f in H.get("field", [])]
METHODS = [f.split(".", 1)[1] for f in H.get("method", [])]
check("helpdata.zig and parser.zig were read", len(COMMANDS) > 10 and len(FUNCTIONS) > 20 and len(STAGES) > 20
      and len(MEMBERS) > 100 and len(KEYWORDS) > 10, {k: len(v) for k, v in H.items()})

# ------------------------------------------------------------ 1. the lists are generated
check("the word lists of dksh_lexer.py are the compiler's (python3 editors/pygments/gen.py)",
      subprocess.run([sys.executable, os.path.join(HERE, "gen.py"), "--check"]).returncode == 0)
check("the lexer's lists equal the ones read here",
      dksh_lexer.KEYWORDS == KEYWORDS and dksh_lexer.COMMANDS == COMMANDS and dksh_lexer.FUNCTIONS == FUNCTIONS
      and dksh_lexer.STAGES == STAGES and sum(map(len, dksh_lexer.MODULES.values())) == len(MEMBERS))
check("the lexer declares the name, alias, file name and MIME type", lexer.name == "dksh" and lexer.aliases == ["dksh"]
      and lexer.filenames == ["*.dksh"] and lexer.mimetypes == ["text/x-dksh"])

# ------------------------------------------------------------ 2. every word gets its token type
T = Token
KW = (T.Keyword, T.Keyword.Declaration, T.Keyword.Namespace, T.Keyword.Constant)
SPECIAL_SNIPPET = {
    "else": "if (a) { b() } else { c() }",
    "in": "for (x in xs) { b() }",
    "extends": "class A extends B { }",
    "catch": "try { a() } catch (e) { b() }",
    "finally": "try { a() } finally { b() }",
    "as": 'import "./m" as m',
    "pub": "pub fn f() { }",
    "orelse": "var a = b orelse c",
    "test": 'test "name" { }',
}
for w in KEYWORDS + dksh_lexer.SPECIAL + dksh_lexer.LITERALS:
    snippet = SPECIAL_SNIPPET.get(w) or {
        "true": "var a = true", "false": "var a = false", "null": "var a = null",
        "var": "var a = 1", "const": "const a = 1", "fn": "fn f() { }", "class": "class A { }", "struct": "struct A { }",
        "enum": "enum A { }", "import": 'import "./m"', "return": "return 1", "yield": "yield 1", "if": "if (a) { b() }",
        "while": "while (a) { b() }", "for": "for (x in xs) { b() }", "switch": "switch (a) { }", "defer": "defer { a() }",
        "try": "try { a() } catch (e) { }", "subshell": "subshell { a() }", "break": "while (a) { break }",
        "continue": "while (a) { continue }",
    }.get(w, w + " (a)")
    ok, got = kind(snippet, w, KW)
    check(f"the keyword {w} is a Keyword in: {snippet}", ok, got)
for w in dksh_lexer.LITERALS:
    check(f"{w} is Keyword.Constant", kind("var a = " + w, w, (T.Keyword.Constant,))[0])
for w in COMMANDS:
    ok, got = kind(w + " x\n", w, (T.Name.Builtin,))
    check(f"the command {w} at a line start is Name.Builtin", ok, got)
    ok, got = kind("a && " + w + " x\n", w, (T.Name.Builtin,))
    check(f"the command {w} after && is Name.Builtin", ok, got)
check("a command word that is not built in is Name.Function", kind("make -j4 all\n", "make", (T.Name.Function,))[0])
check("a command word used as a name later in a line is not a command", kind("git status\n", "status", (T.Text,))[0])
for w in FUNCTIONS:
    ok, got = kind("x = %s(1)\n" % w, w, (T.Name.Builtin,))
    check(f"the function {w}( is Name.Builtin", ok, got)
for g, ms in dksh_lexer.MODULES.items():
    for m in ms:
        ok, got = kind("var v = %s.%s(1)\n" % (g, m), m, (T.Name.Builtin,))
        check(f"the library function {g}.{m} is Name.Builtin", ok, got)
    check(f"the library {g} is Name.Builtin", not ms or kind("var v = %s.%s(1)\n" % (g, ms[0]), g, (T.Name.Builtin,))[0])
for w in STAGES:
    ok, got = kind("xs |> %s(1)\n" % w, w, (T.Name.Builtin,))
    check(f"the stage {w} after |> is Name.Builtin", ok, got)
check("a stage the compiler does not know is Name.Function", kind("xs |> mine(1)\n", "mine", (T.Name.Function,))[0])
for f in FIELDS + METHODS:
    ok, got = kind("var v = t.%s\n" % f, f, (T.Name.Property,))
    check(f"the member .{f} is Name.Property", ok, got)
for w in dksh_lexer.PSEUDO:
    check(f"{w} is Name.Builtin.Pseudo", kind("var v = %s.x\n" % w, w, (T.Name.Builtin.Pseudo,))[0])

# ------------------------------------------------------------ 3. the corpus has no Error token
SKIP = {"zig-pkg", ".git", "zig-out", ".zig-cache", "node_modules"}
scripts = []
for dirpath, dirs, files in os.walk(ROOT):
    dirs[:] = [d for d in dirs if d not in SKIP]
    scripts += [os.path.join(dirpath, f) for f in files if f.endswith(".dksh")]
extra = sys.argv[1:] + [p for p in os.environ.get("DKSH_LEXER_CORPUS", "").split(":") if p]
for d in extra:
    for dirpath, dirs, files in os.walk(d):
        dirs[:] = [x for x in dirs if x not in SKIP]
        scripts += [os.path.join(dirpath, f) for f in files if f.endswith(".dksh")]
scripts = sorted(set(scripts))
check("the corpus has scripts to lex", len(scripts) > 100, len(scripts))


def errors_in(text):
    toks = list(lexer.get_tokens(text))
    bad = []
    line = 1
    for t, v in toks:
        if t is Error:
            bad.append("line %d: %r" % (line, v))
        line += v.count("\n")
    return bad, "".join(v for _, v in toks)


# scripts that are wrong on purpose (an unterminated string, a bad escape): the lexer may report them
INVALID = {"err_bad_escape.dksh", "err_slice_assign.dksh", "err_syntax_unclosed.dksh",
           "err_escape_hex_digits.dksh", "err_escape_hex_short.dksh",
          "err_backtick.dksh"}
bad_files = {}
for path in scripts:
    if os.path.basename(path) in INVALID:
        continue
    with open(path, encoding="utf-8", errors="replace") as f:
        text = f.read().lstrip("\ufeff")  # Pygments drops a byte order mark itself
    bad, joined = errors_in(text)
    if bad:
        bad_files[os.path.relpath(path, ROOT)] = bad[:3]
    elif joined != text.replace("\r\n", "\n") and joined.rstrip("\n") != text.rstrip("\n"):
        bad_files[os.path.relpath(path, ROOT)] = ["the tokens do not give back the text"]
check(f"{len(scripts)} scripts lex with no Error token", not bad_files, bad_files)

blocks = []
docs = ["README.md"] + sorted(glob.glob(os.path.join(ROOT, "docs/*.md"))) + sorted(glob.glob(os.path.join(ROOT, "docs/manpages/*.md")))
for path in docs:
    path = path if os.path.isabs(path) else os.path.join(ROOT, path)
    for i, b in enumerate(re.findall(r"^```dksh[^\n]*\n(.*?)^```", open(path, encoding="utf-8").read(), re.S | re.M)):
        blocks.append((os.path.relpath(path, ROOT), i, b))
bad_blocks = {}
for path, i, b in blocks:
    bad, _ = errors_in(b)
    if bad:
        bad_blocks["%s #%d" % (path, i)] = bad[:3]
check(f"{len(blocks)} dksh blocks of the documents lex with no Error token", len(blocks) > 50 and not bad_blocks, bad_blocks)

# ------------------------------------------------------------ 4. the forms of the language
def types(text):
    return [(t, v) for t, v in lex(text)]


def has(text, token, value):
    return any(t in (token,) and v == value for t, v in lex(text))


check("a hashbang is Comment.Hashbang", has("#!/usr/bin/dksh\nx\n", T.Comment.Hashbang, "#!/usr/bin/dksh"))
check("# starts a comment at a word start", has("a # note\n", T.Comment.Single, "# note"))
check("# inside a word is not a comment", not any(t is T.Comment.Single for t, _ in lex("echo a#b\n")))
check("|> is an Operator", has("xs |> count()\n", T.Operator, "|>"))
check("=> is an Operator", has("var f = x => x\n", T.Operator, "=>"))
check(".. is an Operator", has("for (i in 0..3) { }\n", T.Operator, ".."))
check("${ } is String.Interpol", has('print("a ${b} c")\n', T.String.Interpol, "${") and has('print("a ${b} c")\n', T.String.Interpol, "}"))
check("$name in a string is String.Interpol", has('print("a $b c")\n', T.String.Interpol, "$b"))
check("$( ) in a string is String.Interpol", has('print("a $(pwd) c")\n', T.String.Interpol, "$("))
check("a format after : in ${ } is String.Interpol", has('print("${x:.2f}")\n', T.String.Interpol, ".2f"))
check("an escape is String.Escape", has('print("a\\n")\n', T.String.Escape, "\\n"))
check("a single-quoted string is raw String.Single", has("print('a ${b}')\n", T.String.Single, "'a ${b}'"))
check("a triple-quoted string spans lines", [v for t, v in lex('var s = """a\n${b}\nc"""\n') if t is T.String.Interpol] == ["${", "}"])
check("regex('...') is String.Regex", has("var r = regex('^\\d+$')\n", T.String.Regex, "'^\\d+$'"))
check("the right side of =~ is String.Regex", has("if (a =~ '^x') { }\n", T.String.Regex, "'^x'"))
check("a $variable is Name.Variable", has("echo $dest\n", T.Name.Variable, "$dest"))
check("@name splices and is Name.Variable", has("ls @files\n", T.Name.Variable, "@files"))
check("env.NAME is Name.Builtin.Pseudo and Name.Variable", has("var h = env.HOME\n", T.Name.Builtin.Pseudo, "env") and has("var h = env.HOME\n", T.Name.Variable, "HOME"))
check("a redirection is an Operator", has("ls 2>&1 > out\n", T.Operator, "2>&1") and has("ls >> out\n", T.Operator, ">>"))
check("an option is Name.Attribute", has("ls -la --color=auto\n", T.Name.Attribute, "-la") and has("ls --color=auto\n", T.Name.Attribute, "--color"))
for text, tok, v in (("0x1f", T.Number.Hex, "0x1f"), ("0o17", T.Number.Oct, "0o17"), ("0b101", T.Number.Bin, "0b101"),
                     ("1_000", T.Number.Integer, "1_000"), ("3.14", T.Number.Float, "3.14"), ("1e9", T.Number.Float, "1e9"),
                     ("2.5e-3", T.Number.Float, "2.5e-3")):
    check(f"{text} is {tok}", has("var n = %s\n" % text, tok, v))
check("fn names the function", has("fn backup(a) { }\n", T.Name.Function, "backup"))
check("class names the class", has("class Dog extends Animal { }\n", T.Name.Class, "Dog") and has("class Dog extends Animal { }\n", T.Name.Class, "Animal"))
check("a call of your own function is Name.Function", has("backup(d)\n", T.Name.Function, "backup"))
check("a statement that is an assignment is not a command", not any(t is T.Name.Function for t, _ in lex("count = 1\ncount += 2\n")))
check("a statement that is a call is not a command word", has("print(1)\n", T.Name.Builtin, "print"))
check("var after a pipe line is still a declaration", has("ls |> count()\nvar a = 1\n", T.Keyword.Declaration, "var"))
# the lexer never raises, and gives the text back exactly, whatever it is given
import random
exact = DkshLexer(stripnl=False, ensurenl=False)
random.seed(7)
alphabet = list("abc xyz${}()[]\"'\\|>&;#=-.,:@~/0123456789\t\n") + ["fn ", "var ", "|> ", "${", '"""', "regex(", "if ("]
broken = []
for _ in range(500):
    junk = "".join(random.choice(alphabet) for _ in range(random.randint(0, 80)))
    try:
        if "".join(v for _, v in exact.get_tokens(junk)) != junk:
            broken.append(junk)
    except Exception as e:  # noqa: BLE001
        broken.append((junk, repr(e)))
check("the lexer gives random text back exactly and never raises", not broken, broken[:3])

if failures:
    print(f"{len(failures)} Pygments check(s) failed")
    sys.exit(1)
print("Pygments lexer checks passed")
