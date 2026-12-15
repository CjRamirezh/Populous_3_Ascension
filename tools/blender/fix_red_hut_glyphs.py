# REPAINT THE WALL GLYPHS AND WINDOWS of the red tribe's large hut (Meshy
# "Twin Thatched Tribal" dwelling, ascension/meshy/dwelling_red_design1_v1/).
# OUR art (CLAUDE.md rule 3 exemption); this script is the record of the edit.
#
# Meshy's texture smeared the red wall glyphs (a pointed oval with a flame
# crown and a stick figure) into blurry streaks and left most windows (a dark
# shield-shaped opening with a light cross) missing or smudged. Its UV atlas
# is ~thousands of tiny islands, so nothing can be repaired in UV space: a
# glyph is cut across dozens of islands. Instead every texel is given its 3D
# position (by rasterising the mesh's own triangles into UV space), the clay
# wall is unrolled into a 2D strip (arc length round the wall loop x height),
# the old smudges are cleaned out there and crisp vector decals are drawn
# there, and the result is written back to the texels. Nothing else changes:
# same mesh, same UVs, same normal/roughness maps; only the base-colour JPEG
# inside the GLB is replaced, every other byte of the file is carried over.
#
# Plain Python 3 (numpy, scipy, Pillow, scikit-image); no Blender needed:
#
#   python3 tools/blender/fix_red_hut_glyphs.py [in.glb [out.glb]] [--debug DIR]
#
# Defaults: the dwelling above -> <same name>_fixed.glb beside it.
# --debug writes the unrolled wall strip before/after and the new texture.
#
# The decal SITES below were chosen by reading the unrolled strip: Meshy's
# own glyph/window positions are kept, and blank clay panels get the type the
# concept art's glyph/window alternation gives them.
import io
import json
import os
import struct
import sys

import numpy as np
from PIL import Image, ImageDraw
from scipy import ndimage as nd
from scipy.spatial import cKDTree
from skimage import measure

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
DEFAULT_IN = os.path.join(
    ROOT, "ascension", "meshy", "dwelling_red_design1_v1",
    "Meshy_AI_Twin_Thatched_Tribal__1102152113_texture.glb")

# ---- the wall (model units; glTF axes, +Y up, door side +Z) -----------------
WALL_Y = (-0.30, -0.03)       # clay band used to find the wall outline
STRIP_Y = (-0.33, 0.0)        # texels considered for painting
WALL_BOX = (0.66, 0.85)       # |x|, |z| limits: excludes the fence ring

# ---- decal sites: ((x, z) on the wall seen from above, kind) -----------------
# G = glyph, W = window, C = clean the old smudges only. Each G/W is centred
# on a clay panel between two posts. The door is at about (-0.17, -0.13),
# facing +z. The wall is one shell seen from both sides, so a decal also
# shows (mirrored) on the inside, e.g. through the door.
SITES = [
    ((+0.378, +0.466), "G"),  # right hut, front               (Meshy glyph)
    ((+0.140, +0.348), "W"),  # right hut, front-left          (Meshy window)
    ((+0.127, +0.062), "G"),  # right hut, west, inside the L
    ((+0.062, -0.127), "W"),  # beside the door
    ((-0.397, -0.228), "G"),  # left hut, front-left           (Meshy glyph)
    ((-0.422, -0.428), "W"),  # left hut, west                 (Meshy window)
    ((-0.302, -0.597), "W"),  # left hut, back-left
    ((-0.116, -0.627), "G"),  # left hut, back                 (Meshy glyph)
    ((+0.055, -0.587), "W"),  # back
    ((+0.359, -0.533), "G"),  # back-right
    ((+0.502, -0.401), "W"),  # right hut, back-right
    ((+0.617, +0.086), "W"),  # right hut, east
    ((+0.617, +0.353), "G"),  # right hut, east-front          (Meshy glyph)
    ((+0.563, +0.416), "C"),  # clean only: a grey smear on the corner post's flank
]
# Heights are depths below y = 0. The clay shows from ~0.06 (above that the
# wall top is in the eave's baked shadow) to ~0.25, where the base stones start.
GLYPH_H = 0.165               # glyph height (units); width = GLYPH_H / 1.5
GLYPH_TOP = 0.073
WIN_H = 0.100                 # window height; width = WIN_H * 0.66
WIN_TOP = 0.080
GLYPH_RGB = (196, 52, 30)     # median of the concept glyph's strokes
WIN_DARK = (34, 24, 19)
WIN_RIM = (96, 66, 44)
WIN_CROSS = (206, 186, 150)

STRIP_RES = 0.0005            # decal raster, units per pixel
CLEAN_RES = 0.0025            # cleanup raster


# ============================================================================ GLB
def read_glb(path):
    d = open(path, "rb").read()
    jl = struct.unpack("<I", d[12:16])[0]
    j = json.loads(d[20:20 + jl])
    base = 20 + jl + 8
    return d, j, base


def accessor(d, j, base, i):
    a = j["accessors"][i]
    bv = j["bufferViews"][a["bufferView"]]
    n = {"SCALAR": 1, "VEC2": 2, "VEC3": 3}[a["type"]]
    dt = {5126: np.float32, 5125: np.uint32, 5123: np.uint16}[a["componentType"]]
    o = base + bv.get("byteOffset", 0) + a.get("byteOffset", 0)
    arr = np.frombuffer(d, dt, a["count"] * n, o)
    return arr.reshape(-1, n) if n > 1 else arr


def image_bytes(d, j, base, image_index):
    bv = j["bufferViews"][j["images"][image_index]["bufferView"]]
    o = base + bv.get("byteOffset", 0)
    return d[o:o + bv["byteLength"]]


def write_glb_with_image(src, dst, image_index, new_bytes, mime):
    """Copy src to dst with one image's bytes replaced; buffer re-laid out."""
    d, j, base = read_glb(src)
    jl = struct.unpack("<I", d[12:16])[0]
    binlen = struct.unpack("<I", d[20 + jl:24 + jl])[0]
    blob = d[base:base + binlen]
    target = j["images"][image_index]["bufferView"]
    j["images"][image_index]["mimeType"] = mime
    out = bytearray()
    for i, bv in enumerate(j["bufferViews"]):
        o = bv.get("byteOffset", 0)
        data = new_bytes if i == target else blob[o:o + bv["byteLength"]]
        while len(out) % 4:
            out.append(0)
        bv["byteOffset"] = len(out)
        bv["byteLength"] = len(data)
        out += data
    while len(out) % 4:
        out.append(0)
    j["buffers"][0]["byteLength"] = len(out)
    js = json.dumps(j, separators=(",", ":")).encode()
    js += b" " * ((4 - len(js) % 4) % 4)
    with open(dst, "wb") as f:
        f.write(struct.pack("<III", 0x46546C67, 2, 12 + 8 + len(js) + 8 + len(out)))
        f.write(struct.pack("<II", len(js), 0x4E4F534A))
        f.write(js)
        f.write(struct.pack("<II", len(out), 0x004E4942))
        f.write(out)


# ===================================================================== RASTER
def rasterise(pos, uv, nrm, idx, size):
    """Per-texel 3D position and normal (texel centres; v=0 is row 0)."""
    T = uv[idx].astype(np.float64) * size
    x0 = np.floor(T[..., 0].min(1) - 0.5).astype(int)
    x1 = np.ceil(T[..., 0].max(1) - 0.5).astype(int)
    y0 = np.floor(T[..., 1].min(1) - 0.5).astype(int)
    y1 = np.ceil(T[..., 1].max(1) - 0.5).astype(int)
    k = np.maximum(x1 - x0 + 1, y1 - y0 + 1)
    ax, ay, bx, by, cx, cy = (T[:, 0, 0], T[:, 0, 1], T[:, 1, 0], T[:, 1, 1],
                              T[:, 2, 0], T[:, 2, 1])
    den = (by - cy) * (ax - cx) + (cx - bx) * (ay - cy)
    ok = np.abs(den) > 1e-12
    tri = np.full((size, size), -1, np.int64)
    bary = np.zeros((size, size, 3), np.float32)
    for K in np.unique(k):
        sel = np.nonzero((k == K) & ok)[0]
        step = max(1, 4_000_000 // int(K * K))
        for c0 in range(0, len(sel), step):
            s = sel[c0:c0 + step]
            gx = x0[s, None, None] + np.arange(K)[None, None, :]
            gy = y0[s, None, None] + np.arange(K)[None, :, None]
            px, py = gx + 0.5, gy + 0.5
            e = lambda v: v[s][:, None, None]
            l1 = (e(by - cy) * (px - e(cx)) + e(cx - bx) * (py - e(cy))) / e(den)
            l2 = (e(cy - ay) * (px - e(cx)) + e(ax - cx) * (py - e(cy))) / e(den)
            l3 = 1 - l1 - l2
            m = ((l1 >= -1e-6) & (l2 >= -1e-6) & (l3 >= -1e-6)
                 & (gx >= 0) & (gx < size) & (gy >= 0) & (gy < size))
            ti, yy, xx = np.nonzero(m)
            ry, rx = gy[ti, yy, 0], gx[ti, 0, xx]
            tri[ry, rx] = s[ti]
            bary[ry, rx] = np.stack([l1[ti, yy, xx], l2[ti, yy, xx], l3[ti, yy, xx]], -1)
    cov = tri >= 0
    # Gutter texels (up to 3 px from an island) take their nearest island
    # texel's surface point, so filtering across island edges sees the same
    # paint and no seam lines appear round the decals.
    dist, (iy, ix) = nd.distance_transform_edt(~cov, return_indices=True)
    use = dist <= 3
    tri = tri[iy, ix]
    bary = bary[iy, ix]
    I = idx[np.maximum(tri, 0)]
    P = (pos[I] * bary[..., None]).sum(-2)
    N = (nrm[I] * bary[..., None]).sum(-2)
    N /= np.linalg.norm(N, axis=-1, keepdims=True) + 1e-9
    return P.astype(np.float32), N.astype(np.float32), use


# ================================================================= WALL LOOP
def wall_loop(P, N, use, r=0.005, step=0.004):
    """Outer outline of the clay wall seen from above, as a dense loop with
    arc length t and outward normals."""
    wall = (use & (np.abs(N[..., 1]) < 0.6) & (P[..., 1] > WALL_Y[0]) & (P[..., 1] < WALL_Y[1])
            & (np.abs(P[..., 0]) < 0.62) & (np.abs(P[..., 2]) < 0.8))
    p = P[wall]
    G = int(2 / r)
    occ = np.zeros((G, G), bool)
    occ[((p[:, 2] + 1) / r).astype(int), ((p[:, 0] + 1) / r).astype(int)] = True
    solid = nd.binary_fill_holes(nd.binary_closing(occ, iterations=3))
    lab, n = nd.label(solid)
    solid = lab == (1 + np.argmax(nd.sum(solid, lab, range(1, n + 1))))
    c = max(measure.find_contours(solid.astype(float), 0.5), key=len)
    xz = np.stack([c[:, 1] * r - 1, c[:, 0] * r - 1], 1)
    # Smooth the outline (sigma ~4 cm): it wraps round every post, and a
    # projection onto those kinks would tear the strip coordinate across
    # each panel's bulge, breaking the decals' strokes.
    seg_len = np.median(np.linalg.norm(np.diff(xz, axis=0), axis=1))
    xz = np.stack([nd.gaussian_filter1d(xz[:-1, 0], 0.04 / seg_len, mode="wrap"),
                   nd.gaussian_filter1d(xz[:-1, 1], 0.04 / seg_len, mode="wrap")], 1)
    xz = np.concatenate([xz, xz[:1]])
    cum = np.concatenate([[0], np.cumsum(np.linalg.norm(np.diff(xz, axis=0), axis=1))])
    t = np.arange(0, cum[-1], step)
    lx = np.interp(t, cum, xz[:, 0])
    lz = np.interp(t, cum, xz[:, 1])
    k = int(0.03 / step)
    tx = np.roll(lx, -k) - np.roll(lx, k)
    tz = np.roll(lz, -k) - np.roll(lz, k)
    tl = np.hypot(tx, tz)
    nx, nz = tz / tl, -tx / tl
    probe = np.stack([lz + nz * 0.03, lx + nx * 0.03], 1)
    pi = ((probe + 1) / r).astype(int).clip(0, G - 1)
    if solid[pi[:, 0], pi[:, 1]].mean() > 0.5:
        nx, nz = -nx, -nz
    return t, lx, lz, nx, nz, cum[-1]


# =================================================================== DECALS
def _teardrop(w, h, n=200):
    """Pointed-top oval: apex at y=0, widest at 0.62h, round bottom at h."""
    yw = 0.62 * h
    right = []
    for i in range(n + 1):
        y = h * i / n
        if y <= yw:
            f = np.sin(0.5 * np.pi * y / yw) ** 0.85
        else:
            f = np.sqrt(max(0.0, 1 - ((y - yw) / (h - yw)) ** 2))
        right.append((w / 2 * f, y))
    left = [(-x, y) for x, y in reversed(right)]
    return right + left


def draw_glyph(px_per_unit):
    """Alpha mask of the glyph, after the concept art's red wall sign."""
    S = 4                                     # supersample, then reduce
    H = GLYPH_H * px_per_unit * S
    W = H / 1.5
    im = Image.new("L", (int(W) + 2, int(H) + 2), 0)
    d = ImageDraw.Draw(im)
    cx = W / 2 + 1
    u = W / 100.0                             # design units: box 100 x 150
    def P(x, y):
        return (cx + x * u, 1 + y * u)
    def line(pts, wd):
        pts = [P(*q) for q in pts]
        d.line(pts, fill=255, width=max(1, int(round(wd * u))), joint="curve")
        for q in (pts[0], pts[-1]):
            rr = wd * u / 2
            d.ellipse([q[0] - rr, q[1] - rr, q[0] + rr, q[1] + rr], fill=255)
    # outer pointed oval: a filled teardrop minus a smaller one (stroke ~8.5)
    t = 8.5
    d.polygon([P(x, y + 1) for x, y in _teardrop(90, 147)], fill=255)
    d.polygon([P(x, y + 1 + 1.6 * t) for x, y in _teardrop(90 - 2 * t, 147 - 2.6 * t)], fill=0)
    # flame crown: a band across the oval with five upward tongues, its ends
    # flicking out past the outline as in the concept's sign
    band_top, band_bot = 57, 64
    d.polygon([P(-41, band_bot), P(41, band_bot), P(40, band_top), P(-40, band_top)], fill=255)
    for i, x in enumerate([-28, -14, 0, 14, 28]):
        tip = 41 if i == 2 else (43 if i in (1, 3) else 46)
        d.polygon([P(x - 6, band_top + 1), P(x, tip), P(x + 6, band_top + 1)], fill=255)
    for sgn in (-1, 1):
        d.polygon([P(sgn * 38, band_bot), P(sgn * 49, band_top - 8), P(sgn * 40, band_top)], fill=255)
    # inner arch under the apex, echoing the outline
    line([(-24, 47), (-12, 28), (0, 19), (12, 28), (24, 47)], 6.5)
    # stick figure: head, arms, A-frame legs with crossbar
    hx, hy = 0, 83
    d.ellipse([*P(hx - 6.5, hy - 8.5), *P(hx + 6.5, hy + 8.5)], fill=255)
    d.polygon([P(-7, 94), P(7, 94), P(4, 112), P(-4, 112)], fill=255)          # torso
    line([(-5, 96), (-17, 106), (-21, 118)], 6)                               # arms
    line([(5, 96), (17, 106), (21, 118)], 6)
    line([(-2, 110), (-14, 138)], 6)                                          # legs
    line([(2, 110), (14, 138)], 6)
    line([(-9, 127), (9, 127)], 5)                                            # crossbar
    im = im.resize((max(1, im.width // S), max(1, im.height // S)), Image.LANCZOS)
    return np.asarray(im, np.float32) / 255.0


def draw_window(px_per_unit):
    """RGBA of the window: dark shield-shaped opening, rim, light cross."""
    S = 4
    H = WIN_H * px_per_unit * S
    W = H * 0.66
    im = Image.new("RGBA", (int(W) + 2, int(H) + 2), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    u = W / 66.0                              # design units: box 66 x 100
    def P(x, y):
        return (1 + x * u, 1 + y * u)
    def shield(inset):
        pts = []
        for i in range(181):
            a = np.pi * i / 180
            pts.append((33 + (33 - inset) * np.cos(a), 34 - (34 - inset) * np.sin(a)))
        # sides taper to a rounded point at the bottom
        for i in range(1, 61):
            f = i / 60
            x = (33 - inset) * (1 - f ** 1.6) * (1 - 0.15 * f)
            pts.append((33 - x, 34 + (66 - inset) * f))
        for i in range(60, 0, -1):
            f = i / 60
            x = (33 - inset) * (1 - f ** 1.6) * (1 - 0.15 * f)
            pts.append((33 + x, 34 + (66 - inset) * f))
        return [P(*q) for q in pts]
    d.polygon(shield(0), fill=WIN_RIM + (255,))
    d.polygon(shield(4.5), fill=WIN_DARK + (255,))
    wd = max(1, int(round(4.2 * u)))
    c = WIN_CROSS + (255,)
    d.line([P(33, 9), P(33, 31)], fill=c, width=wd)                 # upper bar
    d.line([P(9, 44), P(57, 44)], fill=c, width=wd)                 # cross bar
    d.line([P(9, 39), P(9, 49)], fill=c, width=wd)                  # bar ends
    d.line([P(57, 39), P(57, 49)], fill=c, width=wd)
    d.line([P(33, 57), P(33, 90)], fill=c, width=wd)                # stem
    d.line([P(25, 60), P(33, 66), P(41, 60)], fill=c, width=wd)     # Y at stem top
    r = 11
    d.ellipse([*P(33 - r, 44 - r), *P(33 + r, 44 + r)], outline=c, width=wd)
    r2 = r - 4.2
    d.ellipse([*P(33 - r2, 44 - r2), *P(33 + r2, 44 + r2)], fill=WIN_DARK + (255,))
    im = im.resize((max(1, im.width // S), max(1, im.height // S)), Image.LANCZOS)
    return np.asarray(im, np.float32) / 255.0


def _hue(c):
    r, g, b = c[:, 0], c[:, 1], c[:, 2]
    mx = c.max(1)
    dd = np.maximum(mx - c.min(1), 1e-6)
    h = np.where(mx == r, ((g - b) / dd) % 6.0, np.where(mx == g, (b - r) / dd + 2.0, (r - g) / dd + 4.0))
    return h * 60.0


# ===================================================================== MAIN
def main():
    args = [a for a in sys.argv[1:]]
    debug = None
    if "--debug" in args:
        i = args.index("--debug")
        debug = args[i + 1]
        del args[i:i + 2]
        os.makedirs(debug, exist_ok=True)
    src = args[0] if args else DEFAULT_IN
    dst = args[1] if len(args) > 1 else src[:-4] + "_fixed.glb"
    assert os.path.abspath(src) != os.path.abspath(dst)

    d, j, base = read_glb(src)
    prim = j["meshes"][0]["primitives"][0]
    pos = accessor(d, j, base, prim["attributes"]["POSITION"])
    uv = accessor(d, j, base, prim["attributes"]["TEXCOORD_0"])
    nrm = accessor(d, j, base, prim["attributes"]["NORMAL"])
    idx = accessor(d, j, base, prim["indices"]).reshape(-1, 3)
    img_index = j["textures"][j["materials"][0]["pbrMetallicRoughness"]["baseColorTexture"]["index"]]["source"]
    tex = np.asarray(Image.open(io.BytesIO(image_bytes(d, j, base, img_index))).convert("RGB"))
    size = tex.shape[0]
    assert tex.shape[0] == tex.shape[1]
    print("mesh: %d verts, %d tris; texture %dx%d" % (len(pos), len(idx), size, size))

    P, N, use = rasterise(pos, uv, nrm, idx, size)
    t, lx, lz, nx, nz, perim = wall_loop(P, N, use)
    print("wall outline: perimeter %.3f units" % perim)

    sel = (use & (np.abs(N[..., 1]) < 0.7) & (P[..., 1] > STRIP_Y[0]) & (P[..., 1] < STRIP_Y[1])
           & (np.abs(P[..., 0]) < WALL_BOX[0]) & (np.abs(P[..., 2]) < WALL_BOX[1]))
    rows, cols = np.nonzero(sel)
    q = P[rows, cols]
    dist, ki = cKDTree(np.stack([lx, lz], 1)).query(q[:, [0, 2]])
    # The wall is a single thin shell whose triangles' normals are flipped at
    # random (about half point inward), so the outer face is picked by its
    # distance inside the outline, and the normal only has to be horizontal.
    facing = N[rows, cols][:, 0] * nx[ki] + N[rows, cols][:, 2] * nz[ki]
    depth = (q[:, 0] - lx[ki]) * nx[ki] + (q[:, 2] - lz[ki]) * nz[ki]
    out = (np.abs(facing) > 0.3) & (depth > -0.065) & (depth < 0.015)
    rows, cols, q, ki = rows[out], cols[out], q[out], ki[out]
    # arc length, continuous: nearest loop sample plus the offset along the
    # loop tangent (the loop is sampled every 4 mm; snapping to it would draw
    # the decals in 4 mm columns)
    tx_ = np.roll(lx, -1) - np.roll(lx, 1)
    tz_ = np.roll(lz, -1) - np.roll(lz, 1)
    tl_ = np.hypot(tx_, tz_)
    along = (q[:, 0] - lx[ki]) * tx_[ki] / tl_[ki] + (q[:, 2] - lz[ki]) * tz_[ki] / tl_[ki]
    S = (t[ki] + along) % perim
    Y = -q[:, 1]                               # depth below y = 0
    col = tex[rows, cols].astype(np.float32)
    print("outward wall texels: %d" % len(S))

    # ---- clean clay estimate in the unrolled strip (normalised blur) -------
    r_, g_, b_ = col[:, 0], col[:, 1], col[:, 2]
    lum = col.mean(1)
    sat = (col.max(1) - col.min(1)) / np.maximum(col.max(1), 1)
    redness = r_ - np.maximum(g_, b_)
    # clay for the estimate: not red-hued paint, not near-black; the eave's
    # shadow band counts, so the estimate stays dark where the wall is dark
    hue_all = _hue(col)
    red_hue = np.minimum(hue_all, 360 - hue_all) < 20
    clean = (lum > 105) & (sat < 0.45) & ~(red_hue & (sat > 0.08)) & (redness < 45)
    Wc = int(np.ceil(perim / CLEAN_RES)) + 1
    Hc = int(np.ceil(0.34 / CLEAN_RES)) + 1
    ci = np.clip((S / CLEAN_RES).astype(int), 0, Wc - 1)
    cj = np.clip((Y / CLEAN_RES).astype(int), 0, Hc - 1)
    acc = np.zeros((Hc, Wc, 3))
    wgt = np.zeros((Hc, Wc))
    np.add.at(acc, (cj[clean], ci[clean]), col[clean])
    np.add.at(wgt, (cj[clean], ci[clean]), 1)
    sig = 0.014 / CLEAN_RES
    accb = np.stack([nd.gaussian_filter(acc[..., c], sig, mode=("nearest", "wrap")) for c in range(3)], -1)
    wgtb = nd.gaussian_filter(wgt, sig, mode=("nearest", "wrap"))
    cream_map = accb / np.maximum(wgtb, 1e-6)[..., None]
    cream = cream_map[cj, ci]
    ref_lum = np.median(lum[clean & (Y > 0.06) & (Y < 0.22)])
    shade = np.clip(cream.mean(1) / ref_lum, 0.72, 1.12)[:, None]

    # ---- per-site cleanup of the old smudges, then the decal ---------------
    ppu = 1.0 / STRIP_RES
    glyph = draw_glyph(ppu)
    window = draw_window(ppu)
    new = col.copy()
    # texel density along the strip, to filter each decal at its own texel size
    dc = 0.02
    dens_hist, _, _ = np.histogram2d(Y, S, bins=[np.arange(0, 0.34 + dc, dc), np.arange(0, perim + dc, dc)])

    def wrap_ds(s0):
        return (S - s0 + perim / 2) % perim - perim / 2

    for (sx, sz), kind in SITES:
        s0 = t[np.argmin((lx - sx) ** 2 + (lz - sz) ** 2)]
        jb = int(s0 / dc)
        top_b, bot_b = int((GLYPH_TOP if kind == "G" else WIN_TOP) / dc), int(0.24 / dc)
        cell = dens_hist[top_b:bot_b, max(0, jb - 2):jb + 3]
        texel = 1.0 / np.sqrt(max(np.median(cell), 1.0) / (dc * dc))   # units per texel
        blur_px = 0.42 * texel / STRIP_RES
        if kind in ("G", "C"):
            alpha_img = nd.gaussian_filter(glyph, blur_px)
            h_units = GLYPH_H
            top = GLYPH_TOP
        else:
            alpha_img = nd.gaussian_filter(window[..., 3], blur_px)
            rgb_img = np.stack([nd.gaussian_filter(window[..., c] * window[..., 3], blur_px)
                                for c in range(3)], -1)
            h_units = WIN_H
            top = WIN_TOP
        hh, ww = alpha_img.shape
        w_units = ww * STRIP_RES
        # right as seen from outside = decreasing arc length
        u = (-wrap_ds(s0)) / STRIP_RES + ww / 2
        v = (Y - top) / STRIP_RES
        # cleanup region: a rounded box over the panel, big enough for the
        # smudge Meshy painted there (its glyphs reach from the eave to the
        # stones), feathered at the edge
        hw, (y0, y1) = {"G": (0.092, (-0.03, 0.265)), "W": (0.064, (-0.02, 0.215)),
                        "C": (0.050, (-0.03, 0.140))}[kind]
        du = wrap_ds(s0) / hw
        dv = (Y - (y0 + y1) / 2) / ((y1 - y0) / 2)
        rr = (du ** 4 + dv ** 4) ** 0.25
        region = np.clip((1.0 - rr) / 0.2, 0, 1)
        m = region > 0
        if not m.any():
            print("site %.3f: no texels" % s0)
            continue
        # smudge = Meshy's red paint (red hue; clay sits at 25-38 degrees, the
        # posts' brown and the rope's orange above that) or its window ghosts
        cm = col[m]
        cmax = cm.max(1)
        csat = (cmax - cm.min(1)) / np.maximum(cmax, 1)
        hue = _hue(cm)
        red_paint = (np.clip((23 - np.minimum(hue, 360 - hue)) / 7, 0, 1)
                     * np.clip((csat - 0.07) / 0.08, 0, 1))
        # dark or pale against the local clay (old window ghosts, washed-out
        # strokes), as long as it is not wood (saturated brown/orange)
        cl = cream[m].mean(1)
        lm = cm.mean(1)
        # (very dark texels are never wood: their saturation means nothing)
        not_wood = np.maximum(np.clip((0.42 - csat) / 0.1, 0, 1), np.clip((95 - lm) / 25, 0, 1))
        ghost = np.clip((0.78 - lm / cl) / 0.15, 0, 1) * not_wood
        pale = np.clip((np.abs(cm - cream[m]).max(1) - 22) / 25, 0, 1) * not_wood
        smudge = np.maximum.reduce([red_paint, ghost, pale])
        k = region[m] * smudge
        new[m] = new[m] * (1 - k[:, None]) + cream[m] * k[:, None]
        if kind == "C":
            print("site %.3f C: %d texels cleaned" % (s0, m.sum()))
            continue
        # decal
        inside = m & (u > -2) & (u < ww + 1) & (v > -2) & (v < hh + 1)
        uu, vv = u[inside], v[inside]
        a = nd.map_coordinates(alpha_img, [vv, uu], order=1, mode="constant", cval=0.0)
        if kind == "G":
            c = np.array(GLYPH_RGB, np.float32)[None, :] * shade[inside]
        else:
            c = np.stack([nd.map_coordinates(rgb_img[..., ch], [vv, uu], order=1, mode="constant")
                          for ch in range(3)], -1) / np.maximum(a, 1e-4)[:, None] * 255.0
            c = c * shade[inside]
        a = a[:, None]
        new[inside] = new[inside] * (1 - a) + c * a
        print("site %.3f %s: %d texels in region, %d under decal, decal %.0fx%.0f texels"
              % (s0, kind, m.sum(), (a[:, 0] > 0.5).sum(), w_units / texel, h_units / texel))

    out_tex = tex.copy()
    out_tex[rows, cols] = np.clip(new + 0.5, 0, 255).astype(np.uint8)
    buf = io.BytesIO()
    Image.fromarray(out_tex).save(buf, "JPEG", quality=95, subsampling=0)
    write_glb_with_image(src, dst, img_index, buf.getvalue(), "image/jpeg")
    print("wrote", dst)

    if debug:
        Image.fromarray(out_tex).save(os.path.join(debug, "basecolor_fixed.png"))
        for name, cc in (("strip_before.png", col), ("strip_after.png", new)):
            kt = cKDTree(np.stack([S, Y], 1))
            res = 0.0025
            xs = np.arange(0, perim, res)
            ys = np.arange(0, 0.33, res)
            X, Yg = np.meshgrid(xs, ys)
            dd, ii = kt.query(np.stack([X.ravel(), Yg.ravel()], 1))
            im = cc[ii].reshape(X.shape + (3,))
            im[(dd > 0.01).reshape(X.shape)] = 0
            Image.fromarray(np.clip(im[:, ::-1], 0, 255).astype(np.uint8)).save(os.path.join(debug, name))


if __name__ == "__main__":
    main()
