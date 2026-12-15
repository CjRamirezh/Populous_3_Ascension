#!/usr/bin/env python3
"""Generate the Ascension ground's own textures (OURS, not derived from the
original game, so CLAUDE.md rule 3's reproducibility duty does not apply; the
script is kept anyway so the art can be re-made and tuned).

    python3 tools/make_ground_art.py [noise] [detail]      (default: both)

Writes into ascension/ground/:

  noise.png        256x256 RGBA8, every channel tileable. The terrain shader
                   (render/ground_plus.gdshaderinc) reads it with repeat, at
                   whole-number repeats over the 128-cell torus, so the world
                   seam never shows.
                     R  macro variation: slow lush/dry patches (base lattice 12
                        across, one octave above it)
                     G  cloud shadows (base lattice 7 across, two octaves above)
                     B  mid noise for ragged edges (lattice 32 + 64)
                     A  a second mid noise, decorrelated from B (apron fray,
                        material break-up)

  detail_<m>.png   256x256 RGBA8 per material m in grass, soil, sand, snow
                   (render/GroundPlus.gd packs them into one Texture2DArray):
                     R  luminance about mid-grey (128 = no change)
                     G  height 0..255 (for the height-window blend)
                     B  normal x, A  normal y  (128 = flat), from the height
                   All tileable and motif-free: fine structure at one scale
                   only, so the shader's two-scale sampling is enough to hide
                   the repeat.

All randomness is seeded: the same script writes the same bytes.
"""
import os
import sys

import numpy as np
from PIL import Image

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "ascension", "ground")


def vnoise(size, lattice, rng):
    """Tileable value noise: `lattice` random points across, quintic weights."""
    g = rng.random((lattice, lattice))
    x = np.arange(size) * (lattice / size)
    i0 = np.floor(x).astype(int) % lattice
    i1 = (i0 + 1) % lattice
    f = x - np.floor(x)
    u = f * f * f * (f * (f * 6 - 15) + 10)
    a = g[np.ix_(i0, i0)]
    b = g[np.ix_(i0, i1)]
    c = g[np.ix_(i1, i0)]
    d = g[np.ix_(i1, i1)]
    ux = u[None, :]
    uy = u[:, None]
    return (a * (1 - ux) + b * ux) * (1 - uy) + (c * (1 - ux) + d * ux) * uy


def fbm(size, lattices, weights, rng):
    out = np.zeros((size, size))
    for lat, w in zip(lattices, weights):
        out += w * vnoise(size, lat, rng)
    return out / sum(weights)


def stretch(a, lo=0.02, hi=0.98):
    """Spread to 0..1 between two quantiles (keeps the 8-bit range used)."""
    q0, q1 = np.quantile(a, [lo, hi])
    return np.clip((a - q0) / max(q1 - q0, 1e-9), 0, 1)


def to8(a):
    return np.clip(np.round(a * 255), 0, 255).astype(np.uint8)


def make_noise():
    rng = np.random.default_rng(20261114)
    n = 256
    r = stretch(fbm(n, [12, 32], [0.65, 0.35], rng))
    g = stretch(fbm(n, [7, 16, 40], [0.6, 0.28, 0.12], rng))
    b = stretch(fbm(n, [32, 64], [0.65, 0.35], rng))
    a = stretch(fbm(n, [32, 64], [0.65, 0.35], rng))
    img = np.dstack([to8(r), to8(g), to8(b), to8(a)])
    Image.fromarray(img, "RGBA").save(os.path.join(OUT, "noise.png"))
    print("noise.png", img.shape)


# --- detail layers ---------------------------------------------------------------

def tile_blur(a, r):
    """Box blur with wrap, radius r texels, applied twice (about a gaussian)."""
    for _ in range(2):
        acc = np.zeros_like(a)
        for d in range(-r, r + 1):
            acc += np.roll(a, d, 0)
        a = acc / (2 * r + 1)
        acc = np.zeros_like(a)
        for d in range(-r, r + 1):
            acc += np.roll(a, d, 1)
        a = acc / (2 * r + 1)
    return a


def strokes(n, count, length, rng, angle_mean=None, angle_spread=np.pi, width=1.0):
    """Short soft strokes splatted with wrap: blades, twigs, ripples' breaks."""
    h = np.zeros((n, n))
    xs = rng.random(count) * n
    ys = rng.random(count) * n
    if angle_mean is None:
        ang = rng.random(count) * 2 * np.pi
    else:
        ang = angle_mean + (rng.random(count) - 0.5) * angle_spread
    amp = 0.4 + 0.6 * rng.random(count)
    ln = length * (0.6 + 0.8 * rng.random(count))
    for k in range(count):
        steps = int(max(2, ln[k] * 1.5))
        t = np.linspace(-0.5, 0.5, steps)
        px = (xs[k] + np.cos(ang[k]) * t * ln[k])
        py = (ys[k] + np.sin(ang[k]) * t * ln[k])
        w = amp[k] * (1 - (2 * t) ** 2)          # tapered ends
        ix = np.floor(px).astype(int)
        iy = np.floor(py).astype(int)
        fx = px - ix
        fy = py - iy
        for dx, dy, ww in ((0, 0, (1 - fx) * (1 - fy)), (1, 0, fx * (1 - fy)),
                           (0, 1, (1 - fx) * fy), (1, 1, fx * fy)):
            np.add.at(h, ((iy + dy) % n, (ix + dx) % n), w * ww * width)
    return h


def blobs(n, count, radius, rng):
    """Soft round bumps with wrap: pebbles, clods, crust plates."""
    h = np.zeros((n, n))
    yy, xx = np.mgrid[0:n, 0:n]
    for _ in range(count):
        cx, cy = rng.random(2) * n
        r = radius * (0.5 + rng.random())
        dx = (xx - cx + n / 2) % n - n / 2
        dy = (yy - cy + n / 2) % n - n / 2
        d2 = (dx * dx + dy * dy) / (r * r)
        h = np.maximum(h, np.clip(1 - d2, 0, 1) ** 0.7 * (0.5 + 0.5 * rng.random()))
    return h


def pack(height, lum_gain, name, normal_gain=2.0):
    """height 0..1 -> RGBA (luminance about 128, height, normal x, normal y)."""
    h = stretch(height, 0.01, 0.99)
    # Luminance follows height (tips and crests catch the light, gaps are dark),
    # high-passed so the layer's mean stays at mid-grey over any few texels and
    # the layer can never shift the ground's own tone.
    lum = h - tile_blur(h, 12)
    lum = lum / max(np.abs(lum).max(), 1e-9)
    lum = 0.5 + 0.5 * np.clip(lum * lum_gain, -1, 1)
    lum += 0.5 - lum.mean()
    nx = (np.roll(h, 1, 1) - np.roll(h, -1, 1)) * normal_gain
    ny = (np.roll(h, 1, 0) - np.roll(h, -1, 0)) * normal_gain
    img = np.dstack([to8(lum), to8(h), to8(0.5 + 0.5 * np.clip(nx, -1, 1)),
                     to8(0.5 + 0.5 * np.clip(ny, -1, 1))])
    Image.fromarray(img, "RGBA").save(os.path.join(OUT, "detail_%s.png" % name))
    print("detail_%s.png" % name, "lum mean %.1f sd %.1f" % (img[..., 0].mean(), img[..., 0].std()))


def make_detail():
    n = 256
    # GRASS: many short blades in every direction over soft clumps. The tile is
    # sampled at ~1 repeat per 2 cells up close, so a blade is ~1/20 of a cell.
    rng = np.random.default_rng(101)
    g = strokes(n, 5200, 11.0, rng) * 0.7
    g = tile_blur(g, 1) + 0.55 * stretch(fbm(n, [10, 24], [0.6, 0.4], rng))
    pack(g, 1.5, "grass")
    # SOIL: grit, a scatter of small stones, faint cracks.
    rng = np.random.default_rng(202)
    s = 0.5 * stretch(fbm(n, [40, 96], [0.5, 0.5], rng)) + 0.75 * blobs(n, 260, 5.0, rng) \
        + 0.25 * stretch(fbm(n, [8, 20], [0.6, 0.4], rng))
    crack = np.abs(fbm(n, [9, 22], [0.6, 0.4], rng) - 0.5)
    s -= 0.35 * np.clip(1 - crack / 0.02, 0, 1)
    pack(tile_blur(s, 1), 1.4, "soil")
    # SAND: fine grain first, under low wind ripples that wander and break
    # (many and faint: a ripple must not read as a motif when the tile repeats).
    rng = np.random.default_rng(303)
    yy, xx = np.mgrid[0:n, 0:n] / n
    bend = (fbm(n, [4, 9], [0.7, 0.3], rng) - 0.5) * 1.2
    rip = 0.5 + 0.5 * np.sin(2 * np.pi * (17 * yy + 3 * xx + bend))
    rip = rip * (0.35 + 0.65 * stretch(fbm(n, [7, 16], [0.6, 0.4], rng), 0.1, 0.9))
    sd = 0.45 * rip + 0.45 * rng.random((n, n)) + 0.35 * stretch(fbm(n, [64, 128], [0.5, 0.5], rng))
    pack(tile_blur(sd, 1), 1.2, "sand", 1.6)
    # SNOW: soft wind drifts (smooth, no creases) with a faint sparkle grain.
    rng = np.random.default_rng(404)
    sn = tile_blur(stretch(fbm(n, [9, 20, 44], [0.5, 0.3, 0.2], rng)), 3)
    sn = 0.85 * stretch(sn) + 0.15 * rng.random((n, n))
    pack(tile_blur(sn, 1), 1.0, "snow", 1.4)


if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    what = sys.argv[1:] or ["noise", "detail"]
    if "noise" in what:
        make_noise()
    if "detail" in what:
        make_detail()
