# Repaint the Ascension BRAVE's outfit to the original sprite's (docs/ascension/
# units.md "The outfit"). Texture-only: the mesh, rig and every clip stay
# Meshy's; only the base-colour texture changes, and bake_unit_vat.py then
# reads the repainted one (--albedo) and finds the tribe mask in it as before.
#
#   /Applications/Blender.app/Contents/MacOS/Blender -b --python \
#     tools/blender/paint_brave_outfit.py -- \
#     --rig ascension/meshy/brave_concept_v1/brave_rigged.glb \
#     --out /tmp/brave_outfit_base.png [--preview sheet.png] [--debug regions.png]
#
# WHAT THE ORIGINAL DRAWS (the brave's stand bank, sprites 188..192 in
# gamedata/sprites.png, VELE body = the blue tribe; tribe_units.json): bare
# torso and arms, black hair with NO band, grey cloth trousers from the waist
# to the ankle, bare brown feet, and the ONLY tribe-ramp pixels (216..223) a
# strip 3 px wide down the middle from the waist to about the knee, on the
# front (dir 0, sprite 188) and the back alike (dir 4, sprite 192): a flap,
# 6 of the 9 rows from waist to ankle.
#
# Meshy's brave wears a blue knee-length kilt and a blue headband. Every texel
# is classified by WHERE IT IS ON THE BODY, not by guessing UV islands (the
# atlas is a few hundred fragments): each triangle is rasterised into UV space
# carrying its rest-pose position and skin weights, so a texel knows its
# height, which side it faces and whether an arm owns it. Then:
#   - waist (the kilt's top) to ankle, not arm: TROUSERS - a muted grey cloth,
#     the original texel's luma kept (normalised per source material, so the
#     kilt's folds and the leg's muscle shading both survive) plus a fine
#     woven grain and a soft painterly mottle, both from 3D position so they
#     run continuously across UV seams;
#   - inside that, |x| < half-width front and back from the waist to the knee:
#     the FLAP, pure tribe blue (the original blue ramp's dark..bright, which
#     bake_unit_vat.py's blueness mask reads as tribe cloth);
#   - the headband: hair (the sprite has none); every other blue texel above
#     the waist is neutralised so the mask can only catch the flap.
# Feet below the ankle keep Meshy's paint (the sprite's feet are bare/brown).
import bpy, sys, os, argparse, math
import numpy as np

argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
ap = argparse.ArgumentParser()
ap.add_argument("--rig", required=True)
ap.add_argument("--out", required=True)
ap.add_argument("--preview", default="")
ap.add_argument("--debug", default="", help="write a false-colour region map")
args = ap.parse_args(argv)

# --- the outfit (sRGB 0..1). Trouser grey: the sprite's trouser pixels are
# palette 0..127 entries that vary by level theme (pal0-0: (91,107,91) ..
# (119,143,119), a sage grey; observed in footage as a cool grey); a muted
# grey with a sage-cool cast sits between them.
TROUSER = np.array([0.40, 0.45, 0.43], dtype=np.float32)
# The original blue tribe ramp's ends (pal 216..223 as drawn on the sprite,
# tribe_units.json recolour_from_rgb): (28,35,112) dark .. (51,63,203) bright.
FLAP_DARK = np.array([28, 35, 112], dtype=np.float32) / 255.0
FLAP_BRIGHT = np.array([60, 74, 214], dtype=np.float32) / 255.0
HAIR = np.array([0.055, 0.050, 0.045], dtype=np.float32)

# Body landmarks are read from the rig's bones (rest pose, Blender frame:
# +Z up, the character faces -Y, his left is +X).
WAIST_FALLBACK = 1.0
FLAP_HALF_W = 0.062      # the sprite's 3 px of a ~9 px hip: ~1/3 of the hips
FLAP_BOTTOM_K = 0.40     # fraction of the knee..ankle span below the knee
FEATHER = 0.006          # model units: the flap's edge antialias

bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=args.rig)
arm = next(o for o in bpy.data.objects if o.type == 'ARMATURE')
mesh = max((o for o in bpy.data.objects if o.type == 'MESH' and o.parent == arm),
           key=lambda o: len(o.data.vertices))
me = mesh.data
mat = me.materials[0]
bsdf = next(n for n in mat.node_tree.nodes if n.type == 'BSDF_PRINCIPLED')
img = next(l.from_node.image for l in mat.node_tree.links
           if l.to_node == bsdf and l.to_socket.name == "Base Color")
N = img.size[0]
src = np.array(img.pixels[:], dtype=np.float32).reshape(N, N, 4)   # sRGB bytes/255
rgb = src[:, :, :3].copy()

bones = {b.name: (arm.matrix_world @ b.head_local) for b in arm.data.bones}
ANKLE = 0.5 * (bones["LeftFoot"].z + bones["RightFoot"].z) + 0.015
KNEE = 0.5 * (bones["LeftLeg"].z + bones["RightLeg"].z)
HIPS = bones["Hips"]
CX, CY = HIPS.x, HIPS.y
FLAP_BOTTOM = KNEE - FLAP_BOTTOM_K * (KNEE - ANKLE)

# ----------------------------------------------------------------- rasterise
mw = mesh.matrix_world
P = np.array([tuple(mw @ v.co) for v in me.vertices], dtype=np.float32)
NRM = np.array([tuple((mw.to_3x3() @ v.normal).normalized()) for v in me.vertices],
               dtype=np.float32)
gi = {g.index: g.name for g in mesh.vertex_groups}
ARM_G = {n for n in gi.values() if any(k in n for k in ("Shoulder", "Arm", "Hand"))}
W_ARM = np.zeros(len(me.vertices), dtype=np.float32)
for v in me.vertices:
    for g in v.groups:
        if gi[g.group] in ARM_G:
            W_ARM[v.index] += g.weight
me.calc_loop_triangles()
uvl = me.uv_layers.active.data

C = 8  # channels: x y z nx ny nz w_arm covered
attr = np.zeros((N, N, C), dtype=np.float32)
for tri in me.loop_triangles:
    vi = list(tri.vertices)
    uv = np.array([tuple(uvl[li].uv) for li in tri.loops], dtype=np.float64) * N - 0.5
    x0, y0 = np.floor(uv.min(0)).astype(int)
    x1, y1 = np.ceil(uv.max(0)).astype(int)
    x0, y0 = max(x0, 0), max(y0, 0)
    x1, y1 = min(x1, N - 1), min(y1, N - 1)
    if x1 < x0 or y1 < y0:
        continue
    gx, gy = np.meshgrid(np.arange(x0, x1 + 1), np.arange(y0, y1 + 1))
    (ax, ay), (bx, by), (cx, cy) = uv
    den = (by - cy) * (ax - cx) + (cx - bx) * (ay - cy)
    if abs(den) < 1e-12:
        continue
    l0 = ((by - cy) * (gx - cx) + (cx - bx) * (gy - cy)) / den
    l1 = ((cy - ay) * (gx - cx) + (ax - cx) * (gy - cy)) / den
    l2 = 1.0 - l0 - l1
    e = -0.6 / max(abs(den) ** 0.5, 1.0)   # a hair of conservative coverage
    ins = (l0 >= e) & (l1 >= e) & (l2 >= e)
    if not ins.any():
        continue
    L = np.stack([l0[ins], l1[ins], l2[ins]], 1)
    vals = np.concatenate([P[vi], NRM[vi], W_ARM[vi][:, None]], 1)   # 3 x 7
    out = L @ vals
    attr[gy[ins], gx[ins], :7] = out
    attr[gy[ins], gx[ins], 7] = 1.0
cov = attr[:, :, 7] > 0
X, Y, Z = attr[:, :, 0], attr[:, :, 1], attr[:, :, 2]
NY = attr[:, :, 4]
WA = attr[:, :, 6]
print("OUTFIT covered %.3f of the atlas" % cov.mean())

# ----------------------------------------------------------------- classify
blue = rgb[:, :, 2] - np.maximum(rgb[:, :, 0], rgb[:, :, 1])
luma = rgb @ np.array([0.299, 0.587, 0.114], dtype=np.float32)
was_blue = cov & (blue > 0.04)
# The kilt's top is the waist: the highest blue below the chest.
kz = Z[was_blue & (Z < HIPS.z + 0.2) & (Z > KNEE) & (WA < 0.3)]
WAIST = float(np.percentile(kz, 99.0)) if kz.size else WAIST_FALLBACK
print("OUTFIT ankle %.3f knee %.3f hips %.3f waist %.3f flap-bottom %.3f"
      % (ANKLE, KNEE, HIPS.z, WAIST, FLAP_BOTTOM))

legs = cov & (Z >= ANKLE) & (Z <= WAIST) & (WA < 0.5)
# Above the waist only the kilt's own blue (a fold riding up) joins the legs.
legs |= was_blue & (Z > WAIST) & (Z < HIPS.z + 0.2) & (WA < 0.5)
headband = was_blue & (Z > 1.3)
stray = was_blue & ~legs & ~headband

# Per-source-material shading: luma / that material's median, so a pale skin
# texel and a dark kilt texel at the same fold both read as the same grey.
skin = legs & ~was_blue & (rgb[:, :, 0] > rgb[:, :, 2] + 0.08)
other = legs & ~was_blue & ~skin
shade = np.ones((N, N), dtype=np.float32)
for sel in (legs & was_blue, skin, other):
    if sel.any():
        shade[sel] = luma[sel] / max(float(np.median(luma[sel])), 1e-3)
shade = np.clip(shade, 0.35, 1.7) ** 0.85


def vnoise(p, f, seed):
    # smooth 3D value noise, deterministic (lattice hash), on (n, 3) points
    q = p * f + seed
    i = np.floor(q).astype(np.int64)
    t = q - i
    t = t * t * (3 - 2 * t)

    def h(ix, iy, iz):
        k = (ix * 73856093) ^ (iy * 19349663) ^ (iz * 83492791) ^ seed * 2654435761
        k = (k ^ (k >> 13)) * 1274126177
        return ((k ^ (k >> 16)) & 0xffff).astype(np.float32) / 65535.0
    out = 0
    for dx in (0, 1):
        for dy in (0, 1):
            for dz in (0, 1):
                w = (t[:, 0] if dx else 1 - t[:, 0]) * (t[:, 1] if dy else 1 - t[:, 1]) \
                    * (t[:, 2] if dz else 1 - t[:, 2])
                out = out + w * h(i[:, 0] + dx, i[:, 1] + dy, i[:, 2] + dz)
    return out


pts = attr[:, :, :3][legs].astype(np.float64)
mottle = (vnoise(pts, 9.0, 7) - 0.5) * 0.16 + (vnoise(pts, 23.0, 11) - 0.5) * 0.08
# a fine weave: two crossed thread directions around the leg, in 3D
ang = np.arctan2(pts[:, 0] - np.where(pts[:, 0] > CX, bones["LeftLeg"].x, bones["RightLeg"].x),
                 pts[:, 1] - CY)
weave = 0.035 * np.sin(pts[:, 2] * 520.0) * np.sin(ang * 26.0)
tone = shade[legs] * (1.0 + mottle + weave)
tint = np.stack([1 + 0.05 * (vnoise(pts, 5.0, 3) - 0.5),
                 np.ones(len(pts)), 1 + 0.06 * (vnoise(pts, 5.0, 5) - 0.5)], 1)
trouser = np.clip(TROUSER[None] * tint * tone[:, None], 0, 1)
# a darker waistband fold just under the waist line
wb = np.clip(1.0 - (WAIST - pts[:, 2]) / 0.035, 0, 1)
trouser *= (1.0 - 0.35 * wb)[:, None]
rgb[legs] = trouser

# The flap: front (y < hips) and back, from the waist to just below the knee.
ax_ = np.abs(X - CX)
fz = np.clip((Z - FLAP_BOTTOM) / FEATHER, 0, 1)
# taper the flap a little toward its hem, like a hanging cloth
fx = np.clip((FLAP_HALF_W * (0.85 + 0.15 * np.clip((Z - FLAP_BOTTOM) / (WAIST - FLAP_BOTTOM), 0, 1))
              - ax_) / FEATHER, 0, 1)
flap_w = (legs.astype(np.float32) * fz * fx)
fl = flap_w > 0
ft = np.clip(0.5 + 0.55 * (shade[fl] - 1.0), 0, 1)
flap_c = FLAP_DARK[None] + (FLAP_BRIGHT - FLAP_DARK)[None] * ft[:, None]
rgb[fl] = rgb[fl] * (1 - flap_w[fl][:, None]) + flap_c * flap_w[fl][:, None]

# The headband becomes hair, keeping its luma variation a little.
if headband.any():
    hs = np.clip(luma[headband] / max(float(np.median(luma[headband])), 1e-3), 0.5, 2.0)
    rgb[headband] = np.clip(HAIR[None] * hs[:, None] * 1.4, 0, 1)
# Any other blue left on the body is desaturated, so only the flap is tribe.
if stray.any():
    g = luma[stray][:, None]
    rgb[stray] = np.repeat(g, 3, 1)
print("OUTFIT texels: legs %d flap %d headband %d stray %d"
      % (legs.sum(), fl.sum(), headband.sum(), stray.sum()))

# ----------------------------------------------------------------- pad islands
# Fill uncovered texels from their covered neighbours (repeated dilation), so
# the downsized texture's filtering never pulls old blue across a seam.
known = cov.copy()
for _ in range(24):
    if known.all():
        break
    acc = np.zeros_like(rgb)
    cnt = np.zeros((N, N), dtype=np.float32)
    for dy, dx in ((0, 1), (0, -1), (1, 0), (-1, 0)):
        k = np.roll(known, (dy, dx), (0, 1))
        acc += np.roll(rgb, (dy, dx), (0, 1)) * k[:, :, None]
        cnt += k
    grow = ~known & (cnt > 0)
    rgb[grow] = acc[grow] / cnt[grow][:, None]
    known |= grow
# Texels no triangle reaches keep nothing of Meshy's paint (its blue there
# would read as tribe mask in the bake's census): a neutral dark grey.
rgb[~known] = 0.2

out = src.copy()
out[:, :, :3] = rgb
oi = bpy.data.images.new("brave_outfit", N, N, alpha=True)
oi.pixels = out.ravel()
oi.filepath_raw = args.out
oi.file_format = 'PNG'
oi.save()
print("OUTFIT wrote", args.out)

if args.debug:
    d = np.zeros((N, N, 4), dtype=np.float32)
    d[:, :, 3] = 1
    d[cov, :3] = 0.2
    d[legs, :3] = (0.5, 0.5, 0.5)
    d[fl, :3] = (0.1, 0.2, 1.0)
    d[headband, :3] = (1.0, 0.2, 0.2)
    d[stray, :3] = (1.0, 1.0, 0.0)
    di = bpy.data.images.new("dbg", N, N, alpha=True)
    di.pixels = d.ravel()
    di.filepath_raw = args.debug
    di.file_format = 'PNG'
    di.save()

# ----------------------------------------------------------------- preview
if args.preview:
    img.pixels = out.ravel()          # paint the model with the new texture
    img.update()
    sc = bpy.context.scene
    sc.render.engine = 'BLENDER_WORKBENCH'
    sc.display.shading.light = 'FLAT'
    sc.display.shading.color_type = 'TEXTURE'
    sc.view_settings.view_transform = 'Standard'   # texel colours as stored
    sc.render.resolution_x, sc.render.resolution_y = 360, 560
    sc.render.film_transparent = False
    sc.world = bpy.data.worlds.new("w") if not sc.world else sc.world
    cam = bpy.data.cameras.new("c")
    cam.type = 'ORTHO'
    cam.ortho_scale = 1.95
    co = bpy.data.objects.new("c", cam)
    sc.collection.objects.link(co)
    sc.camera = co
    for o in bpy.data.objects:
        if o.type == 'MESH' and o != mesh:
            o.hide_render = True
    frames = []
    base = os.path.splitext(args.preview)[0]
    for k, yaw in enumerate((0, 90, 180, 35)):
        a = math.radians(yaw)
        co.location = (4 * math.sin(a), -4 * math.cos(a), 0.88)
        co.rotation_euler = (math.radians(90), 0, a)
        f = "%s_%d.png" % (base, k)
        sc.render.filepath = f
        bpy.ops.render.render(write_still=True)
        frames.append(f)
    ims = []
    for f in frames:
        im = bpy.data.images.load(f)
        ims.append(np.array(im.pixels[:], dtype=np.float32).reshape(560, 360, 4))
    sheet = np.concatenate(ims, 1)
    si = bpy.data.images.new("sheet", sheet.shape[1], sheet.shape[0], alpha=True)
    si.pixels = sheet.ravel()
    si.filepath_raw = args.preview
    si.file_format = 'PNG'
    si.save()
    for f in frames:
        os.remove(f)
    print("OUTFIT preview", args.preview)
