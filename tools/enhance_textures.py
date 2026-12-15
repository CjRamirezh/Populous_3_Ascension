#!/usr/bin/env python3
"""Build enhanced ground materials from the original 32x32 BL320 tiles.

    tools/enhance_textures.py <extracted-game-dir> [out-dir] [themes...]

The original ground tiles are 32x32 palettised texels. Faithfully rendered they
look right in aggregate but have nothing to show up close: at any useful zoom a
texel is several screen pixels, and the texture reads as coloured mush.

This produces, per ground tile:

  hi_<theme>_<tile>_albedo.png   4x upscale, 128x128, wrapping
  hi_<theme>_<tile>_normal.png   tangent-space normal map, 128x128, wrapping

Everything is derived from the original texels — nothing is drawn by hand — but
the result is emphatically NOT what 1998 displayed. It is a toggle:
`--gfx terrain_quality=original` keeps the raw 32x32 tiles.

Method:

1. Catmull-Rom upscale with WRAPPING taps. Bilinear leaves visible diamonds at
   this ratio; nearest keeps the blockiness we are trying to lose. Catmull-Rom
   overshoots slightly at edges, which reads as gentle relief rather than mush.
2. Damp the arc band, which is what reads as repeating "spirals".
3. Re-inject high-frequency grain, as fractal value noise modulating luminance
   only. The upscale is necessarily smooth, and smooth ground looks like
   plastic; this restores a surface without touching hue. Amplitude follows the
   source's local contrast only WEAKLY: keying it strongly re-embossed the arcs
   through the normal map, undoing step 2.
4. Derive a normal map by Sobel over the GRAIN FIELD ONLY, wrapping. Not
   from the albedo — see normal_map() for why that looks like fish scales.

Pure standard library, like every other tool here.
"""
import math
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from popdata import (TEX_PAGE_W, load_palette, load_texture_page,  # noqa: E402
                     tile_origin, write_png)

SCALE = 4                 # 32 -> 128
GRAIN_OCTAVES = 4
GRAIN_AMPLITUDE = 0.16    # peak luminance modulation, before local scaling
NORMAL_STRENGTH = 5.0     # the grain field is small in amplitude, so this is high
# The arcs ("spirals") are the tile's dominant feature and repeat everywhere.
# Stochastic tiling scatters them but cannot remove them — they are in the art.
# The enhanced texture is allowed to depart from 1998, so it damps them: keep
# the fine grain at full strength, pull the large-scale shapes toward the tile's
# mean. 1.0 would leave them untouched, 0.0 would erase all structure.
#
# These were tuned against tiles 4/68, whose single loudest repeating feature
# turned out to be the placement marker's corner arc rather than ground art (see
# GROUND_TILES). The fill tiles still carry real large-scale swirl, so the
# damping still has a job, but the amount is no longer fitted to anything —
# revisit it against 15/79 rather than treating these two numbers as decoded.
ARC_BLUR = 6              # radius separating "arc" scale from "grain" scale
ARC_CONTRAST = 0.42       # how much of the arc structure survives
GRAIN_KEEP = 1.25         # slight boost to what is left

# Ground fill tiles. These must agree with render/TerrainMaterial.gd's
# GRASS_TILE / DIRT_TILE / ROCK_TILE — the renderer looks the enhanced files up
# by tile id, so a mismatch here silently drops it back to the raw 32x32 art.
#
# 15 = olive fill, 79 = the same fill in bare earth. NOT 4/68, which are the
# ONE-INSIDE-CORNER pieces of the build-placement marker's marching-squares set
# and carry a painted arc in one quadrant. The plain interior fill is slot +7 of
# the row AFTER each theme-coloured row, because the engine's 16-case switch
# (FUN_00474ba0) spans two atlas rows. See render/TerrainMaterial.gd and the
# CORRECTION in docs/formats/landscape.md.
#
# 78 = plain grey-green stone, the cliff material. It lives outside the
# theme-coloured rows, so it looks the same in every world — which is correct:
# only rows 0/6/8 recolour (landscape.md).
GROUND_TILES = [15, 79, 78]
# Every theme the game ships a BL320 page for (0-9, a-z): campaign and UW levels
# use 26 of the 36, and a theme with no enhanced set falls back to the raw tiles
# with a warning.
DEFAULT_THEMES = list("0123456789abcdefghijklmnopqrstuvwxyz")


def load_tile(page, palette, n):
    """One 32x32 tile as a list of (r, g, b) rows."""
    ox, oy = tile_origin(n)
    return [[palette[page[(oy + y) * TEX_PAGE_W + ox + x]] for x in range(32)]
            for y in range(32)]


def _catmull(p0, p1, p2, p3, t):
    return 0.5 * ((2 * p1) + (-p0 + p2) * t
                  + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t * t
                  + (-p0 + 3 * p1 - 3 * p2 + p3) * t * t * t)


def upscale(tile, scale=SCALE):
    """Catmull-Rom upscale with wrapping taps, so the result still tiles."""
    n = len(tile)
    m = n * scale
    out = [[(0, 0, 0)] * m for _ in range(m)]
    for y in range(m):
        fy = (y + 0.5) / scale - 0.5
        iy = math.floor(fy)
        ty = fy - iy
        for x in range(m):
            fx = (x + 0.5) / scale - 0.5
            ix = math.floor(fx)
            tx = fx - ix
            px = []
            for c in range(3):
                cols = []
                for dy in range(-1, 3):
                    row = tile[(iy + dy) % n]
                    cols.append(_catmull(row[(ix - 1) % n][c], row[ix % n][c],
                                         row[(ix + 1) % n][c],
                                         row[(ix + 2) % n][c], tx))
                v = _catmull(cols[0], cols[1], cols[2], cols[3], ty)
                px.append(max(0, min(255, int(round(v)))))
            out[y][x] = tuple(px)
    return out


def _hash2(x, y, seed):
    h = (x * 374761393 + y * 668265263 + seed * 144665) & 0xFFFFFFFF
    h = ((h ^ (h >> 13)) * 1274126177) & 0xFFFFFFFF
    return ((h ^ (h >> 16)) & 0xFFFF) / 65535.0


def _value_noise(x, y, period, seed):
    """Wrapping value noise on a lattice of `period` cells."""
    fx, fy = x * period, y * period
    ix, iy = int(fx), int(fy)
    tx, ty = fx - ix, fy - iy
    tx = tx * tx * (3 - 2 * tx)
    ty = ty * ty * (3 - 2 * ty)
    a = _hash2(ix % period, iy % period, seed)
    b = _hash2((ix + 1) % period, iy % period, seed)
    c = _hash2(ix % period, (iy + 1) % period, seed)
    d = _hash2((ix + 1) % period, (iy + 1) % period, seed)
    return (a * (1 - tx) + b * tx) * (1 - ty) + (c * (1 - tx) + d * tx) * ty


def local_contrast(tile):
    """Per-source-texel spread of luminance in its 3x3 neighbourhood, 0..1.

    Used to keep injected grain where the original art is already busy.
    """
    n = len(tile)

    def lum(r, c):
        p = tile[r % n][c % n]
        return 0.299 * p[0] + 0.587 * p[1] + 0.114 * p[2]

    out = [[0.0] * n for _ in range(n)]
    peak = 1e-6
    for y in range(n):
        for x in range(n):
            vals = [lum(y + dy, x + dx) for dy in (-1, 0, 1) for dx in (-1, 0, 1)]
            out[y][x] = max(vals) - min(vals)
            peak = max(peak, out[y][x])
    return [[v / peak for v in row] for row in out]


def add_grain(img, contrast, seed=1):
    """Fractal luminance grain, amplitude modulated by the source's busyness.

    Returns (image, grain_field). The field is the surface height this grain
    stands for, and it is the ONLY thing the normal map is built from — see
    normal_map().
    """
    m = len(img)
    n = len(contrast)
    out = [[(0, 0, 0)] * m for _ in range(m)]
    field = [[0.0] * m for _ in range(m)]
    for y in range(m):
        for x in range(m):
            u, v = x / m, y / m
            amp, total, g = 1.0, 0.0, 0.0
            period = 8
            for o in range(GRAIN_OCTAVES):
                g += amp * (_value_noise(u, v, period, seed + o) - 0.5)
                total += amp
                amp *= 0.5
                period *= 2
            g = (g / total) * 2.0
            k = 0.80 + 0.20 * contrast[(y * n) // m][(x * n) // m]
            field[y][x] = g * k
            f = 1.0 + g * GRAIN_AMPLITUDE * k
            r, gg, b = img[y][x]
            out[y][x] = (max(0, min(255, int(r * f))),
                         max(0, min(255, int(gg * f))),
                         max(0, min(255, int(b * f))))
    return out, field


def _blur_wrap(field, radius):
    """Separable box blur with wrapping, so the result still tiles."""
    m = len(field)
    k = radius * 2 + 1
    tmp = [[0.0] * m for _ in range(m)]
    for y in range(m):
        row = field[y]
        acc = sum(row[x % m] for x in range(-radius, radius + 1))
        for x in range(m):
            tmp[y][x] = acc / k
            acc += row[(x + radius + 1) % m] - row[(x - radius) % m]
    out = [[0.0] * m for _ in range(m)]
    for x in range(m):
        acc = sum(tmp[y % m][x] for y in range(-radius, radius + 1))
        for y in range(m):
            out[y][x] = acc / k
            acc += tmp[(y + radius + 1) % m][x] - tmp[(y - radius) % m][x]
    return out


def damp_arcs(img, radius=ARC_BLUR, arc=ARC_CONTRAST, grain=GRAIN_KEEP):
    """Split into arc-scale and grain-scale bands and rebalance them.

    The tile's concentric arcs read as an obvious repeating motif at any
    sensible texture scale — they are what "I can see the spirals" means. They
    cannot be tiled away, because every copy of the tile contains them. Damping
    the band they live in keeps the tile's colour and grain and loses the motif.
    """
    m = len(img)
    mean = [sum(img[y][x][c] for y in range(m) for x in range(m)) / (m * m)
            for c in range(3)]
    out = [[(0, 0, 0)] * m for _ in range(m)]
    for c in range(3):
        chan = [[float(img[y][x][c]) for x in range(m)] for y in range(m)]
        low = _blur_wrap(chan, radius)
        for y in range(m):
            for x in range(m):
                lo = mean[c] + (low[y][x] - mean[c]) * arc
                hi = (chan[y][x] - low[y][x]) * grain
                v = int(round(lo + hi))
                px = out[y][x]
                out[y][x] = (v if c == 0 else px[0],
                             v if c == 1 else px[1],
                             v if c == 2 else px[2])
    return [[tuple(max(0, min(255, v)) for v in px) for px in row] for row in out]


def normal_map(field, strength=NORMAL_STRENGTH):
    """Sobel over the GRAIN FIELD, wrapping. RGB, +Z up, 0.5-biased.

    Deriving the normal from the albedo's luminance is the obvious move and it
    is wrong. The ground art's dominant features are big concentric arcs, and
    Sobel turns every arc edge into a ridge: the terrain comes out looking like
    fish scales. High-passing first does not save it either, because those edges
    are sharp and survive any high-pass.

    The arcs are a change of MATERIAL, not of height — they should be colour and
    nothing else. The injected grain is the only part of this texture that
    genuinely stands for surface relief, so it is the only part that shapes the
    normal.
    """
    m = len(field)

    def h(y, x):
        return field[y % m][x % m]

    out = [[(128, 128, 255)] * m for _ in range(m)]
    for y in range(m):
        for x in range(m):
            gx = (h(y - 1, x + 1) + 2 * h(y, x + 1) + h(y + 1, x + 1)
                  - h(y - 1, x - 1) - 2 * h(y, x - 1) - h(y + 1, x - 1))
            gy = (h(y + 1, x - 1) + 2 * h(y + 1, x) + h(y + 1, x + 1)
                  - h(y - 1, x - 1) - 2 * h(y - 1, x) - h(y - 1, x + 1))
            nx, ny, nz = -gx * strength, -gy * strength, 1.0
            inv = 1.0 / math.sqrt(nx * nx + ny * ny + nz * nz)
            out[y][x] = (int((nx * inv * 0.5 + 0.5) * 255),
                         int((ny * inv * 0.5 + 0.5) * 255),
                         int((nz * inv * 0.5 + 0.5) * 255))
    return out


def to_rgba(img):
    m = len(img)
    buf = bytearray(m * m * 4)
    i = 0
    for row in img:
        for r, g, b in row:
            buf[i] = r; buf[i + 1] = g; buf[i + 2] = b; buf[i + 3] = 255
            i += 4
    return bytes(buf)


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    game = sys.argv[1]
    out = sys.argv[2] if len(sys.argv) > 2 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "..", "gamedata")
    dest = os.path.join(os.path.abspath(out), "landscape")
    os.makedirs(dest, exist_ok=True)
    themes = sys.argv[3:] or DEFAULT_THEMES
    data = os.path.join(game, "data")

    made = 0
    for theme in themes:
        page_path = os.path.join(data, "BL320-%s.DAT" % theme.upper())
        if not os.path.exists(page_path):
            page_path = os.path.join(data, "bl320-%s.dat" % theme.lower())
        pal_path = os.path.join(data, "pal0-%s.dat" % theme.lower())
        if not (os.path.exists(page_path) and os.path.exists(pal_path)):
            print("skip theme %s: missing page or palette" % theme)
            continue
        page = load_texture_page(page_path)
        palette = load_palette(pal_path)
        for n in GROUND_TILES:
            tile = load_tile(page, palette, n)
            big, grain = add_grain(upscale(tile), local_contrast(tile), seed=n)
            big = damp_arcs(big)
            nrm = normal_map(grain)
            size = len(big)
            write_png(os.path.join(dest, "hi_%s_%d_albedo.png" % (theme, n)),
                      size, size, to_rgba(big))
            write_png(os.path.join(dest, "hi_%s_%d_normal.png" % (theme, n)),
                      size, size, to_rgba(nrm))
            made += 2
            print("hi_%s_%d: %dx%d albedo + normal" % (theme, n, size, size))
    print("enhanced textures: %d files in %s" % (made, dest))
    return 0


if __name__ == "__main__":
    sys.exit(main())
