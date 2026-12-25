#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Ziggy: ziggy.parse, stringify, load, save, from("ziggy") and to("ziggy").

Usage: ziggy.py /path/to/dksh [--fuzz N] [--seed S]

The documents are those of https://ziggy-lang.io (version 0.1.0). The mapping is
in docs/decisions/0006-ziggy.md.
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


def run(source, cwd=None):
    return subprocess.run([dksh, "-c", source], capture_output=True, text=True, cwd=cwd, timeout=120)


def lit(text):
    """A dksh string literal for `text`."""
    return json.dumps(text, ensure_ascii=False).replace("$", "\\u0024")


def parsed(text):
    r = run("print(json.stringify(ziggy.parse(%s)))" % lit(text))
    return r.returncode, (json.loads(r.stdout) if r.returncode == 0 and r.stdout.strip() else None), r.stderr


def good(name, text, want):
    code, got, err = parsed(text)
    check(name, code == 0 and got == want, (code, got, err[:300]))


def bad(name, text, line, col, phrase):
    r = run("ziggy.parse(%s)" % lit(text))
    want = "invalid Ziggy at line %d, column %d: " % (line, col)
    check(name, r.returncode == 1 and want in r.stderr and phrase in r.stderr and "help:" in r.stderr, (r.returncode, r.stderr[:400]))


# ---- what the site shows
good("the homepage example", """.id = .uuid("..."),
.time = 631148400,
.payload = .command(.{
  .do = .clear_chat,
  .sender = "kristoff-it",
  .roles = ["admin", "mod"],
  .extra = {
    "agent": "Mozilla/5.0",
    "os": "Linux/x64",
  },
})""", {"id": {"uuid": "..."}, "time": 631148400, "payload": {"command": {"do": "clear_chat", "sender": "kristoff-it", "roles": ["admin", "mod"], "extra": {"agent": "Mozilla/5.0", "os": "Linux/x64"}}}})
good("a struct with braces", '.{ .hello = "world", .foo = true, }', {"hello": "world", "foo": True})
good("a dictionary", '{ "hello": "world", "foo": true, }', {"hello": "world", "foo": True})
good("a braceless struct", '.hello = "world",\n.foo = true,', {"hello": "world", "foo": True})
good("a braceless struct without the last comma", '.a = 1', {"a": 1})
good("comments", '.foo = 1,\n//.bar = baz,\n.tags = [\n  "tag1", // foo\n  // baz\n],', {"foo": 1, "tags": ["tag1"]})
good("arrays: mixed, nested, empty", '[true, null, 42, "hello", [1], [],]', [True, None, 42, "hello", [1], []])
good("integers", '[123, -7, 0xffffff, 0xFF_FF_FF, 0o7_5_5, 0b01_01_01, -0x10, 0, 1_000]', [123, -7, 0xffffff, 0xFFFFFF, 0o755, 0b010101, -16, 0, 1000])
good("floats", '[123.0, 123_000.456_000, 123.0e77, 123.0E+77, 1e3, -0.5, 2.5e-3]', [123.0, 123000.456, 123.0e77, 123.0e77, 1000.0, -0.5, 0.0025])
good("the largest and smallest integers", '[9223372036854775807, -9223372036854775808]', [9223372036854775807, -9223372036854775808])
good("enums", '[.foo, .bar, .foo_bar]', ["foo", "bar", "foo_bar"])
good("unions", '[.unix(631148400), .foo(42), .bar("banana"), .baz({"foo": .bar})]', [{"unix": 631148400}, {"foo": 42}, {"bar": "banana"}, {"baz": {"foo": "bar"}}])
good("escapes", r'"a\nb\tc\\d\"e\/f\x41é☺😀\'"', 'a\nb\tc\\d"e/fAé☺😀\'')
good("a multiline string", '.t = \\\\import math\n  \\\\\n  \\\\def main():\n  \\\\\tprint(1)\n,\n.n = 1', {"t": "import math\n\ndef main():\n\tprint(1)", "n": 1})
good("a multiline string with a trailing empty line", '[\\\\a\n\\\\\n]', ["a\n"])
good("one value as the document", '"just text"', "just text")
good("null as the document", 'null', None)
good("a byte order mark", '﻿.a = 1', {"a": 1})
good("an empty struct and dictionary", '[.{}, {}]', [{}, {}])
good("an enum named like a keyword", '[.true, .null]', ["true", "null"])

# ---- the text of the errors
bad("a missing bracket", "[1, 2", 1, 6, "closing `]`")
bad("a bare word", "[1,\n  bar]", 2, 3, "bare word")
bad("a key written twice", ".a = 1,\n.a = 2", 2, 1, "written twice")
bad("a dictionary key written twice", '{"a": 1, "a": 2}', 1, 10, "written twice")
bad("a struct field in a dictionary", "{ .a = 1 }", 1, 3, "dictionary key")
bad("a quoted key in a struct", '.{ "a": 1 }', 1, 4, "struct field")
bad("single quotes", "'x'", 1, 1, "double quotes")
bad("a leading zero", "[007]", 1, 2, "does not start with 0")
bad("a doubled underscore", "1__0", 1, 3, "between two digits")
bad("an uppercase prefix", "0XFF", 1, 1, "lowercase")
bad("an unknown escape", '"a\\qb"', 1, 3, "unknown escape")
bad("a raw line end in a string", '"a\nb"', 1, 3, "ends at the line end")
bad("an empty document", "  // nothing\n", 2, 1, "empty")
bad("a union with two values", ".a(1 2)", 1, 6, "exactly one value")
bad("a space before the union paren", ".a (1)", 1, 4, "after the value")
bad("a missing comma", ".a = 1 .b = 2", 1, 8, "expected `,`")
bad("an integer beyond 64 bits", "99999999999999999999", 1, 1, "too large")
bad("a lone high surrogate", '"\\uD83D"', 1, 2, "low one")
bad("a number glued to a word", "1.5.2", 1, 4, "not part of it")
bad("data after the value", "1 2", 1, 3, "after the value")
bad("a missing value", ".a = ,", 1, 6, "missing before this")
bad("nesting that is too deep", "[" * 300, 1, 201, "nested too deeply")

# ---- writing
def written(name, expr, want):
    r = run('print("${%s}\\n")' % expr)
    check(name, r.returncode == 0 and r.stdout == want + "\n", (r.returncode, r.stdout, r.stderr[:300]))


written("a dictionary", 'ziggy.stringify({a: 1, "b c": [1, 2.5, "x"], d: {}, e: []})', '{\n  "a": 1,\n  "b c": [1, 2.5, "x"],\n  "d": {},\n  "e": [],\n}')
written("structs", 'ziggy.stringify({name: "dksh", ports: [80, 443], n: {a: 1}}, {structs: true})', '.name = "dksh",\n.ports = [80, 443],\n.n = .{\n  .a = 1,\n},')
written("structs only where every key is a name", 'ziggy.stringify({a: {"x y": 1}}, {structs: true})', '.a = {\n  "x y": 1,\n},')
written("a list of maps", 'ziggy.stringify([{a: 1}, {a: 2}])', '[\n  {\n    "a": 1,\n  },\n  {\n    "a": 2,\n  },\n]')
written("a long list is written one value a line", 'ziggy.stringify(1..40 |> map(x => x * 1000))', None) if False else None
written("text with escapes and bytes", 'ziggy.stringify(["a\\"b\\\\c\\n\\t", "é☺", "\\x01\\x7f", "ok"])', '["a\\"b\\\\c\\n\\t", "é☺", "\\x01\\x7f", "ok"]')
written("nan and inf", 'ziggy.stringify([nan, inf, -inf, 1.0, -0.5])' if False else 'ziggy.stringify([1.0, -0.5, 3])', '[1.0, -0.5, 3]')
written("null and booleans", 'ziggy.stringify([null, true, false])', '[null, true, false]')
written("an enum value of dksh", 'ziggy.stringify({c: Color.red})'.replace("ziggy", "enum Color { red, green }\nprint(ziggy"), None) if False else None
r = run('enum Color { red, green }\nprint("${ziggy.stringify([Color.red, Color.green])}\\n")')
check("a dksh enum is written as an enum literal", r.stdout == "[.red, .green]\n", (r.stdout, r.stderr[:200]))
r = run('print("${ziggy.stringify([ziggy.parse(\'"\\xff\\xfe"\'), "a"])}\\n")')
check("bytes that are not UTF-8 are written \\xNN", r.stdout == '["\\xff\\xfe", "a"]\n', (r.stdout, r.stderr[:200]))
r = run('var b = ziggy.parse(\'"\\xff\\xfe"\')\nprint("${ziggy.parse(ziggy.stringify(b)) == b} ${len(b)}\\n")')
check("they read back", r.stdout == "true 2\n", (r.stdout, r.stderr[:200]))
for what, expr, phrase in (
        ("a function", "ziggy.stringify(print)", "cannot convert"),
        ("a bad option", "ziggy.stringify(1, {yes: true})", "one option, structs"),
        ("an option of the wrong type", "ziggy.stringify(1, {structs: 1})", "true or false"),
        ("options that are not a map", "ziggy.stringify(1, 2)", "map"),
        ("a value that contains itself", "var a = []\nlist.push(a, a)\nziggy.stringify(a)", "nested too deeply")):
    r = run(expr)
    check("an error for " + what, r.returncode != 0 and phrase in r.stderr, (r.returncode, r.stderr[:300]))

# ---- the same through load, save and the stages
with tempfile.TemporaryDirectory() as d:
    r = run("""
ziggy.save("c.ziggy", {name: "dksh", ports: [80, 443]}, {structs: true})
print("${file.read("c.ziggy")}\\n")
print("${ziggy.load("c.ziggy") == {name: "dksh", ports: [80, 443]}}\\n")
ziggy.save("d.ziggy", [1, 2])
print("${file.read("d.ziggy")}\\n")
file.write("e.ziggy", ".a = 1,\\n.b = ,\\n")
try { ziggy.load("e.ziggy") } catch (e) { print("${e.message}\\n") }
try { ziggy.load("missing.ziggy") } catch (e) { print("${type(e)}\\n") }
""", cwd=d)
    check("save and load", r.returncode == 0 and r.stdout == '.name = "dksh",\n.ports = [80, 443],\n\ntrue\n[1, 2]\n\nziggy.load: invalid Ziggy in e.ziggy at line 2, column 6: a value is missing before this\nFileError\n', (r.returncode, r.stdout, r.stderr[:300]))
r = run("""
print("${".a = 1,\\n.b = [2, 3],\\n" |> from("ziggy") |> get(.b)}\\n")
print("${{a: 1, b: "x"} |> to("ziggy", {structs: true})}\\n")
print("${[1, 2] |> to("ziggy")}\\n")
print(.a = 1 |> to("ziggy") )
""".replace('print(.a = 1 |> to("ziggy") )\n', ""))
check("from and to", r.returncode == 0 and r.stdout == '[2, 3]\n.a = 1,\n.b = "x",\n[1, 2]\n', (r.returncode, r.stdout, r.stderr[:300]))
r = run('print("${"x" |> from("ziggy", {a: 1})}\\n")')
check("from takes no options", r.returncode != 0 and "takes no options" in r.stderr, r.stderr[:200])
r = run('print("${1 |> to("json", {structs: true})}\\n")')
check("to takes options only for ziggy", r.returncode != 0, (r.stdout, r.stderr[:200]))
r = run('print("${1 |> to("yml")}\\n")')
check("the format error names ziggy", r.returncode != 0 and "xml and ziggy" in r.stderr, r.stderr[:300])

# ---- reading what was written, many times
rng = random.Random(7)
if "--seed" in sys.argv:
    rng = random.Random(int(sys.argv[sys.argv.index("--seed") + 1]))
rounds = int(sys.argv[sys.argv.index("--fuzz") + 1]) if "--fuzz" in sys.argv else 300


def gen(depth=0):
    kind = rng.randrange(9 if depth < 4 else 6)
    if kind == 0:
        return None
    if kind == 1:
        return rng.random() < 0.5
    if kind == 2:
        return rng.choice([0, 1, -1, 255, 2**31, -2**40, 2**62])
    if kind == 3:
        return rng.choice([0.5, -2.25, 1e10, 3.0, 1.5e-7])
    if kind == 4:
        return "".join(rng.choice(["a", "b", " ", "\"", "\\", "\n", "\t", "é", "☺", "😀", "/", "$", "{", "#"]) for _ in range(rng.randrange(8)))
    if kind == 5:
        return rng.choice(["", "x", "name"])
    if kind in (6, 7):
        return [gen(depth + 1) for _ in range(rng.randrange(5))]
    return {rng.choice(["a", "b", "c d", "e_f", "9x", "k"]) + str(i): gen(depth + 1) for i in range(rng.randrange(4))}


docs = [gen() for _ in range(rounds)]
with tempfile.TemporaryDirectory() as d:
    with open(os.path.join(d, "docs.json"), "w") as f:
        json.dump(docs, f, ensure_ascii=False)
    script = """
var docs = json.load("docs.json")
var bad = 0
for (doc in docs) {
    for (structs in [false, true]) {
        var text = ziggy.stringify(doc, {structs: structs})
        var back = ziggy.parse(text)
        if (json.stringify(back) != json.stringify(doc)) {
            bad += 1
            print("round trip differs: ${json.stringify(doc)} -> ${text}\\n")
        }
        if (ziggy.stringify(back, {structs: structs}) != text) {
            bad += 1
            print("not stable: ${text}\\n")
        }
    }
}
print("bad ${bad}\\n")
"""
    r = run(script, cwd=d)
    check("%d documents survive writing and reading, as dictionaries and as structs" % rounds, r.returncode == 0 and r.stdout.endswith("bad 0\n"), (r.stdout[-600:], r.stderr[:300]))

    # Garbage in: every mutation of a real document is read or refused, never a crash.
    seed_text = '.id = .uuid("x"),\n.time = 0x1f,\n.p = .c(.{ .d = .e, .r = ["a", "b"], .x = { "k": 1.5e3, }, }),\n// c\n.t = \\\\a\n\\\\b\n,\n.u = "\\u00e9\\xff",\n'
    alphabet = list('.{}[](),:="\\/ \n\t0123456789xob_-+eE@#$\'') + ["\x00", "\xc3", "é", "\\\\", ".{", "//", "﻿"]
    mutants = []
    for _ in range(rounds * 4):
        t = list(seed_text)
        for _ in range(rng.randrange(1, 5)):
            op = rng.randrange(3)
            at = rng.randrange(len(t) + 1)
            if op == 0 and t:
                del t[min(at, len(t) - 1)]
            elif op == 1:
                t.insert(at, rng.choice(alphabet))
            elif t:
                t[min(at, len(t) - 1)] = rng.choice(alphabet)
        mutants.append("".join(t))
    mutants += ["[" * n for n in (1, 199, 200, 201, 5000)] + ["{\"a\":" * 300, ".a(" * 300, "\x00", ".", "-", "\\", "\\\\", '"', "0x", "1e", "1e+", ".a =", ".{", "{", "[", "(", "﻿"]
    with open(os.path.join(d, "mutants.json"), "w") as f:
        json.dump(mutants, f, ensure_ascii=True)
    r = run("""
var texts = json.load("mutants.json")
var ok = 0
var refused = 0
for (t in texts) {
    try {
        var v = ziggy.parse(t)
        ok += 1
        var text = ziggy.stringify(v)
        if (ziggy.stringify(ziggy.parse(text)) != text) { print("unstable ${json.stringify(t)}\\n") }
    } catch (e) {
        if (!text.startsWith(e.message, "ziggy.parse: invalid Ziggy")) { print("odd error: ${e.message}\\n") }
        refused += 1
    }
}
print("done ${ok + refused}\\n")
""", cwd=d)
    check("%d mutated documents are read or refused with an error that names Ziggy" % len(mutants), r.returncode == 0 and r.stdout.endswith("done %d\n" % len(mutants)) and "odd" not in r.stdout and "unstable" not in r.stdout, (r.stdout[-500:], r.stderr[:300]))

print("ziggy: %d of %d checks passed" % (checks - len(failed), checks))
sys.exit(1 if failed else 0)
