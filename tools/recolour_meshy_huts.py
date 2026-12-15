#!/usr/bin/env python3
"""Per-model colour match for the per-tribe Meshy huts (OURS; docs/ascension/README.md
"Hut colours, per model").

Every Meshy hut model (guard tower, spy hut, temple, firewarrior hut, warrior hut,
boat house, balloon hut, the 36 dwellings: 64 nodes obj117..obj180) is pulled toward
the colours of ITS OWN original model: the original's thatch, wall and fence tiles
(the atlas texels its faces sample, area weighted, from gamedata/models/models0-0.obj
and texpage-0.png) are the targets, so 1.02's variety by tribe and design survives
(blue's lighter thatch, yellow and green darker, the three designs' walls at L 32 / 37 / 44).

Method: class masks come from the model's own UV raster (roof = faces with normal.y > 0.4
above 35% of the height; wall = near-vertical faces inside the roof footprint x 1.08;
fence = the same outside it). Per class, the CURRENT LCh median of the albedo in
CIELAB (D65) is measured and a shift is applied that lands it on the target:
L' = L + dL, C' = C * k, h' = h + dh (dL, k and dh capped per class), blended in
over L 8..18 so near-black stays black. Texels with blue above red and green by
0.04 (the tribe panel, glyph discs, dyed roof bands) are never touched. Because
the shift is computed from the glb's current medians, a second run changes
(almost) nothing, and it is safe after any refit.

Models whose original has no tile of a class (no fence on the towers, spy huts,
firewarrior huts) keep that class as it is.

    python3 tools/recolour_meshy_huts.py [--dry] [set_name ...]

Order after a refit (fit_meshy_tribes.py ...): this script, then the doorway edit
(tools/blender/edit_meshy_hut_doors.py), then tools/blender/measure_anchors.py.
"""
import io, os, sys, glob, json, re
import numpy as np
from PIL import Image
from pygltflib import GLTF2

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
MODELS = os.path.join(ROOT, "ascension_data/models")
OBJ = os.path.join(ROOT, "gamedata/models/models0-0.obj")
ATLAS = os.path.join(ROOT, "gamedata/models/texpage-0.png")
R = 2048
# per-class caps on the fitted shift (boat and balloon huts: tighter, big
# lightness moves turn their dark posts olive)
CAPS = {"default": dict(dL=18.0, kmin=0.4, kmax=2.0, dh=35.0)}
CAPS_SET = {"boathut_tribes": dict(dL=6.0, kmin=0.7, kmax=1.4, dh=15.0),
            "balloonhut_tribes": dict(dL=6.0, kmin=0.7, kmax=1.4, dh=15.0)}

_M = np.array([[0.4124564, 0.3575761, 0.1804375], [0.2126729, 0.7151522, 0.0721750],
               [0.0193339, 0.1191920, 0.9503041]])
_WP = np.array([0.95047, 1.0, 1.08883])


def _s2l(c):
    c = np.asarray(c, float) / 255
    return np.where(c <= 0.04045, c / 12.92, ((c + 0.055) / 1.055) ** 2.4)


def _l2s(c):
    c = np.clip(c, 0, 1)
    return np.where(c <= 0.0031308, c * 12.92, 1.055 * c ** (1 / 2.4) - 0.055) * 255


def to_lab(rgb):
    x = (_s2l(rgb) @ _M.T) / _WP
    f = np.where(x > 216 / 24389, np.cbrt(x), (24389 / 27 * x + 16) / 116)
    return np.stack([116 * f[..., 1] - 16, 500 * (f[..., 0] - f[..., 1]), 200 * (f[..., 1] - f[..., 2])], -1)


def to_rgb(L):
    fy = (L[..., 0] + 16) / 116
    f = np.stack([fy + L[..., 1] / 500, fy, fy - L[..., 2] / 200], -1)
    x = np.where(f ** 3 > 216 / 24389, f ** 3, (116 * f - 16) / (24389 / 27)) * _WP
    return _l2s(x @ np.linalg.inv(_M).T)


# ---------------------------------------------------------------- the originals
def parse_obj():
    V, VT, objs, cur = [], [], {}, None
    for ln in open(OBJ):
        p = ln.split()
        if not p:
            continue
        if p[0] == "o":
            cur = p[1]; objs[cur] = []
        elif p[0] == "v":
            V.append(tuple(map(float, p[1:4])))
        elif p[0] == "vt":
            VT.append((float(p[1]), float(p[2])))
        elif p[0] == "f" and cur:
            objs[cur].append([tuple(int(x) if x else 0 for x in t.split("/")[:2]) for t in p[1:]])
    return np.array(V), VT, objs


def _wmedian(vals, w):
    o = np.argsort(vals); c = np.cumsum(w[o])
    return vals[o][np.searchsorted(c, c[-1] / 2)]


def original_targets(k, V, VT, objs, atlas):
    """{class: Lab median or None} of original objK's thatch / wall / fence faces."""
    fs = objs["obj%03d" % k]
    pts = np.array([V[i[0] - 1] for f in fs for i in f]); cen = pts.mean(0); ymax = pts[:, 1].max()
    info = []
    for f in fs:
        vs = np.array([V[i[0] - 1] for i in f])
        n = np.cross(vs[1] - vs[0], vs[2] - vs[0]); a = np.linalg.norm(n) / 2
        if a == 0:
            continue
        n = n / np.linalg.norm(n); c = vs.mean(0)
        if n @ (c - cen) < 0:
            n = -n
        info.append((f, n, c, a))
    roofm = [(n[1] > 0.4 and c[1] > 0.35 * ymax) for f, n, c, a in info]
    rv = np.array([V[i[0] - 1] for (f, n, c, a), r in zip(info, roofm) if r for i in f]) if any(roofm) else None
    rx = np.percentile(np.abs(rv[:, 0] - cen[0]), 97) if rv is not None else 1e9
    rz = np.percentile(np.abs(rv[:, 2] - cen[2]), 97) if rv is not None else 1e9
    pools = {"thatch": [], "wall": [], "fence": []}
    for (f, n, c, a), r in zip(info, roofm):
        uv = np.array([VT[i[1] - 1] for i in f])
        x0, x1 = uv[:, 0].min() * 272, uv[:, 0].max() * 272
        y0, y1 = (1 - uv[:, 1].max()) * 1088, (1 - uv[:, 1].min()) * 1088
        X0, Y0 = int(x0), int(y0)
        X1 = min(max(X0 + 1, int(np.ceil(x1))), X0 + 34); Y1 = min(max(Y0 + 1, int(np.ceil(y1))), Y0 + 34)
        p = atlas[Y0:Y1, X0:X1].reshape(-1, 4); t = p[p[:, 3] > 0][:, :3]
        if len(t) == 0:
            continue
        w = np.full(len(t), a / len(t))
        if r:
            cl = "thatch"
        elif abs(n[1]) < 0.35 and c[1] > 0.04 * ymax:
            cl = "wall" if (abs(c[0] - cen[0]) <= rx * 1.08 and abs(c[2] - cen[2]) <= rz * 1.08) else "fence"
        else:
            continue
        pools[cl].append((t, w))
    out = {}
    for cl, p in pools.items():
        if not p:
            out[cl] = None; continue
        t = np.concatenate([x[0] for x in p]); w = np.concatenate([x[1] for x in p]); L = to_lab(t)
        keep = (L[:, 0] > 12) & ~((t[:, 2] - np.maximum(t[:, 0], t[:, 1])) / 255 > 0.04)
        if keep.sum() < 20:
            out[cl] = None; continue
        out[cl] = np.array([_wmedian(L[keep][:, i], w[keep]) for i in range(3)])
    return out


# ---------------------------------------------------------------- the Meshy model
def accessor(g, blob, i):
    CT = {5120: np.int8, 5121: np.uint8, 5122: np.int16, 5123: np.uint16, 5125: np.uint32, 5126: np.float32}
    NC = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4}
    a = g.accessors[i]; bv = g.bufferViews[a.bufferView]
    dt = np.dtype(CT[a.componentType]); n = NC[a.type]
    stride = bv.byteStride or dt.itemsize * n; off = (bv.byteOffset or 0) + (a.byteOffset or 0)
    if stride == dt.itemsize * n:
        return np.frombuffer(blob, dt, a.count * n, off).reshape(a.count, n)
    return np.stack([np.frombuffer(blob, dt, n, off + k * stride) for k in range(a.count)])


def node_geometry(g, blob, node):
    p = g.meshes[node.mesh].primitives[0]
    pos = accessor(g, blob, p.attributes.POSITION).astype(float)
    uv = accessor(g, blob, p.attributes.TEXCOORD_0).astype(float)
    nor = accessor(g, blob, p.attributes.NORMAL).astype(float)
    idx = accessor(g, blob, p.indices).reshape(-1, 3).astype(int)
    return pos, uv, nor, idx, g.materials[p.material]


def class_raster(pos, uv, nor, idx, yard=False):
    """uint8 R x R: 1 thatch, 2 wall, 3 fence, 0 other (the audit's classifier).
    yard=True (the dwellings, whose picket yard stands in the same box as the hut):
    the roof footprint is read only from roof faces inside the central 62% of the
    box, so the fence's own up-facing rails do not widen it, and every non-flat
    face outside the footprint is fence."""
    ymax = pos[:, 1].max()
    tn = nor[idx].mean(1); tn /= np.linalg.norm(tn, axis=1, keepdims=True) + 1e-9
    ctr = pos[idx].mean(1)
    roofm = (tn[:, 1] > 0.4) & (ctr[:, 1] > 0.35 * ymax)
    if yard:
        bx, bz = np.abs(pos[:, 0]).max(), np.abs(pos[:, 2]).max()
        roofm &= (np.abs(ctr[:, 0]) < 0.62 * bx) & (np.abs(ctr[:, 2]) < 0.62 * bz)
    if roofm.sum() > 20:
        rp = pos[idx[roofm]].reshape(-1, 3)
        rx = np.percentile(np.abs(rp[:, 0]), 97); rz = np.percentile(np.abs(rp[:, 2]), 97)
    else:
        rx = rz = 1e9
    inner = (np.abs(ctr[:, 0]) <= rx * 1.08) & (np.abs(ctr[:, 2]) <= rz * 1.08)
    cls = np.zeros(len(idx), np.uint8); cls[roofm] = 1
    wall = (np.abs(tn[:, 1]) < 0.35) & (ctr[:, 1] > 0.04 * ymax) & (~roofm)
    cls[wall & inner] = 2; cls[wall & ~inner] = 3
    if yard:
        rest = (~roofm) & (np.abs(tn[:, 1]) < 0.8) & (ctr[:, 1] > 0.04 * ymax) & ~inner
        cls[rest] = 3
    pri = {3: 1, 2: 2, 1: 3, 0: 0}
    order = np.argsort([pri[c] for c in cls], kind="stable")
    out = np.zeros((R, R), np.uint8)
    U = uv * R
    for t in order:
        c = cls[t]
        if c == 0:
            continue
        a, b, d = U[idx[t]]
        x0 = int(max(0, np.floor(min(a[0], b[0], d[0])))); x1 = int(min(R - 1, np.ceil(max(a[0], b[0], d[0]))))
        y0 = int(max(0, np.floor(min(a[1], b[1], d[1])))); y1 = int(min(R - 1, np.ceil(max(a[1], b[1], d[1]))))
        if x1 < x0 or y1 < y0 or (x1 - x0) > 400 or (y1 - y0) > 400:
            continue
        xs, ys = np.meshgrid(np.arange(x0, x1 + 1) + .5, np.arange(y0, y1 + 1) + .5)
        den = (b[1] - d[1]) * (a[0] - d[0]) + (d[0] - b[0]) * (a[1] - d[1])
        if abs(den) < 1e-9:
            continue
        l1 = ((b[1] - d[1]) * (xs - d[0]) + (d[0] - b[0]) * (ys - d[1])) / den
        l2 = ((d[1] - a[1]) * (xs - d[0]) + (a[0] - d[0]) * (ys - d[1])) / den
        out[y0:y1 + 1, x0:x1 + 1][(l1 >= -.02) & (l2 >= -.02) & (1 - l1 - l2 >= -.02)] = c
    return out


def lch(L):
    return np.stack([L[..., 0], np.hypot(L[..., 1], L[..., 2]), np.degrees(np.arctan2(L[..., 2], L[..., 1]))], -1)


def unlch(C):
    h = np.radians(C[..., 2])
    return np.stack([C[..., 0], C[..., 1] * np.cos(h), C[..., 1] * np.sin(h)], -1)


def usable(A, labm, c):
    s = A / 255
    panel = (s[..., 2] - np.maximum(s[..., 0], s[..., 1])) > 0.04
    return (labm == c) & ~panel


def shift_params(med, target, caps):
    a, t = lch(med), lch(target)
    dh = ((t[2] - a[2] + 180) % 360) - 180
    return dict(dL=float(np.clip(t[0] - a[0], -caps["dL"], caps["dL"])),
                k=float(np.clip(t[1] / max(a[1], 1e-3), caps["kmin"], caps["kmax"])),
                dh=float(np.clip(dh, -caps["dh"], caps["dh"])))


def apply_shift(A, m, p):
    L = to_lab(A[m]); w = np.clip((L[:, 0] - 8) / 10, 0, 1)[:, None]
    C = lch(L); C2 = C.copy()
    C2[:, 0] += p["dL"]; C2[:, 1] *= p["k"]; C2[:, 2] += p["dh"]
    L2 = unlch(C2); L2 = L * (1 - w) + L2 * w; L2[:, 0] = np.clip(L2[:, 0], 0, 100)
    out = A.copy(); out[m] = np.clip(to_rgb(L2), 0, 255)
    return out


def median_lab(A, m):
    L = to_lab(A[m]); L = L[L[:, 0] >= 12]
    return np.median(L, 0) if len(L) >= 500 else None


# ---------------------------------------------------------------- glb rewrite
def replace_images(g, blob, new):
    """new: {image index: jpeg bytes}. Rebuilds the binary blob."""
    chunks = []; pos = 0
    imgviews = {g.images[i].bufferView: b for i, b in new.items()}
    for vi, bv in enumerate(g.bufferViews):
        o = bv.byteOffset or 0
        data = imgviews.get(vi, blob[o:o + bv.byteLength])
        pad = (-pos) % 4
        chunks.append(b"\0" * pad); pos += pad
        bv.byteOffset = pos; bv.byteLength = len(data)
        chunks.append(data); pos += len(data)
    pad = (-pos) % 4
    chunks.append(b"\0" * pad); pos += pad
    blob2 = b"".join(chunks)
    g.buffers[0].byteLength = len(blob2)
    g.set_binary_blob(blob2)


def process(path, V, VT, objs, atlas, dry, report):
    setname = os.path.basename(path)[:-len("_meshy.glb")]
    caps = CAPS_SET.get(setname, CAPS["default"])
    g = GLTF2().load(path); blob = g.binary_blob(); new = {}
    for node in g.nodes:
        if node.mesh is None or not re.fullmatch(r"obj\d+", node.name or ""):
            continue
        k = int(node.name[3:])
        pos, uv, nor, idx, mat = node_geometry(g, blob, node)
        ti = mat.pbrMetallicRoughness.baseColorTexture
        ii = g.textures[ti.index].source; bv = g.bufferViews[g.images[ii].bufferView]
        o = bv.byteOffset or 0
        img = Image.open(io.BytesIO(blob[o:o + bv.byteLength])).convert("RGB")
        A = np.asarray(img.resize((R, R), Image.LANCZOS) if img.size != (R, R) else img, float)
        labm = class_raster(pos, uv, nor, idx, yard=setname.startswith("dwelling"))
        tgt = original_targets(k, V, VT, objs, atlas)
        row = {"model": node.name, "set": setname}
        B = A
        for cl, c in (("thatch", 1), ("wall", 2), ("fence", 3)):
            m = usable(A, labm, c); med = median_lab(A, m) if m.sum() >= 500 else None
            if med is None or tgt[cl] is None:
                row[cl] = None; continue
            p = shift_params(med, tgt[cl], caps)
            B = apply_shift(B, usable(B, labm, c), p)
            after = median_lab(B, usable(B, labm, c))
            row[cl] = dict(before=med.round(1).tolist(), target=tgt[cl].round(1).tolist(),
                           after=after.round(1).tolist(), params={q: round(v, 3) for q, v in p.items()})
        report.append(row)
        print(node.name, setname, {c: (None if row[c] is None else (row[c]["before"], row[c]["target"], row[c]["after"]))
                                  for c in ("thatch", "wall", "fence")}, flush=True)
        buf = io.BytesIO(); Image.fromarray(np.clip(B, 0, 255).astype(np.uint8)).save(buf, "JPEG", quality=80)
        new[ii] = buf.getvalue()
    if not dry and new:
        replace_images(g, blob, new)
        g.save(path)


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    dry = "--dry" in sys.argv
    V, VT, objs = parse_obj(); atlas = np.array(Image.open(ATLAS).convert("RGBA"), float)
    files = sorted(glob.glob(os.path.join(MODELS, "*_tribes_meshy.glb")))
    report = []
    for f in files:
        if args and os.path.basename(f)[:-len("_meshy.glb")] not in args:
            continue
        process(f, V, VT, objs, atlas, dry, report)
    out = os.environ.get("RECOLOUR_REPORT")
    if out:
        json.dump(report, open(out, "w"), indent=1)


if __name__ == "__main__":
    main()
