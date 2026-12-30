#!/bin/bash
# Read-only backup: dump given mtd numbers over SSH, then re-read on the AP and compare SHA256.
D=$1; shift; mkdir -p "$D"; chmod 700 "$D"; umask 077
S=(ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=8 -o BatchMode=yes root@192.168.1.1)
"${S[@]}" 'cat /proc/mtd' > "$D/proc_mtd.txt" || exit 1
rc=0
for n in "$@"; do
  f=$D/mtd$n.bin; [ -e "$f" ] && { echo "mtd$n exists, skipped"; continue; }
  "${S[@]}" "nanddump -q --bb=padbad /dev/mtd${n}" > "$f.part" 2> "$D/mtd$n.log" || { echo "mtd$n READ FAILED"; rc=1; continue; }
  want=$((16#$(awk -v m="mtd$n:" '$1==m{print $2}' "$D/proc_mtd.txt"))); got=$(stat -c %s "$f.part")
  a=$(sha256sum < "$f.part" | cut -d' ' -f1)
  b=$("${S[@]}" "nanddump -q --bb=padbad /dev/mtd${n} 2>/dev/null | sha256sum" | cut -d' ' -f1)
  if [ "$want" = "$got" ] && [ "$a" = "$b" ]; then mv "$f.part" "$f"; echo "$a  mtd$n.bin" >> "$D/SHA256SUMS"; echo "mtd$n OK $got bytes"; else echo "mtd$n MISMATCH size $got/$want"; rc=1; fi
done
exit $rc
