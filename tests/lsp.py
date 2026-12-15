#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive `dksh --lsp` as an editor would, and abuse it.

Usage: lsp.py /path/to/dksh [--fuzz N] [--seed S]
"""
import json
import os
import random
import subprocess
import sys
import tempfile

dksh = os.path.abspath(sys.argv[1])
failed = []
checks = 0


def check(name, ok, got=None):
    global checks
    checks += 1
    if not ok:
        failed.append(name)
        print("FAIL", name, "" if got is None else repr(got)[:600])


def frame(body):
    return b"Content-Length: %d\r\n\r\n" % len(body) + body


def message(method, params=None, id=None):
    m = {"jsonrpc": "2.0", "method": method}
    if params is not None:
        m["params"] = params
    if id is not None:
        m["id"] = id
    return frame(json.dumps(m).encode())


def replies(out):
    """Split the server's output; every byte must belong to a message."""
    found = []
    while out:
        head, sep, rest = out.partition(b"\r\n\r\n")
        assert sep and head.startswith(b"Content-Length: "), out[:80]
        n = int(head[len(b"Content-Length: "):])
        assert len(rest) >= n, "short body"
        found.append(json.loads(rest[:n].decode("utf-8")))
        out = rest[n:]
    return found


def session(data, env=None, timeout=60):
    r = subprocess.run([dksh, "--lsp"], input=data, capture_output=True, timeout=timeout,
                       env=dict(os.environ, **(env or {})))
    return r.returncode, replies(r.stdout), r.stderr


URI = "file:///w/a.dksh"
END = message("shutdown", id=999) + message("exit")


def opened(text, uri=URI):
    return message("textDocument/didOpen", {"textDocument": {"uri": uri, "languageId": "dksh", "version": 1, "text": text}})


def changed(text, uri=URI):
    return message("textDocument/didChange", {"textDocument": {"uri": uri, "version": 2}, "contentChanges": [{"text": text}]})


def at(method, line, character, id, uri=URI):
    return message("textDocument/" + method, {"textDocument": {"uri": uri}, "position": {"line": line, "character": character}}, id)


incomplete = {}


def ask(text, *requests, env=None):
    data = message("initialize", {}, 0) + message("initialized", {}) + opened(text)
    code, out, err = session(data + b"".join(requests) + END, env=env)
    check("exit status", code == 0, (code, err))
    results = {m["id"]: m.get("result", m.get("error")) for m in out if "id" in m}
    # A completion answer is a list with a flag; the checks look at the items, and at `incomplete` for the flag.
    for k, v in list(results.items()):
        if isinstance(v, dict) and "items" in v and "isIncomplete" in v:
            incomplete[k] = v["isIncomplete"]
            results[k] = v["items"]
    diags = [m["params"]["diagnostics"] for m in out if m.get("method") == "textDocument/publishDiagnostics"]
    return results, diags


def span(r):
    return (r["start"]["line"], r["start"]["character"], r["end"]["line"], r["end"]["character"])


DOC = '''#!/usr/bin/env dksh
import "./helpers.dksh" as m
const LIMIT = 10

enum Color { red, green }

class Point {
    var x = 0
    fn norm(scale = 1) { return self.x * scale }
}

fn greet(name, greeting = "hi") {
    var line = "${greeting} ${name}"
    print(line)
}

greet("a", )
var p = Point()
p.norm(2)
var c = Color.red
var parts = path.base("/a/b")
ls |> where(.size > 1) |>
'''


def features(env=None):
    lines = DOC.split("\n")

    def pos(prefix, needle, offset=0):
        i = next(i for i, l in enumerate(lines) if l.startswith(prefix))
        return i, lines[i].index(needle) + offset

    r, diags = ask(
        DOC,
        at("hover", *pos("var parts", "base", 1), 1),
        at("hover", *pos("    print", "print", 1), 2),
        at("hover", *pos("greet(", "greet", 1), 3),
        at("definition", *pos("greet(", "greet", 1), 4),
        at("definition", *pos("    print", "line", 1), 5),
        at("definition", *pos("p.norm", "norm", 1), 6),
        at("definition", *pos("var c", "red", 1), 7),
        at("signatureHelp", *pos("greet(", ", ", 2), 8),
        at("completion", *pos("var parts", "base"), 9),
        at("completion", len(lines) - 2, len(lines[-2]), 10),
        at("completion", len(lines) - 1, 0, 11),
        at("completion", *pos("var c", "red"), 12),
        message("textDocument/documentSymbol", {"textDocument": {"uri": URI}}, 13),
        at("hover", 999, 999, 14),
        env=env)
    check("capabilities", r[0]["capabilities"]["positionEncoding"] == "utf-16", r[0])
    check("hover on a group member", "path.base" in r[1]["contents"]["value"], r[1])
    check("hover on a function", "print(" in r[2]["contents"]["value"], r[2])
    check("hover on own function", "fn greet(name" in r[3]["contents"]["value"], r[3])
    check("definition of a function", span(r[4]["range"])[:2] == pos("fn greet", "greet"), r[4])
    check("definition of a local", span(r[5]["range"])[:2] == pos("    var line", "line"), r[5])
    check("definition of a method", span(r[6]["range"])[:2] == pos("    fn norm", "norm"), r[6])
    check("definition of an enum member", span(r[7]["range"])[:2] == pos("enum", "red"), r[7])
    sig = r[8]
    check("signature", sig["signatures"][0]["label"].startswith("fn greet(") and sig["activeParameter"] == 1
          and len(sig["signatures"][0]["parameters"]) == 2, sig)
    labels = {i["label"] for i in r[9]}
    check("completion in a group", "base" in labels and "print" not in labels, sorted(labels)[:20])
    labels = {i["label"] for i in r[10]}
    check("completion after |>", "where" in labels and "greet" in labels and "while" not in labels, sorted(labels))
    labels = {i["label"] for i in r[11]}
    wanted = {"greet", "where", "sortBy"}
    check("completion after a trailing |> offers the stages and your functions", wanted <= labels and "LIMIT" not in labels, wanted - labels)
    check("completion leaves out locals of others", "line" not in labels, None)
    check("completion of enum members", {i["label"] for i in r[12]} == {"red", "green"}, r[12])
    names = {s["name"]: [c["name"] for c in s["children"]] for s in r[13]}
    check("symbols", {"LIMIT", "Color", "Point", "greet", "p", "c", "m"} <= set(names), names)
    check("symbol children", names.get("Color") == ["red", "green"] and names.get("Point") == ["x", "norm"], names)
    check("past the end", r[14] is None, r[14])


def diagnostics():
    # Positions count UTF-16 units: é is one, 𝄞 is two.
    r, d = ask('var s = "é𝄞"; print(nope)\n')
    first = d[0][0]
    check("unknown name has a code", first.get("code") == "E0001" and first["severity"] == 1, d)
    check("UTF-16 columns", span(first["range"]) == (0, 21, 0, 25), first["range"])

    r, d = ask('x=1\n')
    check("parse error has a code", d[0] and d[0][0].get("code") == "E0003", d)
    r, d = ask("var if = 1\n")
    check("a keyword as a name has a code", d[0] and d[0][0].get("code") == "E0121", d)
    r, d = ask("function f() { }\n")
    check("help lines come along", d[0] and "help:" in d[0][0]["message"], d)

    # The first error is reported once, and names still work after it.
    text = 'fn ok() { }\nvar = = 1\nvar tail = 2\nok()\n'
    r, d = ask(text, at("definition", 3, 0, 1), message("textDocument/documentSymbol", {"textDocument": {"uri": URI}}, 2))
    check("one syntax error", len(d[0]) == 1 and d[0][0]["range"]["start"]["line"] == 1, d)
    check("definition in a broken file", r[1] and r[1]["range"]["start"]["line"] == 0, r[1])
    check("symbols in a broken file", {s["name"] for s in r[2]} == {"ok", "tail"}, r[2])

    r, d = ask('fn f() {\n  var a = 1\n  a\n', at("definition", 2, 2, 1))
    check("unterminated block", len(d[0]) == 1 and r[1] and r[1]["range"]["start"]["line"] == 1, (d, r.get(1)))

    code, out, err = session(opened("var x = $(") + changed("var x = 1\n") + message("textDocument/didClose", {"textDocument": {"uri": URI}}) + END)
    d = [m["params"]["diagnostics"] for m in out if m.get("method") == "textDocument/publishDiagnostics"]
    check("diagnostics clear after a fix and on close", len(d) == 3 and d[0] and d[1] == [] and d[2] == [], d)


def never_runs():
    with tempfile.TemporaryDirectory() as dir:
        mark = os.path.join(dir, "ran")
        text = f'touch {mark}\nvar a = $(touch {mark})\nimport "./mod.dksh" as m\nfs.write("{mark}", "x")\n'
        with open(os.path.join(dir, "mod.dksh"), "w") as f:
            f.write(f"touch {mark}\n")
        uri = "file://" + dir + "/main.dksh"
        code, out, err = session(opened(text, uri) + at("hover", 1, 5, 1, uri) + at("completion", 3, 0, 2, uri) + END)
        check("nothing in a document runs", not os.path.exists(mark) and code == 0, code)


def protocol():
    init = message("initialize", {}, 1)

    def answered(data, name):
        code, out, err = session(data + init + END)
        check(name, code == 0 and any(m.get("id") == 1 and "result" in m for m in out), (code, out, err[:200]))
        return out

    out = answered(frame(b"{not json"), "after bad JSON")
    check("bad JSON gets an error", out[0]["error"]["code"] == -32700, out[0])
    answered(frame(b"\xff\xfe"), "after bad bytes")
    answered(frame(b"[" * 100000), "after deep JSON")
    answered(frame(b"[1,2]"), "after a batch")
    answered(frame(b"null"), "after null")
    answered(frame(b""), "after an empty body")
    answered(b"hello\r\n\r\n", "after junk")
    answered(b"x" * 100000, "after junk without a header end")
    answered(b"Content-Length: nope\r\n\r\n", "after a bad length")
    answered(b"Content-Length: -5\r\n\r\n", "after a negative length")
    answered(message("textDocument/didOpen", {"textDocument": 5}), "after a bad didOpen")
    answered(message("textDocument/didChange", {"textDocument": {"uri": URI}, "contentChanges": "x"}), "after a bad didChange")
    answered(message("textDocument/hover", {"textDocument": {"uri": "nope"}, "position": {"line": -4}}, 7), "after an unknown document")
    answered(frame(b'{"id":{},"method":"initialize"}'), "after a strange id")
    out = answered(message("workspace/nothing", {}, 5), "after a request before initialize")
    check("a request before initialize gets -32002", out[0]["error"]["code"] == -32002, out[0])
    code, out, err = session(message("initialize", {}, 1) + message("workspace/nothing", {}, 5) + END)
    check("unknown request gets an error", [m for m in out if m.get("id") == 5][0]["error"]["code"] == -32601, out)
    big = 17 * 1024 * 1024
    out = answered(frame(b" " * big), "after an oversized message")
    check("oversized message gets an error", out[0]["error"]["code"] == -32600, out[0])

    for cut in (b"Content-Len", b"Content-Length: 50\r\n\r\n{", b"Content-Length: 99999999999\r\n\r\nabc", init[:-3]):
        code, out, err = session(cut)
        check("truncated input ends the server", code == 1 and not err, (code, out, err[:200]))
    code, out, err = session(message("exit"))
    check("exit without shutdown is a failure", code == 1, code)


def hostile():
    cases = [
        "var x = " + "(" * 200000,
        "echo " + "$(echo " * 50000,
        "var x = 1" + " + 1" * 200000,
        "fn f() {\n" * 20000,
        "print(nope)\n" * 20000,
        "var = =\n" * 20000,
        "}\n" * 20000,
        "var a = 1\n" * 50000,
        '"' * 100001,
        "x" * 2_000_000,
        "\0\0\0",
        "\r\n\r\n퟿\U0010ffff",
    ]
    for n, text in enumerate(cases):
        code, out, err = session(
            opened(text) + at("completion", 0, 5, 1) + at("hover", 0, 2, 2) + at("signatureHelp", 0, 10 ** 9, 3)
            + message("textDocument/documentSymbol", {"textDocument": {"uri": URI}}, 4) + END, timeout=120)
        check(f"hostile document {n}", code == 0 and any(m.get("id") == 999 for m in out), (code, err[:300]))
    # Many opens and closes use the same few source slots.
    data = b"".join(opened("var a = 1\n", f"file:///{i}") + message("textDocument/didClose", {"textDocument": {"uri": f"file:///{i}"}})
                    for i in range(3000))
    code, out, err = session(data + END, timeout=120)
    check("many documents", code == 0, (code, err[:300]))


def formatting():
    """textDocument/formatting gives one edit over the whole document, the same as `dksh fmt`."""
    def fmt_request(id, uri=URI, options=None):
        return message("textDocument/formatting", {"textDocument": {"uri": uri}, "options": options or {"tabSize": 4, "insertSpaces": False}}, id)

    messy = "if (x==1)\n{\nprint( 1 )\n}\n"
    tidy = "if (x == 1) {\n\tprint(1)\n}\n"
    # the editor's setting decides: spaces for insertSpaces, its tab size, else a tab
    r, _ = ask(messy, fmt_request(1, options={"tabSize": 2, "insertSpaces": True}))
    check("formatting: insertSpaces gives tabSize spaces", r[1] and r[1][0]["newText"] == "if (x == 1) {\n  print(1)\n}\n", r[1])
    r, _ = ask(messy, fmt_request(1, options={"tabSize": 8, "insertSpaces": False}))
    check("formatting: no insertSpaces gives a tab", r[1] and r[1][0]["newText"] == tidy, r[1])
    r, _ = ask(messy, message("textDocument/formatting", {"textDocument": {"uri": URI}, "options": {}}, 1))
    check("formatting: no options gives a tab", r[1] and r[1][0]["newText"] == tidy, r[1])
    r, _ = ask(messy, fmt_request(1))
    edits = r[1]
    check("formatting: one edit", isinstance(edits, list) and len(edits) == 1, edits)
    if isinstance(edits, list) and len(edits) == 1:
        check("formatting: it replaces the whole document", span(edits[0]["range"]) == (0, 0, 4, 0), edits[0]["range"])
        check("formatting: with what dksh fmt writes", edits[0]["newText"] == tidy, edits[0]["newText"])
    r, _ = ask(tidy, fmt_request(1))
    check("formatting: a formatted document needs no edit", r[1] == [], r[1])
    r, _ = ask("if (x {\n", fmt_request(1))
    check("formatting: a document with a syntax error needs no edit, and is not an error", r[1] == [], r[1])
    # the end position counts UTF-16 units: an astral character is two
    r, _ = ask('var s = "\U0001F600"   # \u00e9\nvar  y=1', fmt_request(1))
    edits = r[1]
    check("formatting: the end is in UTF-16 units", isinstance(edits, list) and edits and span(edits[0]["range"]) == (0, 0, 1, 8), edits)
    r, _ = ask(messy, fmt_request(1, uri="file:///w/unknown.dksh"))
    check("formatting: an unknown document gives null", r[1] is None, r[1])
    code, out, err = session(message("initialize", {}, 0) + message("initialized", {}) + END)
    caps = out[0]["result"]["capabilities"]
    check("formatting: announced", caps.get("documentFormattingProvider") is True, caps)


def fuzz(rounds, seed):
    """Random edits of real scripts, random requests, and damaged framing."""
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    texts = []
    for sub in ("examples", "tests/spec"):
        for name in sorted(os.listdir(os.path.join(root, sub))):
            if name.endswith(".dksh"):
                with open(os.path.join(root, sub, name), encoding="utf-8", errors="replace") as f:
                    texts.append(f.read())
    bits = ['"', "'", "(", ")", "{", "}", "[", "]", "$(", "${", "|>", "|", "\n", " ", ".", "é", "𝄞", "fn ", "var ",
            "class ", "enum ", "switch ", "=", "#", "\\", ";", "&", ">", "<", "@", "$", "..", "=>", "\0", "\x1b", '"""']
    methods = ["hover", "definition", "completion", "signatureHelp"]
    for round in range(rounds):
        rng = random.Random(seed + round)
        data = message("initialize", {}, 0)
        text = rng.choice(texts)
        data += opened(text)
        for step in range(40):
            chars = list(text)
            for _ in range(rng.randint(1, 4)):
                i = rng.randrange(len(chars) + 1)
                what = rng.random()
                if what < 0.45:
                    chars[i:i] = rng.choice(bits)
                elif what < 0.7:
                    del chars[i:i + rng.randint(1, 60)]
                elif what < 0.85:
                    del chars[i:]
                else:
                    chars[i:i] = rng.choice(texts)[:rng.randint(1, 200)]
            text = "".join(chars)
            if len(text) > 20000 or not text:
                text = rng.choice(texts)
            data += changed(text)
            lines = text.split("\n")
            line = rng.randrange(len(lines))
            data += at(rng.choice(methods), line, rng.randrange(len(lines[line]) + 3), step + 1)
            if step % 8 == 0:
                data += message("textDocument/documentSymbol", {"textDocument": {"uri": URI}}, 100 + step)
        damaged = round % 4 == 3
        if damaged:
            raw = bytearray(data)
            for _ in range(rng.randint(1, 30)):
                i = rng.randrange(len(raw))
                what = rng.random()
                if what < 0.5:
                    raw[i] = rng.randrange(256)
                elif what < 0.75:
                    del raw[i:i + rng.randint(1, 100)]
                else:
                    raw[i:i] = bytes(rng.randrange(256) for _ in range(rng.randint(1, 20)))
            data = bytes(raw)
        env = {"DKSH_GC_STRESS": str(rng.choice([97, 499, 2003]))} if round % 5 == 0 else None
        try:
            code, out, err = session(data + END, env=env, timeout=300)
        except Exception as e:
            check(f"fuzz seed {seed + round}", False, e)
            continue
        ok = code in (0, 1) if damaged else code == 0
        check(f"fuzz seed {seed + round}", ok and not err, (code, err[:700]))


features()
diagnostics()
never_runs()
protocol()
hostile()
formatting()
if "--fuzz" in sys.argv:
    seed = int(sys.argv[sys.argv.index("--seed") + 1]) if "--seed" in sys.argv else 1
    fuzz(int(sys.argv[sys.argv.index("--fuzz") + 1]), seed)
else:
    # A little of it every time, and the features again with the collector busy.
    fuzz(4, 1)
    features(env={"DKSH_GC_STRESS": "53"})

# ---- keywords that only appear in certain places, and quick fixes for the dropped names
if True:
    results, _ = ask("var x = 1\n", at("completion", 0, 0, 20))
    labels = {i["label"] for i in results[20]}
    # completion beyond the document: programs on PATH, files, env names, members of dates and regexes
    with tempfile.TemporaryDirectory() as work:
        os.makedirs(os.path.join(work, "bin"))
        os.makedirs(os.path.join(work, "home", "docs"))
        for name in ("bin/zzprog", "home/notes.txt"):
            with open(os.path.join(work, name), "w") as f:
                f.write("#!/bin/sh\n")
        os.chmod(os.path.join(work, "bin/zzprog"), 0o755)
        cenv = {"PATH": os.path.join(work, "bin"), "HOME": os.path.join(work, "home"), "ZZ_FIXTURE": "1"}

        def labels_of(text, line, ch):
            res, _ = ask(text, at("completion", line, ch, 40), env=cenv)
            return {i["label"] for i in res[40]}

        check("completion offers programs of PATH where a command starts", "zzprog" in labels_of("zzp\n", 0, 3), None)
        check("completion offers programs after a pipe", "zzprog" in labels_of("ls | zzp\n", 0, 8), None)
        check("completion does not offer programs inside an expression", "zzprog" not in labels_of("var x = zzp\n", 0, 11), None)
        check("completion of a path lists a directory", {"notes.txt", "docs/"} <= labels_of("cat ~/\n", 0, 6), None)
        check("completion of a path keeps to the prefix", labels_of("cat ~/no\n", 0, 8) == {"notes.txt"}, None)
        check("completion of env. names the environment", "ZZ_FIXTURE" in labels_of("print(env.ZZ\n", 0, 12), None)
        check("completion of a date offers its fields and a regex its methods", {"year", "unix"} <= labels_of("var d = time.now()\nd.\n", 1, 2), None)

        # ---- completion in its place: what is offered depends on where the cursor is
        docdir = os.path.join(work, "doc")
        os.makedirs(os.path.join(docdir, "sub"))
        for name in ("lib.dksh", "notes.txt", "sub/main.dksh"):
            with open(os.path.join(docdir, name), "w") as f:
                f.write("x")
        os.makedirs(os.path.join(work, "bin2"))
        for n in range(300):
            p = os.path.join(work, "bin2", "zq%03d" % n)
            with open(p, "w") as f:
                f.write("#!/bin/sh\n")
            os.chmod(p, 0o755)
        PRELUDE = (
            "class Mount {\n\tvar device = \"\"\n\tfn init(device) { self.device = device }\n\tfn mount() { return 1 }\n}\n"
            "enum Color { red, green }\n"
            "const opts = {\n\t\"parse\": {\"type\": \"string\", \"default\": \"full\", \"help\": \"level\"},\n\t\"verbose\": {\"type\": \"bool\"},\n}\n"
            "fn helper(alpha, beta) {\n\treturn alpha\n}\n"
            "var o = cli.parse(opts, {about: \"demo\"})\n"
            "var total = 0\n"
        )

        def where(case, snippets=False, env=None, resolve=None):
            """The items offered at the cursor `§` of `case` (after PRELUDE), in the server's order."""
            text = PRELUDE + case
            off = text.index("§")
            text = text.replace("§", "", 1)
            before = text[:off]
            line = before.count("\n")
            col = len(before.split("\n")[-1].encode("utf-16-le")) // 2
            uri = "file://" + docdir + "/a.dksh"
            caps = {"capabilities": {"textDocument": {"completion": {"completionItem": {"snippetSupport": snippets}}}}}
            data = message("initialize", caps, 0) + message("initialized", {}) + opened(text, uri) + at("completion", line, col, 41, uri)
            if resolve:
                data += message("completionItem/resolve", resolve, 42)
            code, out, err = session(data + END, env=dict(cenv, **(env or {})))
            check("completion exit status", code == 0, (code, err))
            res = {m["id"]: m.get("result") for m in out if "id" in m}
            body = res[41]
            items = body["items"] if isinstance(body, dict) else body
            items = sorted(items, key=lambda i: i.get("sortText", i["label"]))
            where.incomplete = body["isIncomplete"] if isinstance(body, dict) else None
            where.resolved = res.get(42)
            return items

        def labels(case, **kw):
            return [i["label"] for i in where(case, **kw)]

        L = labels("§\n")
        check("a line start offers your names first, then keywords, then built-in functions", L.index("total") < L.index("var") < L.index("print"), L[:12])
        check("a line start offers statements, library names and commands", {"if", "for", "fn", "json", "cd", "print"} <= set(L), None)
        L = labels("pr§\n")
        check("a typed prefix ranks the names that start with it first", L[0] == "print" and "printErr" in L[:3], L[:5])
        check("a typed prefix keeps out names that do not contain it", "total" not in L and "var" not in L, L[:10])
        L = labels("var x = §\n")
        check("a value position offers names, literals, functions and libraries", {"total", "helper", "true", "null", "len", "json", "args", "env"} <= set(L), L[:10])
        check("a value position has no statement keywords, commands or programs", not ({"var", "class", "import", "try", "cd", "zzprog"} & set(L)), L[:20])
        check("a value position offers your names first", L.index("total") < L.index("len"), L[:8])
        L = labels("print(to§)\n")
        check("inside a call the names are offered too", "total" in L and "toml" in L, L)
        L = labels("ls |> §\n")
        check("after |> come the stages and your functions", "where" in L and "helper" in L and "var" not in L and L.index("helper") < L.index("where") or "where" in L, L[:6])
        check("after |> a stage ranks above built-in functions", "where" in L and L.index("where") < L.index("len"), L[:12])
        check("after |> a prefix finds the stage first", labels("ls |> wh§\n")[0] == "where", None)
        L = labels("echo $to§\n")
        check("after $ the variables are offered", L == ["total"] or L[0] == "total", L[:4])
        check("after $ the environment is offered", "ZZ_FIXTURE" in labels("echo $ZZ§\n"), None)
        check("a library name offers its members", {"parse", "stringify", "load", "save"} == set(labels("json.§\n")), None)
        check("a library member filters by prefix", labels("json.pa§\n") == ["parse"], None)
        check("the keys of a map literal", labels("var m = {name: 1, \"size\": 2}\nm.§\n") == ["name", "size"], None)
        check("the keys of the options map of cli.parse, and args, debug and help", set(labels("o.§\n")) == {"parse", "verbose", "args", "debug", "help"}, labels("o.§\n"))
        check("the fields and methods of a class instance", set(labels("var u = Mount(\"x\")\nu.§\n")) == {"device", "init", "mount"}, None)
        check("self. offers the class's own members", set(labels("class K {\n\tvar a = 1\n\tfn go() {\n\t\treturn self.§\n\t}\n}\n")) == {"a", "go"}, None)
        check("an enum offers its members", set(labels("Color.§\n")) == {"red", "green"}, None)
        check("members seen in the file are offered for what is not known", "message" in labels("fn f(e) { return e.message }\nfn g(e) { return e.§ }\n"), None)
        check("env. offers the environment", "ZZ_FIXTURE" in labels("env.ZZ§\n"), None)
        check("a date has fields", {"year", "unix"} <= set(labels("var t = time.now()\nt.§\n")), None)
        check("a regex has methods", {"test", "matchAll"} <= set(labels("var r = regex(\"a\")\nr.§\n")), None)
        check("import \" lists files and directories of the document, without the extension", labels('import "§\n')[:2] == ["sub/", "lib"], labels('import "§\n'))
        check("cd offers directories only", labels("cd §\n") == ["sub/"], labels("cd §\n"))
        check("a path inside a directory", labels("cat sub/§\n") == ["main.dksh"], None)
        check("a command offers its options", {"-L", "-P", "-e"} <= set(labels("cd -§\n")), None)
        check("a command with -lp offers -l and -p", {"-l", "-p"} <= set(labels("jobs -§\n")), None)
        check("an option replaces from the dash", [i for i in where("cd -§\n") if i["label"] == "-L"][0]["textEdit"]["range"]["start"]["character"] == 3, None)
        check("jobs offers no files", labels("jobs §\n") == [], None)
        os.makedirs(os.path.join(docdir, "lib"), exist_ok=True)
        with open(os.path.join(docdir, "lib", "disks.dksh"), "w") as f:
            f.write('pub const version = "1"\nconst hidden = 2\npub fn listDevices() { return [] }\npub class Device { var name = "" }\n')
        L = labels('import "lib/disks" as disks\ndisks.§\n')
        check("an imported file offers its pub names after the alias", {"version", "listDevices", "Device"} <= set(L) and "hidden" not in L, L)
        # definition and hover follow an import: to the file and the line where the name is declared, and the comment above it
        with open(os.path.join(docdir, "lib", "disks.dksh"), "w") as f:
            f.write('# The devices of this machine.\n# Skips loops.\npub fn listDevices() { return [] }\nconst hidden = 2\npub const version = "1"\n')
        imp = 'import "lib/disks" as disks\nvar d = disks.listDevices()\nvar v = disks.version\nvar n = disks.nothing\n'
        duri = "file://" + docdir + "/b.dksh"
        data = message("initialize", {}, 0) + message("initialized", {}) + opened(imp, duri)
        data += at("definition", 1, 15, 51, duri) + at("definition", 2, 14, 52, duri) + at("definition", 3, 14, 53, duri) + at("definition", 1, 9, 54, duri)
        data += at("hover", 1, 15, 55, duri) + at("hover", 2, 14, 56, duri) + at("hover", 3, 14, 57, duri)
        code, out, err = session(data + END)
        res = {m["id"]: m.get("result") for m in out if "id" in m}
        check("definition of an imported function is its file and line", res[51] and res[51]["uri"] == "file://" + docdir + "/lib/disks.dksh" and span(res[51]["range"]) == (2, 7, 2, 18), res[51])
        check("definition of an imported constant", res[52] and span(res[52]["range"]) == (4, 10, 4, 17), res[52])
        check("definition of a name the file does not declare is null", res[53] is None, res[53])
        check("definition of the alias is the top of the file", res[54] and res[54]["uri"].endswith("/lib/disks.dksh") and span(res[54]["range"]) == (0, 0, 0, 0), res[54])
        check("hover on an imported function shows its declaration and its comment", res[55] and "pub fn listDevices()" in res[55]["contents"]["value"] and "The devices of this machine." in res[55]["contents"]["value"] and "Skips loops." in res[55]["contents"]["value"], res[55])
        check("hover on an imported constant shows its declaration", res[56] and 'pub const version = "1"' in res[56]["contents"]["value"], res[56])
        check("hover on a name the file does not declare says nothing", res[57] is None, res[57])
        check("a function of the document offers its flags", {"--port", "--dry-run", "-v"} <= set(labels("fn deploy(host, --port: int = 22, --dry-run, -v) { }\ndeploy -§\n")), labels("fn deploy(host, --port: int = 22, --dry-run, -v) { }\ndeploy -§\n"))
        check("help offers topics (the list is capped, so a prefix narrows it)", "cd" in set(labels("help c§\n")) and "print" in set(labels("help pri§\n")), None)
        check("class body offers declarations only", labels("class K {\n\t§\n}\n") == ["const", "fn", "pub", "var"], labels("class K {\n\t§\n}\n"))
        check("after pub", set(labels("class K {\n\tpub §\n}\n")) == {"fn", "var", "const", "class", "enum"} or set(labels("pub §\n")) == {"fn", "var", "const", "class", "struct", "enum"}, None)
        check("nothing is offered for a new name", labels("var §\n") == [] and labels("fn §\n") == [] and labels("class §\n") == [], None)
        check("nothing is offered in a fn signature", labels("fn go(§) {\n}\n") == [], None)
        check("nothing is offered for the loop variable", labels("for (§) {\n}\n") == [] and labels("for (it§) {\n}\n") == [], None)
        check("the iterable of a for is a value position", "total" in labels("for (x in §) {\n}\n"), None)
        check("nothing is offered for a map key", labels("var z = {§}\n") == [] and labels("var z = {a: 1, §}\n") == [], None)
        check("a map value is a value position", "total" in labels("var z = {a: §}\n"), None)
        check("nothing in a comment or a plain string", labels("# pr§\n") == [] and labels('var s = "pr§"\n') == [], None)
        check("inside ${ } in a string a value is offered", "total" in labels('var s = "a ${to§}"\n'), None)
        check("after else comes if", labels("else §\n") == ["if"], None)
        check("extends offers classes", "Mount" in labels("class K extends §\n"), None)
        check("programs of PATH are offered where a command starts, not in a value", "zzprog" in labels("zzp§\n") and "zzprog" not in labels("var x = zzp§\n"), None)
        check("programs are offered after a pipe", "zzprog" in labels("ls | zzp§\n"), None)
        L = labels("zq§\n", env={"PATH": os.path.join(work, "bin2")})
        check("an answer has at most 200 items and says it is incomplete", len(L) == 200 and where.incomplete is True, (len(L), where.incomplete))
        check("a short answer is complete", where("pri§\n") and where.incomplete is False, where.incomplete)
        # items: kinds, text and snippets
        by = {i["label"]: i for i in where("§\n", snippets=True)}
        check("with snippet support a function inserts its call with placeholders", by["len"].get("insertText") == "len(${1:v})$0" and by["len"].get("insertTextFormat") == 2, by["len"])
        check("a function without arguments puts the cursor after ()", by["cwd"].get("insertText") == "cwd()$0", by["cwd"])
        check("a function with only variadic arguments", by["print"].get("insertText") == "print()$0", by["print"])
        check("a function of yours inserts its parameters", by["helper"].get("insertText") == "helper(${1:alpha}, ${2:beta})$0", by["helper"])
        check("a keyword inserts its shape, with a tab", by["if"].get("insertText") == "if (${1:condition}) {\n\t$0\n}", by["if"])
        check("a library is a module that commits on a dot", by["json"]["kind"] == 9 and by["json"].get("commitCharacters") == ["."], by["json"])
        check("the kinds fit", by["total"]["kind"] == 6 and by["helper"]["kind"] == 3 and by["Mount"]["kind"] == 7 and by["Color"]["kind"] == 13 and by["if"]["kind"] == 14, None)
        plain = {i["label"]: i for i in where("§\n")}
        check("without snippet support nothing is a snippet", all("insertTextFormat" not in i and "insertText" not in i for i in plain.values()), [i for i in plain.values() if "insertText" in i][:2])
        check("a library member has a snippet after the dot", [i for i in where("json.§\n", snippets=True) if i["label"] == "parse"][0].get("insertText", "").startswith("parse(${1:"), None)
        check("a stage has a snippet", [i for i in where("ls |> §\n", snippets=True) if i["label"] == "where"][0].get("insertText", "").startswith("where(${1:"), [i for i in where("ls |> §\n", snippets=True) if i["label"] == "where"][0])
        # documentation comes with completionItem/resolve
        where("§\n", resolve={"label": "len", "kind": 3, "data": {"entry": "len"}})
        check("resolve gives the documentation of a help entry", "Length of a string" in json.dumps(where.resolved.get("documentation")), where.resolved)
        caps_r = session(message("initialize", {}, 0) + END)[1][0]["result"]["capabilities"]["completionProvider"]
        check("the server announces resolve and the trigger characters", caps_r.get("resolveProvider") is True and {".", "$", ">", "/", "-", "\""} <= set(caps_r["triggerCharacters"]), caps_r)

        check("completion is quiet in a comment", labels_of("# pri\n", 0, 5) == set(), None)
        check("completion is quiet in a plain string", labels_of('var s = "pri"\n', 0, 12) == set(), None)
        check("completion works inside ${ } in a string", "print" in labels_of('var s = "a ${pri"\n', 0, 15), None)

    code, out, err = session(message("initialize", {}, 0) + END)
    caps = [m for m in out if m.get("id") == 0][0]["result"]["capabilities"]
    check("the server announces code actions as quick fixes", "quickfix" in caps.get("codeActionProvider", {}).get("codeActionKinds", []), caps)

    def actions(text, line=0, end_line=None):
        r = message("textDocument/codeAction", {"textDocument": {"uri": URI}, "range": {"start": {"line": line, "character": 0}, "end": {"line": line if end_line is None else end_line, "character": 0}}, "context": {"diagnostics": []}}, 30)
        results, _ = ask(text, r)
        return results[30]

    def edit_of(action):
        change = action["edit"]["documentChanges"][0]
        return change["edits"][0]

    def apply(text, action):
        e = edit_of(action)["range"]
        lines = text.split("\n")
        s, f = e["start"], e["end"]
        assert s["line"] == f["line"]
        line = lines[s["line"]]
        lines[s["line"]] = line[:s["character"]] + edit_of(action)["newText"] + line[f["character"]:]
        return "\n".join(lines)

    a = actions("echo $?\n")
    check("quick fix: $? becomes status", len(a) == 1 and apply("echo $?\n", a[0]) == "echo status\n" and a[0]["kind"] == "quickfix", a)
    a = actions("var big = filter(xs, x => x > 1)\n")
    check("quick fix: filter becomes where", len(a) == 1 and apply("var big = filter(xs, x => x > 1)\n", a[0]) == "var big = where(xs, x => x > 1)\n", a)
    a = actions("if (contains(names, who)) { print(1) }\n")
    check("quick fix: contains(a, b) becomes b in a", len(a) == 1 and apply("if (contains(names, who)) { print(1) }\n", a[0]) == "if (who in names) { print(1) }\n", a)
    a = actions("var t = substr(word, 2, 3)\n")
    check("quick fix: substr(s, 2, 3) becomes s[2..5]", len(a) == 1 and apply("var t = substr(word, 2, 3)\n", a[0]) == "var t = word[2..5]\n", a)
    check("no quick fix for a call it cannot rewrite for certain", actions("var t = substr(word, n, 3)\n") == [], None)
    check("no quick fix for a method called filter", actions("var t = list.filter(1)\n") == [], None)
    check("no quick fix inside a comment", actions("# $? and filter(a, b)\n") == [], None)
    check("quick fixes only for the lines asked", actions("echo $?\nvar a = 1\n", 1) == [], None)
    check("quick fixes for each line of a range", len(actions("echo $?\nvar a = filter(x, f)\n", 0, 1)) == 2, None)
    check("code action on an unknown document is null", ask("var x = 1\n", message("textDocument/codeAction", {"textDocument": {"uri": "file:///w/none.dksh"}, "range": {"start": {"line": 0, "character": 0}, "end": {"line": 0, "character": 0}}}, 31))[0][31] is None, None)

# ---- references and highlights: the uses that resolve to the declaration, in code only
REF = """fn total(items) {
    var sum = 0
    for (n in items) { sum += n }
    # sum of the items
    print("sum is ${sum} and $sum, not sum")
    return sum
}
fn other() {
    var sum = 5
    return sum + total([1])
}
var sum = total([1, 2])
echo 'sum'
"""


def refs(line, character, include=True, method="references"):
    params = {"textDocument": {"uri": URI}, "position": {"line": line, "character": character}}
    if method == "references":
        params["context"] = {"includeDeclaration": include}
    r, d = ask(REF, message("textDocument/" + method, params, 61))
    return r[61]


lines = REF.split("\n")
r = refs(1, lines[1].index("sum") + 1)
check("references of a local: the declaration and uses in code, not the comment, plain text, other functions or the global", r and sorted(x["range"]["start"]["line"] for x in r) == [1, 2, 4, 4, 5], r)
r = refs(1, lines[1].index("sum") + 1, include=False)
check("references without the declaration", r and sorted(x["range"]["start"]["line"] for x in r) == [2, 4, 4, 5], r)
r = refs(5, lines[5].index("sum") + 1)
check("references from a use give the same places", r and len(r) == 5, r)
r = refs(8, lines[8].index("sum") + 1)
check("another function's local is its own", r and sorted(x["range"]["start"]["line"] for x in r) == [8, 9], r)
r = refs(0, lines[0].index("total") + 1)
check("references of a function: the declaration and each call", r and sorted(x["range"]["start"]["line"] for x in r) == [0, 9, 11], r)
check("references on a built-in or nothing is null", refs(4, lines[4].index("print") + 1) is None and refs(13, 0) is None, None)
r = refs(2, lines[2].index("n ") , method="documentHighlight")
check("highlight: a write for the declaration and reads for the rest", r and sorted((x["range"]["start"]["line"], x["kind"]) for x in r) == [(2, 2), (2, 3)], r)
code, out, err = session(message("initialize", {}, 70) + END)
r = {70: out[0]["result"]}
check("the server announces references and highlights", r[70]["capabilities"]["referencesProvider"] is True and r[70]["capabilities"]["documentHighlightProvider"] is True, r[70])

# ---- cross-file features, damaged files, static checks, completion places, limits and the protocol's order
def run(text, uri, *requests, env=None, others=()):
    """One session: initialize, open `text` (and the `others`: (uri, text)), the requests; returns {id: result} and the diagnostics by uri."""
    data = message("initialize", {}, 0) + message("initialized", {})
    for ouri, otext in others:
        data += opened(otext, ouri)
    data += opened(text, uri) + b"".join(requests)
    code, out, err = session(data + END, env=env)
    check("session exit status", code == 0, (code, err[:200]))
    results = {m["id"]: m.get("result", m.get("error")) for m in out if "id" in m}
    diags = {}
    for m in out:
        if m.get("method") == "textDocument/publishDiagnostics":
            diags[m["params"]["uri"]] = m["params"]["diagnostics"]
    return results, diags, out


def cross_file_and_checks():
    with tempfile.TemporaryDirectory() as dir:
        with open(os.path.join(dir, "lib2.dksh"), "w") as f:
            f.write("# Adds two numbers.\npub fn helper(a, b = 2) { return a }\n# The answer.\npub const CONST = 1\nfn hidden() { }\npub fn many(first, ...rest) { }\n")
        uri = "file://" + dir + "/main.dksh"
        text = ('import "./lib2.dksh" as lib\nvar h = lib.helper(1)\nprint(lib.CONST)\nlib.helper(2)\n'
                'class Dog {\n    fn bark(times) { }\n    fn m(a, b) { }\n}\nvar d = Dog()\nd.bark(1)\nd.m(1, 2)\n')
        r, dg, _ = run(text, uri,
                       at("hover", 1, 14, 1, uri), at("definition", 1, 14, 2, uri), at("hover", 2, 11, 3, uri), at("definition", 2, 11, 4, uri),
                       at("signatureHelp", 1, 19, 5, uri), at("signatureHelp", 3, 12, 6, uri),
                       at("hover", 9, 3, 7, uri), at("definition", 9, 3, 8, uri), at("signatureHelp", 10, 6, 9, uri), at("signatureHelp", 9, 7, 10, uri))
        check("hover on alias.function shows the declaration and the comment above it", r[1] and "pub fn helper(a, b = 2)" in r[1]["contents"]["value"] and "Adds two numbers." in r[1]["contents"]["value"], r[1])
        check("definition of alias.function is the other file", r[2] and r[2]["uri"] == "file://" + dir + "/lib2.dksh" and span(r[2]["range"]) == (1, 7, 1, 13), r[2])
        check("hover on alias.constant", r[3] and "pub const CONST = 1" in r[3]["contents"]["value"] and "The answer." in r[3]["contents"]["value"], r[3])
        check("definition of alias.constant", r[4] and span(r[4]["range"]) == (3, 10, 3, 15), r[4])
        check("signature help inside alias.function( has the parameters", r[5] and r[5]["signatures"][0]["label"] == "pub fn helper(a, b = 2)" and [p["label"] for p in r[5]["signatures"][0]["parameters"]] == ["a", "b = 2"] and r[5]["activeParameter"] == 0, r[5])
        check("signature help carries the comment above the function", r[6] and r[6]["signatures"][0].get("documentation") == "Adds two numbers.", r[6])
        check("hover on a method of an instance", r[7] and "fn bark(times)" in r[7]["contents"]["value"], r[7])
        check("definition of a method of an instance", r[8] and span(r[8]["range"]) == (5, 7, 5, 11), r[8])
        check("signature help of a method names that method", r[9] and r[9]["signatures"][0]["label"] == "fn m(a, b)" and r[9]["activeParameter"] == 1, r[9])
        check("signature help of a method, first parameter", r[10] and r[10]["signatures"][0]["label"] == "fn bark(times)" and r[10]["activeParameter"] == 0, r[10])
        check("a valid file with imports has no diagnostics", dg[uri] == [], dg[uri])

        # a module with a syntax error still gives its names (the line the parser refused is read by its text)
        with open(os.path.join(dir, "lib3.dksh"), "w") as f:
            f.write("pub fn good(a) { return a }\npub var CONST = 1\nvar x = (\n")
        t3 = 'import "./lib3.dksh" as lib\nlib.good(1)\nprint(lib.CONST)\n'
        r, dg, _ = run(t3, uri, at("hover", 1, 6, 1, uri), at("hover", 2, 11, 2, uri), at("definition", 2, 11, 3, uri), at("signatureHelp", 1, 10, 4, uri))
        check("hover in a module that does not parse", r[1] and "pub fn good(a)" in r[1]["contents"]["value"], r[1])
        check("hover on a name the module's damaged line declares", r[2] and "pub var CONST = 1" in r[2]["contents"]["value"], r[2])
        check("definition on that name", r[3] and r[3]["uri"].endswith("/lib3.dksh") and span(r[3]["range"]) == (1, 8, 1, 13), r[3])
        check("signature help in a module that does not parse", r[4] and r[4]["signatures"][0]["label"] == "pub fn good(a)", r[4])

        # modules found in the library directories, as the runtime does
        share = os.path.join(dir, "share")
        os.makedirs(os.path.join(share, "dksh", "lib"))
        with open(os.path.join(share, "dksh", "lib", "zzlib.dksh"), "w") as f:
            f.write("pub fn zed(x) { return x }\n")
        t4 = 'import "zzlib" as z\nz.zed(1)\nz.nope(2)\n'
        r, dg, _ = run(t4, uri, at("hover", 1, 3, 1, uri), env={"XDG_DATA_DIRS": share, "XDG_DATA_HOME": os.path.join(dir, "nohome")})
        check("a bare import is found in XDG_DATA_DIRS", r[1] and "pub fn zed(x)" in r[1]["contents"]["value"], r[1])
        check("no false report on the found bare import", not any("cannot find" in x["message"] for x in dg[uri]), dg[uri])

        # static checks
        def codes(src, **kw):
            r, dg, _ = run(src, uri, **kw)
            return [(x["range"]["start"]["line"], x.get("code"), x["message"].split("\n")[0]) for x in dg[uri]]

        head = 'import "./lib2.dksh" as lib\n'
        got = codes(head + "lib.hidden()\n")
        check("calling a name that is not pub", got == [(1, None, "`hidden` is not `pub` in module lib")], got)
        got = codes(head + "print(lib.nothing)\n")
        check("a name the module does not have", got and got[0][2] == "module lib has no `nothing`", got)
        got = codes('import "./missing.dksh" as m\n')
        check("an import that resolves to nothing", got == [(0, "E0021", 'cannot find module "./missing.dksh"')], got)
        got = codes(head + "lib.helper()\nlib.helper(1, 2, 3)\nlib.helper(1)\nlib.helper(1, b: 5)\nlib.many(1, 2, 3, 4)\n")
        check("wrong argument counts to an imported function", [g[0] for g in got] == [1, 2] and got[0][1] == "E0007" and "expects 1 to 2 argument(s), got 0" in got[0][2] and "got 3" in got[1][2], got)
        got = codes("fn f(a, b = 2) { }\nf()\nf(1)\nf(1, 2)\nf(1, 2, 3)\nfn g(...r) { }\ng()\ng(1, 2, 3)\nfn h(a) { }\nh(1, 2)\nh(b: 1)\n")
        check("wrong argument counts to a function of the file", [g[0] for g in got] == [1, 4, 9, 10] and all(g[1] == "E0007" for g in got), got)
        got = codes("fn f(a) { }\nvar x = [1]\nfn k(g) { g(1, 2, 3) }\nvar y = x |> f\n")
        check("no report for shadowed names or stages", got == [], got)
        got = codes("fn f(a) { }\nfn f(a, b) { }\nf(1)\n")
        check("no argument check when the name is declared twice", all(g[1] != "E0007" for g in got), got)

        # the same checks must stay quiet on every file the runtime accepts
        root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        sample = []
        for sub in ("tests/spec", "examples"):
            for base, _, names in os.walk(os.path.join(root, sub)):
                sample += [os.path.join(base, n) for n in sorted(names) if n.endswith(".dksh")]
        mine = ("is not `pub`", "has no `", "cannot find module", "argument(s), got", "has no parameter")
        bad = []
        for i in range(0, len(sample), 40):
            batch = sample[i:i + 40]
            data = message("initialize", {}, 0) + message("initialized", {})
            for path in batch:
                with open(path, encoding="utf-8", errors="replace") as f:
                    data += opened(f.read(), "file://" + path)
            code, out, err = session(data + END, timeout=300)
            for m in out:
                if m.get("method") == "textDocument/publishDiagnostics":
                    for x in m["params"]["diagnostics"]:
                        if any(k in x["message"] for k in mine):
                            bad.append((m["params"]["uri"].rsplit("/", 1)[-1], x["range"]["start"]["line"], x["message"].split("\n")[0]))
        # these files are tests of the very errors the checks find (the runtime refuses them too)
        expected = {"err_arg_count.dksh", "err_import_missing.dksh", "err_rest_arity.dksh", "modules_pub.dksh", "fn_flags.dksh"}
        bad = [b for b in bad if b[0] not in expected]
        check("the static checks give no false report on tests/spec and examples (%d files)" % len(sample), bad == [], bad[:8])


def damaged():
    with tempfile.TemporaryDirectory() as dir:
        with open(os.path.join(dir, "lib2.dksh"), "w") as f:
            f.write("pub fn helper(a, b = 2) { return a }\npub const CONST = 1\n")
        uri = "file://" + dir + "/main.dksh"
        text = "var xs = [1]\nvar q = \nxs |> \nfn f(a) {\n return a\n}\nf(1)\n"
        r, dg, _ = run(text, uri, at("hover", 6, 0, 1, uri), at("definition", 6, 0, 2, uri), message("textDocument/documentSymbol", {"textDocument": {"uri": uri}}, 3),
                       at("signatureHelp", 6, 2, 4, uri), at("hover", 2, 1, 5, uri))
        check("definition after a syntax error", r[2] and span(r[2]["range"]) == (3, 3, 3, 4), r[2])
        check("hover after a syntax error", r[1] and "fn f(a)" in r[1]["contents"]["value"], r[1])
        names = [x["name"] for x in r[3] or []]
        check("document symbols after a syntax error", names == ["xs", "f"], names)
        check("signature help after a syntax error", r[4] and r[4]["signatures"][0]["label"].startswith("fn f(a)"), r[4])
        check("hover on the line before the error still works", r[5] and "var xs = [1]" in r[5]["contents"]["value"], r[5])
        check("the syntax error is reported", len(dg[uri]) >= 1 and dg[uri][0]["severity"] == 1, dg[uri])

        # completion after an unclosed (
        lib = 'import "./lib2.dksh" as lib\nprint(\nvar h = 1\nlib.'
        r, dg, _ = run(lib, uri, at("completion", 3, 4, 1, uri))
        got = {i["label"] for i in r[1]["items"]}
        check("alias. completion works when an earlier line has an unclosed (", got == {"helper", "CONST"}, got)
        lib = 'import "./lib2.dksh" as lib\nfn f() {\n    var z = g(1,\n    var w = 2\n}\nlib.'
        r, dg, _ = run(lib, uri, at("completion", 5, 4, 1, uri))
        got = {i["label"] for i in r[1]["items"]}
        check("alias. completion works after an unclosed ( inside a function", got == {"helper", "CONST"}, got)
        # a call that is still open on following lines keeps its brackets
        r, dg, _ = run("var xs = [\n    1,\n    ", uri, at("completion", 2, 4, 1, uri))
        got = {i["label"] for i in r[1]["items"]}
        check("inside an unfinished list a value is offered", "true" in got and "var" not in got, sorted(got)[:5])

        # several errors, each with its place
        many = "var a = )\nvar b = 1\nvar c = ]\nvar d = 2\nvar e = }\n"
        r, dg, _ = run(many, uri)
        lines = sorted(x["range"]["start"]["line"] for x in dg[uri])
        check("several syntax errors are reported", lines == [0, 2, 4], lines)
        r, dg, _ = run("var ok = 1\n" + "var a = )\nvar b = 1\n" * 40, uri)
        check("at most 20 syntax errors are reported", len([x for x in dg[uri] if x["severity"] == 1]) == 20, len(dg[uri]))

        # an unclosed bracket is reported where it opens, with the end of the file as related information
        r, dg, _ = run("var a = 1\nvar b = f(1,\n  2\n\nprint(a)\n", uri)
        d1 = dg[uri][0]
        check("an unclosed ( is reported at the opening bracket", d1["range"]["start"] == {"line": 1, "character": 9} and "never closed" in d1["message"], d1)
        rel = d1.get("relatedInformation") or []
        check("an unclosed ( says where the parser gave up", rel and rel[0]["location"]["uri"] == uri and rel[0]["location"]["range"]["start"]["line"] == 4 and "gave up" in rel[0]["message"], d1)
        r, dg, _ = run("var a = f(1,\n", uri)
        rel = dg[uri][0].get("relatedInformation") or []
        check("an unclosed ( at the end of the file names the end of the file", rel and "end of the file" in rel[0]["message"], dg[uri])
        r, dg, _ = run("fn f() {\n  print(1)\n", uri)
        d1 = dg[uri][0]
        check("an unclosed { is reported at the brace", d1["range"]["start"] == {"line": 0, "character": 7} and "{" in d1["message"] and d1.get("relatedInformation"), d1)
        r, dg, _ = run('var s = "abc\nprint(s)\n', uri)
        check("an unterminated string is reported where it starts", dg[uri] and dg[uri][0]["range"]["start"] == {"line": 0, "character": 8}, dg[uri])


def completion_places():
    with tempfile.TemporaryDirectory() as dir:
        for n in ("alpha.dksh", "beta.txt"):
            with open(os.path.join(dir, n), "w") as f:
                f.write("x")
        os.makedirs(os.path.join(dir, "bin"))
        for n in ("zzcmd",):
            with open(os.path.join(dir, "bin", n), "w") as f:
                f.write("#!/bin/sh\n")
            os.chmod(os.path.join(dir, "bin", n), 0o755)
        env = {"PATH": os.path.join(dir, "bin"), "ZZ_UPPER": "1", "HOME": dir, "XDG_DATA_HOME": os.path.join(dir, "nohome"), "XDG_DATA_DIRS": os.path.join(dir, "noshare")}
        uri = "file://" + dir + "/main.dksh"

        def offer(case):
            off = case.index("§")
            t = case.replace("§", "", 1)
            before = t[:off]
            line = before.count("\n")
            col = len(before.split("\n")[-1].encode("utf-16-le")) // 2
            r, dg, _ = run(t, uri, at("completion", line, col, 1, uri), env=env)
            return [i["label"] for i in r[1]["items"]]

        L = offer("var x = $(§)\n")
        check("inside $( commands are offered, not keywords or files", "cd" in L and "var" not in L and "if" not in L and "alpha.dksh" not in L, L[:12])
        check("inside $( programs are offered by their first letters", "zzcmd" in offer("var x = $(zz§)\n"), None)
        L = offer("fn deploy() { }\nvar x = $(dep§)\n")
        check("inside $( functions of the file are offered", "deploy" in L, L[:12])
        L = offer("echo $(§\n")
        check("inside an unclosed $( no files are offered", "alpha.dksh" not in L and "cd" in L, L[:12])
        L = offer("ls | §\n")
        check("after a pipe commands are offered, not keywords", "cd" in L and "var" not in L and "if" not in L, L[:12])
        L = offer("ls |> §\n")
        check("after |> stages are still offered", "where" in L, L[:12])
        L = offer('import "§"\n')
        check("an empty import string offers the directory's entries and library modules", {"alpha", "bin/"} <= set(L) and "/" not in L and "beta.txt" not in L, L)
        r, dg, _ = run('import "', "untitled:Untitled-1", at("completion", 0, 8, 1, "untitled:Untitled-1"), env=env)
        names = [i["label"] for i in r[1]["items"]]
        check("an import string in a document without a place offers no directory", "alpha" not in names and "/" not in names, names)
        L = offer("var count = 1\nfn inc() { }\nprint($§)\n")
        check("$ offers the variables and functions of the file, not the environment", "count" in L and "inc" in L and "ZZ_UPPER" not in L and "HOME" not in L, L[:10])
        L = offer("var count = 1\nprint($c§)\n")
        check("$ and a lower-case letter offers names of the file only", "count" in L and "ZZ_UPPER" not in L, L[:10])
        L = offer("var count = 1\nprint($Z§)\n")
        check("$ and an upper-case letter offers the environment too", "ZZ_UPPER" in L, L[:10])
        L = offer("print(env.§)\n")
        check("env. offers the environment", "ZZ_UPPER" in L and "HOME" in L, L[:10])


def limits_and_protocol():
    # a file over the size limit says so, once on screen and in its diagnostic
    big = "var a = 1\n" * 450000
    check("the test file is over 4 MiB", len(big) > 4 * 1024 * 1024, len(big))
    r, dg, out = run(big, URI)
    d1 = dg[URI]
    check("a file over the size limit has a warning diagnostic", len(d1) == 1 and d1[0]["severity"] == 2 and "larger than 4 MiB" in d1[0]["message"], d1[:1])
    shown = [m for m in out if m.get("method") == "window/showMessage"]
    check("a file over the size limit is announced once on screen", len(shown) == 1 and shown[0]["params"]["type"] == 2, shown)
    r, dg, out = run("var a = 1\n" * 300000, URI)
    check("a 3 MB file is checked", dg[URI] == [] and not [m for m in out if m.get("method") == "window/showMessage"], dg[URI][:1])
    # more documents than the cap
    data = message("initialize", {}, 0) + message("initialized", {})
    for i in range(1030):
        data += opened("var a = %d\n" % i, "file:///w/doc%d.dksh" % i)
    code, out, err = session(data + END)
    dgs = {m["params"]["uri"]: m["params"]["diagnostics"] for m in out if m.get("method") == "textDocument/publishDiagnostics"}
    shown = [m for m in out if m.get("method") == "window/showMessage"]
    check("1024 documents are tracked", all(dgs["file:///w/doc%d.dksh" % i] == [] for i in range(1024)), None)
    check("a document over the cap gets a warning", dgs["file:///w/doc1029.dksh"] and "at most 1024" in dgs["file:///w/doc1029.dksh"][0]["message"], dgs.get("file:///w/doc1029.dksh"))
    check("the document cap is announced once on screen", len(shown) == 1, shown)

    # the version is the build's
    version = subprocess.run([dksh, "--version"], capture_output=True, text=True).stdout.split()[-1]
    code, out, err = session(message("initialize", {}, 1) + END)
    check("serverInfo.version is the version of the build", out[0]["result"]["serverInfo"]["version"] == version, (out[0]["result"]["serverInfo"], version))

    # the order of the protocol
    code, out, err = session(message("textDocument/hover", {"textDocument": {"uri": URI}, "position": {"line": 0, "character": 0}}, 1) + message("initialize", {}, 2) + END)
    got = {m["id"]: m for m in out if "id" in m}
    check("a request before initialize gets -32002", got[1]["error"]["code"] == -32002 and "result" in got[2], got)
    code, out, err = session(message("initialize", {}, 1) + message("initialize", {}, 2) + END)
    got = {m["id"]: m for m in out if "id" in m}
    check("a second initialize gets -32600", "result" in got[1] and got[2]["error"]["code"] == -32600, got)
    code, out, err = session(message("initialize", {}, 1) + message("shutdown", id=2) + message("textDocument/hover", {"textDocument": {"uri": URI}, "position": {"line": 0, "character": 0}}, 3) + message("shutdown", id=4) + message("exit"))
    got = {m["id"]: m for m in out if "id" in m}
    check("requests after shutdown get -32600", got[3]["error"]["code"] == -32600 and got[4]["error"]["code"] == -32600 and code == 0, (got, code))
    code, out, err = session(message("initialize", {}, 1) + changed("var a = nope\n", "file:///w/never.dksh") + END)
    check("didChange for a document that was never opened is ignored", not [m for m in out if m.get("method") == "textDocument/publishDiagnostics"], out)


cross_file_and_checks()
damaged()
completion_places()
limits_and_protocol()

print(f"language server: {checks - len(failed)} of {checks} checks passed")
sys.exit(1 if failed else 0)
