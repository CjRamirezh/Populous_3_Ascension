#!/usr/bin/env bash
# One A/B point: render our ring at a fixed sim tick, put it through the SAME
# pipeline the reference capture went through (upscale to 1080p + lossy
# compression), and measure it with ringstats.py.
#
# The control step is not optional. Measured on a clean 720p render our
# sparkles come out 2.3x "too big" against the video; the same frame upscaled
# and compressed measures within 11% of it. Comparing a clean render against a
# compressed capture manufactures a difference that is not there.
#
#   ab.sh <tag> [tick]
set -euo pipefail
SC="${POP_AB_OUT:-/tmp}"
PROJ="$(cd "$(dirname "$0")/.." && pwd)"
TAG="$1"
TICK="${2:-44}"

"$PROJ/tools/screenshot.sh" "$SC/ab_$TAG.png" 30 -- --ticks "$TICK" \
	--focus-cell 69,52 >/dev/null 2>&1

python3 - "$SC/ab_$TAG.png" "$SC/ab_${TAG}_ctrl.png" <<'EOF'
import sys
from PIL import Image
src, dst = sys.argv[1], sys.argv[2]
im = Image.open(src).convert("RGB").resize((1920, 1080), Image.BICUBIC)
im.save(dst + ".jpg", quality=60)
Image.open(dst + ".jpg").save(dst)
EOF

python3 "$PROJ/tools/ring_stats.py" "$SC/ab_${TAG}_ctrl.png" 750 345 1500 660
