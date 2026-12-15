#!/usr/bin/env python3
"""Side-by-side diff of one D3DPopTB.exe routine against its D3DPopTBUW.exe
twin (paired by tools/uw_match.py), addresses normalised to `A`.

  python3 tools/uw_routine_diff.py 0x40b170 [--all] [--span N]
"""
import difflib
import re
import sys
import os

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import uw_match as um   # noqa: E402

_CACHE = {}


def images():
    if not _CACHE:
        a, b = um.Code(um.BASE), um.Code(um.UW)
        _CACHE.update(a=a, b=b, pairs=um.match(a, b))
    return _CACHE['a'], _CACHE['b'], _CACHE['pairs']


def listing(img, s, span):
    out = []
    for i in img.cs.disasm(bytes(img.bytes_at(s, span)), s):
        out.append((i.address, i.mnemonic + ' ' + i.op_str))
        if i.mnemonic == 'int3' and len(out) > 1 and out[-2][1].startswith(('ret', 'int3')):
            break
    while out and out[-1][1].startswith('int3'):
        out.pop()
    return out


def norm(img, text):
    return re.sub(r'0x[0-9a-f]+', lambda m: 'A' if img.base <= int(m.group(0), 16)
                  < img.end else m.group(0), text)


def diff(va, span=0x1000, show_all=False, out=print):
    a, b, pairs = images()
    if va not in pairs:
        out('%#x: no twin' % va)
        return None
    y = pairs[va]
    la, lb = listing(a.img, va, span), listing(b.img, y, span)
    na = [norm(a.img, t) for _, t in la]
    nb = [norm(b.img, t) for _, t in lb]
    sm = difflib.SequenceMatcher(None, na, nb, autojunk=False)
    out('%08x <-> %08x  %d / %d instructions, ratio %.3f'
        % (va, y, len(la), len(lb), sm.ratio()))
    for t, i1, i2, j1, j2 in sm.get_opcodes():
        if t == 'equal' and not show_all:
            continue
        n = max(i2 - i1, j2 - j1)
        for k in range(n):
            l = la[i1 + k] if i1 + k < i2 else None
            r = lb[j1 + k] if j1 + k < j2 else None
            out('%s %-48s | %s' % ('=' if t == 'equal' else '*',
                                   '%08x %s' % l if l else '',
                                   '%08x %s' % r if r else ''))
    return sm.ratio()


if __name__ == '__main__':
    args = sys.argv[1:]
    span = 0x1000
    if '--span' in args:
        k = args.index('--span')
        span = int(args[k + 1], 0)
        args = args[:k] + args[k + 2:]
    sa = '--all' in args
    for v in args:
        if v != '--all':
            diff(int(v, 16), span, sa)
