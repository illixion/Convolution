/*
 MatroskaRemux - which tracks go into the HLS, and how each is timed

 The first enabled video track is the variant's video; it has to be a codec
 MP4 carries (H.264, HEVC, VP9, AV1), or one the caller can decode (VP8:
 `VideoTranscode.swift`, re-encoded to HEVC or H.264), or the file is
 declined. Every audio track whose codec MP4 carries becomes an audio
 rendition; so does one the caller can decode (DTS, TrueHD, Vorbis:
 `AudioTranscode.swift`), as ALAC. The others (PCM, those three without a
 decoder, anything encrypted or compressed) are dropped, and a file whose
 audio is all dropped is declined, since playing it silent would be worse
 than the caller's fallback.

 Timing. Matroska block timestamps are presentation times, in ticks of the
 file's TimestampScale (a millisecond, usually). Both renditions keep the
 file's own timeline (tick 0 is time 0 in every rendition), so audio and
 video stay in sync however each is cut.

 - Video: constant-rate video (a DefaultDuration that is a whole number of
   1/120000 s, which covers 23.976 through 60 fps) is timed at 120 kHz and
   its millisecond-rounded timestamps snapped back onto the frame grid, so
   frames are evenly paced; anything else is converted at 90 kHz as it is.
 - Audio: the timescale is the sample rate. A block's time is snapped to the
   grid of the codec's frame length counted from the track's first frame,
   and the frames of a lace follow on from it by their own lengths.
 */

import Foundation

struct VideoPlan: Sendable {
    let track: MatroskaTrack
    let sampleEntry: [UInt8]
    let codecs: String
    let supplementalCodecs: String?
    /// HLS VIDEO-RANGE: SDR, PQ or HLG.
    let videoRange: String
    let codecName: String
    /// The picture size players show (display size for anamorphic video).
    let displayWidth: Int
    let displayHeight: Int
    let framesPerSecond: Double?
    let timescale: UInt32
    /// Ticks per frame at `timescale`, when the video is snapped to a grid.
    let gridTicks: Int64?
    /// The first keyframe's time, the grid's origin.
    let originNanoseconds: Int64
    let timestampScale: Int64
    let offsetNanoseconds: Int64
    /// The track's Dolby Vision configuration, whether or not the remux
    /// carries it (profile 7's enhancement layer can't play, its base layer
    /// can): what the source is, for a player saying what it shows.
    var dolbyVisionProfile: Int? = nil
    var dolbyVisionCompatibility: Int? = nil
    /// The profile the output carries: the source's 5 or 8, 8 for a
    /// converted profile 7, nil when the Dolby Vision is left out.
    var dolbyVisionPlayedProfile: Int? = nil
    /// The source's enhancement layer, when known (a converted profile 7's
    /// first RPU says).
    var dolbyVisionEnhancementLayer: DolbyVisionEnhancementLayer? = nil
    /// Set while a profile 7 track is converted to 8.1: what every sample
    /// goes through.
    var dolbyVisionRewrite: DolbyVisionRewrite? = nil
    /// Set for a track decoded and re-encoded (VP8: `VideoTranscode.swift`):
    /// the sample entry describes the encoder's output.
    var transcode: VideoTranscode? = nil

    /// A stored frame as it goes into the output.
    func sampleData(_ data: [UInt8]) -> [UInt8] {
        dolbyVisionRewrite?.rewrite(data) ?? data
    }

    /// Presentation time of a block, at `timescale`.
    func time(ticks: Int64, laceIndex: Int = 0) -> Int64 {
        var ns = ticks * timestampScale + offsetNanoseconds
        if laceIndex > 0, let duration = track.defaultDuration { ns += Int64(laceIndex) * Int64(duration) }
        let raw = Double(ns) * Double(timescale) / 1e9
        if let grid = gridTicks {
            let origin = Double(originNanoseconds + offsetNanoseconds) * Double(timescale) / 1e9
            let n = ((raw - origin) / Double(grid)).rounded()
            let snapped = origin.rounded() + n * Double(grid)
            // Within rounding of the file's tick (and 0.6 ms): on the grid.
            let tolerance = max(0.0006, Double(timestampScale) / 2e9) * Double(timescale)
            if abs(snapped - raw) <= tolerance { return Int64(snapped) }
        }
        return Int64(raw.rounded())
    }

    /// A frame's duration when nothing else says.
    var nominalFrameTicks: Int64 {
        if let gridTicks { return gridTicks }
        if let duration = track.defaultDuration { return max(1, Int64((Double(duration) * Double(timescale) / 1e9).rounded())) }
        return Int64(timescale) / 25
    }

    static func make(track: MatroskaTrack, firstKeyframe: [UInt8], firstKeyframeTicks: Int64,
                     timestampScale: Int64, offsetNanoseconds: Int64,
                     dolbyVisionConversion: RemuxDolbyVisionConversion? = nil,
                     dropsDolbyVisionRPUs: Bool = false,
                     videoDecoding: RemuxVideoDecoding? = nil) throws -> VideoPlan {
        if let encoding = track.unreadableEncoding { throw RemuxError.declined("video track is \(encoding)") }
        let video = track.video ?? MatroskaTrack.Video()
        let width = video.pixelWidth, height = video.pixelHeight
        guard width > 0, height > 0 else { throw RemuxError.declined("video track has no picture size") }

        var framesPerSecond: Double?
        var timescale: UInt32 = 90000
        var gridTicks: Int64?
        if let duration = track.defaultDuration, duration > 0 {
            framesPerSecond = 1e9 / Double(duration)
            let ticks = Double(duration) * 120_000 / 1e9
            if ticks >= 1, abs(ticks - ticks.rounded()) < 0.01 {
                timescale = 120_000
                gridTicks = Int64(ticks.rounded())
                framesPerSecond = 120_000 / ticks.rounded()
            }
        }

        let element = video.colour
        func merged(_ bitstream: ColourDescription?) -> ColourDescription? {
            let primaries = element?.primaries ?? bitstream?.primaries
            let transfer = element?.transferCharacteristics ?? bitstream?.transfer
            let matrix = element?.matrixCoefficients ?? bitstream?.matrix
            guard primaries != nil || transfer != nil || matrix != nil else { return nil }
            let fullRange = element?.range.map { $0 == 2 } ?? bitstream?.fullRange ?? false
            return ColourDescription(primaries: primaries ?? 2, transfer: transfer ?? 2, matrix: matrix ?? 2,
                                     fullRange: fullRange)
        }

        var colour: ColourDescription?
        var sampleEntry: [UInt8]
        var codecs: String
        var supplemental: String?
        var codecName: String
        var dolbyRange: String?
        var dolbyPlayed: Int?
        var dolbyLayer: DolbyVisionEnhancementLayer?
        var rewrite: DolbyVisionRewrite?
        var transcode: VideoTranscode?
        switch track.codecID {
        case "V_MPEG4/ISO/AVC":
            guard let config = AVCConfiguration(record: track.codecPrivate) else {
                throw RemuxError.declined("H.264 track without a usable avcC")
            }
            colour = merged(config.colour)
            codecs = config.codecString
            codecName = "H.264"
            sampleEntry = SampleEntries.visual("avc1", width: width, height: height) { w in
                w.box("avcC", payload: config.record)
                SampleEntries.colourBoxes(&w, colour: colour, track: track)
            }
        case "V_MPEGH/ISO/HEVC":
            guard let stored = HEVCConfiguration(record: track.codecPrivate) else {
                throw RemuxError.declined("HEVC track without a usable hvcC")
            }
            // Parameter sets only in band: lift them into the record.
            var config = stored.completed(fromKeyframe: firstKeyframe) ?? stored
            colour = merged(config.colour)
            codecName = "HEVC"
            var entryType = config.hasParameterSets ? "hvc1" : "hev1"
            let dolby = track.blockAdditionMappings.lazy.compactMap(DolbyVisionConfiguration.init).first
            var dolbyBox: DolbyVisionConfiguration?
            if let dolby, dolby.hasRPU, dolby.hasBaseLayer {
                switch dolby.profile {
                case 5:
                    // No compatible base layer: only a Dolby Vision decoder
                    // shows it right.
                    entryType = config.hasParameterSets ? "dvh1" : "dvhe"
                    dolbyBox = dolby
                    dolbyRange = "PQ"
                    dolbyPlayed = 5
                    codecName = "HEVC (DV profile 5)"
                case 8:
                    dolbyBox = dolby
                    if dropsDolbyVisionRPUs {
                        // A converter that converts nothing: every RPU is left out.
                        rewrite = DolbyVisionRewrite(conversion: RemuxDolbyVisionConversion { _ in nil },
                                                     lengthSize: config.lengthSize)
                    }
                    supplemental = dolby.compatibilityBrand.map { "\(dolby.codecString)/\($0)" }
                    if dolby.compatibilityID == 4 { dolbyRange = "HLG" }
                    dolbyPlayed = 8
                    codecName = "HEVC (DV profile 8.\(dolby.compatibilityID))"
                case 7:
                    // The enhancement layer can't play here; the base layer
                    // can, as HDR10, or with a converter as profile 8.1
                    // (`DolbyVisionConversion.swift`). Converted only when
                    // the first keyframe's RPU converts.
                    guard let conversion = dolbyVisionConversion,
                          let rpu = DolbyVisionRewrite.firstRPU(in: firstKeyframe, lengthSize: config.lengthSize),
                          let converted = conversion.convertToProfile81(rpu),
                          let target = dolby.asProfile81() else { break }
                    rewrite = DolbyVisionRewrite(conversion: conversion, lengthSize: config.lengthSize)
                    config = config.removingArrays(ofTypes: [DolbyVisionRewrite.rpuType,
                                                             DolbyVisionRewrite.enhancementLayerType])
                    dolbyBox = target
                    supplemental = target.compatibilityBrand.map { "\(target.codecString)/\($0)" }
                    dolbyRange = "PQ"
                    dolbyPlayed = 8
                    dolbyLayer = converted.sourceEnhancementLayer
                    let layer = switch converted.sourceEnhancementLayer {
                    case .full: "FEL "
                    case .minimal: "MEL "
                    default: ""
                    }
                    codecName = "HEVC (DV profile 7 \(layer)as 8.1)"
                default:
                    break
                }
            }
            codecs = dolbyBox?.profile == 5
                ? dolbyBox!.codecString.replacingOccurrences(of: "dvh1", with: entryType)
                : config.codecString(sampleEntry: entryType)
            sampleEntry = SampleEntries.visual(entryType, width: width, height: height) { w in
                w.box("hvcC", payload: config.record)
                if let dolbyBox { w.box(dolbyBox.boxType, payload: dolbyBox.payload) }
                SampleEntries.colourBoxes(&w, colour: colour, track: track)
            }
        case "V_VP9":
            guard let config = VP9Configuration(track: track, firstKeyframe: firstKeyframe,
                                                framesPerSecond: framesPerSecond) else {
                throw RemuxError.declined("VP9 track without a readable keyframe header")
            }
            colour = config.colour
            codecs = config.codecString
            codecName = "VP9 profile \(config.profile)"
            sampleEntry = SampleEntries.visual("vp09", width: width, height: height) { w in
                w.fullBox("vpcC", version: 1, flags: 0) { $0.bytes += config.vpcC }
                SampleEntries.colourBoxes(&w, colour: config.colour, track: track)
            }
        case "V_AV1":
            guard let config = AV1Configuration(track: track, firstKeyframe: firstKeyframe) else {
                throw RemuxError.declined("AV1 track without a configuration record")
            }
            colour = config.colour
            codecs = config.codecString
            codecName = "AV1"
            sampleEntry = SampleEntries.visual("av01", width: width, height: height) { w in
                w.box("av1C", payload: config.record)
                SampleEntries.colourBoxes(&w, colour: config.colour, track: track)
            }
        case let id where videoDecoding?.decodes(id) == true:
            // Decoded and re-encoded (VP8). Without colour in the track,
            // BT.601 (SMPTE 170M), what VP8 decoders show it as.
            let made = try VideoTranscode.make(track: track, firstKeyframe: firstKeyframe, decoding: videoDecoding!,
                                               framesPerSecond: framesPerSecond, colour: merged(nil))
            transcode = made
            colour = made.colour
            codecName = "\(id == "V_VP8" ? "VP8" : id) as \(made.codec.name)"
            switch made.codec {
            case .hevc:
                guard let config = HEVCConfiguration(record: made.record) else {
                    throw RemuxError.declined("the HEVC encoder's configuration didn't read")
                }
                codecs = config.codecString(sampleEntry: "hvc1")
                sampleEntry = SampleEntries.visual("hvc1", width: made.width, height: made.height) { w in
                    w.box("hvcC", payload: made.record)
                    SampleEntries.colourBoxes(&w, colour: made.colour, track: track)
                }
            case .h264:
                guard let config = AVCConfiguration(record: made.record) else {
                    throw RemuxError.declined("the H.264 encoder's configuration didn't read")
                }
                codecs = config.codecString
                sampleEntry = SampleEntries.visual("avc1", width: made.width, height: made.height) { w in
                    w.box("avcC", payload: made.record)
                    SampleEntries.colourBoxes(&w, colour: made.colour, track: track)
                }
            }
        default:
            throw RemuxError.declined("video codec \(track.codecID)")
        }

        let range: String = dolbyRange ?? {
            switch colour?.transfer {
            case 16: "PQ"
            case 18: "HLG"
            default: "SDR"
            }
        }()

        var displayWidth = width, displayHeight = height
        if video.displayUnit == 0, let dw = video.displayWidth, let dh = video.displayHeight, dw > 0, dh > 0 {
            displayWidth = dw
            displayHeight = dh
        } else if video.displayUnit == 3, let dw = video.displayWidth, let dh = video.displayHeight, dw > 0, dh > 0 {
            displayWidth = Int((Double(height) * Double(dw) / Double(dh)).rounded())
        }

        var plan = VideoPlan(track: track, sampleEntry: sampleEntry, codecs: codecs, supplementalCodecs: supplemental,
                             videoRange: range, codecName: codecName, displayWidth: displayWidth,
                             displayHeight: displayHeight, framesPerSecond: framesPerSecond, timescale: timescale,
                             gridTicks: gridTicks, originNanoseconds: firstKeyframeTicks * timestampScale,
                             timestampScale: timestampScale, offsetNanoseconds: offsetNanoseconds)
        if let dolby = track.blockAdditionMappings.lazy.compactMap(DolbyVisionConfiguration.init).first, dolby.hasRPU {
            plan.dolbyVisionProfile = dolby.profile
            plan.dolbyVisionCompatibility = dolby.compatibilityID
        }
        plan.dolbyVisionPlayedProfile = dolbyPlayed
        plan.dolbyVisionEnhancementLayer = dolbyLayer
        plan.dolbyVisionRewrite = rewrite
        plan.transcode = transcode
        return plan
    }
}

struct AudioPlan: Sendable {
    let track: MatroskaTrack
    let codec: AudioCodec
    let codecName: String
    let sampleRate: Int
    let channels: Int
    let sampleEntry: [UInt8]
    let codecs: String
    let averageBitrate: Int
    /// HLS CHANNELS: the count, or "16/JOC" for E-AC-3 with object audio.
    var hlsChannels: String {
        if case .eac3(let info) = codec, info.objectComplexity != nil { return "16/JOC" }
        return "\(channels)"
    }
    /// The track's first block time, in samples: the grid's origin.
    let originSamples: Int64
    /// What fills a stretch of a segment the track has no frames for (see
    /// `RemuxSession.audioFragments`): a frame of silence made for the
    /// track's configuration (`SilentFrame`), or, for a codec setup none can
    /// safely be made for, the track's first frame.
    let placeholder: [UInt8]
    let placeholderIsSilent: Bool
    let timestampScale: Int64
    let offsetNanoseconds: Int64
    /// Set for a track decoded and re-encoded as ALAC: `codec` describes
    /// the output, this the source.
    var transcode: AudioTranscode? = nil
    /// The Stable Audio copy of a decoded track (`StableAudio.swift`): the
    /// same frames, processed, as a rendition of its own.
    var stable = false
    /// A Stable Audio copy decoded from a track that plays as it is (AAC,
    /// AC-3): the segments' frames are parsed on that track's timeline,
    /// whose rate this is, and re-timed onto this plan's (`retimed`).
    var sourceRate: Int?
    /// Samples (at this plan's rate) the decoder puts out ahead of the
    /// track's first: AAC's priming, which the player trims from the track
    /// itself, so the copy lines up with the track rather than 2112 late.
    var leadingSamples: Int64 = 0

    /// A frame parsed on the source track's timeline, on this plan's.
    func retimed(_ frame: RemuxSession.AudioFrame) -> RemuxSession.AudioFrame {
        guard let sourceRate, sourceRate > 0 else { return frame }
        let time = Int64((Double(frame.time) * Double(sampleRate) / Double(sourceRate)).rounded()) - leadingSamples
        return RemuxSession.AudioFrame(time: time, samples: samples(in: frame.data), data: frame.data)
    }

    /// Set on a Stable Audio rendition's number, above any track number a
    /// file has.
    static let stableFlag: UInt64 = 1 << 40
    /// The rendition's number in paths and the summary: the track's, or the
    /// track's with `stableFlag` for its Stable Audio copy.
    var renditionNumber: UInt64 { stable ? track.number | Self.stableFlag : track.number }

    var gridSamples: Int? { transcode.map { $0.constantFrameSamples } ?? codec.constantFrameSamples }

    /// A block's time in samples, snapped to the codec's frame grid. The
    /// track's CodecDelay comes off: Matroska block times include it (a
    /// first AAC block at 0 holds the encoder's priming, which plays before
    /// time 0), and MP4 here has no edit list to trim it.
    func blockTime(ticks: Int64) -> Int64 {
        let ns = ticks * timestampScale - Int64(clamping: track.codecDelay) + offsetNanoseconds
        let raw = Double(ns) * Double(sampleRate) / 1e9
        if let grid = gridSamples, grid > 0 {
            let n = ((raw - Double(originSamples)) / Double(grid)).rounded()
            return originSamples + Int64(n) * Int64(grid)
        }
        return Int64(raw.rounded())
    }

    /// A stored frame's time in samples: `blockTime`, or for a decoded
    /// TrueHD track the time its own sample counter gives (`AudioTranscode`).
    func frameTime(ticks: Int64, data: [UInt8]) -> Int64 {
        if let transcode {
            let ns = ticks * timestampScale - Int64(clamping: track.codecDelay) + offsetNanoseconds
            let raw = Int64((Double(ns) * Double(sampleRate) / 1e9).rounded())
            if let exact = transcode.time(raw: raw, origin: originSamples, frame: data) { return exact }
        }
        return blockTime(ticks: ticks)
    }

    /// The time in samples a segment boundary falls at.
    func boundary(ticks: Int64) -> Int64 {
        Int64((Double(ticks * timestampScale + offsetNanoseconds) * Double(sampleRate) / 1e9).rounded())
    }

    func samples(in frame: [UInt8]) -> Int {
        if let transcode { return transcode.samples(in: frame) }
        if let n = codec.samples(in: frame), n > 0 { return n }
        if let n = codec.constantFrameSamples { return n }
        if let duration = track.defaultDuration {
            return max(1, Int((Double(duration) * Double(sampleRate) / 1e9).rounded()))
        }
        return 1024
    }

    /// The plan for an audio track, given its first frame; nil when MP4
    /// can't carry it (with the reason).
    static func make(track: MatroskaTrack, firstFrame: [UInt8], firstTicks: Int64, timestampScale: Int64,
                     offsetNanoseconds: Int64) -> Result<AudioPlan, RemuxError> {
        if let encoding = track.unreadableEncoding { return .failure(.declined("\(track.codecID) is \(encoding)")) }
        let audio = track.audio ?? MatroskaTrack.Audio()
        let codec: AudioCodec
        let codecName: String
        let sampleRate: Int
        var channels = audio.channels
        let entry: [UInt8]
        let codecs: String
        var bitrate = 0

        let id = track.codecID
        if id == "A_AAC" || id.hasPrefix("A_AAC/") {
            let config = id == "A_AAC" && !track.codecPrivate.isEmpty
                ? AACConfig(asc: track.codecPrivate, channelsHint: audio.channels)
                : AACConfig(legacyCodecID: id, sampleRate: audio.samplingFrequency,
                            outputSampleRate: audio.outputSamplingFrequency, channels: audio.channels)
            guard let config else { return .failure(.declined("AAC track without a usable configuration")) }
            codec = .aac(config)
            codecName = config.objectType == 2 ? "AAC" : "HE-AAC"
            sampleRate = config.sampleRate
            channels = config.channels
            codecs = config.codecString
            let entryRate = Int((audio.outputSamplingFrequency ?? Double(config.sampleRate)).rounded())
            entry = SampleEntries.audio("mp4a", channels: channels, sampleSize: 16, sampleRate: entryRate) { w in
                SampleEntries.esds(&w, objectType: 0x40, decoderSpecificInfo: config.asc)
            }
        } else if id == "A_AC3" || id.hasPrefix("A_AC3/") || id == "A_EAC3" {
            if let syncframe = AC3Syncframe(firstFrame) {
                codec = .ac3(syncframe)
                codecName = "AC-3"
                sampleRate = syncframe.sampleRate
                channels = syncframe.channels
                codecs = "ac-3"
                bitrate = (AC3Syncframe.frameBytes(fscod: syncframe.fscod, frmsizecod: syncframe.frmsizecod) ?? 0)
                    * 8 * sampleRate / 1536
                entry = SampleEntries.audio("ac-3", channels: channels, sampleSize: 16, sampleRate: sampleRate) { w in
                    w.box("dac3", payload: syncframe.dac3)
                }
            } else if let info = EAC3Info(firstFrame) {
                codec = .eac3(info)
                codecName = "E-AC-3"
                sampleRate = info.sampleRate
                channels = info.channels
                codecs = "ec-3"
                bitrate = info.dataRateKbps * 1000
                entry = SampleEntries.audio("ec-3", channels: channels, sampleSize: 16, sampleRate: sampleRate) { w in
                    w.box("dec3", payload: info.dec3)
                }
            } else {
                return .failure(.declined("\(id) track whose first frame isn't a syncframe"))
            }
        } else if id == "A_OPUS" {
            guard var head = OpusHead(track.codecPrivate) else { return .failure(.declined("Opus track without OpusHead")) }
            head.firstPacketSamples = OpusHead.samples(inPacket: firstFrame)
            codec = .opus(head)
            codecName = "Opus"
            sampleRate = 48000
            channels = head.channels
            codecs = "Opus"
            entry = SampleEntries.audio("Opus", channels: channels, sampleSize: 16, sampleRate: 48000) { w in
                w.box("dOps", payload: head.dOps)
            }
        } else if id == "A_FLAC" {
            guard let info = FLACStreamInfo(codecPrivate: track.codecPrivate) else {
                return .failure(.declined("FLAC track without STREAMINFO"))
            }
            codec = .flac(info)
            codecName = "FLAC"
            sampleRate = info.sampleRate
            channels = info.channels
            codecs = "fLaC"
            entry = SampleEntries.audio("fLaC", channels: channels, sampleSize: info.bitsPerSample,
                                        sampleRate: sampleRate) { w in
                w.fullBox("dfLa", version: 0, flags: 0) { $0.bytes += info.dfLa }
            }
        } else if id == "A_ALAC" {
            guard let config = ALACConfig(codecPrivate: track.codecPrivate) else {
                return .failure(.declined("ALAC track without a configuration"))
            }
            codec = .alac(config)
            codecName = "ALAC"
            sampleRate = config.sampleRate
            channels = config.channels
            codecs = "alac"
            entry = SampleEntries.audio("alac", channels: channels, sampleSize: config.bitDepth,
                                        sampleRate: sampleRate) { w in
                w.fullBox("alac", version: 0, flags: 0) { $0.bytes += config.config }
            }
        } else if id == "A_MPEG/L3" {
            guard let header = MPEGAudioHeader(firstFrame), header.layer == 3 else {
                return .failure(.declined("MP3 track whose first frame isn't a frame header"))
            }
            codec = .mp3(header)
            codecName = "MP3"
            sampleRate = header.sampleRate
            channels = header.channels
            // AVFoundation doesn't play MP3 as ISO's `mp4a` with object type
            // 0x6B (not even a plain MP4 ffmpeg writes), but does play
            // QuickTime's `.mp3` sound description, in HLS too, when the
            // master names it mp4a.40.34.
            codecs = "mp4a.40.34"
            entry = SampleEntries.quickTimeSound(".mp3", channels: channels, sampleRate: sampleRate,
                                                 samplesPerPacket: header.samplesPerFrame)
        } else {
            return .failure(.declined("audio codec \(id)"))
        }

        let firstNanoseconds = firstTicks * timestampScale - Int64(clamping: track.codecDelay) + offsetNanoseconds
        let rawOrigin = Double(firstNanoseconds) * Double(sampleRate) / 1e9
        let silence = SilentFrame.make(codec: codec, firstFrame: firstFrame)
        return .success(AudioPlan(track: track, codec: codec, codecName: codecName, sampleRate: sampleRate,
                                  channels: max(1, channels), sampleEntry: entry, codecs: codecs,
                                  averageBitrate: bitrate, originSamples: Int64(rawOrigin.rounded()),
                                  placeholder: silence ?? firstFrame, placeholderIsSilent: silence != nil,
                                  timestampScale: timestampScale, offsetNanoseconds: offsetNanoseconds))
    }
}

extension AudioPlan {
    /// The plan for a track the caller decodes (`AudioTranscode`): its
    /// first frame is decoded to learn the rate and channels.
    static func makeTranscoded(track: MatroskaTrack, firstFrame: [UInt8], firstTicks: Int64,
                               timestampScale: Int64, offsetNanoseconds: Int64,
                               decoding: RemuxAudioDecoding,
                               codecName: String? = nil,
                               sourceFrame: (samples: Int, rate: Int)? = nil) -> Result<AudioPlan, RemuxError> {
        if let encoding = track.unreadableEncoding { return .failure(.declined("\(track.codecID) is \(encoding)")) }
        let id = track.codecID
        let vorbis = id == "A_VORBIS" ? VorbisSetup(codecPrivate: track.codecPrivate) : nil
        if id == "A_VORBIS", vorbis == nil { return .failure(.declined("Vorbis track without readable headers")) }
        guard let decoder = decoding.make(id, track.codecPrivate) else {
            return .failure(.declined("no decoder for \(id)"))
        }
        decoder.feed(firstFrame)
        // A Vorbis decoder puts out nothing for its first packet (it only
        // primes the overlap); the same packet again gives the format.
        if vorbis != nil { decoder.feed(firstFrame) }
        decoder.finish()
        let decoded = decoder.frameCount, sampleRate = decoder.sampleRate
        guard decoded > 0, sampleRate > 0 else { return .failure(.declined("\(id) first frame didn't decode")) }
        let speakers = decoder.speakers
        guard let order = AudioTranscode.alacOrder(for: speakers) else {
            return .failure(.declined("\(id) with \(speakers.count) channels has no ALAC layout yet"))
        }
        let isTrueHD = id == "A_TRUEHD" || id == "A_MLP"
        let source: AudioTranscode.Source
        if let vorbis {
            source = .vorbis(vorbis)
        } else if isTrueHD {
            let units = AudioTranscode.accessUnits(in: firstFrame)
            guard units > 0, decoded % units == 0 else {
                return .failure(.declined("\(id) first block's access units don't match its samples"))
            }
            source = .accessUnits(samplesPerUnit: decoded / units,
                                  timingOrigin: AudioTranscode.inputTiming(firstFrame))
        } else if let sourceFrame, sourceFrame.rate > 0 {
            // A codec whose frames are a known length (AAC, AC-3): that,
            // at the decoded rate. A decoder can put out less for its first
            // frame (the system's AC-3 decoder holds back 288 samples).
            source = .constant(max(1, sourceFrame.samples * sampleRate / sourceFrame.rate))
        } else {
            source = .constant(decoded)
        }
        let config = AudioTranscode.alacConfig(channels: speakers.count, sampleRate: sampleRate)
        let transcode = AudioTranscode(decoding: decoding, codecID: id, codecPrivate: track.codecPrivate,
                                       source: source, order: order, config: config,
                                       primingSeconds: 0.25)
        let entry = SampleEntries.audio("alac", channels: speakers.count, sampleSize: 24,
                                        sampleRate: sampleRate,
                                        channelLayoutTag: speakers.count == 8 ? 0x0080_0008 : nil) { w in
            w.fullBox("alac", version: 0, flags: 0) { $0.bytes += config.config }
        }
        let firstNanoseconds = firstTicks * timestampScale - Int64(clamping: track.codecDelay) + offsetNanoseconds
        let rawOrigin = Double(firstNanoseconds) * Double(sampleRate) / 1e9
        return .success(AudioPlan(track: track, codec: .alac(config), codecName: codecName ?? (isTrueHD ? "TrueHD" : vorbis != nil ? "Vorbis" : "DTS"),
                                  sampleRate: sampleRate, channels: speakers.count, sampleEntry: entry,
                                  codecs: "alac", averageBitrate: speakers.count * 24 * sampleRate,
                                  originSamples: Int64(rawOrigin.rounded()),
                                  placeholder: ALACEscape.silence(channels: speakers.count),
                                  placeholderIsSilent: true, timestampScale: timestampScale,
                                  offsetNanoseconds: offsetNanoseconds, transcode: transcode))
    }
}

/// Codec ids MP4 carries, for deciding which tracks a file needs probed.
enum SupportedCodecs {
    static let video: Set<String> = ["V_MPEG4/ISO/AVC", "V_MPEGH/ISO/HEVC", "V_VP9", "V_AV1"]

    /// Whether a video track plays: as it is, or decoded and re-encoded
    /// (`VideoTranscode.swift`, where VideoToolbox is).
    static func isVideoPlayable(_ id: String, decoding: RemuxVideoDecoding?) -> Bool {
        if video.contains(id) { return true }
        #if canImport(VideoToolbox)
        return decoding?.decodes(id) == true
        #else
        return false
        #endif
    }

    static func isAudioSupported(_ id: String) -> Bool {
        id == "A_AAC" || id.hasPrefix("A_AAC/") || id == "A_AC3" || id.hasPrefix("A_AC3/") || id == "A_EAC3"
            || id == "A_OPUS" || id == "A_FLAC" || id == "A_ALAC" || id == "A_MPEG/L3"
    }
}
