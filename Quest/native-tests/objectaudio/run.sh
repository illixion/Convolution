#!/bin/sh
# The object-audio spike's desktop tests: placement against the Apple app's
# goldens, lock and loop, then (with the dev Jellyfin up, or fixtures already
# fetched) its FLAC and Opus decode against ffmpeg. Needs
# Quest/objectaudio/fetch-deps.sh once. "run.sh bench" also times the mixer.
set -e
here=$(cd "$(dirname "$0")" && pwd)
quest=$(cd "$here/../.." && pwd)
build="$quest/build/objaudio-host"
cmake=$(command -v cmake || echo "${ANDROID_HOME:-$HOME/Library/Android/sdk}/cmake/3.22.1/bin/cmake")
"$quest/objectaudio/fetch-deps.sh" >/dev/null
"$cmake" -S "$quest/app/src/debug/cpp/objectaudio" -B "$build" -DCMAKE_BUILD_TYPE=Release >/dev/null
"$cmake" --build "$build" -j 6 >/dev/null
export DYLD_LIBRARY_PATH="$quest/downloads/steamaudio/lib/osx"
"$build/objaudio_test" "$here/placement.golden"
python3 -B "$here/test_measure.py" -q
fixtures="$quest/build/objaudio-fixtures"
if [ ! -f "$fixtures/scene.json" ] && curl -fsS -m 3 -o /dev/null http://127.0.0.1:8097/health 2>/dev/null; then
    python3 -I "$here/fetch_fixtures.py" "$fixtures" >/dev/null
fi
if [ -f "$fixtures/scene.json" ]; then
    python3 -I "$here/compare_decode.py" "$fixtures" "$build/objaudio_decode"
else
    echo "decode: SKIPPED (no fixtures; start scripts/dev-jellyfin.sh)"
fi
if [ "$1" = bench ]; then "$build/objaudio_test" bench; fi
