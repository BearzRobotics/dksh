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
            helper = os.path.join(ROOT, "zig-out/usr/bin/dksh-ffi")
            more = ["--ro-bind", helper, "/tmp/bin/dksh-ffi"] if os.path.exists(helper) else []
            command = box + more + ["--ro-bind", DKSH, "/tmp/bin/dksh",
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


# ---- runnable examples ----------------------------------------------------
#
# In docs/shell.md, docs/advanced-scripting.md and docs/design.md a fenced block says what it is:
#
#   ```dksh            parsed and resolved (-n), nothing more
#   ```dksh run        run as a script; a following ```output block is its output
#   ```dksh file=a/b   written to that name for the blocks after it (and parsed);
#                      any kind (`sh`, `json`, `text`) may have file=, and `exec` makes it executable
#   ```sh run          run with `dksh` on PATH; a following ```output block is its output
#   ```... skip=WHY    not run (and not parsed): needs root, a terminal, the network...
#
# Output is standard output and standard error together. `status=N` after `run`
# says the example ends with that status (default 0). Files from `file=` blocks
# last until the next `##` heading. Without bwrap the blocks are only parsed.

RUNNABLE = ["docs/shell.md", "docs/advanced-scripting.md", "docs/design.md", "docs/ffi.md", "docs/llm.md"]
SKIPPED = []


def blocks(text):
    """(line, info, body) of every fenced block."""
    lines, i = text.split("\n"), 0
    while i < len(lines):
        m = re.match(r"^```(.*)$", lines[i])
        if not m:
            i += 1
            continue
        start, body = i, []
        i += 1
        while i < len(lines) and not lines[i].startswith("```"):
            body.append(lines[i])
            i += 1
        i += 1
        yield start + 1, m.group(1).strip(), "\n".join(body) + "\n", len(body)


def boxed(box, work, argv, timeout=30):
    helper = os.path.join(ROOT, "zig-out/usr/bin/dksh-ffi")
    more = ["--ro-bind", helper, "/tmp/bin/dksh-ffi"] if os.path.exists(helper) else []
    command = box + more + ["--ro-bind", DKSH, "/tmp/bin/dksh", "--bind", work, "/tmp/w",
                     "--setenv", "PATH", "/tmp/w/bin:/tmp/bin:/usr/bin:/bin",
                     "--setenv", "XDG_DATA_HOME", "/tmp/w/data", "--chdir", "/tmp/w"] + argv
    return subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                          errors="replace", timeout=timeout, stdin=subprocess.DEVNULL)


def runnable(page, record=False):
    text = read(page)
    replace = []
    box = sandbox()
    parsed = list(blocks(text))
    work = tempfile.mkdtemp()
    count = 0
    ran = 0
    heading = re.compile(r"^## ", re.M)
    lines = text.split("\n")
    for n, (line, info, body, _) in enumerate(parsed):
        words = info.split()
        kind = words[0] if words else ""
        if kind not in ("dksh", "sh", "json", "text"):
            continue
        attrs = dict(w.split("=", 1) if "=" in w else (w, "") for w in words[1:])
        where = f"{page}:{line}"
        count += 1
        if "skip" in attrs:
            SKIPPED.append(f"{where}: {attrs['skip'] or 'skipped'}")
            continue
        # A new `##` heading between the last block and this one clears the files.
        prefix = [l for l in lines[:line - 1] if heading.match(l)]
        if getattr(runnable, "mark", None) != (page, len(prefix)):
            runnable.mark = (page, len(prefix))
            shutil.rmtree(work, ignore_errors=True)
            os.makedirs(work)
        if "file" in attrs:
            target = os.path.join(work, attrs["file"])
            os.makedirs(os.path.dirname(target), exist_ok=True)
            with open(target, "w", encoding="utf-8") as f:
                f.write(body)
            if "exec" in attrs:
                os.chmod(target, 0o755)
            if kind == "json":
                try:
                    json.loads(body)
                except ValueError as e:
                    fail(f"{where}: bad JSON: {e}")
            elif kind == "dksh":
                r = check(body)
                if r.returncode:
                    fail(f"{where}: does not parse: {r.stderr.splitlines()[0] if r.stderr else r.returncode}")
            continue
        if kind in ("json", "text"):
            if kind == "json":
                try:
                    json.loads(body)
                except ValueError as e:
                    fail(f"{where}: bad JSON: {e}")
            continue
        if kind == "dksh" and "run" not in attrs:
            r = check(body)
            if r.returncode:
                fail(f"{where}: does not parse: {r.stderr.splitlines()[0] if r.stderr else r.returncode}")
            continue
        if "run" not in attrs:
            continue
        if box is None:
            if kind == "dksh":
                r = check(body)
                if r.returncode:
                    fail(f"{where}: does not parse: {r.stderr.splitlines()[0]}")
            continue
        if kind == "dksh":
            with open(os.path.join(work, "_example.dksh"), "w", encoding="utf-8") as f:
                f.write(body)
            argv = ["/tmp/bin/dksh", "_example.dksh"]
        else:
            argv = ["/bin/sh", "-c", body]
        try:
            p = boxed(box, work, argv)
        except subprocess.TimeoutExpired:
            fail(f"{where}: did not finish")
            continue
        ran += 1
        want_status = int(attrs.get("status", "0"))
        if p.returncode != want_status:
            fail(f"{where}: status {p.returncode}, wanted {want_status}: {p.stdout.strip().splitlines()[-1:] }")
            continue
        nxt = parsed[n + 1] if n + 1 < len(parsed) else None
        if nxt and nxt[1] == "output":
            got = "\n".join(l.rstrip() for l in p.stdout.rstrip("\n").split("\n"))
            want = "\n".join(l.rstrip() for l in nxt[2].rstrip("\n").split("\n"))
            if got != want and record:
                replace.append((nxt[0], nxt[3], got))
            elif got != want:
                fail(f"{page}:{nxt[0]}: output differs\n--- wanted\n{want}\n--- got\n{got}")
    if count < 5:
        fail(f"{page}: only {count} dksh or sh blocks found")
    shutil.rmtree(work, ignore_errors=True)
    if record and replace:
        out = text.split("\n")
        for start, n, got in sorted(replace, reverse=True):
            out[start:start + n] = got.split("\n")
        with open(os.path.join(ROOT, page), "w", encoding="utf-8") as f:
            f.write("\n".join(out))
    return ran


def runnable_pages():
    ran = sum(runnable(page) for page in RUNNABLE)
    if sandbox() is None:
        print("docs: no usable bwrap, so the new documents' examples are parsed but not run")
    else:
        print(f"docs: ran {ran} examples; {len(SKIPPED)} skipped")
    for s in SKIPPED:
        print("  skipped", s)


# ---- other examples ------------------------------------------------------

def man_blocks():
    text = read("docs/man/dksh.1")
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
            fail(f"docs/man/dksh.1:{line}: does not parse: {r.stderr.splitlines()[0]}")
    page = read("docs/manpages/dksh-terminal.md")
    section = page.split("# EXAMPLES", 1)[1].split("\n# ", 1)[0]
    code = "".join(l[4:] + "\n" for l in section.split("\n") if l.startswith("    ") or not l)
    r = check(code)
    if r.returncode:
        fail(f"docs/manpages/dksh-terminal.md: examples do not parse: {r.stderr}")
    page = read("docs/manpages/dksh-descriptions.md")
    for line, info, body, _ in blocks(page):
        if info == "json":
            try:
                json.loads(body)
            except ValueError as e:
                fail(f"docs/manpages/dksh-descriptions.md:{line}: bad JSON: {e}")
    table = read("docs/language.md")
    table = table[table.index("| Key | Meaning |"):table.index("The longest entry of `subcommands`")]
    for key in re.findall(r"^\| `(\w+)` \|", table, re.M):
        if key != "version" and f"`{key}`" not in page:
            fail(f"docs/manpages/dksh-descriptions.md does not describe `{key}`")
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
    "subName": one('fn "str shout"() {}'),
    "cmdWord": one('fn "a-b c_d"() {}'),
    "fnDecl": ["fn f() {}", "fn \"str shout\"(s) {}"],
    "params": one("fn f(a, b = 1, ...c) {}"),
    "restParam": one("fn f(...c) {}"),
    "flag": one("fn f(--dry-run, -v) {}"),
    "flagWord": one("fn f(--a, --b2-c3 = 1) {}"),
    "paramType": one("fn f(a: string, b: int, c: float, --d: bool = true) {}"),
    "arg": one("fn f(a, b = 2) {}\nf(1, b: 3)"),
    "param": one("fn f(a = [1]) {}"),
    "structDecl": one("struct P {\n    x: int = 0\n    y: Color\n    fn f() {}\n}"),
    "structMember": one("struct P { x: int }"),
    "structType": one("struct P { x: P }"),
    "structDecl": one("enum Color { red }\nstruct P {\n    x: int = 0\n    c: Color\n    fn f() {}\n}"),
    "structMember": one("struct P { x: int }"),
    "structType": one("struct P { next: P }"),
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
    "listTail": ["a || b", "false || print(\"x\")", "for (i in [1]) { false || break }"],
    "listCall": ["false || print(\"x\")", "false || json.stringify(1) || print(1)"],
    "listJump": ["for (i in [1]) { false || break }", "a: for (i in [1]) { true && continue :a }", "fn f() { false || return }", "fn f() { false || return 1 }"],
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
    "arrow": one("var f = x => x\nvar g = (a, b = 1) => a\nvar h = () => {a: 1}\nvar i = x => { return x }\nvar j = (a, b) => { print(a) }\nvar k = () => {}"),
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

    guide_text = read("docs/language.md")
    for e in entries:
        if e["name"] in ("from", "to") and "zsv" not in e["summary"]:
            fail(f"help {e['name']} does not list zsv")
        if e["kind"] in ("code", "function", "stage", "command") and not re.search(
                r"\b" + re.escape(e["name"]) + r"\b", guide_text + read("docs/shell.md")):
            fail(f"docs/language.md and docs/shell.md do not mention {e['kind']} {e['name']}")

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
    # The fetch address names the newest release, which is the newest dated heading of the changelog: the build
    # in progress (docs/decisions/0009-version.md) has no release to fetch yet.
    released = re.search(r"^## (\S+) \(\d{4}-\d\d-\d\d\)", read("CHANGELOG.md"), re.M).group(1)
    if f"/v{released}/dksh-{released}.tar.gz" not in read("README.md"):
        fail(f"README.md: the fetch address is not for {released}, the newest release")
    if f"\"dksh {version}\"" not in read("docs/man/dksh.1"):
        fail(f"docs/man/dksh.1: the .TH line is not for {version}")

    usage = subprocess.run([DKSH, "--help"], capture_output=True, text=True).stdout
    man = read("docs/man/dksh.1").replace("\\", "")
    guide_text = read("docs/language.md")
    for option in set(re.findall(r"^  (-[-\w]+)", usage, re.M)):
        if option not in man:
            fail(f"docs/man/dksh.1 does not mention {option}")
        if option not in guide_text and option not in read("docs/shell.md"):
            fail(f"docs/language.md and docs/shell.md do not mention {option}")

    if shutil.which("groff"):
        r = subprocess.run(["groff", "-man", "-Tutf8", "-ww", "-z", os.path.join(ROOT, "docs/man/dksh.1")],
                           capture_output=True, text=True)
        if r.stderr:
            fail(f"docs/man/dksh.1: groff: {r.stderr}")

    for name in sorted(os.listdir(os.path.join(ROOT, "src/descriptions"))):
        program = name[:-5]
        if not re.search(r"`(?:[\w-]+ )?" + re.escape(program) + r"\b", read("docs/language.md")):
            fail(f"docs/language.md does not name the shipped description for {program}")
    pages = ["README.md", "SPEC.md", "CHANGELOG.md", "examples/README.md",
             "editors/README.md", "editors/msedit/README.md", "editors/vim/README.md"]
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

    # `help search` lists the chapter's tasks: the titles in src/tasks.zig and
    # the headings of "Common tasks" must be the same.
    guide_text = read("docs/advanced-scripting.md")
    start = guide_text.index("\n## Common tasks\n")
    end = guide_text.index("\n## ", start + 5)
    headings = re.findall(r"^### (.*)$", guide_text[start:end], re.M)
    titles = re.findall(r'\.title = "((?:[^"\\]|\\.)*)"', read("src/tasks.zig"))
    for title in titles:
        if title not in headings:
            fail(f"src/tasks.zig: no heading '### {title}' in docs/advanced-scripting.md")
    for heading in headings:
        if heading not in titles:
            fail(f"docs/advanced-scripting.md: the task '{heading}' is not in src/tasks.zig, so `help search` cannot find it")

    # The roff page and the Markdown page describe the same options, exit
    # statuses and startup files.
    roff = read("docs/man/dksh.1").replace("\\-", "-")
    md = read("docs/manpages/dksh.md")
    for opt in re.findall(r"^-(?:-[a-z-]+|[a-z])", md, re.M) + re.findall(r"^(--[a-z-]+)", md, re.M):
        if opt not in roff:
            fail(f"docs/man/dksh.1 does not mention the option {opt} that dksh.md has")
    roff_options = roff[roff.index(".SH OPTIONS"):roff.index(".SH SHEBANG")]
    for opt in re.findall(r"(?<![\w-])(--[a-z][a-z-]+)", roff_options):
        if opt not in md and opt not in ("--help",):
            fail(f"docs/manpages/dksh.md does not mention the option {opt} that dksh.1 has")
    for status in ("126, 127", "130"):
        if status not in roff or status not in md:
            fail(f"exit status {status} must be in both dksh.1 and dksh.md")
    for path in ("/etc/dksh/profile.dksh", "/etc/dksh/dkshrc.dksh", "/etc/dksh/dkshrc.d/*.dksh", "history", "DKSH_SYSCONFDIR"):
        if path not in roff or path not in md:
            fail(f"{path} must be in both dksh.1 and dksh.md")
    for name in ("dksh", "dksh-language", "dksh-scripting", "dksh-config", "dksh-terminal", "dksh-descriptions", "dksh-modules"):
        if not os.path.exists(f"docs/manpages/{name}.md"):
            fail(f"docs/manpages/{name}.md is missing")
        if f"docs/manpages/{name}.md" not in read("build.zig"):
            fail(f"build.zig does not install docs/manpages/{name}.md")

    for name in ("syntax", "ftdetect", "ftplugin", "indent"):
        if not os.path.exists(f"editors/vim/{name}/dksh.vim"):
            fail(f"editors/vim/{name}/dksh.vim is missing")
    if "share/vim/vimfiles" not in read("build.zig"):
        fail("build.zig does not install the Vim files to share/vim/vimfiles")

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


if "--record" in sys.argv:
    # tests/docs.py DKSH --record: write what the examples print into their
    # ```output blocks, for the author to read before committing.
    for page in RUNNABLE:
        runnable(page, record=True)
    sys.exit(0)

guide()
runnable_pages()
other_examples()
grammar()
facts()
for failure in failures:
    print("FAIL", failure)
print(f"docs: {len(failures)} failed")
sys.exit(1 if failures else 0)
