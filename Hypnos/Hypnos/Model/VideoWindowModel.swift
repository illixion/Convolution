/*
 Hypnos - Video Window Model

 Per-window @Observable model for individual video player windows. Mirrors
 PhotoWindowModel: each window owns its own current video, navigation snapshot,
 3D intent, visual adjustments, playback state, A-B loop, share state, and
 auto-hide timers. This is what makes multiple video windows independent — the
 viewer no longer leans on shared AppModel.selectedVideo (which made every
 pushed window display whichever video was selected last).

 Important pattern (matching PhotoWindowModel): `init` must be side-effect-free
 because SwiftUI may re-create the view struct multiple times while `@State`
 discards duplicate models. All side effects are deferred to `start()`, called
 from onAppear.
 */

import DebugTrace
import Foundation
import AVFoundation
import RAVEMedia
import SwiftUI

@MainActor
@Observable
final class VideoWindowModel {
    enum PlaybackRenderer {
        case resolving
        case nativeMetal
        case webKit
    }

    // MARK: - Identity / Context

    /// The video currently displayed in this window (was AppModel.selectedVideo).
    var video: GalleryVideo

    /// Whether this window was opened via pushWindow (back button dismisses)
    /// vs openWindow (standalone pop-out with gallery button).
    var wasPushed: Bool

    /// Whether this window is on a stack right now: it was pushed over a
    /// window that is still hidden behind it. `wasPushed` is how it was
    /// opened and never changes; this is what the chrome follows, so a
    /// stacked player that detaches (its Videos button) becomes a pop-out
    /// with pop-out chrome and no Pop Out item.
    private(set) var isStacked: Bool
    @ObservationIgnored private var hasBeenStacked = false

    /// Report the window's stack state (RAVEUI's `\.raveIsPushedWindow`). It
    /// is false until the push host has claimed the push, so only leaving a
    /// stack that was seen counts.
    func stackStateChanged(isPushedOver: Bool) {
        if isPushedOver {
            hasBeenStacked = true
            isStacked = wasPushed
        } else if hasBeenStacked {
            isStacked = false
        }
    }

    /// The originating window value's UUID (used for RestoredWindowTracker).
    var windowValueId: UUID

    /// This window's originating value, for standalone (non-pushed) windows only.
    /// Registered with AppModel so saved window groups can capture open video
    /// windows; nil for pushed windows, which aren't independently restorable.
    var popOutWindowValue: VideoWindowValue?

    /// Shared app state (browse list, global settings, API client).
    let appModel: AppModel

    // MARK: - Navigation Snapshot

    /// Snapshot of the gallery video list when this window opened. Navigation
    /// operates over this private copy + lazily-loaded pages, never mutating
    /// AppModel state, so each window navigates independently.
    var galleryVideos: [GalleryVideo]

    /// Current index into `galleryVideos`.
    var currentIndex: Int

    /// True when `galleryVideos` is a complete list carried by the window value
    /// (Local tab) rather than the paginated app-gallery snapshot. Preserved
    /// across pop-out so navigation survives.
    let usesStaticGalleryList: Bool

    /// Video source used for lazy pagination.
    let videoSource: any VideoSource

    /// Filter snapshot from when this window opened.
    let snapshotFilter: SceneFilterCriteria

    var currentPage: Int
    var hasMorePages: Bool
    let pageSize: Int
    var isLoadingMoreVideos: Bool = false
    let prefetchThreshold: Int = 5

    // MARK: - 3D / Viewing Mode (per-window intent)

    /// nil = auto-detect, true = force 3D, false = force 2D.
    var stereoscopicOverride: Bool? {
        // 2D and live 3D are different players; each starts at 0.
        didSet { if oldValue != stereoscopicOverride { carryPositionToNextRenderer(reason: "3D mode change") } }
    }
    /// A 3D video the window can't show live: the original is one only WebKit
    /// plays and the server has no transcode to swap to. It plays flat and
    /// `shouldUse3DMode` reads false until the renderer is resolved again.
    private(set) var live3DUnavailable = false
    /// Chosen stereoscopic settings for this window's video.
    var video3DSettings: Video3DSettings?

    /// Real-time fake-3D conversion of a mono video (windowed, no precompute).
    /// Distinct from `stereoscopicOverride`, which presents a genuinely
    /// stereoscopic source (SBS / MV-HEVC). Only applies to AVFoundation-
    /// decodable videos (the `.nativeMetal` renderer).
    var pseudo3DEnabled: Bool = false {
        // Leaving fake-3D mounts a fresh flat player, which starts at 0.
        didSet {
            if oldValue, !pseudo3DEnabled { carryPositionToNextRenderer(reason: "leaving fake-3D") }
            if !oldValue, pseudo3DEnabled { loadDepthTrack() }
            #if HYPNOS_YOUTUBE
            if oldValue != pseudo3DEnabled { applyYouTubeAI3DLimit() }
            #endif
        }
    }
    /// Depth/convergence tuning for the fake-3D warp.
    var pseudo3DSettings: Pseudo3DSettings = .default

    // MARK: - Per-Window Visuals

    var isFlipped: Bool = false
    /// Per-window visual adjustments tier (falls back to global when unmodified).
    var currentAdjustments: VisualAdjustments = VisualAdjustments()
    var playbackRenderer: PlaybackRenderer = .resolving
    /// True once this window has swapped the original file for the server's
    /// transcode (`GalleryVideo.transcodeStreamURL`) — either because the
    /// original proved undecodable or because a feature needed AVFoundation.
    /// Reset on every video switch so each video starts on its original.
    var usingTranscodedStream: Bool = false
    /// The Stash 1080p endpoint is used only while AI 3D is active.
    var ai3DUsesStashTier = false
    /// The Library stream is scaled to 1080p for AI 3D.
    var ai3DAutoCappedLibrary = false
    /// The viewer lifted AI 3D's 1080p60 limit for this video.
    var ai3DFullResolution = false
    /// The picture 2D playback decodes, for AI 3D to know how big the source is.
    var flatPictureSize: CGSize?
    /// Native video pixel aspect (width/height), reported once the first frame's
    /// size is known. Used to aspect-fit the native Metal player so it never
    /// stretches when the window can't match the video's aspect (tall videos).
    var videoAspectRatio: CGFloat?
    /// The decoded picture's size and frame rate, from whichever renderer
    /// draws it, for the control strip's readout. Written only on a change
    /// (the strip reads them); cleared with each new video.
    private(set) var pictureSize: CGSize?
    /// The format chosen in the 3D panel for this video, over what was
    /// detected (`VRFormatOverrides`): a flat projection without a layout is
    /// 2D, with one packed 3D, an immersive one VR. Nil: automatic.
    var vrOverride: VRFormat? {
        didSet {
            guard vrOverride != oldValue else { return }
            VRFormatOverrides.shared.set(vrOverride, for: video.identity)
        }
    }
    /// What the picture was found to be (`VideoFormatAnalyzer`, cached per
    /// video in `VideoFormatAnalysisStore`); nil until it has been looked at.
    var formatAnalysis: VideoFormatAnalysis?
    /// A frame of the video, small, for the 3D panel's preview.
    var formatPreview: CGImage?
    @ObservationIgnored var formatAnalysisTask: Task<Void, Never>?
    /// The picture of this video has been looked at (or the look failed):
    /// it is done once, a few seconds into playback, and never again for the
    /// same video (see `analyzeFormatIfNeeded`).
    @ObservationIgnored var formatCheckDone = false
    /// The viewer has this VR video around them (View Mode → VR, or on its
    /// own when it opened: `Cinema`'s window host follows it).
    var wantsVR = false
    /// VR started on its own for this video already; leaving VR keeps it left.
    @ObservationIgnored var startedVRAutomatically = false
    /// The guesses offered side by side under the window (Fisheye 180° /
    /// 190° / flat 180°…), each tap showing that one; nil when not comparing.
    var formatCompare: [FormatCandidate]?

    /// What the video is without the viewer's say: the picture's analysis
    /// when it is sure, else what the tags and name say (the packing then
    /// settled by the frame's shape: `Clip_180.mp4` at 2:1 is side by side).
    var detectedFormat: VRFormat {
        var named = video.vrFormat
            ?? Video3DSettings.from(video: video).map { VRFormat(layout: $0.packedLayout, projection: .flat) }
            ?? VRFormat(layout: nil, projection: .flat)
        if named.projection.isImmersive, named.layout == nil, let size = pictureSize {
            named.layout = VRFormatDetector.packing(for: named.projection, width: Int(size.width), height: Int(size.height))
        }
        guard let analysis = formatAnalysis, analysis.confidence >= Self.formatConfidence else { return named }
        var format = analysis.format
        // Most of this library is rendered (Blender), whose fisheye camera
        // is 180° by default; the picture can't measure the lens, so a
        // fisheye it found gets that rather than a camera lens's 190°.
        if analysis.projectionSource != .name, analysis.projectionSource != .container,
           !(video.vrFormat?.projection.isFisheye ?? false),
           case .fisheye(_, let ellipse) = format.projection {
            format.projection = .fisheye(fieldOfView: Self.renderedFisheyeFieldOfView, ellipse: ellipse)
        }
        // Tags and names are chosen by people: their projection stands over
        // one the picture only guessed from its shape. Not over lens circles
        // the picture saw (a generic "180" tag on a fisheye render), nor a
        // named fisheye's lens angle over the picture's ellipse.
        if let tagged = video.vrFormat, tagged.projection.isImmersive,
           analysis.projectionSource != .container {
            switch (tagged.projection, format.projection) {
            case (.fisheye(let fieldOfView, _), .fisheye(_, let ellipse)):
                format.projection = .fisheye(fieldOfView: fieldOfView, ellipse: ellipse)
            case (_, .fisheye) where analysis.projectionSource == .picture:
                break
            default:
                format.projection = tagged.projection
            }
            if format.layout == nil { format.layout = named.layout }
        }
        return format
    }

    /// How sure the analysis must be to be used without asking.
    static let formatConfidence = VideoFormatAnalysisStore.confidenceToApply

    /// The format in force: the viewer's choice, else what was detected.
    var videoFormat: VRFormat { vrOverride ?? detectedFormat }
    var isVRVideo: Bool { videoFormat.projection.isImmersive }

    /// The video's VR format for the sphere; nil for a video that isn't VR.
    var vrFormat: VRFormat? { isVRVideo ? videoFormat : nil }
    private(set) var pictureFrameRate: Double?
    /// Smooth Motion doubles what is shown (`noteSmoothMotionDoubling`).
    private(set) var smoothMotionDoubling = false
    /// The size AI Upscaling shows the picture at while it upscales it
    /// (`noteUpscaledPictureSize`); nil while frames show as decoded.
    private(set) var upscaledPictureSize: CGSize?
    /// What the frames on screen are (transfer function, Dolby Vision RPU),
    /// from whichever renderer draws them; nil until one says, and for
    /// WebKit, which can't (`VideoWindowModel+PlaybackInfo`).
    var pictureFrameRange: VideoFrameRange?
    /// Why this video's original doesn't play natively, as each fallback
    /// found it (the remux service's decline reason). Cleared with
    /// the video.
    var playbackRefusals: [String] = []
    /// Why the Library stream plays at its level.
    var streamLevelReason: PlaybackLevelReason?
    /// What Jellyfin's encoder is doing for the server stream playing.
    var serverTranscode: LibraryTranscodeInfo?
    @ObservationIgnored var serverTranscodeTask: Task<Void, Never>?

    // MARK: - Playback State (driven by the WebVideoPlayerView JS bridge)

    #if os(iOS)
    @ObservationIgnored var currentTime: Double = 0 {
        didSet { refreshOfferedSegment() }
    }
    #else
    // Must stay observed: the visionOS scrub bar and timestamp read it.
    var currentTime: Double = 0 {
        didSet { refreshOfferedSegment() }
    }
    #endif
    var duration: Double = 0
    var isPaused: Bool = true {
        didSet {
            #if os(iOS) || os(tvOS)
            // Every renderer reports here; the Metal one alone wouldn't hold
            // the screen on (`IdleTimerHold`).
            if oldValue != isPaused { IdleTimerHold.set(!isPaused, for: self) }
            #endif
        }
    }
    /// Seeded from AppModel.videoAutoplayMuted in init (autoplay defaults to
    /// muted unless the setting says otherwise); toggled via the control bar.
    var isMuted: Bool = true {
        didSet { if isMuted != oldValue { syncObjectAudioVolume() } }
    }
    /// 0…1, shared by every player and remembered between launches
    /// (`PlayerVolume`); mute sits on top of it.
    var volume: Double = PlayerVolume.saved {
        didSet { if volume != oldValue { syncObjectAudioVolume() } }
    }
    /// A film's object audio plays beside the picture through the film engine
    /// (`VideoWindowModel+ObjectAudio`); the view hosts its sound stage.
    var objectAudioActive = false
    @ObservationIgnored var objectAudio: WindowObjectAudio?

    /// What holds the picture still while it means to play: AI Captions or
    /// On-Screen Text waiting for their analysis, a film's object audio
    /// waiting for a segment. Each releases only its own hold.
    enum PlaybackHold: Hashable { case captions, objectAudio }
    @ObservationIgnored private var playbackHolds: Set<PlaybackHold> = []
    @ObservationIgnored private var playbackHoldCommand: ((Bool) -> Void)?

    /// The renderer's hold, which a new renderer starts with as it stands.
    func bindPlaybackHold(_ command: @escaping (Bool) -> Void) {
        playbackHoldCommand = command
        if !playbackHolds.isEmpty { command(true) }
    }

    func setPlaybackHold(_ hold: PlaybackHold, _ held: Bool) {
        let was = !playbackHolds.isEmpty
        if held { playbackHolds.insert(hold) } else { playbackHolds.remove(hold) }
        let now = !playbackHolds.isEmpty
        // Captions report each change; the renderer is told what is in force.
        if now != was || hold == .captions { playbackHoldCommand?(now) }
    }
    /// End of the last buffered range (seconds).
    #if os(iOS)
    @ObservationIgnored var bufferedEnd: Double = 0
    #else
    var bufferedEnd: Double = 0
    #endif
    /// The Audio menu's tracks and the one playing (see
    /// `VideoWindowModel+AudioTracks`).
    var audioTracks: [VideoAudioTrack] = []
    var selectedAudioTrack: VideoAudioTrack.ID?
    /// The Library title's audio stream the viewer picked, kept through
    /// quality changes; nil follows the server's default.
    @ObservationIgnored var libraryAudioStreamIndex: (itemId: String, index: Int)?
    @ObservationIgnored var libraryAudioTracks: (itemId: String, tracks: [LibraryAudioTrack])?
    @ObservationIgnored var audioTracksTask: Task<Void, Never>?
    @ObservationIgnored var playingAudioTask: Task<Void, Never>?
    /// Each listed track's option paired with its Stable Audio copy's
    /// (`VideoWindowModel+AudioTracks`); empty when there are none.
    var stableAudioPairs: [Int: Int] = [:]
    /// The volume popover's Stable Audio switch (`StableAudioSetting`).
    var stableAudioOn = StableAudioSetting.isOn
    /// Stable Audio is on but not heard yet: the remux is still making the copy's
    /// segment at the playhead, or the EQ stream hasn't taken the sound over
    /// (`watchStableAudioPreparation`). Shown as a badge in the picture's corner.
    var stableAudioPreparing = false
    /// The remux's count of levelled Stable segments when the switch picked a copy.
    @ObservationIgnored var stableAudioSwitchMark: Int?
    @ObservationIgnored var stableAudioWatchTask: Task<Void, Never>?
    /// Track index played before Stable Audio auto-switched to a surround
    /// counterpart, so turning Stable Audio off restores it (cleared on
    /// manual track selection or video switch).
    @ObservationIgnored var preStableAudioTrackIndex: Int?
    /// The stereo engine's player (live 3D, AI 3D), whose audio options the
    /// Audio menu and Stable Audio pick from while it plays.
    @ObservationIgnored private(set) weak var stereoAudioPlayer: AVPlayer?

    /// Playback speed (1 is normal), chosen from the bar's Speed menu. Kept
    /// for this window, through every renderer change and the next video;
    /// a new window starts at 1×.
    private(set) var playbackSpeed: Double = 1
    /// This video's Smooth Motion choice, from the View Mode menu; nil
    /// follows Settings → AI Features (its default, then Smart Activation).
    /// Carried to the next video in the window.
    var smoothMotionOverride: Bool?
    /// Whether this video's frames are interpolated (flat player, AI 3D).
    var smoothMotion: Bool {
        smoothMotionOverride ?? smartSmoothMotionDecision ?? appModel.smoothMotion
    }
    /// This video's AI Upscaling choice, from the View Mode menu; nil follows
    /// Settings → AI Features (its default, then Smart Activation). Carried to
    /// the next video like Smooth Motion's.
    var aiUpscalingOverride: Bool?
    /// Whether the flat player upscales this video's frames
    /// (`NativeMetalVideoPlayerView`, Vergence's `UpscalingFrameSource`).
    var aiUpscaling: Bool {
        aiUpscalingOverride ?? smartUpscalingDecision ?? appModel.aiUpscaling
    }
    /// This video's AI HDR choice, from the View Mode menu; nil follows
    /// Settings → AI Features → AI HDR for Videos. Carried to the next video.
    var aiHDROverride: Bool?
    /// Whether this SDR video requests AI HDR gain grids from Compute Assist.
    var aiHDREnabled: Bool {
        aiHDROverride ?? appModel.aiHDRVideos
    }
    /// True when the video is known to already carry real HDR (PQ, HLG, or
    /// Dolby Vision), from decoded frames, Library metadata, or YouTube master.
    var isRealHDRVideo: Bool {
        if let frames = pictureFrameRange, frames.transfer != .sdr { return true }
        if let range = librarySource?.range, range.kind != .sdr { return true }
        #if HYPNOS_YOUTUBE
        if case .youtube = analysisSource, let master = youTubeMaster, YouTubeRenditions.offersHDR(master.text) {
            return true
        }
        #endif
        return false
    }

    // MARK: Smart Activation (`SmartActivation`)

    /// The device's strain and the video's frame rate, as of this video's
    /// first measurements. Decided once per video so a feature is not turned
    /// on mid-play (it reloads the 3D pipeline) or flapped by a thermal blip
    /// or a rate reading that wobbles. Cleared by `switchToVideo`.
    private var smartConditions: SmartActivation.Conditions?
    private var smartFrameRate: Double?

    private func latchSmartConditions() {
        if smartConditions == nil { smartConditions = SmartActivation.Conditions.current }
        if smartFrameRate == nil { smartFrameRate = pictureFrameRate }
    }

    /// This video as the Smart Activation rules ask about it.
    private var smartSubject: SmartRule.Subject {
        SmartRule.Subject(frameRate: smartFrameRate,
                          longSide: pictureSize.map { Int(max($0.width, $0.height).rounded()) },
                          isSDR: pictureFrameRange.map { $0.transfer == .sdr },
                          strained: smartConditions?.isStrained ?? false,
                          onBattery: smartConditions?.onBattery,
                          batteryPercentage: smartConditions?.batteryPercentage)
    }

    /// What Smooth Motion's rules say for this video: nil with Smart
    /// Activation off, before anything is measured, or when no rule fits.
    private var smartSmoothMotionDecision: Bool? {
        guard appModel.smartSmoothMotion, smartFrameRate != nil else { return nil }
        return SmartActivation.decision(appModel.smartRules.smoothMotion, for: smartSubject)
    }

    /// What AI Upscaling's rules say for this video, once its size is known.
    private var smartUpscalingDecision: Bool? {
        guard appModel.smartUpscaling, pictureSize != nil, smartConditions != nil else { return nil }
        return SmartActivation.decision(appModel.smartRules.upscaling, for: smartSubject)
    }

    /// Smooth Motion is on or off because a Smart Activation rule chose it,
    /// for the View Mode menu to say so.
    var smoothMotionIsAutomatic: Bool {
        smoothMotionOverride == nil && smartSmoothMotionDecision != nil
    }

    /// AI Upscaling is on or off because a Smart Activation rule chose it.
    var upscalingIsAutomatic: Bool {
        aiUpscalingOverride == nil && smartUpscalingDecision != nil && upscalingApplies
    }

    /// Critical memory pressure (`AppModel`'s dispatch source): turn Smooth
    /// Motion off for this window. Its presenter, interpolator pools and
    /// read-ahead frames are the biggest allocation a playing picture owns
    /// (hundreds of MB at 1080p, over a GB at 4K), and the picture plays on
    /// without them at its own frame rate. It goes through the same override
    /// the View Mode menu sets, so the renderers drop it the way they do for a
    /// tap and the menu shows it off; the viewer can turn it back on.
    func shedMemoryForPressure() {
        guard smoothMotion, smoothMotionApplies else { return }
        smoothMotionOverride = false
        AppLogger.videoWindow.warning("Memory pressure: Smooth Motion turned off for this window")
    }

    /// A 3D Library title's analysis track (`SmoothMotionTracks`), which lets
    /// live 3D get in-between frames for both eyes. Nil for anything else.
    private(set) var sharedFields: AnalysisTrackFieldProvider?
    @ObservationIgnored private var sharedFieldsTask: Task<Void, Never>?
    /// The track, while live 3D plays (what the stereo player is handed).
    var liveStereoSharedFields: SharedFieldProvider? { liveStereoLayout != nil ? sharedFields : nil }
    /// A 2D Library title's fields from an analysis coordinator
    /// (`SmoothMotionTracks.monoFields`), for Smooth Motion in the flat
    /// player and in AI 3D: pairs they cover skip the device's interpolator.
    private(set) var monoSharedFields: AnalysisTrackFieldProvider?
    /// AI 3D's depth for a 2D Library title from an analysis coordinator
    /// (`SmoothMotionTracks.depthTrack`), asked for when real-time AI 3D
    /// engages; `depthTrackID` changes with it, for the player to pick it up.
    private(set) var depthTrack: AnalysisDepthTrack?
    /// AI HDR's gain grids for an SDR Library title, from an analysis
    /// coordinator (`SmoothMotionTracks.gainGrids`), while Settings › AI HDR
    /// for Videos is on. The players apply them only to SDR frames.
    private(set) var aiHDR: GainGridPlayback?
    @ObservationIgnored private var aiHDRTask: Task<Void, Never>?
    /// What AI 3D's stereo player is handed from workers (live 3D has its own picture).
    var stereoWorkerAnalysis: StereoWorkerAnalysis {
        liveStereoLayout == nil
            ? StereoWorkerAnalysis(depthTrack: depthTrack, depthTrackID: depthTrackID, gainGrids: aiHDR)
            : StereoWorkerAnalysis(depthTrackID: depthTrackID)
    }
    private(set) var depthTrackID = 0
    @ObservationIgnored private var depthTrackTask: Task<Void, Never>?
    /// What the stereo player is handed: live 3D's track, or AI 3D's 2D one.
    var stereoPlayerSharedFields: SharedFieldProvider? {
        liveStereoLayout != nil ? sharedFields : monoSharedFields
    }
    /// True while the user is dragging the scrubber — suppresses incoming
    /// timeupdate writes so the thumb doesn't fight the drag.
    var isScrubbing: Bool = false {
        didSet { refreshOfferedSegment() }
    }

    // MARK: - Load Status

    /// True once the player has reported the video's size, i.e. there is a
    /// picture in the window. Until then the chrome stays up: a player that
    /// never produces a frame is an empty, transparent window, and with the
    /// ornament auto-hidden there was nothing left to see or tap.
    private(set) var hasPresentedVideo = false
    /// The stereo picture is loading its depth model or working out its first
    /// frames, behind the player's loading card. The chrome stays up: with no
    /// picture yet, a window whose chrome hid showed nothing at all.
    private(set) var isPreparingStereoPicture = false
    /// Nothing has appeared `loadStallTimeout` after the player started.
    private(set) var isLoadStalled = false
    /// Every renderer has given up on this video. Shown in place of the video.
    private(set) var playbackFailure: String?
    /// Bumped by Retry; part of the players' view identity, so a retry
    /// rebuilds the player rather than reusing the one that failed.
    private(set) var playbackAttempt = 0
    @ObservationIgnored private var loadStallTask: Task<Void, Never>?
    static let loadStallTimeout: Duration = .seconds(20)

    /// The native renderer's player, lent to the cinema's big screen. Set by
    /// `NativeMetalVideoPlayerView` as it loads and tears down; observe
    /// `nativePlayerGeneration` for changes.
    @ObservationIgnored private(set) weak var nativePlayer: AVPlayer?
    /// Retains the native renderer so it can move with this model to a new scene.
    @ObservationIgnored var nativeCoordinatorForHandoff: NativeMetalVideoPlayerView.Coordinator?
    @ObservationIgnored private var windowHandoffPending = false
    @ObservationIgnored private var suppressResumeAfterHandoff = false
    private(set) var nativePlayerGeneration = 0

    /// The cinema's big screen shows this window's picture: a new episode
    /// stays 2D rather than starting AI 3D or a stereo video's 3D in the
    /// window, and a WebKit-only source goes straight to the transcode.
    var holdsBigScreen = false

#if os(visionOS)
    /// The stereo engine drawing this window's 3D picture (live 3D or AI
    /// 3D), which Big Screen borrows the plane of. Set by the stereo player.
    private(set) weak var stereoEngine: Pseudo3DStereoEngine?

    func noteStereoEngine(_ engine: Pseudo3DStereoEngine?) {
        guard stereoEngine !== engine else { return }
        stereoEngine = engine
    }
    #endif

    func noteNativePlayer(_ player: AVPlayer?) {
        guard nativePlayer !== player else { return }
        nativePlayer = player
        nativePlayerGeneration += 1
        Self.withNativePlayers.add(self)
        if player != nil {
            analyzeFormatIfNeeded()
            // The 3D panel shows this window: a frame of what plays now (the
            // next video's analysis may come from the cache, with no frame).
            if appModel.video3DPanelTarget === self { refreshFormatPreview() }
        }
        // A restored window can be disconnected before its player exists.
        if sceneDisconnected { Self.silence(player) }
        refreshAudioTracks()
        if !sceneDisconnected { refreshObjectAudio() }
    }

    /// Keep the live model and coordinator through a pushed-to-pop-out move.
    /// This preserves YouTube's active HLS item and buffer as well as its
    /// current playhead and rendition state.
    func prepareForWindowHandoff() -> Bool {
        guard !windowHandoffPending, playbackRenderer == .nativeMetal,
              let coordinator = nativeCoordinatorForHandoff else { return false }
        windowHandoffPending = true
        coordinator.prepareForWindowHandoff()
        return true
    }

    func cancelWindowHandoff() {
        guard windowHandoffPending else { return }
        windowHandoffPending = false
        nativeCoordinatorForHandoff?.cancelWindowHandoff()
        cleanup()
    }

    func adoptPopOutValue(_ value: VideoWindowValue) {
        guard windowHandoffPending, value.video.identity == video.identity else { return }
        if let old = popOutWindowValue {
            appModel.unregisterVideoWindow(video: video, windowValueId: old.id)
        }
        wasPushed = false
        isStacked = false
        windowValueId = value.id
        popOutWindowValue = value
        suppressResumeAfterHandoff = true
        appModel.registerVideoWindow(video: video, windowValue: value)
    }

    func consumeHandoffResumeSuppression() -> Bool {
        defer { suppressResumeAfterHandoff = false }
        return suppressResumeAfterHandoff
    }

    /// What the equalizer found on the playing item's audio: a tap, the stream path (HLS), or why
    /// neither (`AudioEQMenu` says so). Nil until known, and while a new item loads.
    private(set) var audioEQResult: EQAttachResult?

    /// What the playing item's audio decodes to (channels, codec), for the info panel; nil until the
    /// item says, and while a new one loads (`readPlayingAudio`).
    private(set) var playingAudio: PlayingAudio?

    func notePlayingAudio(_ audio: PlayingAudio?) {
        guard playingAudio != audio else { return }
        playingAudio = audio
    }

    func noteAudioEQ(_ result: EQAttachResult?) {
        guard audioEQResult != result else { return }
        audioEQResult = result
    }

    /// A renderer let `player` go: forgotten only if it is still this
    /// window's (a rebuilt renderer registers its new player first, and the
    /// old one's teardown used to clear it: the stuck-player watch, the audio
    /// menu and the captions then saw no player for the rest of the video).
    func releaseNativePlayer(_ player: AVPlayer) {
        subtitles.releaseAnalysisPlayer(player)
        guard nativePlayer === player else { return }
        noteNativePlayer(nil)
    }

    func releaseStereoAudioPlayer(_ player: AVPlayer?) {
        if let player { subtitles.releaseAnalysisPlayer(player) }
        guard stereoAudioPlayer == nil || stereoAudioPlayer === player else { return }
        noteStereoAudioPlayer(nil)
    }

    func noteStereoAudioPlayer(_ player: AVPlayer?) {
        guard stereoAudioPlayer !== player else { return }
        stereoAudioPlayer = player
        Self.withNativePlayers.add(self)
        refreshAudioTracks()
        if !sceneDisconnected { refreshObjectAudio() }
    }

    @ObservationIgnored private var sceneDisconnected = false

    /// The window's scene is gone, whether or not SwiftUI says so: nothing
    /// of it may play on (see `SceneDelegate.onDisconnect`).
    func sceneDidDisconnect() {
        guard !windowHandoffPending else { return }
        guard !sceneDisconnected else { return }
        sceneDisconnected = true
        Self.silence(nativePlayer)
        pauseCommand?()
        #if os(iOS) || os(tvOS)
        IdleTimerHold.set(false, for: self)
        #endif
        #if os(visionOS)
        // The stereo player's onDisappear doesn't run when the scene goes
        // away in the background, and its pump kept ticking paused for the
        // rest of the session (it even answered stereoEyes captures with the
        // closed window's frame, device 2026-11-02).
        stereoEngine?.cleanup()
        stereoEngine = nil
        #endif
        // The flat Metal player's MTKView kept drawing at up to 120 Hz for the
        // dead scene, with its frame presenter, interpolator pools and
        // textures alive: ~2 GB held after the window closed, and each video
        // opened and closed added another until jetsam's 5 GB limit.
        releaseRendererCommand?()
        releaseRendererCommand = nil
        cleanup()
    }

    /// No item, so nothing resumes it: the renderer plays again on ready.
    private static func silence(_ player: AVPlayer?) {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
    }

    /// Windows that have had a native player, for the `videoAudio` debug
    /// endpoint.
    @ObservationIgnored static let withNativePlayers = NSHashTable<VideoWindowModel>.weakObjects()

    /// Command hooks bound by WebVideoPlayerView.updateUIView (only when this
    /// model is passed as the player's `playbackModel`). They evaluate JS on
    /// the underlying <video> element.
    @ObservationIgnored var playCommand: (@MainActor () -> Void)?
    @ObservationIgnored var pauseCommand: (@MainActor () -> Void)?
    @ObservationIgnored var seekCommand: (@MainActor (Double) -> Void)?
#if HYPNOS_YOUTUBE
    @ObservationIgnored var flashbackScanCommand: (@MainActor (Double) -> [YouTubeFlashbackCandidate])?
    /// The decoded picture at a time (flat Metal player only), for the
    /// SponsorBlock editor; nil with no native frames to read.
    @ObservationIgnored var frameImageCommand: (@MainActor (Double) async -> CGImage?)?
    var flashbackCandidates: [YouTubeFlashbackCandidate] = []
    var flashbackSensitivity: Double = 0.5
    var isScanningFlashbacks = false

    func scanFlashbacks() {
        guard youTubeID != nil, !isScanningFlashbacks else { return }
        isScanningFlashbacks = true
        defer { isScanningFlashbacks = false }
        flashbackCandidates = flashbackScanCommand?(flashbackSensitivity) ?? []
    }

    func seekToFlashback(_ candidate: YouTubeFlashbackCandidate) {
        endScrub(at: candidate.time)
    }
#endif
    @ObservationIgnored var setMutedCommand: (@MainActor (Bool) -> Void)?
    @ObservationIgnored var setVolumeCommand: (@MainActor (Double) -> Void)?
    @ObservationIgnored var setSpeedCommand: (@MainActor (Double) -> Void)?
    /// Bound by `NativeMetalVideoPlayerView`: stops its draw loop and drops the
    /// player, frame presenter, interpolator pools and textures. A scene the
    /// system disconnected gets no `dismantleUIView`, so this is the only way
    /// the flat Metal renderer is ever released (device, 2026-11-07).
    @ObservationIgnored var releaseRendererCommand: (@MainActor () -> Void)?
    /// Floats the picture over other apps, or brings it back (iOS, macOS;
    /// the native renderer's `VideoPictureInPicture`).
    @ObservationIgnored var togglePictureInPictureCommand: (@MainActor () -> Void)?
    /// The system can float this window's picture now (a native player with a
    /// picture, on a device that has Picture in Picture).
    private(set) var pictureInPicturePossible = false
    /// The picture floats over other apps; the window plays on in the background.
    private(set) var pictureInPictureActive = false

    func notePictureInPicture(possible: Bool, active: Bool) {
        if pictureInPicturePossible != possible { pictureInPicturePossible = possible }
        if pictureInPictureActive != active { pictureInPictureActive = active }
        // Closed from the floating window while the app is away: it stops
        // as leaving the app would have stopped it.
        if !active, backgroundedAt != nil, isInActiveRoom { isInActiveRoom = false }
    }

    // MARK: - A-B Loop

    /// Owns the A-B loop state machine (was a VideoWindowView @State). The
    /// player view binds its queryCurrentTime/setLoopBounds closures.
    let loopController = VideoLoopController()

    // MARK: - Subtitles

    /// The current video's subtitle tracks (Stash captions, Jellyfin
    /// streams), drawn by every renderer this window uses.
    let subtitles = SubtitleController()
    /// Skip Intro / Skip Credits for a Library title.
    let segmentSkipper = MediaSegmentSkipper()

    // MARK: - Streaming Quality (Library titles; see +StreamQuality)

    /// What the viewer chose: the saved preference, until they pick another.
    var qualityPreference: LibraryStreamQuality = .preferred
    /// A new stream at another quality is being fetched.
    var isChangingQuality = false
    /// Shown under the window for a few seconds after Auto lowered quality, or
    /// to say why the chosen sound isn't what plays.
    var qualityNotice: String?
    /// The Sound format in force (`LibraryAudioPreference`).
    var soundPreference: LibraryAudioPreference = .preferred
    /// The Library title whose sound reason has been said.
    @ObservationIgnored var soundReasonShown: String?
    /// The picture is Dolby Vision profile 5 (`notePictureNeedsSystemRenderer`).
    private(set) var pictureNeedsSystemRenderer = false
    /// The player is waiting for data while it means to play.
    var isBuffering = false
    @ObservationIgnored var stallMonitor = StreamStallMonitor()
    @ObservationIgnored var stallPollTask: Task<Void, Never>?
    @ObservationIgnored var qualityNoticeTask: Task<Void, Never>?
    @ObservationIgnored var qualitySwitchTask: Task<Void, Never>?
    @ObservationIgnored var startupQualityTask: Task<Void, Never>?
    /// The current title's own bitrate, once asked.
    @ObservationIgnored var sourceBitrate: (itemId: String, bitrate: Int?)?
    /// The current title's own picture (size, bitrate), for which levels the
    /// Quality menu offers; nil until the server answers.
    var librarySource: LibrarySourcePicture?
    @ObservationIgnored var librarySourceItemId: String?
    /// Consecutive stereo-pump reports of frames being dropped (see
    /// `noteStereoPerformance`).
    @ObservationIgnored var stereoLoadStrikes = 0
    /// The largest picture the player may pick from an adaptive stream;
    /// zero leaves it to the player. Players apply it live.
    var maximumPictureResolution: CGSize = .zero
    /// Reports before this are ignored: the picture just engaged, or the
    /// window just acted on an overload.
    @ObservationIgnored var stereoLoadGraceUntil = Date.distantPast
    /// The video the "can't keep up" advice was last shown for, once each.
    @ObservationIgnored var stereoLoadAdvisedIdentity: String?

    // MARK: - Share

    var isPreparingShare: Bool = false
    var shareFileURL: URL?
    /// The size-and-quality question Share (or a YouTube download) puts up before fetching anything.
    var downloadOffer: DownloadOffer?

    // MARK: - UI Visibility

    var isUIHidden: Bool = false {
        didSet { refreshOfferedSegment() }
    }
    var isWindowControlsHidden: Bool = false
    /// Whether this window is in the user's current room (drives auto-resume).
    var isInActiveRoom: Bool = true
    /// True when visionOS restored this pop-out (vs. a fresh user open); starts
    /// with chrome hidden instead of arming the reveal timer.
    var isRestoredPopOut: Bool = false

    @ObservationIgnored var autoHideTask: Task<Void, Never>?
    @ObservationIgnored var windowControlsHideTask: Task<Void, Never>?

    /// Open ornament menus / popovers. `>0` pauses auto-hide so chrome doesn't
    /// vanish mid-selection.
    /// The ornament menus that said they opened and haven't said they
    /// closed, by name: a menu reporting twice (nested menus have) still
    /// counts once, and every change is logged with the name, so a menu
    /// that never reports closing can be found from the console.
    private(set) var openOrnamentMenus: Set<String> = []
    var openOrnamentMenuCount: Int { openOrnamentMenus.count }
    var showMediaInfo: Bool = false
    var showAdjustments: Bool = false
    var showShareSheet: Bool = false

    /// An *overlapping* menu/dropdown/sheet is open — used to fade the fake-3D
    /// video so it doesn't occlude that chrome. Excludes `showAdjustments`: the
    /// adjustments panel is a side ornament that doesn't overlap the video, so
    /// the video should stay fully visible while editing.
    var isChromeModalOpen: Bool {
        showMediaInfo || showShareSheet || openOrnamentMenuCount > 0
            || showPseudo3DModePrompt || showDepthModelSetup
    }

    /// The ornament "menus" that are popovers: the control strip's More,
    /// Cinema, the title's Details and the bar's choices (view mode,
    /// quality, subtitles, speed, equalizer).
    static let popoverMenuNames: Set<String> = ["More", "Cinema", "Sound & Cinema", "Details", "Playback Info", "View Mode", "Quality", "Subtitles", "Audio", "Speed", "Equalizer", "YouTube Details"]

    /// Only popovers are open: they keep the gaze even with the stereo
    /// picture tappable, so a tap on the picture can close them. A real menu
    /// opened from them takes the picture's input away again.
    var pictureTakesInputWithChrome: Bool {
        !openOrnamentMenus.isEmpty && openOrnamentMenus.isSubset(of: Self.popoverMenuNames)
            && !showMediaInfo && !showShareSheet
    }

    /// Bumped to close the control bar's More popover from outside it.
    private(set) var menuDismissals = 0

    /// Whether any chrome is open that should pin the ornament/control bar.
    var hasOpenPopover: Bool {
        showMediaInfo || showAdjustments || showShareSheet || isScrubbing || openOrnamentMenuCount > 0
            || showPseudo3DModePrompt || showDepthModelSetup
    }

    @ObservationIgnored private var didStart = false
    /// Playable file URL for a Photos-backed video, resolved once per video.
    ///
    /// Not persisted and never used as identity: it points into the Photos
    /// library (or a one-off export) and is valid for this launch only. The
    /// `photos-asset:///` URL in `video.streamURL` remains the stable key.
    @ObservationIgnored private var resolvedPhotosStreamURL: URL?
    @ObservationIgnored private var photosResolveTask: Task<Void, Never>?
    /// A Matroska/WebM original the native player can't open, remuxed to HLS
    /// on loopback (`MatroskaRemuxService`); resolved once per video.
    ///
    /// Like `resolvedPhotosStreamURL`, valid for this launch only and never
    /// identity: `video.streamURL` keeps the original, which is what a
    /// window restored after a relaunch resolves again.
    @ObservationIgnored private(set) var remuxedStreamURL: URL?
    /// The native player failed on this video's remux: the original goes to
    /// WebKit (or the transcode) instead, as before the remux existed.
    @ObservationIgnored private var remuxRefused = false
    /// A server's MP4 whose chunks are too big for the native player to
    /// stream reliably, played re-indexed from loopback (`MP4ReindexService`);
    /// resolved once per video, never identity, like `remuxedStreamURL`.
    @ObservationIgnored private(set) var reindexedStreamURL: URL?
    /// The native player failed on the re-indexed file: the original plays.
    @ObservationIgnored private var reindexRefused = false

    /// The window is given another stream of the same title (another quality or
    /// sound): the repackaging of the old one is no longer what plays.
    func forgetRepackagedStream() {
        remuxedStreamURL = nil
        remuxRefused = false
        reindexedStreamURL = nil
        reindexRefused = false
    }
    /// Rebuilds a native player that waits for data it has stopped fetching.
    @ObservationIgnored var stuckPlayerWatch = StuckPlayerWatch()
    @ObservationIgnored private var playbackRendererTask: Task<Void, Never>?
    #if HYPNOS_YOUTUBE
    /// The YouTube rendition chosen for this window, by its size class (1080
    /// for 1080p); nil is Auto. Starts at the saved preference and becomes
    /// what the video has once its renditions are read.
    var youTubeChosenHeight: Int? = YouTubeQuality.preferred.height
    /// The renditions this video's master offers, highest first; empty
    /// until read, or for a stream that isn't a master (the backend's).
    var youTubeRenditions: [YouTubeRendition] = []
    /// The full master they were read from: what Auto plays, and what a
    /// chosen rendition is cut from.
    @ObservationIgnored var youTubeMaster: (url: URL, text: String)?
    /// Under Auto, the picture height 3D load has lowered the cap to.
    var youTubeAutoHeight: Int?
    /// Under Auto, the one rendition the window serves the player. Auto used
    /// to hand AVPlayer the whole ladder and let it choose, and it chose 720p
    /// for a video whose 4K played fine (its estimate from small range
    /// requests is low). Auto now starts at the best the window may show and
    /// steps down only when the stream stalls (`stepDownYouTubeAuto`).
    var youTubeAutoServedHeight: Int?
    #endif
    #if HYPNOS_YOUTUBE
    /// Resolving a YouTube video again, reading its renditions, and
    /// swapping one in (`VideoWindowModel+YouTube`).
    @ObservationIgnored var youTubeRefreshTask: Task<Void, Never>?
    @ObservationIgnored var youTubeRenditionTask: Task<Void, Never>?
    @ObservationIgnored var youTubeSwapTask: Task<Void, Never>?
    /// Finding the 5.1 track and switching to it (`YouTubeSurround`).
    @ObservationIgnored var youTubeSurroundTask: Task<Void, Never>?
    /// The surround stream failed to play: this video stays stereo.
    @ObservationIgnored var youTubeSurroundRefused = false
    /// The composed master (the player answer's own files) failed to play:
    /// this video plays YouTube's own master (`dropYouTubeDirectFormats`).
    @ObservationIgnored var youTubeDirectRefused = false
    /// When the master playing was last read from YouTube. A player that
    /// fails on a stream older than a moment resolves the video again
    /// (`recoverYouTubeStream`) instead of falling back to WebKit.
    @ObservationIgnored var youTubeStreamReadAt: Date?
    /// When a hung YouTube stream was last resolved again (`checkForHungYouTubeStream`).
    @ObservationIgnored var youTubeHangRecoveries: [Date] = []
    /// What comes after this video: YouTube's autoplay candidate and its
    /// related list, minus hidden channels (`VideoWindowModel+YouTubeNext`).
    var youTubeNext: YouTubeWatchNext?
    /// The seconds left on the "Up Next" card shown when the video ends;
    /// nil while there is no card.
    var youTubeAutoplayCountdown: Int?
    @ObservationIgnored var youTubeNextTask: Task<Void, Never>?
    @ObservationIgnored var youTubeAutoplayTask: Task<Void, Never>?
    @ObservationIgnored var youTubePlayTask: Task<Void, Never>?
    /// The video `youTubeNext` was asked for.
    @ObservationIgnored var youTubeNextFor: YouTubeVideoID?
    /// A related video is being resolved to play.
    var youTubeIsOpeningNext = false
    #endif

    // MARK: - Initialization (side-effect-free)

    init(windowValue: VideoWindowValue, appModel: AppModel) {
        self.video = windowValue.video
        self.wasPushed = windowValue.wasPushed
        self.isStacked = windowValue.wasPushed
        self.windowValueId = windowValue.id
        self.popOutWindowValue = windowValue.wasPushed ? nil : windowValue
        self.appModel = appModel
        self.stereoscopicOverride = windowValue.stereoscopicOverride
        self.video3DSettings = windowValue.video3DSettings
        self.vrOverride = VRFormatOverrides.shared.format(for: windowValue.video.identity)
        self.formatAnalysis = VideoFormatAnalysisStore.shared.analysis(for: windowValue.video.identity)
        self.pseudo3DEnabled = windowValue.pseudo3DEnabled
        self.pseudo3DSettings = windowValue.pseudo3DSettings ?? .default
        self.ai3DFullResolution = AI3DResolutionOverride.isOn(windowValue.video.identity)
        self.isMuted = Self.startsMuted(windowValue.video, appModel: appModel)

        // Snapshot the browse list + pagination so prev/next navigate over this
        // window's own copy (parallels PhotoWindowModel.init). A window value may
        // carry its own complete list (Local tab, which isn't backed by
        // appModel.galleryVideos) — then navigate that fixed list, no pagination.
        self.videoSource = appModel.videoSource
        self.snapshotFilter = appModel.currentVideoFilter
        self.pageSize = appModel.pageSize
        if let list = windowValue.galleryVideos, !list.isEmpty {
            self.usesStaticGalleryList = true
            self.galleryVideos = list
            self.currentIndex = list.firstIndex(of: windowValue.video) ?? 0
            self.currentPage = 0
            self.hasMorePages = false
        } else {
            self.usesStaticGalleryList = false
            self.galleryVideos = appModel.galleryVideos
            self.currentIndex = appModel.galleryVideos.firstIndex(of: windowValue.video) ?? 0
            self.currentPage = appModel.currentVideoPage
            self.hasMorePages = appModel.hasMoreVideoPages
        }

        // NOTE: side effects deferred to start().
    }

    /// Call once from onAppear.
    func start() {
        guard !didStart else { return }
        didStart = true
        SleepTimer.shared.register(self) { [weak self] in self?.pauseForSleepTimer() ?? false }
        subtitles.playhead = { [weak self] in self?.currentTime ?? 0 }
        appModel.lastViewedVideoId = video.id
        appModel.registerWindowModel(self)
        if let popOutWindowValue {
            appModel.registerVideoWindow(video: video, windowValue: popOutWindowValue)
        }
        // A restored window re-engages fake-3D with the default realtime mode;
        // prefer the pre-processed cache when one exists for this video.
        if pseudo3DEnabled, pseudo3DDepthMode == .realtime,
           DepthCacheStore.entry(videoIdentity: video.identity) != nil {
            pseudo3DDepthMode = .cached(videoIdentity: video.identity)
        }
        restorePlaybackIfNeeded()
        // A window restored in AI 3D opens on the Stash tier AI 3D plays.
        if pseudo3DEnabled { ai3DUsesStashTier = wantsAI3DStashTier }
        #if HYPNOS_YOUTUBE
        if !prepareYouTubeStream() { resolvePlaybackRenderer() }
        #else
        resolvePlaybackRenderer()
        #endif
        armLoadStallWatch()
        armStartupQualityWatch()
        refreshOnlineSubtitleQuery()
        subtitles.load(SubtitleSource.forVideo(video))
        loadSharedFields()
    }

    // MARK: - Restart restore

    /// Keeps the Library fallback from replacing a local checkpoint after its seek lands.
    @ObservationIgnored private(set) var restoredInitialPlayback = false
    @ObservationIgnored private var restoreAwaitingPause = false

    private func restorePlaybackIfNeeded() {
        guard let saved = VideoPlaybackRestore.entry(for: windowValueId), saved.identity == video.identity else { return }
        restoredInitialPlayback = true
        restoreAwaitingPause = saved.paused
        if saved.seconds > 0 { resumeAtLibraryPosition(saved.seconds) }
        AppLogger.videoWindow.info("Restoring the playhead at \(saved.seconds, format: .fixed(precision: 2))s, \(saved.paused ? "paused" : "playing", privacy: .public)")
    }

    /// Called with each applied state report: finishes a pending paused
    /// restore, else records the state for the next restart.
    private func noteStateForRestore(paused: Bool) {
        if restoreAwaitingPause {
            guard paused else {
                if duration > 0 { pauseCommand?() }
                return
            }
            restoreAwaitingPause = false
        }
        // A renderer can report an initial zero before the Library lookup.
        // Only record zero once this window has a checkpoint for this item.
        guard currentTime > 0 || VideoPlaybackRestore.entry(for: windowValueId)?.identity == video.identity else { return }
        VideoPlaybackRestore.record(windowID: windowValueId, identity: video.identity, seconds: currentTime, paused: paused)
    }

    /// Which Compute Assist source this window's video belongs to (Jellyfin,
    /// Stash, or non-live YouTube), or nil for local/Photos/VR/live videos.
    var analysisSource: AnalysisSource? {
        guard !isVRVideo else { return nil }
        if let itemId = libraryItemId { return .jellyfin(id: itemId) }
        if let stashId = video.stashId { return .stash(id: stashId) }
        #if HYPNOS_YOUTUBE
        if let yt = youTubeID, !isYouTubeLive { return .youtube(id: yt.rawValue) }
        #endif
        return nil
    }

    /// Per-request metadata/credentials/stream URL for Compute Assist, depending
    /// on the source. Returns nil for YouTube until its upstream stream and
    /// duration are resolved.
    private func analysisPayload(for source: AnalysisSource) async -> AnalysisCoordinator.Payload? {
        switch source {
        case .jellyfin:
            return nil
        case .stash:
            let credential = await appModel.apiClient.analysisCredential()
            return AnalysisCoordinator.Payload(
                credentials: credential.map { ["stash": $0] },
                stashClient: appModel.apiClient,
                stereoFallback: video.stereoscopicFormat
            )
        case .youtube:
            #if HYPNOS_YOUTUBE
            return youTubeAnalysisPayload()
            #else
            return nil
            #endif
        }
    }

    /// Looks for the analysis tracks this video actually needs right now
    /// (Smooth Motion, AI 3D depth, AI HDR), dropping any whose feature is off.
    func loadSharedFields() {
        loadSmoothMotionTrack()
        loadDepthTrack()
        loadAIHDR()
    }

    /// Asks the analysis coordinator for Smooth Motion fields only while Smooth
    /// Motion is active on visionOS/iOS (dropping them when turned off or when
    /// Smart Activation disables interpolation, e.g. on 60 fps streams).
    func loadSmoothMotionTrack() {
        sharedFieldsTask?.cancel()
        sharedFields = nil
        monoSharedFields = nil
        #if os(visionOS) || os(iOS)
        guard smoothMotion, let source = analysisSource else { return }
        let identity = video.identity, name = video.title ?? ""
        let startSeconds = max(currentTime, streamSwitchStart ?? 0)
        guard video.isStereoscopic else {
            sharedFieldsTask = Task { [weak self] in
                guard let self else { return }
                let payload = await self.analysisPayload(for: source)
                if case .youtube = source, payload == nil { return }
                let fields = await SmoothMotionTracks.monoFields(source: source, startSeconds: startSeconds, payload: payload)
                guard !Task.isCancelled, self.video.identity == identity, self.smoothMotion else { return }
                self.monoSharedFields = fields
            }
            return
        }
        sharedFieldsTask = Task { [weak self] in
            guard let self else { return }
            let payload = await self.analysisPayload(for: source)
            if case .youtube = source, payload == nil { return }
            let fields = await SmoothMotionTracks.fields(source: source, name: name, startSeconds: startSeconds, payload: payload)
            guard !Task.isCancelled, self.video.identity == identity, self.smoothMotion else { return }
            self.sharedFields = fields
        }
        #endif
    }

    /// Asks the analysis coordinator for this 2D title's AI 3D depth while
    /// real-time AI 3D is on (the worker's depth costs it far more than
    /// flow, so nothing is asked for otherwise).
    private func loadDepthTrack() {
        depthTrackTask?.cancel()
        if depthTrack != nil {
            depthTrack = nil
            depthTrackID += 1
        }
        guard pseudo3DEnabled, pseudo3DDepthMode == .realtime, !video.isStereoscopic,
              let source = analysisSource else { return }
        let identity = video.identity
        let startSeconds = max(pseudo3DEngageResumeTime ?? 0, currentTime)
        depthTrackTask = Task { [weak self] in
            guard let self else { return }
            let payload = await self.analysisPayload(for: source)
            if case .youtube = source, payload == nil { return }
            let found = await SmoothMotionTracks.depthTrack(source: source, startSeconds: startSeconds, payload: payload)
            guard !Task.isCancelled, self.video.identity == identity, var track = found else { return }
            // Playback outran the worker: the device's model makes the depth from
            // here on (switching back and forth would make the depth jump), and
            // the viewer is told why the server's depth stopped.
            track.onFallingBehind = { [weak self] in
                Task { @MainActor in
                    guard let self, self.video.identity == identity else { return }
                    self.showQualityNotice(String(localized: "Compute Assistance can't keep up with AI 3D here, so this device is making the depth.", comment: "Video window notice"))
                }
            }
            self.depthTrack = track
            self.depthTrackID += 1
        }
    }

    /// Asks the analysis coordinator for this SDR title's gain grids while AI
    /// HDR for Videos is on (and lets them go when it's off or the video is
    /// already real HDR).
    func loadAIHDR() {
        aiHDRTask?.cancel()
        aiHDR = nil
        #if !os(tvOS)
        guard aiHDREnabled, !video.isStereoscopic, !isRealHDRVideo, let source = analysisSource else { return }
        let identity = video.identity
        let startSeconds = max(currentTime, streamSwitchStart ?? 0)
        aiHDRTask = Task { [weak self] in
            guard let self else { return }
            let payload = await self.analysisPayload(for: source)
            if case .youtube = source, payload == nil { return }
            let grids = await SmoothMotionTracks.gainGrids(source: source, startSeconds: startSeconds, payload: payload)
            guard !Task.isCancelled, self.video.identity == identity, self.aiHDREnabled, !self.isRealHDRVideo else { return }
            self.aiHDR = grids
        }
        #endif
    }

    // MARK: - Library titles

    /// What the subtitle finder searches for. A Library title's own `video.title` is just the episode's name
    /// ("Quon Zhang"), which finds nothing, so its series, season and episode are fetched and swapped in.
    private func refreshOnlineSubtitleQuery() {
        let video = self.video
        subtitles.onlineQuery = OnlineSubtitleQuery(video: video)
        guard let itemId = libraryItemId, let library = LibraryService.current() else { return }
        Task { [weak self] in
            guard let item = try? await library.item(id: itemId), let self, self.video.identity == video.identity else { return }
            self.subtitles.onlineQuery = OnlineSubtitleQuery(item: item)
        }
    }

    /// The Jellyfin item this window plays, when it came from the Library.
    var libraryItemId: String? {
        LibraryPlaybackCoordinator.jellyfinItemId(fromVideoIdentity: video.identity)
    }

    /// The viewer's choice from the Repeat button, for as long as the window
    /// is open; nil keeps `loopsByDefault`.
    var loopChoice: Bool?

    /// Whether the video starts over at its end: the viewer's Repeat choice,
    /// else `loopsByDefault`.
    var loopsAtEnd: Bool { loopChoice ?? loopsByDefault }

    /// A clip loops; a Library title plays once. The window was built for
    /// gallery clips and looped everything, so an episode restarted at its
    /// end and the progress reporter told Jellyfin it was back at 0:10.
    var loopsByDefault: Bool {
        #if HYPNOS_YOUTUBE
        if youTubeID != nil { return false }
        #endif
        return libraryItemId == nil
    }

    /// The Repeat button: flips whether the video starts over at its end.
    func toggleLoop() {
        loopChoice = !loopsAtEnd
        if loopsAtEnd {
            // Ended and parked before Repeat went on: an autoplay waiting to
            // start is called off, and the end can be seen again later.
            endHandled = false
            nextEpisodeTask?.cancel()
            #if HYPNOS_YOUTUBE
            cancelYouTubeAutoplay()
            #endif
        }
    }

    /// The current title has reached its end and been handled.
    @ObservationIgnored private var endHandled = false
    @ObservationIgnored private var nextEpisodeTask: Task<Void, Never>?
    /// The video that last played to its end, with its duration. It outlives
    /// the switch to the next episode, which is what lets the progress
    /// reporter, cancelled by that switch, still tell the server the episode
    /// finished: by then the playhead belongs to the next one. Cleared when the
    /// viewer scrubs back from the end.
    @ObservationIgnored private var endedVideo: (identity: String, duration: Double)?

    /// The duration of the video with `identity` if it played to its end, else nil.
    func playedToEndDuration(forVideoIdentity identity: String) -> Double? {
        endedVideo?.identity == identity ? endedVideo?.duration : nil
    }

    /// How close to the end a stopped player counts as finished. Players
    /// park within a frame or two of the duration; the margin covers HLS
    /// durations that run a little past the last frame.
    private static let endTolerance: Double = 0.75

    /// Every renderer reports a title that doesn't loop as paused at its end,
    /// so the end is seen here once for all of them.
    private func noticeEndIfReached(currentTime: Double, duration: Double, paused: Bool) {
        guard !loopsAtEnd, duration > 0 else { return }
        // Scrubbed back from the end: it can finish again, and an autoplay
        // still resolving is called off.
        if endHandled, currentTime < duration - Self.endTolerance - 2 {
            endHandled = false
            endedVideo = nil
            nextEpisodeTask?.cancel()
            #if HYPNOS_YOUTUBE
            cancelYouTubeAutoplay()
            #endif
        }
        guard !endHandled, paused, !isScrubbing,
              currentTime >= duration - Self.endTolerance else { return }
        endHandled = true
        endedVideo = (video.identity, duration)
        revealChrome()
        AppLogger.videoWindow.info("[\(self.videoDisplayName, privacy: .private(mask: .hash))] Library title ended")
        nextEpisodeTask = Task { [weak self] in await self?.playNextEpisode() }
        #if HYPNOS_YOUTUBE
        youTubeVideoEnded()
        #endif
    }

    /// Autoplays the next episode in this window, the way the tvOS player
    /// does (`LibraryPlayback.playNextEpisode`). A film, the last episode, or
    /// a next episode that needs the object-audio player stays on its last
    /// frame. The progress reporter tells Jellyfin it was watched when this
    /// episode's task is cancelled, from `playedToEndDuration(forVideoIdentity:)`.
    /// The next episode carries on as this one ended (`EpisodeCarryOver`).
    private func playNextEpisode() async {
        guard let itemId = libraryItemId, let library = LibraryService.current() else { return }
        var carry = episodeCarryOver
        do {
            let finished = try await library.item(id: itemId)
            guard finished.kind == .episode, let next = try await library.episode(after: finished) else { return }
            // No depth to show it with: 2D, and not at the 1080p only AI 3D asked for.
            if carry.ai3D, Self.depthMode(forVideoIdentity: LibraryPlaybackCoordinator.videoIdentity(jellyfinItemId: next.id)) == nil {
                carry.ai3D = false
                if carry.ai3DCappedLevel { carry.streamLevel = nil }
                carry.ai3DCappedLevel = false
            }
            guard case .genericPlayer(var plan) = try await library.playbackRoute(for: next) else {
                AppLogger.videoWindow.info("Next episode needs the object-audio player; not autoplaying it here")
                return
            }
            // A download plays its file whatever the level.
            if let level = carry.streamLevel, !plan.streamURL.isFileURL {
                plan = try await library.streamPlan(
                    itemId: next.id, quality: level, resumeSeconds: next.userData.resumeSeconds, forAI3D: carry.ai3D,
                    hasObjectAudio: JellyfinLibrary.objectFilmsInVideoWindow
                        && JellyfinLibrary.knownObjectAudio(itemID: next.id) == true)
            }
            // The user moved on, or back into this one, while it resolved.
            guard !Task.isCancelled, libraryItemId == itemId, endHandled else { return }
            let nextVideo = LibraryPlaybackCoordinator.makeGalleryVideo(item: next, plan: plan, library: library)
            galleryVideos = [nextVideo]
            currentIndex = 0
            hasMorePages = false
            switchToVideo(nextVideo)
            carryOn(carry)
        } catch {
            AppLogger.videoWindow.error("Next episode failed: \(error.localizedDescription) (\(error.logCode, privacy: .public))")
        }
    }

    /// What an episode hands the one that autoplays after it, so a series
    /// plays on as it was being watched: in AI 3D if it was, at the level
    /// Auto had settled on (the 1080p AI 3D starts at, or a step down for a
    /// stalling connection), and without telling the viewer again that 3D
    /// can't keep up. A video picked by hand starts afresh.
    struct EpisodeCarryOver {
        var ai3D = false
        /// Auto's level; nil plays what the preference asks for.
        var streamLevel: LibraryStreamQuality?
        var ai3DCappedLevel = false
        var advised = false
    }

    private var episodeCarryOver: EpisodeCarryOver {
        var carry = EpisodeCarryOver()
        carry.ai3D = shouldUsePseudo3D && !holdsBigScreen
        if offersQualityChoice, qualityPreference == .auto {
            carry.streamLevel = streamLevel
            carry.ai3DCappedLevel = ai3DAutoCappedLibrary
        }
        carry.advised = stereoLoadAdvisedIdentity == video.identity
        return carry
    }

    /// How AI 3D would play a video: its conversion when it has one, else
    /// real-time when a model is installed; nil when neither.
    private static func depthMode(forVideoIdentity identity: String) -> Pseudo3DDepthMode? {
        if DepthCacheStore.engageEntry(videoIdentity: identity) != nil { return .cached(videoIdentity: identity) }
        return CoreMLDepthProvider.hasAvailableModel(role: .realtime) ? .realtime : nil
    }

    private func carryOn(_ carry: EpisodeCarryOver) {
        if carry.advised { stereoLoadAdvisedIdentity = video.identity }
        // Leaving AI 3D goes back to the original, as it did for the first.
        if carry.ai3DCappedLevel, JellyfinLibrary.isScaledStream(video.streamURL) { ai3DAutoCappedLibrary = true }
        guard carry.ai3D, let mode = Self.depthMode(forVideoIdentity: video.identity) else { return }
        pseudo3DDepthMode = mode
        AppLogger.videoWindow.info("Next episode carries on in AI 3D at \(self.streamLevel?.rawValue ?? "original", privacy: .public)")
        // Engaged before the renderer resolves, as a restored window is;
        // `resolvePlaybackRenderer` finishes it (a transcode for WebM, the
        // 1080p tier when the level didn't carry).
        stereoscopicOverride = false
        pseudo3DEnabled = true
    }

    /// Browsing autoplay follows Settings (muted by default). A Library title
    /// is different: someone pressed Play on a film, and a muted start read
    /// as the stream having no audio at all.
    private static func startsMuted(_ video: GalleryVideo, appModel: AppModel) -> Bool {
        if HarnessSilence.active { return true }
        if LibraryPlaybackCoordinator.jellyfinItemId(fromVideoIdentity: video.identity) != nil {
            return false
        }
        return appModel.videoAutoplayMuted
    }

    // MARK: - Picture readout

    /// "1920×1080 · 23.976 fps", once a renderer has said; "960×540 →
    /// 1920×1080" while AI Upscaling shows it bigger, "24 → 48 fps" while
    /// Smooth Motion doubles it.
    var pictureDetails: String? {
        guard let size = pictureSize else { return nil }
        var rate = pictureFrameRate
        #if HYPNOS_YOUTUBE
        // A stream's rate is measured over a couple of seconds (and not at
        // all while the window is occluded); YouTube's master states it.
        if rate == nil { rate = youTubeRenditionFrameRate(forPicture: size) }
        #endif
        let format = VideoPictureFormat(width: Int(size.width.rounded()), height: Int(size.height.rounded()),
                                        framesPerSecond: rate)
        let upscaled = upscaledPictureSize.map { " → \(Int($0.width.rounded()))×\(Int($0.height.rounded()))" } ?? ""
        let sizeText = "\(format.width)×\(format.height)\(upscaled)"
        // Smooth Motion shows twice the frames: "24 → 48 fps".
        guard smoothMotionDoubling, let rate,
              let from = VideoPictureFormat.rateLabel(rate), let to = VideoPictureFormat.rateLabel(rate * 2)
        else {
            guard !upscaled.isEmpty else { return format.summary }
            return rate.flatMap(VideoPictureFormat.rateLabel).map { "\(sizeText) · \($0) fps" } ?? sizeText
        }
        return "\(sizeText) · \(from) → \(to) fps"
    }

    /// A renderer's Smooth Motion is doubling the picture (or stopped).
    func noteSmoothMotionDoubling(_ doubling: Bool) {
        guard smoothMotionDoubling != doubling else { return }
        smoothMotionDoubling = doubling
    }

    /// The flat player started or stopped showing the picture upscaled.
    func noteUpscaledPictureSize(_ size: CGSize?) {
        guard upscaledPictureSize != size else { return }
        upscaledPictureSize = size
    }

    func notePictureSize(_ size: CGSize) {
        if !pseudo3DEnabled, size.width > 0, size.height > 0 { flatPictureSize = size }
        guard size.width > 0, size.height > 0, size != pictureSize else { return }
        let wasNil = pictureSize == nil
        pictureSize = size
        latchSmartConditions()
        #if HYPNOS_YOUTUBE
        if wasNil, youTubeID != nil, youTubeMaster == nil, !isYouTubeLive,
           monoSharedFields == nil, sharedFields == nil {
            loadSharedFields()
        }
        #endif
    }

    /// A measured rate, kept as the standard rate it is; a measurement that
    /// reads the same is no change.
    func notePictureFrameRate(_ measured: Double) {
        guard measured.isFinite, measured >= 1 else { return }
        let rate = VideoPictureFormat.snapped(measured)
        guard VideoPictureFormat.rateLabel(rate) != pictureFrameRate.flatMap(VideoPictureFormat.rateLabel) else { return }
        pictureFrameRate = rate
        latchSmartConditions()
    }

    // MARK: - Load Status

    /// Called when the player reports the video's size (its first frame).
    func markVideoPresented() {
        guard !hasPresentedVideo else { return }
        hasPresentedVideo = true
        isLoadStalled = false
        loadStallTask?.cancel()
        // The auto-hide timer held off while the window was empty; start it now.
        if !isUIHidden { startAutoHideTimer() }
    }

    /// The last fallback failed; there is nothing further to try.
    func reportPlaybackFailure(_ message: String) {
        AppLogger.videoWindow.error("[\(self.videoDisplayName, privacy: .private(mask: .hash))] playback failed: \(message, privacy: .public)")
        playbackFailure = message
        isLoadStalled = false
        loadStallTask?.cancel()
        revealChrome()
    }

    /// Starts this video again from a fresh player.
    func retryPlayback() {
        playbackFailure = nil
        isLoadStalled = false
        hasPresentedVideo = false
        resetPlaybackInfo()
        carryPositionToNextRenderer(reason: "retry")
        playbackAttempt += 1
        usingTranscodedStream = false
        ai3DUsesStashTier = false
        ai3DAutoCappedLibrary = false
        pseudo3DEnabled = false
        remuxedStreamURL = nil
        remuxRefused = false
        reindexedStreamURL = nil
        reindexRefused = false
        preStableAudioTrackIndex = nil
        #if HYPNOS_YOUTUBE
        // YouTube's stream URLs die without warning (a sleep, a long pause):
        // retrying the same one fails the same way, so ask for a new one.
        if refreshYouTubeStream(reason: "retry") {
            armLoadStallWatch()
            return
        }
        #endif
        resolvePlaybackRenderer()
        armLoadStallWatch()
    }

    private func armLoadStallWatch() {
        loadStallTask?.cancel()
        loadStallTask = Task { [weak self] in
            try? await Task.sleep(for: Self.loadStallTimeout)
            guard !Task.isCancelled, let self,
                  (self.playbackRenderer == .nativeMetal || self.playbackRenderer == .webKit),
                  !self.hasPresentedVideo, self.playbackFailure == nil else { return }
            if self.playbackRenderer == .webKit, self.canUseTranscodedStream,
               self.switchToTranscodedStream(reason: "WebKit produced no frame before the startup timeout") {
                self.showQualityNotice(String(localized: "The original stream didn't start. The server is converting it.", comment: "Video window notice"))
                return
            }
            AppLogger.videoWindow.error("[\(self.videoDisplayName, privacy: .private(mask: .hash))] no picture after \(Self.loadStallTimeout, privacy: .public)")
            self.isLoadStalled = true
            self.revealChrome()
        }
    }

    private func revealChrome() {
        cancelAutoHideTimer()
        isUIHidden = false
    }

    /// From the stereo player, as its loading card comes and goes.
    func setStereoPicturePreparing(_ preparing: Bool) {
        guard preparing != isPreparingStereoPicture else { return }
        isPreparingStereoPicture = preparing
        if preparing {
            revealChrome()
        } else {
            startAutoHideTimer()
        }
    }

    /// Pause for the sleep timer: only a window that is playing, and only
    /// pausing (never a resume), whichever renderer draws it. Returns whether
    /// it paused one.
    func pauseForSleepTimer() -> Bool {
        guard !isPaused else { return false }
        pauseCommand?()
        isPaused = true
        return true
    }

    /// Call from onDisappear.
    func cleanup() {
        // The source scene disappears during a successful handoff. The new
        // scene continues with this model and its existing renderer.
        guard !windowHandoffPending else { return }
        SleepTimer.shared.unregister(self)
        #if os(iOS) || os(tvOS)
        IdleTimerHold.set(false, for: self)
        #endif
        stopObjectAudio()
        AI3DWarmup.shared.clearIntent(self)
        nextEpisodeTask?.cancel()
        audioTracksTask?.cancel()
        sharedFieldsTask?.cancel()
        depthTrackTask?.cancel()
        aiHDRTask?.cancel()
        sharedFields = nil
        monoSharedFields = nil
        depthTrack = nil
        aiHDR = nil
        serverTranscodeTask?.cancel()
        appModel.unregisterWindowModel(self)
        if popOutWindowValue != nil {
            appModel.unregisterVideoWindow(video: video, windowValueId: windowValueId)
        }
        cancelAutoHideTimer()
        dismissDepthReadyPrompt()
        progressiveEngageTask?.cancel()
        progressiveEngageTask = nil
        playbackRendererTask?.cancel()
        playbackRendererTask = nil
        loadStallTask?.cancel()
        loadStallTask = nil
        cancelStreamQualityTasks()
        photosResolveTask?.cancel()
        photosResolveTask = nil
        #if HYPNOS_YOUTUBE
        youTubeRefreshTask?.cancel()
        youTubeRenditionTask?.cancel()
        youTubeSwapTask?.cancel()
        youTubeSurroundTask?.cancel()
        youTubeNextTask?.cancel()
        youTubeAutoplayTask?.cancel()
        youTubePlayTask?.cancel()
        #endif
        loopController.reset()
        subtitles.reset()
        playCommand = nil
        pauseCommand = nil
        seekCommand = nil
        setMutedCommand = nil
        setVolumeCommand = nil
        setSpeedCommand = nil
        releaseRendererCommand = nil
        // Release the standalone Adjustments window's ref to us (also makes that
        // window dismiss itself), so this closed window's model isn't retained.
        if appModel.videoAdjustmentsTarget === self {
            appModel.videoAdjustmentsTarget = nil
        }
        if appModel.video3DPanelTarget === self {
            // The 3D panel moves to another open video window (a VR one
            // first), and closes only when none is left.
            let others = appModel.liveVideoWindowModels.filter { $0 !== self }
            let next = others.first(where: \.isVRVideo) ?? others.first
            appModel.video3DPanelTarget = next
            next?.refreshFormatPreview()
        }
    }

    // MARK: - Navigation

    var hasNextVideo: Bool { currentIndex + 1 < galleryVideos.count }
    var hasPreviousVideo: Bool { currentIndex > 0 }
    var currentVideoPosition: Int { galleryVideos.isEmpty ? 0 : currentIndex + 1 }
    var videoCount: Int { galleryVideos.count }

    func nextVideo() {
        guard hasNextVideo else { return }
        currentIndex += 1
        checkAndLoadMoreIfNeeded()
        switchToVideo(galleryVideos[currentIndex])
    }

    func previousVideo() {
        guard hasPreviousVideo else { return }
        currentIndex -= 1
        switchToVideo(galleryVideos[currentIndex])
    }

    /// Switch videos while carrying the window's AI 3D and Smooth Motion
    /// choices. The WebVideoPlayerView reloads because its `videoURL` changes.
    func switchToVideo(_ newVideo: GalleryVideo) {
        stableAudioWatchTask?.cancel()
        stableAudioSwitchMark = nil
        stableAudioPreparing = false
        let carriesAI3D = pseudo3DEnabled
        let carriesSmoothMotion = smoothMotionOverride
        let carriesUpscaling = aiUpscalingOverride
        let carriesAIHDR = aiHDROverride
        pictureNeedsSystemRenderer = false
        appModel.lastViewedVideoId = newVideo.id
        // Keep the open-window registry pointed at what this window actually
        // shows, so a window group saved after prev/next captures the right video.
        if popOutWindowValue != nil {
            appModel.updateVideoWindowVideo(
                windowValueId: windowValueId,
                oldVideo: video,
                newVideo: newVideo
            )
        }
        video = newVideo
        vrOverride = VRFormatOverrides.shared.format(for: newVideo.identity)
        formatAnalysisTask?.cancel()
        formatAnalysisTask = nil
        formatCheckDone = false
        formatAnalysis = VideoFormatAnalysisStore.shared.analysis(for: newVideo.identity)
        formatPreview = nil
        startedVRAutomatically = false
        formatCompare = nil
        refreshOnlineSubtitleQuery()
        subtitles.load(SubtitleSource.forVideo(newVideo))
        loadSharedFields()
        endHandled = false
        #if HYPNOS_YOUTUBE
        cancelYouTubeAutoplay()
        youTubeRefreshTask?.cancel()
        youTubeRenditionTask?.cancel()
        youTubeSwapTask?.cancel()
        youTubeNext = nil
        youTubeNextFor = nil
        #endif
        pictureSize = nil
        pictureFrameRate = nil
        smartConditions = nil
        smartFrameRate = nil
        smoothMotionDoubling = false
        upscaledPictureSize = nil
        resetPlaybackInfo()

        // Reset per-window viewing state (a stereo episode plays 3D on the
        // big screen too)
        stereoscopicOverride = nil
        video3DSettings = nil
        // Keep the viewing choices as the window moves through a gallery.
        // A cached depth source belongs to one video, so resolve a fresh mode
        // for this identity while retaining the enabled state.
        if carriesAI3D, let mode = Self.depthMode(forVideoIdentity: newVideo.identity) {
            pseudo3DDepthMode = mode
        } else {
            pseudo3DDepthMode = .realtime
        }
        pseudo3DEngageResumeTime = nil
        pseudo3DEngagePaused = false
        progressiveEngageTask?.cancel()
        progressiveEngageTask = nil
        dismissDepthReadyPrompt()
        pseudo3DSettings = .default
        smoothMotionOverride = carriesSmoothMotion
        aiUpscalingOverride = carriesUpscaling
        aiHDROverride = carriesAIHDR
        pendingPseudo3DEngage = nil
        // A different video starts from its own beginning.
        streamRenewalGeneration += 1
        streamRenewalPending = false
        streamSwitchStart = nil
        carriedPosition = nil
        // Every video starts on its own original file, whatever the previous
        // one ended up playing.
        usingTranscodedStream = false
        ai3DAutoCappedLibrary = false
        ai3DFullResolution = AI3DResolutionOverride.isOn(newVideo.identity)
        flatPictureSize = nil
        // Carried into AI 3D, a Stash video over the limit opens on its tier.
        ai3DUsesStashTier = false
        if pseudo3DEnabled { ai3DUsesStashTier = wantsAI3DStashTier }
        resolvedPhotosStreamURL = nil
        remuxedStreamURL = nil
        remuxRefused = false
        reindexedStreamURL = nil
        reindexRefused = false
        preStableAudioTrackIndex = nil
        isFlipped = false
        currentAdjustments = VisualAdjustments()
        loopController.reset()
        // Reset playback state (the player reloads as a fresh autoplay at the
        // default mute state)
        currentTime = 0
        duration = 0
        isPaused = true
        isMuted = Self.startsMuted(newVideo, appModel: appModel)
        bufferedEnd = 0
        isScrubbing = false
        hasPresentedVideo = false
        isLoadStalled = false
        playbackFailure = nil
        armLoadStallWatch()
        refreshObjectAudio()
        resetStreamQualityState()
        #if HYPNOS_YOUTUBE
        if prepareYouTubeStream() {
            playbackRendererTask?.cancel()
            playbackRenderer = .resolving
        } else {
            resolvePlaybackRenderer()
        }
        #else
        resolvePlaybackRenderer()
        #endif
        armStartupQualityWatch()
    }

    func loadMoreVideos() async {
        guard !isLoadingMoreVideos && hasMorePages else { return }
        isLoadingMoreVideos = true
        defer { isLoadingMoreVideos = false }
        do {
            let result = try await videoSource.fetchVideos(page: currentPage, pageSize: pageSize, filter: snapshotFilter)
            galleryVideos.append(contentsOf: result.videos)
            hasMorePages = result.hasMore
            currentPage += 1
        } catch {
            AppLogger.videoWindow.error("Failed to load more videos for window: \(error.localizedDescription) (\(error.logCode, privacy: .public))")
        }
    }

    func checkAndLoadMoreIfNeeded() {
        let remaining = galleryVideos.count - currentIndex - 1
        if remaining <= prefetchThreshold && hasMorePages && !isLoadingMoreVideos {
            Task { await loadMoreVideos() }
        }
    }

    // MARK: - 3D / Viewing Mode

    /// Whether this window should render with the stereoscopic player.
    var shouldUse3DMode: Bool {
        // The stereo pump needs a stereoscopic display; elsewhere a
        // stereoscopic file plays flat (one eye), whatever it is tagged as.
        guard PlatformCapabilities.supportsStereoVideo, !live3DUnavailable else { return false }
        // A VR video's 3D is the sphere around the viewer (`wantsVR`); its
        // window plays it flat, which is also the player the sphere borrows.
        if isVRVideo { return false }
        if stereoscopicOverride == false { return false }
        if stereoscopicOverride == true || video3DSettings != nil { return true }
        if let vrOverride { return vrOverride.layout != nil }
        // Found to be packed 3D (named, tagged or by its picture): in 3D.
        return video.isStereoscopic || detectedFormat.layout != nil
    }

    /// A stereo video playing live in the window: the stereo pump crops each
    /// eye out of the decoded frame, so it streams like any other video, with
    /// no download or conversion. Needs the AVFoundation renderer (the pump
    /// pulls decoded frames); a WebKit-only source swaps to the server's
    /// transcode, or plays flat when there is none (`live3DUnavailable`).
    var liveStereoLayout: PackedStereoLayout? {
        guard wantsLiveStereo, playbackRenderer == .nativeMetal else { return nil }
        // The 3D panel's choice, the sheet's older one, what was detected.
        if let vrOverride, !vrOverride.projection.isImmersive, let layout = vrOverride.layout { return layout }
        if let video3DSettings { return video3DSettings.packedLayout }
        if !detectedFormat.projection.isImmersive, let layout = detectedFormat.layout { return layout }
        return (Video3DSettings.from(video: video) ?? .defaults(for: .sideBySide)).packedLayout
    }

    /// Everything `liveStereoLayout` asks for but the renderer: a stereo
    /// video that would play live if AVFoundation could decode it.
    var wantsLiveStereo: Bool {
        PlatformCapabilities.supportsStereoVideo && shouldUse3DMode && !pictureNeedsSystemRenderer
    }

    /// The window's picture is a stereo plane (fake-3D or live 3D): SwiftUI
    /// can't draw over it, it mirrors in the shader, and the controls sit
    /// further below it.
    var showsStereoPicture: Bool {
        shouldUsePseudo3D || liveStereoLayout != nil
    }

    /// Whether this window should render with the real-time fake-3D player.
    /// Mutually exclusive with the genuine stereoscopic path, and limited to the
    /// AVFoundation (native Metal) renderer since it pulls decoded frames via
    /// AVPlayerItemVideoOutput.
    var shouldUsePseudo3D: Bool {
        pseudo3DEnabled && !shouldUse3DMode && playbackRenderer == .nativeMetal
    }

    /// Smooth Motion has a picture to act on: AI 3D, the flat native Metal
    /// player (visionOS only; see `NativeMetalVideoPlayerView`'s
    /// `rebuildFramePresenter`), or live 3D with an analysis track. Otherwise
    /// live 3D shows the source's own frames.
    /// AI Upscaling has a picture to act on: the flat native Metal player
    /// showing one VideoToolbox's upscaler takes (720p or less, 8-bit), on a
    /// platform whose video window draws through it (not tvOS).
    var upscalingApplies: Bool {
        #if os(tvOS)
        false
        #else
        guard playbackRenderer == .nativeMetal, !showsStereoPicture, let size = pictureSize,
              UpscalingFrameSource.upscaledSize(width: Int(size.width.rounded()),
                                                height: Int(size.height.rounded())) != nil else { return false }
        return pictureFrameRange.map { $0.transfer == .sdr } ?? true
        #endif
    }

    var smoothMotionApplies: Bool {
        #if os(visionOS)
        shouldUsePseudo3D || (playbackRenderer == .nativeMetal && !showsStereoPicture)
            || (liveStereoLayout != nil && sharedFields != nil)
        #elseif os(iOS)
        playbackRenderer == .nativeMetal && !showsStereoPicture
        #else
        false
        #endif
    }

    var aiHDRApplies: Bool {
        #if os(tvOS)
        false
        #else
        guard !video.isStereoscopic, !isRealHDRVideo, analysisSource != nil,
              AnalysisCoordinator.current() != nil else { return false }
        return shouldUsePseudo3D || (playbackRenderer == .nativeMetal && !showsStereoPicture)
        #endif
    }

    func set2DMode() {
        stereoscopicOverride = false
        pseudo3DEnabled = false
    }

    /// Set when the user requests fake-3D with no depth model installed — drives
    /// the first-run `DepthModelSetupSheet`. Fake-3D requires a real depth model
    /// (there is no heuristic fallback), so the sheet gates first use.
    var showDepthModelSetup = false

    /// Where fake-3D gets its depth: realtime inference (30fps, instant) or a
    /// pre-processed cache entry (60fps, exact-frame sync). Resolved when the
    /// user engages Convert to 3D.
    var pseudo3DDepthMode: Pseudo3DDepthMode = .realtime

    /// Drives the "Real-time or Pre-process?" alert when engaging Convert to 3D
    /// with no cache yet (same alert pattern as the window Summon/Copy prompts).
    var showPseudo3DModePrompt = false

    /// "3D ready" pill shown when this video's background conversion completes,
    /// or on open when a completed conversion already exists (restore).
    var showDepthReadyPrompt = false
    /// Pill label — "ready" (conversion just finished) vs "available" (restore).
    var depthReadyPromptMessage = String(localized: "3D version ready", comment: "Pill shown when a video's 3D conversion has finished")
    /// Non-nil while the conversion-failed alert is up.
    var depthConversionFailureMessage: String?
    /// Playhead captured when fake-3D is engaged so the stereo player resumes
    /// where the 2D player was instead of restarting.
    var pseudo3DEngageResumeTime: Double?
    /// Engage fake-3D paused rather than playing. Set for a progressive engage
    /// mid-conversion: the stereo player decodes a single frame (so it's
    /// visibly playable in 3D) but doesn't start sustained playback — a second
    /// decode session concurrent with the converter's reader can trip a
    /// transient VideoToolbox decode failure. The user's manual Play then
    /// opts into that second session deliberately.
    var pseudo3DEngagePaused = false
    /// Polls for the safe point to auto-engage 3D playback mid-conversion.
    @ObservationIgnored private var progressiveEngageTask: Task<Void, Never>?
    /// The frontier must lead the playhead by at least this much before
    /// engaging — covers fragment/meta write latency (~4s) plus rebuild gaps.
    private static let progressiveMinLeadSeconds: Double = 10
    /// Fraction of the measured conversion rate we rely on — headroom for
    /// thermal throttling. Underruns degrade to flat depth, not stutter.
    private static let progressiveSafetyFactor: Double = 0.8
    @ObservationIgnored private var depthReadyPromptDismissTask: Task<Void, Never>?
    private static let depthReadyPromptTimeout: TimeInterval = 10

    /// ViewMode "Convert to 3D" entry point.
    /// - A completed cache from the selected pre-process model → engage
    ///   pre-processed playback directly, no prompt.
    /// - No model installed (and no cache) → first-run model setup sheet.
    /// - Otherwise → ask Real-time vs Pre-process (unless a conversion for this
    ///   video is already running).
    func requestPseudo3D() {
        // Engage requires the *selected* pre-process model's cache (a different
        // model's cache would silently override a deliberate model switch);
        // engageEntry falls back to any cache only when no model is installed.
        if DepthCacheStore.engageEntry(videoIdentity: video.identity) != nil {
            engageCachedPseudo3D()
            return
        }
        if DepthModelStore.installedModelNames().isEmpty {
            showDepthModelSetup = true
            return
        }
        guard !DepthConversionManager.shared.isProcessing(videoIdentity: video.identity) else {
            // Already converting (e.g. started from a previous window of this
            // video): monitor it so this window auto-engages at the safe point
            // — immediately, once a two-pass conversion's first sweep has made
            // the entry playable end to end.
            startProgressiveEngageMonitor()
            return
        }
        showPseudo3DModePrompt = true
    }

    /// ViewMode "AI 3D (Real-Time)": live inference, from 2D or from
    /// pre-processed AI 3D.
    func requestRealtimePseudo3D() {
        guard !DepthModelStore.installedModelNames().isEmpty else {
            showDepthModelSetup = true
            return
        }
        engageRealtimePseudo3D()
    }

    /// ViewMode "AI 3D (Pre-Processed)". Offered from 2D and from real-time
    /// AI 3D alike: a finished conversion engages at once; otherwise the
    /// conversion starts while the window keeps playing as it was, and the
    /// progressive monitor switches it to the converted depth at the safe
    /// point. From real-time AI 3D that is an in-place swap of the depth
    /// source, position and pause state kept.
    func requestPreprocessedPseudo3D() {
        if DepthCacheStore.engageEntry(videoIdentity: video.identity) != nil {
            engageCachedPseudo3D()
            return
        }
        if DepthModelStore.installedModelNames().isEmpty {
            showDepthModelSetup = true
            return
        }
        if DepthConversionManager.shared.isProcessing(videoIdentity: video.identity) {
            startProgressiveEngageMonitor()
            return
        }
        startDepthPreprocessing()
    }

    /// Engage the realtime (synchronous inference) fake-3D path. Never starts a
    /// background conversion on its own; the user can start one from the menu
    /// while this plays (`requestPreprocessedPseudo3D`), and the two then share
    /// the Neural Engine until the converted depth takes over.
    func engageRealtimePseudo3D() {
        // Already in AI 3D (pre-processed): swap the depth source in place.
        // The player reloads its pipeline keeping position and pause state.
        if pseudo3DEnabled {
            pseudo3DDepthMode = .realtime
            return
        }
        pseudo3DEngageResumeTime = currentTime
        #if HYPNOS_YOUTUBE
        pseudo3DEngagePaused = youTubeID != nil && isPaused
        #else
        pseudo3DEngagePaused = false
        #endif
        pseudo3DDepthMode = .realtime
        enablePseudo3D()
    }

    /// Engage fake-3D from this video's depth cache (complete, or still growing
    /// when the conversion is running — progressive playback). `startPaused`
    /// engages showing a single 3D frame without starting playback (used for a
    /// progressive engage mid-conversion — see `pseudo3DEngagePaused`).
    func engageCachedPseudo3D(startPaused: Bool = false) {
        dismissDepthReadyPrompt()
        // Already in AI 3D (real-time): swap the depth source in place, as
        // above. `startPaused` exists for a fresh engage from 2D, where it
        // keeps a second decode session from starting under the converter;
        // real-time AI 3D already runs one, so its playback just continues.
        if pseudo3DEnabled {
            pseudo3DDepthMode = .cached(videoIdentity: video.identity)
            return
        }
        pseudo3DEngageResumeTime = currentTime
        pseudo3DEngagePaused = startPaused
        if startPaused { isPaused = true }
        pseudo3DDepthMode = .cached(videoIdentity: video.identity)
        enablePseudo3D()
    }

    /// Kick off the background depth conversion. The window keeps playing 2D,
    /// then auto-engages 3D at the safe point mid-conversion (see
    /// startProgressiveEngageMonitor) or on completion.
    func startDepthPreprocessing() {
        DepthConversionManager.shared.enqueue(DepthConversionManager.Request(
            videoIdentity: video.identity,
            title: video.title ?? video.fileName,
            sourceURL: depthConversionSourceURL,
            httpHeaderFields: MediaAuthorization.shared.headerFields(for: depthConversionSourceURL),
            maximumFrameRate: ai3DLimited ? AI3DLimits.maximumFrameRate : nil
        ))
        startProgressiveEngageMonitor()
    }

    /// Whether this window may be auto-switched into cached fake-3D: plain 2D,
    /// or real-time AI 3D, which the converted depth upgrades. Never overrides
    /// genuine stereo.
    private var canAutoEngageProgressive3D: Bool {
        guard !shouldUse3DMode, playbackRenderer == .nativeMetal else { return false }
        guard pseudo3DEnabled else { return true }
        if case .realtime = pseudo3DDepthMode { return true }
        return false
    }

    /// While this video converts, poll for the point where 3D playback can
    /// start without ever catching the conversion frontier: the remaining
    /// conversion must finish within the remaining playback at the measured
    /// rate (with headroom for throttling), and the frontier must lead the
    /// playhead by a buffer. Auto-engages cached fake-3D there (or on
    /// completion if the safe point never arrives). Stops when the user picks
    /// another viewing mode or navigates away; drops back to 2D if the
    /// conversion is cancelled or fails mid-progressive-playback.
    private func startProgressiveEngageMonitor() {
        progressiveEngageTask?.cancel()
        let identity = video.identity
        progressiveEngageTask = Task { [weak self] in
            var engagedProgressively = false
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled, self.video.identity == identity else { return }
                let manager = DepthConversionManager.shared

                // willRestart covers the gap while a conversion interrupted by
                // app backgrounding waits to restart on foreground.
                guard manager.isProcessing(videoIdentity: identity) || manager.willRestart(videoIdentity: identity) else {
                    // Strict lookup: only the entry THIS conversion produced
                    // counts. The lenient entry() would find an older model's
                    // cache after a failed conversion and auto-engage it over
                    // the failure alert.
                    if DepthCacheStore.engageEntry(videoIdentity: identity) != nil {
                        // Completed. Engage if still watching plain 2D (the
                        // ready pill covers windows that moved on).
                        if !engagedProgressively, self.canAutoEngageProgressive3D {
                            self.engageCachedPseudo3D()
                        }
                    } else if engagedProgressively, self.pseudo3DEnabled,
                              case .cached = self.pseudo3DDepthMode {
                        // Cancelled/failed mid-progressive-playback: the depth
                        // file stops growing (or vanishes) — back to 2D.
                        self.disablePseudo3D()
                    }
                    self.progressiveEngageTask = nil
                    return
                }

                guard !engagedProgressively else { continue }
                guard self.canAutoEngageProgressive3D,
                      let status = manager.progressiveStatus(videoIdentity: identity),
                      self.duration > 0 else { continue }

                let playhead = self.currentTime
                let lead = status.frontier - playhead
                let remainingPlayback = max(self.duration - playhead, 0)
                let remainingConversion = max(self.duration - status.frontier, 0)
                if lead >= Self.progressiveMinLeadSeconds,
                   remainingConversion <= status.rate * remainingPlayback * Self.progressiveSafetyFactor {
                    let fromRealtime = self.pseudo3DEnabled
                    AppLogger.videoWindow.info("Progressive 3D engage (\(fromRealtime ? "from real-time" : "paused", privacy: .public)): frontier \(status.frontier, privacy: .public)s, rate \(status.rate, privacy: .public)x, playhead \(playhead, privacy: .public)s")
                    // From 2D, engage paused: show one 3D frame without a
                    // second decode session fighting the converter. Manual
                    // Play starts it. From real-time, swap depth in place.
                    self.engageCachedPseudo3D(startPaused: true)
                    engagedProgressively = true
                }
            }
        }
    }

    /// A downloadable, AVAssetReader-readable source for depth conversion. See
    /// `GalleryVideo.transcodedDownloadURL` for the HLS→MP4 rewrite rationale;
    /// here we just layer on whatever query-param credential the host has.
    /// A header credential can't ride a URL, so the conversion request carries
    /// it separately — see `startDepthPreprocessing`.
    private var depthConversionSourceURL: URL {
        authenticatedURL(depthConversionDownloadURL)
    }

    /// The file the conversion reads: the original, or over AI 3D's limit the
    /// server's 1080p download.
    private var depthConversionDownloadURL: URL {
        let original = video.transcodedDownloadURL
        guard ai3DLimited, ai3DPictureExceedsLimit, !original.isFileURL else { return original }
        if let tier = video.ai3DStreamURL { return GalleryVideo.downloadURL(forStream: tier) }
        return JellyfinLibrary.scaledDownloadURL(video.transcodeStreamURL ?? video.streamURL,
                                                 height: AI3DLimits.maximumHeight) ?? original
    }

    /// Called when the conversion manager reports a completion for this video,
    /// or with the "available" message when opening an already-converted video.
    func presentDepthReadyPrompt(message: String = String(localized: "3D version ready", comment: "Pill shown when a video's 3D conversion has finished")) {
        // Already watching from the cache — nothing to offer.
        if shouldUsePseudo3D, case .cached = pseudo3DDepthMode { return }
        // The progressive monitor engages it on its next poll (from 2D or
        // from real-time AI 3D), which would dismiss the pill straight away.
        if progressiveEngageTask != nil, canAutoEngageProgressive3D { return }
        depthReadyPromptMessage = message
        showDepthReadyPrompt = true
        depthReadyPromptDismissTask?.cancel()
        depthReadyPromptDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.depthReadyPromptTimeout))
            guard !Task.isCancelled else { return }
            self?.showDepthReadyPrompt = false
            self?.depthReadyPromptDismissTask = nil
        }
    }

    func dismissDepthReadyPrompt() {
        depthReadyPromptDismissTask?.cancel()
        depthReadyPromptDismissTask = nil
        showDepthReadyPrompt = false
    }

    /// Engage fake-3D, ensuring the genuine-stereoscopic path is off.
    /// Single choke point for engaging fake-3D, so every entry path (the
    /// ViewMode menu, the realtime/pre-process prompt, the "3D ready" pill, the
    /// progressive monitor, the auto-engage setting) picks up the transcode swap.
    ///
    /// Fake-3D pulls frames through `AVPlayerItemVideoOutput`, so a source
    /// WebKit is decoding (WebM) has to move to the server's HLS transcode
    /// first. The intent is parked in `pendingPseudo3DEngage` and replayed by
    /// `resolvePlaybackRenderer` once the new renderer is known.
    func enablePseudo3D() {
        // Try the current picture with the bounded depth reserve first.
        // Sustained overload lowers quality after a refill attempt fails.
        // Only swap once the renderer is actually known to be WebKit — swapping
        // while still `.resolving` could abandon an original that AVFoundation
        // was about to accept.
        if playbackRenderer == .webKit, canUseTranscodedStream {
            pendingPseudo3DEngage = PendingPseudo3DEngage(
                depthMode: pseudo3DDepthMode,
                startPaused: pseudo3DEngagePaused,
                resumeAt: pseudo3DEngageResumeTime ?? (currentTime > 0 ? currentTime : nil)
            )
            switchToTranscodedStream(reason: "fake-3D requires the AVFoundation renderer")
            return
        }
        // AI 3D works at 1080p at most: a bigger Stash video plays its 1080p
        // tier, engaged once that renderer is known (as for WebM above).
        if wantsAI3DStashTier, !ai3DUsesStashTier {
            pendingPseudo3DEngage = PendingPseudo3DEngage(
                depthMode: pseudo3DDepthMode,
                startPaused: pseudo3DEngagePaused,
                resumeAt: pseudo3DEngageResumeTime ?? (currentTime > 0 ? currentTime : nil)
            )
            carryPositionToNextRenderer(reason: "AI 3D resolution")
            streamSwitchStart = currentTime
            ai3DUsesStashTier = true
            resolvePlaybackRenderer()
            return
        }
        // The stereo player opens the stream at the playhead; on a session
        // whose job began elsewhere that restarts Jellyfin's remux mid-file
        // and the player's clock, and the subtitles with it, runs seconds off
        // the sound (device, 2026-10-27). A new session starts the job there.
        renewJellyfinStream(reason: "before AI 3D") { [weak self] in
            self?.stereoscopicOverride = false
            self?.pseudo3DEnabled = true
            // A Library title over the limit swaps to the server's 1080p stream.
            self?.applyAI3DLibraryPicture()
        }
    }

    /// A fake-3D engage deferred until the transcode's renderer resolves.
    private struct PendingPseudo3DEngage {
        let depthMode: Pseudo3DDepthMode
        let startPaused: Bool
        let resumeAt: Double?
    }

    @ObservationIgnored private var pendingPseudo3DEngage: PendingPseudo3DEngage?

    /// Replay (or abandon) a fake-3D engage that was waiting on the transcode.
    func resumePendingPseudo3DEngage() {
        guard let pending = pendingPseudo3DEngage else { return }
        if playbackRenderer == .resolving { return }
        if playbackRenderer == .webKit, canUseTranscodedStream {
            switchToTranscodedStream(reason: "AI 3D requires the AVFoundation renderer")
            return
        }
        pendingPseudo3DEngage = nil
        guard playbackRenderer == .nativeMetal else {
            // The transcode isn't AVFoundation-playable either (a server that
            // only offers the non-seekable /stream.mp4 lands here). Say so
            // rather than leaving a menu item that silently does nothing.
            depthConversionFailureMessage = String(localized: "AI 3D isn't available for this video: the server's transcode of it can't be decoded here. HLS transcoding must be available on the server.", comment: "Alert message")
            return
        }
        pseudo3DDepthMode = pending.depthMode
        pseudo3DEngagePaused = pending.startPaused
        pseudo3DEngageResumeTime = pending.resumeAt
        if pending.startPaused { isPaused = true }
        stereoscopicOverride = false
        pseudo3DEnabled = true
        applyAI3DLibraryPicture()
    }

    func disablePseudo3D() {
        pendingPseudo3DEngage = nil
        pseudo3DEnabled = false
        if ai3DUsesStashTier {
            ai3DUsesStashTier = false
            resolvePlaybackRenderer()
        }
        if ai3DAutoCappedLibrary, offersQualityChoice {
            ai3DAutoCappedLibrary = false
            // Back to the picture the viewer's own Quality choice asks for.
            switchStream(to: qualityPreference.videoBitrate == nil ? nil : qualityPreference, reason: "leaving AI 3D")
        }
    }

    /// Engage 3D with the best settings known: a choice saved by the old 3D
    /// sheet, else the tags, else what was detected (`liveStereoLayout`),
    /// side by side when nothing says. The 3D panel corrects it live.
    func enable3DMode() async {
        // Live 3D needs AVFoundation; a WebKit-only source (WebM) gets there
        // through the server transcode, as fake-3D does. With no transcode
        // there is nothing to show it on: say so and leave the mode as it is.
        if playbackRenderer == .webKit, !switchToTranscodedStream(reason: "live 3D requires the AVFoundation renderer") {
            showQualityNotice(Self.live3DUnavailableNotice)
            return
        }
        pseudo3DEnabled = false
        if let saved = await Video3DSettingsTracker.shared.loadSettings(videoId: video.identity) {
            video3DSettings = saved
            stereoscopicOverride = true
            return
        }
        if let tagSettings = Video3DSettings.from(video: video) {
            video3DSettings = tagSettings
            stereoscopicOverride = true
            return
        }
        stereoscopicOverride = true
    }

    // MARK: - Visual Adjustments

    /// Per-window adjustments if modified, otherwise the global tier.
    var effectiveVideoAdjustments: VisualAdjustments {
        currentAdjustments.isModified ? currentAdjustments : appModel.globalVisualAdjustments
    }

    /// Per-window fake-3D tuning if modified, otherwise the global default.
    var effectivePseudo3DSettings: Pseudo3DSettings {
        pseudo3DSettings.isModified ? pseudo3DSettings : appModel.globalPseudo3DSettings
    }

    /// The URL this window is currently playing: the original file (or its
    /// on-device remux, for an MKV/WebM the player can't open), or the
    /// server transcode once `usingTranscodedStream` is set.
    var activeStreamURL: URL {
        // A photos-asset URL is an identity, not something AVPlayer can open;
        // until it resolves this returns it unchanged so callers stay honest
        // about not being ready. `resolvePlaybackRenderer` waits for the
        // resolution rather than probing the unopenable form.
        if PhotosAssetURL.isPhotosAsset(video.streamURL) {
            return resolvedPhotosStreamURL ?? video.streamURL
        }
        if ai3DUsesStashTier, let tier = video.ai3DStreamURL { return tier }
        guard usingTranscodedStream, let transcode = video.transcodeStreamURL else {
            return remuxedStreamURL ?? reindexedStreamURL ?? video.streamURL
        }
        return transcode
    }

    /// Whether this video's original may be played re-indexed when its MP4
    /// chunks are too big to stream: a server's file played as it is (not a
    /// Photos asset, a YouTube or Library stream, a transcode or AI 3D tier).
    private var canTryReindex: Bool {
        guard !reindexRefused, reindexedStreamURL == nil, remuxedStreamURL == nil,
              !usingTranscodedStream, !ai3DUsesStashTier,
              !PhotosAssetURL.isPhotosAsset(video.streamURL),
              libraryItemId == nil || JellyfinLibrary.isFileStream(video.streamURL) else { return false }
        #if HYPNOS_YOUTUBE
        if youTubeID != nil { return false }
        #endif
        return MP4ReindexService.isCandidate(video.streamURL, fileName: video.fileName)
    }

    /// Whether this video's original may be remuxed when the native player
    /// refuses it: not a Photos asset, a YouTube video or a Library title
    /// (Jellyfin serves its own HLS), and only while the original itself is
    /// what plays (no transcode or AI 3D tier in its place).
    private var canTryRemux: Bool {
        // A Library title only when it plays the file itself (a WebM, or an
        // MKV with Play MKV Files on This Device), not a stream Jellyfin
        // made for it.
        guard !remuxRefused, remuxedStreamURL == nil, !usingTranscodedStream, !ai3DUsesStashTier,
              !PhotosAssetURL.isPhotosAsset(video.streamURL),
              libraryItemId == nil || JellyfinLibrary.isFileStream(video.streamURL) else { return false }
        #if HYPNOS_YOUTUBE
        if youTubeID != nil { return false }
        #endif
        return true
    }

    var authenticatedStreamURL: URL {
        authenticatedURL(activeStreamURL)
    }

    /// Whether swapping to the server transcode is still an available move.
    var canUseTranscodedStream: Bool {
        !usingTranscodedStream && video.hasNativePlayableTranscode
    }

    /// Whether the fake-3D ("Convert to 3D") path is reachable for this video —
    /// either it already decodes through AVFoundation, or a server transcode can
    /// get it there. WebM lands in the second case: WebKit plays the original,
    /// and picking 3D re-routes playback through the HLS transcode.
    var pseudo3DAvailable: Bool {
        // The stereo pump renders a per-eye pair; there is nothing to show it
        // on without a stereoscopic display.
        guard PlatformCapabilities.supportsStereoVideo, !pictureNeedsSystemRenderer else { return false }
        return playbackRenderer == .nativeMetal || canUseTranscodedStream
    }

    /// The stereo pump found a Dolby Vision profile 5 picture, which only
    /// the system's renderer shows right (it applies the RPU; the app does no
    /// Dolby processing of its own). 3D stays off for this video; a film with
    /// the server's object audio plays 3D from the plugin's converted tier.
    func notePictureNeedsSystemRenderer() {
        guard !pictureNeedsSystemRenderer else { return }
        pictureNeedsSystemRenderer = true
        AppLogger.videoWindow.info("Dolby Vision profile 5 picture: 3D is unavailable, playing in 2D")
        showQualityNotice(String(localized: "This video's HDR format plays in 2D only. 3D needs a converted copy from the server.", comment: "Notice when a video's HDR picture can only be shown by the system player."))
    }

    func forceWebKitPlayback() {
        playbackRendererTask?.cancel()
        if reindexedStreamURL != nil {
            // The re-indexed file opened but didn't play: try the original as
            // it is, natively, before anything else.
            AppLogger.remux.error("[\(self.videoDisplayName, privacy: .private(mask: .hash))] the native player failed on the re-indexed MP4; playing the original")
            reindexedStreamURL = nil
            reindexRefused = true
            carryPositionToNextRenderer(reason: "re-indexed MP4 refused")
            resolvePlaybackRenderer()
            return
        }
        if remuxedStreamURL != nil,
           MatroskaRemuxService.shared.hasRecentNetworkFailure(for: authenticatedURL(video.streamURL)) {
            // AVPlayer eventually exhausts its HLS retries. A failed network
            // read does not make a previously playing MKV unsupported: keep
            // its renderer/session and offer Retry at the current position.
            pauseCommand?()
            reportPlaybackFailure(String(localized: "The connection was interrupted. Check your network, then retry to continue from this position.", comment: "Playback error"))
            return
        }
        #if HYPNOS_YOUTUBE
        if recoverYouTubeStream(reason: "the native player failed on it") { return }
        if dropYouTubeHDR(reason: "the native player couldn't play the HDR variants") { return }
        if dropYouTubeSurround(reason: "the native player couldn't play the surround stream") { return }
        if dropYouTubeDirectFormats(reason: "the native player couldn't play the composed formats") { return }
        #endif
        notePlaybackRefusal(remuxedStreamURL != nil
            ? String(localized: "the native player failed on the remux made on this device", comment: "Playback info: a reason, listed under Why (its first letter is capitalized)")
            : String(localized: "the native player couldn't play the file", comment: "Playback info: a reason, listed under Why (its first letter is capitalized)"))
        if remuxedStreamURL != nil {
            // The remux opened but didn't play: the original goes to WebKit.
            AppLogger.remux.error("[\(self.videoDisplayName, privacy: .private(mask: .hash))] the native player failed on the remux; falling back")
            remuxedStreamURL = nil
            remuxRefused = true
            subtitles.load(SubtitleSource.forVideo(video), keepingPickedFile: true)
        }
        carryPositionToNextRenderer(reason: "native renderer fallback")
        playbackRenderer = .webKit
    }

    /// Swap the original file for the server's live transcode and re-resolve the
    /// renderer. Returns false when there's nothing to swap to.
    ///
    /// Called from two places: the WebKit player reporting the original as
    /// undecodable, and any fake-3D engage on a WebKit-rendered source (fake-3D
    /// needs AVPlayerItemVideoOutput). The playhead is carried over so the swap
    /// resumes rather than restarts.
    @discardableResult
    func switchToTranscodedStream(reason: String) -> Bool {
        guard canUseTranscodedStream else { return false }
        AppLogger.videoWindow.info(
            "[\(self.videoDisplayName, privacy: .private(mask: .hash))] switching to server transcode: \(reason, privacy: .public)"
        )
        carryPositionToNextRenderer(reason: "server transcode fallback")
        usingTranscodedStream = true
        resolvePlaybackRenderer()
        return true
    }

    /// Called by the WebKit player when the original file can't be decoded (or
    /// its network retries are exhausted). Falls forward to the transcode; with
    /// no transcode available the player keeps its own retry behaviour.
    func handleSourceUnplayable() {
        notePlaybackRefusal(String(localized: "the web player couldn't decode it either", comment: "Playback info: a reason, listed under Why (its first letter is capitalized)"))
        guard !switchToTranscodedStream(reason: "original file is not decodable by WebKit") else {
            // The silent fallback: say so, under the window.
            showQualityNotice(String(localized: "This video can't play here as it is. The server is converting it.", comment: "Video window notice"))
            return
        }
        reportPlaybackFailure(String(localized: "The server didn't send a video this device can play. Check that the server is reachable and that you're still signed in.", comment: "Playback error"))
    }

    /// Why a 3D video plays flat (`live3DUnavailable`).
    private static var live3DUnavailableNotice: String { String(localized: "This video can't play in 3D here: its format needs a transcode from the server, and none is available. Playing in 2D.", comment: "Video window notice") }

    func resolvePlaybackRenderer() {
        playbackRendererTask?.cancel()
        photosResolveTask?.cancel()
        playbackRenderer = .resolving
        live3DUnavailable = false

        // Photos assets must become a real file URL first — probing the
        // synthetic one would find it unplayable and fall through to WebKit,
        // which cannot open it either.
        if PhotosAssetURL.isPhotosAsset(video.streamURL), resolvedPhotosStreamURL == nil {
            let assetURL = video.streamURL
            photosResolveTask = Task { [weak self] in
                let playable = await PhotosAssetStore.shared.playableURL(for: assetURL)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.video.streamURL == assetURL else { return }
                    guard let playable else {
                        // The asset is gone, or access to it was revoked.
                        AppLogger.videoWindow.error(
                            "[\(self.videoDisplayName, privacy: .private(mask: .hash))] Photos video could not be resolved"
                        )
                        self.playbackRenderer = .nativeMetal
                        return
                    }
                    self.resolvedPhotosStreamURL = playable
                    self.resolvePlaybackRenderer()
                }
            }
            return
        }

        let url = authenticatedStreamURL
        // An original the native player refuses may still play natively once
        // remuxed (MKV/WebM): tried before WebKit and the server transcode,
        // being lossless and on the device.
        let remuxSource = canTryRemux ? url : nil
        let remuxFileName = video.fileName
        let reindexSource = canTryReindex ? url : nil
        pictureFrameRange = nil
        let onTranscode = usingTranscodedStream || ai3DUsesStashTier
        playbackRendererTask = Task { [weak self] in
            // Checked beside the probe: it reads the file's index too.
            async let reindexing: URL? = {
                guard let reindexSource else { return nil }
                return await MP4ReindexService.shared.playURL(for: reindexSource, fileName: remuxFileName)
            }()
            var isPlayable = await Self.canPlayNatively(url: url)
            var reindexed = await reindexing
            if let candidate = reindexed {
                // The re-indexed file must open too; else the original plays.
                if await Self.canPlayNatively(url: candidate) { isPlayable = true } else { reindexed = nil }
            }
            let opensNatively = isPlayable
            var remuxed: URL?
            if !isPlayable, let remuxSource {
                remuxed = await MatroskaRemuxService.shared.playlistURL(for: remuxSource, fileName: remuxFileName)
                isPlayable = remuxed != nil
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.authenticatedStreamURL == url else { return }
                if !opensNatively {
                    if let remuxSource, remuxed == nil {
                        self.notePlaybackRefusal(MatroskaRemuxService.shared.declineReason(for: remuxSource)
                            ?? String(localized: "The file couldn't be read, so it can't be remuxed on this device.", comment: "Playback info: a reason the on-device remux was not used, listed under Why"))
                    } else if remuxSource == nil {
                        self.notePlaybackRefusal(onTranscode
                            ? String(localized: "the native player can't open the server's stream", comment: "Playback info: a reason, listed under Why (its first letter is capitalized)")
                            : String(localized: "the native player can't open this file", comment: "Playback info: a reason, listed under Why (its first letter is capitalized)"))
                    }
                }
                if let reindexed, remuxed == nil {
                    AppLogger.videoWindow.info("[\(self.videoDisplayName, privacy: .private(mask: .hash))] playing the original re-indexed (its chunks are too big to stream)")
                    self.reindexedStreamURL = reindexed
                }
                if let remuxed {
                    AppLogger.videoWindow.info("[\(self.videoDisplayName, privacy: .private(mask: .hash))] playing the original remuxed to HLS")
                    self.remuxedStreamURL = remuxed
                    // The file's own subtitle tracks, read from the remux.
                    self.subtitles.load(SubtitleSource.forVideo(self.video, remuxing: url), keepingPickedFile: true)
                }
                #if HYPNOS_YOUTUBE
                if !isPlayable, self.dropYouTubeHDR(reason: "the HDR variants aren't decodable") { return }
                if !isPlayable, self.dropYouTubeSurround(reason: "the surround stream isn't decodable") { return }
                if !isPlayable, self.dropYouTubeDirectFormats(reason: "the composed formats aren't decodable") { return }
                #endif
                // The big screen needs AVFoundation; don't mount WebKit (and
                // play its sound) on the way to the transcode.
                if !isPlayable, self.holdsBigScreen,
                   self.switchToTranscodedStream(reason: "the Big Screen needs the AVFoundation renderer") { return }
                // A stereo file plays live in the window from the transcode
                // (a 3D MKV with DTS only, which the remux declines). With no
                // transcode it plays flat in WebKit.
                if !isPlayable, self.wantsLiveStereo {
                    if self.switchToTranscodedStream(reason: "live 3D needs the AVFoundation renderer") { return }
                    self.live3DUnavailable = true
                    self.showQualityNotice(Self.live3DUnavailableNotice)
                }
                self.playbackRenderer = isPlayable ? .nativeMetal : .webKit
                // Stream resolution can exceed the startup timeout. Start a
                // fresh watchdog once a renderer has a stream to play.
                self.armLoadStallWatch()
                self.watchServerTranscode()
                // A fake-3D engage waiting on the transcode swap resolves here.
                if self.pendingPseudo3DEngage != nil {
                    self.resumePendingPseudo3DEngage()
                    return
                }
                // A restored window that was in fake-3D over a WebKit-decoded
                // source needs the same transcode swap to get back there.
                if self.pseudo3DEnabled, !self.shouldUse3DMode, !isPlayable, self.canUseTranscodedStream {
                    self.enablePseudo3D()
                    return
                }
                self.autoEngagePseudo3DIfPreferred()
                self.offerCached3DIfAvailable()
            }
        }
    }

    /// Settings → "AI 3D for All Videos": engage fake-3D as soon as
    /// the native renderer is confirmed (runs on open and on every video
    /// switch), unless this window already has a mode — restored fake-3D or
    /// genuine stereoscopic. Prefers this video's pre-processed cache (strict
    /// engageEntry, so a deliberate pre-process model switch isn't silently
    /// overridden by an old cache), else real-time inference; with no depth
    /// model installed it stays 2D silently — never forces the setup sheet.
    private func autoEngagePseudo3DIfPreferred() {
        // Between videos (next episode, gallery switch) the player drops its
        // model; this window keeps the next one warm while AI 3D is the default.
        AI3DWarmup.shared.setIntent(self, roles: appModel.defaultRealtimePseudo3D && pseudo3DAvailable ? [AI3DWarmup.videoRole] : [])
        guard appModel.defaultRealtimePseudo3D, !holdsBigScreen,
              !pseudo3DEnabled, !shouldUse3DMode,
              // WebKit-decoded sources qualify too — enablePseudo3D swaps them
              // onto the server transcode first (WebM with transcoding on).
              pseudo3DAvailable else { return }
        if DepthCacheStore.engageEntry(videoIdentity: video.identity) != nil {
            pseudo3DDepthMode = .cached(videoIdentity: video.identity)
        } else if CoreMLDepthProvider.hasAvailableModel(role: .realtime) {
            pseudo3DDepthMode = .realtime
        } else {
            return
        }
        enablePseudo3D()
    }

    /// Mirror of the photo viewer's auto-3D restore pill: a video that already
    /// has a completed pre-processed conversion offers "Watch in 3D" on open /
    /// gallery switch instead of hiding it behind the ViewMode menu. Runs after
    /// autoEngagePseudo3DIfPreferred, whose engagement (or a restored fake-3D
    /// window, or genuine stereoscopic) suppresses it. An in-progress
    /// conversion can't trigger it — engageEntry only returns completed
    /// entries, and completion has its own prompt.
    private func offerCached3DIfAvailable() {
        guard !pseudo3DEnabled, !shouldUse3DMode, pseudo3DAvailable,
              DepthCacheStore.engageEntry(videoIdentity: video.identity) != nil else { return }
        presentDepthReadyPrompt(message: String(localized: "3D version available", comment: "Pill shown on opening a video whose 3D conversion already exists"))
    }

    private func authenticatedURL(_ url: URL) -> URL {
        MediaAuthorization.shared.authorizedURL(url)
    }

    private nonisolated static func canPlayNatively(url: URL) async -> Bool {
        await NativeVideoDecodeProbe.canPlayNatively(url: url)
    }

    func toggleFlip() {
        isFlipped.toggle()
    }

    // MARK: - Playback Commands

    func togglePlayPause() {
        if isPaused {
            if isRenewableJellyfinStream,
               (shouldRenewStreamOnExplicitResume
                || (pausedSince.map { Date().timeIntervalSince($0) >= Self.longPause } ?? false)) {
                // Jellyfin ends the job of a stream paused this long; the
                // player's next segment request starts one mid-file and the
                // playlist clock, subtitles with it, drifts off the sound
                // (device, 2026-10-27). A new play session starts the job
                // exactly where the player asks.
                pausedSince = nil
                shouldRenewStreamOnExplicitResume = false
                let before = video.streamURL
                renewJellyfinStream(reason: "after a long pause") { [weak self] in
                    // A renewed URL opens a new player that starts playing;
                    // with nothing to renew, the paused one is resumed.
                    if let self, self.video.streamURL == before { self.playCommand?() }
                }
                isPaused = false
                stallMonitor.restartGrace(at: .now)
                return
            }
            shouldRenewStreamOnExplicitResume = false
            playCommand?()
        } else {
            pauseCommand?()
        }
        // Optimistic flip; reconciled by the next videoPlayback message.
        isPaused.toggle()
        // A resumed player refills its buffer first, on any link.
        stallMonitor.restartGrace(at: .now)
    }

    /// Moves the playhead `seconds` (back when negative), within the video.
    func seek(by seconds: Double) {
        endScrub(at: currentTime + seconds)
    }

    /// A seek the player has to ask the server for: back past what it keeps
    /// behind the playhead, or ahead of what it has buffered. Only a Jellyfin
    /// remux has a job to misplace.
    private func seekLeavesPlayerBuffer(from: Double, to: Double) -> Bool {
        guard isRenewableJellyfinStream else { return false }
        if to < from { return from - to > 5 }
        return to > max(bufferedEnd, from) - 1
    }

    @ObservationIgnored private var scrubOrigin: Double?

    func beginScrub() {
        scrubOrigin = currentTime
        isScrubbing = true
        cancelAutoHideTimer()
    }

    func scrub(to time: Double) {
        currentTime = time
    }

    func endScrub(at time: Double) {
        // The user chose a position; nothing may snap it back.
        carriedPosition = nil
        streamRenewalGeneration += 1
        streamRenewalPending = false
        let clamped = max(0, duration > 0 ? min(time, duration) : time)
        let renews = seekLeavesPlayerBuffer(from: scrubOrigin ?? currentTime, to: clamped)
        scrubOrigin = nil
        currentTime = clamped
        if renews {
            // Jellyfin ends the job it started at the playhead's last stop and
            // cuts a new one mid-file for a segment it no longer has or hasn't
            // made: its segments then sit up to a GOP off the playlist's
            // clock, and the picture and subtitles drift from the sound for
            // good (device, 2026-10-27: a long pause, then a skip ahead and
            // two back). A new play session starts its job at the target.
            let before = video.streamURL
            renewJellyfinStream(reason: "before a seek outside what is buffered") { [weak self] in
                if let self, self.video.streamURL == before { self.seekCommand?(clamped) }
            }
        } else {
            seekCommand?(clamped)
        }
        isScrubbing = false
        stallMonitor.restartGrace(at: .now)
        startAutoHideTimer()
    }

    /// The skip button the window offers now, if any. Stored, and written
    /// only when it changes: the window's body reads it, and as a computed
    /// read of `currentTime` it re-ran that body, and re-created every
    /// ornament menu with it, on each of the player's 30 reports a second.
    private(set) var offeredSegment: LibraryMediaSegment?

    func refreshOfferedSegment() {
        let offered = isScrubbing ? nil : segmentSkipper.offered(at: currentTime, controlsVisible: !isUIHidden)
        if offered != offeredSegment { offeredSegment = offered }
    }

    /// Jumps past `segment`. Credits that run to the end land just short
    /// of it, so the title ends on its own and the next episode follows.
    /// The skip can be undone for a few seconds (`undoSkip`). `name` says
    /// what was skipped, for a SponsorBlock category ("Sponsor").
    func skip(_ segment: LibraryMediaSegment, name: String? = nil) {
        AppLogger.videoWindow.info("Skipping \(segment.kind.rawValue, privacy: .public)")
        segmentSkipper.noteSkipped(segment, from: currentTime, name: name)
        endScrub(at: MediaSegmentSkipper.target(for: segment, duration: duration))
    }

    /// Back to where the last skip left from, its segment no longer offered.
    func undoSkip() {
        guard let returnTo = segmentSkipper.takeUndo() else { return }
        AppLogger.videoWindow.info("Undoing a skip, back to \(returnTo, format: .fixed(precision: 1))s")
        endScrub(at: returnTo)
        refreshOfferedSegment()
    }

    func toggleMute() {
        isMuted.toggle()
        setMutedCommand?(isMuted)
    }

    func setVolume(_ value: Double) {
        volume = min(max(value, 0), 1)
        PlayerVolume.saved = volume
        setVolumeCommand?(volume)
    }

    /// The active renderer changes speed now; every renderer made later
    /// starts at it (they read `playbackSpeed` as they load).
    func setPlaybackSpeed(_ speed: Double) {
        guard speed != playbackSpeed else { return }
        playbackSpeed = speed
        AppLogger.videoWindow.info("Playback speed \(speed, format: .fixed(precision: 2), privacy: .public)x")
        setSpeedCommand?(speed)
        // A player changing rate may wait to refill, as after a resume; a
        // link too slow for the new speed still shows up after the grace.
        stallMonitor.restartGrace(at: .now)
    }

    // MARK: - Position carry-over

    /// A position the next renderer has to resume at. Every renderer change
    /// (leaving fake-3D, a retry) builds a new player that starts at 0; the
    /// playhead must survive that, both on screen and in what progress
    /// reporting sends to the server.
    @ObservationIgnored private var carriedPosition: (time: Double, requested: Bool)?

    #if HYPNOS_YOUTUBE
    var isResumingYouTubePosition: Bool {
        youTubeID != nil && carriedPosition?.requested == true
    }
    #endif

    /// Called each second while the window buffers: a native player waiting
    /// on a server's progressive file with no new bytes for a while is
    /// stuck, not slow (`StuckPlayerWatch`), and is rebuilt at the playhead.
    func checkForStuckPlayer() {
        guard isBuffering, let player = audioPlayer, let item = player.currentItem,
              player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
              let events = item.accessLog()?.events, events.last?.playbackType == "FILE",
              (item.asset as? AVURLAsset)?.url.isFileURL == false else {
            stuckPlayerWatch.reset()
            return
        }
        let bytes = events.reduce(Int64(0)) { $0 + max(0, $1.numberOfBytesTransferred) }
        guard stuckPlayerWatch.update(bytesTransferred: bytes, at: .now) else { return }
        AppLogger.videoWindow.error("[\(self.videoDisplayName, privacy: .private(mask: .hash))] the player waits with nothing being fetched at \(self.currentTime, format: .fixed(precision: 2))s; rebuilding it there")
        carryPositionToNextRenderer(reason: "the player stopped fetching")
        playbackAttempt += 1
    }

    func carryPositionToNextRenderer(reason: String) {
        let time = carriedPosition?.time ?? currentTime
        guard time > 1 else { return }
        carriedPosition = (time, false)
        AppLogger.videoWindow.info("Carrying \(time, format: .fixed(precision: 2))s to the next renderer: \(reason, privacy: .public)")
    }

    /// True when the report came from a new player that started short of the
    /// carried position; it has been sent there and the report is dropped.
    private func resumeCarriedPosition(reportedTime: Double, duration: Double) -> Bool {
        guard let carried = carriedPosition else { return false }
        #if HYPNOS_YOUTUBE
        if youTubeID != nil, playbackRenderer == .nativeMetal {
            let player = showsStereoPicture ? stereoAudioPlayer : nativePlayer
            guard player?.currentItem?.status == .readyToPlay else { return true }
        }
        #endif
        // A slow/reconnecting source can take longer than twenty seconds
        // to open. Keep the target until it arrives; an explicit seek or a
        // different video cancels the carry itself.
        // Keep shielding progress reports until the asynchronous seek lands.
        // Clearing on dispatch lets the next zero-time report erase the target.
        // A stream whose length isn't known to the player yet (an event
        // playlist indexing as it goes) still has the length the window
        // learned from the video, which is enough to place the seek.
        let knownDuration = duration.isFinite && duration > 0 ? duration
            : (self.duration.isFinite && self.duration > 0 ? self.duration : 0)
        guard knownDuration > 0 else { return true }
        let target = min(carried.time, max(0, knownDuration - 0.5))
        let tolerance = carried.requested ? 2.0 : 0.1
        if abs(reportedTime - target) <= tolerance {
            carriedPosition = nil
            return false
        }
        guard let seekCommand else { return true }
        guard !carried.requested else { return true }
        carriedPosition?.requested = true
        AppLogger.videoWindow.info("Resuming new renderer at \(carried.time, format: .fixed(precision: 2))s (it reported \(reportedTime, format: .fixed(precision: 2))s)")
        seekCommand(target)
        return true
    }

    /// Apply a state report from the JS bridge (ignored mid-scrub).
    func applyPlaybackState(currentTime: Double, duration: Double, paused: Bool, muted: Bool, buffered: Double,
                            waiting: Bool = false) {
        noteBuffering(waiting && !paused)
        guard !isScrubbing, !streamRenewalPending else { return }
        // A live broadcast has no length: the controls read an infinite one
        // as "Live" (a finite 0 is only a player still loading).
        #if HYPNOS_YOUTUBE
        let live = isYouTubeLive
        #else
        let live = false
        #endif
        if live { if self.duration != .infinity { self.duration = .infinity } } else if duration > 0, self.duration != duration { self.duration = duration }
        // Until the new player is at the carried position, the playhead (and
        // the progress reports read from it) stays where the user was.
        if resumeCarriedPosition(reportedTime: currentTime, duration: duration) { return }
        // A player whose item is gone (a scene torn down) reads NaN; the
        // playhead keeps the last real time rather than taking it.
        if currentTime.isFinite { self.currentTime = currentTime }
        #if HYPNOS_YOUTUBE
        autoSkipYouTubeSegmentIfNeeded()
        #endif
        if self.isPaused != paused { self.isPaused = paused }
        if !paused { pausedSince = nil } else if pausedSince == nil { pausedSince = Date() }
        if self.isMuted != muted { self.isMuted = muted }
        self.bufferedEnd = buffered
        noteStateForRestore(paused: paused)
        noticeEndIfReached(currentTime: currentTime, duration: self.duration, paused: paused)
    }

    // MARK: - Share

    func shareVideo() async {
        guard !isPreparingShare else { return }
        isPreparingShare = true
        defer { isPreparingShare = false }

        #if HYPNOS_YOUTUBE
        // What a YouTube video plays is a manifest (an .m3u8 of segment
        // links, useless to the person it's sent to): share the page.
        if let id = youTubeID {
            presentShareSheet(url: id.watchURL)
            return
        }
        #endif

        let url = video.streamURL
        let shareName = video.fileName ?? video.title

        if url.isFileURL {
            presentShareSheet(url: ShareSheetHelper.prepareShareFile(from: url, title: shareName, originalURL: url))
            return
        }

        // A file on a server: say how big it is and ask before fetching it.
        // Nothing is downloaded until the offer is accepted.
        cancelAutoHideTimer()
        if let itemId = libraryItemId, let library = LibraryService.current() {
            downloadOffer = jellyfinShareOffer(itemId: itemId, library: library, title: shareName)
        } else if !url.pathExtension.lowercased().contains("m3u8"), !url.path.lowercased().hasSuffix(".m3u8") {
            downloadOffer = await directShareOffer(url: url, title: shareName)
        } else {
            AppLogger.videoWindow.info("Share: a playlist stream has no file to share")
        }
    }

    private func jellyfinShareOffer(itemId: String, library: JellyfinLibrary, title: String?) -> DownloadOffer {
        let name = title ?? String(localized: "this video", comment: "Share offer title when the video has no name")
        return DownloadOffer(
            title: name,
            purpose: String(localized: "to share it", comment: "Download offer purpose"),
            startTitle: String(localized: "Download and Share", comment: "Button"),
            note: String(localized: "Sharing sends a copy of the video file, so it has to be downloaded first.", comment: "Share offer"),
            loadChoices: { try await LibraryDownloads.shared.choices(for: try await library.item(id: itemId)) },
            start: { [weak self] choice in
                guard let self else { return }
                let quality = LibraryStreamQuality(rawValue: choice.id) ?? .original
                Task { @MainActor in
                    do {
                        let item = try await library.item(id: itemId)
                        let plan = try await library.downloadPlan(for: item, quality: quality)
                        // A film with object audio or a disc has no single file to
                        // send as a plan: its original is the file on the server.
                        let request = plan.mediaRequest ?? library.downloadRequest(itemId: itemId)
                        let ext = plan.mediaRequest == nil ? "mkv" : plan.fileExtension
                        self.startShareDownload(request: request, expectedBytes: choice.bytes ?? plan.expectedBytes,
                                                title: name, fileExtension: ext)
                    } catch {
                        AppLogger.videoWindow.error("Couldn't prepare a share download: \(error.localizedDescription) (\(error.logCode, privacy: .public))")
                    }
                }
            })
    }

    private func directShareOffer(url: URL, title: String?) async -> DownloadOffer {
        let name = title ?? url.lastPathComponent
        var head = URLRequest(url: url)
        head.httpMethod = "HEAD"
        let length = (try? await URLSession.shared.data(for: head)).flatMap { $0.1.expectedContentLength > 0 ? $0.1.expectedContentLength : nil }
        return DownloadOffer(
            title: name,
            purpose: String(localized: "to share it", comment: "Download offer purpose"),
            startTitle: String(localized: "Download and Share", comment: "Button"),
            note: String(localized: "Sharing sends a copy of the video file, so it has to be downloaded first.", comment: "Share offer"),
            loadChoices: {
                [DownloadChoice(id: "original", title: String(localized: "Original file", comment: "Download choice"), detail: nil, bytes: length)]
            },
            start: { [weak self] _ in
                self?.startShareDownload(request: URLRequest(url: url), expectedBytes: length, title: name, fileExtension: url.pathExtension)
            })
    }

    /// Fetches the file for the share sheet as a visible transfer (the
    /// downloads capsule shows it and can cancel it), then opens the sheet.
    private func startShareDownload(request: URLRequest, expectedBytes: Int64?, title: String, fileExtension: String) {
        let download = ForegroundDownload()
        let center = TransferCenter.shared
        let id = center.begin(
            title: title,
            detail: String(localized: "Downloading to share", comment: "Download status"),
            cancel: { download.cancel() })
        Task { @MainActor in
            do {
                let result = try await download.run(request, expectedBytes: expectedBytes) { center.update(id, fraction: $0) }
                let ext = fileExtension.isEmpty ? (result.suggestedName.map { ($0 as NSString).pathExtension } ?? "") : fileExtension
                let original = URL(fileURLWithPath: "/" + title).appendingPathExtension(ext)
                let named = ShareSheetHelper.prepareShareFile(from: result.file, title: title, originalURL: original)
                try? FileManager.default.removeItem(at: result.file)
                center.finish(id)
                presentShareSheet(url: named)
            } catch is CancellationError {
                center.finish(id)
            } catch let error as URLError where error.code == .cancelled {
                center.finish(id)
            } catch {
                AppLogger.videoWindow.error("Failed to download video for sharing: \(error.localizedDescription) (\(error.logCode, privacy: .public))")
                center.fail(id, message: error.localizedDescription)
            }
        }
    }

    private func presentShareSheet(url: URL) {
        cancelAutoHideTimer()
        shareFileURL = url
    }

    // MARK: - Auto-Hide

    /// An ornament menu opened or closed: holds the chrome up, and fades a
    /// fake-3D picture so the menu shows (`isChromeModalOpen`).
    func ornamentMenu(_ name: String, opened: Bool) {
        if opened {
            openOrnamentMenus.insert(name)
            cancelAutoHideTimer()
        } else {
            openOrnamentMenus.remove(name)
            if openOrnamentMenus.isEmpty {
                startAutoHideTimer()
            }
        }
        AppLogger.videoWindow.info(
            "Menu \(name, privacy: .public) \(opened ? "opened" : "closed", privacy: .public); open: \(self.openOrnamentMenus.sorted().joined(separator: ", "), privacy: .public)"
        )
    }

    func startAutoHideTimer() {
        cancelAutoHideTimer()
        guard appModel.autoHideDelay > 0 else { return }
        guard !hasOpenPopover else { return }

        // Hide only over a picture; `markVideoPresented` and
        // `setStereoPicturePreparing` re-arm this.
        guard hasPresentedVideo, !isPreparingStereoPicture else { return }

        autoHideTask = Task {
            try? await Task.sleep(for: .seconds(appModel.autoHideDelay))
            if !Task.isCancelled, !self.hasOpenPopover, self.hasPresentedVideo, !self.isPreparingStereoPicture {
                isUIHidden = true
                scheduleWindowControlsHiding()
            }
        }
    }

    func scheduleWindowControlsHiding() {
        windowControlsHideTask?.cancel()
        windowControlsHideTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled {
                isWindowControlsHidden = true
            }
        }
    }

    func cancelAutoHideTimer() {
        autoHideTask?.cancel()
        autoHideTask = nil
        windowControlsHideTask?.cancel()
        windowControlsHideTask = nil
        isWindowControlsHidden = false
    }

    func toggleUIVisibility() {
        // A tap on the picture with a menu open only closes it; the system
        // has closed any real menu by now, the More popover closes here, and
        // a menu that never reported closing is let go (see `clearLostMenus`).
        if !openOrnamentMenus.isEmpty {
            clearLostMenus(reason: "picture tapped")
            menuDismissals += 1
            startAutoHideTimer()
            return
        }
        isUIHidden.toggle()
        isWindowControlsHidden = false
        if !isUIHidden {
            startAutoHideTimer()
        }
    }

    // MARK: - Scene Phase / Room Activity

    /// The title, else the file's name (Stash leaves an untitled scene's
    /// title empty rather than unset).
    var videoDisplayName: String {
        [video.title, video.fileName].compactMap { $0 }.first { !$0.isEmpty } ?? video.streamURL.lastPathComponent
    }

    func handleScenePhaseChange(from oldPhase: ScenePhase, to newPhase: ScenePhase) {
        // Home View and system panels make the scene inactive while its
        // window remains visible. Only backgrounding leaves the room.
        if newPhase == .active {
            isInActiveRoom = true
        } else if newPhase == .background {
            // Floating in Picture in Picture, it plays on (see `notePictureInPicture`).
            if !pictureInPictureActive { isInActiveRoom = false }
            if isRenewableJellyfinStream {
                shouldRenewStreamOnExplicitResume = true
            }
        }
        // The system closes menus when the window goes away.
        if newPhase == .background {
            clearLostMenus(reason: "window backgrounded")
            backgroundedAt = Date()
            pauseNativePlayerForBackground()
        } else if newPhase == .active, let since = backgroundedAt {
            backgroundedAt = nil
            // Resume is an explicit user action after a system interruption.
            if Date().timeIntervalSince(since) >= 2 { pausedSince = since }
        }
    }

    /// A flat native video stops when its window goes to the background, as
    /// the WebKit and stereo players already do through `isRoomActive`. The
    /// app declares the `audio` background mode for Jellyfin music, so the
    /// system no longer suspends it then, and an `AVPlayer` with no player
    /// layer (this one draws through Metal) would play its sound on with
    /// nobody watching: a window left in another room, or the Home screen on
    /// iPhone and iPad. A player lent to the Big Screen keeps playing. Not
    /// resumed by itself; resuming after an interruption is the user's call.
    private func pauseNativePlayerForBackground() {
        guard playbackRenderer == .nativeMetal, !showsStereoPicture, !isPaused,
              !pictureInPictureActive, let nativePlayer else { return }
        #if os(visionOS)
        if Cinema.shared.screenPlayer === nativePlayer { return }
        #endif
        AppLogger.videoWindow.info("Video window backgrounded: pausing the native player")
        pauseCommand?()
    }

    /// Menus count themselves open and closed from their content's appear and
    /// disappear, and a menu the system closes while the window is
    /// backgrounded (the headset sleeping) never reports closing. A count left
    /// at 1 holds the chrome and keeps a stereo picture dimmed for good
    /// (device, 2026-10-07).
    @ObservationIgnored private var backgroundedAt: Date?
    /// When the player was last seen paused; a resume after `longPause`
    /// renews a Jellyfin stream (`togglePlayPause`).
    @ObservationIgnored private var pausedSince: Date?
    /// A Jellyfin HLS stream may need a fresh server play session after a
    /// system interruption. Renew only when the user explicitly resumes.
    @ObservationIgnored private var shouldRenewStreamOnExplicitResume = false
    private static let longPause: TimeInterval = 120
    /// Where a player opening the same video on a new URL starts, rather
    /// than playing from 0 and seeking: that asked Jellyfin for a job at the
    /// start, then one at the playhead, and the picture sat frozen with the
    /// sound playing until the next keyframe (up to 10 s on x265; device,
    /// 2026-10-07). The flat players still take the carried position.
    @ObservationIgnored var streamSwitchStart: Double?

    /// The stereo player's start for a new URL; taking it drops the carry.
    func takeStreamSwitchStart(fallback: Double? = nil) -> Double? {
        let start = streamSwitchStart ?? fallback
        streamSwitchStart = nil
        if start != nil { carriedPosition = nil }
        return start
    }

    /// Where a stereo player that mounts or reloads for this video starts:
    /// a stream switch's target, else the caller's, else the position still
    /// owed to a new renderer, else the playhead. Its view's identity follows
    /// the 3D layout and the playback attempt, so it can be rebuilt mid-watch
    /// (or just after a Library resume seek went to the player it replaced);
    /// starting at 0 then lost the place in the film.
    func stereoPlayerStart(fallback: Double? = nil) -> Double? {
        #if HYPNOS_YOUTUBE
        if youTubeID != nil, !isYouTubeLive {
            let start = carriedPosition?.time ?? fallback ?? currentTime
            pseudo3DEngageResumeTime = nil
            // Keep the target until the HLS item acknowledges it. The
            // engine's initial seek can precede the playlist becoming ready.
            carriedPosition = start > 1 ? (start, false) : nil
            AppLogger.videoWindow.info("Stereo player starts at \(start, format: .fixed(precision: 2))s")
            return start
        }
        #endif
        let owed = carriedPosition?.time ?? (currentTime > 1 ? currentTime : nil)
        let start = takeStreamSwitchStart(fallback: fallback) ?? owed
        if start != nil { carriedPosition = nil }
        // The engage's playhead (the caller's fallback) is for the player
        // that engaged. Kept, it outranked the carried position at every
        // later mount: a renderer change three minutes in (the on-device
        // remux taking over from the server's transcode) restarted the
        // episode where AI 3D had been turned on (device, 2026-11-04).
        pseudo3DEngageResumeTime = nil
        AppLogger.videoWindow.info("Stereo player starts at \(start ?? 0, format: .fixed(precision: 2))s")
        return start
    }

    /// The Library's Resume: owed to whichever player reports next, and
    /// kept until one is there (or the user seeks), rather than a single
    /// seek on the player of the moment, which a rebuild then discarded.
    func resumeAtLibraryPosition(_ seconds: Double) {
        carriedPosition = (seconds, false)
        currentTime = seconds
        AppLogger.videoWindow.info("Resuming the Library position at \(seconds, format: .fixed(precision: 2))s")
    }

    /// A Jellyfin HLS remux (direct play has no segments to misplace).
    private var isRenewableJellyfinStream: Bool {
        LibraryPlaybackCoordinator.jellyfinItemId(fromVideoIdentity: video.identity) != nil
            && !usingTranscodedStream && video.streamURL.pathExtension.lowercased() == "m3u8"
    }

    /// A Jellyfin remux comes back from the background (visionOS took the
    /// decoder away, so the player reloads a segment) with its playlist clock
    /// misaligned. A new play session realigns it. See
    /// `JellyfinLibrary.renewedStreamURL`.
    ///
    /// `then` runs once the new URL is in place, or at once when there is
    /// nothing to renew, for a change that has to open the stream afresh.
    @ObservationIgnored private var streamRenewalGeneration = 0
    @ObservationIgnored private var streamRenewalPending = false

    private func renewJellyfinStream(reason: String, then: (() -> Void)? = nil) {
        guard isRenewableJellyfinStream,
              let itemId = LibraryPlaybackCoordinator.jellyfinItemId(fromVideoIdentity: video.identity),
              let library = LibraryService.current() else { then?(); return }
        let streamURL = video.streamURL
        let target = currentTime
        streamRenewalGeneration += 1
        let generation = streamRenewalGeneration
        // Reports from the outgoing player must not overwrite the chosen seek.
        streamRenewalPending = true
        Task { [weak self] in
            guard let renewed = await library.renewedStreamURL(itemId: itemId, streamURL: streamURL) else {
                if let self, self.streamRenewalGeneration == generation, self.video.streamURL == streamURL {
                    self.streamRenewalPending = false
                    then?()
                }
                return
            }
            guard let self, self.streamRenewalGeneration == generation, self.video.streamURL == streamURL else { return }
            AppLogger.videoWindow.info("Reopening the Jellyfin stream in a new play session \(reason, privacy: .public) at \(self.currentTime, format: .fixed(precision: 2))s")
            self.streamRenewalPending = false
            self.currentTime = target
            self.carriedPosition = (target, false)
            self.streamSwitchStart = target
            self.stallMonitor.restartGrace(at: .now)
            self.video.streamURL = renewed
            then?()
        }
    }

    /// Closes the More popover and forgets every open menu: a choice was
    /// made in one, and its result should show with nothing in front of it.
    func closeOrnamentMenus(reason: String) {
        menuDismissals += 1
        clearLostMenus(reason: reason)
        startAutoHideTimer()
    }

    func clearLostMenus(reason: String) {
        guard !openOrnamentMenus.isEmpty else { return }
        AppLogger.videoWindow.info("Clearing open menu(s) \(self.openOrnamentMenus.sorted().joined(separator: ", "), privacy: .public): \(reason, privacy: .public)")
        openOrnamentMenus = []
    }
}
