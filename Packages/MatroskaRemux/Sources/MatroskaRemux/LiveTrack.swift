/*
 MatroskaRemux - a WebM stream as it arrives, served as fixed HLS slots

 For a stream that is never a file: bytes handed over in pieces, in the
 order a player appended them to a MediaSource buffer (YouTube's page: an
 init segment of EBML header, Segment, Info and Tracks, then whole
 Clusters, one track per stream, no Cues). `append` takes any split of
 those bytes; every Cluster that is complete is read into frames, whose
 bytes go to a file and whose times go into an index.

 The playlist is fixed before anything arrives: the video's length cut
 into slots of `slotSeconds` (a VOD playlist, so a player has a duration
 and seeks freely). `segment(slot:end:)` makes a slot's fMP4 media segment
 from the frames once they are there, or answers nil while they aren't,
 which tells the caller where its source has to go.

 - Video: a slot holds the GOPs whose keyframe falls inside it, from the
   first keyframe at or after its start to the first at or after its end.
   Every frame then belongs to exactly one slot, each slot starts on a
   keyframe, and consecutive slots meet exactly; a slot's real span is off
   its EXTINF by up to a GOP, which the player takes (it times by tfdt).
   A slot with no keyframe of its own (a GOP longer than a slot) is a
   segment with no samples.
 - Audio: a slot holds the frames timed inside it, a gap bridged by
   lengthening the frame before it, as the file remux does.

 Frames arrive in runs: what the page appended without a jump. A seek, or a
 re-fetch of something already appended, starts a new run; a slot is made
 from one run that covers it, so a jump never splices two places together.
 Times are the stream's own (2:00 into the video is 2:00), never shifted.
 An init segment whose sample entry differs from the first (another
 quality) starts frames that are kept out (`refusedFrames`): one playlist
 has one init.
 */

import Foundation

/// What a live track carries, for a playlist's attributes.
public struct LiveTrackFormat: Sendable, Equatable {
    public var isVideo: Bool
    public var codecs: String
    public var codecName: String
    public var width: Int
    public var height: Int
    /// HLS VIDEO-RANGE: SDR, PQ or HLG.
    public var videoRange: String
    public var framesPerSecond: Double?
    public var channels: Int
    public var sampleRate: Int
}

public actor MatroskaLiveTrack {
    /// A slot of the playlist the track is served as.
    public nonisolated let slotSeconds: Double
    /// Which track of the stream to take; nil takes the first video or
    /// audio track (a MediaSource stream has one).
    public nonisolated let kind: MatroskaTrack.Kind?

    public private(set) var format: LiveTrackFormat?
    public private(set) var initSegment: Data?
    /// Frames kept out: another quality's (a second init segment).
    public private(set) var refusedFrames = 0
    public private(set) var bytesIn: Int64 = 0

    private struct Frame {
        /// Presentation time at the plan's timescale (video) or in samples
        /// (audio).
        var ticks: Int64
        var isKeyframe: Bool
        /// Presentation time in seconds.
        var time: Double
        var offset: UInt64
        var length: Int
    }

    private struct Run {
        var frames: [Frame] = []
        var start: Double { frames.first?.time ?? 0 }
        var end: Double { frames.last?.time ?? 0 }
    }

    private let storage: FileHandle
    private let storageURL: URL
    private var storageEnd: UInt64 = 0

    private var buffer: [UInt8] = []
    private var head = 0
    private var timestampScale: Int64 = 1_000_000
    private var track: MatroskaTrack?
    private var trackChanged = false
    private var acceptsFrames = true
    private var video: VideoPlan?
    private var audio: AudioPlan?
    private var runs: [Run] = []
    /// The run frames are added to; nil after a jump, until the next frame
    /// starts one.
    private var current: Int?
    private var laceBase: Int64?

    /// `storage` is a file the frames' bytes are kept in (created here, and
    /// deleted when the track goes).
    public init(kind: MatroskaTrack.Kind? = nil, slotSeconds: Double = 10, storage: URL) throws {
        self.kind = kind
        self.slotSeconds = slotSeconds
        storageURL = storage
        FileManager.default.createFile(atPath: storage.path, contents: nil)
        self.storage = try FileHandle(forUpdating: storage)
    }

    deinit {
        try? storage.close()
        try? FileManager.default.removeItem(at: storageURL)
    }

    // MARK: - Taking bytes

    /// Takes the next bytes of the stream.
    public func append(_ data: Data) async throws {
        bytesIn += Int64(data.count)
        buffer.append(contentsOf: data)
        while true {
            let end = buffer.count
            guard let (id, idLength) = EBML.id(buffer, at: head, end: end),
                  let (size, sizeLength) = EBML.size(buffer, at: head + idLength, end: end) else { break }
            let bodyStart = head + idLength + sizeLength
            if id == MatroskaID.segment {
                head = bodyStart // step into it; its children follow
                continue
            }
            guard let size else { throw RemuxError.declined("unknown-size element \(String(id, radix: 16)) in a live stream") }
            let elementEnd = bodyStart + Int(size)
            guard elementEnd <= end else { break } // the rest hasn't arrived
            switch id {
            case MatroskaID.info:
                var header = MatroskaHeader()
                MatroskaHeaderReader.parseInfo(Array(buffer[bodyStart ..< elementEnd]), into: &header)
                timestampScale = header.timestampScale
            case MatroskaID.tracks:
                let tracks = MatroskaHeaderReader.parseTracks(Array(buffer[bodyStart ..< elementEnd]))
                if let first = tracks.first(where: { candidate in
                    guard candidate.isEnabled else { return false }
                    if let kind { return candidate.kind == kind }
                    return candidate.kind == .video || candidate.kind == .audio
                }) {
                    track = first
                    trackChanged = true
                }
            case MatroskaID.cluster:
                try await read(cluster: Array(buffer[head ..< elementEnd]))
            default:
                break // EBML header, SeekHead, Cues, Void, Tags
            }
            head = elementEnd
        }
        if head > 0, head >= buffer.count / 2 || head > 4 << 20 {
            buffer.removeFirst(head)
            head = 0
        }
    }

    /// The appender reset its parser (MediaSource `abort()`): what has
    /// arrived of an element not yet complete is dropped; the next bytes
    /// start a new element. Whether the frames after it continue the run is
    /// decided by their times.
    public func resetParser() {
        buffer.removeAll(keepingCapacity: true)
        head = 0
        laceBase = nil
    }

    /// Ends the run: the next frame starts a new one whatever its time.
    public func breakRun() {
        current = nil
        laceBase = nil
    }

    private func read(cluster: [UInt8]) async throws {
        guard let track else { return }
        var reader = ClusterReader(source: DataByteSource(Data(cluster)), start: 0, limit: Int64(cluster.count),
                                   chunkSize: cluster.count, modes: [track.number: .frames],
                                   strippedHeaders: [track.number: track.strippedHeader])
        while let frame = try await reader.next() {
            if track.kind == .video { try takeVideo(frame, track: track) } else { takeAudio(frame, track: track) }
        }
    }

    private func takeVideo(_ frame: MatroskaFrame, track: MatroskaTrack) throws {
        if trackChanged || video == nil {
            guard frame.isKeyframe else { return }
            let plan = try VideoPlan.make(track: track, firstKeyframe: frame.data, firstKeyframeTicks: frame.blockTimestamp,
                                          timestampScale: timestampScale, offsetNanoseconds: 0)
            trackChanged = false
            breakRun()
            if let video {
                acceptsFrames = plan.sampleEntry == video.sampleEntry && plan.timescale == video.timescale
            } else {
                video = plan
                initSegment = Data(FragmentWriter.initSegment(
                    handler: .video(width: plan.displayWidth, height: plan.displayHeight), timescale: plan.timescale,
                    language: "und", sampleEntry: plan.sampleEntry))
                format = LiveTrackFormat(isVideo: true, codecs: plan.codecs, codecName: plan.codecName,
                                         width: plan.displayWidth, height: plan.displayHeight, videoRange: plan.videoRange,
                                         framesPerSecond: plan.framesPerSecond, channels: 0, sampleRate: 0)
            }
        }
        guard let plan = video else { return }
        guard acceptsFrames else { refusedFrames += 1; return }
        let ticks = plan.time(ticks: frame.blockTimestamp, laceIndex: frame.laceIndex)
        let frameSeconds = Double(plan.nominalFrameTicks) / Double(plan.timescale)
        add(frame.data, isKeyframe: frame.isKeyframe, time: Double(ticks) / Double(plan.timescale), ticks: ticks,
            jumpTolerance: 4 * frameSeconds, mustStartOnKeyframe: true)
    }

    private func takeAudio(_ frame: MatroskaFrame, track: MatroskaTrack) {
        if trackChanged || audio == nil {
            guard case .success(let plan) = AudioPlan.make(track: track, firstFrame: frame.data,
                                                           firstTicks: frame.blockTimestamp,
                                                           timestampScale: timestampScale, offsetNanoseconds: 0) else { return }
            trackChanged = false
            breakRun()
            if let audio {
                acceptsFrames = plan.sampleEntry == audio.sampleEntry
            } else {
                audio = plan
                initSegment = Data(FragmentWriter.initSegment(
                    handler: .audio, timescale: UInt32(plan.sampleRate),
                    language: LanguageCodes.iso6392T(fromBCP47: track.bcp47Language), sampleEntry: plan.sampleEntry))
                format = LiveTrackFormat(isVideo: false, codecs: plan.codecs, codecName: plan.codecName, width: 0,
                                         height: 0, videoRange: "SDR", framesPerSecond: nil, channels: plan.channels,
                                         sampleRate: plan.sampleRate)
            }
        }
        guard let plan = audio else { return }
        guard acceptsFrames else { refusedFrames += 1; return }
        let samples = plan.samples(in: frame.data)
        let time = frame.laceIndex == 0 ? plan.frameTime(ticks: frame.blockTimestamp, data: frame.data)
            : (laceBase ?? plan.blockTime(ticks: frame.blockTimestamp))
        laceBase = time + Int64(samples)
        add(frame.data, isKeyframe: true, time: Double(time) / Double(plan.sampleRate), ticks: time,
            jumpTolerance: 0.25, mustStartOnKeyframe: false)
    }

    private func add(_ bytes: [UInt8], isKeyframe: Bool, time: Double, ticks: Int64, jumpTolerance: Double,
                     mustStartOnKeyframe: Bool) {
        if let index = current, let last = runs[index].frames.last {
            // Back past the last frame (a re-fetch) or ahead of the next one
            // (a seek): another run.
            if time <= last.time - jumpTolerance || time > last.time + jumpTolerance + 0.5 { current = nil }
        }
        if current == nil {
            guard !mustStartOnKeyframe || isKeyframe else { return }
            runs.append(Run())
            current = runs.count - 1
        }
        let data = Data(bytes)
        storage.seek(toFileOffset: storageEnd)
        storage.write(data)
        runs[current!].frames.append(Frame(ticks: ticks, isKeyframe: isKeyframe, time: time, offset: storageEnd,
                                           length: data.count))
        storageEnd += UInt64(data.count)
    }

    // MARK: - Coverage

    /// The spans the runs cover, in seconds, merged.
    public var covered: [ClosedRange<Double>] {
        let spans = runs.filter { !$0.frames.isEmpty }.map { $0.start ... $0.end }.sorted { $0.lowerBound < $1.lowerBound }
        var merged: [ClosedRange<Double>] = []
        for span in spans {
            if let last = merged.last, span.lowerBound <= last.upperBound + 0.5 {
                merged[merged.count - 1] = last.lowerBound ... max(last.upperBound, span.upperBound)
            } else {
                merged.append(span)
            }
        }
        return merged
    }

    /// Where the run being added to starts and how far it has reached (nil
    /// after a jump, until the next frame).
    public var currentRun: ClosedRange<Double>? { current.map { runs[$0].start ... runs[$0].end } }

    // MARK: - Slots

    /// Slot `k`'s media segment, or nil while no run covers it. `end` is the
    /// video's length: the last slot runs to it, and a run within a second
    /// of it counts as reaching it.
    public func segment(slot k: Int, end: Double) throws -> Data? {
        let start = Double(k) * slotSeconds
        let stop = min(end, start + slotSeconds)
        let isLast = start + slotSeconds >= end - 0.001
        let fragment = video != nil ? try videoFragment(start: start, stop: stop, isLast: isLast, end: end)
            : try audioFragment(start: start, stop: stop, isLast: isLast, end: end)
        guard let fragment else { return nil }
        return FragmentWriter.mediaSegment(sequenceNumber: UInt32(k + 1),
                                           runs: [TrackRun(trackID: 1, fragment: fragment, compositionOffsets: video != nil)])
    }

    private func bytes(_ frame: Frame) throws -> [UInt8] {
        storage.seek(toFileOffset: frame.offset)
        let data = storage.readData(ofLength: frame.length)
        guard data.count == frame.length else { throw RemuxError.malformed("live frame store came up short") }
        return [UInt8](data)
    }

    private func videoFragment(start: Double, stop: Double, isLast: Bool, end: Double) throws -> Fragment? {
        guard let plan = video else { return nil }
        let half = Double(plan.nominalFrameTicks) / Double(plan.timescale) / 2
        // A run from at or before the slot's start (or the video's first
        // keyframe) to a keyframe at or past its end, or to the video's end.
        for run in runs {
            let frames = run.frames
            guard let first = frames.first, first.time <= start + half || (start == 0 && first.time < 1) else { continue }
            guard let a = frames.firstIndex(where: { $0.isKeyframe && $0.time >= start - half }) else {
                // The end, past the last keyframe: a slot with no samples.
                guard isLast, run.end >= end - 1, let last = frames.last else { continue }
                return Fragment(baseDecodeTime: UInt64(max(0, last.ticks + plan.nominalFrameTicks)), samples: [])
            }
            let b = frames[a...].firstIndex { $0.isKeyframe && $0.time >= stop - half }
            if b == nil, run.end < end - 1 { continue } // the last GOP runs to the end
            if frames[a].time >= stop - half {
                // No keyframe of its own: a slot with no samples.
                return Fragment(baseDecodeTime: UInt64(max(0, frames[a].ticks)), samples: [])
            }
            return try fragment(of: Array(frames[a ..< (b ?? frames.endIndex)]), plan: plan, next: b.map { frames[$0].ticks })
        }
        return nil
    }

    private func fragment(of frames: [Frame], plan: VideoPlan, next: Int64?) throws -> Fragment {
        let presentation = frames.map(\.ticks)
        var decode = presentation.sorted()
        for i in 1 ..< max(1, decode.count) where decode[i] <= decode[i - 1] { decode[i] = decode[i - 1] + 1 }
        var samples: [FragmentSample] = []
        samples.reserveCapacity(frames.count)
        for (i, frame) in frames.enumerated() {
            var duration: Int64
            if i + 1 < decode.count {
                duration = decode[i + 1] - decode[i]
            } else if let next {
                let gap = next - decode[i]
                duration = gap > 0 && gap <= 4 * plan.nominalFrameTicks ? gap : plan.nominalFrameTicks
            } else {
                duration = plan.nominalFrameTicks
            }
            samples.append(FragmentSample(duration: UInt32(clamping: max(1, duration)),
                                          compositionOffset: Int32(clamping: presentation[i] - decode[i]),
                                          isSync: frame.isKeyframe, data: plan.sampleData(try bytes(frame))))
        }
        return Fragment(baseDecodeTime: UInt64(max(0, decode.first ?? 0)), samples: samples)
    }

    private func audioFragment(start: Double, stop: Double, isLast: Bool, end: Double) throws -> Fragment? {
        guard let plan = audio else { return nil }
        let rate = Double(plan.sampleRate)
        let grid = Int64(plan.gridSamples ?? 1024)
        let frameSeconds = Double(grid) / rate
        let lower = Int64((start * rate).rounded())
        let upper = Int64((stop * rate).rounded())
        let tolerance = max(grid, Int64(plan.sampleRate / 100))
        for run in runs {
            let frames = run.frames
            guard let first = frames.first, first.time <= start + frameSeconds || (start == 0 && first.time < 1) else { continue }
            guard run.end >= stop - frameSeconds || isLast && run.end >= end - 1 else { continue }
            // The slot's frames: timed in it, by half a frame either way.
            guard let a = frames.firstIndex(where: { $0.ticks >= lower - grid / 2 }) else { continue }
            let b = frames[a...].firstIndex { $0.ticks >= upper - grid / 2 } ?? frames.endIndex
            guard a < b else {
                return Fragment(baseDecodeTime: UInt64(max(0, lower)), samples: [
                    FragmentSample(duration: UInt32(clamping: max(1, upper - lower)), isSync: true, data: plan.placeholder),
                ])
            }
            var samples: [FragmentSample] = []
            var base = frames[a].ticks
            if frames[a].ticks - lower > tolerance {
                samples.append(FragmentSample(duration: UInt32(clamping: frames[a].ticks - lower), isSync: true,
                                              data: plan.placeholder))
                base = lower
            }
            for i in a ..< b {
                let data = try bytes(frames[i])
                var duration = Int64(plan.samples(in: data))
                // On to the next frame where there's a gap, or for the
                // slot's last frame, on to where the next slot's first one is.
                let reach = i + 1 < frames.count ? frames[i + 1].ticks : (isLast ? frames[i].ticks + duration : upper)
                let gap = reach - (frames[i].ticks + duration)
                if gap > tolerance || (i + 1 == b && !isLast && gap > 0) { duration += gap }
                samples.append(FragmentSample(duration: UInt32(clamping: max(1, duration)), isSync: true, data: data))
            }
            if base < 0, !samples.isEmpty {
                // Before 0 (Opus's pre-skip on a first frame at 0): the
                // first sample is cut short instead, as tfdt is unsigned.
                samples[0].duration = UInt32(clamping: max(1, Int64(samples[0].duration) + base))
                base = 0
            }
            return Fragment(baseDecodeTime: UInt64(base), samples: samples)
        }
        return nil
    }
}
