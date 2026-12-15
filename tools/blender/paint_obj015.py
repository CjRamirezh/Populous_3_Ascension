# Hand-finish the Meshy obj015 tree (Ascension art, rule 3 exempt): the Meshy
# retexture painted the trunk leaf-green, so the trunk and the vine flaps get
# procedural materials here and everything is baked back into one base-colour
# texture on Meshy's own UVs. The canopy keeps Meshy's painted leaves.
#
#   /Applications/Blender.app/Contents/MacOS/Blender --background \
#       --python tools/blender/paint_obj015.py -- <in.glb> <out.glb> [--debug]
#
# Parts: the trunk is its own loose piece once the UV seams are welded; the
# canopy piece's faces below FLAP_Z are the hanging flaps. --debug bakes flat
# class colours (trunk red, flaps blue, canopy grey) to check the split.
import bpy, bmesh, sys, os
from mathutils import Vector

argv = sys.argv[sys.argv.index("--") + 1:]
SRC, DST = argv[0], argv[1]
DEBUG = "--debug" in argv
FLAP_Z = 0.05      # canopy-piece faces whose centre sits below this hang as flaps
RES = 2048

bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=SRC)
ob = next(o for o in bpy.context.scene.objects if o.type == "MESH")
src_mat = ob.data.materials[0]
bsdf0 = next(n for n in src_mat.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
src_img = bsdf0.inputs["Base Color"].links[0].from_node.image

# --- classify -----------------------------------------------------------------
bm = bmesh.new(); bm.from_mesh(ob.data)
bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=1e-4)
bm.faces.ensure_lookup_table()
seen, parts = set(), []
for f in bm.faces:
    if f.index in seen:
        continue
    st, comp = [f], []
    seen.add(f.index)
    while st:
        g = st.pop(); comp.append(g)
        for e in g.edges:
            for h in e.link_faces:
                if h.index not in seen:
                    seen.add(h.index); st.append(h)
    parts.append(comp)
parts.sort(key=len, reverse=True)
canopy_part, trunk_part = parts[0], parts[1]
# the canopy piece reaches higher than the trunk piece
if max(v.co.z for f in trunk_part for v in f.verts) > max(v.co.z for f in canopy_part for v in f.verts):
    canopy_part, trunk_part = trunk_part, canopy_part
for f in bm.faces:
    f.material_index = 0
for f in trunk_part:
    f.material_index = 1
for f in canopy_part:
    if f.calc_center_median().z < FLAP_Z:
        f.material_index = 2
counts = [sum(1 for f in bm.faces if f.material_index == k) for k in range(3)]
print("CLASSES canopy=%d trunk=%d flaps=%d" % tuple(counts))
bm.to_mesh(ob.data); bm.free()
classes = [p.material_index for p in ob.data.polygons]

# --- materials ------------------------------------------------------------------
bake_img = bpy.data.images.new("obj015_base_color", RES, RES, alpha=False)
bake_img.colorspace_settings.name = "sRGB"

def emit_mat(name):
    m = bpy.data.materials.new(name); m.use_nodes = True
    nt = m.node_tree; nt.nodes.clear()
    out = nt.nodes.new("ShaderNodeOutputMaterial")
    em = nt.nodes.new("ShaderNodeEmission")
    nt.links.new(em.outputs[0], out.inputs["Surface"])
    tgt = nt.nodes.new("ShaderNodeTexImage"); tgt.image = bake_img
    nt.nodes.active = tgt
    return m, nt, em

def ramp(nt, fac, stops):
    r = nt.nodes.new("ShaderNodeValToRGB")
    els = r.color_ramp.elements
    els[0].position, els[0].color = stops[0][0], stops[0][1] + (1,)
    els[1].position, els[1].color = stops[-1][0], stops[-1][1] + (1,)
    for p, c in stops[1:-1]:
        e = els.new(p); e.color = c + (1,)
    nt.links.new(fac, r.inputs[0])
    return r.outputs[0]

def coords(nt, scale):
    tc = nt.nodes.new("ShaderNodeTexCoord")
    mp = nt.nodes.new("ShaderNodeMapping"); mp.inputs["Scale"].default_value = scale
    nt.links.new(tc.outputs["Object"], mp.inputs[0])
    return mp.outputs[0]

# canopy: Meshy's own paint, copied through
m0, nt, em = emit_mat("canopy")
t = nt.nodes.new("ShaderNodeTexImage"); t.image = src_img
uv = nt.nodes.new("ShaderNodeUVMap")
nt.links.new(uv.outputs[0], t.inputs[0])
# Meshy painted it lime; grade it toward concept C's olive (linear multiply)
grade = nt.nodes.new("ShaderNodeMix"); grade.data_type = "RGBA"; grade.blend_type = "MULTIPLY"
grade.inputs["Factor"].default_value = 1.0
grade.inputs["B"].default_value = (0.68, 0.66, 0.50, 1)
nt.links.new(t.outputs[0], grade.inputs["A"]); nt.links.new(grade.outputs["Result"], em.inputs[0])
if DEBUG:
    nt.links.remove(em.inputs[0].links[0]); em.inputs[0].default_value = (0.5, 0.5, 0.5, 1)

# trunk: brown bark (stretched noise grain + darker crack lines), moss on top
m1, nt, em = emit_mat("trunk")
if DEBUG:
    em.inputs[0].default_value = (1, 0, 0, 1)
else:
    co = coords(nt, (9, 9, 9))
    grain = nt.nodes.new("ShaderNodeTexWave"); grain.wave_type = "BANDS"
    grain.bands_direction = "DIAGONAL"
    grain.inputs["Scale"].default_value = 1.6; grain.inputs["Distortion"].default_value = 9
    grain.inputs["Detail"].default_value = 6
    nt.links.new(co, grain.inputs[0])
    noise = nt.nodes.new("ShaderNodeTexNoise"); noise.inputs["Scale"].default_value = 2.5
    noise.inputs["Detail"].default_value = 8
    nt.links.new(co, noise.inputs[0])
    mix = nt.nodes.new("ShaderNodeMath"); mix.operation = "MULTIPLY"
    nt.links.new(grain.outputs["Fac"], mix.inputs[0]); nt.links.new(noise.outputs["Fac"], mix.inputs[1])
    bark = ramp(nt, mix.outputs[0], [(0.0, (0.06, 0.035, 0.02)), (0.18, (0.16, 0.085, 0.04)),
                                     (0.45, (0.26, 0.15, 0.07)), (0.8, (0.36, 0.23, 0.12))])
    geo = nt.nodes.new("ShaderNodeNewGeometry")
    sep = nt.nodes.new("ShaderNodeSeparateXYZ"); nt.links.new(geo.outputs["Normal"], sep.inputs[0])
    mnoise = nt.nodes.new("ShaderNodeTexNoise"); mnoise.inputs["Scale"].default_value = 3.0
    mnoise.inputs["Detail"].default_value = 6; nt.links.new(coords(nt, (1, 1, 1)), mnoise.inputs[0])
    up = nt.nodes.new("ShaderNodeMath"); up.operation = "ADD"
    nt.links.new(sep.outputs["Z"], up.inputs[0]); nt.links.new(mnoise.outputs["Fac"], up.inputs[1])
    mask = nt.nodes.new("ShaderNodeMapRange")
    mask.inputs["From Min"].default_value = 0.95; mask.inputs["From Max"].default_value = 1.25
    nt.links.new(up.outputs[0], mask.inputs[0])
    mossc = ramp(nt, mnoise.outputs["Fac"], [(0.3, (0.12, 0.16, 0.03)), (0.7, (0.27, 0.34, 0.07))])
    mx = nt.nodes.new("ShaderNodeMix"); mx.data_type = "RGBA"
    nt.links.new(mask.outputs[0], mx.inputs["Factor"])
    nt.links.new(bark, mx.inputs["A"]); nt.links.new(mossc, mx.inputs["B"])
    nt.links.new(mx.outputs["Result"], em.inputs[0])

# flaps: curtains of trailing vines — Voronoi cells stretched tall read as
# hanging leaf strands, darker toward the bottom of each curtain
m2, nt, em = emit_mat("flaps")
if DEBUG:
    em.inputs[0].default_value = (0, 0, 1, 1)
else:
    vor = nt.nodes.new("ShaderNodeTexVoronoi"); vor.inputs["Scale"].default_value = 1.0
    nt.links.new(coords(nt, (34, 34, 7)), vor.inputs[0])
    leaf = ramp(nt, vor.outputs["Distance"], [(0.0, (0.22, 0.25, 0.04)), (0.3, (0.13, 0.17, 0.025)),
                                              (0.6, (0.035, 0.05, 0.01))])
    geo = nt.nodes.new("ShaderNodeNewGeometry")
    sep = nt.nodes.new("ShaderNodeSeparateXYZ"); nt.links.new(geo.outputs["Position"], sep.inputs[0])
    fade = nt.nodes.new("ShaderNodeMapRange")
    fade.inputs["From Min"].default_value = -0.6; fade.inputs["From Max"].default_value = FLAP_Z
    fade.inputs["To Min"].default_value = 0.55; fade.inputs["To Max"].default_value = 1.0
    nt.links.new(sep.outputs["Z"], fade.inputs[0])
    mul = nt.nodes.new("ShaderNodeMix"); mul.data_type = "RGBA"; mul.blend_type = "MULTIPLY"
    mul.inputs["Factor"].default_value = 1.0
    nt.links.new(leaf, mul.inputs["A"])
    cmb = nt.nodes.new("ShaderNodeCombineColor")
    for k in ("Red", "Green", "Blue"):
        nt.links.new(fade.outputs[0], cmb.inputs[k])
    nt.links.new(cmb.outputs[0], mul.inputs["B"])
    nt.links.new(mul.outputs["Result"], em.inputs[0])

ob.data.materials.clear()
for m in (m0, m1, m2):
    ob.data.materials.append(m)
# clearing the slots resets the indices; put the classes back
ob.data.polygons.foreach_set("material_index", classes)
ob.data.update()

# --- bake ------------------------------------------------------------------------
sc = bpy.context.scene
sc.render.engine = "CYCLES"; sc.cycles.samples = 4; sc.cycles.device = "CPU"
sc.render.bake.margin = 8
bpy.context.view_layer.objects.active = ob; ob.select_set(True)
bpy.ops.object.bake(type="EMIT")
png = os.path.splitext(DST)[0] + "_base_color.png"
bake_img.filepath_raw = png; bake_img.file_format = "PNG"; bake_img.save()

# --- one plain material for export -------------------------------------------------
fin = bpy.data.materials.new("obj015"); fin.use_nodes = True
nt = fin.node_tree
bsdf = next(n for n in nt.nodes if n.type == "BSDF_PRINCIPLED")
bsdf.inputs["Roughness"].default_value = 1.0
bsdf.inputs["Specular IOR Level"].default_value = 0.0
t = nt.nodes.new("ShaderNodeTexImage"); t.image = bake_img
nt.links.new(t.outputs[0], bsdf.inputs["Base Color"])
ob.data.materials.clear(); ob.data.materials.append(fin)
for p in ob.data.polygons:
    p.material_index = 0
bpy.ops.export_scene.gltf(filepath=DST, export_format="GLB", use_selection=True)
print("WROTE", DST, png)
