#!/bin/bash
# Wait for the caught U-Boot prompt, load the image into RAM over TFTP and boot it. No flash writes.
cd "$(dirname "$0")"; L=../logs/serial.log; IMG=${IMG:-../images/sonicwave-231c-initramfs.itb}; T=/srv/tftp/sonicwave.itb
until r=$(./seriald.py status) && grep -q '"catching": false' <<<"$r"; do sleep 0.3; done
echo "$r"; grep -q 'prompt reached' <<<"$r" || exit 1
cmp -s $IMG $T || { echo "TFTP copy is not the current image, not loading"; exit 5; }
SZ=$(stat -c %s $IMG)
s(){ local M=$(wc -l < $L) i; ./seriald.py send "$1" | grep -q '"ok": true' || { echo "REFUSED: $1"; return 1; }
  for ((i=0;i<$3*5;i++)); do sleep 0.2; tail -n +$((M+1)) $L | grep -qE "$2" && { sleep 0.5; tail -n +$((M+1)) $L | cut -c1-170 | tail -n 45; return 0; }; done; echo "TIMEOUT: $1"; return 1; }
sleep 1
s 'setenv serverip 192.168.1.10' '\] \(IPQ40xx\) #' 5 || exit 2
for try in 1 2 3 4; do o=$(s 'ping 192.168.1.10' 'is alive|not alive' 20); grep -q '1.10 is alive' <<<"$o" && break; sleep 2; done
echo "$o"; grep -q '1.10 is alive' <<<"$o" || exit 3
o=$(s 'tftpboot 0x84000000 sonicwave.itb' 'Bytes transferred|Retry count|error' 60); grep -v '####' <<<"$o"; grep -q "Bytes transferred = $SZ " <<<"$o" || exit 4
M=$(wc -l < $L); ./seriald.py send 'bootm 0x84000000' >/dev/null
for ((i=0;i<300;i++)); do sleep 0.2; X=$(tail -n +$((M+3)) $L)
  grep -q 'Format: Log' <<<"$X" && { ./seriald.py catch 60 >/dev/null; echo "RESET during boot, catch rearmed"; exit 6; }
  grep -qE 'Bad (Data )?Hash|ERROR|Kernel panic' <<<"$X" && { echo "BOOT FAILED"; tail -n 20 <<<"$X"; exit 7; }
  grep -q 'Please press Enter' <<<"$X" && { echo "OPENWRT UP"; exit 0; }; done; echo "TIMEOUT booting"; tail -n 20 $L; exit 8
