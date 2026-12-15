#!/usr/bin/env python3
"""Who paints over whom when a person stands at / inside a building: the
engine's depth-bucket PAINTER against z-buffer models of it.

docs/engine/guard-tower.md §6.8. For each building model (objs0-2, tribe 0,
facing 0) and three spot sets — the shaman's hammer spot (the FRONT point,
FUN_00404420), everyone else's (front + typerec[+0x22] at 16 angles,
FUN_0051a2a0 a8 0x17) and the door (FUN_004044b0) — it samples a 64x150-unit
billboard over camera bearings and tilts and asks, per sample, whether a
front-facing triangle covering it paints AFTER the sprite:

  sprite  FUN_0046f080: B = (d + 0x7000 - 300) >> 4
  face    FUN_004718c0: B = ((d0+d1+d2 + 0x15000)*0x55 >> 8) >> 4
                            - (OBJS[+6] + FACS[+0x3a])   (bias only if > 0x3f)
  paint   far bucket first (0x4673f1); a face with B_f < B_s covers him.

and compares that with a z-buffer that pulls the sprite `pull` units toward
the lens (pull 0 = true depth; 300 = the sprite bias alone). Prints the
fraction of samples on which each agrees with the painter. Needs the
extracted game (oldgamefiles/extracted) and tools/x86_oracle.py. ~1 min.
"""
import os, struct, sys, math
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from x86_oracle import Oracle
import pefile
GAME = os.environ.get("POP_GAME", os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "oldgamefiles", "extracted"))
OBJ = os.path.join(GAME, "objects")
names = {n.lower(): n for n in os.listdir(OBJ)}
def rd(n): return open(os.path.join(OBJ, names[n]), "rb").read()
shapes_raw = rd("shapes.dat")
o = Oracle(exe=GAME + "/D3DPopTB.exe", game_dir=GAME)
pe = pefile.PE(GAME + "/D3DPopTB.exe")
def exe_u16(va): return pe.get_word_at_rva(va - pe.OPTIONAL_HEADER.ImageBase)
def s16(b, off): return struct.unpack_from("<h", b, off)[0]

def point(objs_raw, shape, fn):
    o.reset()
    models = o.alloc(0x36 * (shape + 4)); shapes = o.alloc(len(shapes_raw) + 0x30)
    o.uc.mem_write(shapes, shapes_raw)
    o.write(0x895ec1, 4, models); o.write(0x59df3c, 4, shapes)
    o.uc.mem_write(models + shape * 0x36, objs_raw[shape * 0x36:(shape + 1) * 0x36])
    tw = o.alloc(0xc0)
    o.write(tw + 0x2a, 1, 2); o.write(tw + 0x33, 2, shape)
    o.write(tw + 0x26, 2, 0); o.write(tw + 0x7a, 2, 40 * 512); o.write(tw + 0x7c, 2, 40 * 512)
    out = o.alloc(8)
    o.call(fn, tw, out)
    return o.read(out, 2) - 40 * 512, o.read(out + 2, 2) - 40 * 512

def seat0(rec):
    shp = shapes_raw[rec[0x2c] * 0x30: rec[0x2c] * 0x30 + 0x30]
    lx = s16(rec, 0x30) - s16(rec, 0x20); ly = s16(rec, 0x34) - s16(rec, 0x24)
    return lx - (shp[2] - 2) * 256, ly - (shp[3] - 2) * 256

objs = rd("objs0-2.dat"); facs = rd("facs0-2.dat"); pnts = rd("pnts0-2.dat")
TILTS = [1732, 1916]
SW, SH = 64, 150          # sprite rect, model units (256 a cell)

def inside(p, a, b, c):
    def cr(o_, u, v): return (u[0]-o_[0])*(v[1]-o_[1]) - (u[1]-o_[1])*(v[0]-o_[0])
    d1, d2, d3 = cr(a, b, p), cr(b, c, p), cr(c, a, p)
    neg = d1 < 0 or d2 < 0 or d3 < 0; pos = d1 > 0 or d2 > 0 or d3 > 0
    if neg and pos: return None
    den = cr(a, b, c)
    if den == 0: return None
    return (cr(b, c, p) / den, cr(c, a, p) / den, cr(a, b, p) / den)

SAMPLES=[]
def analyse(label, sh, subtype, shaman):
    SAMPLES.clear()
    rec = objs[sh * 0x36:(sh + 1) * 0x36]
    nf = s16(rec, 2); npt = s16(rec, 4); bias6 = struct.unpack_from("<b", rec, 6)[0]
    scale = struct.unpack_from("<i", rec, 12)[0]
    sf, ef, sp, ep = struct.unpack_from("<4I", rec, 16)
    fx_, fy_ = point(objs, sh, 0x404420)
    dx_, dy_ = point(objs, sh, 0x4044b0)
    bx, by = seat0(rec)
    F = ((fx_ - bx) / 2, (fy_ - by) / 2)
    Dp = ((dx_ - bx) / 2, (dy_ - by) / 2)
    verts = []
    for i in range(npt):
        vx, vy, vz = struct.unpack_from("<3h", pnts, (sp - 1 + i) * 6)
        verts.append((vx * scale >> 8, vy * scale >> 8, vz * scale >> 8))
    xs = [v[0] for v in verts]; zs = [v[2] for v in verts]
    tris = []
    for f in range(nf):
        fr = facs[(sf - 1 + f) * 60:(sf + f) * 60]
        n = fr[6]
        if n not in (3, 4): continue
        idx = struct.unpack_from("<4h", fr, 40)
        adj = struct.unpack_from("<b", fr, 0x3a)[0]
        tris.append((adj, (idx[0], idx[1], idx[2])))
        if n == 4: tris.append((adj, (idx[0], idx[2], idx[3])))
    r = exe_u16(0x5a724a + subtype * 0x4c); r = r - 0x10000 if r >= 0x8000 else r
    if shaman == "door":
        spots = [Dp, ((Dp[0]*3+F[0])/4, (Dp[1]*3+F[1])/4)]
    elif shaman:
        spots = [F]
    else:
        spots = [(F[0] + math.sin(a * math.pi / 8) * r / 2, F[1] + math.cos(a * math.pi / 8) * r / 2)
                 for a in range(16)]
    tot = {"engine": 0, "zbuf": 0, "ours": 0, "faithful": 0, "n": 0, "tie": 0}
    agree = {"zbuf": 0, "ours": 0, "faithful": 0}
    views_with_cover = 0; nviews = 0
    for S in spots:
        for p in TILTS:
            th = (2048 - p) * 2 * math.pi / 2048
            for b in range(0, 2048, 128):
                a = b * 2 * math.pi / 2048
                fx, fz = math.sin(a), math.cos(a); rx, rz = math.cos(a), -math.sin(a)
                D = 3000
                def view(v):
                    x, y, z = v
                    al = x * fx + z * fz
                    return (x * rx + z * rz, al * math.sin(th) + y * math.cos(th),
                            al * math.cos(th) - y * math.sin(th) + D)
                def scr(q): return (q[0] / (q[2] + 6500), -q[1] / (q[2] + 6500))
                so = view((S[0], 0, S[1]))
                ds = so[2]
                Bs = int(ds + 0x7000 - 300) >> 4
                ft = []
                for adj, tri in tris:
                    vv = [view(verts[i]) for i in tri]
                    sc = [scr(q) for q in vv]
                    area = (sc[1][0]-sc[0][0])*(sc[2][1]-sc[0][1]) - (sc[2][0]-sc[0][0])*(sc[1][1]-sc[0][1])
                    if area <= 0: continue        # sign per buckets3's check (near wall 73%)
                    Bf = ((int(sum(q[2] for q in vv) + 0x15000) * 0x55) >> 8) >> 4
                    if Bf > 0x3f: Bf -= (bias6 + adj)
                    ft.append((sc, vv, Bf, adj))
                nviews += 1; cov = False
                for i in range(5):
                    for j in range(9):
                        q = (so[0] + (i / 4 - 0.5) * SW, so[1] + (j + 0.5) / 9 * SH, ds)
                        pt = scr(q)
                        e = z = ou = fa = False; tie = False; mw = 1e9
                        for sc, vv, Bf, adj in ft:
                            bc = inside(pt, *sc)
                            if bc is None: continue
                            # perspective: interpolate 1/w
                            iw = [1 / (v[2] + 6500) for v in vv]
                            w = 1 / sum(bc[k] * iw[k] for k in range(3)) - 6500
                            mw = min(mw, w)
                            if Bf < Bs: e = True
                            if Bf == Bs: tie = True
                            if w < ds: z = True
                            if w < ds - 300: ou = True
                            if w - 16 * (bias6 + adj) < ds - 300: fa = True
                        SAMPLES.append((e, ds - mw))
                        tot["n"] += 1
                        tot["engine"] += e; tot["zbuf"] += z; tot["ours"] += ou; tot["faithful"] += fa
                        tot["tie"] += tie and not e
                        agree["zbuf"] += (z == e); agree["ours"] += (ou == e); agree["faithful"] += (fa == e)
                        cov |= e
                views_with_cover += cov
    n = tot["n"]
    print("%-9s sh %3d b6 %2d r %4d F=(%5.0f,%5.0f) D=(%5.0f,%5.0f) bbox x %d..%d z %d..%d | hidden: engine %.2f zbuf %.2f ours %.2f faithful %.2f (ties %.2f) | agree zbuf %.2f ours %.2f faithful %.2f | views covered %.2f"
          % (label, sh, bias6, r, F[0], F[1], Dp[0], Dp[1], min(xs), max(xs), min(zs), max(zs),
             tot["engine"]/n, tot["zbuf"]/n, tot["ours"]/n, tot["faithful"]/n, tot["tie"]/n,
             agree["zbuf"]/n, agree["ours"]/n, agree["faithful"]/n, views_with_cover/nviews))

B = [("hut1", 107, 1), ("hut2", 108, 2), ("hut3", 109, 3), ("tower", 79, 4), ("temple", 95, 5),
     ("spy", 91, 6), ("warrior", 103, 7), ("firew", 99, 8), ("boat", 83, 13), ("balloon", 87, 15)]
import io, contextlib
for lab, sh, st in B:
    for mode in (True, False, "door"):
        with contextlib.redirect_stdout(io.StringIO()):
            analyse(lab, sh, st, mode)
        row=[]
        for pull in (0, 50, 100, 140, 200, 300):
            ag=sum((m > pull) == e for e, m in SAMPLES)/len(SAMPLES)
            row.append("%3d:%.2f" % (pull, ag))
        print("%-8s %-5s" % (lab, {True:"sham",False:"other","door":"door"}[mode]), " ".join(row), " engine-hidden %.2f" % (sum(e for e,_ in SAMPLES)/len(SAMPLES)))
