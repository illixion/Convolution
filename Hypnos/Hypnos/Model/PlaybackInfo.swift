/*
 Hypnos - what a player is doing, for its playback info panel

 The panel in the top-right corner of the video window says how the picture
 gets here (the route), what it is (size, rate, dynamic range) and, when the
 route is a fallback, why. A server that transcodes because something on the
 way failed used to do so silently: an episode whose remux was declined
 played Jellyfin's single-audio AAC transcode with nothing on screen saying
 so (2026-11-04). Everything here is code-defined text: no titles, paths or
 server addresses, so the debug endpoint can report it as it is.
 */

import Foundation

/// The audio the player decodes now: what the info panel names ("5.1 · EC-3").
struct PlayingAudio: Equatable {
    var channels: Int
    /// "EC-3", "AAC".
    var codec: String
    var sampleRate: Double

    /// "5.1", "7.1", "Stereo", "Mono", "4 channels".
    var layout: String {
        switch channels {
        case 1: String(localized: "Mono", comment: "Audio channel layout")
        case 2: String(localized: "Stereo", comment: "Audio channel layout")
        case 6: "5.1"
        case 8: "7.1"
        default: String(localized: "\(channels) channels", comment: "Audio channel layout")
        }
    }

    /// Surround, as against stereo or mono.
    var isSurround: Bool { channels > 2 }

    /// "5.1 · EC-3 · 48 kHz".
    var details: String {
        let rate = sampleRate.truncatingRemainder(dividingBy: 1000) == 0
            ? String(format: "%.0f kHz", sampleRate / 1000) : String(format: "%.1f kHz", sampleRate / 1000)
        return [layout, codec, sampleRate > 0 ? rate : nil].compactMap { $0 }.joined(separator: " · ")
    }

    /// A readable name for a Core Audio format code (`'ec-3'` → "EC-3").
    static func codecName(_ code: UInt32) -> String {
        let text = String(bytes: [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }, encoding: .macOSRoman)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        switch text.lowercased() {
        case "ec-3": return "EC-3"
        case "ac-3": return "AC-3"
        case "aac", "mp4a": return "AAC"
        case "opus": return "Opus"
        case "alac": return "ALAC"
        case "flac": return "FLAC"
        case "mp3", ".mp3": return "MP3"
        case "": return String(localized: "Audio", comment: "Playback info: an audio codec with no name")
        default: return text.uppercased()
        }
    }
}

struct PlaybackInfo: Equatable {
    enum Route: Equatable {
        /// The renderer is still being chosen.
        case opening
        /// The original file, decoded on this device.
        case direct
        /// The original's streams repackaged on this device, losslessly
        /// (MKV/WebM to fragmented MP4).
        case deviceRemux
        /// The server repackages the file and copies its video.
        case serverRemux
        /// The server re-encodes the video.
        case serverTranscode
        /// The web view plays the original.
        case webPlayer
        /// YouTube's own streams.
        case youTube
        /// The film player's picture decoded on this device from the raw file
        /// (a Blu-ray remux, its MVC 3D included); the server sends the bytes only.
        case deviceDecode

        var title: String {
            switch self {
            case .opening: String(localized: "Opening", comment: "Playback info: how a video is played")
            case .direct: String(localized: "Direct Play", comment: "Playback info: how a video is played")
            case .deviceRemux: String(localized: "Remuxed on Device", comment: "Playback info: how a video is played")
            case .serverRemux: String(localized: "Server Remux", comment: "Playback info: how a video is played")
            case .serverTranscode: String(localized: "Server Transcode", comment: "Playback info: how a video is played")
            case .webPlayer: String(localized: "Web Player", comment: "Playback info: how a video is played")
            case .youTube: "YouTube Stream"
            case .deviceDecode: String(localized: "Decoded on Device", comment: "Playback info: how a video is played")
            }
        }

        var symbol: String {
            switch self {
            case .opening: "hourglass"
            case .direct: "checkmark.circle.fill"
            case .deviceRemux: "arrow.triangle.2.circlepath.circle.fill"
            case .serverRemux, .serverTranscode: "server.rack"
            case .webPlayer: "safari.fill"
            case .youTube: "play.rectangle.fill"
            case .deviceDecode: "cpu"
            }
        }

        /// What the route means, for the details.
        var explanation: String {
            switch self {
            case .opening: String(localized: "Choosing how to play this video.", comment: "Playback info: what the playback route means")
            case .direct: String(localized: "The original file, decoded on this device.", comment: "Playback info: what the playback route means")
            case .deviceRemux: String(localized: "The original video and audio, repackaged on this device without re-encoding.", comment: "Playback info: what the playback route means")
            case .serverRemux: String(localized: "The server repackages the file and sends the video as it is.", comment: "Playback info: what the playback route means")
            case .serverTranscode: String(localized: "The server re-encodes the video before sending it.", comment: "Playback info: what the playback route means")
            case .webPlayer: String(localized: "The web view plays the original. It can't show HDR or play in 3D, and AI 3D needs a server transcode.", comment: "Playback info: what the playback route means")
            case .youTube: "YouTube's own streams, played natively."
            case .deviceDecode: String(localized: "The original file's picture (both eyes of a 3D one) is decoded on this device; the server only sends its bytes.", comment: "Playback info: what the playback route means")
            }
        }

        /// The route converts or loses something the original has.
        var isServerConversion: Bool { self == .serverRemux || self == .serverTranscode }
    }

    /// How the panel colours the route.
    enum Severity: Equatable {
        /// What this video would play as anyway.
        case normal
        /// A fallback the viewer or a feature chose: a quality cap, AI 3D's
        /// 1080p, the MKV setting.
        case chosen
        /// A fallback because something failed on the way.
        case issue
    }

    var route: Route
    var severity: Severity
    /// "Jellyfin", "Stash", for a server route.
    var server: String?
    /// Why the route is what it is, most telling first: "the remux on this
    /// device declined it: …", "quality set to 10 Mbps".
    var reasons: [String]
    /// "1920×1080 · 23.976 fps".
    var picture: String?
    var range: VideoDynamicRange?
    /// The range was read off the frames, not only the source's metadata.
    var rangeFromFrames: Bool
    /// What the server's encoder does, when it said.
    var transcode: LibraryTranscodeInfo?
    /// "HEVC Main 10 · 10-bit · Dolby Vision 8.1 · 4.4 Mbps · MKV".
    var source: String?
    /// The audio the player decodes, once it says.
    var audio: PlayingAudio?

    /// The one line under the readout: the first reason, else a range note.
    var headline: String? {
        if severity != .normal, let first = reasons.first { return first.prefix(1).uppercased() + first.dropFirst() }
        if let note = range?.note, range?.isReduced == true { return note.prefix(1).uppercased() + note.dropFirst() }
        return nil
    }

    /// "1920×1080 · 23.976 fps · HDR10".
    var readout: String? {
        // Surround is worth a mention in the corner; stereo is the usual case and stays in the details.
        let parts = [picture, range.map(Self.rangeText), audio.flatMap { $0.isSurround ? $0.layout : nil }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func rangeText(_ range: VideoDynamicRange) -> String {
        range.label
    }

    /// The panel shows under the visibility setting: always, or when the
    /// route is a fallback or the picture lost something.
    func isShown(_ visibility: PlaybackInfoVisibility) -> Bool {
        switch visibility {
        case .always: route != .opening || picture != nil
        case .whenDegraded: severity == .issue || range?.isReduced == true
        case .never: false
        }
    }
}

/// Settings → Videos → Playback Info.
enum PlaybackInfoVisibility: String, CaseIterable, Sendable {
    case always
    case whenDegraded
    case never

    static let key = "player.playbackInfo"

    var label: String {
        switch self {
        case .always: String(localized: "Always", comment: "Setting: when to show playback info")
        case .whenDegraded: String(localized: "When Something's Off", comment: "Setting: when to show playback info")
        case .never: String(localized: "Never", comment: "Setting: when to show playback info")
        }
    }
}
