/*
 Hypnos - what the video window does differently for a YouTube video
 (sideload builds only: `HYPNOS_YOUTUBE`)

 Four things, everything else is the ordinary stream path:

 - **Expired streams.** A restored window carries a YouTube HLS URL that
   expires after ~6 h, or a loopback master from an earlier launch. `start()`
   resolves the video again before the renderer probes it, so a stale URL
   never reaches the probe (which would route it to WebKit).
 - **Renditions.** The master is read for the sizes the video has
   (`YouTubeRenditions`), which the Quality menu lists. A chosen one plays a
   copy of the master holding only it, from the start when the saved
   preference names one (the renderer waits for the copy), or swapped in at
   the playhead when picked; Auto plays the whole master, or a copy of it
   without the SDR variants when the video is HDR and the device shows it.
 - **Surround.** The video starts at once in YouTube's stereo. Meanwhile
   `YouTubeSurround` finds its 5.1 track, which YouTube holds back until its
   pre-roll ad's time has passed (5-20 s); then the track is spliced into the
   master (`YouTubeManifestComposer`) and swapped in at the playhead, the
   way a quality change is. If the spliced master won't open (the probe says
   undecodable, or the native player fails), the window reopens the video
   with stereo at the playhead rather than falling back to WebKit.
 - **SponsorBlock auto-skip** (`MediaSegmentSkipper.autoSkip`), announced by
   the undo button under the window.
 */

#if HYPNOS_YOUTUBE

import DebugTrace
import Foundation
import RAVEMedia
import RAVEMediaCore

extension VideoWindowModel {
    var youTubeID: YouTubeVideoID? { YouTubeVideoID(videoIdentity: video.identity) }

    /// A live broadcast: no length, no resume, no SponsorBlock, no history.
    var isYouTubeLive: Bool { youTubeID.map(YouTubeLiveStreams.contains) ?? false }

    /// Called by `start()`; true when it has taken over resolving the
    /// renderer (a stream to resolve again, or a rendition to cut first).
    func prepareYouTubeStream() -> Bool {
        guard let id = youTubeID else { return false }
        if YouTubeResolver.needsRefresh(video.streamURL) {
            reopenYouTube(id, reason: "the stream URL expired")
            return true
        }
        // A restored window's live manifest: this launch never saw the video
        // resolved, so it doesn't know it is live (no length, no history).
        if YouTubeLiveStreams.isLiveManifest(video.streamURL), !YouTubeLiveStreams.contains(id) {
            reopenYouTube(id, reason: "a restored live stream")
            return true
        }
        // A copy cut earlier this launch (a popped-out window): its master.
        let master = YouTubeRenditions.source(of: video.streamURL) ?? video.streamURL
        // Read the master before resolving playback so an explicit quality
        // or the HDR variants can be selected before the first player opens.
        readYouTubeRenditions(master: master, resolvesRenderer: true)
        return true
    }

    /// True when the window is replaying its rendition without HDR: the
    /// native player failed on the HDR cut, which then stays off on this OS.
    /// Never falls through to WebKit for that, which plays the same cut in
    /// SDR and reports its picture late.
    func dropYouTubeHDR(reason: String) -> Bool {
        guard youTubeID != nil, let master = youTubeMaster,
              YouTubeRenditions.offersHDR(master.text) else { return false }
        AppLogger.youtube.info("Playing SDR instead: \(reason, privacy: .public)")
        YouTubeRenditions.noteHDRRefused()
        youTubeRenditions = YouTubeRenditions.parse(master: master.text, preferringHDR: false)
        youTubeSwapTask?.cancel()
        youTubeSwapTask = Task { [weak self] in
            await self?.playChosenYouTubeRendition(swapping: true)
            self?.resolvePlaybackRenderer()
        }
        return true
    }

    /// True when the window is reopening the video without surround.
    func dropYouTubeSurround(reason: String) -> Bool {
        guard let id = youTubeID, YouTubeResolver.isSurroundStream(video.streamURL) else { return false }
        youTubeSurroundRefused = true
        reopenYouTube(id, reason: reason)
        return true
    }

    /// True when the window is reopening the video from YouTube's own master
    /// because the master composed from the player answer's files wouldn't
    /// play. Once: a master that fails too goes on to the next fallback.
    func dropYouTubeDirectFormats(reason: String) -> Bool {
        guard let id = youTubeID, !youTubeDirectRefused, YouTubeAdaptiveStreams.isDirect(video.streamURL) else { return false }
        youTubeDirectRefused = true
        reopenYouTube(id, reason: reason)
        return true
    }

    /// How long after its master was read a stream counts as possibly
    /// retired, so that a player failing on it resolves the video again.
    /// Shorter than any lifetime seen (a 404 seven minutes in), longer than
    /// a fresh stream's own failures take to show (HDR, surround: seconds),
    /// so those still reach their own fallbacks.
    private static let youTubeStreamGrace: TimeInterval = 30

    /// True when the window is resolving the video again because a player
    /// failed on a stream read more than `youTubeStreamGrace` ago. YouTube
    /// retires the variant playlists behind a master long before the
    /// master's own `expire` (a headset asleep for a while, or just minutes
    /// of playing): the player already running keeps what it fetched and
    /// plays on, but any new one (AI 3D, a retry, a wake) gets 404 for every
    /// variant, and WebKit fails on the same URLs. The new stream plays from
    /// the playhead in the mode the window is in (AI 3D stays on).
    func recoverYouTubeStream(reason: String) -> Bool {
        guard youTubeID != nil, let readAt = youTubeStreamReadAt,
              Date().timeIntervalSince(readAt) > Self.youTubeStreamGrace else { return false }
        return refreshYouTubeStream(reason: reason)
    }

    /// Resolves the video again and plays the new stream from the playhead;
    /// false when this isn't a YouTube video.
    func refreshYouTubeStream(reason: String) -> Bool {
        guard let id = youTubeID else { return false }
        // Until the new master is read, a failure is not this one again.
        youTubeStreamReadAt = nil
        reopenYouTube(id, reason: reason)
        return true
    }

    /// One wait this long is a hung stream, not a slow network (device,
    /// 2026-12-17: a YouTube video sat buffering for minutes, seeking back
    /// did nothing, and switching to 720p woke it). The ordinary stall
    /// monitor only counts repeated short stalls and does nothing at all
    /// under a chosen quality, so a variant whose segment request never
    /// answers waited for good. First the stream is resolved again at the
    /// playhead (new URLs, a new player item); if it hangs again within
    /// two minutes the picture also drops a step, as the 720p switch did.
    static let youTubeHangAfter: TimeInterval = 12

    func checkForHungYouTubeStream(waitingSince: Date) {
        guard youTubeID != nil, !isYouTubeLive, !isPaused, !isChangingQuality, playbackFailure == nil,
              playbackRenderer != .resolving, !isScrubbing,
              Date().timeIntervalSince(waitingSince) >= Self.youTubeHangAfter else { return }
        let now = Date()
        youTubeHangRecoveries.removeAll { now.timeIntervalSince($0) > 120 }
        let repeated = !youTubeHangRecoveries.isEmpty
        guard youTubeHangRecoveries.count < 3 else { return }
        youTubeHangRecoveries.append(now)
        let waited = Int(now.timeIntervalSince(waitingSince))
        AppLogger.youtube.error("YouTube stream hung for \(waited, privacy: .public) s at \(self.currentTime, format: .fixed(precision: 1), privacy: .public) s; resolving again\(repeated ? " at a lower quality" : "", privacy: .public)")
        if repeated {
            // Settle on a lower rung than the one that hung, whatever was chosen.
            let current = youTubeAutoServedHeight ?? youTubeChosenHeight ?? youTubeRenditions.first?.height ?? 0
            if let lower = youTubeRenditions.first(where: { $0.height < current }) {
                youTubeChosenHeight = lower.height
                showQualityNotice("Quality lowered to \(YouTubeRendition.badge(lower.height)) to keep playing")
            }
        }
        // Reset the buffering timer before reopening so the new stream gets a full
        // `youTubeHangAfter` window instead of firing again 1 s later on the old `waitingSince`.
        noteBuffering(false)
        _ = refreshYouTubeStream(reason: "the stream hung while buffering")
    }

    private func reopenYouTube(_ id: YouTubeVideoID, reason: String) {
        AppLogger.youtube.info("Resolving the video again: \(reason, privacy: .public)")
        noteBuffering(false)
        playbackRenderer = .resolving
        youTubeRefreshTask?.cancel()
        youTubeRefreshTask = Task { [weak self] in
            do {
                let resolution = try await YouTubeResolver.resolve(id, direct: !(self?.youTubeDirectRefused ?? false))
                guard let self, !Task.isCancelled, self.youTubeID == id else { return }
                if self.currentTime > 1, !self.isYouTubeLive {
                    self.carryPositionToNextRenderer(reason: "YouTube stream reopened")
                }
                self.youTubeMaster = nil
                self.readYouTubeRenditions(master: resolution.video.streamURL, resolvesRenderer: true)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.reportPlaybackFailure(error.localizedDescription)
            }
        }
    }

    /// Reads the renditions `master` offers, settles the choice on one the
    /// video has, and plays it. With `resolvesRenderer` the renderer was
    /// held for this and is resolved after; otherwise a change of stream is
    /// a swap at the playhead.
    private func readYouTubeRenditions(master: URL, resolvesRenderer: Bool) {
        youTubeRenditionTask?.cancel()
        youTubeRenditionTask = Task { [weak self] in
            let text = await YouTubeRenditions.playlistText(at: master)
            guard let self, !Task.isCancelled else { return }
            if text != nil { self.youTubeStreamReadAt = Date() }
            let renditions = text.map { YouTubeRenditions.parse(master: $0) } ?? []
            if let text, !renditions.isEmpty {
                self.youTubeMaster = (master, text)
                self.youTubeRenditions = renditions
                let maximumHeight = self.youTubeAI3DMaximumHeight
                if let chosen = self.youTubeChosenHeight {
                    // Honor an explicit quality choice, bounded by AI 3D's
                    // 1080p ceiling unless lifted for this video.
                    let limit = min(chosen, maximumHeight ?? chosen)
                    self.youTubeChosenHeight = renditions.first { $0.height <= limit }?.height ?? renditions.last?.height
                } else {
                    // Keep the ladder in Auto so AVPlayer can adapt to
                    // delivery speed within the AI 3D resolution ceiling.
                    self.youTubeAutoHeight = maximumHeight.flatMap { limit in
                        renditions.first { $0.height <= limit }?.height
                    }
                    // Auto starts at the best rendition allowed (kept lower if a
                    // stall already stepped it down for this video).
                    let limit = maximumHeight ?? .max
                    self.youTubeAutoServedHeight = self.youTubeAutoServedHeight
                        .flatMap { held in renditions.first { $0.height <= min(held, limit) }?.height }
                        ?? renditions.first { $0.height <= limit }?.height
                }
                AppLogger.youtube.info("Renditions: \(renditions.map(\.title).joined(separator: ", "), privacy: .public); playing \(self.youTubeChosenHeight.map { "\($0)p" } ?? "Auto", privacy: .public)\(YouTubeRenditions.offersHDR(text) ? " in HDR" : "", privacy: .public)")
            } else {
                // Not a master (the backend's stream): nothing to choose.
                self.youTubeMaster = nil
                self.youTubeRenditions = []
                if self.video.streamURL != master { self.video.streamURL = master }
            }
            self.updatePictureResolutionCap()
            await self.playChosenYouTubeRendition(swapping: !resolvesRenderer)
            if resolvesRenderer, !Task.isCancelled { self.resolvePlaybackRenderer() }
            if !Task.isCancelled { self.loadSharedFields() }
            if !Task.isCancelled { self.startYouTubeSurround() }
        }
    }

    /// Finds the video's 5.1 track and, once YouTube lets it play, swaps the
    /// master with it spliced in at the playhead. Only from YouTube's own
    /// master, not one already spliced or the backend's stream.
    private func startYouTubeSurround() {
        // From YouTube's own master, or one composed from the video's files
        // (`YouTubeAdaptiveStreams`): not one already spliced, or the backend's.
        guard YouTubeSurround.isEnabled, !youTubeSurroundRefused, let id = youTubeID, !isYouTubeLive,
              let master = youTubeMaster,
              master.url.host != "127.0.0.1" || YouTubeAdaptiveStreams.isComposed(master.url) else { return }
        let keepsDubs = YouTubeAdaptiveStreams.isComposed(master.url)
        youTubeSurroundTask?.cancel()
        youTubeSurroundTask = Task { [weak self] in
            defer { if !Task.isCancelled { self?.youTubeSurroundTask = nil } }
            guard let surround = await YouTubeSurround.audio(for: id),
                  let composed = YouTubeManifestComposer.compose(master: master.text, surround: surround, keepingAlternates: keepsDubs),
                  let url = await LoopbackPlaylistServer.shared.publish(composed) else { return }
            guard let self, !Task.isCancelled, self.youTubeID == id, self.youTubeMaster?.url == master.url,
                  !self.youTubeSurroundRefused else { return }
            AppLogger.youtube.info("Switching to \(surround.channels, privacy: .public)-channel \(surround.codecs, privacy: .public) at \(self.currentTime, format: .fixed(precision: 1), privacy: .public) s")
            if keepsDubs { YouTubeAdaptiveStreams.noteDerived(url, from: master.url) }
            self.youTubeMaster = (url, composed)
            await self.playChosenYouTubeRendition(swapping: true)
        }
    }

    /// Points the window at the chosen rendition's copy of the master, or
    /// a copy with all resolutions for Auto. Serve the master already read
    /// for the menu so the player can reuse it locally. `swapping` keeps the
    /// playhead, as a quality change does.
    private func playChosenYouTubeRendition(swapping: Bool) async {
        guard let master = youTubeMaster else { return }
        var target = master.url
        let height = youTubeChosenHeight ?? youTubeAutoServedHeight
        let hdr = YouTubeRenditions.prefersHDR
        if height != nil || master.url.host != "127.0.0.1" ||
            YouTubeRenditions.offersHDR(master.text, preferringHDR: hdr) {
            if let copy = await YouTubeRenditions.publish(master.text, from: master.url, keepingHeight: height,
                                                          preferringHDR: hdr) {
                target = copy
            } else {
                AppLogger.youtube.error("Couldn't serve the YouTube master on loopback; playing the source master")
            }
        }
        guard !Task.isCancelled, target != video.streamURL, youTubeMaster?.url == master.url,
              height == (youTubeChosenHeight ?? youTubeAutoServedHeight) else { return }
        // A live stream rejoins at its live edge: its clock starts over with
        // each master, so there is no playhead to carry.
        if swapping, currentTime > 1, !isYouTubeLive {
            carryPositionToNextRenderer(reason: "YouTube quality change")
        }
        stallMonitor.noteStepped(at: .now)
        video.streamURL = target
    }

    // MARK: Compute Assist

    /// Builds the `vergence` `MediaInfo` and ephemeral upstream stream URL for
    /// this YouTube video. Returns nil for live streams, videos without a known
    /// duration, or when no non-loopback upstream URL is available yet.
    func youTubeAnalysisPayload() -> AnalysisCoordinator.Payload? {
        guard let id = youTubeID, !isYouTubeLive else { return nil }
        let totalDuration = (video.duration ?? 0) > 0 ? video.duration! : duration
        guard totalDuration > 0 else { return nil }
        let preferredHeight = youTubeChosenHeight ?? youTubeAutoHeight

        let streamURL: URL
        let width: Int
        let height: Int
        let fps: Double
        let codec: String

        if let master = youTubeMaster,
           let variant = YouTubeAdaptiveStreams.analysisVariant(for: master.url, preferredHeight: preferredHeight)
               ?? YouTubeRenditions.analysisVariant(in: master.text, preferredHeight: preferredHeight) {
            streamURL = variant.url
            width = variant.width
            height = variant.height
            fps = variant.framesPerSecond
            codec = variant.codec
        } else if let scheme = video.streamURL.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  video.streamURL.host != "127.0.0.1", video.streamURL.host != "localhost",
                  let size = pictureSize, size.width > 0, size.height > 0 {
            streamURL = video.streamURL
            width = Int(size.width.rounded())
            height = Int(size.height.rounded())
            fps = pictureFrameRate ?? 30
            codec = ""
        } else {
            return nil
        }

        guard width > 0, height > 0, width % 4 == 0, height % 4 == 0 else { return nil }
        let rate = fps > 0 ? fps : 30
        let rational: (Int, Int) = [(24000, 1001), (30000, 1001), (60000, 1001), (48000, 1001), (120000, 1001)]
            .first { abs(rate - Double($0.0) / Double($0.1)) < 0.005 }
            ?? (abs(rate - rate.rounded()) < 0.005 && rate >= 1
                ? (Int(rate.rounded()), 1)
                : (max(Int((rate * 1000).rounded()), 1), 1000))
        let media: [String: any Sendable] = [
            "durationSeconds": totalDuration,
            "frameRate": ["num": rational.0, "den": rational.1],
            "width": width,
            "height": height,
            "codec": codec,
            "stereo": "mono",
            "identity": "\(id.rawValue):\(width)x\(height)@\(rational.0)/\(rational.1)",
        ]
        return AnalysisCoordinator.Payload(
            media: media,
            stream: ["url": streamURL.absoluteString]
        )
    }

    // MARK: Quality

    /// The frame rate the master states for the rendition a `size` picture
    /// belongs to; nil when it states none or the master isn't read.
    func youTubeRenditionFrameRate(forPicture size: CGSize) -> Double? {
        guard youTubeID != nil, !youTubeRenditions.isEmpty else { return nil }
        let height = YouTubeRenditions.sizeClass(width: Int(size.width), height: Int(size.height))
        return youTubeRenditions.first { $0.height == height }?.framesPerSecond.map(VideoPictureFormat.snapped)
    }

    /// The size playing under Auto, as the menu names it ("1080p").
    private var youTubePlayingHeight: Int? {
        if let size = pictureSize {
            return YouTubeRenditions.sizeClass(width: Int(size.width), height: Int(size.height))
        }
        return nil
    }

    /// What the quality control reads: the rendition chosen, or Auto and
    /// what it plays ("Auto · 1080p").
    var youTubeQualityLabel: String {
        if let height = youTubeChosenHeight { return YouTubeRendition.badge(height) }
        return "Auto" + (youTubePlayingHeight.map { " · \(YouTubeRendition.badge($0))" } ?? "")
    }

    /// The same, short, for the bar's badge: what is playing ("1080p", "4K").
    var youTubeQualityBadge: String {
        if let height = youTubeChosenHeight ?? youTubePlayingHeight { return YouTubeRendition.badge(height) }
        return "Auto"
    }

    /// The viewer picked a rendition (nil: Auto): remembered for every
    /// YouTube video (the nearest level at or below it), and played now,
    /// swapped in at the playhead.
    func setYouTubeQuality(height: Int?) {
        let maximum = youTubeAI3DMaximumHeight
        let boundedHeight = height.map { min($0, maximum ?? $0) }
        let autoHeight = boundedHeight == nil
            ? maximum.flatMap { limit in youTubeRenditions.first { $0.height <= limit }?.height }
            : nil
        // The viewer's own pick is what's remembered, not AI 3D's bound.
        YouTubeQuality.preferred = height.map(YouTubeQuality.level(height:)) ?? .auto
        guard boundedHeight != youTubeChosenHeight || autoHeight != youTubeAutoHeight else { return }
        youTubeChosenHeight = boundedHeight
        youTubeAutoHeight = autoHeight
        // Auto starts again from the best rendition allowed.
        youTubeAutoServedHeight = boundedHeight == nil
            ? youTubeRenditions.first { $0.height <= (maximum ?? .max) }?.height
            : nil
        dismissQualityNotice()
        AppLogger.youtube.info("Quality set to \(height.map { "\($0)p" } ?? "Auto", privacy: .public)")
        updatePictureResolutionCap()
        // Still reading the master: that applies the choice when it's done.
        guard youTubeMaster != nil else { return }
        youTubeSwapTask?.cancel()
        youTubeSwapTask = Task { [weak self] in
            await self?.playChosenYouTubeRendition(swapping: true)
        }
    }

    /// The tallest rendition AI 3D asks for, or nil for any.
    var youTubeAI3DMaximumHeight: Int? {
        pseudo3DEnabled && ai3DLimited ? AI3DLimits.maximumHeight : nil
    }

    /// Entering or leaving AI 3D, or lifting its limit: the rendition playing
    /// follows, keeping the viewer's own choice where the limit allows.
    func applyYouTubeAI3DLimit() {
        guard youTubeID != nil, youTubeMaster != nil else { return }
        let maximum = youTubeAI3DMaximumHeight
        let before = (youTubeChosenHeight, youTubeAutoServedHeight)
        if let wanted = YouTubeQuality.preferred.height {
            let limit = min(wanted, maximum ?? wanted)
            youTubeChosenHeight = youTubeRenditions.first { $0.height <= limit }?.height ?? youTubeRenditions.last?.height
            youTubeAutoHeight = nil
            youTubeAutoServedHeight = nil
        } else {
            youTubeChosenHeight = nil
            youTubeAutoHeight = maximum.flatMap { limit in youTubeRenditions.first { $0.height <= limit }?.height }
            youTubeAutoServedHeight = youTubeRenditions.first { $0.height <= (maximum ?? .max) }?.height
        }
        updatePictureResolutionCap()
        guard before != (youTubeChosenHeight, youTubeAutoServedHeight) else { return }
        youTubeSwapTask?.cancel()
        youTubeSwapTask = Task { [weak self] in await self?.playChosenYouTubeRendition(swapping: true) }
    }

    /// Under Auto the stream kept stalling (or never started) at the served
    /// rendition: serve the next one down, at the playhead.
    func stepDownYouTubeAuto(reason: String) {
        guard youTubeID != nil, youTubeChosenHeight == nil, youTubeMaster != nil, !isChangingQuality else { return }
        let current = youTubeAutoServedHeight ?? youTubeRenditions.first?.height ?? 0
        stallMonitor.noteStepped(at: .now)
        guard let next = youTubeRenditions.first(where: { $0.height < current }) else {
            AppLogger.youtube.info("Auto quality: stream \(reason, privacy: .public) at \(current, privacy: .public)p; nothing lower to try")
            showQualityNotice("Still buffering at the lowest quality")
            return
        }
        AppLogger.youtube.info("Auto quality: stream \(reason, privacy: .public) at \(current, privacy: .public)p; stepping down to \(next.height, privacy: .public)p")
        youTubeAutoServedHeight = next.height
        showQualityNotice("Quality lowered to \(YouTubeRendition.badge(next.height)) to keep playing")
        youTubeSwapTask?.cancel()
        youTubeSwapTask = Task { [weak self] in await self?.playChosenYouTubeRendition(swapping: true) }
    }

    /// 3D can't keep up with a YouTube picture `pictureHeight` high: under
    /// Auto, cap it at 1080p (1440p still dropped frames on a Vision Pro).
    /// False when it didn't step, and the window gives its advice instead.
    func stepYouTubeDownFor3D(pictureHeight: Int) -> Bool {
        guard youTubeID != nil, youTubeChosenHeight == nil else { return false }
        let current = youTubeAutoHeight ?? (pictureHeight > 0 ? pictureHeight : 2160)
        guard current > 1080 else { return false }
        let next = 1080
        AppLogger.youtube.info("3D couldn't keep up at \(current, privacy: .public) lines; capping at \(next, privacy: .public)p")
        youTubeAutoHeight = next
        if let served = youTubeRenditions.first(where: { $0.height <= next })?.height, served != youTubeAutoServedHeight {
            youTubeAutoServedHeight = served
            youTubeSwapTask?.cancel()
            youTubeSwapTask = Task { [weak self] in await self?.playChosenYouTubeRendition(swapping: true) }
        }
        updatePictureResolutionCap()
        showQualityNotice("Quality lowered to \(next)p so 3D plays smoothly")
        return true
    }

    /// Skips an auto-skip SponsorBlock segment the playhead just entered;
    /// the undo button under the window says so.
    func autoSkipYouTubeSegmentIfNeeded() {
        segmentSkipper.noteVideoDuration(duration)
        guard youTubeID != nil, !isYouTubeLive, !isScrubbing,
              let hit = segmentSkipper.autoSkip(at: currentTime) else { return }
        skip(hit.segment, name: hit.label)
    }

    /// Thumbs up or down on the segment just skipped (or just undone). A
    /// downvote also undoes a skip still on screen, so the viewer lands back
    /// where it left and can watch what was cut; pressing the same thumb
    /// again takes the vote back.
    func rateSkippedSegment(up: Bool) {
        let skipper = segmentSkipper
        guard let segmentID = skipper.undo?.segmentID ?? skipper.feedback?.segmentID else { return }
        let previous = skipper.votes[segmentID]
        let type = skipper.castVote(up: up, for: segmentID)
        Task { [weak self] in
            do {
                try await SponsorBlock.vote(segmentID: segmentID, type: type)
            } catch {
                self?.segmentSkipper.restoreVote(previous, for: segmentID)
                self?.showQualityNotice(error.localizedDescription)
            }
        }
        if !up, type == 0, skipper.undo != nil { undoSkip() }
    }
}

#endif
