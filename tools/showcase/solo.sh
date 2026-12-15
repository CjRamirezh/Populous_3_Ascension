#!/usr/bin/env bash
# tools/showcase/solo.sh NAME RECORD_TICK [game args]
# Ascension only (use with --rules ascension for the custom spells): $SC/NAME.a.mp4
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
SC="${SC:?set SC to a scratch folder}"; N="$1"; T="$2"; shift 2
mkdir -p "$SC"
tools/showcase/rec.sh "$SC/$N.a.mp4" ascension "$T" "$@"
