/*
 Hypnos - What plays on this device, and how to control it

 Every video and film player registers here while it plays (the video window,
 the Apple TV player, the film player). Three readers:

 - **The Now Playing screen** (`NowPlayingHubView`) lists it with its transport.
 - **Paired devices** (`PeerDeviceManager`): a `.status` reply carries the newest
   entry as a `PeerVideoSnapshot` and its handoff target, and a `.video` command
   drives that entry's controls. This is what lets a phone control the Apple TV
   after sending it an episode.
 - **Handoff**: a player whose title was sent to another device is told to stop
   (`handOff`), so two devices never play, and report progress for, one title.

 Music is not here: `JellyfinMusicSession` is its own single player and the
 screens read it directly.

 Updates come about once a second from each player and touch only this
 object, never `HypnosDefaults` (see the playback-writes rule in CLAUDE.md).
 */

import Foundation
import Observation

/// What a registered player can be asked to do.
struct LocalPlaybackControls {
    var play: @MainActor () -> Void
    var pause: @MainActor () -> Void
    var seek: @MainActor (_ seconds: Double) -> Void
    /// Ends playback and closes the player.
    var stop: @MainActor () -> Void
}

/// One player's state as it last reported it.
struct LocalPlaybackEntry: Identifiable {
    let id: UUID
    var title: String
    var subtitle: String?
    /// What reopens it on another device; nil for a file only this device has.
    var target: LibraryHandoff.Target?
    var positionSeconds: Double
    var durationSeconds: Double
    var isPaused: Bool
    var updatedAt: Date
    /// When it last started playing (or registered), which orders "the current one".
    var activatedAt: Date
    var controls: LocalPlaybackControls

    /// The playhead now, moved on by the time since the report while playing.
    func position(at now: Date = Date()) -> Double {
        snapshot.position(at: now)
    }

    var snapshot: PeerVideoSnapshot {
        PeerVideoSnapshot(title: title, subtitle: subtitle, positionSeconds: positionSeconds,
                          durationSeconds: durationSeconds, isPaused: isPaused, sampledAt: updatedAt)
    }

    /// The handoff payload that continues this entry elsewhere, at its playhead.
    var handoffPayload: PeerHandoffPayload? {
        let at = position()
        switch target {
        case .libraryItem(let id, let title, _): return .libraryItem(id: id, title: title, positionSeconds: at)
        case .link(let url, let title): return .link(url: LibraryHandoff.link(url, at: at), title: title, positionSeconds: at)
        case nil: return nil
        }
    }
}

@MainActor
@Observable
final class LocalPlaybackRegistry {
    static let shared = LocalPlaybackRegistry()

    private(set) var entries: [UUID: LocalPlaybackEntry] = [:]

    private init() {}

    /// The player to show and control: a playing one first, then the one that played last.
    var current: LocalPlaybackEntry? {
        entries.values.max { lhs, rhs in
            if lhs.isPaused != rhs.isPaused { return lhs.isPaused }
            return lhs.activatedAt < rhs.activatedAt
        }
    }

    /// Called by a player about once a second, and on every play/pause.
    func update(id: UUID, title: String, subtitle: String? = nil, target: LibraryHandoff.Target?,
                position: Double, duration: Double, isPaused: Bool, controls: LocalPlaybackControls) {
        let now = Date()
        let safePosition = position.isFinite ? max(0, position) : 0
        let safeDuration = duration.isFinite ? max(0, duration) : 0
        if var entry = entries[id] {
            let started = entry.isPaused && !isPaused
            entry.title = title
            entry.subtitle = subtitle
            entry.target = target
            entry.positionSeconds = safePosition
            entry.durationSeconds = safeDuration
            entry.isPaused = isPaused
            entry.updatedAt = now
            if started { entry.activatedAt = now }
            entry.controls = controls
            entries[id] = entry
        } else {
            entries[id] = LocalPlaybackEntry(id: id, title: title, subtitle: subtitle, target: target,
                                             positionSeconds: safePosition, durationSeconds: safeDuration,
                                             isPaused: isPaused, updatedAt: now, activatedAt: now, controls: controls)
        }
    }

    func remove(id: UUID) {
        entries.removeValue(forKey: id)
    }

    /// Runs a transport command on the current player (or the one given). Returns false when there is none.
    @discardableResult
    func perform(_ command: PeerVideoCommand, on id: UUID? = nil) -> Bool {
        guard let entry = id.flatMap({ entries[$0] }) ?? current else { return false }
        switch command {
        case .play: entry.controls.play()
        case .pause: entry.controls.pause()
        case .toggle: entry.isPaused ? entry.controls.play() : entry.controls.pause()
        case .seek(let seconds): entry.controls.seek(clamped(seconds, entry))
        case .skip(let seconds): entry.controls.seek(clamped(entry.position() + seconds, entry))
        case .stop: entry.controls.stop()
        }
        return true
    }

    /// The player whose title went to another device: it stops here, so only the receiver plays
    /// (and reports progress for) that title.
    func handOff(_ id: UUID) {
        entries[id]?.controls.stop()
    }

    private func clamped(_ seconds: Double, _ entry: LocalPlaybackEntry) -> Double {
        let low = max(0, seconds)
        return entry.durationSeconds > 0 ? min(low, max(0, entry.durationSeconds - 1)) : low
    }
}
