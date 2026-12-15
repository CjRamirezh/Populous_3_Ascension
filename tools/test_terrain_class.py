#!/usr/bin/env python3
"""Tests for tools/terrain_class.py -- the `cell[+0xC]` terrain-type nibble.

    tools/test_terrain_class.py

Runs with no arguments. The table checks need nothing at all; the census reads
gamedata/levl*.dat, which IS committed, and skips if it is absent. Nothing here
touches oldgamefiles/.

WHAT IS ACTUALLY BEING TESTED, and why it is not circular. The two tables in
terrain_class.py were copied out of D3DPopTB.exe; asserting they say what they
say would prove nothing. What is asserted instead is two PREDICTIONS that
neither table states and that a wrong reading of the index would break:

  1. **The flag byte is a geometry.** Push all 16 corner masks through the
     0x5aa318 permutation and group the results by byte +0 of the 0x5aa328
     records. The groups come out exactly all-four / none / four single corners
     / four adjacent pairs / two DIAGONAL pairs / four triples. Nothing in
     either table mentions corners; get the bit order wrong and the diagonal
     pair stops being a pair.
  2. **The water predicate collapses.** `FUN_0046cfc0` decides in three
     branches -- bit 0, then `flags & 0x3c`, then byte +13's bit 7 -- and all
     sixteen cases must agree with "the vertex's OWN cell is open sea", i.e.
     with bit 0 of the corner mask. That is the rule docs/formats/water.md
     reached from the other end, by a completely different route.

Both are perturbation-sensitive: `test_perturbations` re-runs them against
deliberately corrupted tables and asserts they FAIL.
"""

import glob
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import terrain_class as T

fails = []
checks = 0


def check(cond, msg):
    global checks
    checks += 1
    if not cond:
        fails.append(msg)


# The quad's corners in RING order, so "adjacent" and "diagonal" are geometry
# and not a restatement of the bit numbering:
#   bit 0 = (x, y)   bit 1 = (x, y+1)   bit 2 = (x+1, y+1)   bit 3 = (x+1, y)
RING = [0b0011, 0b0110, 0b1100, 0b1001]      # the four adjacent pairs
DIAG = [0b0101, 0b1010]                      # the two diagonal pairs


def shape_of(mask):
    n = bin(mask).count("1")
    if n == 0:
        return "none"
    if n == 4:
        return "all"
    if n == 1:
        return "one"
    if n == 3:
        return "three"
    return "adjacent" if mask in RING else "diagonal"


def geometry_partition(lut, flags):
    """shape -> the set of flag bytes its masks land on."""
    out = {}
    for mask in range(16):
        out.setdefault(shape_of(mask), set()).add(flags[lut[mask]])
    return out


def wave_collapse(lut, flags, tail):
    """True when all 16 cases of the predicate agree with 'own cell open
    sea'."""
    for mask in range(16):
        cls = lut[mask]
        f = flags[cls]
        if f & T.SOLID:
            waves = False
        elif (f & T.COAST) == 0:
            waves = True
        else:
            waves = (tail[cls] & 0x80) == 0
        if waves != ((mask & 1) == 0):
            return False
    return True


def test_tables():
    check(sorted(T.CLASS_LUT) == list(range(16)),
          "0x5aa318 must be a permutation of the 16 nibbles")
    check(len(T.CLASS_FLAGS) == 16 and len(T.CLASS_TAIL) == 16,
          "0x5aa328 has 16 records")
    check(T.CLASS_FLAGS[0] == T.SOLID,
          "nibble 0 is the only solid class (0x42218f tests bit 0)")
    check(sum(1 for f in T.CLASS_FLAGS if f & T.SOLID) == 1,
          "exactly one class carries bit 0, so `test al, 1` names one class")
    check(T.CLASS_FLAGS[1] == T.WATER, "nibble 1 is open water")


def test_geometry_partition():
    p = geometry_partition(T.CLASS_LUT, T.CLASS_FLAGS)
    check(p["all"] == {0x01}, "all four corners solid -> the SOLID class")
    check(p["none"] == {0x02}, "no corner solid -> open WATER")
    check(p["one"] == {0x08}, "one corner solid -> 0x08, all four rotations")
    check(p["adjacent"] == {0x04}, "two adjacent corners -> 0x04")
    check(p["diagonal"] == {0x20}, "two diagonal corners -> 0x20, its own flag")
    check(p["three"] == {0x10}, "three corners solid -> 0x10")
    # ...and the group SIZES, which is what makes the partition exact rather
    # than merely consistent: 1 + 1 + 4 + 4 + 2 + 4 = 16.
    sizes = {}
    for mask in range(16):
        f = T.CLASS_FLAGS[T.CLASS_LUT[mask]]
        sizes[f] = sizes.get(f, 0) + 1
    check(sizes == {0x01: 1, 0x02: 1, 0x08: 4, 0x04: 4, 0x20: 2, 0x10: 4},
          "flag byte group sizes are 1/1/4/4/2/4, got %r" % sizes)


def test_wave_collapse():
    check(wave_collapse(T.CLASS_LUT, T.CLASS_FLAGS, T.CLASS_TAIL),
          "all 16 predicate cases must equal 'own cell is open sea'")
    # The same statement through the module's own helper, so a change to
    # `waves()` cannot pass this file while breaking the renderer.
    for mask in range(16):
        cls = T.CLASS_LUT[mask]
        check(T.waves(cls) == ((mask & 1) == 0),
              "waves(class %d) disagrees for corner mask %d" % (cls, mask))


def test_perturbations():
    """A reading that is wrong by one bit must break both predictions."""
    # Swap two entries of the permutation.
    lut = list(T.CLASS_LUT)
    lut[5], lut[6] = lut[6], lut[5]
    p = geometry_partition(lut, T.CLASS_FLAGS)
    check(any(len(v) > 1 for v in p.values()),
          "perturbing 0x5aa318 must scramble the geometry partition")
    check(not wave_collapse(lut, T.CLASS_FLAGS, T.CLASS_TAIL),
          "perturbing 0x5aa318 must break the wave collapse")
    # THE TWO PREDICTIONS ARE COMPLEMENTARY, AND NEITHER IS ENOUGH ALONE.
    # Relabel the corners by any symmetry of the square -- reverse the bit
    # order, or rotate it a quarter turn -- and the geometry partition does not
    # move at all, because a rotated square is still a square. It is the wave
    # collapse that pins WHICH bit is the cell's own corner, since the whole
    # collapse is "bit 0 of the mask". Asserted in both directions so nobody
    # later drops one test as redundant.
    rev = [T.CLASS_LUT[int('{:04b}'.format(m)[::-1], 2)] for m in range(16)]
    rot = [T.CLASS_LUT[((m << 1) | (m >> 3)) & 0xf] for m in range(16)]
    for name, alt in (("reversed", rev), ("rotated", rot)):
        p = geometry_partition(alt, T.CLASS_FLAGS)
        check(all(len(v) == 1 for v in p.values()),
              "a %s corner order leaves the partition intact -- it is a "
              "symmetry of the square" % name)
        check(not wave_collapse(alt, T.CLASS_FLAGS, T.CLASS_TAIL),
              "a %s corner order must break the wave collapse" % name)
    # Flip one bit of one tail byte.
    tail = list(T.CLASS_TAIL)
    tail[3] ^= 0x80
    check(not wave_collapse(T.CLASS_LUT, T.CLASS_FLAGS, tail),
          "flipping +13 bit 7 on one class must break the collapse")


def test_synthetic_grids():
    n = T.SIZE
    sea = [0] * (n * n)
    check(T.terrain_class(sea, 5, 5) == 1, "an all-sea world is class 1")
    check(not T.is_walkable(T.terrain_class(sea, 5, 5)),
          "open sea is not walkable")
    check(T.waves(T.terrain_class(sea, 5, 5)), "open sea waves")

    land = [100] * (n * n)
    check(T.terrain_class(land, 5, 5) == 0, "an all-land world is class 0")
    check(T.is_walkable(T.terrain_class(land, 5, 5)), "land is walkable")
    check(not T.waves(T.terrain_class(land, 5, 5)), "land does not wave")

    # A single land cell in an ocean. Its own quad is class 0 (all four
    # corners are within its own 3x3, so none of them is open sea) and so is
    # the quad one step back in each direction -- that is the BEACH, at
    # altitude 0.
    one = [0] * (n * n)
    one[64 * n + 64] = 100
    rel = T.relief_field(one)
    check(T.terrain_class(one, 64, 64, rel) == 0, "the land cell is walkable")
    check(T.terrain_class(one, 63, 63, rel) == 0,
          "the sea-level cell up-left of it is BEACH: its quad's four corners "
          "are (63,63),(63,64),(64,64),(64,63), all inside the land cell's 3x3")
    check(one[63 * n + 63] == 0, "...and that beach cell is at sea level")
    check(T.terrain_class(one, 62, 62, rel) != 0,
          "one cell further out is not walkable")
    check(not T.waves(T.terrain_class(one, 63, 63, rel)),
          "beach does not wave -- its own cell is not open sea")

    # The torus. Land at the corner must beach across the wrap.
    edge = [0] * (n * n)
    edge[0] = 100
    rel = T.relief_field(edge)
    check(T.terrain_class(edge, n - 1, n - 1, rel) == 0,
          "the beach wraps: (127,127)'s quad reaches (0,0)")


def test_census():
    files = sorted(glob.glob(os.path.join(HERE, "..", "gamedata", "levl*.dat")))
    if not files:
        print("  (no gamedata/levl*.dat -- census skipped)")
        return
    tot = {"land": 0, "walkable": 0, "shore": 0, "beach": 0}
    for p in files:
        c = T.census(p)
        # LAND IS A STRICT SUBSET OF WALKABLE, by construction: a land cell's
        # four quad corners all lie inside its own 3x3, so none of them can
        # have relief 0. Asserted per level because it is the invariant that
        # would break first if the corner offsets were wrong.
        check(c["walkable"] >= c["land"],
              "%s: walkable %d < land %d" % (os.path.basename(p),
                                             c["walkable"], c["land"]))
        for k in tot:
            tot[k] += c[k]
    n = T.SIZE * T.SIZE * len(files)
    land = 100.0 * tot["land"] / n
    walk = 100.0 * tot["walkable"] / n
    shore = 100.0 * tot["shore"] / n
    beach = 100.0 * tot["beach"] / max(1, tot["shore"])
    print("  %d levels: land %.2f%%  walkable %.2f%%  shore %.2f%%  "
          "beach %.1f%% of shore" % (len(files), land, walk, shore, beach))
    # water_class.py's own census over the same 67 files, so the two decoders
    # have to agree about what land and shore are.
    check(abs(land - 31.7) < 0.3, "land should be ~31.7%%, got %.2f" % land)
    check(abs(shore - 5.1) < 0.3, "shore should be ~5.1%%, got %.2f" % shore)
    # THE ANSWER TO THE OPEN QUESTION, as a number: the walkable set is bigger
    # than the land, and about half the shore ring is beach you can stand on.
    # Held out against the 22 readable expansion levels in
    # oldgamefiles/extracted/levluw (not committed): 52.6%.
    check(walk > land, "the walkable set must exceed the land")
    check(40.0 < beach < 70.0,
          "about half the shore should be walkable beach, got %.1f%%" % beach)


for fn in (test_tables, test_geometry_partition, test_wave_collapse,
           test_perturbations, test_synthetic_grids, test_census):
    print("[%s]" % fn.__name__)
    fn()

print("%d checks, %d failed" % (checks, len(fails)))
for f in fails:
    print("  FAIL: %s" % f)
sys.exit(1 if fails else 0)
