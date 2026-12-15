#!/usr/bin/env python3
"""The engine's TERRAIN-TYPE NIBBLE, `cell[+0xC] & 0xf` -- what a quad is made
of, and therefore what may stand on it.

    tools/terrain_class.py <levl####.dat> [...]
    tools/terrain_class.py gamedata/levl2001.dat

THE WRITER, D3DPopTB.exe `FUN_0044df40`'s per-cell body. Four cell pointers are
built at 0x44e52f / 0x44e55c / 0x44e589 / 0x44e5b6 -- (x,y), (x,y+1),
(x+1,y+1), (x+1,y), the quad drawn from (x,y) -- and each is asked one
question:

    0x44e5fd  cmp byte ptr [eax + 0xa], 1     ; the RELIEF byte
    0x44e601  sbb ebp, ebp                    ; 0 if relief != 0, -1 if it is 0

The three `lea`/`sbb` pairs at 0x44e601..0x44e624 assemble those four bits into

    i = 8*b(x+1, y) + 4*b(x+1, y+1) + 2*b(x, y+1) + b(x, y)     b = relief != 0

and index a 16-byte table at 0x5aa318, whose value is merged into the cell's
low nibble at 0x44e62f..0x44e635 (`xor ; and 0xf ; xor`, so the high nibble
survives). `relief != 0` is exactly "not open sea" -- the same byte, written at
0x44e26e, that water_class.py already uses to pick bigf0's row base.

THE READER is a 16-entry table of 14-byte records at 0x5aa328, 137 references
across the binary. Byte +0 is a flag set:

    0x01  SOLID land        0x08  exactly one corner solid
    0x02  open WATER        0x10  exactly three corners solid
    0x04  two ADJACENT      0x20  two DIAGONAL corners solid

THE CHECK THAT MAKES THIS A DECODE. Neither table states any of that grouping,
and the 0x5aa318 permutation looks arbitrary. Push all 16 corner masks through
it and the flag byte partitions them EXACTLY by geometry: 1 all, 1 none, 4
single corners, 4 adjacent pairs, 2 diagonal pairs, 4 triples. Any other
reading of the index -- a different bit order, an off-by-one in the table --
scrambles that partition. `test_terrain_class.py` asserts it.

TWO CONSUMERS, sharing no code:

  * the terrain vertex builder's water predicate `FUN_0046cfc0`: bit 0 -> land
    branch, `(flags & 0x3c) == 0` -> water branch, otherwise byte +13 bit 7
    decides. All sixteen cases collapse to "the vertex's OWN cell is open sea",
    which is what docs/formats/water.md reaches from the other end.
  * the route planner's per-step passability at 0x422188: `test al, 1`. So a
    walker may stand on class 0 and on nothing else.

WHICH ANSWERS THE OPEN QUESTION. The shore ring -- a cell at sea level with
land inside its 3x3 -- has relief != 0, so it never takes the water branch and
it is class 0 (WALKABLE) wherever the other three corners of its quad are also
out of open sea. The ring is BEACH, not water: sand-coloured, unwaved, and
walked on.
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from popdata import load_heightmap

SIZE = 128

# The 16-byte table at 0x5aa318, corner mask -> nibble.
CLASS_LUT = [1, 8, 9, 5, 6, 14, 2, 11, 7, 4, 15, 10, 3, 13, 12, 0]

# Byte +0 of each 14-byte record at 0x5aa328, in nibble order.
CLASS_FLAGS = [0x01, 0x02, 0x04, 0x04, 0x04, 0x04, 0x08, 0x08,
               0x08, 0x08, 0x10, 0x10, 0x10, 0x10, 0x20, 0x20]

# Byte +13 of the same records -- the tie-breaker the water predicate reads
# when the class is one of the fourteen coast shapes (`test al, 0x80` after the
# index collapses to +13 at 0x46d044).
CLASS_TAIL = [0xff, 0x00, 0x00, 0x03, 0xff, 0xc0, 0x00, 0x03,
              0xc0, 0x00, 0xff, 0xc0, 0x03, 0xff, 0xc0, 0x03]

SOLID = 0x01
WATER = 0x02
COAST = 0x3c


def relief(alt, x, y):
    """`cell[+0xA]`: 0 when the 3x3 neighbourhood is entirely at sea level."""
    mx = 0
    mn = 1 << 30
    for dy in (-1, 0, 1):
        for dx in (-1, 0, 1):
            a = alt[((y + dy) % SIZE) * SIZE + ((x + dx) % SIZE)]
            mx = max(mx, a)
            mn = min(mn, a)
    if mx <= 0:
        return 0
    return max(1, min(127, (mx - mn) >> 3))


def corner_mask(alt, x, y, rel=None):
    """The index into 0x5aa318, assembled in the engine's own bit order."""
    def b(cx, cy):
        if rel is not None:
            return 1 if rel[(cy % SIZE) * SIZE + (cx % SIZE)] != 0 else 0
        return 1 if relief(alt, cx, cy) != 0 else 0
    return (8 * b(x + 1, y) + 4 * b(x + 1, y + 1)
            + 2 * b(x, y + 1) + b(x, y))


def terrain_class(alt, x, y, rel=None):
    return CLASS_LUT[corner_mask(alt, x, y, rel)]


def relief_field(alt):
    return [relief(alt, x, y) for y in range(SIZE) for x in range(SIZE)]


def class_field(alt):
    rel = relief_field(alt)
    return [terrain_class(alt, x, y, rel) for y in range(SIZE)
            for x in range(SIZE)]


def is_walkable(cls):
    return (CLASS_FLAGS[cls] & SOLID) != 0


def waves(cls):
    """The vertex builder's predicate: True when the vertex takes the WATER
    branch. `FUN_0046cfc0` returns non-zero for land."""
    f = CLASS_FLAGS[cls]
    if f & SOLID:
        return False
    if (f & COAST) == 0:
        return True
    return (CLASS_TAIL[cls] & 0x80) == 0


def census(path):
    alt = load_heightmap(path)
    rel = relief_field(alt)
    cls = [terrain_class(alt, x, y, rel) for y in range(SIZE)
           for x in range(SIZE)]
    land = sum(1 for a in alt if a > 0)
    walk = sum(1 for c in cls if is_walkable(c))
    shore = sum(1 for i in range(SIZE * SIZE)
                if alt[i] == 0 and rel[i] != 0)
    beach = sum(1 for i in range(SIZE * SIZE)
                if alt[i] == 0 and rel[i] != 0 and is_walkable(cls[i]))
    return {"land": land, "walkable": walk, "shore": shore, "beach": beach}


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    for p in sys.argv[1:]:
        c = census(p)
        n = SIZE * SIZE
        print("%-28s land %5d (%.1f%%)  walkable %5d (%.1f%%)  "
              "shore %4d  of which beach %4d (%.1f%%)"
              % (os.path.basename(p), c["land"], 100.0 * c["land"] / n,
                 c["walkable"], 100.0 * c["walkable"] / n,
                 c["shore"], c["beach"],
                 100.0 * c["beach"] / max(1, c["shore"])))
