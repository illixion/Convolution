import RAVEMedia
import SwiftUI

/// Settings → Equalizer: the one curve every player uses. The graph editor is a sheet (not on tvOS,
/// which has no pointer: there the presets are the control).
struct AudioEQSettingsSections: View {
    @Bindable private var eq = AudioEQ.shared
    @State private var speechModels = SpeechEnhancementModelManager.shared
    @State private var showsEditor = false

    private var presets: [EQPreset] { EQPreset.builtIns + eq.customPresets }

    /// The preset in force, or nil for a hand-made curve.
    private var presetSelection: Binding<UUID?> {
        Binding(
            get: { presets.first { eq.matches($0) }?.id },
            set: { id in
                guard let preset = presets.first(where: { $0.id == id }) else { return }
                eq.apply(preset)
            }
        )
    }

    var body: some View {
        Section {
            Toggle("Equalizer", isOn: Binding(get: { eq.settings.enabled }, set: { eq.setEnabled($0) }))
            Picker("Preset", selection: presetSelection) {
                if presetSelection.wrappedValue == nil { Text("Custom", comment: "Equalizer preset: a curve that matches no preset").tag(UUID?.none) }
                ForEach(presets) { Text($0.name).tag(Optional($0.id)) }
            }
            .disabled(!eq.settings.enabled)
            #if !os(tvOS)
            Button("Edit Equalizer…") { showsEditor = true }
            #endif
        } header: {
            Text("Equalizer")
        } footer: {
            Text("One curve for everything you play: videos, films, music and streams. It is also on each player's bar.")
        }
        .onAppear {
            eq.reloadPresets()
            speechModels.refreshStatus()
        }
        #if !os(tvOS)
        .sheet(isPresented: $showsEditor, onDismiss: { eq.reloadPresets() }) { AudioEQEditorSheet() }
        #endif

        Section {
            Toggle("AI Speech Separation", isOn: Binding(
                get: { eq.stableAudioMLEnabled },
                set: {
                    eq.stableAudioMLEnabled = $0
                    StableAudioSetting.useML = $0
                }
            ))
            Picker("Background Attenuation", selection: Binding(
                get: { Int(eq.stableAudioDuckingDB.rounded()) },
                set: {
                    let db = Float($0)
                    eq.stableAudioDuckingDB = db
                    StableAudioSetting.duckingDB = db
                }
            )) {
                Text("Subtle (-6 dB)").tag(6)
                Text("Balanced (-10 dB)").tag(10)
                Text("Strong (-15 dB)").tag(15)
            }
            .disabled(!eq.stableAudioMLEnabled)

            if speechModels.isDownloading {
                HStack {
                    Text(speechModels.statusMessage ?? "Downloading…")
                    Spacer()
                    if let p = speechModels.downloadProgress {
                        ProgressView(value: p).frame(width: 80)
                    } else {
                        ProgressView()
                    }
                }
            } else if speechModels.isInstalled {
                LabeledContent("Speech Model", value: "Installed (DeepFilterNet3)")
                Button("Remove Speech Model", role: .destructive) {
                    try? speechModels.remove()
                }
            } else {
                Button("Download AI Speech Model (6 MB)") {
                    Task { await speechModels.download() }
                }
            }
            if let error = speechModels.error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        } header: {
            Text("Stable Audio")
        } footer: {
            Text("Separates speech from music and effects ahead of playback using Core ML on the Neural Engine, keeping dialogue clear without ducking the whole mix.")
        }
    }
}

/// The page, for platforms that give each settings page its own form.
struct AudioEQSettingsPage: View {
    var body: some View {
        SettingsPage("Equalizer") { AudioEQSettingsSections() }
    }
}
