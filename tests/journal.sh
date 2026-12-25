#!/bin/bash
# The journal module (modules/journal) against the real journal, through libsystemd and ffi.
# Skipped where there is no systemd journal, no libsystemd or no dksh-ffi beside dksh.
# Usage: journal.sh [path of dksh]
cd "$(dirname "$0")/.." || exit 2
dksh="${1:-zig-out/usr/bin/dksh}"
dksh="$(cd "$(dirname "$dksh")" && pwd)/$(basename "$dksh")"
real=""
for h in "$(dirname "$dksh")/dksh-ffi" "$PWD/zig-out/usr/bin/dksh-ffi"; do [ -x "$h" ] && { real="$h"; break; }; done
if [ -z "$real" ] || [ ! -S /run/systemd/journal/dev-log ] || ! ls /usr/lib/*/libsystemd.so.0 /usr/lib/libsystemd.so.0 /lib/*/libsystemd.so.0 /usr/lib64/libsystemd.so.0 2>/dev/null | grep -q .; then
	echo "journal: skipped (needs a running systemd journal, libsystemd and dksh-ffi)"
	exit 0
fi
export DKSH_FFI="$real"
out="$(timeout 60 "$dksh" tests/journal/check.dksh 2>&1)"
if [ "$out" == "$(cat tests/journal/check.out)" ]; then echo "ok   journal: send, read, match, grep, until, boot, refusals"; else
	echo "FAIL journal"; diff <(echo "$out") tests/journal/check.out | head -10; exit 1
fi
# follow: an entry sent from another process while it waits
export FOLLOW_MARK="dksh-follow-test-$$"
( sleep 1; "$dksh" -c 'import "modules/journal/journal" as j; j.send(env.FOLLOW_MARK, {priority: "warning"})' ) &
sender=$!
out="$(timeout 60 "$dksh" tests/journal/follow.dksh 2>&1)"
wait "$sender"
if [ "$out" == "true true" ]; then echo "ok   journal: follow sees an entry that arrives"; else echo "FAIL journal follow: $out"; exit 1; fi
# jctl against the real journal; it imports journal by name, so give it a library directory
lib="$(mktemp -d)"; trap 'rm -rf "$lib"' EXIT
mkdir -p "$lib/dksh/lib"; cp modules/journal/journal.dksh "$lib/dksh/lib/"; export XDG_DATA_HOME="$lib"
jc() { timeout 60 "$dksh" tests/journal/jctl.dksh "$@"; }
mark="dksh-jctl-test-$$"
export MK="$mark"; "$dksh" -c 'import "modules/journal/journal" as j; j.send(env.MK, {priority: "err", fields: {JOB: "jctl"}})'
for _ in $(seq 50); do [ -n "$(jc --since -5m -g "^$mark$" -o cat)" ] && break; sleep 0.1; done
fail=0
t() { if [ "$2" == "$3" ]; then echo "ok   jctl: $1"; else echo "FAIL jctl: $1: got [$2] want [$3]"; fail=1; fi; }
t "cat shows the message only" "$(jc --since -5m -g "^$mark$" -o cat)" "$mark"
t "short has the identifier and message" "$(jc --since -5m -g "^$mark$" | grep -c ": $mark$")" "1"
t "json is one record with the message" "$(jc --since -5m -g "^$mark$" -o json | python3 -c 'import sys,json; r=json.loads(sys.stdin.read()); print(r["message"], r["priority"], r["fields"]["JOB"])')" "$mark 3 jctl"
t "-b finds it in this boot" "$(jc -b --since -5m -g "^$mark$" -o cat)" "$mark"
t "-p err finds it" "$(jc -p err --since -5m -g "^$mark$" -o cat)" "$mark"
t "-p crit does not" "$(jc -p crit --since -5m -g "^$mark$" -o cat)" ""
t "--since -1m finds it" "$(jc --since -1m -g "^$mark$" -o cat)" "$mark"
t "--until -1h does not" "$(jc --since -3h --until -1h -g "^$mark$" -o cat)" ""
t "--since in the future finds nothing" "$(jc --since +1h -o cat)" ""
t "--since and -n keeps the last N" "$(jc --since -1m -n 1 -g "^$mark$" -o cat)" "$mark"
t "-n 0 prints nothing" "$(jc -n 0)" ""
exit $fail
