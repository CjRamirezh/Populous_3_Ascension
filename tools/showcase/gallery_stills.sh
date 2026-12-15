#!/usr/bin/env bash
# Render the gallery's still pairs (docs/showcase/gallery/<name>.jpg).
#
#   tools/showcase/gallery_stills.sh [name ...]      # default: every job
#   SC=/scratch/dir tools/showcase/gallery_stills.sh   # raw PNGs land here
#
# One job = one level, framing and sim tick, rendered once with the Faithful
# look (--edition faithful --gfx look=faithful) and once with the Ascension
# look, same deterministic simulation (--rules faithful on both), then joined
# by still_pair.py. SOLO jobs (Ascension-only spells, which need --rules
# ascension) render the Ascension half only. One Godot at a time: this script
# waits for any other to finish before each launch.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
SC="${SC:-/tmp/showcase_stills}"; OUT=docs/showcase/gallery
mkdir -p "$SC" "$OUT"
COMMON="--msg-auto-ok --no-stats-hud --hover-at 1200,90 --deterministic --gfx sky_wind=0"
ALLSP="--all-spells --mana 9999999 --shaman-omni"
CAM="--cam-view 1"

# name|mode|level|capture tick|args       (cells are GAME-frame; see docs/showcase/README.md)
JOBS=$(cat <<'JOBS'
settlement|pair|2025|200|--focus-cell 64,43 --cam-view 1
blast|pair|2019|165|--focus-cell 85,64 ALLSP --spell blast,85,64,100
lightning|pair|2019|130|--focus-cell 85,64 ALLSP --spell lightning,85,64,100
firestorm|pair|2020|160|--focus-cell 62,58 --cam-view 1 --spell-direct firestorm,62,58,100
volcano|pair|2016|330|--focus-cell 84,105 --cam-view 1 --spell-direct volcano,84,105,100
tornado|pair|2016|150|--focus-cell 89,103 --cam-view 1 --spell-direct tornado,89,103,100
swarm|pair|2019|145|--focus-cell 85,64 --cam-view 1 --spell-direct swarm,85,64,100
earthquake|pair|2020|225|--focus-cell 63,60 --cam-view 1 --spell-direct quake,63,60,100
erosion|pair|2019|175|--focus-cell 87,62 --cam-view 1 --spell-direct erode,87,62,100
flatten|pair|2019|140|--focus-cell 87,62 --cam-view 1 --spell-direct flatten,87,62,100
landbridge|pair|2012|240|--focus-cell 62,62 --cam-view 1 --spell-direct landbridge,63,62,100,72,62
swamp|pair|2019|200|--focus-cell 87,62 --cam-view 1 --spell-direct swamp,87,62,100
invisibility|pair|2019|135|--focus-cell 85,67 --cam-view 0 --spawn 85,67,3,0,8,10 --spell-direct invis,85,67,100|700:467:400:253
shield|pair|2019|135|--focus-cell 85,67 --cam-view 0 --spawn 85,67,3,0,8,10 --spell-direct shield,85,67,100|700:467:400:253
bloodlust|pair|2019|135|--focus-cell 85,67 --cam-view 0 --spawn 85,67,3,0,8,10 --spell-direct bloodlust,85,67,100|700:467:400:253
hypnotism|pair|2019|135|--focus-cell 85,67 --cam-view 0 --spawn 85,67,3,3,8,10 --spell-direct hypno,85,67,100|700:467:400:253
convert|pair|2019|135|--focus-cell 85,67 --cam-view 0 --spawn 85,67,1,-1,8,10 --spell-direct convert,85,67,100|700:467:400:253
teleport|pair|2019|135|--focus-cell 85,67 --cam-view 0 --spawn 85,67,3,0,8,10 --spell-direct teleport,85,67,100|700:467:400:253
ghost_army|pair|2019|145|--focus-cell 85,67 --cam-view 0 --spawn 85,67,3,0,8,10 --spell-direct ghost,85,67,100|700:467:400:253
angel|pair|2019|140|--focus-cell 85,64 --cam-view 1 --angel 85,64,100
armageddon|pair|2019|230|--focus-cell 85,64 --cam-view 1 ALLSP --spell armageddon,85,64,100
meteor|solo|2021|170|--rules ascension --focus-cell 118,61 --cam-view 1 --cast-custom meteor,118,61,100,direct
shockwave|solo|2021|230|--rules ascension --focus-cell 118,61 --cam-view 1 --cast-custom shockwave,118,61,100,direct|
hurricane|solo|2024|170|--rules ascension --focus-cell 70,105 --cam-view 2 --cast-custom hurricane,70,105,100,direct
thunderstorm|solo|2017|170|--rules ascension --focus-cell 36,38 --cam-view 1 --cast-custom thunderstorm,36,38,100,direct
blizzard|solo|2012|170|--rules ascension --focus-cell 62,62 --cam-view 1 --cast-custom blizzard,62,62,100,direct
sacrifice|solo|2015|160|--rules ascension --focus-cell 76,63 --cam-view 1 --cast-custom sacrifice,76,63,100,direct
terrain|pair|2012|60|--focus-cell 62,62 --cam-view 0
sky|pair|2003|60|--cam-view 1
building_fire|pair|2025|160|--focus-cell 64,43 --cam-view 1 --ignite-owner 1,100
JOBS
)

shot() { # shot OUT.png LOOK LEVEL TICK ARGS...
	local out="$1" look="$2" level="$3" tick="$4"; shift 4
	while pgrep -x godot >/dev/null; do sleep 5; done
	tools/screenshot.sh "$out" 40 --level "$level" --edition "$look" --gfx "look=$look" \
		--ticks "$tick" $COMMON "$@" >"$out.log" 2>&1 || { echo "FAILED $out (see $out.log)"; return 1; }
}

while IFS='|' read -r name mode level tick args crop; do
	[ -z "$name" ] && continue
	if [ $# -gt 0 ]; then case " $* " in *" $name "*) ;; *) continue ;; esac; fi
	args="${args//ALLSP/$ALLSP}"
	echo "== $name"
	if [ "$mode" = solo ]; then
		shot "$SC/$name.a.png" ascension "$level" "$tick" $args || continue
		python3 tools/showcase/still_pair.py "$OUT/$name.jpg" "$SC/$name.a.png" --solo ${crop:+--crop $crop}
	else
		shot "$SC/$name.f.png" faithful "$level" "$tick" --rules faithful $args || continue
		shot "$SC/$name.a.png" ascension "$level" "$tick" --rules faithful $args || continue
		python3 tools/showcase/still_pair.py "$OUT/$name.jpg" "$SC/$name.f.png" "$SC/$name.a.png" ${crop:+--crop $crop}
	fi
done <<<"$JOBS"
