# Workbench renders of the Meshy huts' doors (OURS; docs/ascension/README.md
# "Open doorways on every hut"): per node of a glb, on flat grey with textures
# unlit, so a closed door, an open one and the dark room behind it can be told
# apart.
#
#   /Applications/Blender.app/Contents/MacOS/Blender --background \
#       --python tools/blender/render_hut_doors.py -- <glb> <out_dir> [--clip <json>] [objNNN ...]
#
# Writes, per node, in <out_dir>:
#   <node>_a.png  3/4 view of the door side (the whole model)
#   <node>_b.png  straight-on elevation of the door side, 2.8 cells wide, centred
#                 on the node's x; with --clip <json> ({node: {"clip": y, "cx": x}})
#                 everything in front of Blender y = clip is cut away (the yard's
#                 fence), so the hut's own wall shows
#   <node>_c.png  plan view (top down), 4 x 4 cells centred on the origin
# Frames: the glb is in the game frame (x, y up, door toward -z); Blender
# imports it as (x, -z, y), so the door side is Blender +Y.
import bpy, json, math, os, sys
from mathutils import Vector

argv = sys.argv[sys.argv.index("--") + 1:]
GLB, OUT = argv[0], argv[1]
rest = argv[2:]
CLIP = {}
if "--clip" in rest:
    k = rest.index("--clip")
    CLIP = json.load(open(rest[k + 1]))
    del rest[k:k + 2]
ONLY = rest
os.makedirs(OUT, exist_ok=True)

bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=GLB)
sc = bpy.context.scene
meshes = [o for o in sc.objects if o.type == "MESH"]
sc.render.engine = "BLENDER_WORKBENCH"
sc.render.resolution_x = sc.render.resolution_y = 640
sc.display.shading.light = "FLAT"
sc.display.shading.color_type = "TEXTURE"
sc.display.shading.show_object_outline = False
sc.view_settings.view_transform = "Standard"
sc.world = bpy.data.worlds.new("w")
sc.world.color = (0.55, 0.62, 0.70)
sc.display.shading.background_type = "WORLD"
cam = bpy.data.objects.new("cam", bpy.data.cameras.new("cam"))
sc.collection.objects.link(cam)
cam.data.type = "ORTHO"
sc.camera = cam


def shoot(name, az, el, centre, scale, clip_start=0.1):
    a, e = math.radians(az), math.radians(el)
    d = Vector((math.sin(a) * math.cos(e), math.cos(a) * math.cos(e), math.sin(e)))
    dist = 14
    cam.location = centre + d * dist
    cam.rotation_euler = (-d).to_track_quat("-Z", "Y").to_euler()
    cam.data.ortho_scale = scale
    cam.data.clip_start = clip_start
    cam.data.clip_end = 60
    sc.render.filepath = os.path.join(OUT, name)
    bpy.ops.render.render(write_still=True)


for o in meshes:
    if ONLY and o.name not in ONLY:
        continue
    for p in meshes:
        p.hide_render = p is not o
    bb = [o.matrix_world @ Vector(c) for c in o.bound_box]
    lo = Vector((min(v.x for v in bb), min(v.y for v in bb), min(v.z for v in bb)))
    hi = Vector((max(v.x for v in bb), max(v.y for v in bb), max(v.z for v in bb)))
    c = (lo + hi) / 2
    big = max(hi.x - lo.x, hi.y - lo.y, (hi.z - lo.z) * 1.3)
    shoot(o.name + "_a.png", 28, 28, c, big * 1.15)
    cl = CLIP.get(o.name, {})
    cx = cl.get("cx", 0.0)
    # elevation: camera on +Y at height 0.9, level; clip_start cuts what is nearer than the plane
    dist = 14
    shoot(o.name + "_b.png", 0, 0, Vector((cx, 0, 0.9)), 2.8,
          clip_start=max(0.1, dist - cl["clip"]) if "clip" in cl else 0.1)
    shoot(o.name + "_c.png", 0, 90, Vector((0, 0, 0)), 4.0)
    print("RENDERED", o.name)
