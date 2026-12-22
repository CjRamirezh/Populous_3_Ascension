#!/usr/bin/env bash
# Redo the public README's Ascension | Faithful picture,
# media/readme/faithful_vs_ascension.jpg: the first level's starting island,
# rendered once per look at 1920x1080 and joined at the middle of the 3D view.
#
#   tools/release/render_readme_comparison.sh [OUT.jpg]
#
# Runs with default settings, in a user folder of its own. LOOK AT THE RESULT:
# each half has its own moment, picked so no message box or help mark is up.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
OUT="${1:-media/readme/faithful_vs_ascension.jpg}"
NAME="Populous Readme Picture"
[ ! -e override.cfg ] || { echo "FAILED: override.cfg exists; move it away first"; exit 1; }
WORK="$(mktemp -d)"
trap 'rm -rf override.cfg "$WORK" "$HOME/Library/Application Support/$NAME" "$HOME/.local/share/$NAME"' EXIT
printf '[application]\nconfig/use_custom_user_dir=true\nconfig/custom_user_dir_name="%s"\n' "$NAME" > override.cfg
for half in ascension:190 faithful:160; do
	POP_SHOT_RES=1920x1080 tools/screenshot.sh "$WORK/${half%:*}.png" 40 --edition ascension \
		--level 2001 --focus-cell 66,55 --cam-view 1 --ticks "${half#*:}" --msg-auto-ok \
		--no-stats-hud --gfx sky_wind=0 --gfx look="${half%:*}" | grep -E "OK:|ERROR|FAILED"
done
python3 - "$WORK" "$OUT" <<'EOF'
import sys
from PIL import Image, ImageDraw, ImageFont
work, out = sys.argv[1:]
MID, LEFT = 1110, 300                  # the 3D view's centre; the side panel ends before 300
half = MID - LEFT
im = Image.new("RGB", (2 * half, 1080))
for i, look in enumerate(("ascension", "faithful")):
    shot = Image.open("%s/%s.png" % (work, look)).convert("RGB")
    im.paste(shot.crop((LEFT + i * half, 0, MID + i * half, 1080)), (i * half, 0))
im = im.resize((1400, round(1080 * 1400 / (2 * half))), Image.LANCZOS)
d = ImageDraw.Draw(im)
d.line([(700, 0), (700, im.height)], fill="white", width=2)
try:
    font = ImageFont.truetype("Arial Bold.ttf", 28)
except OSError:
    font = ImageFont.load_default(28)
for x, text, anchor in ((682, "Ascension", "rm"), (718, "Faithful", "lm")):
    d.text((x, 38), text, font=font, fill="white", stroke_width=3, stroke_fill="black", anchor=anchor)
im.save(out, quality=88)
print("wrote", out, im.size)
EOF
