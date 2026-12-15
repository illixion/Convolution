/*
 Hypnos - tvOS root

 The Apple TV app's single scene root (see `HypnosApp`). A plain SwiftUI
 `TabView` on tvOS already renders as the platform's top tab bar — no
 ornament, no custom chrome needed to get that shape, unlike visionOS/iOS.

 Deliberately not a port of `ContentView`: that view's tabs, ornament and
 gestures are all touch/gaze-shaped (see `Hypnos/CLAUDE.md` "tvOS" for what's
 excluded and why). This is a fresh, small root built for a Siri Remote:
 tabs for Pictures, Videos, Albums, Filters (Stash and Photos only),
 Library and Settings, no developer tabs, no Windows tab (nothing to
 summon — tvOS has one scene).

 Filter changes apply as the Filters tab is left, as elsewhere: whichever
 grid's filter changed reloads.
 */

#if os(tvOS)

import RAVEConsole
import SwiftUI

struct TVRootView: View {
    let appModel: AppModel
    @State private var selectedTab: TVTab
    /// Pictures or Videos, whichever was browsed last: what Filters edits first.
    @State private var lastContentTab: TVTab = .pictures
    /// The slideshow showing: what `startGallerySlideshow` /
    /// `startVideoSlideshow` ask for, which on visionOS opens a
    /// `remote-viewer` window.
    @State private var slideshow: RemoteViewerWindowValue?
    /// Both filters as they were when Filters opened, to reload only the
    /// grid whose filter changed.
    @State private var filtersOnOpen: (pictures: ImageFilterCriteria, videos: SceneFilterCriteria)?

    init(appModel: AppModel) {
        self.appModel = appModel
        // DEBUG-only: reuses the existing `-UITestDefault key=value` launch
        // argument (Support/UITestingConfiguration.swift), which already
        // lands in UserDefaults before this view is built. There is no
        // XCUITest driving tvOS yet (HypnosUITests stays visionOS-only) and
        // simctl has no remote-button injection of its own, so this is what
        // let screenshots of every tab get taken at all —
        // `-UITestDefault tvInitialTab=Videos` opens straight to Videos.
        #if DEBUG
        if let raw = HypnosDefaults.store.string(forKey: "tvInitialTab"),
           let tab = TVTab(rawValue: raw) {
            _selectedTab = State(initialValue: tab)
        } else {
            _selectedTab = State(initialValue: Self.launchTab())
        }
        #else
        _selectedTab = State(initialValue: Self.launchTab())
        #endif
    }

    /// The tab the Apple TV app was last left on, so someone who only uses the Library doesn't start on Photos
    /// every time. Only content tabs are remembered (`Tab.isRememberedAtLaunch` names them on the other platforms).
    private static func launchTab() -> TVTab {
        guard let raw = RememberedTab.raw, let tab = TVTab(rawValue: raw), tab.isRememberedAtLaunch else { return .pictures }
        if tab == .library, !LibraryService.isAvailable { return .pictures }
        return tab
    }

    /// Hidden until a Jellyfin server is configured — see the Library
    /// feature's decision #3, same gate `MainTabCatalog` applies on
    /// visionOS/iOS.
    private var visibleTabs: [TVTab] {
        TVTab.allCases.filter { tab in
            switch tab {
            case .library: LibraryService.isAvailable
            case .filters: appModel.effectiveLibrarySource.offersFilters
            default: true
            }
        }
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            ForEach(visibleTabs) { tab in
                SwiftUI.Tab(tab.title, systemImage: tab.systemImage, value: tab) {
                    tabContent(tab)
                }
            }
        }
        .environment(appModel)
        .peerPairingApprovalHost()
        .onReceive(NotificationCenter.default.publisher(for: .libraryHandoffArrived)) { _ in
            if LibraryService.isAvailable { selectedTab = .library }
        }
        // Playback just moved to a paired device: show it there, with its controls.
        .onReceive(NotificationCenter.default.publisher(for: .peerNowPlayingRequested)) { _ in
            selectedTab = .nowPlaying
        }
        .handleIncomingMediaURLs(appModel: appModel)
        .task {
            if appModel.galleryImages.isEmpty {
                await appModel.loadInitialGallery()
            }
        }
        .task(id: LibraryService.configurationKey) {
            await TVTopShelfCache.refreshFromLibrary()
        }
        .onChange(of: appModel.activeRemoteViewerOpenRequest?.id, initial: true) { _, _ in
            presentRequestedSlideshow()
        }
        .fullScreenCover(item: $slideshow) { value in
            TVSlideshowView(windowValue: value)
                .environment(appModel)
        }
        .onReceive(NotificationCenter.default.publisher(for: .tvTopShelfLibraryPlay)) { notification in
            guard let itemID = notification.object as? String else { return }
            HypnosDefaults.store.set(itemID, forKey: "tvTopShelfPendingItemID")
            selectedTab = .library
        }
        .onChange(of: selectedTab, initial: true) { old, new in
            if new == .pictures || new == .videos { lastContentTab = new }
            RememberedTab.save(new.rawValue, isContentTab: new.isRememberedAtLaunch)
            if new == .filters {
                filtersOnOpen = (appModel.currentFilter, appModel.currentVideoFilter)
            } else if old == .filters, let opened = filtersOnOpen {
                filtersOnOpen = nil
                applyFilterChanges(since: opened)
            }
        }
    }

    /// A slideshow was asked for: one at a time, full screen. Presented from
    /// here, so a viewer that starts one closes first (see
    /// `TVPicturesTabView`); a request while one shows replaces it.
    private func presentRequestedSlideshow() {
        guard let request = appModel.activeRemoteViewerOpenRequest else { return }
        appModel.advanceRemoteViewerOpenQueue()
        slideshow = RemoteViewerWindowValue(configId: request.configId)
    }

    /// Leaving Filters: reload the grids whose filter changed there.
    private func applyFilterChanges(since opened: (pictures: ImageFilterCriteria, videos: SceneFilterCriteria)) {
        let picturesChanged = appModel.currentFilter != opened.pictures
        let videosChanged = appModel.currentVideoFilter != opened.videos
        guard picturesChanged || videosChanged else { return }
        Task {
            if picturesChanged { await appModel.loadInitialGallery() }
            if videosChanged { await appModel.loadInitialVideos() }
        }
    }

    @ViewBuilder
    private func tabContent(_ tab: TVTab) -> some View {
        switch tab {
        case .pictures:
            TVPicturesTabView()
        case .videos:
            TVVideosTabView()
        case .albums:
            TVAlbumsTabView(selectedTab: $selectedTab)
        case .filters:
            TVFiltersTabView(startsWithVideos: lastContentTab == .videos)
        case .library:
            TVLibraryTabView()
        #if HYPNOS_YOUTUBE
        case .youtube:
            YouTubeTabView()
        #endif
        case .settings:
            TVSettingsView()
        case .nowPlaying:
            NowPlayingHubView()
        }
    }
}

#endif
