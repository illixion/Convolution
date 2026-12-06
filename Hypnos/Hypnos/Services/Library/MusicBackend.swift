/*
 Hypnos - Music backend abstraction & active backend router (`MusicService`).

 Decouples the Music UI, catalog, search store, and gapless playback engine from Jellyfin so
 the first-party local macOS SQLite backend and the Jellyfin backend share one contract.
 */

import AudioToolbox
import Foundation
import Observation

struct MusicLyricCue: Sendable, Hashable {
    /// Seconds into the song.
    let start: Double
    let end: Double
    /// The characters of the line this cue covers.
    let range: Range<Int>
}

struct MusicLyricLine: Sendable, Hashable, Identifiable {
    let id: Int
    /// Nil on unsynchronised lyrics.
    let start: Double?
    let text: String
    let cues: [MusicLyricCue]
}

struct MusicLyrics: Sendable, Hashable {
    let lines: [MusicLyricLine]
    var isSynced: Bool { lines.contains { $0.start != nil } }
}

enum MusicServerError: LocalizedError {
    case signInRequired
    case notAdministrator

    var errorDescription: String? {
        switch self {
        case .signInRequired:
            String(localized: "Sign in to Jellyfin with your account in Settings. An API key can't change playlists or ratings.", comment: "Jellyfin error")
        case .notAdministrator:
            String(localized: "Only a Jellyfin administrator can edit music details.", comment: "Jellyfin error")
        }
    }
}

/// Editable metadata for a local track or album.
struct LocalMusicTrackEdit: Sendable, Equatable {
    var title: String
    var sortTitle: String
    var artist: String
    var albumArtist: String
    var album: String
    var composer: String
    var genre: String
    var year: Int?
    var trackNumber: Int?
    var discNumber: Int?
    var isCompilation: Bool
    var comment: String
    var lyrics: String
}

/// Which backend powers the Music section when both Local and Jellyfin are available.
enum MusicBackendChoice: String, CaseIterable, Identifiable, Sendable {
    case local
    case jellyfin

    var id: Self { self }

    var title: String {
        switch self {
        case .local: String(localized: "Local Mac Library", comment: "Music backend source")
        case .jellyfin: String(localized: "Jellyfin", comment: "Music backend source")
        }
    }
}

/// Common interface implemented by `LocalMusicBackend` and `JellyfinMusicBackend`.
protocol MusicBackend: Sendable {
    var configurationKey: String { get }
    var isLocal: Bool { get }
    var hasUserSession: Bool { get }
    var supportsPlaylists: Bool { get }
    var supportsSmartPlaylists: Bool { get }
    var supportsMetadataEdit: Bool { get }
    var supportsImport: Bool { get }

    func musicPage(_ request: MusicRequest, start: Int, limit: Int) async throws -> JellyfinMusicPage
    func musicItem(id: String) async throws -> JellyfinMusicItem
    func musicItems(ids: [String]) async throws -> [JellyfinMusicItem]
    func musicSearchPage(kind: MusicSearchKind, start: Int, limit: Int) async throws -> (docs: [MusicSearchDoc], total: Int)
    func musicInstantMix(id: String, limit: Int) async throws -> [JellyfinMusicItem]
    func autoplayTracks(seededBy recentItems: [JellyfinMusicItem], excluding excludedIDs: Set<String>, limit: Int) async throws -> [JellyfinMusicItem]

    func setFavorite(itemId: String, favorite: Bool) async throws
    func setMusicRating(id: String, stars: Int?) async throws
    func musicLyrics(id: String) async throws -> MusicLyrics?

    func musicPlaylists() async throws -> [JellyfinMusicItem]
    @discardableResult
    func createMusicPlaylist(name: String, itemIDs: [String]) async throws -> String
    func addToMusicPlaylist(id: String, itemIDs: [String]) async throws
    func removeFromMusicPlaylist(id: String, entryIDs: [String]) async throws
    func moveMusicPlaylistItem(playlistID: String, entryID: String, to index: Int) async throws
    func renameMusicPlaylist(id: String, name: String) async throws
    func deleteMusicPlaylist(id: String) async throws

    func smartPlaylistSpec(id: String) async throws -> MusicSmartPlaylistSpec?
    @discardableResult
    func createSmartPlaylist(name: String, spec: MusicSmartPlaylistSpec) async throws -> String
    func updateSmartPlaylist(id: String, name: String, spec: MusicSmartPlaylistSpec) async throws
    func previewSmartPlaylist(spec: MusicSmartPlaylistSpec) async throws -> [JellyfinMusicItem]

    func streamLocation(for item: JellyfinMusicItem, fallback: Bool) -> MusicStreamLocation?
    func artworkURL(for item: JellyfinMusicItem, maxWidth: Int) -> URL?

    func reportPlaybackStarted(item: JellyfinMusicItem, sessionID: String) async -> MusicPlayState?
    func reportPlaybackProgress(item: JellyfinMusicItem, sessionID: String, seconds: Double, isPaused: Bool) async
    func reportPlaybackStopped(item: JellyfinMusicItem, sessionID: String, seconds: Double, countedListen: Bool, restoring: MusicPlayState?) async

    func isAdministrator() async -> Bool
    func localEditableMetadata(id: String) async throws -> LocalMusicTrackEdit?
    func saveLocalMetadata(id: String, edit: LocalMusicTrackEdit, reorganize: Bool, artworkData: Data?) async throws
}

extension MusicBackend {
    func musicPage(_ request: MusicRequest, start: Int) async throws -> JellyfinMusicPage {
        try await musicPage(request, start: start, limit: 60)
    }

    func smartPlaylistSpec(id: String) async throws -> MusicSmartPlaylistSpec? { nil }
    func createSmartPlaylist(name: String, spec: MusicSmartPlaylistSpec) async throws -> String {
        throw MusicServerError.notAdministrator
    }
    func updateSmartPlaylist(id: String, name: String, spec: MusicSmartPlaylistSpec) async throws {
        throw MusicServerError.notAdministrator
    }
    func previewSmartPlaylist(spec: MusicSmartPlaylistSpec) async throws -> [JellyfinMusicItem] { [] }
    func localEditableMetadata(id: String) async throws -> LocalMusicTrackEdit? { nil }
    func saveLocalMetadata(id: String, edit: LocalMusicTrackEdit, reorganize: Bool, artworkData: Data?) async throws {}
}

/// Wraps the existing `JellyfinLibrary` music APIs behind `MusicBackend`.
struct JellyfinMusicBackend: MusicBackend {
    let library: JellyfinLibrary
    let baseURL: URL
    let token: String
    let userID: String?
    let configurationKey: String

    var isLocal: Bool { false }
    var hasUserSession: Bool { library.hasUserSession }
    var supportsPlaylists: Bool { hasUserSession }
    var supportsSmartPlaylists: Bool { false }
    var supportsMetadataEdit: Bool { true }
    var supportsImport: Bool { false }

    func musicPage(_ request: MusicRequest, start: Int, limit: Int) async throws -> JellyfinMusicPage {
        try await library.musicPage(request, start: start, limit: limit)
    }

    func musicItem(id: String) async throws -> JellyfinMusicItem {
        try await library.musicItem(id: id)
    }

    func musicItems(ids: [String]) async throws -> [JellyfinMusicItem] {
        try await library.musicItems(ids: ids)
    }

    func musicSearchPage(kind: MusicSearchKind, start: Int, limit: Int) async throws -> (docs: [MusicSearchDoc], total: Int) {
        try await library.musicSearchPage(kind: kind, start: start, limit: limit)
    }

    func musicInstantMix(id: String, limit: Int) async throws -> [JellyfinMusicItem] {
        try await library.musicInstantMix(id: id, limit: limit)
    }

    func autoplayTracks(seededBy recentItems: [JellyfinMusicItem], excluding excludedIDs: Set<String>, limit: Int) async throws -> [JellyfinMusicItem] {
        if let seed = recentItems.last {
            let mix = try await library.musicInstantMix(id: seed.id, limit: max(limit * 2, 30))
            let filtered = mix.filter { !excludedIDs.contains($0.id) }
            if !filtered.isEmpty { return Array(filtered.prefix(limit)) }
        }
        var fallback = MusicRequest(section: .songs, playbackSongs: true, randomOrder: true)
        fallback.sort = .random
        let page = try await library.musicPage(fallback, start: 0, limit: limit)
        return page.Items.filter { !excludedIDs.contains($0.id) }
    }

    func setFavorite(itemId: String, favorite: Bool) async throws {
        try await library.setFavorite(itemId: itemId, favorite: favorite)
    }

    func setMusicRating(id: String, stars: Int?) async throws {
        try await library.setMusicRating(id: id, stars: stars)
    }

    func musicLyrics(id: String) async throws -> MusicLyrics? {
        try await library.musicLyrics(id: id)
    }

    func musicPlaylists() async throws -> [JellyfinMusicItem] {
        try await library.musicPlaylists()
    }

    @discardableResult
    func createMusicPlaylist(name: String, itemIDs: [String]) async throws -> String {
        try await library.createMusicPlaylist(name: name, itemIDs: itemIDs)
    }

    func addToMusicPlaylist(id: String, itemIDs: [String]) async throws {
        try await library.addToMusicPlaylist(id: id, itemIDs: itemIDs)
    }

    func removeFromMusicPlaylist(id: String, entryIDs: [String]) async throws {
        try await library.removeFromMusicPlaylist(id: id, entryIDs: entryIDs)
    }

    func moveMusicPlaylistItem(playlistID: String, entryID: String, to index: Int) async throws {
        try await library.moveMusicPlaylistItem(playlistID: playlistID, entryID: entryID, to: index)
    }

    func renameMusicPlaylist(id: String, name: String) async throws {
        try await library.renameMusicPlaylist(id: id, name: name)
    }

    func deleteMusicPlaylist(id: String) async throws {
        try await library.deleteMusicPlaylist(id: id)
    }

    func streamLocation(for item: JellyfinMusicItem, fallback: Bool) -> MusicStreamLocation? {
        let source: MusicSongFile.Source = fallback || !MusicContainer.streams(item.Container) ? .flacTranscode : .original
        let url = MusicSongFiles.url(for: item.Id, source: source, base: baseURL, token: token)
        let hint = source == .original ? MusicContainer.typeHint(item.Container) : kAudioFileFLACType
        return .remote(url, source: source, typeHint: hint)
    }

    func artworkURL(for item: JellyfinMusicItem, maxWidth: Int) -> URL? {
        let imageID = item.ImageTags?["Primary"] != nil ? item.Id : item.AlbumId
        guard let imageID, let tag = item.ImageTags?["Primary"] ?? item.AlbumPrimaryImageTag else { return nil }
        var c = URLComponents(url: baseURL.appendingPathComponent("Items/\(imageID)/Images/Primary"), resolvingAgainstBaseURL: false)
        c?.queryItems = [
            URLQueryItem(name: "tag", value: tag),
            URLQueryItem(name: "maxWidth", value: String(maxWidth)),
            URLQueryItem(name: "ApiKey", value: token)
        ]
        return c?.url
    }

    func reportPlaybackStarted(item: JellyfinMusicItem, sessionID: String) async -> MusicPlayState? {
        let before = await JellyfinMusicSession.readPlayState(base: baseURL, token: token, userID: userID, itemID: item.Id)
        let payload: [String: Any] = ["ItemId": item.Id, "PlaySessionId": sessionID, "PositionTicks": 0, "IsPaused": false, "CanSeek": true]
        await JellyfinMusicSession.deliverReport(path: "Sessions/Playing", payload: payload, base: baseURL, token: token, userID: userID, itemID: item.Id, restoring: nil)
        return before
    }

    func reportPlaybackProgress(item: JellyfinMusicItem, sessionID: String, seconds: Double, isPaused: Bool) async {
        let ticks = Int64(max(0, seconds) * 10_000_000)
        let payload: [String: Any] = ["ItemId": item.Id, "PlaySessionId": sessionID, "PositionTicks": ticks, "IsPaused": isPaused, "CanSeek": true]
        await JellyfinMusicSession.deliverReport(path: "Sessions/Playing/Progress", payload: payload, base: baseURL, token: token, userID: userID, itemID: item.Id, restoring: nil)
    }

    func reportPlaybackStopped(item: JellyfinMusicItem, sessionID: String, seconds: Double, countedListen: Bool, restoring: MusicPlayState?) async {
        let ticks = Int64(max(0, seconds) * 10_000_000)
        let payload: [String: Any] = ["ItemId": item.Id, "PlaySessionId": sessionID, "PositionTicks": ticks]
        await JellyfinMusicSession.deliverReport(path: "Sessions/Playing/Stopped", payload: payload, base: baseURL, token: token, userID: userID, itemID: item.Id, restoring: countedListen ? nil : restoring)
    }

    func isAdministrator() async -> Bool {
        (try? await library.isAdministrator()) ?? false
    }
}

/// Central router for the active music backend.
@MainActor @Observable
final class MusicService {
    static let shared = MusicService()

    private static let choiceKey = "music.backendChoice"

    private(set) var preferredChoice: MusicBackendChoice = MusicBackendChoice(
        rawValue: HypnosDefaults.store.string(forKey: choiceKey) ?? ""
    ) ?? .local

    /// Registered by `LocalMusicLibraryManager` on macOS (or nil on other platforms until a local library is configured).
    var localBackendProvider: (() -> (any MusicBackend)?)?
    var jellyfinBackendProvider: (() -> JellyfinMusicBackend?)?
    private(set) var revision = 0

    private init() {}

    func setPreferredChoice(_ choice: MusicBackendChoice) {
        preferredChoice = choice
        HypnosDefaults.store.set(choice.rawValue, forKey: Self.choiceKey)
        revision += 1
    }

    func notifyChanged() {
        revision += 1
    }

    var localBackend: (any MusicBackend)? { localBackendProvider?() }
    var jellyfinBackend: JellyfinMusicBackend? { jellyfinBackendProvider?() }

    var hasLocal: Bool { localBackend != nil }
    var hasJellyfin: Bool { jellyfinBackend != nil }

    var current: (any MusicBackend)? {
        switch preferredChoice {
        case .local:
            return localBackend ?? jellyfinBackend
        case .jellyfin:
            return jellyfinBackend ?? localBackend
        }
    }

    var isAvailable: Bool { current != nil }
    var isUsingLocal: Bool { current?.isLocal == true }

    var configurationKey: String {
        "\(preferredChoice.rawValue)|\(current?.configurationKey ?? "none")"
    }
}
