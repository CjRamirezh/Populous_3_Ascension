#!/usr/bin/env python3
"""The original's ground-colour arithmetic, run offline.

    tools/engine_ground.py <theme> [altitude ...]
    tools/engine_ground.py c 40 120 220 340

Prints the mean RGB the ENGINE would produce for flat ground at each altitude,
computed from the shipped assets rather than from anything we render. That
makes it the reference our renderer is checked against: if a screenshot of a
flat world at altitude 220 does not match the number this prints, our shader is
wrong, and no amount of squinting at a video capture can tell you which.

WHY THIS EXISTS. Five sessions tried to settle the ground's colour by comparing
screenshots against a YouTube capture, and got contradictory answers each time
(CLAUDE.md records the mean-vs-spatial trap and the sky's gain error). The
capture is shaded, tonemapped, 4:2:0-subsampled and of unknown level. The
engine's own output has none of those problems. A sixth session finally worked
the arithmetic out of D3DPopTB.exe -- and then wrote it in numpy, which this
machine's python does not have, so its numbers could not be reproduced at all.
Hence: stdlib only, reading only committed assets.

THE ARITHMETIC, from the tile builder at 0x4beb90 (see tools/convert_landscape.py
for the disassembly of the copy loop):

    V   = min(altitude + 150, 1022)            row into bigf0
    row = V + ((clamp(3V - 64, 320, 1024) * disp) >> 10)
    col = clamp(L + ((disp_diagonal - disp) >> 2), 0, 255)
    idx = bigf0[row][col]                      a PALETTE INDEX
    rgb = pal[cliff0[relief >> 2][idx]]        the third stage, 0x4bec94

The last line is the whole reason `ground_rgb` takes a `relief` argument. Flat
ground has relief 1 and cliff row 0, which is the identity permutation in all
36 themes, so the flat numbers this file has always printed are unchanged —
tools/verify_ground_colour.sh asserts exactly that. tools/verify_cliff_colour.sh
uses the other rows.

`disp` is disp0's signed field at a lattice point and `disp_diagonal` the same
field one lattice step away -- and a lattice step is TWO raw texels, because the
builder copies a 17x17 grid taking every other texel (`addl $0x2, %edi`). L is
128 for empty ground: the engine's light byte is `((shadow + 8) << 4)` and the
object-shadow nibble is zero away from buildings.

The engine reads 16 samples per cell and averages the resulting COLOURS, not the
displacements -- bigf0 is a dithered ramp, so filtering the index first is not
the same operation. Iterating every lattice point of the 256x256 field (stride
2, so 128x128 samples) averages over all 64 cells of the 8x8 repeat at once,
which is exactly the mean a flat world of that altitude should render.

Shifts are ARITHMETIC on purpose: x86 `sar`, and Python's `>>` on negative ints
floors the same way. Using a divide instead is off by one on every negative
displacement, which is half of them.
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from popdata import read_png

DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..",
                   "gamedata", "landscape")

SEA_ROW = 150       # V = altitude + this
OPEN_SEA_ROW = 75   # ...unless the cell is OPEN SEA, see below
ROW_CLAMP = 1022    # ...clamped here, before the displacement term
LIGHT_FLAT = 128    # ((0 shadow + 8) << 4), i.e. empty ground
LATTICE_STEP = 2    # one lattice step = two raw disp0 texels
CLIFF_SHIFT = 2     # cliff0 row = (cell+0xA) >> 2      0x4bec98 (>>18 of 16.16)

# THE TWO ROW BASES. 0x4be8ea adds 0x4b to every cell's altitude and 0x4be8fc
# adds it a second time -- then clamps -- when the cell's relief byte at +0xA is
# non-zero. That byte is written at 0x44e243-0x44e295 and is zero exactly when
# the 3x3 altitude neighbourhood's MAXIMUM is zero, i.e. on open sea. So:
#
#     open sea (3x3 max == 0)   row = alt + 75, no clamp   -> the water band
#     everything else           row = min(alt + 150, 1022)
#
# The expansion's separate build carries the same three constants at 0x4d15d3.
# Sea cells are always altitude 0 in the shipped data (checked: 66 levels,
# 1,081,344 cells, zero of them negative when read as the engine's int16), so
# open sea is row 75 exactly and disp0's row term spreads it to 35..114.


def load(theme):
    """bigf0 as (w, h, rgba, index), disp0 as (signed field, shifted field),
    and cliff0 as (cols, rows, rgba).

    bigf0's ALPHA channel is its raw palette index — the thing cliff0 remaps.
    It is carried there rather than in a second file; see
    tools/convert_bigfade.py. Everything read here lives in gamedata/, so this
    runs on a clean checkout with no extracted game present.
    """
    bw, bh, big = read_png(os.path.join(DIR, "bigfade_%s.png" % theme))
    idx = [big[i * 4 + 3] for i in range(bw * bh)]
    dw, dh, disp = read_png(os.path.join(DIR, "disp0_%s.png" % theme))
    if (dw, dh) != (256, 256):
        raise SystemExit("disp0_%s.png is %dx%d, expected 256x256" % (theme, dw, dh))
    # red = value + 128, green = the same field shifted one lattice step
    field = [disp[i * 4] - 128 for i in range(dw * dh)]
    shifted = [disp[i * 4 + 1] - 128 for i in range(dw * dh)]
    cliff = None
    cp = os.path.join(DIR, "cliff_%s.png" % theme)
    if os.path.exists(cp):
        cw, ch, cpx = read_png(cp)
        cliff = (cw, ch, cpx)
    return (bw, bh, big, idx), (field, shifted), cliff


def ground_rgb(big, disp, alt, light=LIGHT_FLAT, cliff=None, relief=0,
               row_base=SEA_ROW):
    """Mean RGB of flat ground at `alt`, over every lattice point.

    `row_base` is SEA_ROW for land and anything touching it, OPEN_SEA_ROW for
    open sea -- the engine's own two cases.

    `relief` is the engine's cell+0xA byte. Flat LAND is 1 and open sea is 0;
    both give cliff row 0, which is the identity permutation in every theme, so
    passing a `cliff` table cannot move the flat-ground answer. That is not a
    convenience -- it is what lets tools/verify_ground_colour.sh keep asserting
    the same numbers it did before cliff0 existed.

    Above row 0 the remap runs in INDEX space and only then resolves to RGB,
    which is the order the engine uses and the only order that means anything:
    cliff0 maps a palette index to a palette index.

    The two parameters are orthogonal: row_base picks WHICH bigf0 row the
    altitude counts from, cliff/relief remap the index that row produces.
    """
    bw, bh, px, idx = big
    field, shifted = disp
    V = min(alt + row_base, ROW_CLAMP)
    slope = max(320, min(1024, 3 * V - 64))
    crow = relief >> CLIFF_SHIFT
    remap = None
    if cliff is not None and crow > 0:
        cw, ch, cpx = cliff
        if crow >= ch:
            raise SystemExit("cliff row %d out of range (table has %d)" % (crow, ch))
        remap = (cw, cpx, crow * cw * 4)
    r = g = b = n = 0
    for y in range(0, 256, LATTICE_STEP):
        base = y * 256
        for x in range(0, 256, LATTICE_STEP):
            i = base + x
            d = field[i]
            row = V + ((slope * d) >> 10)
            col = light + ((shifted[i] - d) >> 2)
            if col < 0:
                col = 0
            elif col > 255:
                col = 255
            if row < 0:
                row = 0
            elif row >= bh:
                row = bh - 1
            if remap is None:
                o = (row * bw + col) * 4
                r += px[o]
                g += px[o + 1]
                b += px[o + 2]
            else:
                cw, cpx, cbase = remap
                o = cbase + idx[row * bw + col] * 4
                r += cpx[o]
                g += cpx[o + 1]
                b += cpx[o + 2]
            n += 1
    return (r / n, g / n, b / n)


def luma(c):
    return 0.299 * c[0] + 0.587 * c[1] + 0.114 * c[2]


def chroma(c):
    """Green minus the red/blue mean. Separates grass from sand where luma
    cannot: the two differ far more in hue than in brightness."""
    return c[1] - (c[0] + c[2]) * 0.5


def sea_rgb(big, disp, light=LIGHT_FLAT):
    """Mean RGB of OPEN SEA: altitude 0 at the open-sea row base."""
    return ground_rgb(big, disp, 0, light, row_base=OPEN_SEA_ROW)


def shore_rgb(big, disp, light=LIGHT_FLAT):
    """Mean RGB of a sea-level cell that TOUCHES land -- the shore ring, which
    the engine draws at the land row base and so in the beach colour."""
    return ground_rgb(big, disp, 0, light, row_base=SEA_ROW)


def main():
    """
    tools/engine_ground.py <theme> [altitude ...]
    tools/engine_ground.py --relief <theme> <altitude> [relief ...]

    The second form holds the altitude fixed and sweeps cliff0's row operand,
    which is what tools/verify_cliff_colour.sh checks the renderer against.
    """
    args = sys.argv[1:]
    if not args:
        print(__doc__)
        return 2
    sweep = False
    if args[0] == "--relief":
        sweep = True
        args = args[1:]
    if not args:
        print(__doc__)
        return 2
    theme = args[0]
    big, disp, cliff = load(theme)

    if sweep:
        alt = int(args[1]) if len(args) > 1 else 220
        reliefs = [int(a) for a in args[2:]] or [1, 40, 80, 100, 127]
        if cliff is None:
            print("no cliff_%s.png — run tools/convert_cliff.py" % theme)
            return 1
        print("theme %s, altitude %d, light %d, %d lattice samples per row"
              % (theme, alt, LIGHT_FLAT, (256 // LATTICE_STEP) ** 2))
        print("%7s %5s  %-18s %8s %8s" % ("relief", "row", "mean RGB", "luma", "chroma"))
        for v in reliefs:
            c = ground_rgb(big, disp, alt, cliff=cliff, relief=v)
            print("%7d %5d  (%5.1f,%5.1f,%5.1f) %8.1f %+8.1f"
                  % (v, v >> CLIFF_SHIFT, c[0], c[1], c[2], luma(c), chroma(c)))
        return 0

    alts = [int(a) for a in args[1:]] or [40, 120, 220, 340]
    print("theme %s, light %d (flat ground), %d lattice samples per altitude"
          % (theme, LIGHT_FLAT, (256 // LATTICE_STEP) ** 2))
    print("%8s  %-18s %8s %8s" % ("altitude", "mean RGB", "luma", "chroma"))
    for a in alts:
        c = ground_rgb(big, disp, a)
        print("%8d  (%5.1f,%5.1f,%5.1f) %8.1f %+8.1f"
              % (a, c[0], c[1], c[2], luma(c), chroma(c)))
    for name, c in (("open sea", sea_rgb(big, disp)),
                    ("shore", shore_rgb(big, disp))):
        print("%8s  (%5.1f,%5.1f,%5.1f) %8.1f %+8.1f"
              % (name, c[0], c[1], c[2], luma(c), chroma(c)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
