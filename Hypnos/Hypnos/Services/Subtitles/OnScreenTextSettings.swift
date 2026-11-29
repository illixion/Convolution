/*
 Hypnos - On-Screen Text settings

 AI Narration reads a video's burned-in subtitles off the picture and speaks
 them (`OnScreenText` in Packages/GeneratedCaptions; an effect in a video's
 AI Narration menu, not a subtitle track). These are its saved choices: the voice,
 how fast, and where in the picture to look. Read on every pass of the
 reader's loop, so a change applies to the next line; never written during
 playback (see "Never write to HypnosDefaults.store" in CLAUDE.md).
 */

import AVFoundation
import Foundation
import OnScreenText

enum OnScreenTextSettings {
    /// Whether AI Narration is offered in the players at all. Off until the
    /// viewer turns it on; turning it on only adds the menu, it never starts
    /// narrating a video by itself.
    static let availableKey = "onScreenText.available"
    static let voiceKey = "onScreenText.voice"
    static let rateKey = "onScreenText.rate"
    static let areaKey = "onScreenText.area"
    static let customTopKey = "onScreenText.customTop"
    static let customBottomKey = "onScreenText.customBottom"
    static let scriptKey = "onScreenText.script"

    /// Where to look for subtitles.
    enum Area: String, CaseIterable, Identifiable {
        case bottom, top, whole, custom
        var id: String { rawValue }
        var title: String {
            switch self {
            case .bottom: String(localized: "Bottom", comment: "On-Screen Text: where to look for subtitles in the picture")
            case .top: String(localized: "Top", comment: "On-Screen Text: where to look for subtitles in the picture")
            case .whole: String(localized: "Whole Picture", comment: "On-Screen Text: where to look for subtitles in the picture")
            case .custom: String(localized: "onScreenText.area.custom", defaultValue: "Custom Area", comment: "On-Screen Text: where to look for subtitles in the picture; an area the user drew")
            }
        }
    }

    /// The writing system of the text to read, which picks the text reader's model.
    static var script: OnScreenTextOCRModels.Script {
        HypnosDefaults.store.string(forKey: scriptKey).flatMap(OnScreenTextOCRModels.Script.init) ?? .latin
    }

    static func title(for script: OnScreenTextOCRModels.Script) -> String {
        switch script {
        case .latin: String(localized: "Latin Letters", comment: "On-Screen Text: the writing system of the text to read; covers English, French, German, Spanish and similar languages")
        case .cyrillic: String(localized: "Cyrillic", comment: "On-Screen Text: the writing system of the text to read; covers Russian, Ukrainian, Bulgarian and similar languages")
        case .greek: String(localized: "Greek", comment: "On-Screen Text: the writing system of the text to read")
        case .korean: String(localized: "Korean", comment: "On-Screen Text: the writing system of the text to read")
        case .chineseJapanese: String(localized: "Chinese and Japanese", comment: "On-Screen Text: the writing system of the text to read; also reads English")
        }
    }

    static var isAvailable: Bool {
        HypnosDefaults.store.object(forKey: availableKey) as? Bool ?? false
    }

    /// AI Narration speaks what it reads; there is no reading without it.
    static var narrates: Bool { true }

    static var area: Area {
        HypnosDefaults.store.string(forKey: areaKey).flatMap(Area.init) ?? .bottom
    }

    /// The custom band, as fractions of the picture from the top.
    static var customTop: Double { HypnosDefaults.store.object(forKey: customTopKey) as? Double ?? 0.55 }
    static var customBottom: Double { HypnosDefaults.store.object(forKey: customBottomKey) as? Double ?? 1 }

    static var region: OnScreenTextRegion {
        switch area {
        case .bottom: .bottom
        case .top: .top
        case .whole: .wholePicture
        case .custom:
            OnScreenTextRegion(top: min(customTop, customBottom - 0.05), bottom: max(customBottom, customTop + 0.05))
        }
    }

    static var narratorSettings: OnScreenTextNarrator.Settings {
        let defaults = HypnosDefaults.store
        let rate = defaults.object(forKey: rateKey) as? Double ?? 1
        return OnScreenTextNarrator.Settings(voiceIdentifier: defaults.string(forKey: voiceKey),
                                             rate: Float(min(max(rate, 0.5), 1.5)))
    }

    /// The voices worth offering: the system's, best quality first, the
    /// viewer's language before others, novelty voices left out.
    static func voices() -> [AVSpeechSynthesisVoice] {
        let language = AVSpeechSynthesisVoice.currentLanguageCode()
        let base = String(language.prefix(2))
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { !$0.voiceTraits.contains(.isNoveltyVoice) }
            .sorted { a, b in
                let ar = rank(a, base), br = rank(b, base)
                if ar != br { return ar < br }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }

    private static func rank(_ voice: AVSpeechSynthesisVoice, _ base: String) -> Int {
        let personal = voice.voiceTraits.contains(.isPersonalVoice) ? 0 : 1
        let sameLanguage = voice.language.hasPrefix(base) ? 0 : 1
        let quality = 3 - voice.quality.rawValue   // premium 3, enhanced 2, default 1
        return personal * 100 + sameLanguage * 10 + quality
    }

    static func qualityLabel(_ voice: AVSpeechSynthesisVoice) -> String {
        if voice.voiceTraits.contains(.isPersonalVoice) { return String(localized: "Personal Voice", comment: "Speech voice quality") }
        switch voice.quality {
        case .premium: return String(localized: "Premium", comment: "Speech voice quality")
        case .enhanced: return String(localized: "Enhanced", comment: "Speech voice quality")
        default: return String(localized: "Default", comment: "Speech voice quality")
        }
    }
}
