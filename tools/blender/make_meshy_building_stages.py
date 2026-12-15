# ASCENSION MESHY BUILDING STAGES (OURS) - construction and damage stages for
# every Meshy building, so a Meshy building under construction, hit, burnt,
# dismantled or repaired stays a Meshy building instead of falling back to the
# original model's stages. Our own assets: exempt from CLAUDE.md rule 3 for now.
# Blender 5.0.1, ~1 min for all ten:
#
#   /Applications/Blender.app/Contents/MacOS/Blender --background \
#       --python tools/blender/make_meshy_building_stages.py
#
#   env STAGES_ONLY=temple,hut      build only these files (default: all)
#
# IN: ascension_data/models/<file>_meshy.glb (fit_meshy_buildings.py /
# fit_meshy_hut.py: the finished building in the game's model frame) and
# gamedata/smoke/smoke.json (the blue model's fire points, SHAPES attach slots
# 6..11, orientation 0: docs/formats/building-destruction-visuals.md §3).
#
# OUT: ascension_data/models/<file>_meshy_stages.glb - eight nodes,
#   c0 c1 c2 c3   construction stages (the engine's stage 0..3 of a site)
#   d0 d1 d2 d3   damage stages (the stage a hit building is drawn at: 3 is
#                 the lightest damage, 0 the heaviest; 4 is the finished model)
# each with up to two materials and NO images (the runtime takes the finished
# mesh's own albedo, tribe recolour and normal map: AscensionModels.
# meshy_stage_mesh):
#   <file>_tribe  the building's own faces, same UVs as the finished glb
#   <file>_wood   scaffold poles and ledgers, log piles, rubble and fallen
#                 beams: UVs on texels of the building's own atlas (a brown
#                 patch for wood, a removed face's texel for rubble), drawn
#                 without the normal map
# COLOR_0.r is the shade the shader multiplies the albedo by (pow 2.2): 1 on
# untouched faces, darker for char.
#
# THE ENGINE (docs/formats/models.md "FACS +59"): one set of per-face masks
# draws both a building under construction and a damaged one - the stage is
# all the drawer knows. Ours keeps the stage index and the direction (0 = least
# standing) but draws two different things for it, because a Meshy model has no
# per-face masks and a scaffold reads wrong on a burnt-out hut:
#   CONSTRUCTION: the model cut flat at a rising height (10/32/55/78% of its
#     height), inside a pole-and-ledger scaffold standing a quarter of the
#     height above the work, with a log pile beside it on the first two stages.
#     (The original's own site is a cage of thin timber sticks along the
#     model's edges: footage, models.md. Poles are the same idea in our frame.)
#   DAMAGE: a jagged noisy cut (100/84/62/34% of the height), roof holes punched
#     where the roof faces up, char (COLOR_0) around every break and round the
#     fire points, rubble and fallen beams on the ground round the base.
# The cut walls are open shells; render/model_ascension.gdshader's ASC_DAMAGED
# draws their back faces dark, so a cut never shows a see-through wall.
#
# Everything is seeded by the file name: a re-run writes the same glb.
import bpy, bmesh, os, sys, json, math, random
import numpy as np
from mathutils import Vector, Matrix, noise
from mathutils.kdtree import KDTree
from mathutils.bvhtree import BVHTree

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
MODELS = os.path.join(ROOT, "ascension_data", "models")
SMOKE = os.path.join(ROOT, "gamedata", "smoke", "smoke.json")

# file -> the blue model whose frame (and fire points) it was fitted to
FILES = {
    "guardtower": "obj117", "guardtower_v3": "obj117", "guardtower_v1": "obj117",
    "boathut": "obj121", "balloonhut": "obj125", "spyhut": "obj129",
    "temple": "obj133", "firewarriorhut": "obj137", "warriorhut": "obj141",
    "hut": "obj145",
}
# THE PER-TRIBE SETS (fit_meshy_tribes.py): one glb, <set>_meshy.glb, holding a
# node per tribe ("objNNN", that tribe's own original) - each tribe's stages
# go to <set>_t<k>_meshy_stages.glb, built from that node alone, with that
# model's own fire points. A tribe with no node yet (the small hut's red,
# yellow and green) is skipped.
TRIBE_SETS = {"guardtower_tribes_v2": (117, 1), "spyhut_tribes": (129, 1),
              "boathut_tribes": (121, 1), "warriorhut_tribes": (141, 1), "temple_tribes": (133, 1),
              "firewarriorhut_tribes": (137, 1), "balloonhut_tribes": (125, 1),
              # the Design-1 dwellings, one set per size (fit_meshy_tribes.py): blue's only
              "dwelling1_small_tribes": (145, 3), "dwelling1_medium_tribes": (146, 3),
              "dwelling1_large_tribes": (147, 3),
              "dwelling2_small_tribes": (157, 3), "dwelling2_medium_tribes": (158, 3),
              "dwelling2_large_tribes": (159, 3),
              "dwelling3_small_tribes": (169, 3), "dwelling3_medium_tribes": (170, 3),
              "dwelling3_large_tribes": (171, 3)}
for _set, (_first, _stride) in TRIBE_SETS.items():
    for _k in range(4):
        _m = "obj%03d" % (_first + _stride * _k)
        FILES["%s_t%d" % (_set, _k)] = (_set, _m)

CONS_CUT = [0.10, 0.32, 0.55, 0.78]          # of the height, c0..c3
DMG_CUT = [0.34, 0.62, 0.84, 1.00]           # d0..d3 (d3 is only holed)
DMG_JAG = [0.16, 0.14, 0.11, 0.0]            # noise amplitude of the cut, of H
DMG_HOLES = [2, 3, 3, 2]                     # roof holes
DMG_PIECES = [68, 48, 30, 14]                # splintered planks and beams on the ground (~10 tris each)
DMG_CHAR = [0.88, 0.84, 0.78, 0.72]          # darkest char (1 - COLOR.r); ~2x the first version's
CHAR_BREAK_GAIN = 1.4                        # ramp steepness round a break (first version: 1.0)
CHAR_REACH = 1.25                             # ...and its reach, times the first version's
DMG_STREAKS = [14, 12, 10, 7]                # soot streaks up the walls, besides one set per fire point
DMG_SLUMP = [(0, 0.0), (3, 20.0), (2, 11.0), (0, 0.0)]   # d0..d3: (wall sections, max tilt in degrees)
POLE_R = 0.034
LEDGER_R = 0.024
# THE BOAT HUT'S SLIPWAY (add_boathut_slip.py): loose parts of the finished mesh
# whose UVs all lie in the atlas strip (v < SLIP_STRIP; row 0 = planks, row 1 =
# timber). Built late, broken when damaged: the share of each kind kept.
SLIP_FILES = ("boathut",)
SLIP_STRIP = 0.125
CONS_SLIP = [(0.0, 0.0), (0.0, 0.0), (1.0, 0.0), (1.0, 0.55)]   # c0..c3: (timber, planks)
DMG_SLIP = [(0.35, 0.15), (0.60, 0.40), (0.85, 0.70), (1.0, 0.90)]  # d0..d3


def srgb_pixels(img):
    w, h = img.size
    px = np.empty(w * h * 4, dtype=np.float32)
    img.pixels.foreach_get(px)
    return px.reshape(h, w, 4), w, h


def texel(px, w, h, uv):
    x = min(w - 1, max(0, int(uv[0] * w)))
    y = min(h - 1, max(0, int(uv[1] * h)))
    return px[y, x, :3]


def pick_wood_uv(bm, uvl, px, w, h, rng):
    """A UV on a plain brown texel patch of the model's own atlas: red > green >
    blue, not too dark or bright, low local variance, not tribe-blue."""
    best = None
    for f in bm.faces:
        if f.calc_area() < 1e-4:
            continue
        uv = sum((l[uvl].uv for l in f.loops), Vector((0, 0))) / len(f.loops)
        c = texel(px, w, h, uv)
        r, g, b = float(c[0]), float(c[1]), float(c[2])
        luma = 0.299 * r + 0.587 * g + 0.114 * b
        if not (r > g > b and r - b > 0.12 and 0.22 < luma < 0.50):
            continue
        x = min(w - 4, max(3, int(uv[0] * w)))
        y = min(h - 4, max(3, int(uv[1] * h)))
        var = float(px[y - 3:y + 4, x - 3:x + 4, :3].std())
        score = var + abs(luma - 0.34) * 0.3
        if best is None or score < best[0]:
            best = (score, Vector(uv), (r, g, b))
    if best is None:
        return Vector((0.5, 0.5)), (0, 0, 0)
    return best[1], best[2]


def convex_hull_2d(pts):
    pts = sorted(set((round(p[0], 4), round(p[1], 4)) for p in pts))
    if len(pts) < 3:
        return pts
    def cross(o, a, b):
        return (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0])
    lo, hi = [], []
    for p in pts:
        while len(lo) >= 2 and cross(lo[-2], lo[-1], p) <= 0:
            lo.pop()
        lo.append(p)
    for p in reversed(pts):
        while len(hi) >= 2 and cross(hi[-2], hi[-1], p) <= 0:
            hi.pop()
        hi.append(p)
    return lo[:-1] + hi[:-1]


def pole_ring(verts, H, bbox):
    """Pole feet round the building's upper body (the band 0.45..0.75 H, so a
    picket yard or a pen does not drag the scaffold out to the fence), pushed
    out a little and kept inside the model's own box."""
    band = [(v.x, v.y) for v in verts if 0.45 * H <= v.z <= 0.75 * H]
    if len(band) < 12:
        band = [(v.x, v.y) for v in verts]
    hull = convex_hull_2d(band)
    cx = sum(p[0] for p in hull) / len(hull)
    cy = sum(p[1] for p in hull) / len(hull)
    per = sum(math.dist(hull[i], hull[(i + 1) % len(hull)]) for i in range(len(hull)))
    n = max(4, min(8, int(round(per / 0.6))))
    # walk the perimeter at n equal steps
    out = []
    seg = [(hull[i], hull[(i + 1) % len(hull)]) for i in range(len(hull))]
    lens = [math.dist(a, b) for a, b in seg]
    for k in range(n):
        d = per * (k + 0.5) / n
        i = 0
        while i < len(lens) - 1 and d > lens[i]:
            d -= lens[i]
            i += 1
        a, b = seg[i]
        t = d / lens[i] if lens[i] > 0 else 0.0
        x = a[0] + (b[0] - a[0]) * t
        y = a[1] + (b[1] - a[1]) * t
        dx, dy = x - cx, y - cy
        dl = math.hypot(dx, dy) or 1.0
        x += dx / dl * 0.06
        y += dy / dl * 0.06
        x = min(bbox[1] - POLE_R, max(bbox[0] + POLE_R, x))
        y = min(bbox[3] - POLE_R, max(bbox[2] + POLE_R, y))
        out.append(Vector((x, y)))
    return out, Vector((cx, cy))


class Builder:
    """Accumulates extra geometry (the wood material) into a bmesh."""
    def __init__(self, bm, uvl, coll, mat_index):
        self.bm, self.uvl, self.coll, self.mi = bm, uvl, coll, mat_index

    def _face(self, vs, uv, shade):
        f = self.bm.faces.new(vs)
        f.material_index = self.mi
        f.smooth = True
        for l in f.loops:
            l[self.uvl].uv = uv
            l[self.coll] = (shade, shade, shade, 1.0)
        return f

    def tube(self, a, b, r, uv, shade, sides=6, caps=False):
        a, b = Vector(a), Vector(b)
        ax = (b - a)
        if ax.length < 1e-5:
            return 0
        ax.normalize()
        up = Vector((0, 0, 1)) if abs(ax.z) < 0.9 else Vector((1, 0, 0))
        u = ax.cross(up).normalized()
        v = ax.cross(u).normalized()
        ra, rb = [], []
        for k in range(sides):
            t = 2 * math.pi * k / sides
            o = (u * math.cos(t) + v * math.sin(t)) * r
            ra.append(self.bm.verts.new(a + o))
            rb.append(self.bm.verts.new(b + o))
        n = 0
        for k in range(sides):
            k2 = (k + 1) % sides
            self._face([ra[k], ra[k2], rb[k2], rb[k]], uv, shade)
            n += 2
        if caps:
            self._face(list(reversed(ra)), uv, shade * 0.85)
            self._face(rb, uv, shade * 0.85)
            n += 2 * (sides - 2)
        return n

    def chunk(self, centre, size, rot, uv, shade, rng):
        """An irregular block of rubble: a cube with jittered corners."""
        m = Matrix.Rotation(rot[0], 3, "X") @ Matrix.Rotation(rot[1], 3, "Y") \
            @ Matrix.Rotation(rot[2], 3, "Z")
        vs = []
        for x in (-1, 1):
            for y in (-1, 1):
                for z in (-1, 1):
                    p = Vector((x * size[0], y * size[1], z * size[2]))
                    p += Vector((rng.uniform(-0.3, 0.3) * size[0], rng.uniform(-0.3, 0.3) * size[1],
                                 rng.uniform(-0.3, 0.3) * size[2]))
                    vs.append(self.bm.verts.new(Vector(centre) + m @ p))
        quads = [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)]
        for q in quads:
            self._face([vs[i] for i in q], uv, shade)
        return 12


def smooth01(x):
    x = min(1.0, max(0.0, x))
    return x * x * (3.0 - 2.0 * x)


def rubble_piece(bm, uvl, coll, mi, foot, d, L, w, t, roll, uv, shade, rng, floor=0.0):
    """One splintered plank or post: a box along the unit direction d from the
    foot, 5 faces (the underside is never seen), its far end broken - cut on a
    slant, jittered and charred darker. Raised so its lowest point rests on
    `floor`. Returns the triangle count."""
    d = Vector(d).normalized()
    ey = Vector((0, 0, 1)).cross(d)
    if ey.length < 1e-4:
        ey = Vector((1, 0, 0))
    ey.normalize()
    ez = d.cross(ey).normalized()
    c, sn = math.cos(roll), math.sin(roll)
    ey, ez = ey * c + ez * sn, ez * c - ey * sn
    loc = []
    for xi in (0, 1):
        for yi in (-1, 1):
            for zi in (-1, 1):
                x = xi * L
                yy, zz = yi * w * 0.5, zi * t * 0.5
                dark = 1.0
                if xi:
                    # the broken end: top corner pulled back (a slant), the rest jittered
                    x -= L * rng.uniform(0.0, 0.32) * (1.0 if zi > 0 else 0.25)
                    yy += rng.uniform(-0.25, 0.25) * w
                    zz += rng.uniform(-0.2, 0.2) * t
                    dark = 0.5
                loc.append((Vector((x, yy, zz)), dark))
    pts = [Vector(foot) + d * v.x + ey * v.y + ez * v.z for v, _ in loc]
    lift = floor - min(p.z for p in pts)
    verts = []
    for (v, dark), p in zip(loc, pts):
        verts.append((bm.verts.new(p + Vector((0, 0, lift))), shade * dark))
    # index = xi*4 + (yi+1)//2*2 + (zi+1)//2
    quads = [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (1, 5, 7, 3)]   # outward winding
    n = 0
    for q in quads:
        f = bm.faces.new([verts[i][0] for i in q])
        f.material_index = mi
        f.smooth = False
        for li, l in enumerate(f.loops):
            sh = verts[q[li]][1]
            l[uvl].uv = uv
            l[coll] = (sh, sh, sh, 1.0)
        n += 2
    return n


def slip_parts(me):
    """[(face indices, is_plank)] for every loose part of `me` whose faces all
    have UVs inside the atlas strip (the slipway's planks, rails, posts, beams,
    jambs and lintel segments). Empty for a mesh with none."""
    bm = bmesh.new()
    bm.from_mesh(me)
    uvl = bm.loops.layers.uv.active
    bm.faces.ensure_lookup_table()
    seen, parts = set(), []
    for f0 in bm.faces:
        if f0.index in seen:
            continue
        comp, stack = [], [f0]
        seen.add(f0.index)
        while stack:
            f = stack.pop()
            comp.append(f)
            for v in f.verts:
                for g in v.link_faces:
                    if g.index not in seen:
                        seen.add(g.index)
                        stack.append(g)
        vmax = max(l[uvl].uv.y for f in comp for l in f.loops)
        if vmax < SLIP_STRIP:
            vmean = sum(l[uvl].uv.y for f in comp for l in f.loops) / sum(len(f.loops) for f in comp)
            parts.append(([f.index for f in comp], vmean < SLIP_STRIP / 2.0))
    bm.free()
    return parts


def drop_slip(bm, parts, keep_timber, keep_planks, rng):
    """Delete a share of the slipway parts from bm (same face order as the mesh
    slip_parts read). Returns (centroid, uv) of every face removed."""
    bm.faces.ensure_lookup_table()
    uvl = bm.loops.layers.uv.active
    gone, info = [], []
    for idx, plank in parts:
        if rng.random() < (keep_planks if plank else keep_timber):
            continue
        for i in idx:
            f = bm.faces[i]
            gone.append(f)
            uv = sum((l[uvl].uv for l in f.loops), Vector((0, 0))) / len(f.loops)
            info.append((f.calc_center_median(), uv))
    bmesh.ops.delete(bm, geom=gone, context="FACES")
    return info


def fresh_copy(src_me, name):
    me = src_me.copy()
    me.name = name
    ob = bpy.data.objects.new(name, me)
    bpy.context.scene.collection.objects.link(ob)
    return ob


def cut_above(bm, h_of):
    """Delete every face whose centroid lies above h_of(centroid). Returns the
    centroids (and a UV) of the deleted faces."""
    uvl = bm.loops.layers.uv.active
    gone, info = [], []
    for f in bm.faces:
        c = f.calc_center_median()
        if c.z > h_of(c):
            gone.append(f)
            uv = sum((l[uvl].uv for l in f.loops), Vector((0, 0))) / len(f.loops)
            info.append((c.copy(), uv))
    bmesh.ops.delete(bm, geom=gone, context="FACES")
    return info


def drop_open_undersides(bm):
    """A Meshy model is a closed shell: every roof and eave has an underside.
    Where a cut or a hole takes away what stood above it, that underside faces
    the sky with its BACK - a dark lid over the site. Delete every face that
    looks down and has nothing left above it (an upward ray hits nothing); an
    eave still under its roof keeps its underside."""
    tree = BVHTree.FromBMesh(bm)
    gone = []
    for f in bm.faces:
        if f.normal.z > -0.3:
            continue
        c = f.calc_center_median()
        hit = tree.ray_cast(c + Vector((0, 0, 1e-3)), Vector((0, 0, 1)))
        if hit[0] is None:
            gone.append(f)
    bmesh.ops.delete(bm, geom=gone, context="FACES")
    return len(gone)


def build_file(name, blue, smoke):
    rng = random.Random("stages:" + name)
    bpy.ops.wm.read_factory_settings(use_empty=True)
    node = None
    if isinstance(blue, tuple):          # a per-tribe set: (set, that tribe's node)
        src = os.path.join(MODELS, blue[0] + "_meshy.glb")
        node = blue[1]
        blue = node
    else:
        src = os.path.join(MODELS, name + "_meshy.glb")
    if not os.path.exists(src):
        print("STAGES_SKIP %s: no %s" % (name, src))
        return None
    bpy.ops.import_scene.gltf(filepath=src)
    if node is not None:
        pick = [o for o in bpy.data.objects if o.type == "MESH" and o.name.split(".")[0] == node]
        if not pick:
            print("STAGES_SKIP %s: no node %s in %s" % (name, node, src))
            return None
        for o in [o for o in bpy.data.objects if o.type == "MESH" and o not in pick]:
            bpy.data.objects.remove(o, do_unlink=True)
    ob = next(o for o in bpy.data.objects if o.type == "MESH")
    me = ob.data
    me.transform(ob.matrix_world)
    ob.matrix_world = Matrix.Identity(4)
    mat_tribe = me.materials[0]
    img = next(n.image for n in mat_tribe.node_tree.nodes if n.type == "TEX_IMAGE")
    px, iw, ih = srgb_pixels(img)
    tribe_name = mat_tribe.name
    wood_name = tribe_name[:-len("_tribe")] + "_wood" if tribe_name.endswith("_tribe") else tribe_name + "_wood"
    # export-side materials: named only, no image (the runtime supplies them)
    mat_tribe.name = tribe_name + "__src"
    m_tribe = bpy.data.materials.new(tribe_name)
    m_wood = bpy.data.materials.new(wood_name)
    # The tribe faces shade from the object-space normal map (by UV), so the
    # imported custom normals are not needed - and bmesh cannot give the new
    # wood faces any. One CORNER colour layer, all 1, for the char.
    for an in ("custom_normal", "Color", "Col"):
        if an in me.attributes:
            me.attributes.remove(me.attributes[an])
    # Weld the vertices the source glb split at its seams: the exporter splits
    # them again only where UV or colour differ, so the file shrinks by ~1/3.
    wb = bmesh.new()
    wb.from_mesh(me)
    bmesh.ops.remove_doubles(wb, verts=wb.verts[:], dist=1e-6)
    wb.to_mesh(me)
    wb.free()
    # The BASE: Meshy closes every model with downward faces at the ground, never
    # seen on the finished building (it stands on them). Once a stage opens
    # the top they would be seen from above, as a black lid over the site -
    # so they go, and the ground shows through an unfinished or gutted floor.
    bb = bmesh.new()
    bb.from_mesh(me)
    hz = max(v.co.z for v in bb.verts)
    base = [f for f in bb.faces if f.normal.z < -0.6 and f.calc_center_median().z < 0.08 * hz]
    bmesh.ops.delete(bb, geom=base, context="FACES")
    bb.to_mesh(me)
    bb.free()
    ca = me.color_attributes.new("Color", "FLOAT_COLOR", "CORNER")
    ca.data.foreach_set("color", np.ones(len(me.loops) * 4, dtype=np.float32))
    for m in (m_tribe, m_wood):
        m.use_nodes = True
    vs = [v.co.copy() for v in me.vertices]
    H = max(v.z for v in vs)
    bbox = (min(v.x for v in vs), max(v.x for v in vs), min(v.y for v in vs), max(v.y for v in vs))
    span = max(bbox[1] - bbox[0], bbox[3] - bbox[2])
    feet, centre = pole_ring(vs, H, bbox)
    # the blue model's fire points, game frame (x mirrored like the loaded
    # mesh: BuildingFire / BuildingSmoke.attach_local) -> Blender (x, -z)
    fires = []
    po = smoke.get("models", {}).get(blue, {}).get("fire_cells", [])
    if po and po[0]:
        for p in po[0]:
            if p is not None:
                fires.append(Vector((-float(p[0]), -float(p[1]))))
    probe = bmesh.new()
    probe.from_mesh(me)
    wood_uv, wood_rgb = pick_wood_uv(probe, probe.loops.layers.uv.active, px, iw, ih, rng)
    probe.free()
    report = {"file": name, "height": round(H, 3), "poles": len(feet),
              "wood_uv": [round(wood_uv.x, 4), round(wood_uv.y, 4)],
              "wood_rgb": [round(c, 3) for c in wood_rgb], "fires": len(fires), "stages": {}}
    me.materials.clear()
    me.materials.append(m_tribe)
    me.materials.append(m_wood)
    slip = slip_parts(me) if name in SLIP_FILES else []
    report["slip_parts"] = len(slip)
    outs = []

    def prep(stage_name):
        o = fresh_copy(me, stage_name)
        bm = bmesh.new()
        bm.from_mesh(o.data)
        uvl = bm.loops.layers.uv.active
        coll = bm.loops.layers.float_color.get("Color")
        return o, bm, uvl, coll

    def finish(o, bm, coll_name="Color"):
        bm.to_mesh(o.data)
        bm.free()
        o.data.update()
        outs.append(o)
        tris = sum(len(p.vertices) - 2 for p in o.data.polygons)
        report["stages"][o.name] = tris

    def jitter_uv_r(uv, r, rr):
        return Vector((uv.x + rr.uniform(-r, r), uv.y + rr.uniform(-r, r)))

    def jitter_uv(uv, r=0.002):
        return Vector((uv.x + rng.uniform(-r, r), uv.y + rng.uniform(-r, r)))

    # ---- construction
    for k, frac in enumerate(CONS_CUT):
        o, bm, uvl, coll = prep("c%d" % k)
        h = frac * H
        if slip:
            drop_slip(bm, slip, CONS_SLIP[k][0], CONS_SLIP[k][1], random.Random("slip-c%d" % k))
        bmesh.ops.bisect_plane(bm, geom=bm.verts[:] + bm.edges[:] + bm.faces[:],
                               plane_co=(0, 0, h), plane_no=(0, 0, 1), clear_outer=True)
        drop_open_undersides(bm)
        b = Builder(bm, uvl, coll, 1)
        top = min(H * 0.97, max(h + 0.25 * H, 0.45 * H))
        for i, f in enumerate(feet):
            lean = 1.0 + rng.uniform(-0.02, 0.02)
            b.tube((f.x, f.y, -0.03), (f.x * lean, f.y * lean, top + rng.uniform(-0.03, 0.03)),
                   POLE_R, jitter_uv(wood_uv), rng.uniform(0.85, 1.0))
        # ledgers: between neighbouring poles, every ~0.22 H, plus one at the
        # working height
        levels = [z for z in np.arange(0.18 * H, top - 0.04, 0.22 * H)]
        if h > 0.12 * H and all(abs(h - z) > 0.07 * H for z in levels):
            levels.append(h)
        for z in levels:
            for i in range(len(feet)):
                a, c = feet[i], feet[(i + 1) % len(feet)]
                zz = z + rng.uniform(-0.02, 0.02)
                ext = (c - a).normalized() * 0.05
                b.tube((a.x - ext.x, a.y - ext.y, zz), (c.x + ext.x, c.y + ext.y, zz + rng.uniform(-0.03, 0.03)),
                       LEDGER_R, jitter_uv(wood_uv), rng.uniform(0.75, 0.95))
        # braces on alternate bays
        for i in range(0, len(feet), 2):
            a, c = feet[i], feet[(i + 1) % len(feet)]
            b.tube((a.x, a.y, 0.05 * H), (c.x, c.y, min(top, 0.5 * H)), LEDGER_R * 0.9,
                   jitter_uv(wood_uv), 0.8)
        if k <= 1:
            # a pile of logs beside the site, in the box's widest gap
            px0 = bbox[1] - 0.12 if bbox[1] - centre.x > centre.x - bbox[0] else bbox[0] + 0.12
            for j in range(5 - 2 * k):
                y0 = centre.y - 0.15 + 0.08 * (j % 3)
                z0 = 0.03 + 0.055 * (j // 3)
                b.tube((px0 - 0.02, y0 - 0.22, z0), (px0 + 0.02, y0 + 0.22, z0), 0.03,
                       jitter_uv(wood_uv), rng.uniform(0.8, 1.0), sides=5)
        finish(o, bm)

    # ---- damage
    # wall points (x, y, z) of the finished building's lower walls: where soot
    # starts and rubble leans (steep faces between 4% and 50% of the height)
    wall_pts = []
    slip_box = None
    if slip:
        sv = [me.vertices[vi].co for idx, _ in slip for fi in idx for vi in me.polygons[fi].vertices]
        slip_box = (min(v.x for v in sv) - 0.1, max(v.x for v in sv) + 0.1,
                    min(v.y for v in sv) - 0.1, max(v.y for v in sv) + 0.1)
    wbm = bmesh.new()
    wbm.from_mesh(me)
    for f in wbm.faces:
        c = f.calc_center_median()
        if abs(f.normal.z) < 0.5 and 0.04 * H < c.z < 0.5 * H and f.calc_area() > 1e-4:
            wall_pts.append((c.x, c.y, c.z))
    wbm.free()
    if not wall_pts:
        wall_pts = [(centre.x + 0.3, centre.y, 0.1)]
    for k in range(4):
        o, bm, uvl, coll = prep("d%d" % k)
        seed = Vector((rng.uniform(0, 50), rng.uniform(0, 50), 0))
        cut = DMG_CUT[k] * H
        jag = DMG_JAG[k] * H

        def h_of(c, cut=cut, jag=jag, seed=seed):
            if DMG_CUT[k] >= 1.0:
                return 1e9
            n = noise.noise(Vector((c.x * 2.3, c.y * 2.3, 0.0)) + seed)
            n2 = noise.noise(Vector((c.x * 6.0, c.y * 6.0, 3.0)) + seed)
            return cut + jag * (n * 1.6 + n2 * 0.6)
        slip_gone = drop_slip(bm, slip, DMG_SLIP[k][0], DMG_SLIP[k][1], random.Random("slip-d%d" % k)) if slip else []
        gone = cut_above(bm, h_of)
        gone += slip_gone                 # the broken slipway chars and sheds rubble like any break
        # roof holes: on faces that face up in the upper part of what stands
        ups = [f for f in bm.faces if f.normal.z > 0.35 and f.calc_center_median().z > 0.45 * min(cut, H)]
        holes = []
        for j in range(DMG_HOLES[k] if ups else 0):
            f = rng.choice(ups)
            holes.append((f.calc_center_median().copy(), span * rng.uniform(0.10, 0.16) * (1.0 + 0.3 * (3 - k) / 3)))

        def in_hole(c):
            for hc, r in holes:
                d = (c - hc).length
                if d < r * (1.0 + 0.35 * noise.noise(c * 9.0 + seed)):
                    return True
            return False
        hole_faces = [f for f in bm.faces if in_hole(f.calc_center_median())]
        for f in hole_faces:
            uv = sum((l[uvl].uv for l in f.loops), Vector((0, 0))) / len(f.loops)
            gone.append((f.calc_center_median().copy(), uv))
        bmesh.ops.delete(bm, geom=hole_faces, context="FACES")
        # WALL SLUMP: sections of the standing wall tilt about their base edge
        # (a hinge tangent to the wall, a little above the ground), outward or
        # inward, and sag; the top of a section is broken a step lower.
        srng = random.Random("slump:%s:%d" % (name, k))
        n_sl, max_deg = DMG_SLUMP[k]
        slumps = []
        if n_sl:
            a0 = srng.uniform(0, 2 * math.pi)
            for i in range(n_sl):
                slumps.append((a0 + 2 * math.pi * i / n_sl + srng.uniform(-0.4, 0.4),
                               srng.uniform(0.40, 0.55) * (1.15 if k == 1 else 1.0),
                               math.radians(srng.uniform(0.55, 1.0) * max_deg) * (1.0 if srng.random() < 0.7 else -0.7),
                               srng.uniform(0.10, 0.18) * H, srng.uniform(0.06, 0.12)))
        slump_info = []
        for phi, hw, theta, zh, sag in slumps:
            rd = Vector((math.cos(phi), math.sin(phi), 0.0))
            rs = [(Vector((v.co.x - centre.x, v.co.y - centre.y, 0)).length) for v in bm.verts
                  if 0.05 * H < v.co.z < 0.4 * H
                  and abs((math.atan2(v.co.y - centre.y, v.co.x - centre.x) - phi + math.pi) % (2 * math.pi) - math.pi) < hw]
            if len(rs) < 6:
                continue
            rs.sort()
            rh = rs[int(len(rs) * 0.92)]
            # the tilt is clamped so nothing leaves the finished model's box by more than ~0.25
            theta = math.copysign(min(abs(theta), math.asin(min(1.0, 0.25 / max(0.2, (min(cut, H) - zh))))), theta)
            moved = 0
            for v in bm.verts:
                p = v.co
                if p.z <= zh:
                    continue
                dx, dy = p.x - centre.x, p.y - centre.y
                r = math.hypot(dx, dy)
                da = abs((math.atan2(dy, dx) - phi + math.pi) % (2 * math.pi) - math.pi)
                w = smooth01(1.0 - da / hw) * smooth01((r - 0.3 * rh) / (0.35 * rh)) * smooth01((p.z - zh) / (0.12 * H))
                if w <= 0.0:
                    continue
                th = theta * w
                qr = dx * rd.x + dy * rd.y - rh
                qz = p.z - zh
                nr = qr * math.cos(th) + qz * math.sin(th)
                nz = -qr * math.sin(th) + qz * math.cos(th)
                nz -= sag * w * qz                       # sag
                top = smooth01((qz - 0.45 * (cut - zh)) / max(1e-3, 0.5 * (cut - zh)))
                nz -= w * top * 0.10 * H * (noise.noise(Vector((p.x * 5.0, p.y * 5.0, 7.0)) + seed) + 0.7)   # broken top
                p.x += (nr - qr) * rd.x
                p.y += (nr - qr) * rd.y
                p.z = zh + max(-zh * 0.9, nz)
                moved += 1
            slump_info.append((round(math.degrees(theta), 1), moved))
        if slump_info:
            report.setdefault("slump", {})["d%d" % k] = slump_info
        drop_open_undersides(bm)
        # CHAR, ~2x the first version: near every break (steeper and farther),
        # round the fire points, and SOOT STREAKS up the walls - bands of
        # darkening that start at the base under a fire point (and at random
        # wall spots) and fade upward, ragged with noise.
        kd = KDTree(max(1, len(gone)))
        for i, (c, _) in enumerate(gone):
            kd.insert(c, i)
        kd.balance()
        reach = (0.12 + 0.05 * (3 - k)) * CHAR_REACH
        srcs = []                              # (x, y, z0, half width, height, seed)
        crng = random.Random("soot:%s:%d" % (name, k))
        for fp in fires:
            near = sorted(wall_pts, key=lambda q: (q[0] - fp.x) ** 2 + (q[1] - fp.y) ** 2)[:3]
            for q in near:
                srcs.append((q[0], q[1], q[2] * 0.5, crng.uniform(0.045, 0.09), crng.uniform(0.45, 0.85) * H, crng.uniform(0, 99)))
        for i in range(DMG_STREAKS[k]):
            q = wall_pts[crng.randrange(len(wall_pts))]
            srcs.append((q[0], q[1], q[2] * 0.5, crng.uniform(0.04, 0.10), crng.uniform(0.3, 0.8) * H * (1.0 + 0.25 * (3 - k)), crng.uniform(0, 99)))
        vch = {}
        bm.verts.index_update()
        for v in bm.verts:
            p = v.co
            ch = 0.0
            if gone:
                _, _, d = kd.find(p)
                ch = max(ch, min(1.0, (1.0 - d / reach) * CHAR_BREAK_GAIN))
            for fp in fires:
                dh = math.hypot(p.x - fp.x, p.y - fp.y)
                if dh < 0.6:
                    ch = max(ch, min(1.0, (1.0 - dh / 0.6) * (0.35 + 0.15 * (3 - k)) * 1.7
                                     * (0.4 + 0.6 * min(1.0, p.z / max(H * 0.6, 1e-3)))))
            ch *= 0.75 + 0.25 * (noise.noise(p * 7.0 + seed) * 0.5 + 0.5) * 2.0
            for sx, sy, sz, sw, sh, ss in srcs:
                dxy = math.hypot(p.x - sx, p.y - sy)
                if dxy > sw * 1.6 or p.z < sz - 0.03:
                    continue
                wn = sw * (0.55 + 0.9 * (noise.noise(Vector((p.z * 3.5, ss, 1.0))) * 0.5 + 0.5))
                across = max(0.0, 1.0 - dxy / wn)
                along = max(0.0, 1.0 - (p.z - sz) / sh)
                fing = 0.6 + 0.8 * (noise.noise(Vector((p.x * 16.0 + ss, p.y * 16.0, p.z * 2.0))) * 0.5 + 0.5)
                ch = max(ch, min(1.0, across ** 0.7 * along ** 0.8 * fing * 1.15) * 0.85)
            vch[v.index] = max(0.0, min(1.0, ch)) * DMG_CHAR[k]
        for f in bm.faces:
            for l in f.loops:
                s = 1.0 - vch[l.vert.index]
                l[coll] = (s, s, s, 1.0)
        # RUBBLE IN 3D: splintered planks, posts and beams, charred. Where they
        # fall: against the foot of the walls (some leaning on them, inside and
        # out), under what was knocked down, and loose inside the footprint.
        prng = random.Random("rubble:%s:%d" % (name, k))
        uv_wood = lambda: jitter_uv_r(wood_uv, 0.003, prng)
        made, tri_budget = 0, 0
        gone_xy = [(c.x, c.y) for c, _ in gone] or [(centre.x, centre.y)]

        def spot():
            r = prng.random()
            if r < 0.45:
                q = wall_pts[prng.randrange(len(wall_pts))]
                u = Vector((q[0] - centre.x, q[1] - centre.y, 0.0))
                u = u.normalized() if u.length > 1e-4 else Vector((1, 0, 0))
                off = prng.uniform(-0.22, 0.22)
                x, y = q[0] + u.x * off, q[1] + u.y * off
            elif r < 0.8:
                g = gone_xy[prng.randrange(len(gone_xy))]
                x, y = g[0] + prng.uniform(-0.12, 0.12), g[1] + prng.uniform(-0.12, 0.12)
            else:
                ang = prng.uniform(0, 2 * math.pi)
                rad = prng.uniform(0.1, 0.5) * span * 0.5
                x, y = centre.x + math.cos(ang) * rad, centre.y + math.sin(ang) * rad
            x, y = (min(bbox[1] - 0.1, max(bbox[0] + 0.1, x)), min(bbox[3] - 0.1, max(bbox[2] + 0.1, y)))
            if slip_box and slip_box[0] <= x <= slip_box[1] and slip_box[2] <= y <= slip_box[3]:
                return spot()                      # the slipway's own region stays clear of rubble
            return (x, y)

        def dims():
            if prng.random() < 0.28:                 # a post / beam stub
                return prng.uniform(0.18, 0.40), prng.uniform(0.06, 0.09), prng.uniform(0.06, 0.09)
            return prng.uniform(0.24, 0.55), prng.uniform(0.06, 0.10), prng.uniform(0.03, 0.055)

        def lying(x, y, floor=0.0, yaw=None, slope=None):
            L, w, t = dims()
            yaw = prng.uniform(0, 2 * math.pi) if yaw is None else yaw
            sl = prng.uniform(-0.08, 0.12) if slope is None else slope
            d = Vector((math.cos(yaw), math.sin(yaw), sl))
            nonlocal_tris = rubble_piece(bm, uvl, coll, 1, Vector((x, y, 0)) - d.normalized() * L * 0.5, d, L, w, t,
                                         prng.uniform(-0.5, 0.5), uv_wood(), prng.choice((1.0, 1.0, 0.62)) * prng.uniform(0.85, 1.0), prng, floor)
            return nonlocal_tris, t, yaw, (L, w)
        while made < DMG_PIECES[k]:
            kind = prng.random()
            x, y = spot()
            if kind < 0.22:                          # leaning on the wall
                u = Vector((x - centre.x, y - centre.y, 0.0))
                u = u.normalized() if u.length > 1e-4 else Vector((1, 0, 0))
                inward = prng.random() < 0.5
                L, w, t = dims()
                L *= prng.uniform(1.1, 1.5)
                lean = prng.uniform(0.35, 0.8)       # radians off the vertical... of the wall
                toward = -u if not inward else u     # the head points at the wall
                d = Vector((toward.x * math.sin(lean), toward.y * math.sin(lean), math.cos(lean)))
                foot = Vector((x, y, 0.0)) + (u * 0.1 if not inward else -u * 0.1)
                tris_n = rubble_piece(bm, uvl, coll, 1, foot, d, L, w, t, prng.uniform(-0.4, 0.4), uv_wood(),
                                      prng.choice((1.0, 1.0, 0.62)) * prng.uniform(0.85, 1.0), prng, 0.0)
                made += 1
                tri_budget += tris_n
            elif kind < 0.62:                        # lying
                n_, t, yaw, _lw = lying(x, y)
                made += 1
                tri_budget += n_
            elif kind < 0.82:                        # crossed pair
                n1, t1, yaw1, _lw = lying(x, y)
                n2, _, _, _ = lying(x + prng.uniform(-0.03, 0.03), y + prng.uniform(-0.03, 0.03), floor=t1 * 0.9,
                                    yaw=yaw1 + prng.choice((-1, 1)) * prng.uniform(0.5, 1.2))
                made += 2
                tri_budget += n1 + n2
            else:                                    # a small stack
                z = 0.0
                yaw = prng.uniform(0, 2 * math.pi)
                for j in range(3):
                    n_, t, _, _lw = lying(x + prng.uniform(-0.02, 0.02), y + prng.uniform(-0.02, 0.02),
                                          floor=z, yaw=yaw + prng.uniform(-0.35, 0.35), slope=0.0)
                    z += t * 0.95
                    made += 1
                    tri_budget += n_
        report.setdefault("rubble_tris", {})["d%d" % k] = tri_budget
        finish(o, bm)

    # ---- export: the eight stage objects, materials by name, no images
    bpy.data.objects.remove(ob)
    for o in outs:
        o.data.materials[0] = m_tribe
        o.data.materials[1] = m_wood
    bpy.ops.object.select_all(action="DESELECT")
    for o in outs:
        o.select_set(True)
    bpy.context.view_layer.objects.active = outs[0]
    out = os.path.join(MODELS, name + "_meshy_stages.glb")
    bpy.ops.export_scene.gltf(filepath=out, use_selection=True, export_format="GLB",
                              export_yup=True, export_apply=False, export_texcoords=True,
                              export_normals=True, export_tangents=False,
                              export_materials="EXPORT", export_image_format="NONE",
                              export_vertex_color="NAME", export_vertex_color_name="Color",
                              export_all_vertex_colors=False)
    report["glb_bytes"] = os.path.getsize(out)
    report["finished_tris"] = sum(len(p.vertices) - 2 for p in me.polygons)
    print("STAGES " + json.dumps(report))
    return report


smoke = json.load(open(SMOKE))
only = [t.strip() for t in os.environ.get("STAGES_ONLY", "").split(",") if t.strip()]
for name, blue in FILES.items():
    if only and name not in only:
        continue
    build_file(name, blue, smoke)
