#!/usr/bin/env python3
"""Disassemble a VA range out of one of the Populous PE binaries.

    dis.py <va> [<count>] [--exe popTB.exe]
"""
import sys, pefile, capstone

EXE = __import__("os").path.dirname(__import__("os").path.dirname(__import__("os").path.abspath(__file__))) + "/oldgamefiles/extracted/popTB.exe"

args = [a for a in sys.argv[1:] if not a.startswith("--")]
for a in sys.argv[1:]:
    if a.startswith("--exe="):
        EXE = __import__("os").path.dirname(__import__("os").path.dirname(__import__("os").path.abspath(__file__))) + "/oldgamefiles/extracted/" + a.split("=", 1)[1]

va = int(args[0], 0)
count = int(args[1], 0) if len(args) > 1 else 60

pe = pefile.PE(EXE, fast_load=True)
base = pe.OPTIONAL_HEADER.ImageBase
data = None
for s in pe.sections:
    lo = base + s.VirtualAddress
    hi = lo + max(s.Misc_VirtualSize, s.SizeOfRawData)
    if lo <= va < hi:
        off = va - lo
        data = s.get_data()[off:off + count * 8]
        break
if data is None:
    sys.exit("VA 0x%x not in any section" % va)

md = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_32)
md.detail = False
for i, ins in enumerate(md.disasm(data, va)):
    if i >= count:
        break
    print("%08x  %-24s %s %s" % (ins.address, ins.bytes.hex(), ins.mnemonic, ins.op_str))
