/*
 Hypnos - an HLS master for a video YouTube only lists as adaptive formats
 (sideload builds only: `HYPNOS_YOUTUBE`)

 The visionOS client answers most videos with an HLS master, and a made-for-
 kids video with "This video is not available". The iOS client answers it
 with the adaptive formats alone: H.264 (and VP9/AV1) video files and AAC
 audio files, each a fragmented MP4 with a `sidx` index, at plain URLs that
 need no `n` challenge and no PO token (measured 2026-11-21, Cocomelon's
 `e_04ZrNroTo`: 1080p H.264 and five audio tracks, a plain `Range` request
 with any user agent gets 206).

 That is everything an HLS master needs, as it was for the surround track
 (`YouTubeSurround`): each file's `indexRange` is read, its fragments become
 byte-range segments of about six seconds in a VOD media playlist served on
 loopback, and one master names the video playlists as variants and the
 audio files as the audio group. The player then fetches the ranges from
 googlevideo itself. Only H.264 is offered: AVFoundation plays VP9 only from
 WebM-less HLS that YouTube doesn't make, and AV1 needs a chip that has it.
 Kids videos have no ads, so no wait.

 Pure text in, text out for the master and the playlists
 (`master(video:audio:)`), so it is testable without a network.
 */

#if HYPNOS_YOUTUBE

import DebugTrace
import Foundation

@MainActor
enum YouTubeAdaptiveStreams {
    /// Masters this launch composed, so the surround and refresh logic can
    /// tell them from the surround splice (also served on loopback).
    private static var composed: Set<URL> = []

    static func isComposed(_ url: URL) -> Bool { composed.contains(url) }

    /// The master's loopback URL for `adaptive`, or nil when it lists no
    /// H.264 video or no AAC audio or a step fails.
    static func resolve(_ adaptive: YouTubeAdaptiveInfo) async -> URL? {
        let video = pickVideo(adaptive.formats)
        let audio = pickAudio(adaptive.formats)
        guard !video.isEmpty, !audio.isEmpty else {
            AppLogger.youtube.info("No adaptive H.264 video and AAC audio to compose (\(video.count, privacy: .public) video, \(audio.count, privacy: .public) audio)")
            return nil
        }
        do {
            async let videoPlaylists = playlists(for: video)
            async let audioPlaylists = playlists(for: audio)
            let (videos, audios) = try await (videoPlaylists, audioPlaylists)
            guard let text = master(video: videos, audio: audios),
                  let url = await LoopbackPlaylistServer.shared.publish(text) else { return nil }
            composed.insert(url)
            AppLogger.youtube.info("Composed an HLS master from adaptive formats: \(videos.count, privacy: .public) sizes, \(audios.count, privacy: .public) audio tracks")
            return url
        } catch {
            AppLogger.youtube.error("Couldn't compose the adaptive streams: \(error.localizedDescription) (\(error.logCode, privacy: .public))")
            return nil
        }
    }

    // MARK: - Choosing

    /// H.264 only, the best of each size and frame rate.
    static func pickVideo(_ formats: [YouTubeAdaptiveFormat]) -> [YouTubeAdaptiveFormat] {
        var best: [String: YouTubeAdaptiveFormat] = [:]
        for format in formats where format.isVideo && format.codecs.hasPrefix("avc1") {
            let key = "\(format.height ?? 0)@\(format.framesPerSecond ?? 0)"
            if let current = best[key], current.bitrate >= format.bitrate { continue }
            best[key] = format
        }
        return best.values.sorted { ($0.height ?? 0, $0.framesPerSecond ?? 0) > ($1.height ?? 0, $1.framesPerSecond ?? 0) }
    }

    /// AAC-LC, never a loudness-compressed copy, one file per audio track.
    static func pickAudio(_ formats: [YouTubeAdaptiveFormat]) -> [YouTubeAdaptiveFormat] {
        var tracks: [String: YouTubeAdaptiveFormat] = [:]
        for format in formats where !format.isVideo && !format.isDRC && format.codecs.hasPrefix("mp4a.40.2") {
            let key = format.trackID ?? ""
            if let current = tracks[key], current.bitrate >= format.bitrate { continue }
            tracks[key] = format
        }
        // The video's own track first, then the rest by name.
        return tracks.values.sorted {
            if $0.isDefaultTrack != $1.isDefaultTrack { return $0.isDefaultTrack }
            return ($0.trackName ?? "") < ($1.trackName ?? "")
        }
    }

    // MARK: - Playlists

    struct Playlist: Sendable {
        var format: YouTubeAdaptiveFormat
        var url: URL
        var bandwidth: Int
    }

    private static func playlists(for formats: [YouTubeAdaptiveFormat]) async throws -> [Playlist] {
        let made = try await withThrowingTaskGroup(of: (Int, Playlist).self) { group in
            for (index, format) in formats.enumerated() {
                group.addTask {
                    let sidx = try await fetch(format.url, range: format.indexRange)
                    let segments = try SegmentIndex.segments(sidx: sidx, sidxOffset: format.indexRange.lowerBound)
                    guard !segments.isEmpty else { throw SegmentIndex.Failure("no fragments") }
                    let text = await YouTubeSurround.mediaPlaylist(uri: format.url.absoluteString, initRange: format.initRange,
                                                                   segments: segments)
                    guard let url = await LoopbackPlaylistServer.shared.publish(text) else {
                        throw YouTubeInnertubeError.unreadable
                    }
                    let bandwidth = SegmentIndex.peakBandwidth(segments) ?? format.bitrate
                    return (index, Playlist(format: format, url: url, bandwidth: bandwidth))
                }
            }
            var all: [(Int, Playlist)] = []
            for try await result in group { all.append(result) }
            return all
        }
        return made.sorted { $0.0 < $1.0 }.map(\.1)
    }

    private static func fetch(_ url: URL, range: ClosedRange<Int>) async throws -> Data {
        try YouTubeConsent.require()
        var request = URLRequest(url: url)
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw YouTubeInnertubeError.badResponse(http.statusCode)
        }
        return data
    }

    // MARK: - The master

    nonisolated static let audioGroupID = "hypnos-audio"

    /// The master playlist: each video playlist a variant, each audio
    /// playlist a rendition of one group (the video's own first, default).
    nonisolated static func master(video: [Playlist], audio: [Playlist]) -> String? {
        guard !video.isEmpty, !audio.isEmpty else { return nil }
        var lines = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-INDEPENDENT-SEGMENTS"]
        for (index, track) in audio.enumerated() {
            var attributes = YouTubeManifestComposer.AttributeList()
            attributes.set("TYPE", bare: "AUDIO")
            attributes.set("GROUP-ID", quoted: audioGroupID)
            attributes.set("NAME", quoted: (track.format.trackName ?? "Default").replacingOccurrences(of: "\"", with: "'"))
            if let language = track.format.trackID?.split(separator: ".").first.map(String.init), !language.isEmpty {
                attributes.set("LANGUAGE", quoted: language)
            }
            attributes.set("CHANNELS", quoted: String(track.format.channels ?? 2))
            attributes.set("DEFAULT", bare: index == 0 ? "YES" : "NO")
            attributes.set("AUTOSELECT", bare: "YES")
            attributes.set("URI", quoted: track.url.absoluteString)
            lines.append("#EXT-X-MEDIA:" + attributes.serialized)
        }
        let audioCodec = audio[0].format.codecs
        let audioBandwidth = audio[0].bandwidth
        for variant in video {
            var attributes = YouTubeManifestComposer.AttributeList()
            attributes.set("BANDWIDTH", bare: String(variant.bandwidth + audioBandwidth))
            attributes.set("CODECS", quoted: "\(variant.format.codecs),\(audioCodec)")
            if let width = variant.format.width, let height = variant.format.height {
                attributes.set("RESOLUTION", bare: "\(width)x\(height)")
            }
            if let rate = variant.format.framesPerSecond {
                attributes.set("FRAME-RATE", bare: String(format: "%.3f", Double(rate)))
            }
            attributes.set("VIDEO-RANGE", bare: "SDR")
            attributes.set("AUDIO", quoted: audioGroupID)
            lines.append("#EXT-X-STREAM-INF:" + attributes.serialized)
            lines.append(variant.url.absoluteString)
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

#endif
