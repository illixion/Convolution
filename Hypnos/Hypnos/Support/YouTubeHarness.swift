/*
 Hypnos - YouTube: end-to-end harness (macOS, DEBUG, sideload builds only)

 Runs the YouTube pieces against the real YouTube, headless, and prints one
 `HARNESS:` line per check, then exits. The video window itself can't be
 clicked from a script, so this covers what sits behind its buttons:

     Hypnos.app/Contents/MacOS/Hypnos -UITest \
         -UITestDefault youtube.consentGranted=1 \
         -YouTubeHarness kids=<id> live=<id> vod=<id> [surround=<id>] [channel=<UC id>] [out=<folder>] [seek=<s>] [play=<s>]

 - **kids / live / vod**: `YouTubeResolver.resolve`, which source answered,
   then the stream through an `AVPlayer` for a few seconds: time must
   advance and frames must arrive from an `AVPlayerItemVideoOutput`.
 - **vod**: the details (`PlayerDetails.youTube`: channel, date, views,
   description, tappable timestamps), `YouTubeInnertube.watchNext` (the
   autoplay candidate and the related list), and the hide-channel filter
   against that list.
 - **channel**: `YouTubeInnertube.channel` (header, Latest and Popular
   videos, a continuation).
 - **out**: PNGs of the panel's two tabs and the Up Next card, drawn from
   the data above (thumbnails don't load in an `ImageRenderer`).
 - **surround**: the video resolved, the 5.1 track spliced in the way the
   player does (`YouTubeSurroundSwap`, which waits out YouTube's pre-roll,
   so allow 30 s: `play=30`), then played: the decoded audio must be 6
   channels and the clock must advance. Use a video that has 5.1.
 - **play**: how long the first play runs (7 s by default).
 - **seek**: after the first play, a seek to that many seconds and 10 s more
   (for the page stream: the page has to go there).

 Point it at real, public videos only; it sends nothing but what the app
 itself sends (signed out), and removes the channel it hides when done.
 */

#if DEBUG && os(macOS) && HYPNOS_YOUTUBE

import AppKit
import AVFoundation
import Foundation
import SwiftUI

enum YouTubeHarness {
    private static let launchFlag = "-YouTubeHarness"

    static func runIfRequested() {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: launchFlag) else { return }
        var options: [String: String] = [:]
        for argument in arguments[(flag + 1)...].prefix(while: { !$0.hasPrefix("-") }) {
            let parts = argument.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { options[parts[0]] = parts[1] }
        }
        Task { @MainActor in
            await run(options)
            log("done")
            exit(0)
        }
    }

    private static func log(_ line: String) {
        print("HARNESS: \(line)")
        fflush(stdout)
    }

    @MainActor
    private static func run(_ options: [String: String]) async {
        let out = options["out"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
        log("output folder \(out.path)")
        for (label, key) in [("kids", "kids"), ("live", "live"), ("vod", "vod"), ("surround", "surround")] {
            guard let raw = options[key], let id = YouTubeVideoID(raw) else { continue }
            log("== \(label) \(id.rawValue)")
            await play(label, id, seconds: options["play"].flatMap(Double.init) ?? 7, seek: options["seek"].flatMap(Double.init),
                       surround: label == "surround")
        }
        var related: [YouTubeVideoSummary] = []
        var details: PlayerDetails?
        if let raw = options["vod"], let id = YouTubeVideoID(raw) {
            details = await checkDetails(id)
            related = await checkNext(id)
        }
        await checkDescriptionLinks()
        if let raw = options["channel"] { await checkChannel(raw) }
        render(out: out, details: details, related: related)
    }

    // MARK: Playing

    @MainActor
    private static func play(_ label: String, _ id: YouTubeVideoID, seconds: Double, seek: Double?, surround: Bool = false) async {
        let started = ContinuousClock.now
        let resolution: YouTubeResolution
        do {
            resolution = try await YouTubeResolver.resolve(id)
        } catch {
            log("\(label): resolve FAILED: \(error.localizedDescription)")
            return
        }
        let took = (ContinuousClock.now - started).formatted(.units(allowed: [.seconds, .milliseconds], width: .narrow))
        let video = resolution.video
        log("\(label): source=\(resolution.source.rawValue) live=\(resolution.isLive) duration=\(video.duration.map { String(Int($0)) } ?? "nil") title=\(video.title ?? "-") in \(took) host=\(video.streamURL.host ?? "-")")
        if let text = await YouTubeRenditions.playlistText(at: video.streamURL) {
            let renditions = YouTubeRenditions.parse(master: text)
            log("\(label): master \(text.contains("#EXT-X-STREAM-INF") ? "yes" : "no"), renditions \(renditions.map(\.title).joined(separator: ", ")), audio renditions \(text.components(separatedBy: "#EXT-X-MEDIA:TYPE=AUDIO").count - 1)")
        }
        var streamURL = video.streamURL
        if surround {
            let began = ContinuousClock.now
            guard let spliced = await YouTubeSurroundSwap.surroundMaster(for: video, playing: streamURL) else {
                log("\(label): FAIL (no surround master: the video has no 5.1, or a step failed; see the app's log)")
                return
            }
            streamURL = spliced
            let text = await YouTubeRenditions.playlistText(at: spliced) ?? ""
            let groups = text.components(separatedBy: .newlines).filter { $0.hasPrefix("#EXT-X-MEDIA:") && $0.contains("TYPE=AUDIO") }
            log("\(label): surround master after \((ContinuousClock.now - began).formatted(.units(allowed: [.seconds], width: .narrow))), \(groups.count) audio renditions, \(groups.filter { $0.contains("DEFAULT=YES") }.count) default, CODECS \(text.components(separatedBy: .newlines).first { $0.hasPrefix("#EXT-X-STREAM-INF") }.map { String($0.drop { $0 != "\"" }.prefix(48)) } ?? "-")")
        }
        let item = AVPlayerItem(url: streamURL)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        item.add(output)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.play()
        var frames = 0
        var first: Double?
        var last: Double = 0
        var firstFrameAt: Duration?
        let begin = ContinuousClock.now
        var stalls = 0
        var wasWaiting = false
        while ContinuousClock.now - begin < .seconds(seconds) {
            try? await Task.sleep(for: .milliseconds(40))
            let time = output.itemTime(forHostTime: CACurrentMediaTime())
            if output.hasNewPixelBuffer(forItemTime: time), output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) != nil {
                frames += 1
                if firstFrameAt == nil { firstFrameAt = ContinuousClock.now - begin }
            }
            let now = player.currentTime().seconds
            if now.isFinite {
                if first == nil, now > 0 || frames > 0 { first = now }
                last = now
            }
            let waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate && frames > 0
            if waiting, !wasWaiting { stalls += 1 }
            wasWaiting = waiting
        }
        let advanced = last - (first ?? last)
        let duration = item.duration.seconds
        let status = item.status == .failed ? "FAILED \(item.error?.localizedDescription ?? "")" : "ok"
        let variantSize = item.presentationSize
        log("\(label): played \(Int(seconds)) s → \(stalls) stalls, time advanced \(String(format: "%.1f", advanced)) s, \(frames) frames, first frame after \(firstFrameAt.map { $0.formatted(.units(allowed: [.seconds, .milliseconds], width: .narrow)) } ?? "never"), picture \(Int(variantSize.width))×\(Int(variantSize.height)), item duration \(duration.isFinite ? String(Int(duration)) : "indefinite"), item \(status)")
        // The audio as decoded: codec and channels of each audio track the item plays.
        var audio: [String] = []
        var channels = 0
        for track in item.tracks where track.assetTrack?.mediaType == .audio {
            for description in track.assetTrack?.formatDescriptions as? [CMFormatDescription] ?? [] {
                let basic = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee
                let count = Int(basic?.mChannelsPerFrame ?? 0)
                channels = max(channels, count)
                audio.append("\(fourCC(CMFormatDescriptionGetMediaSubType(description))) \(count)ch")
            }
        }
        log("\(label): audio \(audio.isEmpty ? "none reported" : audio.joined(separator: ", "))")
        let verdict = frames > 20 && advanced > seconds * 0.5 && (!surround || channels == 6) ? "PASS" : "FAIL"
        log("\(label): \(verdict) (frames arrive and the clock advances\(surround ? ", audio is 6-channel" : ""))")
        if let seek {
            let asked = ContinuousClock.now
            await player.seek(to: CMTime(seconds: seek, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .positiveInfinity)
            player.play()
            var seekFrames = 0
            var landed: Double?
            var reached: Duration?
            var end: Double = 0
            while ContinuousClock.now - asked < .seconds(45), seekFrames < 300 {
                try? await Task.sleep(for: .milliseconds(40))
                let time = output.itemTime(forHostTime: CACurrentMediaTime())
                if output.hasNewPixelBuffer(forItemTime: time), output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) != nil {
                    seekFrames += 1
                    if reached == nil { reached = ContinuousClock.now - asked; landed = player.currentTime().seconds }
                }
                end = player.currentTime().seconds
                if let reached, ContinuousClock.now - asked > reached + .seconds(10) { break }
            }
            let took = reached.map { $0.formatted(.units(allowed: [.seconds, .milliseconds], width: .narrow)) } ?? "never"
            log("\(label): seek to \(Int(seek)) s → first frame after \(took) at \(String(format: "%.1f", landed ?? -1)) s, then \(seekFrames) frames to \(String(format: "%.1f", end)) s, item \(item.status == .failed ? "FAILED \(item.error?.localizedDescription ?? "")" : "ok")")
            log("\(label): seek \(seekFrames > 100 && abs((landed ?? -100) - seek) < 6 && end - (landed ?? end) > 5 ? "PASS" : "FAIL")")
        }
        player.pause()
    }

    private static func fourCC(_ code: FourCharCode) -> String {
        String(bytes: [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }, encoding: .macOSRoman) ?? String(code)
    }

    // MARK: Details, Up Next

    @MainActor
    private static func checkDetails(_ id: YouTubeVideoID) async -> PlayerDetails? {
        let video = YouTubeResolver.makeVideo(id: id, info: nil, streamURL: URL(string: "https://example.invalid/")!)
        guard let details = await PlayerDetails.youTube(id, video: video) else {
            log("details: FAIL (nothing returned)")
            return nil
        }
        let links = details.overviewAttributed.map { attributed in
            attributed.runs.compactMap(\.link).filter { $0.scheme == YouTubeDescription.seekScheme }.count
        } ?? 0
        let urls = details.overviewAttributed.map { attributed in
            attributed.runs.compactMap(\.link).filter { $0.scheme == "https" || $0.scheme == "http" }.count
        } ?? 0
        log("details: title=\(details.title) | channel=\(details.context ?? "-") | subtitle=\(details.subtitle ?? "-") | facts=\(details.facts) | description \(details.overview?.count ?? 0) chars, \(urls) links, \(links) timestamps | rows \(details.rows.map(\.label))")
        log("details: \(details.overview?.isEmpty == false && details.context != nil ? "PASS" : "FAIL")")
        return details
    }

    @MainActor
    private static func checkNext(_ id: YouTubeVideoID) async -> [YouTubeVideoSummary] {
        do {
            var next = try await YouTubeInnertube.shared.watchNext(id)
            if let autoplay = next.autoplay, !next.related.contains(where: { $0.id == autoplay }) {
                let pick = try await YouTubeInnertube.shared.summary(of: autoplay)
                log("next: autoplay \(autoplay.rawValue) wasn't in the list; asked for it: \(pick?.title.prefix(40) ?? "nil") | \(pick?.author ?? "-") | \(pick?.viewCountText ?? "-")")
                if let pick { next.related.insert(pick, at: 0) }
            }
            let withIDs = next.related.filter { $0.channelID != nil }.count
            let withViews = next.related.filter { $0.viewCountText != nil }.count
            log("next: \(next.related.count) related, autoplay=\(next.autoplay?.rawValue ?? "none"), \(withIDs) with channel id, \(withViews) with views")
            for video in next.related.prefix(3) {
                log("next:   \(video.id.rawValue) | \(video.title.prefix(50)) | \(video.author ?? "-") | \(video.viewCountText ?? "-") | \(video.publishedText ?? "-") | \(video.lengthText ?? "-")")
            }
            log("next: \(next.related.count >= 5 ? "PASS" : "FAIL")")

            // Hiding a channel drops it from the list, by id and by name; then it is put back.
            if let target = next.related.first(where: { $0.author != nil }), let name = target.author {
                let blocked = YouTubeBlockedChannels.shared
                let beforeCount = blocked.filtered(next.related).count
                blocked.block(channelID: target.channelID, name: name)
                let after = blocked.filtered(next.related)
                let byName = blocked.isBlocked(channelID: nil, name: name.uppercased())
                log("hide: \"\(name)\" → \(beforeCount) → \(after.count) videos, none left from it: \(!after.contains { $0.author == name }), matches by name alone: \(byName)")
                if let channel = blocked.channels.first(where: { $0.name == name }) { blocked.unblock(channel) }
                log("hide: unhidden again, list back to \(blocked.filtered(next.related).count): \(blocked.filtered(next.related).count == beforeCount ? "PASS" : "FAIL")")
            }
            return next.related
        } catch {
            log("next: FAIL \(error.localizedDescription)")
            return []
        }
    }

    @MainActor
    private static func checkDescriptionLinks() async {
        let text = "Intro\n0:00 Start\n1:05 Second part\n1:02:03 Long\nSee https://example.com/a?b=1 for 12:99 and 1:2 and v1:30:99\nbit.ly/x"
        let attributed = YouTubeDescription.attributed(text)
        let seeks = attributed.runs.compactMap(\.link).compactMap { YouTubeDescription.seekSeconds($0) }
        let urls = attributed.runs.compactMap(\.link).filter { $0.scheme == "https" }
        let expectedSeeks: [Double] = [0, 65, 3723]
        log("description links: seeks \(seeks) urls \(urls.map(\.absoluteString)) → \(seeks == expectedSeeks && urls.map(\.absoluteString) == ["https://example.com/a?b=1", "https://bit.ly/x"] ? "PASS" : "FAIL")")
    }

    // MARK: Channel

    @MainActor
    private static func checkChannel(_ raw: String) async {
        do {
            let search = try await YouTubeInnertube.shared.search("mark rober")
            log("search: \(search.results.count) videos, \(search.channels.count) channels \(search.channels.prefix(3).map { "\($0.name) \($0.handle ?? "-") \($0.subscriberText ?? "-")" })")
            for video in search.results.prefix(3) {
                log("search:   \(video.title.prefix(50)) | \(video.author ?? "-") | \(video.viewCountText ?? "-") | \(video.publishedText ?? "-") | channelID \(video.channelID ?? "-")")
            }
            let titlesHoldChannel = search.results.filter { video in video.author.map { video.title.hasSuffix($0) } ?? false }.count
            log("search: \(search.channels.isEmpty || search.results.isEmpty ? "FAIL" : "PASS") (channels found; \(titlesHoldChannel) titles end with their channel name)")

            let page = try await YouTubeInnertube.shared.channel(raw)
            log("channel: \(page.channel.name) | \(page.channel.handle ?? "-") | \(page.channel.subscriberText ?? "-") | \(page.videoCountText ?? "-") | description \(page.description?.count ?? 0) chars | sorts \(page.sorts.map(\.title)) | \(page.videos.count) videos, more: \(page.continuation != nil)")
            for video in page.videos.prefix(3) {
                log("channel:   \(video.title.prefix(46)) | \(video.author ?? "-") | \(video.viewCountText ?? "-") | \(video.publishedText ?? "-") | \(video.lengthText ?? "-")")
            }
            var popular: [YouTubeVideoSummary] = []
            if let sort = page.sorts.first(where: { $0.title == "Popular" }) {
                let result = try await YouTubeInnertube.shared.channelVideos(continuation: sort.token, channel: page.channel)
                popular = result.videos
                log("channel: Popular → \(result.videos.count) videos, first \(result.videos.first?.title.prefix(40) ?? "-"), differs from Latest: \(result.videos.first?.id != page.videos.first?.id)")
            }
            var more = 0
            if let next = page.continuation {
                let result = try await YouTubeInnertube.shared.channelVideos(continuation: next, channel: page.channel)
                more = result.videos.count
                let overlap = Set(result.videos.map(\.id)).intersection(page.videos.map(\.id)).count
                log("channel: next page \(more) videos, \(overlap) repeated")
            }
            log("channel: \(page.videos.count >= 10 && popular.count >= 10 && more > 0 && page.videos.allSatisfy { $0.viewCountText != nil } ? "PASS" : "FAIL")")
        } catch {
            log("channel: FAIL \(error.localizedDescription)")
        }
    }

    // MARK: Rendering

    @MainActor
    private static func render(out: URL, details: PlayerDetails?, related: [YouTubeVideoSummary]) {
        func png<V: View>(_ name: String, _ view: V) {
            let renderer = ImageRenderer(content: view
                .padding(16)
                .frame(width: 440)
                .background(Color(white: 0.14))
                .environment(\.colorScheme, .dark))
            renderer.scale = 2
            guard let image = renderer.cgImage,
                  let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                log("render \(name): FAILED")
                return
            }
            let file = out.appendingPathComponent(name)
            try? data.write(to: file)
            log("render \(name): \(file.path)")
        }
        png("youtube-description.png", YouTubeDescriptionBlock(details: details, onSeek: { _ in }))
        png("youtube-upnext.png", YouTubeUpNextList(related: Array(related.prefix(6)), upNextID: related.first?.id,
                                                      play: { _ in }, hide: { _ in }))
        if let first = related.first {
            png("youtube-card.png", YouTubeUpNextCard(video: first, seconds: 5, playNow: {}, cancel: {}))
        }
    }
}

#endif
