/*
 Hypnos - a Blu-ray disc's own sound, decoded on the device

 For a disc the Atmos plugin can't serve (no plugin, a disc without TrueHD,
 or a disc on the device itself), the film player plays the disc's AC-3:
 a plain AC-3 or E-AC-3 track, or the AC-3 core every Blu-ray TrueHD track
 carries; in the sideload edition also a DTS track's core (DTS-HD MA is most
 3D discs' only sound; `FFmpegDiscAudioDecoder`). Vergence reads and decodes
 it (`PlaylistAudioReader`, through Apple's decoder or FFmpeg's) into 5.1,
 which plays as five sources pinned at the speaker
 positions plus an LFE bed: the same stage, clock and head tracking as
 object audio.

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

    /// L R C LFE Ls Rs at the speaker positions of a 5.1 room (DAMF: x right,
    /// y front, z up), the surrounds a little behind the listener.
    private static let speakers: [(kind: String, bed: String?, position: [Double]?)] = [
        ("object", nil, [-1, 1, 0]),
        ("object", nil, [1, 1, 0]),
        ("object", nil, [0, 1, 0]),
        ("bed", "LFE", nil),
        ("object", nil, [-1, -0.35, 0]),
        ("object", nil, [1, -0.35, 0]),
    ]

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
            case 0x85, 0x86: "DTS (from DTS-HD)"
            default: "AC-3"
            }
            return FilmAudioTrack(index: Int(track.pid), codec: track.codecName, language: track.language,
                                  title: [name, codec].compactMap { $0 }.joined(separator: " · "),
                                  isDefault: track.pid == chosen?.pid)
        }
    }

    func audioScene(startSeconds: Double) async throws -> AtmosScene? {
        guard await track() != nil else { return nil }
        let frames = Int(shared.playlist.duration * Double(Self.sampleRate))
        let segmentFrames = Self.segmentSeconds * Self.sampleRate
        return AtmosScene(
            sampleRate: Self.sampleRate,
            elements: Self.speakers.enumerated().map { index, speaker in
                AtmosScene.Element(id: index, channel: index, kind: speaker.kind, bedChannel: speaker.bed)
            },
            frameCount: frames,
            segmentFrames: segmentFrames,
            segmentCount: (frames + segmentFrames - 1) / segmentFrames,
            groups: [Array(Self.speakers.indices)],
            startSeconds: shared.originSeconds)
    }

    func audioSegment(_ segment: Int, of scene: AtmosScene) async throws -> FilmAudioSegment {
        guard let track = await track() else { throw CocoaError(.fileReadNoSuchFile) }
        let shared = self.shared
        let planes = try await Task.detached(priority: .userInitiated) {
            try shared.lock.withLock {
                let reader = try shared.readers[track.pid] ?? Self.reader(for: track, shared: shared)
                shared.readers[track.pid] = reader
                let start = Int64(segment) * Int64(scene.segmentFrames) * 90_000 / Int64(Self.sampleRate)
                let frames = min(scene.segmentFrames, scene.frameCount - segment * scene.segmentFrames)
                return try reader.read(fromPTS: start, frames: max(frames, 0))
            }
        }.value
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
        let events = Self.speakers.enumerated().map { index, speaker in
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

    private func track() async -> BlurayPlaylist.Stream? {
        let tracks = await shared.tracks()
        return tracks.first { Int($0.pid) == audioStream } ?? tracks.first
    }

    private static func normalized(_ code: String?) -> String? {
        guard let code, !code.isEmpty else { return nil }
        return Locale.Language(identifier: code).languageCode?.identifier(.alpha3) ?? code.lowercased()
    }
}
