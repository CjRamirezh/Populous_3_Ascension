#!/usr/bin/env bash
# Do our sprites show the game's own palette colours EXACTLY?
#
#   tools/verify_sprite_colours.sh
#
# The engine never lights a sprite. The thing-type -> draw-class table at
# 0x59f8d8 sends people (type 1) and shots/effects (types 13-19) to the sprite
# path; the display-list command that path emits (FUN_00470030 @0x470030) is 14
# bytes with NO shade field, and the sprite blit library never references the
# FADE brightness ramp at 0x957078. So a sprite's screen colour is its palette
# colour, full stop — and that is a claim a render can be held to EXACTLY,
# which makes the sprite atlas the one surface in this renderer whose correct
# output is known to the byte. (Godot's linear tonemap at exposure 1, plus the
# sRGB decode on the texture and the sRGB encode at the end, is the identity.)
#
# It is worth having as its own instrument for the reason the ground and water
# checks are: an exact predicate catches small ADDITIVE terms that a mean
# cannot. It found one on its first run — glow_bloom, which is the knob that
# defeats glow_hdr_threshold, was laying a blurred 5% of the whole frame back
# over everything. At bloom 0.05 the loincloth texel (51,63,203) landed at
# (55,65,203) in 34 of 36 pixels and NEVER at its palette value.
#
# Runs WINDOWED (--headless draws nothing). Nothing is written to the repo.
set -euo pipefail
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [ ! -f "$PROJ/gamedata/sprites.png" ]; then
	echo "SKIP: no converted sprite atlas (run tools/convert_assets.sh)"
	exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Braves that never move (--walk with heading 0,0), on the level-1 island, so
# the framing is repeatable and there is always sprite art in shot. --ticks
# pins the sim clock; the idle animation frame still varies with the render
# clock, which is exactly why this measures a COLOUR PREDICATE and not pixels
# at fixed coordinates.
POP_SHOT_RES=1280x720 "$PROJ/tools/screenshot.sh" "$TMP/s.png" 45 \
	--ticks 40 --focus-cell 69,52 \
	--walk 69,52,0,0 --walk 70,52,0,0 --walk 69,53,0,0 >/dev/null

python3 - "$PROJ" "$TMP/s.png" <<'PY'
import sys, os, collections
proj, png = sys.argv[1], sys.argv[2]
sys.path.insert(0, os.path.join(proj, "tools"))
from popdata import read_png
import json

# The probe colours come out of the committed atlas, not out of this file:
# sprites 168-171 are the brave's body in bank 5 direction 0, which
# tests/run_tests.gd pins against the raw game data.
man = json.load(open(os.path.join(proj, "gamedata", "sprites.json")))
AW, AH, ap = read_png(os.path.join(proj, "gamedata", "sprites.png"))
counts = collections.Counter()
palette = set()
for i in range(0, AW * AH * 4, 4):
    if ap[i + 3]:
        palette.add((ap[i], ap[i + 1], ap[i + 2]))
for sid in ("168", "169", "170", "171"):
    x, y, w, h = (int(v) for v in man["rects"][sid])
    for yy in range(y, y + h):
        for xx in range(x, x + w):
            i = (yy * AW + xx) * 4
            if ap[i + 3]:
                counts[(ap[i], ap[i + 1], ap[i + 2])] += 1
probes = [c for c, _ in counts.most_common(6)]

W, H, px = read_png(png)
UI = 160          # the side panel is a CanvasItem: no 3D lighting reaches it
fail = 0
print("probe            near  exact   modal offset")
for p in probes:
    hist = collections.Counter()
    for yy in range(H):
        b = yy * W * 4
        for xx in range(UI, W):
            i = b + xx * 4
            d = (px[i] - p[0], px[i + 1] - p[1], px[i + 2] - p[2])
            if all(-4 <= v <= 4 for v in d):
                hist[d] += 1
    near = sum(hist.values())
    exact = hist.get((0, 0, 0), 0)
    mode = hist.most_common(1)[0][0] if hist else None
    # The modal offset is the real predicate and it holds for every probe. The
    # exact-share floor is only an anti-flake guard, and it can only be applied
    # to a DISTINCTIVE colour: the brave's hair is (11,15,11), and a 3D scene
    # is full of near-black that is not a sprite at all — shadowed model faces,
    # tree silhouettes — so its "near" set is mostly other people's pixels.
    distinctive = max(p) >= 40
    ok = near >= 20 and mode == (0, 0, 0) \
        and (exact >= near * 0.5 or not distinctive)
    print("(%3d,%3d,%3d)  %5d  %5d   %s  %s%s"
          % (p[0], p[1], p[2], near, exact, mode, "ok" if ok else "MISMATCH",
             "" if distinctive else "  (mode only: near-black is everywhere)"))
    if not ok:
        fail = 1

# ...and the whole-view count, which is the number that moved 10.8x when
# glow_bloom was zeroed. A floor rather than an equality: how many sprite
# pixels are on screen depends on the animation frame.
total = 0
for yy in range(H):
    b = yy * W * 4
    for xx in range(UI, W):
        i = b + xx * 4
        if (px[i], px[i + 1], px[i + 2]) in palette:
            total += 1
print("%d pixels of the 3D view carry an EXACT atlas colour "
      "(304 with glow_bloom 0.05, 3288 with 0)" % total)
if total < 1500:
    print("  too few: something is re-tinting the sprites")
    fail = 1
raise SystemExit(fail)
PY

echo "sprites render their palette colours exactly"
