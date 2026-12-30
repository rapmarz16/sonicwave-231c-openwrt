# OpenWrt for the SonicWall SonicWave 231c

Unofficial OpenWrt port, prebuilt firmware and a guided flash tool for the SonicWave **231c** access point.
Not affiliated with or supported by SonicWall or the OpenWrt project.

**You can brick your AP. Use this at your own risk.** SonicWall's main firmware is erased by the install;
its bootloader, calibration data and safemode image are not touched.

## Status
- OpenWrt 25.12.7 with LuCI runs from flash on one real 231c: Ethernet, all three radios and USB work.
- The flash tool has only been tested as a whole against a simulated AP.
- The current image adds readable radio names. It was built and inspected, but not yet booted on real hardware.
- Wi-Fi throughput has not been measured. Bluetooth is not supported.

Only for the 231c. The tool stops if the product code, flash size or partition table differs.

## What you need
- The case opened, and a **3.3 V** USB serial adapter on header J6 (115200 8N1)
- An 802.3at PoE injector and a wired Ethernet port on a Linux computer
- `python3`, `dnsmasq`, `curl` with TFTP support, `ssh`, `sudo`

J6: pin 1 **leave unconnected**, pin 2 AP TX (adapter RX), pin 3 AP RX (adapter TX), pin 4 GND.
Keep a fan on the board while its metal shield is off.

## Setup
    python3 -m venv serial/.venv && serial/.venv/bin/pip install pyserial
    sudo install -d -o "$USER" /srv/tftp

- The script expects `/dev/ttyUSB0` and Arch's serial group, `uucp`. On Debian or Ubuntu, change `uucp` to
  `dialout` in `flash/flash-ap.sh`. You must be a member of that group.
- Give the wired port the fixed address 192.168.1.10/24 in your network manager. If it is not `eno1`,
  run the tool with `NIC=<name>`.
- Allow incoming TFTP (UDP 69) on that port in your firewall.

## Flash
    flash/flash-ap.sh --backup   # back up and check only, never writes to flash
    flash/flash-ap.sh            # back up, check, then install after you type FLASH

1. Connect serial, and Ethernet to the injector's data-in port, with the AP off. Run the tool and press Enter.
2. **Hold reset** and switch the AP on. Leave it on.
3. After the backup and checks, type `FLASH`.
4. When asked, switch off, wait 5 seconds, and switch on **without** reset.
5. Set a root password at http://192.168.1.1. There is none at first, and Wi-Fi is off.

Holding reset makes U-Boot reset its own settings and erase SonicWall's config partition before the backup is
taken. That cannot be avoided on this board, even with `--backup`.

**Keep `backup/` and `logs/` private.** They contain your unit's serial number, MAC addresses and codes.
Git ignores both.

## Radio names
| Name | Radio |
|---|---|
| `wifi_2g` | Main 2.4 GHz (IPQ4029) |
| `wifi_5g` | Main 5 GHz (IPQ4029) |
| `extra_radio` | Small extra radio (QCA9887) |

Set the country code for where you are before turning Wi-Fi on.

## If something goes wrong
- **Stops before "Installing":** the tool wrote nothing. Switch off and run it again.
- **Install failed partway:** leave the AP on and read `install.log` in the backup folder.
- **Safemode starts instead of OpenWrt** (reset was held on an installed AP): start the recovery image from RAM
  and set the start-up command again. With the serial program and TFTP server still running from the tool:

      cp flash/firmware/recovery.itb /srv/tftp/sonicwave.itb
      serial/seriald.py catch 1800      # then hold reset and power on
      IMG=../flash/firmware/recovery.itb serial/load_image.sh
      ssh root@192.168.1.1 "fw_setenv bootcmd 'nand read 0x84000000 0x1000000 0x800000 && bootm 0x84000000; run go_sm'"

## Upgrade an AP that already runs this port
Use `sonicwave-231c-sysupgrade.bin` from the Releases page in LuCI, under System > Backup / Flash Firmware.
Official OpenWrt images do not support this board.

## Automatic builds
Every Monday, GitHub Actions checks for a newer OpenWrt 25.12.x release. If there is one, it builds it with the port's
patch and saves a draft release for testing. Releases are only published by hand.

## Build it yourself
The firmware is OpenWrt [v25.12.7](https://github.com/openwrt/openwrt/tree/v25.12.7) plus the patch in `openwrt/`:

    git clone --branch v25.12.7 https://github.com/openwrt/openwrt.git src && cd src
    git apply ../openwrt/sonicwave-231c.patch
    cp ../openwrt/feeds.conf feeds.conf
    ./scripts/feeds update -a && ./scripts/feeds install -a
    cp ../openwrt/config.buildinfo .config && make defconfig && make -j"$(nproc)"

`recovery.itb` is an earlier initramfs build of the same port, without LuCI or the radio names.

## Credits and license
The port started from an anonymous draft at https://pastebin.com/6EhTF4bu.
OpenWrt and the files here are under GPL-2.0 (see `LICENSE`), except where a file says otherwise. The firmware also
contains packages under their own licenses, including Qualcomm Atheros Wi-Fi firmware.
