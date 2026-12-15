#!/usr/bin/env bash
# Capture every rolling demo start to finish, once per look, as source footage
# for picking scenes: $TRAILER_DIR/full_demos/demoN_{faithful,ascension}.mp4.
# Same deterministic run, only --gfx look differs. Each clip is encoded at
# once (CRF 22 by default: source files, not masters) and its avi deleted.
#   TRAILER_DIR=... tools/trailer/capture_full_demos.sh [demo numbers...]
# Replay lengths in game turns (14 per second): 1 698, 2 657, 3 520, 4 807,
# 5 776, 6 1539; a clip runs turns/14 + 2 seconds so the last frame is in.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="${TRAILER_DIR:?set TRAILER_DIR}/full_demos"; mkdir -p "$OUT"
turns_of() { case "$1" in 1) echo 698;; 2) echo 657;; 3) echo 520;; 4) echo 807;; 5) echo 776;; 6) echo 1539;; esac; }
DEMOS=("$@"); [ ${#DEMOS[@]} -gt 0 ] || DEMOS=(1 2 3 4 5 6)
for n in "${DEMOS[@]}"; do
	secs=$(python3 -c "print(round($(turns_of $n)/14 + 2, 1))")
	for l in faithful ascension; do
		free=$(df -k / | awk 'NR==2{print $4}')
		echo "demo $n $l ${secs}s, free $((free/1048576)) GB"
		TRAILER_DIR="$OUT" TRAILER_CRF="${TRAILER_CRF:-22}" "$HERE/capture.sh" demo${n}_$l "$secs" -- \
			--rolling-demo $n --gfx look=$l || echo "FAILED demo $n $l"
	done
done
echo FULL_DEMOS_DONE
