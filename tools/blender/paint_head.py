"""THE SCULPTED HEAD'S TEXTURE (OURS) - painted per texel from maps baked off
the high-poly sculpt (tools/blender/make_monuments_ascension.py bakes them and
calls paint()). numpy only, so it runs inside Blender's Python.

Inputs, each H x W (x 3) float arrays over the low mesh's UV layout, in the
GAME frame (y up, the face looking down -z):
  pos     the high mesh's surface point
  nrm     its surface normal (object space)
  ao      ambient occlusion, 0..1
  curv    Cycles "pointiness": ~0.5 flat, above convex, below concave
  valid   texels the bake covered
  tiles   the original's mean tile colours (0..1 sRGB): "face" = texpage-0
          tile (5,15) (head, nose, pillar), "crown" = (6,14) (crown, spike,
          ears), "moss" = the green dither texels of (6,14)

The stone is the original's two stone colours, placed where the original
paints them, times AO_COMP (the baked AO and cavity pay it back - the same
compensation as tools/blender/paint_monuments_atlas.py), then: low mottling and
a fine grain (coherent 3D noise on the surface point, so nothing repeats and no
UV seam shows), water streaks running down vertical faces, lighter worn edges
and darker cavities from the curvature, AO, a scatter of pale and ochre lichen
and moss where water would sit (up-facing, concave, low down)."""
import numpy as np

from stone_noise import cellular_f1, fbm

AO_COMP = 1.18


def _ss(a, b, x):
    t = np.clip((x - a) / (b - a), 0.0, 1.0)
    return t * t * (3 - 2 * t)


def paint(pos, nrm, ao, curv, valid, tiles, crown_plane):
    """-> H x W x 3 sRGB 0..1. crown_plane = (point, normal): above it is the
    crown (lighter tile)."""
    H, W = ao.shape
    m = valid.reshape(-1)
    P = pos.reshape(-1, 3)[m]
    N = nrm.reshape(-1, 3)[m]
    A = ao.reshape(-1)[m]
    C = curv.reshape(-1)[m]
    face = np.array(tiles["face"])
    crown = np.array(tiles["crown"])
    moss_c = np.array(tiles["moss"])
    # which stone: the crown, the spike and the ears wear the lighter tile
    po, pn = crown_plane
    above = (P - po) @ pn
    w = _ss(-0.02, 0.03, above + 0.02 * fbm(P, 14.0, 5, 2))
    w = np.maximum(w, _ss(0.47, 0.52, np.abs(P[:, 0]) + 0.015 * fbm(P, 14.0, 6, 2)) * (P[:, 1] > 0.75))
    col = face[None, :] * (1 - w[:, None]) + crown[None, :] * w[:, None]
    col = col * AO_COMP
    # mottling and grain
    mot = fbm(P, 3.0, 31, 3)
    col = col * (1.0 + 0.20 * mot[:, None])
    # darker weathered stains, in broad patches
    stain = _ss(0.05, 0.45, fbm(P, 4.5, 33, 3))
    col = col * (1.0 - 0.28 * stain[:, None])
    warm = fbm(P, 5.0, 37, 2)
    col = col * (1.0 + 0.05 * warm[:, None] * np.array([1.0, 0.2, -0.8])[None, :])
    grain = fbm(P, 40.0, 41, 3)
    col = col * (1.0 + 0.07 * grain[:, None])
    # streaks: noise stretched down the y axis, on steep faces only
    st = fbm(P * np.array([1.0, 0.08, 1.0]), 22.0, 43, 3)
    steep = 1.0 - np.abs(N[:, 1])
    col = col * (1.0 - 0.12 * np.clip(st, 0.0, 1.0)[:, None] * steep[:, None])
    # worn edges lighter, cavities darker
    cv = (C - 0.5)
    col = col * (1.0 + np.clip(cv * 2.2, -0.35, 0.18)[:, None])
    # lichen: pale and ochre spots
    f1 = cellular_f1(P, 0.05, 47)
    sel = fbm(P, 2.5, 53, 2)
    spot = (1.0 - _ss(0.18, 0.32, f1)) * _ss(0.15, 0.45, sel)
    pale = np.array([0.80, 0.78, 0.68])
    ochre = np.array([0.66, 0.50, 0.28])
    which = (fbm(P, 9.0, 59, 1) > 0.25)[:, None]
    lc = np.where(which, ochre[None, :], pale[None, :])
    col = col * (1 - 0.45 * spot[:, None]) + lc * (0.45 * spot[:, None])
    # moss: where water sits - facing up, in cavities, low on the pillar
    wet = (np.clip(N[:, 1], 0.0, 1.0) * 0.7 + np.clip(-cv * 6.0, 0.0, 1.0) * 0.4
           + _ss(0.15, 0.0, P[:, 1]) * 0.3 + (1.0 - A) * 0.3)
    mn = fbm(P, 11.0, 61, 3)
    moss = _ss(0.62, 0.95, wet + 0.5 * mn)
    mcol = moss_c * (0.85 + 0.25 * fbm(P, 60.0, 67, 2))[:, None]
    col = col * (1 - 0.8 * moss[:, None]) + mcol * (0.8 * moss[:, None])
    # ambient occlusion last: recesses darker
    col = col * (0.30 + 0.70 * A)[:, None]
    out = np.zeros((H * W, 3))
    out[m] = np.clip(col, 0.0, 1.0)
    return out.reshape(H, W, 3)


def push_pull(img, mask):
    """Fill every texel outside `mask` from the nearest painted ones (a
    mask-weighted image pyramid, coarse levels filling fine holes), so no
    mip level of the texture ever averages in the empty background - a black
    gutter bleeds into small UV islands as dark smudges at a distance."""
    img = np.asarray(img, float)
    m = mask.astype(float)
    if img.shape[0] <= 1 or m.all():
        return img
    H, W = m.shape
    h2, w2 = (H + 1) // 2, (W + 1) // 2
    pi = np.zeros((h2 * 2, w2 * 2) + img.shape[2:])
    pm = np.zeros((h2 * 2, w2 * 2))
    pi[:H, :W] = img * m.reshape(m.shape + (1,) * (img.ndim - 2))
    pm[:H, :W] = m
    si = pi.reshape(h2, 2, w2, 2, *img.shape[2:]).sum(axis=(1, 3))
    sm = pm.reshape(h2, 2, w2, 2).sum(axis=(1, 3))
    coarse = si / np.maximum(sm, 1e-9).reshape(sm.shape + (1,) * (img.ndim - 2))
    coarse = push_pull(coarse, sm > 0)
    up = np.repeat(np.repeat(coarse, 2, axis=0), 2, axis=1)[:H, :W]
    out = img.copy()
    out[~mask] = up[~mask]
    return out

