/*
 Hypnos - where a downloaded SubDL subtitle is kept, with the timing the viewer settled on

 One place for every platform. A subtitle is searched for and downloaded once per video; after that it is
 *stored*, so the next time the video opens the finder marks it as downloaded, the player shows it at once
 and applies the timing correction the viewer made.

 - `ServerSubtitleStore`: a Jellyfin Library title on a server whose plugin has a SubDL key. The server
   downloads (Jellyfin's RemoteSearch, so it is also one of the item's tracks for other clients), keeps the
   archive and remembers the timing per item (`SubdlSubtitles/Items/{id}`), so a subtitle fixed on one
   device is right on every other, and the account's daily downloads are spent once.
 - `LocalSubtitleStore`: everything else (a file, a Stash scene, a title whose server has no key), with this
   device's own SubDL key. Kept under Application Support, per video, with the timing beside it.
 */

import CryptoKit
import Foundation

/// A subtitle already stored for a video.
struct SavedSubtitle: Codable, Hashable, Sendable {
    /// The result id (SubDL's `n_id`, or the plugin's provider id).
    var id: String
    /// Two-letter code.
    var language: String
    var release: String
    /// Seconds; positive shows each cue later.
    var delay: Double
}

protocol OnlineSubtitleStore: Sendable {
    /// Where the subtitle ends up, for the finder's note; nil when it stays on this device.
    var keptNote: String? { get }
    func saved(for query: OnlineSubtitleQuery) async -> [SavedSubtitle]
    func search(_ query: OnlineSubtitleQuery) async throws -> [OnlineSubtitleResult]
    /// The subtitle as a file `SubtitleController.loadFile` reads, downloading it first when it isn't stored.
    func file(for result: OnlineSubtitleResult, query: OnlineSubtitleQuery) async throws -> URL
    func setDelay(_ seconds: Double, for id: String, query: OnlineSubtitleQuery) async
}

enum OnlineSubtitleStores {
    /// The server's store when the video is a Library title and its plugin has a SubDL key, else this device's.
    @MainActor
    static func store(for query: OnlineSubtitleQuery) async -> any OnlineSubtitleStore {
        if let itemId = query.jellyfinItemId, let library = LibraryService.current(),
           let status = await library.subdlStatus(), status.configured {
            return ServerSubtitleStore(library: library, itemId: itemId)
        }
        // A Library title whose server has no SubDL key: kept on this device only, and the finder says so.
        return LocalSubtitleStore(isLibraryTitle: query.jellyfinItemId != nil)
    }

    static func twoLetter(_ code: String) -> String {
        let lower = code.lowercased()
        if lower.count == 2 { return lower }
        return Locale.Language(identifier: lower).languageCode?.identifier(.alpha2) ?? lower
    }
}

// MARK: - Server

struct ServerSubtitleStore: OnlineSubtitleStore {
    let library: JellyfinLibrary
    let itemId: String

    var keptNote: String? { String(localized: "Saved on your Jellyfin server, so every device has it.") }

    func saved(for query: OnlineSubtitleQuery) async -> [SavedSubtitle] {
        ((try? await library.savedSubtitles(itemId: itemId)) ?? []).map {
            SavedSubtitle(id: $0.Id, language: OnlineSubtitleStores.twoLetter($0.Language), release: $0.Release, delay: $0.Delay)
        }
    }

    func search(_ query: OnlineSubtitleQuery) async throws -> [OnlineSubtitleResult] {
        try await library.remoteSubtitleSearch(itemId: itemId, language: query.language)
    }

    func file(for result: OnlineSubtitleResult, query: OnlineSubtitleQuery) async throws -> URL {
        if !result.isSaved {
            try await library.downloadRemoteSubtitle(itemId: itemId, subtitleId: result.nID)
            // Jellyfin answers 204 to a refused download; the plugin knows whether it really has the file.
            guard try await library.recordSavedSubtitle(itemId: itemId, subtitleId: result.nID,
                                                        language: query.language, release: result.release) else {
                if let status = await library.subdlStatus(), status.remaining == 0 {
                    throw OnlineSubtitleError.message(String(localized: "The server has used today's \(status.dailyBudget) SubDL downloads. Try again tomorrow."))
                }
                throw OnlineSubtitleError.message(String(localized: "The server didn't add that subtitle. Try another one."))
            }
        }
        let data = try await library.savedSubtitleData(itemId: itemId, subtitleId: result.nID)
        return try SubtitleDownloads.write(data, named: result.release, season: query.season, episode: query.episode)
    }

    func setDelay(_ seconds: Double, for id: String, query: OnlineSubtitleQuery) async {
        await library.setSavedSubtitleDelay(itemId: itemId, subtitleId: id, seconds: seconds)
    }
}

// MARK: - This device

struct LocalSubtitleStore: OnlineSubtitleStore {
    /// The video is a Library title, so a server key would have kept it for every device.
    var isLibraryTitle = false

    var keptNote: String? {
        isLibraryTitle
            ? String(localized: "Kept on this device only. Add your SubDL key in the Jellyfin plugin's settings and the server keeps one copy for every device, which saves SubDL's daily downloads.")
            : nil
    }

    private struct Entry: Codable {
        var saved: SavedSubtitle
        var file: String
    }

    private static let lock = NSLock()

    private static func locked<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    private static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SubtitleStore", isDirectory: true)
    }

    /// One folder per video: its file name, else "Series S02E16" or "Title Year".
    private static func folder(for query: OnlineSubtitleQuery) -> URL {
        let digest = SHA256.hash(data: Data(query.searchFileName.lowercased().utf8))
        return root.appendingPathComponent(digest.prefix(10).map { String(format: "%02x", $0) }.joined(), isDirectory: true)
    }

    private static func load(_ folder: URL) -> [Entry] {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("index.json")) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    private static func store(_ entries: [Entry], in folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var folder = folder
        if let data = try? JSONEncoder().encode(entries) { try? data.write(to: folder.appendingPathComponent("index.json"), options: .atomic) }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }

    func saved(for query: OnlineSubtitleQuery) async -> [SavedSubtitle] {
        let folder = Self.folder(for: query)
        return Self.locked {
            Self.load(folder).filter { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.file).path) }.map(\.saved)
        }
    }

    func search(_ query: OnlineSubtitleQuery) async throws -> [OnlineSubtitleResult] {
        try await OnlineSubtitleSearch.search(query)
    }

    func file(for result: OnlineSubtitleResult, query: OnlineSubtitleQuery) async throws -> URL {
        let folder = Self.folder(for: query)
        let existing = Self.locked { Self.load(folder).first { $0.saved.id == result.nID } }
        if let existing {
            let url = folder.appendingPathComponent(existing.file)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        let temporary = try await OnlineSubtitleSearch.download(result, for: query)
        // Kept in a folder of the id's own, under the release's name, so the track menu reads well.
        let idFolder = folder.appendingPathComponent(result.nID.replacingOccurrences(of: "/", with: "-"), isDirectory: true)
        let kept = idFolder.appendingPathComponent(temporary.lastPathComponent)
        try FileManager.default.createDirectory(at: idFolder, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: kept)
        try FileManager.default.moveItem(at: temporary, to: kept)
        let language = OnlineSubtitleStores.twoLetter(query.language)
        let file = "\(idFolder.lastPathComponent)/\(kept.lastPathComponent)"
        Self.locked {
            var entries = Self.load(folder).filter { $0.saved.id != result.nID }
            entries.append(Entry(saved: SavedSubtitle(id: result.nID, language: language, release: result.release, delay: 0), file: file))
            Self.store(entries, in: folder)
        }
        return kept
    }

    func setDelay(_ seconds: Double, for id: String, query: OnlineSubtitleQuery) async {
        let folder = Self.folder(for: query)
        Self.locked {
            var entries = Self.load(folder)
            guard let index = entries.firstIndex(where: { $0.saved.id == id }) else { return }
            entries[index].saved.delay = seconds
            Self.store(entries, in: folder)
        }
    }
}
