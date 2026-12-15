# Put a tribal shaman's STAFF in her right hand, ready for the VAT bake
# (docs/ascension/units.md "The tribal shamans"). OURS (CLAUDE.md rule 3's
# exemption), reproducible from the Meshy files:
#
#   Blender -b --python tools/blender/prep_shaman_staff.py -- \
#       --rig   ascension/meshy/shamans_v1/retargeted/shaman_red.glb \
#       --staff ascension/meshy/shamans_v1/staff_red.glb \
#       --out-rig /tmp/shaman_red_staff.glb --out-albedo /tmp/shaman_red_atlas.png
#
# The cinematic shaman's prep (prep_cine_shaman.py, retired with that shaman) did
# the same for a rig without finger bones; this one runs on the web rigs
# (`mixamorig:` bones with fingers) that tools/blender/retarget_shamans.sh makes.
#
#   1. DECIMATES the Meshy staff (~180,000 triangles, a 2048^2 texture) to
#      --staff-tris and BAKES its colour onto the low mesh's own UVs at
#      --staff-tex (Cycles EMIT bake through an emission copy of the base
#      colour, high to low, so the metal's colour survives: a diffuse-colour
#      bake of a metallic surface is black);
#   2. stands it UPRIGHT in her right fist in the IDLE pose (the clip she plays
#      most): shaft through the palm, the foot just off the ground, the hand
#      glyph's gem facing her front. Its height is --staff-height of her rest
#      height;
#   3. carries it back into the REST pose through the hand bone
#      (v_rest = Hand_rest . Hand_idle^-1 . v), so skinning it 100% to the hand
#      bone puts it exactly there at Idle frame 0 and lets it follow the fist;
#   4. joins it to her mesh, ONE material, on an atlas: her base colour in the
#      bottom-left --split x --split of the UV square, the staff's in the
#      top-right (1-split)^2;
#   5. exports the rig (no animations) and beside it <out-rig>.json: the staff's
#      rest-pose axis and front, for the bake's `+upright` clips.
import bpy, sys, os, argparse, math, json
import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import shaman_grip as SG
from mathutils import Vector, Matrix

argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
ap = argparse.ArgumentParser()
ap.add_argument("--rig", required=True, help="retargeted shaman glb: mesh, skin and the actions")
ap.add_argument("--staff", required=True)
ap.add_argument("--out-rig", required=True)
ap.add_argument("--out-albedo", required=True)
ap.add_argument("--name", default="shaman")
ap.add_argument("--staff-tris", type=int, default=800)
ap.add_argument("--staff-tex", type=int, default=512)
ap.add_argument("--staff-height", type=float, default=0.86, help="of her rest height")
ap.add_argument("--atlas", type=int, default=2048)
ap.add_argument("--split", type=float, default=0.75)
ap.add_argument("--idle", default="Idle")
ap.add_argument("--grip", type=float, default=0.045, help="palm centre past the wrist, of a 1.7 m figure")
ap.add_argument("--grip-lift", type=float, default=0.0, help="slide the staff along its axis (of her height)")
ap.add_argument("--staff-turn", type=float, default=0.0, help="degrees about Z, after facing her front")
ap.add_argument("--grip-angle", type=float, default=25.0, help="degrees the rod leans from the forearm line toward the hand's lateral axis")
ap.add_argument("--grip-flip", type=int, default=0, help="1: lean the other way")
ap.add_argument("--head-scale", type=float, default=1.0, help="scale the staff's HEAD (the part flaring wider than its shaft) about the shaft axis, 1 = as made")
ap.add_argument("--abduct", type=float, default=0.0, help="degrees the bake swings her staff arm out from the torso (about her front axis, through the shoulder) in every +upright clip, so the head clears her chest")
ap.add_argument("--abduct-clear", type=float, default=0.0, help="cm (of a 1.7 m figure) the staff must stay from her body: the bake then abducts MORE, sample by sample, until it does (0 = a fixed --abduct)")
ap.add_argument("--abduct-max", type=float, default=75.0, help="degrees, the most the adaptive abduction may reach")
ap.add_argument("--lean-max", type=float, default=0.0, help="degrees; where the arm swing alone cannot keep the staff --abduct-clear from her body (run, cast, pray), the bake also LEANS the staff, up to this much, its head toward whichever direction needs least")
ap.add_argument("--lean-grip-skip", type=float, default=12.0, help="cm (of a 1.7 m figure) of the staff around her fist left out of the lean's clearance test: the grip is beside her hand, and so beside her head when the hand is raised to it")
ap.add_argument("--lean-clips", default="run,cast,pray", help="the clips the lean may apply to")
ap.add_argument("--shoulder", default="mixamorig:RightArm")
ap.add_argument("--curl", type=float, default=1.0, help="scale of the finger curl")
ap.add_argument("--hand", default="mixamorig:RightHand")
ap.add_argument("--forearm", default="mixamorig:RightForeArm")
ap.add_argument("--save-staff", default="", help="write the decimated, baked staff alone (glb) for a look")
args = ap.parse_args(argv)

bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=args.rig)
arm = next(o for o in bpy.data.objects if o.type == 'ARMATURE')
body = max((o for o in bpy.data.objects if o.type == 'MESH' and o.parent == arm),
           key=lambda o: len(o.data.vertices))
for o in list(bpy.data.objects):
    if o not in (arm, body):
        bpy.data.objects.remove(o, do_unlink=True)
bw = [body.matrix_world @ v.co for v in body.data.vertices]
HEIGHT = max(p.z for p in bw) - min(p.z for p in bw)

# --- the idle pose's right hand (the rig's own Idle action)
idle = next(a for a in bpy.data.actions if a.name == args.idle or args.idle in a.name)
ad = arm.animation_data or arm.animation_data_create()
ad.action = idle
if hasattr(ad, "action_slot") and len(idle.slots):
    ad.action_slot = idle.slots[0]
bpy.context.scene.frame_set(int(idle.frame_range[0]))
bpy.context.view_layer.update()
pb = arm.pose.bones[args.hand]
fa = arm.pose.bones[args.forearm]
AW = arm.matrix_world
# Her front: the model's own -Y (the game turns the model's front onto the
# sim's heading), not the idle hips, which can turn.
idle_fwd = Vector((0.0, -1.0, 0.0))
hand_pose = AW @ pb.matrix
hand_rest = AW @ arm.data.bones[args.hand].matrix_local
h0 = AW @ pb.head
d = (h0 - AW @ fa.head).normalized()
grip = h0 + d * (args.grip * HEIGHT / 1.7)
print("PREP hand head", tuple(round(x, 3) for x in h0), "dir", tuple(round(x, 3) for x in d),
      "grip", tuple(round(x, 3) for x in grip), "height", round(HEIGHT, 3))

# --- the staff: high mesh, then a decimated copy baked from it
before = set(bpy.data.objects)
bpy.ops.import_scene.gltf(filepath=args.staff)
hi = next(o for o in set(bpy.data.objects) - before if o.type == 'MESH')
for o in set(bpy.data.objects) - before:
    if o != hi:
        bpy.data.objects.remove(o, do_unlink=True)
hi.parent = None
bpy.context.view_layer.objects.active = hi
for o in bpy.data.objects:
    o.select_set(o == hi)
bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
st0 = sum(len(p.vertices) - 2 for p in hi.data.polygons)

lo = hi.copy()
lo.data = hi.data.copy()
lo.name = "staff_lo"
bpy.context.scene.collection.objects.link(lo)
bpy.context.view_layer.objects.active = lo
for o in bpy.data.objects:
    o.select_set(o == lo)
# The glTF import splits a vertex at every UV seam and normal edge: weld the
# points first or the collapse sees every seam as a hole and shatters the mesh.
bpy.ops.object.mode_set(mode='EDIT')
bpy.ops.mesh.select_all(action='SELECT')
bpy.ops.mesh.remove_doubles(threshold=1e-5)
bpy.ops.mesh.normals_make_consistent(inside=False)
bpy.ops.object.mode_set(mode='OBJECT')
st_weld = sum(len(p.vertices) - 2 for p in lo.data.polygons)
dm = lo.modifiers.new("dec", 'DECIMATE')
dm.ratio = args.staff_tris / st_weld
bpy.ops.object.modifier_apply(modifier=dm.name)
# a fresh, non-overlapping unwrap for the decimated mesh
while lo.data.uv_layers:
    lo.data.uv_layers.remove(lo.data.uv_layers[0])
lo.data.uv_layers.new(name="UVMap")
bpy.ops.object.mode_set(mode='EDIT')
bpy.ops.mesh.select_all(action='SELECT')
bpy.ops.uv.smart_project(angle_limit=math.radians(66), island_margin=0.012)
bpy.ops.object.mode_set(mode='OBJECT')

# emission copy of the high mesh's base colour, so an EMIT bake carries the colour
hm = hi.data.materials[0]
nt = hm.node_tree
bs = next(n for n in nt.nodes if n.type == 'BSDF_PRINCIPLED')
link = next(l for l in nt.links if l.to_node == bs and l.to_socket.name == "Base Color")
em = nt.nodes.new("ShaderNodeEmission")
nt.links.new(link.from_socket, em.inputs["Color"])
mo = next(n for n in nt.nodes if n.type == 'OUTPUT_MATERIAL')
nt.links.new(em.outputs["Emission"], mo.inputs["Surface"])

T = args.staff_tex
bimg = bpy.data.images.new("staff_bake", T, T, alpha=False)
lm = bpy.data.materials.new("staff_lo_mat")
lm.use_nodes = True
tn = lm.node_tree.nodes.new("ShaderNodeTexImage")
tn.image = bimg
lm.node_tree.nodes.active = tn
lo.data.materials.clear()
lo.data.materials.append(lm)
sc = bpy.context.scene
sc.render.engine = 'CYCLES'
sc.cycles.device = 'CPU'
sc.cycles.samples = 1
for o in bpy.data.objects:
    o.select_set(o == hi)
lo.select_set(True)
bpy.context.view_layer.objects.active = lo
bpy.ops.object.bake(type='EMIT', use_selected_to_active=True, cage_extrusion=0.05,
                    max_ray_distance=0.12, margin=8, margin_type='EXTEND', use_clear=True)
st1 = sum(len(p.vertices) - 2 for p in lo.data.polygons)
print("PREP staff tris %d -> %d, baked %dx%d" % (st0, st1, T, T))
bpy.data.objects.remove(hi, do_unlink=True)
staff = lo
if args.save_staff:
    # the baked image stands in as the base colour so a look at the file shows it
    pm = bpy.data.materials.new("staff_look")
    pm.use_nodes = True
    pb2 = next(n for n in pm.node_tree.nodes if n.type == 'BSDF_PRINCIPLED')
    t2 = pm.node_tree.nodes.new("ShaderNodeTexImage")
    t2.image = bimg
    pm.node_tree.links.new(t2.outputs["Color"], pb2.inputs["Base Color"])
    staff.data.materials.clear()
    staff.data.materials.append(pm)
    for o in bpy.data.objects:
        o.select_set(False)
    arm.hide_set(True)
    body.hide_set(True)
    bpy.ops.export_scene.gltf(filepath=os.path.abspath(args.save_staff), export_format='GLB',
                              use_visible=True, export_animations=False)
    arm.hide_set(False)
    body.hide_set(False)

# --- the HEAD, smaller: the head glyph is the part wider than the shaft. Everything
# above where it starts is scaled about the shaft axis (smoothly over 6% of the
# staff, so nothing tears), then the staff is sized to --staff-height as before.
if args.head_scale != 1.0:
    sv0 = [v.co.copy() for v in staff.data.vertices]
    z0 = min(c.z for c in sv0)
    z1 = max(c.z for c in sv0)
    lw = [c for c in sv0 if z0 + 0.1 * (z1 - z0) < c.z < z0 + 0.45 * (z1 - z0)]
    hx = sum(c.x for c in lw) / len(lw)
    hy = sum(c.y for c in lw) / len(lw)
    rs = sorted(math.hypot(c.x - hx, c.y - hy) for c in lw)
    r0 = rs[int(0.8 * len(rs))]
    wide = [c.z for c in sv0 if c.z > z0 + 0.4 * (z1 - z0) and math.hypot(c.x - hx, c.y - hy) > 2.5 * r0]
    hs = min(wide) if wide else z0 + 0.7 * (z1 - z0)
    band = 0.06 * (z1 - z0)
    for v in staff.data.vertices:
        t = min(1.0, max(0.0, (v.co.z - (hs - band)) / band))
        t = t * t * (3.0 - 2.0 * t)
        f = 1.0 + (args.head_scale - 1.0) * t
        v.co.x = hx + (v.co.x - hx) * f
        v.co.y = hy + (v.co.y - hy) * f
        v.co.z = hs + (v.co.z - hs) * f if v.co.z > hs else v.co.z
    print("PREP head: shaft r %.4f, head starts at %.2f of the staff, scale %.2f" % (r0, (hs - z0) / (z1 - z0), args.head_scale))
sv = [v.co.copy() for v in staff.data.vertices]
zmin = min(c.z for c in sv)
zmax = max(c.z for c in sv)
# The shaft's axis from its lower half (below the hand glyph).
low = [c for c in sv if zmin + 0.1 * (zmax - zmin) < c.z < zmin + 0.45 * (zmax - zmin)]
ax = sum((c.x for c in low)) / len(low)
ay = sum((c.y for c in low)) / len(low)
S = args.staff_height * HEIGHT / (zmax - zmin)
# These staffs' hand glyph faces -Y (the gem shows from the front), the same as
# her front, so no turn is needed beyond --staff-turn.
turn = math.radians(args.staff_turn)
foot_z = 0.01 * HEIGHT + args.grip_lift * HEIGHT
to_rest = hand_rest @ hand_pose.inverted()
# --- the FIST (shaman_grip.py): the finger bones curl about the hand's lateral axis L (the
# thumb-to-little-finger line; the way a hand really closes) toward the palm, and the rod
# passes through the middle of the hand, leaning from the forearm line a little toward L (a
# power grip is oblique to the forearm). The bake re-applies the same curl every sample.
bones = {b.name.replace("mixamorig:", ""): b for b in arm.pose.bones}
side = "Right"
wh = lambda n: AW @ bones[n].head
f_dir = (wh(side + "HandMiddle1") - h0).normalized()
lat = next(n for n in ("Index", "Middle") if side + "Hand" + n + "1" in bones)
L = (wh(side + "HandPinky1") - wh(side + "Hand" + lat + "1")).normalized()
n_palm = f_dir.cross(L).normalized()
if n_palm.dot(wh("Hips") - h0) < 0:
    n_palm = -n_palm
# the middle of her hand: the vertices the right-hand bones own, in the idle pose
dg = bpy.context.evaluated_depsgraph_get()
eb = body.evaluated_get(dg)
em = eb.to_mesh()
gname = {i: vg.name for i, vg in enumerate(body.vertex_groups)}
hp = []
for v in body.data.vertices:
    w = sum(g.weight for g in v.groups if gname[g.group].startswith("mixamorig:RightHand"))
    if w > 0.6:
        hp.append(AW @ em.vertices[v.index].co)
eb.to_mesh_clear()
P = sum(hp, Vector((0.0, 0.0, 0.0))) / len(hp)
th = math.radians(args.grip_angle)
Ls = L if args.grip_flip == 0 else -L
g = ((-d) * math.cos(th) + Ls * math.sin(th)).normalized()
csign = 1.0 if L.cross(f_dir).dot(n_palm) > 0 else -1.0
SG.curl(arm, bones, L, csign, SG.joint_spec(side, args.curl))
print("PREP fist: f", tuple(round(x, 3) for x in f_dir), "L", tuple(round(x, 3) for x in L),
      "palm n", tuple(round(x, 3) for x in n_palm), "g", tuple(round(x, 3) for x in g),
      "sign", csign, "hand verts", len(hp), "centre", tuple(round(x, 3) for x in P),
      "wrist->centre", round((P - h0).length, 3))
R_g = Vector((0.0, 0.0, 1.0)).rotation_difference(g).to_matrix().to_4x4()
Rz = Matrix.Rotation(turn, 4, 'Z')
u = (P.z - foot_z) / (S * (zmax - zmin) * max(0.2, g.z))
u = min(0.8, max(0.15, u))
place = Matrix.Translation(P) @ R_g @ Rz @ Matrix.Scale(S, 4) \
    @ Matrix.Translation(Vector((-ax, -ay, -(zmin + u * (zmax - zmin)))))
staff.data.transform(to_rest @ place)
print("PREP staff scale %.4f  axis (%.3f, %.3f)  held at %.2f of its length" % (S, ax, ay, u))


# --- atlas: body bottom-left split x split, staff top-right (1-split)^2
def base_image(o):
    m = o.data.materials[0]
    b = next(n for n in m.node_tree.nodes if n.type == 'BSDF_PRINCIPLED')
    return next(l.from_node.image for l in m.node_tree.links
                if l.to_node == b and l.to_socket.name == "Base Color")


def pixels(img, n):
    if tuple(img.size) == (n, n):          # (a copy of a freshly baked image comes back empty)
        return np.array(img.pixels[:], dtype=np.float32).reshape(n, n, 4)
    im = img.copy()
    im.scale(n, n)
    return np.array(im.pixels[:], dtype=np.float32).reshape(n, n, 4)


A = args.atlas
nb = int(round(A * args.split))
ns = A - nb
atlas = np.zeros((A, A, 4), dtype=np.float32)
atlas[:, :, 3] = 1.0
atlas[:nb, :nb] = pixels(base_image(body), nb)          # Blender rows run bottom-up
atlas[nb:, nb:] = pixels(bimg, ns)
atlas[nb:, :nb] = atlas[nb - 1:nb, :nb]
atlas[:nb, nb:] = atlas[:nb, nb - 1:nb]
out = bpy.data.images.new(args.name + "_atlas", A, A, alpha=True)
out.pixels = atlas.ravel()
out.filepath_raw = os.path.abspath(args.out_albedo)
out.file_format = 'PNG'
out.save()

k = args.split
for o, off, sc_ in ((body, 0.0, k), (staff, k, 1.0 - k)):
    uv = o.data.uv_layers.active
    uv.name = "UVMap"
    for l in uv.data:
        l.uv = (off + l.uv[0] * sc_, off + l.uv[1] * sc_)

# --- skin to the right hand and join
vg = staff.vertex_groups.new(name=args.hand)
vg.add(list(range(len(staff.data.vertices))), 1.0, 'REPLACE')
staff.data.materials.clear()
staff.data.materials.append(body.data.materials[0])
for o in bpy.data.objects:
    o.select_set(o in (body, staff))
bpy.context.view_layer.objects.active = body
bpy.ops.object.join()
body.data.materials[0].name = args.name
ad.action = None
for a in list(bpy.data.actions):
    bpy.data.actions.remove(a)
for p in arm.pose.bones:
    p.rotation_mode = 'QUATERNION'
    p.rotation_quaternion = (1, 0, 0, 0)
    p.location = (0, 0, 0)
bpy.ops.export_scene.gltf(filepath=os.path.abspath(args.out_rig), export_format='GLB',
                          export_animations=False, export_skins=True, export_yup=True)
ax_rest = (to_rest.to_3x3() @ g).normalized()
nm_rest = (to_rest.to_3x3() @ (R_g @ Rz).to_3x3() @ Vector((0.0, -1.0, 0.0))).normalized()
grip_rest = (to_rest.to_3x3() @ L).normalized()
json.dump({"upright_bone": args.hand.replace("mixamorig:", ""), "upright_axis": [round(c, 6) for c in ax_rest],
           "upright_normal": [round(c, 6) for c in nm_rest],
           "abduct": ({"bone": args.shoulder.replace("mixamorig:", ""), "deg": args.abduct,
                       **({"clear_cm": args.abduct_clear, "max": args.abduct_max} if args.abduct_clear else {})}
                      if (args.abduct or args.abduct_clear) else None),
           "lean": ({"max": args.lean_max, "clips": args.lean_clips.split(","), "grip_skip_cm": args.lean_grip_skip} if args.lean_max else None),
           "grip": {"side": side, "axis": [round(c, 6) for c in grip_rest], "sign": csign, "curl": args.curl}},
          open(os.path.abspath(args.out_rig) + ".json", "w"))
print("PREP staff rest axis", tuple(round(c, 3) for c in ax_rest))
print("PREP_DONE", args.out_rig, args.out_albedo,
      "tris", sum(len(p.vertices) - 2 for p in body.data.polygons), "staff tris", st1)
