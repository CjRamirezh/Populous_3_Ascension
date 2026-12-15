#!/usr/bin/env bash
# Build the gitignored gallery/ folder: contact sheets, unit GIFs, .glb models,
# terrain/sky/UI/leftover sheets, named audio, and a clickable index.html.
#
#   tools/build_gallery.sh [section ...]     e.g.  tools/build_gallery.sh models audio
#   tools/build_gallery.sh index             only regenerate index/pages/thumbs (no re-conversion)
#
# Reads the extracted original (POP_GAME, ./oldgamefiles/extracted, or the main
# checkout's when run from a git worktree) and the committed gamedata/. The
# output contains ORIGINAL ART, which is why gallery/ is gitignored.
# A partial run rebuilds only the named sections and re-indexes only those.
# See docs/gallery.md.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
exec python3 tools/build_gallery.py "$@"
