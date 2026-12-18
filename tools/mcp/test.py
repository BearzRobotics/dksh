#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Talk to tools/mcp/server.dksh as an MCP client does. Usage: test.py DKSH"""
import json
import os
import select
import subprocess
import sys
import tempfile
import time

dksh = os.path.abspath(sys.argv[1])
server = os.path.join(os.path.dirname(os.path.abspath(__file__)), "server.dksh")
failures = []


def check(name, ok, detail=""):
    if not ok:
        failures.append(f"{name}: {detail}")


checked = subprocess.run([dksh, "-n", server], capture_output=True, text=True, timeout=60)
check("server checks clean", checked.returncode == 0 and checked.stderr == "", checked.stderr)

work = tempfile.TemporaryDirectory()
p = subprocess.Popen([dksh, server], stdin=subprocess.PIPE, stdout=subprocess.PIPE, cwd=work.name)
buffer = b""


def read(seconds=60):
    global buffer
    end = time.time() + seconds
    while b"\n" not in buffer:
        if not select.select([p.stdout], [], [], max(0, end - time.time()))[0]:
            raise SystemExit("mcp: no reply from the server")
        chunk = os.read(p.stdout.fileno(), 65536)
        if not chunk:
            raise SystemExit("mcp: the server ended")
        buffer += chunk
    line, buffer = buffer.split(b"\n", 1)
    return json.loads(line)


def write(line):
    p.stdin.write(line.encode() + b"\n")
    p.stdin.flush()


def request(method, params=None, id=1):
    message = {"jsonrpc": "2.0", "id": id, "method": method}
    if params is not None:
        message["params"] = params
    write(json.dumps(message))
    return read()


def call(script, **more):
    r = request("tools/call", {"name": "dksh", "arguments": {"script": script, **more}})
    result = r["result"]
    return result["content"][0]["text"], result["isError"]


r = request("initialize", {"protocolVersion": "2025-03-26"}, id="a")
check("initialize", r["id"] == "a" and r["result"]["protocolVersion"] == "2025-03-26"
      and "tools" in r["result"]["capabilities"], r)
r = request("initialize", {"protocolVersion": "1999-01-01"})
check("unknown protocol", r["result"]["protocolVersion"] == "2025-06-18", r)
# A notification gets no reply: the next line read must be the ping's.
write(json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}))
check("ping", request("ping", id=7) == {"jsonrpc": "2.0", "id": 7, "result": {}})

tools = request("tools/list")["result"]["tools"]
check("one tool", [t["name"] for t in tools] == ["dksh"], tools)
size = len(tools[0]["description"].encode())
check("description fits", size < 2048, size)

check("output", call("echo hi") == ("hi", False), call("echo hi"))
check("no output", call("var x = 1") == ("[no output]", False))
got = call("echo out; printErr(\"err\\n\"); exit(3)")
check("status and stderr", got == ("out\n[stderr]\nerr\n[exit status 3]", True), got)
got = call("var = ")
check("syntax error", got[1] and "error" in got[0], got)
check("stdin is empty", call("cat; echo end") == ("end", False), call("cat; echo end"))
check("state is not kept", call("env.MCP_TEST = 'x'") and call("echo ${env.MCP_TEST orelse 'unset'}")[0] == "unset")
os.mkdir(os.path.join(work.name, "-sub dir"))
got = call("echo ${path.base(cwd())}", cwd="-sub dir")
check("cwd", got == ("-sub dir", False), got)
got = call("echo ${path.base(cwd())}")
check("cwd restored", got[0] == os.path.basename(work.name), got)
got = call("echo no", cwd="/nonexistent")
check("bad cwd", got[1] and "nonexistent" in got[0], got)
start = time.time()
got = call("sleep 30", timeout=1)
check("timeout", got[1] and "timed out" in got[0] and time.time() - start < 10, got)
check("alive after timeout", call("echo ok") == ("ok", False))
got = call("print(text.repeat('a', 40000) + 'END')")
check("long output", len(got[0]) < 31000 and "left out" in got[0] and got[0].endswith("END"), len(got[0]))
got = call("printf '\\377\\n'")
check("invalid UTF-8", got == ("\ufffd", False), got)

# What the description tells the model is true.
for script, want in [
    ('var x = "a b"; printf "[%s]" $x "${x}" \'${x}\'', "[a b][a b][${x}]"),
    ('env.N = "v"; echo ${env.N}', "v"),
    ("false || echo other", "other"),
    ("if (status(false) == 0) { echo no } else { echo yes }", "yes"),
    ("for (i in 0..3) { print(i) }", "012"),
    ('fn add(a, b) { return a + b }\nprint(add(1, 2))', "3"),
    ('cat <<< """two"""', "two"),
    ('var c = capture(false); print(c.status)', "1"),
    ('print(@(echo a) |> map(x => x + "!"))', '["a!"]'),
    ('print([{"name": "b", "size": 2}, {"name": "a", "size": 1}] |> sortBy(.size) |> map(.name))', '["a", "b"]'),
]:
    got = call(script)
    check(script, got == (want, False), got)
got = call("false; echo after")
check("a failing command stops the script", got[1] and "[exit status" in got[0] and not got[0].startswith("after"), got)
for name in ("text.split text.join text.replace text.contains list.push len json.parse "
             "json.stringify file.read file.write isFile isDir path.base path.dir").split():
    check(f"help {name}", name in tools[0]["description"] and not call(f"help {name}")[1])

write("not json")
check("parse error", read()["error"]["code"] == -32700)
write("[1]")
check("not an object", read()["error"]["code"] == -32600)
check("unknown method", request("nope")["error"]["code"] == -32601)
check("unknown tool", request("tools/call", {"name": "x"})["error"]["code"] == -32602)
for bad in ({}, {"script": 1}, {"script": "", "timeout": 0}, {"script": "", "cwd": 1}):
    r = request("tools/call", {"name": "dksh", "arguments": bad})
    check(f"bad arguments {bad}", r.get("error", {}).get("code") == -32602, r)

p.stdin.close()
check("ends at end of input", p.wait(timeout=30) == 0, p.returncode)

for f in failures:
    print("FAIL", f)
print(f"mcp: {len(failures)} failures")
sys.exit(1 if failures else 0)
