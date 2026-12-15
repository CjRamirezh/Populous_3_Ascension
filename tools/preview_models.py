import os, sys, collections, struct, zlib, math
HERE=os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0,HERE)
from popdata import write_png
R=os.path.join(HERE,"..","gamedata","models")+"/"
def read_png(path):
    d=open(path,'rb').read(); pos=8; idat=b""; W=H=ct=0
    while pos<len(d):
        ln=struct.unpack(">I",d[pos:pos+4])[0]; typ=d[pos+4:pos+8]; body=d[pos+8:pos+8+ln]
        if typ==b"IHDR": W,H,_,ct=struct.unpack(">IIBB",body[:10])
        elif typ==b"IDAT": idat+=body
        elif typ==b"IEND": break
        pos+=12+ln
    raw=zlib.decompress(idat); bpp=4 if ct==6 else 3
    stride=W*bpp; out=bytearray(W*H*4); prev=bytearray(stride); p=0
    for y in range(H):
        f=raw[p]; p+=1; line=bytearray(raw[p:p+stride]); p+=stride
        for i in range(stride):
            a=line[i-bpp] if i>=bpp else 0; b=prev[i]; c=prev[i-bpp] if i>=bpp else 0
            if f==1: line[i]=(line[i]+a)&255
            elif f==2: line[i]=(line[i]+b)&255
            elif f==3: line[i]=(line[i]+(a+b)//2)&255
            elif f==4:
                pp=a+b-c; pa,pb,pc=abs(pp-a),abs(pp-b),abs(pp-c)
                pr=a if (pa<=pb and pa<=pc) else (b if pb<=pc else c)
                line[i]=(line[i]+pr)&255
        for x in range(W):
            o=(y*W+x)*4; s=x*bpp
            out[o]=line[s]; out[o+1]=line[s+1]; out[o+2]=line[s+2]; out[o+3]=255
        prev=line
    return W,H,out
TW,TH,TEX=read_png(R+"texpage-0.png")
verts=[];uvs=[];groups=collections.OrderedDict();cur=None
for line in open(R+"models0-0.obj"):
    if line.startswith(("o ","g ")):
        cur=line.split()[1]
        if cur.endswith("_attach"): cur=None; continue
        groups.setdefault(cur,[])
    elif line.startswith("v "): verts.append(tuple(float(x) for x in line.split()[1:4]))
    elif line.startswith("vt "): uvs.append(tuple(float(x) for x in line.split()[1:3]))
    elif line.startswith("f ") and cur:
        groups[cur].append([(int(b.split("/")[0]), int(b.split("/")[1]) if len(b.split("/"))>1 and b.split("/")[1] else 0) for b in line.split()[1:]])
def render(name,S,flip):
    fs=groups.get(name) or []
    pts=[verts[i-1] for f in fs for (i,_) in f]
    if not pts: return None
    xs=[p[0] for p in pts];ys=[p[1] for p in pts];zs=[p[2] for p in pts]
    cx=(min(xs)+max(xs))/2; cz=(min(zs)+max(zs))/2; ybase=min(ys)
    span=max(max(xs)-min(xs),max(zs)-min(zs),max(ys)-min(ys),1)
    buf=bytearray(S*S*4); zb=[-1e9 if flip else 1e9]*(S*S)
    for i in range(S*S): buf[i*4:i*4+4]=bytes((24,24,32,255))
    ang=math.radians(35); el=math.radians(20)
    def proj(p):
        x=(p[0]-cx)/span; y=(p[1]-ybase)/span; z=(p[2]-cz)/span
        X=x*math.cos(ang)-z*math.sin(ang); Z=x*math.sin(ang)+z*math.cos(ang)
        Y=y*math.cos(el)-Z*math.sin(el); D=Z*math.cos(el)+y*math.sin(el)
        return (int(S*0.5+X*S*0.8), int(S*0.84-Y*S*0.8), D)
    for f in fs:
        tri=[(verts[i-1], uvs[t-1] if 0<t<=len(uvs) else (0,0)) for (i,t) in f]
        for k in range(1,len(tri)-1):
            P=[tri[0],tri[k],tri[k+1]]; sc=[proj(p[0]) for p in P]; uv=[p[1] for p in P]
            x0,y0,x1,y1,x2,y2=sc[0][0],sc[0][1],sc[1][0],sc[1][1],sc[2][0],sc[2][1]
            den=(y1-y2)*(x0-x2)+(x2-x1)*(y0-y2)
            if den==0: continue
            for py in range(max(0,min(y0,y1,y2)),min(S-1,max(y0,y1,y2))+1):
                for px in range(max(0,min(x0,x1,x2)),min(S-1,max(x0,x1,x2))+1):
                    l0=((y1-y2)*(px-x2)+(x2-x1)*(py-y2))/den
                    l1=((y2-y0)*(px-x2)+(x0-x2)*(py-y2))/den
                    l2=1-l0-l1
                    if l0<-.002 or l1<-.002 or l2<-.002: continue
                    d=l0*sc[0][2]+l1*sc[1][2]+l2*sc[2][2]; idx=py*S+px
                    if (d<=zb[idx]) if flip else (d>=zb[idx]): continue
                    zb[idx]=d
                    u=l0*uv[0][0]+l1*uv[1][0]+l2*uv[2][0]
                    v=l0*uv[0][1]+l1*uv[1][1]+l2*uv[2][1]
                    o=((int((1-v)*TH)%TH)*TW+(int(u*TW)%TW))*4; q=idx*4
                    buf[q:q+3]=TEX[o:o+3]
    return buf
S=190
names=["obj132","obj133","obj081"]
W=len(names)*S; H=2*S
sheet=bytearray(W*H*4)
for i in range(W*H): sheet[i*4:i*4+4]=bytes((24,24,32,255))
for row,flip in enumerate([False,True]):
    for n,nm in enumerate(names):
        b=render(nm,S,flip)
        if not b: continue
        for y in range(S):
            for x in range(S):
                sheet[((row*S+y)*W+n*S+x)*4:((row*S+y)*W+n*S+x)*4+4]=b[(y*S+x)*4:(y*S+x)*4+4]
write_png("/tmp/depth_ab.png",W,H,sheet)
print("TOP row = current z-test (nearer=smaller D)")
print("BOTTOM row = flipped z-test")
print("columns:", names)
