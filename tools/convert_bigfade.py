#!/usr/bin/env python3
"""Convert bigf0-<x>.dat — the landscape's own colour texture.

    tools/convert_bigfade.py <extracted-game-dir> [out-dir]

`bigf0` is NOT a lookup table built from the palette; it is authored art
(docs/formats/landscape.md): 1,152 rows (V) x 256 columns (U) of palette
indices, where

    V = terrain altitude + 140   (row 140 = sea level, the painted beach
                                  line; rows 0..139 are the sub-sea blues,
                                  row 0 the water-surface shimmer ramp)
    U = light, 0 fully lit .. 255 black; the engine samples U=64 for flat
        ground, +/-16 for slope shading, -16 (brighter) on cliff faces.

This is the source of the ground COLOUR the terrain shader has been
approximating with a hand-tuned ramp since the early sessions. Two outputs
per theme:

    bigfade_<x>.png   256x1152 RGBA. RGB is the resolved colour (U across,
                      V down). ALPHA is the RAW PALETTE INDEX, and it is not
                      decoration: the engine's third ground stage, `cliff0`,
                      remaps that index BEFORE the palette resolves it
                      (tools/convert_cliff.py), so a renderer holding only the
                      colour cannot apply it. Carrying it here costs about 500
                      bytes per theme — the two channels are perfectly
                      correlated, so zlib pays almost nothing (measured on
                      theme c: 121,700 -> 122,223). A separate index file would
                      have cost 120 KB per theme.
    bigramp_<x>.png   1x1024 RGB, the flat-lit (U=64) colour for every
                      Populous altitude 0..1023 — what the mesh's vertex
                      colours want

Also writes preview_bigfade.png: the full texture beside its ramp. LOOK at
it — a wrong palette or a transposed axis still produces a plausible image.
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from popdata import load_palette, write_png  # noqa: E402

BIGF_W = 256           # U: light, 0 = lit .. 255 = black
BIGF_H = 1152          # V: altitude + SEA_ROW
SEA_ROW = 140          # V of sea level; the beach line is painted here
FLAT_U = 64            # the engine's flat-ground light column
MAX_ALT = 1024         # Populous altitude range, matches sim/World.gd

# The MINIMAP's own row bases into the same table (popTB.exe 0x0042bff0).
# Open sea samples `LUT[alt*0x100 + 0x7840]` — row alt + 0x78, column 0x40 —
# and land `LUT[min(alt + 0x8c, 0x47f)*0x100 + light]`. Note the land base is
# SEA_ROW, the same 140 the terrain uses, while the sea base is its own 120
# (the terrain's open-sea row is 75); and 0x47f = 1151 is the table's last row,
# which is how a 1152-row file identifies itself as this LUT.
MINIMAP_SEA_ROW = 0x78     # 120
MINIMAP_LAND_ROW = 0x8c    # 140, == SEA_ROW
MINIMAP_MAX_ROW = 0x47f    # 1151, the clamp on the land branch

THEMES = "0123456789abcdefghijklmnopqrstuvwxyz"


def convert_theme(game, out, theme):
    src = os.path.join(game, "data", "bigf0-%s.dat" % theme)
    pal_path = os.path.join(game, "data", "pal0-%s.dat" % theme)
    if not (os.path.exists(src) and os.path.exists(pal_path)):
        return None
    data = open(src, "rb").read()
    if len(data) != BIGF_W * BIGF_H:
        print("skip bigf0-%s: %d bytes, expected %d"
              % (theme, len(data), BIGF_W * BIGF_H))
        return None
    pal = load_palette(pal_path)

    rgba = bytearray(BIGF_W * BIGF_H * 4)
    for i, idx in enumerate(data):
        r, g, b = pal[idx]
        o = i * 4
        # Alpha is the palette INDEX, not opacity. Nothing draws this texture
        # with blending; the terrain shader binds it twice, once as colour and
        # once (filter_nearest) as the index cliff0 remaps.
        rgba[o:o + 4] = bytes((r, g, b, idx))
    write_png(os.path.join(out, "bigfade_%s.png" % theme),
              BIGF_W, BIGF_H, bytes(rgba))

    # The flat-lit ramp: one texel per altitude, altitude 0 = sea level row.
    ramp = bytearray(MAX_ALT * 4)
    for a in range(MAX_ALT):
        v = min(BIGF_H - 1, a + SEA_ROW)
        r, g, b = pal[data[v * BIGF_W + FLAT_U]]
        o = a * 4
        ramp[o:o + 4] = bytes((r, g, b, 255))
    write_png(os.path.join(out, "bigramp_%s.png" % theme),
              1, MAX_ALT, bytes(ramp))

    # The RAW PALETTE, 256x1. bigf0 resolves its own indices above, so the
    # terrain never needed this — the MINIMAP does. Its object dots are drawn
    # as bare palette indices from tables in the exe (tribe colours at
    # 0x005a17a8, the unowned-person 0xbf), and those indices name colours that
    # do not appear anywhere in bigf0, so they cannot be recovered from the
    # texture's alpha channel. See ui/MinimapPaint.gd.
    prgb = bytearray(256 * 4)
    for i in range(256):
        r, g, b = pal[i]
        prgb[i * 4:i * 4 + 4] = bytes((r, g, b, 255))
    write_png(os.path.join(out, "palette_%s.png" % theme), 256, 1, bytes(prgb))

    return {"source": "data/bigf0-%s.dat" % theme,
            "texture": "bigfade_%s.png" % theme,
            "ramp": "bigramp_%s.png" % theme,
            "palette": "palette_%s.png" % theme,
            # 0x00884c8d, the engine's "near-black" index — the fog colour, the
            # scenery dot and the shaman ring's outline all use it. It has NO
            # `mov [0x884c8d], reg` anywhere in popTB.exe (49 references, all
            # reads), so it is bulk-filled and this is a RECONSTRUCTION: the
            # nearest palette entry to black, matching the way its neighbour
            # 0x00884c8c is documented as nearest_palette(255,255,255) in
            # docs/formats/panel-layout.md. Still to decode: the bulk write.
            "near_black_index": nearest_index(pal, (0, 0, 0)),
            "white_index": nearest_index(pal, (255, 255, 255))}


def nearest_index(pal, rgb):
    """The palette entry closest to an RGB triple, by squared distance."""
    best, bd = 0, 1 << 30
    for i in range(256):
        d = sum((pal[i][k] - rgb[k]) ** 2 for k in range(3))
        if d < bd:
            best, bd = i, d
    return best


def preview(game, out, theme="0"):
    """The texture, downsampled 2x, with its flat-lit ramp beside it."""
    tex = os.path.join(out, "bigfade_%s.png" % theme)
    if not os.path.exists(tex):
        return
    data = open(os.path.join(game, "data", "bigf0-%s.dat" % theme), "rb").read()
    pal = load_palette(os.path.join(game, "data", "pal0-%s.dat" % theme))
    pw, ph = BIGF_W // 2, BIGF_H // 2
    bar = 24
    W, H = pw + bar + 8, ph
    buf = bytearray(W * H * 4)
    for y in range(ph):
        for x in range(pw):
            r, g, b = pal[data[(y * 2) * BIGF_W + x * 2]]
            o = (y * W + x) * 4
            buf[o:o + 4] = bytes((r, g, b, 255))
        # ramp column: altitude that maps to this V, flat-lit
        a = y * 2 - SEA_ROW
        if 0 <= a < MAX_ALT:
            r, g, b = pal[data[(y * 2) * BIGF_W + FLAT_U]]
            for x in range(pw + 8, W):
                o = (y * W + x) * 4
                buf[o:o + 4] = bytes((r, g, b, 255))
    write_png(os.path.join(out, "preview_bigfade.png"), W, H, bytes(buf))
    print("preview: %s/preview_bigfade.png — LOOK AT IT (beach line should sit "
          "at V=%d, sub-sea blues above it)" % (out, SEA_ROW))


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    game = sys.argv[1]
    out = sys.argv[2] if len(sys.argv) > 2 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "..", "gamedata")
    out = os.path.abspath(os.path.join(out, "landscape"))
    os.makedirs(out, exist_ok=True)

    manifest = {}
    for t in THEMES:
        entry = convert_theme(game, out, t)
        if entry:
            manifest[t] = entry
    with open(os.path.join(out, "bigfade.json"), "w") as f:
        json.dump({"sea_row": SEA_ROW, "flat_u": FLAT_U,
                   "size": [BIGF_W, BIGF_H], "max_alt": MAX_ALT,
                   "index_in_alpha": True,
                   # The MINIMAP reads the same table with its own row bases —
                   # popTB.exe 0x0042bff0, where the open-sea fetch is the
                   # literal displacement 0x7840 = row 0x78, column 0x40.
                   "minimap_sea_row": MINIMAP_SEA_ROW,
                   "minimap_land_row": MINIMAP_LAND_ROW,
                   "minimap_max_row": MINIMAP_MAX_ROW,
                   "themes": manifest}, f, indent=1)
    print("bigfade: %d themes -> %s" % (len(manifest), out))
    preview(game, out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
