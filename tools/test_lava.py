#!/usr/bin/env python3
"""Tests for the lava-crust converter (data/alavaa.dat -> lava_alpha.png).

    tools/test_lava.py

Runs with no arguments. Reads gamedata/landscape/lava_alpha.png (committed) and,
when the extracted game is present, data/alavaa.dat; skips cleanly without them.

WHAT IS BEING TESTED. The engine reads alavaa as a 256-byte-stride image
(software span 0x981478: texel = src[v_int * 256 + u_int]) and picks one of
eight 128x128 PHASE tiles per turn T:

    src = alavaa + 0x8000 * ((T >> 1) & 3) + 128 * (T & 1)
                 + 4096 * (y & 2) + 16 * (x & 2)          ; x, y = 2 * cell

(D3DPopTB 0x468376..0x4683ce; popTB 0x46b390..0x46b3d9). The old note read the
file as 64 bytes a row, from a byte-statistic. Under the decoded reading every
phase tile is EXACTLY a 2x2 repeat of a 64x64 pattern — a prediction the file
never states and one a wrong stride cannot satisfy (shifting a column by 32
matches only ~10% of texels). And every non-zero-opacity texel has high nibble
15 (AL0 block 15), i.e. the bytes are opacity CODES, not palette colours.
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from popdata import read_png                      # noqa: E402
import convert_landscape as cl                     # noqa: E402

PNG = os.path.join(HERE, '..', 'gamedata', 'landscape', 'lava_alpha.png')
SRC = os.path.join(HERE, '..', 'oldgamefiles', 'extracted', 'data', 'alavaa.dat')

fails = []
checks = 0


def check(cond, msg):
    global checks
    checks += 1
    if not cond:
        fails.append(msg)
        print('  FAIL: %s' % msg)


def phase_origin(t):
    """Byte offset of turn t's phase tile — the engine's formula, restated."""
    return 0x8000 * ((t >> 1) & 3) + 128 * (t & 1)


def main():
    # The formula lands every phase on a tile corner of the 256x512 layout.
    for t in range(8):
        o = phase_origin(t)
        check(o % 256 in (0, 128) and (o // 256) % 128 == 0,
              'phase %d origin %d is a 128x128 tile corner' % (t, o))
    check(len({phase_origin(t) for t in range(8)}) == 8,
          'the eight phases are eight distinct tiles')
    check(phase_origin(8) == phase_origin(0), 'phases cycle every 8 turns')
    # The odd-cell offsets are one cell (32 texels) along u and along v.
    check(16 * 2 == 32 and (4096 * 2) // 256 == 32,
          'odd x -> +32 columns, odd y -> +32 rows')

    # Synthetic negative control: a 64-stride image re-read at 256 must FAIL
    # the periodicity predicate, or the predicate proves nothing.
    junk = bytes((i * 7 + (i >> 6) * 13) & 0xff for i in range(256 * 512))
    check(cl.lava_layout_ok(junk) != [],
          'the 2x2-periodicity predicate rejects a non-periodic image')

    if os.path.exists(SRC):
        d = open(SRC, 'rb').read()
        check(len(d) == 256 * 512, 'alavaa.dat is 256 x 512 bytes')
        check(cl.lava_layout_ok(d) == [],
              'every phase tile is exactly 2x2-periodic at 64 texels')
        coded = {b >> 4 for b in d if b & 15}
        check(coded == {15}, 'all coded texels are AL0 block 15 (got %s)' % coded)
        # the 64-stride reading the old note used: column shift by 32 inside a
        # tile should match far less than the 100% the 64-period gives.
        same32 = sum(d[r * 256 + c] == d[r * 256 + c + 32]
                     for r in range(0, 512, 7) for c in range(0, 96))
        check(same32 < 0.3 * (len(range(0, 512, 7)) * 96),
              'a 32-texel shift does NOT repeat (the period is 64, not 32)')
    else:
        print('  skip: no alavaa.dat')

    if os.path.exists(PNG):
        w, h, buf = read_png(PNG)
        check((w, h) == (256, 512), 'lava_alpha.png is 256x512')
        rgb_zero = all(buf[i] == 0 for i in range(0, len(buf), 4)) and \
            all(buf[i + 1] == 0 and buf[i + 2] == 0 for i in range(0, len(buf), 4 * 97))
        check(rgb_zero, 'the crust is black (AL0 block 15 is the fade-to-black block)')
        check(all(buf[i + 3] % 17 == 0 for i in range(0, len(buf), 4)),
              'alpha is a 4-bit opacity expanded by 17')
        if os.path.exists(SRC):
            d = open(SRC, 'rb').read()
            check(all(buf[i * 4 + 3] == (d[i] & 15) * 17 for i in range(0, len(d), 13)),
                  'PNG texel i == alavaa byte i (no transpose, no stride change)')
    else:
        print('  skip: no lava_alpha.png')

    print('%d checks, %d failed' % (checks, len(fails)))
    return 1 if fails else 0


if __name__ == '__main__':
    sys.exit(main())
