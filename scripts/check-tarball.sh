#!/bin/bash
# Check that a source tarball builds offline: it holds zig-pkg/ with every package
# that build.zig.zon names, and every package those name in turn.
#
#   scripts/check-tarball.sh dist/dksh-VERSION.tar.gz
#
# ai/AGENTS.md, section 7: "the released source tarball MUST include zig-pkg/ for the
# project's dependencies and all of theirs [...] so that the release builds offline with
# no fetch". zig-pkg/ is in .gitignore, so `git archive` alone leaves it out; this check
# is what notices (issue #1: the alpha.9 tarball had none).
#
# It reads the package names (the .hash values) from the tarball's own build.zig.zon and
# from the build.zig.zon of each package in zig-pkg/, and requires a directory of that
# name for each. It does not re-hash the contents: that is what `zig build` does.
set -eu

tarball="${1:-}"
[ -f "$tarball" ] || { echo "usage: $0 dist/dksh-VERSION.tar.gz" >&2; exit 2; }

list="$(mktemp)"
trap 'rm -f "$list"' EXIT
tar -tzf "$tarball" > "$list"

top="$(head -n 1 "$list")"
top="${top%%/*}"
[ -n "$top" ] || { echo "$tarball is empty" >&2; exit 1; }

# The directories directly under zig-pkg/.
have="$(sed -n "s,^$top/zig-pkg/\([^/][^/]*\)/.*,\1,p" "$list" | sort -u)"
if [ -z "$have" ]; then
    echo "$tarball has no zig-pkg/ (the release would need the network to build)" >&2
    exit 1
fi

# The package names wanted: the root's, then those of each package present.
hashes() { sed -n 's/.*\.hash = "\([^"]*\)".*/\1/p'; }
want="$(tar -xzOf "$tarball" "$top/build.zig.zon" | hashes)"
[ -n "$want" ] || { echo "no dependencies found in $top/build.zig.zon" >&2; exit 1; }
for d in $have; do
    if grep -qx "$top/zig-pkg/$d/build.zig.zon" "$list"; then
        want="$want
$(tar -xzOf "$tarball" "$top/zig-pkg/$d/build.zig.zon" | hashes)"
    fi
done

want="$(printf '%s\n' "$want" | grep -v '^$' | sort -u)"
fail=0
for h in $want; do
    printf '%s\n' "$have" | grep -qx "$h" || { echo "zig-pkg/$h is missing from $tarball" >&2; fail=1; }
done
[ $fail = 0 ] || exit 1
echo "$tarball: zig-pkg/ holds all $(printf '%s\n' "$want" | wc -l) packages"
