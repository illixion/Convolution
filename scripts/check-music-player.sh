#!/usr/bin/env bash
# Exercise the real AVPlayer session on macOS without app credentials or a server.
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
checks_dir="$(mktemp -d "${TMPDIR:-/tmp}/hypnos-music-checks.XXXXXX")"
# The session imports RAVEMedia for the equalizer; the checks stub what it uses (see MusicPlayerChecks.swift).
grep -v -E '^import (RAVEMedia|RAVEWatch)$' "$repo_root/Hypnos/Hypnos/Services/Library/JellyfinMusic.swift" > "$checks_dir/JellyfinMusic.swift"
swiftc -swift-version 6 -parse-as-library \
    "$repo_root/Hypnos/Hypnos/Support/HypnosDefaults.swift" \
    "$repo_root/Hypnos/Hypnos/Support/MutationPolicy.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/MusicBackend.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/LocalMusic/MusicSmartPlaylist.swift" \
    "$checks_dir/JellyfinMusic.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/MusicFlick.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/MusicArtworkStore.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/MusicCrossfade.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/MusicEngine/MusicSongFile.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/MusicEngine/MusicDecoders.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/MusicEngine/MusicTimeline.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/MusicEngine/MusicPlaybackEngine.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/MusicCatalog.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/MusicSearchIndex.swift" \
    "$repo_root"/../RAVESDK/Sources/RAVESearch/*.swift \
    "$repo_root/Hypnos/Hypnos/Services/Library/MusicSearchStore.swift" \
    "$repo_root/scripts/checks/MusicPlayerChecks.swift" \
    -o "$checks_dir/music-player-checks"
"$checks_dir/music-player-checks"
