#!/usr/bin/env python3
"""Contact sheets for the tree colour match: per tree, original | current Ascension
(before the match) | colour-matched, all rendered by tools/tree_colour_sheet.sh.

  tree_colour_contact_sheet.py <dir> <orig_tag> <before_tag> <after_tag> <out_prefix>

reads <dir>/<tag>_{original,meshy}_{1,2,3}.png ("original" from orig_tag, "meshy"
from the other two) and writes <out_prefix>_a.png (obj013-obj065) and _b.png (obj066-obj071).
"""
import sys

from PIL import Image, ImageDraw, ImageFont

BATCHES = [["obj013", "obj014", "obj015", "obj060", "obj061"],
           ["obj062", "obj063", "obj064", "obj065", "obj066"],
           ["obj067", "obj068", "obj069", "obj070", "obj071"]]
COL = 383
Y0, Y1 = 290, 700
SC = 0.75


def crop(path, k):
    im = Image.open(path).convert("RGB")
    cx = im.width // 2 + (k - 2) * COL
    c = im.crop((cx - COL // 2, Y0, cx + COL // 2, Y1))
    return c.resize((int(c.width * SC), int(c.height * SC)), Image.LANCZOS)


def main(d, ot, bt, at, out):
    cells = []
    for bi, names in enumerate(BATCHES):
        for k, n in enumerate(names):
            cells.append((n, crop(f"{d}/{ot}_original_{bi + 1}.png", k),
                          crop(f"{d}/{bt}_meshy_{bi + 1}.png", k),
                          crop(f"{d}/{at}_meshy_{bi + 1}.png", k)))
    font = ImageFont.load_default(size=22)
    for part, sub in (("a", cells[:8]), ("b", cells[8:])):
        w, h = sub[0][1].size
        lab = 150
        sheet = Image.new("RGB", (lab + w * len(sub), 28 + 3 * h), (110, 110, 110))
        dr = ImageDraw.Draw(sheet)
        for i, (n, o, b, a) in enumerate(sub):
            dr.text((lab + i * w + 8, 3), n, fill=(255, 255, 255), font=font)
            for r, im in enumerate((o, b, a)):
                sheet.paste(im, (lab + i * w, 28 + r * h))
        for r, t in enumerate(("original", "Ascension before", "Ascension matched")):
            dr.text((8, 28 + r * h + h // 2 - 10), t, fill=(255, 255, 255), font=font)
        sheet.save(f"{out}_{part}.png")
        print("wrote", f"{out}_{part}.png", sheet.size)


if __name__ == "__main__":
    main(*sys.argv[1:6])
