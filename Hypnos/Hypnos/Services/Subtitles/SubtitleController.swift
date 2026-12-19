/*
 Hypnos - subtitles for one player

 The app's players own their pictures (the film player's sample-buffer
 layer, the stereo warp, the immersive video material), so subtitles are
 drawn by RAVEUI's `RAVESubtitleOverlay` rather than by AVFoundation. This
 is the part each player shares: which tracks the item offers, which one is
 showing, fetching and parsing it, and the timing offset.

 A track comes from a `SubtitleSource`, so the controller doesn't know which
 server it talks to. Jellyfin converts every text stream it has (sidecar
 SRT/ASS, embedded tracks) to WebVTT, and serves an embedded PGS stream as
 a `.sup` file (`PGSSupFile`); other image subtitles (VobSub, DVB) are
 listed but can't be selected. A disc's own PGS the film player reads from
 the disc itself (`SubtitleSource.disc`, `DiscSubtitles`).

 Which track starts is `SubtitlePreference`: the language last picked, or
 none if the user last turned subtitles off. Until they have chosen either
 way, only a forced track (foreign dialogue in an otherwise native film)
 shows.

 A track inside an MKV or WebM the player is remuxing comes from the remux
 itself (`SubtitleSource.matroska`), read near the playhead as it moves.

 The viewer can also pick an SRT or WebVTT file of their own (`loadFile`),
 whatever the video offers, even a video with no subtitles at all. It joins
 the track list like any other and stays with the video through a reload of
 its source (the remux opening), not into the next one.

 An embedded text or PGS track is streamed (`SubtitleSource.progressive`,
 the plugin's `FilmSubtitles` route) rather than fetched whole: Jellyfin's
 own `Stream.vtt` and `Stream.pgssub` read the whole video file before
 answering, 15–90 s for an Archer episode on a network share and minutes
 for a UHD film's PGS (Parasite, 2026-11-04: about four). The stream starts just before the
 player's playhead, the cues show as they arrive, and a seek outside what
 has arrived starts it again from there. Once a run reaches the end of the
 file, the stretch before it is fetched from the start and merged. Without
 the plugin (a 404) the track is fetched whole as before.
 */

import AVFoundation
import GeneratedCaptions
import RAVEFilm
import DebugTrace
import Foundation
import SwiftUI
import MatroskaRemux
import Observation
import OnScreenText
import RAVEUI

/// A language a source can translate its captions into.
struct SubtitleTranslationLanguage: Identifiable, Hashable, Sendable {
    /// The source's own code for it ("en", "zh-Hans").
    var code: String
    var name: String
    var id: String { code }
}

/// Where a player's subtitle tracks come from.
struct SubtitleSource: Sendable {
    /// Identifies the item, so a reload for the same item is a no-op.
    var id: String
    var tracks: @Sendable () async throws -> [LibrarySubtitleTrack]
    var data: @Sendable (LibrarySubtitleTrack) async throws -> Data
    /// An embedded text track from a start time on, growing as it arrives;
    /// nil when the source can't stream that track.
    var progressive: (@Sendable (LibrarySubtitleTrack, Double) -> AsyncThrowingStream<SubtitleStreamChunk, Error>?)? = nil
    /// The languages the source can translate a track into on request
    /// (`LibrarySubtitleTrack.translated(to:)`); nil when it can't.
    var translationLanguages: (@Sendable () async throws -> [SubtitleTranslationLanguage])? = nil
    /// Cues that grow while the film plays, each element replacing the
    /// last: a disc's bitmap tracks, a remuxed file's tracks. Given the
    /// player's position, as what is read can follow it; nil for a track
    /// the source doesn't serve this way.
    var live: (@Sendable (LibrarySubtitleTrack, @escaping @MainActor @Sendable () -> Double)
        -> AsyncStream<RAVESubtitleTrack>?)? = nil

    /// The same source without the tracks inside the video file.
    func excludingEmbedded() -> SubtitleSource {
        var source = self
        let tracks = self.tracks
        source.id += ":external"
        source.tracks = { try await tracks().filter { !$0.isEmbedded } }
        return source
    }

    /// A Jellyfin item's streams, or nil when no server is configured.
    @MainActor
    static func jellyfin(itemId: String) -> SubtitleSource? {
        guard let library = LibraryService.current() else { return nil }
        return SubtitleSource(
            id: "jellyfin:\(itemId)",
            tracks: { try await library.subtitleTracks(itemId: itemId) },
            data: { try await library.subtitleData(itemId: itemId, track: $0) },
            progressive: { library.subtitleStream(itemId: itemId, track: $0, from: $1) }
        )
    }

    /// A Blu-ray disc played from a Jellyfin item: the disc's own PGS tracks,
    /// read with the picture, then any text tracks Jellyfin has for it
    /// (sidecar files; it lists the disc's own streams as images).
    @MainActor
    static func disc(_ subtitles: DiscSubtitles, itemId: String, includeServer: Bool = true) -> SubtitleSource {
        let server = includeServer ? jellyfin(itemId: itemId) : nil
        var seen: [String: Int] = [:]
        let discTracks = subtitles.tracks.map { track in
            let key = track.language ?? ""
            seen[key, default: 0] += 1
            return LibrarySubtitleTrack(id: Int(track.pid), sourceId: "disc", language: track.language,
                                        name: seen[key]! > 1 ? String(localized: "Track \(seen[key]!)", comment: "A subtitle track with no name; the argument is its number among tracks of the same language") : nil,
                                        isText: false, isBitmap: true)
        }
        return SubtitleSource(
            // Per opening: each one reads the disc afresh.
            id: "disc:\(itemId):\(ObjectIdentifier(subtitles).hashValue)",
            tracks: {
                let text = (try? await server?.tracks()) ?? []
                return discTracks + text.filter(\.isText)
            },
            data: { track in
                guard let server else { throw URLError(.resourceUnavailable) }
                return try await server.data(track)
            },
            live: { track, _ in track.isBitmap ? subtitles.cues(pid: UInt16(clamping: track.id)) : nil }
        )
    }

    /// A Stash scene's sidecar captions, which Stash serves as WebVTT
    /// whatever their original format.
    static func stash(_ video: GalleryVideo) -> SubtitleSource? {
        guard let base = video.captionsURL, !video.captions.isEmpty else { return nil }
        let captions = video.captions
        let tracks = captions.enumerated().map { index, caption in
            LibrarySubtitleTrack(id: index, sourceId: "", language: caption.languageCode == "00" ? nil : caption.languageCode,
                                 name: caption.type.uppercased())
        }
        return SubtitleSource(
            id: "stash:\(video.identity)",
            tracks: { tracks },
            data: { track in
                let caption = captions[track.id]
                let url = base.appending(queryItems: [
                    URLQueryItem(name: "lang", value: caption.languageCode),
                    URLQueryItem(name: "type", value: caption.type),
                ])
                let (data, response) = try await URLSession.shared.data(for: MediaAuthorization.shared.request(for: url))
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                guard status == 200 else { throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "Caption: HTTP \(status)"]) }
                return data
            }
        )
    }

    /// A YouTube video's own captions (sideload builds), else a Stash scene's.
    private static func youTubeOrStash(_ video: GalleryVideo) -> SubtitleSource? {
        #if HYPNOS_YOUTUBE
        if let id = YouTubeVideoID(videoIdentity: video.identity) { return .youTube(id) }
        #endif
        return .stash(video)
    }

    /// Whichever source `video` came from, if it has subtitles at all, with
    /// the tracks inside the MKV/WebM when the player plays it remuxed
    /// (`remuxSource`: the URL the remux was opened from).
    @MainActor
    static func forVideo(_ video: GalleryVideo, remuxing remuxSource: URL? = nil) -> SubtitleSource? {
        let base: SubtitleSource?
        if let itemId = LibraryPlaybackCoordinator.jellyfinItemId(fromVideoIdentity: video.identity) {
            base = .jellyfin(itemId: itemId)
        } else if video.streamURL.isFileURL {
            base = .localFile(video.streamURL, identity: video.identity)
        } else {
            base = Self.youTubeOrStash(video)
        }
        guard let remuxSource, let session = MatroskaRemuxService.shared.session(for: remuxSource),
              !session.subtitleTracks.isEmpty else { return base }
        // A Library title's embedded tracks come from the file the device
        // reads anyway; the server keeps its sidecar files.
        let others = LibraryPlaybackCoordinator.jellyfinItemId(fromVideoIdentity: video.identity) != nil
            ? base?.excludingEmbedded() : base
        return .matroska(session, identity: video.identity, adding: others)
    }
}

/// The user's subtitle choice, carried from one film to the next: its
/// language, and which of that language's tracks it was (title, SDH, forced).
/// A Netflix episode has two English tracks, "For Japanese audio" (the
/// default) and "For English audio"; with only the language kept, every next
/// episode went back to the default one (user, 2026-11-05).
enum SubtitlePreference {
    private static let key = "subtitles.language"
    private static let nameKey = "subtitles.trackName"
    private static let hearingImpairedKey = "subtitles.hearingImpaired"
    private static let forcedKey = "subtitles.forced"

    /// The language of the last track chosen, as a two-letter code; nil when none was or subtitles were turned off.
    static var languageCode: String? {
        guard let code = HypnosDefaults.store.string(forKey: key), !code.isEmpty, code != "off" else { return nil }
        return code
    }

    /// Remembers `track`'s language and kind, or "off" for nil.
    static func remember(_ track: LibrarySubtitleTrack?) {
        let defaults = HypnosDefaults.store
        defaults.set(track.map { normalized($0.language) } ?? "off", forKey: key)
        defaults.set(track.flatMap { comparableName($0.name) }, forKey: nameKey)
        defaults.set(track?.isHearingImpaired ?? false, forKey: hearingImpairedKey)
        defaults.set(track?.isForced ?? false, forKey: forcedKey)
    }

    private static func comparableName(_ name: String?) -> String? {
        guard let name = name?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
        return name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Jellyfin tags ISO 639-2 ("eng"), Stash the file's own suffix ("en"):
    /// both compare as the two-letter code where one exists.
    static func normalized(_ language: String?) -> String {
        guard let language, !language.isEmpty else { return "" }
        return Locale.Language(identifier: language).languageCode?.identifier(.alpha2) ?? language.lowercased()
    }

    static func initialTrack(in tracks: [LibrarySubtitleTrack]) -> LibrarySubtitleTrack? {
        let text = tracks.filter { $0.isPlayable && !$0.isAutoGenerated && !$0.isTranslated }
        switch HypnosDefaults.store.string(forKey: key) {
        case "off":
            return nil
        case let language?:
            let matching = text.filter { normalized($0.language) == language }
            let defaults = HypnosDefaults.store
            let name = defaults.string(forKey: nameKey)
            let hearingImpaired = defaults.bool(forKey: hearingImpairedKey)
            let forced = defaults.bool(forKey: forcedKey)
            // The same track as last time, by its title; else one of the
            // same kind (SDH or not, forced or not), the default first.
            let sameKind = matching.filter { $0.isHearingImpaired == hearingImpaired && $0.isForced == forced }
            return name.flatMap { name in matching.first { comparableName($0.name) == name } }
                ?? sameKind.first { $0.isDefault }
                ?? sameKind.first
                ?? matching.first { !$0.isForced && $0.isDefault }
                ?? matching.first { !$0.isForced }
                ?? matching.first
        case nil:
            return text.first { $0.isForced }
        }
    }
}

@MainActor
@Observable
final class SubtitleController {
    let generated = RAVEGeneratedCaptions()
    /// What "Find Subtitles…" searches for the video this controller serves; its owner sets it.
    var onlineQuery: OnlineSubtitleQuery? {
        didSet { if onlineQuery != oldValue { scheduleSavedRestore() } }
    }
    /// The stored subtitle on screen, if one is: its timing changes are written back to its store.
    private(set) var activeSaved: ActiveSavedSubtitle?
    /// The viewer chose a track or a file themselves for this video, so a stored subtitle doesn't replace it.
    @ObservationIgnored private var viewerPicked = false
    @ObservationIgnored private var restoreTask: Task<Void, Never>?
    @ObservationIgnored private var delayTask: Task<Void, Never>?
    @ObservationIgnored private var applyingSavedDelay = false
    private(set) var canGenerate = false
    /// Puts a stored subtitle in step with the film's speech (`SubtitleAutoSync`).
    @ObservationIgnored private(set) lazy var autoSync = SubtitleAutoSync(controller: self)
    /// Translated subtitles (iOS and macOS; a no-op shell elsewhere).
    let translator = SubtitleTranslator()
    /// Speaker 1 (and a line with no speaker) keeps the player's own colour;
    /// each other speaker gets its own, cycling, instead of a "Speaker N:" label.
    static let speakerColors: [Color] = [.yellow, .cyan, .green, .pink, .orange, .purple]
    static func speakerText(_ text: String, speaker: Int?) -> AttributedString {
        var attributed = AttributedString(text)
        if let speaker, speaker > 1 {
            attributed.foregroundColor = speakerColors[(speaker - 2) % speakerColors.count]
        }
        return attributed
    }
    private static let generatedTrack = LibrarySubtitleTrack(id: -10000, sourceId: "generated", language: nil, name: String(localized: "AI Captions", comment: "Subtitle track made on the device by speech recognition"))

    // MARK: On-screen text

    /// Burned-in subtitles read from the picture, and their narration
    /// (`OnScreenText` in Packages/GeneratedCaptions).
    let onScreen = OnScreenTextReader()
    @ObservationIgnored let narrator = OnScreenTextNarrator()
    /// A player whose picture can be read (any AVPlayer-backed one).
    private(set) var canReadScreen = false
    @ObservationIgnored private weak var analysisPlayer: AVPlayer?
    /// The player's volume before narration lowered it, while it is lowered.
    @ObservationIgnored private var duckedFrom: Float?
    @ObservationIgnored private var duckTarget: Float?
    /// The volume the app last set while fading, and where a restore is heading.
    @ObservationIgnored private var duckWritten: Float?
    @ObservationIgnored private var restoringTo: Float?
    @ObservationIgnored private var duckTask: Task<Void, Never>?

    /// AI Narration: reads the burned-in subtitles off the picture and speaks
    /// them. An effect on the sound, independent of the subtitle track (which
    /// it never shows or replaces).
    var isNarrationOn: Bool { onScreen.enabled }
    /// The bound player is muted, which silences narration too.
    var isMutedForNarration: Bool { analysisPlayer?.isMuted == true }

    func toggleAINarration() {
        guard canReadScreen else { return }
        if onScreen.enabled { stopOnScreenText(); return }
        guard OnScreenTextSettings.isAvailable else { return }
        onScreen.region = OnScreenTextSettings.region
        onScreen.script = OnScreenTextSettings.script
        narrator.settings = OnScreenTextSettings.narratorSettings
        // The voice loads once the text reader has (one after the other, so
        // the two ONNX Runtime sessions don't both start up on busy cores).
        onScreen.onRecognizerReady = { [weak self] in
            self?.narrator.preload()
        }
        onScreen.start()
    }

    /// Narration is speaking (the player's volume is lowered).
    var isNarrating: Bool { duckedFrom != nil }

    private func stopOnScreenText() {
        onScreen.stop()
        narrator.stop()
        setDuck(1)
    }

    /// Called by the reader's loop (~20 Hz): narration follows the player's clock.
    private func narrationTick(playhead: Double, playing: Bool, speed: Double) {
        // Switched off in Settings while it ran: stop reading too.
        if !OnScreenTextSettings.isAvailable { stopOnScreenText(); return }
        guard OnScreenTextSettings.narrates, let player = analysisPlayer else {
            narrator.stop()
            setDuck(1)
            return
        }
        narrator.settings = OnScreenTextSettings.narratorSettings
        #if os(visionOS)
        narrator.headLocked = Cinema.shared.headLocked(for: player)
        #endif
        narrator.volume = duckedFrom ?? player.volume
        narrator.update(playhead: playhead, playing: playing && !player.isMuted,
                        speed: speed, cues: onScreen.cues)
    }

    /// Lowers the bound player's volume to `level` of what it was (1
    /// restores it), over a quarter of a second. Never persisted. The volume
    /// the app last wrote (`duckWritten`) tells a viewer's own change from a
    /// fade still on its way: comparing against the duck's end point read a
    /// fade cut short as the viewer's choice and kept the half-faded volume.
    private func setDuck(_ level: Float) {
        guard let player = analysisPlayer else { duckedFrom = nil; duckWritten = nil; restoringTo = nil; return }
        let touched = viewerChangedVolume(player)
        if level >= 1 {
            guard let base = duckedFrom else { return }
            let restoreTo = touched ? player.volume : base
            duckedFrom = nil; duckTarget = nil
            restoringTo = restoreTo
            ramp(player, to: restoreTo)
        } else {
            // The volume to come back to: the one before the duck, or where a
            // restore still fading was heading (never its half-way volume).
            if duckedFrom != nil, touched { duckedFrom = player.volume }
            let base = duckedFrom ?? (touched ? nil : restoringTo) ?? player.volume
            duckedFrom = base
            duckTarget = base * level
            restoringTo = nil
            ramp(player, to: base * level)
        }
    }

    /// The volume is not where the last fade left it: the viewer moved it.
    private func viewerChangedVolume(_ player: AVPlayer) -> Bool {
        guard let written = duckWritten else { return false }
        return abs(player.volume - written) > 0.01
    }

    private func ramp(_ player: AVPlayer, to target: Float) {
        duckTask?.cancel()
        let from = player.volume
        duckWritten = from
        duckTask = Task { @MainActor [weak self, weak player] in
            for step in 1...8 {
                try? await Task.sleep(for: .milliseconds(30))
                guard !Task.isCancelled, let self, let player else { return }
                // The viewer took the slider mid-fade: their volume stands.
                if self.viewerChangedVolume(player) {
                    self.duckedFrom = nil; self.duckTarget = nil; self.duckWritten = nil; self.restoringTo = nil
                    return
                }
                let value = from + (target - from) * Float(step) / 8
                player.volume = value
                self.duckWritten = value
            }
            // A finished restore needs no more watching.
            guard let self else { return }
            if self.duckedFrom == nil { self.duckWritten = nil; self.restoringTo = nil }
        }
    }

    init() {
        generated.onDiagnostic = { message in
            AppLogger.subtitles.info("\(message, privacy: .public)")
            // Kept across a kill for memory, which takes the log buffer with it.
            DebugTrace.breadcrumbs.mark("captions", message)
        }
        onScreen.onDiagnostic = { message in
            AppLogger.subtitles.info("\(message, privacy: .public)")
        }
        narrator.onDiagnostic = { message in
            AppLogger.subtitles.info("\(message, privacy: .public)")
        }
        narrator.onDuck = { [weak self] level in self?.setDuck(level) }
        onScreen.onTick = { [weak self] playhead, playing, speed in
            self?.narrationTick(playhead: playhead, playing: playing, speed: speed)
        }
        generated.onChange = { [weak self] in
            #if os(iOS) || os(macOS)
            self?.translator.generatedChanged(self?.generated.captions ?? [])
            #endif
            guard let self, self.selected == Self.generatedTrack else { return }
            self.cues = RAVESubtitleTrack(cues: self.generated.captions.map { caption in
                RAVESubtitleCue(start: caption.start, end: caption.end,
                                text: Self.speakerText(caption.text, speaker: caption.speaker))
            })
        }
    }
    /// A renderer let `player` go. Unbinds only if it is still the player
    /// bound: a rebuilt or switched renderer binds its new player before the
    /// old one is torn down, and the old one's teardown must not unbind it.
    func releaseAnalysisPlayer(_ player: AVPlayer) {
        guard analysisPlayer === player else { return }
        bindAnalysisPlayer(nil)
    }

    func bindAnalysisPlayer(_ player: AVPlayer?, buffering: ((Bool) -> Void)? = nil) {
        // Release the previous transport before handing the hold callback to
        // the new renderer. A late teardown must not hold its replacement.
        generated.bind(player: nil)
        generated.onBuffering = buffering
        canGenerate = player != nil
        if analysisPlayer !== player { setDuck(1); narrator.stop() }
        analysisPlayer = player
        onScreen.onBuffering = buffering
        onScreen.bind(player: player)
        canReadScreen = player != nil
        generated.bind(player: player, audioSource: { item, start in
            // A device remux's own fragments, else any other HLS stream's
            // segments; a file the player reads directly needs neither.
            if let remux = try await MatroskaCaptionAudio.source(item: item, start: start) { return remux }
            return try await StreamCaptionAudio.source(item: item, start: start)
        })
        if autoSyncPlayer !== player {
            autoSyncPlayer = player
            autoSync.setOpener(player.map(Self.speechReaderOpener(for:)))
        }
    }
    @ObservationIgnored private weak var autoSyncPlayer: AVPlayer?

    /// The audio an AVPlayer plays, for subtitle auto-sync: the same sources AI captions use, read with no
    /// speech model. A stream is read a minute ahead (about what the player buffers itself), a file on this
    /// device as far as it takes.
    private static func speechReaderOpener(for player: AVPlayer) -> SpeechReaderOpener {
        { [weak player] start in
            guard let player, let item = player.currentItem else { return nil }
            if let remux = try await MatroskaCaptionAudio.source(item: item, start: start) {
                return (RAVESpeechActivityReader(source: remux, start: start), SubtitleAutoSync.streamLookahead)
            }
            if let stream = try await StreamCaptionAudio.source(item: item, start: start) {
                return (RAVESpeechActivityReader(source: stream, start: start), SubtitleAutoSync.streamLookahead)
            }
            let asset = item.asset
            if (asset as? AVURLAsset)?.url.pathExtension.lowercased() == "m3u8" { return nil }
            let trackID = item.tracks.first { $0.isEnabled && $0.assetTrack?.mediaType == .audio }?.assetTrack?.trackID
            let isLocal = (asset as? AVURLAsset)?.url.isFileURL == true
            let reader = try await RAVESpeechActivityReader(asset: asset, trackID: trackID, start: start)
            return (reader, isLocal ? SubtitleAutoSync.fileLookahead : SubtitleAutoSync.streamLookahead)
        }
    }
    func bindGeneratedFilm(_ player: FilmPlayer) {
        let resume = generated.enabled
        generated.stop()
        // The film player has no AVPlayer picture to read.
        stopOnScreenText()
        onScreen.bind(player: nil)
        analysisPlayer = nil
        canReadScreen = false
        generated.onBuffering = { [weak player] held in player?.setAnalysisBuffering(held) }
        generated.bindExternal(position: { [weak player] in player?.currentTime ?? 0 },
            duration: { [weak player] in player?.duration ?? 0 },
            speed: { [weak player] in player?.speed ?? 1 },
            playing: { [weak player] in player?.isPlaying == true && player?.analysisBuffering == false },
            source: { [weak player] start in
                guard let player else { throw URLError(.cancelled) }
                let filmSource = try await player.captionAudioSource(start: start)
                return RAVECaptionAudioSource {
                    try await filmSource.next().map { RAVECaptionAudioChunk(buffer: $0.buffer, time: $0.time) }
                }
            })
        canGenerate = player.hasAudioScene
        if resume, canGenerate { generated.start() }
        autoSyncPlayer = nil
        // The film's object-audio scene, as AI captions read it.
        let opener: SpeechReaderOpener = { [weak player] start in
            guard let player else { return nil }
            let filmSource = try player.captionAudioSource(start: start)
            let source = RAVECaptionAudioSource {
                try await filmSource.next().map { RAVECaptionAudioChunk(buffer: $0.buffer, time: $0.time) }
            }
            return (RAVESpeechActivityReader(source: source, start: start), SubtitleAutoSync.streamLookahead)
        }
        autoSync.setOpener(player.hasAudioScene ? opener : nil)
    }
    func selectGenerated() {
        guard canGenerate else { return }
        if selected == Self.generatedTrack, generated.enabled {
            select(nil)
            return
        }
        translator.stop()
        fetchTask?.cancel()
        selectionMadeForSource = true
        viewerPicked = true
        activeSaved = nil
        autoSync.cancel()
        autoSync.clearNotice()
        selected = Self.generatedTrack
        cues = nil; error = nil; isFetching = false
        generated.start()
    }
    private(set) var tracks: [LibrarySubtitleTrack] = []
    /// What the source can translate its captions into, by name.
    private(set) var translationOptions: [SubtitleTranslationLanguage] = []
    private(set) var selected: LibrarySubtitleTrack?
    /// Why the last file the viewer picked couldn't be used.
    private(set) var fileError: String?
    /// Files the viewer picked for this video, already parsed, by track id.
    @ObservationIgnored private var pickedCues: [Int: RAVESubtitleTrack] = [:]
    @ObservationIgnored private var pickedTracks: [LibrarySubtitleTrack] = []
    @ObservationIgnored private var nextPickedID = 1_000_000
    private var selectionMadeForSource = false
    /// The parsed cues of `selected`, once fetched.
    private(set) var cues: RAVESubtitleTrack?
    private(set) var isFetching = false
    /// What is making the viewer wait, for the badge in the picture's corner:
    /// AI captions getting ready (a model downloading or compiling), a
    /// subtitle track being fetched (a Jellyfin stream or whole file), the
    /// speaker model downloading. Nil when nothing is.
    var activity: SubtitleActivity? {
        if let wait = generated.activity {
            return SubtitleActivity(title: wait.title, fraction: wait.fraction)
        }
        if isFetching, selected != nil {
            return SubtitleActivity(title: String(localized: "Loading subtitles…", comment: "Badge in the picture's corner while a subtitle track is fetched"), fraction: nil)
        }
        if let progress = RAVESpeakerModel.shared.progress {
            return SubtitleActivity(title: String(localized: "Downloading speaker labels", comment: "Badge in the picture's corner while the speaker model downloads"), fraction: progress)
        }
        return nil
    }
    private(set) var error: String?
    /// Seconds; positive shows each cue later. A change to a stored subtitle's timing is kept with it
    /// (and, on the server, for every device).
    var delay: Double = 0 {
        didSet {
            guard delay != oldValue, !applyingSavedDelay else { return }
            persistDelaySoon()
            // The viewer's own timing: stop listening, and the notice no longer describes what is applied.
            if !autoSync.isApplying {
                autoSync.cancel()
                autoSync.clearNotice()
            }
        }
    }
    /// The player's position, where a streamed track starts and what a seek
    /// is measured against. Set by the player that owns this controller.
    @ObservationIgnored var playhead: @MainActor () -> Double = { 0 }

    @ObservationIgnored private var source: SubtitleSource?
    @ObservationIgnored private var listTask: Task<Void, Never>?
    @ObservationIgnored private var fetchTask: Task<Void, Never>?
    /// Parsed tracks of the current item, so switching back is instant.
    @ObservationIgnored private var parsed: [Int: RAVESubtitleTrack] = [:]

    /// The track time for a picture showing `filmTime`.
    func cueTime(forFilmTime filmTime: Double) -> Double { filmTime - delay }

    /// Lists `source`'s tracks and starts the preferred one. Nil clears.
    /// `keepingPickedFile` is for a reload of the same video's source (the
    /// remux opening): the files the viewer picked, and the timing, stay.
    func load(_ source: SubtitleSource?, keepingPickedFile: Bool = false) {
        guard source?.id != self.source?.id else {
            // Nothing before, nothing now: a different video with no
            // subtitles of its own must not inherit the last one's file.
            if source == nil, !keepingPickedFile { reset() }
            return
        }
        reset(keepingPickedFile: keepingPickedFile)
        self.source = source
        guard let source else { return }
        listTask = Task { [weak self] in
            do {
                let tracks = try await source.tracks()
                guard let self, !Task.isCancelled else { return }
                self.tracks = tracks + self.pickedTracks
                if let languages = source.translationLanguages, let found = try? await languages(), !Task.isCancelled {
                    self.translationOptions = found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                }
                if !self.selectionMadeForSource, let initial = SubtitlePreference.initialTrack(in: tracks) {
                    self.fetch(initial)
                }
                AppLogger.subtitles.info("\(tracks.count, privacy: .public) subtitle tracks, \(tracks.filter(\.isPlayable).count, privacy: .public) playable")
            } catch {
                guard !Task.isCancelled else { return }
                AppLogger.subtitles.error("Subtitle tracks failed: \(error.localizedDescription) (\(error.logCode, privacy: .public))")
            }
        }
    }

    /// Lists the source's tracks again, after the server gained one, and returns the ones that are new.
    func refreshTracks() async -> [LibrarySubtitleTrack] {
        guard let source, let found = try? await source.tracks() else { return [] }
        let known = Set(tracks.map(\.id))
        tracks = found + pickedTracks
        return found.filter { !known.contains($0.id) }
    }

    // MARK: Files the viewer picked

    /// Whether a player's control bar has a Subtitles menu: something to
    /// choose from, or a file to pick.
    var offersMenu: Bool { !tracks.isEmpty || canGenerate || canReadScreen || Self.canPickFile }

    /// Shows the source's machine translation of its captions into
    /// `language`, which joins the track list while it is the one showing.
    func selectTranslation(_ language: SubtitleTranslationLanguage) {
        let track = LibrarySubtitleTrack.translated(to: language.code)
        if !tracks.contains(track) { tracks.append(track) }
        select(track)
    }

    /// Whether a player can offer a file picker: every platform but tvOS,
    /// which has no document picker.
    static var canPickFile: Bool {
        #if os(tvOS)
        false
        #else
        true
        #endif
    }

    /// Reads an SRT or WebVTT file the viewer chose and shows it. It joins the
    /// track list under the file's name; picking the same name again
    /// replaces the earlier one. Works with no source at all.
    func loadFile(at url: URL, saved: ActiveSavedSubtitle? = nil) async {
        fileError = nil
        // Not security-scoped when the file is already in the app's container.
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            let cues = try await Task.detached(priority: .userInitiated) {
                let data = try Data(contentsOf: url)
                // UTF-16 files (Windows tools write them) carry a byte-order mark.
                if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]),
                   let text = String(data: data, encoding: .utf16) {
                    return try RAVESubtitleTrack(text: text)
                }
                return try RAVESubtitleTrack(data: data)
            }.value
            let name = url.lastPathComponent
            if let old = pickedTracks.first(where: { $0.name == name }) {
                pickedTracks.removeAll { $0 == old }
                pickedCues[old.id] = nil
                tracks.removeAll { $0 == old }
                if selected == old { selected = nil }
            }
            let track = LibrarySubtitleTrack(id: nextPickedID, sourceId: "file", language: nil, name: name)
            nextPickedID += 1
            pickedTracks.append(track)
            pickedCues[track.id] = cues
            tracks.append(track)
            show(picked: track)
            activeSaved = saved
            if saved == nil { viewerPicked = true }
            if let saved {
                applyingSavedDelay = true
                delay = saved.delay
                applyingSavedDelay = false
            }
            considerAutoSync()
            AppLogger.subtitles.info("Subtitle file picked: \(cues.cues.count, privacy: .public) cues")
        } catch {
            fileError = error.localizedDescription
            AppLogger.subtitles.error("Subtitle file failed: \(error.localizedDescription) (\(error.logCode, privacy: .public))")
        }
    }

    // MARK: Stored subtitles

    /// Once the video's query is known (and again when it is refined), shows the SubDL subtitle stored for it
    /// in the viewer's language, with the timing kept beside it, unless the viewer already chose something.
    private func scheduleSavedRestore() {
        restoreTask?.cancel()
        guard let query = onlineQuery, !viewerPicked, activeSaved == nil,
              !query.title.isEmpty || query.fileName?.isEmpty == false else { return }
        restoreTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            await self?.restoreSavedSubtitle(for: query)
        }
    }

    private func restoreSavedSubtitle(for query: OnlineSubtitleQuery) async {
        let language = OnlineSubtitleStores.twoLetter(SubtitlePreference.languageCode ?? Locale.current.language.languageCode?.identifier ?? "en")
        let store = await OnlineSubtitleStores.store(for: query)
        guard let saved = await store.saved(for: query).first(where: { $0.language == language }),
              !Task.isCancelled, !viewerPicked, activeSaved == nil, onlineQuery == query else { return }
        var result = OnlineSubtitleResult(release: saved.release, language: saved.language, author: nil, hearingImpaired: false,
                                          isFullSeason: false, nID: saved.id, matchScore: nil)
        result.isSaved = true
        guard let url = try? await store.file(for: result, query: query),
              !Task.isCancelled, !viewerPicked, activeSaved == nil, onlineQuery == query else { return }
        await loadFile(at: url, saved: ActiveSavedSubtitle(store: store, id: saved.id, query: query, delay: saved.delay))
        AppLogger.subtitles.info("Stored subtitle restored, timing \(saved.delay, privacy: .public) s")
    }

    /// Starts subtitle auto-sync for the stored subtitle showing, if there is one and it qualifies.
    func considerAutoSync() {
        guard let saved = activeSaved, let selected, let cues = pickedCues[selected.id] else { return }
        autoSync.consider(saved, cues: cues.cues, delay: delay)
    }

    /// The auto-sync notice for the subtitle showing now.
    var autoSyncNotice: SubtitleAutoSyncNotice? {
        guard let notice = autoSync.notice, notice.subtitleID == syncSubtitleID else { return nil }
        return notice
    }

    /// What auto-sync calls the subtitle showing: the stored one's id, else the track's.
    var syncSubtitleID: String? { activeSaved?.id ?? selected.map { "track:\($0.id)" } }

    /// "Sync Subtitles Automatically": listens to the film now and matches the subtitle showing.
    func syncSubtitlesNow() { autoSync.syncNow() }

    /// Whether that request has something to read and something to match.
    var canSyncNow: Bool { selected != nil && cues != nil && autoSync.canListen }

    /// Writes the timing of the stored subtitle on screen back to its store, a moment after the last change.
    private func persistDelaySoon() {
        guard let active = activeSaved else { return }
        delayTask?.cancel()
        let seconds = (delay * 1000).rounded() / 1000
        delayTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            await active.store.setDelay(seconds, for: active.id, query: active.query)
        }
    }

    /// Makes a picked file the shown track. Not remembered for later films:
    /// a file belongs to the video it was picked for.
    private func show(picked track: LibrarySubtitleTrack) {
        autoSync.cancel()
        autoSync.clearNotice()
        selectionMadeForSource = true
        translator.stop()
        generated.stop()
        fetchTask?.cancel()
        selected = track
        cues = pickedCues[track.id]
        error = nil
        isFetching = false
    }

    /// The user's pick from the menu; remembered for later films.
    func select(_ track: LibrarySubtitleTrack?) {
        if let track, pickedCues[track.id] != nil {
            show(picked: track)
            return
        }
        selectionMadeForSource = true
        viewerPicked = true
        activeSaved = nil
        autoSync.cancel()
        autoSync.clearNotice()
        translator.stop()
        generated.stop()
        // A translation is the viewer's choice for this video, not their language.
        if track?.isTranslated != true { SubtitlePreference.remember(track) }
        guard let track else {
            fetchTask?.cancel()
            selected = nil
            cues = nil
            error = nil
            isFetching = false
            return
        }
        fetch(track)
    }

    func reset(keepingPickedFile keep: Bool = false) {
        translator.stop()
        generated.stop()
        stopOnScreenText()
        listTask?.cancel()
        fetchTask?.cancel()
        let keptSelection = keep ? selected.flatMap { pickedCues[$0.id] != nil ? $0 : nil } : nil
        source = nil
        tracks = keep ? pickedTracks : []
        translationOptions = []
        selected = keptSelection
        selectionMadeForSource = keptSelection != nil
        cues = keptSelection.flatMap { pickedCues[$0.id] }
        error = nil
        fileError = nil
        isFetching = false
        if !keep {
            autoSync.cancel()
            autoSync.clearNotice()
            restoreTask?.cancel()
            delayTask?.cancel()
            viewerPicked = false
            activeSaved = nil
            applyingSavedDelay = true
            delay = 0
            applyingSavedDelay = false
            pickedTracks = []
            pickedCues = [:]
        }
        parsed = [:]
    }

    // MARK: Translation

    /// The video has automatic captions a translation can start from.
    var hasAutoCaptions: Bool { tracks.contains(where: \.isAutoGenerated) }
    /// Their language, as the source tags it ("en", "de").
    var autoCaptionLanguage: String? { tracks.first(where: \.isAutoGenerated)?.language }
    /// Something a translation can start from: automatic captions or AI Captions.
    var canTranslate: Bool { canGenerate || hasAutoCaptions }

    /// The automatic captions' cues, read whole.
    func autoCaptionCues() async throws -> [RAVESubtitleCue] {
        guard let source, let track = try await source.tracks().first(where: \.isAutoGenerated) else {
            throw URLError(.resourceUnavailable)
        }
        let data = try await source.data(track)
        return try await Task.detached(priority: .userInitiated) { try RAVESubtitleTrack(data: data).cues }.value
    }

    /// Makes `track` the shown one while the translator fills in its cues.
    func beginTranslated(_ track: LibrarySubtitleTrack) {
        fetchTask?.cancel()
        selectionMadeForSource = true
        generated.stop()
        selected = track
        cues = nil
        error = nil
        isFetching = false
    }

    func showTranslated(_ cues: RAVESubtitleTrack) {
        self.cues = cues
    }

    private func fetch(_ track: LibrarySubtitleTrack) {
        guard track.isPlayable, let source else { return }
        fetchTask?.cancel()
        selected = track
        error = nil
        if let live = source.live?(track, { [weak self] in self?.playhead() ?? 0 }) {
            cues = nil
            isFetching = true
            fetchTask = Task { [weak self] in
                for await cues in live {
                    guard let self, !Task.isCancelled, self.selected == track else { return }
                    self.cues = cues
                    self.isFetching = false
                }
            }
            return
        }
        if let cached = parsed[track.id] {
            cues = cached
            isFetching = false
            return
        }
        cues = nil
        isFetching = true
        if track.isText || track.isBitmap, track.isEmbedded, let progressive = source.progressive {
            fetchTask = Task { [weak self] in
                await self?.stream(track, progressive: progressive, fallback: source)
            }
            return
        }
        fetchWhole(track, from: source)
    }

    private func fetchWhole(_ track: LibrarySubtitleTrack, from source: SubtitleSource) {
        fetchTask = Task { [weak self] in
            do {
                let data = try await source.data(track)
                let isBitmap = track.isBitmap
                let trackID = track.id
                let cues = try await Task.detached(priority: .userInitiated) {
                    isBitmap ? try PGSSupFile.track(from: data, trackID: trackID) : try RAVESubtitleTrack(data: data)
                }.value
                guard let self, !Task.isCancelled, self.selected == track else { return }
                self.parsed[track.id] = cues
                self.cues = cues
                self.isFetching = false
                AppLogger.subtitles.info("Subtitle track \(track.id, privacy: .public): \(cues.cues.count, privacy: .public) cues")
            } catch {
                guard let self, !Task.isCancelled, self.selected == track else { return }
                self.isFetching = false
                self.error = error.localizedDescription
                AppLogger.subtitles.error("Subtitle track \(track.id, privacy: .public) failed: \(error.localizedDescription) (\(error.logCode, privacy: .public))")
            }
        }
    }

    // MARK: Streamed tracks

    /// How a streamed run ended.
    private enum RunEnd {
        /// The window was read (`wholeTrack` false), or the server sent the whole track.
        case finished(wholeTrack: Bool)
        /// The playhead left what the run covers; start again there.
        case moved
        /// The source can't stream this track (no plugin route): fetch it whole.
        case unsupported
    }

    /// Where a run for a playhead at `time` starts: a little before it, for
    /// a cue already showing, and from the top near the beginning, where one
    /// run gets the whole track (which the server then keeps).
    private static func runStart(at time: Double) -> Double {
        time < 90 ? 0 : time - 30
    }

    /// How much of the film one request asks the server for (`durationSeconds`).
    /// An embedded stream sits among the picture's bytes, so extracting it
    /// reads all the video in between: a run to the end of a UHD remux held
    /// the server's disk for ten minutes and stalled the film's own picture
    /// (device, 2026-11-23). A run covers this much from where it starts;
    /// the next is asked for as the playhead nears the end of what's here.
    nonisolated static let streamWindow: Double = 150
    /// A new window is requested when the playhead is this close to the end of the covered stretch.
    private static let streamLookahead: Double = 45
    /// A window starts this far before the end of the last one, for a cue already showing.
    private static let streamOverlap: Double = 30

    /// `range` added to `ranges`, overlapping ones joined.
    private static func covering(_ ranges: [ClosedRange<Double>], adding range: ClosedRange<Double>) -> [ClosedRange<Double>] {
        var all = (ranges + [range]).sorted { $0.lowerBound < $1.lowerBound }
        var joined: [ClosedRange<Double>] = []
        while !all.isEmpty {
            var current = all.removeFirst()
            while let next = all.first, next.lowerBound <= current.upperBound {
                current = current.lowerBound...max(current.upperBound, next.upperBound)
                all.removeFirst()
            }
            joined.append(current)
        }
        return joined
    }

    private func stream(_ track: LibrarySubtitleTrack,
                        progressive: @escaping @Sendable (LibrarySubtitleTrack, Double) -> AsyncThrowingStream<SubtitleStreamChunk, Error>?,
                        fallback source: SubtitleSource) async {
        let began = Date.now
        var have: [RAVESubtitleCue] = []
        var covered: [ClosedRange<Double>] = []
        var failures = 0
        do {
            // A window at a time, ahead of the playhead for as long as the
            // track is chosen, and again after a seek outside what is here.
            while !Task.isCancelled, selected == track {
                let time = playhead()
                var start = Self.runStart(at: time)
                if let range = covered.first(where: { $0.contains(time) }) {
                    guard range.upperBound - time <= Self.streamLookahead else {
                        try await Task.sleep(for: .seconds(1))
                        continue
                    }
                    start = max(0, range.upperBound - Self.streamOverlap)
                }
                guard let run = progressive(track, start) else {
                    return fetchWhole(track, from: source)
                }
                do {
                    switch try await consume(run, of: track, from: start, merging: &have, began: began) {
                    case .unsupported:
                        AppLogger.subtitles.info("Subtitle track \(track.id, privacy: .public): no streaming route, fetching it whole")
                        return fetchWhole(track, from: source)
                    case .moved:
                        AppLogger.subtitles.info("Subtitle track \(track.id, privacy: .public): seek outside the window, streaming from \(Self.runStart(at: playhead()), format: .fixed(precision: 0), privacy: .public) s")
                    case .finished(let wholeTrack):
                        failures = 0
                        guard !Task.isCancelled, selected == track else { return }
                        if wholeTrack {
                            // The server kept the whole track from an earlier run.
                            let complete = RAVESubtitleTrack(cues: have)
                            parsed[track.id] = complete
                            cues = complete
                            isFetching = false
                            AppLogger.subtitles.info("Subtitle track \(track.id, privacy: .public): \(have.count, privacy: .public) cues, whole track in \(Date.now.timeIntervalSince(began), format: .fixed(precision: 1), privacy: .public) s")
                            return
                        }
                        covered = Self.covering(covered, adding: start...(start + Self.streamWindow))
                        cues = RAVESubtitleTrack(cues: have)
                        isFetching = false
                    }
                } catch where !(error is CancellationError) && failures < 3 && !have.isEmpty {
                    // One window failing (a busy server) shouldn't end the track's cues.
                    failures += 1
                    AppLogger.subtitles.error("Subtitle track \(track.id, privacy: .public): window at \(start, format: .fixed(precision: 0), privacy: .public) s failed (\(error.logCode, privacy: .public)), retrying")
                    try await Task.sleep(for: .seconds(5))
                }
            }
        } catch {
            guard !Task.isCancelled, selected == track else { return }
            if have.isEmpty {
                isFetching = false
                self.error = error.localizedDescription
            }
            AppLogger.subtitles.error("Subtitle track \(track.id, privacy: .public) stream failed: \(error.localizedDescription) (\(error.logCode, privacy: .public))")
        }
    }

    /// Reads one run (a window from `start`) into `have`, showing the cues
    /// as they come. Stops early when the playhead leaves the window, and
    /// once the cues pass its end (a server from before windows sends on to
    /// the end of the file, which costs it every byte of the film).
    private func consume(_ run: AsyncThrowingStream<SubtitleStreamChunk, Error>, of track: LibrarySubtitleTrack,
                         from start: Double,
                         merging have: inout [RAVESubtitleCue], began: Date) async throws -> RunEnd {
        do {
            for try await chunk in run {
                try Task.checkCancellation()
                guard selected == track else { throw CancellationError() }
                let data = chunk.data
                let isPGS = track.isBitmap, trackID = track.id, growing = !chunk.isFinished
                let received = await Task.detached(priority: .userInitiated) {
                    let parsed = isPGS ? try? PGSSupFile.track(from: data, trackID: trackID, isGrowing: growing)
                        : try? RAVESubtitleTrack(data: data)
                    return parsed?.cues ?? []
                }.value
                let reached = received.last?.start ?? start
                have = Self.merged(have, received)
                if !have.isEmpty {
                    if isFetching {
                        AppLogger.subtitles.info("Subtitle track \(track.id, privacy: .public): first cues after \(Date.now.timeIntervalSince(began), format: .fixed(precision: 1), privacy: .public) s")
                    }
                    cues = RAVESubtitleTrack(cues: have)
                    isFetching = false
                }
                if chunk.isFinished { return .finished(wholeTrack: chunk.isWholeTrack) }
                if chunk.isWholeTrack { continue }
                if reached >= start + Self.streamWindow { return .finished(wholeTrack: false) }
                // A seek past the window, or behind where it began.
                let time = playhead()
                if time > start + Self.streamWindow + 10 || time < start - 5 { return .moved }
            }
            return .finished(wholeTrack: false)
        } catch JellyfinLibraryError.http(_, 404) {
            return .unsupported
        }
    }

    /// `old` and `new` together in start order, each cue once.
    ///
    /// The same caption arrives from overlapping runs, and its end can differ
    /// between them: a run cut off before the clear that ends a PGS caption
    /// gives it a made-up end (start + `PGSSupFile.maximumSeconds`), the next
    /// run the real one. Keyed on the end too, both were kept, and the stale
    /// one drew over the caption after it (Shrek 3D at 5:45: four lines
    /// stacked under the picture, two bitmaps overprinted in it). A caption is
    /// one cue by its start and content; the earliest end seen is the truest,
    /// since a made-up end is always a maximum. Bitmap captions of one track
    /// then never run into the next: each display set replaces the screen's.
    static func merged(_ old: [RAVESubtitleCue], _ new: [RAVESubtitleCue]) -> [RAVESubtitleCue] {
        guard !old.isEmpty else { return endingAtNextBitmap(new) }
        var byKey: [CueKey: RAVESubtitleCue] = [:]
        for cue in old + new {
            let key = CueKey(cue)
            if let have = byKey[key], have.end <= cue.end { continue }
            byKey[key] = cue
        }
        return endingAtNextBitmap(byKey.values.sorted { ($0.start, $0.end) < ($1.start, $1.end) })
    }

    /// Each bitmap cue cut off where the next bitmap cue starts.
    static func endingAtNextBitmap(_ cues: [RAVESubtitleCue]) -> [RAVESubtitleCue] {
        var cues = cues
        var next: Double?
        for index in cues.indices.reversed() where cues[index].image != nil {
            if let next, cues[index].end > next, next > cues[index].start { cues[index].end = next }
            next = cues[index].start
        }
        return cues
    }

    private struct CueKey: Hashable {
        let start: Int
        /// A bitmap's id, else the text.
        let content: String

        init(_ cue: RAVESubtitleCue) {
            start = Int((cue.start * 1000).rounded())
            content = cue.image.map { "image \($0.id)" } ?? cue.plainText
        }
    }
}

/// A stored SubDL subtitle that is showing: where its timing is written back to.
struct ActiveSavedSubtitle: Sendable {
    var store: any OnlineSubtitleStore
    var id: String
    var query: OnlineSubtitleQuery
    var delay: Double
}
