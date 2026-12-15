#!/usr/bin/env bash
# Draw-cost bench for the Ascension 3D PEOPLE (VAT units): how many triangles
# per person can the GPU afford in a 400-person battle?
# docs/ascension/README.md "Budgets" > "People (VAT)" has the method and the
# results table this fills.
#
#   tools/bench_units.sh                 # full matrix, ~40 runs, ~15-25 min
#   REPS=1 SCALES=1.0 VIEWS=1 tools/bench_units.sh     # a quick smoke
#
# Variants (one run each, ALTERNATED - never one pair, see "Noise" in the
# README: this M1 flips between a 6.8 ms and a 16-22 ms mode between
# consecutive runs, so a lone A/B pair can show a cost that is a mode switch):
#   today  the shipped units (ascension_data/units)
#   x2     bench/units_x2   brave + warrior at ~2x the triangles
#   x25    bench/units_x25  brave + warrior at ~2.5x
# The x2/x25 dirs are built on first use by tools/multiply_unit_vat.py
# (longest-edge bisection that WIDENS the VAT, one new column per new vertex,
# so every vertex still animates). They are bench data, gitignored.
#
# Each run: level 2017, the sim run to tick 40 then frozen (--bench-frozen 90:
# 20 settle frames, 90 timed by the wall clock), N people standing on land
# around the focus (--stress-units N,1,brave+warrior: half running, half
# fighting, animated by the wall clock so they move with the sim frozen),
# 1280x720 windowed, vsync off, render_cap off (the auto cap would shrink the
# s2.0 render), at each resolution_scale x camera view, REPS times, the variant
# order rotated every block.
#
# KEEP THE WINDOW VISIBLE: a macOS window covered by another app is not drawn
# and the loop then spins at ~6.9 ms timing nothing (perf_retina/README.md).
# Run on a quiet machine; note `uptime` before and after.
set -euo pipefail

PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJ"
REPS="${REPS:-3}"
SCALES="${SCALES:-1.0 2.0}"
VIEWS="${VIEWS:-1 0}"                # 1 = default zoom, 0 = closest
N="${N:-400}"
LEVEL="${LEVEL:-2017}"
VARIANTS="${VARIANTS:-today x2 x25}"
RES="${POP_SHOT_RES:-1280x720}"
OUTDIR="${OUTDIR:-$PROJ/bench/results/$(date +%Y%m%d-%H%M%S)}"
mkdir -p "$OUTDIR"
TSV="$OUTDIR/runs.tsv"

unit_dir() {
	case "$1" in
		today) echo "" ;;
		x2) echo "bench/units_x2" ;;
		x25) echo "bench/units_x25" ;;
		*) echo "unknown variant $1" >&2; exit 1 ;;
	esac
}
factor() { case "$1" in x2) echo 2 ;; x25) echo 2.5 ;; esac; }

# Build the heavier units if they are missing (or older than the tool).
for v in $VARIANTS; do
	d="$(unit_dir "$v")"
	[ -z "$d" ] && continue
	if [ ! -f "$d/warrior.json" ] || [ "$d/warrior.json" -ot tools/multiply_unit_vat.py ]; then
		echo "--- building $d ---"
		python3 tools/multiply_unit_vat.py ascension_data/units "$d" "$(factor "$v")" brave warrior
	fi
done

echo "uptime before: $(uptime)" | tee "$OUTDIR/uptime.txt"
printf "variant\tscale\tview\trep\tmed_ms\tp90_ms\tprims\tdraws\tvram_mb\tplaced\tdrawn\tunit_tris\n" > "$TSV"

run_one() {   # variant scale view rep
	local v="$1" s="$2" view="$3" rep="$4" d log extra=()
	d="$(unit_dir "$v")"
	[ -n "$d" ] && extra=(--unit-dir "$PROJ/$d")
	log="$OUTDIR/${v}_s${s}_v${view}_r${rep}.log"
	if ! POP_SHOT_RES="$RES" tools/screenshot.sh "$OUTDIR/${v}_s${s}_v${view}_r${rep}.png" 40 \
		--level "$LEVEL" --edition ascension --ticks 40 --bench-frozen 90 \
		--gfx vsync=0 --gfx render_cap=off --gfx resolution_scale="$s" --gfx unit_model=meshy \
		--cam-view "$view" --stress-units "$N,1,brave+warrior" ${extra[@]+"${extra[@]}"} >"$log" 2>&1; then
		echo "RUN FAILED: $v s$s view$view rep$rep (log: $log)" >&2
		tail -20 "$log" >&2
		exit 1
	fi
	local b p
	b="$(grep -m1 '^BENCH_FROZEN' "$log" || true)"
	p="$(grep -m1 '^STRESS_UNITS ' "$log" | sed -n 's/.*placed=\([0-9]*\).*/\1/p' || true)"
	local dn tr
	dn="$(grep -m1 '^STRESS_UNITS_DRAWN' "$log" | sed -n 's/.*people=\([0-9]*\).*/\1/p' || true)"
	tr="$(grep -m1 '^STRESS_UNITS_DRAWN' "$log" | sed -n 's/.*triangles=\([0-9]*\).*/\1/p' || true)"
	if [ -z "$b" ]; then
		echo "NO BENCH_FROZEN line: $v s$s view$view rep$rep (log: $log)" >&2
		exit 1
	fi
	kv() { echo "$b" | tr ' ' '\n' | sed -n "s/^$1=//p"; }
	printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n" "$v" "$s" "$view" "$rep" \
		"$(kv med_ms)" "$(kv p90_ms)" "$(kv prims)" "$(kv draws)" "$(kv vram_mb)" "${p:-?}" "${dn:-?}" "${tr:-?}" >> "$TSV"
	echo "  $v s$s view$view rep$rep: $(kv med_ms) ms med, $(kv p90_ms) p90, $(kv prims) prims, people drawn ${dn:-?}/${p:-?}"
}

read -r -a VA <<< "$VARIANTS"
NV=${#VA[@]}
blk=0
for rep in $(seq 1 "$REPS"); do
	for s in $SCALES; do
		for view in $VIEWS; do
			# rotate the order every block: today x2 x25, x2 x25 today, ...
			for k in $(seq 0 $((NV - 1))); do
				run_one "${VA[$(((k + blk) % NV))]}" "$s" "$view" "$rep"
			done
			blk=$((blk + 1))
		done
	done
done
echo "uptime after: $(uptime)" | tee -a "$OUTDIR/uptime.txt"

python3 - "$TSV" <<'EOF'
import csv, statistics, sys
rows = list(csv.DictReader(open(sys.argv[1]), delimiter="\t"))
keys = []
for r in rows:
    k = (r["scale"], r["view"], r["variant"])
    if k not in keys:
        keys.append(k)
order = {"today": 0, "x2": 1, "x25": 2}
keys.sort(key=lambda k: (k[0], -int(k[1]), order.get(k[2], 9)))
print()
print("| scale | view | variant | people drawn | people tris | prims | med ms (median of reps; spread) | p90 ms (median) | vram MB |")
print("|---|---|---|---|---|---|---|---|---|")
for k in keys:
    rs = [r for r in rows if (r["scale"], r["view"], r["variant"]) == k]
    med = sorted(float(r["med_ms"]) for r in rs)
    p90 = sorted(float(r["p90_ms"]) for r in rs)
    prims = statistics.median(int(r["prims"]) for r in rs)
    tri = rs[0].get("unit_tris", "?")
    tri = "%.2f M" % (int(tri) / 1e6) if tri.isdigit() else tri
    print("| s%s | %s | %s | %s/%s | %s | %.2f M | %.2f (%.2f-%.2f) | %.2f | %.0f |" % (
        k[0], k[1], k[2], rs[0].get("drawn", "?"), rs[0]["placed"], tri, prims / 1e6,
        statistics.median(med), med[0], med[-1], statistics.median(p90),
        statistics.median(float(r["vram_mb"]) for r in rs)))
EOF
echo
echo "raw runs: $TSV"
