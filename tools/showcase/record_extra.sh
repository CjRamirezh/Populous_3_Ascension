#!/usr/bin/env bash
# The long recordings: level 1's launch and opening flyby, and one whole rolling
# demo, each as a Faithful + Ascension pair (same rules, same sim clock, only the
# look differs). Raw footage lands in $SC; encode with encode_all.sh.
#
#   SC=/scratch/dir tools/showcase/record_extra.sh [flyby | demo]
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
SC="${SC:?set SC to a scratch folder}"; export SC
P=tools/showcase/pair.sh
# (Tried --fixed-fps: both looks end on the same turn, but the recorder's frames are not evenly spaced in game
# time, so the halves drifted further apart than without it. Plain wall-clock recording keeps them within a few seconds.)
case "${1:-all}" in
all|flyby) REC_SECONDS=${FLYBY_SECONDS:-38} $P flyby 1 --level 2001 --flyby --hover-at 1270,5 ;;
esac
case "${1:-all}" in
all|demo) REC_IGNORE_ERRORS=1 REC_SECONDS=${DEMO_SECONDS:-58} $P demo5 1 --rolling-demo 5 ;;
esac
