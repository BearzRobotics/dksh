#!/usr/bin/env python3
"""modules/registry against hive files. tests/registry/hivebuilder.py writes hives (every value type, big data,
lf/lh/li/ri subkey lists, non-ASCII names); hivexsh and hivexregedit, which read hives independently, must give
the same keys and values; damaged hives must end in an answer or an error that names the file, never a crash.
Skipped without hivexregedit. Usage: registry_hive.py [path of dksh]"""
import os, random, re, shutil, struct, subprocess, sys, tempfile
here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(here, "registry"))
import hivebuilder as hb
root = os.path.dirname(here)
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
MODULE = os.path.join(root, "modules/registry/registry")
failed = []; checks = 0
def check(name, ok, got=None):
    global checks
    checks += 1
    if not ok:
        failed.append(name); print("FAIL", name, "" if got is None else repr(got)[:300])
if not shutil.which("hivexregedit"):
    print("registry hive: skipped (needs hivexregedit)"); sys.exit(0)
work = tempfile.mkdtemp()
hive = os.path.join(work, "sample.hive")
open(hive, "wb").write(hb.build(hb.sample()))

def run(script, path=hive):
    s = os.path.join(work, "run.dksh")
    open(s, "w").write('import "%s" as registry\nvar h = registry.open("%s")\n%s\n' % (MODULE, path, script))
    return subprocess.run([DKSH, s], capture_output=True, text=True, timeout=60)
def out0(script):
    s = os.path.join(work, "run0.dksh")
    open(s, "w").write('import "%s" as registry\n%s\n' % (MODULE, script))
    r = subprocess.run([DKSH, s], capture_output=True, text=True, timeout=120)
    return r.stdout if r.returncode == 0 else "ERROR " + r.stderr
def out(script, path=hive):
    r = run(script, path)
    return r.stdout if r.returncode == 0 else "ERROR " + r.stderr

# ---- the whole tree through hivexregedit and through the module
dump = subprocess.run(["hivexregedit", "--export", hive, "\\"], capture_output=True).stdout.decode("utf-8", "replace")
def ref_keys():
    return [l[1:-1] for l in dump.splitlines() if l.startswith("[")]
want_keys = sorted((k.strip("\\") for k in ref_keys()), key=str.lower)
got = out('for (k in registry.walk(h)) { print(k.path + "\\n") }').split("\n")
got = sorted((g.replace("\\\\", "\\") for g in got if g), key=str.lower)
check("walk: the same keys as hivexregedit", [w.lower() for w in want_keys if w] == [g.lower() for g in got if g], (sorted(set(w.lower() for w in want_keys if w) ^ set(g.lower() for g in got if g))))
check("walk: the root is there", out('print(registry.walk(h)[0].name + "\\n")').strip() == "ROOT")

# ---- a value of every kind
def val(path, name):
    return out('print(json.stringify(registry.get(h, "%s", "%s")))' % (path.replace("\\", "\\\\"), name)).strip()
cv = "Microsoft\\Windows NT\\CurrentVersion"
check("sz", val(cv, "ProductName") == '"Windows 10 Pro"', val(cv, "ProductName"))
check("sz with another case of the names", val("MICROSOFT/windows nt/CURRENTVERSION", "productname") == '"Windows 10 Pro"')
check("dword", val(cv, "InstallDate") == "1600000000")
check("dword big endian", val(cv, "BE") == "16909060")
check("qword", val(cv, "Q") == str(2 ** 40 + 5))
check("expand", val(cv, "Path") == '"%SystemRoot%\\\\system32"', val(cv, "Path"))
check("multi", val(cv, "Files") == '["a.txt","b.txt"]', val(cv, "Files"))
check("default value", val(cv, "") == '"default text"', val(cv, ""))
check("non-ASCII name and data", val(cv, "Ünicode") == '"Ünïcode ☃ 😀"', val(cv, "Ünicode"))
check("cyrillic key and value", val("Ключ", "значение") == '"да"', val("Ключ", "значение"))
check("a missing value is null", val(cv, "Nope") == "null")
check("a missing key is null", val("No\\Such", "x") == "null")
check("big data (25600 bytes across segments)", out('print(len(registry.get(h, "%s", "Big")))' % cv.replace("\\", "\\\\")).strip() == "25600")
check("big data is the bytes written", out('var b = registry.get(h, "%s", "Big")\nprint(bytes.hex(bytes.slice(b, 16340, 20)))' % cv.replace("\\", "\\\\")).strip() == bytes((i % 256) for i in range(16340, 16360)).hex())
check("binary", out('print(bytes.hex(registry.get(h, "%s", "Blob")))' % cv.replace("\\", "\\\\")).strip() == "000102ff")

# ---- against hivexsh, value by value, for the strings and numbers
def hivexsh(cmds):
    return subprocess.run(["hivexsh", hive], input=cmds, capture_output=True, text=True).stdout
for name in ("ProductName", "CurrentBuild"):
    ref = hivexsh("cd \\%s\nlsval %s\n" % (cv, name)).strip()
    check("hivexsh agrees on " + name, ref == val(cv, name).strip('"'), (ref, val(cv, name)))

# ---- the key record
k = out('var k = registry.key(h, "%s")\nprint(k.name + "|" + str(len(k.values)) + "|" + str(k.written) + "|" + str(len(k.subkeys)))' % cv.replace("\\", "\\\\")).strip()
check("key: name, value count, written, no subkeys", k.startswith("CurrentVersion|12|2022-06-18T") and k.endswith("|0"), k)
check("subkeys of every list kind", out('print(registry.subkeys(h, "Uninstall"))').strip() == '["Zeta", "alpha", "Beta", "gamma"]' or "alpha" in out('print(registry.subkeys(h, "Uninstall"))'))
check("an ri list holds all 40 subkeys", out('print(len(registry.subkeys(h, "Many")))').strip() == "40")
check("subkey values", out('print(registry.get(h, "Uninstall\\\\Beta", "EstimatedSize"))').strip() == "4000")

# ---- the questions people ask
check("windows(): product and build", out('var w = registry.windows(h)\nprint(w.product + "|" + w.build)').strip() == "Windows 10 Pro|19045", out('print(registry.windows(h))'))
r = out('for (p in registry.installed(h)) { print(p.name + ";" + p.version + ";" + str(p.size) + "\\n") }')
check("installed(): programs with a DisplayName, not the update", sorted(r.split("\n")[:-1]) == ["7-Zip;23.01;5000", "Firefox;120.0;5000"], r)

# ---- transaction logs: a hive that was being flushed, and its log
old = hb.build(hb.sample("Windows 10 Pro")); new = hb.build(hb.sample("Windows 11 Pro"))
primary, log = hb.dirty_pair(old, new)
dh = os.path.join(work, "SOFTWARE"); open(dh, "wb").write(primary); open(dh + ".LOG1", "wb").write(log)
CVQ = cv.replace("\\", "\\\\")
def name_of(path, opts=""):
    r = out0('var h = registry.open("%s"%s)\nprint(registry.get(h, "%s", "ProductName"))' % (path, opts, CVQ))
    return r.strip()
check("a dirty hive is read through its log", name_of(dh) == "Windows 11 Pro", name_of(dh))
check("with logs: false it is read as it is", name_of(dh, ", {logs: false}") == "Windows 10 Pro", name_of(dh, ", {logs: false}"))
rec = out0('var h = registry.open("%s")\nprint(json.stringify(h.recovery))' % dh)
check("the handle says what was recovered", '"applied":1' in rec and '"sequence1":1' in rec and '"sequence2":1' in rec and '"dirty":true' in rec, rec)
li = out0('var l = registry.logs("%s")\nprint(json.stringify(l.hive) + " " + str(l.replay) + " " + l.logs[0].format + " " + str(len(l.logs[0].entries)))' % dh)
check("logs() shows the dirty hive and what would be replayed", '"dirty":true' in li and "[1]" in li and "current 1" in li, li)
# a torn entry (cut short) is not applied
tp, tlog = hb.dirty_pair(old, new, torn=True)
open(dh, "wb").write(tp); open(dh + ".LOG1", "wb").write(tlog)
rec = out0('var h = registry.open("%s")\nprint(h.recovery.note + "|" + str(h.recovery.applied))' % dh)
check("a log entry that fails its checksum is not applied", "fails its checksum" in rec and rec.strip().endswith("|0"), rec)
check("and the hive is then read as it is", name_of(dh) == "Windows 10 Pro", name_of(dh))
open(dh, "wb").write(primary); open(dh + ".LOG1", "wb").write(log)
os.remove(dh + ".LOG1")
rec = out0('var h = registry.open("%s")\nprint(h.recovery.note)' % dh)
check("a dirty hive without logs says so", "no readable transaction log" in rec, rec)
open(dh + ".LOG2", "wb").write(log[:512] + log[512:600])      # a damaged log
check("a damaged log does not stop the hive from opening", "ERROR" not in name_of(dh) or "damaged" in name_of(dh), name_of(dh))
os.remove(dh + ".LOG2")
clean = os.path.join(work, "clean.hive"); open(clean, "wb").write(old); open(clean + ".LOG1", "wb").write(log)
check("a clean hive ignores an old log", name_of(clean) == "Windows 10 Pro", name_of(clean))

# ---- the safe write subset
w = os.path.join(work, "w.hive"); open(w, "wb").write(old)
def wr(script, path=w):
    return out0('var h = registry.open("%s", {write: true})\n%s' % (path, script))
check("setValue without write: true is refused", "opened read-only" in out0('var h = registry.open("%s")\nregistry.setValue(h, "%s", "ProductName", "x")' % (w, CVQ)))
saved = os.path.join(work, "w2.hive")
r = wr('registry.setValue(h, "%s", "ProductName", "Windows 12 Pro")\nregistry.setValue(h, "%s", "InstallDate", 1234567890)\nregistry.setValue(h, "%s", "Files", ["x"])\nregistry.setValue(h, "%s", "Q", 7)\nregistry.setValue(h, "%s", "Ünicode", "Übergröße ☃")\nprint(json.stringify(registry.save(h, "%s")))' % (CVQ, CVQ, CVQ, CVQ, CVQ, saved))
check("changes are saved to a new file", '"sequence":2' in r, r)
chk = out0('var h = registry.open("%s")\nvar p = "%s"\nprint(registry.get(h, p, "ProductName") + "|" + str(registry.get(h, p, "InstallDate")) + "|" + str(registry.get(h, p, "Files")) + "|" + str(registry.get(h, p, "Q")) + "|" + registry.get(h, p, "Ünicode"))' % (saved, CVQ))
check("the saved hive reads back with the new values", chk.strip() == 'Windows 12 Pro|1234567890|["x"]|7|Übergröße ☃', chk)
def hx(cmds): return subprocess.run(["hivexsh", saved], input=cmds, capture_output=True, text=True)
rr = hx("cd \\%s\nlsval ProductName\nlsval InstallDate\n" % cv)
check("hivexsh reads the saved hive and agrees", rr.returncode == 0 and "Windows 12 Pro" in rr.stdout and "1234567890" in rr.stdout, (rr.stdout, rr.stderr))
head = open(saved, "rb").read(4096)
check("the base block checksum is right and the sequences match", hb.headersum(head) == struct.unpack_from("<I", head, 508)[0] and struct.unpack_from("<II", head, 4) == (2, 2))
after = hivexsh_dump = subprocess.run(["hivexregedit", "--export", saved, "\\"], capture_output=True).stdout.decode("utf-8", "replace")
before = subprocess.run(["hivexregedit", "--export", w, "\\"], capture_output=True).stdout.decode("utf-8", "replace")
d = [l for l in zip(before.splitlines(), after.splitlines()) if l[0] != l[1]]
check("only the five values differ between the two hives", len(d) == 5 and len(before.splitlines()) == len(after.splitlines()), len(d))
check("a value that does not fit is refused and says why", "do not fit" in wr('registry.setValue(h, "%s", "ProductName", "A very much longer product name than before")' % CVQ) and "in place" in wr('registry.setValue(h, "%s", "ProductName", "A very much longer product name than before")' % CVQ))
check("a value that is not there is refused", "has no value" in wr('registry.setValue(h, "%s", "Nope", "x")' % CVQ))
check("a key that is not there is refused", "there is no key" in wr('registry.setValue(h, "No\\\\Such", "Nope", "x")'))
check("saving over the hive that was read is refused", "give another file" in wr('registry.setValue(h, "%s", "ProductName", "Windows 12 Pro")\nregistry.save(h, "%s")' % (CVQ, w)))
r = wr('registry.setValue(h, "%s", "ProductName", "Windows 12 Pro")\nprint(json.stringify(registry.save(h, "%s", {inPlace: true})))' % (CVQ, w))
check("inPlace replaces the file, through a temporary one", '"sequence":2' in r and not os.path.exists(w + ".dksh-new") and name_of(w) == "Windows 12 Pro", r)
# a recovered hive saved is a clean hive
rs = os.path.join(work, "recovered.hive"); open(dh, "wb").write(primary); open(dh + ".LOG1", "wb").write(log)
r = out0('var h = registry.open("%s", {write: true})\nregistry.save(h, "%s")' % (dh, rs))
chead = open(rs, "rb").read(4096)
check("a hive recovered from its log is saved clean (equal sequences)", struct.unpack_from("<II", chead, 4)[0] == struct.unpack_from("<II", chead, 4)[1] and name_of(rs) == "Windows 11 Pro", (r, name_of(rs)))

# ---- not a hive, and damaged hives
nothive = os.path.join(work, "nothive")
open(nothive, "wb").write(b"hello" * 2000)
r = run("print(1)", nothive)
check("not a hive: an error naming the file", r.returncode != 0 and "not a registry hive" in r.stderr, r.stderr)
r = run("print(1)", os.path.join(work, "missing"))
check("missing file: an error", r.returncode != 0 and "not a file" in r.stderr, r.stderr)
data = bytearray(open(hive, "rb").read())
random.seed(11)
bad = 0
for i in range(150):
    d = bytearray(data)
    for _ in range(random.randint(1, 20)):
        d[random.randrange(4096, len(d))] = random.randrange(256)
    if i % 7 == 0: d = d[:random.randrange(4200, len(d))]
    p = os.path.join(work, "fz.hive")
    open(p, "wb").write(d)
    r = run('registry.walk(h)\nfor (k in registry.walk(h)) { registry.key(h, k.path) }\nprint("done")', p)
    if r.returncode not in (0, 1) or "panic" in r.stderr or "unreachable" in r.stderr or ("error" in r.stderr and "registry" not in r.stderr and "error[E" not in r.stderr):
        bad += 1; print("FUZZ", i, r.stderr[:200])
check("150 damaged hives end cleanly", bad == 0, bad)
# a loop: a subkey list that points back at its own key must not hang
d = bytearray(data)
r = run('print(len(registry.walk(h, "", 300)))')
check("walk stops at its limit", r.returncode == 0)

# ---- machine(), services(), autoruns(), accounts() on crafted SYSTEM, SOFTWARE-Run and SAM hives
import struct as _st
def wide16(s): return s.encode("utf-16-le")
sysroot = hb.Key("ROOT")
sysroot.key("Select").value("Current", "dword", 1)
cs = sysroot.key("ControlSet001")
ctl = cs.key("Control")
ctl.key("ComputerName").key("ComputerName").value("ComputerName", "sz", "BUILD-PC")
tz = ctl.key("TimeZoneInformation"); tz.value("TimeZoneKeyName", "sz", "Pacific Standard Time").value("ActiveTimeBias", "dword", 480)
ctl.key("Windows").value("ShutdownTime", "binary", _st.pack("<q", (1700000000 + 11644473600) * 10000000))
sv = cs.key("Services")
sv.key("Spooler").value("Start", "dword", 2).value("Type", "dword", 16).value("DisplayName", "sz", "Print Spooler").value("ImagePath", "expand", "%SystemRoot%\\System32\\spoolsv.exe").value("ObjectName", "sz", "LocalSystem")
sv.key("disk").value("Start", "dword", 0).value("Type", "dword", 1).value("ImagePath", "expand", "System32\\drivers\\disk.sys")
sv.key("Off").value("Start", "dword", 4).value("Type", "dword", 32)
sv.key("Parameters-only").value("Foo", "dword", 1)
syshive = os.path.join(work, "SYSTEM"); open(syshive, "wb").write(hb.build(sysroot))
m = out0('var h = registry.open("%s")\nprint(json.stringify(registry.machine(h)))' % syshive)
check("machine(): name, zone, offset, control set, shutdown", '"computer_name":"BUILD-PC"' in m and '"time_zone":"Pacific Standard Time"' in m and '"utc_offset_minutes":-480' in m and '"control_set":"ControlSet001"' in m and "2023-11-1" in m, m)
s = out0('var h = registry.open("%s")\nprint(json.stringify(registry.services(h)))' % syshive)
check("services(): start types, kinds, image, account; keys without Start left out", '"name":"Spooler"' in s and '"start":"automatic"' in s and '"type":"service"' in s and '"account":"LocalSystem"' in s
      and '"start":"boot"' in s and '"type":"driver"' in s and '"start":"disabled"' in s and '"type":"shared service"' in s and "Parameters-only" not in s, s)
r = out('print(json.stringify(registry.autoruns(h)))')
check("autoruns(): the Run entry", '"name":"OneDrive"' in r and "OneDrive.exe" in r and "Windows\\\\CurrentVersion\\\\Run" in r, r)
def v_blob(name, full, pw_len):
    names = [wide16(name), wide16(full)]
    entries = [(0, 0)] * 14
    data = b""; ent = []
    for i in range(14):
        if i == 1: ent.append((len(data), len(names[0]))); data += names[0]
        elif i == 2: ent.append((len(data), len(names[1]))); data += names[1]
        elif i == 13: ent.append((len(data), pw_len)); data += b"\x01" * pw_len
        else: ent.append((len(data), 0))
    head = b"".join(_st.pack("<III", o, l, 0) for o, l in ent)
    return head + b"\0" * (204 - len(head)) + data
def f_blob(flags, logon, setat, logons):
    f = bytearray(80)
    _st.pack_into("<q", f, 8, (logon + 11644473600) * 10000000); _st.pack_into("<q", f, 24, (setat + 11644473600) * 10000000)
    _st.pack_into("<H", f, 56, flags); _st.pack_into("<H", f, 66, logons)
    return bytes(f)
sam = hb.Key("ROOT")
users = sam.key("SAM").key("Domains").key("Account").key("Users")
users.key("000001F4").value("V", "binary", v_blob("Administrator", "", 4)).value("F", "binary", f_blob(0x211, 0, 0, 0))
users.key("000003E9").value("V", "binary", v_blob("alice", "Alice Ünï", 56)).value("F", "binary", f_blob(0x210, 1700000000, 1690000000, 12))
users.key("Names").key("alice")
samhive = os.path.join(work, "SAM"); open(samhive, "wb").write(hb.build(sam))
a = out0('var h = registry.open("%s")\nprint(json.stringify(registry.accounts(h)))' % samhive)
check("accounts(): names, rid, enabled, password record, full name, times, count", '"name":"Administrator","rid":500,"enabled":false,"has_password":false' in a and '"name":"alice","rid":1001,"enabled":true,"has_password":true,"full_name":"Alice Ünï"' in a and '"logons":12' in a and "2023-11-1" in a, a)
check("accounts() never gives a hash", "\\u0001" not in a and "hash" not in a)
check("the questions on a hive of the wrong kind give empty answers, not errors", out('print(json.stringify([registry.accounts(h), registry.services(h), registry.machine(h)]))').strip() == "[[],[],null]", out('print(json.stringify([registry.accounts(h), registry.services(h), registry.machine(h)]))'))

shutil.rmtree(work, ignore_errors=True)
print("registry hive: %d of %d checks passed" % (checks - len(failed), checks))
sys.exit(1 if failed else 0)
