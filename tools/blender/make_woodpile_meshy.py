# The Ascension WOOD PILE: Meshy "Flat Wood Bundle" (one bound row of four logs,
# 233k tris) -> a ~400 tri game row with a baked albedo + normal map, then two
# fullness stages built by STACKING copies of that row, each layer turned 90 degrees
# from the one below it (a log-cabin crib):
#   woodpile_s0  1 layer   (up to 50 wood)
#   woodpile_s1  2 layers  (a full 100-wood pile)
# One glb, one material (albedo + normal, embedded), +Y up, 1 unit = 1 cell,
# origin at the centre of the base on the ground. Main lays more piles on one cell
# side by side and then stacks them, with the layer pitch read off the two stages.
#   Blender -b -P tools/blender/make_woodpile_meshy.py [-- <fbx> <out.glb> [tex_px]]
# Method as make_log_bundle.py: voxel remesh, collapse-decimate, smart UV, bake the
# source albedo and tangent normals (selected-to-active, Cycles). Our own asset:
# rule 3's exemption.
import bpy, sys, os, math, random

argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
HERE = os.path.dirname(os.path.abspath(__file__))
SRC = argv[0] if len(argv) > 0 else os.path.join(HERE, "../../ascension/meshy/flat_wood_bundle_v1/Meshy_AI_Flat_Wood_Bundle_20261122_texture.fbx")
OUT = argv[1] if len(argv) > 1 else os.path.join(HERE, "../../ascension_data/models/woodpile.glb")
TEX = int(argv[2]) if len(argv) > 2 else 512
TARGET_TRIS = int(os.environ.get("PILE_TRIS", "400"))
VOXEL = float(os.environ.get("PILE_VOXEL", "0.025"))
SIDE = float(os.environ.get("PILE_SIDE", "0.42"))        # the row's footprint, cells
PITCH_K = float(os.environ.get("PILE_PITCH", "0.90"))    # layer pitch / row height
SRC_DIR = os.path.dirname(os.path.abspath(SRC))

bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.fbx(filepath=SRC)
hi = [o for o in bpy.data.objects if o.type == 'MESH'][0]
bpy.context.view_layer.objects.active = hi
hi.select_set(True)
bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
hi.name = "pile_hi"
print("HI tris", len(hi.data.polygons), "dims", tuple(hi.dimensions))

mat = hi.data.materials[0]
alb_path = [f for f in os.listdir(SRC_DIR) if f.endswith("_texture.png")]
nt = mat.node_tree
bsdf = next(n for n in nt.nodes if n.type == 'BSDF_PRINCIPLED')
if alb_path:
    img = bpy.data.images.load(os.path.join(SRC_DIR, alb_path[0]))
    tn = nt.nodes.new("ShaderNodeTexImage")
    tn.image = img
    nt.links.new(tn.outputs["Color"], bsdf.inputs["Base Color"])

# --- low poly ---------------------------------------------------------------
lo = hi.copy()
lo.data = hi.data.copy()
lo.name = "pile_lo"
bpy.context.collection.objects.link(lo)
lo.data.materials.clear()
for o in bpy.context.selected_objects:
    o.select_set(False)
bpy.context.view_layer.objects.active = lo
lo.select_set(True)
lo.data.remesh_voxel_size = VOXEL
bpy.ops.object.voxel_remesh()
print("after voxel", len(lo.data.polygons))
bpy.ops.object.mode_set(mode='EDIT')
bpy.ops.mesh.select_all(action='SELECT')
bpy.ops.mesh.quads_convert_to_tris()
bpy.ops.object.mode_set(mode='OBJECT')
md = lo.modifiers.new("dec", 'DECIMATE')
md.decimate_type = 'COLLAPSE'
md.ratio = min(1.0, TARGET_TRIS / max(1, len(lo.data.polygons)))
md.use_collapse_triangulate = True
bpy.ops.object.modifier_apply(modifier="dec")
ROW_TRIS = len(lo.data.polygons)
print("LO tris", ROW_TRIS)
bpy.ops.object.shade_smooth()

bpy.ops.object.mode_set(mode='EDIT')
bpy.ops.mesh.select_all(action='SELECT')
bpy.ops.uv.smart_project(angle_limit=math.radians(66), island_margin=0.012)
bpy.ops.object.mode_set(mode='OBJECT')

# --- bake -------------------------------------------------------------------
sc = bpy.context.scene
sc.render.engine = 'CYCLES'
sc.cycles.device = 'CPU'
sc.cycles.samples = 8
sc.cycles.use_denoising = False
lm = bpy.data.materials.new("woodpile")
lm.use_nodes = True
lt = lm.node_tree
lo.data.materials.append(lm)
alb = bpy.data.images.new("woodpile_albedo", TEX, TEX)
nrm = bpy.data.images.new("woodpile_normal", TEX, TEX)
nrm.colorspace_settings.name = 'Non-Color'
node = lt.nodes.new("ShaderNodeTexImage")


def bake(kind, image):
    node.image = image
    lt.nodes.active = node
    for o in bpy.context.selected_objects:
        o.select_set(False)
    hi.select_set(True)
    lo.select_set(True)
    bpy.context.view_layer.objects.active = lo
    kw = dict(type=kind, use_selected_to_active=True, cage_extrusion=0.04, max_ray_distance=0.12,
              margin=8, margin_type='EXTEND')
    if kind == 'DIFFUSE':
        kw["pass_filter"] = {'COLOR'}
    bpy.ops.object.bake(**kw)


bake('DIFFUSE', alb)
bake('NORMAL', nrm)

for n in list(lt.nodes):
    lt.nodes.remove(n)
out = lt.nodes.new("ShaderNodeOutputMaterial")
b = lt.nodes.new("ShaderNodeBsdfPrincipled")
b.inputs["Roughness"].default_value = 0.9
b.inputs["Metallic"].default_value = 0.0
ta = lt.nodes.new("ShaderNodeTexImage"); ta.image = alb
tnm = lt.nodes.new("ShaderNodeTexImage"); tnm.image = nrm
nm = lt.nodes.new("ShaderNodeNormalMap")
lt.links.new(ta.outputs["Color"], b.inputs["Base Color"])
lt.links.new(tnm.outputs["Color"], nm.inputs["Color"])
lt.links.new(nm.outputs["Normal"], b.inputs["Normal"])
lt.links.new(b.outputs["BSDF"], out.inputs["Surface"])
bpy.data.objects.remove(hi)

# --- size and seat the row: SIDE cells across, centred, base on z = 0 ---------
bpy.ops.object.select_all(action='DESELECT')
lo.select_set(True)
bpy.context.view_layer.objects.active = lo
k = SIDE / max(lo.dimensions.x, lo.dimensions.y)
lo.scale = (k, k, k)
bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
vs = [lo.matrix_world @ v.co for v in lo.data.vertices]
cx = (min(v.x for v in vs) + max(v.x for v in vs)) / 2
cy = (min(v.y for v in vs) + max(v.y for v in vs)) / 2
zmin = min(v.z for v in vs)
height = max(v.z for v in vs) - zmin
for v in lo.data.vertices:
    v.co.x -= cx
    v.co.y -= cy
    v.co.z -= zmin
PITCH = height * PITCH_K
print("ROW side", SIDE, "height", height, "pitch", PITCH)

# --- the three stages: stacked rows, each turned 90 degrees from the last ------
rng = random.Random(11)
JIT = [(0.0, 0.0, 0.0), (1.4, 0.006, -0.005)]
names = ["woodpile_s0", "woodpile_s1"]
stage_objs = []
for si, nm_ in enumerate(names):
    layers = []
    for i in range(si + 1):
        o = lo.copy()
        o.data = lo.data.copy()
        bpy.context.collection.objects.link(o)
        jr, jx, jy = JIT[i]
        o.rotation_euler = (0, 0, math.radians(90 * (i % 2) + jr))
        o.location = (jx, jy, i * PITCH)
        layers.append(o)
    bpy.ops.object.select_all(action='DESELECT')
    for o in layers:
        o.select_set(True)
    bpy.context.view_layer.objects.active = layers[0]
    bpy.ops.object.join()
    j = bpy.context.view_layer.objects.active
    j.name = nm_
    j.data.name = nm_
    j["layer_pitch"] = PITCH
    stage_objs.append(j)
bpy.data.objects.remove(lo)

bpy.ops.object.select_all(action='DESELECT')
for o in stage_objs:
    o.select_set(True)
bpy.context.view_layer.objects.active = stage_objs[0]
os.makedirs(os.path.dirname(os.path.abspath(OUT)), exist_ok=True)
bpy.ops.export_scene.gltf(filepath=os.path.abspath(OUT), export_format='GLB', use_selection=True,
                          export_image_format='JPEG', export_jpeg_quality=90, export_yup=True,
                          export_extras=True)
print("DONE", OUT, "row tris", ROW_TRIS, "stages", [len(o.data.polygons) for o in stage_objs],
      "pitch", PITCH, "tex", TEX)
