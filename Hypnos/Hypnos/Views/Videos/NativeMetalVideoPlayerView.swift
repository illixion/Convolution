/*
 Hypnos - Native Metal Video Player View

 AVFoundation-backed video player that renders decoded frames through Metal.
 Used for formats AVFoundation can decode natively, while WKWebView remains the
 fallback for WebM and other Safari-only formats.
 */

import AVFoundation
import AVKit
import CoreImage
import CoreVideo
import DebugTrace
import MatroskaRemux
import MetalKit
import RAVEMedia
import SwiftUI

// A `UIViewRepresentable` on iOS, tvOS and visionOS and an
// `NSViewRepresentable` on macOS, over the same host view and `Coordinator`:
// the AVPlayer/Metal code is the same everywhere.
#if os(macOS)
typealias NativePlayerPlatformView = NSView
#else
typealias NativePlayerPlatformView = UIView
#endif

/// Both match their Shaders.metal twins, `peak` included. A missing `peak`
/// reads as 0 and the shaders clamp every pixel to it: a black picture.
private struct VideoRCASUniforms {
    var brightness: Float
    var contrast: Float
    var saturation: Float
    var sharpen: Float
    var peak: Float = 1
}

private struct VideoAAUniforms {
    var brightness: Float
    var contrast: Float
    var saturation: Float
    var applyResolve: Float
    var peak: Float = 1
    /// `AAUniforms`' highlight roll-off, unused for video.
    var knee: Float = 0
    var ceiling: Float = 0
}

/// What the decoded frames are, read off the first one's attachments. The
/// stream's metadata can't say for an HLS remux, and the frames always can.
enum NativeVideoDynamicRange {
    case unknown, sdr, pq, hlg

    var isHDR: Bool { self == .pq || self == .hlg }
}

/// The player's view: the Metal picture (SDR, or HDR while adjustments are
/// on) and the system's own video layer (HDR and Dolby Vision as they are)
/// over one AVPlayer, one of them showing.
final class NativeVideoHostView: NativePlayerPlatformView {
    let metalView: MTKView
    let systemView = SystemVideoLayerView()
    #if os(iOS) || os(macOS)
    /// The player's picture for Picture in Picture alone, never shown inline.
    let pipView = SystemVideoLayerView()
    #endif

    init(metalView: MTKView) {
        self.metalView = metalView
        super.init(frame: .zero)
        #if os(macOS)
        wantsLayer = true
        #else
        isOpaque = false
        #endif
        var views: [NativePlayerPlatformView] = [metalView, systemView]
        #if os(iOS) || os(macOS)
        // Under the Metal view, which covers it: Picture in Picture takes its
        // picture from here (`VideoPictureInPicture`).
        views.insert(pipView, at: 0)
        #endif
        for view in views {
            view.frame = bounds
            #if os(macOS)
            view.autoresizingMask = [.width, .height]
            #else
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            #endif
            addSubview(view)
        }
        systemView.isHidden = true
    }

    #if os(macOS)
    override var isOpaque: Bool { false }
    #endif

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    #if os(tvOS) || os(visionOS)
    /// Stated to the window's display manager while the view is in it. On
    /// visionOS it is how a player declares HDR video (without it the picture
    /// dims once playback starts); tvOS switches the TV's mode with it.
    var displayCriteria: AVDisplayCriteria? {
        didSet {
            if let displayCriteria { Self.lastStatedCriteria = displayCriteria }
            criteriaStatement.update(displayCriteria, in: window)
        }
    }
    /// The criteria a video window last stated, for the debug comparison's
    /// plain-layer renderer (`videoCompare`).
    static var lastStatedCriteria: AVDisplayCriteria?
    private let criteriaStatement = RAVEDisplayCriteriaStatement()

    override func didMoveToWindow() {
        super.didMoveToWindow()
        criteriaStatement.update(displayCriteria, in: window)
    }
    #endif
}

extension MTKView {
    /// One presented, all-zero frame: draws nothing, but makes the view
    /// count where visionOS hit-tests what reaches the render server, which a
    /// video layer over it doesn't (see the coordinator's `showSystemLayer`).
    @MainActor
    func presentClearedFrame(commandQueue: MTLCommandQueue) {
        guard let drawable = currentDrawable, let pass = currentRenderPassDescriptor,
              let commandBuffer = commandQueue.makeCommandBuffer() else { return }
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        commandBuffer.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}

final class SystemVideoLayerView: NativePlayerPlatformView {
    #if os(macOS)
    let playerLayer = AVPlayerLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        playerLayer.videoGravity = .resizeAspect
        // Otherwise HDR is tone-mapped to SDR (macOS 26 defaults to .standard).
        playerLayer.preferredDynamicRange = .high
        layer = playerLayer
        wantsLayer = true
    }

    /// Clicks go to the picture's tap target, not here.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    #else
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        playerLayer.videoGravity = .resizeAspect
        // iOS 26 tone-maps a layer to SDR unless it asks for more; this
        // layer is the Dolby Vision profile 5 path.
        RAVEHDRLayer.allowHDR(on: playerLayer)
        isUserInteractionEnabled = false
    }
    #endif

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

#if os(macOS)
extension NativeMetalVideoPlayerView: NSViewRepresentable {
    func makeNSView(context: Context) -> NativeVideoHostView { makeHost(coordinator: context.coordinator) }

    func updateNSView(_ view: NativeVideoHostView, context: Context) { update(coordinator: context.coordinator) }

    static func dismantleNSView(_ view: NativeVideoHostView, coordinator: Coordinator) {
        coordinator.cleanup(ifAttachedTo: view)
    }
}
#else
extension NativeMetalVideoPlayerView: UIViewRepresentable {
    func makeUIView(context: Context) -> NativeVideoHostView { makeHost(coordinator: context.coordinator) }

    func updateUIView(_ view: NativeVideoHostView, context: Context) { update(coordinator: context.coordinator) }

    static func dismantleUIView(_ view: NativeVideoHostView, coordinator: Coordinator) {
        coordinator.cleanup(ifAttachedTo: view)
    }
}
#endif

@MainActor
struct NativeMetalVideoPlayerView {
    let videoURL: URL
    var spatialAudioSceneIdentifier: String? = nil
    var isRoomActive: Bool = true
    var onVideoSizeKnown: ((CGSize) -> Void)? = nil
    var visualAdjustments: VisualAdjustments = VisualAdjustments()
    var loopController: VideoLoopController? = nil
    var playbackModel: VideoWindowModel? = nil
    /// Initial mute state applied when a video loads (autoplay always starts
    /// playback; this only controls whether it opens with audio).
    var startMuted: Bool = true
    /// Restart at the end. A clip loops; a Library title plays once and
    /// parks on its last frame, reported as paused at the end so the window
    /// can go on to the next episode.
    var loops: Bool = true
    /// Smooth Motion: an in-between frame for each pair of a 24-30 or 50-60
    /// fps SDR picture (visionOS; see the coordinator's `rebuildFramePresenter`).
    var interpolatesFrames: Bool = false
    /// AI Upscaling: a picture of 720p or less is upscaled up to 1080p as it
    /// plays (see the coordinator's `rebuildFramePresenter`).
    var upscalesPicture: Bool = false
    /// A 2D Library title's fields from an analysis coordinator: pairs they
    /// cover are made from them, the rest on the device.
    var sharedFields: SharedFieldProvider? = nil
    /// AI HDR for an SDR picture: a worker's gain grids (`ai-hdr`), applied
    /// in the final pass into an EDR drawable. Nil plays SDR as it is.
    var aiHDR: GainGridPlayback? = nil
    /// The player is lent to the cinema (HUD, Big Screen, VR), which draws
    /// it through RealityKit, and this view is hidden: no frame output stays
    /// on the item (see the coordinator's `setPictureLent`).
    var pictureLent: Bool = false
    var onPlaybackError: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        if let coordinator = playbackModel?.nativeCoordinatorForHandoff { return coordinator }
        let coordinator = Coordinator()
        playbackModel?.nativeCoordinatorForHandoff = coordinator
        return coordinator
    }

    func makeHost(coordinator: Coordinator) -> NativeVideoHostView {
        guard let renderer = MetalImageRenderer.shared else {
            return NativeVideoHostView(metalView: MTKView())
        }

        let view = MTKView(frame: .zero, device: renderer.device)
        view.delegate = coordinator
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = 60
        view.framebufferOnly = true
        view.colorPixelFormat = .bgra8Unorm
        #if os(macOS)
        view.layer?.isOpaque = false
        #elseif os(iOS)
        view.isOpaque = true
        view.layer.isOpaque = true
        #else
        view.isOpaque = false
        view.layer.isOpaque = false
        #endif
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        let host = NativeVideoHostView(metalView: view)
        coordinator.renderer = renderer
        coordinator.attach(to: host)
        return host
    }

    func update(coordinator: Coordinator) {
        coordinator.playbackModel = playbackModel
#if HYPNOS_YOUTUBE
        coordinator.flashbackModel = playbackModel
#endif
        coordinator.spatialAudioSceneIdentifier = spatialAudioSceneIdentifier
        coordinator.visualAdjustments = visualAdjustments
        coordinator.onVideoSizeKnown = onVideoSizeKnown
        coordinator.onPlaybackError = onPlaybackError
        coordinator.startMuted = startMuted
        coordinator.startVolume = Float(playbackModel?.volume ?? 1)
        coordinator.speed = Float(playbackModel?.playbackSpeed ?? 1)
        coordinator.loops = loops
        coordinator.sharedFields = sharedFields
        coordinator.aiHDR = aiHDR
        coordinator.interpolatesFrames = interpolatesFrames
        coordinator.upscalesPicture = upscalesPicture
        coordinator.resumesAfterInterruptions = playbackModel == nil
        coordinator.maximumResolution = playbackModel?.maximumPictureResolution ?? .zero

        if let loopController {
            loopController.queryCurrentTime = { [weak coordinator] in
                coordinator?.currentTime
            }
            loopController.setLoopBounds = { [weak coordinator] a, b in
                coordinator?.setLoopBounds(a: a, b: b)
            }
        }

        if let playbackModel {
            let playbackAttempt = playbackModel.playbackAttempt
            let streamURL = playbackModel.activeStreamURL
            let authorizedURL = videoURL
            playbackModel.playCommand = { [weak coordinator] in
                coordinator?.play()
            }
            playbackModel.pauseCommand = { [weak coordinator] in
                coordinator?.pause()
            }
            #if HYPNOS_YOUTUBE
            playbackModel.seekCommand = { [weak coordinator, weak playbackModel] time in
                coordinator?.seek(to: time, resumingYouTube: playbackModel?.isResumingYouTubePosition == true)
            }
            #else
            playbackModel.seekCommand = { [weak coordinator] time in
                coordinator?.seek(to: time)
            }
            #endif
            #if HYPNOS_YOUTUBE
            playbackModel.flashbackScanCommand = { [weak coordinator] sensitivity in
                coordinator?.flashbackCandidates(sensitivity: sensitivity) ?? []
            }
            playbackModel.frameImageCommand = { [weak coordinator] time in
                await coordinator?.frameImage(at: time, maxWidth: 960)
            }
            #endif
            playbackModel.setMutedCommand = { [weak coordinator] muted in
                coordinator?.setMuted(muted)
            }
            playbackModel.setVolumeCommand = { [weak coordinator] volume in
                coordinator?.setVolume(Float(volume))
            }
            playbackModel.setSpeedCommand = { [weak coordinator] speed in
                coordinator?.setSpeed(Float(speed))
            }
            playbackModel.releaseRendererCommand = { [weak coordinator] in
                coordinator?.releaseForDisconnectedScene()
            }
            #if os(iOS) || os(macOS)
            playbackModel.togglePictureInPictureCommand = { [weak coordinator] in
                coordinator?.pictureInPicture.toggle()
            }
            coordinator.pictureInPicture.onChange = { [weak playbackModel] possible, active in
                playbackModel?.notePictureInPicture(possible: possible, active: active)
            }
            #endif
            coordinator.onPlayerChanged = { [weak playbackModel, weak coordinator] player in
                // Every hold on this player (captions, object audio) goes
                // through the window, which combines them.
                playbackModel?.bindPlaybackHold { [weak coordinator] held in coordinator?.setAnalysisBuffering(held) }
                playbackModel?.subtitles.bindAnalysisPlayer(player, buffering: { [weak playbackModel] held in
                    playbackModel?.setPlaybackHold(.captions, held)
                })
                playbackModel?.noteNativePlayer(player)
            }
            coordinator.onPlayerReleased = { [weak playbackModel] player in
                playbackModel?.releaseNativePlayer(player)
            }
            coordinator.onAudioEQResult = { [weak playbackModel] result in
                playbackModel?.noteAudioEQ(result)
            }
            coordinator.onFrameRateKnown = { [weak playbackModel] rate in
                playbackModel?.notePictureFrameRate(rate)
            }
            coordinator.onFrameRangeKnown = { [weak playbackModel] range in
                playbackModel?.notePictureFrameRange(range, stereo: false)
            }
            coordinator.onSmoothMotionChanged = { [weak playbackModel] doubling in
                playbackModel?.noteSmoothMotionDoubling(doubling)
            }
            coordinator.onUpscaledSizeChanged = { [weak playbackModel] size in
                playbackModel?.noteUpscaledPictureSize(size)
            }
            coordinator.onPlaybackUpdate = { [weak playbackModel, weak coordinator] state in
                // The model can request a replacement before SwiftUI updates this view.
                // The outgoing player's final tick must not acknowledge the new seek.
                guard let playbackModel, let coordinator,
                      coordinator.loadedURL == authorizedURL, streamURL == playbackModel.activeStreamURL,
                      coordinator.loadedIdentity == playbackModel.video.identity,
                      playbackAttempt == playbackModel.playbackAttempt,
                      !playbackModel.showsStereoPicture, playbackModel.playbackRenderer == .nativeMetal else { return }
                playbackModel.applyPlaybackState(
                    currentTime: state.currentTime,
                    duration: state.duration,
                    paused: state.paused,
                    muted: state.muted,
                    buffered: state.buffered,
                    waiting: state.waiting
                )
            }
        }

        let identity = playbackModel?.video.identity ?? videoURL.absoluteString
        if coordinator.loadedURL != videoURL || coordinator.loadedIdentity != identity {
            let sameVideo = coordinator.loadedIdentity == identity
            coordinator.load(
                url: videoURL,
                identity: identity,
                startPaused: sameVideo && coordinator.loadedURL != nil && (playbackModel?.isPaused ?? false)
            )
        }

        coordinator.setRoomActive(isRoomActive)
        coordinator.setPictureLent(pictureLent)
    }

    @MainActor
    final class Coordinator: NSObject, MTKViewDelegate {
        struct PlaybackState {
            let currentTime: Double
            let duration: Double
            let paused: Bool
            let muted: Bool
            let buffered: Double
            /// Waiting for data while it means to play.
            let waiting: Bool
        }

        weak var mtkView: MTKView?
        weak var host: NativeVideoHostView?
        weak var playbackModel: VideoWindowModel?
        private var handoffPending = false
#if HYPNOS_YOUTUBE
        weak var flashbackModel: VideoWindowModel?
#endif
        var renderer: MetalImageRenderer?
        var loadedURL: URL?
        var loadedIdentity: String?
        var visualAdjustments = VisualAdjustments() {
            didSet { if oldValue != visualAdjustments { updatePresentation() } }
        }
        /// Read off the first decoded frame of each load.
        private var dynamicRange = NativeVideoDynamicRange.unknown
        /// Dolby Vision profile 5: its frames are IPT-PQ-c2, which only the
        /// system's renderer maps (with the RPU), so it never shows through
        /// Metal. The app does no Dolby processing of its own.
        private var needsSystemRenderer = false
        /// The first frame carried a Dolby Vision RPU.
        private var hasRPU = false
        /// The first frame's HDR10 static metadata (SEI byte layout), for
        /// the EDR layer's tone mapping.
        private var masteringDisplay: Data?
        private var contentLightLevel: Data?
        /// The Dolby Vision 8.x scene whose range the EDR layer's metadata
        /// carries (sideload edition, `DolbyVisionScenes`); nil: the static
        /// HDR10 metadata.
        private var dolbyVisionScene: DolbyVisionScenes.Scene?
        /// What `onFrameRangeKnown` was last told, so a change of presenter
        /// (the RPU applied or not) is told again.
        private var reportedRange: VideoFrameRange?
        private var usesSystemLayer = false
        /// The first frame's format, for display criteria when the stream has
        /// no asset track to describe it (HLS).
        private var firstFrameFormat: CMVideoFormatDescription?
        /// What the frame output decodes to: BGRA for SDR, half float for HDR
        /// drawn by Metal.
        private var outputPixelFormat: OSType = kCVPixelFormatType_32BGRA
        /// The player is lent to the cinema: nothing pulls frames here.
        private var pictureLent = false
        /// The item whose decoder output was last logged on a lend.
        private weak var loggedLentItem: AVPlayerItem?
        /// Frames are pulled through an output: neither the system layer nor
        /// the cinema shows the picture.
        private var pullsFrames: Bool { !usesSystemLayer && !pictureLent }
        /// Smooth Motion. Takes effect at once: the presenter is rebuilt over
        /// the same frame output, no reload.
        var interpolatesFrames = false {
            // An HDR picture leaves the system layer to be interpolated.
            didSet { if oldValue != interpolatesFrames { updatePresentation(); rebuildFramePresenter() } }
        }
        /// AI Upscaling. Takes effect at once, like Smooth Motion: the
        /// presenter is rebuilt over the same frame output.
        var upscalesPicture = false {
            didSet { if oldValue != upscalesPicture { updatePresentation(); rebuildFramePresenter() } }
        }
        /// The upscaling stage while AI Upscaling is on, to turn on and off as
        /// the window grows past the picture or shrinks to it.
        private var upscalingSource: UpscalingFrameSource?
        /// Whether `upscalingSource` was last told the window shows the
        /// picture bigger than it decodes; nil until it's been told.
        private var upscalingGateOpen: Bool?
        /// The decoded size of the frame on screen when an upscaler made it
        /// bigger (`PumpFrame.sourceSize`); nil when it is the decoded size.
        private var lastFrameSourceSize: CGSize?
        private var lastUpscaledSize: CGSize?
        /// AI HDR's gain grids; arriving or leaving switches the drawable
        /// between plain BGRA and EDR half float.
        var aiHDR: GainGridPlayback? {
            didSet {
                guard oldValue.map(ObjectIdentifier.init) != aiHDR.map(ObjectIdentifier.init) else { return }
                if dynamicRange != .unknown {
                    updatePresentation()
                    configureMetalView(for: dynamicRange)
                }
                needsPictureRedraw = true
            }
        }
        /// Made on first use; nil where Metal can't run its kernels.
        private lazy var gainPass: GainGridPass? = renderer.flatMap { GainGridPass(device: $0.device) }
        /// The media time of the frame on screen, for its gain grid.
        private var lastFrameSeconds: Double = 0

        /// AI HDR applies: grids are set, the picture is SDR, and this
        /// platform draws EDR (tvOS carries HDR by the TV's own mode instead).
        private var appliesAIHDR: Bool {
            #if os(tvOS)
            false
            #else
            aiHDR != nil && dynamicRange == .sdr && !usesSystemLayer && renderer?.aiHDRPipelineState16 != nil
            #endif
        }

        /// Fields made ahead for this 2D picture; a track arriving after the
        /// picture started rebuilds the presenter with it.
        var sharedFields: SharedFieldProvider? {
            didSet {
                if oldValue.map(ObjectIdentifier.init) != sharedFields.map(ObjectIdentifier.init), interpolatesFrames {
                    rebuildFramePresenter()
                }
            }
        }
        /// Doubles a 24-30 fps picture while Smooth Motion is on (nil: frames
        /// straight from the output).
        private var framePresenter: InterpolatedFramePresenter?
        /// The draw rate while Smooth Motion doubles: 96 (48 fps fits it
        /// evenly) until the display criteria find the picture's doubled rate
        /// is higher (100 or 120).
        private var doubledDrawRate = 96.0
        private var presentationSizeObservation: NSKeyValueObservation?
        private var criteriaTask: Task<Void, Never>?
        private var frameRateTask: Task<Void, Never>?
        private var remuxFrameRate: Double?
        /// The rate the player measured (`measureFrameRate`), for display
        /// criteria when the asset has no track to say (HLS).
        private var measuredFrameRate: Double?
        /// The display criteria were stated before any rate was known (24).
        private var criteriaGuessedRate = false
        var onVideoSizeKnown: ((CGSize) -> Void)?
        /// The picture's frame rate, for the control strip's readout.
        var onFrameRateKnown: ((Double) -> Void)?
        /// What the first frame of each load is (PQ, HLG, SDR; a Dolby
        /// Vision RPU), for the playback info panel.
        var onFrameRangeKnown: ((VideoFrameRange) -> Void)?
        /// Smooth Motion started or stopped doubling the picture.
        var onSmoothMotionChanged: ((Bool) -> Void)?
        /// AI Upscaling started showing the picture at this size, or stopped (nil).
        var onUpscaledSizeChanged: ((CGSize?) -> Void)?
        var onPlaybackUpdate: ((PlaybackState) -> Void)?
        /// The AVPlayer, as each load makes one and teardown drops it.
        var onPlayerChanged: ((AVPlayer?) -> Void)?
        /// This renderer let its player go (its teardown, a reload).
        var onPlayerReleased: ((AVPlayer) -> Void)?
        /// What the equalizer found on the item just opened (nil while it loads).
        var onAudioEQResult: (@MainActor (EQAttachResult?) -> Void)?
        #if os(iOS) || os(macOS)
        let pictureInPicture = VideoPictureInPicture()
        #endif
        var onPlaybackError: (() -> Void)?
        var startMuted = true
        var startVolume: Float = 1
        /// Playback speed, the default rate every `play()` starts at.
        var speed: Float = 1
        var loops = true
        var spatialAudioSceneIdentifier: String? {
            didSet {
                guard oldValue != spatialAudioSceneIdentifier,
                      let player, let item = player.currentItem,
                      let asset = item.asset as? AVURLAsset else { return }
                item.applySpatialAudioPolicy(sceneIdentifier: spatialAudioSceneIdentifier)
                player.applySpatialAudioPolicy(for: asset, sceneIdentifier: spatialAudioSceneIdentifier)
            }
        }

        private var player: AVPlayer?
        private var playerItem: AVPlayerItem? {
            didSet { playerItem?.preferredMaximumResolution = maximumResolution }
        }
        /// The largest picture an adaptive stream may pick (zero: no cap).
        var maximumResolution: CGSize = .zero {
            didSet {
                guard maximumResolution != oldValue, let playerItem else { return }
                playerItem.preferredMaximumResolution = maximumResolution
                // What is already buffered (a minute or more) stays at the
                // old size until a seek to the playhead drops it.
                let lower = maximumResolution != .zero && (oldValue == .zero
                    || maximumResolution.width < oldValue.width || maximumResolution.height < oldValue.height)
                if lower { seek(to: currentTime) }
            }
        }
        private var videoOutput: AVPlayerItemVideoOutput?
        /// A looping file plays through `AVPlayerLooper`: copies of the item
        /// queued back to back, so each pass starts on a fresh item with no
        /// seek and no gap, however short the clip (the looper queues as
        /// many copies as it needs). Each copy has its own frame output,
        /// attached before it plays, so the first frame of a pass is ready
        /// when it is due. HLS (the remux, a transcode) seeks back instead:
        /// the equalizer's stream path follows one item.
        private var looper: AVPlayerLooper?
        private var loopOutputs: [ObjectIdentifier: AVPlayerItemVideoOutput] = [:]
        private var loopObservations: [NSKeyValueObservation] = []
        private var preparedLoopCopies: Set<ObjectIdentifier> = []
        /// The presenter's source while looping: follows the current copy.
        private var loopSource: LoopCopyFrameSource?
#if HYPNOS_YOUTUBE
        private var flashbackFrames: [YouTubeFlashbackFrame] = []
        private var lastFlashbackCaptureTime = -Double.infinity

        func flashbackCandidates(sensitivity: Double) -> [YouTubeFlashbackCandidate] {
            YouTubeFlashback.candidates(in: flashbackFrames, sensitivity: sensitivity)
        }

        private static let thumbnailContext = CIContext()

        /// The picture at `seconds`, for the SponsorBlock editor: seeks there
        /// exactly, waits for the frame that follows (it is a new decoded one
        /// only once `lastFrameSeconds` moves off NaN) and scales it down.
        /// Nil if no frame arrives in three seconds.
        func frameImage(at seconds: Double, maxWidth: CGFloat) async -> CGImage? {
            lastFrameSeconds = .nan
            seek(to: seconds)
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline {
                try? await Task.sleep(for: .milliseconds(50))
                guard lastFrameSeconds.isFinite, abs(lastFrameSeconds - seconds) < 0.5,
                      let buffer = lastPixelBuffer else { continue }
                var image = CIImage(cvPixelBuffer: buffer)
                let scale = min(1, maxWidth / image.extent.width)
                image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                return Self.thumbnailContext.createCGImage(image, from: image.extent)
            }
            return nil
        }
#endif
        private var textureCache: CVMetalTextureCache?
        private var timeObserver: Any?
        private var endObserver: NSObjectProtocol?
        private var failureObserver: NSObjectProtocol?
        private var audioSessionObservers: [NSObjectProtocol] = []
        private var statusObservation: NSKeyValueObservation?
        private var timeControlObservation: NSKeyValueObservation?
        private var lastReportedSize: CGSize?
        private var loopA: Double?
        private var loopB: Double?
        private var intermediate: MTLTexture?
        private var isRoomActive = true
        /// Playback state captured at room exit; room re-entry restores it so
        /// a manual pause survives focus/room flaps.
        private var wasPlayingBeforeRoomExit = true
        /// True whenever we intend playback to be running (set by play(),
        /// cleared by pause()). visionOS pauses the AVPlayer out from under us
        /// when a `pushWindow` transition settles (~1s in) — no scenePhase or
        /// room change fires, so nothing resumes it and the video freezes. When
        /// the player drops to .paused while we still intend to play and the
        /// room is active, that pause is involuntary and we resume it.
        var resumesAfterInterruptions = true
        private var intendsToPlay = false
        /// Guards the involuntary-resume path against a tight play/pause loop if
        /// the system insists on pausing. Reset to 0 each time playback actually
        /// resumes (status → .playing).
        private var involuntaryResumeCount = 0
        private static let maxInvoluntaryResumes = 5

        var currentTime: Double {
            player?.currentTime().seconds ?? 0
        }

        func attach(to host: NativeVideoHostView) {
            self.host = host
            mtkView = host.metalView
            handoffPending = false
            #if os(iOS) || os(macOS)
            pictureInPicture.attach(to: host.pipView.playerLayer)
            #endif
            if let device = renderer?.device {
                textureCache = nil
                CVMetalTextureCacheCreate(nil, nil, device, nil, &textureCache)
            }
        }

        func prepareForWindowHandoff() { handoffPending = true }

        func cancelWindowHandoff() {
            handoffPending = false
            cleanup()
        }

        func load(url: URL, identity: String, startPaused: Bool = false) {
            cleanupPlayer()
            loadedURL = url
            loadedIdentity = identity
            guard let renderer else { return }
            dynamicRange = .unknown
            needsSystemRenderer = false
            hasRPU = false
            dolbyVisionScene = nil
            DolbyVisionSceneLog.reset()
            reportedRange = nil
            masteringDisplay = nil
            contentLightLevel = nil
            firstFrameFormat = nil
            configureMetalView(for: .sdr)

            let asset = MediaAuthorization.shared.asset(for: url)
            remuxFrameRate = MatroskaRemuxService.shared.session(playing: url)?.summary.framesPerSecond
            var item = AVPlayerItem(asset: asset)
            item.applySpatialAudioPolicy(sceneIdentifier: spatialAudioSceneIdentifier)
            onAudioEQResult?(nil)
            outputPixelFormat = kCVPixelFormatType_32BGRA

            let player: AVPlayer
            var items = [item]
            if loops, url.pathExtension.lowercased() != "m3u8" {
                // The looper makes its copies once the asset has loaded;
                // `prepareLoopCopies` dresses each as it appears.
                let queue = AVQueuePlayer()
                self.looper = AVPlayerLooper(player: queue, templateItem: item)
                items = []
                player = queue
            } else {
                player = AVPlayer(playerItem: item)
            }
            player.applySpatialAudioPolicy(for: asset, sceneIdentifier: spatialAudioSceneIdentifier)
            player.isMuted = startMuted
            player.volume = startVolume
            player.defaultRate = speed
            for copy in items {
                // The equalizer, now the item has its player: an HLS item's sound is played in its place.
                copy.attachAudioEQ(player: player) { [weak self, weak copy] result in
                    // A result for an item this player has since dropped says nothing about the current one.
                    guard let self, let copy, self.playerItem === copy else { return }
                    self.onAudioEQResult?(result)
                }
            }
            updateDrawRate()

            self.player = player
            self.playerItem = looper == nil ? item : player.currentItem
            if pictureLent {
                outputPixelFormat = kCVPixelFormatType_32BGRA
            } else {
                attachOutputs(to: items, pixelFormat: kCVPixelFormatType_32BGRA)
            }
            if let looper {
                loopObservations.append(looper.observe(\.loopingPlayerItems, options: [.initial, .new]) { [weak self] _, _ in
                    Task { @MainActor [weak self] in self?.prepareLoopCopies() }
                })
                // Each pass is the next copy: follow it.
                loopObservations.append(player.observe(\.currentItem, options: [.new]) { [weak self] observed, _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.player === observed else { return }
                        self.followCurrentLoopCopy()
                    }
                })
            }
#if HYPNOS_YOUTUBE
            flashbackFrames.removeAll(keepingCapacity: true)
            lastFlashbackCaptureTime = -Double.infinity
#endif
            #if os(iOS) || os(macOS)
            host?.pipView.playerLayer.player = player
            #endif
            onPlayerChanged?(player)
            usesSystemLayer = false
            showSystemLayer(false)
            rebuildFramePresenter()

            // The Metal path learns the size from the frames it pulls; while
            // the system layer shows, nothing is pulled.
            if looper == nil { measureFrameRate(of: item, player: player) }

            presentationSizeObservation = item.observe(\.presentationSize, options: [.new]) { [weak self] observed, _ in
                let size = observed.presentationSize
                Task { @MainActor [weak self] in
                    guard let self, self.usesSystemLayer, size.width > 0, size.height > 0,
                          self.lastReportedSize != size else { return }
                    self.lastReportedSize = size
                    self.onVideoSizeKnown?(size)
                }
            }

            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    guard self.loops else {
                        // AVPlayer pauses at the end by itself.
                        self.reportPlaybackState()
                        return
                    }
                    // The looper starts the next copy itself; only HLS seeks
                    // back. (Seeking back from the end of a server's file left
                    // visionOS's player waiting for good about one loop in
                    // four, 2026-11-16; a fresh item never failed to start.)
                    guard self.looper == nil else { return }
                    self.seek(to: 0)
                    if self.isRoomActive {
                        self.play()
                    }
                }
            }

            observeAudioSessionForLogs()

            // Any copy of a looping item can fail mid-play.
            failureObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemFailedToPlayToEndTime,
                object: looper == nil ? item : nil,
                queue: .main
            ) { [weak self] note in
                guard let failedItem = note.object as? AVPlayerItem else { return }
                let failed = ObjectIdentifier(failedItem)
                let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                let message = error?.localizedDescription ?? "unknown error"
                let code = error.map { err in
                    let underlying = (err as NSError).userInfo[NSUnderlyingErrorKey] as? Error
                    return err.logCode + (underlying.map { " (\($0.logCode))" } ?? "")
                } ?? "-"
                let errorEvents = (failedItem.errorLog()?.events ?? []).suffix(4).map {
                    "\($0.errorStatusCode) \($0.errorDomain)"
                }.joined(separator: "; ")
                let accessEvents = (failedItem.accessLog()?.events ?? []).suffix(2).map {
                    "\(Int($0.numberOfBytesTransferred)) bytes, \($0.numberOfStalls) stalls, \($0.numberOfMediaRequests) requests"
                }.joined(separator: "; ")
                MainActor.assumeIsolated {
                    guard let self, failed == self.playerItem.map(ObjectIdentifier.init)
                            || self.loopOutputs[failed] != nil else { return }
                    AppLogger.videoWindow.error("Native player failed to play to end for \(self.loadedURL?.loggableDescription ?? "?"): \(message) [\(code, privacy: .public)]")
                    AppLogger.videoWindow.error("Native player item log: errors [\(errorEvents.isEmpty ? "none" : errorEvents, privacy: .public)], access [\(accessEvents.isEmpty ? "none" : accessEvents, privacy: .public)]")
                    self.onPlaybackError?()
                }
            }

            // FailedToPlayToEndTime only fires for failures DURING playback.
            // A load failure (bad URL, auth, TLS, unsupported container) sets
            // item.status = .failed and would otherwise be swallowed silently:
            // the view just stays transparent forever. Observe it so the
            // fallback path (WebKit) actually engages and the reason is logged.
            statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observedItem, _ in
                if observedItem.status == .readyToPlay {
                    Task { @MainActor [weak self] in
                        guard let self, self.playerItem === observedItem else { return }
                        self.reportPlaybackState()
                    }
                    return
                }
                guard observedItem.status == .failed else { return }
                let message = observedItem.error?.localizedDescription ?? "unknown error"
                // Domain and code (and the underlying one, which says why) are
                // public: the private message alone left a failure unreadable.
                let code = observedItem.error.map { error in
                    let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? Error
                    return error.logCode + (underlying.map { " (\($0.logCode))" } ?? "")
                } ?? "-"
                // What AVFoundation itself saw of the stream (HTTP status codes and errors per
                // request, bytes moved, stalls), since the item's own error is only the last one.
                let errorEvents = (observedItem.errorLog()?.events ?? []).suffix(4).map {
                    "\($0.errorStatusCode) \($0.errorDomain)"
                }.joined(separator: "; ")
                let accessEvents = (observedItem.accessLog()?.events ?? []).suffix(2).map {
                    "\(Int($0.numberOfBytesTransferred)) bytes, \($0.numberOfStalls) stalls, \($0.numberOfMediaRequests) requests"
                }.joined(separator: "; ")
                Task { @MainActor [weak self] in
                    guard let self, self.playerItem === observedItem else { return }
                    AppLogger.videoWindow.error("Native player item failed for \(self.loadedURL?.loggableDescription ?? "?"): \(message) [\(code, privacy: .public)]")
                    AppLogger.videoWindow.error("Native player item log: errors [\(errorEvents.isEmpty ? "none" : errorEvents, privacy: .public)], access [\(accessEvents.isEmpty ? "none" : accessEvents, privacy: .public)]")
                    self.onPlaybackError?()
                }
            }

            // The periodic time observer only fires while the timeline is
            // advancing, so it can't report a pause/stall (time stops). Observe
            // timeControlStatus directly so windowModel.isPaused stays truthful
            // through every transition — without this the play/pause button
            // desyncs (shows "pause" over a frozen frame) and needs two taps.
            timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] observed, _ in
                let status = observed.timeControlStatus
                Task { @MainActor [weak self] in
                    guard let self, self.player === observed else { return }
                    self.needsPictureRedraw = true
                    self.reportPlaybackState()
                    if status == .playing {
                        self.involuntaryResumeCount = 0
                    } else if status == .paused, self.intendsToPlay, self.isRoomActive, self.resumesAfterInterruptions {
                        self.resumeAfterInvoluntaryPause()
                    } else if status == .paused, !self.resumesAfterInterruptions, !self.analysisBuffering,
                              observed.timeControlStatus == .paused {
                        // Still paused, and not by a hold: see the same check
                        // in RAVEMedia's Pseudo3DStereoEngine.
                        if self.intendsToPlay { self.logSystemPause() }
                        self.intendsToPlay = false
                    }
                }
            }

            timeObserver = player.addPeriodicTimeObserver(
                forInterval: CMTime(value: 1, timescale: 10),
                queue: .main
            ) { [weak self, weak player] time in
                MainActor.assumeIsolated {
                    guard let self, let player, self.player === player else { return }
                    self.handleTimeUpdate(time.seconds)
                }
            }

            if renderer.device.currentAllocatedSize >= 0, isRoomActive, !startPaused {
                play()
            }
        }

        private var analysisBuffering = false
        func setAnalysisBuffering(_ held: Bool) {
            analysisBuffering = held
            if held { player?.pause() }
            else if intendsToPlay, isRoomActive { player?.play() }
            reportPlaybackState()
        }

        /// A pause nobody asked for, taken as the user's (this window doesn't
        /// resume after interruptions). It used to leave no trace, so what the
        /// system did around it is logged: the player's own view of why, the
        /// audio session and every scene's activation (a pause on leaving a
        /// room with other windows open, 2026-11-19).
        /// What the audio session did around a pause the system caused: an interruption (and who began it) or a
        /// route change. Logged as it happens, since the pause line alone only shows the state afterwards.
        private func observeAudioSessionForLogs() {
            #if os(visionOS) || os(iOS) || os(tvOS)
            guard audioSessionObservers.isEmpty else { return }
            let center = NotificationCenter.default
            audioSessionObservers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { note in
                let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) ?? 99
                let reason = (note.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt).map(String.init) ?? "none"
                let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(String.init) ?? "none"
                AppLogger.videoWindow.info("Audio session interruption: type \(type == 1 ? "began" : type == 0 ? "ended" : "?", privacy: .public), reason \(reason, privacy: .public), options \(options, privacy: .public)")
            })
            audioSessionObservers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { note in
                let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) ?? 99
                AppLogger.videoWindow.info("Audio route change: reason \(reason, privacy: .public)")
            })
            audioSessionObservers.append(center.addObserver(forName: AVAudioSession.silenceSecondaryAudioHintNotification, object: nil, queue: .main) { note in
                let type = (note.userInfo?[AVAudioSessionSilenceSecondaryAudioHintTypeKey] as? UInt) ?? 99
                AppLogger.videoWindow.info("Audio session secondary-audio hint: \(type == 1 ? "begin silencing" : "end", privacy: .public)")
            })
            #endif
        }

        private func logSystemPause() {
            #if os(visionOS) || os(iOS) || os(tvOS)
            let session = AVAudioSession.sharedInstance()
            let route = session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.map {
                "\($0.activationState.logName)"
            }.joined(separator: ",")
            AppLogger.videoWindow.info(
                "System paused the native player: rate \(self.player?.rate ?? -1, privacy: .public), waiting reason \(self.player?.reasonForWaitingToPlay?.rawValue ?? "none", privacy: .public), roomActive \(self.isRoomActive, privacy: .public), other audio \(session.isOtherAudioPlaying, privacy: .public), route [\(route, privacy: .public)], scene states [\(scenes, privacy: .public)]"
            )
            #else
            AppLogger.videoWindow.info("System paused the native player")
            #endif
        }

        func play() {
            isRoomActive = true
            intendsToPlay = true
            #if os(visionOS)
            if playbackModel != nil { AudioSessionConfig.activateVideoPlaybackAfterInterruption() }
            #endif
            if !analysisBuffering { player?.play() }
            reportPlaybackState()
        }

        func pause() {
            intendsToPlay = false
            player?.pause()
            reportPlaybackState()
        }

        /// The system paused a player we intend to keep running (a `pushWindow`
        /// transition does this without any scenePhase/room change). Resume,
        /// unless we're at the natural end of the item (the end observer loops
        /// that) or we've already retried too many times (avoid a tight loop if
        /// the system genuinely won't let it play).
        private func resumeAfterInvoluntaryPause() {
            guard !analysisBuffering, let player, let item = player.currentItem else { return }
            let duration = item.duration.seconds
            let current = player.currentTime().seconds
            if duration.isFinite, duration > 0, current >= duration - 0.25 { return }
            guard involuntaryResumeCount < Self.maxInvoluntaryResumes else {
                AppLogger.videoWindow.error("Native player kept pausing after \(Self.maxInvoluntaryResumes, privacy: .public) resumes — giving up")
                return
            }
            involuntaryResumeCount += 1
            AppLogger.videoWindow.info("Native involuntary pause — resuming (attempt \(self.involuntaryResumeCount, privacy: .public))")
            player.play()
        }

        func seek(to seconds: Double, resumingYouTube: Bool = false) {
            let time = CMTime(seconds: seconds, preferredTimescale: 600)
            framePresenter?.reset()
            if resumingYouTube {
                // Watch history is already approximate. A sample-accurate HLS
                // seek can make AVFoundation decode extra frames before resuming.
                let tolerance = CMTime(seconds: 1, preferredTimescale: 600)
                let start = ContinuousClock.now
                guard let player else { return }
                player.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self, weak player] finished in
                    AppLogger.videoWindow.info("YouTube resume seek: \(finished ? "completed" : "interrupted", privacy: .public) in \(String(describing: start.duration(to: .now)), privacy: .public)")
                    Task { @MainActor [weak self, weak player] in
                        guard let self, let player, self.player === player else { return }
                        self.reportPlaybackState()
                    }
                }
                return
            }
            player?.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        }

        func setMuted(_ muted: Bool) {
            player?.isMuted = muted
            reportPlaybackState()
        }

        func setVolume(_ volume: Float) {
            startVolume = volume
            player?.volume = volume
        }

        /// Now if playing, and from every later `play()` (the default rate);
        /// the item's time-pitch keeps the voice at its pitch.
        /// Speed changes the frame rate: a 60 fps video at 2× shows all 120
        /// frames a second, so the view draws faster and the display is asked
        /// for the rate (`PlaybackFrameRate`).
        func setSpeed(_ speed: Float) {
            let changed = self.speed != speed
            self.speed = speed
            if changed {
                updateDrawRate()
                if dynamicRange != .unknown { updateDisplayCriteria() }
            }
            guard let player else { return }
            player.defaultRate = speed
            if player.rate != 0 { player.rate = speed }
        }

        /// The view draws 60 times a second (with Smooth Motion's doubled
        /// frames 96, or 120 for a doubled 50-60 fps picture once the display
        /// criteria know its rate), and that many times more at a faster
        /// speed, up to 120.
        /// On visionOS the display runs at the rate the criteria state (24 fps
        /// → 96 Hz), so the view ticks every refresh and shows each frame on
        /// the first one after it's due: 60 ticks on 96 Hz would show 24 fps
        /// frames unevenly. A tick with no new frame costs nothing (`draw`).
        private func updateDrawRate() {
            #if os(visionOS)
            let plain = PlaybackFrameRate.maximum
            #else
            let plain = PlaybackFrameRate.normalDrawRate
            #endif
            let base = doublesFrames ? doubledDrawRate : plain
            mtkView?.preferredFramesPerSecond = Int(PlaybackFrameRate.drawRate(base: base, speed: Double(speed)).rounded())
        }

        /// The speed the display criteria follow: on tvOS the TV would switch
        /// mode (and blank) at every speed change, so there it stays the film's.
        private var criteriaSpeed: Double {
            #if os(visionOS)
            Double(speed)
            #else
            1
            #endif
        }

        func setLoopBounds(a: Double?, b: Double?) {
            loopA = a
            loopB = b
        }

        /// The cinema draws the player with RealityKit's `VideoPlayerComponent`
        /// while this view sits hidden, so the frame outputs come off the item
        /// (as for the system layer) and go back when the picture returns.
        /// Left on, they kept a BGRA conversion running for a picture nobody
        /// sees. A VP9 WebM (remuxed, decoded by the supplemental VP9 decoder)
        /// showed in the HUD as a small scrambled square in the picture's
        /// top-left corner (device, 2026-11-18). The stream, its geometry and
        /// the component drawing it are fine on macOS, with or without a BGRA
        /// output, so the suspect is the device's VP9 decoder writing the
        /// format our output asked for into the buffers the component draws;
        /// not yet confirmed on a device. `logLentDecoderOutput` records what
        /// the decoder gives with no output asking.
        func setPictureLent(_ lent: Bool) {
            guard pictureLent != lent else { return }
            pictureLent = lent
            if lent {
                removeOutputs()
                rebuildFramePresenter()
                AppLogger.videoWindow.info("Native player: picture lent to the cinema, frame output off")
                logLentDecoderOutput()
            } else {
                if !usesSystemLayer {
                    useOutput(pixelFormat: outputPixelFormat)
                    rebuildFramePresenter()
                }
                needsPictureRedraw = true
                AppLogger.videoWindow.info("Native player: picture back in the window, frame output on")
            }
        }

        /// Once per item lent to the cinema: the format the decoder itself
        /// gives (an output asking for nothing), which is what the cinema's
        /// `VideoPlayerComponent` draws, next to the track's codec. For the
        /// HUD and Big Screen's picture bugs, which only a device shows.
        private func logLentDecoderOutput() {
            guard let item = playerItem, loggedLentItem !== item else { return }
            loggedLentItem = item
            let probe = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
            item.add(probe)
            Task { @MainActor [weak item] in
                defer { item?.remove(probe) }
                var codec = "-"
                if let track = item?.tracks.first(where: { $0.assetTrack?.mediaType == .video })?.assetTrack,
                   let description = try? await track.load(.formatDescriptions).first {
                    codec = Self.fourCC(CMFormatDescriptionGetMediaSubType(description))
                }
                for _ in 0..<100 {
                    guard let item, item.outputs.contains(probe) else { return }
                    let time = probe.itemTime(forHostTime: CACurrentMediaTime())
                    if probe.hasNewPixelBuffer(forItemTime: time),
                       let buffer = probe.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
                        let planes = CVPixelBufferGetPlaneCount(buffer)
                        let rowBytes = planes > 0 ? CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) : CVPixelBufferGetBytesPerRow(buffer)
                        AppLogger.videoWindow.info(
                            "Native player: lent picture, codec \(codec, privacy: .public), decoder output \(Self.fourCC(CVPixelBufferGetPixelFormatType(buffer)), privacy: .public) \(CVPixelBufferGetWidth(buffer), privacy: .public)x\(CVPixelBufferGetHeight(buffer), privacy: .public), \(planes, privacy: .public) planes, \(rowBytes, privacy: .public) bytes per row, IOSurface \(CVPixelBufferGetIOSurface(buffer) != nil, privacy: .public), presentation \(Int(item.presentationSize.width), privacy: .public)x\(Int(item.presentationSize.height), privacy: .public)"
                        )
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(30))
                }
                AppLogger.videoWindow.info("Native player: lent picture, codec \(codec, privacy: .public), no decoder frame in 3 s (paused?)")
            }
        }

        private static func fourCC(_ code: FourCharCode) -> String {
            let bytes = [24, 16, 8, 0].map { UInt8((code >> UInt32($0)) & 0xFF) }
            return bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) ? String(decoding: bytes, as: UTF8.self) : String(code)
        }

        func setRoomActive(_ active: Bool) {
            guard isRoomActive != active else { return }
            isRoomActive = active
            needsPictureRedraw = true
            if active {
                // Restore the state from when the room deactivated — a video
                // the user manually paused must stay paused (focus flaps from
                // other media / Mac Virtual Display would otherwise unpause
                // it), while wall-snapped windows that were playing keep the
                // auto-resume-on-room-entry behavior.
                if resumesAfterInterruptions, wasPlayingBeforeRoomExit { play() }
            } else {
                // `!= .paused` (not `== .playing`): a just-opened player is
                // still .waitingToPlayAtSpecifiedRate while buffering, and the
                // transient inactive flap at window open would otherwise
                // capture it as "paused" and kill autoplay for good.
                wasPlayingBeforeRoomExit = analysisBuffering ? intendsToPlay : player?.timeControlStatus != .paused
                pause()
            }
        }

        /// The window's scene was disconnected, so SwiftUI will never dismantle
        /// this view: stop the display link first (an unpaused MTKView keeps
        /// calling `draw(in:)` at the drawn rate for a window nobody sees),
        /// then release everything `cleanup()` does.
        func releaseForDisconnectedScene() {
            mtkView?.isPaused = true
            mtkView?.delegate = nil
            host?.metalView.isPaused = true
            host?.metalView.delegate = nil
            cleanup()
        }

        func cleanup(ifAttachedTo oldHost: NativeVideoHostView) {
            // The old representable may dismantle after this coordinator has
            // already moved to the destination scene.
            guard host === oldHost else { return }
            cleanup()
        }

        func cleanup() {
            if handoffPending {
                mtkView?.isPaused = true
                mtkView?.delegate = nil
                return
            }
            #if os(iOS) || os(macOS)
            pictureInPicture.stop()
            pictureInPicture.onChange(false, false)
            pictureInPicture.onChange = { _, _ in }
            #endif
            cleanupPlayer()
            if let playbackModel, playbackModel.nativeCoordinatorForHandoff === self {
                playbackModel.nativeCoordinatorForHandoff = nil
            }
            host = nil
            intermediate = nil
            textureCache = nil
            renderer = nil
            mtkView = nil
            onVideoSizeKnown = nil
            onFrameRateKnown = nil
            onFrameRangeKnown = nil
            onPlaybackUpdate = nil
            onPlaybackError = nil
        }

        /// The picture's frame rate: the video track's own where the asset has
        /// one (a file), else what the player measures of the variant playing
        /// (HLS has no asset track), read at normal speed only, where that is
        /// the content's rate. Polled, since an adaptive stream can change
        /// variant, and reported on a change.
        private func measureFrameRate(of item: AVPlayerItem, player: AVPlayer) {
            frameRateTask?.cancel()
            frameRateTask = Task { @MainActor [weak self, weak item, weak player] in
                if let self, let item, self.playerItem === item, let rate = self.remuxFrameRate {
                    self.onFrameRateKnown?(rate)
                    return
                }
                var reported: Double?
                // A measured rate counts once two readings in a row snap to
                // the same standard rate: one reading as Smooth Motion came
                // on measured a 60 fps stream as ~50 and set the display to
                // 100 Hz, where its frames judder (device, 2026-11-08).
                var agreeing: (snapped: Double, count: Int)?
                while !Task.isCancelled {
                    guard let self, let item, let player, self.playerItem === item else { return }
                    var rate: Double = 0
                    var measured = false
                    if let track = item.tracks.first(where: { $0.assetTrack?.mediaType == .video }) {
                        if let assetTrack = track.assetTrack,
                           let nominal = try? await assetTrack.load(.nominalFrameRate), nominal > 0 {
                            rate = Double(nominal)
                        } else if player.rate == 1, player.timeControlStatus == .playing {
                            rate = Double(track.currentVideoFrameRate)
                            measured = true
                        }
                    }
                    if rate > 0, measured {
                        let snapped = PlaybackFrameRate.snapped(rate)
                        agreeing = agreeing?.snapped == snapped ? (snapped, agreeing!.count + 1) : (snapped, 1)
                        if agreeing!.count < 2 {
                            try? await Task.sleep(for: .seconds(1))
                            continue
                        }
                        // Reported as the standard rate it is: the raw
                        // reading wanders (60.0, 60.39, 60.70 for one 60 fps
                        // stream), and each new value changed the readout
                        // and redrew the whole control strip, a 50 ms stall
                        // every 2 s in the HUD (device, 2026-11-15).
                        rate = snapped
                    }
                    if rate > 0, rate != reported {
                        let changed = reported.map(PlaybackFrameRate.snapped) != PlaybackFrameRate.snapped(rate)
                        reported = rate
                        self.measuredFrameRate = rate
                        self.onFrameRateKnown?(rate)
                        // An HLS stream's first frame comes before the player
                        // has measured anything: the criteria said 24 Hz for
                        // a 23.976 fps episode. A stream that changes rate
                        // (another variant) states the new one.
                        if self.criteriaGuessedRate || changed { self.updateDisplayCriteria() }
                    }
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        }

        private func cleanupPlayer() {
            lastPixelBuffer = nil
            needsPictureRedraw = true
            intendsToPlay = false
            if let player { onPlayerReleased?(player) }
            if let timeObserver, let player {
                player.removeTimeObserver(timeObserver)
            }
            if let endObserver {
                NotificationCenter.default.removeObserver(endObserver)
            }
            if let failureObserver {
                NotificationCenter.default.removeObserver(failureObserver)
            }
            audioSessionObservers.forEach(NotificationCenter.default.removeObserver)
            audioSessionObservers = []
            frameRateTask?.cancel()
            frameRateTask = nil
            remuxFrameRate = nil
            measuredFrameRate = nil
            criteriaGuessedRate = false
            statusObservation?.invalidate()
            statusObservation = nil
            presentationSizeObservation?.invalidate()
            presentationSizeObservation = nil
            framePresenter = nil
            upscalingSource = nil
            upscalingGateOpen = nil
            criteriaTask?.cancel()
            criteriaTask = nil
            host?.systemView.playerLayer.player = nil
            #if os(iOS) || os(macOS)
            host?.pipView.playerLayer.player = nil
            #endif
            #if os(tvOS) || os(visionOS)
            host?.displayCriteria = nil
            #endif
            timeControlObservation?.invalidate()
            timeControlObservation = nil
            player?.pause()
            removeOutputs()
            looper?.disableLooping()
            looper = nil
            loopObservations.forEach { $0.invalidate() }
            loopObservations = []
            preparedLoopCopies = []
            timeObserver = nil
            endObserver = nil
            failureObserver = nil
            player = nil
            playerItem = nil
            videoOutput = nil
            loadedURL = nil
            lastReportedSize = nil
            lastFrameSourceSize = nil
            if lastUpscaledSize != nil {
                lastUpscaledSize = nil
                onUpscaledSizeChanged?(nil)
            }
            loopA = nil
            loopB = nil
        }

        private func handleTimeUpdate(_ seconds: Double) {
            if let loopA, let loopB, seconds >= loopB - (1.0 / 60.0) {
                seek(to: loopA)
            }
            reportPlaybackState(currentTime: seconds)
        }

        private func reportPlaybackState(currentTime: Double? = nil) {
            guard let player else { return }
            let duration = player.currentItem?.duration.seconds ?? 0
            let ranges = player.currentItem?.loadedTimeRanges ?? []
            let buffered = ranges
                .map(\.timeRangeValue)
                .map { $0.start.seconds + $0.duration.seconds }
                .filter { $0.isFinite }
                .max() ?? 0
            onPlaybackUpdate?(
                PlaybackState(
                    currentTime: currentTime ?? player.currentTime().seconds,
                    duration: duration.isFinite ? duration : 0,
                    paused: analysisBuffering ? !intendsToPlay : player.timeControlStatus == .paused,
                    muted: player.listenerIsMuted,
                    buffered: buffered,
                    waiting: !analysisBuffering && player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                )
            )
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            needsPictureRedraw = true
            intermediate = nil
            // A cleared frame at the new size keeps the hit region whole
            // (see showSystemLayer); the drawable has the size next turn.
            if usesSystemLayer {
                Task { @MainActor [weak self, weak view] in
                    guard let self, let view, self.usesSystemLayer, let renderer = self.renderer else { return }
                    view.presentClearedFrame(commandQueue: renderer.commandQueue)
                }
            }
        }

        // Keep the last decoded picture available when the compositor needs
        // a new drawable after suspension, before decoding resumes.
        private var lastPixelBuffer: CVPixelBuffer?
        private var needsPictureRedraw = true
        /// AI HDR is still ramping in: draw again next tick.
        private var needsRampRedraw = false

        func draw(in view: MTKView) {
            // A new frame first: the view ticks at up to 120 Hz, and a tick
            // with nothing new (between frames, paused) must cost nothing.
            // Taking the drawable first made every idle window ask the
            // compositor for one each tick.
            guard let renderer, let output = videoOutput, let textureCache else { return }

            var newFrame = false
            if let framePresenter {
                if let frame = framePresenter.frame(forHostTime: CACurrentMediaTime()) {
                    lastPixelBuffer = frame.pixelBuffer
                    lastFrameSourceSize = frame.sourceSize
                    lastFrameSeconds = frame.itemTime.seconds
                    needsPictureRedraw = true
                    newFrame = true
                }
            } else {
                let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
                var shownTime = CMTime.invalid
                if output.hasNewPixelBuffer(forItemTime: itemTime),
                   let buffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: &shownTime) {
                    lastPixelBuffer = buffer
                    lastFrameSourceSize = nil
                    lastFrameSeconds = shownTime.isValid ? shownTime.seconds : itemTime.seconds
                    needsPictureRedraw = true
                    newFrame = true
                }
            }
#if HYPNOS_YOUTUBE
            if newFrame, flashbackModel?.youTubeID != nil, let pixelBuffer = lastPixelBuffer {
                let frameTime = player?.currentTime().seconds ?? 0
                if frameTime.isFinite, frameTime < lastFlashbackCaptureTime - 0.01 {
                    flashbackFrames.removeAll(keepingCapacity: true)
                    lastFlashbackCaptureTime = -Double.infinity
                }
                if frameTime.isFinite, frameTime - lastFlashbackCaptureTime >= 1.0 / 65.0,
                   let fingerprint = YouTubeFlashback.fingerprint(pixelBuffer, time: frameTime) {
                    flashbackFrames.append(fingerprint)
                    let cutoff = frameTime - YouTubeFlashback.window
                    if let first = flashbackFrames.firstIndex(where: { $0.time >= cutoff }), first > 0 {
                        flashbackFrames.removeFirst(first)
                    } else if flashbackFrames.last?.time ?? frameTime < cutoff {
                        flashbackFrames.removeAll(keepingCapacity: true)
                    }
                    lastFlashbackCaptureTime = frameTime
                }
            }
#endif
            guard needsPictureRedraw, let pixelBuffer = lastPixelBuffer else { return }
            if dynamicRange == .unknown {
                noteDynamicRange(of: pixelBuffer)
                if usesSystemLayer {
                    reportSizeIfNeeded(pixelBuffer)
                    return
                }
            }
            // The frame that identifies HDR came from the initial BGRA output.
            // Wait for the half-float output before drawing to the HDR layer.
            guard CVPixelBufferGetPixelFormatType(pixelBuffer) == outputPixelFormat,
                  let drawable = view.currentDrawable,
                  drawable.texture.pixelFormat == view.colorPixelFormat,
                  let finalPassDesc = view.currentRenderPassDescriptor,
                  let commandBuffer = renderer.commandQueue.makeCommandBuffer() else { return }
            guard let sourceTexture = makeTexture(from: pixelBuffer, cache: textureCache) else {
                return
            }
            reportSizeIfNeeded(pixelBuffer)
            updateUpscalingGate(drawableWidth: drawable.texture.width, drawableHeight: drawable.texture.height)
            if newFrame, appliesDolbyVisionScenes { noteDolbyVisionScene(of: pixelBuffer) }

            let sharpen = Float(visualAdjustments.clampedSharpenAmount)
            let useRCAS = sharpen > 0.001
            let drawableW = drawable.texture.width
            let drawableH = drawable.texture.height
            var pass2InputTexture: MTLTexture = sourceTexture

            if useRCAS {
                let interW = min(max(sourceTexture.width, drawableW), drawableW * 2)
                let interH = min(max(sourceTexture.height, drawableH), drawableH * 2)
                if let intermediateTex = ensureIntermediate(
                    device: renderer.device,
                    width: interW,
                    height: interH,
                    pixelFormat: view.colorPixelFormat
                ) {
                    let pass1Desc = MTLRenderPassDescriptor()
                    pass1Desc.colorAttachments[0].texture = intermediateTex
                    pass1Desc.colorAttachments[0].loadAction = .clear
                    pass1Desc.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
                    pass1Desc.colorAttachments[0].storeAction = .store

                    if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass1Desc) {
                        encoder.setRenderPipelineState(view.colorPixelFormat == .rgba16Float ? renderer.rcasPipelineState16 : renderer.rcasPipelineState)
                        encoder.setFragmentTexture(sourceTexture, index: 0)
                        var uniforms = VideoRCASUniforms(brightness: 0, contrast: 1, saturation: 1, sharpen: sharpen)
                        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<VideoRCASUniforms>.size, index: 0)
                        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
                        encoder.endEncoding()
                        pass2InputTexture = intermediateTex
                    }
                }
            }

            // AI HDR: the frame's grid, its mean gain held to the cap and the
            // ramp, worked out on the GPU before the final pass applies them.
            var gainSlot: GainGridPass.Slot?
            if appliesAIHDR, view.colorPixelFormat == .rgba16Float, let aiHDR, let gainPass {
                // Interpolation backs off before HDR updates do.
                let steppedDown = (framePresenter?.source as? InterpolatingFrameSource)?.isBackedOff ?? false
                let frame = aiHDR.grid(at: lastFrameSeconds, steppedDown: steppedDown)
                gainSlot = gainPass.encodeMean(of: sourceTexture, grid: frame.grid, cap: aiHDR.cap,
                                               strength: frame.strength, into: commandBuffer)
                // Until the ramp is done the next tick redraws, paused or not.
                if frame.strength < 1 { needsRampRedraw = true }
            }

            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: finalPassDesc) else {
                return
            }

            let didSupersample = pass2InputTexture.width > drawableW || pass2InputTexture.height > drawableH
            if let gainSlot, let aiHDRPipeline = renderer.aiHDRPipelineState16 {
                encoder.setRenderPipelineState(aiHDRPipeline)
                encoder.setFragmentTexture(gainSlot.grid, index: 1)
                encoder.setFragmentBuffer(gainSlot.result, offset: 0, index: 1)
            } else {
                encoder.setRenderPipelineState(view.colorPixelFormat == .rgba16Float ? renderer.pipelineState16 : renderer.pipelineState)
            }
            encoder.setFragmentTexture(pass2InputTexture, index: 0)
            var uniforms = VideoAAUniforms(
                brightness: Float(visualAdjustments.brightness),
                contrast: Float(visualAdjustments.contrast),
                saturation: Float(visualAdjustments.saturation),
                applyResolve: didSupersample ? 1.0 : 0.0
            )
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<VideoAAUniforms>.size, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
            encoder.endEncoding()

            needsPictureRedraw = needsRampRedraw
            needsRampRedraw = false
            commandBuffer.present(drawable)
            commandBuffer.commit()
            if newFrame { CVMetalTextureCacheFlush(textureCache, 0) }
        }

        private func makeTexture(from pixelBuffer: CVPixelBuffer, cache: CVMetalTextureCache) -> MTLTexture? {
            let width = CVPixelBufferGetWidth(pixelBuffer)
            let height = CVPixelBufferGetHeight(pixelBuffer)
            var cvTexture: CVMetalTexture?
            let isHalf = CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_64RGBAHalf
            let status = CVMetalTextureCacheCreateTextureFromImage(
                nil,
                cache,
                pixelBuffer,
                nil,
                isHalf ? .rgba16Float : .bgra8Unorm,
                width,
                height,
                0,
                &cvTexture
            )
            guard status == kCVReturnSuccess,
                  let cvTexture,
                  let texture = CVMetalTextureGetTexture(cvTexture) else {
                return nil
            }
            return texture
        }

        // MARK: HDR

        private var adjustmentsAreNeutral: Bool {
            visualAdjustments.brightness == 0 && visualAdjustments.contrast == 1
                && visualAdjustments.saturation == 1 && visualAdjustments.clampedSharpenAmount <= 0.001
        }

        /// The picture goes to the system's video layer only for Dolby Vision
        /// profile 5, whose RPU only the system applies (purple and green
        /// without it). Everything else HDR draws through Metal's EDR layer,
        /// tone-mapped with the picture's own static metadata: HDR10 and HLG,
        /// and Dolby Vision 8.x as its HDR10 (8.1) or HLG (8.4) base layer.
        /// On the headset `AVPlayerLayer` showed HDR10 darker and flatter,
        /// reading as SDR beside the same episode in AI 3D and through Metal
        /// (user, 2026-11-04; the film player's A/B found the same of every
        /// Core Animation video layer), and applying an 8.1 RPU it blew a
        /// bright scene out (a Netflix 8.1 episode, most of the frame at
        /// 150-260 nits), where the base layer through Metal and AI 3D looked
        /// right (user, 2026-11-05). In the sideload edition each 8.x scene's
        /// RPU range then becomes the layer's metadata (`DolbyVisionScenes`).
        private var wantsSystemLayer: Bool {
            #if os(iOS)
            if dynamicRange.isHDR && needsSystemRenderer { return true }
            return adjustmentsAreNeutral && !wantsSmoothMotion && !upscalesPicture && !appliesAIHDR
            #else
            dynamicRange.isHDR && needsSystemRenderer
            #endif
        }

        /// Smooth Motion is asked for and can run here (visionOS and iOS).
        private var wantsSmoothMotion: Bool {
            #if os(visionOS) || os(iOS)
            interpolatesFrames
            #else
            false
            #endif
        }

        /// The first frame says what the picture is. AVFoundation hands PQ
        /// and HLG frames over still encoded (PQ code values in BGRA), which
        /// an SDR drawable showed washed out and dim.
        private func noteDynamicRange(of pixelBuffer: CVPixelBuffer) {
            let transfer = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey, nil) as? String
            if transfer == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String) {
                dynamicRange = .pq
            } else if transfer == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String) {
                dynamicRange = .hlg
            } else {
                dynamicRange = .sdr
            }
            // Profile 5 carries an RPU and no colour primaries (its IPT-PQ-c2
            // picture has none to state); 8.1 states BT.2020.
            hasRPU = CVBufferCopyAttachment(pixelBuffer, "DolbyVisionRPUData" as CFString, nil) != nil
            masteringDisplay = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferMasteringDisplayColorVolumeKey, nil) as? Data
            contentLightLevel = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferContentLightLevelInfoKey, nil) as? Data
            let hasPrimaries = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey, nil) != nil
            needsSystemRenderer = hasRPU && !hasPrimaries
            // The system layer applies an RPU (HDR and Dolby Vision show
            // there); the Metal path (adjustments, Smooth Motion) does not.
            let range = VideoFrameRange(transferFunction: transfer, hasDolbyVisionRPU: rpuApplied(system: wantsSystemLayer))
            reportedRange = range
            onFrameRangeKnown?(range)
            var format: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescriptionOut: &format)
            firstFrameFormat = format
            if dynamicRange.isHDR {
                AppLogger.videoWindow.info(
                    "Native player: \(self.dynamicRange == .pq ? "PQ" : "HLG", privacy: .public) picture\(self.needsSystemRenderer ? " (Dolby Vision profile 5)" : "", privacy: .public)"
                )
            }
            updatePresentation()
            rebuildFramePresenter()
            updateDisplayCriteria()
        }

        /// HDR draws through Metal (half-float frames into an EDR layer tagged
        /// PQ or HLG, `wantsSystemLayer`), Dolby Vision 8.x as its base layer.
        /// Only profile 5 plays through the system's video layer, which
        /// applies its RPU, and never leaves it.
        private func updatePresentation() {
            guard host != nil, player != nil, dynamicRange != .unknown else { return }
            let system = wantsSystemLayer
            onFrameRangeKnown.map { report in
                if let range = reportedRange, range.hasDolbyVisionRPU != rpuApplied(system: system) {
                    var updated = range
                    updated.hasDolbyVisionRPU = rpuApplied(system: system)
                    reportedRange = updated
                    report(updated)
                }
            }
            if !system { configureMetalView(for: dynamicRange) }
            let changedLayer = system != usesSystemLayer
            if changedLayer {
                usesSystemLayer = system
                showSystemLayer(system)
            }
            if system {
                // Nothing pulls frames while the system layer shows; an
                // attached output would still convert every one.
                guard changedLayer else { return }
                removeOutputs()
            } else {
                let format = dynamicRange.isHDR ? kCVPixelFormatType_64RGBAHalf : kCVPixelFormatType_32BGRA
                guard changedLayer || format != outputPixelFormat else { return }
                if pictureLent { outputPixelFormat = format } else { useOutput(pixelFormat: format) }
            }
            rebuildFramePresenter()
        }

        /// The Metal view stays in the window under the system layer, with
        /// one cleared frame. visionOS hit-tests what reaches the render
        /// server, and a video layer doesn't count: with the Metal view
        /// hidden, a tap on an HDR picture went through the window to the
        /// one behind it (device, 2026-10-25). A presented, all-zero drawable
        /// counts and draws nothing (LambdaVision's mouse catcher found the
        /// same).
        private func showSystemLayer(_ show: Bool) {
            guard let host else { return }
            #if os(iOS)
            // Reuse `pipView` (which already holds `player` for PiP) as the
            // single visible AVPlayerLayer and hide/pause Metal for zero-copy
            // playback without a duplicate layer.
            host.systemView.playerLayer.player = nil
            host.systemView.isHidden = true
            host.metalView.isHidden = show
            host.metalView.isPaused = show
            #else
            host.systemView.playerLayer.player = show ? player : nil
            host.systemView.isHidden = !show
            host.metalView.isPaused = show
            if show, let renderer { host.metalView.presentClearedFrame(commandQueue: renderer.commandQueue) }
            #endif
        }

        private var aiHDRLayerConfigured = false

        /// The drawable and the layer's colour space for the picture Metal
        /// draws: plain BGRA for SDR, half float in an EDR layer for HDR.
        private func configureMetalView(for range: NativeVideoDynamicRange) {
            guard let view = mtkView, let layer = view.layer as? CAMetalLayer else { return }
            if appliesAIHDR {
                configureForAIHDR(view, layer)
                return
            }
            aiHDRLayerConfigured = false
            let format: MTLPixelFormat = range.isHDR ? .rgba16Float : .bgra8Unorm
            if view.colorPixelFormat != format {
                view.colorPixelFormat = format
                intermediate = nil
            }
            switch range {
            case .pq: layer.colorspace = CGColorSpace(name: CGColorSpace.itur_2100_PQ)
            case .hlg: layer.colorspace = CGColorSpace(name: CGColorSpace.itur_2100_HLG)
            case .sdr, .unknown: layer.colorspace = nil
            }
            // tvOS has no EDR switch; the TV's own mode (display criteria)
            // carries HDR there.
            #if !os(tvOS)
            layer.wantsExtendedDynamicRangeContent = range.isHDR
            // Without metadata an EDR layer isn't tone-mapped at all: what is
            // above the display's headroom clips (CAMetalLayer.h), so an HDR10
            // film's highlights were cut off here where the system's video
            // layer rolled them off. With the film's own mastering display and
            // light levels the system tone-maps the layer as it does a video.
            switch range {
            case .pq: layer.edrMetadata = pqMetadata()
            case .hlg: layer.edrMetadata = CAEDRMetadata.hlg
            case .sdr, .unknown: layer.edrMetadata = nil
            }
            #endif
            #if os(macOS) || os(iOS)
            // macOS and iOS 26 tone-map a layer to SDR unless it asks for more.
            layer.preferredDynamicRange = range.isHDR ? .high : .standard
            #endif
        }

        /// AI HDR: an SDR picture drawn as extended linear BT.709 half floats
        /// (1.0 = SDR white) into an EDR layer, its highlights past 1.0 up to
        /// the cap the gain pass holds the frame's average to.
        private func configureForAIHDR(_ view: MTKView, _ layer: CAMetalLayer) {
            if view.colorPixelFormat != .rgba16Float {
                view.colorPixelFormat = .rgba16Float
                intermediate = nil
            }
            layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
            #if !os(tvOS)
            layer.wantsExtendedDynamicRangeContent = true
            layer.edrMetadata = nil
            #endif
            RAVEHDRLayer.allowHDR(on: layer)
            if !aiHDRLayerConfigured {
                aiHDRLayerConfigured = true
                AppLogger.videoWindow.info("Native player: AI HDR on (an SDR picture through a worker's gain grids)")
            }
        }

        #if !os(tvOS)
        /// HDR10's static metadata, or the Dolby Vision scene's range when one
        /// applies: the system then maps this scene, not the whole master.
        private func pqMetadata() -> CAEDRMetadata {
            if let scene = dolbyVisionScene, let maxNits = scene.maxNits {
                // A scene darker than paper white is still mapped as one that
                // reaches it, so the curve never lifts it.
                return CAEDRMetadata.hdr10(minLuminance: Float(max(scene.minNits ?? 0, 0.0001)),
                                           maxLuminance: Float(min(max(maxNits, 100), 10000)),
                                           opticalOutputScale: 100)
            }
            return CAEDRMetadata.hdr10(displayInfo: masteringDisplay, contentInfo: contentLightLevel,
                                       opticalOutputScale: 100)
        }
        #endif

        // MARK: Dolby Vision scenes (sideload edition)

        /// Metal draws a Dolby Vision 8.x picture (PQ base layer) and the
        /// build can read its RPUs: each scene's L1 range goes to the layer.
        private var appliesDolbyVisionScenes: Bool {
            hasRPU && !needsSystemRenderer && dynamicRange == .pq && !usesSystemLayer && DolbyVisionScenes.isAvailable
        }

        /// The RPU is applied: by the system's layer, or as scene metadata.
        private func rpuApplied(system: Bool) -> Bool {
            hasRPU && (system || (!needsSystemRenderer && dynamicRange == .pq && DolbyVisionScenes.isAvailable))
        }

        /// Reads a new frame's RPU and, at a new scene, hands its range to the
        /// layer. Interpolated frames carry none and keep the scene.
        private func noteDolbyVisionScene(of pixelBuffer: CVPixelBuffer) {
            guard let scene = DolbyVisionScenes.read(pixelBuffer), scene.maxNits != nil,
                  !scene.sameRange(as: dolbyVisionScene) else { return }
            dolbyVisionScene = scene
            #if !os(tvOS)
            (mtkView?.layer as? CAMetalLayer)?.edrMetadata = pqMetadata()
            #endif
            let seconds = player?.currentTime().seconds ?? 0
            DolbyVisionSceneLog.note(scene, at: seconds, applied: true)
            AppLogger.videoWindow.info(
                "Dolby Vision scene at \(seconds, format: .fixed(precision: 2), privacy: .public) s: L1 \(scene.minNits ?? 0, format: .fixed(precision: 3), privacy: .public)/\(scene.averageNits ?? 0, format: .fixed(precision: 1), privacy: .public)/\(scene.maxNits ?? 0, format: .fixed(precision: 1), privacy: .public) nits, CM \(scene.contentMappingVersion, privacy: .public), \(scene.l2Trims + scene.l8Trims, privacy: .public) trims, reshaping \(scene.identityReshaping ? "identity" : "not identity", privacy: .public)"
            )
        }

        /// Swaps the frame output for one in another pixel format (on every
        /// copy of a looping item).
        private func useOutput(pixelFormat: OSType) {
            guard let playerItem else { return }
            attachOutputs(to: looper?.loopingPlayerItems ?? [playerItem], pixelFormat: pixelFormat)
        }

        /// Gives each of `items` a frame output in `pixelFormat`, replacing
        /// any it had; the current item's becomes `videoOutput`.
        private func attachOutputs(to items: [AVPlayerItem], pixelFormat: OSType) {
            removeOutputs()
            for item in items {
                let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
                    kCVPixelBufferMetalCompatibilityKey as String: true
                ])
                item.add(output)
                loopOutputs[ObjectIdentifier(item)] = output
                if item === playerItem { videoOutput = output }
            }
            outputPixelFormat = pixelFormat
        }

        /// Gives each copy the looper has made its spatial-audio policy, the
        /// equalizer, a failure watch and (unless the system layer shows) a
        /// frame output, before it plays.
        private func prepareLoopCopies() {
            guard let looper, let player else { return }
            for copy in looper.loopingPlayerItems where !preparedLoopCopies.contains(ObjectIdentifier(copy)) {
                preparedLoopCopies.insert(ObjectIdentifier(copy))
                copy.applySpatialAudioPolicy(sceneIdentifier: spatialAudioSceneIdentifier)
                copy.preferredMaximumResolution = maximumResolution
                copy.attachAudioEQ(player: player) { [weak self, weak copy] result in
                    guard let self, let copy, self.playerItem === copy else { return }
                    self.onAudioEQResult?(result)
                }
                loopObservations.append(copy.observe(\.status, options: [.new]) { [weak self] observed, _ in
                    guard observed.status == .failed else { return }
                    let code = observed.error?.logCode ?? "-"
                    Task { @MainActor [weak self] in
                        guard let self, self.preparedLoopCopies.contains(ObjectIdentifier(observed)) else { return }
                        AppLogger.videoWindow.error("Native player loop item failed [\(code, privacy: .public)]")
                        self.onPlaybackError?()
                    }
                })
                if pullsFrames, loopOutputs[ObjectIdentifier(copy)] == nil {
                    let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                        kCVPixelBufferPixelFormatTypeKey as String: outputPixelFormat,
                        kCVPixelBufferMetalCompatibilityKey as String: true
                    ])
                    copy.add(output)
                    loopOutputs[ObjectIdentifier(copy)] = output
                }
            }
            followCurrentLoopCopy()
        }

        /// The frame output and item follow the copy that plays now.
        private func followCurrentLoopCopy() {
            guard looper != nil, let current = player?.currentItem else { return }
            let changedItem = current !== playerItem
            if changedItem { playerItem = current }
            let output = loopOutputs[ObjectIdentifier(current)]
            if output !== videoOutput {
                videoOutput = output
                if let loopSource, let output, framePresenter != nil, pullsFrames {
                    // The presenter and interpolator stay; they take the new
                    // pass as they take a seek.
                    loopSource.follow(AVPlayerFrameSource(output: output, item: current))
                } else if pullsFrames {
                    rebuildFramePresenter()
                }
            }
            if changedItem {
                // The template the looper copies never plays: measure the rate
                // on the first copy that does.
                if measuredFrameRate == nil, let player { measureFrameRate(of: current, player: player) }
                reportPlaybackState()
            }
        }

        /// Takes every frame output off its item.
        private func removeOutputs() {
            for item in looper?.loopingPlayerItems ?? [] {
                if let output = loopOutputs[ObjectIdentifier(item)] { item.remove(output) }
            }
            if let videoOutput, let playerItem, playerItem.outputs.contains(videoOutput) { playerItem.remove(videoOutput) }
            loopOutputs = [:]
            videoOutput = nil
        }

        // MARK: Smooth Motion

        /// Puts Vergence's interpolator between the frame output and the draw
        /// loop: a 24-30 or 50-60 fps picture plays at twice its rate, each
        /// in-between frame shown when it is due (`InterpolatedFramePresenter`),
        /// with the display asked for a matching refresh (48 fps on 96 Hz, 120
        /// on an M5 headset's 120 Hz). It sits before the adjustments and
        /// sharpening, which then apply to every frame alike.
        ///
        /// Two interpolators, by the picture's rate: VideoToolbox's for
        /// 24-30 fps, and for 50-60 fps the GPU one (`FlowMidFrameInterpolator`,
        /// ~5 ms a 1080p frame on an M5 headset),
        /// since VideoToolbox's 5-18 ms doesn't fit an in-between frame every
        /// 16.7 ms. A display without 120 Hz (an M2 headset tops out at 100)
        /// shows a doubled 60 fps picture as best it can.
        ///
        /// HDR too (since 2026-11-04): the picture leaves the system layer for
        /// half-float frames in an EDR layer (`wantsSystemLayer`), and an HDR
        /// pair goes through VideoToolbox's 8-bit interpolator with only its
        /// motion kept (Vergence's `HDRMidFrameComposer`), so the in-between
        /// frames don't band. A Dolby Vision profile 5 picture stays on the
        /// system layer and plays its own frames; an 8.x one shows its HDR10
        /// base layer while Smooth Motion is on.
        /// visionOS only: the motion sickness this is for is a headset's, and
        /// other displays (60/120 Hz) can't show 48 fps evenly. Nothing else
        /// uses the Neural Engine here, so it keeps up where AI 3D's depth
        /// model sharing it couldn't; the governor (`.flat` thresholds) still
        /// backs off if frames come late.
        ///
        /// **AI Upscaling** (every platform but tvOS) puts Vergence's
        /// `UpscalingFrameSource` under it: an 8-bit picture of 720p or less
        /// goes through VideoToolbox's low-latency super resolution up to
        /// 1080p before the interpolator, the adjustments and sharpening, one
        /// frame ahead of the presenter. It stops for the picture if it takes
        /// over 60% of a frame's time, and pauses while the window shows the
        /// picture no bigger than it decodes (`updateUpscalingGate`).
        private func rebuildFramePresenter() {
            #if !os(tvOS)
            let hadDoubling = doublesFrames
            let hadUpscaling = upscalingSource != nil
            framePresenter = nil
            upscalingSource = nil
            upscalingGateOpen = nil
            loopSource = nil
            if pullsFrames, FramePixelFormat.isSupported(outputPixelFormat),
               let videoOutput, let playerItem {
                var source: LookaheadFrameSource = AVPlayerFrameSource(output: videoOutput, item: playerItem)
                if looper != nil {
                    let loop = LoopCopyFrameSource(source)
                    loopSource = loop
                    source = loop
                }
                // Half-float (HDR) frames would band through its 8-bit 4:2:0.
                if upscalesPicture, outputPixelFormat == kCVPixelFormatType_32BGRA,
                   let upscaling = UpscalingFrameSource.wrappingIfSupported(source) as? UpscalingFrameSource {
                    upscalingSource = upscaling
                    source = upscaling
                }
                #if os(visionOS) || os(iOS)
                if interpolatesFrames {
                    source = InterpolatingFrameSource.wrappingIfSupported(
                        source, thresholds: .flat, engine: .automatic, sharedFields: sharedFields
                    )
                }
                #endif
                if source is InterpolatingFrameSource || source is UpscalingFrameSource {
                    framePresenter = InterpolatedFramePresenter(source: source)
                }
            }
            let doubling = doublesFrames
            let upscaling = upscalingSource != nil
            #if os(iOS)
            doubledDrawRate = PlaybackFrameRate.maximum
            #else
            doubledDrawRate = 96
            #endif
            updateDrawRate()
            onSmoothMotionChanged?(doubling)
            if hadUpscaling != upscaling {
                AppLogger.videoWindow.info("Native player: AI Upscaling \(upscaling ? "on" : "off", privacy: .public)")
            }
            if hadDoubling || doubling {
                AppLogger.videoWindow.info("Native player: Smooth Motion \(doubling ? "on" : "off", privacy: .public)")
                if dynamicRange != .unknown { updateDisplayCriteria() }
            }
            #endif
        }

        /// Smooth Motion is doubling: the presenter's source interpolates
        /// (it may also be there only to upscale).
        private var doublesFrames: Bool { framePresenter?.source is InterpolatingFrameSource }

        /// HDR states its format so the picture doesn't dim, and every picture
        /// on visionOS states the rate it shows (doubled by Smooth Motion,
        /// times the speed) so the display can show it evenly: left alone the
        /// window runs at 90 Hz, where 60 fps frames alternate between two
        /// refreshes and one (2026-11-08). On tvOS a rate switches the TV's
        /// mode, blanking it, so plain SDR at normal speed leaves it as it is.
        private func updateDisplayCriteria() {
            #if os(visionOS)
            applyDisplayCriteria()
            #elseif os(tvOS)
            if dynamicRange.isHDR || doublesFrames || criteriaSpeed != 1 {
                applyDisplayCriteria()
            } else {
                criteriaTask?.cancel()
                host?.displayCriteria = nil
            }
            #endif
        }

        private func applyDisplayCriteria() {
            #if os(tvOS) || os(visionOS)
            criteriaTask?.cancel()
            let item = playerItem
            let fallback = firstFrameFormat
            let nominalRemuxRate = remuxFrameRate
            criteriaTask = Task { @MainActor [weak self] in
                // The asset's own track says Dolby Vision (dvh1) where a
                // decoded frame can't; an HLS stream has none, so the frame.
                // The track's nominal rate first: what the player measures
                // (all HLS has) is the rate shown, which a speed multiplies.
                var format = fallback
                // The remux has one video rendition. Its declared cadence
                // is stable even when AVPlayer's measured rate fluctuates
                // around a stall (such as 23.976 vs. 24).
                var rate = nominalRemuxRate ?? 0
                if let playerTrack = item?.tracks.first(where: { $0.assetTrack?.mediaType == .video }) {
                    if let track = playerTrack.assetTrack {
                        if let described = try? await track.load(.formatDescriptions).first { format = described }
                        if rate <= 0, let nominal = try? await track.load(.nominalFrameRate), nominal > 0 {
                            rate = Double(nominal)
                        }
                    }
                }
                guard !Task.isCancelled, let self, self.playerItem === item, let format else { return }
                // A stream's rate only once `measureFrameRate` has it steady:
                // a single reading can be far off.
                if rate <= 0, let measured = self.measuredFrameRate { rate = measured }
                // Played at another speed before any steady reading: what the
                // player shows now, which the speed multiplies.
                if rate <= 0, let player = self.player, player.rate > 0, player.rate != 1,
                   let playerTrack = item?.tracks.first(where: { $0.assetTrack?.mediaType == .video }) {
                    rate = Double(playerTrack.currentVideoFrameRate) / Double(player.rate)
                }
                self.criteriaGuessedRate = rate <= 0
                let snapped = PlaybackFrameRate.snapped(rate > 0 ? rate : 24)
                let highest = (self.framePresenter?.source as? InterpolatingFrameSource)?.highestSourceFrameRate ?? 0
                let doubled = snapped < highest
                let shown = PlaybackFrameRate.shown(source: snapped, doubled: doubled, speed: self.criteriaSpeed)
                if self.doublesFrames {
                    let draw = doubled ? max(96, min(PlaybackFrameRate.maximum, snapped * 2)) : 96
                    if draw != self.doubledDrawRate {
                        self.doubledDrawRate = draw
                        self.updateDrawRate()
                    }
                }
                self.host?.displayCriteria = AVDisplayCriteria(refreshRate: Float(shown), formatDescription: format)
                AppLogger.videoWindow.info("Native player: display at \(shown, format: .fixed(precision: 3), privacy: .public) Hz")
            }
            #endif
        }

        /// The decoded size is the video's size (an upscaled frame carries
        /// it); the size shown, when bigger, goes to the readout.
        private func reportSizeIfNeeded(_ pixelBuffer: CVPixelBuffer) {
            let shown = CGSize(
                width: CVPixelBufferGetWidth(pixelBuffer),
                height: CVPixelBufferGetHeight(pixelBuffer)
            )
            let upscaled = lastFrameSourceSize != nil ? shown : nil
            if upscaled != lastUpscaledSize {
                lastUpscaledSize = upscaled
                onUpscaledSizeChanged?(upscaled)
            }
            let size = lastFrameSourceSize ?? shown
            guard size.width > 0, size.height > 0, lastReportedSize != size else { return }
            lastReportedSize = size
            onVideoSizeKnown?(size)
        }

        /// AI Upscaling only while the window shows the picture at least a
        /// quarter bigger than it decodes: smaller, the upscaled frame would
        /// only be scaled back down (an iPhone in portrait, a small window).
        private func updateUpscalingGate(drawableWidth: Int, drawableHeight: Int) {
            guard let upscalingSource, let decoded = lastReportedSize, decoded.width > 0 else { return }
            let open = Double(drawableWidth) > decoded.width * 1.25 || Double(drawableHeight) > decoded.height * 1.25
            guard open != upscalingGateOpen else { return }
            upscalingGateOpen = open
            upscalingSource.isEnabled = open
            AppLogger.videoWindow.info(
                "Native player: AI Upscaling \(open ? "on" : "paused", privacy: .public), drawable \(drawableWidth)×\(drawableHeight) for \(Int(decoded.width))×\(Int(decoded.height))"
            )
        }

        private func ensureIntermediate(
            device: MTLDevice,
            width: Int,
            height: Int,
            pixelFormat: MTLPixelFormat
        ) -> MTLTexture? {
            if let existing = intermediate,
               existing.width == width,
               existing.height == height,
               existing.pixelFormat == pixelFormat {
                return existing
            }
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: pixelFormat,
                width: width,
                height: height,
                mipmapped: false
            )
            desc.usage = [.shaderRead, .renderTarget]
            desc.storageMode = .private
            let texture = device.makeTexture(descriptor: desc)
            intermediate = texture
            return texture
        }
    }
}


#if os(visionOS) || os(iOS) || os(tvOS)
private extension UIScene.ActivationState {
    var logName: String {
        switch self {
        case .unattached: "unattached"
        case .foregroundActive: "active"
        case .foregroundInactive: "inactive"
        case .background: "background"
        @unknown default: "?"
        }
    }
}
#endif
