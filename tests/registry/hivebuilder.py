"""A writer of registry hive files (regf), for tests: keys, values of every type, big data, the subkey list
kinds (lf, lh, li, ri). Nothing a real Windows would not read, and hivex (hivexsh) reads what it writes."""
import struct

def filetime(unix):
    return (unix + 11644473600) * 10000000

REG = {"none": 0, "sz": 1, "expand": 2, "binary": 3, "dword": 4, "dword_be": 5, "link": 6, "multi": 7, "qword": 11}

class Key:
    def __init__(self, name, written=1655512000, list_kind="lh"):
        self.name, self.written, self.list_kind = name, written, list_kind
        self.values, self.children = [], []
    def key(self, name, **kw):
        k = Key(name, **kw); self.children.append(k); return k
    def value(self, name, kind, data):
        self.values.append((name, kind, data)); return self

def is_ascii(s):
    return all(ord(c) < 128 for c in s)

def encode_data(kind, data):
    if kind in ("sz", "expand", "link"):
        return (data + "\0").encode("utf-16-le")
    if kind == "multi":
        return ("\0".join(data) + "\0\0").encode("utf-16-le") if data else b"\0\0\0\0"
    if kind == "dword": return struct.pack("<I", data)
    if kind == "dword_be": return struct.pack(">I", data)
    if kind == "qword": return struct.pack("<q", data)
    return bytes(data)

class Builder:
    def __init__(self):
        self.cells = bytearray()
    def alloc(self, data):
        size = (len(data) + 4 + 7) & ~7
        off = len(self.cells) + 32          # the bin header is 32 bytes
        self.cells += struct.pack("<i", -size) + data + b"\0" * (size - 4 - len(data))
        return off
    def patch(self, off, at, fmt, *vals):
        struct.pack_into(fmt, self.cells, off - 32 + 4 + at, *vals)

    def put_value(self, name, kind, data):
        raw = encode_data(kind, data)
        nm = name.encode("latin-1") if is_ascii(name) else name.encode("utf-16-le")
        flags = 1 if is_ascii(name) else 0
        if len(raw) <= 4:
            field, length = (struct.unpack("<I", raw.ljust(4, b"\0"))[0] if raw else 0), len(raw) | 0x80000000
        elif len(raw) > 16344:
            segs = [raw[i:i + 16344] for i in range(0, len(raw), 16344)]
            offs = [self.alloc(s) for s in segs]
            lst = self.alloc(b"".join(struct.pack("<I", o) for o in offs))
            field, length = self.alloc(b"db" + struct.pack("<HI", len(segs), lst)), len(raw)
        else:
            field, length = self.alloc(raw), len(raw)
        return self.alloc(b"vk" + struct.pack("<HIIIHH", len(nm), length, field, REG[kind], flags, 0) + nm)

    def put_list(self, kind, offs, names):
        if kind == "li":
            return self.alloc(b"li" + struct.pack("<H", len(offs)) + b"".join(struct.pack("<I", o) for o in offs))
        if kind == "ri":
            half = max(1, len(offs) // 2)
            parts = [self.put_list("lh", offs[:half], names[:half]), self.put_list("lh", offs[half:], names[half:])] if len(offs) > 1 else [self.put_list("lh", offs, names)]
            return self.alloc(b"ri" + struct.pack("<H", len(parts)) + b"".join(struct.pack("<I", o) for o in parts))
        out = b""
        for o, n in zip(offs, names):
            if kind == "lh":
                h = 0
                for c in n.upper(): h = (h * 37 + ord(c)) & 0xffffffff
                out += struct.pack("<II", o, h)
            else:
                out += struct.pack("<I", o) + n.encode("latin-1")[:4].ljust(4, b"\0")
        return self.alloc(kind.encode() + struct.pack("<H", len(offs)) + out)

    def put_key(self, key, parent, root=False):
        kids = [self.put_key(c, 0) for c in key.children]
        vals = [self.put_value(*v) for v in key.values]
        nm = key.name.encode("latin-1") if is_ascii(key.name) else key.name.encode("utf-16-le")
        flags = (0x20 if is_ascii(key.name) else 0) | (0x04 if root else 0)
        sub = self.put_list(key.list_kind, kids, [c.name for c in key.children]) if kids else 0xffffffff
        vl = self.alloc(b"".join(struct.pack("<I", v) for v in vals)) if vals else 0xffffffff
        nk = self.alloc(b"nk" + struct.pack("<HQIIIIIIIIIIIIIIIHH", flags, filetime(key.written), 0, parent, len(kids), 0, sub & 0xffffffff, 0xffffffff,
                                           len(vals), vl & 0xffffffff, 0xffffffff, 0xffffffff, 0, 0, 0, 0, 0, len(nm), 0) + nm)
        for k in kids: self.patch(k, 16, "<I", nk)
        return nk

def build(root, name="test"):
    b = Builder()
    root_off = b.put_key(root, 0xffffffff, root=True)
    body = bytes(b.cells)
    total = (len(body) + 32 + 4095) & ~4095
    hbin = b"hbin" + struct.pack("<II", 0, total) + b"\0" * 20 + body
    pad = total - len(hbin)
    if pad: hbin += struct.pack("<i", pad) + b"\0" * (pad - 4)   # the rest is one free cell
    head = bytearray(4096)
    head[0:4] = b"regf"
    struct.pack_into("<IIQIIII", head, 4, 1, 1, filetime(1655512000), 1, 5, 0, 1)
    struct.pack_into("<III", head, 36, root_off, total, 1)
    head[48:48 + 2 * len(name)] = name.encode("utf-16-le")
    x = 0
    for i in range(0, 508, 4): x ^= struct.unpack_from("<I", head, i)[0]
    struct.pack_into("<I", head, 508, x)
    return bytes(head) + hbin

def sample(product="Windows 10 Pro"):
    """The hive the tests read: a SOFTWARE-like tree."""
    r = Key("ROOT")
    msk = r.key("Microsoft")
    ms = msk.key("Windows NT").key("CurrentVersion", written=1655526400)
    ms.value("ProductName", "sz", product).value("CurrentBuild", "sz", "19045").value("InstallDate", "dword", 1600000000)
    ms.value("", "sz", "default text").value("Path", "expand", "%SystemRoot%\\system32").value("Files", "multi", ["a.txt", "b.txt"])
    ms.value("Blob", "binary", bytes([0, 1, 2, 255])).value("Q", "qword", 2 ** 40 + 5).value("BE", "dword_be", 0x01020304).value("Empty", "none", b"")
    ms.value("Ünicode", "sz", "Ünïcode ☃ 😀").value("Big", "binary", bytes(range(256)) * 100)
    win = msk.key("Windows").key("CurrentVersion")
    run = win.key("Run")
    run.value("OneDrive", "sz", "\"C:\\Program Files\\OneDrive\\OneDrive.exe\" /background")
    prog = win.key("Uninstall")
    for n, v in (("7-Zip", "23.01"), ("Firefox", "120.0")):
        prog.key(n).value("DisplayName", "sz", n).value("DisplayVersion", "sz", v).value("EstimatedSize", "dword", 5000)
    prog.key("KB123").value("ParentKeyName", "sz", "OperatingSystem")
    un = r.key("Uninstall", list_kind="li")
    for n in ("Zeta", "alpha", "Beta", "gamma"):
        un.key(n, list_kind="lf").value("DisplayName", "sz", n + " program").value("EstimatedSize", "dword", len(n) * 1000)
    many = r.key("Many", list_kind="ri")
    for i in range(40): many.key("k%02d" % i).value("n", "dword", i)
    r.key("Ключ").value("значение", "sz", "да")
    return r

if __name__ == "__main__":
    import sys
    open(sys.argv[1], "wb").write(build(sample()))


def headersum(head):
    x = 0
    for i in range(0, 508, 4): x ^= struct.unpack_from("<I", head, i)[0]
    return x

def with_sequences(hive, seq1, seq2):
    h = bytearray(hive)
    struct.pack_into("<II", h, 4, seq1, seq2)
    struct.pack_into("<I", h, 508, headersum(h))
    return bytes(h)

def marvin32(data, seed=0x82EF4D887A4E55C5):
    """The hash Windows puts in every log entry (the same Marvin32 as .NET, as a 64-bit value)."""
    M = 0xffffffff
    rotl = lambda x, n: ((x << n) | (x >> (32 - n))) & M
    def block(a, b):
        b ^= a; a = rotl(a, 20); a = (a + b) & M; b = rotl(b, 9); b ^= a; a = rotl(a, 27); a = (a + b) & M; b = rotl(b, 19)
        return a, b
    a, b = seed & M, seed >> 32
    for i in range(len(data) // 4):
        a = (a + struct.unpack_from("<I", data, i * 4)[0]) & M; a, b = block(a, b)
    rem = data[len(data) // 4 * 4:]
    last = 0x80 << (8 * len(rem))
    for i, c in enumerate(rem): last |= c << (8 * i)
    a = (a + last) & M; a, b = block(a, b); a, b = block(a, b)
    return (b << 32) | a

def log_entry(old, new, seq, torn=False):
    """One transaction log entry (current format) holding every 4096 byte page of `new` that differs from `old`."""
    pages = []
    for off in range(4096, len(new), 4096):
        if old[off:off + 4096] != new[off:off + 4096]:
            pages.append(off - 4096)
    refs = b"".join(struct.pack("<II", o, 4096) for o in pages)
    data = b"".join(new[o + 4096:o + 8192] for o in pages)
    body = b"HvLE" + struct.pack("<IIIII", 0, 0, seq, len(new) - 4096, len(pages)) + struct.pack("<QQ", 0, 0) + refs + data
    size = (len(body) + 511) & ~511
    body = body[:4] + struct.pack("<I", size) + body[8:]
    body += b"\0" * (size - len(body))
    body = body[:24] + struct.pack("<Q", marvin32(body[40:])) + body[32:]      # Hash-1: everything after the 40 byte header
    body = body[:32] + struct.pack("<Q", marvin32(body[:32])) + body[40:]     # Hash-2: the first 32 bytes, Hash-1 among them
    if torn:      # the power went while the pages were being written: the last of them is not there
        body = body[:-1024] + b"\0" * 1024
    return body

def dirty_pair(old, new, torn=False):
    """A hive that was being flushed when the power went (sequences 2 and 1, the old pages) and its log: one entry, with the
    sequence the hive last completed (1), holding the new pages, as the logs of real hives start."""
    primary = with_sequences(old, 2, 1)
    head = bytearray(512); head[0:4] = b"regf"; struct.pack_into("<II", head, 4, 1, 1)
    return primary, bytes(head) + log_entry(old, new, 1, torn)
