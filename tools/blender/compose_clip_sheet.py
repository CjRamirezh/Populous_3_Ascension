#!/usr/bin/env python3
"""Lay out render_clip_tiles.py's tiles as one contact sheet: one row per clip
(label on the left), `frames` tiles across, split into --blocks side-by-side
blocks of rows so the sheet stays squarish.

  python3 tools/blender/compose_clip_sheet.py TILES_DIR sheet.png [--blocks 2] [--title NAME]
"""
import sys, os, json, argparse
from PIL import Image, ImageDraw

ap = argparse.ArgumentParser()
ap.add_argument("tiles")
ap.add_argument("out")
ap.add_argument("--blocks", type=int, default=2)
ap.add_argument("--title", default="")
a = ap.parse_args()
m = json.load(open(os.path.join(a.tiles, "manifest.json")))
names, F = m["actions"], m["frames"]
W, H = m["size"]
LAB = 120
rows_per = -(-len(names) // a.blocks)
TOP = 22
sheet = Image.new("RGB", (a.blocks * (LAB + W * F), TOP + rows_per * H), (30, 30, 34))
d = ImageDraw.Draw(sheet)
d.text((4, 4), a.title, fill=(255, 220, 0))
for ci, name in enumerate(names):
    blk, r = divmod(ci, rows_per)
    x0 = blk * (LAB + W * F)
    y0 = TOP + r * H
    d.text((x0 + 4, y0 + 4), name[:20], fill=(255, 220, 0))
    for k in range(F):
        p = os.path.join(a.tiles, "%02d_%s_%d.png" % (ci, name, k))
        im = Image.open(p).convert("RGB")
        sheet.paste(im, (x0 + LAB + k * W, y0))
sheet.save(a.out)
print("SHEET", a.out, sheet.size)
