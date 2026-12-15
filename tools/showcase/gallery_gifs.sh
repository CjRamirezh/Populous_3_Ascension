#!/usr/bin/env bash
# tools/showcase/gallery_gifs.sh [name ...] : the gallery's spell GIFs (docs/showcase/gallery/gifs/<name>.gif),
# cut from the committed MP4s in docs/showcase/clips/. The gallery links each GIF to its MP4.
#
# Needs only ffmpeg. A Faithful | Ascension pair MP4 is 1280 px wide (640 per half): the GIF is 720 px wide
# (360 per half), 8 fps, a palette per clip. LEN is how many seconds of the MP4 to use and SPEED how much to
# time-lapse them (the long spells are sped up so a GIF stays around 2 MB or less); the MP4 has the whole life at
# real speed. Solo (Ascension-only) clips are 1280 wide and become 640 px GIFs.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SRC="$ROOT/docs/showcase/clips"; OUT="$ROOT/docs/showcase/gallery/gifs"
mkdir -p "$OUT"
NAMES=("$@")
FPS=${FPS:-8}

gif() { # gif NAME SOURCE.mp4 WIDTH START LEN SPEED [crop filter]
	local n="$1" in="$SRC/$2" w="$3" ss="$4" t="$5" sp="$6" crop="${7:-}" fps="${8:-$FPS}"
	if [ "${#NAMES[@]}" -gt 0 ]; then case " ${NAMES[*]} " in *" $n "*) ;; *) return 0 ;; esac; fi
	local pre="setpts=PTS/$sp,fps=$fps"
	[ -n "$crop" ] && pre="$crop,$pre"
	ffmpeg -v error -y -ss "$ss" -t "$t" -i "$in" -filter_complex \
		"[0:v]$pre,scale=$w:-2:flags=lanczos,split[a][b];[a]palettegen=max_colors=48:stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=5:diff_mode=rectangle" \
		"$OUT/$n.gif"
	printf '%-14s %6d KB\n' "$n" "$(( $(stat -f %z "$OUT/$n.gif" 2>/dev/null || stat -c %s "$OUT/$n.gif") / 1024 ))"
}

# Faithful | Ascension pairs (04_spell_<name>.mp4).
pair() { gif "$1" "04_spell_$1.mp4" "${5:-720}" "$2" "$3" "$4" "" "${6:-$FPS}"; }
pair blast        0 9    1
pair lightning    0 9    1
pair firestorm    0 35   4
pair volcano      0 33   4
pair tornado      0 19   2
pair swarm        0 23   2.5
pair earthquake   0 30   3.5
pair erosion      0 9    1
pair flatten      0 7    1
pair landbridge   0 17   2
pair swamp        0 24   2.5
pair armageddon   0 62   8 640 6
pair angel        0 45   3
pair invisibility 0 9 1
pair shield 0 8 1
pair bloodlust 0 8 1
pair hypnotism 0 9 1
pair convert 0 8 1
pair teleport 0 8 1
pair ghost_army 0 9 1

# Ascension-only spells: the solo clips (1280 px wide, one Ascension view).
solo() { gif "$1" "$2" "${6:-520}" "$3" "$4" "$5" "" "${7:-6}"; }
solo meteor       04_spell_meteor.mp4          0   22 2.5 480 6
solo shockwave    04_spell_shockwave.mp4       0   9  1
solo hurricane    05_custom_hurricane.mp4      0   46 5 448 5
solo thunderstorm 05_custom_thunderstorm.mp4   0   72 8 448 5
solo blizzard     05_custom_blizzard.mp4       0   50 5 448 5
# Sacrifice: the player's shaman stands in the open on level 2021 with her followers; the streams draw them in (about 1.5 s),
# she rises in a column of light, the blue blast lands at about 6 s and the aftermath follows.
solo sacrifice    05_custom_sacrifice.mp4      0   12 1
