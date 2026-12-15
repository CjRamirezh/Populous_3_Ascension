#!/usr/bin/env python3
"""Summarise the computer player's site searches, the original's against ours.
docs/engine/decodes/ai_build_order.md §4.9.

    python3 tools/site_compare.py LOG [LOG ...]

Each LOG holds SITE_TRY lines, from `tools/exe_site_log.py` (the original;
file-frame cells) or Godot's `--site-trace T` (game-frame cells). Offsets are
taken from the search origin, so the two frames compare directly. Per log, for
the FIRST search in it (the one that placed, or the last tried): the origin,
the facing, the number of cells tried, the step it placed on and the site's
offset from the origin (dx, dy, Chebyshev ring), and how the refused cells
were refused — by the placement test's reason bits (ground-markers.md
§10.3.1: 0x800000 too close (a building, plan or its one-cell gap),
0x1000000 water / not solid, 0x10000000 too steep, 0x20000000 obstacle,
0x4000000 reincarnation site / damaged land, 0x400000 too far), plus cells
that were placeable but not reachable.
"""
import collections
import re
import sys

KV = re.compile(r'(\w+)=(\([-\d,]+\)|\S+)')
BITS = [(0x800000, 'close'), (0x1000000, 'water'), (0x10000000, 'steep'),
        (0x20000000, 'obstacle'), (0x4000000, 'site/dmg'), (0x8000000, 'dmg'),
        (0x400000, 'far'), (0x40000000, 'fog')]


def cell(v):
    m = re.match(r'\((-?\d+),(-?\d+)\)', v)
    return (int(m.group(1)), int(m.group(2)))


def wrapd(a):
    a %= 128
    return a - 128 if a > 64 else a


def summary(path):
    tries = []
    for l in open(path, errors='replace'):
        if not l.startswith('SITE_TRY') or 'cell=' not in l:
            continue
        kv = dict(KV.findall(l))
        tries.append(kv)
    if not tries:
        return None
    # the first search: up to the first reachable placeable cell, or one origin
    o0 = tries[0]['origin']
    first = [k for k in tries if k['origin'] == o0]
    placed = None
    for k in first:
        if k['place'] == '1' and k['reach'] == '1':
            placed = k
            break
    upto = first[:first.index(placed) + 1] if placed else first
    why = collections.Counter()
    unreach = 0
    for k in upto:
        if k['place'] == '0':
            w = int(k['why'], 16)
            for b, n in BITS:
                if w & b:
                    why[n] += 1
        elif k['reach'] == '0':
            unreach += 1
    o = cell(o0)
    res = {'origin': o, 'facing': int(first[0]['facing']), 'tried': len(upto),
           'why': why, 'unreach': unreach, 'turn': int(first[0]['turn'])}
    if placed:
        c = cell(placed['cell'])
        dx, dy = wrapd(c[0] - o[0]), wrapd(c[1] - o[1])
        res.update(placed_idx=int(placed['idx']), site=c, off=(dx, dy), ring=max(abs(dx), abs(dy)))
    return res


def main():
    for p in sys.argv[1:]:
        s = summary(p)
        if s is None:
            print('%-28s no SITE_TRY lines' % p[-28:])
            continue
        w = ' '.join('%s=%d' % (k, v) for k, v in s['why'].most_common())
        print('%-28s turn %5d origin %-9s facing %d  placed step %4s off %-9s ring %s  | refused: %s unreach=%d' % (
            p[-28:], s['turn'], str(s['origin']), s['facing'], s.get('placed_idx', '-'),
            str(s.get('off', '-')), s.get('ring', '-'), w, s['unreach']))


if __name__ == '__main__':
    main()
