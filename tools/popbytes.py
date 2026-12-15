#!/usr/bin/env python3
"""Dump bytes at a VA from a Populous PE, optionally as records of a stride."""
import sys, pefile

EXE = __import__("os").path.dirname(__import__("os").path.dirname(__import__("os").path.abspath(__file__))) + "/oldgamefiles/extracted/popTB.exe"
args = []
stride = 0
for a in sys.argv[1:]:
    if a.startswith("--exe="):
        EXE = __import__("os").path.dirname(__import__("os").path.dirname(__import__("os").path.abspath(__file__))) + "/oldgamefiles/extracted/" + a.split("=", 1)[1]
    elif a.startswith("--stride="):
        stride = int(a.split("=", 1)[1], 0)
    else:
        args.append(a)

va = int(args[0], 0)
n = int(args[1], 0) if len(args) > 1 else 64

pe = pefile.PE(EXE, fast_load=True)
base = pe.OPTIONAL_HEADER.ImageBase
data = None
for s in pe.sections:
    lo = base + s.VirtualAddress
    hi = lo + max(s.Misc_VirtualSize, s.SizeOfRawData)
    if lo <= va < hi:
        data = s.get_data()[va - lo: va - lo + n]
        break
if data is None:
    sys.exit("VA 0x%x not mapped" % va)

if stride:
    for r in range(0, len(data), stride):
        rec = data[r:r + stride]
        ptrs = []
        for o in range(0, len(rec) - 3):
            v = int.from_bytes(rec[o:o + 4], "little")
            if 0x00401000 <= v < 0x00570000:          # looks like a code VA
                ptrs.append("+%02x=%08x" % (o, v))
        print("[%2d] %08x %s" % (r // stride, va + r, rec.hex()))
        if ptrs:
            print("      code ptrs: " + " ".join(ptrs))
else:
    for r in range(0, len(data), 16):
        print("%08x  %s" % (va + r, data[r:r + 16].hex(" ")))
