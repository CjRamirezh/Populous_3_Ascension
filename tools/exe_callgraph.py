#!/usr/bin/env python3
"""The static call graph of D3DPopTB.exe built with capstone, for machines
that have no Ghidra listing (oldgamefiles/d3d_listing.txt).

exe_game.callgraph() wants three things: {fn: callees}, the set of functions
that store the game RNG [0x89d178], and {instruction address: owning fn}.
Ghidra's listing gives them directly. This rebuilds them by recursive descent:

* function entries are every direct `call rel32` target found by a linear
  sweep of .text, plus the PE entry point;
* each function is walked from its entry, following conditional and
  unconditional jumps that land inside .text and are not themselves function
  entries, and switch tables of the shape `jmp [reg*4 + TABLE]` (entries read
  while they point into .text, bounded by a preceding `cmp reg, N` when there
  is one);
* an instruction reached from two functions belongs to the first one walked
  (entries are walked in address order).

It is an approximation of Ghidra's analysis (indirect calls through
registers or data are not followed by either), used by exe_game only as a
safety check before stubbing a routine and to name a routine in a report.

    python3 tools/exe_callgraph.py      # writes oldgamefiles/d3d_callgraph.pkl
"""
import os
import pickle
import re
import sys

import pefile
from capstone import Cs, CS_ARCH_X86, CS_MODE_32

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
EXE = os.path.join(ROOT, 'oldgamefiles', 'extracted', 'D3DPopTB.exe')
RNG_STORE = re.compile(r'^(mov|xchg)\s+(dword ptr )?\[0x89d178\]')


def build(exe=EXE):
    pe = pefile.PE(exe)
    base = pe.OPTIONAL_HEADER.ImageBase
    text = next(s for s in pe.sections if s.Name.rstrip(b'\0') == b'.text')
    t0 = base + text.VirtualAddress
    data = text.get_data()
    t1 = t0 + len(data)
    img = pe.get_memory_mapped_image()

    def dword(a):
        o = a - base
        if o < 0 or o + 4 > len(img):
            return None
        return int.from_bytes(img[o:o + 4], 'little')

    md = Cs(CS_ARCH_X86, CS_MODE_32)
    md.skipdata = True
    entries = {base + pe.OPTIONAL_HEADER.AddressOfEntryPoint}
    for ins in md.disasm(data, t0):
        if ins.mnemonic == 'call' and ins.op_str.startswith('0x'):
            a = int(ins.op_str, 16)
            if t0 <= a < t1:
                entries.add(a)

    md2 = Cs(CS_ARCH_X86, CS_MODE_32)
    calls, writers, fnof = {}, set(), {}

    def one(a):
        o = a - t0
        for ins in md2.disasm(data[o:o + 16], a, 1):
            return ins
        return None

    for f in sorted(entries):
        calls.setdefault(f, set())
        work = [f]
        while work:
            a = work.pop()
            last_cmp = None
            while t0 <= a < t1 and a not in fnof:
                if a != f and a in entries:
                    break
                ins = one(a)
                if ins is None:
                    break
                fnof[a] = f
                m, op = ins.mnemonic, ins.op_str
                if RNG_STORE.match('%s %s' % (m, op)):
                    writers.add(f)
                if m == 'cmp':
                    mm = re.match(r'(\w+), (0x[0-9a-f]+|\d+)$', op)
                    last_cmp = int(mm.group(2), 0) if mm else last_cmp
                if m == 'call' and op.startswith('0x'):
                    calls[f].add(int(op, 16))
                elif m == 'jmp' or m.startswith('j'):
                    if op.startswith('0x'):
                        tgt = int(op, 16)
                        if m == 'jmp' and tgt in entries and tgt != f:
                            calls[f].add(tgt)  # tail call
                        elif t0 <= tgt < t1:
                            work.append(tgt)
                    else:
                        mm = re.search(r'\[\w+\*4 \+ (0x[0-9a-f]+)\]', op)
                        if mm:
                            tbl = int(mm.group(1), 16)
                            n = (last_cmp + 1) if last_cmp is not None else 512
                            for k in range(min(n, 1024)):
                                e = dword(tbl + 4 * k)
                                if e is None or not (t0 <= e < t1):
                                    break
                                work.append(e)
                    if m == 'jmp':
                        break
                elif m in ('ret', 'retf', 'int3', 'hlt'):
                    break
                a += ins.size
    return calls, writers, fnof


def main():
    out = os.path.join(ROOT, 'oldgamefiles', 'd3d_callgraph.pkl')
    cg = build()
    pickle.dump(cg, open(out, 'wb'))
    print('functions %d, RNG writers %d, instructions %d -> %s'
          % (len(cg[0]), len(cg[1]), len(cg[2]), out))
    print('writers:', ' '.join('0x%x' % w for w in sorted(cg[1])))


if __name__ == '__main__':
    sys.exit(main())
