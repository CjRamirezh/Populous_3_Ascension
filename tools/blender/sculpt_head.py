#!/usr/bin/env python3
"""THE SCULPTED STONE HEAD (OURS) - the high- and low-poly meshes for the
Ascension nodding head (obj082), as signed distance fields turned into
triangles. System Python (numpy, scipy, scikit-image):

    python3 tools/blender/sculpt_head.py <mon_obj082.json> <out.npz>

The JSON is `export_reference.py --morph` output for obj082 (+ obj083/obj084):
the original's vertices in the GAME frame (mirrored x, y up, the face looking
down -z, one unit = one cell). Everything here is placed relative to those
vertices, so the sculpt keeps the original's silhouette, proportions,
footprint and height:

  * every block of the original (pillar, head, two ears, nose slab, crown,
    spike) becomes a ROUNDED convex hull of its own corners (a log-sum-exp
    soft max over the hull's planes: flat faces stay where they were, edges
    round off by ~ROUND and only ever inward);
  * the face is modelled on the head block's own front plane: a heavy brow,
    deep-set eye sockets with carved eyeballs and lids, a projecting nose with
    nostril wings, cheeks, carved lips, a chin; the ears get a carved spiral
    ring; the crown a raised base band, engraved rings and three panels; the
    pillar raised bands, engraved rings and a ladder of glyph notches;
  * the stone itself (HIGH mesh only - it goes to the normal map): low
    frequency weathering, scalloped chisel facets (cellular noise) and a few
    hairline cracks.

The head (everything that nods) and the pillar (which does not) are SEPARATE
fields and separate meshes, as they are separate blocks in the original - the
caller moves only the head with the keyframes.

Writes <out.npz>: {head,pillar}_{hi,lo}_{v,f} (float32 verts in the game
frame, int32 triangles). make_monuments_ascension.py decimates the LOW meshes
to the triangle budget, bakes the HIGH ones into a normal map and AO.
"""
import json
import sys

import numpy as np
from scipy.ndimage import zoom
from scipy.spatial import ConvexHull
from skimage.measure import marching_cubes

from stone_noise import cellular_f1, fbm

HI_VOX = 0.0045      # cells per voxel, high mesh (the normal-map source)
LO_VOX = 0.012       # cells per voxel, low mesh (decimated afterwards)
COARSE = 0.02        # cells per voxel of the first pass (narrow band search)
BAND = 0.035         # fine evaluation only within this of the coarse surface
ROUND = 0.022        # hull edge rounding (log-sum-exp temperature)

# ------------------------------------------------------------------ primitives


def nrm(v):
    v = np.asarray(v, float)
    return v / np.linalg.norm(v)


def smin(a, b, k):
    h = np.clip(0.5 + 0.5 * (b - a) / k, 0.0, 1.0)
    return b * (1 - h) + a * h - k * h * (1 - h)


def smax(a, b, k):
    return -smin(-a, -b, k)


def hull_eq(pts):
    """Unique outward planes (n, d) of the convex hull: n.p + d <= 0 inside."""
    eq = ConvexHull(np.asarray(pts, float)).equations
    out = []
    for e in eq:
        if not any(np.allclose(e, o, atol=1e-6) for o in out):
            out.append(e)
    return np.array(out)


def soft_hull(P, eq, k=ROUND, grow=0.0):
    D = P @ eq[:, :3].T + eq[:, 3] - grow
    m = D.max(axis=1)
    return m + k * np.log(np.exp((D - m[:, None]) / k).sum(axis=1))


def ellipsoid(P, c, r):
    q = (P - c) / r
    return (np.linalg.norm(q, axis=1) - 1.0) * np.min(r)


def capsule(P, a, b, r):
    a = np.asarray(a, float)
    b = np.asarray(b, float)
    ab = b - a
    t = np.clip(((P - a) @ ab) / (ab @ ab), 0.0, 1.0)
    return np.linalg.norm(P - (a + t[:, None] * ab), axis=1) - r


def round_cone(P, a, b, r1, r2):
    """iq's sdRoundCone between spheres (a, r1) and (b, r2)."""
    a = np.asarray(a, float)
    b = np.asarray(b, float)
    ba = b - a
    l2 = ba @ ba
    rr = r1 - r2
    a2 = l2 - rr * rr
    il2 = 1.0 / l2
    pa = P - a
    y = pa @ ba
    z = y - l2
    xv = pa * l2 - np.outer(y, ba)
    x2 = (xv * xv).sum(axis=1)
    y2 = y * y * l2
    z2 = z * z * l2
    k = np.sign(rr) * rr * rr * x2
    out = (np.sqrt(x2 * a2 * il2) + y * rr) * il2 - r1
    m1 = np.sign(z) * a2 * z2 > k
    m2 = np.sign(y) * a2 * y2 < k
    out = np.where(m1, np.sqrt(x2 + z2) * il2 - r2, out)
    out = np.where(m2 & ~m1, np.sqrt(x2 + y2) * il2 - r1, out)
    return out


def engrave(d, mask, depth, k=0.004):
    """Cut `mask` (< 0 inside) into the solid d to `depth` below its surface."""
    cut = np.maximum(mask, -d - depth)
    return smax(d, -cut, k)


# ------------------------------------------------------------------ the model
class Head:
    def __init__(self, doc):
        V = np.array(doc["verts"], float)
        self.V = V
        sel = lambda ids: V[ids]
        self.eq_pillar = hull_eq(sel([0, 1, 2, 3, 48, 49, 50, 51]))
        self.eq_block = hull_eq(sel([4, 5, 6, 7, 8, 9, 10, 11]))
        self.eq_ear_r = hull_eq(sel([28, 29, 30, 31, 32, 33, 34, 35]))
        self.eq_ear_l = hull_eq(sel([24, 25, 26, 27, 36, 37, 38, 39]))
        self.eq_crown = hull_eq(sel([4, 5, 6, 7, 12, 13, 14, 15]))
        self.eq_spike = hull_eq(sel([16, 17, 18, 19, 20, 21, 22, 23]))
        # the FACE frame: the head block's front plane (corners 8/9 at the
        # chin, 4/5 at the brow line), s = x, t up the face, h out of it
        self.fo = (V[8] + V[9]) / 2
        top = (V[4] + V[5]) / 2
        self.fu = nrm(top - self.fo)
        self.fn = nrm(np.cross(self.fu, [1.0, 0.0, 0.0]))
        if self.fn[2] > 0:
            self.fn = -self.fn
        self.face_len = np.linalg.norm(top - self.fo)
        # the crown's front plane (4/5 at its foot, 12/13 at its top)
        self.co = (V[4] + V[5]) / 2
        ctop = (V[12] + V[13]) / 2
        self.cu = nrm(ctop - self.co)
        self.cn = nrm(np.cross(self.cu, [1.0, 0.0, 0.0]))
        if self.cn[2] > 0:
            self.cn = -self.cn
        self.crown_len = np.linalg.norm(ctop - self.co)
        # the head top plane (4..7), for the crown's base band
        self.tn = nrm(np.cross(V[5] - V[4], V[6] - V[4]))
        if self.tn[1] < 0:
            self.tn = -self.tn
        self.to = V[[4, 5, 6, 7]].mean(axis=0)

    def F(self, s, t, h):
        """face frame -> game frame"""
        return np.array([s, 0, 0]) + self.fo + self.fu * t + self.fn * h

    def C(self, s, t, h):
        return np.array([s, 0, 0]) + self.co + self.cu * t + self.cn * h

    def face_coords(self, P):
        R = P - self.fo
        return P[:, 0], R @ self.fu, R @ self.fn

    # -- the moving part
    def head(self, P, detail):
        F = self.F
        d = soft_hull(P, self.eq_block)
        # the jaw rounds off more than the brow line
        d = smin(d, soft_hull(P, self.eq_ear_r, 0.018), 0.05)
        d = smin(d, soft_hull(P, self.eq_ear_l, 0.018), 0.05)
        crown = soft_hull(P, self.eq_crown, 0.02)
        # the crown's base band: the crown widened a little, in a slab on the
        # head-top plane
        slab = np.abs((P - self.to) @ self.tn - 0.01) - 0.045
        band = smax(soft_hull(P, self.eq_crown, 0.012, grow=0.03), slab, 0.008)
        crown = smin(crown, band, 0.01)
        # engraved rings round the crown, parallel to the head top
        for off in (0.17, 0.27, 0.40):
            ring = np.abs((P - self.to) @ self.tn - off) - 0.010
            crown = engrave(crown, ring, 0.018)
        # three panels on the crown's front, each with a raised boss
        s_, t_, h_ = P[:, 0], (P - self.co) @ self.cu, (P - self.co) @ self.cn
        for sc in (-0.14, 0.0, 0.14):
            pan = np.maximum(np.abs(s_ - sc) - 0.045, np.abs(t_ - 0.30) - 0.07)
            crown = engrave(crown, pan, 0.025)
            crown = smin(crown, ellipsoid(P, self.C(sc, 0.30, -0.035), np.array([0.026, 0.04, 0.03])),
                         0.008)
        d = smin(d, crown, 0.02)
        spike = soft_hull(P, self.eq_spike, 0.018)
        sp_top = self.V[[20, 21, 22, 23]].mean(axis=0)
        sp_bot = self.V[[16, 17, 18, 19]].mean(axis=0)
        sax = nrm(sp_top - sp_bot)
        for off in (0.10, 0.24):
            ring = np.abs((P - sp_bot) @ sax - off) - 0.008
            spike = engrave(spike, ring, 0.014)
        d = smin(d, spike, 0.02)
        # ---- the face, on the block's front plane
        L = self.face_len
        # cheeks and chin: soft swellings
        for sx in (-1, 1):
            d = smin(d, ellipsoid(P, F(0.20 * sx, 0.33 * L, -0.045), np.array([0.11, 0.13, 0.075])), 0.03)
        d = smin(d, ellipsoid(P, F(0.0, 0.045 * L, -0.03), np.array([0.15, 0.06, 0.06])), 0.03)
        # the heavy brow: a bar over both eyes, thickest above each eye
        d = smin(d, capsule(P, F(-0.30, 0.79 * L, -0.035), F(0.30, 0.79 * L, -0.035), 0.06), 0.035)
        for sx in (-1, 1):
            d = smin(d, capsule(P, F(0.29 * sx, 0.755 * L, -0.025), F(0.05 * sx, 0.80 * L, 0.0), 0.066),
                     0.03)
        # eye sockets, deep, under the brow
        for sx in (-1, 1):
            d = smax(d, -ellipsoid(P, F(0.155 * sx, 0.635 * L, 0.035), np.array([0.125, 0.08, 0.10])), 0.02)
        # eyeballs, set back in the sockets; lids as a ring over each
        for sx in (-1, 1):
            c = F(0.155 * sx, 0.635 * L, -0.045)
            d = smin(d, ellipsoid(P, c, np.array([0.092, 0.042, 0.06])), 0.006)
            # a heavy upper lid over the top half of the eye
            d = smin(d, ellipsoid(P, F(0.155 * sx, 0.665 * L, -0.035), np.array([0.10, 0.03, 0.055])), 0.01)
            d = smax(d, -ellipsoid(P, F(0.155 * sx, 0.628 * L, 0.018), np.array([0.03, 0.024, 0.016])), 0.008)
        # the nose: a bridge from between the brows to a heavy tip, wings and
        # nostrils (the original's nose slab sets its reach)
        d = smin(d, round_cone(P, F(0.0, 0.76 * L, 0.0), F(0.0, 0.34 * L, 0.115), 0.04, 0.07), 0.03)
        d = smin(d, ellipsoid(P, F(0.0, 0.33 * L, 0.12), np.array([0.078, 0.065, 0.062])), 0.02)
        for sx in (-1, 1):
            d = smin(d, ellipsoid(P, F(0.088 * sx, 0.30 * L, 0.05), np.array([0.06, 0.052, 0.058])), 0.02)
            d = smax(d, -ellipsoid(P, F(0.052 * sx, 0.262 * L, 0.085), np.array([0.028, 0.017, 0.035])), 0.008)
        # lips: an upper lip bowed down at the middle, a full lower lip, the
        # mouth line cut between them
        for sx in (-1, 1):
            d = smin(d, capsule(P, F(0.14 * sx, 0.215 * L, 0.0), F(0.0, 0.20 * L, 0.045), 0.036), 0.02)
        d = smin(d, capsule(P, F(-0.11, 0.13 * L, 0.0), F(0.11, 0.13 * L, 0.0), 0.044), 0.02)
        d = smin(d, ellipsoid(P, F(0.0, 0.13 * L, 0.03), np.array([0.09, 0.035, 0.03])), 0.015)
        mouth = capsule(P, F(-0.14, 0.17 * L, 0.0), F(0.14, 0.17 * L, 0.0), 0.0) - 0.007
        d = engrave(d, mouth, 0.05, 0.004)
        # ears: a carved spiral ring on the outer face, and a lobe groove
        for sx, eqi in ((1, (32, 33, 34, 35)), (-1, (36, 37, 38, 39))):
            c = self.V[list(eqi)].mean(axis=0)
            y, z = P[:, 1] - c[1], P[:, 2] - c[2]
            for ay, az, w in ((0.26, 0.085, 0.014), (0.13, 0.04, 0.012)):
                rr = (np.sqrt((y / ay) ** 2 + (z / az) ** 2) - 1.0) * min(ay, az) * 1.6
                ring = np.abs(rr) - w
                d = engrave(d, ring, 0.02, 0.004)
        if detail:
            d = self.stone(P, d, seed=82)
        return d

    # -- the still part
    def pillar(self, P, detail):
        d = soft_hull(P, self.eq_pillar, 0.025)
        # THE NECK. The original leaves a gap between the pillar's top and the
        # head's underside (0.05 cell at the front, ~0.19 at the back, where
        # the underside tilts up); its flat 8-bit blocks hide it from above,
        # but the rounded sculpt read as a head floating over its pillar. A
        # stem from the pillar's top into the head's underside closes it (the
        # Meshy head carries the same); it is the pillar's, so it never nods.
        a = self.V[[0, 1, 2, 3]].mean(axis=0) - np.array([0, 0.04, 0])    # the pillar top
        b = self.V[[8, 9, 10, 11]].mean(axis=0) + np.array([0, 0.07, 0])
        d = smin(d, round_cone(P, a, b, 0.15, 0.13), 0.03)
        y = P[:, 1]
        for y0, y1 in ((0.05, 0.13), (0.60, 0.68)):
            band = np.maximum(y0 - y, y - y1)
            d = smin(d, smax(soft_hull(P, self.eq_pillar, 0.012, grow=0.022), band, 0.006), 0.008)
        for yy in (0.20, 0.53):
            d = engrave(d, np.abs(y - yy) - 0.009, 0.016)
        # the front: a ladder of glyph notches up a recessed channel
        # (front = -z; the pillar's front face is the hull plane facing -z)
        front = self.eq_pillar[np.argmin(self.eq_pillar[:, 2])]
        dist_front = P @ front[:3] + front[3]
        chan = np.maximum(np.abs(P[:, 0]) - 0.075, np.maximum(0.22 - y, y - 0.51))
        d = engrave(d, chan, 0.022)
        for k in range(4):
            yc = 0.255 + k * 0.07
            notch = np.maximum(np.abs(P[:, 0]) - 0.05, np.abs(y - yc) - 0.016)
            d = smin(d, smax(dist_front, np.maximum(notch, -dist_front - 0.03), 0.004), 0.004)
        if detail:
            d = self.stone(P, d, seed=83)
        return d

    # -- the stone: weathering, chisel facets, cracks (normal-map detail)
    def stone(self, P, d, seed):
        d = d + 0.0045 * fbm(P, 9.0, seed, 4)
        f1 = np.clip(cellular_f1(P, 0.035, seed + 5), 0.0, 1.0)
        d = d + 0.0032 * (1.0 - f1 * f1)
        c = np.abs(fbm(P, 4.0, seed + 11, 3))
        patch = np.clip((fbm(P, 2.0, seed + 23, 2) - 0.05) * 4.0, 0.0, 1.0)
        # a crack is the noise's zero set, so where that set runs nearly
        # parallel to the surface it would spall a whole patch: keep them
        # narrow and shallow
        crack = np.clip(1.0 - c / 0.010, 0.0, 1.0) ** 2 * patch
        return d + 0.005 * crack


# ------------------------------------------------------------------ meshing
def mesh_field(fn, lo, hi, vox, coarse=COARSE):
    lo = np.asarray(lo, float)
    hi = np.asarray(hi, float)
    # pass 1: coarse
    nc = np.ceil((hi - lo) / coarse).astype(int) + 1
    axes = [lo[i] + np.arange(nc[i]) * coarse for i in range(3)]
    G = np.stack(np.meshgrid(*axes, indexing="ij"), axis=-1).reshape(-1, 3)
    dc = fn(G).reshape(nc)
    # pass 2: fine, only near the coarse surface
    nf = np.ceil((hi - lo) / vox).astype(int) + 1
    up = zoom(dc, [(nf[i] - 1) / (nc[i] - 1) for i in range(3)], order=1)
    up = up[:nf[0], :nf[1], :nf[2]]
    if up.shape != tuple(nf):
        pad = [(0, nf[i] - up.shape[i]) for i in range(3)]
        up = np.pad(up, pad, mode="edge")
    field = up.astype(np.float32)
    idx = np.argwhere(np.abs(up) < BAND)
    for s in range(0, len(idx), 400000):
        ii = idx[s:s + 400000]
        Pts = lo + ii * vox
        field[ii[:, 0], ii[:, 1], ii[:, 2]] = fn(Pts)
    # close the borders so every surface is watertight
    field[[0, -1], :, :] = 1.0
    field[:, [0, -1], :] = 1.0
    field[:, :, [0, -1]] = 1.0
    v, f, _, _ = marching_cubes(field, 0.0, spacing=(vox, vox, vox))
    v = v + lo
    # skimage's default (gradient "descent") winds faces counter-clockwise
    # seen from the LOW side of the field - outside, for a distance field
    return v.astype(np.float32), f.astype(np.int32)


def main(src, out):
    doc = json.load(open(src))
    h = Head(doc)
    V = h.V
    m = 0.06
    hlo = [V[:, 0].min() - m, 0.745, V[:, 2].min() - m]
    hhi = [V[:, 0].max() + m, V[:, 1].max() + m, V[:, 2].max() + m]
    plo = [V[:, 0].min() - m, -0.02, V[:, 2].min() - m]
    phi = [V[:, 0].max() + m, 1.10, V[:, 2].max() + m]    # up to the neck's top
    res = {}
    for name, fn, lo, hi in (("head", h.head, hlo, hhi), ("pillar", h.pillar, plo, phi)):
        for tag, vox, detail in (("hi", HI_VOX, True), ("lo", LO_VOX, False)):
            v, f = mesh_field(lambda P: fn(P, detail), lo, hi, vox)
            if name == "pillar":
                # flat ground contact: the pillar's foot stays at y = 0
                v[:, 1] = np.maximum(v[:, 1], 0.0)
            res["%s_%s_v" % (name, tag)] = v
            res["%s_%s_f" % (name, tag)] = f
            print("SCULPT %s %s: %d verts %d tris bbox %s %s" % (
                name, tag, len(v), len(f), v.min(0).round(3), v.max(0).round(3)))
    # the original's stone colours, for tools/blender/paint_head.py: the mean
    # of each tile the original paints these parts with, and the green dither
    # texels of the crown's tile (its moss), pushed a little greener
    from PIL import Image
    import os
    root = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
    page = np.asarray(Image.open(os.path.join(root, "gamedata", "models", "texpage-0.png"))
                      .convert("RGB")).astype(float) / 255.0

    def tile(c, r):
        return page[r * 34 + 1:r * 34 + 33, c * 34 + 1:c * 34 + 33].reshape(-1, 3)
    t = tile(6, 14)
    green = t[(t[:, 1] > t[:, 0] + 5 / 255) & (t[:, 1] > t[:, 2])]
    res["tile_face"] = tile(5, 15).mean(axis=0)
    res["tile_crown"] = t.mean(axis=0)
    res["tile_moss"] = green.mean(axis=0) * np.array([0.85, 1.0, 0.7])
    np.savez_compressed(out, **res)


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
