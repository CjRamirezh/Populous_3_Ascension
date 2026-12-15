# ASCENSION TALON STONE (OURS) - fits a Meshy generation of the reincarnation
# site's TALON STONE (engine scenery type 12 -> RS_PILLAR -> object 30, our
# `obj030`; docs/formats/reincarnation-site.md) into the game's model frame and
# writes what render/AscensionModels.gd loads for Settings.talon_model.
# Our own asset: exempt from CLAUDE.md rule 3 for now; the raw Meshy model is
# kept locally and not committed (ascension/meshy/README.md, .gitignore).
# Blender 5.0.1:
#
#   /Applications/Blender.app/Contents/MacOS/Blender --background \
#       --python tools/blender/fit_meshy_talon.py
#
#   env TALON_VARIANT=<v>     which stone: "" (default, the first "carved" talon,
#                             writes talon.*) or one of claw|fork|twin|stack|crescent
#                             (stones_concept_v1; writes talon_<v>.*). The table
#                             VARIANTS below holds each one's source, the plinth
#                             trim and the yaw rule.
#   env TALON_SRC=<glb>       the Meshy model (default: the variant's)
#   env TALON_YAW=<deg|auto>  turn about the vertical before fitting (default: the
#                             variant's; "auto" = whatever puts the blue band's
#                             outward normal on the original tile-194 faces')
#   env TALON_PREVIEW=<dir>   also render original | Ascension at 0/90/180/270
#
# Writes (<n> = "talon" or "talon_<v>")
#   ascension_data/models/<n>.glb   node "obj030", one material
#        "<n>_tribe" (2048^2 JPEG albedo), COLOR_0 "Col" = 1 (no extra AO:
#        Meshy's albedo carries its own)
#   ascension_data/models/<n>_tribe_normal.png   1024^2 OBJECT-space normal
#        map in the game frame (n * 0.5 + 0.5), baked from Meshy's tangent-space
#        map - render/model_ascension.gdshader's ASC_NORMAL_MAP path
#   ascension_data/models/<n>.json  the TRIBE PANEL recolour: the panel's
#        luma range in the albedo, and each tribe's two colours read from the
#        original's own tiles 194..197 (tile 194 + owner)
#
# THE NEW FOUR (claw, fork, twin, stack) are not all claw-shaped, so their yaw
# is not a fixed half-turn: the BAND (the painted blue panel) is found in the
# albedo, its area-weighted normal taken, and the stone is turned about the
# vertical until that normal points where the original's tile-194 faces' do
# (outward from the ring centre). The check afterwards is on the BAND's facing,
# not on the silhouette. The twin sits on a thin plinth slab, cut off below its
# "trim" height (a bisect, no cap: the original is an open shell too).
#
# THE FIT. The original (export_reference.py, ModelLoader's frame: mirrored in
# x, centred on x/z, base y = 0, one unit = one cell) is a claw that rises from
# its footprint, bows out toward +z and curls its tip over toward -z; its six
# tile-194 faces (the owner-coloured glyph band) line the CONCAVE side and face
# -z. Meshy's model has the same claw the other way round (tip and blue panel
# toward +z), so it is turned a HALF-TURN about the vertical - a rotation, not
# a mirror, so the glyphs still read the right way round - then scaled per axis
# onto the original's bounding box (x 0.40, y 0.85, z 0.63 cells) and seated on
# y = 0. The script checks the result: the panel's area-weighted normal must
# agree with the original tile-194 faces' (printed as TALON_PANEL_DOT).
import bpy, os, json, math, subprocess
import numpy as np
from mathutils import Matrix, Vector

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
MAIN_CHECKOUT = os.path.normpath(os.path.join(ROOT, *([".."] * 3))) \
    if os.sep + ".claude" + os.sep + "worktrees" + os.sep in ROOT else ROOT
V1 = os.path.join(MAIN_CHECKOUT, "ascension/meshy/stones_concept_v1")  # gitignored: main checkout only
# variant -> source glb, plinth trim (Blender z of the source: everything below
# is cut), yaw (degrees about the vertical, or "auto")
VARIANTS = {
    "": {"src": os.path.join(ROOT, "ascension", "meshy", "talon_concept_v2",
                             "talon_meshy_concept.glb"), "trim": None, "yaw": "180"},
    "fork": {"src": V1 + "/s1_fork.glb", "trim": None, "yaw": "auto"},
    "twin": {"src": V1 + "/s2_twin.glb", "trim": -0.83, "yaw": "auto"},
    "claw": {"src": V1 + "/s3_claw.glb", "trim": None, "yaw": "auto"},
    "stack": {"src": V1 + "/s4_stack.glb", "trim": None, "yaw": "auto"},
    # the crescent monolith from the intro cinematic's standing stones
    # (resurrection_stone_v1, 2026-11-03): blue's default
    "crescent": {"src": MAIN_CHECKOUT + "/ascension/meshy/resurrection_stone_v1/"
                 "Meshy_AI_Ancient_Crescent_Mono_1103230941_texture.glb", "trim": None, "yaw": "180",
                 "panel": False, "uniform": True, "grey": (0.85, (1.30, 1.24, 1.06))},
}
VARIANT = os.environ.get("TALON_VARIANT", "")
VCFG = VARIANTS[VARIANT]
NAME = "talon" + ("_" + VARIANT if VARIANT else "")
MAT_NAME = NAME + "_tribe"
SRC = os.environ.get("TALON_SRC") or VCFG["src"]
YAW = os.environ.get("TALON_YAW") or VCFG["yaw"]
REF = os.path.join(ROOT, "ascension", "reference", "obj030.glb")
OUT_DIR = os.path.join(ROOT, "ascension_data", "models")
OUT_GLB = os.path.join(OUT_DIR, NAME + ".glb")
OUT_NRM = os.path.join(OUT_DIR, MAT_NAME + "_normal.png")
OUT_JSON = os.path.join(OUT_DIR, NAME + ".json")
TEXPAGE = os.path.join(ROOT, "gamedata", "models", "texpage-0.png")
PREVIEW = os.environ.get("TALON_PREVIEW", "")
import tempfile
TMP = tempfile.mkdtemp(prefix="talon_")

ALBEDO_PX = 2048
NORMAL_BAKE_PX = 2048
NORMAL_PX = 1024
# The panel mask the shader computes (render/model_ascension.gdshader,
# ASC_TRIBE_PANEL): blueness = b - max(r, g) of the sRGB texel, ramped over
# MASK_LO..MASK_HI. Measured on this albedo: stone sits below 0 (99% of it),
# the panel's navy at 20-40/255, the pale glyph strokes inside it below 0.
MASK_LO, MASK_HI = 6.0 / 255.0, 14.0 / 255.0
TRIBE_TILE = 194          # tile 194 + owner (ModelLoader.TRIBE_TILES)
CELL_PX, TILE_PX, TEX_COLS = 34, 32, 8


def G(v):
    """Blender (x, y, z) -> glTF/game (x, z, -y)."""
    return np.stack([v[..., 0], v[..., 2], -v[..., 1]], axis=-1)


def verts_game(ob):
    M = ob.matrix_world
    return G(np.array([tuple(M @ v.co) for v in ob.data.vertices]))


def import_glb(path):
    before = set(bpy.data.objects)
    bpy.ops.import_scene.gltf(filepath=path)
    new = [o for o in bpy.data.objects if o not in before and o.type == "MESH"]
    assert len(new) == 1, "expected one mesh in %s, got %d" % (path, len(new))
    ob = new[0]
    for o in bpy.data.objects:
        o.select_set(False)
    ob.select_set(True)
    bpy.context.view_layer.objects.active = ob
    if ob.parent is not None:
        bpy.ops.object.parent_clear(type="CLEAR_KEEP_TRANSFORM")
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
    return ob


def apply_matrix(ob, m):
    ob.data.transform(m)
    ob.data.update()


def image_px(img):
    w, h = img.size
    return np.array(img.pixels[:], dtype=np.float32).reshape(h, w, img.channels)


bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene

# ---------------------------------------------------------------- reference
if not os.path.exists(REF):
    subprocess.run(["python3", os.path.join(ROOT, "tools", "blender", "export_reference.py"),
                    "obj030", REF], check=True)
ref = import_glb(REF)
ref.name = "ref_obj030"
RV = verts_game(ref)
r_lo, r_hi = RV.min(0), RV.max(0)
faces_json = os.path.join(TMP, "talon_ref_faces.json")
subprocess.run(["python3", os.path.join(ROOT, "tools", "blender", "export_reference.py"),
                "--faces", faces_json, "obj030"], check=True, stdout=subprocess.DEVNULL)
ref_faces = json.load(open(faces_json))["models"]["obj030"]
ref_centre = (r_lo + r_hi) / 2
# tile-194 faces: area-weighted OUTWARD normal. The decoded winding is not
# trusted and the stone is an open shell (no floor), so each face's normal is
# oriented away from the stone's own cross-section at that height (the mean of
# every original face centre within 0.12 cell of it vertically).
cents = np.array([np.array(f["p"]).mean(0) for f in ref_faces])
rn = np.zeros(3)
for f in ref_faces:
    if f["tile"] != [TRIBE_TILE % TEX_COLS, TRIBE_TILE // TEX_COLS]:
        continue
    P = np.array(f["p"])
    n = np.zeros(3)
    for i in range(len(P)):
        n += np.cross(P[i], P[(i + 1) % len(P)])
    c = P.mean(0)
    local = cents[np.abs(cents[:, 1] - c[1]) < 0.12].mean(0)
    if np.dot(n, c - local) < 0:
        n = -n
    rn += n * 0.5
ref_panel_n = rn / np.linalg.norm(rn)

# ---------------------------------------------------------------- Meshy model
ob = import_glb(SRC)
if VCFG["trim"] is not None:
    # the plinth slab under the stone: cut everything below the trim height
    import bmesh
    bm = bmesh.new()
    bm.from_mesh(ob.data)
    bmesh.ops.bisect_plane(bm, geom=bm.verts[:] + bm.edges[:] + bm.faces[:], dist=1e-6,
                           plane_co=(0, 0, VCFG["trim"]), plane_no=(0, 0, 1), clear_inner=True)
    bm.to_mesh(ob.data)
    bm.free()
    ob.data.update()
    print("TALON_TRIM below z=%.3f: %d verts left" % (VCFG["trim"], len(ob.data.vertices)))
src_tris = sum(len(p.vertices) - 2 for p in ob.data.polygons)

mat = ob.data.materials[0]
nt = mat.node_tree
bsdf = next(n for n in nt.nodes if n.type == "BSDF_PRINCIPLED")
base_img = bsdf.inputs["Base Color"].links[0].from_node.image

# the albedo and the panel (the BAND) in it, before any turning: the band's
# facing decides the yaw
alb = base_img.copy()
alb.name = MAT_NAME
alb.scale(ALBEDO_PX, ALBEDO_PX)
A = image_px(alb)[..., :3]                          # sRGB-encoded values
blue = A[..., 2] - np.maximum(A[..., 0], A[..., 1])
solid = blue > MASK_HI
luma = A @ np.array([0.299, 0.587, 0.114])
# A design may carry NO blue band ("panel": False, e.g. the crescent, a
# blue-grey stone carved all over): no texel passes the shader's own mask
# either, so nothing is recoloured and the stone keeps its colours; the yaw
# must then be given in degrees.
HAS_PANEL = VCFG.get("panel", True)
if not HAS_PANEL:
    solid[:] = False
p_lo, p_hi = (np.percentile(luma[solid], [10, 90]) if solid.any() else (0.0, 0.0))
print("TALON_PANEL texels=%.4f luma p10=%.3f p90=%.3f mean rgb=%s" % (
    solid.mean(), p_lo, p_hi, np.round(A[solid].mean(0) * 255, 1)))

# "grey": (k, tint) - pull the WARM texels (the sandstone body: red above blue)
# toward a grey of their own luma times `tint`, by up to k, leaving the cool
# carved face as Meshy painted it. The intro cinematic's standing stones are
# grey; Meshy's crescent came out sandstone.
GREY = VCFG.get("grey")
if GREY:
    k, tint = GREY
    P = image_px(alb)
    rgb = P[..., :3]
    warm = np.clip((rgb[..., 0] - rgb[..., 2]) / 0.12, 0.0, 1.0)[..., None] * k
    y = (rgb @ np.array([0.299, 0.587, 0.114]))[..., None]
    P[..., :3] = rgb * (1.0 - warm) + np.clip(y * np.array(tint), 0.0, 1.0) * warm
    alb.pixels.foreach_set(P.ravel())
    alb.update()
    print("TALON_GREY k=%.2f tint=%s warm texels=%.3f" % (k, tint, float((warm > 0.05).mean())))


def panel_normal_game(o):
    """Area-weighted normal (game frame) of the faces whose albedo, at the UV
    centroid, is panel."""
    uvl = o.data.uv_layers.active.data
    pn = np.zeros(3)
    for f in o.data.polygons:
        uv = np.mean([tuple(uvl[li].uv) for li in f.loop_indices], axis=0)
        x = min(int(uv[0] % 1.0 * ALBEDO_PX), ALBEDO_PX - 1)
        y = min(int(uv[1] % 1.0 * ALBEDO_PX), ALBEDO_PX - 1)
        if solid[y, x]:
            pn += G(np.array(tuple(f.normal))) * f.area
    return pn / np.linalg.norm(pn)


if YAW == "auto":
    b = panel_normal_game(ob)
    # Blender xy = (game x, -game z)
    yaw = math.atan2(-ref_panel_n[2], ref_panel_n[0]) - math.atan2(-b[2], b[0])
else:
    yaw = math.radians(float(YAW))
print("TALON_YAW %.1f deg (%s)" % (math.degrees(yaw), YAW))
apply_matrix(ob, Matrix.Rotation(yaw, 4, "Z"))
V = verts_game(ob)
lo, hi = V.min(0), V.max(0)
s = (r_hi - r_lo) / (hi - lo)                       # per game axis
if VCFG.get("uniform"):
    # a design whose shape is not the claw's (the crescent monolith) keeps its
    # own proportions: one scale, the original's HEIGHT; the footprint is
    # whatever that gives, centred on the original's
    s = np.full(3, s[1])
# game axis k -> Blender axis: x -> x, y -> z, z -> y
apply_matrix(ob, Matrix.Diagonal((s[0], s[2], s[1], 1.0)))
V = verts_game(ob)
lo, hi = V.min(0), V.max(0)
c = (lo + hi) / 2
t = np.array([ref_centre[0] - c[0], r_lo[1] - lo[1], ref_centre[2] - c[2]])
apply_matrix(ob, Matrix.Translation(Vector((t[0], -t[2], t[1]))))
ob.name = "obj030"
ob.data.name = "obj030"
V = verts_game(ob)
print("TALON_FIT scale(game xyz)=%s bbox %s %s  ref %s %s" % (
    np.round(s, 4), np.round(V.min(0), 3), np.round(V.max(0), 3),
    np.round(r_lo, 3), np.round(r_hi, 3)))

# ---------------------------------------------------------------- normal bake
# Object-space normals in the GAME frame, from the mesh plus Meshy's tangent
# normal map (the imported material wires it into the BSDF).
scene.render.engine = "CYCLES"
scene.cycles.device = "CPU"
scene.cycles.samples = 1
nb = bpy.data.images.new("talon_nrm_bake", NORMAL_BAKE_PX, NORMAL_BAKE_PX, alpha=False,
                         float_buffer=True)
nb.colorspace_settings.name = "Non-Color"
tn = nt.nodes.new("ShaderNodeTexImage")
tn.image = nb
nt.nodes.active = tn
for o in bpy.data.objects:
    o.select_set(False)
ob.select_set(True)
bpy.context.view_layer.objects.active = ob
bpy.ops.object.bake(type="NORMAL", normal_space="OBJECT", normal_r="POS_X", normal_g="POS_Z",
                    normal_b="NEG_Y", margin=16, target="IMAGE_TEXTURES")
nrm = image_px(nb)[..., :3] * 2.0 - 1.0
h2 = NORMAL_BAKE_PX // NORMAL_PX
nrm = nrm.reshape(NORMAL_PX, h2, NORMAL_PX, h2, 3).mean(axis=(1, 3))
nrm /= np.maximum(np.linalg.norm(nrm, axis=-1, keepdims=True), 1e-6)
n8 = bpy.data.images.new(MAT_NAME + "_normal", NORMAL_PX, NORMAL_PX, alpha=False)
n8.colorspace_settings.name = "Non-Color"
n8.pixels.foreach_set(np.concatenate([nrm * 0.5 + 0.5, np.ones(nrm.shape[:2] + (1,))], axis=2)
                      .astype(np.float32).ravel())
n8.filepath_raw = OUT_NRM
n8.file_format = "PNG"
n8.save()
nt.nodes.remove(tn)
bpy.data.images.remove(nb)

# ---------------------------------------------------------------- albedo + panel
# (albedo and panel mask: computed above, before the yaw)
# the panel's facing after the fit
if HAS_PANEL:
    pn = panel_normal_game(ob)
    dot = float(np.dot(pn, ref_panel_n))
    print("TALON_PANEL_DOT %.3f ours=%s original tile-194=%s" % (dot, np.round(pn, 3),
                                                                 np.round(ref_panel_n, 3)))
    assert dot > 0.6, "the glyph panel does not face where the original's tile 194 does"
else:
    print("TALON_PANEL none (design without a tribe band; yaw %s)" % YAW)

# ---------------------------------------------------------------- tribe colours
tp = bpy.data.images.load(TEXPAGE)
T = np.round(image_px(tp)[::-1, :, :3] * 255).astype(int)    # top row first
tiles = []
for o in range(4):
    t = TRIBE_TILE + o
    r0, c0 = (t // TEX_COLS) * CELL_PX, (t % TEX_COLS) * CELL_PX
    tiles.append(T[r0:r0 + TILE_PX, c0:c0 + TILE_PX])
diff = np.zeros(tiles[0].shape[:2], bool)
for t in tiles[1:]:
    diff |= np.abs(t - tiles[0]).sum(-1) > 0          # the owner-coloured texels
tribes = []
for o, t in enumerate(tiles):
    cols = np.unique(t[diff], axis=0)
    lum = cols @ np.array([0.299, 0.587, 0.114])
    tribes.append({"tile": TRIBE_TILE + o, "dark": cols[np.argmin(lum)].tolist(),
                   "bright": cols[np.argmax(lum)].tolist(), "colours": len(cols)})
print("TALON_TRIBES", tribes)
json.dump({"model": "obj030", "material": MAT_NAME,
           "mask_lo": MASK_LO, "mask_hi": MASK_HI,
           "panel_luma_lo": round(float(p_lo), 4), "panel_luma_hi": round(float(p_hi), 4),
           "tribes": tribes, "source_tris": src_tris, "panel_dot": round(dot, 3) if HAS_PANEL else None,
           "variant": VARIANT or "ascension", "yaw_deg": round(math.degrees(yaw), 1),
           "band_texels": round(float(solid.mean()), 4)},
          open(OUT_JSON, "w"), indent=1)

# ---------------------------------------------------------------- export
em = bpy.data.materials.new(MAT_NAME)
em.use_nodes = True
eb = next(n for n in em.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
eb.inputs["Roughness"].default_value = 1.0
eb.inputs["Metallic"].default_value = 0.0
ti = em.node_tree.nodes.new("ShaderNodeTexImage")
ti.image = alb
em.node_tree.links.new(ti.outputs["Color"], eb.inputs["Base Color"])
ob.data.materials.clear()
ob.data.materials.append(em)
col = ob.data.color_attributes.new("Col", "BYTE_COLOR", "POINT")
col.data.foreach_set("color", np.ones(len(ob.data.vertices) * 4, dtype=np.float32))
for o in bpy.data.objects:
    o.select_set(o == ob)
bpy.context.view_layer.objects.active = ob
bpy.ops.export_scene.gltf(filepath=OUT_GLB, use_selection=True, export_format="GLB",
                          export_yup=True, export_apply=False, export_texcoords=True,
                          export_normals=True, export_tangents=False,
                          export_materials="EXPORT",
                          export_image_format="JPEG", export_jpeg_quality=88,
                          export_vertex_color="NAME", export_vertex_color_name="Col",
                          export_all_vertex_colors=False)
ntris = sum(len(p.vertices) - 2 for p in ob.data.polygons)
print("TALON tris=%d verts=%d glb=%d normal_png=%d" % (ntris, len(ob.data.vertices),
      os.path.getsize(OUT_GLB), os.path.getsize(OUT_NRM)))

# ---------------------------------------------------------------- previews
if PREVIEW:
    os.makedirs(PREVIEW, exist_ok=True)
    # preview only: the baked object-space map, turned back into Blender axes
    pn_ = em.node_tree.nodes.new("ShaderNodeTexImage")
    pn_.image = n8
    sep = em.node_tree.nodes.new("ShaderNodeSeparateColor")
    comb = em.node_tree.nodes.new("ShaderNodeCombineXYZ")
    mad = em.node_tree.nodes.new("ShaderNodeVectorMath")
    mad.operation = "MULTIPLY_ADD"
    mad.inputs[1].default_value = (2, 2, 2)
    mad.inputs[2].default_value = (-1, -1, -1)
    em.node_tree.links.new(pn_.outputs["Color"], mad.inputs[0])
    em.node_tree.links.new(mad.outputs[0], sep.inputs[0])
    neg = em.node_tree.nodes.new("ShaderNodeMath")
    neg.operation = "MULTIPLY"
    neg.inputs[1].default_value = -1.0
    em.node_tree.links.new(sep.outputs[0], comb.inputs["X"])        # game x
    em.node_tree.links.new(sep.outputs[2], neg.inputs[0])           # game z -> -y
    em.node_tree.links.new(neg.outputs[0], comb.inputs["Y"])
    em.node_tree.links.new(sep.outputs[1], comb.inputs["Z"])        # game y -> z
    em.node_tree.links.new(comb.outputs[0], eb.inputs["Normal"])
    scene.render.engine = "BLENDER_EEVEE"
    w = bpy.data.worlds.new("W")
    scene.world = w
    w.use_nodes = True
    w.node_tree.nodes["Background"].inputs["Color"].default_value = (0.35, 0.36, 0.42, 1)
    bpy.ops.object.light_add(type="SUN", rotation=(math.radians(50), 0, math.radians(35)))
    bpy.context.object.data.energy = 3.5
    bpy.ops.object.camera_add(location=(0, -6, 1.6))
    cam = bpy.context.object
    cam.data.type = "ORTHO"
    cam.data.ortho_scale = 1.6
    d = Vector((0, 0, 0.42)) - cam.location
    cam.rotation_euler = d.to_track_quat("-Z", "Y").to_euler()
    scene.camera = cam
    scene.render.resolution_x, scene.render.resolution_y = 800, 560
    for ty in ref.data.materials:
        for n in ty.node_tree.nodes:
            if n.type == "TEX_IMAGE":
                n.interpolation = "Closest"
    for yaw in (0, 90, 180, 270):
        for o, x in ((ref, -0.42), (ob, 0.42)):
            o.matrix_world = Matrix.Translation((x, 0, 0)) @ Matrix.Rotation(math.radians(yaw), 4, "Z")
        scene.render.filepath = os.path.join(PREVIEW, NAME + "_%03d.png" % yaw)
        bpy.ops.render.render(write_still=True)
    print("TALON_PREVIEW", PREVIEW)
