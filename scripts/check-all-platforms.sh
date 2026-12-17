#!/bin/bash
# Builds and signs Hypnos for every platform through Apparition (build-and-sign --no-deploy), so each
# check leaves a real, signed IPA (macOS: a .app) in the kept-build store. A later install of the
# same sources reuses it instead of compiling again; a changed source or local package (RAVESDK's
# HEAD included) rebuilds. Usage: scripts/check-all-platforms.sh [platform...]  (default: all four)
set -u
cd "$(dirname "$0")/.."
platforms=("$@")
[ ${#platforms[@]} -gt 0 ] || platforms=(visionOS iOS tvOS macOS)
failed=()
for p in "${platforms[@]}"; do
  echo "=== $p"
  build-and-sign --no-deploy --platform "$p" 2>&1 | grep -E "^==> (Building|Build .* already kept)|Build ID|error:|Status:|FAILED|rror" || true
  [ "${PIPESTATUS[0]}" -eq 0 ] || failed+=("$p")
done
if [ ${#failed[@]} -gt 0 ]; then echo "FAILED: ${failed[*]}"; exit 1; fi
echo "all platforms built and kept"
