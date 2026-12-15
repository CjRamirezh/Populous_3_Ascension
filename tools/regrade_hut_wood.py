#!/usr/bin/env python3
"""Colour-match the Ascension dwellings' fence wood and yard floor (OURS, rule 3 exempt).

Feedback: the small thatched hut on level 1 (dwelling3_small, blue) has the right
grading - dark weathered grey-brown fence wood, a muted dirt yard - and every
other dwelling should match it. The 36 dwelling atlases (9 sets x 4 tribes,
2048^2 JPEG embedded in each <set>_meshy.glb) were toned by meshy_tone.py but
the design-1/2 atlases still read orange. This script measures, per atlas:
  WOOD  = the warm texels (meshy_tone.warm_mask) outside the yard sheets
  YARD  = the warm texels of the big near-square sheets in the atlas's bottom rows
and scales warm-texel saturation and value (HSV, the same weights as
meshy_tone, so the tribe blue, glyphs and neutral stone stay bit-identical) so
each region's mean S and V land on TARGET - the dwelling3 blue atlas, i.e. the
left hut. Hue is shifted to the target's mean the same way.

  python3 tools/regrade_hut_wood.py            measure only (prints a table)
  python3 tools/regrade_hut_wood.py --apply    rewrite the glbs in place; the
        ungraded originals are copied to ascension_data/models/pregrade/ on
        the first run (per set) - copy them back to undo (A/B), or run --revert.
Idempotent: the grade always starts from the pregrade copy.
The pregrade/ backups are NOT kept in git (removed 2026-11-28, 92 MB; the dir is
git-ignored). In a clone the shipped glbs are already graded and pregrade/ is
empty: --apply then takes the CURRENT glbs as its ungraded source (backing them
up first), so re-running it grades an already graded atlas again, and --revert
has nothing to restore from. To re-grade from the true originals, regenerate
the sets (tools/blender/fit_meshy_tribes.py) first.

THE OTHER BUILDINGS (balloon / boat / firewarrior / warrior / spy huts, the
three guard-tower sets, both guard posts - BUILDING_SETS below):
  python3 tools/regrade_hut_wood.py --buildings [--apply|--revert]
  python3 tools/regrade_hut_wood.py --sets spyhut_tribes,guardpost [--apply|--revert]
They have no yard sheet, so only the WOOD is graded, through a GATE that keeps
the thatch, roofs, moss, fire and red paint out of it: the grade's weight is
meshy_tone's warm weight times a hue band (orange wood only: below ~12 deg is
red paint or tribe red, above ~45 is moss/green thatch) times a value cap (the
light grey-brown thatch the owner likes sits above V ~0.5 and is never darkened).
Target = the SAME gated statistic measured on the reference hut's atlas outside
its yard, so both sides of the ratio are the same quantity. Without --sets /
--buildings the run is the dwellings alone and its output is unchanged.
"""
import io, json, os, shutil, struct, sys
import numpy as np
from PIL import Image
from scipy import ndimage

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "blender"))
import meshy_tone as T   # noqa: E402

MODELS = os.path.join(HERE, "..", "ascension_data", "models")
PRE = os.path.join(MODELS, "pregrade")
SETS = ["dwelling%d_%s_tribes" % (d, s) for d in (1, 2, 3) for s in ("small", "medium", "large")]
REF = ("dwelling3_small_tribes", 0)     # the level-1 left hut
SCALE = 1024                            # measurement resolution
CAP_BYTES = 5900000                     # the tests cap a set glb at 6 MB; keep a margin

# set -> hue gate (lo_start, lo_full, hi_full, hi_end) in degrees. Default keeps
# orange wood (H ~16..44) and fades red paint / moss out either side.
GATE_H = (12.0, 16.0, 44.0, 54.0)
GATE_V = (0.50, 0.62)                   # value: full weight below, none above (thatch/light stone)
BUILDING_SETS = {
    "balloonhut_tribes": {}, "boathut_tribes": {}, "firewarriorhut_tribes": {},
    "warriorhut_tribes": {}, "spyhut_tribes": {},
    "guardtower_tribes_v2": {},
    # the posts' single atlas paints its wood orange-red (H ~10-20), so the gate opens lower
    "guardpost": {"gate_h": (7.0, 11.0, 44.0, 54.0)},
    "guardpost_bonfire": {"gate_h": (7.0, 11.0, 44.0, 54.0)},
}


def read_glb(p):
    d = open(p, "rb").read()
    jl = struct.unpack("<I", d[12:16])[0]
    j = json.loads(d[20:20 + jl])
    bo = 20 + jl + 8
    return j, d[bo:bo + struct.unpack("<I", d[20 + jl:24 + jl])[0]]


def image_bytes(j, b, i):
    bv = j["bufferViews"][j["images"][i]["bufferView"]]
    o = bv.get("byteOffset", 0)
    return b[o:o + bv["byteLength"]]


def regions(a):
    """(yard mask, content mask) at SCALE: yard = connected sheets > 5% of area."""
    content = a.max(-1) > 0.06
    # the yard sheets are the only pieces wider than ~55 px at 1024 in the
    # atlas's bottom rows; sticks, posts and ropes are all thinner
    r = 28
    yy, xx = np.ogrid[-r:r + 1, -r:r + 1]
    disk = (xx * xx + yy * yy) <= r * r
    core = ndimage.binary_erosion(content, disk)
    yard = ndimage.binary_dilation(core, disk) & content
    yard[: int(0.72 * content.shape[0])] = False
    return yard, content


def stats(a):
    yard, content = regions(a)
    h, s, v = T.rgb_to_hsv(a)
    w = T.warm_weight(h, s, v) > 0.5
    out = {}
    for name, m in (("wood", w & ~yard), ("yard", w & yard)):
        out[name] = (float(h[m].mean()), float(s[m].mean()), float(v[m].mean()), int(m.sum())) if m.sum() > 200 else None
    return out


def load_small(data):
    return np.asarray(Image.open(io.BytesIO(data)).convert("RGB").resize((SCALE, SCALE), Image.BILINEAR), np.float32) / 255


def apply_grade(a, tgt, cur):
    """a: full-size float rgb. Region gains from cur -> tgt, on the warm weight."""
    yard, _ = regions(np.asarray(Image.fromarray((a * 255).astype(np.uint8)).resize((SCALE, SCALE), Image.BILINEAR), np.float32) / 255)
    yard = np.asarray(Image.fromarray(yard.astype(np.uint8) * 255).resize(a.shape[1::-1], Image.NEAREST)) > 0
    h, s, v = T.rgb_to_hsv(a)
    w = T.warm_weight(h, s, v)
    out = a.copy()
    for name, m in (("wood", ~yard), ("yard", yard)):
        if cur[name] is None or tgt[name] is None:
            continue
        gs = tgt[name][1] / cur[name][1]
        gv = tgt[name][2] / cur[name][2]
        dh = tgt[name][0] - cur[name][0]
        ww = (w * m)[..., None] > 0
        wt = (w * m)
        h2 = h + dh * wt
        s2 = np.clip(s * (1 + wt * (gs - 1)), 0, 1)
        v2 = np.clip(v * (1 + wt * (gv - 1)), 0, 1)
        out = np.where(ww, T.hsv_to_rgb(h2, s2, v2), out)
    return out


def gate(h, s, v, cfg):
    """0..1 weight of a texel being weathered WOOD: warm, orange, not light."""
    a, b, c, d = cfg.get("gate_h", GATE_H)
    gh = np.clip((h - a) / (b - a), 0, 1) * np.clip((d - h) / (d - c), 0, 1)
    v0, v1 = GATE_V
    gv = np.clip((v1 - v) / (v1 - v0), 0, 1)
    return (T.warm_weight(h, s, v) * gh * gv).astype(np.float32)


def wood_stats(a, cfg, exclude_yard=False):
    h, s, v = T.rgb_to_hsv(a)
    w = gate(h, s, v, cfg) > 0.5
    if exclude_yard:
        w &= ~regions(a)[0]
    return (float(h[w].mean()), float(s[w].mean()), float(v[w].mean()), int(w.sum()), float(w.mean()))


def apply_wood_grade(a, tgt, cur, cfg):
    h, s, v = T.rgb_to_hsv(a)
    wt = gate(h, s, v, cfg)
    gs, gv, dh = tgt[1] / cur[1], tgt[2] / cur[2], tgt[0] - cur[0]
    ww = wt[..., None] > 0
    h2 = h + dh * wt
    s2 = np.clip(s * (1 + wt * (gs - 1)), 0, 1)
    v2 = np.clip(v * (1 + wt * (gv - 1)), 0, 1)
    return np.where(ww, T.hsv_to_rgb(h2, s2, v2), a)


def build_glb(j, blob, new_imgs):
    """New glb with images replaced (bufferViews re-laid in order, 4-aligned)."""
    views = j["bufferViews"]
    img_view = {j["images"][i]["bufferView"]: i for i in new_imgs}
    parts, off = [], 0
    for k, bv in enumerate(views):
        if k in img_view:
            data = new_imgs[img_view[k]]
        else:
            o = bv.get("byteOffset", 0)
            data = blob[o:o + bv["byteLength"]]
        bv["byteOffset"] = off
        bv["byteLength"] = len(data)
        pad = (-len(data)) % 4
        parts.append(data + b"\0" * pad)
        off += len(data) + pad
    bin_ = b"".join(parts)
    j["buffers"][0]["byteLength"] = len(bin_)
    js = json.dumps(j, separators=(",", ":")).encode()
    js += b" " * ((-len(js)) % 4)
    total = 12 + 8 + len(js) + 8 + len(bin_)
    return (struct.pack("<III", 0x46546C67, 2, total) + struct.pack("<II", len(js), 0x4E4F534A) + js
            + struct.pack("<II", len(bin_), 0x004E4942) + bin_)


def main_buildings(names, apply):
    ref_pre = os.path.join(PRE, REF[0] + "_meshy.glb")
    ref_j, ref_b = read_glb(ref_pre if os.path.exists(ref_pre) else os.path.join(MODELS, REF[0] + "_meshy.glb"))
    ref_a = load_small(image_bytes(ref_j, ref_b, REF[1]))
    for s in names:
        cfg = BUILDING_SETS[s]
        tgt = wood_stats(ref_a, cfg, exclude_yard=True)
        print("TARGET %-22s (reference hut, gated wood)  H%.1f S%.3f V%.3f  (%.1f%% of atlas)" % (s, tgt[0], tgt[1], tgt[2], 100 * tgt[4]))
        cur_p = os.path.join(MODELS, s + "_meshy.glb")
        pre_p = os.path.join(PRE, s + "_meshy.glb")
        if apply and not os.path.exists(pre_p):
            shutil.copy(cur_p, pre_p)
        j, b = read_glb(pre_p if os.path.exists(pre_p) else cur_p)
        graded, curs = {}, {}
        for i in range(len(j["images"])):
            raw = image_bytes(j, b, i)
            cur = curs[i] = wood_stats(load_small(raw), cfg)
            if apply:
                a = np.asarray(Image.open(io.BytesIO(raw)).convert("RGB"), np.float32) / 255
                graded[i] = (np.clip(apply_wood_grade(a, tgt, cur, cfg), 0, 1) * 255 + 0.5).astype(np.uint8)
        q, blob = 84, None
        while apply and graded:       # q84 4:2:0, stepping down only if the glb would break the 6 MB cap
            new = {}
            for i, g in graded.items():
                buf = io.BytesIO()
                Image.fromarray(g).save(buf, "JPEG", quality=q, subsampling=2)
                new[i] = buf.getvalue()
            blob = build_glb(json.loads(json.dumps(j)), b, new)
            if len(blob) <= CAP_BYTES or q <= 70:
                break
            q -= 2
        for i, cur in curs.items():
            line = "%-24s t%d  wood H%.1f S%.3f V%.3f (%.1f%%)" % (s, i, cur[0], cur[1], cur[2], 100 * cur[4])
            if apply:
                af = wood_stats(load_small(new[i]), cfg)
                line += "  ->  H%.1f S%.3f V%.3f  (q%d)" % (af[0], af[1], af[2], q)
            print(line)
        if apply and blob:
            open(cur_p, "wb").write(blob)
            print("  %s: %d bytes" % (cur_p.split("/")[-1], len(blob)))


def main():
    apply = "--apply" in sys.argv
    names = None
    if "--buildings" in sys.argv:
        names = list(BUILDING_SETS)
    if "--sets" in sys.argv:
        names = sys.argv[sys.argv.index("--sets") + 1].split(",")
        for n in names:
            if n not in BUILDING_SETS:
                sys.exit("unknown set %s (known: %s)" % (n, ", ".join(BUILDING_SETS)))
    if "--revert" in sys.argv:
        for s in (names if names is not None else SETS):
            if not os.path.exists(os.path.join(PRE, s + "_meshy.glb")):
                print("no pregrade backup for %s (not kept in git); nothing to revert" % s)
                continue
            shutil.copy(os.path.join(PRE, s + "_meshy.glb"), os.path.join(MODELS, s + "_meshy.glb"))
        return
    if names is not None:
        os.makedirs(PRE, exist_ok=True)
        return main_buildings(names, apply)
    os.makedirs(PRE, exist_ok=True)
    ref_j, ref_b = read_glb(os.path.join(PRE if os.path.exists(os.path.join(PRE, REF[0] + "_meshy.glb")) else MODELS, REF[0] + "_meshy.glb"))
    tgt = stats(load_small(image_bytes(ref_j, ref_b, REF[1])))
    print("TARGET %s t%d  wood H%.1f S%.3f V%.3f   yard H%.1f S%.3f V%.3f" % ((REF[0], REF[1]) + tgt["wood"][:3] + tgt["yard"][:3]))
    for s in SETS:
        cur_p = os.path.join(MODELS, s + "_meshy.glb")
        pre_p = os.path.join(PRE, s + "_meshy.glb")
        if apply and not os.path.exists(pre_p):
            shutil.copy(cur_p, pre_p)
        j, b = read_glb(pre_p if os.path.exists(pre_p) else cur_p)
        new = {}
        for i in range(len(j["images"])):
            raw = image_bytes(j, b, i)
            cur = stats(load_small(raw))
            line = "%-26s t%d  wood S%.3f V%.3f  yard S%.3f V%.3f" % (s, i, cur["wood"][1], cur["wood"][2], cur["yard"][1], cur["yard"][2])
            if apply and not (s, i) == REF:
                a = np.asarray(Image.open(io.BytesIO(raw)).convert("RGB"), np.float32) / 255
                g = apply_grade(a, tgt, cur)
                buf = io.BytesIO()
                Image.fromarray((np.clip(g, 0, 1) * 255 + 0.5).astype(np.uint8)).save(buf, "JPEG", quality=84, subsampling=2)
                new[i] = buf.getvalue()
                after = stats(load_small(new[i]))
                line += "  ->  wood S%.3f V%.3f  yard S%.3f V%.3f" % (after["wood"][1], after["wood"][2], after["yard"][1], after["yard"][2])
            print(line)
        if apply and new:
            open(cur_p, "wb").write(build_glb(j, b, new))


if __name__ == "__main__":
    main()
