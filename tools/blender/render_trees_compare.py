# TREES COMPARE (OURS) - renders the original | current Meshy | new Meshy | (NEW2: doubled budget) model of
# each tree with ONE camera and ONE light, for docs/ascension/trees_v3_compare.jpg
# (tools/trees_compare_sheet.py lays the tiles out). Blender 5.0.1:
#
#   CUR=<current trees_meshy.glb> NEW=<new trees_meshy.glb> [NEW2=<doubled>] OUT=<dir> \
#   [TREES=obj013,...] [VIEWS=45,225] blender -b -P tools/blender/render_trees_compare.py
#
# Writes <OUT>/<obj>_<orig|cur|new>_<azimuth>.png, 400^2. Albedo only (no
# object-space normal map: Blender cannot read ours), texels point-sampled like
# the panels of render_meshy_panels.py, every face double-sided.
import bpy, math, os
from mathutils import Vector

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
OUT = os.environ["OUT"]
SRC = {"orig": lambda n: os.path.join(ROOT, "ascension", "reference", n + ".glb"),
       "cur": lambda n: os.environ["CUR"], "new": lambda n: os.environ["NEW"]}
if os.environ.get("NEW2"):      # the doubled-budget variant, a fourth column
    SRC["new2"] = lambda n: os.environ["NEW2"]
ALL = ["obj013", "obj014", "obj015", "obj060", "obj061", "obj062", "obj063", "obj064",
       "obj065", "obj066", "obj067", "obj068", "obj069", "obj070", "obj071"]
names = [t.strip() for t in os.environ.get("TREES", ",".join(ALL)).split(",") if t.strip()]
views = [int(v) for v in os.environ.get("VIEWS", "45,225").split(",")]
os.makedirs(OUT, exist_ok=True)
R = 400


def setup(scene):
    scene.render.engine = "CYCLES"
    scene.cycles.samples = 16
    scene.cycles.use_denoising = True
    try:
        cp = bpy.context.preferences.addons["cycles"].preferences
        cp.compute_device_type = "METAL"
        cp.get_devices()
        for d in cp.devices:
            d.use = d.type == "METAL"
        scene.cycles.device = "GPU"
    except Exception:
        pass
    scene.render.resolution_x = scene.render.resolution_y = R
    scene.render.image_settings.file_format = "PNG"
    scene.view_settings.view_transform = "Standard"
    w = bpy.data.worlds.new("even")
    scene.world = w
    w.use_nodes = True
    nt = w.node_tree
    bg = next(n for n in nt.nodes if n.type == "BACKGROUND")
    bg.inputs["Color"].default_value = (1, 1, 1, 1)
    lp = nt.nodes.new("ShaderNodeLightPath")
    grey = nt.nodes.new("ShaderNodeBackground")
    grey.inputs["Color"].default_value = (0.4678, 0.4851, 0.5089, 1)
    mix = nt.nodes.new("ShaderNodeMixShader")
    out = next(n for n in nt.nodes if n.type == "OUTPUT_WORLD")
    nt.links.new(lp.outputs["Is Camera Ray"], mix.inputs[0])
    nt.links.new(bg.outputs[0], mix.inputs[1])
    nt.links.new(grey.outputs[0], mix.inputs[2])
    nt.links.new(mix.outputs[0], out.inputs["Surface"])


def load(path, keep):
    bpy.ops.import_scene.gltf(filepath=path)
    obs = [o for o in bpy.context.scene.objects if o.type == "MESH"]
    out = []
    for o in obs:
        if keep is not None and not o.name.startswith(keep):
            bpy.data.objects.remove(o, do_unlink=True)
            continue
        if o.data.has_custom_normals:
            bpy.context.view_layer.objects.active = o
            bpy.ops.mesh.customdata_custom_splitnormals_clear()
        for m in o.data.materials:
            if m and m.use_nodes:
                m.use_backface_culling = False
                for n in m.node_tree.nodes:
                    if n.type == "TEX_IMAGE":
                        n.interpolation = "Closest"
                b = next((n for n in m.node_tree.nodes if n.type == "BSDF_PRINCIPLED"), None)
                if b:
                    for l in list(b.inputs["Alpha"].links):
                        m.node_tree.links.remove(l)
                    b.inputs["Alpha"].default_value = 1.0
        out.append(o)
    return out


for name in names:
    for kind, fn in SRC.items():
        bpy.ops.wm.read_factory_settings(use_empty=True)
        scene = bpy.context.scene
        setup(scene)
        obs = load(fn(name), None if kind == "orig" else name)
        # one framing for all three kinds: the original's height / width
        ref_h, ref_w = 2.0, 2.0
        lo = Vector((1e9,) * 3); hi = Vector((-1e9,) * 3)
        for o in obs:
            for c in o.bound_box:
                w = o.matrix_world @ Vector(c)
                lo = Vector(map(min, lo, w)); hi = Vector(map(max, hi, w))
        centre = Vector((0, 0, 0.5 * ref_h * 0.5 + 0.0))
        bpy.ops.object.light_add(type="SUN")
        sun = bpy.context.object
        sun.data.energy = 0.6
        sun.data.angle = math.radians(30)
        bpy.ops.object.camera_add()
        cam = bpy.context.object
        scene.camera = cam
        cam.data.type = "ORTHO"
        cam.data.ortho_scale = 2.3
        centre = Vector((0, 0, 0.85))
        for az in views:
            a, e = math.radians(az), math.radians(20)
            d = Vector((math.cos(a) * math.cos(e), math.sin(a) * math.cos(e), math.sin(e)))
            cam.location = centre + d * 8
            cam.rotation_euler = (-d).to_track_quat("-Z", "Y").to_euler()
            sun.rotation_euler = (-(d + Vector((0.3, 0.0, 0.8)))).to_track_quat("-Z", "Y").to_euler()
            scene.render.filepath = os.path.join(OUT, "%s_%s_%d.png" % (name, kind, az))
            bpy.ops.render.render(write_still=True)
print("TREES_COMPARE_OK")
