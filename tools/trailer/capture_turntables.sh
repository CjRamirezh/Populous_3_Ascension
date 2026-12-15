#!/usr/bin/env bash
# v2 model turntables: ONE model per clip on our own open stage (`--stage`: a
# plateau raised in open sea far from the level's buildings, trees and people),
# so nothing else is ever on screen and nothing overlaps. Ascension look,
# panel cropped. TRAILER_DIR=... tools/trailer/capture_turntables.sh
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; cd "$HERE/../.."
# The 3D view is 1620x911 at (300,84); each model is also zoomed (crop around the
# stage centre, one resample) because the ladder's closest view leaves the small
# ones tiny in a 1080p frame. vf Z gives the crop for zoom Z.
vf() { python3 -c "
z=$1; cy=${2:-0.46}; w=int(1620/z)//2*2; h=int(911/z)//2*2
x=300+810-w//2; y=int(84+cy*911-h/2)
print(f'crop={w}:{h}:{x}:{y},scale=1920:1080:flags=lanczos')"; }
C="--no-flyby --msg-auto-ok --cam-view 0 --focus-cell 110,110 --stage 110,110,8,150 --spin-frames 0.9 --gfx look=ascension"
tt() { n=$1; z=$2; shift 2; [ -s "${TRAILER_DIR}/turn2_$n.mp4" ] && return; TRAILER_VF="$(vf $z ${CY:-0.46})" TRAILER_SKIP=0.3 tools/trailer/capture.sh turn2_$n 3.5 -- $C "$@"; }
tt temple 1.6 --stress-models buildings,1,3,obj133
tt guardtower 1.7 --stress-models buildings,1,3,obj117
tt warriorhut 1.7 --stress-models buildings,1,3,obj141
tt firewarriorhut 1.7 --stress-models buildings,1,3,obj137
tt spyhut 1.8 --stress-models buildings,1,3,obj129
tt boathut 1.7 --stress-models buildings,1,3,obj121
tt balloonhut 1.7 --stress-models buildings,1,3,obj125
tt boat 3.0 --stress-models props,1,3,obj181
tt balloon 1.8 --stress-models props,1,3,obj182
CY=0.30 tt vault 2.3 --cam-view 1 --stress-models monuments,1,3,obj190
echo TURN_DONE
