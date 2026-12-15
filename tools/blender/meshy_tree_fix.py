# MESHY TREE FIXES (OURS) - post-fit repairs to the Meshy trees, applied by
# tools/blender/fit_meshy_trees.py to each tree's cached fit (verts in the game
# frame, faces, Meshy UVs PER LOOP (three per face), a 768^2 albedo tile, a 512^2 object-space normal
# tile) before the atlas is packed. Our own art: exempt from CLAUDE.md rule 3,
# but kept as code so the glb is reproducible from the cache. Runs in Blender
# (mathutils.bvhtree); numpy only otherwise.
#
# Two repairs:
#
# 1. BARK REPAINT (repaint_bark). Meshy paints from its concept image, and on
#    coarse geometry it cannot tell a thin stem from the canopy around it: on
#    obj065 the concept itself drew the short stem between the two canopies
#    leaf-green, and the 3D texture followed. The trunk/branch geometry is
#    found by SHAPE, not colour (the paint_obj015.py approach, made general):
#      - thickness: the shape-diameter of each face (median hit distance of
#        rays cast inward in a 25 degree cone about the inward normal) is
#        under `thick` cells - a narrow limb, not a canopy mass;
#      - side-facing: |n.y| < 0.75, so the top and bottom of a thin canopy
#        pad (obj061's flat crowns) are not taken for a limb;
#      - optional height band (y_lo..y_hi) and axis radius for trees whose
#        limb only needs repairing in one place.
#    Each limb vertex gets weight 1, the rest 0, and the weight is smoothed over
#    the mesh (a few Laplacian passes over the WELDED vertices) so bark fades
#    into the canopy where they meet. Per texel the weight is rasterised
#    (barycentric over Meshy's UVs), multiplied by the texel's own LEAFNESS (a
#    soft hue test: bark is hue 20-40 degrees, leaves 50-70), and the texel is
#    blended toward bark made from that tree's own trunk texels: their colour
#    quantiles, laid along streak noise in object space so the grain runs up
#    the limb. Texels already bark-coloured are therefore left as Meshy
#    painted them.
#
# 2. FOLIAGE RELIEF (foliage_relief). A canopy Meshy made as a smooth ball
#    (obj069; obj066-068 are clusters of smooth balls) reads as a green sphere
#    on a stick. The canopy (leaf-coloured vertices above the trunk) is pushed
#    out along its normal by a CLUMP field - smooth bumps around random centres
#    on the canopy surface - so the silhouette goes lumpy with no new
#    triangles; a 2x-subdivided copy carries the same clumps plus a finer leaf
#    layer and is baked (Cycles, object space, selected-to-active, the fit's
#    own bake settings) into the tree's normal tile; and the albedo takes the
#    same field per texel as contrast - darker in the gaps between clumps,
#    lighter on their tops - so it reads as many leaves rather than one ball.
#    The trunk is untouched (weight 0 below the canopy, faded across the join).
import math
import numpy as np


# ---------------------------------------------------------------- utilities
def hue_of(rgb):
    """Hue in degrees of float rgb (..., 3) in 0..1."""
    r, g, b = rgb[..., 0], rgb[..., 1], rgb[..., 2]
    mx, mn = rgb.max(-1), rgb.min(-1)
    s = np.maximum(mx - mn, 1e-6)
    h = np.where(mx == r, ((g - b) / s) % 6, np.where(mx == g, (b - r) / s + 2, (r - g) / s + 4))
    return h * 60.0


def leafness(rgb):
    """0 = bark-coloured, 1 = leaf-coloured (soft between hue 40 and 52)."""
    h = hue_of(rgb)
    return np.clip((h - 40.0) / 12.0, 0.0, 1.0)


def weld(verts, eps=1e-5):
    """Map each vertex to a welded id (Meshy splits vertices at UV seams)."""
    q = np.round(verts / eps).astype(np.int64)
    _u, inv = np.unique(q, axis=0, return_inverse=True)
    return inv.ravel()


def face_normals(V, F):
    n = np.cross(V[F[:, 1]] - V[F[:, 0]], V[F[:, 2]] - V[F[:, 0]])
    a = np.linalg.norm(n, axis=1)
    return n / np.maximum(a, 1e-12)[:, None], a * 0.5


def vertex_normals(V, F, wid):
    """Area-weighted normals per welded vertex, returned per (split) vertex."""
    fn, fa = face_normals(V, F)
    acc = np.zeros((wid.max() + 1, 3))
    for k in range(3):
        np.add.at(acc, wid[F[:, k]], fn * fa[:, None])
    acc /= np.maximum(np.linalg.norm(acc, axis=1), 1e-12)[:, None]
    return acc[wid]


def smooth_weight(w, F, wid, passes):
    """Laplacian smoothing of a per-vertex weight over the welded mesh."""
    n = wid.max() + 1
    ww = np.zeros(n)
    np.maximum.at(ww, wid, w)
    E = np.concatenate([wid[F[:, [0, 1]]], wid[F[:, [1, 2]]], wid[F[:, [2, 0]]]])
    for _ in range(passes):
        s = np.zeros(n)
        c = np.zeros(n)
        np.add.at(s, E[:, 0], ww[E[:, 1]])
        np.add.at(c, E[:, 0], 1)
        np.add.at(s, E[:, 1], ww[E[:, 0]])
        np.add.at(c, E[:, 1], 1)
        ww = 0.5 * ww + 0.5 * s / np.maximum(c, 1)
    return ww[wid]


def thickness(V, F, rays=7, seed=3):
    """Shape-diameter per face: median distance to the far side along rays cast
    inward in a 25 degree cone about the inward face normal (inf if open)."""
    from mathutils import Vector
    from mathutils.bvhtree import BVHTree
    bvh = BVHTree.FromPolygons([Vector(v) for v in V.tolist()], F.tolist())
    fn, _a = face_normals(V, F)
    C = V[F].mean(1)
    rng = np.random.default_rng(seed)
    out = np.full(len(F), np.inf)
    for i in range(len(F)):
        n = -fn[i]
        t = np.cross(n, [0.0, 1.0, 0.0] if abs(n[1]) < 0.9 else [1.0, 0.0, 0.0])
        t /= np.linalg.norm(t)
        b = np.cross(n, t)
        ds = []
        for k in range(rays):
            if k == 0:
                d = n
            else:
                a = rng.random() * 2 * math.pi
                s = math.tan(math.radians(25)) * math.sqrt(rng.random())
                d = n + s * (math.cos(a) * t + math.sin(a) * b)
                d /= np.linalg.norm(d)
            o = C[i] + d * 1e-4
            hit = bvh.ray_cast(Vector(o.tolist()), Vector(d.tolist()), 4.0)
            if hit[0] is not None:
                ds.append(hit[3])
        if len(ds) >= (rays + 1) // 2:
            out[i] = float(np.median(ds))
    return out


def raster(uv, F, res):
    """Rasterise UV triangles (uv is PER LOOP, three per face, as the fit
    caches it): per texel (rows bottom-first, like the tiles) the
    face index (-1 if none) and barycentrics."""
    fid = np.full((res, res), -1, np.int64)
    bary = np.zeros((res, res, 3), np.float32)
    P = uv.reshape(-1, 3, 2) * res - 0.5     # texel centres at integer coords
    for i in range(len(F)):
        p = P[i]
        x0, y0 = np.floor(p.min(0)).astype(int)
        x1, y1 = np.ceil(p.max(0)).astype(int)
        x0, y0 = max(x0, 0), max(y0, 0)
        x1, y1 = min(x1, res - 1), min(y1, res - 1)
        if x1 < x0 or y1 < y0:
            continue
        xs, ys = np.meshgrid(np.arange(x0, x1 + 1), np.arange(y0, y1 + 1))
        a, b, c = p
        den = (b[1] - c[1]) * (a[0] - c[0]) + (c[0] - b[0]) * (a[1] - c[1])
        if abs(den) < 1e-12:
            continue
        l0 = ((b[1] - c[1]) * (xs - c[0]) + (c[0] - b[0]) * (ys - c[1])) / den
        l1 = ((c[1] - a[1]) * (xs - c[0]) + (a[0] - c[0]) * (ys - c[1])) / den
        l2 = 1 - l0 - l1
        m = (l0 >= -1e-3) & (l1 >= -1e-3) & (l2 >= -1e-3)
        fid[ys[m], xs[m]] = i
        bary[ys[m], xs[m]] = np.stack([l0[m], l1[m], l2[m]], -1)
    return fid, bary


def interp(fid, bary, F, per_vertex):
    """Per-texel barycentric interpolation of a per-vertex array (0 off-mesh)."""
    sh = fid.shape + per_vertex.shape[1:]
    out = np.zeros(sh, np.float64)
    m = fid >= 0
    f = F[fid[m]]
    b = bary[m].astype(np.float64)
    pv = per_vertex[f]                   # (n, 3, ...)
    out[m] = np.einsum("nk,nk...->n...", b, pv)
    return out


def dilate_into(img, cover, px):
    """Grow covered texels' values into uncovered ones (seam margin), px steps."""
    img = img.copy()
    cov = cover.copy()
    for _ in range(px):
        acc = np.zeros_like(img, dtype=np.float64)
        cnt = np.zeros(cov.shape)
        for dy, dx in ((1, 0), (-1, 0), (0, 1), (0, -1)):
            s = np.roll(np.roll(cov, dy, 0), dx, 1)
            v = np.roll(np.roll(img, dy, 0), dx, 1)
            acc += v * s[..., None] if img.ndim == 3 else v * s
            cnt += s
        new = (~cov) & (cnt > 0)
        if img.ndim == 3:
            img[new] = acc[new] / cnt[new][:, None]
        else:
            img[new] = acc[new] / cnt[new]
        cov = cov | new
    return img, cov


def value_noise3(P, scale, seed):
    """Smooth 3D value noise in 0..1 (trilinear over a hashed lattice, smoothstep)."""
    q = P * scale
    i = np.floor(q).astype(np.int64)
    f = q - i
    f = f * f * (3 - 2 * f)

    def h(ix, iy, iz):
        x = (ix * 73856093) ^ (iy * 19349663) ^ (iz * 83492791) ^ (seed * 2654435761)
        x = (x ^ (x >> 13)) * 1274126177
        return ((x ^ (x >> 16)) & 0xffff) / 65535.0
    out = 0.0
    for dx in (0, 1):
        for dy in (0, 1):
            for dz in (0, 1):
                w = (np.where(dx, f[..., 0], 1 - f[..., 0]) * np.where(dy, f[..., 1], 1 - f[..., 1])
                     * np.where(dz, f[..., 2], 1 - f[..., 2]))
                out = out + w * h(i[..., 0] + dx, i[..., 1] + dy, i[..., 2] + dz)
    return out


# ---------------------------------------------------------------- 1. bark
def classify_limbs(d, cfg):
    """Per-face limb mask by shape (see header)."""
    V, F = d["verts"].astype(np.float64), d["faces"].astype(np.int64)
    fn, _a = face_normals(V, F)
    th = thickness(V, F)
    C = V[F].mean(1)
    m = (th < cfg.get("thick", 0.12)) & (np.abs(fn[:, 1]) < cfg.get("ny", 0.75))
    if "y_lo" in cfg:
        m &= C[:, 1] >= cfg["y_lo"]
    if "y_hi" in cfg:
        m &= C[:, 1] <= cfg["y_hi"]
    if "axis_r" in cfg:
        ax = np.array(cfg.get("axis", (0.0, 0.0)))
        m &= np.linalg.norm(C[:, [0, 2]] - ax, axis=1) <= cfg["axis_r"]
    return m, th


def face_leafness(d):
    """Mean leafness of the albedo under each face (3 corners + centroid)."""
    alb = d["alb"].astype(np.float64) / 255.0
    res = alb.shape[0]
    uv = d["uv"].reshape(-1, 3, 2)              # per loop: (n, 3, 2)
    pts = np.concatenate([uv, uv.mean(1, keepdims=True)], 1)
    ij = np.clip((pts * res).astype(int), 0, res - 1)
    return leafness(alb[ij[..., 1], ij[..., 0]]).mean(1)


def repaint_bark(d, cfg, log=print):
    V, F = d["verts"].astype(np.float64), d["faces"].astype(np.int64)
    uv = np.clip(d["uv"].astype(np.float64), 0, 1)
    wid = weld(V)
    limb, _th = classify_limbs(d, cfg)
    fl = face_leafness(d)
    w = np.zeros(len(V))
    for k in range(3):
        np.maximum.at(w, F[limb, k], 1.0)
    w = smooth_weight(w, F, wid, cfg.get("blend", 3))
    alb = d["alb"].astype(np.float64) / 255.0
    res = alb.shape[0]
    fid, bary = raster(uv, F, res)
    cover = fid >= 0
    W = interp(fid, bary, F, w)
    P = interp(fid, bary, F, V)
    leaf = leafness(alb)
    # the tree's own bark: texels on limb faces (or the whole tile) that are
    # bark-coloured
    bark_px = cover & (leaf < 0.05) & (alb.max(-1) > 0.08)
    src = alb[bark_px]
    if len(src) < 200:
        raise RuntimeError("no bark texels to sample")
    lum = src @ np.array([0.3, 0.59, 0.11])
    qs = [np.median(src[(lum >= np.quantile(lum, a)) & (lum <= np.quantile(lum, b))], 0)
          for a, b in ((0.05, 0.2), (0.4, 0.6), (0.8, 0.95))]
    # streak grain running up the limb: noise squashed along y
    g = value_noise3(P * np.array([1.0, 0.15, 1.0]), 60.0, 11)
    g2 = value_noise3(P, 25.0, 12)
    t = np.clip(0.65 * g + 0.35 * g2, 0, 1)[..., None]
    bark = np.where(t < 0.5, qs[0] + (qs[1] - qs[0]) * (t / 0.5),
                    qs[1] + (qs[2] - qs[1]) * ((t - 0.5) / 0.5))
    a = np.clip(W, 0, 1) * leaf
    delta = np.where(cover[..., None], (bark - alb) * a[..., None], 0.0)
    delta, _c = dilate_into(delta, cover, 4)
    new = alb + delta
    changed = (a > 0.05) & cover
    log("BARK %s limb faces %d (%d leaf-coloured), texels repainted %d, bark %s" % (
        cfg.get("name", "?"), int(limb.sum()), int((limb & (fl > 0.5)).sum()), int(changed.sum()),
        np.round(np.array(qs) * 255).astype(int).tolist()))
    d["alb"] = np.clip(np.round(new * 255), 0, 255).astype(np.uint8)
    return d


# ---------------------------------------------------------------- 2. relief
def clump_field(P, centres, radii):
    """max over clumps of a smooth bump (1 - (d/r)^2)^2, 0..1."""
    out = np.zeros(len(P))
    for k in range(0, len(centres), 64):
        c = centres[k:k + 64]
        r = radii[k:k + 64]
        d2 = ((P[:, None, :] - c[None]) ** 2).sum(-1) / (r[None] ** 2)
        out = np.maximum(out, (np.clip(1 - d2, 0, 1) ** 2).max(1))
    return out


def canopy_weight(d, cfg):
    """Per-vertex canopy weight: leaf-coloured vertices above y_min, smoothed."""
    V, F = d["verts"].astype(np.float64), d["faces"].astype(np.int64)
    alb = d["alb"].astype(np.float64) / 255.0
    res = alb.shape[0]
    ij = np.clip((np.clip(d["uv"], 0, 1) * res).astype(int), 0, res - 1)
    ll = leafness(alb[ij[:, 1], ij[:, 0]])          # per loop
    wid = weld(V)
    acc = np.zeros(wid.max() + 1)
    np.maximum.at(acc, wid[F.ravel()], ll)
    w = (acc[wid] > 0.5).astype(np.float64)
    w[V[:, 1] < cfg.get("y_min", 0.0)] = 0.0
    return smooth_weight(w, F, wid, 2), wid


def make_clumps(V, F, w, n, rmin, rmax, seed):
    """Clump centres scattered over the canopy surface (area-weighted)."""
    rng = np.random.default_rng(seed)
    fw = w[F].mean(1)
    _fn, fa = face_normals(V, F)
    p = fa * (fw > 0.9)
    p /= p.sum()
    k = rng.choice(len(F), size=n, p=p)
    r1, r2 = rng.random(n), rng.random(n)
    s = np.sqrt(r1)
    a, b, c = V[F[k, 0]], V[F[k, 1]], V[F[k, 2]]
    pts = a * (1 - s)[:, None] + b * (s * (1 - r2))[:, None] + c * (s * r2)[:, None]
    return pts, rng.uniform(rmin, rmax, n)


def foliage_relief(d, cfg, scene, log=print):
    """Lumpy canopy: displaced low-poly, a re-baked normal tile, clump contrast
    in the albedo (see header). `scene` is a Blender scene to bake in."""
    import bpy
    V = d["verts"].astype(np.float64)
    F = d["faces"].astype(np.int64)
    uv = np.clip(d["uv"].astype(np.float64), 0, 1)
    w, wid = canopy_weight(d, cfg)
    N = vertex_normals(V, F, wid)
    big = make_clumps(V, F, w, cfg.get("n_big", 70), *cfg.get("r_big", (0.07, 0.12)), seed=21)
    fine = make_clumps(V, F, w, cfg.get("n_fine", 900), *cfg.get("r_fine", (0.018, 0.035)), seed=22)
    amp, famp = cfg.get("amp", 0.045), cfg.get("fine_amp", 0.012)
    inset = cfg.get("inset", 0.5)            # shift so the mean push is ~0

    def disp(P, Nn, ww, with_fine):
        f = clump_field(P, *big)
        out = (f - inset) * amp
        if with_fine:
            out = out + (clump_field(P, *fine) - 0.5) * famp
        return P + Nn * (out * ww)[:, None]

    V2 = disp(V, N, w, False)
    # --- high-poly for the bake: the low mesh subdivided 2x, same clumps + fine
    me = bpy.data.meshes.new("relief_hi")
    me.from_pydata(V.tolist(), [], F.tolist())
    hi = bpy.data.objects.new("relief_hi", me)
    scene.collection.objects.link(hi)
    import bmesh
    bm = bmesh.new()
    bm.from_mesh(me)
    bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=1e-5)
    for _ in range(2):
        bmesh.ops.subdivide_edges(bm, edges=bm.edges[:], cuts=1, use_grid_fill=True)
    bmesh.ops.triangulate(bm, faces=bm.faces[:])
    bm.to_mesh(me)
    bm.free()
    HV = np.array([v.co[:] for v in me.vertices])
    HF = np.array([p.vertices[:] for p in me.polygons])
    hwid = np.arange(len(HV))
    HN = vertex_normals(HV, HF, hwid)
    # canopy weight on the hi mesh: nearest low vertex's weight
    from mathutils.kdtree import KDTree
    kd = KDTree(len(V))
    for i, v in enumerate(V):
        kd.insert(v.tolist(), i)
    kd.balance()
    hw = np.array([w[kd.find(v.tolist())[1]] for v in HV])
    HV2 = disp(HV, HN, hw, True)
    # both meshes go to Blender in ITS frame (game -> Blender: x, -z, y)
    B = lambda a: np.stack([a[:, 0], -a[:, 2], a[:, 1]], -1)
    for v, co in zip(me.vertices, B(HV2)):
        v.co = co.tolist()
    lme = bpy.data.meshes.new("relief_lo")
    lme.from_pydata(B(V2).tolist(), [], F.tolist())
    uvl = lme.uv_layers.new(name="UVMap")
    uvl.data.foreach_set("uv", uv.reshape(-1).astype(np.float32))
    lo = bpy.data.objects.new("relief_lo", lme)
    scene.collection.objects.link(lo)
    for p in lme.polygons:
        p.use_smooth = True
    # --- bake (the fit's own settings: Cycles, object space, game frame)
    NRM_BAKE, NRM_TILE = cfg.get("bake", 1024), d["nrm"].shape[0]
    scene.render.engine = "CYCLES"
    scene.cycles.device = "CPU"
    scene.cycles.samples = 1
    bmat = bpy.data.materials.new("relief_bake")
    bmat.use_nodes = True
    lme.materials.append(bmat)
    nb = bpy.data.images.new("relief_nrm", NRM_BAKE, NRM_BAKE, alpha=False, float_buffer=True)
    nb.colorspace_settings.name = "Non-Color"
    tn = bmat.node_tree.nodes.new("ShaderNodeTexImage")
    tn.image = nb
    bmat.node_tree.nodes.active = tn
    for o in bpy.data.objects:
        o.select_set(False)
    hi.select_set(True)
    lo.select_set(True)
    bpy.context.view_layer.objects.active = lo
    ext = float((V.max(0) - V.min(0)).max())
    bpy.ops.object.bake(type="NORMAL", normal_space="OBJECT", normal_r="POS_X", normal_g="POS_Z",
                        normal_b="NEG_Y", margin=16, use_selected_to_active=True,
                        cage_extrusion=0.04 * ext, max_ray_distance=0.10 * ext,
                        target="IMAGE_TEXTURES")
    a = np.empty(NRM_BAKE * NRM_BAKE * 4, np.float32)
    nb.pixels.foreach_get(a)
    n = a.reshape(NRM_BAKE, NRM_BAKE, 4)[..., :3] * 2 - 1
    h2 = NRM_BAKE // NRM_TILE
    n = n.reshape(NRM_TILE, h2, NRM_TILE, h2, 3).mean(axis=(1, 3))
    n /= np.maximum(np.linalg.norm(n, axis=-1, keepdims=True), 1e-6)
    d["nrm"] = np.clip(np.round((n * 0.5 + 0.5) * 255), 0, 255).astype(np.uint8)
    # --- corner normals of the displaced low mesh (game frame)
    lme.update()
    cn = np.empty(len(lme.loops) * 3, np.float32)
    lme.corner_normals.foreach_get("vector", cn)
    cn = cn.reshape(-1, 3)
    d["cn"] = np.stack([cn[:, 0], cn[:, 2], -cn[:, 1]], -1).astype(np.float32)
    d["verts"] = V2.astype(np.float32)
    # --- albedo contrast: gaps darker, clump tops lighter
    alb = d["alb"].astype(np.float64) / 255.0
    res = alb.shape[0]
    fid, bary = raster(uv, F, res)
    cover = fid >= 0
    P = interp(fid, bary, F, V)
    Wt = interp(fid, bary, F, w)
    m = cover & (Wt > 0.01)
    fb = np.zeros((res, res))
    ff = np.zeros((res, res))
    fb[m] = clump_field(P[m], *big)
    ff[m] = clump_field(P[m], *fine)
    lit = (0.55 * fb + 0.45 * ff)                       # 0 gap .. 1 top
    gain = cfg.get("dark", 0.62) + (cfg.get("light", 1.18) - cfg.get("dark", 0.62)) * lit
    g = 1 + (gain - 1) * Wt
    gg, _c = dilate_into(np.where(cover, g, 1.0), cover, 4)
    new = alb * gg[..., None]
    d["alb"] = np.clip(np.round(new * 255), 0, 255).astype(np.uint8)
    for o in (hi, lo):
        bpy.data.objects.remove(o)
    log("RELIEF %s canopy verts %d, max push %.3f, hi tris %d, bbox %s..%s" % (
        cfg.get("name", "?"), int((w > 0.5).sum()), float(np.abs(V2 - V).max()), len(HF),
        np.round(V2.min(0), 3).tolist(), np.round(V2.max(0), 3).tolist()))
    return d
