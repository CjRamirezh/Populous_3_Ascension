#!/usr/bin/env python3
"""Synthetic HEAVIER people for the draw-cost bench (docs/ascension/README.md
"Budgets", "People (VAT)"). NOT an art step: the output is bench data only and
is never shipped (bench/ is gitignored; tools/bench_units.sh regenerates it).

    tools/multiply_unit_vat.py <src_dir> <out_dir> <factor> <unit> [<unit> ...]
    tools/multiply_unit_vat.py ascension_data/units bench/units_x2 2 brave warrior

Reads a baked unit (render/UnitModels.gd's files, written by
tools/blender/bake_unit_vat.py):

  <unit>_mesh.bin  u32 nverts, u32 nidx, f32 pos[nv*3], f32 uv[nv*2],
                   f32 vat_column[nv], i32 idx[ni]
  <unit>_vat.bin   RGBA half-float positions W x H (row = baked frame,
                   column = welded vertex), then RGBA8 normals W x H
  <unit>.json      vat_width W, vat_height H, mesh_vertices, triangles, files

and writes the same files with about `factor` times the triangles, by
LONGEST-EDGE BISECTION: the longest edge (by rest position, edges keyed by VAT
column so a UV seam is one edge) is split at its midpoint, which turns each of
its triangles into two - no T-junctions, so no cracks. Every split adds one NEW
VAT COLUMN, the average of its two end columns in every baked row (positions
averaged; normals averaged and renormalised), so every new vertex still
animates and the VAT stays one column per welded vertex: width = columns. A
midpoint of two skinned vertices is exactly their average for a rigid part and
close to it under linear blend skinning; this is draw-cost data, it only has to
move like the body does.

A GPU caps a texture side at 16384, so ~16k welded vertices is a hard limit
for a VAT unit; the tool refuses to write past it. Stdlib only (runs on the
owner's Mac with no numpy).
"""
import heapq
import json
import math
import os
import shutil
import struct
import sys

MAX_TEX = 16384


def read_mesh(p):
    b = open(p, "rb").read()
    nv, ni = struct.unpack_from("<II", b, 0)
    o = 8
    pos = list(struct.unpack_from("<%df" % (nv * 3), b, o)); o += nv * 12
    uv = list(struct.unpack_from("<%df" % (nv * 2), b, o)); o += nv * 8
    col = list(struct.unpack_from("<%df" % nv, b, o)); o += nv * 4
    idx = list(struct.unpack_from("<%di" % ni, b, o))
    return pos, uv, col, idx


def write_mesh(p, pos, uv, col, idx):
    nv = len(col)
    with open(p, "wb") as f:
        f.write(struct.pack("<II", nv, len(idx)))
        f.write(struct.pack("<%df" % (nv * 3), *pos))
        f.write(struct.pack("<%df" % (nv * 2), *uv))
        f.write(struct.pack("<%df" % nv, *col))
        f.write(struct.pack("<%di" % len(idx), *idx))


def read_vat(p, w, h):
    b = open(p, "rb").read()
    if len(b) != w * h * 12:
        raise SystemExit("%s: %d bytes, want %d (W %d x H %d x 12)" % (p, len(b), w * h * 12, w, h))
    return b[:w * h * 8], b[w * h * 8:]


def subdivide(pos, uv, col, idx, w, factor):
    """Longest-edge bisection to round(factor * triangles). Returns the new
    mesh arrays and the list of new columns as (col_a, col_b) pairs, in order
    (a pair may name an earlier new column, so they must be built in order)."""
    tris = [[idx[i], idx[i + 1], idx[i + 2]] for i in range(0, len(idx), 3)]
    target = int(round(factor * len(tris)))
    vcol = [int(c + 0.5) for c in col]
    # rest position per COLUMN (any mesh vertex of that column; welded = same point)
    cpos = {}
    for v, c in enumerate(vcol):
        cpos.setdefault(c, (pos[3 * v], pos[3 * v + 1], pos[3 * v + 2]))
    edges = {}                              # (ca, cb) sorted -> set of tri ids
    heap = []

    def ekey(a, b):
        ca, cb = vcol[a], vcol[b]
        return (ca, cb) if ca < cb else (cb, ca)

    def elen(k):
        p, q = cpos[k[0]], cpos[k[1]]
        return math.dist(p, q)

    def add_tri(t):
        tris_alive[t] = True
        a, b, c = tris[t]
        for x, y in ((a, b), (b, c), (c, a)):
            k = ekey(x, y)
            if k[0] == k[1]:
                continue
            s = edges.get(k)
            if s is None:
                s = edges[k] = set()
                heapq.heappush(heap, (-elen(k), k))
            s.add(t)

    def drop_tri(t):
        tris_alive[t] = False
        a, b, c = tris[t]
        for x, y in ((a, b), (b, c), (c, a)):
            k = ekey(x, y)
            s = edges.get(k)
            if s is not None:
                s.discard(t)
                if not s:
                    del edges[k]

    tris_alive = [False] * len(tris)
    for t in range(len(tris)):
        add_tri(t)
    alive = len(tris)
    new_cols = []
    while alive < target and heap:
        _, k = heapq.heappop(heap)
        s = edges.get(k)
        if not s:
            continue                         # stale heap entry
        nc = w + len(new_cols)
        if nc >= MAX_TEX:
            raise SystemExit("VAT would pass %d columns (GPU texture limit) at %d triangles" % (MAX_TEX, alive))
        new_cols.append(k)
        cpos[nc] = tuple((cpos[k[0]][i] + cpos[k[1]][i]) * 0.5 for i in range(3))
        mids = {}                            # (mesh va, mesh vb) sorted -> new mesh vertex
        for t in list(s):
            tri = tris[t]
            # rotate so the split edge is tri[0]-tri[1]
            for r in range(3):
                a, b = tri[r], tri[(r + 1) % 3]
                if ekey(a, b) == k:
                    o = tri[(r + 2) % 3]
                    break
            mk = (a, b) if a < b else (b, a)
            m = mids.get(mk)
            if m is None:
                m = len(vcol)
                vcol.append(nc)
                col.append(float(nc))
                for i in range(3):
                    pos.append((pos[3 * a + i] + pos[3 * b + i]) * 0.5)
                for i in range(2):
                    uv.append((uv[2 * a + i] + uv[2 * b + i]) * 0.5)
                mids[mk] = m
            drop_tri(t)
            tris[t] = [a, m, o]
            add_tri(t)
            tris.append([m, b, o])
            tris_alive.append(False)
            add_tri(len(tris) - 1)
            alive += 1
    out_idx = []
    for t, tri in enumerate(tris):
        if tris_alive[t]:
            out_idx.extend(tri)
    return pos, uv, col, out_idx, new_cols


def widen_vat(pos_b, nrm_b, w, h, new_cols):
    w2 = w + len(new_cols)
    pos_out = bytearray()
    nrm_out = bytearray()
    for r in range(h):
        row = list(struct.unpack_from("<%de" % (w * 4), pos_b, r * w * 8))
        nrow = list(nrm_b[r * w * 4:(r + 1) * w * 4])
        for (ca, cb) in new_cols:
            ia, ib = ca * 4, cb * 4
            row.extend([(row[ia + i] + row[ib + i]) * 0.5 for i in range(4)])
            n = [(nrow[ia + i] + nrow[ib + i]) / 255.0 - 1.0 for i in range(3)]
            ln = math.sqrt(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]) or 1.0
            nrow.extend([int(round((n[i] / ln * 0.5 + 0.5) * 255.0)) for i in range(3)])
            nrow.append((nrow[ia + 3] + nrow[ib + 3]) // 2)
        pos_out += struct.pack("<%de" % (w2 * 4), *row)
        nrm_out += bytes(nrow)
    return bytes(pos_out) + bytes(nrm_out), w2


def multiply_unit(src, out, unit, factor):
    info = json.load(open(os.path.join(src, unit + ".json")))
    fl = info["files"]
    w, h = int(info["vat_width"]), int(info["vat_height"])
    pos, uv, col, idx = read_mesh(os.path.join(src, fl["mesh"]))
    pos_b, nrm_b = read_vat(os.path.join(src, fl["vat"]), w, h)
    t0 = len(idx) // 3
    pos, uv, col, idx, new_cols = subdivide(pos, uv, col, idx, w, factor)
    vat, w2 = widen_vat(pos_b, nrm_b, w, h, new_cols)
    assert max(int(c + 0.5) for c in col) == w2 - 1 or not new_cols
    os.makedirs(out, exist_ok=True)
    write_mesh(os.path.join(out, fl["mesh"]), pos, uv, col, idx)
    open(os.path.join(out, fl["vat"]), "wb").write(vat)
    for k in ("albedo",):
        shutil.copyfile(os.path.join(src, fl[k]), os.path.join(out, fl[k]))
    shutil.copyfile(os.path.join(src, unit + "_clips.json"), os.path.join(out, unit + "_clips.json"))
    info["vat_width"] = w2
    info["mesh_vertices"] = len(col)
    info["triangles"] = len(idx) // 3
    info["bench_variant"] = {"factor": factor, "tool": "tools/multiply_unit_vat.py",
                             "base_triangles": t0, "base_vat_width": w}
    json.dump(info, open(os.path.join(out, unit + ".json"), "w"), indent=1)
    return {"unit": unit, "factor": factor, "triangles": len(idx) // 3, "base_triangles": t0,
            "mesh_vertices": len(col), "vat_width": w2, "base_vat_width": w, "vat_height": h,
            "vat_mb": round(len(vat) / 1048576.0, 1)}


def main(argv):
    if len(argv) < 5:
        print(__doc__)
        return 2
    src, out, factor = argv[1], argv[2], float(argv[3])
    for u in argv[4:]:
        r = multiply_unit(src, out, u, factor)
        print("MULTIPLY_UNIT unit=%(unit)s x%(factor)g triangles=%(base_triangles)d->%(triangles)d "
              "mesh_vertices=%(mesh_vertices)d vat=%(base_vat_width)d->%(vat_width)dx%(vat_height)d "
              "vat_mb=%(vat_mb)s" % r)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
