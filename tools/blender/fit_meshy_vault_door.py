# VARIANT "meshy_door" (a copy of fit_meshy_vault.py with one change of design):
# the hand glyph rides on a DOOR a little bigger than the doorway, and it slides
# up over the front of the wall onto the emblem panel, as in the
# original. Writes monument_vault_meshy_door.* beside the originals (never over
# them) and ascension/blend/monument_vault_meshy_door.blend. See THE BIG DOOR
# below and docs/ascension/README.md "The Meshy Vault with the big door".
#
# MESHY VAULT OF KNOWLEDGE (OURS) - fit a Meshy-generated Vault into EXACTLY the
# frame of the original Vault (obj190), give it the original's door and
# brazier keyframes (obj191/obj192/obj193) as shape keys, and ship it as the
# Vault under the look key Settings.monument_model = "meshy". Our own asset
# (CLAUDE.md rule 3 scope: exempt); rerunning OVERWRITES the outputs.
# Blender 5.0.1, ~1 min:
#
#   /Applications/Blender.app/Contents/MacOS/Blender --background \
#       --python tools/blender/fit_meshy_vault.py
#
#   env MESHY_VAULT_GLB=<path>   the Meshy download (default
#       ascension/meshy/vault_concept_v2/vault_meshy_concept.glb in the MAIN
#       checkout; 33 MB with 4K maps, not committed)
#   env MESHY_VAULT_TEX=<dir>    its texture folder (default: the glb's name +
#       "_textures" beside it); only base_color.png is read from it, and only
#       when the glb's own base-colour image cannot be found
#   env MESHY_PREVIEW=<dir>      also render original | Meshy at four bearings,
#       every keyframe pose, and a segmentation debug view
#
# Writes
#   ascension_data/models/monument_vault_meshy.glb   node "obj190", shape
#        keys "obj191"/"obj192"/"obj193", materials "monument_vault_meshy" and
#        "monument_vault_meshy_lit" (the brazier glow: FULLBRIGHT, as the
#        original's PolyDrawMode 0x03 faces), the base colour downscaled to
#        ALBEDO_TEX and shipped as JPEG; "monument_vault_meshy_tablet" and
#        "monument_vault_meshy_glyph" (the emblem, small generated textures)
#   ascension_data/models/monument_vault_meshy_normal.png   the tangent-
#        space normal map re-baked as an OBJECT-space map in the game frame
#   ascension_data/models/monument_vault_meshy_fire.json   the flames:
#        per flame an original fire panel's corners and where each goes
#        (AscensionModels.clone_fire_panels clones them from the original's
#        own fire surface), and the fire bowls (centre, radius, height, sink)
#
# NOTHING BELOW NAMES A VERTEX OF EITHER MODEL. Every region is MEASURED, so
# the script runs unchanged on a regenerated Meshy source:
#   * the ORIGINAL's moving parts come from its keyframes: a vertex whose
#     obj192 delta differs from the frame's global shift is the DOOR SLAB, one
#     that moves only in obj193 is a BRAZIER PETAL;
#   * the Meshy DOORWAY is found by ray-casting the front (-z) face: the deep
#     region around the bottom centre; the Meshy CROWN is everything above
#     the step where the horizontal extent collapses (the top tier's top);
#   * the brazier GLOW is the saturated gold/orange texels inside the crown.
#
# THE FIT (game frame of tools/blender/export_reference.py: x mirrored,
# centred on the bbox, base y = 0, one unit = one cell):
#   1. Meshy's frame (Blender z up, doorway toward -Y) -> game frame, turned
#      180 degrees so the doorway looks along game -z like obj190's door.
#   2. A per-axis bbox map onto obj190's base-pose bbox.
#   3. THE DOOR. Meshy models a doorway with a recess, no door. A stone slab
#      is added in the opening, sloped like the original's slab, and moved
#      by EXACTLY the original slab's keyframe translation (0, -1.105, -0.201
#      from open to shut). Rest/obj191 = open: the slab is up inside the wall
#      above the lintel (its depth is searched so every point of it is inside
#      the Meshy solid there); obj192/193 = shut: it plugs the doorway. The
#      recess behind it is painted dark, so the open doorway reads as one.
#   4. THE BRAZIER. The crown's outer ring is four petals by sector; in obj193
#      each folds inward about a hinge at its root until its tip reaches the
#      radius the original's petal tips close to, then the folded petals are
#      stretched to the original's closed spire height.
#   5. Every frame also carries the original's global y shift (-0.009..-0.016).
#   6. THE FIRES: stone fire bowls seated on the corners of the two highest
#      tier ledges (measured), each holding two crossed, two-sided clones of
#      one of the original's own fire panels (PolyDrawMode 0x20, ANIBL block
#      92), listed in monument_vault_meshy_fire.json.
#   7. THE EMBLEM: the Populous hand glyph, modelled here as a gold relief on
#      a raised tablet of the Vault's own stone (baked off another face of the
#      same tier) that covers Meshy's realistic hand.
import bpy, bmesh, math, os, subprocess, json, sys, tempfile
import numpy as np
from mathutils import Vector
from mathutils.bvhtree import BVHTree

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
MAIN_CHECKOUT = os.path.normpath(os.path.join(ROOT, *([".."] * 3))) \
    if os.sep + ".claude" + os.sep + "worktrees" + os.sep in ROOT else ROOT
_def_src = os.path.join(ROOT, "ascension", "meshy", "vault_concept_v2", "vault_meshy_concept.glb")
if not os.path.exists(_def_src):
    _def_src = os.path.join(MAIN_CHECKOUT, "ascension", "meshy", "vault_concept_v2", "vault_meshy_concept.glb")
SRC = os.environ.get("MESHY_VAULT_GLB", _def_src)
TEX_DIR = os.environ.get("MESHY_VAULT_TEX", os.path.splitext(SRC)[0] + "_textures")
OUT_DIR = os.path.join(ROOT, "ascension_data", "models")
MAT_NAME = "monument_vault_meshy_door"
LIT_NAME = "monument_vault_meshy_door_lit"
GLYPH_NAME = "monument_vault_meshy_door_glyph"
GLYPH_GOLD = (0.95, 0.78, 0.42)      # sRGB: the gold crest of a stroke, as the logo
GLYPH_GOLD_DARK = (0.42, 0.27, 0.10)  # sRGB: its bronze foot
TABLET_NAME = "monument_vault_meshy_door_tablet"
TABLET_STONE_FROM = os.environ.get("MESHY_VAULT_TABLET_FROM", "-x")   # which face lends the tablet its stone
TABLET_TEX = 512
OUT_GLB = os.path.join(OUT_DIR, "monument_vault_meshy_door.glb")
OUT_NORMAL = os.path.join(OUT_DIR, MAT_NAME + "_normal.png")
OUT_FIRE = os.path.join(OUT_DIR, "monument_vault_meshy_door_fire.json")
PREVIEW = os.environ.get("MESHY_PREVIEW", "")
BASE = "obj190"
FRAMES = ["obj191", "obj192", "obj193"]
ALBEDO_TEX = 2048
NORMAL_TEX = 1024
SLAB_THICK = 0.12       # cell
DOOR_DARK = (0.055, 0.045, 0.04)   # the open doorway's interior (sRGB 0..1)
PANEL_PROUD = 0.012     # how far a fire panel stands off the Meshy surface


def B(p):
    return Vector((p[0], -p[2], p[1]))


def G(v):
    return np.array([v[0], v[2], -v[1]])


def to_blender(a):
    return np.stack([a[:, 0], -a[:, 2], a[:, 1]], axis=1)


# ------------------------------------------------------------------ the original
wd = tempfile.mkdtemp(prefix="meshy_vault_")
ref_json = os.path.join(wd, "mon_obj190.json")
subprocess.run(["python3", os.path.join(ROOT, "tools", "blender", "export_reference.py"),
                "--morph", ref_json, BASE] + FRAMES, check=True)
doc = json.load(open(ref_json))
RV = np.array(doc["verts"])
R_LO, R_HI = RV.min(axis=0), RV.max(axis=0)
RF = {f: np.array(doc["frames"][f]) for f in FRAMES}
# per frame: the global shift every vertex shares (the median delta), and
# what moves beyond it
SHIFT = {f: np.median(RF[f] - RV, axis=0) for f in FRAMES}
EXTRA = {f: np.linalg.norm(RF[f] - RV - SHIFT[f], axis=1) for f in FRAMES}
DOOR_V = np.where(EXTRA["obj192"] > 0.05)[0]
PETAL_V = np.where((EXTRA["obj193"] > 0.05) & (EXTRA["obj192"] < 0.05))[0]
DOOR_T = {f: (RF[f][DOOR_V] - RV[DOOR_V]).mean(axis=0) if EXTRA[f][DOOR_V].max() > 0.05 else SHIFT[f]
          for f in FRAMES}
for f in FRAMES:
    print("ORIG %s shift %s door %s" % (f, np.round(SHIFT[f], 4), np.round(DOOR_T[f], 4)))
print("ORIG door verts %d, petal verts %d" % (len(DOOR_V), len(PETAL_V)))
assert len(DOOR_V) >= 4 and len(PETAL_V) >= 8
dT = DOOR_T["obj192"] - SHIFT["obj192"]      # the slab's own travel, open -> shut
SLOPE = dT[2] / dT[1]                         # dz per dy along the slide
# the door faces -z: the slab's travel must point down and out
assert dT[1] < -0.5 and dT[2] < 0, dT

# brazier petals: sector by dominant axis around the petals' centre
P0 = RV[PETAL_V]
PC = np.array([0.5 * (P0[:, 0].min() + P0[:, 0].max()), 0.5 * (P0[:, 2].min() + P0[:, 2].max())])


def sector(dx, dz):
    """0:+x 1:-x 2:+z 3:-z"""
    return np.where(np.abs(dx) >= np.abs(dz), np.where(dx >= 0, 0, 1), np.where(dz >= 0, 2, 3))


ps = sector(P0[:, 0] - PC[0], P0[:, 2] - PC[1])
PETAL_RT = {}
for s in range(4):
    idx = PETAL_V[ps == s]
    assert len(idx) >= 3, "petal sector %d has %d corners" % (s, len(idx))
    A = RV[idx]
    Bq = RF["obj193"][idx] - SHIFT["obj193"]
    ca, cb = A.mean(axis=0), Bq.mean(axis=0)
    U, S_, Vt = np.linalg.svd((A - ca).T @ (Bq - cb))
    d = np.sign(np.linalg.det(Vt.T @ U.T))
    R = Vt.T @ np.diag([1, 1, d]) @ U.T
    t = cb - R @ ca
    res = np.abs(A @ R.T + t - Bq).max()
    ang = math.degrees(math.acos(max(-1, min(1, (np.trace(R) - 1) / 2))))
    PETAL_RT[s] = (R, t)
    print("ORIG petal %d: %d corners, rigid fit %.1f deg, residual %.3f cell" % (s, len(idx), ang, res))

# fire panels (PolyDrawMode 0x20): the original's own quads, by face
PANELS = [np.array(f["p"]) for f in doc["faces"] if f["mat"].startswith("pop_anim_")]
print("ORIG fire panels %d" % len(PANELS))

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
ob.name = BASE
ob.data.name = BASE
me = ob.data

# ------------------------------------------------------------------ fit
co = np.empty(len(me.vertices) * 3)
me.vertices.foreach_get("co", co)
co = co.reshape(-1, 3)
# game = (x, z, -y), turned 180 degrees about y -> (-x, z, y); with
# MESHY_VAULT_MIRROR=1 also mirrored in x -> (x, z, y). Off by default: the
# model keeps its own handedness (the emblem reads as carved), and its ladder
# glyph is on the BACK where obj190 has ladder tiles on its sides, so no
# reflection would match the original there anyway. A reflection reverses the
# face winding (done below).
MIRROR_X = os.environ.get("MESHY_VAULT_MIRROR", "0") != "0"
g = np.stack([co[:, 0] if MIRROR_X else -co[:, 0], co[:, 2], co[:, 1]], axis=1)
lo, hi = g.min(axis=0), g.max(axis=0)
scale = (R_HI - R_LO) / (hi - lo)
g = (g - lo) * scale + R_LO
print("MESHY_FIT scale (x, y, z) = %.4f %.4f %.4f mirrored %s" % (tuple(scale) + (MIRROR_X,)))
me.vertices.foreach_set("co", to_blender(g).ravel())
me.update()
if MIRROR_X:
    _bm = bmesh.new()
    _bm.from_mesh(me)
    bmesh.ops.reverse_faces(_bm, faces=_bm.faces[:])
    _bm.to_mesh(me)
    _bm.free()
    me.update()
NV = len(g)
tri = np.empty(len(me.polygons) * 3, np.int64)
assert all(len(p.vertices) == 3 for p in me.polygons)
me.polygons.foreach_get("vertices", tri)
tri = tri.reshape(-1, 3)
cen = g[tri].mean(axis=1)
fn = np.cross(g[tri[:, 1]] - g[tri[:, 0]], g[tri[:, 2]] - g[tri[:, 0]])
fn /= np.maximum(np.linalg.norm(fn, axis=1, keepdims=True), 1e-12)
bvh = BVHTree.FromPolygons([Vector(p) for p in g], [tuple(t) for t in tri])


def inside(p, margin=0.0):
    hit = bvh.find_nearest(Vector(p))
    if hit[0] is None:
        return False
    loc, nrm = hit[0], hit[1]
    d = Vector(p) - loc
    return d.dot(nrm) < 0 and d.length >= margin


def ray_z(x, y, z0=-4.0):
    hit = bvh.ray_cast(Vector((x, y, z0)), Vector((0, 0, 1)), 8.0)
    return hit[0].z if hit[0] is not None else None


# ------------------------------------------------------------------ the base colour
nt = src_mat.node_tree
bsdf = next(n for n in nt.nodes if n.type == "BSDF_PRINCIPLED")
base_im = next((n.image for n in nt.nodes
                if n.type == "TEX_IMAGE" and any(l.to_socket == bsdf.inputs["Base Color"]
                                                  for l in n.outputs["Color"].links)), None)
if base_im is None:
    base_im = bpy.data.images.load(os.path.join(TEX_DIR, "base_color.png"))
BW, BH = base_im.size
bpx = np.empty(BW * BH * 4, np.float32)
base_im.pixels.foreach_get(bpx)
bpx = bpx.reshape(BH, BW, 4)          # row 0 = v 0 (bottom)
uvl = me.uv_layers.active.data
uv = np.empty(len(uvl) * 2)
uvl.foreach_get("uv", uv)
uv = uv.reshape(-1, 3, 2)


def sample(u, v):
    x = np.clip((u % 1.0) * BW, 0, BW - 1).astype(int)
    y = np.clip((v % 1.0) * BH, 0, BH - 1).astype(int)
    return bpx[y, x, :3]


# per face: mean of the centroid and the three corners pulled 30% inward
fcol = sample(uv.mean(axis=1)[:, 0], uv.mean(axis=1)[:, 1])
for k in range(3):
    q = uv[:, k] * 0.7 + uv.mean(axis=1) * 0.3
    fcol = fcol + sample(q[:, 0], q[:, 1])
fcol /= 4.0

# ------------------------------------------------------------------ the doorway (measured)
XS = np.arange(-0.8, 0.801, 0.02)
YS = np.arange(0.02, 1.6, 0.02)
depth = np.full((len(YS), len(XS)), np.nan)
for j, y in enumerate(YS):
    for i, x in enumerate(XS):
        z = ray_z(x, y)
        if z is not None:
            depth[j, i] = z
front = np.nanpercentile(depth[YS < 1.2], 10)
deep = depth > front + 0.3
# the connected deep region containing the bottom centre
seed = (0, int(np.argmin(np.abs(XS))))
assert deep[seed], "no doorway recess at the bottom centre of the -z face"
reg = np.zeros_like(deep)
stack = [seed]
while stack:
    j, i = stack.pop()
    if j < 0 or i < 0 or j >= deep.shape[0] or i >= deep.shape[1] or reg[j, i] or not deep[j, i]:
        continue
    reg[j, i] = True
    stack += [(j + 1, i), (j - 1, i), (j, i + 1), (j, i - 1)]
DX0, DX1 = XS[reg.any(axis=0)].min() - 0.01, XS[reg.any(axis=0)].max() + 0.01
DTOP = YS[reg.any(axis=1)].max() + 0.01
DBACK = np.nanmedian(depth[reg])
# the jambs' front: the frontmost hit just outside the opening, below the lintel
jamb = depth[(YS < DTOP - 0.1)][:, (XS > DX0 - 0.2) & (XS < DX0 - 0.03) | (XS < DX1 + 0.2) & (XS > DX1 + 0.03)]
JFRONT = np.nanmin(jamb)
print("MESHY_DOORWAY x %.3f..%.3f  top %.3f  recess back z %.3f  jamb front z %.3f  face front z %.3f"
      % (DX0, DX1, DTOP, DBACK, JFRONT, front))

# ------------------------------------------------------------------ the emblem panel (measured)
# The block above the doorway's lintel carries the Vault's emblem. Up the
# door's centre line: the lintel is the forward band right above the opening,
# the panel is the face from the lintel's top to the next step.
XC = 0.5 * (DX0 + DX1)
PY = np.arange(DTOP, 3.2, 0.01)
pz = np.array([ray_z(XC, y) if ray_z(XC, y) is not None else np.nan for y in PY])
dz_ = np.diff(pz)
# the lintel's top: the first step BACK (away from the viewer, +z) above the opening
back = np.where(dz_ > 0.05)[0]
LINTEL_TOP = PY[back[0] + 1]
# the panel's top: the next step either way, at least 0.2 cell higher
jumps = np.where(np.abs(dz_) > 0.05)[0]
nxt = jumps[PY[jumps] > LINTEL_TOP + 0.2]
PANEL_TOP = PY[nxt[0]] if len(nxt) else LINTEL_TOP + 0.8
PY0, PY1 = LINTEL_TOP + 0.03, PANEL_TOP - 0.03
YC = 0.5 * (PY0 + PY1)
# its width: out from the centre line until the face steps (a slit or an edge)
zc = ray_z(XC, YC)
half = []
for sgn in (-1, 1):
    x, last = XC, zc
    while abs(x - XC) < 0.7:
        z = ray_z(x + sgn * 0.01, YC)
        if z is None or abs(z - last) > 0.04:
            break
        x, last = x + sgn * 0.01, z
    half.append(abs(x - XC))
PW = 2 * min(half)
# its plane: least squares over the panel's middle (z = a x + b y + c)
pts = []
for y in np.linspace(PY0 + 0.05, PY1 - 0.05, 9):
    for x in np.linspace(XC - 0.4 * PW, XC + 0.4 * PW, 9):
        z = ray_z(x, y)
        if z is not None:
            pts.append((x, y, z))
pts = np.array(pts)
PA, PB, PCZ = np.linalg.lstsq(np.c_[pts[:, 0], pts[:, 1], np.ones(len(pts))], pts[:, 2], rcond=None)[0]
# the panel's outward normal (toward -z) and the emblem's centre on it; the
# face's FRONT is the 85th percentile toward the viewer (the carving is below)
PNRM = np.array([PA, PB, -1.0]) / np.linalg.norm([PA, PB, -1.0])
resid = pts[:, 2] - (PA * pts[:, 0] + PB * pts[:, 1] + PCZ)
PFRONT = float(np.percentile(resid, 15))
EC = np.array([XC, YC, PA * XC + PB * YC + PCZ + PFRONT])
print("MESHY_PANEL x %.3f +- %.3f  y %.3f..%.3f  (lintel top %.3f)  normal %s  centre %s"
      % (XC, PW / 2, PY0, PY1, LINTEL_TOP, np.round(PNRM, 3), np.round(EC, 3)))

# ------------------------------------------------------------------ THE DOOR (this variant)
# As in the original: a door only a little bigger than the doorway, from the
# ground to the lintel, carrying the hand glyph, and it slides UP over the
# FRONT of the wall to the emblem panel, where it comes to rest on the tablet
# that covers Meshy's carved hand and BECOMES the emblem (the open Vault is
# the plain Meshy Vault with the glyph's door lying on its tablet). Closed it
# stands a hair in front of the jambs and the lintel's front; the panel is
# recessed behind the lintel, so the rise also carries it back to the panel's
# face (and tilts it to the panel's lean): that is the one non-vertical part
# of the path (DOOR_RISE up, DOOR_BACK back).
DOOR_PROUD = 0.03      # cell: how far the closed door's front stands in front of the lintel's
DOOR_THICK = 0.07      # cell: the plate
DOOR_X0, DOOR_X1 = DX0 - 0.08, DX1 + 0.08
DOOR_Y0, DOOR_Y1 = -0.02, LINTEL_TOP - 0.12
_lint = [ray_z(x, y) for y in np.linspace(DTOP + 0.03, LINTEL_TOP - 0.03, 5)
         for x in np.linspace(DOOR_X0, DOOR_X1, 9)]
LINTEL_FRONT = min([z for z in _lint if z is not None] + [JFRONT])
DOOR_ZC = min(LINTEL_FRONT, JFRONT) - DOOR_PROUD
DOOR_BEND = 0.5 * (DOOR_Y0 + DOOR_Y1)      # (the mesh has a middle row; the front is flat)


def door_z(y):
    """the closed door's front (z); works on arrays"""
    return np.full_like(np.asarray(y, float), DOOR_ZC)


def door_back(y):
    return door_z(y) + DOOR_THICK


# the pose it comes to rest in: lying on the tablet (proud by TABLET_PROUD), its
# back a hair inside the tablet, tilted to the panel's lean
DOOR_FC = np.array([XC, 0.5 * (DOOR_Y0 + DOOR_Y1), DOOR_ZC])          # closed: centre of the front
DOOR_F = EC + PNRM * (0.022 + DOOR_THICK - 0.01)                       # open: centre of the front (EC is the panel's face; the tablet stands 0.022 proud)
_c = -PNRM[2]
DOOR_R = np.array([[1, 0, 0], [0, _c, -PNRM[1]], [0, PNRM[1], _c]])    # about x: -z -> the panel's normal


def to_open(P):
    return DOOR_F + (np.asarray(P, float) - DOOR_FC) @ DOOR_R.T


def to_closed(Q):
    return DOOR_FC + (np.asarray(Q, float) - DOOR_F) @ DOOR_R


print("MESHY_DOOR x %.3f..%.3f  y %.3f..%.3f  front z %.3f (lintel front %.3f, jamb %.3f)"
      % (DOOR_X0, DOOR_X1, DOOR_Y0, DOOR_Y1, DOOR_ZC, LINTEL_FRONT, JFRONT))
print("MESHY_DOOR open: centre %s -> %s, rise %.3f, back %.3f (%.1f deg off vertical), tilt %.1f deg"
      % (np.round(DOOR_FC, 3), np.round(DOOR_F, 3), DOOR_F[1] - DOOR_FC[1], DOOR_F[2] - DOOR_FC[2],
         math.degrees(math.atan2(DOOR_F[2] - DOOR_FC[2], DOOR_F[1] - DOOR_FC[1])), math.degrees(math.asin(PNRM[1]))))

# the doorway interior: faces behind the closed door's front, inside the opening
door_dark = ((cen[:, 0] > DX0 - 0.02) & (cen[:, 0] < DX1 + 0.02) & (cen[:, 1] < DTOP)
             & (cen[:, 2] > door_z(cen[:, 1]) + 0.03) & (cen[:, 2] < 0.0))
print("MESHY_DOOR_DARK faces %d" % door_dark.sum())

# ------------------------------------------------------------------ the crown (measured)
ys_ = np.arange(2.4, R_HI[1] - 0.3, 0.01)
ext = []
for y in ys_:
    m = np.abs(g[:, 1] - y) < 0.012
    ext.append(max(np.ptp(g[m, 0]), np.ptp(g[m, 2])) if m.sum() > 3 else np.nan)
ext = np.array(ext)
drop = ext[:-3] - ext[3:]
k = int(np.nanargmax(drop))
Y_ROOT = ys_[k + 3]
crown = g[:, 1] > Y_ROOT
CC = np.array([0.5 * (g[crown, 0].min() + g[crown, 0].max()), 0.5 * (g[crown, 2].min() + g[crown, 2].max())])
print("MESHY_CROWN root y %.3f (extent %.2f -> %.2f), axis x %.3f z %.3f"
      % (Y_ROOT, ext[k], ext[k + 3], CC[0], CC[1]))
csec = sector(g[:, 0] - CC[0], g[:, 2] - CC[1])
RAD = np.hypot(g[:, 0] - CC[0], g[:, 2] - CC[1])
R_MAX = RAD[crown].max()
# PETALS: the crown's outer ring (the bowl and the cap inside it stay); each
# folds inward about a horizontal HINGE at its root, the way the original's
# obj193 brings every petal tip onto the axis (its tips end at mean radius
# ORIG_TIP_R from the petals' centre).
petal = crown & (RAD > 0.6 * R_MAX)
Y_HINGE = float(np.percentile(g[crown & (RAD > 0.8 * R_MAX), 1], 5))
R_HINGE = float(np.median(RAD[petal & (np.abs(g[:, 1] - Y_HINGE) < 0.06)]))
_tips = []
for s_ in range(4):
    idx = PETAL_V[ps == s_]
    top = idx[np.argmax(RV[idx, 1])]
    q = RF["obj193"][top]
    _tips.append(np.hypot(q[0] - PC[0], q[2] - PC[1]))
ORIG_TIP_R = float(np.mean(_tips))
UDIR = {0: np.array([1.0, 0, 0]), 1: np.array([-1.0, 0, 0]), 2: np.array([0, 0, 1.0]), 3: np.array([0, 0, -1.0])}
HINGE_W = np.clip((g[:, 1] - Y_HINGE) / 0.06, 0, 1)
HINGE_W[~petal] = 0.0


def fold(p, s_, ang):
    """rotate points p about petal s_'s hinge by ang (radians, top inward)"""
    u = UDIR[s_]
    piv = np.array([CC[0], Y_HINGE, CC[1]]) + u * R_HINGE
    d = p - piv
    r_ = d @ u                       # outward
    y_ = d[:, 1]
    rest = d - np.outer(r_, u) - np.outer(y_, [0, 1, 0])
    c, s2 = math.cos(ang), math.sin(ang)
    r2 = r_ * c - y_ * s2
    y2 = r_ * s2 + y_ * c
    return piv + rest + np.outer(r2, u) + np.outer(y2, [0, 1, 0])


FOLD = {}
for s_ in range(4):
    m = petal & (csec == s_)
    if not m.any():
        FOLD[s_] = 0.0
        continue
    tip = g[m][np.argmax(g[m, 1])][None]
    best_a = 0.0
    for deg in np.arange(0, 90.01, 0.5):
        t_ = fold(tip, s_, math.radians(deg))[0]
        if (t_ - np.array([CC[0], 0, CC[1]])) @ UDIR[s_] <= ORIG_TIP_R * 0.5:
            best_a = deg
            break
        best_a = deg
    FOLD[s_] = math.radians(best_a)
    print("MESHY_PETAL %d: %d verts, fold %.1f deg" % (s_, m.sum(), best_a))
print("MESHY_CROWN hinge y %.3f r %.3f (crown r max %.3f), original tips close to r %.3f"
      % (Y_HINGE, R_HINGE, R_MAX, ORIG_TIP_R))
# the bowl's contents above the hinge sink into it as the petals close (the
# original's brazier block narrows in obj193 too)
core_top = crown & ~petal & (g[:, 1] > Y_HINGE)

# the brazier glow: saturated gold/orange texels in the crown
fc8 = np.clip(fcol, 0, 1) ** (1 / 2.2) * 255
lit = (cen[:, 1] > Y_ROOT) & (fc8[:, 0] > 170) & (fc8[:, 1] > 100) & (fc8[:, 0] - fc8[:, 2] > 90)
print("MESHY_LIT faces %d" % lit.sum())

# ------------------------------------------------------------------ THE FIRES: bowls on the tier corners
# The original's eight flames (PolyDrawMode 0x20 panels, ANIBL block 92) burn
# in notches in its tiers' corners. The Meshy tiers have none, so the fires
# stand in stone FIRE BOWLS seated on the tier LEDGES, at the four corners of
# each of the two highest ledges (8, the original's count). Everything is
# measured: a ledge is a height where the tier's outline steps in along all
# four diagonals; a corner seat is midway across that step along a diagonal,
# its height a ray straight down onto the ledge. Each bowl holds two crossed,
# two-sided copies of an original fire panel (its own fire material and
# per-drawn-frame UV slide), so a flame reads from every bearing. The game
# clones the panels through monument_vault_meshy_fire.json.
BOWL_R = 0.1             # rim radius (cell)
BOWL_H = 0.14            # foot to rim
FLAME_W, FLAME_H = 0.26, 0.6
FLAME_SINK = 0.045       # how far the flames' foot sits below the rim
N_LEDGES = 2


def wall_at(origin, d, tree=None):
    """the surface point and outward normal hit by a ray, or None"""
    h = (tree or bvh).ray_cast(Vector(origin), Vector(d), 8.0)
    return (np.array(h[0]), np.array(h[1])) if h[0] is not None else None


def site_frame(p, n):
    """right (as seen from outside) and up in the plane facing n"""
    up = np.array([0, 1.0, 0])
    up_ = up - np.dot(up, n) * n
    up_ /= np.linalg.norm(up_)
    return np.cross(up_, n), up_


DIAG = [np.array([sx, 0.0, sz]) / math.sqrt(2) for sx, sz in ((1, 1), (1, -1), (-1, -1), (-1, 1))]
AXIS = np.array([CC[0], 0.0, CC[1]])


def support(d, y0, y1):
    """the outline's reach along horizontal direction d over heights y0..y1:
    ray-cast inward along -d at a few heights and offsets, the farthest hit"""
    best = []
    for y in np.linspace(y0, y1, 4):
        for off in (-0.03, 0.0, 0.03):
            side = np.cross(np.array([0, 1.0, 0]), d)
            h = wall_at(AXIS + d * 3 + side * off + np.array([0, y, 0]), -d)
            if h is not None:
                best.append(np.dot(h[0] - AXIS, d))
    return float(np.median(best)) if best else float("nan")


# the outline along every diagonal, every 1 cm below the crown
LY = np.arange(0.6, Y_ROOT + 0.15, 0.01)
prof = np.array([[support(d, y, y) for y in LY] for d in DIAG])
ledges = []
for j in range(3, len(LY) - 3):
    step = prof[:, j - 3] - prof[:, j + 3]
    if (step > 0.07).sum() >= 3 and (not ledges or LY[j] - ledges[-1][0] > 0.15):
        ledges.append((LY[j], step.mean()))
    elif ledges and LY[j] - ledges[-1][0] <= 0.15 and (step > 0.07).sum() >= 3 and step.mean() > ledges[-1][1]:
        ledges[-1] = (LY[j], step.mean())
print("MESHY_LEDGES %s" % ", ".join("y %.2f (step %.2f)" % l for l in ledges))
assert len(ledges) >= N_LEDGES, "fewer tier ledges than fire rows"
BOWLS = []
for ly, _ in sorted(ledges, key=lambda l: -l[0])[:N_LEDGES]:
    for d in DIAG:
        t_low = support(d, ly - 0.10, ly - 0.03)
        t_up = support(d, ly + 0.04, ly + 0.10)
        # the seat: midway across the step, or the nearest flat spot to it
        # (the ledge is carved and mossy; a ray can land on a bevel)
        side = np.cross(np.array([0, 1.0, 0]), d)
        h, p = None, None
        for frac in (0.5, 0.42, 0.58, 0.34, 0.66, 0.26):
            for off in (0.0, 0.03, -0.03, 0.06, -0.06):
                q = AXIS + d * (t_up + frac * (t_low - t_up)) + side * off
                hh = wall_at(q + np.array([0, ly + 0.6, 0]), np.array([0, -1.0, 0]))
                if hh is not None and abs(hh[0][1] - ly) < 0.08 and hh[1][1] > 0.85:
                    h, p = hh, q
                    break
            if h is not None:
                break
        assert h is not None, "no flat ledge near the corner seat on ledge y %.2f diag %s" % (ly, d)
        BOWLS.append({"centre": [float(p[0]), float(h[0][1]), float(p[2])], "diag": d.tolist(),
                      "ledge_y": float(ly), "reach": [t_up, t_low]})
        print("MESHY_CORNER ledge y %.2f diag (%+.1f,%+.1f): upper tier to %.3f, lower to %.3f; "
              "bowl at %s on stone at y %.3f (normal y %.2f)" % (ly, d[0] * 1.41, d[2] * 1.41, t_up, t_low,
                                                                   np.round(p[[0, 2]], 3), h[0][1], h[1][1]))

# the flames: per bowl two crossed panels, cloned from the original's eight
# in turn, corner for corner (top pair stays the top pair, left stays left)
fire_panels = []


def panel_corners(P, rt):
    order = np.argsort(P[:, 1])
    sx, sy = np.zeros(4), np.zeros(4)
    for pair, yy in ((order[:2], -1), (order[2:], 1)):
        a0, a1 = pair
        r0 = 1 if np.dot(P[a0] - P[a1], rt) > 0 else -1
        sx[a0], sx[a1] = r0, -r0
        sy[a0] = sy[a1] = yy
    return sx, sy


for bi, bw in enumerate(BOWLS):
    c = np.array(bw["centre"])
    foot = c[1] + BOWL_H - FLAME_SINK
    d = np.array(bw["diag"])
    for k, face in enumerate((d, np.cross(np.array([0, 1.0, 0]), d))):
        P = PANELS[(2 * bi + k) % len(PANELS)]
        Pc = P.mean(axis=0)
        n0 = np.array([Pc[0] - PC[0], 0.0, Pc[2] - PC[1]])
        n0 /= np.linalg.norm(n0)
        sx, sy = panel_corners(P, np.cross(np.array([0, 1.0, 0]), n0))
        rt = np.cross(np.array([0, 1.0, 0]), face)
        to = [np.array([c[0], foot + (sy[q] + 1) * 0.5 * FLAME_H, c[2]]) + rt * sx[q] * FLAME_W / 2 for q in range(4)]
        fire_panels.append({"from": [[round(float(v), 5) for v in p] for p in P],
                            "to": [[round(float(v), 5) for v in p] for p in to], "two_sided": True})
print("MESHY_FIRES %d bowls, %d flame panels (two-sided)" % (len(BOWLS), len(fire_panels)))

# ------------------------------------------------------------------ THE CROWN FIRE: the big brazier flame
# The original's crown draws NO animated fire: its open brazier is a FULLBRIGHT
# glow (the four petals' inner faces and the bowl floor, PolyDrawMode 0x03),
# and the eight animated panels burn on the tiers below. The Meshy Vault's
# brazier gets a real flame: crossed two-sided copies of an original fire
# panel (the same material and per-drawn-frame slide as every other flame)
# rising out of the crown well above the rim. The flame follows the brazier: in obj193
# (petals shut) every panel shrinks to a point on the axis inside the
# closed bud, so nothing pokes through the petals (the JSON's "closed"
# corners; the game adds the difference to that vertex's obj193 delta, and the
# morph blends it in with the petals' closing).
CF_RIM_Y = float(g[crown, 1].max())
# The crown is a LOTUS, not a bowl: a central dome (the glowing core) stands
# nearly as high as the rim, a gutter runs round it, and the four petals' crests
# stand on a ring outside the gutter. The profile is measured with rays straight
# down along the four axis directions every 2 cm: the dome ends where the height
# drops 0.1 below the axis height, the GUTTER floor is the lowest height beyond
# it, and the petal CREST radius is the next local maximum.
_prof = []
for a_ in range(0, 360, 90):
    dd = np.array([math.cos(math.radians(a_)), 0.0, math.sin(math.radians(a_))])
    hs_ = []
    for r in np.arange(0.0, 0.62, 0.02):
        h_ = wall_at(AXIS + dd * r + np.array([0, CF_RIM_Y + 0.3, 0]), np.array([0, -1.0, 0]))
        hs_.append(h_[0][1] if h_ is not None else np.nan)
    _prof.append(np.array(hs_))
_prof = np.array(_prof)
_rs = np.arange(0.0, 0.62, 0.02)
_h = np.nanmedian(_prof, axis=0)
_dome = int(np.argmax(_h < _h[0] - 0.10))
_gut = _dome + int(np.nanargmin(_h[_dome:int(0.34 / 0.02)]))
CF_FLOOR_Y = float(_h[_gut])
_crest = _gut + int(np.nanargmax(_h[_gut:int(0.56 / 0.02)]))
CF_R_OPEN = float(_rs[_crest])           # the petal crests' radius
print("MESHY_CROWN_FIRE rim y %.3f, dome r %.2f (y %.3f), gutter y %.3f at r %.2f, petal crest r %.2f (y %.3f)"
      % (CF_RIM_Y, _rs[_dome], _h[0], CF_FLOOR_Y, _rs[_gut], CF_R_OPEN, _h[_crest]))
CF_FOOT = CF_FLOOR_Y + 0.08               # the foot hides behind the dome and the petals
CF_TOP = CF_RIM_Y + 0.95                  # how far the tallest flame rises above the rim
# (rotation about the axis in degrees, width in crest radii, height scale)
CF_PANELS = [(0, 2.4, 1.0), (60, 2.4, 1.0), (120, 2.4, 1.0), (30, 1.7, 0.75), (90, 1.7, 0.75), (150, 1.7, 0.75)]
crown_fire = []
for k, (deg, wr, hs) in enumerate(CF_PANELS):
    P = PANELS[k % len(PANELS)]
    Pc = P.mean(axis=0)
    n0 = np.array([Pc[0] - PC[0], 0.0, Pc[2] - PC[1]])
    n0 /= np.linalg.norm(n0)
    sx, sy = panel_corners(P, np.cross(np.array([0, 1.0, 0]), n0))
    a_ = math.radians(deg)
    rt = np.array([math.cos(a_), 0.0, math.sin(a_)])
    W = wr * CF_R_OPEN
    H = (CF_TOP - CF_FOOT) * hs
    to = [np.array([AXIS[0], CF_FOOT + (sy[q] + 1) * 0.5 * H, AXIS[2]]) + rt * sx[q] * W / 2 for q in range(4)]
    closed = [np.array([AXIS[0], CF_FOOT - 0.15, AXIS[2]]) for t_ in to]   # a point inside the bud
    crown_fire.append({"from": [[round(float(v), 5) for v in p_] for p_ in P],
                       "to": [[round(float(v), 5) for v in p_] for p_ in to],
                       "closed": [[round(float(v), 5) for v in p_] for p_ in closed],
                       "two_sided": True})
print("MESHY_CROWN_FIRE %d panels (two-sided), foot y %.3f, top y %.3f" % (len(crown_fire), CF_FOOT, CF_TOP))
fire_panels.extend(crown_fire)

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
NPX = px.reshape(NORMAL_TEX, NORMAL_TEX, 4)

# ------------------------------------------------------------------ albedo: downscale, paint the doorway dark
alb = base_im.copy()
alb.name = MAT_NAME
alb.scale(ALBEDO_TEX, ALBEDO_TEX)
apx = np.empty(ALBEDO_TEX * ALBEDO_TEX * 4, np.float32)
alb.pixels.foreach_get(apx)
apx = apx.reshape(ALBEDO_TEX, ALBEDO_TEX, 4)


def raster_mask(tris_uv, res, grow=2):
    """a res x res bool mask (row 0 = v 0) covering the given UV triangles"""
    from PIL import Image as _I, ImageDraw as _D
    im = _I.new("L", (res, res), 0)
    dr = _D.Draw(im)
    for t in tris_uv:
        dr.polygon([(float(u * res), float(v * res)) for u, v in t], fill=255)
    a = np.array(im) > 0
    for _ in range(grow):
        b = a.copy()
        b[1:] |= a[:-1]; b[:-1] |= a[1:]; b[:, 1:] |= a[:, :-1]; b[:, :-1] |= a[:, 1:]
        a = b
    return a


try:
    import PIL  # noqa: F401
    HAVE_PIL = True
except ImportError:
    HAVE_PIL = False


def raster_mask_np(tris_uv, res, grow=2):
    a = np.zeros((res, res), bool)
    for t in tris_uv:
        p = t * res
        x0, y0 = np.floor(p.min(axis=0)).astype(int)
        x1, y1 = np.ceil(p.max(axis=0)).astype(int)
        xs, ys = np.meshgrid(np.arange(max(x0, 0), min(x1 + 1, res)), np.arange(max(y0, 0), min(y1 + 1, res)))
        q = np.stack([xs.ravel() + 0.5, ys.ravel() + 0.5], axis=1)
        (ax, ay), (bx, by), (cx, cy) = p
        det = (by - cy) * (ax - cx) + (cx - bx) * (ay - cy)
        if abs(det) < 1e-12:
            continue
        l1 = ((by - cy) * (q[:, 0] - cx) + (cx - bx) * (q[:, 1] - cy)) / det
        l2 = ((cy - ay) * (q[:, 0] - cx) + (ax - cx) * (q[:, 1] - cy)) / det
        l3 = 1 - l1 - l2
        e = -0.02
        ok = (l1 >= e) & (l2 >= e) & (l3 >= e)
        a[q[ok, 1].astype(int), q[ok, 0].astype(int)] = True
    for _ in range(grow):
        b = a.copy()
        b[1:] |= a[:-1]; b[:-1] |= a[1:]; b[:, 1:] |= a[:, :-1]; b[:, :-1] |= a[:, 1:]
        a = b
    return a


RM = raster_mask if HAVE_PIL else raster_mask_np
dm = RM(uv[door_dark], ALBEDO_TEX, grow=3)
apx[dm, 0], apx[dm, 1], apx[dm, 2] = [c ** 2.2 for c in DOOR_DARK]
alb.pixels.foreach_set(apx.ravel())

# ------------------------------------------------------------------ materials
def make_mat(name, image):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    mnt = m.node_tree
    mb = next(n for n in mnt.nodes if n.type == "BSDF_PRINCIPLED")
    mb.inputs["Roughness"].default_value = 0.95
    t = mnt.nodes.new("ShaderNodeTexImage")
    t.image = image
    mnt.links.new(t.outputs["Color"], mb.inputs["Base Color"])
    m.use_backface_culling = True
    return m


stone = make_mat(MAT_NAME, alb)
litm = make_mat(LIT_NAME, alb)
me.materials.clear()
me.materials.append(stone)
me.materials.append(litm)
mi = np.zeros(len(me.polygons), np.int64)
mi[lit] = 1
me.polygons.foreach_set("material_index", mi)

# ------------------------------------------------------------------ THE HAND GLYPH
# The Populous hand glyph, modelled here as a raised gold relief (the game's
# logo and the top of the shaman's staff; ascension/refs/hand/): four rounded
# finger bars fanned above, the thumb sweeping in from the left into a spiral
# palm, a round dot at its centre. Built in GLYPH units (centre of the spiral
# at 0,0, x right and y up as seen from outside the face), as half-tubes
# standing out of the panel plane, then scaled onto the measured panel.
def glyph_strokes():
    strokes = []
    # thumb + spiral: one stroke. The outer turn runs from the lower left,
    # under, up the right and over the top; past the upper left it curls in
    # to the inner ring round the dot.
    pts = [(-1.52, -0.08), (-1.36, -0.20), (-1.18, -0.29), (-0.99, -0.35)]
    for th in np.arange(205.0, 846.0, 9.0):
        t = np.clip((th - 470.0) / 90.0, 0, 1)
        r = 0.86 + (0.44 - 0.86) * t * t * (3 - 2 * t)
        pts.append((r * math.cos(math.radians(th)), r * math.sin(math.radians(th))))
    n = len(pts)
    rad = [0.11] * n
    for k in range(3):
        rad[k] = 0.11 * (0.55 + 0.15 * k)
        rad[-1 - k] = 0.11 * (0.55 + 0.15 * k)
    strokes.append((pts, rad))
    for ang in (142.0, 113.0, 86.0, 60.0):
        a = math.radians(ang)
        r0, r1 = (1.12, 1.62) if ang == 142.0 else (1.12, 1.72)
        ps = [(r * math.cos(a), r * math.sin(a)) for r in np.linspace(r0, r1, 7)]
        strokes.append((ps, [0.095, 0.118, 0.125, 0.125, 0.125, 0.118, 0.095]))
    return strokes


def glyph_mesh():
    V, F = [], []
    PROF = np.radians(np.linspace(-95, 95, 5))
    for pts, rad in glyph_strokes():
        P = np.array(pts, float)
        rings = []
        for i in range(len(P)):
            t = P[min(i + 1, len(P) - 1)] - P[max(i - 1, 0)]
            t /= np.linalg.norm(t)
            b = np.array([-t[1], t[0]])
            ring = []
            for ph in PROF:
                q = P[i] + b * rad[i] * math.sin(ph)
                ring.append(len(V))
                V.append((q[0], q[1], rad[i] * math.cos(ph)))
            rings.append(ring)
        for a, b_ in zip(rings[:-1], rings[1:]):
            for k in range(len(PROF) - 1):
                F.append((a[k], a[k + 1], b_[k + 1], b_[k]))
        # rounded caps: a fan to a point just past each end
        for end, ring, sgn in ((0, rings[0], -1), (len(P) - 1, rings[-1], 1)):
            t = P[end] - P[end - sgn] if sgn > 0 else P[0] - P[1]
            t /= np.linalg.norm(t)
            cp = P[end] + t * rad[end] * 0.8
            ci = len(V)
            V.append((cp[0], cp[1], rad[end] * 0.35))
            for k in range(len(PROF) - 1):
                F.append((ring[k], ci, ring[k + 1]) if sgn > 0 else (ring[k + 1], ci, ring[k]))
    # the dot: a low dome
    ci = len(V)
    V.append((0.0, 0.0, 0.17))
    ring_prev = None
    for lat in (35.0, 70.0, 90.0):
        ring = []
        for k in range(10):
            a = 2 * math.pi * k / 10
            rr = 0.17 * math.sin(math.radians(lat))
            ring.append(len(V))
            V.append((rr * math.cos(a), rr * math.sin(a), 0.17 * math.cos(math.radians(lat))))
        if ring_prev is None:
            for k in range(10):
                F.append((ci, ring[k], ring[(k + 1) % 10]))
        else:
            for k in range(10):
                F.append((ring_prev[k], ring[k], ring[(k + 1) % 10], ring_prev[(k + 1) % 10]))
        ring_prev = ring
    V = np.array(V)
    # wind every face outward: away from the nearest point of the skeleton
    skel = np.array([(x, y, 0.0) for pts, _ in glyph_strokes() for x, y in pts] + [(0.0, 0.0, 0.0)])
    out = []
    for f in F:
        q = V[list(f)]
        nrm_ = np.cross(q[1] - q[0], q[2] - q[0])
        c = q.mean(axis=0)
        s0 = skel[np.argmin(np.linalg.norm(skel - c, axis=1))]
        out.append(tuple(f) if np.dot(nrm_, c - s0) >= 0 else tuple(reversed(f)))
    return V, out


# THE TABLET: Meshy carved a realistic hand into this panel (in its geometry,
# texture and normal map alike). A plain stone tablet, a little proud of the
# panel and nearly filling its frame, covers it; the glyph stands on that.
# Its stone is the door slab's clean front-facing atlas patch.
GV, GF = glyph_mesh()
glo, ghi = GV[:, :2].min(axis=0), GV[:, :2].max(axis=0)
U_ = np.cross(np.array([0, 1.0, 0]), PNRM)      # the face's right, seen from outside
U_ /= np.linalg.norm(U_)
V_ = np.cross(PNRM, U_)                         # its up
TW, TH = 0.9 * PW, 0.9 * (PY1 - PY0)
TC = min(TW, TH) * 0.12
TABLET_PROUD, TABLET_BACK = 0.022, 0.03
oct_ = [(-TW / 2 + TC, -TH / 2), (TW / 2 - TC, -TH / 2), (TW / 2, -TH / 2 + TC), (TW / 2, TH / 2 - TC),
        (TW / 2 - TC, TH / 2), (-TW / 2 + TC, TH / 2), (-TW / 2, TH / 2 - TC), (-TW / 2, -TH / 2 + TC)]
tbm = bmesh.new()
tuv = tbm.loops.layers.uv.new("UVMap")
fr_, bk_ = [], []
for (a_, b_) in oct_:
    p = EC + U_ * a_ + V_ * b_
    fr_.append(tbm.verts.new(B(p + PNRM * TABLET_PROUD)))
    bk_.append(tbm.verts.new(B(p - PNRM * TABLET_BACK)))


def tab_uv(k):
    a_, b_ = oct_[k]
    return (a_ / TW + 0.5, b_ / TH + 0.5)


# THE TABLET'S STONE is the Vault's own: the same octagon is laid against
# another face of the same tier (TABLET_STONE_FROM, at the panel's height,
# upright) and Cycles bakes the Meshy base colour seen through it, so the
# tablet wears a patch of real wall stone at full resolution.
def bake_wall_stone(n_px=TABLET_TEX):
    d = {"+x": (-1.0, 0, 0), "-x": (1.0, 0, 0), "+z": (0, 0, -1.0)}[TABLET_STONE_FROM]
    d = np.array(d)
    site, n_ = wall_at(np.array([CC[0], YC, CC[1]]) - d * 3, d)
    rt, up_ = site_frame(site, n_)
    bm2 = bmesh.new()
    uv2 = bm2.loops.layers.uv.new("UVMap")
    f2 = bm2.faces.new([bm2.verts.new(B(site + n_ * 0.02 + rt * a_ + up_ * b_)) for a_, b_ in oct_])
    for lp, k in zip(f2.loops, range(8)):
        lp[uv2].uv = tab_uv(k)
    me2 = bpy.data.meshes.new("tablet_bake")
    bm2.to_mesh(me2)
    bm2.free()
    im = bpy.data.images.new(TABLET_NAME, n_px, n_px, alpha=False)
    m2 = bpy.data.materials.new("tablet_bake")
    m2.use_nodes = True
    tn = m2.node_tree.nodes.new("ShaderNodeTexImage")
    tn.image = im
    m2.node_tree.nodes.active = tn
    me2.materials.append(m2)
    ob2 = bpy.data.objects.new("tablet_bake", me2)
    scene.collection.objects.link(ob2)
    scene.render.engine = "CYCLES"
    for o in scene.objects:
        o.select_set(False)
    ob.select_set(True)
    ob2.select_set(True)
    bpy.context.view_layer.objects.active = ob2
    bpy.ops.object.bake(type="DIFFUSE", pass_filter={"COLOR"}, use_selected_to_active=True,
                        cage_extrusion=0.06, max_ray_distance=0.2, margin=8, target="IMAGE_TEXTURES")
    bpy.data.objects.remove(ob2)
    px_ = np.empty(n_px * n_px * 4, np.float32)
    im.pixels.foreach_get(px_)
    print("MESHY_TABLET_STONE from the %s face at %s: mean %s" % (
        TABLET_STONE_FROM, np.round(site, 2), np.round(px_.reshape(-1, 4)[:, :3].mean(axis=0), 3)))
    return im


tab_im = bake_wall_stone()

f_ = tbm.faces.new(fr_)
for lp, k in zip(f_.loops, range(8)):
    lp[tuv].uv = tab_uv(k)
for k in range(8):
    k2 = (k + 1) % 8
    f_ = tbm.faces.new([fr_[k2], fr_[k], bk_[k], bk_[k2]])
    for lp, kk in zip(f_.loops, (k2, k, k, k2)):
        lp[tuv].uv = tab_uv(kk)
bmesh.ops.recalc_face_normals(tbm, faces=tbm.faces[:])
bmesh.ops.triangulate(tbm, faces=tbm.faces[:])
tme = bpy.data.meshes.new("tablet")
tbm.to_mesh(tme)
tbm.free()
tme.uv_layers[0].name = me.uv_layers.active.name
tme.materials.append(make_mat(TABLET_NAME, tab_im))
tob = bpy.data.objects.new("tablet", tme)
scene.collection.objects.link(tob)
NTAB = len(tme.vertices)

# THE FIRE BOWLS: a chunky carved bowl on a short pedestal, lathed (12
# segments), in the tablet's material (the Vault's own stone)
BOWL_PROFILE = [(0.0, 0.0), (0.55, 0.0), (0.6, 0.08), (0.42, 0.14), (0.4, 0.36), (0.62, 0.46),
                (0.9, 0.62), (1.0, 0.82), (1.02, 0.95), (0.95, 1.0), (0.82, 0.97), (0.72, 0.8),
                (0.45, 0.7), (0.0, 0.68)]
BOWL_SEG = 12
BOWL_SINK = 0.006        # the foot pressed a hair into the ledge, so no light shows under it
bbm = bmesh.new()
buv = bbm.loops.layers.uv.new("UVMap")
_plen = np.concatenate([[0], np.cumsum(np.linalg.norm(np.diff(np.array(BOWL_PROFILE), axis=0), axis=1))])
_plen /= _plen[-1]
for bw in BOWLS:
    c = np.array(bw["centre"]) - np.array([0, BOWL_SINK, 0])
    rings = []
    for (r, y) in BOWL_PROFILE:
        ring = []
        for s in range(BOWL_SEG):
            a = 2 * math.pi * s / BOWL_SEG
            ring.append(bbm.verts.new(B(c + np.array([r * BOWL_R * math.cos(a), y * BOWL_H, r * BOWL_R * math.sin(a)]))))
        rings.append(ring)
    for j in range(len(rings) - 1):
        for s in range(BOWL_SEG):
            s2 = (s + 1) % BOWL_SEG
            # quads all round; the pole rings (radius 0) collapse to triangles
            # in remove_doubles below
            f = bbm.faces.new([rings[j][s], rings[j][s2], rings[j + 1][s2], rings[j + 1][s]])
            for lp, (jj, ss) in zip(f.loops, ((0, s), (0, s + 1), (1, s + 1), (1, s))):
                lp[buv].uv = (ss / BOWL_SEG, _plen[j + jj])
bmesh.ops.remove_doubles(bbm, verts=bbm.verts[:], dist=1e-6)
bmesh.ops.recalc_face_normals(bbm, faces=bbm.faces[:])
bme = bpy.data.meshes.new("bowls")
bbm.to_mesh(bme)
bbm.free()
bme.uv_layers[0].name = me.uv_layers.active.name
bme.materials.append(tme.materials[0])
for p_ in bme.polygons:
    p_.use_smooth = True
bob = bpy.data.objects.new("bowls", bme)
scene.collection.objects.link(bob)
NBOWL = len(bme.vertices)
print("MESHY_BOWLS %d bowls, %d tris" % (len(BOWLS), sum(len(p.vertices) - 2 for p in bme.polygons)))


def G(v):
    return np.array([v[0], v[2], -v[1]])


# the tablet's front must face outward (a recalc can pick inward on so thin a slab)
_fronts = [p for p in tme.polygons if np.dot(G(p.center) - EC, PNRM) > TABLET_PROUD * 0.5]
assert _fronts and all(np.dot(G(p.normal), PNRM) > 0.9 for p in _fronts), "tablet front faces inward"
print("MESHY_TABLET %.3f x %.3f cell, %d tris" % (TW, TH, len(tme.polygons)))

HAND_DY = float(os.environ.get('MESHY_DOOR_HAND_DY', '0.0'))   # the hand's centre above the panel's centre
HAND_SIZE = float(os.environ.get('MESHY_DOOR_HAND_SIZE', '0.84'))
GS = min(HAND_SIZE * (DOOR_X1 - DOOR_X0) / (ghi[0] - glo[0]), HAND_SIZE * (DOOR_Y1 - DOOR_Y0) / (ghi[1] - glo[1]))
gmid = 0.5 * (glo + ghi)
RELIEF_LIFT = 0.35     # of a stroke's radius: how far its centre line stands proud
# the door's face frame at the glyph's centre: outward normal, right (seen from
# outside; game -x), up
HAND_Y = DOOR_FC[1] + HAND_DY
DPN = np.array([0.0, 0.0, -1.0])
DU_ = np.array([-1.0, 0.0, 0.0])
DV_ = np.cross(DPN, DU_)
DEC = np.array([XC, HAND_Y, float(door_z(HAND_Y))])
gpos = (DEC[None, :] + np.outer((GV[:, 0] - gmid[0]) * GS, DU_) + np.outer((GV[:, 1] - gmid[1]) * GS, DV_)
        + np.outer((GV[:, 2] + RELIEF_LIFT * 0.11) * GS + 0.004, DPN))
gpos = to_open(gpos)
_gnrm_ref = PNRM
print("MESHY_GLYPH %d verts %d faces, %.3f x %.3f cell, stands %.3f proud"
      % (len(GV), len(GF), (ghi[0] - glo[0]) * GS, (ghi[1] - glo[1]) * GS, GS * 0.11 * (1 + RELIEF_LIFT)))
# the metal: a ramp across each stroke, dark bronze at its foot to a bright
# gold crest (u = how far the point faces out), so the relief reads at a
# distance under the engine's soft model shade
GRAMP = 32
gold = bpy.data.images.new(GLYPH_NAME, GRAMP, 4, alpha=False)
_t = np.linspace(0, 1, GRAMP) ** 1.5
_ramp = np.array(GLYPH_GOLD_DARK)[None, :] * (1 - _t)[:, None] + np.array(GLYPH_GOLD)[None, :] * _t[:, None]
gold.pixels.foreach_set(np.tile(np.c_[_ramp, np.ones(GRAMP)].astype(np.float32), (4, 1)).ravel())
gmat = make_mat(GLYPH_NAME, gold)
gme = bpy.data.meshes.new("glyph")
gme.from_pydata([B(p) for p in gpos], [], [tuple(f) for f in GF])
_crest = np.clip(GV[:, 2] / 0.12, 0, 1)
_guv = gme.uv_layers.new(name=me.uv_layers.active.name)
for lp in gme.loops:
    _guv.data[lp.index].uv = (0.03 + 0.94 * _crest[lp.vertex_index], 0.5)
gme.materials.append(gmat)
gme.update()
for p_ in gme.polygons:
    p_.use_smooth = True
_gn = np.array([np.dot(G(p_.normal), PNRM) for p_ in gme.polygons])
print("MESHY_GLYPH faces facing out %.0f%%, facing in %.0f%%" % (100 * (_gn > 0.2).mean(), 100 * (_gn < -0.2).mean()))
assert (_gn < -0.2).mean() < 0.02, "glyph faces wound inward"
gob = bpy.data.objects.new("glyph", gme)
scene.collection.objects.link(gob)
gob.vertex_groups.new(name="door").add(list(range(len(gme.vertices))), 1.0, "REPLACE")

# THE DOOR BLOCK: front (two quads, vertical then leaning), back, sides, top,
# foot; built in its OPEN pose (to_open). The front wears
# the tablet's baked wall stone, mirrored at the bend so the join is seamless.
dbm = bmesh.new()
duv = dbm.loops.layers.uv.new("UVMap")
YS_D = [DOOR_Y0, DOOR_BEND, DOOR_Y1]
DV = {}
for ix, x in enumerate((DOOR_X0, DOOR_X1)):
    for iy, y in enumerate(YS_D):
        for iz, dz in enumerate((0.0, DOOR_THICK)):
            DV[(ix, iy, iz)] = dbm.verts.new(B(to_open(np.array([x, y, float(door_z(y)) if iz == 0 else float(door_back(y))]))))
DW_ = DOOR_X1 - DOOR_X0


def dface(keys, uvs):
    f = dbm.faces.new([DV[k] for k in keys])
    for lp, uv_ in zip(f.loops, uvs):
        lp[duv].uv = (0.14 + 0.72 * uv_[0], 0.14 + 0.72 * uv_[1])   # inside the baked octagon (its corners are empty)


# front: x0 is the image's right (game x is mirrored seen from outside)
for iy, (va, vb) in enumerate(((0.0, 1.0), (1.0, 0.0))):
    dface([(0, iy, 0), (1, iy, 0), (1, iy + 1, 0), (0, iy + 1, 0)],
          [(1.0, va), (0.0, va), (0.0, vb), (1.0, vb)])
dface([(1, 0, 1), (0, 0, 1), (0, 1, 1), (1, 1, 1)], [(0, 0), (1, 0), (1, 1), (0, 1)])
dface([(1, 1, 1), (0, 1, 1), (0, 2, 1), (1, 2, 1)], [(0, 0), (1, 0), (1, 1), (0, 1)])
for iy in range(2):
    dface([(0, iy, 1), (0, iy, 0), (0, iy + 1, 0), (0, iy + 1, 1)], [(0, 0), (1, 0), (1, 1), (0, 1)])
    dface([(1, iy, 0), (1, iy, 1), (1, iy + 1, 1), (1, iy + 1, 0)], [(0, 0), (1, 0), (1, 1), (0, 1)])
dface([(0, 2, 0), (1, 2, 0), (1, 2, 1), (0, 2, 1)], [(0, 0), (1, 0), (1, 1), (0, 1)])
dface([(0, 0, 1), (1, 0, 1), (1, 0, 0), (0, 0, 0)], [(0, 0), (1, 0), (1, 1), (0, 1)])
bmesh.ops.recalc_face_normals(dbm, faces=dbm.faces[:])
bmesh.ops.triangulate(dbm, faces=dbm.faces[:])
dme = bpy.data.meshes.new("door")
dbm.to_mesh(dme)
dbm.free()
dme.uv_layers[0].name = me.uv_layers.active.name
dme.materials.append(tme.materials[0])
dob = bpy.data.objects.new("door", dme)
scene.collection.objects.link(dob)
dob.vertex_groups.new(name="door").add(list(range(len(dme.vertices))), 1.0, "REPLACE")
NDOOR = len(dme.vertices)
_fr = [p_ for p_ in dme.polygons if np.dot(G(p_.normal), PNRM) > 0.9]
_bk = [p_ for p_ in dme.polygons if np.dot(G(p_.normal), PNRM) < -0.9]
assert len(_fr) >= 2 and len(_bk) >= 2 and all(np.dot(G(p_.center) - DOOR_F, PNRM) > -0.01 for p_ in _fr), "door faces wound inward"
for o in scene.objects:
    o.select_set(False)
gob.select_set(True)
dob.select_set(True)
tob.select_set(True)
bob.select_set(True)
ob.select_set(True)
bpy.context.view_layer.objects.active = ob
bpy.ops.object.join()
me = ob.data
co = np.empty(len(me.vertices) * 3)
me.vertices.foreach_get("co", co)
gall = np.stack([co[0::3], co[2::3], -co[1::3]], axis=1)
assert len(gall) == NV + len(GV) + NDOOR + NTAB + NBOWL, (len(gall), NV, len(GV), NDOOR, NTAB, NBOWL)
_gi = ob.vertex_groups["door"].index
is_slab = np.array([any(g_.group == _gi for g_ in v_.groups) for v_ in me.vertices])
assert is_slab.sum() == len(GV) + NDOOR and not is_slab[:NV].any(), is_slab.sum()
print("MESHY_DOOR_GROUP %d vertices (door %d + glyph %d)" % (is_slab.sum(), NDOOR, len(GV)))

# ------------------------------------------------------------------ the keyframes as shape keys
ob.shape_key_add(name="Basis")
POSES = {}
for f in FRAMES:
    P = gall + SHIFT[f]
    # the door: built OPEN (on the tablet); the shut frames bring it back down in front of the doorway
    P[is_slab] = (gall[is_slab] if f == "obj191" else to_closed(gall[is_slab])) + SHIFT[f]
    if EXTRA[f][PETAL_V].max() > 0.05:
        for s_ in range(4):
            m = np.zeros(len(gall), bool)
            m[:NV] = (HINGE_W > 0) & (csec == s_)
            w_ = HINGE_W[m[:NV]][:, None]
            P[m] = gall[m] + w_ * (fold(gall[m], s_, FOLD[s_]) - gall[m]) + SHIFT[f]
        # stretch the folded petals about the hinge so the closed bud is as
        # tall as the original's closed spire
        pm = np.zeros(len(gall), bool)
        pm[:NV] = HINGE_W > 0
        yh = Y_HINGE + SHIFT[f][1]
        want = RF[f][:, 1].max()
        ky = (want - yh) / (P[pm, 1].max() - yh)
        if ky > 1.0:
            P[pm, 1] = yh + (P[pm, 1] - yh) * ky
        print("MESHY_BUD %s stretched x%.3f to y %.3f" % (f, ky, want))
        m = np.zeros(len(gall), bool)
        m[:NV] = core_top
        c0 = np.array([CC[0], Y_HINGE, CC[1]])
        P[m] = c0 + (gall[m] - c0) * np.array([0.5, 0.35, 0.5]) + SHIFT[f]
    POSES[f] = P
    sk = ob.shape_key_add(name=f)
    sk.data.foreach_set("co", to_blender(P).ravel())
    sk.value = 0.0
    F = RF[f]
    print("MESHY_POSE %s bbox %s %s  original %s %s" % (f, np.round(P.min(axis=0), 3), np.round(P.max(axis=0), 3),
                                                        np.round(F.min(axis=0), 3), np.round(F.max(axis=0), 3)))
ob.active_shape_key_index = 0
ntris = sum(len(p.vertices) - 2 for p in me.polygons)
print("MESHY_VAULT tris=%d verts=%d bbox %s %s original %s %s" % (ntris, len(me.vertices),
      np.round(gall.min(axis=0), 3), np.round(gall.max(axis=0), 3), np.round(R_LO, 3), np.round(R_HI, 3)))

with open(OUT_FIRE, "w") as fh:
    json.dump({"model": BASE, "note": "fire panels cloned from the original's own (game frame): 'from' "
               "is an original panel's four corners, 'to' where each goes; written by "
               "tools/blender/fit_meshy_vault.py",
               "panels": fire_panels,
               "crown": {"axis": [float(AXIS[0]), float(AXIS[2])], "rim_y": CF_RIM_Y, "gutter_y": CF_FLOOR_Y,
                         "crest_radius": CF_R_OPEN, "foot_y": CF_FOOT, "top_y": CF_TOP,
                         "panels": len(crown_fire)},
               "bowls": [{"centre": b_["centre"], "radius": BOWL_R, "height": BOWL_H, "sink": BOWL_SINK,
                          "ledge_y": b_["ledge_y"]} for b_ in BOWLS]}, fh, indent=0)
print("WROTE", OUT_FIRE)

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

# ------------------------------------------------------------------ the .blend source (rule 3: ours, kept beside the glb's other sources)
OUT_BLEND = os.path.join(ROOT, "ascension", "blend", "monument_vault_meshy_door.blend")
if os.environ.get("MESHY_NO_BLEND", "0") == "0":
    # drop the 33 MB Meshy source texture and everything only it used, pack the
    # generated images (albedo, tablet stone, gold ramp), save compressed
    bpy.data.images.remove(base_im)
    if src_mat.users == 0:
        bpy.data.materials.remove(src_mat)
    for im_ in list(bpy.data.images):
        if im_.users == 0 or im_.name in ("meshy_normal_os",):
            bpy.data.images.remove(im_)
    for im_ in bpy.data.images:
        if im_.source == "GENERATED" or im_.packed_file is None and im_.size[0] > 0 and not im_.filepath:
            im_.pack()
    os.makedirs(os.path.dirname(OUT_BLEND), exist_ok=True)
    bpy.ops.wm.save_as_mainfile(filepath=OUT_BLEND, compress=True, copy=True)
    print("WROTE", OUT_BLEND, os.path.getsize(OUT_BLEND))

# ------------------------------------------------------------------ previews
if PREVIEW:
    os.makedirs(PREVIEW, exist_ok=True)
    mnt = stone.node_tree
    mb = next(n for n in mnt.nodes if n.type == "BSDF_PRINCIPLED")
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
    lb = next(n for n in litm.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
    lt = next(n for n in litm.node_tree.nodes if n.type == "TEX_IMAGE")
    litm.node_tree.links.new(lt.outputs["Color"], lb.inputs["Emission Color"])
    lb.inputs["Emission Strength"].default_value = 1.0
    # the fire panels where the game will draw them: flat orange quads
    fm = bpy.data.materials.new("fire_preview")
    fm.use_nodes = True
    fb = next(n for n in fm.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
    fb.inputs["Base Color"].default_value = (1.0, 0.35, 0.05, 1)
    fb.inputs["Emission Color"].default_value = (1.0, 0.35, 0.05, 1)
    fb.inputs["Emission Strength"].default_value = 2.0
    fbm = bpy.data.meshes.new("fire")
    fv = [B(np.array(q)) for fp in fire_panels for q in fp["to"]]
    fbm.from_pydata(fv, [], [tuple(range(i, i + 4)) for i in range(0, len(fv), 4)])
    fbm.materials.append(fm)
    fire_ob = bpy.data.objects.new("fire", fbm)
    scene.collection.objects.link(fire_ob)
    ref_glb = os.path.join(wd, "obj190.glb")
    subprocess.run(["python3", os.path.join(ROOT, "tools", "blender", "export_reference.py"),
                    BASE, ref_glb], check=True, stdout=subprocess.DEVNULL)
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
    span, hgt = 3.0, 4.2
    scene.render.resolution_x, scene.render.resolution_y = 500, int(500 * hgt / span * 1.05)
    cam.data.ortho_scale = hgt * 1.05
    target = Vector((0, 0, hgt * 0.47))
    a_p = math.radians(18)
    # game -z (the door) is Blender +y: look from +y
    cam.location = target + Vector((0, math.cos(a_p), math.sin(a_p))) * 20
    cam.rotation_euler = (target - cam.location).to_track_quat("-Z", "Y").to_euler()
    turn = [o for o in refs if o.parent is None] + [ob, fire_ob]
    keys = ob.data.shape_keys.key_blocks

    def pose(name):
        for kb in keys[1:]:
            kb.value = 1.0 if kb.name == name else 0.0

    for yaw in (0, 90, 180, 270):
        a = math.radians(yaw)
        for o in turn:
            o.rotation_mode = "XYZ"
            o.rotation_euler = (o.rotation_euler.x if o not in (ob, fire_ob) else 0, o.rotation_euler.y, a)
        for which in ("ref", "meshy"):
            ob.hide_render = which == "ref"
            fire_ob.hide_render = which == "ref"
            for o in refs:
                o.hide_render = which == "meshy"
            scene.render.filepath = os.path.join(PREVIEW, "obj190_%03d_%s.png" % (yaw, which))
            bpy.ops.render.render(write_still=True)
    for yaw in (0, 35):
        for o in turn:
            o.rotation_euler = (o.rotation_euler.x if o not in (ob, fire_ob) else 0, o.rotation_euler.y,
                                math.radians(yaw))
        for name in ["obj190"] + FRAMES:
            pose(name)
            for which in ("ref", "meshy"):
                ob.hide_render = which == "ref"
                fire_ob.hide_render = which == "ref"
                for o in refs:
                    o.hide_render = which == "meshy"
                    # the reference has no shape keys: its poses are not shown
                if which == "ref" and name != "obj190":
                    continue
                scene.render.filepath = os.path.join(PREVIEW, "obj190_pose%03d_%s_%s.png" % (yaw, name, which))
                bpy.ops.render.render(write_still=True)
    pose("obj190")
    # the emblem close up, square on and from 30 degrees
    for o in turn:
        o.rotation_euler = (o.rotation_euler.x if o not in (ob, fire_ob) else 0, o.rotation_euler.y, 0)
    ob.hide_render = fire_ob.hide_render = False
    for o in refs:
        o.hide_render = True
    scene.render.resolution_x = scene.render.resolution_y = 700
    cam.data.ortho_scale = max(PW, PY1 - PY0) * 1.35
    tgt = B(EC)
    for tag, yaw_c, pitch_c in (("front", 0, 5), ("side", 30, 15)):
        d = Vector((math.sin(math.radians(yaw_c)), math.cos(math.radians(yaw_c)), math.tan(math.radians(pitch_c))))
        cam.location = tgt + d.normalized() * 20
        cam.rotation_euler = (tgt - cam.location).to_track_quat("-Z", "Y").to_euler()
        scene.render.filepath = os.path.join(PREVIEW, "obj190_emblem_%s.png" % tag)
        bpy.ops.render.render(write_still=True)
print("MESHY_VAULT_OK")
