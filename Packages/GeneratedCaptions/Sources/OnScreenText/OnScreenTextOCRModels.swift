/*
 On-screen text: the text-reading models, downloaded once.

 PP-OCRv5 mobile (PaddleOCR, Apache-2.0), official ONNX exports from
 huggingface.co/PaddlePaddle: one detector (5 MB) for every language and one
 recognizer per script (8 MB for Latin, 16 MB for Chinese and Japanese). They
 live in Application Support/OnScreenText/OCR, excluded from backup, and
 nothing is downloaded while a video plays: the reader fetches them when
 narration is switched on and they are missing, Settings can fetch or remove
 them ahead of time.

 Excluded on tvOS (no ONNX Runtime there, no AI Narration).
 */

import Foundation

public enum OnScreenTextOCRModels {
    /// The writing system the picture's text is in, which picks the recognizer.
    public enum Script: String, CaseIterable, Sendable, Identifiable {
        /// English, French, German, Spanish and the other Latin-script languages.
        case latin
        case cyrillic
        case greek
        case korean
        /// Simplified and Traditional Chinese, Japanese and English.
        case chineseJapanese

        public var id: String { rawValue }

        /// The model's folder name on Hugging Face (under PaddlePaddle/).
        var repository: String {
            switch self {
            case .latin: "latin_PP-OCRv5_mobile_rec_onnx"
            case .cyrillic: "cyrillic_PP-OCRv5_mobile_rec_onnx"
            case .greek: "el_PP-OCRv5_mobile_rec_onnx"
            case .korean: "korean_PP-OCRv5_mobile_rec_onnx"
            case .chineseJapanese: "PP-OCRv5_mobile_rec_onnx"
            }
        }
    }

    static let detectorRepository = "PP-OCRv5_mobile_det_onnx"
    private static let baseURL = URL(string: "https://huggingface.co/PaddlePaddle/")!

    /// Where the models live.
    public static var directory: URL {
        URL.applicationSupportDirectory.appending(path: "OnScreenText/OCR", directoryHint: .isDirectory)
    }

    private static func folder(_ repository: String) -> URL { directory.appending(path: repository, directoryHint: .isDirectory) }
    private static func readyMarker(_ repository: String) -> URL { folder(repository).appending(path: "ready") }

    struct Files {
        var detector: URL
        var recognizer: URL
        var dictionary: URL
    }

    static func files(for script: Script) -> Files {
        Files(detector: folder(detectorRepository).appending(path: "inference.onnx"),
              recognizer: folder(script.repository).appending(path: "inference.onnx"),
              dictionary: folder(script.repository).appending(path: "inference.yml"))
    }

    /// The detector and `script`'s recognizer are on the device and were checked.
    public static func isInstalled(_ script: Script) -> Bool {
        #if os(tvOS)
        return false
        #else
        let fm = FileManager.default
        return fm.fileExists(atPath: readyMarker(detectorRepository).path) && fm.fileExists(atPath: readyMarker(script.repository).path)
        #endif
    }

    /// Whether any script's models are on the device.
    public static var isAnyInstalled: Bool { Script.allCases.contains(where: isInstalled) }

    /// Their size on disk, in bytes.
    public static func diskSize() -> Int64 {
        guard let walker = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker {
            total += Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
        return total
    }

    /// Deletes every downloaded model.
    public static func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    public struct DownloadError: LocalizedError {
        let message: String
        public var errorDescription: String? { message }
    }

    /// Downloads what `script` needs and is not on the device yet.
    public static func install(_ script: Script) async throws {
        #if os(tvOS)
        throw DownloadError(message: "Text reading is not available on this device")
        #else
        try await fetch(repository: detectorRepository, needsDictionary: false)
        try await fetch(repository: script.repository, needsDictionary: true)
        #endif
    }

    #if !os(tvOS)
    private static func fetch(repository: String, needsDictionary: Bool) async throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: readyMarker(repository).path) else { return }
        let target = folder(repository)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var root = directory
        try? root.setResourceValues(excluded)

        try await download(baseURL.appending(path: "\(repository)/resolve/main/inference.onnx"),
                           to: target.appending(path: "inference.onnx"), minimumBytes: 1_000_000)
        if needsDictionary {
            try await download(baseURL.appending(path: "\(repository)/resolve/main/inference.yml"),
                               to: target.appending(path: "inference.yml"), minimumBytes: 1_000)
            // The list must parse, or no line could be read.
            let yaml = try String(contentsOf: target.appending(path: "inference.yml"), encoding: .utf8)
            guard PaddleDictionary.parse(yaml: yaml) != nil else {
                try? fm.removeItem(at: target.appending(path: "inference.yml"))
                throw DownloadError(message: "The text reader's character list could not be read")
            }
        }
        try Data().write(to: readyMarker(repository))
    }

    private static func download(_ remote: URL, to local: URL, minimumBytes: Int) async throws {
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: local.path))?[.size] as? Int, size >= minimumBytes { return }
        let (temporary, response) = try await URLSession.shared.download(from: remote)
        defer { try? fm.removeItem(at: temporary) }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) { throw URLError(.badServerResponse) }
        let size = (try? fm.attributesOfItem(atPath: temporary.path))?[.size] as? Int ?? 0
        guard size >= minimumBytes else { throw URLError(.cannotParseResponse) }
        if fm.fileExists(atPath: local.path) { try fm.removeItem(at: local) }
        try fm.moveItem(at: temporary, to: local)
    }
    #endif
}
