#!/usr/bin/env python3
"""Rank D3DPopTB.exe / D3DPopTBUW.exe routine pairs by how much their
COMPUTATION differs, ignoring what recompilation alone changes.

tools/uw_match.py pairs ~9,800 chunks and finds ~1,900 whose masked bytes
differ, but most of that is the compiler: the UW build was recompiled, so
register allocation, callee-saved pushes, stack-slot offsets and the operand
order of `cmp` moved in about a fifth of all routines. This tool normalises
those away and diffs what is left:

  * registers -> R (all widths); [esp + n] -> S; image addresses -> A, with
    call targets mapped through the routine pairing (a call to a DIFFERENT
    routine stays visible);
  * push/pop of a register, `add/sub esp, n`, alignment no-ops and int3 are
    dropped;
  * `cmp X, Y ; jcc` is put in a canonical operand order (the jcc mirrored
    when the operands swap); `test r, r` and `or r, r` are one token;
  * jump tables embedded in .text (runs of relocated dwords) are skipped
    rather than disassembled as code.

Each routine pair (enclosing call target to the next) gets a ratio and the
list of normalised edits. Usage:
  python3 tools/uw_semantic.py [--json OUT] [--min 0.0] [--show N]
"""
import argparse
import bisect
import collections
import difflib
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import uw_match as um   # noqa: E402

REG = re.compile(r'\b(e?[abcd]x|[abcd][lh]|e?[sd]i|e?bp|[sd]il|bpl)\b')
MIRROR = {'jl': 'jg', 'jg': 'jl', 'jle': 'jge', 'jge': 'jle', 'jb': 'ja',
          'ja': 'jb', 'jbe': 'jae', 'jae': 'jbe'}
DROP = {'nop', 'int3'}


def body(img, entry, limit=20000):
    """Instructions reachable from `entry` without following calls (jumps
    both ways, `jmp [r*4 + table]` through its relocated table), in address
    order. The same walk as x86_oracle.Oracle.body, over the file image."""
    seen = {}
    work = [entry]
    cs = img.cs
    while work and len(seen) < limit:
        a = work.pop()
        while a not in seen and img.text_lo <= a < img.text_hi:
            i = next(cs.disasm(bytes(img.bytes_at(a, 16)), a, 1), None)
            if i is None:
                break
            seen[a] = i
            m = i.mnemonic
            if m in ('ret', 'retn', 'hlt', 'int3'):
                break
            if m == 'jmp' or m.startswith('j') or m.startswith('loop'):
                try:
                    work.append(int(i.op_str, 16))
                except ValueError:
                    if '*4 +' in i.op_str:
                        t = int(i.op_str.split('+')[-1].strip(' ]'), 16)
                        k = 0
                        while t + 4 * k in img.relocs and k < 512:
                            work.append(int.from_bytes(img.bytes_at(t + 4 * k, 4), 'little'))
                            k += 1
                if m == 'jmp':
                    break
            a += i.size
    return [seen[k] for k in sorted(seen)]


def tokens(code, start, end, callmap):
    img = code.img
    out = []
    for i in body(img, start):
        m, op = i.mnemonic, i.op_str
        if m in DROP:
            continue
        if m in ('push', 'pop') and REG.fullmatch(op):
            continue
        if m in ('add', 'sub') and op.startswith('esp,'):
            continue
        if m in ('mov', 'lea') and re.fullmatch(r'(\w+), (\1|\[\1\])', op):
            continue
        if m == 'call' or m == 'jmp' and i.bytes[0] == 0xe9:
            try:
                t = int(op, 16)
                op = 'F%x' % callmap.get(t, t) if m == 'call' else 'L'
            except ValueError:
                imp = IMPORTS[1 if callmap else 0]
                op = re.sub(r'dword ptr \[(0x[0-9a-f]+)\]', lambda g: imp.get(
                    int(g.group(1), 16), g.group(0)), op)
                op = REG.sub('R', op)
            out.append(m + ' ' + op)
            continue
        if m.startswith('j') or m.startswith('loop'):
            out.append(m + ' L')
            continue
        imp = IMPORTS[1 if callmap else 0]
        op = re.sub(r'dword ptr \[(0x[0-9a-f]+)\]', lambda g: imp.get(
            int(g.group(1), 16), g.group(0)), op)
        op = re.sub(r'\[esp( \+ 0x[0-9a-f]+| \+ \d+)?\]', 'S', op)
        op = re.sub(r'0x[0-9a-f]+', lambda g: 'A' if img.base <= int(g.group(0), 16)
                    < img.end else g.group(0), op)
        op = REG.sub('R', op)
        if m in ('test', 'or', 'and') and op == 'R, R':
            m = 'test'
        out.append(m + ' ' + op)
    # canonical cmp order
    for k in range(len(out) - 1):
        if out[k].startswith('cmp ') and out[k + 1].split()[0] in MIRROR:
            x, y = out[k][4:].split(', ', 1)
            if y < x:
                out[k] = 'cmp %s, %s' % (y, x)
                out[k + 1] = MIRROR[out[k + 1].split()[0]] + ' L'
    return out


IMPORTS = ({}, {})


def imports(img):
    out = {}
    img.pe.parse_data_directories()
    for e in getattr(img.pe, 'DIRECTORY_ENTRY_IMPORT', []):
        for f in e.imports:
            out[f.address] = '%s!%s' % (e.dll.decode().lower(),
                                        (f.name or b'#%d' % f.ordinal).decode())
    return out


def tm_call_targets(img, lo, hi):
    out = set()
    mem = img.mem
    k = mem.find(b'\xe8', img.text_lo - img.base, img.text_hi - img.base)
    while k >= 0:
        t = img.base + k + 5 + int.from_bytes(mem[k + 1:k + 5], 'little', signed=True)
        if lo <= t < hi:
            out.add(t)
        k = mem.find(b'\xe8', k + 1, img.text_hi - img.base)
    return out


def routines(code):
    rs = code.routines
    return {r: (rs[k + 1] if k + 1 < len(rs) else code.img.text_hi)
            for k, r in enumerate(rs)}


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument('--json')
    ap.add_argument('--show', type=int, default=40)
    ap.add_argument('--max-span', type=int, default=0x6000)
    args = ap.parse_args(argv)
    a, b = um.Code(um.BASE), um.Code(um.UW)
    pairs = um.match(a, b)
    ra, rb = routines(a), routines(b)
    # Map UW call targets back to base terms so `call F...` compares equal.
    back = {v: k for k, v in pairs.items()}
    # The CSEG maths library (second .text-like section) is byte-identical in
    # both builds and only moved: map it by section delta.
    def cseg(img):
        return [(img.base + s.VirtualAddress, s.Misc_VirtualSize)
                for s in img.pe.sections if s.Name.rstrip(b'\0') == b'CSEG']
    for (la, na), (lb, nb) in zip(cseg(a.img), cseg(b.img)):
        for t in tm_call_targets(b.img, lb, lb + nb):
            back.setdefault(t, t - lb + la)
    # Import thunks: [IAT slot] -> 'dll!name' on both sides.
    imp_a, imp_b = imports(a.img), imports(b.img)
    global IMPORTS
    IMPORTS = (imp_a, imp_b)
    rows = []
    for x, xe in ra.items():
        y = pairs.get(x)
        if y is None or y not in rb:
            continue
        # The routine's END in UW is the twin of its end in base when that
        # is known: a call target the UW build gained inside a routine
        # would otherwise cut it short.
        ye = pairs.get(xe, rb[y])
        if ye <= y:
            ye = rb[y]
        # identical masked bytes over the whole routine: skip quickly
        cx = [s for s in a.starts[bisect.bisect_left(a.starts, x):
                                  bisect.bisect_left(a.starts, xe)]]
        if all(pairs.get(s) is not None and
               a.chunks[s]['sig'] == b.chunks[pairs[s]]['sig'] for s in cx):
            continue
        ta = tokens(a, x, xe, {})
        tb = tokens(b, y, ye, back)
        if ta == tb:
            continue
        # What survives scheduling: the multiset of immediates/displacements
        # and of callees. Equal multisets with unequal streams is almost
        # always instruction order; unequal multisets is a real change.
        def bag(ts):
            out = collections.Counter()
            for t in ts:
                if t.startswith('call '):
                    out[t] += 1
                for v in re.findall(r'(?<![\w])(?:0x[0-9a-f]+|\d+)', t.split(' ', 1)[-1]):
                    out[v] += 1
            return out
        ba, bb = bag(ta), bag(tb)
        sm = difflib.SequenceMatcher(None, ta, tb, autojunk=False)
        edits = []
        for t, i1, i2, j1, j2 in sm.get_opcodes():
            if t != 'equal':
                edits.append([t, ta[i1:i2][:12], tb[j1:j2][:12]])
        rows.append(dict(base='%x' % x, uw='%x' % y, ratio=round(sm.ratio(), 4),
                         n_base=len(ta), n_uw=len(tb), edits=edits,
                         only_base=dict(ba - bb), only_uw=dict(bb - ba)))
    rows.sort(key=lambda r: r['ratio'])
    print('%d routine pairs differ after normalisation; %d with a constant '
          'or callee change' % (len(rows), sum(1 for r in rows if r['only_base']
                                              or r['only_uw'])))
    for r in rows[:args.show]:
        if r['only_base'] or r['only_uw']:
            print('%s <-> %s  ratio %.3f  %d/%d tokens  base-only %s  UW-only %s'
                  % (r['base'], r['uw'], r['ratio'], r['n_base'], r['n_uw'],
                     str(r['only_base'])[:80], str(r['only_uw'])[:80]))
    if args.json:
        with open(args.json, 'w') as f:
            json.dump(rows, f, indent=0)
    return 0




def explain(base_va, context=2):
    """Print the normalised edits of one routine pair with the raw
    instructions on both sides (CFG bodies in address order)."""
    a, b = um.Code(um.BASE), um.Code(um.UW)
    pairs = um.match(a, b)
    back = {v: k for k, v in pairs.items()}
    global IMPORTS
    IMPORTS = (imports(a.img), imports(b.img))
    y = pairs[base_va]

    def toks(code, s, cm):
        out = []
        for i in body(code.img, s):
            t = tokens_one(code, i, cm)
            if t is not None:
                out.append((t, i))
        return out
    ta, tb = toks(a, base_va, {}), toks(b, y, back)
    sm = difflib.SequenceMatcher(None, [t for t, _ in ta], [t for t, _ in tb],
                                 autojunk=False)
    print('%x <-> %x ratio %.3f' % (base_va, y, sm.ratio()))
    for t, i1, i2, j1, j2 in sm.get_opcodes():
        if t == 'equal':
            continue
        print('---', t)
        for _, i in ta[max(0, i1 - context):i2 + context]:
            print('  B %x %s %s' % (i.address, i.mnemonic, i.op_str))
        for _, i in tb[max(0, j1 - context):j2 + context]:
            print('  U %x %s %s' % (i.address, i.mnemonic, i.op_str))


def tokens_one(code, i, callmap):
    """tokens() for a single instruction (None when dropped)."""
    class _One:
        pass
    img = code.img
    m, op = i.mnemonic, i.op_str
    if m in DROP or (m in ('push', 'pop') and REG.fullmatch(op)):
        return None
    if m in ('add', 'sub') and op.startswith('esp,'):
        return None
    if m in ('mov', 'lea') and re.fullmatch(r'(\w+), (\2|\[\2\])'.replace('\\2', '\\1'), op):
        return None
    if m == 'call':
        try:
            t = int(op, 16)
            return 'call F%x' % callmap.get(t, t)
        except ValueError:
            return 'call ' + REG.sub('R', op)
    if m.startswith('j') or m.startswith('loop'):
        return m + ' L'
    op = re.sub(r'\[esp( \+ 0x[0-9a-f]+| \+ \d+)?\]', 'S', op)
    op = re.sub(r'0x[0-9a-f]+', lambda g: 'A' if img.base <= int(g.group(0), 16)
                < img.end else g.group(0), op)
    return m + ' ' + REG.sub('R', op)


if __name__ == '__main__':
    if len(sys.argv) > 2 and sys.argv[1] == '--explain':
        for v in sys.argv[2:]:
            explain(int(v, 16))
        sys.exit(0)
    sys.exit(main(sys.argv[1:]))
