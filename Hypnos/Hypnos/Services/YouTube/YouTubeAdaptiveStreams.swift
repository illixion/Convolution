/*
 Hypnos - an HLS master composed on the device from a video's adaptive formats
 (sideload builds only: `HYPNOS_YOUTUBE`)

 **Two sources.** The visionOS client's player answer lists the video's
 adaptive formats beside its HLS master, and `YouTubeResolver` composes them
 first (2026-11-25): YouTube builds the HLS master itself and it can be wrong
 for one video while the files are fine (`0RVDs1N39ZQ`, a day old with 21
 dubbed tracks: every audio playlist and most video ones 404, every file in
 the same answer serving whole, at any offset, as a plain `Range`). Those
 files carry no PO-token wall (the iOS client's 403 from a third of the way
 in, measured the same day). The master stays the fallback, for a live
 stream and for a composition that fails. The iOS client is the other
 source: it answers a made-for-kids video, which the visionOS client refuses
 ("This video is not available"), with the adaptive formats alone: H.264 (and VP9/AV1) video files and AAC
 audio files, each a fragmented MP4 with a `sidx` index, at plain URLs that
 need no `n` challenge and no PO token (measured 2026-11-21, Cocomelon's
 `e_04ZrNroTo`: 1080p H.264 and five audio tracks, a plain `Range` request
 with any user agent gets 206). The signed-in TV client that
 `YouTubeMobilePlayer` asks through the account's page lists the same kind
 of files, up to 4K60 HDR, once their challenges are answered.

 That is everything an HLS master needs, as it was for the surround track
 (`YouTubeSurround`): each file's `indexRange` is read, its fragments become
 byte-range segments of about six seconds in a VOD media playlist served on
 loopback, and one master names the video playlists as variants and the
 audio files as the audio group. The player then fetches the ranges from
 googlevideo itself.

 Which video: H.264 always; AV1 (HDR included) where the chip decodes it
 (M3/M5, A17 Pro and later), which reaches 4K60 HDR. A chip without AV1 has
 no software decoder for it (VideoToolbox answers -12906 even after asking
 for a supplemental one, macOS 27.2 on an M2 Max), but it has VP9, which
 YouTube serves as WebM: those files go through the on-device Matroska
 remux (`MatroskaRemuxService`, lossless, its media playlist named as the
 variant), measured 2026-11-21 on the M2 Max with the signed-in TV client's
 2160p60 VP9.2 HDR file: open in 0.18 s, 3840×2160 PQ at 60 fps, seek and
 play to the end. Each WebM is a remux session (the service keeps six), so
 VP9 is used only where it adds something: the HDR sizes from 720p up when
 the player presents HDR (then the whole ladder is HDR), else the sizes
 above H.264's 1080p. HDR variants are left out for a player that can't
 present HDR, which refuses a master that has them.
 Kids videos have no ads, so no wait.

 Pure text in, text out for the master and the playlists
 (`master(video:audio:)`), so it is testable without a network.
 */

#if HYPNOS_YOUTUBE

import AVFoundation
import DebugTrace
import Foundation
import MatroskaRemux
import Synchronization
import VideoToolbox

@MainActor
enum YouTubeAdaptiveStreams {
    /// Masters this launch composed, so the surround and refresh logic can
    /// tell them from the surround splice (also served on loopback).
    private static var composed: Set<URL> = []
    /// The upstream video formats behind each composed master, so Compute Assist
    /// can hand workers a direct `https://...googlevideo.com` URL instead of loopback.
    private static var upstreamVideos: [URL: [YouTubeAdaptiveFormat]] = [:]

    /// The composed masters (and splices of them) that came from the player
    /// answer's own files, not the iOS client's, which are the ones
    /// YouTube's own master can stand in for.
    private static var direct: Set<URL> = []

    static func isComposed(_ url: URL) -> Bool { composed.contains(url) }

    /// `url` is a master composed from the player answer's own files, a
    /// splice of one or a copy cut from either: what a failure falls back
    /// from to YouTube's own master.
    static func isDirect(_ url: URL) -> Bool { direct.contains(YouTubeRenditions.source(of: url) ?? url) }

    /// `derived` is a master cut from a composed one (the surround splice):
    /// the same files stand behind it, so Compute Assist and the expiry check
    /// still find them. It is not itself "composed": that is what tells a
    /// splice from the master it was made of.
    static func noteDerived(_ derived: URL, from master: URL) {
        if let formats = upstreamVideos[master] { upstreamVideos[derived] = formats }
        if direct.contains(master) { direct.insert(derived) }
    }

    /// A file URL behind a composed (or derived) master, whose `expire` stamp
    /// says when the master stops playing; nil for any other URL.
    static func upstreamURL(behind master: URL) -> URL? {
        upstreamVideos[master]?.first?.url
    }

    /// The best direct upstream video format behind a composed loopback master,
    /// capped at `min(preferredHeight ?? 1080, 1080)` for fast worker decoding.
    static func analysisVariant(for masterURL: URL, preferredHeight: Int?) -> YouTubeRenditions.VariantStream? {
        guard let formats = upstreamVideos[masterURL], !formats.isEmpty else { return nil }
        let cap = min(preferredHeight ?? 1080, 1080)
        let usable = formats.filter {
            let scheme = $0.url.scheme?.lowercased()
            return (scheme == "http" || scheme == "https")
                && $0.url.host != "127.0.0.1" && $0.url.host != "localhost"
                && ($0.width ?? 0) > 0 && ($0.height ?? 0) > 0
        }
        guard !usable.isEmpty else { return nil }
        let capped = usable.filter { YouTubeRenditions.sizeClass(width: $0.width!, height: $0.height!) <= cap }
        let pool = capped.isEmpty ? usable : capped
        let chosen = pool.max { a, b in
            let ah = YouTubeRenditions.sizeClass(width: a.width!, height: a.height!)
            let bh = YouTubeRenditions.sizeClass(width: b.width!, height: b.height!)
            if ah != bh { return capped.isEmpty ? ah > bh : ah < bh }
            let af = a.framesPerSecond ?? 30, bf = b.framesPerSecond ?? 30
            if af != bf { return af < bf }
            let aH264 = a.codecs.lowercased().hasPrefix("avc1") ? 1 : 0
            let bH264 = b.codecs.lowercased().hasPrefix("avc1") ? 1 : 0
            return aH264 < bH264
        }
        guard let f = chosen, let w = f.width, let h = f.height else { return nil }
        return YouTubeRenditions.VariantStream(
            url: f.url,
            width: w,
            height: h,
            sizeClass: YouTubeRenditions.sizeClass(width: w, height: h),
            framesPerSecond: Double(f.framesPerSecond ?? 30),
            codec: YouTubeRenditions.normalizedCodec(f.codecs),
            isHDR: f.videoRange != "SDR"
        )
    }

    /// The master's loopback URL for `adaptive`, or nil when it lists no
    /// video this device plays or no AAC audio or a step fails.
    ///
    /// The video's own audio track and every picture size are read now (the
    /// player needs them to start). The other audio tracks (dubs) are listed
    /// in the master but read when the player asks for one: a video can
    /// have twenty of them, and a dub that can't be read fails alone, when
    /// someone picks it, rather than holding up the picture.
    static func resolve(_ adaptive: YouTubeAdaptiveInfo, fromPlayerAnswer: Bool = false) async -> URL? {
        let video = pickVideo(adaptive.formats)
        let audio = pickAudio(adaptive.formats)
        guard !video.isEmpty, let ownTrack = audio.first else {
            AppLogger.youtube.info("No adaptive video this device plays and AAC audio to compose (\(video.count, privacy: .public) video, \(audio.count, privacy: .public) audio)")
            return nil
        }
        do {
            async let videoPlaylists = playlists(for: video)
            async let ownPlaylist = playlists(for: [ownTrack])
            let dubs = await dubPlaylists(for: Array(audio.dropFirst()))
            let (videos, own) = try await (videoPlaylists, ownPlaylist)
            guard let text = master(video: videos, audio: own + dubs),
                  let url = await LoopbackPlaylistServer.shared.publish(text) else { return nil }
            composed.insert(url)
            if fromPlayerAnswer { direct.insert(url) }
            upstreamVideos[url] = video
            AppLogger.youtube.info("Composed an HLS master from adaptive formats: \(videos.count, privacy: .public) sizes (\(Set(videos.map { String($0.codecs.prefix(4)) }).sorted().joined(separator: ", "), privacy: .public)), \(own.count + dubs.count, privacy: .public) audio tracks (\(dubs.count, privacy: .public) read on demand)")
            return url
        } catch {
            AppLogger.youtube.error("Couldn't compose the adaptive streams: \(error.localizedDescription) (\(error.logCode, privacy: .public))")
            return nil
        }
    }

    // MARK: - Choosing

    /// One of each size and frame rate: H.264, AV1 where the chip decodes
    /// it, VP9 (through the remux) where neither reaches; HDR over SDR (when
    /// the player presents HDR), AV1 over H.264, then the higher bit rate.
    static func pickVideo(_ formats: [YouTubeAdaptiveFormat]) -> [YouTubeAdaptiveFormat] {
        pickVideo(formats, decodesAV1: decodesAV1, presentsHDR: AVPlayer.eligibleForHDRPlayback)
    }

    /// This chip decodes AV1 in hardware. `youtube.decodesAV1` overrides it,
    /// to try a chip without it (an iPhone 15 or older, an Apple TV, an M2
    /// Mac or Vision Pro) on one that has it.
    static var decodesAV1: Bool {
        HypnosDefaults.store.object(forKey: "youtube.decodesAV1") as? Bool
            ?? VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
    }

    /// Most WebM files composed at once (each is a remux session).
    nonisolated static let maximumWebMVariants = 4

    nonisolated static func pickVideo(_ formats: [YouTubeAdaptiveFormat], decodesAV1: Bool, presentsHDR: Bool) -> [YouTubeAdaptiveFormat] {
        let usable = formats.filter { $0.isVideo && ($0.videoRange == "SDR" || presentsHDR) }
        func isVP9(_ format: YouTubeAdaptiveFormat) -> Bool { format.isWebM && format.codecs.hasPrefix("vp9") }
        func rank(_ format: YouTubeAdaptiveFormat) -> (Int, Int, Int) {
            (format.videoRange == "SDR" ? 0 : 1, format.codecs.hasPrefix("av01") ? 1 : 0, format.bitrate)
        }
        func best(_ list: [YouTubeAdaptiveFormat]) -> [YouTubeAdaptiveFormat] {
            var best: [String: YouTubeAdaptiveFormat] = [:]
            for format in list {
                let key = "\(format.height ?? 0)@\(format.framesPerSecond ?? 0)"
                if let current = best[key], rank(current) >= rank(format) { continue }
                best[key] = format
            }
            return best.values.sorted { ($0.height ?? 0, $0.framesPerSecond ?? 0) > ($1.height ?? 0, $1.framesPerSecond ?? 0) }
        }
        if decodesAV1 {
            // The sizes H.264 and AV1 reach, then VP9 (the remux) for any size
            // above them that only VP9 has, as a chip without AV1 gets it.
            let native = best(usable.filter { !$0.isWebM && ($0.codecs.hasPrefix("avc1") || $0.codecs.hasPrefix("av01")) })
            let reach = native.map { min($0.width ?? 0, $0.height ?? 0) }.max() ?? 0
            let above = best(usable.filter { isVP9($0) && min($0.width ?? 0, $0.height ?? 0) > reach })
            return Array(above.prefix(maximumWebMVariants)) + native
        }
        let hdrVP9 = usable.filter { isVP9($0) && $0.videoRange != "SDR" && min($0.width ?? 0, $0.height ?? 0) >= 720 }
        if !hdrVP9.isEmpty {
            return Array(best(hdrVP9).prefix(maximumWebMVariants))
        }
        let avc = usable.filter { !$0.isWebM && $0.codecs.hasPrefix("avc1") }
        let avcTop = avc.map { min($0.width ?? 0, $0.height ?? 0) }.max() ?? 0
        let larger = best(usable.filter { isVP9($0) && $0.videoRange == "SDR" && min($0.width ?? 0, $0.height ?? 0) > avcTop })
        return Array(larger.prefix(maximumWebMVariants)) + best(avc)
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
        /// The CODECS the playlist plays as (a remuxed WebM's own `vp09…`).
        var codecs: String
    }

    private static func playlists(for formats: [YouTubeAdaptiveFormat]) async throws -> [Playlist] {
        let made = try await withThrowingTaskGroup(of: (Int, Playlist).self) { group in
            for (index, format) in formats.enumerated() {
                group.addTask {
                    if format.isWebM {
                        // The remux reads the file's Cues itself and serves
                        // fMP4 segments of it from loopback.
                        guard let url = await MatroskaRemuxService.shared.playlistURL(for: format.url, fileName: "video.webm", form: .muxed),
                              let summary = MatroskaRemuxService.shared.session(for: format.url)?.summary else {
                            throw YouTubeInnertubeError.unreadable
                        }
                        return (index, Playlist(format: format, url: url, bandwidth: format.bitrate, codecs: summary.video.codecs))
                    }
                    let (text, bandwidth) = try await mediaPlaylist(for: format)
                    guard let url = await LoopbackPlaylistServer.shared.publish(text) else {
                        throw YouTubeInnertubeError.unreadable
                    }
                    return (index, Playlist(format: format, url: url, bandwidth: bandwidth, codecs: format.codecs))
                }
            }
            var all: [(Int, Playlist)] = []
            for try await result in group { all.append(result) }
            return all
        }
        return made.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// A file's media playlist (its fragments as byte-range segments) and its
    /// peak bit rate, from the `sidx` the format names.
    private static func mediaPlaylist(for format: YouTubeAdaptiveFormat) async throws -> (text: String, bandwidth: Int) {
        let sidx = try await fetch(format.url, range: format.indexRange)
        let segments = try SegmentIndex.segments(sidx: sidx, sidxOffset: format.indexRange.lowerBound)
        guard !segments.isEmpty else { throw SegmentIndex.Failure("no fragments") }
        let text = YouTubeSurround.mediaPlaylist(uri: format.url.absoluteString, initRange: format.initRange, segments: segments)
        return (text, SegmentIndex.peakBandwidth(segments) ?? format.bitrate)
    }

    /// The dubbed tracks as renditions whose playlists are made on request:
    /// `<folder>/<n>.m3u8` reads track n's index when the player first asks.
    /// A failed read answers 404 and is tried again on the next request.
    private static func dubPlaylists(for formats: [YouTubeAdaptiveFormat]) async -> [Playlist] {
        guard !formats.isEmpty else { return [] }
        let made = Mutex<[Int: String]>([:])
        let folder = await LoopbackHTTPServer.shared.register(prefix: "yt-audio-\(UUID().uuidString)") { path in
            guard let index = path.split(separator: ".").first.flatMap({ Int($0) }), formats.indices.contains(index) else { return nil }
            var text = made.withLock { $0[index] }
            if text == nil {
                do {
                    text = try await mediaPlaylist(for: formats[index]).text
                    made.withLock { $0[index] = text }
                } catch {
                    AppLogger.youtube.error("Couldn't read a dubbed track's index: \(error.localizedDescription) (\(error.logCode, privacy: .public))")
                    return nil
                }
            }
            return text.map { .init(contentType: "application/vnd.apple.mpegurl", body: Data($0.utf8)) }
        }
        guard let folder else {
            AppLogger.youtube.error("Couldn't serve the dubbed tracks on loopback; they are left out")
            return []
        }
        return formats.enumerated().map { index, format in
            Playlist(format: format, url: folder.appendingPathComponent("\(index).m3u8"),
                     bandwidth: format.bitrate, codecs: format.codecs)
        }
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
            // The video's own track plays; a dub is listed in the audio menu
            // but never chosen for the system's language, which would play
            // it in place of the original.
            attributes.set("DEFAULT", bare: index == 0 ? "YES" : "NO")
            attributes.set("AUTOSELECT", bare: index == 0 ? "YES" : "NO")
            attributes.set("URI", quoted: track.url.absoluteString)
            lines.append("#EXT-X-MEDIA:" + attributes.serialized)
        }
        let audioCodec = audio[0].codecs
        let audioBandwidth = audio[0].bandwidth
        // AVPlayer starts on the first variant listed: the largest up to
        // 1080p, so a 4K stream's first segment (~30 MB of VP9) isn't what
        // the picture waits for; it steps up from there.
        let shortSide = { (playlist: Playlist) in min(playlist.format.width ?? 0, playlist.format.height ?? 0) }
        var ordered = video
        if let start = video.firstIndex(where: { shortSide($0) <= 1080 }), start > 0 {
            ordered.insert(ordered.remove(at: start), at: 0)
        }
        for variant in ordered {
            var attributes = YouTubeManifestComposer.AttributeList()
            attributes.set("BANDWIDTH", bare: String(variant.bandwidth + audioBandwidth))
            attributes.set("CODECS", quoted: "\(variant.codecs),\(audioCodec)")
            if let width = variant.format.width, let height = variant.format.height {
                attributes.set("RESOLUTION", bare: "\(width)x\(height)")
            }
            if let rate = variant.format.framesPerSecond {
                attributes.set("FRAME-RATE", bare: String(format: "%.3f", Double(rate)))
            }
            attributes.set("VIDEO-RANGE", bare: variant.format.videoRange)
            attributes.set("AUDIO", quoted: audioGroupID)
            lines.append("#EXT-X-STREAM-INF:" + attributes.serialized)
            lines.append(variant.url.absoluteString)
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

#endif
