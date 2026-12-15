#!/usr/bin/env bash
# Sourced by tools/run_tests.sh and tools/screenshot.sh.
#
#   engine_errors LOGFILE [EXTRA_ALLOWLIST]
#                           prints every engine "ERROR:" line in the log that is
#                           NOT covered by tools/engine_error_allowlist.txt
#                           (or the optional extra allowlist file)
#
# Godot prints a failed engine call (draw_colored_polygon on a degenerate quad,
# a bad node access, ...) as a bare "ERROR: ..." line. That is NOT a script
# error, so the SCRIPT ERROR grep never saw it and a run that logged one still
# looked clean (the planet overview logged "Invalid polygon data" on every
# level for weeks). Anything not on the allowlist now fails the run.
ENGINE_ERROR_ALLOWLIST="${ENGINE_ERROR_ALLOWLIST:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/engine_error_allowlist.txt}"

engine_errors() {
	local pats
	pats="$(grep -vhE '^[[:space:]]*(#|$)' "$ENGINE_ERROR_ALLOWLIST" ${2:+"$2"})"
	if [ -z "$pats" ]; then
		grep -E '^ERROR:' "$1" || true
	else
		grep -E '^ERROR:' "$1" | grep -vE -f <(printf '%s\n' "$pats") || true
	fi
}
