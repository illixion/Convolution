/*
 Hypnos - Handoff over the user's own Jellyfin server (every platform)

 Apple's Handoff (`LibraryHandoff`) reaches only iOS, macOS and visionOS. This
 one goes through the Jellyfin server the user already signs in to, so it is
 private, needs no iCloud or Bluetooth, and works on Apple TV:

 - **Publishing** (automatic): while a player is open, `PlayerHandoff` calls
   `publish` every ~10 s with what is playing (a Library title by id, or the
   `hypnos://` link for YouTube, a Stash scene or a stream, plus the
   position); the plugin keeps it in memory for 90 s (`JellyfinPlugin`
   → "Handoff"). Closing the player clears it. Settings → Jellyfin has a switch
   (`ServerHandoff.isEnabled`, on by default) to stop both publishing and showing.
 - **Receiving:** `peers` are the user's other devices that are playing, shown
   as "Continue on this device" at the top of the Library home
   (`ContinueElsewhereRow`). A Library title resumes from the server's
   position; a link opens through the shared-link route.

 Presence is not library data, so it is allowed on a read-only Apple TV
 (`MutationPolicy`). A server without the plugin's route simply publishes
 nothing, and its peers come from Jellyfin's own `/Sessions` (Library titles).
 */

import Foundation
import Observation

@MainActor
@Observable
final class ServerHandoff {
    static let shared = ServerHandoff()

    static let enabledKey = "handoff.server.enabled"
    /// On by default: it's the user's own server, the same trust as the progress reports.
    static var isEnabled: Bool {
        get { HypnosDefaults.store.object(forKey: enabledKey) as? Bool ?? true }
        set { HypnosDefaults.store.set(newValue, forKey: enabledKey) }
    }

    /// The user's other devices that are playing now, newest first.
    private(set) var peers: [HandoffPeer] = []

    /// Players currently publishing; presence is cleared when the last one goes.
    @ObservationIgnored private var publishers: Set<UUID> = []
    @ObservationIgnored private var lastPublish: Date = .distantPast
    @ObservationIgnored private var refreshing = false

    private init() {}

    // MARK: Publishing

    /// Called by a player every few seconds. Throttled, so extra callers are cheap.
    func publish(_ target: LibraryHandoff.Target, position: Double, by player: UUID) async {
        guard Self.isEnabled, let library = LibraryService.current() else { return }
        publishers.insert(player)
        guard Date().timeIntervalSince(lastPublish) > 4 else { return }
        lastPublish = Date()
        switch target {
        case .libraryItem(let id, let title, _):
            await library.publishHandoff(kind: "item", itemId: id, link: nil, title: title, positionSeconds: position)
        case .link(let url, let title):
            await library.publishHandoff(kind: "link", itemId: nil, link: url, title: title, positionSeconds: position)
        }
    }

    /// A player closed.
    func stop(player: UUID) async {
        guard publishers.remove(player) != nil, publishers.isEmpty, let library = LibraryService.current() else { return }
        lastPublish = .distantPast
        await library.clearHandoff()
    }

    // MARK: Receiving

    func refresh() async {
        guard Self.isEnabled, let library = LibraryService.current(), !refreshing else {
            if !Self.isEnabled, !peers.isEmpty { peers = [] }
            return
        }
        refreshing = true
        defer { refreshing = false }
        let fresh = await library.handoffPeers()
        if fresh != peers { peers = fresh }
    }

    func reset() { peers = [] }
}
