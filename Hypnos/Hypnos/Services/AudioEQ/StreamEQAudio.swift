import AVFoundation
import Foundation
import GeneratedCaptions
import RAVEMedia

/// The audio of an HLS item for the equalizer's stream path (`EQStreamPlayback`): no tap reaches
/// HLS, so the stream's audio is read and decoded here, the way AI captions read it, and played
/// through the curve in the player's place. A device remux's own fragments, else the playlist's
/// segments (`HLSCaptionAudio`: fMP4, MPEG-TS and packed audio, timed as the container times them,
/// one decoder across segments).
enum StreamEQAudio {
    @MainActor static func reader(item: AVPlayerItem, start: Double) async throws -> EQStreamReader? {
        do {
            guard let source = try await source(item: item, start: start) else { return nil }
            return {
                do { return try await source.next().map { EQStreamChunk(buffer: $0.buffer, time: $0.time) } }
                catch let failure as HLSCaptionAudio.Failure { throw Unreadable(failure) }
            }
        } catch let failure as HLSCaptionAudio.Failure {
            throw Unreadable(failure)
        }
    }

    /// The reader's refusals, worded for the equalizer rather than AI captions.
    struct Unreadable: LocalizedError {
        let failure: HLSCaptionAudio.Failure
        init(_ failure: HLSCaptionAudio.Failure) { self.failure = failure }
        var errorDescription: String? {
            switch failure {
            case .protected: String(localized: "this stream is protected.", comment: "Why the equalizer can't shape a stream, completing 'The equalizer couldn't shape this sound: …'")
            case .noSegments: String(localized: "this stream has no audio to read.", comment: "Why the equalizer can't shape a stream, completing 'The equalizer couldn't shape this sound: …'")
            case .unsupportedContainer: String(localized: "this stream's audio format can't be read.", comment: "Why the equalizer can't shape a stream, completing 'The equalizer couldn't shape this sound: …'")
            }
        }
    }

    @MainActor private static func source(item: AVPlayerItem, start: Double) async throws -> RAVECaptionAudioSource? {
        if let remux = try await MatroskaCaptionAudio.source(item: item, start: start) {
            return remux
        }
        if let playlist = try await playlistURL(of: item) {
            return try await StreamCaptionAudio.source(item: item, playlist: playlist, start: start)
        }
        return try await assetReaderSource(item: item, start: start)
    }

    /// Reads decoded 48 kHz Float32 audio from a file-backed or progressive `AVAsset`
    /// in ~1 s lookahead chunks so ML Stable Audio can separate speech ahead of playback.
    @MainActor private static func assetReaderSource(item: AVPlayerItem, start: Double) async throws -> RAVECaptionAudioSource? {
        let asset = item.asset
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return nil }

        // Prefer the currently selected audible track when the asset has a selection group.
        var chosenTrack = tracks[0]
        if let group = try? await asset.loadMediaSelectionGroup(for: .audible),
           let selected = item.currentMediaSelection.selectedMediaOption(in: group),
           let match = group.options.firstIndex(of: selected),
           match < tracks.count {
            chosenTrack = tracks[match]
        }

        let reader = try AVAssetReader(asset: asset)
        if start > 0 {
            reader.timeRange = CMTimeRange(
                start: CMTime(seconds: start, preferredTimescale: 48_000),
                duration: .positiveInfinity
            )
        }
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: true,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let output = AVAssetReaderTrackOutput(track: chosenTrack, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }

        return AssetReaderChunkStream(reader: reader, output: output).asCaptionAudioSource()
    }

    /// The item's playlist. Most HLS URLs say so (`.m3u8`); Jellyfin's `universal` audio URL
    /// redirects to one, which is then the base its segments are relative to.
    @MainActor private static func playlistURL(of item: AVPlayerItem) async throws -> URL? {
        guard let url = (item.asset as? AVURLAsset)?.url else { return nil }
        if url.pathExtension.lowercased() == "m3u8" { return url }
        guard url.scheme == "http" || url.scheme == "https" else { return nil }
        var request = MediaAuthorization.shared.request(for: url)
        request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard data.starts(with: Array("#EXTM3U".utf8)) else { return nil }
        return response.url ?? url
    }
}

/// Accumulates `AVAssetReaderTrackOutput` sample buffers into ~1.0 s (48,000 frame)
/// `AVAudioPCMBuffer` chunks (fewer, larger hand-offs to the EQ stream's reader; the
/// speech separator itself takes chunks of any size as one stream).
private nonisolated final class AssetReaderChunkStream: @unchecked Sendable {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private var format: AVAudioFormat?
    private var pendingSamples: [[Float]] = []
    private var pendingStartTime: Double?
    private var finished = false
    private let targetFrames = 48_000

    init(reader: AVAssetReader, output: AVAssetReaderTrackOutput) {
        self.reader = reader
        self.output = output
    }

    deinit {
        if reader.status == .reading { reader.cancelReading() }
    }

    func asCaptionAudioSource() -> RAVECaptionAudioSource {
        RAVECaptionAudioSource { [self] in
            try nextChunk()
        }
    }

    private func nextChunk() throws -> RAVECaptionAudioChunk? {
        while !finished {
            let bufferedFrames = pendingSamples.first?.count ?? 0
            if bufferedFrames >= targetFrames {
                return drainChunk(frames: targetFrames)
            }
            guard let sampleBuffer = output.copyNextSampleBuffer() else {
                finished = true
                if reader.status == .failed, let err = reader.error { throw err }
                let remaining = pendingSamples.first?.count ?? 0
                return remaining > 0 ? drainChunk(frames: remaining) : nil
            }
            append(sampleBuffer)
        }
        return nil
    }

    private func append(_ sampleBuffer: CMSampleBuffer) {
        let count = CMSampleBufferGetNumSamples(sampleBuffer)
        guard count > 0,
              let desc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc) else { return }
        let chCount = Int(asbd.pointee.mChannelsPerFrame)
        guard chCount > 0 else { return }
        if format == nil {
            format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: asbd.pointee.mSampleRate,
                channels: AVAudioChannelCount(chCount),
                interleaved: false
            )
            pendingSamples = Array(repeating: [], count: chCount)
        }
        if pendingStartTime == nil {
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            if pts.isValid && pts.isNumeric {
                pendingStartTime = pts.seconds
            }
        }
        var bufferListSizeNeeded = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &bufferListSizeNeeded,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        let rawList = UnsafeMutableRawPointer.allocate(
            byteCount: max(bufferListSizeNeeded, MemoryLayout<AudioBufferList>.size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawList.deallocate() }
        let ablPtr = rawList.assumingMemoryBound(to: AudioBufferList.self)
        var blockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: ablPtr,
            bufferListSize: bufferListSizeNeeded,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
        for c in 0 ..< min(chCount, buffers.count) {
            guard let ptr = buffers[c].mData?.assumingMemoryBound(to: Float.self) else { continue }
            let frames = Int(buffers[c].mDataByteSize) / MemoryLayout<Float>.size
            pendingSamples[c].append(contentsOf: UnsafeBufferPointer(start: ptr, count: frames))
        }
    }

    private func drainChunk(frames: Int) -> RAVECaptionAudioChunk? {
        guard let format, frames > 0, let time = pendingStartTime else { return nil }
        guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let dst = pcm.floatChannelData else { return nil }
        pcm.frameLength = AVAudioFrameCount(frames)
        for c in 0 ..< pendingSamples.count {
            pendingSamples[c].withUnsafeBufferPointer { src in
                dst[c].update(from: src.baseAddress!, count: frames)
            }
            pendingSamples[c].removeFirst(frames)
        }
        pendingStartTime = time + Double(frames) / format.sampleRate
        return RAVECaptionAudioChunk(buffer: pcm, time: time)
    }
}
