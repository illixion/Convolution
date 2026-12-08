/*
 Hypnos - a YouTube video's Up Next list and description, and the card that
 starts the next video (sideload builds only: `HYPNOS_YOUTUBE`)

 `YouTubeWatchPanel` is the popover of the strip's Description button
 (`PlayerChoiceMenu`, so it opens as a RealityKit attachment in the HUD,
 where the title corner and its details don't exist): two tabs, **Up Next**
 (YouTube's related list for the video, each row playing it in this window,
 with a button that hides the channel from every recommendation) and
 **Description** (channel, date, views and the description with tappable
 links and timestamps). `YouTubeUpNextCard` is what hangs under the window
 when a video has ended and Up Next is about to start.
 */

#if HYPNOS_YOUTUBE && !os(tvOS)

import RAVEUI
import SwiftUI

struct YouTubeWatchPanel: View {
    @Bindable var windowModel: VideoWindowModel
    /// Closes the popover.
    let close: () -> Void

    private enum Tab: String, CaseIterable, Identifiable {
        case upNext = "Up Next", description = "Description"
        var id: Self { self }
    }

    @State private var tab = Tab.upNext
    @State private var details: PlayerDetails?
    @State private var blocked = YouTubeBlockedChannels.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            switch tab {
            case .upNext: upNext
            case .description: description
            }
        }
        .frame(width: 400)
        .task(id: windowModel.video.identity) {
            guard let id = windowModel.youTubeID else { return }
            details = await PlayerDetails.youTube(id, video: windowModel.video)
        }
        .task(id: windowModel.video.identity) { await windowModel.loadYouTubeNext() }
    }

    // MARK: Up Next

    private var upNext: some View {
        YouTubeUpNextList(related: windowModel.youTubeNext?.related, upNextID: windowModel.youTubeUpNext?.id,
                          play: { video in
                              close()
                              windowModel.playYouTubeVideo(video)
                          },
                          hide: { video in
                              guard let name = video.author else { return }
                              blocked.block(channelID: video.channelID, name: name)
                              windowModel.refilterYouTubeNext()
                          })
    }

    // MARK: Description

    private var description: some View {
        YouTubeDescriptionBlock(details: details, onSeek: { seconds in
            close()
            windowModel.endScrub(at: seconds)
        })
    }
}

/// YouTube's related list for a video; `related` is nil until it has been asked.
struct YouTubeUpNextList: View {
    let related: [YouTubeVideoSummary]?
    let upNextID: YouTubeVideoID?
    let play: (YouTubeVideoSummary) -> Void
    let hide: (YouTubeVideoSummary) -> Void

    var body: some View {
        if let related, !related.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(related.prefix(20)) { video in
                    HStack(spacing: 4) {
                        Button { play(video) } label: { row(video, isUpNext: video.id == upNextID) }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .layoutPriority(1)
                        Button { hide(video) } label: {
                            Image(systemName: "eye.slash")
                                .frame(width: 36, height: 36)
                                .contentShape(.rect(cornerRadius: 8))
                                #if os(visionOS) || os(iOS)
                                .contentShape(.hoverEffect, .rect(cornerRadius: 8))
                                .hoverEffect(.highlight)
                                #endif
                        }
                        .buttonStyle(.borderless)
                        .fixedSize()
                        .accessibilityLabel("Don't recommend this channel")
                        .help("Don't recommend \(video.author ?? "this channel")")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        } else if related != nil {
            Label("Nothing to suggest", systemImage: "tray")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 80)
        } else {
            ProgressView().frame(maxWidth: .infinity, minHeight: 80)
        }
    }

    private func row(_ video: YouTubeVideoSummary, isUpNext: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            LibraryImage(url: video.thumbnailURL) { Rectangle().fill(.quaternary) }
                .aspectRatio(16 / 9, contentMode: .fit)
                .frame(width: 96)
                .overlay(alignment: .bottomTrailing) {
                    if let length = video.lengthText {
                        Text(length)
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(.black.opacity(0.75), in: .rect(cornerRadius: 3))
                            .padding(4)
                    }
                }
                .clipShape(.rect(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                if isUpNext {
                    Text("UP NEXT").font(.caption2.weight(.bold)).foregroundStyle(.tint)
                }
                Text(video.title)
                    .font(.callout.weight(.medium))
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .layoutPriority(1)
                Group {
                    if let channel = video.author { Text(channel) }
                    Text([video.viewCountText, video.publishedText].compactMap { $0 }.joined(separator: " · "))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(.rect)
    }
}

/// The channel, date, views and description of a video; `details` is nil until loaded.
struct YouTubeDescriptionBlock: View {
    let details: PlayerDetails?
    let onSeek: (Double) -> Void

    var body: some View {
        if let details {
            VStack(alignment: .leading, spacing: 8) {
                if let channel = details.context {
                    Text(channel).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                }
                Text(details.title).font(.headline)
                let line = ([details.subtitle] + [details.facts.isEmpty ? nil : details.facts.joined(separator: " · ")])
                    .compactMap { $0 }.joined(separator: " · ")
                if !line.isEmpty {
                    Text(line).font(.footnote).foregroundStyle(.secondary)
                }
                if let attributed = details.overviewAttributed {
                    Text(attributed)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                        .environment(\.openURL, OpenURLAction { url in
                            guard let seconds = YouTubeDescription.seekSeconds(url) else { return .systemAction }
                            onSeek(seconds)
                            return .handled
                        })
                } else {
                    Text("No description.").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ProgressView().frame(maxWidth: .infinity, minHeight: 80)
        }
    }
}

/// Under the window once a video has ended: what plays next, the seconds
/// left, Play Now and Cancel.
struct YouTubeUpNextCard: View {
    let video: YouTubeVideoSummary
    let seconds: Int
    let playNow: () -> Void
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            LibraryImage(url: video.thumbnailURL) { Rectangle().fill(.quaternary) }
                .aspectRatio(16 / 9, contentMode: .fit)
                .frame(width: 96)
                .clipShape(.rect(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text("Up Next in \(seconds)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(video.title).font(.callout.weight(.semibold)).lineLimit(1)
                if let channel = video.author { Text(channel).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            .frame(maxWidth: 260, alignment: .leading)
            Button("Play Now", systemImage: "play.fill", action: playNow)
            Button("Cancel", systemImage: "xmark", action: cancel)
                .labelStyle(.iconOnly)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        #if os(visionOS)
        .glassBackgroundEffect(in: RoundedRectangle(cornerRadius: 22))
        #else
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
        #endif
        .transition(.opacity.combined(with: .scale(scale: 0.95)))
        .accessibilityIdentifier("player.youtubeUpNext")
    }
}

#endif
