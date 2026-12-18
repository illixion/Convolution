import AVFoundation
import Foundation
import SoundAnalysis

/// Where people speak in a film's audio, from a start time on, for
/// `SubtitleSyncEstimator`. It reads the same audio AI captions read (a
/// remux's or an HLS stream's segments, a film's object-audio scene, or the
/// file itself through `AVAssetReader`), takes the dialogue channel the same
/// way (`DialogueMixer`) and marks speech with the system's sound classifier
/// (SoundAnalysis, its "speech" class over half-second windows). No speech
/// recognizer runs: on a Mac it classifies 12 minutes of audio in about 6 s.
///
/// The classifier, not `VoiceActivity`'s energy measure: on Tears of Steel's
/// soundtrack the energy measure counted the score and the effects as speech
/// (a 31 s "line" over the opening music), and the right shift scored 3–4 σ,
/// never enough to apply; the classifier's speech scored 6–7 σ with less of
/// it. `VoiceActivity` remains the fallback where the classifier can't start.
///
/// The caller decides how far ahead to read (`read(through:)`): a local file
/// can be read minutes ahead in a second or two; a stream only as fast as it
/// downloads, and reading too far ahead competes with the picture.
@available(macOS 26, iOS 26, tvOS 26, visionOS 26, *)
public actor RAVESpeechActivityReader {
    public struct Progress: Sendable {
        /// Speech found since `start`, film time.
        public var speech: [SubtitleSyncEstimator.Span]
        /// The audio read so far: `start` to where it reached.
        public var covered: SubtitleSyncEstimator.Span
        /// The audio ended (or the source did).
        public var finished: Bool
    }

    /// How speech is told from everything else.
    public enum Detector: Sendable {
        /// SoundAnalysis's sound classifier (falls back to `.energy` where it can't start).
        case classifier
        /// `VoiceActivity`: loud enough over a tracked noise floor.
        case energy
    }

    public nonisolated let start: Double
    private let detector: Detector
    private var pull: (@Sendable () async throws -> RAVECaptionAudioChunk?)?
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var mixer = DialogueMixer()
    private var voice = VoiceActivity()
    private var converter: AVAudioConverter?
    private var through: Double
    private var ended = false
    private var classifier: SpeechClassifier?
    private var triedClassifier = false

    /// Audio from a caption source (a remux, an HLS stream, a film's scene).
    public init(source: RAVECaptionAudioSource, start: Double, detector: Detector = .classifier) {
        self.start = start
        self.detector = detector
        through = start
        pull = source.next
    }

    /// Audio from the file the player reads: `trackID` (the one playing) or
    /// the first audio track. Throws for an asset with no readable audio
    /// (HLS: use a caption source for it).
    public init(asset: AVAsset, trackID: CMPersistentTrackID?, start: Double, detector: Detector = .classifier) async throws {
        self.start = start
        self.detector = detector
        through = start
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first(where: { $0.trackID == trackID }) ?? tracks.first else {
            throw CaptionFailure("This video has no readable audio track.")
        }
        let reader = try AVAssetReader(asset: asset)
        // One channel, as AI captions' file reader takes it: AVAssetReader's
        // downmix. 16 kHz is plenty for an energy measure and decodes fastest.
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 16000), duration: .positiveInfinity)
        guard reader.startReading() else { throw reader.error ?? CaptionFailure("Cannot decode this video's audio.") }
        self.reader = reader
        self.output = output
    }

    isolated deinit { reader?.cancelReading() }

    /// Reads on until the audio reaches `target` (film time), the source ends,
    /// or `maximumChunks` decoded buffers have gone by (so a caller can check
    /// the playhead between calls), and says what has been heard so far.
    public func read(through target: Double, maximumChunks: Int = 64) async throws -> Progress {
        var count = 0
        while !ended, through < target, count < maximumChunks {
            try Task.checkCancellation()
            guard let chunk = try await next() else { break }
            count += 1
            let buffer = chunk.buffer
            let seconds = Double(buffer.frameLength) / buffer.format.sampleRate
            guard chunk.time + seconds > start else { continue }
            through = max(through, chunk.time + seconds)
            let mono: AVAudioPCMBuffer
            if let mixed = mixer.mono(buffer) {
                mono = mixed
            } else {
                guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: buffer.format.sampleRate,
                                                 channels: 1, interleaved: false) else { continue }
                mono = try CaptionWorker.convert(buffer, to: format, converter: &converter)
            }
            guard mono.format.channelCount == 1, mono.floatChannelData != nil else { continue }
            if !triedClassifier {
                triedClassifier = true
                classifier = detector == .classifier ? SpeechClassifier() : nil
            }
            if let classifier {
                try classifier.add(mono, at: chunk.time)
            } else if let data = mono.floatChannelData {
                voice.add(UnsafeBufferPointer(start: data[0], count: Int(mono.frameLength)),
                          sampleRate: mono.format.sampleRate, at: chunk.time)
            }
        }
        if ended { classifier?.finish() }
        return progress
    }

    /// What has been heard so far: only audio the classifier has finished with counts as covered.
    public var progress: Progress {
        if let classifier {
            let (speech, analyzed) = classifier.results()
            let end = ended ? through : min(through, max(start, analyzed))
            return Progress(speech: speech.filter { $0.end > start }.map { .init(max(start, $0.start), $0.end) },
                            covered: .init(start, end), finished: ended)
        }
        let speech = voice.spans
            .filter { $0.end - $0.start >= VoiceActivity.minimumSpan && $0.end > start }
            .map { SubtitleSyncEstimator.Span(max(start, $0.start), $0.end) }
        return Progress(speech: speech, covered: .init(start, through), finished: ended)
    }

    public func cancel() {
        reader?.cancelReading()
        ended = true
    }

    private func next() async throws -> RAVECaptionAudioChunk? {
        if let pull {
            guard let chunk = try await pull() else { ended = true; return nil }
            return chunk
        }
        guard let output, let reader else { ended = true; return nil }
        while true {
            if let sample = output.copyNextSampleBuffer() {
                guard let packet = try CaptionWorker.pcm(sample) else { continue }
                return RAVECaptionAudioChunk(buffer: packet.buffer, time: packet.time)
            }
            if reader.status == .failed { throw reader.error ?? CaptionFailure("Audio decoding failed.") }
            ended = true
            return nil
        }
    }
}

/// SoundAnalysis's built-in classifier, fed 16 kHz mono, its "speech" class
/// read as speech wherever a window is at least `threshold` sure. A window's
/// middle (its hop) is what it marks, so neighbouring windows don't overlap.
/// Results arrive on the analyzer's own queue; each is put back on the film's
/// timeline through the anchors recorded as audio was fed.
private final class SpeechClassifier {
    static let windowSeconds = 0.5
    static let overlap = 0.5
    /// A third sure: on film soundtracks lower thresholds found more of the
    /// dialogue under music, and scored higher, than 0.5 or 0.7.
    static let threshold = 0.3
    private static let rate = 16000.0

    private let analyzer: SNAudioStreamAnalyzer
    private let format: AVAudioFormat
    private let observer = Observer()
    private var frames: AVAudioFramePosition = 0
    /// (stream frame, film time) where each fed buffer starts.
    private var anchors: [(frame: AVAudioFramePosition, time: Double)] = []

    init?() {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.rate, channels: 1, interleaved: false),
              let request = try? SNClassifySoundRequest(classifierIdentifier: .version1) else { return nil }
        request.windowDuration = CMTime(seconds: Self.windowSeconds, preferredTimescale: CMTimeScale(Self.rate))
        request.overlapFactor = Self.overlap
        let analyzer = SNAudioStreamAnalyzer(format: format)
        guard (try? analyzer.add(request, withObserver: observer)) != nil else { return nil }
        self.analyzer = analyzer
        self.format = format
    }

    private var converter: AVAudioConverter?
    private var finished = false

    func add(_ mono: AVAudioPCMBuffer, at time: Double) throws {
        let audio = try CaptionWorker.convert(mono, to: format, converter: &converter)
        guard audio.frameLength > 0 else { return }
        // A gap or overlap in what was fed (a segment boundary): a new anchor.
        let expected = anchors.last.map { $0.time + Double(frames - $0.frame) / Self.rate }
        if expected.map({ abs($0 - time) > 0.02 }) ?? true {
            observer.anchor(frame: frames, time: time)
            anchors.append((frames, time))
        }
        analyzer.analyze(audio, atAudioFramePosition: frames)
        frames += AVAudioFramePosition(audio.frameLength)
    }

    func finish() {
        guard !finished else { return }
        finished = true
        analyzer.completeAnalysis()
    }

    func results() -> (speech: [SubtitleSyncEstimator.Span], analyzedThrough: Double) {
        observer.snapshot()
    }

    private final class Observer: NSObject, SNResultsObserving, @unchecked Sendable {
        private let lock = NSLock()
        private var anchors: [(frame: AVAudioFramePosition, time: Double)] = []
        private var speech: [SubtitleSyncEstimator.Span] = []
        private var analyzedThrough = -Double.infinity

        func anchor(frame: AVAudioFramePosition, time: Double) {
            lock.lock(); anchors.append((frame, time)); lock.unlock()
        }

        func snapshot() -> ([SubtitleSyncEstimator.Span], Double) {
            lock.lock(); defer { lock.unlock() }
            return (speech, analyzedThrough)
        }

        /// Film time of a stream position: from the last anchor at or before it.
        private func time(of seconds: Double) -> Double {
            let frame = AVAudioFramePosition(seconds * SpeechClassifier.rate)
            guard let anchor = anchors.last(where: { $0.frame <= frame }) ?? anchors.first else { return seconds }
            return anchor.time + Double(frame - anchor.frame) / SpeechClassifier.rate
        }

        func request(_ request: SNRequest, didProduce result: SNResult) {
            guard let result = result as? SNClassificationResult else { return }
            let confidence = result.classification(forIdentifier: "speech")?.confidence ?? 0
            let range = result.timeRange
            let a = range.start.seconds, b = (range.start + range.duration).seconds
            guard a.isFinite, b.isFinite else { return }
            let hop = (b - a) * (1 - SpeechClassifier.overlap)
            let middle = (a + b) / 2
            lock.lock(); defer { lock.unlock() }
            let start = time(of: middle - hop / 2), end = time(of: middle + hop / 2)
            if confidence >= SpeechClassifier.threshold {
                if let last = speech.last, start <= last.end + 0.001, start >= last.start {
                    speech[speech.count - 1].end = max(last.end, end)
                } else {
                    speech.append(.init(start, end))
                }
            }
            analyzedThrough = max(analyzedThrough, end)
        }
    }
}
