#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Parser/checker fuzzing: `dksh -n` over mutated real scripts and generated nonsense.

Usage: parser_fuzz.py DKSH [SECONDS] [SEED]

`-n` only parses and checks; it never runs the script, so nothing here executes a command. The pass condition is the
documented one: a diagnostic or a clean check (exit 0, 1 or 2), never a crash (a signal, a Zig panic, "thread ... panic"),
and never a hang (a 10 s limit). Every failing input is written to tests/fuzz/crashes/ and is meant to be fixed and
then copied into tests/fuzz/corpus/, which this script replays first on every run (the regression corpus)."""
import glob, os, random, subprocess, sys, tempfile, time

dksh = sys.argv[1] if len(sys.argv) > 1 else "./zig-out/usr/bin/dksh"
budget = float(sys.argv[2]) if len(sys.argv) > 2 else 60
seed = int(sys.argv[3]) if len(sys.argv) > 3 else int(time.time())
here = os.path.dirname(os.path.abspath(__file__))
root = os.path.dirname(os.path.dirname(here))
crash_dir = os.path.join(here, "crashes")
rnd = random.Random(seed)
print("seed", seed)
passed = failed = 0


def run(data, name):
    """Check one input; return None when fine, else a reason."""
    global passed, failed
    with tempfile.NamedTemporaryFile(suffix=".dksh", delete=False) as f:
        f.write(data)
        path = f.name
    try:
        r = subprocess.run([dksh, "-n", path], capture_output=True, timeout=10)
        err = r.stderr.decode(errors="replace")
        bad = None
        if r.returncode < 0:
            bad = "signal %d" % -r.returncode
        elif r.returncode not in (0, 1, 2):
            bad = "exit %d" % r.returncode
        elif "panic" in err or "reached unreachable" in err or "integer overflow" in err or "index out of bounds" in err:
            bad = "panic: " + err[:200]
    except subprocess.TimeoutExpired:
        bad = "timeout (10 s)"
    finally:
        os.unlink(path)
    if bad:
        failed += 1
        os.makedirs(crash_dir, exist_ok=True)
        out = os.path.join(crash_dir, "%s-%d.dksh" % (name, failed))
        open(out, "wb").write(data)
        print("FAIL", name, bad, "->", out)
    else:
        passed += 1
    return bad


# 1. the regression corpus, then the real scripts
for p in sorted(glob.glob(os.path.join(here, "corpus", "*"))):
    run(open(p, "rb").read(), "corpus-" + os.path.basename(p))
seeds = []
for pat in ("examples/*.dksh", "modules/*/*.dksh", "tools/*.dksh", "data/*.dksh", "data/dkshrc.d/*.dksh", "tests/spec/*.dksh"):
    for p in glob.glob(os.path.join(root, pat)):
        seeds.append(open(p, "rb").read())
if not seeds:
    sys.exit("no seed scripts found")

TOKENS = [b"(", b")", b"{", b"}", b"[", b"]", b'"', b"'", b"`", b"$(", b"${", b"|>", b"|", b"&&", b"||", b"=>", b"=", b"==",
          b"..", b".", b",", b";", b"\n", b"\\", b"\x00", b"\xff\xfe", b"\xc3", b"#", b"$", b"@", b"~", b"!", b"?", b"*",
          b"fn ", b"if ", b"else ", b"for ", b"while ", b"in ", b"try ", b"catch ", b"return ", b"import ", b"var ",
          b"0x", b"1e999", b"9" * 40, b"-9223372036854775808", b"1/0", b"0/0", b"nan", b"inf", b'"""', b"${${${"]


def mutate(b):
    b = bytearray(b)
    for _ in range(rnd.randint(1, 6)):
        k = rnd.randrange(8)
        i = rnd.randrange(len(b) + 1)
        if k == 0 and b:
            del b[min(i, len(b) - 1)]
        elif k == 1:
            b[i:i] = rnd.choice(TOKENS)
        elif k == 2 and b:
            b[min(i, len(b) - 1)] = rnd.randrange(256)
        elif k == 3:
            b = b[:i]  # unexpected end of file at any position
        elif k == 4 and b:
            j = min(len(b), i + rnd.randint(1, 80))
            b[i:i] = b[i:j]  # duplicate a piece
        elif k == 5:
            b[i:i] = rnd.choice(TOKENS) * rnd.randint(2, 200)  # deep nesting, long runs
        elif k == 6 and b:
            j = min(len(b), i + rnd.randint(1, 200))
            del b[i:j]
        else:
            b[i:i] = bytes(rnd.randrange(256) for _ in range(rnd.randint(1, 20)))
    return bytes(b)


def nonsense():
    n = rnd.choice([1, 5, 30, 300])
    return b"".join(rnd.choice(TOKENS) if rnd.random() < 0.8 else bytes([rnd.randrange(256)]) for _ in range(n))


# 2. fixed edge inputs
for name, data in {
    "empty": b"", "newline": b"\n", "nul": b"\x00", "bom": b"\xef\xbb\xbf", "lone-quote": b'"',
    "deep-parens": b"(" * 20000, "deep-braces": b"{" * 20000, "deep-brackets": b"[" * 20000,
    "deep-expr": b"var x = " + b"(" * 5000 + b"1" + b")" * 5000 + b"\n",
    "long-ident": b"var " + b"a" * 200000 + b" = 1\n", "long-line": b"print(" + b'"x" + ' * 50000 + b'"y")\n',
    "many-stmts": b"var a = 1\n" * 200000, "overflow": b"var a = 9223372036854775807 + 1\nvar b = -9223372036854775808 - 1\n",
    "div0": b"var a = 1 / 0\nvar b = 1 % 0\nvar c = 0.0 / 0.0\n", "bad-utf8": b'var s = "\xff\xfe\xc3"\n',
    "eof-in-sub": b"var a = $(echo $(echo $(", "eof-in-str": b'var a = "abc ${x', "eof-escape": b'var a = "abc\\',
    "nested-sub": b"var a = " + b"$(echo " * 300 + b")" * 300 + b"\n",
}.items():
    run(data, "edge-" + name)

# 3. mutation and generation until the time is up
end = time.time() + budget
n = 0
while time.time() < end:
    n += 1
    run(mutate(rnd.choice(seeds)) if rnd.random() < 0.8 else nonsense(), "fuzz")
print("fuzz parser: %d passed, %d failed (seed %d, %d mutated inputs)" % (passed, failed, seed, n))
sys.exit(1 if failed else 0)
