#!/bin/bash
# Guided OpenWrt install for a SonicWall SonicWave 231c.
#   flash/flash-ap.sh            back up, then install after you type FLASH
#   flash/flash-ap.sh --backup   back up and check only, never writes to the AP
# Needs: serial on J6, laptop Ethernet -> injector LAN -> AP. One AP at a time.
set -u -o pipefail
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(dirname "$HERE"); FW=$HERE/firmware
NIC=${NIC:-eno1}; LIP=192.168.1.10; AP=192.168.1.1; TFTP=/srv/tftp
SERIALD=${SERIALD:-$ROOT/serial/seriald.py}; LOAD=${LOAD:-$ROOT/serial/load_image.sh}
BACKUPS=${BACKUPS:-$ROOT/backup}; LOG=$ROOT/logs/serial.log
MODE=${1:-install}; case $MODE in install|--backup) ;; *) sed -n 2,5p "$0"; exit 2;; esac
SSHO=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=6 -o BatchMode=yes)
ap(){ ssh "${SSHO[@]}" root@$AP "$@"; }
step(){ printf '\n\033[1m== %s\033[0m\n' "$*"; }
die(){ printf '\n\033[31mSTOPPED: %s\033[0m\n' "$*"; exit 1; }
wait_ssh(){ local i; for ((i=0;i<$1;i++)); do timeout 8 ssh "${SSHO[@]}" root@$AP true 2>/dev/null </dev/null && return 0; sleep 1; done; return 1; }

step "1/7 Checking this laptop"
(cd "$FW" && sha256sum --quiet -c SHA256SUMS RECOVERY.sha256) || die "firmware files are damaged"
[ "$(df --output=avail -B1M "$ROOT" | tail -1)" -gt 600 ] || die "less than 600 MB free for the backup"
if ! "$SERIALD" status 2>/dev/null | grep -q '"port_open": true'; then
  echo "Starting the serial program..."; systemctl --user stop sonicwave-serial 2>/dev/null
  systemd-run --user --unit=sonicwave-serial --collect --working-directory="$ROOT/serial" /usr/bin/newgrp uucp -c \
    "exec $ROOT/serial/.venv/bin/python $ROOT/serial/seriald.py daemon" >/dev/null 2>&1; sleep 2
  "$SERIALD" status 2>/dev/null | grep -q '"port_open": true' || die "serial port not available: is the USB serial cable plugged in, and picocom/PuTTY closed?"
fi
ip -4 addr show "$NIC" | grep -q "inet $LIP/" || { echo "Setting $LIP on $NIC (needs sudo)"; sudo ip addr add $LIP/24 dev "$NIC" || die "no address on $NIC"; }
cmp -s "$FW/recovery.itb" $TFTP/sonicwave.itb || cp "$FW/recovery.itb" $TFTP/sonicwave.itb || die "cannot write $TFTP/sonicwave.itb"
pgrep -x dnsmasq >/dev/null || { echo "Starting the TFTP server (needs sudo)"; sudo dnsmasq --port=0 --enable-tftp --tftp-root=$TFTP --interface="$NIC" --bind-dynamic || die "TFTP server"; }
[ "$(timeout 15 curl -s tftp://$LIP/sonicwave.itb | sha256sum | cut -d' ' -f1)" = "$(sha256sum < "$FW/recovery.itb" | cut -d' ' -f1)" ] || die "TFTP does not serve the recovery image"
echo OK

step "2/7 Starting the AP from RAM"
read -rp "Connect serial and Ethernet, switch the AP OFF, then press Enter. " _
"$SERIALD" catch 1800 >/dev/null || die "could not arm catch mode"
echo ">>> HOLD RESET and switch the AP on. Keep it on. (waiting up to 30 minutes)"
IMG=$FW/recovery.itb "$LOAD" > "$HERE/last-load.log" 2>&1; rc=$?
[ $rc = 0 ] || { "$SERIALD" stop-catch >/dev/null 2>&1; tail -n 6 "$HERE/last-load.log" | cut -c1-150; die "RAM boot failed (code $rc). Codes: 1 prompt missed, 3 no Ethernet, 4 TFTP (firewall?), 7 image refused. Nothing was written. Switch the AP off and run this again."; }
echo "Recovery image is running, waiting for the network"; wait_ssh 90 || die "no SSH to $AP"

step "3/7 Checking that this is a 231c"
INFO=$(ap 'cat /proc/cmdline; cat /tmp/sysinfo/board_name; awk "\$2==\"/\"{print \"rootfs=\"\$3}" /proc/mounts; for i in 0 1 2 3 4 5 6 7 8 9 10 11 12 13; do cat /sys/class/mtd/mtd$i/size; done | awk "{s+=\$1}END{print \"flash=\"s}"; [ -d /sys/class/ubi/ubi0 ] && echo ubi=attached; true') || die "cannot read the AP"
grep -q 'prodcode=0x5321' <<<"$INFO" || die "U-Boot does not report product code 0x5321, so this is not a 231c"
grep -q '^flash=268435456$' <<<"$INFO" || die "flash is not 256 MiB"
grep -q '^rootfs=\(tmpfs\|rootfs\)$' <<<"$INFO" || die "the AP is not running from RAM"
grep -q '^ubi=attached' <<<"$INFO" && die "OpenWrt is already installed on this AP. Holding reset only changed its start-up setting; see flash/README.md"
echo OK

step "4/7 Backing up all flash (read twice and compared)"
MAC=$(ap 'dd if=/dev/mtd6 bs=1 skip=80 count=6 2>/dev/null' | od -An -tx1 | tr -d ' \n'); [ ${#MAC} = 12 ] && [ "$MAC" != ffffffffffff ] && [ "$MAC" != 000000000000 ] || die "no valid MAC address in sysinfo"
DIR=$BACKUPS/$(date +%Y-%m-%d)-${MAC:6}; echo "Folder: $DIR"
"$ROOT/serial/backup.sh" "$DIR" 0 1 2 3 4 5 6 7 8 9 10 11 12 13 || die "backup failed, nothing written"
(cd "$DIR" && sha256sum --quiet -c SHA256SUMS && [ "$(sort -u -k2 SHA256SUMS | wc -l)" = 14 ]) || die "backup is incomplete"
[ "$(ap 'cat /sys/class/mtd/mtd[0-9]*/ecc_failures | awk "{s+=\$1}END{print s+0}"')" = 0 ] || die "uncorrectable read errors on this flash, backup may be damaged"
python3 -I "$HERE/check_layout.py" "$DIR/mtd1.bin" || die "unknown flash layout"
python3 -I -c 'import sys; d=open(sys.argv[1],"rb").read(); sys.exit(any(len(set(d[o:o+0x800]))<8 for o in (0x1000,0x5000,0x9000)))' "$DIR/mtd7.bin" || die "radio calibration (ART) is empty"

step "5/7 Copying and checking the install files"
tar -C "$FW" -cf - kernel root SHA256SUMS | ap 'mkdir -p /tmp/install && tar -C /tmp/install -xf -' || die "copy failed"
ap 'cat > /tmp/install/install-on-ap.sh' < "$ROOT/serial/install-on-ap.sh" || die "copy failed"
ap 'sh /tmp/install/install-on-ap.sh check' || die "pre-install check failed, nothing written"
ENVOUT=$(ap 'fw_printenv go_sm 2>&1'); grep -q '^go_sm=nand read' <<<"$ENVOUT" && ! grep -qi 'bad crc' <<<"$ENVOUT" || die "U-Boot settings are not readable, nothing written"
[ "$MODE" = --backup ] && { printf '\nBackup and checks passed. Nothing was written. You can switch the AP off.\n'; exit 0; }

step "6/7 Installing"
echo "This erases SonicWall's main firmware on AP ...${MAC:6} and installs OpenWrt."
echo "Bootloader, calibration, MACs and safemode are not touched. Do not cut the power."
read -rp "Type FLASH to continue: " a; [ "$a" = FLASH ] || die "not confirmed, nothing written"
ap '(trap "" HUP; sh /tmp/install/install-on-ap.sh WRITE; echo "install exit $?") </dev/null >/tmp/install.log 2>&1 &' || die "could not start the install"
for ((i=0;i<90;i++)); do R=$(timeout 8 ssh "${SSHO[@]}" root@$AP 'cat /tmp/install.log' </dev/null); grep -q 'install exit' <<<"$R" && break; sleep 2; done
tr '\r' '\n' <<<"$R" > "$DIR/install.log"; grep -E 'verified|INSTALL OK|STOP' "$DIR/install.log"
grep -q 'install exit 0' <<<"$R" || die "install did not finish. LEAVE THE AP ON; details in $DIR/install.log"
WANT='nand read 0x84000000 0x1000000 0x800000 && bootm 0x84000000; run go_sm'
ap "fw_setenv bootcmd '$WANT' && sync" || die "could not set start-up; OpenWrt is installed but will not start by itself"
[ "$(ap 'fw_printenv -n bootcmd')" = "$WANT" ] || die "start-up setting reads back wrong"
echo "Start-up setting verified"

step "7/7 First start from flash"
echo ">>> Switch the AP off, wait 5 seconds, switch it on WITHOUT touching reset."
M=$(wc -c < "$LOG"); for ((i=0;i<1200;i++)); do [ "$(cat /sys/class/net/$NIC/carrier 2>/dev/null)" = 0 ] && break; sleep 0.5; done
for ((i=0;i<150;i++)); do
  timeout 8 ssh "${SSHO[@]}" root@$AP 'grep -q "^/dev/ubi0_1 /overlay" /proc/mounts' 2>/dev/null </dev/null && { up=1; break; }
  grep -qa 'SonicWave 231c login' <(tail -c +$((M+1)) "$LOG") && die "SonicWall safemode started instead. Was reset held?"; sleep 2; done
[ "${up:-}" = 1 ] || die "OpenWrt did not come up from flash within 5 minutes"
for ((i=0;i<20;i++)); do N=$(ap 'ls /sys/class/ieee80211 | wc -l'); [ "$N" = 3 ] && break; sleep 1; done
[ "$N" = 3 ] || die "installed and running, but only $N of 3 radios loaded"
printf '\n\033[32mDONE: OpenWrt runs from flash, 3 radios loaded.\033[0m\nSet a password now: http://%s (root, blank password)\nCopy %s to a second place.\n' $AP "$DIR"
