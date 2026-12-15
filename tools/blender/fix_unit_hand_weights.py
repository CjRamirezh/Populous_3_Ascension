"""Repair the skin weights of Meshy auto-rigged (Mixamo-named) unit models.

Meshy's auto-rig gives some hand and finger vertices partial weights on the
thigh / hip / spine bones, because the models stand with their hands resting
by their hips. When a leg swings in the walk or run, those vertices are dragged
along and the hand grows a long spike toward the thigh.

What this script does, per model:
  1. Classifies every bone by its ANCESTRY, not its name, so it works for the
     full Mixamo hand (66-70 bones) and for rigs whose finger bones are missing
     or carry generic names (the 32-bone fire warrior's `Bone_0xx` children of
     `mixamorig:LeftHand`): hand = the *Hand bone and all its descendants,
     forearm = *ForeArm, arm = *Arm (upper arm), leg = *UpLeg and descendants,
     hips = *Hips, spine = Spine*, plus extra bones (cloth, props) parented under
     the hips, which count as lower body.
  2. Picks the ARM vertices of each side:
       distal  - strongest weight is a forearm/hand/finger bone, OR the vertex
                 carries some forearm/hand weight and lies much nearer that
                 side's forearm/hand bone segments than any lower-body bone
                 (this catches finger tips whose STRONGEST weight is the thigh);
       upper   - strongest weight is the upper-arm bone.
  3. Distal vertices keep only that side's arm chain (Arm, ForeArm, Hand,
     fingers); upper-arm vertices lose leg, hips and lower-body extras and the
     OTHER arm, but keep Spine/Shoulder so the armpit still blends. The rest is
     renormalised. Distal vertices also drop any arm-chain bone that lies far
     from them compared with their nearest bone (a forearm weight on a finger
     tip, a finger weight on a hand-held prop's tip): those make the same
     spike when the wrist or fingers flex. Finally the hand is grown over the
     mesh (up to GROW_ROUNDS edge rings) into neighbouring vertices that sit
     nearer the hand's bones than any lower-body bone, which catches finger
     tips weighted almost entirely to the thigh. A distal vertex left with under MIN_KEEP of its weight on
     its own arm is re-weighted from its nearest clean arm vertices instead
     (renormalising a 0.1 finger weight would hand the whole vertex to one
     bone, which is how wrist artefacts are made).
  4. Unanimated prop bones that sit in the hand but hang off the forearm (a
     held weapon) give their vertices to the Hand bone, so the prop moves with
     the fist instead of sliding out of it -- only when that Hand has animated
     finger bones, i.e. it really is the hand.
  4b. RIGID PROP pass (--rigid-props auto; off by default so the units already
     repaired keep their exact bytes). The generic-hand rigs (the web-rigged
     tribal warrior: Bone_0xx where fingers would be) cannot use step 4, and
     their club and shield are FUSED to the body mesh (one connected component),
     so Meshy's weights leave rim and tip vertices on legs, the other arm or a
     far arm bone, which stretch into strands. It finds each prop by geometry,
     prints what it found, and gives its vertices ONE bone each:
       held club   - prop bones hung off the Forearm beside the Hand (never the Hand's own descendants) own a cluster
                     of vertices that sits well beyond the hand's own bone
                     (REGION: the cluster's padded bounding box, minus vertices
                     nearest the plain Forearm bone) -> 100% that side's Hand;
       strapped shield - the lateral-most slab of the arm's vertices (outboard
                     of everything else by PROP_SLAB * height) that is a round
                     plate (>= PROP_MIN_VERTS vertices, >= PROP_MIN_SPAN * height
                     across in both plane axes) -> REGION: the slab plus the
                     round footprint (centre and radius from the slab) at or
                     beyond the slab's lateral cut -> 100% that side's ForeArm
                     (the strap sits at the wrist end of the forearm, the disc
                     is centred on it, and a rigid forearm shield does not
                     swing with wrist flex).
     With the flag, a thigh-weighted vertex that still carries >= HAND_PULL of
     its side's forearm/hand weight and lies within twice NEAR_RADIUS of the hand bones is
     also taken as fist (the tribal warrior's hands rest against his thighs).
     Prop vertices are taken out of the arm repair (steps 2-3) so its
     neighbour-based re-weighting never copies from them.
  5. Vertices with no weight at all copy their nearest weighted vertex.
  6. Writes <name>_fixed.glb by patching ONLY the JOINTS_0 / WEIGHTS_0 bytes of
     the original file. Mesh, UVs, normals, textures, skeleton and both actions
     are byte-identical to the input; a Blender re-export would re-orient bones
     and resample animation, so it is deliberately avoided. Blender is used to
     read the rig (bone rest segments, vertex groups) and to check the vertex
     order matches the file before anything is written.

Our own art (CLAUDE.md rule 3 exemption), kept as a script so it is repeatable.

Usage:
  /Applications/Blender.app/Contents/MacOS/Blender -b --factory-startup \
      --python tools/blender/fix_unit_hand_weights.py -- <in.glb> [<in.glb> ...] \
      [--suffix _fixed] [--mask-dir DIR]
--rigid-props auto  enables the rigid prop pass (4b); `off` (default) skips it.
--hip-props auto    enables pass 4c (off by default): lower-body vertices beyond HAND_ZONE of the
                    hand/finger bones but near the forearm (a gourd worn at the hip beside a hand
                    that rests there) are blocked from the fist and lose their distal-arm weights;
                    unanimated cloth bones hung off the hips hand their weight to the Hips at the
                    thigh top, blending to the two upper legs by the knee. Prints HIPPROPS.
--mask-dir writes <stem>_armmask.npy (bool per vertex, the arm vertices) and
<stem>_changed.npy for verification tooling.
"""
import bpy
import sys
import os
import json
import struct
import numpy as np
from mathutils.geometry import intersect_point_line
from mathutils import Vector
from mathutils.kdtree import KDTree

MIN_KEEP = 0.35        # own-arm weight share below which a vertex is re-weighted from neighbours
NEAR_FACTOR = 0.5      # distal-by-position: d(own forearm/hand) < NEAR_FACTOR * d(lower body)
NEAR_RADIUS = 0.08     # ... and within this fraction of model height of its forearm/hand bones
LONG_BONE = 0.3        # a bone tail further than this many body heights from its head is an importer artefact (bone_segments)
BLEED_W = 0.15        # a vertex on the hand's mesh with this much of the hand's weight IS the hand, whoever it is mostly weighted to
MIN_ARM_W = 0.02       # ... and carrying at least this much forearm/hand weight
K_NEIGHBOURS = 8
GROW_ROUNDS = 4        # mesh rings a hand may be grown over thigh-weighted vertices
FAR_FACTOR = 3.0       # distal vertex drops an arm-chain bone further than FAR_FACTOR * (its nearest bone)
FAR_FLOOR = 0.03       # ... + FAR_FLOOR * model height
MAX_INFLUENCES = 4
PROP_SLAB = 0.065      # shield: slab thickness, fraction of model height, below the lateral extreme
PROP_MIN_VERTS = 150   # shield: fewest slab vertices that count as a plate
PROP_MIN_SPAN = 0.15   # shield: slab must span this fraction of height in both in-plane axes
PROP_MIN_OCC = 0.68    # shield: fewest occupied cells (OCC_GRID^2 grid over the slab's bbox) of a round plate
OCC_GRID = 8
PROP_CLUB_MIN = 40     # club: fewest vertices owned by unanimated prop bones
PROP_CLUB_REACH = 0.15 # club: seeds' 90th-percentile distance from the Hand bone, fraction of height
HAND_PULL = 0.10       # rigid-props: forearm/hand weight that makes a thigh-weighted vertex part of the fist
PROP_PAD = 0.01        # club: bounding-box padding, fraction of height
HAND_ZONE = 0.036      # hip-props: a hand vertex lies within this fraction of height of the hand/finger bones
                       # (blue shaman: hand-dominant vertices max 0.032, the hip gourd's min 0.036)
SKIRT_KNEE = 1.0       # hip-props: cloth reaches full thigh weight at the knee (1.0 = knee joint height)


# --------------------------------------------------------------------------- rig classification
def bone_chain(arm, name):
    b = arm.data.bones.get(name)
    out = []
    while b:
        out.append(b.name)
        b = b.parent
    return out


def bone_category(arm, name):
    """(category, side) from the bone's ancestry. side is 'L', 'R' or ''."""
    ch = bone_chain(arm, name)
    if not ch:
        return ("unknown", "")
    side = ""
    for c in ch:
        if "Left" in c:
            side = "L"; break
        if "Right" in c:
            side = "R"; break
    n0 = ch[0]
    if any(c.endswith("Hand") for c in ch):
        return ("hand", side)
    if any(c.endswith("ForeArm") for c in ch):
        return ("forearm", side)
    if any(c.endswith("UpLeg") for c in ch):
        return ("leg", side)
    if any(c.endswith("Shoulder") for c in ch[1:]) or n0.endswith("Arm"):
        return ("arm", side)
    if n0.endswith("Shoulder"):
        return ("shoulder", side)
    if n0.endswith("Hips"):
        return ("hips", "")
    if "Spine" in n0:
        return ("spine", "")
    if any(c.endswith(("Neck", "Head")) for c in ch) or n0 == "headfront":
        return ("head", "")
    if any("Spine" in c for c in ch):
        return ("torso_extra", "")       # props/cloth hung off the spine
    if any(c.endswith("Hips") for c in ch):
        return ("lower_extra", "")       # cloth/props hung off the hips (loincloth bones)
    return ("unknown", "")


LOWER = {"leg", "hips", "lower_extra"}
TRUNK = LOWER | {"spine", "torso_extra", "head"}
ARM_CHAIN = {"arm", "forearm", "hand"}
DISTAL = {"forearm", "hand"}


# --------------------------------------------------------------------------- GLB patching
def bone_segments(arm, H):
    """{bone: (head, tail)} in world space. Blender's glTF importer gives some rigs (the
    Meshy API rig: the brave) bones whose TAILS are metres long -- 6 to 22 body heights, a
    unit mix-up in the importer's default bone length -- so every segment-distance rule here
    (which bone is a vertex nearest, the hand's reach) measured against a line running from the
    hand straight down through the thigh. A tail longer than LONG_BONE * H is replaced by the
    mean of the bone's children's heads, or, for a leaf, by a short continuation of its
    parent's direction. Rigs whose tails are sane are returned untouched, so their repaired
    bytes do not move (the brave's own file is the only one that changes)."""
    aw = arm.matrix_world
    out, fixed = {}, 0
    for b in arm.data.bones:
        h, t = aw @ b.head_local, aw @ b.tail_local
        if (t - h).length > LONG_BONE * H:
            kids = [aw @ c.head_local for c in b.children]
            if kids:
                t = sum(kids, Vector((0, 0, 0))) / len(kids)
            else:
                par = (h - aw @ b.parent.head_local) if b.parent else Vector((0, 0, 0.1 * H))
                t = h + par.normalized() * min(par.length * 0.5, 0.1 * H) if par.length > 1e-9 else h + Vector((0, 0, 0.05 * H))
            fixed += 1
        out[b.name] = (h, t)
    if fixed:
        print("BONE_SEGMENTS: %d of %d bone tails were longer than %.2f body heights; replaced by child heads" % (fixed, len(out), LONG_BONE))
    return out


def read_glb(path):
    b = open(path, "rb").read()
    magic, ver, total = struct.unpack("<III", b[:12])
    assert magic == 0x46546C67, "not a GLB"
    jl, jt = struct.unpack("<II", b[12:20])
    assert jt == 0x4E4F534A
    j = json.loads(b[20:20 + jl])
    off = 20 + jl
    bl, bt = struct.unpack("<II", b[off:off + 8])
    assert bt == 0x004E4942
    return b, j, off + 8, bl


def accessor_slice(j, acc_index, bin_start):
    a = j["accessors"][acc_index]
    bv = j["bufferViews"][a["bufferView"]]
    ncomp = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4}[a["type"]]
    csize = {5120: 1, 5121: 1, 5122: 2, 5123: 2, 5125: 4, 5126: 4}[a["componentType"]]
    stride = bv.get("byteStride", ncomp * csize)
    assert stride == ncomp * csize, "interleaved buffers not supported"
    start = bin_start + bv.get("byteOffset", 0) + a.get("byteOffset", 0)
    return start, a["count"], ncomp, a["componentType"], a.get("normalized", False)


NP_TYPES = {5121: np.uint8, 5123: np.uint16, 5126: np.float32}


def read_acc(b, j, idx, bin_start):
    start, count, ncomp, ctype, _ = accessor_slice(j, idx, bin_start)
    dt = NP_TYPES[ctype]
    n = count * ncomp
    return np.frombuffer(b, dtype=dt, count=n, offset=start).reshape(count, ncomp).copy()


# --------------------------------------------------------------------------- main fix
def fix_one(path, suffix, mask_dir, rigid_props=False, hip_props=False):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    bpy.ops.import_scene.gltf(filepath=path)
    arm = next(o for o in bpy.data.objects if o.type == 'ARMATURE')
    me = next(o for o in bpy.data.objects if o.type == 'MESH' and o.parent == arm
              and any(m.type == 'ARMATURE' for m in me_mods(o)))
    raw, j, bin_start, _ = read_glb(path)
    assert len(j["meshes"]) == 1 and len(j["meshes"][0]["primitives"]) == 1, "expects one skinned primitive"
    prim = j["meshes"][0]["primitives"][0]
    skin = j["skins"][0]
    joint_names = [j["nodes"][n].get("name", "") for n in skin["joints"]]
    jidx = {n: i for i, n in enumerate(joint_names)}

    # --- vertex order check: Blender's import must keep the file's vertex order
    pos = read_acc(raw, j, prim["attributes"]["POSITION"], bin_start)
    nv = len(me.data.vertices)
    assert nv == len(pos), f"vertex count differs: blender {nv} vs file {len(pos)}"
    co = np.array([tuple(me.matrix_world @ v.co) for v in me.data.vertices])  # world: the API rig's armature is scaled 0.01
    file_in_blender = np.stack([pos[:, 0], -pos[:, 2], pos[:, 1]], axis=1)  # glTF Y-up -> Blender Z-up
    order_err = np.abs(co - file_in_blender).max()
    assert order_err < 1e-4, f"vertex order/position mismatch ({order_err})"

    # file's own weights, so we never trust a lossy round trip
    J = read_acc(raw, j, prim["attributes"]["JOINTS_0"], bin_start).astype(int)
    Wf = read_acc(raw, j, prim["attributes"]["WEIGHTS_0"], bin_start).astype(np.float64)
    assert "JOINTS_1" not in prim["attributes"], "more than 4 influences not supported"

    cats = {n: bone_category(arm, n) for n in joint_names}
    mw, aw = me.matrix_world, arm.matrix_world
    H = float(me.dimensions.z)
    world = np.array([tuple(mw @ v.co) for v in me.data.vertices])
    segs = bone_segments(arm, H)

    def dist_to(p, names):
        best = 1e9
        for n in names:
            a, b = segs[n]
            _, t = intersect_point_line(p, a, b)
            t = min(max(t, 0.0), 1.0)
            best = min(best, (p - (a + (b - a) * t)).length)
        return best

    distal_bones = {s: [n for n, (c, sd) in cats.items() if c in DISTAL and sd == s] for s in "LR"}
    lower_bones = [n for n, (c, _) in cats.items() if c in LOWER or c == "spine"]

    # Hand-held props hung off the FOREARM: an unanimated bone that starts where the hand
    # starts but is the hand's sibling (the warrior's horn, Bone_025 and its children),
    # stays rigid with the forearm while the fist turns, so the prop's tip slides out of
    # the fist and its finger-blended vertices spike. Weight it to the hand instead: the
    # bone stays in the skeleton, it simply stops owning vertices.
    animated = {j["nodes"][c["target"]["node"]].get("name", "") for a in j.get("animations", [])
                for c in a["channels"] if "node" in c["target"]}
    remap = {}
    for s in "LR":
        hand = next((n for n, (c, sd) in cats.items() if c == "hand" and sd == s and n.endswith("Hand")), None)
        if not hand:
            continue
        hb = arm.data.bones[hand]
        if not any(x.name in animated for x in hb.children_recursive):
            # no animated fingers: the rig's real fist may BE the forearm-hung chain (the
            # 32-bone fire warrior's Bone_020/019 run down the fist while its Hand bone is a
            # sideways stub); moving it onto that Hand bends the fist 90 degrees. Leave it.
            continue
        for b in arm.data.bones:
            if (b.parent and b.parent == hb.parent and b != hb and b.name not in animated
                    and (b.head_local - hb.head_local).length < 0.02 * H):
                for x in [b] + list(b.children_recursive):
                    if x.name in jidx and x.name not in animated:
                        remap[x.name] = hand

    weights = []  # list of dict joint_name -> w
    for i in range(nv):
        d = {}
        for k in range(4):
            if Wf[i, k] > 0:
                n = joint_names[J[i, k]]
                n = remap.get(n, n)
                d[n] = d.get(n, 0.0) + Wf[i, k]
        weights.append(d)

    hip_report = {}
    blocked = np.zeros(nv, bool)      # vertices the arm repair must never claim (worn props)
    if hip_props:
        hip_report = hip_prop_pass(arm, cats, jidx, world, segs, weights, H, static_bones(raw, j, bin_start, joint_names), blocked)
        print("HIPPROPS", json.dumps(hip_report))

    prop_report = {}
    prop_fixed = np.zeros(nv, bool)
    if rigid_props:
        prop_report = rigid_prop_pass(arm, cats, jidx, world, segs, distal_bones, weights, H, prop_fixed)
        print("RIGIDPROPS", json.dumps(prop_report))

    loose = static_bones(raw, j, bin_start, joint_names)     # bones no clip ever drives: they ride their parent rigidly
    new_w = [dict(d) for d in weights]
    role = [""] * nv      # "", "distal", "upper"
    side_of = [""] * nv
    reweigh = []
    removed_by_cat = {}
    for i, d in enumerate(weights):
        if not d or prop_fixed[i] or blocked[i]:
            continue
        top = max(d, key=d.get)
        tc, ts = cats[top]
        if tc in DISTAL and ts:
            role[i], side_of[i] = "distal", ts
        elif tc == "arm" and ts:
            role[i], side_of[i] = "upper", ts
        else:
            # finger tip / knuckle whose strongest weight is a thigh or hip: decide by position
            for s in "LR":
                aw_s = sum(w for n, w in d.items() if cats[n][0] in DISTAL and cats[n][1] == s)
                if aw_s < MIN_ARM_W:
                    continue
                p = Vector(world[i])
                da = dist_to(p, distal_bones[s])
                db = dist_to(p, lower_bones)
                if da < NEAR_RADIUS * H and da < NEAR_FACTOR * db:
                    role[i], side_of[i] = "distal", s
                    break
                if rigid_props and aw_s >= HAND_PULL and da < 2 * NEAR_RADIUS * H:
                    # a fist pressed against the thigh (the tribal warrior's): the thigh is
                    # as near as the hand, so the position test fails, but the vertex still
                    # carries a real share of this hand
                    role[i], side_of[i] = "distal", s
                    break
    by_position = sum(1 for i, d in enumerate(weights) if role[i] == "distal" and cats[max(d, key=d.get)][0] not in DISTAL)

    # Grow the hand over the mesh: a vertex that shares an edge with a hand vertex, lies
    # within NEAR_RADIUS of that side's forearm/hand bones and nearer them than any
    # lower-body bone is part of the hand, whatever its weights say (the worst finger
    # tips carry 0.98 thigh and nothing else). Edges are taken on WELDED positions: the
    # file splits vertices along normal/UV seams, so raw edges stop at every facet.
    key = {}
    weld = np.empty(nv, int)
    for i in range(nv):
        weld[i] = key.setdefault(tuple(np.round(world[i] / H, 5)), len(key))
    members = [[] for _ in range(len(key))]
    for i in range(nv):
        members[weld[i]].append(i)
    adj = [set() for _ in range(len(key))]
    for e in me.data.edges:
        a_, b_ = weld[e.vertices[0]], weld[e.vertices[1]]
        if a_ != b_:
            adj[a_].add(b_); adj[b_].add(a_)
    grown = 0
    for _round in range(GROW_ROUNDS):
        add = []
        for g in range(len(key)):
            i0 = members[g][0]
            if role[i0] or not weights[i0] or prop_fixed[i0] or blocked[i0]:   # never re-label upper-arm or prop vertices
                continue
            sides = {side_of[members[h][0]] for h in adj[g] if role[members[h][0]] == "distal"}
            for s in sorted(sides):
                p = Vector(world[i0])
                da = dist_to(p, distal_bones[s])
                bleed = sum(w for n, w in weights[i0].items() if cats[n][0] in DISTAL and cats[n][1] == s)
                if (da < NEAR_RADIUS * H and da < dist_to(p, lower_bones)) or bleed >= BLEED_W:
                    add.append((g, s)); break
        if not add:
            break
        for g, s in add:
            for i in members[g]:
                role[i], side_of[i] = "distal", s
            grown += len(members[g])

    for i, d in enumerate(weights):
        if not role[i]:
            continue
        s = side_of[i]
        if role[i] == "distal":
            keep = {n: w for n, w in d.items() if cats[n][0] in ARM_CHAIN and cats[n][1] == s}
        else:
            keep = {n: w for n, w in d.items()
                    if not (cats[n][0] in LOWER or (cats[n][0] in ARM_CHAIN | {"shoulder"} and cats[n][1] != s)
                            # an unanimated cloth, hair or prop bone hung off the spine or head stays put while the arm
                            # moves: weight on an upper-arm vertex tears the sleeve away from the arm
                            or (cats[n][0] in ("torso_extra", "head") and n in loose))}
        if role[i] == "distal" and len(keep) > 1:
            # far-bone pruning: a finger or weapon-tip vertex can also carry weight on an arm
            # bone that ends well away from it (forearm on a finger tip, an unanimated prop
            # bone on a finger). When the hand flexes those pull it into a spike too.
            p = Vector(world[i])
            dd = {n: dist_to(p, [n] + [x for x, h in remap.items() if h == n]) for n in keep}
            dmin = min(dd.values())
            keep = {n: w for n, w in keep.items() if dd[n] <= FAR_FACTOR * dmin + FAR_FLOOR * H}
        tot = sum(d.values())
        for n, w in d.items():
            if n not in keep:
                c = cats[n][0] if cats[n][0] not in ARM_CHAIN else "arm_far"
                removed_by_cat[c] = removed_by_cat.get(c, 0.0) + w
        kt = sum(keep.values())
        if role[i] == "distal" and kt < MIN_KEEP * tot:
            reweigh.append(i)
            new_w[i] = None
        else:
            new_w[i] = {n: w / kt for n, w in keep.items()}

    # re-weight starved distal vertices from their nearest clean arm vertices of the same side
    for s in "LR":
        clean = [i for i in range(nv) if role[i] == "distal" and side_of[i] == s and new_w[i] is not None]
        todo = [i for i in reweigh if side_of[i] == s]
        if not todo:
            continue
        assert clean, f"no clean arm vertices on side {s}"
        kd = KDTree(len(clean))
        for k, i in enumerate(clean):
            kd.insert(world[i], k)
        kd.balance()
        for i in todo:
            acc = {}
            for (_, k, dist) in kd.find_n(world[i], K_NEIGHBOURS):
                wgt = 1.0 / max(dist, 1e-4)
                for n, w in new_w[clean[k]].items():
                    acc[n] = acc.get(n, 0.0) + w * wgt
            t = sum(acc.values())
            new_w[i] = {n: w / t for n, w in acc.items()}

    # unweighted vertices: copy the nearest weighted vertex
    zero = [i for i in range(nv) if not weights[i]]
    if zero:
        have = [i for i in range(nv) if weights[i]]
        kd = KDTree(len(have))
        for k, i in enumerate(have):
            kd.insert(world[i], k)
        kd.balance()
        for i in zero:
            _, k, _ = kd.find(world[i])
            new_w[i] = dict(new_w[have[k]])

    # pack back to 4 influences, normalised, same component types as the file
    Jn = np.zeros_like(J)
    Wn = np.zeros_like(Wf)
    changed = np.zeros(nv, bool)
    for i in range(nv):
        d = new_w[i]
        items = sorted(d.items(), key=lambda x: -x[1])[:MAX_INFLUENCES]
        t = sum(w for _, w in items)
        for k, (n, w) in enumerate(items):
            Jn[i, k] = jidx[n]
            Wn[i, k] = w / t
        before = {}
        for k in range(4):
            if Wf[i, k] > 0:
                n = joint_names[J[i, k]]
                before[n] = round(before.get(n, 0.0) + Wf[i, k], 6)
        after = {joint_names[Jn[i, k]]: round(Wn[i, k], 6) for k in range(4) if Wn[i, k] > 0}
        if before != after:
            changed[i] = True
        else:
            Jn[i], Wn[i] = J[i], Wf[i]   # untouched vertices keep their exact bytes

    out = bytearray(raw)
    for key, arr in (("JOINTS_0", Jn), ("WEIGHTS_0", Wn)):
        start, count, ncomp, ctype, normd = accessor_slice(j, prim["attributes"][key], bin_start)
        dt = NP_TYPES[ctype]
        if ctype == 5126:
            data = arr.astype(np.float32)
        elif normd:     # normalized integer weights
            mx = np.iinfo(dt).max
            data = np.round(arr * mx).astype(dt)
        else:
            data = arr.astype(dt)
        bts = data.tobytes()
        assert len(bts) == count * ncomp * np.dtype(dt).itemsize
        out[start:start + len(bts)] = bts
    stem, ext = os.path.splitext(path)
    out_path = stem + suffix + ext
    open(out_path, "wb").write(bytes(out))

    if mask_dir:
        os.makedirs(mask_dir, exist_ok=True)
        base = os.path.basename(stem)
        np.save(os.path.join(mask_dir, base + "_armmask.npy"), np.array([r != "" for r in role]))
        np.save(os.path.join(mask_dir, base + "_changed.npy"), changed)
    report = {
        "file": os.path.basename(path), "out": os.path.basename(out_path),
        "bones": len(joint_names),
        "missing_finger_bones": not any("Index1" in n or "Middle1" in n for n in joint_names),
        "verts": nv, "arm_verts": sum(1 for r in role if r),
        "distal": role.count("distal"), "upper": role.count("upper"),
        "distal_by_position": by_position, "distal_grown_over_mesh": grown,
        "reweighed_from_neighbours": len(reweigh), "unweighted_filled": len(zero),
        "changed": int(changed.sum()),
        "weight_removed_by_category": {k: round(v, 2) for k, v in sorted(removed_by_cat.items())},
        "prop_bones_moved_to_hand": sorted(remap),
        "rigid_props": prop_report,
        "hip_props": hip_report,
        "unknown_bones": sorted(n for n, (c, _) in cats.items() if c == "unknown"),
    }
    print("FIXREPORT", json.dumps(report))
    return report


def static_bones(raw, j, bin_start, joint_names):
    """Joint names whose every animation channel is constant over time. A retarget
    bakes a key on every bone, but a bone the clips never drove (loose cloth) keeps
    one local pose throughout, i.e. rides its parent rigidly."""
    moving = set()
    seen = set()
    for a in j.get("animations", []):
        for c in a["channels"]:
            node = c["target"].get("node")
            if node is None:
                continue
            name = j["nodes"][node].get("name", "")
            seen.add(name)
            out = read_acc(raw, j, a["samplers"][c["sampler"]]["output"], bin_start)
            if c["target"]["path"] == "rotation" and len(out) > 1:
                out = out * np.where((out @ out[0]) < 0, -1.0, 1.0)[:, None]   # q and -q are one rotation
            if len(out) > 1 and np.abs(out - out[0]).max() > 1e-4:
                moving.add(name)
    return {n for n in joint_names if n in seen and n not in moving}


def seg_dist(P, a, b):
    """Distances from points P (n,3) to the segment a-b."""
    ab = np.array(tuple(b - a))
    aa = np.array(tuple(a))
    t = np.clip(((P - aa) @ ab) / max(float(ab @ ab), 1e-12), 0.0, 1.0)
    return np.linalg.norm(P - (aa + t[:, None] * ab), axis=1)


def rigid_prop_pass(arm, cats, jidx, world, segs, distal_bones, weights, H, prop_fixed):
    """Step 4b (see the module docstring). Rewrites `weights[i]` in place to
    {bone: 1.0} for each prop vertex, sets prop_fixed[i], returns a report."""
    report = {}
    seg_names = [n for n in segs if n in jidx]
    D = np.stack([seg_dist(world, *segs[n]) for n in seg_names], axis=1)
    nearest = np.array([seg_names[k] for k in D.argmin(1)])
    top = np.array([max(d, key=d.get) if d else "" for d in weights])
    l_arm = next((n for n in segs if n.endswith("LeftArm")), None)
    r_arm = next((n for n in segs if n.endswith("RightArm")), None)
    if l_arm and r_arm:
        lateral = np.array(tuple(segs[l_arm][0] - segs[r_arm][0]))
        mid = np.array(tuple((segs[l_arm][0] + segs[r_arm][0]) * 0.5))
    else:
        lateral, mid = np.array([1.0, 0, 0]), np.zeros(3)
    lateral = lateral / np.linalg.norm(lateral)
    for s, label in (("R", "right"), ("L", "left")):
        hand = next((n for n, (c, sd) in cats.items() if c == "hand" and sd == s and n.endswith("Hand")), None)
        fore = next((n for n, (c, sd) in cats.items() if c == "forearm" and sd == s and n.endswith("ForeArm")), None)
        if not hand or not fore:
            continue
        sign = 1.0 if s == "L" else -1.0
        fingers = {x.name for x in arm.data.bones[hand].children_recursive}
        props = [n for n in distal_bones[s] if n not in (hand, fore) and n not in fingers]   # bones hung off the forearm beside the hand
        info = {}
        # ---- held club: a cluster owned by the prop bones, well beyond the hand
        seeds = np.where(np.isin(top, props))[0] if props else np.array([], int)
        if len(seeds) >= PROP_CLUB_MIN:
            reach = np.percentile(seg_dist(world[seeds], *segs[hand]), 90) / H
            info["club_seed_verts"] = int(len(seeds))
            info["club_seed_reach_p90"] = round(float(reach), 3)
            if reach >= PROP_CLUB_REACH:
                lo = world[seeds].min(0) - PROP_PAD * H
                hi = world[seeds].max(0) + PROP_PAD * H
                inb = np.all((world >= lo) & (world <= hi), axis=1)
                region = np.where(inb & (nearest != fore))[0]
                for i in region:
                    weights[i] = {hand: 1.0}
                prop_fixed[region] = True
                info["club"] = {"verts": int(len(region)), "to": hand,
                                "bbox_min": [round(float(x), 3) for x in lo],
                                "bbox_max": [round(float(x), 3) for x in hi],
                                "prop_bones": props}
        # ---- strapped shield: the arm's lateral-most round slab
        cand = np.where(np.isin(nearest, distal_bones[s]) & ~prop_fixed)[0]
        if len(cand):
            lat = (world[cand] - mid) @ lateral * sign
            ext = float(lat.max())
            cut = ext - PROP_SLAB * H
            slab = cand[lat >= cut]
            if len(slab) >= PROP_MIN_VERTS:
                ref = np.array([0.0, 0.0, 1.0])
                u = np.cross(lateral, ref); u /= np.linalg.norm(u)
                v = np.cross(lateral, u)
                pu, pv = world[slab] @ u, world[slab] @ v
                su, sv = float(pu.max() - pu.min()), float(pv.max() - pv.min())
                info["slab_verts"] = int(len(slab))
                info["slab_span"] = [round(su / H, 3), round(sv / H, 3)]
                # round plate, not a stick: a disc fills ~0.78 of its bounding grid, a club or a fist far less
                gi = np.clip(((pu - pu.min()) / max(su, 1e-9) * OCC_GRID).astype(int), 0, OCC_GRID - 1)
                gj = np.clip(((pv - pv.min()) / max(sv, 1e-9) * OCC_GRID).astype(int), 0, OCC_GRID - 1)
                occ = len(set(zip(gi.tolist(), gj.tolist()))) / float(OCC_GRID * OCC_GRID)
                info["slab_occupancy"] = round(occ, 2)
                if su >= PROP_MIN_SPAN * H and sv >= PROP_MIN_SPAN * H and occ >= PROP_MIN_OCC:
                    cu, cv = float(pu.max() + pu.min()) / 2, float(pv.max() + pv.min()) / 2
                    R = max(su, sv) / 2 * 1.1
                    allat = (world - mid) @ lateral * sign
                    inside = (np.hypot(world @ u - cu, world @ v - cv) <= R) & (allat >= cut)
                    region = np.where(inside & ~prop_fixed & np.isin(nearest, distal_bones[s]))[0]
                    for i in region:
                        weights[i] = {fore: 1.0}
                    prop_fixed[region] = True
                    c3 = u * cu + v * cv + lateral * (float(mid @ lateral) + sign * (cut + ext) / 2)
                    info["shield"] = {"verts": int(len(region)), "to": fore,
                                      "centre": [round(float(x), 3) for x in c3],
                                      "radius": round(float(R), 3),
                                      "lateral_cut": round(cut, 3), "lateral_ext": round(ext, 3)}
        if info:
            report[label] = info
    if not any("club" in v or "shield" in v for v in report.values()):
        report["found"] = "nothing"
    return report


def hip_prop_pass(arm, cats, jidx, world, segs, weights, H, static, blocked):
    """Step 4c (see the module docstring). Items worn at the hip (a gourd on a cord)
    sit within reach of a hand that rests at the hip, so the arm repair mistakes
    them for fist; and loose skirt cloth on unanimated bones rides the hips
    rigidly and hangs through the floor when the hips drop. Rewrites `weights`
    in place, sets blocked[], returns a report."""
    report = {}
    top = [max(d, key=d.get) if d else "" for d in weights]
    lower_top = np.array([bool(t) and cats[t][0] in LOWER | {"spine"} for t in top])
    # ---- worn props: lower-body-owned vertices near a hand but outside its own zone
    for s in "LR":
        hand_b = [n for n, (c, sd) in cats.items() if c == "hand" and sd == s and n in segs]
        dist_b = [n for n, (c, sd) in cats.items() if c in DISTAL and sd == s and n in segs]
        if not hand_b:
            continue
        dh = np.min(np.stack([seg_dist(world, *segs[n]) for n in hand_b], 1), 1)
        dd = np.min(np.stack([seg_dist(world, *segs[n]) for n in dist_b], 1), 1)
        sel = lower_top & (dh >= HAND_ZONE * H) & (dd < 2 * NEAR_RADIUS * H)
        # only vertices that actually carry this side's distal-arm weight are the problem;
        # the rest of the (fused) body keeps its own weights, but must not be grown into the fist
        carry = np.array([sum(w for n, w in d.items() if cats[n][0] in DISTAL and cats[n][1] == s) for d in weights])
        hit = np.where(sel & (carry >= MIN_ARM_W))[0]
        blocked |= sel
        stripped = 0.0
        for i in hit:
            d = {n: w for n, w in weights[i].items() if cats[n][0] not in DISTAL}
            stripped += sum(w for n, w in weights[i].items() if n not in d)
            weights[i] = d       # empty -> filled from the nearest weighted vertex later
        if len(hit):
            P = world[hit] / H
            report["prop_" + ("left" if s == "L" else "right")] = {
                "verts": int(len(hit)), "hand_weight_removed": round(stripped, 2),
                "bbox_min": [round(float(x), 3) for x in P.min(0)],
                "bbox_max": [round(float(x), 3) for x in P.max(0)],
                "blocked_from_fist": int(sel.sum())}
    # ---- skirt: unanimated cloth bones hung off the hips follow hips above, thighs below
    hips = next((n for n, (c, _) in cats.items() if c == "hips" and n in jidx), None)
    upl = {s: next((n for n, (c, sd) in cats.items() if c == "leg" and sd == s and n.endswith("UpLeg")), None) for s in "LR"}
    knee = {s: next((n for n, (c, sd) in cats.items() if c == "leg" and sd == s and n.endswith("Leg") and not n.endswith("UpLeg")), None) for s in "LR"}
    cloth = {n for n, (c, _) in cats.items() if c == "lower_extra" and n in jidx and n in static}
    if hips and cloth and all(upl.values()) and all(knee.values()):
        hl, hr = segs[upl["L"]][0], segs[upl["R"]][0]
        lat = np.array(tuple(hl - hr)); half = float(np.linalg.norm(lat)) / 2; lat = lat / (2 * half)
        mid = np.array(tuple((hl + hr) * 0.5))
        zt = float(hl.z + hr.z) / 2
        zb = float(segs[knee["L"]][0].z + segs[knee["R"]][0].z) / 2
        moved, E_total, zs = 0, 0.0, []
        for i, d in enumerate(weights):
            E = sum(w for n, w in d.items() if n in cloth)
            if E <= 0:
                continue
            p = world[i]
            t = min(max((zt - float(p[2])) / max(zt - zb, 1e-6) * SKIRT_KNEE, 0.0), 1.0)
            c = float((p - mid) @ lat) / half
            wl = min(max(0.5 + 0.5 * c, 0.0), 1.0)
            nd = {n: w for n, w in d.items() if n not in cloth}
            for n, w in ((hips, E * (1 - t)), (upl["L"], E * t * wl), (upl["R"], E * t * (1 - wl))):
                if w > 0:
                    nd[n] = nd.get(n, 0.0) + w
            weights[i] = nd
            moved += 1; E_total += E; zs.append(float(p[2]) / H)
        report["skirt"] = {"cloth_bones": sorted(cloth), "verts": moved, "weight_moved": round(E_total, 1),
                           "z_range": [round(min(zs), 3), round(max(zs), 3)] if zs else None,
                           "thigh_top_z": round(zt / H, 3), "knee_z": round(zb / H, 3)}
    if not report:
        report["found"] = "nothing"
    return report


def me_mods(o):
    return list(o.modifiers)


def main():
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    suffix, mask_dir, files, rigid_props, hip_props = "_fixed", None, [], False, False
    it = iter(argv)
    for a in it:
        if a == "--suffix":
            suffix = next(it)
        elif a == "--rigid-props":
            rigid_props = next(it) == "auto"
        elif a == "--hip-props":
            hip_props = next(it) == "auto"
        elif a == "--mask-dir":
            mask_dir = next(it)
        else:
            files.append(a)
    if not files:
        print(__doc__)
        sys.exit(1)
    for f in files:
        if f.endswith(suffix + ".glb"):
            continue
        fix_one(f, suffix, mask_dir, rigid_props, hip_props)


main()
