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
 file's soundtrack is never heard first. A film the plugin has no objects
 for plays its own sound as before. tvOS plays object films in the film
 player (`JellyfinLibrary.objectFilmsInVideoWindow`).
 */

import AVFoundation
import DebugTrace
import Foundation
import RAVEFilm

/// One film's object audio in one video window.
@MainActor
final class WindowObjectAudio {
    let itemID: String
    var loadTask: Task<Void, Never>?
    var follower: FilmAVPlayerFollower?
    /// The plugin has no objects for this film: its own sound plays.
    var unavailable = false
    /// The plugin has objects for it: the picture waits for them.
    var hasObjects = false
    var isLoaded = false

    init(itemID: String) { self.itemID = itemID }
}

extension VideoWindowModel {
    /// The engine the window's object audio plays through.
    var objectAudioPlayer: FilmPlayer { FilmSession.shared.player }

    /// Starts, moves or ends the object audio for what the window plays now:
    /// called as the video or its player changes.
    func refreshObjectAudio() {
        let itemID = JellyfinLibrary.objectFilmsInVideoWindow
            ? LibraryPlaybackCoordinator.jellyfinItemId(fromVideoIdentity: video.identity) : nil
        if let current = objectAudio, current.itemID != itemID {
            stopObjectAudio()
        }
        guard let itemID else { return }
        if objectAudio == nil {
            // Routing found none: the file's own sound, with nothing to ask.
            let known = JellyfinLibrary.knownObjectAudio(itemID: itemID)
            guard known != false, let client = FilmSession.shared.objectAudioClient(itemID: itemID) else { return }
            let state = WindowObjectAudio(itemID: itemID)
            state.hasObjects = known == true
            objectAudio = state
            state.loadTask = Task { [weak self] in await self?.loadObjectAudio(client, state: state) }
        }
        guard let state = objectAudio, !state.unavailable else { return }
        attachObjectAudioFollower(to: audioPlayer, state: state)
    }

    private func loadObjectAudio(_ client: FilmServerClient, state: WindowObjectAudio) async {
        let tracks = (try? await client.audioTracks(languages: FilmServerClient.deviceLanguages)) ?? []
        guard objectAudio === state, !Task.isCancelled else { return }
        guard !tracks.isEmpty else {
            AppLogger.videoWindow.info("Object audio: none from the plugin for this film; its own sound plays")
            JellyfinLibrary.noteObjectAudio(itemID: state.itemID, false)
            giveUpObjectAudio(state)
            return
        }
        state.hasObjects = true
        // The picture waits from here, so the file's own sound is never heard.
        attachObjectAudioFollower(to: audioPlayer, state: state)
        let film = objectAudioPlayer
        // The window's player knows the length; the sound's clock only needs
        // not to stop short of it.
        let length = max(duration, video.duration ?? 0, 24 * 3600)
        let start = currentTime.isFinite ? currentTime : 0
        await film.loadFollowing(audio: client, durationSeconds: length, startAt: start)
        guard objectAudio === state, !Task.isCancelled else { return }
        guard film.hasAudioScene else {
            AppLogger.videoWindow.error("Object audio: \(film.audioStatus, privacy: .public); the film's own sound plays")
            film.stop()
            giveUpObjectAudio(state)
            return
        }
        state.isLoaded = true
        film.isMuted = isMuted
        film.volume = Float(volume)
        film.setSpeed(playbackSpeed)
        objectAudioActive = true
        refreshAudioTracks()
        AppLogger.videoWindow.info("Object audio: \(film.elements.count) elements beside the window's picture (\(film.audioQuality, privacy: .public))")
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
