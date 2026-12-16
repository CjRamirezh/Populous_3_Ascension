#!/usr/bin/env bash
# Regenerate every converted asset in gamedata/ from an extracted game directory.
#
#   tools/convert_assets.sh <path-to-extracted-game> [convert_all.py options]
#
# Options after the folder go to tools/convert_all.py; --skip oracle leaves out
# the engine-comparison test fixtures, the slow step (about an hour).
#
# The argument is the directory containing data/, levels/, objects/ — i.e. the
# output of running innoextract on a GOG installer:
#
#   innoextract --gog -d extracted setup_populous_the_beginning_*.exe
#
# gamedata/ is committed, but every file in it must come out of this script
# (CLAUDE.md rule 3): it is the reproducible bridge from your own copy.
set -euo pipefail

if [ $# -lt 1 ]; then
	sed -n '2,15p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
	exit 2
fi

# The step list lives in tools/convert_all.py (one list for this script and for
# the tester build's frozen converter). This wrapper keeps the old CLI:
#   tools/convert_assets.sh <extracted game dir>   ->   gamedata/
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Protocol lines (PROGRESS/DONE) go to stdout, step output to stderr.
python3 "$PROJ/tools/convert_all.py" --src "$1" --out "$PROJ/gamedata" "${@:2}" >&2

OUT="$PROJ/gamedata"
echo
echo "Done. gamedata/ regenerated from $1"
echo "Now LOOK at these before trusting the conversion — a wrong palette or a"
echo "wrong raster width produces plausible-looking garbage that no statistic"
echo "will catch for you:"
echo "  $OUT/preview_sprites.png"
echo "  $OUT/landscape/preview_landscape.png"
echo "  $OUT/landscape/preview_bigfade.png"
echo "  $OUT/landscape/preview_cliff.png"
echo "  $OUT/backgrounds/menu_main.png"
echo "  $OUT/panel/sheet_panel.png"
echo "  $OUT/effects/sheet_glyphs.png"
