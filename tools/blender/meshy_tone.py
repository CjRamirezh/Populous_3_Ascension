# TONE GRADE for the Meshy buildings (OURS; every building set and both Guard Posts). numpy only, so Blender's
# Python (fit_meshy_tribes.py, fit_meshy_props.py) and plain Python (the
# measurement) share it. Feedback: "the wood and thatch are too yellow and bright".
# Meshy painted the new tribe models in a saturated orange-yellow; the FIRST
# set of Meshy buildings (temple, boat hut, firewarrior hut, ...) sits in a
# more weathered palette, as do the trees and terrain. The grade pulls the
# warm range toward it and nothing else: the tribe-blue range (what
# ASC_TRIBE_PANEL recolours), the glyph discs (blue/teal figures on sage) and
# near-neutral texels are weighted to zero, so recolouring still works.
import numpy as np

# STRENGTH: 0 = no change, 1 = the full grade below. Chosen from the
# measurement (tools/blender/meshy_tone.py as a script prints it): full
# strength lands the warm range on the first set's saturation and value.
GRADE_STRENGTH = 1.0
SAT_GAIN = 0.80        # warm-texel saturation multiplier (at strength 1)
VAL_GAIN = 0.72        # warm-texel value multiplier
HUE_SHIFT = 4.0        # degrees toward brown / straw (warm hues move down)
HUE_LO, HUE_HI = 8.0, 75.0        # the yellow-orange range, degrees (full weight 18..60)
HUE_FEATHER = 10.0
MIN_SAT = 0.10         # below this a texel is neutral stone and is left alone


def rgb_to_hsv(a):
    r, g, b = a[..., 0], a[..., 1], a[..., 2]
    mx = a.max(-1)
    mn = a.min(-1)
    d = mx - mn
    s = np.where(mx > 1e-6, d / np.maximum(mx, 1e-6), 0.0)
    dd = np.maximum(d, 1e-6)
    h = np.where(mx == r, ((g - b) / dd) % 6.0,
                 np.where(mx == g, (b - r) / dd + 2.0, (r - g) / dd + 4.0)) * 60.0
    h = np.where(d < 1e-6, 0.0, h)
    return h, s, mx


def hsv_to_rgb(h, s, v):
    h = (h % 360.0) / 60.0
    i = np.floor(h).astype(int) % 6
    f = h - np.floor(h)
    p = v * (1 - s)
    q = v * (1 - s * f)
    t = v * (1 - s * (1 - f))
    out = np.zeros(h.shape + (3,), np.float32)
    for k, (rr, gg, bb) in enumerate([(v, t, p), (q, v, p), (p, v, t), (p, q, v), (t, p, v), (v, p, q)]):
        m = i == k
        out[..., 0][m] = rr[m]
        out[..., 1][m] = gg[m]
        out[..., 2][m] = bb[m]
    return out


def warm_weight(h, s, v):
    """0..1: how much a texel is yellow-orange wood or thatch. Smooth edges
    so no seam appears in the texture."""
    lo = np.clip((h - HUE_LO) / HUE_FEATHER, 0, 1)
    hi = np.clip((HUE_HI - h) / HUE_FEATHER, 0, 1)
    sat = np.clip((s - MIN_SAT) / 0.08, 0, 1)
    return (lo * hi * sat * (v > 0.12)).astype(np.float32)


def grade(rgb, strength=GRADE_STRENGTH):
    """rgb: float array (..., 3) in 0..1 (sRGB as stored). Returns the graded
    copy; texels outside the warm range come back bit-identical."""
    rgb = np.asarray(rgb, np.float32)
    h, s, v = rgb_to_hsv(rgb)
    w = warm_weight(h, s, v) * strength
    h2 = h - HUE_SHIFT * w
    s2 = s * (1 - w * (1 - SAT_GAIN))
    v2 = v * (1 - w * (1 - VAL_GAIN))
    out = hsv_to_rgb(h2, np.clip(s2, 0, 1), np.clip(v2, 0, 1))
    keep = (w <= 0)[..., None]
    return np.where(keep, rgb, out).astype(np.float32)


def warm_mask(rgb):
    """The texels the measurement counts as wood/thatch: warm hue, not blue,
    not near-black."""
    h, s, v = rgb_to_hsv(np.asarray(rgb, np.float32))
    return warm_weight(h, s, v) > 0.5, h, s, v


if __name__ == "__main__":
    import sys, json, struct, io
    from PIL import Image

    def images(p):
        d = open(p, 'rb').read()
        jl = struct.unpack('<I', d[12:16])[0]
        j = json.loads(d[20:20 + jl])
        bo = 20 + jl + 8
        for im in j.get('images', []):
            bv = j['bufferViews'][im['bufferView']]
            o = bo + bv.get('byteOffset', 0)
            yield Image.open(io.BytesIO(d[o:o + bv['byteLength']])).convert('RGB')

    gr = "--grade" in sys.argv
    for p in [a for a in sys.argv[1:] if not a.startswith("--")]:
        for i, im in enumerate(images(p)):
            a = np.asarray(im.resize((512, 512)), np.float32) / 255
            if gr:
                a = grade(a)
            m, h, s, v = warm_mask(a)
            print("%-36s warm %5.1f%%  H %5.1f+-%4.1f  S %.3f+-%.3f  V %.3f+-%.3f" % (
                p.split('/')[-1] + "#%d" % i, 100 * m.mean(), h[m].mean(), h[m].std(),
                s[m].mean(), s[m].std(), v[m].mean(), v[m].std()))
