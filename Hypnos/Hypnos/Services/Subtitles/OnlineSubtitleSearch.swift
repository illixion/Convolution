/*
 Hypnos - find subtitles online (SubDL)

 For players with no file picker (Apple TV). SubDL's API is free with a key
 the viewer registers once (subdl.com) and pastes in Settings → Subtitles; it
 is kept in the Keychain. A search is by title (and season and episode), a
 result downloads as a ZIP holding one SRT, or a season's worth
 (`SubtitleZip`). Nothing is sent but the title, year, season, episode and
 language. The result is handed to `SubtitleController.loadFile`.

 Checked against SubDL's API doc (subdl.com/api-doc, 2026-12-17): `GET
 /api/v1/subtitles` with `api_key`, `film_name`, `type`, `season_number`,
 `episode_number`, `year`, `languages`, `subs_per_page` (max 30); `subtitles[]`
 carries `release_name`, `name`, `url`, `season`, `episode`, `hi`,
 `full_season`; downloads are `https://dl.subdl.com` + `url` (300 a day per IP
 without a paid key). The doc lists no per-subtitle language, so a missing one is
 left empty and fields are read leniently.
 */

import Foundation

struct OnlineSubtitleQuery: Equatable, Sendable {
    /// The film's or series' name.
    var title: String
    var year: Int?
    var season: Int?
    var episode: Int?
    /// Two-letter code ("en").
    var language: String

    var isEpisode: Bool { season != nil && episode != nil }

    /// From what the player shows: a Library episode or film, else the video's own title.
    init(details: PlayerDetails?, fallbackTitle: String?, language: String) {
        let item = details?.libraryItem
        if let item, item.kind == .episode {
            title = item.seriesName ?? item.title
            season = item.seasonNumber
            episode = item.episodeNumber
        } else {
            title = item?.title ?? details?.title ?? fallbackTitle ?? ""
        }
        year = item?.kind == .movie ? item?.year : nil
        self.language = language
    }

    init(title: String, year: Int? = nil, season: Int? = nil, episode: Int? = nil, language: String) {
        self.title = title
        self.year = year
        self.season = season
        self.episode = episode
        self.language = language
    }
}

struct OnlineSubtitleResult: Identifiable, Hashable, Sendable {
    var id: String { path }
    var path: String
    var release: String
    var language: String
    var author: String?
    var hearingImpaired: Bool
    var isFullSeason: Bool
}

enum OnlineSubtitleError: LocalizedError {
    case noKey
    case rejectedKey
    case server(Int)
    case emptyArchive

    var errorDescription: String? {
        switch self {
        case .noKey: String(localized: "Add a free SubDL API key in Settings → Subtitles to search online.")
        case .rejectedKey: String(localized: "SubDL didn't accept the API key. Check it in Settings → Subtitles.")
        case .server(let code): String(localized: "The subtitle site answered \(code).")
        case .emptyArchive: String(localized: "The download held no subtitle file this player can read (SRT or WebVTT).")
        }
    }
}

enum OnlineSubtitleSearch {
    static var hasKey: Bool { !(KeychainStore.string(for: .subdlAPIKey) ?? "").isEmpty }

    private static let apiBase = "https://api.subdl.com/api/v1/subtitles"
    private static let downloadBase = "https://dl.subdl.com"

    static func search(_ query: OnlineSubtitleQuery) async throws -> [OnlineSubtitleResult] {
        guard let key = KeychainStore.string(for: .subdlAPIKey), !key.isEmpty else { throw OnlineSubtitleError.noKey }
        var components = URLComponents(string: apiBase)!
        var items = [
            URLQueryItem(name: "api_key", value: key),
            URLQueryItem(name: "film_name", value: query.title),
            URLQueryItem(name: "type", value: query.isEpisode ? "tv" : "movie"),
            URLQueryItem(name: "languages", value: query.language.uppercased()),
            URLQueryItem(name: "subs_per_page", value: "30"),
            URLQueryItem(name: "client", value: "custom_integration"),
        ]
        if let year = query.year { items.append(URLQueryItem(name: "year", value: String(year))) }
        if let season = query.season { items.append(URLQueryItem(name: "season_number", value: String(season))) }
        if let episode = query.episode { items.append(URLQueryItem(name: "episode_number", value: String(episode))) }
        components.queryItems = items
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 || http.statusCode == 403 { throw OnlineSubtitleError.rejectedKey }
            guard http.statusCode == 200 else { throw OnlineSubtitleError.server(http.statusCode) }
        }
        return try decode(data)
    }

    static func decode(_ data: Data) throws -> [OnlineSubtitleResult] {
        struct Reply: Decodable {
            struct Subtitle: Decodable {
                var release_name: String?
                var name: String?
                var lang: String?
                var language: String?
                var author: String?
                var url: String?
                var hi: Bool?
                var full_season: Bool?
            }
            var status: Bool?
            var error: String?
            var subtitles: [Subtitle]?
        }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        if reply.status == false, (reply.subtitles ?? []).isEmpty, let error = reply.error, error.lowercased().contains("key") {
            throw OnlineSubtitleError.rejectedKey
        }
        return (reply.subtitles ?? []).compactMap { subtitle in
            guard let path = subtitle.url, !path.isEmpty else { return nil }
            return OnlineSubtitleResult(path: path,
                                        release: subtitle.release_name ?? subtitle.name ?? path,
                                        language: (subtitle.language ?? subtitle.lang ?? "").lowercased(),
                                        author: subtitle.author,
                                        hearingImpaired: subtitle.hi ?? false,
                                        isFullSeason: subtitle.full_season ?? false)
        }
    }

    /// Downloads a result and writes the subtitle file in it to the caches folder,
    /// named after the release so the track menu shows something readable.
    static func download(_ result: OnlineSubtitleResult, for query: OnlineSubtitleQuery) async throws -> URL {
        guard let url = URL(string: downloadBase + (result.path.hasPrefix("/") ? "" : "/") + result.path) else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw OnlineSubtitleError.server(http.statusCode) }
        return try SubtitleDownloads.write(data, named: result.release, season: query.season, episode: query.episode)
    }
}

/// Where subtitle files that arrive from a site or a phone are kept until the player has read them.
enum SubtitleDownloads {
    static var folder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("SubtitleDownloads", isDirectory: true)
    }

    /// Writes `data` (an SRT or WebVTT file, or a ZIP holding one) as a file `loadFile` can read.
    static func write(_ data: Data, named name: String, season: Int?, episode: Int?) throws -> URL {
        var contents = data
        var fileName = name
        if SubtitleZip.isZip(data) {
            guard let entry = SubtitleZip.bestEntry(in: data, season: season, episode: episode),
                  let inner = SubtitleZip.contents(of: entry, in: data) else { throw OnlineSubtitleError.emptyArchive }
            contents = inner
            fileName = (entry.name as NSString).lastPathComponent
        }
        let ext = (fileName as NSString).pathExtension.lowercased()
        if ext != "srt" && ext != "vtt" {
            let isVTT = String(data: contents.prefix(16), encoding: .utf8)?.hasPrefix("WEBVTT") == true
            fileName += isVTT ? ".vtt" : ".srt"
        }
        // A file name only: no path separators from a site or a phone.
        let safe = fileName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(String(safe.prefix(120)))
        try contents.write(to: url, options: .atomic)
        return url
    }

    /// Clears what an earlier run left behind.
    static func clear() { try? FileManager.default.removeItem(at: folder) }
}
