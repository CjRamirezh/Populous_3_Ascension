#!/usr/bin/env bash
# Regenerate ascension_data/shader_manifest.json (ui/GraphicsPrep.gd): run a
# level in the Ascension look with the first-launch screen forced, so every
# spell look warms, and list each shader that was drawn. Rerun after a look
# gains a new shader or a new set of defines. Ours, not converted data.
#
# It runs in a user folder of its own (an override.cfg for the length of the
# run), because the list has to be a NEW player's: with this machine's saved
# graphics settings the land compiles to a different shader.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
OUT="$PWD/ascension_data/shader_manifest.json"
SHOT="$(mktemp -d)/m.png"
NAME="Populous Shader List"
[ ! -e override.cfg ] || { echo "FAILED: override.cfg exists; move it away first"; exit 1; }
trap 'rm -f override.cfg; rm -rf "$HOME/Library/Application Support/$NAME" "$HOME/.local/share/$NAME"' EXIT
printf '[application]\nconfig/use_custom_user_dir=true\nconfig/custom_user_dir_name="%s"\n' "$NAME" > override.cfg
POP_SHOT_RES=1280x720 tools/screenshot.sh "$SHOT" 40 --edition ascension --level "${1:-2006}" \
	--start-cam --msg-auto-ok --prep-graphics --shader-manifest "$OUT" --sim-ticks 160 \
	| grep -E "SHADER_MANIFEST|GRAPHICS_PREP|ERROR|OK:|FAILED"
