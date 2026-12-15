#!/usr/bin/env bash
# Cut the teaser from captured clips, per a shot list.
#
#   tools/trailer/build_trailer.sh [SHOTS_FILE] [OUT_MP4]
#
#   TRAILER_DIR   where the captured clips live (tools/trailer/capture.sh's
#                 output; default $PWD/trailer_clips). Not in git.
#   TRAILER_WORK  scratch dir for segments and card PNGs (default $TRAILER_DIR/work)
#   TRAILER_CRF   x264 CRF of the final encode (default 20)
#
# The shot list (default tools/trailer/shots.txt) is one segment per line,
# fields separated by `|`, `#` starts a comment:
#
#   kind | clip | start | dur | card | label | speed
#
#   kind   clip   one clip, `dur` seconds from `start` (source time)
#          wipe   `F.mp4+A.mp4`: Faithful -> Ascension wipe, left to right,
#                 across the middle 40% of the segment (the two clips are the
#                 same --deterministic run in two looks, so they line up)
#          split  `F.mp4+A.mp4`: Faithful left, Ascension right, a divider
#          black  no clip: `dur` seconds of black, silent
#   card   `style:text` (make_cards.py: title, cap, stat `big|small`, big), or empty
#   label  F | A | none (corner edition tag; wipe and split place their own)
#   speed  playback factor, e.g. 0.5 for half-speed (default 1; `dur` stays
#          SOURCE seconds, the segment runs dur/speed)
#
# Needs ffmpeg and Pillow (python3 -c "import PIL"). This ffmpeg has no
# drawtext, so cards and labels are PNGs from make_cards.py, overlaid.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SHOTS="${1:-$HERE/shots.txt}"
OUT="${2:-$HERE/../../docs/ascension/trailer/teaser_v1.mp4}"
case "$OUT" in /*) ;; *) OUT="$PWD/$OUT" ;; esac
DIR="${TRAILER_DIR:-$PWD/trailer_clips}"
WORK="${TRAILER_WORK:-$DIR/work}"
CRF="${TRAILER_CRF:-20}"
FPS=60
mkdir -p "$WORK" "$(dirname "$OUT")"
REUSE="${TRAILER_REUSE:-}"      # 1: keep the segments from the last run, redo only the join
MAX_MB="${TRAILER_MAX_MB:-150}"
[ -n "$REUSE" ] || rm -f "$WORK"/seg_*.mp4 "$WORK/list.txt"
python3 "$HERE/make_cards.py" "$WORK" --labels
FADE=0.2

n=0
[ -n "$REUSE" ] || while IFS= read -r line; do
	line="${line%%#*}"
	[ -z "${line//[[:space:]]/}" ] && continue
	IFS='|' read -r kind clip ss dur card label speed <<<"$line"
	kind="${kind//[[:space:]]/}"; clip="${clip//[[:space:]]/}"
	ss="${ss//[[:space:]]/}"; dur="${dur//[[:space:]]/}"
	label="${label//[[:space:]]/}"; speed="${speed//[[:space:]]/}"
	card="${card#"${card%%[![:space:]]*}"}"; card="${card%"${card##*[![:space:]]}"}"
	[ -z "$speed" ] && speed=1
	n=$((n + 1))
	seg="$WORK/seg_$(printf %03d $n).mp4"
	# output length of the segment, and when the card/label live
	odur=$(python3 -c "print(round($dur/$speed, 3))")
	cin=""; chain=""; idx=1
	INS=()
	case "$kind" in
	black)
		INS+=(-f lavfi -i "color=c=black:s=1920x1080:r=$FPS" -f lavfi -i "anullsrc=r=48000:cl=stereo")
		idx=2
		base="[0:v]format=yuv420p[b0]"; aud="[1:a]anull[a0]"
		;;
	clip)
		INS+=(-ss "$ss" -t "$dur" -i "$DIR/$clip"); idx=1
		# A slowed clip would repeat frames at -r 60 (a visible hitch); `framerate`
		# blends neighbours back up to a true 60 fps instead.
		SLOW=""; [ "$speed" != 1 ] && SLOW=",framerate=fps=$FPS:interp_start=0:interp_end=255:scene=100"
		base="[0:v]scale=1920:1080:flags=lanczos,setsar=1,fps=$FPS,setpts=PTS/$speed${SLOW},format=yuv420p[b0]"
		aud="[0:a]aresample=48000,atempo=$speed[a0]"
		;;
	wipe|split)
		F="${clip%%+*}"; A="${clip##*+}"
		INS+=(-ss "$ss" -t "$dur" -i "$DIR/$F" -ss "$ss" -t "$dur" -i "$DIR/$A")
		idx=2
		sc="scale=1920:1080:flags=lanczos,setsar=1,fps=$FPS,format=yuv420p"
		if [ "$kind" = wipe ]; then
			t0=$(python3 -c "print(round($odur*0.3,3))"); t1=$(python3 -c "print(round($odur*0.7,3))")
			tm=$(python3 -c "print(round($odur*0.5,3))")
			P="clip((T-$t0)/($t1-$t0),0,1)"
			INS+=(-f lavfi -i "color=c=white@0.9:s=6x1080:r=$FPS" -loop 1 -i "$WORK/label_F.png" -loop 1 -i "$WORK/label_A.png")
			base="[0:v]${sc},setpts=PTS/$speed[f];[1:v]${sc},setpts=PTS/$speed[a];"
			base+="[a][f]blend=all_expr='if(lt(X,W*${P}),A,B)'[bw];"
			base+="[2:v]format=rgba[ln];[bw][ln]overlay=x='main_w*clip((t-$t0)/($t1-$t0),0,1)-3':y=0:eval=frame:enable='between(t,$t0,$t1)'[bl];"
			base+="[bl][3:v]overlay=format=auto:enable='lt(t,$tm)'[bl2];[bl2][4:v]overlay=format=auto:enable='gte(t,$tm)'[b0]"
			idx=5
		else
			INS+=(-f lavfi -i "color=c=white@0.9:s=6x1080:r=$FPS" -loop 1 -i "$WORK/label_FA.png")
			base="[0:v]${sc},setpts=PTS/$speed,crop=960:1080:0:0[l];[1:v]${sc},setpts=PTS/$speed,crop=960:1080:960:0[r];"
			base+="[l][r]hstack[sp];[2:v]format=rgba[ln];[sp][ln]overlay=x=957:y=0[sl];[sl][3:v]overlay=format=auto[b0]"
			idx=4
		fi
		aud="[1:a]aresample=48000,atempo=$speed[a0]"   # the Ascension pass's audio
		;;
	*) echo "bad kind '$kind'" >&2; exit 1 ;;
	esac
	cur="b0"; fl="$base;"
	if [ "$kind" = clip ] && { [ "$label" = F ] || [ "$label" = A ]; }; then
		INS+=(-loop 1 -i "$WORK/label_$label.png")
		fl+="[$cur][$idx:v]overlay=format=auto[bl];"; cur="bl"; idx=$((idx + 1))
	fi
	if [ -n "$card" ]; then
		cardpng="$WORK/$(python3 "$HERE/make_cards.py" "$WORK" "$card")"
		INS+=(-loop 1 -i "$cardpng")
		co=$(python3 -c "print(max(0,round($odur-0.9,3)))")
		fl+="[$idx:v]format=rgba,fade=t=in:st=0.3:d=0.6:alpha=1,fade=t=out:st=$co:d=0.6:alpha=1[cd];"
		fl+="[$cur][cd]overlay=format=auto[cv];"; cur="cv"
	fi
	fo=$(python3 -c "print(max(0,round($odur-$FADE,3)))")
	fl+="[$cur]fade=t=in:d=$FADE,fade=t=out:st=$fo:d=$FADE[vout];"
	fl+="$aud;[a0]afade=t=in:d=$FADE,afade=t=out:st=$fo:d=$FADE[aout]"
	ffmpeg -nostdin -v error -y "${INS[@]}" -filter_complex "$fl" -map "[vout]" -map "[aout]" -t "$odur" \
		-c:v libx264 -preset medium -crf "$CRF" -pix_fmt yuv420p -r $FPS \
		-c:a aac -b:a 192k -ar 48000 -ac 2 "$seg"
	echo "file '$seg'" >>"$WORK/list.txt"
	echo "seg $n $kind $clip ${odur}s"
done <"$SHOTS"

ffmpeg -nostdin -v error -y -f concat -safe 0 -i "$WORK/list.txt" -c copy -movflags +faststart "$OUT"
# Over the size budget: re-encode the join at a higher CRF until it fits.
c=$CRF
while [ "$(( $(stat -f%z "$OUT" 2>/dev/null || stat -c%s "$OUT") / 1048576 ))" -gt "$MAX_MB" ] && [ "$c" -lt 32 ]; do
	c=$((c + 2))
	ffmpeg -nostdin -v error -y -i "$OUT" -c:v libx264 -preset medium -crf "$c" -pix_fmt yuv420p -c:a copy \
		-movflags +faststart "$WORK/recode.mp4"
	mv "$WORK/recode.mp4" "$OUT"
	echo "over ${MAX_MB} MB: re-encoded at CRF $c"
done
# 3x4 contact sheet next to the mp4.
D=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$OUT")
ffmpeg -nostdin -v error -y -i "$OUT" -vf "fps=12/$D,scale=480:-1,tile=3x4" -frames:v 1 -update 1 "${OUT%.mp4}_sheet.jpg"
echo "TEASER: $OUT $(ffprobe -v error -show_entries format=duration,size -of csv=p=0 "$OUT")"
