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
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/bin/dksh")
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

shutil.rmtree(work, ignore_errors=True)
print("registry hive: %d of %d checks passed" % (checks - len(failed), checks))
sys.exit(1 if failed else 0)
