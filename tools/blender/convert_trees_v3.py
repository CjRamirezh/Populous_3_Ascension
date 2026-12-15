# TREES V3 CONVERTER (OURS) - turns the fifteen regenerated Meshy trees (one raw
# high-poly FBX + PNG maps each, ascension/meshy/trees_v3/<name>/, local, not
# committed) into the pair of glbs tools/blender/fit_meshy_trees.py reads:
#   objNNN.glb                    low-poly, UVs kept, 2K base colour
#   objNNN_pre_remeshed_glb.glb   the high-poly, geometry only (the normal bake source)
# Blender 5.0.1, ONE instance at a time (the FBXs are 130-350 MB):
#
#   TREES=obj066,obj013 /Applications/Blender.app/Contents/MacOS/Blender -b \
#       --python tools/blender/convert_trees_v3.py
#
#   env SRC=<dir>   default ascension/meshy/trees_v3 (<name>/Meshy_AI_<name>_*_texture.fbx)
#   env OUT=<dir>   default ascension/meshy/trees_v3_fit
#   env BUDGET_SCALE=2  multiply every triangle budget (the doubled variant; also set OUT)
#   env TREES=...   comma list (default all). Weeping_Canopy_Tree is obj061.
#
# LOW-POLY (voxel remesh -> collapse to the budget -> Smart UV -> albedo baked from the
# high-poly; see the block in the loop below). The triangle budget per tree is what the previous fit used
# (BUDGET below = ascension_data/models/trees_meshy.json "src_tris"; obj067
# is one pine placed twice, so 2594 each). Collapse decimation in stages
# (high -> ~8x budget -> budget) keeps the quadric error low on the leaf cards;
# UVs are interpolated by the collapse. The albedo is Meshy's 2048^2 PNG.
import bpy, bmesh, os, sys, math, gc, time
import numpy as np

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
SRC = os.environ.get("SRC") or os.path.join(ROOT, "ascension", "meshy", "trees_v3")
OUT = os.environ.get("OUT") or os.path.join(ROOT, "ascension", "meshy", "trees_v3_fit")
BUDGET = {"obj013": 2584, "obj014": 2593, "obj015": 2449, "obj060": 2597, "obj061": 2356,
          "obj062": 2276, "obj063": 2395, "obj064": 2558, "obj065": 2420, "obj066": 2476,
          "obj067": 2594, "obj068": 2345, "obj069": 2317, "obj070": 2559, "obj071": 2591}
SCALE = float(os.environ.get("BUDGET_SCALE", "1"))     # 2 = the doubled-budget variant
BUDGET = {k: int(round(v * SCALE)) for k, v in BUDGET.items()}
HI_MAX = 2500000
VOXEL = 0.0042      # voxel size of the low-poly remesh, in model heights
ALB = 2048
DIRS = {"obj061": "Weeping_Canopy_Tree"}
names = [t.strip() for t in os.environ.get("TREES", ",".join(BUDGET)).split(",") if t.strip()]
os.makedirs(OUT, exist_ok=True)


def ntris(me):
    """Triangles of a mesh without touching its polygons from Python (8M of them
    exhaust an 8 GB machine): a polygon of k corners is k-2 triangles."""
    return len(me.loops) - 2 * len(me.polygons)


def collapse(ob, target):
    """Collapse-decimate ob in place to ~target triangles."""
    cur = ntris(ob.data)
    if cur <= target:
        return
    md = ob.modifiers.new("dec", "DECIMATE")
    md.decimate_type = "COLLAPSE"
    md.ratio = target / cur
    md.use_collapse_triangulate = True
    bpy.context.view_layer.objects.active = ob
    bpy.ops.object.modifier_apply(modifier=md.name)
    print("TREE_COLLAPSE %d -> %d (asked %d)" % (cur, ntris(ob.data), target), flush=True)


def big_collapse(ob, target, groups=8):
    """Decimate a mesh too big for one Blender collapse pass on a small machine:
    its triangles are split into `groups` equal spatial blocks (median cuts on
    y, x, z of the face centres), each collapsed on its own (Blender keeps
    open boundaries by a heavy edge penalty), then joined and welded. UVs ride
    along (per-corner arrays)."""
    me = ob.data
    nl, nf = len(me.loops), len(me.polygons)
    assert nl == 3 * nf, "triangle mesh expected"
    V = np.empty(len(me.vertices) * 3, np.float32)
    me.vertices.foreach_get("co", V)
    V = V.reshape(-1, 3)
    LV = np.empty(nl, np.int32)
    me.loops.foreach_get("vertex_index", LV)
    F = LV.reshape(-1, 3)
    UV = np.empty(nl * 2, np.float32)
    me.uv_layers.active.data.foreach_get("uv", UV)
    UV = UV.reshape(-1, 3, 2)
    name = ob.name
    bpy.data.objects.remove(ob, do_unlink=True)
    del LV
    gc.collect()
    C = V[F].mean(axis=1)
    idx = [np.arange(nf)]
    for ax in (1, 0, 2)[:int(math.log2(groups))]:
        nxt = []
        for ii in idx:
            o = ii[np.argsort(C[ii, ax])]
            nxt += [o[:len(o) // 2], o[len(o) // 2:]]
        idx = nxt
    per = nf * 1.0
    parts = []
    for gi, ii in enumerate(idx):
        Fg = F[ii]
        used, inv = np.unique(Fg.ravel(), return_inverse=True)
        gm = bpy.data.meshes.new("g%d" % gi)
        gm.from_pydata(V[used], [], inv.reshape(-1, 3))
        uvl = gm.uv_layers.new(name="UVMap")
        uvl.data.foreach_set("uv", UV[ii].ravel())
        go = bpy.data.objects.new("g%d" % gi, gm)
        bpy.context.scene.collection.objects.link(go)
        collapse(go, max(int(target * len(ii) / nf), 4))
        parts.append(go)
        gc.collect()
    del V, F, UV, C
    for o in bpy.context.scene.objects:
        o.select_set(o in parts)
    bpy.context.view_layer.objects.active = parts[0]
    bpy.ops.object.join()
    ob = bpy.context.view_layer.objects.active
    ob.name = name
    bm = bmesh.new()
    bm.from_mesh(ob.data)
    d = max(ob.dimensions) * 2e-4
    bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=d)
    bm.to_mesh(ob.data)
    bm.free()
    return ob


def find_fbx(name):
    d = os.path.join(SRC, DIRS.get(name, name))
    f = [x for x in os.listdir(d) if x.endswith(".fbx")]
    assert len(f) == 1, (d, f)
    return d, os.path.join(d, f[0])[:-4]


def export(path, with_mat):
    kw = dict(filepath=path, use_selection=True, export_format="GLB", export_yup=True,
              export_apply=False)
    if with_mat:
        kw.update(export_materials="EXPORT", export_image_format="JPEG", export_jpeg_quality=95,
                  export_texcoords=True, export_normals=True)
    else:
        kw.update(export_materials="NONE", export_image_format="NONE", export_texcoords=False,
                  export_normals=False)
    bpy.ops.export_scene.gltf(**kw)


for name in names:
    d, base = find_fbx(name)
    bpy.ops.wm.read_factory_settings(use_empty=True)
    t0 = time.time()
    bpy.ops.import_scene.fbx(filepath=base + ".fbx", use_custom_normals=False,
                             use_image_search=False, use_anim=False)
    gc.collect()
    print("TREE_PHASE import %.0fs" % (time.time() - t0), flush=True)
    obs = [o for o in bpy.context.scene.objects if o.type == "MESH"]
    for o in bpy.context.scene.objects:
        o.select_set(o in obs)
    bpy.context.view_layer.objects.active = obs[0]
    if len(obs) > 1:
        bpy.ops.object.join()
    ob = bpy.context.view_layer.objects.active
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
    me = ob.data
    n_hi = ntris(me)
    print("TREE_SRC %s tris=%d dims=%s" % (name, n_hi, tuple(round(v, 3) for v in ob.dimensions)))
    # high-poly: geometry only. Capped at HI_MAX triangles (a 350 MB FBX is ~8M):
    # the bake ray-casts against it, and 2M triangles resolve the leaf cards fully.
    ob.data.materials.clear()
    if n_hi > HI_MAX:
        ob = big_collapse(ob, HI_MAX, 8 if n_hi > 5 * HI_MAX // 2 else 4)
    export(os.path.join(OUT, name + "_pre_remeshed_glb.glb"), False)
    print("TREE_PHASE hi exported %.0fs" % (time.time() - t0), flush=True)
    # ---- LOW-POLY: voxel remesh of the high-poly (clean, manifold; Blender's
    # collapse alone stalls at ~3x the budget on these double-sided leaf shells),
    # collapse to the budget, Smart UV unwrap, albedo baked from the high-poly.
    target = BUDGET[name]
    ext = max(ob.dimensions)
    hi = ob
    lo = hi.copy()
    lo.data = hi.data.copy()
    lo.name = name + "_lo"
    bpy.context.scene.collection.objects.link(lo)
    lo.data.materials.clear()
    lo.data.uv_layers.clear() if hasattr(lo.data.uv_layers, "clear") else None
    while lo.data.uv_layers:
        lo.data.uv_layers.remove(lo.data.uv_layers[0])
    collapse(lo, 200000)
    md = lo.modifiers.new("vox", "REMESH")
    md.mode = "VOXEL"
    md.voxel_size = VOXEL * ext
    md.adaptivity = 0.0
    bpy.context.view_layer.objects.active = lo
    bpy.ops.object.modifier_apply(modifier=md.name)
    print("TREE_VOXEL %s voxel=%.4f -> %d tris" % (name, VOXEL * ext, ntris(lo.data)), flush=True)
    collapse(lo, max(target * 8, target))
    for _ in range(3):
        if ntris(lo.data) <= target * 1.02:
            break
        collapse(lo, target)
    n_lo = ntris(lo.data)
    # UVs
    for o in bpy.context.scene.objects:
        o.select_set(o == lo)
    bpy.context.view_layer.objects.active = lo
    bpy.ops.object.mode_set(mode="EDIT")
    bpy.ops.mesh.select_all(action="SELECT")
    bpy.ops.uv.smart_project(angle_limit=math.radians(66), island_margin=0.004)
    bpy.ops.object.mode_set(mode="OBJECT")
    bpy.ops.object.shade_smooth()
    print("TREE_PHASE unwrapped %.0fs" % (time.time() - t0), flush=True)
    # ---- albedo bake, high -> low
    img_src = bpy.data.images.load(base + ".png")
    hm = bpy.data.materials.new("hi_albedo")
    hm.use_nodes = True
    hb = next(n for n in hm.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
    htx = hm.node_tree.nodes.new("ShaderNodeTexImage")
    htx.image = img_src
    hm.node_tree.links.new(htx.outputs["Color"], hb.inputs["Base Color"])
    hi.data.materials.clear()
    hi.data.materials.append(hm)
    sc = bpy.context.scene
    sc.render.engine = "CYCLES"
    sc.cycles.device = "CPU"
    sc.cycles.samples = 1
    img = bpy.data.images.new(name + "_albedo", ALB, ALB, alpha=False)
    mat = bpy.data.materials.new("meshy")
    mat.use_nodes = True
    nt = mat.node_tree
    bsdf = next(n for n in nt.nodes if n.type == "BSDF_PRINCIPLED")
    tx = nt.nodes.new("ShaderNodeTexImage")
    tx.image = img
    nt.links.new(tx.outputs["Color"], bsdf.inputs["Base Color"])
    nt.nodes.active = tx
    lo.data.materials.append(mat)
    for o in bpy.context.scene.objects:
        o.select_set(o in (hi, lo))
    bpy.context.view_layer.objects.active = lo
    bpy.ops.object.bake(type="DIFFUSE", pass_filter={"COLOR"}, use_selected_to_active=True,
                        cage_extrusion=0.03 * ext, max_ray_distance=0.08 * ext, margin=16,
                        margin_type="EXTEND", target="IMAGE_TEXTURES")
    print("TREE_PHASE baked %.0fs" % (time.time() - t0), flush=True)
    img.pack()
    for o in bpy.context.scene.objects:
        o.select_set(o == lo)
    bpy.context.view_layer.objects.active = lo
    export(os.path.join(OUT, name + ".glb"), True)
    # a preview of the unwrapped albedo for the record (scratch)
    print("TREE_CONVERTED %s hi=%d lo=%d (budget %d)" % (name, n_hi, n_lo, target))
