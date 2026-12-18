/*
 Hypnos - find subtitles online (SubDL API v2)

 For players with no file picker (Apple TV). SubDL's API is free with a key
 the viewer registers once (subdl.com) and pastes in Settings → Subtitles; it
 is kept in the Keychain and sent as `Authorization: Bearer`. Free keys get
 2,000 searches and 50 downloads a day.

 A search asks `GET /api/v2/files/search` with the video's file name (or
 "Series S02E16" / "Title Year" built from the Library item): SubDL parses it,
 scopes TV to the episode and ranks each subtitle by how closely its release
 name resembles the file (`match_score`, 0 to 1, shown as a percentage). When
 that finds nothing, `GET /api/v2/subtitles/search` by title, season and episode.
 A download is `GET /api/v2/subtitles/{n_id}/download` (a ZIP, read by
 `SubtitleZip`, which picks the episode out of a season pack). Only the name,
 season, episode and language leave the device. The result goes to
 `SubtitleController.loadFile`.

 Checked against subdl.com/developers on 2026-12-17. The v2 response bodies
 for the two search calls are only partly shown there, so fields are read
 leniently (`n_id` may be missing, then it comes from the v1-style `url`).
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
    /// The video's own file name, when it has one: the best way to find the matching release.
    var fileName: String?
    /// The Jellyfin item, when the video is a Library title: its server can keep the subtitle for every device.
    var jellyfinItemId: String?

    var isEpisode: Bool { season != nil && episode != nil }

    /// From what the player shows: a Library episode or film, else the video's own title.
    init(details: PlayerDetails?, fallbackTitle: String?, fileName: String? = nil, language: String) {
        let item = details?.libraryItem
        if let item, item.kind == .episode {
            title = item.seriesName ?? item.title
            season = item.seasonNumber
            episode = item.episodeNumber
        } else {
            title = item?.title ?? details?.title ?? fallbackTitle ?? ""
        }
        year = item?.kind == .movie ? item?.year : nil
        jellyfinItemId = item?.id
        self.language = language
        self.fileName = fileName
    }

    /// What `files/search` is asked: the real file name, else one made from the title.
    var searchFileName: String {
        if let fileName, !fileName.isEmpty { return fileName }
        if let season, let episode { return String(format: "%@ S%02dE%02d", title, season, episode) }
        return year.map { "\(title) \($0)" } ?? title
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
    var id: String { nID }
    var release: String
    var language: String
    var author: String?
    var hearingImpaired: Bool
    var isFullSeason: Bool
    /// SubDL's `n_id`, which the download endpoint is addressed by.
    var nID: String
    /// 0 to 1, how closely the release resembles the file searched for; nil when not ranked.
    var matchScore: Double?
    /// This subtitle is already stored (on the server or on this device): choosing it costs no download.
    var isSaved = false
    /// The timing correction kept with a stored subtitle, seconds.
    var savedDelay: Double = 0
}

enum OnlineSubtitleError: LocalizedError {
    case noKey
    case rejectedKey
    case server(Int)
    case message(String)
    case emptyArchive

    var errorDescription: String? {
        switch self {
        case .noKey: String(localized: "Add a free SubDL API key in Settings → Subtitles (or in the Jellyfin plugin's settings) to search online.")
        case .rejectedKey: String(localized: "SubDL didn't accept the API key. Check it in Settings → Subtitles.")
        case .message(let text): text
        case .server(let code): String(localized: "The subtitle site answered \(code).")
        case .emptyArchive: String(localized: "The download held no subtitle file this player can read (SRT or WebVTT).")
        }
    }
}

enum OnlineSubtitleSearch {
    static var hasKey: Bool { !(KeychainStore.string(for: .subdlAPIKey) ?? "").isEmpty }

    private static let base = "https://api.subdl.com/api/v2"

    static func search(_ query: OnlineSubtitleQuery) async throws -> [OnlineSubtitleResult] {
        let language = query.language.lowercased()
        var byFile = [URLQueryItem(name: "filename", value: query.searchFileName),
                      URLQueryItem(name: "languages", value: language),
                      URLQueryItem(name: "subs_per_page", value: "30")]
        if query.isEpisode { byFile.append(URLQueryItem(name: "type", value: "tv")) }
        let ranked = try await results(path: "/files/search", items: byFile)
        if !ranked.isEmpty { return ranked }
        var byTitle = [URLQueryItem(name: "film_name", value: query.title),
                       URLQueryItem(name: "languages", value: language),
                       URLQueryItem(name: "type", value: query.isEpisode ? "tv" : "movie")]
        if let season = query.season { byTitle.append(URLQueryItem(name: "season", value: String(season))) }
        if let episode = query.episode { byTitle.append(URLQueryItem(name: "episode", value: String(episode))) }
        return try await results(path: "/subtitles/search", items: byTitle)
    }

    private static func results(path: String, items: [URLQueryItem]) async throws -> [OnlineSubtitleResult] {
        var components = URLComponents(string: base + path)!
        components.queryItems = items
        let (data, _) = try await send(URLRequest(url: components.url!))
        return try decode(data)
    }

    /// One authorised request; maps SubDL's errors to messages a viewer can act on.
    private static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse?) {
        guard let key = KeychainStore.string(for: .subdlAPIKey), !key.isEmpty else { throw OnlineSubtitleError.noKey }
        var request = request
        request.timeoutInterval = 25
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = response as? HTTPURLResponse
        if let http, http.statusCode != 200 {
            if http.statusCode == 401 || http.statusCode == 403 { throw OnlineSubtitleError.rejectedKey }
            if http.statusCode == 404 { return (Data(#"{"subtitles":[]}"#.utf8), http) }
            struct Failure: Decodable { struct Detail: Decodable { var message: String? }; var error: Detail? }
            if let message = (try? JSONDecoder().decode(Failure.self, from: data))?.error?.message {
                throw OnlineSubtitleError.message(message)
            }
            throw OnlineSubtitleError.server(http.statusCode)
        }
        return (data, http)
    }

    static func decode(_ data: Data) throws -> [OnlineSubtitleResult] {
        struct Flexible: Decodable {
            var text: String?
            init(from decoder: Decoder) throws {
                let box = try decoder.singleValueContainer()
                if let string = try? box.decode(String.self) { text = string }
                else if let number = try? box.decode(Int.self) { text = String(number) }
            }
        }
        struct Reply: Decodable {
            struct Subtitle: Decodable {
                var n_id: Flexible?
                var release_name: String?
                var name: String?
                var lang: String?
                var language: String?
                var author: String?
                var url: String?
                var hi: Bool?
                var full_season: Bool?
                var match_score: Double?
            }
            var subtitles: [Subtitle]?
        }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        let found: [OnlineSubtitleResult] = (reply.subtitles ?? []).compactMap { subtitle in
            // v1-style "/subtitle/3197651-3213944.zip" carries the id when n_id is absent.
            let fromURL = subtitle.url.flatMap { path -> String? in
                let file = (path as NSString).lastPathComponent
                return file.isEmpty ? nil : (file as NSString).deletingPathExtension
            }
            guard let nID = subtitle.n_id?.text ?? fromURL, !nID.isEmpty else { return nil }
            return OnlineSubtitleResult(release: subtitle.release_name ?? subtitle.name ?? nID,
                                        language: (subtitle.language ?? subtitle.lang ?? "").lowercased(),
                                        author: subtitle.author,
                                        hearingImpaired: subtitle.hi ?? false,
                                        isFullSeason: subtitle.full_season ?? false,
                                        nID: nID, matchScore: subtitle.match_score)
        }
        // Best release match first; the server's order among equals.
        return found.enumerated().sorted { ($0.element.matchScore ?? -1, -$0.offset) > ($1.element.matchScore ?? -1, -$1.offset) }.map(\.element)
    }

    /// Downloads a result and writes the subtitle file in it to the caches folder,
    /// named after the release so the track menu shows something readable.
    static func download(_ result: OnlineSubtitleResult, for query: OnlineSubtitleQuery) async throws -> URL {
        let escaped = result.nID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? result.nID
        let (data, _) = try await send(URLRequest(url: URL(string: "\(base)/subtitles/\(escaped)/download")!))
        return try SubtitleDownloads.write(data, named: result.release, season: query.season, episode: query.episode)
    }
}

/// Where subtitle files that arrive from a site or a phone are kept until the player has read them.
enum SubtitleDownloads {
    static var folder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("SubtitleDownloads", isDirectory: true)
    }

    /// Writes `data` (an SRT or WebVTT file, or a ZIP holding one) as a file `loadFile` can read.
    static func write(_ data: Data, named name: String, season: Int?, episode: Int?, in directory: URL? = nil) throws -> URL {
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
        let target = directory ?? folder
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let url = target.appendingPathComponent(String(safe.prefix(120)))
        try contents.write(to: url, options: .atomic)
        return url
    }

    /// Clears what an earlier run left behind.
    static func clear() { try? FileManager.default.removeItem(at: folder) }
}
