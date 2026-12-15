# The REMADE guard towers (OURS; Settings.tower_lookout "v2", docs/ascension/README.md
# "The remade towers (v2)"): assembles ascension_data/models/guardtower_tribes_v2_meshy.glb
# with all four tribe nodes.
#
# RETIRED INPUT: the v1 set it could fall back to was removed 2026-11-28; FALLBACK
# is empty and must stay so unless a v1 set is regenerated.
# Run after   TRIBES_ONLY=guardtower_tribes_v2 blender -b -P tools/blender/fit_meshy_tribes.py
# (which fits and decimates the tribes that have a remade model: all four) and before measure_anchors.py / make_meshy_building_stages.py:
#
#   /Applications/Blender.app/Contents/MacOS/Blender --background \
#       --python tools/blender/make_towers_v2.py
#
# A tribe with no remade model yet FALLS BACK to the v1 set's node (the first
# opened lookouts, guardtower_tribes_v1_meshy.glb): copied as it is, its
# material renamed "guardtower_tribes_v2_t<k>_tribe", its normal map and recolour
# entry copied under the new name. FALLBACK maps tribe -> source set; when
# The playtester's yellow or green is remade, add its source in fit_meshy_tribes.py's
# "guardtower_tribes_v2" entry (one line) and delete the tribe from FALLBACK.
import bpy, os, sys, json, shutil

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
MODELS = os.path.join(ROOT, "ascension_data/models")
SET = "guardtower_tribes_v2"
FALLBACK = {}     # tribe -> set it is copied from (all four are remade; v1 is "guardtower_tribes_v1")
# the normal maps the v1 glb's materials ("guardtower_tribes_t<k>_tribe") use
FALLBACK_NORMAL = {"guardtower_tribes_v1": "guardtower_tribes"}

fitted = os.path.join(MODELS, SET + "_meshy.glb")
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=fitted)
have = {o.name for o in bpy.context.scene.objects if o.type == "MESH"}
info = json.load(open(os.path.join(MODELS, SET + "_meshy.json")))
for k, src in FALLBACK.items():
    model = "obj%03d" % (117 + k)
    if model in have:
        continue                       # remade: nothing to fall back to
    before = set(bpy.data.objects)
    bpy.ops.import_scene.gltf(filepath=os.path.join(MODELS, src + "_meshy.glb"))
    new = [o for o in bpy.data.objects if o not in before]
    for o in new:
        if o.type != "MESH" or o.name.split(".")[0] != model:
            bpy.data.objects.remove(o, do_unlink=True)
            continue
        o.name = model
        o.data.name = model
        mat = o.data.materials[0]
        mat.name = "%s_t%d_tribe" % (SET, k)
        for n in mat.node_tree.nodes:
            if n.type == "TEX_IMAGE" and n.image is not None:
                n.image.name = n.image.name.replace(src, SET)
    sj = json.load(open(os.path.join(MODELS, src + "_meshy.json")))
    info["per_tribe"][k] = sj["per_tribe"][k]
    snrm = FALLBACK_NORMAL.get(src, src)
    shutil.copy(os.path.join(MODELS, "%s_t%d_tribe_normal.png" % (snrm, k)),
                os.path.join(MODELS, "%s_t%d_tribe_normal.png" % (SET, k)))
    info.setdefault("fallback", {})[model] = src
objs = sorted([o for o in bpy.context.scene.objects if o.type == "MESH"], key=lambda o: o.name)
assert [o.name for o in objs] == ["obj117", "obj118", "obj119", "obj120"], [o.name for o in objs]
for o in bpy.context.scene.objects:
    o.select_set(o in objs)
bpy.context.view_layer.objects.active = objs[0]
bpy.ops.export_scene.gltf(filepath=fitted, use_selection=True, export_format="GLB",
                          export_yup=True, export_apply=False, export_texcoords=True,
                          export_normals=True, export_tangents=False,
                          export_materials="EXPORT",
                          export_image_format="JPEG", export_jpeg_quality=88,
                          export_vertex_color="NAME", export_vertex_color_name="Col",
                          export_all_vertex_colors=False)
json.dump(info, open(os.path.join(MODELS, SET + "_meshy.json"), "w"), indent=1)
print("TOWERS_V2 ok", [(o.name, len(o.data.polygons)) for o in objs], os.path.getsize(fitted))
