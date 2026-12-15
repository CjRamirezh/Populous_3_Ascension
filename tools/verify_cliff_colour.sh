#!/usr/bin/env bash
# Does our SLOPED ground render the colour the engine's cliff0 remap produces?
#
#   tools/verify_cliff_colour.sh [theme-source-level] [altitude]
#
# The sibling of tools/verify_ground_colour.sh, for the third ground stage.
# That one checks bigf0 + disp0 on flat land; this one checks what cliff0 does
# on top, against tools/engine_ground.py running the engine's own arithmetic
# offline.
#
# WHY THE WORLD IS STILL FLAT. cliff0's row comes from the cell's local relief,
# so the obvious test is "render a slope". That is the wrong experiment: a slope
# moves the altitude, the light byte AND the relief at once, and the screen mean
# then mixes many altitudes. Three variables, one number — exactly the shape of
# measurement that gave this project contradictory answers about ground colour
# for five sessions. So the world stays FLAT (altitude and light uniform and
# known) and `--gfx ground_relief=<n>` pins the relief field instead. One
# variable moves, and the offline model predicts the result before the render.
#
# The relief field's own arithmetic — clamp((max-min of the 3x3) >> 3, 1, 127) —
# is a pure function and is checked separately in tests/run_tests.gd
# (test_cell_relief). Between the two, both halves of the decode are pinned.
#
# RELIEF 1 IS THE CONTROL: flat land really has relief 1, cliff row 0 is the
# identity permutation in all 36 themes, and so that row must reproduce the
# no-cliff answer to the last digit. If it does not, cliff0 is being applied
# where the original applies nothing.
#
# Nothing here is committed. The flat level is generated into gamedata/,
# rendered, and deleted again.
set -euo pipefail
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="${1:-2001}"
ALT="${2:-220}"
LEVEL=9995
TOL=8            # RGB units per channel; the renderer is float and tonemapped

TMP="$(mktemp -d)"
cleanup() {
	rm -rf "$TMP"
	rm -f "$PROJ/gamedata/levl$LEVEL.dat" "$PROJ/gamedata/levl$LEVEL.hdr"
}
trap cleanup EXIT

# relief bytes to sweep. 1 = flat land (the identity control); 8 and 40 sit in
# cliff0's flat plateau of rows 1-15; 68/100/127 walk the darkening ramp.
#
# 160/255 are the OTHER TENANT — burn intensity, cliff0 rows 32..63, the
# charring-and-lava ramp. It went unswept for as long as nothing wrote it, and
# the shader's comment claimed it "would render correctly if it did", which is
# the same shape of claim as the `bigfade_open_sea_row` uniform that was
# declared and never read. Volcano's lava writes it now (sim/Spells.gd), so it
# is measured like every other row.
RELIEFS="1 8 40 68 100 127 160 255"
THEME="$(python3 - "$PROJ" "$SRC" <<'PY'
import sys, os
sys.path.insert(0, os.path.join(sys.argv[1], "tools"))
from popdata import theme_letter, HDR_THEME_OFFSET
raw = open(os.path.join(sys.argv[1], "gamedata", "levl%s.hdr" % sys.argv[2]), "rb").read()
print(theme_letter(raw[HDR_THEME_OFFSET]) or "0")
PY
)"
echo "theme $THEME (from levl$SRC.hdr), flat world at altitude $ALT, tolerance +-$TOL"

if [ ! -f "$PROJ/gamedata/landscape/cliff_$THEME.png" ]; then
	echo "no gamedata/landscape/cliff_$THEME.png — run tools/convert_cliff.py" >&2
	exit 1
fi

python3 "$PROJ/tools/make_flat_level.py" "$ALT" "$LEVEL" "$SRC" >/dev/null

fail=0
for relief in $RELIEFS; do
	LOG="$TMP/$relief.log"
	"$PROJ/tools/godot_window.sh" "$LOG" --path "$PROJ" --resolution 640x480 \
		-- --shot "$TMP/$relief.png" --frames 30 --level "$LEVEL" \
		--gfx ground_colour=bigfade --gfx ground_grain=disp0 \
		--gfx terrain_quality=original --gfx sky=flat --gfx shadows=false \
		--gfx ground_cliff=1 --gfx ground_relief="$relief" \
		--cam-dist 30 --cam-pitch 0.0 --cam-yaw 3.1 >/dev/null 2>&1
	if grep -qE "SCRIPT ERROR|Parse Error" "$LOG"; then
		echo "  relief $relief: SCRIPT ERROR while rendering" >&2; fail=1; continue
	fi
	if ! grep -q "Relief FORCED to $relief " "$LOG"; then
		echo "  relief $relief: the override never took — check --gfx ground_relief" >&2
		fail=1; continue
	fi
	[ -f "$TMP/$relief.png" ] || { echo "  relief $relief: no render" >&2; fail=1; continue; }

	python3 - "$PROJ" "$TMP/$relief.png" "$THEME" "$ALT" "$relief" "$TOL" <<'PY' || fail=1
import subprocess, sys, os
proj, png, theme = sys.argv[1], sys.argv[2], sys.argv[3]
alt, relief, tol = int(sys.argv[4]), int(sys.argv[5]), int(sys.argv[6])
sys.path.insert(0, os.path.join(proj, "tools"))
from engine_ground import load, ground_rgb, luma, chroma, CLIFF_SHIFT
big, disp, cliff = load(theme)
want = ground_rgb(big, disp, alt, cliff=cliff, relief=relief)
plain = ground_rgb(big, disp, alt)
if relief >> CLIFF_SHIFT == 0 and want != plain:
    print("  MODEL BUG: cliff row 0 is not the identity for theme %s" % theme)
    raise SystemExit(1)

W, H = 640, 480
raw = subprocess.run(["ffmpeg","-hide_banner","-loglevel","error","-i",png,
    "-f","rawvideo","-pix_fmt","rgb24","-"], capture_output=True).stdout
if len(raw) != W*H*3:
    print("  relief %d: unexpected frame size" % relief); raise SystemExit(1)
# Wide window on purpose: it must span several of disp0's 8-cell repeats or
# the mean estimates the local mottle, not the field — see the measurement
# note in verify_ground_colour.sh (dRGB 6.8 -> 2.9 purely by widening).
acc=[0,0,0]; n=0
for y in range(H//2-150, H//2+150):
    for x in range(W//2-150, W//2+150):
        o=(y*W+x)*3
        r,g,b = raw[o], raw[o+1], raw[o+2]
        if r+g+b < 30:          # skip anything black (off-globe)
            continue
        acc[0]+=r; acc[1]+=g; acc[2]+=b; n+=1
if n < 1000:
    print("  relief %d: not enough ground in the crop (%d px)" % (relief, n)); raise SystemExit(1)
got = tuple(v/n for v in acc)
d = [abs(got[i]-want[i]) for i in range(3)]
ok = max(d) <= tol
moved = max(abs(want[i]-plain[i]) for i in range(3))
print("  relief %-4d row %-3d model (%5.1f,%5.1f,%5.1f)  render (%5.1f,%5.1f,%5.1f)  "
      "dRGB %4.1f  moved-from-row0 %5.1f  chroma %+5.1f/%+5.1f  %s"
      % (relief, relief >> CLIFF_SHIFT, want[0],want[1],want[2], got[0],got[1],got[2],
         max(d), moved, chroma(want), chroma(got), "ok" if ok else "MISMATCH"))
raise SystemExit(0 if ok else 1)
PY
done

if [ "$fail" -ne 0 ]; then
	echo "the cliff0 remap does not match the engine's own arithmetic" >&2
	exit 1
fi
echo "cliff0 matches the engine at every relief level"
