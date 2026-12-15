# Open the Meshy guard towers' lookouts (OURS; docs/ascension/README.md
# "Meshy per-tribe models", "The lookouts, opened").
#
# The per-tribe Meshy towers (ascension_data/models/guardtower_tribes_meshy.glb,
# nodes obj117..obj120) came out of Meshy's remesh as closed shells: the blue and
# red pods are SOLID (a ray from the tower axis at any lookout height meets only
# exit faces) and their round windows are shallow painted recesses; the yellow
# pod is hollow but five of its eight windows are partly closed by blobs of
# surface. The tower man stands inside that pod, so he could not be seen.
#
# This script, per tribe:
#   * hollows the pod with a cylinder (blue, red), whose faces become the room's
#     inner wall, floor and ceiling;
#   * cuts every window through with an elliptical cylinder along its radial
#     direction, so it is an open hole from outside into the room;
#   * cuts a pit in the room's floor for the tower man (see TOWERS below), so
#     the window sill is at her waist;
#   * yellow only: repaints its already hollow room with the room texel;
#   * keeps the roof, the posts and every other face as they were.
# The new faces use the tower's own material, their UVs on one plaster texel
# of the tower's back wall, and a dark vertex AO (`Col`) so the room reads as
# shaded. Window and cavity positions were MEASURED, not placed by eye: rays
# from outside toward the axis over 180 azimuths x 81 heights (1.60..2.40,
# step 0.01) give the outer radius r(az, h); a window is a connected region
# that is open or at least 0.035 below that height's 85th-percentile radius.
# The table below is that scan's output, the ellipses shrunk to ~0.8 of the
# measured extent (which includes the frames round each opening).
#
# RETIRED 2026-11-28: the v1 and trimmed towers this tool made (and its input,
# guardtower_tribes_v1_meshy.glb) were deleted from the tree; kept as a record
# of the method. The shipped towers are the remade v2 set (make_towers_v2.py).
#
# Run (Blender 5.0.1, ~20 s; it rewrites the glb and the .blend):
#   /Applications/Blender.app/Contents/MacOS/Blender --background \
#       --python tools/blender/edit_meshy_towers.py
# Run it on the fitted glb (fit_meshy_tribes.py's output) or on its own output: pass
# one (cavity and windows) is skipped where the windows are already open, so
# the committed glb is edited in place without re-cutting every hole (which
# fragments the mesh: +1,700 triangles); the pit is skipped once it is cut.
# Then rerun tools/blender/measure_anchors.py and make_meshy_building_stages.py.
#
# SECOND PASS, "the trimmed lookout" (Settings.tower_lookout "trimmed"; the
# guard towers' occupant used to show only chest-up on blue and not at all on
# red, yellow and green, whose windows top out at 2.11..2.13, level with her
# eyes, because the thatch eave's underside caps them there):
#   * red, yellow and green: every window is cut again TALLER (TRIM below: sill
#     0.02 lower, head at 2.38 / 2.38 / 2.42, 20% wider) with the same elliptical
#     prism, so each window becomes an arch whose crown runs up into the thatch
#     eave and trims a clean notch out of its lip (the cone's top surface falls
#     away outward, so from r ~0.65 the notch is open to the sky and inside it a
#     visor of roof remains); the cut faces inside the thatch take a thatch
#     texel, not the dark room one;
#   * all four: the room is LIT: every face the cutters made (the room texel)
#     takes a warm cream plaster texel and a bright AO (LIT below), so the
#     tower man stands against a warm back wall instead of a near-black one.
#     (Models are unlit here - sprites ignore scene lights - so the "light" is
#     in the room's own surfaces: albedo x the vertex AO the shader multiplies.)
# THIRD PASS, "the tidy" (same output): the trim cutter is a lofted arch (rings
# at r TRIM_R0 .. 1.25) whose head follows the roof's top surface (never more
# than |TRIM_VISOR| above it), so the cut cannot open the roof to the sky; the
# cavity wall is split at BAND_Z and every cut face inside the thatch, plus that
# band, is remapped to the roof's own UV and normals (thatch_remap). Yellow's cut
# stops at TRIM_INNER over the tower man; green's lit reskin stops at r 0.56.
# Input is the FROZEN first-pass glb guardtower_tribes_v1_meshy.glb (the v1
# lookout, Settings.tower_lookout "v1", kept for A/B); output is the trimmed
# guardtower_tribes_meshy.glb and ascension/blend/guardtower_tribes_meshy.blend.
# Env V1_ONLY=1 instead runs the first pass alone on the fitted glb and writes
# the v1 glb/blend (what produced the frozen files).
#
# Frames: Blender z up = game y; Blender +y = game -z (the door side), so
# azimuth 90 degrees is the door.
import bpy, bmesh, math, os, sys
from mathutils import Vector, Matrix
from mathutils.bvhtree import BVHTree

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
V1_ONLY = bool(os.environ.get("V1_ONLY"))
MODELS = os.path.join(ROOT, "ascension_data/models")
GLB_V1 = os.path.join(MODELS, "guardtower_tribes_v1_meshy.glb")
BLEND_V1 = os.path.join(ROOT, "ascension/blend/guardtower_tribes_v1_meshy.blend")
GLB = GLB_V1 if V1_ONLY else os.path.join(MODELS, "guardtower_tribes_meshy.glb")
BLEND = BLEND_V1 if V1_ONLY else os.path.join(ROOT, "ascension/blend/guardtower_tribes_meshy.blend")
SRC = os.path.join(MODELS, "guardtower_tribes_meshy.glb") if V1_ONLY else GLB_V1

# per node: cavity (radius, floor, top) or None; windows (az deg, h, half-az deg, half-h);
# pit (centre x, centre y [Blender frame], radius); reskin (rmax, z0, z1)
#
# THE TOWER MAN'S PIT (second pass). She is drawn ~0.5 cells tall (the same
# 0.55 RIDER_H measure_anchors.py uses for riders) and stood on the room's
# floor at 1.76..1.84. The windows run 1.93..2.13 (the thatch eave's
# underside caps them there), i.e. 0.09..0.29 above her feet: face on she
# showed only her legs, from a steeper camera nothing. The room's slab cannot
# be cut lower all over (its underside is 1.66..1.77 at r 0.45), but it is a
# BOWL, deeper at the centre (1.26..1.52 at r 0.2), so a small round pit is cut
# there, as deep as that bowl allows (measured by rays: the highest underside
# under the pit's disc plus PIT_SKIN). Her feet sit in it and the window sill
# is at her waist: she is seen over the rail, waist or chest to head.
# The pit's floor is what measure_anchors.py reports as the `occupant`.
TOWERS = {
    "obj117": {"cavity": (0.48, 1.84, 2.30), "pit": (0.0, 0.0, 0.22),
               "windows": [(a, 2.03, 12.0, 0.10) for a in (29.0, 90.0, 151.0, 210.0, 270.0, 330.0)]},
    "obj118": {"cavity": (0.50, 1.84, 2.30), "pit": (0.0, 0.0, 0.22),
               "windows": [(a, 2.015, 9.0, 0.09) for a in range(0, 360, 45)]},
    # yellow is a hollow shell already (floor ~1.78, ceiling 2.20); its door
    # side has a mullion where the others have a window, so she stands 0.2 to
    # one side of it, in line with the window at 66.7 degrees, where a
    # face-on camera sees her. Its inner wall was the tower's own bright brown
    # weave, a solid brown back behind every window: it is repainted with the
    # room texel (`reskin`), as the others' cut faces are.
    "obj119": {"cavity": None, "reskin": (0.62, 1.70, 2.25),
               "pit": (0.2, 0.0, 0.18), "pit_win": 66.7,
               "windows": [(15.8, 2.03, 10.0, 0.09), (66.7, 1.98, 13.0, 0.14),
                           (113.5, 1.98, 13.0, 0.14), (164.3, 2.03, 10.0, 0.09),
                           (200.9, 2.00, 8.0, 0.08), (241.9, 1.98, 15.0, 0.14),
                           (297.6, 1.98, 15.0, 0.14), (339.0, 2.00, 7.0, 0.08)]},
    "obj120": {"cavity": None, "lit_reskin": (0.56, 1.70, 2.36), "pit": (0.0, 0.0, 0.22),
               "windows": [(a, 2.115, 10.0, 0.09) for a in range(0, 360, 45)]},
}
PIT_SKIN = 0.05
MAN_H = 0.55             # the tower man's drawn height in cells (measure_anchors.RIDER_H)
WAIST_AT = 0.5           # the window sill at this fraction of it
WIN_RC = 0.60            # radius at which a window's half-az is turned into a width
WIN_R0, WIN_R1 = 0.30, 1.25
# THE TRIMMED LOOKOUT (second pass): per tower the new window head (None = blue,
# left as it was), measured: the thatch's top surface falls with r, 2.43 at r 0.6
# and 2.29 at 0.8 (blue/red), so a head under ~2.40 leaves a visor of roof
# above it at the pod wall; green's roof sits 0.15 higher.
TRIM = {"obj117": None, "obj118": 2.36, "obj119": 2.34, "obj120": 2.38}
TRIM_SILL_DROP = 0.02    # the new sill, below the old one
TRIM_WIDEN = 1.2         # the new half-width over the old
TRIM_SIDES = 16          # the new prisms sides: an arch outline; each side costs triangles
# Third pass ("tidy"): the cut follows the roof. The head at each ring is
# min(TRIM[tower], the roof's top surface there - TRIM_VISOR), so the cut never
# breaks through the top (the first trim did, past r ~0.65: daylight through
# the notch, and through a pair of opposite notches), and a skin of thatch
# stays over every window. The rings are where the head is re-sampled.
TRIM_R0 = {"obj118": float(os.environ.get('R0_RED', '0.34')), "obj119": float(os.environ.get("R0_Y", "0.30")), "obj120": 0.52}
TRIM_OUT = (0.70, 0.86, 1.25)
# Over the tower man (r < 0.52) the cut stops this high: yellow's room is a
# hollow shell, so a window cut taller there opens a sight line straight
# through the room and out of the opposite window.
TRIM_INNER = {"obj119": float(os.environ.get("IN_Y", "2.29"))}
BAND_Z = float(os.environ.get('BAND_Z', '2.14'))
TRIM_VISOR = {"obj118": -0.04, "obj119": float(os.environ.get('VIS_Y', '-0.10')), "obj120": -0.04}
# the lit room: the texel is the atlas's warm plaster nearest LIT_HSV. (These
# glbs carry no vertex colours - the shader's COLOR.r is 1 - so the AO below is
# written only if a colour attribute exists; the room's brightness is its texel.)
LIT_HSV = (0.075, 0.62, 0.52)
LIT_AO = {"wall": 0.95, "ceiling": 0.80, "floor": 0.72, "reveal": 0.85}
AO_CAVITY = 0.45
AO_REVEAL = 0.62
ROOM_V = 0.16            # HSV value of the room's texel


def _albedo(obj):
    import numpy as np
    mat = obj.data.materials[0]
    img = next(n.image for n in mat.node_tree.nodes if n.type == "TEX_IMAGE" and n.image
               and n.image.colorspace_settings.name.lower().startswith("srgb"))
    w, h = img.size
    px = np.empty(w * h * 4, dtype=np.float32)
    img.pixels.foreach_get(px)
    return px.reshape(h, w, 4), w, h


def interior_uv(obj, bvh, windows):
    """A dark, unsaturated texel to paint the new faces with: the first hit of
    a ray from outside into each window's centre (the painted dark recess, or
    through an open window the room's own far wall), the one nearest ROOM_V.
    Never a tribe-paint texel (blue hues, saturated reds), so ASC_TRIBE_PANEL
    leaves the room alone."""
    import colorsys
    px, w, h = _albedo(obj)
    me = obj.data
    uvl = me.uv_layers.active.data
    best = None
    rays = []
    for az, hh, _ha, _hh in windows:
        a = math.radians(az)
        d = Vector((math.cos(a), math.sin(a), 0.0))
        for dz in (0.0, -0.04, 0.04):
            rays.append((d * 2.0 + Vector((0, 0, hh + dz)), -d))
    # an open room (green): its inner wall, seen from the axis between windows
    for k in range(32):
        a = (k + 0.5) * math.tau / 32
        rays.append((Vector((0, 0, windows[0][1])), Vector((math.cos(a), math.sin(a), 0.0))))
    for o, d in rays:
        if True:
            loc, n, fi, dist = bvh.ray_cast(o, d)
            if loc is None:
                continue
            poly = me.polygons[fi]
            li = min(poly.loop_indices, key=lambda li: (me.vertices[me.loops[li].vertex_index].co - loc).length)
            uv = Vector(uvl[li].uv)
            x = min(w - 1, max(0, int(uv.x * w)))
            y = min(h - 1, max(0, int(uv.y * h)))
            r, g, b = (float(c) for c in px[y, x, :3])
            hu, s, v = colorsys.rgb_to_hsv(r, g, b)
            # skip anything that could be tribe paint: blue-ish hues (the mask
            # recolours those) and saturated reds
            if 0.45 < hu < 0.85 or (s > 0.6 and (hu < 0.04 or hu > 0.94)):
                continue
            # a dark wood, but not black: the room's wall should still read
            if best is None or abs(v - ROOM_V) < abs(best[0] - ROOM_V):
                best = (v, uv, (r, g, b))
    print("TOWER_EDIT %s interior texel uv=%s rgb=%s" % (obj.name, tuple(round(c, 4) for c in best[1]),
                                                         tuple(round(c, 3) for c in best[2])))
    return best[1]


def make_cutter(name, me_src, verts_faces, uv, ao):
    verts, faces = verts_faces
    me = bpy.data.meshes.new(name)
    me.from_pydata(verts, [], faces)
    me.update()
    for m in me_src.materials:
        me.materials.append(m)
    uvl = me.uv_layers.new(name=me_src.uv_layers.active.name)
    for i in range(len(uvl.data)):
        uvl.data[i].uv = uv
    for ca in me_src.color_attributes:
        c = me.color_attributes.new(ca.name, ca.data_type, ca.domain)
        for e in c.data:
            e.color = (ao, ao, ao, 1.0)
    for p in me.polygons:
        p.use_smooth = False
    ob = bpy.data.objects.new(name, me)
    bpy.context.scene.collection.objects.link(ob)
    return ob


def cylinder(r, z0, z1, n=24):
    verts = []
    for z in (z0, z1):
        for k in range(n):
            a = k * math.tau / n
            verts.append((r * math.cos(a), r * math.sin(a), z))
    faces = [[k, (k + 1) % n, n + (k + 1) % n, n + k] for k in range(n)]
    faces.append(list(reversed(range(n))))
    faces.append([n + k for k in range(n)])
    return verts, faces


def window_prism(az, h, haz, hh, n=20):
    a = math.radians(az)
    d = Vector((math.cos(a), math.sin(a), 0.0))
    t = Vector((-math.sin(a), math.cos(a), 0.0))
    w = WIN_RC * math.tan(math.radians(haz))
    verts = []
    for r in (WIN_R0, WIN_R1):
        for k in range(n):
            u = k * math.tau / n
            p = d * r + t * (w * math.cos(u)) + Vector((0, 0, h + hh * math.sin(u)))
            verts.append(tuple(p))
    # wound outward: (t, z) is right-handed about d, so k -> k+1 runs
    # counter-clockwise seen from outside
    faces = [[k, (k + 1) % n, n + (k + 1) % n, n + k] for k in range(n)]
    faces.append(list(reversed(range(n))))
    faces.append([n + k for k in range(n)])
    return verts, faces


def tapered_prism(az, sill, heads, rings, haz, n=24):
    """The trim cutter: the window's elliptical section lofted through rings at
    TRIM_RINGS radii, each ring's HEAD (the ellipse's top) its own height, so
    the cut's ceiling can follow the roof's falling top surface and leave a
    visor of thatch above it. The sill is flat; the half-width is the same at
    every ring (a radial prism, as window_prism)."""
    a = math.radians(az)
    d = Vector((math.cos(a), math.sin(a), 0.0))
    t = Vector((-math.sin(a), math.cos(a), 0.0))
    w = WIN_RC * math.tan(math.radians(haz))
    verts = []
    for r, top in zip(rings, heads):
        hh = (top - sill) / 2
        for k in range(n):
            u = k * math.tau / n
            p = d * r + t * (w * math.cos(u)) + Vector((0, 0, sill + hh + hh * math.sin(u)))
            verts.append(tuple(p))
    m = len(rings)
    faces = []
    for i in range(m - 1):
        for k in range(n):
            faces.append([i * n + k, i * n + (k + 1) % n, (i + 1) * n + (k + 1) % n, (i + 1) * n + k])
    faces.append(list(reversed(range(n))))
    faces.append([(m - 1) * n + k for k in range(n)])
    return verts, faces


def roof_top(bvh, az, w, r, rim=0.045):
    """The roof's top surface z over a window's span at radius r: the lowest
    of rays dropped from above at 9 points across the width w and r +- rim.
    None where there is no roof (past its edge)."""
    a = math.radians(az)
    d = Vector((math.cos(a), math.sin(a), 0.0))
    t = Vector((-math.sin(a), math.cos(a), 0.0))
    best = None
    for rr in (r - rim, r, r + rim):
        for k in range(9):
            o = d * rr + t * (w * (k - 4) / 4.0) + Vector((0, 0, 3.6))
            loc, n, fi, dist = bvh.ray_cast(o, Vector((0, 0, -1)))
            if loc is None or not (2.0 < loc.z < 3.2) or n.z < 0.2:
                continue
            best = loc.z if best is None else min(best, loc.z)
    return best


def cut(obj, cutters):
    """Subtract every cutter. The exact solver is run ONCE with all of them as a
    collection (it merges what one run produces into big flat faces: one
    boolean per cutter left ~1,100 more triangles per tower, over the 7,200
    budget). A boolean can only REMOVE material, so a result wider than its
    input means the solver added a prism instead of subtracting it (seen once,
    a window prism sticking out of the red pod); then the cuts are redone one
    cutter at a time, nudging any cutter that is added again."""
    def extent(o):
        return max(max(abs(v.co.x), abs(v.co.y)) for v in o.data.vertices)

    def boolean(cut_with, **kw):
        mod = obj.modifiers.new("cut", "BOOLEAN")
        mod.operation = "DIFFERENCE"
        mod.solver = "EXACT"
        mod.material_mode = "TRANSFER"
        for k, v in kw.items():
            setattr(mod, k, v)
        bpy.context.view_layer.objects.active = obj
        bpy.ops.object.modifier_apply(modifier=mod.name)

    ext0 = extent(obj)
    first = obj.data.copy()
    coll = bpy.data.collections.new("cut_" + obj.name)
    bpy.context.scene.collection.children.link(coll)
    for c in cutters:
        bpy.context.scene.collection.objects.unlink(c)
        coll.objects.link(c)
    boolean(None, operand_type="COLLECTION", collection=coll)
    if extent(obj) <= ext0 + 1e-3:
        bpy.data.meshes.remove(first)
    else:
        print("TOWER_EDIT %s: the solver added a prism; redoing the cuts one at a time" % obj.name)
        old = obj.data
        obj.data = first
        bpy.data.meshes.remove(old)
        for c in cutters:
            for attempt in range(6):
                backup = obj.data.copy()
                boolean(None, operand_type="OBJECT", object=c)
                if extent(obj) <= ext0 + 1e-3:
                    bpy.data.meshes.remove(backup)
                    break
                print("TOWER_EDIT %s: %s was added, not subtracted; nudging (try %d)" % (
                    obj.name, c.name, attempt + 1))
                old = obj.data
                obj.data = backup
                bpy.data.meshes.remove(old)
                c.location = Vector((0.0013 * (attempt + 1), -0.0009 * (attempt + 1),
                                     0.0007 * (attempt + 1)))
            else:
                raise SystemExit("TOWER_EDIT %s: cutter %s keeps being added" % (obj.name, c.name))
    for c in list(coll.objects):
        bpy.data.objects.remove(c, do_unlink=True)
    bpy.data.collections.remove(coll)


def reskin(obj, uv, rmax, z0, z1):
    """Paint an existing, already hollow room dark: every face inside the
    cylinder (r < rmax, z0..z1) that looks into the room (its normal toward
    the axis, or a floor/ceiling) takes the room texel and AO_CAVITY. The
    yellow pod is a hollow shell whose inner wall was the tower's own bright
    brown weave, which read as a solid brown back behind every window."""
    me = obj.data
    uvl = me.uv_layers.active.data
    ca = me.color_attributes.get("Col") or (me.color_attributes[0] if len(me.color_attributes) else None)
    n_faces = 0
    for p in me.polygons:
        c = p.center
        r = math.hypot(c.x, c.y)
        if not (r < rmax and z0 < c.z < z1):
            continue
        inward = -(p.normal.x * c.x + p.normal.y * c.y) / max(r, 1e-6)
        if not (inward > 0.3 or abs(p.normal.z) > 0.6):
            continue
        n_faces += 1
        for li in p.loop_indices:
            uvl[li].uv = uv
            if ca is not None and ca.domain == "CORNER":
                ca.data[li].color = (AO_CAVITY, AO_CAVITY, AO_CAVITY, 1.0)
    print("TOWER_EDIT %s reskinned %d room faces (colour domain %s)" % (
        obj.name, n_faces, ca.domain if ca is not None else None))


def windows_open(bvh, windows):
    """True if the windows are already open holes: a ray from inside the room
    (0.30 out from the axis) straight out through a window's centre meets
    nothing, for at least three quarters of them (a few centres can graze a
    sliver left by the first cut)."""
    n_open = 0
    for az, h, _ha, _hh in windows:
        a = math.radians(az)
        d = Vector((math.cos(a), math.sin(a), 0.0))
        loc, n, fi, dist = bvh.ray_cast(d * 0.30 + Vector((0, 0, h)), d, 1.2)
        n_open += loc is None
    return n_open >= 0.75 * len(windows)


def down_z(bvh, x, y, top):
    loc, n, fi, dist = bvh.ray_cast(Vector((x, y, top)), Vector((0, 0, -1)))
    return None if loc is None else loc.z


def lit_uv(obj):
    """The warm plaster texel the lit room is painted with: over the whole
    albedo (every 3rd texel), the one nearest LIT_HSV with a smooth 5x5
    neighbourhood (so a mip level far away still reads it). Cream/ochre hues
    only: never a tribe-paint hue (the mask recolours blues, saturated reds)."""
    import colorsys
    px, w, h = _albedo(obj)
    best = None
    for y in range(3, h - 3, 3):
        row = px[y]
        for x in range(3, w - 3, 3):
            r, g, b = (float(c) for c in row[x, :3])
            hu, sat, v = colorsys.rgb_to_hsv(r, g, b)
            if not (0.04 < hu < 0.13 and 0.35 < sat < 0.85 and 0.35 < v < 0.75):
                continue
            sd = float(px[y - 2:y + 3, x - 2:x + 3, :3].std())
            sc = abs(hu - LIT_HSV[0]) * 4 + abs(sat - LIT_HSV[1]) + abs(v - LIT_HSV[2]) + 3 * sd
            if best is None or sc < best[0]:
                best = (sc, Vector(((x + 0.5) / w, (y + 0.5) / h)), (r, g, b))
    print("TOWER_EDIT %s lit texel uv=%s rgb=%s" % (obj.name, tuple(round(c, 4) for c in best[1]),
                                                    tuple(round(c, 3) for c in best[2])))
    return best[1]


def thatch_uv(obj, bvh):
    """A thatch texel: rays down onto the roof's top surface just inside its
    rim (r 0.55..0.95, z 2.0..2.8, facing up); of those the one nearest the
    mean colour."""
    import numpy as np
    px, w, h = _albedo(obj)
    me = obj.data
    uvl = me.uv_layers.active.data
    cands = []
    for k in range(48):
        a = k * math.tau / 48
        for r in (0.55, 0.65, 0.75, 0.85, 0.95):
            loc, n, fi, dist = bvh.ray_cast(Vector((r * math.cos(a), r * math.sin(a), 3.5)), Vector((0, 0, -1)))
            if loc is None or not (2.0 < loc.z < 2.8) or n.z < 0.3:
                continue
            poly = me.polygons[fi]
            li = min(poly.loop_indices, key=lambda li: (me.vertices[me.loops[li].vertex_index].co - loc).length)
            uv = Vector(uvl[li].uv)
            x = min(w - 1, max(0, int(uv.x * w)))
            y = min(h - 1, max(0, int(uv.y * h)))
            cands.append((uv, px[y, x, :3].copy()))
    # the darker end of the roof's own range (a constant-normal texel on a flat
    # notch face is lit as one value, so a bright one glares): 25th percentile
    # of luma, then the candidate nearest that texel
    lum = sorted(float(c[1] @ np.array([0.299, 0.587, 0.114])) for c in cands)
    q = lum[len(lum) // 4]
    uv, col = min(cands, key=lambda c: abs(float(c[1] @ np.array([0.299, 0.587, 0.114])) - q))
    print("TOWER_EDIT %s thatch texel uv=%s rgb=%s (of %d)" % (obj.name, tuple(round(c, 4) for c in uv),
                                                              tuple(round(float(c), 3) for c in col), len(cands)))
    return uv


def roof_source(obj, room_uv):
    """What a cut face inside the thatch is textured FROM: a frozen copy of the
    roof as it is before the trim cut (every face above z 2.12 and out past r
    0.40), with its per-corner UVs and normals, and a BVH over it."""
    me = obj.data
    uvl = me.uv_layers.active.data
    cn = [Vector(c.vector) for c in me.corner_normals]
    polys = []
    keep = []
    for p in me.polygons:
        c = p.center
        if c.z > 2.12 and math.hypot(c.x, c.y) > 0.40 and p.normal.z > 0.2 and not all(
                (Vector(uvl[li].uv) - room_uv).length < 1e-4 for li in p.loop_indices):
            keep.append(([me.vertices[me.loops[li].vertex_index].co.copy() for li in p.loop_indices],
                         [Vector(uvl[li].uv) for li in p.loop_indices],
                         [cn[li] for li in p.loop_indices]))
    verts = []
    faces = []
    for vs, _uv, _n in keep:
        faces.append(list(range(len(verts), len(verts) + len(vs))))
        verts.extend(vs)
    return BVHTree.FromPolygons(verts, faces), keep


def split_band(obj, room_uv, z):
    """Cut every room-textured face that straddles z in two along z. The
    cavity's wall is one big face per side, from the floor to the ceiling, so
    its band above the windows (which should read as the roof's thatch, not
    plaster) could not be told apart from the wall below it."""
    import bmesh
    me = obj.data
    uvl = me.uv_layers.active.data
    bm = bmesh.new()
    bm.from_mesh(me)
    uvk = bm.loops.layers.uv.active
    faces = []
    edges = set()
    verts = set()
    for f in bm.faces:
        if not all((Vector(l[uvk].uv) - room_uv).length < 1e-4 for l in f.loops):
            continue
        zs = [v.co.z for v in f.verts]
        if min(zs) < z - 1e-4 and max(zs) > z + 1e-4:
            faces.append(f)
            edges.update(f.edges)
            verts.update(f.verts)
    nsplit = len(faces)
    if faces:
        bmesh.ops.bisect_plane(bm, geom=faces + list(edges) + list(verts), plane_co=(0, 0, z), plane_no=(0, 0, 1))
    bm.to_mesh(me)
    bm.free()
    me.update()
    print("TOWER_EDIT %s split %d faces at z %.2f" % (obj.name, nsplit, z))


def thatch_remap(obj, src, room_uv):
    """Give every cut face inside the thatch the roof's OWN texture and normal:
    each of its corners takes the UV and the normal of the nearest point on the
    pre-cut roof (barycentric over that face), so the cut faces continue the
    neighbouring thatch - same texel density, same strands, same lighting - and
    a notch reads as a trimmed edge of the roof rather than a flat patch."""
    from mathutils.interpolate import poly_3d_calc
    bvh, keep = src
    me = obj.data
    uvl = me.uv_layers.active.data
    cn = [Vector(c.vector) for c in me.corner_normals]
    n_faces = 0
    for p in me.polygons:
        if not all((Vector(uvl[li].uv) - room_uv).length < 1e-4 for li in p.loop_indices):
            continue
        c = p.center
        r = math.hypot(c.x, c.y)
        # the notches (z >= 2.17, out past r 0.5) and the ceiling and upper wall
        # band above the windows' old heads: thatch, as the roof they sit under
        if not ((c.z >= 2.17 and r >= 0.5) or (c.z >= BAND_Z and abs(p.normal.z) < 0.6) or
                (c.z >= 2.17 and p.normal.z < -0.5)):
            continue
        n_faces += 1
        p.use_smooth = True
        for li in p.loop_indices:
            co = me.vertices[me.loops[li].vertex_index].co
            loc, nrm, fi, dist = bvh.find_nearest(co)
            vs, uvs, ns = keep[fi]
            w = poly_3d_calc(vs, loc)
            uv = Vector((0.0, 0.0))
            nn = Vector((0.0, 0.0, 0.0))
            for wi, u_, n_ in zip(w, uvs, ns):
                uv += u_ * wi
                nn += n_ * wi
            uvl[li].uv = uv
            cn[li] = nn.normalized() if nn.length > 1e-6 else Vector(nrm)
    if n_faces:
        me.normals_split_custom_set([tuple(v) for v in cn])
    print("TOWER_EDIT %s thatch remap: %d cut faces take the roof's UV and normal" % (obj.name, n_faces))


def trimmed(bvh, windows, top):
    """True if the first window is already open up to its new head."""
    az, h, _ha, _hh = windows[0]
    a = math.radians(az)
    d = Vector((math.cos(a), math.sin(a), 0.0))
    loc, n, fi, dist = bvh.ray_cast(d * 0.30 + Vector((0, 0, top - 0.06)), d, 1.2)
    return loc is None


def relight(obj, room_uv, lit, thatch):
    """Re-skin every face the first pass's cutters made (they all carry the room
    texel `room_uv`): faces inside the thatch (z >= 2.17, r >= 0.55: the notches
    the taller windows trim) take the thatch texel; the rest take the lit texel
    with an AO by kind - wall, ceiling, floor (normal.z), window reveal (r > 0.5)."""
    me = obj.data
    uvl = me.uv_layers.active.data
    ca = me.color_attributes.get("Col") or (me.color_attributes[0] if len(me.color_attributes) else None)
    n = {"thatch": 0, "wall": 0, "ceiling": 0, "floor": 0, "reveal": 0}
    for p in me.polygons:
        if not all((Vector(uvl[li].uv) - room_uv).length < 1e-4 for li in p.loop_indices):
            continue
        c = p.center
        r = math.hypot(c.x, c.y)
        if p.normal.z < -0.6 and c.z < 1.95:
            continue         # the floor slab's underside: seen from outside, stays dark
        else:
            if abs(p.normal.z) > 0.6:
                kind = "ceiling" if p.normal.z < 0 else "floor"
            else:
                kind = "reveal" if r > 0.5 else "wall"
            uv, ao = lit, LIT_AO[kind]
        n[kind] += 1
        for li in p.loop_indices:
            uvl[li].uv = uv
            if ca is not None and ca.domain == "CORNER":
                ca.data[li].color = (ao, ao, ao, 1.0)
        if ca is not None and ca.domain == "POINT":
            for vi in p.vertices:
                ca.data[vi].color = (ao, ao, ao, 1.0)
    print("TOWER_EDIT %s relit faces %s" % (obj.name, n))
    return n


def main():
    bpy.ops.wm.read_factory_settings(use_empty=True)
    bpy.ops.import_scene.gltf(filepath=SRC)
    dg = bpy.context.evaluated_depsgraph_get()
    for name, cfg in TOWERS.items():
        obj = bpy.data.objects[name]
        n0 = len(obj.data.polygons)
        bvh = BVHTree.FromObject(obj, dg)
        uv = interior_uv(obj, bvh, cfg["windows"])
        cutters = []
        # Pass one (the cavity and the windows) is skipped on a glb that has
        # already had it, so the committed glb can be edited again without
        # re-cutting every hole (which fragments the mesh: +1,700 triangles).
        done1 = windows_open(bvh, cfg["windows"])
        print("TOWER_EDIT %s: cavity and windows %s" % (name, "already cut" if done1 else "to cut"))
        if cfg["cavity"] and not done1:
            r, z0, z1 = cfg["cavity"]
            cutters.append(make_cutter(name + "_cav", obj.data, cylinder(r, z0, z1), uv, AO_CAVITY))
        px_, py_, pr = cfg["pit"]
        # the room's floor before the pit: the cavity's own floor when it is
        # still to be cut, else what the mesh has under the pit's centre
        cur = down_z(bvh, px_, py_, 2.05)
        floor0 = cfg["cavity"][1] if (cfg["cavity"] and not done1) else cur
        bottoms = []
        for k in range(13):
            a = k * math.tau / 12
            rr = 0.0 if k == 12 else pr * 0.95
            o = Vector((px_ + rr * math.cos(a), py_ + rr * math.sin(a), floor0 - 0.03))
            loc, nrm, fi, dist = bvh.ray_cast(o, Vector((0, 0, -1)))
            if loc is not None:
                bottoms.append(loc.z)
        # the deepest the bowl allows (rays that miss, i.e. leave the model
        # through its open core, say nothing and are skipped) ...
        deepest = round(max(b for b in bottoms if b > 1.2) + PIT_SKIN, 2)
        # ... but no deeper than puts the window sill at her waist: a rail
        # at WAIST_AT of her height, so she is seen waist-up, not head only
        sill = min(h - hh for az, h, haz, hh in cfg["windows"]
                   if cfg.get("pit_win") is None or abs(az - cfg["pit_win"]) < 1.0)
        pit_floor = round(max(deepest, sill - WAIST_AT * MAN_H), 2)
        print("TOWER_EDIT %s pit centre (%.3f, %.3f) r %.2f: deepest %.2f, sill %.3f -> floor %.2f" % (
            name, px_, py_, pr, deepest, sill, pit_floor))
        now = down_z(bvh, px_, py_, 2.05)
        if now is not None and now <= pit_floor + 0.005:
            print("TOWER_EDIT %s: pit already cut (floor %.3f)" % (name, now))
        else:
            verts, faces = cylinder(pr, pit_floor, floor0 + 0.05, 16)
            verts = [(x + px_, y + py_, z) for x, y, z in verts]
            cutters.append(make_cutter(name + "_pit", obj.data, (verts, faces), uv, AO_CAVITY))
        if not done1:
            for i, (az, h, haz, hh) in enumerate(cfg["windows"]):
                cutters.append(make_cutter("%s_w%d" % (name, i), obj.data,
                                           window_prism(az, h, haz, hh), uv, AO_REVEAL))
        box0 = [tuple(obj.bound_box[i]) for i in range(8)]
        ext0 = max(max(abs(c[0]), abs(c[1])) for c in box0)
        if cutters:
            cut(obj, cutters)
        if cfg.get("reskin"):
            reskin(obj, uv, *cfg["reskin"])
        # a boolean difference can only remove material: if the exact solver
        # misjudges two touching cutters it ADDS a cutter's prism instead (seen
        # once, red window at 45 degrees, a dark spar sticking out of the pod)
        ext1 = max(max(abs(v.co.x), abs(v.co.y)) for v in obj.data.vertices)
        if ext1 > ext0 + 1e-3:
            raise SystemExit("TOWER_EDIT %s: a cutter was added, not subtracted (extent %.3f > %.3f)"
                             % (name, ext1, ext0))
        # only the tower's own material survives (the cutters shared it)
        print("TOWER_EDIT %s faces %d -> %d, triangles %d (budget 7200), mats %d" % (
            name, n0, len(obj.data.polygons),
            sum(len(p.vertices) - 2 for p in obj.data.polygons), len(obj.data.materials)))
        if not V1_ONLY:
            bvh = BVHTree.FromObject(obj, bpy.context.evaluated_depsgraph_get())
            top = TRIM[name]
            tcut = []
            src = roof_source(obj, uv)
            if top is not None and not trimmed(bvh, cfg["windows"], top):
                for i, (az, h, haz, hh) in enumerate(cfg["windows"]):
                    sill = h - hh - TRIM_SILL_DROP
                    haz2 = haz * TRIM_WIDEN
                    wspan = WIN_RC * math.tan(math.radians(haz2))
                    heads = []
                    rings = (TRIM_R0[name],) + ((0.52,) if name in TRIM_INNER else ()) + TRIM_OUT
                    for r in rings:
                        ceil = roof_top(bvh, az, wspan, r)
                        # past the roof's edge there is no top to keep under:
                        # carry the last head on
                        hd = top if ceil is None else min(top, ceil - TRIM_VISOR[name])
                        if ceil is None and heads:
                            hd = heads[-1]
                        if name in TRIM_INNER and r <= 0.52:
                            hd = min(hd, TRIM_INNER[name])
                        heads.append(max(hd, h + hh + 0.005))
                    if i == 0:
                        print("TOWER_EDIT %s trim heads by ring %s" % (name, [round(x, 3) for x in heads]))
                    tcut.append(make_cutter("%s_t%d" % (name, i), obj.data,
                                            tapered_prism(az, sill, heads, rings, haz2, n=TRIM_SIDES), uv, AO_REVEAL))
                print("TOWER_EDIT %s trim: %d windows, heads follow the roof (max %.2f, visor %.2f)" % (
                    name, len(tcut), top, TRIM_VISOR[name]))
                cut(obj, tcut)
            elif top is not None:
                print("TOWER_EDIT %s trim: already trimmed" % name)
            if cfg.get("lit_reskin"):
                # green's room is the open weave: its faces get the room texel
                # first (as yellow's did), so the relight below finds them
                reskin(obj, uv, *cfg["lit_reskin"])
            if top is not None:       # blue is left as it was
                split_band(obj, uv, BAND_Z)
                thatch_remap(obj, src, uv)
            relight(obj, uv, lit_uv(obj), None)
            print("TOWER_EDIT %s trimmed: triangles %d" % (name, sum(len(p.vertices) - 2 for p in obj.data.polygons)))
    os.makedirs(os.path.dirname(BLEND), exist_ok=True)
    bpy.ops.wm.save_as_mainfile(filepath=BLEND)
    bpy.ops.object.select_all(action="DESELECT")
    for name in TOWERS:
        bpy.data.objects[name].select_set(True)
    bpy.ops.export_scene.gltf(filepath=GLB, use_selection=True, export_format="GLB",
                              export_yup=True, export_apply=False, export_texcoords=True,
                              export_normals=True, export_tangents=False,
                              export_materials="EXPORT",
                              export_image_format="JPEG", export_jpeg_quality=88,
                              export_vertex_color="NAME", export_vertex_color_name="Col",
                              export_all_vertex_colors=False)
    print("TOWER_EDIT wrote", GLB, os.path.getsize(GLB))


main()
