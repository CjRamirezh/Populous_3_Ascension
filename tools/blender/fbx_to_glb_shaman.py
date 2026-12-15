"""Convert a Meshy web-rigged FBX (shaman or staff) into the GLB layout the shaman scripts expect.

  blender -b --factory-startup --python tools/blender/fbx_to_glb_shaman.py -- \
      <in.fbx> <albedo.png> <out.glb> [--keep-action]

tools/blender/retarget_shamans.sh and bake_tribal_shaman.sh read
ascension/meshy/shamans_v1/shaman_<tribe>.glb and staff_<tribe>.glb (the first Meshy GLB
downloads); Meshy now serves the same assets as FBX plus loose PNGs
(shamans_v1/src/<tribe>/, src/staff_<tribe>/). tools/blender/shamans_from_fbx.sh runs this
over all of them.

* The rig (mixamorig: bones), mesh and skin come through untouched; the armature object's
  FBX-import tilt (90 deg about X) and any scale are baked into the bones and mesh so the
  armature object is the identity, as a glTF import leaves it.
* The material is rebuilt as one Principled BSDF fed by the albedo PNG, which is embedded in
  the GLB (the FBX only names a texture file that is not in the download under that name).
* A shaman's bundled walk/run action is dropped (the retarget supplies every clip); a staff
  has none. --keep-action keeps it.
"""
import bpy, sys, os

argv = sys.argv[sys.argv.index("--") + 1:]
keep_action = "--keep-action" in argv
src, albedo, out = [a for a in argv if not a.startswith("--")][:3]

bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.fbx(filepath=os.path.abspath(src), use_anim=True)

if not keep_action:
    for o in bpy.data.objects:
        if o.animation_data:
            o.animation_data_clear()
    for a in list(bpy.data.actions):
        bpy.data.actions.remove(a)

# bake the object transforms of armature + meshes (the importer's 90 deg X tilt, unit scale)
bpy.ops.object.select_all(action='DESELECT')
for o in bpy.data.objects:
    o.select_set(True)
bpy.context.view_layer.objects.active = bpy.data.objects[0]
bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)

img = bpy.data.images.load(os.path.abspath(albedo))
img.pack()
for o in bpy.data.objects:
    if o.type != 'MESH':
        continue
    for m in list(o.data.materials):
        o.data.materials.pop(index=0)
    mat = bpy.data.materials.new("BakedMaterial")
    mat.use_nodes = True
    nt = mat.node_tree
    bs = next(n for n in nt.nodes if n.type == 'BSDF_PRINCIPLED')
    tn = nt.nodes.new('ShaderNodeTexImage')
    tn.image = img
    nt.links.new(tn.outputs['Color'], bs.inputs['Base Color'])
    o.data.materials.append(mat)

bpy.ops.export_scene.gltf(filepath=os.path.abspath(out), export_format='GLB',
                          export_image_format='AUTO', export_animations=keep_action,
                          export_skins=True, export_yup=True)
for o in bpy.data.objects:
    print("CONV", o.type, o.name, len(o.data.vertices) if o.type == 'MESH' else '')
print("FBX2GLB_DONE", out)
