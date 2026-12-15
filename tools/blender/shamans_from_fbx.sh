#!/bin/sh
# Convert Meshy's FBX downloads (shamans_v1/src/<tribe>/, src/staff_<tribe>/) into the
# shamans_v1/shaman_<tribe>.glb and staff_<tribe>.glb that retarget_shamans.sh and
# bake_tribal_shaman.sh read (tools/blender/fbx_to_glb_shaman.py). Blue has no Meshy staff.
#   tools/blender/shamans_from_fbx.sh [shamans_v1 folder]     (OUT=<dir> to write elsewhere)
set -e
REPO=$(cd "$(dirname "$0")/../.." && pwd)
V1=${1:-$REPO/ascension/meshy/shamans_v1}
OUT=${OUT:-$V1}
BLENDER=${BLENDER:-/Applications/Blender.app/Contents/MacOS/Blender}
mkdir -p "$OUT"
conv() { # in-dir out-name
	f=$(ls "$1"/*.fbx | head -1)
	"$BLENDER" -b --factory-startup --python-exit-code 1 --python "$REPO/tools/blender/fbx_to_glb_shaman.py" -- \
		"$f" "${f%.fbx}.png" "$OUT/$2.glb"
}
for t in blue red green yellow; do
	[ -z "$ONLY" ] || [ "$ONLY" = "$t" ] || continue
	conv "$V1/src/$t" "shaman_$t"
	[ -d "$V1/src/staff_$t" ] && conv "$V1/src/staff_$t" "staff_$t"
done
true
