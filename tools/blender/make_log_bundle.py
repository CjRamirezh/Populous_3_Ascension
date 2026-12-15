# The brave's carried wood: Meshy "Bound Timber Bundle" (284k tris) -> a ~500 tri
# game mesh with a baked albedo + normal map, as one GLB with the textures embedded.
#   Blender -b -P tools/blender/make_log_bundle.py [-- <fbx> <out.glb> [tex_px]]
# Method: voxel-remesh the scan (closes the bark's overhangs into a clean skin),
# collapse-decimate that to a few hundred triangles, smart-UV-project it, then bake
# the original's albedo and tangent normals onto it (selected-to-active, Cycles).
# Long axis stays along X, as Meshy made it; the game scales and orients it
# (render/UnitModels.gd, LOG_* constants). Our own asset: rule 3's exemption.
import bpy, sys, os, math

argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
SRC = argv[0] if len(argv) > 0 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../ascension/meshy/log_bundle_v1/Meshy_AI_Bound_Timber_Bundle_20261117_texture.fbx")
OUT = argv[1] if len(argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../ascension_data/models/log_bundle.glb")
TEX = int(argv[2]) if len(argv) > 2 else 512
TARGET_TRIS = int(os.environ.get("BUNDLE_TRIS", "500"))
VOXEL = float(os.environ.get("BUNDLE_VOXEL", "0.02"))
SRC_DIR = os.path.dirname(SRC)

bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.fbx(filepath=SRC)
hi = [o for o in bpy.data.objects if o.type == 'MESH'][0]
bpy.context.view_layer.objects.active = hi
hi.select_set(True)
bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
hi.name = "bundle_hi"
print("HI tris", len(hi.data.polygons), "dims", tuple(hi.dimensions))

# the source albedo from disk, so the bake never depends on what the FBX embedded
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
lo.name = "bundle_lo"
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
print("LO tris", len(lo.data.polygons))
bpy.ops.object.shade_smooth()

# UVs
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
lm = bpy.data.materials.new("log_bundle")
lm.use_nodes = True
lt = lm.node_tree
lo.data.materials.append(lm)
alb = bpy.data.images.new("log_bundle_albedo", TEX, TEX)
nrm = bpy.data.images.new("log_bundle_normal", TEX, TEX)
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

# the exported material: albedo + normal map, a matte surface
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
lo.name = "log_bundle"
bpy.ops.object.select_all(action='DESELECT')
lo.select_set(True)
bpy.context.view_layer.objects.active = lo
os.makedirs(os.path.dirname(os.path.abspath(OUT)), exist_ok=True)
bpy.ops.export_scene.gltf(filepath=os.path.abspath(OUT), export_format='GLB', use_selection=True,
                          export_image_format='JPEG', export_jpeg_quality=90, export_yup=True)
print("DONE", OUT, "tris", len(lo.data.polygons), "dims", tuple(lo.dimensions), "tex", TEX)
