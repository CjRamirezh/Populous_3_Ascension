#!/usr/bin/env bash
# tools/showcase/pair.sh NAME RECORD_TICK [game args]
# The same run recorded twice, Faithful then Ascension, into $SC/NAME.f.mp4 and
# $SC/NAME.a.mp4 (SC = scratch folder for raw recordings).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
SC="${SC:?set SC to a scratch folder}"; N="$1"; T="$2"; shift 2
mkdir -p "$SC"
tools/showcase/rec.sh "$SC/$N.f.mp4" faithful "$T" "$@"
tools/showcase/rec.sh "$SC/$N.a.mp4" ascension "$T" "$@"
