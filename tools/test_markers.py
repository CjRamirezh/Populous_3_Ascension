#!/usr/bin/env python3
"""Tests for the ground-marker half of tools/convert_landscape.py.

    tools/test_markers.py

Self-contained: every vector is built here, so a clean checkout passes with no
oldgamefiles/. The committed gamedata/landscape/marker_alpha.png is checked too
when it is present (it is in git, rule 3).

What is pinned (docs/formats/ground-markers.md):
  * the AL0 coding of a marker byte — HIGH nibble an AL0 colour block, LOW
    nibble a 4-bit opacity, byte 0 transparent (FUN_0042fb30) — becomes
    RGB white + A = (b & 15) * 17;
  * the block colour is pal0[AL0[(block*16 + 15) * 256 + 0]];
  * the converter finds the 256-dword "is this tile AL0-coded" table at VA
    0x005d2910 through the PE section headers, not at a guessed file offset.
"""

import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import convert_landscape as CL                                    # noqa: E402
from popdata import TEX_PAGE_W, TEX_PAGE_H, tile_origin, read_png  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
failed = 0
passed = 0


def check(cond, msg):
    global failed, passed
    if cond:
        passed += 1
    else:
        failed += 1
        print("  FAIL:", msg)


# --- the alpha strip -------------------------------------------------------------
page = bytearray(TEX_PAGE_W * TEX_PAGE_H)
# Tile 15: block 2 at a known opacity ramp across x; one texel is index 0.
ox, oy = tile_origin(15)
for y in range(32):
    for x in range(32):
        page[(oy + y) * TEX_PAGE_W + ox + x] = 0x20 | (x // 4)    # 0x20..0x27
page[oy * TEX_PAGE_W + ox] = 0                                   # transparent
# Tile 5: a texel whose LOW nibble is 0 but byte is not 0 — opacity 0 too.
ox5, oy5 = tile_origin(5)
page[oy5 * TEX_PAGE_W + ox5] = 0x20
page[oy5 * TEX_PAGE_W + ox5 + 1] = 0x2f
w, h, rgba, slots = CL.marker_alpha_strip(bytes(page), [5, 15])
check((w, h) == (32, 64), "the strip is 32 wide and 32 per tile (got %dx%d)" % (w, h))


def px(layer, x, y):
    o = ((layer * 32 + y) * w + x) * 4
    return tuple(rgba[o:o + 4])


check(px(1, 0, 0) == (255, 255, 255, 0), "byte 0 is fully transparent")
check(px(1, 4, 1) == (255, 255, 255, 1 * 17), "0x21 is opacity 1/15 -> 17")
check(px(1, 31, 5) == (255, 255, 255, 7 * 17), "0x27 is opacity 7/15 -> 119")
check(px(0, 0, 0)[3] == 0, "a nonzero byte with a zero low nibble is transparent")
check(px(0, 1, 0)[3] == 255, "low nibble 15 is opaque")
check(all(px(L, x, y)[:3] == (255, 255, 255)
          for L in (0, 1) for y in range(32) for x in range(32)),
      "RGB is white everywhere — the colour comes from the theme")
check(slots[15] == [2], "tile 15's visible texels use AL0 block 2 (got %s)" % slots[15])

# --- the block colour --------------------------------------------------------------
al0 = bytearray(65536)
al0[(2 * 16 + 15) * 256 + 0] = 129
al0[(2 * 16 + 14) * 256 + 0] = 7            # the neighbouring level: must NOT be read
al0[(2 * 16 + 15) * 256 + 1] = 9            # another background: must NOT be read
pal = [(i, i, i) for i in range(256)]
pal[129] = (229, 220, 214)
check(CL.al0_block_colour(bytes(al0), pal, 2) == [229, 220, 214],
      "block 2's colour is pal0[AL0[(2*16+15)*256 + 0]]")

# --- the exe table, through a minimal PE -------------------------------------------
# One section at RVA 0x1d2000 holding the table at VA 0x5d2910 (base 0x400000).
base, rva, raw_ptr = 0x400000, 0x1d2000, 0x400
sec_size = 0x1000
pe = bytearray(raw_ptr + sec_size)
pe[0:2] = b"MZ"
e_lfanew = 0x80
struct.pack_into("<I", pe, 0x3c, e_lfanew)
pe[e_lfanew:e_lfanew + 4] = b"PE\0\0"
struct.pack_into("<H", pe, e_lfanew + 6, 1)          # one section
struct.pack_into("<H", pe, e_lfanew + 20, 0xe0)      # optional header size
struct.pack_into("<I", pe, e_lfanew + 52, base)      # ImageBase
sec = e_lfanew + 24 + 0xe0
pe[sec:sec + 8] = b".data\0\0\0"
struct.pack_into("<IIII", pe, sec + 8, sec_size, rva, sec_size, raw_ptr)
tab = raw_ptr + (CL.ALPHA_TABLE_VA - base - rva)
for t in (0, 7, 15, 48, 242):
    struct.pack_into("<I", pe, tab + 4 * t, 1)
tmp = os.path.join(HERE, "..", ".test_markers_pe.bin")
with open(tmp, "wb") as f:
    f.write(pe)
try:
    got = CL.alpha_coded_tiles(tmp)
finally:
    os.remove(tmp)
check(got == [0, 7, 15, 48, 242], "the coded-tile table is read at its VA (got %s)" % got)
check(CL.alpha_coded_tiles(os.path.join(HERE, "no-such.exe")) is None,
      "no exe -> None, and the converter skips the cross-check")

# --- the committed asset -------------------------------------------------------------
strip = os.path.join(HERE, "..", "gamedata", "landscape", "marker_alpha.png")
if os.path.exists(strip):
    sw, sh, data = read_png(strip)
    check((sw, sh) == (32, 32 * len(CL.MARKER_TILES)),
          "marker_alpha.png holds every MARKER_TILES tile (%dx%d)" % (sw, sh))
    fill = CL.MARKER_TILES.index(15)
    alphas = [data[((fill * 32 + y) * sw + x) * 4 + 3] for y in range(32) for x in range(32)]
    check(set(alphas) <= {5 * 17, 6 * 17, 7 * 17},
          "the plain fill's opacity is 5..7 of 15 (got %s)" % sorted(set(alphas)))
    mean = sum(alphas) / len(alphas) / 255.0
    check(abs(mean - 0.418) < 0.01, "and averages ~0.418, the footage's 0.40 (got %.3f)" % mean)
else:
    print("  skip: gamedata/landscape/marker_alpha.png not converted")

print("%d passed, %d failed" % (passed, failed))
sys.exit(1 if failed else 0)
