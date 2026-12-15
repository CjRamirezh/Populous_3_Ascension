# Prototype 3D SHAMAN for the enhanced-edition track (2026-10-21:
# "can you test creating a model in blender that I could play with?").
#
# NOT a faithful asset and not used by the game: a rigged, animated low-poly
# stand-in that proves the pipeline Blender -> glTF -> Godot, and gives the playtester a
# .blend to open and poke at. Every piece is built from primitives in code so
# the file is reproducible:
#
#   /Applications/Blender.app/Contents/MacOS/Blender --background \
#       --python tools/blender/make_shaman_prototype.py
#
# Writes enhanced/prototypes/shaman_prototype.blend, .glb and a preview .png.
#
# Conventions chosen to match the game: 1 Blender unit = 1 grid cell (the
# renderer's 1 cell = 1 wu), the figure ~0.45 cells tall, facing -Y in Blender
# (+Z forward after glTF's Y-up export is handled by Godot's importer), origin
# at the feet. Clip names follow the decoded animation states the sim already
# drives (idle / walk / cast / pray), at the game's 12 turns a second.
import bpy, bmesh, math, os
from mathutils import Vector, Euler

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..",
                   "enhanced", "prototypes")
OUT = os.path.normpath(OUT)
os.makedirs(OUT, exist_ok=True)
H = 0.45                       # figure height in cells
FPS = 12                       # one keyframe step per game turn

bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
scene.render.fps = FPS


def mat(name, rgb, rough=0.7, emit=None):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (*rgb, 1)
    b.inputs["Roughness"].default_value = rough
    if emit:
        b.inputs["Emission Color"].default_value = (*emit, 1)
        b.inputs["Emission Strength"].default_value = 3.0
    return m


SKIN = mat("Skin", (0.55, 0.33, 0.22))
TRIBE = mat("TribeBlue", (0.08, 0.18, 0.75))      # swap per tribe in-game
CLOTH = mat("Loincloth", (0.35, 0.22, 0.10))
FEATHER = mat("Headdress", (0.85, 0.75, 0.55))
WOOD = mat("Staff", (0.30, 0.18, 0.08))
GLOW = mat("StaffGlow", (0.6, 0.8, 1.0), emit=(0.5, 0.8, 1.0))

parts = []


def add(obj, material, name):
    obj.name = name
    obj.data.materials.append(material)
    parts.append(obj)
    return obj


def cyl(name, r1, r2, depth, loc, material, verts=10, rot=(0, 0, 0)):
    bpy.ops.mesh.primitive_cone_add(vertices=verts, radius1=r1, radius2=r2,
                                    depth=depth, location=loc, rotation=rot)
    return add(bpy.context.object, material, name)


def ball(name, r, loc, material, scale=(1, 1, 1)):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=12, ring_count=8, radius=r,
                                         location=loc)
    o = bpy.context.object
    o.scale = scale
    return add(o, material, name)


u = H / 1.8   # body unit: a 1.8 m figure mapped onto H

# legs, hips, torso, head
for side, x in (("L", 0.09), ("R", -0.09)):
    cyl(f"Leg.{side}", 0.06*u*1.0, 0.045*u, 0.85*u, (x*u, 0, 0.43*u), SKIN)
    ball(f"Foot.{side}", 0.06*u, (x*u, -0.04*u, 0.03*u), SKIN, (1, 1.6, 0.5))
cyl("Hips", 0.17*u, 0.15*u, 0.18*u, (0, 0, 0.92*u), CLOTH)
cyl("Torso", 0.15*u, 0.19*u, 0.5*u, (0, 0, 1.25*u), TRIBE)       # tribe tunic
ball("Head", 0.12*u, (0, 0, 1.63*u), SKIN, (1, 1, 1.15))
# the shaman's headdress: a fan of feathers
for i in range(7):
    a = math.radians(-60 + i * 20)
    cyl(f"Feather.{i}", 0.025*u, 0.005*u, 0.32*u,
        (math.sin(a)*0.1*u, 0.05*u, 1.78*u + math.cos(a)*0.08*u),
        FEATHER, verts=6, rot=(math.radians(-15), a, 0))
# arms
for side, x in (("L", 1), ("R", -1)):
    cyl(f"UpperArm.{side}", 0.045*u, 0.04*u, 0.32*u,
        (x*0.24*u, 0, 1.32*u), SKIN, rot=(0, math.radians(x*15), 0))
    cyl(f"Forearm.{side}", 0.04*u, 0.035*u, 0.3*u,
        (x*0.28*u, 0, 1.03*u), SKIN)
# staff in the right hand, glowing tip
cyl("Staff", 0.018*u, 0.018*u, 1.7*u, (-0.3*u, -0.05*u, 0.95*u), WOOD, verts=6)
ball("StaffGlow", 0.06*u, (-0.3*u, -0.05*u, 1.82*u), GLOW)

# join into one mesh, origin at the feet
bpy.ops.object.select_all(action="DESELECT")
for p in parts:
    p.select_set(True)
bpy.context.view_layer.objects.active = parts[0]
bpy.ops.object.join()
body = bpy.context.object
body.name = "Shaman"
scene.cursor.location = (0, 0, 0)
bpy.ops.object.origin_set(type="ORIGIN_CURSOR")
bpy.ops.object.shade_flat()

# --- armature -----------------------------------------------------------------
bpy.ops.object.armature_add(location=(0, 0, 0))
rig = bpy.context.object
rig.name = "ShamanRig"
arm = rig.data
arm.name = "ShamanRig"
bpy.ops.object.mode_set(mode="EDIT")
eb = arm.edit_bones
root = eb[0]
root.name = "root"
root.head, root.tail = (0, 0, 0), (0, 0, 0.9*u)


def bone(name, head, tail, parent):
    b = eb.new(name)
    b.head, b.tail = Vector(head), Vector(tail)
    b.parent = eb[parent]
    return b


bone("spine", (0, 0, 0.9*u), (0, 0, 1.45*u), "root")
bone("head", (0, 0, 1.5*u), (0, 0, 2.0*u), "spine")
for side, x in (("L", 1), ("R", -1)):
    bone(f"thigh.{side}", (x*0.09*u, 0, 0.88*u), (x*0.09*u, 0, 0.45*u), "root")
    bone(f"shin.{side}", (x*0.09*u, 0, 0.45*u), (x*0.09*u, 0, 0.02*u), f"thigh.{side}")
    bone(f"upperarm.{side}", (x*0.2*u, 0, 1.45*u), (x*0.27*u, 0, 1.18*u), "spine")
    bone(f"forearm.{side}", (x*0.27*u, 0, 1.18*u), (x*0.29*u, 0, 0.88*u), f"upperarm.{side}")
bpy.ops.object.mode_set(mode="OBJECT")

# skin with automatic weights
bpy.ops.object.select_all(action="DESELECT")
body.select_set(True)
rig.select_set(True)
bpy.context.view_layer.objects.active = rig
bpy.ops.object.parent_set(type="ARMATURE_AUTO")

# the staff follows the right forearm rigidly: weight its verts fully there
vg = {g.name: g for g in body.vertex_groups}
staff_ix = [v.index for v in body.data.vertices
            if abs(v.co.x + 0.3*u) < 0.03*u and abs(v.co.y + 0.05*u) < 0.08*u]
for g in vg.values():
    g.remove(staff_ix)
vg["forearm.R"].add(staff_ix, 1.0, "REPLACE")

# --- animation clips ------------------------------------------------------------
bpy.ops.object.select_all(action="DESELECT")
rig.select_set(True)
bpy.context.view_layer.objects.active = rig
bpy.ops.object.mode_set(mode="POSE")
pb = rig.pose.bones
for b in pb:
    b.rotation_mode = "XYZ"


def clip(name, frames, pose_fn):
    act = bpy.data.actions.new(name)
    act.use_fake_user = True
    rig.animation_data_create()
    rig.animation_data.action = act
    for f in range(frames + 1):
        t = f / frames
        for b in pb:
            b.rotation_euler = (0, 0, 0)
            b.location = (0, 0, 0)
        pose_fn(t)
        for b in pb:
            b.keyframe_insert("rotation_euler", frame=f + 1)
            b.keyframe_insert("location", frame=f + 1)
    # park each clip on its own NLA track so the glTF exporter writes them all
    tr = rig.animation_data.nla_tracks.new()
    tr.name = name
    tr.strips.new(name, 1, act)
    rig.animation_data.action = None


s = lambda t, k=1: math.sin(2 * math.pi * t * k)

def idle(t):
    pb["spine"].rotation_euler = (0.03 * s(t), 0, 0.02 * s(t))
    pb["head"].rotation_euler = (0, 0, 0.15 * s(t))

def walk(t):
    sw = 0.6 * s(t)
    pb["thigh.L"].rotation_euler = (sw, 0, 0)
    pb["thigh.R"].rotation_euler = (-sw, 0, 0)
    pb["shin.L"].rotation_euler = (max(0, -sw) * 0.9, 0, 0)
    pb["shin.R"].rotation_euler = (max(0, sw) * 0.9, 0, 0)
    pb["upperarm.L"].rotation_euler = (-0.4 * s(t), 0, 0)
    pb["root"].location = (0, 0.02 * u * abs(s(t)), 0)

def cast(t):
    up = math.sin(math.pi * t)
    for side in ("L", "R"):
        pb[f"upperarm.{side}"].rotation_euler = (-2.6 * up, 0, 0)
        pb[f"forearm.{side}"].rotation_euler = (-0.4 * up, 0, 0)
    pb["spine"].rotation_euler = (-0.25 * up, 0, 0)
    pb["head"].rotation_euler = (-0.3 * up, 0, 0)

def pray(t):
    bow = 0.5 + 0.35 * s(t)
    pb["spine"].rotation_euler = (bow, 0, 0)
    pb["head"].rotation_euler = (0.3, 0, 0)
    for side, x in (("L", 1), ("R", -1)):
        pb[f"upperarm.{side}"].rotation_euler = (-1.2, 0, x * 0.3)

clip("idle", 24, idle)     # 2 s at 12 turns/s
clip("walk", 12, walk)     # one stride per second
clip("cast", 18, cast)
clip("pray", 24, pray)
bpy.ops.object.mode_set(mode="OBJECT")
rig.animation_data.action = bpy.data.actions["walk"]

# --- a stage to look at it on ------------------------------------------------------
bpy.ops.mesh.primitive_plane_add(size=3, location=(0, 0, 0))
ground = bpy.context.object
ground.name = "Ground (not exported)"
ground.data.materials.append(mat("Grass", (0.25, 0.4, 0.12), rough=1.0))
bpy.ops.object.light_add(type="SUN", location=(2, -2, 4))
bpy.context.object.data.energy = 3.0
bpy.context.object.rotation_euler = Euler((math.radians(50), 0, math.radians(35)))
bpy.ops.object.camera_add(location=(0.9, -1.2, 0.55),
                          rotation=(math.radians(78), 0, math.radians(37)))
scene.camera = bpy.context.object
scene.frame_start, scene.frame_end = 1, 13

bpy.ops.wm.save_as_mainfile(filepath=os.path.join(OUT, "shaman_prototype.blend"))

# glTF for Godot: the figure and its rig only, every clip
bpy.ops.object.select_all(action="DESELECT")
body.select_set(True)
rig.select_set(True)
bpy.ops.export_scene.gltf(filepath=os.path.join(OUT, "shaman_prototype.glb"),
                          use_selection=True, export_animations=True,
                          export_animation_mode="NLA_TRACKS")

# a still to look at
scene.render.engine = "BLENDER_EEVEE_NEXT" if "BLENDER_EEVEE_NEXT" in \
    bpy.types.RenderSettings.bl_rna.properties["engine"].enum_items.keys() else "BLENDER_EEVEE"
scene.render.resolution_x, scene.render.resolution_y = 640, 640
scene.frame_set(4)
scene.render.filepath = os.path.join(OUT, "shaman_prototype.png")
bpy.ops.render.render(write_still=True)
print("SHAMAN_PROTOTYPE_OK", OUT)
