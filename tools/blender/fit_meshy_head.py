# THE STONE HEAD (OURS) - fit the Meshy "ancient stone sentinel" into EXACTLY
# the frame of the original nodding head (obj082), give it the original's nod
# keyframes as shape keys, and ship it as THE Ascension stone head
# (Settings.monument_model "ascension" and "meshy" both draw it). Our own
# asset (CLAUDE.md rule 3 scope: exempt); rerunning OVERWRITES the outputs.
# Blender 5.0.1:
#
#   MESHY_HEAD_GLB=<path> /Applications/Blender.app/Contents/MacOS/Blender \
#       --background --python tools/blender/fit_meshy_head.py
#
#   env MESHY_HEAD_GLB=<path>   the Meshy download (default
#       ascension/meshy/stonehead_sentinel_v1/
#       Meshy_AI_Ancient_Stone_Sentine_1103182921_texture.glb, relative to
#       the repo; 14 MB, gitignored like every raw Meshy glb). The mesh is
#       one solid in Blender's frame, z up, face toward -Y: a tapering
#       pillar, a narrow waist, then the head block (cheeks, brow, nose) and
#       a stepped crown. It needs no per-model parameters: its waist falls at
#       0.25 of its height, which the fit maps to y 0.73, inside obj082's
#       neck gap (GAP_Y 0.767). The CUT is at MESHY_CUT_Y (default 0.69), under
#       the sentinel's chin, which hangs below obj082's gap.
#   env MESHY_HINGE=original|neck   what the nod turns about (default
#       original, see step 5)
#   env MESHY_PREVIEW=<dir>     also render original | new at four bearings
#                               and both keyframe poses
#
# Writes
#   ascension_data/models/monument_head_sentinel.glb   node "obj082",
#        shape keys "obj083"/"obj084", material "monument_head_sentinel" with
#        the base colour downscaled to ALBEDO_TEX and shipped as JPEG
#   ascension_data/models/monument_head_sentinel_normal.png   the
#        Meshy TANGENT-space normal map re-baked as an OBJECT-space map in the
#        game frame (render/model_ascension.gdshader's ASC_NORMAL_MAP path:
#        n = MODEL_MATRIX * (2 tex - 1)); metallic/roughness are dropped (the
#        model shader is the engine's unlit-style shade)
#
# THE FIT (all in the game frame of tools/blender/export_reference.py: x
# mirrored, centred on the bbox, base y = 0, one unit = one cell):
#   1. Meshy's frame: Blender z up, centred on the origin, face toward -Y.
#      Converted to the game frame (game = (x, z, -y)), then turned 180 degrees
#      about the vertical so the face looks along game -z, where obj082's nose
#      slab sits (its vertices 40-47, z down to -0.474).
#   2. An axis-aligned per-axis affine map sends the Meshy bbox onto the
#      original's base-pose bbox: same footprint, same height. (The three
#      scales differ by < 8%; the concept was drawn from renders of obj082.)
#   3. HEAD vs PILLAR: the head is everything above the neck gap, decided per
#      welded connected component by its lowest point (a component that
#      crosses the gap is split per vertex at the gap height).
#   4. THE CUT: the welded mesh is cut at the neck gap (y 0.767) and both cut
#      faces capped (tools/blender/rigid_head.py split_and_cap), so the head is
#      a separate solid resting on the neck stem.
#   5. THE NOD, RIGID, ABOUT THE ORIGINAL'S OWN HINGE: shape keys obj083 /
#      obj084 turn the head (and nothing else) by the original keyframes' own
#      rigid motion, angle AND hinge (rigid_head.nod_rigid: +25.49 deg about
#      (y 1.301, z 0.005) and -6.93 deg about (y 1.275, z -0.058): a point in
#      the lower middle of the head block, not at the neck). The head's bounds
#      then land within 0.03 cell of obj082's in both poses (turning about the
#      neck stem instead misses by 0.16). MESHY_HINGE=neck selects the old
#      see-saw about the stem's centre. The pillar never moves; the head's
#      underside swings clear of the cap on the stem, which the caps cover.
import bpy, bmesh, math, os, subprocess, json, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rigid_head
import numpy as np
from mathutils import Vector

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
SRC = os.environ.get("MESHY_HEAD_GLB",
                     os.path.join(ROOT, "ascension", "meshy", "stonehead_sentinel_v1",
                                  "Meshy_AI_Ancient_Stone_Sentine_1103182921_texture.glb"))
OUT_GLB = os.path.join(ROOT, "ascension_data", "models", "monument_head_sentinel.glb")
OUT_NORMAL = os.path.join(ROOT, "ascension_data", "models", "monument_head_sentinel_normal.png")
MAT_NAME = "monument_head_sentinel"
PREVIEW = os.environ.get("MESHY_PREVIEW", "")
FRAMES = ["obj083", "obj084"]
ALBEDO_TEX = 2048
NORMAL_TEX = 1024
GAP_Y = 0.767          # middle of obj082's neck gap (pillar top 0.742, head bottom 0.792)
# Where the MESHY mesh is cut into head and pillar (env MESHY_CUT_Y). Not
# obj082's gap: the sentinel's chin slab hangs on the face side from y 0.70 to
# 0.78 in the fitted frame (its front strip, z -0.29..-0.23, below the head
# block at 0.80), so a cut at 0.767 left the bottom of the chin on the pillar
# and read as a mouth under the head. 0.69 is just under the chin, above the
# pillar's own top (x +-0.31, z -0.22..+0.29 at 0.675). The nod's hinge stays
# the original's (step 5); only the seam moves.
CUT_Y = float(os.environ.get("MESHY_CUT_Y", "0.69"))
# The pillar's top is extruded up as a STEM inside the head, so no pose of the
# nod opens a gap with a visible flat cap (env MESHY_STEM, game units; 0 = the
# old flat cap). The raised pose lifts the head's front underside ~0.14 cell
# and the original does the same; the stem fills it. ESTIMATED by eye.
STEM_H = float(os.environ.get("MESHY_STEM", "0.28"))
STEM_INSET = float(os.environ.get("MESHY_STEM_INSET", "0.9"))


def B(p):
    return Vector((p[0], -p[2], p[1]))


def G(v):
    return Vector((v[0], v[2], -v[1]))


def nod_maps(doc, frames):
    """per keyframe: the 3x3 affine map (y, z, 1) -> (y', z') of the head
    (the same fit as make_monuments_ascension.nod_maps)."""
    V = np.array(doc["verts"])
    head = V[:, 1] > 0.75
    A = np.c_[V[head][:, 1:], np.ones(head.sum())]
    out = []
    for fr in frames:
        Q = np.array(doc["frames"][fr])[head][:, 1:]
        M, _, _, _ = np.linalg.lstsq(A, Q, rcond=None)
        print("NOD %s residual %.4f" % (fr, np.abs(A @ M - Q).max()))
        out.append(M)
    return out


import tempfile
wd = tempfile.mkdtemp(prefix="meshy_head_")
ref_json = os.path.join(wd, "mon_obj082.json")
subprocess.run(["python3", os.path.join(ROOT, "tools", "blender", "export_reference.py"),
                "--morph", ref_json, "obj082"] + FRAMES, check=True)
doc = json.load(open(ref_json))
RV = np.array(doc["verts"])
R_LO, R_HI = RV.min(axis=0), RV.max(axis=0)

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
mw = ob.matrix_world.copy()
ob.data.transform(mw)
ob.matrix_world.identity()
ob.name = "obj082"
ob.data.name = "obj082"

# ------------------------------------------------------------------ fit
me = ob.data
co = np.empty(len(me.vertices) * 3)
me.vertices.foreach_get("co", co)
co = co.reshape(-1, 3)
g = np.stack([co[:, 0], co[:, 2], -co[:, 1]], axis=1)        # game frame
g[:, 0] *= -1.0                                              # 180 degrees about y
g[:, 2] *= -1.0
lo, hi = g.min(axis=0), g.max(axis=0)
scale = (R_HI - R_LO) / (hi - lo)
g = (g - lo) * scale + R_LO
print("MESHY_FIT scale (x, y, z) = %.4f %.4f %.4f" % tuple(scale))
me.vertices.foreach_set("co", np.stack([g[:, 0], -g[:, 2], g[:, 1]], axis=1).ravel())
me.update()

# ------------------------------------------------------------------ head vs pillar
# weld by position only to find connectivity (glTF splits verts on UV seams)
bm = bmesh.new()
bm.from_mesh(me)
key = {}
rep = np.empty(len(bm.verts), np.int64)
for v in bm.verts:
    k = tuple(np.round(np.array(v.co), 6))
    rep[v.index] = key.setdefault(k, v.index)
parent = np.arange(len(bm.verts))


def find(a):
    while parent[a] != a:
        parent[a] = parent[parent[a]]
        a = parent[a]
    return a


for e in bm.edges:
    a, b = find(rep[e.verts[0].index]), find(rep[e.verts[1].index])
    if a != b:
        parent[a] = b
bm.free()
comp = np.array([find(rep[i]) for i in range(len(g))])
head = np.zeros(len(g), bool)
crossing = 0
for c in np.unique(comp):
    m = comp == c
    ys = g[m, 1]
    if ys.min() > CUT_Y:
        head[m] = True
    elif ys.max() > CUT_Y:
        crossing += 1
        head[m] = ys > CUT_Y
print("MESHY_SPLIT components %d, crossing the gap %d, head verts %d / %d"
      % (len(np.unique(comp)), crossing, head.sum(), len(g)))

# ------------------------------------------------------------------ the head's lean
# obj082's head block LEANS FORWARD: from the middle of its underside
# (y 0.86, z +0.12) to its spike (y 2.53, z -0.23) is ~12 degrees toward the
# face, while Meshy carved it upright (spike at z ~+0.07). Upright, the
# raised pose (obj083 tips the top back by ~25 degrees) swings the crown
# 0.2 cell behind the original's. So the head is turned forward about the
# middle of its underside by the angle that best matches the original's
# bounds in EVERY pose (base, obj083, obj084), then its (y, z) bbox is mapped
# onto the original head's; x and the pillar are untouched.
NODS = nod_maps(doc, FRAMES)
RH = RV[RV[:, 1] > 0.75]
RH_LO, RH_HI = RH.min(axis=0), RH.max(axis=0)
POSE_ORIG = [(R_LO, R_HI)] + [(np.array(doc["frames"][f]).min(axis=0), np.array(doc["frames"][f]).max(axis=0))
                              for f in FRAMES]
low = head & (g[:, 1] < CUT_Y + 0.12)
PIV = np.array([CUT_Y, 0.5 * (g[low, 2].min() + g[low, 2].max())])


def leaned(deg):
    a = math.radians(deg)
    out = g.copy()
    yz = g[head][:, 1:] - PIV
    # positive = the top toward -z (the face)
    r = np.c_[yz[:, 0] * math.cos(a) + yz[:, 1] * math.sin(a),
              -yz[:, 0] * math.sin(a) + yz[:, 1] * math.cos(a)] + PIV
    lo_, hi_ = r.min(axis=0), r.max(axis=0)
    out[head, 1:] = (r - lo_) / (hi_ - lo_) * (RH_HI[1:] - RH_LO[1:]) + RH_LO[1:]
    return out


def pose_err(p):
    err = 0.0
    for k, (olo, ohi) in enumerate(POSE_ORIG):
        q = p.copy()
        if k > 0:
            q[head, 1:] = np.c_[p[head, 1:], np.ones(head.sum())] @ NODS[k - 1]
        err = max(err, np.abs(q.min(axis=0) - olo).max(), np.abs(q.max(axis=0) - ohi).max())
    return err


best = min(np.arange(0.0, 25.01, 0.25), key=lambda d: pose_err(leaned(d)))
print("MESHY_LEAN %.2f deg: worst pose-bounds error %.3f cell (upright %.3f)"
      % (best, pose_err(leaned(best)), pose_err(g)))
g = leaned(best)
me.vertices.foreach_set("co", np.stack([g[:, 0], -g[:, 2], g[:, 1]], axis=1).ravel())
me.update()

if os.environ.get("MESHY_DUMP"):
    np.savez(os.environ["MESHY_DUMP"], g=g, head=head)
    sys.exit(0)
# ------------------------------------------------------------------ split, cap
# The head moves RIGIDLY on a hinge (tools/blender/rigid_head.py): cut at the
# neck gap, both cut faces capped, the hinge at the centre of the neck stem.
NOD = rigid_head.nod_angles(doc, FRAMES)
NOD_H = rigid_head.nod_rigid(doc, FRAMES)
PIV = rigid_head.hinge(me, CUT_Y)      # the neck stem's centre (the seam's, not the nod's hinge)
HINGE = os.environ.get("MESHY_HINGE", "original")     # "original" | "neck"
head, cap = rigid_head.split_and_cap(me, CUT_Y, 0.0, PIV, stem=STEM_H, stem_inset=STEM_INSET)
squares, cov = rigid_head.cap_squares(me, cap)
rigid_head.map_caps(me, cap, squares)
nt = src_mat.node_tree
bsdf = next(n for n in nt.nodes if n.type == "BSDF_PRINCIPLED")
base_im = next(n.image for n in nt.nodes
               if n.type == "TEX_IMAGE" and any(l.to_socket == bsdf.inputs["Base Color"]
                                                 for l in n.outputs["Color"].links))
nmap = next((n for n in nt.nodes if n.type == "NORMAL_MAP"), None)
tn_im = None
if nmap is not None and nmap.inputs["Color"].links:
    tn_im = nmap.inputs["Color"].links[0].from_node.image
rigid_head.paint_caps(base_im, tn_im, squares, cov, me, cap)
rigid_head.finish_shading(me, cap)
g = np.array([(v.co.x, v.co.z, -v.co.y) for v in me.vertices])

# ------------------------------------------------------------------ normal map: tangent -> game object space
scene.render.engine = "CYCLES"
scene.cycles.device = "CPU"
scene.cycles.samples = 16
scene.cycles.use_denoising = False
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
# 8-bit like the sculpt's (a float image would save as a 16-bit PNG, 5 MB)
n8 = bpy.data.images.new(MAT_NAME + "_normal", NORMAL_TEX, NORMAL_TEX, alpha=False)
n8.colorspace_settings.name = "Non-Color"
px = np.empty(NORMAL_TEX * NORMAL_TEX * 4, np.float32)
nrm_im.pixels.foreach_get(px)
# OURS: the HEAD's cut face looks down, which the model shader lights as the
# darkest direction, so it read as a black slit under the chin whenever the
# nod lifts the front. Its texels of the object-space map are set to a normal
# facing forward and a little up (game frame; HEAD_CAP_NORMAL, ESTIMATED by
# eye) so it takes the light of the face above it, not the shadow of an
# underside. The albedo of the cap square is the stone's already.
_hn = np.array([float(v) for v in os.environ.get("HEAD_CAP_NORMAL", "0.0,0.35,-0.94").split(",")])
_hn = _hn / np.linalg.norm(_hn)
_u0, _v0, _s = squares[0]          # square 0 is the head's (map_caps)
_p = px.reshape(NORMAL_TEX, NORMAL_TEX, 4)
_x0, _x1 = int(_u0 * NORMAL_TEX) + 1, int((_u0 + _s) * NORMAL_TEX)
_y0, _y1 = int(_v0 * NORMAL_TEX) + 1, int((_v0 + _s) * NORMAL_TEX)
_p[_y0:_y1, _x0:_x1, :3] = _hn * 0.5 + 0.5
px = _p.reshape(-1)
n8.pixels.foreach_set(px)
n8.filepath_raw = OUT_NORMAL
n8.file_format = "PNG"
n8.save()
nt.nodes.remove(tgt)
print("WROTE", OUT_NORMAL, os.path.getsize(OUT_NORMAL))

# ------------------------------------------------------------------ material: base colour only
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

# ------------------------------------------------------------------ the nod
# RIGID: each keyframe turns the head about the hinge by the original's angle
# (rigid_head.nod_angles); the pillar never moves.
ob.shape_key_add(name="Basis")
for k, fr in enumerate(FRAMES):
    P = g.copy()
    if HINGE == "original":
        P[head] = rigid_head.rot_yz(g[head], NOD_H[k][0], NOD_H[k][1])
    else:
        P[head] = rigid_head.rot_yz(g[head], NOD[k], PIV)
    sk = ob.shape_key_add(name=fr)
    sk.data.foreach_set("co", np.stack([P[:, 0], -P[:, 2], P[:, 1]], axis=1).ravel())
    sk.value = 0.0
    plo, phi = P.min(axis=0), P.max(axis=0)
    F = np.array(doc["frames"][fr])
    print("MESHY_POSE %s bbox %s %s  original %s %s" % (fr, np.round(plo, 3), np.round(phi, 3),
                                                        np.round(F.min(axis=0), 3), np.round(F.max(axis=0), 3)))
ob.active_shape_key_index = 0
ntris = sum(len(p.vertices) - 2 for p in me.polygons)
print("MESHY_HEAD tris=%d verts=%d bbox %s %s original %s %s" % (ntris, len(me.vertices),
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
    # the object-space map back into Blender's axes, for the preview only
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
    ref_glb = os.path.join(wd, "obj082.glb")
    subprocess.run(["python3", os.path.join(ROOT, "tools", "blender", "export_reference.py"),
                    "obj082", ref_glb], check=True, stdout=subprocess.DEVNULL)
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
    span, hgt = 1.7, 2.9
    scene.render.resolution_x, scene.render.resolution_y = 600, int(600 * hgt / span * 1.05)
    cam.data.ortho_scale = hgt * 1.05
    target = Vector((0, 0, hgt * 0.45))
    a_p = math.radians(18)
    cam.location = target + Vector((0, -math.cos(a_p), math.sin(a_p))) * 20
    cam.rotation_euler = (target - cam.location).to_track_quat("-Z", "Y").to_euler()
    for yaw in (0, 90, 180, 270):
        a = math.radians(yaw)
        for o in refs:
            if o.parent is None:
                o.rotation_mode = "XYZ"
                o.rotation_euler = (o.rotation_euler.x, o.rotation_euler.y, a)
        ob.rotation_mode = "XYZ"
        ob.rotation_euler = (0, 0, a)
        for which in ("ref", "meshy"):
            ob.hide_render = which == "ref"
            for o in refs:
                o.hide_render = which == "meshy"
            scene.render.filepath = os.path.join(PREVIEW, "obj082_%03d_%s.png" % (yaw, which))
            bpy.ops.render.render(write_still=True)
    # both keyframe poses, original | meshy, side view (the nod reads in profile)
    keys = ob.data.shape_keys.key_blocks
    for o in refs:
        if o.parent is None:
            o.rotation_euler = (o.rotation_euler.x, o.rotation_euler.y, math.radians(90))
    ob.rotation_euler = (0, 0, math.radians(90))
    for kb in keys[1:]:
        for k2 in keys[1:]:
            k2.value = 1.0 if k2 == kb else 0.0
        ob.hide_render = False
        for o in refs:
            o.hide_render = True
        scene.render.filepath = os.path.join(PREVIEW, "obj082_pose_%s_meshy.png" % kb.name)
        bpy.ops.render.render(write_still=True)
    for k2 in keys[1:]:
        k2.value = 0.5
    scene.render.filepath = os.path.join(PREVIEW, "obj082_pose_mid_meshy.png")
    bpy.ops.render.render(write_still=True)
    for k2 in keys[1:]:
        k2.value = 0.0
print("MESHY_HEAD_OK")
