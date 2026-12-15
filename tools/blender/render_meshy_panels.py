# ASCENSION MESHY PANELS (OURS) - the reference panels of an ORIGINAL model
# that a per-tribe Meshy generation is made from (multi-image to 3D): Meshy's
# four upload slots (Main, Left, Back, Right) plus six extra angles, on the flat
# grey the panel sets in ascension/meshy/tribe_building_refs/<building>_panels/
# use. Blender 5.0.1:
#
#   /Applications/Blender.app/Contents/MacOS/Blender --background \
#       --python tools/blender/render_meshy_panels.py -- obj125 <out_dir>
#
# Reads ascension/reference/<model>.glb (tools/blender/export_reference.py;
# written here if missing). Writes <out_dir>/1_main.png 2_left.png 3_back.png
# 4_right.png v_front_left.png v_front_right.png v_back_left.png
# v_back_right.png v_high.png v_top.png, 1024^2 each. tools/meshy_panel_sheet.py
# then lays out strip.png and the labelled sheet.jpg.
#
# CAMERA: orthographic at 20 degrees above the horizon (55 for v_high, straight
# down for v_top), one framing for all ten; Cycles, soft sun + white world,
# texels point-sampled, every face opaque, default specular.
#
# FRAME: the reference is in the game frame (front = the door side, game -z),
# which glTF import puts at Blender +Y. "Left" is the BUILDING's left as it
# faces you, so the camera stands on the viewer's right of the front view
# (Blender -X) and the front shows at the left of the image - as Meshy's Left
# slot expects and as the existing panel sets have it.
import bpy, math, os, sys, subprocess
from mathutils import Vector

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
NAME = argv[0]
OUT = os.path.abspath(argv[1])
os.makedirs(OUT, exist_ok=True)
ref = os.path.join(ROOT, "ascension", "reference", NAME + ".glb")
if not os.path.exists(ref):
    subprocess.run(["python3", os.path.join(ROOT, "tools", "blender", "export_reference.py"), NAME, ref], check=True)

bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
bpy.ops.import_scene.gltf(filepath=ref)
obs = [o for o in scene.objects if o.type == "MESH"]
# The reference's faces are one-sided and its glTF normals point along their
# winding, so a face seen from BEHIND (a roof's underside, the inside of a
# ring wall) was shaded against a normal facing away from the camera and came
# out solid black. Without the custom normals Cycles uses the geometric one,
# which it flips toward the viewer: both sides are lit.
for o in obs:
    if o.data.has_custom_normals:
        bpy.context.view_layer.objects.active = o
        bpy.ops.mesh.customdata_custom_splitnormals_clear()
for o in obs:
    for m in o.data.materials:
        if m is None or not m.use_nodes:
            continue
        for n in m.node_tree.nodes:
            if n.type == "TEX_IMAGE":
                n.interpolation = "Closest"
        bsdf = next((n for n in m.node_tree.nodes if n.type == "BSDF_PRINCIPLED"), None)
        m.use_backface_culling = False
        # EVERY face opaque, keyed ones included (fences, banners, fire panels:
        # their key texels are near-black), with Blender's default specular and
        # roughness left as imported - the white world's reflection lifts those
        # black texels to the dark grey the existing panel sets show. A fence
        # drawn with its holes reads as holes to an image-to-3D model.
        if bsdf is not None:
            for l in list(bsdf.inputs["Alpha"].links):
                m.node_tree.links.remove(l)
            bsdf.inputs["Alpha"].default_value = 1.0
lo = Vector((1e9,) * 3)
hi = Vector((-1e9,) * 3)
for o in obs:
    for c in o.bound_box:
        w = o.matrix_world @ Vector(c)
        lo = Vector(map(min, lo, w))
        hi = Vector(map(max, hi, w))
centre = (lo + hi) / 2
radius = (hi - lo).length / 2

scene.render.engine = "CYCLES"
# 16 samples + denoising: these are flat-lit low-poly models, and 64 gave the
# same picture at four times the cost.
scene.cycles.samples = 16
scene.cycles.use_denoising = True
# The GPU through Metal (Apple Silicon's built-in GPU); Blender run from the
# command line otherwise renders on the CPU. Falls back to the CPU if no Metal
# device is found.
try:
    cp = bpy.context.preferences.addons["cycles"].preferences
    cp.compute_device_type = "METAL"
    cp.get_devices()
    gpus = [d for d in cp.devices if d.type == "METAL"]
    for d in cp.devices:
        d.use = d.type == "METAL"
    if gpus:
        scene.cycles.device = "GPU"
    print("MESHY_PANELS_DEVICE", scene.cycles.device, [d.name for d in gpus])
except Exception as e:                      # no Metal: stay on the CPU
    print("MESHY_PANELS_DEVICE CPU", e)
scene.render.film_transparent = False
scene.render.resolution_x = scene.render.resolution_y = 1024
scene.render.image_settings.file_format = "PNG"
scene.render.image_settings.color_mode = "RGB"
scene.view_settings.view_transform = "Standard"
world = bpy.data.worlds.new("even")
scene.world = world
world.use_nodes = True
nt = world.node_tree
bg = next(n for n in nt.nodes if n.type == "BACKGROUND")
bg.inputs["Color"].default_value = (1, 1, 1, 1)
bg.inputs["Strength"].default_value = 1.0
# The camera sees a flat grey (182,185,189 in sRGB, the existing panels'),
# while the model is still lit by the white world.
lp = nt.nodes.new("ShaderNodeLightPath")
grey = nt.nodes.new("ShaderNodeBackground")
grey.inputs["Color"].default_value = (0.4678, 0.4851, 0.5089, 1)    # sRGB 182,185,189 -> linear
mix = nt.nodes.new("ShaderNodeMixShader")
out = next(n for n in nt.nodes if n.type == "OUTPUT_WORLD")
nt.links.new(lp.outputs["Is Camera Ray"], mix.inputs[0])
nt.links.new(bg.outputs[0], mix.inputs[1])
nt.links.new(grey.outputs[0], mix.inputs[2])
nt.links.new(mix.outputs[0], out.inputs["Surface"])

bpy.ops.object.light_add(type="SUN")
sun = bpy.context.object
sun.data.energy = 0.6
sun.data.angle = math.radians(30)
bpy.ops.object.camera_add()
cam = bpy.context.object
scene.camera = cam
# Orthographic, ONE scale for every view (the model the same size in all ten,
# as Meshy's multi-view input wants): the plan's diagonal x 0.92 is the
# existing sets' framing (a 3.9-cell-wide building fills ~80% of the frame).
cam.data.type = "ORTHO"
_plan = math.hypot(hi.x - lo.x, hi.y - lo.y)
# ...or, for a TALL model (a guard tower), its height as seen from 20 degrees
# up plus 15% margin, whichever is larger
_tall = ((hi.z - lo.z) * math.cos(math.radians(20)) + _plan * math.sin(math.radians(20))) * 1.15
cam.data.ortho_scale = max(_plan * 0.92, _tall)
dist = radius * 4

# name -> (azimuth in Blender degrees, 90 = +Y = the front; elevation)
VIEWS = {
    "1_main": (90, 20), "2_left": (180, 20), "3_back": (270, 20), "4_right": (0, 20),
    "v_front_left": (135, 20), "v_front_right": (45, 20),
    "v_back_left": (225, 20), "v_back_right": (315, 20),
    "v_high": (90, 55), "v_top": (90, 89.9),
}
for name, (az, el) in VIEWS.items():
    a, e = math.radians(az), math.radians(el)
    d = Vector((math.cos(a) * math.cos(e), math.sin(a) * math.cos(e), math.sin(e)))
    cam.location = centre + d * dist
    cam.rotation_euler = (-d).to_track_quat("-Z", "Y").to_euler()
    sun.rotation_euler = (-(d + Vector((0.3, 0.0, 0.8)))).to_track_quat("-Z", "Y").to_euler()
    scene.render.filepath = os.path.join(OUT, name + ".png")
    bpy.ops.render.render(write_still=True)
print("MESHY_PANELS_OK", NAME, OUT)
