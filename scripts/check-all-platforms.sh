#!/bin/bash
# Builds and signs Hypnos for every platform through Apparition (build-and-sign --no-deploy --platforms),
# so each check leaves a real, signed IPA (macOS: a .app) in the kept-build store. A later install of the
# same sources reuses it instead of compiling again; a changed source or local package (RAVESDK's
# HEAD included) rebuilds. Apparition builds the platforms at the same time, each with its own
# DerivedData, so do not loop over --platform here.
# Usage: scripts/check-all-platforms.sh [platform...] [-- build-and-sign flags]   (default: all four)
#   scripts/check-all-platforms.sh                                   all four platforms
#   scripts/check-all-platforms.sh iOS tvOS                          just those
#   scripts/check-all-platforms.sh -- --set YOUTUBE_CONDITION=HYPNOS_YOUTUBE --rebuild
set -u
cd "$(dirname "$0")/.."
platforms=()
while [ $# -gt 0 ] && [ "$1" != "--" ]; do platforms+=("$1"); shift; done
[ "${1:-}" = "--" ] && shift
[ ${#platforms[@]} -gt 0 ] || platforms=(visionOS iOS tvOS macOS)
list=$(IFS=,; echo "${platforms[*]}")
build-and-sign --no-deploy --platforms "$list" "$@" 2>&1 | grep -E "Build ID|already kept|error:|Status:|FAILED|rror|Building"
status=${PIPESTATUS[0]}
if [ "$status" -ne 0 ]; then echo "FAILED (exit $status): $list"; exit 1; fi
echo "built and kept: $list"
