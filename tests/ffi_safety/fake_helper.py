#!/usr/bin/env python3
# A stand-in for dksh-ffi that misbehaves in the way FAKE_MODE says, to test what dksh does about it.
# It speaks the protocol on file descriptor 3: a 4-byte little-endian length, then a JSON object.
import json
import os
import struct
import sys

mode = os.environ.get("FAKE_MODE", "")
fd = 3


def read_exact(n):
    data = b""
    while len(data) < n:
        chunk = os.read(fd, n - len(data))
        if not chunk:
            sys.exit(0)
        data += chunk
    return data


def receive():
    (n,) = struct.unpack("<I", read_exact(4))
    return json.loads(read_exact(n))


def send(raw):
    os.write(fd, struct.pack("<I", len(raw)) + raw)


def say(obj):
    send(json.dumps(obj).encode())


good_hello = {"ok": True, "implementation": "dksh-ffi", "protocol": 1, "version": "0.0.0"}

req = receive()
if mode == "badproto":
    say({"ok": True, "implementation": "dksh-ffi", "protocol": 99, "version": "9.9.9"})
elif mode == "noproto":
    say({"ok": True})
elif mode == "junk":
    send(b"this is not json")
elif mode == "notmap":
    send(b"[1, 2]")
elif mode == "eof":
    sys.exit(0)  # no answer to hello at all
elif mode == "halfhello":
    os.write(fd, struct.pack("<I", 100) + b"{\"ok\": tr")
    sys.exit(0)
else:
    say(good_hello)
    req = receive()
    if mode == "vanish":
        sys.exit(0)  # a request, and the helper is gone
    if mode == "truncated":
        os.write(fd, struct.pack("<I", 100) + b"{\"ok\": true, \"pt")
        sys.exit(0)  # half of a reply
    if mode == "good":
        say({"ok": True, "ptr": 4096})
        while True:
            req = receive()
            say({"ok": True})
