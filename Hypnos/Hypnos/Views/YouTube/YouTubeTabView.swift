/*
 Hypnos - YouTube tab (sideload builds only: `HYPNOS_YOUTUBE`)

 Search, a pasted link, the signed-in feeds (Home, Subscriptions, Watch
 Later, History) and what was watched here recently. Search is YouTube's
 public web search, signed out. The feeds are YouTube's mobile site itself,
 signed in on this device and read from a hidden page (`YouTubeFeedModel`),
 so the account sees only what a phone's Safari would send. Recently
 Watched stays on the device.

 Choosing a video resolves it first (`YouTubeResolver`) and then opens it in
 the platform's own video player: the video window on visionOS/iOS (where
 the depth pipeline, fake 3D and SponsorBlock skips apply), a player window
 on macOS, the full-screen system player on tvOS. Resolving before opening
 rather than in the player keeps every player unaware of YouTube apart from
 refreshing an expired stream (`VideoWindowModel+YouTube`).

 Until the person has turned YouTube on once (`YouTubeConsent`), the tab is
 only `YouTubeConsentWall`: nothing is searched, loaded or shown from
 YouTube before that.
 */

#if HYPNOS_YOUTUBE

import DebugTrace
import SwiftUI

import RAVEUI
struct YouTubeTabView: View {
    @State private var history = YouTubeHistory.shared
    @State private var query = ""
    @State private var submittedQuery = ""
    @State private var results: [YouTubeVideoSummary] = []
    @State private var continuation: String?
    @State private var isSearching = false
    @State private var isLoadingMore = false
    @State private var searchError: String?
    @State private var resolvingID: YouTubeVideoID?
    @State private var playError: String?
    @State private var account = YouTubeAccount.shared
    @State private var feedModel = YouTubeFeedModel()
    /// The channel pages pushed on the tab (a tile's Go to Channel, a search result's channel).
    @State private var channelPath: [YouTubeChannelSummary] = []
    @State private var searchChannels: [YouTubeChannelSummary] = []
    @State private var blocked = YouTubeBlockedChannels.shared
    /// nil until the account has been looked at, which picks the first one.
    @State private var shelf: Shelf?
    @State private var browser: YouTubeBrowserPurpose?
    @State private var watchHistory = YouTubeWatchHistory.shared
    /// Loads YouTube's history page in a second hidden page once a day, to
    /// import what was watched in YouTube's own apps.
    @State private var importModel: YouTubeFeedModel?
    #if os(tvOS)
    @State private var presentedVideo: GalleryVideo?
    @State private var presentedStart: Double?
    @State private var tvReporter: YouTubeWatchReporter?
    #endif
    @OpenWindowProxy private var openWindow
    @PushWindowProxy private var pushWindow
    @Environment(AppModel.self) private var appModel
    @AppStorage(YouTubeConsent.defaultsKey, store: HypnosDefaults.store) private var consentGranted = false
    /// Leaves out videos watched nearly to the end (`YouTubeWatchHistory.nearlyWatchedFraction`)
    /// from search and the feeds; the Watched shelf and YouTube's own History always show them.
    @AppStorage("youtube.hideWatched", store: HypnosDefaults.store) private var hideWatched = false

    private var pastedID: YouTubeVideoID? { YouTubeVideoID(parsing: query) }

    private enum Shelf: Hashable {
        case feed(YouTubeFeed)
        case recent
    }

    var body: some View {
        if consentGranted {
            enabledBody
        } else {
            NavigationStack {
                YouTubeConsentWall { consentGranted = true }
                    .navigationTitle("YouTube")
                    .moreTabBackButton()
            }
        }
    }

    private var enabledBody: some View {
        NavigationStack(path: $channelPath) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    #if os(tvOS)
                    tvSearchField
                    #endif
                    if let pastedID {
                        pastedLinkRow(pastedID)
                    }
                    content
                }
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, 16)
            }
            .navigationTitle("YouTube")
            .moreTabBackButton()
            .navigationDestination(for: YouTubeChannelSummary.self) { channel in
                YouTubeChannelView(channel: channel, play: { play($0) })
            }
            #if os(iOS) || os(macOS)
            // The header button: visionOS has it in the tab-bar ornament and
            // tvOS inline (no navigation bar to put it in).
            .toolbar {
                if offersHideWatched {
                    ToolbarItem(placement: .primaryAction) {
                        Button { hideWatched.toggle() } label: {
                            Label(hideWatched ? "Show Watched" : "Hide Watched",
                                  systemImage: hideWatched ? "eye.slash.fill" : "eye.slash")
                        }
                        .help(hideWatched ? "Show watched videos" : "Hide watched videos")
                        .accessibilityIdentifier("youtube.hideWatched")
                    }
                }
            }
            #endif
            #if !os(tvOS)
            .searchable(text: $query, prompt: "Search YouTube or paste a link")
            .onSubmit(of: .search) { submit() }
            #endif
            .onChange(of: query) { _, newValue in
                if newValue.isEmpty { clearSearch() }
            }
            #if !os(tvOS)
            .refreshable {
                if case .feed = shelf, submittedQuery.isEmpty { feedModel.reload() }
            }
            #endif
        }
        .background {
            if let session = feedModel.session {
                YouTubePageHost(session: session)
            }
            if let session = importModel?.session {
                YouTubePageHost(session: session)
            }
        }
        .task { autoPlayIfRequested() }
        // The player script and the solver's parse of it, ready before the first video (surround needs them).
        .task { if consentGranted { await YouTubePlayerScript.shared.prewarm() } }
        .task { autoSearchIfRequested() }
        .task { autoChannelIfRequested() }
        .onChange(of: offersHideWatched, initial: true) { _, offered in
            YouTubeFilterOffer.shared.offersHideWatched = offered
        }
        .onDisappear { YouTubeFilterOffer.shared.offersHideWatched = false }
        .task {
            watchHistory.refreshTiles()
            watchHistory.flush()
            await syncWithAccount()
            await importYouTubeHistoryIfDue()
        }
        // YouTube's own history shelf, whenever it's shown, is imported too.
        .task(id: feedModel.feed == .history && feedModel.phase == .loaded ? feedModel.videos.count : 0) {
            guard feedModel.feed == .history, feedModel.phase == .loaded, !feedModel.videos.isEmpty else { return }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await watchHistory.importFromYouTube(feedModel.videos)
        }
        .youTubeBrowser($browser) {
            Task { await browserClosed() }
        }
        #if os(tvOS)
        // A sign-in sent from a paired device lands with no browser to close.
        .onChange(of: account.isSignedIn) { _, signedIn in
            if signedIn == true { Task { await browserClosed() } }
        }
        #endif
        .overlay {
            if resolvingID != nil {
                ProgressView("Opening…")
                    .padding(24)
                    .background(.regularMaterial, in: .rect(cornerRadius: 16))
            }
        }
        .overlay(alignment: .bottom) {
            if let notice = feedModel.hideNotice {
                hideBanner(notice)
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: feedModel.hideNotice)
        .alert("Can't Play This Video", isPresented: Binding(get: { playError != nil }, set: { if !$0 { playError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(playError ?? "")
        }
        #if os(tvOS)
        .fullScreenCover(item: $presentedVideo) { video in
            TVVideoPlayerView(video: video, onProgress: { position, duration, paused in
                tvReporter?.update(position: position, duration: duration, isPaused: paused)
            }, startSeconds: presentedStart)
            .onDisappear {
                tvReporter?.finish()
                tvReporter = nil
            }
        }
        #endif
    }

    @ViewBuilder
    private var content: some View {
        if isSearching {
            ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
        } else if let searchError {
            ContentUnavailableView("Search Failed", systemImage: "exclamationmark.triangle", description: Text(searchError))
        } else if !submittedQuery.isEmpty {
            if results.isEmpty {
                ContentUnavailableView.search(text: submittedQuery)
            } else {
                #if os(tvOS)
                HStack { hideWatchedButton; Spacer() }
                #endif
                YouTubeChannelStrip(channels: searchChannels) { channelPath.append($0) }
                grid(results, removable: false, filtersWatched: true)
                if continuation != nil {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .onAppear { loadMore() }
                }
            }
        } else {
            shelfBar
            switch shelf {
            case .feed(let feed): feedContent(feed)
            case .recent, nil: recentContent
            }
        }
    }

    // MARK: - Shelves

    private var shelfBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(YouTubeFeed.allCases) { feed in
                    shelfButton(feed.title, systemImage: feed.systemImage, for: .feed(feed))
                }
                shelfButton(watchHistory.isAvailable ? "Watched" : "Recently Watched",
                            systemImage: "play.circle", for: .recent)
                // Nothing to hide on the shelves that are what was watched.
                #if os(tvOS)
                if case .feed(let feed) = shelf, feed != .history {
                    Divider().frame(height: 24)
                    hideWatchedButton
                }
                #endif
            }
            .padding(.vertical, 8)
        }
        .scrollClipDisabled()
    }

    @ViewBuilder
    private func shelfButton(_ title: String, systemImage: String, for target: Shelf) -> some View {
        let button = Button { select(target) } label: { Label(title, systemImage: systemImage) }
        if shelf == target {
            button.buttonStyle(.borderedProminent)
        } else {
            button.buttonStyle(.bordered)
        }
    }

    /// Whether the list on screen is one Hide Watched applies to (see
    /// `YouTubeFilterOffer`).
    private var offersHideWatched: Bool {
        if !submittedQuery.isEmpty { return !results.isEmpty }
        if case .feed(let feed) = shelf, feed != .history { return true }
        return false
    }

    #if os(tvOS)
    @ViewBuilder
    private var hideWatchedButton: some View {
        let button = Button { hideWatched.toggle() } label: {
            Label("Hide Watched", systemImage: hideWatched ? "eye.slash.fill" : "eye.slash")
        }
        .accessibilityIdentifier("youtube.hideWatched")
        if hideWatched {
            button.buttonStyle(.borderedProminent)
        } else {
            button.buttonStyle(.bordered)
        }
    }
    #endif

    @ViewBuilder
    private func feedContent(_ feed: YouTubeFeed) -> some View {
        switch feedModel.phase {
        case .idle, .loading:
            ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
        case .loaded:
            grid(feedModel.videos, removable: false, filtersWatched: feed != .history, recommends: feed == .home)
            if feedModel.hasMore {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    // Nudges again while it stays in view: a batch can take a
                    // moment, and the nudge only scrolls the page.
                    .task(id: feedModel.videos.count) {
                        while !Task.isCancelled {
                            feedModel.loadMore()
                            try? await Task.sleep(for: .seconds(4))
                        }
                    }
            }
        case .empty:
            ContentUnavailableView {
                Label("Nothing Here", systemImage: feed.systemImage)
            } description: {
                Text("YouTube's \(feed.title) page shows no videos.")
            } actions: {
                Button("Reload") { feedModel.reload() }
            }
            .padding(.top, 40)
        case .signedOut:
            ContentUnavailableView {
                Label("Sign In to YouTube", systemImage: "person.crop.circle")
            } description: {
                #if os(tvOS)
                Text("Sign in on a paired iPhone, iPad, Mac or Vision Pro, then send it here: open Settings → YouTube on that device, choose Sign In to Transfer, then Send To this Apple TV. Allow it first in Settings → YouTube on this Apple TV. Videos still play signed out.")
                #else
                Text("Your home page, subscriptions, Watch Later and history come from YouTube's own site, signed in on this device. Videos still play signed out.")
                #endif
            } actions: {
                #if !os(tvOS)
                Button("Sign In") { browser = .signIn }
                    .buttonStyle(.borderedProminent)
                #endif
            }
            .padding(.top, 40)
        case .needsAnswer:
            ContentUnavailableView {
                Label("YouTube Is Waiting", systemImage: "exclamationmark.bubble")
            } description: {
                Text("YouTube's page is asking something, such as which cookies to allow. Answer it there, then come back.")
            } actions: {
                Button("Open YouTube") { browser = .answer(feedModel.pageURL ?? feed.url) }
                    .buttonStyle(.borderedProminent)
            }
            .padding(.top, 40)
        }
    }

    @ViewBuilder
    private var recentContent: some View {
        if watchHistory.isAvailable {
            serverHistoryContent
        } else {
            deviceHistoryContent
        }
    }

    /// Everything watched on every device, from the YouTube backend.
    @ViewBuilder
    private var serverHistoryContent: some View {
        let videos = watchHistory.recent.compactMap(\.summary)
        Group {
            if videos.isEmpty, watchHistory.isLoadingRecent {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
            } else if videos.isEmpty, let error = watchHistory.recentError {
                ContentUnavailableView {
                    Label("Watched Isn't Available", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { Task { await watchHistory.loadRecent() } }
                }
                .padding(.top, 40)
            } else if videos.isEmpty {
                ContentUnavailableView(
                    "Nothing Watched Yet",
                    systemImage: "play.rectangle",
                    description: Text("Videos you watch on any of your devices show here, with where you left them.")
                )
                .padding(.top, 40)
            } else {
                Text("Watched").font(.title2.bold())
                grid(videos, removable: true)
                if watchHistory.recentNext != nil {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .task(id: videos.count) { await watchHistory.loadRecent(more: true) }
                }
            }
        }
        .task { await watchHistory.loadRecent() }
    }

    @ViewBuilder
    private var deviceHistoryContent: some View {
        if history.videos.isEmpty {
            ContentUnavailableView(
                "Search YouTube",
                systemImage: "play.rectangle",
                description: Text("Search for a video, or paste a YouTube link into the search field.")
            )
            .padding(.top, 40)
        } else {
            HStack {
                Text("Recently Watched").font(.title2.bold())
                Spacer()
                Button("Clear", role: .destructive) { history.clear() }
            }
            grid(history.videos, removable: true)
        }
    }

    /// Choosing the shelf already shown loads it again.
    private func select(_ target: Shelf) {
        if shelf == target, case .feed = target {
            feedModel.reload()
            return
        }
        shelf = target
        if case .feed(let feed) = target { feedModel.show(feed) }
    }

    /// The first time: Home when signed in, else what was watched here (or
    /// Home's sign-in prompt when nothing was). After that, catches up with a
    /// sign-in or sign-out made elsewhere (Settings).
    private func syncWithAccount() async {
        let signedIn = await account.refresh()
        guard let shelf else {
            select(signedIn || history.videos.isEmpty ? .feed(.home) : .recent)
            return
        }
        if case .feed(let feed) = shelf,
           feedModel.phase == .idle || signedIn == (feedModel.phase == .signedOut) {
            feedModel.show(feed)
        }
    }

    private func browserClosed() async {
        let signedIn = await account.refresh()
        if signedIn, shelf == .recent || shelf == nil {
            shelf = .feed(.home)
        }
        if case .feed(let feed) = shelf { feedModel.show(feed) }
    }

    #if os(tvOS)
    /// An in-page field and an explicit Search button. The system search field
    /// `.searchable` adds on tvOS sits above a scrolling page the remote
    /// couldn't reach, so there was nothing to focus and no way to submit.
    private var tvSearchField: some View {
        HStack(spacing: 24) {
            TextField("Search YouTube or paste a link", text: $query)
                .textFieldTapTarget()
                .onSubmit { submit() }
                .submitLabel(.search)
            Button("Search") { submit() }
                .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
    #endif

    private func pastedLinkRow(_ id: YouTubeVideoID) -> some View {
        Button {
            play(YouTubeVideoSummary(id: id, title: "YouTube video"))
        } label: {
            Label("Play this link", systemImage: "play.fill")
                .font(.headline)
        }
        .buttonStyle(.borderedProminent)
    }

    /// `filtersWatched`: this list is one Hide Watched applies to (search and
    /// the feeds that aren't YouTube's History), not a record of what was watched.
    @ViewBuilder
    private func grid(_ videos: [YouTubeVideoSummary], removable: Bool, filtersWatched: Bool = false,
                      recommends: Bool = false) -> some View {
        // Channels hidden from recommendations drop out of a list YouTube recommends.
        let videos = recommends ? blocked.filtered(videos) : videos
        // The grid, its filter and its menus' Mark as Watched / Unwatched
        // read the watch history without observing it: a playing video's
        // reports would re-run every tile. This revision changes only when
        // a watched state does (see `filterRevision`).
        let _ = watchHistory.filterRevision
        if filtersWatched, hideWatched {
            let visible = videos.filter { !watchHistory.isNearlyWatched($0) }
            if visible.isEmpty, !videos.isEmpty {
                Label("Everything loaded so far is watched", systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
            } else {
                videoGrid(visible, removable: removable, recommends: recommends)
            }
            // Asks the server about every video now, not as each tile
            // scrolls in, so watched ones are never shown first.
            Color.clear.frame(height: 0)
                .task(id: videos.count) { for video in videos { watchHistory.want(video.id) } }
        } else {
            videoGrid(videos, removable: removable, recommends: recommends)
        }
    }

    private func videoGrid(_ videos: [YouTubeVideoSummary], removable: Bool, recommends: Bool = false) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: YouTubeGridMetrics.cardMinimumWidth),
                                     spacing: YouTubeGridMetrics.spacing, alignment: .top)],
                  spacing: YouTubeGridMetrics.spacing) {
            ForEach(videos) { video in
                Button { play(video) } label: { YouTubeVideoCard(video: video) }
                    #if os(tvOS)
                    .buttonStyle(.borderless)
                    #else
                    .buttonStyle(.plain)
                    #endif
                    .contextMenu {
                        Button("Play", systemImage: "play") { play(video) }
                        if video.author != nil {
                            Button("Go to Channel", systemImage: "person.crop.square") { openChannel(of: video) }
                        }
                        // YouTube's own "Don't recommend channel", on this page's card and on
                        // this device; the other lists are what was asked for, never recommended.
                        if recommends, video.author != nil {
                            Button("Don't Recommend Channel", systemImage: "hand.raised") {
                                feedModel.hideChannel(of: video, onYouTube: true)
                            }
                        }
                        #if !os(tvOS)
                        Button("Copy Link", systemImage: "link") {
                            UIPasteboard.general.string = video.id.watchURL.absoluteString
                        }
                        #endif
                        // Read without observing: the menu is built when the
                        // grid is, and a playing video's reports mustn't
                        // re-run it. `filterRevision` refreshes the grid.
                        if watchHistory.isAvailable {
                            if watchHistory.isMarkedWatched(video.id) {
                                Button("Mark as Unwatched", systemImage: "arrow.counterclockwise") {
                                    Task { await watchHistory.remove(video.id) }
                                }
                            } else if watchHistory.canMarkWatched(video) {
                                Button("Mark as Watched", systemImage: "checkmark.circle") {
                                    watchHistory.markWatched(video)
                                }
                            }
                        }
                        if removable {
                            Button("Remove from History", systemImage: "trash", role: .destructive) {
                                history.remove(video.id)
                                if watchHistory.isAvailable {
                                    Task { await watchHistory.remove(video.id) }
                                }
                            }
                        }
                    }
                    .disabled(resolvingID != nil)
            }
        }
    }

    // MARK: - Search

    private func submit() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        // A pasted link plays rather than searching for its URL text.
        if let id = YouTubeVideoID(parsing: text) {
            play(YouTubeVideoSummary(id: id, title: "YouTube video"))
            return
        }
        submittedQuery = text
        isSearching = true
        searchError = nil
        Task {
            defer { isSearching = false }
            do {
                let page = try await YouTubeInnertube.shared.search(text)
                guard submittedQuery == text else { return }
                results = page.results
                searchChannels = page.channels
                continuation = page.continuation
            } catch {
                guard submittedQuery == text else { return }
                AppLogger.youtube.error("Search failed: \(error.localizedDescription) (\(error.logCode, privacy: .public))")
                searchError = error.localizedDescription
                results = []
                searchChannels = []
                continuation = nil
            }
        }
    }

    private func loadMore() {
        guard let token = continuation, !isLoadingMore else { return }
        let text = submittedQuery
        isLoadingMore = true
        Task {
            defer { isLoadingMore = false }
            guard let page = try? await YouTubeInnertube.shared.search(text, continuation: token),
                  submittedQuery == text else {
                continuation = nil
                return
            }
            let known = Set(results.map(\.id))
            results += page.results.filter { !known.contains($0.id) }
            // A page that added nothing would only ask again forever.
            continuation = page.results.isEmpty ? nil : page.continuation
        }
    }

    private func clearSearch() {
        submittedQuery = ""
        results = []
        searchChannels = []
        continuation = nil
        searchError = nil
    }

    // MARK: - Playback

    /// DEBUG-only, like `tvAutoPlayVideoIndex` (`Support/UITestingConfiguration.swift`):
    /// `-UITestDefault youTubeAutoPlayID=<id or link>` plays that video when
    /// the tab first shows, once, for checking a player's YouTube path
    /// (surround, quality) where nothing else can open a video without taps:
    /// the tvOS simulator and the Mac.
    private func autoPlayIfRequested() {
        #if DEBUG
        let key = "youTubeAutoPlayID"
        guard let raw = HypnosDefaults.store.string(forKey: key) else { return }
        // `-UITestDefault` values persist; this one is for one launch.
        HypnosDefaults.store.removeObject(forKey: key)
        guard let id = YouTubeVideoID(parsing: raw) else { return }
        play(YouTubeVideoSummary(id: id, title: "YouTube video", lengthSeconds: nil))
        #endif
    }

    /// DEBUG-only: `-UITestDefault youTubeAutoSearch=<words>` searches for them
    /// when the tab first shows, once, to look at the results without typing.
    private func autoSearchIfRequested() {
        #if DEBUG
        let key = "youTubeAutoSearch"
        guard let text = HypnosDefaults.store.string(forKey: key), !text.isEmpty else { return }
        HypnosDefaults.store.removeObject(forKey: key)
        query = text
        submit()
        #endif
    }

    /// DEBUG-only: `-UITestDefault youTubeAutoChannel=<UC id>` opens that channel's page.
    private func autoChannelIfRequested() {
        #if DEBUG
        let key = "youTubeAutoChannel"
        guard let id = HypnosDefaults.store.string(forKey: key), !id.isEmpty else { return }
        HypnosDefaults.store.removeObject(forKey: key)
        channelPath.append(YouTubeChannelSummary(id: id, name: "Channel"))
        #endif
    }

    private func play(_ summary: YouTubeVideoSummary) {
        guard resolvingID == nil else { return }
        resolvingID = summary.id
        Task {
            defer { resolvingID = nil }
            do {
                let resolution = try await YouTubeResolver.resolve(summary.id)
                var recorded = summary
                if let title = resolution.video.title { recorded.title = title }
                if recorded.lengthSeconds == nil { recorded.lengthSeconds = resolution.video.duration }
                history.record(recorded)
                watchHistory.noteOpening(recorded)
                let start = resolution.isLive ? nil : await watchHistory.resumePosition(for: summary.id)
                present(resolution.video, startingAt: start)
            } catch {
                playError = error.localizedDescription
            }
        }
    }

    /// `start` is where the watch history says it was left.
    private func present(_ video: GalleryVideo, startingAt start: Double?) {
        #if os(tvOS)
        presentedStart = start
        // A live stream has no position to remember.
        tvReporter = YouTubeVideoID(videoIdentity: video.identity).map(YouTubeLiveStreams.contains) == true
            ? nil : YouTubeWatchReporter(video: video)
        presentedVideo = video
        #else
        var value = VideoWindowValue(video: video, galleryVideos: [video])
        value.startSeconds = start
        // Same rule as the galleries: in place (push, back returns here) unless
        // Settings → Open Media in New Windows is on.
        if appModel.openMediaInNewWindows {
            openWindow(id: HypnosSceneID.videoDetail, value: value)
        } else {
            value.wasPushed = true
            pushWindow(id: HypnosSceneID.videoDetail, value: value)
        }
        #endif
    }

    /// Once a day, signed in: YouTube's history page, loaded in a second
    /// hidden page and scrolled a little, so what was watched in YouTube's
    /// own apps reaches the watch history.
    private func importYouTubeHistoryIfDue() async {
        guard importModel == nil, watchHistory.isImportDue, account.isSignedIn == true else { return }
        let model = YouTubeFeedModel()
        importModel = model
        defer { importModel = nil }
        model.show(.history)
        for _ in 0..<40 {
            try? await Task.sleep(for: .seconds(1))
            if Task.isCancelled || (model.phase != .loading && model.phase != .loaded) { return }
            if model.phase == .loaded, model.videos.count >= 60 || !model.hasMore { break }
            model.loadMore()
        }
        guard model.phase == .loaded else { return }
        await watchHistory.importFromYouTube(model.videos)
    }

    // MARK: - Metrics

    private var horizontalPadding: CGFloat { YouTubeGridMetrics.horizontalPadding }

    // MARK: - Channels

    /// A tile's channel page. Feed cards name their channel without linking it, so
    /// the channel is asked of the video's own player answer then.
    private func openChannel(of video: YouTubeVideoSummary) {
        if let id = video.channelID, let name = video.author {
            channelPath.append(YouTubeChannelSummary(id: id, name: name))
            return
        }
        Task {
            do {
                if let channel = try await YouTubeInnertube.shared.channelSummary(forVideo: video.id) {
                    channelPath.append(channel)
                } else {
                    playError = "YouTube didn't say which channel made this video."
                }
            } catch {
                playError = error.localizedDescription
            }
        }
    }

    /// What was hidden, with Undo, over the bottom of the tab.
    private func hideBanner(_ notice: YouTubeFeedModel.HideNotice) -> some View {
        HStack(spacing: 12) {
            if notice.stage == .asking { ProgressView() }
            VStack(alignment: .leading, spacing: 2) {
                Text(notice.stage == .asking ? "Hiding \(notice.channel)…" : "\(notice.channel) won't be recommended")
                    .font(.callout.weight(.semibold))
                switch notice.stage {
                case .asking: EmptyView()
                case .onYouTube: Text("Hidden here and on YouTube").font(.caption).foregroundStyle(.secondary)
                case .onDevice(let reason):
                    Text(reason.map { "Hidden here only: \($0)" } ?? "Hidden on this device")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if notice.stage != .asking {
                Button("Undo") { feedModel.undoHide() }
                Button { feedModel.dismissHideNotice() } label: { Image(systemName: "xmark") }
                    .accessibilityLabel("Dismiss")
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: Capsule())
        .task(id: notice) {
            guard notice.stage != .asking else { return }
            try? await Task.sleep(for: .seconds(10))
            if feedModel.hideNotice == notice { feedModel.dismissHideNotice() }
        }
    }
}

/// One video: a 16:9 thumbnail with its length, then its title, views,
/// channel and the day it was published, one line each.
struct YouTubeVideoCard: View {
    let video: YouTubeVideoSummary
    @State private var uploadDates = YouTubeUploadDates.shared
    @State private var watchHistory = YouTubeWatchHistory.shared

    private static let dayStyle = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LibraryImage(url: video.thumbnailURL) {
                Rectangle().fill(.quaternary)
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay(alignment: .bottomTrailing) {
                if let length = lengthLabel {
                    Text(length)
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.75), in: .rect(cornerRadius: 4))
                        .padding(6)
                }
            }
            .overlay(alignment: .bottom) {
                if let fraction = watchedFraction {
                    watchedBar(fraction)
                }
            }
            .clipShape(.rect(cornerRadius: 12))
            #if os(tvOS)
            .hoverEffect(.highlight)
            #endif

            Text(video.title)
                .font(.headline)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            VStack(alignment: .leading, spacing: 2) {
                if let channel = video.author { Text(channel) }
                if let views = video.viewCountText {
                    Label(views, systemImage: "eye.fill")
                }
                if let published = publishedLine { Text(published) }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .contentShape(.rect)
        .onAppear {
            uploadDates.want(video.id)
            watchHistory.want(video.id)
        }
        .onDisappear { uploadDates.drop(video.id) }
    }

    /// How far it was watched: the watch history's position, or failing
    /// that YouTube's own bar on a signed-in page.
    private var watchedFraction: Double? {
        YouTubeWatchHistory.watchedFraction(of: video, entry: watchHistory.entry(for: video.id))
    }

    /// YouTube's red bar along the bottom of the thumbnail.
    private func watchedBar(_ fraction: Double) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle().fill(.white.opacity(0.35))
                Rectangle().fill(.red).frame(width: proxy.size.width * max(fraction, 0.03))
            }
        }
        .frame(height: 4)
    }

    private var lengthLabel: String? {
        if let text = video.lengthText { return text }
        guard let seconds = video.lengthSeconds, seconds > 0 else { return nil }
        let total = Int(seconds)
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }

    /// "2026-10-08", in this device's time zone; YouTube's own "3 days ago"
    /// until the lookup answers, or if it can't. Something from the last
    /// day keeps "5 hours ago" in front, which says more than the day alone.
    private var publishedLine: String? {
        guard let date = uploadDates.date(for: video.id) else { return video.publishedText }
        let day = date.formatted(Self.dayStyle)
        if let relative = video.publishedText, Date.now.timeIntervalSince(date) < 86_400 {
            return "\(relative) · \(day)"
        }
        return day
    }
}

/// What the YouTube tab shows until YouTube has been turned on once, the
/// same shape as the old sample-images wall: say what would be contacted,
/// and contact nothing until asked.
struct YouTubeConsentWall: View {
    private static let explanation = "Searching, browsing and playing YouTube videos connects this device to YouTube (Google), and to SponsorBlock for skipping sponsor segments. Nothing is sent to either until you turn this on, and afterwards only when you use YouTube here."

    let onTurnOn: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "play.rectangle")
                .font(.system(size: 64))
                .foregroundStyle(.secondary)
            Text("Turn On YouTube?")
                .font(.title2)
            Text(Self.explanation)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 480)
            Button("Turn On YouTube", action: onTurnOn)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("youtube.turnOn")
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#endif
