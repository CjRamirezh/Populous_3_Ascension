# STAMP THE NEW TRIBE CREST ONTO THE MESHY DWELLINGS' WALL PANELS (OURS, rule 3
# exemption: this script is the record of the edit, the crests themselves are
# hand-made, ascension/emblems/crest_<tribe>.png).
#
# Each Meshy dwelling's albedo is one 2048^2 JPEG of thousands of tiny UV
# islands, so a wall sign cannot be repaired in UV space. As fix_red_hut_glyphs.py
# does, every texel is first given its 3D position and normal (the mesh's own
# triangles rasterised into UV space). Then, per node (a dwelling of one tribe):
#
#   1. FIND the panels: texels painted in the tribe's colour on near-vertical
#      wall surfaces are clustered in 3D (a stroke of the old glyph is a few
#      texels wide, a panel's glyph is one cluster); a cluster with a glyph's
#      size is one panel's emblem. Roof gems, door scribbles and fence bits fail
#      the size / planarity / position tests and are left alone.
#   2. ERASE the old glyph: inside the panel's rectangle the paint (dilated) and
#      any dark holes / streaks are replaced by the panel's own clay, taken as a
#      normalised blur of its unpainted texels so the baked shading survives.
#   3. STAMP the crest: the panel's frame is (u = along the wall, v = up); the
#      crest is placed centred on the old glyph, sized to the panel's width,
#      resampled (area-averaged to the texel density) and alpha-composited over
#      the backing, its brightness following the backing's own baked shade.
#
# Output (nothing in the glb changes): per node an RGBA PNG OVERLAY beside the
# glbs, ascension_data/models/crest/<set>_t<k>_crest.png, 1024^2 (the size the
# game loads its albedos at), alpha = how much of the texel the stamp touched,
# holding the finished colours.
# AscensionModels paints it over the glb's albedo when Settings.hut_crest is
# "new" and lifts it again for "meshy"; and <set>_crest.json lists the sites.
#
#   python3 tools/blender/stamp_hut_crests.py [--only dwelling1_large_tribes[:k]]
#           [--debug DIR]
#
# Plain Python 3 (numpy, scipy, Pillow); no Blender.
import io
import json
import os
import sys

import numpy as np
from PIL import Image
from scipy import ndimage as nd
from scipy.sparse import coo_matrix
from scipy.sparse.csgraph import connected_components
from scipy.spatial import cKDTree

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fix_red_hut_glyphs as F  # glb reader, texel rasteriser  # noqa: E402

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
MODELS = os.path.join(ROOT, "ascension_data", "models")
OUT = os.path.join(MODELS, "crest")
EMBLEMS = os.path.join(ROOT, "ascension", "emblems")
TRIBES = ["blue", "red", "yellow", "green"]
SETS = ["dwelling%d_%s_tribes" % (d, s) for d in (1, 2, 3) for s in ("small", "medium", "large")]
SIZE = 2048
DETECT_ONLY = False

# cluster tests (model units; the dwellings are ~2.4 x 2.9 x 1.3 for the large)
LINK = 0.035            # painted texels closer than this are one stroke
MIN_TEXELS = 250
MERGE_W = 0.40          # a merged glyph is at most this wide / tall
MERGE_H = 0.60
Y_BAND = (0.10, 0.85)   # wall heights considered
H_RANGE = (0.18, 0.62)  # a glyph's height
W_RANGE = (0.09, 0.42)  # ... and width


def hsv(rgb):
    c = rgb.astype(np.float32) / 255.0
    mx, mn = c.max(-1), c.min(-1)
    dl = np.maximum(mx - mn, 1e-6)
    r, g, b = c[..., 0], c[..., 1], c[..., 2]
    h = np.where(mx == r, ((g - b) / dl) % 6, np.where(mx == g, (b - r) / dl + 2, (r - g) / dl + 4)) * 60
    return h, (mx - mn) / np.maximum(mx, 1e-6), mx


def paint_mask(rgb, t):
    """Texels painted in the tribe's colour (hue and saturation; the clay is
    hue ~35-45 at saturation < 0.35, the wood hue 20-35)."""
    h, s, v = hsv(rgb)
    if t == 0:                                  # blue
        return (h > 195) & (h < 265) & (s > 0.45) & (v > 0.42)
    if t == 1:                                  # red / orange-red
        return ((h < 16) | (h > 335)) & (s > 0.55) & (v > 0.35)
    if t == 2:                                  # yellow, past the clay's hue
        return (h > 47) & (h < 68) & (s > 0.30) & (v > 0.45)
    return (h > 85) & (h < 195) & (s > 0.25) & (v > 0.25)    # green / teal


def load_node(glb, node):
    d, j, base = F.read_glb(glb)
    names = [n["name"] for n in j["nodes"]]
    if node not in names:
        return None
    p = j["meshes"][j["nodes"][names.index(node)]["mesh"]]["primitives"][0]
    a = p["attributes"]
    pos = F.accessor(d, j, base, a["POSITION"]).astype(np.float32)
    nrm = F.accessor(d, j, base, a["NORMAL"]).astype(np.float32)
    uv = F.accessor(d, j, base, a["TEXCOORD_0"]).astype(np.float32)
    idx = F.accessor(d, j, base, p["indices"]).reshape(-1, 3).astype(np.int64)
    ti = j["materials"][p["material"]]["pbrMetallicRoughness"]["baseColorTexture"]["index"]
    im = Image.open(io.BytesIO(F.image_bytes(d, j, base, j["textures"][ti]["source"]))).convert("RGB")
    return pos, nrm, uv, idx, np.array(im)


def find_sites(P, N, use, rgb, t):
    """Panel emblems: [{c: (x,y,z) centre, n: outward normal, w, h, ...}]."""
    paint = (paint_mask(rgb, t) & use & (np.abs(N[..., 1]) < 0.55)
             & (P[..., 1] > Y_BAND[0]) & (P[..., 1] < Y_BAND[1]))
    ys, xs = np.nonzero(paint)
    p = P[ys, xs]
    # the thatch: texels facing up above the wall band; its centre and reach
    rf = use & (N[..., 1] > 0.5) & (P[..., 1] > 0.6)
    rxz = P[rf][:, [0, 2]]
    roof_c = rxz.mean(0)
    roof_r = float(np.percentile(np.hypot(*(rxz - roof_c).T), 92)) * 1.05
    if len(p) < MIN_TEXELS:
        return [], paint
    # the wall is a shell with both faces painted: link in (position, normal) so
    # the outside and the inside of one panel are two clusters, not one
    p6 = np.concatenate([p, N[ys, xs] * 0.04], 1)
    pairs = cKDTree(p6).query_pairs(LINK, output_type="ndarray")
    m = coo_matrix((np.ones(len(pairs)), (pairs[:, 0], pairs[:, 1])), shape=(len(p),) * 2)
    n, lab = connected_components(m, directed=False)
    # strokes of one glyph can sit a little apart (a broken outline): merge
    # clusters whose centres are within a glyph's width of each other
    cen = np.array([p[lab == k].mean(0) for k in range(n)])
    cnt = np.bincount(lab, minlength=n)
    keep = [k for k in range(n) if cnt[k] >= 25]
    parent = {k: k for k in keep}

    def find(k):
        while parent[k] != k:
            k = parent[k]
        return k
    # merge fragments of one glyph: clusters whose centres are within a glyph's
    # reach AND whose union is still glyph-sized (so two panels never fuse)
    boxes = {k: [p[lab == k].min(0), p[lab == k].max(0)] for k in keep}
    changed = True
    while changed:
        changed = False
        roots = sorted({find(k) for k in keep})
        for i, a in enumerate(roots):
            for b in roots[i + 1:]:
                if find(a) == find(b):
                    continue
                ca = (boxes[a][0] + boxes[a][1]) / 2
                cb = (boxes[b][0] + boxes[b][1]) / 2
                if np.linalg.norm(ca - cb) > 0.20:
                    continue
                lo = np.minimum(boxes[a][0], boxes[b][0])
                hi = np.maximum(boxes[a][1], boxes[b][1])
                ext = hi - lo
                if np.hypot(ext[0], ext[2]) > MERGE_W or ext[1] > MERGE_H:
                    continue
                parent[find(b)] = find(a)
                boxes[a] = [lo, hi]
                changed = True
                break
            if changed:
                break
    groups = {}
    for k in keep:
        groups.setdefault(find(k), []).append(k)
    sites = []
    for ks in groups.values():
        sel = np.isin(lab, ks)
        q = p[sel]
        if sel.sum() < MIN_TEXELS:
            continue
        # the wall's normal from the PLANE of the paint (smallest variance of its
        # ground-plane footprint); the mesh's own normals are too noisy here.
        # The sign follows the texels' own normals (outside face vs inside face).
        xz = q[:, [0, 2]] - q[:, [0, 2]].mean(0)
        ev, evec = np.linalg.eigh(xz.T @ xz / len(xz))
        nn = np.array([evec[0, 0], 0.0, evec[1, 0]])
        if (N[ys[sel], xs[sel]] @ nn).mean() < 0:
            nn = -nn
        tt = np.cross([0, 1, 0], nn)
        u = (q - q.mean(0)) @ tt
        v = q[:, 1]
        lo_u, hi_u = np.percentile(u, [1, 99])
        lo_v, hi_v = np.percentile(v, [1, 99])
        w, h = hi_u - lo_u, hi_v - lo_v
        if not (H_RANGE[0] <= h <= H_RANGE[1] and W_RANGE[0] <= w <= W_RANGE[1]):
            sites.append({"rejected": True, "texels": int(sel.sum()), "w": float(w), "h": float(h),
                          "c": q.mean(0).tolist()})
            continue
        # real paint is bright and saturated; a door's dark blue-grey is not
        hh, ss, vv = hsv(rgb[ys[sel], xs[sel]])
        if np.median(vv) < 0.32 or np.median(ss) < 0.30:
            sites.append({"rejected": True, "texels": int(sel.sum()), "w": float(w), "h": float(h),
                          "c": q.mean(0).tolist(), "why": "dull (not paint)"})
            continue
        # flatness: the paint must lie on a plane (the wall), not a roof edge
        off = (q - q.mean(0)) @ nn
        if off.std() > 0.03:
            sites.append({"rejected": True, "texels": int(sel.sum()), "w": float(w), "h": float(h),
                          "c": q.mean(0).tolist(), "why": "not flat"})
            continue
        cu = (lo_u + hi_u) / 2
        c = q.mean(0) + tt * (cu - 0.0)  # q.mean has u = 0 by construction
        c[1] = (lo_v + hi_v) / 2
        # the emblem must be on the BUILDING: the fence ring (rope and posts are
        # painted yellow-ish too) lies outside the thatch's reach
        if np.hypot(c[0] - roof_c[0], c[2] - roof_c[1]) > roof_r:
            sites.append({"rejected": True, "texels": int(sel.sum()), "w": float(w), "h": float(h),
                          "c": q.mean(0).tolist(), "why": "outside the roof (fence)"})
            continue
        sites.append({"c": c.tolist(), "n": nn.tolist(), "t": tt.tolist(), "w": float(w), "h": float(h),
                      "texels": int(sel.sum())})
    # one emblem per place: of two boxes that overlap, keep the one with more paint
    good = sorted([x for x in sites if not x.get("rejected")], key=lambda x: -x["texels"])
    kept = []
    for x in good:
        cx, cu = np.array(x["c"]), np.array(x["t"])
        dup = False
        for y in kept:
            d = np.array(y["c"]) - cx
            du = abs(d @ cu)
            dv = abs(d[1])
            dn = abs(d @ np.array(x["n"]))
            if du < (x["w"] + y["w"]) * 0.35 and dv < (x["h"] + y["h"]) * 0.35 and dn < 0.12:
                dup = True
                break
        if dup:
            x["rejected"] = True
            x["why"] = "overlaps a bigger emblem"
        else:
            kept.append(x)
    return sites, paint


def texel_density(pos, uv, idx, c, radius):
    """Texels per model unit near c (median over the triangles round it)."""
    tri = pos[idx]
    ctr = tri.mean(1)
    near = np.nonzero(np.linalg.norm(ctr - c, axis=1) < radius)[0]
    if len(near) == 0:
        return 600.0
    a3 = 0.5 * np.linalg.norm(np.cross(tri[near, 1] - tri[near, 0], tri[near, 2] - tri[near, 0]), axis=1)
    t = uv[idx[near]] * SIZE
    a2 = 0.5 * np.abs((t[:, 1, 0] - t[:, 0, 0]) * (t[:, 2, 1] - t[:, 0, 1])
                      - (t[:, 2, 0] - t[:, 0, 0]) * (t[:, 1, 1] - t[:, 0, 1]))
    ok = a3 > 1e-9
    return float(np.sqrt(np.median(a2[ok] / a3[ok])))


def srgb_luma(x):
    return 0.299 * x[..., 0] + 0.587 * x[..., 1] + 0.114 * x[..., 2]


def stamp(pos, uv, idx, P, N, use, rgb, sites, crest, t):
    """Returns (new rgb, changed mask)."""
    out = rgb.astype(np.float32).copy()
    changed = np.zeros(rgb.shape[:2], bool)
    paint = paint_mask(rgb, t)
    paint_d = nd.binary_dilation(paint, iterations=3)
    dark = srgb_luma(rgb.astype(np.float32)) < 55
    jobs = []
    for s in sites:
        c = np.array(s["c"]); nn = np.array(s["n"]); tt = np.array(s["t"])
        W = min(max(s["w"] * 1.45, 0.14), 0.40)
        Hc = W * crest.shape[0] / crest.shape[1]
        d = P - c
        u = d @ tt
        v = d[..., 1]
        dn = d @ nn
        facing = (N @ nn) > 0.15
        # erase region: the old glyph's box and the crest's, with a margin
        ex = max(s["w"], W) * 0.5 + 0.09
        ey = max(s["h"], Hc) * 0.5 + 0.10
        reg = use & facing & (np.abs(dn) < 0.06) & (np.abs(u) < ex) & (np.abs(v - 0.0) < ey)
        # the old glyph's oval, with the pale halo Meshy's paint leaves round it
        oval = (u / (s["w"] * 0.5 + 0.055)) ** 2 + ((P[..., 1] - c[1]) / (s["h"] * 0.5 + 0.07)) ** 2 < 1
        near = (u / (s["w"] * 0.5 + 0.09)) ** 2 + ((P[..., 1] - c[1]) / (s["h"] * 0.5 + 0.10)) ** 2 < 1
        jobs.append((s, c, nn, tt, W, Hc, u, v, reg, oval, near))
    # clay reference luma over all regions (unpainted texels)
    def clay_of(reg, oval):
        """The panel's clay: unpainted texels near the glyph that sit within a
        tolerance of their own median colour (so stone, rope and wood go)."""
        cand = reg & ~paint_d & ~dark & ~oval
        if cand.sum() < 40:
            return cand, None
        # the clay is the BRIGHT mode: the glyph's smudges, baked shadow and
        # the crevices between panels all read darker than the plaster
        lum = srgb_luma(out)
        cand = cand & (lum >= np.percentile(lum[cand], 65))
        med = np.median(out[cand], axis=0)
        ok = cand
        for _ in range(2):
            ok = cand & (np.abs(out - med).max(-1) < 42)
            if ok.sum() < 40:
                ok = cand
                break
            med = np.median(out[ok], axis=0)
        return ok, med
    meds = []
    for *_, reg, oval, near in jobs:
        _, m = clay_of(reg, oval)
        if m is not None:
            meds.append(srgb_luma(m))
    ref = float(np.median(meds)) if meds else 180.0
    for s, c, nn, tt, W, Hc, u, v, reg, oval, near in jobs:
        v = P[..., 1] - c[1]
        good, _m = clay_of(reg, oval)
        if good.sum() < 40:
            continue
        # backing: normalised blur of the good texels (keeps the baked shade)
        wgt = good.astype(np.float32)
        sig = 9.0
        num = np.stack([nd.gaussian_filter(out[..., i] * wgt, sig) for i in range(3)], -1)
        den = nd.gaussian_filter(wgt, sig)[..., None]
        # fill texels the blur does not reach from the nearest good texel
        back = num / np.maximum(den, 1e-4)
        far = (den[..., 0] < 1e-3)
        if far.any():
            _, (iy, ix) = nd.distance_transform_edt(~good, return_indices=True)
            back[far] = out[iy[far], ix[far]]
        # erased area: old paint/dark inside the box (dilated a little) plus the
        # whole crest footprint
        px_d = texel_density(pos, uv, idx, c, 0.12)
        crest_px = max(8, int(round(W * px_d)))
        crest_img = Image.fromarray(crest).resize(
            (crest_px, max(2, int(round(crest_px * Hc / W)))), Image.LANCZOS)
        ca = np.asarray(crest_img, np.float32) / 255.0
        cu = u / W + 0.5
        cv = 0.5 - v / Hc
        # the crest and the erasing only ever touch PLASTER (pale, unsaturated) or
        # the old glyph's own oval: never a post, a stone or the door frame that
        # happens to stand in the crest's box
        hh_, ss_, vv_ = hsv(rgb)
        plaster = nd.binary_dilation((ss_ < 0.40) & (vv_ > 0.55), iterations=1)
        surf = oval | paint_d | plaster
        inside = reg & surf & (cu >= 0) & (cu <= 1) & (cv >= 0) & (cv <= 1)
        erase = (reg & oval) | inside
        # sample the crest (bilinear) where inside
        ys, xs = np.nonzero(inside)
        fx = cu[ys, xs] * (ca.shape[1] - 1)
        fy = cv[ys, xs] * (ca.shape[0] - 1)
        samp = np.stack([nd.map_coordinates(ca[..., i], [fy, fx], order=1, mode="nearest")
                         for i in range(4)], -1)
        res = out.copy()
        # plaster grain: the clay texels' own residual from the blur, drawn at
        # random (a flat fill reads as a painted-over patch)
        gy, gx = np.nonzero(good)
        ey, ex_ = np.nonzero(erase)
        rng = np.random.RandomState(1234)
        pick = rng.randint(0, len(gy), len(ey))
        grain = (out[gy[pick], gx[pick]] - back[gy[pick], gx[pick]]) * 0.9
        res[ey, ex_] = back[ey, ex_] + grain
        shade = np.clip(srgb_luma(back[ys, xs]) / ref, 0.60, 1.12)[:, None]
        col = samp[:, :3] * 255.0 * shade
        a = samp[:, 3:4]
        res[ys, xs] = res[ys, xs] * (1 - a) + col * a
        out = res
        changed |= erase
    return np.clip(out, 0, 255).astype(np.uint8), changed


def debug_views(P, N, use, rgb, sites, path):
    """Four orthographic views of the wall texels with every cluster boxed
    (green = a panel emblem, red = rejected), to read the detection by eye."""
    from PIL import ImageDraw
    sel = use & (np.abs(N[..., 1]) < 0.75)
    p, col = P[sel], rgb[sel]
    sc = 170.0
    tiles = []
    for yaw in (0, 90, 180, 270):
        a = np.radians(yaw)
        R = np.array([[np.cos(a), 0, np.sin(a)], [0, 1, 0], [-np.sin(a), 0, np.cos(a)]])
        q = p @ R.T
        W, H = int(2.9 * sc), int(1.5 * sc)
        x = ((q[:, 0] + 1.45) * sc).astype(int)
        y = H - 1 - (q[:, 1] * sc).astype(int)
        ok = (x > 1) & (x < W - 2) & (y > 1) & (y < H - 2)
        o = np.argsort(q[ok, 2])
        img = np.zeros((H, W, 3), np.uint8)
        xs, ys, cs = x[ok][o], y[ok][o], col[ok][o]
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                img[ys + dy, xs + dx] = cs
        im = Image.fromarray(img)
        d = ImageDraw.Draw(im)
        for s_ in sites:
            c = np.array(s_["c"]) @ R.T
            nn = s_.get("n")
            rej = s_.get("rejected")
            hw, hh = s_["w"] / 2 * sc, s_["h"] / 2 * sc
            cx, cy = (c[0] + 1.45) * sc, H - 1 - c[1] * sc
            d.rectangle([cx - hw, cy - hh, cx + hw, cy + hh], outline=(255, 60, 60) if rej else (60, 255, 60))
        tiles.append(im)
    out = Image.new("RGB", (tiles[0].width * 2, tiles[0].height * 2))
    for i, t in enumerate(tiles):
        out.paste(t, ((i % 2) * t.width, (i // 2) * t.height))
    out.save(path)


def process(set_name, k, crest, debug=None):
    glb = os.path.join(MODELS, set_name + "_meshy.glb")
    # the node is the tribe's own original id
    d, j, base = F.read_glb(glb)
    node = [n["name"] for n in j["nodes"]][k]
    pos, nrm, uv, idx, rgb = load_node(glb, node)
    P, N, use = F.rasterise(pos, uv, nrm, idx, SIZE)
    sites, paint = find_sites(P, N, use, rgb, k)
    good = [s for s in sites if not s.get("rejected")]
    print("%s %s t%d: %d sites (%d rejected)" % (set_name, node, k, len(good), len(sites) - len(good)))
    for s in sites:
        print("   ", "REJECT" if s.get("rejected") else "site  ", "texels=%d w=%.3f h=%.3f c=%s %s" % (
            s["texels"], s["w"], s["h"], np.round(s["c"], 2).tolist(), s.get("why", "")))
    if debug:
        os.makedirs(debug, exist_ok=True)
        debug_views(P, N, use, rgb, sites, os.path.join(debug, "%s_t%d_sites.png" % (set_name, k)))
    if not good:
        # a node with no panel found has no overlay (drop a stale one)
        stale = os.path.join(OUT, "%s_t%d_crest.png" % (set_name, k))
        if os.path.exists(stale) and not DETECT_ONLY:
            os.remove(stale)
    if not good or DETECT_ONLY:
        return node, good, None
    new, changed = stamp(pos, uv, idx, P, N, use, rgb, good, crest, k)
    # The game caps its albedos at 1024^2 (AscensionModels.TEX_MAX), so the
    # overlay is written at 1024^2: a 2x2 box filter of the changed texels
    # (colour weighted by coverage, alpha = coverage), laid over the glb's own
    # downscaled albedo with an ordinary alpha blend. Only texels that really
    # differ travel, which keeps the PNG small.
    differs = changed & (np.abs(new.astype(int) - rgb.astype(int)).max(-1) > 1)
    cov = differs.astype(np.float32)
    col = new.astype(np.float32) * cov[..., None]

    def box(x):
        return x.reshape(SIZE // 2, 2, SIZE // 2, 2, *x.shape[2:]).sum((1, 3))
    ca = box(cov)
    cc = box(col) / np.maximum(ca, 1e-6)[..., None]
    ov = np.zeros((SIZE // 2, SIZE // 2, 4), np.uint8)
    keep = ca > 0
    ov[keep, :3] = np.clip(cc[keep], 0, 255).astype(np.uint8)
    ov[..., 3] = np.round(ca / 4 * 255).astype(np.uint8)
    os.makedirs(OUT, exist_ok=True)
    Image.fromarray(ov, "RGBA").save(os.path.join(OUT, "%s_t%d_crest.png" % (set_name, k)), optimize=True)
    if debug:
        os.makedirs(debug, exist_ok=True)
        Image.fromarray(new).save(os.path.join(debug, "%s_t%d_albedo.png" % (set_name, k)))
    return node, good, changed


def main():
    only, debug = None, None
    a = sys.argv[1:]
    while a:
        x = a.pop(0)
        if x == "--only":
            only = a.pop(0)
        elif x == "--debug":
            debug = a.pop(0)
        elif x == "--detect":
            global DETECT_ONLY
            DETECT_ONLY = True
    sets = SETS
    tribes = range(4)
    if only:
        sets = [only.split(":")[0]]
        if ":" in only:
            tribes = [int(only.split(":")[1])]
    crests = [np.array(Image.open(os.path.join(EMBLEMS, "crest_%s.png" % n)).convert("RGBA")) for n in TRIBES]
    for s in sets:
        info = {}
        for k in tribes:
            node, sites, changed = process(s, k, crests[k], debug)
            info[node] = {"tribe": k, "sites": [{kk: s_[kk] for kk in ("c", "n", "w", "h", "texels")}
                                                for s_ in sites],
                          "texels": int(changed.sum()) if changed is not None else 0}
        with open(os.path.join(OUT, s + "_crest.json"), "w") as f:
            json.dump(info, f, indent=1)


if __name__ == "__main__":
    main()
