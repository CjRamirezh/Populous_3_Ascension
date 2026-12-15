#!/usr/bin/env bash
# Build the README's inline GIFs (docs/readme/*.gif) from the committed
# showcase MP4s (docs/showcase/clips/*.mp4). Run from anywhere:
#
#     tools/showcase/readme_gifs.sh
#
# A side-by-side pair (Faithful left, Ascension right, 1280 px wide) is split
# into two GIFs, <name>_f.gif and <name>_a.gif, so the README can show them as
# a two-column table. Ascension-only clips become one GIF each. GitHub plays a
# GIF inline from a repository path but not an MP4, which is why these exist;
# the README links each one to its MP4 for the full-quality version.
#
# Needs ffmpeg. Settings: 8 fps, 400 px wide (look flip 560), 6 s (look flip 10 s), a palette
# computed per clip (stats_mode=diff favours the moving parts), Bayer dither.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SRC="$ROOT/docs/showcase/clips"
OUT="$ROOT/docs/readme"
mkdir -p "$OUT"

FPS=${FPS:-8}
W=${W:-400}

gif() { # gif <input.mp4> <output.gif> <crop filter or "none"> <width> [trim seconds [fps [start seconds]]]
	local in="$1" out="$2" crop="$3" w="$4" t="${5:-6}" fps="${6:-$FPS}" ss="${7:-0}"
	local pre="fps=$fps"
	[ "$crop" != none ] && pre="$crop,$pre"
	ffmpeg -v error -y -ss "$ss" -t "$t" -i "$in" -filter_complex \
		"[0:v]$pre,scale=$w:-2:flags=lanczos,split[a][b];[a]palettegen=max_colors=96:stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=5:diff_mode=rectangle" \
		"$out"
	printf '%-44s %6d KB\n' "$(basename "$out")" "$(( $(stat -c %s "$out" 2>/dev/null || stat -f %z "$out") / 1024 ))"
}

# Faithful | Ascension pairs: left half and right half of the frame.
for name in 01_bases_a 09_battle_a 07_fires; do
	gif "$SRC/$name.mp4" "$OUT/${name}_f.gif" "crop=iw/2:ih:0:0" $W
	gif "$SRC/$name.mp4" "$OUT/${name}_a.gif" "crop=iw/2:ih:iw/2:0" $W
done

# Ascension-only clips: the whole frame.
# The whole spell (cast, effect, aftermath) at a low frame rate rather than cut short.
gif "$SRC/05_custom_meteor_firestorm.mp4" "$OUT/05_custom_meteor_firestorm.gif" none 380 46 4

# Level 1's launch and opening flyby, Faithful | Ascension (the sbs MP4 is 1600 wide).
gif "$SRC/00_level1_flyby.mp4" "$OUT/00_level1_flyby_f.gif" "crop=iw/2:ih:0:0" 340 34 4
gif "$SRC/00_level1_flyby.mp4" "$OUT/00_level1_flyby_a.gif" "crop=iw/2:ih:iw/2:0" 340 34 4

# A teaser of the whole rolling demo (the full MP4 is linked from the README).
gif "$SRC/00_rolling_demo.mp4" "$OUT/00_rolling_demo_teaser.gif" none 520 12 6 20

# The live look flip, one continuous run, wider so the label reads.
gif "$SRC/10_look_flip.mp4" "$OUT/10_look_flip.gif" none 560 10
