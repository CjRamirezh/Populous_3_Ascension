#!/usr/bin/env python3
"""Tests for the watdisp converter and the sea's wave arithmetic.

    tools/test_watdisp.py

Runs with no arguments. Needs nothing from oldgamefiles/: the arithmetic checks
are self-contained, and the field checks read gamedata/landscape/water_disp.png,
which IS committed, and skip cleanly if it is absent.

WHAT IS BEING TESTED, and why it is worth a file of its own.

`data/watdisp.dat` is 65,536 bytes and the engine addresses it as ONE FLAT
ARRAY, not as a 2D image:

    idx    = 16 * ((cy << 8) | cx)                      ; 16 array steps a cell
    a      = watdisp[(idx + 257*turn)      & 0xffff]
    b      = watdisp[(idx - 257*turn + 76) & 0xffff]
    height = (a + b) >> 3                               ; raw altitude units
    shade  = clamp(((a + b) >> 4) + 16, 1, 32)          ; fade0's row

(popTB.exe FUN_0046dc10, water branch at 0x46ddce; D3DPopTB.exe 0x46cd4e.)

So the CONVERTER's only real obligation is a layout one — entry i of the file
must come back out at pixel (i & 255, i >> 8) — and that obligation is
invisible in any picture of the field, because a transposed or row-reversed
copy of a smooth blob field still looks like a smooth blob field. The check is
therefore made on bytes, against the original when it is available and against
the flat-array indexing when it is not.

The second thing here is the CLAMP. The 3D build caps the shade at 0x20 and the
software build at 0x3f, and the unclamped value reaches 47 on the shipped
field — so the two builds disagree about whether the sea's crests brighten past
its palette colour or merely stop darkening. That is a visible difference and
an invisible constant, which is exactly the kind this project pins.
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from popdata import read_png

FIELD = os.path.join(HERE, '..', 'gamedata', 'landscape', 'water_disp.png')
SRC = os.path.join(HERE, '..', 'oldgamefiles', 'extracted', 'data', 'watdisp.dat')

# The engine's constants, restated here because a python test cannot read
# render/GlobeMesh.gd. tests/run_tests.gd asserts the GDScript copy against the
# same numbers, so the two are pinned to one decode from both sides.
N = 0x10000
CELL_STEP = 16
SCROLL = 257
PHASE = 76
SHADE_BIAS = 16
SHADE_MIN, SHADE_MAX = 1, 0x20     # 0x20 is the 3D build; popTB uses 0x3f

fails = []
checks = 0


def check(cond, msg):
    global checks
    checks += 1
    if not cond:
        fails.append(msg)
        print('  FAIL: %s' % msg)


def eq(a, b, msg):
    check(a == b, '%s (got %r, expected %r)' % (msg, a, b))


def wave_sum(field, x, y, turn):
    idx = CELL_STEP * (((y & 127) << 8) | (x & 127))
    t = (turn & 0xff) * SCROLL
    return field[(idx + t) & (N - 1)] + field[(idx - t + PHASE) & (N - 1)]


def wave_height(s):
    return s >> 3


def wave_shade(s):
    return max(SHADE_MIN, min(SHADE_MAX, (s >> 4) + SHADE_BIAS))


def load_field():
    """water_disp.png as the engine's flat 65,536-byte array."""
    if not os.path.exists(FIELD):
        return None
    w, h, buf = read_png(FIELD)
    if (w, h) != (256, 256):
        return None
    return bytes(buf[i * 4] for i in range(N))


def test_arithmetic():
    """The index formula, against values computable by hand.

    The synthetic field `field[i] = i & 0xff` makes every lookup readable: the
    value IS the low byte of the wrapped index, so an off-by-one in the stride,
    the scroll or the phase shows up as a different NUMBER rather than as noise
    that looks as plausible as the right answer.
    """
    print('\n[the wave, on a field whose values name their own index]')
    f = bytes(i & 0xff for i in range(N))

    eq(wave_sum(f, 0, 0, 0), 0 + 76, 'turn 0, cell (0,0): field[0] + field[76]')
    eq(wave_sum(f, 3, 0, 0), 48 + 124, 'the cell stride is 16 array steps')
    eq(wave_sum(f, 0, 1, 0), 0 + 76, 'a row of cells is 16*256 = 4096 steps')
    # +257 and -257: the copies scroll opposite ways, which is the whole point.
    eq(wave_sum(f, 0, 0, 1), 1 + 75, 'the two copies counter-scroll')
    eq(wave_sum(f, 9, 7, 256), wave_sum(f, 9, 7, 0),
       'only the turn counter\'s low byte matters')
    eq(wave_sum(f, 128, 130, 5), wave_sum(f, 0, 2, 5),
       'cell coordinates wrap at 128 — the engine builds them from i & 0x7f')

    eq(wave_height(496), 62, 'height = s >> 3')
    eq(wave_shade(496), 32, 'shade = (s >> 4) + 16, capped at 0x20')
    eq(wave_shade(12), 16, 'the field floor lands on shade 16')
    eq(wave_shade(0), 16, 'the +16 bias means the lower clamp never bites')


def test_layout():
    """The converted PNG is the file, byte for byte, in the engine's order."""
    print('\n[water_disp.png layout]')
    field = load_field()
    if field is None:
        print('  (skipped: no converted water_disp.png)')
        return
    eq(len(field), N, 'the field is 65,536 entries')

    if os.path.exists(SRC):
        raw = open(SRC, 'rb').read()
        eq(len(raw), N, 'watdisp.dat is 0x10000 bytes')
        # THE OBLIGATION. Entry i of the file at pixel (i & 255, i >> 8) — a
        # transpose or a row flip would survive every visual check of a blob
        # field and quietly resample the sea along the wrong axis.
        bad = sum(1 for i in range(N) if field[i] != raw[i])
        eq(bad, 0, 'every byte round-trips through the PNG at pixel '
                   '(i & 255, i >> 8)')
    else:
        print('  (byte-for-byte check skipped: oldgamefiles/ not present)')

    check(min(field) >= 1, 'the field has no zero entries (range %d..%d)'
          % (min(field), max(field)))
    check(max(field) <= 255, 'the field is bytes')


def test_shipped_range():
    """What the real field does, and why the 3D build's clamp is load-bearing."""
    print('\n[the shipped field]')
    field = load_field()
    if field is None:
        print('  (skipped: no converted water_disp.png)')
        return

    lo, hi, raw_hi = 1 << 30, 0, 0
    moved = 0
    for y in range(0, 128, 3):
        for x in range(0, 128, 3):
            for turn in (0, 37, 200):
                s = wave_sum(field, x, y, turn)
                lo, hi = min(lo, s), max(hi, s)
                raw_hi = max(raw_hi, (s >> 4) + SHADE_BIAS)
            if wave_sum(field, x, y, 0) != wave_sum(field, x, y, 5):
                moved += 1

    check(lo >= 12 and hi <= 496,
          'sums stay inside 2 x the field range (got %d..%d)' % (lo, hi))
    # Measured over the whole grid and every 8th turn: sums 75..477, i.e. an
    # unclamped shade of 20..45 and a surface rise of 9..59 raw altitude units.
    # Asserted as a SPAN rather than as two exact numbers, because the sample
    # grid below only visits part of the field.
    check(lo <= 110 and hi >= 430,
          'the sums span most of 2 x [6, 248] — a real swell, not a field '
          'pinned near its mean (got %d..%d)' % (lo, hi))
    # A wave that does not move looks exactly like one that does in a still
    # frame, so this is asserted rather than eyeballed.
    check(moved > 1500, 'five turns change almost every cell (%d of %d)'
          % (moved, 43 * 43))
    # The clamp is not a formality: the unclamped shade goes past 0x20, so the
    # software build would BRIGHTEN crests to ~2x where the 3D build holds them
    # at 1.0x. Reading the wrong build's constant is a visible error.
    check(raw_hi > SHADE_MAX,
          'the unclamped shade exceeds 0x20 on real data (%d), so the 3D '
          'build\'s cap really bites' % raw_hi)
    # ...and the trough is well under the cap, so the swell is a real range and
    # not a field that spends all its time pinned at 1.0x. 20 -> 2^(-12/16) =
    # 0.59x on the palette value.
    check(wave_shade(lo) <= 22,
          'the trough darkens to shade %d (~%.2fx), so the swell reads'
          % (wave_shade(lo), 2.0 ** ((wave_shade(lo) - 32) / 16.0)))

    # Height in RAW altitude units. The engine REPLACES a sea vertex's altitude
    # with this, so the sea sits slightly above zero everywhere — which is what
    # makes the waterline lap rather than sit still.
    check(1 <= wave_height(lo) and wave_height(hi) <= 62,
          'the surface rises 1..62 raw altitude units (got %d..%d)'
          % (wave_height(lo), wave_height(hi)))


def main():
    for fn in sorted(
            (v for k, v in globals().items() if k.startswith('test_')),
            key=lambda f: f.__code__.co_firstlineno):
        fn()
    print()
    if fails:
        print('%d of %d checks FAILED' % (len(fails), checks))
        return 1
    print('%d checks passed' % checks)
    return 0


if __name__ == '__main__':
    sys.exit(main())
