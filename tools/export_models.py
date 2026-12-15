#!/usr/bin/env python3
"""Export decoded Populous model VERTEX data as OBJ point clouds.

    tools/export_models.py <extracted-game-dir> [out-dir]

PNTS*.DAT is decoded and CONFIRMED: int16 (x, y, z) triples. FACS*.DAT (the
face/triangle data) is NOT yet decoded, so these are point clouds, not solid
meshes — openable in Blender (File > Import > Wavefront OBJ) to inspect the
real geometry, but not yet renderable as surfaces.

See docs/formats/models.md for what has been tried.
"""
import os
import struct
import sys


def export(pnts_path, out_path, first=0, count=0):
    d = open(pnts_path, "rb").read()
    v = struct.unpack("<%dh" % (len(d) // 2), d)
    pts = [(v[i], v[i + 1], v[i + 2]) for i in range(0, len(v) - 2, 3)]
    if count:
        pts = pts[first:first + count]
    with open(out_path, "w") as f:
        f.write("# Populous vertex data from %s\n" % os.path.basename(pnts_path))
        f.write("# %d vertices. Faces NOT included: FACS is undecoded.\n" % len(pts))
        for (x, y, z) in pts:
            # Godot/Blender are Y-up; the source appears to be too.
            f.write("v %d %d %d\n" % (x, y, z))
    return len(pts)


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    game = sys.argv[1]
    out = sys.argv[2] if len(sys.argv) > 2 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "..", "gamedata", "models")
    out = os.path.abspath(out)
    os.makedirs(out, exist_ok=True)
    for name in ("PNTS0-0.DAT", "Pnts0-8.dat"):
        src = os.path.join(game, "objects", name)
        if not os.path.exists(src):
            continue
        dst = os.path.join(out, os.path.splitext(name)[0].lower() + ".obj")
        n = export(src, dst)
        print("%-14s -> %s (%d vertices)" % (name, os.path.basename(dst), n))
    print("\nOpen in Blender: File > Import > Wavefront (.obj)")
    print("These are POINT CLOUDS - FACS (faces) is still undecoded.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
