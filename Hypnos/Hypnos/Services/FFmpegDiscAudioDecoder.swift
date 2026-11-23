/*
 Hypnos - a Blu-ray disc's DTS, decoded on the device, sideload edition only

 Most 3D Blu-rays carry only DTS-HD MA, which Apple can't decode, so a disc
 without object audio from the plugin played silent (device, 2026-11-23).
 Vergence's `PlaylistAudioReader` hands this decoder each whole DTS-HD frame
 (the core packet and the extension substream after it) and FFmpeg's dca
 (`FFmpegDecoders`) decodes the lossless (XLL) or high-resolution stream with
 every channel it carries: 7.1, heights and wides come out as their own
 planes (`speakers`), never folded into 5.1, and never the lossy core alone.

 FFmpeg's decoder here keeps every sample it has decoded and its parser holds
 each frame until the next one starts, so the decoder is replaced every few
 seconds, primed with the frames just before (a DTS filterbank needs ~80 ms
 to settle; the remux learned that, `MatroskaRemux`'s AudioTranscode), and
 output is tracked by its place in the stream: what a new decoder gives
 again for the priming frames is dropped, and the parser's lag is reported
 as `latency` so the reader places the samples where they belong.

 A lossless stream at 96 or 192 kHz is brought to the player's 48 kHz by a
 windowed-sinc decimator over the decoder's kept output (the priming covers
 its start), so it plays whole rather than falling back to the core.

 Compiled only with HYPNOS_FFMPEG: an App Store build never decodes DTS
 (CLAUDE.md). Without the flag, or without the framework in the build,
 `DiscAudioSource` offers no DTS track.
 */

import Foundation
import VergenceApple

#if HYPNOS_FFMPEG

import FFmpegDecoders

final class FFmpegDiscAudioDecoder: AudioFrameDecoder {
    /// A maker of decoders, or nil when this build has no FFmpeg framework.
    static var available: Bool { FFmpegAudioDecoder.isAvailable }

    /// Frames a decoder takes before it is replaced (~4.3 s of 512-sample frames).
    private static let framesPerDecoder = 400
    /// Frames fed again to a new decoder before the next one (~0.25 s).
    private static let primingFrames = 24
    private static let outputRate = 48_000

    private var decoder: FFmpegAudioDecoder?
    private var framesInDecoder = 0
    /// The stream position (48 kHz samples) of this decoder's first output.
    private var decoderOrigin = 0
    /// 48 kHz samples of this decoder's output already taken.
    private var decoderRead = 0
    /// The last frames fed, for priming the next decoder.
    private var recent: [(bytes: [UInt8], samples: Int)] = []
    /// Stream position at the end of what has been fed.
    private var fed = 0
    /// Decoded samples not yet returned: stream positions
    /// `decoded - pending[0].count ..< decoded`, one plane per speaker.
    private var pending: [[Float]] = []
    /// Stream position after the last decoded sample.
    private var decoded = 0
    /// Stream position of the next sample to return; nil before the first frame.
    private var returned: Int?
    private var measuredLatency: Int?
    /// For each of the decoder's channels, its plane in `speakers`; fixed by
    /// the first output and kept across seeks (one track, one layout).
    private var routing: [Int?] = []
    private(set) var speakers: [DiscSpeaker] = []
    private var decimator: Decimator?

    var latency: Int { measuredLatency ?? 0 }

    func reset() {
        decoder = nil
        framesInDecoder = 0
        recent = []
        fed = 0
        decoded = 0
        returned = nil
        measuredLatency = nil
        pending = speakers.map { _ in [] }
    }

    func decode(_ frame: Data) -> [[Float]]? {
        guard let header = DTSCoreFrameHeader(frame) else { return nil }
        let bytes = [UInt8](frame)
        if decoder == nil || framesInDecoder >= Self.framesPerDecoder {
            guard let fresh = FFmpegAudioDecoder(codec: .dts) else { return nil }
            decoder = fresh
            decoderOrigin = fed - recent.reduce(0) { $0 + $1.samples }
            decoderRead = 0
            framesInDecoder = recent.count
            for primer in recent { fresh.feed(primer.bytes) }
        }
        guard let decoder else { return nil }
        decoder.feed(bytes)
        framesInDecoder += 1
        fed += header.sampleCount
        recent.append((bytes, header.sampleCount))
        if recent.count > Self.primingFrames { recent.removeFirst(recent.count - Self.primingFrames) }
        guard takeOutput(of: decoder) else { return nil }
        guard !speakers.isEmpty else {
            // Nothing out of the decoder yet: silence of no layout; the reader
            // learns the layout from a later frame.
            return nil
        }
        let count = header.sampleCount
        if measuredLatency == nil {
            // What the decoder trails its input by, measured once per run.
            measuredLatency = max(0, fed - decoded)
            returned = fed - count - (measuredLatency ?? 0)
        }
        // The samples this frame stands for, `latency` before it; silence
        // where the decoder gave nothing.
        let start = returned ?? 0
        let pendingStart = decoded - pending[0].count
        var out = [[Float]](repeating: [Float](repeating: 0, count: count), count: speakers.count)
        let from = max(start, pendingStart), to = min(start + count, decoded)
        if to > from {
            for plane in speakers.indices {
                out[plane].replaceSubrange((from - start) ..< (to - start),
                                           with: pending[plane][(from - pendingStart) ..< (to - pendingStart)])
            }
        }
        let used = min(pending[0].count, max(0, start + count - pendingStart))
        for plane in speakers.indices { pending[plane].removeFirst(used) }
        returned = start + count
        return out
    }

    /// Moves what the decoder has produced since the last call into
    /// `pending`, at 48 kHz, dropping what was already passed on. False when
    /// the stream can't be played (a rate that isn't 48 kHz times 1, 2 or 4).
    private func takeOutput(of decoder: FFmpegAudioDecoder) -> Bool {
        let rate = decoder.sampleRate
        guard rate != 0 else { return true }
        guard rate % Self.outputRate == 0, [1, 2, 4].contains(rate / Self.outputRate) else { return false }
        if speakers.isEmpty { learnLayout(decoder.channels) }
        let factor = rate / Self.outputRate
        if factor > 1, decimator?.factor != factor { decimator = Decimator(factor: factor) }
        let stride = decoder.channelCount
        let total = decoder.frameCount
        // The 48 kHz outputs whose inputs are all decoded.
        let available = factor == 1 ? total : max(0, (total - (decimator?.halfWidth ?? 0) - 1) / factor + 1)
        guard available > decoderRead else { return true }
        let planeCount = speakers.count
        decoder.withSamples { samples in
            for index in decoderRead ..< available {
                let position = decoderOrigin + index
                // A new decoder's priming frames were passed on already.
                guard position >= decoded else { continue }
                var frame = [Float](repeating: 0, count: planeCount)
                for channel in 0 ..< min(stride, routing.count) {
                    guard let plane = routing[channel] else { continue }
                    let value = factor == 1
                        ? Float(samples[index * stride + channel])
                        : decimator!.sample(samples, stride: stride, channel: channel, at: index, count: total)
                    frame[plane] += value / 8_388_608
                }
                for plane in 0 ..< planeCount { pending[plane].append(frame[plane]) }
                decoded = position + 1
            }
        }
        decoderRead = available
        return true
    }

    /// One plane per channel the stream has, in its order; a channel FFmpeg
    /// names with an id this app doesn't know shares the front centre's plane
    /// rather than being lost.
    private func learnLayout(_ channels: [FFmpegChannel?]) {
        var layout: [DiscSpeaker] = []
        routing = channels.map { channel in
            let speaker = channel.flatMap(Self.speaker) ?? .center
            if let existing = layout.firstIndex(of: speaker) { return existing }
            layout.append(speaker)
            return layout.count - 1
        }
        speakers = layout
        pending = layout.map { _ in [] }
    }

    private static func speaker(_ channel: FFmpegChannel) -> DiscSpeaker? {
        switch channel {
        case .frontLeft: .left
        case .frontRight: .right
        case .frontCenter: .center
        case .lowFrequency: .lfe
        case .backLeft: .backLeft
        case .backRight: .backRight
        case .frontLeftOfCenter: .leftOfCenter
        case .frontRightOfCenter: .rightOfCenter
        case .backCenter: .backCenter
        case .sideLeft: .sideLeft
        case .sideRight: .sideRight
        case .topCenter: .topCenter
        case .topFrontLeft: .topFrontLeft
        case .topFrontCenter: .topFrontCenter
        case .topFrontRight: .topFrontRight
        case .topBackLeft: .topBackLeft
        case .topBackCenter: .topBackCenter
        case .topBackRight: .topBackRight
        case .wideLeft: .wideLeft
        case .wideRight: .wideRight
        case .surroundDirectLeft: .sideLeft
        case .surroundDirectRight: .sideRight
        case .lowFrequency2: .lfe2
        case .topSideLeft: .topSideLeft
        case .topSideRight: .topSideRight
        }
    }

    /// A low-pass FIR (Blackman-windowed sinc, cut at 0.45 of the output
    /// rate) taking every `factor`th sample: 96 and 192 kHz to 48 kHz.
    private struct Decimator {
        let factor: Int
        let halfWidth: Int
        let taps: [Float]

        init(factor: Int) {
            self.factor = factor
            let halfWidth = 24 * factor
            self.halfWidth = halfWidth
            let cutoff = 0.45 / Double(factor)
            let n = 2 * halfWidth
            taps = (0 ... n).map { i in
                let x = Double(i - halfWidth)
                let sinc = x == 0 ? 2 * cutoff : sin(2 * .pi * cutoff * x) / (.pi * x)
                let w = 0.42 - 0.5 * cos(2 * .pi * Double(i) / Double(n)) + 0.08 * cos(4 * .pi * Double(i) / Double(n))
                return Float(sinc * w)
            }
        }

        /// Output sample `index` (48 kHz) of `channel`, in the input's units.
        func sample(_ input: UnsafeBufferPointer<Int32>, stride: Int, channel: Int, at index: Int, count: Int) -> Float {
            let centre = index * factor
            var sum: Float = 0
            for (k, tap) in taps.enumerated() {
                let i = min(max(centre + k - halfWidth, 0), count - 1)
                sum += tap * Float(input[i * stride + channel])
            }
            return sum
        }
    }
}

#endif

extension DiscAudioSource {
    /// A DTS decoder for the disc reader: FFmpeg's in the sideload edition,
    /// none otherwise (a DTS-only disc plays without sound there).
    static func makeDTSDecoder() -> (any AudioFrameDecoder)? {
        #if HYPNOS_FFMPEG
        FFmpegDiscAudioDecoder.available ? FFmpegDiscAudioDecoder() : nil
        #else
        nil
        #endif
    }

    static var decodesDTS: Bool {
        #if HYPNOS_FFMPEG
        FFmpegDiscAudioDecoder.available
        #else
        false
        #endif
    }
}
