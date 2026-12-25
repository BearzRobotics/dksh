#!/bin/bash
# Boots dksh as the real PID 1 of a Linux kernel in qemu (an initramfs of dksh and a
# static busybox), and checks it: it is process 1, it collects orphaned children, and
# the status of its own children still reaches `status()`.
#
# Not part of `zig build test`, since it needs a kernel image you can read:
#   tests/qemu_init.sh [dksh] [kernel]     (DKSH_KERNEL names the kernel too)
# It needs qemu-system-x86_64, a static busybox, cpio, and /dev/kvm (or it is slow).
dksh="$(readlink -f "${1:-zig-out/usr/bin/dksh}")"
kernel="${2:-${DKSH_KERNEL:-}}"
[ -n "$kernel" ] && [ -r "$kernel" ] || { echo "qemu init: skipped (give a readable kernel image)"; exit 0; }
for c in qemu-system-x86_64 busybox cpio; do command -v $c >/dev/null || { echo "qemu init: skipped ($c missing)"; exit 0; }; done
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
mkdir -p "$dir"/fs/{bin,proc,sys,dev,tmp}
cp "$dksh" "$dir/fs/init"
cp "$(command -v busybox)" "$dir/fs/bin/busybox"
for c in sh sleep mount poweroff grep; do ln -s busybox "$dir/fs/bin/$c"; done
cat >"$dir/fs/test.dksh" <<'SCRIPT'
mount -t proc proc /proc
print("INIT pid=${sys.pid()}\n")
sh -c 'sleep 0.3 & exit 0'
sleep 1
print("INIT zombies=${status(grep -q " Z " /proc/[0-9]*/stat) == 1 ? "none" : "some"}\n")
print("INIT status=${status(sh -c 'exit 7')}\n")
poweroff -f
SCRIPT
(cd "$dir/fs" && find . | cpio -o -H newc 2>/dev/null | gzip -n >"$dir/initramfs.gz")
accel=""; [ -w /dev/kvm ] && accel="-enable-kvm"
got="$(timeout 120 qemu-system-x86_64 $accel -m 512 -nographic -no-reboot -kernel "$kernel" -initrd "$dir/initramfs.gz" \
    -append "console=ttyS0 rdinit=/init panic=-1 -- /test.dksh" 2>&1 | tr -d '\r' | grep -ao 'INIT [a-z]*=[a-z0-9]*' | tr '\n' ' ')"
if [ "$got" = "INIT pid=1 INIT zombies=none INIT status=7 " ]; then echo "qemu init: ok"; else echo "FAIL qemu init: got '$got'"; exit 1; fi
