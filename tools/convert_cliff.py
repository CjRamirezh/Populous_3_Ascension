#!/usr/bin/env python3
"""Convert cliff0-<x>.dat — the third and last stage of the original's ground.

    tools/convert_cliff.py <extracted-game-dir> [out-dir]

The engine composes every ground texel from three files:

    idx = bigf0[row][col]              colour, by altitude and light
    row/col perturbed by disp0         grain
    out = cliff0[cliff_row][idx]       THIS FILE — a remap of the colour INDEX

`cliff0` is 8,192 bytes = 64 rows x 128 entries, indexed
`cliff0[level * 128 + palette_index]`. Row 0 is the exact identity ramp
`00 01 02 ... 7F` in all 36 themes, so a cliff row of 0 leaves the ground
untouched — which is what flat land gets.

THE ROW OPERAND, read out of D3DPopTB.exe (see docs/formats/landscape.md for
the full disassembly). All eight tile-builder variants end the same way; this
is 0x4bec94:

    mov  ebx, [esp+0x64]     ; a 16.16 accumulator, bilerped across the cell
    sar  ebx, 0x12           ; >> 18  ->  (byte >> 2), i.e. 0..63
    mov  ebp, [0x5d45cc]     ; the cliff0 heap pointer
    shl  ebx, 7              ; * 128
    add  eax, ebx            ; + the bigf0 index
    mov  al, [eax + ebp]     ; cliff0[row][idx]

The accumulator is seeded with `cell+0xA << 16` at each of the cell's four
corners and bilinearly interpolated in 16.16 across the 16x16 texel tile, so

    cliff_row = bilerp(cell+0xA over the four corners) >> 2

`cell+0xA` is ONE BYTE WITH TWO TENANTS, which is why this file looks like two
different tables stacked:

  * 0..127  LOCAL RELIEF. Written at 0x44e26e as
    `clamp((max - min of the 3x3 altitude neighbourhood) >> 3, 1, 127)`,
    and 0 when the whole neighbourhood is at altitude 0 (open sea).
    -> cliff rows 0..31: identity for gentle ground, progressively darker and
       rockier as the ground gets steeper. This is the CLIFF half, and the
       file's name is not a misnomer after all.
  * 128..255  BURN INTENSITY. Written by the fire system (0x513550 sets 0xC4
    and flags the cell `[cell] |= 0x4000000`; 0x512b75 clamps to 255) and
    decayed 8 per tick at 0x513029 while it stays above 0x7F. The relief
    writer refuses to touch +0xA while that flag is set (0x44e249).
    -> cliff rows 32..63: the charring and lava ramp.

WHY THIS SPLIT IS TRUSTED, and one metric that was RETRACTED.

The split is a fact about the EXECUTABLE (a clamp at 127 and a shift by 2), not
about the data. Nothing in cliff0's own bytes pins the boundary at exactly 32.

Retracted: "each theme's mean-luminance minimum lands on row 31 or 32 in 36 of
36 files, base rate 3.1%". True under Rec.601 — and 32/36 under Rec.709, and
0/36 weighting the green channel alone, where the minimum moves to rows 42-46,
because the burn ramp climbs in red first. Choosing the weighting after seeing
the answer manufactures the result, so this is NOT evidence and must not be
quoted as such. Three other data-only attempts also failed to find the boundary:
fraction(output >= 128) rises smoothly with no step, cross-theme byte agreement
flattens to ~0.03 from row 2 on, and fire-ramp onset sits at row ~39.

What DOES stand, none of it weighting-dependent:

  * CROSS-BINARY. The eight apply sites (`sar >>18 / shl 7 / indexed load`)
    appear in D3DPopTB.exe, popTB.exe, D3DPopTBUW.exe and popTBUW.exe — and
    popTB.exe is the SOFTWARE renderer, a different rasteriser that was never
    consulted while forming the reading. Each also carries exactly ONE relief
    writer. Re-run by tools/test_cliff.py.
  * REACH, a byte-only prediction. If rows 32-63 are the fire half they must
    reach the shared fire ramp and the relief half must not. Worst case across
    36 themes: 15 fire-ramp entries below row 32 against 467 above, of 3584
    opportunities each.
  * STRUCTURE. Row 0 is the exact identity permutation in 36/36 themes, and
    rows 1-15 are byte-identical to each other in 36/36. Fourteen 128-byte rows
    matching by chance is nil, and the decode explains it (relief 4-63 is gentle
    ground, which gets one appearance) where a burn-only reading does not.

AND THE PARTITION IS SOFTER THAN "0-127 relief, 128-255 burn". A cooling cell is
decayed from 0x7F down to 0x5C (92) at 0x450baf while the burn flag is STILL
set, so a burn legitimately occupies cliff rows 23-31 on its way out — inside
what this file calls the relief half.

WHAT THIS WRITES

    cliff_<x>.png    128 x 64 RGBA. Pixel (i, r) is the COLOUR
                     pal0-<x>[cliff0[r][i]] — the remap resolved through the
                     theme palette, exactly as bigfade_<x>.png resolves bigf0.
                     ALPHA carries the raw output index, so a test can check
                     the table without the original data.
    cliff.json       geometry + the engine constants, so the shader and the
                     tests do not restate them.
    preview_cliff.png  the table, 4x, with the relief half and the burn half
                     labelled by a divider. LOOK AT IT.

The shader needs bigf0's *index*, not its colour, to run this remap — the
remap happens before the palette. tools/convert_bigfade.py therefore writes
that index into bigfade_<x>.png's ALPHA channel; it costs about 500 bytes per
theme because the two channels are perfectly correlated (measured: 121,700 ->
122,223 bytes on theme c), and it avoids shipping a second 120 KB file per
theme.
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from popdata import load_palette, write_png  # noqa: E402

CLIFF_COLS = 128       # palette indices the table remaps
CLIFF_ROWS = 64        # (cell+0xA) >> 2
RELIEF_SHIFT = 3       # (max - min of the 3x3) >> 3          0x44e253
RELIEF_MAX = 127       # ...clamped here                      0x44e256
RELIEF_MIN = 1         # ...and here, so flat LAND is 1       0x44e260
CLIFF_SHIFT = 2        # cell+0xA >> 2 selects the row        0x4bec98 (>>18 of 16.16)
BURN_FLOOR = 128       # the first row the fire system can reach: 128 >> 2 = 32

THEMES = "0123456789abcdefghijklmnopqrstuvwxyz"


def load_cliff(path):
    """cliff0-<x>.dat as a list of 64 rows of 128 output indices."""
    d = open(path, "rb").read()
    if len(d) != CLIFF_COLS * CLIFF_ROWS:
        raise ValueError("%s: %d bytes, expected %d"
                         % (path, len(d), CLIFF_COLS * CLIFF_ROWS))
    return [list(d[r * CLIFF_COLS:(r + 1) * CLIFF_COLS]) for r in range(CLIFF_ROWS)]


def convert_theme(game, out, theme):
    src = os.path.join(game, "data", "cliff0-%s.dat" % theme)
    pal_path = os.path.join(game, "data", "pal0-%s.dat" % theme)
    if not (os.path.exists(src) and os.path.exists(pal_path)):
        return None
    try:
        lut = load_cliff(src)
    except ValueError as e:
        print("skip cliff0-%s: %s" % (theme, e))
        return None
    pal = load_palette(pal_path)

    buf = bytearray(CLIFF_COLS * CLIFF_ROWS * 4)
    for r in range(CLIFF_ROWS):
        for i in range(CLIFF_COLS):
            o = (r * CLIFF_COLS + i) * 4
            n = lut[r][i]
            red, grn, blu = pal[n]
            # ALPHA is the raw remapped INDEX, not opacity. It is what makes
            # this table checkable on a clean checkout: a test can assert row 0
            # is the identity without needing the original .dat.
            buf[o:o + 4] = bytes((red, grn, blu, n))
    write_png(os.path.join(out, "cliff_%s.png" % theme),
              CLIFF_COLS, CLIFF_ROWS, bytes(buf))
    return {
        "source": "data/cliff0-%s.dat" % theme,
        "texture": "cliff_%s.png" % theme,
        "identity_row0": lut[0] == list(range(CLIFF_COLS)),
    }


def preview(game, out, theme="c", scale=4):
    """The table at 4x with a divider between the relief and burn halves.

    A LUT rendered as a picture is exactly the trap docs/formats/landscape.md
    records for this file — it produces a plausible fire-coloured band and
    means nothing. This preview is here to show the two halves differ, not to
    be read as art.
    """
    src = os.path.join(game, "data", "cliff0-%s.dat" % theme)
    pal_path = os.path.join(game, "data", "pal0-%s.dat" % theme)
    if not (os.path.exists(src) and os.path.exists(pal_path)):
        return
    lut = load_cliff(src)
    pal = load_palette(pal_path)
    gap = 4
    W = CLIFF_COLS * scale
    H = CLIFF_ROWS * scale + gap
    buf = bytearray(W * H * 4)
    split = BURN_FLOOR >> CLIFF_SHIFT
    for r in range(CLIFF_ROWS):
        oy = r * scale + (gap if r >= split else 0)
        for i in range(CLIFF_COLS):
            red, grn, blu = pal[lut[r][i]]
            for dy in range(scale):
                base = ((oy + dy) * W + i * scale) * 4
                for dx in range(scale):
                    buf[base + dx * 4:base + dx * 4 + 4] = bytes((red, grn, blu, 255))
    p = os.path.join(out, "preview_cliff.png")
    write_png(p, W, H, bytes(buf))
    print("preview: %s — top block = cliff rows 0-%d (relief), bottom = %d-63 "
          "(burn/lava). Row 0 must be a smooth copy of the palette."
          % (p, split - 1, split))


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
    with open(os.path.join(out, "cliff.json"), "w") as f:
        json.dump({
            "size": [CLIFF_COLS, CLIFF_ROWS],
            "relief_shift": RELIEF_SHIFT,
            "relief_max": RELIEF_MAX,
            "relief_min": RELIEF_MIN,
            "cliff_shift": CLIFF_SHIFT,
            "burn_floor": BURN_FLOOR,
            "note": ("cliff_<x>.png[i][r] = pal0-<x>[cliff0-<x>[r][i]]; alpha "
                     "is the raw remapped index. Row = (cell+0xA) >> 2, "
                     "bilerped across the cell's four corners. cell+0xA is "
                     "local relief 0..127 (cliff rows 0..31) or burn intensity "
                     "128..255 (rows 32..63)."),
            "themes": manifest,
        }, f, indent=1)
    print("cliff: %d themes -> %s" % (len(manifest), out))
    ident = sum(1 for v in manifest.values() if v["identity_row0"])
    print("row 0 is the exact identity ramp in %d/%d themes "
          "(it must be, or flat ground would change colour)"
          % (ident, len(manifest)))
    preview(game, out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
