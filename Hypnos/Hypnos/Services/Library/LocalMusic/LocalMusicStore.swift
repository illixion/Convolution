/*
 Hypnos - Local Music: SQLite-backed catalog, user state, playlists, smart playlists,
 autoplay scorer, and durable import history.

 Tracks receive opaque UUIDs that survive managed moves, retags, and external file moves
 (reconciled by `content_fingerprint`). User state (favorites, ratings, play counts, last
 played, playlists) is stored separately from file paths so metadata edits never lose history.
 */

import CryptoKit
import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

enum LocalMusicStoreError: LocalizedError {
    case openFailed(String)
    case queryFailed(String)
    case notFound

    var errorDescription: String? {
        switch self {
        case .openFailed(let msg): "Music database failed to open: \(msg)"
        case .queryFailed(let msg): "Music database error: \(msg)"
        case .notFound: String(localized: "Item not found in local music library.")
        }
    }
}

struct LocalMusicLibraryStats: Sendable, Equatable {
    var tracks: Int
    var albums: Int
    var artists: Int
    var playlists: Int
    var missing: Int
}

struct LocalMusicTrackRecord: Sendable {
    var id: String
    var relativePath: String
    var fileSize: Int64
    var mtime: Double
    var contentFingerprint: String
    var title: String
    var sortTitle: String
    var artist: String
    var albumArtist: String
    var album: String
    var albumID: String
    var artistID: String
    var composer: String
    var genre: String
    var year: Int?
    var trackNumber: Int?
    var trackTotal: Int?
    var discNumber: Int?
    var discTotal: Int?
    var isCompilation: Bool
    var durationSeconds: Double
    var container: String
    var codec: String
    var sampleRate: Int?
    var bitDepth: Int?
    var bitrate: Int?
    var channels: Int?
    var replayGainTrackDB: Double?
    var replayGainAlbumDB: Double?
    var lyrics: String?
    var comment: String?
    var dateAdded: String
    var artworkPath: String?
    var missing: Bool
    // User state
    var isFavorite: Bool
    var rating: Double?
    var playCount: Int
    var lastPlayed: String?
}

actor LocalMusicStore {
    let databaseURL: URL
    nonisolated(unsafe) private var db: OpaquePointer?

    init(databaseURL: URL) throws {
        self.databaseURL = databaseURL
        let dir = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(databaseURL.path, &handle, flags, nil) != SQLITE_OK {
            let msg = handle.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "unknown error"
            sqlite3_close(handle)
            throw LocalMusicStoreError.openFailed(msg)
        }
        self.db = handle
        try Self.exec(db: handle, "PRAGMA journal_mode = WAL;")
        try Self.exec(db: handle, "PRAGMA foreign_keys = ON;")
        try Self.createSchema(db: handle)
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    // MARK: - Schema

    private static func createSchema(db: OpaquePointer?) throws {
        try exec(db: db, """
        CREATE TABLE IF NOT EXISTS tracks (
            id TEXT PRIMARY KEY,
            relative_path TEXT NOT NULL UNIQUE,
            file_size INTEGER NOT NULL,
            mtime REAL NOT NULL,
            content_fingerprint TEXT NOT NULL,
            title TEXT NOT NULL,
            sort_title TEXT NOT NULL,
            artist TEXT NOT NULL,
            album_artist TEXT NOT NULL,
            album TEXT NOT NULL,
            album_id TEXT NOT NULL,
            artist_id TEXT NOT NULL,
            composer TEXT NOT NULL DEFAULT '',
            genre TEXT NOT NULL DEFAULT '',
            year INTEGER,
            track_number INTEGER,
            track_total INTEGER,
            disc_number INTEGER,
            disc_total INTEGER,
            is_compilation INTEGER NOT NULL DEFAULT 0,
            duration_seconds REAL NOT NULL DEFAULT 0,
            container TEXT NOT NULL DEFAULT '',
            codec TEXT NOT NULL DEFAULT '',
            sample_rate INTEGER,
            bit_depth INTEGER,
            bitrate INTEGER,
            channels INTEGER,
            replay_gain_track_db REAL,
            replay_gain_album_db REAL,
            lyrics TEXT,
            comment TEXT,
            date_added TEXT NOT NULL,
            artwork_path TEXT,
            missing INTEGER NOT NULL DEFAULT 0
        );
        CREATE INDEX IF NOT EXISTS idx_tracks_album_id ON tracks(album_id);
        CREATE INDEX IF NOT EXISTS idx_tracks_artist_id ON tracks(artist_id);
        CREATE INDEX IF NOT EXISTS idx_tracks_genre ON tracks(genre);
        CREATE INDEX IF NOT EXISTS idx_tracks_date_added ON tracks(date_added);
        CREATE INDEX IF NOT EXISTS idx_tracks_fingerprint ON tracks(content_fingerprint);

        CREATE TABLE IF NOT EXISTS track_user_state (
            track_id TEXT PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE,
            is_favorite INTEGER NOT NULL DEFAULT 0,
            rating REAL,
            play_count INTEGER NOT NULL DEFAULT 0,
            last_played TEXT,
            skip_count INTEGER NOT NULL DEFAULT 0
        );

        CREATE TABLE IF NOT EXISTS playlists (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            date_created TEXT NOT NULL,
            date_modified TEXT NOT NULL,
            is_smart INTEGER NOT NULL DEFAULT 0,
            smart_rules_json TEXT
        );

        CREATE TABLE IF NOT EXISTS playlist_entries (
            entry_id TEXT PRIMARY KEY,
            playlist_id TEXT NOT NULL REFERENCES playlists(id) ON DELETE CASCADE,
            track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
            position INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_playlist_entries_pid_pos ON playlist_entries(playlist_id, position);

        CREATE TABLE IF NOT EXISTS import_history (
            id TEXT PRIMARY KEY,
            started_at TEXT NOT NULL,
            source_path TEXT NOT NULL,
            dest_path TEXT NOT NULL,
            track_id TEXT,
            status TEXT NOT NULL,
            error TEXT
        );
        """)
    }

    // MARK: - Deterministic IDs

    static func albumID(albumArtist: String, album: String, isCompilation: Bool) -> String {
        let keyArtist = isCompilation ? "__compilations__" : albumArtist.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let keyAlbum = album.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return "la-" + shortHash("\(keyArtist)|\(keyAlbum)")
    }

    static func artistID(name: String) -> String {
        "lar-" + shortHash(name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func genreID(name: String) -> String {
        "lg-" + shortHash(name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func shortHash(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Stats & Lookup

    func stats() throws -> LocalMusicLibraryStats {
        let tracks = try scalarInt("SELECT COUNT(*) FROM tracks WHERE missing = 0;")
        let albums = try scalarInt("SELECT COUNT(DISTINCT album_id) FROM tracks WHERE missing = 0;")
        let artists = try scalarInt("SELECT COUNT(DISTINCT artist_id) FROM tracks WHERE missing = 0;")
        let playlists = try scalarInt("SELECT COUNT(*) FROM playlists;")
        let missing = try scalarInt("SELECT COUNT(*) FROM tracks WHERE missing = 1;")
        return LocalMusicLibraryStats(tracks: tracks, albums: albums, artists: artists, playlists: playlists, missing: missing)
    }

    func existingRelativePaths() throws -> [String: (id: String, fileSize: Int64, mtime: Double, fingerprint: String)] {
        let stmt = try prepare("SELECT id, relative_path, file_size, mtime, content_fingerprint FROM tracks;")
        defer { sqlite3_finalize(stmt) }
        var map: [String: (String, Int64, Double, String)] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let id = colString(stmt, 0), let rel = colString(stmt, 1), let fp = colString(stmt, 4) else { continue }
            let size = sqlite3_column_int64(stmt, 2)
            let mtime = sqlite3_column_double(stmt, 3)
            map[rel] = (id, size, mtime, fp)
        }
        return map
    }

    func findTrack(byFingerprint fingerprint: String) throws -> (id: String, relativePath: String)? {
        let stmt = try prepare("SELECT id, relative_path FROM tracks WHERE content_fingerprint = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, fingerprint)
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let id = colString(stmt, 0),
              let rel = colString(stmt, 1) else { return nil }
        return (id, rel)
    }

    func findTrack(byRelativePath relativePath: String) throws -> String? {
        let stmt = try prepare("SELECT id FROM tracks WHERE relative_path = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, relativePath)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return colString(stmt, 0)
    }

    func allActiveTrackRecords() throws -> [LocalMusicTrackRecord] {
        try fetchTracks(whereClause: "t.missing = 0")
    }

    func trackRecord(id: String) throws -> LocalMusicTrackRecord? {
        try fetchTracks(whereClause: "t.id = ?", bind: { stmt in self.bindText(stmt, 1, id) }).first
    }

    // MARK: - Upsert / Reconcile / Reorganize

    @discardableResult
    func upsertScannedTrack(_ scanned: LocalMusicScannedTrack, relativePath: String, artworkRelativePath: String?) throws -> String {
        let albumArtist = scanned.albumArtist.isEmpty ? scanned.artist : scanned.albumArtist
        let albumID = Self.albumID(albumArtist: albumArtist, album: scanned.album, isCompilation: scanned.isCompilation)
        let artistID = Self.artistID(name: albumArtist)
        let nowISO = isoNow()

        if let existingID = try findTrack(byRelativePath: relativePath) {
            try updateTrackRow(id: existingID, scanned: scanned, relativePath: relativePath, albumID: albumID, artistID: artistID, artworkRelativePath: artworkRelativePath)
            return existingID
        }

        if let moved = try findTrack(byFingerprint: scanned.contentFingerprint) {
            try updateTrackRow(id: moved.id, scanned: scanned, relativePath: relativePath, albumID: albumID, artistID: artistID, artworkRelativePath: artworkRelativePath)
            return moved.id
        }

        let newID = UUID().uuidString
        let sql = """
        INSERT INTO tracks (
            id, relative_path, file_size, mtime, content_fingerprint,
            title, sort_title, artist, album_artist, album, album_id, artist_id,
            composer, genre, year, track_number, track_total, disc_number, disc_total,
            is_compilation, duration_seconds, container, codec, sample_rate, bit_depth,
            bitrate, channels, replay_gain_track_db, replay_gain_album_db,
            lyrics, comment, date_added, artwork_path, missing
        ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,0);
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, newID)
        bindText(stmt, 2, relativePath)
        sqlite3_bind_int64(stmt, 3, scanned.fileSize)
        sqlite3_bind_double(stmt, 4, scanned.mtime)
        bindText(stmt, 5, scanned.contentFingerprint)
        bindText(stmt, 6, scanned.title)
        bindText(stmt, 7, scanned.sortTitle)
        bindText(stmt, 8, scanned.artist)
        bindText(stmt, 9, albumArtist)
        bindText(stmt, 10, scanned.album)
        bindText(stmt, 11, albumID)
        bindText(stmt, 12, artistID)
        bindText(stmt, 13, scanned.composer)
        bindText(stmt, 14, scanned.genre)
        bindOptInt(stmt, 15, scanned.year)
        bindOptInt(stmt, 16, scanned.trackNumber)
        bindOptInt(stmt, 17, scanned.trackTotal)
        bindOptInt(stmt, 18, scanned.discNumber)
        bindOptInt(stmt, 19, scanned.discTotal)
        sqlite3_bind_int(stmt, 20, scanned.isCompilation ? 1 : 0)
        sqlite3_bind_double(stmt, 21, scanned.durationSeconds)
        bindText(stmt, 22, scanned.container)
        bindText(stmt, 23, scanned.codec)
        bindOptInt(stmt, 24, scanned.sampleRate)
        bindOptInt(stmt, 25, scanned.bitDepth)
        bindOptInt(stmt, 26, scanned.bitrate)
        bindOptInt(stmt, 27, scanned.channels)
        bindOptDouble(stmt, 28, scanned.replayGainTrackDB)
        bindOptDouble(stmt, 29, scanned.replayGainAlbumDB)
        bindOptText(stmt, 30, scanned.lyrics)
        bindOptText(stmt, 31, scanned.comment)
        bindText(stmt, 32, nowISO)
        bindOptText(stmt, 33, artworkRelativePath)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }

        let stateStmt = try prepare("INSERT OR IGNORE INTO track_user_state (track_id) VALUES (?);")
        defer { sqlite3_finalize(stateStmt) }
        bindText(stateStmt, 1, newID)
        guard sqlite3_step(stateStmt) == SQLITE_DONE else { throw lastError() }
        return newID
    }

    private func updateTrackRow(id: String, scanned: LocalMusicScannedTrack, relativePath: String, albumID: String, artistID: String, artworkRelativePath: String?) throws {
        let albumArtist = scanned.albumArtist.isEmpty ? scanned.artist : scanned.albumArtist
        let sql = """
        UPDATE tracks SET
            relative_path = ?, file_size = ?, mtime = ?, content_fingerprint = ?,
            title = ?, sort_title = ?, artist = ?, album_artist = ?, album = ?, album_id = ?, artist_id = ?,
            composer = ?, genre = ?, year = ?, track_number = ?, track_total = ?, disc_number = ?, disc_total = ?,
            is_compilation = ?, duration_seconds = ?, container = ?, codec = ?, sample_rate = ?, bit_depth = ?,
            bitrate = ?, channels = ?, replay_gain_track_db = ?, replay_gain_album_db = ?,
            lyrics = COALESCE(?, lyrics), comment = COALESCE(?, comment),
            artwork_path = COALESCE(?, artwork_path), missing = 0
        WHERE id = ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, relativePath)
        sqlite3_bind_int64(stmt, 2, scanned.fileSize)
        sqlite3_bind_double(stmt, 3, scanned.mtime)
        bindText(stmt, 4, scanned.contentFingerprint)
        bindText(stmt, 5, scanned.title)
        bindText(stmt, 6, scanned.sortTitle)
        bindText(stmt, 7, scanned.artist)
        bindText(stmt, 8, albumArtist)
        bindText(stmt, 9, scanned.album)
        bindText(stmt, 10, albumID)
        bindText(stmt, 11, artistID)
        bindText(stmt, 12, scanned.composer)
        bindText(stmt, 13, scanned.genre)
        bindOptInt(stmt, 14, scanned.year)
        bindOptInt(stmt, 15, scanned.trackNumber)
        bindOptInt(stmt, 16, scanned.trackTotal)
        bindOptInt(stmt, 17, scanned.discNumber)
        bindOptInt(stmt, 18, scanned.discTotal)
        sqlite3_bind_int(stmt, 19, scanned.isCompilation ? 1 : 0)
        sqlite3_bind_double(stmt, 20, scanned.durationSeconds)
        bindText(stmt, 21, scanned.container)
        bindText(stmt, 22, scanned.codec)
        bindOptInt(stmt, 23, scanned.sampleRate)
        bindOptInt(stmt, 24, scanned.bitDepth)
        bindOptInt(stmt, 25, scanned.bitrate)
        bindOptInt(stmt, 26, scanned.channels)
        bindOptDouble(stmt, 27, scanned.replayGainTrackDB)
        bindOptDouble(stmt, 28, scanned.replayGainAlbumDB)
        bindOptText(stmt, 29, scanned.lyrics)
        bindOptText(stmt, 30, scanned.comment)
        bindOptText(stmt, 31, artworkRelativePath)
        bindText(stmt, 32, id)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
    }

    func updatePathAndArtwork(trackID: String, relativePath: String, artworkRelativePath: String?) throws {
        let stmt = try prepare("UPDATE tracks SET relative_path = ?, artwork_path = COALESCE(?, artwork_path), missing = 0 WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, relativePath)
        bindOptText(stmt, 2, artworkRelativePath)
        bindText(stmt, 3, trackID)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
    }

    func updateArtworkForAlbum(albumID: String, artworkRelativePath: String) throws {
        let stmt = try prepare("UPDATE tracks SET artwork_path = ? WHERE album_id = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, artworkRelativePath)
        bindText(stmt, 2, albumID)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
    }

    func markMissing(ids: [String]) throws {
        guard !ids.isEmpty else { return }
        let stmt = try prepare("UPDATE tracks SET missing = 1 WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        for id in ids {
            sqlite3_reset(stmt)
            bindText(stmt, 1, id)
            _ = sqlite3_step(stmt)
        }
    }

    func recordImportHistory(sourcePath: String, destPath: String, trackID: String?, status: String, error: String?) throws {
        let stmt = try prepare("INSERT INTO import_history (id, started_at, source_path, dest_path, track_id, status, error) VALUES (?,?,?,?,?,?,?);")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, UUID().uuidString)
        bindText(stmt, 2, isoNow())
        bindText(stmt, 3, sourcePath)
        bindText(stmt, 4, destPath)
        bindOptText(stmt, 5, trackID)
        bindText(stmt, 6, status)
        bindOptText(stmt, 7, error)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
    }

    // MARK: - User State & Playback Reporting

    func setFavorite(trackID: String, favorite: Bool) throws {
        let stmt = try prepare("INSERT INTO track_user_state (track_id, is_favorite) VALUES (?, ?) ON CONFLICT(track_id) DO UPDATE SET is_favorite = excluded.is_favorite;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, trackID)
        sqlite3_bind_int(stmt, 2, favorite ? 1 : 0)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
    }

    func setRating(trackID: String, stars: Int?) throws {
        let value = stars.flatMap { $0 > 0 ? Double(min(5, $0) * 2) : nil }
        let stmt = try prepare("INSERT INTO track_user_state (track_id, rating) VALUES (?, ?) ON CONFLICT(track_id) DO UPDATE SET rating = excluded.rating;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, trackID)
        bindOptDouble(stmt, 2, value)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
    }

    func recordListen(trackID: String, counted: Bool) throws {
        if counted {
            let stmt = try prepare("INSERT INTO track_user_state (track_id, play_count, last_played) VALUES (?, 1, ?) ON CONFLICT(track_id) DO UPDATE SET play_count = play_count + 1, last_played = excluded.last_played;")
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, trackID)
            bindText(stmt, 2, isoNow())
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        } else {
            let stmt = try prepare("INSERT INTO track_user_state (track_id, skip_count) VALUES (?, 1) ON CONFLICT(track_id) DO UPDATE SET skip_count = skip_count + 1;")
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, trackID)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
    }

    func lyrics(trackID: String) throws -> MusicLyrics? {
        let stmt = try prepare("SELECT lyrics FROM tracks WHERE id = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, trackID)
        guard sqlite3_step(stmt) == SQLITE_ROW, let raw = colString(stmt, 0), !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return Self.parseLyrics(raw)
    }

    private static func parseLyrics(_ raw: String) -> MusicLyrics? {
        let lrcRegex = try? NSRegularExpression(pattern: #"^\[(\d{1,3}):(\d{2}(?:\.\d{1,3})?)\](.*)$"#)
        var lines: [MusicLyricLine] = []
        for (idx, line) in raw.components(separatedBy: .newlines).enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let lrcRegex,
               let match = lrcRegex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
               let minRange = Range(match.range(at: 1), in: trimmed),
               let secRange = Range(match.range(at: 2), in: trimmed),
               let textRange = Range(match.range(at: 3), in: trimmed),
               let mins = Double(trimmed[minRange]),
               let secs = Double(trimmed[secRange]) {
                let text = String(trimmed[textRange]).trimmingCharacters(in: .whitespaces)
                lines.append(MusicLyricLine(id: idx, start: mins * 60 + secs, text: text, cues: []))
            } else if !trimmed.isEmpty {
                lines.append(MusicLyricLine(id: idx, start: nil, text: trimmed, cues: []))
            }
        }
        return lines.isEmpty ? nil : MusicLyrics(lines: lines)
    }

    // MARK: - Metadata Editing

    func editableMetadata(id: String) throws -> LocalMusicTrackEdit? {
        guard let track = try trackRecord(id: id) else { return nil }
        return LocalMusicTrackEdit(
            title: track.title,
            sortTitle: track.sortTitle,
            artist: track.artist,
            albumArtist: track.albumArtist,
            album: track.album,
            composer: track.composer,
            genre: track.genre,
            year: track.year,
            trackNumber: track.trackNumber,
            discNumber: track.discNumber,
            isCompilation: track.isCompilation,
            comment: track.comment ?? "",
            lyrics: track.lyrics ?? ""
        )
    }

    func applyMetadataEdit(id: String, edit: LocalMusicTrackEdit) throws -> LocalMusicTrackRecord {
        let albumArtist = edit.albumArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveAlbumArtist = albumArtist.isEmpty ? edit.artist : albumArtist
        let albumID = Self.albumID(albumArtist: effectiveAlbumArtist, album: edit.album, isCompilation: edit.isCompilation)
        let artistID = Self.artistID(name: effectiveAlbumArtist)
        let sortTitle = edit.sortTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? edit.title : edit.sortTitle

        let sql = """
        UPDATE tracks SET
            title = ?, sort_title = ?, artist = ?, album_artist = ?, album = ?,
            album_id = ?, artist_id = ?, composer = ?, genre = ?, year = ?,
            track_number = ?, disc_number = ?, is_compilation = ?, comment = ?, lyrics = ?
        WHERE id = ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, edit.title)
        bindText(stmt, 2, sortTitle)
        bindText(stmt, 3, edit.artist)
        bindText(stmt, 4, effectiveAlbumArtist)
        bindText(stmt, 5, edit.album)
        bindText(stmt, 6, albumID)
        bindText(stmt, 7, artistID)
        bindText(stmt, 8, edit.composer)
        bindText(stmt, 9, edit.genre)
        bindOptInt(stmt, 10, edit.year)
        bindOptInt(stmt, 11, edit.trackNumber)
        bindOptInt(stmt, 12, edit.discNumber)
        sqlite3_bind_int(stmt, 13, edit.isCompilation ? 1 : 0)
        bindOptText(stmt, 14, edit.comment.isEmpty ? nil : edit.comment)
        bindOptText(stmt, 15, edit.lyrics.isEmpty ? nil : edit.lyrics)
        bindText(stmt, 16, id)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        guard let updated = try trackRecord(id: id) else { throw LocalMusicStoreError.notFound }
        return updated
    }

    // MARK: - Playlists & Smart Playlists

    func musicPlaylists() throws -> [JellyfinMusicItem] {
        let sql = """
        SELECT p.id, p.name, p.date_created, p.is_smart, p.smart_rules_json,
               (SELECT COUNT(*) FROM playlist_entries pe WHERE pe.playlist_id = p.id) AS cnt,
               (SELECT t.artwork_path FROM playlist_entries pe JOIN tracks t ON t.id = pe.track_id WHERE pe.playlist_id = p.id AND t.artwork_path IS NOT NULL ORDER BY pe.position LIMIT 1) AS art
        FROM playlists p
        ORDER BY p.name COLLATE NOCASE ASC;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        var items: [JellyfinMusicItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let id = colString(stmt, 0), let name = colString(stmt, 1) else { continue }
            let dateCreated = colString(stmt, 2)
            let isSmart = sqlite3_column_int(stmt, 3) != 0
            let rulesJSON = colString(stmt, 4)
            var count = Int(sqlite3_column_int(stmt, 5))
            var art = colString(stmt, 6)
            if isSmart, let rulesJSON, let spec = try? JSONDecoder().decode(MusicSmartPlaylistSpec.self, from: Data(rulesJSON.utf8)) {
                let matched = (try? evaluateSmartPlaylist(spec)) ?? []
                count = matched.count
                art = matched.first(where: { $0.AlbumPrimaryImageTag != nil })?.AlbumPrimaryImageTag
            }
            let imageTags = art.map { ["Primary": $0] }
            items.append(JellyfinMusicItem(
                Id: id,
                Name: name,
                Type: "Playlist",
                DateCreated: dateCreated,
                ChildCount: count,
                AlbumPrimaryImageTag: art,
                ImageTags: imageTags,
                IsSmartPlaylist: isSmart
            ))
        }
        return items
    }

    func createPlaylist(name: String, itemIDs: [String]) throws -> String {
        let id = "lp-" + UUID().uuidString
        let now = isoNow()
        let stmt = try prepare("INSERT INTO playlists (id, name, date_created, date_modified, is_smart) VALUES (?,?,?,?,0);")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        bindText(stmt, 2, name)
        bindText(stmt, 3, now)
        bindText(stmt, 4, now)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        try addToPlaylist(id: id, itemIDs: itemIDs)
        return id
    }

    func addToPlaylist(id: String, itemIDs: [String]) throws {
        var nextPos = try scalarInt("SELECT COALESCE(MAX(position), -1) + 1 FROM playlist_entries WHERE playlist_id = ?;", bind: { self.bindText($0, 1, id) })
        let stmt = try prepare("INSERT INTO playlist_entries (entry_id, playlist_id, track_id, position) VALUES (?,?,?,?);")
        defer { sqlite3_finalize(stmt) }
        for trackID in itemIDs {
            sqlite3_reset(stmt)
            bindText(stmt, 1, UUID().uuidString)
            bindText(stmt, 2, id)
            bindText(stmt, 3, trackID)
            sqlite3_bind_int(stmt, 4, Int32(nextPos))
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
            nextPos += 1
        }
        try touchPlaylist(id: id)
    }

    func removeFromPlaylist(id: String, entryIDs: [String]) throws {
        let stmt = try prepare("DELETE FROM playlist_entries WHERE playlist_id = ? AND entry_id = ?;")
        defer { sqlite3_finalize(stmt) }
        for entryID in entryIDs {
            sqlite3_reset(stmt)
            bindText(stmt, 1, id)
            bindText(stmt, 2, entryID)
            _ = sqlite3_step(stmt)
        }
        try reindexPlaylist(id: id)
        try touchPlaylist(id: id)
    }

    func movePlaylistItem(playlistID: String, entryID: String, to destination: Int) throws {
        let stmt = try prepare("SELECT entry_id FROM playlist_entries WHERE playlist_id = ? ORDER BY position ASC;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, playlistID)
        var order: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let eid = colString(stmt, 0) { order.append(eid) }
        }
        guard let fromIdx = order.firstIndex(of: entryID) else { return }
        let clamped = min(max(0, destination), order.count - 1)
        let moved = order.remove(at: fromIdx)
        order.insert(moved, at: clamped)

        let upd = try prepare("UPDATE playlist_entries SET position = ? WHERE entry_id = ?;")
        defer { sqlite3_finalize(upd) }
        for (pos, eid) in order.enumerated() {
            sqlite3_reset(upd)
            sqlite3_bind_int(upd, 1, Int32(pos))
            bindText(upd, 2, eid)
            _ = sqlite3_step(upd)
        }
        try touchPlaylist(id: playlistID)
    }

    func renamePlaylist(id: String, name: String) throws {
        let stmt = try prepare("UPDATE playlists SET name = ?, date_modified = ? WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, name)
        bindText(stmt, 2, isoNow())
        bindText(stmt, 3, id)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
    }

    func deletePlaylist(id: String) throws {
        let stmt = try prepare("DELETE FROM playlists WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
    }

    func smartPlaylistSpec(id: String) throws -> MusicSmartPlaylistSpec? {
        let stmt = try prepare("SELECT is_smart, smart_rules_json FROM playlists WHERE id = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        guard sqlite3_step(stmt) == SQLITE_ROW,
              sqlite3_column_int(stmt, 0) != 0,
              let json = colString(stmt, 1) else { return nil }
        return try JSONDecoder().decode(MusicSmartPlaylistSpec.self, from: Data(json.utf8))
    }

    func createSmartPlaylist(name: String, spec: MusicSmartPlaylistSpec) throws -> String {
        let id = "lsp-" + UUID().uuidString
        let now = isoNow()
        let json = String(data: try JSONEncoder().encode(spec), encoding: .utf8) ?? "{}"
        let stmt = try prepare("INSERT INTO playlists (id, name, date_created, date_modified, is_smart, smart_rules_json) VALUES (?,?,?,?,1,?);")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        bindText(stmt, 2, name)
        bindText(stmt, 3, now)
        bindText(stmt, 4, now)
        bindText(stmt, 5, json)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        return id
    }

    func updateSmartPlaylist(id: String, name: String, spec: MusicSmartPlaylistSpec) throws {
        let json = String(data: try JSONEncoder().encode(spec), encoding: .utf8) ?? "{}"
        let stmt = try prepare("UPDATE playlists SET name = ?, date_modified = ?, is_smart = 1, smart_rules_json = ? WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, name)
        bindText(stmt, 2, isoNow())
        bindText(stmt, 3, json)
        bindText(stmt, 4, id)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
    }

    func evaluateSmartPlaylist(_ spec: MusicSmartPlaylistSpec) throws -> [JellyfinMusicItem] {
        let all = try allActiveTrackRecords()
        let now = Date()
        let matched = all.filter { record in
            if spec.rules.isEmpty { return true }
            if spec.matchAll {
                return spec.rules.allSatisfy { Self.matches(record: record, rule: $0, now: now) }
            } else {
                return spec.rules.contains { Self.matches(record: record, rule: $0, now: now) }
            }
        }
        var req = MusicRequest(section: .songs)
        req.sort = spec.sortBy
        req.descending = spec.sortDescending
        let sorted = req.sorted(matched.map { Self.toSongItem($0) })
        if let limit = spec.limit, limit > 0 {
            return Array(sorted.prefix(limit))
        }
        return sorted
    }

    private static func matches(record: LocalMusicTrackRecord, rule: MusicSmartRule, now: Date) -> Bool {
        let val = rule.value.trimmingCharacters(in: .whitespacesAndNewlines)
        func textMatch(_ candidate: String) -> Bool {
            let a = candidate.lowercased()
            let b = val.lowercased()
            switch rule.op {
            case .contains: return b.isEmpty || a.contains(b)
            case .doesNotContain: return !b.isEmpty && !a.contains(b)
            case .equals: return a == b
            case .notEquals: return a != b
            default: return true
            }
        }
        func numMatch(_ candidate: Int) -> Bool {
            guard let target = Int(val) else { return true }
            switch rule.op {
            case .equals: return candidate == target
            case .notEquals: return candidate != target
            case .greaterThan: return candidate > target
            case .lessThan: return candidate < target
            default: return true
            }
        }
        switch rule.field {
        case .genre: return textMatch(record.genre)
        case .artist: return textMatch(record.artist)
        case .albumArtist: return textMatch(record.albumArtist)
        case .album: return textMatch(record.album)
        case .title: return textMatch(record.title)
        case .year: return numMatch(record.year ?? 0)
        case .rating: return numMatch(Int(((record.rating ?? 0) / 2).rounded()))
        case .playCount: return numMatch(record.playCount)
        case .isFavorite:
            return rule.op == .isTrue ? record.isFavorite : !record.isFavorite
        case .neverPlayed:
            let never = record.playCount == 0 && record.lastPlayed == nil
            return rule.op == .isTrue ? never : !never
        case .dateAddedDays:
            guard let days = Int(val), let added = MusicDates.parse(record.dateAdded) else { return true }
            let cutoff = now.addingTimeInterval(-Double(max(0, days)) * 86_400)
            return rule.op == .inLastDays ? added >= cutoff : added < cutoff
        case .lastPlayedDays:
            guard let days = Int(val) else { return true }
            guard let raw = record.lastPlayed, let played = MusicDates.parse(raw) else {
                return rule.op == .notInLastDays
            }
            let cutoff = now.addingTimeInterval(-Double(max(0, days)) * 86_400)
            return rule.op == .inLastDays ? played >= cutoff : played < cutoff
        }
    }

    private func reindexPlaylist(id: String) throws {
        let stmt = try prepare("SELECT entry_id FROM playlist_entries WHERE playlist_id = ? ORDER BY position ASC;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        var entries: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let eid = colString(stmt, 0) { entries.append(eid) }
        }
        let upd = try prepare("UPDATE playlist_entries SET position = ? WHERE entry_id = ?;")
        defer { sqlite3_finalize(upd) }
        for (idx, eid) in entries.enumerated() {
            sqlite3_reset(upd)
            sqlite3_bind_int(upd, 1, Int32(idx))
            bindText(upd, 2, eid)
            _ = sqlite3_step(upd)
        }
    }

    private func touchPlaylist(id: String) throws {
        let stmt = try prepare("UPDATE playlists SET date_modified = ? WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, isoNow())
        bindText(stmt, 2, id)
        _ = sqlite3_step(stmt)
    }

    // MARK: - Autoplay / Instant Mix Scorer

    func autoplayTracks(seededBy seeds: [JellyfinMusicItem], excluding excludedIDs: Set<String>, limit: Int) throws -> [JellyfinMusicItem] {
        let all = try allActiveTrackRecords().filter { !excludedIDs.contains($0.id) }
        guard !all.isEmpty else { return [] }

        let seedGenres = Set(seeds.flatMap { $0.Genres ?? [] }.map { $0.lowercased() }.filter { !$0.isEmpty })
        let seedArtists = Set(seeds.map { $0.artist.lowercased() })
        let seedYears = seeds.compactMap(\.ProductionYear)
        let avgYear = seedYears.isEmpty ? nil : (seedYears.reduce(0, +) / seedYears.count)

        let scored: [(record: LocalMusicTrackRecord, score: Double)] = all.map { rec in
            var score = Double.random(in: 0..<1.2)
            if !rec.genre.isEmpty && seedGenres.contains(rec.genre.lowercased()) {
                score += 4.0
            }
            if seedArtists.contains(rec.artist.lowercased()) || seedArtists.contains(rec.albumArtist.lowercased()) {
                score += 2.5
            }
            if let avgYear, let y = rec.year {
                let diff = abs(y - avgYear)
                if diff <= 5 { score += 1.5 }
                else if diff <= 12 { score += 0.6 }
            }
            if rec.isFavorite { score += 1.8 }
            if let rating = rec.rating, rating > 0 { score += rating * 0.25 }
            if rec.playCount == 0 { score += 0.5 }
            return (rec, score)
        }
        return scored
            .sorted { $0.score > $1.score }
            .prefix(limit)
            .map { Self.toSongItem($0.record) }
    }

    func instantMix(id: String, limit: Int) throws -> [JellyfinMusicItem] {
        let item = try? musicItem(id: id)
        let seeds = item.map { [$0] } ?? []
        return try autoplayTracks(seededBy: seeds, excluding: [id], limit: limit)
    }

    // MARK: - Browsing & Search (`MusicRequest`)

    func musicItem(id: String) throws -> JellyfinMusicItem {
        if id.hasPrefix("la-") {
            let tracks = try fetchTracks(whereClause: "t.missing = 0 AND t.album_id = ?", bind: { self.bindText($0, 1, id) })
            guard let first = tracks.first else { throw LocalMusicStoreError.notFound }
            return Self.toAlbumItem(tracks: tracks, representative: first)
        }
        if id.hasPrefix("lar-") {
            let tracks = try fetchTracks(whereClause: "t.missing = 0 AND t.artist_id = ?", bind: { self.bindText($0, 1, id) })
            guard let first = tracks.first else { throw LocalMusicStoreError.notFound }
            return Self.toArtistItem(tracks: tracks, representative: first)
        }
        if id.hasPrefix("lg-") {
            let all = try allActiveTrackRecords()
            if let match = all.first(where: { !$0.genre.isEmpty && Self.genreID(name: $0.genre) == id }) {
                return JellyfinMusicItem(Id: id, Name: match.genre, Type: "MusicGenre")
            }
            throw LocalMusicStoreError.notFound
        }
        if id.hasPrefix("lp-") || id.hasPrefix("lsp-") {
            if let found = try musicPlaylists().first(where: { $0.id == id }) { return found }
            throw LocalMusicStoreError.notFound
        }
        guard let track = try trackRecord(id: id) else { throw LocalMusicStoreError.notFound }
        return Self.toSongItem(track)
    }

    func musicItems(ids: [String]) throws -> [JellyfinMusicItem] {
        var result: [JellyfinMusicItem] = []
        for id in ids {
            if let item = try? musicItem(id: id) {
                result.append(item)
            }
        }
        return result
    }

    func musicSearchPage(kind: MusicSearchKind, start: Int, limit: Int) throws -> (docs: [MusicSearchDoc], total: Int) {
        let all = try allActiveTrackRecords()
        let docs: [MusicSearchDoc]
        switch kind {
        case .song:
            docs = all.map {
                MusicSearchDoc(id: $0.id, kind: .song, name: $0.title, artist: "\($0.albumArtist) \($0.artist)", album: $0.album)
            }
        case .album:
            let grouped = Dictionary(grouping: all, by: \.albumID)
            docs = grouped.values.compactMap(\.first).map {
                MusicSearchDoc(id: $0.albumID, kind: .album, name: $0.album, artist: $0.albumArtist, album: nil)
            }
        case .artist:
            let grouped = Dictionary(grouping: all, by: \.artistID)
            docs = grouped.values.compactMap(\.first).map {
                MusicSearchDoc(id: $0.artistID, kind: .artist, name: $0.albumArtist, artist: nil, album: nil)
            }
        }
        let slice = Array(docs.dropFirst(start).prefix(limit))
        return (slice, docs.count)
    }

    func musicPage(_ request: MusicRequest, start: Int, limit: Int) throws -> JellyfinMusicPage {
        // Fallback search when fuzzy index is still building.
        if !request.search.isEmpty {
            let term = request.search.lowercased()
            let all = try allActiveTrackRecords()
            let artistMatches = Dictionary(grouping: all.filter { $0.albumArtist.lowercased().contains(term) }, by: \.artistID)
                .values.compactMap { list -> JellyfinMusicItem? in
                    guard let first = list.first else { return nil }
                    return Self.toArtistItem(tracks: list, representative: first)
                }
            let albumMatches = Dictionary(grouping: all.filter { $0.album.lowercased().contains(term) || $0.albumArtist.lowercased().contains(term) }, by: \.albumID)
                .values.compactMap { list -> JellyfinMusicItem? in
                    guard let first = list.first else { return nil }
                    return Self.toAlbumItem(tracks: list, representative: first)
                }
            let songMatches = all.filter {
                $0.title.lowercased().contains(term) || $0.artist.lowercased().contains(term) || $0.album.lowercased().contains(term)
            }.map { Self.toSongItem($0) }
            let combined = artistMatches + albumMatches + songMatches
            return JellyfinMusicPage(Items: Array(combined.dropFirst(start).prefix(limit)), TotalRecordCount: combined.count)
        }

        // Playlist detail.
        if let playlistID = request.playlistID {
            if let spec = try smartPlaylistSpec(id: playlistID) {
                let items = try evaluateSmartPlaylist(spec)
                return JellyfinMusicPage(Items: Array(items.dropFirst(start).prefix(limit)), TotalRecordCount: items.count)
            }
            let stmt = try prepare("SELECT pe.entry_id, pe.track_id FROM playlist_entries pe JOIN tracks t ON t.id = pe.track_id WHERE pe.playlist_id = ? AND t.missing = 0 ORDER BY pe.position ASC;")
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, playlistID)
            var entries: [(entryID: String, trackID: String)] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let eid = colString(stmt, 0), let tid = colString(stmt, 1) {
                    entries.append((eid, tid))
                }
            }
            let tracksByID = Dictionary((try allActiveTrackRecords()).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let items = entries.compactMap { entry in
                tracksByID[entry.trackID].map { Self.toSongItem($0, playlistEntryID: entry.entryID) }
            }
            return JellyfinMusicPage(Items: Array(items.dropFirst(start).prefix(limit)), TotalRecordCount: items.count)
        }

        let all = try allActiveTrackRecords()

        // Album detail (songs).
        if let albumID = request.albumID {
            let songs = all.filter { $0.albumID == albumID }.map { Self.toSongItem($0) }
            let ordered = request.sorted(songs)
            return JellyfinMusicPage(Items: Array(ordered.dropFirst(start).prefix(limit)), TotalRecordCount: ordered.count)
        }

        // Artist detail (albums or songs).
        if let artistID = request.artistID {
            let artistTracks = all.filter { $0.artistID == artistID }
            if request.section == .songs || request.playbackSongs {
                let songs = artistTracks.map { Self.toSongItem($0) }
                let ordered = request.randomOrder ? songs.shuffled() : request.sorted(songs)
                return JellyfinMusicPage(Items: Array(ordered.dropFirst(start).prefix(limit)), TotalRecordCount: ordered.count)
            }
            let albums = Dictionary(grouping: artistTracks, by: \.albumID).values.compactMap { list -> JellyfinMusicItem? in
                guard let first = list.first else { return nil }
                return Self.toAlbumItem(tracks: list, representative: first)
            }
            let ordered = request.sorted(albums)
            return JellyfinMusicPage(Items: Array(ordered.dropFirst(start).prefix(limit)), TotalRecordCount: ordered.count)
        }

        // Genre detail (albums or songs).
        if let genreID = request.genreID {
            let genreTracks = all.filter { !$0.genre.isEmpty && Self.genreID(name: $0.genre) == genreID }
            if request.section == .artists {
                let artists = Dictionary(grouping: genreTracks, by: \.artistID).values.compactMap { list -> JellyfinMusicItem? in
                    guard let first = list.first else { return nil }
                    return Self.toArtistItem(tracks: list, representative: first)
                }
                let ordered = request.sorted(artists)
                return JellyfinMusicPage(Items: Array(ordered.dropFirst(start).prefix(limit)), TotalRecordCount: ordered.count)
            }
            if request.section == .songs || request.playbackSongs {
                let songs = genreTracks.map { Self.toSongItem($0) }
                let ordered = request.randomOrder ? songs.shuffled() : request.sorted(songs)
                return JellyfinMusicPage(Items: Array(ordered.dropFirst(start).prefix(limit)), TotalRecordCount: ordered.count)
            }
            let albums = Dictionary(grouping: genreTracks, by: \.albumID).values.compactMap { list -> JellyfinMusicItem? in
                guard let first = list.first else { return nil }
                return Self.toAlbumItem(tracks: list, representative: first)
            }
            let ordered = request.sorted(albums)
            return JellyfinMusicPage(Items: Array(ordered.dropFirst(start).prefix(limit)), TotalRecordCount: ordered.count)
        }

        // Top-level sections & shuffle playbackSongs.
        if request.playbackSongs {
            var pool = all
            switch request.section {
            case .favorites: pool = pool.filter(\.isFavorite)
            case .recentlyPlayed: pool = pool.filter { $0.lastPlayed != nil }
            case .mostPlayed: pool = pool.filter { $0.playCount > 0 }
            default: break
            }
            let songs = pool.map { Self.toSongItem($0) }
            let ordered = request.randomOrder ? songs.shuffled() : request.sorted(songs)
            return JellyfinMusicPage(Items: Array(ordered.dropFirst(start).prefix(limit)), TotalRecordCount: ordered.count)
        }

        switch request.section {
        case .recent, .albums:
            let albums = Dictionary(grouping: all, by: \.albumID).values.compactMap { list -> JellyfinMusicItem? in
                guard let first = list.first else { return nil }
                return Self.toAlbumItem(tracks: list, representative: first)
            }
            let ordered = request.sorted(albums)
            return JellyfinMusicPage(Items: Array(ordered.dropFirst(start).prefix(limit)), TotalRecordCount: ordered.count)
        case .artists:
            let artists = Dictionary(grouping: all, by: \.artistID).values.compactMap { list -> JellyfinMusicItem? in
                guard let first = list.first else { return nil }
                return Self.toArtistItem(tracks: list, representative: first)
            }
            let ordered = request.sorted(artists)
            return JellyfinMusicPage(Items: Array(ordered.dropFirst(start).prefix(limit)), TotalRecordCount: ordered.count)
        case .genres:
            let grouped = Dictionary(grouping: all.filter { !$0.genre.isEmpty }, by: { Self.genreID(name: $0.genre) })
            let genres = grouped.compactMap { gid, list -> JellyfinMusicItem? in
                guard let first = list.first else { return nil }
                return JellyfinMusicItem(Id: gid, Name: first.genre, Type: "MusicGenre", ChildCount: list.count)
            }
            let ordered = request.sorted(genres)
            return JellyfinMusicPage(Items: Array(ordered.dropFirst(start).prefix(limit)), TotalRecordCount: ordered.count)
        case .playlists:
            let playlists = try musicPlaylists()
            let ordered = request.sorted(playlists)
            return JellyfinMusicPage(Items: Array(ordered.dropFirst(start).prefix(limit)), TotalRecordCount: ordered.count)
        case .songs:
            let songs = all.map { Self.toSongItem($0) }
            let ordered = request.sorted(songs)
            return JellyfinMusicPage(Items: Array(ordered.dropFirst(start).prefix(limit)), TotalRecordCount: ordered.count)
        case .favorites:
            let songs = all.filter(\.isFavorite).map { Self.toSongItem($0) }
            let ordered = request.sorted(songs)
            return JellyfinMusicPage(Items: Array(ordered.dropFirst(start).prefix(limit)), TotalRecordCount: ordered.count)
        case .recentlyPlayed:
            let songs = all.filter { $0.lastPlayed != nil }.map { Self.toSongItem($0) }
            let ordered = request.sorted(songs)
            return JellyfinMusicPage(Items: Array(ordered.dropFirst(start).prefix(limit)), TotalRecordCount: ordered.count)
        case .mostPlayed:
            let songs = all.filter { $0.playCount > 0 }.map { Self.toSongItem($0) }
            let ordered = request.sorted(songs)
            return JellyfinMusicPage(Items: Array(ordered.dropFirst(start).prefix(limit)), TotalRecordCount: ordered.count)
        }
    }

    // MARK: - Item Mapping

    private static func toSongItem(_ rec: LocalMusicTrackRecord, playlistEntryID: String? = nil) -> JellyfinMusicItem {
        LocalMusicPathCache.shared.set(relativePath: rec.relativePath, for: rec.id)
        let ticks = Int64((rec.durationSeconds * 10_000_000).rounded())
        let stream = JellyfinMusicStream(
            Type: "Audio",
            Codec: rec.codec.isEmpty ? rec.container : rec.codec,
            BitDepth: rec.bitDepth,
            SampleRate: rec.sampleRate,
            BitRate: rec.bitrate,
            Channels: rec.channels
        )
        let userData = JellyfinMusicUserData(
            IsFavorite: rec.isFavorite,
            Rating: rec.rating,
            PlayCount: rec.playCount,
            Likes: nil,
            LastPlayedDate: rec.lastPlayed
        )
        let imageTags = rec.artworkPath.map { ["Primary": $0] }
        return JellyfinMusicItem(
            Id: rec.id,
            Name: rec.title,
            Type: "Audio",
            Container: rec.container,
            AlbumId: rec.albumID,
            DateCreated: rec.dateAdded,
            ChildCount: nil,
            IndexNumber: rec.trackNumber,
            ParentIndexNumber: rec.discNumber,
            ProductionYear: rec.year,
            Genres: rec.genre.isEmpty ? nil : [rec.genre],
            Overview: rec.comment,
            AlbumPrimaryImageTag: rec.artworkPath,
            NormalizationGain: rec.replayGainTrackDB,
            AlbumNormalizationGain: rec.replayGainAlbumDB,
            Album: rec.album,
            AlbumArtist: rec.albumArtist,
            AlbumArtists: [JellyfinMusicNameID(Name: rec.albumArtist, Id: rec.artistID)],
            Artists: [rec.artist],
            ArtistItems: [JellyfinMusicNameID(Name: rec.artist, Id: artistID(name: rec.artist))],
            RunTimeTicks: ticks,
            ImageTags: imageTags,
            HasLyrics: !(rec.lyrics ?? "").isEmpty,
            UserData: userData,
            MediaStreams: [stream],
            PlaylistItemId: playlistEntryID,
            IsSmartPlaylist: nil
        )
    }

    private static func toAlbumItem(tracks: [LocalMusicTrackRecord], representative: LocalMusicTrackRecord) -> JellyfinMusicItem {
        let latestAdded = tracks.map(\.dateAdded).max() ?? representative.dateAdded
        let art = tracks.compactMap(\.artworkPath).first
        let year = tracks.compactMap(\.year).first
        let genre = tracks.map(\.genre).first { !$0.isEmpty }
        let artistDisplay = representative.isCompilation ? "Various Artists" : representative.albumArtist
        return JellyfinMusicItem(
            Id: representative.albumID,
            Name: representative.album,
            Type: "MusicAlbum",
            AlbumId: representative.albumID,
            DateCreated: latestAdded,
            ChildCount: tracks.count,
            ProductionYear: year,
            Genres: genre.map { [$0] },
            AlbumPrimaryImageTag: art,
            AlbumArtist: artistDisplay,
            AlbumArtists: [JellyfinMusicNameID(Name: artistDisplay, Id: representative.artistID)],
            Artists: [artistDisplay],
            ArtistItems: [JellyfinMusicNameID(Name: artistDisplay, Id: representative.artistID)],
            ImageTags: art.map { ["Primary": $0] }
        )
    }

    private static func toArtistItem(tracks: [LocalMusicTrackRecord], representative: LocalMusicTrackRecord) -> JellyfinMusicItem {
        let latestAdded = tracks.map(\.dateAdded).max() ?? representative.dateAdded
        let art = tracks.compactMap(\.artworkPath).first
        return JellyfinMusicItem(
            Id: representative.artistID,
            Name: representative.albumArtist,
            Type: "MusicArtist",
            DateCreated: latestAdded,
            ChildCount: Set(tracks.map(\.albumID)).count,
            AlbumPrimaryImageTag: art,
            ImageTags: art.map { ["Primary": $0] }
        )
    }

    // MARK: - SQLite Helpers

    private func fetchTracks(whereClause: String, bind: ((OpaquePointer?) -> Void)? = nil) throws -> [LocalMusicTrackRecord] {
        let sql = """
        SELECT
            t.id, t.relative_path, t.file_size, t.mtime, t.content_fingerprint,
            t.title, t.sort_title, t.artist, t.album_artist, t.album, t.album_id, t.artist_id,
            t.composer, t.genre, t.year, t.track_number, t.track_total, t.disc_number, t.disc_total,
            t.is_compilation, t.duration_seconds, t.container, t.codec, t.sample_rate, t.bit_depth,
            t.bitrate, t.channels, t.replay_gain_track_db, t.replay_gain_album_db,
            t.lyrics, t.comment, t.date_added, t.artwork_path, t.missing,
            COALESCE(u.is_favorite, 0), u.rating, COALESCE(u.play_count, 0), u.last_played
        FROM tracks t
        LEFT JOIN track_user_state u ON u.track_id = t.id
        WHERE \(whereClause);
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind?(stmt)
        var results: [LocalMusicTrackRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let id = colString(stmt, 0),
                  let rel = colString(stmt, 1),
                  let fp = colString(stmt, 4),
                  let title = colString(stmt, 5),
                  let sortTitle = colString(stmt, 6),
                  let artist = colString(stmt, 7),
                  let albumArtist = colString(stmt, 8),
                  let album = colString(stmt, 9),
                  let albumID = colString(stmt, 10),
                  let artistID = colString(stmt, 11),
                  let dateAdded = colString(stmt, 31) else { continue }
            results.append(LocalMusicTrackRecord(
                id: id,
                relativePath: rel,
                fileSize: sqlite3_column_int64(stmt, 2),
                mtime: sqlite3_column_double(stmt, 3),
                contentFingerprint: fp,
                title: title,
                sortTitle: sortTitle,
                artist: artist,
                albumArtist: albumArtist,
                album: album,
                albumID: albumID,
                artistID: artistID,
                composer: colString(stmt, 12) ?? "",
                genre: colString(stmt, 13) ?? "",
                year: colOptInt(stmt, 14),
                trackNumber: colOptInt(stmt, 15),
                trackTotal: colOptInt(stmt, 16),
                discNumber: colOptInt(stmt, 17),
                discTotal: colOptInt(stmt, 18),
                isCompilation: sqlite3_column_int(stmt, 19) != 0,
                durationSeconds: sqlite3_column_double(stmt, 20),
                container: colString(stmt, 21) ?? "",
                codec: colString(stmt, 22) ?? "",
                sampleRate: colOptInt(stmt, 23),
                bitDepth: colOptInt(stmt, 24),
                bitrate: colOptInt(stmt, 25),
                channels: colOptInt(stmt, 26),
                replayGainTrackDB: colOptDouble(stmt, 27),
                replayGainAlbumDB: colOptDouble(stmt, 28),
                lyrics: colString(stmt, 29),
                comment: colString(stmt, 30),
                dateAdded: dateAdded,
                artworkPath: colString(stmt, 32),
                missing: sqlite3_column_int(stmt, 33) != 0,
                isFavorite: sqlite3_column_int(stmt, 34) != 0,
                rating: colOptDouble(stmt, 35),
                playCount: Int(sqlite3_column_int(stmt, 36)),
                lastPlayed: colString(stmt, 37)
            ))
        }
        return results
    }

    private static func exec(db: OpaquePointer?, _ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "SQLite error"
            sqlite3_free(errMsg)
            throw LocalMusicStoreError.queryFailed(msg)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK {
            throw lastError()
        }
        return stmt
    }

    private func scalarInt(_ sql: String, bind: ((OpaquePointer?) -> Void)? = nil) throws -> Int {
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind?(stmt)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int(stmt, 0))
    }

    private func lastError() -> LocalMusicStoreError {
        let msg = db.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "unknown SQLite error"
        return .queryFailed(msg)
    }

    private func bindText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String) {
        _ = value.withCString { cstr in sqlite3_bind_text(stmt, index, cstr, -1, sqliteTransient) }
    }

    private func bindOptText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String?) {
        if let value { bindText(stmt, index, value) } else { sqlite3_bind_null(stmt, index) }
    }

    private func bindOptInt(_ stmt: OpaquePointer?, _ index: Int32, _ value: Int?) {
        if let value { sqlite3_bind_int(stmt, index, Int32(value)) } else { sqlite3_bind_null(stmt, index) }
    }

    private func bindOptDouble(_ stmt: OpaquePointer?, _ index: Int32, _ value: Double?) {
        if let value { sqlite3_bind_double(stmt, index, value) } else { sqlite3_bind_null(stmt, index) }
    }

    private func colString(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: ptr)
    }

    private func colOptInt(_ stmt: OpaquePointer?, _ index: Int32) -> Int? {
        sqlite3_column_type(stmt, index) == SQLITE_NULL ? nil : Int(sqlite3_column_int(stmt, index))
    }

    private func colOptDouble(_ stmt: OpaquePointer?, _ index: Int32) -> Double? {
        sqlite3_column_type(stmt, index) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, index)
    }

    private func isoNow() -> String {
        ISO8601DateFormatter().string(from: Date())
    }
}
