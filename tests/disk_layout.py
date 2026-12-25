#!/usr/bin/env python3
"""modules/disk against the tools that make and read partition tables: sgdisk and sfdisk write images, the
module must read what they report; mkfs.* write file systems, the module must name them. Crafted images cover what
no tool will make here (4096-byte sectors, BitLocker, LUKS) and damaged ones must end with an answer or an error.
Skipped without sgdisk or sfdisk. Usage: disk_layout.py [path of dksh]"""
import json, os, random, re, shutil, struct, subprocess, sys, tempfile, uuid
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
MODULE = os.path.join(root, "modules/disk/disk.dksh")
failed = []; checks = 0
def check(name, ok, got=None):
    global checks
    checks += 1
    if not ok:
        failed.append(name); print("FAIL", name, "" if got is None else repr(got)[:300])
def tool(name):
    for d in ("/usr/sbin", "/sbin", "/usr/bin", "/bin"):
        p = os.path.join(d, name)
        if os.path.exists(p): return p
    return shutil.which(name)

work = tempfile.mkdtemp()
def img(name, mib): 
    p = os.path.join(work, name)
    with open(p, "wb") as f: f.truncate(mib * 1024 * 1024)
    return p
def run(script):
    s = os.path.join(work, "run.dksh")
    open(s, "w").write('import "%s" as disk\n%s\n' % (MODULE[:-5], script))
    r = subprocess.run([DKSH, s], capture_output=True, text=True, timeout=60)
    return r
def parts(path):
    r = run('print(json.stringify(disk.partitions("%s")))' % path)
    if r.returncode: return None, r.stderr
    return json.loads(r.stdout), r.stderr
def fs(path, off=0):
    r = run('print(disk.filesystem("%s", %d))' % (path, off))
    return r.stdout.strip() if r.returncode == 0 else "ERROR " + r.stderr

sgdisk, sfdisk = tool("sgdisk"), tool("sfdisk")
if not sgdisk or not sfdisk:
    print("disk layout: skipped (needs sgdisk and sfdisk)"); sys.exit(0)

# ---- GPT, written by sgdisk
g = img("gpt.img", 64)
subprocess.run([sgdisk, "-o", "-n", "1:2048:+16M", "-t", "1:0700", "-c", "1:Basic Data", "-n", "2:0:+8M", "-t", "2:EF00", "-c", "2:EFI",
                "-n", "3:0:+8M", "-t", "3:8300", "-c", "3:Linux", "-A", "3:set:2", g], capture_output=True)
d, err = parts(g)
check("gpt: read", d is not None, err)
if d:
    j = json.loads(subprocess.run([sfdisk, "--json", g], capture_output=True, text=True).stdout)["partitiontable"]
    check("gpt: scheme, sector and disk guid", d["scheme"] == "gpt" and d["sector"] == 512 and d["disk_guid"].upper() == j["id"].upper(), (d["scheme"], d["disk_guid"], j["id"]))
    check("gpt: the size of the image", d["size"] == 64 * 1024 * 1024, d["size"])
    check("gpt: three partitions", len(d["partitions"]) == 3, d["partitions"])
    for p, q in zip(d["partitions"], j["partitions"]):
        check("gpt: start and size of %d" % p["index"], p["start"] == q["start"] * 512 and p["size"] == q["size"] * 512, (p, q))
        check("gpt: type and guid of %d" % p["index"], p["type"] == q["type"].upper() and p["guid"] == q["uuid"].upper(), (p, q))
        check("gpt: name of %d" % p["index"], p["name"] == q["name"], (p, q))
    check("gpt: type names", [p["type_name"] for p in d["partitions"]] == ["Microsoft basic data", "EFI System", "Linux filesystem"], d["partitions"])
    check("gpt: the legacy-boot attribute is bootable", [p["bootable"] for p in d["partitions"]] == [False, False, True], d["partitions"])

# ---- MBR with extended and logical partitions, written by sfdisk
m = img("mbr.img", 64)
script = "label: dos\nunit: sectors\n\nstart=2048, size=8192, type=07, bootable\nstart=10240, size=4096, type=83\nstart=14336, size=40960, type=05\nstart=16384, size=8192, type=0b\nstart=26624, size=8192, type=83\nstart=36864, size=8192, type=07\n"
r = subprocess.run([sfdisk, m], input=script, capture_output=True, text=True)
check("mbr: sfdisk made the image", r.returncode == 0, r.stderr)
d, err = parts(m)
check("mbr: read", d is not None, err)
if d:
    j = json.loads(subprocess.run([sfdisk, "--json", m], capture_output=True, text=True).stdout)["partitiontable"]
    check("mbr: scheme", d["scheme"] == "mbr" and d["disk_guid"] is None, d)
    want = j["partitions"]
    check("mbr: as many partitions as sfdisk lists", len(d["partitions"]) == len(want), (len(d["partitions"]), len(want)))
    got = {p["start"] // 512: p for p in d["partitions"]}
    for q in want:
        p = got.get(q["start"])
        check("mbr: partition at %d" % q["start"], p is not None and p["size"] == q["size"] * 512 and p["type"] == q["type"].lower().zfill(2) and p["bootable"] == q.get("bootable", False), (p, q))
    check("mbr: indexes of logical partitions start at 5", sorted(p["index"] for p in d["partitions"])[-3:] == [5, 6, 7] or sorted(p["index"] for p in d["partitions"])[-2:] == [5, 6], [p["index"] for p in d["partitions"]])

# ---- file systems, by mkfs
made = {}
def mk(name, mib, *cmd):
    t = tool(cmd[0])
    if not t: return
    p = img(name + ".img", mib)
    r = subprocess.run([t] + list(cmd[1:]) + [p], capture_output=True)
    if r.returncode == 0: made[name] = p
mk("ntfs", 16, "mkfs.ntfs", "-F", "-Q")
mk("ext2", 8, "mkfs.ext2", "-q", "-F")
mk("ext3", 8, "mkfs.ext3", "-q", "-F")
mk("ext4", 8, "mkfs.ext4", "-q", "-F")
mk("fat32", 64, "mkfs.vfat", "-F", "32")
mk("fat16", 16, "mkfs.vfat", "-F", "16")
mk("fat12", 1, "mkfs.vfat", "-F", "12")
mk("exfat", 8, "mkfs.exfat")
mk("btrfs", 128, "mkfs.btrfs", "-q", "-f")
mk("xfs", 300, "mkfs.xfs", "-q", "-f")
if tool("mkswap"):
    p = img("swap.img", 4); subprocess.run([tool("mkswap"), p], capture_output=True); made["swap"] = p
for name, p in made.items():
    check("filesystem: " + name, fs(p) == name, fs(p))
check("filesystem: at least ntfs, ext4 and fat32 were tried", {"ntfs", "ext4", "fat32"} <= set(made), list(made))

# ---- a file system inside a partition: found at the partition's offset
c = img("combo.img", 64)
subprocess.run([sgdisk, "-o", "-n", "1:2048:+16M", "-t", "1:0700", c], capture_output=True)
if "ntfs" in made:
    with open(made["ntfs"], "rb") as s, open(c, "r+b") as o:
        o.seek(2048 * 512); o.write(s.read(1024 * 1024))
    d, err = parts(c)
    check("combined: the partition says ntfs", d and d["partitions"][0]["filesystem"] == "ntfs", d)


# ---- what the file system says about its own size, against the tools that read it
def make_in(name, mib_fs, mkfs_cmd):
    """Make the file system inside a partition of mib_fs MiB, then give the table a different partition size."""
    p = img(name + "-fit.img", 2 * mib_fs + 8)
    subprocess.run([sgdisk, "-o", "-n", "1:2048:+%dM" % mib_fs, "-t", "1:0700", p], capture_output=True)
    sub = os.path.join(work, name + "-fs.img")
    with open(sub, "wb") as f: f.truncate(mib_fs * 1024 * 1024)
    t = tool(mkfs_cmd[0])
    if not t: return None, None
    r = subprocess.run([t] + mkfs_cmd[1:] + [sub], capture_output=True)
    if r.returncode: return None, None
    with open(sub, "rb") as s, open(p, "r+b") as o:
        o.seek(2048 * 512)
        while True:
            chunk = s.read(1 << 20)
            if not chunk: break
            o.write(chunk)
    return p, sub
def resize_partition(p, mib):
    subprocess.run([sgdisk, "-d", "1", "-n", "1:2048:+%dM" % mib, "-t", "1:0700", p], capture_output=True)
def tool_size(kind, sub):
    if kind == "ntfs" and tool("ntfsresize"):
        o = subprocess.run([tool("ntfsresize"), "-i", "-f", "-b", sub], capture_output=True, text=True).stdout
        m = re.search(r"Current volume size:\s+(\d+)", o); return int(m.group(1)) if m else None
    if kind.startswith("ext") and tool("dumpe2fs"):
        o = subprocess.run([tool("dumpe2fs"), "-h", sub], capture_output=True, text=True).stdout
        b = re.search(r"Block count:\s+(\d+)", o); s = re.search(r"Block size:\s+(\d+)", o)
        return int(b.group(1)) * int(s.group(1)) if b and s else None
    if kind == "btrfs" and tool("btrfs"):
        o = subprocess.run([tool("btrfs"), "inspect-internal", "dump-super", sub], capture_output=True, text=True).stdout
        m = re.search(r"total_bytes\s+(\d+)", o); return int(m.group(1)) if m else None
    return None
def findings(path):
    r = run('print(json.stringify(disk.check("%s")))' % path)
    return json.loads(r.stdout) if r.returncode == 0 else ("ERROR " + r.stderr)
def problems(path):
    f = findings(path)
    return sorted(x["problem"] for x in f) if isinstance(f, list) else f

for kind, cmd in (("ntfs", ["mkfs.ntfs", "-F", "-Q"]), ("ext4", ["mkfs.ext4", "-q", "-F"]), ("ext2", ["mkfs.ext2", "-q", "-F"]),
                  ("fat32", ["mkfs.vfat", "-F", "32"]), ("fat16", ["mkfs.vfat", "-F", "16"]), ("exfat", ["mkfs.exfat"]), ("btrfs", ["mkfs.btrfs", "-q", "-f"])):
    mib = 128 if kind == "btrfs" else 32
    p, sub = make_in(kind, mib, cmd)
    if not p: continue
    d, err = parts(p)
    pt = d["partitions"][0] if d else None
    check(kind + ": fs_size is the size of the partition it was made for", pt and pt["fs_size"] == mib * 1024 * 1024, pt)
    want = tool_size(kind, sub)
    if want: check(kind + ": fs_size agrees with the tool that reads it (NTFS: to the cluster)", pt and abs(pt["fs_size"] - want) < (16384 if kind == "ntfs" else 1), (pt and pt["fs_size"], want))
    check(kind + ": a table that fits has nothing wrong", problems(p) == [], problems(p))
    if kind != "btrfs":
        resize_partition(p, mib // 2)
        check(kind + ": a partition cut in half is an error: the file system is larger", "filesystem-larger-than-partition" in problems(p), problems(p))
        resize_partition(p, mib * 2 - 4)
        check(kind + ": a partition grown is only information", problems(p) == ["filesystem-smaller-than-partition"], problems(p))
        f = findings(p)
        check(kind + ": the message says what to do", isinstance(f, list) and f and f[0]["level"] == "info" and "unused" in f[0]["message"], f)
    else:
        resize_partition(p, mib // 2)
        check(kind + ": a partition cut in half is an error", "filesystem-larger-than-partition" in problems(p), problems(p))
    if kind == "ntfs":
        resize_partition(p, mib // 2)
        f = findings(p)
        check("ntfs: the message names ntfsresize", isinstance(f, list) and any("ntfsresize" in x["message"] for x in f), f)

# ---- the table itself: backup header, checksums, overlaps, a partition past the end
c = img("table.img", 64)
subprocess.run([sgdisk, "-o", "-n", "1:2048:+8M", "-n", "2:0:+8M", c], capture_output=True)
check("a good GPT: nothing wrong", problems(c) == [], problems(c))
with open(c, "r+b") as f: f.truncate(96 * 1024 * 1024)
check("a disk grown after the table was made: the backup header is not at the end", problems(c) == ["gpt-backup-not-at-end"], problems(c))
subprocess.run([sgdisk, "-e", c], capture_output=True)
check("after sgdisk -e it is fine again", problems(c) == [], problems(c))
data = bytearray(open(c, "rb").read(1024 * 1024))
bad = img("badcrc.img", 64); shutil.copy(c, bad)
with open(bad, "r+b") as f: f.seek(512 + 16); f.write(b"\x00\x01\x02\x03")
check("a damaged header checksum is found", "gpt-header-crc" in problems(bad), problems(bad))
bad2 = img("badtable.img", 64); shutil.copy(c, bad2)
with open(bad2, "r+b") as f: f.seek(1024 + 40); f.write(b"\x01")
check("a changed partition entry fails the table checksum", "gpt-table-crc" in problems(bad2), problems(bad2))
bad3 = img("nobackup.img", 64); subprocess.run([sgdisk, "-o", "-n", "1:2048:+8M", bad3], capture_output=True)
with open(bad3, "r+b") as f: f.seek(64 * 1024 * 1024 - 512); f.write(b"\x00" * 512)
check("a wiped backup header is found", "gpt-backup-missing" in problems(bad3), problems(bad3))
over = img("overlap.img", 64)
mbr_bytes = struct.pack("<B3xB3xII", 0, 0x83, 2048, 20480) + struct.pack("<B3xB3xII", 0, 0x83, 10240, 20480) + b"\x00" * 32
with open(over, "r+b") as f:
    f.seek(446); f.write(mbr_bytes); f.seek(510); f.write(b"\x55\xaa")
check("overlapping MBR partitions are found", "partitions-overlap" in problems(over), problems(over))
past = img("past.img", 4)
mbr_bytes = struct.pack("<B3xB3xII", 0, 0x83, 2048, 2000000) + b"\x00" * 48
with open(past, "r+b") as f:
    f.seek(446); f.write(mbr_bytes); f.seek(510); f.write(b"\x55\xaa")
check("a partition past the end of the disk is found", "partition-beyond-disk" in problems(past), problems(past))
check("no table at all is said so", problems(img("none.img", 1)) == ["no-partition-table"], problems(img("none.img", 1)))
# the result is data a pipeline can use
r = run('print(json.stringify(disk.check("%s") |> where(.level == "error") |> select(.problem)))' % os.path.join(work, "ntfs-fit.img")) if os.path.exists(os.path.join(work, "ntfs-fit.img")) else None
if r: check("disk.check pipes into where and select", r.returncode == 0, r.stderr)

# ---- crafted: BitLocker, LUKS, 4096-byte sectors
b = img("bitlocker.img", 1)
with open(b, "r+b") as f:
    f.write(b"\xeb\x58\x90" + b"-FVE-FS-" + b"\x00" * 100)
check("filesystem: bitlocker", fs(b) == "bitlocker", fs(b))
l = img("luks.img", 1)
with open(l, "r+b") as f: f.write(b"LUKS\xba\xbe\x00\x02")
check("filesystem: luks", fs(l) == "luks", fs(l))
check("filesystem: nothing it knows", fs(img("zero.img", 1)) == "null", fs(img("zero.img", 1)))

def gpt4k():
    p = img("gpt4k.img", 4)
    sector = 4096
    entries = bytearray(128 * 128)
    typ = uuid.UUID("EBD0A0A2-B9E5-4433-87C0-68B6B72699C7").bytes_le
    entries[0:16] = typ; entries[16:32] = uuid.UUID("11111111-2222-3333-4444-555555555555").bytes_le
    struct.pack_into("<QQQ", entries, 32, 6, 105, 0)
    entries[56:56 + 12] = "Daten ä".encode("utf-16-le")
    h = bytearray(92)
    h[0:8] = b"EFI PART"; struct.pack_into("<IIII", h, 8, 0x10000, 92, 0, 0)
    struct.pack_into("<QQQQ", h, 24, 1, 1023, 6, 1000)
    h[56:72] = uuid.UUID("AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE").bytes_le
    struct.pack_into("<QII", h, 72, 2, 128, 128)
    with open(p, "r+b") as f:
        f.seek(510); f.write(b"\x55\xaa")
        f.seek(sector); f.write(h)
        f.seek(2 * sector); f.write(entries)
    return p
p4 = gpt4k()
d, err = parts(p4)
check("gpt 4096: sector size and disk guid", d and d["sector"] == 4096 and d["disk_guid"] == "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE", (d, err))
check("gpt 4096: the partition in bytes, and a name with a non-ASCII letter", d and d["partitions"][0]["start"] == 6 * 4096 and d["partitions"][0]["size"] == 100 * 4096 and d["partitions"][0]["name"] == "Daten ä", d)

# ---- damaged and odd input ends with an answer or an error
d, err = parts(img("empty.img", 0))
check("empty file: scheme none", d and d["scheme"] == "none" and d["partitions"] == [], (d, err))
short = os.path.join(work, "short.img"); open(short, "wb").write(b"abc")
d, err = parts(short)
check("a file of three bytes: scheme none", d and d["scheme"] == "none", (d, err))
bad = img("bad.img", 4)
with open(bad, "r+b") as f:
    f.seek(510); f.write(b"\x55\xaa"); f.seek(512)
    h = bytearray(92); h[0:8] = b"EFI PART"; struct.pack_into("<QII", h, 72, 2, 4000000000, 128); f.write(h)
d, err = parts(bad)
check("a GPT that claims four billion entries is refused", d is None and "not a partition table" in err, (d, err))
random.seed(3)
for i in range(60):
    p = os.path.join(work, "fuzz%d.img" % i)
    data = bytearray(open(g if i % 2 == 0 else m, "rb").read(1024 * 1024))
    for _ in range(random.randint(1, 12)):
        data[random.randrange(len(data))] = random.randrange(256)
    if i % 5 == 0: data = data[:random.randrange(1, len(data))]
    open(p, "wb").write(data)
    r = run('var d = disk.partitions("%s")\nprint(len(d.partitions))' % p)
    check("fuzz %d ends cleanly" % i, r.returncode in (0, 1) and "panic" not in r.stderr and "unreachable" not in r.stderr and "overflow" not in r.stderr, r.stderr[:200])

# ---- dksh -n over several files (shadowing warnings from every file; the examples and modules are clean)
a = os.path.join(work, "a.dksh"); b = os.path.join(work, "b.dksh")
open(a, "w").write("var text = 1\n"); open(b, "w").write("var list = 2\nvar file = 3\n")
r = subprocess.run([DKSH, "-n", a, b], capture_output=True, text=True)
check("dksh -n a b: all three shadowing warnings", r.stderr.count("warning:") == 3 and r.returncode == 0, r.stderr)
r = subprocess.run([DKSH, "-n", a, os.path.join(work, "none.dksh")], capture_output=True, text=True)
check("dksh -n a missing: status 127", r.returncode == 127, r.returncode)
shipped = [os.path.join(dp, f) for top in ("examples", "modules") for dp, _, fs in os.walk(os.path.join(root, top)) for f in fs if f.endswith(".dksh")]
r = subprocess.run([DKSH, "-n"] + shipped, capture_output=True, text=True)
check("every example and module checks clean", r.returncode == 0 and r.stderr == "", r.stderr[:300])
# The files dksh installs for every user (the profile, dkshrc.dksh, the drop-ins, the skeleton): one broken line
# there breaks every shell. A file that `source`s another is still checked for the names dksh moved or removed.
data_files = [os.path.join(dp, f) for dp, _, fs in os.walk(os.path.join(root, "data")) for f in fs if f.endswith(".dksh")]
r = subprocess.run([DKSH, "-n"] + data_files, capture_output=True, text=True)
check("every shipped data file (profile, dkshrc, drop-ins, skeleton) checks clean", r.returncode == 0 and "error" not in r.stderr, r.stderr[:400])
sx = os.path.join(work, "sourcing.dksh")
open(sx, "w").write('source "other.dksh"\nfn f() { return split("a", ":") }\nfn g() { return defined_elsewhere(1) }\n')
r = subprocess.run([DKSH, "-n", sx], capture_output=True, text=True)
check("a file that sources another still gets E0002 for a moved name, and no error for an unknown one", r.returncode != 0 and "E0002" in r.stderr and "defined_elsewhere" not in r.stderr, r.stderr[:300])

shutil.rmtree(work, ignore_errors=True)
print("disk layout: %d of %d checks passed" % (checks - len(failed), checks))
sys.exit(1 if failed else 0)
