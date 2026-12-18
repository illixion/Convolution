import AVFoundation
import Foundation
import Testing
@testable import GeneratedCaptions

/// Subtitle auto-sync: the delay found from speech, and when it is refused.
/// The scenarios are `docs/plans/subtitle-auto-sync-prototype.py`'s: cues of
/// 1–4.5 s every 1–9 s, speech where the cues are, shifted by the true delay,
/// with jittered edges, lines that have no speech, and speech with no line.
@Suite struct SubtitleSyncEstimatorTests {
    typealias Span = SubtitleSyncEstimator.Span

    /// SplitMix64, so every run sees the same films.
    struct Random {
        var state: UInt64
        mutating func next() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z ^= z >> 31
            return Double(z >> 11) / Double(UInt64(1) << 53)
        }
        mutating func uniform(_ a: Double, _ b: Double) -> Double { a + (b - a) * next() }
        mutating func gaussian(_ sd: Double) -> Double {
            let u1 = max(1e-12, next()), u2 = next()
            return sd * (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
        }
    }

    /// A film's cues (subtitle time) and its speech (film time).
    static func film(_ random: inout Random, delay: Double, missing: Double, extraPerSecond: Double,
                     duration: Double = 1800) -> (cues: [Span], speech: [Span]) {
        var time = 0.0
        var cues: [Span] = []
        while time < duration {
            time += random.uniform(1, 9)
            let length = random.uniform(1, 4.5)
            cues.append(Span(time, time + length))
            time += length
        }
        var speech: [Span] = []
        for cue in cues where random.next() > missing {
            speech.append(Span(cue.start + delay + random.gaussian(0.15), cue.end + delay + random.gaussian(0.2)))
        }
        // Speech with no subtitle (music, untranslated lines, grunts) and the
        // energy detector's false positives.
        for _ in 0..<Int(duration * extraPerSecond) {
            let start = random.uniform(0, duration)
            speech.append(Span(start, start + random.uniform(0.5, 3)))
        }
        return (cues, speech)
    }

    /// Runs `trials` films; returns how many were confident and how many of those were wrong.
    static func run(seed: UInt64, trials: Int, window: Double, missing: Double, extraPerSecond: Double)
        -> (confident: Int, wrongConfident: Int, correct: Int) {
        var random = Random(state: seed)
        var confident = 0, wrong = 0, correct = 0
        for _ in 0..<trials {
            let delay = random.uniform(-60, 60)
            let (cues, speech) = film(&random, delay: delay, missing: missing, extraPerSecond: extraPerSecond)
            let start = random.uniform(130, 1300)
            guard let estimate = SubtitleSyncEstimator.estimate(cues: cues, speech: speech,
                                                                covered: [Span(start, start + window)]) else { continue }
            let right = abs(estimate.delay - delay) <= 0.4
            if right { correct += 1 }
            if estimate.isConfident {
                confident += 1
                if !right { wrong += 1 }
            }
        }
        return (confident, wrong, correct)
    }

    @Test func aPlainOffsetIsFoundAndItsSignIsTheControllers() throws {
        // Every line said 2.5 s after its cue: the cues must show 2.5 s later.
        var random = Random(state: 11)
        let cues = Self.film(&random, delay: 0, missing: 0, extraPerSecond: 0).cues
        let speech = cues.map { Span($0.start + 2.5, $0.end + 2.5) }
        let estimate = try #require(SubtitleSyncEstimator.estimate(cues: cues, speech: speech, covered: [Span(100, 700)]))
        #expect(abs(estimate.delay - 2.5) < 0.051)
        #expect(estimate.isConfident)
    }

    @Test func anOffsetIsFoundWithMissedCuesAndExtraSpeech() {
        // 10% of lines unspoken, ordinary false positives: five minutes of film.
        let plain = Self.run(seed: 1, trials: 80, window: 300, missing: 0.1, extraPerSecond: 0.015)
        #expect(plain.correct == 80)
        #expect(plain.wrongConfident == 0)
        #expect(plain.confident >= 70)
        // Four times the unrelated speech.
        let noisy = Self.run(seed: 2, trials: 80, window: 300, missing: 0.1, extraPerSecond: 0.06)
        #expect(noisy.correct == 80)
        #expect(noisy.wrongConfident == 0)
        #expect(noisy.confident >= 70)
    }

    @Test func manyMissedCuesNeedMoreAudioButAreNeverWrong() {
        // 40% of the lines have no speech under them (SDH sound cues, a dub).
        let five = Self.run(seed: 3, trials: 80, window: 300, missing: 0.4, extraPerSecond: 0.06)
        #expect(five.correct >= 78)
        #expect(five.wrongConfident == 0)
        let ten = Self.run(seed: 4, trials: 40, window: 600, missing: 0.4, extraPerSecond: 0.06)
        #expect(ten.wrongConfident == 0)
        #expect(ten.confident >= 36)
    }

    @Test func shortWindowsAreNeverConfident() {
        // A minute of audio finds the right answer most of the time, and a
        // wrong one that scores as high some of the time: nothing applies.
        let short = Self.run(seed: 5, trials: 80, window: 60, missing: 0.4, extraPerSecond: 0.06)
        #expect(short.confident == 0)
    }

    @Test func aRegularPatternOfCuesIsRefused() throws {
        // A pattern that repeats every 105 s: a shift of 105 s fits as well as the right one.
        let cues = (0..<200).map { (index: Int) -> Span in
            let start: Double = Double(index) * 7 + Double(index % 5) * 0.9
            let length: Double = 2 + Double(index % 3) * 0.7
            return Span(start, start + length)
        }
        let speech = cues.map { Span($0.start + 2.5, $0.end + 2.5) }
        let estimate = try #require(SubtitleSyncEstimator.estimate(cues: cues, speech: speech, covered: [Span(0, 1400)]))
        #expect(!estimate.isConfident)
    }

    @Test func refusesWhenTheSpeechHasNothingToDoWithTheCues() {
        // Another film's speech (a wrong subtitle, another episode).
        var random = Random(state: 6)
        for _ in 0..<200 {
            let cues = Self.film(&random, delay: 0, missing: 0, extraPerSecond: 0).cues
            let speech = Self.film(&random, delay: 0, missing: 0.1, extraPerSecond: 0.015).speech
            let estimate = SubtitleSyncEstimator.estimate(cues: cues, speech: speech, covered: [Span(200, 800)])
            #expect(estimate?.isConfident != true)
        }
    }

    @Test func refusesWhenCuesRepeatTooRegularly() throws {
        // Identical 2 s cues every 6 s: every 6 s of shift fits as well.
        let cues = (0..<300).map { Span(Double($0) * 6, Double($0) * 6 + 2) }
        let speech = cues.map { Span($0.start + 1.3, $0.end + 1.3) }
        let estimate = try #require(SubtitleSyncEstimator.estimate(cues: cues, speech: speech, covered: [Span(100, 1500)]))
        #expect(!estimate.isConfident)
        #expect(estimate.margin < 1.5)
    }

    @Test func separateStretchesOfAudioCountTogether() throws {
        // Watched 3 minutes, sought ahead, watched 3 more: both windows count,
        // the gap between them doesn't.
        var random = Random(state: 7)
        let (cues, speech) = Self.film(&random, delay: -4.2, missing: 0.1, extraPerSecond: 0.015)
        let estimate = try #require(SubtitleSyncEstimator.estimate(cues: cues, speech: speech,
                                                                   covered: [Span(200, 380), Span(900, 1080)]))
        #expect(abs(estimate.delay + 4.2) <= 0.4)
        #expect(abs(estimate.coveredSeconds - 360) < 0.5)
        #expect(estimate.isConfident)
    }

    @Test func nothingToCompareIsNil() {
        #expect(SubtitleSyncEstimator.estimate(cues: [Span(1, 2)], speech: [], covered: [Span(0, 100)]) == nil)
        #expect(SubtitleSyncEstimator.estimate(cues: [], speech: [Span(1, 2)], covered: [Span(0, 100)]) == nil)
        #expect(SubtitleSyncEstimator.estimate(cues: [Span(1, 2)], speech: [Span(1, 2)], covered: []) == nil)
    }

    @Test func searchingIsCheap() {
        // Ten minutes of audio against a two-hour film's cues, ±120 s.
        var random = Random(state: 8)
        let (cues, speech) = Self.film(&random, delay: 12, missing: 0.2, extraPerSecond: 0.03, duration: 7200)
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            _ = SubtitleSyncEstimator.estimate(cues: cues, speech: speech, covered: [Span(1000, 1600)])
        }
        #expect(elapsed < .milliseconds(500))
    }

    // MARK: From audio

    /// Bursts of noise at the cues' times shifted by `delay`, over a quiet
    /// floor, written as a 16 kHz WAV file.
    static func audioFile(cues: [Span], delay: Double, duration: Double) throws -> URL {
        let rate = 16000.0
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sync-\(UUID().uuidString).wav")
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = Int(rate * duration)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        let data = buffer.floatChannelData![0]
        var random = Random(state: 9)
        for i in 0..<frames { data[i] = Float(random.uniform(-0.0005, 0.0005)) }
        for cue in cues {
            let a = max(0, Int((cue.start + delay) * rate)), b = min(frames, Int((cue.end + delay) * rate))
            guard a < b else { continue }
            // A voice-like 180 Hz carrier with a syllable-rate flutter.
            for i in a..<b {
                let t = Double(i) / rate
                data[i] += Float(0.2 * sin(2 * .pi * 180 * t) * (0.6 + 0.4 * sin(2 * .pi * 4 * t)))
            }
        }
        try file.write(from: buffer)
        return url
    }

    @Test func aFilesAudioGivesTheDelay() async throws {
        var random = Random(state: 10)
        let cues = Self.film(&random, delay: 0, missing: 0, extraPerSecond: 0, duration: 400).cues
        let url = try Self.audioFile(cues: cues, delay: 3.7, duration: 420)
        defer { try? FileManager.default.removeItem(at: url) }
        // Tone bursts aren't speech to the sound classifier: the energy detector, which they are to.
        let reader = try await RAVESpeechActivityReader(asset: AVURLAsset(url: url), trackID: nil, start: 30, detector: .energy)
        var progress = try await reader.read(through: 60, maximumChunks: 10_000)
        #expect(progress.covered.start == 30)
        #expect(progress.covered.end >= 60)
        while !progress.finished { progress = try await reader.read(through: .infinity, maximumChunks: 64) }
        #expect(progress.covered.end > 400)
        let estimate = try #require(SubtitleSyncEstimator.estimate(cues: cues, speech: progress.speech, covered: [progress.covered]))
        #expect(abs(estimate.delay - 3.7) <= 0.15)
        #expect(estimate.isConfident)
    }
}

/// Real footage, run by hand: `SUBTITLE_SYNC_AUDIO=<film or its audio> SUBTITLE_SYNC_SRT=<its subtitles>
/// swift test --filter SubtitleSyncFootage`. The subtitles are shifted by known amounts; the audio is read
/// from a few start points as playback would read it, and the estimate is tried after every 15 s of new
/// speech once there are 90 s, as `SubtitleAutoSync` does. Prints when (in seconds of film from the start
/// point) it became confident and how far off it was.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SUBTITLE_SYNC_AUDIO"] != nil))
struct SubtitleSyncFootage {
    typealias Span = SubtitleSyncEstimator.Span

    static func srt(_ text: String) -> [Span] {
        func seconds(_ s: Substring) -> Double? {
            let parts = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":")
            guard parts.count == 3, let h = Double(parts[0]), let m = Double(parts[1]), let sec = Double(parts[2]) else { return nil }
            return h * 3600 + m * 60 + sec
        }
        var cues: [Span] = []
        let blocks = text.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n\n")
        for block in blocks {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: true)
            guard let timing = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let ends = lines[timing].components(separatedBy: "-->")
            guard ends.count == 2, let a = seconds(Substring(ends[0])), let b = seconds(Substring(ends[1].split(separator: " ").first ?? "")) else { continue }
            let body = lines[(timing + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespaces)
            // Sound descriptions and music are not speech (as `SubtitleAutoSync.spokenSpans`).
            if body.isEmpty || body.hasPrefix("♪") || (body.hasPrefix("[") && body.hasSuffix("]")) { continue }
            cues.append(Span(a, b))
        }
        return cues
    }

    @Test func measure() async throws {
        let env = ProcessInfo.processInfo.environment
        let audio = URL(fileURLWithPath: env["SUBTITLE_SYNC_AUDIO"]!)
        let cues = Self.srt(try String(contentsOfFile: env["SUBTITLE_SYNC_SRT"]!, encoding: .utf8))
        let starts = (env["SUBTITLE_SYNC_STARTS"] ?? "0").split(separator: ",").compactMap { Double($0) }
        let shifts = [0, -2.4, 3.7, -11.3, 27.5, -58.9, 95]
        print("footage: \(audio.lastPathComponent), \(cues.count) spoken cues, \(Int(cues.reduce(0) { $0 + $1.end - $1.start })) s of cues")
        for start in starts {
            let clock = ContinuousClock()
            let began = clock.now
            let detector: RAVESpeechActivityReader.Detector = env["SUBTITLE_SYNC_DETECTOR"] == "energy" ? .energy : .classifier
            let reader = try await RAVESpeechActivityReader(asset: AVURLAsset(url: audio), trackID: nil, start: start, detector: detector)
            // Snapshots every 5 s of film, as playback would hand them over.
            var snapshots: [RAVESpeechActivityReader.Progress] = []
            var target = start + 5
            while true {
                let progress = try await reader.read(through: target, maximumChunks: 100_000)
                snapshots.append(progress)
                if progress.finished { break }
                target += 5
            }
            let decode = clock.now - began
            let last = snapshots.last!
            print(String(format: "start %.0f s: read %.0f s of audio in %@, speech found %.0f s", start,
                         last.covered.end - start, "\(decode)", last.speech.reduce(0) { $0 + $1.end - $1.start }))
            if env["SUBTITLE_SYNC_DUMP"] != nil {
                let lengths = last.speech.map { $0.end - $0.start }.sorted()
                print("  speech spans \(lengths.count), median \(lengths[lengths.count / 2]) s, longest \(lengths.last ?? 0) s")
                let grid = { (spans: [Span]) -> Set<Int> in Set(spans.flatMap { Int($0.start * 10)..<max(Int($0.start * 10), Int($0.end * 10)) }) }
                let cueCells = grid(cues.filter { $0.end > start }), speechCells = grid(last.speech)
                let both = cueCells.intersection(speechCells).count
                print("  cue time with speech \(both * 100 / max(1, cueCells.count))%, speech time under a cue \(both * 100 / max(1, speechCells.count))%")
                for span in last.speech.prefix(60) { print(String(format: "    speech %.1f–%.1f", span.start, span.end)) }
            }
            // Another film's subtitles against this audio: must never be confident.
            if let count = env["SUBTITLE_SYNC_NULL"].flatMap(Int.init) {
                var random = SubtitleSyncEstimatorTests.Random(state: 99)
                var confident = 0, highest = 0.0
                for _ in 0..<count {
                    let other = SubtitleSyncEstimatorTests.film(&random, delay: 0, missing: 0, extraPerSecond: 0, duration: 900).cues
                    if let e = SubtitleSyncEstimator.estimate(cues: other, speech: last.speech, covered: [last.covered]) {
                        highest = max(highest, e.peakScore)
                        if e.isConfident { confident += 1 }
                    }
                }
                print("  unrelated subtitles: \(confident) of \(count) confident, highest peak \(String(format: "%.1f", highest)) σ")
            }
            // The subtitle as published: the reference every shift is measured against.
            var reference: Double?
            for shift in shifts {
                let shifted = cues.map { Span($0.start + shift, $0.end + shift) }
                var tried = 0.0
                var outcome = "never confident"
                var finalEstimate: SubtitleSyncEstimator.Estimate?
                for snapshot in snapshots {
                    let speech = snapshot.speech.reduce(0) { $0 + $1.end - $1.start }
                    guard speech >= 90, speech >= tried + 15 || snapshot.finished else { continue }
                    tried = speech
                    var settings = SubtitleSyncEstimator.Settings()
                    if let bridge = env["SUBTITLE_SYNC_BRIDGE"].flatMap(Double.init) { settings.speechBridge = bridge }
                    let maxSpan = env["SUBTITLE_SYNC_MAXSPAN"].flatMap(Double.init) ?? .infinity
                    let speechUsed = snapshot.speech.filter { $0.end - $0.start <= maxSpan }
                    guard let estimate = SubtitleSyncEstimator.estimate(cues: shifted, speech: speechUsed, covered: [snapshot.covered], settings: settings) else { continue }
                    finalEstimate = estimate
                    if estimate.isConfident {
                        if shift == 0 { reference = estimate.delay }
                        let expected = (reference ?? 0) - shift
                        outcome = String(format: "confident after %.0f s of film (speech %.0f s): delay %+.1f, expected %+.1f, error %.1f s, peak %.1f σ, margin %.1f σ",
                                         snapshot.covered.end - start, speech, estimate.delay, expected, abs(estimate.delay - expected), estimate.peakScore, estimate.margin)
                        break
                    }
                }
                if outcome == "never confident", let e = finalEstimate {
                    outcome += String(format: " (best %+.1f, peak %.1f σ, margin %.1f σ, speech %.0f s)", e.delay, e.peakScore, e.margin, e.speechSeconds)
                }
                print(String(format: "  shift %+6.1f: ", shift) + outcome)
            }
        }
    }
}
