#!/usr/bin/env python3
"""Find a D3DPopTB.exe routine's twin in popTB.exe and diff the two.

The game ships two builds of one engine: D3DPopTB.exe (Direct3D) and
popTB.exe (the software renderer, plain integer x86). They are meant to share
the simulation, but they are separate links with different layouts, so every
address differs. Most decodes in this project read the D3D build; retail
captures made under Wine run the software one (its 1.02 build, which differs
from the shipped popTB.exe only by a 5-byte DirectInput patch). Before a
capture of the software build can judge a decode of the D3D build, the routine
in question has to be shown to be the same code in both. This tool does that.

  1. MATCH. The D3D routine's first bytes become a pattern in which every
     relocated dword (an absolute address: the .reloc table says which) and
     every rel32 call/jmp displacement is a wildcard. The pattern is searched
     in popTB.exe's .text; a unique hit is the twin.
  2. DIFF. Both routines are disassembled along their control flow, in step.
     Each instruction pair must have the same mnemonic and the same operands
     once addresses are abstracted. Every abstracted address pair (D3D ->
     soft) is collected; a call target pair is a new routine pair, a data
     pair is a new data pair. The address map must be CONSISTENT: one D3D
     address may map to only one soft address.
  3. DATA. For every data pair, the bytes at both addresses are compared over
     a window (default 64 bytes) so a table that differs between the builds
     shows up even when the code is identical.

`--deep` follows every call pair recursively, so one entry point certifies a
whole call tree.

Usage:
  python3 tools/twin_match.py 0x4d4f40 [0x4e6d00 ...] [--deep] [--data N] [--twin EXE]
Exit status 0 when every routine matched and diffed clean.
"""
import argparse
import os
import re
import sys

import capstone
import pefile

HERE = os.path.dirname(os.path.abspath(__file__))
# POP_GAME_DIR (set by tools/convert_all.py --src) points at the extracted game.
GAME = os.environ.get('POP_GAME_DIR') or os.path.join(os.path.dirname(HERE), 'oldgamefiles', 'extracted')
D3D = os.path.join(GAME, 'D3DPopTB.exe')
SOFT = os.path.join(GAME, 'popTB.exe')


class Image:
    def __init__(self, path):
        self.blob = open(path, 'rb').read()
        self.pe = pefile.PE(data=self.blob)
        self.base = self.pe.OPTIONAL_HEADER.ImageBase
        self.mem = self.pe.get_memory_mapped_image()
        self.end = self.base + len(self.mem)
        self.relocs = set()
        for blk in getattr(self.pe, 'DIRECTORY_ENTRY_BASERELOC', []):
            for e in blk.entries:
                if e.type == 3:                       # HIGHLOW
                    self.relocs.add(self.base + e.rva)
        text = self.pe.sections[0]
        self.text_lo = self.base + text.VirtualAddress
        self.text_hi = self.text_lo + text.Misc_VirtualSize
        self.cs = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_32)
        self.cs.detail = True

    def bytes_at(self, va, n):
        o = va - self.base
        return self.mem[o:o + n]

    def ins(self, va):
        return next(self.cs.disasm(self.bytes_at(va, 16), va, 1), None)


def wildcard_pattern(img, va, n):
    """Regex over the first ~n bytes of the routine at `va`, with relocated
    dwords and rel32 displacements wildcarded."""
    out = []
    a = va
    while a < va + n:
        i = img.ins(a)
        if i is None:
            break
        raw = bytearray(i.bytes)
        mask = [False] * len(raw)
        for k in range(len(raw) - 3):
            if a + k in img.relocs:
                for j in range(4):
                    mask[k + j] = True
        if i.mnemonic in ('call', 'jmp') and raw[0] in (0xe8, 0xe9):
            for j in range(1, 5):
                mask[j] = True
        if len(raw) == 6 and raw[0] == 0x0f and 0x80 <= raw[1] <= 0x8f:
            pass                                       # jcc rel32: relative to
                                                       # itself, layout-free
        for b, m in zip(raw, mask):
            out.append(b'.' if m else re.escape(bytes([b])))
        a += i.size
        if i.mnemonic in ('ret', 'int3'):
            break
    return re.compile(b''.join(out), re.S)


def find_twin(d3d, soft, va, n=64):
    """Hits for the routine's pattern, lengthened (up to 1 KB) until it is
    unique."""
    lo = soft.text_lo - soft.base
    hi = soft.text_hi - soft.base
    while True:
        pat = wildcard_pattern(d3d, va, n)
        hits = [soft.base + m.start() for m in pat.finditer(soft.mem, lo, hi)]
        if len(hits) <= 1 or n >= 1024:
            return hits
        n *= 2


_CALL_TARGETS = {}


def call_targets(img):
    """Every rel32 call target inside .text (a cheap byte scan): the
    candidate routine starts for the fuzzy matcher."""
    key = id(img)
    if key not in _CALL_TARGETS:
        out = set()
        lo, hi = img.text_lo - img.base, img.text_hi - img.base
        mem = img.mem
        k = mem.find(b'\xe8', lo, hi)
        while k >= 0:
            t = img.base + k + 5 + int.from_bytes(mem[k + 1:k + 5], 'little',
                                                  signed=True)
            if img.text_lo <= t < img.text_hi:
                out.add(t)
            k = mem.find(b'\xe8', k + 1, hi)
        _CALL_TARGETS[key] = sorted(out)
    return _CALL_TARGETS[key]


def _shape(img, va, n=48):
    """Mnemonics of the first n instructions in address order."""
    out = []
    a = va
    for _ in range(n):
        i = img.ins(a)
        if i is None:
            break
        out.append(i.mnemonic)
        a += i.size
        if i.mnemonic in ('ret', 'int3'):
            break
    return out


def fuzzy_twin(d3d, soft, va, n=48):
    """Best soft routine start by mnemonic-sequence similarity, for a routine
    compiled differently (no byte pattern survives register allocation).
    Returns (address, score, runner-up score)."""
    import difflib
    want = _shape(d3d, va, n)
    best = []
    for t in call_targets(soft):
        got = _shape(soft, t, n)
        r = difflib.SequenceMatcher(None, want, got, autojunk=False).ratio()
        best.append((r, t))
    best.sort(reverse=True)
    return best[0][1], best[0][0], best[1][0]


def _norm(img, i):
    """Operand string with addresses (image range) replaced by A, plus the
    list of those addresses in order."""
    addrs = []

    def sub(m):
        v = int(m.group(0), 16)
        if img.base <= v < img.end:
            addrs.append(v)
            return 'A'
        return m.group(0)
    s = re.sub(r'0x[0-9a-f]+', sub, i.op_str)
    return i.mnemonic + ' ' + s, addrs


def diff_routine(d3d, soft, va_d, va_s, amap, calls, data, report):
    """Walk both routines along control flow in step. Returns the number of
    mismatching instruction pairs."""
    seen = set()
    work = [(va_d, va_s)]
    bad = 0
    count = 0
    while work:
        a, b = work.pop()
        while a not in seen:
            seen.add(a)
            i, j = d3d.ins(a), soft.ins(b)
            if i is None or j is None:
                report.append('  undecodable at %x / %x' % (a, b))
                bad += 1
                break
            count += 1
            ni, ai = _norm(d3d, i)
            nj, aj = _norm(soft, j)
            if ni != nj or len(ai) != len(aj) or i.size != j.size:
                report.append('  DIFF %08x %-40s | %08x %s'
                              % (a, i.mnemonic + ' ' + i.op_str, b,
                                 j.mnemonic + ' ' + j.op_str))
                bad += 1
                break
            for x, y in zip(ai, aj):
                # Branch targets inside the routine are positional, not data.
                if i.mnemonic.startswith('j') or i.mnemonic.startswith('loop'):
                    continue
                if x in amap and amap[x] != y:
                    report.append('  INCONSISTENT map %08x -> %08x and %08x '
                                  '(at %08x)' % (x, amap[x], y, a))
                    bad += 1
                amap.setdefault(x, y)
                if i.mnemonic == 'call':
                    calls.add((x, y))
                else:
                    data.add((x, y))
            m = i.mnemonic
            if m in ('ret', 'retn', 'hlt', 'int3'):
                break
            if m == 'jmp':
                if ai:
                    work.append((ai[0], aj[0]))
                elif '*4 +' in i.op_str:
                    tbl_d = int(i.op_str.split('+')[-1].strip(' ]'), 16)
                    tbl_s = int(j.op_str.split('+')[-1].strip(' ]'), 16)
                    for k in range(256):
                        td = int.from_bytes(d3d.bytes_at(tbl_d + 4 * k, 4), 'little')
                        ts = int.from_bytes(soft.bytes_at(tbl_s + 4 * k, 4), 'little')
                        if not (va_d - 0x10000 <= td < va_d + 0x10000):
                            break
                        work.append((td, ts))
                break
            if (m.startswith('j') or m.startswith('loop')) and ai:
                work.append((ai[0], aj[0]))
            a += i.size
            b += j.size
    return bad, count


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument('entries', nargs='+')
    ap.add_argument('--deep', action='store_true',
                    help='follow every call pair recursively')
    ap.add_argument('--data', type=int, default=64,
                    help='bytes compared at every data pair (0: skip)')
    ap.add_argument('--quiet', action='store_true')
    ap.add_argument('--twin', default=SOFT,
                    help='the build to diff against (default popTB.exe; e.g. '
                         'D3DPopTBUW.exe, the Undiscovered Worlds build)')
    args = ap.parse_args(argv)
    twin = args.twin if os.path.isabs(args.twin) else os.path.join(GAME, args.twin)
    d3d, soft = Image(D3D), Image(twin)
    amap = {}
    todo = []
    for e in args.entries:
        va = int(e, 16)
        hits = find_twin(d3d, soft, va)
        if len(hits) != 1:
            print('%08x: %d pattern hits in %s %s'
                  % (va, len(hits), os.path.basename(twin), [hex(h) for h in hits[:6]]))
            if not hits:
                return 1
        todo.append((va, hits[0]))
    done = set()
    data = set()
    total_bad = 0
    while todo:
        a, b = todo.pop(0)
        if a in done:
            continue
        done.add(a)
        calls = set()
        report = []
        bad, n = diff_routine(d3d, soft, a, b, amap, calls, data, report)
        total_bad += bad
        print('%08x <-> %08x  %4d instructions  %s'
              % (a, b, n, 'SAME' if not bad else '%d DIFF' % bad))
        for r in report:
            print(r)
        if args.deep:
            for x, y in sorted(calls):
                if d3d.text_lo <= x < d3d.text_hi and x not in done:
                    todo.append((x, y))
    if args.data:
        nd = 0
        for x, y in sorted(data):
            bx = bytearray(d3d.bytes_at(x, args.data))
            by = bytearray(soft.bytes_at(y, args.data))
            # A relocated dword is a pointer: its value is layout, not data.
            for k in range(len(bx)):
                if x + k in d3d.relocs and y + k in soft.relocs:
                    bx[k:k + 4] = by[k:k + 4] = b'PPPP'
            if bx != by:
                nd += 1
                first = next(k for k in range(len(bx)) if bx[k] != by[k])
                if not args.quiet:
                    print('  data %08x <-> %08x differ from +%d: %s | %s'
                          % (x, y, first, bx[first:first + 8].hex(),
                             by[first:first + 8].hex()))
        print('%d routine(s), %d data pairs, %d differing in the first %d '
              'bytes' % (len(done), len(data), nd, args.data))
    return 0 if total_bad == 0 else 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
