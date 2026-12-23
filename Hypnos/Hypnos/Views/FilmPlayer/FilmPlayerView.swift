/*
 Hypnos - film player window

 The film picture and Atmos object audio keep one RAVEFilm clock. Its
 transport uses RAVEUI's RAVEPlayerControls, just like general videos and
 Raven's converted browser video. Sound tuning uses a separate window on visionOS
 and a sheet elsewhere. Mute leaves saved gain levels intact.

 visionOS hangs a one-row control bar under the window, so the window is
 all picture; the bar and the window bar hide together while the film
 plays (tap the picture to bring them back). It offers realtime 3D. A compressed
 sample tap feeds RAVEMedia's clocked SampleBufferFrameSource; the original
 picture renderer stays primed while only its visible surface changes.
 Atmos transport, seeking and progress reporting stay with FilmPlayer.

 Subtitles (FilmSession.subtitles) draw over the 2D picture on its film
 clock. While the picture is stereo they are drawn into it instead, in front
 of its content (StereoSubtitleFeeder): SwiftUI over the stereo video plane
 never shows in front of it (measured on device), and the menus already fade
 the picture for the same reason.

 Switching between 2D and 3D never moves the playhead: both directions
 re-prime the picture at the position the toggle was pressed at.

 The Cinema button (Views/Cinema/Cinema.swift), pinned to the strip, opens
 an immersive space that centres the sound on the wearer's head (Room
 Sound), also moves the picture onto a big screen in it (Big Screen; the
 window then shows a card), or locks the sound to the head.

 iOS/macOS use the AirPods tracker for the listener; Recenter is beside the
 transport when tracking is active. tvOS keeps its PHASE stage and focusable
 controls. Head tracking recentres on resume on all three platforms.
 */

import CoreMedia
import DebugTrace
import RAVEFilm
import RAVEMedia
import RAVEUI
import simd
import SwiftUI

struct FilmPlayerView: View {
    static let windowID = HypnosSceneID.id("film-player")

    @Bindable private var session = FilmSession.shared
    /// Closes the player where it isn't a visionOS window (`dismissWindow`): the tvOS cover, the
    /// iPhone sheet, the Mac window.
    @Environment(\.dismiss) private var dismissPresentation
    private var player: FilmPlayer { session.player }
    /// Skip Intro / Skip Credits for the loaded Library title.
    @State private var skipper = MediaSegmentSkipper()
    /// iPhone and iPad: pinched out to cover the screen (`PictureFill`).
    @State private var fillsScreen = PictureFill.startsFilled
    /// Said for a few seconds when Auto lowers the object audio's quality for the connection.
    @State private var audioNotice: String?
    @State private var audioNoticeTask: Task<Void, Never>?
    @State private var lastAudioTier: FilmAudioGovernor.Tier?
    /// This view's claim on the shared player (`FilmSession.activePlayerView`).
    @State private var viewID = UUID()
    #if os(tvOS) || os(iOS)
    @State private var nowPlaying: FilmNowPlaying?
    #endif

    #if os(visionOS)
    @Environment(AppModel.self) private var appModel
    @Environment(\.scenePhase) private var scenePhase
    /// Optional, as every other view reads it: SwiftUI hands no scene
    /// delegate to some scenes, and a non-optional read is a fatal error at
    /// the window's first layout (opening Parasite in the film player,
    /// device, 2026-11-04).
    @Environment(SceneDelegate.self) private var sceneDelegate: SceneDelegate?
    @Environment(\.openImmersiveSpace) private var openImmersiveSpace
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace
    @DismissWindowProxy private var dismissWindow
    private var cinema: Cinema { .shared }
    @State private var stereoSource: SampleBufferFrameSource?
    /// The 3D picture has drawn its first frame (the flat picture is primed
    /// well before: its renderer, not the stereo engine, is what primes).
    @State private var stereoPictureShown = false
    /// The engine drawing the 3D picture, lent to Big Screen's screen.
    @State private var stereoEngine: Pseudo3DStereoEngine?
    /// This film's Smooth Motion choice in AI 3D; nil follows Settings → AI
    /// Features: the default, then Smart Activation by the film's frame rate.
    @State private var smoothMotionOverride: Bool?
    @State private var liveMVCFields: AnalysisTrackFieldProvider?
    /// Handed over at the start and filled as the coordinator answers, so the
    /// picture doesn't restart when the first fields arrive (`DeferredSharedFields`).
    @State private var liveMVCDeferred = DeferredSharedFields()
    private var stereoFields: SharedFieldProvider? {
        session.liveMVCAnalysisAvailable ? liveMVCDeferred : session.sharedFields
    }
    private var liveMVCRequestID: String? {
        guard stereoSource != nil, stereoLayout != nil, smoothMotion, session.liveMVCAnalysisAvailable else { return nil }
        return session.loadedItem?.id
    }
    private var smoothMotion: Bool { smoothMotionOverride ?? smartSmoothMotion ?? appModel.smoothMotion }
    /// The device power and strain conditions when this film opened.
    @State private var smartConditions = SmartActivation.Conditions.current
    /// What Smooth Motion's Smart Activation rules say for this film, by its
    /// frame rate and picture; nil when they say nothing.
    private var smartSmoothMotion: Bool? {
        guard appModel.smartSmoothMotion, let rate = player.video.frameRate else { return nil }
        let size = player.video.format.map(CMVideoFormatDescriptionGetDimensions)
        return SmartActivation.decision(
            appModel.smartRules.smoothMotion,
            for: SmartRule.Subject(frameRate: rate, longSide: size.map { Int(max($0.width, $0.height)) },
                                   isSDR: nil, strained: smartConditions.isStrained,
                                   onBattery: smartConditions.onBattery,
                                   batteryPercentage: smartConditions.batteryPercentage))
    }
    /// The 3D picture can have in-between frames: a flat film made 3D
    /// always, a 3D film's own pair only with a Smooth Motion track for it.
    private var smoothMotionApplies: Bool {
        stereoLayout == nil || stereoFields != nil || session.liveMVCAnalysisAvailable
    }
    private var interpolatesStereo: Bool { smoothMotion && (stereoLayout == nil || stereoFields != nil) }
    /// Set while a 3D film plays as real 3D (eyes cropped from the frame);
    /// nil while a flat film plays as fake-3D.
    @State private var stereoLayout: PackedStereoLayout?
    @State private var mountedDepthModelName: String?
    @State private var showsDepthSetup = false
    @State private var menuDismissals = 0
    @State private var chromeVisible = true
    /// The window's width, in 20 pt steps, for the control strip's.
    @State private var windowWidth: CGFloat = 0
    /// What holds the chrome up, by name: menus, popovers, the sound sheet,
    /// a scrub. Named rather than counted, so a close reported twice counts
    /// once and one never reported can't leave a count behind: a lost Cinema
    /// close kept the count at 2 under More, and a tap on the picture no
    /// longer reached it (device, 2026-10-20).
    @State private var chromeHolds: Set<String> = []
    @State private var chromeHideTask: Task<Void, Never>?
    @State private var stereoFailure: String?
    /// When the 3D picture keeps dropping frames: under Auto the picture
    /// steps to the next lower tier the plugin offers (for this film only),
    /// and that is said; at the lowest (or with none, or a fixed choice) the
    /// viewer is told once per film what would help.
    @State private var pictureNotice: String?
    /// The converted tier a Dolby Vision profile 5 film's 3D switched to,
    /// undone when 3D ends.
    /// The picture tier 3D asked for (Dolby Vision profile 5, or AI 3D's
    /// 1080p limit), and what played before it.
    @State private var stereoTierFor3D: Int?
    @State private var stereoTierBefore3D: Int?
    /// Bumped when the viewer flips this film's AI 3D limit.
    @State private var ai3DResolutionRevision = 0
    @State private var stereoTierRequestID = UUID()
    @State private var pictureNoticeTask: Task<Void, Never>?
    @State private var stereoLoadStrikes = 0
    @State private var stereoLoadAdvisedItem: String?
    /// Reports before this don't count: the first seconds of 3D (model
    /// loading, the first decode) and of a new tier (its flush and refill).
    @State private var stereoLoadGraceUntil = Date.distantPast
    /// The subtitles the stereo picture draws, from `StereoSubtitleFeeder`.
    @State private var stereoSubtitles: StereoSubtitleFrame?
    @AppStorage(StereoSubtitleStyle.key, store: HypnosDefaults.store) private var stereoSubtitleStyle = StereoSubtitleStyle.inPicture
    @AppStorage(FlatSubtitleStyle.key, store: HypnosDefaults.store) private var flatSubtitleStyle = StereoSubtitleStyle.inPicture
    #endif

    var body: some View {
        content
            .modifier(PlayerHandoff(target: { _ in
                guard let item = session.loadedItem, !item.id.hasPrefix("local:") else { return nil }
                return .libraryItem(id: item.id, title: item.name, playing: true)
            }, playhead: { session.player.currentTime }, transport: PlayerTransport(
                title: { session.loadedItem?.name ?? String(localized: "Film", comment: "Now Playing title when a film has no name") },
                isPaused: { !session.player.isPlaying },
                duration: { session.player.duration },
                controls: LocalPlaybackControls(
                    play: { session.player.play() },
                    pause: { session.player.pause() },
                    seek: { session.player.seek(to: $0) },
                    stop: {
                        session.player.pause()
                        #if os(visionOS)
                        dismissWindow()
                        #else
                        dismissPresentation()
                        #endif
                    })))
            )
            #if os(visionOS)
            .modifier(PictureCompareOpener())
            #endif
            .onAppear {
                session.activePlayerView = viewID
                session.isPlayerOpen = true
                #if os(iOS) || os(macOS) || os(tvOS)
                session.pictureInPicture.activate()
                #endif
                #if os(tvOS) || os(iOS)
                // Claim Now Playing so the remote's and AirPods' play/pause
                // reach this player (see RAVEFilm's FilmNowPlaying).
                AudioSessionConfig.configureFilmPlayback()
                let nowPlaying = FilmNowPlaying(player: player, title: session.loadedItem?.name ?? String(localized: "Film", comment: "Now Playing title when a film has no name"))
                nowPlaying.activate()
                self.nowPlaying = nowPlaying
                #endif
            }
            .onDisappear {
                #if os(visionOS)
                liveMVCFields = nil
                liveMVCDeferred.target = nil
                stopStereo(keepingPosition: false)
                #endif
                // A window closing after the next film window appeared (seen
                // on reopening a film) leaves the player to that one.
                guard session.activePlayerView == viewID else { return }
                session.activePlayerView = nil
                #if os(iOS) || os(macOS) || os(tvOS)
                session.pictureInPicture.deactivate()
                #endif
                player.pause()
                // The speed lasts the sitting (the next episode too); the next film opens at 1×.
                player.setSpeed(1)
                session.isPlayerOpen = false
                session.saveSound()
                #if os(visionOS)
                closeCinema()
                #endif
                #if os(tvOS) || os(iOS)
                nowPlaying?.deactivate()
                nowPlaying = nil
                AudioSessionConfig.configureMixedPlayback()
                IdleTimerHold.set(false, for: player)
                #endif
            }
            #if os(tvOS) || os(iOS)
            .onChange(of: session.loadedItem?.name) { _, name in
                if let name { nowPlaying?.setTitle(name) }
            }
            // The display layer's preventsDisplaySleepDuringVideoPlayback
            // doesn't hold the screen on for a picture fed on our own clock
            // (the iPad slept mid-film), so the player holds it while playing.
            .onChange(of: player.isPlaying, initial: true) { _, playing in
                IdleTimerHold.set(playing, for: player)
            }
            #endif
            #if os(visionOS)
            .sheet(isPresented: $showsDepthSetup) {
                DepthModelSetupSheet(onModelReady: { startStereo() })
            }
            .alert("3D unavailable", isPresented: Binding(
                get: { stereoFailure != nil }, set: { if !$0 { stereoFailure = nil } }
            )) { Button("OK", role: .cancel) {} } message: { Text(stereoFailure ?? "") }
            .onChange(of: session.loadedItem?.id) { _, _ in
                stopStereo(keepingPosition: false)
                stereoTierFor3D = nil
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .background else { return }
                clearLostHolds()
                // The app keeps running in the background now (the audio
                // background mode, for music), so a film whose window went to
                // another room would play on unseen. One the Cinema space
                // holds (Big Screen, Room Sound, head-locked sound) still has
                // its picture or its room, so it keeps playing.
                let cinema = Cinema.shared
                if player.isPlaying, !(cinema.isOpen && cinema.owner == .film) {
                    player.pause()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIScene.didDisconnectNotification)) { notification in
                guard let scene = notification.object as? UIWindowScene,
                      let windowScene = sceneDelegate?.windowScene, scene === windowScene else { return }
                stopStereo(keepingPosition: false)
                guard session.activePlayerView == viewID else { return }
                session.activePlayerView = nil
                session.isPlayerOpen = false
                player.pause()
                player.setSpeed(1)
                session.saveSound()
                closeCinema()
            }
            // Big Screen takes the 3D picture's plane from the window (`lendStereoPicture`); the
            // HUD, which has no lending of its own for a film, plays 2D.
            .onChange(of: lendKey) { old, new in
                guard new.mode.showsPicture else { return }
                if new.mode == .hud, old.mode != .hud {
                    installHUDControls()
                    stopStereo()
                }
                lendStereoPicture()
            }
            .onChange(of: chromeVisible, initial: true) { _, visible in
                if cinema.owner == .film { cinema.hudFilmChromeVisible = visible }
            }
            // In the HUD the skip button and notices go with the picture.
            .onChange(of: hudPromptKey, initial: true) { _, key in
                cinema.setHUDPrompt(key.inHUD ? prompt(controlsVisible: chromeVisible) : nil, for: .film)
            }
            .onChange(of: hudRefreshToken) { _, _ in
                if cinema.mode(for: .film) == .hud { installHUDControls() }
            }
            .onChange(of: cinema.screenTaps) {
                if cinema.owner == .film { toggleChrome() }
            }
            // Head-locked sound needs the space for the object audio, so a
            // film opened with it on opens the space.
            .task {
                guard cinema.headLocked else { return }
                await cinema.setHeadLockedMode(.always, for: .film, open: openImmersiveSpace, dismiss: dismissImmersiveSpace)
            }
            // A 3D film opens in 3D once the server says it is one, and
            // replaces a fake-3D picture the user started before it knew.
            // Initial too: a Blu-ray disc knows it is 3D before the window opens.
            .onChange(of: session.stereoFormat, initial: true) { _, format in
                guard format != nil, stereoLayout == nil else { return }
                stopStereo(keepingPosition: false)
                startStereo()
            }
            .onChange(of: appModel.realtimeDepthModelName) { _, name in
                if stereoSource != nil, stereoLayout == nil, mountedDepthModelName != name {
                    // startStereo re-primes at the current position itself.
                    stopStereo(keepingPosition: false)
                    startStereo()
                }
            }
            // Stable Depth is read when the realtime source is built,
            // Smooth Motion when the source attaches.
            // Swap Eyes: the playing pair is cropped the other way from the next frame.
            .onChange(of: session.stereoEyesReversed) { _, reversed in
                stereoLayout?.eyesReversed = reversed
            }
            .onChange(of: appModel.stableDepth) { _, _ in
                if stereoSource != nil, stereoLayout == nil {
                    stopStereo(keepingPosition: false)
                    startStereo()
                }
            }
            .onChange(of: interpolatesStereo) { _, _ in
                if stereoSource != nil {
                    stopStereo(keepingPosition: false)
                    startStereo()
                }
            }
            // 48 fps in 3D asks the display for 96 Hz rather than landing
            // unevenly on 90.
            .onChange(of: stereoSource != nil && interpolatesStereo, initial: true) { _, doubled in
                player.video.doublesFrameRate = doubled
            }
            .task(id: liveMVCRequestID) { await updateLiveMVCFields() }
            // A 2D film's track arriving after AI 3D started is handed to the running picture.
            .onChange(of: session.monoSharedFields.map(ObjectIdentifier.init)) { _, _ in
                if stereoSource != nil, stereoLayout == nil, smoothMotion {
                    stopStereo(keepingPosition: false)
                    startStereo()
                }
            }
            .task(id: stereoSource.map(ObjectIdentifier.init)) {
                guard let source = stereoSource else { return }
                while !Task.isCancelled {
                    if source.decodeFailure != nil {
                        stopStereo()
                        failStereo(String(localized: "This video's picture could not be converted. Playback continues in 2D."), because: "decode failure")
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
            #endif
            // Library-feature progress sync for the Atmos/FilmPlayer route —
            // a no-op unless the item currently loaded came from the Library
            // tab (i.e. `session.loadedItem`'s id is a real Jellyfin item;
            // `FilmPlayer`'s own `currentTime`/`duration`/`isPlaying` are
            // plain `@Observable` properties with no publisher, so this
            // polls rather than subscribes — see `LibraryPlaybackCoordinator`'s
            // header comment for the equivalent generic-player version).
            .task(id: session.loadedItem?.id) {
                await reportFilmPlaybackProgress()
            }
            .task(id: session.loadedItem?.id) {
                await skipper.load(itemId: FilmSession.isServerItem(session.loadedItem?.id) ? session.loadedItem?.id : nil)
            }
            .onChange(of: player.audioQuality) { noteAudioQuality() }
            .animation(.easeInOut(duration: 0.2), value: audioNotice)
    }

    /// Auto lowering the sound for the link is said, and a fixed choice
    /// never changes, so only a step down under Auto speaks (the first
    /// choice at the start, and every step back up, are not news).
    private func noteAudioQuality() {
        guard ObjectAudioQuality.preferred == .auto, let tier = ObjectAudioQuality.autoGovernor.tier else {
            lastAudioTier = nil
            return
        }
        defer { lastAudioTier = tier }
        guard let last = lastAudioTier, tier.rawValue > last.rawValue else { return }
        let encoding = ObjectAudioQuality.autoGovernor.currentEncoding.summary
        AppLogger.filmPlayer.info("Auto lowered the object audio to \(encoding, privacy: .public)")
        audioNotice = String(localized: "Sound reduced to \(encoding) for this connection", comment: "Notice; the argument is an audio encoding such as AAC 256 kbps")
        audioNoticeTask?.cancel()
        audioNoticeTask = Task {
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { audioNotice = nil }
        }
    }

    #if os(visionOS)
    /// About 6 s of a 3D picture showing under three quarters of its frames
    /// (three overloaded reports in a row). Under Auto the picture steps to
    /// 1080p (the conversion's cost follows the picture's size), then
    /// 20 s pass before the next reports count; otherwise the viewer is told
    /// once per film.
    private func noteStereoPerformance(_ sample: StereoPerformance) {
        guard player.isPlaying, (!player.analysisBuffering || sample.recoveryExhausted), !chromeOpen, !player.video.isChangingPictureTier,
              Date.now >= stereoLoadGraceUntil, sample.isOverloaded else {
            stereoLoadStrikes = 0
            return
        }
        stereoLoadStrikes = sample.recoveryExhausted ? 3 : stereoLoadStrikes + 1
        AppLogger.filmPlayer.info("3D picture dropping frames: \(Int(sample.deliveredFraction * 100), privacy: .public)% of \(sample.sourceFramesPerSecond, format: .fixed(precision: 1), privacy: .public) fps shown (\(self.stereoLoadStrikes, privacy: .public)/3)")
        guard stereoLoadStrikes >= 3 else { return }
        stereoLoadStrikes = 0
        stereoLoadGraceUntil = .now.addingTimeInterval(20)

        // AI 3D already plays 1080p at most; only a 3D film steps down.
        let current = player.video.pictureHeight
        if stereoLayout != nil, FilmPictureQuality.preferred == .auto,
           let lower = FilmPictureQuality.stepDown(from: current, offering: player.video.offeredPictureHeights) {
            let tier = FilmPictureQuality.name(of: lower)
            AppLogger.filmPlayer.info("3D couldn't keep up at \(FilmPictureQuality.name(of: current), privacy: .public); stepping to \(tier, privacy: .public)")
            showPictureNotice(String(localized: "Picture lowered to \(tier) so 3D plays smoothly", comment: "Notice; the argument is a picture tier such as 1080p"))
            Task {
                if await !player.video.setPictureHeight(lower) {
                    AppLogger.filmPlayer.error("Couldn't step the picture to \(tier, privacy: .public)")
                }
                // The new tier's flush and refill don't count either.
                stereoLoadGraceUntil = .now.addingTimeInterval(20)
            }
            return
        }
        let item = session.loadedItem?.id ?? ""
        guard stereoLoadAdvisedItem != item else { return }
        stereoLoadAdvisedItem = item
        if stereoLayout == nil, ai3DFullResolution {
            showPictureNotice(String(localized: "AI 3D can't keep up at full resolution. Turn off Full Resolution in the AI 3D menu.", comment: "Video window notice; Full Resolution is the name of a switch"))
            return
        }
        showPictureNotice(stereoLayout == nil
            ? String(localized: "AI 3D can't keep up with this film's picture. 2D plays smoothly.")
            : String(localized: "3D can't keep up with this film's picture. 2D plays smoothly."))
    }

    private func updateLiveMVCFields() async {
        liveMVCFields = nil
        liveMVCDeferred.target = nil
        guard liveMVCRequestID != nil else { return }
        let fields = await session.liveMVCFields()
        guard !Task.isCancelled else { return }
        liveMVCFields = fields
        liveMVCDeferred.target = fields
        if fields == nil {
            smoothMotionOverride = false
            showPictureNotice(String(localized: "Smooth Motion couldn’t start. Check Compute Assistance."))
        }
    }

    private func showPictureNotice(_ text: String) {
        pictureNotice = text
        pictureNoticeTask?.cancel()
        pictureNoticeTask = Task {
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { pictureNotice = nil }
        }
    }
    #endif

    private var hasPictureNotice: Bool {
        #if os(visionOS)
        pictureNotice != nil
        #else
        false
        #endif
    }

    /// What hangs beside the controls: the audio and picture notices, and
    /// the skip button or the undo for the last skip.
    private func prompt(controlsVisible: Bool) -> AnyView? {
        let skip = skipButton(controlsVisible: controlsVisible)
        let undo = undoSkipButton
        guard audioNotice != nil || hasPictureNotice || skip != nil || undo != nil else { return nil }
        return AnyView(HStack(spacing: 12) {
            audioNotice.map { StreamQualityNotice(text: $0, systemImage: "waveform") }
            #if os(visionOS)
            pictureNotice.map { StreamQualityNotice(text: $0, systemImage: "gauge.with.dots.needle.33percent") }
            #endif
            if let skip { skip } else { undo }
        })
    }

    /// The skip button to show now, if any. Platforms whose controls never
    /// hide offer it for the whole segment.
    private func skipButton(controlsVisible: Bool) -> SkipSegmentButton? {
        guard let segment = skipper.offered(at: player.currentTime, controlsVisible: controlsVisible) else { return nil }
        return SkipSegmentButton(segment: segment) {
            AppLogger.filmPlayer.info("Skipping \(segment.kind.rawValue, privacy: .public)")
            skipper.noteSkipped(segment, from: player.currentTime)
            player.seek(to: MediaSegmentSkipper.target(for: segment, duration: player.duration))
        }
    }

    /// Undo for the skip just made: back to where it left from.
    private var undoSkipButton: UndoSkipButton? {
        guard let undo = skipper.undo else { return nil }
        return UndoSkipButton(undo: undo) {
            guard let returnTo = skipper.takeUndo() else { return }
            AppLogger.filmPlayer.info("Undoing a skip, back to \(returnTo, format: .fixed(precision: 1))s")
            player.seek(to: returnTo)
        }
    }

    private func reportFilmPlaybackProgress() async {
        guard let itemId = session.loadedItem?.id, FilmSession.isServerItem(itemId),
              let library = LibraryService.current() else { return }
        var started = false
        var lastPosition: Double = 0
        defer {
            if started {
                // The position at close, not at the last 10 s sample.
                let position = Self.safeStopPosition(current: player.currentTime, lastReported: lastPosition)
                Task { await library.reportPlaybackStopped(itemId: itemId, positionSeconds: position) }
            }
        }
        while !Task.isCancelled {
            let position = player.currentTime
            if !started, position > 0 {
                started = true
                await library.reportPlaybackStarted(itemId: itemId, positionSeconds: position)
            } else if started {
                await library.reportPlaybackProgress(itemId: itemId, positionSeconds: position, isPaused: !player.isPlaying)
            }
            lastPosition = position
            try? await Task.sleep(for: .seconds(10))
        }
    }

    /// Where a stop report puts the resume point. A playhead found back at
    /// the start after a minute or more of reported progress is far more
    /// likely a player fault than the user rewinding before closing, and
    /// writing it would erase their place; the last good position is kept.
    static func safeStopPosition(current: Double, lastReported: Double) -> Double {
        guard current < 5, lastReported > 60 else { return current }
        AppLogger.filmPlayer.error("Playhead at \(current, format: .fixed(precision: 1))s on close after \(lastReported, format: .fixed(precision: 1))s reported; keeping the reported position")
        return lastReported
    }

    private var pictureAspect: CGFloat? { player.video.format.flatMap(Self.aspect(of:)) }

    private static func aspect(of format: CMVideoFormatDescription) -> CGFloat? {
        let size = CMVideoFormatDescriptionGetPresentationDimensions(format, usePixelAspectRatio: true, useCleanAperture: true)
        return size.width > 0 && size.height > 0 ? size.width / size.height : nil
    }

    private var subtitleOverlay: some View {
        SubtitleOverlay(controller: session.subtitles, pictureAspect: pictureAspect) { player.currentTime }
    }

    @ViewBuilder
    private var content: some View {
        #if os(visionOS)
        ZStack(alignment: .bottom) {
            Group {
                // RealityKit's video plane (HDR as AVKit shows it). Hidden,
                // not removed, under the stereo picture so it stays fed; dimmed
                // under an open menu, which the plane would otherwise cover.
                // A tap on it toggles the chrome.
                FilmVideoView(player: player.video, squareCorners: !appModel.roundedCorners,
                              opacity: stereoSource != nil ? 0 : (chromeOpen ? 0.12 : 1),
                              takesInput: stereoSource == nil && (!chromeOpen || pictureTakesInputWithChrome),
                              showsPicture: !cinema.showsScreen(for: .film),
                              onTap: { toggleChrome() })
                    // Under the stereo picture it takes no depth. A visionOS
                    // ZStack shares the window's depth between children that
                    // claim it, as a VStack shares height: with both planes
                    // claiming, the stereo picture got the front half and sat
                    // ~10 cm in front of the controls, where the video
                    // window's (the slot's only child) is flush (plane z 112
                    // against 12 mm in the placement logs, device 2026-10-12).
                    .frame(depth: stereoSource != nil ? 0 : nil)
                    // The audio stage contributes no window depth. It remains
                    // mounted when only the picture changes to stereo, and
                    // moves into the cinema space while that is open.
                    .background {
                        ZStack {
                            if !cinema.hostsFilmSound {
                                FilmStageView(player: player, listenerDistance: session.listenerPlacement,
                                              onWindowScale: { session.windowScale = $0 })
                            }
                            FilmWindowMarker()
                        }
                        .frame(depth: 0)
                    }
                // Until the first picture is decoded (a disc's 3D takes
                // seconds) the window was empty and see-through.
                if (!player.video.isPrimed || (stereoSource != nil && !stereoPictureShown)),
                   player.video.isLoaded, !cinema.hidesPicture(for: .film) {
                    FilmPictureLoadingCard(decodesOnDevice: player.video.pictureSource != nil,
                                           title: session.loadedItem?.name,
                                           cornerRadius: appModel.roundedCorners ? appModel.photoCornerRadius : 0)
                }
                if cinema.hidesPicture(for: .film), !cinema.windowVanishes(for: .film) {
                    CinemaBigScreenCard(owner: .film, onTap: { toggleChrome() })
                }
                if let source = stereoSource {
                    RAVEExternalStereoVideoView(
                        source: source, settings: session.stereoSettings, chromeOpen: chromeOpen,
                        chromeTakesInput: pictureTakesInputWithChrome,
                        packedStereo: stereoLayout,
                        squareCorners: !appModel.roundedCorners,
                        subtitles: stereoSubtitles,
                        interpolatesFrames: interpolatesStereo,
                        speed: player.speed,
                        // A 2D film in AI 3D gets its 2D track (pairs it doesn't cover: the device's own).
                        sharedFields: stereoLayout != nil ? stereoFields : session.monoSharedFields,
                        limitsAI3DPicture: stereoLayout == nil && !ai3DFullResolution,
                        onUnavailable: { failure in
                            guard stereoSource === source else { return }
                            stopStereo()
                            failStereo(failure == .needsSystemRenderer
                                ? Self.dolbyVisionOriginalIn3D
                                : String(localized: "The 3D renderer is unavailable. Playback continues in 2D."),
                                because: "engine reported \(String(describing: failure))")
                        },
                        onToggleChrome: { toggleChrome() },
                        onPerformance: { noteStereoPerformance($0) },
                        onProcessingBuffering: { held in
                            guard session.stereoTapOwner == ObjectIdentifier(source) else { return }
                            player.setDepthBuffering(held)
                        },
                        onFirstFrame: { stereoPictureShown = true },
                        onEngine: { stereoEngine = $0 }
                    )
                    .background {
                        if stereoSubtitleStyle == .inPicture {
                            StereoSubtitleFeeder(controller: session.subtitles, filmTime: { player.currentTime },
                                                 frame: $stereoSubtitles)
                        }
                    }
                }
                if stereoSource == nil, flatSubtitleStyle == .inPicture, !cinema.showsScreen(for: .film) {
                    // A plain 2D sibling of the picture's plane lands at the
                    // front of the window's depth, in front of the picture;
                    // this puts the subtitles back on it (`RAVEVideoPlaneOverlay`).
                    subtitleOverlay
                        .onRAVEVideoPlane()
                }
            }
        }
        // The controls hang under the window, so the window is all picture;
        // they and the window bar hide together while the film plays.
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            let rounded = (width / 20).rounded() * 20
            if rounded != windowWidth { windowWidth = rounded }
        }
        .raveSystemOverlays(chromeVisible && !cinema.windowVanishes(for: .film) ? .visible : .hidden)
        // Nothing of an invisible window may take a look or a pinch.
        .allowsHitTesting(!cinema.windowVanishes(for: .film))
        // The video window's chrome (`playerWindowChrome`), with the film's strip.
        .playerWindowChrome(
            isPresented: chromeVisible && cinema.mode(for: .film) != .hud,
            showsInfo: showsPlaybackInfo,
            stereo: stereoSource != nil,
            subtitles: bandSubtitles,
            prompt: hudPromptKey.inHUD ? nil : prompt(controlsVisible: chromeVisible),
            filmTime: { player.currentTime },
            strip: {
                FilmTransport(player: player, stereoEnabled: stereoSource != nil,
                              onToggle3D: cinema.mode(for: .film) == .hud ? nil : { stereoSource == nil ? startStereo() : stopStereo() },
                              smoothMotion: stereoSource != nil && smoothMotionApplies ? smoothMotion : nil,
                              onToggleSmoothMotion: { smoothMotionOverride = !smoothMotion },
                              ai3DFullResolution: offersAI3DFullResolution ? ai3DFullResolution : nil,
                              onToggleFullResolution: { setAI3DFullResolution(!ai3DFullResolution) },
                              markedRanges: skipper.markedRanges, scrubPreview: skipper.scrubPreview,
                              width: PlayerWindowChromeMetrics.stripWidth(forWindowWidth: windowWidth),
                              onModalChanged: { name, open in holdChrome(name, open) },
                              menuDismissal: menuDismissals,
                              onInteraction: { revealChrome() },
                              onHold: { holdChrome(Self.scrubHold, $0) })
                .environment(\.playerChoiceDismissal, menuDismissals)
            },
            title: { titleButton },
            info: { playbackInfoPanel }
        )
        .onAppear { revealChrome() }
        .onChange(of: player.isPlaying) { _, playing in
            if playing { scheduleChromeHide() } else { revealChrome() }
        }
        #elseif os(tvOS)
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            FilmVideoView(player: player.video)
                .background {
                    FilmPhaseStageView(player: player, headTracking: session.headTracking,
                                       recenterRequest: session.recenterRequest)
                }
                .overlay { subtitleOverlay }
            FilmTransport(player: player, markedRanges: skipper.markedRanges, scrubPreview: skipper.scrubPreview).frame(width: 820).padding(.bottom, 40)
        }
        .overlay(alignment: .bottomTrailing) {
            // The animation sits outside the condition, so the prompt plays its exit.
            Group {
                if let prompt = prompt(controlsVisible: true) {
                    prompt
                        .padding(.trailing, 90)
                        .padding(.bottom, 60)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: prompt(controlsVisible: true) == nil)
        }
        // Up from the controls; its details open as a sheet.
        .overlay(alignment: .topLeading) {
            titleButton.padding(.leading, 90).padding(.top, 60)
        }
        .onPlayPauseCommand { player.isPlaying ? player.pause() : player.play() }
        #else
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            FilmVideoView(player: player.video)
                // Pinched out to cover the screen (`PictureFill`); the
                // subtitles stay inside the fitted picture, on screen.
                .pictureFill(fillsScreen, aspect: nil)
                .background {
                    FilmStageView(player: player) { HeadphoneHeadTracker.shared.orientation }
                }
                .overlay { subtitleOverlay }
                // The layer is sized to the picture and centred here rather
                // than left to its video gravity, which on iPad drew the
                // picture against the top of the screen.
                .aspectRatio(pictureAspect, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(.rect)
                .pictureFillGesture($fillsScreen)
            FilmTransport(player: player, markedRanges: skipper.markedRanges, scrubPreview: skipper.scrubPreview).padding(16)
        }
        .overlay(alignment: .bottomTrailing) {
            // The animation sits outside the condition, so the prompt plays its exit.
            Group {
                if let prompt = prompt(controlsVisible: true) {
                    prompt
                        .padding(.trailing, 24)
                        .padding(.bottom, 140)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: prompt(controlsVisible: true) == nil)
        }
        .overlay(alignment: .topLeading) {
            titleButton.padding(16)
        }
        // How the film gets here, in the other top corner, as in the video window.
        .overlay(alignment: .topTrailing) {
            if showsPlaybackInfo {
                playbackInfoPanel.padding(16)
            }
        }
        .onAppear { if session.headTracking { HeadphoneHeadTracker.shared.start() } }
        .onDisappear { HeadphoneHeadTracker.shared.stop() }
        .onChange(of: session.headTracking) { _, enabled in
            if enabled { HeadphoneHeadTracker.shared.start() }
            else { HeadphoneHeadTracker.shared.stop() }
        }
        .onChange(of: player.isPlaying) { _, playing in
            if playing { HeadphoneHeadTracker.shared.recenter() }
        }
        #endif
    }

    /// The film's title, and behind it the details (`PlayerDetails`): a
    /// Library title's from the server, a disc or a search result its name.
    private var titleButton: some View {
        let item = session.loadedItem
        var fallback = PlayerDetails(title: item?.name ?? String(localized: "Film", comment: "Title of a film that has no name"))
        if let year = item?.productionYear { fallback.facts = [String(year)] }
        let source: PlayerDetailsSource = FilmSession.isServerItem(item?.id) ? .library(itemId: item?.id ?? "") : .none
        #if os(visionOS)
        return PlayerTitleButton(source: source, fallback: fallback, dismissal: menuDismissals,
                                 onOpenChanged: { holdChrome(Self.detailsHold, $0) })
        #else
        return PlayerTitleButton(source: source, fallback: fallback)
        #endif
    }

    /// Settings → Videos → Playback Info, the same switch as the video window's panel.
    @AppStorage(PlaybackInfoVisibility.key, store: HypnosDefaults.store) private var playbackInfoVisibility = PlaybackInfoVisibility.always

    private var showsPlaybackInfo: Bool {
        session.playbackInfo?.isShown(playbackInfoVisibility) ?? false
    }

    #if os(visionOS)
    /// While Smooth Motion doubles the picture, the panel says what the screen shows.
    private func shownPlaybackInfo(_ info: PlaybackInfo) -> PlaybackInfo {
        guard player.video.doublesFrameRate, let rate = player.video.frameRate,
              let kind = info.picture?.components(separatedBy: " · ").first else { return info }
        var shown = info
        shown.picture = "\(kind) · \(String(format: "%.3f", rate * 2)) fps"
        return shown
    }
    #endif

    /// How the film gets here, the video window's panel (`PlaybackInfoPanel`).
    @ViewBuilder private var playbackInfoPanel: some View {
        if let info = session.playbackInfo {
            #if os(visionOS)
            PlaybackInfoPanel(info: shownPlaybackInfo(info), dismissal: menuDismissals,
                              onOpenChanged: { holdChrome(Self.playbackInfoHold, $0) })
            #else
            PlaybackInfoPanel(info: info)
            #endif
        }
    }

    #if os(visionOS)
    /// The subtitles to hang under a stereo picture, if set to show there.
    private var bandSubtitles: SubtitleController? {
        session.subtitles.selected != nil && !cinema.hidesPicture(for: .film)
            && (stereoSource != nil ? stereoSubtitleStyle : flatSubtitleStyle) == .belowPicture
            ? session.subtitles : nil
    }

    /// What the prompt shows, and whether the HUD has it instead of the window.
    private var hudPromptKey: CinemaPromptKey {
        CinemaPromptKey(inHUD: cinema.mode(for: .film) == .hud,
                        notices: [audioNotice, pictureNotice].compactMap { $0 },
                        segment: skipper.offered(at: player.currentTime, controlsVisible: chromeVisible),
                        undo: skipper.undo?.id)
    }

    private var hudRefreshToken: Int {
        menuDismissals + (skipper.scrubPreview != nil ? 10_000 : 0)
    }

    private func installHUDControls() {
        cinema.hudCloseAction = { dismissWindow() }
        cinema.hudFilmChromeVisible = chromeVisible
        cinema.hudControlsView = AnyView(
            VStack(alignment: .leading) {
            titleButton
            FilmTransport(player: player, markedRanges: skipper.markedRanges, scrubPreview: skipper.scrubPreview, width: 1000,
                          onModalChanged: { name, open in holdChrome(name, open) },
                          menuDismissal: menuDismissals,
                          onInteraction: { revealChrome() },
                          onHold: { holdChrome(Self.scrubHold, $0) })
                .environment(appModel)
                .environment(\.playerChoiceDismissal, menuDismissals)
            }.environment(appModel)
        )
    }

    // MARK: Chrome auto-hide

    private static let chromeHideDelay: Duration = .seconds(4)

    private func toggleChrome() {
        // With a menu open a tap on the picture only closes it: the system
        // has closed a real menu by now, the More popover closes on
        // `menuDismissals`, and holds that never let go are dropped (see
        // `clearLostHolds`).
        if !chromeHolds.isEmpty {
            clearLostHolds()
            menuDismissals += 1
            revealChrome()
            return
        }
        if chromeVisible {
            chromeHideTask?.cancel()
            chromeVisible = false
        } else {
            revealChrome()
        }
    }

    private func revealChrome() {
        chromeVisible = true
        scheduleChromeHide()
    }

    /// Menus hold the chrome from their content's appear and disappear, and
    /// one the system closes while the window is away (the headset sleeping,
    /// another app's immersive space) never lets go: the picture stayed
    /// dimmed and the chrome pinned (device, 2026-10-07).
    private func clearLostHolds() {
        chromeHolds = []
    }

    private static let scrubHold = "Scrub"
    private static let detailsHold = "Details"
    private static let playbackInfoHold = "Playback Info"
    /// The holds that are popovers (More, with the volume popover, Cinema,
    /// the title's details and the playback info): they keep the gaze with
    /// the picture still tappable.
    private static let popoverHolds: Set<String> = [
        "More", "Cinema", "Sound & Cinema", detailsHold, playbackInfoHold, "View Mode", "Picture Quality", "Audio", "Audio Quality", "Subtitles", "Speed", "Equalizer",
    ]

    /// A menu, popover or sheet is open over the picture, which dims for it.
    private var chromeOpen: Bool { !chromeHolds.subtracting([Self.scrubHold]).isEmpty }

    /// Only popovers are open, so a tap on the picture can close them; a real
    /// menu or sheet takes the picture's input away.
    private var pictureTakesInputWithChrome: Bool {
        !chromeHolds.isEmpty && chromeHolds.isSubset(of: Self.popoverHolds)
    }

    /// A menu, sheet or scrub is holding the chrome up (true) or let go.
    private func holdChrome(_ name: String, _ held: Bool) {
        if held { chromeHolds.insert(name) } else { chromeHolds.remove(name) }
        if held {
            chromeHideTask?.cancel()
            chromeVisible = true
        } else {
            scheduleChromeHide()
        }
    }

    /// Hides after a quiet spell, only while playing: a paused film keeps
    /// its controls, the way the system player does.
    private func scheduleChromeHide() {
        chromeHideTask?.cancel()
        guard chromeHolds.isEmpty else { return }
        chromeHideTask = Task {
            try? await Task.sleep(for: Self.chromeHideDelay)
            guard !Task.isCancelled, player.isPlaying, chromeHolds.isEmpty else { return }
            chromeVisible = false
        }
    }

    static let dolbyVisionOriginalIn3D = String(localized: "This film's HDR picture plays in 3D only as the server's converted copy. Playback continues in 2D.")

    /// The cinema space, when the film owns it, closes with this window.
    private func closeCinema() {
        Task { await cinema.release(.film, dismiss: dismissImmersiveSpace) }
    }

    /// Tells the viewer why 3D isn't playing, and logs which of the causes it was.
    private func failStereo(_ message: String, because reason: String) {
        AppLogger.filmPlayer.error("3D unavailable (\(reason, privacy: .public)): \(message, privacy: .public)")
        stereoFailure = message
    }

    private struct LendKey: Equatable {
        var mode: CinemaMode
        var engine: ObjectIdentifier?
    }
    private var lendKey: LendKey {
        LendKey(mode: cinema.mode(for: .film), engine: stereoEngine.map(ObjectIdentifier.init))
    }

    /// Big Screen shows the 3D picture: the window's engine lends its plane (nil gives the
    /// screen the flat picture back), and the screen's subtitles are drawn only when the
    /// 3D picture doesn't draw them into itself.
    private func lendStereoPicture() {
        guard cinema.owner == .film, cinema.mode(for: .film).showsPicture else { return }
        let lends = cinema.mode(for: .film) == .bigScreen ? stereoEngine : nil
        cinema.setScreenStereo(lends, for: .film)
        let player = player
        let drawnInPicture = lends != nil && stereoSubtitleStyle == .inPicture
        cinema.setSubtitles(drawnInPicture ? nil
                            : CinemaSubtitles(controller: session.subtitles, time: { player.currentTime }), for: .film)
    }

    private func startStereo() {
        guard stereoSource == nil, !cinema.mode(for: .film).showsPicture else { return }
        // A 3D film already has both eyes; only a flat one needs depth.
        let layout = session.stereoFormat?.packedLayout(eyesReversed: session.stereoEyesReversed)
        guard layout != nil || CoreMLDepthProvider.hasAvailableModel(role: .realtime) else {
            showsDepthSetup = true
            return
        }
        // Dolby Vision profile 5 shows right only through the system's own
        // renderer, which the 3D picture isn't. The plugin's lower tiers are
        // that picture converted to HDR10 on the server, so 3D plays one.
        // AI 3D also asks for the 1080p tier of a bigger film (the decoder
        // scales it down where there is none). Leaving 3D goes back.
        let needsDolbyVisionTier = player.video.index?.needsSystemRenderer == true && player.video.pictureHeight == nil
        let overLimit = layout == nil && !ai3DFullResolution
            && (player.video.pictureHeight ?? .max) > AI3DLimits.maximumHeight
            && player.video.offeredPictureHeights.contains(AI3DLimits.maximumHeight)
        if needsDolbyVisionTier || overLimit {
            let before = player.video.pictureHeight
            guard let tier = FilmPictureQuality.stepDown(from: before, offering: player.video.offeredPictureHeights) else {
                failStereo(player.video.isOffline
                    ? String(localized: "This download has only the film's original HDR picture, which can't play in 3D. Playback continues in 2D.")
                    : String(localized: "This film's HDR picture needs converting on the server for 3D, and the server can't. Playback continues in 2D."),
                    because: "Dolby Vision profile 5, no lower tier offered")
                return
            }
            stereoTierFor3D = tier
            stereoTierBefore3D = before
            Task {
                guard await player.video.setPictureHeight(tier) else {
                    stereoTierFor3D = nil
                    failStereo(String(localized: "The converted picture for 3D couldn't be loaded. Playback continues in 2D."), because: "tier switch failed")
                    return
                }
                startStereo()
            }
            return
        }
        stereoLayout = layout
        let source = SampleBufferFrameSource(timebase: player.video.timebase, endTime: player.duration)
        player.video.onSampleBuffer = { source.submit($0) }
        player.video.onFlush = { source.reset() }
        session.stereoTapOwner = ObjectIdentifier(source)
        mountedDepthModelName = appModel.realtimeDepthModelName
        stereoPictureShown = false
        stereoSource = source
        session.stereoEnabled = true
        session.stereoIsPacked = layout != nil
        stereoLoadStrikes = 0
        stereoLoadGraceUntil = .now.addingTimeInterval(5)
        // Re-prime from the keyframe containing the current position. The film
        // transport keeps its play/pause intent and re-anchors Atmos with it.
        player.seek(to: player.currentTime)
    }

    /// The identity a film's AI 3D settings are kept under, the video window's
    /// for the same Library item.
    private static func ai3DIdentity(_ itemID: String) -> String {
        FilmSession.isServerItem(itemID) ? LibraryPlaybackCoordinator.videoIdentity(jellyfinItemId: itemID) : itemID
    }

    /// The viewer lifted AI 3D's 1080p60 limit for this film.
    private var ai3DFullResolution: Bool {
        _ = ai3DResolutionRevision
        return session.loadedItem.map { AI3DResolutionOverride.isOn(Self.ai3DIdentity($0.id)) } ?? false
    }

    /// Whether the Full Resolution switch would change anything: a flat film
    /// over 1080p (or lifted already).
    private var offersAI3DFullResolution: Bool {
        guard session.stereoFormat == nil else { return false }
        if ai3DFullResolution || player.video.offeredPictureHeights.contains(AI3DLimits.maximumHeight) { return true }
        guard let format = player.video.format else { return false }
        let size = CMVideoFormatDescriptionGetDimensions(format)
        return AI3DLimits.exceeds(width: Int(size.width), height: Int(size.height))
    }

    private func setAI3DFullResolution(_ on: Bool) {
        guard let id = session.loadedItem?.id else { return }
        AI3DResolutionOverride.set(on, for: Self.ai3DIdentity(id))
        ai3DResolutionRevision += 1
        stereoLoadAdvisedItem = nil
        if stereoSource != nil, stereoLayout == nil {
            stopStereo()
            startStereo()
        }
    }

    /// `keepingPosition` false only when something else positions the
    /// picture next: a different film loading, or 3D restarting at once.
    private func stopStereo(keepingPosition: Bool = true) {
        stereoTierRequestID = UUID()
        guard let source = stereoSource else {
            return
        }
        source.close()
        let position = player.currentTime
        if let tier = stereoTierFor3D, keepingPosition {
            // Back to the picture 2D plays: the original Dolby Vision one,
            // which the flat (system) renderer shows as it is, or the
            // viewer's own tier. A restart of 3D keeps what it asked for.
            if player.video.pictureHeight == tier {
                let before = stereoTierBefore3D
                Task { _ = await player.video.setPictureHeight(before) }
            }
            stereoTierFor3D = nil
        }
        stereoSource = nil
        stereoPictureShown = false
        stereoLayout = nil
        mountedDepthModelName = nil
        // Another window's 3D may have taken the player since; that stays.
        guard session.stereoTapOwner == ObjectIdentifier(source) else { return }
        player.setDepthBuffering(false)
        session.stereoTapOwner = nil
        player.video.onSampleBuffer = nil
        player.video.onFlush = nil
        session.stereoEnabled = false
        session.stereoIsPacked = false
        // The flat picture sat hidden while the stereo one showed; re-prime it
        // at the position the toggle was pressed at, so leaving 3D lands
        // exactly where 3D was, whatever the hidden renderer did meanwhile.
        guard keepingPosition, player.video.isLoaded else { return }
        AppLogger.filmPlayer.info("Leaving 3D at \(position, format: .fixed(precision: 2))s")
        player.seek(to: position)
    }
    #endif
}

#if os(tvOS)
/// The object audio's tuning with the remote: pickers and steps instead of
/// the other platforms' sliders. Every change applies live and is saved.
struct TVFilmSoundSettings: View {
    @Bindable private var session = FilmSession.shared

    /// Room dimensions (half-width, half-depth, ceiling above the ears).
    private enum RoomSize: String, CaseIterable, Identifiable {
        case small = "Small", medium = "Medium", large = "Large"
        var id: String { rawValue }
        var title: String {
            switch self {
            case .small: String(localized: "Small", comment: "Room size")
            case .medium: String(localized: "Medium", comment: "Room size")
            case .large: String(localized: "Large", comment: "Room size")
            }
        }
        var dimensions: SIMD3<Float> {
            switch self {
            case .small: SIMD3(1.5, 1.8, 1.2)
            case .medium: SIMD3(2.0, 2.5, 1.6)
            case .large: SIMD3(3.0, 3.5, 2.2)
            }
        }
    }

    private static let reverbLevels: [(title: String, db: Float)] = [
        (String(localized: "Off", comment: "Reverb level"), -40), (String(localized: "Low", comment: "Reverb level"), -24),
        (String(localized: "Medium", comment: "Reverb level"), -12), (String(localized: "High", comment: "Reverb level"), -6),
        (String(localized: "Very High", comment: "Reverb level"), -2),
    ]
    private static let bassLevels: [Float] = [-12, -6, -3, 0, 3, 6]

    var body: some View {
        @Bindable var player = session.player
        NavigationStack {
            Form {
                Section {
                    Picker("Room", selection: $player.reverbPreset) {
                        ForEach(RAVEReverbPreset.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Reverb", selection: $player.reverbDB) {
                        ForEach(Self.reverbLevels, id: \.db) { Text($0.title).tag($0.db) }
                        if !Self.reverbLevels.contains(where: { $0.db == player.reverbDB }) {
                            Text(String(format: "%.0f dB", player.reverbDB)).tag(player.reverbDB)
                        }
                    }
                    Picker("Room Size", selection: roomSize) {
                        ForEach(RoomSize.allCases) { Text($0.title).tag(Optional($0)) }
                        if roomSize.wrappedValue == nil { Text(String(localized: "film.roomSize.custom", defaultValue: "Custom", comment: "Room size picker: a room size that matches no preset")).tag(RoomSize?.none) }
                    }
                } footer: {
                    Text("The room the film's sound plays in: its reverb and how far away its speakers seem.")
                }
                Section {
                    Picker("Bass", selection: $player.lfeGainDB) {
                        ForEach(Self.bassLevels, id: \.self) { Text(String(format: "%+.0f dB", $0)).tag($0) }
                        if !Self.bassLevels.contains(player.lfeGainDB) {
                            Text(String(format: "%+.0f dB", player.lfeGainDB)).tag(player.lfeGainDB)
                        }
                    }
                    Toggle("Head Tracking", isOn: $session.headTracking)
                    Button("Recenter") { session.recenterRequest += 1 }
                        .disabled(!session.headTracking)
                } footer: {
                    Text("Head tracking keeps the sound at the TV as you turn your head, on AirPods that support it. Recenter while facing the TV if the sound drifts to one side; it also recentres whenever you resume playback.")
                }
                Section {
                    LabeledContent("Picture Offset", value: String(format: "%+.0f ms", player.avOffsetMs))
                    HStack {
                        Button("Earlier") { player.avOffsetMs -= 10 }
                        Button("Later") { player.avOffsetMs += 10 }
                        Button("Reset") { player.avOffsetMs = 0 }
                    }
                } footer: {
                    Text("Moves the picture against the sound if speech looks out of step.")
                }
                if session.subtitles.selected != nil {
                    Section("Subtitles") { SubtitleDelayControl(controller: session.subtitles) }
                }
                if !player.video.offeredPictureHeights.isEmpty {
                    Section("Picture") { FilmPictureQualityPicker(player: player.video) }
                }
                Section("Objects") { FilmObjectMapPanel(player: player) }
            }
            .navigationTitle("Sound")
        }
        .onChange(of: player.reverbPreset) { session.saveSound() }
        .onChange(of: player.reverbDB) { session.saveSound() }
        .onChange(of: player.lfeGainDB) { session.saveSound() }
        .onChange(of: player.avOffsetMs) { session.saveSound() }
        .onChange(of: session.headTracking) { session.saveSound() }
    }

    private var roomSize: Binding<RoomSize?> {
        let player = session.player
        return Binding {
            let current = SIMD3(player.roomHalfWidth, player.roomHalfDepth, player.roomHeight)
            return RoomSize.allCases.first { simd_length($0.dimensions - current) < 0.01 }
        } set: { size in
            guard let size else { return }
            player.roomHalfWidth = size.dimensions.x
            player.roomHalfDepth = size.dimensions.y
            player.roomHeight = size.dimensions.z
            session.saveSound()
        }
    }
}
#endif

/// The FilmPlayer adapter for the same controls used by general videos and
/// Raven. It samples the timebase; a scrub preview lives in the SDK controls.
///
/// On the strip, by priority (0 stays longest as it narrows): 0 View Mode
/// and Picture Quality, 1 Audio, Audio Quality, Subtitles and Speed, 2
/// Recenter Audio; then the pinned Cinema button and More, which holds what
/// the strip had no room for, convergence and subtitle timing nudged in
/// place, and Sound and Picture. tvOS keeps the stacked bar, all of it on
/// the bar.
struct FilmTransport: View {
    let player: FilmPlayer
    /// Closes the player after its film was sent to another device (outside visionOS windows).
    @Environment(\.dismiss) private var dismissPresentation
    #if os(visionOS)
    @DismissWindowProxy private var dismissWindow
    #endif
    var stereoEnabled = false
    var onToggle3D: (() -> Void)?
    /// Smooth Motion's state while AI 3D plays (nil hides the row).
    var smoothMotion: Bool?
    var onToggleSmoothMotion: () -> Void = {}
    /// Whether AI 3D is at full resolution; nil where the switch changes nothing.
    var ai3DFullResolution: Bool?
    var onToggleFullResolution: () -> Void = {}
    /// Skippable stretches, marked under the scrubber.
    var markedRanges: [ClosedRange<Double>] = []
    var scrubPreview: RAVEScrubPreviewLoader?
    /// The strip's width on visionOS (the window's, within limits).
    var width: CGFloat?
    /// A menu, popover or sheet opened or closed, by name ("More", "Cinema").
    var onModalChanged: (String, Bool) -> Void = { _, _ in }
    /// Bumped by the host to close the More popover.
    var menuDismissal = 0
    /// Any touch of the controls, so auto-hide can restart its countdown.
    var onInteraction: () -> Void = {}
    /// A scrub holding the controls up (true) or done.
    var onHold: (Bool) -> Void = { _ in }
    @Bindable private var session = FilmSession.shared
    @Environment(AppModel.self) private var appModel
    /// The playhead while a menu is open (`menuOpen`); otherwise the strip's
    /// timeline reads the film's clock itself, four times a second, and the
    /// rest of the bar doesn't re-render with it (`RAVEPlayerClock`).
    @State private var now = 0.0
    /// One of the bar's menus is open: the bar then reads nothing that moves
    /// (the clock is held at `now`, the buffered position isn't read),
    /// since every update re-renders and re-lays out the bar, and an open
    /// visionOS menu redrew with it each time (device, 2026-10-08).
    @State private var openMenus: Set<String> = []
    private var menuOpen: Bool { !openMenus.isEmpty }
    @State private var showsSound = false
    #if !os(tvOS)
    @OpenWindowProxy private var openWindow
    #endif

    /// Under the volume slider, as in the video window.
    private var volumeAccessory: AnyView {
        AnyView(VStack(alignment: .leading, spacing: 0) {
            FilmStableAudioToggle(player: player)
            #if !os(tvOS)
            if appModel.videoAutoplayMuted {
                MuteOnOpenNote(openVideoSettings: openVideoSettings)
                    .padding(.top, 28)
            }
            #endif
        })
    }

    #if !os(tvOS)
    private func openVideoSettings() {
        #if os(iOS)
        // The film is a sheet or cover over the one main window.
        dismissPresentation()
        appModel.pendingSettings = PendingSettings(page: .videos, opensNewWindow: false)
        #else
        appModel.pendingSettings = PendingSettings(page: .videos, opensNewWindow: true)
        #endif
        appModel.showMainWindow(openWindow: openWindow)
    }
    #endif

    var body: some View {
        RAVEPlayerControls(
            // While a menu is open the bar reads nothing that moves (see `menuOpen`):
            // the buffered position updates twice a second too.
            state: RAVEPlayerControlState(currentTime: now, duration: player.duration,
                bufferedUntil: now, isPlaying: player.isPlaying, isMuted: player.isMuted,
                volume: Double(player.volume), details: pictureDetails, markedRanges: markedRanges),
            clock: menuOpen ? nil : RAVEPlayerClock(refresh: .milliseconds(250)) { [player] in
                (player.currentTime, player.video.bufferedUntil)
            },
            togglePlayback: { player.isPlaying ? player.pause() : player.play() },
            seek: { player.seek(to: $0) }, toggleMute: { player.isMuted.toggle() },
            onInteraction: onInteraction,
            onScrubbingChanged: onHold,
            layout: Self.layout,
            onMenuChanged: { onModalChanged("More", $0) },
            setVolume: { value in
                player.volume = Float(value)
                PlayerVolume.saved = value
            },
            menuDismissal: menuDismissal,
            pinned: cinemaButton,
            volumeAccessory: volumeAccessory,
            scrubPreview: scrubPreview
        ) {
            PlayerAccessoryLayout { room in
                playbackItems(onBar: true, room: room)
                // A bar with no More (tvOS) keeps it on the bar.
                if room == .max { soundAndPictureButton }
            } menu: { room in
                if room < 2, hasPlaybackItems(above: room) {
                    PlayerPopoverSectionHeader(String(localized: "Playback", comment: "Section header in the player's More menu"))
                    playbackItems(onBar: false, room: room)
                    Divider()
                }
                PlayerPopoverSectionHeader(String(localized: "Sound and Picture"))
                #if os(visionOS)
                if stereoEnabled, session.stereoIsPacked {
                    // The film's own pair: where its depth sits, and its eyes.
                    PlayerStepRow(title: String(localized: "Depth Position"),
                                  value: Self.depthPositionText(session.stereoSettings.packedDepthShift),
                                  decrease: { nudgeDepthPosition(-0.0025) }, increase: { nudgeDepthPosition(0.0025) })
                    Toggle("Swap Eyes", isOn: $session.stereoEyesReversed)
                } else if stereoEnabled {
                    PlayerStepRow(title: String(localized: "Convergence", comment: "Stereo 3D setting: where the two eyes' pictures meet"),
                                  value: String(format: "%.2f", session.stereoSettings.convergence),
                                  decrease: { nudgeConvergence(-0.05) }, increase: { nudgeConvergence(0.05) })
                }
                #endif
                soundAndPictureButton
                #if os(visionOS)
                if room < 3 {
                    Divider()
                    PlayerPopoverSectionHeader(String(localized: "Window", comment: "Section header in the player's More menu"))
                    homeButton
                }
                #endif
            }
        }
        .frame(width: width)
        .sheet(isPresented: $showsSound) {
            #if os(tvOS)
            TVFilmSoundSettings()
            #else
            FilmAdjustmentsView()
                .toolbar { Button("Done") { showsSound = false } }
            #endif
        }
        .onChange(of: showsSound) { _, showing in
            onModalChanged("Sound and Picture", showing)
            if !showing { session.saveSound() }
        }
        // The host closes every menu with this; a menu that never reported
        // closing mustn't leave the clock stopped.
        .onChange(of: menuDismissal) { openMenus = [] }
        // Held where it was when a menu opened.
        .onChange(of: menuOpen, initial: true) { _, open in
            if open { now = player.currentTime }
        }
    }

    /// The Cinema button, kept on the bar; elsewhere the system's Picture in Picture.
    private var cinemaButton: AnyView? {
        #if os(visionOS)
        AnyView(AudioEQMenu(cinema: (.film, true), dismissal: menuDismissal,
                            onOpenChanged: { onModalChanged("Sound & Cinema", $0) }))
        #else
        let pip = session.pictureInPicture
        guard pip.isPossible || pip.isActive else { return nil }
        return AnyView(Button {
            pip.toggle()
        } label: {
            Label(pip.isActive ? "Exit Picture in Picture" : "Picture in Picture",
                  systemImage: pip.isActive ? "pip.exit" : "pip.enter")
                .ravePlayerAccessoryLabel()
        }
        .help(pip.isActive ? "Bring the picture back into the player" : "Float the picture over other apps")
        .accessibilityIdentifier("player.pictureInPicture"))
        #endif
    }

    /// A 3D film plays its own two eyes; a 2D one gets AI 3D.
    private var isStereoFilm: Bool { session.stereoFormat != nil }
    private var stereoMode: String { isStereoFilm ? "3D" : String(localized: "AI 3D") }

    /// 2D or 3D, the bar's badge naming the one in force, as in the video
    /// window; picking the other switches.
    private func viewModeMenu(toggle: @escaping () -> Void) -> some View {
        PlayerChoiceMenu(title: String(localized: "View Mode"), systemImage: isStereoFilm ? "view.3d" : "wand.and.sparkles",
                         badge: stereoEnabled ? stereoMode : "2D", badgeIsActive: stereoEnabled,
                         onOpenChanged: { menuChanged("View Mode", $0) }) { close in
            ForEach([false, true], id: \.self) { stereo in
                Button {
                    close()
                    if stereo != stereoEnabled { toggle() }
                } label: {
                    PlayerChoiceRow(stereo ? stereoMode : "2D", isChecked: stereo == stereoEnabled)
                }
            }
            if let smoothMotion {
                Divider()
                Button {
                    close()
                    onToggleSmoothMotion()
                } label: {
                    PlayerChoiceRow("Smooth Motion", isChecked: smoothMotion)
                }
            }
            if let ai3DFullResolution, !isStereoFilm {
                Divider()
                Button {
                    close()
                    onToggleFullResolution()
                } label: {
                    PlayerChoiceRow("AI 3D at Full Resolution", isChecked: ai3DFullResolution)
                }
            }
            #if os(visionOS)
            // A flat film's AI 3D runs on a real-time depth model, the video
            // window's choice (changing it reloads the model under a playing
            // 3D picture, `realtimeDepthModelName`). A 3D film has both eyes
            // and needs none.
            if !isStereoFilm {
                DepthModelPickerRows(role: .realtime, close: close)
                DepthModelDownloadRows()
            }
            #endif
        }
        .accessibilityIdentifier("player.viewMode")
    }

    /// "1920×1080 · 23.976 fps" for the picture tier playing; twice the rate while Smooth Motion
    /// doubles it, which is what the screen is shown.
    private var pictureDetails: String? {
        guard let format = player.video.format else { return nil }
        let size = CMVideoFormatDescriptionGetDimensions(format)
        guard size.width > 0, size.height > 0 else { return nil }
        return VideoPictureFormat(width: Int(size.width), height: Int(size.height),
                                  framesPerSecond: shownFrameRate).summary
    }

    /// The source rate, or twice it while Smooth Motion doubles the picture (visionOS).
    private var shownFrameRate: Double? {
        #if os(visionOS)
        player.video.frameRate.map { $0 * (player.video.doublesFrameRate ? 2 : 1) }
        #else
        player.video.frameRate
        #endif
    }

    /// The playback choices, each at its priority: on the bar (`onBar`) the
    /// ones up to `room`, in More the ones above it.
    @ViewBuilder private func playbackItems(onBar: Bool, room: Int) -> some View {
        let shows = { (priority: Int) in onBar ? priority <= room : priority > room }
        if shows(0) {
            if let onToggle3D {
                viewModeMenu(toggle: onToggle3D)
            }
            if !player.video.offeredPictureHeights.isEmpty {
                FilmPictureQualityMenu(player: player.video, onOpenChanged: { menuChanged("Picture Quality", $0) })
            }
        }
        if shows(1) {
            if player.audioTracks.count > 1 {
                FilmAudioTrackMenu(player: player, onOpenChanged: { menuChanged("Audio", $0) })
            }
            if player.audioEncoding != nil {
                ObjectAudioQualityMenu(player: player, onOpenChanged: { menuChanged("Audio Quality", $0) })
            }
            if session.subtitles.offersMenu {
                SubtitleMenu(controller: session.subtitles, onOpenChanged: { menuChanged("Subtitles", $0) })
            }
            PlaybackSpeedMenu(speed: player.speed, onOpenChanged: { menuChanged("Speed", $0) }) { speed in
                player.setSpeed(speed)
            }
            // The film's objects and room are always reached, so no coverage to report.
            #if !os(visionOS)
            AudioEQMenu(onOpenChanged: { menuChanged("Equalizer", $0) })
            #endif
            SleepTimerMenu(onOpenChanged: { menuChanged("Sleep Timer", $0) })
            DirectHandoffMenu(transfer: PeerVideoTransfer(
                makePayload: {
                    guard let item = session.loadedItem, !item.id.hasPrefix("local:") else { return nil }
                    return .libraryItem(id: item.id, title: item.name, positionSeconds: player.currentTime)
                },
                pause: {
                    guard player.isPlaying else { return false }
                    player.pause()
                    return true
                },
                resume: { player.play() },
                stop: {
                    player.pause()
                    #if os(visionOS)
                    dismissWindow()
                    #else
                    dismissPresentation()
                    #endif
                }
            ))
        }
        if shows(2) {
            recenterButton
        }
        #if os(visionOS)
        // The video window's Gallery button, at its priority (3): on the strip
        // with room to spare, otherwise under More's Window header.
        if onBar, shows(3) {
            homeButton
        }
        #endif
    }

    #if os(visionOS)
    private var homeButton: some View {
        PlayerHomeButton(title: String(localized: "Videos", comment: "Button that shows the app's home screen"), help: String(localized: "Show the app's home screen")) {
            appModel.showMainWindow(openWindow: openWindow)
        }
    }
    #endif

    /// Whether More has any playback choice the strip had no room for.
    private func hasPlaybackItems(above room: Int) -> Bool {
        // Speed (1) is always there; Recenter (2) only while tracking.
        room < 1 || (room < 2 && canRecenter)
    }

    private var canRecenter: Bool {
        #if os(iOS) || os(macOS)
        session.headTracking && HeadphoneHeadTracker.shared.isTracking
        #elseif os(tvOS)
        session.headTracking && player.audio != nil
        #else
        false
        #endif
    }

    @ViewBuilder private var recenterButton: some View {
        #if os(iOS) || os(macOS)
        if canRecenter {
            Button { HeadphoneHeadTracker.shared.recenter() } label: {
                Label("Recenter Audio", systemImage: "scope").ravePlayerAccessoryLabel()
            }
            .help("Recenter audio while facing the picture")
        }
        #elseif os(tvOS)
        if canRecenter {
            Button { session.recenterRequest += 1 } label: {
                Label("Recenter Audio", systemImage: "scope").ravePlayerAccessoryLabel()
            }
        }
        #endif
    }

    private var soundAndPictureButton: some View {
        Button {
            #if os(visionOS)
            openWindow(id: FilmAdjustmentsView.windowID)
            #else
            showsSound = true
            #endif
        } label: {
            Label("Sound and Picture…", systemImage: "slider.horizontal.3").ravePlayerAccessoryLabel()
        }
        .help("Sound and picture adjustments")
    }

    #if os(visionOS)
    private func nudgeConvergence(_ delta: Double) {
        session.stereoSettings.convergence = min(max(session.stereoSettings.convergence + delta, 0), 1)
    }

    private func nudgeDepthPosition(_ delta: Double) {
        let range = Pseudo3DSettings.packedDepthShiftRange
        let next = (session.stereoSettings.packedDepthShift + delta) * 10_000
        session.stereoSettings.packedDepthShift = min(max(next.rounded() / 10_000, range.lowerBound), range.upperBound)
    }

    /// "As mastered", "Back 1.0%", "Forward 0.5%": the shift as a share of the picture's width.
    static func depthPositionText(_ shift: Double) -> String {
        guard abs(shift) >= 0.0001 else { return String(localized: "As Mastered", comment: "Depth position of a 3D film: unchanged") }
        let percent = String(format: "%.2g%%", abs(shift) * 100)
        return shift > 0
            ? String(localized: "Back \(percent)", comment: "Depth position moved back by a share of the picture width, e.g. Back 1%")
            : String(localized: "Forward \(percent)", comment: "Depth position moved forward by a share of the picture width, e.g. Forward 1%")
    }
    #endif

    private func menuChanged(_ name: String, _ open: Bool) {
        if open { openMenus.insert(name) } else { openMenus.remove(name) }
        onModalChanged(name, open)
    }

    #if os(tvOS)
    private static var layout: RAVEPlayerControlsLayout { .stacked }
    #else
    private static var layout: RAVEPlayerControlsLayout { .strip }
    #endif
}

private struct FilmStableAudioToggle: View {
    let player: FilmPlayer
    @State private var isOn = StableAudioSetting.isOn

    var body: some View {
        Toggle(isOn: Binding(
            get: { isOn },
            set: { newValue in
                isOn = newValue
                StableAudioSetting.isOn = newValue
                player.stableAudioEnabled = newValue
                AudioEQ.shared.stableAudioEnabled = newValue
            }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Stable Audio")
                Text("Clear dialogue, even volume")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        #if !os(tvOS)
        .toggleStyle(.switch)
        #endif
        .onAppear {
            let saved = StableAudioSetting.isOn
            isOn = saved
            player.stableAudioEnabled = saved
        }
        .accessibilityHint("Prefers surround when available, brings up quiet dialogue, and evens out loud scenes")
    }
}

/// A separate visionOS window: a sheet shares the stereo picture's depth
/// region and can be occluded by it. Other platforms present this as a sheet.
struct FilmAdjustmentsView: View {
    static let windowID = HypnosSceneID.id("film-adjustments")
    @Bindable private var session = FilmSession.shared

    var body: some View {
        NavigationStack {
            #if os(visionOS) || os(macOS)
            HStack(spacing: 0) {
                Form { controls }
                    .frame(minWidth: 360, idealWidth: 400, maxWidth: 440)
                Divider()
                VStack(alignment: .leading, spacing: 16) {
                    Text("Objects").font(.headline)
                    FilmObjectMapPanel(player: session.player)
                    Spacer(minLength: 0)
                }
                .padding(24)
                .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .frame(minWidth: 820, minHeight: 520)
            .navigationTitle("Sound and Picture")
            #else
            Form {
                controls
                Section("Objects") { FilmObjectMapPanel(player: session.player) }
            }
            .navigationTitle("Sound and Picture")
            #endif
        }
        .onDisappear { session.saveSound() }
    }

    @ViewBuilder private var controls: some View {
        #if os(iOS) || os(macOS)
        Section("Head Tracking") {
            Toggle("Head Tracking", isOn: $session.headTracking)
            FilmHeadTrackingRow()
        }
        #endif
        #if os(visionOS)
        if session.stereoEnabled, session.stereoIsPacked {
            Section("3D") {
                LabeledContent("Depth Position", value: FilmTransport.depthPositionText(session.stereoSettings.packedDepthShift))
                Slider(value: $session.stereoSettings.packedDepthShift, in: Pseudo3DSettings.packedDepthShiftRange)
                Text("Moves the whole film behind the window (right) or toward you (left); the middle is the film as mastered.")
                    .font(.caption)
                Button("As Mastered") { session.stereoSettings.packedDepthShift = 0 }
                    .disabled(session.stereoSettings.packedDepthShift == 0)
                Toggle("Swap Eyes", isOn: $session.stereoEyesReversed)
                Text("For a film whose depth looks inside out: near things far and far things near.")
                    .font(.caption)
            }
        } else if session.stereoEnabled {
            Section("3D") {
                Slider(value: $session.stereoSettings.convergence, in: 0...1)
                Text("Convergence: higher pushes the scene back; at 1 nothing crosses the window frame.")
                    .font(.caption)
            }
        }
        #endif
        // The timing offset is in the player's Subtitles menu.
        #if os(visionOS)
        if session.subtitles.selected != nil {
            Section("Subtitles") {
                if session.stereoEnabled { StereoSubtitleSettings(subtitles: session.subtitles) } else { FlatSubtitleSettings() }
            }
        }
        #endif
        if !session.player.video.offeredPictureHeights.isEmpty {
            Section("Picture") { FilmPictureQualityPicker(player: session.player.video) }
        }
        Section("Room") { FilmRoomPicker() }
        Section("Sound") { FilmTuning() }
        Section { FilmTelemetry(player: session.player) } header: { Text(verbatim: "Telemetry") }
    }
}

/// The room the film plays in on a RealityKit stage: the system's acoustics
/// (on visionOS, the room the wearer is in, which a window can't change) or
/// one of `FilmRoomReverb`'s. The Reverb slider sets how much of either.
struct FilmRoomPicker: View {
    @Bindable private var session = FilmSession.shared

    private enum Choice: Hashable {
        case system
        case preset(RAVEReverbPreset)
    }

    var body: some View {
        let player = session.player
        let choice = Binding<Choice> {
            player.roomSource == .system ? .system : .preset(player.reverbPreset)
        } set: { choice in
            switch choice {
            case .system:
                player.roomSource = .system
            case .preset(let preset):
                player.roomSource = .virtual
                player.reverbPreset = preset
            }
            session.saveSound()
        }
        Picker("Room", selection: choice) {
            #if os(visionOS)
            Text("Your Room").tag(Choice.system)
            #else
            Text("System").tag(Choice.system)
            #endif
            ForEach(RAVEReverbPreset.allCases) { preset in
                Text(preset == .none ? String(localized: "Open Air", comment: "Film room: no room reverb at all") : preset.title).tag(Choice.preset(preset))
            }
        }
        #if os(visionOS)
        Text("Your Room is how visionOS hears the room you're in. The others replace it with a room of the film's own; Open Air has none.")
            .font(.caption)
        #endif
    }
}

struct FilmTuning: View {
    @Bindable private var session = FilmSession.shared

    var body: some View {
        @Bindable var player = session.player
        Group {
            slider("Master", value: $player.masterGainDB, in: -24 ... 12, unit: "dB")
            slider("LFE", value: $player.lfeGainDB, in: -24 ... 10, unit: "dB")
            slider("Reverb", value: $player.reverbDB, in: -40 ... 0, unit: "dB")
            slider("Room half-width", value: $player.roomHalfWidth, in: 0.5 ... 5, unit: "m")
            slider("Room half-depth", value: $player.roomHalfDepth, in: 0.5 ... 5, unit: "m")
            slider("Ceiling above ears", value: $player.roomHeight, in: 0 ... 3, unit: "m")
            #if os(visionOS)
            Toggle("Follow the window's distance", isOn: Binding {
                session.listenerDistanceAuto
            } set: { auto in
                // Manual starts where the guess was, so the sound doesn't jump.
                if !auto { session.listenerDistance = min(max(session.listenerPlacement.metres(windowScale: session.windowScale), 0.3), 12) }
                session.listenerDistanceAuto = auto
            })
            if session.listenerDistanceAuto {
                Text(String(format: String(localized: "You, in front of the window: about %.1f m (window scaled ×%.2f)"),
                            session.listenerPlacement.metres(windowScale: session.windowScale), session.windowScale))
                    .font(.caption)
            } else {
                slider("You, in front of the window", value: $session.listenerDistance, in: 0.3 ... 12, unit: "m")
            }
            if Cinema.shared.hostsFilmSound {
                Text("Cinema is open: the sound is placed around your head, so these are a fallback.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            CinemaSettings()
            #endif
            VStack(alignment: .leading, spacing: 2) {
                Text(String(format: String(localized: "Picture offset: %+.0f ms"), player.avOffsetMs)).font(.caption)
                #if !os(tvOS)
                Slider(value: $player.avOffsetMs, in: -300 ... 300, step: 10)
                #endif
            }
            Toggle(isOn: $player.flattenHeights) { Text(verbatim: "Flatten heights (A/B vs no height)") }
        }
    }

    // Not reachable on tvOS — this view is only built from the visionOS
    // ornament section and the iOS Form tool sheet, never the tvOS film
    // player (see TVFilmPlayerView) — but `Slider` still has to typecheck
    // for a tvOS build of the module.
    private func slider(_ title: LocalizedStringResource, value: Binding<Float>, in range: ClosedRange<Float>, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: "\(String(localized: title)): \(String(format: "%.1f", value.wrappedValue)) \(unit)").font(.caption)
            #if !os(tvOS)
            Slider(value: value, in: range)
            #endif
        }
    }
}

#if os(iOS) || os(macOS)
/// Status, Recenter and latency prediction for the AirPods head tracking.
struct FilmHeadTrackingRow: View {
    @Bindable private var tracker = HeadphoneHeadTracker.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tracker.status)
                    Text(String(format: "yaw %+.0f°  pitch %+.0f°", tracker.yawDegrees, tracker.pitchDegrees))
                        .font(.caption.monospaced())
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button("Recenter") { tracker.recenter() }
                    .buttonStyle(.bordered)
                    .disabled(!tracker.isTracking)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "Prediction: \(Int(tracker.predictionMs)) ms (route reports \(Int(tracker.reportedLatencyMs)) ms)")
                    .font(.caption)
                HStack {
                    Slider(value: $tracker.predictionMs, in: 0 ... 400, step: 10)
                    Button("Default") { tracker.useReportedLatency() }
                        .buttonStyle(.bordered)
                }
            }
        }
    }
}
#endif

struct FilmTelemetry: View {
    let player: FilmPlayer

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            VStack(alignment: .leading, spacing: 4) {
                Text(player.video.formatSummary)
                Text(String(format: "Video: %@ · segment %d · last seek %.0f ms",
                            player.video.status, player.video.currentSegment, player.video.lastSeekLatency * 1000))
                Text(verbatim: "Audio: \(player.audioStatus) · \(player.clockReport)")
                Text(String(format: "Output latency %.0f ms · skew %@", player.outputLatency * 1000,
                            player.scheduledSkewMs.map { String(format: "%+.0f ms", $0) } ?? "—"))
            }
            .font(.caption.monospaced())
            .foregroundColor(.secondary)
            .selectableText()
        }
    }
}


/// What the film window shows before its first picture: an opaque plate (the
/// window was see-through, with only a small glass card in it) carrying the
/// title, an animated bar and how long it has been. Shown after a moment, so a
/// seek that primes at once never flashes it.
private struct FilmPictureLoadingCard: View {
    let decodesOnDevice: Bool
    let title: String?
    let cornerRadius: CGFloat
    @State private var shown = false
    @State private var expired = false
    @State private var started = Date()

    var body: some View {
        ZStack {
            if shown, !expired {
                ZStack {
                    Rectangle().fill(.black.opacity(0.88))
                    VStack(spacing: 18) {
                        if let title {
                            Text(title)
                                .font(.title3.weight(.semibold))
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                        }
                        IndeterminateBar()
                            .frame(width: 260, height: 6)
                        TimelineView(.periodic(from: started, by: 1)) { context in
                            let seconds = Int(context.date.timeIntervalSince(started))
                            VStack(spacing: 4) {
                                Text(decodesOnDevice ? "Decoding the 3D picture on this device…" : "Loading the picture…")
                                    .font(.headline)
                                Text(seconds >= 6
                                     ? "\(seconds) s — the first picture is read from the server, which can take a while."
                                     : "Just a moment")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(32)
                }
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .task {
            started = Date()
            try? await Task.sleep(for: .milliseconds(250))
            withAnimation(.easeInOut(duration: 0.25)) { shown = true }
            // Never cover a picture for good if a signal doesn't come.
            try? await Task.sleep(for: .seconds(90))
            withAnimation(.easeInOut(duration: 0.25)) { expired = true }
        }
    }
}

/// A bar with a segment sweeping along it, for work with no known length.
private struct IndeterminateBar: View {
    var body: some View {
        TimelineView(.animation) { context in
            let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
            GeometryReader { geo in
                let segment = geo.size.width * 0.35
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.18))
                    Capsule().fill(.white.opacity(0.9))
                        .frame(width: segment)
                        .offset(x: (geo.size.width + segment) * phase - segment)
                }
                .clipShape(Capsule())
            }
        }
    }
}
