#!/usr/bin/env python3
"""Draws the Ascension custom spells' ARMED-SPELL CURSOR glyphs (OURS; rule 3
exemption, kept as a script so they can be tweaked).  Output:
ascension/spell_cursors/<id>.png, about 22x20, the size of the engine's own
spell cursor glyphs (gamedata/ui_icons/spell_*.png, POINT0-0 records 41..);
CustomSpells registers them as each entry's `cursor`, and ui/ActionCursor.gd
draws one where it draws an engine glyph (docs/formats/spell-cursors.md: the
glyph cell's top-left at (mx, my - 16), no tint, no animation).

The silhouettes are the tile glyphs' (tools/ascension/draw_spell_icons.py),
re-rendered at cursor size and painted in the originals' cursor style,
measured from the converted glyphs (spell_lightning / spell_tornado /
spell_firestorm): binary alpha; a pale-gold body lit from the upper left,
(255,247,187)/(255,235,159) on the lit rim, (247,215,123) -> (231,179,63) ->
(223,155,31) across the face, (191,111,23)/(163,91,35) on the shadowed rim, and
a near-black (27,23,15) drop edge one pixel down-right of the shape, with
(111,63,43) where it meets the body.

Run: python3 tools/ascension/draw_spell_cursors.py
"""
import os
import sys

from PIL import Image

sys.path.insert(0, os.path.dirname(__file__))
import draw_spell_icons as icons  # noqa: E402

W, H = 22, 20
OUT = os.path.join(os.path.dirname(__file__), "..", "..", "ascension", "spell_cursors")

LIT = [(255, 247, 187), (255, 235, 159)]
FACE = [(247, 215, 123), (239, 199, 91), (231, 179, 63), (223, 155, 31)]
DARK = [(191, 111, 23), (163, 91, 35)]
EDGE = (27, 23, 15)
EDGE_MID = (111, 63, 43)


def paint_cursor(mask, salt):
    # Fit the 28x25 silhouette into W-1 x H-1 (one px kept for the drop edge).
    small = mask.resize((W - 1, H - 1), Image.BOX)
    inside = [[False] * (W + 1) for _ in range(H + 1)]
    for y in range(H - 1):
        for x in range(W - 1):
            inside[y][x] = small.getpixel((x, y)) >= 110

    def ins(x, y):
        return 0 <= x < W and 0 <= y < H and inside[y][x]

    img = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    for y in range(H):
        for x in range(W):
            if ins(x, y):
                r = icons.h(x, y, salt)
                lit = not ins(x - 1, y) or not ins(x, y - 1)
                dark = not ins(x + 1, y) or not ins(x, y + 1)
                if lit and not dark:
                    c = LIT[r % 2]
                elif dark and not lit:
                    c = DARK[r % 2]
                else:
                    # across the face: brighter toward the upper left
                    t = (x / (W - 1) + y / (H - 1)) * 0.5
                    i = min(len(FACE) - 1, int(t * len(FACE) + (r % 3 - 1) * 0.35))
                    c = FACE[max(0, i)]
                img.putpixel((x, y), c + (255,))
            elif ins(x - 1, y - 1) or ins(x - 1, y) or ins(x, y - 1):
                # the drop edge, down-right of the shape
                c = EDGE_MID if (ins(x - 1, y) and ins(x, y - 1)) else EDGE
                img.putpixel((x, y), c + (255,))
    return img


if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    paint_cursor(icons.meteor_mask(), 7).save(os.path.join(OUT, "meteor.png"))
    paint_cursor(icons.hurricane_mask(), 11).save(os.path.join(OUT, "hurricane.png"))
    paint_cursor(icons.thunderstorm_mask(), 13).save(os.path.join(OUT, "thunderstorm.png"))
    paint_cursor(icons.sacrifice_mask(), 17).save(os.path.join(OUT, "sacrifice.png"))
    paint_cursor(icons.shockwave_mask(), 19).save(os.path.join(OUT, "shockwave.png"))
    paint_cursor(icons.blizzard_mask(), 23).save(os.path.join(OUT, "blizzard.png"))
    print("wrote", os.path.normpath(OUT))
