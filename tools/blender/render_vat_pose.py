# Render poses of a BAKED Ascension unit (ascension_data/units/<unit>_*)
# in Blender, straight from what the game loads: the static mesh, one VAT row
# per pose and the albedo (its alpha, the tribe mask, is ignored - this shows
# the blue tribe). For turnarounds and close-ups of what bake_unit_vat.py wrote;
# the bake's own --preview is a vertex splat.
#
#   Blender -b --python tools/blender/render_vat_pose.py -- \
#       --unit shaman --dir ascension_data/units --out /tmp/shaman \
#       --pose stand:0 --pose cast:0.8 --angles 0,45,90,135,180,225,270,315 \
#       [--zoom 1.3] [--centre 0.5] [--size 360x420]
#
# --pose CLIP:PHASE picks the row (phase 0..1 through the clip's rows). Each
# pose x angle renders <out>_<clip>_<angle>.png (angle 0 = her front: the
# model faces +Z in Godot, -Y in Blender). --zoom is the ortho scale in model
# heights; --centre the camera's height in model heights (with --look-x, a
# sideways offset, for a close-up on the hand).
import bpy, sys, json, os, math, struct, argparse
import numpy as np

argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
ap = argparse.ArgumentParser()
ap.add_argument("--unit", required=True)
ap.add_argument("--dir", required=True)
ap.add_argument("--out", required=True)
ap.add_argument("--pose", action="append", default=[])
ap.add_argument("--angles", default="0")
ap.add_argument("--zoom", type=float, default=1.3)
ap.add_argument("--centre", type=float, default=0.5)
ap.add_argument("--look-x", type=float, default=0.0)
ap.add_argument("--size", default="360x420")
args = ap.parse_args(argv)

d = args.dir
info = json.load(open(os.path.join(d, args.unit + ".json")))
W, H = info["vat_width"], info["vat_height"]
raw = open(os.path.join(d, info["files"]["vat"]), "rb").read()
pos = np.frombuffer(raw[:W * H * 8], dtype=np.float16).reshape(H, W, 4)[:, :, :3].astype(np.float32)
b = open(os.path.join(d, info["files"]["mesh"]), "rb").read()
nv, ni = struct.unpack("<II", b[:8])
o = 8
o += nv * 12                                   # rest positions (unused: the VAT row is the pose)
uv = np.frombuffer(b[o:o + nv * 8], dtype=np.float32).reshape(nv, 2); o += nv * 8
col = np.frombuffer(b[o:o + nv * 4], dtype=np.float32).astype(np.int64); o += nv * 4
idx = np.frombuffer(b[o:o + ni * 4], dtype=np.uint32).reshape(-1, 3)

bpy.ops.wm.read_factory_settings(use_empty=True)
sc = bpy.context.scene
sc.render.engine = 'BLENDER_WORKBENCH'
sc.display.shading.light = 'STUDIO'
sc.display.shading.color_type = 'TEXTURE'
rx, ry = (int(v) for v in args.size.split("x"))
sc.render.resolution_x, sc.render.resolution_y = rx, ry
sc.render.film_transparent = False
sc.world = bpy.data.worlds.new("w")
sc.world.color = (0.32, 0.30, 0.27)

img = bpy.data.images.load(os.path.abspath(os.path.join(d, info["files"]["albedo"])))
img.alpha_mode = 'NONE'
mat = bpy.data.materials.new("vat")
mat.use_nodes = True
bsdf = next(n for n in mat.node_tree.nodes if n.type == 'BSDF_PRINCIPLED')
tex = mat.node_tree.nodes.new("ShaderNodeTexImage")
tex.image = img
mat.node_tree.links.new(tex.outputs["Color"], bsdf.inputs["Base Color"])

cam = bpy.data.objects.new("cam", bpy.data.cameras.new("cam"))
sc.collection.objects.link(cam)
sc.camera = cam
cam.data.type = 'ORTHO'
cam.data.ortho_scale = args.zoom

for spec in args.pose:
    name, ph = spec.split(":")
    c = info["clips"][name]
    row = c["row"] + min(c["frames"] - 1, int(round(float(ph) * (c["frames"] - (0 if c["loop"] else 1)))))
    p = pos[row][col]                                     # per mesh vertex, Godot frame
    verts = [(float(x), float(-z), float(y)) for x, y, z in p]
    faces = [(int(t[0]), int(t[2]), int(t[1])) for t in idx]   # back to Blender's winding
    me = bpy.data.meshes.new(name)
    me.from_pydata(verts, [], faces)
    uvl = me.uv_layers.new()
    for poly in me.polygons:
        for li in poly.loop_indices:
            v = me.loops[li].vertex_index
            uvl.data[li].uv = (float(uv[v, 0]), 1.0 - float(uv[v, 1]))
    me.materials.append(mat)
    for poly in me.polygons:
        poly.use_smooth = True
    ob = bpy.data.objects.new(name, me)
    sc.collection.objects.link(ob)
    for a in [float(x) for x in args.angles.split(",")]:
        r = math.radians(a)
        # orbit about the model: angle 0 looks at her front (-Y) from -Y
        cam.location = (args.look_x + 4 * math.sin(r), -4 * math.cos(r), args.centre)
        cam.rotation_euler = (math.radians(90), 0, r)
        sc.render.filepath = "%s_%s_%03d.png" % (args.out, name, int(a))
        bpy.ops.render.render(write_still=True)
    bpy.data.objects.remove(ob, do_unlink=True)
print("VATPOSE_DONE")
