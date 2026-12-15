#!/usr/bin/env python3
"""Convert the shared landscape/object texture page into Godot-ready atlases.

    tools/convert_landscape.py <extracted-game-dir> [out-dir]

Reads data/BL320-<x>.DAT (one 256x1024 page of 256 tiles of 32x32) and pairs it
with data/pal0-<x>.dat. 35 of the 36 BL320 files are byte-identical — the 36
"landscape types" are ONE texture page plus 36 palettes — so this emits one
RGBA atlas per selected theme rather than 36 large distinct textures.

Writes into gamedata/landscape/:
  terrain_<x>.png   gutter-padded RGBA atlas, 8x32 cells of 34x34 (alpha 0
                    where the stored index is 0)
  terrain.json      tile grid metadata + which tiles recolour per theme
  fade_<x>.png      the 64-level shade LUT rendered as a 256x64 strip, for
                    reference only — the shader should reproduce the curve
  fadeidx_<x>.png   the same table as raw palette INDICES (R = G = B), for the
                    overview's ground-tile cache (fog remaps indices)
  ghostidx_<x>.png  data/ghost0-<x>.dat, 256x256 8-bit greyscale: row = the
                    drawn (source) index, column = the index under it, value =
                    ghost[src][dst] (popTB's flag-8 blend, 34% over 66%, used
                    by the popTB-look overview's Ghost Army marks)
  preview_landscape.png  contact sheet: ground tiles under several palettes

Look at preview_landscape.png before trusting the result. Index 0 must come out
transparent; the overlay/decal tiles depend on it.
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from popdata import (TEX_COLS, TEX_ROWS, TEX_TILE, TEX_PAGE_W, TEX_PAGE_H,  # noqa: E402
                     level_themes, load_palette, load_texture_page,
                     texture_atlas_rgba, tile_origin, write_png)

# Which themes to emit: every one a SHIPPED LEVEL asks for, read from the level
# headers by popdata.level_themes (byte +96 of levl####.hdr — the theme decode,
# docs/formats/level-dat.md). Derived rather than hardcoded so the list cannot
# drift from what the game requests; converting fewer silently drops those
# levels to the vertex-colour fallback material.
#
# EXTRA_THEMES are kept regardless: "0" is the nominal default and the theme the
# project rendered everything with before the decode, "z" is a late world, and
# "e" was converted by earlier work. "g" is the one BL320 page that differs from
# the other 35, so it is worth keeping even if no campaign level uses it.
EXTRA_THEMES = ["0", "e", "g", "z"]

# Only these atlas rows are drawn from palette indices < 128, the region that
# differs between pal0-* files. Everything else (buildings, props, water,
# emblems) sits in the shared 128-255 range and looks identical in every world.
THEME_COLOURED_ROWS = [0, 6, 8]
GUTTER = 1


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    game = sys.argv[1]
    out = sys.argv[2] if len(sys.argv) > 2 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "..", "gamedata")
    out = os.path.abspath(out)
    dest = os.path.join(out, "landscape")
    os.makedirs(dest, exist_ok=True)
    data = os.path.join(game, "data")

    themes = sys.argv[3:] or level_themes(game, EXTRA_THEMES, also=(out,))
    emitted = []
    for t in themes:
        page_path = os.path.join(data, "BL320-%s.DAT" % t.upper())
        pal_path = os.path.join(data, "pal0-%s.dat" % t.lower())
        if not os.path.exists(page_path):
            page_path = os.path.join(data, "bl320-%s.dat" % t.lower())
        if not (os.path.exists(page_path) and os.path.exists(pal_path)):
            print("skip theme %s: missing %s or %s" % (t, page_path, pal_path))
            continue
        page = load_texture_page(page_path)
        pal = load_palette(pal_path)
        w, h, rgba, cell = texture_atlas_rgba(page, pal, gutter=GUTTER)
        rgba = bytearray(rgba)
        # texture_atlas_rgba writes alpha 255 everywhere; index 0 is the
        # transparency key on this page, so punch it back out.
        holes = _punch_index0(page, rgba, w, cell)
        p = os.path.join(dest, "terrain_%s.png" % t.lower())
        write_png(p, w, h, rgba)
        emitted.append(t.lower())
        print("terrain_%s.png: %dx%d, %d cells of %d, %d transparent texels"
              % (t.lower(), w, h, TEX_COLS * TEX_ROWS, cell, holes))

        fade_path = os.path.join(data, "fade0-%s.dat" % t.lower())
        if os.path.exists(fade_path):
            _write_fade(fade_path, pal, os.path.join(dest, "fade_%s.png" % t.lower()))
        ghost_path = os.path.join(data, "ghost0-%s.dat" % t.lower())
        if os.path.exists(ghost_path):
            _write_ghost(ghost_path, os.path.join(dest, "ghostidx_%s.png" % t.lower()))

    with open(os.path.join(dest, "terrain.json"), "w") as f:
        json.dump({
            "source": "BL320-*.DAT",
            "page": [TEX_PAGE_W, TEX_PAGE_H],
            "tile": TEX_TILE,
            "grid": [TEX_COLS, TEX_ROWS],
            "gutter": GUTTER,
            "cell": TEX_TILE + 2 * GUTTER,
            "tile_count": TEX_COLS * TEX_ROWS,
            "themes": emitted,
            "theme_coloured_rows": THEME_COLOURED_ROWS,
            "theme_coloured_tiles": [r * TEX_COLS + c
                                     for r in THEME_COLOURED_ROWS
                                     for c in range(TEX_COLS)],
            "transparent_index": 0,
            "note": ("Tile n lives at cell (n%8, n//8). Only the rows listed in "
                     "theme_coloured_rows recolour with the world palette; every "
                     "building/prop tile uses shared palette entries 128-255."),
        }, f, indent=1)
    print("terrain.json: %d themes, %d tiles" % (len(emitted), TEX_COLS * TEX_ROWS))

    _write_water(data, dest)
    _write_lava(data, dest)
    for t in themes:
        _write_disp(data, dest, t.lower())
    _write_markers(game, dest)
    _preview(game, dest, themes)
    return 0


# --- THE GROUND MARKERS: BL320's alpha-coded tiles ---------------------------
#
# Fifty-eight BL320 tiles are NOT colour art, and every reading of them as
# palette indices (an "olive band with a dark rim", "the wrong art, it should be
# chalk") was a reading of the wrong encoding. D3DPopTB.exe's tile loader
# FUN_004b6e60 walks a 256-entry dword table at 0x005d2910 alongside the page;
# for a flagged tile it hands FUN_0042f640 the AL0 table (0x0087f000) and the
# blit FUN_0042fb30 converts each byte b as
#
#     a   = (b == key) ? 0 : b & 15            ; key 0 here
#     rgb = a ? palette[AL0[(b | 15) * 256 + 0]] : 0
#     out = rgb >> (8 - bits) ... | a >> (4 - alpha_bits) << alpha_shift
#
# i.e. the HIGH nibble picks an AL0 colour block and the LOW nibble is a 4-bit
# opacity. Every marker tile we need uses block 2 (AL0's near-white target,
# (229,220,214) under most themes) at opacity 0..7 — so the art is an ALPHA
# MASK and the colour is per theme. That is what this emits: one strip of the
# marker tiles with RGB white and A = (b & 15) * 17 (a 4-bit alpha expanded the
# way hardware expands it), plus each theme's AL0 block colours.
#
# INFERRED, not decoded: the surface's alpha depth. The blit shifts by
# (4 - alpha_bits), so a 4-bit-alpha format (A4R4G4B4) reproduces b & 15
# exactly; the format itself is chosen at runtime from the device's
# enumeration (DAT_00afc2f4 + 0x1da8). RGB is likewise left at 8 bits here,
# where a 4444 surface would keep 4.

# The marching-squares sets FUN_00474ba0 can ask for (docs/formats/
# ground-markers.md): style 0x1000 -> row 0, 0x80/0x400 -> row 6 (and 0x100,
# remapped to row 6 and tinted by the D3D build), plus the anchor arrow 0xf2.
# Ids 0..7 are the case pieces, 15 the plain fill.
MARKER_SET_IDS = [0, 1, 2, 3, 4, 5, 6, 7, 15]
# The drag band's EDGE LAYER (display-list opcode 0x1c, arm 0x46b745; ground-
# markers.md 12.8): tile 23 for the side strips ([0xd1c008] = 0x17), tile 31
# for the corner squares (0x1f). Appended, so the earlier layers keep their
# indices.
DRAG_EDGE_TILES = [23, 31]
MARKER_TILES = MARKER_SET_IDS + [i + 0x30 for i in MARKER_SET_IDS] + [0xf2] + DRAG_EDGE_TILES
ALPHA_TABLE_VA = 0x005d2910
AL0_FULL_LEVEL = 15        # (b | 15): the block's full-strength row


def alpha_coded_tiles(exe_path):
    """The tile ids D3DPopTB.exe converts through AL0, read from its own table
    at 0x005d2910 (256 dwords, nonzero = coded). None if the exe is absent."""
    if not os.path.exists(exe_path):
        return None
    import struct
    d = open(exe_path, "rb").read()
    pe = struct.unpack_from("<I", d, 0x3c)[0]
    nsec = struct.unpack_from("<H", d, pe + 6)[0]
    opt = struct.unpack_from("<H", d, pe + 20)[0]
    base = struct.unpack_from("<I", d, pe + 52)[0]
    sec = pe + 24 + opt
    for i in range(nsec):
        o = sec + i * 40
        vsz, va, rsz, raw = struct.unpack_from("<IIII", d, o + 8)
        lo = base + va
        if lo <= ALPHA_TABLE_VA < lo + max(vsz, rsz):
            off = raw + ALPHA_TABLE_VA - lo
            vals = struct.unpack_from("<256I", d, off)
            return [t for t, v in enumerate(vals) if v]
    return None


def marker_alpha_strip(page, tiles):
    """The tiles as a vertical RGBA strip (32 wide, 32 per tile): RGB white,
    A = (byte & 15) * 17. Returns (width, height, rgba, slots) where slots maps
    tile id -> the set of AL0 blocks (high nibbles) its visible texels use."""
    w, h = TEX_TILE, TEX_TILE * len(tiles)
    buf = bytearray(w * h * 4)
    slots = {}
    for li, t in enumerate(tiles):
        ox, oy = tile_origin(t)
        used = set()
        for y in range(TEX_TILE):
            for x in range(TEX_TILE):
                b = page[(oy + y) * TEX_PAGE_W + ox + x]
                a = 0 if b == 0 else (b & 15)
                if a:
                    used.add(b >> 4)
                o = ((li * TEX_TILE + y) * w + x) * 4
                buf[o:o + 4] = bytes((255, 255, 255, a * 17))
        slots[t] = sorted(used)
    return w, h, bytes(buf), slots


def al0_block_colour(al0, pal, block):
    """AL0 block `block` at full strength over background 0 — the colour the
    loader writes for every texel whose high nibble is `block`."""
    return list(pal[al0[(block * 16 + AL0_FULL_LEVEL) * 256 + 0]])


def _write_markers(game, dest):
    data = os.path.join(game, "data")
    page = None
    for t in ("0", "c", "1"):
        p = os.path.join(data, "BL320-%s.DAT" % t.upper())
        if os.path.exists(p):
            page = load_texture_page(p)
            break
    if page is None:
        print("no BL320 page — skipping ground markers")
        return
    coded = alpha_coded_tiles(os.path.join(game, "D3DPopTB.exe"))
    if coded is not None:
        missing = [t for t in MARKER_TILES if t not in coded]
        if missing:
            raise SystemExit("marker tiles %s are not alpha-coded in the exe's "
                             "table — the decode does not hold" % missing)
    w, h, rgba, slots = marker_alpha_strip(page, MARKER_TILES)
    blocks = sorted({s for v in slots.values() for s in v})
    write_png(os.path.join(dest, "marker_alpha.png"), w, h, rgba)
    colours = {}
    for f in sorted(os.listdir(data)):
        if not (f.lower().startswith("al0-") and f.lower().endswith(".dat")):
            continue
        th = f[4:-4].lower()
        pp = os.path.join(data, "pal0-%s.dat" % th)
        if not os.path.exists(pp):
            continue
        al0 = open(os.path.join(data, f), "rb").read()
        pal = load_palette(pp)
        colours[th] = {str(b): al0_block_colour(al0, pal, b) for b in (0, 2)}
    with open(os.path.join(dest, "markers.json"), "w") as f:
        json.dump({
            "source": ("BL320 alpha-coded tiles (D3DPopTB.exe table 0x005d2910, "
                       "blit FUN_0042fb30) + AL0-<x>.DAT/pal0-<x>.dat"),
            "strip": "marker_alpha.png: 32 wide, tile i at rows 32*i..32*i+31",
            "tiles": MARKER_TILES,
            "alpha": "(byte & 15) * 17, RGB white; colour per theme below",
            "blocks": {str(t): slots[t] for t in MARKER_TILES},
            "alpha_coded_tiles": coded,
            "colours": colours,
            "blocked_modulate": [255, 32, 32],
            "note": ("colours[theme][block] = pal0[AL0[(block*16+15)*256]]; "
                     "every marker tile uses block %s" % blocks),
        }, f, indent=1)
    print("marker_alpha.png: %d tiles (blocks %s); markers.json: %d themes; "
          "exe table %s" % (len(MARKER_TILES), blocks, len(colours),
                            "read (%d coded tiles)" % len(coded)
                            if coded is not None else "ABSENT"))


def _punch_index0(page, rgba, atlas_w, cell):
    """Set alpha 0 wherever the source index is 0, gutter included."""
    n = 0
    for t in range(TEX_COLS * TEX_ROWS):
        ox, oy = tile_origin(t)
        cx0, cy0 = (t % TEX_COLS) * cell, (t // TEX_COLS) * cell
        for cy in range(cell):
            ty = (cy - GUTTER) % TEX_TILE
            src = (oy + ty) * TEX_PAGE_W + ox
            dst = ((cy0 + cy) * atlas_w + cx0) * 4
            for cx in range(cell):
                tx = (cx - GUTTER) % TEX_TILE
                if page[src + tx] == 0:
                    rgba[dst + cx * 4 + 3] = 0
                    n += 1
    return n


def _write_fade(path, pal, dest):
    """fade0-*.dat as a 256x64 strip: column = palette entry, row = light level.
    Row 32 is the exact identity, so the middle row must reproduce the palette."""
    d = open(path, "rb").read()
    W, H = 256, 64
    buf = bytearray(W * H * 4)
    for lvl in range(H):
        for c in range(W):
            r, g, b = pal[d[lvl * 256 + c]]
            o = (lvl * W + c) * 4
            buf[o:o + 4] = bytes((r, g, b, 255))
    write_png(dest, W, H, buf)
    # The RAW table as well: fade0[row][col] -> palette INDEX (R = G = B = the
    # index). The overview's ground-tile cache runs fog through it as an INDEX
    # remap (popTB 0x488cb0: out = fade0[F][idx]) before the shader shades the
    # result through the same table again, so the colour strip above cannot
    # stand in for it.
    idx = bytearray(W * H * 4)
    for lvl in range(H):
        for c in range(W):
            v = d[lvl * 256 + c]
            o = (lvl * W + c) * 4
            idx[o:o + 4] = bytes((v, v, v, 255))
    write_png(os.path.join(os.path.dirname(dest),
                           os.path.basename(dest).replace("fade_", "fadeidx_")),
              W, H, idx)


def _write_ghost(path, dest):
    """data/ghost0-<x>.dat (65536 bytes, ghost[src << 8 | dst]) as a 256x256
    8-bit greyscale PNG, row src, column dst, value the result index. popTB's
    rect fill and sprite blit apply it as dst = T[(colour << 8) | dst] under
    primitive flag 8 (0x51886e..0x51889a; docs/engine/decodes/overview_d3d.md
    6.4)."""
    import struct
    import zlib
    d = open(path, "rb").read()
    if len(d) != 65536:
        raise SystemExit("%s: unexpected size %d" % (path, len(d)))
    raw = bytearray()
    for y in range(256):
        raw.append(0)
        raw += d[y * 256:(y + 1) * 256]

    def chunk(tag, data):
        c = tag + data
        return struct.pack(">I", len(data)) + c + struct.pack(">I", zlib.crc32(c) & 0xFFFFFFFF)

    png = b"\x89PNG\r\n\x1a\n"
    png += chunk(b"IHDR", struct.pack(">IIBBBBB", 256, 256, 8, 0, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(bytes(raw), 9))
    png += chunk(b"IEND", b"")
    with open(dest, "wb") as f:
        f.write(png)


def _write_disp(data, dest, theme):
    """data/disp0-<x>.dat -> disp0_<x>.png, the ground's GRAIN.

    256x256 SIGNED int8 (the engine loads it with movsx throughout). This is the
    original's actual ground detail — the 3D tile builder composes each cell's
    texture from bigf0 + disp0 + cliff0 and touches no BL320 texture page at all,
    so our grass/dirt tiles were only ever a substitute for this
    (docs/formats/landscape.md).

    The engine gives each cell a 32x32 window at ((cx & 7)*32, (cy & 7)*32), i.e.
    disp0 repeats every 8 cells, and perturbs BOTH bigf0 axes per texel:

        row = V + ((clamp(3V - 64, 320, 1024) * disp) >> 10)
        col = clamp(L + ((disp_diagonal - disp) >> 2), 0, 255)

    THE FILE IS TWO'S COMPLEMENT, not +128 biased. Measured on the raw bytes,
    five ways, 2026-07-30:

      * disp0-0 dithers between five levels {25,76,127,179,230}. Under two's
        complement those order as -77,-26,25,76,127 — evenly spaced by exactly
        51 — and the neighbour-pair census puts all four ADJACENT-level pairs
        at the top (3252..4680 occurrences) with the counts falling
        monotonically as the level gap widens (1399, 1131, 780, 490, 284, 122).
        Under a +128 reading the single commonest cross-pair (raw 25 next to
        raw 230) would be the two EXTREME levels sitting side by side, which no
        dither does.
      * Neighbour differences: fraction |dx| > 128 is 0.43% two's complement vs
        17.9% biased on disp0-c, and 0.00% vs 9.5% on disp0-o. A biased reading
        manufactures a 256-wide jump at every zero crossing.
      * disp0-a's histogram is bimodal at 0x00 and 0xFF and hollow in the
        middle — a signed field centred on zero, which is what movsx expects.

    So convert to a +128 BIAS here, and the shader's `r*255 - 128` becomes
    correct. Doing the bias at conversion time (rather than folding the wrap
    into the shader) is what makes MIPMAPS right too: Godot averages the stored
    bytes, and averaging biased bytes is the same as averaging signed values,
    while averaging two's-complement bytes averages across the wrap.

    GREEN carries the field shifted by ONE LATTICE STEP — `disp[y+2][x+2]` — so
    the shader can form the engine's diagonal term as `g - r`. Baked rather than
    taken as a second shader tap: sampling it as `texture(uv + k) - texture(uv)`
    only works at mip 0, because at mip m a fixed UV offset is 2^-m texels, so
    linear filtering scales the difference by 2^-m on top of the mip's own
    smoothing. Measured on disp0-c the term falls 8.60 -> 4.53 -> 2.38 -> 1.08
    light units over mips 0..3 — the ground's relief lighting evaporates with
    distance. A baked channel mip-filters like any other signal.

    TWO texels, not one, and a SHIFT, not a difference. Both were wrong here
    until 2026-07-30, and both were settled by reading the tile builder at
    0x4beb90 in D3DPopTB.exe rather than by inference:

        4beb9d  movb  (%edi), %al      ; read source
        4beb9f  incl  %esi             ; dest += 1
        4beba0  addl  $0x2, %edi       ; SOURCE += 2   <- stride-2 lattice
        ...     x16, then a 17th column; row advance 0x1e0 (+32 read = 512)
        4bec2f  movsbl (%esi), %ebp    ; disp
        4bec52  movsbl 0x12(%esi), %eax; diagonal, +18 = one 17-wide row + 1
        4bec56  subl  %ebp, %eax       ; diag - disp
        4bec5c  sarl  $0x2, %eax       ; >> 2

    The engine copies a 17x17 grid taking every OTHER texel, so one grid step is
    two raw texels and the diagonal is (x+2, y+2). It also reads 16 samples per
    cell, not 32. Storing the difference rather than the shift also clipped:
    |diag| > 127 for 4.56% of disp0-c at the correct offset (2.19% on disp0-u,
    7.80% on disp0-0).

    Emitted per theme because disp0 IS per theme — disp0-0 is dithered to
    a handful of levels while others use the full range.
    """
    src = os.path.join(data, "disp0-%s.dat" % theme)
    if not os.path.exists(src):
        return
    d = open(src, "rb").read()
    if len(d) != 256 * 256:
        print("skip disp0-%s: %d bytes, expected 65536" % (theme, len(d)))
        return

    def sv(i):
        b = d[i]
        return b - 256 if b >= 128 else b

    buf = bytearray(256 * 256 * 4)
    for y in range(256):
        for x in range(256):
            i = y * 256 + x
            v = sv(i) + 128                          # signed -> +128 biased
            # GREEN is the field SHIFTED by one lattice step, not the difference
            # itself. The shader subtracts to get the engine's diagonal term.
            # Storing the difference loses data: two int8s span +-255, which
            # does not fit in a byte, and 4.6% of disp0-c would clip.  A shift
            # is lossless, and still mip-correct — box filtering is linear and
            # shift-invariant, so avg(shift(A)) - avg(A) == avg(shift(A) - A).
            g = sv(((y + 2) & 255) * 256 + ((x + 2) & 255)) + 128
            buf[i * 4:i * 4 + 4] = bytes((v, g, v, 255))
    write_png(os.path.join(dest, "disp0_%s.png" % theme), 256, 256, bytes(buf))


def _write_water(data, dest):
    """data/watdisp.dat -> water_disp.png, a 256x256 height field.

    65,536 bytes of values 6..248 centred around 112-120: a smooth Perlin-like
    blob field (docs/formats/landscape.md). It is the original's water surface
    displacement, and it wraps, so it drives an animated normal directly.
    Emitted as greyscale-in-RGBA; the shader only reads .r.
    """
    src = os.path.join(data, "watdisp.dat")
    if not os.path.exists(src):
        print("no watdisp.dat — skipping water displacement")
        return
    d = open(src, "rb").read()
    if len(d) != 256 * 256:
        print("watdisp.dat: unexpected size %d" % len(d))
        return
    buf = bytearray(256 * 256 * 4)
    for i, v in enumerate(d):
        buf[i * 4:i * 4 + 4] = bytes((v, v, v, 255))
    write_png(os.path.join(dest, "water_disp.png"), 256, 256, bytes(buf))
    print("water_disp.png: 256x256 displacement field (range %d..%d)"
          % (min(d), max(d)))


# --- THE LAVA CRUST: data/alavaa.dat -----------------------------------------
#
# DECODED 2026-10-20 (docs/formats/landscape.md "alavaa.dat"). The engine
# addresses alavaa as a 256-byte-stride image, 256 x 512, eight 128x128 PHASE
# tiles at (col = T & 1, row = (T >> 1) & 3), T = the turn counter [0x89d184]
# (popTB [0x88571c]); each tile is EXACTLY a 2x2 repeat of a 64x64 pattern
# (one 32-texel cell per quarter: the source offset carries 32 texels per odd
# cell x / odd cell y). Each byte is an AL0 CODE, not a colour: high nibble 15
# (AL0 block 15 = the fade-to-black block), low nibble the opacity 0..15 — the
# software span 0x981478 blends AL0[texel][dst]. So the crust is BLACK at
# alpha (b & 15)/15, emitted as RGBA (0,0,0,(b & 15) * 17).
#
# The D3D build NEVER draws it: its pass goes through [0x74a340], which both
# writers (0x41ec06, 0x46e030) point at 0x472d80, a bare `ret`. This asset is
# therefore the SOFTWARE build's look (popTB.exe, [0x686898] = 0x97c000) and
# must stay off in --gfx preset=faithful.
LAVA_W, LAVA_H, LAVA_TILE, LAVA_PERIOD = 256, 512, 128, 64


def lava_layout_ok(d):
    """The prediction the file never states: every phase tile is exactly
    2x2-periodic at 64 texels under the 256-stride reading. Returns the list
    of (row, col) tiles that fail."""
    bad = []
    for r in range(LAVA_H // LAVA_TILE):
        for c in range(LAVA_W // LAVA_TILE):
            for y in range(LAVA_TILE):
                row = (r * LAVA_TILE + y) * LAVA_W + c * LAVA_TILE
                yy = (r * LAVA_TILE + (y + LAVA_PERIOD) % LAVA_TILE) * LAVA_W \
                    + c * LAVA_TILE
                a = d[row:row + LAVA_TILE]
                if a[:LAVA_PERIOD] != a[LAVA_PERIOD:] or a != d[yy:yy + LAVA_TILE]:
                    bad.append((r, c))
                    break
    return bad


def _write_lava(data, dest):
    src = os.path.join(data, "alavaa.dat")
    if not os.path.exists(src):
        print("no alavaa.dat — skipping the lava crust")
        return
    d = open(src, "rb").read()
    if len(d) != LAVA_W * LAVA_H:
        raise SystemExit("alavaa.dat: unexpected size %d" % len(d))
    bad = lava_layout_ok(d)
    if bad:
        raise SystemExit("alavaa.dat: phase tiles %s are not 2x2-periodic at "
                         "64 — the 256-stride layout decode does not hold" % bad)
    hi = sorted({b >> 4 for b in d if b & 15})
    if hi != [15]:
        raise SystemExit("alavaa.dat: coded texels use AL0 blocks %s, expected "
                         "only 15" % hi)
    buf = bytearray(LAVA_W * LAVA_H * 4)
    for i, b in enumerate(d):
        buf[i * 4 + 3] = (b & 15) * 17
    write_png(os.path.join(dest, "lava_alpha.png"), LAVA_W, LAVA_H, bytes(buf))
    with open(os.path.join(dest, "lava.json"), "w") as f:
        json.dump({
            "source": "data/alavaa.dat (D3DPopTB 0x4683c8, popTB 0x46b3d3)",
            "size": [LAVA_W, LAVA_H],
            "phase_tile": LAVA_TILE,
            "phase_origin": "tile (T & 1, (T >> 1) & 3) * 128, T = turn counter",
            "cell_texels": 32,
            "cell_offset": "+32 texels for odd cell x (cols) / odd cell y (rows)",
            "uv_base": 32,
            "wobble_amp": 8,
            "wobble": "per VERTEX, 16.16 texels: u += 32 + 8*SIN[(256*cx + 32*(T&63)) & 0x7ff], "
                      "v += 32 + 8*COS[(256*cy + 32*(T&63)) & 0x7ff]; cx, cy = "
                      "the vertex's cell corner; SIN = trunc(sin * 65536)/65536 over 2048",
            "threshold": "quad flag 0x40000: any corner burn byte +0xA > 0xAA",
            "rgb": [0, 0, 0],
            "alpha": "(byte & 15) * 17 — AL0 block 15 (black) at that opacity",
            "d3d": "NOT DRAWN — [0x74a340] = 0x472d80 (ret); software build only",
        }, f, indent=1)
    print("lava_alpha.png: 256x512, 8 phase tiles verified 2x2-periodic; "
          "mean alpha %.3f" % (sum(b & 15 for b in d) / 15.0 / len(d)))


def _preview(game, dest, themes, scale=3):
    """Ground tiles (atlas rows 0/6/8) under each theme palette, 3x, so a wrong
    palette pairing is obvious at a glance."""
    data = os.path.join(game, "data")
    page = None
    for t in ("0", "g"):
        p = os.path.join(data, "BL320-%s.DAT" % t.upper())
        if os.path.exists(p):
            page = load_texture_page(p)
            break
    if page is None:
        return
    rows = [r for r in THEME_COLOURED_ROWS]
    band_h = len(rows) * TEX_TILE
    pals = []
    for t in themes:
        pp = os.path.join(data, "pal0-%s.dat" % t.lower())
        if os.path.exists(pp):
            pals.append((t.lower(), load_palette(pp)))
    if not pals:
        return
    W = TEX_COLS * TEX_TILE * scale
    H = band_h * len(pals) * scale
    buf = bytearray(W * H * 4)
    for pi, (_, pal) in enumerate(pals):
        for ri, r in enumerate(rows):
            for y in range(TEX_TILE):
                sy = r * TEX_TILE + y
                for x in range(TEX_COLS * TEX_TILE):
                    cr, cg, cb = pal[page[sy * TEX_PAGE_W + x]]
                    oy = (pi * band_h + ri * TEX_TILE + y) * scale
                    for dy in range(scale):
                        base = ((oy + dy) * W + x * scale) * 4
                        for dx in range(scale):
                            buf[base + dx * 4:base + dx * 4 + 4] = bytes((cr, cg, cb, 255))
    p = os.path.join(dest, "preview_landscape.png")
    write_png(p, W, H, buf)
    print("preview: %s (ground rows %s under %s)"
          % (p, rows, ", ".join(t for t, _ in pals)))


if __name__ == "__main__":
    sys.exit(main())
