/*
 Hypnos - Video Window: streaming quality for Library titles

 The window plays a Jellyfin title at the level `qualityPreference` asks
 for. Picking another level swaps the stream at the playhead, the same way a
 renewed play session does (`video.streamURL` changes, the position is
 carried). With `auto`, `StreamStallMonitor` watches the player's buffering
 and steps the stream down a level when it can't keep up, and the ornament
 says so (`qualityNotice`). `original` never steps.
 */

import CoreGraphics
import DebugTrace
import Foundation
import RAVEMedia

extension VideoWindowModel {
    /// The title is a server stream whose quality can change: a Library
    /// title, not a download playing from the device.
    var offersQualityChoice: Bool {
        libraryItemId != nil && !video.streamURL.isFileURL
    }

    /// The capped level now playing; nil is the original.
    var streamLevel: LibraryStreamQuality? {
        LibraryStreamQuality.level(ofStream: video.streamURL)
    }

    /// The levels the Quality menu lists for this title: none above its own
    /// picture, none its own bitrate is already under
    /// (`LibraryStreamQuality.offered`). Every level until the server says.
    var offeredQualities: [LibraryStreamQuality] {
        LibraryStreamQuality.offered(sourceBitrate: librarySourceVideoBitrate)
    }

    /// The title's own video bitrate (the file's, where the server says no more).
    var librarySourceVideoBitrate: Int? { librarySource?.videoBitrate ?? librarySource?.bitrate }

    /// The choice the menu checks: the preference, or the original when the
    /// preference is a level this title doesn't offer, since it then plays
    /// the original (a "4K" preference on a 1080p film).
    var checkedQuality: LibraryStreamQuality {
        offeredQualities.contains(qualityPreference) ? qualityPreference : .original
    }

    /// What is playing, short: the capped level ("10 Mbps"), else the
    /// original's own picture ("1080p"), else the choice.
    private var playingQualityShortTitle: String {
        if let level = streamLevel { return level.shortTitle }
        if let picture = librarySource?.classLabel { return picture }
        return checkedQuality.shortTitle
    }

    /// What the quality control reads: the choice, and what plays under it
    /// ("Auto · 10 Mbps", "Original · 1080p").
    var qualityLabel: String {
        switch checkedQuality {
        case .auto, .original: "\(checkedQuality.shortTitle) · \(playingQualityShortTitle)"
        default: checkedQuality.title
        }
    }

    /// The bar's badge: what is playing ("10 Mbps", "1080p", "4K").
    var qualityBadge: String { playingQualityShortTitle }

    /// The title's own picture for the menu's Auto and Original rows.
    var librarySourceLabel: String? { librarySource?.classLabel }

    /// Asks the server for this title's own picture, once per title.
    func loadLibrarySource() async {
        guard offersQualityChoice, let itemId = libraryItemId else {
            librarySourceItemId = nil
            if librarySource != nil { librarySource = nil }
            return
        }
        guard itemId != librarySourceItemId else { return }
        librarySourceItemId = itemId
        librarySource = nil
        guard let library = LibraryService.current(),
              let picture = await library.sourcePicture(itemId: itemId),
              libraryItemId == itemId else { return }
        librarySource = picture
        defer { noteSoundAtOpen() }
        // Already in AI 3D (a restored window, a carried episode): now that
        // the size is known, a title over the limit moves to the 1080p stream.
        defer { applyAI3DLibraryPicture() }
        sourceBitrate = (itemId, picture.videoBitrate ?? picture.bitrate)
        AppLogger.videoWindow.info("Source picture \(picture.width ?? 0, privacy: .public)×\(picture.height ?? 0, privacy: .public), \((picture.bitrate ?? 0) / 1000, privacy: .public) kbps; offering \(self.offeredQualities.map(\.rawValue).joined(separator: ", "), privacy: .public)")
    }

    /// The viewer picked `quality`: remember it for every title, and swap
    /// this one's stream if it changes what plays.
    func setQuality(_ quality: LibraryStreamQuality) {
        guard quality != qualityPreference || isChangingQuality else { return }
        qualityPreference = quality
        LibraryStreamQuality.preferred = quality
        dismissQualityNotice()
        let target: LibraryStreamQuality? = quality.videoBitrate == nil ? nil : quality
        // AI 3D keeps its 1080p picture whatever level is picked.
        let forAI3D = shouldUsePseudo3D && ai3DLimited && ai3DPictureExceedsLimit
        ai3DAutoCappedLibrary = forAI3D
        guard target != streamLevel else { return }
        switchStream(to: target, reason: "chosen", forAI3D: forAI3D)
    }

    // MARK: Buffering

    /// A playback report's waiting state. Reports only arrive on a change of
    /// state or while time advances, so a stall is polled once a second
    /// until it ends.
    func noteBuffering(_ waiting: Bool) {
        let effective = waiting && !isPaused
        guard effective != isBuffering else { return }
        isBuffering = effective
        evaluateStall()
        stallPollTask?.cancel()
        stuckPlayerWatch.reset()
        guard effective else { return }
        let waitingSince = Date()
        stallPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.isBuffering, !self.isPaused else { return }
                self.evaluateStall()
                self.checkForStuckPlayer()
                #if HYPNOS_YOUTUBE
                self.checkForHungYouTubeStream(waitingSince: waitingSince)
                #endif
            }
        }
    }

    private var adaptsQuality: Bool {
        qualityPreference == .auto && offersQualityChoice && !isChangingQuality
            && playbackFailure == nil && !isPaused
    }

    private func evaluateStall() {
        guard !isPaused else { return }
        #if HYPNOS_YOUTUBE
        if youTubeID != nil {
            // YouTube's Auto serves one rendition and steps down on stalls.
            guard youTubeChosenHeight == nil, !isChangingQuality, playbackFailure == nil else { return }
            if stallMonitor.update(waiting: isBuffering, at: .now) { stepDownYouTubeAuto(reason: "kept stalling") }
            return
        }
        #endif
        guard adaptsQuality else { return }
        if stallMonitor.update(waiting: isBuffering, at: .now) {
            stepDownQuality(reason: "kept stalling")
        }
    }

    /// A first frame should show within `StreamStallMonitor.startupTimeout`;
    /// under Auto a stream that hasn't started by then steps down.
    func armStartupQualityWatch() {
        startupQualityTask?.cancel()
        #if HYPNOS_YOUTUBE
        let youTube = youTubeID != nil
        #else
        let youTube = false
        #endif
        guard offersQualityChoice || youTube else { return }
        startupQualityTask = Task { [weak self] in
            let timeout = StreamStallMonitor.startupTimeout(transcoding: self?.streamLevel != nil)
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled, let self, !self.hasPresentedVideo, !self.isPaused else { return }
            #if HYPNOS_YOUTUBE
            if self.youTubeID != nil {
                // The master is read a moment after the window opens; step only once it is.
                if self.youTubeChosenHeight == nil, self.youTubeMaster != nil { self.stepDownYouTubeAuto(reason: "didn't start") }
                return
            }
            #endif
            guard self.adaptsQuality else { return }
            self.stepDownQuality(reason: "didn't start")
        }
    }

    private func stepDownQuality(reason: String) {
        guard let itemId = libraryItemId, let library = LibraryService.current() else { return }
        isChangingQuality = true
        qualitySwitchTask?.cancel()
        qualitySwitchTask = Task { [weak self] in
            guard let self else { return }
            let bitrate: Int?
            if let known = self.sourceBitrate, known.itemId == itemId {
                bitrate = known.bitrate
            } else {
                bitrate = await library.sourceBitrate(itemId: itemId)
                self.sourceBitrate = (itemId, bitrate)
            }
            guard !Task.isCancelled, self.libraryItemId == itemId else { return }
            // What the link carries decides whether the sound gives way too.
            await library.measureLink()
            guard !Task.isCancelled, self.libraryItemId == itemId else { return }
            guard let next = LibraryStreamQuality.stepDown(from: self.streamLevel, sourceBitrate: bitrate,
                                                           linkBitrate: LinkThroughput.current,
                                                           soundBitrate: self.streamSoundBitrate) else {
                self.isChangingQuality = false
                self.stallMonitor.noteStepped(at: .now)
                AppLogger.videoWindow.info("Stream \(reason, privacy: .public) at the lowest quality; nothing lower to try")
                self.showQualityNotice(String(localized: "Still buffering at the lowest quality", comment: "Video window notice"))
                return
            }
            AppLogger.videoWindow.info("Auto quality: stream \(reason, privacy: .public) at \(self.streamLevel?.rawValue ?? "original", privacy: .public); stepping down to \(next.rawValue, privacy: .public)")
            self.isChangingQuality = false
            // The same level again when only the sound is left to give way,
            // which the new stream's own notice says.
            if next != self.streamLevel {
                self.showQualityNotice(self.loweredNotice(next))
            }
            self.switchStream(to: next, reason: "auto")
        }
    }

    private func loweredNotice(_ level: LibraryStreamQuality) -> String {
        let notice = String(localized: "Quality lowered to \(level.title) to keep playing", comment: "Video window notice; the argument is a quality level such as 10 Mbps")
        guard let size = librarySource?.shrunkLabel(at: level) else { return notice }
        return notice + "\n" + String(localized: "The server may send a \(size) picture", comment: "Video window notice; the argument is a picture size such as 1080p")
    }

    /// What the sound of the stream playing costs, bits a second.
    private var streamSoundBitrate: Int? {
        let items = URLComponents(url: activeStreamURL, resolvingAgainstBaseURL: false)?.queryItems
        if let asked = items?.first(where: { $0.name == "AudioBitrate" })?.value.flatMap(Int.init) { return asked }
        return LibraryAudioPlanner.select(librarySource?.audio ?? [],
                                          index: libraryItemId.flatMap(chosenLibraryAudioStream))?.sentBitrate
    }

    // MARK: Sound

    /// The viewer picked a Sound format: remembered for every title, and this
    /// one's stream and object audio follow it.
    func setSoundPreference(_ preference: LibraryAudioPreference) {
        guard preference != soundPreference else { return }
        soundPreference = preference
        LibraryAudioPreference.preferred = preference
        dismissQualityNotice()
        soundReasonShown = nil
        stopObjectAudio()
        guard offersQualityChoice else { return }
        switchStream(to: streamLevel, reason: "sound")
    }

    /// Why the chosen Sound format isn't what this title plays, or nil.
    var soundReason: LibraryAudioPreferenceReason? {
        guard offersQualityChoice, let itemId = libraryItemId, let source = librarySource else { return nil }
        return LibrarySoundPlanner.reason(soundPreference, streams: source.audio,
                                          index: chosenLibraryAudioStream(itemId: itemId),
                                          hasObjectAudio: JellyfinLibrary.knownObjectAudio(itemID: itemId) == true)
    }

    /// Says once a title what its sound had to be made into for the link, or
    /// why the chosen format isn't what plays.
    private func noteSoundAtOpen() {
        guard soundReasonShown != libraryItemId,
              let text = LibrarySoundStep(stream: activeStreamURL)?.notice ?? soundReason?.localizedText else { return }
        soundReasonShown = libraryItemId
        showQualityNotice(text)
    }

    /// Replaces the stream with one at `level` (nil: the original), at the
    /// playhead.
    func switchStream(to level: LibraryStreamQuality?, reason: String, forAI3D: Bool = false) {
        guard let itemId = libraryItemId, let library = LibraryService.current() else { return }
        isChangingQuality = true
        soundPreference = .preferred
        qualitySwitchTask?.cancel()
        qualitySwitchTask = Task { [weak self] in
            defer { self?.isChangingQuality = false }
            do {
                // The picture cap AI 3D set stays through every change until it's left.
                let capsForAI3D = forAI3D || self?.ai3DAutoCappedLibrary == true
                let plan = try await library.streamPlan(
                    itemId: itemId, quality: level ?? .original, forAI3D: capsForAI3D,
                    audioStreamIndex: self?.chosenLibraryAudioStream(itemId: itemId),
                    hasObjectAudio: JellyfinLibrary.objectFilmsInVideoWindow
                        && JellyfinLibrary.knownObjectAudio(itemID: itemId) == true)
                guard !Task.isCancelled, let self, self.libraryItemId == itemId else { return }
                // Object audio starts or stops with the level and the link too.
                defer { self.refreshObjectAudio() }
                self.sourceBitrate = (itemId, plan.sourceBitrate)
                // A window on the server's reserve transcode (the file was
                // undecodable, or AI 3D needed AVFoundation) keeps the same
                // file URL in the plan; what changes is the reserve, which
                // now names the audio stream picked.
                let reserveChanged = self.usingTranscodedStream && plan.transcodeURL != nil
                    && plan.transcodeURL != self.video.transcodeStreamURL
                guard plan.streamURL != self.video.streamURL || reserveChanged else {
                    self.resumePendingPseudo3DEngage()
                    return
                }
                AppLogger.videoWindow.info("Switching to \(plan.quality?.rawValue ?? "original", privacy: .public) quality (\(reason, privacy: .public)) at \(self.currentTime, format: .fixed(precision: 2))s")
                self.carryPositionToNextRenderer(reason: "quality change")
                self.streamSwitchStart = self.currentTime
                self.stallMonitor.noteStepped(at: .now)
                // Direct play and HLS can resolve to different renderers.
                let needsRenderer = plan.streamURL.pathExtension != self.video.streamURL.pathExtension
                    || self.usingTranscodedStream || self.remuxedStreamURL != nil
                // The reserve transcode belongs to the stream it backs up.
                let keepsReserve = reserveChanged && plan.streamURL == self.video.streamURL
                self.usingTranscodedStream = keepsReserve
                let soundBefore = LibrarySoundStep(stream: self.video.streamURL)
                if let step = LibrarySoundStep(stream: plan.streamURL), step != soundBefore {
                    self.showQualityNotice([self.qualityNotice, step.notice].compactMap { $0 }.joined(separator: "\n"))
                }
                // A file repackaged on the device would otherwise go on playing.
                if plan.streamURL != self.video.streamURL { self.forgetRepackagedStream() }
                self.video.transcodeStreamURL = plan.transcodeURL
                self.video.streamURL = plan.streamURL
                self.noteStreamLevel(plan.quality, reason: reason, forAI3D: forAI3D)
                if needsRenderer {
                    self.resolvePlaybackRenderer()
                } else {
                    self.resumePendingPseudo3DEngage()
                    self.watchServerTranscode()
                }
                self.armStartupQualityWatchIfNoPicture()
            } catch {
                AppLogger.videoWindow.error("Quality change failed: \(error.localizedDescription) (\(error.logCode, privacy: .public))")
                self?.resumePendingPseudo3DEngage()
                self?.showQualityNotice(String(localized: "Couldn't change the quality", comment: "Video window notice"))
            }
        }
    }

    /// A switch made before the first frame gets its own startup window.
    private func armStartupQualityWatchIfNoPicture() {
        if !hasPresentedVideo { armStartupQualityWatch() }
    }

    // MARK: 3D load

    /// A stereo picture (AI 3D or live 3D) just appeared: its first seconds
    /// include model loading and the first decode, so they don't count.
    func stereoPictureStarted() {
        stereoLoadStrikes = 0
        stereoLoadGraceUntil = .now.addingTimeInterval(5)
    }

    /// The stereo pump's report every couple of seconds. Three overloaded
    /// reports in a row (about 6 s of visible stutter) are acted on: live 3D
    /// of a packed picture above 1080p steps the stream to 1080p, under Auto;
    /// otherwise the viewer is told once what would help. AI 3D already works
    /// at 1080p (`AI3DLimits`), where the depth model, not the picture, is
    /// what's short, so a smaller stream would save nothing.
    func noteStereoPerformance(_ sample: StereoPerformance) {
        // The pump measures the source's own rate from its frame times; the
        // readout's, since the stereo picture has no other renderer to ask.
        if showsStereoPicture, sample.sourceFramesPerSecond > 0 {
            // With Smooth Motion the pump learns its spacing from the frames it
            // shows, in-between ones included, so it reads 47.952 for a 23.976
            // film. The readout wants the film's own rate (it doubles that
            // itself: "24 → 48"); only a source under the interpolator's
            // ceiling is ever doubled, so a rate above it is the doubled one.
            var rate = sample.sourceFramesPerSecond
            if smoothMotionDoubling, rate > InterpolatingFrameSource.maxSourceFrameRate { rate /= 2 }
            notePictureFrameRate(rate)
        }
        // Faster than 1× the pump measures against the video's 1× frame
        // rate (all real-time AI 3D shows then), so this holds at any speed.
        guard showsStereoPicture, !isPaused, !isScrubbing, !isChangingQuality,
              Date.now >= stereoLoadGraceUntil, sample.isOverloaded,
              !isRealtimeAI3DSharingWithConversion else {
            stereoLoadStrikes = 0
            return
        }
        stereoLoadStrikes = sample.recoveryExhausted ? 3 : stereoLoadStrikes + 1
        AppLogger.videoWindow.info("Stereo picture dropping frames: \(Int(sample.deliveredFraction * 100), privacy: .public)% of \(sample.sourceFramesPerSecond, format: .fixed(precision: 1), privacy: .public) fps shown (\(self.stereoLoadStrikes, privacy: .public)/3)")
        guard stereoLoadStrikes >= 3 else { return }
        stereoLoadStrikes = 0
        stereoLoadGraceUntil = .now.addingTimeInterval(20)

        if !shouldUsePseudo3D {
            #if HYPNOS_YOUTUBE
            if stepYouTubeDownFor3D(pictureHeight: sample.sourceHeight) { return }
            #endif
            // A picture of 1080p, never below: on a Vision Pro 1440p still
            // dropped frames in 3D, and below 1080p 3D isn't worth the picture.
            if offersQualityChoice, qualityPreference == .auto, !ai3DAutoCappedLibrary, pictureHeight(sample) > 1080 {
                let next = streamLevel.flatMap { ($0.videoBitrate ?? .max) <= 20_000_000 ? $0 : nil } ?? .mbps20
                AppLogger.videoWindow.info("3D couldn't keep up at \(self.streamLevel?.rawValue ?? "original", privacy: .public), \(sample.sourceHeight, privacy: .public) lines; asking for 1080p at \(next.rawValue, privacy: .public)")
                ai3DAutoCappedLibrary = true
                switchStream(to: next, reason: "3D couldn't keep up after buffering", forAI3D: true)
                showQualityNotice(String(localized: "Picture lowered to 1080p so 3D plays smoothly", comment: "Video window notice"))
                return
            }
        }
        guard stereoLoadAdvisedIdentity != video.identity else { return }
        stereoLoadAdvisedIdentity = video.identity
        let isAI3D = shouldUsePseudo3D
        var choosesQuality = offersQualityChoice
        #if HYPNOS_YOUTUBE
        if youTubeID != nil { choosesQuality = true }
        #endif
        let advice: String
        if isAI3D, ai3DFullResolution {
            advice = String(localized: "AI 3D can't keep up at full resolution. Turn off Full Resolution in the AI 3D menu.", comment: "Video window notice; Full Resolution is the name of a switch")
        } else if isAI3D, case .realtime = pseudo3DDepthMode {
            advice = String(localized: "AI 3D can't keep up with this video. Choose AI 3D (Pre-Processed) for smooth 3D.", comment: "Video window notice")
        } else if choosesQuality {
            advice = String(localized: "3D can't keep up with this video. Choose a lower quality for smooth playback.", comment: "Video window notice")
        } else {
            advice = String(localized: "3D can't keep up with this video's resolution.", comment: "Video window notice")
        }
        showQualityNotice(advice)
    }

    /// Real-time AI 3D while this video's own conversion runs: the two share
    /// the Neural Engine until the converted depth takes over, so dropped
    /// frames are expected and short-lived, and a lower quality wouldn't
    /// cure them.
    private var isRealtimeAI3DSharingWithConversion: Bool {
        guard shouldUsePseudo3D, case .realtime = pseudo3DDepthMode else { return false }
        return DepthConversionManager.shared.isProcessing(videoIdentity: video.identity)
    }

    /// The picture's height: as the pump measured it, else the file's own
    /// (unknown counts as 4K).
    private func pictureHeight(_ sample: StereoPerformance) -> Int {
        if sample.sourceHeight > 0 { return sample.sourceHeight }
        return librarySource?.height ?? 2160
    }

    // MARK: Notice

    func showQualityNotice(_ text: String) {
        qualityNotice = text
        qualityNoticeTask?.cancel()
        qualityNoticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.qualityNotice = nil
        }
    }

    func dismissQualityNotice() {
        qualityNoticeTask?.cancel()
        qualityNotice = nil
    }

    // MARK: Lifecycle

    /// A new title starts at the saved preference with a fresh watch.
    func resetStreamQualityState() {
        cancelStreamQualityTasks()
        qualityPreference = .preferred
        soundPreference = .preferred
        soundReasonShown = nil
        isChangingQuality = false
        isBuffering = false
        qualityNotice = nil
        stallMonitor = StreamStallMonitor()
        #if HYPNOS_YOUTUBE
        youTubeChosenHeight = YouTubeQuality.preferred.height
        youTubeRenditions = []
        youTubeMaster = nil
        youTubeAutoHeight = nil
        youTubeAutoServedHeight = nil
        youTubeSurroundTask?.cancel()
        youTubeSurroundTask = nil
        youTubeSurroundRefused = false
        youTubeDirectRefused = false
        #endif
        updatePictureResolutionCap()
    }

    /// The cap the players apply: under YouTube's Auto, the one 3D load
    /// set; else none (a chosen rendition is the only one the player gets).
    func updatePictureResolutionCap() {
        var cap = CGSize.zero
        #if HYPNOS_YOUTUBE
        if youTubeID != nil, youTubeChosenHeight == nil {
            cap = YouTubeQuality.maximumResolution(height: youTubeAutoHeight)
        }
        #endif
        if cap != maximumPictureResolution { maximumPictureResolution = cap }
    }

    func cancelStreamQualityTasks() {
        stallPollTask?.cancel()
        qualityNoticeTask?.cancel()
        qualitySwitchTask?.cancel()
        startupQualityTask?.cancel()
    }
}
