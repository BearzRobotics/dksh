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


def ask(text, *requests, env=None):
    data = message("initialize", {}, 0) + message("initialized", {}) + opened(text)
    code, out, err = session(data + b"".join(requests) + END, env=env)
    check("exit status", code == 0, (code, err))
    results = {m["id"]: m.get("result", m.get("error")) for m in out if "id" in m}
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
    wanted = {"greet", "LIMIT", "Point", "print", "while", "cd", "path", "m"}
    check("completion of names", wanted <= labels, wanted - labels)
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
    out = answered(message("workspace/nothing", {}, 5), "after an unknown request")
    check("unknown request gets an error", out[0]["error"]["code"] == -32601, out[0])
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
        check(f"fuzz seed {seed + round}", ok and not err, (code, err[-600:]))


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
    check("completion offers else, catch, finally, extends, in, orelse, as, pub, true, false, null",
          {"else", "catch", "finally", "extends", "in", "orelse", "as", "pub", "true", "false", "null"} <= labels, None)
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
        check("completion of a path lists a directory", {"notes.txt", "docs"} <= labels_of("cat ~/\n", 0, 6), None)
        check("completion of a path keeps to the prefix", labels_of("cat ~/no\n", 0, 8) == {"notes.txt"}, None)
        check("completion of env. names the environment", "ZZ_FIXTURE" in labels_of("print(env.ZZ\n", 0, 12), None)
        check("completion of a date offers its fields and a regex its methods", {"year", "unix", "matchAll"} <= labels_of("var d = time.now()\nd.ye\n", 1, 4), None)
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

print(f"language server: {checks - len(failed)} of {checks} checks passed")
sys.exit(1 if failed else 0)
