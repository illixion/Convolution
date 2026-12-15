/*
 Hypnos - The tab the app was last left on.

 Every platform opens on the tab it was closed on, not always on Pictures: someone who only ever uses the Library
 (Jellyfin) shouldn't land on the photo grid first, which on an Apple TV also means a Photos library that may be
 empty. Only the content tabs are remembered. Settings, Console, Filters and Windows are visits, not places to
 start from, and a tab the library in force doesn't offer is skipped when it is read back.
 */

import Foundation

enum RememberedTab {
    static let key = "app.lastTab"

    /// The raw value last saved for a content tab, if any.
    static var raw: String? { HypnosDefaults.store.string(forKey: key) }

    static func save(_ raw: String, isContentTab: Bool) {
        guard isContentTab, HypnosDefaults.store.string(forKey: key) != raw else { return }
        HypnosDefaults.store.set(raw, forKey: key)
    }
}

extension Tab {
    /// A tab the app opens on again: where content lives, not a panel visited and left.
    var isRememberedAtLaunch: Bool {
        switch self {
        case .pictures, .videos, .albums, .library: true
        #if HYPNOS_YOUTUBE
        case .youtube: true
        #endif
        case .filters, .windows, .settings, .console, .nowPlaying: false
        }
    }

    /// The tab to open on: the remembered one, else Pictures. Library only once Jellyfin is set up.
    @MainActor static var launchTab: Tab {
        guard let raw = RememberedTab.raw, let tab = Tab(rawValue: raw), tab.isRememberedAtLaunch else { return .pictures }
        if tab == .library, !LibraryService.isAvailable { return .pictures }
        return tab
    }
}
