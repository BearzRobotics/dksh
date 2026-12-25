#!/usr/bin/env python3
"""The shipped modules (modules/*/) and the examples stay in step with the shell and with the release.
For each module: it checks clean with dksh -n; every built-in group.function it calls exists (dksh -n cannot know,
that is how `list.reverse` once got in); every `pub fn` has a module.help registration and every registration names a
real function or the module's group; build.zig installs it and its drop-in under data/dkshrc.d; it has a README and
is named in docs/language.md; and from an install prefix (XDG_DATA_HOME=zig-out/usr/share) the drop-in loads it and
`help MODULE` and `help MODULE.FUNCTION` answer. Usage: modules.py [path of dksh]"""
import glob, os, re, shutil, subprocess, sys
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
os.chdir(root)
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
failed = []; checks = 0
def check(name, ok, got=None):
    global checks
    checks += 1
    if not ok:
        failed.append(name); print("FAIL", name, "" if got is None else repr(got)[:300])

helpdata = open("src/helpdata.zig").read()
builtin_names = set(re.findall(r'\.name = "([\w.]+)", \.kind = \.(?:function|group)', helpdata))
groups = {n for n in builtin_names if "." not in n}
build = open("build.zig").read()
language = open("docs/language.md").read()
packaging = open("docs/PACKAGING.md").read()

def run(args, env=None, timeout=60):
    e = dict(os.environ); e.update(env or {})
    return subprocess.run([DKSH] + args, capture_output=True, text=True, timeout=timeout, env=e)

modules = sorted(d for d in glob.glob("modules/*") if os.path.isdir(d))
check("there are modules", len(modules) >= 3, modules)
for d in modules:
    name = os.path.basename(d)
    src_path = os.path.join(d, name + ".dksh")
    check(name + ": module file", os.path.isfile(src_path))
    if not os.path.isfile(src_path): continue
    src = open(src_path).read()
    code = "\n".join(l for l in src.split("\n") if not l.lstrip().startswith("#"))
    scripts = sorted(glob.glob(d + "/*.dksh"))
    r = run(["-n"] + scripts)
    check(name + ": checks clean (dksh -n)", r.returncode == 0 and r.stderr == "", r.stderr)

    # every built-in call exists
    unknown = set()
    for m in re.finditer(r'(?<![\w.])(?:std\.)?(\w+)\.(\w+)\(', code):
        g, f = m.group(1), m.group(2)
        if g in groups and not f[0].isupper() and g + "." + f not in builtin_names: unknown.add(g + "." + f)
    check(name + ": every built-in function it calls exists", not unknown, sorted(unknown))

    # help registrations and public functions agree
    pub = re.findall(r'^pub fn (\w+)', code, re.M)
    registered = re.findall(r'module\.help\(\{name: "([\w.]+)"', code)
    for f in pub:
        check("%s: pub fn %s has a module.help" % (name, f), "%s.%s" % (name, f) in registered)
    for n in registered:
        check("%s: help entry %s names a function or the group" % (name, n), n == name or (n.split(".")[0] == name and n.split(".")[1] in pub), n)
    check(name + ": registers its group", name in registered)

    # shipped: installed, enabled, documented
    check(name + ": build.zig installs the module", ("modules/%s/%s.dksh" % (name, name)) in build)
    dropin = glob.glob("data/dkshrc.d/*-%s.dksh" % name)
    check(name + ": a drop-in in data/dkshrc.d imports it", len(dropin) == 1 and ('import "%s"' % name) in open(dropin[0]).read() if dropin else False, dropin)
    if dropin:
        check(name + ": build.zig installs the drop-in", ("data/dkshrc.d/" + os.path.basename(dropin[0])) in build)
    check(name + ": README.md", os.path.isfile(d + "/README.md"))
    check(name + ": named in docs/language.md", ("`%s." % name) in language or ('"%s"' % name) in language, None)
    check(name + ": named in docs/PACKAGING.md", ("lib/%s.dksh" % name) in packaging)

    # from an installed prefix
    if dropin and name != "journal" or (name == "journal" and sys.platform.startswith("linux")):
        env = {"XDG_DATA_HOME": os.path.join(root, "zig-out/usr/share")}
        if not os.path.isfile(os.path.join(root, "zig-out/usr/share/dksh/lib/%s.dksh" % name)):
            check(name + ": installed under zig-out/usr/share/dksh/lib (run zig build)", False)
            continue
        script = 'source %s\nprint(len(std.str.find if false else "") )\n' % dropin[0]
        r = run(["-c", "source %s\nhelp %s" % (dropin[0], name)], env)
        check(name + ": help MODULE after loading the drop-in", r.returncode == 0 and name in r.stdout, r.stderr or r.stdout)
        for f in pub:
            r = run(["-c", "source %s\nhelp %s.%s" % (dropin[0], name, f)], env)
            check("%s: help %s.%s" % (name, name, f), r.returncode == 0 and f in r.stdout, r.stderr or r.stdout)

# ---- failing gracefully: what is missing or not allowed is said in the module's own words
import tempfile, stat
tmp = tempfile.mkdtemp()
locked = os.path.join(tmp, "locked.img")
open(locked, "wb").write(b"\0" * 4096); os.chmod(locked, 0)
if os.getuid() != 0:
    for call in ('disk.partitions("%s")' % locked, 'disk.filesystem("%s")' % locked):
        r = run(["-c", 'import "%s/modules/disk/disk" as disk\n%s' % (root, call)])
        check("an unreadable device is explained: " + call.split("(")[0], r.returncode != 0 and call.split("(")[0] in r.stderr and "cannot read" in r.stderr and "needs root" in r.stderr, r.stderr[:300])
r = run(["-c", 'import "%s/modules/disk/disk" as disk\ndisk.partitions("/no/such/disk")' % root])
check("a device that is not there is said so", r.returncode != 0 and "is not there" in r.stderr, r.stderr[:200])
r = run(["-c", 'import "%s/modules/registry/registry" as registry\nregistry.open("%s")' % (root, os.path.join(tmp, "nothing"))])
check("a missing hive is said so", r.returncode != 0 and "registry.open" in r.stderr and "not a file" in r.stderr, r.stderr[:200])
if sys.platform.startswith("linux"):
    # where the journal library or the ffi helper really is missing, the module says what it needs; elsewhere this is skipped
    r = run(["-c", 'import "%s/modules/journal/journal" as journal\nprint(journal.available())' % root])
    if r.stdout.strip() == "false":
        r = run(["-c", 'import "%s/modules/journal/journal" as journal\njournal.read({n: 1})' % root])
        check("the journal without its helper or library says what it needs", r.returncode != 0 and "journal: needs the systemd library" in r.stderr, r.stderr[:300])
os.chmod(locked, 0o600)
for f in os.listdir(tmp): os.remove(os.path.join(tmp, f))
os.rmdir(tmp)

# ---- a rescue system has almost nothing installed: with an empty PATH the modules still give their answers,
# and what really needs something outside says so. The fixtures are made here, with no tool.
sys.path.insert(0, os.path.join(root, "tests", "registry"))
import hivebuilder, struct as _struct
nt = tempfile.mkdtemp()
img = os.path.join(nt, "disk.img")
with open(img, "wb") as f:
    f.truncate(64 * 1024 * 1024)
    f.seek(446); f.write(_struct.pack("<B3xB3xII", 0x80, 0x07, 2048, 65536) + b"\0" * 48); f.seek(510); f.write(b"\x55\xaa")
    f.seek(2048 * 512); f.write(b"\xeb\x52\x90NTFS    " + b"\0" * 28 + _struct.pack("<q", 65535)); f.seek(2048 * 512 + 11); f.write(_struct.pack("<H", 512))
    f.seek(2048 * 512 + 40); f.write(_struct.pack("<q", 131071))   # a file system that claims twice the partition
hive = os.path.join(nt, "SOFTWARE")
open(hive, "wb").write(hivebuilder.build(hivebuilder.sample()))
bare = {"PATH": "/nonexistent"}
script = """import "%s/modules/disk/disk" as disk
import "%s/modules/registry/registry" as registry
var d = disk.partitions("%s")
print(d.scheme + " " + str(len(d.partitions)) + " " + d.partitions[0].filesystem + " " + str(d.partitions[0].fs_size) + "\\n")
for (f in disk.check("%s")) { print(f.problem + "\\n") }
var h = registry.open("%s")
print(registry.windows(h).product + " " + str(len(registry.installed(h))) + " " + str(registry.get(h, "Microsoft\\\\Windows NT\\\\CurrentVersion", "CurrentBuild")) + "\\n")
""" % (root, root, img, img, hive)
sf = os.path.join(nt, "bare.dksh"); open(sf, "w").write(script)
r1 = run([sf]); r2 = run([sf], bare)
check("with no tools on PATH the disk and registry modules still work", r2.returncode == 0 and r2.stdout == r1.stdout and "filesystem-larger-than-partition" in r2.stdout and "Windows 10 Pro 2 19045" in r2.stdout, (r2.stdout, r2.stderr[:300]))
# the Doom sound path: no audio player, no sh on PATH: sound is simply off
wadscript = os.path.join(nt, "snd.dksh")
open(wadscript, "w").write('import "%s/examples/doom/sound" as sound\nprint(sound.start(null, ""))\n' % root)
r = run([wadscript], bare)
check("doom sound without an audio player turns itself off", r.returncode == 0 and r.stdout.strip() == "false", (r.stdout, r.stderr[:300]))
for f in os.listdir(nt): os.remove(os.path.join(nt, f))
os.rmdir(nt)

# ---- the examples stay working too: clean under -n, and their own tests pass
ex = sorted(glob.glob("examples/**/*.dksh", recursive=True))
r = run(["-n"] + ex)
check("every example checks clean (dksh -n)", r.returncode == 0 and r.stderr == "", r.stderr)
for f in ex:
    src = open(f).read()
    if re.search(r'^test "', src, re.M):
        r = run(["--test", f], timeout=120)
        check("example tests: " + f, r.returncode == 0 and " 0 failed" in r.stdout.splitlines()[-1] if r.stdout.strip() else False, (r.stdout[-200:], r.stderr[-200:]))
# the simple examples run to the end (the ones that need a terminal, a WAD or a window are skipped)
for f in ex:
    if os.path.dirname(f) == "examples" and os.path.basename(f) not in ("screen.dksh", "trap_cleanup.dksh", "ffi.dksh", "structs.dksh"):
        r = run([f], timeout=60)
        check("example runs: " + f, r.returncode == 0, r.stderr[:200])

# ---- where `import` looks: next to the importing file for a path with a slash, then the library directories
# (XDG_DATA_HOME, then each of XDG_DATA_DIRS; a relative entry in either is ignored)
it = tempfile.mkdtemp()
try:
    os.makedirs(it + "/lib"); os.makedirs(it + "/elsewhere"); os.makedirs(it + "/share/dksh/lib"); os.makedirs(it + "/data/dksh/lib")
    open(it + "/helpers.dksh", "w").write('pub fn who() { return "helpers" }\n')
    open(it + "/lib/x.dksh", "w").write('pub fn who() { return "lib/x" }\n')
    open(it + "/main.dksh", "w").write('import "./helpers" as h\nimport "lib/x" as x\nprint("${h.who()} ${x.who()}\\n")\n')
    open(it + "/bare.dksh", "w").write('import "utils" as u\nprint("${u.who()}\\n")\n')
    open(it + "/utils.dksh", "w").write('pub fn who() { return "next-to-script" }\n')
    clean = {"HOME": it + "/nohome", "XDG_DATA_HOME": it + "/nodata", "XDG_DATA_DIRS": it + "/nosystem"}
    r = subprocess.run([DKSH, "../main.dksh"], capture_output=True, text=True, cwd=it + "/elsewhere", env=dict(os.environ, **clean))
    check("import ./name and dir/name are found next to the importing file, from any directory", r.stdout == "helpers lib/x\n", (r.stdout, r.stderr))
    r = run([it + "/bare.dksh"], clean)
    check("a bare name does not look next to the importing file", r.returncode != 0 and "cannot find module" in r.stderr, r.stdout + r.stderr)
    open(it + "/share/dksh/lib/utils.dksh", "w").write('pub fn who() { return "XDG_DATA_DIRS" }\n')
    r = run([it + "/bare.dksh"], dict(clean, XDG_DATA_DIRS="relative/dir:" + it + "/share"))
    check("a bare name is found under dksh/lib of XDG_DATA_DIRS", r.stdout == "XDG_DATA_DIRS\n", (r.stdout, r.stderr))
    open(it + "/data/dksh/lib/utils.dksh", "w").write('pub fn who() { return "XDG_DATA_HOME" }\n')
    r = run([it + "/bare.dksh"], dict(clean, XDG_DATA_HOME=it + "/data", XDG_DATA_DIRS=it + "/share"))
    check("the user's directory comes before the system's", r.stdout == "XDG_DATA_HOME\n", (r.stdout, r.stderr))
    r = subprocess.run([DKSH, it + "/bare.dksh"], capture_output=True, text=True, cwd=it + "/data/dksh",
                       env=dict(os.environ, **dict(clean, XDG_DATA_HOME="data", XDG_DATA_DIRS="share")))
    check("a relative XDG_DATA_HOME or XDG_DATA_DIRS entry is ignored", r.returncode != 0 and "cannot find module" in r.stderr, (r.stdout, r.stderr))
    check("the not-found message lists the directories it looked in", "XDG_DATA_DIRS" not in r.stderr and "/dksh/lib" in r.stderr, r.stderr)
finally:
    shutil.rmtree(it, ignore_errors=True)

print("modules: %d of %d checks passed" % (checks - len(failed), checks))
sys.exit(1 if failed else 0)
