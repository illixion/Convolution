/*
 Hypnos - Tab Navigation

 Defines the available tabs in the app.
 */

import Foundation
import RAVEUI

enum Tab: String, CaseIterable {
    case pictures = "Pictures"
    case videos = "Videos"
    case albums = "Albums"
    case library = "Library"
    #if HYPNOS_YOUTUBE
    case youtube = "YouTube"
    #endif
    /// What plays on this device and on paired ones, with their controls.
    case nowPlaying = "Now Playing"
    case filters = "Filters"
    case windows = "Windows"
    case settings = "Settings"
    case console = "Console"


    /// The case name, not the title: the titles are display copy and this app
    /// is mid-rename, so a UI test matching on "Pictures" would break on a
    /// wording change that has nothing to do with it.
    var accessibilityIdentifier: String {
        RAVEA11y.tab(String(describing: self))
    }

    var systemImage: String {
        switch self {
        case .pictures: return "photo.stack"
        case .videos: return "video"
        case .albums: return "rectangle.stack"
        case .library: return "rectangle.stack.badge.play"
        #if HYPNOS_YOUTUBE
        case .youtube: return "play.rectangle"
        #endif
        case .nowPlaying: return "play.circle"
        case .filters: return "line.3.horizontal.decrease.circle"
        case .windows: return "macwindow.on.rectangle"
        case .settings: return "gearshape"
        case .console: return "apple.terminal"
        }
    }

    /// The tab's display name. `rawValue` stays the stable English name.
    var localizedTitle: LocalizedStringResource {
        switch self {
        case .pictures: return LocalizedStringResource("Pictures", comment: "Tab title: the picture grid")
        case .videos: return LocalizedStringResource("Videos", comment: "Tab title: the video grid")
        case .albums: return LocalizedStringResource("Albums", comment: "Tab title: albums, galleries and folders")
        case .library: return LocalizedStringResource("Library", comment: "Tab title: the Jellyfin film, show and music library")
        #if HYPNOS_YOUTUBE
        case .youtube: return "YouTube"
        #endif
        case .nowPlaying: return LocalizedStringResource("Now Playing", comment: "Tab title: what plays on this and paired devices")
        case .filters: return LocalizedStringResource("Filters", comment: "Tab title: filters for the grids and media on this device")
        case .windows: return LocalizedStringResource("Windows", comment: "Tab title: the list of the app's open windows")
        case .settings: return LocalizedStringResource("Settings", comment: "Tab title")
        case .console: return LocalizedStringResource("Console", comment: "Tab title: the developer log console")
        }
    }
}

// `RAVETabItem` (RAVEUI's ornament tab bar protocol) is visionOS-only.
#if os(visionOS)
extension Tab: RAVETabItem {}
#else
// iOS drives its own (non-ornament) tab bar off the same `Tab` cases; it
// needs `Identifiable` and a display `title`, which RAVETabItem otherwise
// would have supplied.
extension Tab: Identifiable {
    var id: Self { self }
}

extension Tab {
    var title: String { String(localized: localizedTitle) }
}
#endif
