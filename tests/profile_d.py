#!/usr/bin/env python3
"""profile.d: the profile sources NAME.dksh and imports NAME.sh from the package and local directories, in order, and
uses only files that root or the user own and nobody else can write. Usage: profile_d.py [path of dksh]"""
import os, shutil, subprocess, sys, tempfile
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
PROFILE = os.path.join(root, "data/profile.dksh")
failed = []; checks = 0
def check(name, ok, got=None):
    global checks
    checks += 1
    if not ok:
        failed.append(name); print("FAIL", name, "" if got is None else repr(got)[:500])
work = tempfile.mkdtemp()
def own_group(path):
    # The BSDs and macOS give a new file the group of its folder, which under /tmp is wheel (group 0): a group that is
    # trusted to write. These cases are about an ordinary group, so say it.
    os.chown(path, -1, os.getgid())
def tree(name, files, dirmode=0o755, filemode=0o644):
    d = os.path.join(work, name); os.makedirs(d)
    for f, text in files.items():
        p = os.path.join(d, f); open(p, "w").write(text); os.chmod(p, filemode); own_group(p)
    os.chmod(d, dirmode); own_group(d)
    return d
def login(dirs, show, extra_env=None):
    env = dict(os.environ, DKSH_PROFILE_D=":".join(dirs), PATH="/usr/bin:/bin"); env.update(extra_env or {})
    for k in ("FROM_DKSH", "FROM_SH", "LOCAL", "SKIPPED", "ORDER", "MULTI", "KEPT"): env.pop(k, None)
    r = subprocess.run([DKSH, "-c", 'source "%s"\nprint(%s)' % (PROFILE, show)], capture_output=True, text=True, env=env, timeout=60)
    return r.stdout, r.stderr, r.returncode

pk = tree("pk", {"10-a.dksh": 'env.ORDER = (env.ORDER orelse "") + "pk-dksh,"\nenv.FROM_DKSH = "yes"\n',
                 "10-a.sh": 'export SKIPPED=1\n',
                 "20-b.sh": 'PATH="$PATH:/opt/b/bin"; export PATH\nFROM_SH=1; export FROM_SH\nORDER="${ORDER}pk-sh,"; export ORDER\n',
                 "30-c.sh": 'KEPT=$HOME; export KEPT\nMULTI="one\ntwo"; export MULTI\ncd /tmp; SHLVL=9; export SHLVL\n',
                 "README": "not run\n", "40-x.sh.disabled": 'export SKIPPED=1\n'})
lo = tree("lo", {"50-l.sh": 'LOCAL=ok; export LOCAL\nORDER="${ORDER}lo-sh,"; export ORDER\n', "60-l.dksh": 'env.ORDER = env.ORDER + "lo-dksh,"\n'})
out, err, rc = login([pk, lo], '"${env.FROM_DKSH}|${env.FROM_SH}|${env.LOCAL}|${env.SKIPPED}|${env.ORDER}|${env.MULTI}|${env.KEPT == env.HOME}|${env.SHLVL}"')
check("dksh and sh files both apply; a .sh with a .dksh beside it is skipped; .disabled and README are not run",
      out.startswith("yes|1|ok|null|") and "|null|" in out, (out, err))
check("package files before local ones, .dksh sourced before the .sh files are imported", "pk-dksh," in out and out.split("|")[4].startswith("pk-dksh,"), out)
check("a value that spans lines is cut at the first line", "|one|" in out, out)
check("a variable the sh did not change is left alone, and SHLVL is not taken over", "|true|" in out and not out.endswith("|9"), out)
out, err, rc = login([pk, lo], '"${"/opt/b/bin" in text.split(env.PATH, ":")}"')
check("PATH added by a .sh comes back", out == "true", (out, err))
check("nothing is said about a good tree", err == "", err)

bad = tree("bad", {"10-ok.dksh": 'env.KEPT = "ok"\n', "20-gw.dksh": 'env.KEPT = "gw"\n', "30-ow.sh": 'KEPT=ow; export KEPT\n'})
os.chmod(os.path.join(bad, "20-gw.dksh"), 0o664); os.chmod(os.path.join(bad, "30-ow.sh"), 0o666)
out, err, rc = login([bad], 'env.KEPT')
check("a group- or world-writable file is skipped, the good one runs", out == "ok", (out, err))
check("the warning names each skipped file", "20-gw.dksh was skipped" in err and "30-ow.sh was skipped" in err, err)
wd = tree("wd", {"10-a.dksh": 'env.KEPT = "wd"\n'}, dirmode=0o777)
out, err, rc = login([wd], 'env.KEPT')
check("a world-writable directory is skipped as a whole, named once", out == "null" and err.count("was skipped") == 1 and "wd was skipped" in err, (out, err))

gw = tree("gw", {"10-a.dksh": 'env.KEPT = "gw"\n'}, dirmode=0o775, filemode=0o664)
if os.getgid() != 0:
    out, err, rc = login([gw], 'env.KEPT', {"DKSH_PROFILE_D_GROUP_WRITE": "1"})
    check("DKSH_PROFILE_D_GROUP_WRITE=1 loads what a group can write", out == "gw" and err == "", (out, err))
    sysdir = os.path.join(work, "sys"); os.makedirs(sysdir); shutil.copy(PROFILE, sysdir)
    env = dict(os.environ, DKSH_PROFILE_D=gw, DKSH_SYSCONFDIR=sysdir, HOME=work, XDG_CONFIG_HOME=work, PATH="/usr/bin:/bin")
    env.pop("DKSH_PROFILE_D_GROUP_WRITE", None)
    r = subprocess.run([DKSH, "-l", "--profile-d-group-write", "-c", 'print("${env.KEPT} ${env.DKSH_PROFILE_D_GROUP_WRITE orelse "unset"}")'], capture_output=True, text=True, env=env, timeout=60)
    check("--profile-d-group-write does the same and is not passed on", r.stdout == "gw unset", (r.stdout, r.stderr))
os.chmod(os.path.join(gw, "10-a.dksh"), 0o666)
out, err, rc = login([gw], 'env.KEPT', {"DKSH_PROFILE_D_GROUP_WRITE": "1"})
check("world-writable is refused even then", out == "null" and "10-a.dksh was skipped" in err, (out, err))
os.chmod(os.path.join(gw, "10-a.dksh"), 0o664)
# Group root: in a user namespace this user's own group is gid 0.
if shutil.which("unshare") and subprocess.run(["unshare", "-r", "true"], capture_output=True).returncode == 0:
    env = dict(os.environ, DKSH_PROFILE_D=gw, PATH="/usr/bin:/bin")
    env.pop("DKSH_PROFILE_D_GROUP_WRITE", None); env.pop("KEPT", None)
    r = subprocess.run(["unshare", "-r", DKSH, "-c", 'source "%s"\nprint(env.KEPT)' % PROFILE], capture_output=True, text=True, env=env, timeout=60)
    check("group write is accepted when the group is root", r.stdout == "gw" and r.stderr == "", (r.stdout, r.stderr))
else:
    print("skip: no user namespaces, the group-root case is not tested")

broken = tree("br", {"10-broken.dksh": 'var x = (\n', "20-fine.dksh": 'env.KEPT = "fine"\n'})
out, err, rc = login([broken], 'env.KEPT')
check("a .dksh with a mistake is reported and skipped; the next one still runs", out == "fine" and "10-broken.dksh was skipped" in err, (out, err))
out, err, rc = login([os.path.join(work, "none"), os.path.join(work, "none2")], '"ok"')
check("directories that do not exist are not an error", out == "ok" and err == "", (out, err))

ex = tree("ex", {})
for kind in ("dksh", "sh"):
    shutil.copy(os.path.join(root, "data/profile.d/example.%s.disabled" % kind), os.path.join(ex, "10-mytool.%s" % kind)); os.chmod(os.path.join(ex, "10-mytool.%s" % kind), 0o644)
    os.makedirs(os.path.join(work, "opt-%s/mytool/bin" % kind), exist_ok=True)
for kind in ("dksh", "sh"):
    d = os.path.join(work, "ex-" + kind); os.makedirs(d)
    src = open(os.path.join(root, "data/profile.d/example.%s.disabled" % kind)).read().replace("/opt/mytool/bin", os.path.join(work, "opt-%s/mytool/bin" % kind))
    open(os.path.join(d, "10-mytool.%s" % kind), "w").write(src); os.chmod(d, 0o755); os.chmod(os.path.join(d, "10-mytool.%s" % kind), 0o644)
    out, err, rc = login([d], 'env.PATH')
    check("the shipped %s example adds its directory to PATH, once" % kind, out.count("opt-%s/mytool/bin" % kind) == 1 and err == "", (out, err))
print("profile.d: %d of %d checks passed" % (checks - len(failed), checks))
shutil.rmtree(work)
sys.exit(1 if failed else 0)
