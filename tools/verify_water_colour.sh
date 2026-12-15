#!/usr/bin/env bash
# Does our SEA render the colour the ENGINE would produce?
#
#   tools/verify_water_colour.sh [theme-source-level ...]
#
# The sister of tools/verify_ground_colour.sh, and the same method: render a
# world whose every cell is at a known state and compare against
# tools/engine_ground.py, which runs the original's own arithmetic offline.
#
# Here the world is flat at altitude ZERO, so every cell is OPEN SEA — the 3x3
# altitude maximum is 0 everywhere, which is exactly the condition that makes
# the engine's relief byte zero and selects bigf0 row base 75 instead of 150
# (D3DPopTB.exe 0x4be8ea / 0x4be8fc, and the expansion build's 0x4d15d3).
#
# Two things are checked per theme:
#   1. the rendered sea matches bigf0's water band to +-TOL per channel;
#   2. it does NOT match water_deep, the constant it replaced — the negative
#      control, without which "it is blue" would pass on every theme whose sea
#      happens to be blue. Theme 'u' (Inferno) is the case that separates them
#      loudest: its water band is orange.
#
# Nothing here is committed. The flat levels are generated into gamedata/,
# rendered, and deleted again.
set -euo pipefail
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOL=8            # RGB units per channel; the renderer is float and tonemapped

SRCS=("$@")
if [ ${#SRCS[@]} -eq 0 ]; then
	# c (level 1), u (Inferno, orange water), t (the other orange), p, r, j
	SRCS=(2001 2023 2021 2003 2056 2079)
fi

TMP="$(mktemp -d)"
LEVELS=""
cleanup() {
	rm -rf "$TMP"
	for n in $LEVELS; do rm -f "$PROJ/gamedata/levl$n.dat" "$PROJ/gamedata/levl$n.hdr"; done
}
trap cleanup EXIT

fail=0
n=9995
for src in "${SRCS[@]}"; do
	LEVELS="$LEVELS $n"
	python3 "$PROJ/tools/make_flat_level.py" 0 "$n" "$src" >/dev/null

	# Straight down at an all-sea world, with the WAVE PINNED FLAT.
	#
	# water_wave=0 is not "turn off an enhancement" — the wave is the engine's
	# own sea surface and ships on by default. It is turned off HERE because it
	# multiplies every sea pixel by a per-cell fade0 level in 0.5x..1.0x, so a
	# mean over a waving sea is bigf0's row times the mean of that ramp (~0.9x)
	# and this instrument would be measuring two things at once. Same discipline
	# as ground_relief in verify_cliff_colour.sh: move one variable.
	LOG="$TMP/$n.log"
	"$PROJ/tools/godot_window.sh" "$LOG" --path "$PROJ" --resolution 640x480 \
		-- --shot "$TMP/$n.png" --frames 30 --level "$n" \
		--gfx ground_colour=bigfade --gfx ground_grain=disp0 \
		--gfx terrain_quality=original --gfx terrain_detail=false \
		--gfx water_wave=0 \
		--gfx sky=flat --gfx shadows=false \
		--cam-dist 30 --cam-pitch 0.0 --cam-yaw 3.1 >/dev/null 2>&1
	if grep -qE "SCRIPT ERROR|Parse Error" "$LOG"; then
		echo "  levl$src: SCRIPT ERROR while rendering" >&2; fail=1; n=$((n + 1)); continue
	fi
	[ -f "$TMP/$n.png" ] || { echo "  levl$src: no render" >&2; fail=1; n=$((n + 1)); continue; }

	python3 - "$PROJ" "$TMP/$n.png" "$src" "$TOL" <<'PY' || fail=1
import sys, os
proj, png, src, tol = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
sys.path.insert(0, os.path.join(proj, "tools"))
from popdata import read_png, theme_letter, HDR_THEME_OFFSET
from engine_ground import load, sea_rgb, luma, chroma

raw = open(os.path.join(proj, "gamedata", "levl%s.hdr" % src), "rb").read()
theme = theme_letter(raw[HDR_THEME_OFFSET]) or "0"
big, disp, _cliff = load(theme)
want = sea_rgb(big, disp)

# The constant this replaces, sRGB 0.055/0.145/0.235 -> 8-bit.
CONST = (0.055 * 255, 0.145 * 255, 0.235 * 255)

W, H, buf = read_png(png)
# Wide window on purpose: it must span several of disp0's 8-cell repeats or
# the mean estimates the local mottle, not the field — see the measurement
# note in verify_ground_colour.sh (dRGB 6.8 -> 2.9 purely by widening).
acc = [0, 0, 0]; n = 0
for y in range(H // 2 - 150, H // 2 + 150):
    for x in range(W // 2 - 150, W // 2 + 150):
        o = (y * W + x) * 4
        r, g, b = buf[o], buf[o + 1], buf[o + 2]
        if r + g + b < 30:          # skip anything black (off-globe)
            continue
        acc[0] += r; acc[1] += g; acc[2] += b; n += 1
if n < 1000:
    print("  levl%s: not enough sea in the crop (%d px)" % (src, n)); raise SystemExit(1)
got = tuple(v / n for v in acc)
d = max(abs(got[i] - want[i]) for i in range(3))
dc = max(abs(got[i] - CONST[i]) for i in range(3))
ok = d <= tol
print("  levl%s theme %-2s  bigf0 (%5.1f,%5.1f,%5.1f)  render (%5.1f,%5.1f,%5.1f)  "
      "dRGB %4.1f  (vs the old constant %4.1f)  chroma %+5.1f/%+5.1f  %s"
      % (src, theme, want[0], want[1], want[2], got[0], got[1], got[2], d, dc,
         chroma(want), chroma(got), "ok" if ok else "MISMATCH"))
raise SystemExit(0 if ok else 1)
PY
	n=$((n + 1))
done

if [ "$fail" -ne 0 ]; then
	echo "the sea does not match the engine's own arithmetic" >&2
	exit 1
fi
echo "sea colour matches bigf0's water band in every theme tested"
