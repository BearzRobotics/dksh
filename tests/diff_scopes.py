#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Differential check of how names are found: run random programs full of
shadowing, closures and late declarations on two dksh builds and compare
output, errors and exit status.

usage: tests/diff_scopes.py OLD_DKSH NEW_DKSH [count] [first_seed]
"""
import os
import random
import subprocess
import sys
import tempfile

NAMES = ["a", "b", "c", "d", "len", "path"]


class Gen:
    def __init__(self, seed):
        self.r = random.Random(seed)
        self.n = 0

    def fresh(self, prefix):
        self.n += 1
        return f"{prefix}{self.n}"

    def name(self, seen):
        if seen and self.r.random() < 0.997:
            return self.r.choice(sorted(seen))
        return self.r.choice(NAMES[:4])

    def expr(self, seen, depth=0):
        k = self.r.randrange(6 if depth < 2 else 2)
        if k == 0:
            return str(self.r.randrange(10))
        if k == 1:
            return self.name(seen)
        if k == 2:
            return f"{self.expr(seen, depth + 1)} + {self.expr(seen, depth + 1)}"
        if k == 3:
            return f"show({self.expr(seen, depth + 1)})"
        if k == 4:
            return f"(q => q + {self.expr(seen, depth + 1)})({self.expr(seen, depth + 1)})"
        if self.r.random() < 0.15:
            return f"[{self.name(seen)}, {self.name(seen)}]"
        return self.name(seen)

    def block(self, seen, depth, loops):
        seen = set(seen)
        out = []
        for _ in range(self.r.randrange(1, 6)):
            out.append(self.stmt(seen, depth, loops))
        return "\n".join(out)

    def stmt(self, seen, depth, loops):
        r = self.r
        k = r.randrange(20 if depth < 4 else 7)
        if k == 0:
            n = r.choice(NAMES if r.random() < 0.1 else NAMES[:4])
            if n in seen and r.random() < 0.8:
                return f"{n} = {self.expr(seen)}"
            kw = "const" if r.random() < 0.1 else "var"
            text = f"{kw} {n} = {self.expr(seen)}"
            seen.add(n)
            return text
        if k == 1:
            return f"{self.name(seen)} = {self.expr(seen)}"
        if k == 2:
            return f"print({self.expr(seen)}, {self.expr(seen)})"
        if k == 3:
            f = self.fresh("w")
            return f'echo "{f}" "${{{self.name(seen)}}}"'
        if k == 4:
            return f"list.push(later, () => {self.expr(seen)})"
        if k == 5:
            return f"{self.name(seen)} += {r.randrange(3)}"
        if k == 6:
            if loops and r.random() < 0.5:
                return r.choice(["break", "continue"])
            return f"print({self.name(seen)})"
        if k == 7:
            els = f" else {{\n{self.block(seen, depth + 1, loops)}\n}}" if r.random() < 0.4 else ""
            return f"if ({r.choice(['true', 'false', 'true'])}) {{\n{self.block(seen, depth + 1, loops)}\n}}{els}"
        if k == 8:
            n = r.choice(NAMES[:4])
            return f"for ({n} in 0..{r.randrange(4)}) {{\n{self.block(seen | {n}, depth + 1, True)}\n}}"
        if k == 9:
            n = r.choice(NAMES[:4])
            g = self.fresh("g")
            # The body may change the loop variable, so count the turns too.
            return (f"var {g} = 0\nfor (var {n} = 0; {n} < {r.randrange(4)}; {n}++) {{\n"
                    f"{g}++\nif ({g} > 6) {{ break }}\n{self.block(seen | {n}, depth + 1, True)}\n}}")
        if k == 10:
            g = self.fresh("g")
            return f"var {g} = 0\nwhile ({g} < 2) {{\n{g}++\n{self.block(seen, depth + 1, True)}\n}}"
        if k == 11:
            f = self.fresh("f")
            p, q = r.sample(NAMES[:4], 2)
            default = f" = {p}" if r.random() < 0.4 else ""
            body = self.block(seen | {p, q}, depth + 1, False)
            call = f"print({f}({self.expr(seen)}, {self.expr(seen)}))"
            text = f"fn {f}({p}, {q}{default}) {{\n{body}\nreturn {self.expr(seen | {p, q})}\n}}"
            return f"{call}\n{text}" if r.random() < 0.3 else f"{text}\n{call}"
        if k == 12:
            return f"try {{\n{self.block(seen, depth + 1, loops)}\n}} catch (c) {{\nprint(c.message)\n}}"
        if k == 13:
            return f"defer print({self.name(seen)})"
        if k == 14:
            return (f"switch ({r.randrange(3)}) {{\n0 => {{\n{self.block(seen, depth + 1, loops)}\n}},\n"
                    f"else => {{\n{self.block(seen, depth + 1, loops)}\n}},\n}}")
        if k == 15:
            f = self.fresh("p")
            n = r.choice(NAMES[:4])
            body = self.block(seen | {n}, depth + 1, True)
            return (f"fn {f}({n}) {{\nfor (i in 0..3) {{\n{body}\nyield {self.expr(seen | {n})}\n}}\n}}\n"
                    f"for (item in {f}({self.expr(seen)})) {{ print(item) }}")
        if k == 16:
            c = self.fresh("C")
            p = r.choice(NAMES[:4])
            body = self.block(seen | {p}, depth + 1, False)
            return (f"class {c} {{\nvar a = {self.expr(seen)}\nfn m({p}) {{\n{body}\nreturn [self.a, {p}]\n}}\n}}\n"
                    f"var o{c} = {c}()\nprint(o{c}.m({self.expr(seen)}))\nvar m{c} = o{c}.m\nprint(m{c}(1))")
        if k == 17:
            x, y = r.sample(NAMES[:4], 2)
            text = f"var [{x}, {y}] = [{self.expr(seen)}, {self.expr(seen)}]"
            seen.update([x, y])
            return text
        if k == 18:
            h = self.fresh("h")
            return f"print({h}())\nfn {h}() {{ return {self.expr(seen)} }}"
        return f"if (true) {{\n{self.block(seen, depth + 1, loops)}\n}}"

    def program(self):
        head = "fn show(x) { print(x); return x }\nvar later = []\nvar a = 1\nvar b = 2\n"
        seen = {"a", "b"}
        parts = [self.stmt(seen, 0, False) for _ in range(self.r.randrange(3, 10))]
        tail = "for (fun in later) { try { print(fun()) } catch (e) { print(e.message) } }\n"
        return head + "\n".join(parts) + "\n" + tail


def run(binary, path, cwd, interactive):
    env = {"HOME": cwd, "PATH": "/usr/bin:/bin", "TZ": "UTC", "LC_ALL": "C", "PS1": "> ", "PS2": ". ",
           "XDG_STATE_HOME": cwd + "/state", "XDG_CONFIG_HOME": cwd + "/config"}
    try:
        if interactive:
            with open(path, "rb") as f:
                p = subprocess.run([binary, "-i"], stdin=f, capture_output=True, cwd=cwd, env=env, timeout=5)
        else:
            p = subprocess.run([binary, path], capture_output=True, cwd=cwd, env=env, timeout=5)
    except subprocess.TimeoutExpired:
        return ("timeout",)
    return (p.returncode, p.stdout, p.stderr)


def main():
    old, new = (os.path.abspath(x) for x in sys.argv[1:3])
    count = int(sys.argv[3]) if len(sys.argv) > 3 else 2000
    first = int(sys.argv[4]) if len(sys.argv) > 4 else 1
    bad = 0
    ran = 0
    slow = []
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, "p.dksh")
        for seed in range(first, first + count):
            state = os.path.join(tmp, "state", "dksh", "history")
            if os.path.exists(state):
                os.remove(state)
            with open(path, "w") as f:
                f.write(Gen(seed).program())
            # Every fourth program is also typed at a prompt, where names
            # are kept from one line to the next.
            for interactive in ([False, True] if seed % 4 == 0 else [False]):
                x = run(old, path, tmp, interactive)
                y = run(new, path, tmp, interactive)
                if x[0] == "timeout":
                    slow.append((seed, "prompt" if interactive else "script"))
                elif x[0] != 2:
                    ran += 1
                if x != y:
                    bad += 1
                    print(f"seed {seed} {'prompt' if interactive else 'script'} differs: {x[:1]} {y[:1]}")
                    if bad >= 5:
                        sys.exit(1)
    print(f"{count} programs, {ran} runs got past checking, {len(slow)} too slow to compare {slow[:5]}, {bad} differences")
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
