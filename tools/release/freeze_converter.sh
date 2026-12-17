#!/usr/bin/env bash
# Freeze tools/convert_all.py into a PyInstaller one-folder bundle named
# `convert_all` (the tester build's player-side converter; see
# docs/release/README.md section 3.3).
#
#   tools/release/freeze_converter.sh [dist-dir]     (default: a temp dir)
#
# Builds <dist-dir>/convert_all/convert_all (+ _internal/). Bundles pefile,
# capstone and Pillow. EXCLUDES unicorn (GPL-2.0, ~40 MB): only the steps
# --player skips use it (the x86 oracle, the level variants); the audio step's
# low-quality codec is the plain-Python port sdt_lowcodec.py. Not torch either
# (the HD-cursor step is skipped by --player).
#
# Build outputs are never committed: pass a scratch directory. macOS arm64 only so far; for Windows x64 run the same command on a
# Windows machine (TODO: not possible from this Mac, so untested; the spec has
# no platform-specific parts, and ffmpeg.exe/ffprobe.exe/innoextract.exe go
# beside convert_all.exe, where convert_all.py looks for ffmpeg first).
#
# Needs: python3 with pyinstaller, pefile, capstone, Pillow
#   pip install --break-system-packages pyinstaller pefile capstone pillow
set -euo pipefail
PY="${PYTHON:-python3}"   # Windows runners have no python3: PYTHON=python

PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DIST="${1:-$(mktemp -d)/dist}"
WORK="$(dirname "$DIST")/build"
mkdir -p "$DIST" "$WORK"

cd "$PROJ/tools"
# The step modules are run in-process via runpy, so PyInstaller cannot see
# them as imports: list them (the oracle/verify/HD-cursor/model-dump steps are
# --player-skipped, so they, torch and Unicorn stay out).
HIDDEN=$("$PY" - <<'EOF'
import convert_all
dev = {s[2][0] for s in convert_all.STEPS if s[1] == "py" and "dev" in s[3]}
mods = [m for m in convert_all.step_modules() if m not in dev]
mods += ["sdt_lowcodec", "popdata", "convert_constants",
         "convert_building_types", "convert_messages", "convert_backgrounds", "dump_ai_scripts", "convert_menus",
         "make_v102_files"]
print(" ".join("--hidden-import " + m for m in sorted(set(mods))))
EOF
)

# Runtime data files the converters read from beside themselves.
DATA=""
for f in symbols.json ai_opcodes.json hfx_sprite_names.json s_anim_names.json snd_events.json v102_files.json; do
	DATA="$DATA --add-data $PROJ/tools/$f:."
done

# shellcheck disable=SC2086
"$PY" -m PyInstaller --noconfirm --clean --onedir --name convert_all \
	--distpath "$DIST" --workpath "$WORK" --specpath "$WORK" \
	--paths "$PROJ/tools" $HIDDEN $DATA \
	--hidden-import pefile --hidden-import capstone --hidden-import PIL \
	--exclude-module unicorn --exclude-module x86_oracle \
	--exclude-module sdt_lowcodec_oracle --exclude-module torch --exclude-module numpy \
	--exclude-module tkinter --exclude-module matplotlib \
	"$PROJ/tools/convert_all.py"

# Linux: PyInstaller copies the BUILD machine's C++ runtime in, which needs that
# machine's (newer) glibc. Every desktop has its own copy: use that one.
if [ "$(uname -s)" = Linux ]; then
	rm -f "$DIST"/convert_all/_internal/libstdc++.so.6 "$DIST"/convert_all/_internal/libgcc_s.so.1
fi

echo "built $DIST/convert_all ($(du -sh "$DIST/convert_all" | cut -f1))"
