# MESHY THUNDERBIRD TOTEM (OURS) - fit a Meshy-generated totem pole into EXACTLY
# the frame of the original worship totem (obj187), give it the original's wing
# keyframes (obj188/obj189) as shape keys, and ship it as the totem under the
# look key Settings.monument_model = "meshy" (beside the Meshy head and Vault).
# Our own asset (CLAUDE.md rule 3 scope: exempt); rerunning OVERWRITES the
# outputs. Blender 5.0.1:
#
#   /Applications/Blender.app/Contents/MacOS/Blender --background \
#       --python tools/blender/fit_meshy_totem.py
#
#   env MESHY_TOTEM_GLB=<path>   the Meshy download (default
#       ascension/meshy/totem_concept_v1/totem_meshy.glb in the MAIN checkout;
#       ~25 MB with 4K maps, not committed)
#   env MESHY_PREVIEW=<dir>      also render original | Meshy at four bearings
#                                and both keyframe poses
#
# Writes
#   ascension_data/models/monument_totem_meshy.glb   node "obj187", shape
#        keys "obj188"/"obj189", material "monument_totem_meshy" with the base
#        colour downscaled to ALBEDO_TEX and shipped as JPEG
#   ascension_data/models/monument_totem_meshy_normal.png   the Meshy
#        TANGENT-space normal map re-baked as an OBJECT-space map in the game
#        frame (render/model_ascension.gdshader's ASC_NORMAL_MAP path);
#        metallic/roughness are dropped (the model shader is the engine's)
#
# WHAT THE ORIGINAL ANIMATES (measured from obj187/188/189 by this script):
# obj189 IS the base pose, vertex for vertex (a zero morph), and obj188 moves
# exactly 12 of the 51 vertices: the two WING slabs (thin panels, z 0.03..0.12,
# 0.49 x 0.31 cells). Each wing is rotated RIGIDLY 90 degrees in the x-y plane
# about its inner top corner, the shoulder hinge at (+-0.175, 1.272): the
# outstretched T-pose (base / obj189) folds DOWN against the pole (obj188), the
# right wing clockwise seen from +z, the left one anticlockwise. The engine's
# loop is obj188 <-> obj189 over 9+9 steps, i.e. the wings flap up and down.
# Nothing else moves (no nod, no head motion, no global shift).
#
# THE FIT (game frame of tools/blender/export_reference.py: x mirrored,
# centred on the bbox, base y = 0, one unit = one cell):
#   1. Meshy's frame: Blender z up, the beaks toward -Y (checked below: the
#      lower head's beak is the model's most-forward point, as obj187's is at
#      z -0.332). Converted to the game frame (game = (x, z, -y)) and turned
#      180 degrees about the vertical so the faces look along game -z, where
#      obj187's beaks are (vertices 20-24 and 50, z down to -0.332). A pure
#      rotation: the totem is left/right symmetric, nothing is mirrored.
#   2. An axis-aligned per-axis map sends the Meshy bbox onto the original's
#      base-pose bbox: x +-0.663, y 0..1.968, z +-0.332.
#   3. THE WINGS are measured: the Meshy vertices beyond the body's side
#      (|x| > WING_X) inside the wing band. Each wing's hinge is its inner top
#      corner; the same rigid +-90 degree rotation, angle FITTED from the
#      original's twelve vertices, becomes the shape key obj188. obj189 is the
#      zero shape (the engine's loop names it).
import bpy, bmesh, math, os, subprocess, json, sys, tempfile
import numpy as np
from mathutils import Vector

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
SRC = os.environ.get("MESHY_TOTEM_GLB",
                     os.path.join(ROOT, "ascension/meshy/totem_concept_v1/totem_meshy.glb"))
if not os.path.exists(SRC):
    SRC = os.path.join(ROOT, "ascension", "meshy", "totem_concept_v1", "totem_meshy.glb")
OUT_GLB = os.path.join(ROOT, "ascension_data", "models", "monument_totem_meshy.glb")
OUT_NORMAL = os.path.join(ROOT, "ascension_data", "models", "monument_totem_meshy_normal.png")
MAT_NAME = "monument_totem_meshy"
PREVIEW = os.environ.get("MESHY_PREVIEW", "")
FRAMES = ["obj188", "obj189"]
ALBEDO_TEX = 2048
NORMAL_TEX = 1024
WING_X = 0.175          # the body's side (the original's hinge x); the Meshy wings start here


wd = tempfile.mkdtemp(prefix="meshy_totem_")
ref_json = os.path.join(wd, "totem.json")
subprocess.run(["python3", os.path.join(ROOT, "tools", "blender", "export_reference.py"),
                "--morph", ref_json, "obj187"] + FRAMES, check=True)
doc = json.load(open(ref_json))
RV = np.array(doc["verts"])
R_LO, R_HI = RV.min(axis=0), RV.max(axis=0)

# ------------------------------------------------------------------ what the original animates
moved = {}
for fr in FRAMES:
    F = np.array(doc["frames"][fr])
    moved[fr] = np.abs(F - RV).max(axis=1) > 1e-4
    print("ORIGINAL %s moves %d of %d vertices" % (fr, moved[fr].sum(), len(RV)))
wingv = moved["obj188"]
assert wingv.sum() == 12 and not moved["obj189"].any(), "the totem keyframes are not what this script decoded"
F188 = np.array(doc["frames"]["obj188"])
# rigid rotation of each wing in (x, y) about its hinge: pivot = the vertices that
# barely move (the inner top corner); the angle is the mean over the wing's others
ORIG_ROT = {}
for side in (1.0, -1.0):
    idx = np.where(wingv & (RV[:, 0] * side > 0))[0]
    d = np.linalg.norm((F188 - RV)[idx][:, :2], axis=1)
    piv_idx = idx[np.argsort(d)[:2]]
    pivot = RV[piv_idx][:, :2].mean(axis=0)
    ang = []
    for i in idx:
        a0 = RV[i, :2] - pivot
        a1 = F188[i, :2] - pivot
        if np.linalg.norm(a0) > 0.15:
            ang.append(math.degrees(math.atan2(a0[0] * a1[1] - a0[1] * a1[0], a0 @ a1)))
    ORIG_ROT[side] = (pivot, float(np.mean(ang)))
    print("ORIGINAL wing side %+d: hinge (%.3f, %.3f), rotation %.1f deg (spread %.1f), z %.3f..%.3f"
          % (side, pivot[0], pivot[1], np.mean(ang), np.ptp(ang), RV[idx, 2].min(), RV[idx, 2].max()))

# ------------------------------------------------------------------ import
bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
bpy.ops.import_scene.gltf(filepath=SRC)
meshes = [o for o in bpy.data.objects if o.type == "MESH"]
assert len(meshes) == 1, "expected one Meshy mesh, got %d" % len(meshes)
ob = meshes[0]
src_mat = ob.data.materials[0]
for o in list(bpy.data.objects):
    if o != ob:
        bpy.data.objects.remove(o)
ob.parent = None
ob.data.transform(ob.matrix_world.copy())
ob.matrix_world.identity()
ob.name = "obj187"
ob.data.name = "obj187"

# ------------------------------------------------------------------ fit
me = ob.data
co = np.empty(len(me.vertices) * 3)
me.vertices.foreach_get("co", co)
co = co.reshape(-1, 3)
g = np.stack([co[:, 0], co[:, 2], -co[:, 1]], axis=1)        # game frame
g[:, 0] *= -1.0                                              # 180 degrees about y
g[:, 2] *= -1.0
# FACING CHECK: the most forward (-z) vertices of the lower half must be the beak,
# as obj187's (z = min at y 0.5..0.67), and the wings must sit BEHIND the front
ylo, yhi = g[:, 1].min(), g[:, 1].max()
lower = g[:, 1] < ylo + 0.3 * (yhi - ylo)
print("FACING lower-half front z %.3f back z %.3f (original %.3f / %.3f)"
      % (g[lower, 2].min(), g[lower, 2].max(), R_LO[2], R_HI[2]))
assert g[lower, 2].min() < -0.3 and g[lower, 2].max() > 0.2, "beak is not toward game -z"
lo, hi = g.min(axis=0), g.max(axis=0)
scale = (R_HI - R_LO) / (hi - lo)
g = (g - lo) * scale + R_LO
print("MESHY_FIT scale (x, y, z) = %.4f %.4f %.4f" % tuple(scale))
me.vertices.foreach_set("co", np.stack([g[:, 0], -g[:, 2], g[:, 1]], axis=1).ravel())
me.update()

# ------------------------------------------------------------------ the wings
# wing slabs: vertices beyond the body's side, thin in z, in the band the
# original's wings occupy (RV y of the moved vertices, with a margin)
band_lo, band_hi = RV[wingv, 1].min() - 0.08, RV[wingv, 1].max() + 0.08
zlo, zhi = RV[wingv, 2].min() - 0.05, RV[wingv, 2].max() + 0.05
wing = (np.abs(g[:, 0]) > WING_X) & (g[:, 1] > band_lo) & (g[:, 1] < band_hi) \
    & (g[:, 2] > zlo) & (g[:, 2] < zhi)
print("MESHY wings: %d vertices; y %.3f..%.3f z %.3f..%.3f (original y %.3f..%.3f z %.3f..%.3f)"
      % (wing.sum(), g[wing, 1].min(), g[wing, 1].max(), g[wing, 2].min(), g[wing, 2].max(),
         RV[wingv, 1].min(), RV[wingv, 1].max(), RV[wingv, 2].min(), RV[wingv, 2].max()))
assert wing.sum() > 500

# ------------------------------------------------------------------ normal map: tangent -> game object space
scene.render.engine = "CYCLES"
scene.cycles.device = "CPU"
scene.cycles.samples = 16
scene.cycles.use_denoising = False
nt = src_mat.node_tree
bsdf = next(n for n in nt.nodes if n.type == "BSDF_PRINCIPLED")
nrm_im = bpy.data.images.new("meshy_normal_os", NORMAL_TEX, NORMAL_TEX, alpha=False, float_buffer=True)
nrm_im.colorspace_settings.name = "Non-Color"
tgt = nt.nodes.new("ShaderNodeTexImage")
tgt.image = nrm_im
nt.nodes.active = tgt
for o in scene.objects:
    o.select_set(False)
ob.select_set(True)
bpy.context.view_layer.objects.active = ob
# Blender (x, y, z) = game (x, -z, y), so game = (X, Z, -Y)
bpy.ops.object.bake(type="NORMAL", normal_space="OBJECT", normal_r="POS_X", normal_g="POS_Z",
                    normal_b="NEG_Y", margin=16, target="IMAGE_TEXTURES")
n8 = bpy.data.images.new(MAT_NAME + "_normal", NORMAL_TEX, NORMAL_TEX, alpha=False)
n8.colorspace_settings.name = "Non-Color"
px = np.empty(NORMAL_TEX * NORMAL_TEX * 4, np.float32)
nrm_im.pixels.foreach_get(px)
n8.pixels.foreach_set(px)
n8.filepath_raw = OUT_NORMAL
n8.file_format = "PNG"
n8.save()
nt.nodes.remove(tgt)
print("WROTE", OUT_NORMAL, os.path.getsize(OUT_NORMAL))

# ------------------------------------------------------------------ material: base colour only
base_im = next(n.image for n in nt.nodes
               if n.type == "TEX_IMAGE" and any(l.to_socket == bsdf.inputs["Base Color"]
                                                 for l in n.outputs["Color"].links))
alb = base_im.copy()
alb.name = MAT_NAME
alb.scale(ALBEDO_TEX, ALBEDO_TEX)
m = bpy.data.materials.new(MAT_NAME)
m.use_nodes = True
mnt = m.node_tree
mb = next(n for n in mnt.nodes if n.type == "BSDF_PRINCIPLED")
mb.inputs["Roughness"].default_value = 0.95
t = mnt.nodes.new("ShaderNodeTexImage")
t.image = alb
mnt.links.new(t.outputs["Color"], mb.inputs["Base Color"])
m.use_backface_culling = True
me.materials.clear()
me.materials.append(m)

# ------------------------------------------------------------------ the wing flap
# obj188: each wing rotated rigidly about its hinge (inner top corner) by the
# ORIGINAL's fitted angle; the hinge is the Meshy wing's own top edge at WING_X.
wing_top = g[wing, 1].max()


def posed(angle_by_side):
    P = g.copy()
    for side in (1.0, -1.0):
        w = wing & (np.sign(g[:, 0]) == side)
        a = math.radians(angle_by_side[side])
        piv = np.array([side * WING_X, wing_top])
        d = g[w][:, :2] - piv
        P[w, 0] = piv[0] + d[:, 0] * math.cos(a) - d[:, 1] * math.sin(a)
        P[w, 1] = piv[1] + d[:, 0] * math.sin(a) + d[:, 1] * math.cos(a)
    return P


ob.shape_key_add(name="Basis")
poses = {"obj188": posed({s: ORIG_ROT[s][1] for s in (1.0, -1.0)}), "obj189": g.copy()}
for fr in FRAMES:
    P = poses[fr]
    sk = ob.shape_key_add(name=fr)
    sk.data.foreach_set("co", np.stack([P[:, 0], -P[:, 2], P[:, 1]], axis=1).ravel())
    sk.value = 0.0
    F = np.array(doc["frames"][fr])
    print("MESHY_POSE %s bbox %s %s  original %s %s" % (fr, np.round(P.min(axis=0), 3), np.round(P.max(axis=0), 3),
                                                        np.round(F.min(axis=0), 3), np.round(F.max(axis=0), 3)))
ob.active_shape_key_index = 0
ntris = sum(len(p.vertices) - 2 for p in me.polygons)
print("MESHY_TOTEM tris=%d verts=%d bbox %s %s original %s %s" % (ntris, len(me.vertices),
      np.round(g.min(axis=0), 3), np.round(g.max(axis=0), 3), np.round(R_LO, 3), np.round(R_HI, 3)))

for o in scene.objects:
    o.select_set(False)
ob.select_set(True)
bpy.context.view_layer.objects.active = ob
bpy.ops.export_scene.gltf(filepath=OUT_GLB, use_selection=True, export_format="GLB",
                          export_yup=True, export_apply=False, export_texcoords=True,
                          export_normals=True, export_materials="EXPORT",
                          export_image_format="JPEG", export_jpeg_quality=90,
                          export_morph=True, export_morph_normal=False)
print("WROTE", OUT_GLB, os.path.getsize(OUT_GLB))

# ------------------------------------------------------------------ previews
if PREVIEW:
    os.makedirs(PREVIEW, exist_ok=True)
    tn_ = mnt.nodes.new("ShaderNodeTexImage")
    tn_.image = bpy.data.images.load(OUT_NORMAL)
    tn_.image.colorspace_settings.name = "Non-Color"
    sp = mnt.nodes.new("ShaderNodeSeparateColor")
    cb = mnt.nodes.new("ShaderNodeCombineColor")
    inv = mnt.nodes.new("ShaderNodeMath")
    inv.operation = "SUBTRACT"
    inv.inputs[0].default_value = 1.0
    mnt.links.new(tn_.outputs["Color"], sp.inputs[0])
    mnt.links.new(sp.outputs[0], cb.inputs[0])
    mnt.links.new(sp.outputs[2], inv.inputs[1])
    mnt.links.new(inv.outputs[0], cb.inputs[1])
    mnt.links.new(sp.outputs[1], cb.inputs[2])
    nm = mnt.nodes.new("ShaderNodeNormalMap")
    nm.space = "OBJECT"
    mnt.links.new(cb.outputs[0], nm.inputs["Color"])
    mnt.links.new(nm.outputs["Normal"], mb.inputs["Normal"])
    ref_glb = os.path.join(wd, "obj187.glb")
    subprocess.run(["python3", os.path.join(ROOT, "tools", "blender", "export_reference.py"),
                    "obj187", ref_glb], check=True, stdout=subprocess.DEVNULL)
    before = set(bpy.data.objects)
    bpy.ops.import_scene.gltf(filepath=ref_glb)
    refs = [o for o in bpy.data.objects if o not in before]
    scene.render.engine = "BLENDER_EEVEE"
    w = bpy.data.worlds.new("W")
    scene.world = w
    w.use_nodes = True
    w.node_tree.nodes["Background"].inputs["Color"].default_value = (0.35, 0.36, 0.42, 1)
    bpy.ops.object.light_add(type="SUN", rotation=(math.radians(50), 0, math.radians(35)))
    bpy.context.object.data.energy = 3.5
    bpy.ops.object.camera_add()
    cam = bpy.context.object
    scene.camera = cam
    cam.data.type = "ORTHO"
    hgt = 2.2
    scene.render.resolution_x, scene.render.resolution_y = 700, 700
    cam.data.ortho_scale = hgt * 1.05
    target = Vector((0, 0, hgt * 0.45))
    a_p = math.radians(14)
    cam.location = target + Vector((0, -math.cos(a_p), math.sin(a_p))) * 20
    cam.rotation_euler = (target - cam.location).to_track_quat("-Z", "Y").to_euler()
    keys = ob.data.shape_keys.key_blocks

    def spin(a):
        for o in refs:
            if o.parent is None:
                o.rotation_mode = "XYZ"
                o.rotation_euler = (o.rotation_euler.x, o.rotation_euler.y, a)
        ob.rotation_mode = "XYZ"
        ob.rotation_euler = (0, 0, a)

    for yaw in (0, 45, 90, 180):
        spin(math.radians(yaw))
        for which in ("ref", "meshy"):
            ob.hide_render = which == "ref"
            for o in refs:
                o.hide_render = which == "meshy"
            scene.render.filepath = os.path.join(PREVIEW, "obj187_%03d_%s.png" % (yaw, which))
            bpy.ops.render.render(write_still=True)
    spin(0)
    for k2 in keys[1:]:
        k2.value = 0.0
    keys["obj188"].value = 1.0
    ob.hide_render = False
    for o in refs:
        o.hide_render = True
    scene.render.filepath = os.path.join(PREVIEW, "obj187_pose_obj188_meshy.png")
    bpy.ops.render.render(write_still=True)
    keys["obj188"].value = 0.0
print("MESHY_TOTEM_OK")
