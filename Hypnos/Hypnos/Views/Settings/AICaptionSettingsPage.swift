import GeneratedCaptions
import Speech
import SwiftUI
#if os(iOS) || os(macOS)
import Translation
#endif

/// The speech locale for a saved or device language. Apple lists `en_US` where the
/// system says `en-US`, so identifiers are compared as BCP 47.
enum SpeechLocaleMatch {
    static func match(_ identifier: String, in locales: [Locale]) -> Locale? {
        let wanted = Locale(identifier: identifier)
        let tag = wanted.identifier(.bcp47).lowercased()
        if let exact = locales.first(where: { $0.identifier(.bcp47).lowercased() == tag }) { return exact }
        guard let language = wanted.language.languageCode?.identifier(.alpha2) else { return nil }
        var candidates = locales.filter { $0.language.languageCode?.identifier(.alpha2) == language }
        if let script = wanted.language.script {
            let sameScript = candidates.filter { $0.language.script == script }
            if !sameScript.isEmpty { candidates = sameScript }
        }
        // Not simply the first: the list is sorted, so that is `en_AU` for English.
        for region in [wanted.region, Locale.current.region, language == "en" ? .unitedStates : nil] {
            if let region, let match = candidates.first(where: { $0.region == region }) { return match }
        }
        return candidates.first
    }
}

struct AICaptionSettingsPage: View {
    @AppStorage("captions.locale", store: HypnosDefaults.store) private var locale = Locale.preferredLanguages.first ?? "en-US"
    @AppStorage("captions.speakers", store: HypnosDefaults.store) private var speakers = true
    @State private var locales: [Locale] = []
    var body: some View {
        SettingsPage("AI Captions") {
            Section {
                #if os(tvOS)
                ForEach(locales, id: \.identifier) { language in
                    Button {
                        locale = language.identifier
                    } label: {
                        HStack {
                            Text(Locale.current.localizedString(forIdentifier: language.identifier) ?? language.identifier)
                            Spacer()
                            if locale == language.identifier { Image(systemName: "checkmark") }
                        }
                    }
                }
                #else
                Picker("Spoken Language", selection: $locale) {
                    if !locales.contains(where: { $0.identifier == locale }) {
                        Text(Locale.current.localizedString(forIdentifier: locale) ?? locale).tag(locale)
                    }
                    ForEach(locales, id: \.identifier) { language in
                        Text(Locale.current.localizedString(forIdentifier: language.identifier) ?? language.identifier)
                            .tag(language.identifier)
                    }
                }
                #endif
                Toggle("Label Speakers", isOn: $speakers)
                    .disabled(!RAVESpeakerModel.shared.isInstalled)
            } footer: {
                Text("Choose AI Captions in a video's subtitle menu. Speech is recognized on this device. Apple downloads the selected language on first use. Language and speaker settings apply the next time AI Captions starts.")
            }
            SpeakerModelSection()
            #if os(iOS) || os(macOS)
            TranslationTargetSection()
            #endif
            Section {
                Text("Audio is analyzed ahead of the picture. Playback may briefly buffer both sound and picture to let captions catch up. Live streams need enough buffered audio and require OS 27 or later.")
                    .foregroundStyle(.secondary)
            }
        }
        .task {
            locales = await SpeechTranscriber.supportedLocales.sorted { $0.identifier < $1.identifier }
            let preferred = HypnosDefaults.store.string(forKey: "captions.locale")
                ?? Locale.preferredLanguages.first ?? Locale.current.identifier
            if let match = SpeechLocaleMatch.match(preferred, in: locales)
                ?? SpeechLocaleMatch.match(Locale.current.identifier, in: locales)
                ?? SpeechLocaleMatch.match("en-US", in: locales) {
                locale = match.identifier
            } else if let first = locales.first {
                locale = first.identifier
            }
        }
    }
}

/// Shared with the existing AI 3D model manager: one install/delete workflow.
struct SpeakerModelSection: View {
    @State private var model = RAVESpeakerModel.shared
    @State private var confirmDelete = false
    var body: some View {
        Section {
            if let progress = model.progress {
                ProgressView(value: progress) { Text("Downloading Speaker Labels…") }
                Button("Cancel Download") { model.cancel() }
            } else if model.isInstalled {
                LabeledContent("Speaker Labels", value: "Installed")
                Button("Delete Speaker Model", role: .destructive) { confirmDelete = true }
                    .disabled(model.isInUse)
            } else {
                Button("Download Speaker Labels (97 MB)") { model.download() }
            }
            if let error = model.error { Text(error).foregroundStyle(.red).font(.caption) }
            Link("Model details and license", destination: URL(string: "https://huggingface.co/FluidInference/diar-streaming-sortformer-coreml")!)
        } header: { Text("Speaker Model") }
        footer: {
            Text("Optional download from FluidInference on Hugging Face. Labels up to four speakers. Close AI Captions before deleting an in-use model. No computer or model conversion is needed. " + RAVESpeakerModel.attribution)
        }
        .confirmationDialog("Delete the speaker model?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { model.delete() }
        }
    }
}

#if os(iOS) || os(macOS)
/// The language "Translate" in a subtitle menu starts with.
struct TranslationTargetSection: View {
    @AppStorage(SubtitleTranslationSupport.targetKey, store: HypnosDefaults.store) private var target = ""
    @State private var languages: [Locale.Language] = []

    var body: some View {
        Section {
            Picker("Translate To", selection: $target) {
                Text("System Language (\(SubtitleTranslationSupport.name(of: SubtitleTranslationSupport.systemLanguage)))").tag("")
                ForEach(languages, id: \.minimalIdentifier) { language in
                    Text(SubtitleTranslationSupport.name(of: language)).tag(language.minimalIdentifier)
                }
            }
        } header: {
            Text("Subtitle Translation")
        } footer: {
            Text("Translate in a video's subtitle menu turns YouTube's automatic captions or AI Captions into this language, on this device. Apple downloads a language the first time it is used.")
        }
        .task { languages = await SubtitleTranslationSupport.supportedLanguages() }
    }
}
#endif
