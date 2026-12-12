/*
 Hypnos - tvOS top tab bar

 The tvOS root is a completely separate UI from the visionOS ornament and the
 iOS `TabView` — see `Hypnos/CLAUDE.md` "tvOS". This is its own small tab
 enum rather than an extra case on the shared `Tab` (Model/Tab.swift):
 that type is keyed to `RAVEA11y`/`RAVETabItem` and to the visionOS/iOS
 ornament's developer-tab visibility rules (Remote, Console), none of which
 tvOS needs — Settings, Console and Remote are folded into one Settings tab
 here, and there is no Windows tab at all (no multi-window concept on tvOS).
 Filters shows only for the libraries that have something to filter by
 (`LibrarySource.offersFilters`), as it does elsewhere.
 */

import Foundation

enum TVTab: String, CaseIterable, Identifiable {
    case pictures = "Pictures"
    case videos = "Videos"
    case albums = "Albums"
    case filters = "Filters"
    case library = "Library"
    #if HYPNOS_YOUTUBE
    case youtube = "YouTube"
    #endif
    case settings = "Settings"
    /// Only while Settings → Developer → Show Debug Console is on.
    case console = "Console"

    var id: String { rawValue }

    /// A tab the app opens on again (`RememberedTab`): where content lives, not Settings, Console or Filters.
    var isRememberedAtLaunch: Bool {
        switch self {
        case .pictures, .videos, .albums, .library: true
        #if HYPNOS_YOUTUBE
        case .youtube: true
        #endif
        case .filters, .settings, .console: false
        }
    }

    var title: String {
        switch self {
        case .pictures: String(localized: "Pictures", comment: "Media library tab")
        case .videos: String(localized: "Videos", comment: "Media library tab")
        case .albums: String(localized: "Albums", comment: "Media library tab")
        case .filters: String(localized: "Filters", comment: "Media library tab")
        case .library: String(localized: "Library", comment: "Media library tab")
        #if HYPNOS_YOUTUBE
        case .youtube: "YouTube"
        #endif
        case .settings: String(localized: "Settings")
        case .console: "Console"
        }
    }

    var systemImage: String {
        switch self {
        case .pictures: return "photo.stack"
        case .videos: return "video"
        case .albums: return "rectangle.stack"
        case .filters: return "line.3.horizontal.decrease.circle"
        case .library: return "rectangle.stack.badge.play"
        #if HYPNOS_YOUTUBE
        case .youtube: return "play.rectangle"
        #endif
        case .settings: return "gearshape"
        case .console: return "terminal"
        }
    }
}
