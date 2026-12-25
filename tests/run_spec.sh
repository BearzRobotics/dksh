#!/bin/bash
# Golden tests (SPEC 10): each tests/spec/NAME.dksh runs with its stdout,
# stderr and exit status compared byte for byte against NAME.out, NAME.err
# and NAME.status. Every test is also run through `dksh -n` to make sure
# parse-only mode agrees with execution.
#
# usage: tests/run_spec.sh [path/to/dksh] [--bless]
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"
dksh="$(readlink -f "${1:-$root/zig-out/usr/bin/dksh}")"
bless=0
[ "${2:-}" = "--bless" ] && bless=1
cd "${SPEC_DIR:-$root/tests/spec}" || exit 1
export HOME=/nonexistent PATH=/usr/bin:/bin TZ=UTC LC_ALL=C DKSH_FFI="$root/zig-out/usr/bin/dksh-ffi"
# The import search path reads these; the golden names the directories it looked in.
unset XDG_DATA_HOME XDG_DATA_DIRS
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
pass=0; fail=0; skipped=0
os="$(uname -s | tr 'A-Z' 'a-z')"
# Two conventions for systems that differ (docs/PORTING.md):
#   NAME.only      one line, `systems -- reason`, for a test that is for some systems only; elsewhere it is skipped,
#                  and said so by name. The systems are the lower case `uname -s` (linux freebsd netbsd openbsd
#                  darwin). A reason is required. Prefer a portable test: this is for what cannot be.
#   NAME.OS.out    (also .err, .status) the result on system OS, when it legitimately differs.
# A test that hangs is a failure, not a stuck suite (where there is a `timeout` command); none reads the caller's
# terminal: stdin is /dev/null.
if command -v timeout >/dev/null 2>&1; then limit() { timeout 120 "$@"; }; else limit() { "$@"; }; fi
golden() { if [ -f "$n.$os.$1" ]; then echo "$n.$os.$1"; else echo "$n.$1"; fi; }
for t in *.dksh; do
    n="${t%.dksh}"
    if [ -f "$n.only" ]; then
        spec="$(head -n 1 "$n.only")"; systems="${spec%%--*}"; reason="${spec#*--}"
        if [ "$reason" = "$spec" ] || [ -z "$(echo "$reason" | tr -d ' ')" ]; then
            echo "FAIL $n: $n.only must say \`systems -- reason\`"; fail=$((fail+1)); continue
        fi
        if ! echo " $systems " | tr ',' ' ' | grep -qw "$os"; then
            echo "skip $n: only $(echo $systems) (${reason# })"; skipped=$((skipped+1)); continue
        fi
    fi
    limit "$dksh" "$t" >"$tmp/out" 2>"$tmp/err" </dev/null
    echo $? >"$tmp/status"
    if [ $bless = 1 ]; then
        cp "$tmp/out" "$(golden out)"; cp "$tmp/err" "$(golden err)"; cp "$tmp/status" "$(golden status)"
        continue
    fi
    ok=1
    for k in out err status; do
        if ! cmp -s "$tmp/$k" "$(golden $k)"; then
            ok=0
            echo "FAIL $n: $k differs"
            diff "$tmp/$k" "$(golden $k)" | head -6
        fi
    done
    # Parse-only mode must agree with the real run on syntax and name errors.
    limit "$dksh" -n "$t" >/dev/null 2>&1 </dev/null; nstat=$?
    status="$(cat "$tmp/status")"
    # (A failed command can also exit 2: its status is passed on.)
    if [ "$status" = "2" ] && [ "$nstat" = "0" ] && ! grep -q 'command failed with status' "$tmp/err"; then
        ok=0; echo "FAIL $n: dksh -n accepted a script the run rejected"
    fi
    if [ "$status" != "2" ] && [ "$nstat" != "0" ]; then
        ok=0; echo "FAIL $n: dksh -n reported errors but the run did not"
    fi
    if [ $ok = 1 ]; then pass=$((pass+1)); else fail=$((fail+1)); fi
done
[ $bless = 1 ] && { echo "blessed"; exit 0; }
echo "spec tests: $pass passed, $fail failed${skipped:+, $skipped skipped on $os}"
[ $fail = 0 ]
