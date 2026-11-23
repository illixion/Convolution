/*
 Hypnos - a Blu-ray disc's DTS, decoded on the device, sideload edition only

 Most 3D Blu-rays carry only DTS-HD MA, which Apple can't decode, so a disc
 without object audio from the plugin played silent (device, 2026-11-23).
 Vergence's `PlaylistAudioReader` finds a DTS frame's 48 kHz core and hands
 it to this decoder, FFmpeg's dca (`FFmpegDecoders`), which gives up to 5.1.

 FFmpeg's decoder here keeps every sample it has decoded and its parser holds
 each frame until the next one starts, so the decoder is replaced every few
 seconds, primed with the frames just before (a DTS filterbank needs ~80 ms
 to settle; the remux learned that, `MatroskaRemux`'s AudioTranscode), and
 output is tracked by its place in the stream: what a new decoder gives
 again for the priming frames is dropped, and the parser's lag is reported
 as `latency` so the reader places the samples where they belong.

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

    private var decoder: FFmpegAudioDecoder?
    private var framesInDecoder = 0
    /// The stream position (in samples) of this decoder's first output.
    private var decoderOrigin = 0
    /// Samples of this decoder's output already taken.
    private var decoderRead = 0
    /// The last frames fed, for priming the next decoder.
    private var recent: [(bytes: [UInt8], samples: Int)] = []
    /// Stream position at the end of what has been fed.
    private var fed = 0
    /// Decoded samples not yet returned: stream positions
    /// `decoded - pending[0].count ..< decoded`.
    private var pending = [[Float]](repeating: [], count: audioOutputChannels)
    /// Stream position after the last decoded sample.
    private var decoded = 0
    /// Stream position of the next sample to return; nil before the first frame.
    private var returned: Int?
    private var measuredLatency: Int?

    var latency: Int { measuredLatency ?? 0 }

    func reset() {
        decoder = nil
        framesInDecoder = 0
        recent = []
        fed = 0
        decoded = 0
        returned = nil
        measuredLatency = nil
        pending = [[Float]](repeating: [], count: audioOutputChannels)
    }

    func decode(_ frame: Data) -> [[Float]]? {
        guard let header = DTSCoreFrameHeader(frame) else { return nil }
        let bytes = [UInt8](frame.prefix(header.byteCount))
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
        guard decoder.sampleRate == 0 || decoder.sampleRate == 48_000 else { return nil }
        takeOutput(of: decoder)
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
        var out = [[Float]](repeating: [Float](repeating: 0, count: count), count: audioOutputChannels)
        let from = max(start, pendingStart), to = min(start + count, decoded)
        if to > from {
            for channel in 0 ..< audioOutputChannels {
                out[channel].replaceSubrange((from - start) ..< (to - start),
                                             with: pending[channel][(from - pendingStart) ..< (to - pendingStart)])
            }
        }
        let used = min(pending[0].count, max(0, start + count - pendingStart))
        for channel in 0 ..< audioOutputChannels { pending[channel].removeFirst(used) }
        returned = start + count
        return out
    }

    /// Moves what the decoder has produced since the last call into
    /// `pending`, as L R C LFE Ls Rs, dropping what was already passed on.
    private func takeOutput(of decoder: FFmpegAudioDecoder) {
        let total = decoder.frameCount
        guard total > decoderRead else { return }
        let channels = decoder.channels
        let stride = decoder.channelCount
        decoder.withSamples { samples in
            for index in decoderRead ..< total {
                let position = decoderOrigin + index
                // A new decoder's priming frames were passed on already.
                guard position >= decoded else { continue }
                var frame = [Float](repeating: 0, count: audioOutputChannels)
                for (k, channel) in channels.enumerated() {
                    let value = Float(samples[index * stride + k]) / 8_388_608
                    switch channel {
                    case .frontLeft: frame[0] += value
                    case .frontRight: frame[1] += value
                    case .frontCenter: frame[2] += value
                    case .lowFrequency: frame[3] += value
                    case .sideLeft, .backLeft: frame[4] += value
                    case .sideRight, .backRight: frame[5] += value
                    case .backCenter:
                        frame[4] += value * 0.7071
                        frame[5] += value * 0.7071
                    default: break
                    }
                }
                for channel in 0 ..< audioOutputChannels { pending[channel].append(frame[channel]) }
                decoded = position + 1
            }
        }
        decoderRead = total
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
