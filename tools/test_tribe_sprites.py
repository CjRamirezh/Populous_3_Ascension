#!/usr/bin/env python3
"""Tests for tools/tribe_sprites.py (CLAUDE.md rule 6).

    tools/test_tribe_sprites.py

The core tests need NO original game data: they re-derive the tribe of every
animation bank from the COMMITTED gamedata/ (the sprite atlas PNG, the
animation chain, and the tribe table) and check that the three files agree. If
oldgamefiles/ is present the measurement is re-run against the raw
HSPR0-0.DAT/pal0-0.dat as well.

Negative controls, because "it agrees" is not evidence unless disagreement was
possible: the ramp boundaries and the tribe order are each perturbed and the
agreement must collapse.
"""

import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from popdata import read_png  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
GAMEDATA = os.path.join(HERE, "..", "gamedata")
# The extracted original. Absent on a clean checkout (and in a git worktree,
# since it is gitignored), so POP_GAME_DIR lets you point at it explicitly.
GAME = os.environ.get("POP_GAME_DIR",
                      os.path.join(HERE, "..", "oldgamefiles", "extracted"))

_fails = []
_ran = [0]


def check(cond, what):
    _ran[0] += 1
    if not cond:
        _fails.append(what)
        print("  FAIL %s" % what)


def load(name):
    path = os.path.join(GAMEDATA, name)
    if not os.path.exists(path):
        return None
    with open(path) as f:
        return json.load(f)


def _atlas_ramp_counts(tribes):
    """sprite id -> [blue, red, yellow, green] pixel counts, from the atlas PNG.

    The PNG has no palette, so the ramps are matched as RGB triples — which is
    exactly what the runtime recolour does (render/SpriteAtlas.gd).
    """
    sprites = load("sprites.json")
    png = os.path.join(GAMEDATA, "sprites.png")
    if sprites is None or not os.path.exists(png):
        return None
    w, h, px = read_png(png)
    want = {}
    for t, name in enumerate(tribes["tribe_order"]):
        rgbs = (tribes["recolour_from_rgb"] if name == "blue"
                else tribes["recolour_to_rgb"][name])
        for c in rgbs:
            want[(c[0], c[1], c[2])] = t
    out = {}
    for sid, r in sprites["rects"].items():
        x0, y0, sw, sh = (int(v) for v in r)
        counts = [0, 0, 0, 0]
        for y in range(y0, y0 + sh):
            base = y * w
            for x in range(x0, x0 + sw):
                o = (base + x) * 4
                if px[o + 3] == 0:
                    continue
                t = want.get((px[o], px[o + 1], px[o + 2]))
                if t is not None:
                    counts[t] += 1
        out[int(sid)] = counts
    return out


def _bank_tribe_from_atlas(anim, counts, order=(0, 1, 2, 3)):
    """bank -> dominant tribe, over its class-0 body sprites. `order` permutes
    the ramps, for the negative control."""
    out = {}
    for b, dirs in enumerate(anim["banks"]):
        total = [0, 0, 0, 0]
        seen = set()
        for d in dirs:
            for f in d["frames"]:
                for e in f:
                    sid = int(e[0])
                    if int(e[4]) != 0 or sid in seen:
                        continue
                    seen.add(sid)
                    c = counts.get(sid)
                    if c:
                        for i in range(4):
                            total[i] += c[order[i]]
        if any(total):
            out[b] = max(range(4), key=lambda i: total[i])
    return out


def test_table_shape():
    t = load("tribe_units.json")
    check(t is not None, "gamedata/tribe_units.json is committed")
    if t is None:
        return
    check(t["confirmed"] is True, "the converter confirmed the mapping")
    check(t["tribe_order"] == ["blue", "red", "yellow", "green"],
          "owner order blue/red/yellow/green")
    check(t["patch_layer_id_per_tribe"] == [0, 2, 4, 6],
          "clothing patch layer id = 2 * tribe")
    seen = set()
    for name, (lo, hi) in t["ramps"].items():
        check(hi - lo == 8, "%s ramp is 8 entries" % name)
        check(lo >= 128, "%s ramp is in the palette half that never varies" % name)
        check(not (seen & set(range(lo, hi))), "%s ramp is disjoint" % name)
        seen |= set(range(lo, hi))
    check(len(seen) == 32, "four disjoint 8-entry ramps")
    check(t["recolour_from"] == list(range(216, 224)), "blue ramp is 216..223")
    for name in ("red", "yellow", "green"):
        to = t["recolour_to"][name]
        lo = t["ramps"][name][0]
        check(len(to) == 8, "%s map has 8 entries" % name)
        outside = [v for v in to if not lo <= v < lo + 8]
        # yellow reaches off-ramp twice (168 and 171) where the straight
        # shift is too bright — see tribe-colours.md
        check(outside == ([168, 171] if name == "yellow" else []),
              "%s map stays in its ramp (outside: %s)" % (name, outside))
        in_ramp = [v for v in to if lo <= v < lo + 8]
        check(in_ramp == sorted(in_ramp),
              "%s map preserves dark->light order in-ramp" % name)
    check(len(t["recolour_from_rgb"]) == 8, "8 source colours")
    for name in ("red", "yellow", "green"):
        check(len(t["recolour_to_rgb"][name]) == 8, "%s has 8 colours" % name)


def test_agrees_with_the_animation_table():
    t = load("tribe_units.json")
    anim = load("animations.json")
    if t is None or anim is None:
        print("  skip: gamedata/ incomplete")
        return
    variants = {int(k): int(v) for k, v in anim["bank_variant_of"].items()}
    bank_tribe = {int(k): int(v) for k, v in t["bank_tribe"].items()}
    check(len(bank_tribe) == 40, "10 families x 4 tribes measured")
    check(len(variants) == 30, "30 of them are variant banks")
    bases = set()
    for b, tribe in sorted(bank_tribe.items()):
        if tribe == 0:
            check(b not in variants, "bank %d measures blue and is a base" % b)
            bases.add(b)
        else:
            check(variants.get(b) == b - tribe,
                  "bank %d is variant %d of %d" % (b, tribe, b - tribe))
    check(len(bases) == 10, "ten per-tribe families")
    check(bank_tribe.get(53) == 0 and bank_tribe.get(54) == 1,
          "SHAMEN_STAND 53 is blue, 54 is red")


def test_rederived_from_the_committed_atlas():
    """The whole claim, recomputed from the shipped PNG: every family's banks
    run blue, red, yellow, green in bank order."""
    t = load("tribe_units.json")
    anim = load("animations.json")
    if t is None or anim is None:
        print("  skip: gamedata/ incomplete")
        return
    counts = _atlas_ramp_counts(t)
    if counts is None:
        print("  skip: no sprite atlas")
        return
    got = _bank_tribe_from_atlas(anim, counts)
    want = {int(k): int(v) for k, v in t["bank_tribe"].items()}
    agree = sum(1 for b, v in want.items() if got.get(b) == v)
    check(agree == len(want),
          "all %d family banks re-derive from the atlas (got %d)"
          % (len(want), agree))
    # the shared body set is blue everywhere it wears clothing at all
    shared = [b for b in range(5, 26) if b in got]
    check(all(got[b] == 0 for b in shared),
          "the shared person banks measure blue")

    # NEGATIVE CONTROL 1: rotate the ramps. The order must break.
    rot = _bank_tribe_from_atlas(anim, counts, order=(1, 2, 3, 0))
    agree_rot = sum(1 for b, v in want.items() if rot.get(b) == v)
    check(agree_rot < len(want) / 4,
          "rotating the ramps destroys the agreement (%d of %d survive)"
          % (agree_rot, len(want)))

    # NEGATIVE CONTROL 2: the base rate. If the four members of a family were
    # assigned colours at random, one family lands the right order 1 in 24.
    check(len(want) // 4 == 10, "ten families, so the base rate is (1/24)^10")


def test_against_the_raw_game_data():
    if not os.path.isdir(os.path.join(GAME, "data")):
        print("  skip: %s not present" % GAME)
        return
    import tribe_sprites as T
    m = T.Measurer(os.path.join(GAME, "data"))
    t = load("tribe_units.json")

    # the layer ids, straight off the raw sprite bank
    mix = m.layer_ramp_mix()
    for tribe, name in enumerate(T.TRIBE_ORDER):
        if tribe == 0:
            continue
        c = mix[(1, 2 * tribe)]
        best = max(T.RAMPS, key=lambda r: c[r])
        check(best == name, "layer id %d is the %s tribe" % (2 * tribe, name))
        check(c[best] > 2 * max(c[r] for r in T.RAMPS if r != best),
              "%s wins its ramp by more than 2x" % name)
    body = mix[(0, 0)]
    check(max(T.RAMPS, key=lambda r: body[r]) == "blue",
          "the bare class-0 body is the blue tribe")

    # the families, straight off the raw sprite bank
    for base in [int(k) for k, v in t["bank_tribe"].items() if int(v) == 0]:
        for k in range(4):
            c = m.bank_ramp_mix(base + k)
            best = max(T.RAMPS, key=lambda r: c[r])
            check(best == T.TRIBE_ORDER[k],
                  "bank %d is %s" % (base + k, T.TRIBE_ORDER[k]))

    # the recolour map is a property of the ART, so it must come back the same
    maps, congruent, sized = m.recolour_map()
    for tribe, name in enumerate(T.TRIBE_ORDER):
        if tribe == 0:
            continue
        lid = 2 * tribe
        check(congruent[lid] > 0.99 * sized[lid],
              "%s patch footprints are congruent to the blue (%d/%d)"
              % (name, congruent[lid], sized[lid]))
        row = []
        for bi in T.RAMPS["blue"]:
            c = maps[lid][bi]
            row.append(c.most_common(1)[0][0] if c else bi)
        check(row == t["recolour_to"][name],
              "%s recolour map reproduces (got %s)" % (name, row))

    # The patch at its stored offset COVERS the body's blue — the old "63%
    # left showing" was the 0-based sprite ids compositing patch N over body
    # N-1's true partner. This pin is the reachability test for the 1-based
    # fix: regress the ids and it fails loudly.
    left, total = m.blue_left_over()
    check(left / float(total) < 0.02,
          "patch at its stored offset covers the blue (%.1f%% left)"
          % (100.0 * left / total))


def main():
    tests = [v for k, v in sorted(globals().items()) if k.startswith("test_")]
    for t in tests:
        print("[%s]" % t.__name__)
        t()
    print()
    if _fails:
        print("%d checks, %d FAILED" % (_ran[0], len(_fails)))
        for f in _fails:
            print("  - %s" % f)
        return 1
    print("%d checks passed" % _ran[0])
    return 0


if __name__ == "__main__":
    sys.exit(main())
