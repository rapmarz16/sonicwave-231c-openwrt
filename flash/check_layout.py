#!/usr/bin/env python3
"""Compare the partition table stored in an mtd1 (MIBIB) dump with the 231c's. Reads only."""
import struct, sys
WANT = [("0:SBL1",0x0,0x80000),("0:MIBIB",0x80000,0x80000),("0:QSEE",0x100000,0x80000),("0:CDT",0x180000,0x80000),
 ("0:APPSBL",0x200000,0x200000),("0:APPSBLENV",0x400000,0x80000),("0:sysinfo",0x480000,0x40000),("0:ART",0x4c0000,0x40000),
 ("0:log",0x500000,0x100000),("0:safemode",0x600000,0xa00000),("0:firmware",0x1000000,0x4000000),
 ("0:config",0x5000000,0x1400000),("0:data",0x6400000,0x9c00000)]
d = open(sys.argv[1], "rb").read(); i = d.find(bytes.fromhex("aa73ee55dbbd5ee3"))
if i < 0: sys.exit("no partition table found")
n = struct.unpack_from("<I", d, i + 12)[0]; got = []
for k in range(min(n, 32)):
    name, off, size = struct.unpack_from("<16sII", d, i + 16 + 28 * k)
    got.append((name.split(b"\0")[0].decode("ascii", "replace"), off * 0x20000, size * 0x20000))
# the last partition may be stored as "rest of the flash"
if got and got[-1][2] > 0x10000000: got[-1] = (got[-1][0], got[-1][1], 0x10000000 - got[-1][1])
if got != WANT:
    print("found:", *[f"{a} {b:#x} {c:#x}" for a, b, c in got], sep="\n  "); sys.exit("partition table differs from the 231c")
print("partition table matches the 231c")
