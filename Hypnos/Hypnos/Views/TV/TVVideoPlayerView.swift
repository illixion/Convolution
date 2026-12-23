/*
 Hypnos - tvOS fullscreen video player

 `AVPlayerViewController` rather than the native Metal path used elsewhere
 in the app: on tvOS it already gives the platform's own transport UI,
 scrubbing, and Menu-button dismissal for free, which is exactly the 10-foot
 experience this needs and none of `VideoWindowView`'s ornament/gesture
 machinery is built for a remote anyway (see `Hypnos/CLAUDE.md` "tvOS").

 There is no WebKit fallback on tvOS (`Hypnos/CLAUDE.md` "tvOS"), so this
 plays through AVFoundation only — but it does follow the same two moves the
 other players make before handing AVFoundation a URL:

 1. **Auth.** Every AVFoundation path in this app goes through
    `MediaAuthorization.shared.asset(for:)` (Hypnos commit ea220b7) so a
    Stash server behind a login, or Nextcloud's Basic auth, doesn't 401 —
    building a bare `AVPlayerItem(url:)` here would silently break exactly
    those two sources.
 2. **Stream-URL strategy.** `GalleryVideo.streamURL` is the original file;
    `NativeVideoDecodeProbe` decides whether AVFoundation can actually open
    it (VP9 in MP4 may now decode thanks to the supplemental decoder
    registered at launch — see `HypnosApp.init` — but WebM containers still
    can't). When it can't, and unlike the WebKit-based players elsewhere,
    there is no second player tier here — the *only* fallback is Stash's
    live HLS transcode (`GalleryVideo.transcodeStreamURL`). A source with
    neither simply can't play on tvOS; the view reports that rather than
    presenting a stuck black screen.

 A Photos-sourced video is a `photos-asset:///` identity, not something
 AVPlayer can open at all, so it is resolved to a real file URL first via
 `PhotosAssetStore`, the same as `VideoWindowModel.resolvePlaybackRenderer`.

 Subtitles are the app's own, as in every other player: a
 `SubtitleController` over `SubtitleSource.forVideo` (a Jellyfin item's
 streams, a Stash scene's captions, a local file's sidecars), drawn in the
 player's `contentOverlayView` so they sit inside the picture and under the
 transport bar, and picked from a Subtitles menu in the transport bar.
 AVKit has nothing to offer for most of these anyway: a Jellyfin remux's
 HLS carries no subtitle renditions.

 A YouTube video starts in YouTube's stereo and moves to its 5.1 track when
 YouTube lets that play (`YouTubeSurroundSwap`): the view changes the URL,
 and the player swaps the new item in at the playhead. If it fails, the view
 changes it back to the stereo master.
 */

#if os(tvOS)

import AVKit
import RAVEMedia
import DebugTrace
import GeneratedCaptions
import SwiftUI

struct TVVideoPlayerView: View {
    let video: GalleryVideo

    /// A cap on what an adaptive stream may pick: YouTube's saved quality
    /// while its renditions are unknown (once read, a chosen size plays a
    /// copy of the master holding only it). Other sources aren't capped.
    private var maximumResolution: CGSize {
        #if HYPNOS_YOUTUBE
        if quality.isYouTube, !quality.offersChoice {
            return YouTubeQuality.maximumResolution(height: YouTubeQuality.preferred.height)
        }
        #endif
        return .zero
    }
    /// Optional periodic (position, duration, paused) callback — a no-op
    /// for every existing caller (`TVVideosTabView`'s plain
    /// `TVVideoPlayerView(video:)`); the Library tab wires it to
    /// `GenericProgressReporter` for a Jellyfin-sourced video.
    var onProgress: (Double, Double, Bool) -> Void = { _, _, _ in }
    /// Where to start, in seconds (the Library's Resume); nil plays from
    /// the beginning.
    var startSeconds: Double?
    /// Called once when playback reaches the end (the Library autoplays the
    /// next episode from here). Nil leaves the player on its last frame.
    var onPlayedToEnd: (() -> Void)?
    /// Whether playback starts out looping. On for the Videos tab's clips; off
    /// for YouTube and Library titles, which play once (and, for episodes,
    /// continue to the next). The player's Loop menu item changes it per run.
    var loops = false
    /// The speed playback starts at (the Library carries the last one to the
    /// next episode), and what is told when the viewer picks another.
    var initialSpeed: Double = 1
    var onSpeedChange: (Double) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var appModel
    @State private var resolvedURL: URL?
    /// What the remux playing was opened from, for the file's own subtitles.
    @State private var remuxSource: URL?
    /// The remux's master playlist was refused and its single-stream (muxed) one was tried.
    @State private var triedMuxedRemux = false
    /// The remux's format stated to the TV before its master loads (see `stateDisplayCriteriaFirst`).
    @State private var earlyCriteria = RAVEDisplayCriteriaStatement()
    /// What the TV should switch to for a remuxed HDR picture (see `MatroskaRemuxService.displayCriteria`).
    @State private var displayCriteria: AVDisplayCriteria?
    #if HYPNOS_YOUTUBE
    /// While surround plays: what played before it, where a failed swap
    /// goes back to when YouTube's own master can't be cut again.
    @State private var stereoURL: URL?
    /// A rendition's HDR copy failed once already: the next failure is real.
    @State private var droppedHDR = false
    /// The master composed from the video's files failed and YouTube's own was tried.
    @State private var droppedDirect = false
    #endif
    /// The transport bar's Quality menu: a Library title's levels, or a
    /// YouTube video's renditions.
    @State private var quality: TVPlayerQuality
    /// A Stash scene's rating, for the transport bar's Rating menu.
    @State private var rating: TVSceneRating?
    @State private var failureMessage: String?
    @State private var skipper = MediaSegmentSkipper()
    @State private var subtitles = SubtitleController()
    /// What the player's Info panel shows (a swipe down while it plays).
    @State private var details: PlayerDetailsLoader
    @State private var artwork: UIImage?

    init(video: GalleryVideo, onProgress: @escaping (Double, Double, Bool) -> Void = { _, _, _ in },
         startSeconds: Double? = nil, onPlayedToEnd: (() -> Void)? = nil, loops: Bool = false,
         initialSpeed: Double = 1, onSpeedChange: @escaping (Double) -> Void = { _ in }) {
        self.video = video
        self.onProgress = onProgress
        self.startSeconds = startSeconds
        self.onPlayedToEnd = onPlayedToEnd
        self.loops = loops
        self.initialSpeed = initialSpeed
        self.onSpeedChange = onSpeedChange
        _details = State(initialValue: PlayerDetailsLoader(fallback: PlayerDetails(video: video)))
        _quality = State(initialValue: TVPlayerQuality(video: video))
        _rating = State(initialValue: video.stashId.map { TVSceneRating(sceneId: $0, identity: video.identity, rating100: video.rating100) })
    }

    /// SponsorBlock's auto-skip for the tvOS player; nothing else skips by itself.
    private var autoSkipHandler: ((Double, Double) -> (segment: LibraryMediaSegment, label: String)?)? {
        #if HYPNOS_YOUTUBE
        return { [skipper] time, length in
            skipper.noteVideoDuration(length)
            return skipper.autoSkip(at: time)
        }
        #else
        return nil
        #endif
    }

    /// Where playback is, for `PlayerHandoff` (the user's own server shows it to their other devices).
    @State private var handoffPosition = HandoffPlayhead()

    var body: some View {
        Group {
            if let resolvedURL {
                TVAVPlayerViewControllerRepresentable(url: resolvedURL, startSeconds: startSeconds, loops: loops,
                                                      initialSpeed: initialSpeed, onSpeedChange: onSpeedChange,
                                                      maximumResolution: maximumResolution,
                                                      segments: skipper.segments,
                                                      autoSkip: autoSkipHandler,
                                                      details: details.details, artwork: artwork,
                                                      subtitles: subtitles,
                                                      subtitleSource: { [remuxSource] in
                                                          SubtitleSource.forVideo(video, remuxing: remuxSource)
                                                      },
                                                      videoFileName: video.fileName,
                                                      jellyfinItemId: LibraryPlaybackCoordinator.jellyfinItemId(fromVideoIdentity: video.identity),
                                                      quality: quality, rating: rating,
                                                      displayCriteria: displayCriteria,
                                                      onProgress: { position, duration, paused in
                                                          handoffPosition.value = position
                                                          onProgress(position, duration, paused)
                                                      }, onPlayedToEnd: onPlayedToEnd,
                                                      handoffTarget: { LibraryHandoff.target(forVideo: video, position: $0) },
                                                      transportBridge: handoffPosition,
                                                      onHandedOff: { dismiss() }) {
                    playbackFailed()
                }
                .ignoresSafeArea()
                // Belt-and-suspenders: `AVPlayerViewController` normally handles
                // its own Menu-button exit when *presented* modally through
                // UIKit, but here it's embedded inside a SwiftUI
                // `fullScreenCover` via a plain representable, not presented
                // itself — verify on-device/simulator that Menu dismisses this,
                // and keep this handler either way.
                .onExitCommand { dismiss() }
            } else if let failureMessage {
                ContentUnavailableView(
                    "Can't Play This Video",
                    systemImage: "exclamationmark.triangle",
                    description: Text(failureMessage)
                )
                .onExitCommand { dismiss() }
            } else {
                ProgressView("Loading…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)
                    .onExitCommand { dismiss() }
            }
        }
        .modifier(PlayerHandoff(target: { LibraryHandoff.target(forVideo: video, position: $0) },
                                playhead: { handoffPosition.current },
                                transport: PlayerTransport(
                                    title: { details.details.cornerTitle },
                                    subtitle: { details.details.cornerSubtitle },
                                    isPaused: { handoffPosition.isPaused },
                                    duration: { handoffPosition.duration },
                                    controls: LocalPlaybackControls(
                                        play: { handoffPosition.player?.play() },
                                        pause: { handoffPosition.player?.pause() },
                                        seek: { handoffPosition.player?.seek(to: CMTime(seconds: $0, preferredTimescale: 600)) },
                                        stop: {
                                            handoffPosition.player?.pause()
                                            dismiss()
                                        }))))
        .task {
            quality.onSwitch = { url in resolvedURL = url }
            await resolve()
            await quality.start()
            #if HYPNOS_YOUTUBE
            await swapInSurround()
            #endif
        }
        .onChange(of: resolvedURL, initial: true) { _, url in
            quality.streamURL = url
        }
        .onDisappear {
            quality.stop()
            earlyCriteria.update(nil, in: nil)
        }
        .onAppear { rating?.appModel = appModel }
        .task {
            await skipper.load(videoIdentity: video.identity)
        }
        .task(id: video.identity) {
            await details.load(PlayerDetailsSource(video: video), fallback: PlayerDetails(video: video),
                               video: video, stash: appModel.apiClient)
            artwork = await Self.artwork(for: details.details)
        }
    }

    /// The Info panel's picture: a Library title's still or poster, else
    /// the video's thumbnail.
    private static func artwork(for details: PlayerDetails) async -> UIImage? {
        var url = details.artworkURL
        if let item = details.libraryItem, let library = LibraryService.current() {
            url = library.imageURL(item: item, kind: item.kind == .episode ? .primary : .thumb, size: .poster)
                ?? library.imageURL(item: item, kind: .primary, size: .poster)
        }
        guard let url else { return nil }
        return try? await ImageLoader.shared.loadImage(from: url)
    }

    /// The remux's HDR master is refused (CoreMedia -17223) when it loads while the display
    /// is still in SDR: AVKit states its own criteria only after the item loads, too late
    /// (the device counts as HDR-eligible all along; measured 2026-11-29, Spectre). This
    /// states the remux's own format first and waits for the TV's mode switch, if one
    /// starts, so the master loads into the HDR mode and keeps its audio menu.
    @MainActor private func stateDisplayCriteriaFirst(for source: URL) async {
        guard let criteria = MatroskaRemuxService.shared.displayCriteria(for: source),
              let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                  .flatMap(\.windows).first(where: \.isKeyWindow) else { return }
        let manager = window.avDisplayManager
        earlyCriteria.update(criteria, in: window)
        // A switch starts a moment after the statement and takes a few seconds (the TV blanks).
        var waited = 0.0
        var switching = false
        while waited < 8 {
            try? await Task.sleep(for: .milliseconds(100))
            waited += 0.1
            if manager.isDisplayModeSwitchInProgress { switching = true }
            else if switching || waited >= 1 { break }
        }
        AppLogger.videoWindow.info("[tvOS] display criteria stated first: \(switching ? "mode switched" : "no switch needed", privacy: .public) after \(waited, format: .fixed(precision: 1), privacy: .public) s")
    }

    private func resolve() async {
        var source = video.streamURL

        if PhotosAssetURL.isPhotosAsset(source) {
            guard let playable = await PhotosAssetStore.shared.playableURL(for: source) else {
                failureMessage = String(localized: "This video is no longer available in Photos.", comment: "Apple TV video playback error")
                return
            }
            source = playable
            // A resolved Photos file plays directly — nothing to authenticate
            // and no server transcode to fall back to.
            resolvedURL = source
            return
        }

        let authenticated = MediaAuthorization.shared.authorizedURL(source)
        if await NativeVideoDecodeProbe.canPlayNatively(url: authenticated) {
            AppLogger.videoWindow.info("[tvOS] playing original: \(authenticated.loggableDescription)")
            #if HYPNOS_YOUTUBE
            // The master's renditions, and the saved size's copy of it.
            if quality.isYouTube {
                resolvedURL = await quality.adoptYouTubeMaster(authenticated)
                return
            }
            #endif
            resolvedURL = authenticated
            return
        }

        // An MKV/WebM the player can't open, remuxed to HLS on the device
        // (lossless, ahead of the server's transcode). A Library title only
        // when it plays the file itself, not a stream Jellyfin made for it.
        if LibraryPlaybackCoordinator.jellyfinItemId(fromVideoIdentity: video.identity) == nil
            || JellyfinLibrary.isFileStream(source),
           let remuxed = await MatroskaRemuxService.shared.playlistURL(for: authenticated, fileName: video.fileName) {
            AppLogger.videoWindow.info("[tvOS] playing the original remuxed to HLS")
            remuxSource = authenticated
            await stateDisplayCriteriaFirst(for: authenticated)
            resolvedURL = remuxed
            return
        }

        guard let transcode = video.transcodeStreamURL else {
            failureMessage = String(localized: "This video's format isn't supported on Apple TV, and no server transcode is available.", comment: "Apple TV video playback error")
            return
        }
        AppLogger.videoWindow.info("[tvOS] original undecodable — falling back to server transcode")
        quality.originalIsTranscode = true
        resolvedURL = MediaAuthorization.shared.authorizedURL(transcode)
    }

    /// The stream playing failed. A YouTube surround master goes back to
    /// stereo, and a size's HDR copy to SDR, before the viewer is told.
    private func playbackFailed() {
        // A remuxed HDR master AVPlayer refuses (CoreMedia -17223, whatever
        // `eligibleForHDRPlayback` said) plays from the muxed playlist: the same
        // video with the default audio in one stream, without the audio menu.
        if let source = remuxSource, !triedMuxedRemux, resolvedURL?.lastPathComponent == "master.m3u8" {
            triedMuxedRemux = true
            Task {
                if let muxed = await MatroskaRemuxService.shared.playlistURL(for: source, fileName: video.fileName, form: .muxed) {
                    AppLogger.videoWindow.info("[tvOS] the remux's master was refused; playing its muxed playlist")
                    displayCriteria = MatroskaRemuxService.shared.displayCriteria(for: source)
                    resolvedURL = muxed
                } else {
                    showFailure()
                }
            }
            return
        }
        #if HYPNOS_YOUTUBE
        if let stereoURL {
            AppLogger.youtube.error("[tvOS] The surround stream failed; back to stereo")
            self.stereoURL = nil
            Task { resolvedURL = await quality.youTubeStereoFallback() ?? stereoURL }
            return
        }
        if quality.isYouTube {
            Task {
                if !droppedHDR {
                    droppedHDR = true
                    if let sdr = await quality.youTubeDropHDR() {
                        resolvedURL = sdr
                        return
                    }
                }
                if await fallBackToYouTubeMaster() { return }
                showFailure()
            }
            return
        }
        #endif
        showFailure()
    }

    private func showFailure() {
        failureMessage = String(localized: "This video's format isn't supported on Apple TV.", comment: "Apple TV video playback error")
        resolvedURL = nil
    }

    #if HYPNOS_YOUTUBE
    /// The master composed from the video's files didn't play: once, YouTube's
    /// own master instead. False when that isn't what was playing, or it fails.
    private func fallBackToYouTubeMaster() async -> Bool {
        guard !droppedDirect, YouTubeAdaptiveStreams.isDirect(video.streamURL),
              let id = YouTubeVideoID(videoIdentity: video.identity) else { return false }
        droppedDirect = true
        AppLogger.youtube.error("[tvOS] The composed formats failed; YouTube's own master instead")
        guard let resolution = try? await YouTubeResolver.resolve(id, direct: false) else { return false }
        resolvedURL = await quality.adoptYouTubeMaster(MediaAuthorization.shared.authorizedURL(resolution.video.streamURL))
        return true
    }

    /// YouTube's 5.1, once YouTube lets it play: the player swaps it in at
    /// the playhead (the chosen size's copy of it, when one is chosen).
    private func swapInSurround() async {
        guard let playing = resolvedURL,
              let master = quality.youTubeStereoMasterURL ?? (playing.host == "127.0.0.1" ? nil : playing),
              let surround = await YouTubeSurroundSwap.surroundMaster(for: video, playing: master),
              !Task.isCancelled else { return }
        let target = await quality.adoptYouTubeMaster(surround, isSurround: true)
        guard !Task.isCancelled, resolvedURL != nil else { return }
        AppLogger.youtube.info("[tvOS] Switching to surround")
        stereoURL = resolvedURL
        resolvedURL = target
    }
    #endif
}

private struct TVAVPlayerViewControllerRepresentable: UIViewControllerRepresentable {
    /// What plays. A new one is swapped in at the playhead.
    let url: URL
    var startSeconds: Double?
    var loops = false
    var initialSpeed: Double = 1
    var onSpeedChange: (Double) -> Void = { _ in }
    /// The largest picture an adaptive stream may pick (zero: no cap).
    var maximumResolution: CGSize = .zero
    /// Offered as the player's own contextual action (Skip Intro) while
    /// the playhead is in one.
    var segments: [LibraryMediaSegment] = []
    /// Asked every tick with the playhead and the video's length: a segment to
    /// skip by itself (SponsorBlock's auto-skip categories), with its name.
    var autoSkip: ((Double, Double) -> (segment: LibraryMediaSegment, label: String)?)?
    /// What the Info panel shows (`AVPlayerItem.externalMetadata`).
    var details: PlayerDetails?
    var artwork: UIImage?
    let subtitles: SubtitleController
    /// Where the video's subtitle tracks come from; read once, when the
    /// player is made.
    var subtitleSource: @MainActor () -> SubtitleSource? = { nil }
    /// The video's own file name, for the online subtitle search's release matching.
    var videoFileName: String? = nil
    /// The Jellyfin item playing, when it is one: its server can fetch and keep subtitles for every device.
    var jellyfinItemId: String? = nil
    /// The Quality menu's model, told how the stream is doing.
    var quality: TVPlayerQuality?
    /// A Stash scene's rating, for the Rating menu.
    var rating: TVSceneRating?
    /// Stated to the window, so the TV switches to the picture's HDR or Dolby Vision mode.
    var displayCriteria: AVDisplayCriteria?
    var onProgress: (Double, Double, Bool) -> Void = { _, _, _ in }
    var onPlayedToEnd: (() -> Void)?
    var handoffTarget: (@MainActor (Double) -> LibraryHandoff.Target?)? = nil
    /// Filled with the live player for `PlayerHandoff`'s transport.
    var transportBridge: HandoffPlayhead?
    /// The title went to another device: close the player.
    var onHandedOff: () -> Void = {}
    var onPlaybackFailed: () -> Void = {}

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        // Both observers are queued/dispatched on `.main`, so `Coordinator`
        // (`@unchecked Sendable`, like the app's other cross-boundary bridge
        // types — `SendableAVAsset`, `SendableTexture`) really is only ever
        // touched there; that conformance is what lets it cross into these
        // `@Sendable` NotificationCenter/KVO closures at all.
        let coordinator = context.coordinator
        let startSeconds = startSeconds ?? 0
        coordinator.startSeconds = startSeconds
        coordinator.maximumResolution = maximumResolution
        coordinator.url = url
        coordinator.handoffTarget = handoffTarget
        coordinator.onHandedOff = onHandedOff
        let item = coordinator.makeItem(url)
        // An AVQueuePlayer so a looping clip can run through AVPlayerLooper,
        // which queues the next pass ahead of the end: no pause, no gap and
        // no transport UI popping up at the loop point.
        let player = CaptionQueuePlayer()
        controller.player = player
        if AppModel.videosOpenMuted { player.isMuted = true }
        transportBridge?.player = player
        transportBridge?.livePlayhead = { [weak coordinator, weak player] in
            guard let coordinator, let player else { return .nan }
            return coordinator.playhead(of: player)
        }
        // Now Playing is ours as well as AVKit's: with the equalizer's stream path the AVPlayer is
        // muted, and a muted player is never the Now Playing app (see `TVPlayerNowPlaying`).
        // (`updatesNowPlayingInfoCenter`, which would switch AVKit's off, doesn't exist on tvOS.)
        let nowPlaying = TVPlayerNowPlaying(player: player)
        nowPlaying.playhead = { [weak coordinator, weak player] in
            guard let coordinator, let player else { return 0 }
            return coordinator.playhead(of: player)
        }
        coordinator.nowPlaying = nowPlaying
        nowPlaying.activate()
        SleepTimer.shared.register(coordinator) { [weak player] in
            guard let player, player.rate > 0 else { return false }
            player.pause()
            return true
        }
        // The transport's Picture in Picture: the video floats over the Home
        // screen and other apps while the app plays on in the background
        // (`UIBackgroundModes` audio). Said outright rather than left to the
        // default, which has differed between AVKit's platforms.
        controller.allowsPictureInPicturePlayback = true
        // The transport bar's speed menu, with the same choices as the
        // other players. It sets the player's `defaultRate`, which `play()`
        // starts at: a loop, a looper's next copy and a swapped-in stream
        // keep the speed because each starts through `play()`.
        controller.speeds = PlaybackSpeed.choices.map { speed in
            AVPlaybackSpeed(rate: Float(speed), localizedName: speed == 1 ? "Normal (1×)" : PlaybackSpeed.label(speed))
        }
        player.defaultRate = Float(initialSpeed)
        coordinator.speed = initialSpeed
        coordinator.onSpeedChange = onSpeedChange
        coordinator.speedObservation = player.observe(\.defaultRate, options: [.new]) { [weak coordinator] player, _ in
            let rate = Double(player.defaultRate)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { coordinator?.speedChanged(to: rate) }
            }
        }

        coordinator.loops = loops
        coordinator.controller = controller
        coordinator.item = item
        coordinator.subtitles = subtitles
        coordinator.videoFileName = videoFileName
        coordinator.jellyfinItemId = jellyfinItemId
        subtitles.bindAnalysisPlayer(player, buffering: { [weak player] held in player?.setAnalysisBuffering(held) })
        coordinator.quality = quality
        // The player's clock doesn't tick while a stream is stuck loading, so the
        // transcode offer is pushed here rather than waited for in a time observer.
        quality?.onTranscodeOfferChange = { [weak coordinator, weak controller] in
            MainActor.assumeIsolated { coordinator?.syncTranscodeOffer(on: controller) }
        }
        coordinator.rating = rating
        coordinator.observePlayback(player, controller: controller)
        // A resume point needs the item's own readiness (below), so only a
        // from-the-start clip takes the gapless looper.
        let useLooper = loops && startSeconds <= 0
        if useLooper {
            let looper = AVPlayerLooper(player: player, templateItem: item)
            coordinator.looper = looper
            coordinator.looperObservation = looper.observe(\.status, options: [.new]) { [weak coordinator] looper, _ in
                guard looper.status == .failed else { return }
                DispatchQueue.main.async { coordinator?.onPlaybackFailed() }
            }
            coordinator.didStart = true
            player.play()
        } else {
            player.insert(item, after: nil)
            // Never park at the end: a parked player shows its controls. The
            // end handler rewinds it when looping is on.
            player.actionAtItemEnd = .none
        }
        // The transport bar's own menus: Subtitles, and a Loop toggle.
        coordinator.observeTransportBar()
        coordinator.observe(item, in: player)

        // Subtitles, drawn in the content overlay: inside the picture, and
        // under the transport bar and info panel rather than over them.
        let picture = TVPlayerPicture()
        coordinator.picture = picture
        subtitles.playhead = { [weak coordinator, weak player] in
            // Until the resume seek is issued the player is still at zero,
            // and a streamed track should start where playback will.
            guard let coordinator, let player, coordinator.didStart else { return startSeconds }
            return coordinator.playhead(of: player)
        }
        let overlay = UIHostingController(rootView: TVSubtitleLayer(controller: subtitles, picture: picture,
                                                                    quality: quality) {
            [weak player, weak coordinator] in
            guard let player else { return 0 }
            return coordinator?.playhead(of: player) ?? player.currentTime().seconds
        })
        overlay.safeAreaRegions = []
        overlay.view.backgroundColor = .clear
        overlay.view.isUserInteractionEnabled = false
        controller.loadViewIfNeeded()
        if let contentOverlay = controller.contentOverlayView {
            controller.addChild(overlay)
            overlay.view.frame = contentOverlay.bounds
            overlay.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            contentOverlay.addSubview(overlay.view)
            overlay.didMove(toParent: controller)
        }
        coordinator.pictureObservation = player.observe(\.currentItem?.presentationSize, options: [.initial, .new]) { [weak coordinator] player, _ in
            let size = player.currentItem?.presentationSize ?? .zero
            guard size.width > 0, size.height > 0 else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { coordinator?.picture?.aspect = size.width / size.height }
            }
        }
        subtitles.load(subtitleSource())

        // Library-feature progress sync: every ~5s, report (position,
        // duration, paused) up to the SwiftUI view — a no-op for every
        // caller that doesn't pass `onProgress` (see `TVVideoPlayerView`'s
        // default).
        coordinator.timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 5, preferredTimescale: 1),
            queue: .main
        ) { [weak coordinator, weak player] _ in
            guard let coordinator, let player else { return }
            MainActor.assumeIsolated {
                // The swap's playhead while a new stream gets ready: its
                // item starts at zero, which must never reach the server.
                let duration = player.currentItem?.duration.seconds ?? 0
                coordinator.onProgress(coordinator.playhead(of: player), duration.isFinite ? duration : 0,
                                       player.rate == 0)
            }
        }

        // Skip Intro / Skip Credits: the system player's contextual action,
        // the button the Apple TV app shows for the same thing. After a skip
        // the action is "Undo Skip" for a few seconds; a segment undone isn't
        // offered again.
        coordinator.segmentObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak coordinator, weak controller, weak player] time in
            guard let coordinator, let controller, let player else { return }
            if let until = coordinator.undoUntil {
                guard Date.now >= until else { return }
                coordinator.undoUntil = nil
                coordinator.offeredSegment = nil
                coordinator.setSegmentActions([], on: controller)
            }
            // A category set to skip by itself (SponsorBlock): skipped once, while
            // playing, and announced by the same Undo action as a pressed skip.
            if player.rate != 0, coordinator.undoUntil == nil {
                let length = player.currentItem?.duration.seconds ?? 0
                if let hit = coordinator.autoSkip?(time.seconds, length.isFinite ? length : 0) {
                    let target = MediaSegmentSkipper.target(for: hit.segment, duration: length.isFinite ? length : 0)
                    player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                                toleranceBefore: .zero, toleranceAfter: .zero)
                    coordinator.offerUndo(of: hit.segment, returnTo: time.seconds, player: player,
                                          controller: controller, name: hit.label)
                    return
                }
            }
            let segment = LibrarySegmentSkipPolicy.segment(
                at: time.seconds, in: coordinator.segments.filter { !coordinator.declinedSegments.contains($0) })
            coordinator.syncTranscodeOffer(on: controller)
            guard segment != coordinator.offeredSegment else { return }
            coordinator.offeredSegment = segment
            guard let segment else {
                coordinator.setSegmentActions([], on: controller)
                return
            }
            let duration = player.currentItem?.duration.seconds ?? 0
            coordinator.setSegmentActions([
                UIAction(title: segment.skipTitle, image: UIImage(systemName: "forward.end.fill")) {
                    [weak player, weak coordinator, weak controller] _ in
                    guard let player else { return }
                    let returnTo = player.currentTime().seconds
                    let target = MediaSegmentSkipper.target(for: segment, duration: duration.isFinite ? duration : 0)
                    player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                                toleranceBefore: .zero, toleranceAfter: .zero)
                    coordinator?.offerUndo(of: segment, returnTo: returnTo, player: player, controller: controller)
                },
            ], on: controller)
        }

        return controller
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        context.coordinator.onPlaybackFailed = onPlaybackFailed
        context.coordinator.onProgress = onProgress
        context.coordinator.onPlayedToEnd = onPlayedToEnd
        context.coordinator.onSpeedChange = onSpeedChange
        context.coordinator.segments = segments
        context.coordinator.autoSkip = autoSkip
        context.coordinator.showInfo(details, artwork: artwork, on: uiViewController.player)
        context.coordinator.applyDisplayCriteria(displayCriteria, in: uiViewController.view.window)
        if context.coordinator.maximumResolution != maximumResolution {
            context.coordinator.maximumResolution = maximumResolution
            uiViewController.player?.currentItem?.preferredMaximumResolution = maximumResolution
        }
        if context.coordinator.url != url, let player = uiViewController.player as? AVQueuePlayer {
            context.coordinator.swap(to: url, in: player)
        }
    }

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator(onPlaybackFailed: onPlaybackFailed, onProgress: onProgress)
        coordinator.onPlayedToEnd = onPlayedToEnd
        return coordinator
    }

    static func dismantleUIViewController(_ uiViewController: AVPlayerViewController, coordinator: Coordinator) {
        MainActor.assumeIsolated {
            SleepTimer.shared.unregister(coordinator)
            coordinator.nowPlaying?.deactivate()
        }
        coordinator.statusObservation?.invalidate()
        coordinator.pictureObservation?.invalidate()
        coordinator.speedObservation?.invalidate()
        coordinator.timeControlObservation?.invalidate()
        coordinator.displayObservation?.invalidate()
        coordinator.applyDisplayCriteria(nil, in: nil)
        // A streamed track keeps the server reading the file until stopped.
        coordinator.subtitles?.bindAnalysisPlayer(nil)
        coordinator.subtitles?.reset()
        coordinator.looperObservation?.invalidate()
        coordinator.looper?.disableLooping()
        if let observer = coordinator.failureObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        for observer in [coordinator.endObserver, coordinator.jumpObserver].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(observer)
        }
        if let timeObserver = coordinator.timeObserver {
            uiViewController.player?.removeTimeObserver(timeObserver)
        }
        if let segmentObserver = coordinator.segmentObserver {
            uiViewController.player?.removeTimeObserver(segmentObserver)
        }
        uiViewController.player?.pause()
        uiViewController.player = nil
    }

    /// `@unchecked Sendable`: every access happens on the main queue (both
    /// observers above are registered with `queue: .main` / dispatched
    /// there), so the unchecked conformance states a real invariant rather
    /// than papering over one, the same shape as `SendableAVAsset` /
    /// `SendableTexture` elsewhere in the app.
    final class Coordinator: @unchecked Sendable {
        var onPlaybackFailed: () -> Void
        var onProgress: (Double, Double, Bool) -> Void
        var onPlayedToEnd: (() -> Void)?
        /// Set once the first play (after any resume seek) has been issued.
        var didStart = false
        /// What the player plays, and how its items are set up.
        var url: URL?
        var startSeconds: Double = 0
        var maximumResolution: CGSize = .zero
        /// Where a swapped-in item starts, and whether it plays, once ready.
        /// Held until the seek there has landed, so what is reported and
        /// shown meanwhile is that playhead, never the new item's zero: a
        /// zero sent as progress would reset the viewer's place on the server.
        private var pendingSwap: (time: CMTime, plays: Bool)?
        private var swapSeekIssued = false
        var loops = false
        /// The speed chosen in the transport bar (the player's `defaultRate`).
        var speed: Double = 1
        var onSpeedChange: (Double) -> Void = { _ in }
        var speedObservation: NSKeyValueObservation?
        var looper: AVPlayerLooper?
        var looperObservation: NSKeyValueObservation?
        var failureObserver: NSObjectProtocol?
        var endObserver: NSObjectProtocol?
        var statusObservation: NSKeyValueObservation?
        var timeObserver: Any?
        var segmentObserver: Any?
        var segments: [LibraryMediaSegment] = []
        var autoSkip: ((Double, Double) -> (segment: LibraryMediaSegment, label: String)?)?
        var offeredSegment: LibraryMediaSegment?
        /// While set, the contextual action is the undo for the last skip.
        var undoUntil: Date?
        /// Segments the viewer went back into: not offered again.
        var declinedSegments: Set<LibraryMediaSegment> = []
        /// What the skip logic wants shown, and the transcode offer shown before it.
        private var segmentActions: [UIAction] = []
        private var shownTranscodeOffer: LibraryStreamQuality?

        /// The skip actions (Skip Intro, Undo Skip), behind the transcode offer
        /// when there is one: one `contextualActions` list serves both.
        @MainActor func setSegmentActions(_ actions: [UIAction], on controller: AVPlayerViewController?) {
            segmentActions = actions
            refreshActions(on: controller)
        }

        @MainActor func refreshActions(on controller: AVPlayerViewController?) {
            guard let controller else { return }
            var all: [UIAction] = []
            if quality?.transcodeOffer != nil {
                all.append(UIAction(title: String(localized: "Play Server-Converted Version", comment: "Apple TV player button offered when the original can't start; the server converts the video"),
                                    image: UIImage(systemName: "server.rack")) { [weak quality] _ in
                    quality?.acceptTranscodeOffer()
                })
            }
            all += segmentActions
            controller.contextualActions = all
            shownTranscodeOffer = quality?.transcodeOffer
        }

        /// Called every tick: puts the offer on, or takes it off, when it changed.
        @MainActor func syncTranscodeOffer(on controller: AVPlayerViewController?) {
            guard quality?.transcodeOffer != shownTranscodeOffer else { return }
            refreshActions(on: controller)
        }

        /// After a skip: "Undo Skip" for `LibrarySegmentSkipPolicy.undoSeconds`,
        /// back to where it left from.
        @MainActor func offerUndo(of segment: LibraryMediaSegment, returnTo: Double, player: AVPlayer,
                                  controller: AVPlayerViewController?, name: String? = nil) {
            undoUntil = .now.addingTimeInterval(LibrarySegmentSkipPolicy.undoSeconds)
            setSegmentActions([
                UIAction(title: "Undo Skip \(name ?? segment.name)", image: UIImage(systemName: "arrow.uturn.backward")) {
                    [weak self, weak player, weak controller] _ in
                    guard let self, let player else { return }
                    self.declinedSegments.insert(segment)
                    self.undoUntil = nil
                    self.offeredSegment = nil
                    self.setSegmentActions([], on: controller)
                    player.seek(to: CMTime(seconds: returnTo, preferredTimescale: 600),
                                toleranceBefore: .zero, toleranceAfter: .zero)
                },
            ], on: controller)
        }
        weak var controller: AVPlayerViewController?
        var subtitles: SubtitleController?
        var videoFileName: String?
        var jellyfinItemId: String?
        var quality: TVPlayerQuality?
        var rating: TVSceneRating?
        var handoffTarget: (@MainActor (Double) -> LibraryHandoff.Target?)?
        var onHandedOff: () -> Void = {}
        var nowPlaying: TVPlayerNowPlaying?
        /// What the transport bar's menus were last built from (`refreshTransportBar`).
        private var transportBarSignature = ""
        /// How often the bar was actually rebuilt, for the harness.
        private(set) var transportBarRebuilds = 0
        var timeControlObservation: NSKeyValueObservation?
        var displayObservation: NSKeyValueObservation?
        var jumpObserver: NSObjectProtocol?
        private var wasPaused = true
        var picture: TVPlayerPicture?
        var pictureObservation: NSKeyValueObservation?
        /// The item playing (or the one a looper plays copies of).
        var item: AVPlayerItem?
        /// What the equalizer found on the audio (a tap, the stream path, or why neither).
        private(set) var audioEQResult: EQAttachResult?
        private var shownInfo: PlayerDetails?
        private var shownArtwork: UIImage?
        private var shownMetadata: [AVMetadataItem]?

        /// An item for `url`, set up as every item here is.
        @MainActor func makeItem(_ url: URL) -> AVPlayerItem {
            let item = AVPlayerItem(asset: MediaAuthorization.shared.asset(for: url))
            item.applySpatialAudioPolicy()
            audioEQResult = nil
            item.preferredMaximumResolution = maximumResolution
            if let shownMetadata { item.externalMetadata = shownMetadata }
            return item
        }

        /// Plays `url` instead, from the playhead, playing on if it was.
        @MainActor func swap(to url: URL, in player: AVQueuePlayer) {
            // A looper plays copies of the item it was made with.
            guard looper == nil else { return }
            self.url = url
            if didStart {
                // A swap whose item never got ready still holds the playhead.
                pendingSwap = pendingSwap ?? (player.currentTime(), player.timeControlStatus != .paused)
                swapSeekIssued = false
            }
            let item = makeItem(url)
            self.item = item
            observe(item, in: player)
            player.replaceCurrentItem(with: item)
        }

        /// The playhead to report and draw subtitles at: while a swapped-in
        /// stream is getting ready, where it will start.
        @MainActor func playhead(of player: AVPlayer) -> Double {
            if let pendingSwap { return pendingSwap.time.seconds }
            return player.currentTime().seconds
        }

        /// The viewer picked a speed in the transport bar.
        @MainActor func speedChanged(to rate: Double) {
            guard rate > 0, rate != speed else { return }
            speed = rate
            AppLogger.videoWindow.info("[tvOS] Playback speed \(rate, format: .fixed(precision: 2), privacy: .public)x")
            onSpeedChange(rate)
        }

        /// How the stream is doing, for Auto quality: waiting for data while
        /// meaning to play, resuming from a pause, and the first frame.
        @MainActor func observePlayback(_ player: AVQueuePlayer, controller: AVPlayerViewController) {
            timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
                let status = player.timeControlStatus
                let waiting = status == .waitingToPlayAtSpecifiedRate && player.reasonForWaitingToPlay != .noItemToPlay
                // What the player says at every state change, with where it is and what it has buffered
                // (a stall shows as waiting with an empty buffer; a hitch as a short pause at one position).
                let item = player.currentItem
                let loaded = item?.loadedTimeRanges.map { "\(String(format: "%.1f", $0.timeRangeValue.start.seconds))+\(String(format: "%.1f", $0.timeRangeValue.duration.seconds))" }.joined(separator: ",") ?? "-"
                AppLogger.videoWindow.info("[tvOS] Player state \(status.rawValue, privacy: .public) reason \(player.reasonForWaitingToPlay?.rawValue ?? "none", privacy: .public) t=\(player.currentTime().seconds, format: .fixed(precision: 2), privacy: .public) rate=\(player.rate, privacy: .public) bufEmpty=\(item?.isPlaybackBufferEmpty ?? false, privacy: .public) keepUp=\(item?.isPlaybackLikelyToKeepUp ?? false, privacy: .public) loaded=[\(loaded, privacy: .public)]")
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.playbackStateChanged(paused: status == .paused, waiting: waiting) }
                }
            }
            displayObservation = controller.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] controller, _ in
                guard controller.isReadyForDisplay else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.quality?.notePresented() }
                }
            }
        }

        @MainActor private func playbackStateChanged(paused: Bool, waiting: Bool) {
            // Refilling after a pause is expected, whatever the link.
            if wasPaused, !paused { quality?.noteInterruption() }
            wasPaused = paused
            quality?.noteBuffering(waiting)
            nowPlaying?.publish()
        }

        /// Failure, readiness and the end of `item`, replacing the
        /// observers of the item before it.
        @MainActor func observe(_ item: AVPlayerItem, in player: AVQueuePlayer) {
            // The equalizer, once the item has its player (an HLS item's sound is played in its place).
            item.attachAudioEQ(player: player) { [weak self, weak item] result in
                guard let self, let item, self.item === item else { return }
                self.audioEQResult = result
                self.refreshTransportBar() // the bar's menu says when the sound can't be equalised
            }
            statusObservation?.invalidate()
            for observer in [failureObserver, endObserver].compactMap({ $0 }) {
                NotificationCenter.default.removeObserver(observer)
            }
            failureObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemFailedToPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] _ in
                self?.onPlaybackFailed()
            }
            statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self, weak player] observedItem, _ in
                switch observedItem.status {
                case .failed:
                    DispatchQueue.main.async {
                        self?.onPlaybackFailed()
                    }
                case .readyToPlay:
                    DispatchQueue.main.async {
                        guard let self, let player else { return }
                        MainActor.assumeIsolated { self.itemIsReady(in: player) }
                    }
                default:
                    break
                }
            }
            if let jumpObserver { NotificationCenter.default.removeObserver(jumpObserver) }
            // A seek: the wait for data after one is expected.
            jumpObserver = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.timeJumpedNotification, object: item, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.quality?.noteInterruption() }
            }
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self, weak player] _ in
                guard let self else { return }
                if self.loops, let player {
                    player.defaultRate = Float(self.speed)
                    player.seek(to: .zero) { _ in player.play() }
                } else {
                    // actionAtItemEnd is .none, so end the way the player would have.
                    player?.pause()
                    self.onPlayedToEnd?()
                }
            }
        }

        /// A swapped-in item picks up where the last one was. Otherwise the
        /// first start: a seek issued before the item is ready is dropped,
        /// so a resume waits for readiness, and playback starts after it so
        /// the resume point is the first frame shown.
        private var criteriaStatement: RAVEDisplayCriteriaStatement?
        private var wantedCriteria: AVDisplayCriteria?

        /// The criteria to state, now or once the view has a window.
        @MainActor func applyDisplayCriteria(_ criteria: AVDisplayCriteria?, in window: UIWindow?) {
            wantedCriteria = criteria
            guard criteria != nil || criteriaStatement != nil else { return }
            if let window, criteria != nil, window.avDisplayManager.preferredDisplayCriteria != criteria {
                AppLogger.videoWindow.info("[tvOS] stating display criteria (the Apple TV's Match Content is \(window.avDisplayManager.isDisplayCriteriaMatchingEnabled ? "on" : "off", privacy: .public))")
            }
            let statement = criteriaStatement ?? RAVEDisplayCriteriaStatement()
            criteriaStatement = statement
            statement.update(criteria, in: window)
        }

        @MainActor private func itemIsReady(in player: AVQueuePlayer) {
            if let wantedCriteria { criteriaStatement?.update(wantedCriteria, in: controller?.view.window) }
            player.defaultRate = Float(speed)
            // Loading the stream isn't stalling.
            quality?.noteInterruption()
            if let swap = pendingSwap {
                guard !swapSeekIssued else { return }
                swapSeekIssued = true
                let item = player.currentItem
                player.seek(to: swap.time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak player] _ in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            // A newer swap holds its own playhead.
                            guard let self, let player, player.currentItem === item else { return }
                            self.pendingSwap = nil
                            self.swapSeekIssued = false
                            if swap.plays { player.play() }
                        }
                    }
                }
                return
            }
            guard !didStart else { return }
            didStart = true
            guard startSeconds > 0 else { player.play(); return }
            player.seek(to: CMTime(seconds: startSeconds, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .positiveInfinity) { _ in
                player.play()
            }
        }

        /// The Info panel's title, subtitle, description and art, on every
        /// item the player has (a looper's copies included), when they change.
        /// What the subtitle finder, and the stored subtitle restored when the video opens, search for.
        @MainActor private func updateOnlineSubtitleQuery() {
            guard let subtitles else { return }
            let language = SubtitlePreference.languageCode ?? Locale.current.language.languageCode?.identifier ?? "en"
            var query = OnlineSubtitleQuery(details: shownInfo, fallbackTitle: nil, fileName: videoFileName, language: language)
            if query.jellyfinItemId == nil { query.jellyfinItemId = jellyfinItemId }
            subtitles.onlineQuery = query
        }

        @MainActor func showInfo(_ details: PlayerDetails?, artwork: UIImage?, on player: AVPlayer?) {
            guard let details, details != shownInfo || artwork !== shownArtwork else { return }
            shownInfo = details
            updateOnlineSubtitleQuery()
            shownArtwork = artwork
            let metadata = details.externalMetadata(artwork: artwork)
            shownMetadata = metadata
            nowPlaying?.title = details.cornerTitle
            nowPlaying?.subtitle = details.cornerSubtitle
            nowPlaying?.artwork = artwork
            var items = (player as? AVQueuePlayer)?.items() ?? []
            if let item, !items.contains(item) { items.append(item) }
            for item in items { item.externalMetadata = metadata }
        }

        init(onPlaybackFailed: @escaping () -> Void, onProgress: @escaping (Double, Double, Bool) -> Void) {
            self.onPlaybackFailed = onPlaybackFailed
            self.onProgress = onProgress
        }

        /// Builds the transport bar's menus, and again whenever the
        /// subtitles they show change (tracks listed, one chosen, loaded,
        /// retimed). Re-armed every time, as observation tracking fires once.
        @MainActor func observeTransportBar() {
            withObservationTracking {
                refreshTransportBar()
            } onChange: { [weak self] in
                Task { @MainActor [weak self] in self?.observeTransportBar() }
            }
        }

        /// Sets the transport bar's menus, only when what they say changed.
        ///
        /// Every assignment makes AVKit rebuild the bar, and observation fires this for any
        /// change it read: AI captions' status ("Buffering…", each pass) and the speaker
        /// model's download percentage changed several times a second. A bar rebuilt that
        /// often is the likely reason a swipe on the remote showed its scrubbing a few seconds
        /// late (Apple TV, 2026-12-15; not yet confirmed on the device). Status lines (an action's subtitle, a percentage) are left
        /// out of the comparison and refreshed at most every 15 s; everything a choice
        /// depends on (titles, checkmarks, what is enabled) rebuilds at once.
        @MainActor private func refreshTransportBar() {
            guard let controller else { return }
            TVTransportBarStats.refreshes += 1
            let items: [UIMenuElement] = [qualityMenu(), soundMenu(), subtitleMenu(), ratingMenu(), loopItem(),
                                          AudioEQTVMenu.make(coverage: audioEQResult), SleepTimerTVMenu.make(), handoffMenu()]
                .compactMap { $0 }
            let stable = items.map { Self.signature($0, volatile: false) }.joined(separator: "|")
            let full = items.map { Self.signature($0, volatile: true) }.joined(separator: "|")
            let now = Date()
            if stable != transportBarSignature
                || (full != transportBarFullSignature && now.timeIntervalSince(transportBarBuiltAt) >= 15) {
                transportBarSignature = stable
                transportBarFullSignature = full
                transportBarBuiltAt = now
                transportBarRebuilds += 1
                TVTransportBarStats.rebuilds += 1
                controller.transportBarCustomMenuItems = items
            }
            if subtitles?.selected != nil { silenceSystemSubtitles() }
        }

        private var transportBarFullSignature = ""
        private var transportBarBuiltAt = Date.distantPast

        /// What a menu says, for `refreshTransportBar`. Without `volatile`, status text is left out:
        /// subtitles, and the digits of a title that has a percentage in it.
        static func signature(_ element: UIMenuElement, volatile: Bool) -> String {
            func clean(_ text: String) -> String {
                guard !volatile, text.contains("%") else { return text }
                return text.filter { !$0.isNumber }
            }
            if let menu = element as? UIMenu {
                return "[" + clean(menu.title) + ":" + menu.children.map { signature($0, volatile: volatile) }.joined(separator: ",") + "]"
            }
            if let action = element as? UIAction {
                var text = clean(action.title) + "#\(action.state.rawValue)#\(action.attributes.rawValue)"
                if volatile { text += "~" + (action.subtitle ?? "") }
                return text
            }
            return String(describing: type(of: element))
        }

        @MainActor private func handoffMenu() -> UIMenu? {
            let peers = PeerDeviceManager.shared.handoffPeers
            guard !peers.isEmpty, handoffTarget != nil else { return nil }
            let actions = peers.map { peer in
                UIAction(title: "Send to \(peer.name)", image: UIImage(systemName: peer.platform.symbolName)) { [weak self] _ in
                    Task { @MainActor in
                        guard let self else { return }
                        await PeerDeviceManager.shared.transfer(self.transfer(), to: peer)
                    }
                }
            }
            return UIMenu(title: "Send to Device", image: UIImage(systemName: "airplayvideo"), children: actions)
        }

        /// Moves this video to a paired device: paused here, sent at the paused playhead (read
        /// when chosen, not when the menu was built), and closed here once it arrived.
        @MainActor private func transfer() -> PeerVideoTransfer {
            PeerVideoTransfer(
                makePayload: { [weak self] in
                    guard let self, let player = self.controller?.player, let makeTarget = self.handoffTarget else { return nil }
                    let time = self.playhead(of: player)
                    let at = time.isFinite ? time : 0
                    switch makeTarget(at) {
                    case .libraryItem(let id, let title, _): return .libraryItem(id: id, title: title, positionSeconds: at)
                    case .link(let url, let title): return .link(url: url, title: title, positionSeconds: at)
                    case nil: return nil
                    }
                },
                pause: { [weak self] in
                    guard let player = self?.controller?.player, player.rate != 0 else { return false }
                    player.pause()
                    return true
                },
                resume: { [weak self] in self?.controller?.player?.play() },
                stop: { [weak self] in
                    self?.controller?.player?.pause()
                    self?.onHandedOff()
                }
            )
        }

        /// Off and each track, then the timing offset while one shows.
        /// Absent until the tracks are listed, and for a video with none.
        @MainActor private func subtitleMenu() -> UIMenu? {
            // Always there: "Find Subtitles…" is the only way to bring in a file on an Apple TV.
            guard let subtitles else { return nil }
            let selected = subtitles.selected
            var items: [UIMenuElement] = [
                UIAction(title: "Off", state: selected == nil ? .on : .off) { _ in subtitles.select(nil) },
            ]
            if subtitles.canGenerate {
                // The state goes in the subtitle line: in the title it ran off the menu.
                let status = subtitles.generated.isBuffering ? "Buffering…" : subtitles.generated.status
                let detail = subtitles.generated.enabled && status != "AI captions" && !status.isEmpty ? status : nil
                items.append(UIAction(title: "AI Captions", subtitle: detail,
                    state: subtitles.generated.enabled ? .on : .off) { _ in subtitles.selectGenerated() })
                // The menu used to say only "failed"; the reason is what lets a person act on it.
                if let reason = subtitles.generated.error {
                    items.append(UIAction(title: "AI captions failed", subtitle: reason, attributes: .disabled) { _ in })
                }
            }
            let speakerModel = RAVESpeakerModel.shared
            if let progress = speakerModel.progress {
                items.append(UIAction(title: "Downloading Speaker Labels… \(Int(progress * 100))%", attributes: .disabled) { _ in })
                items.append(UIAction(title: "Cancel Speaker Model Download") { _ in speakerModel.cancel() })
            } else if !speakerModel.isInstalled {
                items.append(UIAction(title: "Download Speaker Labels (97 MB)", image: UIImage(systemName: "person.2")) { _ in
                    speakerModel.download()
                })
            }
            for track in subtitles.tracks {
                items.append(UIAction(title: subtitles.menuTitle(of: track),
                                      attributes: track.isPlayable ? [] : .disabled,
                                      state: selected == track ? .on : .off) { _ in subtitles.select(track) })
            }
            items.append(UIAction(title: "Find Subtitles…", image: UIImage(systemName: "magnifyingglass")) { [weak self] _ in
                self?.presentSubtitleFinder()
            })
            if selected != nil {
                items.append(UIAction(title: "Sync Subtitles", subtitle: "Click the remote's left and right edge", image: UIImage(systemName: "slider.horizontal.3")) { [weak self] _ in
                    self?.presentSubtitleSync()
                })
                items.append(UIMenu(title: String(format: "Timing %+.1f s", subtitles.delay), options: .displayInline, children: [
                    UIAction(title: "Earlier", image: UIImage(systemName: "backward")) { _ in subtitles.delay -= 0.5 },
                    UIAction(title: "Later", image: UIImage(systemName: "forward")) { _ in subtitles.delay += 0.5 },
                    UIAction(title: "Reset Timing", attributes: subtitles.delay == 0 ? .disabled : []) { _ in
                        subtitles.delay = 0
                    },
                ]))
                if subtitles.canSyncNow {
                    let listening = subtitles.autoSync.status == SubtitleAutoSync.listeningStatus
                    items.append(UIAction(title: listening ? "Syncing Subtitles…" : "Sync Subtitles Automatically",
                                          subtitle: subtitles.autoSync.status
                                              ?? "Matches them to the film's speech, after a few minutes of it",
                                          image: UIImage(systemName: "waveform.badge.magnifyingglass")) { [weak self] _ in
                        if listening { subtitles.autoSync.cancel() } else { subtitles.syncSubtitlesNow() }
                        self?.refreshTransportBar()
                    })
                }
                if let notice = subtitles.autoSyncNotice {
                    items.append(UIAction(title: "Undo Automatic Sync", subtitle: notice.title,
                                          image: UIImage(systemName: "arrow.uturn.backward")) { _ in
                        subtitles.autoSync.undo()
                    })
                }
            }
            return UIMenu(title: "Subtitles",
                          image: UIImage(systemName: selected == nil ? "captions.bubble" : "captions.bubble.fill"),
                          children: items)
        }

        /// Shows the subtitle finder over the player: a SubDL search and a page a phone can send a
        /// file to. The file it brings is read by `SubtitleController.loadFile` and shown at once.
        @MainActor private func presentSubtitleFinder() {
            guard let subtitles else {
                AppLogger.app.info("Find Subtitles pressed with no subtitle controller")
                return
            }
            // The same finder every platform uses: stored subtitles marked and shown at once, the Jellyfin
            // server's store for a Library title whose server has a SubDL key, else this Apple TV's own.
            updateOnlineSubtitleQuery()
            let model = subtitles.onlineFinder(
                close: { [weak controller] in controller?.presentedViewController?.dismiss(animated: true) })
            let query = model.query
            let finder = TVSubtitleFinderView(
                model: model, season: query.season, episode: query.episode,
                load: { url in
                    await subtitles.loadFile(at: url)
                    return subtitles.fileError
                })
            presentOverPlayer(UIHostingController(rootView: finder), name: "subtitle finder")
        }

        /// Presents `screen` over the player once nothing else is up. A menu item's action runs while
        /// AVKit is still closing the transport bar's menu, which counts as a presented controller, and the
        /// old guard (`presentedViewController == nil`) dropped the press without a sign (Apple TV,
        /// 2026-12-19: "Find Subtitles does nothing"). So wait for it, up to about 2 s, and say if it never clears.
        @MainActor private func presentOverPlayer(_ screen: UIViewController, name: String) {
            Task { @MainActor [weak self] in
                for attempt in 0 ..< 14 {
                    guard let controller = self?.controller else { return }
                    if controller.presentedViewController == nil {
                        controller.present(screen, animated: true)
                        return
                    }
                    if attempt == 0 { AppLogger.app.info("Waiting to show the \(name, privacy: .public): another screen is up") }
                    try? await Task.sleep(for: .milliseconds(150))
                }
                AppLogger.app.info("The \(name, privacy: .public) was not shown: another screen stayed up")
            }
        }

        /// A transparent screen over the playing picture that takes the remote's clicks and swipes
        /// as timing steps (`TVSubtitleSyncController`).
        @MainActor private func presentSubtitleSync() {
            guard let controller, let subtitles else { return }
            let sync = TVSubtitleSyncController(subtitles: subtitles) { [weak controller] in
                guard let player = controller?.player else { return }
                if player.timeControlStatus == .paused { player.play() } else { player.pause() }
            }
            presentOverPlayer(sync, name: "subtitle sync")
        }

        /// Quality: a Library title's levels or a YouTube video's renditions,
        /// what plays under the choice in the menu's subtitle. Absent for
        /// every other stream.
        @MainActor private func qualityMenu() -> UIMenu? {
            guard let quality, quality.offersChoice else { return nil }
            // Not the other players' gauge: AVKit's speed menu beside it already is one.
            let image = UIImage(systemName: "sparkles.tv")
            #if HYPNOS_YOUTUBE
            if quality.isYouTube {
                let chosen = quality.youTubeChosenHeight
                var items: [UIMenuElement] = [
                    UIAction(title: "Auto", subtitle: "The best the connection allows",
                             state: chosen == nil ? .on : .off) { _ in quality.chooseYouTube(height: nil) },
                ]
                for rendition in quality.youTubeRenditions {
                    items.append(UIAction(title: rendition.title, state: chosen == rendition.height ? .on : .off) { _ in
                        quality.chooseYouTube(height: rendition.height)
                    })
                }
                return UIMenu(title: "Quality", subtitle: quality.youTubeLabel, image: image, children: items)
            }
            #endif
            let checked = quality.checked
            let items = quality.offered.map { level in
                UIAction(title: level.title, subtitle: quality.detail(of: level),
                         attributes: quality.isChanging ? .disabled : [],
                         state: level == checked ? .on : .off) { _ in quality.choose(level) }
            }
            let playing = checked == .auto ? "Auto · \(quality.libraryLabel)" : quality.libraryLabel
            return UIMenu(title: "Quality", subtitle: playing, image: image, children: items)
        }

        /// Sound format for a Library title, its reason in the menu's subtitle
        /// when the choice can't be what plays.
        @MainActor private func soundMenu() -> UIMenu? {
            guard let quality, quality.libraryItemId != nil else { return nil }
            let chosen = quality.sound
            let items = LibraryAudioPreference.allCases.map { preference in
                UIAction(title: preference.localizedTitle, subtitle: preference.localizedDetail,
                         attributes: quality.isChanging ? .disabled : [],
                         state: preference == chosen ? .on : .off) { _ in quality.chooseSound(preference) }
            }
            return UIMenu(title: String(localized: "Sound", comment: "Heading over the sound format choices"),
                          subtitle: quality.soundReason?.localizedText ?? chosen.localizedTitle,
                          image: UIImage(systemName: "waveform"), children: items)
        }

        /// A Stash scene's rating: no rating or one to five stars, saved to
        /// the server as the grid's quick actions save one.
        @MainActor private func ratingMenu() -> UIMenu? {
            guard let rating else { return nil }
            let stars = rating.stars
            var items: [UIMenuElement] = [
                UIAction(title: "No Rating", state: stars == 0 ? .on : .off) { _ in rating.rate(0) },
            ]
            for count in 1 ... 5 {
                items.append(UIAction(title: String(repeating: "★", count: count) + String(repeating: "☆", count: 5 - count),
                                      state: stars == count ? .on : .off) { _ in rating.rate(count) })
            }
            return UIMenu(title: "Rating", image: UIImage(systemName: stars > 0 ? "star.fill" : "star"),
                          children: items)
        }

        /// A Loop toggle, since a clip may want looping where the default
        /// is off and the other way round.
        @MainActor private func loopItem() -> UIAction {
            // The transport bar shows only the icon, so the state is the fill.
            UIAction(title: "Loop",
                     image: UIImage(systemName: loops ? "repeat.circle.fill" : "repeat.circle"),
                     state: loops ? .on : .off) { [weak self] _ in
                guard let self else { return }
                loops.toggle()
                if !loops { looper?.disableLooping() }
                refreshTransportBar()
            }
        }

        /// AVKit draws an MP4's own text track when one is selected, which
        /// the system's subtitle setting can do on its own: with ours
        /// showing, it would show twice.
        @MainActor private func silenceSystemSubtitles() {
            guard let item = controller?.player?.currentItem else { return }
            Task { @MainActor in
                guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible),
                      item.currentMediaSelection.selectedMediaOption(in: group) != nil
                else { return }
                item.select(nil, in: group)
            }
        }
    }
}

extension PlayerDetails {
    /// AVKit's Info panel: the title (an episode's series), a subtitle
    /// ("S1 E3 · Title", a studio), the overview with the details' rows under
    /// it, genres, year and art.
    func externalMetadata(artwork: UIImage?) -> [AVMetadataItem] {
        func entry(_ identifier: AVMetadataIdentifier, _ value: NSCopying & NSObjectProtocol,
                   dataType: String? = nil) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value
            item.extendedLanguageTag = "und"
            if let dataType { item.dataType = dataType }
            return item
        }
        var items = [entry(.commonIdentifierTitle, cornerTitle as NSString)]
        let subtitleLine = [cornerSubtitle ?? context ?? subtitle].compactMap { $0 } + facts
        if !subtitleLine.isEmpty {
            items.append(entry(.iTunesMetadataTrackSubTitle, subtitleLine.joined(separator: " · ") as NSString))
        }
        let rowLines = rows.filter { $0.label != "Genres" }.map { "\($0.label): \($0.value)" }
        let description = ([overview].compactMap { $0 } + (rowLines.isEmpty ? [] : [rowLines.joined(separator: "\n")]))
            .joined(separator: "\n\n")
        if !description.isEmpty { items.append(entry(.commonIdentifierDescription, description as NSString)) }
        if let genres = libraryItem?.genres, !genres.isEmpty {
            items.append(entry(.quickTimeMetadataGenre, genres.joined(separator: ", ") as NSString))
        }
        if let year = libraryItem?.year {
            items.append(entry(.commonIdentifierCreationDate, String(year) as NSString))
        }
        if let data = artwork?.jpegData(compressionQuality: 0.85) {
            items.append(entry(.commonIdentifierArtwork, data as NSData, dataType: kCMMetadataBaseDataType_JPEG as String))
        }
        return items
    }
}

/// The playing picture's shape, for placing subtitles inside it.
@MainActor
@Observable
private final class TVPlayerPicture {
    var aspect: CGFloat?
}

/// How often the transport bar was asked to refresh and how often it was rebuilt (`peerDebug` endpoint).
@MainActor
enum TVTransportBarStats {
    static var refreshes = 0
    static var rebuilds = 0
}

/// The subtitles hosted in the player's content overlay, and Auto quality's
/// notice above the picture.
private struct TVSubtitleLayer: View {
    let controller: SubtitleController
    let picture: TVPlayerPicture
    var quality: TVPlayerQuality?
    let time: @MainActor () -> Double

    var body: some View {
        SubtitleOverlay(controller: controller, pictureAspect: picture.aspect, filmTime: time)
            .overlay(alignment: .top) {
                if let notice = quality?.notice {
                    StreamQualityNotice(text: notice)
                        .padding(.top, 60)
                }
            }
            .animation(.easeInOut(duration: 0.3), value: quality?.notice)
    }
}


/// AVKit owns the transport on Apple TV. Its commands remain user intent while
/// an analysis hold parks both sound and picture on the AVPlayer clock.
private final class CaptionQueuePlayer: AVQueuePlayer, @unchecked Sendable {
    private var analysisHeld = false
    private var wantsPlayback = false
    /// The player was playing (or about to) when a caption hold began, however
    /// AVKit had started it; `wantsPlayback` only knows the calls this class
    /// overrides, so a video AVKit started another way stayed paused after the
    /// hold ended and had to be restarted by hand.
    private var resumeAfterHold = false
    override func play() {
        wantsPlayback = true
        if !analysisHeld { super.play() }
    }
    override func playImmediately(atRate rate: Float) {
        wantsPlayback = rate > 0
        if !analysisHeld { super.playImmediately(atRate: rate) }
    }
    /// A pause is the viewer's own only outside a hold: AVKit writes our hold's
    /// pause back to the player as `pause()` / `rate = 0`, which would otherwise
    /// read as the viewer pausing and keep the video stopped after the hold
    /// (the simulator showed the playhead frozen two minutes after AI Captions
    /// were turned on). A press of Play during a hold is still honoured.
    override func pause() {
        if !analysisHeld { wantsPlayback = false; resumeAfterHold = false }
        super.pause()
    }
    /// AVKit can pause with `rate = 0` or `setRate` rather than `pause()`.
    override var rate: Float {
        get { super.rate }
        set {
            if newValue > 0 { wantsPlayback = true }
            else if !analysisHeld { wantsPlayback = false; resumeAfterHold = false }
            if analysisHeld, newValue > 0 { return }
            super.rate = newValue
        }
    }
    override func setRate(_ rate: Float, time itemTime: CMTime, atHostTime hostClockTime: CMTime) {
        if rate > 0 { wantsPlayback = true }
        else if !analysisHeld { wantsPlayback = false; resumeAfterHold = false }
        if analysisHeld, rate > 0 { return }
        super.setRate(rate, time: itemTime, atHostTime: hostClockTime)
    }
    func setAnalysisBuffering(_ held: Bool) {
        if held, !analysisHeld { resumeAfterHold = wantsPlayback || timeControlStatus != .paused }
        analysisHeld = held
        if held { super.pause() }
        else if wantsPlayback || resumeAfterHold { resumeAfterHold = false; super.play() }
    }
}
#endif

#if os(tvOS)
/// The playhead as the player last reported it, readable without observing it.
@MainActor
final class HandoffPlayhead {
    var value: Double = 0
    /// The live player, for the Now Playing screens and paired controllers (`PlayerHandoff`'s transport).
    weak var player: AVPlayer?
    var livePlayhead: (() -> Double)?

    /// The playhead now when the player is up, else the last report.
    var current: Double {
        let now = livePlayhead?() ?? value
        return now.isFinite ? now : value
    }
    var isPaused: Bool { (player?.rate ?? 0) == 0 }
    var duration: Double {
        let seconds = player?.currentItem?.duration.seconds ?? 0
        return seconds.isFinite ? seconds : 0
    }
}
#endif
