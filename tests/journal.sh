#!/bin/bash
# The journal module (examples/journal) against the real journal, through libsystemd and ffi.
# Skipped where there is no systemd journal, no libsystemd or no dksh-ffi beside dksh.
# Usage: journal.sh [path of dksh]
cd "$(dirname "$0")/.." || exit 2
dksh="${1:-zig-out/bin/dksh}"
dksh="$(cd "$(dirname "$dksh")" && pwd)/$(basename "$dksh")"
real=""
for h in "$(dirname "$dksh")/dksh-ffi" "$PWD/zig-out/bin/dksh-ffi"; do [ -x "$h" ] && { real="$h"; break; }; done
if [ -z "$real" ] || [ ! -S /run/systemd/journal/dev-log ] || ! ls /usr/lib/*/libsystemd.so.0 /usr/lib/libsystemd.so.0 /lib/*/libsystemd.so.0 /usr/lib64/libsystemd.so.0 2>/dev/null | grep -q .; then
	echo "journal: skipped (needs a running systemd journal, libsystemd and dksh-ffi)"
	exit 0
fi
out="$(DKSH_FFI="$real" timeout 60 "$dksh" tests/journal/check.dksh 2>&1)"
if [ "$out" == "$(cat tests/journal/check.out)" ]; then echo "ok   journal: send, read, match, grep, refusals"; exit 0; fi
echo "FAIL journal"; diff <(echo "$out") tests/journal/check.out | head -10; exit 1
