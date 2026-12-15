#!/usr/bin/env python3
"""Measure the reincarnation sparkle ring from a frame, camera-independently.

The "continuous rope vs dashed stars" argument is about two things, and only
one of them is the gap structure:

  * how much of the ring's circumference is lit, and in how many pieces
  * how BIG each sparkle is relative to the ring it sits on

Both are reported as ratios, so a 720p render and a 1080p capture compare
directly without matching the camera.

    ringstats.py <png> <x0> <y0> <x1> <y1> [--draw=out.png]

--draw writes the frame with the fitted ellipse in red. ALWAYS look at it
before believing a number (CLAUDE.md: verify your verification tool).
"""
import sys
import numpy as np
from PIL import Image, ImageFilter, ImageDraw
from collections import deque

BINS = 720          # half-degree steps around the ellipse


def sparkle_mask(im):
    a = np.array(im).astype(int)
    bg = np.array(im.filter(ImageFilter.MedianFilter(size=9))).astype(int)
    lum = a.mean(2)
    bglum = bg.mean(2)
    mx = a.max(2)
    mn = a.min(2)
    # Bright, near-neutral, and much brighter than its own surround: a sparkle
    # is small and isolated where sky and surf are broad.
    return (lum - bglum > 25) & (mx > 190) & ((mx - mn) < 70)


def fit_conic(x, y):
    A = np.column_stack([x * x, x * y, y * y, x, y])
    sol, *_ = np.linalg.lstsq(A, np.ones_like(x, dtype=float), rcond=None)
    a, b, c, d, e = sol
    return np.array([a, b, c, d, e, -1.0])


def conic_val(p, x, y):
    a, b, c, d, e, f = p
    return a * x * x + b * x * y + c * y * y + d * x + e * y + f


def ellipse_params(p):
    """centre, semi-axes and rotation of the conic, or None if not an ellipse."""
    a, b, c, d, e, f = p
    M = np.array([[2 * a, b], [b, 2 * c]])
    if np.linalg.det(M) == 0:
        return None
    cx, cy = np.linalg.solve(M, np.array([-d, -e]))
    fc = a * cx * cx + b * cx * cy + c * cy * cy + d * cx + e * cy + f
    A = np.array([[a, b / 2], [b / 2, c]])
    w, v = np.linalg.eigh(A)
    if np.any(w * -fc <= 0):
        return None
    axes = np.sqrt(-fc / w)                    # semi-axis per eigenvector
    theta = np.arctan2(v[1, 0], v[0, 0])
    return cx, cy, axes[0], axes[1], theta, v


def blob_sizes(mask):
    """Bounding-box widths of each connected lit blob, largest first."""
    seen = np.zeros(mask.shape, bool)
    H, W = mask.shape
    out = []
    for y in range(H):
        for x in range(W):
            if mask[y, x] and not seen[y, x]:
                q = deque([(y, x)])
                seen[y, x] = True
                xs, ys = [], []
                while q:
                    cy, cx = q.popleft()
                    xs.append(cx)
                    ys.append(cy)
                    for dy in (-1, 0, 1):
                        for dx in (-1, 0, 1):
                            ny, nx = cy + dy, cx + dx
                            if 0 <= ny < H and 0 <= nx < W and mask[ny, nx] \
                                    and not seen[ny, nx]:
                                seen[ny, nx] = True
                                q.append((ny, nx))
                if len(xs) >= 3:
                    out.append((max(xs) - min(xs) + 1, max(ys) - min(ys) + 1,
                                len(xs)))
    return out


def measure(path, box, draw_to=None):
    im = Image.open(path).convert("RGB").crop(box)
    m = sparkle_mask(im)
    ys, xs = np.nonzero(m)
    if len(xs) < 40:
        return None
    x = xs.astype(float)
    y = ys.astype(float)

    # Robust: fit, drop the worst third, refit. Units, cursor and terrain
    # speckle sit off the ring and are what the trim removes.
    p = fit_conic(x, y)
    for _ in range(4):
        r = np.abs(conic_val(p, x, y))
        keep = r <= np.quantile(r, 0.70)
        if keep.sum() < 40:
            break
        x, y = x[keep], y[keep]
        p = fit_conic(x, y)

    ep = ellipse_params(p)
    if ep is None:
        return None
    cx, cy, ax1, ax2, theta, v = ep
    major, minor = max(ax1, ax2), min(ax1, ax2)

    # Bin by the angle around the ellipse CENTRE — good enough for gap
    # structure, since every lit point sits on the ring by construction.
    ang = np.arctan2(y - cy, x - cx)
    idx = ((ang + np.pi) / (2 * np.pi) * BINS).astype(int) % BINS
    lit = np.zeros(BINS, bool)
    lit[idx] = True
    d = np.diff(np.concatenate([lit, lit[:1]]).astype(int))
    runs = int((d == 1).sum()) or (1 if lit.any() else 0)
    frac = float(lit.mean())

    # Sparkle SIZE relative to the ring: the scale-invariant number.
    sizes = blob_sizes(m)
    sizes.sort(key=lambda s: -s[2])
    core = sizes[:40] if len(sizes) > 40 else sizes
    mean_w = float(np.mean([s[0] for s in core])) if core else 0.0
    mean_h = float(np.mean([s[1] for s in core])) if core else 0.0

    return dict(
        major=round(major, 1), minor=round(minor, 1),
        lit_frac=round(frac, 3), pieces=runs,
        piece_deg=round(frac * 360.0 / max(runs, 1), 2),
        gap_deg=round((1 - frac) * 360.0 / max(runs, 1), 2),
        blob_w=round(mean_w, 1), blob_h=round(mean_h, 1),
        w_over_major=round(mean_w / major, 4) if major else 0,
        h_over_major=round(mean_h / major, 4) if major else 0,
        blobs=len(sizes),
    )


def draw_fit(path, box, out_path):
    im = Image.open(path).convert("RGB").crop(box)
    m = sparkle_mask(im)
    ys, xs = np.nonzero(m)
    x = xs.astype(float)
    y = ys.astype(float)
    p = fit_conic(x, y)
    for _ in range(4):
        r = np.abs(conic_val(p, x, y))
        keep = r <= np.quantile(r, 0.70)
        if keep.sum() < 40:
            break
        x, y = x[keep], y[keep]
        p = fit_conic(x, y)
    ep = ellipse_params(p)
    dr = ImageDraw.Draw(im)
    if ep:
        cx, cy, a1, a2, th, v = ep
        for t in np.linspace(0, 2 * np.pi, 900):
            px = cx + a1 * np.cos(t) * v[0, 0] + a2 * np.sin(t) * v[0, 1]
            py = cy + a1 * np.cos(t) * v[1, 0] + a2 * np.sin(t) * v[1, 1]
            dr.point((px, py), fill=(255, 0, 0))
        dr.ellipse([cx - 2, cy - 2, cx + 2, cy + 2], fill=(0, 255, 255))
    im.save(out_path)


if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    path = args[0]
    box = tuple(int(v) for v in args[1:5])
    for a in sys.argv[1:]:
        if a.startswith("--draw="):
            draw_fit(path, box, a.split("=", 1)[1])
    print(path, measure(path, box))
