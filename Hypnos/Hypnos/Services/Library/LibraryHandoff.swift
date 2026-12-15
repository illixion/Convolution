/*
 Hypnos - Handoff, and Library screens coming back to the foreground

 **Handoff (iOS, iPadOS, macOS, visionOS).** What is being watched or looked
 at is advertised as an `NSUserActivity` (`LibraryHandoff.activityType`); a
 device of the same iCloud account that continues it opens the same thing.
 Two shapes, both small and transient (no server address, no token: the
 receiving device uses its own sign-in):

 - `.libraryItem`: a Jellyfin title by id. Playing resumes from the server's
   saved position (every player reports progress), so nothing else travels.
 - `.link`: any other remote media (YouTube, a Stash scene, a direct stream)
   as the `hypnos://` link that reopens it, with `t=` for where it was. A file
   on the device is never advertised (`target(forVideo:position:)`).

 **tvOS takes no part in Apple's Handoff.** Apple documents it for iOS,
 watchOS, macOS and visionOS; an Apple TV neither offers nor receives it (the
 API compiles there, which proves nothing). The user's own server covers it:
 `ServerHandoff` publishes the same targets through the Jellyfin plugin and
 `ContinueElsewhereRow` offers them on the Library home, on every platform.
 Library screens also reload when the app returns to the foreground.

 One modifier, never an `if` around the content: wrapped around a whole
 player, a branch would change the player's structural identity and tear its
 state down when the branch flipped. `handoff(_:)` always applies the same
 `userActivity(isActive:)`, and a nil target just turns it off.
 */

import SwiftUI

extension Notification.Name {
    static let libraryHandoffArrived = Notification.Name("Hypnos.LibraryHandoffArrived")
}

enum LibraryHandoff {
    static let activityType = "com.illixion.hypnos.library-item"
    private static let itemKey = "itemId"
    private static let playingKey = "playing"
    private static let urlKey = "url"

    /// What a screen advertises.
    enum Target: Equatable {
        case libraryItem(id: String, title: String, playing: Bool)
        case link(URL, title: String)
    }

    /// A Library title continued from another device, waiting for the Library
    /// screen to take it (a cold launch builds that screen after the activity
    /// has arrived).
    struct Request: Equatable {
        let itemId: String
        let play: Bool
        /// Where the sending device was: playing starts here rather than at
        /// the server's saved position, which lags it by up to a report.
        var startSeconds: Double? = nil
    }

    @MainActor private(set) static var pending: Request?

    @MainActor
    static func take() -> Request? {
        defer { pending = nil }
        return pending
    }

    enum Receipt { case library, open(URL), ignored }

    @MainActor
    static func receive(_ activity: NSUserActivity) -> Receipt {
        if let raw = activity.userInfo?[urlKey] as? String, let url = URL(string: raw),
           url.scheme?.lowercased() == "hypnos" {
            return .open(url)
        }
        guard let id = activity.userInfo?[itemKey] as? String, !id.isEmpty else { return .ignored }
        receiveDirect(itemId: id, play: (activity.userInfo?[playingKey] as? Bool) ?? false)
        return .library
    }

    /// Direct peer-to-peer handoff of a Library title (no prompt, immediately opens and plays).
    @MainActor
    static func receiveDirect(itemId: String, play: Bool, startSeconds: Double? = nil) {
        pending = Request(itemId: itemId, play: play, startSeconds: startSeconds.flatMap { $0 > 1 ? $0 : nil })
        NotificationCenter.default.post(name: .libraryHandoffArrived, object: nil)
    }

    @MainActor
    static func fill(_ activity: NSUserActivity, _ target: Target) {
        switch target {
        case .libraryItem(let id, let title, let playing):
            activity.title = title
            activity.userInfo = [itemKey: id, playingKey: playing]
        case .link(let url, let title):
            activity.title = title
            activity.userInfo = [urlKey: url.absoluteString, playingKey: true]
        }
        activity.isEligibleForHandoff = true
        activity.isEligibleForSearch = false
        activity.needsSave = true
    }

    /// The target for a video playing in a window: a Library title by id,
    /// otherwise the link that reopens it. nil for a file on this device and
    /// for anything this build can't reopen.
    @MainActor
    static func target(forVideo video: GalleryVideo, position: Double) -> Target? {
        let title = video.title ?? ""
        if let itemId = LibraryPlaybackCoordinator.jellyfinItemId(fromVideoIdentity: video.identity) {
            return .libraryItem(id: itemId, title: title, playing: true)
        }
        var items: [URLQueryItem] = []
        let host: String
        if let stash = video.stashId, video.identity == stash {
            host = "scene"
            items.append(URLQueryItem(name: "id", value: stash))
        } else if let page = webPage(forVideo: video) {
            host = "play"
            items.append(URLQueryItem(name: "url", value: page.absoluteString))
        } else {
            return nil
        }
        if position > 1 { items.append(URLQueryItem(name: "t", value: String(Int(position)))) }
        var comps = URLComponents()
        comps.scheme = "hypnos"
        comps.host = host
        comps.queryItems = items
        return comps.url.map { .link($0, title: title) }
    }

    /// `url` with its `t=` set to `seconds` (a `hypnos://` link's start time).
    static func link(_ url: URL, at seconds: Double) -> URL {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        var items = (comps.queryItems ?? []).filter { $0.name != "t" }
        if seconds > 1 { items.append(URLQueryItem(name: "t", value: String(Int(seconds)))) }
        comps.queryItems = items.isEmpty ? nil : items
        return comps.url ?? url
    }

    /// The address that reopens a video that isn't Stash's or the Library's.
    private static func webPage(forVideo video: GalleryVideo) -> URL? {
        #if HYPNOS_YOUTUBE
        if let id = YouTubeVideoID(videoIdentity: video.identity) { return id.watchURL }
        #endif
        guard video.identity.hasPrefix("stream:"), let scheme = video.streamURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = video.streamURL.host?.lowercased(),
              host != "127.0.0.1", host != "localhost", host != "::1"
        else { return nil }
        return video.streamURL
    }
}

extension View {
    /// Advertises `target` to the user's other devices while this view is on
    /// screen; nil advertises nothing. Always the same view structure.
    func handoff(_ target: LibraryHandoff.Target?) -> some View {
        #if os(tvOS)
        self
        #else
        userActivity(LibraryHandoff.activityType, isActive: target != nil) { activity in
            if let target { LibraryHandoff.fill(activity, target) }
        }
        #endif
    }

    /// Takes something handed off from another device. A Library title is
    /// left for the Library screen (`openLibrary` brings it forward); any
    /// other link opens through the shared-link handler, once.
    func continuesHandoff(openLibrary: @escaping @MainActor () -> Void) -> some View {
        #if os(tvOS)
        self
        #else
        onContinueUserActivity(LibraryHandoff.activityType) { activity in
            switch LibraryHandoff.receive(activity) {
            case .library:
                openLibrary()
            case .open(let url):
                // The channel the SceneDelegate uses for shared links: every
                // mounted `IncomingURLHandler` hears it and the app's
                // duplicate filter lets one through. Not `openURL`, which can
                // spawn a scene of its own.
                NotificationCenter.default.post(name: SceneDelegate.sharedURLNotification, object: url)
            case .ignored:
                break
            }
        }
        #endif
    }

    /// Reloads Library screens when the app comes back to the foreground.
    func refreshesLibraryOnForeground() -> some View {
        modifier(LibraryForegroundRefresh())
    }
}

private struct LibraryForegroundRefresh: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content.onChange(of: scenePhase) { _, phase in
            if phase == .active { LibraryWatchState.shared.changed() }
        }
    }
}

/// A player's live state and transport, for the Now Playing screens and
/// for paired devices that control it (`LocalPlaybackRegistry`).
struct PlayerTransport {
    var title: @MainActor () -> String
    var subtitle: @MainActor () -> String? = { nil }
    var isPaused: @MainActor () -> Bool
    var duration: @MainActor () -> Double
    var controls: LocalPlaybackControls
}

/// What a film or video window advertises. `body` has one shape whatever the
/// target is.
///
/// Three channels from one target: Apple's Handoff (`handoff(_:)`, a no-op on
/// tvOS), stateless peer-to-peer presence and control (`PeerDeviceManager`,
/// every platform), and this device's Now Playing screen. The last two read
/// `LocalPlaybackRegistry`, updated here about once a second.
struct PlayerHandoff: ViewModifier {
    let target: (_ position: Double) -> LibraryHandoff.Target?
    let playhead: () -> Double
    var transport: PlayerTransport? = nil
    /// Seconds, refreshed every few seconds rather than on every playhead
    /// tick: the activity is saved again only when this changes.
    @State private var position: Double = 0
    @State private var player = UUID()

    func body(content: Content) -> some View {
        content
            .handoff(target(position))
            .task {
                var ticks = 0
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    // A cancelled sleep returns at once: without this the closed player was
                    // registered again after `onDisappear` removed it, and kept publishing.
                    guard !Task.isCancelled else { break }
                    ticks += 1
                    let now = playhead()
                    if ticks % 5 == 2 { position = (now / 5).rounded(.down) * 5 }
                    guard let transport else { continue }
                    LocalPlaybackRegistry.shared.update(
                        id: player, title: transport.title(), subtitle: transport.subtitle(),
                        target: target(now), position: now, duration: transport.duration(),
                        isPaused: transport.isPaused(), controls: transport.controls)
                }
            }
            .onDisappear { [player] in
                Task { @MainActor in
                    LocalPlaybackRegistry.shared.remove(id: player)
                }
            }
    }
}
