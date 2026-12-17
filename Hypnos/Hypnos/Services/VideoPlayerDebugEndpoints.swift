/*
 Hypnos - the video windows' native players on the debug server

 `GET /videoAudio` reports, per video window playing through the native
 renderer, what its AVPlayer is actually doing with sound: the item's
 status, the audio track's codec and channel count as decoded, the audible
 option the stream selected, and the spatial-audio experience in force. The
 spatial-audio policy (`applySpatialAudioPolicy(for:)` in RAVEMedia) decides
 from probes that can miss a stream; this is what to compare it against.
 Nothing personal: no titles, URLs or hosts, only whether the source is
 loopback. The Audio menu is described by where each entry came from and
 what labels it (language, the stream's own name, or only its number), not
 by its text; `videoAudioTrack` picks one, as the menu would.
 */

import AVFoundation
import CoreMedia
import DebugTrace
import Foundation
import GeneratedCaptions
import Synchronization
import VergenceApple

@MainActor
enum VideoPlayerDebugEndpoints {
    private static var registered = false

    static func registerNetworkTests() {
        DebugSurface.shared.register([
            .command("videoNetworkTest", "Temporarily fail or delay remote file reads for the active device-remux player. "
                     + "Keeps the debug connection intact. Existing buffers must drain before a stall; this is transport "
                     + "fault injection, not Wi-Fi packet conditioning. Automatically expires. off stops the fault.",
                     parameters: [.string("profile", "outage, slow or off", required: true, choices: ["outage", "slow", "off"]),
                                  .number("seconds", "Test duration (default 30)", range: 0 ... 600),
                                  .number("delaySeconds", "Per-read delay for slow (default 2)", range: 0 ... 30)]) { args in
                VideoPlayerDebugEndpoints.applyNetworkTest(args)
            },
            .query("videoNetworkSamples", "Once-per-second clocks, buffering and fault counts from the last network test. "
                   + "Recording stops if its player changes. No titles, URLs, dialogue or credentials.", trace: .never) { _ in
                PlaybackNetworkRecording.samples
            },
        ])
    }

    static func applyNetworkTest(_ args: DebugArguments) -> [String: Double] {
        let profile = args.string("profile") ?? "off"
        if profile == "off" {
            PlaybackNetworkFault.stop()
            PlaybackNetworkRecording.generation = UUID()
            return ["stopped": 1.0]
        }
        let seconds: Double = args.double("seconds") ?? 30
        var delay: Double = 0
        if profile == "slow" { delay = args.double("delaySeconds") ?? 2 }
        return VideoPlayerDebugEndpoints.networkTest(seconds: seconds, delay: delay, fails: profile == "outage")
    }

    static func networkTest(seconds: Double, delay: Double = 0, fails: Bool = true) -> [String: Double] {
        guard let model = VideoWindowModel.withNativePlayers.allObjects.first(where: { $0.nativePlayer?.currentItem != nil }),
              let player = model.nativePlayer, let item = player.currentItem,
              let asset = item.asset as? AVURLAsset, asset.url.host == "127.0.0.1",
              MatroskaRemuxService.shared.session(for: MediaAuthorization.shared.authorizedURL(model.video.streamURL)) != nil
        else { return ["available": 0] }
        PlaybackNetworkFault.configure(target: MediaAuthorization.shared.authorizedURL(model.video.streamURL),
                                       seconds: seconds, delay: delay, fails: fails)
        PlaybackNetworkRecording.samples = []
        PlaybackNetworkRecording.generation = UUID()
        let generation = PlaybackNetworkRecording.generation
        Task { @MainActor [weak model, weak player, weak item] in
            for _ in 0 ..< Int(seconds + 35) {
                guard let model, let player, let item, model.nativePlayer === player,
                      player.currentItem === item, PlaybackNetworkRecording.generation == generation else { break }
                let current = player.currentTime().seconds
                let end = item.loadedTimeRanges.map { $0.timeRangeValue.end.seconds }.max() ?? current
                PlaybackNetworkRecording.samples.append([
                    "wall": Date.timeIntervalSinceReferenceDate,
                    "player": current, "model": model.currentTime, "bufferEnd": end,
                    "playing": player.timeControlStatus == .playing ? 1 : 0,
                    "waiting": player.timeControlStatus == .waitingToPlayAtSpecifiedRate ? 1 : 0,
                    "failed": item.status == .failed ? 1 : 0,
                    "delay": model.subtitles.delay,
                    "faults": Double(PlaybackNetworkFault.state.withLock { $0.affected })
                ])
                try? await Task.sleep(for: .seconds(1))
            }
        }
        return ["available": 1, "seconds": seconds, "responseDelay": delay, "player": player.currentTime().seconds,
                "bufferEnd": item.loadedTimeRanges.map { $0.timeRangeValue.end.seconds }.max() ?? 0]
    }

    struct DolbyVisionReply: Encodable {
        var available: Bool
        var current: DolbyVisionSceneLog.Entry?
        var scenes: [DolbyVisionSceneLog.Entry]
    }

    struct FormatReply: Encodable {
        struct Analysis: Encodable {
            var summary: String
            var confidence: Double
            var projection: String
            var layout: String
            var eyes: String
            var reasons: [String]
        }
        var inForce: String
        var saved: String?
        var detected: String
        var named: String?
        var analysis: Analysis?
        var wantsVR: Bool
        var compare: [String]?
    }

    struct CompareReply: Encodable {
        var status: String
        var driftSeconds: Double?
    }

    static func register() {
        guard !registered else { return }
        registered = true
        registerNetworkTests()
        VideoStreamProbe.register()
        VideoStreamIndex.register()
        DebugSurface.shared.register([
            .query("videoAudio", "Each video window's native player: item status, the audio track as decoded "
                   + "(codec, channels), the audible option selected, and the spatial-audio experience in force. "
                   + "Includes player and model clocks and subtitle timing, without cue text.") { _ in
                await reply()
            },
            .query("videoPlayback", "What each video window's playback info panel shows: the route (direct, "
                   + "deviceRemux, serverRemux, serverTranscode, webPlayer, youTube), how it came about (normal, "
                   + "chosen, issue), the reasons, the picture readout and dynamic range (from the frames or only "
                   + "the source's metadata), what the server's encoder copies or converts, and the source file. "
                   + "Code-defined text only. Windows that have had a native player.") { _ in
                VideoWindowModel.withNativePlayers.allObjects.map { model in
                    let info = model.playbackInfo
                    return PlaybackReply(
                        route: "\(info.route)", title: info.route.title, severity: "\(info.severity)",
                        server: info.server, reasons: info.reasons, headline: info.headline,
                        readout: info.readout, range: info.range?.label, rangeNote: info.range?.note,
                        rangeReduced: info.range?.isReduced, rangeFromFrames: info.rangeFromFrames,
                        frames: model.pictureFrameRange.map { "\($0.transfer.rawValue)\($0.hasDolbyVisionRPU ? "+RPU" : "")" },
                        serverVideo: info.transcode.map(PlaybackInfoDetailsView.videoText),
                        serverAudio: info.transcode.map(PlaybackInfoDetailsView.audioText),
                        serverReasons: info.transcode?.reasons, source: info.source)
                }
            },
            .query("videoFormat", "Each video window's 2D/3D/VR format: what is in force, the viewer's saved "
                   + "choice, what was detected, what the tags/name said, the picture analysis (confidence, "
                   + "sources, reasons), whether VR is on and the compare bar's readings. No pixels.") { _ in
                VideoWindowModel.withNativePlayers.allObjects.map { model in
                    FormatReply(inForce: model.videoFormat.summary, saved: model.vrOverride?.summary,
                                detected: model.detectedFormat.summary, named: model.video.vrFormat?.summary,
                                analysis: model.formatAnalysis.map {
                                    FormatReply.Analysis(summary: $0.summary, confidence: $0.confidence,
                                                         projection: $0.projectionSource.rawValue,
                                                         layout: $0.layoutSource.rawValue,
                                                         eyes: $0.eyeOrderSource.rawValue, reasons: $0.reasons)
                                },
                                wantsVR: model.wantsVR, compare: model.formatCompare?.map(\.title))
                }
            },
            .query("videoDolbyVision", "The Dolby Vision 8.x scene the flat Metal player is showing and the last "
                   + "40 scene changes: each RPU's L1 range (min, average, max in nits), the source's range, the "
                   + "trims it carries (not applied), its content-mapping version and whether its reshaping is "
                   + "identity. `available` false: a build without HYPNOS_DOVI or without the FFmpeg framework, "
                   + "so 8.x plays as its HDR10 base layer with static metadata.") { _ in
                DolbyVisionReply(available: DolbyVisionScenes.isAvailable, current: DolbyVisionSceneLog.current,
                                 scenes: DolbyVisionSceneLog.entries)
            },
            .command("videoCompare", "Opens a window showing the first playing video window's stream through one "
                     + "of Apple's renderers, muted, following that window's clock, to compare its picture with "
                     + "the Metal player's: playerLayer (AVPlayerLayer with the window's display criteria), "
                     + "playerViewController (AVKit, controls hidden, as Infuse draws), videoPlayerComponent "
                     + "(RealityKit's video component), or close. visionOS only.",
                     parameters: [.string("renderer", "playerLayer, playerViewController, videoPlayerComponent or close",
                                          required: true,
                                          choices: ["playerLayer", "playerViewController", "videoPlayerComponent", "close"])]) { args in
                let name = args.string("renderer") ?? "close"
                #if os(visionOS)
                guard let renderer = PictureCompare.Renderer(rawValue: name) else {
                    PictureCompare.shared.close()
                    return CompareReply(status: "Closed", driftSeconds: nil)
                }
                guard let model = VideoWindowModel.withNativePlayers.allObjects.first(where: { $0.nativePlayer?.currentItem != nil }),
                      let player = model.nativePlayer else {
                    return CompareReply(status: "No video window is playing through the native player", driftSeconds: nil)
                }
                let url = MediaAuthorization.shared.authorizedURL(model.activeStreamURL)
                let aspect = model.pictureSize.map { $0.width / max($0.height, 1) } ?? 16.0 / 9.0
                let status = PictureCompare.shared.openVideo(renderer, url: url, following: player, aspect: aspect,
                                                             criteria: { NativeVideoHostView.lastStatedCriteria })
                return CompareReply(status: status, driftSeconds: PictureCompare.shared.drift)
                #else
                return CompareReply(status: "visionOS only (\(name))", driftSeconds: nil)
                #endif
            },
            .command("videoAudioTrack", "Picks an entry of the first video window's Audio menu, as a tap would: "
                     + "position counts from 0 in menu order. Returns the windows' state after it.",
                     parameters: [.integer("position", "the entry's position in the Audio menu", required: true,
                                           range: 0 ... 64)]) { args in
                guard let model = VideoWindowModel.withNativePlayers.allObjects.first(where: { !$0.audioTracks.isEmpty }),
                      let position = args.int("position"),
                      model.audioTracks.indices.contains(position) else { return await reply() }
                model.selectAudioTrack(model.audioTracks[position])
                try? await Task.sleep(for: .seconds(1))
                return await reply()
            },
            .command("videoStableAudio", "Turns Stable Audio on or off, as the volume popover's switch does, "
                     + "for the first video window that offers it. Returns the windows' state after it.",
                     parameters: [.boolean("on", "Stable Audio on", required: true)]) { args in
                guard let model = VideoWindowModel.withNativePlayers.allObjects.first(where: \.offersStableAudio),
                      let on = args.bool("on") else { return await reply() }
                model.setStableAudio(on)
                try? await Task.sleep(for: .seconds(1))
                return await reply()
            },
            .command("captionsMemoryProbe", "Loads the AI captions speech model on its own (no player), runs synthetic "
                     + "passes, and reports the footprint after each step, then after releasing it. Slow the first "
                     + "time (the model may download). Call `_memory` after for the peak.",
                     parameters: [.integer("passes", "recognizer passes per round", default: 6, range: 1 ... 40),
                                  .integer("reloads", "times to load, use and release the model", default: 1, range: 1 ... 4),
                                  .string("units", "cpu, gpu, all or ane (default) for this run only")]) { args in
                let lines = (try? await RAVEParakeetProbe.run(passes: args.int("passes") ?? 6,
                                                               reloads: args.int("reloads") ?? 1,
                                                               units: args.string("units")))
                    ?? ["the probe failed"]
                return ["steps": lines]
            },
            .command("videoAICaptions", "Turns AI captions on or off for the first video window that can make them, as "
                     + "the Subtitles menu's AI Captions entry does. Returns the windows' state after it.",
                     parameters: [.boolean("on", "AI captions on", required: true)]) { args in
                guard let on = args.bool("on"),
                      let model = VideoWindowModel.withNativePlayers.allObjects.first(where: \.subtitles.canGenerate)
                else { return await reply() }
                let active = model.subtitles.generated.enabled
                if on != active { model.subtitles.selectGenerated() }
                try? await Task.sleep(for: .seconds(1))
                return await reply()
            },
        ])
    }

    struct Reply: Encodable {
        var windows: [Window]
    }

    struct PlaybackReply: Encodable {
        var route: String
        var title: String
        var severity: String
        var server: String?
        var reasons: [String]
        var headline: String?
        var readout: String?
        var range: String?
        var rangeNote: String?
        var rangeReduced: Bool?
        var rangeFromFrames: Bool
        var frames: String?
        var serverVideo: String?
        var serverAudio: String?
        var serverReasons: [String]?
        var source: String?
    }

    struct Window: Encodable {
        var source: String
        var status: String
        var error: String?
        var audioTracks: [Track]
        var audibleOption: String?
        var spatialAudio: String
        var allowedSpatialization: String
        var playing: Bool
        /// The Audio menu: each entry's source and what labels it.
        var audioMenu: [MenuEntry]
        var audioMenuSelected: Int?
        /// The volume popover's switch, and how many tracks have a copy.
        var stableAudioOn: Bool
        var stableAudioCopies: Int
        var timing: Timing
    }

    struct Timing: Encodable {
        var playerSeconds: Double?
        var modelSeconds: Double?
        var subtitleDelaySeconds: Double
        var subtitleEmbedded: Bool?
        var subtitleFromMatroska: Bool
        var subtitleCueCount: Int
        var originalFileOnDevice: Bool
        var showing: [[Double]]
    }

    struct MenuEntry: Encodable {
        /// "player" (a media-selection option) or "server" (a Library
        /// file's audio stream).
        var source: String
        /// "number" ("Track 2"), "two parts" ("English, Commentary") or
        /// "one part" (a language or a name).
        var labeledBy: String
    }

    struct Track: Encodable {
        var codec: String
        var channels: Int
        var sampleRate: Double
    }

    private static func reply() async -> Reply {
        var windows: [Window] = []
        for model in VideoWindowModel.withNativePlayers.allObjects {
            guard let player = model.audioPlayer, let item = player.currentItem else { continue }
            var tracks: [Track] = []
            for itemTrack in item.tracks {
                guard let track = itemTrack.assetTrack, track.mediaType == .audio,
                      let descriptions = try? await track.load(.formatDescriptions) else { continue }
                for description in descriptions {
                    let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee
                    tracks.append(Track(codec: fourCC(CMFormatDescriptionGetMediaSubType(description)),
                                        channels: Int(asbd?.mChannelsPerFrame ?? 0),
                                        sampleRate: asbd?.mSampleRate ?? 0))
                }
            }
            var audible: String?
            if let group = try? await item.asset.loadMediaSelectionGroup(for: .audible) {
                audible = item.currentMediaSelection.selectedMediaOption(in: group)?.displayName
            }
            let url = (item.asset as? AVURLAsset)?.url
            let source = url?.host == "127.0.0.1" ? "loopback" : "remote"
            #if os(visionOS)
            let experience = String(describing: player.intendedSpatialAudioExperience)
            #else
            let experience = "n/a"
            #endif
            #if os(tvOS)
            let allowed = "n/a"
            #else
            let allowed = String(describing: item.allowedAudioSpatializationFormats.rawValue)
            #endif
            windows.append(Window(
                source: source,
                status: ["unknown", "readyToPlay", "failed"][item.status.rawValue],
                error: item.error.map(\.logCode),
                audioTracks: tracks,
                audibleOption: audible,
                spatialAudio: experience,
                allowedSpatialization: allowed,
                playing: player.timeControlStatus == .playing,
                audioMenu: model.audioTracks.map(menuEntry),
                audioMenuSelected: model.audioTracks.firstIndex { $0.id == model.selectedAudioTrack },
                stableAudioOn: model.stableAudioOn,
                stableAudioCopies: model.stableAudioPairs.count,
                timing: Timing(
                    playerSeconds: player.currentTime().seconds.isFinite ? player.currentTime().seconds : nil,
                    modelSeconds: model.currentTime.isFinite ? model.currentTime : nil,
                    subtitleDelaySeconds: model.subtitles.delay,
                    subtitleEmbedded: model.subtitles.selected?.isEmbedded,
                    subtitleFromMatroska: model.subtitles.selected.map(MatroskaSubtitles.owns) == true,
                    subtitleCueCount: model.subtitles.cues?.cues.count ?? 0,
                    originalFileOnDevice: model.video.streamURL.isFileURL,
                    showing: model.subtitles.cues?.cues(at: model.subtitles.cueTime(forFilmTime: model.currentTime))
                        .map { [$0.start, $0.end] } ?? []
                )
            ))
        }
        return Reply(windows: windows)
    }

    private static func menuEntry(_ track: VideoAudioTrack) -> MenuEntry {
        let source = switch track.id {
        case .player: "player"
        case .server: "server"
        case .objects: "objects"
        }
        let label = track.title.components(separatedBy: " · ")[0]
        let labeledBy = label.hasPrefix("Track ") ? "number" : label.contains(", ") ? "two parts" : "one part"
        return MenuEntry(source: source, labeledBy: labeledBy)
    }

    private static func fourCC(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xff) }
        return String(decoding: bytes, as: UTF8.self)
    }
}

@MainActor
private enum PlaybackNetworkRecording {
    static var samples: [[String: Double]] = []
    static var generation = UUID()
}
