#!/usr/bin/env python3
"""Lay out tools/blender/render_trees_compare.py's tiles as the comparison sheet:
one row per tree, columns original | current Meshy | new Meshy, two bearings per
cell, tri counts from the two fit reports.

    python3 tools/trees_compare_sheet.py <tile_dir> <out.jpg> <cur.json> <new.json> [<new2.json>]
"""
import json
import os
import sys
from PIL import Image, ImageDraw, ImageFont

TREES = ["obj013", "obj014", "obj015", "obj060", "obj061", "obj062", "obj063", "obj064",
         "obj065", "obj066", "obj067", "obj068", "obj069", "obj070", "obj071"]
TILE, LABEL_W, HEAD_H = 300, 110, 50
COLS = [("orig", "Original (faithful model)"), ("cur", "Current Meshy tree"), ("new", "New v3 (same budget, not shipped)"),
        ("new2", "SHIPPED (v3 doubled, current palm)")]
BG, HEAD = (182, 185, 189), (41, 42, 46)


def font(sz):
    try:
        return ImageFont.truetype("/System/Library/Fonts/Helvetica.ttc", sz)
    except OSError:
        return ImageFont.load_default()


def main():
    tiles, out, cj, nj = sys.argv[1:5]
    n2 = json.load(open(sys.argv[5]))["trees"] if len(sys.argv) > 5 else None
    cur = json.load(open(cj))["trees"]
    new = json.load(open(nj))["trees"]
    cw = TILE * 2
    W = LABEL_W + cw * (4 if n2 else 3)
    H = HEAD_H + TILE * len(TREES)
    im = Image.new("RGB", (W, H), BG)
    d = ImageDraw.Draw(im)
    d.rectangle([0, 0, W, HEAD_H], fill=HEAD)
    cols = COLS if n2 else COLS[:3]
    for i, (_k, t) in enumerate(cols):
        d.text((LABEL_W + i * cw + 12, 14), t, fill=(235, 235, 235), font=font(22))
    for r, name in enumerate(TREES):
        y = HEAD_H + r * TILE
        d.text((8, y + 8), name, fill=(20, 20, 20), font=font(22))
        d.text((8, y + 38), "cur %d tris" % cur[name]["tris"], fill=(20, 20, 20), font=font(13))
        d.text((8, y + 56), "new %d tris" % new[name]["tris"], fill=(20, 20, 20), font=font(13))
        if n2:
            d.text((8, y + 74), "ship %d tris" % n2[name]["tris"], fill=(20, 20, 20), font=font(13))
        for c, (k, _t) in enumerate(cols):
            for v, az in enumerate((45, 225)):
                p = os.path.join(tiles, "%s_%s_%d.png" % (name, k, az))
                t = Image.open(p).convert("RGB").resize((TILE, TILE), Image.LANCZOS)
                im.paste(t, (LABEL_W + c * cw + v * TILE, y))
        d.line([0, y, W, y], fill=(120, 120, 124))
    im.save(out, quality=88)
    print("wrote", out, im.size)


main()
