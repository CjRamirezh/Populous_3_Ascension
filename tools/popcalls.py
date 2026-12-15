#!/usr/bin/env python3
"""Find every `call rel32` / `jmp rel32` in a Populous PE that reaches a VA.

    popcalls.py 0x44f2f0 [--exe=D3DPopTB.exe] [--ctx=6]

Prints each call site with a few instructions of context so the arguments are
visible.  Complements popxref.py, which only finds ABSOLUTE 4-byte references.

It ALWAYS ends with a summary line naming the exe and the count. Until
2026-10-22 it defaulted to popTB.exe and printed nothing on zero hits, so a
D3DPopTB.exe address (the build every doc cites) came back as silence that read
as "no callers" — 0 sites for 0x44f2f0, which has 15. Now, when the chosen exe
has no site, the other build is searched too and its count reported.
"""
import sys, struct, pefile, capstone

DIR = __import__("os").path.dirname(__import__("os").path.dirname(__import__("os").path.abspath(__file__))) + "/oldgamefiles/extracted/"
EXE = DIR + "D3DPopTB.exe"
ctx = 8
args = []
for a in sys.argv[1:]:
    if a.startswith("--exe="):
        EXE = DIR + a.split("=", 1)[1]
    elif a.startswith("--ctx="):
        ctx = int(a.split("=", 1)[1], 0)
    else:
        args.append(a)

target = int(args[0], 0)
md = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_32)


def scan(exe, show):
    pe = pefile.PE(exe, fast_load=True)
    base = pe.OPTIONAL_HEADER.ImageBase
    n = 0
    for s in pe.sections:
        if not (s.Characteristics & 0x20000000):
            continue
        lo = base + s.VirtualAddress
        data = s.get_data()
        for op, mn in ((0xE8, "call"), (0xE9, "jmp")):
            i = 0
            while True:
                i = data.find(bytes([op]), i)
                if i == -1 or i + 5 > len(data):
                    break
                rel = struct.unpack_from("<i", data, i + 1)[0]
                if lo + i + 5 + rel == target:
                    n += 1
                    va = lo + i
                    if show:
                        print("==== %s from %08x" % (mn, va))
                        # disassemble backwards a bit for the arguments
                        for back in range(4, 40):
                            ins = list(md.disasm(data[i - back: i + 5], va - back))
                            if ins and ins[-1].address == va:
                                for k in ins[-ctx:]:
                                    print("   %08x  %-7s %s" % (k.address, k.mnemonic, k.op_str))
                                break
                i += 1
    return n


n = scan(EXE, True)
name = EXE.rsplit("/", 1)[1]
print("-- %d call/jmp rel32 site(s) reach %08x in %s (raw E8/E9 scan; a hit inside"
      " data or mid-instruction is possible)" % (n, target, name))
if n == 0:
    other = "popTB.exe" if name == "D3DPopTB.exe" else "D3DPopTB.exe"
    m = scan(DIR + other, False)
    print("-- %s has %d site(s) for the same address%s" % (
        other, m, " — did you mean --exe=%s?" % other if m else ""))
