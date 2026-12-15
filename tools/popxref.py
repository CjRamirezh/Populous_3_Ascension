#!/usr/bin/env python3
"""Find every 4-byte little-endian occurrence of a VA in a Populous PE.

That catches BOTH a `push imm32` / `mov reg, imm32` in code and an entry in a
data jump table — which is the case an xref-by-instruction search misses, and
the case that hid the level theme for three sessions.
"""
import sys, pefile

EXE = __import__("os").path.dirname(__import__("os").path.dirname(__import__("os").path.abspath(__file__))) + "/oldgamefiles/extracted/popTB.exe"
args = []
for a in sys.argv[1:]:
    if a.startswith("--exe="):
        EXE = __import__("os").path.dirname(__import__("os").path.dirname(__import__("os").path.abspath(__file__))) + "/oldgamefiles/extracted/" + a.split("=", 1)[1]
    else:
        args.append(a)

target = int(args[0], 0)
needle = target.to_bytes(4, "little")

pe = pefile.PE(EXE, fast_load=True)
base = pe.OPTIONAL_HEADER.ImageBase
for s in pe.sections:
    lo = base + s.VirtualAddress
    data = s.get_data()
    i = data.find(needle)
    while i != -1:
        print("%08x  in %s" % (lo + i, s.Name.rstrip(b"\0").decode()))
        i = data.find(needle, i + 1)
