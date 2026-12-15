#!/usr/bin/env python3
"""Paint the Ascension monuments' atlas and carving height maps (OURS).

    python3 tools/blender/paint_monuments_atlas.py <faces.json ...> <out_dir>

Run by tools/blender/make_monuments_ascension.py (Blender's Python has no PIL
or scipy). For every texpage-0 tile the stone head and the Vault of Knowledge
paint on a face (read from export_reference.py --morph documents), writes:

  out_dir/monuments_atlas.png    1024x1024, one 256x256 cell per tile: the tile at 7x
                                 (224 px) inside a 16 px edge-extended gutter
  out_dir/monuments_height.npy   float32 1024x1024: 0 = the stone surface,
                                 1 = the bottom of a carved groove; negative
                                 = moss standing proud of the stone
  out_dir/monuments_regions.json {"tile_c_r": [cell_col, cell_row]}

THE PAINT. Each cell is the original 32 px tile, upscaled 8x (Lanczos), so
every carving, glyph, ivy sprig and the stone face sit exactly where the
original paints them; on top of that:
  * stone grain: three octaves of coherent noise (never per-texel white noise:
    CLAUDE.md, dithered stipple reads as transparency), plus sparse pale and
    dark flecks standing in for the 8-bit dither's speckle;
  * weathering: a low-frequency darkening/lightening wash, and darker streaks
    running DOWN the tile (v grows downward on every face of these models
    whose tile is upright);
  * carvings: inside a groove the stone is a shade darker (the cut face holds
    dirt), and the lip a hair lighter;
  * moss (the ivy on tile (2,27) and the green in the Vault's stone): kept where
    the original has it, re-grained as clumps of yellow and deep green.
Every cell is TONE-MATCHED to the mean of the tile it replaces (times AO_COMP,
which pays back the baked AO the shader multiplies in), so under the engine's
lighting an Ascension monument is neither lighter nor darker than the original.

THE HEIGHT. A groove is where the tile is darker than its own neighbourhood:
g = smoothstep(lo, hi, local_mean - luma) on the 8x upscale, with moss
excluded (dark green is ivy, not a cut). This is a height signal for CARVED
art specifically - the dark strokes on these tiles are drawn as recesses - and
it is used only for displacement into the stone, never to make a normal map
from albedo (CLAUDE.md: that embossed the terrain into fish scales).
Tiles whose art is not carving (the brazier gradient, the black archway) get
no grooves.
"""
import json
import os
import sys

import numpy as np
from PIL import Image
from scipy import ndimage

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
TEXPAGE = os.path.join(ROOT, "gamedata", "models", "texpage-0.png")
CELL_PX = 34          # texpage-0: 32 px tile + 1 px gutter each side
CELL = 256            # atlas cell
PAD = 16              # edge-extended gutter per side: mipmaps of a face's
                      # texture never reach the next tile (bright seams)
UP = CELL - 2 * PAD   # the painted tile, 7x
TEX = 1024
AO_COMP = 1.18
# Tiles that are not carved stone: the brazier's fire gradient and the black
# archway/door tile. Painted (upscaled + grain) but never displaced.
NO_GROOVE = {(6, 23), (0, 20)}
SEED = 190


def srgb_to_lin(c):
    return np.where(c <= 0.04045, c / 12.92, ((c + 0.055) / 1.055) ** 2.4)


def lin_to_srgb(c):
    c = np.clip(c, 0, 1)
    return np.where(c <= 0.0031308, c * 12.92, 1.055 * c ** (1 / 2.4) - 0.055)


def fbm(rng, h, w, scales, amps):
    out = np.zeros((h, w))
    for s, a in zip(scales, amps):
        n = ndimage.gaussian_filter(rng.standard_normal((h, w)), s, mode="wrap")
        n /= n.std() + 1e-9
        out += a * n
    return out


def smoothstep(a, b, x):
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def tile_rgb(page, tile):
    c, r = tile
    return np.asarray(page.crop((c * CELL_PX + 1, r * CELL_PX + 1,
                                 c * CELL_PX + 33, r * CELL_PX + 33)).convert("RGB")) / 255.0


def paint(page, tile, rng):
    src = tile_rgb(page, tile)
    im = Image.fromarray((src * 255).astype(np.uint8)).resize((UP, UP), Image.LANCZOS)
    up = np.asarray(im) / 255.0
    # a whisker of blur kills the Lanczos ringing around single bright texels
    up = np.stack([ndimage.gaussian_filter(up[..., k], 0.8) for k in range(3)], -1)
    # moss = COHERENT green (a lone green dither texel is not ivy)
    gx = ndimage.gaussian_filter(up[..., 1] - np.maximum(up[..., 0], up[..., 2]) * 0.92, 2.5)
    moss = ndimage.gaussian_filter(smoothstep(0.04, 0.09, gx), 1.5)
    flat = tuple(tile) in NO_GROOVE
    # The 8-bit tile fakes its shades with a coloured dither (green, pink and
    # blue single texels in grey stone). Upscaled it becomes confetti, so the
    # CHROMA is taken from a wider blur than the luma: the stone keeps its
    # tone and carving, the speckle goes. Moss keeps its own chroma.
    luma = up @ np.array([0.299, 0.587, 0.114])
    wide = np.stack([ndimage.gaussian_filter(up[..., k], 5.0) for k in range(3)], -1)
    wl = wide @ np.array([0.299, 0.587, 0.114])
    # luma keeps its edges: an unsharp mask restores what the upscale softened
    # (the 8-bit dither is noise, not structure: smooth it out first, then
    # sharpen the CARVING-scale edges; our own grain replaces the dither)
    struct = ndimage.gaussian_filter(luma, 4.0)
    sharp = struct + 0.4 * (struct - ndimage.gaussian_filter(struct, 8.0))
    calm = wide * (np.clip(sharp, 0, 1) / np.maximum(wl, 1e-3))[..., None]
    mk = np.clip(moss * 1.5, 0, 1)[..., None]
    up = np.clip(calm * (1 - mk) + up * mk, 0, 1)
    if flat:
        # the brazier gradient's dither rows: low-pass along v (CLAUDE.md,
        # dithered 8-bit art needs low-passing along the dithered axis)
        up = np.stack([ndimage.gaussian_filter1d(up[..., k], 6.0, axis=0) for k in range(3)], -1)
    luma = up @ np.array([0.299, 0.587, 0.114])

    # --- height: grooves (1 = deepest) and proud moss (negative)
    if flat:
        groove = np.zeros((UP, UP))
    else:
        local = ndimage.gaussian_filter(luma, 22)
        groove = smoothstep(0.05, 0.17, local - ndimage.gaussian_filter(luma, 3.0))
        # drop isolated specks: a carving is a stroke, not a texel
        groove = groove * (ndimage.gaussian_filter(groove, 6) > 0.12)
        groove *= 1.0 - np.clip(moss * 1.5, 0, 1)
        groove = ndimage.gaussian_filter(groove, 1.5)
    clump = smoothstep(-0.2, 1.0, fbm(rng, UP, UP, [3, 7], [0.6, 0.6]))
    # moss as LEAVES: a crisp threshold of fine noise, biased by the
    # original's own green, so it grows where the 8-bit ivy is and has edges
    leaf = smoothstep(-0.08, 0.08, fbm(rng, UP, UP, [1.0, 2.5, 6], [0.4, 0.6, 0.4]) * 0.5
                      + 1.6 * (moss - 0.45)) * smoothstep(0.25, 0.5, moss)
    height = groove - leaf * (0.4 + 0.2 * clump)

    # --- colour, in linear light
    lin = srgb_to_lin(up)
    grain = fbm(rng, UP, UP, [0.45, 1.0, 2.5, 9], [0.4, 0.35, 0.25, 0.25])
    # hairline cracks: where a coherent field crosses zero, in some places only
    cn = fbm(rng, UP, UP, [5, 14], [0.6, 0.5])
    crack = smoothstep(0.07, 0.0, np.abs(cn)) * smoothstep(0.2, 0.8, fbm(rng, UP, UP, [30], [1.0]))
    wash = fbm(rng, UP, UP, [40], [1.0])
    streak = ndimage.gaussian_filter(rng.standard_normal((1, UP)), 3, mode="wrap")[0]
    streak = np.tile(streak / (streak.std() + 1e-9), (UP, 1)) \
        * np.linspace(0.6, 1.0, UP)[:, None]
    fleck = rng.random((UP, UP))
    fleck = ndimage.gaussian_filter(((fleck > 0.997) * 1.0 - (fleck < 0.002) * 1.0), 0.7) * 4
    stone_mod = (1.0 + 0.18 * grain + 0.06 * wash - 0.05 * np.clip(streak, 0, None)
                 + 0.10 * fleck) * (1.0 - 0.40 * crack)
    if flat:
        stone_mod = 1.0 + 0.03 * grain
    lin = lin * stone_mod[..., None]
    # carvings: darker in the cut, a touch lighter on its lip
    lip = np.clip(ndimage.gaussian_filter(groove, 4) - groove, 0, 1)
    lin = lin * (1.0 - 0.20 * groove)[..., None] * (1.0 + 0.25 * lip)[..., None]
    # moss: clumps of deep green and yellow-green where the original has green
    mossy = np.stack([0.10, 0.16, 0.035]) * (0.55 + 0.9 * clump)[..., None] \
        + np.stack([0.20, 0.24, 0.04]) * np.clip(fbm(rng, UP, UP, [1.2], [1.0]), 0, None)[..., None] * 0.5
    tip = smoothstep(0.3, 0.9, fbm(rng, UP, UP, [0.8], [1.0]))
    mossy = mossy * (0.75 + 0.5 * leaf)[..., None] + np.stack([0.16, 0.20, 0.03]) * (tip * leaf)[..., None]
    m = (leaf * 0.9)[..., None]
    lin = lin * (1 - m) + mossy * m * np.clip(lin.mean(-1, keepdims=True) / 0.12, 0.5, 1.1)
    out = lin_to_srgb(lin)
    # final chroma lock off the moss: hue from the wide blur, value from here
    if not flat:
        ol = out @ np.array([0.299, 0.587, 0.114])
        locked = wide * (ol / np.maximum(wl, 1e-3))[..., None]
        out = np.clip(locked * (1 - mk) + out * mk, 0, 1)
    # tone-match to the original tile's mean (per channel, gently)
    want = src.reshape(-1, 3).mean(0) * AO_COMP
    have = out.reshape(-1, 3).mean(0)
    out = np.clip(out * np.clip(want / np.maximum(have, 1e-3), 0.5, 2.0), 0, 1)
    return out, height.astype(np.float32)


def main(jsons, out_dir):
    tiles = []
    for j in jsons:
        doc = json.load(open(j))
        for f in doc["faces"]:
            if f["tile"] is None or f["mat"].startswith("pop_anim_"):
                continue
            t = tuple(f["tile"])
            if t not in tiles:
                tiles.append(t)
    page = Image.open(TEXPAGE).convert("RGB")
    atlas = np.zeros((TEX, TEX, 3))
    atlas[:] = 0.3
    height = np.zeros((TEX, TEX), np.float32)
    regions = {}
    per_row = TEX // CELL
    for i, t in enumerate(sorted(tiles)):
        rng = np.random.default_rng(SEED + 97 * t[0] + 7 * t[1])
        c, r = i % per_row, i // per_row
        rgb, h = paint(page, t, rng)
        rgb = np.pad(rgb, ((PAD, PAD), (PAD, PAD), (0, 0)), mode="edge")
        h = np.pad(h, PAD, mode="edge")
        atlas[r * CELL:(r + 1) * CELL, c * CELL:(c + 1) * CELL] = rgb
        height[r * CELL:(r + 1) * CELL, c * CELL:(c + 1) * CELL] = h
        regions["tile_%d_%d" % t] = [c, r]
    os.makedirs(out_dir, exist_ok=True)
    Image.fromarray((atlas * 255 + 0.5).astype(np.uint8)).save(os.path.join(out_dir, "monuments_atlas.png"))
    np.save(os.path.join(out_dir, "monuments_height.npy"), height)
    json.dump({"cell": CELL, "pad": PAD, "tex": TEX, "regions": regions},
              open(os.path.join(out_dir, "monuments_regions.json"), "w"))
    print("monuments atlas: %d tiles -> %s" % (len(tiles), out_dir))


if __name__ == "__main__":
    main(sys.argv[1:-1], sys.argv[-1])
