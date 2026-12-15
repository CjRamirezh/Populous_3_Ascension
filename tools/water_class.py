#!/usr/bin/env python3
"""The engine's terrain CLASS, and the bigf0 row base it selects.

    tools/water_class.py <levl####.dat> [...]
    tools/water_class.py gamedata/levl2001.dat

Populous: The Beginning has no water material. A sea cell is terrain like any
other; what differs is which row of `bigf0` it is coloured from, and that is
decided by one byte per cell.

THE RULE, from D3DPopTB.exe. Both tile builders -- the 16x16 one inlined at
0x4be8a9 and the 32x32 one at 0x4bf8b0 -- compute the row this way:

    0x4be8ea  add   esi, 0x4b                    ; V = altitude + 75
    0x4be8f1  mov   al, byte ptr [eax + 0xa]     ; the cell's relief byte
    0x4be8f8  test  al, al
    0x4be8fa  je    0x4be913                     ; zero -> keep 75
    0x4be8fc  add   dword ptr [esp + 0x20], 0x4b ; -> 150
    0x4be901  cmp   dword ptr [esp + 0x20], 0x3fe
    0x4be90b  mov   dword ptr [esp + 0x20], 0x3fe ; clamp 1022, THIS branch only

and the relief byte is written at 0x44e243-0x44e295:

    max, min = max/min of the cell's 3x3 altitude neighbourhood
    if max == 0:  cell[+0xA] = 0
    else:         cell[+0xA] = clamp((max - min) >> 3, 1, 127)

So `cell[+0xA] == 0` means OPEN SEA -- the cell and all eight of its neighbours
are at sea level -- and that is the only thing that selects the low row base.
V is bilinear across each cell's four corners, so the 75 -> 150 step becomes a
one-cell gradient: the original's soft sandy shore.

Three classes result, which is one more than a land/water mask can hold:

    OPEN_SEA  3x3 maximum altitude is 0        row 75   the water band
    SHORE     at sea level, but touching land  row 150  the sandy ring
    LAND      altitude > 0                     row 150 + altitude

The expansion's separately compiled D3DPopTBUW.exe carries the same four sites
with the same three constants at 0x4d15d3, so none of this rests on one binary.

Confidence: HIGH for the rule and the constants (two builders, two binaries,
instruction boundaries proven by disassembling from raw bytes). See
docs/formats/water.md for what is NOT settled.
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from popdata import load_heightmap

SIZE = 128
OPEN_SEA, SHORE, LAND = 0, 1, 2
OPEN_SEA_ROW = 75
LAND_ROW = 150
ROW_CLAMP = 1022
BIGF_ROWS = 1152
DISP_MAX_PUSH = 128   # the largest row the disp0 term can add, see below


def classify(alt, size=SIZE):
    """Per-cell class, on the toroidal grid. Wrapping is not optional."""
    out = [OPEN_SEA] * (size * size)
    for y in range(size):
        for x in range(size):
            i = y * size + x
            if alt[i] > 0:
                out[i] = LAND
                continue
            for dy in (-1, 0, 1):
                yy = (y + dy) % size
                for dx in (-1, 0, 1):
                    if alt[yy * size + (x + dx) % size] > 0:
                        out[i] = SHORE
                        break
                if out[i] == SHORE:
                    break
    return out


def row_base(cls):
    return OPEN_SEA_ROW if cls == OPEN_SEA else LAND_ROW


def bigf_row(alt, cls):
    """The engine's V for one cell, before disp0 perturbs it."""
    if cls == OPEN_SEA:
        return alt + OPEN_SEA_ROW          # no clamp on this branch
    return min(alt + LAND_ROW, ROW_CLAMP)


def census(path):
    alt = load_heightmap(path)
    cls = classify(alt)
    n = [0, 0, 0]
    for c in cls:
        n[c] += 1
    # Every open-sea cell must be at altitude 0 by definition of the rule; the
    # interesting question is whether the file could ever push the UNCLAMPED
    # open-sea row off the end of bigf0.
    worst = max(bigf_row(alt[i], cls[i]) + DISP_MAX_PUSH
                for i in range(len(alt)) if cls[i] == OPEN_SEA) if n[OPEN_SEA] else 0
    return {
        "path": path,
        "open_sea": n[OPEN_SEA],
        "shore": n[SHORE],
        "land": n[LAND],
        "max_alt": max(alt),
        "worst_open_sea_row": worst,
    }


def main():
    paths = sys.argv[1:]
    if not paths:
        print(__doc__)
        return 2
    print("%-28s %8s %7s %7s %8s %10s"
          % ("level", "open sea", "shore", "land", "max alt", "worst row"))
    for p in paths:
        c = census(p)
        print("%-28s %8d %7d %7d %8d %10d"
              % (os.path.basename(c["path"]), c["open_sea"], c["shore"],
                 c["land"], c["max_alt"], c["worst_open_sea_row"]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
