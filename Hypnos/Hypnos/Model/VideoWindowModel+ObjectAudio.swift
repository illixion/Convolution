/*
 Hypnos - Video Window: a film's object audio beside the window's picture

 A Library film with object audio plays in the video window (the usual
 picture, Smooth Motion, AI 3D, chrome) and its sound is the Atmos Objects
 plugin's objects through the film engine (`FilmSession.shared.player`, so
 Sound and Picture, the room, the EQ and the audio quality apply as in the
 film player), never the file's own soundtrack (the owner's rule,
 2026-11-23: the full object audio, never a channel step-down).

 The window's `AVPlayer` keeps the transport: the sound follows its clock
 (RAVEFilm's `FilmAVPlayerFollower`), holds it while a segment is missing,
 and the player's own sound stays at volume 0. The window's volume and mute
 go to the film engine. `objectAudioActive` puts the sound stage in the
 window (`VideoWindowView`).

 While the plugin is asked and the sound loads, the picture is held, so the
 file's soundtrack is never heard first. tvOS plays object films in the film
 player (`JellyfinLibrary.objectFilmsInVideoWindow`).

 A film the plugin has no objects for plays its own sound, through the
 player as before, unless that sound has more channels than the player can
 be given: a Matroska file's 7.1 DTS-HD MA or TrueHD (sideload edition,
 FFmpeg) has no ALAC layout (ALAC's 8 channels put Lc Rc in front, and
 Apple's own encoder drops a film's back surrounds), so the remux would drop
 the track. Such a track plays through the film engine the same way, read
 from the file on the device (`MatroskaFilmAudioSource`): every channel,
 lossless, at its speaker position.
 */

import AVFoundation
import DebugTrace
import Foundation
import MatroskaRemux
import RAVEFilm

/// One film's object audio in one video window.
@MainActor
final class WindowObjectAudio {
    let itemID: String
    var loadTask: Task<Void, Never>?
    var follower: FilmAVPlayerFollower?
    /// The plugin has no objects for this film: its own sound plays.
    var unavailable = false
    /// The plugin has objects for it (or its own sound plays through the
    /// engine): the picture waits for them.
    var hasObjects = false
    /// The file's own many-channel track, not the plugin's objects.
    var isOwnSound = false
    var isLoaded = false

    init(itemID: String) { self.itemID = itemID }
}

extension VideoWindowModel {
    /// The engine the window's object audio plays through.
    var objectAudioPlayer: FilmPlayer { FilmSession.shared.player }

    /// Starts, moves or ends the object audio for what the window plays now:
    /// called as the video or its player changes.
    func refreshObjectAudio() {
        var itemID = JellyfinLibrary.objectFilmsInVideoWindow
            ? LibraryPlaybackCoordinator.jellyfinItemId(fromVideoIdentity: video.identity) : nil
        // A Sound format asking for a plain or compressed sound, or a link too
        // slow for objects beside the picture, leaves the player its own sound.
        if let id = itemID, !wantsFilmSound || (JellyfinLibrary.knownObjectAudio(itemID: id) == true && !wantsObjects) {
            itemID = nil
        }
        if let current = objectAudio, current.itemID != itemID {
            stopObjectAudio()
        }
        guard let itemID else { return }
        if objectAudio == nil {
            let known = JellyfinLibrary.knownObjectAudio(itemID: itemID)
            guard let client = FilmSession.shared.objectAudioClient(itemID: itemID) else { return }
            let state = WindowObjectAudio(itemID: itemID)
            state.hasObjects = known == true
            objectAudio = state
            state.loadTask = Task { [weak self] in
                // Routing found no objects: only the file's own surround to check.
                if known == false { await self?.loadOwnSurround(state) } else { await self?.loadObjectAudio(client, state: state) }
            }
        }
        guard let state = objectAudio, !state.unavailable else { return }
        attachObjectAudioFollower(to: audioPlayer, state: state)
    }

    private func loadObjectAudio(_ client: FilmServerClient, state: WindowObjectAudio) async {
        let tracks = (try? await client.audioTracks(languages: FilmServerClient.deviceLanguages)) ?? []
        guard objectAudio === state, !Task.isCancelled else { return }
        guard !tracks.isEmpty else {
            AppLogger.videoWindow.info("Object audio: none from the plugin for this film")
            JellyfinLibrary.noteObjectAudio(itemID: state.itemID, false)
            await loadOwnSurround(state)
            return
        }
        JellyfinLibrary.noteObjectAudio(itemID: state.itemID, true)
        // Which format plays turns on the file's tracks.
        await waitForLibrarySource(state)
        guard objectAudio === state, !Task.isCancelled else { return }
        guard wantsObjects else {
            stopObjectAudio()
            return
        }
        state.hasObjects = true
        var client = client
        ObjectAudioQuality.selectLosslessTrack(&client, of: tracks)
        await follow(client, state: state)
    }

    /// The film engine's sound (objects, or the file's own many-channel track)
    /// is one the chosen format asks for.
    private var wantsFilmSound: Bool {
        switch LibraryAudioPreference.preferred {
        case .compressed, .surround: false
        case .automatic, .objectAudio, .lossless: true
        }
    }

    /// The title's object audio is what plays, given the format and the link.
    private var wantsObjects: Bool {
        LibrarySoundPlanner.playsObjects(
            .preferred, streams: librarySource?.audio ?? [], quality: streamLevel ?? .original,
            videoBitrate: streamLevel?.videoBitrate ?? librarySourceVideoBitrate ?? 0,
            linkBitrate: streamLevel == nil ? nil : LinkThroughput.current)
    }

    /// The server's description of the file arrives as the window opens.
    private func waitForLibrarySource(_ state: WindowObjectAudio) async {
        for _ in 0 ..< 30 where librarySource == nil {
            try? await Task.sleep(for: .milliseconds(100))
            guard objectAudio === state, !Task.isCancelled else { return }
        }
    }

    /// The file's own sound through the film engine, when it has more
    /// channels than the window's player can be given (see the header).
    private func loadOwnSurround(_ state: WindowObjectAudio) async {
        await waitForLibrarySource(state)
        guard objectAudio === state, !Task.isCancelled else { return }
        guard isMatroskaFile else {
            if objectAudio === state { giveUpObjectAudio(state) }
            return
        }
        // Wait briefly for the on-device remux to open so we can share its
        // parsed audio frames instead of downloading the MKV a second time.
        for _ in 0 ..< 100 where playbackRenderer == .resolving && remuxedStreamURL == nil {
            try? await Task.sleep(for: .milliseconds(100))
            guard objectAudio === state, !Task.isCancelled else { return }
        }
        let sharedSession = remuxedStreamURL.flatMap { MatroskaRemuxService.shared.session(playing: $0) }
            ?? MatroskaRemuxService.shared.session(for: MediaAuthorization.shared.authorizedURL(video.streamURL))
        let source: MatroskaFilmAudioSource?
        if let sharedSession,
           let shared = MatroskaFilmAudioSource.open(itemID: state.itemID, session: sharedSession,
                                                     durationSeconds: video.duration ?? 0),
           shared.mostChannels > 6 || sharedSession.summary.dropped.isEmpty {
            source = shared
            AppLogger.videoWindow.info("Own sound: sharing the active remux session's audio frames")
        } else if let url = FilmSession.shared.fileStreamURL(itemID: state.itemID) {
            source = await MatroskaFilmAudioSource.open(itemID: state.itemID, url: url,
                                                        durationSeconds: video.duration ?? 0)
        } else {
            source = nil
        }
        guard let source, objectAudio === state, !Task.isCancelled else {
            if objectAudio === state { giveUpObjectAudio(state) }
            return
        }
        guard source.mostChannels > 6 else {
            AppLogger.videoWindow.info("Own sound: \(source.mostChannels, privacy: .public) channels at most; the player plays it")
            giveUpObjectAudio(state)
            return
        }
        AppLogger.videoWindow.info("Own sound: a \(source.mostChannels, privacy: .public)-channel track, played through the film engine")
        state.hasObjects = true
        state.isOwnSound = true
        await follow(source, state: state)
    }

    /// A Library Matroska file, as the server describes it.
    private var isMatroskaFile: Bool {
        guard let container = librarySource?.container?.lowercased() else { return false }
        return container.split(separator: ",").contains { $0 == "mkv" || $0 == "matroska" || $0 == "webm" }
    }

    /// Loads `source` into the film engine to follow this window's player.
    private func follow(_ source: any FilmAudioSource, state: WindowObjectAudio) async {
        // The picture waits from here, so the file's own sound is never heard.
        attachObjectAudioFollower(to: audioPlayer, state: state)
        let film = objectAudioPlayer
        // The window's player knows the length; the sound's clock only needs
        // not to stop short of it.
        let length = max(duration, video.duration ?? 0, 24 * 3600)
        let start = currentTime.isFinite ? currentTime : 0
        await film.loadFollowing(audio: source, durationSeconds: length, startAt: start)
        guard objectAudio === state, !Task.isCancelled else { return }
        guard film.hasAudioScene else {
            film.stop()
            if !state.isOwnSound {
                // The plugin listed objects but couldn't serve them: the
                // file's own surround before the player's own sound.
                AppLogger.videoWindow.error("Object audio: \(film.audioStatus, privacy: .public); trying the file's own sound")
                state.hasObjects = false
                await loadOwnSurround(state)
                return
            }
            AppLogger.videoWindow.error("Film engine sound: \(film.audioStatus, privacy: .public); the player's own sound plays")
            giveUpObjectAudio(state)
            return
        }
        state.isLoaded = true
        film.isMuted = isMuted
        film.volume = Float(volume)
        film.stableAudioEnabled = stableAudioOn
        film.setSpeed(playbackSpeed)
        objectAudioActive = true
        refreshAudioTracks()
        AppLogger.videoWindow.info("Film engine sound: \(film.elements.count) elements beside the window's picture (\(state.isOwnSound ? "the file's own" : film.audioQuality, privacy: .public))")
        state.follower?.start()
    }

    /// Follows `player` (the window's renderer's, which a rebuilt renderer
    /// replaces) once the sound is loading or loaded.
    private func attachObjectAudioFollower(to player: AVPlayer?, state: WindowObjectAudio) {
        guard state.follower?.player !== player else { return }
        state.follower?.detach()
        state.follower = nil
        // Not known to have objects yet: nothing to hold for.
        guard let player, state.hasObjects, !state.unavailable else { return }
        let follower = FilmAVPlayerFollower(player: player, film: objectAudioPlayer, startsHeld: !state.isLoaded,
                                            hold: { [weak self] held in self?.setPlaybackHold(.objectAudio, held) })
        state.follower = follower
        if state.isLoaded { follower.start() }
    }

    private func giveUpObjectAudio(_ state: WindowObjectAudio) {
        state.unavailable = true
        state.follower?.detach()
        state.follower = nil
        if objectAudioActive {
            objectAudioActive = false
            refreshAudioTracks()
        }
    }

    /// Ends the object audio (another video, the window closing).
    func stopObjectAudio() {
        guard let state = objectAudio else { return }
        state.loadTask?.cancel()
        state.follower?.detach()
        setPlaybackHold(.objectAudio, false)
        state.follower = nil
        if state.isLoaded || objectAudioPlayer.isFollowing { objectAudioPlayer.stop() }
        objectAudio = nil
        if objectAudioActive {
            objectAudioActive = false
            refreshAudioTracks()
        }
    }

    /// The window's volume and mute, heard through the objects.
    func syncObjectAudioVolume() {
        guard objectAudioActive else { return }
        objectAudioPlayer.isMuted = isMuted
        objectAudioPlayer.volume = Float(volume)
    }
}
