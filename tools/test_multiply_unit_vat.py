#!/usr/bin/env python3
"""Self-contained test of tools/multiply_unit_vat.py (CLAUDE.md rule 6): a
synthetic two-triangle unit with a UV seam down its diagonal goes through the
real file readers/writers, and the result must keep one VAT column per welded
vertex, index only valid vertices, average its new columns row by row, and
round-trip through the binary formats UnitModels.gd reads."""
import json
import math
import os
import struct
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import multiply_unit_vat as M  # noqa: E402

fails = 0


def check(cond, msg):
    global fails
    if not cond:
        fails += 1
        print("FAIL:", msg)


def build(d):
    # quad 0..3 as 4 columns, but 6 mesh vertices: the diagonal (cols 0,2) is a
    # UV seam, so each triangle owns its own copy of cols 0 and 2.
    cols = [0, 1, 2, 0, 2, 3]
    P = {0: (0, 0, 0), 1: (1, 0, 0), 2: (1, 1, 0), 3: (0, 1, 0)}
    pos, uv = [], []
    for i, c in enumerate(cols):
        pos.extend(P[c])
        uv.extend((P[c][0] * 0.5 + (0.5 if i >= 3 else 0.0), P[c][1]))
    idx = [0, 1, 2, 3, 4, 5]
    M.write_mesh(os.path.join(d, "u_mesh.bin"), pos, uv, [float(c) for c in cols], idx)
    w, h = 4, 3
    pb, nb = bytearray(), bytearray()
    for r in range(h):
        for c in range(w):
            x, y, z = P[c]
            pb += struct.pack("<4e", x + r, y, z, 1.0)      # each row shifts x by the row
            nb += bytes((128, 255, 128, 255))
    open(os.path.join(d, "u_vat.bin"), "wb").write(bytes(pb) + bytes(nb))
    open(os.path.join(d, "u_albedo.png"), "wb").write(b"\x89PNG fake")
    json.dump({"unit": "u"}, open(os.path.join(d, "u_clips.json"), "w"))
    json.dump({"unit": "u", "vat_width": w, "vat_height": h, "mesh_vertices": 6, "triangles": 2,
               "files": {"mesh": "u_mesh.bin", "vat": "u_vat.bin", "albedo": "u_albedo.png"}},
              open(os.path.join(d, "u.json"), "w"))


with tempfile.TemporaryDirectory() as td:
    src, out = os.path.join(td, "src"), os.path.join(td, "out")
    os.makedirs(src)
    build(src)
    r = M.multiply_unit(src, out, "u", 2.5)
    info = json.load(open(os.path.join(out, "u.json")))
    pos, uv, col, idx = M.read_mesh(os.path.join(out, "u_mesh.bin"))
    w, h = info["vat_width"], info["vat_height"]
    check(info["triangles"] == len(idx) // 3 == 5, "2 -> 5 triangles at x2.5, got %d" % (len(idx) // 3))
    check(info["mesh_vertices"] == len(col), "mesh_vertices matches the mesh")
    ci = sorted(set(int(c + 0.5) for c in col))
    check(ci == list(range(w)), "one VAT column per welded vertex: cols %s, width %d" % (ci, w))
    check(all(0 <= i < len(col) for i in idx), "indices in range")
    check(os.path.getsize(os.path.join(out, "u_vat.bin")) == w * h * 12, "VAT bytes = W*H*12")
    pb, nb = M.read_vat(os.path.join(out, "u_vat.bin"), w, h)
    # first split is the seam diagonal (the longest edge, cols 0-2): column 4 is its midpoint
    for row in range(h):
        p4 = struct.unpack_from("<4e", pb, (row * w + 4) * 8)
        check(abs(p4[0] - (0.5 + row)) < 1e-3 and abs(p4[1] - 0.5) < 1e-3,
              "row %d: new column 4 = midpoint of cols 0,2 (got %s)" % (row, p4[:2]))
    # the seam stays a seam: the diagonal midpoint has two mesh vertices with different UVs
    m4 = [v for v, c in enumerate(col) if int(c + 0.5) == 4]
    check(len(m4) == 2 and uv[2 * m4[0]] != uv[2 * m4[1]], "seam midpoint duplicated per UV side")
    # every vertex's rest position matches its VAT row-0 column (it animates with its column)
    for v, c in enumerate(col):
        p = struct.unpack_from("<4e", pb, int(c + 0.5) * 8)
        check(math.dist(p[:3], pos[3 * v:3 * v + 3]) < 1e-3, "vertex %d rest == VAT row 0" % v)
    # normals stay unit length
    n = nb[4 * 4:4 * 4 + 3]
    check(abs(math.sqrt(sum((b / 255 * 2 - 1) ** 2 for b in n)) - 1.0) < 0.02, "normal unit length")
    check(info["bench_variant"]["base_triangles"] == 2, "provenance recorded")
    # the texture limit is enforced
    try:
        M.MAX_TEX, old = 5, M.MAX_TEX
        M.multiply_unit(src, os.path.join(td, "o2"), "u", 4)
        check(False, "MAX_TEX not enforced")
    except SystemExit:
        pass
    finally:
        M.MAX_TEX = old

print("test_multiply_unit_vat: %s" % ("OK" if fails == 0 else "%d FAILED" % fails))
sys.exit(1 if fails else 0)
