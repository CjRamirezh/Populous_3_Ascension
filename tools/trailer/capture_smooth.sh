#!/usr/bin/env bash
# Re-capture every game clip of the cut with Godot FRONTMOST (POP_SHOT_FOCUS=1).
#
# WHY: tools/godot_window.sh hands the keyboard back to the previous app after
# 1.2 s, and macOS then draws a background Godot window at only ~12 Hz even
# under Movie Maker's fixed 60 fps step: the camera moves every frame (SPINDBG
# log) but the avi holds each picture for 4-5 frames (frame diffs: one jump
# per 5 frames, near zero between). Focused, every frame is new. So any clip
# for the cut must be captured with the window in front - this takes over the
# screen for the run, so keep the list short (only what the cut uses).
#
#   TRAILER_DIR=... tools/trailer/capture_smooth.sh [spells|turntables|demos]...
# Spell clips are captured from the effect's start (SKIP) for the length the
# cut shows, so their `start` in shots.txt is 0.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; cd "$HERE/../.."
: "${TRAILER_DIR:?set TRAILER_DIR}"
export POP_SHOT_FOCUS=1 TRAILER_CRF="${TRAILER_CRF:-18}"
PANEL="crop=1620:911:300:84,scale=1920:1080:flags=lanczos"
C="--no-flyby --msg-auto-ok"
what=("$@"); [ ${#what[@]} -gt 0 ] || what=(spells turntables demos)
has() { for w in "${what[@]}"; do [ "$w" = "$1" ] && return 0; done; return 1; }

spell() { n=$1; sk=$2; du=$3; vw=$4; shift 4
	for l in faithful ascension; do
		d=$du; [ $l = faithful ] && d=3.0
		TRAILER_VF="$PANEL" TRAILER_SKIP=$sk tools/trailer/capture.sh sm_spell_${n}_$l $d -- $C --cam-view $vw \
			--focus-cell 66,50 --gfx look=$l "$@"
	done
}
if has spells; then
	spell lightning 0.5 3.5 0 --charges lightning,2 --spell lightning,66,50,30
	spell volcano 2.2 4.0 1 --spell-direct volcano,66,50,30
	spell firestorm 1.0 4.0 1 --spell-direct firestorm,66,50,30
	spell quake 1.0 4.0 1 --spell-direct quake,66,50,30
	spell tornado 1.0 4.0 1 --spell-direct tornado,66,50,30
	spell swarm 1.0 4.0 0 --spell-direct swarm,66,50,30,1
	spell armageddon 0.8 4.0 1 --armageddon 66,50,30
	spell aod 1.0 4.0 1 --angel 66,50,30
fi
if has turntables; then
	sed -e 's/turn2_/sm_turn_/g' tools/trailer/capture_turntables.sh > "$TRAILER_DIR/.tt.sh"
	# the turntable script cd's relative to itself: run it from tools/trailer
	cp "$TRAILER_DIR/.tt.sh" tools/trailer/.tt_tmp.sh; bash tools/trailer/.tt_tmp.sh; rm -f tools/trailer/.tt_tmp.sh
fi
if has demos; then
	# The replayed camera steps once per game turn (~12 Hz). Ascension smooths it
	# (flyby_smooth); the Faithful pass gets the same smoothing so the clip is not
	# a slideshow - the look is untouched, only the camera is drawn between steps.
	# demo 6 stops at 20.5 s: a message box opens at tick 425 and freezes the sim,
	# so a longer clip would never reach its tick and would record for ever.
	demo() { n=$1; l=$2; secs=$3
		TRAILER_CRF=20 tools/trailer/capture.sh sm_demo${n}_$l $secs -- --rolling-demo $n --gfx look=$l --gfx flyby_smooth=1; }
	demo 5 faithful 34.5
	demo 5 ascension 42.5
	demo 2 faithful 30.5
	demo 2 ascension 30.5
	demo 4 faithful 8.8
	demo 4 ascension 8.8
	demo 6 ascension 20.5
fi
echo SMOOTH_DONE
