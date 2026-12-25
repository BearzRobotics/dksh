#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""`dksh --lsp` and `dksh --dap` given broken and hostile input: they must not crash, hang or run away.

Fixed cases (bad headers, a length that is not a number or is huge, truncated bodies, JSON that is not JSON or
is nested too deep, requests in the wrong order, positions far outside the text), then the bytes of a valid
session mutated at random (the seed is fixed, so a failure can be repeated; pass another to look wider).
A server may answer with an error and end with status 0 or 1 at the end of its input; a signal, a panic, a
hang over 10 seconds or more than a gigabyte of memory is a failure.

usage: tests/fuzz_servers.py [path/to/dksh] [mutations per server, default 150] [seed, default 7]
"""
import json
import os
import random
import resource
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "zig-out/usr/bin/dksh")
MUTATIONS = int(sys.argv[2]) if len(sys.argv) > 2 else 150
SEED = int(sys.argv[3]) if len(sys.argv) > 3 else 7
rnd = random.Random(SEED)
failures = []


def frame(o):
    b = json.dumps(o).encode()
    return b"Content-Length: %d\r\n\r\n" % len(b) + b


def limits():
    resource.setrlimit(getattr(resource, "RLIMIT_AS", None) or resource.RLIMIT_DATA, (1 << 30, 1 << 30))


def run(mode, data, cwd):
    try:
        p = subprocess.run([DKSH, mode], input=data, capture_output=True, timeout=10, cwd=cwd, preexec_fn=limits)
    except subprocess.TimeoutExpired:
        return "hang"
    if p.returncode not in (0, 1):
        return "status %d" % p.returncode
    if b"panic" in p.stderr:
        return "panic: " + p.stderr.decode("utf-8", "replace").strip().splitlines()[0][:120]
    return None


def check(name, problem):
    if problem:
        failures.append(name)
        print("FAIL %s: %s" % (name, problem))


def lsp_cases(uri):
    init = frame({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"capabilities": {}}})
    opened = frame({"jsonrpc": "2.0", "method": "textDocument/didOpen", "params": {"textDocument": {"uri": uri, "text": "var a = 1\nprint(a +)\nfn f(x) { return x }\n", "version": 1, "languageId": "dksh"}}})

    def call(i, method, params):
        return frame({"jsonrpc": "2.0", "id": i, "method": method, "params": params})
    doc = {"textDocument": {"uri": uri}}
    session = init + opened
    for i, m in enumerate(["completion", "hover", "definition", "signatureHelp", "references", "documentSymbol", "formatting", "rename", "codeAction"], 2):
        session += call(i, "textDocument/" + m, dict(doc, position={"line": 1, "character": 8}, newName="b", options={"tabSize": 4}, range={"start": {"line": 0, "character": 0}, "end": {"line": 1, "character": 3}}, context={"diagnostics": []}))
    session += frame({"jsonrpc": "2.0", "id": 99, "method": "shutdown"}) + frame({"jsonrpc": "2.0", "method": "exit"})
    far = {"line": 99999, "character": 99999}
    cases = {
        "bad length": b"Content-Length: abc\r\n\r\n{}",
        "huge length": b"Content-Length: 99999999999\r\n\r\n{}",
        "negative length": b"Content-Length: -5\r\n\r\n{}",
        "truncated body": b"Content-Length: 100\r\n\r\n{\"a\":",
        "no header": b"{\"jsonrpc\":\"2.0\"}",
        "not json": b"Content-Length: 5\r\n\r\n{{{{{",
        "null method": frame({"jsonrpc": "2.0", "id": 2, "method": None}),
        "params of the wrong type": init + frame({"jsonrpc": "2.0", "id": 2, "method": "textDocument/completion", "params": 5}),
        "change outside the text": init + opened + frame({"jsonrpc": "2.0", "method": "textDocument/didChange", "params": {"textDocument": {"uri": uri, "version": 2}, "contentChanges": [{"range": {"start": far, "end": {"line": 0, "character": 0}}, "text": "zz"}]}}),
        "position far outside": init + opened + call(3, "textDocument/completion", dict(doc, position=far)) + call(4, "textDocument/hover", dict(doc, position=far)),
        "unknown document": init + call(3, "textDocument/hover", {"textDocument": {"uri": "file:///nope"}, "position": {"line": 0, "character": 0}}),
        "shutdown twice": init + frame({"jsonrpc": "2.0", "id": 4, "method": "shutdown"}) * 2 + frame({"jsonrpc": "2.0", "method": "exit"}),
        "nested too deep": b"Content-Length: 4003\r\n\r\n" + b"[" * 2000 + b"]" * 2001,
        "binary": bytes(random.Random(1).randrange(256) for _ in range(5000)),
    }
    return cases, session


def dap_cases(script):
    def req(seq, cmd, a=None):
        return frame({"seq": seq, "type": "request", "command": cmd, "arguments": a or {}})
    init = req(1, "initialize")
    session = init + req(2, "setBreakpoints", {"source": {"path": script}, "breakpoints": [{"line": 2}, {"line": 3, "condition": "a > 0"}]}) + req(3, "launch", {"program": script}) + req(4, "configurationDone") + req(5, "threads") + req(6, "stackTrace", {"threadId": 1}) + req(7, "scopes", {"frameId": 0}) + req(8, "variables", {"variablesReference": 1}) + req(9, "evaluate", {"expression": "a"}) + req(10, "next", {"threadId": 1}) + req(11, "continue", {"threadId": 1}) + req(12, "disconnect")
    cases = {
        "initialize only": init,
        "missing program": init + req(2, "launch", {"program": "/nonexistent.dksh"}) + req(3, "configurationDone") + req(4, "disconnect"),
        "no program": init + req(2, "launch", {}) + req(3, "disconnect"),
        "lines that do not exist": init + req(2, "setBreakpoints", {"source": {"path": script}, "breakpoints": [{"line": -5}, {"line": 99999}, {"line": 0}]}) + req(3, "disconnect"),
        "a condition that does not parse": init + req(2, "setBreakpoints", {"source": {"path": script}, "breakpoints": [{"line": 3, "condition": "((("}]}) + req(3, "launch", {"program": script}) + req(4, "configurationDone") + req(5, "disconnect"),
        "asks before launching": init + req(2, "stackTrace", {"threadId": 1}) + req(3, "scopes", {"frameId": 99}) + req(4, "variables", {"variablesReference": 77}) + req(5, "disconnect"),
        "steps before launching": init + req(2, "next", {"threadId": 1}) + req(3, "continue", {"threadId": 1}) + req(4, "stepIn", {"threadId": 1}) + req(5, "disconnect"),
        "unknown command": init + req(2, "zzz") + req(3, "disconnect"),
        "evaluate that does not parse": init + req(2, "launch", {"program": script, "stopOnEntry": True}) + req(3, "configurationDone") + req(4, "evaluate", {"expression": "1 +"}) + req(5, "disconnect"),
        "not json": b"Content-Length: 9\r\n\r\nnot json!",
        "binary": bytes(random.Random(2).randrange(256) for _ in range(4000)),
    }
    return cases, session


def mutate(data):
    d = bytearray(data)
    for _ in range(rnd.randint(1, 8)):
        op = rnd.randrange(5)
        pos = rnd.randrange(len(d) + 1)
        if op == 0 and d:
            del d[pos % len(d):pos % len(d) + rnd.randint(1, 20)]
        elif op == 1:
            d[pos:pos] = rnd.choice([b"{", b"}", b"[", b"]", b"\"", b"\\", b"null", b"-1", b"99999999999999999999", b"\r\n\r\n", b"Content-Length: ", b"\xff", b"\x00"])
        elif op == 2 and d:
            d[pos % len(d)] = rnd.randrange(256)
        elif op == 3 and d:
            a = pos % len(d)
            d[a:a] = d[a:a + rnd.randint(1, 60)]
        elif op == 4:
            d = d[:pos]
    return bytes(d)


def main():
    work = tempfile.mkdtemp(prefix="fuzz-servers-")
    script = os.path.join(work, "t.dksh")
    open(script, "w").write("var a = 1\nfn f(x) { return x + 1 }\nprint(f(a), \"\\n\")\n")
    uri = "file://" + script
    total = 0
    for mode, (cases, session) in (("--lsp", lsp_cases(uri)), ("--dap", dap_cases(script))):
        for name, data in cases.items():
            check("%s: %s" % (mode, name), run(mode, data, work))
            total += 1
        for i in range(MUTATIONS):
            data = mutate(session)
            problem = run(mode, data, work)
            total += 1
            if problem:
                path = os.path.join(work, "failing-%s-%d.bin" % (mode.strip("-"), i))
                open(path, "wb").write(data)
                check("%s: mutation %d (seed %d, input kept in %s)" % (mode, i, SEED, path), problem)
    print("\nserver fuzz: %d inputs, %d problems" % (total, len(failures)))
    return 1 if failures else 0


sys.exit(main())
