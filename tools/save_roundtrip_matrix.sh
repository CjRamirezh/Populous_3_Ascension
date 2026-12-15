#!/usr/bin/env bash
# THE SAVE ROUND TRIP ACROSS SITUATIONS: tools/verify_save_roundtrip.sh run on
# each scenario below, each with a state in flight at the save tick (a duel, a
# melee, a fireball, a shatter's debris, a tornado carrying debris, a Blizzard,
# a soul mid-ascent under the Ascension death look). Results and what each one
# exercises: docs/save-roundtrip-matrix.md.
#
#   tools/save_roundtrip_matrix.sh            # every scenario
#   tools/save_roundtrip_matrix.sh duel melee # only these
#   P=2 tools/save_roundtrip_matrix.sh        # parallel runs (default 3)
#
# Each run is ~2-3 minutes headless (one saving run, one loading run); the
# `spirit_windowed` row renders under xvfb-run (WINDOWED=1), because the 3D
# people and SpiritVfx are only built when something is drawn.
# Exit status: 0 when every selected scenario passed.
set -uo pipefail
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# name | level | save tick | turns | EXTRA (both runs) | A_EXTRA (saving run only) | WINDOWED
SCENARIOS=$(cat <<'EOF'
quiet|2001|300|300|||
baseline_2006|2006|2400|400|||
rolling_demo|2006|400|300|--rolling-demo 2||
battle_2025|2025|3000|300|||
battle_2025_asc|2025|3000|300|--rules ascension||
duel|2006|2400|300||--spawn 68,50,3,0,1,2390 --spawn 69,50,3,1,1,2390|
melee|2006|2400|300||--spawn 68,52,3,0,6,2380 --spawn 70,52,3,1,6,2380 --spawn 69,53,2,1,6,2380|
melee_asc|2006|2400|300|--rules ascension|--spawn 68,52,3,0,6,2380 --spawn 70,52,3,1,6,2380 --spawn 69,53,2,1,6,2380|
fw_volley|2006|2400|300||--fw-duel 66,50,2397 --fw-duel 66,54,2399,5|
shatter_chunks|2006|2400|300|--gfx debris_style=chunks|--shatter 112,72,4,2397|
shatter_original|2006|2400|300|--gfx debris_style=original|--shatter 112,72,4,2397|
tornado_debris|2006|2400|300|--gfx debris_style=chunks|--spell-direct tornado,112,72,2380 --shatter 112,72,4,2390|
blizzard|2006|2400|400|--rules ascension|--cast-custom blizzard,66,50,2300,direct|
spirit_windowed|2001|60|240|--rules ascension --gfx look=ascension|--spawn 60,45,2,0,4,8,1 --kill 60,45,40|1
EOF
)

want=" $* "
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
run_one() {
	local line="$1" n lv st tu ex ax win
	IFS='|' read -r n lv st tu ex ax win <<<"$line"
	WINDOWED="$win" EXTRA="$ex" A_EXTRA="$ax" "$PROJ/tools/verify_save_roundtrip.sh" "$lv" "$st" "$tu" \
		>"$OUT/$n.log" 2>&1
	echo "$n: $(grep -m1 RESULT "$OUT/$n.log" || echo 'RESULT: FAILED — no result line')"
}
export -f run_one
export PROJ OUT
sel=""
while IFS= read -r line; do
	n="${line%%|*}"
	if [ $# -eq 0 ] || [[ "$want" == *" $n "* ]]; then
		sel+="$line"$'\n'
	fi
done <<<"$SCENARIOS"
printf '%s' "$sel" | xargs -P "${P:-3}" -I{} bash -c 'run_one "$@"' _ {} | tee "$OUT/summary.txt"
for f in "$OUT"/*.log; do
	if ! grep -q "RESULT: passed" "$f"; then
		echo "--- $(basename "$f" .log)"; grep -A30 RESULT "$f" | head -32 | cut -c1-220
	fi
done
! grep -qv "RESULT: passed" "$OUT/summary.txt"
