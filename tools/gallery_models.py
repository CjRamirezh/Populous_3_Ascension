"""Gallery: every decoded model, as a .glb plus a rendered preview.

Input is the converted gamedata/models/models0-<w>.obj (decoded from
objects/{pnts,objs,facs}0-<w>.dat by tools/convert_models.py), its
_scales.json and texpage-0.png. Output, per world w and object NNN:

    models/world<w>/objNNN.glb   geometry + textures, ready for Blender
    models/world<w>/objNNN.png   a 192px preview (same triangles as the glb)
    models/world<w>_sheet.png    the labelled per-world sheet

Geometry is exactly what render/ModelLoader.gd hands Godot:
  * centred on x/z, base at y = 0, scaled by OBJS Scale / 65536 so one unit
    is one grid CELL (the engine's `p * scale >> 8` at 256 units/cell);
  * MIRRORED in x with the winding reversed (ModelLoader._mirror and
    _surface: the engine's model transform is a reflection in our world
    frame, docs/formats/models.md "Model orientation");
  * the same material split: textured / fullbright / keyed / keyed+shaded /
    animated-block / flat-fill / untextured.  `pop_pick` faces (mode 0, never
    drawn by the engine, only mouse-picked) are left out, as in the game.
Faces are exported double-sided: the source data's winding is not
consistently outward (ModelLoader has to force normals outward for the same
reason), so a one-sided glb would show holes in some viewers.

Each glb embeds only the texture tiles that object uses (a few KB, not the
whole 165 KB page); the atlas is the 34 px-cell page of texpage-0 (BL320-0
with pal0-0), so colours are world 0's palette in every world - re-theming
is a palette swap (docs/formats/models.md "Textures").

The preview rasteriser is the verification tool here, and it has been wrong
before (CLAUDE.md: an inverted z-test showed model interiors).  selftest()
re-checks its visibility against an independent brute-force ray cast on
sample pixels and the build prints the agreement.
"""
import collections
import json
import math
import os
import struct

import numpy as np
from PIL import Image

from gallery_lib import draw_label, sheet, text_w, ImageDraw

MODELS = "models"
CELL_PX = 34            # 32x32 tile + 1 px wrapped gutter (convert_models.Atlas)
ATLAS_COLS, ATLAS_ROWS = 8, 32

# --- parsing ---------------------------------------------------------------------


def parse_mtl(path):
    mats = {}
    cur = None
    for line in open(path):
        t = line.split()
        if not t:
            continue
        if t[0] == "newmtl":
            cur = mats.setdefault(t[1], {})
        elif cur is not None and t[0] == "Kd":
            cur["Kd"] = tuple(float(x) for x in t[1:4])
    return mats


def parse_obj(path):
    """-> verts[(x,y,z)], uvs[(u,v)], objects{name: [(material, [(vi,ti)..])]}
    (indices 1-based as in the file)."""
    verts, uvs = [], []
    objs = collections.OrderedDict()
    cur = None
    mat = None
    for line in open(path):
        if line.startswith("v "):
            p = line.split()
            verts.append((float(p[1]), float(p[2]), float(p[3])))
        elif line.startswith("vt "):
            p = line.split()
            uvs.append((float(p[1]), float(p[2])))
        elif line.startswith(("o ", "g ")):
            cur = line.split()[1]
            objs.setdefault(cur, [])
        elif line.startswith("usemtl "):
            mat = line.split()[1]
        elif line.startswith("f ") and cur is not None:
            face = []
            for b in line.split()[1:]:
                q = b.split("/")
                face.append((int(q[0]), int(q[1]) if len(q) > 1 and q[1] else 0))
            objs[cur].append((mat, face))
    return verts, uvs, objs


def model_names(gd):
    ids = json.load(open(os.path.join(gd, "model_ids.json")))
    names = {}
    for b in ids.get("buildings", []):
        names.setdefault(b["shape"], b["name"])
    for s in ids.get("scenery", []):
        names.setdefault(s["model"], s["name"])
    for v in ids.get("vehicles", []):
        names.setdefault(v["model"], v["name"])
    return names


# --- geometry ----------------------------------------------------------------------


def srgb_to_linear(c):
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


def kind_of(mat):
    if mat == "pop_untextured":
        return "flat"
    if mat.startswith("pop_fill_"):
        return "fill"
    if mat.startswith("pop_anim_"):
        return "anim"
    return {"pop_textured": "tex", "pop_fullbright": "lit",
            "pop_keyed": "keyed", "pop_keyed_shaded": "keyed"}.get(mat, "tex")


class Model:
    """One object, triangulated, mirrored and normalised, split by material."""

    def __init__(self, name, faces, verts, uvs, scale):
        self.name = name
        self.prims = collections.OrderedDict()   # material -> dict of lists
        used = [verts[v - 1] for m, f in faces if m != "pop_pick" for v, _ in f]
        if not used:
            self.empty = True
            return
        self.empty = False
        xs = [p[0] for p in used]; ys = [p[1] for p in used]
        zs = [p[2] for p in used]
        ox, oy, oz = (min(xs) + max(xs)) / 2, min(ys), (min(zs) + max(zs)) / 2
        k = (scale / 65536.0) if scale and scale > 0 else (1.0 / 256.0)
        self.scale_known = bool(scale and scale > 0)

        def tr(v):
            # mirror in x about the model's own centre (ModelLoader._mirror)
            return (-(v[0] - ox) * k, (v[1] - oy) * k, (v[2] - oz) * k)

        for mat, face in faces:
            if mat == "pop_pick":
                continue
            P = self.prims.setdefault(mat, {"pos": [], "uv": [], "nrm": [],
                                            "kind": kind_of(mat)})
            for i in range(1, len(face) - 1):
                # fan triangulation with the winding reversed (second and
                # third corner swapped) - ModelLoader._surface
                trio = [face[0], face[i + 1], face[i]]
                p = [tr(verts[v - 1]) for v, _ in trio]
                n = _normal(p)
                centre = [sum(c[j] for c in p) / 3 for j in range(3)]
                n = _outward(n, centre)
                for (v, t), q in zip(trio, p):
                    P["pos"].append(q)
                    P["nrm"].append(n)
                    if 0 < t <= len(uvs):
                        u, vv = uvs[t - 1]
                        P["uv"].append((u, 1.0 - vv))   # OBJ bottom-left -> top-left
                    else:
                        P["uv"].append(None)
        self.ntri = sum(len(P["pos"]) // 3 for P in self.prims.values())
        allp = np.array([q for P in self.prims.values() for q in P["pos"]])
        self.lo, self.hi = allp.min(0), allp.max(0)

    # -- atlas crop ----------------------------------------------------------
    def build_texture(self, atlas):
        """Crop the used 34px cells of `atlas` into a small RGBA image and
        remap every textured corner's UV into it. Returns the image or None."""
        W, H = atlas.size
        cells = {}
        wide = False
        for P in self.prims.values():
            if P["kind"] in ("flat", "fill") or not P["uv"]:
                continue
            for t in range(0, len(P["uv"]), 3):
                tri = P["uv"][t:t + 3]
                if any(u is None for u in tri):
                    continue
                px = [(u[0] * W, u[1] * H) for u in tri]
                cx = int(sum(a for a, _ in px) / 3 // CELL_PX)
                cy = int(sum(b for _, b in px) / 3 // CELL_PX)
                for a, b in px:
                    if not (cx * CELL_PX - 0.6 <= a <= (cx + 1) * CELL_PX + 0.6
                            and cy * CELL_PX - 0.6 <= b <= (cy + 1) * CELL_PX + 0.6):
                        wide = True
                cells[(cx, cy)] = True
        if not cells:
            return None
        if wide:
            # a face reaching outside its own cell: keep the whole page rather
            # than guess (UVs stay as they are)
            self.atlas_mode = "full"
            return atlas
        order = sorted(cells, key=lambda c: (c[1], c[0]))
        ncol = min(len(order), ATLAS_COLS)
        nrow = (len(order) + ncol - 1) // ncol
        out = Image.new("RGBA", (ncol * CELL_PX, nrow * CELL_PX), (0, 0, 0, 0))
        slot = {}
        for k, (cx, cy) in enumerate(order):
            out.paste(atlas.crop((cx * CELL_PX, cy * CELL_PX,
                                  (cx + 1) * CELL_PX, (cy + 1) * CELL_PX)),
                      ((k % ncol) * CELL_PX, (k // ncol) * CELL_PX))
            slot[(cx, cy)] = (k % ncol, k // ncol)
        ow, oh = out.size
        for P in self.prims.values():
            if P["kind"] in ("flat", "fill") or not P["uv"]:
                continue
            new = []
            for t in range(0, len(P["uv"]), 3):
                tri = P["uv"][t:t + 3]
                if any(u is None for u in tri):
                    new += tri
                    continue
                px = [(u[0] * W, u[1] * H) for u in tri]
                cx = int(sum(a for a, _ in px) / 3 // CELL_PX)
                cy = int(sum(b for _, b in px) / 3 // CELL_PX)
                sx, sy = slot[(cx, cy)]
                for a, b in px:
                    new.append((((sx * CELL_PX) + (a - cx * CELL_PX)) / ow,
                                ((sy * CELL_PX) + (b - cy * CELL_PX)) / oh))
            P["uv"] = new
        self.atlas_mode = "crop"
        return out


def _normal(p):
    ux, uy, uz = (p[1][j] - p[0][j] for j in range(3))
    vx, vy, vz = (p[2][j] - p[0][j] for j in range(3))
    n = (uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx)
    ln = math.sqrt(n[0] ** 2 + n[1] ** 2 + n[2] ** 2)
    return (n[0] / ln, n[1] / ln, n[2] / ln) if ln > 1e-9 else (0.0, 1.0, 0.0)


def _outward(n, c):
    """ModelLoader._surface's rule: orient the face normal outward from the
    model's own vertical axis (or up when the face sits on it)."""
    l2 = c[0] * c[0] + c[2] * c[2]
    if l2 < 1e-6:
        o = (0.0, 1.0, 0.0)
    else:
        l = math.sqrt(l2)
        o = (c[0] / l, 0.0, c[2] / l)
    dot = n[0] * o[0] + n[1] * o[1] + n[2] * o[2]
    if dot < 0.0 and abs(n[1]) < 0.75:
        return (-n[0], -n[1], -n[2])
    if n[1] < 0.0 and abs(n[1]) >= 0.75 and c[1] > 0.0:
        return (-n[0], -n[1], -n[2])
    return n


# --- glb writer --------------------------------------------------------------------


def write_glb(path, model, tex, extras):
    """Minimal glTF 2.0 binary: one mesh, one primitive per material, flat
    normals, nearest-filtered embedded PNG, double-sided."""
    import io
    blob = bytearray()
    views, accs, prims, mats, matidx = [], [], [], [], {}

    def pad():
        while len(blob) % 4:
            blob.append(0)

    def add_view(data, target=None):
        pad()
        views.append({"buffer": 0, "byteOffset": len(blob),
                      "byteLength": len(data),
                      **({"target": target} if target else {})})
        blob.extend(data)
        return len(views) - 1

    def add_acc(arr, ctype, minmax=False):
        arr = np.asarray(arr, dtype="<f4")
        v = add_view(arr.tobytes(), 34962)
        a = {"bufferView": v, "componentType": 5126, "count": len(arr),
             "type": ctype}
        if minmax:
            a["min"] = [float(x) for x in arr.min(0)]
            a["max"] = [float(x) for x in arr.max(0)]
        accs.append(a)
        return len(accs) - 1

    img_idx = None
    if tex is not None:
        bio = io.BytesIO()
        tex.save(bio, "PNG", compress_level=9)
        iv = add_view(bio.getvalue())
        img_idx = iv

    def material(mat, P):
        if mat in matidx:
            return matidx[mat]
        k = P["kind"]
        m = {"name": mat, "doubleSided": True}
        pbr = {"metallicFactor": 0.0, "roughnessFactor": 1.0}
        if k in ("flat", "fill"):
            kd = _kd.get(mat, (0.6, 0.58, 0.55))
            pbr["baseColorFactor"] = [srgb_to_linear(c) for c in kd] + [1.0]
        else:
            pbr["baseColorTexture"] = {"index": 0}
            if k == "keyed":
                m["alphaMode"] = "MASK"
                m["alphaCutoff"] = 0.5
            elif k == "anim":
                m["alphaMode"] = "MASK"
                m["alphaCutoff"] = 0.5
            if k == "lit":
                m["extensions"] = {"KHR_materials_unlit": {}}
        m["pbrMetallicRoughness"] = pbr
        mats.append(m)
        matidx[mat] = len(mats) - 1
        return matidx[mat]

    for mat, P in model.prims.items():
        if not P["pos"]:
            continue
        attrs = {"POSITION": add_acc(P["pos"], "VEC3", True),
                 "NORMAL": add_acc(P["nrm"], "VEC3")}
        if P["kind"] not in ("flat", "fill") and all(u is not None for u in P["uv"]):
            attrs["TEXCOORD_0"] = add_acc(P["uv"], "VEC2")
        prims.append({"attributes": attrs, "material": material(mat, P),
                      "mode": 4})

    gltf = {"asset": {"version": "2.0",
                      "generator": "PopulousGodot tools/build_gallery.py",
                      "extras": extras},
            "scene": 0, "scenes": [{"nodes": [0]}],
            "nodes": [{"mesh": 0, "name": model.name}],
            "meshes": [{"name": model.name, "primitives": prims}],
            "materials": mats, "accessors": accs, "bufferViews": views,
            "buffers": [{"byteLength": len(blob)}]}
    used_ext = []
    if any("extensions" in m for m in mats):
        used_ext.append("KHR_materials_unlit")
    if used_ext:
        gltf["extensionsUsed"] = used_ext
    if img_idx is not None:
        gltf["images"] = [{"bufferView": img_idx, "mimeType": "image/png"}]
        gltf["samplers"] = [{"magFilter": 9728, "minFilter": 9728,
                             "wrapS": 33071, "wrapT": 33071}]
        gltf["textures"] = [{"source": 0, "sampler": 0}]
    js = json.dumps(gltf, separators=(",", ":")).encode()
    while len(js) % 4:
        js += b" "
    pad()
    total = 12 + 8 + len(js) + 8 + len(blob)
    with open(path, "wb") as f:
        f.write(struct.pack("<III", 0x46546C67, 2, total))
        f.write(struct.pack("<II", len(js), 0x4E4F534A))
        f.write(js)
        f.write(struct.pack("<II", len(blob), 0x004E4942))
        f.write(blob)
    return total


_kd = {}

# --- preview rasteriser ----------------------------------------------------------------

YAW, PITCH = math.radians(35.0), math.radians(24.0)
LIGHT = np.array([0.35, 0.80, 0.50])
LIGHT = LIGHT / np.linalg.norm(LIGHT)


def camera(yaw=YAW, pitch=PITCH):
    """Orthographic camera looking at the origin from (sin yaw cos pitch,
    sin pitch, cos yaw cos pitch). Right-handed: right = f x up."""
    c = np.array([math.sin(yaw) * math.cos(pitch), math.sin(pitch),
                  math.cos(yaw) * math.cos(pitch)])
    f = -c                                    # forward (view direction)
    right = np.cross(f, [0.0, 1.0, 0.0])
    right /= np.linalg.norm(right)
    up = np.cross(right, f)
    return f, right, up


def tri_arrays(model):
    """Flatten every primitive into arrays: pos (N,3,3), uv (N,3,2),
    kind code, material id, rgb for flat."""
    pos, uv, kinds, mids, nrm = [], [], [], [], []
    mnames = []
    for mat, P in model.prims.items():
        n = len(P["pos"]) // 3
        if not n:
            continue
        mnames.append(mat)
        mid = len(mnames) - 1
        pos.append(np.array(P["pos"], dtype=np.float64).reshape(n, 3, 3))
        nrm.append(np.array(P["nrm"], dtype=np.float64).reshape(n, 3, 3)[:, 0])
        if P["kind"] in ("flat", "fill") or any(u is None for u in P["uv"]):
            uv.append(np.zeros((n, 3, 2)))
            kinds += ["flat"] * n
        else:
            uv.append(np.array(P["uv"], dtype=np.float64).reshape(n, 3, 2))
            kinds += [P["kind"]] * n
        mids += [mid] * n
    return (np.concatenate(pos), np.concatenate(uv), kinds, np.array(mids),
            mnames, np.concatenate(nrm))


def rasterize(model, tex, S, ss=2, view=None):
    """Z-buffered software render. Returns (RGBA image SxS, aux) where aux has
    the id buffer for the self-test. Depth = distance along the view
    direction; the NEARER (smaller) depth wins."""
    f, right, up = view or camera()
    pos, uv, kinds, mids, mnames, nrm = tri_arrays(model)
    N = len(pos)
    R = int(S * ss)
    # fit: bounding sphere about the box centre
    centre = (model.lo + model.hi) / 2
    radius = float(np.linalg.norm(model.hi - model.lo) / 2) or 1.0
    px_per = 0.47 * R / radius
    rel = pos - centre
    sx = (rel @ right) * px_per + R / 2
    sy = R / 2 - (rel @ up) * px_per
    dz = rel @ f                                   # larger = farther
    zbuf = np.full((R, R), np.inf)
    idb = np.full((R, R), -1, dtype=np.int32)
    b0b = np.zeros((R, R), dtype=np.float32)
    b1b = np.zeros((R, R), dtype=np.float32)
    tarr = None
    if tex is not None:
        tarr = np.asarray(tex.convert("RGBA"))
        TH, TW = tarr.shape[:2]
    for t in range(N):
        x0, x1, x2 = sx[t]; y0, y1, y2 = sy[t]
        den = (y1 - y2) * (x0 - x2) + (x2 - x1) * (y0 - y2)
        if abs(den) < 1e-9:
            continue
        xa = max(int(math.floor(min(x0, x1, x2))), 0)
        xb = min(int(math.ceil(max(x0, x1, x2))), R - 1)
        ya = max(int(math.floor(min(y0, y1, y2))), 0)
        yb = min(int(math.ceil(max(y0, y1, y2))), R - 1)
        if xa > xb or ya > yb:
            continue
        gx, gy = np.meshgrid(np.arange(xa, xb + 1) + 0.5,
                             np.arange(ya, yb + 1) + 0.5)
        l0 = ((y1 - y2) * (gx - x2) + (x2 - x1) * (gy - y2)) / den
        l1 = ((y2 - y0) * (gx - x2) + (x0 - x2) * (gy - y2)) / den
        l2 = 1.0 - l0 - l1
        inside = (l0 >= -1e-6) & (l1 >= -1e-6) & (l2 >= -1e-6)
        if not inside.any():
            continue
        d = l0 * dz[t, 0] + l1 * dz[t, 1] + l2 * dz[t, 2]
        sub = zbuf[ya:yb + 1, xa:xb + 1]
        ok = inside & (d < sub)
        if kinds[t] in ("keyed", "anim") and tarr is not None:
            u = l0 * uv[t, 0, 0] + l1 * uv[t, 1, 0] + l2 * uv[t, 2, 0]
            v = l0 * uv[t, 0, 1] + l1 * uv[t, 1, 1] + l2 * uv[t, 2, 1]
            ti = np.clip((u * TW).astype(int), 0, TW - 1)
            tj = np.clip((v * TH).astype(int), 0, TH - 1)
            ok &= tarr[tj, ti, 3] >= 128
        if not ok.any():
            continue
        sub[ok] = d[ok]
        idb[ya:yb + 1, xa:xb + 1][ok] = t
        b0b[ya:yb + 1, xa:xb + 1][ok] = l0[ok]
        b1b[ya:yb + 1, xa:xb + 1][ok] = l1[ok]
    # shade
    out = np.zeros((R, R, 4), dtype=np.uint8)
    have = idb >= 0
    if have.any():
        ids = idb[have]
        l0 = b0b[have]; l1 = b1b[have]; l2 = 1 - l0 - l1
        shade = 0.62 + 0.38 * np.abs(nrm[ids] @ LIGHT)
        col = np.zeros((len(ids), 3))
        kind_arr = np.array(kinds)
        for kname in set(kinds):
            sel = kind_arr[ids] == kname
            if not sel.any():
                continue
            if kname == "flat":
                kd = np.array([_kd.get(mnames[m], (0.6, 0.58, 0.55))
                               for m in mids[ids[sel]]]) * 255.0
                col[sel] = kd * shade[sel, None]
            elif tarr is not None:
                tt = ids[sel]
                u = (l0[sel] * uv[tt, 0, 0] + l1[sel] * uv[tt, 1, 0]
                     + l2[sel] * uv[tt, 2, 0])
                v = (l0[sel] * uv[tt, 0, 1] + l1[sel] * uv[tt, 1, 1]
                     + l2[sel] * uv[tt, 2, 1])
                ti = np.clip((u * TW).astype(int), 0, TW - 1)
                tj = np.clip((v * TH).astype(int), 0, TH - 1)
                rgb = tarr[tj, ti, :3].astype(np.float64)
                sh = shade[sel, None] if kname not in ("lit",) else 1.0
                col[sel] = rgb * sh
        out[have, :3] = np.clip(col, 0, 255).astype(np.uint8)
        out[have, 3] = 255
    img = Image.fromarray(out, "RGBA")
    if ss > 1:
        # premultiplied box downsample so edges blend toward transparent
        a = np.asarray(img).astype(np.float64)
        al = a[..., 3:4] / 255.0
        a[..., :3] *= al
        a = a.reshape(S, ss, S, ss, 4).mean(axis=(1, 3))
        al2 = a[..., 3:4] / 255.0
        a[..., :3] = np.where(al2 > 0, a[..., :3] / np.maximum(al2, 1e-6), 0)
        img = Image.fromarray(np.clip(a, 0, 255).astype(np.uint8), "RGBA")
    return img, {"id": idb, "dz": zbuf, "pos": pos, "sx": sx, "sy": sy,
                 "R": R, "f": f, "right": right, "up": up, "centre": centre,
                 "px_per": px_per, "kinds": kinds}


def selftest(model, tex, S=192, samples=1500, seed=1):
    """Verify rasterize() visibility against a brute-force ray cast.

    For random pixels, cast an orthographic ray along the view direction
    through every triangle (Moller-Trumbore, no culling) and take the NEAREST
    hit; compare to the triangle the z-buffer kept. Keyed-out texels are
    excluded (the ray cast has no alpha). Returns (agree, tested)."""
    img, aux = rasterize(model, tex, S, ss=1)
    R = aux["R"]
    pos = aux["pos"]; f = aux["f"]; right = aux["right"]; up = aux["up"]
    centre = aux["centre"]; ppp = aux["px_per"]
    kinds = np.array(aux["kinds"])
    rng = np.random.RandomState(seed)
    ys, xs = np.nonzero(aux["id"] >= 0)
    if len(ys) == 0:
        return 0, 0
    pick = rng.choice(len(ys), size=min(samples, len(ys)), replace=False)
    agree = tested = 0
    v0 = pos[:, 0] - centre
    e1 = pos[:, 1] - pos[:, 0]
    e2 = pos[:, 2] - pos[:, 0]
    for k in pick:
        px, py = xs[k] + 0.5, ys[k] + 0.5
        o = right * ((px - R / 2) / ppp) + up * ((R / 2 - py) / ppp) - f * 1000.0
        h = np.cross(f, e2)
        a = np.einsum("ij,ij->i", e1, h)
        with np.errstate(divide="ignore", invalid="ignore", over="ignore"):
            inv = 1.0 / a
            s = o - v0
            u = np.einsum("ij,ij->i", s, h) * inv
            q = np.cross(s, e1)
            v = (q @ f) * inv
            t = np.einsum("ij,ij->i", e2, q) * inv
        with np.errstate(invalid="ignore"):
            hit = (np.abs(a) > 1e-12) & (u >= -1e-6) & (v >= -1e-6) & (u + v <= 1 + 1e-6)
        hit &= ~np.isin(kinds, ["keyed", "anim"])
        want = aux["id"][ys[k], xs[k]]
        if kinds[want] in ("keyed", "anim"):
            continue
        if not hit.any():
            continue
        ts = np.where(hit, t, np.inf)
        best = int(np.argmin(ts))
        tested += 1
        # equal-depth (shared edge / coplanar) hits count as agreeing
        if best == want or abs(ts[best] - ts[want]) < 1e-3 * (1 + abs(ts[best])):
            agree += 1
    return agree, tested


# --- driver -------------------------------------------------------------------------


def build_models(g, game):
    M = MODELS
    g.section(M, "3D models (.glb)",
              "Every model of every world (objects/{pnts,objs,facs}0-0..8) as "
              "a standalone .glb - mirrored and wound exactly as the port's "
              "ModelLoader draws them, one unit = one grid cell, textures "
              "embedded - with a rendered preview beside it and a labelled "
              "sheet per world. Open the .glb in Blender "
              "(File > Import > glTF 2.0), Godot, or any glTF viewer. Colours "
              "are world 0's palette in every world. Animated objects "
              "(Angel frames, morphs) are separate objects; fire panels are "
              "static geometry here.",
              ["docs/formats/models.md", "docs/formats/building-footprints.md"])
    gd = os.path.join(g.gd, "models")
    global _kd
    _kd = {k: v["Kd"] for k, v in parse_mtl(os.path.join(gd, "models.mtl")).items()
           if "Kd" in v}
    atlas = Image.open(os.path.join(gd, "texpage-0.png")).convert("RGBA")
    names = model_names(gd)
    worlds = []
    for w in range(9):
        p = os.path.join(gd, "models0-%d.obj" % w)
        if os.path.exists(p):
            worlds.append(w)
    tot_glb = tot_obj = 0
    checks = []
    first_png = None
    for w in worlds:
        verts, uvs, objs = parse_obj(os.path.join(gd, "models0-%d.obj" % w))
        sc_path = os.path.join(gd, "models0-%d_scales.json" % w)
        scales = (json.load(open(sc_path)).get("scales", {})
                  if os.path.exists(sc_path) else {})
        items = []
        nw = 0
        for name, faces in objs.items():
            idn = int(name[3:]) if name.startswith("obj") and name[3:].isdigit() else -1
            m = Model(name, faces, verts, uvs, scales.get(name, 0))
            if m.empty:
                continue
            tex = m.build_texture(atlas)
            label_name = names.get(idn, "")
            extras = {"world": w, "object": name, "name": label_name,
                      "units": "grid cells (OBJS scale/65536)" if m.scale_known
                               else "1/256 of raw model units (no OBJS scale)",
                      "mirrored_x": True, "source": "models0-%d.obj" % w}
            rel = "%s/world%d/%s.glb" % (M, w, name)
            write_glb(g.p(rel), m, tex, extras)
            img, aux = rasterize(m, tex, 192, ss=2)
            prel = "%s/world%d/%s.png" % (M, w, name)
            bg = Image.new("RGBA", img.size, (24, 24, 32, 255))
            bg.alpha_composite(img)
            bg.save(g.p(prel))
            ext = (m.hi - m.lo)
            cap = "world %d %s%s - %d triangles, %.1f x %.1f x %.1f cells (w x h x d)" % (
                w, name, (" " + label_name) if label_name else "",
                m.ntri, ext[0], ext[1], ext[2])
            g.add(M, "world %d" % w, rel, cap, thumb=prel)
            lab = "%s%s" % (name[3:], (" " + label_name) if label_name else "")
            items.append((bg, lab))
            tot_glb += os.path.getsize(g.p(rel))
            nw += 1
            if first_png is None:
                first_png = (w, name, m, tex)
        tot_obj += nw
        s = sheet(items, max_w=1750, scale=1, pad=4, label_size=11,
                  title="World %d models (%d) - mirrored as ModelLoader draws, "
                        "yaw 35 pitch 24, each scaled to fit" % (w, nw))
        g.save_sheet(M, "sheets", "%s/world%d_sheet.png" % (M, w), s,
                     "World %d: all %d models, labelled objNNN + name" % (w, nw))
        g.log("models world %d: %d objects" % (w, nw))
    # self-test: one building-sized object from world 0
    verts, uvs, objs = parse_obj(os.path.join(gd, "models0-0.obj"))
    scales = json.load(open(os.path.join(gd, "models0-0_scales.json")))["scales"]
    res = []
    for name in ("obj107", "obj117", "obj145", "obj181", "obj020"):
        if name in objs:
            m = Model(name, objs[name], verts, uvs, scales.get(name, 0))
            if m.empty:
                continue
            tex = m.build_texture(atlas)
            a, t = selftest(m, tex)
            res.append((name, a, t))
    for name, a, t in res:
        g.log("z-test self-test %s: %d/%d sampled pixels agree with a brute-force "
              "ray cast (%.1f%%)" % (name, a, t, 100.0 * a / max(t, 1)))
    bad = [r for r in res if r[2] and r[1] / r[2] < 0.97]
    if bad:
        raise SystemExit("rasteriser z-test disagrees with the ray cast: %s" % bad)
    g.log("models: %d objects, %.1f MB of glb" % (tot_obj, tot_glb / 1e6))
