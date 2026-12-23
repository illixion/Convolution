/*
 Hypnos - Tab Bar Ornament

 visionOS ornament-based tab navigation for Pictures, Videos, and Settings.
 */

import RAVEUI
import SwiftUI
import DebugTraceUI

#if os(visionOS)

struct TabBarOrnament: View {
    @Environment(AppModel.self) private var appModel
    @Environment(MainWindowModel.self) private var windowModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var music = JellyfinMusicSession.shared
    @State private var showsNowPlaying = false
    #if HYPNOS_YOUTUBE
    @State private var youTubeOffer = YouTubeFilterOffer.shared
    @AppStorage("youtube.hideWatched", store: HypnosDefaults.store) private var hideWatched = false
    #endif

    /// Drives the library switch's popover. A plain `@State` rather than
    /// something on `windowModel`: nothing outside this control cares, and
    /// scoping it locally is what lets the button be a genuine `Button`
    /// (see `libraryMenu` below) instead of routing through `Menu`.
    @State private var showLibraryPicker = false

    /// Delegates to `MainTabCatalog`, the same source of truth iOS's tab bar
    /// uses, rather than keeping a second hand-maintained list here — a
    /// second list is exactly what let `.library` go missing from this
    /// ornament after it was added to the catalog.
    private var visibleTabs: [Tab] {
        MainTabCatalog.visibleTabs(appModel: appModel)
    }

    private var musicControlWidth: CGFloat? {
        guard appModel.mainWindowSize.width > 32 else { return nil }
        return min(appModel.mainWindowSize.width - 32, 1180)
    }

    var body: some View {
        @Bindable var windowModel = windowModel
        VStack(spacing: 8) {
            ActiveTransfersPill()
            if let current = music.current {
                MusicMiniPlayerView(current: current, music: music) { showsNowPlaying = true }
                    .frame(width: musicControlWidth)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
            RAVETabBar(
                tabs: visibleTabs,
                selection: $windowModel.selectedTab,
                // Routed through `select` rather than straight to the binding:
                // re-tapping Albums while already there is a "pop to the folder
                // root" gesture for its local-folder browser, which a plain
                // selection binding cannot see.
                onSelect: select
            ) {
                // Actions, not navigation: both act on the current tab rather than
                // moving between tabs, so they sit past a divider.
                if showsLibraryToggle || slideshowLaunch != nil || showsHideWatched {
                    RAVETabBarDivider()
                }
                #if HYPNOS_YOUTUBE
                if showsHideWatched {
                    RAVETabBarActionButton(
                        systemImage: hideWatched ? "eye.slash.fill" : "eye.slash",
                        help: hideWatched ? "Show watched videos" : "Hide watched videos",
                        identifier: "youtube.hideWatched"
                    ) { hideWatched.toggle() }
                    .transition(.opacity.combined(with: .scale))
                }
                #endif
                if showsLibraryToggle {
                    libraryMenu
                }
                if let launch = slideshowLaunch {
                    RAVETabBarActionButton(
                        systemImage: "play.fill",
                        help: launch.help,
                        action: launch.start
                    )
                }
            }
            .animation(.smooth(duration: 0.22), value: slideshowLaunch?.help)
            .animation(.smooth(duration: 0.22), value: showsHideWatched)
            .animation(.smooth(duration: 0.22), value: appModel.effectiveLibrarySource)
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 0.88), value: music.current != nil)
        .onChange(of: showsNowPlaying) { _, shown in windowModel.ornamentSheetShowing = shown }
        .sheet(isPresented: $showsNowPlaying) {
            NavigationStack { MusicNowPlayingView(music: music).rebuildsOnPatch() }
        }
    }

    /// The YouTube tab's Hide Watched button: only while the list on screen
    /// is one the filter applies to.
    private var showsHideWatched: Bool {
        #if HYPNOS_YOUTUBE
        windowModel.selectedTab == .youtube && youTubeOffer.offersHideWatched
        #else
        false
        #endif
    }

    /// Whether to offer the library switch: only with more than one source
    /// available, and only on the tabs that show one.
    private var showsLibraryToggle: Bool {
        guard appModel.availableLibrarySources.count > 1 else { return false }
        switch windowModel.selectedTab {
        case .pictures, .videos: return true
        default: return false
        }
    }

    /// The library switch, styled to match the other icon buttons in this
    /// bar (`RAVETabBarButtonStyle` is exposed by RAVEUI for exactly that).
    /// `availableLibrarySources` is the only thing that decides what's
    /// offered here — never how much either source currently has to show,
    /// so an empty-but-enabled Local library stays reachable to pull-to-
    /// refresh rather than disappearing until it has content.
    ///
    /// **A genuine `Button` behind a custom `.popover`, not a `Menu`.** A
    /// `Menu`'s trigger keeps a rectangular gaze-hover highlight on-device
    /// no matter what `.contentShape` it's given — confirmed after
    /// `.contentShape(.hoverEffect, Capsule())` alone still rendered
    /// rectangular in real headset testing, not just the simulator. Every
    /// other capsule in this bar is a plain `Button` with
    /// `RAVETabBarButtonStyle` + `.hoverEffect(.highlight)`
    /// (`RAVETabBarButtonStyle`/`RAVETabBarActionButton` in RAVEUI), and
    /// that combination is what actually produces the round highlight —
    /// so the trigger here is built the identical way, and the dropdown
    /// itself is a plain popover of rows instead of `Menu`'s built-in list.
    private var libraryMenu: some View {
        let current = appModel.effectiveLibrarySource
        return Button {
            showLibraryPicker = true
        } label: {
            Image(systemName: current.symbolName)
                .font(.title3)
                .frame(minWidth: 44, minHeight: 32)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .contentShape(Capsule())
        }
        .buttonStyle(RAVETabBarButtonStyle(isSelected: false))
        #if !os(macOS)
        .hoverEffect(.highlight)
        #endif
        .help("Library — showing \(current.displayName)")
        .accessibilityLabel("Library — showing \(current.displayName)")
        .accessibilityIdentifier(A11y.librarySwitch)
        .popover(isPresented: $showLibraryPicker) {
            libraryPickerList(current: current)
        }
    }

    /// The popover's contents: one row per available source, radio-style
    /// (checkmark on the active one), mirroring `VideoOrnamentsView.modeButton`.
    /// Sized generously rather than like a compact desktop menu — this is a
    /// gaze/pinch target in open space, not a mouse-hover list, so each row
    /// gets a full 60pt-plus tall tap area and roomy horizontal padding.
    private func libraryPickerList(current: LibrarySource) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(appModel.availableLibrarySources, id: \.self) { source in
                libraryMenuItem(source, current: current)
            }
        }
        .padding(12)
        .frame(minWidth: 280, alignment: .leading)
    }

    private func libraryMenuItem(_ source: LibrarySource, current: LibrarySource) -> some View {
        Button {
            showLibraryPicker = false
            guard current != source else { return }
            appModel.librarySource = source
        } label: {
            HStack(spacing: 16) {
                Image(systemName: source.symbolName)
                    .font(.title2)
                    .frame(width: 28)
                Text(source.displayName)
                    .font(.title3)
                Spacer()
                if current == source {
                    Image(systemName: "checkmark")
                        .font(.title3)
                        .foregroundStyle(.tint)
                }
            }
            .padding(.vertical, 16)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        #if !os(macOS)
        .hoverEffect(.highlight)
        #endif
        .accessibilityIdentifier(A11y.librarySwitchOption(source.rawValue))
    }

    /// What the play button would start, or nil when the current tab isn't
    /// showing anything a slideshow could run over.
    private var slideshowLaunch: (help: String, start: () -> Void)? {
        switch windowModel.selectedTab {
        case .pictures:
            // Nothing loaded yet — a slideshow would open on an empty source.
            guard !appModel.galleryImages.isEmpty else { return nil }
            return (String(localized: "Slideshow of these pictures"), {
                appModel.startGallerySlideshow(
                    imageSource: appModel.imageSource,
                    filter: appModel.currentFilter
                )
            })
        case .videos:
            guard !appModel.galleryVideos.isEmpty else { return nil }
            return (String(localized: "Slideshow of these videos"), {
                appModel.startVideoSlideshow(
                    videoSource: appModel.videoSource,
                    filter: appModel.currentVideoFilter
                )
            })
        // Albums is a browser: what a slideshow would run over is whatever
        // opening a container leaves on the Pictures or Videos tab, so the
        // button belongs there rather than here. That includes the Local
        // library's folder browser, which offers its own per-folder
        // "Play Slideshow" control in context instead.
        case .albums, .library, .nowPlaying, .filters, .windows, .settings, .console:
            return nil
        #if HYPNOS_YOUTUBE
        case .youtube:
            return nil
        #endif
        }
    }

    private func select(_ tab: Tab) {
        if tab == .pictures || tab == .videos {
            windowModel.lastContentTab = tab
        }
        if tab == .albums && windowModel.selectedTab == .albums {
            windowModel.albumsReselected += 1
        } else {
            windowModel.selectedTab = tab
        }
    }
}

#endif
