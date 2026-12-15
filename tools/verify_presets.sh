#!/usr/bin/env bash
# Render the game under each graphics preset and check each one produces a real
# frame. Run this after changing anything in the render path or in Settings.
#
#   tools/verify_presets.sh
#
# WHY THIS EXISTS SEPARATELY FROM run_tests.sh: the test suite is headless and
# fast, and headless Godot renders nothing (dummy driver — see CLAUDE.md), so
# nothing in it can catch "faithful mode boots but draws a black screen".
# CLAUDE.md rule 5 makes preset=faithful our verification path — the thing we
# compare against to know a decode is right — so it needs a check with pixels
# in it. tests/run_tests.gd:test_faithful_preset guards the preset's CONTENTS;
# this guards that it actually draws.
set -euo pipefail

PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$(mktemp -d "${TMPDIR:-/tmp}/popresets.XXXXXX")"
FRAMES="${FRAMES:-45}"

# An error screen is a ~4KB PNG and a real render is >100KB (CLAUDE.md). The
# harness already exits non-zero on script errors; this is the second net.
MIN_BYTES=100000

fail=0
for preset in default faithful; do
	shot="$OUT/$preset.png"
	if [ "$preset" = "default" ]; then
		# A plain harness run is Faithful (Settings.load_or_default); the
		# default (Ascension) look has to be asked for.
		"$PROJ/tools/screenshot.sh" "$shot" "$FRAMES" -- --gfx look=ascension >/dev/null 2>&1 || {
			echo "FAIL $preset: screenshot harness exited non-zero" >&2; fail=1; continue; }
	else
		"$PROJ/tools/screenshot.sh" "$shot" "$FRAMES" -- --gfx preset="$preset" >/dev/null 2>&1 || {
			echo "FAIL $preset: screenshot harness exited non-zero" >&2; fail=1; continue; }
	fi

	if [ ! -f "$shot" ]; then
		echo "FAIL $preset: no PNG written" >&2; fail=1; continue
	fi
	bytes=$(wc -c <"$shot" | tr -d ' ')
	if [ "$bytes" -lt "$MIN_BYTES" ]; then
		echo "FAIL $preset: ${bytes}B render — too small to be a real frame" >&2
		fail=1; continue
	fi
	printf 'ok   %-9s %8sB\n' "$preset" "$bytes"
done

rm -rf "$OUT"
if [ "$fail" -ne 0 ]; then
	echo "--- a preset failed to render ---" >&2
	exit 1
fi
echo "all presets render"
