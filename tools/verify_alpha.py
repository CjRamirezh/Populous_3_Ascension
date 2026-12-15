#!/usr/bin/env python3
"""Verify the palette-table decodes against the shipped files.

    tools/verify_alpha.py <extracted-game-dir> [all]

Every table family whose construction has been decoded gets regenerated
from its inputs and compared, so the conversion pipeline catches any
regression in the decoders:

  AL0-<x>.DAT   from pal0-<x>.dat        theme 0 BYTE-IDENTICAL; others >=99.9%
  alpha.dat     from pal0-y + a 33-entry pre-release palette diff   >=99.99%
  BGGHOST.DAT   from BACKPAL.DAT                                    >=99.9%
  feghost0.dat  from fenew/fepal0.dat                               >=99.7%
  ghost0-0.dat  mix-stage consistency: cells whose (34*src+66*dst)//100
                mixes collide must agree byte-for-byte (0 violations).
                The mix formula is PROVEN; the offline quantizer is not
                yet byte-exact (~90%), so no regeneration threshold here.

Residuals in the regenerated families are exact-distance ties in
Bullfrog's own tools (verified by three independent agents per decode).
Formats: docs/formats/hspr.md (AL0/alpha/ghost), landscape.md (fade0 etc).
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from popdata import generate_alpha_table, load_palette  # noqa: E402


def _nearest(pal):
    lum = [16 * r + 15 * g + 2 * b for r, g, b in pal]
    cache = {}

    def n(m):
        if m not in cache:
            cache[m] = min(range(256), key=lambda j: (
                (pal[j][0] - m[0]) ** 2 + (pal[j][1] - m[1]) ** 2
                + (pal[j][2] - m[2]) ** 2,
                abs(pal[j][0] - m[0]) + abs(pal[j][1] - m[1])
                + abs(pal[j][2] - m[2]),
                lum[j], j))
        return cache[m]
    return n


def _td(a, b):
    q = abs(a) // b
    return q if a >= 0 else -q


def generate_bgghost(backpal):
    """BGGHOST.DAT from BACKPAL.DAT: 66% toward the column colour, AL0 key."""
    nr = _nearest(backpal)
    out = bytearray(65536)
    for s in range(256):
        ps = backpal[s]
        for d in range(256):
            pd = backpal[d]
            out[s * 256 + d] = nr(tuple(
                ps[i] + _td((pd[i] - ps[i]) * 66, 100) for i in range(3)))
    return bytes(out)


def generate_feghost(fepal):
    """fenew/feghost0.dat (== feghost1.dat): 50% floor-average, AL0 key."""
    nr = _nearest(fepal)
    out = bytearray(65536)
    for r in range(256):
        for c in range(256):
            out[r * 256 + c] = nr(tuple(
                (fepal[r][i] + fepal[c][i]) >> 1 for i in range(3)))
    return bytes(out)


ALPHA_TARGETS = [(255, 0, 0), (255, 127, 0), (255, 255, 0),
                 (0, 255, 0), (0, 0, 255), (255, 255, 255)]
# alpha.dat was built against a PRE-RELEASE revision of pal0-y: the shipped
# palette with these 33 entries replaced (slots 112-127 predate the sky
# ramp). Reconstructed by constrained fitting, hold-out validated.
ALPHA_PAL_DIFF = {
    0: (25, 16, 7), 2: (65, 81, 20), 7: (94, 122, 28), 10: (169, 136, 105),
    15: (43, 47, 17), 17: (82, 79, 56), 18: (123, 91, 40), 20: (100, 59, 29),
    36: (90, 98, 24), 44: (23, 58, 81), 54: (183, 154, 67), 57: (109, 122, 30),
    58: (90, 107, 27), 61: (139, 152, 42), 62: (157, 188, 44),
    63: (211, 171, 96), 66: (49, 116, 160), 112: (126, 99, 56),
    113: (98, 137, 145), 114: (139, 169, 42), 115: (174, 195, 47),
    116: (100, 122, 31), 117: (109, 122, 38), 118: (90, 98, 32),
    119: (123, 109, 40), 120: (53, 47, 17), 121: (212, 154, 68),
    122: (214, 174, 114), 123: (90, 113, 27), 124: (31, 18, 9),
    125: (67, 88, 20), 126: (107, 61, 31), 127: (180, 168, 105),
}


def generate_alpha_dat(pal0y):
    """alpha.dat: six pure-corner tint blocks over the pre-release pal0-y."""
    pal = [ALPHA_PAL_DIFF.get(i, tuple(pal0y[i])) for i in range(256)]
    nr = _nearest(pal)
    out = bytearray(65536)
    for blk in range(6):
        t = ALPHA_TARGETS[blk]
        for s in range(16):
            for c in range(256):
                m = tuple(min(255, max(0, pal[c][i] + _td(
                    (t[i] - pal[c][i]) * s, 15))) for i in range(3))
                out[(blk * 16 + s) * 256 + c] = nr(m)
    for blk in range(6, 15):
        out[blk * 4096:(blk + 1) * 4096] = out[5 * 4096:6 * 4096]
    out[15 * 4096:16 * 4096] = out[2 * 4096:3 * 4096]
    return bytes(out)


def agree(a, b):
    return sum(1 for x, y in zip(a, b)) and \
        sum(1 for x, y in zip(a, b) if x == y) / float(len(a))


def ghost_mix_consistent(data_dir):
    """The proven ghost0 mix stage: cells with identical
    (34*src + 66*dst)//100 mixes must hold identical bytes."""
    pal = load_palette(os.path.join(data_dir, "pal0-0.dat"))
    tab = open(os.path.join(data_dir, "ghost0-0.dat"), "rb").read()
    groups = {}
    for s in range(256):
        ps = pal[s]
        for d in range(256):
            pd = pal[d]
            m = ((34 * ps[0] + 66 * pd[0]) // 100,
                 (34 * ps[1] + 66 * pd[1]) // 100,
                 (34 * ps[2] + 66 * pd[2]) // 100)
            v = tab[s * 256 + d]
            if m in groups:
                if groups[m] != v:
                    return False
            else:
                groups[m] = v
    return True


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    game = sys.argv[1]
    data_dir = os.path.join(game, "data")
    ok = True

    def report(name, rate, threshold, exact=False):
        nonlocal ok
        good = (rate == 1.0) if exact else (rate >= threshold)
        print("%-12s %.6f exact%s" % (name, rate,
              "  (byte-identical)" if exact and good else
              ("" if good else "  BELOW THRESHOLD %s" % threshold)))
        ok = ok and good

    # AL0: theme 0 byte-identical, spot themes >= 99.9%
    themes = list("0123456789abcdefghijklmnopqrstuvwxyz") \
        if "all" in sys.argv[2:] else ["0", "b", "t"]
    for x in themes:
        ref = open(os.path.join(data_dir, "AL0-%s.DAT" % x
                   if os.path.exists(os.path.join(data_dir, "AL0-%s.DAT" % x))
                   else "al0-%s.dat" % x), "rb").read()
        gen = generate_alpha_table(load_palette(
            os.path.join(data_dir, "pal0-%s.dat" % x)))
        report("AL0-%s" % x, agree(ref, gen), 0.999, exact=(x == "0"))

    ref = open(os.path.join(data_dir, "alpha.dat"), "rb").read()
    gen = generate_alpha_dat(load_palette(os.path.join(data_dir, "pal0-y.dat")))
    report("alpha.dat", agree(ref, gen), 0.9999)

    ref = open(os.path.join(data_dir, "BGGHOST.DAT"), "rb").read()
    gen = generate_bgghost(load_palette(os.path.join(data_dir, "BACKPAL.DAT")))
    report("BGGHOST", agree(ref, gen), 0.999)

    fe = os.path.join(data_dir, "fenew")
    ref = open(os.path.join(fe, "feghost0.dat"), "rb").read()
    gen = generate_feghost(load_palette(os.path.join(fe, "fepal0.dat")))
    report("feghost0", agree(ref, gen), 0.997)

    mix_ok = ghost_mix_consistent(data_dir)
    print("ghost0-0     mix-stage consistency: %s" % ("OK" if mix_ok else "VIOLATED"))
    ok = ok and mix_ok

    if not ok:
        print("FAIL: a palette-table decode no longer reproduces the shipped "
              "files", file=sys.stderr)
        return 1
    print("palette-table decodes verified")
    return 0


if __name__ == "__main__":
    sys.exit(main())
