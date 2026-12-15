# usage: Blender -b -P mult.py -- in.glb out.glb SUBDIV DUP
# SUBDIV = rounds of 1-cut subdivision (x4 tris each), DUP = 1 doubles the geometry in place.
import bpy, bmesh, sys, os
a = sys.argv[sys.argv.index("--")+1:]
src, dst, sub, dup = a[0], a[1], int(a[2]), int(a[3])
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=src)
tot0 = tot1 = 0
for ob in bpy.context.scene.objects:
    if ob.type != "MESH":
        continue
    me = ob.data
    bm = bmesh.new(); bm.from_mesh(me)
    bmesh.ops.triangulate(bm, faces=bm.faces[:])
    tot0 += len(bm.faces)
    for _ in range(sub):
        bmesh.ops.subdivide_edges(bm, edges=bm.edges[:], cuts=1, use_grid_fill=True)
        bmesh.ops.triangulate(bm, faces=bm.faces[:])
    if dup:
        g = bm.verts[:] + bm.edges[:] + bm.faces[:]
        r = bmesh.ops.duplicate(bm, geom=g)
        for v in r["geom"]:
            if isinstance(v, bmesh.types.BMVert):
                v.co.z += 1e-4
    tot1 += len(bm.faces)
    bm.to_mesh(me); bm.free()
print("TRIS", tot0, "->", tot1)
bpy.ops.export_scene.gltf(filepath=dst, export_format="GLB", export_materials="EXPORT",
    export_image_format="JPEG", export_jpeg_quality=88, export_vertex_color="NAME",
    export_vertex_color_name="Col", export_all_vertex_colors=False, export_apply=False)
print("WROTE", dst, os.path.getsize(dst))
