#!/bin/sh
# Bake the Ascension BRAVE (docs/ascension/units.md) from the Meshy API rig into
# ascension_data/units/. The Meshy GLBs are gitignored (large); pass their folder if
# this checkout does not hold them:
#   tools/blender/bake_brave.sh [/path/to/ascension/meshy/units_v1/api_brave]
# The rig's hand weights are repaired first (fix_unit_hand_weights.py ->
# brave_rigged_fixed.glb beside it). Clip sub-ranges are in each action's own frames
# (24 fps), chosen by tracking the hands and feet through the clip (one swing of the
# chop, one stride of the carry); `!once` marks a one-shot. Which engine bank plays
# which clip, and how fast, is ascension_data/units/brave_clips.json - not this
# script. The brave's own texture is used as it comes (a blue loincloth is the tribe
# cloth); the retired concept brave's repaint is tools/blender/paint_brave_outfit.py.
# The wood-carry banks play carry_run (bank 9: Meshy text-to-motion Prime, a brisk WALK with the
# bundle held at the chest, the upright v4 take, two full strides 6-54 of the 24 fps resample (48
# rows), root travel taken out) and carry_stand (bank 10: the same bundle held planted); both baked with +ground so the
# feet touch the floor. The old `carry` (Mixamo-style Meshy walk) stays baked for A/B.
set -e
REPO=$(cd "$(dirname "$0")/../.." && pwd)
SRC=${1:-$REPO/ascension/meshy/units_v1/api_brave}
BLENDER=${BLENDER:-/Applications/Blender.app/Contents/MacOS/Blender}
RIG=$SRC/brave_rigged_fixed.glb
# repaired again whenever the repair script is newer than its result (a stale _fixed.glb baked the old weights)
if [ ! -f "$RIG" ] || [ "$REPO/tools/blender/fix_unit_hand_weights.py" -nt "$RIG" ]; then
	"$BLENDER" -b --factory-startup --python "$REPO/tools/blender/fix_unit_hand_weights.py" -- "$SRC/brave_rigged.glb"
fi
A=$SRC/brave_clips_a.glb
# the Mixamo / Meshy-motion clips come from the brave's own retarget (retarget_units.sh ->
# retargeted/brave_new.glb); his Cheer is in clips_a
G=${NEW:-$REPO/ascension/meshy/units_v1/retargeted/brave_new.glb}
. "$REPO/tools/blender/new_unit_clips.sh"
NEWCLIPS=$(printf %s "$NEWCLIPS" | sed "s#cheer=$G\#Cheer#cheer=$A\#Cheer#")
"$BLENDER" -b --python "$REPO/tools/blender/bake_unit_vat.py" -- \
	--unit brave --rig "$RIG" --tris 3200 \
	--clip "stand=$A#Idle" \
	--clip "run=$SRC/brave_run.glb" \
	--clip "chop=$A#Axe@80-112" \
	--clip "hammer=$A#Hammer@6-41" \
	--clip "carry=$A#Carry@6-58" \
	--clip "die=$A#dying!once" \
	--clip "fly=$A#Fall1" \
	--clip "knocked=$A#falling_down!once" \
	--clip "swim=$A#Swim" \
	--clip "sit=$A#Sit" \
	$NEWCLIPS \
	--clip "carry_run=$G#sm_carry_run@6-54+ground%48" \
	--clip "carry_stand=$G#sm_carry_stand@1-96+ground%24" \
	$DROWNCLIP \
	$DEATHCLIPS \
	--samples 24 --tex 1024 \
	--out "${OUT:-$REPO/ascension_data/units}" \
	${PREVIEW:+--preview "$PREVIEW" --preview-size 120}
