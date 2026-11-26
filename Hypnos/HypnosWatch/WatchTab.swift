import Foundation

/// Mirrors Hypnos's iOS `Tab` enum for Apple Watch navigation.
enum WatchTab: String, CaseIterable, Identifiable, Hashable, Sendable {
    case pictures = "Pictures"
    case videos = "Videos"
    case albums = "Albums"
    case library = "Library"
    #if HYPNOS_YOUTUBE
    case youtube = "YouTube"
    #endif
    case filters = "Filters"
    case settings = "Settings"

    var id: String { rawValue }
    var title: String { rawValue }

    var accessibilityIdentifier: String {
        "watch.tab.\(String(describing: self))"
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
        case .filters: return "line.3.horizontal.decrease.circle"
        case .settings: return "gearshape"
        }
    }
}
