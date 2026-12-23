/*
 Hypnos - Library feature: Jellyfin implementation of `MediaServerLibrary`

 Owns every Jellyfin REST call the Library UI needs and the DTO→`LibraryItem`
 mapping (kept out of the shared model file on purpose — see
 `MediaServerLibrary.swift`'s header). Playback routing asks the Atmos
 Objects plugin (`JellyfinPlugin/`, `GET /AtmosObjects/{id}`) whether an item
 has object audio; movies/episodes without it fall back to Jellyfin's own
 streaming, direct-play when `NativeVideoDecodeProbe` says AVFoundation can
 decode the source natively, else the HLS transcode.
 */

import DebugTrace
import Foundation
import RAVEUI
import os
import VergenceApple

enum JellyfinLibraryError: Error, LocalizedError {
    case notConfigured
    case http(path: String, status: Int)
    case noSuchUser

    var errorDescription: String? {
        switch self {
        case .notConfigured: return String(localized: "Set the Jellyfin server URL and sign in first.", comment: "Jellyfin error")
        case .http(_, 401):
            return String(localized: "Jellyfin didn't accept the saved sign-in. Sign out and back in under Settings → Jellyfin.", comment: "Jellyfin error")
        case .http(let path, let status): return "\(path): HTTP \(status)"
        case .noSuchUser: return String(localized: "There is no Jellyfin user to report progress for.", comment: "Jellyfin error")
        }
    }
}

// MARK: - DTOs (Jellyfin's own wire shape; never exposed outside this file)

/// Jellyfin writes dates with seven fractional digits
/// ("2026-10-07T09:59:52.0404237Z"), more than `ISO8601DateFormatter`
/// accepts, so the fraction is dropped before parsing. Whole seconds are
/// plenty for ordering by when something was watched.
enum JellyfinDate {
    nonisolated(unsafe) private static let formatter = ISO8601DateFormatter()

    static func parse(_ string: String) -> Date? {
        var trimmed = string
        if let dot = trimmed.firstIndex(of: ".") {
            let zone = trimmed[dot...].firstIndex { $0 == "Z" || $0 == "+" || $0 == "-" }
            trimmed = String(trimmed[..<dot]) + (zone.map { String(trimmed[$0...]) } ?? "Z")
        } else if !trimmed.hasSuffix("Z"), !trimmed.dropFirst(19).contains(where: { $0 == "+" || $0 == "-" }) {
            trimmed += "Z"
        }
        return formatter.date(from: trimmed)
    }
}

private struct JFUserData: Decodable {
    let Played: Bool?
    let IsFavorite: Bool?
    let PlaybackPositionTicks: Int64?
    let PlayedPercentage: Double?
    let LastPlayedDate: String?
}

/// One resolution of an item's trickplay images (`Trickplay[mediaSourceId][width]`).
private struct JFTrickplayInfo: Decodable {
    let Width: Int?
    let Height: Int?
    let TileWidth: Int?     // frames across one sheet
    let TileHeight: Int?    // frames down one sheet
    let ThumbnailCount: Int?
    let Interval: Int?      // milliseconds between frames
}

private struct JFChapter: Decodable {
    let Name: String?
    let StartPositionTicks: Int64?
}

/// `GET /MediaSegments/{id}` (Jellyfin 10.10+).
private struct JFMediaSegments: Decodable {
    struct Segment: Decodable {
        let `Type`: String?
        let StartTicks: Int64?
        let EndTicks: Int64?
    }
    let Items: [Segment]?
}

private struct JFImageTags: Decodable {
    let Primary: String?
    let Logo: String?
    let Thumb: String?
}

private struct JFItem: Decodable {
    let Id: String
    let Name: String?
    let SortName: String?
    let Overview: String?
    let ProductionYear: Int?
    let RunTimeTicks: Int64?
    let Genres: [String]?
    let CommunityRating: Double?
    let OfficialRating: String?
    let `Type`: String?
    let ImageTags: JFImageTags?
    let BackdropImageTags: [String]?
    let UserData: JFUserData?
    let SeriesId: String?
    let SeriesName: String?
    let SeasonId: String?
    let ParentIndexNumber: Int?  // season number, on an episode
    let IndexNumber: Int?        // episode/season number
    let ItemIds: [String]?       // BoxSet members, when queried with Fields=ItemIds
    let Video3DFormat: String?   // HalfSideBySide etc.; returned without asking
    let VideoType: String?       // VideoFile, Iso, BluRay (a folder), Dvd; returned without asking
    let IsoType: String?         // BluRay or Dvd, for an Iso
    let CanDownload: Bool?       // on list endpoints only with Fields=CanDownload
    // Artwork an episode/season inherits from its series.
    let ParentBackdropItemId: String?
    let ParentBackdropImageTags: [String]?
    let ParentLogoItemId: String?
    let ParentLogoImageTag: String?
    let ParentThumbItemId: String?
    let ParentThumbImageTag: String?
    /// Only on the single-item endpoint (or with Fields=Chapters).
    let Chapters: [JFChapter]?
    /// Scrub-preview sheets by media source id, then by width. Only on the single-item endpoint.
    let Trickplay: [String: [String: JFTrickplayInfo]]?

    var kind: LibraryItemKind {
        switch `Type` {
        case "Movie": return .movie
        // Jellyfin's Home Videos library exposes individual files as Video,
        // rather than Movie. They are still directly playable media items.
        case "Video": return .movie
        case "Series": return .series
        case "Season": return .season
        case "Episode": return .episode
        case "BoxSet": return .collection
        default: return .unknown
        }
    }
}

private struct JFPage: Decodable {
    let Items: [JFItem]
}

private extension LibraryItem {
    init(_ dto: JFItem) {
        self.init(id: dto.Id, kind: dto.kind, title: dto.Name ?? "")
        sortTitle = dto.SortName
        overview = dto.Overview
        year = dto.ProductionYear
        runtimeSeconds = dto.RunTimeTicks.map { Double($0) / 10_000_000 }
        genres = dto.Genres ?? []
        communityRating = dto.CommunityRating
        officialRating = dto.OfficialRating
        seriesId = dto.SeriesId
        seriesName = dto.SeriesName
        seasonId = dto.kind == .episode ? dto.SeasonId : nil
        seasonNumber = dto.kind == .episode ? dto.ParentIndexNumber : (dto.kind == .season ? dto.IndexNumber : nil)
        episodeNumber = dto.kind == .episode ? dto.IndexNumber : nil
        childItemIds = dto.ItemIds ?? []
        stereoFormat = StereoscopicFormat(jellyfin: dto.Video3DFormat)
        isBlurayDisc = dto.VideoType == "BluRay" || (dto.VideoType == "Iso" && dto.IsoType == "BluRay")
        canDownload = dto.CanDownload

        var images: [LibraryImageRef] = []
        if let tag = dto.ImageTags?.Primary {
            images.append(LibraryImageRef(kind: .primary, blurhash: nil, tag: tag))
        }
        if let tag = dto.ImageTags?.Logo {
            images.append(LibraryImageRef(kind: .logo, blurhash: nil, tag: tag))
        }
        if let tag = dto.ImageTags?.Thumb {
            images.append(LibraryImageRef(kind: .thumb, blurhash: nil, tag: tag))
        }
        if let tag = dto.BackdropImageTags?.first {
            images.append(LibraryImageRef(kind: .backdrop, blurhash: nil, tag: tag))
        }
        // Inherited art goes after the item's own, so `image(_:)` (first
        // match) prefers the item's.
        if let owner = dto.ParentBackdropItemId, let tag = dto.ParentBackdropImageTags?.first {
            images.append(LibraryImageRef(kind: .backdrop, blurhash: nil, tag: tag, ownerId: owner))
        }
        if let owner = dto.ParentLogoItemId, let tag = dto.ParentLogoImageTag {
            images.append(LibraryImageRef(kind: .logo, blurhash: nil, tag: tag, ownerId: owner))
        }
        if let owner = dto.ParentThumbItemId, let tag = dto.ParentThumbImageTag {
            images.append(LibraryImageRef(kind: .thumb, blurhash: nil, tag: tag, ownerId: owner))
        }
        self.images = images

        userData = LibraryUserData(
            isPlayed: dto.UserData?.Played ?? false,
            isFavorite: dto.UserData?.IsFavorite ?? false,
            playbackPositionTicks: dto.UserData?.PlaybackPositionTicks,
            playedPercentage: dto.UserData?.PlayedPercentage,
            lastPlayedDate: dto.UserData?.LastPlayedDate.flatMap(JellyfinDate.parse)
        )
    }
}

/// The parts of `GET /Items/{id}/PlaybackInfo` that shape a stream request.
private struct JFSession: Decodable {
    struct Item: Decodable { let Id: String? }
    struct Transcoding: Decodable {
        let AudioCodec: String?
        let VideoCodec: String?
        let Container: String?
        let IsVideoDirect: Bool?
        let IsAudioDirect: Bool?
        let Bitrate: Int?
        let Width: Int?
        let Height: Int?
        let AudioChannels: Int?
        let HardwareAccelerationType: String?
        let TranscodeReasons: [String]?
    }
    struct PlayState: Decodable { let PositionTicks: Int64?; let IsPaused: Bool? }
    let DeviceId: String?
    let DeviceName: String?
    let UserId: String?
    let LastActivityDate: String?
    let PlayState: PlayState?
    let NowPlayingItem: Item?
    let TranscodingInfo: Transcoding?
}

private struct JFPlaybackInfo: Decodable {
    struct MediaSource: Decodable {
        struct Stream: Decodable {
            let `Type`: String?
            let Codec: String?
            let Width: Int?
            let Height: Int?
            let RealFrameRate: Double?
            let AverageFrameRate: Double?
            let Index: Int?
            let Language: String?
            let Title: String?
            let IsDefault: Bool?
            let IsForced: Bool?
            let IsHearingImpaired: Bool?
            let IsTextSubtitleStream: Bool?
            let IsExternal: Bool?
            let Channels: Int?
            let DisplayTitle: String?
            /// SDR, HDR10, HDR10Plus, HLG, DOVI, DOVIWithHDR10, … (10.9+).
            let VideoRangeType: String?
            let DvProfile: Int?
            let DvBlSignalCompatibilityId: Int?
            /// "Main 10", "High".
            let Profile: String?
            let BitDepth: Int?
            let BitRate: Int?
            let SampleRate: Int?
            /// "DolbyAtmos", "DTSX" or "None" (10.9+).
            let AudioSpatialFormat: String?
        }
        let Id: String?
        /// "mkv", or ffprobe's list for the MP4 family ("mov,mp4,m4a,3gp,3g2,mj2").
        let Container: String?
        let Size: Int64?
        /// Total bitrate in bits per second.
        let Bitrate: Int?
        let MediaStreams: [Stream]?
        /// HalfSideBySide, FullSideBySide, HalfTopAndBottom, FullTopAndBottom
        /// or MVC, from the file name (`Movie.3D.HSBS.mkv`) or its metadata.
        let Video3DFormat: String?
        /// The audio stream the server would play for this user.
        let DefaultAudioStreamIndex: Int?

        /// The file's audio, as the sound rules read it (`LibraryAudioPlanner`).
        var audioStreams: [LibraryAudioStream] {
            (MediaStreams ?? []).compactMap { stream in
                guard stream.Type == "Audio", let index = stream.Index, let codec = stream.Codec else { return nil }
                return LibraryAudioStream(
                    index: index, codec: codec, profile: stream.Profile, channels: stream.Channels ?? 2,
                    language: stream.Language ?? "", name: stream.Title ?? "",
                    isDefault: DefaultAudioStreamIndex.map { $0 == index } ?? stream.IsDefault ?? false,
                    isExternal: stream.IsExternal ?? false, spatialFormat: stream.AudioSpatialFormat,
                    bitrate: stream.BitRate, sampleRate: stream.SampleRate, bitDepth: stream.BitDepth)
            }
        }
    }
    let MediaSources: [MediaSource]?
    let PlaySessionId: String?
}

/// Jellyfin's per-item Atmos Objects plugin state (`GET /AtmosObjects/{id}`).
/// See `JellyfinPlugin/README.md`.
private struct AtmosItemState: Decodable {
    let state: String  // none | partial | preparing | ready | unsupported | failed
}

/// Just enough of the Atmos Scene response to prove it decoded — used only
/// to force a real has-objects probe (see `hasAtmosObjects`), never read.
private struct AtmosSceneProbe: Decodable {
    let sampleRate: Int
}

/// The plugin's video index (`AtmosObjects/{id}/Video`), decoded only to
/// see that there is one.
private struct AtmosVideoIndexProbe: Decodable {
    let segmentStarts: [Double]
}

/// `MediaServerLibrary` backed by a Jellyfin server. Holds no UI state of
/// its own — `server`/auth live in `FilmSession`/`JellyfinAuth`, which the
/// app constructs this from.
///
/// An actor: `home()`/`item(id:)`/progress reporting etc. all hit the
/// network and mutate `cachedUserId`/`playSessions`, so this needs the same
/// safe-mutable-state story every other network service in the app gets
/// from being an actor (`StashAPIClient`, `ImageLoader`). `imageURL` stays
/// synchronous (the protocol requires it — building a URL from data already
/// in hand shouldn't need an await), which is why `baseURL`/
/// `authHeaderToken`/`fixedUserId` are `nonisolated let`: immutable, so
/// they're safe to read from a nonisolated context with no hop.
actor JellyfinLibrary: MediaServerLibrary {
    nonisolated let baseURL: URL
    /// Either a signed-in user's access token, or a plain API key (in which
    /// case `resolveUserId` picks a user to report progress/state as).
    private nonisolated let authHeaderToken: String
    private var cachedUserId: String?
    private nonisolated let fixedUserId: String?
    /// True when signed in as a user. Playlist and rating changes belong to a user, and Jellyfin refuses
    /// them (HTTP 400) on a bare API key.
    nonisolated var hasUserSession: Bool { fixedUserId != nil }

    /// - Parameters:
    ///   - baseURL: the Jellyfin server address.
    ///   - accessToken: a signed-in session's access token, or a plain API key.
    ///   - userId: the signed-in user's id, when known (username/password
    ///     sign-in already has one); nil for API-key mode, where the first
    ///     call resolves one via `/Users`.
    init(baseURL: URL, accessToken: String, userId: String?) {
        self.baseURL = baseURL
        self.authHeaderToken = accessToken
        self.fixedUserId = userId
        self.cachedUserId = userId
    }

    // MARK: - Music

    /// Shares Library authentication, user resolution and HTTP status handling.
    /// All DTO decoding stays on this actor, away from SwiftUI's main actor.
    func musicPage(_ request: MusicRequest, start: Int, limit: Int = 60) async throws -> JellyfinMusicPage {
        let userID = try await resolveUserId()
        // The Columns browser's Artist pane: the artists who have an album in this genre. Jellyfin's artist
        // endpoint can't filter by genre (an artist carries none of its own), so they come from the albums.
        if request.section == .artists, let genreID = request.genreID, request.search.isEmpty, !request.playbackSongs {
            let page: JellyfinMusicPage = try await get("Users/\(userID)/Items", query: [
                .init(name: "UserId", value: userID), .init(name: "Recursive", value: "true"),
                .init(name: "IncludeItemTypes", value: "MusicAlbum"), .init(name: "GenreIds", value: genreID),
                .init(name: "Fields", value: "AlbumArtists"), .init(name: "Limit", value: "2000"),
            ])
            var seen = Set<String>()
            var artists: [JellyfinMusicItem] = []
            for album in page.Items {
                guard let ref = album.AlbumArtists?.first, let id = ref.Id, seen.insert(id).inserted,
                      let artist = JellyfinMusicItem.reference(id: id, name: ref.Name, type: "MusicArtist") else { continue }
                artists.append(artist)
            }
            let direction: ComparisonResult = request.isDescending ? .orderedDescending : .orderedAscending
            let ordered = artists.sorted { $0.Name.localizedStandardCompare($1.Name) == direction }
            return JellyfinMusicPage(Items: Array(ordered.dropFirst(start).prefix(limit)), TotalRecordCount: ordered.count)
        }
        var path = "Users/\(userID)/Items"
        var query: [URLQueryItem] = [
            .init(name: "UserId", value: userID),
            .init(name: "StartIndex", value: String(start)),
            .init(name: "Limit", value: String(limit)),
            .init(name: "EnableTotalRecordCount", value: "true"),
            .init(name: "Recursive", value: "true"),
        ]
        let searching = !request.search.isEmpty
        var type = searching ? "Audio,MusicAlbum,MusicArtist" : "MusicAlbum"
        var sort = request.section == .recent && !searching ? "DateCreated" : "SortName"
        var order = request.section == .recent && !searching ? "Descending" : "Ascending"
        if searching { query.append(.init(name: "SearchTerm", value: request.search)) }
        else if let playlistID = request.playlistID {
            path = "Playlists/\(playlistID)/Items"
            type = "Audio"
            sort = "" // Preserve the server's playlist order.
        } else if let albumID = request.albumID {
            type = "Audio"
            query.append(.init(name: "ParentId", value: albumID))
            sort = "ParentIndexNumber,IndexNumber,SortName"
            order = "Ascending"
        } else if let artistID = request.artistID {
            query.append(.init(name: "ArtistIds", value: artistID))
            if request.section == .songs { type = "Audio"; sort = "Album,ParentIndexNumber,IndexNumber,SortName" }
        } else if let genreID = request.genreID {
            query.append(.init(name: "GenreIds", value: genreID))
            if request.section == .songs { type = "Audio"; sort = "Album,ParentIndexNumber,IndexNumber,SortName" }
        } else {
            switch request.section {
            case .songs: type = "Audio"; sort = "Name"
            case .artists: path = "Artists/AlbumArtists"; type = "MusicArtist"
            case .genres: path = "MusicGenres"; type = "MusicGenre"
            case .playlists:
                type = "Playlist"
                // A film or photo playlist is not music.
                query.append(.init(name: "MediaTypes", value: "Audio"))
            case .favorites:
                type = "Audio"; sort = "Name"
                query.append(.init(name: "Filters", value: "IsFavorite"))
            case .recentlyPlayed:
                type = "Audio"; sort = "DatePlayed"; order = "Descending"
                query.append(.init(name: "Filters", value: "IsPlayed"))
            case .mostPlayed:
                type = "Audio"; sort = "PlayCount,DatePlayed"; order = "Descending"
                query.append(.init(name: "Filters", value: "IsPlayed"))
            case .recent, .albums: break
            }
        }
        // Every screen has an order in force (see `MusicRequest.effectiveSort`). A playlist's own order is the
        // server's and the rest of its orders are applied after loading (`MusicRequest.sorted`).
        if !searching, !request.playbackSongs, request.playlistID == nil, let effective = request.effectiveSort {
            if effective != .listOrder { sort = effective.server(songs: type == "Audio").keys }
            order = request.isDescending ? "Descending" : "Ascending"
        }
        if path != "Artists/AlbumArtists" && path != "MusicGenres" { query.append(.init(name: "IncludeItemTypes", value: type)) }
        if !sort.isEmpty {
            query.append(.init(name: "SortBy", value: sort))
            query.append(.init(name: "SortOrder", value: order))
        }
        if request.playbackSongs {
            query.removeAll { $0.name == "IncludeItemTypes" }
            query.append(.init(name: "IncludeItemTypes", value: "Audio"))
            // Playback starts from the item catalog even when browsing artists
            // or playlists. Artist/album/search restrictions above remain intact.
            path = request.playlistID.map { "Playlists/\($0)/Items" } ?? "Users/\(userID)/Items"
            query.removeAll { $0.name == "MediaTypes" }
        }
        if request.randomOrder {
            query.removeAll { $0.name == "SortBy" || $0.name == "SortOrder" }
            query.append(.init(name: "SortBy", value: "Random"))
            query.append(.init(name: "SortOrder", value: "Ascending"))
        }
        // Genres, and the audio stream behind a lossless badge, for what the screens show.
        let songs = query.contains { $0.name == "IncludeItemTypes" && $0.value?.contains("Audio") == true }
        query.append(.init(name: "Fields", value: songs ? "DateCreated,ChildCount,Genres,MediaStreams" : "DateCreated,ChildCount,Genres"))
        return try await get(path, query: query)
    }

    // MARK: - Home

    func home() async throws -> LibraryHome {
        do {
            var home = try await onlineHome()
            LibraryConnectivity.reachable()
            if let shelf = LibraryOfflineCatalog.downloadsShelf() {
                // After Up Next, which stays first.
                let index = home.shelves.first?.id == "up-next" ? 1 : 0
                home.shelves.insert(shelf, at: index)
            }
            return home
        } catch where Self.isUnreachable(error) {
            LibraryConnectivity.unreachable()
            guard let home = LibraryOfflineCatalog.home() else { throw error }
            return home
        }
    }

    private func onlineHome() async throws -> LibraryHome {
        let userId = try await resolveUserId()
        async let resume = fetchItems(path: "Users/\(userId)/Items/Resume", query: [
            .init(name: "MediaTypes", value: "Video"),
            .init(name: "Recursive", value: "true"),
            .init(name: "Limit", value: "16"),
        ])
        async let nextUp = fetchItems(path: "Shows/NextUp", query: [
            .init(name: "userId", value: userId),
            .init(name: "Limit", value: "20"),
        ])
        // When each show was last watched, to order Up Next by it: NextUp's
        // own episodes are unwatched, so they carry no date of their own.
        async let watchedEpisodes = fetchItems(path: "Users/\(userId)/Items", query: [
            .init(name: "IncludeItemTypes", value: "Episode"),
            .init(name: "Recursive", value: "true"),
            .init(name: "Filters", value: "IsPlayed"),
            .init(name: "SortBy", value: "DatePlayed"),
            .init(name: "SortOrder", value: "Descending"),
            .init(name: "Limit", value: "60"),
        ])
        async let latestEpisodes = fetchLatestItems(userId: userId, query: [
            .init(name: "IncludeItemTypes", value: "Episode"),
            .init(name: "GroupItems", value: "false"),
            .init(name: "Limit", value: "40"),
        ])
        async let recentMovies = fetchLatestItems(userId: userId, query: [
            .init(name: "IncludeItemTypes", value: "Movie"),
            .init(name: "Limit", value: "16"),
        ])
        async let recentShows = fetchLatestItems(userId: userId, query: [
            .init(name: "IncludeItemTypes", value: "Series"),
            .init(name: "Limit", value: "16"),
        ])
        async let collections = fetchItems(path: "Users/\(userId)/Items", query: [
            .init(name: "IncludeItemTypes", value: "BoxSet"),
            .init(name: "Recursive", value: "true"),
            .init(name: "Limit", value: "16"),
        ])

        var shelves: [LibraryShelf] = []
        let resumeItems = try await resume
        let nextUpItems = try await nextUp
        let watched = (try? await watchedEpisodes) ?? []
        let upNext = Self.upNext(resume: resumeItems, nextUp: nextUpItems, watchedEpisodes: watched)
        if !upNext.isEmpty {
            shelves.append(LibraryShelf(id: "up-next", title: String(localized: "Up Next", comment: "Library shelf title"), items: upNext, style: .landscape))
        }
        // New episodes of the shows this user watches, past where they are
        // in each (an unwatched episode before their place isn't news).
        let followed = Set((watched + resumeItems).compactMap(\.seriesId))
        var frontier: [String: (Int, Int)] = [:]
        for item in upNext {
            if let seriesId = item.seriesId, let season = item.seasonNumber, let number = item.episodeNumber {
                frontier[seriesId] = (season, number)
            }
        }
        let newEpisodes = ((try? await latestEpisodes) ?? []).filter { episode in
            guard let seriesId = episode.seriesId, followed.contains(seriesId), !episode.userData.isPlayed else { return false }
            guard let place = frontier[seriesId] else { return true }
            guard let season = episode.seasonNumber, let number = episode.episodeNumber else { return false }
            return (season, number) > place
        }
        if !newEpisodes.isEmpty {
            shelves.append(LibraryShelf(id: "new-episodes", title: String(localized: "New Episodes", comment: "Library shelf title"), items: newEpisodes, style: .landscape))
        }
        let recentMovieItems = try await recentMovies
        if !recentMovieItems.isEmpty {
            shelves.append(LibraryShelf(id: "recent-movies", title: String(localized: "Recently Added Movies", comment: "Library shelf title"), items: recentMovieItems))
        }
        let recentShowItems = try await recentShows
        if !recentShowItems.isEmpty {
            shelves.append(LibraryShelf(id: "recent-shows", title: String(localized: "Recently Added Shows", comment: "Library shelf title"), items: recentShowItems))
        }
        let collectionItems = try await collections
        if !collectionItems.isEmpty {
            shelves.append(LibraryShelf(id: "collections", title: "Collections", items: collectionItems))
        }

        // Featured picks for the hero: recently added movies and shows,
        // alternating, keeping only those with backdrop art (the hero is
        // full-bleed, and a flat placeholder there looks broken). A library
        // with no backdrops at all still features its newest item.
        var interleaved: [LibraryItem] = []
        for index in 0..<max(recentMovieItems.count, recentShowItems.count) {
            if index < recentMovieItems.count { interleaved.append(recentMovieItems[index]) }
            if index < recentShowItems.count { interleaved.append(recentShowItems[index]) }
        }
        var featured = Array(interleaved.filter { $0.image(.backdrop) != nil }.prefix(6))
        if featured.isEmpty, let first = interleaved.first ?? nextUpItems.first {
            featured = [first]
        }

        return LibraryHome(featured: featured, shelves: shelves)
    }

    /// One "Up Next" row, as in the Apple TV app: films and episodes in
    /// progress plus each show's next episode, most recently watched first,
    /// one entry per show.
    ///
    /// Jellyfin's NextUp also returns an episode that is already in
    /// progress, so the two lists overlap by id. A show can also have both a
    /// half-watched episode and a different next one (the user moved on
    /// without finishing): whichever was watched later wins, the paused
    /// episode on a tie, since that is the one the user left.
    static func upNext(resume: [LibraryItem], nextUp: [LibraryItem], watchedEpisodes: [LibraryItem]) -> [LibraryItem] {
        let entries = { (items: [LibraryItem], isResume: Bool) in
            items.map { LibraryUpNextEntry(id: $0.id, seriesID: $0.seriesId,
                                           lastPlayedAt: $0.userData.lastPlayedDate,
                                           isResume: isResume) }
        }
        let byID = Dictionary((resume + nextUp).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return LibraryUpNextOrdering.orderedIDs(resume: entries(resume, true), nextUp: entries(nextUp, false),
                                                watchedEpisodes: entries(watchedEpisodes, false)).compactMap { byID[$0] }
    }

    // MARK: - Detail

    func item(id: String) async throws -> LibraryItem {
        do {
            let userId = try await resolveUserId()
            let dto: JFItem = try await get("Users/\(userId)/Items/\(id)")
            return LibraryOfflineCatalog.merge(LibraryItem(dto))
        } catch where Self.isUnreachable(error) {
            guard let item = LibraryOfflineCatalog.item(id: id) else { throw error }
            return item
        }
    }

    func seasons(seriesId: String) async throws -> [LibraryItem] {
        do {
            let userId = try await resolveUserId()
            return try await fetchItems(path: "Shows/\(seriesId)/Seasons", query: [.init(name: "userId", value: userId)])
        } catch where Self.isUnreachable(error) {
            let seasons = LibraryOfflineCatalog.seasons(seriesId: seriesId)
            if seasons.isEmpty { throw error }
            return seasons
        }
    }

    func episodes(seasonId: String) async throws -> [LibraryItem] {
        do {
            return try await onlineEpisodes(seasonId: seasonId)
        } catch where Self.isUnreachable(error) {
            let episodes = LibraryOfflineCatalog.episodes(seasonId: seasonId)
            if episodes.isEmpty { throw error }
            return episodes
        }
    }

    private func onlineEpisodes(seasonId: String) async throws -> [LibraryItem] {
        let season = try await item(id: seasonId)
        guard let seriesId = season.seriesId else { return [] }
        let userId = try await resolveUserId()
        return try await fetchItems(path: "Shows/\(seriesId)/Episodes", query: [
            .init(name: "userId", value: userId),
            .init(name: "seasonId", value: seasonId),
        ]).map(LibraryOfflineCatalog.merge)
    }

    func nextUp(seriesId: String) async throws -> LibraryItem? {
        do {
            return try await onlineNextUp(seriesId: seriesId)
        } catch where Self.isUnreachable(error) {
            guard let episode = LibraryOfflineCatalog.nextUp(seriesId: seriesId) else { throw error }
            return episode
        }
    }

    private func onlineNextUp(seriesId: String) async throws -> LibraryItem? {
        let userId = try await resolveUserId()
        // Resume first: Shows/NextUp skips an episode that is only partly
        // watched once a later one has been started.
        let resumable = try await fetchItems(path: "Users/\(userId)/Items/Resume", query: [
            .init(name: "ParentId", value: seriesId),
            .init(name: "Recursive", value: "true"),
            .init(name: "Limit", value: "1"),
        ])
        if let episode = resumable.first { return episode }
        // Jellyfin's NextUp already falls back to the first episode for a
        // series nobody has started (disableFirstEpisode defaults to false).
        let next = try await fetchItems(path: "Shows/NextUp", query: [
            .init(name: "userId", value: userId),
            .init(name: "seriesId", value: seriesId),
            .init(name: "Limit", value: "1"),
        ])
        if let episode = next.first { return episode }
        // Every episode watched: start the series over.
        return try await fetchItems(path: "Shows/\(seriesId)/Episodes", query: [
            .init(name: "userId", value: userId),
            .init(name: "Limit", value: "1"),
        ]).first
    }

    func episode(after episode: LibraryItem) async throws -> LibraryItem? {
        guard episode.kind == .episode, let seriesId = episode.seriesId else { return nil }
        let run: [LibraryItem]
        do {
            run = try await onlineEpisodeRun(seriesId: seriesId, from: episode.id)
        } catch where Self.isUnreachable(error) {
            return LibraryOfflineCatalog.episode(after: episode)
        }
        guard run.first?.id == episode.id, run.count > 1 else { return nil }
        return LibraryOfflineCatalog.merge(run[1])
    }

    private func onlineEpisodeRun(seriesId: String, from episodeId: String) async throws -> [LibraryItem] {
        let userId = try await resolveUserId()
        // startItemId lists from this episode onward, across seasons.
        return try await fetchItems(path: "Shows/\(seriesId)/Episodes", query: [
            .init(name: "userId", value: userId),
            .init(name: "startItemId", value: episodeId),
            .init(name: "Limit", value: "2"),
        ])
    }

    func similar(itemId: String) async throws -> [LibraryItem] {
        if LibraryConnectivity.seemsOffline { return [] }
        let userId = try await resolveUserId()
        return try await fetchItems(path: "Items/\(itemId)/Similar", query: [
            .init(name: "userId", value: userId),
            .init(name: "Limit", value: "12"),
        ])
    }

    func search(_ term: String, kind: LibraryItemKind?, genre: String?) async throws -> [LibraryItem] {
        guard !term.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        let userId = try await resolveUserId()
        var query: [URLQueryItem] = [
            .init(name: "searchTerm", value: term),
            .init(name: "IncludeItemTypes", value: Self.browseTypes(kind)),
            .init(name: "Recursive", value: "true"),
            .init(name: "Limit", value: "50"),
        ]
        if let genre { query.append(.init(name: "Genres", value: genre)) }
        return try await fetchItems(path: "Users/\(userId)/Items", query: query)
    }

    private static func browseTypes(_ kind: LibraryItemKind?) -> String {
        switch kind {
        case .movie: "Movie"
        case .series: "Series"
        default: "Movie,Series"
        }
    }

    func browse(kind: LibraryItemKind?, genre: String?, sort: LibraryBrowseSort,
                startIndex: Int, limit: Int) async throws -> [LibraryItem] {
        let userId = try await resolveUserId()
        var query: [URLQueryItem] = [
            .init(name: "IncludeItemTypes", value: Self.browseTypes(kind)),
            .init(name: "Recursive", value: "true"),
            .init(name: "SortBy", value: sort.jellyfinSortBy),
            .init(name: "SortOrder", value: sort.descending ? "Descending" : "Ascending"),
            .init(name: "StartIndex", value: String(startIndex)),
            .init(name: "Limit", value: String(limit)),
        ]
        if let genre { query.append(.init(name: "Genres", value: genre)) }
        return try await fetchItems(path: "Users/\(userId)/Items", query: query)
    }

    /// The genres the library's movies and/or shows are filed under, A to Z.
    func browseGenres(kind: LibraryItemKind?) async throws -> [String] {
        let userId = try await resolveUserId()
        let page: JFPage = try await get("Genres", query: [
            .init(name: "userId", value: userId),
            .init(name: "IncludeItemTypes", value: Self.browseTypes(kind)),
            .init(name: "Recursive", value: "true"),
            .init(name: "SortBy", value: "SortName"),
        ])
        return page.Items.compactMap(\.Name).filter { !$0.isEmpty }
    }

    /// Where each letter starts in the library in title order: one light call
    /// (names only, no artwork, no user data) for every title that matches.
    func browseLetterIndex(kind: LibraryItemKind?, genre: String?) async throws -> LibraryLetterIndex {
        let userId = try await resolveUserId()
        var query: [URLQueryItem] = [
            .init(name: "IncludeItemTypes", value: Self.browseTypes(kind)),
            .init(name: "Recursive", value: "true"),
            .init(name: "SortBy", value: LibraryBrowseSort.title.jellyfinSortBy),
            .init(name: "SortOrder", value: "Ascending"),
            .init(name: "Fields", value: "SortName"),
            .init(name: "EnableImages", value: "false"),
            .init(name: "EnableUserData", value: "false"),
            .init(name: "ImageTypeLimit", value: "0"),
        ]
        if let genre { query.append(.init(name: "Genres", value: genre)) }
        let page: JFPage = try await get("Users/\(userId)/Items", query: query)
        return LibraryLetterIndex(sortKeys: page.Items.map {
            LibraryTitleIndex.sortKey(title: $0.Name ?? "", sortTitle: $0.SortName)
        })
    }

    // MARK: - Images

    nonisolated func imageURL(item: LibraryItem, kind: LibraryImageKind, size: LibraryImageSize) -> URL? {
        guard let ref = item.image(kind) else { return nil }
        // Downloaded art is used whenever there is some: it is there offline,
        // and it opens without a round trip.
        if let local = LibraryOfflineStore.shared.artworkURL(ownerId: ref.ownerId ?? item.id, kind: kind) {
            return local
        }
        let jellyfinType: String
        switch kind {
        case .primary: jellyfinType = "Primary"
        case .backdrop: jellyfinType = "Backdrop"
        case .logo: jellyfinType = "Logo"
        case .thumb: jellyfinType = "Thumb"
        }
        var url = baseURL.appending(path: "Items/\(ref.ownerId ?? item.id)/Images/\(jellyfinType)")
        var query: [URLQueryItem] = []
        if let maxWidth = size.maxWidth { query.append(.init(name: "maxWidth", value: String(maxWidth))) }
        if let maxHeight = size.maxHeight { query.append(.init(name: "fillHeight", value: String(maxHeight))) }
        if let quality = size.quality { query.append(.init(name: "quality", value: String(quality))) }
        if let tag = ref.tag { query.append(.init(name: "tag", value: tag)) }
        url.append(queryItems: query)
        return url
    }

    // MARK: - Playback routing

    /// Whether the Atmos Objects plugin can serve object audio for `itemId`.
    ///
    /// `GET /AtmosObjects/{id}`'s state stays `"none"` until something has
    /// actually asked the plugin to look — confirmed directly against the
    /// dev instance: an untouched item (Atmos or not) always reads back
    /// `"none"`, so trusting that passive state alone would route *every*
    /// unprobed item to the Atmos player, Atmos or not. `"none"` therefore
    /// forces one real probe (`GET .../Scene?startSeconds=0`, confirmed cheap
    /// — ~0.1s on the dev instance either way, since a real decode only
    /// starts once a video segment is actually requested): 422 means the
    /// track has no objects, 200 means it does, and either way the plugin
    /// remembers the result so this item never needs re-probing. A
    /// non-`"none"` state (`partial`/`preparing`/`ready`) is trusted as-is;
    /// `"unsupported"` and `"failed"` both fall back to the generic player —
    /// `"failed"` too, since handing playback to a path that already failed
    /// once is worse than a safe fallback.
    private func hasAtmosObjects(itemId: String) async -> Bool {
        guard let state = try? await get("AtmosObjects/\(itemId)", as: AtmosItemState.self) else {
            return false
        }
        switch state.state {
        case "none":
            do {
                _ = try await get("AtmosObjects/\(itemId)/Scene", query: [.init(name: "startSeconds", value: "0")]) as AtmosSceneProbe
                return true
            } catch {
                return false
            }
        case "unsupported", "failed":
            return false
        default:
            return true
        }
    }

    /// Times the server's own bitrate test, for `LinkThroughput`.
    func measureLink() async {
        var request = URLRequest(url: baseURL.appending(path: "Playback/BitrateTest")
            .appending(queryItems: [.init(name: "Size", value: "4000000")]))
        request.setValue(JellyfinClientIdentity.authorizationHeader(token: authHeaderToken), forHTTPHeaderField: "Authorization")
        guard let bitrate = await LinkProbe.bitrate(of: request, seconds: 6) else { return }
        AppLogger.library.info("Link to the server carries \(bitrate / 1000, privacy: .public) kbps")
        LinkThroughput.note(bitrate)
    }

    /// Whether the server has object audio for a title, kept for this run.
    func hasObjectAudio(itemId: String) async -> Bool {
        if let known = Self.knownObjectAudio(itemID: itemId) { return known }
        let has = await hasAtmosObjects(itemId: itemId)
        Self.noteObjectAudio(itemID: itemId, has)
        return has
    }

    /// Whether the film player can play a file (not a disc): the plugin has
    /// its object audio and can serve its picture as segments too. The
    /// plugin cuts the picture at an MKV's Cues, so an MP4 with object audio
    /// (a WEB-DL release) has sound and no picture; opened
    /// in the film player it failed to load (HTTP 404) and the previous
    /// film's last frame stayed up with the controls disabled (headset,
    /// 2026-10-12). It plays in the video window instead.
    private func filmPlayerServes(itemId: String) async -> Bool {
        guard await hasAtmosObjects(itemId: itemId) else { return false }
        do {
            let index: AtmosVideoIndexProbe = try await get("AtmosObjects/\(itemId)/Video")
            return !index.segmentStarts.isEmpty
        } catch {
            AppLogger.library.info("Object audio but no picture segments for this item; playing it in the video window")
            return false
        }
    }

    func playbackRoute(for item: LibraryItem, quality: LibraryStreamQuality) async throws -> PlaybackRoute {
        // A download plays from the device, online or not.
        if let record = LibraryOfflineStore.shared.record(for: item.id) {
            switch record.playback {
            case .video:
                return .genericPlayer(GenericPlaybackPlan(method: .direct, streamURL: LibraryOfflineStore.mediaURL(record),
                                                          resumeSeconds: item.userData.resumeSeconds))
            case .film, .disc:
                return .atmosFilmPlayer
            }
        }
        // A disc plays in the film player whether or not the plugin has object
        // audio for it: its picture is decoded on the device either way, and
        // without the plugin its sound is the disc's own 5.1 (`DiscAudioSource`).
        // Jellyfin's own route for a disc image is a slow 2D remux.
        if item.isBlurayDisc {
            return .atmosFilmPlayer
        }
        // A 3D Blu-ray remuxed to Matroska or a transport stream plays there
        // too: only the film player's decoder (Vergence) shows its second
        // eye. Asked alongside the plugin, so an ordinary file waits for
        // neither in turn.
        if Self.objectFilmsInVideoWindow {
            // The video window plays it, with the plugin's objects beside the
            // picture when it has any (`VideoWindowModel+ObjectAudio`); noted
            // here so the window holds the picture from its first frame.
            async let stereo = stereoPicture(itemId: item.id)
            async let objects = hasAtmosObjects(itemId: item.id)
            let (mvc, hasObjects) = await (stereo, objects)
            if mvc != nil { return .atmosFilmPlayer }
            Self.noteObjectAudio(itemID: item.id, hasObjects)
            return .genericPlayer(try await streamPlan(itemId: item.id, quality: quality,
                                                       resumeSeconds: item.userData.resumeSeconds,
                                                       hasObjectAudio: hasObjects))
        }
        async let stereo = stereoPicture(itemId: item.id)
        async let served = filmPlayerServes(itemId: item.id)
        let (mvc, serves) = await (stereo, served)
        if mvc != nil {
            return .atmosFilmPlayer
        }
        // The film player plays the objects and nothing else, so a title whose
        // sound is asked for another way plays in the ordinary player.
        if serves, await playsObjectAudio(itemId: item.id, quality: quality) {
            return .atmosFilmPlayer
        }
        return .genericPlayer(try await streamPlan(itemId: item.id, quality: quality,
                                                   resumeSeconds: item.userData.resumeSeconds))
    }

    /// Whether a title with object audio plays it, under the chosen Sound
    /// format and the link measured so far.
    private func playsObjectAudio(itemId: String, quality: LibraryStreamQuality) async -> Bool {
        let preference = LibraryAudioPreference.preferred
        // Only a capped level leaves a measured link anything to take.
        let link = quality.videoBitrate == nil ? nil : LinkThroughput.current
        guard preference != .automatic || link != nil else { return true }
        let picture = await sourcePicture(itemId: itemId)
        return LibrarySoundPlanner.playsObjects(preference, streams: picture?.audio ?? [], quality: quality,
                                                videoBitrate: quality.videoBitrate ?? 0, linkBitrate: link)
    }

    /// The picture the film player decodes itself for `item`, if any.
    func decodedPicture(for item: LibraryItem) async -> FilmDecodedPicture? {
        if item.isBlurayDisc { return .disc }
        return await stereoPicture(itemId: item.id)
    }

    /// Whether an object-audio file opens in the video window rather than the
    /// film player. The window plays the plugin's objects beside its picture
    /// (`VideoWindowModel+ObjectAudio`: the film engine follows the window's
    /// player), so a film keeps its full object audio (the owner's rule,
    /// 2026-11-23: never a channel step-down) and gets the window's smooth
    /// picture (Baby Driver judders in the film player and plays smoothly in
    /// the window, headset, 2026-11-23). Discs, MVC 3D and offline film
    /// packages keep the film player: nothing else decodes them. tvOS keeps it
    /// too (its video player is AVKit's, with no sound stage beside it). The
    /// debug `filmRoute` command switches this for the run (not saved).
    #if os(tvOS)
    private static let videoWindowOverride = OSAllocatedUnfairLock(initialState: false)
    #else
    private static let videoWindowOverride = OSAllocatedUnfairLock(initialState: true)
    #endif
    private static let objectAudioItems = OSAllocatedUnfairLock(initialState: [String: Bool]())

    /// Whether `itemID` has object audio, as routing last found; nil when it
    /// hasn't been asked this run (a restored window asks the plugin itself).
    nonisolated static func knownObjectAudio(itemID: String) -> Bool? {
        objectAudioItems.withLock { $0[itemID] }
    }

    nonisolated static func noteObjectAudio(itemID: String, _ hasObjects: Bool) {
        objectAudioItems.withLock { $0[itemID] = hasObjects }
    }
    nonisolated static var objectFilmsInVideoWindow: Bool {
        get { videoWindowOverride.withLock { $0 } }
        set { videoWindowOverride.withLock { $0 = newValue } }
    }

    /// Answers by item id, for this run of the app.
    private static let mvcProbes = OSAllocatedUnfairLock(initialState: [String: FilmDecodedPicture?]())

    /// The item's MVC 3D, when its file has one: Matroska with an MVC track
    /// (a 3D Blu-ray remux: MakeMKV's "3D MVC"), or a transport stream with
    /// an MVC dependent view (both views in one .m2ts). Jellyfin can't say:
    /// its `Video3DFormat` comes from the file name, and a remux named
    /// "…3D…" without an "MVC" token has none. So an H.264 file of 720 lines
    /// or more in either container has its header read (a few small range
    /// requests) once per run.
    func stereoPicture(itemId: String) async -> FilmDecodedPicture? {
        if let known = Self.mvcProbes.withLock({ $0[itemId] }) { return known }
        guard let userId = try? await resolveUserId(),
              let info: JFPlaybackInfo = try? await get("Items/\(itemId)/PlaybackInfo", query: [
                  .init(name: "userId", value: userId),
              ]),
              let source = info.MediaSources?.first
        else { return nil }
        let containers = (source.Container ?? "").lowercased().split(separator: ",")
        let video = source.MediaStreams?.first { $0.Type == "Video" }
        let kind: FilmDecodedPicture? = if containers.contains(where: { $0 == "mkv" || $0 == "matroska" }) {
            .matroskaMVC
        } else if containers.contains(where: { ["ts", "m2ts", "mts", "mpegts"].contains($0) }) {
            .transportStreamMVC
        } else {
            nil
        }
        guard let kind, video?.Codec?.lowercased() == "h264", (video?.Height ?? 0) >= 720 else {
            Self.mvcProbes.withLock { $0[itemId] = .some(nil) }
            return nil
        }
        let url = baseURL.appending(path: "Videos/\(itemId)/stream").appending(queryItems: [
            .init(name: "static", value: "true"),
            .init(name: "MediaSourceId", value: source.Id ?? itemId),
        ])
        let headers = ["Authorization": JellyfinClientIdentity.authorizationHeader(token: authHeaderToken)]
        do {
            let isMVC = kind == .matroskaMVC
                ? try await MVCPictureSource.hasMatroskaMVC(url: url, headers: headers)
                : try await MVCPictureSource.hasTransportStreamMVC(url: url, headers: headers)
            let picture = isMVC ? kind : nil
            Self.mvcProbes.withLock { $0[itemId] = .some(picture) }
            if isMVC { AppLogger.library.info("\(kind == .matroskaMVC ? "Matroska file with an MVC track" : "Transport stream with an MVC view", privacy: .public): the film player decodes its 3D") }
            return picture
        } catch {
            // Not cached: the next play asks again.
            AppLogger.library.info("Couldn't read the file's header for MVC: \(error.logCode, privacy: .public)")
            return nil
        }
    }

    /// This device's own Jellyfin sign-in, as an analysis coordinator takes it when a stream
    /// starts (`credentials` on its report): held there in memory only, so its workers can read
    /// the title. Only ever sent over the paired channel (`AnalysisCoordinator.playing`).
    nonisolated var analysisCredential: [String: any Sendable] {
        ["url": baseURL.absoluteString, "key": authHeaderToken]
    }

    /// What an analysis coordinator without a media key needs to know of a
    /// title (`vergence` `MediaInfo`: duration, frame rate, stereo layout and
    /// an identity that changes when the file is replaced), from the item's
    /// first media source. Nil when the server doesn't say enough.
    func analysisMedia(itemId: String) async -> [String: any Sendable]? {
        struct Page: Decodable {
            struct Source: Decodable {
                struct Stream: Decodable {
                    let `Type`: String?
                    let Codec: String?
                    let Width: Int?
                    let Height: Int?
                    let RealFrameRate: Double?
                    let AverageFrameRate: Double?
                }
                let Id: String?
                let ETag: String?
                let Size: Int64?
                let RunTimeTicks: Int64?
                let MediaStreams: [Stream]?
            }
            struct Item: Decodable {
                let RunTimeTicks: Int64?
                let Video3DFormat: String?
                let MediaSources: [Source]?
            }
            let Items: [Item]
        }
        guard let userId = try? await resolveUserId(),
              let page: Page = try? await get("Items", query: [
                  .init(name: "Ids", value: itemId), .init(name: "userId", value: userId),
                  .init(name: "Fields", value: "MediaSources,MediaStreams"),
              ]),
              let item = page.Items.first, let source = item.MediaSources?.first,
              let video = source.MediaStreams?.first(where: { $0.Type == "Video" }) else { return nil }
        let ticks = item.RunTimeTicks ?? source.RunTimeTicks ?? 0
        let rate = video.RealFrameRate ?? video.AverageFrameRate ?? 24000.0 / 1001.0
        guard ticks > 0, rate > 0 else { return nil }
        // A rational the coordinator can use as the frame grid: the broadcast
        // rates a float stands for, else the nearest 1/1000.
        let rational: (Int, Int) = [(24000, 1001), (30000, 1001), (60000, 1001), (48000, 1001), (120000, 1001)]
            .first { abs(rate - Double($0.0) / Double($0.1)) < 0.005 } ?? (Int((rate * 1000).rounded()), 1000)
        var media: [String: any Sendable] = [
            "durationSeconds": Double(ticks) / 10_000_000,
            "frameRate": ["num": rational.0, "den": rational.1],
            // Jellyfin reads the file name's 3D token into Video3DFormat itself, so absent means flat.
            "stereo": [
                "HalfSideBySide": "halfSideBySide", "FullSideBySide": "fullSideBySide",
                "HalfTopAndBottom": "halfTopAndBottom", "FullTopAndBottom": "fullTopAndBottom", "MVC": "mvc",
            ][item.Video3DFormat ?? ""] ?? "mono",
            "identity": source.ETag ?? "\(source.Size.map(String.init) ?? "nil"):\(ticks)",
            "width": video.Width ?? 0, "height": video.Height ?? 0, "codec": video.Codec ?? "",
        ]
        if let id = source.Id { media["mediaSourceId"] = id }
        return media
    }

    /// The file's own video bitrate, for choosing the first step down from it.
    func sourceBitrate(itemId: String) async -> Int? {
        let picture = await sourcePicture(itemId: itemId)
        return picture?.videoBitrate ?? picture?.bitrate
    }

    /// The file's own picture and bitrate: what a player's Quality menu
    /// offers levels below (`LibraryStreamQuality.offered`).
    func sourcePicture(itemId: String) async -> LibrarySourcePicture? {
        guard let userId = try? await resolveUserId(),
              let info: JFPlaybackInfo = try? await get("Items/\(itemId)/PlaybackInfo", query: [
                  .init(name: "userId", value: userId),
              ])
        else { return nil }
        let source = info.MediaSources?.first
        let video = source?.MediaStreams?.first { $0.Type == "Video" }
        return LibrarySourcePicture(width: video?.Width, height: video?.Height,
                                    frameRate: video?.RealFrameRate ?? video?.AverageFrameRate,
                                    bitrate: source?.Bitrate,
                                    range: VideoSourceRange(jellyfinRangeType: video?.VideoRangeType,
                                                            dolbyVisionProfile: video?.DvProfile,
                                                            dolbyVisionCompatibility: video?.DvBlSignalCompatibilityId),
                                    videoCodec: video?.Codec, videoProfile: video?.Profile, bitDepth: video?.BitDepth,
                                    container: source?.Container, videoBitrate: video?.BitRate,
                                    audio: source?.audioStreams ?? [])
    }

    // MARK: - What the server is doing

    /// What the server's encoder is doing for this device's play of
    /// `itemId` (`/Sessions`' TranscodingInfo): whether it copies the
    /// video and the audio or converts them, into what, and why. Nil when
    /// nothing is being encoded for it (direct play) or the server didn't
    /// say. A remux or transcode reports here while its job runs.
    func transcodingInfo(itemId: String) async -> LibraryTranscodeInfo? {
        guard let sessions: [JFSession] = try? await get("Sessions", query: [
            .init(name: "deviceId", value: JellyfinClientIdentity.deviceId),
        ]) else { return nil }
        let mine = sessions.filter { $0.DeviceId == nil || $0.DeviceId == JellyfinClientIdentity.deviceId }
        let session = mine.first { $0.NowPlayingItem?.Id == itemId && $0.TranscodingInfo != nil }
            ?? mine.first { $0.TranscodingInfo != nil && $0.NowPlayingItem == nil }
        guard let info = session?.TranscodingInfo else { return nil }
        return LibraryTranscodeInfo(isVideoDirect: info.IsVideoDirect ?? false, isAudioDirect: info.IsAudioDirect ?? false,
                                    videoCodec: info.VideoCodec, audioCodec: info.AudioCodec, container: info.Container,
                                    bitrate: info.Bitrate, width: info.Width, height: info.Height,
                                    audioChannels: info.AudioChannels, reasons: info.TranscodeReasons ?? [],
                                    hardwareAcceleration: info.HardwareAccelerationType)
    }

    /// The generic player's stream for `itemId` at `quality`: the original
    /// (direct play when AVFoundation opens the file, else a full-quality
    /// remux), or a transcode whose video is capped at the level's bitrate. A
    /// cap at or above the file's own video bitrate plays the original. Also how
    /// a playing window changes quality or sound: the same item, a new plan.
    ///
    /// A level says nothing of the sound, which follows the viewer's Sound
    /// choice (`LibrarySoundPlanner`); a choice the file itself doesn't meet
    /// takes the server's stream, with the picture copied. `hasObjectAudio`:
    /// the server has the title's object audio and the player plays it beside
    /// the picture, so the stream's own sound is silent and sent small.
    func streamPlan(itemId: String, quality: LibraryStreamQuality,
                    resumeSeconds: Double? = nil,
                    forAI3D: Bool = false,
                    audioStreamIndex: Int? = nil,
                    hasObjectAudio: Bool = false) async throws -> GenericPlaybackPlan {
        // Header-authenticated, so a token the server no longer accepts
        // fails here, under the Play button, rather than as a player window
        // that never shows a frame (every stream URL below authenticates by
        // query parameter and AVPlayer reports its 401 as nothing at all).
        let userId = try await resolveUserId()
        let info: JFPlaybackInfo = try await get("Items/\(itemId)/PlaybackInfo", query: [
            .init(name: "userId", value: userId),
        ])
        let source = info.MediaSources?.first
        let mediaSourceId = source?.Id ?? itemId
        // One id per play. Jellyfin names a transcode's output after the
        // media, device and play session, so without one every play of an
        // item on this device maps onto the same job, including a stale one
        // left behind by a player that vanished mid-stream (a headset
        // reboot). It also lets the stop report end this play's transcode.
        let playSessionId = info.PlaySessionId ?? UUID().uuidString
        let previous = Self.playSessions.withLock { sessions in
            let previous = sessions[itemId]
            sessions[itemId] = playSessionId
            return previous
        }
        if let previous, previous != playSessionId {
            // A quality change replaces a playing stream: end its job once
            // the outgoing player has let go of it.
            Task {
                try? await Task.sleep(for: .seconds(5))
                await self.stopEncoding(playSessionId: previous)
            }
        }
        let sourceVideo = source?.MediaStreams?.first { $0.Type == "Video" }
        let sourceVideoCodec = sourceVideo?.Codec?.lowercased()
        // What a level is measured against: the video's own bitrate.
        let sourceBitrate = sourceVideo?.BitRate ?? source?.Bitrate
        let sourceContainer = source?.Container?.lowercased()
        let sourceIsHDR = sourceVideo?.VideoRangeType.map { !$0.isEmpty && $0 != "SDR" && $0 != "Unknown" } ?? false
        let isWebM = sourceContainer?.split(separator: ",").contains("webm") == true
            || ["vp8", "vp9", "av1"].contains(sourceVideoCodec ?? "")

        let streams = source?.audioStreams ?? []
        let preference = LibraryAudioPreference.preferred
        let link = LinkThroughput.current
        // A slow link takes the objects only from a capped stream, which has
        // another sound to send: a file played as it is has only its own.
        let playsObjects = hasObjectAudio && LibrarySoundPlanner.playsObjects(
            preference, streams: streams, quality: quality,
            videoBitrate: quality.videoBitrate ?? sourceBitrate ?? 0,
            linkBitrate: quality.caps(sourceBitrate: sourceBitrate) ? link : nil)
        // A server stream at `level`, its sound chosen for that level.
        func serverStream(_ level: LibraryStreamQuality = .original, pictureHeight: Int? = nil,
                          portrait: Bool = false) -> URL {
            let sound = LibrarySoundPlanner.stream(
                streams, preference: preference, index: audioStreamIndex, quality: level,
                videoBitrate: level.videoBitrate ?? sourceBitrate ?? 0, linkBitrate: link,
                besideObjects: playsObjects)
            return Self.hlsStreamURL(
                baseURL: baseURL, itemId: itemId, mediaSourceId: mediaSourceId,
                sourceVideoCodec: sourceVideoCodec, sourceIsHDR: sourceIsHDR, playSessionId: playSessionId,
                token: authHeaderToken, quality: level, pictureHeight: pictureHeight, portrait: portrait,
                sound: sound, audioStreamIndex: audioStreamIndex)
        }

        // AI 3D works at 1080p at most (`AI3DLimits`): the one case a
        // picture size is asked for below the source's.
        let pictureExceeds = sourceVideo?.Height.map {
            AI3DLimits.exceeds(width: sourceVideo?.Width ?? $0 * 16 / 9, height: $0)
        } ?? true
        let needsAI3DScale = forAI3D && (pictureExceeds || isWebM)
        let isPortrait = (sourceVideo?.Height ?? 0) > (sourceVideo?.Width ?? .max)
        if quality.caps(sourceBitrate: sourceBitrate) || needsAI3DScale {
            return GenericPlaybackPlan(method: .transcode,
                                       streamURL: serverStream(quality, pictureHeight: needsAI3DScale ? 1080 : nil,
                                                               portrait: isPortrait),
                                       resumeSeconds: resumeSeconds, quality: quality, sourceBitrate: sourceBitrate)
        }

        // The file itself plays its default track as it is; a Sound choice it
        // doesn't meet takes the server's stream. A WebM keeps its own route:
        // its sound is compressed already and its picture could only be copied
        // by converting it.
        if !playsObjects, !isWebM,
           !LibrarySoundPlanner.fileSuffices(streams, preference: preference, index: audioStreamIndex) {
            let stream = serverStream().appending(queryItems: [.init(name: LibrarySoundStep.forSoundQueryName, value: "1")])
            return GenericPlaybackPlan(method: .transcode, streamURL: stream,
                                       resumeSeconds: resumeSeconds, sourceBitrate: sourceBitrate)
        }

        // Confirmed directly against the dev instance: `/Items/{id}/stream`
        // (as opposed to `/Videos/{id}/stream`) is a flat 404 — Jellyfin's
        // direct-play route lives under `Videos`, not `Items`.
        let directURL = baseURL.appending(path: "Videos/\(itemId)/stream")
            .appending(queryItems: [
                .init(name: "static", value: "true"),
                .init(name: "MediaSourceId", value: mediaSourceId),
                .init(name: "ApiKey", value: authHeaderToken),
            ])

        if await NativeVideoDecodeProbe.canPlayNatively(url: directURL, timeout: 5) {
            return GenericPlaybackPlan(method: .direct, streamURL: directURL, resumeSeconds: resumeSeconds,
                                       sourceBitrate: sourceBitrate)
        }

        // Prefer the file's own timeline. Jellyfin's synthetic HLS playlist
        // can disagree with a remux job restarted between keyframes after
        // a tracking interruption; replacing its play session only moves
        // that problem to the next restart. Our range-based remux indexes
        // actual boundaries and keeps video, audio and subtitles together.
        // Settings → Jellyfin → Play MKV Files on This Device: the file
        // itself, read in pieces and remuxed on the device as a Stash or
        // local MKV is (`MatroskaRemuxService`), which keeps every audio
        // track and the original sound and spares the server. The server's
        // remux stays in reserve for a file the device can't remux.
        if Self.remuxesOnDevice, sourceContainer?.split(separator: ",").contains(where: { $0 == "mkv" || $0 == "matroska" }) == true {
            return GenericPlaybackPlan(method: .direct, streamURL: directURL, resumeSeconds: resumeSeconds,
                                       sourceBitrate: sourceBitrate, transcodeURL: serverStream())
        }

        // WebKit can play Jellyfin's WebM files on Apple platforms even when
        // AVFoundation cannot. Keep the original file URL so they follow the
        // same direct/WebKit route as Stash instead of asking Jellyfin to
        // create an HLS transcode just to make the container playable.
        if isWebM {
            // The full-quality HLS transcode stays in reserve, as Stash's
            // does: AI 3D needs frames from AVFoundation, which can't read
            // WebM, and the video window swaps onto it when 3D is picked.
            return GenericPlaybackPlan(method: .direct, streamURL: directURL, resumeSeconds: resumeSeconds,
                                       sourceBitrate: sourceBitrate, transcodeURL: serverStream())
        }

        return GenericPlaybackPlan(method: .transcode, streamURL: serverStream(), resumeSeconds: resumeSeconds,
                                   sourceBitrate: sourceBitrate)
    }

    /// Settings → Jellyfin → Play MKV Files on This Device. Default on;
    /// preserve an explicit server-remux preference. See `streamPlan`.
    static let remuxesOnDeviceKey = "library.remuxOnDevice"
    static var remuxesOnDevice: Bool {
        HypnosDefaults.store.object(forKey: remuxesOnDeviceKey) as? Bool ?? true
    }

    /// The URL is the title's file itself (`Videos/{id}/stream?static=true`),
    /// which a player reads as a server's file rather than a stream made
    /// for it.
    static func isFileStream(_ url: URL) -> Bool {
        url.lastPathComponent == "stream" && url.pathComponents.dropLast(2).last == "Videos"
            && URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .contains { $0.name == "static" && $0.value == "true" } == true
    }

    // MARK: - Audio tracks

    /// The audio streams `itemId`'s file has, in its order. A remux or
    /// transcode carries one of them (`AudioStreamIndex`, else the server's
    /// default); a file played directly carries them all.
    func audioTracks(itemId: String) async -> [LibraryAudioTrack] {
        guard LibraryOfflineStore.shared.record(for: itemId) == nil,
              let userId = try? await resolveUserId(),
              let info: JFPlaybackInfo = try? await get("Items/\(itemId)/PlaybackInfo", query: [
                  .init(name: "userId", value: userId),
              ])
        else { return [] }
        return (info.MediaSources?.first?.MediaStreams ?? []).compactMap { stream in
            guard stream.Type == "Audio", let index = stream.Index else { return nil }
            return LibraryAudioTrack(index: index, language: stream.Language, title: stream.Title,
                                     displayTitle: stream.DisplayTitle, codec: stream.Codec,
                                     channels: stream.Channels, isDefault: stream.IsDefault ?? false)
        }
    }

    /// The audio stream a remux or transcode URL asks for, if it names one.
    static func audioStreamIndex(ofStream url: URL) -> Int? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "AudioStreamIndex" }?.value.flatMap(Int.init)
    }

    /// The URL is a stream the server remuxes or transcodes (one audio
    /// stream), not the file itself. Jellyfin's are `Videos/{id}/main.m3u8`
    /// (or `master.m3u8`); the on-device remux's loopback master is also a
    /// `master.m3u8` but carries every track, so the path must say Videos.
    static func isServerStream(_ url: URL) -> Bool {
        (url.lastPathComponent == "main.m3u8" || url.lastPathComponent == "master.m3u8")
            && url.pathComponents.dropLast(2).last == "Videos"
    }

    /// A server stream asked to shrink the picture, as AI 3D asks
    /// (`hlsStreamURL`'s `pictureHeight`).
    static func isScaledStream(_ url: URL) -> Bool {
        isServerStream(url) && URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .contains { $0.name == "MaxHeight" } == true
    }

    /// A download of `url`'s title scaled to fit `height` (16:9), for AI 3D's
    /// pre-processing: the server's progressive `stream.mp4` of the same item
    /// and media source, as its own play session. Nil for anything that isn't
    /// this server's file or HLS stream.
    static func scaledDownloadURL(_ url: URL, height: Int) -> URL? {
        guard isFileStream(url) || isServerStream(url),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let replaced: Set<String> = ["static", "SegmentContainer", "PlaySessionId", "MaxWidth", "MaxHeight",
                                     "AllowVideoStreamCopy"]
        var query = (components.queryItems ?? []).filter { !replaced.contains($0.name) }
        components.path = String(components.path.dropLast(url.lastPathComponent.count + 1)) + "/stream.mp4"
        if !query.contains(where: { $0.name == "VideoCodec" }) {
            query += [.init(name: "VideoCodec", value: "h264"), .init(name: "VideoBitrate", value: "20000000"),
                      .init(name: "AudioCodec", value: "aac"), .init(name: "MaxAudioChannels", value: "2")]
        }
        query += [.init(name: "MaxWidth", value: String(height * 16 / 9)),
                  .init(name: "MaxHeight", value: String(height)),
                  .init(name: "AllowVideoStreamCopy", value: "false"),
                  .init(name: "PlaySessionId", value: UUID().uuidString)]
        components.queryItems = query
        return components.url
    }

    // MARK: - Subtitles

    func subtitleTracks(itemId: String) async throws -> [LibrarySubtitleTrack] {
        if let record = LibraryOfflineStore.shared.record(for: itemId) {
            return try await LocalSubtitles.tracks(for: LibraryOfflineStore.mediaURL(record))
        }
        let userId = try await resolveUserId()
        let info: JFPlaybackInfo = try await get("Items/\(itemId)/PlaybackInfo", query: [
            .init(name: "userId", value: userId),
        ])
        return Self.subtitleTracks(in: info.MediaSources?.first, itemId: itemId)
    }

    private static func subtitleTracks(in source: JFPlaybackInfo.MediaSource?, itemId: String) -> [LibrarySubtitleTrack] {
        let sourceId = source?.Id ?? itemId
        return (source?.MediaStreams ?? []).compactMap { stream in
            guard stream.Type == "Subtitle", let index = stream.Index else { return nil }
            let isText = stream.IsTextSubtitleStream ?? false
            return LibrarySubtitleTrack(
                id: index, sourceId: sourceId, language: stream.Language, name: stream.Title,
                isDefault: stream.IsDefault ?? false, isForced: stream.IsForced ?? false,
                isHearingImpaired: stream.IsHearingImpaired ?? false,
                isText: isText,
                // Blu-ray image subtitles, drawn from the raw stream (`PGSSupFile`).
                isBitmap: !isText && Self.isPGS(stream.Codec),
                isEmbedded: !(stream.IsExternal ?? false))
        }
    }

    private static func isPGS(_ codec: String?) -> Bool {
        ["pgssub", "hdmv_pgs_subtitle", "pgs"].contains(codec?.lowercased() ?? "")
    }

    /// `Subtitles/{index}/Stream.vtt` converts any text stream, external or
    /// embedded, to WebVTT; a PGS stream comes as itself (`Stream.pgssub`, a
    /// `.sup` file: Jellyfin can't convert images to text). An embedded
    /// stream is extracted from the whole file on first request, every
    /// subtitle stream at once, which took 4.5 minutes for a 60 GB film, so
    /// the request waits that long for the first byte.
    func subtitleData(itemId: String, track: LibrarySubtitleTrack) async throws -> Data {
        if let record = LibraryOfflineStore.shared.record(for: itemId) {
            return try await LocalSubtitles.data(for: track, video: LibraryOfflineStore.mediaURL(record))
        }
        let format = track.isBitmap ? "pgssub" : "vtt"
        let path = "Videos/\(itemId)/\(track.sourceId)/Subtitles/\(track.id)/Stream.\(format)"
        var request = URLRequest(url: baseURL.appending(path: path))
        request.setValue(JellyfinClientIdentity.authorizationHeader(token: authHeaderToken), forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 600
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard status == 200 else { throw JellyfinLibraryError.http(path: path, status: status) }
        return data
    }

    // MARK: SubDL through the server (the plugin's subtitle provider)

    /// What the plugin says about its SubDL provider (`SubdlSubtitles/Status`); nil without the plugin.
    struct SubdlServerStatus: Decodable, Sendable {
        var configured: Bool
        var downloadsToday: Int
        var dailyBudget: Int
        var remaining: Int
    }

    func subdlStatus() async -> SubdlServerStatus? {
        try? await get("SubdlSubtitles/Status")
    }

    /// Jellyfin's `Items/{id}/RemoteSearch/Subtitles/{language}`, answered by the plugin's SubDL provider
    /// (and any other subtitle provider the server has), best release match first.
    func remoteSubtitleSearch(itemId: String, language: String) async throws -> [OnlineSubtitleResult] {
        struct Remote: Decodable {
            var Id: String
            var Name: String?
            var Author: String?
            var Comment: String?
            var CommunityRating: Double?
            var HearingImpaired: Bool?
            var ThreeLetterISOLanguageName: String?
        }
        let three = Locale.Language(identifier: language).languageCode?.identifier(.alpha3) ?? language
        let found: [Remote] = try await get("Items/\(itemId)/RemoteSearch/Subtitles/\(three)")
        return found.map {
            OnlineSubtitleResult(release: $0.Name ?? $0.Id, language: ($0.ThreeLetterISOLanguageName ?? "").lowercased(),
                                 author: $0.Author, hearingImpaired: $0.HearingImpaired ?? false,
                                 isFullSeason: $0.Comment == "Season pack", nID: $0.Id,
                                 matchScore: $0.CommunityRating.map { $0 / 10 })
        }
    }

    /// Has the server fetch and keep a subtitle for the item (`POST …/RemoteSearch/Subtitles/{id}`, 204).
    /// It joins the item's tracks for every device. Jellyfin answers 204 even when the provider refused
    /// (a used-up budget), so the caller checks the track list.
    func downloadRemoteSubtitle(itemId: String, subtitleId: String) async throws {
        let path = "Items/\(itemId)/RemoteSearch/Subtitles/\(subtitleId)"
        var request = URLRequest(url: baseURL.appending(path: path))
        request.httpMethod = "POST"
        request.setValue(JellyfinClientIdentity.authorizationHeader(token: authHeaderToken), forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 60
        let (_, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(status) else { throw JellyfinLibraryError.http(path: "Items/RemoteSearch/Subtitles", status: status) }
    }

    // MARK: What the plugin remembers about an item's SubDL subtitles

    /// One subtitle the server holds for an item (`SubdlSubtitles/Items/{id}`): which release, and the timing
    /// correction every device shares.
    struct ServerSavedSubtitle: Decodable, Sendable {
        var Id: String
        var Language: String
        var Release: String
        var Delay: Double
    }

    func savedSubtitles(itemId: String) async throws -> [ServerSavedSubtitle] {
        try await get("SubdlSubtitles/Items/\(itemId)")
    }

    private func subdlRequest(_ path: String, method: String, query: [URLQueryItem]) -> URLRequest {
        var request = JellyfinHTTP(baseURL: baseURL,
            authorization: JellyfinClientIdentity.authorizationHeader(token: authHeaderToken)).request(path, query: query)
        request.httpMethod = method
        request.timeoutInterval = 30
        return request
    }

    /// Tells the plugin the item now has this subtitle (after `downloadRemoteSubtitle`). False when the
    /// plugin never downloaded it, which is how a refused download (used-up budget) shows.
    func recordSavedSubtitle(itemId: String, subtitleId: String, language: String, release: String) async throws -> Bool {
        let path = "SubdlSubtitles/Items/\(itemId)"
        let (_, response) = try await URLSession.shared.data(for: subdlRequest(path, method: "PUT", query: [
            .init(name: "id", value: subtitleId), .init(name: "language", value: language), .init(name: "release", value: release)]))
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        if status == 404 { return false }
        guard (200..<300).contains(status) else { throw JellyfinLibraryError.http(path: path, status: status) }
        return true
    }

    func savedSubtitleData(itemId: String, subtitleId: String) async throws -> Data {
        let path = "SubdlSubtitles/Items/\(itemId)/File"
        let (data, response) = try await URLSession.shared.data(for: subdlRequest(path, method: "GET", query: [.init(name: "id", value: subtitleId)]))
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard status == 200 else { throw JellyfinLibraryError.http(path: path, status: status) }
        return data
    }

    // MARK: The SubDL key, kept on the server for every device

    /// The key the plugin holds (`SubdlSubtitles/Key`); nil without the plugin (or unreachable), "" when none is set.
    func subdlServerKey() async -> String? {
        struct Body: Decodable { var key: String }
        let body: Body? = try? await get("SubdlSubtitles/Key")
        return body?.key
    }

    /// Stores the key on the server (empty removes it). False when the plugin isn't there or refused.
    @discardableResult
    func setSubdlServerKey(_ key: String) async -> Bool {
        var request = subdlRequest("SubdlSubtitles/Key", method: "PUT", query: [])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(["key": key])
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? -1)
    }

    func setSavedSubtitleDelay(itemId: String, subtitleId: String, seconds: Double) async {
        let path = "SubdlSubtitles/Items/\(itemId)/Delay"
        _ = try? await URLSession.shared.data(for: subdlRequest(path, method: "PUT", query: [
            .init(name: "id", value: subtitleId), .init(name: "seconds", value: String(seconds))]))
    }

    /// The plugin's `FilmSubtitles/{id}/{index}.vtt?startSeconds=` (see
    /// `JellyfinPlugin/README.md` → Subtitles): ffmpeg seeks to the start
    /// and the cues stream as the file reads, instead of Jellyfin's
    /// `Stream.vtt` reading the whole file before its first byte. A PGS
    /// track comes the same way as a `.sup` file (`….sup`), cut at whole
    /// display sets. A 404 (no plugin, or a plugin from before the `.sup`
    /// route) ends the stream with `.http(_, 404)`, for the caller to fall
    /// back to `subtitleData`.
    nonisolated func subtitleStream(itemId: String, track: LibrarySubtitleTrack,
                                    from startSeconds: Double) -> AsyncThrowingStream<SubtitleStreamChunk, Error>? {
        guard track.isText || track.isBitmap, track.isEmbedded,
              LibraryOfflineStore.shared.record(for: itemId) == nil else { return nil }
        let isPGS = track.isBitmap
        let path = "FilmSubtitles/\(itemId)/\(track.id).\(isPGS ? "sup" : "vtt")"
        var url = baseURL.appending(path: path)
        if startSeconds > 0 {
            url.append(queryItems: [URLQueryItem(name: "startSeconds", value: String(format: "%.3f", startSeconds))])
        }
        // Only a window of the film: the stream sits among the picture's
        // bytes, and a run to the end reads all of them (see
        // `SubtitleController.streamWindow`). A plugin from before the
        // parameter ignores it and the controller stops reading at the window.
        url.append(queryItems: [URLQueryItem(name: "durationSeconds", value: String(format: "%.0f", SubtitleController.streamWindow))])
        var request = URLRequest(url: url)
        request.setValue(JellyfinClientIdentity.authorizationHeader(token: authHeaderToken), forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 600
        let sent = request
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await URLSession.shared.bytes(for: sent)
                    let http = response as? HTTPURLResponse
                    guard http?.statusCode == 200 else {
                        throw JellyfinLibraryError.http(path: path, status: http?.statusCode ?? -1)
                    }
                    let whole = http?.value(forHTTPHeaderField: "X-Subtitles-Complete") == "1"
                    var data = Data()
                    var lastSent = ContinuousClock.now - .seconds(10)
                    var sentAny = false
                    var previous: UInt8 = 0
                    var sets = PGSSupFile.DisplaySetScanner()
                    for try await byte in bytes {
                        data.append(byte)
                        // At a cue boundary (a blank line; the end of a
                        // display set for PGS): the first cues at once, then
                        // every couple of seconds, so a growing track isn't
                        // re-parsed on every cue.
                        let boundary = isPGS ? sets.feed(byte) : byte == 0x0A && previous == 0x0A
                        previous = byte
                        guard boundary, !sentAny || ContinuousClock.now - lastSent > .seconds(2) else { continue }
                        sentAny = true
                        lastSent = .now
                        continuation.yield(SubtitleStreamChunk(data: data, isWholeTrack: whole, isFinished: false))
                    }
                    continuation.yield(SubtitleStreamChunk(data: data, isWholeTrack: whole, isFinished: true))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Media segments (Skip Intro / Skip Credits)

    /// The skippable stretches of `itemId`, in order. Media segments when
    /// the server has any (a provider plugin such as Intro Skipper fills
    /// them in; a bare server has none), else chapters named like an intro
    /// or the credits. Empty when neither says anything.
    func mediaSegments(itemId: String) async throws -> [LibraryMediaSegment] {
        if let record = LibraryOfflineStore.shared.record(for: itemId) {
            return record.segments
        }
        return try await onlineMediaSegments(itemId: itemId)
    }

    private func onlineMediaSegments(itemId: String) async throws -> [LibraryMediaSegment] {
        let page: JFMediaSegments? = try? await get("MediaSegments/\(itemId)")
        let served = (page?.Items ?? []).compactMap { segment -> LibraryMediaSegment? in
            guard let kind = Self.segmentKind(segment.Type),
                  let start = segment.StartTicks, let end = segment.EndTicks, end > start
            else { return nil }
            return LibraryMediaSegment(kind: kind, startSeconds: Double(start) / 10_000_000,
                                       endSeconds: Double(end) / 10_000_000)
        }
        if !served.isEmpty { return served.sorted { $0.startSeconds < $1.startSeconds } }

        let userId = try await resolveUserId()
        let dto: JFItem = try await get("Users/\(userId)/Items/\(itemId)")
        let fromChapters = LibrarySegmentSkipPolicy.chapterSegments(
            (dto.Chapters ?? []).map { ($0.Name, $0.StartPositionTicks) },
            runtimeTicks: dto.RunTimeTicks
        )
        if fromChapters.isEmpty {
            // Why a title offers no skip, for the device log: no segment
            // provider plugin answered (nil = the endpoint itself failed, as
            // on servers before 10.10), and no chapter is named like one.
            AppLogger.library.info("No skippable segments: MediaSegments \(page.map { "answered \($0.Items?.count ?? 0)" } ?? "unavailable", privacy: .public), \(dto.Chapters?.count ?? 0, privacy: .public) chapter(s), none named intro/recap/credits")
        }
        return fromChapters
    }

    // MARK: - Scrub preview (trickplay)

    /// The frames Jellyfin cut for the scrubber (`Videos/{id}/Trickplay/{width}/{n}.jpg`),
    /// nil when the server made none or the title is a download. Takes the
    /// largest resolution up to 400 pixels wide, else the smallest.
    func scrubSprites(itemId: String) async -> RAVEScrubSprites? {
        guard LibraryOfflineStore.shared.record(for: itemId) == nil else { return nil }
        let userId: String
        let dto: JFItem
        do {
            userId = try await resolveUserId()
            dto = try await get("Users/\(userId)/Items/\(itemId)")
        } catch {
            AppLogger.library.warning("Trickplay item fetch failed for \(itemId, privacy: .private(mask: .hash)): \(error.logCode, privacy: .public)")
            return nil
        }
        guard let (sourceId, widths) = dto.Trickplay?.first(where: { !$0.value.isEmpty }) else {
            AppLogger.library.info("Trickplay unavailable for item \(itemId, privacy: .private(mask: .hash))")
            return nil
        }
        let options = widths.compactMap { key, info -> (Int, JFTrickplayInfo)? in
            Int(key).map { ($0, info) }
        }.sorted { $0.0 < $1.0 }
        guard let (width, info) = options.last(where: { $0.0 <= 400 }) ?? options.first,
              let tileWidth = info.Width, let tileHeight = info.Height,
              let columns = info.TileWidth, let rows = info.TileHeight,
              let count = info.ThumbnailCount, let interval = info.Interval, interval > 0
        else {
            AppLogger.library.warning("Trickplay metadata incomplete for item \(itemId, privacy: .private(mask: .hash))")
            return nil
        }
        AppLogger.library.info("Trickplay \(tileWidth, privacy: .public)x\(tileHeight, privacy: .public) (\(columns, privacy: .public)x\(rows, privacy: .public), \(count, privacy: .public) frames @ \(interval, privacy: .public) ms)")
        let base = baseURL, token = authHeaderToken
        let header = JellyfinClientIdentity.authorizationHeader(token: token)
        return RAVEScrubSprites(
            tileWidth: tileWidth, tileHeight: tileHeight, columns: columns, rows: rows,
            frameCount: count, interval: Double(interval) / 1000,
            headers: ["Authorization": header]
        ) { index in
            base.appending(path: "Videos/\(itemId)/Trickplay/\(width)/\(index).jpg")
                .appending(queryItems: [
                    .init(name: "mediaSourceId", value: sourceId),
                    .init(name: "api_key", value: token),
                ])
        }
    }

    private static func segmentKind(_ type: String?) -> LibraryMediaSegment.Kind? {
        LibraryMediaSegment.Kind.serverType(type)
    }

    static func chapterKind(_ name: String) -> LibraryMediaSegment.Kind? {
        LibraryMediaSegment.Kind.chapterName(name)
    }

    /// Jellyfin's HLS stream for a source AVFoundation can't open directly
    /// (MKV, WebM). Each parameter is here for a measured reason, all against
    /// the dev instance (10.11) and AVPlayer:
    ///
    /// - `VideoBitrate`/`AudioBitrate`/`MaxStreamingBitrate`: without them
    ///   Jellyfin sizes a transcode for 640 kbps and scales the picture to
    ///   416 px wide, whatever the source.
    /// - `VideoCodec` names the source's own codec when Apple platforms decode
    ///   it (H.264, HEVC), so the video is stream-copied rather than
    ///   re-encoded; anything else (VP9, AV1) is encoded to H.264. Copying is
    ///   also what lets a 4K HEVC source start in about 2 s instead of
    ///   waiting on a software 4K encode the server may not keep up with.
    /// - `main.m3u8` rather than `master.m3u8`: for an HDR source whose video
    ///   is copied, the master playlist also offers an SDR H.264 variant, and
    ///   AVPlayer may pick that one. That is a full 4K re-encode (it ran the
    ///   dev container out of memory). The variant playlist is exactly the
    ///   copied stream.
    /// - `SegmentContainer=mp4`: HEVC in HLS has to be fragmented MP4, not TS.
    /// - `AudioCodec=aac`, up to 5.1: plays on every Apple platform. Jellyfin
    ///   re-encoded EAC3 even when offered it first.
    /// - `MediaSourceId` is required. Without it Jellyfin (10.11 confirmed)
    ///   answers 400 "The mediaSourceId field is required.", which AVPlayer
    ///   surfaces only as "resource unavailable".
    /// - `DeviceId` and `PlaySessionId` key the server's transcode job, which
    ///   `ApiKey` query auth otherwise leaves unset.
    ///
    /// A capped `quality` encodes H.264 at its bitrate and picture size (HEVC
    /// first for an HDR source, below), but still lists the source's codec so a file already within the cap is
    /// copied rather than encoded (the caller skips caps above the source's
    /// bitrate, so that is rare). Verified on the dev instance: an H.264 MKV
    /// at the 1.5 Mbps level came back as 852x480 H.264 in fMP4 segments.
    /// The HEVC ranges Apple's players show as they are, Dolby Vision
    /// included. Without the list Jellyfin strips Dolby Vision from a copied
    /// stream (profile 8.1 arrived as plain HDR10, measured on 10.11 and
    /// 12.2), and a profile 5 film has no HDR10 underneath to fall back to.
    /// The enhancement-layer types (profile 7) are left out on purpose: no
    /// Apple decoder reads the second layer, so Jellyfin serves the HDR10
    /// base. The system renderer applies the RPU; the app never does.
    static let hevcRangeTypes = "SDR,HDR10,HDR10Plus,HLG,DOVI,DOVIWithHDR10,DOVIWithHDR10Plus,DOVIWithHLG,DOVIWithSDR"

    /// `quality` caps the video's bitrate (the sound is `sound`, on top), and
    /// no picture size is asked for: the source's comes, shrunk only as far as
    /// the server's own bitrate table says (`LibraryServerPicture`).
    /// `pictureHeight` asks for less, for AI 3D, which can't convert a larger
    /// picture in time.
    static func hlsStreamURL(baseURL: URL, itemId: String, mediaSourceId: String,
                             sourceVideoCodec: String?, sourceIsHDR: Bool = false, playSessionId: String,
                             token: String, quality: LibraryStreamQuality = .original,
                             pictureHeight: Int? = nil, portrait: Bool = false, sound: LibraryStreamSound? = nil,
                             audioStreamIndex: Int? = nil) -> URL {
        let sourceCodec = switch sourceVideoCodec {
        case "hevc", "h265": "hevc"
        default: "h264"
        }
        // HEVC first for an HDR source, whatever its codec: H.264 is always
        // tone-mapped to SDR, and only an HEVC encode can keep HDR. Whether
        // it does is the server's: measured on Jellyfin 12.2 (2026-11-04,
        // the Dolby Vision 8.1 demo at the 10 Mbps level), it tone-maps to
        // SDR with HEVC encoding off (the default) or with libx265, and with
        // VideoToolbox keeps PQ/BT.2020 but encodes 8-bit Main (`scale_vt
        // format=nv12`), Main 10 asked for or not. A capped level asks for HEVC
        // first too: the server keeps more of the picture's size in it.
        let videoCodec = if quality.videoBitrate != nil {
            "hevc,h264"
        } else if sourceIsHDR {
            sourceCodec == "hevc" ? "hevc" : "hevc,h264"
        } else {
            sourceCodec
        }
        var query: [URLQueryItem] = [
            .init(name: "ApiKey", value: token),
            .init(name: "MediaSourceId", value: mediaSourceId),
            .init(name: "DeviceId", value: JellyfinClientIdentity.deviceId),
            .init(name: "PlaySessionId", value: playSessionId),
            .init(name: "VideoCodec", value: videoCodec),
            .init(name: "SegmentContainer", value: "mp4"),
            .init(name: "VideoBitrate", value: String(quality.videoBitrate ?? 120_000_000)),
        ]
        if quality.videoBitrate != nil { query.append(.init(name: "AllowVideoStreamCopy", value: "false")) }
        if let pictureHeight {
            // A 16:9 box, stood up for a portrait picture.
            let (long, short) = (pictureHeight * 16 / 9, pictureHeight)
            query.append(.init(name: "MaxWidth", value: String(portrait ? short : long)))
            query.append(.init(name: "MaxHeight", value: String(portrait ? long : short)))
        }
        if videoCodec.split(separator: ",").contains("hevc") {
            query.append(.init(name: "hevc-rangetype", value: hevcRangeTypes))
        }
        if let sound {
            query += sound.query
        } else {
            // A title the server describes no audio streams for.
            query += [
                .init(name: "AudioCodec", value: "aac"),
                .init(name: "TranscodingMaxAudioChannels", value: "6"),
                .init(name: "MaxAudioChannels", value: "6"),
                .init(name: "AudioBitrate", value: "640000"),
            ]
            if let audioStreamIndex { query.append(.init(name: "AudioStreamIndex", value: String(audioStreamIndex))) }
        }
        return baseURL.appending(path: "Videos/\(itemId)/main.m3u8").appending(queryItems: query)
    }

    /// Ends this play's transcode on the server. A stop report does the same
    /// thing, but only a play that got as far as a start report sends one; a
    /// stream that never produced a frame would otherwise keep its ffmpeg job
    /// running until Jellyfin's idle timer notices.
    func stopTranscoding(itemId: String) async {
        guard let playSessionId = Self.playSessions.withLock({ $0.removeValue(forKey: itemId) }) else { return }
        await stopEncoding(playSessionId: playSessionId)
    }

    private func stopEncoding(playSessionId: String) async {
        var request = URLRequest(url: baseURL.appending(path: "Videos/ActiveEncodings").appending(queryItems: [
            .init(name: "deviceId", value: JellyfinClientIdentity.deviceId),
            .init(name: "playSessionId", value: playSessionId),
        ]))
        request.httpMethod = "DELETE"
        request.setValue(JellyfinClientIdentity.authorizationHeader(token: authHeaderToken), forHTTPHeaderField: "Authorization")
        _ = try? await URLSession.shared.data(for: request)
    }

    /// The same HLS stream under a new play session, so Jellyfin starts a
    /// new remux at wherever the player next asks; nil for a stream with no
    /// session (direct play). The old session's job is ended.
    ///
    /// Needed after the player reloads a segment mid-stream (visionOS took
    /// its decoder away). A remux resumed mid-file cuts its segments at 6 s
    /// steps from the resume point, while the playlist steps from the start
    /// of the file, so later segments start up to a GOP away from where the
    /// playlist puts them (0-5 s on a real x265 episode, 2026-10-07). Played
    /// straight through, the media's own timestamps hide that; a reload
    /// places the segment at the playlist's time and the player's clock,
    /// subtitles with it, runs that far behind the sound and picture. A new
    /// job starts exactly at the first segment it is asked for.
    func renewedStreamURL(itemId: String, streamURL: URL) async -> URL? {
        guard var components = URLComponents(url: streamURL, resolvingAgainstBaseURL: false),
              let items = components.queryItems, items.contains(where: { $0.name == "PlaySessionId" })
        else { return nil }
        let fresh = UUID().uuidString
        let old = Self.playSessions.withLock { sessions in
            let old = sessions[itemId]
            sessions[itemId] = fresh
            return old
        }
        components.queryItems = items.map { $0.name == "PlaySessionId" ? .init(name: "PlaySessionId", value: fresh) : $0 }
        if let old {
            // After the swap has had a moment, so the outgoing player isn't
            // left asking for deleted segments.
            Task {
                try? await Task.sleep(for: .seconds(5))
                await self.stopEncoding(playSessionId: old)
            }
        }
        return components.url
    }

    // MARK: - Progress reporting

    /// One play-session id per item currently playing, so the stream URL,
    /// the start/progress/stop reports and `stopTranscoding` all name the
    /// same session. Static because `LibraryService.current()` builds a
    /// fresh `JellyfinLibrary` per use: the one that routed playback is not
    /// the one that reports on it.
    private static let playSessions = OSAllocatedUnfairLock(initialState: [String: String]())

    private func playSessionId(for itemId: String) -> String {
        Self.playSessions.withLock { sessions in
            if let existing = sessions[itemId] { return existing }
            let fresh = UUID().uuidString
            sessions[itemId] = fresh
            return fresh
        }
    }

    /// Jellyfin's ticks (100 ns) for a position, or nil when it isn't a
    /// time: `Int64(_:)` traps on NaN and infinity, and a player losing its
    /// item at a scene's teardown reads NaN (crash, device 2026-10-27).
    static func positionTicks(_ seconds: Double) -> Int64? {
        let ticks = seconds * 10_000_000
        guard ticks.isFinite, abs(ticks) < Double(Int64.max) else {
            AppLogger.library.error("Not reporting a position that isn't a time")
            return nil
        }
        return Int64(ticks)
    }

    func reportPlaybackStarted(itemId: String, positionSeconds: Double) async {
        guard let ticks = Self.positionTicks(positionSeconds) else { return }
        let sessionId = playSessionId(for: itemId)
        _ = await post("Sessions/Playing", body: [
            "ItemId": itemId,
            "PlaySessionId": sessionId,
            "PositionTicks": ticks,
            "IsPaused": false,
            "CanSeek": true,
        ])
    }

    func reportPlaybackProgress(itemId: String, positionSeconds: Double, isPaused: Bool) async {
        guard let ticks = Self.positionTicks(positionSeconds) else { return }
        let reached = await post("Sessions/Playing/Progress", body: [
            "ItemId": itemId,
            "PlaySessionId": playSessionId(for: itemId),
            "PositionTicks": ticks,
            "IsPaused": isPaused,
            "CanSeek": true,
        ])
        // A download keeps its own place too, so an offline watch resumes
        // where it stopped and reaches the server later.
        LibraryOfflineStore.shared.noteLocalPosition(itemId: itemId, seconds: positionSeconds, synced: reached)
        if reached {
            await LibraryWatchState.shared.progressReported(itemId: itemId, positionSeconds: positionSeconds)
        }
    }

    func reportPlaybackStopped(itemId: String, positionSeconds: Double) async {
        // Screens showing this item's progress reload once the server has
        // the new position, and a Play pressed meanwhile waits for it.
        await LibraryWatchState.shared.reportBegan(itemId: itemId)
        // The stop still goes (it ends the server's transcode); without a
        // time it carries no position rather than resetting the resume point.
        let ticks = Self.positionTicks(positionSeconds)
        var body: [String: Any] = ["ItemId": itemId, "PlaySessionId": playSessionId(for: itemId)]
        if let ticks { body["PositionTicks"] = ticks }
        let reached = await post("Sessions/Playing/Stopped", body: body)
        if ticks != nil {
            LibraryOfflineStore.shared.noteLocalPosition(itemId: itemId, seconds: positionSeconds, synced: reached)
        }
        if !reached, LibraryOfflineStore.shared.record(for: itemId) != nil {
            AppLogger.library.info("Offline: a download's position will be synced later")
        }
        Self.playSessions.withLock { _ = $0.removeValue(forKey: itemId) }
        await LibraryWatchState.shared.reportLanded(itemId: itemId)
    }

    /// Marks an item watched or unwatched. Watched also clears its resume
    /// point, so the next Play starts from the beginning: Jellyfin keeps the
    /// last position on an item it marks played (see
    /// `LibraryUserData.resumeSeconds`), which "Mark as Unwatched" or a
    /// server-side Resume list would otherwise bring back.
    func setPlayed(itemId: String, played: Bool) async throws {
        do {
            let userId = try await resolveUserId()
            try await sendState(path: "Users/\(userId)/PlayedItems/\(itemId)", set: played)
            if played { await clearServerResumePoint(itemId: itemId) }
            LibraryOfflineStore.shared.update(itemId: itemId) { record in
                record.item.userData.isPlayed = played
                if played { Self.clearResumePoint(of: &record.item.userData) }
                record.localPlayed = nil
                record.localPosition = played ? 0 : record.localPosition
            }
        } catch where Self.isUnreachable(error) && LibraryOfflineStore.shared.record(for: itemId) != nil {
            // Kept on the device until the server can hear it.
            LibraryOfflineStore.shared.update(itemId: itemId) { record in
                record.item.userData.isPlayed = played
                if played { Self.clearResumePoint(of: &record.item.userData) }
                record.localPlayed = played
                record.localPosition = 0
                record.localChangedAt = Date()
                record.needsSync = true
            }
        }
        await LibraryWatchState.shared.changed()
    }

    /// Zeroes the server's saved position for an item just marked watched.
    /// Best effort: the title is watched either way, and `resumeSeconds`
    /// ignores a position on a played item.
    private func clearServerResumePoint(itemId: String) async {
        do {
            try await syncUserData(itemId: itemId, positionSeconds: 0, played: true, lastPlayed: nil)
        } catch {
            AppLogger.library.error("Clearing a watched title's resume point failed: \(error.localizedDescription) (\(error.logCode, privacy: .public))")
        }
    }

    private static func clearResumePoint(of userData: inout LibraryUserData) {
        userData.playbackPositionTicks = 0
        userData.playedPercentage = nil
    }

    func setFavorite(itemId: String, favorite: Bool) async throws {
        let userId = try await resolveUserId()
        try await sendState(path: "Users/\(userId)/FavoriteItems/\(itemId)", set: favorite)
        await LibraryWatchState.shared.changed()
    }

    // MARK: - Downloads

    /// Whether this account may download at all (Jellyfin's per-user
    /// "Allow media downloading" policy). Items carry the same answer as
    /// `CanDownload`; this is for a show or season, which isn't a file.
    func downloadsAllowed() async throws -> Bool {
        struct JFUser: Decodable {
            struct Policy: Decodable { let EnableContentDownloading: Bool? }
            let Policy: Policy?
        }
        let userId = try await resolveUserId()
        let user: JFUser = try await get("Users/\(userId)")
        return user.Policy?.EnableContentDownloading ?? true
    }

    /// How `item` gets onto the device:
    /// - a Blu-ray disc as its image (decoded here, like a disc in the
    ///   Local library), with the plugin's object audio beside it when it
    ///   has some;
    /// - a film with object audio as the plugin's own video segments (joined
    ///   into one MP4) plus its audio scene, so it plays offline in the film
    ///   player exactly as it does streamed;
    /// - an MP4 or MOV AVFoundation plays as the original file;
    /// - anything else (MKV, WebM) as a server remux to MP4: the video copied
    ///   when Apple decodes its codec, the sound as AAC 5.1. The original
    ///   wouldn't play on the device at all.
    func downloadPlan(for item: LibraryItem, quality: LibraryStreamQuality = .original) async throws -> LibraryDownloadPlan {
        let userId = try await resolveUserId()
        let info: JFPlaybackInfo = try await get("Items/\(item.id)/PlaybackInfo", query: [
            .init(name: "userId", value: userId),
        ])
        let source = info.MediaSources?.first
        let mediaSourceId = source?.Id ?? item.id
        let streams = source?.MediaStreams ?? []
        let video = streams.first { $0.Type == "Video" }
        let videoCodec = video?.Codec?.lowercased()
        let audioCodecs = streams.filter { $0.Type == "Audio" }.compactMap { $0.Codec?.lowercased() }
        let containers = Set((source?.Container ?? "").lowercased().split(separator: ",").map(String.init))
        let textTracks = Self.subtitleTracks(in: source, itemId: item.id).filter(\.isText)
        let external = Set(streams.filter { $0.IsExternal == true }.compactMap(\.Index))

        let original = downloadRequest(itemId: item.id)
        if item.isBlurayDisc {
            return LibraryDownloadPlan(playback: .disc, mediaRequest: original, isRemux: false,
                                       expectedBytes: source?.Size, fileExtension: "iso",
                                       subtitleTracks: [], objectAudio: await hasAtmosObjects(itemId: item.id))
        }
        if await filmPlayerServes(itemId: item.id) {
            return LibraryDownloadPlan(playback: .film, mediaRequest: nil, isRemux: false,
                                       expectedBytes: source?.Size, fileExtension: "mp4",
                                       subtitleTracks: textTracks, objectAudio: true)
        }
        let appleContainer = !containers.isDisjoint(with: ["mp4", "mov", "m4v"])
        let appleVideo = ["h264", "hevc", "h265"].contains(videoCodec ?? "")
        let appleAudio = audioCodecs.allSatisfy { ["aac", "ac3", "eac3", "mp3", "alac"].contains($0) }
        if quality.videoBitrate == nil, appleContainer, appleVideo, appleAudio {
            // Embedded MP4 text tracks are read from the file itself.
            return LibraryDownloadPlan(playback: .video, mediaRequest: original, isRemux: false,
                                       expectedBytes: source?.Size, fileExtension: "mp4",
                                       subtitleTracks: textTracks.filter { external.contains($0.id) }, objectAudio: false)
        }
        // The sound follows the chosen format, converted only where the file's
        // own track wouldn't play.
        let sound = LibrarySoundPlanner.stream(source?.audioStreams ?? [], preference: .preferred, index: nil,
                                               quality: .original, videoBitrate: 0, linkBitrate: nil,
                                               besideObjects: false)
        let remux = Self.remuxURL(baseURL: baseURL, itemId: item.id, mediaSourceId: mediaSourceId,
                                  sourceVideoCodec: videoCodec, token: authHeaderToken, quality: quality, sound: sound)
        var request = URLRequest(url: remux)
        request.setValue(JellyfinClientIdentity.authorizationHeader(token: authHeaderToken), forHTTPHeaderField: "Authorization")
        // A capped level is encoded on demand: its size is the video's cap and
        // the sound over the runtime (a guide, the encode usually comes in
        // under), never the source's.
        let expected: Int64? = if let cap = quality.videoBitrate {
            DownloadChoice.estimate(bitsPerSecond: cap + (sound?.bitrate ?? 640_000), seconds: item.runtimeSeconds)
        } else {
            source?.Size
        }
        return LibraryDownloadPlan(playback: .video, mediaRequest: request, isRemux: true,
                                   expectedBytes: expected, fileExtension: "mp4",
                                   subtitleTracks: textTracks, objectAudio: false)
    }

    /// `Items/{id}/Download`: the original file, as stored on the server.
    /// Answers 403 when the account or the item may not be downloaded.
    nonisolated func downloadRequest(itemId: String) -> URLRequest {
        var request = URLRequest(url: baseURL.appending(path: "Items/\(itemId)/Download"))
        request.setValue(JellyfinClientIdentity.authorizationHeader(token: authHeaderToken), forHTTPHeaderField: "Authorization")
        return request
    }

    /// A progressive MP4 remux, the same parameters as `hlsStreamURL` but a
    /// single fragmented file (measured on the dev instance: an MKV with
    /// H.264 + E-AC-3 came back as H.264 copied + AAC, with an `mfra` index,
    /// so it seeks; FLAC and ALAC in MP4 play in AVFoundation too). No
    /// Content-Length: it is written as it is remuxed.
    static func remuxURL(baseURL: URL, itemId: String, mediaSourceId: String,
                         sourceVideoCodec: String?, token: String,
                         quality: LibraryStreamQuality = .original, sound: LibraryStreamSound? = nil) -> URL {
        // A capped level is always an H.264 encode (HEVC would keep HDR only
        // on some servers, see the Jellyfin notes); the original is copied.
        let copiesHEVC = quality.videoBitrate == nil && (sourceVideoCodec == "hevc" || sourceVideoCodec == "h265")
        let videoCodec = copiesHEVC ? "hevc" : "h264"
        var items: [URLQueryItem] = [
            .init(name: "static", value: "false"),
            .init(name: "MediaSourceId", value: mediaSourceId),
            .init(name: "DeviceId", value: JellyfinClientIdentity.deviceId),
            .init(name: "PlaySessionId", value: UUID().uuidString),
            .init(name: "VideoCodec", value: videoCodec),
            .init(name: "AllowVideoStreamCopy", value: quality.videoBitrate == nil ? "true" : "false"),
            .init(name: "VideoBitrate", value: String(quality.videoBitrate ?? 120_000_000)),
            .init(name: "hevc-rangetype", value: hevcRangeTypes),
        ]
        if let sound {
            items += sound.query
        } else {
            items += [
                .init(name: "AudioCodec", value: "aac"),
                .init(name: "TranscodingMaxAudioChannels", value: "6"),
                .init(name: "MaxAudioChannels", value: "6"),
                .init(name: "AudioBitrate", value: "640000"),
            ]
        }
        return baseURL.appending(path: "Videos/\(itemId)/stream.mp4").appending(queryItems: items)
    }

    /// One authenticated GET, the body as it came: artwork, subtitles and
    /// the plugin's files for a download.
    func data(path: String, query: [URLQueryItem] = [], timeout: TimeInterval = 60) async throws -> Data {
        var request = JellyfinHTTP(baseURL: baseURL,
            authorization: JellyfinClientIdentity.authorizationHeader(token: authHeaderToken))
            .request(path, query: ObjectAudioEdition.query(query, forPath: path))
        request.timeoutInterval = timeout
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard status == 200 else { throw JellyfinLibraryError.http(path: path, status: status) }
        return data
    }

    /// An artwork file for a download, at a size worth keeping.
    func artworkData(ownerId: String, kind: LibraryImageKind) async throws -> Data {
        let type = switch kind {
        case .primary: "Primary"
        case .backdrop: "Backdrop"
        case .logo: "Logo"
        case .thumb: "Thumb"
        }
        let width = kind == .backdrop ? 1920 : (kind == .logo ? 900 : 720)
        return try await data(path: "Items/\(ownerId)/Images/\(type)", query: [
            .init(name: "maxWidth", value: String(width)),
            .init(name: "quality", value: "90"),
        ])
    }

    /// Asks the plugin to decode a film's whole audio track into its cache
    /// (it otherwise decodes only what is played), and reports how far it is.
    func prepareObjectAudio(itemId: String) async {
        var request = URLRequest(url: baseURL.appending(path: "AtmosObjects/\(itemId)/Prepare")
            .appending(queryItems: [ObjectAudioEdition.queryItem]))
        request.httpMethod = "POST"
        request.setValue(JellyfinClientIdentity.authorizationHeader(token: authHeaderToken), forHTTPHeaderField: "Authorization")
        _ = try? await URLSession.shared.data(for: request)
    }

    /// The plugin's decode state: `ready` once the whole film is cached.
    func objectAudioState(itemId: String) async throws -> (state: String, progress: Double?) {
        struct State: Decodable {
            let state: String
            let progressSeconds: Double?
            let durationSeconds: Double?
        }
        let state: State = try await get("AtmosObjects/\(itemId)")
        let progress: Double? = if let done = state.progressSeconds, let total = state.durationSeconds, total > 0 {
            min(1, done / total)
        } else { nil }
        return (state.state, progress)
    }

    /// What the plugin knows about an item's Smooth Motion track
    /// (`GET SmoothMotion/{id}`): `ready` with its chunks, `running` with
    /// progress, `queued`, `failed`, `none` or `unsupported` with a reason.
    struct SmoothMotionServerTrack: Decodable, Sendable {
        let state: String
        let reason: String?
        let progress: Double?
        let chunkSeconds: Double?
        let chunks: Int?
        let frameRate: Double?
    }

    func smoothMotionTrack(itemId: String) async throws -> SmoothMotionServerTrack {
        try await get("SmoothMotion/\(itemId)")
    }

    /// One chunk of an item's Smooth Motion track: the track's header and
    /// `chunkSeconds` of its records, a track of its own.
    func smoothMotionChunk(itemId: String, index: Int) async throws -> Data {
        let path = "SmoothMotion/\(itemId)/Chunks/\(index)"
        var request = JellyfinHTTP(baseURL: baseURL,
            authorization: JellyfinClientIdentity.authorizationHeader(token: authHeaderToken))
            .request(path, query: [])
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard status == 200 else { throw JellyfinLibraryError.http(path: "SmoothMotion", status: status) }
        return data
    }

    /// Hands the server a download's watch state from the device. Jellyfin
    /// 10.9+ takes it in one call; older servers have the per-user path.
    func syncUserData(itemId: String, positionSeconds: Double, played: Bool, lastPlayed: Date?) async throws {
        let userId = try await resolveUserId()
        var body: [String: Any] = ["Played": played]
        if let ticks = Self.positionTicks(positionSeconds) { body["PlaybackPositionTicks"] = ticks }
        if let lastPlayed {
            body["LastPlayedDate"] = ISO8601DateFormatter().string(from: lastPlayed)
        }
        for path in ["UserItems/\(itemId)/UserData", "Users/\(userId)/Items/\(itemId)/UserData"] {
            var request = URLRequest(url: baseURL.appending(path: path).appending(queryItems: [.init(name: "userId", value: userId)]))
            request.httpMethod = "POST"
            request.setValue(JellyfinClientIdentity.authorizationHeader(token: authHeaderToken), forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (_, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            if (200..<300).contains(status) { return }
            if status != 404 { throw JellyfinLibraryError.http(path: path, status: status) }
        }
        throw JellyfinLibraryError.http(path: "UserData", status: 404)
    }

    // MARK: - User resolution (API-key fallback)

    /// A signed-in session already knows its user id; API-key mode has to
    /// ask the server which users exist and pick one (the first — Jellyfin
    /// servers configured this way are typically single-user).
    func resolveUserId() async throws -> String {
        if let fixedUserId { return fixedUserId }
        if let cachedUserId { return cachedUserId }
        struct JFUser: Decodable { let Id: String }
        let users: [JFUser] = try await get("Users")
        guard let first = users.first else { throw JellyfinLibraryError.noSuchUser }
        cachedUserId = first.Id
        return first.Id
    }

    // MARK: - Transport

    /// Every list endpoint (as opposed to the single-item
    /// `Users/{id}/Items/{id}`) omits `Overview` and `Genres` unless asked
    /// for — confirmed directly against the dev instance: a shelf/search
    /// item came back with `Genres: null` and no `Overview` key at all,
    /// which would otherwise leave every hero/shelf card's overview blank
    /// and its genre chips empty. Every `fetchItems`/`fetchLatestItems` call
    /// asks for both so home/search/similar don't need a follow-up
    /// `item(id:)` just to show a synopsis.
    private static let listFields = URLQueryItem(name: "Fields", value: "Overview,Genres,CanDownload")

    /// The same server and credentials for calls outside this file's own
    /// DTOs (the server-admin requests in `IntroSkipperSetup`).
    nonisolated var http: JellyfinHTTP {
        JellyfinHTTP(baseURL: baseURL, authorization: JellyfinClientIdentity.authorizationHeader(token: authHeaderToken))
    }

    private func fetchItems(path: String, query: [URLQueryItem]) async throws -> [LibraryItem] {
        let page: JFPage = try await get(path, query: query + [Self.listFields])
        return page.Items.map(LibraryItem.init)
    }

    /// `Users/{id}/Items/Latest` is the one item-listing endpoint that
    /// doesn't share the `{"Items": [...]}` envelope every other one uses —
    /// confirmed directly against the dev instance, it's a bare JSON array.
    /// Decoding it as `JFPage` throws a "found an array, expected a
    /// dictionary" error, so it gets its own fetch.
    private func fetchLatestItems(userId: String, query: [URLQueryItem]) async throws -> [LibraryItem] {
        let items: [JFItem] = try await get("Users/\(userId)/Items/Latest", query: query + [Self.listFields])
        return items.map(LibraryItem.init)
    }

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        var request = JellyfinHTTP(baseURL: baseURL,
            authorization: JellyfinClientIdentity.authorizationHeader(token: authHeaderToken))
            .request(path, query: ObjectAudioEdition.query(query, forPath: path))
        // Short while the server is known to be away, so offline screens
        // don't each wait out a full timeout before showing downloads.
        request.timeoutInterval = LibraryConnectivity.seemsOffline ? 4 : 20
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch where Self.isUnreachable(error) {
            LibraryConnectivity.unreachable()
            throw error
        }
        LibraryConnectivity.reachable()
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard status == 200 else { throw JellyfinLibraryError.http(path: path, status: status) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// A failure that means the server can't be reached at all (no network,
    /// server down, tailnet off), as opposed to one it answered.
    static func isUnreachable(_ error: Error) -> Bool {
        guard let error = error as? URLError else { return false }
        switch error.code {
        case .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
             .timedOut, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
            return true
        default:
            return false
        }
    }

    private func get<T: Decodable>(_ path: String, as type: T.Type) async throws -> T {
        try await get(path, query: [])
    }

    /// True when the server took the report.
    @discardableResult
    private func post(_ path: String, body: [String: Any]) async -> Bool {
        var request = URLRequest(url: baseURL.appending(path: path))
        request.httpMethod = "POST"
        request.setValue(JellyfinClientIdentity.authorizationHeader(token: authHeaderToken), forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            if !(200..<300).contains(status) {
                AppLogger.library.error("Progress report to \(path, privacy: .public) was refused (HTTP \(status, privacy: .public))")
            }
            return (200..<300).contains(status)
        } catch {
            AppLogger.library.error("Progress report to \(path, privacy: .public) failed: \(error.localizedDescription) (\(error.logCode, privacy: .public))")
            return false
        }
    }

    private func sendState(path: String, set: Bool) async throws {
        var request = URLRequest(url: baseURL.appending(path: path))
        request.httpMethod = set ? "POST" : "DELETE"
        request.setValue(JellyfinClientIdentity.authorizationHeader(token: authHeaderToken), forHTTPHeaderField: "Authorization")
        let (_, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard status == 200 || status == 204 else { throw JellyfinLibraryError.http(path: path, status: status) }
    }
}
