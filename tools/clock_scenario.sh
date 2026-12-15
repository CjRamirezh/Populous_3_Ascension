#!/usr/bin/env bash
# The clock replay scenario, our side (docs/engine/decodes/clock_probe_scenario.md).
#
#   tools/clock_scenario.sh [edition] [max-seconds] [extra game args]   (default: faithful 900)
#
# One WINDOWED run of level 2001 (level 1) with deterministic inputs, logging
# the game turn and wall ms of every event as CLOCK_EVENT lines:
#   (a) no input for 125 s after the opening box's OK: every birth, and the box
#       opening;
#   (b) the shaman walks HOME -> FAR -> HOME -> FAR -> HOME (game-frame cells
#       (69,52) <-> (63,55), 3 s rest at each end);
#   (c) Blast at (64,52), twice, each time the spell's charge is back.
# The events go to $POP_PROBE_DIR/clock_scenario_<edition>.log and a CSV for
# tools/clock_compare.py to $POP_PROBE_DIR/clock_scenario_<edition>.csv.
set -euo pipefail
ED="${1:-faithful}"
MAXS="${2:-900}"
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RES="${POP_SHOT_RES:-1280x720}"
DIR="${POP_PROBE_DIR:-${TMPDIR:-/tmp}}"
LOG="$DIR/clock_scenario_${ED}.log"
CSV="$DIR/clock_scenario_${ED}.csv"
export POP_SHOT_TIMEOUT="${POP_SHOT_TIMEOUT:-$((MAXS + 150))}"
rm -f "$LOG"
"$PROJ/tools/godot_window.sh" "$LOG" --path "$PROJ" --resolution "$RES" --position 0,0 \
	-- --resolution "$RES" --edition "$ED" --level 2001 --msg-auto-ok --clock-scenario "$MAXS" "${@:3}"
if grep -qE "SCRIPT ERROR|Parse Error|Failed to load script" "$LOG"; then
	echo "SCRIPT ERRORS in $LOG" >&2
	exit 2
fi
grep -E "CLOCK_EVENT|CLOCK_PROBE_SUMMARY" "$LOG" | cut -c1-200
python3 -I "$PROJ/tools/clock_compare.py" --ours-log "$LOG" --write-csv "$CSV"
echo "log: $LOG"
echo "csv: $CSV"
