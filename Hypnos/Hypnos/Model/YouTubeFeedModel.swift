/*
 Hypnos - the YouTube tab's signed-in feeds (sideload builds only)

 Each feed is a page of YouTube's mobile site loaded in a hidden web view
 (`YouTubePageSession`); this model turns what the page shows into the
 tab's grid. The tab owns one, so the page goes away with the tab and its
 memory with it, and the feed loads again when the tab comes back, the way
 a reopened browser tab would.
 */

#if HYPNOS_YOUTUBE

import DebugTrace
import Foundation
import Observation

/// The mobile site's pages the tab can show.
enum YouTubeFeed: String, CaseIterable, Identifiable, Sendable {
    case home
    case subscriptions
    case watchLater
    case history

    var id: Self { self }

    var title: String {
        switch self {
        case .home: "Home"
        case .subscriptions: "Subscriptions"
        case .watchLater: "Watch Later"
        case .history: "History"
        }
    }

    var systemImage: String {
        switch self {
        case .home: "house"
        case .subscriptions: "rectangle.stack.badge.person.crop"
        case .watchLater: "clock"
        case .history: "clock.arrow.circlepath"
        }
    }

    var url: URL {
        switch self {
        case .home: URL(string: "https://m.youtube.com/")!
        case .subscriptions: URL(string: "https://m.youtube.com/feed/subscriptions")!
        case .watchLater: URL(string: "https://m.youtube.com/playlist?list=WL")!
        case .history: URL(string: "https://m.youtube.com/feed/history")!
        }
    }
}

@MainActor
@Observable
final class YouTubeFeedModel {
    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        /// The page loaded and showed nothing.
        case empty
        case signedOut
        /// The page is waiting on the person: a dialog (the EU cookie
        /// consent, say) or a page that isn't YouTube's (a Google sign-in
        /// check). Nothing loads until it is answered.
        case needsAnswer
    }

    private(set) var feed: YouTubeFeed = .home
    private(set) var videos: [YouTubeVideoSummary] = []
    private(set) var phase: Phase = .idle
    /// Whether the page has more to load.
    private(set) var hasMore = false
    /// Where the page is now, for answering what it waits on.
    private(set) var pageURL: URL?
    /// Created on the first load; the tab hosts its page while it exists.
    private(set) var session: YouTubePageSession?

    /// What was last done to hide a channel, for the tab's banner (with its Undo).
    struct HideNotice: Equatable {
        enum Stage: Equatable {
            /// Waiting for YouTube's own menu to answer.
            case asking
            /// Hidden on this device and on YouTube.
            case onYouTube
            /// Hidden on this device only; `reason` says why not on YouTube.
            case onDevice(reason: String?)
        }

        var channel: String
        var videoID: String
        var stage: Stage
    }

    private(set) var hideNotice: HideNotice?

    @ObservationIgnored private var positions: [YouTubeVideoID: Int] = [:]
    @ObservationIgnored private var emptyCheck: Task<Void, Never>?
    @ObservationIgnored private var lastReload = Date.distantPast

    private static let emptyAfter: Duration = .seconds(15)

    func show(_ feed: YouTubeFeed) {
        self.feed = feed
        guard YouTubeAccount.shared.isSignedIn == true else {
            clear()
            phase = .signedOut
            return
        }
        reload()
    }

    func reload() {
        guard YouTubeAccount.shared.isSignedIn == true else {
            show(feed)
            return
        }
        clear()
        phase = .loading
        lastReload = Date()
        let session = session ?? makeSession()
        session.load(feed.url)
        let loaded = feed
        emptyCheck = Task { [weak self] in
            try? await Task.sleep(for: Self.emptyAfter)
            guard let self, !Task.isCancelled, feed == loaded, phase == .loading else { return }
            phase = .empty
        }
    }

    /// Brings the page's "load more" marker into view. Safe to call again
    /// while a batch is on its way: it only scrolls.
    func loadMore() {
        guard hasMore, phase == .loaded else { return }
        session?.loadMore()
    }

    /// Hides `video`'s channel from every recommendation: on this device
    /// always (`YouTubeBlockedChannels`), and on YouTube too when `video` is a card on the page now
    /// showing (its own "Don't recommend channel", so Home stops offering it for the account).
    func hideChannel(of video: YouTubeVideoSummary, onYouTube: Bool) {
        guard let name = video.author else { return }
        YouTubeBlockedChannels.shared.block(channelID: video.channelID, name: name)
        let id = video.id.rawValue
        guard onYouTube, phase == .loaded, let session else {
            hideNotice = HideNotice(channel: name, videoID: id, stage: .onDevice(reason: nil))
            return
        }
        hideNotice = HideNotice(channel: name, videoID: id, stage: .asking)
        session.dontRecommend(videoID: id)
        // The page answers through its payloads; if it never does, say so.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard let self, self.hideNotice?.videoID == id, self.hideNotice?.stage == .asking else { return }
            self.hideNotice?.stage = .onDevice(reason: "YouTube's menu didn't answer")
        }
    }

    /// Takes back the last hide: on this device, and on YouTube if its menu took it.
    func undoHide() {
        guard let notice = hideNotice else { return }
        if let channel = YouTubeBlockedChannels.shared.channels.first(where: { $0.name.lowercased() == notice.channel.lowercased() }) {
            YouTubeBlockedChannels.shared.unblock(channel)
        }
        if notice.stage == .onYouTube {
            session?.undoDontRecommend(videoID: notice.videoID)
        }
        hideNotice = nil
    }

    func dismissHideNotice() { hideNotice = nil }

    private func handleAction(_ action: String) {
        let parts = action.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count >= 2, var notice = hideNotice, notice.videoID == parts[1] else { return }
        switch parts[0] {
        case "done":
            notice.stage = .onYouTube
        case "failed":
            notice.stage = .onDevice(reason: parts.count > 2 ? "YouTube's menu has no such item here" : nil)
        case "undone":
            hideNotice = nil
            return
        default:
            return
        }
        hideNotice = notice
    }

    private func clear() {
        emptyCheck?.cancel()
        videos = []
        positions = [:]
        hasMore = false
    }

    private func makeSession() -> YouTubePageSession {
        let session = YouTubePageSession()
        session.onPayload = { [weak self] payload in self?.receive(payload) }
        session.onPageFinished = { [weak self] url in self?.pageFinished(url) }
        session.onPageLost = { [weak self] in self?.pageLost() }
        self.session = session
        return session
    }

    private func receive(_ payload: YouTubePageScript.Payload) {
        guard phase != .idle, phase != .signedOut else { return }
        if payload.loggedIn == false {
            YouTubeAccount.shared.pageReportedSignedOut()
            clear()
            phase = .signedOut
            return
        }
        // The page reports every ~250 ms while it is watched. @Observable
        // notifies on every write, equal or not, and the tile grid re-runs
        // (dismissing any open tile context menu) each time, so only write
        // what actually changed.
        if let hasMore = payload.hasMore, hasMore != self.hasMore { self.hasMore = hasMore }
        if let action = payload.action { handleAction(action) }
        for card in payload.cards {
            guard let summary = card.summary else { continue }
            if let position = positions[summary.id] {
                if videos[position] != summary { videos[position] = summary }
            } else {
                positions[summary.id] = videos.count
                videos.append(summary)
            }
        }
        let next: Phase?
        if payload.dialog == true {
            next = .needsAnswer
        } else if !videos.isEmpty {
            next = .loaded
        } else if phase == .needsAnswer {
            next = .loading
        } else {
            next = nil
        }
        if let next, next != phase { phase = next }
    }

    private func pageFinished(_ url: URL?) {
        pageURL = url
        guard phase != .signedOut else { return }
        if !YouTubeAccount.isYouTubePage(url) {
            AppLogger.youtube.notice("YouTube feed page went elsewhere and waits for an answer")
            phase = .needsAnswer
        }
    }

    /// The web process died; load the page again, unless it keeps dying.
    private func pageLost() {
        guard phase == .loading || phase == .loaded, Date().timeIntervalSince(lastReload) > 10 else { return }
        reload()
    }
}

extension YouTubePageScript.Payload.Card {
    var summary: YouTubeVideoSummary? {
        guard let id = YouTubeVideoID(id) else { return nil }
        // The page's byline is [channel, views, age] but a card can lack the
        // channel (then the first item is the views), so sort the items by
        // what they say rather than by position.
        var channel = channel
        var views: String?
        var rest: [String] = []
        for item in (channel.map { [$0] } ?? []) + (metadata ?? []) {
            if YouTubeVideoSummary.isViewCount(item) {
                if views == nil { views = item }
            } else if channel == nil || item != channel {
                rest.append(item)
            }
        }
        if let first = rest.first, channel == nil, !YouTubeVideoSummary.isAge(first) {
            channel = first
            rest.removeFirst()
        } else if let current = channel, YouTubeVideoSummary.isViewCount(current) {
            channel = nil
        }
        if let current = channel, YouTubeVideoSummary.isAge(current) {
            rest.insert(current, at: 0)
            channel = nil
        }
        // A title that swallowed the views ("Title 1.2M views") gives them back.
        var title = title
        if let stripped = YouTubeVideoSummary.splitTrailingViews(title) {
            title = stripped.title
            views = views ?? stripped.views
        }
        return YouTubeVideoSummary(
            id: id,
            title: title,
            author: channel,
            lengthText: duration,
            lengthSeconds: duration.flatMap(YouTubeInnertube.seconds(fromClock:)),
            viewCountText: views,
            publishedText: rest.isEmpty ? nil : rest.joined(separator: " · "),
            watchedFraction: progress
        )
    }
}

#endif
