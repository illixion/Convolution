import DebugTrace
import RAVEFilm
import SwiftUI

/// The film's picture: Auto (visionOS: the original, lowered for this film
/// when 3D can't keep up), the original, or a lower tier the plugin offers
/// (`FilmPictureQuality`). Shown only for a film with tiers on offer. A
/// choice is remembered and applies at once, at the playhead.
struct FilmPictureQualityPicker: View {
    let player: FilmVideoPlayer
    @AppStorage(FilmPictureQuality.defaultsKey, store: HypnosDefaults.store) private var stored = FilmPictureQuality.auto.rawValue

    private var choices: [FilmPictureQuality] { FilmPictureQuality.choices(offering: player.offeredPictureHeights) }

    private var selected: FilmPictureQuality {
        FilmPictureQuality.selected(stored: stored, offering: player.offeredPictureHeights)
    }

    var body: some View {
        Picker("Picture Quality", selection: Binding {
            selected
        } set: { quality in
            stored = quality.rawValue
            AppLogger.filmPlayer.info("Picture quality → \(quality.rawValue, privacy: .public)")
            Task { await player.setPictureHeight(quality.height) }
        }) {
            ForEach(choices, id: \.self) { quality in
                Text(quality.title).tag(quality)
            }
        }
        Text(caption).font(.caption).foregroundStyle(.secondary)
    }

    private var caption: String {
        let now = FilmPictureQuality.name(of: player.pictureHeight)
        let changing = player.isChangingPictureTier
        if selected == .auto {
            return changing
                ? String(localized: "Auto plays the original and lowers it for this film if 3D can't keep up. Now \(now) (changing…).")
                : String(localized: "Auto plays the original and lowers it for this film if 3D can't keep up. Now \(now).")
        }
        return changing
            ? String(localized: "Lower tiers are made by the server as they play and use less of the connection. Now \(now) (changing…).")
            : String(localized: "Lower tiers are made by the server as they play and use less of the connection. Now \(now).")
    }
}

/// The same choice in the transport, beside Audio Quality, so a tier is one
/// tap away mid-film; shown only for a film with tiers on offer.
struct FilmPictureQualityMenu: View {
    let player: FilmVideoPlayer
    var onOpenChanged: (Bool) -> Void = { _ in }
    @AppStorage(FilmPictureQuality.defaultsKey, store: HypnosDefaults.store) private var stored = FilmPictureQuality.auto.rawValue

    private var selected: FilmPictureQuality {
        FilmPictureQuality.selected(stored: stored, offering: player.offeredPictureHeights)
    }

    var body: some View {
        PlayerChoiceMenu(title: String(localized: "Picture Quality"), systemImage: "gauge.with.dots.needle.67percent",
                         badge: player.isChangingPictureTier ? "…" : badge,
                         help: String(localized: "Picture: \(FilmPictureQuality.name(of: player.pictureHeight))", comment: "Help text; the argument is a picture tier such as 1080p"),
                         onOpenChanged: onOpenChanged) { close in
            ForEach(FilmPictureQuality.choices(offering: player.offeredPictureHeights), id: \.self) { quality in
                Button {
                    close()
                    stored = quality.rawValue
                    AppLogger.filmPlayer.info("Picture quality → \(quality.rawValue, privacy: .public)")
                    Task { await player.setPictureHeight(quality.height) }
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(quality.title)
                            if quality == .auto, selected == .auto {
                                Text("Now \(FilmPictureQuality.name(of: player.pictureHeight))", comment: "The quality Auto is playing now, e.g. Now 1080p")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: "checkmark").opacity(quality == selected ? 1 : 0)
                    }
                }
            }
        }
        .accessibilityIdentifier("player.pictureQuality")
    }

    /// The tier playing. The index doesn't give the original's size, but a
    /// film offering 1440p is taller than that, i.e. a 4K film.
    private var badge: String {
        if let height = player.pictureHeight { return "\(height)p" }
        return player.offeredPictureHeights.contains(1440) ? "4K" : String(localized: "Original", comment: "Badge: the film plays at its original picture quality")
    }
}
