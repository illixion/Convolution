/*
 On-screen text: Kokoro voices.

 Kokoro-82M (`onnx-community/Kokoro-82M-v1.0-ONNX`, `model_quantized.onnx`)
 running on ONNX Runtime's CPU execution provider: English, American and
 British, 28 voices, far more natural than the system's default ones.

 Runs strictly on ONNX Runtime CPU — never Core ML, never Espresso, never
 libBNNS — avoiding the uncatchable libBNNS SIGTRAP on iOS/visionOS 27
 (FluidAudio #889) that crashed 20+ minutes into narrated sessions even when
 the Core ML calls were serialized. The text reader is ONNX Runtime CPU too
 (`PaddleTextReader`), so no Core ML runs during narration at all.

 Its model (~92 MB), Misaki English lexicons, and default voice pack are
 downloaded once from Hugging Face into Application Support; additional voice
 packs (~522 KB each) are fetched the first time they are used. Loaded only
 while narration runs and released when it stops (`unload`), so it costs
 nothing on a video that isn't narrated.
 */

import AVFoundation
import Foundation

public actor OnScreenTextKokoro {
    public static let shared = OnScreenTextKokoro()

    /// Whether Kokoro voices are available on this platform (false on tvOS,
    /// where AI Narration is not offered).
    public static var isSupported: Bool {
        #if os(tvOS)
        false
        #else
        true
        #endif
    }

    /// A narrator voice identifier naming a Kokoro voice: this prefix and the
    /// voice pack's name (`kokoro:af_heart`).
    public static let identifierPrefix = "kokoro:"

    public struct Voice: Sendable, Hashable, Identifiable {
        /// The voice pack, `af_heart`.
        public let id: String
        public var identifier: String { OnScreenTextKokoro.identifierPrefix + id }
        /// `Heart`.
        public var name: String {
            let base = id.split(separator: "_").dropFirst().joined(separator: " ")
            return base.prefix(1).uppercased() + base.dropFirst()
        }
        public var isBritish: Bool { id.hasPrefix("b") }
        public var isFemale: Bool { id.dropFirst().hasPrefix("f") }
        /// `American English · Female`.
        public var detail: String {
            "\(isBritish ? "British" : "American") English · \(isFemale ? "Female" : "Male")"
        }
    }

    /// The 28 American and British English voices.
    public static let voices: [Voice] = [
        "af_alloy", "af_aoede", "af_bella", "af_heart", "af_jessica", "af_kore",
        "af_nicole", "af_nova", "af_river", "af_sarah", "af_sky",
        "am_adam", "am_echo", "am_eric", "am_fenrir", "am_liam", "am_michael",
        "am_onyx", "am_puck", "am_santa",
        "bf_alice", "bf_emma", "bf_isabella", "bf_lily",
        "bm_daniel", "bm_fable", "bm_george", "bm_lewis",
    ].map(Voice.init)

    public static func voice(forIdentifier identifier: String?) -> Voice? {
        guard let identifier, identifier.hasPrefix(identifierPrefix) else { return nil }
        let id = String(identifier.dropFirst(identifierPrefix.count))
        return voices.first { $0.id == id }
    }

    /// Where its models live.
    public static var directory: URL {
        URL.applicationSupportDirectory.appending(path: "OnScreenText/Kokoro", directoryHint: .isDirectory)
    }
    private static var modelURL: URL { directory.appending(path: "model_quantized.onnx") }
    private static var usLexiconURL: URL { directory.appending(path: "us_lexicon_cache.json") }
    private static var gbLexiconURL: URL { directory.appending(path: "gb_lexicon_cache.json") }
    private static var voicesDirectory: URL { directory.appending(path: "voices", directoryHint: .isDirectory) }
    private static var readyMarker: URL { directory.appending(path: "ready-onnx") }

    private static let onnxBaseURL = URL(string: "https://huggingface.co/onnx-community/Kokoro-82M-v1.0-ONNX/resolve/main/")!
    private static let lexiconBaseURL = URL(string: "https://huggingface.co/FluidInference/kokoro-82m-coreml/resolve/main/")!

    private static let sampleRate: Double = 24_000
    private static let styleCols = 256
    private static let maxStyleRows = 510

    /// The ONNX model has been downloaded and verified.
    public static var isDownloaded: Bool {
        guard isSupported else { return false }
        let fm = FileManager.default
        return fm.fileExists(atPath: readyMarker.path) && fm.fileExists(atPath: modelURL.path)
    }

    /// The models' size on disk, in bytes.
    public static func diskSize() -> Int64 {
        guard let walker = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker {
            total += Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
        return total
    }

    // Who is using the models (a narrating video, the Settings sample, a
    // download). Counted outside the actor so a retain is never reordered
    // behind a release; the models unload when the last user lets go.
    private nonisolated let users = NSLock()
    private nonisolated(unsafe) var userCount = 0

    /// Marks the models as in use; pair with `release()`.
    public nonisolated func retain() {
        users.withLock { userCount += 1 }
    }

    /// Ends one use; the last one out unloads the models.
    public nonisolated func release() {
        let idle = users.withLock { () -> Bool in
            userCount = max(0, userCount - 1)
            return userCount == 0
        }
        if idle { Task { await unloadIfIdle() } }
    }

    private func unloadIfIdle() async {
        guard users.withLock({ userCount }) == 0 else { return }
        await unload()
    }

    #if !os(tvOS)
    private struct LoadedEngine {
        let session: KokoroOnnxSession
        let phonemizer: KokoroEnglishPhonemizer
    }

    private var engine: LoadedEngine?
    private var loading: Task<LoadedEngine, Error>?
    private var voicePacks: [String: Data] = [:]
    #endif

    /// Moves on with each unload, so a load that finishes after one is not
    /// adopted (the unload has freed it).
    private var loadGeneration = 0

    /// Downloads (the first time) and loads the ONNX model and lexicons.
    public func prepare() async throws {
        #if os(tvOS)
        throw CocoaError(.featureUnsupported)
        #else
        _ = try await loaded()
        #endif
    }

    /// `text` spoken in `voice` (a pack name), at `speed` (1 normal): 24 kHz mono.
    public func synthesize(_ text: String, voice: String, speed: Float) async throws -> sending AVAudioPCMBuffer {
        #if os(tvOS)
        throw CocoaError(.featureUnsupported)
        #else
        let engine = try await loaded()
        let voiceData = try await loadVoicePack(voice)
        let clampedSpeed = min(1.5, max(0.5, speed))
        let isBritish = voice.hasPrefix("b")

        let chunks = engine.phonemizer.tokenize(text, british: isBritish)
        guard !chunks.isEmpty else { throw CocoaError(.featureUnsupported) }

        var allSamples: [Float] = []
        let gapSamples = Int(Self.sampleRate * 0.12) // 120 ms pause between chunks

        for (index, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            let style = Self.styleVector(from: voiceData, phonemeCount: chunk.phonemeCount)
            let samples = try engine.session.run(inputIDs: chunk.ids, style: style, speed: clampedSpeed)
            if index > 0, !allSamples.isEmpty, !samples.isEmpty {
                allSamples.append(contentsOf: repeatElement(Float(0), count: gapSamples))
            }
            allSamples.append(contentsOf: samples)
        }

        guard !allSamples.isEmpty,
              let format = AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(allSamples.count)),
              let channel = buffer.floatChannelData?[0]
        else { throw CocoaError(.featureUnsupported) }

        allSamples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: $0.count) }
        buffer.frameLength = AVAudioFrameCount(allSamples.count)
        return buffer
        #endif
    }

    /// Releases the loaded model (files stay on disk). Prefer `release()`,
    /// which leaves it loaded while anything else is using it.
    func unload() async {
        loadGeneration += 1
        #if !os(tvOS)
        let pending = loading
        loading = nil
        engine = nil
        voicePacks.removeAll()
        pending?.cancel()
        _ = try? await pending?.value
        #endif
    }

    /// Deletes the downloaded models.
    public func remove() async throws {
        await unload()
        if FileManager.default.fileExists(atPath: Self.directory.path) {
            try FileManager.default.removeItem(at: Self.directory)
        }
    }

    #if !os(tvOS)
    private func loaded() async throws -> LoadedEngine {
        if let engine { return engine }
        if let loading { return try await loading.value }

        let task = Task<LoadedEngine, Error> {
            let fm = FileManager.default
            try fm.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            try fm.createDirectory(at: Self.voicesDirectory, withIntermediateDirectories: true)
            var excluded = Self.directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? excluded.setResourceValues(values)

            // Clean up legacy Core ML Kokoro files if upgrading from an older install.
            Self.removeLegacyCoreMLFiles()

            try await Self.ensureDownloaded(
                remote: Self.onnxBaseURL.appending(path: "onnx/model_quantized.onnx"),
                local: Self.modelURL
            )
            try await Self.ensureDownloaded(
                remote: Self.lexiconBaseURL.appending(path: "us_lexicon_cache.json"),
                local: Self.usLexiconURL
            )
            try await Self.ensureDownloaded(
                remote: Self.lexiconBaseURL.appending(path: "gb_lexicon_cache.json"),
                local: Self.gbLexiconURL
            )
            try await Self.ensureDownloaded(
                remote: Self.onnxBaseURL.appending(path: "voices/af_heart.bin"),
                local: Self.voicesDirectory.appending(path: "af_heart.bin")
            )

            let usLexicon = try KokoroEnglishPhonemizer.Lexicon.load(from: Self.usLexiconURL)
            let gbLexicon = try? KokoroEnglishPhonemizer.Lexicon.load(from: Self.gbLexiconURL)
            let phonemizer = KokoroEnglishPhonemizer(us: usLexicon, gb: gbLexicon)
            let session = try KokoroOnnxSession(modelURL: Self.modelURL)

            fm.createFile(atPath: Self.readyMarker.path, contents: Data())
            return LoadedEngine(session: session, phonemizer: phonemizer)
        }

        loading = task
        let generation = loadGeneration
        do {
            let loadedEngine = try await task.value
            guard generation == loadGeneration else { throw CancellationError() }
            self.engine = loadedEngine
            self.loading = nil
            return loadedEngine
        } catch {
            if generation == loadGeneration { self.loading = nil }
            throw error
        }
    }

    private func loadVoicePack(_ voice: String) async throws -> Data {
        if let cached = voicePacks[voice] { return cached }
        let fileURL = Self.voicesDirectory.appending(path: "\(voice).bin")
        try await Self.ensureDownloaded(
            remote: Self.onnxBaseURL.appending(path: "voices/\(voice).bin"),
            local: fileURL
        )
        let data = try Data(contentsOf: fileURL)
        guard data.count >= Self.styleCols * MemoryLayout<Float>.stride else {
            throw CocoaError(.fileReadCorruptFile)
        }
        voicePacks[voice] = data
        return data
    }

    private static func styleVector(from data: Data, phonemeCount: Int) -> [Float] {
        let rowBytes = styleCols * MemoryLayout<Float>.stride
        let totalRows = max(1, data.count / rowBytes)
        let rowIndex = min(max(phonemeCount, 0), min(totalRows - 1, maxStyleRows - 1))
        let offset = rowIndex * rowBytes
        return data.withUnsafeBytes { raw in
            let base = raw.baseAddress!.advanced(by: offset).assumingMemoryBound(to: Float.self)
            return Array(UnsafeBufferPointer(start: base, count: styleCols))
        }
    }

    private static func ensureDownloaded(remote: URL, local: URL) async throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: local.path),
           let attrs = try? fm.attributesOfItem(atPath: local.path),
           let size = attrs[.size] as? Int64, size > 0 {
            return
        }
        let (tempURL, response) = try await URLSession.shared.download(from: remote)
        defer { try? fm.removeItem(at: tempURL) }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        try fm.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: local.path) {
            try fm.removeItem(at: local)
        }
        try fm.moveItem(at: tempURL, to: local)
    }

    private static func removeLegacyCoreMLFiles() {
        let fm = FileManager.default
        for name in ["ready", "kokoro-82m-coreml", "ANE", "kokoro", "g2p", "models"] {
            let path = directory.appending(path: name)
            if fm.fileExists(atPath: path.path) {
                try? fm.removeItem(at: path)
            }
        }
    }
    #endif
}
