#!/usr/bin/env bash
# The macOS tester build: tools/release/build.sh mac (see its header).
#   tools/release/build_mac.sh --ffmpeg DIR [--out DIR]
exec "$(dirname "${BASH_SOURCE[0]}")/build.sh" mac "$@"
