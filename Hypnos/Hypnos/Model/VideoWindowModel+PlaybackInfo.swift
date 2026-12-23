/*
 Hypnos - Video Window: playback info

 What the window's playback info panel shows (`PlaybackInfo`): the route the
 picture takes, why, and what it is. The route is read off the window's own
 state (renderer, remux, transcode, the Library stream's URL); the reasons
 are what failed on the way (`playbackRefusals`, noted where each fallback
 happens) and why a Library stream is at its level (`streamLevelReason`);
 the dynamic range is the frames' (`pictureFrameRange`, from the native
 player or the stereo engine) named with the source's metadata (Jellyfin's,
 or the remux's own reading of the file). For a server stream, Jellyfin's
 `/Sessions` says whether it copies or converts the video and the audio.
 */

import AVFoundation
import DebugTrace
import Foundation
import MatroskaRemux
import RAVEFilm
import RAVEMedia

/// Why a Library stream plays below its original.
enum PlaybackLevelReason: Equatable {
    /// The viewer's Quality choice, or the saved preference it opened at.
    case chosen
    /// Auto stepped down after buffering.
    case autoBuffering
    /// AI 3D couldn't keep up at the full picture, or needs it at 1080p.
    case ai3D
}

extension VideoWindowModel {
    /// What the panel shows now.
    var playbackInfo: PlaybackInfo {
        let route = playbackRoute
        var reasons = playbackRefusals
        var severity = PlaybackInfo.Severity.normal
        var server: String?

        switch route {
        case .direct:
            // The same bytes, with its chunk index split on this device.
            if reindexedStreamURL != nil { reasons.append(String(localized: "its index was rearranged on this device so it streams smoothly", comment: "Playback info: a reason, listed under Why (its first letter is capitalized)")) }
        case .opening, .youTube, .deviceDecode:
            break
        case .deviceRemux:
            if let note = remuxDolbyVisionNote { reasons.append(note) }
        case .webPlayer:
            severity = .issue
            if reasons.isEmpty { reasons = [String(localized: "the native player can't open this file", comment: "Playback info: a reason, listed under Why (its first letter is capitalized)")] }
        case .serverRemux, .serverTranscode:
            server = libraryItemId != nil ? "Jellyfin" : "Stash"
            if ai3DUsesStashTier || ai3DAutoCappedLibrary {
                severity = .chosen
                reasons.append(String(localized: "AI 3D plays the server's 1080p version", comment: "Playback info: a reason, listed under Why (its first letter is capitalized)"))
            }
            if let level = streamLevel {
                let reason = streamLevelReason ?? .chosen
                switch reason {
                case .chosen:
                    reasons.append(String(localized: "quality set to \(level.title)", comment: "Playback info: a reason, listed under Why (its first letter is capitalized); the argument is a quality level such as 1080p"))
                    if severity == .normal { severity = .chosen }
                case .autoBuffering:
                    reasons.insert(String(localized: "Auto lowered the quality to \(level.title) after buffering", comment: "Playback info: a reason, listed under Why (its first letter is capitalized); the argument is a quality level such as 1080p"), at: 0)
                    severity = .issue
                case .ai3D:
                    // The 1080p version is the reason already given above.
                    if severity == .normal { severity = .chosen }
                }
            } else if libraryItemId != nil, LibrarySoundStep.isForSound(activeStreamURL) {
                reasons.append(String(localized: "the Sound setting needs the server's stream; the picture is copied unchanged", comment: "Playback info: a reason, listed under Why (its first letter is capitalized)"))
                severity = .chosen
            } else if libraryItemId != nil, !usingTranscodedStream, !ai3DAutoCappedLibrary, playbackRefusals.isEmpty {
                // The plan itself was a server stream for the original.
                if let container = librarySource?.container?.lowercased(),
                   container.split(separator: ",").contains(where: { $0 == "mkv" || $0 == "matroska" }),
                   !JellyfinLibrary.remuxesOnDevice {
                    reasons.append(String(localized: "Play MKV Files on This Device is off", comment: "Playback info: a reason, listed under Why (its first letter is capitalized); Play MKV Files on This Device is the name of a setting"))
                    severity = .chosen
                } else {
                    reasons.append(String(localized: "the native player can't open the original file", comment: "Playback info: a reason, listed under Why (its first letter is capitalized)"))
                    severity = .issue
                }
            }
            if !playbackRefusals.isEmpty { severity = .issue }
            if let transcode = serverTranscode, let why = transcode.reasonsText {
                reasons.append(String(localized: "the server says: \(why)", comment: "Playback info: a reason, listed under Why (its first letter is capitalized); the argument is the server's own explanation"))
            }
        }

        if shouldUsePseudo3D {
            if ai3DFullResolution {
                reasons.append(String(localized: "AI 3D is at full resolution for this video, over 1080p60, as you chose", comment: "Playback info: a reason, listed under Why (its first letter is capitalized)"))
                if severity == .normal { severity = .chosen }
            } else if ai3DSourceExceedsLimit {
                let processed = ai3DSourceSize.map { AI3DLimits.size(width: $0.width, height: $0.height) }
                if let size = ai3DSourceSize, let processed, AI3DLimits.exceeds(width: size.width, height: size.height) {
                    reasons.append(String(localized: "AI 3D works at \(processed.width)×\(processed.height) of \(size.width)×\(size.height), at most 60 fps; 2D plays the full picture", comment: "Playback info: a reason, listed under Why (its first letter is capitalized); the numbers are picture widths and heights in pixels"))
                } else {
                    reasons.append(String(localized: "AI 3D works at 60 fps at most; 2D plays every frame", comment: "Playback info: a reason, listed under Why (its first letter is capitalized)"))
                }
                if severity == .normal { severity = .chosen }
            }
        }

        if libraryItemId != nil {
            if route.isServerConversion, let size = librarySource?.shrunkLabel(at: streamLevel) {
                reasons.append(String(localized: "the server may send a \(size) picture at this bitrate", comment: "Playback info: a reason, listed under Why (its first letter is capitalized); the argument is a picture size such as 1080p"))
            }
            if let step = LibrarySoundStep(stream: activeStreamURL), !objectAudioActive {
                reasons.append(step.notice)
                severity = .issue
            }
            if let why = soundReason {
                reasons.append(why.localizedText)
                if severity == .normal { severity = .chosen }
            }
        }

        if objectAudioActive {
            let film = objectAudioPlayer
            let sources = film.elements.count
            if objectAudio?.isOwnSound == true {
                reasons.append(String(localized: "its \(sources)-channel sound is decoded on this device and placed around you, every channel kept", comment: "Playback info: a reason, listed under Why (its first letter is capitalized)"))
            } else if film.audioQuality.isEmpty {
                reasons.append(String(localized: "its sound is the server's object audio from \(sources) sources, not the file's own", comment: "Playback info: a reason, listed under Why (its first letter is capitalized)"))
            } else {
                let quality = film.audioQuality
                reasons.append(String(localized: "its sound is the server's object audio from \(sources) sources, not the file's own", comment: "Playback info: a reason, listed under Why (its first letter is capitalized)"))
                reasons.append(String(localized: "Object audio quality: \(quality)", comment: "Playback info: a line listed under Why; a label and its value, such as High"))
            }
        }

        let displaysHDR = AVPlayer.eligibleForHDRPlayback
        let sourceRange = playbackSourceRange
        var range = VideoDynamicRange.describe(frames: pictureFrameRange, source: sourceRange, displaysHDR: displaysHDR)
        if pictureFrameRange == nil, var named = range {
            named.note = [named.note, String(localized: "as the file's metadata says; the player can't confirm it", comment: "Playback info: a note on the video's dynamic range")]
                .compactMap { $0 }.joined(separator: "; ")
            range = named
        }

        return PlaybackInfo(route: route, severity: severity, server: server, reasons: reasons,
                            picture: pictureDetails, range: range, rangeFromFrames: pictureFrameRange != nil,
                            transcode: route.isServerConversion ? serverTranscode : nil,
                            source: librarySourceSummary, audio: playingAudio)
    }

    /// The route the picture takes now.
    var playbackRoute: PlaybackInfo.Route {
        #if HYPNOS_YOUTUBE
        if youTubeID != nil { return playbackRenderer == .resolving ? .opening : .youTube }
        #endif
        switch playbackRenderer {
        case .resolving: return .opening
        case .webKit: return .webPlayer
        case .nativeMetal: break
        }
        if ai3DUsesStashTier { return .serverTranscode }
        if usingTranscodedStream {
            // Stash always re-encodes; Jellyfin's reserve may copy.
            guard libraryItemId != nil else { return .serverTranscode }
            return serverTranscode?.isVideoDirect == true ? .serverRemux : .serverTranscode
        }
        if remuxedStreamURL != nil { return .deviceRemux }
        if JellyfinLibrary.isServerStream(video.streamURL) {
            if let transcode = serverTranscode { return transcode.isVideoDirect ? .serverRemux : .serverTranscode }
            // Until the server says: a capped level is a transcode, the
            // original's stream copies its video.
            return streamLevel == nil ? .serverRemux : .serverTranscode
        }
        return .direct
    }

    /// What the source file is in dynamic range, as far as anything says;
    /// for a remux that changed it (profile 7 played as 8.1, or as its HDR10
    /// base layer), what the remux plays.
    private var playbackSourceRange: VideoSourceRange? {
        let summary = remuxedStreamURL.flatMap { MatroskaRemuxService.shared.session(playing: $0)?.summary }
        if let summary, summary.dolbyVisionProfile == 7 {
            if summary.dolbyVisionPlayedProfile == 8 {
                return VideoSourceRange(kind: .dolbyVision(profile: 8, compatibility: 1))
            }
            return VideoSourceRange(kind: .hdr10)
        }
        if let range = librarySource?.range { return range }
        guard let summary else { return nil }
        if let profile = summary.dolbyVisionProfile {
            return VideoSourceRange(kind: .dolbyVision(profile: profile, compatibility: summary.dolbyVisionCompatibility))
        }
        switch summary.videoRange {
        case "PQ": return VideoSourceRange(kind: .hdr10)
        case "HLG": return VideoSourceRange(kind: .hlg)
        default: return VideoSourceRange(kind: .sdr)
        }
    }

    /// What the remux did to a profile 7 file's Dolby Vision, for the reasons.
    private var remuxDolbyVisionNote: String? {
        guard let remux = remuxedStreamURL, let summary = MatroskaRemuxService.shared.session(playing: remux)?.summary,
              summary.dolbyVisionProfile == 7 else { return nil }
        guard summary.dolbyVisionPlayedProfile == 8 else {
            return String(localized: "This HDR picture plays as its HDR10 base layer (this edition can't convert it)", comment: "Playback info reason: a dual-layer HDR video plays its base layer only.")
        }
        switch summary.dolbyVisionEnhancementLayer {
        case .minimal: return String(localized: "This device converted DV profile 7 (MEL) to profile 8.1 without loss.", comment: "Playback information. MEL and DV are technical labels.")
        case .full: return String(localized: "This device converted DV profile 7 (FEL) to profile 8.1 without the enhancement layer’s detail.", comment: "Playback information. FEL and DV are technical labels.")
        default: return String(localized: "This device converted DV profile 7 to profile 8.1.", comment: "Playback information. DV is a technical label.")
        }
    }

    /// "HEVC Main 10 · 10-bit · DV 8.1 · 4.4 Mbps · MKV": the
    /// Library file as the server read it.
    private var librarySourceSummary: String? {
        guard let source = librarySource else { return nil }
        var parts: [String] = []
        if let codec = source.videoCodec {
            parts.append([Self.codecName(codec), source.videoProfile].compactMap { $0 }.joined(separator: " "))
        }
        if let depth = source.bitDepth, depth > 8 { parts.append("\(depth)-bit") }
        if let range = source.range { parts.append(range.label) }
        if let bitrate = source.bitrate, bitrate > 0 {
            parts.append(String(format: "%.1f Mbps", Double(bitrate) / 1_000_000))
        }
        if let container = source.container?.split(separator: ",").first {
            parts.append(container.uppercased())
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "HEVC", "H.264", "AV1", "E-AC-3": a codec id as people say it.
    static func codecName(_ id: String) -> String {
        switch id.lowercased() {
        case "hevc", "h265": "HEVC"
        case "h264", "avc": "H.264"
        case "av1": "AV1"
        case "vp9": "VP9"
        case "vp8": "VP8"
        case "aac": "AAC"
        case "ac3": "AC-3"
        case "eac3": "E-AC-3"
        case "truehd": "TrueHD"
        case "dts": "DTS"
        case "flac": "FLAC"
        case "opus": "Opus"
        case "mp3": "MP3"
        default: id.uppercased()
        }
    }

    // MARK: - Noting what happens

    /// A renderer read its frames. The stereo players never apply a Dolby
    /// Vision RPU, so in 3D a Dolby Vision picture is its base layer.
    func notePictureFrameRange(_ range: VideoFrameRange, stereo: Bool) {
        var shown = range
        if stereo { shown.hasDolbyVisionRPU = false }
        guard shown != pictureFrameRange else { return }
        pictureFrameRange = shown
        AppLogger.videoWindow.info("Picture is \(shown.transfer.rawValue, privacy: .public)\(shown.hasDolbyVisionRPU ? " with a Dolby Vision RPU" : "", privacy: .public)\(stereo ? " (stereo)" : "", privacy: .public)")
        // A video whose decoded frames turn out to be real HDR must immediately
        // drop any in-flight or active AI HDR Compute Assist track.
        if shown.transfer != .sdr {
            loadAIHDR()
        }
    }

    /// Why the original isn't what plays natively, as found (code-defined
    /// text). Kept for this video, shown as the fallback's reason.
    func notePlaybackRefusal(_ reason: String) {
        guard !playbackRefusals.contains(reason) else { return }
        playbackRefusals.append(reason)
        AppLogger.videoWindow.info("Fallback: \(reason, privacy: .public)")
    }

    /// Forgets what was noted about the previous video's playback.
    func resetPlaybackInfo() {
        playbackRefusals = []
        pictureFrameRange = nil
        streamLevelReason = nil
        serverTranscode = nil
        serverTranscodeTask?.cancel()
        serverTranscodeTask = nil
    }

    /// Why a Library stream switched to `level`, from `switchStream`'s reason.
    func noteStreamLevel(_ level: LibraryStreamQuality?, reason: String, forAI3D: Bool) {
        guard level != nil else {
            streamLevelReason = nil
            return
        }
        switch reason {
        case "chosen": streamLevelReason = .chosen
        case "auto": streamLevelReason = .autoBuffering
        default: if forAI3D { streamLevelReason = .ai3D }
        }
    }

    // MARK: - The server's encoder

    /// Keeps `serverTranscode` current while a Jellyfin stream plays: the
    /// encoder's job reports to the session once it starts, and a seek or a
    /// new level starts another.
    func watchServerTranscode() {
        let serverStream = libraryItemId != nil
            && (JellyfinLibrary.isServerStream(activeStreamURL) || usingTranscodedStream)
            && playbackRenderer == .nativeMetal
        guard serverStream, let itemId = libraryItemId else {
            serverTranscodeTask?.cancel()
            serverTranscodeTask = nil
            if serverTranscode != nil { serverTranscode = nil }
            return
        }
        serverTranscodeTask?.cancel()
        serverTranscodeTask = Task { [weak self] in
            var delay = Duration.seconds(2)
            while !Task.isCancelled {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let library = LibraryService.current() else { return }
                let info = await library.transcodingInfo(itemId: itemId)
                guard !Task.isCancelled, let self, self.libraryItemId == itemId else { return }
                if info != self.serverTranscode {
                    self.serverTranscode = info
                    if let info {
                        AppLogger.videoWindow.info("Server encoder: video \(info.isVideoDirect ? "copied" : "converted to \(info.videoCodec ?? "?")", privacy: .public), audio \(info.isAudioDirect ? "copied" : "converted to \(info.audioCodec ?? "?")", privacy: .public); \(info.reasonsText ?? "no reasons given", privacy: .public)")
                    }
                }
                delay = info == nil ? .seconds(5) : .seconds(15)
            }
        }
    }
}
