# THE BOAT HUT'S SLIPWAY (OURS). Run from fit_meshy_buildings.py for "boathut",
# after the fitted glb and its normal map are written (it re-opens both and writes
# them back, the way fit_meshy_tribes.add_leaves does for the spy huts). Also runs
# on its own against the files in ascension_data/models:
#
#   /Applications/Blender.app/Contents/MacOS/Blender --background \
#       --python tools/blender/add_boathut_slip.py
#
# Feedback: "the boat model has no access for boats to get to the water". The Meshy
# hut is a closed thatched drum with a small door; the original's boat house has
# a wide bay opening on the water side. The decoded footprint (gamedata/
# footprints.json, SHAPES record 43: entrance arrow (0,-2), LAUNCH cell (0,+2),
# sea cells = the whole +2 row) puts the water on game +z, the side OPPOSITE the
# door (-z, where Meshy's own gangway is). The original model agrees: at +z a
# 2-cell-wide bay with a plank floor (tile 6,18, top y 0.29, x +-0.48, z 0.27..
# 1.31); the two chained panels at -z are the door gangway's rails. Yard boats
# are created on the centre of the launch cell, game (0, +2.0)
# (sim/Yards.gd launch_point; the hull on the slip is drawn there too).
#
# WHAT IS ADDED (game frame, +z toward the water; all of it one material):
#   * an ARCH cut through the +z wall (exact boolean), 1.48 wide, 0.85 high, and
#     the cut faces textured as timber;
#   * a timber frame round it: two jamb posts and a segmented lintel following
#     the wall's curve;
#   * the SLIPWAY: two beams on the ground and 13 planks on them, from inside the
#     hut (z 0.3) out to z 1.68 (the original's own box end; the launch cell's
#     centre, where boats appear, is 2.0), sloping down 0.24 -> 0.16, a log rail each side on posts, and two taller mooring posts at
#     the end. Deck 1.04 wide (the boat is 0.56 wide, 1.22 long).
#   The door and its gangway at -z are untouched.
#
# THE ATLAS (as meshy_leaves.py): the albedo is full, so the paint is squeezed to
# the top 7/8 (v -> 0.125 + 0.875 v) and the bottom 1/8 holds 2 rows x 16 cells of
# 128 px (64 px in the 1024 object-space normal map): row 0 planks, row 1 logs,
# column k = one constant normal (SLOTS), so each slipway face takes the cell
# nearest its own normal. The wood colour is read off the model's own gangway
# planks (already tone-graded), so the slipway matches them. Nothing here is
# blue, so the tribe mask is untouched.
#
# Faces in the strip (UV v < STRIP) that form their own loose part are the
# slipway for make_meshy_building_stages.py (built late, broken when damaged).
import bpy
import bmesh
import json
import math
import os
import random
import sys

import numpy as np
from mathutils import Vector

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import meshy_leaves as ML   # noqa: E402  (squeeze_rows, STRIP)

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
OUT_DIR = os.path.join(ROOT, "ascension_data", "models")

STRIP = ML.STRIP
CELL = 128                       # albedo cell (the normal map's is half)

# the opening, game frame: half-width, straight height, ellipse height, floor
ARCH_RX, ARCH_Y0, ARCH_STRAIGHT, ARCH_RY = 0.74, 0.10, 0.55, 0.30
WALL_R, WALL_CZ = 1.47, 0.05      # the hut's wall at +z: z = WALL_CZ + sqrt(R^2 - x^2)
# the slipway
Z0, Z1 = 0.30, 1.68
HW = 0.52                         # deck half width
Y_TOP0, Y_TOP1 = 0.24, 0.16       # deck top at Z0 and Z1
PLANK_T, PLANK_L, PLANK_GAP, PLANKS = 0.035, 0.128, 0.012, 13
RAIL_X, RAIL_R = 0.62, 0.05
BEAM_X = (0.30, 0.42)


def B(x, y, z):
    """game (x, y, z) -> Blender (x, -z, y)."""
    return Vector((x, -z, y))


def deck_y(z):
    return Y_TOP0 + (Y_TOP1 - Y_TOP0) * (z - Z0) / (Z1 - Z0)


# ---- the 16 normal slots (game frame) -----------------------------------------
def _slots():
    s = []
    for k in range(8):                         # horizontal, every 45 deg, +x then toward +z
        a = k * math.pi / 4
        s.append((math.cos(a), 0.0, math.sin(a)))
    s.append((0.0, 1.0, 0.0))                  # 8 up
    t = math.radians(5.0)                      # 9 the deck: tilted toward +z (it falls that way)
    s.append((0.0, math.cos(t), math.sin(t)))
    for x, z in ((1, 0), (-1, 0), (0, 1), (0, -1)):   # 10..13 half-up toward +x -x +z -z
        s.append((x * 0.7071, 0.7071, z * 0.7071))
    s.append((0.0, -1.0, 0.0))                 # 14 down
    s.append((0.0, 1.0, 0.0))                  # 15 spare
    return np.array(s, np.float32)


SLOTS = _slots()


def slot_of(n):
    return int(np.argmax(SLOTS @ np.array(n, np.float32)))


# ---- the cell textures --------------------------------------------------------
def _noise1(rng, n, k):
    """smooth 1-D noise of n samples with about k knots."""
    kn = rng.random(k + 2)
    x = np.linspace(0, k, n)
    i = np.floor(x).astype(int)
    f = x - i
    f = f * f * (3 - 2 * f)
    return kn[i] * (1 - f) + kn[i + 1] * f


def wood_cell(rgb, kind, seed):
    """A CELL x CELL wood texture, grain along u (columns). kind 0 plank, 1 log."""
    rng = np.random.default_rng(seed)
    base = np.array(rgb, np.float32)
    img = np.empty((CELL, CELL, 3), np.float32)
    streak = _noise1(rng, CELL, 14 if kind == 0 else 9)[:, None]      # varies with v
    fine = np.stack([_noise1(rng, CELL, 40) for _ in range(CELL)])    # (v, u)
    g = 0.80 + 0.22 * streak + 0.10 * (fine - 0.5)
    if kind == 1:
        g *= 0.82                                                      # bark: darker, stripier
        g *= 0.92 + 0.16 * _noise1(rng, CELL, 24)[:, None]
    for c in range(3):
        img[..., c] = base[c] * g[..., 0] if g.ndim == 3 else base[c] * g
    v = np.arange(CELL)
    if kind == 0:                                                      # plank edges: dark seams
        edge = np.minimum(v, CELL - 1 - v)
        img *= np.clip(0.55 + edge / 7.0, 0, 1)[:, None, None]
        for _ in range(2):                                             # a knot or two
            cx, cy, r = rng.integers(10, CELL - 10), rng.integers(24, CELL - 24), rng.integers(4, 7)
            yy, xx = np.ogrid[:CELL, :CELL]
            d = ((xx - cx) / 1.8) ** 2 + (yy - cy) ** 2
            img *= np.where(d < r * r, 0.72, 1.0)[..., None]
    else:                                                              # rolls to dark at the rim
        edge = np.minimum(v, CELL - 1 - v)
        img *= np.clip(0.7 + edge / 18.0, 0, 1)[:, None, None]
    return np.clip(img, 0, 1)


def strip_albedo(W, rgb):
    h = int(round(W * STRIP))
    cw = W // 16
    assert cw == CELL, "slip strip: albedo width %d" % W
    out = np.zeros((h, W, 3), np.float32)
    for row in range(2):
        for col in range(16):
            out[row * cw:(row + 1) * cw, col * cw:(col + 1) * cw] = wood_cell(rgb, row, 700 + row * 16 + col)
    return out


def strip_normal(W):
    h = int(round(W * STRIP))
    cw = W // 16
    out = np.zeros((h, W, 3), np.float32)
    for row in range(2):
        for col in range(16):
            out[row * cw:(row + 1) * cw, col * cw:(col + 1) * cw] = SLOTS[col] * 0.5 + 0.5
    return out


# ---- geometry builders (game frame in, Blender verts out) ---------------------
class Parts:
    """Collects solids as lists of (verts-as-game-points, kind) faces."""

    def __init__(self):
        self.faces = []        # (list of game (x,y,z), row)

    def solid(self, pts, quads, row, centre=None):
        """pts: game points; quads: index tuples. Faces are oriented away from
        the solid's centre; bottom-facing ones are dropped."""
        P = [np.array(p, np.float64) for p in pts]
        c = np.mean(P, axis=0) if centre is None else np.array(centre)
        for q in quads:
            f = [P[i] for i in q]
            n = np.cross(f[1] - f[0], f[2] - f[0])
            if np.linalg.norm(n) < 1e-12:
                continue
            fc = np.mean(f, axis=0)
            if np.dot(n, fc - c) < 0:
                f = f[::-1]
                n = -n
            if n[1] / np.linalg.norm(n) < -0.8:
                continue
            self.faces.append(([tuple(p) for p in f], row))

    def box(self, x0, x1, z0, z1, y_bot, ytop0, ytop1, row):
        """prism x0..x1, z0..z1, bottom y_bot, top falling from ytop0 (at z0) to ytop1 (z1)."""
        p = [(x0, y_bot, z0), (x1, y_bot, z0), (x1, y_bot, z1), (x0, y_bot, z1),
             (x0, ytop0, z0), (x1, ytop0, z0), (x1, ytop1, z1), (x0, ytop1, z1)]
        self.solid(p, [(0, 1, 2, 3), (4, 5, 6, 7), (0, 1, 5, 4), (1, 2, 6, 5), (2, 3, 7, 6), (3, 0, 4, 7)], row)

    def prism(self, a, b, r, row, sides=8, caps=True, up=(0, 1, 0)):
        a, b = np.array(a, np.float64), np.array(b, np.float64)
        ax = b - a
        ax /= np.linalg.norm(ax)
        up = np.array(up, np.float64)
        if abs(np.dot(ax, up)) > 0.95:
            up = np.array([1.0, 0, 0])
        u = np.cross(ax, up)
        u /= np.linalg.norm(u)
        v = np.cross(ax, u)
        ra, rb = [], []
        for k in range(sides):
            t = 2 * math.pi * (k + 0.5) / sides       # faces centred on 0/45/90...
            o = (u * math.cos(t) + v * math.sin(t)) * r / math.cos(math.pi / sides)
            ra.append(tuple(a + o))
            rb.append(tuple(b + o))
        pts = ra + rb
        quads = [(k, (k + 1) % sides, sides + (k + 1) % sides, sides + k) for k in range(sides)]
        if caps:
            quads.append(tuple(range(sides)))
            quads.append(tuple(range(sides, 2 * sides)))
        self.solid(pts, quads, row, centre=(a + b) / 2)


def build_slip(rng):
    P = Parts()
    # beams on the ground under the deck
    for sx in (-1, 1):
        x0, x1 = sorted((sx * BEAM_X[0], sx * BEAM_X[1]))
        P.box(x0, x1, Z0 - 0.05, Z1, 0.0, deck_y(Z0 - 0.05) - PLANK_T, deck_y(Z1) - PLANK_T, 1)
    # planks
    pitch = (Z1 - Z0 - PLANK_L) / (PLANKS - 1)
    for i in range(PLANKS):
        za = Z0 + i * pitch
        zb = za + PLANK_L
        lw = HW + rng.uniform(-0.015, 0.015)
        P.box(-lw, lw, za, zb, deck_y(za) - PLANK_T, deck_y(za), deck_y(zb), 0)
    # rails and their posts
    post_z = [0.55, 1.05, 1.55]
    for sx in (-1, 1):
        x = sx * RAIL_X
        a = (x, deck_y(Z0 + 0.05) + 0.10, Z0 + 0.05)
        b = (x, deck_y(Z1) + 0.10, Z1)
        P.prism(a, b, RAIL_R, 1)
        for z in post_z:
            top = deck_y(z) + 0.10 + RAIL_R + 0.02
            P.prism((x, 0.0, z), (x, top, z), 0.052, 1, caps=True)
    # two taller mooring posts at the end
    for sx in (-1, 1):
        P.prism((sx * (RAIL_X + 0.06), 0.0, Z1 - 0.09), (sx * (RAIL_X + 0.06), 0.48, Z1 - 0.09), 0.07, 1)
    return P


def arch_path(n=11, rx=ARCH_RX + 0.065, ry=ARCH_RY + 0.045):
    """The lintel's centreline: jamb top -> over the crown -> jamb top, proud of the wall."""
    pts = []
    for i in range(n):
        t = math.pi * i / (n - 1)
        x = rx * math.cos(t)
        y = ARCH_Y0 + ARCH_STRAIGHT + ry * math.sin(t)
        z = WALL_CZ + math.sqrt(WALL_R ** 2 - x ** 2) + 0.04
        pts.append((x, y, z))
    return pts


def build_frame():
    P = Parts()
    jx = ARCH_RX + 0.065
    for sx in (-1, 1):
        x = sx * jx
        z = WALL_CZ + math.sqrt(WALL_R ** 2 - x ** 2) + 0.04
        P.prism((x, 0.0, z), (x, ARCH_Y0 + ARCH_STRAIGHT - 0.0, z), 0.058, 1)
    path = arch_path()
    for a, b in zip(path[:-1], path[1:]):
        P.prism(a, b, 0.05, 1, sides=6, caps=False)
    return P


CUT_Z = (0.85, 2.0)


def make_cutter():
    """The arch prism, as a Blender mesh object, cutting through the +z wall."""
    n = 8
    prof = [(-ARCH_RX, ARCH_Y0), (-ARCH_RX, ARCH_Y0 + ARCH_STRAIGHT)]
    for i in range(1, n):
        t = math.pi - math.pi * i / n
        prof.append((ARCH_RX * math.cos(t), ARCH_Y0 + ARCH_STRAIGHT + ARCH_RY * math.sin(t)))
    prof += [(ARCH_RX, ARCH_Y0 + ARCH_STRAIGHT), (ARCH_RX, ARCH_Y0)]
    zs = CUT_Z
    bm = bmesh.new()
    rings = []
    for z in zs:
        rings.append([bm.verts.new(B(x, y, z)) for x, y in prof])
    m = len(prof)
    for i in range(m):
        j = (i + 1) % m
        bm.faces.new([rings[0][i], rings[0][j], rings[1][j], rings[1][i]])
    bm.faces.new(rings[0][::-1])
    bm.faces.new(rings[1])
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    me = bpy.data.meshes.new("cutter")
    bm.to_mesh(me)
    bm.free()
    ob = bpy.data.objects.new("cutter", me)
    bpy.context.scene.collection.objects.link(ob)
    return ob


def wood_rgb(ob, A):
    """The gangway planks' colour in the (graded) albedo: the median of texels
    under the upward faces on the -z side, low and flat."""
    me = ob.data
    uvl = me.uv_layers.active.data
    H, W = A.shape[:2]
    samples = []
    for p in me.polygons:
        c = Vector((0, 0, 0))
        for vi in p.vertices:
            c += me.vertices[vi].co
        c /= len(p.vertices)
        if -c.y < -1.1 and c.z < 0.2 and p.normal.z > 0.8:
            for li in p.loop_indices:
                u, v = uvl[li].uv
                samples.append(A[min(H - 1, max(0, int(v * H))), min(W - 1, max(0, int(u * W))), :3])
    if not samples:
        return (0.35, 0.22, 0.12), 0
    s = np.array(samples)
    print("SLIP wood percentiles 25/50/75/90", [np.round(np.percentile(s, q, axis=0) * 255).astype(int).tolist() for q in (25, 50, 75, 90)])
    # the cell texture averages ~0.78 of its base (grain, seams, bark), so lift the median to match
    return tuple(min(1.0, float(x) * 1.3) for x in np.median(s, axis=0)), len(samples)


def apply(glb, out_nrm, log=print):
    """Add the arch, its frame and the slipway to the fitted `glb` (and its
    normal map) in place. Returns a dict for the model's json."""
    bpy.ops.wm.read_factory_settings(use_empty=True)
    before = set(bpy.data.objects)
    bpy.ops.import_scene.gltf(filepath=glb)
    ob = next(o for o in bpy.data.objects if o not in before and o.type == "MESH")
    for o in bpy.data.objects:
        o.select_set(False)
    ob.select_set(True)
    bpy.context.view_layer.objects.active = ob
    if ob.parent is not None:
        bpy.ops.object.parent_clear(type="CLEAR_KEEP_TRANSFORM")
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
    me = ob.data
    tris0 = sum(len(p.vertices) - 2 for p in me.polygons)
    nt = ob.active_material.node_tree
    tex = next(n for n in nt.nodes if n.type == "TEX_IMAGE" and n.image is not None
               and n.image.colorspace_settings.name == "sRGB")
    img = tex.image
    W, H = img.size
    A = np.array(img.pixels[:], np.float32).reshape(H, W, img.channels)
    rgb, nsamp = wood_rgb(ob, A)
    log("SLIP wood colour %s from %d gangway texels" % (np.round(np.array(rgb) * 255).astype(int).tolist(), nsamp))

    # ---- the arch (exact boolean; the cutter's own faces carry material slot 1)
    cutter = make_cutter()
    cm = bpy.data.materials.new("cut_marker")
    cutter.data.materials.append(cm)
    me.materials.append(bpy.data.materials.new("cut_marker_dst"))
    mod = ob.modifiers.new("arch", "BOOLEAN")
    mod.operation = "DIFFERENCE"
    mod.operand_type = "OBJECT"
    mod.object = cutter
    mod.solver = "EXACT"
    mod.material_mode = "TRANSFER"
    bpy.ops.object.modifier_apply(modifier="arch")
    bpy.data.objects.remove(cutter)
    cut_idx = [i for i, m in enumerate(me.materials) if m is not None and m.name.startswith("cut_marker")]
    log("SLIP boolean: materials %s, polygons by slot %s" % (
        [m.name if m else None for m in me.materials],
        {i: sum(1 for p in me.polygons if p.material_index == i) for i in range(len(me.materials))}))

    # ---- geometry, squeeze, cells
    rng = random.Random("boathut-slip")
    bm = bmesh.new()
    bm.from_mesh(me)
    uvl = bm.loops.layers.uv.active
    # The Meshy shell is not watertight, so the exact boolean cannot tell inside
    # from outside: it SPLITS the shell along the arch's outline (what we want) but
    # keeps the cutter's own faces and leaves the wall in the hole. So the cutter's
    # faces go, and so does every hut face whose centre lies inside the arch.
    def in_arch(f):
        c = f.calc_center_median()
        x, y, z = c.x, c.z, -c.y
        if not (0.9 < z < 2.0 and abs(x) < ARCH_RX - 1e-4 and y > ARCH_Y0 + 1e-4):
            return False
        top = ARCH_Y0 + ARCH_STRAIGHT
        return y <= top or (x / ARCH_RX) ** 2 + ((y - top) / ARCH_RY) ** 2 < 1.0
    gone = [f for f in bm.faces if f.material_index in cut_idx or in_arch(f)]
    log("SLIP arch: %d faces removed (%d of them the cutter's)" % (
        len(gone), sum(1 for f in gone if f.material_index in cut_idx)))
    bmesh.ops.delete(bm, geom=gone, context="FACES")
    cut_faces = [f for f in bm.faces if f.material_index in cut_idx]
    for f in bm.faces:
        if f not in cut_faces:
            for l in f.loops:
                l[uvl].uv.y = STRIP + (1.0 - STRIP) * l[uvl].uv.y

    def cell_uv(row, col, a, b):
        return ((col + 0.04 + 0.92 * a) / 16.0, (row + 0.04 + 0.92 * b) * (STRIP / 2.0))

    def game_normal(f):
        n = f.normal
        return (n.x, n.z, -n.y)

    def texture_face(f, row):
        """Strip UVs on face f: the cell of the slot nearest its normal, the face
        projected on its own plane with u along the longest edge."""
        col = slot_of(game_normal(f))
        vs = [l.vert.co for l in f.loops]
        n = f.normal.normalized()
        edges = [(vs[(i + 1) % len(vs)] - vs[i]) for i in range(len(vs))]
        e1 = max(edges, key=lambda e: e.length).normalized()
        e2 = n.cross(e1).normalized()
        us = [v.dot(e1) for v in vs]
        ws = [v.dot(e2) for v in vs]
        u0, u1, w0, w1 = min(us), max(us), min(ws), max(ws)
        for l, u, w in zip(f.loops, us, ws):
            a = (u - u0) / max(u1 - u0, 1e-6)
            b = (w - w0) / max(w1 - w0, 1e-6)
            l[uvl].uv = cell_uv(row, col, a, b)

    for f in bm.faces:
        f.material_index = 0
    added = 0
    for P in (build_frame(), build_slip(rng)):
        for pts, row in P.faces:
            vs = [bm.verts.new(B(*p)) for p in pts]
            try:
                f = bm.faces.new(vs)
            except ValueError:
                continue
            f.normal_update()
            texture_face(f, row)
            added += len(pts) - 2
    bm.normal_update()
    bm.to_mesh(me)
    bm.free()
    me.update()
    while len(me.materials) > 1:
        me.materials.pop(index=len(me.materials) - 1)
    if "Col" not in me.color_attributes:       # the importer drops COLOR_0; the game wants it (all 1)
        me.color_attributes.new("Col", "BYTE_COLOR", "POINT")
    for ca in me.color_attributes:
        ca.data.foreach_set("color", np.ones(len(me.vertices) * 4, dtype=np.float32)
                            if ca.domain == "POINT" else np.ones(len(me.loops) * 4, dtype=np.float32))

    # ---- the albedo
    sh = int(round(W * STRIP))
    new = np.ones((H, W, 4), np.float32)
    new[:sh, :, :3] = strip_albedo(W, rgb)
    new[sh:, :, :3] = ML.squeeze_rows(A[..., :3], H - sh)
    nimg = bpy.data.images.new(img.name + "_slip", W, H, alpha=False)
    nimg.colorspace_settings.name = img.colorspace_settings.name
    nimg.pixels.foreach_set(new.ravel())
    nimg.update()
    tex.image = nimg
    # ---- the normal map
    ni = bpy.data.images.load(out_nrm)
    NW, NH = ni.size
    Nn = np.array(ni.pixels[:], np.float32).reshape(NH, NW, ni.channels)[..., :3]
    nsh = int(round(NW * STRIP))
    nb = ML.squeeze_rows(Nn, NH - nsh)
    v = nb * 2 - 1
    v /= np.maximum(np.linalg.norm(v, axis=-1, keepdims=True), 1e-6)
    full = np.ones((NH, NW, 4), np.float32)
    full[:nsh, :, :3] = strip_normal(NW)
    full[nsh:, :, :3] = v * 0.5 + 0.5
    out = bpy.data.images.new("slip_normal_out", NW, NH, alpha=False)
    out.colorspace_settings.name = "Non-Color"
    out.pixels.foreach_set(full.ravel())
    out.filepath_raw = out_nrm
    out.file_format = "PNG"
    out.save()

    for o in bpy.data.objects:
        o.select_set(False)
    ob.select_set(True)
    bpy.context.view_layer.objects.active = ob
    bpy.ops.export_scene.gltf(filepath=glb, use_selection=True, export_format="GLB",
                              export_yup=True, export_apply=False, export_texcoords=True,
                              export_normals=True, export_tangents=False,
                              export_materials="EXPORT",
                              export_image_format="JPEG", export_jpeg_quality=88,
                              export_vertex_color="NAME", export_vertex_color_name="Col",
                              export_all_vertex_colors=False)
    tris1 = sum(len(p.vertices) - 2 for p in me.polygons)
    log("SLIP tris %d -> %d (+%d: arch cut %+d, frame+slip %d)" % (
        tris0, tris1, tris1 - tris0, tris1 - tris0 - added, added))
    return {"tris_before": tris0, "tris": tris1, "added": tris1 - tris0, "wood_rgb": [round(c, 3) for c in rgb],
            "arch": {"half_width": ARCH_RX, "height": ARCH_Y0 + ARCH_STRAIGHT + ARCH_RY},
            "slip": {"z": [Z0, Z1], "half_width": HW, "deck_y": [Y_TOP0, Y_TOP1], "launch_z": 2.0}}


if __name__ == "__main__":
    glb = os.path.join(OUT_DIR, "boathut_meshy.glb")
    nrm = os.path.join(OUT_DIR, "boathut_tribe_normal.png")
    info = apply(glb, nrm)
    jp = os.path.join(OUT_DIR, "boathut_meshy.json")
    j = json.load(open(jp))
    j["slipway"] = info
    json.dump(j, open(jp, "w"), indent=1)
