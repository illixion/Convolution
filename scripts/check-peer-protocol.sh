#!/usr/bin/env bash
# Exercise peer wire framing, mutual grants, handoff payloads, and music control serialization on macOS.
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
checks_dir="$(mktemp -d "${TMPDIR:-/tmp}/hypnos-peer-checks.XXXXXX")"
trap 'rm -rf "$checks_dir"' EXIT

# Provide minimal stubs for RAVECompanion types referenced by PeerDeviceModels.swift
# so this check runs without Xcode/SwiftPM resolution.
cat > "$checks_dir/Stubs.swift" <<'EOF'
import Foundation
struct RAVECompanionNamespace: Sendable, Equatable, Hashable {
    var serviceStem: String; var labelPrefix: String; var urlScheme: String
    var defaultPairPort: UInt16; var hostAppName: String
}
struct RAVECompanionChannel: Sendable, Equatable {
    var identityBase: String; var salt: String
}
struct JellyfinMusicItem: Codable, Identifiable, Hashable, Sendable {
    let Id: String; let Name: String; let `Type`: String?
    let Album: String?; let AlbumArtist: String?; let RunTimeTicks: Int64?
    var id: String { Id }
    init(Id: String, Name: String, Type: String? = nil, Album: String? = nil, AlbumArtist: String? = nil, RunTimeTicks: Int64? = nil) {
        self.Id = Id; self.Name = Name; self.Type = Type; self.Album = Album; self.AlbumArtist = AlbumArtist; self.RunTimeTicks = RunTimeTicks
    }
}
enum MusicRepeatMode: String, Codable, Sendable { case off, all, one }
struct PeerMusicSnapshot: Codable, Equatable, Sendable {
    var queue: [JellyfinMusicItem]; var currentIndex: Int?; var isPlaying: Bool; var isMuted: Bool
    var volume: Double; var currentTime: Double; var duration: Double; var isShuffled: Bool
    var repeatMode: MusicRepeatMode; var autoplayEnabled: Bool; var error: String?; var sampledAt: Date
    var current: JellyfinMusicItem? { guard let currentIndex, queue.indices.contains(currentIndex) else { return nil }; return queue[currentIndex] }
}
enum PeerMusicCommand: Codable, Equatable, Sendable {
    case play(tracks: [JellyfinMusicItem], startIndex: Int, startPosition: Double?)
    case setVolume(Double)
}
EOF

grep -v -E '^import RAVECompanion$' "$repo_root/Hypnos/Hypnos/Services/Peers/PeerDeviceModels.swift" > "$checks_dir/PeerDeviceModels.swift"

swiftc -swift-version 6 -parse-as-library \
    "$checks_dir/Stubs.swift" \
    "$checks_dir/PeerDeviceModels.swift" \
    "$repo_root/scripts/checks/PeerProtocolChecks.swift" \
    -o "$checks_dir/peer-protocol-checks"
"$checks_dir/peer-protocol-checks"
