# Meshy staff step 2 of 4 - respace the hand to the glyph's four fingers plus the thumb.
#   Blender -b -P tools/blender/staff_respace_fingers.py -- staff_gem.glb staff_final.glb
# Meshy staff: the hand has five fingers; the Populous glyph has four plus the thumb.
# Keep the two outer fingers, remove the middle three, and place two copies of the
# old fourth finger at evenly spaced roots and angles between them.
# Coordinates are world x (right) / z (up), read off a ray-cast silhouette (mask.py).
import bpy, bmesh, sys, math
from mathutils import Vector, Matrix
src, dst = sys.argv[-2], sys.argv[-1]
# finger-4 piece (with a stub reaching into the palm), and the region holding fingers 2-4
F4_POLY = [(0.105, 0.655), (0.150, 0.655), (0.165, 0.690), (0.215, 0.77), (0.26, 0.85), (0.26, 1.02),
           (0.10, 1.02), (0.105, 0.85), (0.088, 0.715)]
MID_POLY = [(-0.10, 0.665), (-0.02, 0.695), (0.08, 0.700), (0.169, 0.684), (0.215, 0.77), (0.26, 0.85),
            (0.26, 1.02), (-0.25, 1.02), (-0.20, 0.80)]
PIVOT = Vector((0.125, 0.695)); ANGLE = 74.8          # finger 4's root and direction (deg from +x)
TARGETS = [((-0.023, 0.690), 108.9), ((0.083, 0.695), 80.2)]
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=src)
hand = [o for o in bpy.context.scene.objects if o.type == "MESH" and "gem" not in o.name][0]
for o in bpy.context.scene.objects: o.select_set(o == hand)
bpy.context.view_layer.objects.active = hand
bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
bm = bmesh.new(); bm.from_mesh(hand.data); bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=1e-5); bm.to_mesh(hand.data); bm.free()
def prism(name, poly):
    me = bpy.data.meshes.new(name); bm = bmesh.new()
    f = [bm.verts.new((x, -1.0, z)) for x, z in poly]; b = [bm.verts.new((x, 1.0, z)) for x, z in poly]
    bm.faces.new(f[::-1]); bm.faces.new(b)
    for i in range(len(poly)):
        j = (i + 1) % len(poly); bm.faces.new([f[i], f[j], b[j], b[i]])
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces); bm.to_mesh(me); bm.free()
    o = bpy.data.objects.new(name, me); bpy.context.scene.collection.objects.link(o); return o
def boolean(target, cutter, op):
    m = target.modifiers.new("b", "BOOLEAN"); m.operation = op; m.object = cutter; m.solver = "EXACT"
    bpy.context.view_layer.objects.active = target; bpy.ops.object.modifier_apply(modifier="b")
piece = hand.copy(); piece.data = hand.data.copy(); bpy.context.scene.collection.objects.link(piece)
c1 = prism("c1", F4_POLY); boolean(piece, c1, "INTERSECT")
c2 = prism("c2", MID_POLY); boolean(hand, c2, "DIFFERENCE")
for c in (c1, c2): bpy.data.objects.remove(c, do_unlink=True)
print("PIECE faces", len(piece.data.polygons), "HAND faces", len(hand.data.polygons))
copies = []
for (tx, tz), ang in TARGETS:
    o = piece.copy(); o.data = piece.data.copy(); bpy.context.scene.collection.objects.link(o)
    phi = math.radians(ang - ANGLE)
    # rotate CCW by phi in the x-z view (x right, z up) about the pivot, then move the pivot to the target
    R = Matrix(((math.cos(phi), 0, -math.sin(phi), 0), (0, 1, 0, 0), (math.sin(phi), 0, math.cos(phi), 0), (0, 0, 0, 1)))
    M = Matrix.Translation((tx, 0, tz)) @ R @ Matrix.Translation((-PIVOT.x, 0, -PIVOT.y))
    o.data.transform(M); copies.append(o)
bpy.data.objects.remove(piece, do_unlink=True)
for o in bpy.context.scene.objects: o.select_set(o == hand or o in copies)
bpy.context.view_layer.objects.active = hand
bpy.ops.object.join()
bpy.ops.export_scene.gltf(filepath=dst, export_format="GLB")
print("TRIS", sum(sum(len(p.vertices) - 2 for p in o.data.polygons) for o in bpy.context.scene.objects if o.type == "MESH"))
