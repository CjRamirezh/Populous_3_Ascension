#!/usr/bin/env python3
"""Render the trailer's text cards and edition labels as transparent 1920x1080
PNGs (this ffmpeg has no drawtext, so text is drawn here with Pillow and laid
over the video by build_trailer.sh).

    make_cards.py OUTDIR "title:Populous: The Beginning" "cap:A caption" ...
    make_cards.py OUTDIR --labels

A card spec is `style:text`; the PNG name is printed (one per line) in the
same order as the specs, named by a hash of the spec so reruns are stable.
Styles:
  title   large centred title, no band
  cap     lower-third caption on a soft dark band
  stat    `big~small` - a large figure over a small line, centred, soft vignette
  big     one large centred line with a vignette (end cards)
  label   small corner tag, `F` (Faithful) or `A` (Ascension) or `FA` (both,
          for a split: one tag each side)
"""
import hashlib
import os
import sys

from PIL import Image, ImageDraw, ImageFilter, ImageFont

W, H = 1920, 1080
CREAM = (244, 234, 208, 255)
GOLD = (232, 176, 74, 255)
FONT_B = "/System/Library/Fonts/Supplemental/Georgia Bold.ttf"
FONT_R = "/System/Library/Fonts/Supplemental/Georgia.ttf"


def font(path, size):
    return ImageFont.truetype(path, size)


def shadowed(base, draw_fn, blur=10, grow=0):
    """Draw text twice: a blurred black copy then the crisp one."""
    sh = Image.new("RGBA", base.size, (0, 0, 0, 0))
    draw_fn(ImageDraw.Draw(sh), (0, 0, 0, 255), 3)
    sh = sh.filter(ImageFilter.GaussianBlur(blur))
    base.alpha_composite(sh)
    base.alpha_composite(sh)
    draw_fn(ImageDraw.Draw(base), None, 0)


def centred(d, text, y, fnt, fill, off=0):
    w = d.textlength(text, font=fnt)
    d.text(((W - w) / 2 + off, y + off), text, font=fnt, fill=fill)


def vignette(img, strength=150):
    g = Image.new("L", (W, H), 0)
    d = ImageDraw.Draw(g)
    d.ellipse((W * 0.12, H * 0.2, W * 0.88, H * 0.8), fill=strength)
    g = g.filter(ImageFilter.GaussianBlur(160))
    black = Image.new("RGBA", (W, H), (0, 0, 0, 255))
    black.putalpha(g)
    img.alpha_composite(black)


def card(style, text):
    img = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    if style == "title":
        f = font(FONT_B, 128)

        def fn(d, fill, off):
            centred(d, text, H * 0.42, f, fill or CREAM, off)
        shadowed(img, fn, blur=14)
    elif style == "cap":
        band = Image.new("RGBA", (W, 300), (0, 0, 0, 0))
        bd = ImageDraw.Draw(band)
        for y in range(300):
            bd.line((0, y, W, y), fill=(0, 0, 0, int(165 * (y / 300) ** 1.4)))
        img.alpha_composite(band, (0, H - 300))
        f = font(FONT_B, 64)

        def fn(d, fill, off):
            centred(d, text, H - 175, f, fill or CREAM, off)
        shadowed(img, fn, blur=6)
    elif style == "stat":
        big, small = (text.split("~") + [""])[:2]
        vignette(img)
        fb, fs = font(FONT_B, 210), font(FONT_R, 54)

        def fn(d, fill, off):
            centred(d, big, H * 0.30, fb, fill or GOLD, off)
            centred(d, small, H * 0.30 + 250, fs, fill or CREAM, off)
        shadowed(img, fn, blur=10)
    elif style == "big":
        vignette(img, 130)
        f = font(FONT_B, 150)

        def fn(d, fill, off):
            centred(d, text, H * 0.40, f, fill or CREAM, off)
        shadowed(img, fn, blur=14)
    else:
        raise SystemExit("unknown card style %r" % style)
    return img


def label(which):
    img = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    f = font(FONT_B, 34)
    tags = {"F": ("FAITHFUL", (214, 214, 214, 255)), "A": ("ASCENSION", GOLD)}

    def put(key, x_right):
        t, col = tags[key]
        d = ImageDraw.Draw(img)
        tw = d.textlength(t, font=f)
        x = (36 if not x_right else W - 36 - tw)
        y = H - 78
        pad = 14
        d.rounded_rectangle((x - pad, y - 8, x + tw + pad, y + 50), 8,
                            fill=(0, 0, 0, 120))
        d.text((x, y), t, font=f, fill=col)
    if which == "FA":                  # a split: left = Faithful, right = Ascension
        put("F", False)
        put("A", True)
    else:
        put(which, False)
    return img


def main():
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    if sys.argv[2:] == ["--labels"]:
        for k in ("F", "A", "FA"):
            label(k).save(os.path.join(out, "label_%s.png" % k))
        return
    for spec in sys.argv[2:]:
        style, text = spec.split(":", 1)
        name = "card_%s.png" % hashlib.sha1(spec.encode()).hexdigest()[:10]
        card(style, text).save(os.path.join(out, name))
        print(name)


if __name__ == "__main__":
    main()
