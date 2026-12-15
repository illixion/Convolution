/*
 Hypnos - Library tab root (visionOS, iOS, macOS)

 The non-tvOS Library home, modeled on the Apple TV app on iPhone, iPad,
 Mac and Vision Pro: a full-bleed featured hero at the top of the page
 (edge to edge, running up under the navigation bar), then shelves. Same
 `LibraryHomeViewModel`, `LibraryPlayback` and data as tvOS's
 `Views/TV/Library`; only arrangement and scale differ, and those come from
 `LibraryMetrics` (the width the tab actually has).

 The hero cycles through `LibraryHome.featured`, swipeable on touch and
 with tappable page dots everywhere. Tapping the art opens the detail page;
 Play starts the item (a series' Next Up episode).

 The load is keyed on `LibraryService.configurationKey`, so a sign-in that
 lands after the tab appeared (first launch) reloads instead of leaving a
 stale "no server" state up, and reloads again on `LibraryWatchState` so the
 shelves never show the watch state from before the last play.
 */

import SwiftUI
import DebugTraceUI

struct LibraryTabRootView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(MainWindowModel.self) private var windowModel
    @State private var model = LibraryHomeViewModel()
    @State private var playback = LibraryPlayback()
    @State private var showsNowPlaying = false
    @State private var music = JellyfinMusicSession.shared
    /// Names tapped outside the stack (Now Playing, the Mini Player, the visualizer) arrive here.
    private let navigator = MusicNavigator.shared

    private var path: Binding<NavigationPath> { Binding(get: { windowModel.libraryPath }, set: { windowModel.libraryPath = $0 }) }
    private var showsMusic: Binding<Bool> { Binding(get: { windowModel.libraryShowsMusic }, set: { windowModel.libraryShowsMusic = $0 }) }
    private var showsOnlyMusic: Bool { !LibraryService.isAvailable && MusicService.shared.isAvailable }

    var body: some View {
        NavigationStack(path: path) {
            Group {
                if showsMusic.wrappedValue || showsOnlyMusic { LibraryMusicView().rebuildsOnPatch() }
                else { LibraryHomeContentView(model: model, playback: playback) }
            }
                .navigationDestination(for: LibraryItem.self) { item in
                    LibraryDetailView(item: item, playback: playback)
                }
                .navigationDestination(for: LibraryBrowseRequest.self) { request in
                    LibraryBrowseView(request: request, playback: playback)
                }
                .navigationDestination(for: LibraryDownloadsRequest.self) { _ in
                    LibraryDownloadsView(playback: playback)
                }
                .navigationTitle((showsMusic.wrappedValue || showsOnlyMusic) ? "Music" : "Library")
                .moreTabBackButton()
                .toolbar {
                    if !showsOnlyMusic {
                        ToolbarItem(placement: .principal) {
                            Picker("Library section", selection: showsMusic.animation(.snappy)) {
                                Text("Movies & TV").tag(false)
                                Text("Music").tag(true)
                            }
                            .pickerStyle(.segmented)
                            .fixedSize()
                        }
                    }
                    if !showsMusic.wrappedValue && !showsOnlyMusic {
                        ToolbarItem(placement: .primaryAction) {
                            LibraryDownloadsToolbarButton { path.wrappedValue.append(LibraryDownloadsRequest()) }
                        }
                        ToolbarItem(placement: .primaryAction) {
                            Button {
                                path.wrappedValue.append(LibraryBrowseRequest(kind: nil))
                            } label: {
                                Label("Browse & Search", systemImage: "magnifyingglass")
                            }
                        }
                    }
                }
                #if os(iOS)
                // Transparent, not hidden: the Browse & Search button still
                // needs to be reachable, floating over the hero art the same
                // way the real Apple TV app's search icon does.
                .toolbarBackground(.hidden, for: .navigationBar)
                #elseif os(macOS)
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                #endif
        }
        #if DEBUG
        .onChange(of: music.current != nil) { _, playing in
            if playing, MusicDebugLaunch.opensNowPlaying { showsNowPlaying = true }
        }
        #endif
        .environment(\.libraryOpenDetail) { windowModel.libraryPath.append($0) }
        // Every album and artist name in the Music section pushes onto this stack, from any depth.
        .environment(\.musicOpen) { windowModel.libraryPath.append($0) }
        .onChange(of: navigator.request?.id, initial: true) { _, _ in
            guard let request = navigator.take() else { return }
            // Coming from Movies & TV leaves those pages behind; coming from Music keeps its place to go back to.
            if !windowModel.libraryShowsMusic {
                windowModel.libraryPath = NavigationPath()
                windowModel.libraryShowsMusic = true
            }
            windowModel.libraryPath.append(request.item)
        }
        #if !os(visionOS)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            let inMusic = showsMusic.wrappedValue || showsOnlyMusic
            Group {
                #if os(iOS)
                // Unobtrusive, like Worldcast's: one row. Idle it still offers the output picker in Music.
                if music.current != nil || inMusic {
                    MusicCompactBar(current: music.current, music: music) { showsNowPlaying = true }
                }
                #else
                if let current = music.current {
                    MusicMiniPlayerView(current: current, music: music) { showsNowPlaying = true }
                } else if inMusic {
                    // Always there in Music, so another device can be chosen before anything plays.
                    MusicCompactBar(current: nil, music: music)
                }
                #endif
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 0.88), value: music.current != nil)
        .sheet(isPresented: $showsNowPlaying) { NavigationStack { MusicNowPlayingView(music: music).rebuildsOnPatch() } }
        #endif
        // Dark whatever the system appearance, like the Apple TV app: the
        // page is artwork, and a white page between backdrops glares.
        .environment(\.colorScheme, .dark)
        #if !os(visionOS)
        // On visionOS NavigationStack supplies rounded glass. A rectangular
        // backing outside it fills the transparent window corners with black.
        .background(Color.black)
        #endif
        .libraryPlayback(playback)
        .task(id: LibraryService.configurationKey) {
            await LibraryDownloads.shared.refreshPolicy()
            await model.start()
            await openAutoOpenItemIfRequested()
            await openHandoffIfRequested()
        }
        .onReceive(NotificationCenter.default.publisher(for: .libraryHandoffArrived)) { _ in
            Task { await openHandoffIfRequested() }
        }
        .refreshesLibraryOnForeground()
        // Up Next's positions and badges follow every watch, wherever its
        // player ran (see `LibraryWatchState`).
        .onChange(of: LibraryWatchState.shared.revision) {
            Task { await model.refresh() }
        }
        // The Downloads row follows downloads; coming back online brings the
        // whole server back in place of the downloads-only home.
        .onChange(of: LibraryDownloads.shared.revision) {
            Task { await model.refresh() }
        }
        .onChange(of: LibraryDownloads.shared.isOffline) {
            Task { await model.refresh() }
        }
    }

    /// A title continued from another device (`LibraryHandoff`): playing
    /// resumes from the server's position, otherwise its page opens.
    private func openHandoffIfRequested() async {
        guard let request = LibraryHandoff.take(), let library = LibraryService.current(),
              let item = try? await library.item(id: request.itemId)
        else { return }
        windowModel.libraryShowsMusic = false
        windowModel.libraryPath = NavigationPath()
        windowModel.libraryPath.append(item)
        if request.play { await playback.play(item, startAt: request.startSeconds) }
    }

    /// DEBUG-only counterpart to tvOS's `tvLibraryAutoOpenItemId`:
    /// `-UITestDefault libraryAutoOpenItemId=<id>` pushes that item's detail
    /// page, for screenshots without driving taps; with
    /// `-UITestDefault libraryAutoPlay=1` it plays it too (read once).
    private func openAutoOpenItemIfRequested() async {
        #if DEBUG
        guard windowModel.libraryPath.isEmpty,
              let itemId = HypnosDefaults.store.string(forKey: "libraryAutoOpenItemId"), !itemId.isEmpty,
              let library = LibraryService.current(),
              let item = try? await library.item(id: itemId)
        else { return }
        windowModel.libraryPath.append(item)
        if HypnosDefaults.store.bool(forKey: "libraryAutoPlay") {
            HypnosDefaults.store.removeObject(forKey: "libraryAutoPlay")
            await playback.play(item)
        }
        #endif
    }
}

struct LibraryHomeContentView: View {
    let model: LibraryHomeViewModel
    let playback: LibraryPlayback

    var body: some View {
        Group {
            if let home = model.home, !(home.featured.isEmpty && home.shelves.isEmpty) {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 28) {
                        if !home.featured.isEmpty {
                            LibraryHeroCarousel(featured: home.featured, playback: playback)
                        }
                        ContinueElsewhereRow(playback: playback)
                        ForEach(home.shelves) { shelf in
                            LibraryShelfRow(shelf: shelf, playback: playback)
                        }
                    }
                    .padding(.bottom, 40)
                }
                .ignoresSafeArea(edges: .top)
                .refreshable { await model.refresh() }
            } else if model.home != nil {
                ContentUnavailableView("Nothing Here Yet", systemImage: "film.stack",
                                       description: Text("Movies and shows added to your Jellyfin server appear here."))
            } else if let error = model.error {
                ContentUnavailableView {
                    Label("Can't Load Library", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { Task { await model.refresh() } }
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .measuresLibraryMetrics()
    }
}

/// The featured hero: backdrop edge to edge with a bottom scrim, logo,
/// facts, overview and Play/Details bottom-left, page dots bottom-right.
struct LibraryHeroCarousel: View {
    let featured: [LibraryItem]
    let playback: LibraryPlayback

    @Environment(\.libraryMetrics) private var metrics
    @State private var index = 0
    /// Restarts the auto-advance timer after a manual change.
    @State private var interaction = 0

    private var item: LibraryItem { featured[min(index, featured.count - 1)] }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            NavigationLink(value: item) {
                LibraryArtwork(item: item, slot: .backdrop, size: .backdropFull, showsTitleOnFallback: false)
                    .frame(maxWidth: .infinity)
                    .frame(height: metrics.heroHeight)
                    .clipped()
                    .overlay {
                        LinearGradient(stops: [
                            .init(color: .black.opacity(0.35), location: 0),
                            .init(color: .clear, location: 0.2),
                            .init(color: .clear, location: 0.45),
                            .init(color: .black.opacity(0.85), location: 1),
                        ], startPoint: .top, endPoint: .bottom)
                    }
                    .libraryBackdropFadesIntoWindow()
                    .id(item.id)
                    .transition(.opacity)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(item.title), details")

            VStack(alignment: .leading, spacing: 10) {
                LibraryLogo(item: item,
                            maxWidth: metrics.isCompact ? 260 : 420,
                            maxHeight: metrics.isCompact ? 100 : 140,
                            titleFont: .system(size: metrics.isCompact ? 36 : 52, weight: .heavy))
                LibraryFactsLine(item: item)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.8))
                if !metrics.isCompact, let overview = item.overview, !overview.isEmpty {
                    Text(overview)
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(2)
                        .frame(maxWidth: 560, alignment: .leading)
                }
                HStack(spacing: 12) {
                    LibraryPlayButton(item: item, playback: playback)
                    NavigationLink(value: item) {
                        Label("Details", systemImage: "info.circle")
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    #if !os(visionOS)
                    .tint(.white)
                    #endif
                    Spacer(minLength: 0)
                    if featured.count > 1 {
                        LibraryPageDots(count: featured.count, index: index) { selected in
                            index = selected
                            interaction += 1
                        }
                    }
                }
                .padding(.top, 4)
                if let error = playback.error {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }
            .id(item.id)
            .transition(.opacity)
            .padding(.horizontal, metrics.gutter)
            .padding(.bottom, 20)
            .environment(\.colorScheme, .dark)
        }
        .animation(.easeInOut(duration: 0.5), value: index)
        #if !os(tvOS) && !os(macOS)
        .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { value in
            guard featured.count > 1, abs(value.translation.width) > abs(value.translation.height) else { return }
            step(value.translation.width < 0 ? 1 : -1)
        })
        #endif
        .task(id: "\(index)-\(interaction)") {
            guard featured.count > 1 else { return }
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            index = (index + 1) % featured.count
        }
    }

    private func step(_ delta: Int) {
        index = (index + delta + featured.count) % featured.count
        interaction += 1
    }
}

/// Play / Resume · 42 min left, prominent. For a series, starts its Next Up
/// episode (`LibraryPlayback.play`), labeled by `title` when the caller
/// knows which one.
struct LibraryPlayButton: View {
    let item: LibraryItem
    let playback: LibraryPlayback
    var title: String? = nil
    var target: LibraryItem? = nil
    var fromStart = false

    var body: some View {
        let playItem = target ?? item
        Button {
            Task { await playback.play(playItem, fromStart: fromStart) }
        } label: {
            HStack(spacing: 8) {
                if playback.resolvingItemId == playItem.id {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "play.fill")
                }
                Text(title ?? (playItem.userData.resumeSeconds != nil ? String(localized: "Resume", comment: "Button") : String(localized: "Play", comment: "Button")))
                if title == nil, let remaining = playItem.remainingSeconds {
                    Text(LibraryFormat.remaining(remaining)).opacity(0.7)
                }
            }
            .fontWeight(.semibold)
            .padding(.horizontal, 6)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .tint(.white)
        .foregroundStyle(.black)
        .disabled(playback.isResolving)
    }
}

struct LibraryPageDots: View {
    let count: Int
    let index: Int
    let select: (Int) -> Void

    var body: some View {
        HStack(spacing: 7) {
            ForEach(0..<count, id: \.self) { dot in
                Button {
                    select(dot)
                } label: {
                    Circle()
                        .fill(.white.opacity(dot == index ? 0.95 : 0.4))
                        .frame(width: 7, height: 7)
                        .padding(3)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Featured item \(index + 1) of \(count)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: select((index + 1) % count)
            case .decrement: select((index - 1 + count) % count)
            @unknown default: break
            }
        }
    }
}
