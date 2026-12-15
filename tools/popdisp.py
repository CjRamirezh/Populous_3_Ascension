#!/usr/bin/env python3
"""Find every instruction whose 32-bit DISPLACEMENT is a given value.

    popdisp.py 0xc26 [--exe=D3DPopTB.exe]

THE THIRD KIND OF "NO XREFS". `popxref.py` finds absolute 4-byte references
(the class a `mov [0x89ddee], al` carries) and `popcalls.py` finds `call`/`jmp
rel32` sites. Neither can see a struct-field access like

    inc byte [ecx + ebp + 0xc26]        ; player_record[+0xc26 + spell]++

because the only constant in it is a field OFFSET, not an address, so a byte
search for the array's address returns nothing and a search for callers is
irrelevant. That is how the writer of the AI's spell-cast counter hid behind a
read with exactly one absolute reference (2026-08-17).

AND A LINEAR SWEEP IS NOT A SUBSTITUTE. Disassembling `.text` straight through
and grepping the operand text reported ZERO occurrences of `0xc26` in both
binaries, and zero for `0x596` whose instruction had just been disassembled by
hand: a linear sweep desynchronises on embedded data and silently skips whole
runs. So this byte-searches for the little-endian displacement — the way
`popcalls.py` byte-searches for call opcodes — and then re-disassembles from
several backward offsets, keeping any decoding whose operand really contains
the value.

Output is CANDIDATES, not certainties: a 4-byte pattern occurs in data too, and
an instruction boundary guessed one byte early prints plausible nonsense (the
tell is a neighbouring line at address-1 with a wild displacement). Read the
pairs, and confirm a hit with `popdis.py` at the reported address.
"""
import sys
import struct
import pefile
import capstone

EXE = __import__("os").path.dirname(__import__("os").path.dirname(__import__("os").path.abspath(__file__))) + "/oldgamefiles/extracted/D3DPopTB.exe"
args = []
for a in sys.argv[1:]:
    if a.startswith("--exe="):
        EXE = __import__("os").path.dirname(__import__("os").path.dirname(__import__("os").path.abspath(__file__))) + "/oldgamefiles/extracted/" + a.split("=", 1)[1]
    else:
        args.append(a)
if not args:
    sys.exit(__doc__)

value = int(args[0], 0)
needle = struct.pack("<i", value)
pe = pefile.PE(EXE, fast_load=True)
base = pe.OPTIONAL_HEADER.ImageBase
md = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_32)

hits = 0
for s in pe.sections:
    if not (s.Characteristics & 0x20000000):        # executable sections only
        continue
    lo = base + s.VirtualAddress
    data = s.get_data()
    i = 0
    while True:
        i = data.find(needle, i)
        if i == -1:
            break
        seen = set()
        # The displacement can sit 1..11 bytes into the instruction (prefixes,
        # opcode, ModRM, SIB), so try every start that could cover it.
        for back in range(1, 12):
            st = i - back
            if st < 0:
                continue
            for ins in md.disasm(data[st:st + 20], lo + st):
                if ins.address <= lo + i < ins.address + ins.size:
                    key = (ins.address, ins.size)
                    if key not in seen and hex(value) in ins.op_str:
                        seen.add(key)
                        print("%08x  %-7s %s"
                              % (ins.address, ins.mnemonic, ins.op_str))
                        hits += 1
                    break
                if ins.address > lo + i:
                    break
        i += 1
print("candidate instructions containing 0x%x: %d" % (value, hits))
