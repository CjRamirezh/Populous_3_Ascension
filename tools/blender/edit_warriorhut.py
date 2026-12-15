# Hand edit of the Meshy WARRIOR HUT v1 (Ascension art, ours: CLAUDE.md rule 3
# exempt). Meshy drew the gate shut and misread the original's wall glyph (the
# Warrior build icon, gamedata/ui_icons/build_warrior.png) as a snake. This:
#
#   1. cuts the gate panel out of the palisade and puts its two leaves back
#      swung INWARD on their hinge posts, keeping their own UVs/texture (the
#      yard is an open ring with no floor, so the opening shows the ground);
#   2. bakes a painted warrior-glyph disc (ascension/meshy/warriorhut_edit_v1/
#      warrior_glyph_disc.png) INTO Meshy's own albedo over the snake emblem
#      and on two panels of the back wall, so the model stays one mesh, one
#      material, one texture - what the fit scripts (fit_meshy_hut.py) expect,
#      including the blue-paint tribe mask.
#
#   /Applications/Blender.app/Contents/MacOS/Blender --background \
#       --python tools/blender/edit_warriorhut.py -- <meshy.glb> <out.glb>
#
# Frame: Meshy's import, Blender Z up; the gate faces -Y. Positions below were
# read off an orthographic -Y render (1 px = ortho/1024).
import bpy, bmesh, sys, os, math
from mathutils import Vector, Matrix

argv = sys.argv[sys.argv.index("--") + 1:]
SRC, DST = argv[0], argv[1]
ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
GLYPH = os.path.join(ROOT, "ascension", "meshy", "warriorhut_edit_v1", "warrior_glyph_disc.png")

GATE_X = (-0.236, 0.112)     # between the two gate posts
GATE_Z = (-0.705, -0.318)    # ground to just under the lintel
GATE_DEPTH = 0.12            # how far behind the gate's front the panel may reach
SWING = math.radians(62)     # leaves swing inward (+Y)
EMBLEM = (-0.085, -0.159, 0.152)   # x, z, radius: the snake disc, covered whole
# Spaced like the original (one by the gate, one mid back wall) plus one on
# the plain -X side, each centred on a panel clear of the posts:
# (ray origin, ray direction, radius)
WALL_DISCS = [((-0.068, 3, -0.43), (0, -1, 0), 0.11),    # back wall, middle panel
              ((-3, 0.038, -0.43), (1, 0, 0), 0.11)]     # -X side wall, middle panel

bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=SRC)
ob = next(o for o in bpy.context.scene.objects if o.type == "MESH")
bpy.context.view_layer.objects.active = ob
ob.select_set(True)
bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
mat = ob.data.materials[0]
bsdf = next(n for n in mat.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
bc_node = bsdf.inputs["Base Color"].links[0].from_node
bc_img = bc_node.image

# untouched copy, the bake's colour source
src = ob.copy(); src.data = ob.data.copy(); bpy.context.collection.objects.link(src)


def ray(o, d):
    hit, loc, nrm, _ = ob.ray_cast(Vector(o), Vector(d).normalized())
    return (loc, nrm) if hit else (None, None)


# --- 1. the gate ---------------------------------------------------------------
yg, _ = ray((sum(GATE_X) / 2, -3, -0.5), (0, 1, 0))
yg = yg.y
bm = bmesh.new(); bm.from_mesh(ob.data)
uv = bm.loops.layers.uv.active
gate = [f for f in bm.faces
        if GATE_X[0] < f.calc_center_median().x < GATE_X[1]
        and GATE_Z[0] < f.calc_center_median().z < GATE_Z[1]
        and f.calc_center_median().y < yg + GATE_DEPTH]
xs = [v.co.x for f in gate for v in f.verts]
x0, x1 = min(xs), max(xs)
xm = (x0 + x1) / 2
print("GATE front y=%.3f faces=%d x %.3f..%.3f" % (yg, len(gate), x0, x1))
for side, hinge, ang in (("L", x0, SWING), ("R", x1, -SWING)):
    part = [f for f in gate if (f.calc_center_median().x < xm) == (side == "L")]
    dup = bmesh.ops.duplicate(bm, geom=part)
    nv = [g for g in dup["geom"] if isinstance(g, bmesh.types.BMVert)]
    bmesh.ops.rotate(bm, verts=nv, cent=Vector((hinge, yg, 0)), matrix=Matrix.Rotation(ang, 3, "Z"))
    print("LEAF %s faces=%d" % (side, len(part)))
bmesh.ops.delete(bm, geom=gate, context="FACES")
bm.to_mesh(ob.data); bm.free()

# --- 2. glyph discs ----------------------------------------------------------------
gmat = bpy.data.materials.new("glyph"); gmat.use_nodes = True
nt = gmat.node_tree; nt.nodes.clear()
o_ = nt.nodes.new("ShaderNodeOutputMaterial"); em = nt.nodes.new("ShaderNodeEmission")
gt = nt.nodes.new("ShaderNodeTexImage"); gt.image = bpy.data.images.load(GLYPH)
nt.links.new(gt.outputs[0], em.inputs[0]); nt.links.new(em.outputs[0], o_.inputs["Surface"])

discs = []
targets = [((EMBLEM[0], -3, EMBLEM[1]), (0, 1, 0), EMBLEM[2])] + \
          WALL_DISCS
for o, d, r in targets:
    loc, n = ray(o, d)
    if loc is None:
        print("DISC MISS", o); continue
    # Lie flat on the wall: fit its horizontal run from two hits either side
    # (a single face normal is noisy; facing straight down the ray sinks one
    # side of the disc behind a wall that turns away there).
    side = Vector(d).cross(Vector((0, 0, 1))).normalized()
    pa, _ = ray(Vector(o) - side * r * 0.7, d)
    pb, _ = ray(Vector(o) + side * r * 0.7, d)
    n = -Vector(d).normalized()
    if pa is not None and pb is not None:
        n = (pb - pa).cross(Vector((0, 0, 1))).normalized()
        if n.dot(Vector(d)) > 0:
            n = -n
        loc = (pa + pb + loc) / 3 + n * max(0.0, (loc - (pa + pb + loc) / 3).dot(n))
    up = Vector((0, 0, 1)); up = (up - n * up.dot(n)).normalized()
    right = up.cross(n)
    c = loc + n * 0.01
    me = bpy.data.meshes.new("disc"); N = 48
    vs = [c] + [c + r * (math.cos(2 * math.pi * k / N) * right + math.sin(2 * math.pi * k / N) * up) for k in range(N)]
    me.from_pydata([tuple(v) for v in vs], [], [(0, 1 + k, 1 + (k + 1) % N) for k in range(N)])
    uvl = me.uv_layers.new()
    for poly in me.polygons:
        for li in poly.loop_indices:
            vi = me.loops[li].vertex_index
            if vi == 0:
                uvl.data[li].uv = (0.5, 0.5)
            else:
                a = 2 * math.pi * (vi - 1) / N
                uvl.data[li].uv = (0.5 + 0.5 * math.cos(a), 0.5 + 0.5 * math.sin(a))
    me.materials.append(gmat)
    d_ob = bpy.data.objects.new("disc", me); bpy.context.collection.objects.link(d_ob)
    discs.append((d_ob, loc, r))
    print("DISC at (%.3f,%.3f,%.3f) r=%.3f" % (loc.x, loc.y, loc.z, r))

# --- 3. bake the discs into the albedo ------------------------------------------------
out_img = bpy.data.images.new("warriorhut_base_color", *bc_img.size, alpha=False)
out_img.colorspace_settings.name = bc_img.colorspace_settings.name
out_img.pixels.foreach_set(list(bc_img.pixels))   # start from Meshy's texture; only disc texels change

# bake target: just the hut faces under the discs (so nothing else is rewritten)
patch = ob.copy(); patch.data = ob.data.copy(); bpy.context.collection.objects.link(patch)
bm = bmesh.new(); bm.from_mesh(patch.data)
keep = set()
# Meshy's remesh leaves big triangles: test the CLOSEST point of each face to the
# disc centre, not its centroid, or a triangle under a disc's edge is skipped
# and the disc bakes with a slice missing.
from mathutils.geometry import closest_point_on_tri
for _, loc, r in discs:
    for f in bm.faces:
        vs = [v.co for v in f.verts]
        d = min((closest_point_on_tri(loc, vs[0], vs[i], vs[i + 1]) - loc).length
                for i in range(1, len(vs) - 1))
        if d < r + 0.02:
            keep.add(f.index)
bmesh.ops.delete(bm, geom=[f for f in bm.faces if f.index not in keep], context="FACES")
bm.to_mesh(patch.data); bm.free()
pm = bpy.data.materials.new("patch"); pm.use_nodes = True
tn = pm.node_tree.nodes.new("ShaderNodeTexImage"); tn.image = out_img; pm.node_tree.nodes.active = tn
patch.data.materials.clear(); patch.data.materials.append(pm)
# colour source: Meshy's texture as emission on the untouched copy
sm = bpy.data.materials.new("src"); sm.use_nodes = True
snt = sm.node_tree; snt.nodes.clear()
so = snt.nodes.new("ShaderNodeOutputMaterial"); se = snt.nodes.new("ShaderNodeEmission")
st = snt.nodes.new("ShaderNodeTexImage"); st.image = bc_img
snt.links.new(st.outputs[0], se.inputs[0]); snt.links.new(se.outputs[0], so.inputs["Surface"])
src.data.materials.clear(); src.data.materials.append(sm)

sc = bpy.context.scene
sc.render.engine = "CYCLES"; sc.cycles.samples = 4; sc.cycles.device = "CPU"
bk = sc.render.bake
bk.use_selected_to_active = True; bk.cage_extrusion = 0.05; bk.max_ray_distance = 0.1
bk.use_clear = False; bk.margin = 3
for o in bpy.context.scene.objects:
    o.select_set(False)
for d_ob, _, _ in discs:
    d_ob.select_set(True)
src.select_set(True); patch.select_set(True)
bpy.context.view_layer.objects.active = patch
bpy.ops.object.bake(type="EMIT")

# --- 4. write --------------------------------------------------------------------
png = os.path.splitext(DST)[0] + "_base_color.png"
out_img.filepath_raw = png; out_img.file_format = "PNG"; out_img.save()
bc_node.image = out_img
for o in list(bpy.context.scene.objects):
    if o is not ob:
        bpy.data.objects.remove(o, do_unlink=True)
ob.select_set(True); bpy.context.view_layer.objects.active = ob
bpy.ops.export_scene.gltf(filepath=DST, export_format="GLB", use_selection=True)
print("WROTE", DST, png)
