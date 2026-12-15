#!/usr/bin/env python3
"""Lay out a Meshy panel set (tools/blender/render_meshy_panels.py) as the
existing sets in ascension/meshy/tribe_building_refs/<building>_panels/ have
it: strip.png (the four Meshy slots, 2048x512) and sheet.jpg (all ten views,
labelled, 2100x968: a 60 px title bar, two rows of five 420 px tiles each
with a 34 px caption bar).

    python3 tools/meshy_panel_sheet.py <panel_dir> "Balloon hut - red tribe (original obj126)"
"""
import os
import sys
from PIL import Image, ImageDraw, ImageFont

VIEWS = [
    ("1_main", "Front (Meshy: Main)"), ("2_left", "Left side (Meshy: Left)"),
    ("3_back", "Back (Meshy: Back)"), ("4_right", "Right side (Meshy: Right)"),
    ("v_front_left", "Front-left 3/4"), ("v_front_right", "Front-right 3/4"),
    ("v_back_left", "Back-left 3/4"), ("v_back_right", "Back-right 3/4"),
    ("v_high", "High front view"), ("v_top", "Top down (front at bottom)"),
]
TILE, TITLE_H, CAP_H = 420, 60, 34
TITLE_BG, CAP_BG, TEXT = (41, 42, 46), (29, 25, 24), (235, 235, 235)


def font(size, bold=False):
    for path, idx in (("/System/Library/Fonts/Helvetica.ttc", 1 if bold else 0),
                      ("/Library/Fonts/Arial.ttf", 0)):
        try:
            return ImageFont.truetype(path, size, index=idx)
        except OSError:
            continue
    return ImageFont.load_default()


def main(d, title):
    tiles = {n: Image.open(os.path.join(d, n + ".png")).convert("RGB") for n, _ in VIEWS}
    strip = Image.new("RGB", (2048, 512))
    for i, (n, _) in enumerate(VIEWS[:4]):
        strip.paste(tiles[n].resize((512, 512), Image.LANCZOS), (512 * i, 0))
    strip.save(os.path.join(d, "strip.png"))

    sheet = Image.new("RGB", (5 * TILE, TITLE_H + 2 * (TILE + CAP_H)), CAP_BG)
    dr = ImageDraw.Draw(sheet)
    dr.rectangle((0, 0, sheet.width, TITLE_H - 1), fill=TITLE_BG)
    dr.text((16, TITLE_H // 2), title, font=font(30, True), fill=TEXT, anchor="lm")
    f = font(20)
    for i, (n, label) in enumerate(VIEWS):
        x = (i % 5) * TILE
        y = TITLE_H + (i // 5) * (TILE + CAP_H)
        sheet.paste(tiles[n].resize((TILE, TILE), Image.LANCZOS), (x, y))
        dr.text((x + 10, y + TILE + CAP_H // 2), label, font=f, fill=TEXT, anchor="lm")
    sheet.save(os.path.join(d, "sheet.jpg"), quality=92)
    print("MESHY_SHEET_OK", d)


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
