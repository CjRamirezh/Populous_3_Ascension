# Meshy staff step 1 of 4 - fill the empty ring with a blue gem.
#   Blender -b -P tools/blender/staff_add_gem.py -- staff_meshy.glb staff_gem.glb
# Blender: find the empty ring in the staff head (rays along Y), fill it with a blue gem, export.
import bpy, sys, math
from mathutils import Vector
from collections import deque
src, dst = sys.argv[-2], sys.argv[-1]
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=src)
ms = [o for o in bpy.context.scene.objects if o.type == "MESH"]
dg = bpy.context.evaluated_depsgraph_get()
pts = [o.matrix_world @ Vector(c) for o in ms for c in o.bound_box]
lo = Vector([min(p[i] for p in pts) for i in range(3)]); hi = Vector([max(p[i] for p in pts) for i in range(3)])
H = hi.z - lo.z
z0 = lo.z + H * 0.70; z1 = hi.z          # the head is the top ~30%
N = 160
xs = [lo.x + (hi.x - lo.x) * (i + 0.5) / N for i in range(N)]
zs = [z0 + (z1 - z0) * (j + 0.5) / N for j in range(N)]
sc = bpy.context.scene
hit = [[False] * N for _ in range(N)]; depth = {}
for i, x in enumerate(xs):
    for j, z in enumerate(zs):
        r = sc.ray_cast(dg, Vector((x, lo.y - 1, z)), Vector((0, 1, 0)))
        if r[0]:
            hit[i][j] = True
            r2 = sc.ray_cast(dg, Vector((x, hi.y + 1, z)), Vector((0, -1, 0)))
            depth[(i, j)] = (r[1].y, r2[1].y if r2[0] else r[1].y)
# flood-fill misses from the border; unreached misses are enclosed holes
seen = [[False] * N for _ in range(N)]
q = deque((i, j) for i in range(N) for j in range(N) if (i in (0, N - 1) or j in (0, N - 1)) and not hit[i][j])
for i, j in q: seen[i][j] = True
while q:
    i, j = q.popleft()
    for a, b in ((i+1,j),(i-1,j),(i,j+1),(i,j-1)):
        if 0 <= a < N and 0 <= b < N and not hit[a][b] and not seen[a][b]:
            seen[a][b] = True; q.append((a, b))
holes = []; done = [[False] * N for _ in range(N)]
for i in range(N):
    for j in range(N):
        if not hit[i][j] and not seen[i][j] and not done[i][j]:
            comp = []; q = deque([(i, j)]); done[i][j] = True
            while q:
                a, b = q.popleft(); comp.append((a, b))
                for c, d in ((a+1,b),(a-1,b),(a,b+1),(a,b-1)):
                    if 0 <= c < N and 0 <= d < N and not hit[c][d] and not seen[c][d] and not done[c][d]:
                        done[c][d] = True; q.append((c, d))
            holes.append(comp)
holes.sort(key=len, reverse=True)
for h in holes[:4]:
    cx = sum(xs[a] for a, b in h) / len(h); cz = sum(zs[b] for a, b in h) / len(h)
    print("HOLE cells=%d centre=(%.4f, %.4f)" % (len(h), cx, cz))
h = holes[0]
cx = sum(xs[a] for a, b in h) / len(h); cz = sum(zs[b] for a, b in h) / len(h)
cell = ((hi.x - lo.x) / N) * ((z1 - z0) / N)
rad = math.sqrt(len(h) * cell / math.pi)
# ring thickness along Y from hits just outside the hole
ring = [depth[(a, b)] for (a, b) in depth if abs(xs[a] - cx) < rad * 1.6 and abs(zs[b] - cz) < rad * 1.6]
y_front = min(d[0] for d in ring); y_back = max(d[1] for d in ring)
cy = (y_front + y_back) / 2; th = y_back - y_front
print("GEM centre=(%.4f, %.4f, %.4f) hole_radius=%.4f ring_depth=%.4f staff_height=%.4f" % (cx, cy, cz, rad, th, H))
bpy.ops.mesh.primitive_uv_sphere_add(segments=24, ring_count=12, radius=rad * 1.08, location=(cx, cy, cz))
g = bpy.context.object; g.name = "staff_gem"
g.scale = (1.0, max(0.85, (th * 0.9 + rad * 0.6) / (2 * rad * 1.08)), 1.0)
bpy.ops.object.shade_smooth()
m = bpy.data.materials.new("staff_gem"); m.use_nodes = True
b = next(n for n in m.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
b.inputs["Base Color"].default_value = (0.01, 0.06, 0.75, 1)
b.inputs["Roughness"].default_value = 0.15
b.inputs["Emission Color"].default_value = (0.02, 0.10, 0.85, 1)
b.inputs["Emission Strength"].default_value = 0.35
g.data.materials.append(m)
bpy.ops.export_scene.gltf(filepath=dst, export_format="GLB")
print("TRIS", sum(sum(len(p.vertices) - 2 for p in o.data.polygons) for o in bpy.context.scene.objects if o.type == "MESH"))
