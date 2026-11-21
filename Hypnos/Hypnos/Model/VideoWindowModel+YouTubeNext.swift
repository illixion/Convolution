/*
 Hypnos - what plays after a YouTube video (sideload builds only:
 `HYPNOS_YOUTUBE`)

 YouTube's watch page offers "Up Next" (the autoplay candidate), a list of
 related videos, and plays the first one when a video ends. The window did
 none of that: a finished video just stopped. This is the same, kept small:

 - **The list** is YouTube's `next` answer for the video, signed out
   (`YouTubeInnertube.watchNext`), asked once per video once it opens, with
   the channels hidden on this device dropped (`YouTubeBlockedChannels`).
 - **Up Next** is the answer's autoplay candidate, else its first related
   video. It is the strip's next button, a card when the video ends, and
   the first row of the Up Next list in the details panel.
 - **Autoplay** (Settings → YouTube → Autoplay Next Video, on by default
   as on the site) starts Up Next five seconds after a video ends, behind a
   card with Play Now and Cancel. Repeat, a scrub back from the end, a pick
   of anything else, or Cancel calls it off. A video that is live, or whose
   channel is hidden, never autoplays.
 - **Playing one** resolves it like the tab does (`YouTubeResolver`), adds it to
   the window's own list so Previous goes back, and switches the window
   to it (`switchToVideo`), with the viewer's AI 3D and Smooth Motion
   choices carried as they are for any next video.
 */

#if HYPNOS_YOUTUBE

import DebugTrace
import Foundation

enum YouTubeAutoplay {
    static let key = "youtube.autoplayNext"
    static let countdownSeconds = 5

    /// On unless turned off, as on the site.
    static var isEnabled: Bool {
        HypnosDefaults.store.object(forKey: key) as? Bool ?? true
    }
}

extension VideoWindowModel {
    /// What plays after this video: YouTube's autoplay candidate when it is
    /// in the (filtered) related list, else the first related video.
    var youTubeUpNext: YouTubeVideoSummary? {
        guard let next = youTubeNext else { return nil }
        if let id = next.autoplay, let match = next.related.first(where: { $0.id == id }) { return match }
        return next.related.first
    }

    /// Asks YouTube what follows the video now playing; called when a video
    /// opens (the window's `.task`). A live stream has a list too.
    func loadYouTubeNext() async {
        guard let id = youTubeID, youTubeNextFor != id else { return }
        youTubeNextFor = id
        youTubeNextTask?.cancel()
        let task = Task { [weak self] in
            do {
                var next = try await YouTubeInnertube.shared.watchNext(id)
                // YouTube names its autoplay pick by id, and it isn't always in the related
                // list it sends: ask for the title and channel so Up Next is that video.
                if let autoplay = next.autoplay, !next.related.contains(where: { $0.id == autoplay }),
                   let pick = try? await YouTubeInnertube.shared.summary(of: autoplay) {
                    next.related.insert(pick, at: 0)
                }
                guard let self, !Task.isCancelled, self.youTubeID == id else { return }
                self.youTubeNext = YouTubeWatchNext(autoplay: next.autoplay,
                                                    related: YouTubeBlockedChannels.shared.filtered(next.related))
                AppLogger.youtube.info("Up Next: \(next.related.count, privacy: .public) related, autoplay \(next.autoplay != nil ? "named" : "none", privacy: .public)")
            } catch {
                guard let self, !Task.isCancelled, self.youTubeID == id else { return }
                // Asked again the next time the window looks (a different video, or a retry).
                self.youTubeNextFor = nil
                AppLogger.youtube.error("Up Next failed: \(error.localizedDescription) (\(error.logCode, privacy: .public))")
            }
        }
        youTubeNextTask = task
        await task.value
    }

    /// Drops hidden channels from the list already loaded (one was just hidden).
    func refilterYouTubeNext() {
        guard let next = youTubeNext else { return }
        youTubeNext = YouTubeWatchNext(autoplay: next.autoplay, related: YouTubeBlockedChannels.shared.filtered(next.related))
        if let up = youTubeUpNext, youTubeAutoplayCountdown != nil, YouTubeBlockedChannels.shared.isBlocked(up) {
            cancelYouTubeAutoplay()
        }
    }

    /// The video ended (`noticeEndIfReached`): starts the countdown to Up Next.
    func youTubeVideoEnded() {
        guard youTubeID != nil, !isYouTubeLive, YouTubeAutoplay.isEnabled, youTubeAutoplayTask == nil,
              let up = youTubeUpNext, !YouTubeBlockedChannels.shared.isBlocked(up) else { return }
        youTubeAutoplayCountdown = YouTubeAutoplay.countdownSeconds
        let identity = video.identity
        youTubeAutoplayTask = Task { [weak self] in
            while let self, !Task.isCancelled, let left = self.youTubeAutoplayCountdown, left > 0 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, self.video.identity == identity else { return }
                self.youTubeAutoplayCountdown = left - 1
            }
            guard let self, !Task.isCancelled, self.video.identity == identity else { return }
            self.youTubeAutoplayCountdown = nil
            self.youTubeAutoplayTask = nil
            if let up = self.youTubeUpNext { self.playYouTubeVideo(up) }
        }
    }

    /// Calls off the countdown and takes the card away.
    func cancelYouTubeAutoplay() {
        youTubeAutoplayTask?.cancel()
        youTubeAutoplayTask = nil
        youTubeAutoplayCountdown = nil
    }

    /// The strip's next button, past the window's own list: plays Up Next.
    func playYouTubeUpNext() {
        guard let up = youTubeUpNext else { return }
        playYouTubeVideo(up)
    }

    /// Resolves `summary` and switches this window to it, keeping what was
    /// played before it as the window's list so Previous returns to it.
    func playYouTubeVideo(_ summary: YouTubeVideoSummary) {
        cancelYouTubeAutoplay()
        guard !youTubeIsOpeningNext else { return }
        youTubeIsOpeningNext = true
        youTubePlayTask?.cancel()
        youTubePlayTask = Task { [weak self] in
            defer { self?.youTubeIsOpeningNext = false }
            do {
                let resolution = try await YouTubeResolver.resolve(summary.id)
                guard let self, !Task.isCancelled else { return }
                var recorded = summary
                if let title = resolution.video.title { recorded.title = title }
                if recorded.lengthSeconds == nil { recorded.lengthSeconds = resolution.video.duration }
                YouTubeHistory.shared.record(recorded)
                YouTubeWatchHistory.shared.noteOpening(recorded)
                let start = resolution.isLive ? nil : await YouTubeWatchHistory.shared.resumePosition(for: summary.id)
                guard !Task.isCancelled else { return }
                // What was watched stays behind it; anything ahead of it (after Previous) is replaced.
                let kept = galleryVideos.indices.contains(currentIndex) ? Array(galleryVideos[...currentIndex]) : []
                galleryVideos = kept + [resolution.video]
                currentIndex = galleryVideos.count - 1
                hasMorePages = false
                switchToVideo(resolution.video)
                if let start { resumeAtLibraryPosition(start) }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.showQualityNotice(error.localizedDescription)
            }
        }
    }
}

#endif
