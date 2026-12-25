#!/usr/bin/env python3
"""modules/evtx against event logs written by tests/evtx/evtxbuilder.py: every value type, several chunks (the template
definition is inline in the first record of a chunk and pointed at after that), the filters of evtx.read, damaged
files that must end in an answer or an error and never in a crash. With EVTX_LOGS=a.evtx:b.evtx (real logs, kept
out of the repository) each is also decoded whole and checked for sense. Usage: evtx_log.py [path of dksh]"""
import json, os, random, shutil, subprocess, sys, tempfile
here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(here, "evtx"))
import evtxbuilder as eb
root = os.path.dirname(here)
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
MODULE = os.path.join(root, "modules/evtx/evtx")
failed = []; checks = 0
def check(name, ok, got=None):
    global checks
    checks += 1
    if not ok:
        failed.append(name); print("FAIL", name, "" if got is None else repr(got)[:400])
work = tempfile.mkdtemp()
def run(script):
    s = os.path.join(work, "run.dksh")
    open(s, "w").write('import "%s" as evtx\n%s\n' % (MODULE, script))
    r = subprocess.run([DKSH, s], capture_output=True, text=True, timeout=300)
    return r
def js(path, expr):
    r = run('var lg = evtx.open("%s")\nprint(json.stringify(%s))' % (path, expr))
    return json.loads(r.stdout) if r.returncode == 0 else ("ERROR " + r.stderr)

events = eb.sample_events(6)
one = os.path.join(work, "one.evtx"); open(one, "wb").write(eb.build(events, eb.FIELDS))
got = js(one, "evtx.read(lg, {n: 100})")
check("six events read", isinstance(got, list) and len(got) == 6, got)
if isinstance(got, list) and len(got) == 6:
    for g, e in zip(got, events):
        check("event %d: id, level, provider, channel, computer" % g["record"], (g["id"], g["level"], g["provider"], g["channel"], g["computer"]) == (e["id"], e["level"], e["provider"], e["channel"], e["computer"]), g)
        check("event %d: time, process, thread" % g["record"], abs(g["time"] - e["time"]) < 0.01 and g["process"] == e["pid"] and g["thread"] == e["tid"], g)
    g = got[2]; d = events[2]["data"]
    check("data: text with non-ASCII letters, number, hex, bool, time, binary, 64 bit, string list",
          g["data"]["TargetUser"] == d["TargetUser"] and g["data"]["Count"] == 2 and g["data"]["Code"] == "0x%08x" % d["Code"] and g["data"]["Ok"] is True
          and abs(g["data"]["When"] - d["When"]) < 0.01 and g["data"]["Blob"] == "0102ff" and g["data"]["Big"] == d["Big"] and g["data"]["Names"] == ["a", "b2"], g["data"])
    check("values: the fields without a name", g["values"] == ["free text 2"], g["values"])
    check("level names", [x["level_name"] for x in got] == ["Information", "Information", "Error", "Critical", "Warning", "Information"][:0] + [eb.sample_events(6)[i]["level"] and ["LogAlways", "Critical", "Error", "Warning", "Information", "Verbose"][events[i]["level"]] for i in range(6)])
    check("the provider guid, and the user's SID", got[0]["provider_guid"] == "A68CA8B7-004F-D7B6-A698-07E2DE0F1F5D" and got[0]["user"] == "S-1-5-21-1-2-3-1000" , (got[0]["provider_guid"], got[0]["user"]))
info = js(one, "evtx.info(lg)")
check("info: records, times, version", info["records"] == 6 and info["version"] == "3.2" and abs(info["last"] - events[5]["time"]) < 0.01, info)

# ---- several chunks
many = eb.sample_events(500)
big = os.path.join(work, "many.evtx"); open(big, "wb").write(eb.build(many, eb.FIELDS))
info = js(big, "evtx.info(lg)")
check("500 events span several chunks and all are found", info["records"] == 500 and info["chunks"] > 1, info)
allr = js(big, "evtx.read(lg, {n: 100000})")
check("every event of every chunk decodes, in order", isinstance(allr, list) and [e["record"] for e in allr] == list(range(1, 501)) and all(e["data"]["TargetUser"].startswith("user") for e in allr), str(allr)[:200])
last = js(big, "evtx.read(lg, {n: 3})")
check("n gives the newest events, oldest first", [e["record"] for e in last] == [498, 499, 500], [e["record"] for e in last])
check("id (one and a list)", all(e["id"] == 7036 for e in js(big, "evtx.read(lg, {n: 1000, id: 7036})")) and {e["id"] for e in js(big, "evtx.read(lg, {n: 1000, id: [12, 41]})")} == {12, 41})
lv = js(big, "evtx.read(lg, {n: 1000, level: \"error\"})")
check("level error: critical and error only", {e["level_name"] for e in lv} == {"Critical", "Error"} and len(lv) == len([e for e in many if e["level"] <= 2]), len(lv))
check("level by number", len(js(big, "evtx.read(lg, {n: 1000, level: 3})")) == len([e for e in many if e["level"] <= 3]))
check("provider, any case", len(js(big, 'evtx.read(lg, {n: 1000, provider: "disk"})')) == len([e for e in many if e["provider"] == "Disk"]))
t = many[100]["time"]
check("since and until", [e["record"] for e in js(big, "evtx.read(lg, {n: 1000, since: %r, until: %r})" % (t - 0.1, t + 125))] == [101, 102, 103], [e["record"] for e in js(big, "evtx.read(lg, {n: 1000, since: %r, until: %r})" % (t - 0.1, t + 125))])
check("two filters together", all(e["id"] == 7036 and e["provider"] == "Service Control Manager" for e in js(big, 'evtx.read(lg, {n: 5, id: 7036, provider: "Service Control Manager"})')))
r = run('var lg = evtx.open("%s")\nevtx.read(lg, {nn: 1})' % one)
check("an unknown option is refused and the options are named", r.returncode != 0 and 'no option "nn"' in r.stderr and "since" in r.stderr, r.stderr[:200])
r = run('var lg = evtx.open("%s")\nevtx.read(lg, {level: "loud"})' % one)
check("an unknown level is refused", r.returncode != 0 and "level is critical" in r.stderr, r.stderr[:200])
nothing = os.path.join(work, "nothing"); open(nothing, "wb").write(b"x" * 9000)
r = run('evtx.open("%s")' % nothing)
check("not an event log: an error naming the file", r.returncode != 0 and "not an event log" in r.stderr, r.stderr[:200])
r = run('evtx.open("%s")' % os.path.join(work, "missing"))
check("a missing file: an error", r.returncode != 0 and "not a file" in r.stderr, r.stderr[:200])
empty = os.path.join(work, "empty.evtx"); data = bytearray(open(one, "rb").read()[:4096]); open(empty, "wb").write(bytes(data) + b"\0" * 65536)
check("an empty log has no events", js(empty, "evtx.read(lg)") == [], js(empty, "evtx.read(lg)"))

# ---- damaged logs end cleanly
random.seed(5)
orig = open(big, "rb").read()
bad = 0
for i in range(40):
    d = bytearray(orig[:4096 + 65536 * 2])
    for _ in range(random.randint(1, 30)):
        d[random.randrange(4096, len(d))] = random.randrange(256)
    if i % 6 == 0: d = d[:random.randrange(5000, len(d))]
    p = os.path.join(work, "fz.evtx"); open(p, "wb").write(d)
    r = run('var lg = evtx.open("%s")\nvar n = 0\nfor (e in evtx.read(lg, {n: 100000})) { n += 1 }\nprint(n)' % p)
    if r.returncode not in (0, 1) or "panic" in r.stderr or "unreachable" in r.stderr or ("error" in r.stderr and "evtx" not in r.stderr and "error[E" not in r.stderr):
        bad += 1; print("FUZZ", i, r.stderr[:300])
check("40 damaged logs end in an answer or an evtx error", bad == 0, bad)

# ---- real logs, when named (they stay out of the repository)
for path in [p for p in os.environ.get("EVTX_LOGS", "").split(":") if p]:
    r = run('var lg = evtx.open("%s")\nvar all = evtx.read(lg, {n: 1000000})\nvar bad = 0\nfor (e in all) { if (e.provider == null || e.id == null || e.time == null || e.channel == null) { bad += 1 } }\nprint(str(len(all)) + " " + str(evtx.info(lg).records) + " " + str(bad))' % path)
    parts = r.stdout.split()
    check("real log %s: every event decodes, none without provider, id, time or channel" % os.path.basename(path), r.returncode == 0 and len(parts) == 3 and parts[0] == parts[1] and parts[2] == "0", (r.stdout, r.stderr[:300]))

shutil.rmtree(work, ignore_errors=True)
print("evtx log: %d of %d checks passed" % (checks - len(failed), checks))
sys.exit(1 if failed else 0)
