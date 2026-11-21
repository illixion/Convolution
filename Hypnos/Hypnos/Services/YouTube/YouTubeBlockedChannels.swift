/*
 Hypnos - channels the viewer never wants recommended again
 (sideload builds only: `HYPNOS_YOUTUBE`)

 YouTube's own "Don't recommend channel" works on the account: signed in,
 the Home feed (YouTube's mobile site in the hidden page) stops offering
 the channel. That is not enough here, because the other places that
 recommend things don't carry the account: the "Up Next" list after a
 video (YouTube's signed-out `next`) and the feed when signed out. So a
 channel hidden here is also kept on the device, and every recommending
 list drops its videos: Home, Up Next, the related list, and autoplay
 (which would otherwise start one on its own). Search, Subscriptions,
 Watch Later and History are what the viewer chose to look at, and are
 never filtered.

 A channel is matched by its id where both sides know it ("UC…", which
 search, the related list and a video's own answer give), else by its name
 compared case-insensitively (the signed-in feeds' cards name the channel
 but don't link it). The list is a small JSON file in Application Support,
 not `HypnosDefaults.store` (nothing here should ever make the playing
 window's `@AppStorage` views update), and the Settings screen lists it
 with an Unhide button.
 */

#if HYPNOS_YOUTUBE

import Foundation
import Observation

@MainActor
@Observable
final class YouTubeBlockedChannels {
    static let shared = YouTubeBlockedChannels()

    struct Channel: Codable, Hashable, Identifiable, Sendable {
        var name: String
        var channelID: String?
        var since: Date

        /// The id when known, else the name, so a channel hidden by name from a feed
        /// and later by id from a video's page is one entry.
        var id: String { channelID ?? "name:" + name.lowercased() }
    }

    private(set) var channels: [Channel] = []
    /// Bumped whenever the list changes, for views that filter by it.
    private(set) var revision = 0

    private let file: URL

    private init() {
        let directory = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true)) ?? FileManager.default.temporaryDirectory
        file = directory.appendingPathComponent("YouTubeBlockedChannels.json")
        if let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode([Channel].self, from: data) {
            channels = saved
        }
    }

    func isBlocked(channelID: String?, name: String?) -> Bool {
        guard !channels.isEmpty else { return false }
        let lowered = name?.lowercased()
        return channels.contains { channel in
            if let id = channelID, let known = channel.channelID { return id == known }
            if let lowered, !lowered.isEmpty { return channel.name.lowercased() == lowered }
            return false
        }
    }

    func isBlocked(_ video: YouTubeVideoSummary) -> Bool {
        isBlocked(channelID: video.channelID, name: video.author)
    }

    /// `videos` without the hidden channels' ones.
    func filtered(_ videos: [YouTubeVideoSummary]) -> [YouTubeVideoSummary] {
        channels.isEmpty ? videos : videos.filter { !isBlocked($0) }
    }

    func block(channelID: String?, name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty || channelID != nil, !isBlocked(channelID: channelID, name: name) else {
            // Already hidden by name: remember the id too, so it matches by id from now on.
            if let channelID, let index = channels.firstIndex(where: { $0.channelID == nil && $0.name.lowercased() == name.lowercased() }) {
                channels[index].channelID = channelID
                save()
            }
            return
        }
        channels.insert(Channel(name: name, channelID: channelID, since: Date()), at: 0)
        save()
    }

    func unblock(_ channel: Channel) {
        channels.removeAll { $0.id == channel.id }
        save()
    }

    private func save() {
        revision += 1
        let snapshot = channels
        let file = file
        Task.detached(priority: .utility) {
            try? JSONEncoder().encode(snapshot).write(to: file, options: .atomic)
        }
    }
}

#endif
