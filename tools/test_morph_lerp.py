#!/usr/bin/env python3
"""The morph blend FUN_0040cc60 run in the original exe (WP16-27).

    tools/test_morph_lerp.py

The morph tick (0x40ca63..0x40cb08) picks the two keyframes a morph
thing is between and calls

    FUN_0040cc60(dst = OBJS[base], a = OBJS[frame A], b = OBJS[frame B],
                 t, n)

which, for each of dst's `+4` vertices (6 bytes each, pointer at `+0x18`):

    dst.v = a.v + ((b.v - a.v) * t) idiv n       per s16 axis, truncating

It writes VERTICES ONLY, into the BASE object; the base's own faces (the
textured ones) are what gets drawn. So the keyframe objects' own faces -
the untextured ones, more numerous than the base's - are never rasterised by
the morph path, and their "colour" is a question the engine never asks.
render/ModelLoader.gd's morphs do the same (base faces, keyframe positions as
blend shapes). Here the routine runs in Unicorn on random cases and must agree
with that formula exactly; a perturbation (rounding instead of truncation)
must not. Skips if the exe or unicorn is missing.
"""
import os
import random
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

fails = []
checks = 0


def check(cond, msg):
    global checks
    checks += 1
    if not cond:
        fails.append(msg)
        print("  FAIL: %s" % msg)


def s16(v):
    v &= 0xffff
    return v - 0x10000 if v >= 0x8000 else v


def lerp(a, b, t, n, rounding=False):
    num = (b - a) * t
    if rounding:
        q = int(round(num / n))
    else:
        q = abs(num) // abs(n) * (1 if (num >= 0) == (n > 0) else -1)
    return s16(a + q)


def main():
    print("\n[morph blend FUN_0040cc60: vertices only, a + (b-a)*t idiv n]")
    try:
        from x86_oracle import Oracle
        o = Oracle(constants=False)
    except (ImportError, SystemExit) as e:
        print("  SKIP: oracle unavailable (%s)" % e)
        return 0
    rng = random.Random(0x40cc60)
    bad = 0
    bad_round = 0
    cases = 0
    for _ in range(300):
        o.reset()
        nv = rng.randint(1, 40)
        objs = []
        verts = []
        for _k in range(3):
            rec = o.alloc(0x36)
            vb = o.alloc(6 * nv)
            vs = [[rng.randint(-3000, 3000) for _a in range(3)] for _v in range(nv)]
            for i, v in enumerate(vs):
                for ax in range(3):
                    o.write(vb + 6 * i + 2 * ax, 2, v[ax])
            o.write(rec + 4, 2, nv)
            o.write(rec + 0x18, 4, vb)
            objs.append((rec, vb))
            verts.append(vs)
        n = rng.randint(1, 30)
        t = rng.randint(0, n)
        o.call(0x40cc60, objs[0][0], objs[1][0], objs[2][0], t, n)
        for i in range(nv):
            for ax in range(3):
                got = o.read(objs[0][1] + 6 * i + 2 * ax, 2, signed=True)
                a, b = verts[1][i][ax], verts[2][i][ax]
                cases += 1
                if got != lerp(a, b, t, n):
                    bad += 1
                if got != lerp(a, b, t, n, rounding=True):
                    bad_round += 1
        # the keyframes are read, never written
        for k in (1, 2):
            for i in range(nv):
                for ax in range(3):
                    if o.read(objs[k][1] + 6 * i + 2 * ax, 2, signed=True) != verts[k][i][ax]:
                        bad += 1
    check(cases > 10000, "ran %d vertex-axis cases" % cases)
    check(bad == 0, "FUN_0040cc60 = a + ((b - a) * t) idiv n on every case (%d off)" % bad)
    check(bad_round > 0, "perturbation: rounding instead of truncating disagrees (%d)" % bad_round)
    print("\n%d checks passed" % checks if not fails
          else "\n%d FAILED of %d" % (len(fails), checks))
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
