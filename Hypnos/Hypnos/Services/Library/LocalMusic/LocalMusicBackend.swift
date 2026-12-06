/*
 Hypnos - Local Music: `MusicBackend` implementation backed by `LocalMusicStore`.
 */

import AudioToolbox
import Foundation

struct LocalMusicBackend: MusicBackend {
    let store: LocalMusicStore
    let rootURL: URL

    var configurationKey: String { "local:\(rootURL.path)" }
    var isLocal: Bool { true }
    var hasUserSession: Bool { true }
    var supportsPlaylists: Bool { true }
    var supportsSmartPlaylists: Bool { true }
    var supportsMetadataEdit: Bool { true }
    var supportsImport: Bool { true }

    func musicPage(_ request: MusicRequest, start: Int, limit: Int) async throws -> JellyfinMusicPage {
        try await store.musicPage(request, start: start, limit: limit)
    }

    func musicItem(id: String) async throws -> JellyfinMusicItem {
        try await store.musicItem(id: id)
    }

    func musicItems(ids: [String]) async throws -> [JellyfinMusicItem] {
        try await store.musicItems(ids: ids)
    }

    func musicSearchPage(kind: MusicSearchKind, start: Int, limit: Int) async throws -> (docs: [MusicSearchDoc], total: Int) {
        try await store.musicSearchPage(kind: kind, start: start, limit: limit)
    }

    func musicInstantMix(id: String, limit: Int) async throws -> [JellyfinMusicItem] {
        try await store.instantMix(id: id, limit: limit)
    }

    func autoplayTracks(seededBy recentItems: [JellyfinMusicItem], excluding excludedIDs: Set<String>, limit: Int) async throws -> [JellyfinMusicItem] {
        try await store.autoplayTracks(seededBy: recentItems, excluding: excludedIDs, limit: limit)
    }

    func setFavorite(itemId: String, favorite: Bool) async throws {
        try await store.setFavorite(trackID: itemId, favorite: favorite)
    }

    func setMusicRating(id: String, stars: Int?) async throws {
        try await store.setRating(trackID: id, stars: stars)
    }

    func musicLyrics(id: String) async throws -> MusicLyrics? {
        try await store.lyrics(trackID: id)
    }

    func musicPlaylists() async throws -> [JellyfinMusicItem] {
        try await store.musicPlaylists()
    }

    @discardableResult
    func createMusicPlaylist(name: String, itemIDs: [String]) async throws -> String {
        try MutationPolicy.require()
        return try await store.createPlaylist(name: name, itemIDs: itemIDs)
    }

    func addToMusicPlaylist(id: String, itemIDs: [String]) async throws {
        try MutationPolicy.require()
        try await store.addToPlaylist(id: id, itemIDs: itemIDs)
    }

    func removeFromMusicPlaylist(id: String, entryIDs: [String]) async throws {
        try MutationPolicy.require()
        try await store.removeFromPlaylist(id: id, entryIDs: entryIDs)
    }

    func moveMusicPlaylistItem(playlistID: String, entryID: String, to index: Int) async throws {
        try MutationPolicy.require()
        try await store.movePlaylistItem(playlistID: playlistID, entryID: entryID, to: index)
    }

    func renameMusicPlaylist(id: String, name: String) async throws {
        try MutationPolicy.require()
        try await store.renamePlaylist(id: id, name: name)
    }

    func deleteMusicPlaylist(id: String) async throws {
        try MutationPolicy.require()
        try await store.deletePlaylist(id: id)
    }

    func smartPlaylistSpec(id: String) async throws -> MusicSmartPlaylistSpec? {
        try await store.smartPlaylistSpec(id: id)
    }

    @discardableResult
    func createSmartPlaylist(name: String, spec: MusicSmartPlaylistSpec) async throws -> String {
        try MutationPolicy.require()
        return try await store.createSmartPlaylist(name: name, spec: spec)
    }

    func updateSmartPlaylist(id: String, name: String, spec: MusicSmartPlaylistSpec) async throws {
        try MutationPolicy.require()
        try await store.updateSmartPlaylist(id: id, name: name, spec: spec)
    }

    func previewSmartPlaylist(spec: MusicSmartPlaylistSpec) async throws -> [JellyfinMusicItem] {
        try await store.evaluateSmartPlaylist(spec)
    }

    func streamLocation(for item: JellyfinMusicItem, fallback: Bool) -> MusicStreamLocation? {
        // Resolve relative path synchronously via a cached lookup or direct file URL if available;
        // fallback is handled by resolving asynchronously if needed, but `LocalMusicPathCache` keeps
        // a synchronous map of trackID -> URL populated when items are loaded, or we resolve via semaphore-free lookup.
        if let url = LocalMusicPathCache.shared.url(for: item.Id, rootURL: rootURL) {
            return .localFile(url, typeHint: MusicContainer.typeHint(item.Container))
        }
        return nil
    }

    func artworkURL(for item: JellyfinMusicItem, maxWidth: Int) -> URL? {
        guard let rel = item.ImageTags?["Primary"] ?? item.AlbumPrimaryImageTag else { return nil }
        return rootURL.appendingPathComponent(rel)
    }

    func reportPlaybackStarted(item: JellyfinMusicItem, sessionID: String) async -> MusicPlayState? {
        nil
    }

    func reportPlaybackProgress(item: JellyfinMusicItem, sessionID: String, seconds: Double, isPaused: Bool) async {}

    func reportPlaybackStopped(item: JellyfinMusicItem, sessionID: String, seconds: Double, countedListen: Bool, restoring: MusicPlayState?) async {
        try? await store.recordListen(trackID: item.Id, counted: countedListen)
    }

    func isAdministrator() async -> Bool { true }

    func localEditableMetadata(id: String) async throws -> LocalMusicTrackEdit? {
        try await store.editableMetadata(id: id)
    }

    func saveLocalMetadata(id: String, edit: LocalMusicTrackEdit, reorganize: Bool, artworkData: Data?) async throws {
        try MutationPolicy.require()
        let updated = try await store.applyMetadataEdit(id: id, edit: edit)
        let config = MusicOrganizationConfig.load()
        var currentRel = updated.relativePath
        var currentArt = updated.artworkPath

        if reorganize {
            let currentURL = rootURL.appendingPathComponent(currentRel)
            let fields = MusicTemplateFields(
                albumArtist: updated.albumArtist,
                artist: updated.artist,
                album: updated.album,
                year: updated.year,
                discNumber: updated.discNumber,
                discTotal: updated.discTotal,
                trackNumber: updated.trackNumber,
                title: updated.title,
                genre: updated.genre.isEmpty ? nil : updated.genre,
                ext: currentURL.pathExtension.lowercased(),
                isCompilation: updated.isCompilation
            )
            let desiredRel = MusicOrganizationTemplate.renderRelativePath(config: config, fields: fields)
            let resolved = MusicOrganizationTemplate.resolveUniqueURL(root: rootURL, relativePath: desiredRel, ignoring: currentURL)
            if resolved.relativePath != currentRel, FileManager.default.fileExists(atPath: currentURL.path) {
                try FileManager.default.createDirectory(at: resolved.url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: currentURL, to: resolved.url)
                currentRel = resolved.relativePath
            }
        }

        if let artworkData {
            let artName = MusicOrganizationTemplate.sanitizedArtworkFilename(config.albumArtFilename)
            let albumDir = rootURL.appendingPathComponent(currentRel).deletingLastPathComponent()
            let artURL = albumDir.appendingPathComponent(artName)
            if LocalMusicMetadata.exportArtworkAsJPEG(data: artworkData, to: artURL, quality: config.artworkJPEGQuality),
               let relArt = LocalMusicImporter.relativePath(of: artURL, under: rootURL) {
                currentArt = relArt
                try await store.updateArtworkForAlbum(albumID: updated.albumID, artworkRelativePath: relArt)
                await MainActor.run { MusicArtworkStore.shared.invalidate(url: artURL) }
            }
        }

        try await store.updatePathAndArtwork(trackID: id, relativePath: currentRel, artworkRelativePath: currentArt)
    }
}

/// Thread-safe synchronous path lookup for `LocalMusicBackend.streamLocation(for:fallback:)`.
/// Populated whenever tracks are fetched from `LocalMusicStore`.
final class LocalMusicPathCache: @unchecked Sendable {
    static let shared = LocalMusicPathCache()
    private let lock = NSLock()
    private var relativePaths: [String: String] = [:]

    func set(relativePath: String, for trackID: String) {
        lock.withLock { relativePaths[trackID] = relativePath }
    }

    func url(for trackID: String, rootURL: URL) -> URL? {
        let rel = lock.withLock { relativePaths[trackID] }
        return rel.map { rootURL.appendingPathComponent($0) }
    }
}
