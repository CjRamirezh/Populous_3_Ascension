# MESHY TREES (OURS) - fits fifteen Meshy-generated trees into the game's model
# frame and packs them into ONE glb, the third choice ("meshy") of the look key
# Settings.tree_model (render/AscensionModels.gd TREES_MESHY_GLB). Our own
# asset: exempt from CLAUDE.md rule 3 for now; the raw Meshy models are kept
# locally and not committed (ascension/meshy/README.md, .gitignore). Blender 5.0.1:
#
#   /Applications/Blender.app/Contents/MacOS/Blender --background \
#       --python tools/blender/fit_meshy_trees.py
#
#   env TREES_SRC_DIR=<dir>      the Meshy downloads: objNNN.glb (remeshed, 2K PBR)
#                                and objNNN_pre_remeshed_glb.glb (the high-poly)
#                                (default ascension/meshy/trees_concept_v1)
#   env TREES_SRC_objNNN=<glb>   per-tree override of the low-poly source, and
#   env TREES_PRE_objNNN=<glb>   of its high-poly (a redone tree is re-fitted
#                                alone: also set TREES_ONLY)
#   env TREES_ONLY=067,013       re-fit only these (comma list, with or without
#                                "obj"); every other tree comes from the cache
#                                of its last fit (a tree with no cache is
#                                fitted anyway). TREES_REFIT=all refits all.
#   env TREES_PATCH=1            re-fit ONLY the TREES_ONLY trees and take every other
#                                tree out of the COMMITTED outputs (TREES_BASE_DIR, default
#                                ascension_data/models: nodes, albedo tiles, normal
#                                tiles, report), for when the raw sources of the other
#                                trees are gone. Needs TREES_ONLY. The albedo tiles of
#                                the others pass through the JPEG atlas once more.
#   env TREES_OUT_DIR=<dir>      write the three outputs here instead of ascension_data/models
#   env TREES_CACHE=<dir>        per-tree fit cache (default ascension/meshy/
#                                trees_fit_cache; local, not committed)
#
# Writes
#   ascension_data/models/trees_meshy.glb   one node "objNNN" per original
#        (one node per tree), ONE material "trees_meshy" (a 4x4 atlas of the trees'
#        albedos, JPEG), COLOR_0 "Col" = 1 (Meshy's albedo carries its own AO)
#   ascension_data/models/trees_meshy_normal.png   the OBJECT-space normal
#        atlas in the game frame (n * 0.5 + 0.5), baked FROM THE HIGH-POLY
#        onto the low-poly (render/model_ascension.gdshader ASC_NORMAL_MAP,
#        found by AscensionModels from the material name)
#   ascension_data/models/trees_meshy.json   per-tree fit report
#
# THE FIT (the game frame of tools/blender/export_reference.py: x mirrored,
# centred on x/z over the vertex bbox, base y = 0, one unit = one cell):
#   1. Meshy's frame (Blender z up, centred) -> game (x, z, -y).
#   2. YAW. The tree is turned about the vertical to the candidate (15 degree
#      steps; a rotation, never a mirror) whose surface best overlaps the
#      original's in a 10^3 occupancy grid, so a lean or a side crown stays on
#      the same side as the original's.
#   3. Per-axis scale onto the original's bbox, then the trunk foot (the lowest
#      3% of the tree) is seated on the original's foot centre, at y = 0.
#   4. Normal bake: Cycles selected-to-active, high-poly -> low-poly, OBJECT
#      space, each tree in its own tile of the atlas (the Meshy UVs, kept).
#   5. Repairs (tools/blender/meshy_tree_fix.py, table REPAIRS below): bark on
#      obj065's leaf-painted stem, clumped relief on obj066-069's ball canopies.
import bpy, os, json, math, subprocess, sys
import numpy as np
from mathutils import Vector

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
SRC_DIR = os.environ.get("TREES_SRC_DIR") or os.path.join(ROOT, "ascension", "meshy", "trees_concept_v1")
CACHE = os.environ.get("TREES_CACHE") or os.path.join(ROOT, "ascension", "meshy", "trees_fit_cache")
REF_DIR = os.path.join(ROOT, "ascension", "reference")
OUT_DIR = os.environ.get("TREES_OUT_DIR") or os.path.join(ROOT, "ascension_data", "models")
OUT_GLB = os.path.join(OUT_DIR, "trees_meshy.glb")
OUT_NRM = os.path.join(OUT_DIR, "trees_meshy_normal.png")
OUT_JSON = os.path.join(OUT_DIR, "trees_meshy.json")

TREES = ["obj013", "obj014", "obj015", "obj060", "obj061", "obj062", "obj063", "obj064",
         "obj065", "obj066", "obj067", "obj068", "obj069", "obj070", "obj071"]
GRID = 4                    # atlas is GRID x GRID tiles
ALB_TILE = 768              # albedo px per tile -> 3072^2
NRM_BAKE = 1024             # bake px per tile, averaged down to NRM_TILE
NRM_TILE = 512              # -> 2048^2 normal atlas
FOOT_FRAC = 0.03
YAW_STEP = 15
os.makedirs(CACHE, exist_ok=True)
os.makedirs(OUT_DIR, exist_ok=True)

only = [t.strip() for t in os.environ.get("TREES_ONLY", "").split(",") if t.strip()]
only = ["obj%03d" % int(t.replace("obj", "")) for t in only]
refit_all = os.environ.get("TREES_REFIT") == "all"


def G(v):
    """Blender (x, y, z) -> glTF/game (x, z, -y)."""
    return np.stack([v[..., 0], v[..., 2], -v[..., 1]], axis=-1)


def B(v):
    """game (x, y, z) -> Blender (x, -z, y)."""
    return np.stack([v[..., 0], -v[..., 2], v[..., 1]], axis=-1)


def import_glb(path):
    before = set(bpy.data.objects)
    bpy.ops.import_scene.gltf(filepath=path)
    new = [o for o in bpy.data.objects if o not in before and o.type == "MESH"]
    assert len(new) == 1, "expected one mesh in %s, got %d" % (path, len(new))
    ob = new[0]
    for o in bpy.data.objects:
        o.select_set(False)
    ob.select_set(True)
    bpy.context.view_layer.objects.active = ob
    if ob.parent is not None:
        bpy.ops.object.parent_clear(type="CLEAR_KEEP_TRANSFORM")
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
    return ob


def co_of(ob):
    n = len(ob.data.vertices)
    a = np.empty(n * 3, dtype=np.float32)
    ob.data.vertices.foreach_get("co", a)
    return a.reshape(n, 3)


def set_co(ob, arr):
    ob.data.vertices.foreach_set("co", np.ascontiguousarray(arr, dtype=np.float32).ravel())
    ob.data.update()


def image_px(img):
    w, h = img.size
    a = np.empty(w * h * img.channels, dtype=np.float32)
    img.pixels.foreach_get(a)
    return a.reshape(h, w, img.channels)


def sample_surface(V, F, n, rng):
    a, b, c = V[F[:, 0]], V[F[:, 1]], V[F[:, 2]]
    area = np.linalg.norm(np.cross(b - a, c - a), axis=1)
    p = area / area.sum()
    k = rng.choice(len(F), size=n, p=p)
    r1, r2 = rng.random(n), rng.random(n)
    s = np.sqrt(r1)
    return (a[k] * (1 - s)[:, None] + b[k] * (s * (1 - r2))[:, None] + c[k] * (s * r2)[:, None])


def occupancy(P, lo, hi, g=10):
    q = (P - lo) / np.maximum(hi - lo, 1e-6)
    ok = np.all((q >= 0) & (q < 1), axis=1)
    idx = np.floor(q[ok] * g).astype(int)
    occ = np.zeros((g, g, g), bool)
    occ[idx[:, 0], idx[:, 1], idx[:, 2]] = True
    return occ


def tris_of(ob):
    ob.data.calc_loop_triangles()
    return np.array([tuple(t.vertices) for t in ob.data.loop_triangles], dtype=np.int64)


def foot_centre(V, absh=None):
    """Centre (x, z) of the lowest vertices: those within `absh` of the bottom
    (the tests' 0.03 cell, in the units of V), else the lowest FOOT_FRAC of the height."""
    h = V[:, 1].max() - V[:, 1].min()
    m = V[:, 1] < V[:, 1].min() + (absh if absh is not None else FOOT_FRAC * h)
    return V[m][:, [0, 2]].mean(0)


def fit_one(name):
    """Fit one tree; returns the cache dict (and writes it)."""
    if name in PAIRS:
        return fit_pair(name)
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    low_path = os.environ.get("TREES_SRC_" + name) or os.path.join(SRC_DIR, name + ".glb")
    hi_path = os.environ.get("TREES_PRE_" + name) or os.path.join(SRC_DIR, name + "_pre_remeshed_glb.glb")
    ref_path = os.path.join(REF_DIR, name + ".glb")
    if not os.path.exists(ref_path):
        os.makedirs(REF_DIR, exist_ok=True)
        subprocess.run(["python3", os.path.join(ROOT, "tools", "blender", "export_reference.py"),
                        name, ref_path], check=True, stdout=subprocess.DEVNULL)
    ref = import_glb(ref_path)
    RV = G(co_of(ref))
    RF = tris_of(ref)
    r_lo, r_hi = RV.min(0), RV.max(0)
    r_foot = foot_centre(RV, 0.03)
    rng = np.random.default_rng(7)
    ref_pts = sample_surface(RV, RF, 6000, rng)
    ref_occ = occupancy(ref_pts, r_lo, r_hi)

    low = import_glb(low_path)
    hi = import_glb(hi_path)
    src_tris = len(low.data.polygons)
    LV = G(co_of(low))
    LF = tris_of(low)
    cand_pts = sample_surface(LV, LF, 6000, rng)

    def rot(P, yaw):
        c, sn = math.cos(yaw), math.sin(yaw)
        return np.stack([P[..., 0] * c - P[..., 2] * sn, P[..., 1],
                         P[..., 0] * sn + P[..., 2] * c], -1)

    def solve(yaw):
        """The fit as a PIECEWISE-linear map per horizontal axis, pivoting on the
        trunk foot: each side of the foot is scaled so the bbox edge lands on the
        original's, the foot lands on the original's foot, y is scaled
        uniformly-to-height and seated on 0. Each side's scale is clamped to
        0.2..2.5x the plain bbox scale (the report shows when that bites)."""
        Q = rot(LV, yaw)
        lo_, hi_ = Q.min(0), Q.max(0)
        f = foot_centre(Q, 0.03 * (hi_[1] - lo_[1]) / max(r_hi[1] - r_lo[1], 1e-6))
        par = {"lo": lo_, "hi": hi_, "f": f}
        sc = []
        for k, a in enumerate((0, 2)):
            mean = (r_hi[a] - r_lo[a]) / max(hi_[a] - lo_[a], 1e-6)
            sn_ = (r_foot[k] - r_lo[a]) / max(f[k] - lo_[a], 1e-6)
            sp_ = (r_hi[a] - r_foot[k]) / max(hi_[a] - f[k], 1e-6)
            sc.append((float(np.clip(sn_, 0.2 * mean, 2.5 * mean)),
                       float(np.clip(sp_, 0.2 * mean, 2.5 * mean))))
        par["sc"] = sc
        par["sy"] = (r_hi[1] - r_lo[1]) / max(hi_[1] - lo_[1], 1e-6)
        return par

    def apply(P, yaw, par):
        Q = rot(P, yaw)
        out = np.empty_like(Q)
        for k, a in enumerate((0, 2)):
            d = Q[..., a] - par["f"][k]
            sn_, sp_ = par["sc"][k]
            out[..., a] = r_foot[k] + np.where(d < 0, d * sn_, d * sp_)
        out[..., 1] = (Q[..., 1] - par["lo"][1]) * par["sy"] + r_lo[1]
        return out

    best = None
    for k in range(0, 360, YAW_STEP):
        yaw = math.radians(k)
        par = solve(yaw)
        o = occupancy(apply(cand_pts, yaw, par), r_lo, r_hi)
        iou = (o & ref_occ).sum() / max((o | ref_occ).sum(), 1)
        P = apply(cand_pts, yaw, par)
        over = np.maximum(r_lo - P.min(0), 0).sum() + np.maximum(P.max(0) - r_hi, 0).sum()
        score = iou - 3.0 * over
        if best is None or score > best[0]:
            best = (score, k, par, iou)
    _score, yawdeg, par, iou = best
    yaw = math.radians(yawdeg)
    s = np.array([par["sc"][0][0], par["sc"][0][1], par["sy"], par["sc"][1][0], par["sc"][1][1]])
    for ob in (low, hi):
        set_co(ob, B(apply(G(co_of(ob)), yaw, par)))
    # the piecewise map moves the MEAN of the foot vertices (they straddle the
    # pivot); a rigid shift puts the foot's centre exactly on the original's
    # (limited so the bbox stays within 0.03 of the original's: obj015's twin
    # legs make the foot mean a poor anchor, and its bbox matters more)
    f_now = foot_centre(G(co_of(low)), 0.03)
    cur = G(co_of(low))
    shift = np.zeros(3)
    for k, a_ in enumerate((0, 2)):
        want = r_foot[k] - f_now[k]
        lo_ok = (r_lo[a_] - 0.03) - cur[:, a_].min()
        hi_ok = (r_hi[a_] + 0.03) - cur[:, a_].max()
        shift[a_] = float(np.clip(want, min(lo_ok, hi_ok), max(lo_ok, hi_ok))) if lo_ok <= hi_ok \
            else (lo_ok + hi_ok) / 2
    for ob in (low, hi):
        set_co(ob, B(G(co_of(ob)) + shift))
    LV = G(co_of(low))
    print("TREE_FIT %s yaw=%d iou=%.2f scale=%s bbox %s %s ref %s %s" % (
        name, yawdeg, iou, np.round(s, 3), np.round(LV.min(0), 3), np.round(LV.max(0), 3),
        np.round(r_lo, 3), np.round(r_hi, 3)))

    out = finish(scene, name, low, hi, float((r_hi - r_lo).max()))
    out.update(yaw=yawdeg, iou=iou, scale=s, src_tris=src_tris, ref_lo=r_lo, ref_hi=r_hi)
    np.savez_compressed(os.path.join(CACHE, name + ".npz"), **out)
    return out


# obj067 is TWO separate trees in the original (a tall pine and a shorter one
# with a smaller crown, not touching), so its Meshy source - one pine - is
# placed twice. Targets read off export_reference.py obj067's two trunks (game
# frame): tall trunk foot (-0.12, 0.14), height 1.975, crown radius 0.49 about
# (0, 0); short trunk foot (0.30, -0.32), height 1.14, crown radius ~0.26 about
# (0.24, -0.24). Each copy stands on the midpoint of its trunk foot and crown
# centre (the Meshy pine is vertical) with its crown radius trimmed so both stay
# inside the original's bbox (x +-0.491, z +-0.487); the second copy (R None)
# is the first UNIFORMLY scaled by the height ratio and turned about its own
# vertical axis. Each copy gets its OWN atlas tile (the albedo is
# the same picture; the object-space normals differ because of the turn).
PAIRS = {"obj067": [("obj067", (-0.06, 0.07), 1.975, 0.56, 0),
                    ("obj067_b", (0.25, -0.25), 1.14, None, 130)]}
EXTRA_SLOT = {"obj067_b": GRID * GRID - 1}


def fit_pair(name):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    low_path = os.environ.get("TREES_SRC_" + name) or os.path.join(SRC_DIR, name + ".glb")
    hi_path = os.environ.get("TREES_PRE_" + name) or os.path.join(SRC_DIR, name + "_pre_remeshed_glb.glb")
    ref_path = os.path.join(REF_DIR, name + ".glb")
    if not os.path.exists(ref_path):
        os.makedirs(REF_DIR, exist_ok=True)
        subprocess.run(["python3", os.path.join(ROOT, "tools", "blender", "export_reference.py"),
                        name, ref_path], check=True, stdout=subprocess.DEVNULL)
    ref = import_glb(ref_path)
    RV = G(co_of(ref))
    r_lo, r_hi = RV.min(0), RV.max(0)
    outs = {}
    prev = None
    for key, foot, H, R, yawdeg in PAIRS[name]:
        low = import_glb(low_path)
        hi = import_glb(hi_path)
        src_tris = len(low.data.polygons)
        LV = G(co_of(low))
        ymin, ymax = LV[:, 1].min(), LV[:, 1].max()
        fc = foot_centre(LV)
        crown = LV[:, 1] > ymin + 0.5 * (ymax - ymin)
        Rm = float(np.linalg.norm(LV[crown][:, [0, 2]] - fc, axis=1).max())
        if R is None:
            k = H / PAIRS[name][0][2]
            sh, sy = prev[0] * k, prev[1] * k
        else:
            sh, sy = R / Rm, H / (ymax - ymin)
        prev = (sh, sy)
        c, sn = math.cos(math.radians(yawdeg)), math.sin(math.radians(yawdeg))

        def apply(P):
            x, z = P[..., 0] - fc[0], P[..., 2] - fc[1]
            return np.stack([foot[0] + (x * c - z * sn) * sh, (P[..., 1] - ymin) * sy,
                             foot[1] + (x * sn + z * c) * sh], -1)
        for ob in (low, hi):
            set_co(ob, B(apply(G(co_of(ob)))))
        V = G(co_of(low))
        print("TREE_FIT %s[%s] yaw=%d scale(h,y)=(%.3f,%.3f) bbox %s %s ref %s %s" % (
            name, key, yawdeg, sh, sy, np.round(V.min(0), 3), np.round(V.max(0), 3),
            np.round(r_lo, 3), np.round(r_hi, 3)))
        out = finish(scene, key, low, hi, float((r_hi - r_lo).max()))
        out.update(yaw=yawdeg, iou=0.0, scale=np.array([sh, sh, sy, sh, sh]), src_tris=src_tris,
                   ref_lo=r_lo, ref_hi=r_hi)
        np.savez_compressed(os.path.join(CACHE, key + ".npz"), **out)
        outs[key] = out
        for o in (low, hi):
            o.hide_set(True)
    return outs[name]


def finish(scene, name, low, hi, ext):
    """Albedo tile + object-space normal bake (high -> low) + mesh arrays."""
    # ---- albedo tile
    mat = low.data.materials[0]
    nt = mat.node_tree
    bsdf = next(n for n in nt.nodes if n.type == "BSDF_PRINCIPLED")
    base_img = bsdf.inputs["Base Color"].links[0].from_node.image
    alb = base_img.copy()
    alb.scale(ALB_TILE, ALB_TILE)
    alb_arr = np.clip(np.round(image_px(alb)[..., :3] * 255), 0, 255).astype(np.uint8)   # bottom-first

    # ---- normal bake (object space, game frame), high -> low
    scene.render.engine = "CYCLES"
    scene.cycles.device = "CPU"
    scene.cycles.samples = 1
    bm = bpy.data.materials.new("bake")
    bm.use_nodes = True
    low.data.materials.clear()
    low.data.materials.append(bm)
    nb = bpy.data.images.new("nrm_bake", NRM_BAKE, NRM_BAKE, alpha=False, float_buffer=True)
    nb.colorspace_settings.name = "Non-Color"
    tn = bm.node_tree.nodes.new("ShaderNodeTexImage")
    tn.image = nb
    bm.node_tree.nodes.active = tn
    for o in bpy.data.objects:
        o.select_set(False)
    hi.select_set(True)
    low.select_set(True)
    bpy.context.view_layer.objects.active = low
    bpy.ops.object.bake(type="NORMAL", normal_space="OBJECT", normal_r="POS_X", normal_g="POS_Z",
                        normal_b="NEG_Y", margin=16, use_selected_to_active=True,
                        cage_extrusion=0.04 * ext, max_ray_distance=0.10 * ext,
                        target="IMAGE_TEXTURES")
    n = image_px(nb)[..., :3] * 2.0 - 1.0
    h2 = NRM_BAKE // NRM_TILE
    n = n.reshape(NRM_TILE, h2, NRM_TILE, h2, 3).mean(axis=(1, 3))
    n /= np.maximum(np.linalg.norm(n, axis=-1, keepdims=True), 1e-6)
    nrm_arr = np.clip(np.round((n * 0.5 + 0.5) * 255), 0, 255).astype(np.uint8)
    print("TREE_BAKE %s mean normal %s" % (name, np.round(n.reshape(-1, 3).mean(0), 3)))

    # ---- mesh arrays for the final pack
    me = low.data
    me.calc_loop_triangles()
    nl = len(me.loops)
    lv = np.empty(nl, dtype=np.int32)
    me.loops.foreach_get("vertex_index", lv)
    uvl = me.uv_layers.active.data
    uv = np.empty(nl * 2, dtype=np.float32)
    uvl.foreach_get("uv", uv)
    cn = np.empty(nl * 3, dtype=np.float32)
    me.corner_normals.foreach_get("vector", cn)
    cn = cn.reshape(-1, 3)
    assert all(len(p.vertices) == 3 for p in me.polygons), "low-poly must be triangles"
    return dict(verts=G(co_of(low)).astype(np.float32), faces=lv.reshape(-1, 3),
                uv=uv.reshape(-1, 2), cn=G(cn).astype(np.float32), alb=alb_arr, nrm=nrm_arr)


def load_cache(name):
    z = np.load(os.path.join(CACHE, name + ".npz"))
    return {k: z[k] for k in z.files}



def cache_from_base(base_dir, skip):
    """TREES_PATCH: rebuild the per-tree cache of every tree not in `skip` from the
    committed glb + atlases + report in base_dir (nodes -> verts/faces/uv/corner
    normals in the game frame, tiles cropped from the atlases)."""
    bpy.ops.wm.read_factory_settings(use_empty=True)
    rep = json.load(open(os.path.join(base_dir, "trees_meshy.json")))["trees"]
    by_name = {}
    before = set(bpy.data.objects)
    bpy.ops.import_scene.gltf(filepath=os.path.join(base_dir, "trees_meshy.glb"))
    for o in bpy.data.objects:
        if o not in before and o.type == "MESH":
            by_name[o.name.split(".")[0]] = o
    mat0 = next(iter(by_name.values())).data.materials[0]
    alb_img = next(n for n in mat0.node_tree.nodes if n.type == "TEX_IMAGE").image
    A_ = image_px(alb_img)[..., :3]                      # bottom-first
    nimg = bpy.data.images.load(os.path.join(base_dir, "trees_meshy_normal.png"))
    nimg.colorspace_settings.name = "Non-Color"
    N_ = image_px(nimg)[..., :3]
    ah, nh = A_.shape[0] // GRID, N_.shape[0] // GRID
    for i, name in enumerate(TREES):
        if name in skip:
            continue
        ob = by_name[name]
        me = ob.data
        V = np.empty(len(me.vertices) * 3, np.float32)
        me.vertices.foreach_get("co", V)
        V = G(V.reshape(-1, 3))
        nl = len(me.loops)
        lv = np.empty(nl, np.int32)
        me.loops.foreach_get("vertex_index", lv)
        F = lv.reshape(-1, 3)
        uv = np.empty(nl * 2, np.float32)
        me.uv_layers.active.data.foreach_get("uv", uv)
        uv = uv.reshape(-1, 3, 2)
        cn = np.empty(nl * 3, np.float32)
        me.corner_normals.foreach_get("vector", cn)
        cn = G(cn.reshape(-1, 3, 3))
        keys = [name] + [k[0] for k in PAIRS.get(name, [])[1:]]
        slots = {k: (i if k == name else EXTRA_SLOT[k]) for k in keys}
        # a face belongs to the tile its uv centroid falls in
        tile = np.floor(uv.mean(axis=1) * GRID).astype(int)
        slot_of = np.clip(tile[:, 1], 0, GRID - 1) * GRID + np.clip(tile[:, 0], 0, GRID - 1)
        for k in keys:
            sl = slots[k]
            c, r = sl % GRID, sl // GRID
            m = slot_of == sl
            used = np.unique(F[m])
            remap = np.full(len(V), -1, np.int64)
            remap[used] = np.arange(len(used))
            alb = np.clip(np.round(A_[r * ah:(r + 1) * ah, c * ah:(c + 1) * ah] * 255), 0, 255).astype(np.uint8)
            nrm = np.clip(np.round(N_[r * nh:(r + 1) * nh, c * nh:(c + 1) * nh] * 255), 0, 255).astype(np.uint8)
            rp = rep[name]
            np.savez_compressed(os.path.join(CACHE, k + ".npz"), **dict(
                verts=V[used].astype(np.float32), faces=remap[F[m]].astype(np.int64),
                uv=(uv[m].reshape(-1, 2) * GRID - np.array([c, r])).astype(np.float32),
                cn=cn[m].reshape(-1, 3).astype(np.float32), alb=alb, nrm=nrm,
                yaw=rp["yaw"], iou=rp["iou"], scale=np.array(rp["scale"]),
                src_tris=int(m.sum()), ref_lo=np.array(rp["ref_lo"]), ref_hi=np.array(rp["ref_hi"])))
    print("TREES_PATCH cache rebuilt from", base_dir)


if os.environ.get("TREES_PATCH") == "1":
    assert only, "TREES_PATCH needs TREES_ONLY"
    cache_from_base(os.environ.get("TREES_BASE_DIR") or os.path.join(ROOT, "ascension_data", "models"), only)

# ------------------------------------------------------------------ fit / load
data = {}
for name in TREES:
    cp = os.path.join(CACHE, name + ".npz")
    if refit_all or name in only or not os.path.exists(cp):
        data[name] = fit_one(name)
        for key, _f, _h, _r, _y in PAIRS.get(name, [])[1:]:
            data[key] = load_cache(key)
    else:
        data[name] = load_cache(name)
        for key, _f, _h, _r, _y in PAIRS.get(name, [])[1:]:
            data[key] = load_cache(key)
        print("TREE_CACHED", name)

# ------------------------------------------------------------------ repairs
# tools/blender/meshy_tree_fix.py, applied to the fits IN MEMORY (the cache
# keeps Meshy's fit, so a repair is never applied twice). Heights are game
# units read off each tree's radius/leafness profile:
#   obj065   the short stem between its two canopies (y 0.82..0.96, about the
#            axis at (-0.09, -0.02)) was painted leaf-green -> bark;
#   obj066-069  smooth-ball canopies -> clumped relief above the trunk top.
# env TREES_NOFIX=1 packs without them (the "before" for an A/B).
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import meshy_tree_fix as FIX
REPAIRS_V1 = {
    "obj065": {"bark": {"thick": 0.12, "y_lo": 0.80, "y_hi": 0.98,
                        "axis": (-0.09, -0.02), "axis_r": 0.12}},
    "obj066": {"relief": {"y_min": 0.95}},
    "obj067": {"relief": {"y_min": 1.25}},
    "obj067_b": {"relief": {"y_min": 0.72, "r_big": (0.045, 0.08), "r_fine": (0.012, 0.024),
                            "amp": 0.03, "fine_amp": 0.008}},
    "obj068": {"relief": {"y_min": 0.85}},
    "obj069": {"relief": {"y_min": 0.86}},
}
# The v3 sources (ascension/meshy/trees_v3, tools/blender/convert_trees_v3.py) need
# NONE of these, judged from renders of each against the unrepaired fit: obj065's
# stem comes out bark-brown already (the repair finds 6 leaf-coloured faces and
# changes nothing visible), and obj066-069's canopies are made of layered leaf
# clumps, so the relief repair only darkens them and adds a second bump layer on
# top of the real one. REPAIRS is therefore empty by default; TREES_REPAIRS=v1
# restores the table for the old trees_concept_v1 sources.
REPAIRS = REPAIRS_V1 if os.environ.get("TREES_REPAIRS") == "v1" else {}
if os.environ.get("TREES_NOFIX") != "1":
    for key, fx in REPAIRS.items():
        if "bark" in fx:
            data[key] = FIX.repaint_bark(data[key], dict(fx["bark"], name=key))
        if "relief" in fx:
            bpy.ops.wm.read_factory_settings(use_empty=True)
            data[key] = FIX.foliage_relief(data[key], dict(fx["relief"], name=key),
                                           bpy.context.scene)

# ------------------------------------------------------------------ pack
bpy.ops.wm.read_factory_settings(use_empty=True)
A = GRID * ALB_TILE
N = GRID * NRM_TILE
alb_atlas = np.zeros((A, A, 3), np.uint8)
nrm_atlas = np.zeros((N, N, 3), np.uint8)
nrm_atlas[...] = (128, 128, 255)
objs = []
mat = bpy.data.materials.new("trees_meshy")
mat.use_nodes = True
report = {}
alb_img = bpy.data.images.new("trees_meshy", A, A, alpha=False)
for i, name in enumerate(TREES):
    # a tree is one or more parts (obj067: two copies), each with its own tile
    keys = [name] + [k[0] for k in PAIRS.get(name, [])[1:]]
    verts_l, faces_l, uv_l, cn_l = [], [], [], []
    nv = 0
    for key in keys:
        d = data[key]
        slot = i if key == name else EXTRA_SLOT[key]
        c, r = slot % GRID, slot // GRID           # r counted from the bottom
        alb_atlas[r * ALB_TILE:(r + 1) * ALB_TILE, c * ALB_TILE:(c + 1) * ALB_TILE] = d["alb"]
        nrm_atlas[r * NRM_TILE:(r + 1) * NRM_TILE, c * NRM_TILE:(c + 1) * NRM_TILE] = d["nrm"]
        verts_l.append(B(d["verts"].astype(np.float64)))
        faces_l.append(d["faces"].astype(np.int64) + nv)
        nv += len(d["verts"])
        uv_l.append((np.clip(d["uv"].astype(np.float64), 0.0, 1.0) + np.array([c, r])) / GRID)
        cn_l.append(B(d["cn"].astype(np.float64)))
    verts = np.concatenate(verts_l)
    faces = np.concatenate(faces_l)
    d = data[name]
    me = bpy.data.meshes.new(name)
    me.from_pydata(verts.tolist(), [], faces.tolist())
    layer = me.uv_layers.new(name="UVMap")
    layer.data.foreach_set("uv", np.concatenate(uv_l).astype(np.float32).ravel())
    me.polygons.foreach_set("use_smooth", [True] * len(me.polygons))
    me.normals_split_custom_set([tuple(x) for x in np.concatenate(cn_l)])
    col = me.color_attributes.new("Col", "BYTE_COLOR", "POINT")
    col.data.foreach_set("color", np.ones(len(me.vertices) * 4, dtype=np.float32))
    me.materials.append(mat)
    ob = bpy.data.objects.new(name, me)
    bpy.context.scene.collection.objects.link(ob)
    objs.append(ob)
    v = verts_game = G(verts)
    report[name] = {"tris": int(len(faces)), "src_tris": int(sum(data[k]["src_tris"] for k in keys)),
                    "parts": len(keys), "yaw": int(d["yaw"]), "iou": round(float(d["iou"]), 3),
                    "scale": [round(float(x), 4) for x in d["scale"]],
                    "bbox_lo": [round(float(x), 4) for x in v.min(0)],
                    "bbox_hi": [round(float(x), 4) for x in v.max(0)],
                    "ref_lo": [round(float(x), 4) for x in d["ref_lo"]],
                    "ref_hi": [round(float(x), 4) for x in d["ref_hi"]]}

alb_img.pixels.foreach_set(np.concatenate([alb_atlas / 255.0, np.ones((A, A, 1))], axis=2)
                           .astype(np.float32).ravel())
n8 = bpy.data.images.new("trees_meshy_normal", N, N, alpha=False)
n8.colorspace_settings.name = "Non-Color"
n8.pixels.foreach_set(np.concatenate([nrm_atlas / 255.0, np.ones((N, N, 1))], axis=2)
                      .astype(np.float32).ravel())
n8.filepath_raw = OUT_NRM
n8.file_format = "PNG"
n8.save()

eb = next(n for n in mat.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
eb.inputs["Roughness"].default_value = 1.0
eb.inputs["Metallic"].default_value = 0.0
ti = mat.node_tree.nodes.new("ShaderNodeTexImage")
ti.image = alb_img
mat.node_tree.links.new(ti.outputs["Color"], eb.inputs["Base Color"])
for o in bpy.data.objects:
    o.select_set(True)
bpy.context.view_layer.objects.active = objs[0]
bpy.ops.export_scene.gltf(filepath=OUT_GLB, use_selection=True, export_format="GLB",
                          export_yup=True, export_apply=False, export_texcoords=True,
                          export_normals=True, export_tangents=False,
                          export_materials="EXPORT",
                          export_image_format="JPEG", export_jpeg_quality=86,
                          export_vertex_color="NAME", export_vertex_color_name="Col",
                          export_all_vertex_colors=False)
json.dump({"material": "trees_meshy", "grid": GRID, "trees": report}, open(OUT_JSON, "w"), indent=1)
tot = sum(r["tris"] for r in report.values())
print("TREES_MESHY tris=%d glb=%d normal_png=%d" % (tot, os.path.getsize(OUT_GLB),
                                                    os.path.getsize(OUT_NRM)))
for k, r in report.items():
    print("  %s tris=%d yaw=%d iou=%.2f" % (k, r["tris"], r["yaw"], r["iou"]))
