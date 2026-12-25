#!/usr/bin/env python3
"""Tests for `dksh --flowchart`.

1. The ASCII drawing says what the graph says: its lines are followed back to
   edges and compared with `--flowchart=edges`.
2. The graph says what the script does: scripts are run with -x and every step
   from one command to the next must be a path in the graph.
3. The SVG is well-formed, also for hostile text.
"""
import glob, os, re, subprocess, sys, tempfile
import xml.dom.minidom

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
dksh = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh"))
failed = 0


def fail(what):
    global failed
    failed += 1
    print("FAIL", what)


def run(*args):
    return subprocess.run([dksh, *args], capture_output=True, timeout=20)


def graphs(text):
    """[(title, {id: (line, text)}, {(from, to)})] from the edges format."""
    out = []
    for line in text.splitlines():
        if line.startswith("== "):
            out.append((line[3:], {}, set()))
        elif line.startswith("node "):
            m = re.match(r"node (\d+) line (\d+) (.*)", line)
            out[-1][1][int(m[1])] = (int(m[2]), m[3])
        elif line.startswith("edge "):
            _, a, b = line.split(" ", 3)[:3]
            out[-1][2].add((int(a), int(b)))
    return out


def columns(s):
    """One character per terminal column (wide ones padded)."""
    import unicodedata
    out = []
    for c in s:
        if unicodedata.combining(c):
            continue
        out.append(c)
        if unicodedata.east_asian_width(c) in "WF":
            out.append("\0")
    return "".join(out)


def drawn_edges(rows):
    """Follow the lines of one ASCII chart; nodes are numbered top to bottom."""
    rows = [columns(r) for r in rows]
    box = re.compile(r"^ *\d* +[\[<({] ")
    boxes = [y for y, r in enumerate(rows) if box.match(r)]
    if not boxes:
        return set()
    # The spine: the column of the first vertical line below the first box.
    spine = None
    for r in rows:
        m = re.match(r"^( +)(\||v<|\+-|`-)", r)
        if m:
            spine = len(m[1])
            break
    node_above = lambda y: max(i for i, b in enumerate(boxes) if b <= y)
    node_below = lambda y: min(i for i, b in enumerate(boxes) if b > y)
    edges = set()
    # Straight down: a line on the spine just above the box, or above the row
    # where rails arrive.
    for i in range(1, len(boxes)):
        y = boxes[i] - 1
        if spine is not None and rows[y][spine:spine + 2] == "v<":
            y -= 1
        if spine is not None and len(rows[y]) > spine and rows[y][spine] == "|":
            edges.add((i - 1, i))
    # Rails: `+` at the end of a line, joined by the column to the arrival.
    ends = {}  # (row, column) of each line end
    for y, r in enumerate(rows):
        for x, c in enumerate(r):
            if c == "+" and x > 0 and r[x - 1] in "-|^" and x != spine:
                ends[(y, x)] = True
    arrivals = {y for y, r in enumerate(rows) if spine is not None and r[spine:spine + 2] == "v<"}
    columns_used = sorted({x for _, x in ends})
    for x in columns_used:
        y = 0
        while y < len(rows):
            if len(rows[y]) > x and rows[y][x] in "|+^":
                top = y
                while y < len(rows) and len(rows[y]) > x and rows[y][x] in "|+^":
                    y += 1
                here = [(yy, x) for yy in range(top, y) if (yy, x) in ends]
                to = [yy for yy, _ in here if yy in arrivals]
                if not here:
                    continue
                if len(to) != 1:
                    fail(f"rail at column {x}, rows {top}-{y}: {len(to)} arrivals")
                    continue
                for yy, _ in here:
                    if yy != to[0]:
                        edges.add((node_above(yy), node_below(to[0])))
            else:
                y += 1
    return edges


def check_drawing(path):
    a = run("--flowchart", path)
    e = run("--flowchart=edges", path)
    s = run("--flowchart=svg", path)
    if a.returncode == 2 and e.returncode == 2:
        return 0
    if a.returncode or e.returncode or s.returncode:
        fail(f"{path}: exit {a.returncode} {e.returncode} {s.returncode}")
        return 0
    try:
        xml.dom.minidom.parseString(s.stdout)
    except Exception as x:
        fail(f"{path}: SVG: {x}")
    charts = []
    for line in a.stdout.decode().splitlines():
        if line.startswith("== "):
            charts.append([])
        else:
            charts[-1].append(line)
    g = graphs(e.stdout.decode())
    if len(g) != len(charts):
        fail(f"{path}: {len(charts)} drawings, {len(g)} graphs")
        return 0
    for rows, (title, nodes, edges) in zip(charts, g):
        seen = drawn_edges(rows)
        if seen != edges:
            fail(f"{path}: {title}: drawn only {sorted(seen - edges)}, missing {sorted(edges - seen)}")
    return len(g)


# --- 2: the graph against real runs. Every command below is `echo MARK`, so the
# -x trace names the lines that ran; between two of them there must be a path
# through boxes that are not commands.
RUNS = {
    "branches": """
for (i in 0..4) {
    if (i == 0) {
        echo a
    } else if (i == 1) {
        echo b
    } else {
        echo c
    }
}
echo end
""",
    "loops": """
var n = 0
outer: while (n < 3) {
    n += 1
    echo head
    for (var i = 0; i < 3; i++) {
        if (i == 1) { continue :outer }
        if (n == 2) { break :outer }
        echo inner
    }
}
echo end
""",
    "switch": """
for (i in 0..4) {
    switch (i) {
        0 => { echo zero },
        1, 2 => { echo some },
        else => { echo many },
    }
}
echo end
""",
    "try": """
for (i in 0..4) {
    try {
        echo try
        if (i == 1) { error("x") }
        if (i == 2) { false }
        if (i == 3) { break }
        echo ok
    } catch (e: CommandError) {
        echo command
    } catch (e) {
        echo other
    } finally {
        echo finally
    }
    echo after
}
echo end
""",
    "defer": """
for (i in 0..3) {
    defer echo first
    echo body
    defer echo second
    if (i == 0) { continue }
    if (i == 1) { echo one }
}
echo end
""",
    "chains": """
echo a && echo b || echo c
false || echo d && echo e
true || echo f && echo g
false && echo h || echo i
echo end
""",
    "exit": """
try {
    echo a
    exit 0
} finally {
    echo finally
}
echo never
""",
}


def check_run(name, script, tmp):
    path = os.path.join(tmp, name + ".dksh")
    open(path, "w").write(script)
    check_drawing(path)
    r = run("-x", path)
    ran = [int(m[1]) for m in re.finditer(r"^\+ [^:\n]+:(\d+)[^:\n]*: echo", r.stderr.decode(), re.M)]
    words = r.stdout.decode().split()
    if len(ran) != len(words):
        fail(f"{name}: traced {len(ran)} echoes, printed {len(words)}: {r.stderr.decode()[-300:]}")
        return
    _, nodes, edges = graphs(run("--flowchart=edges", path).stdout.decode())[0]
    # (line, word) names a box; a line may hold several commands.
    where = {}
    for i, (line, text) in nodes.items():
        m = re.search(r"\becho (\w+)", text)
        if m:
            where[(line, m[1])] = i
    # `break` leaves the finally/defer boxes between two echoes, so a path may
    # pass anything that is not itself an echo.
    echo = set(where.values())

    def reaches(a, b):
        todo, seen = [a], set()
        while todo:
            x = todo.pop()
            for f, t in edges:
                if f != x:
                    continue
                if t == b:
                    return True
                if t not in echo and t not in seen:
                    seen.add(t)
                    todo.append(t)
        return False

    boxes = [where.get((line, word)) for line, word in zip(ran, words)]
    if None in boxes:
        fail(f"{name}: no box for some command: {list(zip(ran, words))}")
        return
    for a, b in zip([0] + boxes, boxes):
        if not reaches(a, b):
            fail(f"{name}: no path from {nodes[a]} to {nodes[b]}")


HOSTILE = 'echo "<script>alert(1)</script> & \\"q\\"" \'</text></svg>\'\n' \
    'var x = "\x1b[31mred\x07 ‮\u0000"\n'.replace("\u0000", "") + \
    'echo 日本語日本語日本語日本語日本語日本語日本語日本語日本語日本語日本語日本語 \udcff\n' \
    'fn f() { echo "a\n\tb" }\ntest "<x>&\x1b" { }\n'

with tempfile.TemporaryDirectory() as tmp:
    for name, script in RUNS.items():
        check_run(name, script, tmp)
    charts = 0
    for path in sorted(glob.glob(os.path.join(root, "tests/spec/*.dksh")) + glob.glob(os.path.join(root, "examples/*.dksh"))):
        charts += check_drawing(path)
    path = os.path.join(tmp, "hostile.dksh")
    open(path, "wb").write(HOSTILE.encode("utf-8", "surrogateescape"))
    check_drawing(path)
    for fmt in ("ascii", "svg"):
        out = run("--flowchart=" + fmt, path).stdout
        if re.search(rb"[\x00-\x08\x0b-\x1f\x7f]", out) or "‮".encode() in out:
            fail(f"hostile: raw control characters in {fmt}")
        if fmt == "svg" and (b"<script>" in out or out.count(b"</svg>") != 1):
            fail("hostile: markup from the script reached the SVG")
    # Deep nesting, and many jumps to one place.
    path = os.path.join(tmp, "deep.dksh")
    open(path, "w").write("var x = 0\n" + "if (x == 0) {\n" * 40 + "echo x\n" + "}\n" * 40
                          + "fn f(a) {\n" + "if (a) { return 1 }\n" * 60 + "}\n")
    check_drawing(path)
    # Shapes and calls.
    path = os.path.join(tmp, "calls.dksh")
    open(path, "w").write("fn d(x) { return x }\nfn f(n) { if (n) { return f(n - 1) }\n return d(1) }\nvar g = d\nprint(map([1], d))\nprint(g(2))\nf(3)\n")
    kinds = [l.split()[2] for l in run("--flowchart=edges", path).stdout.decode().splitlines() if l.startswith("call ")]
    if sorted(kinds) != ["callback", "callback", "direct", "direct", "direct", "indirect"]:
        fail(f"call kinds: {kinds}")
    for extra in (["--calls=off"], ["--calls=numbers"], ["--ratio=16:9"], ["--ratio=1:1", "--calls=numbers"], ["--columns=2"], ["--ratio=slide", "--calls=off"]):
        r = run("--flowchart=svg", *extra, path)
        try:
            xml.dom.minidom.parseString(r.stdout)
        except Exception as x:
            fail(f"svg {extra}: {x}")
    n = run("--flowchart=svg", path).stdout.count(b'class="call"')
    if n != 6 or b'class="call"' in run("--flowchart=svg", "--calls=off", path).stdout:
        fail(f"connectors: {n}")
    # Nothing is run.
    path = os.path.join(tmp, "norun.dksh")
    open(path, "w").write(f"touch {tmp}/ran\nvar x = $(touch {tmp}/ran2)\n")
    run("--flowchart", path)
    if os.path.exists(f"{tmp}/ran") or os.path.exists(f"{tmp}/ran2"):
        fail("--flowchart ran the script")

print(f"flowchart: {len(RUNS)} traced scripts, {charts} charts from the tests and examples, {failed} failed")
sys.exit(1 if failed else 0)
