#!/usr/bin/env python3
"""Every ALIGNED instruction that names an address range — for popTB.exe,
which has no Ghidra listing for tools/popwrites.py to read.

    poprefs.py 0x5c4ff8 0x5c6ff8 [--slack=0x2000] [--exe=popTB.exe] [--rep]

Prints each instruction whose memory operand displacement lies in [lo, hi)
(`MEM`: a direct load/store, any width, any base/index) or whose immediate lies
in [lo - slack, hi) (`IMM`: a base address handed to a pointer store, a memset
or a call — the `push 0x89b741` trap in CLAUDE.md). `--rep` also lists every
`rep stos/movs`, so a bulk fill whose EDI was computed shows up for reading.

ALIGNED: the instructions are found by recursive descent (capstone) from every
`call rel32` target in .text, every 4-byte word in another section that points
into .text (function-pointer tables, vtables), and the entry point —
conditional and direct jumps both ways, `jmp [reg*4 + table]` through its
table — so every row is one the CPU can execute from those roots, never a
linear-sweep mis-decode. What it cannot see, like popwrites.py: a store through
a pointer held in data, and code reachable only through a computed pointer that
no table holds. Say which search you ran before writing "no writer".
(2026-10-22: written for the plsnoise buffer, globe-renderer.md §7.)
"""
import struct
import sys

import capstone
import pefile
from capstone.x86 import X86_OP_IMM, X86_OP_MEM

GAME = __import__("os").path.dirname(__import__("os").path.dirname(__import__("os").path.abspath(__file__))) + "/oldgamefiles/extracted/"


def main(argv):
    exe, slack, rep, args = 'popTB.exe', 0x10000, False, []
    for a in argv[1:]:
        if a.startswith('--exe='):
            exe = a.split('=', 1)[1]
        elif a.startswith('--slack='):
            slack = int(a.split('=', 1)[1], 0)
        elif a == '--rep':
            rep = True
        else:
            args.append(a)
    if len(args) != 2:
        raise SystemExit(__doc__)
    lo, hi = int(args[0], 0), int(args[1], 0)
    pe = pefile.PE(GAME + exe, fast_load=True)
    base = pe.OPTIONAL_HEADER.ImageBase
    img = pe.get_memory_mapped_image()
    text = [s for s in pe.sections if s.Name.startswith(b'.text')][0]
    t_lo = base + text.VirtualAddress
    t_hi = t_lo + text.Misc_VirtualSize

    def rd(va, n):
        return img[va - base:va - base + n]

    roots = {base + pe.OPTIONAL_HEADER.AddressOfEntryPoint}
    raw = rd(t_lo, t_hi - t_lo)
    for i in range(len(raw) - 5):
        if raw[i] == 0xe8:
            t = t_lo + i + 5 + struct.unpack_from('<i', raw, i + 1)[0]
            if t_lo <= t < t_hi:
                roots.add(t)
    for s in pe.sections:
        if s.Name.startswith(b'.text'):
            continue
        d = s.get_data()
        for i in range(len(d) - 3):
            v = struct.unpack_from('<I', d, i)[0]
            if t_lo <= v < t_hi:
                roots.add(v)

    md = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_32)
    md.detail = True
    seen = set()
    hits = []
    work = sorted(roots)
    while work:
        a = work.pop()
        while a not in seen and t_lo <= a < t_hi:
            ins = next(md.disasm(rd(a, 16), a, 1), None)
            if ins is None:
                break
            seen.add(a)
            hit = None
            for o in ins.operands:
                if o.type == X86_OP_MEM and lo <= (o.mem.disp & 0xffffffff) < hi:
                    hit = 'MEM'
                elif o.type == X86_OP_IMM and lo - slack <= (o.imm & 0xffffffff) < hi:
                    hit = hit or 'IMM'
            m = ins.mnemonic
            if rep and m.startswith('rep') and ('stos' in m or 'movs' in m):
                hit = hit or 'REP'
            if hit:
                hits.append((a, hit, m, ins.op_str))
            if m in ('ret', 'retf', 'iret', 'hlt', 'int3'):
                break
            if m == 'jmp':
                op = ins.op_str
                if op.startswith('0x'):
                    work.append(int(op, 16))
                elif '*4 + 0x' in op:
                    tb = int(op.split('+ 0x')[-1].rstrip(']'), 16)
                    for k in range(256):
                        t = struct.unpack('<I', rd(tb + 4 * k, 4))[0]
                        if not (t_lo <= t < t_hi):
                            break
                        work.append(t)
                break
            if (m.startswith('j') or m.startswith('loop')) and ins.op_str.startswith('0x'):
                work.append(int(ins.op_str, 16))
            a += ins.size
    for a, hit, m, op in sorted(hits):
        print('%08x  %-4s %s %s' % (a, hit, m, op))
    print('-- %d aligned instructions decoded from %d roots; %d rows'
          % (len(seen), len(roots), len(hits)))


if __name__ == '__main__':
    main(sys.argv)
