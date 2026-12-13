#!/usr/bin/env python3
"""The shipped modules (modules/*/) and the examples stay in step with the shell and with the release.
For each module: it checks clean with dksh -n; every built-in group.function it calls exists (dksh -n cannot know,
that is how `list.reverse` once got in); every `pub fn` has a module.help registration and every registration names a
real function or the module's group; build.zig installs it and its drop-in under data/dkshrc.d; it has a README and
is named in docs/language.md; and from an install prefix (XDG_DATA_HOME=zig-out/share) the drop-in loads it and
`help MODULE` and `help MODULE.FUNCTION` answer. Usage: modules.py [path of dksh]"""
import glob, os, re, subprocess, sys
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
os.chdir(root)
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/bin/dksh")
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
        env = {"XDG_DATA_HOME": os.path.join(root, "zig-out/share")}
        if not os.path.isfile(os.path.join(root, "zig-out/share/dksh/lib/%s.dksh" % name)):
            check(name + ": installed under zig-out/share/dksh/lib (run zig build)", False)
            continue
        script = 'source %s\nprint(len(std.str.find if false else "") )\n' % dropin[0]
        r = run(["-c", "source %s\nhelp %s" % (dropin[0], name)], env)
        check(name + ": help MODULE after loading the drop-in", r.returncode == 0 and name in r.stdout, r.stderr or r.stdout)
        for f in pub:
            r = run(["-c", "source %s\nhelp %s.%s" % (dropin[0], name, f)], env)
            check("%s: help %s.%s" % (name, name, f), r.returncode == 0 and f in r.stdout, r.stderr or r.stdout)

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

print("modules: %d of %d checks passed" % (checks - len(failed), checks))
sys.exit(1 if failed else 0)
