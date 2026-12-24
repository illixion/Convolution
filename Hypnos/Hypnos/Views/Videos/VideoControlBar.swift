import AVFoundation
import RAVEMedia
import RAVEUI
import SwiftUI

/// App-specific loop actions around the SDK's source-independent transport.
/// The same bar is used by WebKit, Metal and the stereo engine; command
/// closures always belong to the active renderer, never to the UI.
struct VideoControlBar<Accessories: View>: View {
    @Bindable var windowModel: VideoWindowModel
    private let pinned: AnyView?
    /// The strip's width on visionOS (the window's, within limits); nil
    /// leaves it to the strip.
    private let width: CGFloat?
    private let openVideoSettings: () -> Void
    private let accessories: Accessories

    /// - Parameter pinned: stays on the strip whatever moves into its More.
    init(windowModel: VideoWindowModel, pinned: AnyView? = nil, width: CGFloat? = nil,
         openVideoSettings: @escaping () -> Void,
         @ViewBuilder accessories: () -> Accessories) {
        self.windowModel = windowModel
        self.pinned = pinned
        self.width = width
        self.openVideoSettings = openVideoSettings
        self.accessories = accessories()
    }

    /// The bar's state as it was when a menu opened. While any ornament menu
    /// is open the bar reads nothing that moves: the player reports the
    /// playhead up to 30 times a second, every report re-rendered this bar
    /// and the accessories in it, and an open visionOS menu redrew (and
    /// dropped taps) with each one. The film player does the same.
    @State private var frozenState: RAVEPlayerControlState?
    #if os(tvOS)
    private var readoutInPanel: Bool { false }
    #else
    @AppStorage(PlaybackInfoVisibility.key, store: HypnosDefaults.store) private var playbackInfoVisibility = PlaybackInfoVisibility.always
    #if os(visionOS)
    /// Set when this strip is the HUD's, in the immersive space: the info panel hangs
    /// on the window's corner, which the HUD doesn't have, so the readout stays here.
    @Environment(\.raveImmersivePlayerPresentation) private var immersivePresentation
    private var readoutInPanel: Bool {
        immersivePresentation == nil && windowModel.playbackInfo.isShown(playbackInfoVisibility)
    }
    #else
    private var readoutInPanel: Bool { windowModel.playbackInfo.isShown(playbackInfoVisibility) }
    #endif
    #endif

    /// The bar's state now. The body leaves the playhead out (`withTime`
    /// false) and hands the strip a clock instead, which only its timeline
    /// reads: with the playhead in the state, each of its 30 reports a second
    /// re-rendered the whole strip, and the strip measured all six ways of
    /// filling its row each time (main thread 98 % busy with the bar up in the
    /// HUD, starving the forearm remote, 2026-11-14).
    private func liveState(withTime: Bool) -> RAVEPlayerControlState {
        RAVEPlayerControlState(
            currentTime: withTime ? windowModel.currentTime : 0, duration: windowModel.duration,
            bufferedUntil: withTime ? windowModel.bufferedEnd : 0, isPlaying: !windowModel.isPaused,
            isMuted: windowModel.isMuted, volume: windowModel.volume,
            markers: [windowModel.loopController.pointA, windowModel.loopController.pointB].compactMap { $0 },
            // The picture's readout is in the playback info panel, unless
            // that is set to show only when something is off.
            details: readoutInPanel ? nil : windowModel.pictureDetails,
            markedRanges: windowModel.segmentSkipper.markedRanges,
            markedRangeColors: windowModel.segmentSkipper.markedRangeColors
        )
    }

    private var clock: RAVEPlayerClock {
        let model = windowModel
        return RAVEPlayerClock { (model.currentTime, model.bufferedEnd) }
    }

    /// Previous and next video beside the transport, when the window browses
    /// a list (a lone Library film has nowhere to go).
    private var navigation: RAVEPlayerNavigation? {
        #if HYPNOS_YOUTUBE
        // A YouTube video has no list to browse, but it has an Up Next: the
        // next button plays it (or the video this window went on from).
        if windowModel.youTubeID != nil, windowModel.hasNextVideo || windowModel.youTubeUpNext != nil || windowModel.hasPreviousVideo {
            let next: (() -> Void)? = windowModel.hasNextVideo ? { windowModel.nextVideo() }
                : windowModel.youTubeUpNext != nil ? { windowModel.playYouTubeUpNext() } : nil
            return RAVEPlayerNavigation(
                previous: windowModel.hasPreviousVideo ? { windowModel.previousVideo() } : nil,
                next: next,
                previousTitle: "Previous Video",
                nextTitle: windowModel.hasNextVideo ? "Next Video" : "Up Next: \(windowModel.youTubeUpNext?.title ?? "")"
            )
        }
        #endif
        guard windowModel.videoCount > 1 else { return nil }
        let position = windowModel.currentVideoPosition, count = windowModel.videoCount
        return RAVEPlayerNavigation(
            previous: windowModel.hasPreviousVideo ? { windowModel.previousVideo() } : nil,
            next: windowModel.hasNextVideo ? { windowModel.nextVideo() } : nil,
            previousTitle: String(localized: "Previous Video (\(position) of \(count))", comment: "Player button; the position of the current video in the list"),
            nextTitle: String(localized: "Next Video (\(position) of \(count))", comment: "Player button; the position of the current video in the list")
        )
    }

    /// Frozen while a menu is open, except the sound: the volume popover
    /// is one of those menus, and its slider and mute must show what they
    /// set as they set it (they lagged a whole menu behind).
    private var state: RAVEPlayerControlState {
        guard var state = frozenState else { return liveState(withTime: false) }
        state.volume = windowModel.volume
        state.isMuted = windowModel.isMuted
        return state
    }

    /// Under the volume slider: Stable Audio where the player offers it, and
    /// a note while "Mute Videos on Open" is on.
    private var volumeAccessory: AnyView? {
        #if os(tvOS)
        let showsMuteNote = false
        #else
        let showsMuteNote = windowModel.appModel.videoAutoplayMuted
        #endif
        guard windowModel.offersStableAudio || showsMuteNote else { return nil }
        return AnyView(VStack(alignment: .leading, spacing: 0) {
            if windowModel.offersStableAudio {
                StableAudioToggle(windowModel: windowModel)
            }
            #if !os(tvOS)
            if showsMuteNote {
                // Well clear of the switch: a gaze tap aimed at one mustn't land on the other.
                MuteOnOpenNote(openVideoSettings: openVideoSettings)
                    .padding(.top, windowModel.offersStableAudio ? 28 : 0)
            }
            #endif
        })
    }

    var body: some View {
        RAVEPlayerControls(
            state: state,
            // Frozen while a menu is open: the state's own playhead then.
            clock: frozenState == nil ? clock : nil,
            togglePlayback: { windowModel.togglePlayPause() },
            seek: { windowModel.endScrub(at: $0) },
            toggleMute: { windowModel.toggleMute() },
            onInteraction: { if !windowModel.isScrubbing { windowModel.startAutoHideTimer() } },
            onScrubbingChanged: { editing in
                if editing { windowModel.beginScrub() }
                else { windowModel.isScrubbing = false; windowModel.startAutoHideTimer() }
            },
            layout: .strip,
            onMenuChanged: { open in windowModel.ornamentMenu("More", opened: open) },
            setVolume: { windowModel.setVolume($0) },
            menuDismissal: windowModel.menuDismissals,
            navigation: navigation,
            pinned: pinned,
            volumeAccessory: volumeAccessory,
            scrubPreview: windowModel.segmentSkipper.scrubPreview
        ) {
            accessories
        }
        .frame(width: width)
        .onChange(of: windowModel.openOrnamentMenuCount > 0) { _, open in
            frozenState = open ? liveState(withTime: true) : nil
        }
    }
}

/// Repeat (start over at the end) and the A-B loop: set A, set B
/// (engages), clear. One of the window's
/// accessories, so the More popover can group it with playback.
struct LoopControls: View {
    @Bindable var windowModel: VideoWindowModel

    var body: some View {
        Button {
            windowModel.toggleLoop()
            windowModel.startAutoHideTimer()
        } label: {
            Label(windowModel.loopsAtEnd ? "Repeat: On" : "Repeat: Off",
                  systemImage: windowModel.loopsAtEnd ? "repeat.circle.fill" : "repeat")
                .ravePlayerAccessoryLabel()
                .foregroundStyle(windowModel.loopsAtEnd ? Color.accentColor : .primary)
        }
        .help(windowModel.loopsAtEnd ? "Starts over at the end. Tap to play once." : "Plays once. Tap to start over at the end.")
        .accessibilityIdentifier("video.repeat")
        Button {
            windowModel.startAutoHideTimer()
            Task { await windowModel.loopController.handleButtonTap() }
        } label: {
            Label(windowModel.loopController.helpText, systemImage: windowModel.loopController.iconName)
                .ravePlayerAccessoryLabel()
                .foregroundStyle(windowModel.loopController.isEngaged ? Color.accentColor : .primary)
        }
        .help(windowModel.loopController.helpText)
        if windowModel.loopController.pointA != nil {
            Button {
                windowModel.loopController.clear()
                windowModel.startAutoHideTimer()
            } label: {
                Label("Clear A-B Loop", systemImage: "xmark.circle").ravePlayerAccessoryLabel()
            }
        }
    }
}

#if !os(tvOS)
/// Why videos keep opening silent, and the way to change it. Only the button
/// takes a tap.
struct MuteOnOpenNote: View {
    let openVideoSettings: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                Text("Videos open muted because Mute Videos on Open is on.")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "info.circle")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Button("Video Settings") {
                dismiss()
                openVideoSettings()
            }
            .font(.caption)
            .buttonStyle(.bordered)
            .accessibilityIdentifier("video.volume.settings")
        }
        .padding(12)
        .frame(width: 260, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
    }
}
#endif

/// Stable Audio, under the volume slider: available on native, stereo, and
/// object-audio players (`StableAudioSetting`).
struct StableAudioToggle: View {
    @Bindable var windowModel: VideoWindowModel
    @State private var speechModels = SpeechEnhancementModelManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(get: { windowModel.stableAudioOn },
                                 set: { windowModel.setStableAudio($0); windowModel.startAutoHideTimer() })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Stable Audio")
                    Text(speechModels.isInstalled && AudioEQ.shared.stableAudioMLEnabled
                         ? "AI speech separation"
                         : "Clear dialogue, even volume")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            #if !os(tvOS)
            .toggleStyle(.switch)
            #endif
            .accessibilityHint("Prefers surround when available, brings up quiet dialogue, and evens out loud scenes")

            if windowModel.stableAudioOn && !speechModels.isInstalled {
                if speechModels.isDownloading {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text(speechModels.statusMessage ?? "Downloading AI model…")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                } else {
                    Button {
                        windowModel.startAutoHideTimer()
                        Task {
                            await speechModels.download()
                            if let item = windowModel.audioPlayer?.currentItem {
                                await AudioEQ.shared.refreshAttachment(for: item, player: windowModel.audioPlayer)
                            }
                        }
                    } label: {
                        Label("Download AI Speech Model (6 MB)", systemImage: "arrow.down.circle")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
    }
}
