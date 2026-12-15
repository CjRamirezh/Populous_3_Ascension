# Meshy staff step 4 of 4 (any Meshy glb) - shrink textures and export JPEG for gamedata.
#   Blender -b -P tools/blender/meshy_compress_glb.py -- staff_final.glb ascension_data/models/shaman_staff.glb
# Blender: shrink a Meshy glb's textures (albedo 2048, others 1024) and export with JPEG images.
import bpy, sys
src, dst = sys.argv[-2], sys.argv[-1]
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=src)
for im in bpy.data.images:
    if im.size[0] == 0: continue
    big = "base" in im.name.lower() or "color" in im.name.lower() or "diffuse" in im.name.lower()
    s = 2048 if big else 1024
    if im.size[0] > s: im.scale(s, s)
    print("IMG", im.name, tuple(im.size))
bpy.ops.export_scene.gltf(filepath=dst, export_format="GLB", export_image_format="JPEG", export_jpeg_quality=88)
