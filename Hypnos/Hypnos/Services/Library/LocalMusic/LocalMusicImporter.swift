/*
 Hypnos - Local Music: importer, library scanner, album art exporter, and file reorganizer.
 */

import Foundation

struct MusicImportPlanItem: Identifiable, Sendable {
    let id = UUID()
    let sourceURL: URL
    var scanned: LocalMusicScannedTrack
    var proposedRelativePath: String
    var isDuplicate: Bool
    var existingTrackID: String?
    var include: Bool = true
}

struct MusicImportSummary: Sendable, Equatable {
    var imported: Int = 0
    var skippedDuplicates: Int = 0
    var failed: [(filename: String, reason: String)] = []

    static func == (lhs: MusicImportSummary, rhs: MusicImportSummary) -> Bool {
        lhs.imported == rhs.imported && lhs.skippedDuplicates == rhs.skippedDuplicates && lhs.failed.count == rhs.failed.count
    }
}

struct MusicScanSummary: Sendable, Equatable {
    var addedOrUpdated: Int = 0
    var unchanged: Int = 0
    var missingMarked: Int = 0
    var artExported: Int = 0
}

enum LocalMusicImporter {
    /// Collects all supported audio files from a mixed list of file and directory URLs.
    static func collectAudioFiles(from urls: [URL]) -> [URL] {
        let fm = FileManager.default
        var seen = Set<URL>()
        var result: [URL] = []
        for url in urls {
            let standardized = url.standardizedFileURL
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: standardized.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if let enumerator = fm.enumerator(
                    at: standardized,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                ) {
                    for case let fileURL as URL in enumerator {
                        let clean = fileURL.standardizedFileURL
                        if LocalMusicMetadata.isSupportedAudioFile(clean), seen.insert(clean).inserted {
                            result.append(clean)
                        }
                    }
                }
            } else if LocalMusicMetadata.isSupportedAudioFile(standardized), seen.insert(standardized).inserted {
                result.append(standardized)
            }
        }
        return result.sorted { $0.path < $1.path }
    }

    static func planImport(
        urls: [URL],
        rootURL: URL,
        config: MusicOrganizationConfig,
        store: LocalMusicStore,
        progress: (@Sendable (Int, Int) -> Void)? = nil
    ) async -> [MusicImportPlanItem] {
        let files = collectAudioFiles(from: urls)
        let total = files.count
        var plan: [MusicImportPlanItem] = []
        plan.reserveCapacity(total)

        for (index, fileURL) in files.enumerated() {
            let scanned = await LocalMusicMetadata.scan(url: fileURL)
            let proposed = MusicOrganizationTemplate.renderRelativePath(config: config, fields: scanned.templateFields)
            let existingByFP = try? await store.findTrack(byFingerprint: scanned.contentFingerprint)
            let existingByPath = try? await store.findTrack(byRelativePath: proposed)
            let duplicateID = existingByFP?.id ?? existingByPath
            plan.append(MusicImportPlanItem(
                sourceURL: fileURL,
                scanned: scanned,
                proposedRelativePath: proposed,
                isDuplicate: duplicateID != nil,
                existingTrackID: duplicateID,
                include: !(duplicateID != nil && config.skipDuplicates)
            ))
            progress?(index + 1, total)
        }
        return plan
    }

    /// Re-computes proposed relative paths in an existing plan after the user edits naming/folder templates.
    static func refreshPlanPaths(_ plan: [MusicImportPlanItem], config: MusicOrganizationConfig) -> [MusicImportPlanItem] {
        plan.map { item in
            var copy = item
            copy.proposedRelativePath = MusicOrganizationTemplate.renderRelativePath(config: config, fields: item.scanned.templateFields)
            return copy
        }
    }

    static func executeImport(
        plan: [MusicImportPlanItem],
        rootURL: URL,
        config: MusicOrganizationConfig,
        store: LocalMusicStore,
        progress: (@Sendable (Int, Int, String) -> Void)? = nil
    ) async -> MusicImportSummary {
        let fm = FileManager.default
        let selected = plan.filter(\.include)
        var summary = MusicImportSummary()
        summary.skippedDuplicates = plan.filter { !$0.include && $0.isDuplicate }.count

        for (index, item) in selected.enumerated() {
            progress?(index + 1, selected.count, item.scanned.title)
            if item.isDuplicate && config.skipDuplicates {
                summary.skippedDuplicates += 1
                try? await store.recordImportHistory(
                    sourcePath: item.sourceURL.path,
                    destPath: item.proposedRelativePath,
                    trackID: item.existingTrackID,
                    status: "skipped",
                    error: nil
                )
                continue
            }

            do {
                let targetRel: String
                let destURL: URL
                let sourceInsideRoot = isInside(item.sourceURL, root: rootURL)

                if config.importMode == .reference && sourceInsideRoot,
                   let existingRel = relativePath(of: item.sourceURL, under: rootURL) {
                    targetRel = existingRel
                    destURL = item.sourceURL
                } else {
                    let resolved = MusicOrganizationTemplate.resolveUniqueURL(root: rootURL, relativePath: item.proposedRelativePath)
                    destURL = resolved.url
                    targetRel = resolved.relativePath
                    try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)

                    if item.sourceURL.standardizedFileURL != destURL.standardizedFileURL {
                        switch config.importMode {
                        case .copy, .reference:
                            try copyAtomically(from: item.sourceURL, to: destURL)
                        case .move:
                            try moveOrCopyDelete(from: item.sourceURL, to: destURL)
                        }
                    }
                }

                let artRel = exportAlbumArtIfNeeded(
                    scanned: item.scanned,
                    albumFolder: destURL.deletingLastPathComponent(),
                    rootURL: rootURL,
                    config: config
                )

                // Re-read attrs from destination so mtime/size match the managed file.
                var finalScanned = item.scanned
                if let attrs = try? destURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) {
                    let size = Int64(attrs.fileSize ?? Int(item.scanned.fileSize))
                    let mtime = attrs.contentModificationDate?.timeIntervalSince1970 ?? item.scanned.mtime
                    finalScanned = LocalMusicScannedTrack(
                        sourceURL: destURL,
                        relativePath: targetRel,
                        fileSize: size,
                        mtime: mtime,
                        contentFingerprint: item.scanned.contentFingerprint,
                        title: item.scanned.title,
                        sortTitle: item.scanned.sortTitle,
                        artist: item.scanned.artist,
                        albumArtist: item.scanned.albumArtist,
                        album: item.scanned.album,
                        composer: item.scanned.composer,
                        genre: item.scanned.genre,
                        year: item.scanned.year,
                        trackNumber: item.scanned.trackNumber,
                        trackTotal: item.scanned.trackTotal,
                        discNumber: item.scanned.discNumber,
                        discTotal: item.scanned.discTotal,
                        isCompilation: item.scanned.isCompilation,
                        durationSeconds: item.scanned.durationSeconds,
                        container: item.scanned.container,
                        codec: item.scanned.codec,
                        sampleRate: item.scanned.sampleRate,
                        bitDepth: item.scanned.bitDepth,
                        bitrate: item.scanned.bitrate,
                        channels: item.scanned.channels,
                        replayGainTrackDB: item.scanned.replayGainTrackDB,
                        replayGainAlbumDB: item.scanned.replayGainAlbumDB,
                        lyrics: item.scanned.lyrics,
                        comment: item.scanned.comment,
                        embeddedArtworkData: item.scanned.embeddedArtworkData,
                        sidecarArtworkURL: item.scanned.sidecarArtworkURL
                    )
                }

                let trackID = try await store.upsertScannedTrack(finalScanned, relativePath: targetRel, artworkRelativePath: artRel)
                try? await store.recordImportHistory(sourcePath: item.sourceURL.path, destPath: targetRel, trackID: trackID, status: "imported", error: nil)
                summary.imported += 1
            } catch {
                summary.failed.append((item.sourceURL.lastPathComponent, error.localizedDescription))
                try? await store.recordImportHistory(sourcePath: item.sourceURL.path, destPath: item.proposedRelativePath, trackID: nil, status: "failed", error: error.localizedDescription)
            }
        }
        return summary
    }

    /// Scans `rootURL` for new, modified, moved, or vanished tracks, and optionally exports missing `cover.jpg` files.
    static func scanLibrary(
        rootURL: URL,
        config: MusicOrganizationConfig,
        store: LocalMusicStore,
        exportMissingArt: Bool = true,
        progress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> MusicScanSummary {
        let files = collectAudioFiles(from: [rootURL])
        let existing = try await store.existingRelativePaths()
        var seenTrackIDs = Set<String>()
        var summary = MusicScanSummary()

        for (index, fileURL) in files.enumerated() {
            progress?(index + 1, files.count)
            guard let rel = relativePath(of: fileURL, under: rootURL) else { continue }

            let attrs = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let fileSize = Int64(attrs?.fileSize ?? 0)
            let mtime = attrs?.contentModificationDate?.timeIntervalSince1970 ?? 0

            if let prev = existing[rel], prev.fileSize == fileSize, abs(prev.mtime - mtime) < 0.5 {
                seenTrackIDs.insert(prev.id)
                summary.unchanged += 1
                continue
            }

            let scanned = await LocalMusicMetadata.scan(url: fileURL, relativePath: rel)
            let artRel: String?
            if exportMissingArt {
                let beforeExists = FileManager.default.fileExists(atPath: fileURL.deletingLastPathComponent().appendingPathComponent(MusicOrganizationTemplate.sanitizedArtworkFilename(config.albumArtFilename)).path)
                artRel = exportAlbumArtIfNeeded(
                    scanned: scanned,
                    albumFolder: fileURL.deletingLastPathComponent(),
                    rootURL: rootURL,
                    config: config
                )
                if !beforeExists && artRel != nil { summary.artExported += 1 }
            } else {
                artRel = scanned.sidecarArtworkURL.flatMap { relativePath(of: $0, under: rootURL) }
            }
            let trackID = try await store.upsertScannedTrack(scanned, relativePath: rel, artworkRelativePath: artRel)
            seenTrackIDs.insert(trackID)
            summary.addedOrUpdated += 1
        }

        let vanishedIDs = existing.values.map(\.id).filter { !seenTrackIDs.contains($0) }
        if !vanishedIDs.isEmpty {
            try await store.markMissing(ids: vanishedIDs)
            summary.missingMarked = vanishedIDs.count
        }
        return summary
    }

    /// Exports `cover.jpg` (or configured filename) into every album folder that has embedded/sidecar art but lacks the file.
    static func exportMissingAlbumArt(
        rootURL: URL,
        config: MusicOrganizationConfig,
        store: LocalMusicStore
    ) async throws -> Int {
        let records = try await store.allActiveTrackRecords()
        let artName = MusicOrganizationTemplate.sanitizedArtworkFilename(config.albumArtFilename)
        let byAlbum = Dictionary(grouping: records, by: \.albumID)
        var exported = 0

        for (albumID, tracks) in byAlbum {
            guard let first = tracks.first else { continue }
            let trackURL = rootURL.appendingPathComponent(first.relativePath)
            let albumDir = trackURL.deletingLastPathComponent()
            let artURL = albumDir.appendingPathComponent(artName)
            guard let relArt = relativePath(of: artURL, under: rootURL) else { continue }

            if FileManager.default.fileExists(atPath: artURL.path) {
                try? await store.updateArtworkForAlbum(albumID: albumID, artworkRelativePath: relArt)
                continue
            }
            for track in tracks {
                let url = rootURL.appendingPathComponent(track.relativePath)
                let scanned = await LocalMusicMetadata.scan(url: url, relativePath: track.relativePath)
                if let exportedRel = exportAlbumArtIfNeeded(scanned: scanned, albumFolder: albumDir, rootURL: rootURL, config: config) {
                    try? await store.updateArtworkForAlbum(albumID: albumID, artworkRelativePath: exportedRel)
                    exported += 1
                    break
                }
            }
        }
        return exported
    }

    /// Moves managed tracks in `rootURL` to match the current `MusicOrganizationConfig`.
    static func reorganizeLibrary(
        rootURL: URL,
        config: MusicOrganizationConfig,
        store: LocalMusicStore,
        progress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> Int {
        let records = try await store.allActiveTrackRecords()
        let fm = FileManager.default
        var movedCount = 0

        for (index, rec) in records.enumerated() {
            progress?(index + 1, records.count)
            let currentURL = rootURL.appendingPathComponent(rec.relativePath)
            guard fm.fileExists(atPath: currentURL.path) else { continue }

            let fields = MusicTemplateFields(
                albumArtist: rec.albumArtist,
                artist: rec.artist,
                album: rec.album,
                year: rec.year,
                discNumber: rec.discNumber,
                discTotal: rec.discTotal,
                trackNumber: rec.trackNumber,
                title: rec.title,
                genre: rec.genre.isEmpty ? nil : rec.genre,
                ext: currentURL.pathExtension.lowercased(),
                isCompilation: rec.isCompilation
            )
            let desiredRel = MusicOrganizationTemplate.renderRelativePath(config: config, fields: fields)
            let resolved = MusicOrganizationTemplate.resolveUniqueURL(root: rootURL, relativePath: desiredRel, ignoring: currentURL)
            guard resolved.relativePath != rec.relativePath else { continue }

            let oldDir = currentURL.deletingLastPathComponent()
            let newDir = resolved.url.deletingLastPathComponent()
            try fm.createDirectory(at: newDir, withIntermediateDirectories: true)
            try moveOrCopyDelete(from: currentURL, to: resolved.url)

            var newArtRel = rec.artworkPath
            if let oldArtRel = rec.artworkPath {
                let oldArtURL = rootURL.appendingPathComponent(oldArtRel)
                let targetArtName = MusicOrganizationTemplate.sanitizedArtworkFilename(config.albumArtFilename)
                let newArtURL = newDir.appendingPathComponent(targetArtName)
                if fm.fileExists(atPath: oldArtURL.path) && !fm.fileExists(atPath: newArtURL.path) {
                    try? fm.copyItem(at: oldArtURL, to: newArtURL)
                }
                if fm.fileExists(atPath: newArtURL.path), let rel = relativePath(of: newArtURL, under: rootURL) {
                    newArtRel = rel
                }
            }

            try await store.updatePathAndArtwork(trackID: rec.id, relativePath: resolved.relativePath, artworkRelativePath: newArtRel)
            removeEmptyDirectories(upFrom: oldDir, stoppingAt: rootURL)
            movedCount += 1
        }
        return movedCount
    }

    // MARK: - Helpers

    static func exportAlbumArtIfNeeded(
        scanned: LocalMusicScannedTrack,
        albumFolder: URL,
        rootURL: URL,
        config: MusicOrganizationConfig
    ) -> String? {
        let artName = MusicOrganizationTemplate.sanitizedArtworkFilename(config.albumArtFilename)
        let targetURL = albumFolder.appendingPathComponent(artName)
        if FileManager.default.fileExists(atPath: targetURL.path) {
            return relativePath(of: targetURL, under: rootURL)
        }
        if config.exportAlbumArt {
            let imageData = scanned.embeddedArtworkData ?? scanned.sidecarArtworkURL.flatMap { try? Data(contentsOf: $0) }
            if let imageData, LocalMusicMetadata.exportArtworkAsJPEG(data: imageData, to: targetURL, quality: config.artworkJPEGQuality) {
                return relativePath(of: targetURL, under: rootURL)
            }
        }
        if let sidecar = scanned.sidecarArtworkURL, let rel = relativePath(of: sidecar, under: rootURL) {
            return rel
        }
        return nil
    }

    static func relativePath(of fileURL: URL, under rootURL: URL) -> String? {
        let rootPath = rootURL.standardizedFileURL.path
        let filePath = fileURL.standardizedFileURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard filePath.hasPrefix(prefix) else { return nil }
        return String(filePath.dropFirst(prefix.count))
    }

    private static func isInside(_ fileURL: URL, root: URL) -> Bool {
        relativePath(of: fileURL, under: root) != nil
    }

    private static func copyAtomically(from src: URL, to dst: URL) throws {
        let fm = FileManager.default
        let temp = dst.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        try fm.copyItem(at: src, to: temp)
        do {
            try fm.moveItem(at: temp, to: dst)
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
    }

    private static func moveOrCopyDelete(from src: URL, to dst: URL) throws {
        let fm = FileManager.default
        do {
            try fm.moveItem(at: src, to: dst)
        } catch {
            try copyAtomically(from: src, to: dst)
            try fm.removeItem(at: src)
        }
    }

    private static func removeEmptyDirectories(upFrom dir: URL, stoppingAt root: URL) {
        let fm = FileManager.default
        var current = dir.standardizedFileURL
        let stop = root.standardizedFileURL
        while current.path.hasPrefix(stop.path), current != stop {
            let contents = (try? fm.contentsOfDirectory(atPath: current.path)) ?? []
            if contents.isEmpty {
                try? fm.removeItem(at: current)
                current = current.deletingLastPathComponent().standardizedFileURL
            } else {
                break
            }
        }
    }
}
