/*
 Hypnos - Video Window View

 Window view for video playback.
 Handles two modes:
 - Pushed (wasPushed=true): opened via pushWindow from gallery, dismiss returns to gallery.
   Shows full ornament with navigation, rating, share, adjustments, flip, pop-out.
 - Standalone (wasPushed=false): opened via openWindow as independent pop-out window.
   Shows same ornament as pushed, but without pop-out button (matching photo viewer pattern).

 All per-window state lives in `VideoWindowModel` (created with @State here, like
 PhotoWindowModel), so multiple video windows are fully independent.
 */

import DebugTrace
import RAVEMedia
import RAVEUI
import SwiftUI

struct VideoWindowView: View {
    let windowValue: VideoWindowValue
    @State private var windowModel: VideoWindowModel
    @Environment(AppModel.self) private var appModel
    @OpenWindowProxy private var openWindow
    @DismissWindowProxy private var dismissWindow
    #if os(visionOS)
    @Environment(\.raveIsPushedWindow) private var isPushedOverGallery
    @Environment(\.raveDetachFromStack) private var detachFromStack
    #endif
    @Environment(\.scenePhase) private var scenePhase
    /// THIS window's scene (used for aspect-ratio locking). Reading it from the
    /// environment avoids the multi-window bug of resizing an arbitrary
    /// foreground-active scene.
    @Environment(SceneDelegate.self) private var sceneDelegate: SceneDelegate?

    /// One-shot follow-up after an aspect-lock request: verifies what size the
    /// system actually granted and re-locks if it was clamped (tall videos).
    @State private var aspectRelockTask: Task<Void, Never>?
    /// The size the aspect lock last asked for (after any clamp), so a
    /// later re-fit can tell a window the app sized from one the person
    /// made bigger themselves.
    @State private var lockedWindowSize: CGSize?
    /// The tallest the chrome hung under the window has been (strip, gap,
    /// subtitle band, prompt), measured; starts at an estimate so the first
    /// lock already leaves room. Only grows: the strip hides while playing,
    /// and the window shouldn't grow back into the room it needs when shown.
    @State private var chromeBelowHeight: CGFloat = Self.estimatedChromeBelow

    /// Debounced mirror of the window's settled size into
    /// `RestoredWindowTracker`, so "save the current window arrangement" can read
    /// this window's live geometry. Debounced because a resize drag emits a
    /// geometry change per frame and each write hits UserDefaults.
    @State private var sizeWritebackTask: Task<Void, Never>?
    /// The window's width, in 20 pt steps (a resize drag reports every
    /// frame), for the control strip's width.
    @State private var windowWidth: CGFloat = 0
    /// Whether the Library resume seek has run (see `applyStartPositionIfNeeded`).
    @State private var appliedStartPosition = false

    /// True once a group-restored size has been consumed by the aspect lock.
    /// The lock runs again on every prev/next, and after the first video the
    /// window is at the user's live size — re-applying the saved box would undo
    /// any resize they've since made.
    @State private var didApplyRestoredSize = false

    /// Reserved space below the video so the bottom ornament (which floats at the
    /// window's bottom edge) doesn't overlap the video. The shared timeline,
    /// transport and feature rows have the same footprint in 2D and fake-3D.
    ///
    /// visionOS hangs the controls below the window instead, so the window is
    /// the picture alone. iOS and macOS draw them over the picture (the
    /// ornament shim is an edge overlay, and they auto-hide), so reserving
    /// room only pushed the picture up: a 16:9 episode on a landscape iPad sat
    /// against the top.
    private var ornamentBottomPadding: CGFloat {
        #if os(visionOS) || os(iOS) || os(macOS)
        return 0
        #else
        if windowModel.shouldUse3DMode { return 60 }
        return 160
        #endif
    }

    /// The control strip as wide as the window, within the strip's limits:
    /// no narrower than its essentials, no wider than RAVEUI's cap. visionOS
    /// only; iOS lays it over the foot of the screen at the screen's width.
    private var stripWidth: CGFloat? {
        #if os(visionOS)
        PlayerWindowChromeMetrics.stripWidth(forWindowWidth: windowWidth)
        #else
        nil
        #endif
    }

    // MARK: Vertical footprint (visionOS)
    //
    // On visionOS the window is the picture alone: the control strip, the
    // subtitle band and the prompt hang under it as an ornament, and the
    // system puts the window bar (grab handle, close) below all of that. So
    // what a person must reach is the picture's height *plus* the chrome
    // under it. Capping only the picture's longer side let a film taller
    // than 16:9 (4:3, 1.85:1, portrait) push the window bar out of reach,
    // leaving the window immovable and uncloseable outside the Windows tab.
    // The aspect lock therefore caps the picture so the whole footprint fits
    // a budget, in 2D and 3D alike (both renderers report through
    // `lockWindowToVideoAspectRatio`).

    /// The chrome's height before it has been measured: two-row strip, the
    /// stereo gap and a prompt.
    static let estimatedChromeBelow: CGFloat = 220
    /// Room for the system's window bar below the chrome.
    static let windowBarAllowance: CGFloat = 60
    /// Never cap the picture below this, whatever the chrome measures.
    static let minimumCappedPictureHeight: CGFloat = 360

    /// Tallest the picture, the chrome under it and the window bar may be
    /// together when the app sizes the window. 16:9 at the default 1200 pt
    /// width (675 + chrome) has always fit; tunable on the device
    /// (Debug › Panels) until the threshold is confirmed.
    private var verticalFootprintBudget: CGFloat {
        CGFloat(DebugTunables.number("video.windowFootprint", 1000, range: 640...1400, step: 20,
                                     label: "Video window: picture + controls + window bar (pt)"))
    }

    /// The tallest picture the aspect lock asks for.
    private var maxLockedPictureHeight: CGFloat {
        max(verticalFootprintBudget - chromeBelowHeight - Self.windowBarAllowance,
            Self.minimumCappedPictureHeight)
    }

    #if os(visionOS)
    @AppStorage(StereoSubtitleStyle.key, store: HypnosDefaults.store) private var stereoSubtitleStyle = StereoSubtitleStyle.inPicture
    @AppStorage(FlatSubtitleStyle.key, store: HypnosDefaults.store) private var flatSubtitleStyle = StereoSubtitleStyle.inPicture

    /// The subtitles to hang under a stereo picture, if it has them on and
    /// they are set to show there rather than in the picture.
    private var bandSubtitles: SubtitleController? {
        windowModel.subtitles.selected != nil && !appModel.allWindowsHidden
            && !cinemaShowsScreen
            && (windowModel.showsStereoPicture ? stereoSubtitleStyle : flatSubtitleStyle) == .belowPicture
            ? windowModel.subtitles : nil
    }

    /// The flat picture's subtitles hang under the window instead of over it.
    private var flatSubtitlesBelow: Bool { flatSubtitleStyle == .belowPicture }

    /// The subtitles the stereo player draws into its picture, if set to.
    private var inPictureSubtitles: SubtitleController? {
        stereoSubtitleStyle == .inPicture ? windowModel.subtitles : nil
    }
    #else
    private var inPictureSubtitles: SubtitleController? { nil }
    private var flatSubtitlesBelow: Bool { false }
    #endif


    /// Clearance above the window's bottom edge for overlays (toasts,
    /// prompts): over the in-window controls elsewhere, just the band on visionOS.
    private var overlayBottomInset: CGFloat {
        #if os(visionOS)
        return ornamentBottomPadding + 24
        #elseif os(iOS) || os(macOS)
        // Clear the overlaid controls, as the old reserved space did.
        return 160 + 96
        #else
        return ornamentBottomPadding + 96
        #endif
    }

    /// iOS's and the Mac's controls lie over the foot of the picture, where
    /// subtitles are: while they show, the subtitles move up out of their
    /// way (visionOS hangs the controls under the window).
    private var subtitleLift: CGFloat {
        #if os(macOS)
        windowModel.isUIHidden ? 0 : 96
        #elseif os(iOS)
        windowModel.isUIHidden ? 0 : 120
        #else
        0
        #endif
    }

    /// iOS/macOS: lift the in-window controls clear of the system window
    /// controls. Keep this consistent across 2D and fake-3D so a mode switch
    /// doesn't move the chrome.
    private let pseudo3DChromeBottomLift: CGFloat = 80

    init(windowValue: VideoWindowValue, appModel: AppModel) {
        // Re-resolve local file URLs in case this is a visionOS scene restoration
        // where the sandbox container UUID has changed since the window was saved.
        let resolved = windowValue.resolvingLocalFileURLs()
        self.windowValue = resolved
        if let handoffID = resolved.playbackHandoffID,
           let transferred = VideoWindowHandoff.claim(handoffID) {
            transferred.adoptPopOutValue(resolved)
            _windowModel = State(initialValue: transferred)
        } else {
            _windowModel = State(initialValue: VideoWindowModel(windowValue: resolved, appModel: appModel))
        }
    }

    private var video: GalleryVideo { windowModel.video }

    /// Pinch zoom of a flat picture (Settings → Pinch to Zoom Videos).
    @State private var zoom = ZoomPanState()
    /// iPhone and iPad: pinched out to cover the screen (`PictureFill`).
    @State private var fillsScreen = PictureFill.startsFilled

    /// The stereo picture is a RealityKit plane a SwiftUI scale can't reach,
    /// so zoom is for the flat renderers only.
    private var isZoomAvailable: Bool {
        #if os(iOS)
        // A pinch fills the screen here instead (`PictureFill`).
        false
        #else
        appModel.pinchToZoomVideos
            && !appModel.allWindowsHidden
            && !windowModel.showsStereoPicture
        #endif
    }

    /// A new stereo player per video, attempt and mode: the engine takes its
    /// packed layout when it loads.
    private func stereoPlayerID(live layout: PackedStereoLayout?) -> String {
        // Not the layout itself: the player takes a new one in place
        // (`Pseudo3DStereoEngine.setPackedStereo`), so the 3D panel previews live.
        let mode = layout == nil ? "pseudo3d" : "live3d"
        return "\(video.id)_\(mode)_\(windowModel.playbackAttempt)"
    }

    /// The picture is in the HUD: the window shows nothing at all (see
    /// `Cinema.windowVanishes`).
    private var vanishesForHUD: Bool {
        #if os(visionOS)
        Cinema.shared.windowVanishes(for: .video(ObjectIdentifier(windowModel)))
        #else
        false
        #endif
    }

    /// This window's picture is on the cinema's big screen.
    private var cinemaShowsScreen: Bool {
        #if os(visionOS)
        Cinema.shared.hidesPicture(for: .video(ObjectIdentifier(windowModel)))
        #else
        false
        #endif
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                Group {
                    if appModel.allWindowsHidden {
                        Color.clear
                    } else if windowModel.showsStereoPicture {
                        // Fake-3D of a mono video, or a stereo video live: the
                        // same player, warping or cropping each eye.
                        let liveLayout = windowModel.liveStereoLayout
                        Pseudo3DVideoPlayerView(
                            videoURL: windowModel.authenticatedStreamURL,
                            spatialAudioSceneIdentifier: sceneDelegate?.spatialAudioSceneIdentifier,
                            isRoomActive: windowModel.isInActiveRoom,
                            // Recede the video (in-scene) while a menu/popover is
                            // open so it doesn't occlude the presented chrome.
                            chromeOpen: windowModel.isChromeModalOpen,
                            chromeTakesInput: windowModel.pictureTakesInputWithChrome,
                            onVideoSizeKnown: { size in
                                lockWindowToVideoAspectRatio(videoSize: size)
                            },
                            visualAdjustments: windowModel.effectiveVideoAdjustments,
                            settings: windowModel.effectivePseudo3DSettings,
                            depthMode: windowModel.pseudo3DDepthMode,
                            // Live 3D resumes through the carried position.
                            startAtSeconds: liveLayout == nil ? windowModel.pseudo3DEngageResumeTime : nil,
                            startPaused: liveLayout == nil && windowModel.pseudo3DEngagePaused,
                            packedStereo: liveLayout,
                            sharedFields: windowModel.stereoPlayerSharedFields,
                            workerAnalysis: windowModel.stereoWorkerAnalysis,
                            isFlipped: windowModel.isFlipped,
                            loopController: windowModel.loopController,
                            playbackModel: windowModel,
                            // Current window mute state, so engaging fake-3D
                            // mid-watch keeps the user's unmute.
                            startMuted: windowModel.isMuted,
                            loops: windowModel.loopsAtEnd,
                            onPlaybackError: {
                                #if HYPNOS_YOUTUBE
                                // A retired YouTube stream: a new one, still in 3D.
                                if windowModel.recoverYouTubeStream(reason: "the 3D player failed on it") { return }
                                #endif
                                // Fall back to the flat native player if the
                                // stereo pipeline can't decode this source.
                                if liveLayout != nil {
                                    windowModel.stereoscopicOverride = false
                                } else {
                                    windowModel.disablePseudo3D()
                                }
                            },
                            // A 2D transparent overlay can't catch gaze over a
                            // RealityView, so the tap-to-toggle lives inside it as
                            // a RealityKit tap target instead.
                            onToggleUI: {
                                windowModel.toggleUIVisibility()
                            },
                            // Drawn into the picture, in front of its content.
                            subtitles: inPictureSubtitles
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .id(stereoPlayerID(live: liveLayout))
                    } else {
                        switch windowModel.playbackRenderer {
                        case .resolving:
                            ProgressView("Loading video...")
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .id("\(video.id)_resolving")

                        case .nativeMetal:
                            NativeMetalVideoPlayerView(
                                videoURL: windowModel.authenticatedStreamURL,
                                spatialAudioSceneIdentifier: sceneDelegate?.spatialAudioSceneIdentifier,
                                isRoomActive: windowModel.isInActiveRoom,
                                onVideoSizeKnown: { size in
                                    lockWindowToVideoAspectRatio(videoSize: size)
                                },
                                visualAdjustments: windowModel.effectiveVideoAdjustments,
                                loopController: windowModel.loopController,
                                playbackModel: windowModel,
                                startMuted: windowModel.isMuted,
                                loops: windowModel.loopsAtEnd,
                                interpolatesFrames: windowModel.smoothMotion,
                                upscalesPicture: windowModel.aiUpscaling,
                                sharedFields: windowModel.monoSharedFields,
                                aiHDR: windowModel.aiHDR,
                                pictureLent: cinemaShowsScreen,
                                onPlaybackError: {
                                    windowModel.forceWebKitPlayback()
                                }
                            )
                            // Preserve aspect (the Metal renderer stretches the
                            // texture to fill its view). If the window can't match
                            // the video's aspect, this letterboxes rather than
                            // stretching — the fix for tall videos appearing wide.
                            .aspectRatio(windowModel.videoAspectRatio, contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .id("\(video.id)_native_\(windowModel.playbackAttempt)")
                            // The picture is floating in Picture in Picture: don't show it twice.
                            .overlay {
                                if windowModel.pictureInPictureActive {
                                    PictureInPicturePlaceholder { windowModel.togglePictureInPictureCommand?() }
                                        .transition(.opacity)
                                }
                            }
                            .animation(.easeInOut(duration: 0.2), value: windowModel.pictureInPictureActive)

                        case .webKit:
                            #if canImport(WebKit)
                            WebVideoPlayerView(
                                videoURL: windowModel.authenticatedStreamURL,
                                // Native Safari controls are off; our SwiftUI
                                // control bar drives playback via the JS bridge.
                                showControls: false,
                                isRoomActive: windowModel.isInActiveRoom,
                                onVideoSizeKnown: { size in
                                    lockWindowToVideoAspectRatio(videoSize: size)
                                },
                                loop: windowModel.loopsAtEnd,
                                visualAdjustments: windowModel.effectiveVideoAdjustments,
                                loopController: windowModel.loopController,
                                playbackModel: windowModel,
                                startMuted: windowModel.isMuted,
                                // WebKit couldn't decode the original file (or
                                // lost the connection for good): fall forward to
                                // Stash's server-side transcode.
                                onSourceUnplayable: {
                                    windowModel.handleSourceUnplayable()
                                }
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .id("\(video.id)_web_\(windowModel.playbackAttempt)")
                            #else
                            // No WebKit on tvOS, so no fallback decoder either —
                            // if AVFoundation can't play the source natively,
                            // there is nothing left to try. See Hypnos/CLAUDE.md
                            // "tvOS" for the gap.
                            ContentUnavailableView(
                                "Can't Play This Video",
                                systemImage: "exclamationmark.triangle",
                                description: Text("This format needs a decoder that isn't available on Apple TV.")
                            )
                            .id("\(video.id)_unplayable")
                            #endif
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                #if os(iOS)
                // Centred on the whole screen: inside the safe area the
                // picture jumped each time a tap hid or showed the status bar.
                .ignoresSafeArea()
                #endif
                // Fake-3D handles the mirror inside the warp shader; mirroring
                // the RealityView container would invert the stereo pair too.
                .scaleEffect(x: (windowModel.isFlipped && !windowModel.showsStereoPicture) ? -1 : 1, y: 1)
                .zoomPanTransform(zoom)
                .pictureFill(fillsScreen && !windowModel.showsStereoPicture,
                             aspect: windowModel.videoAspectRatio)
                .opacity(
                    windowModel.playbackRenderer == .nativeMetal
                        ? windowModel.effectiveVideoAdjustments.opacity
                        : 1
                )
                // On the cinema's big screen: hidden, not removed, so its
                // player keeps playing for the screen.
                .opacity(cinemaShowsScreen ? 0 : 1)
                .overlay {
                    // Transparent tap target over the video surface. Keep it
                    // present when chrome is visible too so tapping the video
                    // toggles controls both ways; transport controls are in a
                    // higher ZStack layer and still receive their own input.
                    // The pseudo-3D RealityView can't be toggled by a 2D overlay
                    // (gaze targets the 3D plane), so it carries its own tap
                    // target via onToggleUI instead.
                    if !appModel.allWindowsHidden, !windowModel.showsStereoPicture {
                        Color.clear
                            .contentShape(.rect)
                            .onTapGesture {
                                windowModel.toggleUIVisibility()
                            }
                    }
                }
                // After the tap target, which covers the picture and would
                // otherwise take the touches first. Subtitles stay unzoomed.
                .zoomPanGestures($zoom, enabled: isZoomAvailable)
                .pictureFillGesture($fillsScreen,
                                    enabled: !appModel.allWindowsHidden && !windowModel.showsStereoPicture)
                .onChange(of: video.id) { _, _ in zoom.reset() }
                .overlay {
                    // Subtitles for the flat renderers. A stereo picture has
                    // them drawn into it instead (see StereoSubtitleFeeder).
                    if !appModel.allWindowsHidden, !windowModel.showsStereoPicture,
                       !cinemaShowsScreen, !flatSubtitlesBelow {
                        // Only the lower cues move up for the controls: a cue
                        // placed at the top went past the window's edge.
                        SubtitleOverlay(controller: windowModel.subtitles,
                                        pictureAspect: windowModel.videoAspectRatio,
                                        bottomInset: subtitleLift,
                                        otherActivity: flatPictureStableAudioActivity) { windowModel.currentTime }
                    }
                }

                Spacer()
                    .frame(height: ornamentBottomPadding)
            }
            // A film's object audio, beside the picture (outside the flip and
            // zoom, which would mirror the stage).
            .background { WindowObjectAudioStage(windowModel: windowModel) }
            #if os(visionOS)
            // Debug: this window's stream through Apple's renderers
            // (the `videoCompare` debug command).
            .modifier(PictureCompareOpener())
            .modifier(CinemaVideoWindowHook(windowModel: windowModel, hudControls: AnyView(VStack(alignment: .leading) { titleButton; videoOrnament }.environment(appModel)), closePlayer: { dismissWindow() }))
            // In the HUD the skip button and notices go with the picture.
            .onChange(of: hudPromptKey, initial: true) { _, key in
                Cinema.shared.setHUDPrompt(key.inHUD ? ornamentPrompt : nil,
                                           for: .video(ObjectIdentifier(windowModel)))
            }
            #endif

            #if os(visionOS)
            if cinemaShowsScreen, !vanishesForHUD {
                CinemaBigScreenCard(owner: .video(ObjectIdentifier(windowModel))) {
                    windowModel.toggleUIVisibility()
                }
            }
            #endif

            // Between the renderer being chosen and its first frame the window had nothing to show (a
            // transparent window for a second or two while the first segment loads, longer on a resume
            // deep in a file): the same "Loading video..." as before the renderer, until the picture
            // arrives or the stall card below takes over. Not while the picture is in the HUD: the
            // window shows nothing then, and a spinner left in its place stayed there after leaving
            // the HUD when the next episode loaded in the HUD (device, 2026-12-14).
            if !appModel.allWindowsHidden, !vanishesForHUD, windowModel.playbackFailure == nil,
               !windowModel.isLoadStalled,
               windowModel.playbackRenderer == .nativeMetal, windowModel.pictureSize == nil,
               !windowModel.showsStereoPicture {
                FirstFrameSpinner()
                    .padding(.bottom, ornamentBottomPadding)
                    .accessibilityIdentifier("video.firstFrameSpinner")
            }

            if !appModel.allWindowsHidden,
               windowModel.playbackFailure != nil || windowModel.isLoadStalled {
                loadStatusCard
                    .padding(.bottom, ornamentBottomPadding)
            }

            #if !os(visionOS)
            // Skip Intro, over the picture above the controls (visionOS hangs
            // it under the window with them).
            // The animations sit outside the condition: inside it they leave
            // with the prompt, and it would vanish without playing its exit.
            Group {
                if !appModel.allWindowsHidden, let prompt = ornamentPrompt {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            prompt
                        }
                        .padding(.trailing, 24)
                        .padding(.bottom, overlayBottomInset)
                    }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: ornamentPrompt == nil)
            .animation(.easeInOut(duration: 0.2), value: windowModel.offeredSegment)
            .animation(.easeInOut(duration: 0.2), value: windowModel.segmentSkipper.undo)
            .animation(.easeInOut(duration: 0.2), value: windowModel.segmentSkipper.feedback)
            .animation(.easeInOut(duration: 0.2), value: windowModel.qualityNotice)
            #endif

            // Toast notification (A-B loop feedback)
            if let toast = windowModel.loopController.toastMessage {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Text(toast)
                            .font(.system(size: 16))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(windowModel.loopController.toastIsError ? Color.red.opacity(0.85) : Color.black.opacity(0.7))
                            )
                        Spacer()
                    }
                    .padding(.bottom, overlayBottomInset)
                }
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .animation(.easeInOut, value: windowModel.loopController.toastMessage)
            }

            // "3D ready" pill — this video's background depth conversion
            // finished (same capsule pattern as the photo 3D-restore prompt).
            if windowModel.showDepthReadyPrompt {
                VStack {
                    Spacer()
                    HStack(spacing: 12) {
                        Text(windowModel.depthReadyPromptMessage)
                            .font(.callout)
                            .lineLimit(1)

                        Button {
                            windowModel.engageCachedPseudo3D()
                        } label: {
                            Text("Watch in 3D")
                                .font(.callout.weight(.semibold))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.borderedProminent)

                        Button {
                            windowModel.dismissDepthReadyPrompt()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.callout)
                        }
                        .buttonStyle(.borderless)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .glassBackgroundEffect(in: Capsule())
                    .padding(.bottom, overlayBottomInset) // clear the ornament
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .animation(.easeInOut(duration: 0.3), value: windowModel.showDepthReadyPrompt)
            }

        }
        #if os(iOS)
        // The cover's way out besides the controls' Gallery button, and the
        // title, shown and hidden with the rest of the chrome.
        .overlay(alignment: .topLeading) {
            if !windowModel.isUIHidden, !appModel.allWindowsHidden {
                HStack(spacing: 12) {
                    Button {
                        dismissWindow()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.title3.weight(.semibold))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .accessibilityLabel("Close")
                    titleButton
                }
                .padding(16)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        #endif
        #if os(iOS) || os(macOS)
        // How the picture gets here, in the other top corner.
        .overlay(alignment: .topTrailing) {
            if !windowModel.isUIHidden, !appModel.allWindowsHidden, showsPlaybackInfo {
                playbackInfoPanel
                    .padding(16)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        #endif
        .animation(windowModel.isUIHidden ? PlayerChromeAnimation.hide : PlayerChromeAnimation.reveal,
                   value: windowModel.isUIHidden)
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { newSize in
            recordWindowSize(newSize)
            let width = (newSize.width / 20).rounded() * 20
            if width != windowWidth { windowWidth = width }
        }
        .raveSystemOverlays(windowModel.isWindowControlsHidden || vanishesForHUD || cinemaShowsScreen ? .hidden : .visible)
        // Nothing of an invisible window may take a look or a pinch.
        .allowsHitTesting(!vanishesForHUD)
        .hidesStatusBar(windowModel.isUIHidden)
        #if os(visionOS)
        // The same chrome as the film player's (`playerWindowChrome`). It
        // auto-hides with the window bar (`isUIHidden` / `isWindowControlsHidden`).
        .playerWindowChrome(
            isPresented: !windowModel.isUIHidden && Cinema.shared.mode(for: .video(ObjectIdentifier(windowModel))) != .hud,
            canMount: !appModel.allWindowsHidden,
            showsInfo: showsPlaybackInfo,
            stereo: windowModel.showsStereoPicture,
            // Over a stereo picture SwiftUI can't draw, so its caption badge comes here too.
            activity: windowModel.stableAudioActivity
                ?? (windowModel.showsStereoPicture ? windowModel.subtitles.activity : nil),
            subtitles: bandSubtitles,
            prompt: hudPromptKey.inHUD ? nil : ornamentPrompt,
            filmTime: { windowModel.currentTime },
            onStripHeight: { noteChromeBelow($0) },
            strip: { videoOrnament },
            title: { titleButton },
            info: { playbackInfoPanel }
        )
        .onChange(of: windowModel.smoothMotion) { _, _ in windowModel.loadSmoothMotionTrack() }
        .onChange(of: ornamentBottomPadding) { old, new in
            resizeWindowHeight(by: new - old)
        }
        #else
        .ornament(
            visibility: windowModel.isUIHidden || appModel.allWindowsHidden ? .hidden : .visible,
            attachmentAnchor: .scene(.bottomFront),
            ornament: {
                videoOrnament
                    // Keep the transport clear of the system window controls.
                    .padding(.bottom, PlatformCapabilities.supportsWindowResizing ? pseudo3DChromeBottomLift : 0)
            }
        )
        #endif
        .onChange(of: windowModel.aiHDREnabled) { _, _ in windowModel.loadAIHDR() }
        .sheet(isPresented: $windowModel.showDepthModelSetup) {
            // First-run fake-3D: no depth model installed. Pick/download one,
            // then re-enter the engage flow (which now asks realtime vs
            // pre-processed).
            DepthModelSetupSheet(onModelReady: {
                windowModel.requestPseudo3D()
            })
        }
        // Both hold the chrome up while open (`hasOpenPopover`).
        .onChange(of: windowModel.showPseudo3DModePrompt || windowModel.showDepthModelSetup) { _, open in
            if !open { windowModel.startAutoHideTimer() }
        }
        .alert("AI 3D", isPresented: $windowModel.showPseudo3DModePrompt) {
            Button("Real-Time") {
                windowModel.engageRealtimePseudo3D()
            }
            Button("Pre-Process") {
                windowModel.startDepthPreprocessing()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("AI 3D estimates depth from this 2D video. Real-time starts instantly and plays at 30fps. Pre-process analyzes the whole video in the background first (about as long as the video), then plays at up to 60fps with steadier depth — you'll be notified when it's ready.")
        }
        .onChange(of: DepthConversionManager.shared.lastCompleted) { _, completed in
            guard let completed, completed.videoIdentity == video.identity else { return }
            windowModel.presentDepthReadyPrompt()
        }
        .onChange(of: DepthConversionManager.shared.lastError) { _, failure in
            guard let failure, failure.videoIdentity == video.identity else { return }
            windowModel.depthConversionFailureMessage = failure.message
        }
        .alert(
            "3D Conversion Failed",
            isPresented: Binding(
                get: { windowModel.depthConversionFailureMessage != nil },
                set: { if !$0 { windowModel.depthConversionFailureMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(windowModel.depthConversionFailureMessage ?? "")
        }
        #if os(visionOS)
        .onChange(of: isPushedOverGallery, initial: true) { _, pushedOver in
            windowModel.stackStateChanged(isPushedOver: pushedOver)
        }
        #endif
        #if os(iOS)
        .background(alignment: .topLeading) {
            if windowModel.playbackRenderer == .nativeMetal {
                RAVEExternalDisplayHost {
                    ExternalVideoView(model: windowModel)
                }
                .frame(width: 0, height: 0)
            }
        }
        #endif
        .onAppear {
            // Wall-snapped pop-outs restored by visionOS after a reboot come
            // back with the same windowValue UUID. Repeat appearances of the
            // same UUID are treated as system-restored — start with ornaments
            // hidden instead of arming the reveal timer.
            if !windowValue.wasPushed, RestoredWindowTracker.isRestored(windowValue.id) {
                windowModel.isRestoredPopOut = true
                windowModel.isUIHidden = true
                windowModel.isWindowControlsHidden = true
            } else {
                if !windowValue.wasPushed {
                    RestoredWindowTracker.markSeen(windowValue.id)
                }
                windowModel.startAutoHideTimer()
            }
            windowModel.start()
            sceneDelegate?.onDisconnect { [weak windowModel] in windowModel?.sceneDidDisconnect() }
            #if os(visionOS)
            AudioSessionWatch.noteVideoWindow(windowModel)
            #endif
        }
        .onDisappear {
            aspectRelockTask?.cancel()
            sizeWritebackTask?.cancel()
            windowModel.cleanup()
            restoreWindowResizing()
        }
        .onChange(of: scenePhase) { oldPhase, newPhase in
            AppLogger.videoWindow.info(
                "[\(windowModel.videoDisplayName, privacy: .private(mask: .hash))] scenePhase: \(phaseLabel(oldPhase), privacy: .public) → \(phaseLabel(newPhase), privacy: .public)"
            )
            windowModel.handleScenePhaseChange(from: oldPhase, to: newPhase)
        }
        // Library-feature progress sync: a no-op for every other source
        // (Stash/Nextcloud/Photos/Local) — gated on the synthetic
        // "jellyfin:" identity `LibraryPlaybackCoordinator.makeGalleryVideo`
        // stamps onto a Jellyfin item's adapter `GalleryVideo`. Restarts
        // (and reports a stop for the previous video) whenever `video`
        // changes, and reports a final stop when the window closes — see
        // the coordinator's doc comment for the exact start/progress/stopped
        // sequence this drives.
        .modifier(PlayerHandoff(target: { LibraryHandoff.target(forVideo: video, position: $0) },
                                playhead: { windowModel.currentTime },
                                transport: PlayerTransport(
                                    title: { windowModel.videoDisplayName },
                                    isPaused: { windowModel.isPaused },
                                    duration: { windowModel.duration },
                                    controls: LocalPlaybackControls(
                                        play: { if windowModel.isPaused { windowModel.togglePlayPause() } },
                                        pause: { _ = windowModel.pauseForSleepTimer() },
                                        seek: { windowModel.endScrub(at: $0) },
                                        stop: {
                                            _ = windowModel.pauseForSleepTimer()
                                            dismissWindow()
                                        }))))
        .task(id: video.identity) {
            await windowModel.segmentSkipper.load(videoIdentity: video.identity)
            windowModel.refreshOfferedSegment()
        }
        .task(id: video.identity) {
            await windowModel.loadLibrarySource()
        }
        #if HYPNOS_YOUTUBE
        .task(id: video.identity) {
            await windowModel.loadYouTubeNext()
        }
        #endif
        .task(id: video.identity) {
            let reported = video
            await applyStartPositionIfNeeded()
            guard !Task.isCancelled else { return }
            await LibraryPlaybackCoordinator.reportGenericPlaybackProgress(
                video: reported,
                // Nil once the window has moved on to another video (the
                // next episode), whose playhead says nothing about this one.
                currentTime: { windowModel.video.identity == reported.identity ? windowModel.currentTime : nil },
                isPaused: { windowModel.isPaused },
                playedToEnd: { windowModel.playedToEndDuration(forVideoIdentity: reported.identity) }
            )
            #if HYPNOS_YOUTUBE
            await followYouTubeProgress(reported)
            #endif
        }
        #if os(macOS)
        .macVideoWindow(windowModel)
        #endif
    }

    #if HYPNOS_YOUTUBE
    /// A YouTube video's progress, to the watch history on the YouTube
    /// backend (`YouTubeWatchHistory`); never to YouTube.
    private func followYouTubeProgress(_ reported: GalleryVideo) async {
        guard let reporter = YouTubeWatchReporter(video: reported), !windowModel.isYouTubeLive else { return }
        defer { reporter.finish() }
        while !Task.isCancelled, windowModel.video.identity == reported.identity {
            reporter.update(position: windowModel.currentTime, duration: windowModel.duration,
                            isPaused: windowModel.isPaused)
            try? await Task.sleep(for: .seconds(1))
        }
    }
    #endif

    private var skipSegmentButton: SkipSegmentButton? {
        guard let segment = windowModel.offeredSegment else { return nil }
        return SkipSegmentButton(segment: segment, presentation: windowModel.segmentSkipper.presentation(for: segment)) {
            windowModel.skip(segment)
        }
    }

    /// Undo for the skip just made (a SponsorBlock auto-skip too).
    private var undoSkipButton: UndoSkipButton? {
        guard let undo = windowModel.segmentSkipper.undo else { return nil }
        #if HYPNOS_YOUTUBE
        if let segmentID = undo.segmentID {
            return UndoSkipButton(undo: undo, vote: windowModel.segmentSkipper.votes[segmentID],
                                  onVote: { windowModel.rateSkippedSegment(up: $0) }) { windowModel.undoSkip() }
        }
        #endif
        return UndoSkipButton(undo: undo) { windowModel.undoSkip() }
    }

    /// "Was that skip right?", after an undo.
    private var skipFeedbackBar: SkipFeedbackBar? {
        #if HYPNOS_YOUTUBE
        guard let feedback = windowModel.segmentSkipper.feedback else { return nil }
        return SkipFeedbackBar(feedback: feedback, vote: windowModel.segmentSkipper.votes[feedback.segmentID]) {
            windowModel.rateSkippedSegment(up: $0)
        }
        #else
        return nil
        #endif
    }

    /// The prompt shown in the window's ornament slot: Auto's quality notice,
    /// and the skip button, undo, feedback, VR offer or compare bar. Outside
    /// the window on visionOS because SwiftUI drawn over a stereo picture
    /// never shows.
    private var ornamentPrompt: AnyView? {
        let notice = windowModel.qualityNotice
        let skip = skipSegmentButton
        let undo = undoSkipButton
        let feedback = skipFeedbackBar
        let compare = formatCompareBar
        #if os(visionOS)
        let watchVR = watchVRButton
        #else
        let watchVR: EmptyView? = nil
        #endif
        #if HYPNOS_YOUTUBE && !os(tvOS)
        let upNext = youTubeUpNextCard
        #else
        let upNext: EmptyView? = nil
        #endif
        guard notice != nil || skip != nil || undo != nil || feedback != nil || compare != nil || watchVR != nil || upNext != nil else { return nil }
        return AnyView(HStack(spacing: 12) {
            notice.map { StreamQualityNotice(text: $0) }
            if let upNext { upNext } else if let compare { compare } else if let skip { skip } else if let undo { undo } else if let feedback { feedback } else { watchVR }
        })
    }

    #if os(visionOS)
    /// Offers to open a 180°/360° VR video in the immersive space.
    private var watchVRButton: WatchVRPromptBar? {
        guard windowModel.offersVR else { return nil }
        return WatchVRPromptBar(
            enter: { windowModel.enterVR() },
            dismiss: { windowModel.dismissVROffer() }
        )
    }
    #endif

    #if HYPNOS_YOUTUBE && !os(tvOS)
    /// The card that starts the next YouTube video once this one has ended.
    private var youTubeUpNextCard: YouTubeUpNextCard? {
        guard let seconds = windowModel.youTubeAutoplayCountdown, let up = windowModel.youTubeUpNext else { return nil }
        return YouTubeUpNextCard(video: up, seconds: seconds,
                                 playNow: { windowModel.playYouTubeUpNext() },
                                 cancel: { windowModel.cancelYouTubeAutoplay() })
    }
    #endif

    /// The VR guesses side by side (`VideoWindowModel.formatCompare`).
    private var formatCompareBar: FormatCompareBar? {
        guard let candidates = windowModel.formatCompare else { return nil }
        return FormatCompareBar(candidates: candidates, shown: windowModel.videoFormat,
                                pick: { windowModel.previewFormat($0.format) },
                                swapEyes: { windowModel.swapEyesInPreview() },
                                done: { windowModel.endFormatCompare() })
    }

    #if os(visionOS)
    /// What the prompt shows, and whether the HUD has it instead of the window.
    private var hudPromptKey: CinemaPromptKey {
        CinemaPromptKey(inHUD: Cinema.shared.mode(for: .video(ObjectIdentifier(windowModel))) == .hud,
                        notices: [windowModel.qualityNotice].compactMap { $0 },
                        segment: windowModel.offeredSegment,
                        undo: windowModel.segmentSkipper.undo?.id,
                        feedback: windowModel.segmentSkipper.feedback.map {
                            "\($0.id)|\(windowModel.segmentSkipper.votes[$0.segmentID].map(String.init) ?? "-")"
                        } ?? windowModel.segmentSkipper.undo?.segmentID.map {
                            "u|\(windowModel.segmentSkipper.votes[$0].map(String.init) ?? "-")"
                        },
                        upNext: youTubeUpNextKey,
                        watchVR: windowModel.offersVR)
    }
    #endif

    #if os(visionOS)
    /// The Up Next card's identity and countdown, so the HUD redraws it each second.
    private var youTubeUpNextKey: String? {
        #if HYPNOS_YOUTUBE
        guard let seconds = windowModel.youTubeAutoplayCountdown, let up = windowModel.youTubeUpNext else { return nil }
        return "\(up.id.rawValue)|\(seconds)"
        #else
        return nil
        #endif
    }
    #endif

    /// Use the Library's latest position for an archived window with no local
    /// playhead. For a fresh open, a nil start preserves Play from Beginning.
    private func applyStartPositionIfNeeded() async {
        if windowModel.consumeHandoffResumeSuppression() {
            appliedStartPosition = true
            return
        }
        #if HYPNOS_YOUTUBE
        // A YouTube video resumes from the watch history, never from the
        // snapshot in the window value: a window restored after a relaunch or
        // reinstall replays the position from when it was first opened (or
        // none), long behind where the last 10 s reports left the video.
        if !appliedStartPosition, !windowModel.restoredInitialPlayback,
           video.identity == windowValue.video.identity,
           let id = YouTubeVideoID(videoIdentity: video.identity), !YouTubeLiveStreams.contains(id) {
            appliedStartPosition = true
            guard let start = await YouTubeWatchHistory.shared.resumePosition(for: id), !Task.isCancelled,
                  windowModel.video.identity == windowValue.video.identity else { return }
            AppLogger.youtube.info("Resuming YouTube at \(start, format: .fixed(precision: 1), privacy: .public)s from the watch history")
            windowModel.resumeAtLibraryPosition(start)
            return
        }
        #endif
        guard !appliedStartPosition, !windowModel.restoredInitialPlayback,
              video.identity == windowValue.video.identity
        else { return }
        var start = windowValue.startSeconds ?? 0
        guard start > 0 || !windowValue.wasOpenedThisLaunch else { return }
        // A restored window's start is a snapshot from when it first opened: the server's saved
        // position replaces it. One opened this launch was given its start just now, by Play (which
        // read the server already) or by another device handing the title over at its playhead,
        // which is ahead of the server (Jellyfin keeps no resume point in a title's first 5%, so a
        // handoff 12 s in started over from 0; peer harness, 2026-12-15).
        if !windowValue.wasOpenedThisLaunch, let itemId = windowModel.libraryItemId, let library = LibraryService.current() {
            await LibraryWatchState.shared.settled(itemId: itemId)
            if let fresh = try? await library.item(id: itemId) {
                // Played since (or never resumable): start over.
                start = fresh.userData.resumeSeconds ?? 0
            }
        }
        guard !Task.isCancelled, windowModel.video.identity == windowValue.video.identity else { return }
        appliedStartPosition = true
        if start > 0 { windowModel.resumeAtLibraryPosition(start) }
    }

    // MARK: - Playback info

    @AppStorage(PlaybackInfoVisibility.key, store: HypnosDefaults.store) private var playbackInfoVisibility = PlaybackInfoVisibility.always

    /// The panel shows under Settings → Videos → Playback Info.
    private var showsPlaybackInfo: Bool {
        windowModel.playbackInfo.isShown(playbackInfoVisibility)
    }

    /// Stable Audio's badge in the flat picture's corner; on visionOS it hangs in the chrome's
    /// top-right ornament instead, where a stereo picture can't cover it.
    private var flatPictureStableAudioActivity: SubtitleActivity? {
        #if os(visionOS)
        nil
        #else
        windowModel.stableAudioActivity
        #endif
    }

    private var playbackInfoPanel: some View {
        PlaybackInfoPanel(info: windowModel.playbackInfo, dismissal: windowModel.menuDismissals,
                          onOpenChanged: { windowModel.ornamentMenu("Playback Info", opened: $0) })
    }

    // MARK: - Title

    /// The title, and behind it the details (`PlayerDetails`).
    private var titleButton: some View {
        PlayerTitleButton(source: PlayerDetailsSource(video: video), fallback: PlayerDetails(video: video),
                          video: video, dismissal: windowModel.menuDismissals,
                          onOpenChanged: { windowModel.ornamentMenu("Details", opened: $0) },
                          onSeek: { windowModel.endScrub(at: $0) })
    }

    // MARK: - Load Status

    /// Shown over the video when it failed or hasn't produced a picture —
    /// the same shape as the photo viewer's load-failure card. Without it a
    /// stream that never delivered a frame left a transparent window.
    private var loadStatusCard: some View {
        VStack(spacing: 16) {
            Image(systemName: windowModel.playbackFailure != nil
                  ? "exclamationmark.triangle" : "hourglass")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text(windowModel.playbackFailure != nil
                 ? "Couldn't play this video" : "Still waiting for the server")
                .font(.title3.weight(.semibold))
            Text(windowModel.playbackFailure
                 ?? String(localized: "The video hasn't started yet. You can keep waiting, retry, or close the window."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button {
                windowModel.retryPlayback()
            } label: {
                Label("Retry", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(32)
        .glassBackgroundEffect(in: RoundedRectangle(cornerRadius: 24))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(A11y.Video.loadStatus)
    }

    // MARK: - Ornament

    /// Settings → Videos, in the gallery hidden behind this player when it is
    /// stacked over one, otherwise in a main window of its own.
    private func openVideoSettings() {
        #if os(visionOS)
        if isPushedOverGallery {
            appModel.pendingSettings = PendingSettings(page: .videos, opensNewWindow: false)
            return detachFromStack()
        }
        #endif
        #if os(iOS)
        // There is one main window, behind this cover.
        appModel.pendingSettings = PendingSettings(page: .videos, opensNewWindow: false)
        #else
        appModel.pendingSettings = PendingSettings(page: .videos, opensNewWindow: true)
        #endif
        appModel.showMainWindow(openWindow: openWindow)
    }

    /// Unified ornament for both pushed and standalone windows.
    /// Only the pop-out button differs (hidden for standalone), matching photo viewer pattern.
    private var videoOrnament: some View {
        VideoOrnamentsView(
            windowModel: windowModel,
            stripWidth: stripWidth,
            onGalleryButtonTap: {
                #if os(visionOS)
                // Stacked over a gallery that is hidden behind it: show that
                // gallery beside the player and keep playing. Closing the
                // window would end the video, and opening another main
                // window would leave the hidden one underneath.
                if isPushedOverGallery { return detachFromStack() }
                #endif
                appModel.showMainWindow(openWindow: openWindow)
            },
            onVideoSettingsTap: openVideoSettings,
            onPopOut: windowModel.isStacked ? {
                let handoffID = VideoWindowHandoff.deposit(windowModel)
                let newValue = VideoWindowValue(
                    video: windowModel.video,
                    // Preserve a static (Local) navigation list across pop-out.
                    galleryVideos: windowModel.usesStaticGalleryList ? windowModel.galleryVideos : nil,
                    stereoscopicOverride: windowModel.stereoscopicOverride,
                    video3DSettings: windowModel.video3DSettings,
                    pseudo3DEnabled: windowModel.pseudo3DEnabled,
                    // Only carry a *genuine* per-window override. Snapshotting
                    // an unmodified value would persist whatever `.default` is
                    // today, and since `effectivePseudo3DSettings` decides
                    // per-window-vs-global on `isModified`, a later change to
                    // that default would make the baked-in old value start
                    // counting as modified and shadow the global. nil keeps the
                    // window following the global, which is what it was doing.
                    pseudo3DSettings: windowModel.pseudo3DSettings.isModified
                        ? windowModel.pseudo3DSettings : nil,
                    playbackHandoffID: handoffID
                )
                openWindow(id: HypnosSceneID.videoDetail, value: newValue)
                dismissWindow()
            } : nil
        )
    }

    // MARK: - Window Aspect Ratio

    private var resolvedWindowScene: PlatformWindowScene? {
        if let sceneDelegate { return sceneDelegate.windowScene }
        #if os(macOS)
        return nil
        #else
        return UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        #endif
    }

    /// Lock the window's resize aspect ratio to the video's native dimensions
    /// (reported by the HTML video element's loadedmetadata event).
    private func lockWindowToVideoAspectRatio(videoSize: CGSize) {
        guard videoSize.width > 0, videoSize.height > 0 else { return }

        let videoAspectRatio = videoSize.width / videoSize.height
        windowModel.videoAspectRatio = videoAspectRatio
        windowModel.notePictureSize(videoSize)
        windowModel.markVideoPresented()

        // The letterbox above is all a fixed-size window needs; the rest of
        // this method resizes the window to the video, which only visionOS allows.
        guard PlatformCapabilities.supportsWindowResizing,
              let windowScene = resolvedWindowScene else { return }

        // Fit the video area into a bounded box. The default box is square, so
        // the LONGER side is what gets capped: fixing width at 1200 meant a tall
        // (e.g. 1080x1920) video requested a ~2200pt window; visionOS clamps that
        // height, leaving a window wider than the video — and the Metal renderer
        // stretches the frame to fill it. Capping the longer side keeps the
        // requested window within limits and correctly proportioned for portrait,
        // square, and landscape alike.
        //
        // A window restored from a saved group instead fits the video inside the
        // geometry it was saved at, so the arrangement comes back as it was.
        // Consumed once — see `didApplyRestoredSize`.
        //
        // The height is capped further so the chrome hung under the window
        // and the window bar below it stay in reach (see "Vertical
        // footprint"): a 4:3 film gets 1000×750, not 1200×900.
        let maxVideoDimension: CGFloat = 1200
        var box = CGSize(width: maxVideoDimension, height: min(maxVideoDimension, maxLockedPictureHeight))
        if !didApplyRestoredSize,
           let saved = windowValue.restoredSize?.cgSize,
           saved.width > 2, saved.height > 2 {
            box = CGSize(width: saved.width, height: max(saved.height - ornamentBottomPadding, 100))
            didApplyRestoredSize = true
            AppLogger.videoWindow.info("Aspect lock: fitting video into restored group size \(Int(saved.width))x\(Int(saved.height))")
        }

        let videoWidth: CGFloat
        let videoHeight: CGFloat
        if box.height * videoAspectRatio <= box.width {
            videoHeight = box.height
            videoWidth = box.height * videoAspectRatio
        } else {
            videoWidth = box.width
            videoHeight = box.width / videoAspectRatio
        }
        let totalHeight = videoHeight + ornamentBottomPadding
        let windowSize = CGSize(width: videoWidth, height: totalHeight)

        AppLogger.videoWindow.info("Aspect lock: video \(Int(videoSize.width))x\(Int(videoSize.height)), requesting window \(Int(windowSize.width))x\(Int(windowSize.height)) (pad \(Int(self.ornamentBottomPadding)))")
        WindowGeometry.request(windowScene, size: windowSize, restriction: .uniform)
        lockedWindowSize = windowSize

        // visionOS may clamp the granted size — portrait videos hit the
        // platform's max window height long before landscape ones hit the
        // width limit. A clamp under .uniform locks in a ratio that no longer
        // matches the video: permanent letterbox bands between the video and
        // the chrome, and no room left to enlarge. Read back what was actually
        // granted and, if it differs, re-lock to a video-true size that fits
        // inside the grant so the locked ratio always matches the content.
        aspectRelockTask?.cancel()
        aspectRelockTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let scene = resolvedWindowScene else { return }
            let granted = scene.effectiveGeometrySize
            AppLogger.videoWindow.info("Aspect lock readback: granted \(Int(granted.width))x\(Int(granted.height))")
            guard granted.width > 0, granted.height > 0,
                  abs(granted.width - windowSize.width) > 2 || abs(granted.height - windowSize.height) > 2
            else { return }
            let availableHeight = max(granted.height - ornamentBottomPadding, 100)
            let fit = min(granted.width / videoWidth, availableHeight / videoHeight)
            let corrected = CGSize(
                width: (videoWidth * fit).rounded(.down),
                height: (videoHeight * fit + ornamentBottomPadding).rounded(.down)
            )
            AppLogger.videoWindow.info(
                "Aspect lock clamped: requested \(Int(windowSize.width))x\(Int(windowSize.height)), granted \(Int(granted.width))x\(Int(granted.height)); re-locking to \(Int(corrected.width))x\(Int(corrected.height))"
            )
            WindowGeometry.request(scene, size: corrected, restriction: .uniform)
            lockedWindowSize = corrected
        }
    }

    /// The chrome under the window measured taller than any time before
    /// (a subtitle band or a prompt appeared): re-fit the window if the
    /// footprint no longer fits.
    private func noteChromeBelow(_ height: CGFloat) {
        guard height > chromeBelowHeight + 4 else { return }
        chromeBelowHeight = height
        refitWindowToFootprint()
    }

    /// Shrinks a window the app sized so its picture is no taller than
    /// `maxLockedPictureHeight`, keeping the video's aspect. A window the
    /// person made bigger than the lock left it is theirs, and stays: they
    /// resized it from its corner, so they could reach it.
    private func refitWindowToFootprint() {
        guard PlatformCapabilities.supportsWindowResizing,
              let scene = resolvedWindowScene,
              let aspect = windowModel.videoAspectRatio, aspect > 0,
              let locked = lockedWindowSize else { return }
        let current = scene.effectiveGeometrySize
        let pictureHeight = current.height - ornamentBottomPadding
        let cap = maxLockedPictureHeight.rounded(.down)
        guard current.width > 0, pictureHeight > cap + 2,
              current.height <= locked.height + 2 else { return }
        let size = CGSize(width: (cap * aspect).rounded(.down), height: cap + ornamentBottomPadding)
        AppLogger.videoWindow.info(
            "Aspect lock: chrome under the window now \(Int(self.chromeBelowHeight)) pt; shrinking \(Int(current.width))x\(Int(current.height)) to \(Int(size.width))x\(Int(size.height))"
        )
        WindowGeometry.request(scene, size: size, restriction: .uniform)
        lockedWindowSize = size
    }

    /// Grows or shrinks the window by `delta` points of height, keeping its
    /// width and the picture's size: the subtitle band coming and going. Not
    /// a re-lock, which would also undo a resize the user made.
    private func resizeWindowHeight(by delta: CGFloat) {
        guard delta != 0, PlatformCapabilities.supportsWindowResizing,
              let scene = resolvedWindowScene else { return }
        let current = scene.effectiveGeometrySize
        guard current.width > 0, current.height > 0 else { return }
        WindowGeometry.request(scene, size: CGSize(width: current.width, height: max(current.height + delta, 100)),
                               restriction: .uniform)
    }

    private func restoreWindowResizing() {
        WindowGeometry.request(resolvedWindowScene, restriction: .freeform, animated: true)
    }

    // MARK: - Live Size Reporting

    /// Debounced write of the settled window size into `RestoredWindowTracker`,
    /// which is where saved window groups read each open window's geometry from.
    /// Only standalone windows are tracked — a pushed window isn't independently
    /// restorable, so it has no group entry to size.
    private func recordWindowSize(_ size: CGSize) {
        guard !windowValue.wasPushed, WindowSizePersistence.isPlausible(size) else { return }
        sizeWritebackTask?.cancel()
        sizeWritebackTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            RestoredWindowTracker.setWindowSize(size, for: windowValue.id)
        }
    }

    private func phaseLabel(_ phase: ScenePhase) -> String {
        switch phase {
        case .active: "active"
        case .inactive: "inactive"
        case .background: "background"
        @unknown default: "unknown"
        }
    }
}

/// The loading indicator over a video that has a renderer but no picture yet. It fades in after a
/// moment, so a video that starts at once doesn't flash it.
private struct FirstFrameSpinner: View {
    @State private var shown = false

    var body: some View {
        ProgressView("Loading video...")
            #if os(visionOS)
            .padding(28)
            .glassBackgroundEffect(in: .rect(cornerRadius: 22))
            #endif
            .opacity(shown ? 1 : 0)
            .allowsHitTesting(false)
            .task {
                try? await Task.sleep(for: .milliseconds(250))
                withAnimation(.easeIn(duration: 0.25)) { shown = true }
            }
    }
}
