# BAKE COLOUR CHECK, step 1 (OURS). Samples 30k area-weighted points on the low mesh of a
# lowpoly_bake result and finds, for each, the nearest point of the raw Meshy model: writes
# both UVs. tools/bake_colour_compare.py then reads the colour at each UV from the two
# atlases, so the bake is judged surface point by surface point rather than by atlas mean
# (UV coverage differs, so means differ even for a perfect bake).
#   Blender --background --python tools/blender/bake_colour_pairs.py -- raw.glb low.glb out.npz
#   python3 tools/bake_colour_compare.py raw.glb low.glb out.npz
# dump matched UV pairs (lo sample -> nearest hi surface) : pairs.py -- hi.glb lo.glb out.npz
import bpy,sys,numpy as np,random
from mathutils.bvhtree import BVHTree
hi_p,lo_p,out=sys.argv[-3:]
bpy.ops.wm.read_factory_settings(use_empty=True)
def imp(p):
    bpy.ops.import_scene.gltf(filepath=p)
    return [o for o in bpy.context.scene.objects if o.type=="MESH"][-1]
hi=imp(hi_p); lo=imp(lo_p)
for o in (hi,lo):
    bpy.context.view_layer.objects.active=o
hm=hi.data; lm=lo.data
hm.calc_loop_triangles(); lm.calc_loop_triangles()
bvh=BVHTree.FromObject(hi,bpy.context.evaluated_depsgraph_get())
# hi world matrix may differ from lo's (both imported, same transform presumably)
rng=random.Random(1)
tris=lm.loop_triangles
# area weights
import mathutils
areas=np.array([t.area for t in tris]); areas/=areas.sum()
idx=np.random.default_rng(1).choice(len(tris),size=30000,p=areas)
huv=hm.uv_layers[0].data; luv=lm.uv_layers[0].data
res=[]
for ti in idx:
    t=tris[ti]; a,b=rng.random(),rng.random()
    if a+b>1:a,b=1-a,1-b
    w=(a,b,1-a-b)
    p=sum((lm.vertices[t.vertices[k]].co*w[k] for k in range(3)),mathutils.Vector())
    uvl=sum((luv[t.loops[k]].uv*w[k] for k in range(3)),mathutils.Vector((0,0)))
    loc,nor,fi,dist=bvh.find_nearest(p)
    if loc is None: continue
    ht=hm.loop_triangles[fi]
    # barycentric of loc in hi tri
    v=[hm.vertices[i].co for i in ht.vertices]
    bc=mathutils.geometry.barycentric_transform  # unused
    ww=mathutils.interpolate.poly_3d_calc(v,loc) if hasattr(mathutils,'interpolate') else None
    uvh=sum((huv[ht.loops[k]].uv*ww[k] for k in range(3)),mathutils.Vector((0,0)))
    res.append((uvl.x,uvl.y,uvh.x,uvh.y,dist))
np.savez(out,res=np.array(res))
print("PAIRS_DONE",len(res))
