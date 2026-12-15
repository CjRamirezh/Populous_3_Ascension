#!/usr/bin/env python3
"""Build the 4x "upscaled" art for the Ascension Blast look (Settings.blast_vfx).

    tools/upscale_blast_sprites.py [gamedata-dir]

Reads the converted effect bank (gamedata/effects/effects.png + effects.json)
and writes one 4x PNG per Blast sprite to gamedata/blast_vfx/ (derived from
the original, so it is CONVERTED data: a tester's own converter makes it):

    blast_<id>_4x.png   RGBA, straight alpha, already AL0-tinted (tint 0)

The sprites are drawn at tint 0 (Main._spawn_fx_run default, and
tint_texture(id, 0) for the shot), so the same AL0 step render/EffectSprites.gd's
tint_texture() does is applied HERE first: each texel's RGB is the AL0 target
colour of its row's block and its alpha is (row & 15) / 15. The ramp is what is
being upscaled, because that is what the engine blends.

Resampling: Pillow LANCZOS on PREMULTIPLIED alpha (a straight-alpha resize
bleeds the black of transparent texels into the edge), un-premultiplied again,
then a light unsharp mask on RGB only. Pure derivation from the original
texels; the Faithful path never reads these files.
"""
import json
import os
import sys

from PIL import Image, ImageFilter

SCALE = 4
# Explosion (effect 38) frames, the fireball head and its four trail puffs.
IDS = list(range(1099, 1108)) + list(range(1123, 1128))


def tint0(img, pal_index, targets):
    px = img.load()
    out = Image.new("RGBA", img.size, (0, 0, 0, 0))
    po = out.load()
    for y in range(img.height):
        for x in range(img.width):
            r, g, b, a = px[x, y]
            if a == 0:
                continue
            idx = pal_index.get((r, g, b))
            if idx is None:
                continue
            blk = (idx >> 4) & 15
            t = targets[blk] if blk < len(targets) else (0, 0, 0)
            po[x, y] = (t[0], t[1], t[2], a * (idx & 15) // 15)
    return out


def upscale(img):
    w, h = img.size
    pm = Image.new("RGBA", img.size)
    src, dst = img.load(), pm.load()
    for y in range(h):
        for x in range(w):
            r, g, b, a = src[x, y]
            dst[x, y] = (r * a // 255, g * a // 255, b * a // 255, a)
    big = pm.resize((w * SCALE, h * SCALE), Image.LANCZOS)
    big_rgb = big.convert("RGB").filter(
        ImageFilter.UnsharpMask(radius=1.2, percent=40, threshold=2))
    out = Image.new("RGBA", big.size)
    bp, rp, op = big.load(), big_rgb.load(), out.load()
    for y in range(big.height):
        for x in range(big.width):
            a = bp[x, y][3]
            if a == 0:
                continue
            r, g, b = rp[x, y]
            # premultiplied -> straight
            op[x, y] = (min(255, r * 255 // a), min(255, g * 255 // a),
                        min(255, b * 255 // a), a)
    return out


def main():
    root = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else
                           os.path.join(os.path.dirname(__file__), "..", "gamedata"))
    meta = json.load(open(os.path.join(root, "effects", "effects.json")))
    atlas = Image.open(os.path.join(root, "effects", "effects.png")).convert("RGBA")
    pal_index = {}
    for i in range(len(meta["palette_rgb"]) - 1, -1, -1):
        c = meta["palette_rgb"][i]
        pal_index[(c[0], c[1], c[2])] = i          # lowest index wins, like the loader
    targets = [tuple(t) for t in meta["al0_targets"]]
    outdir = os.path.join(root, "blast_vfx")
    os.makedirs(outdir, exist_ok=True)
    for sid in IDS:
        x, y, w, h = meta["rects"][str(sid)]
        tile = atlas.crop((x, y, x + w, y + h))
        big = upscale(tint0(tile, pal_index, targets))
        big.save(os.path.join(outdir, "blast_%d_4x.png" % sid))
    print("wrote %d sprites to %s" % (len(IDS), outdir))


if __name__ == "__main__":
    main()
