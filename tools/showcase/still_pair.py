#!/usr/bin/env python3
"""Join a Faithful and an Ascension still into one labelled side-by-side JPG.

  still_pair.py OUT.jpg FAITHFUL.png ASCENSION.png [--crop W:H:X:Y] [--width 1600]
  still_pair.py OUT.jpg ASCENSION.png --solo [--label "Ascension only"] [--crop ...]

The 200 px side panel is cropped out by default (the 3D view of a 1280x720
shot is 1080x720 at x=200). Labels are drawn with Pillow (no ffmpeg drawtext).
"""
import argparse, os
from PIL import Image, ImageDraw, ImageFont

FONTS = ["/System/Library/Fonts/Helvetica.ttc", "/System/Library/Fonts/Supplemental/Arial Bold.ttf"]

def font(h):
    for p in FONTS:
        if os.path.exists(p):
            return ImageFont.truetype(p, h)
    return ImageFont.load_default()

def label(im, text):
    d = ImageDraw.Draw(im, "RGBA"); f = font(max(14, im.height // 28))
    x0, y0, x1, y1 = d.textbbox((0, 0), text, font=f); p = f.size // 2
    d.rounded_rectangle((10, 10, 10 + x1 - x0 + 2 * p, 10 + y1 - y0 + 2 * p), radius=p, fill=(0, 0, 0, 150))
    d.text((10 + p - x0, 10 + p - y0), text, font=f, fill=(255, 255, 255, 255))

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("out"); ap.add_argument("ins", nargs="+")
    ap.add_argument("--crop", default="1080:720:200:0"); ap.add_argument("--width", type=int, default=1600)
    ap.add_argument("--labels", default="Faithful:Ascension"); ap.add_argument("--solo", action="store_true"); ap.add_argument("--label", default="Ascension only")
    a = ap.parse_args()
    w, h, x, y = (int(v) for v in a.crop.split(":"))
    ims = [Image.open(p).convert("RGB").crop((x, y, x + w, y + h)) for p in a.ins]
    if a.solo:
        out = ims[0]; label(out, a.label)
        tw = min(a.width // 2 + 200, out.width)
    else:
        l0, l1 = a.labels.split(":"); label(ims[0], l0); label(ims[1], l1)
        out = Image.new("RGB", (w * 2 + 6, h), (0, 0, 0)); out.paste(ims[0], (0, 0)); out.paste(ims[1], (w + 6, 0))
        tw = a.width
    out = out.resize((tw, round(out.height * tw / out.width)), Image.LANCZOS)
    out.save(a.out, quality=80, optimize=True, progressive=True)
    print(a.out, os.path.getsize(a.out) // 1024, "KB")

main()
