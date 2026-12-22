#!/usr/bin/env bash
# The public README's flyby clip: level 1's opening, Ascension left, Faithful
# right, joined from two movie.sh recordings (which stay on the same turn).
#
#   tools/showcase/movie.sh a.avi ascension 900 --level 2001 --flyby
#   tools/showcase/movie.sh f.avi faithful 900 --level 2001 --flyby
#   tools/showcase/flyby_pair.sh a.avi f.avi OUTNAME
#
# Writes OUTNAME.mp4 (1920 wide, 30 fps) and OUTNAME.webp (animated, small
# enough for GitHub to play inside the page). The side panel is cropped off, and
# a short crossfade skips the opening message box, which --msg-auto-ok flashes
# up and shuts while the camera is still. LOOK at the join after a re-record.
set -euo pipefail
A="$1"; F="$2"; OUT="$3"
START=0.8 BOX=5.8 AFTER=7.15 END=33 FADE=0.25      # seconds into the recordings
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
python3 - "$W/label.png" <<'EOF'
import sys
from PIL import Image, ImageDraw, ImageFont
im = Image.new("RGBA", (1920, 640)); d = ImageDraw.Draw(im)
try:
    font = ImageFont.truetype("Arial Bold.ttf", 34)
except OSError:
    font = ImageFont.load_default(34)
for x, text, anchor in ((936, "Ascension", "rm"), (984, "Faithful", "lm")):
    d.text((x, 40), text, font=font, fill="white", stroke_width=3, stroke_fill="black", anchor=anchor)
d.line([(960, 0), (960, 640)], fill="white", width=3)
im.save(sys.argv[1])
EOF
# The recordings are 1920x1080 whatever the window; the panel ends before x 300.
C="fps=30,crop=1620:1080:300:0,scale=960:640:flags=lanczos"
ffmpeg -v error -y -i "$A" -i "$F" -i "$W/label.png" -filter_complex \
	"[0:v]$C[a];[1:v]$C[f];[a][f]hstack,split[p][q];
	 [p]trim=$START:$BOX,setpts=PTS-STARTPTS,settb=1/30[x];[q]trim=$AFTER:$END,setpts=PTS-STARTPTS,settb=1/30[y];
	 [x][y]xfade=duration=$FADE:offset=$(echo "$BOX-$START-$FADE" | bc)[z];[z][2:v]overlay=format=auto,format=yuv420p" \
	-an -c:v libx264 -crf 22 -preset medium -movflags +faststart "$OUT.mp4"
# Pillow writes the WebP, since not every ffmpeg can.
python3 - "$OUT.mp4" "$OUT.webp" "${WEBP_FPS:-12}" "${WEBP_W:-1000}" "${WEBP_Q:-55}" <<'EOF'
import subprocess, sys
from PIL import Image
src, out, fps, w, q = sys.argv[1], sys.argv[2], *map(int, sys.argv[3:])
h = round(w / 3 / 2) * 2
p = subprocess.Popen(["ffmpeg", "-v", "error", "-i", src, "-vf", "fps=%d,scale=%d:%d:flags=lanczos" % (fps, w, h),
                      "-f", "rawvideo", "-pix_fmt", "rgb24", "-"], stdout=subprocess.PIPE)
def frames():
    while len(b := p.stdout.read(w * h * 3)) == w * h * 3:
        yield Image.frombytes("RGB", (w, h), b)
it = frames()
next(it).save(out, save_all=True, append_images=it, duration=round(1000 / fps), loop=0, quality=q, method=4)
EOF
ls -l "$OUT.mp4" "$OUT.webp" | awk '{printf "%s %.1f MB\n", $NF, $5/1e6}'
