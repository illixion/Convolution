/*
 Hypnos - the subtitle menu and overlay every player shows

 `SubtitleMenu` is a player-controls accessory: Off, then each track, with
 image tracks other than PGS listed but disabled, a row to pick a subtitle
 file of the viewer's own (always there, so a video with no subtitles and no
 AI captions can still get some) and the timing offset, which belongs with
 the choice it adjusts. `SubtitleOverlay` draws the selected
 track on the player's clock through RAVEUI, applying the timing offset.
 A stereo picture draws them into the picture instead (`StereoSubtitleFeeder`).
 */

import DebugTrace
import GeneratedCaptions
import OnScreenText
import RAVEMedia
import RAVEUI
import SwiftUI
import UniformTypeIdentifiers

struct SubtitleMenu: View {
    let controller: SubtitleController
    @State private var speakerModel = RAVESpeakerModel.shared
    #if os(iOS) || os(macOS)
    @State private var showsTranslate = false
    #endif
    #if !os(tvOS)
    @State private var showsFileImporter = false
    @State private var showsAppearance = false
    @State private var showsFinder = false
    @State private var finder: SubtitleFinderModel?
    #endif
    /// The menu opened or closed, for a caller that has to move a stereo
    /// picture out of its way (the same signal the video ornament's menus use).
    var onOpenChanged: (Bool) -> Void = { _ in }

    var body: some View {
        PlayerChoiceMenu(title: String(localized: "Subtitles"),
                         systemImage: controller.selected == nil ? "captions.bubble" : "captions.bubble.fill",
                         help: statusText, onOpenChanged: onOpenChanged) { close in
            Button { close(); controller.select(nil) } label: { item(String(localized: "Off", comment: "Subtitles off"), isSelected: controller.selected == nil) }
            if controller.canGenerate {
                Button { close(); controller.selectGenerated() } label: {
                    item(String(localized: "AI Captions"), isSelected: controller.generated.enabled)
                }
                if controller.generated.enabled {
                    if controller.generated.status != "AI captions" {
                        HStack(spacing: 8) {
                            if !controller.generated.isBuffering { ProgressView().controlSize(.small) }
                            Text(controller.generated.status.isEmpty ? String(localized: "Preparing AI captions…") : controller.generated.status)
                                .font(.caption)
                        }
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("captions.progress.status")
                    }
                    if controller.generated.isBuffering {
                        ProgressView(value: controller.generated.lookaheadProgress)
                            .accessibilityLabel("AI caption audio analyzed ahead")
                        Text("\(controller.generated.analysisBufferedSeconds, format: .number.precision(.fractionLength(1))) seconds analyzed ahead", comment: "How far ahead of playback the audio has been analyzed for AI captions")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            #if os(iOS) || os(macOS)
            if controller.canTranslate {
                Button { close(); showsTranslate = true } label: {
                    item(String(localized: "Translate…"), isSelected: controller.translator.isActive)
                }
                if case .failed(let message) = controller.translator.phase {
                    Text("Translation failed: \(message)").font(.caption).foregroundStyle(.red)
                }
            }
            #endif
            if let error = controller.generated.error {
                Text(error).font(.caption)
            }
            if let progress = speakerModel.progress {
                ProgressView(value: progress) { Text("Downloading Speaker Labels…") }
                Button("Cancel Download") { speakerModel.cancel() }
            } else if !speakerModel.isInstalled {
                Button { speakerModel.download() } label: {
                    item(String(localized: "Download Speaker Labels (97 MB)"), isSelected: false)
                }
            }
            if let error = speakerModel.error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            ForEach(controller.tracks) { track in
                Button { close(); controller.select(track) } label: {
                    item(controller.menuTitle(of: track), isSelected: controller.selected == track)
                }
                .disabled(!track.isPlayable)
            }
            if !controller.translationOptions.isEmpty {
                Menu {
                    ForEach(controller.translationOptions) { language in
                        Button { close(); controller.selectTranslation(language) } label: {
                            item(language.name, isSelected: controller.selected == .translated(to: language.code))
                        }
                    }
                } label: {
                    Label("Translate Captions To…", systemImage: "translate")
                }
                .menuStyle(.button)
                .accessibilityIdentifier("player.subtitles.translateTo")
            }
            #if !os(tvOS)
            Divider()
            Button {
                close()
                // After the popover has finished closing, so its close is
                // reported before the picker's open and the chrome stays up.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    showsFileImporter = true
                }
            } label: {
                Label("Choose Subtitle File…", systemImage: "doc.badge.plus")
            }
            .accessibilityIdentifier("player.subtitles.chooseFile")
            Button {
                close()
                // The finder is made here, so its close can reach the sheet below.
                let dismiss = $showsFinder
                finder = controller.onlineFinder { dismiss.wrappedValue = false }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    showsFinder = true
                }
            } label: {
                Label("Find Subtitles…", systemImage: "magnifyingglass")
            }
            .accessibilityIdentifier("player.subtitles.find")
            if let error = controller.fileError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            Button {
                close()
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    showsAppearance = true
                }
            } label: {
                Label("Subtitle Appearance…", systemImage: "textformat.size")
            }
            .accessibilityIdentifier("player.subtitles.appearance")
            if controller.canSyncNow {
                let listening = controller.autoSync.status == SubtitleAutoSync.listeningStatus
                Button {
                    if listening { controller.autoSync.cancel() } else { controller.syncSubtitlesNow() }
                } label: {
                    Label(listening ? String(localized: "Syncing Subtitles…") : String(localized: "Sync Subtitles Automatically"),
                          systemImage: "waveform.badge.magnifyingglass")
                }
                .accessibilityIdentifier("player.subtitles.syncNow")
                if let status = controller.autoSync.status {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            }
            if controller.selected != nil {
                Divider()
                SubtitleDelayControl(controller: controller)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
            }
            #endif
        }
        .accessibilityIdentifier("player.subtitles")
        #if !os(tvOS)
        .fileImporter(isPresented: $showsFileImporter, allowedContentTypes: Self.fileTypes) { result in
            switch result {
            case .success(let url): Task { await controller.loadFile(at: url) }
            case .failure(let error): AppLogger.subtitles.error("Subtitle file picker failed (\(error.logCode, privacy: .public))")
            }
        }
        // The picker is a menu too as far as the chrome is concerned: it
        // must not hide, and take the picker with it, while it is up.
        .onChange(of: showsFileImporter) { _, shown in onOpenChanged(shown) }
        .sheet(isPresented: $showsAppearance) { SubtitleAppearanceSheet() }
        .onChange(of: showsAppearance) { _, shown in onOpenChanged(shown) }
        .sheet(isPresented: $showsFinder) {
            if let finder { SubtitleFinderSheet(model: finder) }
        }
        .onChange(of: showsFinder) { _, shown in onOpenChanged(shown) }
        #endif
        #if os(iOS) || os(macOS)
        .sheet(isPresented: $showsTranslate) { SubtitleTranslateSheet(controller: controller) }
        #endif
    }

    #if !os(tvOS)
    /// SRT and WebVTT, which the parser reads. Plain text is allowed too: a
    /// system without a type for the extension reports it as that.
    private static let fileTypes: [UTType] = [
        UTType(filenameExtension: "srt"), UTType(filenameExtension: "vtt"), .plainText,
    ].compactMap { $0 }
    #endif

    private var statusText: String {
        if let error = controller.generated.error { return String(localized: "AI captions failed: \(error)", comment: "The argument is an error message") }
        if let error = controller.error { return String(localized: "Subtitles failed: \(error)", comment: "The argument is an error message") }
        if controller.isFetching { return String(localized: "Loading subtitles…") }
        return controller.selected.map { String(localized: "Subtitles: \($0.title)", comment: "Help text; the argument is a subtitle track") } ?? String(localized: "Subtitles")
    }

    private func item(_ title: String, isSelected: Bool) -> some View {
        PlayerChoiceRow(title, isChecked: isSelected)
    }
}

extension SubtitleController {
    /// A track's row in a subtitle menu. The chosen track says when it is
    /// still on its way (an embedded track's first extraction on the server
    /// can take minutes) or failed.
    func menuTitle(of track: LibrarySubtitleTrack) -> String {
        guard track.isPlayable else { return String(localized: "\(track.title) (Image, unsupported)", comment: "A subtitle track made of pictures, which can't be shown") }
        guard selected == track else { return track.title }
        if error != nil { return String(localized: "\(track.title) (Failed)", comment: "A subtitle track that failed to load") }
        if isFetching { return String(localized: "\(track.title) (Loading…)", comment: "A subtitle track that is loading") }
        return track.title
    }
}

/// The subtitle timing offset: a slider with fine steps either side of it
/// where there is one (a tenth of a second, which is what a drifting file
/// needs), steps on tvOS.
struct SubtitleDelayControl: View {
    @Bindable var controller: SubtitleController

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(String(format: "Subtitle offset: %+.1f s", controller.delay)).font(.caption)
            if let notice = controller.autoSyncNotice {
                HStack(spacing: 8) {
                    Label(notice.title, systemImage: "waveform.badge.checkmark")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Button("Undo") { controller.autoSync.undo() }
                        .font(.caption)
                        #if !os(tvOS)
                        .buttonStyle(.borderless)
                        #endif
                        .accessibilityIdentifier("player.subtitles.autoSync.undo")
                }
            }
            #if os(tvOS)
            HStack {
                Button("Earlier") { controller.delay -= 0.1 }
                Button("Later") { controller.delay += 0.1 }
                Button("Reset") { controller.delay = 0 }
            }
            #else
            HStack(spacing: 8) {
                Button { nudge(-0.1) } label: { Image(systemName: "minus") }
                    .accessibilityLabel("Show subtitles earlier")
                Slider(value: $controller.delay, in: -10 ... 10, step: 0.1)
                    .frame(minWidth: 120)
                Button { nudge(0.1) } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Show subtitles later")
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .controlSize(.small)
            HStack {
                Text("Earlier").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button("Reset") { controller.delay = 0 }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .disabled(controller.delay == 0)
                Spacer()
                Text("Later").font(.caption2).foregroundStyle(.secondary)
            }
            #endif
        }
    }

    #if !os(tvOS)
    private func nudge(_ step: Double) {
        controller.delay = min(max((controller.delay + step) * 10, -100), 100).rounded() / 10
    }
    #endif
}

/// A wait the viewer should see, and how far along it is when that is known.
struct SubtitleActivity: Equatable {
    var title: String
    var fraction: Double?
}

/// A small badge for the picture's corner: a progress bar (or a spinner when
/// the wait can't be measured) and what is being waited for. The text wraps
/// rather than being cut off.
struct SubtitleActivityBadge: View {
    let activity: SubtitleActivity
    /// Room around the badge: the picture's edge, or none in an ornament that pads it.
    var outerPadding: CGFloat = 32

    var body: some View {
        HStack(spacing: 14) {
            if let fraction = activity.fraction {
                ProgressView(value: min(1, max(0, fraction)))
                    #if !os(tvOS)
                    .progressViewStyle(.linear)
                    .frame(width: 90)
                    #else
                    .frame(width: 140)
                    #endif
            } else {
                ProgressView()
            }
            Text(activity.title)
                .font(.callout.weight(.medium))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .frame(maxWidth: 560, alignment: .leading)
        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .foregroundStyle(.white)
        .padding(outerPadding)
        .accessibilityElement(children: .combine)
        .allowsHitTesting(false)
    }
}

struct SubtitleOverlay: View {
    let controller: SubtitleController
    var pictureAspect: CGFloat?
    /// Room kept under the lower cues for controls over the picture.
    var bottomInset: CGFloat = 0
    /// Another wait to show in the same corner, under the subtitles' (Stable Audio getting ready).
    var otherActivity: SubtitleActivity?
    let filmTime: @MainActor () -> Double

    var body: some View {
        RAVESubtitleOverlay(track: controller.cues, pictureAspect: pictureAspect, bottomInset: bottomInset) {
            controller.cueTime(forFilmTime: filmTime())
        }
        .subtitleStyled()
        .overlay(alignment: .topTrailing) {
            VStack(alignment: .trailing, spacing: 12) {
                if let notice = controller.autoSyncNotice, controller.autoSync.showsBadge {
                    SubtitleAutoSyncBadge(notice: notice) { controller.autoSync.undo() }
                        .transition(.opacity)
                }
                if let activity = controller.activity {
                    SubtitleActivityBadge(activity: activity, outerPadding: 0)
                        .transition(.opacity)
                }
                if let otherActivity {
                    SubtitleActivityBadge(activity: otherActivity, outerPadding: 0)
                        .transition(.opacity)
                }
            }
            .padding(32)
        }
        .animation(.easeInOut(duration: 0.25), value: controller.activity)
        .animation(.easeInOut(duration: 0.25), value: otherActivity)
        .animation(.easeInOut(duration: 0.25), value: controller.autoSync.showsBadge)
    }
}

/// "Synced automatically (−2.4 s) · Undo", for the picture's corner, for a few seconds after a stored
/// subtitle's timing was corrected from the film's speech. Undo is also beside the timing control in the
/// Subtitles menu (the only place on tvOS, where the corner can't take focus).
struct SubtitleAutoSyncBadge: View {
    let notice: SubtitleAutoSyncNotice
    let undo: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform.badge.checkmark")
            Text(notice.title)
                .font(.callout.weight(.medium))
            #if !os(tvOS)
            Text("·").foregroundStyle(.secondary)
            Button("Undo", action: undo)
                .buttonStyle(.borderless)
                .font(.callout.weight(.semibold))
                .accessibilityIdentifier("player.subtitles.autoSync.badgeUndo")
            #endif
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .foregroundStyle(.white)
        #if os(tvOS)
        .allowsHitTesting(false)
        #endif
    }
}

#if os(visionOS)
/// Where a stereo picture shows its subtitles.
enum StereoSubtitleStyle: String, CaseIterable, Identifiable {
    /// Drawn into both eyes, in front of the content behind them.
    case inPicture
    /// On a band hung under the window (`SubtitleBand`).
    case belowPicture

    static let key = "subtitles.stereoStyle"
    var id: Self { self }
    var title: String {
        switch self {
        case .inPicture: String(localized: "In Picture", comment: "Subtitles in 3D: drawn into the picture")
        case .belowPicture: String(localized: "Below Picture", comment: "Subtitles in 3D: on a band under the picture")
        }
    }
}

/// Where a flat picture shows its subtitles: over it (`inPicture`) or on the
/// band hung under the window, as a stereo picture can. Its own setting, as
/// a film watched in 2D and in 3D may want them in different places.
enum FlatSubtitleStyle {
    static let key = "subtitles.flatStyle"
}

/// The flat picture's subtitle placement: over the picture or below it.
struct FlatSubtitleSettings: View {
    @AppStorage(FlatSubtitleStyle.key, store: HypnosDefaults.store) private var style = StereoSubtitleStyle.inPicture
    @AppStorage(SubtitleBandGap.key, store: HypnosDefaults.store) private var bandGap = SubtitleBandGap.defaultPoints

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Subtitles", selection: $style) {
                ForEach(StereoSubtitleStyle.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if style == .belowPicture {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Distance below picture: \(Int(bandGap)) pt").font(.caption)
                    Slider(value: $bandGap, in: SubtitleBandGap.range, step: 4)
                }
            }
        }
    }
}

/// Where the HDR luminance of subtitles drawn into a stereo picture is kept.
enum SubtitleHDRBrightness {
    static let key = "subtitles.hdrWhiteNits"
    static let defaultNits = StereoSubtitleFrame.defaultHDRWhiteNits
    static let range: ClosedRange<Double> = 80 ... 1000
}

/// How far subtitles drawn into a stereo picture sit from the depth chosen
/// for them: -1 (nearer) … 1 (farther), 0 being the automatic depth.
///
/// A disc's bitmap subtitles (PGS) keep their own setting: they are placed
/// where the disc put them, a different height from text subtitles and so
/// against different content, and read at another depth for the same offset.
enum SubtitleStereoDepth {
    static let key = "subtitles.stereoDepth"
    static let discKey = "subtitles.stereoDepthDisc"

    /// The setting for `track`'s kind of subtitles.
    static func key(for track: LibrarySubtitleTrack?) -> String {
        track?.isBitmap == true ? discKey : key
    }
    /// Each eye's shift at the slider's ends, as a fraction of the eye's
    /// width: about four times the automatic margin in front of the content.
    static let fullScale = 0.004

    static func depthOffset(_ value: Double) -> Double { value * fullScale }
}

/// How far the band of subtitles hung under a stereo picture
/// (`StereoSubtitleStyle.belowPicture`) sits below the window's edge.
///
/// It used to be fixed, raised to 84 and then 120 pt because the picture's
/// near content covered it from an angle (device, 2026-10-07). That was
/// before the stereo plane was recessed into the window (RAVESDK 7a79976),
/// so the default is close again and the viewer picks what clears their
/// content.
enum SubtitleBandGap {
    static let key = "subtitles.bandGap"
    static let defaultPoints = 20.0
    static let range: ClosedRange<Double> = 0 ... 160
}

/// The subtitle settings that only mean something in 3D: where they show
/// and, drawn into the picture, their depth and HDR brightness.
struct StereoSubtitleSettings: View {
    /// The player's subtitles: which kind is showing picks the depth setting.
    var subtitles: SubtitleController?
    @AppStorage(StereoSubtitleStyle.key, store: HypnosDefaults.store) private var style = StereoSubtitleStyle.inPicture
    @AppStorage(SubtitleStereoDepth.key, store: HypnosDefaults.store) private var textDepth = 0.0
    @AppStorage(SubtitleStereoDepth.discKey, store: HypnosDefaults.store) private var discDepth = 0.0
    @AppStorage(SubtitleHDRBrightness.key, store: HypnosDefaults.store) private var nits = SubtitleHDRBrightness.defaultNits
    @AppStorage(SubtitleBandGap.key, store: HypnosDefaults.store) private var bandGap = SubtitleBandGap.defaultPoints

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Subtitles in 3D", selection: $style) {
                ForEach(StereoSubtitleStyle.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if style == .belowPicture {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Distance below picture: \(Int(bandGap)) pt").font(.caption)
                    HStack {
                        Text("Closer").font(.caption2).foregroundStyle(.secondary)
                        Slider(value: $bandGap, in: SubtitleBandGap.range, step: 4)
                        Text("Lower").font(.caption2).foregroundStyle(.secondary)
                    }
                    Button("Reset Distance") { bandGap = SubtitleBandGap.defaultPoints }
                        .font(.caption)
                        .disabled(bandGap == SubtitleBandGap.defaultPoints)
                }
            }
            if style == .inPicture {
                VStack(alignment: .leading, spacing: 2) {
                    Text(isDisc ? "Disc subtitle depth: \(depthLabel)" : "Subtitle depth: \(depthLabel)").font(.caption)
                    HStack {
                        Text("Nearer").font(.caption2).foregroundStyle(.secondary)
                        Slider(value: depthBinding, in: -1 ... 1, step: 0.05)
                        Text("Farther").font(.caption2).foregroundStyle(.secondary)
                    }
                    Button("Reset Depth") { depth = 0 }
                        .font(.caption)
                        .disabled(depth == 0)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("HDR subtitle brightness: \(Int(nits)) nits").font(.caption)
                    Slider(value: $nits, in: SubtitleHDRBrightness.range, step: 10)
                    Text("For HDR videos. \(Int(SubtitleHDRBrightness.defaultNits)) nits matches HDR reference white.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var isDisc: Bool { subtitles?.selected?.isBitmap == true }

    private var depth: Double {
        get { isDisc ? discDepth : textDepth }
        nonmutating set { if isDisc { discDepth = newValue } else { textDepth = newValue } }
    }

    private var depthBinding: Binding<Double> {
        Binding(get: { depth }, set: { depth = $0 })
    }

    private var depthLabel: String {
        let percent = Int((abs(depth) * 100).rounded())
        if depth == 0 { return String(localized: "Automatic", comment: "Subtitle depth") }
        return depth > 0
            ? String(localized: "\(percent)% farther", comment: "Subtitle depth")
            : String(localized: "\(percent)% nearer", comment: "Subtitle depth")
    }
}

/// Feeds a stereo player the subtitles to draw into its picture.
///
/// SwiftUI drawn over a stereo video plane never comes out in front of it
/// (device, 2026-10-07), and a band hung under the window sat at the window's
/// depth while the picture's content reads nearer, so it was covered from an
/// angle. The pump draws the text into both eyes instead, in front of the
/// content behind it (RAVEMedia's StereoSubtitles.swift); this renders the
/// cues showing into images for it, sized for the eye they're drawn into.
/// Draws nothing itself.
struct StereoSubtitleFeeder: View {
    let controller: SubtitleController
    let filmTime: @MainActor () -> Double
    @Binding var frame: StereoSubtitleFrame?

    @AppStorage(SubtitleHDRBrightness.key, store: HypnosDefaults.store) private var hdrWhiteNits = SubtitleHDRBrightness.defaultNits
    @AppStorage(SubtitleStereoDepth.key, store: HypnosDefaults.store) private var textDepth = 0.0
    @AppStorage(SubtitleStereoDepth.discKey, store: HypnosDefaults.store) private var discDepth = 0.0
    @AppStorage(SubtitleAppearance.key, store: HypnosDefaults.store) private var styleJSON = ""
    @State private var version = 0

    private var depth: Double { controller.selected?.isBitmap == true ? discDepth : textDepth }

    var body: some View {
        RAVESubtitleCues(track: controller.cues, time: { controller.cueTime(forFilmTime: filmTime()) }) { showing in
            Color.clear
                .onChange(of: showing, initial: true) { _, cues in publish(cues) }
                .onChange(of: hdrWhiteNits) { publish(showing) }
                .onChange(of: textDepth) { publish(showing) }
                .onChange(of: discDepth) { publish(showing) }
                .onChange(of: styleJSON) { publish(showing) }
                .onChange(of: controller.selected) { publish(showing) }
        }
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onDisappear { frame = nil }
    }

    private func publish(_ cues: [RAVESubtitleCue]) {
        guard controller.selected != nil else {
            frame = nil
            return
        }
        version += 1
        let style = SubtitleAppearance.style(fromJSON: styleJSON)
        frame = StereoSubtitleFrame(version: version, hdrWhiteNits: hdrWhiteNits,
                                        depthOffset: SubtitleStereoDepth.depthOffset(depth)) { eyeSize in
            Self.render(cues, eyeSize: eyeSize, style: style)
        }
    }

    /// The flat players' styling at the flat players' proportions: text a
    /// twentieth of the picture's height, one image per edge. A bitmap cue
    /// (a disc's PGS) goes where the disc put it, at its own size.
    @MainActor
    static func render(_ cues: [RAVESubtitleCue], eyeSize: CGSize, style: RAVESubtitleStyle = .standard) -> [StereoSubtitle] {
        let bitmaps = cues.compactMap { cue -> StereoSubtitle? in
            guard let image = cue.image, let cgImage = image.makeImage() else { return nil }
            return StereoSubtitle(image: cgImage, placement: cue.placement == .top ? .top : .bottom,
                                      referenceEyeHeight: eyeSize.height, frame: image.frame)
        }
        let text = cues.filter { $0.image == nil }
        let fontSize = max(eyeSize.height * 0.05, 14)
        let groups: [(StereoSubtitle.Placement, [RAVESubtitleCue])] = [
            (.top, text.filter { $0.placement == .top }),
            (.bottom, text.filter { $0.placement == .bottom })
        ]
        return bitmaps + groups.compactMap { placement, group in
            guard !group.isEmpty else { return nil }
            let renderer = ImageRenderer(content: RAVESubtitleText(cues: group, fontSize: fontSize).environment(\.raveSubtitleStyle, style))
            renderer.proposedSize = ProposedViewSize(width: eyeSize.width, height: nil)
            // A point per eye pixel: the image is drawn 1:1 into the eye.
            renderer.scale = 1
            guard let image = renderer.cgImage else { return nil }
            return StereoSubtitle(image: image, placement: placement, referenceEyeHeight: eyeSize.height)
        }
    }
}

/// The strip under a stereo picture that subtitles show on with
/// `StereoSubtitleStyle.belowPicture`. It hangs under the window with the
/// controls (see `PlayerOrnamentStack`), not inside it: the window has to be
/// the picture alone for its edge to square the picture's corners.
struct SubtitleBand: View {
    static let height: CGFloat = 98

    let controller: SubtitleController
    let filmTime: @MainActor () -> Double

    var body: some View {
        RAVESubtitlePanel(track: controller.cues, fontSize: 30) {
            controller.cueTime(forFilmTime: filmTime())
        }
        .subtitleStyled()
        .frame(height: Self.height, alignment: .top)
    }
}

/// What hangs under a player window: the subtitle band if there is one,
/// then the controls. The ornament stays up for the subtitles while the
/// controls auto-hide, so they fade in place rather than the band jumping;
/// a hidden bar takes no input. `controlsVisible` is the animated value from
/// `playerChromeOrnament`, so the bar rises into place and sinks away.
///
/// A `prompt` (Skip Intro, Undo) takes the bar's place while it is hidden
/// and hangs under it while it shows, sliding between the two with the bar,
/// so the bar never moves for it. Under the window rather than over the
/// picture: SwiftUI drawn over a stereo picture never shows in front of it.
struct PlayerOrnamentStack<Controls: View>: View {
    var subtitles: SubtitleController? = nil
    let controlsVisible: Bool
    var prompt: AnyView? = nil
    /// Space between the window's bottom edge and the controls. The
    /// subtitle band, when there is one, hangs first at its own adjustable
    /// distance instead (`SubtitleBandGap`).
    let gap: CGFloat
    var filmTime: @MainActor () -> Double = { 0 }
    @ViewBuilder let controls: Controls

    @AppStorage(SubtitleBandGap.key, store: HypnosDefaults.store) private var bandGap = SubtitleBandGap.defaultPoints
    @State private var controlsHeight: CGFloat = 0
    /// The last prompt, kept in the tree while it fades out: a removal
    /// transition inside an ornament cut it in a single frame (measured on
    /// the simulator), so the exit is driven by opacity instead.
    @State private var heldPrompt: AnyView?
    @State private var releasePrompt: Task<Void, Never>?

    /// Whether the ornament has anything besides the controls to show.
    static func keepsMounted(subtitles: SubtitleController?, hasPrompt: Bool) -> Bool {
        subtitles != nil || hasPrompt
    }

    var body: some View {
        VStack(spacing: 0) {
            if let subtitles {
                SubtitleBand(controller: subtitles, filmTime: filmTime)
            }
            // The bar's room goes with it as it hides, so a prompt that
            // takes its place sits right under the window rather than a bar's
            // height below it. Measured at its own height, as a collapsed
            // frame would otherwise squeeze it into another layout.
            controls
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if $0 > 0 { controlsHeight = $0 } }
                .modifier(PlayerChromeReveal(shown: controlsVisible))
                .frame(height: controlsVisible ? (controlsHeight > 0 ? controlsHeight : nil) : 0, alignment: .top)
            if let shownPrompt = prompt ?? heldPrompt {
                shownPrompt
                    .padding(.top, controlsVisible ? 12 : 0)
                    .opacity(prompt != nil ? 1 : 0)
                    .scaleEffect(prompt != nil ? 1 : 0.92, anchor: .top)
                    .allowsHitTesting(prompt != nil)
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .top)))
            }
        }
        .padding(.top, subtitles != nil ? bandGap : gap)
        .animation(.easeInOut(duration: 0.2), value: prompt == nil)
        .onChange(of: prompt == nil, initial: true) { _, gone in
            releasePrompt?.cancel()
            if !gone {
                heldPrompt = prompt
            } else {
                releasePrompt = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(220))
                    guard !Task.isCancelled else { return }
                    heldPrompt = nil
                }
            }
        }
    }
}
#endif

