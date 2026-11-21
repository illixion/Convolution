import AVFoundation
import Foundation
import Testing
import VideoToolbox
@testable import MatroskaRemux

/// A WebM stream fed as a MediaSource gets it: one track per stream, in
/// pieces of any size, served as fixed slots (`MatroskaLiveTrack`).
struct LiveTrackTests {
    init() {
        VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9)
    }

    /// One track of a fixture as its own stream, clusters at each keyframe
    /// (video) and no Cues, the way YouTube's page appends it.
    static func stream(_ name: String, kind: MatroskaTrack.Kind, keeping: ((Int64) -> Bool)? = nil) async throws -> Data {
        var writer = try await MatroskaTestWriter.load(try Fixtures.data(name))
        let track = try #require(writer.tracks.first { $0.kind == kind })
        writer.tracks = [track]
        writer.frames = writer.frames.filter { $0.track == track.number && (keeping?($0.timestamp) ?? true) }
        writer.writesCues = false
        return writer.write()
    }

    static func makeTrack(slotSeconds: Double = 1) throws -> MatroskaLiveTrack {
        try MatroskaLiveTrack(slotSeconds: slotSeconds,
                              storage: FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString)"))
    }

    static func feed(_ data: Data, to track: MatroskaLiveTrack, piece: Int) async throws {
        var offset = 0
        while offset < data.count {
            let end = min(data.count, offset + piece)
            try await track.append(data.subdata(in: offset ..< end))
            offset = end
        }
    }

    static func slots(_ track: MatroskaLiveTrack, end: Double) async throws -> [Data?] {
        let count = Int((end / track.slotSeconds).rounded(.up))
        var out: [Data?] = []
        for k in 0 ..< count { out.append(try await track.segment(slot: k, end: end)) }
        return out
    }

    /// The init segment and the media segments as one fMP4 file.
    static func file(_ track: MatroskaLiveTrack, _ segments: [Data], name: String) async throws -> URL {
        var data = try #require(await track.initSegment)
        for segment in segments { data.append(segment) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("live-\(name)-\(UUID().uuidString).mp4")
        try data.write(to: url)
        return url
    }

    static func decodedFrames(_ url: URL) async throws -> Int {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        reader.add(output)
        #expect(reader.startReading())
        var count = 0
        while let buffer = output.copyNextSampleBuffer() { if CMSampleBufferGetImageBuffer(buffer) != nil { count += 1 } }
        #expect(reader.status == .completed, "\(reader.error.map { "\($0)" } ?? "")")
        return count
    }

    /// (base decode time, summed durations, sample count) of a media
    /// segment's one run.
    static func span(_ data: Data) throws -> (base: UInt64, end: UInt64, samples: Int) {
        let run = try #require(try MP4Read.segment(data).runs(track: 1).first)
        return (run.baseDecodeTime, run.endDecodeTime, run.samples.count)
    }

    static let fixtureEnd = 5.0

    @Test(arguments: [997, 65536, 1 << 24])
    func videoInPiecesDecodesEveryFrameOnce(_ piece: Int) async throws {
        let data = try await Self.stream("vp9-opus.webm", kind: .video)
        let expected = try #require(try Fixtures.expected("vp9-opus.webm").first { $0.type == "video" }?.packets)
        let track = try Self.makeTrack()
        try await Self.feed(data, to: track, piece: piece)
        let format = try #require(await track.format)
        #expect(format.isVideo && format.codecs.hasPrefix("vp09"))
        let end = try #require(await track.covered.last?.upperBound) + 0.05
        let slots = try await Self.slots(track, end: end)
        let segments = slots.compactMap { $0 }
        #expect(segments.count == slots.count, "every slot is covered")
        // The slots tile the frames: each starts where the last ended.
        var reach: UInt64?
        for segment in segments {
            let span = try Self.span(segment)
            guard span.samples > 0 else { continue }
            if let reach { #expect(span.base == reach) }
            reach = span.end
        }
        let url = try await Self.file(track, segments, name: "video")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try await Self.decodedFrames(url) == expected)
    }

    @Test func audioSlotsCoverTheirTime() async throws {
        let data = try await Self.stream("vp9-opus.webm", kind: .audio)
        let track = try Self.makeTrack()
        try await Self.feed(data, to: track, piece: 3001)
        let format = try #require(await track.format)
        #expect(!format.isVideo && format.codecs == "Opus" && format.sampleRate == 48000)
        let end = try #require(await track.covered.last?.upperBound) + 0.02
        let segments = try await Self.slots(track, end: end).compactMap { $0 }
        #expect(segments.count >= 4)
        var reach: UInt64?
        for (k, segment) in segments.enumerated() {
            let span = try Self.span(segment)
            if let reach { #expect(span.base == reach, "slot \(k) starts where \(k - 1) ended") }
            reach = span.end
        }
    }

    /// A slot the stream hasn't reached is nil; once a later run (the page
    /// seeked there) brings it, it plays, without splicing the runs.
    @Test func aSlotWaitsForItsFrames() async throws {
        let track = try Self.makeTrack()
        try await Self.feed(try await Self.stream("vp9-opus.webm", kind: .video, keeping: { $0 < 2000 }), to: track, piece: 65536)
        #expect(try await track.segment(slot: 0, end: Self.fixtureEnd) != nil)
        #expect(try await track.segment(slot: 3, end: Self.fixtureEnd) == nil)
        await track.breakRun()
        try await Self.feed(try await Self.stream("vp9-opus.webm", kind: .video, keeping: { $0 >= 2900 }), to: track, piece: 65536)
        #expect(await track.covered.count == 2)
        let three = try #require(try await track.segment(slot: 3, end: Self.fixtureEnd))
        #expect(try Self.span(three).samples > 0)
    }

    /// The page appending what it already did (a quality change, a retry)
    /// starts another run over the same time; the slot comes out the same.
    @Test func aRepeatIsAnotherRunOfTheSameFrames() async throws {
        let data = try await Self.stream("vp9-opus.webm", kind: .video)
        let track = try Self.makeTrack()
        try await Self.feed(data, to: track, piece: 65536)
        let once = try #require(try await track.segment(slot: 1, end: Self.fixtureEnd))
        try await Self.feed(data, to: track, piece: 65536)
        #expect(await track.covered.count == 1)
        #expect(try await track.segment(slot: 1, end: Self.fixtureEnd) == once)
    }
}

/// A real capture: `LIVETRACK_FILES=<video stream>,<audio stream>` (bytes as
/// a page appended them) and `LIVETRACK_OUT=<folder>` writes an HLS of them
/// there and decodes every video frame.
struct LiveTrackCaptureTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LIVETRACK_FILES"] != nil))
    func captureBecomesHLS() async throws {
        VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9)
        let env = ProcessInfo.processInfo.environment
        let files = env["LIVETRACK_FILES"]!.split(separator: ",").map { URL(fileURLWithPath: String($0)) }
        let out = URL(fileURLWithPath: env["LIVETRACK_OUT"] ?? NSTemporaryDirectory()).appendingPathComponent("live-hls")
        try? FileManager.default.removeItem(at: out)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        for file in files {
            let track = try LiveTrackTests.makeTrack(slotSeconds: 10)
            let started = Date()
            try await LiveTrackTests.feed(try Data(contentsOf: file), to: track, piece: 1 << 20)
            let format = try #require(await track.format)
            let name = format.isVideo ? "video" : "audio"
            let end = 50.0 // inside what both captured streams reach
            let slots = try await LiveTrackTests.slots(track, end: end)
            print("\(name): \(format.codecName) \(format.codecs) \(format.width)x\(format.height) \(format.framesPerSecond ?? 0) fps, covered \(await track.covered), \(slots.compactMap { $0 }.count) of \(slots.count) slots, \(String(format: "%.2f", Date().timeIntervalSince(started))) s")
            try #require(await track.initSegment).write(to: out.appendingPathComponent("\(name)-init.mp4"))
            var playlist = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:10\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-MAP:URI=\"\(name)-init.mp4\"\n"
            for (k, slot) in slots.enumerated() {
                let segment = try #require(slot)
                try segment.write(to: out.appendingPathComponent("\(name)-\(k).m4s"))
                playlist += String(format: "#EXTINF:%.5f,\n", min(10, end - Double(k) * 10)) + "\(name)-\(k).m4s\n"
            }
            playlist += "#EXT-X-ENDLIST\n"
            try playlist.write(to: out.appendingPathComponent("\(name).m3u8"), atomically: true, encoding: .utf8)
            if format.isVideo {
                let url = try await LiveTrackTests.file(track, slots.compactMap { $0 }, name: "capture")
                print("video frames decoded: \(try await LiveTrackTests.decodedFrames(url))")
                try? FileManager.default.removeItem(at: url)
            }
        }
        print("HLS in \(out.path)")
    }
}
