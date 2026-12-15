# RIGID NOD for the Meshy stone head (OURS), used by fit_meshy_head.py.
# Imported by that Blender script (sys.path holds this directory); nothing here
# runs on its own.
#
# The original head (obj082) is two blocks: a pillar that never moves and a
# head that its morph keyframes turn. Fitting the keyframes' (y, z) affine
# maps (make_monuments_ascension.nod_maps) as RIGID motions gives:
#
#     obj083 (raised)  +25.5 deg (the top toward +z, the back), residual 0.03
#     obj084 (bowed)    -6.9 deg (the top toward -z, the face),  residual 0.03
#
# about a centre half-way up the head (y ~1.30); the leftover is a ~2.7%
# uniform growth we do not reproduce. The engine loops obj083 <-> obj084 and
# never shows the base pose (render/StoneHeadAnimator.gd), blending the two
# keyframes linearly - so the same linear blend of our two rigid poses is the
# original's own in-between, chord shrink and all.
#
# OUR DEPARTURE (chosen, not decoded): the head rocks about the CENTRE of the
# neck's cross-section at the seam, like a see-saw, instead of about the
# original's centre half-way up the head. The angles are the original's.
#
# The Meshy models are ONE solid piece, so split_and_cap() cuts them: the head
# is everything above a horizontal plane at the seam, turned rigidly by the
# rest LEAN about the hinge; the base is everything below that plane turned by
# the same lean (A' = the plane the head's underside lands on), so in the rest
# pose the head's underside sits flush on the base's top. Both cut faces are
# capped (filled n-gons, triangulated) and given their own patch of the one
# atlas (cap_squares / paint_caps), so neither part shows a hole when the head
# tips. One mesh, one material; a vertex attribute "head" marks the head.
import bmesh, math
import numpy as np
from mathutils import Vector


def B(g):
    """game (x, y up, z) -> Blender (x, -z, y)"""
    return Vector((g[0], -g[2], g[1]))


def nod_angles(doc, frames):
    """per keyframe: the rigid (y, z) rotation (degrees, + = top toward +z)
    of obj082's head vertices, by a least-squares (Kabsch) fit."""
    V = np.array(doc["verts"])
    head = V[:, 1] > 0.75
    P = V[head][:, 1:]
    out = []
    for fr in frames:
        Q = np.array(doc["frames"][fr])[head][:, 1:]
        pc, qc = P.mean(axis=0), Q.mean(axis=0)
        u, s, vt = np.linalg.svd((P - pc).T @ (Q - qc))
        R = vt.T @ u.T
        ang = math.degrees(math.atan2(R[1, 0], R[0, 0]))
        res = np.abs((P - pc) @ R.T + qc - Q).max()
        print("NOD_RIGID %s %.2f deg (rigid residual %.3f cell)" % (fr, ang, res))
        out.append(ang)
    return out


def nod_rigid(doc, frames):
    """per keyframe: (angle in degrees, hinge (y, z)) of obj082's head, the
    rigid motion that best carries the head vertices from the base pose to
    that keyframe. The hinge is the motion's fixed point, (I - R) c = t. For
    the two shipped keyframes it lies at (y ~1.30, z ~0.0) for +25.5 deg and
    (1.28, -0.06) for -6.9 deg: the original's head turns about a point in the
    lower middle of the head block, not at its neck."""
    V = np.array(doc["verts"])
    head = V[:, 1] > 0.75
    P = V[head][:, 1:]
    out = []
    for fr in frames:
        Q = np.array(doc["frames"][fr])[head][:, 1:]
        pc, qc = P.mean(axis=0), Q.mean(axis=0)
        u, s, vt = np.linalg.svd((P - pc).T @ (Q - qc))
        R = vt.T @ u.T
        ang = math.degrees(math.atan2(R[1, 0], R[0, 0]))
        c = np.linalg.solve(np.eye(2) - R, qc - R @ pc)
        print("NOD_HINGE %s %.2f deg about (y %.3f, z %.3f)" % (fr, ang, c[0], c[1]))
        out.append((ang, c))
    return out


def rot_yz(G, deg, piv):
    """rotate game points (N, 3) in the (y, z) plane about piv = (y, z) by deg
    (+ = the top toward +z)."""
    a = math.radians(deg)
    c, s = math.cos(a), math.sin(a)
    out = np.array(G, dtype=float).copy()
    dy, dz = out[:, 1] - piv[0], out[:, 2] - piv[1]
    out[:, 1] = piv[0] + c * dy - s * dz
    out[:, 2] = piv[1] + s * dy + c * dz
    return out


def hinge(me, seam_y):
    """the CENTRE of the neck at the seam: (seam_y, the middle of the mesh's
    cross-section front to back at that height), the section taken by a
    bisect of a copy. The turn is about x, so the side-to-side middle is
    implied (the axis runs through it)."""
    bm = bmesh.new()
    bm.from_mesh(me)
    r = bmesh.ops.bisect_plane(bm, geom=list(bm.verts) + list(bm.edges) + list(bm.faces),
                               plane_co=B((0, seam_y, 0)), plane_no=Vector((0, 0, 1)))
    zs = [-v.co.y for v in r["geom_cut"] if isinstance(v, bmesh.types.BMVert)]
    bm.free()
    assert zs, "nothing crosses the seam at y %.3f" % seam_y
    zc = 0.5 * (min(zs) + max(zs))
    print("HINGE section at y %.3f: %d points, z %.3f..%.3f, centre %.3f" % (seam_y, len(zs), min(zs), max(zs), zc))
    return np.array([seam_y, zc])


def _cap(bm, co, no, outward, eps=1e-4):
    """fill the hole a bisect left on the plane (co, no) with faces facing
    `outward` (+1 along no, -1 against it); return the faces."""
    co, no = Vector(co), Vector(no).normalized()
    edges = [e for e in bm.edges if e.is_boundary
             and all(abs((v.co - co).dot(no)) < eps for v in e.verts)]
    if not edges:
        return []
    r = bmesh.ops.holes_fill(bm, edges=edges, sides=0)
    faces = list(r["faces"])
    tri = bmesh.ops.triangulate(bm, faces=faces)
    faces = list(tri["faces"])
    flip = [f for f in faces if f.normal.dot(no) * outward < 0]
    if flip:
        bmesh.ops.reverse_faces(bm, faces=flip)
    print("CAP %d tris, %d turned to face outward" % (len(faces), len(flip)))
    return faces


def split_and_cap(me, seam_y, lean_deg, piv, stem=0.0, stem_inset=0.9):
    """cut mesh `me` (Blender coordinates, game frame via B) at game height
    seam_y; head above, turned by lean_deg about piv; base below the turned
    plane. Writes the result back into `me`. Returns (head mask per vertex,
    cap-face mask per polygon, cap side per polygon: +1 head, -1 base, 0)."""
    src = bmesh.new()
    src.from_mesh(me)
    # glTF splits vertices on UV seams; weld by position (UVs live per loop)
    bmesh.ops.remove_doubles(src, verts=src.verts, dist=1e-5)
    cap_l = src.faces.layers.int.get("cap") or src.faces.layers.int.new("cap")
    for f in src.faces:
        f[cap_l] = 0
    up = Vector((0, 0, 1))
    # --- the head: above y = seam_y, then turned by the lean about the hinge
    hb = src.copy()
    bmesh.ops.bisect_plane(hb, geom=list(hb.verts) + list(hb.edges) + list(hb.faces),
                           plane_co=B((0, seam_y, 0)), plane_no=up, clear_inner=True)
    for f in _cap(hb, B((0, seam_y, 0)), up, -1):
        f[hb.faces.layers.int["cap"]] = 1
    G = np.array([(v.co.x, v.co.z, -v.co.y) for v in hb.verts])
    G = rot_yz(G, lean_deg, piv)
    for v, p in zip(hb.verts, G):
        v.co = B(p)
    # --- the base: below the plane the head's underside now lies on
    a = math.radians(lean_deg)
    n_game = (0.0, math.cos(a), math.sin(a))          # up, turned by the lean
    pco = B((0, piv[0], piv[1]))
    pno = Vector((n_game[0], -n_game[2], n_game[1]))
    bb = src.copy()
    bmesh.ops.bisect_plane(bb, geom=list(bb.verts) + list(bb.edges) + list(bb.faces),
                           plane_co=pco, plane_no=pno, clear_outer=True)
    capf = _cap(bb, pco, pno, +1)
    for f in capf:
        f[bb.faces.layers.int["cap"]] = -1
    if stem > 0.0 and capf:
        # OURS: a STEM. The cut face is not left flat: it is extruded up by
        # `stem` (game units) and drawn inset to stem_inset of its width, so a
        # tipping head has solid stone under its chin to the height the nod
        # opens (the pillar's top reaches up inside the head). The stem's
        # sides and top are cap faces (the base cap square's flat stone).
        lay = bb.faces.layers.int["cap"]
        ext = bmesh.ops.extrude_face_region(bb, geom=capf)
        newv = [e for e in ext["geom"] if isinstance(e, bmesh.types.BMVert)]
        newf = [e for e in ext["geom"] if isinstance(e, bmesh.types.BMFace)]
        bmesh.ops.delete(bb, geom=capf, context="FACES_ONLY")
        cx = sum(v.co.x for v in newv) / len(newv)
        cy = sum(v.co.y for v in newv) / len(newv)
        for v in newv:
            v.co.x = cx + (v.co.x - cx) * stem_inset
            v.co.y = cy + (v.co.y - cy) * stem_inset
            v.co.z += stem
        nvs = set(newv)
        uvl = bb.loops.layers.uv.active
        walls = []
        for f in set(f for v in newv for f in v.link_faces):
            if all(v in nvs for v in f.verts):
                f[lay] = -1                      # the stem's top: a cap face
            else:
                walls.append(f)
        # The stem's WALLS carry no cap patch (their normals differ face to
        # face, so they cannot share a square of the object-space normal
        # bake): each takes ONE point of the pillar's own surface, its first bottom
        # corner's UV along the cut edge (the corners of one wall can sit in
        # different UV islands, so they are not averaged), so it draws a flat patch
        # of that stone (colour and baked normal; a whole row of texels
        # stretched up the stem read as bright vertical streaks).
        for f in walls:
            f[lay] = 0
            low = [v for v in f.verts if v not in nvs]
            uvs = []
            for b in low:
                for e in b.link_edges:
                    for g in e.link_faces:
                        if g is not f and g[lay] == 0 and g not in walls and b in g.verts:
                            uvs.append(next(l2 for l2 in g.loops if l2.vert is b)[uvl].uv.copy())
                            break
                    else:
                        continue
                    break
            if uvs:
                for lp in f.loops:
                    lp[uvl].uv = uvs[0]
        bmesh.ops.recalc_face_normals(bb, faces=list(bb.faces))
        print("STEM %.3f tall, inset %.2f, %d verts" % (stem, stem_inset, len(newv)))
    # --- one mesh: head vertices first
    nh = len(hb.verts)
    out = bmesh.new()
    hb.to_mesh(me)
    out.from_mesh(me)
    tmp = me.copy()
    bb.to_mesh(tmp)
    out.from_mesh(tmp)          # from_mesh APPENDS to a non-empty bmesh
    out.to_mesh(me)
    import bpy
    bpy.data.meshes.remove(tmp)
    out.free(); hb.free(); bb.free(); src.free()
    head = np.zeros(len(me.vertices), bool)
    head[:nh] = True
    cap = np.zeros(len(me.polygons), np.int64)
    me.attributes["cap"].data.foreach_get("value", cap)
    print("RIGID_SPLIT seam y %.3f lean %.2f hinge (y %.3f, z %.3f): head verts %d, base verts %d, "
          "cap tris head %d base %d" % (seam_y, lean_deg, piv[0], piv[1], nh, len(head) - nh,
                                       (cap == 1).sum(), (cap == -1).sum()))
    return head, cap


def cap_squares(me, cap, n=2, grid=256):
    """n non-overlapping empty squares of the UV atlas (u0, v0, size) in UV
    units, found on a conservative raster (each face's UV bbox counts as
    used)."""
    uv = me.uv_layers.active.data
    cov = np.zeros((grid, grid), bool)
    for p in me.polygons:
        if cap[p.index] != 0:
            continue
        us = [uv[i].uv for i in p.loop_indices]
        x0, x1 = int(min(u.x for u in us) * grid), int(max(u.x for u in us) * grid) + 1
        y0, y1 = int(min(u.y for u in us) * grid), int(max(u.y for u in us) * grid) + 1
        cov[max(0, y0 - 1):min(grid, y1 + 1), max(0, x0 - 1):min(grid, x1 + 1)] = True
    out = []
    for _ in range(n):
        D = np.zeros((grid, grid), int)
        free = ~cov
        for j in range(grid):
            for i in range(grid):
                if free[j, i]:
                    D[j, i] = 1 + (min(D[j - 1, i], D[j, i - 1], D[j - 1, i - 1]) if i and j else 0)
        j, i = np.unravel_index(D.argmax(), D.shape)
        s = int(D[j, i])
        assert s >= 6, "no room in the atlas for a cap (largest free square %d/%d)" % (s, grid)
        out.append(((i - s + 1) / grid, (j - s + 1) / grid, s / grid))
        cov[j - s + 1:j + 1, i - s + 1:i + 1] = True
    print("CAP_SQUARES", [(round(a, 4), round(b, 4), round(c, 4)) for a, b, c in out])
    # the texels triangles really cover (cell centres inside a UV triangle):
    # where paint_caps may copy stone from
    used = np.zeros((grid, grid), bool)
    for p in me.polygons:
        if cap[p.index] != 0:
            continue
        us = np.array([uv[i].uv[:] for i in p.loop_indices]) * grid
        for t in range(1, len(us) - 1):
            a_, b_, c_ = us[0], us[t], us[t + 1]
            x0, x1 = int(max(0, np.floor(min(a_[0], b_[0], c_[0])))), int(min(grid - 1, np.ceil(max(a_[0], b_[0], c_[0]))))
            y0, y1 = int(max(0, np.floor(min(a_[1], b_[1], c_[1])))), int(min(grid - 1, np.ceil(max(a_[1], b_[1], c_[1]))))
            xs, ys = np.meshgrid(np.arange(x0, x1 + 1) + 0.5, np.arange(y0, y1 + 1) + 0.5)
            d = (b_[1] - c_[1]) * (a_[0] - c_[0]) + (c_[0] - b_[0]) * (a_[1] - c_[1])
            if abs(d) < 1e-12:
                continue
            l1 = ((b_[1] - c_[1]) * (xs - c_[0]) + (c_[0] - b_[0]) * (ys - c_[1])) / d
            l2 = ((c_[1] - a_[1]) * (xs - c_[0]) + (a_[0] - c_[0]) * (ys - c_[1])) / d
            inside = (l1 >= 0) & (l2 >= 0) & (l1 + l2 <= 1)
            used[y0:y1 + 1, x0:x1 + 1] |= inside
    print("CAP_UV_USED %.3f of the atlas" % used.mean())
    return out, used


def map_caps(me, cap, squares):
    """planar (x, z) UVs for the cap faces, each side into its own square
    (inset 15% so filtering never reaches the neighbours)."""
    uv = me.uv_layers.active.data
    for side, (u0, v0, s) in zip((1, -1), squares):
        polys = [p for p in me.polygons if cap[p.index] == side]
        if not polys:
            continue
        pts = np.array([[me.vertices[me.loops[i].vertex_index].co.x, me.vertices[me.loops[i].vertex_index].co.y]
                        for p in polys for i in p.loop_indices])
        lo, hi = pts.min(axis=0), pts.max(axis=0)
        span = max((hi - lo).max(), 1e-6)
        for p in polys:
            p.use_smooth = False
            wall = abs(p.normal.z) < 0.5       # a stem's side: x-y is degenerate
            if wall:
                n = np.array([p.normal.x, p.normal.y])
                n = n / max(np.linalg.norm(n), 1e-9)
                tv = np.array([-n[1], n[0]])
                us = [float(np.dot([me.vertices[me.loops[i].vertex_index].co.x,
                                    me.vertices[me.loops[i].vertex_index].co.y], tv)) for i in p.loop_indices]
                zs = [me.vertices[me.loops[i].vertex_index].co.z for i in p.loop_indices]
                u_lo, z_lo = min(us), min(zs)
                z_span = max(max(zs) - z_lo, 1e-6)
            for k, i in enumerate(p.loop_indices):
                c = me.vertices[me.loops[i].vertex_index].co
                if wall:
                    q = np.array([min((us[k] - u_lo) / span, 1.0), (zs[k] - z_lo) / z_span])
                else:
                    q = (np.array([c.x, c.y]) - lo) / span
                uv[i].uv = (u0 + s * (0.15 + 0.7 * q[0]), v0 + s * (0.15 + 0.7 * q[1]))


# OURS: the cap's colour is the mean of the stone around its cut edge times
# CAP_SHADE - the cut face sits in the head's shadow and faces straight up or
# down, so at the albedo of its neighbours it read as a pale wedge. ESTIMATED
# by eye in game (no original to match: obj082 has no cut face).
CAP_SHADE = 0.75


def _edge_colour(px, me, cap, side):
    """mean albedo at the UVs of the ordinary faces' corners on the cut edge."""
    H, W = px.shape[:2]
    cv = set()
    for p in me.polygons:
        if cap[p.index] == side:
            cv.update(p.vertices)
    uv = me.uv_layers.active.data
    cols = []
    for p in me.polygons:
        if cap[p.index] != 0:
            continue
        for li in p.loop_indices:
            if me.loops[li].vertex_index in cv:
                u, v = uv[li].uv
                x, y = int(np.clip(u * W, 0, W - 1)), int(np.clip(v * H, 0, H - 1))
                cols.append(px[y, x, :3])
    return np.mean(cols, axis=0) if cols else None


def paint_caps(base_im, normal_im, squares, cov, me=None, cap=None, grid=256):
    """fill each cap square of the albedo with a block of the model's own
    stone, recoloured to the stone around that cap's cut edge (x CAP_SHADE),
    and the tangent normal map's with flat (0.5, 0.5, 1). Square k belongs to
    side (+1 head, -1 base)[k], as map_caps lays them out."""
    W, H = base_im.size
    px = np.empty(W * H * 4, np.float32)
    base_im.pixels.foreach_get(px)
    px = px.reshape(H, W, 4)
    cell = W // grid
    small = px[:cell * grid, :cell * grid, :3].reshape(grid, cell, grid, cell, 3).mean(axis=(1, 3))
    luma = small @ np.array([0.299, 0.587, 0.114])
    for side, (u0, v0, s) in zip((1, -1), squares):
        want = _edge_colour(px, me, cap, side) if me is not None else None
        target = float(want @ np.array([0.299, 0.587, 0.114])) if want is not None else np.median(luma[cov])
        n = int(round(s * grid))
        best, where = 1e9, None
        for j in range(0, grid - n, 2):
            for i in range(0, grid - n, 2):
                blk = cov[j:j + n, i:i + n]
                if blk.all():
                    d = abs(luma[j:j + n, i:i + n].mean() - target) + luma[j:j + n, i:i + n].std()
                    if d < best:
                        best, where = d, (j, i)
        assert where is not None, "no fully used block of %d cells to copy for a cap" % n
        j, i = where
        tj, ti = int(round(v0 * grid)), int(round(u0 * grid))
        blk = px[j * cell:(j + n) * cell, i * cell:(i + n) * cell].copy()
        if want is not None:
            gain = want * CAP_SHADE / np.maximum(blk[..., :3].reshape(-1, 3).mean(axis=0), 1e-4)
            blk[..., :3] = np.clip(blk[..., :3] * gain, 0.0, 1.0)
        px[tj * cell:(tj + n) * cell, ti * cell:(ti + n) * cell] = blk
        print("CAP_PAINT side %+d square at cell (%d, %d) from (%d, %d), %d cells, edge colour %s -> mean %s"
              % (side, ti, tj, i, j, n, None if want is None else np.round(want, 3),
                 np.round(blk[..., :3].reshape(-1, 3).mean(axis=0), 3)))
    base_im.pixels.foreach_set(px.ravel())
    base_im.update()
    if normal_im is not None:
        Wn, Hn = normal_im.size
        npx = np.empty(Wn * Hn * 4, np.float32)
        normal_im.pixels.foreach_get(npx)
        npx = npx.reshape(Hn, Wn, 4)
        for (u0, v0, s) in squares:
            npx[int(v0 * Hn):int((v0 + s) * Hn), int(u0 * Wn):int((u0 + s) * Wn), :3] = (0.5, 0.5, 1.0)
        normal_im.pixels.foreach_set(npx.ravel())
        normal_im.update()


def finish_shading(me, cap, angle_deg=50.0):
    """the welded mesh lost glTF's split normals: smooth it with sharp edges
    above angle_deg, caps flat."""
    try:
        me.set_sharpness_by_angle(angle=math.radians(angle_deg))
    except Exception as ex:    # older Blender
        print("set_sharpness_by_angle unavailable:", ex)
    for p in me.polygons:
        p.use_smooth = cap[p.index] == 0
