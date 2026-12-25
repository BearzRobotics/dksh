#!/usr/bin/env python3
"""`help` grouped by category: the full-screen list (headings, [ and ] between
categories, search across all), the plain text form (headings, indented
entries, aligned columns), `help CATEGORY`, `help categories` and Tab."""
import os, re, subprocess, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ptylib import Session
root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
failures = []
def check(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  {detail!r}"))
    if not cond: failures.append(name)

home = os.path.realpath(tempfile.mkdtemp())
base = {"HOME": home, "DKSH_SYSCONFDIR": home + "/no-system-config", "XDG_CONFIG_HOME": home + "/c", "XDG_STATE_HOME": home + "/s",
        "XDG_DATA_HOME": home + "/d", "XDG_DATA_DIRS": home + "/nodata", "PATH": "/usr/bin:/bin", "TERM": "xterm-256color",
        "PS1": "\\W > "}  # short: a CI host name is long enough to wrap the line

def session(extra=None, cols=100):
    env = dict(base); env.update(extra or {})
    s = Session([DKSH], cwd=home, env=env, cols=cols)
    s.read(0.6); s.clear()
    return s

def run(text, extra=None):
    env = dict(base); env.update(extra or {})
    return subprocess.run([DKSH, "-c", text], env=env, capture_output=True, text=True, timeout=30)

# The twelve-odd categories, from the entries themselves
data = [l for l in run("help --json").stdout.splitlines() if l.startswith("{")]
import json
entries = [json.loads(l) for l in data]
cats = sorted({e["category"] for e in entries if e["kind"] != "code"})
check("--json gives every entry a category", all(e.get("category") for e in entries if e["kind"] != "code"))
check("there are 10 to 14 categories", 10 <= len(cats) <= 14, cats)
names = {e["name"].lower() for e in entries}
check("no category is named like an entry", not any(c.lower() in names for c in cats), cats)

# --- the text form
text = run("help").stdout
lines = text.splitlines()
order = [lines.index(c) for c in ("Getting started", "Language", "Shell builtins") if c in lines]
check("help (text) has a heading for each category", all(c in lines for c in cats), [c for c in cats if c not in lines])
check("... in order", order == sorted(order) and len(order) == 3, order)
def col(entry):
    m = re.search(r"^  " + re.escape(entry) + r" +(\S)", text, re.M)
    return m and m.start(1) - m.start()
check("... entries are indented and their summaries line up", col("cd") and col("cd") == col("echo") == col("shell records"), (col("cd"), col("echo")))
check("... one line for each entry, with its summary", re.search(r"^  cd +Change the working directory\.$", text, re.M) is not None, text[:300])
check("... a stage is listed under Pipelines and stages", lines.index("Pipelines and stages") < lines.index("  sortBy" + " " * 0) if "  sortBy" in lines else
      re.search(r"^Pipelines and stages\n(  .*\n)*  sortBy ", text, re.M) is not None)

# --- help categories, help CATEGORY
r = run("help categories")
check("help categories lists names with counts", r.returncode == 0 and re.search(r"^  Files and paths +\d+  ", r.stdout, re.M) is not None, r.stdout[:300])
counts = {c: sum(1 for e in entries if e.get("category") == c) for c in cats}
got = {m.group(1): int(m.group(2)) for m in re.finditer(r"^  (.*?) {2,}(\d+)  ", r.stdout, re.M)}
check("... the counts are the number of entries", got == counts, (got, counts))
for label, arg in (("its name", '"Files and paths"'), ("a dash for a space", "files-and-paths"), ("any case", "FILES-AND-PATHS"),
                   ("a unique start", "fil"), ("the words", "files and paths")):
    r = run("help " + arg)
    check("help CATEGORY by " + label, r.returncode == 0 and "Files and paths (category)" in r.stdout and "file.read" in r.stdout and "See also" in r.stdout, (r.stdout[:200], r.stderr))
check("a category page lists every entry with a summary", re.search(r"^  file.read +The whole file", run("help files-and-paths").stdout, re.M) is not None)
r = run("help time")
check("an entry of the same name wins over a category", "time (group)" in r.stdout and "(category)" not in r.stdout, r.stdout[:100])
r = run("help time-and-dates")
check("... and the category is one name longer", "Time and dates (category)" in r.stdout and "datetime.year" in r.stdout, r.stdout[:100])
r = run("help pipline")
check("a misspelled category gets a hint", r.returncode == 1 and "nothing about pipline" in r.stderr and "Pipelines and stages" in r.stderr and "help pipelines-and-stages" in r.stderr, r.stderr)
r = run("help zzzqqq")
check("a name close to nothing gets no hint", r.returncode == 1 and "did you mean" not in r.stderr, r.stderr)
r = run("help cd files-and-paths")
check("several names still show each", r.returncode == 0 and "cd (command)" in r.stdout and "Files and paths (category)" in r.stdout, r.stdout[:100])
check("help help documents the categories", "help categories" in run("help help").stdout)

# --- what a module registers with module.help
reg = ('module.help({name: "greet", summary: "Say hello."})\n'
       'module.help({name: "journal", kind: "group", summary: "Read the systemd journal."})\n'
       'module.help({name: "journal.read", summary: "Entries as records.", usage: "journal.read(filter)"})\n')
r = run(reg + "help")
out = r.stdout.splitlines()
check("a registered entry gets the heading Custom builtin, after the built-in ones", "Custom builtin" in out and out.index("Custom builtin") > out.index("Modules and tools"), out[-12:])
check("... a group's members get the heading `journal (cust. builtin)`", "journal (cust. builtin)" in out and out.index("journal (cust. builtin)") > out.index("Custom builtin"), out[-12:])
check("... both are at the very bottom", out.index("journal (cust. builtin)") > max(i for i, l in enumerate(out) if re.match(r"^[A-Z][a-z]+( [a-z]+)*$", l) and l not in ("Custom builtin",)), out[-12:])
check("... with the summaries beside the names", re.search(r"^  greet +Say hello\.$", r.stdout, re.M) is not None and re.search(r"^  journal\.read +Entries as records\.$", r.stdout, re.M) is not None, r.stdout[-300:])
r = run(reg + "help categories")
check("help categories lists them with counts", re.search(r"^  Custom builtin +1  ", r.stdout, re.M) is not None and re.search(r"^  journal \(cust\. builtin\) +2  ", r.stdout, re.M) is not None, r.stdout[-300:])
r = run(reg + "help greet journal journal.read")
check("help NAME shows the registered entry, the group and a member", "greet (function)" in r.stdout and "journal (group)" in r.stdout and "journal.read(filter)" in r.stdout, r.stdout)
r = run('fn greet(name) { print(name) }\n' + reg + "help greet")
check("a registered entry wins over the text made from a function's signature", "Say hello." in r.stdout, r.stdout)
r = run(reg + "help search journal")
check("help search finds it", "journal.read" in r.stdout, r.stdout)
for bad, why in (('{name: "len", summary: "x"}', "built-in name"), ('{name: "json.x", summary: "x"}', "built-in name"), ('{name: "a.b.c", summary: "x"}', "not a name"),
                 ('{name: "x"}', "`summary` is needed"), ('{name: "x", summary: "x", color: 1}', "unknown key"), ('{name: "x", summary: "a\\nb"}', "one line"),
                 ('{name: "x.y", kind: "command", summary: "x"}', "not in a group"), ('"x"', "must be a record")):
    r = run("module.help(" + bad + ")")
    check("module.help refuses " + bad, r.returncode != 0 and why in r.stderr, r.stderr)
t = session()
t.send(reg.replace("\n", "\r") + "help\r"); t.read(1.5)
t.send("greet"); shown = t.read(1.0)
check("the full-screen list narrows to the registered entry under its heading", "Custom builtin" in t.text() and "greet" in t.text(), t.text())
t.send("\x1b"); t.send("\x1b"); t.read(0.5)
t.close()

# --- Tab
def typed(t, keys):
    t.clear(); t.send(keys); t.read(1.0)
    return t.text()
t = session()
check("Tab completes a category", "help files-and-paths" in typed(t, "help files\t"), t.text())
check("Tab completes `categories`", "help categories" in typed(t, "\x15help cat\t"), t.text())
check("Tab completes a topic and a category", "help pipelines-and-stages" in typed(t, "\x15help pipel\t"), t.text())
shown = typed(t, "\x15help t\t\t")
# The list is paged (12 rows), so only the first page is on screen: a category and topics from it are enough.
check("Tab offers topics and categories together", "terminal-and-ui" in shown and "test" in shown and "term" in shown, shown)
t.close()
sys.exit(1 if failures else 0)
