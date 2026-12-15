# Clean reference shots of an ORIGINAL model for an image-to-3D tool (Meshy):
# 1024x1024, transparent background, soft even light, nearest-pixel texture
# sampling, no ground plane, orthographic, the model framed the same in every
# view. Blender 5.0.1:
#
#   /Applications/Blender.app/Contents/MacOS/Blender --background \
#       --python tools/blender/render_meshy_refs.py -- obj082 ascension/previews/meshy_obj082
#
# Reads ascension/reference/<model>.glb (tools/blender/export_reference.py).
# Views: front (the face, game -z = Blender +Y), right, back, left, and a
# front-right three-quarter, all from 8 degrees above the horizon.
import bpy, math, os, sys
from mathutils import Vector

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
NAME = argv[0] if argv else "obj082"
OUT = os.path.join(ROOT, argv[1] if len(argv) > 1 else "ascension/previews/meshy_" + NAME)
os.makedirs(OUT, exist_ok=True)

bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
bpy.ops.import_scene.gltf(filepath=os.path.join(ROOT, "ascension", "reference", NAME + ".glb"))
obs = [o for o in scene.objects if o.type == "MESH"]
for o in obs:
    for m in o.data.materials:
        if m is None or not m.use_nodes:
            continue
        for n in m.node_tree.nodes:
            if n.type == "TEX_IMAGE":
                n.interpolation = "Closest"
        bsdf = next((n for n in m.node_tree.nodes if n.type == "BSDF_PRINCIPLED"), None)
        if bsdf is not None:
            bsdf.inputs["Roughness"].default_value = 1.0
            bsdf.inputs["Specular IOR Level"].default_value = 0.0
        m.use_backface_culling = False
lo = Vector((1e9,) * 3)
hi = Vector((-1e9,) * 3)
for o in obs:
    for c in o.bound_box:
        w = o.matrix_world @ Vector(c)
        lo = Vector(map(min, lo, w))
        hi = Vector(map(max, hi, w))
centre = (lo + hi) / 2
size = max(hi - lo)

scene.render.engine = "CYCLES"
scene.cycles.samples = 64
scene.cycles.use_denoising = True
scene.render.film_transparent = True
scene.render.resolution_x = scene.render.resolution_y = 1024
scene.render.image_settings.file_format = "PNG"
scene.render.image_settings.color_mode = "RGBA"
scene.view_settings.view_transform = "Standard"
w = bpy.data.worlds.new("even")
scene.world = w
w.use_nodes = True
bg = next(n for n in w.node_tree.nodes if n.type == "BACKGROUND")
bg.inputs["Color"].default_value = (1, 1, 1, 1)
bg.inputs["Strength"].default_value = 1.0
# a weak key from the camera side keeps the planes readable without hard shadow
bpy.ops.object.light_add(type="SUN", rotation=(math.radians(40), 0, math.radians(20)))
sun = bpy.context.object
sun.data.energy = 0.6
sun.data.angle = math.radians(30)
bpy.ops.object.camera_add()
cam = bpy.context.object
scene.camera = cam
cam.data.type = "ORTHO"
cam.data.ortho_scale = size * 1.12
VIEWS = {"front": 90, "right": 0, "back": 270, "left": 180, "three_quarter": 55}
for name, az in VIEWS.items():
    a = math.radians(az)
    el = math.radians(8)
    d = Vector((math.cos(a) * math.cos(el), math.sin(a) * math.cos(el), math.sin(el)))
    cam.location = centre + d * size * 4
    cam.rotation_euler = (-d).to_track_quat("-Z", "Y").to_euler()
    sun.rotation_euler = (-(d + Vector((0.3, 0.0, 0.8)))).to_track_quat("-Z", "Y").to_euler()
    scene.render.filepath = os.path.join(OUT, "%s_%s.png" % (NAME, name))
    bpy.ops.render.render(write_still=True)
print("MESHY_REFS_OK", OUT)
