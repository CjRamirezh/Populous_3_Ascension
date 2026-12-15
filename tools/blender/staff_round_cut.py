# Shaman staff v2 (ad25d01b, raw Meshy remake): round off the free end of the palm's
# C-shaped ring, which Meshy left as a flat, box-cut stub beside the gem.
#   Blender --background --python tools/blender/staff_round_cut.py -- \
#       ascension_data/models/shaman_staff.glb out.glb
#
# The stub is the ring arm's lower end (mesh x < -0.15, 0.40 < z < 0.47; the arm hangs
# straight down there, its section ~0.056 x 0.086). Only verts in that cap move:
#   1. weld the cap's split copies (UV seams stay, they live on the loops);
#   2. subdivide the cap's faces once so the round has rings to bend;
#   3. pull every cap vert onto a half-ellipsoid fitted to the arm's own section
#      just above the cap, blended in from nothing at the section to full at the
#      tip, then relax it four times;
#   4. recompute normals for the touched faces only (welded, outward) and keep
#      every other loop's imported normal exactly.
# Everything else (fingers, thumb, gem, shaft, wraps, feather, node, transform,
# material, texture) is left as imported.
import bpy, bmesh, sys
from mathutils import Vector

src, dst = sys.argv[-2], sys.argv[-1]
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=src)
obj = [o for o in bpy.context.scene.objects if o.type == "MESH"][0]
me = obj.data
tris0 = sum(len(p.vertices) - 2 for p in me.polygons)

# the imported per-corner normals, keyed by (face, corner) so they survive the edit
old_norm = {}
for p in me.polygons:
    for k, li in enumerate(p.loop_indices):
        old_norm[(p.index, k)] = Vector(me.corner_normals[li].vector)

X_MAX, Z_TOP = -0.150, 0.470            # the cap region (below the gem peg at z 0.51)
SECT = (0.475, 0.535)                   # the arm section the round is fitted to (x < -0.157 skips the peg)

def in_cap(co):
    return co.x < X_MAX and 0.40 < co.z < Z_TOP and -0.07 < co.y < 0.08

bm = bmesh.new(); bm.from_mesh(me)
bm.faces.ensure_lookup_table()
uv = bm.loops.layers.uv.active
# tag original faces with their index so untouched faces keep their old normals
tag = bm.faces.layers.int.new("orig")
for f in bm.faces: f[tag] = f.index

# section just above the cap: centre and half-extents of the arm
sect = [v.co for v in bm.verts if v.co.x < -0.157 and SECT[0] < v.co.z < SECT[1] and -0.07 < v.co.y < 0.08]
xs = [c.x for c in sect]; ys = [c.y for c in sect]
cx, cy = (min(xs) + max(xs)) / 2, (min(ys) + max(ys)) / 2
ax, ay = (max(xs) - min(xs)) / 2, (max(ys) - min(ys)) / 2
cap = [v for v in bm.verts if in_cap(v.co)]
ztip = min(v.co.z for v in cap)
tipc = [v.co for v in cap if v.co.z < ztip + 0.012]
tx = sum(c.x for c in tipc) / len(tipc)          # the arm curls in a little toward the gem
print("SECTION centre", round(cx, 4), round(cy, 4), "half", round(ax, 4), round(ay, 4),
      "tip z", round(ztip, 4), "tip x", round(tx, 4), "cap verts", len(cap))

# 1. weld the cap
bmesh.ops.remove_doubles(bm, verts=cap, dist=1e-5)
cap = [v for v in bm.verts if in_cap(v.co)]
# 2. subdivide the cap's own edges once
capset = set(cap)
edges = [e for e in bm.edges if e.verts[0] in capset and e.verts[1] in capset]
bmesh.ops.subdivide_edges(bm, edges=edges, cuts=1, use_grid_fill=True)
bmesh.ops.triangulate(bm, faces=[f for f in bm.faces if len(f.verts) > 3])
cap = [v for v in bm.verts if in_cap(v.co)]
touched = set(f for v in cap for f in v.link_faces)
for f in touched: f[tag] = -1               # these get fresh normals below

# 3. round: half-ellipsoid below Z_TOP, keeping the tip where it was (L = depth to tip)
L = Z_TOP - ztip + 0.002
def smoothstep(t):
    t = max(0.0, min(1.0, t)); return t * t * (3 - 2 * t)
def target(co):
    t = (Z_TOP - co.z) / L                      # 0 at the section, 1 at the tip
    ccx = cx + (tx - cx) * min(1.0, max(0.0, t))
    d = Vector(((co.x - ccx) / ax, (co.y - cy) / ay, (co.z - Z_TOP) / L))
    n = d.length
    if n < 1e-6: return co.copy()
    d /= n
    on = Vector((ccx + d.x * ax, cy + d.y * ay, Z_TOP + d.z * L))
    return co.lerp(on, smoothstep(t / 0.8))
for v in cap: v.co = target(v.co)
for _ in range(4):
    bmesh.ops.smooth_vert(bm, verts=cap, factor=0.5, use_axis_x=True, use_axis_y=True, use_axis_z=True)
    for v in cap: v.co = v.co.lerp(target(v.co), 0.5)

# 4. outward winding on the touched faces (the cap is a closed tip: its centre is inside)
inside = Vector((cx, cy, Z_TOP - 0.3 * L))
for f in touched:
    f.normal_update()
    if f.normal.dot(f.calc_center_median() - inside) < 0:
        f.normal_flip()
for f in bm.faces: f.smooth = True
bm.normal_update()
bm.to_mesh(me); bm.free()

# normals: old ones for untouched faces, area-weighted smooth ones (by position, so the
# welded cap and the split ring above it agree) for the rest
me.update()
acc = {}
def key(co): return (round(co.x, 5), round(co.y, 5), round(co.z, 5))
orig = me.attributes["orig"].data
for p in me.polygons:
    for vi in p.vertices:
        k = key(me.vertices[vi].co)
        acc[k] = acc.get(k, Vector()) + p.normal * p.area
loop_n = [None] * len(me.loops)
for p in me.polygons:
    o = orig[p.index].value
    for k, li in enumerate(p.loop_indices):
        if o >= 0 and (o, k) in old_norm:
            loop_n[li] = old_norm[(o, k)]
        else:
            loop_n[li] = acc[key(me.vertices[me.loops[li].vertex_index].co)].normalized()
# the ring of old faces bordering the cap gets the same blended normal on the shared verts
cap_keys = set(key(me.vertices[me.loops[li].vertex_index].co)
               for p in me.polygons if orig[p.index].value < 0 for li in p.loop_indices)
for li, l in enumerate(me.loops):
    k = key(me.vertices[l.vertex_index].co)
    if k in cap_keys: loop_n[li] = acc[k].normalized()
me.attributes.remove(me.attributes["orig"])
me.normals_split_custom_set(loop_n)

tris1 = sum(len(p.vertices) - 2 for p in me.polygons)
print("TRIS", tris0, "->", tris1)
bpy.ops.export_scene.gltf(filepath=dst, export_format="GLB", export_image_format="JPEG",
                          export_jpeg_quality=88)
