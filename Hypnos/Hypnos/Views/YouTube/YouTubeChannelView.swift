/*
 Hypnos - a YouTube channel's page (sideload builds only: `HYPNOS_YOUTUBE`)

 Reached from a tile's "Go to Channel", a search result's channel strip,
 and the video window's description panel. It shows who the channel is
 (avatar, handle, subscribers, description) and its videos, which the
 Latest / Popular / Oldest control re-orders: Popular is the channel's top
 videos. It also holds the most direct way to hide a channel from every
 recommendation (`YouTubeBlockedChannels`), and to take that back.

 The data is YouTube's `browse` for the channel signed out
 (`YouTubeInnertube.channel`): the Videos tab, 30 at a time, more as the
 end scrolls into view. Playing a video, and every other action on a tile,
 is the tab's: it hands them in.
 */

#if HYPNOS_YOUTUBE

import SwiftUI

struct YouTubeChannelView: View {
    let channel: YouTubeChannelSummary
    let play: (YouTubeVideoSummary) -> Void

    private enum Phase { case loading, loaded, failed(String) }

    @State private var phase = Phase.loading
    @State private var page: YouTubeChannelPage?
    @State private var videos: [YouTubeVideoSummary] = []
    @State private var continuation: String?
    @State private var sortIndex = 0
    @State private var isLoadingMore = false
    @State private var isChangingSort = false
    @State private var showsFullDescription = false
    @State private var blocked = YouTubeBlockedChannels.shared

    private var isHidden: Bool { blocked.isBlocked(channelID: channel.id, name: channel.name) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                switch phase {
                case .loading:
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                case .failed(let message):
                    ContentUnavailableView {
                        Label("Channel Unavailable", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Try Again") { Task { await load() } }
                    }
                case .loaded:
                    sortPicker
                    grid
                }
            }
            .padding(.horizontal, YouTubeGridMetrics.horizontalPadding)
            .padding(.vertical, 16)
        }
        .navigationTitle(channel.name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await load() }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            LibraryImage(url: channel.avatarURL) { Circle().fill(.quaternary) }
                .frame(width: 84, height: 84)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 6) {
                Text(channel.name).font(.title2.bold())
                let facts = [page?.channel.handle ?? channel.handle, page?.channel.subscriberText ?? channel.subscriberText,
                             page?.videoCountText].compactMap { $0 }
                if !facts.isEmpty {
                    Text(facts.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
                }
                if let description = page?.description {
                    Text(description)
                        .font(.callout)
                        .lineLimit(showsFullDescription ? nil : 3)
                        .fixedSize(horizontal: false, vertical: true)
                    #if !os(tvOS)
                    Button(showsFullDescription ? "Less" : "More") { showsFullDescription.toggle() }
                        .buttonStyle(.plain)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.tint)
                    #endif
                }
                hideButton
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var hideButton: some View {
        if isHidden {
            Button {
                if let hidden = blocked.channels.first(where: {
                    $0.channelID == channel.id || $0.name.lowercased() == channel.name.lowercased()
                }) {
                    blocked.unblock(hidden)
                }
            } label: {
                Label("Recommend This Channel Again", systemImage: "hand.thumbsup")
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("youtube.channel.recommendAgain")
        } else {
            Button {
                blocked.block(channelID: channel.id, name: channel.name)
            } label: {
                Label("Don't Recommend This Channel", systemImage: "hand.raised")
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("youtube.channel.dontRecommend")
        }
    }

    // MARK: Videos

    @ViewBuilder private var sortPicker: some View {
        if let sorts = page?.sorts, sorts.count > 1 {
            #if os(tvOS)
            HStack {
                ForEach(sorts.indices, id: \.self) { index in
                    let button = Button(sorts[index].title) { choose(index) }
                    if sortIndex == index {
                        button.buttonStyle(.borderedProminent)
                    } else {
                        button.buttonStyle(.bordered)
                    }
                }
            }
            #else
            Picker("Sort", selection: Binding(get: { sortIndex }, set: { choose($0) })) {
                ForEach(sorts.indices, id: \.self) { Text(sorts[$0].title).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 420)
            #endif
        }
    }

    @ViewBuilder private var grid: some View {
        if videos.isEmpty {
            ContentUnavailableView("No Videos", systemImage: "play.slash",
                                   description: Text("This channel has no videos here."))
        } else {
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
                            #if !os(tvOS)
                            Button("Copy Link", systemImage: "link") {
                                UIPasteboard.general.string = video.id.watchURL.absoluteString
                            }
                            #endif
                        }
                        .opacity(isChangingSort ? 0.4 : 1)
                }
            }
            if continuation != nil {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .task(id: videos.count) { await loadMore() }
            }
        }
    }

    // MARK: Loading

    private func load() async {
        phase = .loading
        do {
            let loaded = try await YouTubeInnertube.shared.channel(channel.id)
            page = loaded
            videos = loaded.videos
            continuation = loaded.continuation
            sortIndex = 0
            phase = .loaded
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func choose(_ index: Int) {
        guard let page, page.sorts.indices.contains(index), index != sortIndex else { return }
        sortIndex = index
        isChangingSort = true
        Task {
            defer { isChangingSort = false }
            // The first sort is what the page opened with.
            if index == 0 {
                videos = page.videos
                continuation = page.continuation
                return
            }
            if let result = try? await YouTubeInnertube.shared.channelVideos(continuation: page.sorts[index].token,
                                                                             channel: page.channel),
               sortIndex == index {
                videos = result.videos
                continuation = result.continuation
            }
        }
    }

    private func loadMore() async {
        guard let token = continuation, !isLoadingMore, let page else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let sort = sortIndex
        guard let result = try? await YouTubeInnertube.shared.channelVideos(continuation: token, channel: page.channel),
              sort == sortIndex else {
            continuation = nil
            return
        }
        let known = Set(videos.map(\.id))
        videos += result.videos.filter { !known.contains($0.id) }
        // A page that added nothing would only ask again forever.
        continuation = result.videos.isEmpty ? nil : result.continuation
    }
}

/// The channels a search found, as a row above its videos.
struct YouTubeChannelStrip: View {
    let channels: [YouTubeChannelSummary]
    let open: (YouTubeChannelSummary) -> Void

    var body: some View {
        if !channels.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Channels").font(.title3.bold())
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(channels) { channel in
                            Button { open(channel) } label: {
                                HStack(spacing: 10) {
                                    LibraryImage(url: channel.avatarURL) { Circle().fill(.quaternary) }
                                        .frame(width: 44, height: 44)
                                        .clipShape(Circle())
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(channel.name).font(.callout.weight(.semibold)).lineLimit(1)
                                        Text([channel.handle, channel.subscriberText].compactMap { $0 }.joined(separator: " · "))
                                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .frame(maxWidth: 300, alignment: .leading)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .accessibilityIdentifier("youtube.channelResult")
                        }
                    }
                    .padding(.vertical, 4)
                }
                .scrollClipDisabled()
            }
        }
    }
}

/// Sizes the YouTube tab's grids share with a channel's.
enum YouTubeGridMetrics {
    static var cardMinimumWidth: CGFloat {
        #if os(tvOS)
        400
        #else
        260
        #endif
    }

    static var spacing: CGFloat {
        #if os(tvOS)
        48
        #else
        20
        #endif
    }

    static var horizontalPadding: CGFloat {
        #if os(tvOS)
        60
        #else
        20
        #endif
    }
}

#endif
