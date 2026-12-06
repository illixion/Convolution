/*
 Hypnos - Local Music: library root management, security-scoped bookmarks,
 scan/reorganize lifecycle, and `MusicBackend` registration.
 */

import Foundation
import Observation

@MainActor @Observable
final class LocalMusicLibraryManager {
    static let shared = LocalMusicLibraryManager()

    private static let bookmarkKey = "localMusic.rootBookmark"

    private(set) var rootURL: URL?
    private(set) var store: LocalMusicStore?
    private(set) var stats: LocalMusicLibraryStats?
    private(set) var isBusy = false
    private(set) var statusMessage: String?
    var organizationConfig: MusicOrganizationConfig = MusicOrganizationConfig.load() {
        didSet { organizationConfig.save() }
    }

    @ObservationIgnored private var securityScopedActive = false
    @ObservationIgnored private var activeBackend: LocalMusicBackend?

    private init() {}

    func start() {
        restoreBookmark()
        MusicService.shared.localBackendProvider = { [weak self] in
            self?.activeBackend
        }
        MusicService.shared.notifyChanged()
    }

    static var defaultDatabaseURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return appSupport
            .appendingPathComponent("Convolution", isDirectory: true)
            .appendingPathComponent("MusicLibrary.sqlite")
    }

    var isConfigured: Bool { rootURL != nil && store != nil }

    func setLibraryRoot(_ url: URL) {
        stopAccessingRoot()
        let resolved = url.standardizedFileURL
        #if os(macOS)
        if let bookmark = try? resolved.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) {
            HypnosDefaults.store.set(bookmark, forKey: Self.bookmarkKey)
        }
        securityScopedActive = resolved.startAccessingSecurityScopedResource()
        #else
        if let bookmark = try? resolved.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            HypnosDefaults.store.set(bookmark, forKey: Self.bookmarkKey)
        }
        #endif
        openStore(at: resolved)
    }

    func clearLibraryRoot() {
        stopAccessingRoot()
        HypnosDefaults.store.removeObject(forKey: Self.bookmarkKey)
        rootURL = nil
        store = nil
        stats = nil
        activeBackend = nil
        MusicService.shared.notifyChanged()
    }

    func refreshStats() async {
        guard let store else { stats = nil; return }
        stats = try? await store.stats()
    }

    func scanNow(exportMissingArt: Bool = true) async {
        guard let rootURL, let store, !isBusy else { return }
        isBusy = true
        statusMessage = String(localized: "Scanning music library…")
        defer { isBusy = false }
        do {
            let summary = try await LocalMusicImporter.scanLibrary(rootURL: rootURL, config: organizationConfig, store: store, exportMissingArt: exportMissingArt)
            stats = try? await store.stats()
            statusMessage = String(localized: "Scan complete: \(summary.addedOrUpdated) updated, \(summary.unchanged) unchanged.")
            MusicService.shared.notifyChanged()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func reorganizeNow() async {
        guard let rootURL, let store, !isBusy else { return }
        isBusy = true
        statusMessage = String(localized: "Reorganizing music files…")
        defer { isBusy = false }
        do {
            let moved = try await LocalMusicImporter.reorganizeLibrary(rootURL: rootURL, config: organizationConfig, store: store)
            stats = try? await store.stats()
            statusMessage = String(localized: "Reorganized \(moved) file\(moved == 1 ? "" : "s").")
            MusicService.shared.notifyChanged()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func exportMissingArtworkNow() async {
        guard let rootURL, let store, !isBusy else { return }
        isBusy = true
        statusMessage = String(localized: "Exporting album art…")
        defer { isBusy = false }
        do {
            let count = try await LocalMusicImporter.exportMissingAlbumArt(rootURL: rootURL, config: organizationConfig, store: store)
            statusMessage = String(localized: "Exported \(count) album cover\(count == 1 ? "" : "s").")
            MusicService.shared.notifyChanged()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func restoreBookmark() {
        guard let data = HypnosDefaults.store.data(forKey: Self.bookmarkKey) else { return }
        var stale = false
        #if os(macOS)
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale) else { return }
        securityScopedActive = url.startAccessingSecurityScopedResource()
        if stale, let refreshed = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) {
            HypnosDefaults.store.set(refreshed, forKey: Self.bookmarkKey)
        }
        #else
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else { return }
        #endif
        openStore(at: url.standardizedFileURL)
    }

    private func openStore(at root: URL) {
        do {
            let store = try LocalMusicStore(databaseURL: Self.defaultDatabaseURL)
            self.rootURL = root
            self.store = store
            self.activeBackend = LocalMusicBackend(store: store, rootURL: root)
            MusicService.shared.notifyChanged()
            Task { await refreshStats() }
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func stopAccessingRoot() {
        if securityScopedActive, let rootURL {
            rootURL.stopAccessingSecurityScopedResource()
        }
        securityScopedActive = false
    }
}
