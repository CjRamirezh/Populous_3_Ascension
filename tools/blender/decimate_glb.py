# Reduce a FINISHED Ascension model's triangle count in place of re-fitting it
# (OURS; for our own assets, CLAUDE.md rule 3 exemption). Collapse decimation
# keeps UVs and the node/material names, so an OBJECT-space normal map and the
# tribe-panel JSON beside the model stay valid.
#
#   /Applications/Blender.app/Contents/MacOS/Blender --background \
#       --python tools/blender/decimate_glb.py -- <in.glb> <out.glb> <target_tris>
#
# Used for talon_crescent.glb: 359,010 -> 30,000 triangles (the other stone
# designs are ~10,000). At 12,000 the collapse pulled texels across UV seams
# and left white specks along the stones' rims; 30,000 renders like the
# original (checked side by side, level 1 close up). Export settings match
# fit_meshy_talon.py's.
import bpy, sys

args = sys.argv[sys.argv.index("--") + 1:]
src, dst, target = args[0], args[1], int(args[2])
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=src)
meshes = [o for o in bpy.context.scene.objects if o.type == "MESH"]
before = after = 0
for ob in meshes:
    n = sum(len(p.vertices) - 2 for p in ob.data.polygons)
    before += n
    if n > target:
        m = ob.modifiers.new("dec", "DECIMATE")
        m.decimate_type = "COLLAPSE"
        m.ratio = target / n
        m.use_collapse_triangulate = True
        bpy.context.view_layer.objects.active = ob
        bpy.ops.object.modifier_apply(modifier=m.name)
    after += sum(len(p.vertices) - 2 for p in ob.data.polygons)
for o in bpy.context.scene.objects:
    o.select_set(True)
bpy.ops.export_scene.gltf(filepath=dst, use_selection=True, export_format="GLB",
                          export_yup=True, export_apply=False, export_texcoords=True,
                          export_normals=True, export_tangents=False,
                          export_materials="EXPORT",
                          export_image_format="JPEG", export_jpeg_quality=88,
                          export_vertex_color="NAME", export_vertex_color_name="Col",
                          export_all_vertex_colors=False)
print("DECIMATE %s: %d -> %d triangles, objects %s" % (src, before, after, [o.name for o in meshes]))
