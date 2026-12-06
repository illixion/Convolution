import AVFoundation
import Foundation
import MediaPlayer
import Observation

// Stubs for standalone compilation without RAVEMedia / AppModel.
@MainActor @Observable final class FilmSession {
    static let shared = FilmSession()
    var server = ""
    var apiKey = ""
}
@MainActor final class JellyfinAuth {
    struct Session { let userId: String; let accessToken: String }
    static let shared = JellyfinAuth()
    var session: Session?
}
@MainActor final class SleepTimer {
    static let shared = SleepTimer()
    func register(_ owner: AnyObject, pause: @escaping @MainActor () -> Bool) {}
}
enum EQAttachResult: Equatable, Sendable { case attached }
@MainActor enum MusicEngineHooks {
    static func makeProcessor() -> MusicSampleProcessor? { nil }
    static var hasEqualizer: Bool { false }
    static func log(failure message: String) {}
}
enum AudioSessionConfig {
    static func configureMixedPlayback() {}
    static func configureExclusiveMusicPlayback() {}
}
struct RAVEWatchNowPlaying: Sendable {
    let itemId: String; let title: String; let subtitle: String
    let position: Double; let duration: Double; let rate: Double
}
@MainActor final class HypnosWatchSync {
    static let shared = HypnosWatchSync()
    func publishNowPlaying(_ info: RAVEWatchNowPlaying) {}
    func clearNowPlaying() {}
}
actor JellyfinLibrary {
    init() {}
    init(baseURL: URL, accessToken: String, userId: String?) {}
    nonisolated var hasUserSession: Bool { false }
    func musicPage(_ request: MusicRequest, start: Int, limit: Int = 60) async throws -> JellyfinMusicPage { JellyfinMusicPage(Items: [], TotalRecordCount: 0) }
    func musicItem(id: String) async throws -> JellyfinMusicItem { throw LocalMusicStoreError.notFound }
    func musicItems(ids: [String]) async throws -> [JellyfinMusicItem] { [] }
    func musicSearchPage(kind: MusicSearchKind, start: Int, limit: Int) async throws -> (docs: [MusicSearchDoc], total: Int) { ([], 0) }
    func musicInstantMix(id: String, limit: Int = 50) async throws -> [JellyfinMusicItem] { [] }
    func setFavorite(itemId: String, favorite: Bool) async throws {}
    func setMusicRating(id: String, stars: Int?) async throws {}
    func musicLyrics(id: String) async throws -> MusicLyrics? { nil }
    func musicPlaylists() async throws -> [JellyfinMusicItem] { [] }
    func createMusicPlaylist(name: String, itemIDs: [String]) async throws -> String { "" }
    func addToMusicPlaylist(id: String, itemIDs: [String]) async throws {}
    func removeFromMusicPlaylist(id: String, entryIDs: [String]) async throws {}
    func moveMusicPlaylistItem(playlistID: String, entryID: String, to index: Int) async throws {}
    func renameMusicPlaylist(id: String, name: String) async throws {}
    func deleteMusicPlaylist(id: String) async throws {}
    func isAdministrator() async throws -> Bool { false }
}

@main struct LocalMusicChecks {
    @MainActor static func main() async throws {
        // 1. Organization template rendering & sanitization
        let config = MusicOrganizationConfig(
            folderTemplate: "{AlbumArtist}/{Year} - {Album}",
            fileTemplate: "{DiscPrefix}{Track2} {Title}",
            groupCompilations: true,
            exportAlbumArt: true,
            albumArtFilename: "cover.jpg",
            artworkJPEGQuality: 0.9,
            skipDuplicates: true,
            importMode: .copy
        )
        config.save()
        let singlePath = MusicOrganizationTemplate.renderRelativePath(
            config: config,
            fields: MusicTemplateFields(
                albumArtist: "Artist: One/Two",
                artist: "Artist: One/Two",
                album: "Debut?",
                year: 2022,
                discNumber: 1,
                discTotal: 1,
                trackNumber: 3,
                title: "Song*Name",
                genre: "Electronic",
                ext: "flac",
                isCompilation: false
            )
        )
        precondition(singlePath == "Artist_ One_Two/2022 - Debut_/03 Song_Name.flac", "Unexpected rendered path: \(singlePath)")

        let multiDiscPath = MusicOrganizationTemplate.renderRelativePath(
            config: config,
            fields: MusicTemplateFields(
                albumArtist: "Band",
                artist: "Band",
                album: "Double",
                year: 1999,
                discNumber: 2,
                discTotal: 2,
                trackNumber: 5,
                title: "Track Five",
                genre: "Rock",
                ext: "m4a",
                isCompilation: false
            )
        )
        precondition(multiDiscPath == "Band/1999 - Double/2-05 Track Five.m4a", "Unexpected multi-disc path: \(multiDiscPath)")

        let compPath = MusicOrganizationTemplate.renderRelativePath(
            config: config,
            fields: MusicTemplateFields(
                albumArtist: "Various",
                artist: "Guest",
                album: "Soundtrack",
                year: 2020,
                discNumber: 1,
                discTotal: 1,
                trackNumber: 1,
                title: "Intro",
                genre: "Synthwave",
                ext: "mp3",
                isCompilation: true
            )
        )
        precondition(compPath == "Compilations/Soundtrack/01 Intro.mp3", "Unexpected compilation path: \(compPath)")
        print("Organization template rendering & sanitization: PASS")

        // 2. Generate real audio fixtures + cover art using ffmpeg in temp workspace
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("hypnos-local-music-\(UUID().uuidString)", isDirectory: true)
        let stagingDir = tempRoot.appendingPathComponent("staging", isDirectory: true)
        let libraryDir = tempRoot.appendingPathComponent("library", isDirectory: true)
        let dbURL = tempRoot.appendingPathComponent("MusicLibrary.sqlite")
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: libraryDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let coverSrc = stagingDir.appendingPathComponent("art.png")
        try runFFmpeg(["-y", "-f", "lavfi", "-i", "color=c=0x2266aa:s=128x128", "-frames:v", "1", coverSrc.path])

        let flac1 = stagingDir.appendingPathComponent("raw1.flac")
        try runFFmpeg([
            "-y", "-f", "lavfi", "-i", "sine=frequency=440:duration=1",
            "-i", coverSrc.path, "-map", "0:a", "-map", "1:v", "-disposition:v:0", "attached_pic",
            "-metadata", "title=First Light",
            "-metadata", "artist=Solaris",
            "-metadata", "album_artist=Solaris",
            "-metadata", "album=Horizon",
            "-metadata", "genre=Ambient",
            "-metadata", "date=2024",
            "-metadata", "track=1/2",
            flac1.path
        ])

        let flac2 = stagingDir.appendingPathComponent("raw2.flac")
        try runFFmpeg([
            "-y", "-f", "lavfi", "-i", "sine=frequency=523.25:duration=1",
            "-metadata", "title=Second Wind",
            "-metadata", "artist=Solaris",
            "-metadata", "album_artist=Solaris",
            "-metadata", "album=Horizon",
            "-metadata", "genre=Ambient",
            "-metadata", "date=2024",
            "-metadata", "track=2/2",
            flac2.path
        ])

        let m4a3 = stagingDir.appendingPathComponent("raw3.m4a")
        try runFFmpeg([
            "-y", "-f", "lavfi", "-i", "sine=frequency=659.25:duration=1",
            "-c:a", "aac",
            "-metadata", "title=Night Pulse",
            "-metadata", "artist=Vesper",
            "-metadata", "album_artist=Vesper",
            "-metadata", "album=Nocturne",
            "-metadata", "genre=Electronic",
            "-metadata", "date=2023",
            "-metadata", "track=1",
            m4a3.path
        ])

        // 3. Import plan & execution + cover.jpg export
        let store = try LocalMusicStore(databaseURL: dbURL)
        let plan = await LocalMusicImporter.planImport(urls: [stagingDir], rootURL: libraryDir, config: config, store: store)
        precondition(plan.count == 3, "Expected 3 planned tracks, got \(plan.count)")
        let summary = await LocalMusicImporter.executeImport(plan: plan, rootURL: libraryDir, config: config, store: store)
        precondition(summary.imported == 3 && summary.failed.isEmpty, "Import failed: \(summary)")

        let expectedTrack1 = libraryDir.appendingPathComponent("Solaris/2024 - Horizon/01 First Light.flac")
        let expectedCover = libraryDir.appendingPathComponent("Solaris/2024 - Horizon/cover.jpg")
        precondition(FileManager.default.fileExists(atPath: expectedTrack1.path), "Organized track 1 missing")
        precondition(FileManager.default.fileExists(atPath: expectedCover.path), "Exported cover.jpg missing")
        print("Import + organization + cover.jpg export: PASS")

        // 4. Duplicate detection
        let dupPlan = await LocalMusicImporter.planImport(urls: [flac1], rootURL: libraryDir, config: config, store: store)
        precondition(dupPlan.count == 1 && dupPlan[0].isDuplicate, "Duplicate detection failed")
        let dupSummary = await LocalMusicImporter.executeImport(plan: dupPlan, rootURL: libraryDir, config: config, store: store)
        precondition(dupSummary.skippedDuplicates == 1 && dupSummary.imported == 0, "Duplicate skip failed")
        print("Duplicate detection & skip: PASS")

        // 5. Catalog queries, user state, playlists, smart playlists, autoplay
        let backend = LocalMusicBackend(store: store, rootURL: libraryDir)
        let recentPage = try await backend.musicPage(MusicRequest(section: .recent), start: 0, limit: 60)
        precondition(recentPage.Items.count == 2, "Expected 2 albums, got \(recentPage.Items.count)")
        let songsPage = try await backend.musicPage(MusicRequest(section: .songs), start: 0, limit: 60)
        precondition(songsPage.Items.count == 3, "Expected 3 songs, got \(songsPage.Items.count)")
        let genresPage = try await backend.musicPage(MusicRequest(section: .genres), start: 0, limit: 60)
        precondition(genresPage.Items.count == 2, "Expected 2 genres, got \(genresPage.Items.count)")

        let firstSong = songsPage.Items.first { $0.Name == "First Light" }!
        try await backend.setFavorite(itemId: firstSong.id, favorite: true)
        try await backend.setMusicRating(id: firstSong.id, stars: 5)
        await backend.reportPlaybackStopped(item: firstSong, sessionID: "s1", seconds: 1.0, countedListen: true, restoring: nil)

        // Manual playlist
        let pid = try await backend.createMusicPlaylist(name: "Favorites Mix", itemIDs: [firstSong.id])
        let playlistSongs = try await backend.musicPage(MusicRequest(section: .songs, playlistID: pid), start: 0, limit: 60)
        precondition(playlistSongs.Items.count == 1 && playlistSongs.Items[0].id == firstSong.id)

        // Smart playlist
        let smartSpec = MusicSmartPlaylistSpec(
            matchAll: true,
            rules: [
                MusicSmartRule(field: .genre, op: .equals, value: "Ambient"),
                MusicSmartRule(field: .isFavorite, op: .isTrue, value: "")
            ],
            sortBy: .title,
            sortDescending: false,
            limit: 10
        )
        let spid = try await backend.createSmartPlaylist(name: "Ambient Favs", spec: smartSpec)
        let smartSongs = try await backend.musicPage(MusicRequest(section: .songs, playlistID: spid), start: 0, limit: 60)
        precondition(smartSongs.Items.count == 1 && smartSongs.Items[0].Name == "First Light", "Smart playlist evaluation failed")

        // Autoplay
        let autoplay = try await backend.autoplayTracks(seededBy: [firstSong], excluding: [firstSong.id], limit: 5)
        precondition(autoplay.count == 2 && !autoplay.contains(where: { $0.id == firstSong.id }), "Autoplay returned unexpected tracks")
        print("Catalog, playlists, smart playlists & autoplay: PASS")

        // 6. Metadata edit + file reorganization preserves track ID, user state & playlists
        let edit = LocalMusicTrackEdit(
            title: "First Light (Remastered)",
            sortTitle: "First Light",
            artist: "Solaris",
            albumArtist: "Solaris",
            album: "Horizon",
            composer: "",
            genre: "Ambient",
            year: 2025,
            trackNumber: 1,
            discNumber: 1,
            isCompilation: false,
            comment: "Edited in test",
            lyrics: "[00:00.50]Hello world"
        )
        try await backend.saveLocalMetadata(id: firstSong.id, edit: edit, reorganize: true, artworkData: nil)
        let updatedSong = try await backend.musicItem(id: firstSong.id)
        precondition(updatedSong.Name == "First Light (Remastered)" && updatedSong.UserData?.IsFavorite == true, "Metadata edit or user state lost")
        let movedFile = libraryDir.appendingPathComponent("Solaris/2025 - Horizon/01 First Light (Remastered).flac")
        precondition(FileManager.default.fileExists(atPath: movedFile.path), "File reorganization after edit failed")
        let lyrics = try await backend.musicLyrics(id: firstSong.id)
        precondition(lyrics?.isSynced == true && lyrics?.lines.first?.text == "Hello world", "Lyrics parsing failed")
        print("Metadata edit, reorganization & LRC lyrics: PASS")

        // 7. Re-scan reconciles external moves without losing track IDs or playlists
        let externalDir = libraryDir.appendingPathComponent("MovedByUser", isDirectory: true)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)
        let externalDest = externalDir.appendingPathComponent("relocated.flac")
        try FileManager.default.moveItem(at: movedFile, to: externalDest)
        let scanSummary = try await LocalMusicImporter.scanLibrary(rootURL: libraryDir, config: config, store: store, exportMissingArt: false)
        precondition(scanSummary.addedOrUpdated >= 1 && scanSummary.missingMarked == 0, "Move reconciliation failed: \(scanSummary)")
        let afterScanPlaylist = try await backend.musicPage(MusicRequest(section: .songs, playlistID: pid), start: 0, limit: 60)
        precondition(afterScanPlaylist.Items.count == 1 && afterScanPlaylist.Items[0].id == firstSong.id, "Playlist membership lost after external move")
        print("External move reconciliation preserves IDs & playlists: PASS")
    }

    private static func runFFmpeg(_ args: [String]) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        proc.arguments = ["-nostdin"] + args
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()
        precondition(proc.terminationStatus == 0, "ffmpeg failed with status \(proc.terminationStatus)")
    }
}
