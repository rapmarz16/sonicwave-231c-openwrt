"""Run the daemon against a pty that pretends to be the AP."""
import json, os, pty, select, socket, subprocess, sys, tempfile, time, tty
H = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, H)
from seriald import check
for c in ["nand erase 0 100", "nand write 1 2 3", "nand erase.chip", "saveenv", "save", "sf write 1", "fuseipq 1",
          "run go_fw", "mw 0 0", "setenv a 1; saveenv", "printenv;nand scrub", "nand", "ubi part x", "boot", "nan info", "md 0\rsaveenv"]:
    assert check(c, "uboot"), c
for c in ["printenv", "setenv serverip 192.168.1.10", "tftpboot 0x84000000 a.itb", "bootm 0x84000000", "nand info", "nand read 0x84000000 0 0x100", ""]:
    assert check(c, "uboot") is None, c
for c in ["mtd erase x", "mtd -r write a b", "nandwrite /dev/mtd1 a", "dd if=a of=/dev/mtd1", "cat a > /dev/mtdblock3", "fw_setenv a b", "sysupgrade x", "flash_erase /dev/mtd1 0 0"]:
    assert check(c, "linux"), c
for c in ["cat /proc/mtd", "dmesg", "nanddump -f - /dev/mtd7 | sha256sum", "ip a"]:
    assert check(c, "linux") is None, c
assert check("dmesg", "unknown")
d = tempfile.mkdtemp(); m, s = pty.openpty(); tty.setraw(s)
A = ["--sock", d + "/s", "--log", d + "/l", "--port", os.ttyname(s)]
D = subprocess.Popen([sys.executable, H + "/seriald.py", "daemon"] + A)
def ctl(*a): return json.loads(subprocess.run([sys.executable, H + "/seriald.py", *a] + A, capture_output=True, text=True).stdout)
def rd(t):
    out, e = b"", time.time() + t
    while time.time() < e:
        if select.select([m], [], [], .05)[0]: out += os.read(m, 999)
    return out
time.sleep(1)
try:
    assert ctl("status")["port_open"]
    assert subprocess.run([sys.executable, H + "/seriald.py", "daemon"] + A, capture_output=True).returncode, "second daemon must fail"
    assert rd(.3) == b""
    ctl("catch"); n = rd(1.2); assert set(n) == {13} and 35 <= len(n) <= 65, n
    os.write(m, b"U-Boot\r\nHit any key: 3\r\n(IPQ4"); time.sleep(.2); os.write(m, b"0xx) # ")
    time.sleep(.3); rd(.3); assert rd(.8) == b"", "Enter must stop"
    st = ctl("status"); assert st["state"] == "uboot" and st["catch_result"] == "U-Boot prompt reached", st
    assert not ctl("send", "saveenv")["ok"]; assert rd(.4) == b""
    assert ctl("send", "printenv")["ok"]; assert rd(.5) == b"printenv\r"
    os.write(m, b"\r\nStarting kernel ...\r\n"); time.sleep(.2); assert ctl("status")["state"] == "booting"
    os.write(m, b"root@OpenWrt:/# "); time.sleep(.2); assert ctl("status")["state"] == "linux"
    ctl("catch"); os.write(m, b"\r\nStarting kernel ...\r\n"); time.sleep(.3)
    assert "MISSED" in ctl("status")["catch_result"]
    ctl("quit"); assert D.wait(5) == 0
finally:
    D.kill()
print(open(d + "/l").read()); print("ALL TESTS PASSED")
