# ASCENSION MESHY PROPS (OURS) - fits the Meshy generations of eleven props
# (the Guard Post, the boat and the balloon, the obelisk, the gargoyle, the
# magic gate, the magical prison, the stone pillars, the Nodding Donkey, the
# windmill and the store hut) into the game's model frame, the way
# fit_meshy_buildings.py fits the seven buildings, and writes what
# render/AscensionModels.gd loads for them (MESHY_PROPS; the obelisk through
# MONUMENT_VARIANTS). Our own assets: exempt from CLAUDE.md rule 3 for now; the
# raw Meshy models are kept locally and not committed (ascension/meshy/
# README.md). Blender 5.0.1:
#
#   /Applications/Blender.app/Contents/MacOS/Blender --background \
#       --python tools/blender/fit_meshy_props.py
#
#   env PROPS_ONLY=boat,windmill       fit only these (default: all)
#   env PROPS_SRC_<name>=<glb>         per-prop source override
#   env PROPS_PREVIEW=<dir>            also render original | Meshy, four bearings
#
# Writes, per prop <name>:
#   ascension_data/models/<stem>.glb   one node per original model it
#        replaces ("objNNN"), one material, 2048^2 JPEG albedo, COLOR_0 = 1
#        (COLOR_0.g = 0 marks the windmill's turning sails)
#   ascension_data/models/<material>_normal.png   1024^2 OBJECT-space normal
#        map in the game frame, baked from Meshy's tangent-space map (not for the
#        prison: its four walls share one texture at four headings)
#   ascension_data/models/<stem>.json  the fit, and for a tribe-owned prop
#        (Guard Post, boat, balloon: material "<name>_tribe") the recolour data
#        AscensionModels._set_tribe_params reads
# <stem> is "<name>_meshy", except the obelisk: "monument_obelisk_meshy" (a
# morph monument, beside the Meshy head, Vault and totem).
#
# WHICH MODELS (docs/formats/models.md "Which model a thing draws", the
# per-world remap; every shipped world 2-7 maps the same way):
#   guardpost obj000  engine 7: the Guard Post building (17) and its FIRE thing
#                     10/16 (the campfire the Guard Post click lays) - a ring of
#                     logs with two crossed FIRE PANELS (PolyDrawMode 0x20,
#                     ANIBL block 92). The panels are NOT in this glb: the game
#                     keeps the original's fire surface verbatim on top
#                     (AscensionModels.meshy_prop_mesh, as the Vault keeps its
#                     panels), so the flames still burn and animate. The fit
#                     therefore puts the Meshy FIRE PIT's centre on the origin,
#                     where the panels stand, and scales the pit's stone ring to
#                     PIT_DIAMETER (the log ring is 0.54 across, the panels 0.73).
#   boat      obj181  engine 143, every boat (vehicles 1/2); bow = model +z.
#   balloon   obj182  engine 144, every airship (vehicles 3/4).
#   obelisk   obj001  engine 8, the worship obelisk: a MORPH {1; 2, 3, 4}, steps
#                     25/25/2 (gamedata/models/animation.json world 0-0).
#   gargoyle  obj019  shape 157, the gargoyle worship object (static).
#   magicgate obj080  engine 44, Top Level Scenery (subtype 18; every shipped
#                     record's byte +18 is 44). obj078 (engine 42) and obj079
#                     (43, a single slab) are drawn by no shipped record; they get
#                     the same gate and one of its slabs.
#   prison    obj094  shape 156, the Prison building (19). Drawn static: its
#                     morph record (engine 56 -> 57/58) is a different id that
#                     nothing places. obj097-099 are not in models0-0.obj.
#   pillars   obj075  engine 39, Sub Level Scenery (19) and building 12: the PAIR
#                     (tall capped pillar left, broken one right). obj076 (40,
#                     the tall one alone) and obj077 (41, the short one) are
#                     drawn by no shipped record; they get the Meshy pillars'
#                     halves (tall -> obj076, broken -> obj077).
#   storehut  obj089  hut dressing 2 (engine 52)
#   windmill  obj090  hut dressing 1 (engine 51); its sail is ANIBL block 84,
#                     a six-armed sail turning in four frames
#   donkey    obj091  hut dressing 3 (engine 53); its arm poses obj092/093 are
#                     played by no decoded table, so it is static
# The hut dressing is not drawn by the game yet (the building's +0x94 thing);
# those three are fitted so it swaps in when it is.
#
# THE FIT (the frame of tools/blender/export_reference.py: x mirrored, centred on
# x/z, base y = 0, one unit = one cell). Meshy models face Blender -Y; TURN is
# the rotation about the vertical that puts each one's front where the
# original's is (a rotation, never a mirror), checked against renders of the
# original: 180 (front to game -z) for most; the boat 90 (its high curled end to
# the original's high end, game -z, so the bow is +z); the donkey 90 (its long
# beam along game x, the well at +x where the original's borehole is). Then
# per-axis scale onto the original's bounding box, height clamped to H_CLAMP of
# the mean horizontal scale (fit_meshy_buildings.py), seated on y = 0.
import bpy, os, sys, json, math, subprocess
import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import meshy_tone    # noqa: E402  (the wood and thatch colour grade)
from mathutils import Matrix, Vector

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
# the main checkout: the uncommitted Meshy downloads live there, not in a worktree
MAIN = os.path.normpath(os.path.join(ROOT, *([".."] * 3))) \
    if os.sep + ".claude" + os.sep + "worktrees" + os.sep in ROOT else ROOT
OUT_DIR = os.path.join(ROOT, "ascension_data", "models")
TEXPAGE = os.path.join(ROOT, "gamedata", "models", "texpage-0.png")
PREVIEW = os.environ.get("PROPS_PREVIEW", "")

ALBEDO_PX = 2048
NORMAL_BAKE_PX = 2048
NORMAL_PX = 1024
MASK_LO, MASK_HI = 10.0 / 255.0, 24.0 / 255.0
EMBLEM_TILE = 16
CELL_PX, TILE_PX, TEX_COLS = 34, 32, 8
DARK_RATIO = 0.55
H_CLAMP = (0.8, 1.25)
# OURS: the Meshy guard post's stone ring, outer diameter in cells. The
# original's log ring is 0.54 across and its crossed fire panels 0.73; a ring a
# little wider than the logs keeps every flame panel's foot on the pit.
PIT_DIAMETER = 0.62
# The obelisk's turning band and its keyframe angles, measured from the
# original's morph by this script (ORIG_OBELISK below): the outer shell between
# 0.19 and 0.78 of the height turns about the vertical, the body stays.
OBELISK_FRAMES = ["obj002", "obj003", "obj004"]
# The windmill: OURS - the sail's spin rate in turns per second. The original's
# sail is a four-frame texture flip at the 40 Hz draw rate (ANIBL block 84) whose
# per-frame step is 30 degrees or 15 against a six-armed sail - the direction
# cannot be read off frames half an arm apart - so the rate is chosen, not decoded.
SPIN_TURNS_PER_S = 0.35

# OURS: where the original's flame panels stand on a Meshy prop, per variant:
# (the panels' foot as a fraction of the model's height, the flames' height as a
# fraction of it). The panels are kept verbatim by the game and moved/scaled
# uniformly about their foot (render/AscensionModels.gd meshy_prop_mesh).
# the campfire's tall back stone (see "flatten_ring"): where the ring starts, as a
# fraction of the half width, and how much of a stone's excess height is kept
RING_R = 0.62
RING_SQUASH = 0.1
FIRE_PLACE = {
    # the bonfire: "fire" is a lit beacon, flames rising out of the apex;
    # "fire_low" burns low inside the teepee
    "teepee": {"fire": (0.62, 0.85), "fire_low": (0.04, 0.85)},
    # (foot, flame height) in CELLS for "abs": obj012 itself is 0.39 high
    "campfire": {"fire": (0.03, 0.34, "abs")},
}

PROPS = {
    "guardpost": {"folder": "guardpost_concept_v1", "glb": "guardpost_3d.glb", "turn": 180,
                  "tribe": True, "base": "obj000", "fit": "pit", "tone": True},
    # The bonfire Guard Post (Settings.guardpost_model "fire" / "fire_low"): a
    # tall teepee of rope-bound logs on a stone ring, UNLIT (2.6M faces raw, so
    # it is decimated and baked to LOWPOLY triangles first). Not tribe-owned.
    # The ring is fitted to FOOTPRINT cells across (the original's log ring is
    # 0.54, its crossed flame panels 0.73); the height follows the model's own
    # proportions. The original's flame panels are kept on top
    # (AscensionModels.meshy_prop_mesh), moved and scaled by FIRE_PLACE:
    # "fire" rises out of the teepee's top like a lit beacon, "fire_low" stands
    # low inside it.
    "guardpost_bonfire": {"folder": "guardpost_v2", "glb": "Meshy_AI_Bonfire_Bundle_1102234648_texture.glb",
                          "turn": 180, "base": "obj000", "fit": "footprint", "footprint": 0.62,
                          "lowpoly": 9000, "raw_tris": 2649756, "ray": 0.08, "cage": 0.03,
                          "voxel": True, "fire": "teepee"},
    # The campfire (obj012, scenery Fire): a log teepee on a stone ring with
    # embers. obj012 is ONLY flame panels (0.39 square), kept on top.
    "campfire": {"folder": "campfire_v1", "glb": "Meshy_AI_Campfire_Stone_Circle_1102233727_texture.glb",
                 "turn": 180, "base": "obj012", "fit": "footprint", "footprint": 0.5,
                 "lowpoly": 8000, "raw_tris": 1381204, "ray": 0.08, "cage": 0.03,
                 "voxel": True, "fire": "campfire", "flatten_ring": True},
    # The boat (boat_model "meshy"): a reed
    # skiff, ~1.7M faces raw, so it is collapse-decimated to LOWPOLY triangles
    # and its albedo and normals baked onto the low mesh first
    # (fit_meshy_buildings.lowpoly_bake, no voxel remesh: the sail is a thin sheet).
    "boat_v2": {"folder": "boat_v2", "glb": "boat_v2_3d.glb", "turn": 90,
                "tribe": True, "base": "obj181", "lowpoly": 9000, "raw_tris": 1690679},
    # The balloon (balloon_model "meshy"): a
    # blue swirl-painted envelope with rope ribs, four lashed bamboo poles and a
    # wicker basket, ~1.2M faces raw, so it is decimated to LOWPOLY triangles and
    # baked like boat_v2 (no voxel remesh: the poles are thin).
    "balloon_v3": {"folder": "balloon_v3", "glb": "balloon_v3_3d.glb", "turn": 180,
                   "tribe": True, "base": "obj182", "lowpoly": 9000, "raw_tris": 1210000,
                   "ray": 0.08, "cage": 0.03, "uv_angle": 89, "voxel": True},
    "obelisk": {"folder": "obelisk_concept_v1", "glb": "obelisk_3d.glb", "turn": 180,
                "base": "obj001", "stem": "monument_obelisk_meshy", "morph": OBELISK_FRAMES},
    # The weathered grey stone winged demon on a carved pillar (the glyph-fixed
    # texture), 220k faces raw -> LOWPOLY.
    "gargoyle": {"folder": "gargoyle_v3", "glb": "Meshy_AI_Gargoyle_Totem_Concep_1102222953_texture_fixed.glb",
                 "turn": 180, "base": "obj019", "lowpoly": 9000, "raw_tris": 220325,
                 "ray": 0.04, "cage": 0.015, "voxel": False},
    "magicgate": {"folder": "magicgate_concept_v1", "glb": "magicgate_3d.glb", "turn": 180,
                  "base": "obj080", "extra": {"obj078": "whole", "obj079": "front_left"}},
    "prison": {"folder": "prison_concept_v1", "glb": "prison_3d.glb", "turn": 180,
               "base": "obj094", "fit": "ring", "decimate": 0.5},
    "pillars": {"folder": "pillars_concept_v1", "glb": "pillars_3d.glb", "turn": 180,
                "base": "obj075", "extra": {"obj076": "left", "obj077": "right"}},
    "storehut": {"folder": "storehut_concept_v1", "glb": "storehut_3d.glb", "turn": 180,
                 "base": "obj089"},
    "windmill": {"folder": "windmill_concept_v1", "glb": "windmill_3d.glb", "turn": 180,
                 "base": "obj090", "spin": True},
    "donkey": {"folder": "donkey_concept_v1", "glb": "donkey_3d.glb", "turn": 90,
               "base": "obj091", "fit": "uniform"},
}


def G(v):
    """Blender (x, y, z) -> game (x, z, -y)."""
    return np.stack([v[..., 0], v[..., 2], -v[..., 1]], axis=-1)


def Bv(v):
    """game (x, y, z) arrays -> Blender (x, -z, y)."""
    return np.stack([v[..., 0], -v[..., 2], v[..., 1]], axis=-1)


def B(v):
    return Vector((float(v[0]), float(-v[2]), float(v[1])))


def get_co(me):
    co = np.empty(len(me.vertices) * 3)
    me.vertices.foreach_get("co", co)
    return G(co.reshape(-1, 3))


def set_co(me, g):
    me.vertices.foreach_set("co", Bv(g).ravel())
    me.update()


def image_px(img):
    w, h = img.size
    return np.array(img.pixels[:], dtype=np.float32).reshape(h, w, img.channels)


def select_only(obs, active):
    for o in bpy.context.scene.objects:
        o.select_set(False)
    for o in obs:
        o.select_set(True)
    bpy.context.view_layer.objects.active = active


def import_glb(path):
    before = set(bpy.data.objects)
    bpy.ops.import_scene.gltf(filepath=path)
    new = [o for o in bpy.data.objects if o not in before and o.type == "MESH"]
    assert len(new) == 1, "expected one mesh in %s, got %d" % (path, len(new))
    ob = new[0]
    for o in list(bpy.data.objects):
        if o not in new and o not in before:
            bpy.data.objects.remove(o, do_unlink=True)
    ob.parent = None
    ob.data.transform(ob.matrix_world.copy())
    ob.matrix_world.identity()
    return ob


def tribe_colours():
    """The four tribes' paint colours: the hut emblem tiles 16..19 of texpage-0
    (fit_meshy_buildings.py)."""
    tp = bpy.data.images.load(TEXPAGE)
    T = np.round(image_px(tp)[::-1, :, :3] * 255).astype(int)
    tiles = []
    for o in range(4):
        tl = EMBLEM_TILE + o
        r0, c0 = (tl // TEX_COLS) * CELL_PX, (tl % TEX_COLS) * CELL_PX
        tiles.append(T[r0:r0 + TILE_PX, c0:c0 + TILE_PX])
    diff = np.zeros(tiles[0].shape[:2], bool)
    for tl in tiles[1:]:
        diff |= np.abs(tl - tiles[0]).sum(-1) > 0
    out = []
    for o, tl in enumerate(tiles):
        cols, cnt = np.unique(tl[diff], axis=0, return_counts=True)
        keep = (cols.max(1) - cols.min(1)) >= 100
        best = cols[keep][np.argmax(cnt[keep])]
        out.append({"tile": EMBLEM_TILE + o, "bright": best.tolist(),
                    "dark": np.round(best * DARK_RATIO).astype(int).tolist()})
    bpy.data.images.remove(tp)
    return out


def ref_bbox(model):
    path = os.path.join(ROOT, "ascension", "reference", model + ".glb")
    if not os.path.exists(path):
        subprocess.run(["python3", os.path.join(ROOT, "tools", "blender", "export_reference.py"),
                        model, path], check=True)
    ob = import_glb(path)
    V = get_co(ob.data)
    for m in list(ob.data.materials):
        pass
    bpy.data.objects.remove(ob, do_unlink=True)
    return V.min(0), V.max(0)


def surface_points(ob, img, px=1024):
    """Per texel of a px^2 map of the UV square that the mesh paints: the surface
    point (game frame) and the albedo's sRGB colour there."""
    me = ob.data
    me.calc_loop_triangles()
    uvl = me.uv_layers.active.data
    co = get_co(me)
    A = image_px(img)
    h, w = A.shape[:2]
    P, C = [], []
    for lt in me.loop_triangles:
        uv = np.array([tuple(uvl[li].uv) for li in lt.loops])
        p3 = co[list(lt.vertices)]
        # a few barycentric samples per triangle are enough for a centroid
        for l0, l1 in ((1 / 3, 1 / 3), (0.6, 0.2), (0.2, 0.6), (0.2, 0.2)):
            l2 = 1 - l0 - l1
            u = l0 * uv[0] + l1 * uv[1] + l2 * uv[2]
            x = int(np.clip(u[0] * w, 0, w - 1))
            y = int(np.clip(u[1] * h, 0, h - 1))
            P.append(l0 * p3[0] + l1 * p3[1] + l2 * p3[2])
            C.append(A[y, x, :3])
    return np.array(P), np.array(C)


def bake_normal(ob, nt, out_path):
    """Meshy's tangent-space map re-baked as an OBJECT-space map in the game
    frame (render/model_ascension.gdshader's ASC_NORMAL_MAP)."""
    scene = bpy.context.scene
    scene.render.engine = "CYCLES"
    scene.cycles.device = "CPU"
    scene.cycles.samples = 1
    scene.render.bake.use_selected_to_active = False
    scene.render.bake.use_clear = True
    nb = bpy.data.images.new("nrm_bake", NORMAL_BAKE_PX, NORMAL_BAKE_PX, alpha=False, float_buffer=True)
    nb.colorspace_settings.name = "Non-Color"
    tn = nt.nodes.new("ShaderNodeTexImage")
    tn.image = nb
    nt.nodes.active = tn
    select_only([ob], ob)
    bpy.ops.object.bake(type="NORMAL", normal_space="OBJECT", normal_r="POS_X", normal_g="POS_Z",
                        normal_b="NEG_Y", margin=16, target="IMAGE_TEXTURES")
    nrm = image_px(nb)[..., :3] * 2.0 - 1.0
    h2 = NORMAL_BAKE_PX // NORMAL_PX
    nrm = nrm.reshape(NORMAL_PX, h2, NORMAL_PX, h2, 3).mean(axis=(1, 3))
    nrm /= np.maximum(np.linalg.norm(nrm, axis=-1, keepdims=True), 1e-6)
    n8 = bpy.data.images.new(os.path.basename(out_path)[:-4], NORMAL_PX, NORMAL_PX, alpha=False)
    n8.colorspace_settings.name = "Non-Color"
    n8.pixels.foreach_set(np.concatenate([nrm * 0.5 + 0.5, np.ones(nrm.shape[:2] + (1,))], axis=2)
                          .astype(np.float32).ravel())
    n8.filepath_raw = out_path
    n8.file_format = "PNG"
    n8.save()
    nt.nodes.remove(tn)
    bpy.data.images.remove(nb)


def bbox_fit(g, r_lo, r_hi, clamp=True):
    lo, hi = g.min(0), g.max(0)
    s = (r_hi - r_lo) / (hi - lo)
    if clamp:
        hmean = (s[0] + s[2]) / 2
        s[1] = float(np.clip(s[1], H_CLAMP[0] * hmean, H_CLAMP[1] * hmean))
    g = (g - lo) * s
    lo2, hi2 = g.min(0), g.max(0)
    c, rc = (lo2 + hi2) / 2, (r_lo + r_hi) / 2
    g = g + np.array([rc[0] - c[0], -lo2[1], rc[2] - c[2]])
    return g, s


def recentre(g):
    lo, hi = g.min(0), g.max(0)
    return g - np.array([(lo[0] + hi[0]) / 2, lo[1], (lo[2] + hi[2]) / 2])


def part_object(src, name, keep_v, g_new):
    """A copy of `src` holding only the faces whose vertices are all in keep_v,
    with positions g_new (game frame, full vertex array)."""
    ob = src.copy()
    ob.data = src.data.copy()
    bpy.context.collection.objects.link(ob)
    set_co(ob.data, g_new)
    import bmesh
    bm = bmesh.new()
    bm.from_mesh(ob.data)
    bm.verts.ensure_lookup_table()
    dead = [f for f in bm.faces if not all(keep_v[v.index] for v in f.verts)]
    bmesh.ops.delete(bm, geom=dead, context="FACES")
    loose = [v for v in bm.verts if not v.link_faces]
    bmesh.ops.delete(bm, geom=loose, context="VERTS")
    bm.to_mesh(ob.data)
    bm.free()
    ob.data.update()
    ob.name = name
    ob.data.name = name
    return ob


def ring_object(src, name, half):
    """The prison: four copies of the fitted wall, each turned a quarter more,
    its back `half` cells out from the centre, joined into one mesh."""
    g0 = get_co(src.data)
    obs = []
    for k in range(4):
        a = k * math.pi / 2
        g = g0.copy()
        g[:, 2] -= half - (g0[:, 2].max() - g0[:, 2].min()) / 2   # front of wall k toward -z... out
        x = g[:, 0] * math.cos(a) - g[:, 2] * math.sin(a)
        z = g[:, 0] * math.sin(a) + g[:, 2] * math.cos(a)
        g[:, 0], g[:, 2] = x, z
        o = src.copy()
        o.data = src.data.copy()
        bpy.context.collection.objects.link(o)
        set_co(o.data, g)
        obs.append(o)
    select_only(obs, obs[0])
    bpy.ops.object.join()
    ob = obs[0]
    ob.name = name
    ob.data.name = name
    return ob


def fit(name, cfg, tribes):
    base = cfg["base"]
    stem = cfg.get("stem", name + "_meshy")
    matname = name + "_tribe" if cfg.get("tribe") else (stem if cfg.get("morph") else name + "_meshy")
    src = os.environ.get("PROPS_SRC_" + name)
    if not src:
        src = os.path.join(ROOT, "ascension", "meshy", cfg["folder"], cfg["glb"])
        if not os.path.exists(src):
            src = os.path.join(MAIN, "ascension", "meshy", cfg["folder"], cfg["glb"])
    out_glb = os.path.join(OUT_DIR, stem + ".glb")
    out_json = os.path.join(OUT_DIR, stem + ".json")
    out_nrm = os.path.join(OUT_DIR, matname + "_normal.png")

    if cfg.get("lowpoly"):
        import fit_meshy_buildings as FB
        tmp = os.environ.get("PROPS_TMP", os.path.join("/tmp", "props_tmp"))
        os.makedirs(tmp, exist_ok=True)
        src_raw = src
        src = FB.lowpoly_bake(src, int(cfg["lowpoly"]), os.path.join(tmp, name + "_low.glb"),
                              voxel=cfg.get("voxel", False), ray=cfg.get("ray", 0.04), cage=cfg.get("cage", 0.015),
                              uv_angle=cfg.get("uv_angle", 66))
    bpy.ops.wm.read_factory_settings(use_empty=True)
    cfg = dict(cfg, turn=float(os.environ.get("PROPS_TURN_" + name, cfg["turn"])))
    r_lo, r_hi = ref_bbox(base)
    ob = import_glb(src)
    src_tris = sum(len(p.vertices) - 2 for p in ob.data.polygons)
    if cfg.get("decimate"):
        select_only([ob], ob)
        md = ob.modifiers.new("dec", "DECIMATE")
        md.ratio = cfg["decimate"]
        bpy.ops.object.modifier_apply(modifier=md.name)
    if cfg.get("drop"):
        drop_duplicates(ob)
    ob.data.transform(Matrix.Rotation(math.radians(cfg["turn"]), 4, "Z"))
    me = ob.data
    mat = me.materials[0]
    nt = mat.node_tree
    bsdf = next(n for n in nt.nodes if n.type == "BSDF_PRINCIPLED")
    base_img = bsdf.inputs["Base Color"].links[0].from_node.image
    g = get_co(me)
    src_show = src_raw if cfg.get("lowpoly") else src
    info = {"model": base, "material": matname, "source": os.path.relpath(src_show, MAIN) if src_show.startswith(MAIN) else src_show,
            "source_tris": cfg.get("raw_tris", src_tris), "turn": cfg["turn"]}

    mode = cfg.get("fit", "bbox")
    if mode == "bbox":
        g, s = bbox_fit(g, r_lo, r_hi)
    elif mode == "uniform":
        # one scale, by the longest horizontal side: the donkey's pump jack is a
        # low beam (0.38 high) where Meshy's is a tall well sweep; squashing it
        # 4x would flatten it, so it keeps its own proportions
        lo, hi = g.min(0), g.max(0)
        k = float(max(r_hi[0] - r_lo[0], r_hi[2] - r_lo[2]) / max(hi[0] - lo[0], hi[2] - lo[2]))
        s = np.array([k, k, k])
        g = recentre(g * k)
    elif mode == "pit":
        # the fire pit: the glowing logs' centre goes on the origin (where the
        # original's flame panels stand), the stone ring to PIT_DIAMETER
        P, C = surface_points(ob, base_img)
        ylo, yhi = g[:, 1].min(), g[:, 1].max()
        Cs = np.power(np.clip(C, 0, 1), 1 / 2.2)          # sRGB
        fire = (Cs[:, 0] > 0.55) & (Cs[:, 0] - Cs[:, 2] > 0.35) & (Cs[:, 1] > 0.2) \
            & (P[:, 1] < ylo + 0.25 * (yhi - ylo))
        fc = np.median(P[fire], axis=0)
        low = g[:, 1] < ylo + 0.06 * (yhi - ylo)
        d = np.hypot(g[low, 0] - fc[0], g[low, 2] - fc[2])
        # the ring: the low geometry round the fire, out to the first big gap
        ds = np.sort(d)
        gaps = np.diff(ds)
        start = np.searchsorted(ds, 0.15 * (yhi - ylo))
        cut = start + int(np.argmax(gaps[start:] > 0.02 * (yhi - ylo))) if (gaps[start:] > 0.02 * (yhi - ylo)).any() else len(ds) - 1
        rad = float(ds[cut])
        k = (cfg.get("pit_diameter", PIT_DIAMETER) / 2) / rad
        print("PROP_PIT fire texels %d centre %s ring radius %.3f (of height %.3f) -> scale %.4f"
              % (fire.sum(), np.round(fc, 3), rad, yhi - ylo, k))
        s = np.array([k, k, k])
        g = (g - np.array([fc[0], ylo, fc[2]])) * k
        info["pit"] = {"meshy_centre": [round(float(x), 3) for x in fc], "meshy_ring_radius": round(rad, 4),
                       "diameter": cfg.get("pit_diameter", PIT_DIAMETER)}
    elif mode == "footprint":
        # one uniform scale putting the widest horizontal side on `footprint`
        # cells, centred on x/z (the origin the kept flame panels stand on),
        # seated on y = 0; the height is the model's own
        lo, hi = g.min(0), g.max(0)
        k = float(cfg["footprint"] / max(hi[0] - lo[0], hi[2] - lo[2]))
        s = np.array([k, k, k])
        g = (g - np.array([(lo[0] + hi[0]) / 2, lo[1], (lo[2] + hi[2]) / 2])) * k
        print("PROP_FOOTPRINT %s scale %.4f -> %s" % (name, k, np.round(g.max(0) - g.min(0), 3)))
        if cfg.get("flatten_ring"):
            # the campfire: one stone at the back stands far over the rest of
            # the ring. The ring's usual height is the median over 24 bearings of
            # the tallest stone vertex there (r past RING_R of the half width);
            # what rises over it is squashed to RING_SQUASH of its excess.
            r = np.hypot(g[:, 0], g[:, 2])
            half = cfg["footprint"] / 2
            ringv = r > RING_R * half
            ang = np.floor((np.arctan2(g[:, 2], g[:, 0]) + np.pi) / (2 * np.pi) * 24).astype(int) % 24
            tops = [g[ringv & (ang == a), 1].max() for a in range(24) if (ringv & (ang == a)).any()]
            h0 = float(np.median(tops)) * 1.1
            hot = ringv & (g[:, 1] > h0)
            print("PROP_RING stone top %.3f (median %.3f, ring height %.3f), %d vertices squashed" % (
                max(tops), np.median(tops), h0, hot.sum()))
            g[hot, 1] = h0 + (g[hot, 1] - h0) * RING_SQUASH
            info["ring_flatten"] = {"ring_height": round(h0, 4), "tallest_before": round(float(max(tops)), 4),
                                    "squash": RING_SQUASH}
    elif mode == "ring":
        # one WALL of the prison: as wide as the original's side, as tall, its
        # depth on the height's scale so four make an enclosure with room inside
        lo, hi = g.min(0), g.max(0)
        sx = (r_hi[0] - r_lo[0]) / (hi[0] - lo[0])
        sy = (r_hi[1] - r_lo[1]) / (hi[1] - lo[1])
        s = np.array([sx, sy, 0.75 * sy])
        g = recentre(g * s)
    set_co(me, g)
    lo, hi = g.min(0), g.max(0)
    info["fit_scale"] = [round(float(x), 4) for x in s]
    info["bbox"] = [[round(float(x), 3) for x in lo], [round(float(x), 3) for x in hi]]
    info["ref_bbox"] = [[round(float(x), 3) for x in r_lo], [round(float(x), 3) for x in r_hi]]
    print("PROP_FIT %s %s scale %s bbox %s %s ref %s %s src_tris %d" % (
        name, base, np.round(s, 3), np.round(lo, 3), np.round(hi, 3), np.round(r_lo, 3), np.round(r_hi, 3), src_tris))

    # ---- albedo
    alb = base_img.copy()
    alb.name = matname
    alb.scale(ALBEDO_PX, ALBEDO_PX)
    if cfg.get("tribe"):
        A = image_px(alb)[..., :3]
        blue = A[..., 2] - np.maximum(A[..., 0], A[..., 1])
        solid = blue > MASK_HI
        luma = A @ np.array([0.299, 0.587, 0.114])
        p_lo, p_hi = np.percentile(luma[solid], [10, 90]) if solid.any() else (0.1, 0.3)
        info.update({"mask_lo": MASK_LO, "mask_hi": MASK_HI, "panel_luma_lo": round(float(p_lo), 4),
                     "panel_luma_hi": round(float(p_hi), 4), "tribes": tribes})
        print("PROP_MASK %s blue texels %.2f%% (solid %.2f%%), paint luma p10 %.3f p90 %.3f" % (
            name, 100 * (blue > MASK_LO).mean(), 100 * solid.mean(), p_lo, p_hi))

    # ---- normal map (object space, game frame) on the fitted base mesh
    if mode != "ring":
        bake_normal(ob, nt, out_nrm)
        info["normal_map"] = os.path.basename(out_nrm)
    elif os.path.exists(out_nrm):
        os.remove(out_nrm)

    # ---- the export material
    em = bpy.data.materials.new(matname)
    em.use_nodes = True
    eb = next(n for n in em.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
    eb.inputs["Roughness"].default_value = 1.0
    eb.inputs["Metallic"].default_value = 0.0
    ti = em.node_tree.nodes.new("ShaderNodeTexImage")
    ti.image = alb
    em.node_tree.links.new(ti.outputs["Color"], eb.inputs["Base Color"])
    me.materials.clear()
    me.materials.append(em)

    # ---- the nodes
    out_obs = []
    if mode == "ring":
        half = (r_hi[0] - r_lo[0]) / 2
        rob = ring_object(ob, base, half)
        out_obs.append(rob)
        info["ring_half"] = round(float(half), 3)
        bpy.data.objects.remove(ob, do_unlink=True) if ob.name in bpy.data.objects and ob != rob else None
    else:
        ob.name = base
        ob.data.name = base
        out_obs.append(ob)
    info["nodes"] = {}
    for model, part in cfg.get("extra", {}).items():
        e_lo, e_hi = ref_bbox(model)
        gb = get_co(ob.data)
        keep = np.ones(len(gb), bool)
        if part == "left":
            keep = gb[:, 0] < 0.0
        elif part == "right":
            # the broken pillar: the tall one's cap overhangs x = 0 above it
            keep = (gb[:, 0] > 0.0) & (gb[:, 1] < 0.8 * gb[:, 1].max())
        elif part == "front_left":
            # the gate: two slabs leaning into an A at the front (-z) and two
            # behind; one front slab alone
            keep = (gb[:, 0] < 0.0) & (gb[:, 2] < 0.0)
        sel = gb[keep]
        # one uniform scale (by height) and a re-centre: the baked object-space
        # normals stay valid under it
        k = float((e_hi[1] - e_lo[1]) / (sel[:, 1].max() - sel[:, 1].min()))
        plo, phi = sel.min(0), sel.max(0)
        gn = (gb - np.array([(plo[0] + phi[0]) / 2, plo[1], (plo[2] + phi[2]) / 2])) * k
        po = part_object(ob, model, keep, gn)
        q = get_co(po.data)
        print("PROP_PART %s %s (%s) scale %.3f bbox %s %s ref %s %s" % (name, model, part, k,
              np.round(q.min(0), 3), np.round(q.max(0), 3), np.round(e_lo, 3), np.round(e_hi, 3)))
        info["nodes"][model] = {"part": part, "scale": round(k, 4),
                                "bbox": [[round(float(x), 3) for x in q.min(0)], [round(float(x), 3) for x in q.max(0)]]}
        out_obs.append(po)

    # ---- the windmill's sails: flagged for the shader's spin (COLOR_0.g = 0)
    spin_mask = None
    if cfg.get("spin"):
        gs = get_co(ob.data)
        # The sail disc stands in front (game -z) of the tower, a thin layer:
        # its outer arms (the widest ring round the original's hub, which the
        # bbox fit put at the original sail square's centre) give the disc's
        # depth, and every CONNECTED piece of the mesh whose centroid lies in
        # front of that layer's back and inside the disc is a sail, hub or axle.
        orig_sail = ORIG_SAIL
        hub0 = np.array([orig_sail["centre"][0], orig_sail["centre"][1]])
        R = orig_sail["half"]
        r = np.hypot(gs[:, 0] - hub0[0], gs[:, 1] - hub0[1])
        outer = (r > 0.8 * R) & (r < R * 1.05)
        plane = float(np.median(gs[outer, 2]))
        zcut = plane + 0.04
        lab = components(ob.data)
        spin_mask = np.zeros(len(gs), bool)
        for c in np.unique(lab):
            m = lab == c
            cz = gs[m, 2].mean()
            cr = np.hypot(gs[m, 0].mean() - hub0[0], gs[m, 1].mean() - hub0[1])
            if cz < zcut and cr < 1.05 * R and gs[m, 1].min() > hub0[1] - 1.1 * R:
                spin_mask |= m
        sp = gs[spin_mask]
        hub = np.array([(sp[:, 0].min() + sp[:, 0].max()) / 2, (sp[:, 1].min() + sp[:, 1].max()) / 2,
                        float(np.median(sp[:, 2]))])
        info["spin"] = {"centre": [round(float(x), 4) for x in hub], "axis": [0.0, 0.0, 1.0],
                        "turns_per_s": SPIN_TURNS_PER_S, "vertices": int(spin_mask.sum()),
                        "sail_plane_z": round(plane, 4),
                        "radius": round(float(np.hypot(sp[:, 0] - hub[0], sp[:, 1] - hub[1]).max()), 3),
                        "original_sail": orig_sail}
        print("PROP_SPIN %s sails %d of %d vertices in front of z %.3f (sail plane %.3f); hub %s radius %.3f "
              "(original sail centre %s half %.3f)" % (name, spin_mask.sum(), len(gs), zcut, plane,
                                                     np.round(hub, 3), info["spin"]["radius"],
                                                     orig_sail["centre"], R))

    # ---- the obelisk's turning band as shape keys
    if cfg.get("morph"):
        gs = get_co(ob.data)
        H = gs[:, 1].max()
        lo_f, hi_f = ORIG_OBELISK["band"]
        y = gs[:, 1] / H
        # a short ramp at each end of the band, so a triangle across a tier
        # joint twists rather than tears
        RAMP = 0.02
        w = np.clip((y - lo_f) / RAMP, 0, 1) * np.clip((hi_f - y) / RAMP, 0, 1)
        info["morph"] = {"band": [lo_f, hi_f], "angles": {}, "moving_vertices": int((w > 0).sum())}
        ob.shape_key_add(name="Basis")
        for fr in cfg["morph"]:
            a = math.radians(ORIG_OBELISK["angles"][fr])
            P = gs.copy()
            # +a raises atan2(z, x), the original's own measure
            x = gs[:, 0] * np.cos(a * w) - gs[:, 2] * np.sin(a * w)
            z = gs[:, 0] * np.sin(a * w) + gs[:, 2] * np.cos(a * w)
            P[:, 0], P[:, 2] = x, z
            sk = ob.shape_key_add(name=fr)
            sk.data.foreach_set("co", Bv(P).ravel())
            sk.value = 0.0
            info["morph"]["angles"][fr] = ORIG_OBELISK["angles"][fr]
        print("PROP_MORPH %s band %.2f..%.2f of the height, %d of %d vertices turn; angles %s" % (
            name, lo_f, hi_f, (w > 0).sum(), len(gs), ORIG_OBELISK["angles"]))

    # ---- vertex colour: AO 1 everywhere; the windmill's sails g = 0
    for o in out_obs:
        col = o.data.color_attributes.new("Col", "BYTE_COLOR", "POINT")
        c = np.ones((len(o.data.vertices), 4), np.float32)
        if spin_mask is not None and o.name == base:
            c[spin_mask, 1] = 0.0
        col.data.foreach_set("color", c.ravel())

    info["nodes"][base] = {"part": "whole"}
    if cfg.get("tone"):
        # the wood and thatch grade (meshy_tone.py), as the per-tribe sets get
        seen = set()
        for o in out_obs:
            for m in o.data.materials:
                if m is None or not m.use_nodes:
                    continue
                im = next((n.image for n in m.node_tree.nodes if n.type == "TEX_IMAGE" and n.image is not None
                           and n.image.colorspace_settings.name == "sRGB"), None)
                if im is None or im.name in seen:
                    continue
                seen.add(im.name)
                A = image_px(im).copy()
                A[..., :3] = meshy_tone.grade(A[..., :3])
                im.pixels.foreach_set(A.ravel())
                im.update()
        info["tone_grade"] = {"strength": meshy_tone.GRADE_STRENGTH, "sat_gain": meshy_tone.SAT_GAIN,
                              "val_gain": meshy_tone.VAL_GAIN, "hue_shift": meshy_tone.HUE_SHIFT}
    tris = {}
    for o in out_obs:
        tris[o.name] = sum(len(p.vertices) - 2 for p in o.data.polygons)
    info["tris"] = tris
    if cfg.get("fire"):
        # where the original's flame panels (kept verbatim by the game) stand
        # on this model: per Settings.guardpost_model value, a uniform scale
        # and the height their foot sits at, both from the model's height
        Hm = float(get_co(out_obs[0].data)[:, 1].max())
        orig_h = float(r_hi[1] - r_lo[1])
        fp = {}
        for var, pl in FIRE_PLACE[cfg["fire"]].items():
            kH = 1.0 if len(pl) == 3 else Hm
            fp[var] = {"scale": round(pl[1] * kH / orig_h, 4), "y": round(pl[0] * kH, 4)}
        info["fire_place"] = fp
        print("PROP_FIRE %s model height %.3f, original panels %.3f: %s" % (name, Hm, orig_h, fp))
    json.dump(info, open(out_json, "w"), indent=1)
    select_only(out_obs, out_obs[0])
    bpy.ops.export_scene.gltf(filepath=out_glb, use_selection=True, export_format="GLB",
                              export_yup=True, export_apply=False, export_texcoords=True,
                              export_normals=True, export_tangents=False,
                              export_materials="EXPORT",
                              export_image_format="JPEG", export_jpeg_quality=88,
                              export_vertex_color="NAME", export_vertex_color_name="Col",
                              export_all_vertex_colors=False,
                              export_morph=bool(cfg.get("morph")), export_morph_normal=False)
    print("PROP %s tris %s glb=%d" % (name, tris, os.path.getsize(out_glb)))

    if PREVIEW:
        preview(name, cfg, out_obs, list(cfg.get("extra", {}).keys()) + [base])


def preview(name, cfg, out_obs, models):
    """original | Meshy at four bearings, one strip per model (workbench, textured)."""
    os.makedirs(PREVIEW, exist_ok=True)
    scene = bpy.context.scene
    scene.render.engine = "BLENDER_WORKBENCH"
    scene.display.shading.light = "STUDIO"
    scene.display.shading.color_type = "TEXTURE"
    scene.render.resolution_x = scene.render.resolution_y = 320
    if scene.world is None:
        scene.world = bpy.data.worlds.new("w")
    scene.world.color = (0.15, 0.15, 0.15)
    cam = bpy.data.objects.new("cam", bpy.data.cameras.new("cam"))
    scene.collection.objects.link(cam)
    scene.camera = cam
    cam.data.type = "ORTHO"
    for model in models:
        before = set(bpy.data.objects)
        bpy.ops.import_scene.gltf(filepath=os.path.join(ROOT, "ascension", "reference", model + ".glb"))
        refs = [o for o in bpy.data.objects if o not in before]
        mine = [o for o in out_obs if o.name == model]
        allm = [o for o in refs if o.type == "MESH"] + mine
        lo = Vector((1e9,) * 3)
        hi = Vector((-1e9,) * 3)
        for o in allm:
            for c in o.bound_box:
                w = o.matrix_world @ Vector(c)
                lo = Vector(map(min, lo, w))
                hi = Vector(map(max, hi, w))
        ctr = (lo + hi) / 2
        rad = (hi - lo).length / 2
        cam.data.ortho_scale = rad * 2.1
        for which, show in (("orig", refs), ("meshy", mine)):
            for o in bpy.data.objects:
                if o.type == "MESH":
                    o.hide_render = o not in show
            for yaw in (0, 90, 180, 270):
                el = math.radians(25)
                a = math.radians(yaw)
                d = Vector((math.sin(a) * math.cos(el), -math.cos(a) * math.cos(el), math.sin(el)))
                cam.location = ctr + d * rad * 4
                cam.rotation_euler = (-d).to_track_quat("-Z", "Y").to_euler()
                scene.render.filepath = os.path.join(PREVIEW, "%s_%s_%03d.png" % (model, which, yaw))
                bpy.ops.render.render(write_still=True)
        for o in refs:
            bpy.data.objects.remove(o, do_unlink=True)
        for o in bpy.data.objects:
            o.hide_render = False


def drop_duplicates(ob):
    """The fire-only Guard Post came out of Meshy with TWO spear racks (one
    each side, separate pieces at Blender y < -0.6 and y > +0.6) and TWO masks
    (hung on the stone ring's outside at about +-14 degrees from +x and -x,
    the only geometry past the ring's 0.745 radius). Keep the +y rack and the
    -x mask; drop the others. Measured in the Meshy source frame, before the
    turn (Blender: z up, the ring centred on the origin)."""
    import bmesh
    me = ob.data
    bm = bmesh.new()
    bm.from_mesh(me)
    bmesh.ops.remove_doubles(bm, verts=bm.verts[:], dist=1e-4)
    bm.faces.ensure_lookup_table()
    gone = []
    rack = mask = 0
    for f in bm.faces:
        c = f.calc_center_median()
        r = math.hypot(c.x, c.y)
        a = math.degrees(math.atan2(c.y, c.x))
        if c.y < -0.6:
            gone.append(f)
            rack += 1
        elif r > 0.745 and -20.0 < a < 45.0:
            gone.append(f)
            mask += 1
    bmesh.ops.delete(bm, geom=gone, context="FACES")
    bmesh.ops.delete(bm, geom=[v for v in bm.verts if not v.link_faces], context="VERTS")
    bm.to_mesh(me)
    bm.free()
    me.update()
    print("PROP_DROP rack faces %d, mask faces %d; %d faces left" % (rack, mask, len(me.polygons)))


def components(me):
    """Connected-piece label per vertex (by edges)."""
    import bmesh
    bm = bmesh.new()
    bm.from_mesh(me)
    bm.verts.ensure_lookup_table()
    lab = -np.ones(len(bm.verts), int)
    k = 0
    for v in bm.verts:
        if lab[v.index] >= 0:
            continue
        st = [v]
        lab[v.index] = k
        while st:
            u = st.pop()
            for e in u.link_edges:
                w = e.other_vert(u)
                if lab[w.index] < 0:
                    lab[w.index] = k
                    st.append(w)
        k += 1
    bm.free()
    return lab


SAIL_PY = r"""
import sys, json, numpy as np
sys.path.insert(0, sys.argv[1] + "/tools")
import gallery_models as GM
gd = sys.argv[1] + "/gamedata/models"
verts, uvs, objs = GM.parse_obj(gd + "/models0-0.obj")
scales = json.load(open(gd + "/models0-0_scales.json"))["scales"]
fl = objs["obj090"]
allv = np.array([verts[v - 1] for m, f in fl if m != "pop_pick" for v, _ in f])
lo, hi = allv.min(0), allv.max(0)
o = np.array([(lo[0] + hi[0]) / 2, lo[1], (lo[2] + hi[2]) / 2])
k = scales["obj090"] / 65536.0
p = np.array([verts[v - 1] for m, f in fl if m == "pop_anim_84" for v, _ in f])
q = (p - o) * k
q[:, 0] *= -1
c = (q.min(0) + q.max(0)) / 2
print(json.dumps({"centre": [round(float(x), 4) for x in c],
                  "half": round(float((q.max(0) - q.min(0))[:2].max() / 2), 4)}))
"""


def measure_sail():
    """The original windmill's sail: obj090's two faces on ANIBL block 84 (the
    square the turning sail is painted on), in the game frame. Run in the
    system python (gallery_models needs PIL, which Blender's lacks)."""
    r = subprocess.run(["python3", "-c", SAIL_PY, ROOT], check=True, capture_output=True, text=True)
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print("ORIG_SAIL obj090 block-84 square centre %s half-width %.3f" % (out["centre"], out["half"]))
    return out


def measure_obelisk():
    """The original obelisk's turning shell (vertices 21..36 of obj001) and its
    angle in each keyframe, in the game frame (export_reference.py --morph)."""
    import tempfile
    p = os.path.join(tempfile.mkdtemp(prefix="obelisk_"), "m.json")
    subprocess.run(["python3", os.path.join(ROOT, "tools", "blender", "export_reference.py"),
                    "--morph", p, "obj001"] + OBELISK_FRAMES, check=True, stdout=subprocess.DEVNULL)
    d = json.load(open(p))
    Bs = np.array(d["verts"])
    H = Bs[:, 1].max()
    moved = np.zeros(len(Bs), bool)
    for fr in OBELISK_FRAMES:
        F = np.array(d["frames"][fr])
        a = np.degrees(np.arctan2(F[:, 2], F[:, 0]) - np.arctan2(Bs[:, 2], Bs[:, 0]))
        moved |= np.abs((a + 180) % 360 - 180) > 1.0
    shell = np.where(moved)[0]
    body = np.where(~moved)[0]
    ref = np.degrees(np.arctan2(Bs[body[4:8], 2], Bs[body[4:8], 0]))   # a body corner ring
    angles = {}
    for fr in OBELISK_FRAMES:
        F = np.array(d["frames"][fr])
        a = np.degrees(np.arctan2(F[shell, 2], F[shell, 0]))
        # the shell's turn against the body corners, as a signed angle
        d0 = (a[0] - np.degrees(np.arctan2(Bs[shell[0], 2], Bs[shell[0], 0])))
        angles[fr] = a
    # angle relative to the obj002 pose (where the shell lines up with the body)
    a2 = np.degrees(np.arctan2(np.array(d["frames"]["obj002"])[shell, 2], np.array(d["frames"]["obj002"])[shell, 0]))
    out = {}
    for fr in OBELISK_FRAMES:
        diff = (angles[fr] - a2 + 180) % 360 - 180
        out[fr] = round(float(np.median(diff)), 2)
    band = (round(float(Bs[shell, 1].min() / H), 3), round(float(Bs[shell, 1].max() / H), 3))
    print("ORIG_OBELISK shell %d of %d vertices, band %s of the height, angles vs obj002 %s"
          % (len(shell), len(Bs), band, out))
    return {"band": band, "angles": out}


ORIG_OBELISK = measure_obelisk()
ORIG_SAIL = measure_sail()
bpy.ops.wm.read_factory_settings(use_empty=True)
TRIBES = tribe_colours()
only = [t.strip() for t in os.environ.get("PROPS_ONLY", "").split(",") if t.strip()]
for nm, cf in PROPS.items():
    if only and nm not in only:
        continue
    fit(nm, cf, TRIBES)
print("PROPS_OK")
