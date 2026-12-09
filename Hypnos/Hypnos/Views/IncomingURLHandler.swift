/*
 Hypnos - Incoming URL Handler

 Handles `hypnos://play` handoffs and shared-media URLs from ANY open
 window — not just the main gallery window. Previously the `.onOpenURL` /
 shared-URL-notification subscribers lived only on the main window, so a handoff
 was dropped whenever no main window was mounted (e.g. only a remote slideshow
 or console window open): the SceneDelegate received the URL but nothing was
 listening. Applying this modifier to every non-immersive scene root guarantees
 a live handler; AppModel's `shouldProcessIncomingURL` dedup collapses the
 resulting multi-scene / multi-path duplicate deliveries into one window.
 */

import DebugTrace
import RAVECompanion
import RAVEDeviceSetup
import SwiftUI

struct IncomingURLHandler: ViewModifier {
    let appModel: AppModel
    @OpenWindowProxy private var openWindow

    func body(content: Content) -> some View {
        content
            .onOpenURL { url in
                Task { @MainActor in await handle(url) }
            }
            // SceneDelegate forwards share-sheet / cold-launch URLs that
            // `.onOpenURL` can miss when a custom UIWindowSceneDelegate is
            // installed. Broadcast to every mounted handler; dedup collapses.
            .onReceive(NotificationCenter.default.publisher(for: SceneDelegate.sharedURLNotification)) { notif in
                guard let url = notif.object as? URL else { return }
                Task { @MainActor in await handle(url) }
            }
            // Cold launch: the SceneDelegate posted before any scene root
            // existed, so the notification above had no observers. Drain the
            // backlog as soon as a handler is alive.
            .task {
                for url in SceneDelegate.drainPendingURLs() {
                    await handle(url)
                }
                #if DEBUG
                // `-UITestDefault debugOpenURL=<url>`: handled as if the
                // system had opened it (read once).
                if let raw = HypnosDefaults.store.string(forKey: "debugOpenURL"), let url = URL(string: raw) {
                    HypnosDefaults.store.removeObject(forKey: "debugOpenURL")
                    await handle(url)
                }
                #endif
            }
    }

    @MainActor
    private func handle(_ url: URL) async {
        // Both `.onOpenURL` and the SceneDelegate notification — and now every
        // open window — can deliver the same URL, so drop duplicates.
        guard appModel.shouldProcessIncomingURL(url) else {
            AppLogger.streamURL.info("Ignoring duplicate incoming URL: \(url.absoluteString)")
            return
        }
        // This handler owns the URL now; keep the cold-launch backlog from
        // replaying it into a second window when another scene mounts later.
        SceneDelegate.consumePending(url)

        // Custom handoff scheme: hypnos://<host>?...
        if url.scheme?.lowercased() == "hypnos" {
            switch url.host?.lowercased() {
            case "image":
                await openStashImage(from: url)
            case "scene", "video":
                await openStashScene(from: url, startSeconds: Self.startSeconds(from: url))
            case "library-play":
                guard let id = Self.idParameter(from: url) else { return }
                NotificationCenter.default.post(name: .tvTopShelfLibraryPlay, object: id)
            case "setup":
                // An Apple TV's setup code, read by the system Camera.
                guard let code = RAVESetupCode(url: url, service: DeviceSetup.service) else {
                    AppLogger.streamURL.error("Unreadable hypnos://setup link")
                    return
                }
                DeviceSetup.shared.pending = code
            case "pair":
                guard let link = RAVECompanionPairLink(HypnosPeerConfig.namespace, url: url) else {
                    AppLogger.streamURL.error("Unreadable hypnos://pair link")
                    return
                }
                PeerDeviceManager.shared.locator.pendingPairLink = link
            case "play", nil, "":
                // hypnos://play?url=<percent-encoded URL>
                guard let target = Self.playTargetURL(from: url) else {
                    AppLogger.streamURL.error("hypnos:// URL had no valid 'url' parameter: \(url.absoluteString)")
                    return
                }
                await route(target, startSeconds: Self.startSeconds(from: url))
            default:
                AppLogger.streamURL.error("Unrecognised hypnos:// host: \(url.absoluteString)")
            }
            return
        }
        await route(url, startSeconds: nil)
    }

    /// Open a Stash image by ID: `hypnos://image?id=<stashId>`.
    /// Fetches the image via GraphQL and opens it in the photo detail window,
    /// bypassing gallery UI automation (used for fast on-device testing).
    @MainActor
    private func openStashImage(from url: URL) async {
        guard let id = Self.idParameter(from: url) else {
            AppLogger.streamURL.error("hypnos://image had no 'id' parameter: \(url.absoluteString)")
            return
        }
        do {
            let source = GraphQLImageSource(apiClient: appModel.apiClient)
            guard let image = try await source.fetchImage(id: id) else {
                AppLogger.streamURL.error("No Stash image found for id \(id, privacy: .private(mask: .hash))")
                return
            }
            openWindow(id: HypnosSceneID.photoDetail, value: PhotoWindowValue(image: image))
            AppLogger.streamURL.info("Opened Stash image \(id, privacy: .private(mask: .hash)) via callback URL")
        } catch {
            AppLogger.streamURL.error("Failed to fetch Stash image \(id, privacy: .private(mask: .hash)): \(error.localizedDescription) (\(error.logCode, privacy: .public))")
        }
    }

    /// Open a Stash scene by ID: `hypnos://scene?id=<stashId>` (also `video`).
    @MainActor
    private func openStashScene(from url: URL, startSeconds: Double? = nil) async {
        guard let id = Self.idParameter(from: url) else {
            AppLogger.streamURL.error("hypnos://scene had no 'id' parameter: \(url.absoluteString)")
            return
        }
        do {
            let source = GraphQLVideoSource(apiClient: appModel.apiClient)
            guard let video = try await source.fetchVideo(id: id) else {
                AppLogger.streamURL.error("No Stash scene found for id \(id, privacy: .private(mask: .hash))")
                return
            }
            var value = VideoWindowValue(video: video, galleryVideos: [video])
            value.startSeconds = startSeconds
            openWindow(id: HypnosSceneID.videoDetail, value: value)
            AppLogger.streamURL.info("Opened Stash scene \(id, privacy: .private(mask: .hash)) via callback URL")
        } catch {
            AppLogger.streamURL.error("Failed to fetch Stash scene \(id, privacy: .private(mask: .hash)): \(error.localizedDescription) (\(error.logCode, privacy: .public))")
        }
    }

    /// Extract the `id` query parameter from a `hypnos://image|scene?id=` URL.
    private static func idParameter(from url: URL) -> String? {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let raw = comps.queryItems?.first(where: { $0.name == "id" })?.value,
              !raw.isEmpty else { return nil }
        return raw
    }

    /// Route an incoming URL. Remote http(s) URLs try the rich video pipeline
    /// when they resolve to a direct stream; everything else (local files, and
    /// pages) uses the shared-media cache path.
    @MainActor
    private func route(_ url: URL, startSeconds: Double?) async {
        let scheme = url.scheme?.lowercased()
        #if HYPNOS_YOUTUBE
        // A shared or handed-off YouTube link plays through the YouTube
        // chain, not the generic page probe (which finds a web page).
        if scheme == "http" || scheme == "https", let id = YouTubeVideoID(url: url) {
            await openYouTube(id, startSeconds: startSeconds)
            return
        }
        #endif
        if scheme == "http" || scheme == "https" {
            switch await StreamableURLResolver.classify(url) {
            case .directVideo(let videoURL):
                openStreamVideo(videoURL, identitySource: url, startSeconds: startSeconds)
            case .notPlayable:
                AppLogger.streamURL.info("Remote URL not playable as video; ignoring: \(url.absoluteString)")
            }
        } else {
            await handleSharedFile(url)
        }
    }

    #if HYPNOS_YOUTUBE
    @MainActor
    private func openYouTube(_ id: YouTubeVideoID, startSeconds: Double?) async {
        do {
            let resolution = try await YouTubeResolver.resolve(id)
            let video = resolution.video
            YouTubeHistory.shared.record(YouTubeVideoSummary(
                id: id, title: video.title ?? "YouTube video", lengthSeconds: video.duration
            ))
            var value = VideoWindowValue(video: video, galleryVideos: [video])
            value.startSeconds = startSeconds
            openWindow(id: HypnosSceneID.videoDetail, value: value)
            AppLogger.streamURL.info("Opened YouTube video via \(resolution.source.rawValue, privacy: .public)")
        } catch {
            AppLogger.streamURL.error("YouTube link unplayable: \(error.localizedDescription)")
        }
    }
    #endif

    /// Open a streamable video URL in the rich pipeline (native-Metal / pseudo-3D
    /// aware). `identitySource` is the URL used to derive the stable per-video id.
    @MainActor
    private func openStreamVideo(_ streamURL: URL, identitySource: URL, startSeconds: Double? = nil) {
        let video = GalleryVideo(
            identity: StreamableURLResolver.stableIdentity(for: identitySource),
            thumbnailURL: streamURL,   // placeholder; no gallery grid on direct-open
            streamURL: streamURL,
            title: StreamableURLResolver.displayTitle(for: identitySource)
        )
        var value = VideoWindowValue(video: video, galleryVideos: [video])
        value.startSeconds = startSeconds
        openWindow(id: HypnosSceneID.videoDetail, value: value)
        AppLogger.streamURL.info("Opened stream video window: \(video.identity, privacy: .private(mask: .hash))")
    }

    /// Local file shares (file:// URLs): cache to app storage, then open images
    /// in the shared-photo viewer and videos in the rich video pipeline.
    @MainActor
    private func handleSharedFile(_ url: URL) async {
        let mediaType = SharedMediaItem.SharedMediaType.from(url: url)

        guard let result = await SharedMediaCache.shared.cacheSharedFile(
            from: url,
            mediaType: mediaType
        ) else {
            AppLogger.sharedMedia.error("Failed to cache shared file from URL: \(url.lastPathComponent)")
            // A video is playable straight from the source URL when the copy is
            // what failed (network file share, disk pressure, a multi-GB file):
            // AVFoundation only needs read access, not a private copy. Bailing
            // out here instead left the share with no window and no error at
            // all, which is the "nothing happens when I share a video" symptom.
            if mediaType == .video {
                AppLogger.sharedMedia.info("Playing shared video in place: \(url.lastPathComponent)")
                openStreamVideo(url, identitySource: url)
            }
            return
        }

        switch mediaType {
        case .image:
            let item = SharedMediaItem(
                id: result.windowId,
                cachedFileURL: result.cachedURL,
                originalFileName: url.lastPathComponent,
                mediaType: mediaType
            )
            openWindow(id: HypnosSceneID.sharedPhoto, value: item)
        case .video:
            // Route shared video files through the rich pipeline so pseudo-3D
            // and adjustments are available (was: flat shared-video player).
            openStreamVideo(result.cachedURL, identitySource: url)
        }

        AppLogger.sharedMedia.info("Opened shared \(mediaType.rawValue, privacy: .public): \(url.lastPathComponent)")
    }

    /// Extract the inner target from `hypnos://play?url=<encoded>`.
    /// The `t` (seconds) of a `hypnos://` handoff link: where the other device was.
    private static func startSeconds(from url: URL) -> Double? {
        guard let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "t" })?.value,
              let seconds = Double(raw), seconds.isFinite, seconds > 1 else { return nil }
        return seconds
    }

    private static func playTargetURL(from url: URL) -> URL? {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let raw = comps.queryItems?.first(where: { $0.name == "url" })?.value,
              !raw.isEmpty else { return nil }
        return URL(string: raw)
    }
}

extension View {
    /// Handle `hypnos://play` handoffs and shared-media URLs from this
    /// scene. Apply to every non-immersive window root so handoffs work no
    /// matter which window is open.
    func handleIncomingMediaURLs(appModel: AppModel) -> some View {
        modifier(IncomingURLHandler(appModel: appModel))
    }
}

extension Notification.Name {
    static let tvTopShelfLibraryPlay = Notification.Name("Hypnos.TVTopShelfLibraryPlay")
}
