#!/usr/bin/env bash
# Write res://build_info.json (git short hash + date) for an export. Run it
# right before exporting; the file is git-ignored. See BuildInfo.gd.
set -euo pipefail
cd "$(dirname "$0")/../.."
id=$(git rev-parse --short=8 HEAD)
dirty=""
git diff --quiet HEAD -- . ':!build_info.json' 2>/dev/null || dirty="+dirty"
printf '{"id": "%s%s", "date": "%s"}\n' "$id" "$dirty" "$(date +%Y-%m-%d)" > build_info.json
cat build_info.json
