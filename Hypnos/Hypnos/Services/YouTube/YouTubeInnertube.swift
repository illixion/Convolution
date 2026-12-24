/*
 Hypnos - YouTube's own API, called from the device

 Four calls, all unauthenticated:

 - **player**, asked as YouTube's visionOS app (the values yt-dlp 2026.08.19
   sends for its `visionos` client). It answers with an HLS master playlist up
   to 2160p60, VP9 Profile 2 PQ included, with no PO token and no player
   JavaScript, which is what lets the video play in our own `AVPlayer` and
   reach the depth pipeline (spike: `TVLab/FilmLabTV/YouTubeLab.swift`,
   measured 4K60 HDR10 on an Apple TV). The one extra step is a visitor id
   from a watch page; without it the API answers "Sign in to confirm you're
   not a bot". Its audio is stereo AAC only. A live stream comes back as a
   DVR manifest; a made-for-kids video comes back unplayable and goes to the
   iOS client below.
 - **player** again, as a Samsung TV's YouTube app (TVHTML5, yt-dlp's
   `tv_samsung`), for **surround**: of the clients measured signed out on
   2026-10-25, the TV one lists the 5.1 EC-3 and AC-3 tracks (itags 328, 380)
   as plain stream URLs with no SABR; the visionOS, iOS and Android VR
   clients list stereo only. Those URLs need the player script's challenge
   solved and the pre-roll ad's time to pass (`YouTubeSurround`), and the
   call itself needs the script's `signatureTimestamp`.
 - **search**, as the web client. Only `videoRenderer`s are kept (Shorts and
   channel cards are dropped); a continuation token pages further.
 - **player** again, as the web client, for the day a video was published
   (`publishDate`). Without a PO token that client won't play anything, but
   its answer still carries the video's `microformat` (~3 KB), which the
   visionOS client's lacks. The feeds and search only say "3 days ago".

 - **player** once more, as the iOS app, for what the visionOS client
   refuses: made-for-kids videos. Its answer has no HLS manifest, only the
   adaptive formats (fragmented MP4 with a `sidx`, plain URLs with no `n`
   challenge, H.264 and AAC), which `YouTubeAdaptiveStreams` turns into a
   master playlist on loopback. Live streams need none of this: the visionOS
   client answers a live stream with a DVR HLS manifest.
 - **browse**, as the web client, for a channel: its header (name, handle,
   subscribers, description) and its Videos tab, which the sort chips
   (Latest, Popular, Oldest) re-request as a continuation.
 - **next**, as the web client, for what plays after (`watchNext`): the
   autoplay candidate and the related list.

 These shapes are YouTube's private API and change without notice; every
 parse is defensive and a missing field degrades to nil rather than failing
 the whole response.
 */

#if HYPNOS_YOUTUBE

import Foundation

/// What the player API said about one video.
struct YouTubePlayerInfo: Sendable {
    var id: YouTubeVideoID
    var hlsURL: URL?
    var title: String?
    var author: String?
    var lengthSeconds: Double?
    var isLive: Bool
    /// `OK`, `UNPLAYABLE`, `LOGIN_REQUIRED`, `ERROR`, …
    var status: String
    var reason: String?
    var channelID: String?
    var viewCount: Int?
    /// The description as the uploader wrote it (YouTube names it `shortDescription`; it is whole).
    var description: String?
    var keywords: [String] = []
    /// The adaptive formats the answer lists (fragmented MP4 and WebM files
    /// at plain URLs). Only `YouTubeInnertube.player` fills it: the visionOS
    /// client's answer carries them beside its HLS master, and they keep
    /// working when that master's playlists 404 (`YouTubeAdaptiveStreams`).
    var adaptiveFormats: [YouTubeAdaptiveFormat] = []
    /// The scrub-preview sprite sheets (`storyboards.playerStoryboardSpecRenderer.spec`),
    /// the frames yt-dlp lists as its `sb*` mhtml formats (`YouTubeStoryboard`).
    var storyboardSpec: String?

    /// A live stream is playable too: its manifest is a DVR playlist.
    var isPlayable: Bool { status == "OK" && hlsURL != nil }
}

/// One adaptive format from a client's answer: a fragmented MP4 (or WebM)
/// file with an index, served as a plain URL.
struct YouTubeAdaptiveFormat: Sendable {
    var itag: Int
    var codecs: String
    var isVideo: Bool
    var width: Int?
    var height: Int?
    var framesPerSecond: Int?
    var bitrate: Int
    var url: URL
    var initRange: ClosedRange<Int>
    var indexRange: ClosedRange<Int>
    var channels: Int?
    /// The audio track's id ("en.4", "es-419.3"), when the video has several.
    var trackID: String?
    var trackName: String?
    var isDefaultTrack: Bool
    var isDRC: Bool
    /// HLS's VIDEO-RANGE for the picture: "SDR", "PQ" or "HLG".
    var videoRange: String
    /// A WebM file (VP9), which HLS can't name as it is: only the Matroska
    /// remux plays it (`YouTubeAdaptiveStreams`).
    var isWebM: Bool

    init?(_ json: [String: Any]) {
        guard let itag = json["itag"] as? Int, let mime = json["mimeType"] as? String,
              mime.hasPrefix("video/mp4") || mime.hasPrefix("audio/mp4") || mime.hasPrefix("video/webm"),
              let codecs = mime.firstMatch(of: #/codecs="([^"]+)"/#).map({ String($0.1) }),
              let urlString = json["url"] as? String, let url = URL(string: urlString) else { return nil }
        func range(_ key: String) -> ClosedRange<Int>? {
            guard let object = json[key] as? [String: Any],
                  let start = (object["start"] as? String).flatMap(Int.init),
                  let end = (object["end"] as? String).flatMap(Int.init), start <= end else { return nil }
            return start...end
        }
        guard let initRange = range("initRange"), let indexRange = range("indexRange") else { return nil }
        let track = json["audioTrack"] as? [String: Any]
        self.itag = itag
        self.codecs = codecs
        isVideo = mime.hasPrefix("video/")
        width = json["width"] as? Int
        height = json["height"] as? Int
        framesPerSecond = json["fps"] as? Int
        bitrate = json["bitrate"] as? Int ?? json["averageBitrate"] as? Int ?? 0
        self.url = url
        self.initRange = initRange
        self.indexRange = indexRange
        channels = json["audioChannels"] as? Int
        trackID = track?["id"] as? String
        trackName = track?["displayName"] as? String
        isDefaultTrack = track.map { $0["audioIsDefault"] as? Bool ?? false } ?? true
        isDRC = json["isDrc"] as? Bool ?? false
        isWebM = mime.hasPrefix("video/webm")
        videoRange = switch (json["colorInfo"] as? [String: Any])?["transferCharacteristics"] as? String {
        case "COLOR_TRANSFER_CHARACTERISTICS_SMPTEST2084": "PQ"
        case "COLOR_TRANSFER_CHARACTERISTICS_ARIB_STD_B67": "HLG"
        default: "SDR"
        }
    }
}

/// What a client said: the player facts and the formats it lists.
struct YouTubeAdaptiveInfo: Sendable {
    var info: YouTubePlayerInfo
    var formats: [YouTubeAdaptiveFormat]
}

/// What `next` says about a video: the autoplay candidate and the related list.
struct YouTubeWatchNext: Sendable {
    var autoplay: YouTubeVideoID?
    var related: [YouTubeVideoSummary]
}

/// The TV client's audio formats for one video (`YouTubeInnertube.tvAudioFormats`).
struct YouTubeTVAudio: Sendable {
    struct Format: Sendable {
        var itag: Int
        /// "ec-3", "ac-3", "mp4a.40.2", "opus", …
        var codecs: String
        var channels: Int
        var bitrate: Int?
        /// A plain stream URL, or nil when the format comes as a cipher.
        var url: String?
        var signatureCipher: String?
        var initRange: ClosedRange<Int>?
        var indexRange: ClosedRange<Int>?
        var language: String?
        /// The video's own track among dubbed ones (absent: the only one).
        var isDefaultTrack: Bool
        /// A loudness-compressed (DRC) copy of another format.
        var isDRC: Bool
        /// What names the file: two clients that list the same size and modification time list the same
        /// bytes, so a range of one is a range of the other.
        var contentLength: Int?
        var lastModified: String?

        init?(_ json: [String: Any]) {
            guard let itag = json["itag"] as? Int, let mime = json["mimeType"] as? String,
                  mime.hasPrefix("audio/"),
                  let codecs = mime.firstMatch(of: #/codecs="([^"]+)"/#).map({ String($0.1) }) else { return nil }
            func range(_ key: String) -> ClosedRange<Int>? {
                guard let object = json[key] as? [String: Any],
                      let start = (object["start"] as? String).flatMap(Int.init),
                      let end = (object["end"] as? String).flatMap(Int.init), start <= end else { return nil }
                return start...end
            }
            let track = json["audioTrack"] as? [String: Any]
            self.itag = itag
            self.codecs = codecs
            channels = json["audioChannels"] as? Int ?? 2
            bitrate = json["bitrate"] as? Int
            url = json["url"] as? String
            signatureCipher = json["signatureCipher"] as? String
            initRange = range("initRange")
            indexRange = range("indexRange")
            language = (track?["id"] as? String)?.split(separator: ".").first.map(String.init)
            isDefaultTrack = track.map { $0["audioIsDefault"] as? Bool ?? false } ?? true
            isDRC = json["isDrc"] as? Bool ?? false
            contentLength = (json["contentLength"] as? String).flatMap(Int.init)
            lastModified = json["lastModified"] as? String
        }
    }

    /// `OK`, `UNPLAYABLE`, `LOGIN_REQUIRED`, …
    var status: String
    var formats: [Format]
    /// When the pre-roll has run out and the URLs work.
    var availableAt: Date
}

/// One search result.
struct YouTubeVideoSummary: Identifiable, Hashable, Codable, Sendable {
    var id: YouTubeVideoID
    var title: String
    var author: String?
    var lengthText: String?
    var lengthSeconds: Double?
    var viewCountText: String?
    var publishedText: String?
    /// How far YouTube's own history says it was watched, 0–1, from a
    /// signed-in page's red bar.
    var watchedFraction: Double?
    /// The channel's id ("UC…") when the source said it; nil on the feeds,
    /// whose cards name the channel but don't link it.
    var channelID: String?

    var thumbnailURL: URL { YouTubeInnertube.thumbnailURL(for: id) }

    /// "1.2M views", "523 watching"; not "No views" or an age.
    static func isViewCount(_ text: String) -> Bool {
        text.range(of: #"^\s*[\d.,]+\s*[KMB]?\s*(views?|watching|viewers?)\s*$"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func isAge(_ text: String) -> Bool {
        text.range(of: #"\bago\b|^streamed|^premiered|^scheduled"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// A title with the view count glued on its end: ("Title", "1.2M views").
    static func splitTrailingViews(_ title: String) -> (title: String, views: String)? {
        guard let range = title.range(of: #"[\s•·|-]+[\d.,]+\s*[KMB]?\s*(views?|watching)\s*$"#,
                                      options: [.regularExpression, .caseInsensitive]) else { return nil }
        let head = String(title[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
        let views = String(title[range]).trimmingCharacters(in: CharacterSet(charactersIn: " •·|-"))
        return head.isEmpty ? nil : (head, views)
    }
}

struct YouTubeSearchPage: Sendable {
    var results: [YouTubeVideoSummary]
    var continuation: String?
    /// Channels the search found, on its first page only.
    var channels: [YouTubeChannelSummary] = []
}

/// A channel as a search lists it, or as a video says who made it.
struct YouTubeChannelSummary: Identifiable, Hashable, Codable, Sendable {
    /// "UC…"
    var id: String
    var name: String
    var handle: String?
    var subscriberText: String?
    var avatarURL: URL?
}

/// A channel's page: who it is, its sort options and a page of its videos.
struct YouTubeChannelPage: Sendable {
    struct Sort: Hashable, Sendable {
        var title: String
        var token: String
    }

    var channel: YouTubeChannelSummary
    var description: String?
    var videoCountText: String?
    /// Latest, Popular, Oldest, as the page offers them (the first is what `videos` is).
    var sorts: [Sort]
    var videos: [YouTubeVideoSummary]
    var continuation: String?
}

enum YouTubeInnertubeError: LocalizedError {
    case badResponse(Int)
    case unreadable

    var errorDescription: String? {
        switch self {
        case .badResponse(let code): "YouTube answered with HTTP \(code)."
        case .unreadable: "YouTube's answer couldn't be read."
        }
    }
}

actor YouTubeInnertube {
    static let shared = YouTubeInnertube()

    private static let base = URL(string: "https://www.youtube.com/youtubei/v1/")!

    // The visionOS app, as yt-dlp 2026.08.19 presents it.
    private static let visionAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
    private static let visionClient: [String: String] = [
        "clientName": "VISIONOS", "clientVersion": "1.02", "deviceMake": "Apple",
        "deviceModel": "RealityDevice17,1", "userAgent": visionAgent,
        "osName": "visionOS", "osVersion": "26.5.23O471", "hl": "en", "gl": "US",
    ]
    // The iOS app, as it answered on 2026-11-21 (yt-dlp's `ios` client values).
    private static let iosAgent = "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)"
    private static let iosClient: [String: String] = [
        "clientName": "IOS", "clientVersion": "20.10.4", "deviceMake": "Apple",
        "deviceModel": "iPhone16,2", "userAgent": iosAgent,
        "osName": "iPhone", "osVersion": "18.3.2.22D82", "hl": "en", "gl": "US",
    ]
    private static let webClientVersion = "2.20260708.00.00"
    // A Samsung TV's app, as yt-dlp 2026.10.21 presents its `tv_samsung` client.
    private static let tvAgent = "Mozilla/5.0 (SMART-TV; Linux; Tizen 2.4.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/2.4.0 TV Safari/538.1"
    static let tvClientVersion = "5.20260707"

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }()

    /// A visitor id lasts for months; one per launch keeps watch-page
    /// fetches (~1 MB each) to the first video.
    private var visitorData: (value: String, fetched: Date)?

    static func thumbnailURL(for id: YouTubeVideoID) -> URL {
        URL(string: "https://i.ytimg.com/vi/\(id.rawValue)/mqdefault.jpg")!
    }

    // MARK: - Player

    func player(_ id: YouTubeVideoID) async throws -> YouTubePlayerInfo {
        let json = try await visionPlayer(id)
        var info = Self.playerInfo(id, json)
        info.adaptiveFormats = Self.adaptiveFormats(in: json)
        return info
    }

    /// The adaptive formats a player answer lists that this app can play.
    nonisolated static func adaptiveFormats(in json: [String: Any]) -> [YouTubeAdaptiveFormat] {
        let listed = ((json["streamingData"] as? [String: Any])?["adaptiveFormats"] as? [[String: Any]]) ?? []
        return listed.compactMap(YouTubeAdaptiveFormat.init)
    }

    /// The iOS client's formats for a video the visionOS client refuses (a
    /// made-for-kids video). Nothing here plays by itself: no HLS manifest,
    /// only the adaptive formats.
    func adaptiveStreams(_ id: YouTubeVideoID) async throws -> YouTubeAdaptiveInfo {
        let visitor = try? await visitorID(for: id)
        var context = Self.iosClient
        if let visitor { context["visitorData"] = visitor }
        var headers = [
            "User-Agent": Self.iosAgent,
            "X-YouTube-Client-Name": "5",
            "X-YouTube-Client-Version": Self.iosClient["clientVersion"] ?? "",
        ]
        if let visitor { headers["X-Goog-Visitor-Id"] = visitor }
        let json = try await post("player", body: [
            "context": ["client": context],
            "videoId": id.rawValue,
            "contentCheckOk": true,
            "racyCheckOk": true,
        ], headers: headers)
        return YouTubeAdaptiveInfo(info: Self.playerInfo(id, json), formats: Self.adaptiveFormats(in: json))
    }

    /// What comes after a video: the autoplay candidate and the related
    /// list, as the web client's `next` lists them (signed out). Only videos
    /// are kept (no Shorts, playlists or mixes).
    func watchNext(_ id: YouTubeVideoID) async throws -> YouTubeWatchNext {
        let json = try await post("next", body: [
            "context": ["client": ["clientName": "WEB", "clientVersion": Self.webClientVersion,
                                   "hl": "en", "gl": "US"]],
            "videoId": id.rawValue,
        ], headers: [
            "User-Agent": Self.visionAgent,
            "X-YouTube-Client-Name": "1",
            "X-YouTube-Client-Version": Self.webClientVersion,
        ])
        var autoplay: YouTubeVideoID?
        var related: [YouTubeVideoSummary] = []
        var seen: Set<YouTubeVideoID> = [id]
        Self.walk(json) { key, value in
            if key == "autoplayVideo", autoplay == nil, let object = value as? [String: Any],
               let raw = (object["watchEndpoint"] as? [String: Any])?["videoId"] as? String {
                autoplay = YouTubeVideoID(raw)
            } else if key == "lockupViewModel", let lockup = value as? [String: Any],
                      let summary = Self.summary(lockup: lockup), seen.insert(summary.id).inserted {
                related.append(summary)
            } else if key == "compactVideoRenderer", let renderer = value as? [String: Any],
                      let summary = Self.summary(renderer), seen.insert(summary.id).inserted {
                related.append(summary)
            }
        }
        return YouTubeWatchNext(autoplay: autoplay, related: related)
    }

    /// One video as a list entry, from its player answer: for the autoplay
    /// candidate, which `next` names by id only.
    func summary(of id: YouTubeVideoID) async throws -> YouTubeVideoSummary? {
        let info = try await player(id)
        guard info.status == "OK", let title = info.title else { return nil }
        var summary = YouTubeVideoSummary(
            id: id, title: title, author: info.author,
            lengthText: nil, lengthSeconds: info.isLive ? nil : info.lengthSeconds,
            viewCountText: info.viewCount.map { $0.formatted(.number.notation(.compactName)) + (info.isLive ? " watching" : " views") },
            publishedText: info.isLive ? "LIVE" : nil
        )
        summary.channelID = info.channelID
        return summary
    }

    /// A `lockupViewModel` (the web's newer card) as a summary; nil unless it is a video.
    static func summary(lockup: [String: Any]) -> YouTubeVideoSummary? {
        guard lockup["contentType"] as? String == "LOCKUP_CONTENT_TYPE_VIDEO",
              let raw = lockup["contentId"] as? String, let id = YouTubeVideoID(raw),
              let metadata = (lockup["metadata"] as? [String: Any])?["lockupMetadataViewModel"] as? [String: Any],
              let title = (metadata["title"] as? [String: Any])?["content"] as? String else { return nil }
        let rows = ((metadata["metadata"] as? [String: Any])?["contentMetadataViewModel"] as? [String: Any])?["metadataRows"]
            as? [[String: Any]] ?? []
        let parts: [[String]] = rows.map { row in
            ((row["metadataParts"] as? [[String: Any]]) ?? []).compactMap { ($0["text"] as? [String: Any])?["content"] as? String }
        }
        // Rows are [channel] then [views, age]; a stream's second row may be empty.
        // The new cards say "209M" where the old ones said "209M views".
        let flat = parts.flatMap { $0 }
        // The first row is the channel, except on a channel's own page where it is the views.
        func isStat(_ text: String) -> Bool {
            YouTubeVideoSummary.isViewCount(text) || YouTubeVideoSummary.isAge(text)
                || text.range(of: #"^\s*[\d.,]+\s*[KMB]?\s*$"#, options: [.regularExpression, .caseInsensitive]) != nil
        }
        let channel = parts.first?.first.flatMap { isStat($0) ? nil : $0 }
        var views = flat.first(where: YouTubeVideoSummary.isViewCount)
        if views == nil, let bare = flat.dropFirst().first(where: { $0.range(of: #"^\s*[\d.,]+\s*[KMB]?\s*$"#, options: [.regularExpression, .caseInsensitive]) != nil }) {
            views = bare.trimmingCharacters(in: .whitespaces) + " views"
        }
        let age = flat.first(where: YouTubeVideoSummary.isAge)
        var length: String?
        Self.walk(lockup["contentImage"] ?? [:]) { key, value in
            if key == "thumbnailBadgeViewModel", length == nil, let badge = value as? [String: Any],
               let text = badge["text"] as? String, text.range(of: #"^(?:\d+:)?\d{1,2}:\d{2}$"#, options: .regularExpression) != nil {
                length = text
            }
        }
        var summary = YouTubeVideoSummary(
            id: id, title: title, author: channel, lengthText: length,
            lengthSeconds: length.flatMap(seconds(fromClock:)),
            viewCountText: views, publishedText: age
        )
        var channelID: String?
        Self.walk(lockup["metadata"] ?? [:]) { key, value in
            if key == "browseId", channelID == nil, let browse = value as? String, browse.hasPrefix("UC") { channelID = browse }
        }
        summary.channelID = channelID
        return summary
    }

    /// The video's caption tracks as the visionOS client lists them: signed
    /// URLs that need no PO token, the languages YouTube can translate them
    /// into (`tlang`) and the track its default audio goes with.
    func captionList(_ id: YouTubeVideoID) async throws -> YouTubeCaptionList {
        let json = try await visionPlayer(id)
        let renderer = (json["captions"] as? [String: Any])?["playerCaptionsTracklistRenderer"] as? [String: Any]
        let tracks = ((renderer?["captionTracks"] as? [[String: Any]]) ?? []).compactMap(YouTubeCaptionTrack.init)
        let translations = ((renderer?["translationLanguages"] as? [[String: Any]]) ?? []).compactMap { entry -> SubtitleTranslationLanguage? in
            guard let code = entry["languageCode"] as? String else { return nil }
            let names = entry["languageName"] as? [String: Any]
            let theirs = (names?["simpleText"] as? String) ?? ((names?["runs"] as? [[String: Any]])?.first?["text"] as? String)
            return SubtitleTranslationLanguage(code: code, name: Locale.current.localizedString(forIdentifier: code) ?? theirs ?? code)
        }
        // A video with several audio languages (dubs) has an entry for each,
        // all naming the same tracks; the default one is what plays first.
        let audio = renderer?["audioTracks"] as? [[String: Any]] ?? []
        let audioIndex = (renderer?["defaultAudioTrackIndex"] as? Int) ?? 0
        let defaultIndex = audio.indices.contains(audioIndex) ? audio[audioIndex]["defaultCaptionTrackIndex"] as? Int : nil
        return YouTubeCaptionList(tracks: tracks, translations: translations, defaultTrackIndex: defaultIndex)
    }

    private func visionPlayer(_ id: YouTubeVideoID) async throws -> [String: Any] {
        let visitor = try? await visitorID(for: id)
        var context = Self.visionClient
        if let visitor { context["visitorData"] = visitor }
        var headers = [
            "User-Agent": Self.visionAgent,
            "X-YouTube-Client-Name": "101",
            "X-YouTube-Client-Version": "1.02",
        ]
        if let visitor { headers["X-Goog-Visitor-Id"] = visitor }
        return try await post("player", body: [
            "context": ["client": context],
            "videoId": id.rawValue,
            "contentCheckOk": true,
            "racyCheckOk": true,
        ], headers: headers)
    }

    nonisolated static func playerInfo(_ id: YouTubeVideoID, _ json: [String: Any]) -> YouTubePlayerInfo {
        let playability = json["playabilityStatus"] as? [String: Any]
        let streaming = json["streamingData"] as? [String: Any]
        let details = json["videoDetails"] as? [String: Any]
        return YouTubePlayerInfo(
            id: id,
            hlsURL: (streaming?["hlsManifestUrl"] as? String).flatMap(URL.init(string:)),
            title: details?["title"] as? String,
            author: details?["author"] as? String,
            lengthSeconds: (details?["lengthSeconds"] as? String).flatMap(Double.init),
            isLive: (details?["isLive"] as? Bool) ?? false,
            status: playability?["status"] as? String ?? "ERROR",
            reason: playability?["reason"] as? String,
            channelID: details?["channelId"] as? String,
            viewCount: (details?["viewCount"] as? String).flatMap(Int.init),
            description: details?["shortDescription"] as? String,
            keywords: details?["keywords"] as? [String] ?? [],
            storyboardSpec: ((json["storyboards"] as? [String: Any])?["playerStoryboardSpecRenderer"] as? [String: Any])?["spec"] as? String
        )
    }

    /// Which TV client to ask for the 5.1 tracks.
    enum TVClient: Sendable {
        /// `TVHTML5_SIMPLY`: lists the same 5.1 tracks (itag 328 EC-3, 380 AC-3), the same files, and has
        /// no pre-roll, so googlevideo serves it at once, but only the first ~3 MB of each file (62 s of
        /// 384 kbps audio; 403 past it, at any time, on every video measured 2026-11-25). Measured on 26
        /// videos with 5.1: all 12 the Samsung client lists it for, with the same size and modification time.
        case simply
        /// `TVHTML5` as a Samsung TV: the whole file, once its pre-roll's gate opens (~3.8 s after the answer).
        case samsung
    }

    /// The video's audio-only formats as a TV client lists them, and how
    /// long its pre-roll keeps their URLs locked.
    func tvAudioFormats(_ id: YouTubeVideoID, signatureTimestamp: Int, client: TVClient = .samsung) async throws -> YouTubeTVAudio {
        let visitor = try? await visitorID(for: id)
        var context: [String: Any]
        var headers: [String: String]
        switch client {
        case .samsung:
            context = [
                "clientName": "TVHTML5", "clientVersion": Self.tvClientVersion, "deviceMake": "Samsung",
                "deviceModel": "SmartTV", "clientScreen": "WATCH", "hl": "en", "gl": "US",
            ]
            headers = ["User-Agent": Self.tvAgent, "X-YouTube-Client-Name": "7", "X-YouTube-Client-Version": Self.tvClientVersion]
        case .simply:
            context = ["clientName": "TVHTML5_SIMPLY", "clientVersion": "1.0", "clientScreen": "WATCH", "hl": "en", "gl": "US"]
            headers = ["User-Agent": Self.tvAgent, "X-YouTube-Client-Name": "75", "X-YouTube-Client-Version": "1.0"]
        }
        if let visitor {
            context["visitorData"] = visitor
            headers["X-Goog-Visitor-Id"] = visitor
        }
        let json = try await post("player", body: [
            "context": ["client": context],
            "videoId": id.rawValue,
            "contentCheckOk": true,
            "racyCheckOk": true,
            "playbackContext": ["contentPlaybackContext": [
                "html5Preference": "HTML5_PREF_WANTS", "signatureTimestamp": signatureTimestamp,
            ]],
        ], headers: headers)
        let answeredAt = Date()
        let status = (json["playabilityStatus"] as? [String: Any])?["status"] as? String ?? "ERROR"
        let adaptive = ((json["streamingData"] as? [String: Any])?["adaptiveFormats"] as? [[String: Any]]) ?? []
        let formats = adaptive.compactMap(YouTubeTVAudio.Format.init)
        return YouTubeTVAudio(status: status, formats: formats,
                              availableAt: answeredAt.addingTimeInterval(Self.preRollSeconds(json)))
    }

    /// The Samsung TV client's whole player answer for a video, asked as the account that signed in
    /// with a code (`YouTubeTVSignIn`): the same request `tvAudioFormats` makes (Tizen user agent,
    /// client version, visitor id, signature timestamp) plus `Authorization: Bearer`. Measured
    /// 2026-12-24: with the token an age-restricted video answers OK; without it, LOGIN_REQUIRED.
    /// Without a visitor id or signature timestamp YouTube answers "The page needs to be reloaded".
    func accountTVPlayer(_ id: YouTubeVideoID, signatureTimestamp: Int, accessToken: String) async throws -> Data {
        let visitor = try? await visitorID(for: id)
        var context: [String: Any] = [
            "clientName": "TVHTML5", "clientVersion": Self.tvClientVersion, "deviceMake": "Samsung",
            "deviceModel": "SmartTV", "clientScreen": "WATCH", "hl": "en", "gl": "US",
        ]
        var headers = [
            "User-Agent": Self.tvAgent, "X-YouTube-Client-Name": "7", "X-YouTube-Client-Version": Self.tvClientVersion,
            "Authorization": "Bearer \(accessToken)",
        ]
        if let visitor {
            context["visitorData"] = visitor
            headers["X-Goog-Visitor-Id"] = visitor
        }
        let json = try await post("player", body: [
            "context": ["client": context],
            "videoId": id.rawValue,
            "contentCheckOk": true,
            "racyCheckOk": true,
            "playbackContext": ["contentPlaybackContext": [
                "html5Preference": "HTML5_PREF_WANTS", "signatureTimestamp": signatureTimestamp,
            ]],
        ], headers: headers)
        // Data crosses the actor boundary; a `[String: Any]` can't.
        return try JSONSerialization.data(withJSONObject: json)
    }

    /// How long the pre-roll ads hold the stream URLs back: each ad shown
    /// before the video, for its skip offset when it has one, else its
    /// length. googlevideo answers 403 until then (yt-dlp's
    /// `_get_available_at_timestamp`).
    nonisolated static func preRollSeconds(_ json: [String: Any]) -> TimeInterval {
        var renderers: [[String: Any]] = []
        for placement in (json["adPlacements"] as? [[String: Any]]) ?? [] {
            guard let renderer = placement["adPlacementRenderer"] as? [String: Any],
                  let config = (renderer["config"] as? [String: Any])?["adPlacementConfig"] as? [String: Any],
                  config["kind"] as? String == "AD_PLACEMENT_KIND_START",
                  let ad = (renderer["renderer"] as? [String: Any])?["instreamVideoAdRenderer"] as? [String: Any]
            else { continue }
            renderers.append(ad)
        }
        for slot in (json["adSlots"] as? [[String: Any]]) ?? [] {
            guard let renderer = slot["adSlotRenderer"] as? [String: Any],
                  (renderer["adSlotMetadata"] as? [String: Any])?["triggerEvent"] as? String == "SLOT_TRIGGER_EVENT_BEFORE_CONTENT",
                  let content = (((renderer["fulfillmentContent"] as? [String: Any])?["fulfilledLayout"] as? [String: Any])?[
                      "playerBytesAdLayoutRenderer"] as? [String: Any])?["renderingContent"] as? [String: Any]
            else { continue }
            if let ad = content["instreamVideoAdRenderer"] as? [String: Any] { renderers.append(ad) }
            let layouts = (content["playerBytesSequentialLayoutRenderer"] as? [String: Any])?["sequentialLayouts"] as? [[String: Any]] ?? []
            for layout in layouts {
                if let ad = (((layout["playerBytesAdLayoutRenderer"] as? [String: Any])?["renderingContent"] as? [String: Any])?[
                    "instreamVideoAdRenderer"] as? [String: Any]) {
                    renderers.append(ad)
                }
            }
        }
        return renderers.reduce(0) { total, ad in
            if let skip = ad["skipOffsetMilliseconds"] as? Double { return total + skip / 1000 }
            if let vars = ad["playerVars"] as? String,
               let length = vars.firstMatch(of: #/(?:^|&)length_seconds=(\d+)/#).flatMap({ Double($0.1) }) {
                return total + length
            }
            return total
        }
    }

    private func visitorID(for id: YouTubeVideoID) async throws -> String? {
        if let visitorData, Date().timeIntervalSince(visitorData.fetched) < 6 * 3600 {
            return visitorData.value
        }
        try YouTubeConsent.require()
        var request = URLRequest(url: id.watchURL)
        request.setValue(Self.visionAgent, forHTTPHeaderField: "User-Agent")
        let (data, _) = try await session.data(for: request)
        let html = String(decoding: data, as: UTF8.self)
        guard let match = html.firstMatch(of: #/"VISITOR_DATA":"([^"]+)"/#) else { return nil }
        let value = String(match.1)
        visitorData = (value, Date())
        return value
    }

    // MARK: - Publish date

    /// When a video was published; a live stream on air counts from its
    /// start. Same request and fields as the "yyyy-mm-dd upload dates"
    /// userscript (greasyfork 493024) makes from youtube.com.
    func publishDate(_ id: YouTubeVideoID) async throws -> Date? {
        let json = try await post("player", body: [
            "context": ["client": ["clientName": "WEB", "clientVersion": Self.webClientVersion,
                                   "hl": "en", "gl": "US"]],
            "videoId": id.rawValue,
            "contentCheckOk": true,
            "racyCheckOk": true,
        ], headers: [
            "User-Agent": Self.visionAgent,
            "X-YouTube-Client-Name": "1",
            "X-YouTube-Client-Version": Self.webClientVersion,
        ])
        guard let microformat = (json["microformat"] as? [String: Any])?["playerMicroformatRenderer"]
            as? [String: Any] else { return nil }
        let live = microformat["liveBroadcastDetails"] as? [String: Any]
        let stamp = (live?["isLiveNow"] as? Bool == true ? live?["startTimestamp"] as? String : nil)
            ?? microformat["publishDate"] as? String
            ?? microformat["uploadDate"] as? String
        return stamp.flatMap(Self.date(fromStamp:))
    }

    /// "2026-10-08T07:00:19-07:00", or a bare "2026-10-08" as older answers
    /// gave, read as noon UTC so it stays that day almost everywhere.
    static func date(fromStamp stamp: String) -> Date? {
        if let date = try? Date(stamp, strategy: .iso8601) { return date }
        return try? Date(stamp + "T12:00:00Z", strategy: .iso8601)
    }

    // MARK: - Channels

    /// A channel's Videos tab (newest first) with its header.
    func channel(_ id: String) async throws -> YouTubeChannelPage {
        let json = try await browse(["browseId": id, "params": "EgZ2aWRlb3PyBgQKAjoA"])
        var metadata: [String: Any]?
        Self.walk(json) { key, value in
            if key == "channelMetadataRenderer", metadata == nil { metadata = value as? [String: Any] }
        }
        guard let metadata, let title = metadata["title"] as? String else { throw YouTubeInnertubeError.unreadable }
        let handle = (metadata["vanityChannelUrl"] as? String).flatMap { $0.split(separator: "/").last.map(String.init) }
        let avatar = ((metadata["avatar"] as? [String: Any])?["thumbnails"] as? [[String: Any]])?
            .last?["url"] as? String
        // The header's own rows: handle, subscribers, video count.
        var rows: [String] = []
        Self.walk(json["header"] ?? [:]) { key, value in
            guard key == "metadataParts", let parts = value as? [[String: Any]] else { return }
            for part in parts {
                if let content = (part["text"] as? [String: Any])?["content"] as? String { rows.append(content) }
            }
        }
        let subscribers = rows.first { $0.range(of: #"subscribers?$"#, options: [.regularExpression, .caseInsensitive]) != nil }
        let videoCount = rows.first { $0.range(of: #"videos?$"#, options: [.regularExpression, .caseInsensitive]) != nil }
        let channel = YouTubeChannelSummary(
            id: (metadata["externalId"] as? String) ?? id, name: title, handle: handle,
            subscriberText: subscribers, avatarURL: avatar.flatMap(URL.init(string:))
        )
        var sorts: [YouTubeChannelPage.Sort] = []
        Self.walk(json) { key, value in
            guard key == "chipViewModel", let chip = value as? [String: Any], let text = chip["text"] as? String else { return }
            var token: String?
            Self.walk(chip) { key, value in
                if key == "token", token == nil { token = value as? String }
            }
            if let token { sorts.append(.init(title: text, token: token)) }
        }
        let page = Self.channelVideos(in: json, channel: channel)
        return YouTubeChannelPage(
            channel: channel, description: (metadata["description"] as? String)?.nilIfBlank,
            videoCountText: videoCount, sorts: sorts, videos: page.videos, continuation: page.continuation
        )
    }

    /// The next page of a channel's videos, or one of its sorts (a sort chip's token).
    func channelVideos(continuation token: String, channel: YouTubeChannelSummary) async throws -> (videos: [YouTubeVideoSummary], continuation: String?) {
        let json = try await browse(["continuation": token])
        return Self.channelVideos(in: json, channel: channel)
    }

    private static func channelVideos(in json: [String: Any], channel: YouTubeChannelSummary) -> (videos: [YouTubeVideoSummary], continuation: String?) {
        var videos: [YouTubeVideoSummary] = []
        var seen = Set<YouTubeVideoID>()
        var next: String?
        walk(json) { key, value in
            if key == "lockupViewModel", let lockup = value as? [String: Any], var summary = summary(lockup: lockup),
               seen.insert(summary.id).inserted {
                // A channel's own cards carry views and age, never the channel.
                summary.author = summary.author ?? channel.name
                summary.channelID = summary.channelID ?? channel.id
                videos.append(summary)
            } else if key == "videoRenderer" || key == "gridVideoRenderer", let renderer = value as? [String: Any],
                      var summary = summary(renderer), seen.insert(summary.id).inserted {
                summary.author = summary.author ?? channel.name
                summary.channelID = summary.channelID ?? channel.id
                videos.append(summary)
            } else if key == "continuationItemRenderer", next == nil, let renderer = value as? [String: Any] {
                walk(renderer) { key, value in
                    if key == "token", next == nil { next = value as? String }
                }
            }
        }
        return (videos, next)
    }

    /// The channel that made a video, from its player answer.
    func channelSummary(forVideo id: YouTubeVideoID) async throws -> YouTubeChannelSummary? {
        let info = try await player(id)
        guard let channelID = info.channelID else { return nil }
        return YouTubeChannelSummary(id: channelID, name: info.author ?? "Channel")
    }

    private func browse(_ extra: [String: Any]) async throws -> [String: Any] {
        var body = extra
        body["context"] = ["client": ["clientName": "WEB", "clientVersion": Self.webClientVersion, "hl": "en", "gl": "US"]]
        return try await post("browse", body: body, headers: [
            "User-Agent": Self.visionAgent,
            "X-YouTube-Client-Name": "1",
            "X-YouTube-Client-Version": Self.webClientVersion,
        ])
    }

    // MARK: - Search

    func search(_ query: String, continuation: String? = nil) async throws -> YouTubeSearchPage {
        var body: [String: Any] = [
            "context": ["client": ["clientName": "WEB", "clientVersion": Self.webClientVersion,
                                   "hl": "en", "gl": "US"]],
        ]
        if let continuation { body["continuation"] = continuation } else { body["query"] = query }
        let json = try await post("search", body: body, headers: [
            "User-Agent": Self.visionAgent,
            "X-YouTube-Client-Name": "1",
            "X-YouTube-Client-Version": Self.webClientVersion,
        ])
        var results: [YouTubeVideoSummary] = []
        var channels: [YouTubeChannelSummary] = []
        var seen = Set<YouTubeVideoID>()
        var token: String?
        Self.walk(json) { key, value in
            if key == "videoRenderer", let renderer = value as? [String: Any],
               let summary = Self.summary(renderer), seen.insert(summary.id).inserted {
                results.append(summary)
            } else if key == "channelRenderer", continuation == nil, let renderer = value as? [String: Any],
                      let channel = Self.channelSummary(renderer), !channels.contains(where: { $0.id == channel.id }) {
                channels.append(channel)
            } else if key == "continuationCommand", token == nil,
                      let command = value as? [String: Any] {
                token = command["token"] as? String
            }
        }
        return YouTubeSearchPage(results: results, continuation: token, channels: channels)
    }

    /// A `channelRenderer` from search.
    private static func channelSummary(_ r: [String: Any]) -> YouTubeChannelSummary? {
        guard let id = r["channelId"] as? String, id.hasPrefix("UC"), let name = text(r["title"]) else { return nil }
        // Search puts the handle where the subscriber count used to be, and the count in the video-count slot.
        let first = text(r["subscriberCountText"]), second = text(r["videoCountText"])
        let handle = [first, second].compactMap { $0 }.first { $0.hasPrefix("@") }
        let subscribers = [first, second].compactMap { $0 }.first { $0.lowercased().contains("subscriber") }
        var avatar = ((r["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]])?.last?["url"] as? String
        if avatar?.hasPrefix("//") == true { avatar = "https:" + avatar! }
        return YouTubeChannelSummary(id: id, name: name, handle: handle, subscriberText: subscribers,
                                     avatarURL: avatar.flatMap(URL.init(string:)))
    }

    private static func summary(_ r: [String: Any]) -> YouTubeVideoSummary? {
        guard let raw = r["videoId"] as? String, let id = YouTubeVideoID(raw),
              let title = text(r["title"]) else { return nil }
        let length = text(r["lengthText"])
        var summary = YouTubeVideoSummary(
            id: id,
            title: title,
            author: text(r["ownerText"]) ?? text(r["longBylineText"]) ?? text(r["shortBylineText"]),
            lengthText: length,
            lengthSeconds: length.flatMap(seconds(fromClock:)),
            viewCountText: text(r["shortViewCountText"]) ?? text(r["viewCountText"]),
            publishedText: text(r["publishedTimeText"])
        )
        let owner = ((r["ownerText"] ?? r["longBylineText"] ?? r["shortBylineText"]) as? [String: Any])?["runs"] as? [[String: Any]]
        summary.channelID = (owner?.first?["navigationEndpoint"] as? [String: Any]).flatMap {
            ($0["browseEndpoint"] as? [String: Any])?["browseId"] as? String
        }
        return summary
    }

    /// `simpleText` or the joined `runs` of a YouTube text object.
    private static func text(_ value: Any?) -> String? {
        guard let object = value as? [String: Any] else { return nil }
        if let simple = object["simpleText"] as? String { return simple }
        if let runs = object["runs"] as? [[String: Any]] {
            let joined = runs.compactMap { $0["text"] as? String }.joined()
            return joined.isEmpty ? nil : joined
        }
        return nil
    }

    /// "1:02:03" → 3723.
    static func seconds(fromClock clock: String) -> Double? {
        let parts = clock.split(separator: ":").compactMap { Double($0) }
        guard !parts.isEmpty, parts.count <= 3 else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    private static func walk(_ value: Any, _ visit: (String, Any) -> Void) {
        if let object = value as? [String: Any] {
            for (key, child) in object {
                visit(key, child)
                walk(child, visit)
            }
        } else if let array = value as? [Any] {
            for child in array { walk(child, visit) }
        }
    }

    // MARK: - Transport

    private func post(_ endpoint: String, body: [String: Any], headers: [String: String]) async throws -> [String: Any] {
        try YouTubeConsent.require()
        var components = URLComponents(url: Self.base.appendingPathComponent(endpoint), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "prettyPrint", value: "false")]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw YouTubeInnertubeError.badResponse(http.statusCode)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw YouTubeInnertubeError.unreadable
        }
        return json
    }
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

#endif
