#!/usr/bin/env python3
"""Output that ends without a new line (`printf x`, `curl https://api.ipify.org`) must still be on the screen
when the prompt comes back: the prompt used to start with a return and a clear to the end of the screen and
wiped it. Like zsh, dksh marks the cut-off line with a `%` and draws the prompt on the next row; after
output that ended in a new line nothing extra shows. The screen is worked out here from the bytes the
terminal received, with the few controls dksh uses (return, new line, cursor up/right, clears, auto wrap)."""
import os, re, shutil, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ptylib import Session

root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
COLS = 60
failures = []


def check(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"  {detail!r}"))
    if not cond:
        failures.append(name)


def screen(data):
    """The rows a terminal would show for these bytes (60 columns, auto wrap with the wait at the last column)."""
    rows = [[" "] * COLS]
    r = c = 0
    wrap = False
    i = 0
    s = data.decode(errors="replace")
    while i < len(s):
        ch = s[i]
        if ch == "\x1b" and s[i + 1:i + 2] in ("(", ")"):
            i += 3   # a character set choice, as in the reset sequence
            continue
        if ch == "\x1b" and s[i + 1:i + 2] == "[":
            m = re.match(r"\x1b\[([0-9;?]*)([A-Za-z])", s[i:])
            if not m:
                i += 1
                continue
            arg, cmd = m.group(1), m.group(2)
            n = int(arg) if arg.isdigit() else 1
            if cmd == "A": r = max(0, r - n)
            elif cmd == "C": c = min(COLS - 1, c + n)
            elif cmd == "K": rows[r][c:] = [" "] * (COLS - c)
            elif cmd == "J":
                rows[r][c:] = [" "] * (COLS - c)
                for k in range(r + 1, len(rows)): rows[k] = [" "] * COLS
            wrap = False
            i += len(m.group(0))
            continue
        i += 1
        if ch == "\r": c = 0; wrap = False
        elif ch == "\n":
            r += 1; wrap = False
            while r >= len(rows): rows.append([" "] * COLS)
        elif ch >= " ":
            if wrap:
                r += 1; c = 0; wrap = False
                while r >= len(rows): rows.append([" "] * COLS)
            rows[r][c] = ch
            if c == COLS - 1: wrap = True
            else: c += 1
    return [("".join(x)).rstrip() for x in rows]


home = os.path.realpath(tempfile.mkdtemp())
os.makedirs(home + "/.config/dksh")
open(home + "/.config/dksh/dkshrc.dksh", "w").write('fn prompt() { return "PS> " }\n')
try:
    env = {"HOME": home, "DKSH_SYSCONFDIR": home + "/no-system-config", "XDG_CONFIG_HOME": home + "/.config",
           "XDG_STATE_HOME": home + "/.state", "TERM": "xterm", "USER": "tester", "NO_COLOR": "1",
           "PATH": "/usr/bin:/bin"}
    s = Session([DKSH], cwd=home, env=env, cols=COLS)
    s.read(0.6); s.clear()

    s.send("printf 'ip=%s' 162.246.113.4\r"); s.read(1.0)
    rows = screen(s.buf)
    text = "\n".join(rows)
    check("output without a new line is still on the screen", "ip=162.246.113.4" in text, rows)
    check("it is marked with a % and the prompt is on the next row",
          any(r.startswith("ip=162.246.113.4") and r.rstrip().endswith("%") for r in rows) and rows[[i for i, r in enumerate(rows) if r.startswith("ip=162.246.113.4")][0] + 1].startswith("PS>") if "ip=162.246.113.4" in text else False, rows)

    s.clear(); s.send("echo done\r"); s.read(0.8)
    rows = screen(s.buf)
    check("output that ends in a new line gets no mark", not any("%" in r for r in rows), rows)
    check("and no blank row between it and the prompt", "done" in rows and rows[rows.index("done") + 1].startswith("PS>"), rows)

    s.clear(); s.send("printf ''\r"); s.read(0.8)
    rows = screen(s.buf)
    check("a command with no output at all gets no mark", not any("%" in r for r in rows), rows)
    s.close()
finally:
    shutil.rmtree(home, ignore_errors=True)

print(f"\nunfinished line tests: {len(failures)} failed")
sys.exit(1 if failures else 0)
