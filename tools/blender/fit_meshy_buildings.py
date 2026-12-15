# ASCENSION MESHY BUILDINGS (OURS) - fits the Meshy generations of the seven
# non-dwelling buildings into the game's model frame, the way fit_meshy_hut.py
# fits the small hut, and writes what render/AscensionModels.gd loads for
# Settings.hut_model = "meshy". Our own assets: exempt from CLAUDE.md rule 3 for
# now; the raw Meshy models are kept locally and not committed
# (ascension/meshy/README.md, .gitignore). Blender 5.0.1:
#
#   /Applications/Blender.app/Contents/MacOS/Blender --background \
#       --python tools/blender/fit_meshy_buildings.py
#
#   env BUILDINGS_ONLY=guardtower,temple   fit only these (default: all seven)
#   env BUILDINGS_SRC_<name>=<glb>         per-building source override, e.g.
#       BUILDINGS_SRC_guardtower=ascension/meshy/guardtower_concept_v3/x.glb
#       (default: ascension/meshy/<folder>/<file> below, else the main
#       checkout's copy) - swapping a regenerated model in is a re-run
#   env BUILDINGS_OUT_<name>=<stem>        write <stem>.glb / <stem>.json and
#       material <stem minus _meshy>_tribe instead (an A/B copy beside the default)
#
# The boat hut is finished by add_boathut_slip.py (a wide arch in the +z wall, the
# water side, and a plank slipway out of it), called at the end of its fit.
#
# Writes, per building <name> (guardtower, boathut, balloonhut, spyhut, temple,
# firewarriorhut, warriorhut):
#   ascension_data/models/<name>_meshy.glb   node "objNNN" (the BLUE tribe's
#        model), one material "<name>_tribe" (2048^2 JPEG albedo), COLOR_0 = 1
#   ascension_data/models/<name>_tribe_normal.png   1024^2 OBJECT-space
#        normal map in the game frame, baked from Meshy's tangent-space map
#   ascension_data/models/<name>_meshy.json   the tribe recolour (mask, luma
#        range, the four tribes' colours - the hut's own, from texpage-0's emblem
#        tiles), the fit, the discs and the checks below
#
# WHICH MODELS (docs/formats/models.md "the id space"; the engine building table
# in gamedata/smoke/smoke.json `buildings`, per_tribe = shape + tribe): four per
# building, one per tribe, blue first - guard tower obj117..120, boat house
# obj121..124, balloon hut obj125..128, spy hut obj129..132, temple (preacher)
# obj133..136, firewarrior hut obj137..140, warrior hut obj141..144. The game
# draws this ONE mesh for all four, recoloured per tribe by its panel shader.
#
# THE FIT (as fit_meshy_hut.py). The original (export_reference.py: ModelLoader's
# frame, mirrored in x, centred on x/z, base y = 0, one unit = one cell) has its
# decoded DOOR point (smoke.json `doors`, BuildingSmoke.door_local: x negated) on
# the -z side for all seven. Every Meshy model has its entrance toward Blender -Y
# = game +z, so it is turned a HALF-TURN about the vertical (a rotation, not a
# mirror: the glyphs still read the right way round), then scaled per axis onto
# the original's x/z bounding box and seated on y = 0. HEIGHT: the original's
# height where that keeps the model's proportions within 25% of Meshy's, else
# clamped to 0.8 / 1.25 x the mean horizontal scale (the spy hut and balloon hut
# would otherwise be squashed to 0.68 / 0.73 of their shape).
#
# THE DOORWAY check: horizontal rays from the door side (-z) toward +z at 0.15,
# 0.3 and 0.45 cells, across x; the doorway is where they reach deepest. Printed
# and stored (json "doorway") beside the decoded door point.
#
# GLYPHS. Meshy painted each building's glyph (its build icon, blue on a sage
# disc) a little off-centre. Every glyph disc is found in 3D - the albedo's blue
# figure texels, mapped to the surface through the UVs, clustered, and the disc
# grown over the sage around them - and the centred emblem
# (ascension/meshy/<folder>/<name>_emblem_centred.png) is baked over it, flat to
# the wall, with the same selected-to-active EMIT bake as edit_warriorhut.py.
# Meshy's normal map is flattened under each disc first, so the old glyph's
# relief does not show through the new one. Each disc is GROWN first (grow_discs:
# 1.55x Meshy's radius, about the original's proportion of the wall, so the glyph
# reads from the game camera), and the bake projects it along the disc normal
# through a cage. The warrior hut's glyphs (first baked by edit_warriorhut.py)
# are re-baked bigger the same way, from its warrior_glyph_disc.png.
#
# ROOF CAPS (paint_caps). The original's tribe colour sits on the roof TIP
# (tile 2,28's ring round the tip cone on six of the seven; the guard tower's
# whole cap). Every roof apex in ROOF_CAPS gets dyed thatch bands and a striped
# finial in pure blue, an EMIT bake on the model's own UVs, so the owner shows
# from the high game camera on every side.
#
# TRIBE MASK. The shader recolours texels whose sRGB blueness b - max(r, g)
# passes MASK_LO..MASK_HI. Everything blue that is not a glyph disc, a dyed roof
# band (or, on the spy hut, its painted roof stripes) is pulled under MASK_LO in
# the albedo, so
# sky-blue highlights, blue-grey wood and stray Meshy brush noise never take a
# tribe colour; the counts are printed.
import bpy, bmesh, os, sys, json, math, subprocess
import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import meshy_tone    # noqa: E402  (the wood and thatch colour grade, numpy only)
from mathutils import Matrix, Vector
from mathutils.geometry import closest_point_on_tri

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
# the main checkout: the uncommitted Meshy downloads live there, not in a worktree
MAIN = os.path.normpath(os.path.join(ROOT, *([".."] * 3))) \
    if os.sep + ".claude" + os.sep + "worktrees" + os.sep in ROOT else ROOT
OUT_DIR = os.path.join(ROOT, "ascension_data", "models")
TEXPAGE = os.path.join(ROOT, "gamedata", "models", "texpage-0.png")
SMOKE = os.path.join(ROOT, "gamedata", "smoke", "smoke.json")

# name: (blue model, folder, glb, emblem png (in that folder, or a path under
# ascension/meshy/) or None, keep blue above this fraction of the height
# (painted stripes) or None)
#
# THE GUARD TOWERS. Three Meshy towers, all for obj117..120: "guardtower" (v4,
# slim, the stairs inside the shaft - what hut_model "meshy" draws),
# "guardtower_v3" (the stairs in a wider shaft; hut_model "meshy_v3") and
# "guardtower_v1" (the squat first tower; hut_model "meshy_v1"). v3 and v4 are
# twice as tall as they are wide where the original is 1.75:1, so a bbox fit
# would halve them; they are scaled UNIFORMLY instead (LOOKOUT below), by the
# one height that matters to play: the floor of the lookout cabin is put on
# the man's SHAPES marker 1, 480 units = 1.875 cells up
# (docs/engine/guard-tower.md: the marker is the floor of the top bowl). The
# floor's height as a fraction of each Meshy model was read off downward rays
# near the axis (the first upward-facing surface under the roof's underside, the
# same on five rays): v4 0.660, v3 0.639. v1 keeps the bbox fit; its cabin floor
# lands at 1.561, 0.31 under the marker (printed by BLD_TOWER).
MARKER_Y = 480.0 / 256.0
# A game-frame (x, z) nudge after centring, where Meshy's outline differs from
# the original's footprint. The balloon hut's footprint is an L (SHAPES record
# 47): the two cells beside the ramp, at the pen's -z/+x corner, are not its
# own. The original's pen is chamfered there; Meshy's octagonal pen put a post
# 0.33 cell into that notch, so the model moves 0.35 toward +z, where the
# footprint has ~0.96 cell of room past the original's box.
SHIFT = {"balloonhut": (0.0, 0.35)}
LOOKOUT = {"guardtower": 0.660, "guardtower_v3": 0.639}
BUILDINGS = {
    "guardtower": (117, "guardtower_concept_v4", "guardtower_v4_3d.glb",
                   "guardtower_concept_v1/guardtower_emblem_centred.png", None),
    "guardtower_v3": (117, "guardtower_concept_v3", "guardtower_v3_3d.glb",
                      "guardtower_concept_v1/guardtower_emblem_centred.png", None),
    "guardtower_v1": (117, "guardtower_concept_v1", "guardtower_3d.glb", "guardtower_emblem_centred.png", None),
    "boathut": (121, "boathut_concept_v1", "boathut_3d.glb", "boathut_emblem_centred.png", None),
    "balloonhut": (125, "balloonhut_concept_v1", "balloonhut_3d.glb", "balloonhut_emblem_centred.png", None),
    "spyhut": (129, "spyhut_concept_v1", "spyhut_3d.glb", "spyhut_emblem_centred.png", 0.6),
    "temple": (133, "temple_concept_v1", "temple_3d.glb", "temple_emblem_centred.png", None),
    "firewarriorhut": (137, "firewarriorhut_concept_v1", "firewarriorhut_3d.glb",
                       "firewarriorhut_emblem_centred.png", None),
    "warriorhut": (141, "warriorhut_edit_v1", "warriorhut_edit_v1.glb", "warrior_glyph_disc.png", None),
}

ALBEDO_PX = 2048
NORMAL_BAKE_PX = 2048
NORMAL_PX = 1024
POS_PX = 1024                  # the texel -> surface position map
MASK_LO, MASK_HI = 10.0 / 255.0, 24.0 / 255.0
FIGURE = 40.0 / 255.0          # a glyph figure texel: blueness above this (per building below)
# Meshy painted the balloon hut's glyphs a dull teal (blueness peaks at 38/255)
FIGURE_OF = {"balloonhut": 16.0 / 255.0}
EMBLEM_TILE = 16
CELL_PX, TILE_PX, TEX_COLS = 34, 32, 8
DARK_RATIO = 0.55
H_CLAMP = (0.8, 1.25)
DISC_GROW = 1.12               # cover Meshy's disc and its rim
# READABLE GLYPHS (grow_discs): every disc GLYPH_GROW x the radius Meshy
# painted it at; per building, {disc index (BLD_DISC order): (scale, lift up
# the wall in cells)} where a post, window or eave is in the way
GLYPH_GROW = 1.55
GLYPH_FIT_OF = {
    # the gate glyph hangs on a lintel between the gate posts: 1.55x ran it
    # over both posts and out past them over the open gate
    "warriorhut": {1: (1.2, 0.0)},
}
# TRIBE-DYED ROOF TIPS (paint_caps). Per building, each roof: its apex (game
# x, z), the finial's radius (the knob above the thatch, painted in stripes;
# 0 = none) and the dyed thatch bands as (inner, outer) horizontal distance
# from the apex, in cells. Apexes and radii read off downward rays over the
# fitted model (the roof's height profile; the finial is where it steps).
ROOF_CAPS = {
    "guardtower": [{"apex": (-0.01, -0.09), "finial": 0.08, "bands": [(0.11, 0.22), (0.33, 0.42)]}],
    "guardtower_v3": [{"apex": (-0.03, 0.07), "finial": 0.08, "bands": [(0.11, 0.22), (0.33, 0.42)]}],
    "guardtower_v1": [{"apex": (-0.10, 0.0), "finial": 0.08, "bands": [(0.11, 0.26), (0.46, 0.58)]}],
    "boathut": [{"apex": (0.14, 0.64), "finial": 0.07, "bands": [(0.09, 0.32), (0.62, 0.76)]}],
    "balloonhut": [{"apex": (-1.69, 1.01), "finial": 0.12, "bands": [(0.13, 0.31), (0.55, 0.66)]}],
    "spyhut": [{"apex": (-0.08, 0.0), "finial": 0.07, "bands": []}],
    "temple": [{"apex": (0.01, 0.44), "finial": 0.22, "bands": [(0.24, 0.50), (0.86, 1.00)]}],
    "firewarriorhut": [{"apex": (0.03, 0.69), "finial": 0.0, "bands": [(0.0, 0.24), (0.52, 0.64)]},
                       {"apex": (1.51, -1.15), "finial": 0.0, "bands": [(0.0, 0.14), (0.24, 0.31)]},
                       {"apex": (-1.53, -1.15), "finial": 0.0, "bands": [(0.0, 0.14), (0.24, 0.31)]}],
    "warriorhut": [{"apex": (-0.90, 0.50), "finial": 0.05, "bands": [(0.06, 0.19), (0.32, 0.41)]}],
}
CAP_WOBBLE = 0.05              # band-edge wobble (cells, peak to peak)
CAP_SOFT = 0.012               # band-edge softness (cells)
CAP_STRIPE = 0.06              # finial stripe period (cells of height)
CAP_LUMA = (0.0, 0.28)         # thatch linear luminance -> the paint's ramp
CAP_DARK = (30 / 255, 48 / 255, 150 / 255)     # sRGB: the glyphs' dark blue...
CAP_BRIGHT = (78 / 255, 118 / 255, 236 / 255)  # ...and bright blue


def G(v):
    """Blender (x, y, z) -> glTF/game (x, z, -y)."""
    return np.stack([v[..., 0], v[..., 2], -v[..., 1]], axis=-1)


def B(v):
    """game (x, y, z) -> Blender (x, -z, y)."""
    return Vector((float(v[0]), float(-v[2]), float(v[1])))


def verts_game(ob):
    return G(np.array([tuple(v.co) for v in ob.data.vertices]))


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


def image_px(img):
    w, h = img.size
    return np.array(img.pixels[:], dtype=np.float32).reshape(h, w, img.channels)


def select_only(obs, active):
    for o in bpy.context.scene.objects:
        o.select_set(False)
    for o in obs:
        o.select_set(True)
    bpy.context.view_layer.objects.active = active


def tribe_colours():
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


def position_map(ob, px):
    """Per texel of a px^2 map of the UV square: the surface point (game frame)
    and face normal that texel paints, and a coverage mask."""
    me = ob.data
    me.calc_loop_triangles()
    uvl = me.uv_layers.active.data
    P = np.zeros((px, px, 3), np.float32)
    N = np.zeros((px, px, 3), np.float32)
    M = np.zeros((px, px), bool)
    co = np.array([tuple(v.co) for v in me.vertices])
    for lt in me.loop_triangles:
        uv = np.array([tuple(uvl[li].uv) for li in lt.loops]) * px     # x right, y up
        p3 = G(co[list(lt.vertices)])
        x0, y0 = np.floor(uv.min(0)).astype(int)
        x1, y1 = np.ceil(uv.max(0)).astype(int)
        x0, y0 = max(x0, 0), max(y0, 0)
        x1, y1 = min(x1, px - 1), min(y1, px - 1)
        if x1 < x0 or y1 < y0:
            continue
        xs, ys = np.meshgrid(np.arange(x0, x1 + 1) + 0.5, np.arange(y0, y1 + 1) + 0.5)
        a, b, c = uv
        den = (b[1] - c[1]) * (a[0] - c[0]) + (c[0] - b[0]) * (a[1] - c[1])
        if abs(den) < 1e-12:
            continue
        l0 = ((b[1] - c[1]) * (xs - c[0]) + (c[0] - b[0]) * (ys - c[1])) / den
        l1 = ((c[1] - a[1]) * (xs - c[0]) + (a[0] - c[0]) * (ys - c[1])) / den
        l2 = 1 - l0 - l1
        ins = (l0 >= -0.01) & (l1 >= -0.01) & (l2 >= -0.01)
        if not ins.any():
            continue
        pts = l0[..., None] * p3[0] + l1[..., None] * p3[1] + l2[..., None] * p3[2]
        iy, ix = np.nonzero(ins)
        ry, rx = iy + y0, ix + x0                         # row = v (bottom-up, as Blender pixels)
        P[ry, rx] = pts[iy, ix]
        N[ry, rx] = G(np.array(tuple(lt.normal)))
        M[ry, rx] = True
    return P, N, M


def resample(a, px):
    """Nearest resample of an (h, w, ...) array to (px, px, ...)."""
    h = a.shape[0]
    idx = (np.arange(px) * h // px)
    return a[idx][:, idx]


def components(pts, voxel):
    """Connected components of points on a voxel grid (26-neighbourhood)."""
    keys = np.floor(pts / voxel).astype(int)
    cells = {}
    for i, k in enumerate(map(tuple, keys)):
        cells.setdefault(k, []).append(i)
    label = {}
    comps = []
    for k in cells:
        if k in label:
            continue
        stack, members = [k], []
        label[k] = len(comps)
        while stack:
            c = stack.pop()
            members.extend(cells[c])
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for dz in (-1, 0, 1):
                        n = (c[0] + dx, c[1] + dy, c[2] + dz)
                        if n in cells and n not in label:
                            label[n] = len(comps)
                            stack.append(n)
        comps.append(np.array(members))
    return comps


def find_discs(A, P, N, M, height, figure=FIGURE):
    """The glyph discs: clusters of strong-blue FIGURE texels, each grown over
    the sage disc round it. A is the sRGB albedo at the position map's size."""
    blue = A[..., 2] - np.maximum(A[..., 0], A[..., 1])
    fig = M & (blue > figure)
    # sage: pale green-grey, green the largest channel, low saturation
    mx, mn = A.max(-1), A.min(-1)
    sage = M & (A[..., 1] >= A[..., 0]) & (A[..., 1] >= A[..., 2]) & (mx - mn < 0.22) & (mx > 0.35)
    fp, fn = P[fig], N[fig]
    sp = P[sage]
    discs = []
    if len(fp) == 0:
        return discs, fig, sage
    for comp in components(fp, 0.04 * height):
        pts = fp[comp]
        if len(pts) < 30:
            continue
        c0 = pts.mean(0)
        ext = np.percentile(np.linalg.norm(pts - c0, axis=1), 95)
        print("BLD_COMP %d px at %s reach %.3f (glyph if %.3f..%.3f)" % (
            len(pts), np.round(c0, 2), ext, 0.01 * height, 0.12 * height))
        if ext > 0.12 * height or ext < 0.01 * height:
            continue          # a stripe or a speck, not a glyph figure
        n = fn[comp].mean(0)
        n /= max(np.linalg.norm(n), 1e-6)
        # grow over the sage within 2.2x the figure's reach, on the same wall
        near = sp[(np.linalg.norm(sp - c0, axis=1) < 2.2 * ext)
                  & (np.abs((sp - c0) @ n) < 0.6 * ext)]
        if len(near) < 0.5 * len(pts):
            continue          # no sage disc round it: blue trim, not a glyph
        allp = np.vstack([pts, near]) if len(near) else pts
        c = allp.mean(0)
        r = np.percentile(np.linalg.norm(allp - c, axis=1), 97)
        # plane: PCA of the disc, normal signed to face outward
        u, s, vt = np.linalg.svd(allp - c, full_matrices=False)
        pn = vt[2] if vt[2] @ n > 0 else -vt[2]
        discs.append({"centre": c, "normal": pn, "radius": r * DISC_GROW,
                      "figure_px": int(len(pts)), "sage_px": int(len(near))})
    return discs, fig, sage


def disc_mask(P, M, discs, slack=1.05):
    m = np.zeros(M.shape, bool)
    for d in discs:
        rel = P - d["centre"]
        along = rel @ d["normal"]
        rad = np.linalg.norm(rel - along[..., None] * d["normal"], axis=-1)
        m |= M & (rad < d["radius"] * slack) & (np.abs(along) < 0.5 * d["radius"])
    return m


def grow_discs(name, discs):
    """Enlarge every glyph disc to GLYPH_GROW x the radius Meshy painted it at,
    so the glyph reads from the game camera: about the original's proportion
    (its glyph panels span ~70% of the wall's height; Meshy's discs ~45%). Kept
    clear of the other discs; GLYPH_FIT_OF moves or resizes a disc whose wall
    has a post, window or eave in the way (each checked by eye in a render)."""
    for i, d in enumerate(discs):
        r0 = d["radius"]
        k, lift = GLYPH_FIT_OF.get(name, {}).get(i, (GLYPH_GROW, 0.0))
        cap = k * r0
        for j, e in enumerate(discs):
            if j != i:
                gap = float(np.linalg.norm(e["centre"] - d["centre"]))
                cap = min(cap, 0.5 * gap - 0.02)
        d["radius0"] = r0
        d["radius"] = cap
        if lift:
            up = np.array([0.0, 1.0, 0.0])
            up = up - d["normal"] * (up @ d["normal"])
            d["centre"] = d["centre"] + lift * up / np.linalg.norm(up)
        print("BLD_GROW %s disc %d at %s r %.3f -> %.3f (x%.2f), lifted %.3f" % (
            name, i, np.round(d["centre"], 2), r0, cap, cap / r0, lift))


def roof_y(ob, ax, az, rho):
    """Median height of the top surface over a ring of radius rho round (ax, az)."""
    ys = []
    for k in range(8):
        a = k * math.pi / 4
        hit, loc, _, _ = ob.ray_cast(B((ax + rho * math.cos(a), 20.0, az + rho * math.sin(a))), B((0, -1, 0)))
        if hit:
            ys.append(loc.z)
    return float(np.median(ys)) if ys else 0.0


class _Nodes:
    """A small expression builder over shader Math / MapRange nodes."""
    def __init__(self, nt):
        self.nt = nt

    def math(self, op, a, b=None, clamp=False):
        n = self.nt.nodes.new("ShaderNodeMath")
        n.operation = op
        n.use_clamp = clamp
        for i, v in enumerate((a, b)):
            if v is None:
                continue
            if isinstance(v, (int, float)):
                n.inputs[i].default_value = float(v)
            else:
                self.nt.links.new(v, n.inputs[i])
        return n.outputs[0]

    def window(self, x, a, b, soft):
        """~1 for a < x < b, smooth edges `soft` wide."""
        def step(lo, hi):
            m = self.nt.nodes.new("ShaderNodeMapRange")
            m.interpolation_type = "SMOOTHSTEP"
            self.nt.links.new(x, m.inputs["Value"])
            m.inputs["From Min"].default_value = lo
            m.inputs["From Max"].default_value = hi
            return m.outputs["Result"]
        return self.math("MULTIPLY", step(a - soft, a + soft), self.math("SUBTRACT", 1.0, step(b - soft, b + soft)))


def paint_caps(name, ob, alb, scene):
    """Dye the roof tips in the tribe's colour, as the original's tip cones
    carry it (tile 2,28 - a blue ring painted round each tip; the guard tower's
    whole cap and its platform are blue): an EMIT bake of the albedo with
    ring BANDS of dyed thatch round each roof apex (ROOF_CAPS) and the finial
    above it painted in stripes, both in strong pure blue so the tribe mask
    takes them. The thatch's own luminance drives the paint's dark-to-bright
    ramp, so the strands survive the dye; a low-frequency noise wobbles each
    band's edges like brushed paint. Returns the painted texels (float mask)."""
    caps = ROOF_CAPS.get(name, [])
    if not caps:
        return None
    mat = bpy.data.materials.new("capdye")
    mat.use_nodes = True
    nt = mat.node_tree
    nt.nodes.clear()
    X = _Nodes(nt)
    out = nt.nodes.new("ShaderNodeOutputMaterial")
    em = nt.nodes.new("ShaderNodeEmission")
    tex = nt.nodes.new("ShaderNodeTexImage")
    tex.image = alb
    tc = nt.nodes.new("ShaderNodeTexCoord")
    geo = nt.nodes.new("ShaderNodeNewGeometry")
    sp = nt.nodes.new("ShaderNodeSeparateXYZ")
    nt.links.new(tc.outputs["Object"], sp.inputs[0])
    spn = nt.nodes.new("ShaderNodeSeparateXYZ")
    nt.links.new(geo.outputs["Normal"], spn.inputs[0])
    noise = nt.nodes.new("ShaderNodeTexNoise")
    noise.inputs["Scale"].default_value = 7.0
    noise.inputs["Detail"].default_value = 3.0
    nt.links.new(tc.outputs["Object"], noise.inputs["Vector"])
    wob = X.math("MULTIPLY", X.math("SUBTRACT", noise.outputs["Fac"], 0.5), CAP_WOBBLE)
    bx, by, bz = sp.outputs[0], sp.outputs[1], sp.outputs[2]
    up = spn.outputs[2]
    roof_ok = X.math("GREATER_THAN", up, 0.2)
    mask = None
    finial = None
    info = []
    for cap in caps:
        ax, az, fin_r, bands = cap["apex"][0], cap["apex"][1], cap["finial"], cap["bands"]
        dx = X.math("SUBTRACT", bx, float(ax))
        dy = X.math("SUBTRACT", by, float(-az))
        rho = X.math("SQRT", X.math("ADD", X.math("MULTIPLY", dx, dx), X.math("MULTIPLY", dy, dy)))
        rho_w = X.math("ADD", rho, wob)
        top = roof_y(ob, ax, az, 0.0)
        ci = {"apex": [ax, az], "top": round(top, 3), "bands": []}
        for (a, b) in bands:
            # on the roof: facing up, and above the eave of the band's outer edge
            zmin = roof_y(ob, ax, az, b + 0.05) - 0.06
            m = X.math("MULTIPLY", X.window(rho_w, a, b, CAP_SOFT),
                       X.math("MULTIPLY", roof_ok, X.math("GREATER_THAN", bz, zmin)))
            mask = m if mask is None else X.math("MAXIMUM", mask, m)
            ci["bands"].append([a, b, round(zmin, 3)])
        if fin_r:
            zf = roof_y(ob, ax, az, fin_r + 0.03) - 0.03
            f = X.math("MULTIPLY", X.math("LESS_THAN", rho, fin_r),
                       X.math("GREATER_THAN", bz, zf))
            finial = f if finial is None else X.math("MAXIMUM", finial, f)
            ci["finial"] = [fin_r, round(zf, 3)]
        info.append(ci)
        print("BLD_CAP %s apex (x %.2f, z %.2f) top %.3f bands %s finial %s" % (
            name, ax, az, top, ci["bands"], ci.get("finial")))
    # the finial: stripes up its height (alternate dark / bright paint)
    stripe = X.math("GREATER_THAN", X.math("SINE", X.math("MULTIPLY", bz, 2 * math.pi / CAP_STRIPE)), 0.0)
    # thatch luminance -> the paint's ramp position
    bw = nt.nodes.new("ShaderNodeRGBToBW")
    nt.links.new(tex.outputs["Color"], bw.inputs[0])
    t = nt.nodes.new("ShaderNodeMapRange")
    nt.links.new(bw.outputs[0], t.inputs["Value"])
    t.inputs["From Min"].default_value = CAP_LUMA[0]
    t.inputs["From Max"].default_value = CAP_LUMA[1]
    tt = t.outputs["Result"]
    if finial is not None:
        # on the finial the stripes decide the ramp (grain kept at a third)
        fin_t = X.math("ADD", X.math("MULTIPLY", stripe, 0.75), X.math("MULTIPLY", tt, 0.25))
        tt = X.math("ADD", X.math("MULTIPLY", tt, X.math("SUBTRACT", 1.0, finial)),
                    X.math("MULTIPLY", fin_t, finial))
        mask = finial if mask is None else X.math("MAXIMUM", mask, finial)
    ramp = nt.nodes.new("ShaderNodeMix")
    ramp.data_type = "RGBA"
    nt.links.new(tt, ramp.inputs["Factor"])
    ramp.inputs["A"].default_value = tuple(c ** 2.2 for c in CAP_DARK) + (1.0,)
    ramp.inputs["B"].default_value = tuple(c ** 2.2 for c in CAP_BRIGHT) + (1.0,)
    mix = nt.nodes.new("ShaderNodeMix")
    mix.data_type = "RGBA"
    nt.links.new(mask, mix.inputs["Factor"])
    nt.links.new(tex.outputs["Color"], mix.inputs["A"])
    nt.links.new(ramp.outputs["Result"], mix.inputs["B"])
    nt.links.new(mix.outputs["Result"], em.inputs["Color"])
    nt.links.new(em.outputs[0], out.inputs["Surface"])

    # bake on the model's own UVs: once the dyed colour, once the mask
    saved = list(ob.data.materials)
    ob.data.materials.clear()
    ob.data.materials.append(mat)
    tgt = nt.nodes.new("ShaderNodeTexImage")
    nt.nodes.active = tgt
    scene.render.engine = "CYCLES"
    scene.cycles.samples = 4
    scene.cycles.device = "CPU"
    bk = scene.render.bake
    bk.use_selected_to_active = False
    bk.use_clear = True
    bk.margin = 4
    select_only([ob], ob)
    res = []
    for what in ("colour", "mask"):
        img = bpy.data.images.new("cap_" + what, ALBEDO_PX, ALBEDO_PX, alpha=False,
                                  float_buffer=(what == "mask"))
        if what == "colour":
            img.colorspace_settings.name = alb.colorspace_settings.name
        else:
            img.colorspace_settings.name = "Non-Color"
            nt.links.new(mask, em.inputs["Color"])
        tgt.image = img
        bpy.ops.object.bake(type="EMIT", margin=4, target="IMAGE_TEXTURES")
        res.append(image_px(img).copy())
        bpy.data.images.remove(img)
    ob.data.materials.clear()
    for m in saved:
        ob.data.materials.append(m)
    bpy.data.materials.remove(mat)
    col, msk = res
    m = msk[..., 0]
    A = image_px(alb)
    sel = m > 0.002
    A[sel, :3] = col[sel, :3]
    alb.pixels.foreach_set(A.ravel())
    alb.update()
    print("BLD_CAPS %s painted %d texels (%.2f%% of the albedo)" % (name, int((m > 0.5).sum()), 100 * (m > 0.5).mean()))
    return m, info


def emblem_disc_image(path):
    """The centred emblem's disc (rim included) as UV centre and radii; rows are
    bottom-up like Blender's pixels, so they are UV v directly."""
    img = bpy.data.images.load(path)
    A = image_px(img)
    bg = A[0, 0, :3]
    fg = np.abs(A[..., :3] - bg).sum(-1) > 0.06
    h, w = fg.shape
    yy, xx = np.nonzero(fg)
    cy, cx = (yy.min() + yy.max()) / 2, (xx.min() + xx.max()) / 2
    r = max(yy.max() - yy.min(), xx.max() - xx.min()) / 2 + 1
    return img, (cx / w, cy / h, r / w, r / h)


def make_disc(name, centre, normal, radius, mat, uvc, wall_pts):
    """A flat disc in front of the wall: its plane sits at the wall's outermost
    point under it (so a curved wall never pokes through), plus a hair."""
    radius = float(radius)
    n = Vector(tuple(normal))
    c = Vector(tuple(centre))
    if len(wall_pts):
        c = c + n * float(max(0.0, ((wall_pts - centre) @ normal).max()))
    up = Vector((0, 1, 0))                  # game up
    up = (up - n * up.dot(n))
    if up.length < 1e-3:
        up = Vector((0, 0, 1))
    up.normalize()
    right = up.cross(n)
    c = c + n * 0.004
    K = 64
    vs = [c] + [c + radius * (math.cos(2 * math.pi * k / K) * right + math.sin(2 * math.pi * k / K) * up)
                for k in range(K)]
    me = bpy.data.meshes.new(name)
    me.from_pydata([tuple(B(v)) for v in vs], [], [(0, 1 + k, 1 + (k + 1) % K) for k in range(K)])
    uvl = me.uv_layers.new()
    ucx, ucy, urx, ury = uvc
    for poly in me.polygons:
        for li in poly.loop_indices:
            vi = me.loops[li].vertex_index
            if vi == 0:
                uvl.data[li].uv = (ucx, ucy)
            else:
                a = 2 * math.pi * (vi - 1) / K
                uvl.data[li].uv = (ucx + urx * math.cos(a), ucy + ury * math.sin(a))
    me.materials.append(mat)
    ob = bpy.data.objects.new(name, me)
    bpy.context.collection.objects.link(ob)
    return ob, float(((wall_pts - centre) @ normal).max()) if len(wall_pts) else 0.0


def doorway_scan(ob, lo, hi):
    """Depth of horizontal rays from the -z side toward +z, per x, at three heights."""
    xs = np.linspace(lo[0] + 0.05, hi[0] - 0.05, 41)
    depth = []
    for x in xs:
        d = []
        for y in (0.15, 0.3, 0.45):
            o = B((x, y, lo[2] - 1.0))
            hit, loc, nrm, _ = ob.ray_cast(o, B((0, 0, 1)))
            d.append(-loc.y if hit else hi[2] + 1.0)        # game z of the first hit; a miss: past the back
        depth.append(float(np.median(d)))
    return xs, np.array(depth)


VOXEL = 0.007                  # lowpoly_bake: the closed-shell remesh, Blender units


def lowpoly_bake(src, target_tris, out_glb, px=2048, voxel=True, ray=0.08, cage=0.03, uv_angle=66, band=None):
    """A raw Meshy model far over the triangle budget (the boat hut v3 is ~2M
    faces): collapse-decimate a copy to ~target_tris, unwrap it afresh, and bake
    the original's albedo and tangent-space normals onto it (selected to
    active). Writes a one-material glb (albedo + normal map, the shape the fit
    reads) and returns its path."""
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    hi = import_glb(src)
    hi.name = "hi"
    n_hi = sum(len(p.vertices) - 2 for p in hi.data.polygons)
    lo = hi.copy()
    lo.data = hi.data.copy()
    lo.name = "lo"
    bpy.context.collection.objects.link(lo)
    select_only([lo], lo)
    # a straight collapse of ~2M thin, open shells to 8k shreds the thatch and
    # the plank ramp (holes): a voxel remesh first gives one closed shell
    if voxel:
        lo.data.remesh_voxel_size = VOXEL
        bpy.ops.object.voxel_remesh()
    print("LOWPOLY voxel remesh %.4f -> %d tris" % (VOXEL, sum(len(p.vertices) - 2 for p in lo.data.polygons)))
    md = lo.modifiers.new("dec", "DECIMATE")
    md.decimate_type = "COLLAPSE"
    if band:
        # `band` = (z_lo, z_hi, outside_weight): a vertex group that is 1 inside the
        # Blender-z band and `outside_weight` elsewhere, so the collapse spends its
        # budget there (the guard towers' lookout lattice, guardtower v2).
        vg = lo.vertex_groups.new(name="keep")
        ins = [v.index for v in lo.data.vertices if band[0] <= v.co.z <= band[1]]
        out = [v.index for v in lo.data.vertices if not (band[0] <= v.co.z <= band[1])]
        vg.add(ins, 1.0, "REPLACE")
        vg.add(out, float(band[2]), "REPLACE")
        md.vertex_group = "keep"
        md.vertex_group_factor = 1.0
    n_vox = sum(len(p.vertices) - 2 for p in lo.data.polygons)
    md.ratio = min(1.0, target_tris / float(n_vox))
    md.use_collapse_triangulate = True
    bpy.ops.object.modifier_apply(modifier=md.name)
    n_lo = sum(len(p.vertices) - 2 for p in lo.data.polygons)
    print("LOWPOLY decimated %d -> %d tris" % (n_hi, n_lo))
    while lo.data.uv_layers:
        lo.data.uv_layers.remove(lo.data.uv_layers[0])
    lo.data.uv_layers.new(name="UVMap")
    bpy.ops.object.mode_set(mode="EDIT")
    bpy.ops.mesh.select_all(action="SELECT")
    bpy.ops.uv.smart_project(angle_limit=math.radians(uv_angle), island_margin=0.004)
    bpy.ops.object.mode_set(mode="OBJECT")
    # the low mesh's material: two target images to bake into
    mat = bpy.data.materials.new("lowmat")
    mat.use_nodes = True
    nt = mat.node_tree
    lo.data.materials.clear()
    lo.data.materials.append(mat)
    alb = bpy.data.images.new("lp_albedo", px, px, alpha=False)
    nrm = bpy.data.images.new("lp_normal", px, px, alpha=False)
    nrm.colorspace_settings.name = "Non-Color"
    ta = nt.nodes.new("ShaderNodeTexImage")
    ta.image = alb
    tn = nt.nodes.new("ShaderNodeTexImage")
    tn.image = nrm
    scene.render.engine = "CYCLES"
    scene.cycles.device = "CPU"
    scene.cycles.samples = 1
    b = scene.render.bake
    b.use_selected_to_active = True
    b.cage_extrusion = cage
    b.max_ray_distance = ray
    b.margin = 8
    b.use_clear = True
    for img_node, kind in ((ta, "DIFFUSE"), (tn, "NORMAL")):
        for o in bpy.context.scene.objects:
            o.select_set(False)
        hi.select_set(True)
        lo.select_set(True)
        bpy.context.view_layer.objects.active = lo
        nt.nodes.active = img_node
        if kind == "DIFFUSE":
            bpy.ops.object.bake(type="DIFFUSE", pass_filter={"COLOR"}, target="IMAGE_TEXTURES")
        else:
            bpy.ops.object.bake(type="NORMAL", normal_space="TANGENT", target="IMAGE_TEXTURES")
        print("LOWPOLY baked", kind)
    # final material: albedo + tangent normal map, as Meshy's own
    bsdf = next(n for n in nt.nodes if n.type == "BSDF_PRINCIPLED")
    nt.links.new(ta.outputs["Color"], bsdf.inputs["Base Color"])
    nm = nt.nodes.new("ShaderNodeNormalMap")
    nt.links.new(tn.outputs["Color"], nm.inputs["Color"])
    nt.links.new(nm.outputs["Normal"], bsdf.inputs["Normal"])
    bpy.data.objects.remove(hi, do_unlink=True)
    select_only([lo], lo)
    bpy.ops.export_scene.gltf(filepath=out_glb, use_selection=True, export_format="GLB",
                              export_image_format="AUTO", export_yup=True, export_apply=False)
    return out_glb


def fit(name, cfg, tribes, smoke, opts=None):
    """Fit one Meshy model. `opts` (tools/blender/fit_meshy_tribes.py, the
    per-tribe models) overrides: "model" (the original to fit into, default the
    cfg's blue one), "src", "matname", "out_glb", "out_json", and "plain": True
    keeps Meshy's own paint as it is - no glyph discs re-baked, no roof caps,
    no blue pulled under the mask (a per-tribe model is painted blue on
    purpose, all of it tribe colour) - and fits "inside" the original's box:
    one horizontal scale (a round plan stays round) and, where Meshy's
    proportions differ by more than H_CLAMP, the axis that would leave the box
    is the one reduced (a slim tower keeps the original's height and is
    narrower; a squat one keeps the width and is lower)."""
    opts = opts or {}
    first, folder, glb, emblem, stripes_above = cfg
    plain = bool(opts.get("plain"))
    model = opts.get("model", "obj%03d" % first)
    src = opts.get("src") or os.environ.get("BUILDINGS_SRC_" + name)
    if not src:
        src = os.path.join(ROOT, "ascension", "meshy", folder, glb)
        if not os.path.exists(src):
            src = os.path.join(MAIN, "ascension", "meshy", folder, glb)
    stem = os.environ.get("BUILDINGS_OUT_" + name) or (name + "_meshy")
    matname = opts.get("matname") or (stem[:-len("_meshy")] + "_tribe" if stem.endswith("_meshy") else stem + "_tribe")
    out_glb = opts.get("out_glb") or os.path.join(OUT_DIR, stem + ".glb")
    out_json = opts.get("out_json") or os.path.join(OUT_DIR, stem + ".json")
    out_nrm = os.path.join(OUT_DIR, matname + "_normal.png")
    if plain:
        emblem = None
    ref_path = os.path.join(ROOT, "ascension", "reference", model + ".glb")

    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    if not os.path.exists(ref_path):
        subprocess.run(["python3", os.path.join(ROOT, "tools", "blender", "export_reference.py"),
                        model, ref_path], check=True)
    ref = import_glb(ref_path)
    RV = G(np.array([tuple(v.co) for v in ref.data.vertices]))
    r_lo, r_hi = RV.min(0), RV.max(0)
    bpy.data.objects.remove(ref, do_unlink=True)

    if opts.get("lowpoly"):
        # a raw model far over the triangle budget: decimate it and bake its
        # albedo and normals onto the low mesh first (lowpoly_bake)
        src = lowpoly_bake(src, int(opts["lowpoly"]), out_glb[:-4] + "_low.glb",
                           voxel=opts.get("voxel", True), band=opts.get("band"))
        bpy.ops.wm.read_factory_settings(use_empty=True)
        scene = bpy.context.scene
    ob = import_glb(src)
    src_tris = sum(len(p.vertices) - 2 for p in ob.data.polygons)
    if not opts.get("no_turn"):
        ob.data.transform(Matrix.Rotation(math.pi, 4, "Z"))       # the half-turn
    V = verts_game(ob)
    lo, hi = V.min(0), V.max(0)
    span_z = opts.get("span_z")
    if name in LOOKOUT:
        k = MARKER_Y / (LOOKOUT[name] * (hi[1] - lo[1]))
        s = np.array([k, k, k])
    elif span_z:
        # one horizontal scale puts the model's whole z extent (the hut AND its
        # ramp) on span_z; height the original's, at most `tall` x that scale
        sh = float((span_z[1] - span_z[0]) / (hi[2] - lo[2]))
        s_y = min(float((r_hi[1] - r_lo[1]) / (hi[1] - lo[1])), float(opts.get("tall", 1.15)) * sh)
        s = np.array([sh, s_y, sh])
    elif plain:
        s = (r_hi - r_lo) / (hi - lo)
        sh = float(min(s[0], s[2]))
        s_y = float(s[1])
        if s_y > H_CLAMP[1] * sh:
            s_y = H_CLAMP[1] * sh            # squat: keep the width, lower it
        elif s_y < H_CLAMP[0] * sh:
            sh = s_y / H_CLAMP[0]            # slim: keep the height, narrower
        s = np.array([sh, s_y, sh])
    else:
        s = (r_hi - r_lo) / (hi - lo)
        hmean = (s[0] + s[2]) / 2
        s_y = float(np.clip(s[1], H_CLAMP[0] * hmean, H_CLAMP[1] * hmean))
        s = np.array([s[0], s_y, s[2]])
    ob.data.transform(Matrix.Diagonal((s[0], s[2], s[1], 1.0)))
    V = verts_game(ob)
    lo, hi = V.min(0), V.max(0)
    c = (lo + hi) / 2
    rc = (r_lo + r_hi) / 2
    sh = SHIFT.get(name, (0.0, 0.0))
    zsh = (span_z[0] - lo[2]) if span_z else rc[2] - c[2] + sh[1]
    ob.data.transform(Matrix.Translation(B((rc[0] - c[0] + sh[0], -lo[1], zsh))))
    ob.data.update()
    ob.name = model
    ob.data.name = model
    V = verts_game(ob)
    lo, hi = V.min(0), V.max(0)
    height = float(hi[1])
    print("BLD_FIT %s %s scale(game xyz)=%s bbox %s %s ref %s %s src_tris=%d" % (
        name, model, np.round(s, 3), np.round(lo, 3), np.round(hi, 3),
        np.round(r_lo, 3), np.round(r_hi, 3), src_tris))

    # ---- the door
    dr = smoke["doors"][model][0]
    door = np.array([-dr["door"][0], dr["door"][1]])     # node-local (BuildingSmoke.door_local)
    xs, depth = doorway_scan(ob, lo, hi)
    # within 0.6 cell of the door's x, rays that hit something (a miss past the
    # side of a round wall is not a doorway)
    win = (np.abs(xs - door[0]) < 0.6) & (depth < hi[2] + 0.5)
    k = int(np.argmax(np.where(win, depth, -1e9)))
    print("BLD_DOOR %s door point (x %.3f, z %.3f); deepest -z ray within 0.6 cell at x %.3f reaches z %.3f "
          "(median over the front %.3f)" % (name, door[0], door[1], xs[k], depth[k], float(np.median(depth))))
    doorway = {"door": [round(float(door[0]), 3), round(float(door[1]), 3)],
               "deepest_x": round(float(xs[k]), 3), "deepest_z": round(float(depth[k]), 3),
               "front_median_z": round(float(np.median(depth)), 3)}

    # ---- materials and images
    mat = ob.data.materials[0]
    nt = mat.node_tree
    bsdf = next(n for n in nt.nodes if n.type == "BSDF_PRINCIPLED")
    base_img = bsdf.inputs["Base Color"].links[0].from_node.image
    nrm_link = bsdf.inputs["Normal"].links
    nrm_img = None
    if nrm_link:
        nmap = nrm_link[0].from_node
        if nmap.inputs["Color"].links:
            nrm_img = nmap.inputs["Color"].links[0].from_node.image

    alb = base_img.copy()
    alb.name = matname
    alb.scale(ALBEDO_PX, ALBEDO_PX)
    P, Nm, Mk = position_map(ob, POS_PX)
    A_pos = resample(image_px(alb)[..., :3], POS_PX)
    if plain:
        discs = []
    else:
        discs, fig, sage = find_discs(A_pos, P, Nm, Mk, height, FIGURE_OF.get(name, FIGURE))
    for d in discs:
        print("BLD_DISC %s centre %s normal %s r %.3f (figure %d px, sage %d px)" % (
            name, np.round(d["centre"], 3), np.round(d["normal"], 2), d["radius"], d["figure_px"], d["sage_px"]))
    grow_discs(name, discs)
    dm = disc_mask(P, Mk, discs)

    # ---- flatten Meshy's normal map under each disc
    if nrm_img is not None and discs:
        NI = image_px(nrm_img)
        big = resample(dm, NI.shape[0])
        NI[big, 0] = 0.5
        NI[big, 1] = 0.5
        NI[big, 2] = 1.0
        nrm_img.pixels.foreach_set(NI.ravel())
        nrm_img.update()

    # ---- bake the centred emblem over each disc
    baked = 0
    if emblem and discs:
        em_path = ""
        for base in (os.path.join(ROOT, "ascension", "meshy"), os.path.join(MAIN, "ascension", "meshy")):
            for cand in (os.path.join(base, folder, emblem), os.path.join(base, emblem)):
                if not em_path and os.path.exists(cand):
                    em_path = cand
        em_img, uvc = emblem_disc_image(em_path)
        gmat = bpy.data.materials.new("glyph")
        gmat.use_nodes = True
        gnt = gmat.node_tree
        gnt.nodes.clear()
        go = gnt.nodes.new("ShaderNodeOutputMaterial")
        ge = gnt.nodes.new("ShaderNodeEmission")
        gt = gnt.nodes.new("ShaderNodeTexImage")
        gt.image = em_img
        gt.extension = "EXTEND"
        gnt.links.new(gt.outputs[0], ge.inputs[0])
        gnt.links.new(ge.outputs[0], go.inputs["Surface"])
        disc_obs = []
        sag_max = 0.0
        for i, d in enumerate(discs):
            rel = P - d["centre"]
            along = rel @ d["normal"]
            rad = np.linalg.norm(rel - along[..., None] * d["normal"], axis=-1)
            under = Mk & (rad < d["radius"]) & (np.abs(along) < 0.6 * d["radius"])
            dob, sag = make_disc("disc%d" % i, d["centre"], d["normal"], d["radius"], gmat, uvc, P[under])
            d["sagitta"] = sag
            # how deep the wall under the disc reaches behind the disc's plane
            d["depth"] = float(sag - ((P[under] - d["centre"]) @ d["normal"]).min()) if under.any() else sag
            sag_max = max(sag_max, d["depth"])
            disc_obs.append(dob)
        # colour source: Meshy's texture (at the export size) as emission on an untouched copy
        srcob = ob.copy()
        srcob.data = ob.data.copy()
        bpy.context.collection.objects.link(srcob)
        smat = bpy.data.materials.new("src")
        smat.use_nodes = True
        snt = smat.node_tree
        snt.nodes.clear()
        so = snt.nodes.new("ShaderNodeOutputMaterial")
        se = snt.nodes.new("ShaderNodeEmission")
        st = snt.nodes.new("ShaderNodeTexImage")
        st.image = alb
        snt.links.new(st.outputs[0], se.inputs[0])
        snt.links.new(se.outputs[0], so.inputs["Surface"])
        srcob.data.materials.clear()
        srcob.data.materials.append(smat)
        out_img = bpy.data.images.new(matname + "_baked", ALBEDO_PX, ALBEDO_PX, alpha=False)
        out_img.colorspace_settings.name = alb.colorspace_settings.name
        out_img.pixels.foreach_set(np.array(alb.pixels[:], dtype=np.float32))
        # bake target: the faces under the discs, facing the same way
        patch = ob.copy()
        patch.data = ob.data.copy()
        bpy.context.collection.objects.link(patch)
        bm = bmesh.new()
        bm.from_mesh(patch.data)
        keep = set()
        for d in discs:
            cB, nB = B(d["centre"]), B(d["normal"])
            for f in bm.faces:
                if f.normal.dot(nB) < 0.2:
                    continue
                vs = [v.co for v in f.verts]
                dist = min((closest_point_on_tri(cB, vs[0], vs[j], vs[j + 1]) - cB).length
                           for j in range(1, len(vs) - 1))
                if dist < d["radius"] + 0.03:
                    keep.add(f.index)
        bmesh.ops.delete(bm, geom=[f for f in bm.faces if f.index not in keep], context="FACES")
        bm.to_mesh(patch.data)
        # the CAGE: the patch pushed out along its disc's normal, so every texel
        # takes the glyph by a PLANAR projection along the disc normal, not
        # along its own face normal (a bevel or a relief edge inside a grown
        # disc faces sideways, and its own-normal ray missed the disc, leaving
        # the old painted rim showing through as an arc)
        cage = patch.copy()
        cage.data = patch.data.copy()
        bpy.context.collection.objects.link(cage)
        ext = sag_max + 0.05
        for v in cage.data.vertices:
            g = np.array([v.co.x, v.co.z, -v.co.y])
            d = min(discs, key=lambda e: float(np.linalg.norm(g - e["centre"])))
            v.co = v.co + B(d["normal"]) * ext
        bm.free()
        pm = bpy.data.materials.new("patch")
        pm.use_nodes = True
        tn = pm.node_tree.nodes.new("ShaderNodeTexImage")
        tn.image = out_img
        pm.node_tree.nodes.active = tn
        patch.data.materials.clear()
        patch.data.materials.append(pm)
        scene.render.engine = "CYCLES"
        scene.cycles.samples = 4
        scene.cycles.device = "CPU"
        bk = scene.render.bake
        bk.use_selected_to_active = True
        bk.use_cage = True
        bk.cage_object = cage
        bk.cage_extrusion = 0.0
        bk.max_ray_distance = 0.0
        bk.use_clear = False
        bk.margin = 3
        select_only(disc_obs + [srcob, patch], patch)
        bpy.ops.object.bake(type="EMIT")
        baked = len(disc_obs)
        bk.use_cage = False
        bk.cage_object = None
        for o in disc_obs + [srcob, patch, cage]:
            bpy.data.objects.remove(o, do_unlink=True)
        # keep the bake inside the discs only: outside them the projection can
        # reach past the wall onto an eave or post and copy its colour back
        inside = resample(disc_mask(P, Mk, discs, slack=1.1), ALBEDO_PX)
        A0 = image_px(alb)
        A1 = image_px(out_img)
        A0[inside] = A1[inside]
        alb.pixels.foreach_set(A0.ravel())
        alb.update()
        bpy.data.images.remove(out_img)
        select_only([ob], ob)

    # ---- dye the roof tips in the tribe colour
    caps = None if plain else paint_caps(name, ob, alb, scene)
    select_only([ob], ob)

    # ---- the tribe mask: only the glyph discs, the dyed roof tips (and the
    # spy hut's painted stripes) stay blue
    A = image_px(alb)
    P2 = resample(P, ALBEDO_PX)
    M2 = resample(Mk, ALBEDO_PX)
    keepm = resample(dm, ALBEDO_PX)
    if caps is not None:
        keepm |= caps[0] > 0.05
    if stripes_above is not None:
        keepm |= M2 & (P2[..., 1] > stripes_above * height)
    blue = A[..., 2] - np.maximum(A[..., 0], A[..., 1])
    if plain:
        keepm = np.ones_like(keepm)
    stray = (blue > MASK_LO * 0.8) & ~keepm
    before = int((blue > MASK_LO).sum())
    mx = np.maximum(A[..., 0], A[..., 1])
    A[stray, 2] = np.minimum(A[stray, 2], mx[stray] + MASK_LO * 0.5)
    alb.pixels.foreach_set(A.ravel())
    alb.update()
    # TONE GRADE (meshy_tone.py): the warm wood and thatch only - the blue
    # glyph discs, dyed roof bands and stripes are outside its hue range and
    # come back bit-identical, so the tribe mask is unchanged. The `plain`
    # per-tribe sets are graded once, in fit_meshy_tribes.merge, instead.
    if not plain:
        A[..., :3] = meshy_tone.grade(A[..., :3])
        alb.pixels.foreach_set(A.ravel())
        alb.update()
    A3 = A[..., :3]
    blue = A3[..., 2] - np.maximum(A3[..., 0], A3[..., 1])
    solid = blue > MASK_HI
    luma = A3 @ np.array([0.299, 0.587, 0.114])
    # the paint ramp is set by the GLYPHS' blue (and the spy hut's stripes), so
    # the dyed roof bands - painted brighter - land at the tribe's bright end
    ref = solid & (resample(dm, ALBEDO_PX) | (keepm & ~(caps[0] > 0.05) if caps is not None else keepm))
    if ref.sum() < 1000:
        ref = solid
    p_lo, p_hi = np.percentile(luma[ref], [10, 90]) if ref.any() else (0.1, 0.3)
    print("BLD_MASK %s blue texels %d -> %d; pulled under the mask %d (%.2f%% of the albedo), "
          "kept in discs/stripes %d; paint luma p10 %.3f p90 %.3f" % (
              name, before, int((blue > MASK_LO).sum()), int(stray.sum()), 100 * stray.mean(),
              int((keepm & (blue > MASK_LO)).sum()), p_lo, p_hi))

    # ---- object-space normal bake (game frame), from the mesh + Meshy's map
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
    # a glyph disc is FLAT: under each one the normal is the disc's own, so the
    # relief of the smaller disc Meshy carved (its raised rim) does not light up
    # as an arc across the grown glyph
    for d in discs:
        nrm[resample(disc_mask(P, Mk, [d]), NORMAL_PX)] = d["normal"]
    n8 = bpy.data.images.new(matname + "_normal", NORMAL_PX, NORMAL_PX, alpha=False)
    n8.colorspace_settings.name = "Non-Color"
    n8.pixels.foreach_set(np.concatenate([nrm * 0.5 + 0.5, np.ones(nrm.shape[:2] + (1,))], axis=2)
                          .astype(np.float32).ravel())
    n8.filepath_raw = out_nrm
    n8.file_format = "PNG"
    n8.save()
    nt.nodes.remove(tn)
    bpy.data.images.remove(nb)

    # ---- the guard tower's lookout: what is round the man's SHAPES marker 1
    lookout = None
    if name.startswith("guardtower"):
        # docs/engine/guard-tower.md: marker 1 is (+320, +256) units = (0.625,
        # 0.5) cells from the 2x2's anchor corner at facing 0, height 480 =
        # 1.875 cells: the floor of the top bowl. The box centre is (0.5, 0.5)
        # (door_grid - door), so in the node frame (x negated) he stands at
        # (-0.125, 1.875, 0); the wall rays go out from his chest (+0.35).
        mk = np.array([-(0.625 - (dr["door_grid"][0] - dr["door"][0])), MARKER_Y,
                       0.5 - (dr["door_grid"][1] - dr["door"][1])])
        # The floor round him: downward rays from 0.25 over the marker on a 7x7
        # grid +-0.3 cells round the marker (a Meshy floor is lumpy and the
        # stairwell opens through it, so one ray on the exact point can fall
        # through). Reported: the median floor, and the share of rays that land
        # within 0.15 of the marker (a floor he visibly stands on).
        hit2, loc2, _, _ = ob.ray_cast(B(mk + [0, 0.05, 0]), B((0, 1, 0)))
        roof = round(float(loc2.z), 3) if hit2 else None
        start = MARKER_Y + 0.25
        fl = []
        for dx in np.linspace(-0.3, 0.3, 7):
            for dz in np.linspace(-0.3, 0.3, 7):
                h4, l4, _, _ = ob.ray_cast(B((mk[0] + dx, start, mk[2] + dz)), B((0, -1, 0)))
                fl.append(float(l4.z) if h4 else 0.0)
        fl = np.array(fl)
        floor = round(float(np.median(fl)), 3)
        near = float((np.abs(fl - MARKER_Y) < 0.15).mean())
        # the cabin's inner wall: horizontal rays from the axis at chest height
        walls = []
        for a in range(8):
            dvec = (math.cos(a * math.pi / 4), 0.0, math.sin(a * math.pi / 4))
            o3 = B((0.0, MARKER_Y + 0.35, 0.0))
            h3, l3, _, _ = ob.ray_cast(o3, B(dvec))
            walls.append(round(float((l3 - o3).length), 3) if h3 else None)
        lookout = {"marker": [round(float(x), 3) for x in mk], "floor_median": floor,
                   "floor_within_0.15": round(near, 3), "roof_above": roof,
                   "cabin_wall_from_axis_at_chest": walls}
        print("BLD_TOWER %s man at %s: floor round him median %.3f (marker %.3f), %.0f%% of rays within "
              "0.15 of it; roof underside %s; cabin wall from the axis at chest height %s" % (
                  name, np.round(mk, 3), floor, MARKER_Y, 100 * near, roof, walls))

    # ---- vehicle yards: what stands on the launch cells
    launch = None
    fp = json.load(open(os.path.join(ROOT, "gamedata", "footprints.json")))
    shp = fp["shapes"][fp["models"][model][0]]
    if shp.get("launch"):
        C = (dr["door_grid"][0] - dr["door"][0], dr["door_grid"][1] - dr["door"][1])
        launch = []
        for cx, cy in shp["launch"]:
            gx = -((cx + 0.5) - C[0])
            gz = (cy + 0.5) - C[1]
            tops = []
            for ox in (-0.3, 0.0, 0.3):
                for oz in (-0.3, 0.0, 0.3):
                    h5, l5, _, _ = ob.ray_cast(B((gx + ox, 20.0, gz + oz)), B((0, -1, 0)))
                    tops.append(round(float(l5.z), 3) if h5 else 0.0)
            launch.append({"cell": [cx, cy], "centre": [round(gx, 3), round(gz, 3)], "max_top": max(tops),
                           "tops": tops})
            print("BLD_LAUNCH %s cell %s at (x %.2f, z %.2f): geometry tops %s" % (name, (cx, cy), gx, gz, tops))

    # ---- json
    json.dump({"model": model, "material": matname,
               "models": ["obj%03d" % (first + t) for t in range(4)],
               "mask_lo": MASK_LO, "mask_hi": MASK_HI,
               "panel_luma_lo": round(float(p_lo), 4), "panel_luma_hi": round(float(p_hi), 4),
               "tribes": tribes, "source": os.path.relpath(src, MAIN) if src.startswith(MAIN) else src,
               "source_tris": src_tris, "fit_scale": [round(float(x), 4) for x in s],
               "shift": list(SHIFT.get(name, (0.0, 0.0))),
               "doorway": doorway, "discs": [{"centre": [round(float(x), 3) for x in d["centre"]],
                                              "normal": [round(float(x), 3) for x in d["normal"]],
                                              "radius": round(float(d["radius"]), 3),
                                              "radius_found": round(float(d.get("radius0", d["radius"])), 3)}
                                             for d in discs],
               "roof_caps": caps[1] if caps is not None else [],
               "glyphs_baked": baked, "lookout": lookout, "launch": launch,
               "tone_grade": None if plain else {"strength": meshy_tone.GRADE_STRENGTH,
                                                  "sat_gain": meshy_tone.SAT_GAIN,
                                                  "val_gain": meshy_tone.VAL_GAIN,
                                                  "hue_shift": meshy_tone.HUE_SHIFT}},
              open(out_json, "w"), indent=1)

    # ---- export
    em = bpy.data.materials.new(matname)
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
    select_only([ob], ob)
    bpy.ops.export_scene.gltf(filepath=out_glb, use_selection=True, export_format="GLB",
                              export_yup=True, export_apply=False, export_texcoords=True,
                              export_normals=True, export_tangents=False,
                              export_materials="EXPORT",
                              export_image_format="JPEG", export_jpeg_quality=88,
                              export_vertex_color="NAME", export_vertex_color_name="Col",
                              export_all_vertex_colors=False)
    ntris = sum(len(p.vertices) - 2 for p in ob.data.polygons)
    print("BLD %s tris=%d verts=%d glb=%d normal_png=%d discs=%d baked=%d" % (
        name, ntris, len(ob.data.vertices), os.path.getsize(out_glb), os.path.getsize(out_nrm),
        len(discs), baked))
    if name == "boathut" and not (opts or {}).get("no_slip"):
        # the boat hut's arch and slipway (the water is on game +z, the launch
        # cell's side - add_boathut_slip.py): re-opens the files just written
        import add_boathut_slip
        slip = add_boathut_slip.apply(out_glb, out_nrm)
        jj = json.load(open(out_json))
        jj["slipway"] = slip
        json.dump(jj, open(out_json, "w"), indent=1)
        ntris = slip["tris"]
    return {"glb": out_glb, "json": out_json, "normal": out_nrm, "tris": ntris}


if __name__ == "__main__":
    smoke = json.load(open(SMOKE))
    bpy.ops.wm.read_factory_settings(use_empty=True)
    TRIBES = tribe_colours()
    only = [t.strip() for t in os.environ.get("BUILDINGS_ONLY", "").split(",") if t.strip()]
    for name, cfg in BUILDINGS.items():
        if only and name not in only:
            continue
        fit(name, cfg, TRIBES, smoke)
