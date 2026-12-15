# Meshy staff step 3 of 4 - polished gold: weld seams, fix winding, smooth the gold verts in place
# (extra passes across the finger joins), plain metallic gold material, smooth shading.
#   Blender -b -P tools/blender/staff_smooth_gold.py -- staff_respaced.glb staff_smooth.glb 3
# Blender: rebuild the staff's gold parts as one smooth cast-metal solid.
# Gold faces are found by their base-colour texel; they are split off, voxel-remeshed
# (welds the respaced fingers and boolean cuts), smoothed, decimated and given a plain
# polished-gold material. Wood, leather, feathers and the gem keep what they had.
import bpy, bmesh, sys, colorsys
src, dst = sys.argv[-3], sys.argv[-2]
VOXEL = float(sys.argv[-1])
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=src)
hand = [o for o in bpy.context.scene.objects if o.type == "MESH" and "gem" not in o.name][0]
mat = hand.data.materials[0]
img = next(n.image for n in mat.node_tree.nodes if n.type == "TEX_IMAGE" and n.image and
           any(l.to_socket.name == "Base Color" for l in n.outputs[0].links))
W, H = img.size; px = img.pixels[:]
def texel(u, v):
    x = min(W - 1, max(0, int(u % 1.0 * W))); y = min(H - 1, max(0, int(v % 1.0 * H)))
    i = (y * W + x) * 4; return px[i], px[i + 1], px[i + 2]
bm = bmesh.new(); bm.from_mesh(hand.data); uv = bm.loops.layers.uv.active
gold = []
for f in bm.faces:
    u = sum(l[uv].uv.x for l in f.loops) / len(f.loops); v = sum(l[uv].uv.y for l in f.loops) / len(f.loops)
    r, g, b = texel(u, v); h, s, val = colorsys.rgb_to_hsv(r, g, b)
    if 0.08 < h < 0.17 and s > 0.35 and val > 0.35: gold.append(f)
print("GOLD faces", len(gold), "of", len(bm.faces))
goldset = set(gold)
ITER = int(VOXEL)
JOIN_ITER = 12
# keep the topology: smooth the gold verts in place, gold faces get their own material
bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=1e-5)
bm.faces.ensure_lookup_table()
bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
gold = [f for f in gold if f.is_valid]; goldset = set(gold)
gverts = set(v for f in gold for v in f.verts)
inner = [v for v in gverts if all(f in goldset for f in v.link_faces)]
for _ in range(ITER):
    bmesh.ops.smooth_vert(bm, verts=inner, factor=0.5, use_axis_x=True, use_axis_y=True, use_axis_z=True)
# the finger joins (respaced fingers + cut palm top): a band across the top of the palm gets more smoothing
mw = hand.matrix_world
band = [v for v in inner if -0.16 < (mw @ v.co).x < 0.24 and 0.62 < (mw @ v.co).z < 0.76]
print("JOIN band verts", len(band))
for _ in range(JOIN_ITER):
    bmesh.ops.smooth_vert(bm, verts=band, factor=0.5, use_axis_x=True, use_axis_y=True, use_axis_z=True)
for f in bm.faces: f.smooth = True
bm.to_mesh(hand.data)
gidx = set(f.index for f in gold)
bm.free()
hand.data.normals_split_custom_set([])  if False else None
g = hand
gm_mat = bpy.data.materials.new("staff_gold"); gm_mat.use_nodes = True
b = next(n for n in gm_mat.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
b.inputs["Base Color"].default_value = (0.80, 0.55, 0.20, 1)
b.inputs["Metallic"].default_value = 1.0
b.inputs["Roughness"].default_value = 0.32
hand.data.materials.append(gm_mat); gslot = len(hand.data.materials) - 1
for p in hand.data.polygons:
    if p.index in gidx: p.material_index = gslot
bpy.context.view_layer.objects.active = hand
for o in bpy.context.scene.objects: o.select_set(o == hand)
try: bpy.ops.mesh.customdata_custom_splitnormals_clear()
except Exception as e: print("no custom normals", e)
bpy.ops.object.shade_smooth()
bpy.ops.export_scene.gltf(filepath=dst, export_format="GLB", export_image_format="JPEG", export_jpeg_quality=88)
print("TRIS", sum(sum(len(p.vertices) - 2 for p in o.data.polygons) for o in bpy.context.scene.objects if o.type == "MESH"))
