# BAKE COLOUR CHECK, step 2 (OURS): see tools/blender/bake_colour_pairs.py.
import json,struct,io,sys,numpy as np
from PIL import Image
def tex(f,which=0):
    d=open(f,'rb').read(); n=struct.unpack('<I',d[12:16])[0]
    j=json.loads(d[20:20+n]); off=20+n+8
    ti=j['materials'][0]['pbrMetallicRoughness']['baseColorTexture']['index']
    bv=j['bufferViews'][j['images'][j['textures'][ti]['source']]['bufferView']]; s=bv.get('byteOffset',0)
    return np.asarray(Image.open(io.BytesIO(d[off+s:off+s+bv['byteLength']])).convert('RGB')).astype(float)
def samp(t,uv):
    h,w=t.shape[:2]; x=np.clip((uv[:,0]*w).astype(int),0,w-1); y=np.clip(((1-uv[:,1])*h).astype(int),0,h-1)  # glTF v flipped vs blender
    return t[y,x]
hi,lo,npz=sys.argv[1:4]
r=np.load(npz)['res']; T1=tex(hi); T2=tex(lo)
a=samp(T1,r[:,2:4]); b=samp(T2,r[:,0:2])
print("n",len(r),"median dist",np.median(r[:,4]))
print("raw (via hi uv) mean",a.mean(0).round(1)," baked (via lo uv) mean",b.mean(0).round(1), "ratio",(b.mean(0)/a.mean(0)).round(3))
def sat(x): mx=x.max(1);mn=x.min(1);return ((mx-mn)/np.maximum(mx,1)).mean().round(3)
print("sat raw",sat(a),"baked",sat(b))
