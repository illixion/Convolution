/*
 Hypnos - Downloading a YouTube video to the device (sideload builds only: `HYPNOS_YOUTUBE`)

 Asked first, like every whole-file download (`DownloadOffer`): the sheet
 lists the video sizes the player answer offers, highest first, with an
 estimated size, and starts nothing until "Download" is pressed.

 **Video and sound are separate files**, as they are for playback: the
 picture is the chosen rendition's own file (H.264, and AV1 where the chip
 decodes it, so 4K where YouTube has it; never a re-encode) and the sound is
 always the best AAC track YouTube lists for the video's own language,
 whatever size is chosen. Both are fetched in 8 MB `Range` pieces (an
 unbroken request is throttled), then joined without re-encoding into one MP4
 by an AVFoundation passthrough export, under Documents/Videos/YouTube, where
 the Local library and the Files app find it.

 Not offered: live streams, and sizes that exist only as VP9/WebM (AVFoundation
 can't put those in an MP4 without the Matroska remux; they play but aren't
 saved). The account's own page and the backend aren't used: only the
 device client's and the iOS client's plain URLs.
 */

#if HYPNOS_YOUTUBE

import AVFoundation
import DebugTrace
import Foundation

@MainActor
enum YouTubeDownload {
    struct Plan {
        var info: YouTubePlayerInfo
        var videos: [YouTubeAdaptiveFormat]
        var audio: YouTubeAdaptiveFormat
    }

    enum Failure: LocalizedError {
        case unavailable(String)
        var errorDescription: String? {
            switch self {
            case .unavailable(let reason): reason
            }
        }
    }

    /// The renditions that can be saved, best first, and the sound that goes with them.
    static func plan(for id: YouTubeVideoID) async throws -> Plan {
        try YouTubeConsent.require()
        var info = try await YouTubeInnertube.shared.player(id)
        var formats = info.adaptiveFormats
        if info.status != "OK" || formats.isEmpty {
            // What the visionOS client refuses (made for kids), the iOS client lists.
            let adaptive = try await YouTubeInnertube.shared.adaptiveStreams(id)
            guard adaptive.info.status == "OK" else {
                throw Failure.unavailable(info.reason ?? String(localized: "YouTube didn't offer this video for download.", comment: "YouTube download error"))
            }
            info = adaptive.info
            formats = adaptive.formats
        }
        guard !info.isLive else {
            throw Failure.unavailable(String(localized: "A live stream can't be downloaded.", comment: "YouTube download error"))
        }
        let videos = YouTubeAdaptiveStreams.pickVideo(formats).filter { !$0.isWebM }
        guard !videos.isEmpty, let audio = YouTubeAdaptiveStreams.pickAudio(formats).first else {
            throw Failure.unavailable(String(localized: "YouTube didn't list a size of this video that can be saved to the device.", comment: "YouTube download error"))
        }
        return Plan(info: info, videos: videos, audio: audio)
    }

    static func label(for format: YouTubeAdaptiveFormat) -> String {
        let size = format.height ?? 0
        let rate = (format.framesPerSecond ?? 0) > 30 ? "\(format.framesPerSecond ?? 0)" : ""
        let base = size >= 2160 ? "4K" : "\(size)p"
        return base + rate + (format.videoRange == "SDR" ? "" : " HDR")
    }

    // MARK: The question

    static func offer(for id: YouTubeVideoID, title: String?) -> DownloadOffer {
        let name = title ?? String(localized: "This video", comment: "YouTube download offer title")
        // The answer is read once for the choices and kept for the start.
        let cache = PlanBox()
        return DownloadOffer(
            title: name,
            purpose: String(localized: "to keep on this device", comment: "Download offer purpose"),
            note: String(localized: "The sound is always the best quality YouTube has; the quality only sets the picture.", comment: "YouTube download offer"),
            loadChoices: {
                let plan = try await plan(for: id)
                cache.plan = plan
                let seconds = plan.info.lengthSeconds
                return plan.videos.map { format in
                    DownloadChoice(
                        id: String(format.itag), title: label(for: format),
                        detail: format.codecs.hasPrefix("av01") ? "AV1" : "H.264",
                        bytes: DownloadChoice.estimate(bitsPerSecond: format.bitrate + plan.audio.bitrate, seconds: seconds),
                        isEstimate: true)
                }
            },
            start: { choice in
                guard let plan = cache.plan, let format = plan.videos.first(where: { String($0.itag) == choice.id }) else { return }
                start(plan: plan, video: format, title: name, id: id)
            })
    }

    private final class PlanBox: @unchecked Sendable { var plan: Plan? }

    // MARK: The download

    static func start(plan: Plan, video: YouTubeAdaptiveFormat, title: String, id: YouTubeVideoID) {
        let center = TransferCenter.shared
        let cancelled = CancelFlag()
        let transferID = center.begin(
            id: "youtube:\(id.rawValue)", title: title,
            detail: String(localized: "Downloading", comment: "Download status"),
            retry: { start(plan: plan, video: video, title: title, id: id) },
            cancel: { cancelled.cancel() })
        let task = Task { @MainActor in
            do {
                let file = try await run(plan: plan, video: video, title: title, cancelled: cancelled) { fraction, detail in
                    center.update(transferID, fraction: fraction, detail: detail)
                }
                AppLogger.youtube.info("Downloaded a YouTube video, \(label(for: video), privacy: .public)")
                _ = file
                center.finish(transferID)
            } catch is CancellationError {
                center.finish(transferID)
            } catch {
                AppLogger.youtube.error("YouTube download failed: \(error.localizedDescription) (\(error.logCode, privacy: .public))")
                center.fail(transferID, message: error.localizedDescription)
            }
        }
        cancelled.onCancel = { task.cancel() }
    }

    private final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        var onCancel: (@Sendable () -> Void)?
        var isCancelled: Bool { lock.withLock { flag } }
        func cancel() {
            lock.withLock { flag = true }
            onCancel?()
        }
    }

    private static func run(plan: Plan, video: YouTubeAdaptiveFormat, title: String, cancelled: CancelFlag,
                            progress: @escaping @MainActor (Double?, String?) -> Void) async throws -> URL {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("YouTubeDownload-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let videoFile = work.appendingPathComponent("video.mp4")
        let audioFile = work.appendingPathComponent("audio.m4a")
        // Sizes first, so one bar covers both files.
        async let videoSize = totalBytes(of: video.url)
        async let audioSize = totalBytes(of: plan.audio.url)
        let sizes = try await (videoSize, audioSize)
        let total = Double(sizes.0 + sizes.1)

        var done: Int64 = 0
        try await fetch(video.url, size: sizes.0, to: videoFile) { bytes in
            done = bytes
            progress(min(0.95, Double(bytes) / total * 0.95), String(localized: "Downloading the picture", comment: "Download status"))
        }
        let base = done
        try await fetch(plan.audio.url, size: sizes.1, to: audioFile) { bytes in
            progress(min(0.95, Double(base + bytes) / total * 0.95), String(localized: "Downloading the sound", comment: "Download status"))
        }
        try Task.checkCancellation()

        progress(0.96, String(localized: "Combining picture and sound", comment: "Download status"))
        let folder = LocalMediaSource.documentsDirectory.appendingPathComponent("Videos/YouTube", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = unusedURL(in: folder, stem: "\(safeName(title)) [\(label(for: video))]", ext: "mp4")
        try await mux(video: videoFile, audio: audioFile, to: destination)
        progress(1, nil)
        return destination
    }

    // MARK: Pieces

    private static let pieceBytes: Int64 = 8 * 1024 * 1024

    private static func totalBytes(of url: URL) async throws -> Int64 {
        var request = URLRequest(url: url)
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 206 || http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        if let range = http.value(forHTTPHeaderField: "Content-Range"), let total = range.split(separator: "/").last.flatMap({ Int64($0) }) {
            return total
        }
        guard http.expectedContentLength > 1 else { throw URLError(.badServerResponse) }
        return http.expectedContentLength
    }

    private static func fetch(_ url: URL, size: Int64, to file: URL, progress: @escaping @MainActor (Int64) -> Void) async throws {
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        var offset: Int64 = 0
        while offset < size {
            try Task.checkCancellation()
            let end = min(offset + pieceBytes, size) - 1
            var request = URLRequest(url: url)
            request.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
            request.timeoutInterval = 60
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 206, !data.isEmpty else { throw URLError(.badServerResponse) }
            try handle.write(contentsOf: data)
            offset += Int64(data.count)
            progress(offset)
        }
    }

    /// Picture and sound into one MP4, neither re-encoded.
    private static func mux(video: URL, audio: URL, to destination: URL) async throws {
        let videoAsset = AVURLAsset(url: video)
        let audioAsset = AVURLAsset(url: audio)
        guard let sourceVideo = try await videoAsset.loadTracks(withMediaType: .video).first,
              let sourceAudio = try await audioAsset.loadTracks(withMediaType: .audio).first else {
            throw Failure.unavailable(String(localized: "The downloaded files couldn't be read.", comment: "YouTube download error"))
        }
        let videoDuration = try await videoAsset.load(.duration)
        let audioDuration = try await audioAsset.load(.duration)
        let length = CMTimeMinimum(videoDuration, audioDuration)
        let composition = AVMutableComposition()
        let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        try videoTrack?.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: sourceVideo, at: .zero)
        try audioTrack?.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: sourceAudio, at: .zero)
        videoTrack?.preferredTransform = try await sourceVideo.load(.preferredTransform)
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw Failure.unavailable(String(localized: "This device can't combine the picture and sound.", comment: "YouTube download error"))
        }
        try? FileManager.default.removeItem(at: destination)
        try await session.export(to: destination, as: .mp4)
    }

    private static func safeName(_ title: String) -> String {
        let cleaned = title.unicodeScalars
            .map { "/:\\?*\"<>|".unicodeScalars.contains($0) || CharacterSet.controlCharacters.contains($0) ? "-" : String($0) }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String((cleaned.isEmpty ? "YouTube video" : cleaned).prefix(120))
    }

    private static func unusedURL(in folder: URL, stem: String, ext: String) -> URL {
        var url = folder.appendingPathComponent("\(stem).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(stem) (\(n)).\(ext)")
            n += 1
        }
        return url
    }
}

#endif
