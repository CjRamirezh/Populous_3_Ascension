# Prototype 3D SHAMAN, version 2 (enhanced-edition track, feedback, 2026-10-21:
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
#       --python tools/blender/make_shaman_v2.py
# Writes enhanced/prototypes/shaman_v2.blend, .glb and preview PNGs.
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
HAIR = mat("Hair", (0.02, 0.015, 0.012), 0.35)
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
    "pelvis":  ((0, 0, 0.95), (0.135, 0.095)),
    "waist":   ((0, 0, 1.08), (0.105, 0.075)),
    "chest":   ((0, 0.005, 1.25), (0.135, 0.095)),
    "chestT":  ((0, 0.01, 1.39), (0.12, 0.075)),
    "neck":    ((0, 0.01, 1.48), (0.042, 0.042)),
    "head":    ((0, 0.0, 1.60), (0.082, 0.098)),
    "headT":   ((0, 0.01, 1.71), (0.06, 0.07)),
}
for s, x in (("L", 1), ("R", -1)):
    J.update({
        f"shoulder.{s}": ((x * 0.185, 0.01, 1.385), (0.052, 0.05)),
        f"elbow.{s}":    ((x * 0.24, 0.02, 1.13), (0.04, 0.038)),
        f"wrist.{s}":    ((x * 0.27, 0.0, 0.89), (0.03, 0.025)),
        f"hand.{s}":     ((x * 0.28, -0.01, 0.82), (0.024, 0.04)),
        f"finger.{s}":   ((x * 0.28, -0.015, 0.75), (0.012, 0.026)),
        f"hip.{s}":      ((x * 0.085, 0, 0.9), (0.08, 0.08)),
        f"knee.{s}":     ((x * 0.085, 0.005, 0.5), (0.05, 0.05)),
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
          (f"hand.{s}", f"finger.{s}"), ("pelvis", f"hip.{s}"),
          (f"hip.{s}", f"knee.{s}"), (f"knee.{s}", f"ankle.{s}"),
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


# ---- the dress: a shell lifted off the torso, plus a flared skirt and panel
bm = bmesh.new()
bm.from_mesh(body.data)
keep_lo, keep_hi = 0.88 * S, 1.43 * S
dead = [v for v in bm.verts
        if not (keep_lo < v.co.z < keep_hi) or abs(v.co.x) > 0.16 * S]
bmesh.ops.delete(bm, geom=dead, context="VERTS")
for v in bm.verts:
    v.co += v.normal * 0.012 * S
# a halter: open the upper chest a little in front
dead = [v for v in bm.verts if v.co.z > 1.36 * S and v.co.y < -0.02 * S
        and abs(v.co.x) > 0.035 * S]
bmesh.ops.delete(bm, geom=dead, context="VERTS")
link(new_obj("DressTop", bm), DRESS)

bpy.ops.mesh.primitive_cone_add(vertices=24, radius1=0.215 * S, radius2=0.142 * S,
                                depth=0.40 * S, end_fill_type="NOTHING",
                                location=P(0, 0.0, 0.79))
skirt = bpy.context.object
skirt.name = "Skirt"
# flatten front/back a little, like a wrap
skirt.scale = (1.0, 0.82, 1.0)
bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
link(skirt, DRESS)

bm = bmesh.new()  # the long front panel (sprite: to the shins)
prof = [(0.98, -0.125, 0.075), (0.80, -0.165, 0.072), (0.60, -0.182, 0.068),
        (0.42, -0.15, 0.062), (0.24, -0.125, 0.056)]   # (z, y, half-width)
rows = [(bm.verts.new(P(-w, y, z)), bm.verts.new(P(w, y, z))) for z, y, w in prof]
for (a, b), (c, d) in zip(rows, rows[1:]):
    bm.faces.new((a, b, d, c))
bmesh.ops.subdivide_edges(bm, edges=bm.edges[:], cuts=2, use_grid_fill=True)
bmesh.ops.solidify(bm, geom=bm.faces[:], thickness=0.008 * S)
link(new_obj("FrontPanel", bm), DRESS)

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
    z = 1.62 - i * (0.40 / rings)
    flare = 0.11 + 0.035 * (i / rings)
    row = []
    for j in range(segs + 1):
        a = math.radians(-125 + j * (250 / segs))  # round the back, face left open
        row.append(bm.verts.new(P(flare * math.sin(a) * 1.0,
                                  0.018 + flare * math.cos(a) * 1.05, z)))
    grid.append(row)
for i in range(rings):
    for j in range(segs):
        bm.faces.new((grid[i][j], grid[i][j + 1], grid[i + 1][j + 1], grid[i + 1][j]))
bmesh.ops.solidify(bm, geom=bm.faces[:], thickness=0.012 * S)
curtain = new_obj("HairCurtain", bm)
link(curtain, HAIR, rigid="head")

# the fringe: a slice of a slightly larger shell, following the brow
bpy.ops.mesh.primitive_uv_sphere_add(segments=32, ring_count=18, radius=0.114 * S,
                                     location=hc)
fr = bpy.context.object
fr.name = "Fringe"
fr.scale = (1.0, 1.08, 1.06)
bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
bm = bmesh.new()
bm.from_mesh(fr.data)
dead = [v for v in bm.verts if not (v.co.y < -0.02 * S and 1.632 * S < v.co.z < 1.75 * S
                                     and abs(v.co.x) < 0.085 * S)]
bmesh.ops.delete(bm, geom=dead, context="VERTS")
bmesh.ops.solidify(bm, geom=bm.faces[:], thickness=0.01 * S)
bm.to_mesh(fr.data)
bm.free()
link(fr, HAIR, rigid="head")

# ---- the FEATHER HEADDRESS: the pale sunburst that frames her head in every
# sprite direction (HSPR0-0 SHAMEN_*), the same radiating fan as the mask on the
# main-menu backdrop (data/fenew menu_main). Two layers of flat feathers,
# radiating from behind the head, leaving the bottom open over the shoulders.
FEATHER = mat("Feathers", (0.50, 0.45, 0.30), 0.85)
FTIP = mat("FeatherTips", (0.22, 0.27, 0.22), 0.85)
fc = P(0, 0.045, 1.63)                       # fan centre, just behind the head


def feather(ang, length, width, back, tilt, name):
    """A flat, pointed feather radiating at `ang` (0 = straight up, + = her left)."""
    bm = bmesh.new()
    L, W = length * S, width * S
    prof = [(0.0, 0.25), (0.3, 1.0), (0.75, 0.8), (1.0, 0.0)]   # (along, half-width)
    left = [bm.verts.new((-W * w, 0, L * a)) for a, w in prof]
    right = [bm.verts.new((W * w, 0, L * a)) for a, w in prof]
    for i in range(len(prof) - 1):
        bm.faces.new((left[i], right[i], right[i + 1], left[i + 1]))
    bmesh.ops.solidify(bm, geom=bm.faces[:], thickness=0.004 * S)
    o = new_obj(name, bm)
    # start a little out from the head so the face stays clear
    o.matrix_world = (Matrix.Translation(fc + Vector((0, back * S, 0)))
                      @ Matrix.Rotation(ang, 4, "Y")
                      @ Matrix.Rotation(tilt, 4, "X")
                      @ Matrix.Translation((0, 0, 0.085 * S)))
    bpy.context.view_layer.objects.active = o
    o.select_set(True)
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
    o.select_set(False)
    o.data.materials.append(FEATHER)
    o.data.materials.append(FTIP)
    for poly in o.data.polygons:      # the outer quarter takes the dark tip
        if (poly.center - (fc + Vector((0, back * S, 0)))).length > (0.085 + 0.55 * length) * S:
            poly.material_index = 1
    parts.append((o, "head"))
    return o


n_out, n_in = 27, 21
for k in range(n_out):                # outer ring: long feathers, 290 degrees
    a = math.radians(-145 + k * 290 / (n_out - 1))
    feather(a, 0.23, 0.034, 0.03, math.radians(12), f"Feather.o{k}")
for k in range(n_in):                 # inner ring: shorter, a touch forward
    a = math.radians(-135 + k * 270 / (n_in - 1))
    feather(a, 0.15, 0.03, 0.012, math.radians(6), f"Feather.i{k}")

# ---- the MASK (2026-10-22: "she's wearing that mask on the sprites as
# well"): the sprite's face is a dark carved mask with a BLUE brow band and dark
# eye-holes, framed by the feather fan - the mask on the main-menu backdrop.
MASK = mat("Mask", (0.20, 0.12, 0.06), 0.45, 0.35)
BROW = mat("MaskBrow", (0.08, 0.16, 0.7), 0.5)
HOLE = mat("MaskHoles", (0.0, 0.0, 0.0), 0.9)


def shell(name, r, keep, material, thick=0.01):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=32, ring_count=20, radius=r * S,
                                         location=hc + Vector((0, -0.004 * S, -0.012 * S)))
    o = bpy.context.object
    o.name = name
    o.scale = (1.0, 1.06, 1.12)
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
    bm = bmesh.new()
    bm.from_mesh(o.data)
    bmesh.ops.delete(bm, geom=[v for v in bm.verts if not keep(v.co / S)], context="VERTS")
    bmesh.ops.solidify(bm, geom=bm.faces[:], thickness=thick * S)
    bm.to_mesh(o.data)
    bm.free()
    return link(o, material, rigid="head")


shell("Mask", 0.118, lambda c: c.y < -0.04 and 1.50 < c.z < 1.725 and abs(c.x) < 0.092, MASK)
shell("MaskBrow", 0.123, lambda c: c.y < -0.03 and 1.668 < c.z < 1.708 and abs(c.x) < 0.098, BROW, 0.008)
for x in (0.036, -0.036):            # the eye-holes
    bpy.ops.mesh.primitive_uv_sphere_add(segments=10, ring_count=6, radius=0.016 * S,
                                         location=P(x, -0.124, 1.622))
    o = bpy.context.object
    o.name = "MaskEye"
    o.scale = (1.5, 0.35, 0.75)
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
    link(o, HOLE, rigid="head")
bpy.ops.mesh.primitive_cube_add(size=1, location=P(0, -0.126, 1.552))   # the mouth slot
o = bpy.context.object
o.name = "MaskMouth"
o.scale = (0.05 * S, 0.008 * S, 0.012 * S)
bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
link(o, HOLE, rigid="head", smooth=False)

# ---- face: eyes and a nose
for x in (0.032, -0.032):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=8, ring_count=6, radius=0.011 * S,
                                         location=P(x, -0.086, 1.615))
    o = bpy.context.object
    o.name = "Eye"
    o.scale = (1.3, 0.6, 0.8)
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
    link(o, EYE, rigid="head")
bpy.ops.mesh.primitive_cone_add(vertices=6, radius1=0.014 * S, radius2=0.0,
                                depth=0.04 * S, location=P(0, -0.1, 1.585),
                                rotation=(math.radians(-100), 0, 0))
o = bpy.context.object
o.name = "Nose"
bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
link(o, SKIN, rigid="head")

# ---- the necklace of teeth with its round pendant
nk = P(0, 0.0, 1.43)
bpy.ops.mesh.primitive_torus_add(major_radius=0.07 * S, minor_radius=0.004 * S,
                                 major_segments=24, minor_segments=4, location=nk,
                                 rotation=(math.radians(22), 0, 0))
o = bpy.context.object
o.name = "NecklaceCord"
bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
link(o, PENDANT)
for k in range(9):
    a = math.radians(-55 + k * 13.75)              # across the front arc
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

# ---- gold bands: upper arm, wrist, ankle (sprite + film)
for s in "LR":
    band(f"ArmBand.{s}", f"shoulder.{s}", f"elbow.{s}", 0.55, 0.04, GOLD)
    band(f"WristBand.{s}", f"elbow.{s}", f"wrist.{s}", 0.9, 0.032, GOLD)
    band(f"AnkleBand.{s}", f"knee.{s}", f"ankle.{s}", 0.9, 0.038, GOLD)

# ---- the short dark stick, held in the right hand (sprite)
hp = P(*J["hand.R"][0])
bpy.ops.mesh.primitive_cylinder_add(vertices=8, radius=0.011 * S, depth=0.5 * S,
                                    location=hp + Vector((0, -0.05 * S, 0.02 * S)),
                                    rotation=(math.radians(70), 0, math.radians(12)))
o = bpy.context.object
o.name = "Stick"
bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
link(o, STICK, rigid="hand.R")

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
    pb["forearm.R"].rotation_euler = (-0.35, 0, 0)   # the stick hand


def idle(t):
    rest_arms()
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

bpy.ops.wm.save_as_mainfile(filepath=os.path.join(OUT, "shaman_v2.blend"))

bpy.ops.object.select_all(action="DESELECT")
body.select_set(True)
rig.select_set(True)
bpy.ops.export_scene.gltf(filepath=os.path.join(OUT, "shaman_v2.glb"),
                          use_selection=True, export_animations=True,
                          export_animation_mode="NLA_TRACKS")

# previews: front, three-quarter, side, back
eng = bpy.types.RenderSettings.bl_rna.properties["engine"].enum_items.keys()
scene.render.engine = "BLENDER_EEVEE_NEXT" if "BLENDER_EEVEE_NEXT" in eng else "BLENDER_EEVEE"
scene.render.resolution_x, scene.render.resolution_y = 420, 620
target = Vector((0, 0, 0.95 * S))
for tag, ang in (("front", 0), ("threeq", 35), ("side", 90), ("back", 180)):
    a = math.radians(ang)
    cam.location = target + Vector((math.sin(a) * 1.05, -math.cos(a) * 1.05, 0.08)) * (H * 2.2)
    cam.rotation_euler = (target - cam.location).to_track_quat("-Z", "Y").to_euler()
    cam.data.lens = 50
    scene.frame_set(1)
    scene.render.filepath = os.path.join(OUT, f"shaman_v2_{tag}.png")
    bpy.ops.render.render(write_still=True)
print("SHAMAN_V2_OK", OUT)
