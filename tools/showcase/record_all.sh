#!/usr/bin/env bash
# Record every showcase clip's raw footage into $SC (see docs/showcase/README.md).
#
#   SC=/scratch/dir tools/showcase/record_all.sh [name ...]
#
# Then encode with tools/showcase/encode_all.sh and build the README GIFs with
# tools/showcase/readme_gifs.sh. Cells are GAME-frame. One Godot at a time.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
SC="${SC:?set SC to a scratch folder for the raw recordings}"; export SC
H="--hover-at 1200,90 --cam-view 1"
P=tools/showcase/pair.sh; SO=tools/showcase/solo.sh
run() { # run NAME cmd...  (skips unless NAME is requested or no names given)
	local n="$1"; shift
	if [ "${#NAMES[@]}" -gt 0 ]; then case " ${NAMES[*]} " in *" $n "*) ;; *) return 0 ;; esac; fi
	echo "== $n"; "$@"
}
NAMES=("$@")
run flip     $SO flip 420 --rolling-demo 5 --gfx look=faithful --look-flip 100 --look-flip 130 --look-flip 439 --look-flip 458 --look-flip 477
run bases_a  $P bases_a 450 --rolling-demo 5
run battle_r6 $P battle_r6 700 --rolling-demo 6
run fires25  $P fires25 160 --level 2025 --focus-cell 64,43 $H --ignite-owner 1,185
run custom_mf env REC_SECONDS=50 $SO custom_mf 152 --level 2021 --rules ascension --focus-cell 118,61 $H --cast-custom meteor,118,61,162,direct --spell-direct firestorm,118,61,200
run custom_h env REC_SECONDS=52 $SO custom_h 152 --level 2024 --rules ascension --focus-cell 70,105 --hover-at 1200,90 --cam-view 2 --cast-custom hurricane,70,105,160,direct
run custom_t env REC_SECONDS=115 $SO custom_t 152 --level 2017 --rules ascension --focus-cell 36,38 $H --cast-custom thunderstorm,36,38,160,direct
run custom_b env REC_SECONDS=52 $SO custom_b 152 --level 2012 --rules ascension --focus-cell 62,62 $H --cast-custom blizzard,62,62,160,direct
# Sacrifice: level 2021's mountain top, the player's shaman in the open with 12 braves spawned round her (tick 60);
# the cast (tick 200, recording from 100) draws them in, lifts her, blasts, and the clip keeps the aftermath.
run custom_c env REC_SECONDS=24 $SO custom_c 100 --level 2021 --rules ascension --focus-cell 24,67 --cam-view 0 --hover-at 1200,90 --msg-auto-ok --spawn 24,70,2,0,12,60 --cast-custom sacrifice,24,69,200,direct

# --- The gallery's spell clips (04_spell_*): each original spell as a Faithful + Ascension pair, the same
# setups as gallery_stills.sh (levels, cells, flags) with the record starting at tick 100 and the cast at
# tick 200. REC_SECONDS follows the spell's life (recording.md, "Clip length follows the spell").
G="--hover-at 1200,90"
ALLSP="--all-spells --mana 9999999 --shaman-omni"
# The people spells need open, quiet ground: level 9990's flat bowl (a corner near the beach at 112,114) has no
# building to demolish, no fire and nobody else fighting. The group is spawned at turn 60, just before the record.
PEOPLE="--level 9990 --focus-cell 112,114 --cam-view 0 $G"
sp() { # sp NAME SECONDS ARGS...   (a pair named spell_NAME)
	local n="$1" s="$2"; shift 2
	run "spell_$n" env REC_SECONDS="$s" $P "spell_$n" 100 "$@"
}
sp blast        14 --level 2019 --focus-cell 85,64 --cam-view 1 $G $ALLSP --spell blast,85,64,200
sp lightning    14 --level 2019 --focus-cell 85,64 --cam-view 1 $G $ALLSP --spell lightning,85,64,200
sp firestorm     45 --level 2020 --focus-cell 62,58 --cam-view 1 $G --spell-direct firestorm,62,58,200
sp volcano       60 --level 2016 --focus-cell 84,105 --cam-view 1 $G --spell-direct volcano,84,105,200
sp tornado       45 --level 2016 --focus-cell 89,103 --cam-view 1 $G --spell-direct tornado,89,103,200
sp swarm         35 --level 2019 --focus-cell 85,64 --cam-view 1 $G --spell-direct swarm,85,64,200
sp earthquake    40 --level 2020 --focus-cell 63,60 --cam-view 1 $G --spell-direct quake,63,60,200
sp erosion       40 --level 2019 --focus-cell 87,62 --cam-view 1 $G --spell-direct erode,87,62,200
sp flatten       30 --level 2019 --focus-cell 87,62 --cam-view 1 $G --spell-direct flatten,87,62,200
sp landbridge    40 --level 2012 --focus-cell 62,62 --cam-view 1 $G --spell-direct landbridge,63,62,200,72,62
sp swamp         40 --level 2019 --focus-cell 87,62 --cam-view 1 $G --spell-direct swamp,87,62,200
sp armageddon    70 --level 2019 --focus-cell 85,64 --cam-view 1 $G $ALLSP --spell armageddon,85,64,200
sp angel         75 --level 2019 --focus-cell 85,64 --cam-view 1 $G --angel 85,64,200
sp invisibility  17 $PEOPLE --spawn 112,114,3,0,8,60 --spell-direct invis,112,114,200
sp shield        17 $PEOPLE --spawn 112,114,3,0,8,60 --spell-direct shield,112,114,200
sp bloodlust     17 $PEOPLE --spawn 112,114,3,0,8,60 --spell-direct bloodlust,112,114,200
sp hypnotism     17 $PEOPLE --spawn 112,114,3,3,8,60 --spell-direct hypno,112,114,200
sp convert       17 $PEOPLE --spawn 112,114,1,-1,8,60 --spell-direct convert,112,114,200
sp teleport      17 $PEOPLE --spawn 112,114,3,0,8,60 --spell-direct teleport,112,114,200
sp ghost_army    17 $PEOPLE --spawn 112,114,3,0,8,60 --spell-direct ghost,112,114,200
# Shockwave has no other clip: Ascension rules, solo.
run spell_shockwave env REC_SECONDS=30 $SO spell_shockwave 100 --level 2021 --rules ascension --focus-cell 24,68 --cam-view 0 $G --cast-custom shockwave,24,73,200,direct
# Meteor alone (05_custom_meteor_firestorm starts after the fall and carries a Firestorm too).
run spell_meteor env REC_SECONDS=30 $SO spell_meteor 100 --level 2021 --rules ascension --focus-cell 118,61 --cam-view 1 $G --cast-custom meteor,118,61,200,direct
