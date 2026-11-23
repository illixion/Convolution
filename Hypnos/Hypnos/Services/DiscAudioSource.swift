/*
 Hypnos - a Blu-ray disc's own sound, decoded on the device

 For a disc the Atmos plugin can't serve (no plugin, a disc without TrueHD,
 or a disc on the device itself), the film player plays the disc's AC-3:
 a plain AC-3 or E-AC-3 track, or the AC-3 core every Blu-ray TrueHD track
 carries; in the sideload edition also a DTS track whole: DTS-HD MA lossless,
 with every channel it has (DTS-HD MA is most 3D discs' only sound;
 `FFmpegDiscAudioDecoder`). Vergence reads and decodes it
 (`PlaylistAudioReader`, through Apple's decoder or FFmpeg's) into one plane
 per channel of the track's own layout (5.1, 7.1, heights, wides), which plays
 as sources pinned at those speaker positions plus an LFE bed: the same stage,
 clock and head tracking as object audio.

 Segments are read on demand from their own reader of the disc, apart from
 the picture's, so the sound can be ready ahead of where the picture has
 got to. Over HTTP that is a second read of the clip around the playhead
 (the audio is interleaved with the video); on the device it is a local
 file.

 A transport stream holding a disc's streams (`TransportStreamFile`) is read
 the same way. One remuxed from Matroska can have TrueHD without the AC-3
 core a disc's always has: such a track would play silent, so it is left
 out (checked once, from the file's first megabytes).
 */

import AVFoundation
import DebugTrace
import Foundation
import VergenceApple
import RAVEFilm

final class DiscAudioSource: FilmAudioSource, @unchecked Sendable {
    let itemID: String
    let audioStream: Int?
    private let shared: Shared

    /// The disc and its readers, shared by every track's copy of the source.
    private final class Shared: @unchecked Sendable {
        let disc: any ClipSource
        let playlist: BlurayPlaylist
        let originSeconds: Double
        let lock = NSLock()
        var readers: [UInt16: PlaylistAudioReader] = [:]
        var layouts: [UInt16: [DiscSpeaker]] = [:]
        private var checked: [BlurayPlaylist.Stream]?

        init(disc: any ClipSource, playlist: BlurayPlaylist, originSeconds: Double) {
            self.disc = disc
            self.playlist = playlist
            self.originSeconds = originSeconds
        }

        /// AC-3, TrueHD (its AC-3 core) and E-AC-3: what Apple's decoders
        /// cover, less a transport stream's TrueHD without a core; and in the
        /// sideload edition DTS, DTS-HD HR and DTS-HD MA (their core, with
        /// FFmpeg's decoder). Reads the file the first time, so off the main
        /// actor.
        func tracks() async -> [BlurayPlaylist.Stream] {
            if let checked = lock.withLock({ checked }) { return checked }
            let all = playlist.items.first?.audioStreams ?? []
            let found = await Task.detached(priority: .userInitiated) { [self] in
                all.filter { stream in
                    if DiscAudioSource.isDTS(stream.codingType) { return DiscAudioSource.decodesDTS }
                    guard [0x81, 0x83, 0x84].contains(stream.codingType) else { return false }
                    guard stream.codingType == 0x83, let file = disc as? TransportStreamFile else { return true }
                    return (try? file.carriesAC3Frames(pid: stream.pid)) ?? true
                }
            }.value
            if found.isEmpty {
                // Without this the film just played silent, with no word why.
                let codecs = all.map(\.codecName).joined(separator: ", ")
                AppLogger.filmPlayer.error("Disc audio: no track this build can decode (the disc has: \(codecs.isEmpty ? "none" : codecs, privacy: .public))")
            }
            lock.withLock { checked = found }
            return found
        }
    }

    static let segmentSeconds = 4
    static let sampleRate = PlaylistAudioReader.sampleRate

    /// Where each of a layout's channels plays (DAMF: x right, y front, z up):
    /// the LFE as a bed, the rest as sources at the speaker positions. A 5.1
    /// track's surrounds sit a little behind the listener; with back
    /// surrounds as well they move level with the listener.
    private static func stage(_ layout: [DiscSpeaker]) -> [(kind: String, bed: String?, position: [Double]?)] {
        let hasBacks = layout.contains(.backLeft) || layout.contains(.backRight)
        return layout.map { speaker in
            let position: [Double] = switch speaker {
            case .lfe, .lfe2: []
            case .left: [-1, 1, 0]
            case .right: [1, 1, 0]
            case .center: [0, 1, 0]
            case .leftOfCenter: [-0.5, 1, 0]
            case .rightOfCenter: [0.5, 1, 0]
            case .wideLeft: [-1, 0.5, 0]
            case .wideRight: [1, 0.5, 0]
            case .sideLeft: hasBacks ? [-1, 0, 0] : [-1, -0.35, 0]
            case .sideRight: hasBacks ? [1, 0, 0] : [1, -0.35, 0]
            case .backLeft: [-0.7, -1, 0]
            case .backRight: [0.7, -1, 0]
            case .backCenter: [0, -1, 0]
            case .topFrontLeft: [-1, 1, 1]
            case .topFrontCenter: [0, 1, 1]
            case .topFrontRight: [1, 1, 1]
            case .topSideLeft: [-1, 0, 1]
            case .topSideRight: [1, 0, 1]
            case .topCenter: [0, 0, 1]
            case .topBackLeft: [-1, -1, 1]
            case .topBackCenter: [0, -1, 1]
            case .topBackRight: [1, -1, 1]
            }
            return position.isEmpty ? ("bed", "LFE", nil) : ("object", nil, position)
        }
    }

    init(itemID: String, disc: any ClipSource, playlist: BlurayPlaylist, originSeconds: Double) {
        self.itemID = itemID
        audioStream = nil
        shared = Shared(disc: disc, playlist: playlist, originSeconds: originSeconds)
    }

    private init(itemID: String, audioStream: Int?, shared: Shared) {
        self.itemID = itemID
        self.audioStream = audioStream
        self.shared = shared
    }

    func with(audioStream: Int?) -> any FilmAudioSource {
        DiscAudioSource(itemID: itemID, audioStream: audioStream, shared: shared)
    }

    func audioTracks(languages: [String]) async throws -> [FilmAudioTrack] {
        let tracks = await shared.tracks()
        let wanted = languages.map(Self.normalized)
        let chosen = wanted.lazy.compactMap { language in tracks.first { Self.normalized($0.language) == language } }.first
            ?? tracks.first
        return tracks.map { track in
            let name = track.language.flatMap { Locale(identifier: "en").localizedString(forLanguageCode: $0) }
            let codec = switch track.codingType {
            case 0x82: "DTS"
            case 0x83: "AC-3 (from TrueHD)"
            case 0x84: "E-AC-3"
            case 0x85: "DTS-HD HR"
            case 0x86: "DTS-HD MA"
            default: "AC-3"
            }
            return FilmAudioTrack(index: Int(track.pid), codec: track.codecName, language: track.language,
                                  title: [name, codec].compactMap { $0 }.joined(separator: " · "),
                                  isDefault: track.pid == chosen?.pid)
        }
    }

    func audioScene(startSeconds: Double) async throws -> AtmosScene? {
        guard let track = await track() else { return nil }
        let speakers = Self.stage(try await layout(of: track))
        guard !speakers.isEmpty else { return nil }
        let frames = Int(shared.playlist.duration * Double(Self.sampleRate))
        let segmentFrames = Self.segmentSeconds * Self.sampleRate
        return AtmosScene(
            sampleRate: Self.sampleRate,
            elements: speakers.enumerated().map { index, speaker in
                AtmosScene.Element(id: index, channel: index, kind: speaker.kind, bedChannel: speaker.bed)
            },
            frameCount: frames,
            segmentFrames: segmentFrames,
            segmentCount: (frames + segmentFrames - 1) / segmentFrames,
            groups: [Array(speakers.indices)],
            startSeconds: shared.originSeconds)
    }

    func audioSegment(_ segment: Int, of scene: AtmosScene) async throws -> FilmAudioSegment {
        guard let track = await track() else { throw CocoaError(.fileReadNoSuchFile) }
        let speakers = Self.stage(try await layout(of: track))
        let shared = self.shared
        var planes = try await Task.detached(priority: .userInitiated) {
            try shared.lock.withLock {
                let reader = try shared.readers[track.pid] ?? Self.reader(for: track, shared: shared)
                shared.readers[track.pid] = reader
                let start = Int64(segment) * Int64(scene.segmentFrames) * 90_000 / Int64(Self.sampleRate)
                let frames = min(scene.segmentFrames, scene.frameCount - segment * scene.segmentFrames)
                return try reader.read(fromPTS: start, frames: max(frames, 0))
            }
        }.value
        // The scene has one channel per speaker; a read that decoded nothing
        // (damage, the stream's very start) is silence of that width.
        let length = planes.first?.count ?? max(0, min(scene.segmentFrames, scene.frameCount - segment * scene.segmentFrames))
        planes = (0 ..< speakers.count).map { $0 < planes.count ? planes[$0] : [Float](repeating: 0, count: length) }
        // More than two channels need a layout, or the format doesn't exist.
        guard let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(planes.count)),
              case let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(Self.sampleRate),
                                              interleaved: false, channelLayout: layout),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(planes.first?.count ?? 0)),
              let destination = buffer.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }
        buffer.frameLength = buffer.frameCapacity
        for (channel, plane) in planes.enumerated() {
            plane.withUnsafeBufferPointer { destination[channel].update(from: $0.baseAddress!, count: plane.count) }
        }
        let t = segment * scene.segmentFrames
        let events = speakers.enumerated().map { index, speaker in
            AtmosScene.Event(id: index, t: t, ramp: 0, gain: 0, pos: speaker.position ?? [0, 1, 0])
        }
        return FilmAudioSegment(events: events, buffers: [buffer])
    }

    /// Disc coding types 0x82 (DTS), 0x85 (DTS-HD HR) and 0x86 (DTS-HD MA).
    static func isDTS(_ codingType: UInt8) -> Bool { [0x82, 0x85, 0x86].contains(codingType) }

    /// A track's reader: Apple's AC-3 decoder, or FFmpeg's for DTS.
    private static func reader(for track: BlurayPlaylist.Stream, shared: Shared) throws -> PlaylistAudioReader {
        guard isDTS(track.codingType) else {
            return PlaylistAudioReader(disc: shared.disc, playlist: shared.playlist, pid: track.pid)
        }
        guard let decoder = makeDTSDecoder() else { throw CocoaError(.featureUnsupported) }
        return PlaylistAudioReader(disc: shared.disc, playlist: shared.playlist, pid: track.pid, decoder: decoder)
    }

    /// The track's channels, as its decoder reports them (read once: the
    /// first moments of the playlist for a decoder that learns it).
    private func layout(of track: BlurayPlaylist.Stream) async throws -> [DiscSpeaker] {
        let shared = self.shared
        return try await Task.detached(priority: .userInitiated) {
            try shared.lock.withLock {
                if let known = shared.layouts[track.pid] { return known }
                let reader = try shared.readers[track.pid] ?? Self.reader(for: track, shared: shared)
                shared.readers[track.pid] = reader
                let layout = try reader.speakers()
                if !layout.isEmpty { shared.layouts[track.pid] = layout }
                AppLogger.filmPlayer.info("Disc audio: track layout \(layout.map(\.rawValue).joined(separator: " "), privacy: .public)")
                return layout
            }
        }.value
    }

    private func track() async -> BlurayPlaylist.Stream? {
        let tracks = await shared.tracks()
        return tracks.first { Int($0.pid) == audioStream } ?? tracks.first
    }

    private static func normalized(_ code: String?) -> String? {
        guard let code, !code.isEmpty else { return nil }
        return Locale.Language(identifier: code).languageCode?.identifier(.alpha3) ?? code.lowercased()
    }
}
