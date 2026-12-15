#!/usr/bin/env bash
# Capture one trailer clip with Godot's Movie Maker (frame-exact, fixed 60 fps,
# game audio included) and encode it to mp4 at once, deleting the huge MJPEG
# avi. Movie Maker is used instead of the F10 recorder (ui/RecordingWriter.gd:
# wall-clock 15 fps, 10 s) because a fixed frame step plus `--deterministic`
# makes two runs that differ only in the look line up frame for frame.
#
#   tools/trailer/capture.sh NAME SECS [-- game args...]
#
#   TRAILER_DIR   output dir (default: $PWD/trailer_clips) - NOT in git
#   TRAILER_SKIP  seconds of game time to cut from the head (default 0). The
#                 movie always starts at the level's first frame, so a clip
#                 from the middle of a demo records the lead-in and trims it.
#   TRAILER_RES   WxH (default 1920x1080)     TRAILER_FPS (default 60)
#   TRAILER_CRF   x264 CRF (default 17; the cut re-encodes, this is the master)
#   TRAILER_VF    extra ffmpeg video filter on the encode, e.g. a crop that drops
#                 the side panel: "crop=1620:911:300:84,scale=1920:1080:flags=lanczos"
#   TRAILER_FRAMES=1  end after (SKIP + SECS) * FPS drawn frames instead of sim
#                 ticks - for screens where the sim clock is paused (the
#                 planet select, a level-end screen).
#
# The clip ends when the sim clock reaches (SKIP + SECS) * 20 ticks (the
# harness's `--sim-ticks`), so SECS is GAME time at the 20 Hz tick clock.
# Refuses to run while another godot is up, or with < TRAILER_MIN_GB (default 3) free.
set -euo pipefail
NAME="$1"; SECS="$2"; shift 2
[ "${1:-}" = "--" ] && shift
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DIR="${TRAILER_DIR:-$PWD/trailer_clips}"; mkdir -p "$DIR"
SKIP="${TRAILER_SKIP:-0}"; RES="${TRAILER_RES:-1920x1080}"; FPS="${TRAILER_FPS:-60}"
CRF="${TRAILER_CRF:-17}"
FREE_KB=$(df -k / | awk 'NR==2{print $4}')
MIN_KB=$(python3 -c "print(int(${TRAILER_MIN_GB:-3} * 1048576))")
[ "$FREE_KB" -gt "$MIN_KB" ] || { echo "under ${TRAILER_MIN_GB:-3} GB free; stopping" >&2; exit 3; }
for _ in $(seq 1 120); do
	[ "$(pgrep -x godot | wc -l | tr -d ' ')" -le 1 ] && break
	sleep 5
done
if [ -n "${TRAILER_FRAMES:-}" ]; then
	STOP=(--frames "$(python3 -c "print(int(($SKIP + $SECS) * $FPS))")")
else
	STOP=(--frames 5 --sim-ticks "$(python3 -c "print(int(($SKIP + $SECS) * 20))")")
fi
AVI="$DIR/$NAME.avi"; LOG="$DIR/$NAME.log"; rm -f "$AVI" "$LOG"
ulimit -f 4194304
perl -e 'alarm shift; exec @ARGV' 1500 "$PROJ/tools/godot_window.sh" "$LOG" \
	--path "$PROJ" --resolution "$RES" --position 0,0 --fixed-fps "$FPS" \
	--write-movie "$AVI" -- --resolution "$RES" --deterministic --no-stats-hud \
	--shot "$DIR/$NAME.png" "${STOP[@]}" "$@" || true
# A run whose sim clock stops early (a rolling demo that has ended) can leave godot
# recording to an unlinked avi for ever, eating the disk: stop this clip's godot.
pkill -f "write-movie $AVI" 2>/dev/null || true
if grep -qE "SCRIPT ERROR|SHADER ERROR|Parse Error" "$LOG"; then
	echo "script/shader errors in $LOG" >&2
	exit 2
fi
[ -s "$AVI" ] || { echo "no movie (see $LOG)" >&2; exit 1; }
ffmpeg -v error -y -ss "$SKIP" -i "$AVI" -vf "${TRAILER_VF:-null}" -c:v libx264 -preset medium -crf "$CRF" \
	-pix_fmt yuv420p -r "$FPS" -c:a aac -b:a 192k "$DIR/$NAME.mp4"
rm -f "$AVI" "$DIR/$NAME.png"
echo "CLIP: $DIR/$NAME.mp4 $(ffprobe -v error -show_entries format=duration,size -of csv=p=0 "$DIR/$NAME.mp4")"
