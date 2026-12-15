# LEAF CLUMPS for the per-tribe Meshy spy huts (OURS). Run inside Blender from
# fit_meshy_tribes.py, after a tribe's model is fitted and before the tone grade.
#
# Feedback: "the spy hut needs some of the leaves adding back to the thatched roof
# and side of the building" (not a whole leaf roof: two thatch roofs with SOME
# leaves on). Meshy's remeshed models kept only a few painted leaf specks, so
# this adds real geometry: small clumps of folded leaves (4 triangles each, a
# kite folded along its midrib, two or three to a clump) lying on the roof tiers
# and a few hanging on the walls.
#
# THE ATLAS. The albedo is opaque (JPEG, no alpha), so the leaves are SHAPED
# geometry, not alpha cards. They need texels of their own, and the model's
# 2048x2048 atlas is full: the existing paint is squeezed to the top 7/8 (UV v
# -> LEAF_STRIP + (1 - LEAF_STRIP) v, as the small hut's yard strip does) and
# the bottom 1/8 holds 2 rows x 16 cells of 128 px (64 px in the 1024 normal
# map), each a leaf texture. The shader reads an OBJECT-space normal map, one
# normal per texel, so a leaf cannot carry its own orientation: cell (row, col)
# holds one constant normal. Row 0 is the ROOF set (the roof's slope), row 1
# the WALL set (nearly vertical); columns 2s and 2s+1 are azimuth sector s (of
# 8, 45 degrees each) in two tones of the same leaf. A clump uses the cell of
# its azimuth, so its lighting is within 22 degrees of its true normal.
import math
import os
import random

import numpy as np

STRIP = 0.125                 # the leaf strip's share of the atlas height (bottom)
CELL_PX = 128                 # albedo cell size; the normal map's is half
SECTORS = 8
ROOF_ELEV = math.radians(50)  # the slot normal's elevation above the horizon, roof clumps
WALL_ELEV = math.radians(12)  # ...and wall clumps (leaves hanging from the eaves)
BLUE_MAX = 0.05               # a hit texel bluer than this is tribe paint: no leaf on it

# the leaf green: trees' own (rgb 55,100,42), the hut's painted specks (73,104,49)
LEAF_TONES = [((26, 46, 20), (60, 84, 34)), ((32, 52, 22), (70, 94, 38))]   # (dark edge, bright rib) sRGB 0..255


def leaf_cell(tone, seed):
    """One 128x128 sRGB leaf texture (float 0..1): rib lighter, edges darker,
    lateral veins sweeping to the tip, soft noise. `a` across, `b` along the
    leaf; the kite the geometry draws lies inside the cell."""
    rng = np.random.RandomState(seed)
    n = CELL_PX
    b, a = np.mgrid[0:n, 0:n].astype(np.float32) / (n - 1)
    dark = np.array(tone[0], np.float32) / 255
    bright = np.array(tone[1], np.float32) / 255
    across = np.abs(a - 0.5) * 2                      # 0 at the rib, 1 at the leaf's edge
    t = 1.0 - np.clip(across * 1.15, 0, 1)            # bright toward the rib
    veins = 0.5 + 0.5 * np.cos((b - 0.55 * across) * 2 * math.pi * 5.0)      # lateral veins, swept to the tip
    veins = np.clip(veins * 1.6 - 0.35, 0, 1) * np.clip(across * 2.2, 0, 1) * (1 - np.clip(across, 0, 1) * 0.4)
    rib = np.exp(-((a - 0.5) / 0.035) ** 2)
    noise = rng.rand(n // 8, n // 8).astype(np.float32)
    noise = np.kron(noise, np.ones((8, 8), np.float32))
    noise = (noise - 0.5) * 0.10
    shade = np.clip(0.30 + 0.45 * t + 0.14 * veins + 0.30 * rib + noise + 0.10 * b, 0, 1)
    img = dark[None, None, :] + (bright - dark)[None, None, :] * shade[..., None]
    return np.clip(img, 0, 1)


def squeeze_rows(a, rows):
    """Resample the rows of a (h, w, c) array to `rows` rows (linear between
    the two nearest source rows: the squeeze is 8/7, so a mild filter)."""
    h = a.shape[0]
    y = (np.arange(rows) + 0.5) * h / rows - 0.5
    y0 = np.clip(np.floor(y).astype(int), 0, h - 1)
    y1 = np.clip(y0 + 1, 0, h - 1)
    f = (y - np.floor(y)).astype(np.float32)[:, None, None]
    return a[y0] * (1 - f) + a[y1] * f


# a little per-tribe variation in the leaf green (multiplies the texture)
TRIBE_TINT = [(0.96, 1.0, 1.05), (1.06, 0.99, 0.92), (1.09, 1.02, 0.88), (0.94, 1.03, 1.0)]


def strip_albedo(width, tribe=0):
    """The albedo strip (STRIP * width rows, `width` wide), bottom-up rows."""
    h = int(round(width * STRIP))
    out = np.zeros((h, width, 3), np.float32)
    cw = width // 16
    for row in range(2):
        for col in range(16):
            tone = LEAF_TONES[col % 2]
            c = leaf_cell(tone, 100 + row * 16 + col)
            if cw != CELL_PX:                 # the albedo is 2048 wide (cell 128); only that size is built
                raise ValueError("leaf strip: albedo width %d, expected %d" % (width, 16 * CELL_PX))
            out[row * cw:(row + 1) * cw, col * cw:(col + 1) * cw] = np.clip(c * np.array(TRIBE_TINT[tribe % 4], np.float32), 0, 1)
    return out


def slot_normal(row, sector):
    """glTF-frame normal (x, y, z) of a cell: azimuth sector s about the
    vertical, elevation by row. Blender (bx, by, bz) -> glTF (bx, bz, -by)."""
    az = 2 * math.pi * sector / SECTORS
    el = ROOF_ELEV if row == 0 else WALL_ELEV
    bx, by, bz = math.cos(az) * math.cos(el), math.sin(az) * math.cos(el), math.sin(el)
    return np.array([bx, bz, -by], np.float32)


def strip_normal(width):
    """The normal-map strip: each cell one constant object-space normal."""
    h = int(round(width * STRIP))
    out = np.zeros((h, width, 3), np.float32)
    cw = width // 16
    for row in range(2):
        for col in range(16):
            n = slot_normal(row, col // 2)
            out[row * cw:(row + 1) * cw, col * cw:(col + 1) * cw] = n * 0.5 + 0.5
    return out


def leaf_geometry(base, n, d, length, width, lift, fold, droop):
    """A folded kite leaf in Blender space. base: root point; n: outward unit
    normal (the leaf lies along the surface); d: unit direction of the tip in
    the surface plane. Returns (verts[5], tris[4], uv(a, b)[5]): base, left and
    right at 0.38 of the length, the midrib point there, the tip."""
    from mathutils import Vector
    n = Vector(n).normalized()
    d = (Vector(d) - n * Vector(d).dot(n)).normalized()
    side = d.cross(n).normalized()                    # across the leaf; (side, d, n) right-handed
    # the leaf's own frame: tilt the length axis out of the surface by `lift`,
    # the tip drooping back by `droop` over its length
    axis = (d * math.cos(lift) + n * math.sin(lift)).normalized()
    m = base + axis * (0.38 * length) + n * (0.0)
    tip = base + axis * length - n * (droop * length)
    L = m + side * (0.5 * width) - n * (fold * width)
    R = m - side * (0.5 * width) - n * (fold * width)
    # winding: counter-clockwise seen from the outward side (+n)
    verts = [base, L, R, m, tip]
    tris = [(0, 1, 3), (0, 3, 2), (3, 1, 4), (3, 4, 2)]
    uvs = [(0.5, 0.02), (0.08, 0.38), (0.92, 0.38), (0.5, 0.38), (0.5, 0.98)]
    return verts, tris, uvs


def make_rng(tribe):
    return random.Random(8800 + 37 * tribe)


def add_leaves(ob, tribe, out_nrm, roof_n=24, wall_n=14, log=print):
    """Add the leaf clumps to the fitted object `ob` (identity transform,
    Blender frame, up = +Z, base at z = 0). Rewrites its albedo image with the
    leaf strip (the paint squeezed to the top 7/8), remaps its UVs and writes
    the matching normal map to `out_nrm`. Returns the triangles added."""
    import bpy
    import bmesh
    from mathutils import Vector
    from mathutils.interpolate import poly_3d_calc

    rng = make_rng(tribe)
    me = ob.data
    nt = ob.active_material.node_tree
    tex = next(n for n in nt.nodes if n.type == "TEX_IMAGE" and n.image is not None
               and n.image.colorspace_settings.name == "sRGB")
    img = tex.image
    W, H = img.size
    A = np.array(img.pixels[:], np.float32).reshape(H, W, img.channels)
    V = np.array([tuple(v.co) for v in me.vertices])
    lo, hi = V.min(0), V.max(0)
    height = float(hi[2])
    centre = np.array([(lo[0] + hi[0]) / 2, (lo[1] + hi[1]) / 2])
    uvl = me.uv_layers.active

    def hit_uv_blue(poly_index, p):
        poly = me.polygons[poly_index]
        pts = [me.vertices[i].co for i in poly.vertices]
        w = poly_3d_calc(pts, p)
        uv = np.zeros(2)
        for wi, li in zip(w, poly.loop_indices):
            uv += wi * np.array(uvl.data[li].uv)
        x = int(np.clip(uv[0] % 1.0 * W, 3, W - 4))
        y = int(np.clip(uv[1] % 1.0 * H, 3, H - 4))
        patch = A[y - 3:y + 4, x - 3:x + 4, :3]
        return float((patch[..., 2] - np.maximum(patch[..., 0], patch[..., 1])).max())

    clumps = []                                        # (position, kind)
    placed = []

    why = {}

    def no(r):
        why[r] = why.get(r, 0) + 1
        return None

    def try_clump(kind):
        az = rng.uniform(0, 2 * math.pi)
        if kind == "roof":
            z = rng.uniform(0.50, 0.97) * height
        else:
            z = rng.uniform(0.14, 0.50) * height
        dirh = Vector((math.cos(az), math.sin(az), 0.0))
        origin = Vector((centre[0], centre[1], z)) + dirh * 4.0
        ok, loc, nrm, idx = ob.ray_cast(origin, -dirh)
        if not ok:
            return no('miss')
        nrm = Vector(nrm).normalized()
        if kind == "roof" and not (0.25 < nrm.z < 0.95):
            return no('roofnormal')
        if kind == "wall":
            if abs(nrm.z) > 0.30 or loc.z > 0.52 * height or loc.z < 0.08 * height:
                return no('wallnormal')
            # not in the doorway (the door is on the +y side of the Blender frame)
            if loc.y > 0.3 * (hi[1] - lo[1]) and abs(loc.x - centre[0]) < 0.38:
                return no('door')
        if hit_uv_blue(idx, loc) > BLUE_MAX:
            return no('blue')
        for q, qk in placed:
            if (q - loc).length < (0.30 if kind == "roof" else 0.30):
                return no('spacing')
        return loc, nrm, az

    for kind, count in (("roof", roof_n), ("wall", wall_n)):
        tries = 0
        got = 0
        while got < count and tries < 4000:
            tries += 1
            r = try_clump(kind)
            if r is None:
                continue
            loc, nrm, az = r
            clumps.append((loc, nrm, az, kind))
            placed.append((loc, kind))
            got += 1
        log("LEAVES tribe %d %s: %d of %d clumps in %d tries; rejected %s" % (tribe, kind, got, count, tries, why))
        why.clear()

    # ---- the geometry
    bm = bmesh.new()
    bm.from_mesh(me)
    uv_layer = bm.loops.layers.uv.active
    added = 0
    # squeeze the existing paint's UVs into the top 7/8
    for f in bm.faces:
        for l in f.loops:
            l[uv_layer].uv.y = STRIP + (1.0 - STRIP) * l[uv_layer].uv.y
    bbox_lo = Vector(lo.tolist())
    bbox_hi = Vector(hi.tolist())
    for loc, nrm, az, kind in clumps:
        sector = int(round(az / (2 * math.pi) * SECTORS)) % SECTORS
        # the surface's outward azimuth, not the ray's, picks the cell
        sa = math.atan2(nrm.y, nrm.x) % (2 * math.pi)
        sector = int(round(sa / (2 * math.pi) * SECTORS)) % SECTORS
        row = 0 if kind == "roof" else 1
        col = 2 * sector + rng.randrange(2)
        nleaf = rng.choice([2, 3, 3, 4]) if kind == "roof" else rng.choice([2, 3])
        down = Vector((0, 0, -1))
        dd = (down - nrm * down.dot(nrm))
        if dd.length < 1e-4:
            continue
        dd.normalize()
        # keep a clump inside the model's box: shrink a clump that would leave it
        scale = 1.0
        for attempt in range(3):
            built = []
            for k in range(nleaf):
                yaw = (k - (nleaf - 1) / 2) * math.radians(rng.uniform(28, 42)) + rng.uniform(-0.15, 0.15)
                # rotate the downhill direction about the normal by yaw
                c, s = math.cos(yaw), math.sin(yaw)
                side = dd.cross(nrm).normalized()
                d = dd * c + side * s
                L = rng.uniform(0.19, 0.27) * scale * (1.0 if kind == "roof" else 1.05)
                Wd = L * rng.uniform(0.50, 0.60)
                lift = math.radians(rng.uniform(10, 24))
                base = loc + nrm * 0.004 - d * 0.02
                built.append(leaf_geometry(base, nrm, d, L, Wd, lift, fold=0.16, droop=0.10))
            inside = all((bbox_lo.x - 1e-4 <= p.x <= bbox_hi.x + 1e-4 and bbox_lo.y - 1e-4 <= p.y <= bbox_hi.y + 1e-4
                          and p.z >= -1e-4 and p.z <= bbox_hi.z + 1e-4)
                         for vs, _, _ in built for p in vs)
            if inside:
                break
            scale *= 0.75
            built = None
        if not built:
            continue
        for vs, tris, uvs in built:
            added += len(tris)
            bv = [bm.verts.new(p) for p in vs]
            for t in tris:
                f = bm.faces.new([bv[i] for i in t])
                for l in f.loops:
                    a, b = uvs[bv.index(l.vert)]
                    l[uv_layer].uv = (
                        (col + 0.06 + 0.88 * a) / 16.0,
                        (row + 0.06 + 0.88 * b) * (STRIP / 2.0))
    bm.normal_update()
    bm.to_mesh(me)
    bm.free()
    me.update()
    # colour attributes: every vertex white (the AO the shader multiplies by)
    for ca in me.color_attributes:
        ca.data.foreach_set("color", np.ones(len(me.vertices) * 4, dtype=np.float32)
                            if ca.domain == "POINT" else np.ones(len(me.loops) * 4, dtype=np.float32))

    # ---- the albedo: paint squeezed to the top 7/8, leaf strip at the bottom
    sh = int(round(W * STRIP))
    new = np.ones((H, W, 4), np.float32)
    new[:sh, :, :3] = strip_albedo(W, tribe)
    new[sh:, :, :3] = squeeze_rows(A[..., :3], H - sh)
    name = img.name
    nimg = bpy.data.images.new(name + "_leaves", W, H, alpha=False)
    nimg.colorspace_settings.name = img.colorspace_settings.name
    nimg.pixels.foreach_set(new.ravel())
    nimg.update()
    tex.image = nimg
    # ---- the normal map (read and written through Blender: no PIL in its Python)
    ni = bpy.data.images.load(out_nrm)
    NW, NH = ni.size
    Nn = np.array(ni.pixels[:], np.float32).reshape(NH, NW, ni.channels)[..., :3]
    nsh = int(round(NW * STRIP))
    nb = squeeze_rows(Nn, NH - nsh)
    v = nb * 2 - 1
    v /= np.maximum(np.linalg.norm(v, axis=-1, keepdims=True), 1e-6)
    nb = v * 0.5 + 0.5
    full = np.ones((NH, NW, 4), np.float32)
    full[:nsh, :, :3] = strip_normal(NW)
    full[nsh:, :, :3] = nb
    out = bpy.data.images.new("leaf_normal_out", NW, NH, alpha=False)
    out.colorspace_settings.name = "Non-Color"
    out.pixels.foreach_set(full.ravel())
    out.filepath_raw = out_nrm
    out.file_format = "PNG"
    out.save()
    log("LEAVES tribe %d: %d clumps, +%d triangles" % (tribe, len(clumps), added))
    return added
