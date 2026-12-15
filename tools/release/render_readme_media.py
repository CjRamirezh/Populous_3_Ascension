# Render the public README's pictures from OUR Ascension models only (never
# the original's art), on a plain ground, in headless Blender:
#
#   /Applications/Blender.app/Contents/MacOS/Blender -b -P tools/release/render_readme_media.py
#
# Writes media/readme/tribes.jpg and village.jpg (1600x700). The .glb files are
# the game's own (ascension_data/models/); each "tribes" file holds one object
# per tribe (blue, red, yellow, green), picked by name below.
import bpy, math, mathutils, os

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
M = os.path.join(ROOT, "ascension_data", "models") + os.sep
OUT = os.path.join(ROOT, "media", "readme") + os.sep

def load(name, pick):
    before=set(bpy.data.objects)
    bpy.ops.import_scene.gltf(filepath=M+name+".glb")
    new=[o for o in bpy.data.objects if o not in before]
    keep=[o for o in new if o.parent is None and o.name.split('.')[0] in pick] if pick else [o for o in new if o.parent is None]
    for o in new:
        if o.parent is None and o not in keep:
            for c in [o]+list(o.children_recursive): bpy.data.objects.remove(c, do_unlink=True)
    return keep
def names(n):
    bpy.ops.wm.read_factory_settings(use_empty=True); bpy.ops.import_scene.gltf(filepath=M+n+'.glb'); print('##',n,[o.name for o in bpy.data.objects if o.parent is None])

def setup(scene_items, cam_loc, cam_target, out, lens=50):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    sc=bpy.context.scene
    for eng in ("BLENDER_EEVEE_NEXT","BLENDER_EEVEE"):
        try: sc.render.engine=eng; break
        except TypeError: pass
    sc.render.resolution_x, sc.render.resolution_y = 1600, 700
    sc.view_settings.view_transform='Standard'
    w=bpy.data.worlds.new("w"); sc.world=w; w.use_nodes=True
    bg=next(n for n in w.node_tree.nodes if n.type=='BACKGROUND'); bg.inputs[0].default_value=(0.55,0.68,0.85,1); bg.inputs[1].default_value=0.5
    bpy.ops.mesh.primitive_plane_add(size=200)
    g=bpy.context.object; m=bpy.data.materials.new("g"); m.use_nodes=True
    b=next(n for n in m.node_tree.nodes if n.type=='BSDF_PRINCIPLED'); b.inputs['Base Color'].default_value=(0.10,0.16,0.05,1); b.inputs['Roughness'].default_value=1
    g.data.materials.append(m)
    sun=bpy.data.objects.new("sun", bpy.data.lights.new("sun",'SUN')); sc.collection.objects.link(sun)
    sun.data.energy=3.5; sun.rotation_euler=(math.radians(50),0,math.radians(-35))
    for name,pick,x,y,rot in scene_items:
        for o in load(name,pick):
            o.location=(x,y,0)
            # glTF imports in QUATERNION mode, which ignores rotation_euler
            o.rotation_mode="XYZ"; o.rotation_euler[2]=math.radians(rot)
    cam=bpy.data.objects.new("cam", bpy.data.cameras.new("cam")); sc.collection.objects.link(cam); sc.camera=cam
    cam.data.lens=lens; cam.location=cam_loc
    d=mathutils.Vector(cam_target)-mathutils.Vector(cam_loc); cam.rotation_euler=d.to_track_quat('-Z','Y').to_euler()
    sc.render.image_settings.file_format="JPEG"; sc.render.image_settings.quality=86
    sc.render.filepath=OUT+out; bpy.ops.render.render(write_still=True)
# 1: the four tribes' temples
setup([("temple_tribes_meshy",["obj133"],-7.5,0,0),("temple_tribes_meshy",["obj134"],-2.5,0,0),
       ("temple_tribes_meshy",["obj135"],2.5,0,0),("temple_tribes_meshy",["obj136"],7.5,0,0)],
      (0,-19,13),(0,0,0.6),"tribes.jpg",40)
# 2: a village lineup (rot 0 = the model's own facing; the house, the
# warrior hut, the tower and the Vault are built with their doors away from
# -y, so they turn ~180)
setup([("dwelling1_large_tribes_meshy",["obj147"],-6.5,0.5,200),("guardtower_tribes_v2_meshy",["obj117"],-3.4,-0.3,200),
       ("warriorhut_tribes_meshy",["obj141"],0,0.5,200),("boathut_tribes_meshy",["obj121"],3.6,0,0),
       ("monument_vault_meshy",None,7.0,-0.2,200),("trees_meshy",["obj015"],-8.5,3,0),("trees_meshy",["obj067"],9.4,2.5,0),
       ("trees_meshy",["obj014"],-1.8,3.2,0),("trees_meshy",["obj068"],5.2,3.4,0)],
      (0,-18,8.5),(0,0.8,1.3),"village.jpg",36)
