/*
 MatroskaRemux - any window of an audio track, decoded to PCM

 For a player that mixes the sound itself rather than handing a stream to
 AVPlayer: Convolution's film player plays a 3D Blu-ray remux's own sound this
 way when the server has no object audio for it (its picture is decoded on
 the device, so there is no HLS to carry the audio), and Convolution's video
 window plays a 7.1 MKV track beside the picture at each speaker's position.

 Two backings share the same interface:
 - `open(session:decoding:)` reads from a live `RemuxSession`'s parsed audio
   cache: AVPlayer already fetched the MKV's clusters for the picture, so the
   sound reuses those exact compressed frames with zero extra network I/O.
 - `open(source:decoding:)` reads directly from a `ByteSource` (e.g. a 3D
   Blu-ray MKV played through `MVCPictureSource` with no `RemuxSession`). It
   partitions the file into Cue-aligned spans, reads each span once in large
   sequential chunks (avoiding the hundreds of small HTTP Range round trips
   that skipping individual high-bitrate video frames causes), coalesces
   concurrent reads for the same span, and keeps a bounded LRU cache of the
   extracted compressed audio frames so sequential windows and priming across
   boundaries never re-read the same clusters.

 Each window is decoded with a fresh decoder after a quarter second of priming
 (a fresh DTS filterbank or TrueHD decoder needs it, see `AudioTranscode.swift`),
 so a window read twice produces the same samples. Decoders come from the
 caller, as for the remux (`RemuxAudioDecoding`: the system's AAC/AC-3/E-AC-3
 everywhere, FFmpeg's DTS/TrueHD in the sideload edition).
 */

import Foundation

public final class MatroskaAudioReader: Sendable {
    public struct Track: Sendable, Equatable {
        public var number: UInt64
        public var codecID: String
        public var language: String?
        public var name: String?
        public var channels: Int
        public var sampleRate: Int
        public var isDefault: Bool
    }

    /// A window's PCM: one plane per channel, in `speakers` order.
    public struct Window: Sendable {
        public var sampleRate: Int
        public var speakers: [RemuxSpeaker]
        public var planes: [[Float]]
    }

    private enum Backing: Sendable {
        case direct(DirectBacking)
        case session(RemuxSession)
    }

    /// A compressed audio frame extracted from a cluster scan.
    struct CachedFrame: Sendable {
        var blockTimestamp: Int64
        var laceIndex: Int
        var laceCount: Int
        var blockDuration: Int64?
        var data: [UInt8]
    }

    /// A Cue-bounded byte range in the file whose audio frames are parsed once
    /// and cached.
    struct CueSpan: Sendable, Equatable {
        /// Earliest Cue timestamp in this span, in file ticks.
        var startTime: Int64
        /// Byte offset where the span's first Cluster begins.
        var startPosition: Int64
        /// Byte offset where the next span begins (or `contentEnd`).
        var endPosition: Int64
    }

    private final class DirectBacking: Sendable {
        let source: any ByteSource
        let header: MatroskaHeader
        let spans: [CueSpan]
        let spanCache: SpanCache
        let origins = Origins()

        init(source: any ByteSource, header: MatroskaHeader) {
            self.source = source
            self.header = header
            self.spans = MatroskaAudioReader.buildSpans(header: header)
            self.spanCache = SpanCache(source: source, header: header, spans: spans)
        }
    }

    /// Each track's first frame time, read once: where its sample grid starts.
    private final class Origins: @unchecked Sendable {
        private let lock = NSLock()
        private var ticks: [UInt64: Int64] = [:]
        func get(_ track: UInt64) -> Int64? { lock.withLock { ticks[track] } }
        func set(_ track: UInt64, _ value: Int64) { lock.withLock { ticks[track] = value } }
    }

    /// Coalesces and caches compressed audio frames per `(track, spanIndex)`.
    private actor SpanCache {
        private struct Key: Hashable {
            var track: UInt64
            var spanIndex: Int
        }

        private struct Entry {
            var frames: [CachedFrame]
            var bytes: Int
        }

        let source: any ByteSource
        let header: MatroskaHeader
        let spans: [CueSpan]
        private let maxCacheBytes: Int
        private var entries: [Key: Entry] = [:]
        private var order: [Key] = []
        private var inFlight: [Key: Task<Entry, Error>] = [:]
        private var totalBytes = 0

        init(source: any ByteSource, header: MatroskaHeader, spans: [CueSpan], maxCacheBytes: Int = 48 << 20) {
            self.source = source
            self.header = header
            self.spans = spans
            self.maxCacheBytes = maxCacheBytes
        }

        func cachedFirstFrameTimestamp(track: UInt64, spanIndex: Int) -> Int64? {
            entries[Key(track: track, spanIndex: spanIndex)]?.frames.first?.blockTimestamp
        }

        func frames(track: MatroskaTrack, spanIndex: Int) async throws -> [CachedFrame] {
            let key = Key(track: track.number, spanIndex: spanIndex)
            if let entry = entries[key] {
                order.removeAll { $0 == key }
                order.append(key)
                return entry.frames
            }
            if let task = inFlight[key] {
                return try await task.value.frames
            }
            let span = spans[spanIndex]
            let source = self.source
            let chunk = MatroskaAudioReader.spanChunkSize(spanBytes: span.endPosition - span.startPosition,
                                                          isLocal: source.isLocal)
            let task = Task<Entry, Error> {
                var reader = ClusterReader(
                    source: source,
                    start: span.startPosition,
                    limit: span.endPosition,
                    chunkSize: chunk,
                    modes: [track.number: .frames],
                    strippedHeaders: [track.number: track.strippedHeader]
                )
                var frames: [CachedFrame] = []
                var bytes = 0
                while let frame = try await reader.next() {
                    bytes += frame.data.count
                    frames.append(CachedFrame(
                        blockTimestamp: frame.blockTimestamp,
                        laceIndex: frame.laceIndex,
                        laceCount: frame.laceCount,
                        blockDuration: frame.blockDuration,
                        data: frame.data
                    ))
                }
                return Entry(frames: frames, bytes: bytes)
            }
            inFlight[key] = task
            do {
                let entry = try await task.value
                inFlight[key] = nil
                entries[key] = entry
                order.removeAll { $0 == key }
                order.append(key)
                totalBytes += entry.bytes
                // Keep at least two spans so priming across a Cue boundary
                // stays warm even on high-bitrate lossless tracks.
                while order.count > 2, totalBytes > maxCacheBytes {
                    let evicted = order.removeFirst()
                    if let removed = entries.removeValue(forKey: evicted) {
                        totalBytes -= removed.bytes
                    }
                }
                return entry.frames
            } catch {
                inFlight[key] = nil
                throw error
            }
        }
    }

    public let tracks: [Track]
    /// Seconds, when the file says.
    public let durationSeconds: Double?
    private let backing: Backing
    private let decoding: RemuxAudioDecoding
    private static let primingSeconds = 0.25

    /// Reads the file's header and Cues; offers the audio tracks `decoding`
    /// decodes.
    public static func open(source: any ByteSource, decoding: RemuxAudioDecoding) async throws -> MatroskaAudioReader {
        let header = try await MatroskaHeaderReader.read(source)
        return MatroskaAudioReader(direct: DirectBacking(source: source, header: header), decoding: decoding)
    }

    /// Reads audio windows from a live `RemuxSession`, reusing the raw audio
    /// frames it already parsed for the player's HLS segments.
    public static func open(session: RemuxSession, decoding: RemuxAudioDecoding) -> MatroskaAudioReader {
        MatroskaAudioReader(session: session, decoding: decoding)
    }

    private init(direct: DirectBacking, decoding: RemuxAudioDecoding) {
        self.backing = .direct(direct)
        self.decoding = decoding
        let header = direct.header
        durationSeconds = header.durationNanoseconds.map { Double($0) / 1e9 }
        tracks = header.tracks.compactMap { track in
            guard track.kind == .audio, track.isEnabled, track.unreadableEncoding == nil,
                  decoding.decodes(track.codecID), let audio = track.audio else { return nil }
            return Track(number: track.number, codecID: track.codecID, language: track.bcp47Language, name: track.name,
                         channels: audio.channels,
                         sampleRate: Int((audio.outputSamplingFrequency ?? audio.samplingFrequency).rounded()),
                         isDefault: track.isDefault)
        }
    }

    private init(session: RemuxSession, decoding: RemuxAudioDecoding) {
        self.backing = .session(session)
        self.decoding = decoding
        durationSeconds = session.summary.durationSeconds > 0 ? session.summary.durationSeconds : nil
        tracks = session.decodableAudioTracks(decoding: decoding)
    }

    /// Sequential fetch size for reading a Cue span.
    ///
    /// Small chunks (~48 KiB) tried to skip high-bitrate video blocks, but in
    /// a 4K HEVC remux every video frame is 75-250 KiB (> 48 KiB), turning a
    /// single 4 s window into 200-460 sequential HTTP Range round trips
    /// (17-34 s on Wi-Fi). Reading each Cue span once in large sequential
    /// chunks (up to 8 MiB) and caching the extracted audio frames reduces
    /// that to a handful of requests shared across multiple 4 s windows.
    static func spanChunkSize(spanBytes: Int64, isLocal: Bool) -> Int {
        if isLocal { return 1 << 20 }
        let minimum: Int64 = 1 << 20
        let maximum: Int64 = 8 << 20
        guard spanBytes > 0, spanBytes < Int64.max / 2 else { return 4 << 20 }
        return Int(min(maximum, max(minimum, spanBytes + (64 << 10))))
    }

    /// Groups the file's Cues into non-overlapping, cluster-aligned spans
    /// covering `[firstCluster, contentEnd)`.
    static func buildSpans(header: MatroskaHeader) -> [CueSpan] {
        guard !header.cues.isEmpty else { return [] }
        let videoTrack = header.tracks.first(where: { $0.kind == .video && $0.isEnabled })?.number
        let preferred = videoTrack.map { v in header.cues.filter { $0.track == v } } ?? []
        let raw = preferred.isEmpty ? header.cues : preferred
        let sorted = raw.sorted {
            $0.clusterPosition == $1.clusterPosition ? $0.time < $1.time : $0.clusterPosition < $1.clusterPosition
        }
        // Keep strictly increasing cluster positions and merge very short cues
        // (< 4 s) into ~4-12 s spans so each HTTP fetch amortizes across windows.
        let minTicks = Int64(4.0 * 1e9 / Double(max(1, header.timestampScale)))
        let contentEnd = header.contentEnd ?? Int64.max
        var starts: [(time: Int64, position: Int64)] = []
        if let firstCluster = header.firstClusterPosition,
           let firstCue = sorted.first, firstCluster < firstCue.clusterPosition {
            starts.append((time: min(0, firstCue.time), position: firstCluster))
        }
        for cue in sorted {
            guard cue.clusterPosition < contentEnd else { continue }
            if let last = starts.last {
                if cue.clusterPosition <= last.position { continue }
                if cue.time - last.time < minTicks, cue.clusterPosition - last.position < (16 << 20) { continue }
            }
            starts.append((time: cue.time, position: cue.clusterPosition))
        }
        guard !starts.isEmpty else { return [] }
        return starts.indices.map { i in
            let endPos = i + 1 < starts.count ? starts[i + 1].position : contentEnd
            return CueSpan(startTime: starts[i].time, startPosition: starts[i].position, endPosition: endPos)
        }
    }

    /// `frames` samples of `track` from `start` seconds of the file's time.
    /// What the track doesn't cover (before it starts, past its end, a frame
    /// that didn't decode) is silence; a window that decodes nothing throws.
    public func read(track number: UInt64, from start: Double, frames: Int) async throws -> Window {
        switch backing {
        case .direct(let direct):
            return try await readDirect(direct, track: number, from: start, frames: frames)
        case .session(let session):
            return try await readFromSession(session, track: number, from: start, frames: frames)
        }
    }

    // MARK: - Shared RemuxSession path

    private func readFromSession(_ session: RemuxSession, track number: UInt64, from start: Double, frames: Int) async throws -> Window {
        let (plan, selected, startSamples) = try await session.audioWindowFrames(
            track: number, start: start, frames: frames, primingSeconds: Self.primingSeconds
        )
        let rate = plan.sampleRate
        guard !selected.isEmpty else {
            return Window(
                sampleRate: rate,
                speakers: Array(repeating: .other, count: plan.channels),
                planes: Array(repeating: [Float](repeating: 0, count: frames), count: plan.channels)
            )
        }
        guard let decoder = decoding.make(plan.track.codecID, plan.track.codecPrivate) else {
            throw RemuxError.declined("no decoder for audio track \(number)")
        }
        for frame in selected { decoder.feed(frame.data) }
        decoder.finish()
        let sampleRate = decoder.sampleRate > 0 ? decoder.sampleRate : rate
        let speakers = decoder.speakers
        guard !speakers.isEmpty, decoder.frameCount > 0 else {
            throw RemuxError.declined("audio track \(number) decoded nothing")
        }
        let decoded = decoder.frameCount
        // Align decoded samples against the exact end of the fed span (matching
        // `RemuxSession.transcoded`), or the first frame's exact grid time when
        // constant-frame-length decoding has no delay/priming offset.
        let spanEnd = selected[selected.count - 1].time + Int64(selected[selected.count - 1].samples)
        let firstTime = selected[0].time
        let pcmStart: Int64
        if decoded % selected.count == 0, spanEnd - firstTime == Int64(decoded) {
            pcmStart = firstTime
        } else {
            pcmStart = spanEnd - Int64(decoded)
        }
        let targetStart = sampleRate == rate ? startSamples : Int64((start * Double(sampleRate)).rounded())
        let offset = Int(targetStart - pcmStart)
        let channels = speakers.count
        var planes = [[Float]](repeating: [Float](repeating: 0, count: frames), count: channels)
        decoder.withSamples { samples in
            let available = samples.count / channels
            for i in 0 ..< frames {
                let s = offset + i
                guard s >= 0, s < available else { continue }
                for c in 0 ..< channels { planes[c][i] = Float(samples[s * channels + c]) / 8_388_608 }
            }
        }
        return Window(sampleRate: sampleRate, speakers: speakers, planes: planes)
    }

    // MARK: - Direct ByteSource path

    private func readDirect(_ direct: DirectBacking, track number: UInt64, from start: Double, frames: Int) async throws -> Window {
        let header = direct.header
        guard let track = header.tracks.first(where: { $0.number == number }),
              let decoder = decoding.make(track.codecID, track.codecPrivate) else {
            throw RemuxError.declined("no decoder for audio track \(number)")
        }
        let scale = Double(header.timestampScale)
        let ticks = { (seconds: Double) in Int64((seconds * 1e9 / scale).rounded(.down)) }
        let seconds = { (ticks: Int64) in Double(ticks) * scale / 1e9 }
        let from = start - Self.primingSeconds
        let nominalRate = Double(track.audio.map { $0.outputSamplingFrequency ?? $0.samplingFrequency } ?? 48_000)
        let end = start + Double(frames) / nominalRate

        var first: Double?
        var spanEnd: Double?
        var fed = 0
        var fedTimes: [(ticks: Int64, lace: Int)] = []

        func consume(_ frame: CachedFrame) -> Bool {
            let time = seconds(frame.blockTimestamp)
            if time < from - 0.05 { return true }
            if time >= end {
                spanEnd = time
                return false
            }
            if first == nil { first = time }
            decoder.feed(frame.data)
            fed += 1
            fedTimes.append((frame.blockTimestamp, frame.laceIndex))
            if let duration = frame.blockDuration, frame.laceIndex == frame.laceCount - 1 {
                spanEnd = time + seconds(duration)
            } else {
                spanEnd = nil
            }
            return true
        }

        if !direct.spans.isEmpty {
            let targetTicks = ticks(from - 0.05)
            var spanIndex = direct.spans.lastIndex { $0.startTime <= targetTicks } ?? 0
            // Interleaved audio just before a Cue's video keyframe may live at
            // the end of the previous span; step back one span when close.
            if spanIndex > 0, targetTicks - direct.spans[spanIndex].startTime < ticks(0.5) {
                spanIndex -= 1
            }
            var done = false
            while spanIndex < direct.spans.count, !done {
                let spanFrames = try await direct.spanCache.frames(track: track, spanIndex: spanIndex)
                for frame in spanFrames {
                    if !consume(frame) {
                        done = true
                        break
                    }
                }
                spanIndex += 1
            }
        } else {
            let clusterStart = header.firstClusterPosition ?? header.segmentDataStart
            var reader = ClusterReader(
                source: direct.source,
                start: clusterStart,
                limit: header.contentEnd ?? Int64.max,
                chunkSize: direct.source.isLocal ? (1 << 20) : (4 << 20),
                modes: [number: .frames],
                strippedHeaders: [number: track.strippedHeader]
            )
            while let frame = try await reader.next() {
                let cached = CachedFrame(
                    blockTimestamp: frame.blockTimestamp,
                    laceIndex: frame.laceIndex,
                    laceCount: frame.laceCount,
                    blockDuration: frame.blockDuration,
                    data: frame.data
                )
                if !consume(cached) { break }
            }
        }

        decoder.finish()
        let sampleRate = decoder.sampleRate > 0 ? decoder.sampleRate : Int(nominalRate)
        let speakers = decoder.speakers
        guard fed > 0, first != nil, !speakers.isEmpty, decoder.frameCount > 0 else {
            if fed == 0 {
                let channels = track.audio?.channels ?? 2
                return Window(sampleRate: Int(nominalRate), speakers: Array(repeating: .other, count: channels),
                              planes: Array(repeating: [Float](repeating: 0, count: frames), count: channels))
            }
            throw RemuxError.declined("audio track \(number) decoded nothing")
        }
        let decoded = decoder.frameCount
        let rate = Double(sampleRate)
        let pcmStart: Double
        if decoded % fed == 0, case let perFrame = decoded / fed, perFrame > 0,
           let origin = try await firstFrameTicks(of: track, direct: direct) {
            let estimates = fedTimes.enumerated().map { i, t in
                Int64((seconds(t.ticks) * rate).rounded()) + Int64((t.lace - i) * perFrame)
            }.sorted()
            let estimate = estimates[estimates.count / 2]
            let gridStart = Int64((seconds(origin) * rate).rounded())
            let step = Double(estimate - gridStart) / Double(perFrame)
            pcmStart = Double(gridStart + Int64(step.rounded()) * Int64(perFrame)) / rate
        } else {
            pcmStart = spanEnd.map { $0 - Double(decoded) / rate } ?? first ?? 0
        }
        let offset = Int(((start - pcmStart) * rate).rounded())
        let channels = speakers.count
        var planes = [[Float]](repeating: [Float](repeating: 0, count: frames), count: channels)
        decoder.withSamples { samples in
            let available = samples.count / channels
            for i in 0 ..< frames {
                let s = offset + i
                guard s >= 0, s < available else { continue }
                for c in 0 ..< channels { planes[c][i] = Float(samples[s * channels + c]) / 8_388_608 }
            }
        }
        return Window(sampleRate: sampleRate, speakers: speakers, planes: planes)
    }

    /// The track's first frame, from the first Cluster on (within 64 MB).
    private func firstFrameTicks(of track: MatroskaTrack, direct: DirectBacking) async throws -> Int64? {
        if let known = direct.origins.get(track.number) { return known }
        if !direct.spans.isEmpty,
           let cached = await direct.spanCache.cachedFirstFrameTimestamp(track: track.number, spanIndex: 0) {
            direct.origins.set(track.number, cached)
            return cached
        }
        let header = direct.header
        let start = header.firstClusterPosition ?? header.segmentDataStart
        var reader = ClusterReader(source: direct.source, start: start, limit: min(header.contentEnd ?? Int64.max, start + (64 << 20)),
                                   chunkSize: 256 << 10, modes: [track.number: .headers])
        guard let frame = try await reader.next() else { return nil }
        direct.origins.set(track.number, frame.blockTimestamp)
        return frame.blockTimestamp
    }
}
