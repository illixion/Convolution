#!/usr/bin/env bash
# Exercise the first-party local music backend (SQLite store, metadata reader,
# organization templates, importer, cover.jpg export, smart playlists, autoplay,
# and move reconciliation) using generated audio fixtures.
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
checks_dir="$(mktemp -d "${TMPDIR:-/tmp}/hypnos-local-music-checks.XXXXXX")"
trap 'rm -rf "$checks_dir"' EXIT

grep -v -E '^import (RAVEMedia|RAVEWatch)$' "$repo_root/Hypnos/Hypnos/Services/Library/JellyfinMusic.swift" > "$checks_dir/JellyfinMusic.swift"
swiftc -swift-version 6 -parse-as-library \
    -lsqlite3 \
    "$repo_root/Hypnos/Hypnos/Support/HypnosDefaults.swift" \
    "$repo_root/Hypnos/Hypnos/Support/MutationPolicy.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/MusicBackend.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/LocalMusic/MusicOrganizationTemplate.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/LocalMusic/MusicSmartPlaylist.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/LocalMusic/LocalMusicMetadata.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/LocalMusic/LocalMusicStore.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/LocalMusic/LocalMusicImporter.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/LocalMusic/LocalMusicBackend.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/MusicArtworkStore.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/MusicCatalog.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/MusicSearchIndex.swift" \
    "$repo_root"/../RAVESDK/Sources/RAVESearch/*.swift \
    "$repo_root/Hypnos/Hypnos/Services/Library/MusicSearchStore.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/MusicFlick.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/MusicCrossfade.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/MusicEngine/MusicSongFile.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/MusicEngine/MusicDecoders.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/MusicEngine/MusicTimeline.swift" \
    "$repo_root/Hypnos/Hypnos/Services/Library/MusicEngine/MusicPlaybackEngine.swift" \
    "$checks_dir/JellyfinMusic.swift" \
    "$repo_root/scripts/checks/LocalMusicChecks.swift" \
    -o "$checks_dir/local-music-checks"

"$checks_dir/local-music-checks"
