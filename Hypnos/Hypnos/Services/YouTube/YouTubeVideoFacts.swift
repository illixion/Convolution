/*
 Hypnos - what the player API said about the videos resolved this launch
 (sideload builds only: `HYPNOS_YOUTUBE`)

 `YouTubeResolver` asks YouTube's player API for every video it opens, and
 the answer carries more than the stream: the description (whole, as the
 uploader wrote it), the channel, the view count and whether the video is
 a live stream. Two small stores keep that, so the video window's details
 and its live handling don't ask again:

 - `YouTubeLiveStreams`: which videos are live. A live stream has no
   length, nothing to resume, no SponsorBlock segments and no watch history,
   and its master is a DVR playlist with no end.
 - `YouTubeVideoFacts`: the last ~60 answers, by video id.

 Both live for the process: a restored window resolves its video again
 (`YouTubeResolver.needsRefresh`, and `prepareYouTubeStream` for a live
 manifest), which fills them.
 */

#if HYPNOS_YOUTUBE

import Foundation

@MainActor
enum YouTubeLiveStreams {
    private static var live: Set<YouTubeVideoID> = []

    static func note(_ id: YouTubeVideoID, isLive: Bool) {
        if isLive { live.insert(id) } else { live.remove(id) }
    }

    static func contains(_ id: YouTubeVideoID) -> Bool { live.contains(id) }

    /// A manifest YouTube serves for a live broadcast (its path names the source).
    static func isLiveManifest(_ url: URL) -> Bool {
        url.host?.hasSuffix("googlevideo.com") == true && url.path.contains("/source/yt_live_broadcast/")
    }
}

@MainActor
final class YouTubeVideoFacts {
    static let shared = YouTubeVideoFacts()

    private var facts: [YouTubeVideoID: YouTubePlayerInfo] = [:]
    private var order: [YouTubeVideoID] = []
    private static let capacity = 60

    func note(_ info: YouTubePlayerInfo) {
        if facts.updateValue(info, forKey: info.id) == nil {
            order.append(info.id)
            if order.count > Self.capacity { facts[order.removeFirst()] = nil }
        }
    }

    func info(for id: YouTubeVideoID) -> YouTubePlayerInfo? { facts[id] }
}

#endif
