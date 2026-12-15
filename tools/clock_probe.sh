#!/usr/bin/env bash
# Does our running game turn wall time into game turns at the exe's rate?
#
#   tools/clock_probe.sh <level> <seconds> [extra game args...]
#
# Runs the level WINDOWED (godot_window.sh; never --headless: its frame pacing
# bears no relation to the draw cap, docs/engine/decodes/game_clock_audit.md
# §6) once in the Ascension edition and once in Faithful, each with
# `--clock-probe <seconds>`, and prints both CLOCK_PROBE_SUMMARY lines. The
# per-second CLOCK_PROBE lines go to $POP_PROBE_DIR (default: the temp dir).
# Expected: 12.048 game turns and 12.048 input turns per wall second at game
# speed 0 (83 ms deadlines), in both editions, whatever the draw cap (40 / 60).
# A box opened by the level script pauses the game, so --msg-auto-ok presses
# OK for you. Set POP_SHOT_RES (default 1280x720) to change the window.
set -euo pipefail
LEVEL="${1:?usage: tools/clock_probe.sh <level> <seconds> [game args]}"
SECS="${2:?usage: tools/clock_probe.sh <level> <seconds> [game args]}"
shift 2
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RES="${POP_SHOT_RES:-1280x720}"
DIR="${POP_PROBE_DIR:-${TMPDIR:-/tmp}}"
export POP_SHOT_TIMEOUT="${POP_SHOT_TIMEOUT:-$((SECS + 150))}"
for ED in ascension faithful; do
	LOG="$DIR/clock_probe_${LEVEL}_${ED}.log"
	rm -f "$LOG"
	"$PROJ/tools/godot_window.sh" "$LOG" --path "$PROJ" --resolution "$RES" --position 0,0 \
		-- --resolution "$RES" --edition "$ED" --level "$LEVEL" --msg-auto-ok --clock-probe "$SECS" "$@"
	if grep -qE "SCRIPT ERROR|Parse Error|Failed to load script" "$LOG"; then
		echo "$ED: SCRIPT ERRORS in $LOG" >&2
		exit 2
	fi
	echo "== $ED (level $LEVEL, ${SECS}s, log $LOG)"
	grep -E "CLOCK_PROBE_SUMMARY" "$LOG" || echo "(no summary: the run did not reach the level)" >&2
done
