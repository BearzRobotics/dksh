"""A writer of Windows event log files (.evtx), for tests: one or more 64 KiB chunks of records, each record binary XML
made of a template (System part and EventData) and typed substitution values. The first record of a chunk holds the
template definition inline, the later ones point back at it, as Windows writes them."""
import struct, uuid

CHUNK = 65536
T = {"null": 0, "str": 1, "u8": 4, "u16": 6, "i32": 7, "u32": 8, "i64": 9, "u64": 10, "bool": 13, "bin": 14, "guid": 15,
     "ft": 17, "sid": 19, "hex32": 20, "hex64": 21, "strs": 0x81}

def utf16(s): return s.encode("utf-16-le")
def filetime(unix): return int((unix + 11644473600) * 10000000)

def name_struct(name):
    return struct.pack("<IHH", 0, 0, len(name)) + utf16(name) + b"\0\0"

class Emit:
    """Binary XML for one element tree; `at` is the chunk offset where the bytes will sit, so inline names point at themselves."""
    def __init__(self, at): self.at = at; self.out = b""
    def put(self, b): self.out += b; self.at += len(b)
    def name(self):
        pass

def element(name, attrs, kids, at):
    """attrs: [(name, value)], value either a str literal or ("sub", id, type, optional); kids: elements, ("text", str) or ("sub", ...)."""
    e = Emit(at)
    e.put(bytes([0x41 if attrs else 0x01]) + struct.pack("<HII", 0xffff, 0, e.at + 11))
    e.put(name_struct(name))
    if attrs:
        body = b""
        # attribute list: its size, then each attribute
        start = e.at + 4
        a = Emit(start)
        for an, av in attrs:
            a.put(bytes([0x06]) + struct.pack("<I", a.at + 5)); a.put(name_struct(an)); a.put(value_token(av))
        e.put(struct.pack("<I", len(a.out))); e.put(a.out)
    if not kids:
        e.put(bytes([0x03])); return e.out
    e.put(bytes([0x02]))
    for k in kids:
        if isinstance(k, bytes): e.put(k)
        elif k[0] == "text": e.put(value_token(k[1]))
        elif k[0] == "sub": e.put(value_token(k))
        else: raise ValueError(k)
    e.put(bytes([0x04]))
    return e.out

def value_token(v):
    if isinstance(v, str): return bytes([0x05, 1]) + struct.pack("<H", len(v)) + utf16(v)
    _, i, ty, optional = (v + (False,))[:4]
    return bytes([0x0e if optional else 0x0d]) + struct.pack("<HB", i, T[ty] if isinstance(ty, str) else ty)

def event_template(at, fields):
    """The template body for System + EventData. Substitutions 0..9 are the System values, then one per EventData field."""
    # nested elements need absolute offsets: build inside out by tracking position
    def build(name, attrs, kid_makers, pos):
        # kid_makers: functions pos -> bytes, placed in order after the opening
        head = Emit(pos)
        probe = element(name, attrs, [("text", "")], pos)   # only to learn the header length
        # simplest: compute header length by building with no kids
        hdr = element(name, attrs, [], pos)[:-1]            # without the 0x03 close
        cur = pos + len(hdr) + 1
        body = b""
        for mk in kid_makers:
            b = mk(cur); body += b; cur += len(b)
        return hdr + bytes([0x02]) + body + bytes([0x04])
    sysk = [
        lambda p: element("Provider", [("Name", ("sub", 0, "str")), ("Guid", ("sub", 1, "guid", True))], [], p),
        lambda p: build("EventID", [], [lambda q: value_token(("sub", 2, "u16"))], p),
        lambda p: build("Level", [], [lambda q: value_token(("sub", 3, "u8"))], p),
        lambda p: element("TimeCreated", [("SystemTime", ("sub", 4, "ft"))], [], p),
        lambda p: build("EventRecordID", [], [lambda q: value_token(("sub", 5, "u64"))], p),
        lambda p: element("Execution", [("ProcessID", ("sub", 6, "u32")), ("ThreadID", ("sub", 7, "u32"))], [], p),
        lambda p: build("Channel", [], [lambda q: value_token(("sub", 8, "str"))], p),
        lambda p: build("Computer", [], [lambda q: value_token(("sub", 9, "str"))], p),
        lambda p: element("Security", [("UserID", ("sub", 10, "sid"))], [], p),
    ]
    data = []
    for n, (name, ty) in enumerate(fields):
        idx = 11 + n
        attrs = [("Name", name)] if name else []
        data.append(lambda p, attrs=attrs, idx=idx, ty=ty: build("Data", attrs, [lambda q: value_token(("sub", idx, ty, True))], p))
    return build("Event", [], [
        lambda p: build("System", [], sysk, p),
        lambda p: build("EventData", [], data, p),
    ], at)

def record(chunk_pos, rec_id, ev, fields, def_off):
    """One event record. def_off None: the template definition goes inline here; else it points back at that chunk offset."""
    at = chunk_pos + 24                       # the binary XML starts after the 24 byte record header
    frag = bytes([0x0f, 1, 1, 0])
    inst_at = at + 4
    values = [
        (utf16(ev["provider"]), "str"),
        (uuid.UUID(ev["guid"]).bytes_le if ev.get("guid") else None, "guid"),
        (struct.pack("<H", ev["id"]), "u16"),
        (struct.pack("<B", ev["level"]), "u8"),
        (struct.pack("<q", filetime(ev["time"])), "ft"),
        (struct.pack("<Q", rec_id), "u64"),
        (struct.pack("<I", ev.get("pid", 4)), "u32"),
        (struct.pack("<I", ev.get("tid", 8)), "u32"),
        (utf16(ev["channel"]), "str"),
        (utf16(ev["computer"]), "str"),
        (bytes([1, 5, 0, 0, 0, 0, 0, 5]) + struct.pack("<IIIII", 21, 1, 2, 3, ev.get("rid", 1001)), "sid"),
    ]
    for name, ty in fields:
        v = ev["data"].get(name) if name else ev["unnamed"].pop(0)
        if v is None: values.append((None, ty)); continue
        if ty == "str": raw = utf16(v)
        elif ty in ("u32", "hex32"): raw = struct.pack("<I", v)
        elif ty == "bool": raw = struct.pack("<I", 1 if v else 0)
        elif ty == "ft": raw = struct.pack("<q", filetime(v))
        elif ty == "bin": raw = bytes(v)
        elif ty == "i64": raw = struct.pack("<q", v)
        elif ty == "strs": raw = b"".join(utf16(s) + b"\0\0" for s in v)
        else: raise ValueError(ty)
        values.append((raw, "strs" if ty == "strs" else ty))
    ty_code = lambda t: 0x81 if t == "strs" else T[t]
    desc = b"".join(struct.pack("<HBB", len(v) if v is not None else 0, ty_code(t), 0) for v, t in values)
    vals = b"".join(v for v, _ in values if v is not None)
    if def_off is None:
        defpos = inst_at + 10
        body = event_template(defpos + 24 + 4, fields)              # +4: the fragment header inside the definition
        definition = struct.pack("<I", 0) + b"\0" * 16 + struct.pack("<I", len(body) + 4) + bytes([0x0f, 1, 1, 0]) + body
        inst = bytes([0x0c, 1]) + struct.pack("<II", 7, defpos) + definition
    else:
        inst = bytes([0x0c, 1]) + struct.pack("<II", 7, def_off)
    xml = frag + (inst if def_off is not None else inst) + struct.pack("<I", len(values)) + desc + vals
    size = 24 + len(xml) + 4
    rec = b"\x2a\x2a\x00\x00" + struct.pack("<IQQ", size, rec_id, filetime(ev["time"])) + xml + struct.pack("<I", size)
    return rec, (inst_at + 10 if def_off is None else None)

def build(events, fields, first_record=1):
    """events: dicts {provider, guid?, id, level, time, channel, computer, pid?, tid?, rid?, data: {name: value}, unnamed: [..]}.
    fields: [(name or None, type)] the EventData layout every event shares. Chunks fill up and a new one starts."""
    chunks = []
    cur = bytearray(CHUNK); pos = 512; def_off = None; first = None; last = None; first_id = None
    def seal():
        nonlocal cur
        cur[0:8] = b"ElfChnk\0"
        struct.pack_into("<QQQQIII", cur, 8, first_id, last, first_id, last, 128, last_off, pos)
        chunks.append(bytes(cur))
    last_off = 512
    for i, ev in enumerate(events):
        rid = first_record + i
        ev = dict(ev); ev["unnamed"] = list(ev.get("unnamed", []))
        rec, d = record(pos, rid, dict(ev, unnamed=list(ev["unnamed"])), fields, def_off)
        if pos + len(rec) > CHUNK:
            seal(); cur = bytearray(CHUNK); pos = 512; def_off = None; first_id = None
            rec, d = record(pos, rid, dict(ev, unnamed=list(ev["unnamed"])), fields, None)
        if first_id is None: first_id = rid
        if def_off is None: def_off = d
        cur[pos:pos + len(rec)] = rec; last_off = pos; pos += len(rec); last = rid
    seal()
    head = bytearray(4096)
    head[0:8] = b"ElfFile\0"
    struct.pack_into("<QQQIHHHH", head, 8, 0, len(chunks) - 1, first_record + len(events), 128, 2, 3, 4096, len(chunks))
    return bytes(head) + b"".join(chunks)

FIELDS = [("TargetUser", "str"), ("Count", "u32"), ("Code", "hex32"), ("Ok", "bool"), ("When", "ft"), ("Blob", "bin"), ("Big", "i64"), (None, "str"), ("Names", "strs")]

def sample_events(n=6, t0=1700000000):
    out = []
    for i in range(n):
        out.append({"provider": ["Microsoft-Windows-Kernel-General", "Service Control Manager", "Disk"][i % 3], "guid": "A68CA8B7-004F-D7B6-A698-07E2DE0F1F5D" if i % 3 == 0 else None,
                    "id": [12, 7036, 7, 41, 6008, 1074][i % 6], "level": [4, 4, 2, 1, 3, 4][i % 6], "time": t0 + i * 60.5, "channel": "System", "computer": "WIN-Ünï",
                    "pid": 100 + i, "tid": 200 + i, "rid": 1000 + i,
                    "data": {"TargetUser": "user%d Ünï ☃" % i, "Count": i, "Code": 0xc000000d + i, "Ok": i % 2 == 0, "When": t0 + 5, "Blob": [1, 2, 255], "Big": -(2 ** 40) - i, "Names": ["a", "b%d" % i]},
                    "unnamed": ["free text %d" % i]})
    return out

if __name__ == "__main__":
    import sys
    open(sys.argv[1], "wb").write(build(sample_events(int(sys.argv[2]) if len(sys.argv) > 2 else 6), FIELDS))
