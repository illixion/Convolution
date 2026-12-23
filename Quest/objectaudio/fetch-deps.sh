#!/bin/sh
# Downloads the object-audio spike's native libraries into Quest/downloads/
# (ignored by Git), pinned by version and SHA-256. Without them the debug APK
# builds, but leaves out the spike's native library.
#   Steam Audio 4.8.1  Apache-2.0      github.com/ValveSoftware/steam-audio (release asset, 181 MB)
#   libFLAC 1.5.0      BSD-3-Clause    downloads.xiph.org (1.1 MB)
#   libopus 1.5.2      BSD-3-Clause    downloads.xiph.org (7.8 MB)
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
dl="$root/downloads"
mkdir -p "$dl"

fetch() { # file url sha256
    if [ ! -f "$dl/$1" ]; then
        curl -fL --retry 3 -o "$dl/$1.part" "$2"
        mv "$dl/$1.part" "$dl/$1"
    fi
    actual=$(shasum -a 256 "$dl/$1" | awk '{print $1}')
    [ "$actual" = "$3" ] || { echo "$1: SHA-256 $actual, expected $3" >&2; exit 1; }
}

fetch steamaudio_4.8.1.zip https://github.com/ValveSoftware/steam-audio/releases/download/v4.8.1/steamaudio_4.8.1.zip \
    4a0aa5ec1176f38f0b0993a37c2259d9e86f27e22d5e24f83ec4c3cb9a1d5449
fetch flac-1.5.0.tar.xz https://downloads.xiph.org/releases/flac/flac-1.5.0.tar.xz \
    f2c1c76592a82ffff8413ba3c4a1299b6c7ab06c734dee03fd88630485c2b920
fetch opus-1.5.2.tar.gz https://downloads.xiph.org/releases/opus/opus-1.5.2.tar.gz \
    65c1d2f78b9f2fb20082c38cbe47c951ad5839345876e46941612ee87f9a7ce1

[ -f "$dl/flac-1.5.0/CMakeLists.txt" ] || tar -xf "$dl/flac-1.5.0.tar.xz" -C "$dl"
[ -f "$dl/opus-1.5.2/CMakeLists.txt" ] || tar -xf "$dl/opus-1.5.2.tar.gz" -C "$dl"
[ -f "$dl/steamaudio/include/phonon.h" ] || unzip -q -o "$dl/steamaudio_4.8.1.zip" \
    'steamaudio/include/*' 'steamaudio/lib/android-armv8/*' 'steamaudio/lib/osx/libphonon.dylib' \
    'steamaudio/THIRDPARTY.md' -d "$dl"
echo "object-audio dependencies ready in $dl"
