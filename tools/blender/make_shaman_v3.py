# Prototype 3D SHAMAN, version 3 - rebuilt against Bullfrog's own 3D shaman art
# (2026-10-22: concept turnaround + box-art renders): a blocky SANDSTONE
# mask with turquoise inlays, a big WHITE feather fan with dark tips, a navy
# V-neck dress with a short ragged skirt, a long front sash, a rope belt with
# square buckles, gourds at the hip, banded arms, and a TALL staff topped by an
# open hand holding a glowing turquoise gem. Earlier notes (version 2):
# (enhanced-edition track, feedback, 2026-10-21:
# "improve the model to look more like the shaman").
#
# References, both from the original game:
#  * the intro FMV (Fmv/P3INTRO1.TGQ, ~0:42-1:00): long straight BLACK hair
#    with a blunt fringe, a sleeveless BLUE dress with lighter patterning, a
#    necklace of white TEETH with a round dark pendant, bands on the arms,
#    dark tanned skin, slender build;
#  * the in-game sprite (HSPR0-0, SHAMEN_STAND, all 8 directions): the dress's
#    long FRONT PANEL to the shins, GOLD bands at wrist and ankle, a short dark
#    STICK in one hand, bare legs and feet.
#
# Built entirely in code (reproducible):
#   /Applications/Blender.app/Contents/MacOS/Blender --background \
#       --python tools/blender/make_shaman_v3.py
# Writes enhanced/prototypes/shaman_v3.blend, .glb and preview PNGs.
#
# Body: a Skin-modifier figure (joint chain + radii) under subdivision, so the
# limbs are smooth and the topology is clean enough to skin. Clothes and
# accessories take their bone weights FROM THE BODY by data transfer, then
# everything is joined into one skinned mesh for glTF. 1 unit = 1 grid cell,
# feet at the origin, facing -Y. Clips at the game's 12 turns a second.
import bpy, bmesh, math, os
from mathutils import Vector, Matrix

OUT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                    "..", "..", "enhanced", "prototypes"))
os.makedirs(OUT, exist_ok=True)
H = 0.45                      # figure height in cells
S = H / 1.75                  # metres -> cells (a 1.75 m figure)
FPS = 12

bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
scene.render.fps = FPS
coll = scene.collection


def P(x, y, z):
    return Vector((x * S, y * S, z * S))


# ---------------------------------------------------------------- materials
def mat(name, rgb, rough=0.6, metal=0.0, emit=None):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (*rgb, 1)
    b.inputs["Roughness"].default_value = rough
    b.inputs["Metallic"].default_value = metal
    if emit:
        b.inputs["Emission Color"].default_value = (*emit, 1)
        b.inputs["Emission Strength"].default_value = 2.0
    return m


SKIN = mat("Skin", (0.42, 0.22, 0.13), 0.55)
HAIR = mat("Hair", (0.025, 0.02, 0.018), 0.3)
EYE = mat("Eyes", (0.01, 0.01, 0.01), 0.2)
GOLD = mat("Gold", (0.85, 0.6, 0.15), 0.3, 1.0)
TOOTH = mat("Teeth", (0.92, 0.88, 0.78), 0.4)
PENDANT = mat("Pendant", (0.12, 0.07, 0.05), 0.4)
STICK = mat("Stick", (0.08, 0.05, 0.03), 0.8)
# the dress: tribe blue with a lighter woven pattern (procedural - Blender only;
# glTF carries the base colour)
DRESS = mat("TribeDress", (0.07, 0.14, 0.62), 0.7)
nt = DRESS.node_tree
wave = nt.nodes.new("ShaderNodeTexWave")
wave.wave_type = "BANDS"
wave.bands_direction = "Z"
wave.inputs["Scale"].default_value = 18.0
wave.inputs["Distortion"].default_value = 4.0
ramp = nt.nodes.new("ShaderNodeValToRGB")
ramp.color_ramp.elements[0].color = (0.05, 0.11, 0.55, 1)
ramp.color_ramp.elements[1].color = (0.25, 0.45, 0.95, 1)
ramp.color_ramp.elements[0].position = 0.55
nt.links.new(wave.outputs["Fac"], ramp.inputs["Fac"])
nt.links.new(ramp.outputs["Color"], nt.nodes["Principled BSDF"].inputs["Base Color"])

# ---------------------------------------------------------------- body (Skin)
J = {  # joint: (position metres, skin radius (x, y))
    "pelvis":  ((0, 0.005, 0.95), (0.152, 0.1)),
    "waist":   ((0, 0, 1.09), (0.088, 0.066)),
    "chest":   ((0, 0.005, 1.25), (0.118, 0.082)),
    "chestT":  ((0, 0.012, 1.39), (0.105, 0.066)),
    "neck":    ((0, 0.012, 1.48), (0.034, 0.036)),
    "head":    ((0, 0.0, 1.60), (0.082, 0.098)),
    "headT":   ((0, 0.01, 1.71), (0.06, 0.07)),
}
for s, x in (("L", 1), ("R", -1)):
    J.update({
        f"shoulder.{s}": ((x * 0.168, 0.012, 1.385), (0.044, 0.044)),
        f"elbow.{s}":    ((x * 0.24, 0.02, 1.13), (0.04, 0.038)),
        f"wrist.{s}":    ((x * 0.27, 0.0, 0.89), (0.03, 0.025)),
        f"hand.{s}":     ((x * 0.28, -0.01, 0.815), (0.017, 0.032)),
        f"finger.{s}":   ((x * 0.278, -0.012, 0.745), (0.0085, 0.0085)),   # middle
        f"fingerA.{s}":  ((x * 0.276, -0.032, 0.752), (0.008, 0.008)),    # index
        f"fingerC.{s}":  ((x * 0.276, 0.007, 0.75), (0.008, 0.008)),      # ring
        f"fingerD.{s}":  ((x * 0.272, 0.022, 0.762), (0.007, 0.007)),     # little
        f"thumb.{s}":    ((x * 0.262, -0.048, 0.795), (0.009, 0.009)),
        f"calf.{s}":     ((x * 0.076, 0.016, 0.34), (0.05, 0.052)),
        f"hip.{s}":      ((x * 0.092, 0.005, 0.88), (0.088, 0.088)),
        f"knee.{s}":     ((x * 0.075, 0.005, 0.5), (0.046, 0.046)),
        f"ankle.{s}":    ((x * 0.085, 0.012, 0.085), (0.03, 0.03)),
        # a real foot: heel behind the ankle, a flat sole to the ball, then toes
        f"heel.{s}":     ((x * 0.085, 0.045, 0.028), (0.03, 0.026)),
        f"ball.{s}":     ((x * 0.09, -0.085, 0.02), (0.042, 0.018)),
        f"toe.{s}":      ((x * 0.092, -0.135, 0.016), (0.034, 0.012)),
    })
E = [("pelvis", "waist"), ("waist", "chest"), ("chest", "chestT"),
     ("chestT", "neck"), ("neck", "head"), ("head", "headT")]
for s in "LR":
    E += [("chestT", f"shoulder.{s}"), (f"shoulder.{s}", f"elbow.{s}"),
          (f"elbow.{s}", f"wrist.{s}"), (f"wrist.{s}", f"hand.{s}"),
          (f"hand.{s}", f"finger.{s}"), (f"hand.{s}", f"fingerA.{s}"),
          (f"hand.{s}", f"fingerC.{s}"), (f"hand.{s}", f"fingerD.{s}"),
          (f"wrist.{s}", f"thumb.{s}"), ("pelvis", f"hip.{s}"),
          (f"hip.{s}", f"knee.{s}"), (f"knee.{s}", f"calf.{s}"),
          (f"calf.{s}", f"ankle.{s}"),
          (f"ankle.{s}", f"heel.{s}"), (f"ankle.{s}", f"ball.{s}"),
          (f"ball.{s}", f"toe.{s}")]
names = list(J)
me = bpy.data.meshes.new("ShamanBody")
me.from_pydata([P(*J[n][0]) for n in names],
               [(names.index(a), names.index(b)) for a, b in E], [])
body = bpy.data.objects.new("Shaman", me)
coll.objects.link(body)
sk = body.modifiers.new("Skin", "SKIN")
sk.branch_smoothing = 0.6
sk.use_smooth_shade = True
for i, n in enumerate(names):
    r = J[n][1]
    me.skin_vertices[0].data[i].radius = (r[0] * S, r[1] * S)
me.skin_vertices[0].data[names.index("pelvis")].use_root = True
sub = body.modifiers.new("Subsurf", "SUBSURF")
sub.levels = 2
bpy.context.view_layer.objects.active = body
body.select_set(True)
bpy.ops.object.modifier_apply(modifier="Skin")
bpy.ops.object.modifier_apply(modifier="Subsurf")
for v in body.data.vertices:
    c = v.co / S
    for bx in (0.058, -0.058):
        d2 = ((c.x - bx) / 0.056) ** 2 + ((c.z - 1.262) / 0.06) ** 2
        if c.y < 0.0 and d2 < 4.0:
            v.co.y -= 0.052 * S * math.exp(-d2) * min(1.0, -c.y / 0.04)
            v.co.z -= 0.012 * S * math.exp(-d2)      # a little natural weight
    # a gentle curve at the small of the back and the seat
    if c.y > 0.0:
        v.co.y += 0.018 * S * math.exp(-((c.z - 0.9) / 0.07) ** 2) * min(1.0, c.y / 0.06)
# Plant the feet (feedback: "slight off like she's floating"): subdivision pulls
# the skin inside the joint radii, leaving the soles above the ground. Drop
# everything below the ankle by the gap, tapering to nothing at the ankle,
# then flatten the very bottom into a sole.
foot = [v for v in body.data.vertices if v.co.z < 0.09 * S]
gap = min(v.co.z for v in foot)
for v in foot:
    v.co.z -= gap * (1.0 - v.co.z / (0.09 * S))
    if v.co.z < 0.008 * S:
        v.co.z *= 0.25
body.data.materials.append(SKIN)
bpy.ops.object.shade_smooth()

parts = []   # (object, rigid bone or None for data-transfer weights)


def link(o, material, rigid=None, smooth=True):
    o.data.materials.clear()
    o.data.materials.append(material)
    if smooth:
        for p in o.data.polygons:
            p.use_smooth = True
    parts.append((o, rigid))
    return o


def new_obj(name, bm):
    m = bpy.data.meshes.new(name)
    bm.to_mesh(m)
    bm.free()
    o = bpy.data.objects.new(name, m)
    coll.objects.link(o)
    return o


def prim(op, name, **kw):
    getattr(bpy.ops.mesh, op)(**kw)
    o = bpy.context.object
    o.name = name
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
    return o


def band(name, a, b, t, r, material, minor=0.006):
    """A torus ring around the limb a->b at fraction t."""
    pa, pb = P(*J[a][0]), P(*J[b][0])
    c = pa.lerp(pb, t)
    d = (pb - pa).normalized()
    q = d.to_track_quat("Z", "Y")
    bpy.ops.mesh.primitive_torus_add(major_radius=r * S, minor_radius=minor * S * 1.6,
                                     major_segments=16, minor_segments=6,
                                     location=c, rotation=q.to_euler())
    o = bpy.context.object
    o.name = name
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
    return link(o, material)


# ---- the dress (concept art): navy, plunging V neck with thin straps
NAVY = mat("TribeDress", (0.025, 0.05, 0.2), 0.75)
TRIM = mat("DressTrim", (0.18, 0.4, 0.7), 0.6)
ROPE = mat("Rope", (0.33, 0.26, 0.16), 0.9)
GOURD = mat("Gourd", (0.75, 0.42, 0.12), 0.5)
bm = bmesh.new()
bm.from_mesh(body.data)
dead = [v for v in bm.verts
        if not (0.9 * S < v.co.z < 1.43 * S) or abs(v.co.x) > 0.16 * S]
bmesh.ops.delete(bm, geom=dead, context="VERTS")
for v in bm.verts:
    v.co += v.normal * 0.012 * S
V_BASE, V_SLOPE = 1.23, 0.30          # the V's point, and its half-width per unit height
def cut(co, no):
    g = bm.verts[:] + bm.edges[:] + bm.faces[:]
    bmesh.ops.bisect_plane(bm, geom=g, plane_co=co, plane_no=no)
n = Vector((1.0, 0.0, -V_SLOPE)).normalized()
cut(P(0, 0, V_BASE), n)
cut(P(0, 0, V_BASE), Vector((-n.x, 0, n.z)))
for x in (0.074, -0.074, 0.14, -0.14):
    cut(P(x, 0, 0), Vector((1, 0, 0)))
cut(P(0, 0, 1.345), Vector((0, 0, 1)))
dead = []
for f in bm.faces:
    c = f.calc_center_median() / S
    v_hole = c.y < -0.0 and c.z > V_BASE and abs(c.x) < (c.z - V_BASE) * V_SLOPE
    arm_hole = c.z > 1.345 and 0.074 < abs(c.x) < 0.14
    if v_hole or arm_hole:
        dead.append(f)
bmesh.ops.delete(bm, geom=dead, context="FACES")
link(new_obj("DressTop", bm), NAVY)

# the dress's DIAMOND motif (Tribal Conquest box art): an outlined diamond on the belly
def diamond(name, cz, half, width, material, y):
    bm = bmesh.new()
    pts = [(0, half), (half * 0.8, 0), (0, -half), (-half * 0.8, 0)]
    outer = [bm.verts.new(P(x, y, cz + z)) for x, z in pts]
    k = (half - width) / half
    inner = [bm.verts.new(P(x * k, y, cz + z * k)) for x, z in pts]
    for i in range(4):
        bm.faces.new((outer[i], outer[(i + 1) % 4], inner[(i + 1) % 4], inner[i]))
    bmesh.ops.solidify(bm, geom=bm.faces[:], thickness=0.004 * S)
    return link(new_obj(name, bm), material, smooth=False)


diamond("DressDiamond", 1.12, 0.06, 0.013, TRIM, -0.09)
diamond("DressDiamondIn", 1.12, 0.022, 0.022, TRIM, -0.091)

import random
random.seed(7)


def body_radii(z, band=0.012):
    """The torso's half-width and half-depth (metres) at height z, from the body mesh."""
    vs = [v.co / S for v in body.data.vertices
          if abs(v.co.z / S - z) < band and abs(v.co.x / S) < 0.2]
    return max(abs(c.x) for c in vs), max(abs(c.y) for c in vs)


WX, WY = body_radii(1.0)          # the waist where the skirt and belt sit
WK = WY / WX
WAIST_FRONT = -max(-(v.co.y / S) for v in body.data.vertices
                   if abs(v.co.z / S - 1.0) < 0.012 and abs(v.co.x / S) < 0.03)


def wrap_layer(name, r_top, r_bot, z_top, hem, folds, fold_amp, out, seg=48, rows=6):
    """A cloth tube from the waist to a shaped hem: `hem(a)` gives the hem
    height at angle a (0 = front, + = her left), folds ripple the radius."""
    bm = bmesh.new()
    grid = []
    for i in range(rows + 1):
        t = i / rows
        row = []
        for k in range(seg):
            a = 2 * math.pi * k / seg
            z = z_top + (hem(a) - z_top) * t
            rr = (r_top + (r_bot - r_top) * t ** 0.8) * (1 + fold_amp * t * math.sin(folds * a + 0.7 * t)) + out
            yk = WK + (0.82 - WK) * t          # the waist's own shape, easing to the hem's
            row.append(bm.verts.new(P(rr * math.sin(a), yk * rr * -math.cos(a), z)))
        grid.append(row)
    for i in range(rows):
        for k in range(seg):
            bm.faces.new((grid[i][k], grid[i][(k + 1) % seg],
                          grid[i + 1][(k + 1) % seg], grid[i + 1][k]))
    bmesh.ops.solidify(bm, geom=bm.faces[:], thickness=0.007 * S)
    return link(new_obj(name, bm), NAVY)


# the under-layer: even, mid-thigh
wrap_layer("SkirtUnder", WX + 0.014, 0.2, 1.0, lambda a: 0.70 + 0.01 * math.sin(5 * a), 11, 0.05, 0.0)
# the wrap: rises diagonally across the front, hangs low at the back-left
wrap_layer("SkirtWrap", WX + 0.022, 0.215, 1.0,
           lambda a: 0.74 + 0.07 * math.sin(a + 0.6) - 0.06 * max(0.0, math.cos(a - 2.6)),
           7, 0.07, 0.008)
# the knot at her left hip and its hanging tail
bpy.ops.mesh.primitive_uv_sphere_add(segments=12, ring_count=8, radius=0.03 * S,
                                     location=P(WX + 0.02, -0.04, 0.97))
o = bpy.context.object
o.name = "SkirtKnot"
o.scale = (0.8, 0.8, 1.1)
bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
link(o, NAVY)
bm = bmesh.new()
tail = [(0.97, 0.155, -0.05, 0.03), (0.86, 0.175, -0.06, 0.034), (0.74, 0.19, -0.05, 0.03),
        (0.64, 0.195, -0.035, 0.02)]   # (z, x, y, half-width)
rws = [(bm.verts.new(P(x, y - w, z)), bm.verts.new(P(x, y + w, z))) for z, x, y, w in tail]
for (p1, p2), (p3, p4) in zip(rws, rws[1:]):
    bm.faces.new((p1, p2, p4, p3))
bmesh.ops.solidify(bm, geom=bm.faces[:], thickness=0.006 * S)
link(new_obj("SkirtTail", bm), NAVY)

bm = bmesh.new()   # the long front sash, belt to shins
prof = [(0.99, -0.13, 0.06), (0.82, -0.185, 0.058), (0.62, -0.19, 0.055),
        (0.42, -0.16, 0.05), (0.22, -0.13, 0.046)]
rows = [(bm.verts.new(P(-w, y, z)), bm.verts.new(P(w, y, z))) for z, y, w in prof]
for (a, b), (c, d) in zip(rows, rows[1:]):
    bm.faces.new((a, b, d, c))
bmesh.ops.subdivide_edges(bm, edges=bm.edges[:], cuts=2, use_grid_fill=True)
bmesh.ops.solidify(bm, geom=bm.faces[:], thickness=0.008 * S)
link(new_obj("FrontSash", bm), NAVY)

bpy.ops.mesh.primitive_torus_add(major_radius=(WX + 0.03) * S, minor_radius=0.008 * S,
                                 major_segments=32, minor_segments=6, location=P(0, 0, 1.0))
o = bpy.context.object
o.name = "Belt"
o.scale = (1.0, WK, 1.0)
bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
link(o, ROPE)
for z, y, w in ((1.0, WAIST_FRONT - 0.034, 0.032), (0.80, -0.19, 0.028)):
    for size, m, dy in ((w, TRIM, 0.0), (w * 0.5, NAVY, -0.005)):
        bpy.ops.mesh.primitive_cube_add(size=1, location=P(0, y + dy, z))
        o = bpy.context.object
        o.name = "Buckle"
        o.scale = (2 * size * S, 0.008 * S, 2 * size * S)
        bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
        link(o, m, smooth=False)
for dx, dz, r in ((-0.17, 0.9, 0.035), (-0.155, 0.85, 0.03)):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=14, ring_count=10, radius=r * S,
                                         location=P(dx, 0.05, dz))
    o = bpy.context.object
    o.name = "Gourd"
    o.scale = (1.0, 1.0, 1.35)
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
    link(o, GOURD)

# ---- hair: black, a cap back from the face, a long curtain and a blunt fringe
hc = P(0, 0.015, 1.625)
bpy.ops.mesh.primitive_uv_sphere_add(segments=24, ring_count=14, radius=0.108 * S,
                                     location=hc)
cap = bpy.context.object
cap.name = "HairCap"
cap.scale = (1.0, 1.08, 1.06)
bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
bm = bmesh.new()
bm.from_mesh(cap.data)
dead = [v for v in bm.verts if v.co.y < -0.03 * S and v.co.z < 1.665 * S]
bmesh.ops.delete(bm, geom=dead, context="VERTS")
bm.to_mesh(cap.data)
bm.free()
link(cap, HAIR, rigid="head")

bm = bmesh.new()  # the curtain: back and sides, shoulder-blade length
rings, segs = 6, 20
grid = []
for i in range(rings + 1):
    z = 1.63 - i * (0.19 / rings)           # the bob: crown to the nape
    flare = 0.112 + 0.03 * (i / rings)
    row = []
    for j in range(segs + 1):
        a = math.radians(-125 + j * (250 / segs))  # round the back, face left open
        strand = 0.005 * math.sin(26 * a) + 0.003 * math.sin(61 * a + 1.3)
        tip = (0.012 * math.sin(17 * a) - 0.008) if i == rings else 0.0
        rr = flare + strand * (i / rings)
        row.append(bm.verts.new(P(rr * math.sin(a) * 1.0,
                                  0.018 + rr * math.cos(a) * 1.05, z + tip)))
    grid.append(row)
for i in range(rings):
    for j in range(segs):
        bm.faces.new((grid[i][j], grid[i][j + 1], grid[i + 1][j + 1], grid[i + 1][j]))
bmesh.ops.solidify(bm, geom=bm.faces[:], thickness=0.012 * S)
curtain = new_obj("HairCurtain", bm)
link(curtain, HAIR, rigid="head")

# ---- the FEATHER HEADDRESS: the pale sunburst that frames her head in every
# sprite direction (HSPR0-0 SHAMEN_*), the same radiating fan as the mask on the
# main-menu backdrop (data/fenew menu_main). Two layers of flat feathers,
# radiating from behind the head, leaving the bottom open over the shoulders.
FEATHER = mat("Feathers", (0.66, 0.65, 0.62), 0.85)
FTIP = mat("FeatherTips", (0.06, 0.06, 0.07), 0.8)
fc = P(0, -0.004, 1.611)                     # on the mask plate's rim                       # fan centre, just behind the head


def feather(ang, length, width, back, tilt, name, curve=0.12):
    """A 3D feather radiating at `ang` (0 = straight up, + = her left): a raised
    central QUILL ridge between two cupped vanes, curving back along its length
    (2026-10-22: "more depth to the feathers")."""
    bm = bmesh.new()
    L, W = length * S, width * S
    prof = [(0.0, 0.2), (0.15, 0.7), (0.35, 1.0), (0.6, 0.95), (0.82, 0.7), (1.0, 0.0)]
    cols = []
    for side in (-1.0, -0.45, 0.0, 0.45, 1.0):
        col = []
        for a, w in prof:
            x = side * W * w
            # the quill stands proud; the vanes cup forward toward the edges
            y = -abs(1.0 - abs(side)) * W * 0.32 * w + abs(side) * W * 0.18 * w
            y += curve * L * a * a                 # the length curves back
            col.append(bm.verts.new((x, y, L * a)))
        cols.append(col)
    for c in range(len(cols) - 1):
        for i in range(len(prof) - 1):
            bm.faces.new((cols[c][i], cols[c + 1][i], cols[c + 1][i + 1], cols[c][i + 1]))
    bmesh.ops.solidify(bm, geom=bm.faces[:], thickness=0.003 * S)
    o = new_obj(name, bm)
    o.matrix_world = (Matrix.Translation(fc + Vector((0, back * S, 0)))
                      @ Matrix.Rotation(ang, 4, "Y")
                      @ Matrix.Rotation(tilt, 4, "X")
                      @ Matrix.Translation((0, 0, 0.098 * S)))
    bpy.context.view_layer.objects.active = o
    o.select_set(True)
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
    o.select_set(False)
    o.data.materials.append(FEATHER)
    o.data.materials.append(FTIP)
    root = fc + Vector((0, back * S, 0))
    for poly in o.data.polygons:      # the outer part takes the dark tip
        if (poly.center - root).length > (0.098 + 0.64 * length) * S:
            poly.material_index = 1
    for p in o.data.polygons:
        p.use_smooth = True
    parts.append((o, "head"))
    return o


# a dark rosette behind the roots, so no gap shows between feathers
bm = bmesh.new()
ring_in, ring_out, nseg = 0.096 * S, 0.155 * S, 48
vi = [bm.verts.new(fc + Vector((math.sin(2 * math.pi * k / nseg) * ring_in, 0.006 * S,
                                 math.cos(2 * math.pi * k / nseg) * ring_in))) for k in range(nseg)]
vo = [bm.verts.new(fc + Vector((math.sin(2 * math.pi * k / nseg) * ring_out, 0.006 * S,
                                 math.cos(2 * math.pi * k / nseg) * ring_out))) for k in range(nseg)]
for k in range(nseg):
    bm.faces.new((vi[k], vi[(k + 1) % nseg], vo[(k + 1) % nseg], vo[k]))
bmesh.ops.solidify(bm, geom=bm.faces[:], thickness=0.01 * S)
o = new_obj("FanRosette", bm)
link(o, mat("Rosette", (0.12, 0.1, 0.08), 0.8), rigid="head")
random.seed(11)
# three staggered rings, back to front: long, middle, short - each a little
# further forward and less tilted, offset by half a step so they interleave
RINGS = [  # (count, length, half-width, back, tilt deg, curve, phase)
    (36, 0.33, 0.019, 0.022, 13, 0.16, 0.0),
    (34, 0.28, 0.018, 0.012, 9, 0.12, 0.5),
    (30, 0.22, 0.017, 0.003, 5, 0.08, 0.25),
]
for ri, (n, ln, wd, bk, tl, cv, ph) in enumerate(RINGS):
    span = 312 - ri * 6
    for k in range(n):
        a = math.radians(-span / 2 + (k + ph) * span / n + random.uniform(-1.5, 1.5))
        feather(a, ln * random.uniform(0.93, 1.06), wd, bk,
                math.radians(-(tl + random.uniform(-2, 2))), f"Feather.{ri}.{k}", cv)   # raked BACK (Rx(+t) leans toward the face)

# ---- the MASK, as carved in Bullfrog's renders: a squared sandstone block
# wider than the head, a tall flat-topped forehead, a jutting brow, deep eye
# slots, a straight nose ridge, a mouth slot; turquoise inlays on the forehead
# (a gem, a row of studs) and the cheeks.
STONE = mat("MaskStone", (0.50, 0.40, 0.27), 0.9)
TURQ = mat("Turquoise", (0.10, 0.62, 0.55), 0.35)
HOLE = mat("MaskHoles", (0.0, 0.0, 0.0), 0.9)
mz = 1.60


def block(name, c, size, material, bevel=0.006, rigid="head"):
    bpy.ops.mesh.primitive_cube_add(size=1, location=P(*c))
    o = bpy.context.object
    o.name = name
    o.scale = (size[0] * S, size[1] * S, size[2] * S)
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
    if bevel:
        bv = o.modifiers.new("b", "BEVEL")
        bv.width = bevel * S
        bv.segments = 2
        bpy.context.view_layer.objects.active = o
        bpy.ops.object.modifier_apply(modifier="b")
    return link(o, material, rigid=rigid, smooth=False)


block("MaskFace", (0, -0.055, mz - 0.03), (0.235, 0.11, 0.19), STONE)    # the carved front plate
block("MaskForehead", (0, -0.053, mz + 0.105), (0.2, 0.105, 0.085), STONE)
# (2026-10-22: "we should see the back of her hair, so the feathers must
# come forward to join with the mask") - the mask is a front PLATE; the feather
# fan roots on its rim, in the plane just behind the plate, and the back half of
# her head shows her hair.
block("MaskBrow", (0, -0.112, mz + 0.035), (0.205, 0.035, 0.03), STONE)
block("MaskNose", (0, -0.118, mz - 0.02), (0.035, 0.03, 0.09), STONE)
block("MaskChin", (0, -0.1, mz - 0.11), (0.15, 0.05, 0.04), STONE)
for x in (0.052, -0.052):
    block("MaskEye", (x, -0.112, mz + 0.0), (0.06, 0.02, 0.03), HOLE, 0)
    block("MaskCheek", (x * 1.15, -0.111, mz - 0.065), (0.045, 0.01, 0.025), TURQ, 0.002)
block("MaskMouth", (0, -0.112, mz - 0.083), (0.085, 0.02, 0.016), HOLE, 0)
block("MaskGem", (0, -0.104, mz + 0.115), (0.04, 0.012, 0.03), TURQ, 0.004)
for k in range(7):
    block("MaskStud", (-0.066 + k * 0.022, -0.104, mz + 0.072), (0.012, 0.01, 0.012), TURQ, 0.002)

# ---- the necklace of teeth with its round pendant
nk = P(0, 0.0, 1.43)
bpy.ops.mesh.primitive_torus_add(major_radius=0.07 * S, minor_radius=0.004 * S,
                                 major_segments=24, minor_segments=4, location=nk,
                                 rotation=(math.radians(22), 0, 0))
o = bpy.context.object
o.name = "NecklaceCord"
bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
link(o, PENDANT)
for k in range(22):
    a = math.radians(-180 + k * (360 / 22))         # all round the neck (film)
    px, py = 0.072 * math.sin(a), -0.072 * math.cos(a) - 0.006
    pz = 1.43 - 0.028 * math.cos(a) - 0.012
    bpy.ops.mesh.primitive_cone_add(vertices=6, radius1=0.007 * S, radius2=0.0,
                                    depth=0.036 * S, location=P(px, py, pz - 0.018),
                                    rotation=(math.radians(180 - 10), 0, 0))
    o = bpy.context.object
    o.name = "Tooth"
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
    link(o, TOOTH, smooth=False)
bpy.ops.mesh.primitive_cylinder_add(vertices=16, radius=0.024 * S, depth=0.008 * S,
                                    location=P(0, -0.112, 1.34),
                                    rotation=(math.radians(80), 0, 0))
o = bpy.context.object
o.name = "Pendant"
bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
link(o, PENDANT)
band("PendantRim", "chest", "chestT", 0.0, 0.0, GOLD)  # placeholder removed below
bpy.data.objects.remove(parts.pop()[0])

# ---- bands (concept art): stacked thin bands on the upper arm, wrist bangles,
# and the sprite's gold anklets
BANDM = mat("ArmBands", (0.18, 0.12, 0.07), 0.6)
for s in "LR":
    for k, t in enumerate((0.36, 0.52)):         # two wide bands with a gap (film)
        band(f"ArmBand.{s}{k}", f"shoulder.{s}", f"elbow.{s}", t, 0.046 - 0.003 * k, BANDM, 0.009)
    band(f"Bangle.{s}0", f"elbow.{s}", f"wrist.{s}", 0.88, 0.033, TURQ, 0.004)
    band(f"Bangle.{s}1", f"elbow.{s}", f"wrist.{s}", 0.95, 0.032, GOLD, 0.004)
    band(f"AnkleBand.{s}", f"knee.{s}", f"ankle.{s}", 0.9, 0.038, GOLD)

# ---- the STAFF (intro film): her own height, a golden shaft, a collar and knob
# under an open golden hand whose palm holds an almond-shaped EYE with a blue iris
STAFFG = mat("StaffGold", (0.62, 0.45, 0.16), 0.35, 0.8)
IRIS = mat("StaffIris", (0.02, 0.05, 0.55), 0.15)   # deep cobalt (film), not a glow
hp = P(*J["hand.R"][0])
sx, sy = hp.x - 0.01 * S, hp.y - 0.02 * S
top = 1.52                                    # shaft top; the hand takes it to ~1.78


def staff_part(name, op, material, smooth=True, **kw):
    getattr(bpy.ops.mesh, op)(**kw)
    o = bpy.context.object
    o.name = name
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
    return link(o, material, rigid="hand.R", smooth=smooth)


staff_part("Staff", "primitive_cylinder_add", STAFFG, vertices=12, radius=0.014 * S,
           depth=top * S, location=(sx, sy, top * S / 2))
staff_part("StaffCollar", "primitive_torus_add", STAFFG, major_radius=0.02 * S,
           minor_radius=0.008 * S, location=(sx, sy, (top - 0.06) * S))
# under the hand: a slim wrist and a flat collar ring (film)
staff_part("StaffCollarDisc", "primitive_cylinder_add", STAFFG, vertices=24,
           radius=0.034 * S, depth=0.012 * S, location=(sx, sy, (top + 0.002) * S))

# THE HAND (film; feedback, 2026-10-22: "deformed, the hand isn't attached, the eye
# needs to be more circular, gaps between the fingers, the index finger looks
# odd"): built from separate smooth pieces so the fingers stay apart - a
# flattened oval palm on a wrist neck that runs down into the collar, four
# tapered fingers set into the palm's top edge (outer two shorter, angled out),
# a thumb low on the viewer's right, and a round eye set INTO the palm.
pc = Vector((sx, sy, (top + 0.104) * S))      # palm centre
PW, PD, PH = 0.084, 0.02, 0.048           # wider than tall; ring = 0.4 of its width (film)               # palm half-width, half-depth, half-height
bpy.ops.mesh.primitive_uv_sphere_add(segments=32, ring_count=20, radius=1.0, location=pc)
o = bpy.context.object
o.name = "StaffPalm"
o.scale = (PW * S, PD * S, PH * S)
bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
link(o, STAFFG, rigid="hand.R")
# the wrist neck: from inside the collar ring up into the palm
staff_part("StaffWrist", "primitive_cone_add", STAFFG, vertices=20, radius1=0.016 * S,
           radius2=0.014 * S, depth=0.03 * S, location=(sx, sy, (top + 0.012) * S))


def digit(name, base, ang_deg, length, r0, r1):
    """A tapered finger with a rounded tip, its root sunk into the palm."""
    a = math.radians(ang_deg)
    d = Vector((math.sin(a), 0, math.cos(a)))
    c = base + d * (length / 2) * S
    bpy.ops.mesh.primitive_cone_add(vertices=16, radius1=r0 * S, radius2=r1 * S,
                                    depth=length * S, location=c, end_fill_type="NOTHING",
                                    rotation=(0, a, 0))
    o = bpy.context.object
    o.name = name
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
    link(o, STAFFG, rigid="hand.R")
    staff_part(name + "Tip", "primitive_uv_sphere_add", STAFFG, segments=16, ring_count=10,
               radius=r1 * S, location=base + d * length * S)
    staff_part(name + "Root", "primitive_uv_sphere_add", STAFFG, segments=16, ring_count=10,
               radius=r0 * S, location=base)


# (x across the palm top, angle out from vertical, length, root and tip radii)
# MEASURED off the film frame (images/29, palm width = 231 px): each finger's
# centreline fitted over its visible length - lean from vertical, length and
# base position as fractions of the palm's width, thickness ~0.18 palm width.
PWF = 2 * PW
for i, (u, ang, lf, r0, r1) in enumerate(((-0.40, -25, 0.35, 0.0155, 0.013),    # little
                                          (-0.13, -11, 0.50, 0.016, 0.0135),     # ring
                                          (0.15, 4, 0.58, 0.016, 0.0135),        # middle
                                          (0.39, 33, 0.38, 0.0155, 0.013))):     # index
    x, L = u * PWF, lf * PWF
    zt = PH * math.sqrt(max(0.0, 1.0 - (x / PW) ** 2)) * 0.8    # on the palm's top curve
    digit(f"StaffFinger{i}", pc + Vector((x * S, 0, zt * S)), ang, L, r0, r1)
digit("StaffThumb", pc + Vector((0.07 * S, 0, -0.012 * S)), 78, 0.5 * PWF, 0.015, 0.0125)   # near-horizontal, slightly up (film: ~half the palm width)

# THE RING AND GEM (feedback: "like a staff with a hook at the end holding the
# circle which holds the gem"): the shaft ends in a HOOK - a crescent cupping a
# standalone ring from below - and the ring holds the blue gem; the hand rises
# from behind the ring.
face_y = sy - PD * S
ring_r = 0.026
eye_c = Vector((sx, face_y - 0.004 * S, (top + 0.088) * S))   # just below the palm centre
bpy.ops.mesh.primitive_torus_add(major_radius=ring_r * S, minor_radius=0.0085 * S,
                                 major_segments=40, minor_segments=12, location=eye_c,
                                 rotation=(math.radians(90), 0, 0))
o = bpy.context.object
o.name = "StaffRing"
bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
link(o, STAFFG, rigid="hand.R")
# the hook: the lower half of a wider ring, from the shaft round under the circle
bpy.ops.mesh.primitive_torus_add(major_radius=(ring_r + 0.011) * S, minor_radius=0.0075 * S,
                                 major_segments=40, minor_segments=12,
                                 location=eye_c + Vector((0, 0.004 * S, 0)),
                                 rotation=(math.radians(90), 0, 0))
o = bpy.context.object
o.name = "StaffHook"
bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
bm = bmesh.new()
bm.from_mesh(o.data)
bmesh.ops.bisect_plane(bm, geom=bm.verts[:] + bm.edges[:] + bm.faces[:],
                       plane_co=eye_c + Vector((0, 0, 0.012 * S)), plane_no=(0, 0, 1),
                       clear_outer=True)       # keep the lower part: a cradle, horns up
bm.to_mesh(o.data)
bm.free()
link(o, STAFFG, rigid="hand.R")
for side in (-1, 1):                           # round knobs on the hook's horns
    staff_part("StaffHookEnd", "primitive_uv_sphere_add", STAFFG, segments=14, ring_count=8,
               radius=0.008 * S,
               location=eye_c + Vector((side * math.sqrt((ring_r + 0.011) ** 2 - 0.012 ** 2) * S,
                                        0.004 * S, 0.012 * S)))
# the stem between the shaft's collar and the hook's foot
staff_part("StaffStem", "primitive_cylinder_add", STAFFG, vertices=16, radius=0.0105 * S,
           depth=(0.088 - ring_r - 0.013) * S + 0.01 * S,
           location=(sx, sy, (top + (0.088 - ring_r - 0.013) / 2 + 0.004) * S))
staff_part("StaffIris", "primitive_uv_sphere_add", IRIS, segments=24, ring_count=14,
           radius=0.02 * S, location=eye_c + Vector((0, 0.002 * S, 0)))

# ---------------------------------------------------------------- armature
arm = bpy.data.armatures.new("ShamanRig")
rig = bpy.data.objects.new("ShamanRig", arm)
coll.objects.link(rig)
bpy.context.view_layer.objects.active = rig
bpy.ops.object.mode_set(mode="EDIT")
eb = arm.edit_bones


def bone(name, a, b, parent=None, deform=True, at=None):
    bn = eb.new(name)
    bn.head = P(*J[a][0]) if isinstance(a, str) else P(*a)
    bn.tail = P(*J[b][0]) if isinstance(b, str) else P(*b)
    bn.use_deform = deform
    if parent:
        bn.parent = eb[parent]
    return bn


bone("root", (0, 0, 0), (0, 0, 0.3), deform=False)
bone("pelvis", (0, 0, 0.95), (0, 0, 1.08), "root")
bone("spine", "waist", "chest", "pelvis")
bone("chest", "chest", "chestT", "spine")
bone("neck", "chestT", "neck", "chest")
bone("head", "neck", "headT", "neck")
for s in "LR":
    bone(f"shoulder.{s}", "chestT", f"shoulder.{s}", "chest")
    bone(f"upperarm.{s}", f"shoulder.{s}", f"elbow.{s}", f"shoulder.{s}")
    bone(f"forearm.{s}", f"elbow.{s}", f"wrist.{s}", f"upperarm.{s}")
    bone(f"hand.{s}", f"wrist.{s}", f"finger.{s}", f"forearm.{s}")
    bone(f"thigh.{s}", f"hip.{s}", f"knee.{s}", "pelvis")
    bone(f"shin.{s}", f"knee.{s}", f"ankle.{s}", f"thigh.{s}")
    bone(f"foot.{s}", f"ankle.{s}", f"ball.{s}", f"shin.{s}")
    bone(f"toes.{s}", f"ball.{s}", f"toe.{s}", f"foot.{s}")
bpy.ops.object.mode_set(mode="OBJECT")

# body: automatic (heat) weights
bpy.ops.object.select_all(action="DESELECT")
body.select_set(True)
rig.select_set(True)
bpy.context.view_layer.objects.active = rig
bpy.ops.object.parent_set(type="ARMATURE_AUTO")

# accessories: weights copied from the nearest body surface, or rigid to a bone
bone_names = [b.name for b in arm.bones if b.use_deform]
for o, rigid in parts:
    if rigid:
        g = o.vertex_groups.new(name=rigid)
        g.add(range(len(o.data.vertices)), 1.0, "REPLACE")
        continue
    for n in bone_names:
        o.vertex_groups.new(name=n)
    dt = o.modifiers.new("dt", "DATA_TRANSFER")
    dt.object = body
    dt.use_vert_data = True
    dt.data_types_verts = {"VGROUP_WEIGHTS"}
    dt.vert_mapping = "POLYINTERP_NEAREST"
    dt.layers_vgroup_select_src = "ALL"
    dt.layers_vgroup_select_dst = "NAME"
    bpy.ops.object.select_all(action="DESELECT")
    o.select_set(True)
    bpy.context.view_layer.objects.active = o
    bpy.ops.object.modifier_apply(modifier="dt")
    if not o.name.startswith(("ArmBand", "Bangle", "AnkleBand", "Wrist")):
        for g in list(o.vertex_groups):
            if g.name.startswith(("upperarm", "forearm", "hand", "shoulder")):
                o.vertex_groups.remove(g)
        bpy.ops.object.vertex_group_normalize_all(lock_active=False)

# one skinned mesh
bpy.ops.object.select_all(action="DESELECT")
for o, _ in parts:
    o.select_set(True)
body.select_set(True)
bpy.context.view_layer.objects.active = body
bpy.ops.object.join()
body = bpy.context.object
body.name = "Shaman"

# ---------------------------------------------------------------- clips
bpy.ops.object.select_all(action="DESELECT")
rig.select_set(True)
bpy.context.view_layer.objects.active = rig
bpy.ops.object.mode_set(mode="POSE")
pb = rig.pose.bones
for b in pb:
    b.rotation_mode = "XYZ"
sn = lambda t, k=1, ph=0.0: math.sin(2 * math.pi * (t * k + ph))


def clip(name, frames, fn):
    act = bpy.data.actions.new(name)
    act.use_fake_user = True
    rig.animation_data_create()
    rig.animation_data.action = act
    for fr in range(frames + 1):
        t = fr / frames
        for b in pb:
            b.rotation_euler = (0, 0, 0)
            b.location = (0, 0, 0)
        fn(t)
        for b in pb:
            b.keyframe_insert("rotation_euler", frame=fr + 1)
            b.keyframe_insert("location", frame=fr + 1)
    tr = rig.animation_data.nla_tracks.new()
    tr.name = name
    tr.strips.new(name, 1, act)
    rig.animation_data.action = None


def rest_arms(k=1.0):
    # arms relaxed at the sides, elbows a touch bent
    pb["upperarm.L"].rotation_euler = (0.05, 0, -0.08 * k)
    pb["upperarm.R"].rotation_euler = (0.05, 0, 0.08 * k)
    pb["forearm.L"].rotation_euler = (-0.15, 0, 0)
    pb["forearm.R"].rotation_euler = (-0.1, 0, 0)    # the staff hand


def idle(t):
    rest_arms()
    pb["upperarm.L"].rotation_euler = (0, 0, -0.9)      # elbow out ...
    pb["forearm.L"].rotation_euler = (0, 0, 1.7)        # ... hand on the hip
    pb["chest"].rotation_euler = (0.025 * sn(t), 0, 0)          # breathing
    pb["pelvis"].rotation_euler = (0, 0.03 * sn(t), 0)          # weight shift
    pb["head"].rotation_euler = (0, 0, 0.25 * sn(t, 1, 0.25))   # look around


def walk(t):
    sw = 0.55 * sn(t)
    pb["thigh.L"].rotation_euler = (sw, 0, 0)
    pb["thigh.R"].rotation_euler = (-sw, 0, 0)
    pb["shin.L"].rotation_euler = (-max(0.0, -sw) * 1.1 - 0.05, 0, 0)
    pb["shin.R"].rotation_euler = (-max(0.0, sw) * 1.1 - 0.05, 0, 0)
    pb["foot.L"].rotation_euler = (0.25 * max(0.0, sw), 0, 0)
    pb["foot.R"].rotation_euler = (0.25 * max(0.0, -sw), 0, 0)
    pb["upperarm.L"].rotation_euler = (-0.4 * sn(t), 0, -0.08)
    pb["upperarm.R"].rotation_euler = (0.4 * sn(t), 0, 0.08)
    pb["forearm.L"].rotation_euler = (-0.25, 0, 0)
    pb["forearm.R"].rotation_euler = (-0.4, 0, 0)
    pb["pelvis"].rotation_euler = (0, 0, 0.08 * sn(t))           # hip sway
    pb["chest"].rotation_euler = (0, 0, -0.1 * sn(t))
    pb["pelvis"].location = (0, 0.012 * S * abs(sn(t)), 0)        # bob


def cast(t):
    # the film's gesture: arms sweep up and out, palms raised, head lifts
    up = math.sin(math.pi * min(1.0, t * 1.4))
    for s, x in (("L", -1), ("R", 1)):
        pb[f"upperarm.{s}"].rotation_euler = (-2.3 * up, 0, x * 0.5 * up)
        pb[f"forearm.{s}"].rotation_euler = (-0.6 * up, 0, 0)
        pb[f"hand.{s}"].rotation_euler = (-0.6 * up, 0, 0)
    pb["chest"].rotation_euler = (-0.18 * up, 0, 0)
    pb["head"].rotation_euler = (-0.35 * up, 0, 0)


def pray(t):
    # worship: bow forward and rise, arms reaching up on the rise
    b = 0.5 + 0.5 * sn(t)
    pb["spine"].rotation_euler = (0.55 * b, 0, 0)
    pb["chest"].rotation_euler = (0.25 * b, 0, 0)
    pb["head"].rotation_euler = (0.2 * b, 0, 0)
    for s, x in (("L", -1), ("R", 1)):
        pb[f"upperarm.{s}"].rotation_euler = (-2.6 + 1.2 * b, 0, x * 0.25)
        pb[f"forearm.{s}"].rotation_euler = (-0.2, 0, 0)


clip("idle", 36, idle)
clip("walk", 12, walk)
clip("cast", 20, cast)
clip("pray", 24, pray)
bpy.ops.object.mode_set(mode="OBJECT")
rig.animation_data.action = bpy.data.actions["idle"]

# ---------------------------------------------------------------- stage
bpy.ops.mesh.primitive_plane_add(size=3)
g = bpy.context.object
g.name = "Ground (not exported)"
g.data.materials.append(mat("Grass", (0.2, 0.32, 0.1), 1.0))
bpy.ops.object.light_add(type="SUN", location=(2, -2, 4),
                         rotation=(math.radians(45), 0, math.radians(30)))
bpy.context.object.data.energy = 2.4
bpy.ops.object.light_add(type="AREA", location=(-1, -1, 1),
                         rotation=(math.radians(60), 0, math.radians(-40)))
bpy.context.object.data.energy = 30
bpy.context.object.data.color = (0.5, 0.6, 1.0)
w = bpy.data.worlds.new("World")
scene.world = w
w.use_nodes = True
w.node_tree.nodes["Background"].inputs["Color"].default_value = (0.05, 0.05, 0.08, 1)
bpy.ops.object.camera_add()
cam = bpy.context.object
scene.camera = cam
scene.frame_start, scene.frame_end = 1, 37

bpy.ops.wm.save_as_mainfile(filepath=os.path.join(OUT, "shaman_v3.blend"))

bpy.ops.object.select_all(action="DESELECT")
body.select_set(True)
rig.select_set(True)
bpy.ops.export_scene.gltf(filepath=os.path.join(OUT, "shaman_v3.glb"),
                          use_selection=True, export_animations=True,
                          export_animation_mode="NLA_TRACKS")

# previews: front, three-quarter, side, back
eng = bpy.types.RenderSettings.bl_rna.properties["engine"].enum_items.keys()
scene.render.engine = "BLENDER_EEVEE_NEXT" if "BLENDER_EEVEE_NEXT" in eng else "BLENDER_EEVEE"
scene.render.resolution_x, scene.render.resolution_y = 420, 620
target = Vector((0, 0, 1.08 * S))
for tag, ang in (("front", 0), ("threeq", 35), ("side", 90), ("back", 180)):
    a = math.radians(ang)
    cam.location = target + Vector((math.sin(a) * 1.05, -math.cos(a) * 1.05, 0.08)) * (H * 2.9)
    cam.rotation_euler = (target - cam.location).to_track_quat("-Z", "Y").to_euler()
    cam.data.lens = 50
    scene.frame_set(1)
    scene.render.filepath = os.path.join(OUT, f"shaman_v3_{tag}.png")
    bpy.ops.render.render(write_still=True)
print("SHAMAN_V3_OK", OUT)
