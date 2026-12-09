#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The documents must agree with the shell.

usage: tests/docs.py path/to/dksh

Checks that the examples parse, that the guide's examples print what their
comments say (run only inside a bwrap sandbox, otherwise skipped), that the
grammar's productions are accepted, and that names, versions and links match.
"""
import json, os, re, shutil, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DKSH = os.path.abspath(sys.argv[1])
failures = []


def fail(message):
    failures.append(message)


def read(name):
    with open(os.path.join(ROOT, name), encoding="utf-8") as f:
        return f.read()


def check(code):
    return subprocess.run([DKSH, "-n", "-c", code], capture_output=True, text=True, timeout=30, cwd="/")


def fenced(text, language):
    """(line, body) of each ```language block."""
    lines, i = text.split("\n"), 0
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
        if m.group(2) == language:
            yield start + 1, "\n".join(body) + "\n"


# ---- the guide ----------------------------------------------------------

# Examples that need something a test cannot give, by text they contain.
NOT_RUN = [
    "tar -czf",               # writes under /mnt
    "names.txt",              # files that are not there
    "app.toml",
    "read_next_job",          # stands for the reader's own command
    "cmd1",
    "mount",                  # needs root
    "time.format(\"%A",       # shows the day it was written
    "term.expandPrompt('\\u", # shows a made-up user and host
    "usage: rotate.dksh",     # wants arguments
]
# Comments that describe the output instead of quoting it.
PROSE = [
    "function call: print(7)", "0 1 2", "three match maps", "terminal title",
]


def sandbox():
    if not shutil.which("bwrap"):
        return None
    base = ["bwrap", "--ro-bind", "/", "/", "--tmpfs", "/tmp", "--tmpfs", "/home",
            "--tmpfs", "/mnt", "--tmpfs", "/var/tmp", "--dev", "/dev", "--proc", "/proc",
            "--unshare-all", "--die-with-parent", "--clearenv"]
    for name, value in [("PATH", "/usr/bin:/bin"), ("HOME", "/home/u"), ("USER", "u"),
                        ("LANG", "C.UTF-8"), ("NO_COLOR", "1")]:
        base += ["--setenv", name, value]
    probe = subprocess.run(base + ["true"], capture_output=True)
    return base if probe.returncode == 0 else None


def guide():
    box = sandbox()
    if box is None:
        print("docs: no usable bwrap, so the guide's examples are checked but not run")
    module = ""
    count = 0
    for line, code in fenced(read("docs/language.md"), "dksh"):
        count += 1
        r = check(code)
        if r.returncode:
            fail(f"docs/language.md:{line}: does not parse: {r.stderr.splitlines()[0]}")
            continue
        if re.search(r"^pub ", code, re.M):
            module = code
        if box is None or any(s in code for s in NOT_RUN):
            continue
        with tempfile.NamedTemporaryFile("w") as source, tempfile.NamedTemporaryFile("w") as lib:
            source.write(code)
            source.flush()
            lib.write(module)
            lib.flush()
            # The binary and the files are bound again: /tmp and /home are hidden.
            command = box + ["--ro-bind", DKSH, "/tmp/bin/dksh",
                             "--ro-bind", source.name, "/tmp/w/ex.dksh",
                             "--ro-bind", lib.name, "/tmp/w/lib/disks.dksh",
                             "--chdir", "/tmp/w", "/tmp/bin/dksh", "ex.dksh"]
            try:
                p = subprocess.run(command, capture_output=True, text=True, errors="replace",
                                   timeout=20, stdin=subprocess.DEVNULL)
            except subprocess.TimeoutExpired:
                fail(f"docs/language.md:{line}: did not finish")
                continue
        if p.returncode and p.stderr:
            fail(f"docs/language.md:{line}: status {p.returncode}: {p.stderr.splitlines()[0]}")
        position = 0
        for statement in code.split("\n"):
            m = re.match(r"^\s*printf?\(.*\)\s+#\s?(.*)$", statement)
            if not m or any(m.group(1).startswith(s) for s in PROSE):
                continue
            want = re.split(r"\s{2,}\(|\s{3,}", m.group(1))[0].strip()
            found = p.stdout.find(want, position)
            if found < 0:
                fail(f"docs/language.md:{line}: output lacks `{want}`")
            else:
                position = found + len(want)
    if count < 50:
        fail(f"docs/language.md: only {count} dksh blocks found")


# ---- other examples ------------------------------------------------------

def man_blocks():
    text = read("docs/dksh.1")
    for m in re.finditer(r"^\.nf\n(.*?)^\.fi", text, re.S | re.M):
        code = m.group(1).replace(r"\e", "\0").replace(r"\-", "-").replace(r"\&", "")
        code = code.replace(r"\(aq", "'").replace("\0", "\\")
        code = "\n".join(l for l in code.split("\n") if l not in (".RS 4", ".RE"))
        yield text[:m.start()].count("\n") + 1, code


def other_examples():
    # Shell transcripts, error output and JSON, not dksh programs.
    not_dksh = ("$ ", "> ", "error: ", "{\"", "sudo ")
    for line, code in man_blocks():
        if code.startswith(not_dksh):
            continue
        r = check(code)
        # Fragments may use names they do not declare, and nothing else.
        codes = re.findall(r"^error(?:\[(E\d+)\])?:", r.stderr, re.M)
        if r.returncode and any(c not in ("E0001", "E0003") for c in codes):
            fail(f"docs/dksh.1:{line}: does not parse: {r.stderr.splitlines()[0]}")
    page = read("docs/manpages/dksh-terminal.md")
    section = page.split("# EXAMPLES", 1)[1].split("\n# ", 1)[0]
    code = "".join(l[4:] + "\n" for l in section.split("\n") if l.startswith("    ") or not l)
    r = check(code)
    if r.returncode:
        fail(f"docs/manpages/dksh-terminal.md: examples do not parse: {r.stderr}")
    listed = read("examples/README.md")
    for name in sorted(os.listdir(os.path.join(ROOT, "examples"))):
        if not name.endswith(".dksh"):
            continue
        if f"`{name}`" not in listed:
            fail(f"examples/README.md: {name} is not listed")
        r = subprocess.run([DKSH, "-n", os.path.join(ROOT, "examples", name)], capture_output=True, text=True)
        if r.returncode:
            fail(f"examples/{name}: {r.stderr}")


# ---- grammar --------------------------------------------------------------

def one(text):
    return [text]


# At least one accepted program for every production of docs/grammar.ebnf.
GRAMMAR = {
    "program": ["", "\n;\necho a;;\necho b\n"],
    "terminator": ["echo a; echo b\necho c", "if (true) { } echo a"],
    "statement": ["for (i in 0..2) { break }", "a: while (true) { continue :a }"],
    "pubDecl": ["pub const a = 1", "pub const [a, b] = [1, 2]", "pub fn f() {}", "pub class C {}", "pub enum E { a }"],
    "constDecl": one("const a = 1"),
    "varDecl": one("var a = 1"),
    "unpack": one("var [a, _] = [1, 2]\nconst [b] = [1]"),
    "assignment": one("var a = 1\na = 2\na += 1\na -= 1\na *= 2\na /= 2\na %= 2\na &= 1\na |= 1\na ^= 1\na <<= 1\na >>= 1\na++\na--"),
    "lvalue": one("var a = [{b: [1]}]\na[0].b[0] = 2"),
    "callStmt": ["print()", "print(\"a\", 1)", "json.stringify(1)", "fn f() { return fn() {} }\nf()()"],
    "chainStmt": ["var x = [1]\n$x |> count", "ls |> count > /dev/null", "var x = [1]\n$x\n  |> count >> out", "print(\"a\") |> count"],
    "chainSource": ["var m = {a: [1]}\n$m.a |> count", "ls | sort |> count"],
    "pipeTail": one("ls |> first(1) |> count"),
    "stage": ["ls |> command sort | uniq", "ls |> where(.name != \"\")", "fn f(x, a) { return x }\nvar y = [1]\n$y |> f(2)"],
    "programStage": ["ls |> sort -r", "ls |> /bin/cat", "ls |> ./x", "ls |> cat", "ls |> head +2"],
    "stageName": [],  # filled from the grammar below
    "stageArgs": one("ls |> select(\"name\", \"size\")"),
    "stageArg": one("ls |> sortBy(.size)"),
    "subst": ["echo $(ls)", "var a = $(ls |> count)", "echo $(echo a && echo b)"],
    "group": [],  # filled from the grammar below
    "ifStmt": ["if (true) { } else if false { } else { }", "if grep -q a b { }"],
    "loop": one("l: for (;;) { break :l }"),
    "whileStmt": ["while (false) { }", "while false { }"],
    "condition": one("if test -d x && true { }"),
    "forStmt": ["for (x in [1]) { }", "for (i in 0..3) { }", "for (var i = 0; i < 1; i++) { }",
                "var i = 0\nfor (i = 0; ; i += 1) { break }", "for (;; print(1)) { break }"],
    "fnDecl": one("fn f() {}"),
    "params": one("fn f(a, b = 1, ...c) {}"),
    "restParam": one("fn f(...c) {}"),
    "param": one("fn f(a = [1]) {}"),
    "classDecl": one("class A {}\nclass B extends A { var x = 1\n fn f() {} }"),
    "classMember": one("class A { var x = 1; var y = 2 }"),
    "returnStmt": one("fn f() { return }\nfn g() { return 1 }"),
    "testBlock": ["test \"a b\" {\n assert(true)\n}", "test 'x' { }", "test -d x"],
    "yieldStmt": one("fn f() { yield 1 }"),
    "tryStmt": ["try { } catch (e) { }", "try { } finally { }", "try { } catch (e: FileError) { } catch (e) { } finally { }"],
    "catch": one("try { } catch (e: CommandError) { }"),
    "deferStmt": one("var a = 1\ndefer { }\ndefer a = 2\ndefer print(a)\ndefer echo a && true"),
    "enumDecl": ["enum E { a, b }", "enum F {\n a\n b,\n}"],
    "switch": ["switch (1) { 1 => { } else => { } }", "var a = switch (1) { 1 => \"a\", else => \"b\" }"],
    "arm": one("switch (1) { 1, 2 => print(1)\n else => { } }"),
    "pattern": ["enum E { a, b }\nswitch (E.a) { .a => { }, .b => { } }", "switch (5) { 1..3 => { }, else => { } }"],
    "subshellStmt": one("subshell { cd /tmp }"),
    "importStmt": one("import \"lib/x\" as x"),
    "block": one("if (true) {\n;;\n echo a; }"),
    "commandList": one("a && b || c &"),
    "pipeline": one("! a | b | c"),
    "command": ["FOO=1 BAR= env", "> out", "echo a > out b"],
    "assignWord": one("A=1 B=\"x y\" env"),
    "redirect": one("a > f >> g < h 2> i 2>> j &> k <<< l 2>&1"),
    "word": one("echo a'b'\"c\"d"),
    "wordPart": one("var l = [1]\nvar m = {a: 1}\necho $m.a ${1 + 1} $(ls) @(ls) @l ~ ~root/x *.zig ?[ab]"),
    "expr": one("var a = 1 + 2"),
    "ternary": one("var a = true ? 1 : false ? 2 : 3"),
    "binary": one("var a = 1 + 2 * 3"),
    "binop": one("var a = false || true && 1 == 1 && 1 != 2 && \"a\" =~ \"a\" && \"a\" !~ \"b\" && 1 < 2 && 1 <= 2 && 2 > 1 && 2 >= 1 && 1 in [1]\n"
                 "var b = 1 | 2 & 3 ^ 4 << 1 >> 1 + 2 - 1 * 3 / 1 % 2\nvar c = null orelse 1"),
    "unary": one("var a = !true\nvar b = - - 1\nvar c = ~1"),
    "postfix": one("var a = [[1]]\nvar b = a[0][0..1]\nvar c = a[..1]\nvar d = a[0..]\nvar e = {f: fn() {}}\ne.f()"),
    "slice": one("var a = \"abc\"[1..2]"),
    "args": one("print(1, 2, 3)"),
    "primary": one("var a = [1, true, false, null, {}, (1), fn(x) { return x }, switch (1) { else => 1 }, $(ls), @(ls), status(ls -l), capture(ls)]"),
    "arrow": one("var f = x => x\nvar g = (a, b = 1) => a\nvar h = () => {a: 1}"),
    "mapEntry": one("var a = {k: 1, \"s t\": 2, 1 + 1: 3}"),
    "number": one("var a = 1\nvar b = 1.5"),
    "int": one("var a = 1_000 + 0x1F_f + 0o7_5 + 0b1_0"),
    "float": one("var a = 1.5\nvar b = 1.5e-3\nvar c = 1e3"),
    "string": one("var a = \"x\"\nvar b = 'y'\nvar c = \"\"\"\n  z\n  \"\"\""),
    "dqPart": one("var n = 1\nprint(\"a $n ${n + 1} $(ls)\")"),
    "interp": one("var n = 1\necho ${n} ${n:3} \"${n:-3}\""),
    "format": one("print(\"${1:+05d} ${1.5: .2} ${\"a\":-4} ${1:#x}\")"),
    "type": one("print(\"${1:d}${1:i}${1:u}${1:x}${1:X}${1:o}${1:b}${1:f}${1:F}${1:e}${1:E}${1:g}${1:G}${1:a}${1:A}${65:c}${1:s}\")"),
    "escape": one(r'print("\n\t\r\0\e\\\"\$\u{263A}")'),
    "name": one("var _a1 = 1"),
    "exprPipe": ["var a = [1] |> count", "print([1] |> count)"],
}
REJECTED = [
    "var a", "x = 1", "fn f(...a, b) {}", "try { }", "yield 1", "if (true) { pub const a = 1 }",
    "switch (1) { else => { } 1 => { } }", "import x as y", "print(\"\\q\")", "enum E { }",
    "var a = {a}", "a | | b", "class A { const x = 1 }",
]


def grammar():
    text = re.sub(r"\(\*.*?\*\)", "", read("docs/grammar.ebnf"), flags=re.S)
    rules = dict(re.findall(r"^(\w+)\s*=\s*(.*?);[ \t]*$", text, re.S | re.M))
    names = re.findall(r"^(\w+)\s*=", text, re.M)
    for name in set(names):
        if names.count(name) > 1:
            fail(f"grammar: {name} is defined twice")
        if name not in GRAMMAR:
            fail(f"grammar: no case in tests/docs.py for {name}")
    for name in GRAMMAR:
        if name not in names:
            fail(f"grammar: production {name} is gone, but tests/docs.py has a case")
    stages = re.findall(r"\"(\w+)\"", rules["stageName"])
    groups = re.findall(r"\"(\w+)\"", rules["group"])
    GRAMMAR["stageName"] = [f"ls |> {s}" for s in stages]
    GRAMMAR["group"] = [f"{g}.x()" for g in groups]
    for name, cases in GRAMMAR.items():
        for code in cases:
            r = check(code)
            # A group's made-up member is refused by name, not by syntax.
            if r.returncode and not (name == "group" and "expected" not in r.stderr):
                fail(f"grammar: {name}: {code!r} is refused: {r.stderr.splitlines()[0]}")
    for code in REJECTED:
        if not check(code).returncode:
            fail(f"grammar: {code!r} is accepted")

    out = subprocess.run([DKSH, "-c", "help --json"], capture_output=True, text=True, timeout=30).stdout
    entries = [json.loads(l) for l in out.splitlines()]
    real = {e["name"] for e in entries if e["kind"] == "stage"}
    if real != set(stages):
        fail(f"grammar: stages differ from the shell: {sorted(real ^ set(stages))}")
    real = {e["name"] for e in entries if e["kind"] == "group"}
    if real != set(groups):
        fail(f"grammar: groups differ from the shell: {sorted(real ^ set(groups))}")

    spec = read("SPEC.md")
    library = spec[spec.index("### 7.2"):spec.index("### 7.3")]
    for e in entries:
        if e["kind"] == "function" and e["name"].split(".")[-1] not in library:
            fail(f"SPEC.md 7.2 does not name {e['name']}")


# ---- names, versions, links ----------------------------------------------

def facts():
    version = re.search(r"\.version = \"([^\"]+)\"", read("build.zig.zon")).group(1)
    out = subprocess.run([DKSH, "--version"], capture_output=True, text=True).stdout.strip()
    if out != f"dksh {version}":
        fail(f"--version says {out!r}, build.zig.zon {version}")
    if f"/v{version}/dksh-{version}.tar.gz" not in read("README.md"):
        fail(f"README.md: the fetch address is not for {version}")
    if f"\"dksh {version}\"" not in read("docs/dksh.1"):
        fail(f"docs/dksh.1: the .TH line is not for {version}")

    usage = subprocess.run([DKSH, "--help"], capture_output=True, text=True).stdout
    man = read("docs/dksh.1").replace("\\", "")
    guide_text = read("docs/language.md")
    for option in set(re.findall(r"^  (-[-\w]+)", usage, re.M)):
        if option not in man:
            fail(f"docs/dksh.1 does not mention {option}")
        if option not in guide_text:
            fail(f"docs/language.md does not mention {option}")

    if shutil.which("groff"):
        r = subprocess.run(["groff", "-man", "-Tutf8", "-ww", "-z", os.path.join(ROOT, "docs/dksh.1")],
                           capture_output=True, text=True)
        if r.stderr:
            fail(f"docs/dksh.1: groff: {r.stderr}")

    pages = ["README.md", "SPEC.md", "CHANGELOG.md", "examples/README.md",
             "editors/README.md", "editors/msedit/README.md"]
    for folder, _, files in os.walk(os.path.join(ROOT, "docs")):
        pages += [os.path.relpath(os.path.join(folder, f), ROOT) for f in files
                  if f.endswith(".md") and f != "template.md"]
    for page in pages:
        text = re.sub(r"^```.*?^```", "", read(page), flags=re.S | re.M)
        anchors = {re.sub(r"[^\w\- ]", "", h.lower()).replace(" ", "-")
                   for h in re.findall(r"^#+ (.*)$", text, re.M)}
        for target in re.findall(r"\]\(([^)\s]+)\)", text):
            if re.match(r"[a-z]+:", target):
                continue
            path, _, anchor = target.partition("#")
            if path:
                if not os.path.exists(os.path.join(ROOT, os.path.dirname(page), path)):
                    fail(f"{page}: broken link {target}")
            elif anchor not in anchors:
                fail(f"{page}: no heading for #{anchor}")

    # The patch for Microsoft Edit must be the one its sources give.
    source = os.path.join(ROOT, "editors/msedit")
    if os.path.isdir(source):
        with tempfile.TemporaryDirectory() as work:
            for name in ("dksh.lsh", "dksh.dksh", "make-patch.sh"):
                shutil.copy(os.path.join(source, name), work)
            subprocess.run(["sh", os.path.join(work, "make-patch.sh")], check=True)
            with open(os.path.join(work, "dksh-syntax.patch"), encoding="utf-8") as f:
                if f.read() != read("editors/msedit/dksh-syntax.patch"):
                    fail("editors/msedit/dksh-syntax.patch is stale; run make-patch.sh")


guide()
other_examples()
grammar()
facts()
for failure in failures:
    print("FAIL", failure)
print(f"docs: {len(failures)} failed")
sys.exit(1 if failures else 0)
