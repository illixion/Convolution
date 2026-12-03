/*
 Hypnos - Library feature: Handoff and coming back to the foreground

 **Handoff.** A Library title being watched or looked at is advertised as an
 `NSUserActivity` (`LibraryHandoff.activityType`) carrying only the Jellyfin
 item id and whether it is playing. Another device of the same iCloud account
 that continues it opens the Library at that title: playing resumes from the
 server's saved position (every player reports progress to Jellyfin, so the
 server, not the activity, is the source of truth for where), browsing opens
 the detail page. The activity never carries the server address or a token:
 the receiving device uses its own Library sign-in, and an activity for an
 item its server doesn't know simply finds nothing.

 Receiving: `.continuesLibraryHandoff(openLibrary:)` on a root view stores the
 request in `LibraryHandoff.pending` and switches to the Library tab; the
 Library root consumes it (`LibraryHandoff.take()`), so a cold launch, where
 the Library isn't built yet when the activity arrives, works the same way.

 **Foreground.** A Library screen shows what it loaded when it last appeared,
 and another device can watch in the meantime (an Apple TV waking up showed
 whatever it played last until the tab was left and re-entered). Coming back
 to `.active` bumps `LibraryWatchState`, which every screen already reloads on.
 */

import Observation
import SwiftUI

extension Notification.Name {
    static let libraryHandoffArrived = Notification.Name("Hypnos.LibraryHandoffArrived")
}

enum LibraryHandoff {
    static let activityType = "com.illixion.hypnos.library-item"
    private static let itemKey = "itemId"
    private static let playingKey = "playing"
    private static let urlKey = "url"

    /// A Library title (`itemId`), or any other remote media as the
    /// `hypnos://` link that opens it (`url`: YouTube, a Stash scene, a
    /// direct stream; never a file on the device).
    struct Request: Equatable {
        let itemId: String
        let play: Bool
    }

    /// The last request not yet taken by a Library screen.
    @MainActor private(set) static var pending: Request?

    @MainActor
    static func take() -> Request? {
        defer { pending = nil }
        return pending
    }

    /// Handles a continued activity. A Library title is left in `pending` for
    /// the Library screen; remote media of any other kind comes back as the
    /// link to open.
    @MainActor
    static func receive(_ activity: NSUserActivity) -> Receipt {
        if let raw = activity.userInfo?[urlKey] as? String, let url = URL(string: raw),
           url.scheme?.lowercased() == "hypnos" {
            return .open(url)
        }
        return receiveLibraryItem(activity) ? .library : .ignored
    }

    enum Receipt { case library, open(URL), ignored }

    @MainActor
    private static func receiveLibraryItem(_ activity: NSUserActivity) -> Bool {
        guard let id = activity.userInfo?[itemKey] as? String, !id.isEmpty else { return false }
        pending = Request(itemId: id, play: (activity.userInfo?[playingKey] as? Bool) ?? false)
        NotificationCenter.default.post(name: .libraryHandoffArrived, object: nil)
        return true
    }

    /// Remote media that isn't a Library title: `link` is the `hypnos://` URL
    /// that reopens it (with `t=` for where it was).
    @MainActor
    static func fill(_ activity: NSUserActivity, link: URL, title: String) {
        activity.title = title
        activity.userInfo = [urlKey: link.absoluteString, playingKey: true]
        activity.isEligibleForHandoff = true
        activity.isEligibleForSearch = false
        activity.needsSave = true
    }

    /// The link for media from a Stash server, YouTube or another remote
    /// stream; nil for a file on this device or anything this build can't reopen.
    static func link(forVideo video: GalleryVideo, position: Double) -> URL? {
        var items: [URLQueryItem] = []
        let host: String
        #if HYPNOS_YOUTUBE
        if let id = YouTubeVideoID(videoIdentity: video.identity) {
            host = "play"
            items.append(URLQueryItem(name: "url", value: id.watchURL.absoluteString))
        } else if let stash = video.stashId, video.identity == stash {
            host = "scene"
            items.append(URLQueryItem(name: "id", value: stash))
        } else if video.identity.hasPrefix("stream:"), isRemote(video.streamURL) {
            host = "play"
            items.append(URLQueryItem(name: "url", value: video.streamURL.absoluteString))
        } else { return nil }
        #else
        if let stash = video.stashId, video.identity == stash {
            host = "scene"
            items.append(URLQueryItem(name: "id", value: stash))
        } else if video.identity.hasPrefix("stream:"), isRemote(video.streamURL) {
            host = "play"
            items.append(URLQueryItem(name: "url", value: video.streamURL.absoluteString))
        } else { return nil }
        #endif
        if position > 1 { items.append(URLQueryItem(name: "t", value: String(Int(position)))) }
        var comps = URLComponents()
        comps.scheme = "hypnos"
        comps.host = host
        comps.queryItems = items
        return comps.url
    }

    private static func isRemote(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased() else { return false }
        return host != "127.0.0.1" && host != "localhost" && host != "::1"
    }

    @MainActor
    static func fill(_ activity: NSUserActivity, itemId: String, title: String, playing: Bool) {
        activity.title = title
        activity.userInfo = [itemKey: itemId, playingKey: playing]
        activity.isEligibleForHandoff = true
        activity.isEligibleForSearch = false
        activity.needsSave = true
    }
}

extension View {
    /// Advertises `itemId` to the user's other devices while this view is on screen.
    func libraryHandoff(itemId: String, title: String, playing: Bool = false) -> some View {
        userActivity(LibraryHandoff.activityType) { activity in
            LibraryHandoff.fill(activity, itemId: itemId, title: title, playing: playing)
        }
    }

    /// Takes a Library title handed off from another device; `openLibrary`
    /// brings the Library forward (the screen itself then reads
    /// `LibraryHandoff.take()`).
    func continuesLibraryHandoff(openLibrary: @escaping @MainActor () -> Void) -> some View {
        modifier(ContinuesHandoff(openLibrary: openLibrary))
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

private struct ContinuesHandoff: ViewModifier {
    let openLibrary: @MainActor () -> Void
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content.onContinueUserActivity(LibraryHandoff.activityType) { activity in
            switch LibraryHandoff.receive(activity) {
            case .library: openLibrary()
            // The same route as a shared link, so YouTube, Stash and plain
            // streams open exactly as they do from the share sheet.
            case .open(let url): openURL(url)
            case .ignored: break
            }
        }
    }
}
