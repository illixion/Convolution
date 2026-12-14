import AVFoundation
import FluidAudio
import Foundation

/// The recognizer AI captions use where Apple's `SpeechTranscriber` can't run
/// (an Apple TV 4K of the A12 generation reports it unavailable, and tvOS has
/// neither `DictationTranscriber` nor `SFSpeechRecognizer`), and for languages
/// it lacks. NVIDIA's Parakeet TDT through FluidAudio, on the Neural Engine.
///
/// The models live in the **Caches** folder: tvOS apps may write nowhere else
/// that lasts (Application Support, which FluidAudio defaults to, is not
/// writable there). The system may purge Caches, in which case the next start
/// downloads them again, which `AsrModels.download` does by itself when the
/// files are missing.
///
/// Audio comes in as 16 kHz mono floats. The newest few seconds are decoded
/// again each time more arrives, so a word is shown as a volatile guess at
/// once; words that end well before the newest audio are settled ("final") and
/// their audio is dropped, which bounds both the work and the memory.
typealias ParakeetLanguage = Language

struct ParakeetPlan: Sendable {
    var version: AsrModelVersion
    var language: ParakeetLanguage?
    var label: String

    /// The model for `locale`, or nil when no Parakeet model speaks it.
    static func plan(for locale: Locale) -> ParakeetPlan? {
        let code = locale.language.languageCode?.identifier ?? "en"
        if code == "ja" { return ParakeetPlan(version: .tdtJa, language: nil, label: "Parakeet TDT Japanese") }
        let language = ParakeetLanguage(rawValue: code)
        // v3 speaks English and the other European languages it lists. The 110M
        // English model is for devices short of memory next to a playing video.
        guard let language else { return nil }
        let lowMemory = ProcessInfo.processInfo.physicalMemory < 6 << 30
        if language == .english, lowMemory {
            return ParakeetPlan(version: .tdtCtc110m, language: nil, label: "Parakeet TDT-CTC 110M")
        }
        return ParakeetPlan(version: .v3, language: language, label: "Parakeet TDT v3")
    }
}

actor ParakeetRecognizer {
    struct Output: Sendable {
        var settled: [RAVEGeneratedCaption]
        var guess: [RAVEGeneratedCaption]
        /// How far the audio given so far has been recognized.
        var through: Double
    }

    /// Where the models are kept: the Caches folder, on every platform.
    static var storage: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FluidAudioASR", isDirectory: true)
    }

    private static let sampleRate = 16_000.0
    /// Recognize again once this much new audio has arrived.
    private static let step = 3.0
    /// Settle words only once the buffer is this long, leaving the newest
    /// `tail` seconds as a guess (a word at the edge may be cut).
    private static let settleAfter = 7.0
    private static let tail = 2.5
    /// The models take 15 s at most; settle everything before reaching it.
    private static let maximum = 14.0

    private let manager: AsrManager
    private let language: ParakeetLanguage?
    private var samples: [Float] = []
    private var bufferStart = 0.0
    private var recognizedThrough = 0.0

    private init(manager: AsrManager, language: ParakeetLanguage?) {
        self.manager = manager
        self.language = language
    }

    /// Downloads the models to the Caches folder when they aren't there (or
    /// were purged) and loads them. `progress` is called with 0…1.
    static func load(_ plan: ParakeetPlan, progress: @escaping @Sendable (_ label: String, _ fraction: Double?) -> Void) async throws -> ParakeetRecognizer {
        // The repo folder name is what `AsrModels` expects its directory to end in.
        let folder = AsrModels.defaultCacheDirectory(for: plan.version).lastPathComponent
        let directory = storage.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let models = try await AsrModels.downloadAndLoad(to: directory, version: plan.version) { update in
            switch update.phase {
            case .compiling:
                // Core ML builds the models for this device's Neural Engine
                // once; it has no measurable progress and can take minutes.
                progress("Preparing speech model for this device (first time only)", nil)
            default:
                progress("Downloading speech model", update.fractionCompleted)
            }
        }
        let manager = AsrManager(config: .default, models: models)
        return ParakeetRecognizer(manager: manager, language: plan.language)
    }

    /// Removes the downloaded models (they come back on the next use).
    static func deleteModels() {
        try? FileManager.default.removeItem(at: storage)
    }

    /// `audio` is 16 kHz mono float audio whose first frame is at `time`.
    /// Returns what the new audio changed, or nil while waiting for more.
    func append(_ audio: [Float], at time: Double) async throws -> Output? {
        guard !audio.isEmpty else { return nil }
        if samples.isEmpty { bufferStart = time; recognizedThrough = time }
        samples.append(contentsOf: audio)
        let end = bufferStart + Double(samples.count) / Self.sampleRate
        guard end - recognizedThrough >= Self.step else { return nil }
        return try await recognize(final: false)
    }

    /// The end of the audio: everything left is settled.
    func finish() async throws -> Output? {
        guard !samples.isEmpty else { return nil }
        return try await recognize(final: true)
    }

    func cancel() async { samples = [] }

    private func recognize(final: Bool) async throws -> Output {
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let result = try await manager.transcribe(samples, decoderState: &state, language: language)
        let end = bufferStart + Double(samples.count) / Self.sampleRate
        recognizedThrough = end
        let length = Double(samples.count) / Self.sampleRate
        let limit: Double = final || length >= Self.maximum ? .infinity
            : length >= Self.settleAfter ? end - Self.tail : -.infinity
        var settled: [RAVEGeneratedCaption] = []
        var guess: [RAVEGeneratedCaption] = []
        for word in buildWordTimings(from: result.tokenTimings ?? []) {
            let start = bufferStart + word.startTime, finish = bufferStart + word.endTime
            // The leading space is the recognizer-run convention `join` expects.
            let caption = RAVEGeneratedCaption(start: start, end: finish, text: " " + word.word, speaker: nil)
            if finish <= limit { settled.append(caption) } else { guess.append(caption) }
        }
        if limit > -.infinity {
            // Drop the audio the settled words used. Silence with no words at
            // all keeps only its last two seconds.
            let cut = settled.last?.end ?? (guess.isEmpty ? end - 2 : bufferStart)
            let drop = min(samples.count, max(0, Int((cut - bufferStart) * Self.sampleRate)))
            if drop > 0 { samples.removeFirst(drop); bufferStart += Double(drop) / Self.sampleRate }
        }
        return Output(settled: settled, guess: guess, through: end)
    }
}
