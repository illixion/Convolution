/*
 Hypnos - Video Ornaments View

 The video window's feature buttons, for RAVEUI's control strip (previous,
 transport and next, volume and the picture's size and frame rate are the
 strip's own). Every per-window state is read from VideoWindowModel so
 multiple video windows are independent.

 On the strip, by priority (0 stays longest as the strip narrows):
 0  View Mode (2D / 3D / AI 3D, a badge), Quality (a badge)
 1  Subtitles, Speed, this video's AI 3D conversion progress
 2  A-B loop, Info (Stash)
 3  Share, Gallery
 and pinned at the end the Cinema button, then More. More holds what the
 strip had no room for, then what is only ever there: flip, convergence and
 subtitle timing nudged in place, All Adjustments, Slideshow, Pop Out (pushed
 only) and Open in Safari. The title is the window's own, in its top-left
 corner (`PlayerTitleButton`, VideoWindowView).
 */

import CoreGraphics
import RAVEMedia
import RAVEUI
import SwiftUI

/// Footprint a spinner is pinned to when it stands in for a glyph in the
/// ornament bar, so the bar's height doesn't change while one is showing.
/// Matches `PhotoOrnamentView`'s.
private let videoOrnamentGlyphSize: CGFloat = 22

struct VideoOrnamentsView: View {
    @Bindable var windowModel: VideoWindowModel
    /// Settings → AI Features → AI Narration: whether the menu is offered.
    @AppStorage(OnScreenTextSettings.availableKey, store: HypnosDefaults.store) private var aiNarrationAvailable = false
    @Environment(AppModel.self) private var appModel
    @OpenWindowProxy private var openWindow
    @DismissWindowProxy private var dismissWindow
    @Environment(\.openURL) private var openURL
    @State private var showsAdjustmentsPopover = false
    #if os(visionOS)
    /// Set when the controls are the HUD's, in the immersive space: a new window
    /// can't be reached from there, so Adjustments opens over the picture.
    @Environment(\.raveImmersivePlayerPresentation) private var immersivePresentation
    #endif
#if HYPNOS_YOUTUBE && !os(tvOS)
    @State private var showingFlashbacks = false
    @State private var showingSponsorBlockSubmit = false
#endif
    #if !os(visionOS)
    /// Set while the ornament's horizontal scroller is being dragged; see
    /// `EnvironmentValues.ornamentIsScrolling`.
    @Environment(\.ornamentIsScrolling) private var ornamentIsScrolling
    #endif

    /// The strip's width (the window's, within limits); nil leaves it to the strip.
    var stripWidth: CGFloat? = nil
    /// Action to show the main gallery window
    var onGalleryButtonTap: () -> Void
    /// Shows Settings → Videos in a main window.
    var onVideoSettingsTap: () -> Void
    /// Custom pop-out action (used by pushed windows to open a new window and dismiss self)
    var onPopOut: (() -> Void)? = nil

    private var video: GalleryVideo { windowModel.video }

    var body: some View {
        chromeObservers(bar)
            .environment(\.playerChoiceDismissal, windowModel.menuDismissals)
#if HYPNOS_YOUTUBE && !os(tvOS)
            .sheet(isPresented: $showingFlashbacks) { flashbackSheet }
            .sheet(isPresented: $showingSponsorBlockSubmit) { SponsorBlockSubmitSheet(windowModel: windowModel) }
#endif
    }

    private var bar: some View {
        VideoControlBar(windowModel: windowModel, pinned: cinemaButton, width: stripWidth,
                        openVideoSettings: onVideoSettingsTap) {
            ornamentItems
        }
    }

    /// Kept on the bar: on visionOS the unified Sound & Cinema button, elsewhere Picture in Picture.
    private var cinemaButton: AnyView? {
        #if os(visionOS)
        AnyView(audioEQMenu)
        #elseif os(iOS) || os(macOS)
        // Where visionOS has its Cinema: the system's Picture in Picture.
        guard windowModel.pictureInPicturePossible || windowModel.pictureInPictureActive else { return nil }
        let active = windowModel.pictureInPictureActive
        return AnyView(Button {
            windowModel.togglePictureInPictureCommand?()
        } label: {
            Label(active ? "Exit Picture in Picture" : "Picture in Picture",
                  systemImage: active ? "pip.exit" : "pip.enter")
                .ravePlayerAccessoryLabel()
        }
        .help(active ? "Bring the picture back into the window" : "Float the picture over other apps")
        .accessibilityIdentifier("player.pictureInPicture"))
        #else
        nil
        #endif
    }

    /// The window's feature buttons: on the strip as far as it has room, and
    /// the rest as grouped rows in its More popover.
    private var ornamentItems: some View {
        PlayerAccessoryLayout { room in
            barItems(room: room)
        } menu: { room in
            menuSections(room: room)
        }
    }

    /// On the strip: the choices that say what the picture is doing first,
    /// up to the priority the strip has room for (see the file comment).
    @ViewBuilder
    private func barItems(room: Int) -> some View {
        viewModeMenu
        qualityMenu
        // Priorities: each step up adds a few buttons, so a narrower strip loses
        // them a few at a time. Room 1 used to hold eight at once (a YouTube
        // video's strip jumped from four buttons to too wide, and showed four
        // however much room it had).
        if room >= 1 {
            subtitleMenu
            audioMenu
            speedMenu
        }
        #if HYPNOS_YOUTUBE && !os(tvOS)
        if room >= 1 { youTubeDetailsMenu }
        #endif
        if room >= 2 {
            #if !os(visionOS)
            audioEQMenu
            #endif
            sleepTimerMenu
            directHandoffMenu
            // Depth-conversion status for THIS video — visible at a glance
            // without keeping the ViewMode menu open. Isolated in its own view
            // so its continuous observation of DepthConversionManager doesn't
            // re-run THIS body (which holds the Menu) — a parent that observes
            // the manager recreates the Menu ~30-60×/sec, refreshing the open
            // dropdown and dropping taps.
            ConversionStatusRow(videoIdentity: video.identity)
            LoopControls(windowModel: windowModel)
            // Info (rating & metadata) is Stash-only: the sheet fetches
            // scene detail by id and edits it through GraphQL, so there is
            // nothing for it to show for a local file or a stream.
            if video.stashId != nil {
                infoButton
            }
        }
        if room >= 3 {
            shareControls
            galleryButton
        }
    }

    /// In the More popover: what the strip had no room for, then what is
    /// only ever here, as grouped rows; the settings people reach for
    /// mid-film (flip, convergence, subtitle timing) right here rather than
    /// in the Adjustments window.
    @ViewBuilder
    private func menuSections(room: Int) -> some View {
        PlayerPopoverSectionHeader(String(localized: "Playback", comment: "Section header in the player's More menu"))
        qualityMenu
        if room < 2 {
            if room < 1 {
                subtitleMenu
                audioMenu
                speedMenu
            }
            #if !os(visionOS)
            audioEQMenu
            #endif
            sleepTimerMenu
            directHandoffMenu
            ConversionStatusRow(videoIdentity: video.identity)
            LoopControls(windowModel: windowModel)
            Divider()
        }

#if HYPNOS_YOUTUBE && !os(tvOS)
        if room < 1 { youTubeDetailsMenu }
        if windowModel.youTubeID != nil, windowModel.playbackRenderer == .nativeMetal,
           !windowModel.shouldUsePseudo3D, !windowModel.shouldUse3DMode {
            PlayerPopoverSectionHeader("Find")
            flashbackButton
            Divider()
        }
        if windowModel.youTubeID != nil, SponsorBlock.isEnabled {
            PlayerPopoverSectionHeader("SponsorBlock")
            Button { showingSponsorBlockSubmit = true } label: {
                Label("Submit a Segment…", systemImage: "scissors")
            }
            Divider()
        }
#endif

        PlayerPopoverSectionHeader(String(localized: "Picture", comment: "Section header in the player's More menu"))
        flipButton
        if windowModel.shouldUsePseudo3D {
            let convergence = windowModel.effectivePseudo3DSettings.convergence
            PlayerStepRow(title: String(localized: "Convergence", comment: "Stereo 3D setting: where the two eyes' pictures meet"), value: String(format: "%.2f", convergence),
                          decrease: { nudgeConvergence(-0.05) }, increase: { nudgeConvergence(0.05) })
        }
        adjustmentsButton(close: {})

        Divider()
        PlayerPopoverSectionHeader(String(localized: "Window", comment: "Section header in the player's More menu"))
        if room < 3 {
            galleryButton
        }
        if room < 2, video.stashId != nil {
            infoButton
        }
        if room < 3 {
            shareControls
        }
        windowItems(close: {})
    }

#if HYPNOS_YOUTUBE && !os(tvOS)
    /// A YouTube video's Up Next list and description. On the strip (and so
    /// in the HUD, which has no title corner to open the details from).
    @ViewBuilder private var youTubeDetailsMenu: some View {
        if windowModel.youTubeID != nil {
            PlayerChoiceMenu(title: "Description & Up Next", systemImage: "text.alignleft",
                             help: "Up Next and the description", onOpenChanged: { chromeMenu("YouTube Details", opened: $0) }) { close in
                YouTubeWatchPanel(windowModel: windowModel, close: close)
            }
            .accessibilityIdentifier("player.youtubeDetails")
        }
    }

    private var flashbackButton: some View {
        Button {
            windowModel.scanFlashbacks()
            showingFlashbacks = true
        } label: {
            Label("Find Flashbacks", systemImage: "backward.end")
        }
    }

    private var flashbackSheet: some View {
            NavigationStack {
                List {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Fewer")
                                Slider(value: $windowModel.flashbackSensitivity, in: 0...1) { editing in
                                    if !editing { windowModel.scanFlashbacks() }
                                }
                                    .accessibilityLabel("Flashback sensitivity")
                                Text("More")
                            }
                            Text("Sensitivity")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Section("Last 10 Seconds") {
                        if windowModel.flashbackCandidates.isEmpty {
                            ContentUnavailableView("No brief interruptions found", systemImage: "viewfinder")
                        } else {
                            ForEach(windowModel.flashbackCandidates) { candidate in
                                Button {
                                    windowModel.seekToFlashback(candidate)
                                    showingFlashbacks = false
                                } label: {
                                    HStack {
                                        if let image = flashbackPreviewImage(candidate) {
                                            image
                                                .resizable()
                                                .scaledToFill()
                                                .frame(width: 120, height: 68)
                                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                                .accessibilityHidden(true)
                                        }
                                        VStack(alignment: .leading, spacing: 5) {
                                            Text(String(format: "%02d:%02d", Int(candidate.time) / 60, Int(candidate.time) % 60))
                                                .font(.headline.monospacedDigit())
                                            Label(String(format: "%.2f s", candidate.duration), systemImage: "arrow.uturn.backward")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.vertical, 4)
                                }
                                .accessibilityLabel("Flashback at \(String(format: "%02d:%02d", Int(candidate.time) / 60, Int(candidate.time) % 60)), lasting \(String(format: "%.2f seconds", candidate.duration))")
                            }
                        }
                    }
                }
                .navigationTitle("Flashbacks")
                #if !os(macOS) && !os(tvOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showingFlashbacks = false }
                    }
                    #if !os(macOS) && !os(tvOS)
                    ToolbarItem(placement: .bottomBar) {
                        Button("Scan Again") { windowModel.scanFlashbacks() }
                    }
                    #endif
                }
            }
            .presentationDetents([.medium, .large])
    }

    private func flashbackPreviewImage(_ candidate: YouTubeFlashbackCandidate) -> Image? {
        guard let provider = CGDataProvider(data: candidate.previewPixels as CFData),
              let cgImage = CGImage(width: YouTubeFlashback.previewWidth,
                                    height: YouTubeFlashback.previewHeight,
                                    bitsPerComponent: 8,
                                    bitsPerPixel: 8,
                                    bytesPerRow: YouTubeFlashback.previewWidth,
                                    space: CGColorSpaceCreateDeviceGray(),
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                    provider: provider,
                                    decode: nil,
                                    shouldInterpolate: true,
                                    intent: .defaultIntent) else { return nil }
        return Image(decorative: cgImage, scale: 1)
    }
#endif

    private var galleryButton: some View {
        PlayerHomeButton(title: windowModel.isStacked ? String(localized: "Videos", comment: "Button that shows the app's home screen")
                                                      : String(localized: "Gallery", comment: "Button that shows the gallery"),
                         help: windowModel.isStacked ? String(localized: "Videos", comment: "Button that shows the app's home screen")
                                                     : String(localized: "Show Gallery"), action: onGalleryButtonTap)
    }

    @ViewBuilder
    private var subtitleMenu: some View {
        if windowModel.subtitles.offersMenu {
            SubtitleMenu(controller: windowModel.subtitles, onOpenChanged: { chromeMenu("Subtitles", opened: $0) })
        }
    }

    @ViewBuilder
    private var audioMenu: some View {
        if !windowModel.audioTracks.isEmpty || windowModel.offersQualityChoice {
            VideoAudioTrackMenu(tracks: windowModel.audioTracks, selected: windowModel.selectedAudioTrack,
                                sound: windowModel.offersQualityChoice ? windowModel.soundPreference : nil,
                                soundReason: windowModel.soundReason,
                                onSelectSound: { windowModel.setSoundPreference($0) },
                                onOpenChanged: { chromeMenu("Audio", opened: $0) }) { track in
                windowModel.selectAudioTrack(track)
            }
        }
    }

    @ViewBuilder
    private var qualityMenu: some View {
        if windowModel.offersQualityChoice {
            StreamQualityMenu(selected: windowModel.checkedQuality, offered: windowModel.offeredQualities,
                              sourceLabel: windowModel.librarySourceLabel, label: windowModel.qualityLabel,
                              badge: windowModel.qualityBadge,
                              isChanging: windowModel.isChangingQuality,
                              serverSize: { windowModel.librarySource?.shrunkLabel(at: $0) },
                              onOpenChanged: { chromeMenu("Quality", opened: $0) }) { quality in
                windowModel.setQuality(quality)
            }
        }
        #if HYPNOS_YOUTUBE
        // Show Auto while loading too; the rendition choices appear as soon as
        // the master has been read. A fallback stream may only offer Auto.
        if windowModel.youTubeID != nil {
            YouTubeQualityMenu(selected: windowModel.youTubeChosenHeight, renditions: windowModel.youTubeRenditions,
                               label: windowModel.youTubeQualityLabel, badge: windowModel.youTubeQualityBadge,
                               onOpenChanged: { chromeMenu("Quality", opened: $0) }) { height in
                windowModel.setYouTubeQuality(height: height)
            }
        }
        #endif
    }

    private var speedMenu: some View {
        PlaybackSpeedMenu(speed: windowModel.playbackSpeed, onOpenChanged: { chromeMenu("Speed", opened: $0) }) { speed in
            windowModel.setPlaybackSpeed(speed)
        }
    }

    /// The listener's equalizer, with what it found on this video's sound (the menu says when it isn't shaping it).
    private var audioEQMenu: some View {
        #if os(visionOS)
        AudioEQMenu(coverage: windowModel.audioEQResult,
                    narration: windowModel.subtitles.canReadScreen && aiNarrationAvailable ? windowModel.subtitles : nil,
                    cinema: (.video(ObjectIdentifier(windowModel)),
                             windowModel.playbackRenderer == .nativeMetal || windowModel.canUseTranscodedStream),
                    dismissal: windowModel.menuDismissals,
                    onOpenChanged: { chromeMenu("Sound & Cinema", opened: $0) })
        #else
        AudioEQMenu(coverage: windowModel.audioEQResult,
                    narration: windowModel.subtitles.canReadScreen && aiNarrationAvailable ? windowModel.subtitles : nil,
                    onOpenChanged: { chromeMenu("Equalizer", opened: $0) })
        #endif
    }

    private var sleepTimerMenu: some View {
        SleepTimerMenu(onOpenChanged: { chromeMenu("Sleep Timer", opened: $0) })
    }

    private var directHandoffMenu: some View {
        DirectHandoffMenu(transfer: PeerVideoTransfer(
            makePayload: {
                let pos = windowModel.currentTime
                guard let target = LibraryHandoff.target(forVideo: video, position: pos) else { return nil }
                switch target {
                case .libraryItem(let id, let title, _):
                    return .libraryItem(id: id, title: title, positionSeconds: pos)
                case .link(let url, let title):
                    return .link(url: url, title: title, positionSeconds: pos)
                }
            },
            pause: { windowModel.pauseForSleepTimer() },
            resume: { if windowModel.isPaused { windowModel.togglePlayPause() } },
            stop: { closeAfterHandoff() }
        ))
    }

    /// The title plays on another device now: this window closes, so it neither plays
    /// on nor reports its stale position over the receiver's.
    private func closeAfterHandoff() {
        _ = windowModel.pauseForSleepTimer()
        dismissWindow()
    }

    private var flipButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.3)) { windowModel.toggleFlip() }
        } label: {
            Label(windowModel.isFlipped ? "Unflip" : "Flip Horizontally",
                  systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
        }
    }

    private func nudgeConvergence(_ delta: Double) {
        var settings = windowModel.effectivePseudo3DSettings
        settings.convergence = min(max(settings.convergence + delta, 0), 1)
        windowModel.pseudo3DSettings = settings
    }

    /// Modifiers the feature buttons share, wherever they are shown.
    private func chromeObservers(_ content: some View) -> some View {
        content
        #if !os(visionOS)
        // The bar scrolls when it is wider than the screen, and a scroll is
        // not a button press — without this the chrome auto-hides out from
        // under the finger mid-drag. The signal comes from the scroller
        // (`\.ornamentIsScrolling`) rather than from a drag gesture here: a
        // zero-distance DragGesture on the scroller's content takes the touch
        // at touch-down and the pan never starts, which is what made the
        // controls past the right edge unreachable.
        .onChange(of: ornamentIsScrolling) { _, isScrolling in
            if isScrolling { windowModel.cancelAutoHideTimer() }
            else { windowModel.startAutoHideTimer() }
        }
        #endif
        .onChange(of: windowModel.showMediaInfo) { _, isOpen in
            if isOpen { windowModel.cancelAutoHideTimer() }
            else { windowModel.startAutoHideTimer() }
        }
        .onChange(of: windowModel.showAdjustments) { _, isOpen in
            // Adjustments now presents as a side ornament (VideoWindowView), so
            // it never overlaps the video; just pause auto-hide while it's open.
            if isOpen { windowModel.cancelAutoHideTimer() }
            else { windowModel.startAutoHideTimer() }
        }
        .onChange(of: windowModel.showShareSheet) { _, isOpen in
            if isOpen { windowModel.cancelAutoHideTimer() }
            else { windowModel.startAutoHideTimer() }
        }
    }

    // MARK: - Info Button

    private var infoButton: some View {
        Button {
            windowModel.showMediaInfo.toggle()
        } label: {
            OrnamentGlyph(title: String(localized: "Info", comment: "Button that shows a video's details"), systemImage: video.rating100 != nil ? "info.circle.fill" : "info.circle")
                .foregroundColor(video.rating100 != nil ? .yellow : nil)
        }
        .modifier(OrnamentButtonStyle())
        .help(Text("Info", comment: "Button that shows a video's details"))
        .sheet(isPresented: $windowModel.showMediaInfo) {
            MediaDetailSheet(
                // Only reachable when `stashId` is non-nil — the Info button is
                // hidden otherwise, since there is no scene on the server to
                // fetch detail for.
                mediaType: .scene(stashId: video.stashId ?? ""),
                onDelete: {
                    let identity = video.identity
                    appModel.galleryVideos.removeAll { $0.identity == identity }
                    windowModel.galleryVideos.removeAll { $0.identity == identity }
                    dismissWindow()
                },
                onSaved: { newRating in
                    // Locate by identity, not stashId: comparing two optionals
                    // would match the first nil-stashId video in the snapshot
                    // rather than this one.
                    let identity = video.identity
                    windowModel.video.rating100 = newRating
                    if let idx = windowModel.galleryVideos.firstIndex(where: { $0.identity == identity }) {
                        windowModel.galleryVideos[idx].rating100 = newRating
                    }
                }
            )
        }
    }

    // MARK: - Share

    @ViewBuilder
    private var shareControls: some View {
        shareButton
        #if HYPNOS_YOUTUBE
        if let id = windowModel.youTubeID, !windowModel.isYouTubeLive {
            Button {
                windowModel.downloadOffer = YouTubeDownload.offer(for: id, title: windowModel.video.title)
            } label: {
                OrnamentGlyph(title: String(localized: "Download", comment: "Button"), systemImage: "arrow.down.circle")
            }
            .modifier(OrnamentButtonStyle())
            .help("Download")
        }
        #endif
    }

    private var shareButton: some View {
        Button {
            Task { await windowModel.shareVideo() }
        } label: {
            Group {
                if windowModel.isPreparingShare {
                    // Pinned to the icon's footprint: a bare ProgressView is
                    // taller than a .title3 glyph and scaleEffect only scales
                    // rendering, not layout, so the ornament bar would grow
                    // while a share is being prepared.
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: videoOrnamentGlyphSize, height: videoOrnamentGlyphSize)
                } else {
                    OrnamentGlyph(title: String(localized: "Share", comment: "Button"), systemImage: "square.and.arrow.up")
                }
            }
        }
        .modifier(OrnamentButtonStyle())
        .disabled(windowModel.isPreparingShare)
        .help("Share")
        .shareSheet(url: $windowModel.shareFileURL) {
            windowModel.startAutoHideTimer()
        }
        .downloadOffer($windowModel.downloadOffer)
    }

    // MARK: - More Menu

    /// Opens the standalone Adjustments window (repositionable, never
    /// overlaps the video). showAdjustments pauses auto-hide.
    /// The 3D panel: its own window, like Adjustments, so the picture stays
    /// in view while it changes.
    private func open3DPanel() {
        appModel.video3DPanelTarget = windowModel
        windowModel.refreshFormatPreview()
        openWindow(id: HypnosSceneID.video3DPanel)
    }

    @ViewBuilder
    private func adjustmentsButton(close: @escaping () -> Void) -> some View {
        #if os(visionOS)
        if immersivePresentation != nil {
            // In the HUD it pops over in the same space, as the photo viewer's does.
            Button {
                appModel.videoAdjustmentsTarget = windowModel
                windowModel.showAdjustments = true
                showsAdjustmentsPopover.toggle()
            } label: {
                Label("All Adjustments…", systemImage: "slider.horizontal.3")
            }
            .ravePlayerPopover(isPresented: $showsAdjustmentsPopover, arrowEdge: .trailing) {
                VideoAdjustmentsWindowView()
                    .environment(appModel)
                    .frame(width: 380)
            }
            .onDisappear { showsAdjustmentsPopover = false }
        } else {
            adjustmentsWindowButton(close: close)
        }
        #else
        adjustmentsWindowButton(close: close)
        #endif
    }

    private func adjustmentsWindowButton(close: @escaping () -> Void) -> some View {
        Button {
            close()
            appModel.videoAdjustmentsTarget = windowModel
            windowModel.showAdjustments = true
            openWindow(id: HypnosSceneID.videoAdjustments)
        } label: {
            Label("All Adjustments…", systemImage: "slider.horizontal.3")
        }
    }

    /// Slideshow, Pop Out (pushed only) and the Safari fallback.
    @ViewBuilder
    private func windowItems(close: @escaping () -> Void) -> some View {
        Button {
            close()
            launchVideoSlideshow()
        } label: {
            Label("Slideshow", systemImage: "play.fill")
        }

        if windowModel.isStacked, onPopOut != nil {
            Button {
                close()
                onPopOut?()
            } label: {
                Label("Pop Out", systemImage: "rectangle.portrait.and.arrow.forward")
            }
        }

        // Last-resort fallback for a web-sourced stream the in-app
        // players (native + WebKit) can't decode — open it in Safari.
        if isRemoteStream, !windowModel.offersQualityChoice {
            Button {
                close()
                openURL(windowModel.video.streamURL)
            } label: {
                Label("Open in Safari", systemImage: "safari")
            }
        }
    }

    /// Whether this window is playing a remote http(s) stream (vs a local file).
    private var isRemoteStream: Bool {
        let scheme = windowModel.video.streamURL.scheme?.lowercased()
        return scheme == "http" || scheme == "https"
    }

    private func chromeMenu(_ name: String, opened: Bool) {
        windowModel.ornamentMenu(name, opened: opened)
    }

    // MARK: - Helpers

    private func launchVideoSlideshow() {
        // Run the slideshow over the same video source/filter this window is browsing.
        appModel.startVideoSlideshow(
            videoSource: windowModel.videoSource,
            filter: windowModel.snapshotFilter
        )
    }

    // MARK: - View Mode Menu

    /// A popover of rows, not a Menu: it reports exactly when it closes (see
    /// `PlayerChoiceMenu`), where a Menu's content did not, which held the
    /// chrome open and left a stereo picture dimmed.
    private var viewModeMenu: some View {
        PlayerChoiceMenu(title: String(localized: "View Mode"), systemImage: currentViewMode.systemImage,
                         // A badge naming the mode in force ("2D", "AI 3D"),
                         // filled while a 3D mode is on.
                         badge: currentViewMode.badge,
                         badgeIsActive: windowModel.shouldUse3DMode || windowModel.shouldUsePseudo3D || windowModel.wantsVR,
                         help: String(localized: "View Mode"),
                         onOpenChanged: { chromeMenu("View Mode", opened: $0) }) { close in
            // The three modes behave like a radio group: exactly one carries
            // the checkmark, selecting another switches directly (each engage
            // path turns the other modes off), and re-selecting the active
            // one is a no-op — leaving a mode means picking a different one.
            modeButton("2D", mode: .flat, close: close) {
                windowModel.wantsVR = false
                windowModel.set2DMode()
            }

            if PlatformCapabilities.supportsStereoVideo {
                Divider()

                if windowModel.isVRVideo {
                    // A VR video's 3D is around the viewer, on the sphere.
                    modeButton(ViewMode.vr.title, subtitle: String(localized: "Around you", comment: "VR view mode: the video surrounds the viewer"), mode: .vr, close: close) {
                        windowModel.wantsVR = true
                    }
                } else {
                    // A stereo video plays live in the window.
                    modeButton(ViewMode.stereoscopic.title, mode: .stereoscopic, close: close) {
                        Task { await windowModel.enable3DMode() }
                    }
                }

                // What the video was found to be, and changing it, with the
                // picture following each change.
                Button {
                    close()
                    open3DPanel()
                } label: {
                    Label("3D Settings…", systemImage: "slider.horizontal.3")
                }
            }

            // Fake-3D conversion of a mono video: realtime inference or
            // pre-processed cached depth. Needs an AVFoundation-decodable
            // source — either already native, or reachable by swapping to the
            // Stash server transcode (how WebM qualifies). The whole pipeline
            // is the RAVEMedia stereo pump, which is visionOS-only.
            if PlatformCapabilities.supportsStereoVideo {
                Divider()

                // Named apart from "3D": this is depth estimated from a 2D
                // picture, not a 3D movie's own two eyes. Two items rather
                // than one with a follow-up prompt, so Pre-Processed can be
                // chosen while Real-Time is already playing: the conversion
                // runs and the window switches over at the safe point.
                modeButton(ViewMode.ai3DRealtime.title, subtitle: windowModel.pseudo3DAvailable
                           ? String(localized: "Starts instantly") : String(localized: "Not available for this video"),
                           mode: .ai3DRealtime, close: close) {
                    windowModel.requestRealtimePseudo3D()
                }
                .disabled(!windowModel.pseudo3DAvailable)

                modeButton(ViewMode.ai3DPreprocessed.title, subtitle: windowModel.pseudo3DAvailable
                           ? String(localized: "Analyzes the video first, then plays smoother") : nil,
                           mode: .ai3DPreprocessed, close: close) {
                    windowModel.requestPreprocessedPseudo3D()
                }
                .disabled(!windowModel.pseudo3DAvailable)

                // AI 3D works at 1080p60 at most; a viewer lifts that for one
                // video, and it is remembered.
                if windowModel.pseudo3DAvailable, windowModel.offersAI3DFullResolution {
                    Button {
                        close()
                        windowModel.setAI3DFullResolution(!windowModel.ai3DFullResolution)
                    } label: {
                        PlayerChoiceRow(isChecked: windowModel.ai3DFullResolution) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("AI 3D at Full Resolution")
                                Text("This video only. Above 1080p60 it may stutter.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            if windowModel.smoothMotionApplies || windowModel.upscalingApplies || windowModel.aiHDRApplies {
                Divider()
            }

            // Smooth Motion for this video: the AI Features default, then Smart Activation.
            if windowModel.smoothMotionApplies {
                Button {
                    close()
                    windowModel.smoothMotionOverride = !windowModel.smoothMotion
                } label: {
                    PlayerChoiceRow(isChecked: windowModel.smoothMotion) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Smooth Motion")
                            Text(windowModel.smoothMotionIsAutomatic
                                 ? (windowModel.smoothMotion ? "On automatically for this video" : "Off automatically for this video")
                                 : "In-between frames, twice the frame rate")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            // AI Upscaling for this video: the AI Features default, then Smart Activation.
            if windowModel.upscalingApplies {
                Button {
                    close()
                    windowModel.aiUpscalingOverride = !windowModel.aiUpscaling
                } label: {
                    PlayerChoiceRow(isChecked: windowModel.aiUpscaling) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("AI Upscaling")
                            Text(windowModel.upscalingIsAutomatic
                                 ? (windowModel.aiUpscaling ? "On automatically for this video" : "Off automatically for this video")
                                 : "A sharper picture, up to 1080p")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            // AI HDR for this SDR video (via Compute Assist): per-window override of Settings → AI Features.
            if windowModel.aiHDRApplies {
                Button {
                    close()
                    windowModel.aiHDROverride = !windowModel.aiHDREnabled
                } label: {
                    PlayerChoiceRow(isChecked: windowModel.aiHDREnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("AI HDR")
                            Text("Expanded highlights via Compute Assist")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if PlatformCapabilities.supportsStereoVideo {
                // Background depth conversion for THIS video: status + cancel.
                // Isolated in its own view so its observation of the (continuously
                // updating) DepthConversionManager doesn't re-run this menu's body.
                // The subview shows the phase *kind* only (no live %) so even
                // its own updates don't reflow the rows.
                ConversionMenuStatus(videoIdentity: video.identity)

                // (No depth-strength presets: strength is fixed at the Subtle
                // level — anything above it demands more vergence than comfortably
                // fuses. Convergence stays adjustable in the Adjustments window.)

                // Depth-model pickers, one per pipeline, shown whenever fake-3D
                // is available. Real-Time live-reloads a playing fake-3D video;
                // Pre-Process picks the model future conversions (and the engage
                // flow's cache lookup) use — changing it here means the next
                // Convert to 3D offers a fresh conversion with that model.
                if windowModel.pseudo3DAvailable {
                    DepthModelPickerRows(role: .realtime, close: close)
                    DepthModelPickerRows(role: .preprocess, close: close)
                    DepthModelDownloadRows()
                }
            }
        }
    }

    /// The window viewing modes, mutually exclusive by construction
    /// (shouldUsePseudo3D already excludes shouldUse3DMode).
    private enum ViewMode {
        case flat, stereoscopic, vr, ai3DRealtime, ai3DPreprocessed

        /// The menu item's name. Variants go in parentheses after the
        /// mode, as in "AI 3D (Real-Time)".
        var title: String {
            switch self {
            case .flat: "2D"
            case .stereoscopic: "3D"
            case .vr: "VR"
            case .ai3DRealtime: String(localized: "AI 3D (Real-Time)", comment: "View mode: 3D estimated while the video plays")
            case .ai3DPreprocessed: String(localized: "AI 3D (Pre-Processed)", comment: "View mode: 3D estimated before the video plays")
            }
        }

        /// The bar's badge: short enough for the bar.
        var badge: String {
            switch self {
            case .flat, .stereoscopic, .vr: title
            case .ai3DRealtime, .ai3DPreprocessed: String(localized: "AI 3D")
            }
        }

        var systemImage: String {
            switch self {
            case .flat: "rectangle"
            case .stereoscopic: "view.3d"
            case .vr: "visionpro"
            case .ai3DRealtime, .ai3DPreprocessed: "wand.and.sparkles"
            }
        }
    }

    private var currentViewMode: ViewMode {
        if windowModel.wantsVR { return .vr }
        if windowModel.shouldUse3DMode { return .stereoscopic }
        if windowModel.shouldUsePseudo3D {
            if case .cached = windowModel.pseudo3DDepthMode { return .ai3DPreprocessed }
            return .ai3DRealtime
        }
        return .flat
    }

    /// Radio-style mode item: checkmark on the active mode only; selecting
    /// the already-active mode does nothing.
    /// Picking a mode also closes the bar's More popover, so the change is
    /// seen with nothing in front of it: a stereo picture engaged under an
    /// open popover would start dimmed and flat, and its follow-up prompt
    /// (Real-Time or Pre-Process) would open over the popover.
    private func modeButton(_ title: String, subtitle: String? = nil, mode: ViewMode,
                            close: @escaping () -> Void,
                            action: @escaping () -> Void) -> some View {
        Button {
            close()
            guard currentViewMode != mode else { return }
            windowModel.closeOrnamentMenus(reason: "view mode chosen")
            action()
        } label: {
            PlayerChoiceRow(isChecked: currentViewMode == mode) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
    }
}

/// Ornament-row depth-conversion status (spinner + live label). Kept in its own
/// view so that observing the continuously-updating DepthConversionManager
/// invalidates only this small view, not the parent ornament that holds the
/// ViewMode Menu (a parent that re-renders recreates the Menu and drops taps on
/// the open dropdown).
private struct ConversionStatusRow: View {
    let videoIdentity: String
    @State private var conversions = DepthConversionManager.shared

    var body: some View {
        if let phase = conversions.phase(for: videoIdentity) {
            Divider()
                .frame(height: 24)
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text(phase.label)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        } else if conversions.isProcessing(videoIdentity: videoIdentity) {
            Divider()
                .frame(height: 24)
            Text("Conversion queued")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }
}

/// In-menu depth-conversion status + cancel, isolated for the same reason as
/// ConversionStatusRow. Shows the phase *kind* only (no live percentage) so its
/// own updates never reflow the surrounding menu items.
private struct ConversionMenuStatus: View {
    let videoIdentity: String
    @State private var conversions = DepthConversionManager.shared

    private var statusLabel: String? {
        if let phase = conversions.phase(for: videoIdentity) {
            switch phase {
            case .downloading: return String(localized: "Downloading…")
            case .converting: return String(localized: "Preparing AI 3D…")
            case .refining: return String(localized: "Refining AI 3D…")
            }
        }
        if conversions.isProcessing(videoIdentity: videoIdentity) {
            return String(localized: "Conversion queued")
        }
        return nil
    }

    var body: some View {
        if let statusLabel {
            Text(statusLabel)
            Button(role: .destructive) {
                conversions.cancel(videoIdentity: videoIdentity)
            } label: {
                Label("Cancel Conversion", systemImage: "xmark.circle")
            }
        }
    }
}

/// A feature button's icon: the glyph on the bar, title and glyph inside the
/// strip's "More" popover.
/// The bar's chrome button style; none inside More, whose popover styles its
/// rows as a menu's.
struct OrnamentButtonStyle: ViewModifier {
    @Environment(\.ravePlayerControlsInMenu) private var inMenu

    func body(content: Content) -> some View {
        if inMenu { content } else { content.raveChromeButtonStyle() }
    }
}

struct OrnamentGlyph: View {
    let title: String
    let systemImage: String
    @Environment(\.ravePlayerControlsInMenu) private var inMenu

    var body: some View {
        if inMenu {
            Label(title, systemImage: systemImage)
        } else {
            Image(systemName: systemImage).font(.title3)
        }
    }
}


/// The strip's button that brings the app's home screen back (Videos, Gallery),
/// the same one in the video window and the film player.
struct PlayerHomeButton: View {
    let title: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            OrnamentGlyph(title: title, systemImage: "square.grid.2x2")
        }
        .modifier(OrnamentButtonStyle())
        .help(help)
        .accessibilityIdentifier("player.home")
    }
}
