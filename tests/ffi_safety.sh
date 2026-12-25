#!/bin/bash
# The safety of ffi. With the real helper: what a Pointer, a Library, a function and a view are, and
# what happens to them when the helper is closed, stops or starts again (tests/ffi_safety/real.dksh).
# With a stand-in that misbehaves: a helper of another protocol, a handshake that is not one, a helper
# that goes away in the middle of a call. Every case must end, quickly, with a message.
# Usage: ffi_safety.sh [path of dksh]. The real-helper part is skipped when there is no dksh-ffi (beside dksh or in zig-out/usr/bin).
cd "$(dirname "$0")/.." || exit 2
dksh="${1:-zig-out/usr/bin/dksh}"
dksh="$(cd "$(dirname "$dksh")" && pwd)/$(basename "$dksh")"
fail=0

# in a build run dksh is in the cache, away from the helper that zig-out holds
real=""
for h in "$(dirname "$dksh")/dksh-ffi" "$PWD/zig-out/usr/bin/dksh-ffi"; do [ -x "$h" ] && { real="$h"; break; }; done
if [ -n "$real" ] && [ -e /lib/x86_64-linux-gnu/libc.so.6 -o -e /usr/lib/libc.so.6 -o -e /lib64/libc.so.6 -o -e /lib/libc.so.6 ]; then
	out="$(DKSH_FFI="$real" timeout 60 "$dksh" tests/ffi_safety/real.dksh 2>&1)"
	if [ "$out" == "$(cat tests/ffi_safety/real.out)" ]; then echo "ok   ffi: pointers, libraries, views, closing, crashing"
	else
		echo "FAIL ffi: real helper"; diff <(echo "$out") tests/ffi_safety/real.out | head -10; fail=1
	fi
else
	echo "ffi: the real-helper test is skipped (no dksh-ffi beside dksh, or no libc.so.6 to open)"
fi

if [ -n "$real" ] && command -v python3 > /dev/null; then
	if out="$(python3 -I tests/ffi_requests.py "$real" 2>&1)"; then echo "ok   ffi: requests with a bad pointer are answered with an error"
	else echo "FAIL ffi: bad requests"; echo "$out" | grep FAIL | head -5; fail=1; fi
fi

fake="$PWD/tests/ffi_safety/fake_helper.py"
case_() { # mode, text the output must contain
	local mode="$1" want="$2" out
	out="$(DKSH_FFI="$fake" FAKE_MODE="$mode" timeout 20 "$dksh" tests/ffi_safety/fake.dksh 2>&1)"
	local rc=$?
	if [ $rc -eq 124 ]; then echo "FAIL ffi: $mode: it hung"; fail=1
	elif [[ "$out" == *"$want"* ]]; then echo "ok   ffi: $mode"
	else echo "FAIL ffi: $mode: wanted \"$want\", got: $out"; fail=1; fi
}
command -v python3 > /dev/null || { echo "ffi: the stand-in tests are skipped (no python3)"; exit $fail; }
# the DKSH_FFI path is tried first, so the stand-in is used even where the real helper is installed
case_ badproto "speaks protocol 99, and this dksh needs protocol 1"
case_ noproto "gave no protocol number"
case_ junk "not JSON"
case_ notmap "not a record"
case_ eof "the helper program stopped"
case_ halfhello "the helper program stopped"
case_ vanish "the helper program stopped"
case_ vanish "then: ffi: the helper program stopped earlier"
case_ truncated "the helper program stopped"
case_ truncated "then: ffi: the helper program stopped earlier"
case_ good "Pointer"
exit $fail
