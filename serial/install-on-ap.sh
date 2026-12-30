#!/bin/sh
# Runs ON THE AP from the RAM-booted recovery image. Files are in /tmp/install.
# "check" only reads. "WRITE" erases and writes mtd "kernel" and "ubi", nothing else.
cd /tmp/install || exit 1
die() { echo "STOP: $1"; exit 1; }
[ "$(cat /tmp/sysinfo/board_name)" = "sonicwall,sonicwave-231c" ] || die "wrong board"
grep -q '^mtd10: 00800000 00020000 "kernel"$' /proc/mtd || die "mtd10 is not kernel"
grep -q '^mtd11: 03800000 00020000 "ubi"$' /proc/mtd || die "mtd11 is not ubi"
[ "$(cat /sys/class/mtd/mtd10/offset)" = 16777216 ] || die "kernel offset"
[ "$(cat /sys/class/mtd/mtd11/offset)" = 25165824 ] || die "ubi offset"
grep -q ' / tmpfs\|^rootfs / ' /proc/mounts || die "not running from RAM"
sha256sum -c SHA256SUMS || die "bad files"
KS=$(wc -c < kernel); RS=$(wc -c < root)
echo "bad blocks: kernel $(cat /sys/class/mtd/mtd10/bad_blocks), ubi $(cat /sys/class/mtd/mtd11/bad_blocks)"
ls -d /sys/class/ubi/ubi[0-9]* 2>/dev/null && die "ubi already attached"
[ "$1" = WRITE ] || { echo "CHECK OK, nothing written"; exit 0; }
echo "== kernel"; mtd erase kernel && mtd write kernel kernel || die "kernel write"
got=$(nanddump -q --bb=skipbad /dev/mtd10 2>/dev/null | head -c $KS | sha256sum | cut -d' ' -f1)
[ "$got" = "$(sha256sum < kernel | cut -d' ' -f1)" ] || die "kernel read-back differs"
echo "kernel verified"
echo "== rootfs"; ubiformat /dev/mtd11 -y -q && ubiattach -m 11 || die "ubi format"
ubimkvol /dev/ubi0 -N rootfs -s $RS && ubiupdatevol /dev/ubi0_0 root || die "rootfs write"
got=$(head -c $RS /dev/ubi0_0 | sha256sum | cut -d' ' -f1)
[ "$got" = "$(sha256sum < root | cut -d' ' -f1)" ] || die "rootfs read-back differs"
echo "rootfs verified"
ubimkvol /dev/ubi0 -N rootfs_data -m || die "rootfs_data"
sync; echo "INSTALL OK"
