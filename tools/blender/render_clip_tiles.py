"""Render sample frames of every action of a rigged GLB as small PNG tiles, for a
contact sheet (tools/blender/compose_clip_sheet.py lays them out).

Blender workbench, textured, studio light, an orthographic 3/4 view from the
character's front-left (the rigs face Blender -Y) that FOLLOWS the hips, so a
walk stays in frame. Root motion is therefore invisible; foot sliding is not
judged from stills (retarget_unit_clips.py prints a planted-foot slide metric).

  Blender -b --factory-startup --python tools/blender/render_clip_tiles.py -- \
     --glb unit.glb --tiles DIR [--extra-rig-actions walk.glb=Walk run.glb=Run clips_a.glb ...] \
     [--frames 4] [--size 200x260]

--extra-rig-actions imports the listed files' actions onto the main file's
armature (the API brave's clips live in separate files; names after `=` rename
a file's single action). Writes DIR/<ci>_<action>_<k>.png and DIR/manifest.json.
"""
import bpy, sys, os, math, json, argparse
from mathutils import Vector

argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
ap = argparse.ArgumentParser()
ap.add_argument("--glb", required=True)
ap.add_argument("--tiles", required=True)
ap.add_argument("--extra-rig-actions", nargs="*", default=[])
ap.add_argument("--frames", type=int, default=4)
ap.add_argument("--size", default="200x260")
ap.add_argument("--only", default="", help="comma list of action-name substrings")
args = ap.parse_args(argv)
W, H = (int(x) for x in args.size.split("x"))
os.makedirs(args.tiles, exist_ok=True)

bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=args.glb)
arm = next(o for o in bpy.data.objects if o.type == 'ARMATURE')
meshes = [o for o in bpy.data.objects if o.type == 'MESH']
main = max(meshes, key=lambda m: len(m.data.vertices))
for m in meshes:
    if m != main:
        bpy.data.objects.remove(m, do_unlink=True)
scene = bpy.context.scene
scene.render.fps = 24
base_actions = set(bpy.data.actions)

for spec in args.extra_rig_actions:
    path, _, rename = spec.partition("=")
    before_a = set(bpy.data.actions)
    before_o = set(bpy.data.objects)
    bpy.ops.import_scene.gltf(filepath=path)
    new = [a for a in bpy.data.actions if a not in before_a]
    for o in set(bpy.data.objects) - before_o:
        bpy.data.objects.remove(o, do_unlink=True)
    for a in new:
        a.use_fake_user = True
        if rename:
            a.name = rename
actions = sorted((a for a in bpy.data.actions), key=lambda a: a.name.lower())
if args.only:
    keys = args.only.split(",")
    actions = [a for a in actions if any(k in a.name for k in keys)]

# camera, light, world
cam_d = bpy.data.cameras.new("cam")
cam_d.type = 'ORTHO'
cam_d.ortho_scale = 2.3
cam = bpy.data.objects.new("cam", cam_d)
scene.collection.objects.link(cam)
scene.camera = cam
scene.render.resolution_x, scene.render.resolution_y = W, H
scene.render.engine = 'BLENDER_WORKBENCH'
scene.display.shading.light = 'STUDIO'
scene.display.shading.color_type = 'TEXTURE'
scene.display.shading.show_shadows = False
scene.display.shading.show_cavity = False
scene.render.film_transparent = False
w = bpy.data.worlds.new("w")
w.color = (0.22, 0.24, 0.28)
scene.world = w
scene.render.image_settings.file_format = 'PNG'

# ground marker: a flat dark disc so feet height reads
bpy.ops.mesh.primitive_circle_add(vertices=48, radius=0.6, fill_type='NGON', location=(0, 0, 0))
ground = bpy.context.active_object
ground.name = "ground"

view_dir = Vector((1.1, -2.2, 0.9)).normalized()
rot = (-view_dir).to_track_quat('-Z', 'Y')
cam.rotation_mode = 'QUATERNION'
cam.rotation_quaternion = rot


def assign(action):
    ad = arm.animation_data or arm.animation_data_create()
    ad.action = action
    if hasattr(ad, "action_slot") and action is not None and len(action.slots) > 0:
        ad.action_slot = action.slots[0]


manifest = []
for ci, act in enumerate(actions):
    assign(act)
    f0, f1 = act.frame_range
    for k in range(args.frames):
        t = f0 + (f1 - f0) * k / (args.frames - 1)
        fl = math.floor(t)
        scene.frame_set(fl, subframe=t - fl)
        hips = None
        for pb in arm.pose.bones:
            if pb.name.endswith("Hips"):
                hips = arm.matrix_world @ pb.head
                break
        c = Vector((hips.x, hips.y, 0.85))
        cam.location = c + view_dir * 6.0
        ground.location = (hips.x, hips.y, 0.0)
        scene.render.filepath = os.path.join(args.tiles, "%02d_%s_%d.png" % (ci, act.name, k))
        bpy.ops.render.render(write_still=True)
    manifest.append(act.name)
json.dump({"actions": manifest, "frames": args.frames, "size": [W, H]},
          open(os.path.join(args.tiles, "manifest.json"), "w"))
print("TILES_DONE", len(manifest))
