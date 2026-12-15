#!/bin/bash
# tools/showcase/encode_all.sh : encode every showcase clip from the raw recordings in $SC
# (written by record_all.sh / pair.sh / solo.sh) into docs/showcase/clips/.
# Needs ffmpeg and Pillow. enc.py also writes a large GIF beside each MP4; those go to a
# scratch folder (ENC_OUT, default $SC/enc) and only the MP4s are copied into clips/.
SC="${SC:?set SC to the folder holding the raw NAME.f.mp4 / NAME.a.mp4 recordings}"
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
E=tools/showcase/enc.py; ENC_OUT="${ENC_OUT:-$SC/enc}"; O="$ENC_OUT"; CLIPS=docs/showcase/clips
mkdir -p "$O" "$CLIPS"
PANEL=900:600:300:0          # base clips: drop the 200 px side panel, keep the 3D view
sbs() { $E sbs "$O/$1" "$SC/$2.f.mp4" "$SC/$2.a.mp4" "${@:3}"; }
solo() { $E solo "$O/$1" "$SC/$2.a.mp4" --label "Ascension only" "${@:3}"; }
sbs 01_bases_a            bases_a    --crop 1280:692:0:0 --ss 1.2 --t 8.5
sbs 07_fires              fires25    --crop $PANEL --ss 1.2 --t 8.5
sbs 09_battle_a           battle_r6  --crop 1280:692:0:0 --ss 1.2 --t 8.5
solo 05_custom_meteor_firestorm custom_mf --crop $PANEL --ss 1.2 --t 44 --nogif --crf 28
solo 05_custom_hurricane        custom_h  --crop $PANEL --ss 1.2 --t 46 --nogif --crf 28
solo 05_custom_thunderstorm     custom_t  --crop 1080:720:200:0 --ss 1.2 --t 72 --nogif --crf 28
solo 05_custom_blizzard         custom_b  --crop $PANEL --ss 1.2 --t 50 --nogif --crf 28
solo 05_custom_sacrifice        custom_c  --crop $PANEL --ss 3.0 --t 12 --nogif --crf 28
# One continuous Ascension run of replay 5; the look flips live. Re-measure the label times
# after re-recording (see recording.md, "Look flip").
$E flip "$O/10_look_flip" "$SC/flip.a.mp4" --crop 1280:692:0:0 --ss 1.2 --t 8.6 \
  --labels "${FLIP_LABELS:-Faithful:0,Ascension:1.6,Faithful:3.6,Ascension:5.6}"
# Level 1's launch and opening flyby, side by side (800 px per half).
sbs 00_level1_flyby flyby --crop 1280:720:0:0 --ss 1.2 --t 34 --hw 800 --nogif --crf 26
# The whole rolling demo (replay 5). The Ascension look runs fewer turns a second than Faithful, so the
# halves are lined up by game progress: both are cut where the demo ends (turn 776, read off the
# RECORD_END turns: Faithful reached 1105, Ascension 925 in the same 95 s) and the Ascension half is
# stretched to the Faithful length before the side-by-side.
da=$(ffprobe -v error -select_streams v -show_entries stream=duration -of csv=p=0 "$SC/demo5.a.mp4" | head -1)
ffmpeg -v error -y -i "$SC/demo5.f.mp4" -an -t 66.5 -vf fps=15 -c:v libx264 -crf 14 -preset veryfast -pix_fmt yuv420p "$SC/demo_n.f.mp4"
ffmpeg -v error -y -i "$SC/demo5.a.mp4" -an -t 79.5 -vf "setpts=PTS*66.5/79.5,fps=15" -c:v libx264 -crf 14 -preset veryfast -pix_fmt yuv420p "$SC/demo_n.a.mp4"
$E sbs "$O/00_rolling_demo" "$SC/demo_n.f.mp4" "$SC/demo_n.a.mp4" --crop 1280:692:0:0 --ss 1.2 --t 65 --hw 960 --nogif --crf 28
cp "$O"/*.mp4 "$CLIPS/"
