import RAVEUI
import SwiftUI

/// The streaming quality choice for a Library title: a menu on the bar, a
/// popover of rows inside the control strip's More (see `PlayerChoiceMenu`).
/// It lists what this title can actually be streamed at
/// (`LibraryStreamQuality.offered`), not every level there is.
struct StreamQualityMenu: View {
    let selected: LibraryStreamQuality
    /// The levels this title offers.
    let offered: [LibraryStreamQuality]
    /// The title's own picture ("1080p"), for the Auto and Original rows.
    var sourceLabel: String?
    /// What is in force, e.g. "Auto · 720p".
    let label: String
    /// The same, short, for the bar's badge ("720p").
    let badge: String
    var isChanging = false
    /// The picture class the server may send at a level, when smaller than the file's.
    var serverSize: (LibraryStreamQuality) -> String? = { _ in nil }
    var onOpenChanged: (Bool) -> Void = { _ in }
    let onSelect: (LibraryStreamQuality) -> Void

    var body: some View {
        PlayerChoiceMenu(title: String(localized: "Quality", comment: "Player menu: streaming quality"), systemImage: "gauge.with.dots.needle.67percent",
                         badge: isChanging ? "…" : badge,
                         help: isChanging ? String(localized: "Changing quality…") : String(localized: "Streaming quality: \(label)", comment: "Help text; the argument is the quality in force, e.g. Auto · 720p"),
                         onOpenChanged: onOpenChanged) { close in
            PlayerPopoverSectionHeader(String(localized: "Video bitrate", comment: "Heading over the streaming quality levels, which cap the picture's bitrate"))
            ForEach(offered, id: \.self) { quality in
                Button {
                    close()
                    onSelect(quality)
                } label: {
                    StreamQualityRow(quality: quality, isSelected: quality == selected, sourceLabel: sourceLabel,
                                     serverSize: serverSize(quality))
                }
            }
        }
        .accessibilityIdentifier("player.quality")
    }
}

/// The playback speeds every player offers, and how they read.
enum PlaybackSpeed {
    static let choices: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]

    /// "1×", "1.25×", "0.5×".
    static func label(_ speed: Double) -> String {
        speed.formatted(.number.precision(.fractionLength(0 ... 2))) + "×"
    }
}

/// Playback speed: the bar shows the speed in force as its badge, filled
/// when it isn't 1×, so a sped-up film never goes unnoticed.
struct PlaybackSpeedMenu: View {
    let speed: Double
    var onOpenChanged: (Bool) -> Void = { _ in }
    let onSelect: (Double) -> Void

    var body: some View {
        PlayerChoiceMenu(title: String(localized: "Speed", comment: "Player menu: playback speed"), systemImage: "gauge.open.with.lines.needle.33percent.and.arrowtriangle",
                         badge: PlaybackSpeed.label(speed), badgeIsActive: speed != 1,
                         help: String(localized: "Playback speed: \(PlaybackSpeed.label(speed))", comment: "Help text; the argument is a speed such as 1.5×"),
                         onOpenChanged: onOpenChanged) { close in
            ForEach(PlaybackSpeed.choices, id: \.self) { choice in
                Button {
                    close()
                    onSelect(choice)
                } label: {
                    PlayerChoiceRow(choice == 1 ? String(localized: "Normal (1×)", comment: "Playback speed") : PlaybackSpeed.label(choice), isChecked: choice == speed)
                }
            }
        }
        .accessibilityIdentifier("player.speed")
    }
}

/// The video's audio tracks, when it has more than one
/// (`VideoWindowModel+AudioTracks`), and for a Library title the Sound format.
struct VideoAudioTrackMenu: View {
    let tracks: [VideoAudioTrack]
    let selected: VideoAudioTrack.ID?
    /// The Sound format in force; nil for a video that has no choice of one.
    var sound: LibraryAudioPreference?
    /// Why that format isn't what plays.
    var soundReason: LibraryAudioPreferenceReason?
    var onSelectSound: (LibraryAudioPreference) -> Void = { _ in }
    var onOpenChanged: (Bool) -> Void = { _ in }
    let onSelect: (VideoAudioTrack) -> Void

    var body: some View {
        PlayerChoiceMenu(title: String(localized: "Audio", comment: "Player menu: audio tracks"), systemImage: "speaker.wave.2",
                         help: tracks.first { $0.id == selected }.map { String(localized: "Audio: \($0.title)", comment: "Help text; the argument is the audio track playing") }
                            ?? String(localized: "Audio", comment: "Player menu: audio tracks"),
                         onOpenChanged: onOpenChanged) { close in
            if sound != nil, !tracks.isEmpty {
                PlayerPopoverSectionHeader(String(localized: "Tracks", comment: "Heading over the audio tracks in the player's Audio menu"))
            }
            ForEach(tracks) { track in
                Button {
                    close()
                    onSelect(track)
                } label: {
                    PlayerChoiceRow(track.title, isChecked: track.id == selected)
                }
            }
            if let sound {
                PlayerPopoverSectionHeader(String(localized: "Sound", comment: "Heading over the sound format choices"))
                ForEach(LibraryAudioPreference.allCases, id: \.self) { preference in
                    Button {
                        close()
                        onSelectSound(preference)
                    } label: {
                        LibrarySoundRow(preference: preference, isSelected: preference == sound)
                    }
                }
                if let soundReason {
                    Text(soundReason.localizedText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12)
                        .accessibilityIdentifier("player.sound.reason")
                }
            }
        }
        .accessibilityIdentifier("player.audio")
    }
}

/// One level: its title, what it means for the two original-quality
/// choices (naming the title's own picture when known), and a checkmark on
/// the chosen one.
struct StreamQualityRow: View {
    let quality: LibraryStreamQuality
    let isSelected: Bool
    /// The title's own picture ("1080p").
    var sourceLabel: String?
    /// The picture class the server may send at this level, when smaller.
    var serverSize: String?

    private var detail: String? {
        if let serverSize {
            return String(localized: "The server may send a \(serverSize) picture", comment: "Video window notice; the argument is a picture size such as 1080p")
        }
        guard let sourceLabel else { return quality.detail }
        switch quality {
        case .auto: return String(localized: "Original \(sourceLabel), lowered if the stream can't keep up", comment: "Streaming quality Auto; the argument is the title's own picture, e.g. 1080p")
        case .original: return String(localized: "Original \(sourceLabel), never lowered", comment: "Streaming quality Original; the argument is the title's own picture, e.g. 1080p")
        default: return quality.detail
        }
    }

    var body: some View {
        PlayerChoiceRow(isChecked: isSelected) {
            VStack(alignment: .leading, spacing: 2) {
                Text(quality.title)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// One Sound format: its name, what it means, and a checkmark on the chosen one.
struct LibrarySoundRow: View {
    let preference: LibraryAudioPreference
    let isSelected: Bool

    var body: some View {
        PlayerChoiceRow(isChecked: isSelected) {
            VStack(alignment: .leading, spacing: 2) {
                Text(preference.localizedTitle)
                Text(preference.localizedDetail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// A heading between groups of rows in the control strip's More popover.
struct PlayerPopoverSectionHeader: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .padding(.horizontal, 12)
            .padding(.top, 8)
    }
}

/// A value nudged in place from the More popover — convergence, subtitle
/// timing — so a quick correction needs no trip to the Adjustments window.
struct PlayerStepRow: View {
    let title: String
    let value: String
    let decrease: () -> Void
    let increase: () -> Void
    var reset: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(value).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer(minLength: 16)
            step("minus", action: decrease, label: String(localized: "Decrease \(title)", comment: "Accessibility; the argument is a setting such as Convergence"))
            step("plus", action: increase, label: String(localized: "Increase \(title)", comment: "Accessibility; the argument is a setting such as Convergence"))
            if let reset {
                step("arrow.counterclockwise", action: reset, label: String(localized: "Reset \(title)", comment: "Accessibility; the argument is a setting such as Convergence"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .frame(minWidth: 280)
    }

    private func step(_ symbol: String, action: @escaping () -> Void, label: String) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .buttonStyle(.borderless)
        #if os(visionOS) || os(iOS)
        .hoverEffect(.highlight)
        #endif
        .accessibilityLabel(label)
    }
}

/// Shows `bar` on the control strip and `menu` inside its More popover,
/// where the same accessories can be grouped and labelled. Each is given the
/// highest priority the strip has room for (`ravePlayerAccessoryRoom`): the
/// bar shows its accessories up to it, the menu the ones above it. A bar
/// with no More (the stacked bar, a plain HStack) is given `Int.max`.
struct PlayerAccessoryLayout<Bar: View, MenuContent: View>: View {
    @ViewBuilder let bar: (_ room: Int) -> Bar
    @ViewBuilder let menu: (_ room: Int) -> MenuContent
    @Environment(\.ravePlayerControlsInMenu) private var inMenu
    @Environment(\.ravePlayerAccessoryRoom) private var room

    var body: some View {
        if inMenu { menu(room) } else { bar(room) }
    }
}

/// Auto lowered the quality (or couldn't): said under the window, beside
/// the skip button, where it reads over any picture, stereo included.
struct StreamQualityNotice: View {
    let text: String
    var systemImage = "gauge.with.dots.needle.33percent"

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.callout)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            #if os(visionOS)
            .glassBackgroundEffect(in: Capsule())
            #else
            .background(.regularMaterial, in: Capsule())
            #endif
            .transition(.opacity.combined(with: .scale(scale: 0.9)))
            .accessibilityIdentifier("player.qualityNotice")
    }
}
