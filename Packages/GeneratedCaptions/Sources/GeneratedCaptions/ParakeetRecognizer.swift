import os
import AVFoundation
import CoreML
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
    /// Recognize again once this much new audio has arrived: at least 3 s, and
    /// longer when a pass is slow. A pass costs about the same whether it holds
    /// 3 s or 9 s of audio (2.2-2.6 s on an Apple TV 4K, A12), so fewer, larger
    /// passes leave the CPU to the player.
    private static let minimumStep = 3.0
    private static let maximumStep = 8.0
    private var step = 3.0
    /// Settle words only once the buffer is this long, leaving the newest
    /// `tail` seconds as a guess (a word at the edge may be cut).
    private static let settleAfter = 7.0
    private static let tail = 2.5
    /// The models take 15 s at most; settle everything before reaching it.
    private static let maximum = 14.0

    /// Reports timing and the compute units in use (code-defined text only).
    private var diagnostic: (@Sendable (String) -> Void)?
    private var passes = 0
    private let units: String
    private let manager: AsrManager
    private let language: ParakeetLanguage?
    private var samples: [Float] = []
    private var bufferStart = 0.0
    private var recognizedThrough = 0.0

    private init(manager: AsrManager, language: ParakeetLanguage?, units: String,
                 diagnostic: (@Sendable (String) -> Void)?) {
        self.manager = manager
        self.language = language
        self.units = units
        self.diagnostic = diagnostic
    }

    /// Where the models run. The Neural Engine by default; an Apple TV 4K's A12
    /// runs this model's operations on the CPU instead (Core ML's BNNS engine,
    /// seen in a profile), which starves the player, so `captions.computeUnits`
    /// (`gpu`, `all`, `cpu`) picks another place without a rebuild.
    static func computeUnits() -> (MLComputeUnits, String) {
        switch UserDefaults.standard.string(forKey: "captions.computeUnits") {
        case "gpu": (.cpuAndGPU, "cpu+gpu")
        case "all": (.all, "all")
        case "cpu": (.cpuOnly, "cpu")
        case "ane": (.cpuAndNeuralEngine, "cpu+ane")
        default:
            #if os(tvOS)
            // Measured on an Apple TV 4K (A12) on 2026-12-17, no player running: cpu+ane holds 1.45 GB for the
            // loaded model (the system kills the app at 2.1 GB) and a pass takes ~1.0 s; cpu holds 46 MB and
            // a pass takes ~0.5 s; cpu+gpu 533 MB and ~0.8 s.
            (.cpuOnly, "cpu")
            #else
            (.cpuAndNeuralEngine, "cpu+ane")
            #endif
        }
    }

    /// Downloads the models to the Caches folder when they aren't there (or
    /// were purged) and loads them. `progress` is called with 0…1.
    static func load(_ plan: ParakeetPlan, diagnostic: (@Sendable (String) -> Void)? = nil,
                     progress: @escaping @Sendable (_ label: String, _ fraction: Double?) -> Void) async throws -> ParakeetRecognizer {
        // The repo folder name is what `AsrModels` expects its directory to end in.
        let folder = AsrModels.defaultCacheDirectory(for: plan.version).lastPathComponent
        let directory = storage.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let (computeUnits, unitsName) = computeUnits()
        let configuration = AsrModels.defaultConfiguration()
        configuration.computeUnits = computeUnits
        let models = try await AsrModels.downloadAndLoad(
            to: directory, configuration: configuration, version: plan.version,
            encoderComputeUnits: computeUnits) { update in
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
        return ParakeetRecognizer(manager: manager, language: plan.language, units: unitsName, diagnostic: diagnostic)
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
        guard end - recognizedThrough >= step else { return nil }
        return try await recognize(final: false)
    }

    /// The end of the audio: everything left is settled.
    func finish() async throws -> Output? {
        guard !samples.isEmpty else { return nil }
        return try await recognize(final: true)
    }

    func cancel() async { samples = [] }

    /// Headroom, in MB, under which a pass ends captions instead of risking the app.
    static let lowMemoryFloorMB = 200

    struct LowMemory: LocalizedError {
        var errorDescription: String? {
            "AI captions were turned off because this device is almost out of memory. Close other apps, then turn them back on."
        }
    }

    private func recognize(final: Bool) async throws -> Output {
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let started = ContinuousClock.now
        let result = try await manager.transcribe(samples, decoderState: &state, language: language)
        passes += 1
        let took = ContinuousClock.now - started
        let seconds = Double(took.components.seconds) + Double(took.components.attoseconds) / 1e18
        step = max(Self.minimumStep, min(Self.maximumStep, seconds * 2.5))
        if passes <= 3 || passes % 10 == 0 {
            let audio = Double(samples.count) / Self.sampleRate
            // Memory left before the system ends the app (Apple TV: the models alone cost over 1 GB).
            #if os(macOS)
            let headroom = ""
            #else
            let headroom = ", memory available \(os_proc_available_memory() / 1_048_576) MB"
            #endif
            diagnostic?("AI captions: Parakeet pass \(passes): \(String(format: "%.1f", audio)) s of audio in \(String(format: "%.2f", seconds)) s on \(units)\(headroom)")
        }
        // The Apple TV's limit (about 2.1 GB) leaves ~550 MB above the models: switch captions
        // off with a reason while there is still room, rather than be ended by the system with
        // the playback state lost (2026-12-16).
        #if !os(macOS)
        let available = os_proc_available_memory() / 1_048_576
        if available < Self.lowMemoryFloorMB {
            diagnostic?("AI captions: stopping, memory available \(available) MB")
            throw LowMemory()
        }
        #endif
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
