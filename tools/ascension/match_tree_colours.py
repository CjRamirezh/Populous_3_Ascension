#!/usr/bin/env python3
"""Match each Ascension (Meshy) tree's foliage colour to ITS OWN original model's.

OURS (an improvement, not a decode). The Meshy trees read lime-green and
over-saturated against the terrain; the originals are olive. The target for each
tree is the original model's foliage AS RENDERED (tools/tree_colour_sheet.sh:
both meshes through the game's own model shading on a flat grey background), so
the two paths' different shading is accounted for. Three steps, each a command:

  measure <tag>   read <tag>_{original,meshy}_{1,2,3}.png (from tools/tree_colour_sheet.sh,
                  15 trees, 5 per shot) and write the per-tree FOLIAGE statistics
                  (rendered hue / saturation / value median and spread, linear mean)
                  to <tag>_stats.json beside the images
  solve <tag>     read that file and the current parameters, and update each tree's
                  (hue shift, saturation gain, value gain) so the Ascension foliage's
                  rendered medians land on the original's; compounds across rounds
  apply           rebuild the albedo atlas from the UNMATCHED source
                  (ascension/meshy/trees_atlas_unmatched.jpg, the atlas exactly as
                  shipped before this step) with each tile's foliage shifted, JPEG
                  encode it ONCE, and swap it into ascension_data/models/trees_meshy.glb
                  (only that image's bytes change: geometry, UVs, normal map untouched)

Parameters live in ascension/meshy/trees_colour_match.json (committed, hand
tunable). Foliage is told from bark by hue (bark < ~45 deg, leaves 50-130) and
saturation, with soft edges and a small blur on the mask, so bark and texture
detail are untouched. The adjustment is per pixel in HSV (sRGB), so the leaf
relief survives.

Rule 3 exemption: our own assets need no generating script; this one exists so the
colours can be re-tuned, not because the glb has to be reproducible.
"""
import io
import json
import os
import sys

import numpy as np
from PIL import Image, ImageFilter

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
sys.path.insert(0, HERE)
import glb_io  # noqa: E402

GLB = os.path.join(ROOT, "ascension_data/models/trees_meshy.glb")
SRC = os.path.join(ROOT, "ascension/meshy/trees_atlas_unmatched.jpg")
PARAMS = os.path.join(ROOT, "ascension/meshy/trees_colour_match.json")
SHOTS = "/private/tmp/claude-501/treecol"
BATCHES = [["obj013", "obj014", "obj015", "obj060", "obj061"],
           ["obj062", "obj063", "obj064", "obj065", "obj066"],
           ["obj067", "obj068", "obj069", "obj070", "obj071"]]
JPEG_QUALITY = 88
GRID = 4
GC_MAX = 1.6            # contrast gain ceiling: beyond it the dark tail only clips at 0
COL_PX = 383            # tree_colour_sheet.gd: 2.2 units * (1080 / 6.2) px at 1920x1080


# --- colour ------------------------------------------------------------------

def rgb_to_hsv(a):
    """a: float array (...,3) in 0..1 -> h (degrees), s, v."""
    mx = a.max(-1)
    d = mx - a.min(-1)
    r, g, b = a[..., 0], a[..., 1], a[..., 2]
    h = np.zeros_like(mx)
    m = d > 1e-6
    rc = m & (mx == r)
    gc = m & (mx == g) & ~rc
    bc = m & ~rc & ~gc
    h[rc] = ((g - b)[rc] / d[rc]) % 6
    h[gc] = (b - r)[gc] / d[gc] + 2
    h[bc] = (r - g)[bc] / d[bc] + 4
    s = np.where(mx > 0, d / np.maximum(mx, 1e-9), 0)
    return h * 60.0, s, mx


def hsv_to_rgb(h, s, v):
    h6 = (h % 360.0) / 60.0
    c = v * s
    x = c * (1 - np.abs(h6 % 2 - 1))
    z = np.zeros_like(h)
    k = np.floor(h6).astype(int) % 6
    r = np.choose(k, [c, x, z, z, x, c])
    g = np.choose(k, [x, c, c, x, z, z])
    b = np.choose(k, [z, z, x, c, c, x])
    return np.stack([r, g, b], -1) + (v - c)[..., None]


def srgb_to_lin(c):
    return np.where(c <= 0.04045, c / 12.92, ((c + 0.055) / 1.055) ** 2.4)


def smooth(x, a, b):
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def foliage_weight(h, s):
    """Soft foliage mask from hue and saturation: 0 on bark (hue below ~45), 1 on leaves."""
    return smooth(h, 42, 56) * (1 - smooth(h, 150, 175)) * smooth(s, 0.18, 0.32)


# --- measuring the renders ----------------------------------------------------

def erode(m, n=1):
    for _ in range(n):
        m = (m & np.roll(m, 1, 0) & np.roll(m, -1, 0) & np.roll(m, 1, 1) & np.roll(m, -1, 1))
    return m


def stats_of(px):
    """px: (N,3) sRGB 0..255 foliage pixels -> statistics dict."""
    a = px / 255.0
    h, s, v = rgb_to_hsv(a)
    lin = srgb_to_lin(a).mean(0)
    q = lambda x, p: float(np.percentile(x, p))
    return {"n": int(len(px)),
            "h_med": q(h, 50), "h_p10": q(h, 10), "h_p90": q(h, 90),
            "s_med": q(s, 50), "s_p10": q(s, 10), "s_p90": q(s, 90),
            "v_med": q(v, 50), "v_p10": q(v, 10), "v_p90": q(v, 90),
            "rgb_mean": [float(x) for x in px.mean(0)],
            "lin_mean": [float(x) for x in lin]}


def measure(tag):
    out = {}
    for mode in ("original", "meshy"):
        out[mode] = {}
        for bi, names in enumerate(BATCHES):
            im = np.asarray(Image.open(f"{SHOTS}/{tag}_{mode}_{bi + 1}.png").convert("RGB")).astype(float)
            bg = im[5, 5]
            fg = np.abs(im - bg).max(-1) > 12
            h, s, v = rgb_to_hsv(im / 255.0)
            for k, name in enumerate(names):
                cx = im.shape[1] // 2 + (k - 2) * COL_PX
                band = np.zeros(fg.shape, bool)
                band[:, cx - COL_PX // 2:cx + COL_PX // 2] = True
                leaf = erode(fg, 1) & band & (h >= 50) & (h <= 170) & (s > 0.30)
                if leaf.sum() < 50:
                    sys.exit('no foliage pixels: %s %s batch %d column %d' % (mode, name, bi + 1, k))
                out[mode][name] = stats_of(im[leaf])
    p = f"{SHOTS}/{tag}_stats.json"
    json.dump(out, open(p, "w"), indent=1)
    report(out)
    return out


def report(st):
    print("%-7s | %-31s | %-31s" % ("", "original  H   S    V  (spread V p10-p90)", "Ascension H   S    V  (spread V)"))
    for name in st["original"]:
        o, m = st["original"][name], st["meshy"][name]
        print("%-7s | %5.1f %.3f %.3f (%.3f-%.3f) n=%5d | %5.1f %.3f %.3f (%.3f-%.3f) n=%5d" % (
            name, o["h_med"], o["s_med"], o["v_med"], o["v_p10"], o["v_p90"], o["n"],
            m["h_med"], m["s_med"], m["v_med"], m["v_p10"], m["v_p90"], m["n"]))


# --- parameters ---------------------------------------------------------------

def load_params():
    if os.path.exists(PARAMS):
        return json.load(open(PARAMS))
    return {"trees": {}}


def solve(tag, spread=True):
    st = json.load(open(f"{SHOTS}/{tag}_stats.json"))
    P = load_params()
    for name, o in st["original"].items():
        m = st["meshy"][name]
        p = P["trees"].get(name, {"dh": 0.0, "gs": 1.0, "gv": 1.0, "gc": 1.0})
        p.setdefault("gc", 1.0)
        p["dh"] = round(p["dh"] + (o["h_med"] - m["h_med"]), 3)
        p["gs"] = round(p["gs"] * o["s_med"] / m["s_med"], 4)
        p["gv"] = round(p["gv"] * o["v_med"] / m["v_med"], 4)
        # spread: the p10-p90 width of V about its median (clamped so one round
        # cannot blow the leaf relief up or flatten it)
        wo, wm = o["v_p90"] - o["v_p10"], m["v_p90"] - m["v_p10"]
        if spread:
            p["gc"] = round(min(p["gc"] * float(np.clip(wo / wm, 0.8, 1.3)), GC_MAX), 4)
        P["trees"][name] = p
    json.dump(P, open(PARAMS, "w"), indent=1)
    print(json.dumps(P["trees"]))


# --- the atlas ----------------------------------------------------------------

def tile_owners(doc, binc):
    """{tile index (row*4+col, glTF: v runs DOWN the image, row 0 = top) -> tree name}: by each node's UVs."""
    own = {}
    for n in doc["nodes"]:
        for pr in doc["meshes"][n["mesh"]]["primitives"]:
            uv = glb_io.accessor(doc, binc, pr["attributes"]["TEXCOORD_0"])
            col = np.clip(np.floor(uv[:, 0] * GRID), 0, GRID - 1).astype(int)
            row = np.clip(np.floor(uv[:, 1] * GRID), 0, GRID - 1).astype(int)
            for t in set((row * GRID + col).tolist()):
                own[t] = n["name"]
    return own


def adjust_tile(tile, p):
    a = np.asarray(tile.convert("RGB")).astype(np.float64) / 255.0
    h, s, v = rgb_to_hsv(a)
    w = foliage_weight(h, s)
    w = np.asarray(Image.fromarray((w * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(1.5))) / 255.0
    h2 = h + p["dh"]
    s2 = np.clip(s * p["gs"], 0, 1)
    vm = float(np.median(v[w > 0.5])) if (w > 0.5).sum() > 100 else float(np.median(v))
    v2 = np.clip(vm * p["gv"] + (v - vm) * p["gv"] * p.get("gc", 1.0), 0, 1)
    rgb2 = hsv_to_rgb(h2, s2, v2)
    out = a * (1 - w[..., None]) + rgb2 * w[..., None]
    return Image.fromarray((np.clip(out, 0, 1) * 255 + 0.5).astype(np.uint8))


def apply():
    P = load_params()["trees"]
    doc, binc = glb_io.read_glb(GLB)
    own = tile_owners(doc, binc)
    atlas = Image.open(SRC).convert("RGB")
    A = atlas.size[0]
    T = A // GRID
    out = atlas.copy()
    for t, name in sorted(own.items()):
        if name not in P:
            continue
        r, c = divmod(t, GRID)
        box = (c * T, r * T, (c + 1) * T, (r + 1) * T)
        out.paste(adjust_tile(atlas.crop(box), P[name]), box)
    buf = io.BytesIO()
    out.save(buf, "JPEG", quality=JPEG_QUALITY, subsampling=2, optimize=True)
    d2, b2 = glb_io.replace_image(doc, binc, 0, buf.getvalue())
    glb_io.write_glb(GLB, d2, b2)
    print("wrote", GLB, "atlas jpeg", len(buf.getvalue()), "bytes, glb", os.path.getsize(GLB))


def extract_source():
    """One-off: save the glb's current atlas bytes as the unmatched source."""
    doc, binc = glb_io.read_glb(GLB)
    if os.path.exists(SRC):
        sys.exit(SRC + " exists: refusing to overwrite the unmatched source")
    open(SRC, "wb").write(glb_io.image_bytes(doc, binc, 0))
    print("wrote", SRC)


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    if cmd == "measure":
        measure(sys.argv[2])
    elif cmd == "solve":
        solve(sys.argv[2], "--no-spread" not in sys.argv)
    elif cmd == "apply":
        apply()
    elif cmd == "extract-source":
        extract_source()
    else:
        sys.exit(__doc__)
