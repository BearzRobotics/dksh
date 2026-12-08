#!/usr/bin/env python3
"""What dksh ships must not use a graphics feature Ghostty lacks.

The standard library covers the whole Kitty protocol, but the shell's own code,
its scripts, examples and startup files have to work on Ghostty (the table in
kitty-zig's README, Ghostty 1.3.1). The examples inside the help for those very
functions are documentation, not something dksh runs, and are not checked.
"""
import glob, os, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# In dksh source: (pattern, what Ghostty does not do).
SCRIPT = [
    (r"\bterm\.(addFrame|animate|composeFrames)\b", "animation"),
    (r"\brelative\s*:", "relative placements"),
    (r"\b(start|length)\s*:(?=[^\n]*medium)|medium\s*:\s*\"file\"[^\n]*\b(start|length)\s*:", "part of a file"),
    (r"\bdeleteImages\(\s*\{[^}]*\b(cursor|cell|idRange|frames)\s*:", "this way of deleting"),
]
# In Zig sources that use kitty-zig, other than the one that gives scripts the
# whole protocol.
ZIG = [
    (r"kitty\.animation", "animation"),
    (r"\.relative\b", "relative placements"),
    (r"\.(at_cursor|cell_z|id_range|frames|frame)\b\s*(=|,|\})", "this way of deleting"),
    (r"kitty\.graphics\.Delete\b", "this way of deleting (check it)"),
]


def check(paths, rules):
    bad = []
    for path in paths:
        text = open(path, encoding="utf-8").read()
        for pattern, why in rules:
            for m in re.finditer(pattern, text):
                line = text.count("\n", 0, m.start()) + 1
                bad.append("%s:%d: Ghostty lacks %s: %s" % (os.path.relpath(path, ROOT), line, why, m.group(0)))
    return bad


def main():
    scripts = sorted(glob.glob(ROOT + "/examples/**/*.dksh", recursive=True)
                     + glob.glob(ROOT + "/data/**/*.dksh", recursive=True)
                     + glob.glob(ROOT + "/src/**/*.dksh", recursive=True))
    zig = sorted(p for p in glob.glob(ROOT + "/src/**/*.zig", recursive=True)
                 if os.path.basename(p) != "graphics.zig" and '@import("kitty_zig")' in open(p).read())
    # The patterns must still find what they are meant to.
    sample = 'term.animate(1)\n{relative: x}\nterm.image(p, {medium: "file", start: 1})\nterm.deleteImages({cell: [1, 2]})\n'
    missed = [why for pattern, why in SCRIPT if not re.search(pattern, sample)]
    bad = check(scripts, SCRIPT) + check(zig, ZIG)
    for line in bad:
        print(line)
    if missed:
        print("the check no longer sees:", ", ".join(missed))
    if len(scripts) < 5:
        print("too few scripts found:", scripts)
    ok = not bad and not missed and len(scripts) >= 5
    print("ghostty: %d scripts and %d Zig sources, %s" % (len(scripts), len(zig), "ok" if ok else "FAILED"))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
