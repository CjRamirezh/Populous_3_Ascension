#!/bin/bash
# tools/showcase/encode_spells.sh [name ...] : encode the gallery's spell clips (04_spell_*) from the raw
# recordings that record_all.sh wrote into $SC (spell_NAME.f.mp4 / spell_NAME.a.mp4) into docs/showcase/clips/.
# Then tools/showcase/gallery_gifs.sh cuts the small gallery GIFs from those MP4s.
#
# Per clip: SSF / SSA = where each half starts in its raw recording (seconds), picked from a contact sheet so
# the cast sits ~1.5 s into the clip in both halves; T = output length; LS = how much the Faithful (left) half
# is slowed so both halves cover the same game progress (the Ascension look runs fewer turns a second on the
# heavier scenes; LS = Faithful turns / Ascension turns over the same recording, from the RECORD_END lines).
set -euo pipefail
SC="${SC:?set SC to the folder holding the raw spell_NAME.f.mp4 / .a.mp4 recordings}"
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
E=tools/showcase/enc.py; O="${ENC_OUT:-$SC/enc}"; CLIPS=docs/showcase/clips
mkdir -p "$O" "$CLIPS"
PANEL=900:600:300:0          # drop the 200 px side panel, keep the 3D view
PEOPLE=440:293:540:285       # people spells are cropped tight on the group (level 9990's beach corner, recording.md)
NAMES=("$@")
sp() { # sp NAME SSF SSA T LS [crop]
	local n="$1"
	if [ "${#NAMES[@]}" -gt 0 ]; then case " ${NAMES[*]} " in *" $n "*) ;; *) return 0 ;; esac; fi
	$E sbs "$O/04_spell_$n" "$SC/spell_$n.f.mp4" "$SC/spell_$n.a.mp4" --crop "${6:-$PANEL}" \
		--ss "$2" --ssr "$3" --t "$4" --lscale "$5" --hw 640 --nogif --crf "${7:-28}"
	cp "$O/04_spell_$n.mp4" "$CLIPS/"
}
sp blast        5.0  3.9   9    1.10
sp firestorm    5.45 4.9   35   1.31
sp volcano      11.7 19    33   1.59
sp lightning    3.9  4.6   9    1.17
sp tornado      3.8  3.8   19   1.04
sp swarm        3    3      23   1.0   700:467:350:180
sp earthquake   6.5  8.5   30   1.0
sp erosion      4.5  4.5   9    1.0
sp flatten      4    3.5   7    1.03
sp landbridge   3.5  3.5   17   1.09
sp armageddon   2.5  2.5   62   1.01 900:600:300:0 34
sp angel        3.5  3.5   45   1.0  900:600:300:0 30
sp swamp        3.6  4.0   24   1.23
sp invisibility 3.8 2.0 10 1.0 $PEOPLE
sp shield 4.0 4.0 10 1.0 $PEOPLE
sp bloodlust 4.0 4.0 10 1.0 $PEOPLE
sp hypnotism 4.5 4.5 12 1.0 $PEOPLE
sp convert 4.0 4.0 10 1.0 $PEOPLE
sp teleport 4.8 4.0 10 1.0 $PEOPLE
sp ghost_army 4.8 4.0 11 1.0 $PEOPLE

# Ascension-only spells recorded alone (record_all.sh: spell_meteor, spell_shockwave): one Ascension view.
solo() { # solo NAME SS T CROP
	local n="$1"
	if [ "${#NAMES[@]}" -gt 0 ]; then case " ${NAMES[*]} " in *" $n "*) ;; *) return 0 ;; esac; fi
	$E solo "$O/04_spell_$n" "$SC/spell_$n.a.mp4" --label "Ascension only" --crop "$4" \
		--ss "$2" --t "$3" --nogif --crf 28
	cp "$O/04_spell_$n.mp4" "$CLIPS/"
}
solo meteor    6 22 $PANEL
solo shockwave 3 9  740:493:300:50
