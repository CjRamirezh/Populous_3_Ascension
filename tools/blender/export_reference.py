#!/usr/bin/env python3
"""Export one ORIGINAL model as a .glb in the game's frame, for Blender.

    python3 tools/blender/export_reference.py obj145 ascension/reference/obj145.glb

The geometry is tools/gallery_models.py's Model, i.e. exactly what
render/ModelLoader.gd hands Godot: centred on x/z over the vertex bbox, base at
y = 0, one unit = one grid cell (OBJS scale / 65536), mirrored in x with the
winding reversed, split by material (keyed fence faces included). An Ascension
model built in this frame drops into the same building node with no offset.
Used by the fit_meshy_*.py scripts for the original each Meshy model is fitted to.

    python3 tools/blender/export_reference.py --faces out.json obj145 obj146 ...

writes every drawn face of those models as polygons in the SAME frame (mirrored,
centred, cells), each with its 32 px texture tile on the page (`tile`, column
and row of texpage-0's 34 px cells, or null) and its corner UVs within that tile
(0..1, v down). The Ascension builder reads these to rebuild each original face
by what it is (roof, wall, fence, rope ...) and to keep every emblem where the
original paints it. Pick-only faces (`pop_pick`) are left out, as ModelLoader does.

    python3 tools/blender/export_reference.py --morph out.json obj190 obj191 obj192 obj193

writes a morph0 animation: the BASE's faces (with their local vertex indices)
and every keyframe's vertex positions, all in the base's frame - what
ModelLoader.mesh_with_morphs blends between. Used by
tools/blender/make_monuments_ascension.py.
"""
import json
import os
import sys

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
sys.path.insert(0, os.path.join(ROOT, "tools"))

import gallery_models as G  # noqa: E402
from PIL import Image        # noqa: E402


def main(name, out, world=0):
    gd = os.path.join(ROOT, "gamedata", "models")
    G._kd = {k: v["Kd"] for k, v in G.parse_mtl(os.path.join(gd, "models.mtl")).items()
             if "Kd" in v}
    atlas = Image.open(os.path.join(gd, "texpage-0.png")).convert("RGBA")
    verts, uvs, objs = G.parse_obj(os.path.join(gd, "models0-%d.obj" % world))
    scales = json.load(open(os.path.join(gd, "models0-%d_scales.json" % world)))["scales"]
    m = G.Model(name, objs[name], verts, uvs, scales.get(name, 0))
    tex = m.build_texture(atlas)
    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    G.write_glb(out, m, tex, {"world": world, "object": name, "mirrored_x": True,
                              "units": "grid cells", "source": "models0-%d.obj" % world})
    print("reference %s: %d tris, bbox %s..%s -> %s" % (name, m.ntri, m.lo.round(3),
                                                        m.hi.round(3), out))


def faces(names, out, world=0):
    gd = os.path.join(ROOT, "gamedata", "models")
    atlas = Image.open(os.path.join(gd, "texpage-0.png"))
    W, H = atlas.size
    verts, uvs, objs = G.parse_obj(os.path.join(gd, "models0-%d.obj" % world))
    scales = json.load(open(os.path.join(gd, "models0-%d_scales.json" % world)))["scales"]
    doc = {"world": world, "frame": "ModelLoader (mirrored x, centred x/z, base y=0, cells)",
           "models": {}}
    for name in names:
        fl = objs[name]
        used = [verts[v - 1] for m, f in fl if m != "pop_pick" for v, _ in f]
        xs = [p[0] for p in used]; ys = [p[1] for p in used]; zs = [p[2] for p in used]
        ox, oy, oz = (min(xs) + max(xs)) / 2, min(ys), (min(zs) + max(zs)) / 2
        k = scales[name] / 65536.0
        out_faces = []
        for mat, f in fl:
            if mat == "pop_pick":
                continue
            # the same transform as gallery_models.Model.tr (ModelLoader._mirror)
            pts = [[-(verts[v - 1][0] - ox) * k, (verts[v - 1][1] - oy) * k,
                    (verts[v - 1][2] - oz) * k] for v, _ in f]
            ts = [uvs[t - 1] for _, t in f if 0 < t <= len(uvs)]
            tile, tuv = None, None
            if len(ts) == len(f):
                cx = int(sum(u for u, _ in ts) / len(ts) * W // G.CELL_PX)
                cy = int(sum(1 - v for _, v in ts) / len(ts) * H // G.CELL_PX)
                tile = [cx, cy]
                tuv = [[min(1.0, max(0.0, (u * W - cx * G.CELL_PX - 1) / 32.0)),
                        min(1.0, max(0.0, ((1 - v) * H - cy * G.CELL_PX - 1) / 32.0))]
                       for u, v in ts]
            out_faces.append({"mat": mat, "tile": tile, "p": pts, "uv": tuv})
        doc["models"][name] = out_faces
    with open(out, "w") as fh:
        json.dump(doc, fh)
    print("faces: %d models -> %s" % (len(names), out))


def morph(base, frames, out, world=0):
    """--morph: a morph0 animation's BASE faces plus every keyframe's vertex
    positions, all in the BASE's frame (ModelLoader.mesh_with_morphs: the
    keyframes share the base's vertex count and order, and each blend shape is
    `mirror((frame_v - base_v) * scale)` around the base's origin). Each face
    carries its LOCAL vertex indices (`vi`), so a builder can carry any point
    on a face into a keyframe by interpolating its corners' positions."""
    gd = os.path.join(ROOT, "gamedata", "models")
    atlas = Image.open(os.path.join(gd, "texpage-0.png"))
    W, H = atlas.size
    verts, uvs, objs = G.parse_obj(os.path.join(gd, "models0-%d.obj" % world))
    scales = json.load(open(os.path.join(gd, "models0-%d_scales.json" % world)))["scales"]

    def vbase(name):
        return min(v for _, f in objs[name] for v, _ in f)

    fl = objs[base]
    b0 = vbase(base)
    nv = max(v for _, f in fl for v, _ in f) - b0 + 1
    used = [verts[v - 1] for m, f in fl if m != "pop_pick" for v, _ in f]
    xs = [p[0] for p in used]; ys = [p[1] for p in used]; zs = [p[2] for p in used]
    ox, oy, oz = (min(xs) + max(xs)) / 2, min(ys), (min(zs) + max(zs)) / 2
    k = scales[base] / 65536.0

    def tr(p):
        return [-(p[0] - ox) * k, (p[1] - oy) * k, (p[2] - oz) * k]

    faces_out = []
    for mat, f in fl:
        if mat == "pop_pick":
            continue
        ts = [uvs[t - 1] for _, t in f if 0 < t <= len(uvs)]
        tile, tuv = None, None
        if len(ts) == len(f):
            cx = int(sum(u for u, _ in ts) / len(ts) * W // G.CELL_PX)
            cy = int(sum(1 - v for _, v in ts) / len(ts) * H // G.CELL_PX)
            tile = [cx, cy]
            tuv = [[min(1.0, max(0.0, (u * W - cx * G.CELL_PX - 1) / 32.0)),
                    min(1.0, max(0.0, ((1 - v) * H - cy * G.CELL_PX - 1) / 32.0))]
                   for u, v in ts]
        faces_out.append({"mat": mat, "tile": tile, "vi": [v - b0 for v, _ in f],
                          "p": [tr(verts[v - 1]) for v, _ in f], "uv": tuv})
    doc = {"base": base, "frame": "ModelLoader (mirrored x, centred x/z on the base, base y=0, cells)",
           "verts": [tr(verts[b0 - 1 + i]) for i in range(nv)], "faces": faces_out,
           "frames": {}}
    for fr in frames:
        f0 = vbase(fr)
        doc["frames"][fr] = [tr(verts[f0 - 1 + i]) for i in range(nv)]
    with open(out, "w") as fh:
        json.dump(doc, fh)
    print("morph: %s + %s -> %s (%d verts, %d faces)" % (base, frames, out, nv, len(faces_out)))


if __name__ == "__main__":
    if sys.argv[1] == "--morph":
        # --morph out.json base frame1 frame2 ...
        morph(sys.argv[3], sys.argv[4:], sys.argv[2])
        sys.exit(0)
    if sys.argv[1] == "--faces":
        faces(sys.argv[3:], sys.argv[2])
        sys.exit(0)
    main(sys.argv[1], sys.argv[2], int(sys.argv[3]) if len(sys.argv) > 3 else 0)
