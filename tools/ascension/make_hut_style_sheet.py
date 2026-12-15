#!/usr/bin/env python3
"""Build the hut STYLE SHEET: the original game's own hut materials, upscaled.

    python3 tools/ascension/make_hut_style_sheet.py            # -> ascension/meshy/style_sheet_v1/

Purpose: one reference image for Meshy's retexture (the 4d pass on the new
account), so the new huts come back painted in the 1.02 game's materials rather
than a generic fantasy palette. This script calls no external service.

Source: gamedata/models/texpage-0.png, the baked model texture page (world 0).
It is TEX_COLS x TEX_ROWS = 8 x 32 cells of 34 px (a 32x32 block plus a 1 px
wrapped gutter; render/ModelLoader.gd face_tile), tile index = row * 8 + col,
the block starting at (col * 34 + 1, row * 34 + 1).

Per tile (rule 3: derived from the original, so it must come out of this script):
  1. crop the clean body of the block. The bottom 3 rows of 24..27 and 127 are
     colour-keyed (alpha 0) trim, and 127 is a vignetted panel whose upper rows
     are a dark baked edge; those are cut away. No texel is edited.
  2. a periodic cubic-spline zoom to 512x512 (the tile wraps in the engine, so
     the zoom wraps too) then a light gaussian (0.3 source texel) so the blocks
     read as paint, not squares. DENOISE (3x3 median first) is available and
     off: it turned the grain into blobs.
  3. made seamless by blending with a half-period-shifted copy through a
     raised-cosine window, then the deviation about the mean is rescaled so the
     tile keeps the source's contrast (a blend of two uncorrelated textures
     would wash it out). The mean colour is re-pinned per channel, so the hue
     and saturation of the original are kept.
  4. check: the wrap seam (last row/column against the first) must be no worse
     than an ordinary neighbouring row pair.

Outputs (ascension/meshy/style_sheet_v1/): tile_<n>_<name>.png (512x512),
style_sheet.png and style_sheet_hut_only.png (1024x1024), README.md is
hand-written beside them.
"""
import os
import sys

import numpy as np
from PIL import Image, ImageDraw, ImageFont
from scipy import ndimage

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
PAGE = os.path.join(ROOT, "gamedata", "models", "texpage-0.png")
OUT = os.path.join(ROOT, "ascension", "meshy", "style_sheet_v1")
COLS = 8
CELL = 34
SIZE = 512
BLUR = 0.3        # gaussian sigma after the upscale, in SOURCE texels
NATIVE_SEAMLESS = 0.6   # a tile whose own wrap seam is already this small is left alone
DENOISE = False   # 3x3 median first; off keeps more of the original grain

# tile -> (name, crop box inside the 32x32 block: x0, y0, x1, y1). Boxes are
# square so the upscale keeps the art's proportions.
TILES = {
    127: ("plaster", (7, 10, 25, 28)),
    224: ("stone", (0, 0, 32, 32)),
    214: ("wood_planks", (0, 0, 32, 32)),
    24: ("walling_pink", (2, 0, 30, 28)),
    25: ("walling_dark", (2, 0, 30, 28)),
    26: ("thatch", (2, 0, 30, 28)),
    27: ("walling_pale", (2, 0, 30, 28)),
    150: ("fence", (0, 0, 32, 32)),
}


def block(page, t):
    r, c = divmod(t, COLS)
    return page[r * CELL + 1:r * CELL + 33, c * CELL + 1:c * CELL + 33, :3].astype(np.float64)


def median3(a):
    p = np.pad(a, ((1, 1), (1, 1), (0, 0)), mode="edge")
    st = np.stack([p[y:y + a.shape[0], x:x + a.shape[1]] for y in range(3) for x in range(3)])
    return np.median(st, axis=0)


def window(n):
    x = (np.arange(n) + 0.5) / n
    return 0.5 - 0.5 * np.cos(2 * np.pi * x)    # 0 at the edges, 1 mid-tile


def seamless(a):
    """Two separable passes (x, then y): each blends the image with its
    half-shifted copy so the seam of one sits where the other has weight 0.
    A 2-D product window leaves a visible cross at the centre."""
    n = a.shape[0]
    w = window(n)
    a = a * w[None, :, None] + np.roll(a, n // 2, axis=1) * (1.0 - w)[None, :, None]
    a = a * w[:, None, None] + np.roll(a, n // 2, axis=0) * (1.0 - w)[:, None, None]
    return a


native = []


def make_tile(page, t):
    name, box = TILES[t]
    src = block(page, t)[box[1]:box[3], box[0]:box[2]]
    mean0 = src.reshape(-1, 3).mean(axis=0)
    std0 = (src - mean0).std()
    base = median3(src) if DENOISE else src
    # A cubic spline zoom that treats the tile as periodic (grid-wrap), so a tile
    # the engine wraps stays wrap-exact; then the same periodic gaussian.
    a = ndimage.zoom(base, (SIZE / base.shape[0], SIZE / base.shape[1], 1), order=3, mode="grid-wrap", grid_mode=True)
    a = ndimage.gaussian_filter(a, (SIZE / src.shape[0] * BLUR, SIZE / src.shape[1] * BLUR, 0), mode="wrap")
    a = np.clip(a, 0, 255)
    if seam_ratio(src) > NATIVE_SEAMLESS:
        a = seamless(a)
    else:
        native.append(t)                     # the fence wraps by itself (a wrapped gutter is stored)
    m1 = a.reshape(-1, 3).mean(axis=0)
    k = std0 / max(1e-6, (a - m1).std())
    a = (a - m1) * min(k, 2.5) + mean0                     # same mean, source contrast
    a = a + (mean0 - a.reshape(-1, 3).mean(axis=0))       # re-pin after the clip-free scale
    return name, np.clip(a, 0, 255).astype(np.uint8)


def seam_ratio(a):
    """The wrap seam's step over the 95th-percentile step between neighbouring
    rows / columns (<= 1.0: the seam is no more visible than the worst ordinary
    neighbour pair; a content edge such as a fence picket is an ordinary pair)."""
    f = a.astype(np.float64)
    iy = np.abs(np.diff(f, axis=0)).mean(axis=(1, 2))
    ix = np.abs(np.diff(f, axis=1)).mean(axis=(0, 2))
    wy = np.abs(f[0] - f[-1]).mean()
    wx = np.abs(f[:, 0] - f[:, -1]).mean()
    return max(wy / np.percentile(iy, 95), wx / np.percentile(ix, 95))


def tiled(a, w, h, scale=0.5, off=(0, 0)):
    t = Image.fromarray(a).resize((int(SIZE * scale), int(SIZE * scale)), Image.LANCZOS)
    out = Image.new("RGB", (w, h))
    for y in range(-off[1] % t.height - t.height, h, t.height):
        for x in range(-off[0] % t.width - t.width, w, t.width):
            out.paste(t, (x, y))
    return out


def fill(img, poly, tex, scale=0.5, off=(0, 0), edge=None):
    mask = Image.new("L", img.size, 0)
    ImageDraw.Draw(mask).polygon(poly, fill=255)
    img.paste(tiled(tex, img.width, img.height, scale, off), (0, 0), mask)
    if edge is not None:
        ImageDraw.Draw(img).line(list(poly) + [poly[0]], fill=edge, width=3, joint="curve")


def hut(tex, size=1024):
    """A flat-painted hut: stone course, plaster wall, thatch roof, wood door and fence."""
    bg = (201, 197, 189)                      # neutral warm grey: no hue of its own
    img = Image.new("RGB", (size, size), bg)
    s = size / 1024.0

    def P(*pts):
        return [(int(x * s), int(y * s)) for x, y in pts]

    edge = tuple(int(v) for v in tex[224].reshape(-1, 3).min(axis=0) * 0.6)
    ImageDraw.Draw(img).ellipse(P((90, 800), (934, 900)), fill=(180, 176, 168))
    # walls: a stone course under a plaster wall
    fill(img, P((230, 470), (794, 470), (794, 760), (230, 760)), tex[127], 0.5, (0, 0), edge)
    fill(img, P((230, 650), (794, 650), (794, 760), (230, 760)), tex[224], 0.5, (0, 0), edge)
    # the door: planks
    fill(img, P((460, 540), (564, 540), (564, 760), (460, 760)), tex[214], 0.35, (0, 0), edge)
    # thatch roof with an overhang
    fill(img, P((170, 500), (512, 170), (854, 500), (794, 520), (512, 270), (230, 520)), tex[26], 0.5, (0, 0), edge)
    fill(img, P((200, 520), (512, 215), (824, 520), (794, 540), (230, 540)), tex[26], 0.5, (0, 40), edge)
    # a fence strip across the front, picket posts over a rail
    fill(img, P((90, 740), (934, 740), (934, 840), (90, 840)), tex[150], 0.3, (0, 0), edge)
    return img


def label(d, xy, text, font, fill_=(40, 36, 32)):
    d.text(xy, text, font=font, fill=fill_)


def main():
    os.makedirs(OUT, exist_ok=True)
    page = np.asarray(Image.open(PAGE).convert("RGBA"))
    tex = {}
    names = {}
    print("tile  name           mean RGB (src -> out)         seam ratio")
    for t in TILES:
        name, a = make_tile(page, t)
        tex[t] = a
        names[t] = name
        Image.fromarray(a).save(os.path.join(OUT, "tile_%d_%s.png" % (t, name)))
        box = TILES[t][1]
        ms = block(page, t)[box[1]:box[3], box[0]:box[2]].reshape(-1, 3).mean(axis=0)
        mo = a.reshape(-1, 3).mean(axis=0)
        print("%4d  %-14s %s -> %s   %.2f" % (t, name, np.round(ms, 1), np.round(mo, 1), seam_ratio(a)))
        assert np.abs(ms - mo).max() < 1.5, "hue shift on tile %d" % t
        assert seam_ratio(a) <= 1.15, "tile %d is not seamless" % t

    # 2x2 tiling of every tile, for the eye: the seam check that numbers cannot make
    cols = 4
    chk = Image.new("RGB", (cols * 512, ((len(TILES) + cols - 1) // cols) * 512))
    for i, t in enumerate(TILES):
        sm = Image.fromarray(tex[t]).resize((256, 256), Image.LANCZOS)
        for dx in (0, 1):
            for dy in (0, 1):
                chk.paste(sm, ((i % cols) * 512 + dx * 256, (i // cols) * 512 + dy * 256))
    chk.save(os.path.join(OUT, "tiling_check_2x2.png"))

    hut_only = hut(tex, 1024)
    hut_only.save(os.path.join(OUT, "style_sheet_hut_only.png"))

    # the labelled sheet: the hut above, the eight swatches below
    sheet = Image.new("RGB", (1024, 1024), (201, 197, 189))
    small = hut(tex, 820).resize((820, 820), Image.LANCZOS)
    sheet.paste(small, (102, 0))
    font = ImageFont.load_default(size=15)
    big = ImageFont.load_default(size=18)
    d = ImageDraw.Draw(sheet)
    label(d, (16, 12), "Populous: The Beginning - hut materials (upscaled)", big)
    sw = 112
    gap = (1024 - 8 * sw) // 9
    for i, t in enumerate(TILES):
        x = gap + i * (sw + gap)
        sheet.paste(Image.fromarray(tex[t]).resize((sw, sw), Image.LANCZOS), (x, 850))
        d.rectangle((x - 1, 849, x + sw, 850 + sw), outline=(60, 56, 50))
        label(d, (x, 850 + sw + 6), "%d %s" % (t, names[t].split("_")[0]), font)
    sheet.save(os.path.join(OUT, "style_sheet.png"))
    print("wrote", OUT)
    return 0


if __name__ == "__main__":
    sys.exit(main())
