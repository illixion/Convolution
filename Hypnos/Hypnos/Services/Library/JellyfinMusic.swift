import AVFoundation
import Foundation
import MediaPlayer
import RAVEMedia
import RAVEWatch
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct JellyfinMusicNameID: Codable, Hashable, Sendable {
    let Name: String
    let Id: String?
}

struct JellyfinMusicUserData: Codable, Hashable, Sendable {
    let IsFavorite: Bool?
    /// 0-10; the Jellyfin web UI ignores it, so stars are Hypnos's own view of it.
    let Rating: Double?
    let PlayCount: Int?
    let Likes: Bool?
    let LastPlayedDate: String?
}

struct JellyfinMusicStream: Codable, Hashable, Sendable {
    let `Type`: String?
    let Codec: String?
    let BitDepth: Int?
    let SampleRate: Int?
    let BitRate: Int?
    let Channels: Int?
}

struct JellyfinMusicItem: Codable, Identifiable, Hashable, Sendable {
    let Id: String
    let Name: String
    let `Type`: String?
    /// The file's container ("flac", "mp3", "mov,mp4,m4a,3gp,3g2,mj2"): what the music engine fetches.
    let Container: String?
    let AlbumId: String?
    let DateCreated: String?
    let ChildCount: Int?
    let IndexNumber: Int?
    /// The disc number on a song.
    let ParentIndexNumber: Int?
    let ProductionYear: Int?
    let Genres: [String]?
    let Overview: String?
    let AlbumPrimaryImageTag: String?
    let NormalizationGain: Double?
    let AlbumNormalizationGain: Double?
    let Album: String?
    let AlbumArtist: String?
    let AlbumArtists: [JellyfinMusicNameID]?
    let Artists: [String]?
    let ArtistItems: [JellyfinMusicNameID]?
    let RunTimeTicks: Int64?
    let ImageTags: [String: String]?
    let HasLyrics: Bool?
    let UserData: JellyfinMusicUserData?
    let MediaStreams: [JellyfinMusicStream]?
    /// Set on a playlist's songs; the handle for removing and moving that entry.
    let PlaylistItemId: String?
    /// True for local smart playlists; nil on Jellyfin items.
    let IsSmartPlaylist: Bool?
    var isSong: Bool { self.Type == "Audio" }

    init(
        Id: String,
        Name: String,
        Type: String? = nil,
        Container: String? = nil,
        AlbumId: String? = nil,
        DateCreated: String? = nil,
        ChildCount: Int? = nil,
        IndexNumber: Int? = nil,
        ParentIndexNumber: Int? = nil,
        ProductionYear: Int? = nil,
        Genres: [String]? = nil,
        Overview: String? = nil,
        AlbumPrimaryImageTag: String? = nil,
        NormalizationGain: Double? = nil,
        AlbumNormalizationGain: Double? = nil,
        Album: String? = nil,
        AlbumArtist: String? = nil,
        AlbumArtists: [JellyfinMusicNameID]? = nil,
        Artists: [String]? = nil,
        ArtistItems: [JellyfinMusicNameID]? = nil,
        RunTimeTicks: Int64? = nil,
        ImageTags: [String: String]? = nil,
        HasLyrics: Bool? = nil,
        UserData: JellyfinMusicUserData? = nil,
        MediaStreams: [JellyfinMusicStream]? = nil,
        PlaylistItemId: String? = nil,
        IsSmartPlaylist: Bool? = nil
    ) {
        self.Id = Id
        self.Name = Name
        self.Type = Type
        self.Container = Container
        self.AlbumId = AlbumId
        self.DateCreated = DateCreated
        self.ChildCount = ChildCount
        self.IndexNumber = IndexNumber
        self.ParentIndexNumber = ParentIndexNumber
        self.ProductionYear = ProductionYear
        self.Genres = Genres
        self.Overview = Overview
        self.AlbumPrimaryImageTag = AlbumPrimaryImageTag
        self.NormalizationGain = NormalizationGain
        self.AlbumNormalizationGain = AlbumNormalizationGain
        self.Album = Album
        self.AlbumArtist = AlbumArtist
        self.AlbumArtists = AlbumArtists
        self.Artists = Artists
        self.ArtistItems = ArtistItems
        self.RunTimeTicks = RunTimeTicks
        self.ImageTags = ImageTags
        self.HasLyrics = HasLyrics
        self.UserData = UserData
        self.MediaStreams = MediaStreams
        self.PlaylistItemId = PlaylistItemId
        self.IsSmartPlaylist = IsSmartPlaylist
    }
    var id: String { Id }
    var artist: String { AlbumArtist ?? Artists?.joined(separator: ", ") ?? String(localized: "Unknown Artist", comment: "Music: a song or album with no artist") }
    /// Who performs a song: its own artists, which differ from the album's on a compilation or a feature.
    var songArtist: String { Artists.flatMap { $0.isEmpty ? nil : $0.joined(separator: ", ") } ?? artist }
    /// The first audio stream, which is what a lossless badge is read from.
    var audioStream: JellyfinMusicStream? { MediaStreams?.first { $0.Type == "Audio" } }
    var albumArtistID: String? { AlbumArtists?.first?.Id }
    var artistID: String? { ArtistItems?.first?.Id }
    var seconds: Double { Double(RunTimeTicks ?? 0) / 10_000_000 }

    /// A navigation target made from what a song already knows about its album or artist.
    static func reference(id: String, name: String, type: String, artist: String? = nil) -> JellyfinMusicItem? {
        var object: [String: Any] = ["Id": id, "Name": name, "Type": type]
        if let artist { object["AlbumArtist"] = artist }
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return try? JSONDecoder().decode(JellyfinMusicItem.self, from: data)
    }
}

struct JellyfinMusicPage: Decodable, Sendable {
    let Items: [JellyfinMusicItem]
    let TotalRecordCount: Int?
}

/// What Jellyfin holds about one song's plays for the listener.
struct MusicPlayState: Sendable {
    let playCount: Int
    let played: Bool
    let lastPlayed: String?
}

/// What happens when a song ends: stop at the end of the queue, wrap around it, or play the same song again.
enum MusicRepeatMode: String, Codable, Sendable {
    case off, all, one
    var next: MusicRepeatMode { self == .off ? .all : self == .all ? .one : .off }
}

/// Complete observable state of a music player, mirrored onto remote controllers.
struct PeerMusicSnapshot: Codable, Equatable, Sendable {
    var queue: [JellyfinMusicItem]
    var currentIndex: Int?
    var isPlaying: Bool
    var isMuted: Bool
    var volume: Double
    var currentTime: Double
    var duration: Double
    var isShuffled: Bool
    var repeatMode: MusicRepeatMode
    var autoplayEnabled: Bool
    var error: String?
    /// Wall-clock timestamp when `currentTime` was sampled, for smooth local interpolation.
    var sampledAt: Date

    var current: JellyfinMusicItem? {
        guard let currentIndex, queue.indices.contains(currentIndex) else { return nil }
        return queue[currentIndex]
    }

    static let empty = PeerMusicSnapshot(
        queue: [],
        currentIndex: nil,
        isPlaying: false,
        isMuted: false,
        volume: 1,
        currentTime: 0,
        duration: 0,
        isShuffled: false,
        repeatMode: .off,
        autoplayEnabled: false,
        error: nil,
        sampledAt: Date()
    )
}

/// Commands a remote controller sends to a target device's music player.
enum PeerMusicCommand: Codable, Equatable, Sendable {
    case play(tracks: [JellyfinMusicItem], startIndex: Int, startPosition: Double?)
    case playShuffled(tracks: [JellyfinMusicItem])
    case playNext(items: [JellyfinMusicItem])
    case addToQueue(items: [JellyfinMusicItem])
    case removeFromQueue(index: Int)
    case moveInQueue(from: Int, to: Int)
    case jump(index: Int)
    case clearUpNext
    case pause
    case resume
    case toggle
    case next
    case previous
    case skipBack
    case seek(seconds: Double)
    case setVolume(Double)
    case toggleMute
    case toggleShuffle
    case toggleRepeat
    case toggleAutoplay
    case stop
}

enum JellyfinMusicAudioMode: String, CaseIterable, Identifiable {
    case speaker
    case music
    var id: String { rawValue }
    var title: String { self == .music ? String(localized: "Music Mode", comment: "Music audio mode") : String(localized: "Speaker Mode", comment: "Music audio mode") }
    var symbol: String { self == .music ? "music.note" : "hifispeaker" }
}

@MainActor
@Observable
final class JellyfinMusicSession {
    static let shared = JellyfinMusicSession()
    private(set) var queue: [JellyfinMusicItem] = []
    private(set) var current: JellyfinMusicItem?
    /// Where `current` sits in `queue`. A song can be queued twice, so a position (never the song's id) is what
    /// identifies "now playing", what Next advances from and what the Up Next list marks.
    private(set) var currentIndex: Int?
    private(set) var isPlaying = false
    private(set) var isMuted = false
    private(set) var volume = min(1, max(0, HypnosDefaults.store.object(forKey: "jellyfinMusic.volume") as? Double ?? 1))
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var audioMode = JellyfinMusicAudioMode(rawValue: HypnosDefaults.store.string(forKey: "jellyfinMusic.audioMode") ?? "") ?? .speaker
    private(set) var headLocked = HypnosDefaults.store.bool(forKey: "jellyfinMusic.headLocked")
    /// Even out song loudness with the server's `NormalizationGain` (Jellyfin's LUFS scan).
    private(set) var soundCheck = HypnosDefaults.store.bool(forKey: "jellyfinMusic.soundCheck")
    var isShuffled = false
    /// Whether the equalizer shapes the music (it filters the engine's output, so every song). Nil before playback.
    private(set) var eqResult: EQAttachResult?
    private(set) var repeatMode = MusicRepeatMode(rawValue: HypnosDefaults.store.string(forKey: "jellyfinMusic.repeatMode") ?? "") ?? .off
    /// Whether the queue wraps around: Repeat All, and Repeat One once the listener moves on by hand.
    var repeats: Bool { repeatMode != .off }
    /// Automatically queue similar tracks when the current queue finishes (like Apple Music Autoplay).
    private(set) var autoplayEnabled = HypnosDefaults.store.bool(forKey: "music.autoplayEnabled")
    var isAutoplayActive: Bool { autoplayEnabled && randomSource == nil && repeatMode == .off }
    var error: String?
    /// Seconds two songs overlap when one gives way to the next; 0 is Off (every join gapless).
    private(set) var crossfadeSeconds = min(12, max(0, HypnosDefaults.store.object(forKey: "jellyfinMusic.crossfadeSeconds") as? Double ?? 0))
    /// What a crossfade does between an album's consecutive tracks.
    private(set) var albumCrossfade = MusicAlbumCrossfade(rawValue: HypnosDefaults.store.string(forKey: "jellyfinMusic.crossfadeAlbums") ?? "") ?? .unlessSeamless
    /// How the playing song will give way to the next one, once that is planned.
    private(set) var upcomingTransition: MusicTimeline.Transition?
    /// Non-nil when this session is remotely controlling another paired Convolution instance.
    private(set) var remoteTargetID: String?
    private(set) var remoteTargetName: String?
    private(set) var remoteTargetSymbol: String?
    var isRemote: Bool { remoteTargetID != nil }
    /// Hooked by `PeerDeviceManager` to broadcast local state changes to subscribed controllers.
    @ObservationIgnored var onLocalStateChanged: ((PeerMusicSnapshot) -> Void)?
    /// Hooked by `PeerDeviceManager` to send playback commands to the active remote target.
    @ObservationIgnored var remoteCommandSender: ((PeerMusicCommand) -> Void)?
    @ObservationIgnored private var savedLocalSnapshot: PeerMusicSnapshot?
    @ObservationIgnored private var remoteClockTask: Task<Void, Never>?
    @ObservationIgnored private var lastStateBroadcast = Date.distantPast
    @ObservationIgnored private var orderedQueue: [JellyfinMusicItem] = []
    @ObservationIgnored private var randomSource: MusicRequest?
    @ObservationIgnored private var randomLibrary: (any MusicBackend)?
    @ObservationIgnored private var randomConfiguration: String?
    @ObservationIgnored private var refillTask: Task<Void, Never>?
    @ObservationIgnored private var autoplayTask: Task<Void, Never>?
    @ObservationIgnored private var queueGeneration = UUID()
    /// Plays the queue (`Services/Library/MusicEngine/`): decoded on the device, every join sample-exact.
    @ObservationIgnored private var engine: MusicPlaybackEngine?
    /// The playing song's handle in the engine.
    @ObservationIgnored private var currentToken: UUID?
    /// The next song, already handed to the engine behind the playing one, and how the two will join.
    @ObservationIgnored private var preloaded: (token: UUID, music: JellyfinMusicItem, index: Int, transition: MusicTimeline.Transition)?
    /// Songs whose original file the device couldn't read: fetched as a server FLAC instead.
    @ObservationIgnored private var transcodeIDs: Set<String> = []
    @ObservationIgnored private var lastFailureSkip = Date.distantPast
    /// How often a song whose download failed has been asked for again, by item. Cleared once a song plays.
    @ObservationIgnored private var downloadRetries: [String: Int] = [:]
    /// Fresh-fetch attempts after a song's audio failed to decode, per item. Decode errors (-50 on a progressive
    /// FLAC transcode) have been seen to clear on a later try of the same song, so a song is never skipped on the
    /// first one.
    @ObservationIgnored private var decodeRetries: [String: Int] = [:]
    @ObservationIgnored private var resumesAfterInterruption = false
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?
    private var playSessionId = UUID().uuidString
    private var progressTask: Task<Void, Never>?
    /// The playing song's play state as it was before Jellyfin counted this play (it counts at the start).
    private var startTask: Task<MusicPlayState?, Never>?
    private var lastProgressReport = Date.distantPast

    private init() {
        SleepTimer.shared.register(self) { [weak self] in
            guard let self, self.isPlaying else { return false }
            self.pause()
            return true
        }
    }

    // MARK: - Remote Control Bridge

    func enterRemoteMode(targetID: String, targetName: String, platformSymbol: String) {
        if !isRemote {
            // This device's own music stops: what plays now is the target's. Left playing, the
            // phone and the Apple TV were both heard, and the engine's progress kept writing
            // `currentTime` between the target's snapshots, so the clock jumped (2026-12-15).
            if isPlaying { pause() }
            savedLocalSnapshot = localSnapshot()
        }
        remoteTargetID = targetID
        remoteTargetName = targetName
        remoteTargetSymbol = platformSymbol
        applyRemoteSnapshot(.empty)
        startRemoteClockIfNeeded()
        configureRemoteCommands()
    }

    func exitRemoteMode() {
        remoteClockTask?.cancel()
        remoteClockTask = nil
        remoteTargetID = nil
        remoteTargetName = nil
        remoteTargetSymbol = nil
        if let saved = savedLocalSnapshot {
            savedLocalSnapshot = nil
            queue = saved.queue
            currentIndex = saved.currentIndex
            current = saved.current
            isPlaying = saved.isPlaying
            isMuted = saved.isMuted
            volume = saved.volume
            currentTime = saved.currentTime
            duration = saved.duration
            isShuffled = saved.isShuffled
            repeatMode = saved.repeatMode
            autoplayEnabled = saved.autoplayEnabled
            error = saved.error
        }
        publishNowPlaying()
    }

    func applyRemoteSnapshot(_ snapshot: PeerMusicSnapshot) {
        guard isRemote else { return }
        queue = snapshot.queue
        currentIndex = snapshot.currentIndex
        current = snapshot.current
        isPlaying = snapshot.isPlaying
        isMuted = snapshot.isMuted
        volume = snapshot.volume
        duration = snapshot.duration
        let elapsed = snapshot.isPlaying ? max(0, Date().timeIntervalSince(snapshot.sampledAt)) : 0
        let adjusted = snapshot.currentTime + elapsed
        currentTime = snapshot.duration > 0 ? min(adjusted, snapshot.duration) : adjusted
        isShuffled = snapshot.isShuffled
        repeatMode = snapshot.repeatMode
        autoplayEnabled = snapshot.autoplayEnabled
        error = snapshot.error
        startRemoteClockIfNeeded()
        publishNowPlaying()
    }

    func setRemoteError(_ message: String) {
        guard isRemote else { return }
        error = message
    }

    func localSnapshot() -> PeerMusicSnapshot {
        if isRemote, let saved = savedLocalSnapshot {
            return saved
        }
        return PeerMusicSnapshot(
            queue: queue,
            currentIndex: currentIndex,
            isPlaying: isPlaying,
            isMuted: isMuted,
            volume: volume,
            currentTime: currentTime,
            duration: duration,
            isShuffled: isShuffled,
            repeatMode: repeatMode,
            autoplayEnabled: autoplayEnabled,
            error: error,
            sampledAt: Date()
        )
    }

    /// Executes a playback command received from a paired remote controller.
    func applyRemoteCommand(_ command: PeerMusicCommand) {
        switch command {
        case .play(let tracks, let startIndex, let startPosition):
            guard !tracks.isEmpty else { return }
            let idx = tracks.indices.contains(startIndex) ? startIndex : 0
            if let pos = startPosition, pos > 0, let backend = activeBackend() {
                resetRandomSource()
                isShuffled = false
                queue = tracks
                orderedQueue = tracks
                start(at: idx, backend: backend, from: pos)
            } else {
                play(tracks[idx], from: tracks, at: idx)
            }
        case .playShuffled(let tracks):
            playShuffled(tracks)
        case .playNext(let items):
            playNext(items)
        case .addToQueue(let items):
            addToQueue(items)
        case .removeFromQueue(let index):
            removeFromQueue(at: index)
        case .moveInQueue(let from, let to):
            moveInQueue(from: from, to: to)
        case .jump(let index):
            jump(to: index)
        case .clearUpNext:
            clearUpNext()
        case .pause:
            pause()
        case .resume:
            resume()
        case .toggle:
            toggle()
        case .next:
            next()
        case .previous:
            previous()
        case .skipBack:
            skipBack()
        case .seek(let seconds):
            seek(to: seconds)
        case .setVolume(let value):
            setVolume(value)
        case .toggleMute:
            toggleMute()
        case .toggleShuffle:
            toggleShuffle()
        case .toggleRepeat:
            toggleRepeat()
        case .toggleAutoplay:
            toggleAutoplay()
        case .stop:
            stop()
        }
    }

    private func broadcastLocalState(throttled: Bool = false) {
        guard !isRemote, let onLocalStateChanged else { return }
        if throttled, Date().timeIntervalSince(lastStateBroadcast) < 5 { return }
        lastStateBroadcast = Date()
        onLocalStateChanged(localSnapshot())
    }

    private func startRemoteClockIfNeeded() {
        remoteClockTask?.cancel()
        remoteClockTask = nil
        guard isRemote, isPlaying else { return }
        remoteClockTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.isRemote, self.isPlaying else { return }
                let next = self.currentTime + 1
                self.currentTime = self.duration > 0 ? min(next, self.duration) : next
            }
        }
    }

    // MARK: - Starting playback

    /// Play `track` as part of `tracks`. `index` names the entry when the same song is in the list twice.
    func play(_ track: JellyfinMusicItem, from tracks: [JellyfinMusicItem]? = nil, at index: Int? = nil) {
        if isRemote {
            let list = tracks ?? [track]
            let idx: Int
            if let index, list.indices.contains(index) { idx = index }
            else if let found = list.firstIndex(of: track) { idx = found }
            else { idx = 0 }
            remoteCommandSender?(.play(tracks: list, startIndex: idx, startPosition: nil))
            return
        }
        guard let backend = activeBackend() else { error = String(localized: "Configure a music library in Settings first.", comment: "Music error"); return }
        resetRandomSource()
        isShuffled = false
        queue = tracks ?? [track]
        orderedQueue = queue
        if let index, queue.indices.contains(index) {
            start(at: index, backend: backend)
        } else if let found = queue.firstIndex(of: track) {
            start(at: found, backend: backend)
        } else {
            queue = [track]; orderedQueue = queue
            start(at: 0, backend: backend)
        }
    }

    /// Shuffle a concrete album/playlist once, then walk it without repeating
    /// tracks until the queue has completed (or Repeat wraps it).
    func playShuffled(_ tracks: [JellyfinMusicItem]) {
        guard !tracks.isEmpty else { return }
        if isRemote {
            remoteCommandSender?(.playShuffled(tracks: tracks))
            return
        }
        guard let backend = activeBackend() else { return }
        resetRandomSource()
        orderedQueue = tracks
        queue = tracks.shuffled()
        isShuffled = true
        start(at: 0, backend: backend)
    }

    func playRandomPage(_ tracks: [JellyfinMusicItem], source: MusicRequest, library: any MusicBackend) {
        guard !tracks.isEmpty else { return }
        if isRemote {
            remoteCommandSender?(.playShuffled(tracks: tracks))
            return
        }
        playShuffled(tracks)
        randomSource = source
        randomLibrary = library
        randomConfiguration = MusicService.shared.configurationKey
    }

    func next() {
        if isRemote { remoteCommandSender?(.next); return }
        guard let currentIndex, let backend = activeBackend() else { return }
        if currentIndex + 1 < queue.count {
            start(at: currentIndex + 1, backend: backend)
        } else if let randomSource, let randomLibrary {
            refillRandomQueue(source: randomSource, library: randomLibrary)
        } else if repeats, !queue.isEmpty {
            start(at: 0, backend: backend)
        } else if isAutoplayActive {
            refillAutoplayAndAdvance(backend: backend)
        } else { stop() }
    }

    func previous() {
        if isRemote { remoteCommandSender?(.previous); return }
        guard let currentIndex, let backend = activeBackend() else { return }
        if currentTime > 3 { seek(to: 0); return }
        let previous = currentIndex > 0 ? currentIndex - 1 : (repeats ? queue.count - 1 : -1)
        guard previous >= 0 else { seek(to: 0); return }
        start(at: previous, backend: backend)
    }

    /// The song a Next would play, when it is already known: not at the end of a queue that stops there, and not a
    /// random queue's refill, which has yet to be fetched. What the title shows peeking in while it is flicked.
    var nextItem: JellyfinMusicItem? {
        guard let currentIndex else { return nil }
        if currentIndex + 1 < queue.count { return queue[currentIndex + 1] }
        if randomSource == nil, repeats, !queue.isEmpty { return queue[0] }
        return nil
    }

    /// The song before the playing one. Unlike the Previous button (which first restarts a song that has played
    /// for a few seconds) this is always the song before: a deliberate flick back means it.
    var previousItem: JellyfinMusicItem? {
        guard let currentIndex else { return nil }
        if currentIndex > 0 { return queue[currentIndex - 1] }
        return repeats && queue.count > 1 ? queue[queue.count - 1] : nil
    }

    /// Go to the song before this one, whatever the clock says. Does nothing at the start of a queue that stops there.
    func skipBack() {
        if isRemote { remoteCommandSender?(.skipBack); return }
        guard let currentIndex, previousItem != nil, let backend = activeBackend() else { return }
        start(at: currentIndex > 0 ? currentIndex - 1 : queue.count - 1, backend: backend)
    }

    /// Jump to an entry of the queue (a tap in Up Next).
    func jump(to index: Int) {
        if isRemote { remoteCommandSender?(.jump(index: index)); return }
        guard queue.indices.contains(index), let backend = activeBackend() else { return }
        start(at: index, backend: backend)
    }

    // MARK: - Editing the queue

    /// Put `item` right behind the playing song. With nothing playing it simply starts.
    func playNext(_ item: JellyfinMusicItem) {
        if isRemote { remoteCommandSender?(.playNext(items: [item])); return }
        insert([item], at: (currentIndex ?? -1) + 1)
    }
    func playNext(_ items: [JellyfinMusicItem]) {
        if isRemote { remoteCommandSender?(.playNext(items: items)); return }
        insert(items, at: (currentIndex ?? -1) + 1)
    }
    /// Put `items` at the end of the queue.
    func addToQueue(_ items: [JellyfinMusicItem]) {
        if isRemote { remoteCommandSender?(.addToQueue(items: items)); return }
        insert(items, at: queue.count)
    }

    private func insert(_ items: [JellyfinMusicItem], at position: Int) {
        guard !items.isEmpty else { return }
        guard current != nil, currentIndex != nil else { play(items[0], from: items); return }
        let at = min(max(0, position), queue.count)
        queue.insert(contentsOf: items, at: at)
        if let currentIndex, at <= currentIndex { self.currentIndex = currentIndex + items.count }
        // A random-refill queue is finished once the listener adds to it by hand.
        syncOrderedQueueAfterEdit(adding: items)
        refreshPreload()
        broadcastLocalState()
    }

    /// Remove an entry. The playing song can't be removed (Next skips past it).
    func removeFromQueue(at index: Int) {
        if isRemote { remoteCommandSender?(.removeFromQueue(index: index)); return }
        guard queue.indices.contains(index), index != currentIndex else { return }
        queue.remove(at: index)
        if let currentIndex, index < currentIndex { self.currentIndex = currentIndex - 1 }
        if !isShuffled { orderedQueue = queue }
        refreshPreload()
        broadcastLocalState()
    }

    /// Move an entry so it ends up at `destination` in the new order.
    func moveInQueue(from source: Int, to destination: Int) {
        if isRemote { remoteCommandSender?(.moveInQueue(from: source, to: destination)); return }
        guard queue.indices.contains(source), queue.indices.contains(destination), source != destination else { return }
        let entry = queue.remove(at: source)
        queue.insert(entry, at: destination)
        if let currentIndex {
            if currentIndex == source { self.currentIndex = destination }
            else if source < currentIndex, destination >= currentIndex { self.currentIndex = currentIndex - 1 }
            else if source > currentIndex, destination <= currentIndex { self.currentIndex = currentIndex + 1 }
        }
        if !isShuffled { orderedQueue = queue }
        refreshPreload()
        broadcastLocalState()
    }

    private func syncOrderedQueueAfterEdit(adding items: [JellyfinMusicItem]) {
        if isShuffled { orderedQueue.append(contentsOf: items) } else { orderedQueue = queue }
    }

    private func refillRandomQueue(source: MusicRequest, library: any MusicBackend) {
        guard refillTask == nil else { return }
        let ticket = queueGeneration
        let lastID = current?.id
        refillTask = Task {
            defer { if ticket == queueGeneration { refillTask = nil } }
            do {
                let page = try await library.musicPage(source, start: 0)
                try Task.checkCancellation()
                guard ticket == queueGeneration, randomConfiguration == MusicService.shared.configurationKey else { return }
                // Avoid an immediate repeat across random pages when possible.
                let candidates = page.Items.filter { $0.id != lastID }
                let tracks = candidates.isEmpty ? page.Items : candidates
                guard !tracks.isEmpty else { stop(); return }
                playRandomPage(tracks, source: source, library: library)
            } catch is CancellationError {
            } catch {
                guard ticket == queueGeneration else { return }
                self.error = error.localizedDescription
                stop()
            }
        }
    }

    private func prefetchAutoplayIfNeeded(backend: any MusicBackend) {
        guard isAutoplayActive, autoplayTask == nil, let currentIndex, currentIndex + 1 >= queue.count else { return }
        let ticket = queueGeneration
        let seeds = Array(queue.suffix(3))
        let excluding = Set(queue.map(\.id))
        let configKey = backend.configurationKey
        autoplayTask = Task {
            defer { if ticket == queueGeneration { autoplayTask = nil } }
            do {
                let added = try await backend.autoplayTracks(seededBy: seeds, excluding: excluding, limit: 15)
                try Task.checkCancellation()
                guard ticket == queueGeneration, isAutoplayActive,
                      MusicService.shared.current?.configurationKey ?? configKey == configKey,
                      !added.isEmpty else { return }
                queue.append(contentsOf: added)
                orderedQueue.append(contentsOf: added)
                refreshPreload()
            } catch {}
        }
    }

    private func refillAutoplayAndAdvance(backend: any MusicBackend) {
        guard autoplayTask == nil else { return }
        let ticket = queueGeneration
        let seeds = Array(queue.suffix(3))
        let excluding = Set(queue.map(\.id))
        let nextIndex = queue.count
        autoplayTask = Task {
            defer { if ticket == queueGeneration { autoplayTask = nil } }
            do {
                let added = try await backend.autoplayTracks(seededBy: seeds, excluding: excluding, limit: 15)
                try Task.checkCancellation()
                guard ticket == queueGeneration, !added.isEmpty else { stop(); return }
                queue.append(contentsOf: added)
                orderedQueue.append(contentsOf: added)
                start(at: nextIndex, backend: backend)
            } catch {
                guard ticket == queueGeneration else { return }
                stop()
            }
        }
    }

    /// Whether the queue refills itself from the server when it runs out (a library or artist shuffle).
    var hasRandomRefill: Bool { randomSource != nil }

    private func resetRandomSource() {
        queueGeneration = UUID()
        refillTask?.cancel()
        refillTask = nil
        autoplayTask?.cancel()
        autoplayTask = nil
        randomSource = nil
        randomLibrary = nil
        randomConfiguration = nil
    }

    func pause() {
        if isRemote { remoteCommandSender?(.pause); return }
        // A queued network result must not restart music after an explicit pause.
        queueGeneration = UUID()
        refillTask?.cancel()
        refillTask = nil
        engine?.setPlaying(false)
        isPlaying = false
        publishNowPlaying()
        broadcastLocalState()
    }
    func toggle() {
        if isRemote { remoteCommandSender?(.toggle); return }
        guard currentToken != nil else { return }
        if isPlaying { pause() } else { resume() }
    }
    private func resume() {
        if isRemote { remoteCommandSender?(.resume); return }
        guard let engine, currentToken != nil else { return }
        if audioMode == .music { AudioSessionConfig.configureExclusiveMusicPlayback() }
        else { AudioSessionConfig.configureMixedPlayback() }
        engine.setPlaying(true)
        isPlaying = true
        publishNowPlaying()
        broadcastLocalState()
    }
    func toggleMute() {
        if isRemote { remoteCommandSender?(.toggleMute); return }
        isMuted.toggle(); engine?.setMuted(isMuted)
        broadcastLocalState()
    }
    func setVolume(_ value: Double) {
        guard value.isFinite else { return }
        let clamped = min(1, max(0, value))
        if isRemote {
            volume = clamped
            remoteCommandSender?(.setVolume(clamped))
            return
        }
        volume = clamped
        applyVolume()
        HypnosDefaults.store.set(volume, forKey: "jellyfinMusic.volume")
        broadcastLocalState()
    }

    // MARK: - Sound Check

    func setSoundCheck(_ enabled: Bool) {
        soundCheck = enabled
        HypnosDefaults.store.set(enabled, forKey: "jellyfinMusic.soundCheck")
        applyVolume()
    }

    /// The loudness correction the server measured for the playing song, in dB (negative: it is loud).
    var currentGainDB: Double? { current?.NormalizationGain ?? current?.AlbumNormalizationGain }

    /// What Sound Check multiplies the volume by. AVPlayer can't go above 1.0, so a quiet song stays as it is.
    nonisolated static func soundCheckFactor(gainDB: Double?) -> Double {
        guard let gainDB, gainDB.isFinite else { return 1 }
        return min(1, max(0.05, pow(10, gainDB / 20)))
    }

    /// The listener's volume on the output, and each song's Sound Check gain on its own samples (two songs
    /// crossfading each keep their own).
    private func applyVolume() {
        guard let engine else { return }
        engine.setVolume(Float(volume))
        if let currentToken, let current { engine.setGain(gain(for: current), for: currentToken) }
        if let preloaded { engine.setGain(gain(for: preloaded.music), for: preloaded.token) }
    }

    private func gain(for item: JellyfinMusicItem) -> Float {
        soundCheck ? Float(Self.soundCheckFactor(gainDB: item.NormalizationGain ?? item.AlbumNormalizationGain)) : 1
    }

    func seek(to seconds: Double) {
        let target = max(0, duration > 0 ? min(seconds, duration) : seconds)
        if isRemote {
            currentTime = target
            remoteCommandSender?(.seek(seconds: target))
            return
        }
        guard let engine, let currentToken else { return }
        engine.seek(currentToken, to: target)
        currentTime = target
        publishNowPlaying()
        broadcastLocalState()
        // The engine drops what it had planned after the song; plan it again.
        preloaded = nil
        refreshPreload()
    }
    func artworkURL(for item: JellyfinMusicItem, maxWidth: Int = 360) -> URL? {
        if let backend = activeBackend() {
            return backend.artworkURL(for: item, maxWidth: maxWidth)
        }
        return nil
    }
    func toggleShuffle() {
        if isRemote { remoteCommandSender?(.toggleShuffle); return }
        guard let current, let currentIndex else { isShuffled.toggle(); return }
        isShuffled.toggle()
        if isShuffled {
            orderedQueue = queue
            var rest = queue
            rest.remove(at: currentIndex)
            queue = [current] + rest.shuffled()
            self.currentIndex = 0
        } else {
            queue = orderedQueue
            self.currentIndex = queue.firstIndex(where: { $0.id == current.id }) ?? 0
            resetRandomSource()
        }
        refreshPreload()
        broadcastLocalState()
    }
    /// Off, then Repeat All, then Repeat One.
    func toggleRepeat() {
        if isRemote { remoteCommandSender?(.toggleRepeat); return }
        repeatMode = repeatMode.next
        HypnosDefaults.store.set(repeatMode.rawValue, forKey: "jellyfinMusic.repeatMode")
        refreshPreload()
        broadcastLocalState()
    }

    func toggleAutoplay() {
        if isRemote { remoteCommandSender?(.toggleAutoplay); return }
        autoplayEnabled.toggle()
        HypnosDefaults.store.set(autoplayEnabled, forKey: "music.autoplayEnabled")
        refreshPreload()
        broadcastLocalState()
    }

    // MARK: - Crossfade

    func setCrossfadeSeconds(_ seconds: Double) {
        crossfadeSeconds = min(12, max(0, seconds))
        HypnosDefaults.store.set(crossfadeSeconds, forKey: "jellyfinMusic.crossfadeSeconds")
        refreshPreload()
    }

    func setAlbumCrossfade(_ value: MusicAlbumCrossfade) {
        albumCrossfade = value
        HypnosDefaults.store.set(value.rawValue, forKey: "jellyfinMusic.crossfadeAlbums")
        refreshPreload()
    }

    /// Everything after the playing song leaves the queue, and a random queue stops refilling: the song plays out
    /// and that is the end (iTunes's Clear Up Next).
    func clearUpNext() {
        if isRemote { remoteCommandSender?(.clearUpNext); return }
        guard let currentIndex else { return }
        resetRandomSource()
        queue.removeSubrange((currentIndex + 1)...)
        orderedQueue = queue
        refreshPreload()
        broadcastLocalState()
    }

    func setAudioMode(_ mode: JellyfinMusicAudioMode) {
        guard audioMode != mode else { return }
        audioMode = mode
        HypnosDefaults.store.set(mode.rawValue, forKey: "jellyfinMusic.audioMode")
        if current != nil {
            if mode == .music { AudioSessionConfig.configureExclusiveMusicPlayback() }
            else { AudioSessionConfig.configureMixedPlayback() }
        }
        updateRemoteCommandsEnabled()
        publishNowPlaying()
    }

    func toggleHeadLocked() {
        headLocked.toggle()
        HypnosDefaults.store.set(headLocked, forKey: "jellyfinMusic.headLocked")
        applySpatialAudioPreference()
    }

    /// The engine, made on first playback with the app's equalizer on its output.
    private func makeEngine() -> MusicPlaybackEngine {
        if let engine { return engine }
        let engine = MusicPlaybackEngine(processor: MusicEngineHooks.makeProcessor())
        engine.onSongStarted = { [weak self] token in self?.engineStartedSong(token) }
        engine.onProgress = { [weak self] token, seconds, exact in self?.engineProgress(token, seconds: seconds, exact: exact) }
        engine.onFinished = { [weak self] token in self?.engineFinished(token) }
        engine.onFailure = { [weak self] token, message in self?.engineFailed(token, message: message) }
        self.engine = engine
        observeInterruptions()
        return engine
    }

    /// `item` as the engine's song: its file (fetched once, shared by every entry of it) and its gain.
    private func engineSong(_ item: JellyfinMusicItem, token: UUID, backend: any MusicBackend) -> MusicTimeline.Song? {
        let fallback = transcodeIDs.contains(item.Id)
        let resolvedLocation: MusicStreamLocation?
        if let loc = backend.streamLocation(for: item, fallback: fallback) {
            resolvedLocation = loc
        } else if backend.isLocal, let jf = jellyfinFallbackBackend() {
            resolvedLocation = jf.streamLocation(for: item, fallback: fallback)
        } else {
            resolvedLocation = nil
        }
        guard let location = resolvedLocation else { return nil }
        let file = MusicSongFiles.shared.file(for: item, location: location)
        return MusicTimeline.Song(token: token, file: file, gain: gain(for: item), estimatedSeconds: item.seconds)
    }

    /// Where playback goes after the current song, when that is already known (not a random refill).
    /// Repeat One plays the same entry again, joined without a gap.
    private func upcomingIndex() -> Int? {
        guard let currentIndex else { return nil }
        if repeatMode == .one { return currentIndex }
        if currentIndex + 1 < queue.count { return currentIndex + 1 }
        if randomSource == nil, repeats, !queue.isEmpty { return 0 }
        return nil
    }

    /// Hands the engine the song after this one and how to join them (or nothing), after any queue or setting change.
    private func refreshPreload() {
        guard let engine, let currentToken, let currentIndex, let current else { return }
        // Already joining or fading into it: too late to change.
        if let preloaded, engine.hasCommitted(preloaded.token) { return }
        guard let wanted = upcomingIndex(), queue.indices.contains(wanted), let backend = activeBackend() else {
            if preloaded != nil { engine.setNext(nil, transition: .gapless, after: currentToken) }
            preloaded = nil
            upcomingTransition = nil
            keepFiles()
            if let backend = activeBackend() {
                prefetchAutoplayIfNeeded(backend: backend)
            }
            return
        }
        let next = queue[wanted]
        let transition = transition(from: current, to: next, sameEntry: wanted == currentIndex)
        if let preloaded, preloaded.index == wanted, preloaded.music.id == next.id {
            if preloaded.transition != transition {
                self.preloaded?.transition = transition
                if let song = engineSong(next, token: preloaded.token, backend: backend) {
                    engine.setNext(song, transition: transition, after: currentToken)
                }
            }
            upcomingTransition = transition
            return
        }
        let token = UUID()
        guard let song = engineSong(next, token: token, backend: backend) else { return }
        engine.setNext(song, transition: transition, after: currentToken)
        preloaded = (token, next, wanted, transition)
        upcomingTransition = transition
        keepFiles()
        measureSeamIfNeeded(from: current, to: next, backend: backend)
    }

    private func transition(from a: JellyfinMusicItem, to b: JellyfinMusicItem, sameEntry: Bool) -> MusicTimeline.Transition {
        let seams = MusicSeams.shared
        let seam = MusicTransitionRules.seam(seams.known(a.Id), seams.known(b.Id))
        if seam == .continuous, MusicTransitionRules.isAlbumSequence(a, b) { seams.markSeamless(album: a.AlbumId) }
        return MusicTransitionRules.transition(from: a, to: b, crossfadeSeconds: crossfadeSeconds, albums: albumCrossfade, seam: seam,
                                               albumIsSeamless: a.AlbumId.map { seams.seamlessAlbums.contains($0) } ?? false,
                                               repeatingOne: sameEntry)
    }

    /// Listens to a seam inside an album when whether to crossfade it depends on it; plans again once it's heard.
    private func measureSeamIfNeeded(from a: JellyfinMusicItem, to b: JellyfinMusicItem, backend: any MusicBackend) {
        guard crossfadeSeconds > 0, albumCrossfade == .unlessSeamless, MusicTransitionRules.isAlbumSequence(a, b),
              !(a.AlbumId.map { MusicSeams.shared.seamlessAlbums.contains($0) } ?? false) else { return }
        for item in [a, b] {
            guard let location = backend.streamLocation(for: item, fallback: transcodeIDs.contains(item.Id)) else { continue }
            let file = MusicSongFiles.shared.file(for: item, location: location)
            MusicSeams.shared.measure(item, file: file) { [weak self] in self?.refreshPreload() }
        }
    }

    /// The device keeps the playing song's file, the next one's and the one before (a quick Previous).
    private func keepFiles() {
        var keep = Set<String>()
        if let current { keep.insert(current.Id) }
        if let preloaded { keep.insert(preloaded.music.Id) }
        if let currentIndex, currentIndex > 0, queue.indices.contains(currentIndex - 1) { keep.insert(queue[currentIndex - 1].Id) }
        MusicSongFiles.shared.keep(keep)
    }

    /// The engine has started playing the planned song (a gapless join, or the start of a crossfade).
    private func advanceToPreloaded() {
        guard let preloaded else { return }
        self.preloaded = nil
        finishReporting()
        playSessionId = UUID().uuidString
        current = preloaded.music
        currentIndex = preloaded.index
        currentToken = preloaded.token
        currentTime = 0
        duration = preloaded.music.seconds
        isPlaying = true
        reportStarted()
        publishNowPlaying()
        refreshPreload()
        broadcastLocalState()
    }

    private func start(at index: Int, backend: any MusicBackend, from seconds: Double = 0) {
        guard queue.indices.contains(index) else { return }
        let item = queue[index]
        guard let songTokenAsset = engineSong(item, token: UUID(), backend: backend) else {
            error = String(localized: "The song could not be opened.")
            return
        }
        finishReporting()
        releasePlayer()
        playSessionId = UUID().uuidString
        current = item
        currentIndex = index
        currentTime = seconds; duration = item.seconds
        if audioMode == .music { AudioSessionConfig.configureExclusiveMusicPlayback() }
        else { AudioSessionConfig.configureMixedPlayback() }
        let engine = makeEngine()
        currentToken = songTokenAsset.token
        engine.setVolume(Float(volume))
        engine.setMuted(isMuted)
        applySpatialAudioPreference()
        engine.start(songTokenAsset, at: seconds)
        eqResult = MusicEngineHooks.hasEqualizer ? .attached : nil
        isPlaying = true
        configureRemoteCommands()
        reportStarted()
        publishNowPlaying()
        refreshPreload()
        broadcastLocalState()
    }

    // MARK: - What the engine reports

    private func engineStartedSong(_ token: UUID) {
        guard let preloaded, preloaded.token == token else { return }
        advanceToPreloaded()
    }

    private func engineProgress(_ token: UUID, seconds: Double, exact: Double?) {
        // While controlling another device the clock is the target's (`applyRemoteSnapshot`).
        guard token == currentToken, !isRemote else { return }
        if let exact, exact > 0 { duration = exact }
        if seconds > 1, !downloadRetries.isEmpty { downloadRetries = [:] }
        if seconds > 1, !decodeRetries.isEmpty { decodeRetries = [:] }
        currentTime = max(0, duration > 0 ? min(seconds, duration) : seconds)
        reportProgress()
        broadcastLocalState(throttled: true)
    }

    /// The last planned song has been heard to its end: what Next does from here (a random refill, or the end).
    private func engineFinished(_ token: UUID) {
        guard token == currentToken else { return }
        next()
    }

    /// A song couldn't be fetched or decoded. An original the device can't read is asked for again as a FLAC
    /// from the server; anything else skips the song (stopping if songs keep failing back to back).
    private func engineFailed(_ token: UUID, message: String) {
        let index = token == currentToken ? currentIndex : (token == preloaded?.token ? preloaded?.index : nil)
        guard let index, queue.indices.contains(index), let backend = activeBackend() else { return }
        let item = queue[index]
        MusicEngineHooks.log(failure: message)
        let resumeAt = token == currentToken ? currentTime : 0
        if !backend.isLocal, !transcodeIDs.contains(item.Id), MusicSongFiles.shared.downloadFailure(of: item.Id) == nil {
            transcodeIDs.insert(item.Id)
            start(at: index, backend: backend, from: resumeAt)
            return
        }
        // The download itself failed (Jellyfin answering 5xx when songs are started in quick succession, a dropped
        // connection): ask for the same song again before giving up on it, instead of jumping to the next one.
        if !backend.isLocal, token == currentToken, MusicSongFiles.shared.hasDownloadFailure(of: item.Id), downloadRetries[item.Id, default: 0] < 2 {
            let attempt = downloadRetries[item.Id, default: 0] + 1
            downloadRetries[item.Id] = attempt
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(Double(attempt)))
                guard let self, self.currentToken == token, self.currentIndex == index,
                      let backend = self.activeBackend() else { return }
                self.start(at: index, backend: backend, from: resumeAt)
            }
            return
        }
        // The file arrived but its audio wouldn't decode. Throw the buffered copy away and fetch it again before
        // giving up: only a song that keeps failing on fresh copies is treated as beyond salvage and skipped.
        if token == currentToken, decodeRetries[item.Id, default: 0] < 3 {
            let attempt = decodeRetries[item.Id, default: 0] + 1
            decodeRetries[item.Id] = attempt
            MusicSongFiles.shared.discard(item.Id)
            let isTranscode = transcodeIDs.contains(item.Id)
            Task { [weak self] in
                // A transcode the server is still making needs time to finish, not a quick second ask.
                try? await Task.sleep(for: .seconds(Double(attempt) * (isTranscode ? 2.0 : 0.5)))
                guard let self, self.currentToken == token, self.currentIndex == index,
                      let backend = self.activeBackend() else { return }
                self.start(at: index, backend: backend, from: resumeAt)
            }
            return
        }
        error = message
        decodeRetries[item.Id] = nil
        if Date().timeIntervalSince(lastFailureSkip) > 5, index + 1 < queue.count {
            lastFailureSkip = Date()
            start(at: index + 1, backend: backend)
        } else {
            stop()
        }
    }

    /// The system interrupted the audio session because one of our own windows closed and will never end that
    /// interruption while the app stays in front (`AudioSessionWatch`): once the session is active again, music that
    /// the interruption paused plays on, as the video windows do.
    func resumeAfterOwnInterruption() {
        guard resumesAfterInterruption else { return }
        resumesAfterInterruption = false
        resume()
    }

    /// A phone call or another app's audio stops the music; it carries on afterwards when the system says so.
    private func observeInterruptions() {
        #if !os(macOS)
        guard interruptionObserver == nil else { return }
        interruptionObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            MainActor.assumeIsolated {
                guard let self, let type else { return }
                if type == .began {
                    self.resumesAfterInterruption = self.isPlaying
                    if self.isPlaying { self.pause() }
                } else if options.contains(.shouldResume), self.resumesAfterInterruption {
                    self.resumesAfterInterruption = false
                    self.resume()
                }
            }
        }
        #endif
    }

    /// End playback before hiding its controls, including a manual Next on the last song.
    func stop() {
        if isRemote { remoteCommandSender?(.stop); return }
        resetRandomSource()
        orderedQueue = []
        finishReporting()
        releasePlayer()
        current = nil
        currentIndex = nil
        queue = []
        currentTime = 0
        duration = 0
        updateRemoteCommandsEnabled()
        publishNowPlaying()
        keepFiles()
        AudioSessionConfig.configureMixedPlayback()
        broadcastLocalState()
    }

    private func releasePlayer() {
        engine?.stop()
        currentToken = nil
        preloaded = nil
        upcomingTransition = nil
    }

    // MARK: - Reporting to Jellyfin

    private func reportStarted() {
        guard let backend = activeBackend(), let item = current else { return }
        let sessionID = playSessionId
        startTask = Task {
            await backend.reportPlaybackStarted(item: item, sessionID: sessionID)
        }
    }
    private func reportProgress() {
        guard Date().timeIntervalSince(lastProgressReport) >= 10 else { return }
        lastProgressReport = Date()
        guard let backend = activeBackend(), let item = current else { return }
        let sessionID = playSessionId
        let seconds = currentTime
        let paused = !isPlaying
        progressTask = Task {
            await backend.reportPlaybackProgress(item: item, sessionID: sessionID, seconds: seconds, isPaused: paused)
        }
    }

    /// Whether a listen counts as a play: half the song or four minutes, the rule scrobblers use.
    nonisolated static func isCountedListen(seconds: Double, duration: Double) -> Bool {
        guard duration > 0 else { return seconds >= 30 }
        return seconds >= min(duration * 0.5, 240)
    }

    /// Tell the backend the song ended.
    private func finishReporting() {
        progressTask?.cancel()
        let counted = Self.isCountedListen(seconds: currentTime, duration: duration)
        let started = startTask
        startTask = nil
        guard let backend = activeBackend(), let item = current else { isPlaying = false; return }
        let sessionID = playSessionId
        let seconds = currentTime
        Task {
            let before = counted ? nil : await started?.value
            await backend.reportPlaybackStopped(item: item, sessionID: sessionID, seconds: seconds, countedListen: counted, restoring: before)
        }
        isPlaying = false
    }

    /// A song's play state as Jellyfin holds it for the signed-in user. Nil on an API key (no user to count for).
    nonisolated static func readPlayState(base: URL, token: String, userID: String?, itemID: String) async -> MusicPlayState? {
        guard let userID else { return nil }
        var read = URLRequest(url: base.appendingPathComponent("Users/\(userID)/Items/\(itemID)"))
        read.setValue("MediaBrowser Token=\"\(token)\"", forHTTPHeaderField: "Authorization")
        guard let (data, _) = try? await URLSession.shared.data(for: read),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let state = object["UserData"] as? [String: Any] else { return nil }
        return MusicPlayState(playCount: state["PlayCount"] as? Int ?? 0, played: state["Played"] as? Bool ?? false,
                              lastPlayed: state["LastPlayedDate"] as? String)
    }

    /// Post a playback report, then, with `restoring`, write that play state back.
    nonisolated static func deliverReport(path: String, payload: [String: Any], base: URL, token: String, userID: String?,
                                          itemID: String, restoring: MusicPlayState?) async {
        let authorization = "MediaBrowser Token=\"\(token)\""
        var request = URLRequest(url: base.appendingPathComponent(path)); request.httpMethod = "POST"
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        _ = try? await URLSession.shared.data(for: request)
        guard let restoring, let userID else { return }
        var restore: [String: Any] = ["PlayCount": restoring.playCount, "Played": restoring.played]
        if let last = restoring.lastPlayed { restore["LastPlayedDate"] = last }
        var write = URLRequest(url: base.appendingPathComponent("UserItems/\(itemID)/UserData").appending(queryItems: [URLQueryItem(name: "userId", value: userID)]))
        write.httpMethod = "POST"
        write.setValue(authorization, forHTTPHeaderField: "Authorization")
        write.setValue("application/json", forHTTPHeaderField: "Content-Type")
        write.httpBody = try? JSONSerialization.data(withJSONObject: restore)
        _ = try? await URLSession.shared.data(for: write)
    }
    /// Whether this session owns the system's Now Playing: local music mode, or a remote controller (a Mac driving a
    /// headset still has to answer the media keys, Control Center and AirPods).
    private var ownsNowPlaying: Bool { isRemote || audioMode == .music }

    @ObservationIgnored private var nowPlayingArtworkKey: String?
    @ObservationIgnored private var nowPlayingArtwork: MPMediaItemArtwork?
    @ObservationIgnored private var nowPlayingArtworkTask: Task<Void, Never>?

    private func publishNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        guard ownsNowPlaying, let current else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            nowPlayingArtworkKey = nil
            nowPlayingArtwork = nil
            nowPlayingArtworkTask?.cancel()
            if !isRemote { HypnosWatchSync.shared.clearNowPlaying() }
            updateRemoteCommandsEnabled()
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: current.Name,
            MPMediaItemPropertyArtist: current.artist,
            MPMediaItemPropertyAlbumTitle: current.Album ?? "",
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackQueueCount: queue.count,
        ]
        if let currentIndex { info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = currentIndex }
        if let nowPlayingArtwork, nowPlayingArtworkKey == current.Id { info[MPMediaItemPropertyArtwork] = nowPlayingArtwork }
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
        loadNowPlayingArtwork(for: current)
        updateRemoteCommandsEnabled()
        guard !isRemote else { return }
        HypnosWatchSync.shared.publishNowPlaying(
            RAVEWatchNowPlaying(
                itemId: current.Id,
                title: current.Name,
                subtitle: current.artist,
                position: currentTime,
                duration: duration,
                rate: isPlaying ? 1.0 : 0.0
            )
        )
    }

    /// The cover for the system's Now Playing, fetched once per song (through the shared artwork store).
    private func loadNowPlayingArtwork(for item: JellyfinMusicItem) {
        guard nowPlayingArtworkKey != item.Id else { return }
        nowPlayingArtworkKey = item.Id
        nowPlayingArtwork = nil
        nowPlayingArtworkTask?.cancel()
        guard let url = artworkURL(for: item, maxWidth: 600) else { return }
        nowPlayingArtworkTask = Task { [weak self] in
            guard let image = await MusicArtworkStore.shared.image(for: url), !Task.isCancelled else { return }
            guard let self, self.nowPlayingArtworkKey == item.Id else { return }
            let artwork = Self.makeArtwork(image)
            self.nowPlayingArtwork = artwork
            var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
            info[MPMediaItemPropertyArtwork] = artwork
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        }
    }

    /// Built outside the main actor on purpose: MediaPlayer calls the image closure from its own queue, and a
    /// closure made inside this main-actor class would trap on that call (Swift 6 isolation check), killing the app
    /// the moment the system reads the cover.
    nonisolated private static func makeArtwork(_ image: MusicImage) -> MPMediaItemArtwork {
        let size = CGSize(width: image.cgImage.width, height: image.cgImage.height)
        return MPMediaItemArtwork(boundsSize: size) { @Sendable _ in
            #if os(macOS)
            NSImage(cgImage: image.cgImage, size: size)
            #else
            UIImage(cgImage: image.cgImage)
            #endif
        }
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        if !remoteCommandsConfigured {
            remoteCommandsConfigured = true
            center.playCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.resume() }; return .success }
            center.pauseCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.pause() }; return .success }
            center.togglePlayPauseCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.toggle() }; return .success }
            center.nextTrackCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.next() }; return .success }
            center.previousTrackCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.previous() }; return .success }
            center.changePlaybackPositionCommand.addTarget { [weak self] event in
                guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
                MainActor.assumeIsolated { self?.seek(to: event.positionTime) }
                return .success
            }
            center.changeShuffleModeCommand.addTarget { [weak self] event in
                guard let event = event as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if (event.shuffleType != .off) != self.isShuffled { self.toggleShuffle() }
                }
                return .success
            }
            center.changeRepeatModeCommand.addTarget { [weak self] event in
                guard let event = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let wanted: MusicRepeatMode = event.repeatType == .one ? .one : (event.repeatType == .all ? .all : .off)
                    // Off -> All -> One is the cycle. Count the steps first: a remote session's mode only
                    // changes when the target's next snapshot arrives, so it can't be polled in a loop.
                    var steps = 0
                    var mode = self.repeatMode
                    while mode != wanted, steps < 3 { mode = mode.next; steps += 1 }
                    for _ in 0..<steps { self.toggleRepeat() }
                }
                return .success
            }
        }
        updateRemoteCommandsEnabled()
    }

    private var remoteCommandsConfigured = false

    private func updateRemoteCommandsEnabled() {
        let center = MPRemoteCommandCenter.shared()
        let enabled = ownsNowPlaying && current != nil
        for command in [center.playCommand, center.pauseCommand, center.togglePlayPauseCommand,
                        center.nextTrackCommand, center.previousTrackCommand,
                        center.changePlaybackPositionCommand, center.changeShuffleModeCommand,
                        center.changeRepeatModeCommand] {
            command.isEnabled = enabled
        }
    }

    private func applySpatialAudioPreference() {
        #if os(visionOS)
        engine?.setSpatialExperience(headLocked
            ? .fixed(soundStageSize: .automatic)
            // Anchored to the user's front, not to whichever window is active: automatic
            // anchoring followed the active scene, so opening a window (a photo viewer)
            // moved the sound's anchor and cut the music.
            : .headTracked(.front, soundStageSize: .automatic))
        #endif
    }
    private func activeBackend() -> (any MusicBackend)? {
        if let current = MusicService.shared.current {
            return current
        }
        return jellyfinFallbackBackend()
    }

    private func jellyfinFallbackBackend() -> (any MusicBackend)? {
        guard let (base, token) = connection() else { return nil }
        let s = FilmSession.shared
        let library = JellyfinLibrary(baseURL: base, accessToken: token, userId: JellyfinAuth.shared.session?.userId)
        let key = [s.server, JellyfinAuth.shared.session?.accessToken ?? "", s.apiKey].joined(separator: "\u{1F}")
        return JellyfinMusicBackend(library: library, baseURL: base, token: token, userID: JellyfinAuth.shared.session?.userId, configurationKey: key)
    }

    private func connection() -> (URL,String)? {
        let s = FilmSession.shared
        guard let base = URL(string: s.server), !s.apiKey.isEmpty || JellyfinAuth.shared.session != nil else { return nil }
        return (base, JellyfinAuth.shared.session?.accessToken ?? s.apiKey)
    }
}

