#!/usr/bin/env python3
"""The helper (dksh-ffi) given requests that no script of dksh makes but a damaged one could: a negative or tiny
pointer, a size below zero. Each must be answered with an error, and the helper must still be there after.
Usage: ffi_requests.py PATH-OF-dksh-ffi"""
import json, os, socket, struct, subprocess, sys, time
helper = sys.argv[1]
failures = 0
def ask(requests):
    a, b = socket.socketpair()
    p = subprocess.Popen([helper], preexec_fn=lambda: os.dup2(b.fileno(), 3), pass_fds=(3,), stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    b.close(); a.settimeout(5)
    def recv():
        h = a.recv(4)
        if len(h) < 4: return None
        n = struct.unpack("<I", h)[0]; d = b""
        while len(d) < n:
            x = a.recv(n - len(d))
            if not x: break
            d += x
        return json.loads(d) if d else None
    out = []
    try:
        for r in requests:
            d = json.dumps(r).encode(); a.sendall(struct.pack("<I", len(d)) + d)
            out.append(recv())
    finally:
        alive = p.poll() is None
        a.close(); time.sleep(0.05)
        if p.poll() is None: p.kill()
    return out, alive
for req in [{"op": "free", "ptr": -1}, {"op": "read", "ptr": -5, "size": 4}, {"op": "read", "ptr": 1, "size": 4},
            {"op": "write", "ptr": -1, "hex": "00"}, {"op": "write", "ptr": 8, "hex": "00"}, {"op": "read", "ptr": 0, "size": 4}]:
    out, alive = ask([req])
    first = out[0] if out else None
    ok = alive and isinstance(first, dict) and first.get("ok") is False
    print(("ok   " if ok else "FAIL ") + str(req) + ("" if ok else f"  {first!r} alive={alive}"))
    failures += not ok
out, alive = ask([{"op": "free", "ptr": 0}])
ok = alive and out and out[0] and out[0].get("ok") is True
print(("ok   " if ok else "FAIL ") + "free of 0 does nothing"); failures += not ok
print("%d failed" % failures); sys.exit(1 if failures else 0)
