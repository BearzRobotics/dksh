#!/bin/bash
# dksh as process 1 (in a PID namespace) collects orphans (grep finds no Z, status 1) and still hands its own
# children's statuses to wait. Skipped where unprivileged namespaces are refused.
dksh="$(readlink -f "${1:-zig-out/usr/bin/dksh}")"
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
cat >"$dir/t.dksh" <<'SCRIPT'
sh -c 'sleep 0.2 & exit 0'
sleep 0.1 &
wait
sleep 0.6
print("${sys.pid()}\n")
print("${status(sh -c 'exit 3')}\n")
print("${status(ps -o stat= | grep -q '^Z')}\n")
SCRIPT
if ! unshare -r -p -f --mount-proc true 2>/dev/null; then echo "init reaping: skipped (no PID namespaces)"; exit 0; fi
got="$(unshare -r -p -f --mount-proc "$dksh" "$dir/t.dksh" 2>&1 | tr '\n' ' ')"
if [ "$got" = "1 3 1 " ]; then echo "init reaping: ok"; else echo "FAIL init reaping: got '$got'"; exit 1; fi
