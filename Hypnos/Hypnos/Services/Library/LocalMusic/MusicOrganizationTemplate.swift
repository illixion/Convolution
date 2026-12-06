/*
 Hypnos - Local Music: configurable directory structure, file naming, and album art export.

 Renders templates like `{AlbumArtist}/{Album}/{DiscPrefix}{Track2} {Title}.{Ext}` into safe
 relative paths under the user's music library root, handles compilations, resolves collisions,
 and persists the user's preferences in `HypnosDefaults.store`.
 */

import Foundation

enum MusicImportMode: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Copy files into the library root using the configured organization template (keeps originals untouched).
    case copy
    /// Move files into the library root using the configured organization template.
    case move
    /// Leave files in place (must be inside the library root or referenced directly) and index them.
    case reference

    var id: Self { self }

    var title: String {
        switch self {
        case .copy: String(localized: "Copy & Organize", comment: "Music import mode")
        case .move: String(localized: "Move & Organize", comment: "Music import mode")
        case .reference: String(localized: "Add in Place (Keep Location)", comment: "Music import mode")
        }
    }

    var summary: String {
        switch self {
        case .copy: String(localized: "Copies files into your library folder using your naming template. Original files are untouched.")
        case .move: String(localized: "Moves files into your library folder using your naming template.")
        case .reference: String(localized: "Indexes files at their current location without moving or copying them.")
        }
    }
}

struct MusicOrganizationConfig: Codable, Equatable, Sendable {
    var folderTemplate: String
    var fileTemplate: String
    var groupCompilations: Bool
    var exportAlbumArt: Bool
    var albumArtFilename: String
    var artworkJPEGQuality: Double
    var skipDuplicates: Bool
    var importMode: MusicImportMode

    static let `default` = MusicOrganizationConfig(
        folderTemplate: "{AlbumArtist}/{Album}",
        fileTemplate: "{DiscPrefix}{Track2} {Title}",
        groupCompilations: true,
        exportAlbumArt: true,
        albumArtFilename: "cover.jpg",
        artworkJPEGQuality: 0.9,
        skipDuplicates: true,
        importMode: .copy
    )

    static let folderPresets: [(name: String, template: String)] = [
        ("Artist / Album", "{AlbumArtist}/{Album}"),
        ("Artist / Year - Album", "{AlbumArtist}/{Year} - {Album}"),
        ("Artist / (Year) Album", "{AlbumArtist}/({Year}) {Album}"),
        ("Genre / Artist / Album", "{Genre}/{AlbumArtist}/{Album}"),
        ("Artist / Album (Year)", "{AlbumArtist}/{Album} ({Year})")
    ]

    static let filePresets: [(name: String, template: String)] = [
        ("Disc-Track Title (01-02 Title)", "{DiscPrefix}{Track2} {Title}"),
        ("Track - Title (02 - Title)", "{Track2} - {Title}"),
        ("Track - Artist - Title", "{Track2} - {Artist} - {Title}"),
        ("Track. Title (02. Title)", "{Track2}. {Title}"),
        ("Title Only", "{Title}")
    ]

    static let availableTokens: [(token: String, meaning: String)] = [
        ("{AlbumArtist}", "Album artist (or track artist)"),
        ("{Artist}", "Track artist"),
        ("{Album}", "Album title"),
        ("{Year}", "Release year"),
        ("{Disc}", "Disc number"),
        ("{Disc2}", "2-digit disc number"),
        ("{DiscPrefix}", "“1-” when multi-disc, empty otherwise"),
        ("{Track}", "Track number"),
        ("{Track2}", "2-digit track number"),
        ("{Title}", "Song title"),
        ("{Genre}", "Primary genre"),
        ("{Ext}", "File extension (added automatically if omitted)")
    ]

    private static let defaultsKey = "localMusic.organization"

    static func load() -> MusicOrganizationConfig {
        guard let data = HypnosDefaults.store.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(MusicOrganizationConfig.self, from: data)
        else { return .default }
        return decoded
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        HypnosDefaults.store.set(data, forKey: Self.defaultsKey)
    }
}

struct MusicTemplateFields: Sendable {
    var albumArtist: String
    var artist: String
    var album: String
    var year: Int?
    var discNumber: Int?
    var discTotal: Int?
    var trackNumber: Int?
    var title: String
    var genre: String?
    var ext: String
    var isCompilation: Bool
}

enum MusicOrganizationTemplate {
    /// Renders the relative folder path (e.g. `"Pink Floyd/The Dark Side of the Moon"`).
    static func renderFolder(config: MusicOrganizationConfig, fields: MusicTemplateFields) -> String {
        if config.groupCompilations && fields.isCompilation {
            let album = sanitizeComponent(fields.album, fallback: "Unknown Album")
            return "Compilations/\(album)"
        }
        let raw = substitute(template: config.folderTemplate, fields: fields, sanitizeValues: true)
        let components = raw
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { sanitizeComponent(String($0), fallback: "Unknown") }
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        if components.isEmpty {
            return "\(sanitizeComponent(fields.albumArtist, fallback: "Unknown Artist"))/\(sanitizeComponent(fields.album, fallback: "Unknown Album"))"
        }
        return components.joined(separator: "/")
    }

    /// Renders the filename (including extension, e.g. `"01 Speak to Me.flac"`).
    static func renderFilename(config: MusicOrganizationConfig, fields: MusicTemplateFields) -> String {
        let ext = sanitizeExtension(fields.ext)
        let hasExtToken = config.fileTemplate.contains("{Ext}")
        var rendered = substitute(template: config.fileTemplate, fields: fields, sanitizeValues: true)
        // Strip accidental slashes in filename template.
        rendered = rendered.replacingOccurrences(of: "/", with: "-")
        rendered = sanitizeComponent(rendered, fallback: sanitizeComponent(fields.title, fallback: "Untitled"))
        if !hasExtToken && !ext.isEmpty {
            return "\(rendered).\(ext)"
        }
        return rendered
    }

    /// Renders the complete relative path under the library root.
    static func renderRelativePath(config: MusicOrganizationConfig, fields: MusicTemplateFields) -> String {
        let folder = renderFolder(config: config, fields: fields)
        let file = renderFilename(config: config, fields: fields)
        return "\(folder)/\(file)"
    }

    /// Resolves a destination file URL avoiding collisions with existing files (unless `ignoring` matches).
    static func resolveUniqueURL(root: URL, relativePath: String, ignoring existingURL: URL? = nil) -> (url: URL, relativePath: String) {
        let fm = FileManager.default
        let candidate = root.appendingPathComponent(relativePath)
        if let existingURL, existingURL.standardizedFileURL == candidate.standardizedFileURL {
            return (candidate, relativePath)
        }
        if !fm.fileExists(atPath: candidate.path) {
            return (candidate, relativePath)
        }
        let dir = candidate.deletingLastPathComponent()
        let ext = candidate.pathExtension
        let stem = candidate.deletingPathExtension().lastPathComponent
        let relDir = (relativePath as NSString).deletingLastPathComponent
        for counter in 2...999 {
            let newName = ext.isEmpty ? "\(stem) (\(counter))" : "\(stem) (\(counter)).\(ext)"
            let nextURL = dir.appendingPathComponent(newName)
            if let existingURL, existingURL.standardizedFileURL == nextURL.standardizedFileURL {
                let rel = relDir.isEmpty ? newName : "\(relDir)/\(newName)"
                return (nextURL, rel)
            }
            if !fm.fileExists(atPath: nextURL.path) {
                let rel = relDir.isEmpty ? newName : "\(relDir)/\(newName)"
                return (nextURL, rel)
            }
        }
        let fallbackName = ext.isEmpty ? "\(stem)-\(UUID().uuidString.prefix(6))" : "\(stem)-\(UUID().uuidString.prefix(6)).\(ext)"
        let rel = relDir.isEmpty ? fallbackName : "\(relDir)/\(fallbackName)"
        return (dir.appendingPathComponent(fallbackName), rel)
    }

    /// Sample previews for Settings and Import UI.
    static func samplePreviews(config: MusicOrganizationConfig) -> [(label: String, path: String)] {
        let single = MusicTemplateFields(
            albumArtist: "Daft Punk",
            artist: "Daft Punk",
            album: "Discovery",
            year: 2001,
            discNumber: 1,
            discTotal: 1,
            trackNumber: 1,
            title: "One More Time",
            genre: "Electronic",
            ext: "flac",
            isCompilation: false
        )
        let multiDisc = MusicTemplateFields(
            albumArtist: "The Beatles",
            artist: "The Beatles",
            album: "The Beatles (White Album)",
            year: 1968,
            discNumber: 2,
            discTotal: 2,
            trackNumber: 7,
            title: "While My Guitar Gently Weeps",
            genre: "Rock",
            ext: "m4a",
            isCompilation: false
        )
        let compilation = MusicTemplateFields(
            albumArtist: "Various Artists",
            artist: "Kavinsky",
            album: "Drive (Original Motion Picture Soundtrack)",
            year: 2011,
            discNumber: 1,
            discTotal: 1,
            trackNumber: 1,
            title: "Nightcall",
            genre: "Synthwave",
            ext: "mp3",
            isCompilation: true
        )
        return [
            ("Single-disc", renderRelativePath(config: config, fields: single)),
            ("Multi-disc", renderRelativePath(config: config, fields: multiDisc)),
            ("Compilation", renderRelativePath(config: config, fields: compilation))
        ]
    }

    /// Sanitizes an album art filename such as `"cover.jpg"`.
    static func sanitizedArtworkFilename(_ raw: String) -> String {
        let trimmed = sanitizeComponent(raw, fallback: "cover.jpg")
        return trimmed.isEmpty ? "cover.jpg" : trimmed
    }

    private static func substitute(template: String, fields: MusicTemplateFields, sanitizeValues: Bool) -> String {
        func clean(_ value: String, fallback: String) -> String {
            sanitizeValues ? sanitizeInline(value, fallback: fallback) : value
        }
        let albumArtist = clean(fields.albumArtist.isEmpty ? fields.artist : fields.albumArtist, fallback: "Unknown Artist")
        let artist = clean(fields.artist.isEmpty ? albumArtist : fields.artist, fallback: "Unknown Artist")
        let album = clean(fields.album, fallback: "Unknown Album")
        let title = clean(fields.title, fallback: "Untitled")
        let genre = clean(fields.genre ?? "", fallback: "Unknown Genre")
        let year = fields.year.map(String.init) ?? "Unknown Year"
        let discNum = max(1, fields.discNumber ?? 1)
        let disc = String(discNum)
        let disc2 = String(format: "%02d", discNum)
        let isMultiDisc = (fields.discTotal ?? 1) > 1 || discNum > 1
        let discPrefix = isMultiDisc ? "\(disc)-" : ""
        let trackNum = max(0, fields.trackNumber ?? 0)
        let track = trackNum > 0 ? String(trackNum) : ""
        let track2 = trackNum > 0 ? String(format: "%02d", trackNum) : "00"
        let ext = sanitizeExtension(fields.ext)

        var result = template
        let replacements: [(String, String)] = [
            ("{AlbumArtist}", albumArtist),
            ("{Artist}", artist),
            ("{Album}", album),
            ("{Year}", year),
            ("{DiscPrefix}", discPrefix),
            ("{Disc2}", disc2),
            ("{Disc}", disc),
            ("{Track2}", track2),
            ("{Track}", track),
            ("{Title}", title),
            ("{Genre}", genre),
            ("{Ext}", ext)
        ]
        for (token, value) in replacements {
            result = result.replacingOccurrences(of: token, with: value)
        }
        // Collapse extra spaces left behind when optional tokens (like track number) are empty.
        while result.contains("  ") {
            result = result.replacingOccurrences(of: "  ", with: " ")
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func sanitizeInline(_ value: String, fallback: String) -> String {
        let cleaned = sanitizeComponent(value, fallback: "")
        return cleaned.isEmpty ? fallback : cleaned
    }

    static func sanitizeComponent(_ value: String, fallback: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\\0*?\"<>|")
            .union(.controlCharacters)
        let mapped = value.unicodeScalars.map { forbidden.contains($0) ? "_" : String($0) }.joined()
        var collapsed = mapped
        while collapsed.contains("  ") {
            collapsed = collapsed.replacingOccurrences(of: "  ", with: " ")
        }
        collapsed = collapsed.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if collapsed.isEmpty || collapsed == "." || collapsed == ".." {
            return fallback
        }
        return collapsed
    }

    private static func sanitizeExtension(_ raw: String) -> String {
        let cleaned = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return cleaned.filter { $0.isLetter || $0.isNumber }
    }
}
