#!/usr/bin/env python3
"""Lay out render_unit_tiles.py's tiles as one contact sheet: one row per clip x
angle (label on the left), one tile per sampled row across.

  python3 tools/blender/compose_unit_sheet.py TILES_PREFIX sheet.png [--title NAME]
"""
import sys, os, json, argparse
from PIL import Image, ImageDraw

ap = argparse.ArgumentParser()
ap.add_argument("prefix")
ap.add_argument("out")
ap.add_argument("--title", default="")
a = ap.parse_args()
m = json.load(open(a.prefix + "_manifest.json"))
W, H = m["size"]
cols = max(len(r) for r in m["clips"].values())
angs = m["angles"]
LAB, TOP = 80, 22
sheet = Image.new("RGB", (LAB + W * cols, TOP + H * len(m["clips"]) * len(angs)), (30, 30, 34))
d = ImageDraw.Draw(sheet)
d.text((4, 4), a.title, fill=(255, 220, 0))
for ci, (name, rows) in enumerate(m["clips"].items()):
    for ai, ang in enumerate(angs):
        y = TOP + (ci * len(angs) + ai) * H
        d.text((4, y + 4), "%s @%d" % (name, ang), fill=(255, 220, 0))
        for k, row in enumerate(rows):
            sheet.paste(Image.open("%s_%s_%d_%03d.png" % (a.prefix, name, k, ang)).convert("RGB"), (LAB + k * W, y))
sheet.save(a.out)
print("sheet", sheet.size)
