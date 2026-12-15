#!/usr/bin/env bash
# Does our ground render the colour the ENGINE would produce?
#
#   tools/verify_ground_colour.sh [theme-source-level]
#
# Renders flat worlds at four altitudes and compares each against
# tools/engine_ground.py, which runs the original's own arithmetic offline.
# This is the check five sessions of comparing screenshots against a YouTube
# capture could not give: the reference has no shading, no tonemap, no chroma
# subsampling and no doubt about which level it is.
#
# Nothing here is committed. The flat levels are generated into gamedata/,
# rendered, and deleted again.
set -euo pipefail
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="${1:-2001}"
TOL=8            # RGB units per channel; the renderer is float and tonemapped

TMP="$(mktemp -d)"
LEVELS=""
cleanup() {
	rm -rf "$TMP"
	for n in $LEVELS; do rm -f "$PROJ/gamedata/levl$n.dat" "$PROJ/gamedata/levl$n.hdr"; done
}
trap cleanup EXIT

# altitude:level-number
PAIRS="40:9991 120:9992 220:9993 340:9994"
THEME="$(python3 - "$PROJ" "$SRC" <<'PY'
import sys, os
sys.path.insert(0, os.path.join(sys.argv[1], "tools"))
from popdata import theme_letter, HDR_THEME_OFFSET
raw = open(os.path.join(sys.argv[1], "gamedata", "levl%s.hdr" % sys.argv[2]), "rb").read()
print(theme_letter(raw[HDR_THEME_OFFSET]) or "0")
PY
)"
echo "theme $THEME (from levl$SRC.hdr), tolerance +-$TOL per channel"

fail=0
for pair in $PAIRS; do
	alt="${pair%%:*}"; n="${pair##*:}"
	LEVELS="$LEVELS $n"
	python3 "$PROJ/tools/make_flat_level.py" "$alt" "$n" "$SRC" >/dev/null

	# Straight down at a flat world: every visible cell is the same altitude.
	# terrain_quality=original keeps the shader on the engine's own reading of
	# bigf0's dithered rows rather than our low-pass.
	LOG="$TMP/$n.log"
	"$PROJ/tools/godot_window.sh" "$LOG" --path "$PROJ" --resolution 640x480 \
		-- --shot "$TMP/$n.png" --frames 30 --level "$n" \
		--gfx ground_colour=bigfade --gfx ground_grain=disp0 \
		--gfx terrain_quality=original --gfx sky=flat --gfx shadows=false \
		--cam-dist 30 --cam-pitch 0.0 --cam-yaw 3.1 >/dev/null 2>&1
	if grep -qE "SCRIPT ERROR|Parse Error" "$LOG"; then
		echo "  alt $alt: SCRIPT ERROR while rendering" >&2; fail=1; continue
	fi
	[ -f "$TMP/$n.png" ] || { echo "  alt $alt: no render" >&2; fail=1; continue; }

	python3 - "$PROJ" "$TMP/$n.png" "$THEME" "$alt" "$TOL" <<'PY' || fail=1
import subprocess, sys, os
proj, png, theme, alt, tol = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4]), int(sys.argv[5])
sys.path.insert(0, os.path.join(proj, "tools"))
from engine_ground import load, ground_rgb, luma, chroma
# Flat ground is relief 1 -> cliff row 0 -> the identity permutation, so the
# cliff table is deliberately NOT passed here: this script must keep asserting
# the same numbers it did before cliff0 existed. If cliff0 ever moves a flat
# world's colour, that is the bug, and this is where it shows up.
big, disp, _cliff = load(theme)
want = ground_rgb(big, disp, alt)

# Sample a patch at the centre of the globe, where the surface faces the camera
# and the panel is nowhere near.
W, H = 640, 480
raw = subprocess.run(["ffmpeg","-hide_banner","-loglevel","error","-i",png,
    "-f","rawvideo","-pix_fmt","rgb24","-"], capture_output=True).stdout
if len(raw) != W*H*3:
    print("  alt %d: unexpected frame size" % alt); raise SystemExit(1)
# The window must cover SEVERAL of disp0's 8-cell repeats, or the measured
# mean estimates the local mottle rather than the field: at this camera an
# 80px window spans ~6 cells and its mean wanders +-2 RGB units with the
# framing (measured 2026-08-01: the same render scores dRGB 6.8/4.6/2.9 at
# window radius 40/100/150 — convergence toward the model, i.e. sampling
# variance, not renderer error; the flat and globe projections agree to 0.6
# at radius 150 and differed 1.8 at radius 40).
acc=[0,0,0]; n=0
for y in range(H//2-150, H//2+150):
    for x in range(W//2-150, W//2+150):
        o=(y*W+x)*3
        r,g,b = raw[o], raw[o+1], raw[o+2]
        if r+g+b < 30:          # skip anything black (off-globe)
            continue
        acc[0]+=r; acc[1]+=g; acc[2]+=b; n+=1
if n < 1000:
    print("  alt %d: not enough ground in the crop (%d px)" % (alt, n)); raise SystemExit(1)
got = tuple(v/n for v in acc)
d = [abs(got[i]-want[i]) for i in range(3)]
ok = max(d) <= tol
print("  alt %-4d model (%5.1f,%5.1f,%5.1f)  render (%5.1f,%5.1f,%5.1f)  "
      "dRGB %4.1f  luma %5.1f/%5.1f  chroma %+5.1f/%+5.1f  %s"
      % (alt, want[0],want[1],want[2], got[0],got[1],got[2], max(d),
         luma(want), luma(got), chroma(want), chroma(got),
         "ok" if ok else "MISMATCH"))
raise SystemExit(0 if ok else 1)
PY
done

if [ "$fail" -ne 0 ]; then
	echo "the ground does not match the engine's own arithmetic" >&2
	exit 1
fi
echo "ground colour matches the engine at every altitude"
