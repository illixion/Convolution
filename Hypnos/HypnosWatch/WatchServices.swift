import Foundation

// MARK: - Models

struct WatchPhoto: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let thumbnailURL: URL
    let fullURL: URL
    var rating100: Int?

    var isFavorite: Bool { (rating100 ?? 0) >= 80 }
}

struct WatchVideo: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let thumbnailURL: URL?
    let streamURL: URL
    let duration: Double?
    let sourceLabel: String
}

struct WatchAlbum: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let imageCount: Int
    let coverURL: URL?
}

struct WatchMusicTrack: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let artist: String
    let album: String
    let duration: Double
    let streamURL: URL
    let artworkURL: URL?
}

// MARK: - Stash GraphQL Client

actor WatchStashClient {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func fetchImages(
        baseURL: String,
        apiKey: String,
        favoritesOnly: Bool = false,
        minRating100: Int? = nil,
        galleryId: String? = nil,
        page: Int = 1,
        perPage: Int = 30
    ) async throws -> [WatchPhoto] {
        guard let endpoint = graphqlURL(from: baseURL) else { return [] }
        var imageFilter: [String: Any] = [:]
        let effectiveMinRating = favoritesOnly ? max(minRating100 ?? 80, 80) : minRating100
        if let rating = effectiveMinRating, rating > 0 {
            imageFilter["rating100"] = ["value": rating, "modifier": "GREATER_THAN"]
        }
        if let galleryId, !galleryId.isEmpty {
            imageFilter["galleries"] = ["value": [galleryId], "modifier": "INCLUDES"]
        }

        let query = """
        query FindImages($filter: FindFilterType, $image_filter: ImageFilterType) {
          findImages(filter: $filter, image_filter: $image_filter) {
            images {
              id
              title
              rating100
              paths { thumbnail image }
            }
          }
        }
        """
        let variables: [String: Any] = [
            "filter": ["page": page, "per_page": perPage, "sort": "created_at", "direction": "DESC"],
            "image_filter": imageFilter,
        ]
        let json = try await performGraphQL(endpoint: endpoint, apiKey: apiKey, query: query, variables: variables)
        guard let data = json["data"] as? [String: Any],
              let findImages = data["findImages"] as? [String: Any],
              let images = findImages["images"] as? [[String: Any]] else {
            return []
        }
        return images.compactMap { item in
            guard let id = item["id"] as? String,
                  let paths = item["paths"] as? [String: Any],
                  let thumbStr = paths["thumbnail"] as? String,
                  let fullStr = paths["image"] as? String,
                  let thumbURL = appendAPIKey(to: thumbStr, apiKey: apiKey),
                  let fullURL = appendAPIKey(to: fullStr, apiKey: apiKey) else {
                return nil
            }
            let title = (item["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Photo \(id)"
            let rating = item["rating100"] as? Int
            return WatchPhoto(id: id, title: title, thumbnailURL: thumbURL, fullURL: fullURL, rating100: rating)
        }
    }

    func fetchScenes(baseURL: String, apiKey: String, page: Int = 1, perPage: Int = 20) async throws -> [WatchVideo] {
        guard let endpoint = graphqlURL(from: baseURL) else { return [] }
        let query = """
        query FindScenes($filter: FindFilterType) {
          findScenes(filter: $filter) {
            scenes {
              id
              title
              files { duration }
              paths { screenshot stream }
            }
          }
        }
        """
        let variables: [String: Any] = [
            "filter": ["page": page, "per_page": perPage, "sort": "created_at", "direction": "DESC"]
        ]
        let json = try await performGraphQL(endpoint: endpoint, apiKey: apiKey, query: query, variables: variables)
        guard let data = json["data"] as? [String: Any],
              let findScenes = data["findScenes"] as? [String: Any],
              let scenes = findScenes["scenes"] as? [[String: Any]] else {
            return []
        }
        return scenes.compactMap { item in
            guard let id = item["id"] as? String,
                  let paths = item["paths"] as? [String: Any],
                  let streamStr = paths["stream"] as? String,
                  let streamURL = appendAPIKey(to: streamStr, apiKey: apiKey) else {
                return nil
            }
            let title = (item["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Video \(id)"
            let thumbURL = (paths["screenshot"] as? String).flatMap { appendAPIKey(to: $0, apiKey: apiKey) }
            let files = item["files"] as? [[String: Any]]
            let duration = files?.first?["duration"] as? Double
            return WatchVideo(
                id: "stash-\(id)",
                title: title,
                thumbnailURL: thumbURL,
                streamURL: streamURL,
                duration: duration,
                sourceLabel: "Stash"
            )
        }
    }

    func fetchGalleries(baseURL: String, apiKey: String, page: Int = 1, perPage: Int = 25) async throws -> [WatchAlbum] {
        guard let endpoint = graphqlURL(from: baseURL) else { return [] }
        let query = """
        query FindGalleries($filter: FindFilterType) {
          findGalleries(filter: $filter) {
            galleries {
              id
              title
              image_count
              paths { cover }
            }
          }
        }
        """
        let variables: [String: Any] = [
            "filter": ["page": page, "per_page": perPage, "sort": "updated_at", "direction": "DESC"]
        ]
        let json = try await performGraphQL(endpoint: endpoint, apiKey: apiKey, query: query, variables: variables)
        guard let data = json["data"] as? [String: Any],
              let findGalleries = data["findGalleries"] as? [String: Any],
              let galleries = findGalleries["galleries"] as? [[String: Any]] else {
            return []
        }
        return galleries.compactMap { item in
            guard let id = item["id"] as? String else { return nil }
            let title = (item["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Gallery \(id)"
            let count = item["image_count"] as? Int ?? 0
            let paths = item["paths"] as? [String: Any]
            let coverURL = (paths?["cover"] as? String).flatMap { appendAPIKey(to: $0, apiKey: apiKey) }
            return WatchAlbum(id: id, title: title, imageCount: count, coverURL: coverURL)
        }
    }

    func setImageRating(baseURL: String, apiKey: String, imageId: String, rating100: Int?) async throws {
        guard let endpoint = graphqlURL(from: baseURL) else { return }
        let query = """
        mutation ImageUpdate($input: ImageUpdateInput!) {
          imageUpdate(input: $input) { id rating100 }
        }
        """
        var input: [String: Any] = ["id": imageId]
        if let rating100 { input["rating100"] = rating100 } else { input["rating100"] = NSNull() }
        _ = try await performGraphQL(endpoint: endpoint, apiKey: apiKey, query: query, variables: ["input": input])
    }

    private func graphqlURL(from baseURL: String) -> URL? {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        return URL(string: "\(normalized)/graphql")
    }

    private func appendAPIKey(to urlString: String, apiKey: String) -> URL? {
        guard !apiKey.isEmpty else { return URL(string: urlString) }
        guard var comps = URLComponents(string: urlString) else { return URL(string: urlString) }
        var items = comps.queryItems ?? []
        if !items.contains(where: { $0.name == "apikey" }) {
            items.append(URLQueryItem(name: "apikey", value: apiKey))
            comps.queryItems = items
        }
        return comps.url
    }

    private func performGraphQL(
        endpoint: URL,
        apiKey: String,
        query: String,
        variables: [String: Any]
    ) async throws -> [String: Any] {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            request.setValue(apiKey, forHTTPHeaderField: "ApiKey")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        let (data, _) = try await session.data(for: request)
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}

// MARK: - Jellyfin Client (Music & Video)

actor WatchJellyfinClient {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func fetchMusicTracks(
        baseURL: String,
        accessToken: String,
        userId: String,
        limit: Int = 80
    ) async throws -> [WatchMusicTrack] {
        guard let root = normalizedBaseURL(baseURL), !userId.isEmpty else { return [] }
        var comps = URLComponents(url: root.appendingPathComponent("Users/\(userId)/Items"), resolvingAgainstBaseURL: false)
        comps?.queryItems = [
            URLQueryItem(name: "IncludeItemTypes", value: "Audio"),
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "SortBy", value: "DateCreated"),
            URLQueryItem(name: "SortOrder", value: "Descending"),
            URLQueryItem(name: "Limit", value: "\(limit)"),
            URLQueryItem(name: "Fields", value: "AlbumArtist,Artists,Album"),
        ]
        guard let url = comps?.url else { return [] }
        let items = try await fetchItems(url: url, accessToken: accessToken)
        return items.compactMap { item in
            guard let id = item["Id"] as? String,
                  let name = item["Name"] as? String else { return nil }
            let artist = (item["AlbumArtist"] as? String)
                ?? (item["Artists"] as? [String])?.first
                ?? "Unknown Artist"
            let album = (item["Album"] as? String) ?? ""
            let ticks = (item["RunTimeTicks"] as? Int64) ?? Int64(item["RunTimeTicks"] as? Int ?? 0)
            let duration = Double(ticks) / 10_000_000.0
            guard let streamURL = audioStreamURL(root: root, itemId: id, userId: userId, accessToken: accessToken) else {
                return nil
            }
            let artworkURL = primaryImageURL(root: root, itemId: (item["AlbumId"] as? String) ?? id, maxWidth: 300)
            return WatchMusicTrack(
                id: id,
                title: name,
                artist: artist,
                album: album,
                duration: duration,
                streamURL: streamURL,
                artworkURL: artworkURL
            )
        }
    }

    func fetchVideos(
        baseURL: String,
        accessToken: String,
        userId: String,
        limit: Int = 40
    ) async throws -> [WatchVideo] {
        guard let root = normalizedBaseURL(baseURL), !userId.isEmpty else { return [] }
        var comps = URLComponents(url: root.appendingPathComponent("Users/\(userId)/Items"), resolvingAgainstBaseURL: false)
        comps?.queryItems = [
            URLQueryItem(name: "IncludeItemTypes", value: "Movie,Episode"),
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "SortBy", value: "DateCreated"),
            URLQueryItem(name: "SortOrder", value: "Descending"),
            URLQueryItem(name: "Limit", value: "\(limit)"),
        ]
        guard let url = comps?.url else { return [] }
        let items = try await fetchItems(url: url, accessToken: accessToken)
        return items.compactMap { item in
            guard let id = item["Id"] as? String,
                  let name = item["Name"] as? String,
                  let streamURL = videoStreamURL(root: root, itemId: id, accessToken: accessToken) else {
                return nil
            }
            let ticks = (item["RunTimeTicks"] as? Int64) ?? Int64(item["RunTimeTicks"] as? Int ?? 0)
            let duration = ticks > 0 ? Double(ticks) / 10_000_000.0 : nil
            let thumb = primaryImageURL(root: root, itemId: id, maxWidth: 320)
            return WatchVideo(
                id: "jf-\(id)",
                title: name,
                thumbnailURL: thumb,
                streamURL: streamURL,
                duration: duration,
                sourceLabel: "Jellyfin"
            )
        }
    }

    func audioStreamURL(root: URL, itemId: String, userId: String, accessToken: String) -> URL? {
        var comps = URLComponents(url: root.appendingPathComponent("Audio/\(itemId)/universal"), resolvingAgainstBaseURL: false)
        comps?.queryItems = [
            URLQueryItem(name: "UserId", value: userId),
            URLQueryItem(name: "Container", value: "mp3,aac,m4a,flac"),
            URLQueryItem(name: "AudioCodec", value: "aac"),
            URLQueryItem(name: "TranscodingContainer", value: "ts"),
            URLQueryItem(name: "TranscodingProtocol", value: "hls"),
            URLQueryItem(name: "api_key", value: accessToken),
        ]
        return comps?.url
    }

    func videoStreamURL(root: URL, itemId: String, accessToken: String) -> URL? {
        var comps = URLComponents(url: root.appendingPathComponent("Videos/\(itemId)/master.m3u8"), resolvingAgainstBaseURL: false)
        comps?.queryItems = [
            URLQueryItem(name: "VideoCodec", value: "h264,hevc"),
            URLQueryItem(name: "AudioCodec", value: "aac"),
            URLQueryItem(name: "MaxWidth", value: "720"),
            URLQueryItem(name: "VideoBitrate", value: "1500000"),
            URLQueryItem(name: "api_key", value: accessToken),
        ]
        return comps?.url
    }

    private func primaryImageURL(root: URL, itemId: String, maxWidth: Int) -> URL? {
        var comps = URLComponents(url: root.appendingPathComponent("Items/\(itemId)/Images/Primary"), resolvingAgainstBaseURL: false)
        comps?.queryItems = [URLQueryItem(name: "maxWidth", value: "\(maxWidth)")]
        return comps?.url
    }

    private func normalizedBaseURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed)
    }

    private func fetchItems(url: URL, accessToken: String) async throws -> [[String: Any]] {
        var request = URLRequest(url: url)
        if !accessToken.isEmpty {
            request.setValue("MediaBrowser Token=\"\(accessToken)\"", forHTTPHeaderField: "Authorization")
        }
        let (data, _) = try await session.data(for: request)
        let json = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        return (json["Items"] as? [[String: Any]]) ?? []
    }
}

// MARK: - YouTube Client (Sideload-only)

#if HYPNOS_YOUTUBE
struct WatchYouTubeItem: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let channel: String
    let thumbnailURL: URL?
}

actor WatchYouTubeClient {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    /// Resolves a playable HLS/MP4 stream URL for a YouTube video ID using the
    /// InnerTube iOS player endpoint so `AVKit.VideoPlayer` can play it natively on watchOS.
    func resolveStreamURL(videoId: String) async throws -> URL? {
        guard let endpoint = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false") else {
            return nil
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("com.google.ios.youtube/19.29.1 (iPhone16,2; U; CPU iOS 17_5_1 like Mac OS X;)", forHTTPHeaderField: "User-Agent")
        let body: [String: Any] = [
            "videoId": videoId,
            "context": [
                "client": [
                    "clientName": "IOS",
                    "clientVersion": "19.29.1",
                    "deviceMake": "Apple",
                    "deviceModel": "iPhone16,2",
                    "hl": "en",
                    "gl": "US",
                ]
            ],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await session.data(for: request)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let streamingData = json["streamingData"] as? [String: Any] else {
            return nil
        }
        if let hls = streamingData["hlsManifestUrl"] as? String, let url = URL(string: hls) {
            return url
        }
        if let formats = streamingData["formats"] as? [[String: Any]],
           let firstURL = formats.compactMap({ $0["url"] as? String }).first,
           let url = URL(string: firstURL) {
            return url
        }
        return nil
    }
}
#endif
