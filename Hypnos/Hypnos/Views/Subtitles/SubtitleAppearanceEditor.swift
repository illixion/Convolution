/*
 Hypnos - how text subtitles look

 One saved look for every player (`subtitles.style`, a `RAVESubtitleStyle` as
 JSON): size, lettering, text and plate colours with opacity, an edge, and the
 distance from the picture's edge. RAVEUI's `RAVESubtitleText` reads it from
 the environment, so `.subtitleStyled()` on a player's subtitle view is all a
 caller needs; the stereo renderer passes it in by hand (`SubtitleAppearance.style`).

 `SubtitleAppearanceEditor` is the form: Settings → Subtitles shows it, and the
 subtitle menu opens it in a sheet beside the track choice. Bitmap subtitles
 (a disc's PGS) are pictures and keep their own look.
 */

import RAVEUI
import SwiftUI

enum SubtitleAppearance {
    static let key = "subtitles.style"

    static func style(fromJSON json: String) -> RAVESubtitleStyle {
        RAVESubtitleStyle(json: json) ?? .standard
    }

    /// The looks offered as one tap.
    static let presets: [(name: String, style: RAVESubtitleStyle)] = {
        var classic = RAVESubtitleStyle()
        classic.textColor = .yellow
        classic.backgroundOpacity = 0
        classic.edge = .outline
        classic.weight = .bold
        var contrast = RAVESubtitleStyle()
        contrast.textColor = .yellow
        contrast.backgroundOpacity = 0.9
        contrast.weight = .bold
        contrast.sizeScale = 1.3
        var large = RAVESubtitleStyle()
        large.sizeScale = 1.6
        large.backgroundOpacity = 0.75
        return [(String(localized: "Default", comment: "Subtitle style preset"), .standard),
                (String(localized: "Classic", comment: "Subtitle style preset"), classic),
                (String(localized: "High Contrast", comment: "Subtitle style preset"), contrast),
                (String(localized: "Large", comment: "Subtitle style preset"), large)]
    }()
}

private struct SubtitleStyledModifier: ViewModifier {
    @AppStorage(SubtitleAppearance.key, store: HypnosDefaults.store) private var json = ""

    func body(content: Content) -> some View {
        content.environment(\.raveSubtitleStyle, SubtitleAppearance.style(fromJSON: json))
    }
}

extension View {
    /// Draws the subtitles below this view in the viewer's saved look.
    func subtitleStyled() -> some View { modifier(SubtitleStyledModifier()) }
}

struct SubtitleAppearanceEditor: View {
    private static func weightName(_ weight: RAVESubtitleStyle.Weight) -> String {
        switch weight {
        case .regular: String(localized: "Regular", comment: "Subtitle font weight")
        case .medium: String(localized: "Medium", comment: "Subtitle font weight")
        case .semibold: String(localized: "Semibold", comment: "Subtitle font weight")
        case .bold: String(localized: "Bold", comment: "Subtitle font weight")
        }
    }

    @AppStorage(SubtitleAppearance.key, store: HypnosDefaults.store) private var json = ""
    #if os(visionOS)
    @AppStorage(SubtitleHDRBrightness.key, store: HypnosDefaults.store) private var nits = SubtitleHDRBrightness.defaultNits
    #endif

    private var style: Binding<RAVESubtitleStyle> {
        Binding(get: { SubtitleAppearance.style(fromJSON: json) },
                set: { json = $0 == .standard ? "" : $0.json })
    }

    var body: some View {
        Section("Preview") {
            SubtitlePreview(style: style.wrappedValue)
                .listRowInsets(EdgeInsets())
            SubtitleChoice("Preset", selection: presetBinding,
                           options: [(String(localized: "subtitles.stylePreset.custom", defaultValue: "Custom", comment: "Subtitle style preset picker: a style that matches none of the presets"), "")] + SubtitleAppearance.presets.map { ($0.name, $0.name) })
        }
        Section("Text") {
            SubtitleStyleSlider(title: "Size", value: style.sizeScale, range: RAVESubtitleStyle.sizeRange, step: 0.1,
                                format: { "\(Int(($0 * 100).rounded()))%" })
            SubtitleChoice("Weight", selection: style.weight,
                           options: RAVESubtitleStyle.Weight.allCases.map { (Self.weightName($0), $0) })
            SubtitleChoice("Font", selection: style.design,
                           options: [(String(localized: "Standard", comment: "Subtitle font design"), .standard), (String(localized: "Serif", comment: "Subtitle font design"), .serif),
                                     (String(localized: "Rounded", comment: "Subtitle font design"), .rounded), (String(localized: "Monospaced", comment: "Subtitle font design"), .monospaced)])
            SubtitleColorRow(title: "Color", color: style.textColor)
            SubtitleStyleSlider(title: "Opacity", value: style.textOpacity, range: 0.1 ... 1, step: 0.05,
                                format: { "\(Int(($0 * 100).rounded()))%" })
            SubtitleChoice("Edge", selection: style.edge,
                           options: [(String(localized: "None", comment: "Subtitle edge"), .none), (String(localized: "Drop Shadow", comment: "Subtitle edge"), .dropShadow), (String(localized: "Outline", comment: "Subtitle edge"), .outline)])
            if style.wrappedValue.edge != .none {
                SubtitleColorRow(title: "Edge Color", color: style.edgeColor)
            }
        }
        Section("Background") {
            SubtitleColorRow(title: "Color", color: style.backgroundColor)
            SubtitleStyleSlider(title: "Opacity", value: style.backgroundOpacity, range: 0 ... 1, step: 0.05,
                                format: { $0 == 0 ? String(localized: "None", comment: "Subtitle background opacity: no background") : "\(Int(($0 * 100).rounded()))%" })
        }
        Section {
            SubtitleStyleSlider(title: "Distance from Edge", value: style.marginScale, range: RAVESubtitleStyle.marginRange,
                                step: 0.1, format: { "\(Int(($0 * 100).rounded()))%" })
            #if os(visionOS)
            SubtitleStyleSlider(title: "HDR Brightness (3D)", value: $nits, range: SubtitleHDRBrightness.range, step: 10,
                                format: { String(localized: "\(Int($0)) nits", comment: "Brightness in nits") })
            #endif
        } header: {
            Text("Position")
        } footer: {
            #if os(visionOS)
            Text("HDR brightness is for subtitles drawn into a 3D picture of an HDR video; \(Int(SubtitleHDRBrightness.defaultNits)) nits matches HDR reference white. Where subtitles show in 3D is in the video's Adjustments.")
            #else
            Text("Applies to every video's text subtitles. A disc's picture subtitles keep their own look.")
            #endif
        }
        Section {
            Button("Reset to Default", role: .destructive) {
                json = ""
                #if os(visionOS)
                nits = SubtitleHDRBrightness.defaultNits
                #endif
            }
            .disabled(json.isEmpty)
        }
    }

    private var presetBinding: Binding<String> {
        Binding(get: { SubtitleAppearance.presets.first { $0.style == style.wrappedValue }?.name ?? "" },
                set: { name in
                    if let preset = SubtitleAppearance.presets.first(where: { $0.name == name }) { style.wrappedValue = preset.style }
                })
    }
}

/// Settings → Subtitles.
struct SubtitleSettingsPage: View {
    var body: some View {
        SettingsPage("Subtitles") {
            SubtitleOnlineSearchSection()
            SubtitleAutoSyncSection()
            SubtitleAppearanceEditor()
        }
    }
}

/// The free SubDL key behind the player's Find Subtitles, on every platform.
private struct SubtitleOnlineSearchSection: View {
    @State private var key = KeychainStore.string(for: .subdlAPIKey) ?? ""

    var body: some View {
        Section {
            TextField("SubDL API Key", text: $key)
                .autocorrectionDisabled()
                #if !os(macOS)
                .textInputAutocapitalization(.never)
                #endif
                .onSubmit(save)
                .onDisappear(perform: save)
                .task {
                    let synced = await SubdlKeySync.refresh()
                    if key.isEmpty { key = synced }
                }
        } header: {
            Text("Find Subtitles Online")
        } footer: {
            Text("The player's Subtitles menu can search SubDL for the title playing. Register free at subdl.com, copy the API key from your account, and enter it here. It is kept in this device's Keychain and, when your Jellyfin server has the Convolution plugin, on the server too, so your other devices pick it up by themselves. Without a key, Find Subtitles shows how to get one.")
        }
    }

    private func save() {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != SubdlKeySync.localKey else { return }
        Task { await SubdlKeySync.save(trimmed) }
    }
}

/// Whether a downloaded subtitle is put in step with the film's speech by itself (`SubtitleAutoSync`).
private struct SubtitleAutoSyncSection: View {
    @AppStorage(SubtitleAutoSyncSetting.key, store: HypnosDefaults.store) private var isOn = true

    var body: some View {
        Section {
            Toggle("Sync Downloaded Subtitles Automatically", isOn: $isOn)
                .accessibilityIdentifier("settings.subtitles.autoSync")
        } header: {
            Text("Timing")
        } footer: {
            Text("When a subtitle found online is out of step with the film, Convolution listens for where people speak in the first few minutes and shifts the subtitle to match, if it is sure. The audio is analyzed on this device. The new timing is kept with the subtitle, and Undo puts it back.")
        }
    }
}

/// The saved look over a picture-like backdrop, as it will be drawn.
private struct SubtitlePreview: View {
    let style: RAVESubtitleStyle

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.55), Color(white: 0.12)], startPoint: .top, endPoint: .bottom)
            VStack {
                Spacer()
                RAVESubtitleText(cues: [Self.sample], fontSize: 20)
                    .padding(.bottom, 20 * style.marginScale)
            }
        }
        .environment(\.raveSubtitleStyle, style)
        .frame(height: 150)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Subtitle preview")
    }

    private static let sample = RAVESubtitleCue(start: 0, end: 1, text: AttributedString("This is how subtitles look.\nSecond line of the same caption."))
}

/// A choice among named options: a menu picker, or on tvOS (where a Picker
/// stalls focus in Settings) a title and full-width checkmarked rows.
private struct SubtitleChoice<Value: Hashable>: View {
    let title: LocalizedStringKey
    @Binding var selection: Value
    let options: [(name: String, value: Value)]
    var isSelected: ((Value) -> Bool)?

    init(_ title: LocalizedStringKey, selection: Binding<Value>, options: [(String, Value)], isSelected: ((Value) -> Bool)? = nil) {
        self.title = title
        _selection = selection
        self.options = options.map { (name: $0.0, value: $0.1) }
        self.isSelected = isSelected
    }

    var body: some View {
        #if os(tvOS)
        Text(title).font(.headline)
        ForEach(options.indices, id: \.self) { index in
            Button { selection = options[index].value } label: {
                HStack {
                    Text(options[index].name)
                    Spacer()
                    if isSelected?(options[index].value) ?? (selection == options[index].value) { Image(systemName: "checkmark") }
                }
            }
        }
        #else
        Picker(title, selection: $selection) {
            ForEach(options.indices, id: \.self) { Text(options[$0].name).tag(options[$0].value) }
        }
        #endif
    }
}

private struct SubtitleStyleSlider: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: (Double) -> String

    var body: some View {
        #if os(tvOS)
        let stops = (0 ..< 6).map { range.lowerBound + (range.upperBound - range.lowerBound) * Double($0) / 5 }
        SubtitleChoice(title, selection: $value, options: stops.map { (format($0), $0) },
                       isSelected: { abs($0 - value) < (range.upperBound - range.lowerBound) / 10 })
        #else
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(format(value)).foregroundStyle(.secondary).monospacedDigit()
            }
            Slider(value: $value, in: range, step: step)
                .accessibilityLabel(title)
        }
        #endif
    }
}

/// Swatches, and on platforms that have one the system color picker.
private struct SubtitleColorRow: View {
    let title: LocalizedStringKey
    @Binding var color: RAVESubtitleStyle.RGB
    @Environment(\.self) private var environment

    var body: some View {
        #if os(tvOS)
        SubtitleChoice(title, selection: $color,
                       options: RAVESubtitleStyle.RGB.swatches.map { (Self.name(of: $0), $0) })
        #else
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                Spacer()
                ColorPicker(title, selection: pickerBinding, supportsOpacity: false)
                    .labelsHidden()
            }
            HStack(spacing: 10) {
                ForEach(RAVESubtitleStyle.RGB.swatches, id: \.self) { swatch in
                    Button { color = swatch } label: {
                        Circle().fill(swatch.color)
                            .frame(width: 26, height: 26)
                            .overlay(Circle().strokeBorder(.secondary.opacity(0.6), lineWidth: 1))
                            .overlay { if swatch == color { Image(systemName: "checkmark").font(.caption.bold())
                                .foregroundStyle(swatch == .white || swatch == .yellow ? .black : .white) } }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Self.name(of: swatch))
                }
            }
        }
        #endif
    }

    #if !os(tvOS)
    private var pickerBinding: Binding<Color> {
        Binding(get: { color.color },
                set: { new in
                    let resolved = new.resolve(in: environment)
                    color = .init(Double(min(max(resolved.red, 0), 1)), Double(min(max(resolved.green, 0), 1)),
                                  Double(min(max(resolved.blue, 0), 1)))
                })
    }
    #endif

    private static func name(of rgb: RAVESubtitleStyle.RGB) -> String {
        switch rgb {
        case .white: String(localized: "White", comment: "Subtitle color")
        case .yellow: String(localized: "Yellow", comment: "Subtitle color")
        case .cyan: String(localized: "Cyan", comment: "Subtitle color")
        case .green: String(localized: "Green", comment: "Subtitle color")
        case .pink: String(localized: "Pink", comment: "Subtitle color")
        case .orange: String(localized: "Orange", comment: "Subtitle color")
        case .gray: String(localized: "Gray", comment: "Subtitle color")
        case .black: String(localized: "Black", comment: "Subtitle color")
        default: String(localized: "subtitles.color.custom", defaultValue: "Custom", comment: "Subtitle color that matches no swatch")
        }
    }
}

#if !os(tvOS)
/// The editor in a sheet, for the subtitle menu.
struct SubtitleAppearanceSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form { SubtitleAppearanceEditor() }
                .formStyle(.grouped)
                .navigationTitle("Subtitle Appearance")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 560)
        #endif
    }
}
#endif
