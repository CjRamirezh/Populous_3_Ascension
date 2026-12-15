#!/usr/bin/env bash
# Crop the campaign planet-select clips so the caption ("05 : Death from above")
# and the solar-system strip at the bottom of the 1920x1080 frame do not show.
# Both sit below y=895; the crop keeps the top 880 rows at 16:9 (1564x880,
# centred) and scales back up to 1080p. The pointer arrow is part of the
# screen and stays.   TRAILER_DIR=... tools/trailer/crop_orbit.sh
set -euo pipefail
DIR="${TRAILER_DIR:?set TRAILER_DIR}"
for c in orbit_open orbit_close; do
	[ -s "$DIR/$c.mp4" ] || { echo "missing $DIR/$c.mp4" >&2; exit 1; }
	ffmpeg -nostdin -v error -y -i "$DIR/$c.mp4" -vf "crop=1564:880:178:0,scale=1920:1080:flags=lanczos" \
		-c:v libx264 -preset medium -crf 17 -pix_fmt yuv420p -r 60 -c:a copy "$DIR/${c}_c.mp4"
	echo "CROPPED: $DIR/${c}_c.mp4"
done
