/*
 Hypnos - turn a YouTube video id into something the players open

 The chain, first match wins:

 1. **On the device**: YouTube's player API as the visionOS client
    (`YouTubeInnertube`) gives an HLS master up to 4K60 VP9 HDR that our own
    `AVPlayer` decodes once the supplemental VP9/AV1 decoders are registered
    (`HypnosApp.init`). Because the app owns the player, frames reach the
    depth pipeline (fake 3D), and there are no ads: those are separate
    entries in the player response, which nothing here plays. Its audio is
    stereo; the video window adds the 5.1 track once YouTube lets it play
    (`YouTubeSurround`), so nothing here waits for it. A live stream is
    answered the same way, with a DVR manifest (`isLive`).
 2. **The iOS client's adaptive formats**, composed into an HLS master on
    loopback (`YouTubeAdaptiveStreams`), for what the visionOS client refuses
    (made-for-kids videos).
 3. **The backend's `/stream`** for what neither plays (some age-gated videos).
 4. **The account's own page** (`YouTubeMobilePlayer`): the mobile site in a
    hidden page signed in as the app's account asks the TV client for what
    the signed-out clients refuse (age-restricted, private), at full quality
    (AV1 up to 4K60 HDR where the chip decodes it, else VP9 through the
    Matroska remux); when
    that fails too, the page's own player's 360p stream. tvOS has the first
    half only.
 5. Otherwise the page's or the player API's own reason, shown to the viewer.

 YouTube's HLS URLs expire after about six hours, and loopback URLs die with
 the process, so a restored window resolves again (`needsRefresh`).
 */

#if HYPNOS_YOUTUBE

import DebugTrace
import Foundation

struct YouTubeResolution: Sendable {
    enum Source: String, Sendable {
        case device
        /// Composed from the iOS client's adaptive formats (made for kids).
        case adaptive
        /// Composed from the visionOS client's own adaptive formats, which
        /// play when its HLS master's playlists don't (`YouTubeAdaptiveStreams`).
        case direct
        case backend
        /// YouTube's mobile player, read from its page (`YouTubeMobilePlayer`).
        case page
    }

    var video: GalleryVideo
    var source: Source
    /// A live stream: no length, nothing to resume or record.
    var isLive = false
}

enum YouTubeResolveError: LocalizedError {
    case unplayable(String)

    var errorDescription: String? {
        switch self {
        case .unplayable(let reason): reason
        }
    }
}

@MainActor
enum YouTubeResolver {
    private static let directFormatsKey = "youtube.directFormats"

    /// Play a video from the files the player answer lists (composed into an
    /// HLS master on the device) rather than from YouTube's own HLS master.
    /// On unless turned off. YouTube's master is built by YouTube and can be
    /// wrong for one video while the files are fine (2026-11-25, `0RVDs1N39ZQ`:
    /// a day-old video with 21 dubbed tracks, 404 for every audio playlist and
    /// most video ones, every file in the same answer serving whole), and the
    /// files give the same picture sizes with the original-language track
    /// first and the dubs still listed.
    static var prefersDirectFormats: Bool {
        HypnosDefaults.store.object(forKey: directFormatsKey) as? Bool ?? true
    }

    /// Resolves `id` down the chain. `direct: false` skips the composed
    /// formats and plays YouTube's own master (the fallback after the
    /// composed one failed to play).
    static func resolve(_ id: YouTubeVideoID, direct: Bool = true) async throws -> YouTubeResolution {
        // Before the backend fallback too, so a refused device call doesn't
        // turn into a request elsewhere.
        try YouTubeConsent.require()
        // Surround is asked for now, beside the rest: YouTube holds its URLs back ~4 s from the answer.
        YouTubeSurround.prefetch(id)
        let backend = YouTubeBackend.shared
        if YouTubeMobilePlayer.isForced, case .playable(let resolution) = await YouTubeMobilePlayer.resolve(id) {
            return resolution
        }

        var info: YouTubePlayerInfo?
        for attempt in 0..<2 {
            do {
                info = try await YouTubeInnertube.shared.player(id)
                break
            } catch {
                AppLogger.youtube.error("Player API failed: \(error.localizedDescription) (\(error.logCode, privacy: .public))")
                guard attempt == 0, isTransientNetworkError(error) else {
                    info = nil
                    break
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }

        // The player answer's own files, composed here: not a guess about
        // whether YouTube's master works, a source that doesn't depend on it.
        // A step that fails (no AAC, no index) falls through to the master.
        if direct, prefersDirectFormats, let info, info.status == "OK", !info.isLive, !info.adaptiveFormats.isEmpty,
           let master = await YouTubeAdaptiveStreams.resolve(YouTubeAdaptiveInfo(info: info, formats: info.adaptiveFormats), fromPlayerAnswer: true) {
            AppLogger.youtube.info("Resolved on device from the direct formats")
            YouTubeLiveStreams.note(id, isLive: false)
            YouTubeVideoFacts.shared.note(info)
            return YouTubeResolution(video: makeVideo(id: id, info: info, streamURL: master), source: .direct)
        }

        if let info, info.isPlayable, let hls = info.hlsURL {
            AppLogger.youtube.info("Resolved on device\(info.isLive ? " (live)" : "", privacy: .public)")
            YouTubeLiveStreams.note(id, isLive: info.isLive)
            YouTubeVideoFacts.shared.note(info)
            return YouTubeResolution(video: makeVideo(id: id, info: info, streamURL: hls), source: .device, isLive: info.isLive)
        }

        let status = info.map { "\($0.status)\($0.isLive ? " live" : "")" } ?? "no answer"
        // What the visionOS client refuses (made for kids) the iOS client
        // lists as adaptive formats, composed into a master on loopback.
        do {
            let adaptive = try await YouTubeInnertube.shared.adaptiveStreams(id)
            if adaptive.info.status == "OK", let master = await YouTubeAdaptiveStreams.resolve(adaptive) {
                AppLogger.youtube.info("Device client refused (\(status, privacy: .public)); composed the iOS client's formats")
                YouTubeLiveStreams.note(id, isLive: false)
                YouTubeVideoFacts.shared.note(adaptive.info)
                return YouTubeResolution(video: makeVideo(id: id, info: adaptive.info, streamURL: master), source: .adaptive)
            }
        } catch {
            AppLogger.youtube.error("iOS client failed: \(error.localizedDescription) (\(error.logCode, privacy: .public))")
        }
        if let fallback = backend.fallbackStreamURL(for: id) {
            AppLogger.youtube.info("Device client refused (\(status, privacy: .public)); using the backend stream")
            return YouTubeResolution(video: makeVideo(id: id, info: info, streamURL: fallback), source: .backend)
        }
        // No backend: the mobile site's own player, which is also what plays
        // a video behind the account. Its reason is YouTube's word on it for
        // that account, so it comes before the signed-out client's.
        var pageReason: String?
        switch await YouTubeMobilePlayer.resolve(id) {
        case .playable(let resolution):
            AppLogger.youtube.info("Device client refused (\(status, privacy: .public)); using the account's page")
            YouTubeLiveStreams.note(id, isLive: resolution.isLive)
            return resolution
        case .refused(let reason):
            pageReason = reason
        case .unavailable:
            break
        }
        try Task.checkCancellation()
        AppLogger.youtube.info("Unplayable on device (\(status, privacy: .public)) and no backend configured")
        throw YouTubeResolveError.unplayable(
            pageReason ?? info?.reason ?? "YouTube didn't offer a stream this device can play. Set up a YouTube backend in Settings to play more videos."
        )
    }

    /// A transient transport hiccup (e.g. dropped keep-alive connection `-1005`)
    /// where retrying the primary visionOS client once avoids falling through to
    /// the iOS adaptive formats (which YouTube may throttle or 403 mid-play).
    private static func isTransientNetworkError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .networkConnectionLost, .timedOut, .cannotConnectToHost, .dnsLookupFailed, .secureConnectionFailed:
            return true
        default:
            return false
        }
    }

    static func makeVideo(id: YouTubeVideoID, info: YouTubePlayerInfo?, streamURL: URL) -> GalleryVideo {
        GalleryVideo(
            identity: id.videoIdentity,
            thumbnailURL: YouTubeInnertube.thumbnailURL(for: id),
            streamURL: streamURL,
            title: info?.title,
            // A live stream has no length (YouTube says "0").
            duration: info?.isLive == true ? nil : info?.lengthSeconds,
            fileName: info?.title
        )
    }

    /// Whether a YouTube window's stream URL has to be resolved again before
    /// it plays: a loopback master from an earlier launch, or a YouTube URL
    /// within 15 minutes of its `expire` stamp. Backend URLs don't expire.
    static func needsRefresh(_ url: URL) -> Bool {
        // A copy cut to one rendition is as stale as the master it came from.
        if url.host == "127.0.0.1" {
            guard LoopbackPlaylistServer.shared.isLive(url) else { return true }
            if let source = YouTubeRenditions.source(of: url) { return needsRefresh(source) }
            // A master composed from files: they expire like any YouTube URL.
            return YouTubeAdaptiveStreams.upstreamURL(behind: url).map(needsRefresh) ?? false
        }
        guard url.host?.hasSuffix("googlevideo.com") == true else { return false }
        // `…/expire/1791556239/…` in the path, or `expire=` in the query.
        let components = url.pathComponents
        let pathExpiry = components.firstIndex(of: "expire").flatMap { i in
            i + 1 < components.count ? TimeInterval(components[i + 1]) : nil
        }
        let queryExpiry = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "expire" }?.value.flatMap(TimeInterval.init)
        guard let expiry = pathExpiry ?? queryExpiry else { return true }
        return Date(timeIntervalSince1970: expiry).timeIntervalSinceNow < 15 * 60
    }

    /// The surround master, or a copy of it cut to one rendition; a copy of
    /// YouTube's own master is served on loopback too, and isn't.
    static func isSurroundStream(_ url: URL) -> Bool {
        let master = YouTubeRenditions.source(of: url) ?? url
        return master.host == "127.0.0.1" && !YouTubeAdaptiveStreams.isComposed(master)
    }
}

#endif
