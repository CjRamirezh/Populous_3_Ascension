#!/usr/bin/env bash
# How far does our game-RNG stream stay in step with the original's?
#
#   tools/verify_rng_parity.sh [level] [turns]     # default level 1, 200 turns
#
# Runs the original game in Unicorn (tools/exe_game.py) and ours headless with
# --rng-trace, diffs the two draw streams (tools/rng_parity.py) and prints the
# first divergent draw with context on both sides, then PARITY_TURN N.
# Fails (exit 1) if N falls below the floor recorded in
# tools/rng_parity_floor.txt for that level — so a change that moves the first
# divergence EARLIER cannot land silently. Raise the floor when a fix moves it
# later. docs/engine/decodes/rng_parity.md.
#
# The diff compares the DRAWER as well as the turn (rng_parity.py `diff`): the
# value of the i-th draw is the same in both streams by construction, so turn
# and value alone only test how many draws each turn holds.
#
# (bash, not zsh: the first cloud session, 2026-11-14, had no zsh.)
set -e
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LEVEL=${1:-1}
TURNS=${2:-200}
OUT=$(python3 "$HERE/rng_parity.py" check "$LEVEL" "$TURNS" || true)
printf '%s\n' "$OUT"
HELD=$(printf '%s\n' "$OUT" | sed -n 's/^PARITY_TURN //p')
FLOOR=$(awk -v l="$LEVEL" '$1 == l { print $2 }' "$HERE/rng_parity_floor.txt")
FLOOR=${FLOOR:-0}
if [[ -z "$HELD" ]]; then
	echo "RNG PARITY: FAILED — no PARITY_TURN line (did a run crash?)"
	exit 1
fi
if (( HELD < FLOOR )); then
	echo "RNG PARITY: FAILED — level $LEVEL holds through turn $HELD, below the floor $FLOOR"
	exit 1
fi
echo "RNG PARITY: level $LEVEL holds through turn $HELD (floor $FLOOR) — passed"
