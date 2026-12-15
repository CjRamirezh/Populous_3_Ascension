#!/usr/bin/env bash
# Single-feature A/B stills for the gallery (docs/showcase/gallery/<name>.jpg):
# the Ascension edition and look on both halves, the LEFT half with one look
# key (or several) put back to its original value, so a model family, a smoke
# or a debris style is compared on its own with everything else unchanged.
#
#   tools/showcase/gallery_keys.sh [name ...]    SC=<scratch dir> for raw PNGs
#
# name|level (- for none)|tick|left-half --gfx overrides|args|crop
# One Godot at a time (waits for any other before each launch).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
SC="${SC:-/tmp/showcase_stills}"; OUT=docs/showcase/gallery
mkdir -p "$SC" "$OUT"
COMMON="--msg-auto-ok --no-stats-hud --hover-at 1200,90 --deterministic --gfx sky_wind=0 --rules faithful"

JOBS=$(cat <<'JOBS'
buildings|2019|80|hut_model=original,guardpost_model=original,tower_lookout=original|--focus-cell 85,66 --cam-view 0|
units|2019|110|unit_model=original,carry_bundle=simple|--focus-cell 85,67 --cam-view 0 --spawn 85,67,2,0,4,10 --spawn 86,67,3,0,4,10 --spawn 87,67,4,0,3,10 --spawn 85,68,5,0,3,10 --spawn 86,68,6,0,2,10 --spawn 87,68,7,0,1,10|480:320:350:320
trees|2020|60|tree_model=original|--focus-cell 64,63 --cam-view 0|
monuments|2001|30|monument_model=original,talon_model=original|--focus-cell 64,54 --cam-view 0 --model obj190,obj082,obj030|
vehicles|-|450|boat_model=original,balloon_model=original|--rolling-demo 5|
smoke_chimney|2001|420|chimney_smoke=original|--focus-cell 61,50 --cam-view 0|
smoke_ruins|2025|560|ruin_smoke=original|--focus-cell 64,43 --cam-view 1 --ignite-owner 1,100|
JOBS
)

shot() { # shot OUT.png OVERRIDES LEVEL TICK ARGS...
	local out="$1" ov="$2" level="$3" tick="$4"; shift 4
	local lv=(); [ "$level" != - ] && lv=(--level "$level")
	local gf=(); IFS=, read -ra kv <<<"$ov"; for x in ${kv[@]+"${kv[@]}"}; do [ -n "$x" ] && gf+=(--gfx "$x"); done
	while pgrep -x godot >/dev/null; do sleep 5; done
	tools/screenshot.sh "$out" 40 ${lv[@]+"${lv[@]}"} --edition ascension --gfx look=ascension \
		--ticks "$tick" $COMMON ${gf[@]+"${gf[@]}"} "$@" >"$out.log" 2>&1 || { echo "FAILED $out (see $out.log)"; return 1; }
}

while IFS='|' read -r name level tick ov args crop; do
	[ -z "$name" ] && continue
	if [ $# -gt 0 ]; then case " $* " in *" $name "*) ;; *) continue ;; esac; fi
	echo "== $name"
	shot "$SC/$name.o.png" "$ov" "$level" "$tick" $args || continue
	shot "$SC/$name.a.png" "" "$level" "$tick" $args || continue
	python3 tools/showcase/still_pair.py "$OUT/$name.jpg" "$SC/$name.o.png" "$SC/$name.a.png" \
		--labels "Original:Ascension" ${crop:+--crop $crop}
done <<<"$JOBS"
