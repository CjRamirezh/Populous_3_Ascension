# ASCENSION MONUMENTS (OURS) - improved replacements for the NODDING STONE HEAD
# (obj082, morph keyframes obj083/obj084) and the VAULT OF KNOWLEDGE (obj190,
# morph keyframes obj191/obj192/obj193), built in code from the originals' own
# faces. Our own assets are exempt from CLAUDE.md rule 3 for now; rerunning
# this OVERWRITES the .blend and the glb. Blender 5.0.1:
#
#   /Applications/Blender.app/Contents/MacOS/Blender --background \
#       --python tools/blender/make_monuments_ascension.py
#
#   env MONUMENTS_PREVIEW=<dir>   also render original | Ascension at four
#                                 bearings, and every keyframe pose
#
# RETIRED HEAD: the game no longer draws this script's sculpted obj082 (the
# stone head is the fitted Meshy sentinel, tools/blender/fit_meshy_head.py);
# only its obj190 Vault is read from monuments.glb. The head stays in the file
# (and in this script, with sculpt_head.py / paint_head.py, which exist only
# for it) so the glb remains exactly what this script writes; its normal map
# monument_head_normal.png is no longer committed.
#
# Writes
#   ascension_data/models/monuments.glb  nodes "obj082" and "obj190", each
#        with its morph keyframes as SHAPE KEYS named after the original frames
#        (obj083/obj084; obj191/obj192/obj193), so StoneHeadAnimator and
#        VaultAnimator drive them unchanged; materials "monument_stone" and
#        "monument_lit" (the Vault's PolyDrawMode 0x03 fullbright faces), one
#        1024x1024 JPEG atlas, baked AO in COLOR_0
#   ascension/blend/monuments.blend          the scene, originals as reference
#   ascension/blend/monuments_atlas.png      the painted atlas
#
# THE METHOD - every original face is kept where it is and CARVED:
#   * the base model is rebuilt as one mesh with ONE vertex per original vertex
#     index (never merged by position: in some poses the Vault's door slab
#     coincides with the archway's corners), each face oriented outward by a
#     ray-parity test (the decoded winding is not consistent);
#   * it is refined until no edge is longer than TARGET, so every face becomes
#     a fine grid whose vertices carry, as interpolated vertex attributes, their
#     position in EVERY keyframe - edge splits interpolate linearly, so a new
#     point's keyframe position is exactly the barycentric blend of its
#     original corners', the same motion the engine applies to the face;
#   * each interior point is then displaced INTO the stone by the carving
#     height of its tile (tools/blender/paint_monuments_atlas.py: the grooves
#     the 8-bit art draws), plus a faint weathering pit field, fading to zero
#     at the original edges so faces stay watertight and the silhouette stays
#     the original's; moss stands a hair proud. The displacement rides the
#     face's own normal in each keyframe, so carvings move with the head;
#   * the FIRE PANELS (PolyDrawMode 0x20, ANIBL block 92) are NOT rebuilt:
#     the game appends the original's own panel surface, with its morph and
#     its fire material, at load (render/AscensionModels.gd). Their niches are
#     kept as faces here, so the panels sit where they always did;
#   * two-sided where parity cannot decide (open shells): a flat back copy.
# THE FRAME is ModelLoader's (export_reference.py --morph): mirrored in x,
# centred on the base's bbox, base y = 0, one unit = one cell.
import bpy, bmesh, math, os, subprocess, json
import numpy as np
from mathutils import Vector
from mathutils.bvhtree import BVHTree

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
OUT_GLB = os.path.join(ROOT, "ascension_data", "models", "monuments.glb")
OUT_BLEND = os.path.join(ROOT, "ascension", "blend", "monuments.blend")
BLEND_DIR = os.path.join(ROOT, "ascension", "blend")
REF_DIR = os.path.join(ROOT, "ascension", "reference")
PREVIEW = os.environ.get("MONUMENTS_PREVIEW", "")
TMP = bpy.app.tempdir or "/tmp"

MODELS = {"obj082": ["obj083", "obj084"], "obj190": ["obj191", "obj192", "obj193"]}
TARGET = 0.05          # longest edge after refinement, cells
DEPTH = 0.035          # groove depth, cells (~9 engine units)
DISSOLVE_DEG = 2.5      # coplanar refined triangles merge back below this
MOSS = 0.010           # moss standing proud
FADE = 0.045           # displacement fades to 0 this close to an original edge
SEED = 82


def B(p):
    return Vector((p[0], -p[2], p[1]))


def G(v):
    return Vector((v[0], v[2], -v[1]))


# ------------------------------------------------------------------ inputs
docs = {}
for base, frames in MODELS.items():
    j = os.path.join(TMP, "mon_%s.json" % base)
    subprocess.run(["python3", os.path.join(ROOT, "tools", "blender", "export_reference.py"),
                    "--morph", j, base] + frames, check=True)
    docs[base] = json.load(open(j))
subprocess.run(["python3", os.path.join(ROOT, "tools", "blender", "paint_monuments_atlas.py")]
               + [os.path.join(TMP, "mon_%s.json" % b) for b in MODELS] + [BLEND_DIR], check=True)
ATLAS_PNG = os.path.join(BLEND_DIR, "monuments_atlas.png")
HEIGHT = np.load(os.path.join(BLEND_DIR, "monuments_height.npy"))
os.remove(os.path.join(BLEND_DIR, "monuments_height.npy"))   # regenerated every run
REG = json.load(open(os.path.join(BLEND_DIR, "monuments_regions.json")))
os.remove(os.path.join(BLEND_DIR, "monuments_regions.json"))
CELL, TEX = REG["cell"], REG["tex"]
MARGIN = (REG["pad"] + 0.5) / TEX   # UVs stay inside the painted tile


def ruv(tile, u, v):
    """tile-local (u, v), v down -> atlas UV (Blender, origin bottom-left)."""
    c, r = REG["regions"]["tile_%d_%d" % tuple(tile)]
    u = min(max(u, 0.0), 1.0)
    v = min(max(v, 0.0), 1.0)
    x = c * CELL / TEX + MARGIN + (CELL / TEX - 2 * MARGIN) * u
    y = r * CELL / TEX + MARGIN + (CELL / TEX - 2 * MARGIN) * v
    return (x, 1.0 - y)


def height_at(uv):
    x = min(max(int(uv[0] * TEX), 0), TEX - 1)
    y = min(max(int((1.0 - uv[1]) * TEX), 0), TEX - 1)
    # bilinear
    fx, fy = uv[0] * TEX - 0.5, (1.0 - uv[1]) * TEX - 0.5
    x0, y0 = int(math.floor(fx)), int(math.floor(fy))
    tx, ty = fx - x0, fy - y0
    x0 = min(max(x0, 0), TEX - 2); y0 = min(max(y0, 0), TEX - 2)
    h = HEIGHT
    return ((h[y0, x0] * (1 - tx) + h[y0, x0 + 1] * tx) * (1 - ty)
            + (h[y0 + 1, x0] * (1 - tx) + h[y0 + 1, x0 + 1] * tx) * ty)


def newell(pts):
    n = Vector((0, 0, 0))
    for i, a in enumerate(pts):
        b = pts[(i + 1) % len(pts)]
        n.x += (a.y - b.y) * (a.z + b.z)
        n.y += (a.z - b.z) * (a.x + b.x)
        n.z += (a.x - b.x) * (a.y + b.y)
    return n


# ------------------------------------------------------------------ outwardness
def tri_soup(doc, key=None):
    P = doc["verts"] if key is None else doc["frames"][key]
    tris = []
    for f in doc["faces"]:
        if f["mat"].startswith("pop_anim_"):
            continue
        vs = [Vector(P[i]) for i in f["vi"]]
        for i in range(1, len(vs) - 1):
            tris.append((vs[0], vs[i], vs[i + 1]))
    return tris


def ray_hits(o, d, tris):
    n = 0
    for a, b, c in tris:
        e1, e2 = b - a, c - a
        p = d.cross(e2)
        det = e1.dot(p)
        if abs(det) < 1e-12:
            continue
        inv = 1.0 / det
        s = o - a
        u = s.dot(p) * inv
        if u < 0 or u > 1:
            continue
        q = s.cross(e1)
        v = d.dot(q) * inv
        if v < 0 or u + v > 1:
            continue
        if e2.dot(q) * inv > 1e-6:
            n += 1
    return n


def outward(doc, f, tris):
    """+1 if the face's own winding normal points out, -1 if in, 0 if unknown.
    Rays leave a point just off the face; 'out' is the side from which the
    rays escape (an even number of crossings) - majority over a few jittered
    directions, since a ray can graze an edge."""
    P = [Vector(doc["verts"][i]) for i in f["vi"]]
    n = newell(P)
    if n.length < 1e-9:
        return 0, n
    n = n.normalized()
    c = sum(P, Vector()) / len(P)
    votes = 0
    jit = [Vector((0, 0, 0)), Vector((0.13, 0.07, -0.05)), Vector((-0.06, 0.11, 0.09)),
           Vector((0.04, -0.12, 0.1)), Vector((-0.1, -0.05, -0.12))]
    for j in jit:
        for sgn in (1, -1):
            d = (n * sgn + j).normalized()
            o = c + n * sgn * 1e-4
            esc = ray_hits(o, d, tris) % 2 == 0
            votes += (1 if esc else -1) * sgn
    if votes >= 4:
        return 1, n
    if votes <= -4:
        return -1, n
    # undecided (an open shell, or boxes that interpenetrate): +-2, signed by
    # the weak vote, else by "away from the model's centre line"
    if votes == 0:
        allp = [Vector(p) for p in doc["verts"]]
        mid = sum(allp, Vector()) / len(allp)
        votes = 1 if n.dot(c - Vector((mid.x, c.y, mid.z))) >= 0 else -1
    return (2 if votes > 0 else -2), n


# ------------------------------------------------------------------ build
def build(base):
    doc = docs[base]
    frames = MODELS[base]
    tris = tri_soup(doc)
    bm = bmesh.new()
    uvl = bm.loops.layers.uv.new("UVMap")
    fid = bm.faces.layers.int.new("fid")
    mlay = [bm.verts.layers.float_vector.new("m%d" % k) for k in range(len(frames))]
    # One vertex per original index - EXCEPT that indices which coincide in
    # EVERY pose are welded: the decoded models repeat corners per face group,
    # and an unshared edge refined from both sides leaves T-junctions that the
    # per-vertex curvature drop opens into hairline cracks. Coinciding in all
    # poses is the safe test (the door slab meets the archway in one pose only).
    verts = []
    seen = {}
    for i, p in enumerate(doc["verts"]):
        key = tuple(round(c, 5) for q in [p] + [doc["frames"][fr][i] for fr in frames] for c in q)
        if key in seen:
            verts.append(seen[key])
            continue
        v = bm.verts.new(Vector(p))      # GAME frame here; converted at the end
        for k, fr in enumerate(frames):
            v[mlay[k]] = Vector(doc["frames"][fr][i])
        verts.append(v)
        seen[key] = v
    bm.verts.ensure_lookup_table()
    info = []          # per face: tile, outward normal sign, two-sided, lit
    signs = {}
    twosided = 0
    tjunctions = 0
    for fi, f in enumerate(doc["faces"]):
        info.append(None)
        if f["mat"].startswith("pop_anim_") or f["tile"] is None:
            continue
        sgn, n = outward(doc, f, tris)
        signs[fi] = sgn
        if n.length < 1e-9:
            continue
        order = list(range(len(f["vi"])))
        if sgn < 0:
            order = order[::-1]
        vs = [verts[f["vi"][k]] for k in order]
        if len(set(vs)) < 3:
            continue
        if len(set(vs)) < len(vs):     # a welded corner repeated: drop the repeat
            keep = [k for j, k in enumerate(order) if verts[f["vi"][k]] not in
                    [verts[f["vi"][kk]] for kk in order[:j]]]
            order = keep
            vs = [verts[f["vi"][k]] for k in order]
        uvs = [f["uv"][k] for k in order]
        try:
            face = bm.faces.new(vs)
        except ValueError:
            continue           # the same corners twice: an exact duplicate face
        face[fid] = fi
        face.material_index = 1 if f["mat"] == "pop_fullbright" else 0
        for lp, uv in zip(face.loops, uvs):
            lp[uvl].uv = ruv(f["tile"], uv[0], uv[1])
        info[fi] = {"tile": tuple(f["tile"]), "two": abs(sgn) == 2}
        twosided += abs(sgn) == 2
    # T-JUNCTIONS: the decoded models also put corners in the MIDDLE of a
    # neighbour's edge. Split that edge at the corner and weld (only where the
    # corner is on the edge in every pose), or refinement leaves the two sides
    # with different vertices along one line and the curvature drop opens it.
    def on_edge(v, e):
        pts = [(Vector(v.co), Vector(e.verts[0].co), Vector(e.verts[1].co))]
        pts += [(Vector(v[L]), Vector(e.verts[0][L]), Vector(e.verts[1][L])) for L in mlay]
        t0 = None
        for p, a, b in pts:
            ab = b - a
            if ab.length < 1e-6:
                return None
            t = (p - a).dot(ab) / ab.length_squared
            if t <= 0.002 or t >= 0.998 or (a + ab * t - p).length > 4e-3:
                return None
            t0 = t if t0 is None else t0
        return t0
    for _ in range(64):
        hit = None
        for e in bm.edges:
            for v in bm.verts:
                if v in e.verts or not v.link_edges:
                    continue
                t = on_edge(v, e)
                if t is not None:
                    hit = (e, v, t)
                    break
            if hit:
                break
        if hit is None:
            break
        e, v, t = hit
        a0 = e.verts[0]
        ne, nv = bmesh.utils.edge_split(e, a0, t)
        bmesh.ops.weld_verts(bm, targetmap={nv: v})
        tjunctions += 1
    # refine: split every edge longer than TARGET until none is
    bmesh.ops.triangulate(bm, faces=bm.faces[:])
    for _ in range(8):
        long = [e for e in bm.edges if e.calc_length() > TARGET]
        if not long:
            break
        bmesh.ops.subdivide_edges(bm, edges=long, cuts=1, use_grid_fill=True)
        bmesh.ops.triangulate(bm, faces=bm.faces[:])
    # per original face: outward unit normal in base and every keyframe, and its
    # boundary segments (base frame) for the edge fade
    fn = {}
    for fi, f in enumerate(doc["faces"]):
        if info[fi] is None:
            continue
        P = [Vector(doc["verts"][i]) for i in f["vi"]]
        s = -1 if signs[fi] < 0 else 1
        nb = newell(P).normalized() * s
        nk = []
        for fr in frames:
            Q = [Vector(doc["frames"][fr][i]) for i in f["vi"]]
            q = newell(Q)
            nk.append(q.normalized() * s if q.length > 1e-9 else nb)
        segs = [(P[i], P[(i + 1) % len(P)]) for i in range(len(P))]
        fn[fi] = (nb, nk, segs)

    def seg_dist(p, a, b):
        ab = b - a
        t = 0.0 if ab.length_squared < 1e-12 else max(0.0, min(1.0, (p - a).dot(ab) / ab.length_squared))
        return (a + ab * t - p).length

    disp = {}
    for v in bm.verts:
        fids = {f[fid] for f in v.link_faces}
        if len(fids) != 1:
            continue           # on an original edge: stays put (watertight)
        fi = fids.pop()
        if fi not in fn:
            continue
        nb, nk, segs = fn[fi]
        d = min(seg_dist(v.co, a, b) for a, b in segs)
        fade = min(1.0, d / FADE)
        fade = fade * fade * (3 - 2 * fade)
        if fade <= 0:
            continue
        lp = v.link_loops[0]
        h = float(height_at(lp[uvl].uv))
        off = -DEPTH * max(h, 0.0) + MOSS * max(-h, 0.0) / 0.6
        off *= fade
        disp[v] = (off, h)
        v.co = v.co + nb * off
        for k in range(len(frames)):
            v[mlay[k]] = Vector(v[mlay[k]]) + nk[k] * off
    # flat stone is flat: merge the refined triangles wherever nothing was
    # carved (vertices that survive keep their keyframe attributes untouched)
    bmesh.ops.dissolve_limit(bm, angle_limit=math.radians(DISSOLVE_DEG),
                             verts=bm.verts[:], edges=bm.edges[:],
                             delimit={"UV", "MATERIAL"})
    bmesh.ops.triangulate(bm, faces=bm.faces[:])
    # two-sided faces (open shells, where the parity test cannot decide): the
    # ORIGINAL polygon, reversed and exactly coplanar (culling picks the side;
    # an inset copy opened a crack along every edge) - flat, a few triangles
    for fi, f in enumerate(doc["faces"]):
        if info[fi] is None or not info[fi]["two"]:
            continue
        nb, nk, _ = fn[fi]
        order = list(range(len(f["vi"])))[::-1]
        if signs[fi] < 0:
            order = order[::-1]
        nvs = []
        for k in order:
            i = f["vi"][k]
            v = bm.verts.new(Vector(doc["verts"][i]))
            for kk, fr in enumerate(frames):
                v[mlay[kk]] = Vector(doc["frames"][fr][i])
            nvs.append(v)
        try:
            face = bm.faces.new(nvs)
        except ValueError:
            continue
        face[fid] = fi
        face.material_index = 1 if f["mat"] == "pop_fullbright" else 0
        for lp, k in zip(face.loops, order):
            lp[uvl].uv = ruv(f["tile"], f["uv"][k][0], f["uv"][k][1])
    bmesh.ops.triangulate(bm, faces=bm.faces[:])
    # ---- AO, per loop: hemisphere rays against the finished mesh + the
    # carving's own cavity + a contact shadow at the ground
    bm.normal_update()
    bvh = BVHTree.FromBMesh(bm)
    col = bm.loops.layers.float_color.new("Col")
    rng = np.random.default_rng(SEED)
    dirs = rng.standard_normal((20, 3))
    dirs = [Vector(d).normalized() for d in dirs]
    vao = {}
    for v in bm.verts:
        n = v.normal
        if n.length < 1e-6:
            vao[v] = 1.0
            continue
        hit = 0
        tot = 0
        for d in dirs:
            if d.dot(n) < 0:
                d = -d
            tot += 1
            loc, _, _, dist = bvh.ray_cast(v.co + n * 0.003, d, 0.5)
            if loc is not None:
                hit += 1.0 - dist / 0.5
        ao = 1.0 - 0.75 * hit / max(tot, 1)
        off, h = disp.get(v, (0.0, 0.0))
        ao *= 1.0 - 0.35 * max(h, 0.0)
        ao *= min(1.0, 0.7 + 0.3 * max(0.0, v.co.y) / 0.2)
        vao[v] = max(0.45, min(1.0, ao))
    for f in bm.faces:
        lit = f.material_index == 1
        for lp in f.loops:
            a = 1.0 if lit else vao[lp.vert]
            lp[col] = (a, a, a, 1.0)
    # ---- to a Blender object, in Blender axes, with shape keys
    morph = [[Vector(v[mlay[k]]) for v in bm.verts] for k in range(len(frames))]
    for v in bm.verts:
        v.co = B(v.co)
    for L in mlay:
        bm.verts.layers.float_vector.remove(L)
    # SHADING: smooth within each original face (the carving), hard along
    # every original edge. Splitting by angle instead left creases under ~40
    # degrees smoothed, and the one-triangle strip along each took a normal
    # half-way to the neighbour's: a bright dashed hairline down every crease.
    for f in bm.faces:
        f.smooth = True
    for e in bm.edges:
        e.smooth = len({f[fid] for f in e.link_faces}) <= 1
    bm.faces.layers.int.remove(fid)
    me = bpy.data.meshes.new(base)
    bm.to_mesh(me)
    bm.free()
    me.color_attributes.active_color_name = "Col"
    me.color_attributes.render_color_index = me.color_attributes.active_color_index
    ob = bpy.data.objects.new(base, me)
    ob.shape_key_add(name="Basis")
    for k, fr in enumerate(frames):
        sk = ob.shape_key_add(name=fr)
        sk.data.foreach_set("co", [c for p in morph[k] for c in B(p)])
        sk.value = 0.0
    ob.active_shape_key_index = 0
    print("TJUNCTIONS %s %d" % (base, tjunctions))
    return ob, twosided


# ------------------------------------------------------------------ the sculpted head
# obj082 is NOT carved in place like the Vault: it is a new sculpt
# (tools/blender/sculpt_head.py: signed distance fields placed on the
# original's own blocks), decimated to a modest low mesh, with the high-poly
# detail baked into an OBJECT-SPACE normal map and the stone painted from maps
# baked off the sculpt (tools/blender/paint_head.py). The nod: the original's
# keyframes move every head vertex by one affine map of (y, z) each (rotation
# about x plus a ~3% scale; fitted residual <= 0.003 cell over all 44 moving
# corners), so the sculpt's head gets exactly those maps and its pillar none.
HEAD_TRIS = 8500       # low mesh budget, the moving head
PILLAR_TRIS = 1500     # ... and the still pillar
HEAD_TEX = 1024        # albedo and normal map size
HEAD_NORMAL_PNG = os.path.join(ROOT, "ascension_data", "models", "monument_head_normal.png")


def nod_maps(doc, frames):
    """per keyframe: the 3x3 affine map (y, z, 1) -> (y', z') of the head."""
    V = np.array(doc["verts"])
    head = V[:, 1] > 0.75
    A = np.c_[V[head][:, 1:], np.ones(head.sum())]
    out = []
    for fr in frames:
        Q = np.array(doc["frames"][fr])[head][:, 1:]
        M, _, _, _ = np.linalg.lstsq(A, Q, rcond=None)
        print("NOD %s residual %.4f" % (fr, np.abs(A @ M - Q).max()))
        out.append(M)
    return out


def _mesh(name, v, f):
    vb = np.stack([v[:, 0], -v[:, 2], v[:, 1]], axis=1).astype(np.float64)
    me = bpy.data.meshes.new(name)
    me.vertices.add(len(vb))
    me.vertices.foreach_set("co", vb.ravel())
    me.loops.add(f.size)
    me.loops.foreach_set("vertex_index", f.astype(np.int32).ravel())
    me.polygons.add(len(f))
    me.polygons.foreach_set("loop_start", np.arange(0, f.size, 3, dtype=np.int32))
    me.update()
    me.validate()
    ob = bpy.data.objects.new(name, me)
    bpy.context.scene.collection.objects.link(ob)
    return ob


def _decimated(ob, tris):
    mod = ob.modifiers.new("dec", "DECIMATE")
    mod.ratio = min(1.0, tris / len(ob.data.polygons))
    mod.use_collapse_triangulate = True
    ev = ob.evaluated_get(bpy.context.evaluated_depsgraph_get())
    me = bpy.data.meshes.new_from_object(ev)
    bm = bmesh.new()
    bm.from_mesh(me)
    bmesh.ops.triangulate(bm, faces=bm.faces[:])
    v = np.array([G(p.co) for p in bm.verts])
    f = np.array([[p.index for p in fc.verts] for fc in bm.faces])
    bm.free()
    bpy.data.meshes.remove(me)
    return v, f


def _bake_image(name, float_buf, colour):
    im = bpy.data.images.new(name, HEAD_TEX, HEAD_TEX, alpha=True, float_buffer=float_buf)
    im.colorspace_settings.name = colour
    im.pixels.foreach_set(np.zeros(HEAD_TEX * HEAD_TEX * 4, np.float32))
    return im


def _pixels(im):
    a = np.empty(HEAD_TEX * HEAD_TEX * 4, np.float32)
    im.pixels.foreach_get(a)
    return a.reshape(HEAD_TEX, HEAD_TEX, 4)


def build_head():
    doc = docs["obj082"]
    frames = MODELS["obj082"]
    import tempfile
    wd = tempfile.mkdtemp(prefix="head_sculpt_")    # bpy's tempdir goes with read_factory_settings
    src = os.path.join(wd, "mon_obj082.json")
    json.dump(doc, open(src, "w"))
    npz = os.path.join(wd, "head_sculpt.npz")
    subprocess.run(["python3", os.path.join(ROOT, "tools", "blender", "sculpt_head.py"), src, npz],
                   check=True)
    S = np.load(npz)
    # the LOW mesh: head first (it nods), then the pillar
    lo = {}
    for part, tris in (("head", HEAD_TRIS), ("pillar", PILLAR_TRIS)):
        tmp = _mesh("tmp_" + part, S[part + "_lo_v"], S[part + "_lo_f"])
        lo[part] = _decimated(tmp, tris)
        bpy.data.objects.remove(tmp)
    nh = len(lo["head"][0])
    v = np.concatenate([lo["head"][0], lo["pillar"][0]])
    f = np.concatenate([lo["head"][1], lo["pillar"][1] + nh])
    low = _mesh("obj082", v, f)
    low.data.shade_smooth()
    # the HIGH mesh, only to bake from
    hv = np.concatenate([S["head_hi_v"], S["pillar_hi_v"]])
    hf = np.concatenate([S["head_hi_f"], S["pillar_hi_f"] + len(S["head_hi_v"])])
    high = _mesh("obj082_high", hv, hf)
    high.data.shade_smooth()
    # UVs
    vl = bpy.context.view_layer
    for o in bpy.context.scene.objects:
        o.select_set(False)
    vl.objects.active = low
    low.select_set(True)
    bpy.ops.object.mode_set(mode="EDIT")
    bpy.ops.mesh.select_all(action="SELECT")
    bpy.ops.uv.smart_project(angle_limit=math.radians(80), island_margin=0.006,
                             area_weight=0.0, correct_aspect=True, scale_to_bounds=False)
    bpy.ops.object.mode_set(mode="OBJECT")
    # ---- bakes, high -> low
    scene = bpy.context.scene
    scene.render.engine = "CYCLES"
    scene.cycles.device = "CPU"
    scene.cycles.use_denoising = False
    if scene.world is None:
        scene.world = bpy.data.worlds.new("bake")
    scene.world.light_settings.distance = 0.25
    bake_mat = bpy.data.materials.new("head_bake")
    bake_mat.use_nodes = True
    tnode = bake_mat.node_tree.nodes.new("ShaderNodeTexImage")
    bake_mat.node_tree.nodes.active = tnode
    low.data.materials.append(bake_mat)
    # the high mesh emits whatever the pass needs
    hm = bpy.data.materials.new("head_high")
    hm.use_nodes = True
    nt = hm.node_tree
    for n in list(nt.nodes):
        if n.type != "OUTPUT_MATERIAL":
            nt.nodes.remove(n)
    out_n = next(n for n in nt.nodes if n.type == "OUTPUT_MATERIAL")
    emis = nt.nodes.new("ShaderNodeEmission")
    geo = nt.nodes.new("ShaderNodeNewGeometry")
    nt.links.new(emis.outputs["Emission"], out_n.inputs["Surface"])
    high.data.materials.append(hm)
    # position -> game frame, scaled into 0..1: (x, z_b, -y_b) * 0.25 + 0.5
    sep = nt.nodes.new("ShaderNodeSeparateXYZ")
    comb = nt.nodes.new("ShaderNodeCombineXYZ")
    neg = nt.nodes.new("ShaderNodeMath")
    neg.operation = "MULTIPLY"
    neg.inputs[1].default_value = -1.0
    sc = nt.nodes.new("ShaderNodeVectorMath")
    sc.operation = "MULTIPLY_ADD"
    sc.inputs[1].default_value = (0.25, 0.25, 0.25)
    sc.inputs[2].default_value = (0.5, 0.5, 0.5)
    nt.links.new(geo.outputs["Position"], sep.inputs[0])
    nt.links.new(sep.outputs["X"], comb.inputs["X"])
    nt.links.new(sep.outputs["Z"], comb.inputs["Y"])
    nt.links.new(sep.outputs["Y"], neg.inputs[0])
    nt.links.new(neg.outputs[0], comb.inputs["Z"])
    nt.links.new(comb.outputs[0], sc.inputs[0])

    def bake(kind, im, from_high=True, **kw):
        tnode.image = im
        for o in bpy.context.scene.objects:
            o.select_set(False)
        high.select_set(from_high)
        low.select_set(True)
        vl.objects.active = low
        bpy.ops.object.bake(type=kind, use_selected_to_active=from_high, cage_extrusion=0.02,
                            max_ray_distance=0.06, margin=8, target="IMAGE_TEXTURES", **kw)

    scene.cycles.samples = 1
    im_pos = _bake_image("head_pos", True, "Non-Color")
    nt.links.new(sc.outputs[0], emis.inputs["Color"])
    bake("EMIT", im_pos)
    im_curv = _bake_image("head_curv", True, "Non-Color")
    nt.links.new(geo.outputs["Pointiness"], emis.inputs["Color"])
    bake("EMIT", im_curv)
    # object-space normals, written straight into the GAME frame
    # (Blender (x, y, z) = game (x, -z, y), so game = (X, Z, -Y))
    im_nrm = _bake_image("head_normal", True, "Non-Color")
    bake("NORMAL", im_nrm, normal_space="OBJECT", normal_r="POS_X", normal_g="POS_Z",
         normal_b="NEG_Y")
    # ... and the LOW mesh's own, to catch rays that found the wrong surface
    im_nlo = _bake_image("head_normal_low", True, "Non-Color")
    bake("NORMAL", im_nlo, from_high=False, normal_space="OBJECT", normal_r="POS_X",
         normal_g="POS_Z", normal_b="NEG_Y")
    # ... and its own surface points (the emission material, on the low mesh)
    im_plo = _bake_image("head_pos_low", True, "Non-Color")
    nt.links.new(sc.outputs[0], emis.inputs["Color"])
    t2 = nt.nodes.new("ShaderNodeTexImage")
    t2.image = im_plo
    nt.nodes.active = t2
    low.data.materials[0] = hm
    for o in bpy.context.scene.objects:
        o.select_set(False)
    low.select_set(True)
    vl.objects.active = low
    bpy.ops.object.bake(type="EMIT", use_selected_to_active=False, margin=8, target="IMAGE_TEXTURES")
    low.data.materials[0] = bake_mat
    scene.cycles.samples = 96
    im_ao = _bake_image("head_ao", True, "Non-Color")
    bake("AO", im_ao)
    # ---- paint
    import sys as _sys
    _sys.path.insert(0, os.path.join(ROOT, "tools", "blender"))
    import paint_head
    pos = (_pixels(im_pos)[..., :3] - 0.5) / 0.25
    nrm = _pixels(im_nrm)[..., :3] * 2.0 - 1.0
    ao = _pixels(im_ao)[..., 0]
    curv = _pixels(im_curv)[..., 0]
    # covered texels: where the position bake wrote anything (its zero would
    # decode to (-2, -2, -2)); the AO image's alpha is not a coverage mask
    valid = np.abs(_pixels(im_pos)[..., :3]).sum(axis=-1) > 1e-4
    # A cage ray at a concave corner (the nose against the cheek) can start
    # INSIDE a neighbouring bulge and hit its far side: a sculpt normal facing
    # away from the low surface. Those texels, and any the rays missed, are
    # refilled from their good neighbours (inside the islands only).
    nlo = _pixels(im_nlo)[..., :3] * 2.0 - 1.0
    island = np.abs(_pixels(im_nlo)[..., :3]).sum(axis=-1) > 1e-4
    plo = (_pixels(im_plo)[..., :3] - 0.5) / 0.25
    good = (valid & ((nrm * nlo).sum(axis=-1) > 0.0)
            & (np.linalg.norm(pos - plo, axis=-1) < 0.03))
    print("HEAD_BAKE covered %.3f, refilled %d texels" % (island.mean(), int((island & ~good).sum())))
    maps = [pos, nrm, curv[..., None], ao[..., None]]
    for _ in range(64):
        todo = island & ~good
        if not todo.any():
            break
        acc = [np.zeros_like(m) for m in maps]
        cnt = np.zeros(good.shape)
        for dy, dx in ((1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (-1, -1), (1, -1), (-1, 1)):
            g = np.roll(good, (dy, dx), axis=(0, 1))
            cnt += g
            for a, m in zip(acc, maps):
                a += np.roll(m, (dy, dx), axis=(0, 1)) * g[..., None]
        fill = todo & (cnt > 0)
        for a, m in zip(acc, maps):
            m[fill] = a[fill] / cnt[fill][:, None]
        good = good | fill
    curv = maps[2][..., 0]
    ao = maps[3][..., 0]
    nrm = nrm / np.maximum(np.linalg.norm(nrm, axis=-1, keepdims=True), 1e-6)
    valid = good
    if os.environ.get("HEAD_BAKE_DEBUG"):
        np.savez_compressed(os.environ["HEAD_BAKE_DEBUG"], pos=pos, nrm=nrm, ao=ao, curv=curv,
                            valid=valid)
    V = np.array(doc["verts"])
    tn = np.cross(V[5] - V[4], V[6] - V[4])
    tn = tn / np.linalg.norm(tn) * (1 if tn[1] > 0 else -1)
    rgb = paint_head.paint(pos, nrm, ao, curv, valid,
                           {"face": S["tile_face"], "crown": S["tile_crown"], "moss": S["tile_moss"]},
                           (V[[4, 5, 6, 7]].mean(axis=0), tn))
    rgb = paint_head.push_pull(rgb, valid)
    nrm = paint_head.push_pull(nrm, valid)
    nrm = nrm / np.maximum(np.linalg.norm(nrm, axis=-1, keepdims=True), 1e-6)
    albedo = bpy.data.images.new("monument_head", HEAD_TEX, HEAD_TEX, alpha=False)
    albedo.pixels.foreach_set(np.concatenate([rgb, np.ones(rgb.shape[:2] + (1,))], axis=2)
                              .astype(np.float32).ravel())
    albedo.filepath_raw = os.path.join(BLEND_DIR, "monument_head_albedo.png")
    albedo.file_format = "PNG"
    albedo.save()
    # the normal map ships beside the glb (render/AscensionModels.gd reads
    # <material>_normal.png): 8-bit, game-frame object space
    n8 = bpy.data.images.new("monument_head_normal", HEAD_TEX, HEAD_TEX, alpha=False)
    nn = np.concatenate([nrm * 0.5 + 0.5, np.ones(nrm.shape[:2] + (1,))], axis=2).astype(np.float32)
    n8.colorspace_settings.name = "Non-Color"
    n8.pixels.foreach_set(nn.ravel())
    n8.filepath_raw = HEAD_NORMAL_PNG
    n8.file_format = "PNG"
    n8.save()
    for im in (im_pos, im_curv, im_ao, im_nrm, im_nlo, im_plo):
        bpy.data.images.remove(im)
    bpy.data.objects.remove(high)
    low.data.materials.clear()
    bpy.data.materials.remove(bake_mat)
    bpy.data.materials.remove(hm)
    # ---- the head material: albedo, and (for Blender previews only) the
    # object-space normal map turned back into Blender's axes
    m = bpy.data.materials.new("monument_head")
    m.use_nodes = True
    nt = m.node_tree
    bsdf = next(n for n in nt.nodes if n.type == "BSDF_PRINCIPLED")
    bsdf.inputs["Roughness"].default_value = 0.95
    t = nt.nodes.new("ShaderNodeTexImage")
    t.image = albedo
    nt.links.new(t.outputs["Color"], bsdf.inputs["Base Color"])
    tn_ = nt.nodes.new("ShaderNodeTexImage")
    tn_.image = n8
    sp = nt.nodes.new("ShaderNodeSeparateColor")
    cb = nt.nodes.new("ShaderNodeCombineColor")
    inv = nt.nodes.new("ShaderNodeMath")
    inv.operation = "SUBTRACT"
    inv.inputs[0].default_value = 1.0
    nt.links.new(tn_.outputs["Color"], sp.inputs[0])
    nt.links.new(sp.outputs[0], cb.inputs[0])            # x
    nt.links.new(sp.outputs[2], inv.inputs[1])           # -z (as 1 - c)
    nt.links.new(inv.outputs[0], cb.inputs[1])
    nt.links.new(sp.outputs[1], cb.inputs[2])            # y
    nm = nt.nodes.new("ShaderNodeNormalMap")
    nm.space = "OBJECT"
    nt.links.new(cb.outputs[0], nm.inputs["Color"])
    # linked to the BSDF only for the previews, AFTER the export: the glTF
    # exporter would otherwise ship it as a TANGENT-space normalTexture
    nm.name = "head_preview_normal"
    m.use_backface_culling = True
    low.data.materials.append(m)
    # ---- the nod: shape keys named after the original's keyframes
    low.shape_key_add(name="Basis")
    base = np.array([G(p.co) for p in low.data.vertices])
    for M, fr in zip(nod_maps(doc, frames), frames):
        P = base.copy()
        yz = np.c_[base[:nh, 1:], np.ones(nh)] @ M
        P[:nh, 1:] = yz
        sk = low.shape_key_add(name=fr)
        sk.data.foreach_set("co", np.stack([P[:, 0], -P[:, 2], P[:, 1]], axis=1).ravel())
        sk.value = 0.0
    low.active_shape_key_index = 0
    print("HEAD_SCULPT low tris %d (head verts %d)" % (len(low.data.polygons), nh))
    return low, 0


# ------------------------------------------------------------------ scene
bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
atlas = bpy.data.images.load(ATLAS_PNG)


def make_mat(name, lit):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    nt = m.node_tree
    bsdf = next(n for n in nt.nodes if n.type == "BSDF_PRINCIPLED")
    bsdf.inputs["Roughness"].default_value = 0.95
    t = nt.nodes.new("ShaderNodeTexImage")
    t.image = atlas
    t.interpolation = "Linear"
    nt.links.new(t.outputs["Color"], bsdf.inputs["Base Color"])
    m.use_backface_culling = True
    return m


stone = make_mat("monument_stone", False)
litm = make_mat("monument_lit", True)
root = bpy.data.collections.new("Ascension monuments")
scene.collection.children.link(root)
built = {}
refs = {}
for base in MODELS:
    if base == "obj082":
        ob, two = build_head()
        scene.collection.objects.unlink(ob)
    else:
        ob, two = build(base)
        ob.data.materials.append(stone)
        ob.data.materials.append(litm)
    coll = bpy.data.collections.new(base)
    root.children.link(coll)
    coll.objects.link(ob)
    built[base] = ob
    ntris = sum(len(p.vertices) - 2 for p in ob.data.polygons)
    co = [G(v.co) for v in ob.data.vertices]
    lo = [round(min(c[k] for c in co), 3) for k in range(3)]
    hi = [round(max(c[k] for c in co), 3) for k in range(3)]
    print("MONUMENT %s tris=%d verts=%d twosided_faces=%d bbox(game) %s %s"
          % (base, ntris, len(ob.data.vertices), two, lo, hi))
    ref_glb = os.path.join(REF_DIR, base + ".glb")
    subprocess.run(["python3", os.path.join(ROOT, "tools", "blender", "export_reference.py"),
                    base, ref_glb], check=True, stdout=subprocess.DEVNULL)
    before = set(bpy.data.objects)
    bpy.ops.import_scene.gltf(filepath=ref_glb)
    ro = [o for o in bpy.data.objects if o not in before]
    for o in ro:
        for c in o.users_collection:
            c.objects.unlink(o)
        coll.objects.link(o)
        o.name = "ref_" + base
    refs[base] = ro

bpy.ops.object.select_all(action="DESELECT")
for ob in built.values():
    ob.select_set(True)
bpy.context.view_layer.objects.active = next(iter(built.values()))
bpy.ops.export_scene.gltf(filepath=OUT_GLB, use_selection=True, export_format="GLB",
                          export_yup=True, export_apply=False, export_texcoords=True,
                          export_normals=True, export_materials="EXPORT",
                          export_image_format="JPEG", export_jpeg_quality=90,
                          export_vertex_color="NAME", export_vertex_color_name="Col",
                          export_all_vertex_colors=False, export_morph=True,
                          export_morph_normal=False)
print("WROTE", OUT_GLB, os.path.getsize(OUT_GLB))

# ------------------------------------------------------------------ previews
if PREVIEW:
    hm_ = bpy.data.materials.get("monument_head")
    if hm_ is not None:
        nm_ = hm_.node_tree.nodes["head_preview_normal"]
        bs_ = next(n for n in hm_.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
        hm_.node_tree.links.new(nm_.outputs["Normal"], bs_.inputs["Normal"])
    os.makedirs(PREVIEW, exist_ok=True)
    scene.render.engine = "BLENDER_EEVEE"
    w = bpy.data.worlds.new("W")
    scene.world = w
    w.use_nodes = True
    w.node_tree.nodes["Background"].inputs["Color"].default_value = (0.35, 0.36, 0.42, 1)
    bpy.ops.object.light_add(type="SUN", rotation=(math.radians(50), 0, math.radians(35)))
    bpy.context.object.data.energy = 3.5
    bpy.ops.object.camera_add()
    cam = bpy.context.object
    scene.camera = cam
    cam.data.type = "ORTHO"
    for base, ob in built.items():
        span = 3.0 if base == "obj190" else 1.7
        hgt = 4.2 if base == "obj190" else 2.9
        for nm in built:
            built[nm].hide_render = nm != base
            for o in refs[nm]:
                o.hide_render = nm != base
        scene.render.resolution_x, scene.render.resolution_y = 600, int(600 * hgt / span * 1.05)
        cam.data.ortho_scale = hgt * 1.05
        target = Vector((0, 0, hgt * 0.45))
        a_p = math.radians(18)
        cam.location = target + Vector((0, -math.cos(a_p), math.sin(a_p))) * 20
        cam.rotation_euler = (target - cam.location).to_track_quat("-Z", "Y").to_euler()
        for yaw in (0, 90, 180, 270):
            a = math.radians(yaw)
            for o in refs[base]:
                if o.parent is None:
                    o.rotation_mode = "XYZ"
                    o.location = (0, 0, 0)
                    o.rotation_euler = (o.rotation_euler.x, o.rotation_euler.y, a)
            ob.location = (0, 0, 0)
            ob.rotation_euler = (0, 0, a)
            # one at a time (stitched below): side by side they shared a frame
            for which in ("ref", "asc"):
                ob.hide_render = which == "ref"
                for o in refs[base]:
                    o.hide_render = which == "asc"
                scene.render.filepath = os.path.join(PREVIEW, "%s_%03d_%s.png" % (base, yaw, which))
                bpy.ops.render.render(write_still=True)
        ob.hide_render = False
        # every keyframe pose of the Ascension model alone, front-ish
        for o in refs[base]:
            o.hide_render = True
        ob.location = (0, 0, 0)
        ob.rotation_euler = (0, 0, math.radians(200 if base == "obj190" else 160))
        keys = ob.data.shape_keys.key_blocks
        for kb in keys[1:]:
            for k2 in keys[1:]:
                k2.value = 1.0 if k2 == kb else 0.0
            scene.render.filepath = os.path.join(PREVIEW, "%s_pose_%s.png" % (base, kb.name))
            bpy.ops.render.render(write_still=True)
        for k2 in keys[1:]:
            k2.value = 0.0
        ob.rotation_euler = (0, 0, 0)
        for o in refs[base]:
            if o.parent is None:
                o.location = (0, 0, 0)
                o.rotation_euler = (o.rotation_euler.x, o.rotation_euler.y, 0)
    for nm in built:
        built[nm].hide_render = False
    subprocess.run(["python3", os.path.join(ROOT, "tools", "blender", "preview_monuments.py"), PREVIEW]
                   + list(built), check=True)

bpy.context.preferences.filepaths.save_version = 0
bpy.ops.wm.save_as_mainfile(filepath=OUT_BLEND, compress=True, relative_remap=True)
print("MONUMENTS_ASCENSION_OK", len(built))
