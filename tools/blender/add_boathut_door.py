# ASCENSION: add the land-side DOOR and a plank FLOOR to a Meshy boat hut that
# came without them (boathut_green_v2: Meshy kept omitting the door, and the
# model had no floor, open from the bay to the roof). Our own asset, exempt
# from CLAUDE.md rule 3. The door slab sits on the +Y (land) wall and the floor
# is traced from rays out of the hut centre, so the numbers below are measured
# on boathut_green_v2_3d.glb. Run (Blender 5.0.1):
#
#   Blender -b --python tools/blender/add_boathut_door.py -- \
#     ascension/meshy/boathut_green_v2/boathut_green_v2_3d.glb \
#     ascension/meshy/boathut_green_v2/door_tex.png \
#     ascension/meshy/boathut_green_v2/floor_tex.png \
#     ascension/meshy/boathut_green_v2/boathut_green_v2_door.glb
import bpy, sys, math, bmesh
from mathutils import Vector
a=sys.argv[sys.argv.index('--')+1:]
glb, door_png, floor_png, out = a[:4]
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=glb)
ob=[o for o in bpy.context.scene.objects if o.type=='MESH'][0]
sc=bpy.context.scene; dg=bpy.context.evaluated_depsgraph_get()
def mat(name, png):
    m=bpy.data.materials.new(name); m.use_nodes=True
    bs=next(n for n in m.node_tree.nodes if n.type=='BSDF_PRINCIPLED')
    t=m.node_tree.nodes.new('ShaderNodeTexImage'); t.image=bpy.data.images.load(png)
    m.node_tree.links.new(t.outputs[0], bs.inputs['Base Color'])
    bs.inputs['Roughness'].default_value=0.9
    return m
# floor outline: rays out from the hut centre just above the ground
C=Vector((0,0.15,-0.46)); ring=[]
for i in range(48):
    t=2*math.pi*i/48; d=Vector((math.cos(t),math.sin(t),0))
    r=sc.ray_cast(dg,C,d,distance=0.9)
    ring.append(min(r[1].xy.__sub__(C.xy).length*0.97 if r[0] else 0.6, 0.66))
bm=bmesh.new(); uv=bm.loops.layers.uv.new('UVMap')
vs=[bm.verts.new((C.x+ring[i]*math.cos(2*math.pi*i/48), C.y+ring[i]*math.sin(2*math.pi*i/48), -0.465)) for i in range(48)]
f=bm.faces.new(vs)
for l in f.loops: l[uv].uv=(l.vert.co.x*3.0, l.vert.co.y*6.0)
fm=bpy.data.meshes.new('floor'); bm.to_mesh(fm); bm.free()
floor=bpy.data.objects.new('floor',fm); sc.collection.objects.link(floor); fm.materials.append(mat('floor',floor_png))
# door: a thin plank slab on the land-side wall (+Y), concept art on its face
W,Z0,Z1,YF,YB=0.135,-0.49,-0.105,0.862,0.83
bm=bmesh.new(); uv=bm.loops.layers.uv.new('UVMap')
P=lambda x,y,z: bm.verts.new((x,y,z))
c=[P(x,y,z) for y in (YB,YF) for z in (Z0,Z1) for x in (-W,W)]
quads=[(4,5,7,6),(1,0,2,3),(0,4,6,2),(5,1,3,7),(6,7,3,2),(0,1,5,4)]
for q in quads:
    f=bm.faces.new([c[i] for i in q])
    for l in f.loops:
        v=l.vert.co
        # front face reads the art mirrored? +Y face is viewed from +Y, so screen-right is -X
        l[uv].uv=((W-v.x)/(2*W), (v.z-Z0)/(Z1-Z0)) if q==quads[0] else (0.5,0.5)
bm.normal_update()
dm=bpy.data.meshes.new('door'); bm.to_mesh(dm); bm.free()
door=bpy.data.objects.new('door',dm); sc.collection.objects.link(door); dm.materials.append(mat('door',door_png))
for o in bpy.data.objects: o.select_set(o in (ob,floor,door))
bpy.context.view_layer.objects.active=ob
bpy.ops.object.join()
print('RING', [round(r,2) for r in ring])
bpy.ops.export_scene.gltf(filepath=out, export_format='GLB', use_selection=True)
