# Close a stray side opening in a Meshy dwelling's rail fence (our own art,
# CLAUDE.md rule 3 exemption - kept as a script so the edit is repeatable).
# Copies the fence faces of the opposite side's matching run (a slab at
# |x| > XMIN, y0 < y < y1, above the yard ground), mirrors them across x and
# joins them back into the same mesh, so material and texture are unchanged.
#
#   Blender -b --factory-startup -P close_dwelling_side_gate.py -- \
#       in.glb out.glb <side:+x|-x> <y0> <y1> [xmin=0.70] [ground_lift=0.03]
# Coordinates are Blender's after glTF import (Z up), model units.
import bpy, bmesh, sys
argv = sys.argv[sys.argv.index("--") + 1:]
src, dst, side = argv[0], argv[1], argv[2]
y0, y1 = float(argv[3]), float(argv[4])
xmin = float(argv[5]) if len(argv) > 5 else 0.70
lift = float(argv[6]) if len(argv) > 6 else 0.03
sign_open = 1.0 if side == "+x" else -1.0     # the side with the gap
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=src)
meshes = [o for o in bpy.context.scene.objects if o.type == 'MESH']
assert len(meshes) == 1, "expected one mesh, got %d" % len(meshes)
ob = meshes[0]
mw = ob.matrix_world
bm = bmesh.new(); bm.from_mesh(ob.data)
zmin = min((mw @ v.co).z for v in bm.verts)
def take(f):
    ws = [mw @ v.co for v in f.verts]
    return all(-sign_open * w.x > xmin and y0 < w.y < y1 and w.z > zmin + lift for w in ws)
src_faces = [f for f in bm.faces if take(f)]
print("CLOSE_GATE copying %d faces" % len(src_faces))
assert src_faces, "no fence faces found in the source run"
ret = bmesh.ops.duplicate(bm, geom=src_faces)
new_verts = [g for g in ret["geom"] if isinstance(g, bmesh.types.BMVert)]
inv = mw.inverted()
for v in new_verts:
    w = mw @ v.co; w.x = -w.x; v.co = inv @ w
new_faces = [g for g in ret["geom"] if isinstance(g, bmesh.types.BMFace)]
bmesh.ops.reverse_faces(bm, faces=new_faces)      # a mirror flips winding
bm.to_mesh(ob.data); bm.free(); ob.data.update()
bpy.ops.export_scene.gltf(filepath=dst, export_format='GLB')
