import OnScreenText
import RAVEUI
import SwiftUI

/// AI Narration, a section of the Equalizer menu (both shape the video's sound):
/// an effect, not a subtitle track. It reads the words written on the picture
/// (burned-in subtitles) a few seconds ahead and speaks them in the voice chosen
/// in Settings → AI Features → AI Narration, lowering the video's sound while it
/// speaks. Shown for the players that can read their picture, and only when
/// Settings offers it (`AINarrationSection.isOffered`).
struct AINarrationSection: View {
    let controller: SubtitleController
    @AppStorage(OnScreenTextSettings.areaKey, store: HypnosDefaults.store) private var area = OnScreenTextSettings.Area.bottom.rawValue

    var body: some View {
        let reader = controller.onScreen
        Toggle(isOn: Binding(get: { reader.enabled }, set: { _ in controller.toggleAINarration() })) {
            Label("AI Narration", systemImage: "waveform.badge.mic")
        }
        .accessibilityIdentifier("player.aiNarration.toggle")
        Text("Speaks the words written on the picture.")
            .font(.caption).foregroundStyle(.secondary)
        if reader.enabled {
            if reader.status != "On-Screen Text" {
                HStack(spacing: 8) {
                    if !reader.isBuffering { ProgressView().controlSize(.small) }
                    Text(reader.status).font(.caption)
                }
                .foregroundStyle(.secondary)
            }
            if reader.isBuffering {
                ProgressView(value: reader.lookaheadProgress)
                    .accessibilityLabel("Picture read ahead")
                Text("\(reader.readAheadSeconds, format: .number.precision(.fractionLength(1))) seconds read ahead", comment: "How far ahead of playback the on-screen text has been read")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if controller.isMutedForNarration {
                Text("The video is muted, so nothing is spoken.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(OnScreenTextSettings.Area.allCases.filter { $0 != .custom || area == $0.rawValue }) { choice in
                Button {
                    area = choice.rawValue
                    reader.region = OnScreenTextSettings.region
                } label: {
                    PlayerChoiceRow(String(localized: "Read: \(choice.title)", comment: "AI Narration: which area of the picture is read; the argument is an area such as Bottom"), isChecked: area == choice.rawValue)
                }
            }
        }
        if let error = reader.error {
            Text(error).font(.caption)
        }
    }
}
