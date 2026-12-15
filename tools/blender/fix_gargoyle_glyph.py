# MOVE THE HAND GLYPH onto the front face of the gargoyle totem's pillar
# (Meshy "Gargoyle Totem", ascension/meshy/gargoyle_v3/).
# OUR art (CLAUDE.md rule 3 exemption); this script is the record of the edit.
#
# Meshy carved the hand glyph (open hand, spiral in the palm) across the
# pillar's front-left chamfer and a second copy across the right chamfer and
# right face (+X, the gargoyle's own left), so seen from any angle the glyph
# "spills" round a corner. Both copies are in ALL FOUR places: the base
# colour, the normal map, the metallic-roughness map and the mesh itself
# (a 7-9 mm relief). The pillar is an irregular octagon (front face 0.138
# units wide, chamfers ~0.04-0.09) and the glyph with its tail is ~0.20 wide,
# so it cannot sit inside the front face at its old size: it is scaled to
# 0.64 to fit with a 5 mm margin.
#
# Method (as tools/blender/fix_red_hut_glyphs.py): give every texel its 3D
# position by rasterising the mesh's own triangles into UV space, unroll the
# pillar's sides into a flat strip (u = distance round the pillar, rightward
# as seen from outside, 0 at the front face's centre; y = height), edit there
# and write the result back to the texels.
#   0. the shaft's relief is flattened: every vertex in the band the glyphs
#      occupy goes onto the pillar's outline (its face plane), normals become
#      the face's, wall triangles that fold over or collapse are made
#      index-degenerate (the index buffer keeps its size). UVs are untouched.
#   1. in the strip, every face the glyphs touch is refilled with clean stone
#      cloned from a glyph-free face of the same kind (front <- back,
#      right <- left, chamfers <- back chamfers), its low frequencies replaced
#      by the destination's own stone (so each face keeps its baked light);
#   2. the front glyph is cut out by a mask (dark carving + relief), scaled to
#      fit inside the front face, centred on it, and composited back.
# Base colour and metallic-roughness are edited together. Normal-map texels
# are converted to the flat face's frame (rightward, up, outward) through
# their ORIGINAL tangent frames, so a strip value is the full shading normal
# (geometry relief included), and written back through the flattened mesh's
# frames: the moved glyph keeps its carved shading without the geometry.
# Everything else in the file (the gargoyle, base, cap, other faces, UVs) is
# carried over byte for byte.
#
# Plain Python 3 (numpy, scipy, Pillow); no Blender needed:
#
#   python3 tools/blender/fix_gargoyle_glyph.py [in.glb [out.glb]] [--debug DIR]
#
# Defaults: the gargoyle above -> <same name>_fixed.glb beside it.
import io
import os
import sys

import numpy as np
from PIL import Image
from scipy import ndimage as nd
from scipy.interpolate import griddata
from scipy.spatial import ConvexHull, cKDTree

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fix_red_hut_glyphs import accessor, image_bytes, read_glb  # noqa: E402

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
DEFAULT_IN = os.path.join(
    ROOT, "ascension", "meshy", "gargoyle_v3",
    "Meshy_AI_Gargoyle_Totem_Concep_1102222953_texture.glb")

# ---- the pillar (model units; glTF axes, +Y up, front = +Z) -----------------
CX, CZ = -0.049, -0.2095      # pillar axis
HALF = 0.125                  # half-width of the box that selects pillar texels
Y0, Y1 = -0.56, -0.10         # strip height range (base top .. under the cap)
FACE_Y = (-0.535, -0.165)     # flat shaft between the base and the cap ledge
FRONT_CENTRE = (-0.040, -0.097)
RES = 0.0005                  # strip raster, units per pixel

# Face spans in u, read off the mesh normals' azimuth along the strip:
#   back 0.316..0.441 (wraps: = -0.330), right-back chamfer 0.243..0.312,
#   right face 0.110..0.237, right chamfer 0.068..0.108, front -0.072..0.066,
#   left chamfer -0.158..-0.076, left face -0.272..-0.162,
#   left-back chamfer -0.322..-0.278.
# Clone sources: (dst_u0, dst_u1, src) with src a u span, stretched to the
# destination's width, or "back" (the back face, which straddles the seam).
BACK_CENTRE, BACK_HALF = 0.3785, 0.0585
CLONES = [
    (-0.072, 0.066, "back"),            # front <- back face
    (0.066, 0.110, (0.302, 0.262)),     # right chamfer <- clean part of right-back chamfer, mirrored
    (0.110, 0.240, (-0.268, -0.165)),   # right face <- left face
    (0.240, 0.314, (-0.319, -0.281)),   # right-back chamfer (spiral's edge) <- left-back chamfer
    (-0.158, -0.072, (0.262, 0.302)),   # left chamfer <- same, unmirrored (the left-back
                                        # chamfer carries a dark notch that would repeat)
]
BAND_U = (-0.158, 0.314)      # u extent of the refilled band
CLEAN_Y = (-0.535, -0.165)    # band refilled with clean stone: the whole shaft,
                              # so its top and bottom edges sit on the ledges
FLAT_Y = (-0.525, -0.175)     # shaft height range whose relief is flattened
OLD_GLYPHS = [(-0.140, 0.075), (0.066, 0.262)]   # u spans of the two old glyphs
FRONT_U = (-0.072, 0.066)
GLYPH_SRC = (-0.140, 0.072, -0.500, -0.190)   # u0, u1, y0, y1 box around the front glyph
MARGIN = 0.005                # glyph clearance from the front face's edges


# ===================================================================== RASTER
def rasterise(pos, uv, idx, size):
    """Per-texel triangle id and barycentrics (texel centres; v=0 is row 0).
    As fix_red_hut_glyphs.rasterise, but returns the triangle so each texel
    can also be given its tangent frame."""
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
    # gutter texels (<= 3 px from an island) take their nearest island texel,
    # so filtering across island edges sees the same paint
    dist, (iy, ix) = nd.distance_transform_edt(~cov, return_indices=True)
    return tri[iy, ix], bary[iy, ix], dist <= 3


def tangent_frames(pos, uv, idx, size):
    """Per-triangle 3D directions of +column and +row in the texture."""
    T = uv[idx].astype(np.float64) * size
    Pv = pos[idx].astype(np.float64)
    e1, e2 = Pv[:, 1] - Pv[:, 0], Pv[:, 2] - Pv[:, 0]
    d1, d2 = T[:, 1] - T[:, 0], T[:, 2] - T[:, 0]
    det = d1[:, 0] * d2[:, 1] - d1[:, 1] * d2[:, 0]
    det = np.where(np.abs(det) < 1e-12, 1e-12, det)
    dcol = (e1 * d2[:, 1:2] - e2 * d1[:, 1:2]) / det[:, None]
    drow = (e2 * d1[:, 0:1] - e1 * d2[:, 0:1]) / det[:, None]
    return dcol, drow


def frame(dcol, drow, N):
    """Orthonormal tangent frame (t, b) per texel, MikkTSpace style: t along
    +column, b = N x t signed so it points along -row (OpenGL green = up).
    The same rule is used to decode and re-encode, so a convention error
    would cancel; only each texel's own handedness matters."""
    t = dcol - N * (dcol * N).sum(-1, keepdims=True)
    t /= np.linalg.norm(t, axis=-1, keepdims=True) + 1e-12
    b = np.cross(N, t)
    sgn = np.sign((b * -drow).sum(-1, keepdims=True))
    sgn[sgn == 0] = 1
    return t, b * sgn


def patch_accessor(path, acc_index, arr):
    """Overwrite an accessor's bytes in place (same size, tightly packed):
    float32 VEC3 (positions, normals) or uint32 SCALAR (indices)."""
    d, j, base = read_glb(path)
    a = j["accessors"][acc_index]
    bv = j["bufferViews"][a["bufferView"]]
    dt = {5126: np.float32, 5125: np.uint32}[a["componentType"]]
    n = {"SCALAR": 1, "VEC3": 3}[a["type"]]
    assert bv.get("byteStride", n * 4) == n * 4
    o = base + bv.get("byteOffset", 0) + a.get("byteOffset", 0)
    b = np.ascontiguousarray(arr, dt).tobytes()
    assert len(b) == a["count"] * n * 4
    d = bytearray(d)
    d[o:o + len(b)] = b
    if "min" in a and dt == np.float32:   # bounds cannot grow: vertices only move onto the outline
        lo, hi = arr.min(0), arr.max(0)
        assert np.all(lo >= np.array(a["min"]) - 1e-6) and np.all(hi <= np.array(a["max"]) + 1e-6)
    open(path, "wb").write(d)


# ===================================================================== MAIN
def main():
    args = list(sys.argv[1:])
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
    mat = j["materials"][0]
    col_img = j["textures"][mat["pbrMetallicRoughness"]["baseColorTexture"]["index"]]["source"]
    nrm_img = j["textures"][mat["normalTexture"]["index"]]["source"]
    mr_img = j["textures"][mat["pbrMetallicRoughness"]["metallicRoughnessTexture"]["index"]]["source"]
    tex = np.asarray(Image.open(io.BytesIO(image_bytes(d, j, base, col_img))).convert("RGB"))
    mtex = np.asarray(Image.open(io.BytesIO(image_bytes(d, j, base, mr_img))).convert("RGB"))
    ntex = np.asarray(Image.open(io.BytesIO(image_bytes(d, j, base, nrm_img))).convert("RGB"))
    size = tex.shape[0]
    assert tex.shape[:2] == (size, size) and ntex.shape[:2] == (size, size)
    print("mesh: %d verts, %d tris; textures %dx%d" % (len(pos), len(idx), size, size))

    tri, bary, use = rasterise(pos, uv, idx, size)
    I = idx[np.maximum(tri, 0)]
    P = (pos[I] * bary[..., None]).sum(-2)
    N = (nrm[I] * bary[..., None]).sum(-2)
    N /= np.linalg.norm(N, axis=-1, keepdims=True) + 1e-9

    # ---- pillar texels and the outline loop --------------------------------
    sel = (use & (np.abs(N[..., 1]) < 0.5) & (P[..., 1] > Y0) & (P[..., 1] < Y1)
           & (np.abs(P[..., 0] - CX) < HALF) & (np.abs(P[..., 2] - CZ) < HALF))
    mid = sel & (P[..., 1] > -0.35) & (P[..., 1] < -0.25)
    xz = P[mid][:, [0, 2]]
    poly = xz[ConvexHull(xz).vertices]
    poly = np.concatenate([poly, poly[:1]])
    cum = np.concatenate([[0], np.cumsum(np.linalg.norm(np.diff(poly, axis=0), axis=1))])
    L = cum[-1]
    t = np.arange(0, L, RES / 2)
    lx, lz = np.interp(t, cum, poly[:, 0]), np.interp(t, cum, poly[:, 1])
    rows, cols = np.nonzero(sel)
    q = P[rows, cols]
    dist, ki = cKDTree(np.stack([lx, lz], 1)).query(q[:, [0, 2]])
    ok = dist < 0.012
    rows, cols, q, ki = rows[ok], cols[ok], q[ok], ki[ok]
    # the hull runs counter-clockwise seen from above = leftward seen from
    # outside, so u is the negated arc length, zeroed at the front's centre
    s_fc = t[np.argmin((lx - FRONT_CENTRE[0]) ** 2 + (lz - FRONT_CENTRE[1]) ** 2)]
    u = ((s_fc - t[ki]) + L / 2) % L - L / 2
    yv = q[:, 1]
    print("pillar perimeter %.3f, %d side texels" % (L, len(u)))

    # outward horizontal normal of the outline, and where its corners are
    gx_, gz_ = np.gradient(lx), np.gradient(lz)
    gl_ = np.hypot(gx_, gz_) + 1e-12
    lnx, lnz = gz_ / gl_, -gx_ / gl_
    if np.mean(lnx * (lx - CX) + lnz * (lz - CZ)) < 0:
        lnx, lnz = -lnx, -lnz
    k = int(0.002 / (RES / 2))
    turn = np.abs(np.angle(np.exp(1j * (np.arctan2(np.roll(lnz, -k), np.roll(lnx, -k))
                                        - np.arctan2(np.roll(lnz, k), np.roll(lnx, k))))))
    corner = turn > np.radians(4)
    tree = cKDTree(np.stack([lx, lz], 1))

    # ---- flatten the carved relief out of the shaft -----------------------
    # Meshy carved BOTH glyphs into the geometry too (~7-9 mm deep), so a
    # texture-only move leaves an unpainted relief of the side glyph and the
    # old front glyph's outline round the new one. Every shaft vertex inside
    # the outline, in the band the glyphs occupy, is pushed out onto the
    # outline (the face plane), and its normal set to the face's. The carved
    # look is kept in the textures: the old glyph's paint carries its baked
    # shading, and the normal map below is re-expressed against the flat face
    # so it holds the geometry's relief as well as its own.
    pos2, nrm2 = pos.copy(), nrm.copy()
    vsel = ((pos[:, 1] > FLAT_Y[0]) & (pos[:, 1] < FLAT_Y[1])
            & (np.abs(pos[:, 0] - CX) < HALF) & (np.abs(pos[:, 2] - CZ) < HALF))
    vi = np.nonzero(vsel)[0]
    vd, vk = tree.query(pos[vi][:, [0, 2]])
    vu = ((s_fc - t[vk]) + L / 2) % L - L / 2
    inside = (lnx[vk] * (pos[vi, 0] - lx[vk]) + lnz[vk] * (pos[vi, 2] - lz[vk])) < 0
    keepv = (vd < 0.015) & (vu > BAND_U[0]) & (vu < BAND_U[1])
    # every vertex of the band goes onto the outline, not just the deep ones:
    # the face itself sits up to 0.3 mm inside the outline, and leaving the
    # shallow ones put a 0.3 mm step along every old stroke, which screen-
    # space shading still drew as hairlines. The pull fades to nothing over
    # 1 cm at the band's edges so no step appears there instead.
    ramp = 0.010
    wv = (np.clip((vu - BAND_U[0]) / ramp, 0, 1) * np.clip((BAND_U[1] - vu) / ramp, 0, 1)
          * np.clip((pos[vi, 1] - FLAT_Y[0]) / ramp, 0, 1) * np.clip((FLAT_Y[1] - pos[vi, 1]) / ramp, 0, 1))
    move = keepv & (inside | (vd < 0.001)) & (wv > 0)
    pos2[vi[move], 0] += wv[move] * (lx[vk[move]] - pos[vi[move], 0])
    pos2[vi[move], 2] += wv[move] * (lz[vk[move]] - pos[vi[move], 2])
    move &= vd > 1e-7
    renorm = keepv & (move | ~corner[vk])
    nrm2[vi[renorm]] = np.stack([lnx[vk[renorm]], np.zeros(renorm.sum()), lnz[vk[renorm]]], -1)
    print("flattened %d shaft vertices (max depth %.4f), %d normals reset"
          % (move.sum(), vd[move].max() if move.any() else 0, renorm.sum()))
    # The relief's walls fold flat with it: some of their triangles end up
    # zero-area or facing INTO the pillar, lying in the face plane over the
    # ones that face out. A back face on a double-sided material is lit with
    # its normal flipped, so in a z-fight they draw as dark hairlines along
    # the old carving (and they break Blender's custom-normal fans). They
    # are dropped: each is made index-degenerate (same vertex three times),
    # which keeps the index buffer's size and draws nothing.
    move_mask = np.zeros(len(pos), bool)
    move_mask[vi[move]] = True
    tmoved = move_mask[idx].any(1)
    Pt = pos2[idx]
    fnv = np.cross(Pt[:, 1] - Pt[:, 0], Pt[:, 2] - Pt[:, 0])
    area = np.linalg.norm(fnv, axis=1)
    P0t = pos[idx]
    area0 = np.linalg.norm(np.cross(P0t[:, 1] - P0t[:, 0], P0t[:, 2] - P0t[:, 0]), axis=1)
    # walls squashed to slivers: their tangent frames are ill-defined (here
    # and in any renderer's MikkTSpace), so their normal texels are written
    # flat (0,0,1) and shade exactly as the face's vertex normal
    sliver = tmoved & (area < 0.25 * area0)
    facing = (fnv * nrm2[idx].mean(1)).sum(1)
    drop = tmoved & ((area < 1e-9) | (facing < 0))
    idx2 = idx.copy()
    idx2[drop] = idx[drop, :1]
    print("dropped %d folded/degenerate relief triangles" % drop.sum())
    N2 = (nrm2[I] * bary[..., None]).sum(-2)
    N2 /= np.linalg.norm(N2, axis=-1, keepdims=True) + 1e-9

    # The relief's up- and down-facing walls (the tops and bottoms of the
    # rings and fingers) were not side texels (|N.y| >= 0.5), but they now lie
    # flat in the face and still carry the old carving's dark, rough paint:
    # every texel of a surviving triangle that the flattening moved joins the
    # strip, and every texel is placed by its FLATTENED position (where it is
    # now seen).
    P2 = (pos2[I] * bary[..., None]).sum(-2)
    keep_tri = tmoved & ~drop
    sel2 = sel | (use & (tri >= 0) & keep_tri[np.maximum(tri, 0)]
                  & (P2[..., 1] > Y0) & (P2[..., 1] < Y1))
    rows, cols = np.nonzero(sel2)
    q = P2[rows, cols]
    dist, ki = tree.query(q[:, [0, 2]])
    ok = dist < 0.012
    rows, cols, q, ki = rows[ok], cols[ok], q[ok], ki[ok]
    u = ((s_fc - t[ki]) + L / 2) % L - L / 2
    yv = q[:, 1]
    print("%d strip texels after adding the flattened walls" % len(u))

    # ---- per-texel frames: texture tangent frame and strip frame -----------
    # read with the original mesh's tangent frames; the strip frame is the
    # flat face's (rightward, up, outward), so a value in the strip is the
    # full shading normal relative to the face, geometry relief included
    dcol, drow = tangent_frames(pos, uv, idx, size)
    tr = tri[rows, cols]
    Nt = N[rows, cols].astype(np.float64)
    tt, bt = frame(dcol[tr], drow[tr], Nt)
    Nf = np.stack([lnx[ki], np.zeros(len(ki)), lnz[ki]], -1)
    ey = np.tile([0.0, 1.0, 0.0], (len(ki), 1))
    eu = np.cross(ey, Nf)                                  # rightward seen from outside
    n_tex = ntex[rows, cols].astype(np.float64) / 255.0 * 2 - 1
    n3 = n_tex[:, 0:1] * tt + n_tex[:, 1:2] * bt + n_tex[:, 2:3] * Nt
    n3 /= np.linalg.norm(n3, axis=-1, keepdims=True) + 1e-12
    n_strip = np.stack([(n3 * eu).sum(-1), (n3 * ey).sum(-1), (n3 * Nf).sum(-1)], -1)
    # written back through the FLATTENED mesh's frames
    dcol2, drow2 = tangent_frames(pos2, uv, idx, size)
    Nt2 = N2[rows, cols].astype(np.float64)
    tt2, bt2 = frame(dcol2[tr], drow2[tr], Nt2)
    # colour channels 0-2 = base colour, 3-5 = metallic-roughness (which
    # carries the carving too); edited together, lit by the colour only
    c_tex = np.concatenate([tex[rows, cols], mtex[rows, cols]], 1).astype(np.float64)
    NC = c_tex.shape[1]

    # ---- strip grids --------------------------------------------------------
    gu = np.arange(-L / 2, L / 2, RES)
    gy = np.arange(Y0, Y1, RES)
    GU, GY = np.meshgrid(gu, gy)
    H, W = GU.shape
    # duplicate texels across the u seam so the grid is filled at both ends
    pts = np.stack([u, yv], 1)
    pts_w = np.concatenate([pts, pts + [L, 0], pts - [L, 0]])
    vals = np.concatenate([c_tex, n_strip], 1)
    vals_w = np.concatenate([vals, vals, vals])
    near = (pts_w[:, 0] > -L / 2 - 0.01) & (pts_w[:, 0] < L / 2 + 0.01)
    grid = griddata(pts_w[near], vals_w[near], (GU, GY), method="linear")
    hole = np.isnan(grid[..., 0])
    if hole.any():
        _, (iy, ix) = nd.distance_transform_edt(hole, return_indices=True)
        grid = grid[iy, ix]
    C0, N0 = grid[..., :NC].copy(), grid[..., NC:].copy()
    def ucol(v):
        return int(round((v + L / 2) / RES))
    def yrow(v):
        return int(round((v - Y0) / RES))

    # ---- 1. clean stone over every face the glyphs touch -------------------
    C1, N1 = C0.copy(), N0.copy()
    r0, r1 = yrow(CLEAN_Y[0]), yrow(CLEAN_Y[1])
    rr = np.arange(r0, r1)
    for du0, du1, srcspan in CLONES:
        c0, c1 = ucol(du0), ucol(du1)
        if srcspan == "back":
            # the back face straddles the seam: roll it into one piece
            sh = ucol(0.0) - ucol(BACK_CENTRE)   # back face centre -> u = 0
            Cb, Nb = np.roll(C0, sh, axis=1), np.roll(N0, sh, axis=1)
            s0, s1 = ucol(-BACK_HALF), ucol(BACK_HALF)
        else:
            Cb, Nb = C0, N0
            s0, s1 = ucol(srcspan[0]), ucol(srcspan[1])
        # source columns stretched to the destination width; keep 1.5 mm off
        # each source edge so no corner highlight is cloned onto a flat face
        pad = int(0.0015 / RES)
        pad = pad if s1 > s0 else -pad      # s1 < s0: source read mirrored
        sc = np.linspace(s0 + pad, s1 - pad, c1 - c0)
        csrc = np.stack([np.stack([np.interp(sc, np.arange(W), Cb[r, :, k]) for k in range(NC)], -1)
                         for r in rr])
        nsrc = np.stack([np.stack([np.interp(sc, np.arange(W), Nb[r, :, k]) for k in range(3)], -1)
                         for r in rr])
        C1[r0:r1, c0:c1] = csrc
        N1[r0:r1, c0:c1] = nsrc
    # low frequencies (baked light, tint) from the destination's own stone:
    # a normalised blur over the destination's stone, the carving left out.
    # Carving = darker than the broad local mean or bent in the normal map,
    # dilated well past its rims so the shadow smears round it go too.
    lum0 = C0[..., :3].mean(-1)
    relief = 1 - np.clip(N0[..., 2], 0, 1)
    broad = nd.gaussian_filter(lum0, 0.03 / RES)
    glyphish = (lum0 < broad - 12) | (relief > 0.04)
    glyphish = nd.binary_opening(glyphish, iterations=1)
    glyphish = nd.binary_dilation(glyphish, iterations=int(0.006 / RES))
    for gu0_, gu1_ in OLD_GLYPHS:       # and the old glyphs' whole boxes
        glyphish[yrow(-0.495):yrow(-0.185), ucol(gu0_):ucol(gu1_)] = True
    w = (~glyphish).astype(float)
    sig = 0.015 / RES
    def nblur(a, wt, sigmas=(sig,)):
        # normalised blur; where the weights are too sparse at one sigma (the
        # old glyphs leave a hole ~0.4 units wide) the next, wider one fills in
        out = None
        for sg in sigmas:
            num = np.stack([nd.gaussian_filter(a[..., c] * wt, sg, mode="nearest", truncate=3)
                            for c in range(a.shape[-1])], -1)
            den = nd.gaussian_filter(wt, sg, mode="nearest", truncate=3)
            est = num / np.maximum(den, 1e-9)[..., None]
            if out is None:
                out, have = est, den
            else:
                f = np.clip(have / 0.2, 0, 1)[..., None]
                out = out * f + est * (1 - f)
                have = np.maximum(have, den)
        return out
    lo_dst = nblur(C0, w, (sig, 2 * sig, 4 * sig, 8 * sig))
    lo_src = nblur(C1, np.ones_like(w))
    C1 = C1 - lo_src + lo_dst
    # feather the refilled band into the untouched surroundings
    band = np.zeros((H, W))
    band[r0:r1, ucol(BAND_U[0]):ucol(BAND_U[1])] = 1
    band = np.clip(nd.gaussian_filter(band, 0.004 / RES) * 2, 0, 1)[..., None]
    band = np.where(nd.binary_erosion(band[..., 0] > 0.999, iterations=1)[..., None], 1.0, band)
    C1 = C0 * (1 - band) + C1 * band
    N1 = N0 * (1 - band) + N1 * band

    # ---- 2. the front glyph, scaled to fit inside the front face -----------
    gu0, gu1, gy0, gy1 = GLYPH_SRC
    box = np.zeros((H, W), bool)
    box[yrow(gy0):yrow(gy1), ucol(gu0):ucol(gu1)] = True
    # glyph mask: carved texels are dark against the local stone, or bent in
    # the normal map; closed and dilated so the rims and highlights come too
    lo_c = nd.gaussian_filter(lum0, 0.02 / RES)
    mask = box & ((lum0 < lo_c * 0.80) | (relief > 0.05))
    mask = nd.binary_opening(mask, iterations=1)
    lab, n = nd.label(nd.binary_dilation(mask, iterations=3))
    keep = np.zeros(n + 1, bool)
    sizes = nd.sum(np.ones_like(lab), lab, range(n + 1))
    keep[1:] = sizes[1:] > 3000                # drop specks of grain and stray marks
    mask = keep[lab] & box
    mask = nd.binary_fill_holes(nd.binary_closing(mask, iterations=4))
    mask = nd.binary_dilation(mask, iterations=4)
    ys, xs = np.nonzero(mask)
    bu0, bu1 = gu[xs.min()], gu[xs.max()]
    by0, by1 = gy[ys.min()], gy[ys.max()]
    face_w = FRONT_U[1] - FRONT_U[0] - 2 * MARGIN
    scale = min(1.0, face_w / (bu1 - bu0))
    print("glyph bbox u %.3f..%.3f y %.3f..%.3f (%.3f x %.3f); scale %.3f"
          % (bu0, bu1, by0, by1, bu1 - bu0, by1 - by0, scale))
    alpha = nd.gaussian_filter(mask.astype(float), 1.0)
    # destination: centred on the front face, same vertical centre
    du_c = (FRONT_U[0] + FRONT_U[1]) / 2
    su_c, sy_c = (bu0 + bu1) / 2, (by0 + by1) / 2
    src_u = su_c + (GU - du_c) / scale
    src_y = sy_c + (GY - sy_c) / scale
    sci = (src_u + L / 2) / RES
    sri = (src_y - Y0) / RES
    samp = lambda a: nd.map_coordinates(a, [sri, sci], order=1, mode="constant", cval=0.0)
    A = samp(alpha)[..., None]
    Cg = np.stack([samp(C0[..., k]) for k in range(NC)], -1)
    Ng = np.stack([samp(N0[..., k]) for k in range(3)], -1)
    # the carving's colour keeps its contrast against the stone it sat on but
    # takes the brightness of the stone it now sits on
    lo_at_src = np.stack([samp(lo_dst[..., k]) for k in range(3)], -1)
    ratio = lo_dst[..., :3].mean(-1) / np.maximum(lo_at_src.mean(-1), 1)
    Cg[..., :3] *= np.clip(ratio, 0.8, 1.25)[..., None]
    # (a scaled-down carving keeps its normals: depth scales with it)
    C2 = C1 * (1 - A) + Cg * A
    N2 = N1 * (1 - A) + Ng * A
    print("glyph placed: u %.3f..%.3f (front face %.3f..%.3f)"
          % (du_c + (bu0 - su_c) * scale, du_c + (bu1 - su_c) * scale, *FRONT_U))

    # ---- write back to the texels -----------------------------------------
    changed = (np.abs(C2 - C0).max(-1) > 0.5) | (np.abs(N2 - N0).max(-1) > 0.004)
    changed = nd.binary_dilation(changed, iterations=2)
    fi = (u + L / 2) / RES
    fr = (yv - Y0) / RES
    on = nd.map_coordinates(changed.astype(float), [fr, fi], order=1) > 0
    on &= (yv > FACE_Y[0]) & (yv < FACE_Y[1])
    sampv = lambda a: nd.map_coordinates(a, [fr[on], fi[on]], order=1, mode="nearest")
    newc = np.stack([sampv(C2[..., k]) for k in range(NC)], -1)
    dC = newc - np.stack([sampv(C0[..., k]) for k in range(NC)], -1)
    newn_s = np.stack([sampv(N2[..., k]) for k in range(3)], -1)
    dN = newn_s - np.stack([sampv(N0[..., k]) for k in range(3)], -1)
    # apply as a DELTA on the texel's own value, so where nothing moved the
    # texel keeps its exact original (no resampling blur outside the edit)
    out_c = c_tex[on] + dC
    ns = n_strip[on] + dN
    v3 = ns[:, 0:1] * eu[on] + ns[:, 1:2] * ey[on] + ns[:, 2:3] * Nf[on]
    v3 /= np.linalg.norm(v3, axis=-1, keepdims=True) + 1e-12
    enc = np.stack([(v3 * tt2[on]).sum(-1), (v3 * bt2[on]).sum(-1), (v3 * Nt2[on]).sum(-1)], -1)
    enc[sliver[tr[on]]] = (0.0, 0.0, 1.0)
    out_n = (enc + 1) / 2 * 255
    tex_o, ntex_o, mtex_o = tex.copy(), ntex.copy(), mtex.copy()
    out_c = np.clip(out_c + 0.5, 0, 255).astype(np.uint8)
    tex_o[rows[on], cols[on]] = out_c[:, :3]
    mtex_o[rows[on], cols[on]] = out_c[:, 3:]
    ntex_o[rows[on], cols[on]] = np.clip(out_n + 0.5, 0, 255).astype(np.uint8)
    print("texels rewritten: %d" % on.sum())

    # round trip check on a flat, untouched face (the left face): decoding
    # and re-encoding through the strip frame must give the texel back
    lf = (u < -0.18) & (u > -0.25) & (yv < -0.25) & (yv > -0.45)
    v3c = n_strip[lf, 0:1] * eu[lf] + n_strip[lf, 1:2] * ey[lf] + n_strip[lf, 2:3] * Nf[lf]
    encc = np.stack([(v3c * tt2[lf]).sum(-1), (v3c * bt2[lf]).sum(-1), (v3c * Nt2[lf]).sum(-1)], -1)
    ref = n_tex[lf] / np.linalg.norm(n_tex[lf], axis=-1, keepdims=True)   # JPEG drift: unit length
    err = np.percentile(np.abs(encc - ref) * 127.5, 99)
    print("normal frame round trip on the left face: 99th pct error %.3f (8-bit units)" % err)
    assert err < 1.5, "strip frame round trip drifts; normal edit would be wrong"

    # ---- GLB: replace the two images, carry everything else over ----------
    from fix_red_hut_glyphs import write_glb_with_image
    b1, b2 = io.BytesIO(), io.BytesIO()
    Image.fromarray(tex_o).save(b1, "JPEG", quality=95, subsampling=0)
    Image.fromarray(ntex_o).save(b2, "JPEG", quality=95, subsampling=0)
    tmp = dst + ".tmp"
    write_glb_with_image(src, tmp, col_img, b1.getvalue(), "image/jpeg")
    write_glb_with_image(tmp, dst + ".tmp2", nrm_img, b2.getvalue(), "image/jpeg")
    b3 = io.BytesIO()
    Image.fromarray(mtex_o).save(b3, "JPEG", quality=95, subsampling=0)
    write_glb_with_image(dst + ".tmp2", dst, mr_img, b3.getvalue(), "image/jpeg")
    os.remove(dst + ".tmp2")
    os.remove(tmp)
    patch_accessor(dst, prim["attributes"]["POSITION"], pos2)
    patch_accessor(dst, prim["attributes"]["NORMAL"], nrm2)
    patch_accessor(dst, prim["indices"], idx2.ravel())
    print("wrote", dst)

    if debug:
        def save(a, name, normal=False):
            a = (a + 1) / 2 * 255 if normal else a
            Image.fromarray(np.clip(a[::-1], 0, 255).astype(np.uint8)).save(os.path.join(debug, name))
        save(C0[..., :3], "strip_color_before.png")
        save(C2[..., :3], "strip_color_after.png")
        save(C0[..., 3:], "strip_mr_before.png")
        save(C2[..., 3:], "strip_mr_after.png")
        save(N0, "strip_normal_before.png", True)
        save(N2, "strip_normal_after.png", True)
        save(np.repeat(mask[..., None] * 255.0, 3, -1), "strip_glyph_mask.png")


if __name__ == "__main__":
    main()
