/*
 Hypnos - a YouTube video's details: channel, views, date and description
 (sideload builds only: `HYPNOS_YOUTUBE`)

 What `PlayerDetails` shows for a Library title's overview and a Stash
 scene's description, for a YouTube video: the channel over the title, the
 published date and view count under it, and the description as the
 uploader wrote it, with its links and timestamps tappable
 (`YouTubeDescription`). The answer comes from what `YouTubeResolver`
 already asked (`YouTubeVideoFacts`), else a player request of its own;
 the date is the web client's `microformat` (`YouTubeInnertube.publishDate`),
 which the visionOS client's answer lacks.
 */

#if HYPNOS_YOUTUBE

import Foundation

extension PlayerDetails {
    /// Nil when YouTube can't be asked (nothing approved yet) or doesn't answer;
    /// the corner keeps what the player knew.
    @MainActor
    static func youTube(_ id: YouTubeVideoID, video: GalleryVideo) async -> PlayerDetails? {
        let info: YouTubePlayerInfo
        if let known = YouTubeVideoFacts.shared.info(for: id) {
            info = known
        } else if let fetched = try? await YouTubeInnertube.shared.player(id) {
            YouTubeVideoFacts.shared.note(fetched)
            info = fetched
        } else {
            return nil
        }
        let published = try? await YouTubeInnertube.shared.publishDate(id)
        var details = PlayerDetails(video: video)
        if let title = info.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { details.title = title }
        details.context = info.author
        details.subtitle = [
            published.map { "Published " + $0.formatted(date: .abbreviated, time: .omitted) },
            info.viewCount.map { $0.formatted(.number.notation(.compactName)) + (info.isLive ? " watching" : " views") },
        ].compactMap { $0 }.joined(separator: " · ").nilIfEmpty
        // Facts: LIVE or the length; the picture readout is the player's own.
        details.facts = details.facts.filter { !$0.contains("×") }
        if info.isLive { details.facts.insert("LIVE", at: 0) }
        if let description = info.description?.trimmingCharacters(in: .whitespacesAndNewlines), !description.isEmpty {
            details.overview = description
            details.overviewAttributed = YouTubeDescription.attributed(description)
        }
        details.rows.removeAll { $0.label == "File" }
        let keywords = info.keywords.prefix(8)
        if !keywords.isEmpty { details.rows.append(Row(label: "Tags", value: keywords.joined(separator: ", "))) }
        return details
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

#endif
